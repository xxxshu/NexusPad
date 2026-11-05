import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/models/gamepad_layout.dart';
import 'package:nexuspad_app/screens/gamepad_screen.dart';
import 'package:nexuspad_app/services/ws_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('trigger fill keeps the dark edge toward controller center', () {
    final left = triggerFillGradient(true, Colors.blue);
    final right = triggerFillGradient(false, Colors.blue);

    expect(left.begin, Alignment.centerLeft);
    expect(left.end, Alignment.centerRight);
    expect(right.begin, Alignment.centerRight);
    expect(right.end, Alignment.centerLeft);
    expect(left.colors.first.a, closeTo(0.04, 0.001));
    expect(left.colors.last.a, closeTo(0.82, 0.001));
    expect(right.colors.first.a, closeTo(0.04, 0.001));
    expect(right.colors.last.a, closeTo(0.82, 0.001));
  });

  for (final viewport in <Size>[
    const Size(640, 360),
    const Size(800, 400),
    const Size(1000, 500),
  ]) {
    testWidgets('default gamepads satisfy geometry at $viewport', (
      tester,
    ) async {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final wsService = WsService();
      addTearDown(wsService.dispose);

      Future<void> pumpMode(String mode) async {
        await tester.pumpWidget(
          MaterialApp(
            home: GamepadScreen(wsService: wsService, mode: mode),
          ),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.takeException(), isNull);
      }

      Rect rectOf<T extends Widget>(bool Function(T widget) matches) {
        final finder = find.byWidgetPredicate(
          (widget) => widget is T && matches(widget),
        );
        expect(finder, findsOneWidget);
        return tester.getRect(finder);
      }

      void expectInsideViewport(Rect rect) {
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(viewport.width));
        expect(rect.bottom, lessThanOrEqualTo(viewport.height));
      }

      void expectSameCenter(Rect first, Rect second) {
        expect(first.center.dx, closeTo(second.center.dx, 0.01));
        expect(first.center.dy, closeTo(second.center.dy, 0.01));
      }

      void expectSameRect(Rect first, Rect second) {
        expect(first.left, closeTo(second.left, 0.01));
        expect(first.top, closeTo(second.top, 0.01));
        expect(first.width, closeTo(second.width, 0.01));
        expect(first.height, closeTo(second.height, 0.01));
      }

      await pumpMode('xbox');
      final lt = rectOf<TriggerBar>((widget) => widget.label == 'LT');
      final rt = rectOf<TriggerBar>((widget) => widget.label == 'RT');
      final lb = rectOf<ShoulderBtn>((widget) => widget.label == 'LB');
      final rb = rectOf<ShoulderBtn>((widget) => widget.label == 'RB');
      final xboxDpad = rectOf<DPadWidget>(
        (widget) => widget.family == GamepadControlFamily.xbox,
      );
      final xboxFaceCluster = tester.getRect(find.byType(FaceCluster));
      final xboxFaceButtons = tester
          .widgetList<FaceBtn>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is FaceBtn &&
                  widget.family == GamepadControlFamily.xbox,
            ),
          )
          .toList();
      final xboxHome = rectOf<HomeBtn>((widget) => widget.icon == 'Xbox');
      final xboxView = rectOf<CenterBtn>((widget) => widget.label == 'VIEW');
      final xboxMenu = rectOf<CenterBtn>((widget) => widget.label == 'MENU');
      final xboxLs = rectOf<StickPressBtn>((widget) => widget.label == 'LS');
      final xboxRs = rectOf<StickPressBtn>((widget) => widget.label == 'RS');
      final xboxLeftStick = tester.getRect(
        find.byKey(const ValueKey('xbox-left-stick')),
      );
      final xboxRightStick = tester.getRect(
        find.byKey(const ValueKey('xbox-right-stick')),
      );
      final expectedOldTriggerWidth = (viewport.width - 32 - 6) / 2;

      expect(lt.width, closeTo(expectedOldTriggerWidth / 2, 0.01));
      expect(rt.width, closeTo(expectedOldTriggerWidth / 2, 0.01));
      expect(lt.height, closeTo(57, 0.01));
      expect(rt.height, closeTo(57, 0.01));
      expect(lb.right, closeTo(lt.right, 0.01));
      expect(rb.left, closeTo(rt.left, 0.01));
      expect(xboxFaceCluster.width, closeTo(xboxDpad.width, 0.01));
      expect(xboxFaceCluster.height, closeTo(xboxDpad.height, 0.01));
      expect(xboxHome.top, closeTo(15, 0.01));
      expect(xboxView.center.dy, closeTo(xboxLs.center.dy, 0.01));
      expect(xboxMenu.center.dy, closeTo(xboxLs.center.dy, 0.01));
      expect(xboxMenu.left - xboxView.right, closeTo(60, 0.01));
      expect(xboxLs.left - xboxLeftStick.right, closeTo(20, 0.01));
      expect(xboxRightStick.left - xboxRs.right, closeTo(20, 0.01));
      final viewIconTransform = tester.widget<Transform>(
        find.byKey(const ValueKey('xbox-view-icon-scale')),
      );
      expect(
        viewIconTransform.transform.getMaxScaleOnAxis(),
        closeTo(1.4, 0.001),
      );
      for (final rect in <Rect>[lt, rt, lb, rb]) {
        expectInsideViewport(rect);
      }

      await pumpMode('ps');
      final l2 = rectOf<TriggerBar>((widget) => widget.label == 'L2');
      final r2 = rectOf<TriggerBar>((widget) => widget.label == 'R2');
      final l1 = rectOf<ShoulderBtn>((widget) => widget.label == 'L1');
      final r1 = rectOf<ShoulderBtn>((widget) => widget.label == 'R1');
      final ps = rectOf<HomeBtn>((widget) => widget.icon == 'PS');
      expect(find.text('TOUCH'), findsNothing);
      final create = rectOf<CenterBtn>((widget) => widget.label == 'CREATE');
      final menu = rectOf<CenterBtn>((widget) => widget.label == 'MENU');
      final l3 = rectOf<StickPressBtn>((widget) => widget.label == 'L3');
      final r3 = rectOf<StickPressBtn>((widget) => widget.label == 'R3');
      final dpad = rectOf<DPadWidget>(
        (widget) => widget.family == GamepadControlFamily.ds4,
      );
      final dpadUp = tester.getRect(
        find.byKey(const ValueKey('ps-dpad-arm-u')),
      );
      final dpadLeft = tester.getRect(
        find.byKey(const ValueKey('ps-dpad-arm-l')),
      );
      final faceCluster = tester.getRect(find.byType(FaceCluster));
      final psFaceButtons = tester
          .widgetList<FaceBtn>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is FaceBtn &&
                  widget.family == GamepadControlFamily.ds4,
            ),
          )
          .toList();
      final leftStick = tester.getRect(
        find.byKey(const ValueKey('ps-left-stick')),
      );
      final rightStick = tester.getRect(
        find.byKey(const ValueKey('ps-right-stick')),
      );
      final touchSurface = tester.getRect(
        find.byKey(const ValueKey('ps-touchpad-surface')),
      );
      expect(
        find.byKey(const ValueKey('ps-touchpad-surface')).hitTestable(),
        findsOneWidget,
      );
      final mainLeft = 14.0;
      final mainWidth = viewport.width - 28;
      final mainHeight = viewport.height - 127;
      final expectedDpadSize = (mainHeight * 0.3).clamp(62.0, 96.0) * 1.5;
      final expectedPsSize = (mainHeight * 0.22).clamp(56.0, 74.0) * 0.7;
      final expectedTouchSurfaceWidth =
          (mainWidth * 0.3).clamp(170.0, 260.0) + 65;
      final expectedTouchSurfaceHeight =
          (mainHeight * 0.29).clamp(64.0, 92.0) * 2.5 - 10;
      final leftRegionCenter = mainLeft + mainWidth * 0.16;
      final rightRegionCenter = mainLeft + mainWidth * 0.84;

      expect(l2.width, closeTo(expectedOldTriggerWidth / 2, 0.01));
      expect(r2.width, closeTo(expectedOldTriggerWidth / 2, 0.01));
      expect(l2.height, closeTo(57, 0.01));
      expect(r2.height, closeTo(57, 0.01));
      expect(l1.right, closeTo(l2.right, 0.01));
      expect(r1.left, closeTo(r2.left, 0.01));
      expectSameRect(lt, l2);
      expectSameRect(rt, r2);
      expectSameRect(lb, l1);
      expectSameRect(rb, r1);
      final formerTouchHeight = (mainHeight * 0.09).clamp(26.0, 36.0);
      expect(
        ps.bottom,
        closeTo(viewport.height - 28 - formerTouchHeight, 0.01),
      );
      expect(create.right, closeTo(l1.right, 0.01));
      expect(menu.left, closeTo(r1.left, 0.01));
      expect(create.top - l1.top, closeTo(54, 0.01));
      expect(menu.top - r1.top, closeTo(54, 0.01));
      expect(create.height / create.width, greaterThan(1.9));
      expect(menu.height / menu.width, greaterThan(1.9));
      expect(dpad.width, closeTo(expectedDpadSize * 1.15, 0.01));
      expect(dpad.height, closeTo(expectedDpadSize * 1.15, 0.01));
      final originalArmSize = expectedDpadSize / 3;
      expect(dpadUp.width, closeTo(originalArmSize * 1.5, 0.01));
      expect(dpadUp.height, closeTo(originalArmSize * 1.5, 0.01));
      expect(
        dpad.center.dy - dpadUp.center.dy,
        closeTo(originalArmSize * 0.95, 0.01),
      );
      expect(
        dpad.center.dx - dpadLeft.center.dx,
        closeTo(originalArmSize * 0.95, 0.01),
      );
      final createIconTransform = tester.widget<Transform>(
        find.byKey(const ValueKey('ps-create-icon-scale')),
      );
      expect(
        createIconTransform.transform.getMaxScaleOnAxis(),
        closeTo(1.5, 0.001),
      );
      expect(dpad.center.dx, closeTo(leftRegionCenter - 30, 0.01));
      expect(faceCluster.center.dx, closeTo(rightRegionCenter + 30, 0.01));
      expectSameCenter(xboxLeftStick, dpad);
      expectSameCenter(xboxDpad, leftStick);
      expectSameCenter(xboxRightStick, rightStick);
      expectSameRect(xboxFaceCluster, faceCluster);
      expect(xboxDpad.width, closeTo(dpad.width, 0.01));
      expect(xboxDpad.height, closeTo(dpad.height, 0.01));
      expect(faceCluster.width, closeTo(dpad.width, 0.01));
      expect(faceCluster.height, closeTo(dpad.height, 0.01));
      expect(psFaceButtons, hasLength(4));
      expect(xboxFaceButtons, hasLength(4));
      for (final button in psFaceButtons) {
        expect(button.size, closeTo(faceCluster.width * 0.4 - 5, 0.01));
      }
      for (var index = 0; index < xboxFaceButtons.length; index++) {
        expect(
          xboxFaceButtons[index].size,
          closeTo(psFaceButtons[index].size, 0.01),
        );
      }
      expect(leftStick.center.dx, closeTo(leftRegionCenter + 45, 0.01));
      expect(rightStick.center.dx, closeTo(rightRegionCenter - 45, 0.01));
      expect(l3.left - leftStick.right, closeTo(20, 0.01));
      expect(rightStick.left - r3.right, closeTo(20, 0.01));
      expect(ps.width, closeTo(expectedPsSize, 0.01));
      expect(ps.height, closeTo(expectedPsSize, 0.01));
      expect(touchSurface.center.dx, closeTo(viewport.width / 2, 0.01));
      expect(touchSurface.top, closeTo(l2.top, 0.01));
      expect(touchSurface.width, closeTo(expectedTouchSurfaceWidth, 0.01));
      expect(touchSurface.height, closeTo(expectedTouchSurfaceHeight, 0.01));
      expect(touchSurface.bottom, lessThan(ps.top));
      for (final rect in <Rect>[
        l2,
        r2,
        l1,
        r1,
        ps,
        create,
        menu,
        l3,
        r3,
        dpad,
        faceCluster,
        leftStick,
        rightStick,
        touchSurface,
      ]) {
        expectInsideViewport(rect);
      }
    });
  }

  testWidgets('D-pad has no center circle and keeps four direction targets', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DPadWidget(
            hitKey: GlobalKey(),
            size: 96,
            family: GamepadControlFamily.xbox,
            onButton: (_, _) {},
          ),
        ),
      ),
    );

    expect(find.byType(GestureDetector), findsNWidgets(4));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
      ),
      findsOneWidget,
    );
  });

  test('Xbox D-pad press gradients run from each outer edge to center', () {
    final expected = <String, (Alignment, Alignment)>{
      'u': (Alignment.topCenter, Alignment.center),
      'd': (Alignment.bottomCenter, Alignment.center),
      'l': (Alignment.centerLeft, Alignment.center),
      'r': (Alignment.centerRight, Alignment.center),
    };

    for (final entry in expected.entries) {
      final gradient = xboxDpadPressGradient(entry.key);
      expect(gradient.begin, entry.value.$1);
      expect(gradient.end, entry.value.$2);
      expect(gradient.colors.first, const Color(0xFF0062AB));
      expect(gradient.colors.last, const Color(0xFF08A1F5));
    }
  });

  testWidgets('Xbox D-pad press shows only the active direction highlight', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DPadWidget(
            hitKey: GlobalKey(),
            size: 120,
            family: GamepadControlFamily.xbox,
            onButton: (_, _) {},
          ),
        ),
      ),
    );

    final upTarget = find.byType(GestureDetector).first;
    final pointer = await tester.startGesture(tester.getCenter(upTarget));
    await tester.pump();

    expect(find.byKey(const ValueKey('xbox-dpad-highlight-u')), findsOneWidget);
    expect(find.byKey(const ValueKey('xbox-dpad-highlight-d')), findsNothing);

    await pointer.up();
    await tester.pump();
    expect(find.byKey(const ValueKey('xbox-dpad-highlight-u')), findsNothing);
  });

  test('DualShock 4 D-pad arm is one closed continuous shape', () {
    final path = psDPadArmPath(const Size(100, 100));
    final contours = path.computeMetrics().toList();
    final bounds = path.getBounds();

    expect(contours, hasLength(1));
    expect(contours.single.isClosed, isTrue);
    expect(bounds.width / bounds.height, closeTo(34 / 26, 0.001));
    expect(bounds.center.dx, closeTo(50, 0.001));
    expect(bounds.center.dy, closeTo(50, 0.001));
  });

  testWidgets('joystick release animation does not produce a paint assertion', (
    tester,
  ) async {
    final wsService = WsService();
    addTearDown(wsService.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: GamepadScreen(wsService: wsService, mode: 'ps'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    final stick = find.byKey(const ValueKey('ps-left-stick'));
    final gesture = await tester.startGesture(tester.getCenter(stick));
    await gesture.moveBy(const Offset(28, -18));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pump(const Duration(milliseconds: 110));

    expect(tester.takeException(), isNull);
  });

  testWidgets('custom-layout D-pad can retain its center decoration', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DPadWidget(
            hitKey: GlobalKey(),
            size: 96,
            family: GamepadControlFamily.xbox,
            showCenter: true,
            onButton: (_, _) {},
          ),
        ),
      ),
    );

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
      ),
      findsNWidgets(2),
    );
  });

  for (final family in GamepadFamily.values) {
    testWidgets(
      'custom $family layout renders the complete shared control catalog',
      (tester) async {
        tester.view.physicalSize = const Size(800, 400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final wsService = WsService();
        addTearDown(wsService.dispose);
        final controlIds = LayoutElement.controlIds[family]!;
        final elements = <LayoutElement>[
          for (var index = 0; index < controlIds.length; index++)
            LayoutElement(
              id: 'element-$index',
              controlId: controlIds[index],
              x: 0.08 + (index % 8) * 0.12,
              y: index < 8 ? 0.3 : 0.72,
              sizePercent: 35,
            ),
        ];
        final layout = GamepadLayout(
          id: 'all-controls-${family.name}',
          name: 'All controls',
          createdAt: 'now',
          family: family,
          elements: elements,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ExcludeSemantics(
              child: GamepadScreen(
                wsService: wsService,
                mode: family.wireValue,
                customLayout: layout,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 150));

        expect(
          find.byType(GamepadLayoutControl),
          findsNWidgets(controlIds.length),
        );
        expect(find.byType(DPadWidget), findsOneWidget);
        expect(
          tester.widget<DPadWidget>(find.byType(DPadWidget)).showCenter,
          isFalse,
        );
        expect(find.byType(TriggerBar), findsNWidgets(2));
        expect(find.byType(ShoulderBtn), findsNWidgets(2));
        expect(find.byType(StickPressBtn), findsNWidgets(2));
        expect(find.byType(CenterBtn), findsNWidgets(2));
        expect(find.byType(HomeBtn), findsOneWidget);
        expect(find.byType(FaceBtn), findsNWidgets(4));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('shared custom face controls preserve protocol button bits', (
    tester,
  ) async {
    final events = <(int, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GamepadLayoutControl(
              element: LayoutElement(
                id: 'cross',
                controlId: 'face_cross',
                x: 0.5,
                y: 0.5,
                sizePercent: 50,
              ),
              size: const Size.square(54),
              family: GamepadControlFamily.ds4,
              hitKey: GlobalKey(),
              onButton: (bit, pressed) => events.add((bit, pressed)),
              onLeftStickChanged: (_, _) {},
              onRightStickChanged: (_, _) {},
              onLeftTriggerChanged: (_) {},
              onRightTriggerChanged: (_) {},
              onGuideDown: () {},
              onGuideUp: () {},
              onGuideLongPress: () {},
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(FaceBtn)),
    );
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(events, <(int, bool)>[(0, true), (0, false)]);
  });

  testWidgets('shared custom controls mirror native visual button state', (
    tester,
  ) async {
    const nativeButtons = (1 << 4) | (1 << 0);
    final common = <String, Object>{
      'onButton': (int _, bool _) {},
      'onLeftStickChanged': (double _, double _) {},
      'onRightStickChanged': (double _, double _) {},
      'onLeftTriggerChanged': (double _) {},
      'onRightTriggerChanged': (double _) {},
      'onGuideDown': () {},
      'onGuideUp': () {},
      'onGuideLongPress': () {},
    };

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              GamepadLayoutControl(
                element: LayoutElement(
                  id: 'native-dpad',
                  controlId: 'dpad',
                  x: 0.25,
                  y: 0.5,
                  sizePercent: 50,
                ),
                size: const Size.square(96),
                family: GamepadControlFamily.xbox,
                hitKey: GlobalKey(),
                nativeButtons: nativeButtons,
                onButton: common['onButton'] as void Function(int, bool),
                onLeftStickChanged:
                    common['onLeftStickChanged']
                        as void Function(double, double),
                onRightStickChanged:
                    common['onRightStickChanged']
                        as void Function(double, double),
                onLeftTriggerChanged:
                    common['onLeftTriggerChanged'] as ValueChanged<double>,
                onRightTriggerChanged:
                    common['onRightTriggerChanged'] as ValueChanged<double>,
                onGuideDown: common['onGuideDown'] as VoidCallback,
                onGuideUp: common['onGuideUp'] as VoidCallback,
                onGuideLongPress: common['onGuideLongPress'] as VoidCallback,
              ),
              GamepadLayoutControl(
                element: LayoutElement(
                  id: 'native-face',
                  controlId: 'face_a',
                  x: 0.75,
                  y: 0.5,
                  sizePercent: 50,
                ),
                size: const Size.square(54),
                family: GamepadControlFamily.xbox,
                hitKey: GlobalKey(),
                nativeButtons: nativeButtons,
                onButton: common['onButton'] as void Function(int, bool),
                onLeftStickChanged:
                    common['onLeftStickChanged']
                        as void Function(double, double),
                onRightStickChanged:
                    common['onRightStickChanged']
                        as void Function(double, double),
                onLeftTriggerChanged:
                    common['onLeftTriggerChanged'] as ValueChanged<double>,
                onRightTriggerChanged:
                    common['onRightTriggerChanged'] as ValueChanged<double>,
                onGuideDown: common['onGuideDown'] as VoidCallback,
                onGuideUp: common['onGuideUp'] as VoidCallback,
                onGuideLongPress: common['onGuideLongPress'] as VoidCallback,
              ),
            ],
          ),
        ),
      ),
    );

    expect(
      tester.widget<DPadWidget>(find.byType(DPadWidget)).nativeButtons,
      nativeButtons,
    );
    expect(tester.widget<FaceBtn>(find.byType(FaceBtn)).nativeActive, isTrue);
  });

  testWidgets('DualShock 4 face glyph uses centered custom painting', (
    tester,
  ) async {
    Widget face(String label) => MaterialApp(
      home: Scaffold(
        body: FaceBtn(
          label: label,
          color: Colors.green,
          family: GamepadControlFamily.ds4,
          size: 50,
          onChanged: (_) {},
        ),
      ),
    );

    for (final label in <String>['△', '□', '○', '✕']) {
      await tester.pumpWidget(face(label));
      expect(find.text(label), findsNothing);
      final glyph = find.descendant(
        of: find.byType(FaceBtn),
        matching: find.byType(CustomPaint),
      );
      expect(glyph, findsOneWidget);
      final buttonSize = tester.getSize(find.byType(FaceBtn));
      final glyphSize = tester.getSize(glyph);
      expect(buttonSize.width, closeTo(50, 0.01));
      expect(buttonSize.height, closeTo(50, 0.01));
      expect(glyphSize.width, closeTo(28, 0.01));
      expect(glyphSize.height, closeTo(28, 0.01));
    }
  });

  testWidgets('DualShock 4 touch surface exposes optional callbacks', (
    tester,
  ) async {
    Offset? start;
    Offset? move;
    var ended = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 220,
              height: 80,
              child: PsTouchpadSurface(
                onTouchStart: (value) => start = value,
                onTouchMove: (value) => move = value,
                onTouchEnd: () => ended = true,
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PsTouchpadSurface)),
    );
    await gesture.moveBy(const Offset(12, 6));
    await gesture.up();

    expect(start, isNotNull);
    expect(move, isNotNull);
    expect(ended, isTrue);
    expect(
      find.descendant(
        of: find.byType(PsTouchpadSurface),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'trigger replaces its label with pressure and uses even corners',
    (tester) async {
      double value = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 200,
              child: TriggerBar(
                label: 'L2',
                align: 'left',
                family: GamepadControlFamily.ds4,
                linear: true,
                onChanged: (next) => value = next,
              ),
            ),
          ),
        ),
      );

      final trigger = find.byType(TriggerBar);
      final gesture = await tester.startGesture(
        tester.getTopLeft(trigger) + const Offset(100, 20),
      );
      await tester.pump();
      expect(value, closeTo(0.5, 0.02));
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('L2'), findsNothing);

      final decorated = tester.widget<AnimatedContainer>(
        find.descendant(of: trigger, matching: find.byType(AnimatedContainer)),
      );
      final decoration = decorated.decoration! as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(16));
      await gesture.up();
      await tester.pump();
      expect(find.text('L2'), findsOneWidget);
    },
  );

  testWidgets('non-linear trigger shows 100 percent while held', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TriggerBar(
            label: 'RT',
            align: 'right',
            family: GamepadControlFamily.xbox,
            linear: false,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(TriggerBar)),
    );
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    await gesture.up();
  });

  testWidgets(
    'DualShock 4 touch surface exposes disconnect warning light state',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 220,
              height: 80,
              child: PsTouchpadSurface(disconnectWarning: true),
            ),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('ps-touchpad-light-warning')),
        findsOneWidget,
      );
    },
  );
}
