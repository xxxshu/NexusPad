import 'dart:ui';

import 'package:shared_preferences/shared_preferences.dart';

class LanguagePreferences {
  static const preferenceKey = 'ui_language';
  static const fallbackLanguage = 'en';
  static const supportedLanguages = {'zh', 'en', 'ja'};

  static String? supportedLanguage(String? raw) {
    if (raw == null) return null;
    final normalized = raw.trim().toLowerCase().replaceAll('_', '-');
    final language = normalized.split('-').first;
    return supportedLanguages.contains(language) ? language : null;
  }

  static String resolveDeviceLanguage(Iterable<Locale> locales) {
    if (locales.isEmpty) return fallbackLanguage;
    return supportedLanguage(locales.first.toLanguageTag()) ?? fallbackLanguage;
  }

  static Future<String?> loadSavedLanguage() async {
    final preferences = await SharedPreferences.getInstance();
    return supportedLanguage(preferences.getString(preferenceKey));
  }

  static Future<void> saveLanguage(String language) async {
    final normalized = supportedLanguage(language);
    if (normalized == null) {
      throw ArgumentError.value(language, 'language', 'Unsupported language');
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(preferenceKey, normalized);
  }
}
