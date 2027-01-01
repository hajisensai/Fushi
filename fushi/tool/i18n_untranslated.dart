#!/usr/bin/env dart

// tests-for-changes: fushi/i18n_src/**

/// Which UI strings are still the English text in the other languages, and the
/// round trip that translates them in bulk before a release.
///
/// `i18n_sync.dart --add` gives every language but Chinese the English text, so
/// a new key ships in English until somebody translates it. Nothing blocks a
/// merge on that; this is the count to look at before a release, and the way to
/// bring it down (docs/agent/release.md).
///
///   dart fushi/tool/i18n_untranslated.dart                  # table per language
///   dart fushi/tool/i18n_untranslated.dart --markdown       # the same for a CI summary
///   dart fushi/tool/i18n_untranslated.dart --export <dir>   # <dir>/<locale>.json: {key: English}
///   dart fushi/tool/i18n_untranslated.dart --import <dir>   # take the translated files back
///
/// Translate the values of the exported files in place and import the
/// directory. A value left as the English text means "this is how the language
/// writes it" (a product name, a loan word): it is remembered in
/// [kSameAsEnglishFile] together with the English text, and not counted again
/// until that text changes. Delete an entry to leave it untranslated for now.
library;

import 'dart:convert';
import 'dart:io';

import 'i18n_source.dart';

/// Reviewed "same as English" entries, relative to fushi/.
const String kSameAsEnglishFile = 'tool/i18n_same_as_english.json';

/// key -> the English text it was reviewed against, and the languages.
typedef SameAsEnglish = Map<String, ({String english, Set<String> locales})>;

final RegExp _placeholder = RegExp(r'\$\{[^}]*\}|\$\w+|https?://\S+');
final RegExp _word = RegExp(r'[A-Za-z]{2,}');

/// Whether [english] has anything to translate once placeholders and links are
/// gone ("${n}%", "$name · $size" have not).
bool hasTranslatableText(String english) =>
    _word.hasMatch(english.replaceAll(_placeholder, ' '));

/// The placeholders of [text], sorted: a translation must keep them all.
List<String> i18nPlaceholders(String text) => <String>[
  for (final RegExpMatch m in RegExp(r'\$\{[^}]*\}|\$\w+').allMatches(text))
    m[0]!.replaceAll(RegExp(r'[${}]'), ''),
]..sort();

/// locale -> {key: English text} of what is still English there.
Map<String, Map<String, String>> untranslatedStrings(
  Map<String, Map<String, String>> tables,
  SameAsEnglish reviewed,
) {
  final Map<String, String> english = tables[kI18nBaseLocale]!;
  return <String, Map<String, String>>{
    for (final String locale in tables.keys.toList()..sort())
      if (locale != kI18nBaseLocale)
        locale: <String, String>{
          for (final MapEntry<String, String> e in english.entries)
            if (tables[locale]![e.key] == e.value &&
                hasTranslatableText(e.value) &&
                !(reviewed[e.key]?.english == e.value &&
                    reviewed[e.key]!.locales.contains(locale)))
              e.key: e.value,
        },
  };
}

/// Applies one translated file to [table] (changed in place) and [reviewed].
/// Throws [I18nSourceError] before changing anything when an entry is unusable.
({int translated, int same}) importTranslations({
  required String locale,
  required Map<String, Object?> translated,
  required Map<String, String> english,
  required Map<String, String> table,
  required SameAsEnglish reviewed,
}) {
  final List<String> problems = <String>[];
  for (final MapEntry<String, Object?> e in translated.entries) {
    final String? source = english[e.key];
    final Object? value = e.value;
    if (source == null) {
      problems.add('${e.key}: no such key');
    } else if (value is! String || value.trim().isEmpty) {
      problems.add('${e.key}: the translation is empty');
    } else if (i18nPlaceholders(value).join(' ') !=
        i18nPlaceholders(source).join(' ')) {
      problems.add('${e.key}: placeholders differ from "$source"');
    }
  }
  if (problems.isNotEmpty) {
    throw I18nSourceError('$locale.json:\n  ${problems.join('\n  ')}');
  }
  int done = 0;
  int same = 0;
  for (final MapEntry<String, Object?> e in translated.entries) {
    final String source = english[e.key]!;
    final String value = e.value! as String;
    if (value != source) {
      table[e.key] = value;
      done++;
      continue;
    }
    final bool current = reviewed[e.key]?.english == source;
    reviewed[e.key] = (
      english: source,
      locales: <String>{if (current) ...reviewed[e.key]!.locales, locale},
    );
    same++;
  }
  return (translated: done, same: same);
}

SameAsEnglish readSameAsEnglish(String appDir) {
  final File file = File('$appDir/$kSameAsEnglishFile');
  if (!file.existsSync()) {
    return <String, ({String english, Set<String> locales})>{};
  }
  final Map<String, dynamic> json =
      jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  return <String, ({String english, Set<String> locales})>{
    for (final MapEntry<String, dynamic> e in json.entries)
      e.key: (
        english: (e.value as Map<String, dynamic>)['en'] as String,
        locales: <String>{
          ...((e.value as Map<String, dynamic>)['locales'] as List<dynamic>)
              .cast<String>(),
        },
      ),
  };
}

/// Writes [reviewed] back, without the entries whose English text has changed
/// or whose key is gone.
void writeSameAsEnglish(
  String appDir,
  SameAsEnglish reviewed,
  Map<String, String> english,
) {
  final Map<String, dynamic> json = <String, dynamic>{
    for (final String key in reviewed.keys.toList()..sort())
      if (english[key] == reviewed[key]!.english)
        key: <String, Object>{
          'en': reviewed[key]!.english,
          'locales': reviewed[key]!.locales.toList()..sort(),
        },
  };
  File('$appDir/$kSameAsEnglishFile').writeAsStringSync(encodeI18nJson(json));
}

String report(
  Map<String, Map<String, String>> pending,
  int total, {
  required bool markdown,
}) {
  final StringBuffer out = StringBuffer();
  if (markdown) {
    out
      ..writeln('### UI strings still in English ($total keys)')
      ..writeln()
      ..writeln('| Language | Untranslated |')
      ..writeln('|---|---|');
  }
  for (final MapEntry<String, Map<String, String>> e in pending.entries) {
    out.writeln(
      markdown
          ? '| ${e.key} | ${e.value.length} |'
          : '${e.key.padRight(6)} ${'${e.value.length}'.padLeft(6)} / $total',
    );
  }
  return out.toString();
}

const String _usage =
    'usage: dart fushi/tool/i18n_untranslated.dart '
    '[--markdown | --export <dir> | --import <dir>]';

void main(List<String> args) {
  final I18nSource source = I18nSource.ofToolScript();
  final Map<String, Map<String, String>> tables = source.readAll();
  final Map<String, String> english = tables[kI18nBaseLocale]!;
  final SameAsEnglish reviewed = readSameAsEnglish(source.appDir);
  Map<String, Map<String, String>> pending() =>
      untranslatedStrings(tables, reviewed);

  switch (args) {
    case <String>[] || <String>['--markdown']:
      stdout.write(
        report(pending(), english.length, markdown: args.isNotEmpty),
      );
    case <String>['--export', final String dir]:
      Directory(dir).createSync(recursive: true);
      for (final MapEntry<String, Map<String, String>> e in pending().entries) {
        if (e.value.isEmpty) continue;
        File('$dir/${e.key}.json').writeAsStringSync(encodeI18nJson(e.value));
        stdout.writeln('$dir/${e.key}.json: ${e.value.length}');
      }
    case <String>['--import', final String dir]:
      try {
        final Map<String, Map<String, dynamic>> changed =
            <String, Map<String, dynamic>>{};
        for (final String locale in tables.keys) {
          final File file = File('$dir/$locale.json');
          if (locale == kI18nBaseLocale || !file.existsSync()) continue;
          final Object? json = jsonDecode(file.readAsStringSync());
          if (json is! Map<String, dynamic>) {
            throw I18nSourceError('$locale.json must be a JSON object');
          }
          final ({int translated, int same}) n = importTranslations(
            locale: locale,
            translated: json,
            english: english,
            table: tables[locale]!,
            reviewed: reviewed,
          );
          changed[locale] = tables[locale]!;
          stdout.writeln(
            '$locale: ${n.translated} translated, ${n.same} stay as in English',
          );
        }
        if (changed.isEmpty) {
          throw I18nSourceError('no <locale>.json in $dir');
        }
        source.writeAll(changed);
        writeSameAsEnglish(source.appDir, reviewed, english);
      } on Exception catch (e) {
        stderr.writeln('$e\nNothing was written.');
        exitCode = 1;
      }
    default:
      stderr.writeln(_usage);
      exitCode = 64;
  }
}
