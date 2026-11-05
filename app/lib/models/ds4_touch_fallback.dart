import 'dart:math' as math;
import 'dart:ui';

import 'protocol.dart';

class Ds4TouchFallback {
  Ds4TouchFallback(this.emit, {required this.keepalive});

  final void Function(TouchSampleV1 sample) emit;
  final Duration keepalive;
  final List<_FallbackSlot> _slots = [_FallbackSlot(), _FallbackSlot()];
  int _nextTrackingId = 0;
  int _sequence = 0;
  int? _primaryPointer;
  Duration _primaryDown = Duration.zero;
  Offset _primaryPosition = Offset.zero;
  bool _tapCandidate = false;
  bool _longPress = false;
  bool _buttonDown = false;
  Duration? _pulseRelease;
  Duration? _lastEmit;
  bool get active => _slots.any((slot) => slot.pointer != null) || _buttonDown;

  void down(int pointer, Offset position, Duration time, Size size) {
    if (_slots.any((slot) => slot.pointer == pointer)) return;
    _FallbackSlot? slot;
    for (final candidate in _slots) {
      if (candidate.pointer == null) {
        slot = candidate;
        break;
      }
    }
    if (slot == null || size.isEmpty) return;
    final mapped = _map(position, size);
    slot
      ..pointer = pointer
      ..trackingId = _allocateTrackingId()
      ..position = mapped;
    if (_slots.where((candidate) => candidate.pointer != null).length == 1) {
      _primaryPointer = pointer;
      _primaryDown = time;
      _primaryPosition = position;
      _tapCandidate = true;
      _longPress = false;
    } else {
      _tapCandidate = false;
    }
    _emit(time);
  }

  void move(int pointer, Offset position, Duration time, Size size) {
    _FallbackSlot? slot;
    for (final candidate in _slots) {
      if (candidate.pointer == pointer) {
        slot = candidate;
        break;
      }
    }
    if (slot == null || size.isEmpty) return;
    final next = _map(position, size);
    final changed = slot.position != next;
    slot.position = next;
    final tolerance = (math.min(size.width, size.height) * 0.03).clamp(
      8.0,
      14.0,
    );
    if (pointer == _primaryPointer &&
        _tapCandidate &&
        (position - _primaryPosition).distance > tolerance) {
      _tapCandidate = false;
    }
    _updateTimers(time);
    if (changed) _emit(time);
  }

  void up(int pointer, Offset position, Duration time, Size size) {
    _FallbackSlot? slot;
    for (final candidate in _slots) {
      if (candidate.pointer == pointer) {
        slot = candidate;
        break;
      }
    }
    if (slot == null) return;
    move(pointer, position, time, size);
    final wasPrimary = pointer == _primaryPointer;
    final tap =
        wasPrimary &&
        _tapCandidate &&
        !_longPress &&
        time - _primaryDown <= const Duration(milliseconds: 220);
    slot.pointer = null;
    if (wasPrimary) {
      _primaryPointer = null;
      _tapCandidate = false;
      if (_longPress) {
        _longPress = false;
        _buttonDown = false;
      }
    }
    _emit(time);
    if (tap) {
      _buttonDown = true;
      _pulseRelease = time + const Duration(milliseconds: 32);
      _emit(time);
    }
  }

  void tick(Duration time) {
    final previous = _buttonDown;
    _updateTimers(time);
    if (_buttonDown != previous ||
        (active && (_lastEmit == null || time - _lastEmit! >= keepalive))) {
      _emit(time);
    }
  }

  void forceRelease(Duration time) {
    final hadState = active;
    for (final slot in _slots) {
      slot.pointer = null;
    }
    _primaryPointer = null;
    _tapCandidate = false;
    _longPress = false;
    _buttonDown = false;
    _pulseRelease = null;
    if (hadState) _emit(time, forceRelease: true);
  }

  void _updateTimers(Duration time) {
    if (_tapCandidate &&
        !_longPress &&
        _primaryPointer != null &&
        time - _primaryDown >= const Duration(milliseconds: 350)) {
      _tapCandidate = false;
      _longPress = true;
      _buttonDown = true;
    }
    if (_pulseRelease != null && time >= _pulseRelease!) {
      _pulseRelease = null;
      _buttonDown = false;
    }
  }

  void _emit(Duration time, {bool forceRelease = false}) {
    emit(
      TouchSampleV1(
        sequence: _sequence++ & 0xffffffff,
        sampleTimeMicros: time.inMicroseconds,
        slot1: _slots[0].wire,
        slot2: _slots[1].wire,
        touchpadButtonDown: _buttonDown,
        forceRelease: forceRelease,
      ),
    );
    _lastEmit = time;
  }

  Ds4TouchPointV1 _map(Offset point, Size size) => Ds4TouchPointV1(
    active: true,
    trackingId: 0,
    x: (point.dx.clamp(0, size.width) / size.width * 1919).round(),
    y: (point.dy.clamp(0, size.height) / size.height * 942).round(),
  );

  int _allocateTrackingId() {
    for (var count = 0; count < 128; count++) {
      final candidate = _nextTrackingId;
      _nextTrackingId = (_nextTrackingId + 1) & 0x7f;
      if (_slots.every(
        (slot) => slot.pointer == null || slot.trackingId != candidate,
      )) {
        return candidate;
      }
    }
    throw StateError('two active touch slots cannot exhaust tracking ids');
  }
}

class _FallbackSlot {
  int? pointer;
  int trackingId = 0;
  Ds4TouchPointV1 position = const Ds4TouchPointV1(
    active: false,
    trackingId: 0,
    x: 0,
    y: 0,
  );

  Ds4TouchPointV1 get wire => Ds4TouchPointV1(
    active: pointer != null,
    trackingId: trackingId,
    x: position.x,
    y: position.y,
  );
}
