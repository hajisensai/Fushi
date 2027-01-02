/// The rule of heavy_scope.dart that the scheduler knows too, for the clients
/// that do not know it (older than [kSchedScopeGeneration]): a checkout made
/// before the rule keeps its own heavy.dart until it merges develop, and its
/// runs come to the shared scheduler all the same.
// tests-for-changes: fushi/test/tools/heavy_scope_test.dart
library;

import 'dart:convert';
import 'dart:io';

import 'git_changed_paths.dart';

/// Clients of this generation on ask heavy_scope.dart before they submit.
const int kSchedScopeGeneration = 119;

/// So many suites that the change does not name are still a run about it: the
/// neighbours of what it touches.
const int kHeavyUnrelatedSuites = 40;

/// Whether [branch] is for putting changes together, not for making one. Null:
/// no branch, a commit checked out to be judged.
bool heavyIntegrates(String? branch) =>
    branch == null ||
    branch == 'develop' ||
    branch == 'main' ||
    branch.startsWith('integ/');

/// The branch of the checkout at [root] by its `HEAD` file; null when it is on
/// none or has no such file. Starts no process.
String? heavyBranchOf(String root) {
  try {
    String gitDir = '$root/.git';
    if (FileSystemEntity.isFileSync(gitDir)) {
      final String to = File(
        gitDir,
      ).readAsStringSync().trim().replaceFirst('gitdir: ', '');
      gitDir = to.startsWith('/') || to.contains(':') ? to : '$root/$to';
    }
    const String ref = 'ref: refs/heads/';
    final String head = File('$gitDir/HEAD').readAsStringSync().trim();
    return head.startsWith(ref) ? head.substring(ref.length) : null;
  } on FileSystemException {
    return null;
  }
}

/// Why the scheduler does not take this job of an older client, or null.
/// [suites]: repository paths. [wholeAnalyze]: it is one of the app.
Future<String?> heavyOldClientRefusal(
  String root, {
  required List<String> suites,
  required bool wholeAnalyze,
}) async {
  if (!wholeAnalyze && suites.length <= kHeavyUnrelatedSuites) return null;
  final String? branch = heavyBranchOf(root);
  if (heavyIntegrates(branch)) return null;
  String what = 'an analyze of the whole app';
  if (!wholeAnalyze) {
    final Set<String>? changed = await heavyChangedPaths(root);
    if (changed == null) return null;
    final int unrelated = suites
        .where((String s) => !changed.contains(s))
        .length;
    if (unrelated <= kHeavyUnrelatedSuites) return null;
    what = '${suites.length} suites, $unrelated of them not about this change';
  }
  return 'REFUSED: $what, on branch $branch, a change in progress. Run the '
      'tests of what you changed, then push: CI analyzes the pull request and '
      'runs every test on develop. This checkout is older than the rule; it '
      'says more, and has a way out for who integrates, after '
      '`git fetch origin develop && git merge origin/develop`';
}

/// What the checkout [dir] is in changed since it left develop, uncommitted and
/// new files included; null when git cannot say. Holds up nothing while git
/// runs: the scheduler asks too.
Future<Set<String>?> heavyChangedPaths(String dir) async {
  Future<String?> git(List<String> args) async {
    final ProcessResult r = await Process.run(
      'git',
      args,
      workingDirectory: dir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return r.exitCode == 0 ? '${r.stdout}'.trim() : null;
  }

  try {
    // Untracked files are listed from where git is asked: at the top, all.
    final String? top = await git(<String>['rev-parse', '--show-toplevel']);
    final String? base = await git(<String>[
      'merge-base',
      'origin/develop',
      'HEAD',
    ]);
    if (top == null || base == null) return null;
    return <String>{
      ...await gitChangedPathsSince(top, base),
      ...await gitUntrackedPathsLater(top),
    };
  } on ProcessException {
    return null;
  }
}
