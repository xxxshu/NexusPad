import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/services/language_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('LanguagePreferences', () {
    test('normalizes supported language and region variants', () {
      expect(LanguagePreferences.supportedLanguage('zh-CN'), 'zh');
      expect(LanguagePreferences.supportedLanguage('EN_us'), 'en');
      expect(LanguagePreferences.supportedLanguage('ja-JP'), 'ja');
    });

    test('rejects unsupported and empty saved values', () {
      expect(LanguagePreferences.supportedLanguage('fr-FR'), isNull);
      expect(LanguagePreferences.supportedLanguage(''), isNull);
      expect(LanguagePreferences.supportedLanguage(null), isNull);
    });

    test('uses the first device locale and falls back to English', () {
      expect(
        LanguagePreferences.resolveDeviceLanguage(const [Locale('zh', 'TW')]),
        'zh',
      );
      expect(
        LanguagePreferences.resolveDeviceLanguage(const [
          Locale('fr', 'FR'),
          Locale('ja', 'JP'),
        ]),
        'en',
      );
      expect(LanguagePreferences.resolveDeviceLanguage(const []), 'en');
    });

    test('persists a supported user selection', () async {
      SharedPreferences.setMockInitialValues({});
      await LanguagePreferences.saveLanguage('ja-JP');
      expect(await LanguagePreferences.loadSavedLanguage(), 'ja');
    });

    test('ignores an invalid persisted value', () async {
      SharedPreferences.setMockInitialValues({
        LanguagePreferences.preferenceKey: 'de-DE',
      });
      expect(await LanguagePreferences.loadSavedLanguage(), isNull);
    });
  });
}
