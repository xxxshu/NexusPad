import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Keeps the native display scheduler informed that NexusPad prefers the
/// highest refresh rate the current device permits for its active UI.
class DisplayRefreshService with WidgetsBindingObserver {
  DisplayRefreshService._();

  static const MethodChannel _channel = MethodChannel('com.nexuspad.display');
  static bool _initialized = false;
  static final NavigatorObserver navigatorObserver = _RefreshRouteObserver();

  static void initialize() {
    if (_initialized) return;
    _initialized = true;
    WidgetsBinding.instance.addObserver(DisplayRefreshService._());
    requestHighestRefreshRate();
  }

  static Future<void> requestHighestRefreshRate() async {
    try {
      await _channel.invokeMethod<void>('requestHighestRefreshRate');
    } catch (_) {
      // Non-mobile targets do not provide the native display channel.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      requestHighestRefreshRate();
    }
  }
}

class _RefreshRouteObserver extends NavigatorObserver {
  void _requestAfterTransition() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(DisplayRefreshService.requestHighestRefreshRate());
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    _requestAfterTransition();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _requestAfterTransition();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    _requestAfterTransition();
  }
}
