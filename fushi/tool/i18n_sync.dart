#!/usr/bin/env dart

// tests-for-changes: fushi/i18n_src/**

/// Edits the app's UI string keys across all languages.
///
/// The source is fushi/i18n_src/<domain>/<locale>.json (tool/i18n_source.dart):
/// every run reads each locale's whole table, applies the ops to it, and writes
/// it back routed by key prefix -- each key to the domain directory whose name
/// is its longest prefix (`_misc` when none), each file key-sorted, only the
/// files whose bytes change. Works from any directory.
///
/// Usage:
///   dart fushi/tool/i18n_sync.dart                 # fill missing keys (Chinese locales from
///                                                  # zh-CN, every other from base EN;
///                                                  # see [missingKeyFillValue])
///   dart fushi/tool/i18n_sync.dart --add key en zh # add a new key to all languages
///   dart fushi/tool/i18n_sync.dart --remove key    # remove a key from all languages
///   dart fushi/tool/i18n_sync.dart --rename old new  # rename a key in all languages, keeping
///                                                  # every language's existing translation
///                                                  # (errors out if the new key already exists)
///   dart fushi/tool/i18n_sync.dart --set key locale value  # change ONE language's value of an
///                                                  # existing key (locale: en / ja / zh-CN /
///                                                  # pt-BR ...), every other language untouched
///   dart fushi/tool/i18n_sync.dart --set-file locale f.json  # bulk --set: every entry of the
///                                                  # JSON object {key: value} in f.json
///                                                  # becomes one --set for that locale
///                                                  # (bulk translation imports)
///   dart fushi/tool/i18n_sync.dart --add-domain prefix  # new domain directory
///                                                  # i18n_src/<prefix>/; the keys starting
///                                                  # `<prefix>_` move into it
///   dart fushi/tool/i18n_sync.dart --sort          # rewrite every file in the canonical
///                                                  # layout (sorted, routed; idempotent)
///   dart fushi/tool/i18n_sync.dart --dry-run       # show what would change without writing
///
/// `--add` / `--remove` / `--rename` / `--set` / `--add-domain` / `--sort` may be
/// repeated and mixed in one invocation; they run **in the order given**, each
/// language is read once, all operations are applied to it, and it is written
/// once:
///
///   dart fushi/tool/i18n_sync.dart --remove a --remove b --add c en zh
///
/// Every argument must be consumed by a flag. An unknown argument, a missing
/// operand, or an operand that is itself a flag aborts with a usage error —
/// nothing is written. This is the whole point of the op-list model: the old
/// implementation took `args.indexOf('--remove')` (first flag only) and then
/// `args.sublist(idx + 1).where((a) => !a.startsWith('--'))` (every later
/// operand, flags stripped) and used just `rest[0]`, so `--remove a --remove b`
/// silently deleted only `a` and dropped `b` on the floor with no diagnostic.
library;

import 'dart:convert';
import 'dart:io';

import 'i18n_source.dart';

export 'i18n_source.dart' show encodeI18nJson;

const String usage = '''
Usage:
  dart fushi/tool/i18n_sync.dart                 fill missing keys (zh-* from zh-CN, others from EN)
  dart fushi/tool/i18n_sync.dart --add <key> <en> <zh>
  dart fushi/tool/i18n_sync.dart --remove <key>
  dart fushi/tool/i18n_sync.dart --rename <old_key> <new_key>
  dart fushi/tool/i18n_sync.dart --set <key> <locale> <value>   (locale: en / ja / zh-CN ...)
  dart fushi/tool/i18n_sync.dart --set-file <locale> <file.json>  (bulk --set from {key: value})
  dart fushi/tool/i18n_sync.dart --add-domain <prefix>   (new i18n_src/<prefix>/ domain)
  dart fushi/tool/i18n_sync.dart --sort
  dart fushi/tool/i18n_sync.dart --dry-run       preview without writing

--add / --remove / --rename / --set / --add-domain / --sort may be repeated and
mixed; they run in the order given.''';

/// One key-table edit. A command line is an ordered list of these — repeating a
/// flag repeats the op instead of silently discarding the extra operands.
sealed class I18nOp {
  const I18nOp();

  /// How this op was spelled on the command line (for diagnostics).
  String describe();
}

final class AddKeyOp extends I18nOp {
  const AddKeyOp({
    required this.key,
    required this.enValue,
    required this.zhValue,
  });

  final String key;
  final String enValue;
  final String zhValue;

  @override
  String describe() => '--add $key';
}

final class RemoveKeyOp extends I18nOp {
  const RemoveKeyOp(this.key);

  final String key;

  @override
  String describe() => '--remove $key';
}

final class RenameKeyOp extends I18nOp {
  const RenameKeyOp({required this.oldKey, required this.newKey});

  final String oldKey;
  final String newKey;

  @override
  String describe() => '--rename $oldKey $newKey';
}

/// Change the value of an EXISTING [key] in exactly one language — [locale].
/// Every other language is left byte-for-byte alone.
///
/// Why it exists: fixing a wrong source text used to mean `--remove` + `--add`,
/// which resets all 16 translations to the English value (the same damage a
/// rename that way does). With `--set` a wrong value is corrected in the
/// languages that are actually wrong and the good translations survive.
final class SetValueOp extends I18nOp {
  const SetValueOp({
    required this.key,
    required this.locale,
    required this.value,
  });

  final String key;
  final String locale;
  final String value;

  @override
  String describe() => '--set $key $locale';
}

final class SortKeysOp extends I18nOp {
  const SortKeysOp();

  @override
  String describe() => '--sort';
}

/// Create the domain directory `i18n_src/<prefix>/`: from then on every key
/// whose longest matching domain prefix is [prefix] lives there
/// ([i18nDomainOfKey]). Changes no key or value, only which file holds it.
final class AddDomainOp extends I18nOp {
  const AddDomainOp(this.prefix);

  final String prefix;

  @override
  String describe() => '--add-domain $prefix';
}

/// A domain name: what a key prefix looks like (lowercase words joined by `_`).
final RegExp _domainName = RegExp(r'^[a-z][a-z0-9]*(_[a-z0-9]+)*$');

/// A parsed command line: the ops to run, in order, plus the global flags.
final class I18nCommand {
  const I18nCommand({required this.ops, required this.dryRun});

  final List<I18nOp> ops;
  final bool dryRun;
}

/// Bad command line — nothing has been read or written yet.
final class I18nUsageError implements Exception {
  const I18nUsageError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// An op that cannot be carried out safely (e.g. renaming onto an existing
/// key). Thrown during the in-memory dry run so no file is ever half-written.
final class I18nOpError implements Exception {
  const I18nOpError(this.message);

  final String message;

  @override
  String toString() => message;
}

const Set<String> _flags = <String>{
  '--add',
  '--remove',
  '--rename',
  '--set',
  '--set-file',
  '--sort',
  '--add-domain',
  '--dry-run',
};

/// Parse argv into an ordered op list. Throws [I18nUsageError] on anything it
/// cannot account for — no argument is ever ignored.
I18nCommand parseI18nCommand(List<String> args) {
  final List<I18nOp> ops = <I18nOp>[];
  bool dryRun = false;
  int i = 0;

  while (i < args.length) {
    final String token = args[i];
    switch (token) {
      case '--dry-run':
        dryRun = true;
        i += 1;
      case '--sort':
        ops.add(const SortKeysOp());
        i += 1;
      case '--add-domain':
        final List<String> operands = _takeOperands(args, i + 1, 1, token);
        if (!_domainName.hasMatch(operands[0])) {
          throw I18nUsageError(
            'Error: --add-domain: "${operands[0]}" is not a key prefix '
            '(lowercase words joined by _).',
          );
        }
        ops.add(AddDomainOp(operands[0]));
        i += 1 + operands.length;
      case '--add':
        final List<String> operands = _takeOperands(args, i + 1, 3, token);
        ops.add(
          AddKeyOp(
            key: operands[0],
            enValue: operands[1],
            zhValue: operands[2],
          ),
        );
        i += 1 + operands.length;
      case '--remove':
        final List<String> operands = _takeOperands(args, i + 1, 1, token);
        ops.add(RemoveKeyOp(operands[0]));
        i += 1 + operands.length;
      case '--rename':
        final List<String> operands = _takeOperands(args, i + 1, 2, token);
        ops.add(RenameKeyOp(oldKey: operands[0], newKey: operands[1]));
        i += 1 + operands.length;
      case '--set':
        final List<String> operands = _takeOperands(args, i + 1, 3, token);
        ops.add(
          SetValueOp(key: operands[0], locale: operands[1], value: operands[2]),
        );
        i += 1 + operands.length;
      case '--set-file':
        final List<String> operands = _takeOperands(args, i + 1, 2, token);
        ops.addAll(
          setValueOpsFromJson(
            locale: operands[0],
            source: _readSetFile(operands[1]),
            origin: operands[1],
          ),
        );
        i += 1 + operands.length;
      default:
        throw I18nUsageError('Error: unknown argument "$token".\n\n$usage');
    }
  }

  for (final I18nOp op in ops) {
    if (op is RenameKeyOp && op.oldKey == op.newKey) {
      throw I18nUsageError(
        'Error: old and new key are identical ("${op.oldKey}").',
      );
    }
  }

  return I18nCommand(ops: ops, dryRun: dryRun);
}

/// Expand a `--set-file` payload into one [SetValueOp] per entry, in file
/// order. The payload must be a JSON object of string values; anything else is
/// a usage error, so a malformed import never half-applies.
List<SetValueOp> setValueOpsFromJson({
  required String locale,
  required String source,
  required String origin,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException catch (e) {
    throw I18nUsageError('Error: --set-file: $origin is not valid JSON ($e).');
  }
  if (decoded is! Map<String, dynamic>) {
    throw I18nUsageError(
      'Error: --set-file: $origin must be a JSON object {key: value}.',
    );
  }
  return <SetValueOp>[
    for (final MapEntry<String, dynamic> e in decoded.entries)
      if (e.value is String)
        SetValueOp(key: e.key, locale: locale, value: e.value as String)
      else
        throw I18nUsageError(
          'Error: --set-file: value of "${e.key}" in $origin is not a string.',
        ),
  ];
}

String _readSetFile(String path) {
  final File file = File(path);
  if (!file.existsSync()) {
    throw I18nUsageError('Error: --set-file: $path does not exist.');
  }
  return file.readAsStringSync();
}

/// Take exactly [count] operands for [flag]. A missing operand — or one that is
/// itself a known flag — is a usage error, never a silently shifted argument.
List<String> _takeOperands(
  List<String> args,
  int start,
  int count,
  String flag,
) {
  final List<String> operands = <String>[];
  for (int i = start; i < args.length && operands.length < count; i++) {
    if (_flags.contains(args[i])) break;
    operands.add(args[i]);
  }
  if (operands.length < count) {
    throw I18nUsageError(
      'Error: $flag expects $count operand(s), got ${operands.length}.\n\n'
      '$usage',
    );
  }
  for (final String operand in operands) {
    if (_mangledByMsys.hasMatch(operand)) {
      throw I18nUsageError(
        'Error: $flag got "$operand": Git Bash rewrote a leading "/" into its '
        'install path. Re-run with MSYS_NO_PATHCONV=1, or use --set-file.',
      );
    }
  }
  return operands;
}

/// Git Bash (MSYS) turns an argument such as `/ $total chars` into
/// `C:/Program Files/Git/ $total chars` before the tool ever sees it.
final RegExp _mangledByMsys = RegExp(r'^[A-Za-z]:/(?:[^/]+/)*Git/');

/// Result of running the op list against one language's table, in memory.
final class I18nApplyResult {
  const I18nApplyResult({
    required this.json,
    required this.log,
    required this.hitsPerOp,
  });

  /// The key table after every op, key-sorted (a new map; the input is not
  /// mutated).
  final Map<String, dynamic> json;

  /// Human-readable lines describing what each op did to this language.
  final List<String> log;

  /// Per-op count of edits landed on this language, index-aligned with the
  /// ops list. Lets the caller tell "key absent everywhere" from "key removed".
  final List<int> hitsPerOp;

  bool get changed => hitsPerOp.any((int hits) => hits > 0);
}

/// Apply [ops] in order to [locale]'s whole key table. Pure: no IO, no
/// mutation of [json]. Throws [I18nOpError] for conditions that must abort the
/// whole run before anything is written. The result is key-sorted: that is the
/// only order the source files are stored in ([I18nSource.writeAll]).
/// [AddDomainOp] changes no key and is carried out by the caller.
I18nApplyResult applyI18nOps({
  required Map<String, dynamic> json,
  required List<I18nOp> ops,
  required String locale,
}) {
  final Map<String, dynamic> current = Map<String, dynamic>.of(json);
  final List<String> log = <String>[];
  final List<int> hitsPerOp = List<int>.filled(ops.length, 0);

  for (int i = 0; i < ops.length; i++) {
    final I18nOp op = ops[i];
    switch (op) {
      case AddKeyOp(
        :final String key,
        :final String enValue,
        :final String zhValue,
      ):
        if (current.containsKey(key)) {
          log.add('  skip $locale (key "$key" already exists)');
          continue;
        }
        final String value = addKeyFillValue(
          locale,
          enValue: enValue,
          zhValue: zhValue,
        );
        current[key] = value;
        hitsPerOp[i] = 1;
        log.add('  add "$key": "$value" -> $locale');
      case RemoveKeyOp(:final String key):
        if (!current.containsKey(key)) continue;
        current.remove(key);
        hitsPerOp[i] = 1;
        log.add('  remove "$key" from $locale');
      case RenameKeyOp(:final String oldKey, :final String newKey):
        if (current.containsKey(newKey)) {
          throw I18nOpError(
            'Error: target key "$newKey" already exists in $locale; aborting.',
          );
        }
        if (!current.containsKey(oldKey)) {
          log.add('  skip $locale (key "$oldKey" not present)');
          continue;
        }
        current[newKey] = current.remove(oldKey);
        hitsPerOp[i] = 1;
        log.add('  rename "$oldKey" -> "$newKey" in $locale');
      case SetValueOp(
        :final String key,
        locale: final String target,
        :final String value,
      ):
        if (target != locale) continue;
        if (!current.containsKey(key)) {
          throw I18nOpError(
            'Error: --set: key "$key" does not exist in $locale; aborting '
            '(use --add for new keys).',
          );
        }
        current[key] = value;
        hitsPerOp[i] = 1;
        log.add('  set "$key" = "$value" in $locale');
      case SortKeysOp():
        final List<String> keys = current.keys.toList();
        final List<String> sortedKeys = List<String>.of(keys)..sort();
        if (_listEquals(keys, sortedKeys)) continue;
        hitsPerOp[i] = 1;
        log.add('  sort $locale');
      case AddDomainOp():
        break;
    }
  }

  return I18nApplyResult(
    json: sortedI18nTable(current),
    log: log,
    hitsPerOp: hitsPerOp,
  );
}

void main(List<String> args) {
  final I18nCommand command;
  try {
    command = parseI18nCommand(args);
  } on I18nUsageError catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }

  final I18nSource source = I18nSource.ofToolScript();
  try {
    if (command.ops.isEmpty) {
      _syncMissing(source, command.dryRun);
      return;
    }
    _runOps(source, command);
  } on I18nSourceError catch (e) {
    stderr.writeln('Error: $e');
    exit(1);
  }
}

/// Run the op list: read every language once, apply all ops in memory, then
/// write back only the files whose bytes change. Any [I18nOpError] aborts
/// before the first write, so a run is all-or-nothing.
void _runOps(I18nSource source, I18nCommand command) {
  final List<I18nOp> ops = command.ops;
  final Map<String, Map<String, String>> tables = source.readAll();
  final Map<String, I18nApplyResult> results = <String, I18nApplyResult>{};
  final List<int> totalHitsPerOp = List<int>.filled(ops.length, 0);

  for (final MapEntry<String, Map<String, String>> t in tables.entries) {
    final I18nApplyResult result;
    try {
      result = applyI18nOps(json: t.value, ops: ops, locale: t.key);
    } on I18nOpError catch (e) {
      stderr.writeln(e.message);
      exit(1);
    }
    results[t.key] = result;
    for (int i = 0; i < ops.length; i++) {
      totalHitsPerOp[i] += result.hitsPerOp[i];
    }
  }

  // A rename that matched nothing is a typo, not a no-op: abort before writing
  // (matches the pre-op-list behaviour). Other ops only warn, so existing
  // scripts that remove an already-absent key keep their exit code.
  final List<String> domains = source.domains();
  for (int i = 0; i < ops.length; i++) {
    final I18nOp op = ops[i];
    switch (op) {
      case AddDomainOp(:final String prefix):
        if (domains.contains(prefix)) {
          stderr.writeln('warning: domain "$prefix" already exists.');
        } else if (!results.values.any(
          (I18nApplyResult r) => r.json.keys.any(
            (String k) => k == prefix || k.startsWith('${prefix}_'),
          ),
        )) {
          stderr.writeln(
            'Error: --add-domain: no key starts with "${prefix}_"; an empty '
            'domain directory would not be tracked.',
          );
          exit(1);
        }
        continue;
      default:
        if (totalHitsPerOp[i] > 0) continue;
    }
    switch (op) {
      case RenameKeyOp(:final String oldKey):
        stderr.writeln('Error: key "$oldKey" not found in any language.');
        exit(1);
      case SetValueOp(:final String locale):
        stderr.writeln('Error: --set: no language has locale "$locale".');
        exit(1);
      case RemoveKeyOp(:final String key):
        stderr.writeln(
          'warning: key "$key" not found in any language (nothing removed).',
        );
      case AddKeyOp(:final String key):
        stderr.writeln(
          'warning: key "$key" already exists in every language (nothing added).',
        );
      case SortKeysOp():
      case AddDomainOp():
        break;
    }
  }

  for (final I18nApplyResult result in results.values) {
    for (final String line in result.log) {
      stdout.writeln(
        command.dryRun ? line.replaceFirst('  ', '  would ') : line,
      );
    }
  }

  // New domain directories go in before the write: routing reads them.
  final List<String> newDomains = <String>[
    for (final I18nOp op in ops)
      if (op is AddDomainOp && !domains.contains(op.prefix)) op.prefix,
  ];
  for (final String d in newDomains) {
    if (!command.dryRun) {
      Directory('${source.rootPath}/$d').createSync(recursive: true);
    }
    stdout.writeln('  ${command.dryRun ? "would add" : "add"} domain $d');
  }
  final I18nWriteResult written = source.writeAll(
    <String, Map<String, dynamic>>{
      for (final MapEntry<String, I18nApplyResult> r in results.entries)
        r.key: r.value.json,
    },
    dryRun: command.dryRun,
    extraDomains: command.dryRun ? newDomains : const <String>[],
  );
  _reportWrite(written, command.dryRun);
}

void _reportWrite(I18nWriteResult result, bool dryRun) {
  for (final String f in result.written) {
    stdout.writeln('  ${dryRun ? "would write" : "wrote"} $f');
  }
  for (final String f in result.deleted) {
    stdout.writeln('  ${dryRun ? "would delete" : "deleted"} $f');
  }
  final int n = result.written.length + result.deleted.length;
  stdout.writeln(
    n == 0
        ? '\nAll i18n source files are already up to date.'
        : '\n${dryRun ? "Would change" : "Changed"} $n files.',
  );
}

/// Placeholder value for a newly `--add`ed key in [locale].
///
/// Matches [missingKeyFillValue] so `--add` and no-arg fill follow the same
/// single rule: Chinese locales (`zh-*`, including `zh-HK`) take [zhValue]
/// instead of shipping raw English, while every other locale takes [enValue]
/// until translated.
String addKeyFillValue(
  String locale, {
  required String enValue,
  required String zhValue,
}) => locale.startsWith('zh') ? zhValue : enValue;

/// Placeholder value for [key] when [locale] lacks it.
///
/// Only Chinese locales (`zh-*`) may borrow the zh-CN text; every other
/// language gets the English base. Borrowing zh-CN everywhere (the old
/// behaviour) is how Simplified Chinese ended up on the Japanese / Korean /
/// German ... Anime4K first-use prompt (BUG-4505): an untranslated key must
/// read as English, not as a language the user never picked.
String missingKeyFillValue(
  String locale,
  String key,
  Map<String, dynamic> baseJson,
  Map<String, dynamic> zhCnJson,
) {
  final String baseValue = baseJson[key] as String? ?? '';
  return addKeyFillValue(
    locale,
    enValue: baseValue,
    zhValue: zhCnJson[key] as String? ?? baseValue,
  );
}

/// Fill missing keys in every non-base language: Chinese locales from zh-CN,
/// every other from base EN ([missingKeyFillValue]).
void _syncMissing(I18nSource source, bool dryRun) {
  final Map<String, Map<String, String>> tables = source.readAll();
  final Map<String, String> baseJson = tables[kI18nBaseLocale]!;
  final Map<String, String> zhCnJson =
      tables[kI18nZhCnLocale] ?? <String, String>{};
  final Map<String, Map<String, dynamic>> filled =
      <String, Map<String, dynamic>>{};
  int totalAdded = 0;

  for (final MapEntry<String, Map<String, String>> t in tables.entries) {
    if (t.key == kI18nBaseLocale) continue;
    final List<String> missing = baseJson.keys
        .where((String k) => !t.value.containsKey(k))
        .toList();
    if (missing.isEmpty) continue;
    filled[t.key] = <String, dynamic>{
      ...t.value,
      for (final String k in missing)
        k: missingKeyFillValue(t.key, k, baseJson, zhCnJson),
    };
    totalAdded += missing.length;
    stdout.writeln(
      '  ${t.key}: ${dryRun ? "${missing.length} missing keys" : "filled ${missing.length} keys"}',
    );
    if (dryRun) {
      for (final String k in missing) {
        stdout.writeln('    + $k');
      }
    }
  }

  if (totalAdded == 0) {
    stdout.writeln('All translations are in sync.');
    return;
  }
  source.writeAll(filled, dryRun: dryRun);
  stdout.writeln(
    '\n${dryRun ? "Would fill" : "Filled"} $totalAdded missing keys across languages.',
  );
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
