import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../codec/frame_types.dart';
import '../codec/tlv_codec.dart';
import '../models/protocol.dart';
import 'ble_reconnect_policy.dart';
import 'ble_scan_identity.dart';
import 'transport.dart';

/// BLE 传输通道实现
///
/// 使用 flutter_blue_plus 连接桌面端 BLE GATT Server，
/// 通过 GATT Characteristics 交换 TLV 帧。
///
/// Service UUID: 4e5c0001-f2cb-4931-a20c-7b1981273948
/// TX (Notify): 4e5c0002-f2cb-4931-a20c-7b1981273948 (Server→Client)
/// RX (WriteNoRsp): 4e5c0003-f2cb-4931-a20c-7b1981273948 (Client→Server)
class BleChannel implements TransportChannel {
  // UUID 常量
  static final Guid serviceUuid = Guid("4e5c0001-f2cb-4931-a20c-7b1981273948");
  static final Guid txCharUuid = Guid("4e5c0002-f2cb-4931-a20c-7b1981273948");
  static final Guid rxCharUuid = Guid("4e5c0003-f2cb-4931-a20c-7b1981273948");

  final _controller = StreamController<TransportMessage>.broadcast();

  TransportState _state = TransportState.disconnected;
  BluetoothDevice? _device;
  BluetoothCharacteristic? _txChar; // Server→Client (Notify)
  BluetoothCharacteristic? _rxChar; // Client→Server (WriteNoRsp)
  StreamSubscription? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _connectionStateSub;
  int _mtu = 23; // BLE 默认 MTU
  final Queue<Uint8List> _controlWriteQueue = Queue<Uint8List>();
  Uint8List? _pendingGamepadFrame;
  Uint8List? _pendingMotionFrame;
  Uint8List? _pendingTouchFrame;
  int _highFrequencyCursor = 0;
  bool _writeLoopRunning = false;
  int _fragmentSequence = 0;
  int _connectionGeneration = 0;

  /// 会话代际：每次 GATT 连接递增；断开事件携带该代际供 WsService 幂等匹配。
  @override
  int get sessionGeneration => _connectionGeneration;

  final BleFragmentV1Decoder _downlinkFragmentDecoder = BleFragmentV1Decoder();
  String _preferredPhy = 'system-managed';

  @override
  TransportState get state => _state;

  @override
  Stream<TransportMessage> get onMessage => _controller.stream;

  @override
  int? get closeCode => null; // BLE 没有 close code

  // ─── 扫描 ────────────────────────────────────────────────

  /// 扫描包含 NexusPad Service 的 BLE 设备
  ///
  /// 返回扫描到的设备列表，超时 [timeout] 后停止。
  Future<List<BleLogicalDevice<BluetoothDevice>>> scan({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    // 检查蓝牙适配器状态
    final adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      throw Exception('蓝牙未开启');
    }

    // Subscribe before starting so a fast first advertisement cannot be lost.
    var results = <ScanResult>[];
    final sub = FlutterBluePlus.onScanResults.listen((scanResults) {
      results = List<ScanResult>.of(scanResults);
    });

    try {
      await FlutterBluePlus.startScan(
        timeout: timeout,
        withServices: [serviceUuid],
        continuousUpdates: true,
        removeIfGone: const Duration(seconds: 2),
      );
      await FlutterBluePlus.isScanning.where((scanning) => !scanning).first;
    } finally {
      await sub.cancel();
    }

    final bondedIds = <String>{};
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        bondedIds.addAll(
          (await FlutterBluePlus.bondedDevices).map((d) => d.remoteId.str),
        );
      } catch (_) {}
    }

    return groupBleObservations(
      results.map(
        (result) => BleAdvertisementObservation<BluetoothDevice>(
          endpoint: result.device,
          remoteId: result.device.remoteId.str,
          advertisedName: result.advertisementData.advName,
          platformName: result.device.platformName,
          serviceUuids: result.advertisementData.serviceUuids.map(
            (uuid) => uuid.str,
          ),
          manufacturerData: result.advertisementData.manufacturerData,
          serviceData: result.advertisementData.serviceData.map(
            (uuid, bytes) => MapEntry(uuid.str, bytes),
          ),
          connectable: result.advertisementData.connectable,
          rssi: result.rssi,
          lastSeen: result.timeStamp,
          bondStatus: bondedIds.contains(result.device.remoteId.str)
              ? BleBondStatus.bonded
              : BleBondStatus.none,
        ),
      ),
    );
  }

  // ─── 连接 ────────────────────────────────────────────────

  /// 连接到指定的 BLE 设备
  ///
  /// 流程: 连接 → 发现 Service → 订阅 TX Notify
  Future<void> connectDevice(BluetoothDevice device) async {
    Object? lastError;
    StackTrace? lastStackTrace;

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _connectDeviceOnce(device);
        return;
      } catch (error, stackTrace) {
        lastError = error;
        lastStackTrace = stackTrace;
        await _resetGattSession(disconnectDevice: true);

        final retry =
            attempt == 0 &&
            shouldRetryBleGattSetup(
              error,
              isAndroid: defaultTargetPlatform == TargetPlatform.android,
            );
        if (!retry) {
          _state = TransportState.error;
          Error.throwWithStackTrace(error, stackTrace);
        }

        // Android may report disconnect before its native GATT object is fully
        // released. Give that object time to close before opening a new one.
        await Future<void>.delayed(const Duration(milliseconds: 750));
      }
    }

    _state = TransportState.error;
    Error.throwWithStackTrace(lastError!, lastStackTrace!);
  }

  Future<void> _connectDeviceOnce(BluetoothDevice device) async {
    await _resetGattSession(disconnectDevice: true);
    final generation = ++_connectionGeneration;
    _state = TransportState.connecting;
    _controller.add(TextMessage('{"state":"connecting"}'));

    try {
      _device = device;
      _connectionStateSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected &&
            _state == TransportState.connected &&
            generation == _connectionGeneration &&
            identical(_device, device)) {
          unawaited(_handleRemoteDisconnect(device, generation));
        }
      });

      // 连接设备 (autoConnect=false: 直连，速度更快)
      // 配对弹窗可能导致短暂断开，由 UI 层提示用户重试
      await device.connect(
        timeout: const Duration(seconds: 15),
        autoConnect: false,
        mtu: null,
      );

      // Connect with the default MTU first, then negotiate link parameters after discovery.
      // The compact motion record still fits the 20-byte ATT payload when negotiation fails.
      _mtu = 23;

      // 发现服务
      final services = await device.discoverServices().timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw TimeoutException('BLE 服务发现超时'),
      );
      await _negotiateHighPerformanceLink(device);
      final service = services.firstWhere(
        (s) => s.uuid == serviceUuid,
        orElse: () => throw Exception('未找到 NexusPad BLE 服务'),
      );

      // 查找 TX 和 RX Characteristic
      for (final char in service.characteristics) {
        if (char.uuid == txCharUuid) {
          _txChar = char;
        } else if (char.uuid == rxCharUuid) {
          _rxChar = char;
        }
      }

      if (_txChar == null || _rxChar == null) {
        throw Exception('BLE 服务特征值缺失');
      }

      // 订阅 TX Notify (Server→Client)
      await _txChar!
          .setNotifyValue(true)
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () => throw TimeoutException('BLE 通知订阅超时'),
          );
      _notifySub = _txChar!.lastValueStream.listen((data) {
        if (generation != _connectionGeneration) return;
        if (data.isEmpty) return;
        if (data.first == FrameType.bleFragment) {
          final complete = _downlinkFragmentDecoder.push(data);
          if (complete != null) _controller.add(BinaryMessage(complete));
          return;
        }
        _controller.add(BinaryMessage(Uint8List.fromList(data)));
      });

      _state = TransportState.connected;
    } catch (_) {
      rethrow;
    }
  }

  Future<void> connectLogicalDevice(
    BleLogicalDevice<BluetoothDevice> logicalDevice,
  ) async {
    Object? lastError;
    final connectable = logicalDevice.candidates
        .where((candidate) => candidate.connectable)
        .toList();
    final candidates = connectable.isEmpty
        ? logicalDevice.candidates
        : connectable;

    for (final candidate in candidates) {
      try {
        await connectDevice(candidate.endpoint);
        return;
      } catch (error) {
        lastError = error;
      }
    }

    throw Exception(
      '无法连接 ${logicalDevice.displayName}: '
      '${lastError ?? '没有可用的 BLE 地址'}',
    );
  }

  @override
  Future<void> connect(String host, int port) async {
    // BLE 连接不使用 host/port，使用 connectDevice 代替
    throw UnsupportedError('BLE 连接请使用 connectDevice() 或 scanAndConnect()');
  }

  /// 扫描并连接第一个找到的 NexusPad 设备
  Future<void> scanAndConnect({
    Duration scanTimeout = const Duration(seconds: 5),
  }) async {
    final results = await scan(timeout: scanTimeout);
    if (results.isEmpty) {
      throw Exception('未发现 NexusPad 设备');
    }
    await connectLogicalDevice(results.first);
  }

  // ─── 数据发送 ────────────────────────────────────────────

  @override
  void sendText(String data) {
    final payload = Uint8List.fromList(utf8.encode(data));
    sendBinary(TlvCodec.encode(FrameType.control, payload));
  }

  @override
  void sendBinary(Uint8List data) {
    if (_state != TransportState.connected || _rxChar == null) return;

    final frame = Uint8List.fromList(data);
    if (_isGamepadFrame(frame)) {
      _pendingGamepadFrame = frame;
      if (frame[15] != 1) _pendingMotionFrame = null;
    } else if (_isMotionFrame(frame)) {
      _pendingMotionFrame = BleMotionRecordV1.encodeFromMotionTlv(frame);
    } else if (_isTouchFrame(frame)) {
      final decoded = TlvCodec.decode(frame);
      final sample = decoded == null
          ? null
          : TouchSampleV1.decodeBinary(decoded.payload);
      _pendingTouchFrame = sample == null
          ? null
          : BleTouchRecordV1.encode(sample);
    } else {
      _controlWriteQueue.addLast(frame);
    }
    _drainWriteQueue();
  }

  bool _isGamepadFrame(Uint8List data) {
    // v2 帧 = 24B（尾部 8B 时间戳），v1 帧 = 16B；兼容两者。
    return data.length >= 16 && data[0] == FrameType.gamepad;
  }

  bool _isMotionFrame(Uint8List data) {
    return data.length == 3 + 28 && data[0] == FrameType.motion;
  }

  bool _isTouchFrame(Uint8List data) {
    return data.length == 3 + TouchSampleV1.payloadLength &&
        data[0] == FrameType.touch;
  }

  Uint8List? _takeNextHighFrequencyFrame() {
    final pending = <Uint8List?>[
      _pendingGamepadFrame,
      _pendingMotionFrame,
      _pendingTouchFrame,
    ];
    for (var offset = 0; offset < pending.length; offset++) {
      final index = (_highFrequencyCursor + offset) % pending.length;
      final frame = pending[index];
      if (frame == null) continue;
      if (index == 0) _pendingGamepadFrame = null;
      if (index == 1) _pendingMotionFrame = null;
      if (index == 2) _pendingTouchFrame = null;
      _highFrequencyCursor = (index + 1) % pending.length;
      return frame;
    }
    return null;
  }

  Future<void> _negotiateHighPerformanceLink(BluetoothDevice device) async {
    try {
      await device.requestConnectionPriority(
        connectionPriorityRequest: ConnectionPriority.high,
      );
    } catch (_) {}
    try {
      await device.setPreferredPhy(
        txPhy: Phy.le2m.mask,
        rxPhy: Phy.le2m.mask,
        option: PhyCoding.noPreferred,
      );
      _preferredPhy = '2M';
    } catch (_) {
      _preferredPhy = 'system-managed';
    }
    try {
      _mtu = await device.requestMtu(517, predelay: 0);
    } catch (_) {
      _mtu = device.mtuNow < 23 ? 23 : device.mtuNow;
    }
  }

  Future<void> _drainWriteQueue() async {
    if (_writeLoopRunning) return;
    _writeLoopRunning = true;
    try {
      while (_state == TransportState.connected && _rxChar != null) {
        final Uint8List? data;
        if (_controlWriteQueue.isNotEmpty) {
          data = _controlWriteQueue.removeFirst();
        } else {
          data = _takeNextHighFrequencyFrame();
        }
        if (data == null) break;
        await _writePayload(data);
      }
    } catch (error) {
      _controller.add(
        TransportClosedMessage('BLE 写入失败: $error', _connectionGeneration),
      );
      disconnect();
    } finally {
      _writeLoopRunning = false;
      if ((_controlWriteQueue.isNotEmpty ||
              _pendingGamepadFrame != null ||
              _pendingMotionFrame != null ||
              _pendingTouchFrame != null) &&
          _state == TransportState.connected) {
        _drainWriteQueue();
      }
    }
  }

  Future<void> _writePayload(Uint8List data) async {
    final characteristic = _rxChar;
    if (characteristic == null) return;

    // BLE MTU 限制：每个 GATT 写入最大 payload = MTU - 3
    // 需要分片发送
    final maxPayload = _mtu - 3;
    if (maxPayload <= 0) return;

    if (data.length <= maxPayload) {
      await characteristic.write(data, withoutResponse: true);
    } else {
      final messageId = _fragmentSequence++ & 0xff;
      final fragments = BleFragmentV1.encode(
        data,
        maxPayload: maxPayload,
        messageId: messageId,
      );
      for (final fragment in fragments) {
        await characteristic.write(fragment, withoutResponse: true);
      }
    }
  }

  // ─── 断开连接 ────────────────────────────────────────────

  @override
  void disconnect() {
    _connectionGeneration++;
    _state = TransportState.disconnected;
    unawaited(_resetGattSession(disconnectDevice: true));
  }

  Future<void> _handleRemoteDisconnect(
    BluetoothDevice device,
    int generation,
  ) async {
    if (generation != _connectionGeneration || !identical(_device, device)) {
      return;
    }
    await _resetGattSession(disconnectDevice: false);
    _state = TransportState.disconnected;
    if (!_controller.isClosed) {
      _controller.add(TransportClosedMessage('BLE 连接已断开', generation));
    }
  }

  Future<void> _resetGattSession({required bool disconnectDevice}) async {
    final device = _device;
    final notifySub = _notifySub;
    final connectionStateSub = _connectionStateSub;

    _controlWriteQueue.clear();
    _pendingGamepadFrame = null;
    _pendingMotionFrame = null;
    _pendingTouchFrame = null;
    _highFrequencyCursor = 0;
    _fragmentSequence = 0;
    _downlinkFragmentDecoder.reset();
    _preferredPhy = 'system-managed';
    _notifySub = null;
    _connectionStateSub = null;
    _txChar = null;
    _rxChar = null;
    _device = null;

    await notifySub?.cancel();
    await connectionStateSub?.cancel();
    if (disconnectDevice && device != null) {
      try {
        await device.disconnect();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    disconnect();
    _controller.close();
  }

  // ─── 工具方法 ────────────────────────────────────────────

  /// 获取当前 MTU
  int get mtu => _mtu;

  String get preferredPhy => _preferredPhy;

  /// 获取已连接的设备
  BluetoothDevice? get device => _device;

  /// 检查蓝牙是否可用
  static Future<bool> isAvailable() async {
    try {
      final isSupported = await FlutterBluePlus.isSupported;
      if (!isSupported) return false;
      final adapterState = await FlutterBluePlus.adapterState.first;
      return adapterState == BluetoothAdapterState.on;
    } catch (_) {
      return false;
    }
  }

  /// 检查蓝牙权限状态
  static Future<bool> checkPermissions() async {
    try {
      // flutter_blue_plus 会自动处理权限请求
      // 这里只是检查适配器状态
      final adapterState = await FlutterBluePlus.adapterState.first;
      return adapterState == BluetoothAdapterState.on;
    } catch (_) {
      return false;
    }
  }
}
