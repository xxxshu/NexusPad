import 'package:flutter/material.dart';

/// Handheld control palette, aligned with the desktop application's light
/// blue workspace, navy ink, cyan interaction color, and restrained yellow.
const neuBg = Color(0xFFEAF3FB);
const neuLs = Color(0xFFFFFFFF);
const neuDs = Color(0xFFB9CCDE);
const neuAc = Color(0xFF08A1F5);
const neuAg = Color(0x4D08A1F5);
const neuMuted = Color(0xFF527998);
const neuInk = Color(0xFF003472);
const neuWarm = Color(0xFFFFEA7C);
const neuInset = Color(0xFFDDEAF5);

/// Centralized paint recipes keep the independent controller controls
/// visually coherent without coupling their layout or input behavior.
abstract final class GamepadVisuals {
  static const Duration pressDuration = Duration(milliseconds: 110);
  static const Curve pressCurve = Cubic(0.2, 0.8, 0.2, 1);

  static const List<BoxShadow> raised = <BoxShadow>[
    BoxShadow(color: Color(0x4D7893AF), blurRadius: 10, offset: Offset(5, 6)),
    BoxShadow(color: Color(0xD9FFFFFF), blurRadius: 9, offset: Offset(-4, -4)),
  ];

  static const List<BoxShadow> compactRaised = <BoxShadow>[
    BoxShadow(color: Color(0x477893AF), blurRadius: 5, offset: Offset(3, 3)),
    BoxShadow(color: Color(0xCCFFFFFF), blurRadius: 4, offset: Offset(-2, -2)),
  ];

  static const List<BoxShadow> recessed = <BoxShadow>[
    BoxShadow(
      color: Color(0x5C8CA4BB),
      blurRadius: 7,
      blurStyle: BlurStyle.inner,
      offset: Offset(3, 3),
    ),
    BoxShadow(
      color: Color(0xE6FFFFFF),
      blurRadius: 5,
      blurStyle: BlurStyle.inner,
      offset: Offset(-2, -2),
    ),
  ];

  static List<BoxShadow> pressed(Color accent) => <BoxShadow>[
    BoxShadow(color: accent.withValues(alpha: 0.28), blurRadius: 12),
    const BoxShadow(
      color: Color(0x4D5C7893),
      blurRadius: 5,
      blurStyle: BlurStyle.inner,
      offset: Offset(2, 3),
    ),
    const BoxShadow(
      color: Color(0xB3FFFFFF),
      blurRadius: 4,
      blurStyle: BlurStyle.inner,
      offset: Offset(-1, -1),
    ),
  ];

  static List<BoxShadow> coloredPressed(Color accent) => <BoxShadow>[
    BoxShadow(color: accent.withValues(alpha: 0.34), blurRadius: 13),
    const BoxShadow(
      color: Color(0x5200132D),
      blurRadius: 4,
      blurStyle: BlurStyle.inner,
      offset: Offset(1, 2),
    ),
  ];

  static Border sideBorder(Color color) =>
      Border.all(color: color.withValues(alpha: 0.25), width: 1);
}
