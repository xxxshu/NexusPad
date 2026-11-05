import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';

import '../codec/frame_types.dart';
import 'game_rumble_service.dart';
import '../codec/tlv_codec.dart';
import '../models/protocol.dart';
import 'connection_recovery.dart';
import 'native_gamepad_bridge.dart';
import '../transport/ble_channel.dart';
import '../transport/transport.dart';
import '../transport/ws_channel.dart';

/// 连接状态
enum ConnState {
  disconnected,
  connecting,
  waitingAuth,
  waitingApproval,
  connected,
  error,
}

enum TransportKind { none, wifi, usb, ble }

extension TransportKindValue on TransportKind {
  String get nativeValue => switch (this) {
    TransportKind.wifi => 'wifi',
    TransportKind.usb => 'usb',
    TransportKind.ble => 'ble',
    TransportKind.none => 'none',
  };
}

/// 连接管理器 — 通过传输通道抽象与桌面端通信
///
/// UI/control logic is transport-agnostic; WebSocket, USB, and BLE only move frames.
class WsService extends ChangeNotifier {
  static WsService? _globalTransportOwner;
  static TransportKind _globalActiveTransport = TransportKind.none;

  TransportChannel? _transport;
  bool _ownsTransport = false;
  StreamSubscription? _msgSub;
  Timer? _reconnectTimer;
  Timer? _transportAckTimer;
  Timer? _heartbeatTimer;

  /// 最近收到的桌面下行心跳：(桌面时间戳 micros, 本机接收时刻 micros)。
  (int, int)? _lastDesktopHb;
  Timer? _livenessTimer;
  bool _downlinkSeenSinceLastTick = false;
  int _missedLivenessTicks = 0;
  bool _transportAckConfirmed = false;
  Completer<void>? _transportAckCompleter;
  String? _transportAckNonce;

  /// 当前会话绑定的通道代际号，用于丢弃旧会话迟到的关闭事件。
  int _sessionGeneration = 0;

  // 连接信息（用于重连）
  String? _host;
  int? _port;

  // 状态
  ConnState _state = ConnState.disconnected;
  String? _errorMessage;
  String _imeStatus = 'en';
  bool _hasControl = false;
  bool _hasEverControlled = false;
  bool _appInBackground = false;
  TransportKind _nativeKeepAliveTransport = TransportKind.none;
  String? _approvalIp;
  bool _vigemInstalled = false;
  SCapabilities? _serverCapabilities;
  TransportKind _activeTransport = TransportKind.none;

  // Getters
  ConnState get state => _state;
  String? get errorMessage => _errorMessage;
  String get imeStatus => _imeStatus;
  bool get hasControl => _hasControl;
  bool get hasEverControlled => _hasEverControlled;
  String? get approvalIp => _approvalIp;
  bool get isConnected => _state == ConnState.connected;
  bool get vigemInstalled => _vigemInstalled;
  SCapabilities? get serverCapabilities => _serverCapabilities;
  TransportKind get activeTransport => _activeTransport;
  bool isConnectedVia(TransportKind kind) =>
      _state == ConnState.connected && _activeTransport == kind;
  bool canUseTransport(TransportKind kind) => !_isLockedByOtherTransport(kind);

  /// Align liveness handling with the host lifecycle.
  ///
  /// Android/iOS may suspend Dart timers and EventChannel delivery while the
  /// process is backgrounded. During that window a missing downlink is not
  /// evidence that the desktop disappeared; pause only the mobile-side
  /// watchdog and resume it when the app returns to the foreground.
  void setAppBackgrounded(bool backgrounded) {
    if (_appInBackground == backgrounded) return;
    _appInBackground = backgrounded;
    if (!_hasControl) return;

    if (backgrounded) {
      _stopLivenessWatch();
    } else if (_activeTransport != TransportKind.wifi) {
      _startLivenessWatch();
    }
  }

  // =========================================================================
  // 连接管理
  // =========================================================================

  /// 连接到桌面端（当前: WebSocket 通道）
  Future<void> connect(String host, int port) async {
    if (_rejectIfLockedByOtherTransport(TransportKind.wifi)) return;

    _host = host;
    _port = port;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _errorMessage = null;
    _activeTransport = TransportKind.wifi;
    _state = ConnState.connecting;
    notifyListeners();

    try {
      _closeTransport(dispose: true);
      final ws = WsChannel();
      ws.onDisconnect = _onTransportDone;
      _transport = ws;
      _ownsTransport = true;
      _sessionGeneration = ws.sessionGeneration;
      _msgSub = ws.onMessage.listen(_onMessage);

      await ws.connect(host, port);
      // 连接成功后等待服务端推送 auth_required
    } catch (e) {
      _state = ConnState.error;
      _errorMessage = '连接失败: $e';
      _activeTransport = TransportKind.none;
      _releaseGlobalTransport();
      notifyListeners();
      _scheduleReconnect();
    }
  }

  /// 断开连接
  void disconnect() {
    unawaited(GameRumbleService.stop());
    NativeGamepadBridge.stop();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stopHeartbeat();
    _stopLivenessWatch();
    _stopTransportAckNudge();
    _transportAckConfirmed = false;
    _hasEverControlled = false; // 主动断开不重连
    if (_transport != null) {
      _sendText(CSessionDisconnect().encode());
    }
    _closeTransport();
    _state = ConnState.disconnected;
    _hasControl = false;
    _approvalIp = null;
    _activeTransport = TransportKind.none;
    _releaseGlobalTransport();
    notifyListeners();
  }

  // =========================================================================
  // 外部传输通道（USB/BLE 免认证直连）
  // =========================================================================

  /// 通过外部传输通道连接（USB/BLE），跳过认证直接获得控制权
  ///
  /// 与 [connect] 不同，此方法不创建内部 WsChannel，
  /// 而是使用调用方提供的已连接的 [channel]。
  bool connectTransport(
    TransportChannel channel,
    TransportKind kind, {
    bool waitForServerAck = false,
  }) {
    if (!identical(_transport, channel) &&
        _rejectIfLockedByOtherTransport(kind)) {
      channel.disconnect();
      return false;
    }

    if (identical(_transport, channel)) {
      _msgSub ??= channel.onMessage.listen(_onMessage);
      _errorMessage = null;
      _activeTransport = kind;
      _sessionGeneration = channel.sessionGeneration;
      _resetDiagMarkers();
      _claimGlobalTransport(kind);
      if (waitForServerAck) {
        _transportAckConfirmed = false;
        _hasControl = false;
        _state = ConnState.connecting;
        _beginTransportAck(kind);
      } else {
        _transportAckConfirmed = true;
        _hasControl = true;
        _hasEverControlled = true;
        _state = ConnState.connected;
        _startNativeKeepAlive(kind);
        _announceCapabilities();
      }
      notifyListeners();
      return true;
    }
    _closeTransport();
    _transport = channel;
    _ownsTransport = false;
    _msgSub = channel.onMessage.listen(_onMessage);

    _errorMessage = null;
    _activeTransport = kind;
    _sessionGeneration = channel.sessionGeneration;
    _resetDiagMarkers();
    _claimGlobalTransport(kind);
    if (waitForServerAck) {
      _transportAckConfirmed = false;
      _hasControl = false;
      _state = ConnState.connecting;
      _beginTransportAck(kind);
    } else {
      // USB/BLE 免认证，直接赋予控制权
      _transportAckConfirmed = true;
      _hasControl = true;
      _hasEverControlled = true;
      _state = ConnState.connected;
      _startNativeKeepAlive(kind);
      _announceCapabilities();
    }
    notifyListeners();
    return true;
  }

  void _sendTransportNudge() {
    try {
      final body = switch (_activeTransport) {
        TransportKind.ble => <String, dynamic>{
          'a': 'ble_hello',
          'v': 1,
          'nonce': _transportAckNonce,
        },
        _ => <String, dynamic>{
          'a': 'usb_hello',
          't': DateTime.now().millisecondsSinceEpoch,
        },
      };
      final payload = Uint8List.fromList(utf8.encode(jsonEncode(body)));
      _transport?.sendBinary(TlvCodec.encode(FrameType.control, payload));
    } catch (_) {}
  }

  void _beginTransportAck(TransportKind kind) {
    _transportAckConfirmed = false;
    _transportAckCompleter = Completer<void>();
    _transportAckNonce = kind == TransportKind.ble ? _newNonce() : null;
    _hasControl = false;
    _state = ConnState.connecting;
    _startTransportAckNudge();
  }

  Future<void> waitForTransportReady({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (_transportAckConfirmed && _state == ConnState.connected) return;
    final expectedTransport = _activeTransport;
    final waiter = _transportAckCompleter;
    if (waiter == null || expectedTransport == TransportKind.none) {
      throw StateError('传输通道尚未开始握手');
    }

    try {
      await waiter.future.timeout(timeout);
      if (!_transportAckConfirmed || _state != ConnState.connected) {
        throw StateError(_errorMessage ?? '传输通道在握手期间断开');
      }
    } on TimeoutException {
      if (_activeTransport == expectedTransport && !_transportAckConfirmed) {
        _stopTransportAckNudge();
        _state = ConnState.error;
        _hasControl = false;
        _errorMessage = '${_transportName(expectedTransport)}握手超时';
        _releaseGlobalTransport();
        _activeTransport = TransportKind.none;
        _closeTransport();
        notifyListeners();
      }
      rethrow;
    }
  }

  String _newNonce() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _startTransportAckNudge() {
    _stopTransportAckNudge();
    _sendTransportNudge();
    _transportAckTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (_transportAckConfirmed || _transport == null) {
        _stopTransportAckNudge();
        return;
      }
      _sendTransportNudge();
    });
  }

  void _stopTransportAckNudge() {
    _transportAckTimer?.cancel();
    _transportAckTimer = null;
  }

  // =========================================================================
  // 心跳（会话存活期）
  // =========================================================================

  /// 会话存活心跳：连接状态下每 500ms 向桌面发送一帧心跳 TLV。
  ///
  /// 桌面 USB 读循环的 liveness 看门狗依赖它判断手机是否失联（问题 1）：
  /// 手机进程被杀或退后台未告辞时，AOA 设备仍保持枚举但不产生数据，
  /// 心跳停止后桌面在 5 个周期内复位。
  ///
  /// v2 起心跳 payload 携带时钟同步字段（三传输通用，用于端到端延迟测量）：
  /// [8B p_send=本机 wall-clock micros][8B d_echo=最近收到的桌面心跳时间戳]
  /// [8B p_hold=收到桌面心跳到本次回发之间的持有 micros]
  void _startHeartbeat() {
    _stopHeartbeat();
    _heartbeatTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      // 心跳是两端 liveness 的保命线：任何构建/发送异常都不允许杀死定时器。
      try {
        if (!_hasControl) return;
        final transport = _transport;
        if (transport == null) return;
        final nowUs = DateTime.now().microsecondsSinceEpoch;
        final last = _lastDesktopHb;
        // 持有时间 = 本机回发时刻 - 收到桌面心跳时刻；时钟偏差可能为负，取 0。
        // 注意：Dart 的 0xFFFFFFFFFFFFFFFF 字面量按有符号解析为 -1，
        // 用它做 clamp 上界会抛 ArgumentError（曾导致心跳定时器崩溃、3 秒断连）。
        final holdUs = last == null
            ? 0
            : ((nowUs - last.$2) < 0 ? 0 : nowUs - last.$2);
        final payload = ByteData(24)
          ..setUint64(0, nowUs, Endian.big)
          ..setUint64(8, last?.$1 ?? 0, Endian.big)
          ..setUint64(16, holdUs, Endian.big);
        transport.sendBinary(
          TlvCodec.encode(FrameType.heartbeat, payload.buffer.asUint8List()),
        );
      } catch (_) {}
    });
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _lastDesktopHb = null;
  }

  // =========================================================================
  // 下行 liveness（桌面失联检测，问题 2）
  // =========================================================================

  /// 桌面进程被硬杀时发不出断开帧，USB/BLE 的读也不会产生 EOF；
  /// 依靠下行心跳的静默超时把「桌面失联」映射到统一被动断连入口。
  ///
  /// 用 tick 计数而非墙钟：每个 500ms tick 检查上一个 tick 内是否收到任何
  /// 下行帧（心跳或业务帧），连续 5 个 tick 无下行（约 2.5s）即判定桌面失联。
  static const int _livenessMissedTicksLimit = 5;
  static const Duration _livenessCheckInterval = Duration(milliseconds: 500);

  void _startLivenessWatch() {
    _stopLivenessWatch();
    _downlinkSeenSinceLastTick = true;
    _missedLivenessTicks = 0;
    _livenessTimer = Timer.periodic(_livenessCheckInterval, (_) {
      if (!_hasControl || _activeTransport == TransportKind.wifi) {
        _downlinkSeenSinceLastTick = true;
        return;
      }
      if (_downlinkSeenSinceLastTick) {
        _downlinkSeenSinceLastTick = false;
        _missedLivenessTicks = 0;
        return;
      }
      _missedLivenessTicks += 1;
      if (_missedLivenessTicks >= _livenessMissedTicksLimit) {
        // 桌面失联：走统一被动断连入口（复用 alert 与导航复位）
        _handlePassiveDisconnect(reason: '连接已断开');
      }
    });
  }

  void _stopLivenessWatch() {
    _livenessTimer?.cancel();
    _livenessTimer = null;
  }

  bool _isLockedByOtherTransport(TransportKind requested) {
    final owner = _globalTransportOwner;
    if (owner != null && !identical(owner, this)) return true;
    if (_globalActiveTransport != TransportKind.none &&
        _globalActiveTransport != requested) {
      return true;
    }
    return _state == ConnState.connected &&
        _activeTransport != TransportKind.none &&
        _activeTransport != requested;
  }

  bool _rejectIfLockedByOtherTransport(TransportKind requested) {
    if (!_isLockedByOtherTransport(requested)) return false;
    final active = _globalActiveTransport != TransportKind.none
        ? _globalActiveTransport
        : _activeTransport;
    _errorMessage =
        '当前已通过 ${_transportName(active)} 连接，请先断开后再使用 ${_transportName(requested)}。';
    notifyListeners();
    return true;
  }

  void _claimGlobalTransport(TransportKind kind) {
    _globalTransportOwner = this;
    _globalActiveTransport = kind;
    NativeGamepadBridge.attach(
      onFrame: _sendNativeGamepadFrame,
      onMotionFrame: _sendNativeMotionFrame,
      onTouchFrame: _sendNativeTouchFrame,
      onClosed: _onNativeGamepadClosed,
      onRateSample: _onNativeRateSample,
    );
  }

  void _releaseGlobalTransport() {
    if (identical(_globalTransportOwner, this)) {
      final keepAliveTransport = _nativeKeepAliveTransport;
      _nativeKeepAliveTransport = TransportKind.none;
      if (keepAliveTransport != TransportKind.none) {
        unawaited(
          NativeGamepadBridge.setConnectionKeepAlive(
            enabled: false,
            transport: keepAliveTransport.nativeValue,
          ),
        );
      }
      unawaited(NativeGamepadBridge.stopWifiUdp());
      NativeGamepadBridge.detach();
      _globalTransportOwner = null;
      _globalActiveTransport = TransportKind.none;
    }
  }

  void _startNativeKeepAlive(TransportKind kind) {
    if (kind != TransportKind.wifi && kind != TransportKind.usb) return;
    if (_nativeKeepAliveTransport == kind) return;
    _nativeKeepAliveTransport = kind;
    unawaited(
      NativeGamepadBridge.setConnectionKeepAlive(
        enabled: true,
        transport: kind.nativeValue,
      ),
    );
  }

  String _transportName(TransportKind kind) {
    switch (kind) {
      case TransportKind.wifi:
        return '局域网';
      case TransportKind.usb:
        return 'USB';
      case TransportKind.ble:
        return '蓝牙';
      case TransportKind.none:
        return '未连接';
    }
  }

  // =========================================================================
  // 消息发送
  // =========================================================================

  /// 发送 PIN 认证 (JSON 文本帧)
  void sendPin(String pin) {
    _sendText(CAuth(pin).encode());
  }

  /// 发送设备审批响应 (JSON 文本帧)
  void sendApproval(String r) {
    _sendText(CApprovalResp(r).encode());
    _approvalIp = null;
    notifyListeners();
  }

  /// 请求检测 ViGEmBus 驱动状态 (JSON 文本帧)
  void requestVigemCheck() {
    _sendText(CVigemCheck().encode());
  }

  void _announceCapabilities() {
    final transport = _transport;
    sendMessage(
      CCapabilities(
        bleFastRecord: transport is BleChannel,
        bleMtu: transport is BleChannel ? transport.mtu : null,
        blePhy: transport is BleChannel ? transport.preferredPhy : null,
      ),
    );
  }

  /// 发送控制消息 — JSON 文本帧（带 hasControl 守卫）
  void sendMessage(ClientMsg msg) {
    if (!_hasControl) return;
    _sendText(msg.encode());
  }

  /// 发送控制消息 — TLV 二进制帧（带 hasControl 守卫）
  ///
  /// 用于高频数据（手柄状态、触控板移动等）
  void sendBinaryMsg(ClientMsg msg) {
    if (!_hasControl) return;
    // 检查消息是否支持二进制编码
    if (msg is CGamepadState) {
      _sendBinary(msg.encodeTlv());
    } else if (msg is CMove) {
      _sendBinary(msg.encodeTlv());
    } else if (msg is CScroll) {
      _sendBinary(msg.encodeTlv());
    } else {
      // 不支持二进制的消息回退到 JSON
      _sendText(msg.encode());
    }
  }

  void sendTouchSample(TouchSampleV1 sample) {
    if (!_hasControl) return;
    final frame = sample.encodeTlv();
    if (frame != null) _sendBinary(frame);
  }

  void _sendText(String data) {
    _transport?.sendText(data);
  }

  void _sendBinary(Uint8List data) {
    _transport?.sendBinary(data);
    _diagFirstSend();
  }

  bool _diagFirstSendSent = false;

  void _diagFirstSend() {
    if (_diagFirstSendSent) return;
    _diagFirstSendSent = true;
    _sendDiag('first_send transport=${_activeTransport.nativeValue}');
  }

  void _resetDiagMarkers() {
    _diagFirstSendSent = false;
  }

  void _sendNativeGamepadFrame(Uint8List frame) {
    // v2 帧 = 24B（尾部 8B 时间戳），v1 帧 = 16B；兼容两者。
    if (!_hasControl || frame.length < 16 || frame[0] != FrameType.gamepad) {
      return;
    }
    _sendBinary(frame);
  }

  void _sendNativeMotionFrame(Uint8List frame) {
    if (!_hasControl ||
        frame.length != 3 + MotionSampleV1.payloadLength ||
        frame[0] != FrameType.motion) {
      return;
    }
    _sendBinary(frame);
  }

  void _sendNativeTouchFrame(Uint8List frame) {
    if (!_hasControl ||
        frame.length != 3 + TouchSampleV1.payloadLength ||
        frame[0] != FrameType.touch) {
      return;
    }
    _sendBinary(frame);
  }

  void _onNativeGamepadClosed() {
    sendMessage(CGamepadDisconnect());
  }

  /// 手机源采样速率上报（Kotlin 每 ~2s 回调一次，诊断页自证链路零损耗）
  void _onNativeRateSample(int hz) {
    if (!_hasControl || hz < 0) return;
    try {
      _sendText(CSrcRate(hz).encode());
    } catch (_) {}
  }

  // =========================================================================
  // 消息处理
  // =========================================================================

  /// 手机端时间线 diag 帧：带着本端毫秒时间戳发给桌面（桌面记录到 usb.log）。
  /// 用于问题 3 诊断——上行被卡时帧会按序排队，泄洪后仍可还原卡点窗口。
  void _sendDiag(String event) {
    try {
      _sendText(
        '{"a":"diag","e":"$event","t":${DateTime.now().millisecondsSinceEpoch}}',
      );
    } catch (_) {}
  }

  void _onMessage(TransportMessage msg) {
    // 任何下行消息都证明桌面存活（桌面端会每 500ms 发送下行心跳）
    _downlinkSeenSinceLastTick = true;
    final nowMs = DateTime.now();
    if (msg is BinaryMessage &&
        msg.data.isNotEmpty &&
        msg.data.length >= 3 &&
        msg.data[0] == FrameType.control) {
      try {
        final json = jsonDecode(utf8.decode(msg.data.sublist(3)));
        if (json is Map && json['a'] == 'ctrl_ok') {
          debugPrint(
            '[NPLife] ctrl_ok received at ${nowMs.millisecondsSinceEpoch} '
            '(sinceEpoch=${nowMs.millisecondsSinceEpoch})',
          );
        }
      } catch (_) {}
    }
    // 下行心跳携带桌面 wall-clock 时间戳（v2，11B 帧）：记录用于时钟同步。
    if (msg is BinaryMessage &&
        msg.data.length >= 11 &&
        msg.data[0] == FrameType.heartbeat) {
      final payload = msg.data.sublist(3);
      if (payload.length >= 8) {
        final ts = ByteData.sublistView(payload).getUint64(0, Endian.big);
        _lastDesktopHb = (ts, DateTime.now().microsecondsSinceEpoch);
      }
    }
    switch (msg) {
      case TextMessage(:final data):
        Map<String, dynamic> json;
        try {
          json = jsonDecode(data) as Map<String, dynamic>;
        } catch (_) {
          return;
        }
        final serverMsg = ServerMsg.fromJson(json);
        _handleServerMsg(serverMsg);

      case BinaryMessage(:final data):
        // 解码 TLV 帧（USB/BLE 通道的下行消息）
        final decoded = TlvCodec.decode(data);
        if (decoded == null) return;
        if (decoded.type == FrameType.control ||
            decoded.type == FrameType.system) {
          // 控制帧/系统帧：payload 是 JSON
          try {
            final jsonStr = String.fromCharCodes(decoded.payload);
            final json = jsonDecode(jsonStr) as Map<String, dynamic>;
            final serverMsg = ServerMsg.fromJson(json);
            _handleServerMsg(serverMsg);
          } catch (_) {}
        } else if (decoded.type == FrameType.rumble &&
            _activeTransport != TransportKind.usb) {
          GameRumbleService.enqueue(decoded.payload);
        }

      case TransportClosedMessage(:final reason, :final sessionGeneration):
        // 旧会话迟到的关闭事件：不能清理新会话
        if (sessionGeneration != null &&
            sessionGeneration != _sessionGeneration) {
          return;
        }
        _handlePassiveDisconnect(reason: reason);
    }
  }

  void _handleServerMsg(ServerMsg msg) {
    switch (msg) {
      case SAuthRequired():
        _state = ConnState.waitingAuth;
        _errorMessage = null;
        notifyListeners();

      case SAuthFail():
        _errorMessage = '配对码错误，请重试';
        notifyListeners();

      case SCtrlOk(:final transport, :final nonce):
        if (_activeTransport == TransportKind.ble &&
            (transport != TransportKind.ble.nativeValue ||
                nonce != _transportAckNonce)) {
          return;
        }
        _transportAckConfirmed = true;
        _stopTransportAckNudge();
        final nextTransport = _activeTransport == TransportKind.none
            ? TransportKind.wifi
            : _activeTransport;
        final changed =
            !_hasControl ||
            _state != ConnState.connected ||
            _activeTransport != nextTransport ||
            _errorMessage != null;
        _hasControl = true;
        _hasEverControlled = true;
        _state = ConnState.connected;
        _errorMessage = null;
        _activeTransport = nextTransport;
        _claimGlobalTransport(_activeTransport);
        ConnectionRecovery.resetForNewSession();
        _startNativeKeepAlive(_activeTransport);
        _startHeartbeat();
        if (!_appInBackground) _startLivenessWatch();
        _announceCapabilities();
        _sendDiag('connected transport=${_activeTransport.nativeValue}');
        final ackCompleter = _transportAckCompleter;
        if (ackCompleter != null && !ackCompleter.isCompleted) {
          ackCompleter.complete();
        }
        if (changed) notifyListeners();

      case SWait(:final reason):
        _hasControl = false;
        _approvalIp = null;
        switch (reason) {
          case 'kicked':
          case 'server_stopped':
            // 桌面主动发起的终止：走统一被动断连入口（复用现有 alert 与导航复位）。
            // 若会话尚未取得控制权（connecting），只复位状态，不弹「已断开连接」。
            // 服务端明确终止不安排自动重连。
            _handlePassiveDisconnect(
              reason: reason == 'kicked' ? '已被新设备接管' : '服务端已停止',
              closeTransport: true,
              allowReconnect: false,
            );
          case 'rejected':
            _state = ConnState.error;
            _errorMessage = '连接被拒绝';
            _closeTransport();
            notifyListeners();
          case 'timeout':
            _state = ConnState.error;
            _errorMessage = '等待超时';
            _closeTransport();
            notifyListeners();
          case 'busy':
            _state = ConnState.error;
            _errorMessage = '已有设备正在等待';
            _closeTransport();
            notifyListeners();
          default:
            // null = 等待审批中
            _state = ConnState.waitingApproval;
            _errorMessage = null;
            notifyListeners();
        }
        break;

      case SApprovalReq(:final ip):
        _approvalIp = ip;
        notifyListeners();

      case SImeInit(:final status):
        _imeStatus = status.toLowerCase();
        notifyListeners();

      case SVigemStatus(:final installed):
        _vigemInstalled = installed;
        notifyListeners();

      case SCapabilities():
        _serverCapabilities = msg;
        if (_activeTransport == TransportKind.wifi && msg.udpFastPath) {
          unawaited(_configureWifiUdp(msg));
        }
        notifyListeners();

      case SUnknown():
        break;
    }
  }

  Future<void> _configureWifiUdp(SCapabilities capabilities) async {
    final host = _host;
    final port = capabilities.udpPort;
    final token = capabilities.udpToken;
    if (!_hasControl ||
        _activeTransport != TransportKind.wifi ||
        host == null ||
        port == null ||
        token == null) {
      return;
    }
    final configured = await NativeGamepadBridge.configureWifiUdp(
      host: host,
      port: port,
      token: token,
    );
    if (configured &&
        (!_hasControl || _activeTransport != TransportKind.wifi)) {
      await NativeGamepadBridge.stopWifiUdp();
    }
  }

  // =========================================================================
  // 连接生命周期
  // =========================================================================

  /// 传输通道断开时的回调（由 onMessage stream 关闭触发）
  void _onTransportDone({String? reason}) {
    _handlePassiveDisconnect(reason: reason);
  }

  /// 统一被动断连入口（三传输共用）。
  ///
  /// 职责：停震动/原生采样 -> 清空会话状态与传输 -> 释放全局所有权 ->
  /// 决定状态与错误信息 -> 会话曾活跃时通知 [ConnectionRecovery]
  /// （导航复位 + 复用现有「已断开连接」alert）。
  ///
  /// 幂等：重复调用时 `wasActive` 为 false，不会重复弹提示；
  /// 旧会话迟到事件由调用方用 session generation 过滤。
  void _handlePassiveDisconnect({
    String? reason,
    bool closeTransport = false,
    bool allowReconnect = true,
  }) {
    final closeCode = _transport?.closeCode;
    final wasActive = _hasControl || _state == ConnState.connected;
    _stopHeartbeat();
    _stopLivenessWatch();
    unawaited(GameRumbleService.stop());
    NativeGamepadBridge.stop();
    final transport = _transport;
    _transport = null;
    _ownsTransport = false;
    _transportAckConfirmed = false;
    final ackCompleter = _transportAckCompleter;
    if (ackCompleter != null && !ackCompleter.isCompleted) {
      ackCompleter.complete();
    }
    _transportAckCompleter = null;
    _transportAckNonce = null;
    _stopTransportAckNudge();
    _releaseGlobalTransport();
    _activeTransport = TransportKind.none;
    _msgSub?.cancel();
    _msgSub = null;

    // 根据 close code / reason 决定状态与错误信息
    switch (closeCode) {
      case 4001: // 被新设备接管
        _hasControl = false;
        _state = ConnState.disconnected;
        _errorMessage = '已被新设备接管';
        break;
      case 4002: // 拒绝/超时/忙
        _hasControl = false;
        _state = ConnState.error;
        // errorMessage 已在 wait 消息中设置
        break;
      case 4003: // 认证失败
        _state = ConnState.error;
        _errorMessage = '认证失败';
        break;
      case 1000: // 服务端正常关闭
        _hasControl = false;
        _state = ConnState.disconnected;
        _errorMessage = '服务端已停止';
        break;
      default:
        _hasControl = false;
        if (_state != ConnState.disconnected) {
          _state = ConnState.disconnected;
          _errorMessage = reason ?? '连接已断开';
        }
        if (allowReconnect) {
          _scheduleReconnect();
        }
        break;
    }

    if (closeTransport) {
      transport?.disconnect();
    }

    if (wasActive) {
      ConnectionRecovery.notifyPassiveDisconnect();
    }
    notifyListeners();
  }

  void _closeTransport({bool dispose = false}) {
    _transportAckConfirmed = false;
    final ackCompleter = _transportAckCompleter;
    if (ackCompleter != null && !ackCompleter.isCompleted) {
      ackCompleter.complete();
    }
    _transportAckCompleter = null;
    _transportAckNonce = null;
    final transport = _transport;
    final ownsTransport = _ownsTransport;
    _msgSub?.cancel();
    _msgSub = null;
    _transport = null;
    _ownsTransport = false;
    if (transport == null) return;
    if (dispose || ownsTransport) {
      transport.dispose();
    } else {
      transport.disconnect();
    }
  }

  // =========================================================================
  // 重连逻辑
  // =========================================================================

  void _scheduleReconnect() {
    if (!_hasEverControlled || _host == null || _port == null) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 2), () {
      if (_state != ConnState.connected && _host != null && _port != null) {
        connect(_host!, _port!);
      }
    });
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _stopHeartbeat();
    _stopLivenessWatch();
    _stopTransportAckNudge();
    _releaseGlobalTransport();
    _closeTransport(dispose: true);
    super.dispose();
  }
}
