import 'package:flutter/widgets.dart';

class LanguageScope extends InheritedWidget {
  const LanguageScope({
    required this.locale,
    required this.setLanguage,
    required super.child,
    super.key,
  });

  final Locale locale;
  final Future<void> Function(String language) setLanguage;

  static LanguageScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<LanguageScope>();
    assert(scope != null, 'LanguageScope is missing above this context');
    return scope!;
  }

  @override
  bool updateShouldNotify(LanguageScope oldWidget) => locale != oldWidget.locale;
}
