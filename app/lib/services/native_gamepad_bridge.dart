import 'package:flutter/services.dart';

import 'gamepad_preferences.dart';

typedef NativeGamepadFrameHandler = void Function(Uint8List frame);
typedef NativeGamepadClosedHandler = void Function();
typedef NativeGamepadVisualStateHandler = void Function(Uint8List frame);
typedef NativeGamepadRateHandler = void Function(int hz);

/// Bridges the shared native gamepad UI to whichever transport owns the session.
class NativeGamepadBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.nexuspad.gamepad/native',
  );

  static bool _initialized = false;
  static NativeGamepadFrameHandler? _frameHandler;
  static NativeGamepadFrameHandler? _motionFrameHandler;
  static NativeGamepadFrameHandler? _touchFrameHandler;
  static NativeGamepadClosedHandler? _closedHandler;
  static NativeGamepadVisualStateHandler? _visualStateHandler;
  static NativeGamepadRateHandler? _rateHandler;

  static void attach({
    required NativeGamepadFrameHandler onFrame,
    required NativeGamepadFrameHandler onMotionFrame,
    required NativeGamepadFrameHandler onTouchFrame,
    required NativeGamepadClosedHandler onClosed,
    required NativeGamepadRateHandler onRateSample,
  }) {
    _ensureInitialized();
    _frameHandler = onFrame;
    _motionFrameHandler = onMotionFrame;
    _touchFrameHandler = onTouchFrame;
    _closedHandler = onClosed;
    _rateHandler = onRateSample;
  }

  static void detach() {
    _frameHandler = null;
    _motionFrameHandler = null;
    _touchFrameHandler = null;
    _closedHandler = null;
    _rateHandler = null;
  }

  static void setVisualStateHandler(NativeGamepadVisualStateHandler? handler) {
    _ensureInitialized();
    _visualStateHandler = handler;
  }

  /// Configures native hit testing for the shared Flutter gamepad surface.
  ///
  /// The rectangles are expressed in Flutter logical screen coordinates. The
  /// platform implementation owns raw touch sampling and frame publication;
  /// Flutter continues to receive the same touches only for visual feedback.
  static Future<bool> configureSharedGamepad(
    Map<String, dynamic> config, {
    required String transport,
    required String gamepadType,
  }) async {
    _ensureInitialized();
    try {
      final linearTriggers = await GamepadPreferences.linearTriggersEnabled();
      final rumbleEnabled = await GamepadPreferences.rumbleEnabled();
      final gyroSettings = await GamepadPreferences.gyroSettings(gamepadType);
      return await _channel
              .invokeMethod<bool>('configureSharedGamepad', <String, dynamic>{
                ...config,
                'transport': transport,
                'linearTriggers': linearTriggers,
                'rumbleEnabled': rumbleEnabled,
                'gamepadType': gamepadType,
                'gyro': gyroSettings.toNativeMap(),
                'coordinateSpace': 'flutterLogical',
              }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setSharedGamepadEnabled(
    bool enabled, {
    required String transport,
  }) async {
    _ensureInitialized();
    try {
      return await _channel.invokeMethod<bool>(
            'setSharedGamepadEnabled',
            <String, dynamic>{'enabled': enabled, 'transport': transport},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopSharedGamepad({required String transport}) async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>('stopSharedGamepad', <String, dynamic>{
        'transport': transport,
      });
    } catch (_) {}
  }

  static Future<bool> configureWifiUdp({
    required String host,
    required int port,
    required String token,
  }) async {
    _ensureInitialized();
    try {
      return await _channel.invokeMethod<bool>(
            'configureWifiUdp',
            <String, dynamic>{'host': host, 'port': port, 'token': token},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopWifiUdp() async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>('stopWifiUdp');
    } catch (_) {}
  }

  /// Keeps an active phone-to-desktop session runnable while Android hides the
  /// Flutter activity. iOS ignores the method when it is unavailable.
  static Future<void> setConnectionKeepAlive({
    required bool enabled,
    required String transport,
  }) async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>(
        'setConnectionKeepAlive',
        <String, dynamic>{'enabled': enabled, 'transport': transport},
      );
    } catch (_) {}
  }

  static Future<String?> editLayout(String layoutJson) async {
    _ensureInitialized();
    try {
      final result = await _channel.invokeMethod<String>(
        'startNativeCustomLayoutEditor',
        <String, dynamic>{'layoutJson': layoutJson},
      );
      return result?.isNotEmpty == true ? result : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> stop() async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>('stopGameRumble');
    } catch (_) {}
  }

  static Future<void> setGameRumbleEnabled(bool enabled) async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>(
        'setGameRumbleEnabled',
        <String, dynamic>{'enabled': enabled},
      );
    } catch (_) {}
  }

  static Future<void> applyGameRumble({
    required int large,
    required int small,
    required int leaseMs,
    required int sequence,
  }) async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>('gameRumble', <String, dynamic>{
        'large': large,
        'small': small,
        'leaseMs': leaseMs,
        'sequence': sequence,
      });
    } catch (_) {}
  }

  static Future<void> stopGameRumble() async {
    _ensureInitialized();
    try {
      await _channel.invokeMethod<void>('stopGameRumble');
    } catch (_) {}
  }

  static void _ensureInitialized() {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static Future<void> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'gamepadFrame':
        final value = call.arguments;
        if (value is Uint8List) {
          _frameHandler?.call(value);
        } else if (value is List) {
          _frameHandler?.call(Uint8List.fromList(value.cast<int>()));
        }
      case 'motionFrame':
        final value = call.arguments;
        if (value is Uint8List) {
          _motionFrameHandler?.call(value);
        } else if (value is List) {
          _motionFrameHandler?.call(Uint8List.fromList(value.cast<int>()));
        }
      case 'touchFrame':
        final value = call.arguments;
        if (value is Uint8List) {
          _touchFrameHandler?.call(value);
        } else if (value is List) {
          _touchFrameHandler?.call(Uint8List.fromList(value.cast<int>()));
        }
      case 'gamepadClosed':
        _closedHandler?.call();
      case 'rateSample':
        final value = call.arguments;
        if (value is int) {
          _rateHandler?.call(value);
        } else if (value is num) {
          _rateHandler?.call(value.toInt());
        }
      case 'gamepadVisualState':
        final value = call.arguments;
        if (value is Uint8List) {
          _visualStateHandler?.call(value);
        } else if (value is List) {
          _visualStateHandler?.call(Uint8List.fromList(value.cast<int>()));
        }
    }
  }
}
