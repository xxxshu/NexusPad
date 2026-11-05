enum GyroMode { off, ds4Motion, rightStick }

enum GyroResponseCurve { linear, precision, aggressive }

extension GyroModeWireValue on GyroMode {
  String get wireValue => switch (this) {
    GyroMode.off => 'off',
    GyroMode.ds4Motion => 'ds4_motion',
    GyroMode.rightStick => 'right_stick',
  };

  static GyroMode parse(String? value) => switch (value) {
    'ds4_motion' => GyroMode.ds4Motion,
    'right_stick' => GyroMode.rightStick,
    _ => GyroMode.off,
  };
}

extension GyroResponseCurveWireValue on GyroResponseCurve {
  String get wireValue => switch (this) {
    GyroResponseCurve.linear => 'linear',
    GyroResponseCurve.precision => 'precision',
    GyroResponseCurve.aggressive => 'aggressive',
  };

  double get exponent => switch (this) {
    GyroResponseCurve.linear => 1.0,
    GyroResponseCurve.precision => 1.35,
    GyroResponseCurve.aggressive => 0.75,
  };

  static GyroResponseCurve parse(String? value) => switch (value) {
    'precision' => GyroResponseCurve.precision,
    'aggressive' => GyroResponseCurve.aggressive,
    _ => GyroResponseCurve.linear,
  };
}

class GyroSettings {
  const GyroSettings({
    this.mode = GyroMode.off,
    this.sensitivityX = 1.0,
    this.sensitivityY = 1.0,
    this.invertX = false,
    this.invertY = false,
    this.deadzone = 0.025,
    this.stickAntiDeadzone = 0.0,
    this.responseCurve = GyroResponseCurve.linear,
  });

  final GyroMode mode;
  final double sensitivityX;
  final double sensitivityY;
  final bool invertX;
  final bool invertY;
  final double deadzone;
  final double stickAntiDeadzone;
  final GyroResponseCurve responseCurve;

  GyroSettings normalizedFor(String gamepadType) {
    if (gamepadType == 'xbox' && mode == GyroMode.ds4Motion) {
      return copyWith(mode: GyroMode.off);
    }
    return this;
  }

  GyroSettings copyWith({
    GyroMode? mode,
    double? sensitivityX,
    double? sensitivityY,
    bool? invertX,
    bool? invertY,
    double? deadzone,
    double? stickAntiDeadzone,
    GyroResponseCurve? responseCurve,
  }) {
    return GyroSettings(
      mode: mode ?? this.mode,
      sensitivityX: sensitivityX ?? this.sensitivityX,
      sensitivityY: sensitivityY ?? this.sensitivityY,
      invertX: invertX ?? this.invertX,
      invertY: invertY ?? this.invertY,
      deadzone: deadzone ?? this.deadzone,
      stickAntiDeadzone: stickAntiDeadzone ?? this.stickAntiDeadzone,
      responseCurve: responseCurve ?? this.responseCurve,
    );
  }

  Map<String, dynamic> toNativeMap() => <String, dynamic>{
    'mode': mode.wireValue,
    'sensitivityX': sensitivityX,
    'sensitivityY': sensitivityY,
    'invertX': invertX,
    'invertY': invertY,
    'deadzone': deadzone,
    'stickAntiDeadzone': stickAntiDeadzone,
    'responseExponent': responseCurve.exponent,
  };
}
