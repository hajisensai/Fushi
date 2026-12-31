// tests-for-changes: fushi/i18n_src/**

// The one reader / writer of the app's UI strings source: fushi/i18n_src/.
//
// Layout (tracked):
//
//   fushi/i18n_src/<domain>/<locale>.json     e.g. i18n_src/video/zh-CN.json
//
// Each file is a flat {key: string} table, keys sorted, written by
// [encodeI18nJson]. A key lives in the domain whose directory name is the
// LONGEST prefix it starts with (`<domain>_...`, or the key equals the name);
// a key no domain claims lives in [kI18nMiscDomain]. The directory names are
// the whole routing table -- there is no list to keep in sync: adding a domain
// is `dart fushi/tool/i18n_sync.dart --add-domain <prefix>`, which creates the
// directory and moves the matching keys into it.
//
// The monolithic per-locale tables slang compiles (`strings[_<locale>].i18n.json`)
// are NOT tracked: fushi/tool/gen_i18n.dart assembles them from this tree into
// [kI18nAssembledDir] and runs slang on them, exactly like it already did for
// the untracked strings.g.dart. Why (decision board design-arch-i18n-split,
// 2026-11-28): 17 tracked files of ~16k keys each were the hottest merge
// conflict in the repository, held together by a local key-level merge driver
// that GitHub never runs. Split by domain, two branches touching different
// domains never meet, and the merge driver is gone.
//
// Tests and tools read the strings ONLY through this file ([appI18nTable],
// [appI18nText], [appI18nLocales]); guard:
// test/i18n/i18n_source_layout_guard_test.dart.
//
// Pure dart:io (no package imports): used by tool scripts run with a bare
// `dart`, and by tests (relative import).
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

/// Source tree, relative to the app package (fushi/).
const String kI18nSourceDir = 'i18n_src';

/// Domain of every key no other domain claims. Starts with `_`, which no key
/// does, so it never wins the prefix match.
const String kI18nMiscDomain = '_misc';

/// The base locale (slang `base_locale`): its keys are the key set every other
/// locale must match.
const String kI18nBaseLocale = 'en';

/// The locale whose text Chinese locales borrow for a missing key.
const String kI18nZhCnLocale = 'zh-CN';

/// Where gen_i18n.dart writes the assembled monolithic tables slang reads
/// (relative to fushi/; slang.yaml `input_directory`). Untracked.
const String kI18nAssembledDir = '.dart_tool/fushi_i18n';

/// What gen_i18n.dart's output is made from besides the source tree, relative to
/// fushi/. Its stamp hashes these, and the per-suite result cache
/// (test_flow/suite_inputs.dart) asks for them.
const List<String> kI18nGeneratorInputs = <String>[
  'slang.yaml',
  '../pubspec.lock',
  'tool/gen_i18n.dart',
  'tool/i18n_source.dart',
];

/// Encode [json] exactly as every i18n file is stored on disk: two-space
/// indent, trailing newline. Keys are written in the map's order; the writers
/// here always pass a key-sorted map.
String encodeI18nJson(Map<String, dynamic> json) {
  const JsonEncoder encoder = JsonEncoder.withIndent('  ');
  return '${encoder.convert(json)}\n';
}

/// File name slang expects for [locale]'s assembled table: the base locale is
/// `strings.i18n.json`, every other `strings_<locale>.i18n.json`.
String i18nAssembledFileName(String locale) => locale == kI18nBaseLocale
    ? 'strings.i18n.json'
    : 'strings_$locale.i18n.json';

/// Domain [key] belongs to among [domains]: the longest domain name `d` with
/// `key == d` or `key` starting with `d_`; [kI18nMiscDomain] when none does.
String i18nDomainOfKey(String key, Iterable<String> domains) {
  String? best;
  for (final String d in domains) {
    if (d == kI18nMiscDomain) continue;
    if (key != d && !key.startsWith('${d}_')) continue;
    if (best == null || d.length > best.length) best = d;
  }
  return best ?? kI18nMiscDomain;
}

/// A [Map] with [table]'s entries in key order.
Map<String, T> sortedI18nTable<T>(Map<String, T> table) {
  final List<String> keys = table.keys.toList()..sort();
  return LinkedHashMap<String, T>.fromIterables(
    keys,
    keys.map((String k) => table[k] as T),
  );
}

/// A problem with the source tree itself (bad JSON, a non-string value, a key
/// in two domains). Thrown before anything is written.
final class I18nSourceError implements Exception {
  const I18nSourceError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What [I18nSource.writeAll] did (or, dry, would do), as repository paths
/// relative to the app package.
final class I18nWriteResult {
  const I18nWriteResult({required this.written, required this.deleted});

  final List<String> written;
  final List<String> deleted;

  bool get changed => written.isNotEmpty || deleted.isNotEmpty;
}

/// The source tree under `<appDir>/i18n_src`.
final class I18nSource {
  I18nSource(String appDir)
    : appDir = appDir.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '');

  /// fushi/ for a script under fushi/tool/ (gen_i18n.dart, i18n_sync.dart):
  /// the source is found from the script, whatever the working directory.
  factory I18nSource.ofToolScript() =>
      I18nSource(File.fromUri(Platform.script).parent.parent.absolute.path);

  /// The app package directory (fushi/).
  final String appDir;

  String get rootPath => '$appDir/$kI18nSourceDir';

  /// Domain directory names, sorted.
  List<String> domains() {
    final Directory root = Directory(rootPath);
    if (!root.existsSync()) {
      throw I18nSourceError('i18n source tree $rootPath does not exist');
    }
    return root
        .listSync()
        .whereType<Directory>()
        .map((Directory d) => _baseName(d.path))
        .toList()
      ..sort();
  }

  /// Every locale any domain has a file for, sorted.
  List<String> locales() {
    final Set<String> out = <String>{};
    for (final String domain in domains()) {
      out.addAll(localesOfDomain(domain));
    }
    return out.toList()..sort();
  }

  /// Locales [domain] has a file for, sorted.
  List<String> localesOfDomain(String domain) {
    final Directory dir = Directory('$rootPath/$domain');
    if (!dir.existsSync()) return const <String>[];
    return dir
        .listSync()
        .whereType<File>()
        .map((File f) => _baseName(f.path))
        .where((String n) => n.endsWith('.json'))
        .map((String n) => n.substring(0, n.length - '.json'.length))
        .toList()
      ..sort();
  }

  /// Path of [domain]'s file for [locale], relative to the app package.
  String domainFilePath(String domain, String locale) =>
      '$kI18nSourceDir/$domain/$locale.json';

  /// [domain]'s own table for [locale] (empty when it has no file), in file
  /// order.
  Map<String, String> readDomain(String domain, String locale) {
    final File f = File('$appDir/${domainFilePath(domain, locale)}');
    if (!f.existsSync()) return <String, String>{};
    final String label = domainFilePath(domain, locale);
    final Object? decoded;
    try {
      decoded = jsonDecode(f.readAsStringSync());
    } on FormatException catch (e) {
      throw I18nSourceError('$label is not valid JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw I18nSourceError('$label must be a JSON object');
    }
    final Map<String, String> out = <String, String>{};
    for (final MapEntry<String, dynamic> e in decoded.entries) {
      final Object? v = e.value;
      if (v is! String) {
        throw I18nSourceError('$label: value of "${e.key}" is not a string');
      }
      out[e.key] = v;
    }
    return out;
  }

  /// [locale]'s whole table: every domain's file merged, key-sorted. A key
  /// present in two domains is an error (it would make the table ambiguous).
  Map<String, String> readLocale(String locale) {
    final Map<String, String> merged = <String, String>{};
    final Map<String, String> domainOf = <String, String>{};
    for (final String domain in domains()) {
      for (final MapEntry<String, String> e in readDomain(
        domain,
        locale,
      ).entries) {
        final String? other = domainOf[e.key];
        if (other != null) {
          throw I18nSourceError(
            'key "${e.key}" is in both $other/$locale.json and '
            '$domain/$locale.json',
          );
        }
        domainOf[e.key] = domain;
        merged[e.key] = e.value;
      }
    }
    return sortedI18nTable(merged);
  }

  /// Every locale's whole table.
  Map<String, Map<String, String>> readAll() => <String, Map<String, String>>{
    for (final String locale in locales()) locale: readLocale(locale),
  };

  /// Write [tables] (locale -> whole table) back: each key goes to the domain
  /// [i18nDomainOfKey] picks among the current directories, each file is
  /// written key-sorted, only files whose bytes change are written, a domain
  /// file left without keys is deleted (and its directory once empty). Locales
  /// not in [tables] are untouched. [dryRun] computes the same result without
  /// touching the disk.
  I18nWriteResult writeAll(
    Map<String, Map<String, dynamic>> tables, {
    bool dryRun = false,
    Iterable<String> extraDomains = const <String>[],
  }) {
    final List<String> domainList = <String>{
      ...domains(),
      ...extraDomains,
    }.toList()..sort();
    final List<String> written = <String>[];
    final List<String> deleted = <String>[];
    for (final MapEntry<String, Map<String, dynamic>> lt in tables.entries) {
      final String locale = lt.key;
      final Map<String, Map<String, dynamic>> byDomain =
          <String, Map<String, dynamic>>{};
      for (final MapEntry<String, dynamic> e in lt.value.entries) {
        if (e.value is! String) {
          throw I18nSourceError('$locale: value of "${e.key}" is not a string');
        }
        final String domain = i18nDomainOfKey(e.key, domainList);
        (byDomain[domain] ??= <String, dynamic>{})[e.key] = e.value;
      }
      final Set<String> touched = <String>{...domainList, ...byDomain.keys};
      for (final String domain in touched.toList()..sort()) {
        final String rel = domainFilePath(domain, locale);
        final File f = File('$appDir/$rel');
        final Map<String, dynamic>? part = byDomain[domain];
        if (part == null || part.isEmpty) {
          if (f.existsSync()) {
            deleted.add(rel);
            if (!dryRun) f.deleteSync();
          }
          continue;
        }
        final String text = encodeI18nJson(sortedI18nTable(part));
        if (f.existsSync() &&
            f.readAsStringSync().replaceAll('\r\n', '\n') == text) {
          continue;
        }
        written.add(rel);
        if (!dryRun) {
          f.parent.createSync(recursive: true);
          f.writeAsStringSync(text);
        }
      }
    }
    if (!dryRun) {
      for (final String domain in domains()) {
        final Directory d = Directory('$rootPath/$domain');
        if (d.listSync().isEmpty) d.deleteSync();
      }
    }
    return I18nWriteResult(written: written, deleted: deleted);
  }

  /// Write the assembled monolithic table of every locale into
  /// `<appDir>/<kI18nAssembledDir>` (what slang reads), replacing whatever was
  /// there. Returns the files written, relative to the app package. [keep]
  /// (default: every key) limits the tables to those keys.
  List<String> assemble({Set<String>? keep}) {
    final Directory out = Directory('$appDir/$kI18nAssembledDir');
    if (out.existsSync()) out.deleteSync(recursive: true);
    out.createSync(recursive: true);
    final List<String> files = <String>[];
    for (final String locale in locales()) {
      final String name = i18nAssembledFileName(locale);
      final Map<String, String> table = readLocale(locale);
      if (keep != null) {
        table.removeWhere((String key, String _) => !keep.contains(key));
      }
      File('${out.path}/$name').writeAsStringSync(encodeI18nJson(table));
      files.add('$kI18nAssembledDir/$name');
    }
    return files;
  }

  /// Every tracked source file, relative to the app package, sorted (the
  /// inputs gen_i18n.dart stamps).
  List<String> sourceFiles() => <String>[
    for (final String domain in domains())
      for (final String locale in localesOfDomain(domain))
        domainFilePath(domain, locale),
  ];

  /// Whatever under the source tree is not `<domain>/<locale>.json` with a
  /// domain named like a key prefix (or [kI18nMiscDomain]): files at the top,
  /// subdirectories or non-JSON files inside a domain, badly named domains.
  /// Such entries are invisible to the routing and the readers, so the layout
  /// guard requires none.
  List<String> strayPaths() {
    final RegExp domainName = RegExp(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$');
    final List<String> out = <String>[];
    for (final FileSystemEntity e in Directory(rootPath).listSync()) {
      final String name = _baseName(e.path);
      if (e is! Directory) {
        out.add('$kI18nSourceDir/$name');
        continue;
      }
      if (name != kI18nMiscDomain && !domainName.hasMatch(name)) {
        out.add('$kI18nSourceDir/$name/');
      }
      for (final FileSystemEntity f in e.listSync()) {
        if (f is! File || !f.path.endsWith('.json')) {
          out.add('$kI18nSourceDir/$name/${_baseName(f.path)}');
        }
      }
    }
    return out..sort();
  }
}

String _baseName(String path) => path.replaceAll('\\', '/').split('/').last;

final Map<String, Map<String, String>> _tableCache =
    <String, Map<String, String>>{};

/// [locale]'s whole UI string table (`en`, `ja`, `zh-CN`, `pt-BR` ...), read
/// from the source tree of the app package at [appDir] (default: the working
/// directory, which is fushi/ under `flutter test`). Cached per process; do not
/// mutate the result.
Map<String, String> appI18nTable(String locale, {String appDir = '.'}) =>
    _tableCache.putIfAbsent(
      '$appDir\u0000$locale',
      () => Map<String, String>.unmodifiable(
        I18nSource(appDir).readLocale(locale),
      ),
    );

/// [locale]'s whole table as JSON text, byte-for-byte what the assembled
/// `strings[_<locale>].i18n.json` holds -- for guards that search the text.
String appI18nText(String locale, {String appDir = '.'}) =>
    encodeI18nJson(appI18nTable(locale, appDir: appDir));

/// Every locale of the app's UI strings, sorted.
List<String> appI18nLocales({String appDir = '.'}) =>
    I18nSource(appDir).locales();
