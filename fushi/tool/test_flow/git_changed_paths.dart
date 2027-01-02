// The one way the tools under fushi/tool ask git which paths a change
// touched (2026-12-09).
//
// Why: `git diff --name-only A B` runs with git's rename detection on by
// default, and a rename is then listed by its NEW path only. `git mv
// fushi/x docs/x` read as "only docs/x changed": local_gate re-used a
// recorded green run for it (docs-only), its merge-base diff missed a package
// a file only moved out of, and the test selection never saw the old path,
// so the tests reading it were not picked. Each caller had its own copy of
// the diff command, so fixing one left the others. Every input-range
// question now goes through [gitChangedPathsBetween]:
//
//  - `--no-renames`: a rename is a delete of the old path plus an add of the
//    new one, both listed;
//  - `-z`: NUL-separated, so a path with non-ASCII characters is listed as
//    itself, not C-quoted with octal escapes (core.quotePath).
//
// Guarded by test/tools/git_changed_paths_test.dart: a bare `diff` +
// `--name-only` / `--name-status` call anywhere else under fushi/tool is red.
import 'dart:convert';
import 'dart:io';

/// Splits the `-z` output of the diff [gitChangedPathsBetween] runs.
List<String> parseChangedPaths(String output) => <String>[
  for (final String p in output.split('\x00'))
    if (p.trim().isNotEmpty) p.trim(),
];

/// The repository paths that differ between [from] and [to] in [root]
/// (working tree when [to] is null), renames listed as both paths; with
/// [prefixes] only those that begin with one, which is all git then looks at.
/// Throws a [ProcessException] when git fails (an unknown revision included).
List<String> gitChangedPathsBetween(
  String root,
  String from, [
  String? to,
  List<String> prefixes = const <String>[],
]) {
  // The arguments are written out at the call so git_entry_env_test sees
  // what git runs.
  final ProcessResult r = Process.runSync(
    'git',
    <String>[
      'diff',
      '--name-only',
      '--no-renames',
      '-z',
      from,
      if (to != null) to,
      '--',
      for (final String p in prefixes) ':(top)$p*',
    ],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return _pathsOf(r, <String>['diff', from, ?to]);
}

/// [gitChangedPathsBetween] of [from] and [to] (the working tree when null),
/// for who must not stand still while git runs (the scheduler).
Future<List<String>> gitChangedPathsSince(
  String root,
  String from, [
  String? to,
]) async {
  final ProcessResult r = await Process.run(
    'git',
    <String>[
      'diff',
      '--name-only',
      '--no-renames',
      '-z',
      from,
      if (to != null) to,
      '--',
    ],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return _pathsOf(r, <String>['diff', from, ?to]);
}

/// The paths that [r] lists; a [ProcessException] of [what] when git failed.
List<String> _pathsOf(ProcessResult r, List<String> what) {
  if (r.exitCode != 0) {
    throw ProcessException('git', what, '${r.stderr}'.trim(), r.exitCode);
  }
  return parseChangedPaths('${r.stdout}');
}

/// The files of [root] that git neither tracks nor ignores. Throws a
/// [ProcessException] when git fails.
List<String> gitUntrackedPaths(String root) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['ls-files', '--others', '--exclude-standard', '-z'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return _pathsOf(r, const <String>['(untracked files)']);
}

/// [gitUntrackedPaths] for who must not stand still while git runs.
Future<List<String>> gitUntrackedPathsLater(String root) async {
  final ProcessResult r = await Process.run(
    'git',
    <String>['ls-files', '--others', '--exclude-standard', '-z'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return _pathsOf(r, const <String>['(untracked files)']);
}
