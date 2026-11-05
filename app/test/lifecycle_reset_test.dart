import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/codec/frame_types.dart';
import 'package:nexuspad_app/codec/tlv_codec.dart';
import 'package:nexuspad_app/services/connection_recovery.dart';
import 'package:nexuspad_app/services/ws_service.dart';
import 'package:nexuspad_app/screens/connection_screen.dart';
import 'package:nexuspad_app/screens/gamepad_screen.dart';
import 'package:nexuspad_app/transport/transport.dart';

/// 统一被动断连入口（WsService + ConnectionRecovery）的幂等与代际测试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  int notices = 0;
  setUp(() {
    notices = 0;
    ConnectionRecovery.showDisconnectedNotice = () => notices++;
    ConnectionRecovery.resetForNewSession();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('vibration'),
          (call) async => null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.nexuspad.gamepad/native'),
          (call) async => null,
        );
  });
  tearDown(() {
    ConnectionRecovery.showDisconnectedNotice = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('vibration'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.nexuspad.gamepad/native'),
          null,
        );
  });

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ConnectionRecovery.navigatorKey,
        home: const Scaffold(body: SizedBox()),
      ),
    );
  }

  testWidgets('passive transport close after connect notifies recovery once', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(3);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    channel.emitClosed('EOF', generation: 3);
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(service.hasControl, isFalse);
    expect(notices, 1);

    // 重复关闭事件（同代际）不会再触发提示
    channel.emitClosed('EOF again', generation: 3);
    await tester.pump();
    expect(notices, 1);
  });

  testWidgets('late close event from an older session generation is ignored', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(5);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    // 旧会话（generation 4）迟到的关闭事件不得清理新会话
    channel.emitClosed('stale', generation: 4);
    await tester.pump();
    expect(service.state, ConnState.connected);
    expect(service.hasControl, isTrue);
    expect(notices, 0);

    // 当前代际的关闭事件正常生效
    channel.emitClosed('current', generation: 5);
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(notices, 1);
  });

  testWidgets('server_stopped while connected resets state and notifies once', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    channel.addControl({'a': 'wait', 'reason': 'server_stopped'});
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(service.errorMessage, '服务端已停止');
    expect(notices, 1);
    expect(channel.disconnected, isTrue, reason: 'server_stopped 应关闭底层通道');
  });

  testWidgets('server_stopped during ack wait resets without a notice', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    expect(service.state, ConnState.connecting);

    // 尚未获得控制权时被服务端终止：复位但不弹「已断开连接」
    channel.addControl({'a': 'wait', 'reason': 'server_stopped'});
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(service.errorMessage, '服务端已停止');
    expect(notices, 0);
  });

  testWidgets('active disconnect does not trigger the passive notice', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    service.disconnect();
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(notices, 0, reason: '主动断开不应弹「已断开连接」');
  });

  testWidgets('temporary background states keep the active session', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = _TrackingWsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.wifi,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    await tester.pumpWidget(
      MaterialApp(home: ConnectionScreen(wsService: service)),
    );
    await tester.pump();

    for (final state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
      expect(service.state, ConnState.connected, reason: '$state 不应主动结束活动会话');
    }
    expect(service.disconnectCalls, 0);
    // Returning to the foreground resumes USB probing without changing the
    // already-owned session.
    expect(service.state, ConnState.connected);
    service.disconnect();
    await tester.pump();
  });

  testWidgets('detached ends the active session exactly once', (tester) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = _TrackingWsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.wifi,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(home: ConnectionScreen(wsService: service)),
    );
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(service.disconnectCalls, 1);

    // Flutter/host teardown may report detached more than once; cleanup is
    // idempotent and must not send another active-disconnect sequence.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await tester.pump();
    expect(service.disconnectCalls, 1);
  });

  testWidgets('gamepad background keeps the session and route', (tester) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.wifi,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();

    await tester.pumpWidget(
      MaterialApp(
        home: GamepadScreen(wsService: service, mode: 'xbox'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(GamepadScreen), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(service.state, ConnState.connected);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(service.state, ConnState.connected);
    expect(find.byType(GamepadScreen), findsOneWidget);
    service.disconnect();
    await tester.pump();
  });

  testWidgets('background pauses mobile liveness until the app resumes', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    service.setAppBackgrounded(true);
    await tester.pump(const Duration(seconds: 3));
    expect(service.state, ConnState.connected);

    service.setAppBackgrounded(false);
    await tester.pump(const Duration(seconds: 3));
    expect(service.state, ConnState.disconnected);
  });

  testWidgets('heartbeat flows while connected and stops after disconnect', (
    tester,
  ) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    // 连接后每 500ms 心跳一次（v2 心跳 = 27B：头 3B + 24B 时钟同步 payload）
    await tester.pump(const Duration(milliseconds: 500));
    final heartbeats = channel.sentBinary
        .where((f) => f.length == 27 && f[0] == FrameType.heartbeat)
        .toList();
    expect(heartbeats.length, greaterThanOrEqualTo(1), reason: '连接状态下应周期发送心跳帧');

    // 回归：下行心跳到达后（时钟同步激活），上行心跳必须继续。
    // 曾因 Dart 的 0xFFFFFFFFFFFFFFFF 字面量按有符号解析为 -1，
    // clamp 越界抛异常杀死心跳定时器 → 3 秒静默断连。
    channel.addHeartbeatWithTs(DateTime.now().microsecondsSinceEpoch);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    final heartbeatsAfterSync = channel.sentBinary
        .where((f) => f.length == 27 && f[0] == FrameType.heartbeat)
        .toList();
    expect(
      heartbeatsAfterSync.length,
      greaterThanOrEqualTo(3),
      reason: '时钟同步激活后心跳不得中断',
    );

    // 断开后心跳停止
    service.disconnect();
    await tester.pump();
    final countAfterStop = channel.sentBinary.length;
    await tester.pump(const Duration(seconds: 2));
    expect(channel.sentBinary.length, countAfterStop, reason: '断开后不得继续发送心跳');
  });

  testWidgets('desktop silence triggers passive disconnect', (tester) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    // 无下行数据：种子 tick 消化 ctrl_ok 后连续 5 个静默 tick（~2.5s）判定失联
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(service.state, ConnState.disconnected);
    expect(notices, 1, reason: '桌面失联应走统一被动断连入口并提示');
  });

  testWidgets('downlink frames keep the session alive', (tester) async {
    await pumpApp(tester);
    final channel = _FakeTransport(1);
    final service = WsService();
    addTearDown(service.dispose);

    service.connectTransport(
      channel,
      TransportKind.usb,
      waitForServerAck: true,
    );
    channel.addControl({'a': 'ctrl_ok'});
    await tester.pump();
    expect(service.state, ConnState.connected);

    // 桌面每 500ms 下行心跳：会话保持
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      channel.addHeartbeat();
    }
    expect(service.state, ConnState.connected);
    expect(notices, 0);

    // 主动断开结束会话（也负责清理周期定时器）
    service.disconnect();
    await tester.pump();
  });

  testWidgets('recovery latch resets when a new session gains control', (
    tester,
  ) async {
    await pumpApp(tester);
    ConnectionRecovery.notifyPassiveDisconnect();
    await tester.pump();
    expect(notices, 1);
    ConnectionRecovery.notifyPassiveDisconnect();
    await tester.pump();
    expect(notices, 1, reason: '同一会话内重复通知应被闩锁拦截');

    ConnectionRecovery.resetForNewSession();
    ConnectionRecovery.notifyPassiveDisconnect();
    await tester.pump();
    expect(notices, 2, reason: '新会话建立后允许再次提示');
  });
}

class _TrackingWsService extends WsService {
  int disconnectCalls = 0;

  @override
  void disconnect() {
    disconnectCalls++;
    super.disconnect();
  }
}

class _FakeTransport implements TransportChannel {
  final _messages = StreamController<TransportMessage>.broadcast(sync: true);
  final int _generation;
  final sentBinary = <Uint8List>[];
  bool disconnected = false;

  _FakeTransport([this._generation = 1]);

  @override
  int get sessionGeneration => _generation;

  void addControl(Map<String, dynamic> json) {
    _messages.add(
      BinaryMessage(
        TlvCodec.encode(
          FrameType.control,
          Uint8List.fromList(utf8.encode(jsonEncode(json))),
        ),
      ),
    );
  }

  void emitClosed(String? reason, {required int generation}) {
    _messages.add(TransportClosedMessage(reason, generation));
  }

  void addHeartbeat() {
    _messages.add(
      BinaryMessage(TlvCodec.encode(FrameType.heartbeat, Uint8List(0))),
    );
  }

  /// v2 下行心跳：携带桌面 wall-clock 时间戳（11B 帧）。
  void addHeartbeatWithTs(int tsMicros) {
    final payload = ByteData(8)..setUint64(0, tsMicros, Endian.big);
    _messages.add(
      BinaryMessage(
        TlvCodec.encode(FrameType.heartbeat, payload.buffer.asUint8List()),
      ),
    );
  }

  @override
  int? get closeCode => null;

  @override
  Stream<TransportMessage> get onMessage => _messages.stream;

  @override
  TransportState get state =>
      disconnected ? TransportState.disconnected : TransportState.connected;

  @override
  Future<void> connect(String host, int port) async {}

  @override
  void disconnect() {
    disconnected = true;
  }

  @override
  void dispose() {
    disconnected = true;
    _messages.close();
  }

  @override
  void sendBinary(Uint8List data) {
    sentBinary.add(Uint8List.fromList(data));
  }

  @override
  void sendText(String data) {}
}
