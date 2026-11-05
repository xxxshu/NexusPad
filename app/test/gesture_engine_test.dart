import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/utils/gesture_engine.dart';

void main() {
  testWidgets('single-finger hold starts dragging at 250ms', (tester) async {
    var mouseDownCount = 0;
    var mouseUpCount = 0;
    final engine = GestureEngine(
      GestureCallbacks(
        onMouseDown: () => mouseDownCount++,
        onMouseUp: () => mouseUpCount++,
      ),
    );

    engine.handlePointerDown(
      const PointerDownEvent(pointer: 1, position: Offset(40, 40)),
    );
    await tester.pump(const Duration(milliseconds: 249));
    expect(mouseDownCount, 0);
    expect(engine.mode, GestureMode.singleFinger);

    await tester.pump(const Duration(milliseconds: 1));
    expect(mouseDownCount, 1);
    expect(engine.mode, GestureMode.drag);

    engine.handlePointerUp(
      const PointerUpEvent(pointer: 1, position: Offset(40, 40)),
    );
    expect(mouseUpCount, 1);
    engine.dispose();
  });

  test('third finger cancels the sequence without mouse actions', () {
    var clickCount = 0;
    var rightClickCount = 0;
    var moveCount = 0;
    var scrollCount = 0;
    final engine = GestureEngine(
      GestureCallbacks(
        onClick: () => clickCount++,
        onRightClick: () => rightClickCount++,
        onMove: (_, _) => moveCount++,
        onScroll: (_, _) => scrollCount++,
      ),
    );

    engine.handlePointerDown(
      const PointerDownEvent(pointer: 1, position: Offset(40, 40)),
    );
    engine.handlePointerDown(
      const PointerDownEvent(pointer: 2, position: Offset(80, 40)),
    );
    engine.handlePointerDown(
      const PointerDownEvent(pointer: 3, position: Offset(120, 40)),
    );
    for (var i = 1; i <= 3; i++) {
      engine.handlePointerMove(
        PointerMoveEvent(
          pointer: i,
          position: Offset(40.0 + i * 40.0, 100.0),
        ),
      );
    }
    for (var i = 1; i <= 3; i++) {
      engine.handlePointerUp(
        PointerUpEvent(
          pointer: i,
          position: Offset(40.0 + i * 40.0, 100.0),
        ),
      );
    }

    expect(clickCount, 0);
    expect(rightClickCount, 0);
    expect(moveCount, 0);
    expect(scrollCount, 0);
    expect(engine.mode, GestureMode.idle);
    engine.dispose();
  });
}
