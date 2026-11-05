import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexuspad_app/services/gamepad_preferences.dart';
import 'package:nexuspad_app/services/native_gamepad_bridge.dart';
import 'package:nexuspad_app/models/gyro_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('com.nexuspad.gamepad/native');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
  });

  test('gamepad preferences are forwarded to shared native input', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await GamepadPreferences.setLinearTriggersEnabled(true);

    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
          received = call;
          return true;
        });

    final configured = await NativeGamepadBridge.configureSharedGamepad(
      <String, dynamic>{
        'sticks': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'left',
            'cx': 100.0,
            'cy': 100.0,
            'maxR': 50.0,
          },
        ],
      },
      transport: 'usb',
      gamepadType: 'ps',
    );

    expect(configured, isTrue);
    expect(received?.method, 'configureSharedGamepad');
    final arguments = received?.arguments as Map<Object?, Object?>;
    expect(arguments['linearTriggers'], isTrue);
    expect(arguments['rumbleEnabled'], isTrue);
    expect((arguments['gyro'] as Map<Object?, Object?>)['mode'], 'off');
  });

  test(
    'gyro preferences persist by controller type and reject DS4 on Xbox',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const ds4 = GyroSettings(
        mode: GyroMode.ds4Motion,
        sensitivityX: 1.75,
        sensitivityY: 0.8,
        invertY: true,
        deadzone: 0.04,
        stickAntiDeadzone: 0.1,
        responseCurve: GyroResponseCurve.precision,
      );

      await GamepadPreferences.setGyroSettings('ps', ds4);
      await GamepadPreferences.setGyroSettings('xbox', ds4);

      final ps = await GamepadPreferences.gyroSettings('ps');
      final xbox = await GamepadPreferences.gyroSettings('xbox');
      expect(ps.mode, GyroMode.ds4Motion);
      expect(ps.sensitivityX, 1.75);
      expect(ps.invertY, isTrue);
      expect(ps.responseCurve, GyroResponseCurve.precision);
      expect(xbox.mode, GyroMode.off);
    },
  );

  test('game rumble preference is persisted and forwarded', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await GamepadPreferences.setRumbleEnabled(false);
    expect(await GamepadPreferences.rumbleEnabled(), isFalse);

    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
          received = call;
          return null;
        });

    await NativeGamepadBridge.setGameRumbleEnabled(false);
    expect(received?.method, 'setGameRumbleEnabled');
    expect((received?.arguments as Map<Object?, Object?>)['enabled'], isFalse);
  });
}
