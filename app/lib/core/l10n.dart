import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';

import '../l10n/l10n_catalog.g.dart';

/// Locales shipped with the Flutter client. Russian is the source language and the first
/// entry, so unknown system locales resolve to Russian.
const List<Locale> kSupportedLocales = <Locale>[Locale('ru'), Locale('en')];

/// Default locale used when neither the stored setting nor the system locale is supported.
const Locale kFallbackLocale = Locale('ru');

/// Loaded ARB message catalog for the active locale.
///
/// The source of truth is the pair of ARB files in `app/lib/l10n/`:
/// - `app_ru.arb` holds `{"<Russian source text>": "<Russian source text>"}`;
/// - `app_en.arb` holds `{"<Russian source text>": "<English translation>"}`.
///
/// Russian source text doubles as the message key, so widgets call `context.tr('Текст')`
/// and every untranslated string safely falls back to its Russian source instead of
/// throwing or showing an empty label (also keeps widget tests free of async asset loads).
class OmniLocalizations {
  const OmniLocalizations(this.locale, this.messages);

  final Locale locale;
  final Map<String, String> messages;

  static const LocalizationsDelegate<OmniLocalizations> delegate =
      _OmniLocalizationsDelegate();

  /// Catalogs are generated from the ARB files by `cargo xtask l10n`
  /// (`app/lib/l10n/l10n_catalog.g.dart`), so locale resolution is synchronous and assets
  /// never need to be loaded at startup or in widget tests.
  static const Map<String, String> russianMessages = <String, String>{};
  static Map<String, String> englishMessages() => kEnglishMessages;

  static OmniLocalizations? of(BuildContext context) =>
      Localizations.of<OmniLocalizations>(context, OmniLocalizations);

  /// Translates a Russian source string for this locale; returns the source when the key is
  /// missing from the catalog.
  String tr(String source) => messages[source] ?? source;

  /// Translates a template with `{0}`, `{1}`, ... placeholders and substitutes [args].
  String trArgs(String template, List<Object?> args) {
    var out = tr(template);
    for (var i = 0; i < args.length; i++) {
      out = out.replaceAll('{$i}', '${args[i]}');
    }
    return out;
  }
}

class _OmniLocalizationsDelegate
    extends LocalizationsDelegate<OmniLocalizations> {
  const _OmniLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'ru' || locale.languageCode == 'en';

  @override
  Future<OmniLocalizations> load(Locale locale) {
    final messages = locale.languageCode == 'en'
        ? kEnglishMessages
        : OmniLocalizations.russianMessages;
    return SynchronousFuture<OmniLocalizations>(
      OmniLocalizations(locale, messages),
    );
  }

  @override
  bool shouldReload(_OmniLocalizationsDelegate oldDelegate) => false;
}

/// Extracts message entries from a decoded ARB map, skipping `@@locale` and `@metadata`.
Map<String, String> decodeArbMessages(Map<String, dynamic> decoded) {
  final out = <String, String>{};
  decoded.forEach((key, value) {
    if (key.startsWith('@')) return;
    if (value is! String) return;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    out[key] = value;
  });
  return out;
}

/// Resolves the effective locale for the persisted [language] setting
/// (`system`, `ru`, `en`): returns `null` for `system` so Flutter resolves the device locale.
Locale? localeForSetting(String language) {
  switch (language.trim().toLowerCase()) {
    case 'ru':
      return const Locale('ru');
    case 'en':
      return const Locale('en');
    default:
      return null;
  }
}

/// Localization helper for widgets: `context.tr('Настройки')`.
extension L10nContext on BuildContext {
  String tr(String source) {
    final l10n = OmniLocalizations.of(this);
    if (l10n == null) return source;
    return l10n.tr(source);
  }

  /// Translates a `{0}`-style template and substitutes [args], e.g.
  /// `context.trArgs('Найдено {0} треков', [count])`.
  String trArgs(String template, List<Object?> args) {
    final l10n = OmniLocalizations.of(this);
    if (l10n == null) {
      var out = template;
      for (var i = 0; i < args.length; i++) {
        out = out.replaceAll('{$i}', '${args[i]}');
      }
      return out;
    }
    return l10n.trArgs(template, args);
  }

  /// Current effective language code (`ru` or `en`).
  String get l10nCode {
    final l10n = OmniLocalizations.of(this);
    if (l10n != null) return l10n.locale.languageCode;
    final locale = Localizations.maybeLocaleOf(this);
    return locale?.languageCode == 'en' ? 'en' : 'ru';
  }
}
