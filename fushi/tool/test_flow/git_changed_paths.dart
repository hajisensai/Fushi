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
// question now goes through [changedPathsBetween]:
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

/// The `git` arguments [changedPathsBetween] runs: the paths that differ from
/// [from] to [to], or from [from] to the working tree when [to] is null.
List<String> changedPathsArgs(String from, [String? to]) => <String>[
  'diff',
  '--name-only',
  '--no-renames',
  '-z',
  from,
  if (to != null) to,
];

/// Splits the `-z` output of [changedPathsArgs].
List<String> parseChangedPaths(String output) => <String>[
  for (final String p in output.split('\x00'))
    if (p.trim().isNotEmpty) p.trim(),
];

/// The repository paths that differ between [from] and [to] in [root]
/// (working tree when [to] is null), renames listed as both paths. Throws a
/// [ProcessException] when git fails (an unknown revision included).
List<String> changedPathsBetween(String root, String from, [String? to]) {
  final List<String> args = changedPathsArgs(from, to);
  final ProcessResult r = Process.runSync(
    'git',
    args,
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw ProcessException('git', args, '${r.stderr}'.trim(), r.exitCode);
  }
  return parseChangedPaths('${r.stdout}');
}
