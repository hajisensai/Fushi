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

/// How many cores [command] (run in [cwd]) will keep busy on a machine of
/// [cores], by the number of processes or workers its tool starts by itself, in
/// thousandths of a core: what it books before a run of it was measured
/// (sched/sched_cpu.dart). Null: no tool known to do so. A package manager's
/// task is what package.json says it runs.
int? heavyCpuAsk(
  List<String> command, {
  required String cwd,
  required int cores,
}) {
  final List<String> words = _taskWords(command, cwd);
  int? option(String long, [String? short]) {
    for (int i = 0; i < words.length; i++) {
      final String w = words[i];
      final String? said = w.startsWith('$long=')
          ? w.substring(long.length + 1)
          : w == long || w == short
          ? words.elementAtOrNull(i + 1)
          : null;
      if (said == null) continue;
      if (said == 'auto') return cores;
      final int? n = int.tryParse(said.replaceFirst('%', ''));
      if (n == null) continue;
      return said.endsWith('%') ? cores * n ~/ 100 : n;
    }
    return null;
  }

  bool has(String word) => words.contains(word);
  bool runs(String program) =>
      words.any((String w) => _programOf(w) == program);
  final int spare = cores - 1;
  final int most;
  if (runs('node') && has('--test')) {
    // A process for each file, so many at once.
    final int all = option('--test-concurrency') ?? spare;
    final List<String> files = <String>[
      for (final String w in words)
        if (_scriptFile.hasMatch(w)) w,
    ];
    final bool listed =
        files.isNotEmpty &&
        !files.any((String f) => f.contains(RegExp(r'[*{?]')));
    most = listed && files.length < all ? files.length : all;
  } else if (runs('vitest')) {
    most = has('--no-file-parallelism') || has('--fileParallelism=false')
        ? 1
        : option('--maxWorkers') ?? option('--max-workers') ?? spare;
  } else if (runs('jest')) {
    most = has('-i') || has('--runInBand')
        ? 1
        : option('--maxWorkers', '-w') ?? spare;
  } else if (runs('pytest')) {
    most = option('--numprocesses', '-n') ?? 1;
  } else if (has('unittest')) {
    most = 1;
  } else {
    return null;
  }
  return most.clamp(1, cores) * 1000;
}

final RegExp _scriptFile = RegExp(r'\.(m|c)?(js|ts)$');

String _programOf(String word) => word
    .replaceAll(r'\', '/')
    .split('/')
    .last
    .toLowerCase()
    .replaceFirst(RegExp(r'\.(exe|com|bat|cmd|ps1|mjs|cjs|js)$'), '');

/// [command], or what the task it names runs.
List<String> _taskWords(List<String> command, String cwd) {
  if (!const <String>{
    'npm',
    'pnpm',
    'yarn',
    'bun',
  }.contains(_programOf(command.first))) {
    return command;
  }
  final List<String> rest = <String>[
    for (final String a in command.skip(1))
      if (a != 'run' && a != 'run-script') a,
  ];
  final Object? j;
  try {
    j = jsonDecode(File(p.join(cwd, 'package.json')).readAsStringSync());
  } on FileSystemException {
    return command;
  } on FormatException {
    return command;
  }
  final Object? script = j is Map && j['scripts'] is Map && rest.isNotEmpty
      ? (j['scripts'] as Map<Object?, Object?>)[rest.first]
      : null;
  return script is! String
      ? command
      : <String>[
          ...script
              .split(RegExp(r'\s+'))
              .map((String w) => w.replaceAll(RegExp('["\']'), '')),
          ...rest.skip(1).where((String a) => a != '--'),
        ];
}
