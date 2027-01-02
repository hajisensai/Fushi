// tests-for-changes: fushi/i18n_src/**

/// Carries a branch's UI string changes made in the OLD layout (17 tracked
/// monolithic `fushi/lib/i18n/strings[_<locale>].i18n.json`) over to the
/// domain-split source `fushi/i18n_src/` (tool/i18n_source.dart).
///
/// A branch that edited the old files and now merges a develop that has the
/// split hits a modify/delete conflict on every file it touched. Resolve it
/// with:
///
///   git rm -q fushi/lib/i18n/*.i18n.json
///   dart fushi/tool/i18n_replay_legacy.dart <merge-base> <branch-head>
///
/// e.g. `$(git merge-base HEAD MERGE_HEAD) HEAD` in the middle of the merge.
/// Every key the branch added, removed or retranslated between the two refs
/// (per locale) is applied to the current source with a key-level three-way
/// merge: a key develop did not touch takes the branch's change; a key both
/// changed differently keeps develop's value and is listed with both values,
/// and the run exits 1 so the conflict cannot pass unseen (settle each with
/// `i18n_sync.dart --set`). `--dry-run` only reports.
library;

import 'dart:convert';
import 'dart:io';

import 'i18n_source.dart';

/// The old tracked path of [locale]'s table, relative to the repository root.
String legacyI18nPath(String locale) =>
    'fushi/lib/i18n/${i18nAssembledFileName(locale)}';

/// Locale of an old-layout file name (`strings.i18n.json` -> `en`,
/// `strings_zh-CN.i18n.json` -> `zh-CN`), or null for any other name.
String? legacyI18nLocale(String fileName) {
  if (fileName == 'strings.i18n.json') return kI18nBaseLocale;
  final RegExpMatch? m = RegExp(
    r'^strings_([A-Za-z-]+)\.i18n\.json$',
  ).firstMatch(fileName);
  return m?.group(1);
}

/// Every old-layout table at [ref] of the repository at [repoRoot] (locale ->
/// table); empty when the ref has none.
Map<String, Map<String, dynamic>> readLegacyI18nTables(
  String repoRoot,
  String ref,
) {
  final ProcessResult ls = Process.runSync(
    'git',
    <String>['-C', repoRoot, 'ls-tree', '--name-only', ref, 'fushi/lib/i18n/'],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (ls.exitCode != 0) {
    throw I18nSourceError('git ls-tree $ref failed: ${ls.stderr}');
  }
  final Map<String, Map<String, dynamic>> out =
      <String, Map<String, dynamic>>{};
  for (final String path in const LineSplitter().convert(ls.stdout as String)) {
    final String? locale = legacyI18nLocale(path.split('/').last);
    if (locale == null) continue;
    final ProcessResult show = Process.runSync(
      'git',
      <String>['-C', repoRoot, 'show', '$ref:$path'],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (show.exitCode != 0) {
      throw I18nSourceError('git show $ref:$path failed: ${show.stderr}');
    }
    final Object? decoded = jsonDecode(show.stdout as String);
    if (decoded is! Map<String, dynamic>) {
      throw I18nSourceError('$ref:$path is not a JSON object');
    }
    out[locale] = decoded;
  }
  return out;
}

/// Outcome of [mergeI18nThreeWay]: the merged, key-sorted table plus the keys
/// both sides changed differently (left at ours' value in [json]).
final class I18nMergeResult {
  const I18nMergeResult({required this.json, required this.conflicts});

  final Map<String, dynamic> json;
  final List<String> conflicts;
}

/// Key-level three-way merge of one locale's table. Per key: a side that left
/// the key as in [base] yields to the other side's change (add, edit or
/// delete); both sides making the same change is no conflict; both changing
/// it differently keeps [ours] and reports the key.
I18nMergeResult mergeI18nThreeWay({
  required Map<String, dynamic> base,
  required Map<String, dynamic> ours,
  required Map<String, dynamic> theirs,
}) {
  final Map<String, dynamic> merged = <String, dynamic>{};
  final List<String> conflicts = <String>[];
  final Set<String> keys = <String>{...base.keys, ...ours.keys, ...theirs.keys};
  for (final String key in keys.toList()..sort()) {
    final bool inBase = base.containsKey(key);
    final bool inOurs = ours.containsKey(key);
    final bool inTheirs = theirs.containsKey(key);
    final bool oursChanged =
        inOurs != inBase || !_jsonEquals(ours[key], base[key]);
    final bool theirsChanged =
        inTheirs != inBase || !_jsonEquals(theirs[key], base[key]);

    final bool takeTheirs;
    if (!theirsChanged) {
      takeTheirs = false;
    } else if (!oursChanged) {
      takeTheirs = true;
    } else {
      final bool same =
          inOurs == inTheirs && _jsonEquals(ours[key], theirs[key]);
      if (!same) conflicts.add(key);
      takeTheirs = false;
    }

    if (takeTheirs) {
      if (inTheirs) merged[key] = theirs[key];
    } else if (inOurs) {
      merged[key] = ours[key];
    }
  }
  return I18nMergeResult(json: merged, conflicts: conflicts);
}

bool _jsonEquals(dynamic a, dynamic b) => jsonEncode(a) == jsonEncode(b);

/// The branch's changes from [legacyBase] to [legacyHead] (old-layout tables,
/// locale -> table) merged into [current] (the source's tables). Returns the
/// merged tables of the locales that change, and every conflict as
/// `<locale>: <key>`.
({Map<String, Map<String, dynamic>> tables, List<String> conflicts})
replayLegacyI18n({
  required Map<String, Map<String, dynamic>> legacyBase,
  required Map<String, Map<String, dynamic>> legacyHead,
  required Map<String, Map<String, String>> current,
}) {
  final Map<String, Map<String, dynamic>> tables =
      <String, Map<String, dynamic>>{};
  final List<String> conflicts = <String>[];
  final Set<String> locales = <String>{...legacyBase.keys, ...legacyHead.keys};
  for (final String locale in locales.toList()..sort()) {
    final Map<String, dynamic> base = legacyBase[locale] ?? <String, dynamic>{};
    final Map<String, dynamic> theirs =
        legacyHead[locale] ?? <String, dynamic>{};
    final Map<String, dynamic> ours = current[locale] ?? <String, dynamic>{};
    final I18nMergeResult r = mergeI18nThreeWay(
      base: base,
      ours: ours,
      theirs: theirs,
    );
    conflicts.addAll(r.conflicts.map((String k) => '$locale: $k'));
    if (!_jsonEquals(sortedI18nTable(ours), r.json)) tables[locale] = r.json;
  }
  return (tables: tables, conflicts: conflicts);
}

void main(List<String> args) {
  final bool dryRun = args.contains('--dry-run');
  final List<String> refs = args.where((String a) => a != '--dry-run').toList();
  if (refs.length != 2 || refs.any((String a) => a.startsWith('-'))) {
    stderr.writeln(
      'usage: dart fushi/tool/i18n_replay_legacy.dart <base-ref> <head-ref> '
      '[--dry-run]',
    );
    exit(64);
  }
  final I18nSource source = I18nSource.ofToolScript();
  final String repoRoot = '${source.appDir}/..';
  try {
    final Map<String, Map<String, dynamic>> base = readLegacyI18nTables(
      repoRoot,
      refs[0],
    );
    final Map<String, Map<String, dynamic>> head = readLegacyI18nTables(
      repoRoot,
      refs[1],
    );
    if (base.isEmpty && head.isEmpty) {
      stderr.writeln(
        'Error: neither ${refs[0]} nor ${refs[1]} has the old '
        'fushi/lib/i18n/*.i18n.json files; nothing to replay.',
      );
      exit(1);
    }
    final Map<String, Map<String, String>> current = source.readAll();
    final ({Map<String, Map<String, dynamic>> tables, List<String> conflicts})
    r = replayLegacyI18n(legacyBase: base, legacyHead: head, current: current);
    final I18nWriteResult w = source.writeAll(r.tables, dryRun: dryRun);
    for (final String f in <String>[...w.written, ...w.deleted]) {
      stdout.writeln('  ${dryRun ? "would change" : "changed"} $f');
    }
    stdout.writeln(
      '${w.written.length + w.deleted.length} file(s) '
      '${dryRun ? "would change" : "changed"}.',
    );
    if (r.conflicts.isNotEmpty) {
      stderr.writeln(
        'CONFLICT: ${r.conflicts.length} key(s) changed differently on both '
        'sides; the current value was kept. Where the branch should win: '
        'dart fushi/tool/i18n_sync.dart --set <key> <locale> <value>',
      );
      for (final String c in r.conflicts) {
        final List<String> parts = c.split(': ');
        final String locale = parts[0];
        final String key = parts[1];
        // Both sides' values (null = deleted there) and the merge base's.
        stderr.writeln(
          '  $locale $key  kept (develop): '
          '${jsonEncode(current[locale]?[key])}  '
          'branch: ${jsonEncode(head[locale]?[key])}  '
          'base: ${jsonEncode(base[locale]?[key])}',
        );
      }
      exit(1);
    }
  } on I18nSourceError catch (e) {
    stderr.writeln('Error: $e');
    exit(1);
  }
}
