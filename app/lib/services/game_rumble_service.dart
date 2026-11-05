import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vibration/vibration.dart';

import 'gamepad_preferences.dart';
import 'native_gamepad_bridge.dart';

class GameRumbleService {
  static bool? _enabled;
  static bool _draining = false;
  static _RumbleCommand? _pending;
  static Timer? _watchdog;
  static int? _lastSequence;

  static void enqueue(Uint8List payload) {
    if (payload.length != 5 || payload[0] != 0x01) return;
    _pending = _RumbleCommand(
      large: payload[1],
      small: payload[2],
      leaseMs: payload[3],
      sequence: payload[4],
    );
    if (_draining) return;
    _draining = true;
    unawaited(_drain());
  }

  static Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    await GamepadPreferences.setRumbleEnabled(enabled);
    if (Platform.isAndroid) {
      await NativeGamepadBridge.setGameRumbleEnabled(enabled);
    }
    if (!enabled) await stop();
  }

  static Future<void> stop() async {
    _pending = null;
    _watchdog?.cancel();
    _watchdog = null;
    _lastSequence = null;
    if (Platform.isAndroid) {
      await NativeGamepadBridge.stopGameRumble();
    } else {
      await Vibration.cancel();
    }
  }

  static Future<void> _drain() async {
    _enabled ??= await GamepadPreferences.rumbleEnabled();
    try {
      while (_pending != null) {
        final command = _pending!;
        _pending = null;
        if (_enabled != true) continue;

        final previous = _lastSequence;
        if (previous != null) {
          final delta = (command.sequence - previous) & 0xFF;
          if (delta == 0 || delta > 127) continue;
        }
        _lastSequence = command.sequence;
        await _apply(command);
      }
    } finally {
      _draining = false;
      if (_pending != null) {
        _draining = true;
        unawaited(_drain());
      }
    }
  }

  static Future<void> _apply(_RumbleCommand command) async {
    _watchdog?.cancel();
    if ((command.large == 0 && command.small == 0) || command.leaseMs == 0) {
      if (Platform.isAndroid) {
        await NativeGamepadBridge.stopGameRumble();
      } else {
        await Vibration.cancel();
      }
      return;
    }

    if (Platform.isAndroid) {
      await NativeGamepadBridge.applyGameRumble(
        large: command.large,
        small: command.small,
        leaseMs: command.leaseMs,
        sequence: command.sequence,
      );
    } else {
      final large = command.large / 255.0;
      final small = command.small / 255.0;
      final amplitude =
          (math.sqrt(0.72 * large * large + 0.28 * small * small) * 255)
              .round()
              .clamp(1, 255);
      await Vibration.vibrate(duration: command.leaseMs, amplitude: amplitude);
    }

    _watchdog = Timer(Duration(milliseconds: command.leaseMs), () {
      unawaited(stop());
    });
  }
}

class _RumbleCommand {
  const _RumbleCommand({
    required this.large,
    required this.small,
    required this.leaseMs,
    required this.sequence,
  });

  final int large;
  final int small;
  final int leaseMs;
  final int sequence;
}
