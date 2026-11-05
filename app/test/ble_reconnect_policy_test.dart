import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/transport/ble_reconnect_policy.dart';

void main() {
  test('retries Android GATT 133 during notification setup', () {
    final error = Exception(
      'FlutterBluePlusException | setNotifyValue | '
      'android-code: 133 | GATT_ERROR',
    );

    expect(shouldRetryBleGattSetup(error, isAndroid: true), isTrue);
  });

  test('does not retry unrelated or non-Android failures', () {
    expect(
      shouldRetryBleGattSetup(
        Exception('NexusPad BLE service not found'),
        isAndroid: true,
      ),
      isFalse,
    );
    expect(
      shouldRetryBleGattSetup(
        Exception('android-code: 133 | GATT_ERROR'),
        isAndroid: false,
      ),
      isFalse,
    );
  });
}
