import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/models/ps_touch_trail.dart';

void main() {
  test('trail is bounded to 32 preallocated points and a 240ms window', () {
    final trail = PsTouchTrail();
    trail.begin(Offset.zero, Duration.zero);
    for (var index = 1; index <= 64; index++) {
      trail.append(
        Offset(index * 2, 0),
        Duration(milliseconds: index * 5),
        const Size(300, 100),
      );
    }
    expect(trail.length, lessThanOrEqualTo(PsTouchTrail.capacity));
    expect(
      trail.points.every(
        (point) =>
            const Duration(milliseconds: 320) - point.time <=
            PsTouchTrail.visibleWindow,
      ),
      isTrue,
    );
  });

  test(
    'two pointers keep independent slots and a third pointer is ignored',
    () {
      final model = PsTouchTrailModel();
      model.down(11, const Offset(10, 10), Duration.zero);
      model.down(22, const Offset(20, 20), Duration.zero);
      model.down(33, const Offset(30, 30), Duration.zero);
      model.move(
        11,
        const Offset(15, 10),
        const Duration(milliseconds: 10),
        const Size(100, 100),
      );
      expect(model.trails[0].current, const Offset(15, 10));
      expect(model.trails[1].current, const Offset(20, 20));
    },
  );

  test('time gap and diagonal jump start new segments', () {
    final trail = PsTouchTrail();
    const size = Size(100, 100);
    trail.begin(Offset.zero, Duration.zero);
    trail.append(const Offset(5, 0), const Duration(milliseconds: 10), size);
    trail.append(const Offset(10, 0), const Duration(milliseconds: 70), size);
    trail.append(const Offset(50, 50), const Duration(milliseconds: 75), size);
    final points = trail.points.toList();
    expect(points[1].startsSegment, isFalse);
    expect(points[2].startsSegment, isTrue);
    expect(points[3].startsSegment, isTrue);
  });

  test('release fades for 280ms and clear removes all state', () {
    final model = PsTouchTrailModel();
    model.down(1, const Offset(8, 8), Duration.zero);
    model.up(1, const Duration(milliseconds: 10));
    expect(model.tick(const Duration(milliseconds: 150)), isTrue);
    expect(
      model.trails.first.opacity(const Duration(milliseconds: 150)),
      closeTo(0.5, 0.01),
    );
    expect(model.tick(const Duration(milliseconds: 291)), isFalse);
    model.clear();
    expect(model.trails.every((trail) => trail.length == 0), isTrue);
  });
}
