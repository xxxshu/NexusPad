import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/screens/splash_screen.dart';

void main() {
  testWidgets('splash animation reveals the app after one playthrough', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: NexusPadSplash(
          child: ColoredBox(
            key: ValueKey<String>('app-content'),
            color: Colors.white,
          ),
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey<String>('nexuspad-splash')),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 2000));

    expect(find.byKey(const ValueKey<String>('nexuspad-splash')), findsNothing);
    expect(find.byKey(const ValueKey<String>('app-content')), findsOneWidget);
  });
}
