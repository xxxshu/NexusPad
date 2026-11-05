import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/screens/custom_layout_list_screen.dart';
import 'package:nexuspad_app/screens/gamepad_screen.dart';
import 'package:nexuspad_app/screens/gamepad_select_screen.dart';
import 'package:nexuspad_app/services/ws_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<WsService> pumpSelectScreen(WidgetTester tester, Size viewport) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    final service = WsService();
    await tester.pumpWidget(
      MaterialApp(home: GamepadSelectScreen(wsService: service)),
    );
    await tester.pumpAndSettle();
    return service;
  }

  Finder cardTapTarget(String key) =>
      find.descendant(of: find.byKey(Key(key)), matching: find.byType(InkWell));

  Future<void> activateCard(WidgetTester tester, String key) async {
    tester.widget<InkWell>(cardTapTarget(key)).onTap!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('landscape selection page keeps three cards in one row', (
    tester,
  ) async {
    final service = await pumpSelectScreen(tester, const Size(900, 450));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(find.byKey(const Key('gamepad-select-back')), findsOneWidget);
    expect(find.text('选择手柄布局'), findsOneWidget);
    final safeArea = tester.widget<SafeArea>(
      find.descendant(
        of: find.byType(GamepadSelectScreen),
        matching: find.byType(SafeArea),
      ),
    );
    expect(safeArea.top, isFalse);
    expect(safeArea.left, isFalse);
    expect(safeArea.right, isFalse);
    expect(safeArea.bottom, isTrue);
    expect(safeArea.maintainBottomViewPadding, isTrue);

    final xbox = tester.getRect(find.byKey(const Key('gamepad-card-xbox')));
    final ds4 = tester.getRect(find.byKey(const Key('gamepad-card-ds4')));
    final custom = tester.getRect(find.byKey(const Key('gamepad-card-custom')));

    expect(xbox.center.dy, closeTo(ds4.center.dy, 0.001));
    expect(ds4.center.dy, closeTo(custom.center.dy, 0.001));
    expect(xbox.right, lessThan(ds4.left));
    expect(ds4.right, lessThan(custom.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('gamepad return keeps the selection route immersive landscape', (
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
    final service = await pumpSelectScreen(tester, const Size(900, 450));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await activateCard(tester, 'gamepad-card-xbox');
    Navigator.of(tester.element(find.byType(GamepadScreen))).pop();
    await tester.pumpAndSettle();

    expect(orientationCalls.last.arguments, <String>[
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
    expect(uiModeCalls.last.arguments, 'SystemUiMode.immersiveSticky');
  });

  testWidgets('all three selection cards preserve their navigation targets', (
    tester,
  ) async {
    final service = await pumpSelectScreen(tester, const Size(900, 450));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await activateCard(tester, 'gamepad-card-xbox');
    expect(find.byType(GamepadScreen), findsOneWidget);
    expect(
      tester.widget<GamepadScreen>(find.byType(GamepadScreen)).mode,
      'xbox',
    );
    Navigator.of(tester.element(find.byType(GamepadScreen))).pop();
    await tester.pumpAndSettle();

    await activateCard(tester, 'gamepad-card-ds4');
    expect(find.byType(GamepadScreen), findsOneWidget);
    expect(tester.widget<GamepadScreen>(find.byType(GamepadScreen)).mode, 'ps');
    Navigator.of(tester.element(find.byType(GamepadScreen))).pop();
    await tester.pumpAndSettle();

    await activateCard(tester, 'gamepad-card-custom');
    expect(find.byType(CustomLayoutListScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow landscape viewport scrolls without overflowing', (
    tester,
  ) async {
    final service = await pumpSelectScreen(tester, const Size(520, 300));
    addTearDown(service.dispose);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    expect(find.byKey(const Key('gamepad-select-card-row')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(GamepadSelectScreen),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('selection page restores portrait orientation when disposed', (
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
    final service = await pumpSelectScreen(tester, const Size(900, 450));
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
      'DeviceOrientation.portraitUp',
      'DeviceOrientation.portraitDown',
    ]);
  });
}
