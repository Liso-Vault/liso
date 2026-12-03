// SPDX-License-Identifier: AGPL-3.0-only
// The only file that imports easy_localization (PLAN §9.1: wrap it so it can be swapped).
// Every user-facing string goes through [t] / [tp] with a key from assets/translations/en.json.
import 'package:cupertino_ui/cupertino_ui.dart'
    as cu
    show GlobalCupertinoLocalizations;
import 'package:easy_localization/easy_localization.dart' as el;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart'
    as mui
    show GlobalMaterialLocalizations;

import '../ui/humane_time.dart' show formatCount;

const String translationsPath = 'assets/translations';
const Locale fallbackLocale = Locale('en');

/// Locales with a translation file in assets/translations (en.json is the source).
const List<Locale> supportedLocales = [
  Locale('ar'),
  Locale('ca'),
  Locale('cs'),
  Locale('da'),
  Locale('de'),
  Locale('el'),
  Locale('en'),
  Locale('es', 'MX'),
  Locale('es'),
  Locale('fi'),
  Locale('fr'),
  Locale('he'),
  Locale('hr'),
  Locale('hu'),
  Locale('id'),
  Locale('it'),
  Locale('ja'),
  Locale('ko'),
  Locale('ms'),
  Locale('nl'),
  Locale('no'),
  Locale('pl'),
  Locale('pt', 'BR'),
  Locale('pt', 'PT'),
  Locale('ro'),
  Locale('ru'),
  Locale('sk'),
  Locale('sv'),
  Locale('th'),
  Locale('tr'),
  Locale('uk'),
  Locale('vi'),
  Locale('zh', 'CN'),
  Locale('zh', 'TW'),
];

/// Translated string for [key]; `{name}` placeholders come from [args].
String t(String key, {Map<String, String>? args}) =>
    el.tr(key, namedArgs: args);

/// Plural form of [key] for [count] (`zero`/`one`/`other` in the JSON); `{count}` is filled in
/// with the app language's digit grouping ([formatCount]).
String tp(String key, num count, {Map<String, String>? args}) =>
    el.plural(key, count, namedArgs: {'count': formatCount(count), ...?args});

Future<void> initLocalization({bool quiet = false}) async {
  if (quiet) el.EasyLocalization.logger.enableBuildModes = [];
  await el.EasyLocalization.ensureInitialized();
}

/// Wraps the app with the localization delegate.
class LisoLocalization extends StatelessWidget {
  const LisoLocalization({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => el.EasyLocalization(
    supportedLocales: supportedLocales,
    fallbackLocale: fallbackLocale,
    path: translationsPath,
    useOnlyLangCode: false,
    child: child,
  );
}

extension LisoLocaleContext on BuildContext {
  /// easy_localization's delegates plus material_ui / cupertino_ui's own localizations
  /// (date pickers, text selection menus, tooltips); the flutter_localizations ones that
  /// easy_localization adds only cover package:flutter/material.dart widgets.
  List<LocalizationsDelegate<Object?>> get l10nDelegates => [
    ...el.EasyLocalization.of(this)!.delegates,
    mui.GlobalMaterialLocalizations.delegate,
    cu.GlobalCupertinoLocalizations.delegate,
  ];
  Locale get l10nLocale => el.EasyLocalization.of(this)!.locale;
}
