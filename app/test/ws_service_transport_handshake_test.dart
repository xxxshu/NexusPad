import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/codec/frame_types.dart';
import 'package:nexuspad_app/codec/tlv_codec.dart';
import 'package:nexuspad_app/services/ws_service.dart';
import 'package:nexuspad_app/transport/transport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'BLE becomes connected only after a matching nonce acknowledgement',
    () async {
      final channel = _FakeTransport();
      final service = WsService();
      addTearDown(service.dispose);

      expect(
        service.connectTransport(
          channel,
          TransportKind.ble,
          waitForServerAck: true,
        ),
        isTrue,
      );
      expect(service.state, ConnState.connecting);
      expect(service.hasControl, isFalse);

      final hello = channel.lastControlJson;
      expect(hello['a'], 'ble_hello');
      expect(hello['v'], 1);
      final nonce = hello['nonce'] as String;

      channel.addControl(<String, dynamic>{
        'a': 'ctrl_ok',
        'transport': 'ble',
        'nonce': 'wrong',
      });
      await Future<void>.delayed(Duration.zero);
      expect(service.state, ConnState.connecting);

      channel.addControl(<String, dynamic>{
        'a': 'ctrl_ok',
        'transport': 'ble',
        'nonce': nonce,
      });
      await service.waitForTransportReady();
      expect(service.state, ConnState.connected);
      expect(service.hasControl, isTrue);
    },
  );

  test('BLE handshake timeout closes the transport', () async {
    final channel = _FakeTransport();
    final service = WsService();
    addTearDown(service.dispose);
    service.connectTransport(
      channel,
      TransportKind.ble,
      waitForServerAck: true,
    );

    await expectLater(
      service.waitForTransportReady(timeout: const Duration(milliseconds: 10)),
      throwsA(isA<TimeoutException>()),
    );
    expect(service.state, ConnState.error);
    expect(service.hasControl, isFalse);
    expect(channel.disconnected, isTrue);
  });
}

class _FakeTransport implements TransportChannel {
  final _messages = StreamController<TransportMessage>.broadcast(sync: true);
  final sent = <Uint8List>[];
  bool disconnected = false;

  Map<String, dynamic> get lastControlJson {
    final frame = TlvCodec.decode(sent.last)!;
    return jsonDecode(utf8.decode(frame.payload)) as Map<String, dynamic>;
  }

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

  @override
  int? get closeCode => null;

  @override
  int get sessionGeneration => 0;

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
    sent.add(Uint8List.fromList(data));
  }

  @override
  void sendText(String data) {}
}
