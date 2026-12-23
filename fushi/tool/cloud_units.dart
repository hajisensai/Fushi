// tests-for-changes: .github/actions/host-test-libs/*
// One Claude cloud machine taking queued units of a pull request's full
// unit-test suite (test_flow/cloud_units.dart has the design,
// docs/agent/cloud-units.md the setup).
//
//   cd fushi
//   dart tool/cloud_units.dart --pr=5514 --lane=0/3
//   options: --repo=owner/name, --workdir=DIR (default
//   <checkout parent>/fushi-wt/cloud-<sha>), --wait-min=N (how long to wait for
//   the shards to appear, default 20)
//   dart tool/cloud_units.dart --measure --ref=<commit> --units=3,5
//   run those units with the checked-in timing table and native libraries built
//   here, read and write nothing on GitHub: how long this machine takes.
//
// For the PR's head commit: read which unit shards the hosted run still has
// queued, check the commit out beside this checkout and prepare it as a hosted
// shard is prepared (same patches, same lockfile, the native test libraries
// the same run built), then run one unit after another with the very command
// of main.yml's unit-tests job. A unit that is wholly green gets its
// `unit-tests/<i>-of-<n>` success status and the hosted shard skips it. A red
// one is left to the hosted shard and never written down. The unit is dropped
// when the hosted shard starts its tests or the PR gets a new head.
//
// Whose code runs: an open same-repository PR into develop by an author on the
// merge allowlist (or with the approval label), the rule of local_gate.dart
// and sched_auto_gate.dart. A fork's PR is refused whatever its labels say:
// this session can push to the repository.
//
// Exit code: 0 done (nothing to do included), 1 some unit was red here,
// 64 usage, 70 could not prepare, 77 not permitted.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'test_flow/cloud_units.dart';
import 'test_flow/gh.dart';
import 'test_flow/hosted_units.dart';
import 'test_flow/merge_permission.dart';
import 'test_flow/suite_load_stall.dart' show killProcessTree;
import 'test_flow/unit_status.dart';

const int _notPermitted = 77;
const int _cannotPrepare = 70;

/// The artifact the hosted run's host-test-libs job shares with its shards
/// (main.yml); a split build adds a second one with this suffix.
const String kHostLibsArtifact = 'host-test-libs-linux-x64';
const String kHostLibsSplitSuffix = '-audit-cpp';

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
    final CloudUnitsResult r = o.measure ? await _measure(o) : await _help(o);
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
    'usage: dart tool/cloud_units.dart --pr=<N> --lane=<k>/<m> '
    '[--repo=owner/name] [--workdir=DIR] [--wait-min=N]\n'
    '       dart tool/cloud_units.dart --measure --ref=<commit> --units=<i,j> '
    '[--workdir=DIR]';

typedef CloudUnitsResult = ({int exitCode, String summary});

class _Stop implements Exception {
  const _Stop(this.message, [this.exitCode = _cannotPrepare]);
  final String message;
  final int exitCode;
}

/// The command line.
class CloudUnitsOptions {
  const CloudUnitsOptions({
    this.pr,
    this.lane = const CloudLane(0, 1),
    this.repo = kLocalGateDefaultRepo,
    this.workdir,
    this.waitMax = const Duration(minutes: 20),
    this.measure = false,
    this.ref,
    this.units = const <int>[],
  });

  /// Throws [FormatException] for anything it does not take.
  factory CloudUnitsOptions.parse(List<String> args) {
    final Map<String, String> o = <String, String>{};
    bool measure = false;
    for (final String a in args) {
      if (a == '--measure') {
        measure = true;
        continue;
      }
      final RegExpMatch? m = RegExp(
        r'^--(pr|lane|repo|workdir|wait-min|ref|units)=(.+)$',
      ).firstMatch(a);
      if (m == null) throw FormatException('unknown argument "$a"');
      if (o.containsKey(m[1])) throw FormatException('--${m[1]} given twice');
      o[m[1]!] = m[2]!;
    }
    int? number(String name) {
      final String? v = o[name];
      if (v == null) return null;
      final int? n = RegExp(r'^\d{1,9}$').hasMatch(v) ? int.parse(v) : null;
      if (n == null || n < 1) throw FormatException('--$name=$v');
      return n;
    }

    final String repo = o['repo'] ?? kLocalGateDefaultRepo;
    if (!RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(repo)) {
      throw FormatException('--repo=$repo');
    }
    final CloudLane? lane = CloudLane.tryParse(o['lane'] ?? '0/1');
    if (lane == null) throw FormatException('--lane=${o['lane']}');
    final int? pr = number('pr');
    final List<int> units = <int>[
      for (final String u in (o['units'] ?? '').split(','))
        if (u.isNotEmpty)
          int.tryParse(u) ?? (throw FormatException('--units=${o['units']}')),
    ];
    if (measure) {
      if (pr != null || o['ref'] == null || units.isEmpty) {
        throw const FormatException('--measure takes --ref and --units');
      }
    } else if (pr == null || o['ref'] != null || units.isNotEmpty) {
      throw const FormatException('--pr is required');
    }
    return CloudUnitsOptions(
      pr: pr,
      lane: lane,
      repo: repo,
      workdir: o['workdir'],
      waitMax: Duration(minutes: number('wait-min') ?? 20),
      measure: measure,
      ref: o['ref'],
      units: units,
    );
  }

  final int? pr;
  final CloudLane lane;
  final String repo;
  final String? workdir;
  final Duration waitMax;
  final bool measure;
  final String? ref;
  final List<int> units;
}

/// Why this PR's code may not run here, or null when it may. [pull] is the
/// REST pull request object; [allowlist] comes from the base branch.
String? cloudUnitsRefusal(
  Map<String, dynamic> pull, {
  required String repo,
  required List<String>? allowlist,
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
  if (at(<String>['base', 'ref']) != 'develop') {
    return 'the PR does not target develop';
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

/// The numbers of the artifacts of [names] in a run's artifact list
/// (`.artifacts[]` objects), newest first per name, or null when [names].first
/// is not there.
List<int>? hostLibsArtifacts(List<Map<String, dynamic>> artifacts) {
  int? newest(String name) {
    int? best;
    for (final Map<String, dynamic> a in artifacts) {
      final Object? id = a['id'];
      if (a['name'] != name || a['expired'] == true || id is! int) continue;
      if (best == null || id > best) best = id;
    }
    return best;
  }

  final int? whole = newest(kHostLibsArtifact);
  if (whole == null) return null;
  final int? split = newest('$kHostLibsArtifact$kHostLibsSplitSuffix');
  return <int>[?split, whole];
}

Future<String> _gh(List<String> args) async {
  final ProcessResult r = await runGh(args);
  if (r.exitCode != 0) {
    throw _Stop('gh ${args.take(2).join(' ')}: ${'${r.stderr}'.trim()}');
  }
  return '${r.stdout}';
}

Future<void> _download(String endpoint, File out) async {
  out.parent.createSync(recursive: true);
  final IOSink sink = out.openWrite();
  final Process p = await Process.start('gh', <String>['api', endpoint]);
  final Future<String> err = p.stderr.transform(utf8.decoder).join();
  await p.stdout.pipe(sink);
  if (await p.exitCode != 0) {
    throw _Stop('gh api $endpoint: ${(await err).trim()}');
  }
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
  final Process p = await Process.start(
    executable,
    args,
    workingDirectory: cwd,
    environment: env,
    mode: ProcessStartMode.inheritStdio,
  );
  final int code = await p.exitCode;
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

String _toolRoot() =>
    File(Platform.script.toFilePath()).parent.parent.parent.path;

Future<_Checkout> _checkOut(String root, String ref, String? workdir) async {
  final String where =
      workdir ??
      '${Directory(root).parent.path}/fushi-wt/cloud-'
          '${ref.replaceAll(RegExp('[^0-9A-Za-z]'), '-')}';
  if (!Directory(where).existsSync()) {
    await _step('fetch', 'git', <String>[
      'fetch',
      '--quiet',
      '--depth=1',
      'origin',
      ref,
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

Future<void> _nativeLibs(String root, _Checkout c, {bool build = false}) async {
  await _step('native test libraries', 'bash', <String>[
    '$root/tool/cloud_units/prepare.sh',
    'libs',
    c.root,
    if (build) '--build',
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
  String? timings,
) async {
  final ProcessResult r = await Process.run(
    c.dart,
    <String>[
      'tool/unit_status_ci.dart',
      'partition',
      '--total=$total',
      if (timings != null) '--suite-timings=$timings',
    ],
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

/// The unit-tests job's test command (main.yml "Run unit tests"; the guard
/// test/tools/cloud_units_test.dart compares the two).
List<String> cloudUnitCommand({
  required int index,
  required int total,
  required String? timings,
}) => <String>[
  'run',
  'tool/flutter_test_failures.dart',
  '--file-shard=$index/$total',
  '--exclude-tags',
  kUnitExcludeTags,
  '--experimental-faster-testing',
  '--concurrency=1',
  '--max-suites-per-run=400',
  if (timings != null) '--suite-timings=$timings',
];

enum _UnitEnd { green, red, dropped }

/// Runs unit [index]; [drop] is asked every minute whether to let go of it.
Future<_UnitEnd> _runUnit(
  _Checkout c, {
  required int index,
  required int total,
  required String? timings,
  Future<String?> Function()? drop,
}) async {
  final Stopwatch t = Stopwatch()..start();
  final Process p = await Process.start(
    c.dart,
    cloudUnitCommand(index: index, total: total, timings: timings),
    workingDirectory: c.app,
    environment: c.env,
  );
  // The tool's own verdict and summary; the events are in flutter_test.jsonl.
  final Future<void> out = p.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach((String l) => stdout.writeln('    $l'));
  final Future<void> err = p.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .forEach((String l) => stdout.writeln('    $l'));
  String? dropped;
  bool asking = false;
  final Timer? watch = drop == null
      ? null
      : Timer.periodic(const Duration(minutes: 1), (Timer timer) async {
          if (asking) return;
          asking = true;
          try {
            final String? why = await drop();
            if (why != null && timer.isActive) {
              dropped = why;
              timer.cancel();
              killProcessTree(p.pid);
            }
          } on Exception {
            // An unanswered question is no reason to stop; ask again.
          } finally {
            asking = false;
          }
        });
  final int code = await p.exitCode;
  watch?.cancel();
  await Future.wait(<Future<void>>[out, err]);
  final String took = '${t.elapsed.inMinutes}m${t.elapsed.inSeconds % 60}s';
  if (dropped != null) {
    stdout.writeln('  [unit $index/$total] dropped after $took: $dropped');
    return _UnitEnd.dropped;
  }
  stdout.writeln('  [unit $index/$total] exit $code in $took');
  return code == 0 ? _UnitEnd.green : _UnitEnd.red;
}

Future<CloudUnitsResult> _measure(CloudUnitsOptions o) async {
  final String root = _toolRoot();
  final _Checkout c = await _checkOut(root, o.ref!, o.workdir);
  await _nativeLibs(root, c, build: true);
  final int? total = parseUnitShardCount(
    File('${c.root}/.github/workflows/main.yml').readAsStringSync(),
  );
  if (total == null) throw const _Stop('no unit-tests matrix in main.yml');
  if (o.units.any((int u) => u < 0 || u >= total)) {
    throw _Stop('--units outside 0..${total - 1}', 64);
  }
  final ({String digest, List<List<String>> shards}) p = await _partition(
    c,
    total,
    null,
  );
  final List<int> red = <int>[];
  for (final int i in o.units) {
    stdout.writeln('  [unit $i/$total] ${p.shards[i].length} suites');
    final _UnitEnd end = await _runUnit(
      c,
      index: i,
      total: total,
      timings: null,
    );
    if (end != _UnitEnd.green) red.add(i);
  }
  return (
    exitCode: red.isEmpty ? 0 : 1,
    summary:
        'measured units ${o.units.join(',')}, digest ${p.digest}, '
        '${red.isEmpty ? 'all green' : 'red: ${red.join(',')}'}; nothing posted',
  );
}

const CloudUnitsResult _nothingQueued = (
  exitCode: 0,
  summary: 'nothing queued, no units taken',
);

Future<CloudUnitsResult> _help(CloudUnitsOptions o) async {
  final String root = _toolRoot();
  final int pr = o.pr!;

  // ---- may this code run here ---------------------------------------------
  final Map<String, dynamic> pull =
      jsonDecode(await _gh(<String>['api', 'repos/${o.repo}/pulls/$pr']))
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
  if (refused != null) throw _Stop('PR #$pr: $refused', _notPermitted);
  final String sha = (pull['head'] as Map<String, dynamic>)['sha'] as String;
  final String workflow = await _gh(<String>[
    'api',
    '-H',
    'Accept: application/vnd.github.raw',
    'repos/${o.repo}/contents/.github/workflows/main.yml?ref=$sha',
  ]);
  final int? total = parseUnitShardCount(workflow);
  if (total == null) throw const _Stop('the commit has no unit-tests matrix');
  stdout.writeln('CLOUD UNITS: PR #$pr at $sha, $total units, lane ${o.lane}');

  // ---- wait for the shards to exist ---------------------------------------
  final Stopwatch waited = Stopwatch()..start();
  while (true) {
    final List<Map<String, dynamic>>? checks = await hostedChecks(o.repo, sha);
    if (checks == null) throw const _Stop('cannot list the hosted checks');
    final CloudPhase phase = cloudPhase(
      checks,
      sha,
      queued: queuedHostedUnits(checks, sha, total),
    );
    if (phase == CloudPhase.done) return _nothingQueued;
    if (phase == CloudPhase.claim) break;
    if (waited.elapsed >= o.waitMax) {
      return (exitCode: 0, summary: 'the unit shards did not appear in time');
    }
    await Future<void>.delayed(const Duration(seconds: 30));
  }

  // ---- the hosted run: its timing table, its native libraries -------------
  final HostedUnitPlan? plan = queuedUnitPlan(
    (await hostedChecks(o.repo, sha)) ?? const <Map<String, dynamic>>[],
    o.repo,
    sha,
    total,
  );
  if (plan == null) return _nothingQueued;
  final String? table = await hostedPlanTable(o.repo, sha, plan);
  if (table == null) {
    throw _Stop('cannot read the timing table of run ${plan.run}');
  }
  final List<int>? libs = hostLibsArtifacts(<Map<String, dynamic>>[
    for (final Object? a
        in jsonDecode(
              await _gh(<String>[
                'api',
                'repos/${o.repo}/actions/runs/${plan.run}/artifacts?per_page=100',
                '--jq',
                '.artifacts',
              ]),
            )
            as List<dynamic>)
      if (a is Map<String, dynamic>) a,
  ]);
  if (libs == null) {
    throw _Stop('run ${plan.run} shares no $kHostLibsArtifact');
  }
  final Directory files = Directory.systemTemp.createTempSync('cloud-units-');
  // Before the checkout: a network that does not let these through should
  // cost seconds, not minutes.
  for (final int id in libs) {
    await _download(
      'repos/${o.repo}/actions/artifacts/$id/zip',
      File('${files.path}/$id.zip'),
    );
  }
  final String timings = '${files.path}/suite_timings.json';
  await _step(
    'timing table $table',
    'bash',
    <String>[
      'tool/test_flow/suite_timings_ci.sh',
      'fetch',
      tableArtifactId(table)!,
      timings,
    ],
    cwd: '$root/fushi',
    env: <String, String>{'GITHUB_REPOSITORY': o.repo},
  );

  final _Checkout c = await _checkOut(root, sha, o.workdir);
  for (final int id in libs) {
    await _step('unpack', 'unzip', <String>[
      '-q',
      '-o',
      '${files.path}/$id.zip',
      '-d',
      c.root,
    ], cwd: c.root);
  }
  await _nativeLibs(root, c);
  final ({String digest, List<List<String>> shards}) p = await _partition(
    c,
    total,
    timings,
  );
  stdout.writeln('  table $table, digest ${p.digest}');

  // ---- claim, run, post ---------------------------------------------------
  final UnitHeadCheck head = UnitHeadCheck(
    sha,
    () async => (await _gh(<String>[
      'api',
      'repos/${o.repo}/pulls/$pr',
      '--jq',
      '.head.sha',
    ])).trim(),
  );
  final LocalUnitQueue queue = LocalUnitQueue(
    total: total,
    digest: p.digest,
    queuedOnly: true,
    order: (int total, Set<int> _) => cloudClaimOrder(total, o.lane),
    readStatuses: () async =>
        parseStatusLines(await _gh(statusListCommand(repo: o.repo, sha: sha))),
    readPlacement: () async {
      final List<Map<String, dynamic>>? checks = await hostedChecks(
        o.repo,
        sha,
      );
      if (checks == null) throw const _Stop('cannot list the hosted checks');
      return (
        running: hostedRunningUnits(checks, total),
        queued: queuedUnitPlan(checks, o.repo, sha, total) == plan
            ? queuedHostedUnits(checks, sha, total)
            : <int>{},
      );
    },
  );
  final Map<_UnitEnd, List<int>> ended = <_UnitEnd, List<int>>{
    for (final _UnitEnd e in _UnitEnd.values) e: <int>[],
  };
  while (!await head.moved()) {
    final ({int index, bool hosted})? claim = await queue.claim();
    if (claim == null) break;
    final int i = claim.index;
    stdout.writeln('  [unit $i/$total] ${p.shards[i].length} suites');
    final _UnitEnd end = await _runUnit(
      c,
      index: i,
      total: total,
      timings: timings,
      drop: () async {
        if (await head.moved()) return 'the PR has a new head';
        if (await queue.confirmed(i)) return 'green elsewhere';
        return await hostedTestsStarted(
              repo: o.repo,
              sha: sha,
              plan: plan,
              index: i,
              total: total,
            )
            ? 'the hosted shard is running these tests'
            : null;
      },
    );
    ended[end]!.add(i);
    if (end != _UnitEnd.green) continue;
    await _gh(
      unitStatusCommand(
        repo: o.repo,
        sha: sha,
        index: i,
        total: total,
        description: unitDescription(
          digest: p.digest,
          table: table,
          by: 'cloud',
          detail: '${p.shards[i].length} suites green',
        ),
      ),
    );
    stdout.writeln('  ${unitContext(i, total)}: success (${p.digest})');
  }
  String list(_UnitEnd e) => ended[e]!.isEmpty ? '-' : ended[e]!.join(',');
  return (
    exitCode: ended[_UnitEnd.red]!.isEmpty ? 0 : 1,
    summary:
        'green ${list(_UnitEnd.green)}; red here, left to the hosted shard '
        '${list(_UnitEnd.red)}; dropped ${list(_UnitEnd.dropped)}',
  );
}
