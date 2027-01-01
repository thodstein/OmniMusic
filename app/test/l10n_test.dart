import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:omnimusic/core/l10n.dart';
import 'package:omnimusic/l10n/l10n_catalog.g.dart';

Map<String, String> _loadArb(String path) {
  final raw = decodeArbMessages(
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>,
  );
  return raw;
}

void main() {
  test('ARB catalogs exist, are valid JSON and carry @@locale', () {
    for (final entry in {
      'lib/l10n/app_ru.arb': 'ru',
      'lib/l10n/app_en.arb': 'en',
    }.entries) {
      final file = File(entry.key);
      expect(file.existsSync(), isTrue, reason: '${entry.key} must exist');
      final decoded =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(decoded['@@locale'], entry.value);
      final messages = decodeArbMessages(decoded);
      expect(messages, isNotEmpty);
      for (final message in messages.entries) {
        expect(
          message.value.trim(),
          isNotEmpty,
          reason: '${entry.key}: "${message.key}" has an empty translation',
        );
      }
    }
  });

  test('no catalog entry uses an @-prefixed message key', () {
    for (final path in const ['lib/l10n/app_ru.arb', 'lib/l10n/app_en.arb']) {
      final decoded =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      // `@`-prefixed keys are ARB metadata and are dropped from the message catalog,
      // so a source string starting with `@` would silently stay untranslated.
      final metadataKeys = decoded.keys
          .where((key) => key.startsWith('@') && key != '@@locale')
          .toList();
      expect(metadataKeys, isEmpty, reason: '$path has @-keys: $metadataKeys');
    }
  });

  test('Russian and English catalogs have identical key sets', () {
    final ru = _loadArb('lib/l10n/app_ru.arb');
    final en = _loadArb('lib/l10n/app_en.arb');
    final missingInEn = ru.keys.where((k) => !en.containsKey(k)).toList();
    final missingInRu = en.keys.where((k) => !ru.containsKey(k)).toList();
    expect(missingInEn, isEmpty, reason: 'missing in app_en.arb');
    expect(missingInRu, isEmpty, reason: 'missing in app_ru.arb');
    // The Russian catalog maps source text to itself (it is the key language).
    for (final key in ru.keys) {
      expect(ru[key], key, reason: 'app_ru.arb must map "$key" to itself');
    }
  });

  test('English catalog actually translates non-latin source strings', () {
    final ru = _loadArb('lib/l10n/app_ru.arb');
    final en = _loadArb('lib/l10n/app_en.arb');
    final cyrillic = RegExp(r'[А-Яа-яЁё]');
    final untranslated = <String>[];
    for (final key in ru.keys) {
      if (!cyrillic.hasMatch(key)) continue;
      final value = en[key]!;
      // Brand names / autonyms may intentionally stay identical.
      if (value == key) {
        if (const {'Русский', 'OmniMusic'}.contains(key)) continue;
        untranslated.add(key);
      }
      expect(
        cyrillic.hasMatch(value),
        isFalse,
        reason:
            'English translation for "$key" still contains Cyrillic: "$value"',
      );
    }
    expect(untranslated, isEmpty);
  });

  test('embedded English catalog matches app_en.arb exactly', () {
    final en = _loadArb('lib/l10n/app_en.arb');
    expect(kEnglishMessages, en);
    expect(OmniLocalizations.englishMessages(), en);
    expect(OmniLocalizations.russianMessages, isEmpty);
  });

  test('decodeArbMessages skips metadata keys and non-string values', () {
    final messages = decodeArbMessages({
      '@@locale': 'en',
      '@key': {'description': 'meta'},
      'key': 'value',
      'empty': '  ',
      'number': 42,
    });
    expect(messages, {'key': 'value'});
  });

  test('OmniLocalizations.translates for locale and falls back to source', () {
    final en = OmniLocalizations(const Locale('en'), {'Настройки': 'Settings'});
    expect(en.tr('Настройки'), 'Settings');
    expect(en.tr('Неизвестная строка'), 'Неизвестная строка');
    final ru = const OmniLocalizations(Locale('ru'), {});
    expect(ru.tr('Настройки'), 'Настройки');
  });

  test('trArgs substitutes {n} placeholders in both locales', () {
    final en = OmniLocalizations(const Locale('en'), {
      'Найдено {0} треков': 'Found {0} tracks',
    });
    expect(en.trArgs('Найдено {0} треков', [7]), 'Found 7 tracks');
    expect(en.trArgs('Найдено {0} {1}', ['a', 'b']), 'Найдено a b');
    final ru = const OmniLocalizations(Locale('ru'), {});
    expect(ru.trArgs('Найдено {0} треков', [7]), 'Найдено 7 треков');
  });

  test('every placeholder template in app_en.arb keeps its placeholders', () {
    final placeholders = RegExp(r'\{\d+\}');
    final en = _loadArb('lib/l10n/app_en.arb');
    for (final entry in en.entries) {
      final src = placeholders.allMatches(entry.key).map((m) => m[0]!).toList()
        ..sort();
      final dst =
          placeholders.allMatches(entry.value).map((m) => m[0]!).toList()
            ..sort();
      expect(
        dst,
        src,
        reason: 'placeholder mismatch for "${entry.key}" -> "${entry.value}"',
      );
    }
  });

  test('localeForSetting maps the persisted language setting', () {
    expect(localeForSetting('system'), isNull);
    expect(localeForSetting('ru'), const Locale('ru'));
    expect(localeForSetting('en'), const Locale('en'));
    expect(localeForSetting('EN'), const Locale('en'));
    expect(localeForSetting('unknown'), isNull);
  });

  test('supported locales are ru and en with Russian as default', () {
    expect(kSupportedLocales, const [Locale('ru'), Locale('en')]);
    expect(kFallbackLocale, const Locale('ru'));
  });
}
