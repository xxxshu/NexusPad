import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/models/ds4_touch_fallback.dart';
import 'package:nexuspad_app/models/protocol.dart';

void main() {
  test('fallback keeps two stable slots and ignores a third pointer', () {
    final samples = <TouchSampleV1>[];
    final state = Ds4TouchFallback(
      samples.add,
      keepalive: const Duration(milliseconds: 20),
    );
    const size = Size(200, 100);
    state.down(1, const Offset(10, 10), Duration.zero, size);
    state.down(2, const Offset(190, 90), Duration.zero, size);
    state.down(3, const Offset(100, 50), Duration.zero, size);
    expect(samples.last.slot1.active, isTrue);
    expect(samples.last.slot2.active, isTrue);
    expect(samples.length, 2);
    final firstId = samples.last.slot1.trackingId;
    state.up(1, const Offset(10, 10), const Duration(milliseconds: 300), size);
    expect(samples.last.slot1.active, isFalse);
    expect(samples.last.slot2.active, isTrue);
    expect(samples.last.slot1.trackingId, firstId);
  });

  test('tap pulses button and long press releases with primary up', () {
    final samples = <TouchSampleV1>[];
    final state = Ds4TouchFallback(
      samples.add,
      keepalive: const Duration(milliseconds: 20),
    );
    const size = Size(200, 100);
    state.down(1, const Offset(20, 20), Duration.zero, size);
    state.up(1, const Offset(20, 20), const Duration(milliseconds: 100), size);
    expect(samples.last.touchpadButtonDown, isTrue);
    state.tick(const Duration(milliseconds: 133));
    expect(samples.last.touchpadButtonDown, isFalse);

    state.down(2, const Offset(20, 20), const Duration(seconds: 1), size);
    state.tick(const Duration(milliseconds: 1350));
    expect(samples.last.touchpadButtonDown, isTrue);
    state.up(2, const Offset(20, 20), const Duration(milliseconds: 1400), size);
    expect(samples.last.touchpadButtonDown, isFalse);
  });

  test('force release clears both slots without generating a tap', () {
    final samples = <TouchSampleV1>[];
    final state = Ds4TouchFallback(
      samples.add,
      keepalive: const Duration(milliseconds: 30),
    );
    state.down(1, const Offset(30, 30), Duration.zero, const Size(100, 100));
    state.forceRelease(const Duration(milliseconds: 10));
    expect(samples.last.forceRelease, isTrue);
    expect(samples.last.slot1.active, isFalse);
    expect(samples.last.slot2.active, isFalse);
    expect(samples.last.touchpadButtonDown, isFalse);
  });
}
