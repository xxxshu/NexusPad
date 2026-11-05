import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/l10n/app_localizations.dart';
import 'package:nexuspad_app/screens/settings_screen.dart';
import 'package:nexuspad_app/services/language_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('touchpad sensitivity uses one percent steps and one value label', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'sensitivity': 1.0,
      'sensitivity_scale_version': 2,
    });

    await tester.pumpWidget(
      LanguageScope(
        locale: const Locale('zh'),
        setLanguage: (_) async {},
        child: const MaterialApp(
          locale: Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('触控板灵敏度'), findsOneWidget);
    expect(find.text('鼠标灵敏度'), findsNothing);
    expect(find.text('100%'), findsOneWidget);

    final slider = tester.widget<Slider>(find.byType(Slider).first);
    expect(slider.min, 0.0);
    expect(slider.max, 1.0);
    expect(slider.divisions, 100);

    final valueText = tester.widget<Text>(find.text('100%'));
    expect(valueText.maxLines, 1);
    expect(valueText.softWrap, isFalse);
  });
}
