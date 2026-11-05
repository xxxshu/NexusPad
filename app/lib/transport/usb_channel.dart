import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';

import '../codec/frame_types.dart';
import '../codec/tlv_codec.dart';
import 'transport.dart';

/// USB AOA 传输通道实现
///
/// 通过 MethodChannel 与 Android 原生 UsbHostPlugin 通信
class UsbChannel implements TransportChannel {
  static const _methodChannel = MethodChannel('com.nexuspad.usb');
  static const _eventChannel = EventChannel('com.nexuspad.usb/stream');
  static const _maxPendingMessages = 64;

  late final StreamController<TransportMessage> _controller;
  final List<TransportMessage> _pendingMessages = <TransportMessage>[];
  StreamSubscription? _eventSub;
  bool _closedNotified = false;
  int _openGeneration = 0;
  Uint8List _rxBuffer = Uint8List(0);

  TransportState _state = TransportState.disconnected;

  UsbChannel() {
    _controller = StreamController<TransportMessage>.broadcast(
      onListen: _flushPendingMessages,
    );
  }

  @override
  TransportState get state => _state;

  @override
  int get sessionGeneration => _openGeneration;

  @override
  Stream<TransportMessage> get onMessage => _controller.stream;

  @override
  int? get closeCode => null; // USB 没有 close code 概念

  @override
  Future<void> connect(String host, int port) async {
    // USB 连接不需要 host/port，参数被忽略
    // 连接流程由外部（ConnectionScreen）通过专用方法控制
  }

  /// 检查是否有 AOA 设备连接
  Future<Map<String, dynamic>?> getAccessory() async {
    try {
      final result = await _methodChannel.invokeMethod('getAccessory');
      return _normalizeMap(result);
    } catch (e) {
      return null;
    }
  }

  Future<bool> isNativeConnected() async {
    try {
      final result = await _methodChannel.invokeMethod('isConnected');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic>? _normalizeMap(dynamic value) {
    if (value == null) return null;
    if (value is! Map) return null;
    return value.map((key, value) {
      return MapEntry(key.toString(), _normalizeValue(value));
    });
  }

  dynamic _normalizeValue(dynamic value) {
    if (value is Map) return _normalizeMap(value);
    if (value is List) {
      return value.map(_normalizeValue).toList(growable: false);
    }
    return value;
  }

  /// 请求 USB 权限
  Future<bool> requestPermission() async {
    try {
      final result = await _methodChannel.invokeMethod('requestPermission');
      return result == true;
    } catch (e) {
      return false;
    }
  }

  /// 打开 AOA Accessory 并建立读写流
  ///
  /// 成功后自动开始监听 EventChannel 数据
  Future<bool> openAccessory() async {
    if (_state == TransportState.connected) {
      return true;
    }
    try {
      _openGeneration += 1;
      _closedNotified = false;
      _rxBuffer = Uint8List(0);
      _startListening();

      final result = await _methodChannel.invokeMethod('openAccessory');
      if (result == true) {
        _state = TransportState.connected;
        return true;
      }
      _eventSub?.cancel();
      _eventSub = null;
      _state = TransportState.error;
      return false;
    } catch (e) {
      _eventSub?.cancel();
      _eventSub = null;
      _state = TransportState.error;
      return false;
    }
  }

  /// 完整的 USB 连接流程：检测 → 权限 → 打开
  Future<bool> connectUsb() async {
    _state = TransportState.connecting;

    // 1. 检测 AOA 设备
    final accessory = await getAccessory();
    if (accessory == null) {
      _state = TransportState.error;
      return false;
    }

    // 2. 请求权限
    final granted = await requestPermission();
    if (!granted) {
      _state = TransportState.error;
      return false;
    }

    // 3. 打开 Accessory
    return openAccessory();
  }

  void _startListening() {
    _eventSub?.cancel();
    _eventSub = _eventChannel.receiveBroadcastStream().listen(
      (data) {
        if (data is Uint8List) {
          _ingestUsbBytes(data);
        } else if (data is List) {
          _ingestUsbBytes(Uint8List.fromList(data.cast<int>()));
        }
      },
      onError: (error) {
        _markDisconnected(error.toString());
      },
      onDone: () {
        _markDisconnected('USB accessory closed');
      },
    );
  }

  void _ingestUsbBytes(Uint8List chunk) {
    if (chunk.isEmpty || _controller.isClosed) return;

    final combined = Uint8List(_rxBuffer.length + chunk.length);
    combined.setRange(0, _rxBuffer.length, _rxBuffer);
    combined.setRange(_rxBuffer.length, combined.length, chunk);

    var offset = 0;
    while (offset < combined.length) {
      final decoded = TlvCodec.decode(combined, offset: offset);
      if (decoded == null) break;

      final frameEnd = offset + decoded.consumed;
      _emitMessage(
        BinaryMessage(Uint8List.fromList(combined.sublist(offset, frameEnd))),
      );
      offset = frameEnd;
    }

    if (offset == combined.length) {
      _rxBuffer = Uint8List(0);
      return;
    }

    _rxBuffer = Uint8List.fromList(combined.sublist(offset));
    if (_rxBuffer.length > TlvCodec.headerSize + 65535) {
      _rxBuffer = Uint8List(0);
      _markDisconnected('USB frame stream out of sync');
    }
  }

  void _emitMessage(TransportMessage message) {
    if (_controller.isClosed) return;
    if (_controller.hasListener) {
      _controller.add(message);
      return;
    }

    _pendingMessages.add(message);
    if (_pendingMessages.length > _maxPendingMessages) {
      _pendingMessages.removeRange(
        0,
        _pendingMessages.length - _maxPendingMessages,
      );
    }
  }

  void _flushPendingMessages() {
    if (_pendingMessages.isEmpty || _controller.isClosed) return;
    final messages = List<TransportMessage>.of(_pendingMessages);
    _pendingMessages.clear();
    scheduleMicrotask(() {
      if (_controller.isClosed || !_controller.hasListener) return;
      for (final message in messages) {
        _controller.add(message);
      }
    });
  }

  void _markDisconnected([String? reason]) {
    if (_closedNotified) return;
    _closedNotified = true;
    final generation = _openGeneration;
    _eventSub?.cancel();
    _eventSub = null;
    _rxBuffer = Uint8List(0);
    _pendingMessages.clear();
    _state = TransportState.disconnected;
    _invokeIgnoringErrors('close');
    if (!_controller.isClosed) {
      _controller.add(TransportClosedMessage(reason, generation));
    }
  }

  @override
  void disconnect() {
    _eventSub?.cancel();
    _eventSub = null;
    _rxBuffer = Uint8List(0);
    _pendingMessages.clear();
    _state = TransportState.disconnected;
    _invokeIgnoringErrors('close');
  }

  @override
  void sendText(String data) {
    // USB 通道不直接发送文本，所有数据通过 sendBinary 以 TLV 帧发送
    // 如果需要发送 JSON，应先包装成 TLV 帧再发送
    final payload = Uint8List.fromList(utf8.encode(data));
    sendBinary(TlvCodec.encode(FrameType.control, payload));
  }

  @override
  void sendBinary(Uint8List data) {
    if (_state == TransportState.connected) {
      _invokeIgnoringErrors('writeData', data);
    }
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _eventSub = null;
    _rxBuffer = Uint8List(0);
    _pendingMessages.clear();
    _controller.close();
    _invokeIgnoringErrors('close');
  }

  void _invokeIgnoringErrors(String method, [Object? arguments]) {
    unawaited(
      _methodChannel.invokeMethod<Object?>(method, arguments).then<void>(
        (_) {},
        onError: (Object _, StackTrace __) {},
      ),
    );
  }
}
