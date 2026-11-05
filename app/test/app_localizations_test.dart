import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexuspad_app/l10n/app_localizations.dart';

void main() {
  test('all supported locales expose connection and gesture strings', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final strings = AppLocalizations(locale);
      expect(strings.startupFailed, isNotEmpty);
      expect(strings.rightClick, isNotEmpty);
      expect(strings.otherConnectionActive, contains('{mode}'));
      expect(strings.errorText('配对码错误，请重试'), isNotEmpty);
      expect(strings.layoutControllerType, isNotEmpty);
      expect(strings.layoutControlPanel, isNotEmpty);
      expect(strings.layoutHidePanel, isNotEmpty);
      expect(strings.layoutShowPanel, isNotEmpty);
      expect(strings.layoutAddOrSelectControl, isNotEmpty);
      expect(strings.layoutAddOrSelectControlLabel('A'), contains('A'));
      expect(strings.layoutChooseControl, isNotEmpty);
      expect(strings.layoutSelectedControl('A'), contains('A'));
      expect(strings.layoutControlSize(50), contains('50'));
      expect(strings.layoutRemoveControl, isNotEmpty);
      expect(strings.layoutSwitchControllerType, isNotEmpty);
      expect(strings.layoutSwitchControllerTypeWarning, isNotEmpty);
      expect(strings.layoutLeftStick, isNotEmpty);
      expect(strings.layoutRightStick, isNotEmpty);
    }
  });

  test(
    'unknown runtime errors remain visible while known errors translate',
    () {
      final strings = AppLocalizations(const Locale('en'));
      expect(
        strings.errorText('配对码错误，请重试'),
        'Incorrect pairing code. Try again.',
      );
      expect(
        strings.errorText('unexpected transport failure'),
        'unexpected transport failure',
      );
    },
  );
}
