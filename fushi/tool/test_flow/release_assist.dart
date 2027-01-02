/// Shards of the full suite release.yml runs on develop, run on our own
/// machines before GitHub has one for them: `local_gate.dart --assist-release`,
/// started by the shared scheduler (sched/sched_auto_gate.dart). A shard whose
/// raw logs show it green (cloud_credit.dart provenGreen) is signed by
/// tool/release_shard_sign.mjs, and release.yml leaves out what it can verify.
/// Everything else says nothing: GitHub runs it. docs/agent/ci.md
/// 「发包全量的签名分片」.
///
/// Off unless the public key in develop is the one of this machine's key.
library;

import 'dart:convert';
import 'dart:io';

import '../sched/sched_remote_cloud.dart'
    show SchedCloudSigned, schedCloudSigned, schedCloudSignedNow;
import '../sched/sched_worker_config.dart';
import 'cloud_credit.dart' show provenGreen;
import 'dist_plan.dart' show DistPlatform;
import 'gh.dart';
import 'unit_status.dart' show CommitStatus;

typedef ReleaseGh = Future<ProcessResult> Function(List<String> args);

const String kReleaseKeyPath = 'tool/release_shard_key.pub';
const String kReleaseSigner = 'tool/release_shard_sign.mjs';

/// The job that decides which shards are left: a signature it does not find
/// when it runs is of no use any more.
const String kReleasePickJob = 'suite-timings-pick';

/// The full run of a develop commit.
typedef ReleaseRun = ({int id, String sha});

/// The machines whose green a release may rest on, by the workers config
/// [config]: the owner's own Linux ones, reached by ssh from here, and the
/// cloud ones whose mailbox is only theirs (sched_remote_cloud.dart
/// schedCloudSigned). None when the config cannot be read.
Set<String> releaseNodes(String? config) =>
    _withOwn(config, schedCloudSigned(config)).nodes;

/// [releaseNodes], with the mailboxes looked at now (schedCloudSignedNow).
/// Asked before a shard is begun and again before it is signed.
Future<SchedCloudSigned> releaseNodesNow(String? config) async =>
    _withOwn(config, await schedCloudSignedNow(config));

SchedCloudSigned _withOwn(String? config, SchedCloudSigned cloud) {
  const Set<String> none = <String>{};
  if (config == null) return (nodes: none, refused: cloud.refused);
  try {
    return (
      nodes: <String>{
        for (final DistWorkerConfig w in readDistWorkers(
          File(config).readAsStringSync(),
        ))
          if (w.kind == DistWorkerKind.sshTrusted &&
              w.platform == DistPlatform.linux)
            w.name,
        ...cloud.nodes,
      },
      refused: cloud.refused,
    );
  } on DistConfigError {
    return (nodes: none, refused: cloud.refused);
  } on FormatException {
    return (nodes: none, refused: cloud.refused);
  } on FileSystemException {
    return (nodes: none, refused: cloud.refused);
  }
}

/// What the signer is told of the green dist_test run of [sha] in [dir], or
/// null and why it is not to be signed. [now] ([releaseNodesNow]) is asked
/// here, after the run: a session that came to a mailbox meanwhile may have
/// written what this machine took for the logs of a cloud one. What the
/// owner's own machines ran does not depend on it.
Future<(Map<String, Object?>?, String)> releaseEvidence(
  Directory dir, {
  required String sha,
  required int exitCode,
  required Set<String> nodes,
  required Future<SchedCloudSigned> Function() now,
  required Map<String, Set<String>>? skippedByHosted,
}) async {
  final SchedCloudSigned still = await now();
  final ({Set<String> passed, int ran, List<String> why}) proof = provenGreen(
    dir,
    nodes: nodes.intersection(still.nodes),
    skippedByHosted: skippedByHosted,
  );
  if (proof.why.isNotEmpty) {
    return (null, <String>[?still.refused, ...proof.why.take(5)].join('; '));
  }
  return (
    <String, Object?>{
      'commit': ranCommit(dir, sha) ? sha : 'another tree',
      'exitCode': exitCode,
      'ran': proof.ran,
      'passed': proof.passed.toList()..sort(),
    },
    '',
  );
}

/// Whether shards signed by this machine count: [ref] of [root] has a public
/// key and this machine has its private half. [signer]: the script of our own
/// checkout, never one of a commit under test.
Future<bool> releaseSigningOn(
  String root,
  String ref, {
  required String signer,
  Map<String, String>? environment,
}) async {
  try {
    final ProcessResult key = await Process.run(
      'git',
      <String>['show', '$ref:$kReleaseKeyPath'],
      workingDirectory: root,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (key.exitCode != 0) return false;
    final ProcessResult r = await Process.run('node', <String>[
      signer,
      'ready',
      '--public-line=${'${key.stdout}'.trim()}',
    ], environment: environment);
    return r.exitCode == 0 && '${r.stdout}'.trim() == 'ready';
  } on ProcessException {
    return false;
  }
}

/// The newest push run of release.yml on [base] when its matrix is not decided
/// yet; null when it is, or when GitHub does not say. An older one is never
/// looked at: the newest replaces what waits before it.
Future<ReleaseRun?> waitingReleaseRun(
  String repo,
  String base, {
  ReleaseGh gh = runGh,
}) async {
  final Object? answer = await _json(gh, <String>[
    'api',
    'repos/$repo/actions/workflows/release.yml/runs'
        '?event=push&branch=$base&per_page=1',
  ]);
  if (answer case {'workflow_runs': [final Map<String, Object?> run]}) {
    final Object? id = run['id'];
    final Object? sha = run['head_sha'];
    if (id is! int ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{40}$').hasMatch(sha) ||
        run['event'] != 'push' ||
        run['head_branch'] != base) {
      return null;
    }
    final ReleaseRun found = (id: id, sha: sha);
    return await releaseRunWaits(repo, found, gh: gh) == true ? found : null;
  }
  return null;
}

/// Whether a shard of [run] signed now would still be left out; null when
/// GitHub does not say.
Future<bool?> releaseRunWaits(
  String repo,
  ReleaseRun run, {
  ReleaseGh gh = runGh,
}) async {
  final Object? now = await _json(gh, <String>[
    'api',
    'repos/$repo/actions/runs/${run.id}',
  ]);
  if (now is! Map<String, Object?> || now['head_sha'] != run.sha) return null;
  if (now['status'] == 'completed') return false;
  final Object? answer = await _json(gh, <String>[
    'api',
    'repos/$repo/actions/runs/${run.id}/jobs?filter=latest&per_page=100',
  ]);
  if (answer is! Map<String, Object?> || answer['jobs'] is! List<Object?>) {
    return null;
  }
  final List<Object?> jobs = answer['jobs']! as List<Object?>;
  // Behind another run of its concurrency group it has none yet.
  if (jobs.isEmpty) return now['status'] != 'in_progress' ? true : null;
  for (final Object? job in jobs) {
    if (job is Map<String, Object?> && job['name'] == kReleasePickJob) {
      return const <String>{
        'queued',
        'waiting',
        'pending',
        'requested',
      }.contains(job['status']);
    }
  }
  return null;
}

Future<Object?> _json(ReleaseGh gh, List<String> args) async {
  try {
    final ProcessResult r = await gh(args);
    return r.exitCode == 0 ? jsonDecode('${r.stdout}') : null;
  } on FormatException {
    return null;
  } on ProcessException {
    return null;
  }
}

/// How many shards release.yml verifies ([workflow], its text); null: this
/// commit does not verify any.
int? releaseShardCount(String workflow) {
  final RegExpMatch? m = RegExp(
    r'release_shard_sign\.mjs verify --total=(\d{1,3})\b',
  ).firstMatch(workflow);
  return m == null ? null : int.parse(m[1]!);
}

/// The shards of [total] that have a signature for [table] already.
Set<int> signedShards(List<CommitStatus> statuses, int total, String table) =>
    <int>{
      for (int i = 0; i < total; i++)
        if (statuses.any(
          (CommitStatus s) =>
              s.context == 'release-shards/$i-of-$total' &&
              s.state == 'success' &&
              s.description.startsWith('v1 table=$table '),
        ))
          i,
    };

/// Whether the run in [dir] took the very commit [sha], nothing edited: what
/// dist_test itself noted of the snapshot it sent out.
bool ranCommit(Directory dir, String sha) {
  final File log = File('${dir.path}/run.log');
  if (!log.existsSync()) return false;
  final List<String> snapshots = log
      .readAsLinesSync()
      .where((String l) => RegExp(r'^snapshot [0-9a-f]{12} \(').hasMatch(l))
      .toList();
  return snapshots.isNotEmpty &&
      snapshots.every(
        (String l) => l.startsWith('snapshot ${sha.substring(0, 12)} (= HEAD)'),
      );
}

/// Runs and signs what is [left] of the shards, the highest first, [width] at
/// once, for as long as the run [waits]. [run]: the evidence the signer asks
/// for, or null and why not. [sign] posts the signed status, or says why not.
Future<({List<int> signed, Map<int, String> not})> signReleaseShards({
  required Set<int> left,
  required int width,
  required Future<bool?> Function() waits,
  required Future<(Map<String, Object?>?, String)> Function(int shard) run,
  required Future<String?> Function(int shard, Map<String, Object?> evidence)
  sign,
}) async {
  final List<int> open = left.toList()..sort((int a, int b) => b.compareTo(a));
  final List<int> signed = <int>[];
  final Map<int, String> not = <int, String>{};
  Future<void> worker() async {
    while (open.isNotEmpty) {
      // Not known: nothing new is begun.
      if (await waits() != true || open.isEmpty) return;
      final int shard = open.removeAt(0);
      final (Map<String, Object?>? evidence, String why) = await run(shard);
      final String? failed = evidence == null
          ? why
          : await sign(shard, evidence);
      if (failed == null) {
        signed.add(shard);
      } else {
        not[shard] = failed;
      }
    }
  }

  await Future.wait(<Future<void>>[for (int i = 0; i < width; i++) worker()]);
  return (signed: signed..sort(), not: not);
}
