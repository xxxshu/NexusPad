import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:nexuspad_app/models/gamepad_layout.dart';
import 'package:nexuspad_app/screens/custom_layout_editor_screen.dart';
import 'package:nexuspad_app/screens/custom_layout_list_screen.dart';
import 'package:nexuspad_app/screens/gamepad_screen.dart';
import 'package:nexuspad_app/services/ws_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ListNavigationHarness extends StatelessWidget {
  const _ListNavigationHarness({required this.wsService});

  final WsService wsService;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const Key('open-custom-layout-list'),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => CustomLayoutListScreen(wsService: wsService),
            ),
          ),
          child: const Text('打开列表'),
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

  Future<WsService> pumpList(
    WidgetTester tester, {
    required Size viewport,
    List<GamepadLayout> layouts = const <GamepadLayout>[],
  }) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    await LayoutStorage.saveAll(layouts);
    final service = WsService();
    await tester.pumpWidget(
      MaterialApp(home: CustomLayoutListScreen(wsService: service)),
    );
    await tester.pumpAndSettle();
    return service;
  }

  GamepadLayout sampleLayout() => GamepadLayout(
    id: 'layout-1',
    name: '客厅手柄',
    createdAt: '2026-09-02T00:00:00Z',
    family: GamepadFamily.ds4,
  );

  GamepadLayout secondLayout() => GamepadLayout(
    id: 'layout-2',
    name: '旅行手柄',
    createdAt: '2026-09-02T00:01:00Z',
  );

  Finder surface(String id) =>
      find.byKey(ValueKey<String>('custom-layout-card-surface-$id'));

  Finder action(String actionName, String id) =>
      find.byKey(ValueKey<String>('custom-layout-$actionName-$id'));

  double surfaceOffset(WidgetTester tester, String id) {
    final transform = tester.widget<AnimatedContainer>(surface(id)).transform;
    return transform?.storage[12] ?? 0;
  }

  Future<void> openActions(WidgetTester tester, String id) async {
    await tester.drag(surface(id), const Offset(-320, 0));
    await tester.pumpAndSettle();
  }

  testWidgets('landscape list card only shows the layout name', (tester) async {
    final layout = sampleLayout();
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[layout],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(find.byKey(const Key('custom-layout-list-back')), findsOneWidget);
    expect(find.text('自定义布局'), findsOneWidget);
    final safeArea = tester.widget<SafeArea>(
      find.descendant(
        of: find.byType(CustomLayoutListScreen),
        matching: find.byType(SafeArea),
      ),
    );
    expect(safeArea.top, isFalse);
    expect(safeArea.left, isFalse);
    expect(safeArea.right, isFalse);
    expect(safeArea.bottom, isTrue);
    expect(safeArea.maintainBottomViewPadding, isTrue);
    expect(find.byKey(const Key('custom-layout-create')), findsOneWidget);
    expect(find.text('新建布局'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('custom-layout-card-layout-1')),
      findsOneWidget,
    );
    expect(find.text('客厅手柄'), findsOneWidget);
    final detail =
        '${layout.family.displayName} · ${layout.elements.length} 个控件';
    expect(find.text(detail), findsNothing);
    expect(
      find.descendant(
        of: surface('layout-1'),
        matching: find.byType(SvgPicture),
      ),
      findsNothing,
    );
    expect(tester.getSize(surface('layout-1')).height, 74);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('existing editor return keeps the list immersive landscape', (
    tester,
  ) async {
    final orientationCalls = <MethodCall>[];
    final uiModeCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientationCalls.add(call);
        } else if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          uiModeCalls.add(call);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[sampleLayout()],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await openActions(tester, 'layout-1');
    await tester.tap(action('edit', 'layout-1'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(CustomLayoutEditorScreen))).pop();
    await tester.pumpAndSettle();

    expect(orientationCalls.last.arguments, <String>[
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
    expect(uiModeCalls.last.arguments, 'SystemUiMode.immersiveSticky');
  });

  testWidgets('new layout save returns to an immersive landscape list', (
    tester,
  ) async {
    final orientationCalls = <MethodCall>[];
    final uiModeCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientationCalls.add(call);
        } else if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          uiModeCalls.add(call);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final service = await pumpList(tester, viewport: const Size(900, 450));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.tap(find.byKey(const Key('custom-layout-create')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('custom-layout-save-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新布局');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(find.text('新布局'), findsOneWidget);
    expect(orientationCalls.last.arguments, <String>[
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
    expect(uiModeCalls.last.arguments, 'SystemUiMode.immersiveSticky');
  });

  testWidgets('empty landscape list keeps its create action and empty state', (
    tester,
  ) async {
    final service = await pumpList(tester, viewport: const Size(900, 450));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(find.text('新建布局'), findsOneWidget);
    expect(find.text('还没有自定义布局'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow landscape list does not overflow', (tester) async {
    final service = await pumpList(
      tester,
      viewport: const Size(520, 300),
      layouts: <GamepadLayout>[sampleLayout()],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(find.byKey(const Key('custom-layout-list')), findsOneWidget);
    expect(find.text('客厅手柄'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('left swipe reveals three labeled SVG actions and can close', (
    tester,
  ) async {
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[sampleLayout()],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(surfaceOffset(tester, 'layout-1'), 0);
    expect(find.text('编辑').hitTestable(), findsNothing);
    expect(find.text('重命名').hitTestable(), findsNothing);
    expect(find.text('删除').hitTestable(), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsNothing);

    await openActions(tester, 'layout-1');

    expect(surfaceOffset(tester, 'layout-1'), lessThan(0));
    expect(find.text('编辑').hitTestable(), findsOneWidget);
    expect(find.text('重命名').hitTestable(), findsOneWidget);
    expect(find.text('删除').hitTestable(), findsOneWidget);
    for (final actionName in <String>['edit', 'rename', 'delete']) {
      expect(action(actionName, 'layout-1'), findsOneWidget);
      final iconFinder = find.descendant(
        of: action(actionName, 'layout-1'),
        matching: find.byType(SvgPicture),
      );
      expect(iconFinder, findsOneWidget);
      final icon = tester.widget<SvgPicture>(iconFinder);
      expect(icon.width, actionName == 'edit' ? 21 : 24);
      expect(icon.height, actionName == 'edit' ? 21 : 24);
      expect(tester.getSize(action(actionName, 'layout-1')).width, 88);
    }

    await tester.drag(surface('layout-1'), const Offset(320, 0));
    await tester.pumpAndSettle();
    expect(surfaceOffset(tester, 'layout-1'), 0);
    expect(find.text('编辑').hitTestable(), findsNothing);

    await openActions(tester, 'layout-1');
    await tester.tapAt(const Offset(450, 380));
    await tester.pumpAndSettle();
    expect(surfaceOffset(tester, 'layout-1'), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('opening another card closes the previous card', (tester) async {
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[sampleLayout(), secondLayout()],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(surfaceOffset(tester, 'layout-1'), 0);
    expect(surfaceOffset(tester, 'layout-2'), 0);
    await openActions(tester, 'layout-1');
    expect(surfaceOffset(tester, 'layout-1'), lessThan(0));

    await openActions(tester, 'layout-2');
    expect(surfaceOffset(tester, 'layout-1'), 0);
    expect(surfaceOffset(tester, 'layout-2'), lessThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('edit and rename actions use the existing flows', (tester) async {
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[sampleLayout()],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await openActions(tester, 'layout-1');
    await tester.tap(action('edit', 'layout-1'));
    await tester.pumpAndSettle();
    expect(find.text('客厅手柄'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    Navigator.of(tester.element(find.text('保存'))).pop();
    await tester.pumpAndSettle();

    await openActions(tester, 'layout-1');
    await tester.tap(action('rename', 'layout-1'));
    await tester.pumpAndSettle();
    expect(find.text('重命名布局'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '书房手柄');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(find.text('书房手柄'), findsOneWidget);
    expect((await LayoutStorage.loadAll()).single.name, '书房手柄');
  });

  testWidgets('delete requires explicit confirmation before persistence', (
    tester,
  ) async {
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[sampleLayout()],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> openDeleteDialog() async {
      await openActions(tester, 'layout-1');
      await tester.tap(action('delete', 'layout-1'));
      await tester.pumpAndSettle();
      expect(find.text('删除布局'), findsNWidgets(2));
    }

    await openDeleteDialog();
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(await LayoutStorage.loadAll(), hasLength(1));

    await openDeleteDialog();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await LayoutStorage.loadAll(), hasLength(1));

    await openDeleteDialog();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(await LayoutStorage.loadAll(), hasLength(1));

    await openDeleteDialog();
    await tester.tap(find.widgetWithText(TextButton, '删除布局'));
    await tester.pumpAndSettle();
    expect(await LayoutStorage.loadAll(), isEmpty);
    expect(find.text('客厅手柄'), findsNothing);
    expect(find.text('还没有自定义布局'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a closed card uses the selected custom layout', (
    tester,
  ) async {
    final layout = sampleLayout();
    final service = await pumpList(
      tester,
      viewport: const Size(900, 450),
      layouts: <GamepadLayout>[layout],
    );
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tapTarget = find.descendant(
      of: surface('layout-1'),
      matching: find.byType(GestureDetector),
    );
    tester.widget<GestureDetector>(tapTarget).onTap!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(GamepadScreen), findsOneWidget);
    final screen = tester.widget<GamepadScreen>(find.byType(GamepadScreen));
    expect(screen.mode, GamepadFamily.ds4.wireValue);
    expect(screen.customLayout?.id, layout.id);
    Navigator.of(tester.element(find.byType(GamepadScreen))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('connection loss returns the layout list to the first route', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 450);
    tester.view.devicePixelRatio = 1;
    final service = WsService();
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(home: _ListNavigationHarness(wsService: service)),
    );
    await tester.tap(find.byKey(const Key('open-custom-layout-list')));
    await tester.pumpAndSettle();
    expect(find.byType(CustomLayoutListScreen), findsOneWidget);

    service.disconnect();
    await tester.pumpAndSettle();
    expect(find.byType(CustomLayoutListScreen), findsNothing);
    expect(find.byKey(const Key('open-custom-layout-list')), findsOneWidget);
  });

  testWidgets('layout list leaves portrait restoration to its parent route', (
    tester,
  ) async {
    final orientationCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientationCalls.add(call);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final service = await pumpList(tester, viewport: const Size(900, 450));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(orientationCalls.last.arguments, <String>[
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(orientationCalls.last.arguments, <String>[
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
  });
}
