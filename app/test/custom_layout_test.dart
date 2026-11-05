import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nexuspad_app/screens/custom_layout_list_screen.dart';
import 'package:nexuspad_app/screens/custom_layout_editor_screen.dart';
import 'package:nexuspad_app/screens/gamepad_screen.dart';
import 'package:nexuspad_app/models/gamepad_layout.dart';
import 'package:nexuspad_app/services/ws_service.dart';

class _EditorHarness extends StatefulWidget {
  final GamepadLayout layout;

  const _EditorHarness({super.key, required this.layout});

  @override
  State<_EditorHarness> createState() => _EditorHarnessState();
}

class _EditorHarnessState extends State<_EditorHarness> {
  GamepadLayout? savedLayout;

  Future<void> _openEditor() async {
    final result = await Navigator.of(context).push<GamepadLayout>(
      MaterialPageRoute<GamepadLayout>(
        builder: (_) => CustomLayoutEditorScreen(layout: widget.layout),
      ),
    );
    if (result != null && mounted) {
      setState(() => savedLayout = result);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const Key('open-editor'),
          onPressed: _openEditor,
          child: const Text('打开编辑器'),
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('custom layout can be named and saved without lifecycle errors', (
    tester,
  ) async {
    final service = WsService();
    addTearDown(service.dispose);

    await tester.pumpWidget(
      MaterialApp(home: CustomLayoutListScreen(wsService: service)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('新建布局'));
    await tester.pumpAndSettle();

    expect(find.byType(CustomLayoutEditorScreen), findsOneWidget);
    expect(find.text('新建布局'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('命名布局'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '测试布局');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('测试布局'), findsOneWidget);

    await tester.drag(find.text('测试布局'), const Offset(-320, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑').hitTestable());
    await tester.pumpAndSettle();

    expect(find.byType(CustomLayoutEditorScreen), findsOneWidget);
    expect(find.text('测试布局'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.drag(find.text('测试布局'), const Offset(-320, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名').hitTestable());
    await tester.pumpAndSettle();

    expect(find.text('重命名布局'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '重命名后的布局');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('重命名后的布局'), findsOneWidget);
  });

  test('legacy and unknown JSON fields preserve the compatible contract', () {
    final layout = GamepadLayout.fromJson(<String, dynamic>{
      'schemaVersion': 1,
      'id': 'legacy-id',
      'name': 'Legacy',
      'createdAt': '2026-01-01T00:00:00Z',
      'family': 'ps',
      'unknownLayoutField': true,
      'elements': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'custom',
          'controlId': 'custom',
          'x': 2,
          'y': -1,
          'sizePercent': 200,
          'unknownElementField': 'ignored',
        },
        <String, dynamic>{
          'id': 'dpad-id',
          'controlId': 'dpad',
          'x': 0.25,
          'y': 0.75,
          'sizePercent': 40,
        },
        <String, dynamic>{
          'id': 'duplicate-control',
          'controlId': 'dpad',
          'x': 0.5,
          'y': 0.5,
          'sizePercent': 60,
        },
        <String, dynamic>{'id': 'xbox-only', 'controlId': 'face_a'},
        <String, dynamic>{
          'id': 'dpad-id',
          'controlId': 'right_stick',
          'x': 0.8,
          'y': 0.2,
        },
      ],
    });

    expect(layout.id, 'legacy-id');
    expect(layout.family, GamepadFamily.ds4);
    expect(layout.elements.map((element) => element.controlId), <String>[
      'custom',
      'dpad',
      'right_stick',
    ]);
    expect(layout.elements.map((element) => element.id).toSet(), hasLength(3));
    expect(layout.elements.first.x, 1);
    expect(layout.elements.first.y, 0);
    expect(layout.elements.first.sizePercent, 200);
    final roundTrip = GamepadLayout.fromNativeJson(layout.toNativeJson());
    expect(roundTrip.toJson(), layout.toJson());
  });

  test('size scale keeps legacy values and extends the upper range', () {
    final legacy = GamepadLayout.fromJson(<String, dynamic>{
      'schemaVersion': 2,
      'family': 'xbox',
      'elements': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'legacy-face',
          'controlId': 'face_a',
          'x': 0.5,
          'y': 0.5,
          'sizePercent': 100,
        },
      ],
    });
    final legacyFace = legacy.elements.singleWhere(
      (element) => element.controlId == 'face_a',
    );
    expect(legacyFace.sizePercent, 100);
    expect(legacy.toJson()['schemaVersion'], 2);
    final legacyJsonElements = legacy.toJson()['elements'] as List<dynamic>;
    expect(
      legacyJsonElements.singleWhere(
        (element) => element['controlId'] == 'face_a',
      )['sizePercent'],
      100,
    );

    final current = GamepadLayout.fromJson(<String, dynamic>{
      'schemaVersion': 2,
      'family': 'xbox',
      'elements': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'current-face',
          'controlId': 'face_a',
          'x': 0.5,
          'y': 0.5,
          'sizePercent': 200,
        },
      ],
    });
    final currentFace = current.elements.singleWhere(
      (element) => element.controlId == 'face_a',
    );
    expect(currentFace.sizePercent, 200);
    expect(currentFace.sizePercent * GamepadLayout.sizeSliderScale, 100);
  });

  test('layout bounds safely handle controls larger than the canvas', () {
    expect(
      layoutControlCenter(
        normalizedPosition: 0,
        canvasExtent: 40,
        controlExtent: 120,
      ),
      20,
    );
    expect(
      normalizedLayoutHalfExtent(controlExtent: 120, canvasExtent: 40),
      0.5,
    );
    expect(
      layoutControlCenter(
        normalizedPosition: 0,
        canvasExtent: 200,
        controlExtent: 40,
      ),
      20,
    );
    expect(
      layoutControlCenter(
        normalizedPosition: 1,
        canvasExtent: 200,
        controlExtent: 40,
      ),
      180,
    );
  });

  testWidgets('editor cancel does not mutate the source layout', (
    tester,
  ) async {
    final source = GamepadLayout(
      id: 'cancel-id',
      name: 'Cancel',
      createdAt: 'now',
    );
    final original = source.toJson();
    await tester.pumpWidget(
      MaterialApp(home: CustomLayoutEditorScreen(layout: source)),
    );
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(CustomLayoutEditorScreen))).pop();
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    expect(source.toJson(), original);
  });

  testWidgets('editor panel overlays the canvas and can collapse and move', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final source = GamepadLayout(
      id: 'panel-id',
      name: 'Panel',
      createdAt: 'now',
    );
    await tester.pumpWidget(
      MaterialApp(home: CustomLayoutEditorScreen(layout: source)),
    );
    await tester.pumpAndSettle();

    final panel = find.byKey(const Key('custom-layout-control-panel'));
    final handle = find.byKey(const Key('custom-layout-panel-drag-handle'));
    final toggle = find.byKey(const Key('custom-layout-panel-toggle'));
    expect(panel, findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('控件板'), findsNothing);
    expect(handle, findsOneWidget);
    final panelTop = tester.getTopLeft(panel).dy;
    final familyLabel = tester.getRect(find.text('手柄类型'));
    expect(familyLabel.top, greaterThanOrEqualTo(panelTop + 56));
    expect(
      find.byKey(const Key('custom-layout-control-picker')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('custom-layout-save-button')), findsOneWidget);
    final familyField = tester.getRect(
      find.byKey(const Key('custom-layout-family-field')),
    );
    final controlField = tester.getRect(
      find.byKey(const Key('custom-layout-control-field')),
    );
    expect(controlField.top, greaterThan(familyField.bottom));
    expect(controlField.left, closeTo(familyField.left, 0.001));
    expect(controlField.right, closeTo(familyField.right, 0.001));
    expect(
      tester.getSize(find.byKey(const Key('custom-layout-editor-stack'))),
      const Size(1000, 600),
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key == const Key('custom-layout-editor-stack') &&
            widget is Stack,
      ),
      findsOneWidget,
    );
    final upArrow = tester.getRect(find.byIcon(Icons.keyboard_arrow_up));
    final leftArrow = tester.getRect(find.byIcon(Icons.keyboard_arrow_left));
    final downArrow = tester.getRect(find.byIcon(Icons.keyboard_arrow_down));
    final rightArrow = tester.getRect(find.byIcon(Icons.keyboard_arrow_right));
    expect(upArrow.bottom, lessThanOrEqualTo(leftArrow.top));
    expect(upArrow.left, greaterThan(familyField.right));
    expect(leftArrow.top, closeTo(rightArrow.top, 0.001));
    expect(downArrow.top, greaterThan(leftArrow.bottom));
    expect(upArrow.center.dx, closeTo(downArrow.center.dx, 0.001));
    final sizeSlider = tester.getRect(
      find.byKey(const Key('custom-layout-size-slider')),
    );
    final deleteButton = tester.getRect(
      find.byKey(const Key('custom-layout-delete-button')),
    );
    expect(find.text('移除控件'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
    final sizeText = tester.getRect(find.text('尺寸：25%'));
    expect(controlField.bottom, lessThan(sizeText.top));
    expect(sizeSlider.right, lessThan(deleteButton.left));
    expect(sizeSlider.center.dy, closeTo(deleteButton.center.dy, 0.001));
    final panelRect = tester.getRect(panel);
    expect(panelRect.bottom - sizeSlider.bottom, closeTo(16, 0.001));
    final selectionHighlight = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('layout-selection-highlight-custom')),
    );
    final selectionDecoration = selectionHighlight.decoration as BoxDecoration;
    expect(selectionDecoration.border, isNull);
    expect(selectionDecoration.boxShadow, isNotEmpty);

    final before = tester.getTopLeft(panel);
    await tester.drag(handle, const Offset(-180, 40));
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(panel);
    expect(after.dx, lessThan(before.dx));
    expect(after.dy, greaterThan(before.dy));

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('custom-layout-control-picker')), findsNothing);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('custom-layout-control-picker')),
      findsOneWidget,
    );
  });

  testWidgets('editor adds, moves, resizes, deletes, and saves controls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final harnessKey = GlobalKey<_EditorHarnessState>();
    final source = GamepadLayout(
      id: 'interaction-id',
      name: 'Interaction',
      createdAt: 'now',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: _EditorHarness(key: harnessKey, layout: source),
      ),
    );
    await tester.tap(find.byKey(const Key('open-editor')));
    await tester.pumpAndSettle();

    tester
        .widget<DropdownButton<String>>(
          find.byKey(const Key('custom-layout-control-picker')),
        )
        .onChanged!('face_a');
    await tester.pumpAndSettle();

    final addedElement = find.byWidgetPredicate((widget) {
      final key = widget.key;
      return widget is Listener &&
          key is ValueKey<String> &&
          key.value.startsWith('layout-element-') &&
          key.value != 'layout-element-custom';
    });
    expect(addedElement, findsOneWidget);
    await tester.drag(addedElement, const Offset(48, -24));
    await tester.pumpAndSettle();

    final rightArrow = find.byIcon(Icons.keyboard_arrow_right);
    final gesture = await tester.startGesture(tester.getCenter(rightArrow));
    await tester.pump(const Duration(milliseconds: 520));
    await gesture.up();
    await tester.pump();

    final slider = tester.widget<Slider>(
      find.byKey(const Key('custom-layout-size-slider')),
    );
    slider.onChanged!(80);
    await tester.pump();

    tester
        .widget<DropdownButton<String>>(
          find.byKey(const Key('custom-layout-control-picker')),
        )
        .onChanged!('face_b');
    await tester.pumpAndSettle();
    final deleteButton = find.byKey(const Key('custom-layout-delete-button'));
    await tester.ensureVisible(deleteButton);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(TextButton, '保存'));
    await tester.pumpAndSettle();

    final saved = harnessKey.currentState!.savedLayout!;
    final faceA = saved.elements.singleWhere(
      (element) => element.controlId == 'face_a',
    );
    // The full-screen canvas is wider than the former split-view canvas, and
    // each nudge is now exactly one logical pixel.
    expect(faceA.x, greaterThan(0.54));
    expect(faceA.y, lessThan(0.62));
    expect(faceA.sizePercent, 160);
    expect(
      saved.elements.where((element) => element.controlId == 'face_b'),
      isEmpty,
    );
    expect(source.elements.map((element) => element.controlId), <String>[
      LayoutElement.customId,
    ]);
  });

  testWidgets('size slider maps 50 to the former 100 percent geometry', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final source = GamepadLayout(
      id: 'size-scale-id',
      name: 'Size scale',
      createdAt: 'now',
      elements: <LayoutElement>[
        LayoutElement(
          id: LayoutElement.customId,
          controlId: LayoutElement.customId,
          x: 0.5,
          y: 0.5,
          sizePercent: 100,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(home: CustomLayoutEditorScreen(layout: source)),
    );
    await tester.pumpAndSettle();

    final sliderFinder = find.byKey(const Key('custom-layout-size-slider'));
    final slider = tester.widget<Slider>(sliderFinder);
    final control = find.byKey(
      const ValueKey('layout-selection-highlight-custom'),
    );
    expect(slider.min, 0);
    expect(slider.max, 100);
    expect(slider.divisions, 100);
    expect(slider.value, 50);
    expect(tester.getSize(control), const Size.square(64));

    slider.onChanged!(100);
    await tester.pump();
    expect(find.text('尺寸：100%'), findsOneWidget);
    expect(tester.getSize(control), const Size.square(128));

    tester.widget<Slider>(sliderFinder).onChanged!(0);
    await tester.pump();
    expect(find.text('尺寸：0%'), findsOneWidget);
    expect(tester.getSize(control), Size.zero);

    tester.widget<Slider>(sliderFinder).onChanged!(25);
    await tester.pump();
    expect(find.text('尺寸：25%'), findsOneWidget);
    expect(tester.getSize(control), const Size.square(32));
  });

  testWidgets('nudge moves one pixel and long press keeps repeating', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final harnessKey = GlobalKey<_EditorHarnessState>();
    final source = GamepadLayout(
      id: 'nudge-id',
      name: 'Nudge',
      createdAt: 'now',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: _EditorHarness(key: harnessKey, layout: source),
      ),
    );
    await tester.tap(find.byKey(const Key('open-editor')));
    await tester.pumpAndSettle();
    final canvasWidth = tester
        .getSize(find.byKey(const Key('custom-layout-editor-stack')))
        .width;

    await tester.tap(find.byIcon(Icons.keyboard_arrow_right));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('custom-layout-save-button')));
    await tester.pumpAndSettle();
    final oneTap = harnessKey.currentState!.savedLayout!.elements.singleWhere(
      (element) => element.controlId == LayoutElement.customId,
    );
    expect(oneTap.x, closeTo(0.5 + 1 / canvasWidth, 1e-9));

    await tester.tap(find.byKey(const Key('open-editor')));
    await tester.pumpAndSettle();
    final rightArrow = find.byIcon(Icons.keyboard_arrow_right);
    final gesture = await tester.startGesture(tester.getCenter(rightArrow));
    await tester.pump(const Duration(milliseconds: 520));
    await gesture.up();
    await tester.pump();
    await tester.tap(find.byKey(const Key('custom-layout-save-button')));
    await tester.pumpAndSettle();
    final longPress = harnessKey.currentState!.savedLayout!.elements
        .singleWhere((element) => element.controlId == LayoutElement.customId);
    expect(longPress.x, greaterThan(0.5 + 3 / canvasWidth));
  });

  testWidgets('editor and runtime use identical custom canvas coordinates', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final layout = GamepadLayout(
      id: 'geometry-id',
      name: 'Geometry',
      createdAt: 'now',
      elements: <LayoutElement>[
        LayoutElement(
          id: LayoutElement.customId,
          controlId: LayoutElement.customId,
          x: 0.5,
          y: 0.5,
          sizePercent: 50,
        ),
        LayoutElement(
          id: 'face-a-geometry',
          controlId: 'face_a',
          x: 0.3,
          y: 0.4,
          sizePercent: 50,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(home: CustomLayoutEditorScreen(layout: layout)),
    );
    await tester.pumpAndSettle();
    final editorCenter = tester.getCenter(
      find.byKey(const ValueKey('layout-selection-highlight-face-a-geometry')),
    );

    final service = WsService();
    addTearDown(service.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: GamepadScreen(
          wsService: service,
          mode: 'xbox',
          customLayout: layout,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    final runtimeCenter = tester.getCenter(
      find.byKey(const ValueKey('runtime-layout-element-face-a-geometry')),
    );
    expect(runtimeCenter.dx, closeTo(editorCenter.dx, 0.001));
    expect(runtimeCenter.dy, closeTo(editorCenter.dy, 0.001));
  });

  testWidgets('family switch requires confirmation and removes old controls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final harnessKey = GlobalKey<_EditorHarnessState>();
    final source = GamepadLayout(
      id: 'family-id',
      name: 'Family',
      createdAt: 'now',
      elements: <LayoutElement>[
        LayoutElement(
          id: LayoutElement.customId,
          controlId: LayoutElement.customId,
          x: 0.5,
          y: 0.5,
          sizePercent: 50,
        ),
        LayoutElement(
          id: 'face-a-id',
          controlId: 'face_a',
          x: 0.7,
          y: 0.6,
          sizePercent: 50,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: _EditorHarness(key: harnessKey, layout: source),
      ),
    );
    await tester.tap(find.byKey(const Key('open-editor')));
    await tester.pumpAndSettle();

    Future<void> chooseDs4() async {
      tester
          .widget<DropdownButton<GamepadFamily>>(
            find.byKey(const Key('custom-layout-family-picker')),
          )
          .onChanged!(GamepadFamily.ds4);
      await tester.pumpAndSettle();
    }

    await chooseDs4();
    expect(find.text('切换控件类型'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropdownButton<GamepadFamily>>(
            find.byKey(const Key('custom-layout-family-picker')),
          )
          .value,
      GamepadFamily.xbox,
    );
    expect(
      find.byKey(const ValueKey('layout-element-face-a-id')),
      findsOneWidget,
    );

    await chooseDs4();
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('layout-element-face-a-id')),
      findsNothing,
    );

    tester
        .widget<DropdownButton<String>>(
          find.byKey(const Key('custom-layout-control-picker')),
        )
        .onChanged!('face_cross');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '保存'));
    await tester.pumpAndSettle();

    final saved = harnessKey.currentState!.savedLayout!;
    expect(saved.family, GamepadFamily.ds4);
    expect(saved.elements.map((element) => element.controlId), <String>[
      LayoutElement.customId,
      'face_cross',
    ]);
    expect(source.family, GamepadFamily.xbox);
    expect(source.elements.map((element) => element.controlId), <String>[
      LayoutElement.customId,
      'face_a',
    ]);
  });
}
