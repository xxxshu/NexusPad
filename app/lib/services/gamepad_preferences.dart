import 'package:shared_preferences/shared_preferences.dart';

import '../models/gyro_settings.dart';

class GamepadPreferences {
  static const String _linearTriggersKey = 'gamepad_linear_triggers_enabled';
  static const String _rumbleEnabledKey = 'gamepad_rumble_enabled';
  static const String _gyroModePsKey = 'gamepad_gyro_mode_ps';
  static const String _gyroModeXboxKey = 'gamepad_gyro_mode_xbox';
  static const String _gyroSensitivityXKey = 'gamepad_gyro_sensitivity_x';
  static const String _gyroSensitivityYKey = 'gamepad_gyro_sensitivity_y';
  static const String _gyroInvertXKey = 'gamepad_gyro_invert_x';
  static const String _gyroInvertYKey = 'gamepad_gyro_invert_y';
  static const String _gyroDeadzoneKey = 'gamepad_gyro_deadzone';
  static const String _gyroStickAntiDeadzoneKey =
      'gamepad_gyro_stick_anti_deadzone';
  static const String _gyroResponseCurveKey = 'gamepad_gyro_response_curve';

  static Future<bool> linearTriggersEnabled() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getBool(_linearTriggersKey) ?? false;
  }

  static Future<void> setLinearTriggersEnabled(bool enabled) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_linearTriggersKey, enabled);
  }

  static Future<bool> rumbleEnabled() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getBool(_rumbleEnabledKey) ?? true;
  }

  static Future<void> setRumbleEnabled(bool enabled) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_rumbleEnabledKey, enabled);
  }

  static Future<GyroSettings> gyroSettings(String gamepadType) async {
    final preferences = await SharedPreferences.getInstance();
    final modeKey = gamepadType == 'xbox' ? _gyroModeXboxKey : _gyroModePsKey;
    return GyroSettings(
      mode: GyroModeWireValue.parse(preferences.getString(modeKey)),
      sensitivityX: (preferences.getDouble(_gyroSensitivityXKey) ?? 1.0).clamp(
        0.1,
        4.0,
      ),
      sensitivityY: (preferences.getDouble(_gyroSensitivityYKey) ?? 1.0).clamp(
        0.1,
        4.0,
      ),
      invertX: preferences.getBool(_gyroInvertXKey) ?? false,
      invertY: preferences.getBool(_gyroInvertYKey) ?? false,
      deadzone: (preferences.getDouble(_gyroDeadzoneKey) ?? 0.025).clamp(
        0.0,
        0.5,
      ),
      stickAntiDeadzone:
          (preferences.getDouble(_gyroStickAntiDeadzoneKey) ?? 0.0).clamp(
            0.0,
            0.5,
          ),
      responseCurve: GyroResponseCurveWireValue.parse(
        preferences.getString(_gyroResponseCurveKey),
      ),
    ).normalizedFor(gamepadType);
  }

  static Future<void> setGyroSettings(
    String gamepadType,
    GyroSettings settings,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    final normalized = settings.normalizedFor(gamepadType);
    final modeKey = gamepadType == 'xbox' ? _gyroModeXboxKey : _gyroModePsKey;
    await Future.wait(<Future<bool>>[
      preferences.setString(modeKey, normalized.mode.wireValue),
      preferences.setDouble(
        _gyroSensitivityXKey,
        normalized.sensitivityX.clamp(0.1, 4.0),
      ),
      preferences.setDouble(
        _gyroSensitivityYKey,
        normalized.sensitivityY.clamp(0.1, 4.0),
      ),
      preferences.setBool(_gyroInvertXKey, normalized.invertX),
      preferences.setBool(_gyroInvertYKey, normalized.invertY),
      preferences.setDouble(
        _gyroDeadzoneKey,
        normalized.deadzone.clamp(0.0, 0.5),
      ),
      preferences.setDouble(
        _gyroStickAntiDeadzoneKey,
        normalized.stickAntiDeadzone.clamp(0.0, 0.5),
      ),
      preferences.setString(
        _gyroResponseCurveKey,
        normalized.responseCurve.wireValue,
      ),
    ]);
  }
}
