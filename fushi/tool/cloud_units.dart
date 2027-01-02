// tests-for-changes: .github/actions/host-test-libs/*
// One Claude cloud machine running shards of the full unit-test suite, so that
// a full run needs neither this repository's hosted runners nor the owner's
// machines (docs/agent/cloud-units.md).
//
//   cd fushi
//   dart tool/cloud_units.dart --pr=5514 --lane=0/9
//   dart tool/cloud_units.dart --ref=develop --units=3,5
//   options: --repo=owner/name, --workdir=DIR (default
//   <checkout parent>/fushi-wt/cloud-<commit>)
//
// --lane=<k>/<m> is machine k of m started together: it runs every unit i with
// i % m == k, so the m machines cover the suite once. The commit is checked
// out beside this checkout and prepared as a hosted shard is (same patches,
// same lockfile), its native test libraries are built here, and each unit runs
// with the very command of main.yml's unit-tests job, partitioned by the
// checked-in timing table. The digest in the verdict names the partition:
// verdicts of one full run add up only when it is the same in all of them.
//
// It reports and nothing else. A Claude cloud session may not write commit
// statuses, so a green here does not make the hosted shard skip the unit and
// is not the `gate`.
//
// Whose code runs: a branch of the repository, or an open same-repository PR
// into develop by an author on the merge allowlist (or with the approval
// label), the rule of local_gate.dart and sched_auto_gate.dart. A fork's PR is
// refused whatever its labels say: the session can push to the repository.
//
// Exit code: 0 every unit green, 1 some unit red, 64 usage, 70 could not
// prepare, 77 not permitted.
import 'dart:convert';
import 'dart:io';

import 'test_flow/dist_plan.dart' show kDistChromeCandidates;
import 'test_flow/gh.dart';
import 'test_flow/merge_permission.dart';
import 'test_flow/step_processes.dart';
import 'test_flow/unit_status.dart';

const int _notPermitted = 77;
const int _cannotPrepare = 70;

const String kCloudUnitsRepo = 'hajisensai/Fushi';

Future<void> main(List<String> args) async {
  final CloudUnitsOptions o;
  try {
    o = CloudUnitsOptions.parse(args);
  } on FormatException catch (e) {
    stderr.writeln('cloud_units: ${e.message}\n$_usage');
    exit(64);
  }
  final Stopwatch wall = Stopwatch()..start();
  try {
    final CloudUnitsResult r = await _runUnits(o);
    stdout.writeln(
      'CLOUD UNITS VERDICT: ${r.summary} '
      '(${wall.elapsed.inMinutes}m${wall.elapsed.inSeconds % 60}s)',
    );
    exit(r.exitCode);
  } on _Stop catch (e) {
    stdout.writeln('CLOUD UNITS VERDICT: NOT RUN - ${e.message}');
    exit(e.exitCode);
  }
}

const String _usage =
    'usage: dart tool/cloud_units.dart --pr=<N>|--ref=<branch> '
    '--lane=<k>/<m>|--units=<i,j> [--repo=owner/name] [--workdir=DIR]';

typedef CloudUnitsResult = ({int exitCode, String summary});

class _Stop implements Exception {
  const _Stop(this.message, [this.exitCode = _cannotPrepare]);
  final String message;
  final int exitCode;
}

/// The command line: exactly one of [pr] and [ref], one of [units] and [lane].
class CloudUnitsOptions {
  const CloudUnitsOptions({
    this.pr,
    this.ref,
    this.units = const <int>[],
    this.lane,
    this.repo = kCloudUnitsRepo,
    this.workdir,
  });

  /// Throws [FormatException] for anything it does not take.
  factory CloudUnitsOptions.parse(List<String> args) {
    final Map<String, String> o = <String, String>{};
    for (final String a in args) {
      final RegExpMatch? m = RegExp(
        r'^--(pr|ref|units|lane|repo|workdir)=(.+)$',
      ).firstMatch(a);
      if (m == null) throw FormatException('unknown argument "$a"');
      if (o.containsKey(m[1])) throw FormatException('--${m[1]} given twice');
      o[m[1]!] = m[2]!;
    }
    String? field(String name, String pattern) {
      final String? v = o[name];
      if (v != null && !RegExp('^(?:$pattern)\$').hasMatch(v)) {
        throw FormatException('--$name=$v');
      }
      return v;
    }

    final String? pr = field('pr', r'[1-9]\d{0,8}');
    // A branch name; `git ls-remote` decides whether it is one.
    final String? ref = field('ref', r'[A-Za-z0-9][\w./-]*');
    final String? units = field('units', r'\d{1,3}(?:,\d{1,3})*');
    final List<int>? lane = field(
      'lane',
      r'\d{1,3}/\d{1,3}',
    )?.split('/').map(int.parse).toList();
    if ((pr == null) == (ref == null)) {
      throw const FormatException('one of --pr and --ref');
    }
    if ((units == null) == (lane == null)) {
      throw const FormatException('one of --units and --lane');
    }
    if (lane != null && lane[0] >= lane[1]) {
      throw FormatException('--lane=${o['lane']}');
    }
    return CloudUnitsOptions(
      pr: pr == null ? null : int.parse(pr),
      ref: ref,
      units: <int>[...?units?.split(',').map(int.parse)],
      lane: lane == null ? null : (index: lane[0], total: lane[1]),
      repo: field('repo', r'[\w.-]+/[\w.-]+') ?? kCloudUnitsRepo,
      workdir: o['workdir'],
    );
  }

  final int? pr;
  final String? ref;
  final List<int> units;
  final ({int index, int total})? lane;
  final String repo;
  final String? workdir;

  /// The units of a suite of [total] this machine runs. Throws
  /// [FormatException] when one does not exist.
  List<int> unitsOf(int total) {
    final ({int index, int total})? lane = this.lane;
    if (lane != null) {
      return <int>[for (int i = lane.index; i < total; i += lane.total) i];
    }
    if (units.any((int u) => u >= total)) {
      throw FormatException('--units outside 0..${total - 1}');
    }
    return units.toSet().toList();
  }
}

/// Why this PR's code may not run here, or null when it may. [pull] is the
/// REST pull request object; [allowlist] comes from the base branch.
String? cloudUnitsRefusal(
  Map<String, dynamic> pull, {
  required String repo,
  required List<String>? allowlist,
  String base = 'develop',
}) {
  Object? at(List<String> path) {
    Object? v = pull;
    for (final String k in path) {
      v = v is Map<String, dynamic> ? v[k] : null;
    }
    return v;
  }

  // Anything unreadable counts as a fork.
  final Object? head = at(<String>['head', 'repo', 'full_name']);
  if (head is! String || head.toLowerCase() != repo.toLowerCase()) {
    return 'the head branch is not in $repo';
  }
  if (at(<String>['state']) != 'open') return 'the PR is not open';
  if (at(<String>['base', 'ref']) != base) {
    return 'the PR does not target $base';
  }
  final Object? labels = pull['labels'];
  return mergeNotPermittedReason(
    author: '${at(<String>['user', 'login'])}',
    labels: <String>[
      if (labels is List)
        for (final Object? l in labels)
          if (l is Map<String, dynamic>) '${l['name']}',
    ],
    allowlist: allowlist,
  );
}

Future<String> _gh(List<String> args) async {
  final ProcessResult r = await runGh(args);
  if (r.exitCode != 0) {
    throw _Stop('gh ${args.take(2).join(' ')}: ${'${r.stderr}'.trim()}');
  }
  return '${r.stdout}';
}

/// Runs a step with its output going to this process's, and stops on a
/// non-zero exit.
Future<void> _step(
  String what,
  String executable,
  List<String> args, {
  required String cwd,
  Map<String, String>? env,
}) async {
  final Stopwatch t = Stopwatch()..start();
  final int code = await inStepProcesses(
    (StepProcesses steps) async => (await steps.start(
      executable,
      args,
      workingDirectory: cwd,
      environment: env,
      mode: ProcessStartMode.inheritStdio,
    )).exitCode,
  );
  stdout.writeln('  [prepare] $what: exit $code, ${t.elapsed.inSeconds} s');
  if (code != 0) throw _Stop('$what failed (exit $code)');
}

/// The variables of prepare.sh's env file.
Map<String, String> parseTestEnv(String text) => <String, String>{
  for (final String line in const LineSplitter().convert(text))
    if (line.indexOf('=') case final int eq when eq > 0)
      line.substring(0, eq): line.substring(eq + 1),
};

/// A commit checked out and prepared like a hosted shard.
class _Checkout {
  _Checkout(this.root, this.sdk);

  final String root;

  /// The checkout's own Flutter SDK entry.
  final String sdk;
  Map<String, String> env = const <String, String>{};

  String get app => '$root/fushi';
  String get dart => '$sdk/bin/dart';
}

Future<_Checkout> _checkOut(String root, String sha, String? workdir) async {
  final String where =
      workdir ??
      '${Directory(root).parent.path}/fushi-wt/cloud-'
          '${sha.substring(0, 12)}';
  if (!Directory(where).existsSync()) {
    await _step('fetch', 'bash', <String>[
      'tool/git_fetch_commit.sh',
      'origin',
      sha,
    ], cwd: root);
    await _step('checkout', 'git', <String>[
      'worktree',
      'add',
      '--quiet',
      '--detach',
      where,
      'FETCH_HEAD',
    ], cwd: root);
  }
  await _step('dependencies', 'bash', <String>[
    '$root/tool/cloud_units/prepare.sh',
    'deps',
    where,
  ], cwd: where);
  final String sdk = File(
    '$where/.dart_tool/fushi_flutter_root',
  ).readAsStringSync().trim();
  return _Checkout(where, sdk);
}

Future<void> _nativeLibs(String root, _Checkout c) async {
  await _step('native test libraries', 'bash', <String>[
    '$root/tool/cloud_units/prepare.sh',
    'libs',
    c.root,
  ], cwd: c.root);
  c.env = <String, String>{
    ...parseTestEnv(
      File('${c.root}/.codex-test/cloud-units/env').readAsStringSync(),
    ),
    'FLUTTER_ROOT': c.sdk,
    'PATH': '${c.sdk}/bin:${Platform.environment['PATH']}',
    // As on a hosted runner: no scheduler, no lease.
    'CI': 'true',
  };
}

/// The partition as the commit's own code computes it, like its hosted
/// shards do.
Future<({String digest, List<List<String>> shards})> _partition(
  _Checkout c,
  int total,
) async {
  final ProcessResult r = await Process.run(
    c.dart,
    <String>['tool/unit_status_ci.dart', 'partition', '--total=$total'],
    workingDirectory: c.app,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final String json = const LineSplitter()
      .convert('${r.stdout}')
      .lastWhere((String l) => l.startsWith('{'), orElse: () => '');
  if (r.exitCode != 0 || json.isEmpty) {
    throw _Stop('unit partition exit ${r.exitCode}: ${r.stderr}');
  }
  final Map<String, dynamic> p = jsonDecode(json) as Map<String, dynamic>;
  final List<List<String>> shards = <List<String>>[
    for (final Object? s in p['shards'] as List<dynamic>)
      (s as List<dynamic>).cast<String>(),
  ];
  if (shards.length != total) throw const _Stop('unit partition: wrong size');
  return (digest: p['digest'] as String, shards: shards);
}

/// Suites per test process, as on the hosted runners. A cloud machine has 16 GB
/// and no swap, and the test process grows with every suite: with 400, two of
/// the nine shards lost theirs with about 1 GB left (2026-12-23).
const int kCloudSuitesPerRun = 75;

/// The unit-tests job's test command (main.yml "Run unit tests"; the guard
/// test/tools/cloud_units_test.dart compares the two) without its
/// `--suite-timings` (the checked-in table is the default), and one batch at a
/// time: what the hosted job has in FUSHI_UNIT_TESTERS.
List<String> cloudUnitCommand({required int index, required int total}) =>
    <String>[
      'run',
      'tool/flutter_test_failures.dart',
      '--file-shard=$index/$total',
      '--exclude-tags',
      kUnitExcludeTags,
      '--experimental-faster-testing',
      '--concurrency=1',
      '--max-suites-per-run=$kCloudSuitesPerRun',
    ];

/// The commit to run: the head of [CloudUnitsOptions.pr] or of the branch
/// [CloudUnitsOptions.ref].
Future<String> _commit(CloudUnitsOptions o, String root) async {
  final String? ref = o.ref;
  if (ref != null) {
    final ProcessResult r = await Process.run(
      'git',
      <String>['ls-remote', '--exit-code', 'origin', 'refs/heads/$ref'],
      workingDirectory: root,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final String sha = '${r.stdout}'.split(RegExp(r'\s')).first;
    if (r.exitCode != 0 || !RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) {
      throw _Stop('no branch $ref in ${o.repo}');
    }
    return sha;
  }
  final Map<String, dynamic> pull =
      jsonDecode(await _gh(<String>['api', 'repos/${o.repo}/pulls/${o.pr}']))
          as Map<String, dynamic>;
  final String allowlist = await _gh(<String>[
    'api',
    '-H',
    'Accept: application/vnd.github.raw',
    'repos/${o.repo}/contents/$kMergeAllowlistWorkflow?ref=develop',
  ]);
  final String? refused = cloudUnitsRefusal(
    pull,
    repo: o.repo,
    allowlist: parseMergeAllowlist(allowlist),
  );
  if (refused != null) throw _Stop('PR #${o.pr}: $refused', _notPermitted);
  return (pull['head'] as Map<String, dynamic>)['sha'] as String;
}

Future<CloudUnitsResult> _runUnits(CloudUnitsOptions o) async {
  final String root = File(
    Platform.script.toFilePath(),
  ).parent.parent.parent.path;
  final String sha = await _commit(o, root);
  final _Checkout c = await _checkOut(root, sha, o.workdir);
  final int? total = parseUnitShardCount(
    File('${c.root}/.github/workflows/main.yml').readAsStringSync(),
  );
  if (total == null) throw const _Stop('no unit-tests matrix in main.yml');
  final List<int> units;
  try {
    units = o.unitsOf(total);
  } on FormatException catch (e) {
    throw _Stop(e.message, 64);
  }
  if (units.isEmpty) return (exitCode: 0, summary: 'no unit for this lane');
  await _nativeLibs(root, c);
  final ({String digest, List<List<String>> shards}) p = await _partition(
    c,
    total,
  );
  final List<int> red = <int>[];
  for (final int i in units) {
    stdout.writeln('  [unit $i/$total] ${p.shards[i].length} suites');
    final Stopwatch t = Stopwatch()..start();
    // The tool prints its own verdict and the failures.
    final int code = await inStepProcesses(
      (StepProcesses steps) async => (await steps.start(
        c.dart,
        cloudUnitCommand(index: i, total: total),
        workingDirectory: c.app,
        environment: c.env,
        mode: ProcessStartMode.inheritStdio,
      )).exitCode,
    );
    stdout.writeln(
      '  [unit $i/$total] exit $code in '
      '${t.elapsed.inMinutes}m${t.elapsed.inSeconds % 60}s',
    );
    if (code != 0) red.add(i);
  }
  final List<int> green = <int>[
    for (final int i in units)
      if (!red.contains(i)) i,
  ];
  // They fail on purpose where there is none (test/helpers/node_runtime.dart).
  final bool chrome = <String>[
    ?Platform.environment['CHROME_PATH'],
    ...kDistChromeCandidates,
  ].any((String p) => File(p).existsSync());
  return (
    exitCode: red.isEmpty ? 0 : 1,
    summary:
        '$sha digest ${p.digest}: green ${_list(green)}; red ${_list(red)}; '
        'of $total units${chrome ? '' : '; no Chrome here, the suites that '
                  'drive one are red'}',
  );
}

String _list(List<int> units) => units.isEmpty ? '-' : units.join(',');
