// What a run of a catalogued command outside the app's own tests and builds
// (heavy_commands.dart kHeavyWorkspaceCommands: `node --test`, `python -m
// unittest`, `tsc`, ...) takes of this machine: by what it is and by how long
// the same command took here before.
//
// Until 2026-12-31 each of them booked 8 GB and waited for a regular slot, like
// a cold cargo build: a `node --test` of 83 ms waited 284 s for the only slot
// of a cloud session's machine, and 26 such runs there took 0 to 64 s each.
//
// Pure but for finding the repository; test/tools/heavy_workspace_run_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

import 'heavy_analyze_label.dart' show heavyWorkspaceLabel;
import 'heavy_budget.dart';
import 'heavy_guest.dart' show heavyRepoRootAbove, kHeavyGuestHotMs;
import 'heavy_history.dart';

/// Tests of scripts, that an interpreter runs without compiling anything first,
/// by their [heavyWorkspaceLabel]. The class their memory is measured as.
const Map<String, String> kHeavyScriptTests = <String, String>{
  'node --test': '${kHeavyScriptScope}node-test',
  'python -m unittest': '${kHeavyScriptScope}python-test',
  'python3 -m unittest': '${kHeavyScriptScope}python-test',
  'py -m unittest': '${kHeavyScriptScope}python-test',
  'python -m pytest': '${kHeavyScriptScope}python-test',
  'python3 -m pytest': '${kHeavyScriptScope}python-test',
  'py -m pytest': '${kHeavyScriptScope}python-test',
  'pytest': '${kHeavyScriptScope}python-test',
};

/// [HeavyHistoryEntry.scope] of [command]'s memory; null: that of its kind.
String? heavyScriptTestScope(List<String> command) =>
    kHeavyScriptTests[heavyWorkspaceLabel(command)];

/// Which runs are of the same [command] at the same place [cwd] of the same
/// repository, in whichever worktree. A digest: what a workspace command is
/// given may be a secret, and never gets into the history.
String heavyWorkspaceRunOf(List<String> command, {required String cwd}) {
  final String? root = heavyRepoRootAbove(cwd);
  return sha256
      .convert(
        utf8.encode(
          jsonEncode(<Object?>[
            root == null ? null : _commonGitDir(root),
            root == null ? cwd : p.relative(cwd, from: root),
            ...command,
          ]),
        ),
      )
      .toString()
      .substring(0, 16);
}

/// The `.git` all worktrees of [root]'s repository share.
String _commonGitDir(String root) {
  final String here = p.join(root, '.git');
  try {
    if (!FileSystemEntity.isFileSync(here)) return p.canonicalize(here);
    final String own = p.normalize(
      p.join(
        root,
        File(here).readAsStringSync().replaceFirst('gitdir:', '').trim(),
      ),
    );
    final File common = File(p.join(own, 'commondir'));
    return p.canonicalize(
      common.existsSync() ? p.join(own, common.readAsStringSync().trim()) : own,
    );
  } on FileSystemException {
    return p.canonicalize(here);
  }
}

/// How long [run] takes here: the middle one of its last five green runs; null
/// with none.
Duration? heavyRunTakes(Iterable<HeavyHistoryEntry> history, String run) {
  final List<HeavyHistoryEntry> mine = <HeavyHistoryEntry>[
    for (final HeavyHistoryEntry e in history)
      if (e.run == run && e.where == HeavyRanWhere.here && e.exitCode == 0) e,
  ]..sort((HeavyHistoryEntry a, HeavyHistoryEntry b) => b.at.compareTo(a.at));
  if (mine.isEmpty) return null;
  final List<Duration> took = <Duration>[
    for (final HeavyHistoryEntry e in mine.take(5)) e.ran,
  ]..sort();
  return took[took.length ~/ 2];
}

/// The need of a workspace command: [scriptTest] (one of [kHeavyScriptTests])
/// books what an interpreter takes. A run that is over within a minute
/// ([kHeavyGuestHotMs]) goes on a light lane; [takes] says so
/// ([heavyRunTakes]), and with no run on record a script test is taken for one.
HeavyNeed heavyWorkspaceNeed({
  required bool scriptTest,
  required Duration? takes,
}) {
  final HeavyNeed guest = heavyNeedFor(HeavyKind.guest);
  return HeavyNeed(
    kind: guest.kind,
    capMb: guest.capMb,
    bookMb: scriptTest ? kHeavyScriptTestMb : guest.bookMb,
    worktreeExclusive: guest.worktreeExclusive,
    light: takes == null
        ? scriptTest
        : takes.inMilliseconds <= kHeavyGuestHotMs,
  );
}
