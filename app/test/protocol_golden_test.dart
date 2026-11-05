import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/codec/tlv_codec.dart';
import 'package:nexuspad_app/models/protocol.dart';

void main() {
  const touchGoldenSample = TouchSampleV1(
    sequence: 0x01020304,
    sampleTimeMicros: 0x0102030405060708,
    slot1: Ds4TouchPointV1(active: true, trackingId: 0x2a, x: 0x6ab, y: 0x2cd),
    slot2: Ds4TouchPointV1(active: true, trackingId: 0x7f, x: 1919, y: 942),
    touchpadButtonDown: true,
  );

  test('gamepad frame keeps v1 state prefix and carries v2 timestamp', () {
    final encoded = CGamepadState(
      -1,
      -0.5,
      0.5,
      1,
      0.25,
      0.75,
      0xa55a,
    ).encodeTlv();

    // v2 帧 = 24B：头 3B + 13B 状态（v1 布局不变）+ 8B wall-clock 时间戳
    expect(encoded.length, 24);
    expect(
      encoded.sublist(0, 3),
      Uint8List.fromList(<int>[0x03, 0x00, 0x15]),
    );
    expect(
      encoded.sublist(3, 16),
      Uint8List.fromList(<int>[
        0x80, 0x01, 0xc0, 0x01, 0x3f, 0xff, 0x7f, 0xff, 0x3f, 0xbf, 0xa5, 0x5a,
        0x00,
      ]),
    );
    // 时间戳段为合理 wall-clock 值（> 1.7e15）
    final ts = ByteData.sublistView(encoded, 16).getUint64(0, Endian.big);
    expect(ts, greaterThan(1700000000000000));
  });

  test('MotionSampleV1 matches and decodes the cross-language vector', () {
    const sample = MotionSampleV1(
      sequence: 0x01020304,
      sampleTimeMicros: 0x0102030405060708,
      gyroX: 1,
      gyroY: -0.5,
      gyroZ: 0.25,
      accelX: 9.8125,
      accelY: -4,
      accelZ: 0.5,
      calibration: 2,
      precision: 1,
    );
    final encoded = sample.encodeTlv();
    expect(
      encoded,
      Uint8List.fromList(<int>[
        0x06,
        0x00,
        0x1c,
        0x01,
        0x03,
        0x01,
        0x02,
        0x03,
        0x04,
        0x01,
        0x02,
        0x03,
        0x04,
        0x05,
        0x06,
        0x07,
        0x08,
        0x10,
        0x00,
        0xf8,
        0x00,
        0x04,
        0x00,
        0x09,
        0xd0,
        0xfc,
        0x00,
        0x00,
        0x80,
        0x02,
        0x01,
      ]),
    );

    final frame = TlvCodec.decode(encoded)!;
    final decoded = MotionSampleV1.decodeBinary(frame.payload)!;
    expect(decoded.sequence, sample.sequence);
    expect(decoded.sampleTimeMicros, sample.sampleTimeMicros);
    expect(decoded.gyroX, sample.gyroX);
    expect(decoded.gyroY, sample.gyroY);
    expect(decoded.gyroZ, sample.gyroZ);
    expect(decoded.accelX, sample.accelX);
    expect(decoded.accelY, sample.accelY);
    expect(decoded.accelZ, sample.accelZ);
  });

  test('BLE MotionRecordV1 fits one default ATT payload', () {
    const sample = MotionSampleV1(
      sequence: 0x01020304,
      sampleTimeMicros: 0x0102030405060708,
      gyroX: 1,
      gyroY: -0.5,
      gyroZ: 0.25,
      accelX: 9.8125,
      accelY: -4,
      accelZ: 0.5,
      calibration: 2,
      precision: 1,
    );

    final encoded = BleMotionRecordV1.encodeFromMotionTlv(sample.encodeTlv());
    expect(encoded, hasLength(18));
    expect(
      encoded,
      Uint8List.fromList(<int>[
        0x07,
        0x0d,
        0x03,
        0x04,
        0x72,
        0x2e,
        0x10,
        0x00,
        0xf8,
        0x00,
        0x04,
        0x00,
        0x09,
        0xd0,
        0xfc,
        0x00,
        0x00,
        0x80,
      ]),
    );
  });

  test('TouchSampleV1 matches and decodes the cross-language vector', () {
    final encoded = touchGoldenSample.encodeTlv();
    expect(
      encoded,
      Uint8List.fromList(<int>[
        0x09,
        0x00,
        0x16,
        0x01,
        0x07,
        0x01,
        0x02,
        0x03,
        0x04,
        0x01,
        0x02,
        0x03,
        0x04,
        0x05,
        0x06,
        0x07,
        0x08,
        0x2a,
        0xab,
        0xd6,
        0x2c,
        0x7f,
        0x7f,
        0xe7,
        0x3a,
      ]),
    );
    final frame = TlvCodec.decode(encoded!)!;
    final decoded = TouchSampleV1.decodeBinary(frame.payload)!;
    expect(decoded.sequence, touchGoldenSample.sequence);
    expect(decoded.sampleTimeMicros, touchGoldenSample.sampleTimeMicros);
    expect(decoded.slot1.trackingId, 0x2a);
    expect(decoded.slot1.x, 0x6ab);
    expect(decoded.slot1.y, 0x2cd);
    expect(decoded.slot2.x, 1919);
    expect(decoded.slot2.y, 942);
    expect(decoded.touchpadButtonDown, isTrue);
  });

  test('BLE TouchRecordV1 matches and decodes the cross-language vector', () {
    final encoded = BleTouchRecordV1.encode(touchGoldenSample);
    expect(
      encoded,
      Uint8List.fromList(<int>[
        0x0a,
        0x01,
        0x07,
        0x03,
        0x04,
        0x72,
        0x2e,
        0x2a,
        0xab,
        0xd6,
        0x2c,
        0x7f,
        0x7f,
        0xe7,
        0x3a,
      ]),
    );
    final decoded = BleTouchRecordV1Decoder().decode(encoded!)!;
    expect(decoded.sequence, 0x0304);
    expect(decoded.sampleTimeMicros, 0x722e * 1000);
    expect(decoded.slot1.trackingId, 0x2a);
    expect(decoded.slot2.trackingId, 0x7f);
  });

  test('TouchSampleV1 strictly rejects malformed payloads', () {
    final payload = touchGoldenSample.encodeBinary()!;
    expect(
      TouchSampleV1.decodeBinary(Uint8List.sublistView(payload, 0, 21)),
      isNull,
    );
    for (final mutate in <void Function(Uint8List)>[
      (bytes) => bytes[0] = 2,
      (bytes) => bytes[1] |= 0x10,
      (bytes) => bytes[1] &= ~TouchSampleV1.flagSlot1Active,
      (bytes) => bytes[14] |= 0x80,
      (bytes) => bytes.setRange(15, 18, <int>[0x80, 0x07, 0x00]),
      (bytes) => bytes.setRange(19, 22, <int>[0x00, 0xf0, 0x3a]),
    ]) {
      final bad = Uint8List.fromList(payload);
      mutate(bad);
      expect(TouchSampleV1.decodeBinary(bad), isNull);
    }
  });

  test('TouchSampleV1 force release normalizes active and button state', () {
    final sample = TouchSampleV1(
      sequence: 1,
      sampleTimeMicros: 2,
      slot1: touchGoldenSample.slot1,
      slot2: touchGoldenSample.slot2,
      touchpadButtonDown: true,
      forceRelease: true,
    );
    final decoded = TouchSampleV1.decodeBinary(sample.encodeBinary()!)!;
    expect(decoded.forceRelease, isTrue);
    expect(decoded.slot1.active, isFalse);
    expect(decoded.slot2.active, isFalse);
    expect(decoded.touchpadButtonDown, isFalse);
    expect(decoded.slot1.trackingId, touchGoldenSample.slot1.trackingId);
  });

  test(
    'standard and BLE touch sequence guards handle wrap and reject old data',
    () {
      TouchSampleV1 withSequence(int sequence, int time) => TouchSampleV1(
        sequence: sequence,
        sampleTimeMicros: time,
        slot1: touchGoldenSample.slot1,
        slot2: touchGoldenSample.slot2,
      );

      final standard = TouchSampleV1Decoder();
      final max = withSequence(0xffffffff, 1).encodeBinary()!;
      expect(standard.decode(max), isNotNull);
      expect(standard.decode(max), isNull);
      expect(standard.decode(withSequence(0, 2).encodeBinary()!), isNotNull);
      expect(standard.decode(max), isNull);

      final ble = BleTouchRecordV1Decoder();
      final beforeWrap = BleTouchRecordV1.encode(
        withSequence(0xffff, 0xffff * 1000),
      )!;
      expect(ble.decode(beforeWrap)!.sequence, 0xffff);
      expect(ble.decode(beforeWrap), isNull);
      final wrapped = ble.decode(
        BleTouchRecordV1.encode(withSequence(0, 0x10000 * 1000))!,
      )!;
      expect(wrapped.sequence, 0x10000);
      expect(wrapped.sampleTimeMicros, 0x10000 * 1000);
      expect(
        ble.decode(BleTouchRecordV1.encode(withSequence(1, 0xffff * 1000))!),
        isNull,
      );
      expect(ble.decode(beforeWrap), isNull);
    },
  );

  test('BLE FragmentV1 preserves an ordered control payload', () {
    final records = BleFragmentV1.encode(
      Uint8List.fromList(List<int>.generate(20, (index) => index)),
      maxPayload: 8,
      messageId: 0x2a,
    );

    expect(records, hasLength(4));
    expect(records.first, <int>[0x08, 0x2a, 0x01, 0, 1, 2, 3, 4]);
    expect(records[1], <int>[0x08, 0x2a, 0x00, 5, 6, 7, 8, 9]);
    expect(records[2], <int>[0x08, 0x2a, 0x00, 10, 11, 12, 13, 14]);
    expect(records.last, <int>[0x08, 0x2a, 0x02, 15, 16, 17, 18, 19]);
  });

  test('capability parsing defaults absent features to unsupported', () {
    final capabilities =
        ServerMsg.fromJson(<String, dynamic>{
              'a': 'caps',
              'v': 1,
              'motion_v': 1,
              'gyro_stick': true,
            })
            as SCapabilities;

    expect(capabilities.protocolVersion, 1);
    expect(capabilities.motionVersion, 1);
    expect(capabilities.gyroStick, isTrue);
    expect(capabilities.ds4Motion, isFalse);
    expect(capabilities.udpFastPath, isFalse);
    expect(capabilities.touchVersion, 0);
    expect(capabilities.ds4Touch, isFalse);
    expect(capabilities.bleTouch, isFalse);
    expect(capabilities.udpPort, isNull);
    expect(capabilities.udpToken, isNull);
  });

  test('capability parsing keeps negotiated UDP endpoint data', () {
    final capabilities =
        ServerMsg.fromJson(<String, dynamic>{
              'a': 'caps',
              'v': 1,
              'udp': true,
              'udp_port': 19465,
              'udp_token': '00112233445566778899aabbccddeeff',
            })
            as SCapabilities;

    expect(capabilities.udpFastPath, isTrue);
    expect(capabilities.udpPort, 19465);
    expect(capabilities.udpToken, '00112233445566778899aabbccddeeff');
  });

  test('client capability JSON includes BLE link details', () {
    final json = CCapabilities(
      bleFastRecord: true,
      ds4Touch: true,
      bleTouch: true,
      bleMtu: 247,
      blePhy: '2m-requested',
    ).toJson();

    expect(json['ble_fast'], isTrue);
    expect(json['touch_v'], TouchSampleV1.version);
    expect(json['ds4_touch'], isTrue);
    expect(json['ble_touch'], isTrue);
    expect(json['ble_mtu'], 247);
    expect(json['ble_phy'], '2m-requested');
  });
}
