import 'package:shared_preferences/shared_preferences.dart';

import '../utils/gesture_engine.dart';

/// Shared touchpad settings used by both the touchpad screen and settings UI.
class TouchpadPreferences {
  static const String _sensitivityKey = 'sensitivity';
  static const String _sensitivityScaleVersionKey = 'sensitivity_scale_version';
  static const int _sensitivityScaleVersion = 2;
  static const double defaultSensitivity = 0.25;

  static Future<double> loadSensitivity() async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getDouble(_sensitivityKey);
    final scaleVersion = preferences.getInt(_sensitivityScaleVersionKey) ?? 1;
    final value = (saved == null
            ? defaultSensitivity
            : scaleVersion < _sensitivityScaleVersion
            ? saved * 0.5
            : saved)
        .clamp(0.0, 1.0)
        .toDouble();
    if (saved == null || scaleVersion < _sensitivityScaleVersion) {
      await preferences.setDouble(_sensitivityKey, value);
      await preferences.setInt(
        _sensitivityScaleVersionKey,
        _sensitivityScaleVersion,
      );
    }
    applySensitivity(value);
    return value;
  }

  static Future<void> setSensitivity(double value) async {
    final normalized = value.clamp(0.0, 1.0).toDouble();
    applySensitivity(normalized);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble(_sensitivityKey, normalized);
    await preferences.setInt(
      _sensitivityScaleVersionKey,
      _sensitivityScaleVersion,
    );
  }

  static void applySensitivity(double value) {
    GestureEngine.setScrollSensitivity(scrollScaleFor(value));
    GestureEngine.setMoveSensitivity(moveScaleFor(value));
  }

  static double scrollScaleFor(double value) =>
      value.clamp(0.0, 1.0).toDouble();

  static double moveScaleFor(double value) =>
      0.5 + value.clamp(0.0, 1.0).toDouble() * 5.0;
}
