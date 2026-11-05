import 'dart:math' as math;
import 'dart:ui';

class PsTouchTrailPoint {
  Offset position = Offset.zero;
  Duration time = Duration.zero;
  bool startsSegment = false;
}

class PsTouchTrail {
  static const int capacity = 32;
  static const Duration visibleWindow = Duration(milliseconds: 240);
  static const Duration fadeDuration = Duration(milliseconds: 280);
  static const Duration segmentGap = Duration(milliseconds: 50);

  PsTouchTrail()
    : _points = List<PsTouchTrailPoint>.generate(
        capacity,
        (_) => PsTouchTrailPoint(),
        growable: false,
      );

  final List<PsTouchTrailPoint> _points;
  int _start = 0;
  int _length = 0;
  bool active = false;
  Duration? releasedAt;
  Offset? current;

  int get length => _length;
  Iterable<PsTouchTrailPoint> get points sync* {
    for (var index = 0; index < _length; index++) {
      yield _points[(_start + index) % capacity];
    }
  }

  void begin(Offset position, Duration time) {
    clear();
    active = true;
    append(position, time, Size.zero, forceSegment: true);
  }

  void append(
    Offset position,
    Duration time,
    Size size, {
    bool forceSegment = false,
  }) {
    current = position;
    releasedAt = null;
    final previous = _length == 0
        ? null
        : _points[(_start + _length - 1) % capacity];
    final diagonal = math.sqrt(
      size.width * size.width + size.height * size.height,
    );
    final minimumDistance = math.max(1.25, diagonal * 0.006);
    if (previous != null &&
        time - previous.time <= segmentGap &&
        (position - previous.position).distance < minimumDistance) {
      return;
    }
    final startsSegment =
        forceSegment ||
        previous == null ||
        time - previous.time > segmentGap ||
        (diagonal > 0 &&
            (position - previous.position).distance > diagonal * 0.2);
    final slot = _length < capacity
        ? (_start + _length++) % capacity
        : ((_start = (_start + 1) % capacity) + capacity - 1) % capacity;
    _points[slot]
      ..position = position
      ..time = time
      ..startsSegment = startsSegment;
    prune(time);
  }

  void end(Duration time) {
    active = false;
    releasedAt = time;
  }

  void prune(Duration now) {
    if (!active && releasedAt != null) return;
    while (_length > 0 && now - _points[_start].time > visibleWindow) {
      _start = (_start + 1) % capacity;
      _length--;
    }
  }

  double opacity(Duration now) {
    if (active) return 1;
    final released = releasedAt;
    if (released == null) return 0;
    return (1 - (now - released).inMicroseconds / fadeDuration.inMicroseconds)
        .clamp(0.0, 1.0);
  }

  bool visible(Duration now) {
    prune(now);
    return active || (_length > 0 && opacity(now) > 0);
  }

  void clear() {
    _start = 0;
    _length = 0;
    active = false;
    releasedAt = null;
    current = null;
  }
}

class PsTouchTrailModel {
  final List<PsTouchTrail> trails = [PsTouchTrail(), PsTouchTrail()];
  final Map<int, int> _slots = <int, int>{};

  void down(int pointer, Offset position, Duration time) {
    if (_slots.containsKey(pointer)) return;
    final occupied = _slots.values.toSet();
    int? slot;
    for (var index = 0; index < trails.length; index++) {
      if (!occupied.contains(index)) {
        slot = index;
        break;
      }
    }
    if (slot == null) return;
    _slots[pointer] = slot;
    trails[slot].begin(position, time);
  }

  void move(int pointer, Offset position, Duration time, Size size) {
    final slot = _slots[pointer];
    if (slot == null) return;
    trails[slot].append(position, time, size);
  }

  void up(int pointer, Duration time) {
    final slot = _slots.remove(pointer);
    if (slot != null) trails[slot].end(time);
  }

  bool tick(Duration now) {
    var visible = false;
    for (final trail in trails) {
      visible = trail.visible(now) || visible;
    }
    return visible;
  }

  void clear() {
    _slots.clear();
    for (final trail in trails) {
      trail.clear();
    }
  }
}
