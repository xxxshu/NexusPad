import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Owns the system configuration shared by the landscape gamepad routes.
abstract final class LandscapeSystemUi {
  static const List<DeviceOrientation> orientations = <DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  static void enter() {
    SystemChrome.setPreferredOrientations(orientations);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  static void restorePortrait() {
    SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  /// Waits until the pushed route is fully removed before the parent route
  /// reclaims landscape mode. This avoids a child dispose racing the parent.
  static Future<T?> pushAndRestore<T>(
    BuildContext context,
    TransitionRoute<T> route,
  ) async {
    final result = await Navigator.of(context).push<T>(route);
    await route.completed;
    if (!context.mounted) return result;

    enter();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) enter();
    });
    return result;
  }
}
