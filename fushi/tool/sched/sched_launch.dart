// Finding and starting the scheduler daemon (sched_daemon.dart).
//
// State lives in <heavyStateDir>/sched (FUSHI_HEAVY_DIR is honoured):
//   endpoint.json  port / pid / protocol / generation / token / source hash
//                  of the daemon that admits work (written by it, atomically)
//   daemon.lock    held exclusively by that daemon for its whole life: the
//                  single-instance guarantee
//   launch.lock    held by a client while it compiles and starts a daemon,
//                  so two clients starting at once start one
//   bin/<hash>.dill the compiled daemon, named by the hash of its sources
//   daemon.log, tasks.jsonl  written by the daemon
//
// Which daemon a checkout's tools use ([schedScope]): the machine's shared
// one (<heavyStateDir>/sched) only when the checkout's scheduler is the
// released one -- its behaviour hash and generation are what origin/develop's
// sched/sched_generation.json records, as seen by the checkout or by this
// machine's deployed copy ([schedReleasedSources]), or it has no change of its
// own to what develop has ([schedMergedUnchanged]). Any other checkout (a
// branch with a scheduler of its own) gets a
// private daemon of its own: <heavyStateDir>/sched-dev/<key of its tool/>,
// its own endpoint, queue and journal, exiting after kSchedPrivateIdleExit
// idle. It still shares this machine's capacity with every other daemon: the
// grant and slot files live in <heavyStateDir> itself, which every daemon
// reads as what others hold (sched_daemon.dart _readForeign), so no daemon
// admits past the budget because another runs beside it. 2026-12-02: any
// branch whose generation was higher took over the shared daemon, so the
// machine kept switching to unreviewed code and two pull requests raced for
// generation numbers. They went on racing for them until 2027-01-02: now
// develop gives the number after the merge (tool/sched_generation.dart).
//
// Nothing a caller says makes a scheduler released: [kSchedScopeEnv]=shared
// asks for the shared daemon, it does not vouch for the code. 2026-12-31: the
// cloud sessions set it for every command, so each branch there that had a new
// generation retired the daemon that was serving everybody and put its own
// code in its place, twice in a quarter of an hour (BUG-6971). So:
//
//  - Only the released code starts or replaces the shared daemon
//    ([SchedScope.leads]), and its daemon says so in endpoint.json
//    ([SchedEndpoint.released]).
//  - A daemon that says so retires for a newer generation only when that one
//    says it is released too (kSchedRetireReleased).
//  - One that does not say so is older than this rule or not released. The
//    released code replaces it, whatever its generation.
//
// The daemon runs from a kernel file under bin/, with <state>/sched as its
// working directory: never from a worktree, which may be deleted while the
// daemon still runs. It is started detached and, on Windows, outside the
// starting process's Job Object (heavy.dart puts itself into a kill-on-close
// job; a daemon inside it would die with the first client).

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart' show sha256;
import 'package:ffi/ffi.dart';

import '../test_flow/self_program.dart' show selfDart;
import '../test_flow/heavy_budget.dart'
    show heavyLeaseSkipReason, kHeavyLeaseEnv;
import '../test_flow/heavy_job.dart' show heavyStateDir;
import 'sched_compile.dart' show kSchedCompileThreadsEnv;
import 'sched_protocol.dart';
import 'sched_source.dart';

export 'sched_source.dart';

/// The shared scheduler's state directory (the machine's daemon; see
/// [schedScope] for the one a checkout uses).
Directory schedStateDir([Map<String, String>? environment]) =>
    Directory('${heavyStateDir(environment).path}/sched');

/// Asks for a checkout's scope: `private`, `shared`, or [kSchedScopeTest].
/// `shared` lets a checkout behind develop use the shared daemon as a client of
/// its own generation; it lets no unreleased code start or replace it.
/// [kSchedScopeTest] lets tests explicitly run unreleased code as the shared
/// daemon of an isolated FUSHI_HEAVY_DIR (ignored for the machine's own state
/// directory) ([schedScope]).
const String kSchedScopeEnv = 'FUSHI_SCHED_SCOPE';

/// Value of [kSchedScopeEnv] by which tests explicitly let unreleased code lead
/// a scheduler in an isolated FUSHI_HEAVY_DIR (never the machine's own state
/// directory).
const String kSchedScopeTest = 'test';

/// The ref whose sched/sched_generation.json names the released scheduler.
const String kSchedReleasedRef = 'origin/develop';

/// A private daemon exits after this long without work or sessions.
const Duration kSchedPrivateIdleExit = Duration(minutes: 5);

/// What a sched_generation.json records.
typedef SchedReleased = ({int generation, String behaviourHash});

/// Where this machine keeps its deployed copy of develop (a cloud session's
/// seed, tool/cloud_units/env.sh), if it has one.
const String kSchedDeployedBaseEnv = 'FUSHI_CLOUD_BASE';

/// Something that shows what the released scheduler is: the record, and the
/// tool/ directory whose repository has it at [kSchedReleasedRef] (null: an
/// export of it, which is no repository).
typedef SchedReleasedSource = ({SchedReleased record, String? toolDir});

/// Where the released scheduler's tool/ is exported to start it
/// ([schedEnsureReleased]): `<heavy>/sched/released/<tree>/`, one per
/// released tree, swept after a week.
const String kSchedReleasedDir = 'released';

/// Whether [root] is a finished export of a released tool/ tree: marked
/// complete and holding the scheduler entry point. The marker alone is not
/// enough -- an export that wrote nothing still got one (BUG-6239).
bool schedReleaseExported(Directory root) =>
    File('${root.path}/.complete').existsSync() &&
    File('${root.path}/tool/sched.dart').existsSync();

/// Exports [kSchedReleasedRef]'s tool/ (as seen from [toolDir]'s repository)
/// under `<heavyDir>/sched/released/<tree id>/` unless a finished export of
/// that tree is already there, and says where it is. The export step of
/// [schedEnsureReleased], on its own so it can be tested without starting a
/// daemon. Throws [StateError] saying what failed.
({Directory root, Directory releasedDir, String tree}) schedExportReleased({
  required String toolDir,
  required Directory heavyDir,
}) {
  String git(List<String> args, {Map<String, String>? env, String? cwd}) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: cwd ?? toolDir,
      environment: env,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) {
      throw StateError('git ${args.join(' ')}: ${r.stderr}'.trim());
    }
    return '${r.stdout}'.trim();
  }

  final String tree = git(<String>['rev-parse', '$kSchedReleasedRef:./']);
  final Directory releasedDir = Directory(
    '${heavyDir.absolute.path}/sched/$kSchedReleasedDir',
  )..createSync(recursive: true);
  final Directory root = Directory(
    '${releasedDir.path}/${tree.substring(0, 16)}',
  );
  if (!schedReleaseExported(root)) {
    // A directory marked complete without the scheduler in it (BUG-6239) is
    // not an export: clear it so the rename below can land.
    if (root.existsSync()) root.deleteSync(recursive: true);
    final File config = schedPackageConfigOf(toolDir);
    // The private index holds the tool/ subtree's own paths (`sched.dart`,
    // not `fushi/tool/sched.dart`). `checkout-index -a` only writes entries
    // under the current directory's path inside the repository, so run from
    // toolDir it matches nothing and exits 0; from the top level the prefix
    // is empty and every entry is written.
    final String top = git(<String>['rev-parse', '--show-toplevel']);
    final Directory tmp = Directory('${root.path}.$pid.tmp');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync(recursive: true);
    final String index = '${tmp.path}.index';
    try {
      final Map<String, String> env = <String, String>{'GIT_INDEX_FILE': index};
      git(<String>['read-tree', tree], env: env, cwd: top);
      git(
        <String>[
          'checkout-index',
          '-a',
          '-f',
          '--prefix=${tmp.path.replaceAll(r'\', '/')}/tool/',
        ],
        env: env,
        cwd: top,
      );
      if (!File('${tmp.path}/tool/sched.dart').existsSync()) {
        throw StateError(
          'exporting $kSchedReleasedRef tool/ ($tree) wrote no sched.dart '
          'under ${tmp.path}/tool',
        );
      }
      File('${tmp.path}/.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(schedAbsolutePackageConfig(config));
      File('${tmp.path}/.complete').writeAsStringSync(tree);
      try {
        tmp.renameSync(root.path);
      } on FileSystemException {
        // Another client exported the same tree first: theirs is the same.
        tmp.deleteSync(recursive: true);
        if (!schedReleaseExported(root)) rethrow;
      }
    } finally {
      if (File(index).existsSync()) File(index).deleteSync();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    }
  }
  return (root: root, releasedDir: releasedDir, tree: tree);
}

/// Starts the machine's shared daemon from the released scheduler --
/// [kSchedReleasedRef]'s tool/, as seen from [toolDir]'s repository or from
/// the deployed copy, whichever has the newer one --
/// unless a current one already runs: the tree is exported under
/// `<heavyDir>/sched/released/<tree id>/tool` (git read-tree +
/// checkout-index into a private index, so the checkout's own index and
/// files are untouched), given a package config that names this checkout's
/// packages by absolute path, and its own `sched.dart ensure` is run there
/// with FUSHI_SCHED_SCOPE=shared: the released code compiles, starts (and,
/// for one of an older generation or an unreleased one, first retires) the
/// shared daemon exactly as a released checkout's tools would. A private checkout never starts the
/// shared daemon from its own code (schedScope); it needs one running to
/// hand its jobs for other machines to (sched_client.dart
/// SchedDelegateLink), and the shared daemon exits after 30 idle minutes.
/// Throws [StateError] saying what failed.
Future<void> schedEnsureReleased({
  required String toolDir,
  required Directory heavyDir,
  required Map<String, String> environment,
  required String? distConfig,
  void Function(String line)? log,
}) async {
  final (
    :Directory root,
    :Directory releasedDir,
    :String tree,
  ) = schedExportReleased(
    toolDir:
        schedNewestReleased(
          schedReleasedSources(toolDir, environment: environment),
        )?.toolDir ??
        toolDir,
    heavyDir: heavyDir,
  );
  schedSweepBin(
    releasedDir,
    keep: <FileSystemEntity>[root],
    cutoff: DateTime.now().subtract(const Duration(days: 7)),
  );
  final ProcessResult r = await Process.run(
    schedDartExecutable(environment),
    <String>['${root.path}/tool/sched.dart', 'ensure'],
    workingDirectory: root.path,
    environment: <String, String>{
      ...environment,
      kSchedScopeEnv: 'shared',
      'FUSHI_DIST_CONFIG': ?distConfig,
    },
    includeParentEnvironment: false,
  ).timeout(const Duration(minutes: 4));
  if (r.exitCode != 0) {
    throw StateError(
      'the released sched.dart ensure exited ${r.exitCode}: '
      '${'${r.stdout}\n${r.stderr}'.trim()}',
    );
  }
  log?.call('sched: ${'${r.stdout}'.trim()} (released, $tree)');
}

/// The package config this checkout's tools resolve by: the nearest
/// `.dart_tool/package_config.json` at or above [toolDir] (the pub
/// workspace's). Throws [StateError] when there is none.
File schedPackageConfigOf(String toolDir) {
  Directory d = Directory(toolDir).absolute;
  while (true) {
    final File f = File('${d.path}/.dart_tool/package_config.json');
    if (f.existsSync()) return f;
    final Directory up = d.parent;
    if (up.path == d.path) {
      throw StateError('no .dart_tool/package_config.json above $toolDir');
    }
    d = up;
  }
}

/// [config]'s content with every relative `rootUri` made absolute (it was
/// relative to [config]'s directory), so the copy works from anywhere.
String schedAbsolutePackageConfig(File config) {
  final Map<String, Object?> j =
      jsonDecode(config.readAsStringSync()) as Map<String, Object?>;
  final Uri base = config.absolute.parent.uri;
  for (final Object? p in j['packages'] as List<Object?>? ?? <Object?>[]) {
    if (p is! Map<String, Object?>) continue;
    final Object? root = p['rootUri'];
    if (root is String) p['rootUri'] = base.resolve(root).toString();
  }
  return const JsonEncoder.withIndent('  ').convert(j);
}

/// The released scheduler as this machine knows it: the newest of
/// [schedReleasedSources]. Null when nothing here shows one.
SchedReleased? schedReadReleased(
  String toolDir, {
  Map<String, String>? environment,
}) => schedNewestReleased(
  schedReleasedSources(toolDir, environment: environment),
)?.record;

/// What shows the released scheduler to the checkout whose tool/ is [toolDir]:
///
///  - [kSchedReleasedRef] of its own repository;
///  - that of this machine's deployed copy ([kSchedDeployedBaseEnv]): a
///    checkout cloned with one branch only has no such ref, and one that was
///    not fetched lately has an old one;
///  - an export that [schedExportReleased] made is the released one itself,
///    outside every repository.
List<SchedReleasedSource> schedReleasedSources(
  String toolDir, {
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  if (_isReleaseExport(toolDir, heavyStateDir(env))) {
    final SchedReleased? own = _readGenerationFile(toolDir);
    return <SchedReleasedSource>[if (own != null) (record: own, toolDir: null)];
  }
  final String base = env[kSchedDeployedBaseEnv] ?? '';
  final String deployed = '$base/seed/fushi/tool';
  return <SchedReleasedSource>[
    for (final String dir in <String>{
      toolDir,
      if (base.isNotEmpty && Directory(deployed).existsSync()) deployed,
    })
      if (_readReleasedRef(dir) case final SchedReleased r)
        (record: r, toolDir: dir),
  ];
}

/// The one of [sources] with the highest generation (the first of equals).
SchedReleasedSource? schedNewestReleased(
  Iterable<SchedReleasedSource> sources,
) {
  SchedReleasedSource? newest;
  for (final SchedReleasedSource s in sources) {
    if (newest == null || s.record.generation > newest.record.generation) {
      newest = s;
    }
  }
  return newest;
}

/// Whether [toolDir] is the tool/ of a finished [schedExportReleased] export
/// under [heavyDir].
bool _isReleaseExport(String toolDir, Directory heavyDir) {
  final Directory root = Directory(toolDir).absolute.parent;
  return _samePath(
        root.parent.path,
        '${heavyDir.path}/sched/$kSchedReleasedDir',
      ) &&
      schedReleaseExported(root);
}

bool _samePath(String a, String b) {
  String plain(String p) {
    final String s = schedNormalPath(
      Directory(p).absolute.path.replaceAll(r'\', '/'),
    ).replaceFirst(RegExp(r'/+$'), '');
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  return plain(a) == plain(b);
}

/// The sched_generation.json in [toolDir].
SchedReleased? _readGenerationFile(String toolDir) {
  try {
    return schedParseGenerationRecord(
      File('$toolDir/$kSchedGenerationFile').readAsStringSync(),
    );
  } on FileSystemException {
    return null;
  }
}

/// [kSchedReleasedRef]'s sched_generation.json as seen from [toolDir]'s
/// repository, or null when it cannot be read (no such ref, no git).
SchedReleased? _readReleasedRef(String toolDir) {
  try {
    final ProcessResult r = Process.runSync(
      'git',
      <String>['show', '$kSchedReleasedRef:./$kSchedGenerationFile'],
      workingDirectory: toolDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) return null;
    return schedParseGenerationRecord('${r.stdout}');
  } on Object {
    return null;
  }
}

/// How many of the changes of sched_generation.json on [kSchedReleasedRef]
/// [schedFormerlyReleased] looks back over.
const int kSchedFormerlyReleased = 60;

/// Every scheduler that was the released one, newest first, as the history of
/// [kSchedReleasedRef]'s sched_generation.json says; empty when it cannot be
/// read. What [schedScope] goes by for a checkout that develop has left behind.
///
/// The newest record alone said "not released" of every checkout of develop as
/// soon as the hash on develop changed: each got a scheduler of its own, whose
/// small jobs share this machine with nobody else's (2027-01-01: one change
/// within generation 116 at 08:37, seven private schedulers by 09:45).
List<SchedReleased> schedFormerlyReleased(String toolDir) {
  try {
    final ProcessResult r = Process.runSync(
      'git',
      <String>[
        'log',
        '--first-parent',
        '-m',
        '-p',
        '-U20',
        '--format=',
        '-$kSchedFormerlyReleased',
        kSchedReleasedRef,
        '--',
        './$kSchedGenerationFile',
      ],
      workingDirectory: toolDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return r.exitCode == 0
        ? schedReleasedOfLog('${r.stdout}')
        : const <SchedReleased>[];
  } on ProcessException {
    return const <SchedReleased>[];
  }
}

/// Whether the scheduler in [toolDir] is, file for file, the one of the commit
/// its branch left develop at (or that it is at): merged, whatever number it
/// has or had none yet. What [schedScope] goes by where no record names it: a
/// merge has its number a minute later, and the record skips the merges that
/// came before the last one. False where git cannot say.
bool schedMergedUnchanged(String toolDir) {
  try {
    final ProcessResult base = Process.runSync(
      'git',
      <String>['merge-base', 'HEAD', kSchedReleasedRef],
      workingDirectory: toolDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (base.exitCode != 0) return false;
    final ProcessResult r = Process.runSync(
      'git',
      <String>[
        'diff',
        '--quiet',
        '${base.stdout}'.trim(),
        '--',
        ...schedSourceFiles(toolDir),
        ...kSchedResourceFiles,
        'sched',
      ],
      workingDirectory: toolDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) return false;
    // All of sched/ is part of the daemon by being there.
    final ProcessResult added = Process.runSync(
      'git',
      <String>['ls-files', '--others', '--exclude-standard', '--', 'sched'],
      workingDirectory: toolDir,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return added.exitCode == 0 && '${added.stdout}'.trim().isEmpty;
  } on ProcessException {
    return false;
  }
}

/// The records that `git log -p` with the whole file in each hunk shows, after
/// each change, newest first.
List<SchedReleased> schedReleasedOfLog(String log) {
  final List<SchedReleased> out = <SchedReleased>[];
  for (final String hunk in log.split(RegExp('^@@ .*\n', multiLine: true))) {
    final SchedReleased? r = schedParseGenerationRecord(
      hunk
          .split('\n')
          .takeWhile((String l) => !l.startsWith('diff --git '))
          .where((String l) => l.startsWith(' ') || l.startsWith('+'))
          .map((String l) => l.substring(1))
          .join('\n'),
    );
    if (r != null) out.add(r);
  }
  return out;
}

/// A sched_generation.json's content, or null when it is not one.
SchedReleased? schedParseGenerationRecord(String text) {
  try {
    final Object? j = jsonDecode(text);
    if (j is! Map) return null;
    final Object? g = j['generation'];
    final Object? h = j['behaviourHash'];
    if (g is! int || h is! String) return null;
    return (generation: g, behaviourHash: h);
  } on FormatException {
    return null;
  }
}

/// Which daemon a checkout talks to: where its state lives, where the
/// machine's shared capacity files live, and why.
class SchedScope {
  const SchedScope({
    required this.stateDir,
    required this.heavyDir,
    required this.shared,
    required this.why,
    this.leads = false,
    this.released,
  });

  /// The daemon's state (endpoint.json, daemon.lock, tasks.jsonl ...).
  final Directory stateDir;

  /// Where slot, grant and admission files live: one per machine, read by
  /// every daemon (the shared one and any private one).
  final Directory heavyDir;

  /// The machine's shared daemon; false: this checkout's private one.
  final bool shared;

  /// The shared daemon may be started from this checkout's code and replaced
  /// by it. Where [shared] and not this, the checkout is only a client, and
  /// the released code starts what is missing ([schedEnsureReleased]).
  final bool leads;
  final String why;

  /// The newest released scheduler seen when computing this scope, if any.
  final SchedReleased? released;
}

/// The scope of the checkout whose tool/ is [toolDir] (see the top of this
/// file). [released] and [behaviourHash] are for tests.
///
/// Shared, and [SchedScope.leads]:
///  - the checkout's [kSchedGeneration] and [schedBehaviourHash] are what the
///    newest of [released] records, or it is the export of that;
///  - its FUSHI_HEAVY_DIR is another one than the machine's and the caller
///    explicitly asked for [kSchedScopeEnv]=[kSchedScopeTest] (a test's
///    isolated state). FUSHI_HEAVY_DIR alone still judges release eligibility
///    as usual so unreleased code never retires a released daemon running
///    there.
///
/// Shared, as a client only:
///  - it was released once ([schedFormerlyReleased]), and another one is by
///    now, of a newer generation or of the same with other behaviour;
///  - its behaviour is the released one and its number an older one: it was
///    made between the merge and the number (tool/sched_generation.dart);
///  - it was merged and never had a number ([schedMergedUnchanged]);
///  - [kSchedScopeEnv]=shared and an older generation than the released one,
///    which serves it as it is (local_gate.dart gateHeadUsesShared);
///  - no tool/ (nothing to build a daemon from).
///
/// Private otherwise, [kSchedScopeEnv]=shared or not: a newer generation, the
/// released one with behaviour that never was released (a change that develop
/// has not numbered), or nothing here that shows what is released. And with [kSchedScopeEnv]=private.
SchedScope schedScope({
  Map<String, String>? environment,
  required String? toolDir,
  List<SchedReleasedSource> Function(String toolDir)? released,
  List<SchedReleased> Function(String toolDir) formerly = schedFormerlyReleased,
  bool Function(String toolDir) merged = schedMergedUnchanged,
  String Function(String toolDir) behaviourHash = schedBehaviourHash,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final Directory heavy = heavyStateDir(env);
  SchedScope shared(
    String why, {
    bool leads = false,
    SchedReleased? released,
  }) => SchedScope(
    stateDir: Directory('${heavy.path}/sched'),
    heavyDir: heavy,
    shared: true,
    leads: leads,
    why: why,
    released: released,
  );
  final String asked = env[kSchedScopeEnv] ?? '';
  final bool private = asked == 'private';
  if (toolDir == null) return shared('no tool/sched.dart to build from');
  if (asked == kSchedScopeTest && _ownHeavyDir(env)) {
    return shared(
      '$kSchedScopeEnv=$kSchedScopeTest with FUSHI_HEAVY_DIR: '
      'isolated test state',
      leads: true,
    );
  }
  String whyPrivate = '$kSchedScopeEnv=private';
  SchedReleased? newest;
  if (!private) {
    final List<SchedReleasedSource> sources =
        (released ??
        (String dir) => schedReleasedSources(dir, environment: env))(toolDir);
    newest = schedNewestReleased(sources)?.record;
    if (newest == null) {
      whyPrivate =
          '$kSchedReleasedRef:$kSchedGenerationFile cannot be read, so nothing '
          'shows whether this checkout\'s scheduler is released (git fetch '
          'origin develop)';
    } else {
      final String mine = behaviourHash(toolDir);
      bool isMine(SchedReleased r) =>
          r.generation >= kSchedGeneration && r.behaviourHash == mine;
      // An export of the released one vouches for itself.
      final bool leads =
          newest.generation == kSchedGeneration &&
          sources.any(
            (SchedReleasedSource s) => s.toolDir == null || isMine(s.record),
          );
      final bool was =
          leads ||
          sources.any((SchedReleasedSource s) => isMine(s.record)) ||
          <String>{
            for (final SchedReleasedSource s in sources) ?s.toolDir,
          }.any((String dir) => formerly(dir).any(isMine)) ||
          merged(toolDir);
      if (was) {
        return shared(
          'the released scheduler (generation $kSchedGeneration, behaviour '
          '$mine, as $kSchedReleasedRef records)'
          '${leads ? '' : ', since then followed by generation '
                    '${newest.generation}, behaviour '
                    '${newest.behaviourHash}'}',
          leads: leads,
          released: newest,
        );
      }
      if (asked == 'shared' && kSchedGeneration < newest.generation) {
        return shared(
          '$kSchedScopeEnv=shared: a client of generation $kSchedGeneration of '
          'the released scheduler (generation ${newest.generation})',
          released: newest,
        );
      }
      whyPrivate =
          'this checkout\'s scheduler (generation $kSchedGeneration, '
          'behaviour $mine) is not the released one (generation '
          '${newest.generation}, behaviour ${newest.behaviourHash} on '
          '$kSchedReleasedRef) and never was: it has changes of its own'
          '${kSchedGeneration < newest.generation ? ', to an old one. '
                    'To be served with everybody else: git fetch origin '
                    'develop && git merge origin/develop' : ''}';
    }
    if (asked == 'shared') {
      whyPrivate =
          '$whyPrivate, and $kSchedScopeEnv=shared lets only that one be the '
          'machine\'s';
    } else if (asked == kSchedScopeTest) {
      whyPrivate =
          '$whyPrivate, and $kSchedScopeEnv=$kSchedScopeTest takes effect '
          'only with a FUSHI_HEAVY_DIR of its own';
    }
  }
  final String key = sha256
      .convert(
        utf8.encode(
          Directory(toolDir).absolute.path.replaceAll(r'\', '/').toLowerCase(),
        ),
      )
      .toString()
      .substring(0, 12);
  return SchedScope(
    stateDir: Directory('${heavy.path}/sched-dev/$key'),
    heavyDir: heavy,
    shared: false,
    why: '$whyPrivate: a private scheduler for this checkout',
    released: newest,
  );
}

/// Whether FUSHI_HEAVY_DIR names another state than the machine's own.
bool _ownHeavyDir(Map<String, String> env) =>
    (env['FUSHI_HEAVY_DIR'] ?? '').isNotEmpty &&
    !_samePath(
      heavyStateDir(env).path,
      heavyStateDir(<String, String>{...env}..remove('FUSHI_HEAVY_DIR')).path,
    );

/// What endpoint.json says about the daemon that admits work.
class SchedEndpoint {
  const SchedEndpoint({
    required this.port,
    required this.pid,
    required this.proto,
    required this.generation,
    required this.token,
    required this.hash,
    this.released = false,
  });

  final int port;
  final int pid;
  final int proto;
  final int generation;
  final String token;
  final String hash;

  /// Its launcher showed that it runs the released code ([SchedScope.leads]).
  /// Absent, so false, from one before BUG-6971: older than whoever asks, or a
  /// branch's that took the place of the released one.
  final bool released;

  Map<String, Object?> toJson() => <String, Object?>{
    'port': port,
    'pid': pid,
    'proto': proto,
    'generation': generation,
    'token': token,
    'hash': hash,
    if (released) 'released': true,
  };

  /// The endpoint in [stateDir], or null when there is none (or it cannot
  /// be read: being replaced, or garbage).
  static SchedEndpoint? read(Directory stateDir) {
    try {
      return readRequired(stateDir);
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Like [read], but preserves the reason when a caller requires a daemon.
  /// Never include the JSON in a parse error: it contains the daemon token.
  static SchedEndpoint readRequired(Directory stateDir) {
    final File f = File('${stateDir.path}/endpoint.json');
    final Object? j;
    try {
      j = jsonDecode(f.readAsStringSync());
    } on FormatException {
      throw const FormatException('invalid JSON in endpoint.json');
    }
    if (j case {
      'port': final int port,
      'pid': final int pid,
      'proto': final int proto,
      'generation': final int generation,
      'token': final String token,
    }) {
      return SchedEndpoint(
        port: port,
        pid: pid,
        proto: proto,
        generation: generation,
        token: token,
        hash: '${j['hash'] ?? ''}',
        released: j['released'] == true,
      );
    }
    throw const FormatException('invalid fields in endpoint.json');
  }

  /// Writes it to [stateDir] (temp file + rename: readers never see half).
  void write(Directory stateDir) {
    final File tmp = File('${stateDir.path}/endpoint.json.$pid.tmp');
    tmp.writeAsStringSync(jsonEncode(toJson()), flush: true);
    tmp.renameSync('${stateDir.path}/endpoint.json');
  }

  /// Deletes endpoint.json in [stateDir] if it still names [token].
  static void deleteIfOurs(Directory stateDir, String token) {
    final SchedEndpoint? now = read(stateDir);
    if (now == null || now.token != token) return;
    try {
      File('${stateDir.path}/endpoint.json').deleteSync();
    } on FileSystemException {
      // Gone already, or being replaced by a newer daemon: either is fine.
    }
  }
}

/// Where a compile inside granted work asks for its threads
/// ([kSchedCompileEnv]); null: it is in none, in one that has them, or nothing
/// here asks a scheduler (CI, FUSHI_HEAVY=off).
SchedEndpoint? schedCompileStepOf(Map<String, String> env) {
  if ((env[kSchedCompileThreadsEnv] ?? '').isNotEmpty) return null;
  // A parent's grant is the one reason that leaves something to ask for.
  if (heavyLeaseSkipReason(<String, String>{...env}..remove(kHeavyLeaseEnv)) !=
      null) {
    return null;
  }
  final List<String> parts = (env[kSchedCompileEnv] ?? '').split(':');
  if (parts.length != 4) return null;
  final int? port = int.tryParse(parts[0]);
  final int? proto = int.tryParse(parts[1]);
  final int? generation = int.tryParse(parts[2]);
  if (port == null || proto == null || generation == null) return null;
  return SchedEndpoint(
    port: port,
    pid: 0,
    proto: proto,
    generation: generation,
    token: parts[3],
    hash: '',
  );
}

/// A random token for endpoint.json.
String schedNewToken() {
  final Random r = Random.secure();
  return <String>[
    for (int i = 0; i < 16; i++)
      r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// Windows `ERROR_SHARING_VIOLATION`.
const int _windowsSharingViolation = 32;

/// An exclusive lock on [f], or null while another holder has it. As
/// heavy_job.dart _tryLock: a sharing violation on Windows (the file is
/// being deleted) reads as held; any other open failure throws.
RandomAccessFile? schedTryLock(File f) {
  final RandomAccessFile raf;
  try {
    raf = f.openSync(mode: FileMode.append);
  } on FileSystemException catch (e) {
    if (Platform.isWindows &&
        e.osError?.errorCode == _windowsSharingViolation) {
      return null;
    }
    rethrow;
  }
  try {
    raf.lockSync(FileLock.exclusive);
    return raf;
  } on FileSystemException {
    raf.closeSync();
    return null;
  }
}

/// Lock files held in this process (lower-cased path -> owner): a daemon's
/// slot files and daemon.lock, a client's grant files ([SchedGrantHold]).
/// POSIX record locks do not conflict within one process, so a daemon must
/// not take or probe a file another owner in its process holds (tests run
/// daemons and clients in one process).
final Map<String, Object> schedProcessLocks = <String, Object>{};

/// The [schedProcessLocks] key of [f].
String schedLockKey(File f) =>
    f.absolute.path.replaceAll(r'\', '/').toLowerCase();

/// File names of local grants in the heavy directory:
/// `grant-<daemon tag>-<task>.lock` with a `.json` beside it in the
/// slot-N.json format plus `slot`.
const String kSchedGrantFilePrefix = 'grant-';

/// `grant-<daemon tag>.alive`: locked by the daemon that issues grants of
/// that tag for as long as it runs (sched_daemon.dart `_aliveLock`).
const String kSchedGrantAliveSuffix = '.alive';

/// The lock the process a local grant was given to holds for as long as
/// the grant's work runs (2026-11-30: the daemon held it, so a daemon that
/// died left its grants running unseen and the next one booked their
/// capacity again). The daemon writes the `.json` and names the file in
/// `granted.hold` / `runLocal.hold`; any daemon counts a grant file locked
/// by someone else as held, and deletes one nobody holds.
class SchedGrantHold {
  SchedGrantHold._(this._file, this._raf);

  final File _file;
  RandomAccessFile? _raf;

  /// Locks [path]; null when there is none (an older daemon) or it cannot
  /// be locked (then the daemon that granted it still counts it).
  static SchedGrantHold? take(String? path) {
    if (path == null || path.isEmpty) return null;
    final File f = File(path);
    // Its record is gone: its issuer dropped it (the grant is over), and
    // locking would only create an empty file in its name.
    if (!schedGrantJson(f).existsSync()) return null;
    RandomAccessFile? raf;
    try {
      // The scheduler that looks whether it is taken has it for that moment.
      for (int i = 0; i < 20 && raf == null; i++) {
        if (i > 0) sleep(const Duration(milliseconds: 5));
        raf = schedTryLock(f);
      }
    } on FileSystemException {
      return null;
    }
    if (raf == null) return null;
    if (!schedGrantJson(f).existsSync()) {
      // Taken back between the two: what the lock is on was made by it.
      raf.closeSync();
      try {
        f.deleteSync();
      } on FileSystemException {
        // A scan has it open, and deletes it.
      }
      return null;
    }
    final SchedGrantHold h = SchedGrantHold._(f, raf);
    schedProcessLocks[schedLockKey(f)] = h;
    return h;
  }

  /// Whether the grant at [path] is over before anybody took it: its record is
  /// gone. False without a path (an older scheduler).
  static bool takenBack(String? path) =>
      path != null &&
      path.isNotEmpty &&
      !schedGrantJson(File(path)).existsSync();

  /// Lets go and deletes the grant's files; idempotent. Called before the
  /// daemon is told the work is over.
  void release() {
    final RandomAccessFile? raf = _raf;
    if (raf == null) return;
    _raf = null;
    schedProcessLocks.remove(schedLockKey(_file));
    try {
      raf.closeSync();
    } on FileSystemException {
      // The OS drops it with the handle anyway.
    }
    for (final File f in <File>[_file, schedGrantJson(_file)]) {
      try {
        f.deleteSync();
      } on FileSystemException {
        // Gone already, or a scan has it open: the next scan deletes it.
      }
    }
  }
}

/// The `.json` beside grant lock file [lock].
File schedGrantJson(File lock) =>
    File('${lock.path.substring(0, lock.path.length - '.lock'.length)}.json');

/// The `fushi/tool` directory holding sched.dart: [hint] when given, else
/// found from the running script, else from the current directory upwards
/// (as `tool/` or `fushi/tool/`). Null when none is found.
String? schedToolDir({String? hint}) {
  bool isTool(String dir) =>
      File('$dir/sched.dart').existsSync() &&
      Directory('$dir/sched').existsSync();
  if (hint != null) return isTool(hint) ? hint : null;
  final List<Directory> starts = <Directory>[];
  try {
    if (Platform.script.scheme == 'file') {
      starts.add(File(Platform.script.toFilePath()).parent);
    }
  } on Object {
    // Not a file script (a test runner's data: URI): the cwd decides.
  }
  starts.add(Directory.current.absolute);
  for (final Directory start in starts) {
    Directory d = start;
    while (true) {
      for (final String cand in <String>[
        d.path,
        '${d.path}/tool',
        '${d.path}/fushi/tool',
      ]) {
        if (isTool(cand)) return Directory(cand).absolute.path;
      }
      final Directory up = d.parent;
      if (up.path == d.path) break;
      d = up;
    }
  }
  return null;
}

/// What the daemon reads of [kSchedResourceFiles], loaded once at start.
class SchedResources {
  const SchedResources({required this.slotScript});

  /// worker_slot.sh (LF line ends): sent over stdin to trusted workers to
  /// take / release a slot's lock. The daemon's copy, not a job snapshot's:
  /// the lock protocol is the daemon's (its owner check is Dart code in
  /// sched_remote_ssh.dart), a lock outlives jobs and snapshots, and it is
  /// taken before any snapshot is on the slot.
  final String slotScript;

  /// Loads them from [dir] (absolute: a bundle `<hash>.res/`, or tool/ of
  /// the checkout a from-source daemon runs from). Throws [StateError]
  /// naming what is missing.
  static SchedResources load(String dir) {
    if (!Directory(dir).isAbsolute) {
      throw StateError('sched: resources dir is not absolute: $dir');
    }
    String read(String rel) {
      final File f = File('$dir/$rel');
      if (!f.existsSync()) {
        throw StateError('sched: missing daemon resource ${f.path}');
      }
      return f.readAsStringSync().replaceAll('\r\n', '\n');
    }

    return SchedResources(slotScript: read(kSchedResourceFiles.single));
  }
}

/// The hash a daemon build is named by: its source files and resources
/// (path relative to [toolDir] and content) and the Dart SDK version that
/// compiles it.
String schedSourceHash(String toolDir, {String? sdkVersion}) {
  final String root = Directory(toolDir).absolute.path.replaceAll(r'\', '/');
  final BytesBuilder b = BytesBuilder(copy: false);
  b.add(utf8.encode('sdk ${sdkVersion ?? Platform.version}\n'));
  for (final String path in <String>[
    ...schedSourceFiles(toolDir),
    for (final String rel in kSchedResourceFiles) '$root/$rel',
  ]) {
    final String rel = path.startsWith(root)
        ? path.substring(root.length)
        : path;
    b.add(utf8.encode('file $rel\n'));
    b.add(File(path).readAsBytesSync());
    b.add(const <int>[0]);
  }
  return sha256.convert(b.takeBytes()).toString().substring(0, 20);
}

/// The `dart` of the SDK this process runs on: this executable when it is
/// dart itself, else the Flutter SDK's dart above it (a flutter_tester under
/// bin/cache/artifacts), else FLUTTER_ROOT's, else `dart` on the PATH.
String schedDartExecutable([Map<String, String>? environment]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final String self = selfDart;
  final String base = self.replaceAll(r'\', '/').split('/').last.toLowerCase();
  if (base == exe) return self;
  Directory d = File(self).parent;
  while (true) {
    final File cand = File('${d.path}/bin/cache/dart-sdk/bin/$exe');
    if (cand.existsSync()) return cand.path;
    final File inSdk = File('${d.path}/dart-sdk/bin/$exe');
    if (inSdk.existsSync()) return inSdk.path;
    final Directory up = d.parent;
    if (up.path == d.path) break;
    d = up;
  }
  final String? root = env['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    final File cand = File('$root/bin/cache/dart-sdk/bin/$exe');
    if (cand.existsSync()) return cand.path;
  }
  return 'dart';
}

/// The VM to run the daemon's kernel file with: `dartvm` next to [dart]
/// when the SDK has one (`dart` is then a launcher that runs `dartvm` as a
/// child in a Job Object of its own; starting the VM directly leaves one
/// process, outside any job), else [dart] itself.
String schedVmExecutable(String dart) {
  final String vm = Platform.isWindows ? 'dartvm.exe' : 'dartvm';
  final File f = File('${File(dart).parent.path}/$vm');
  return f.existsSync() ? f.path : dart;
}

/// A daemon build: the kernel and the directory of its resources.
typedef SchedBuild = ({File dill, Directory resources});

/// Copies [kSchedResourceFiles] from [toolDir] to `<bin>/<hash>.res/`
/// unless it is complete already (temp dir + rename: a daemon never sees
/// half of it); returns it.
Directory schedBundleResources({
  required String toolDir,
  required Directory bin,
  required String hash,
}) {
  final Directory res = Directory('${bin.absolute.path}/$hash.res');
  bool complete(Directory d) => kSchedResourceFiles.every(
    (String rel) => File('${d.path}/$rel').existsSync(),
  );
  if (complete(res)) return res;
  final Directory tmp = Directory('${bin.absolute.path}/$hash.res.$pid.tmp');
  if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  for (final String rel in kSchedResourceFiles) {
    final File to = File('${tmp.path}/$rel');
    to.parent.createSync(recursive: true);
    File('$toolDir/$rel').copySync(to.path);
  }
  try {
    tmp.renameSync(res.path);
  } on FileSystemException {
    // Another launcher of the same hash got there first: theirs is the
    // same content.
    tmp.deleteSync(recursive: true);
    if (!complete(res)) rethrow;
  }
  return res;
}

/// Compiles tool/sched.dart to `<stateDir>/bin/<hash>.dill` unless that file
/// exists, and bundles its resources next to it
/// ([schedBundleResources]); returns both. Builds older than a week are
/// deleted.
Future<SchedBuild> schedCompileKernel({
  required String toolDir,
  required Directory stateDir,
  required String dart,
  required String hash,
  void Function(String line)? log,
}) async {
  final Directory bin = Directory('${stateDir.path}/bin')
    ..createSync(recursive: true);
  final File dill = File('${bin.path}/$hash.dill');
  final Directory resources = schedBundleResources(
    toolDir: toolDir,
    bin: bin,
    hash: hash,
  );
  if (dill.existsSync() && dill.lengthSync() > 0) {
    return (dill: dill, resources: resources);
  }
  log?.call('sched: compiling the scheduler ($hash) ...');
  final File tmp = File('${bin.path}/$hash.$pid.tmp');
  final ProcessResult r = await Process.run(dart, <String>[
    'compile',
    'kernel',
    '$toolDir/sched.dart',
    '-o',
    tmp.path,
  ], workingDirectory: Directory(toolDir).parent.path);
  if (r.exitCode != 0 || !tmp.existsSync()) {
    throw StateError(
      'sched: dart compile kernel failed (exit ${r.exitCode}): '
      '${r.stdout}\n${r.stderr}',
    );
  }
  tmp.renameSync(dill.path);
  schedSweepBin(
    bin,
    keep: <FileSystemEntity>[dill, resources],
    cutoff: DateTime.now().subtract(const Duration(days: 7)),
  );
  return (dill: dill, resources: resources);
}

/// Deletes the builds in [bin] last modified before [cutoff], except
/// [keep] (the one being launched: its dill, its resources). Matched by
/// name: a path made here (`<bin>/<name>`) is not spelled as listSync spells
/// it on Windows (`<bin>\<name>`), so a path compare matched neither and a
/// reused resources directory older than the cutoff went with the rest.
void schedSweepBin(
  Directory bin, {
  required List<FileSystemEntity> keep,
  required DateTime cutoff,
}) {
  String nameOf(FileSystemEntity e) =>
      e.path.replaceAll(r'\', '/').split('/').last;
  final Set<String> current = <String>{for (final e in keep) nameOf(e)};
  for (final FileSystemEntity e in bin.listSync()) {
    if (current.contains(nameOf(e))) continue;
    try {
      if (e.statSync().modified.isBefore(cutoff)) {
        e.deleteSync(recursive: e is Directory);
      }
    } on FileSystemException {
      // A daemon still runs from it (Windows keeps it open): next time.
    }
  }
}

/// How [schedSpawnDetached] started the daemon (reported in logs / tests).
enum SchedSpawnWay {
  /// dart:io detached mode (POSIX, or Windows outside any job).
  dartDetached,

  /// WMI Win32_Process.Create (Windows inside a Job Object): the process
  /// is created by the WMI service, outside every job of the caller.
  ///
  /// CREATE_BREAKAWAY_FROM_JOB is not used: measured 2026-11-30, with jobs
  /// nested (heavy.dart's kill-on-close job around `dart`, whose launcher
  /// runs `dartvm` in a job of its own that allows breakaway) the breakaway
  /// "succeeds" but only leaves the innermost job, and the daemon died with
  /// heavy's job; from a job without BREAKAWAY_OK it fails outright.
  wmi,
}

/// Starts `[executable] [args]` detached from this process, with
/// [workingDirectory] as its cwd, outside this process's Job Object on
/// Windows. Returns its pid and how it was started. The child gets no
/// handles of ours (no stdout pipe a waiting parent could hang on).
///
/// With [SchedSpawnWay.wmi] the child does not inherit this environment, so
/// whatever it needs must be in [args].
Future<(int, SchedSpawnWay)> schedSpawnDetached(
  String executable,
  List<String> args, {
  required String workingDirectory,
}) async {
  if (!Platform.isWindows || !schedInJob()) {
    final Process p = await Process.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      mode: ProcessStartMode.detached,
    );
    return (p.pid, SchedSpawnWay.dartDetached);
  }
  return (
    await schedSpawnViaWmi(
      executable,
      args,
      workingDirectory: workingDirectory,
    ),
    SchedSpawnWay.wmi,
  );
}

/// [schedSpawnDetached]'s Windows form inside a Job Object: WMI
/// Win32_Process.Create ([SchedSpawnWay.wmi]); the pid.
///
/// Its window is hidden (Win32_ProcessStartup.ShowWindow = SW_HIDE). The
/// daemon is a console program and WMI gives it a console of its own; shown,
/// that console is a Windows Terminal window titled with dartvm.exe's path
/// (when WT is the default terminal) that takes the focus each time a
/// daemon starts (measured 2026-12-04: every running daemon had one). Hidden,
/// it is still a console, which the daemon's inherited-stdio children share
/// (step_processes_windows.dart) instead of each getting a window. WMI
/// refuses CREATE_NO_WINDOW in CreateFlags (return value 21), and
/// DETACHED_PROCESS would leave the daemon without any console.
Future<int> schedSpawnViaWmi(
  String executable,
  List<String> args, {
  required String workingDirectory,
}) async {
  final String cmd = <String>[
    executable,
    ...args,
  ].map(_quoteWindowsArg).join(' ');
  final ProcessResult r = await Process.run(
    'powershell.exe',
    <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      r'$si = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly '
          r'-Property @{ShowWindow=[uint16]0}; '
          r'$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create '
          r'-Arguments @{CommandLine=$env:FUSHI_SCHED_CMD; '
          r'CurrentDirectory=$env:FUSHI_SCHED_CWD; '
          r'ProcessStartupInformation=$si}; '
          r'[Console]::Out.WriteLine("$($r.ReturnValue) $($r.ProcessId)")',
    ],
    environment: <String, String>{
      'FUSHI_SCHED_CMD': cmd,
      'FUSHI_SCHED_CWD': workingDirectory,
    },
  );
  final List<String> out = '${r.stdout}'.trim().split(RegExp(r'\s+'));
  if (r.exitCode != 0 || out.length != 2 || out[0] != '0') {
    throw StateError(
      'sched: could not start the daemon outside this Job Object '
      '(WMI: exit ${r.exitCode} ${r.stdout} ${r.stderr})',
    );
  }
  return int.parse(out[1]);
}

/// Quotes one argument for a Windows command line (CommandLineToArgvW
/// rules: backslashes before a quote are doubled).
String _quoteWindowsArg(String arg) {
  if (arg.isNotEmpty && !arg.contains(RegExp(r'[\s"]'))) return arg;
  final StringBuffer b = StringBuffer('"');
  int slashes = 0;
  for (final int c in arg.codeUnits) {
    if (c == 0x5c) {
      slashes++;
      continue;
    }
    if (c == 0x22) {
      b.write(r'\' * (slashes * 2 + 1));
    } else {
      b.write(r'\' * slashes);
    }
    slashes = 0;
    b.writeCharCode(c);
  }
  b.write(r'\' * (slashes * 2));
  b.write('"');
  return b.toString();
}

/// Whether this process is inside any Job Object (Windows; false elsewhere).
bool schedInJob() {
  if (!Platform.isWindows) return false;
  final Pointer<Int32> result = calloc<Int32>();
  try {
    if (_isProcessInJob(_getCurrentProcess(), 0, result) == 0) return false;
    return result.value != 0;
  } finally {
    calloc.free(result);
  }
}

DynamicLibrary get _kernel32 => DynamicLibrary.open('kernel32.dll');

final int Function(int, int, Pointer<Int32>) _isProcessInJob = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, IntPtr, Pointer<Int32>),
      int Function(int, int, Pointer<Int32>)
    >('IsProcessInJob');
final int Function() _getCurrentProcess = _kernel32
    .lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');

/// Whether a daemon answers at [ep] (a TCP connect within [timeout]).
Future<bool> schedEndpointAnswers(
  SchedEndpoint ep, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    final Socket s = await Socket.connect(
      InternetAddress.loopbackIPv4,
      ep.port,
      timeout: timeout,
    );
    s.destroy();
    return true;
  } on Object {
    return false;
  }
}

/// Settings a launcher passes to the daemon it starts (as arguments: a WMI
/// started daemon inherits no environment). Paths go absolute: the
/// daemon's working directory is <state>/sched, not the caller's
/// ([kSchedPassedPathEnv]).
List<String> schedServeArgs({
  required Directory stateDir,
  required String hash,
  required Directory resources,
  required Map<String, String> environment,
  Directory? heavyDir,
  Duration? idleExit,
  bool private = false,
  bool released = false,
}) => <String>[
  'serve',
  '--state=${_slashed(stateDir.absolute.path)}',
  if (heavyDir != null) '--heavy=${_slashed(heavyDir.absolute.path)}',
  if (idleExit != null) '--idle-exit-s=${idleExit.inSeconds}',
  if (private) '--private',
  if (released) '--released',
  '--hash=$hash',
  '--resources=${_slashed(resources.absolute.path)}',
  for (final String key in kSchedPassedEnv)
    if ((environment[key] ?? '').isNotEmpty)
      '--env=$key=${kSchedPassedPathEnv.contains(key) ? _slashed(File(environment[key]!).absolute.path) : environment[key]}',
];

String _slashed(String path) => path.replaceAll(r'\', '/');

/// The [kSchedPassedEnv] entries that are paths (made absolute on the way).
const Set<String> kSchedPassedPathEnv = <String>{'FUSHI_DIST_CONFIG'};

/// Environment variables a launcher hands to the daemon it starts.
const List<String> kSchedPassedEnv = <String>[
  'FUSHI_HEAVY_SLOTS',
  'FUSHI_HEAVY_BUDGET_MB',
  'FUSHI_DIST_CONFIG',
];

/// Starts a daemon for [stateDir] unless one already answers: under
/// launch.lock (one launcher at a time; the daemon's own daemon.lock is the
/// real single-instance guard), compiles the kernel when needed, spawns it
/// detached and waits until an endpoint of at least [kSchedGeneration]
/// answers. Returns that endpoint. [isCurrent] says whether an endpoint is
/// one the caller can use (a newer client passes "generation >= mine").
/// [released]: the caller showed that [toolDir] is the released code
/// ([SchedScope.leads]).
Future<SchedEndpoint> schedLaunchDaemon({
  required Directory stateDir,
  required String toolDir,
  required Map<String, String> environment,
  required bool Function(SchedEndpoint ep) isCurrent,
  void Function(String line)? log,
  Duration timeout = const Duration(seconds: 120),
  Directory? heavyDir,
  Duration? idleExit,
  bool private = false,
  bool released = false,
}) async {
  stateDir.createSync(recursive: true);
  final Stopwatch sw = Stopwatch()..start();
  final File lockFile = File('${stateDir.path}/launch.lock');
  RandomAccessFile? lock;
  while ((lock = schedTryLock(lockFile)) == null) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('sched: another client is starting the daemon');
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  try {
    final SchedEndpoint? before = SchedEndpoint.read(stateDir);
    if (before != null &&
        isCurrent(before) &&
        await schedEndpointAnswers(before)) {
      return before;
    }
    final String dart = schedDartExecutable(environment);
    final String hash = schedSourceHash(toolDir);
    final SchedBuild build = await schedCompileKernel(
      toolDir: toolDir,
      stateDir: stateDir,
      dart: dart,
      hash: hash,
      log: log,
    );
    final (
      int child,
      SchedSpawnWay way,
    ) = await schedSpawnDetached(schedVmExecutable(dart), <String>[
      build.dill.path,
      ...schedServeArgs(
        stateDir: stateDir,
        hash: hash,
        resources: build.resources,
        environment: environment,
        heavyDir: heavyDir,
        idleExit: idleExit,
        private: private,
        released: released,
      ),
    ], workingDirectory: stateDir.absolute.path);
    log?.call('sched: started the scheduler (pid $child, ${way.name})');
    while (true) {
      final SchedEndpoint? ep = SchedEndpoint.read(stateDir);
      if (ep != null && isCurrent(ep) && await schedEndpointAnswers(ep)) {
        return ep;
      }
      // Another launcher's daemon the caller cannot use (an older
      // generation) came up meanwhile and holds daemon.lock: the one
      // started here gives up, so waiting out [timeout] would only stall
      // the caller (review of #4694). It retires that one and launches
      // again.
      if (ep != null &&
          ep.pid != child &&
          !isCurrent(ep) &&
          await schedEndpointAnswers(ep)) {
        throw StateError(
          'sched: a scheduler of generation ${ep.generation} (pid ${ep.pid}) '
          'came up meanwhile',
        );
      }
      if (sw.elapsed > timeout) {
        throw TimeoutException(
          'sched: the scheduler (pid $child) did not come up; see '
          '${stateDir.path}/daemon.log',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  } finally {
    lock!.closeSync();
  }
}
