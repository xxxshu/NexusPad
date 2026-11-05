import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/models/protocol.dart';

void main() {
  test('BLE fragments reassemble a downlink frame at default MTU', () {
    final payload = Uint8List.fromList(
      List<int>.generate(90, (index) => index),
    );
    final fragments = BleFragmentV1.encode(
      payload,
      maxPayload: 20,
      messageId: 0x31,
    );
    expect(fragments, everyElement(hasLength(lessThanOrEqualTo(20))));

    final decoder = BleFragmentV1Decoder();
    Uint8List? complete;
    for (final fragment in fragments) {
      complete = decoder.push(fragment) ?? complete;
    }
    expect(complete, payload);
  });

  test('BLE fragment decoder rejects a mismatched message id', () {
    final decoder = BleFragmentV1Decoder();
    expect(decoder.push(<int>[0x08, 1, 1, 10]), isNull);
    expect(decoder.push(<int>[0x08, 2, 2, 11]), isNull);
  });
}
