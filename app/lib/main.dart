import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'l10n/app_localizations.dart';
import 'screens/connection_screen.dart';
import 'screens/splash_screen.dart';
import 'services/connection_recovery.dart';
import 'services/display_refresh_service.dart';
import 'services/language_preferences.dart';
import 'services/language_scope.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  DisplayRefreshService.initialize();
  runApp(const NexusPadApp());
}

class NexusPadApp extends StatefulWidget {
  const NexusPadApp({super.key});

  @override
  State<NexusPadApp> createState() => _NexusPadAppState();
}

class _NexusPadAppState extends State<NexusPadApp> {
  late Locale _locale;

  @override
  void initState() {
    super.initState();
    _locale = Locale(
      LanguagePreferences.resolveDeviceLanguage(
        WidgetsBinding.instance.platformDispatcher.locales,
      ),
    );
    _restoreSavedLanguage();
  }

  Future<void> _restoreSavedLanguage() async {
    try {
      final saved = await LanguagePreferences.loadSavedLanguage();
      if (saved != null && mounted) setState(() => _locale = Locale(saved));
    } catch (_) {
      // The device language remains active when preference storage is unavailable.
    }
  }

  Future<void> _setLanguage(String language) async {
    final normalized = LanguagePreferences.supportedLanguage(language);
    if (normalized == null || normalized == _locale.languageCode) return;
    final previous = _locale;
    setState(() => _locale = Locale(normalized));
    try {
      await LanguagePreferences.saveLanguage(normalized);
    } catch (_) {
      if (mounted) setState(() => _locale = previous);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LanguageScope(
      locale: _locale,
      setLanguage: _setLanguage,
      child: MaterialApp(
        onGenerateTitle: (_) => 'NexusPad',
        debugShowCheckedModeBanner: false,
        locale: _locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        navigatorKey: ConnectionRecovery.navigatorKey,
        navigatorObservers: <NavigatorObserver>[
          DisplayRefreshService.navigatorObserver,
        ],
        theme: ThemeData(
          brightness: Brightness.light,
          colorSchemeSeed: const Color(0xFF2395f3),
          scaffoldBackgroundColor: const Color(0xFFeef4fd),
          useMaterial3: true,
        ),
        home: const NexusPadSplash(child: ConnectionScreen()),
      ),
    );
  }
}
