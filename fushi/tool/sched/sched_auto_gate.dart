// The shared scheduler daemon claims pull requests for the local merge gate
// by itself (2026-12-14). Until then a local gate ran only when a person or
// a merge session typed `dart tool/local_gate.dart --pr=N`; with nobody
// typing, every check of a pull request -- the whole unit-test suite of an
// integration PR included -- fell to the hosted runners (#5202).
//
// What it does: every [AutoGateConfig.pollEvery] the machine's shared daemon
// (never a private one, sched_launch.dart schedScope) lists the open pull
// requests with `gh`, and for each head commit that qualifies starts
// `dart tool/local_gate.dart --pr=<N>` in the configured checkout. The gate
// itself is not reimplemented here: what runs, how it is judged, what is
// posted and who may be merged stay local_gate.dart's; this file only
// decides *whether to start one* ([autoGatePlan], a pure function) and keeps
// the child processes.
//
// Which heads are claimed -- every condition must hold ([autoGateSkipReason]):
//  - the head branch is in this repository. **A fork's pull request is never
//    started from here**, whatever its author or labels: the repository is
//    public and a gate run executes the head's code on this machine and on
//    the worker nodes. A person with push rights may still gate an approved
//    fork PR by hand (docs/agent/rules-detail.md "外部 fork PR"); a daemon
//    acting on a label alone may not. Anything unreadable about a PR counts
//    as a fork (test/tools/sched_auto_gate_fork_guard_test.dart);
//  - it targets [AutoGateConfig.base] (develop: the only branch whose ruleset
//    asks for `gate`; a stacked PR is gated through the one on top);
//  - it is not a draft (assistance takes one: the hosted shards of a draft
//    queue like any other's, and nothing it posts lets a draft merge);
//  - its author is on the merge allowlist or it carries `merge-approved`
//    (test_flow/merge_permission.dart, the rule local_gate.dart applies
//    again when it runs);
//  - the head has no `gate` = success yet;
//  - no local gate run of that head is going or concluded: its lock
//    (test_flow/local_gate_lock.dart) is not held, the gate's records
//    directory (local_gate_reuse.dart writeGateRecord, one `<sha>.json` per
//    gated commit, green or red) holds no conclusion about it -- a whole
//    run judged by the gate code this checkout would run
//    (local_gate_conclusion.dart readGateConclusion; an `--only` run's
//    record, or one of other gate code, concludes nothing about `gate`) --
//    and the
//    claim ledger beside them ([AutoGateLedger]) does not say it was claimed
//    to a conclusion before. So a head that came out red is not run again
//    by itself -- a red is answered by a push (a new head) or by a person
//    running the gate.
//
// Priority: an `integ/*` head runs as the merge gate does (SchedPriority
// .gate) -- it is what develop waits for. Any other PR runs with
// [kLocalGatePriorityEnv]=normal, so its jobs queue with the dev sessions'
// jobs in the one fair order, and it is started only while the scheduler has
// nothing queued and a free slot ([SchedAutoGate.idleCapacity]), one such
// run at a time: an idle machine picks PRs up, a busy one is left alone.
// The standing rule that a dev session does not run a full analyze before it
// opens a PR (rules-detail.md "全量 analyze 只在合并时跑") is about the session
// spending its own time and this machine's slots while it works; this is
// the scheduler using slots nobody asked for.
//
// A new push to a PR ends the automatic run of its old head (the whole
// process tree), and so does the PR being closed or the feature being
// switched off. A daemon that retires for a newer one
// ([SchedAutoGate.retire]) starts nothing more but lets its runs finish --
// an integration gate can take over an hour, and the successor leaves a
// head whose lock is held alone -- still ending one on a new push, the PR
// closing or the switch going off; it exits when they are done. A daemon
// that shuts down ends the runs it started; the heads are claimed again by
// the next daemon (a start without a conclusion may be repeated once,
// [kAutoGateMaxStarts]).
//
// A run's environment is the one the daemon was started with, not the one
// it runs under (the daemon adds FUSHI_HEAVY_DIR to its own, SchedDaemon
// .env, which forces the shared scheduler scope): the gate's dist_test runs then choose their
// scheduler by the gated commit's own tools (sched_launch.dart schedScope),
// so a PR whose scheduler is unreleased gets a private daemon and cannot
// retire the machine's shared one ([autoGateEnvironment]).
//
// A run's output goes to a capped log (test_flow/bounded_log.dart
// BoundedLogLines): the newer half is kept past the cap.
//
// GitHub out of reach (or gh missing / signed out): one log line when it
// starts and one when it ends, polls backed off up to
// [kAutoGateBackoffMax]; the status line says since when.
//
// Switch: the workers config (FUSHI_DIST_CONFIG / workers.local.json) has
// `"autoGate": {"enabled": true}` beside `"workers"`. Without the object, or
// with `"enabled": false`, nothing is polled. While it is on the shared
// daemon does not exit when idle (it would stop looking). Fields:
// [AutoGateConfig.read]. `dart tool/dist_test.dart --status` shows it.
//
// Alternative: "autoAssist": {"enabled": true} instead of "autoGate".
// This mode launches --assist-hosted at normal priority, at most one per
// poll and "maxRunning" at once, only while idle and only after two
// observations of the same queued shard, other shared part of the fast gate
// (test_flow/shared_jobs.dart) or queued host library dependency. With the
// libraries cached there is no such dependency: the parts queue at once.
// Its claim records cannot settle a whole gate, and a run that ended green
// because nothing was queued any more may be repeated ([kAutoAssistMaxStarts]).
// With cloud machines (sched_remote_cloud.dart) it is on without being asked
// for, unless the config has either key or the cloud config says
// "countForCi": false: their time is what it uses, so it also need not wait
// for this machine to be idle, only for them to have nothing else to do.
//
// With nothing of a pull request to start, assistance also runs shards of the
// full run a develop commit waits with in release.yml, one such run at a time
// (test_flow/release_assist.dart) -- only where the public key in develop is
// that of this machine's own key, so nowhere until its owner has made one.
//
// Known gap: a head that moves between the poll and local_gate.dart's own
// `gh pr view` is gated at its newer commit under the older commit's claim;
// the next poll sees the mismatch, ends that run and starts one for the new
// head. Seconds wide, and nothing wrong is posted (statuses go on the commit
// local_gate.dart read).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../test_flow/bounded_log.dart' show BoundedLogLines;
import '../test_flow/gh.dart';
import '../test_flow/hosted_queue.dart';
import '../test_flow/local_gate_lock.dart'
    show gateLocksDir, gateRecordsDir, gateRunLockHeld, kLocalGateStateDir;
import '../test_flow/local_gate_conclusion.dart'
    show gateCodeHash, readGateConclusion;
import '../test_flow/merge_permission.dart';
import '../test_flow/release_assist.dart';
import '../test_flow/shared_jobs.dart' show isSharedCheck;
import '../test_flow/suite_load_stall.dart' show killProcessTree;
import 'sched_launch.dart' show kSchedScopeEnv, schedDartExecutable;
import 'sched_model.dart' show SchedPriority, kLocalGatePriorityEnv;
import 'sched_remote_cloud.dart' show SchedCloudSigned, schedCloudSigned;

/// The workers config key ([AutoGateConfig.read]).
const String kAutoGateConfigKey = 'autoGate';
// A separate key: an older daemon must not mistake assistance for a full gate.
const String kAutoAssistConfigKey = 'autoAssist';

/// How often the open pull requests are listed unless the config says.
const Duration kAutoGatePollEvery = Duration(minutes: 2);

/// The shortest poll interval a config may ask for.
const Duration kAutoGatePollMin = Duration(seconds: 30);

/// The longest wait between polls while GitHub cannot be reached.
const Duration kAutoGateBackoffMax = Duration(minutes: 30);

/// Automatic gate runs at once unless the config says ("同一时刻本机最多跑一两
/// 轮 local_gate").
const int kAutoGateMaxRunning = 2;

/// How many times one head is started without a run ever coming to a
/// conclusion (the daemon stopped, the gate could not set the commit up).
const int kAutoGateMaxStarts = 2;

/// How many times one head is assisted: a run ends as soon as nothing of it is
/// queued (its host libraries were, its shards not yet), and more may be later.
const int kAutoAssistMaxStarts = 4;

/// Head branches of integration pull requests: gate priority.
const String kAutoGateIntegPrefix = 'integ/';

/// The one status the develop ruleset requires (local_gate.dart
/// kGateContext; not imported: the gate is no source of the daemon).
const String kAutoGateContext = 'gate';

/// Claim ledgers and child logs older than this are removed.
const Duration kAutoGateKeepFor = Duration(days: 14);

/// local_gate.dart exit codes that are no conclusion about the head: 70 it
/// could not set the commit up, 75 another run of the head holds its lock.
const int kAutoGateExitSetup = 70;
const int kAutoGateExitBusy = 75;

/// The `autoGate` object of a workers config.
class AutoGateConfig {
  const AutoGateConfig({
    required this.checkout,
    this.repo = kLocalGateDefaultRepo,
    this.base = 'develop',
    this.pollEvery = kAutoGatePollEvery,
    this.maxRunning = kAutoGateMaxRunning,
    this.assistOnly = false,
    this.workersConfig,
  }) : enabled = true,
       why = '';

  const AutoGateConfig.off(this.why)
    : workersConfig = null,
      assistOnly = false,
      enabled = false,
      checkout = '',
      repo = kLocalGateDefaultRepo,
      base = 'develop',
      pollEvery = kAutoGatePollEvery,
      maxRunning = kAutoGateMaxRunning;

  /// Reads `"autoGate"` of a decoded workers config at [configPath]:
  ///
  ///     "autoGate": {
  ///       "enabled": true,            // false: off
  ///       "checkout": "D:/src/Fushi", // the repository root whose
  ///                                   // fushi/tool/local_gate.dart runs;
  ///                                   // default: the checkout the config
  ///                                   // file is in
  ///       "repo": "owner/name",       // default hajisensai/Fushi
  ///       "base": "develop",          // PRs into this branch
  ///       "pollSeconds": 120,         // >= 30
  ///       "maxRunning": 2             // 1..4 runs at once
  ///     }
  ///
  /// Never throws: anything it cannot use turns the feature off and
  /// [why] says what.
  ///
  /// [cloudCounts]: cloud machines stand in for hosted shards
  /// (sched_remote_cloud.dart schedCloudCounts), which with neither key is
  /// `"autoAssist": {"enabled": true}`. [assistRuns]: how many runs of
  /// assistance at once unless the config says.
  static AutoGateConfig read(
    Object? decoded, {
    required String configPath,
    bool cloudCounts = false,
    int assistRuns = kAutoGateMaxRunning,
  }) {
    if (cloudCounts &&
        decoded is Map &&
        !decoded.containsKey(kAutoAssistConfigKey) &&
        !decoded.containsKey(kAutoGateConfigKey)) {
      return read(
        <String, Object?>{
          kAutoAssistConfigKey: <String, Object?>{'enabled': true},
        },
        configPath: configPath,
        assistRuns: assistRuns,
      );
    }
    final bool assist =
        decoded is Map && decoded.containsKey(kAutoAssistConfigKey);
    if (assist && decoded[kAutoGateConfigKey] != null) {
      return const AutoGateConfig.off('choose either autoGate or autoAssist');
    }
    final String key = assist ? kAutoAssistConfigKey : kAutoGateConfigKey;
    final Object? raw = decoded is Map ? decoded[key] : null;
    if (assist && (raw is! Map || raw['enabled'] != true)) {
      return const AutoGateConfig.off(
        'autoAssist needs explicit enabled: true',
      );
    }
    if (raw == null) {
      return AutoGateConfig.off('no "$key" in $configPath');
    }
    if (raw is! Map) {
      return AutoGateConfig.off('"$key" in $configPath is not an object');
    }
    if (raw['enabled'] == false) {
      return AutoGateConfig.off('"$key.enabled" is false in $configPath');
    }
    String? checkout;
    final Object? given = raw['checkout'];
    if (given != null) {
      if (given is! String || !Directory(given).isAbsolute) {
        return AutoGateConfig.off('"$key.checkout" must be an absolute path');
      }
      checkout = given;
    } else {
      checkout = _checkoutOf(configPath);
      if (checkout == null) {
        return AutoGateConfig.off(
          '$configPath is in no checkout: name one in '
          '"$key.checkout"',
        );
      }
    }
    checkout = checkout.replaceAll(r'\', '/');
    if (checkout.endsWith('/')) {
      checkout = checkout.substring(0, checkout.length - 1);
    }
    if (!File('$checkout/fushi/tool/local_gate.dart').existsSync()) {
      return AutoGateConfig.off(
        'no fushi/tool/local_gate.dart in the checkout $checkout',
      );
    }
    final Object? repo = raw['repo'] ?? kLocalGateDefaultRepo;
    if (repo is! String || !RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(repo)) {
      return AutoGateConfig.off('"$key.repo" must be owner/name');
    }
    final Object? base = raw['base'] ?? 'develop';
    if (base is! String || !RegExp(r'^[\w./-]+$').hasMatch(base)) {
      return AutoGateConfig.off('"$key.base" must be a branch name');
    }
    final Object? poll = raw['pollSeconds'];
    if (poll != null && poll is! int) {
      return AutoGateConfig.off('"$key.pollSeconds" must be a whole number');
    }
    final Object? max = raw['maxRunning'];
    if (max != null && max is! int) {
      return AutoGateConfig.off('"$key.maxRunning" must be a whole number');
    }
    final Duration every = poll == null
        ? kAutoGatePollEvery
        : Duration(seconds: poll as int);
    return AutoGateConfig(
      checkout: checkout,
      workersConfig: configPath,
      assistOnly: assist,
      repo: repo,
      base: base,
      pollEvery: every < kAutoGatePollMin ? kAutoGatePollMin : every,
      maxRunning: max != null
          ? (max as int).clamp(1, 4)
          : assist
          ? assistRuns
          : kAutoGateMaxRunning,
    );
  }

  /// The checkout [configPath] lies in (the nearest directory at or above
  /// it with a `.git`), or null.
  static String? _checkoutOf(String configPath) {
    Directory d = File(configPath).absolute.parent;
    while (true) {
      if (FileSystemEntity.typeSync('${d.path}/.git') !=
          FileSystemEntityType.notFound) {
        return d.path;
      }
      final Directory up = d.parent;
      if (up.path == d.path) return null;
      d = up;
    }
  }

  final bool enabled;
  final bool assistOnly;

  /// Why it is off (empty when on).
  final String why;

  /// The workers config it was read from.
  final String? workersConfig;

  /// The repository root, forward slashes, no trailing slash.
  final String checkout;
  final String repo;
  final String base;
  final Duration pollEvery;
  final int maxRunning;

  /// What decides whether a running poller can go on as it is.
  String get _identity =>
      '$enabled|$checkout|$repo|$base|${pollEvery.inSeconds}|$maxRunning|$assistOnly';
}

/// An open pull request as the poll sees it.
class AutoGatePr {
  const AutoGatePr({
    required this.number,
    required this.sha,
    required this.headRef,
    required this.baseRef,
    required this.author,
    this.labels = const <String>[],
    this.draft = false,
    this.fork = false,
    this.gateGreen = false,
    this.queuedUnits = const <String>{},
    this.hostedDrained = false,
  });

  /// One entry of `gh pr list --json` ([kAutoGateListFields]); null when
  /// it has no number or no head commit. **Fails closed**: a PR is a fork
  /// unless `isCrossRepository` is literally `false`, a draft unless
  /// `isDraft` is literally `false`.
  static AutoGatePr? fromJson(Object? j) {
    if (j is! Map) return null;
    final Object? number = j['number'];
    final Object? sha = j['headRefOid'];
    if (number is! int || number <= 0) return null;
    if (sha is! String || !RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) return null;
    final Object? author = j['author'];
    final Object? rollup = j['statusCheckRollup'];
    final placement = _placement(rollup);
    return AutoGatePr(
      number: number,
      sha: sha,
      headRef: '${j['headRefName'] ?? ''}',
      baseRef: '${j['baseRefName'] ?? ''}',
      author: author is Map && author['login'] is String
          ? author['login'] as String
          : '',
      labels: <String>[
        if (j['labels'] case final List<Object?> labels)
          for (final Object? l in labels)
            if (l is Map && l['name'] is String) l['name'] as String,
      ],
      draft: j['isDraft'] != false,
      fork: j['isCrossRepository'] != false,
      queuedUnits: placement.queued,
      hostedDrained: placement.drained,
      gateGreen:
          rollup is List &&
          rollup.any(
            (Object? s) =>
                s is Map &&
                s['context'] == kAutoGateContext &&
                '${s['state']}'.toUpperCase() == 'SUCCESS',
          ),
    );
  }

  /// The pull requests of a `gh pr list --json` answer. Throws
  /// [FormatException] when it is not a JSON list.
  static List<AutoGatePr> parseList(String text) {
    final Object? decoded = jsonDecode(text);
    if (decoded is! List) {
      throw const FormatException('gh pr list did not answer with a list');
    }
    return <AutoGatePr>[
      for (final Object? j in decoded)
        if (fromJson(j) case final AutoGatePr pr) pr,
    ];
  }

  final int number;
  final String sha;
  final String headRef;
  final String baseRef;
  final String author;
  final List<String> labels;
  final bool draft;

  // An inexpensive scheduling hint only. local_gate rechecks the actual
  // GitHub Actions app, exact SHA, partition and live statuses before work.
  final Set<String> queuedUnits;
  final bool hostedDrained;
  static ({Set<String> queued, bool drained}) _placement(Object? rollup) {
    if (rollup is! List) return (queued: const <String>{}, drained: false);
    final Set<int> totals = <int>{};
    final Set<int> launched = <int>{};
    bool uncertain = false;
    final Set<String> queued = <String>{};
    final Set<String> taken = <String>{};
    final Set<String> fastQueued = <String>{};
    final Set<String> fastTaken = <String>{};
    final libraries = LibraryQueue();
    bool planned = false;
    for (final Object? check in rollup) {
      if (check is! Map || check['__typename'] != 'CheckRun') continue;
      final Object? name = check['name'];
      if (name is! String) continue;
      if (name == 'plan' &&
          check['status'] == 'COMPLETED' &&
          check['conclusion'] == 'SUCCESS') {
        planned = true;
      }
      libraries.add(
        name,
        check['status']?.toString().toLowerCase(),
        check['conclusion']?.toString().toLowerCase(),
      );
      if (isSharedCheck(name)) {
        (check['status'] == 'QUEUED' ? fastQueued : fastTaken).add(name);
      }
      final RegExpMatch? match = _unit.firstMatch(name);
      if (match == null || int.parse(match[1]!) >= int.parse(match[2]!)) {
        continue;
      }
      totals.add(int.parse(match[2]!));
      final Object? status = check['status'];
      if (status == 'IN_PROGRESS' || status == 'COMPLETED') {
        launched.add(int.parse(match[1]!));
      } else if (status != 'QUEUED') {
        uncertain = true;
      }
      (status == 'QUEUED' ? queued : taken).add(name);
    }
    // Of a full run, assistance takes the units and nothing else.
    if (totals.isEmpty) {
      queued.addAll(fastQueued);
      taken.addAll(fastTaken);
    }
    // local_gate checks the actual plan, head and timing record before setup.
    if (planned) queued.addAll(libraries.jobs);
    // Truncated or mixed rollups say nothing about whether the cloud
    // caught up. Only stop our own speculative work on a complete matrix.
    return (
      queued: queued.difference(taken),
      drained:
          !uncertain &&
          queued.isEmpty &&
          totals.length == 1 &&
          launched.length == totals.single,
    );
  }

  static final RegExp _unit = RegExp(
    r'^unit-tests \(([0-9]{1,3})/([1-9][0-9]{0,2})\)$',
  );

  /// The head branch lives in another repository.
  final bool fork;

  /// The head commit already has `gate` = success.
  final bool gateGreen;

  /// An integration pull request ([kAutoGateIntegPrefix]).
  bool get integ => headRef.startsWith(kAutoGateIntegPrefix);

  /// `PR #5202 integ/… 1a2b3c4d5e`.
  String get label =>
      'PR #$number $headRef ${sha.substring(0, sha.length.clamp(0, 10))}';
}

/// The `--json` fields [AutoGatePr.fromJson] reads.
const String kAutoGateListFields =
    'number,headRefOid,headRefName,baseRefName,author,labels,isDraft,'
    'isCrossRepository,statusCheckRollup';

/// Why [pr] is not claimed, or null when it may be -- everything about the
/// PR itself (what is known about its head on this machine is
/// [autoGatePlan]'s `settled`). [allowlist]: the merge allowlist of the
/// PR's base ref (null: none could be read, nobody is on it). [assist]:
/// whether its queued hosted shards may be run for it, which a draft's may.
/// The fork check comes first and nothing overrides it.
String? autoGateSkipReason(
  AutoGatePr pr, {
  required String base,
  required List<String>? allowlist,
  bool assist = false,
}) {
  if (pr.fork) return 'a fork\'s pull request is never started automatically';
  if (pr.baseRef != base) return 'targets ${pr.baseRef}, not $base';
  if (pr.draft && !assist) return 'a draft';
  final String? denied = mergeNotPermittedReason(
    author: pr.author,
    labels: pr.labels,
    allowlist: allowlist,
  );
  if (denied != null) return denied;
  if (pr.gateGreen) return '$kAutoGateContext is success already';
  return null;
}

/// An automatic gate run: going ([AutoGatePlan.cancel]) or to be started
/// ([AutoGatePlan.start]).
class AutoGateClaim {
  const AutoGateClaim(this.pr, this.priority) : release = false;

  /// Shards of the full run that develop's commit [sha] waits with
  /// (test_flow/release_assist.dart), no pull request.
  AutoGateClaim.release(String sha)
    : pr = AutoGatePr(
        number: 0,
        sha: sha,
        headRef: 'develop',
        baseRef: '',
        author: '',
      ),
      priority = SchedPriority.normal,
      release = true;

  final AutoGatePr pr;
  final SchedPriority priority;
  final bool release;

  String get label =>
      release ? 'release.yml of develop ${pr.sha.substring(0, 10)}' : pr.label;
}

/// What one poll decides.
class AutoGatePlan {
  const AutoGatePlan({
    this.start = const <AutoGateClaim>[],
    this.cancel = const <AutoGateClaim, String>{},
    this.waiting = const <AutoGatePr>[],
    this.skipped = const <int, String>{},
  });

  /// Runs to start now, in order.
  final List<AutoGateClaim> start;

  /// Runs to end, and why.
  final Map<AutoGateClaim, String> cancel;

  /// Claimable heads left for a later poll (no idle slot, or enough runs
  /// going).
  final List<AutoGatePr> waiting;

  /// Open PRs not claimed, by number, and why.
  final Map<int, String> skipped;
}

/// Decides one poll. [open]: the open pull requests; [running]: the
/// automatic runs going now; [allowlist]: the merge allowlist of [base]
/// (null: unreadable); [settled]: why a head commit is not to be run again
/// (a run going, on record, or claimed before), null when it may be;
/// [idleCapacity]: the scheduler has nothing queued and a free slot.
///
/// - A run whose PR is no longer open at that head is cancelled (a new
///   push, or the PR closed).
/// - `integ/*` heads start at gate priority while fewer than [maxRunning]
///   runs are going.
/// - Every other head starts at normal priority only with [idleCapacity]
///   and only when no automatic run is going or starting: one at a time,
///   newest PR first.
/// - Assistance ([previousQueue]): one start a poll while [idleCapacity],
///   up to [maxRunning] at once. The next poll sees what that one took.
AutoGatePlan autoGatePlan({
  required List<AutoGatePr> open,
  required List<AutoGateClaim> running,
  required String base,
  required List<String>? allowlist,
  required String? Function(String sha) settled,
  required bool idleCapacity,
  // null means the normal full gate. In assistance mode only a shard
  // queued on two successive polls of this head can trigger a launch.
  Map<String, Set<String>>? previousQueue,
  int maxRunning = kAutoGateMaxRunning,
}) {
  final Map<int, AutoGatePr> byNumber = <int, AutoGatePr>{
    for (final AutoGatePr pr in open) pr.number: pr,
  };
  final bool assist = previousQueue != null;
  final Map<AutoGateClaim, String> cancel = <AutoGateClaim, String>{};
  final List<AutoGateClaim> kept = <AutoGateClaim>[];
  for (final AutoGateClaim r in running) {
    final AutoGatePr? now = byNumber[r.pr.number];
    if (now == null) {
      cancel[r] = 'the pull request is no longer open';
    } else if (now.sha != r.pr.sha) {
      cancel[r] = 'a new push: the head is ${now.sha.substring(0, 10)} now';
    } else if (assist &&
        autoGateSkipReason(
              now,
              base: base,
              allowlist: allowlist,
              assist: true,
            ) !=
            null) {
      cancel[r] = 'no longer eligible for hosted assistance';
    } else if (assist && now.hostedDrained) {
      cancel[r] = 'all hosted units have started';
    } else {
      kept.add(r);
    }
  }
  final Map<int, String> skipped = <int, String>{};
  final List<AutoGatePr> candidates = <AutoGatePr>[];
  final Set<String> seen = <String>{
    for (final AutoGateClaim r in kept) r.pr.sha,
  };
  for (final AutoGatePr pr in open) {
    if (kept.any((AutoGateClaim r) => r.pr.number == pr.number)) continue;
    final String? why =
        autoGateSkipReason(
          pr,
          base: base,
          allowlist: allowlist,
          assist: assist,
        ) ??
        (previousQueue != null &&
                !pr.queuedUnits.any(
                  (String unit) =>
                      previousQueue[pr.sha]?.contains(unit) == true,
                )
            ? 'no sustained hosted queue'
            : null) ??
        settled(pr.sha) ??
        // Two PRs of one head commit: one run answers both.
        (seen.add(pr.sha) ? null : 'another pull request has this head');
    if (why != null) {
      skipped[pr.number] = why;
    } else {
      candidates.add(pr);
    }
  }
  candidates.sort((AutoGatePr a, AutoGatePr b) {
    if (a.integ != b.integ) return a.integ ? -1 : 1;
    return b.number.compareTo(a.number);
  });
  final List<AutoGateClaim> start = <AutoGateClaim>[];
  final List<AutoGatePr> waiting = <AutoGatePr>[];
  for (final AutoGatePr pr in candidates) {
    final int going = kept.length + start.length;
    final bool urgent = pr.integ && !assist;
    final bool room = urgent
        ? going < maxRunning
        : idleCapacity &&
              maxRunning > 0 &&
              (assist ? start.isEmpty && going < maxRunning : going == 0);
    if (room) {
      start.add(
        AutoGateClaim(pr, urgent ? SchedPriority.gate : SchedPriority.normal),
      );
    } else {
      waiting.add(pr);
    }
  }
  return AutoGatePlan(
    start: start,
    cancel: cancel,
    waiting: waiting,
    skipped: skipped,
  );
}

/// What the claim ledger says of one head.
class AutoGateEntry {
  const AutoGateEntry({
    required this.sha,
    required this.pr,
    this.starts = 0,
    this.exitCode,
    this.cancelled = false,
    this.at,
  });

  static AutoGateEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final Object? sha = j['sha'];
    if (sha is! String) return null;
    return AutoGateEntry(
      sha: sha,
      pr: j['pr'] is int ? j['pr'] as int : 0,
      starts: j['starts'] is int ? j['starts'] as int : 0,
      exitCode: j['exit'] is int ? j['exit'] as int : null,
      cancelled: j['cancelled'] == true,
      at: DateTime.tryParse('${j['at']}'),
    );
  }

  final String sha;
  final int pr;

  /// Runs started for this head that count ([kAutoGateMaxStarts]).
  final int starts;

  /// The last run's exit code; null while one is going or when the daemon
  /// that started it never saw it end.
  final int? exitCode;

  /// The last run was ended from here (a new push, switched off, the daemon
  /// stopping).
  final bool cancelled;
  final DateTime? at;

  /// Why this head is not started again, or null when it may be: a run of
  /// it came to a conclusion -- green or red, permitted or not -- or it was
  /// started [kAutoGateMaxStarts] times without one. [assist]: a green end
  /// only says that nothing was queued any more.
  String? settled({bool assist = false}) {
    final int? code = exitCode;
    if (code != null &&
        !cancelled &&
        !(assist && code == 0) &&
        code != kAutoGateExitSetup &&
        code != kAutoGateExitBusy) {
      return 'claimed before: local_gate exited $code';
    }
    if (starts >= (assist ? kAutoAssistMaxStarts : kAutoGateMaxStarts)) {
      return 'started $starts times without a conclusion';
    }
    return null;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'sha': sha,
    'pr': pr,
    'starts': starts,
    'exit': ?exitCode,
    if (cancelled) 'cancelled': true,
    'at': (at ?? DateTime.now()).toUtc().toIso8601String(),
  };
}

/// Which heads the daemon claimed, one `<sha>.json` each, beside the gate's
/// own locks and records under the repository's git common directory
/// (`fushi-local-gate/auto-claims/`): it outlives the daemon, so a head
/// that came out red is not claimed again by the next one.
class AutoGateLedger {
  AutoGateLedger(this.dir);

  /// The ledger of the repository whose git common directory is
  /// [commonDir].
  AutoGateLedger.of(String commonDir, {bool assistOnly = false})
    : dir = Directory(
        '$commonDir/$kLocalGateStateDir/${assistOnly ? 'assist-claims' : 'auto-claims'}',
      );

  final Directory dir;

  File _file(String sha) => File('${dir.path}/$sha.json');

  AutoGateEntry? read(String sha) {
    try {
      final File f = _file(sha);
      if (!f.existsSync()) return null;
      return AutoGateEntry.fromJson(jsonDecode(f.readAsStringSync()));
    } on Object {
      return null;
    }
  }

  void _write(AutoGateEntry e) {
    dir.createSync(recursive: true);
    final File tmp = File('${_file(e.sha).path}.tmp')
      ..writeAsStringSync(jsonEncode(e.toJson()));
    tmp.renameSync(_file(e.sha).path);
  }

  /// A run of [sha] for PR [pr] starts.
  void noteStart(int pr, String sha) {
    final AutoGateEntry? was = read(sha);
    _write(AutoGateEntry(sha: sha, pr: pr, starts: (was?.starts ?? 0) + 1));
  }

  /// That run ended with [exitCode]; [cancelled]: ended from here. A run
  /// refused because another holds the head's lock
  /// ([kAutoGateExitBusy]) was no start.
  void noteEnd(String sha, int exitCode, {required bool cancelled}) {
    final AutoGateEntry? was = read(sha);
    final int starts = was?.starts ?? 1;
    _write(
      AutoGateEntry(
        sha: sha,
        pr: was?.pr ?? 0,
        starts: exitCode == kAutoGateExitBusy && !cancelled
            ? (starts - 1).clamp(0, starts)
            : starts,
        exitCode: exitCode,
        cancelled: cancelled,
      ),
    );
  }

  /// Removes entries older than [kAutoGateKeepFor].
  void sweep(DateTime now) => _sweepOld(dir, now);
}

void _sweepOld(Directory dir, DateTime now) {
  try {
    if (!dir.existsSync()) return;
    final DateTime cutoff = now.subtract(kAutoGateKeepFor);
    for (final File f in dir.listSync().whereType<File>()) {
      if (f.lastModifiedSync().isBefore(cutoff)) f.deleteSync();
    }
  } on FileSystemException {
    // Housekeeping only.
  }
}

/// A started gate run.
class AutoGateChild {
  const AutoGateChild(this.pid, this.exitCode);
  final int pid;
  final Future<int> exitCode;
}

/// Lists the open pull requests of [c]'s repository as `gh pr list --json`
/// text ([kAutoGateListFields]); throws when GitHub cannot be asked.
typedef AutoGateListFn = Future<String> Function(AutoGateConfig c);

/// The merge allowlist of [c]'s base ref, null when it cannot be read.
typedef AutoGateAllowlistFn = Future<List<String>?> Function(AutoGateConfig c);

/// Starts the gate run of [claim], its output to [log].
typedef AutoGateLaunchFn =
    Future<AutoGateChild> Function(
      AutoGateConfig c,
      AutoGateClaim claim,
      File log,
    );

/// The develop commit whose full run waits for a machine and whose shards this
/// machine may sign (`sha`; null: none), and what looking at the mailboxes for
/// it said of the cloud machines (`cloud`; null: they were not looked at).
typedef AutoGateReleaseFn = Future<AutoGateRelease> Function(AutoGateConfig c);
typedef AutoGateRelease = ({String? sha, SchedCloudSigned? cloud});

/// The git common directory of the checkout, null when it has none.
typedef AutoGateCommonDirFn = String? Function(String checkout);

class _Run {
  _Run(this.claim, this.child, this.log, this.startedUs);
  final AutoGateClaim claim;
  final AutoGateChild child;
  final File log;
  final int startedUs;
  String? cancelled;
}

/// The poller and its child processes; one per shared daemon
/// (sched_daemon.dart), driven by its tick.
class SchedAutoGate {
  SchedAutoGate({
    required this.logDir,
    required this.idleCapacity,
    required this.log,
    Map<String, String>? environment,
    AutoGateListFn? list,
    AutoGateAllowlistFn? allowlist,
    AutoGateReleaseFn? release,
    AutoGateLaunchFn? launch,
    void Function(int pid)? kill,
    AutoGateCommonDirFn? commonDir,
    int Function()? nowUs,
  }) : _list = list ?? autoGateListPrs,
       _allowlist = allowlist ?? autoGateReadAllowlist,
       _release = release ?? autoGateReleaseWaiting,
       _launch =
           launch ??
           ((AutoGateConfig c, AutoGateClaim claim, File log) => autoGateLaunch(
             c,
             claim,
             log,
             environment: environment ?? Platform.environment,
           )),
       // Ends a gate run by process tree: the run is no step job
       // (autoGateLaunch, BUG-5918), so there is no job to end it by.
       _kill = kill ?? killProcessTree,
       _commonDir = commonDir ?? autoGateCommonDir,
       _nowUs = nowUs ?? (() => DateTime.now().microsecondsSinceEpoch);

  /// Where the children's output goes (`pr-<N>-<sha>.log`).
  final Directory logDir;

  /// Whether the scheduler has nothing queued and a free slot (asked when
  /// a poll decides).
  final bool Function() idleCapacity;
  final void Function(String line) log;
  final AutoGateListFn _list;
  final AutoGateAllowlistFn _allowlist;
  final AutoGateReleaseFn _release;
  final AutoGateLaunchFn _launch;
  final void Function(int pid) _kill;
  final AutoGateCommonDirFn _commonDir;
  final int Function() _nowUs;

  AutoGateConfig _config = const AutoGateConfig.off('no workers config yet');
  AutoGateConfig _given = const AutoGateConfig.off('no workers config yet');
  String? _common;
  AutoGateLedger? _ledger;
  Map<String, Set<String>> _previousQueue = const {};
  final Map<String, _Run> _running = <String, _Run>{};
  bool _polling = false;
  bool _closed = false;
  bool _retired = false;

  /// The gate code ([gateCodeHash]) of the checkout's local_gate.dart, read
  /// once per poll; null when it cannot be read (then no record concludes
  /// anything: the gate that would run is unknown).
  String? _gateCode;
  int _nextPollUs = 0;
  int? _lastPollUs;
  int _failures = 0;
  int? _failingSinceUs;
  String? _lastError;
  String _lastSummary = '';
  List<AutoGatePr> _waiting = const <AutoGatePr>[];

  /// Why the cloud machines' results sign no release shard
  /// (sched_remote_cloud.dart schedCloudSigned): without it said, nothing
  /// being signed looks like there being nothing to sign.
  String? _refused;

  /// The same by the configs alone: what of [_refused] is known without looking
  /// at a mailbox.
  String? _refusedByConfig;

  AutoGateConfig get config => _config;

  /// On: the daemon that owns this must not exit for being idle. Retired:
  /// while runs it started are going (it exits when they are done).
  bool get keepsAlive =>
      !_closed && (_retired ? _running.isNotEmpty : _config.enabled);

  /// The automatic runs of pull requests going now.
  List<AutoGateClaim> get running => <AutoGateClaim>[
    for (final _Run r in _running.values)
      if (r.cancelled == null && !r.claim.release) r.claim,
  ];

  /// Takes a (re)read config. Switched off or pointed elsewhere: the runs
  /// going are ended.
  void configure(AutoGateConfig c) {
    if (_closed) return;
    // The same as last given: nothing to look up again (the daemon may ask
    // every tick while a reload of its nodes is pending).
    if (c._identity == _given._identity && c.why == _given.why) return;
    _given = c;
    AutoGateConfig next = c;
    String? common;
    if (next.enabled) {
      common = _commonDir(next.checkout);
      if (common == null) {
        next = AutoGateConfig.off(
          'the checkout ${next.checkout} is no git repository',
        );
      }
    }
    final bool moved =
        !next.enabled ||
        next.checkout != _config.checkout ||
        next.repo != _config.repo ||
        next.base != _config.base ||
        next.assistOnly != _config.assistOnly;
    if (moved) {
      _cancelAll(next.enabled ? 'the config changed' : 'switched off');
    }
    _config = next;
    _common = common;
    _previousQueue = const {};
    _ledger = common == null
        ? null
        : AutoGateLedger.of(common, assistOnly: next.assistOnly);
    _nextPollUs = 0;
    _failures = 0;
    _failingSinceUs = null;
    _lastError = null;
    _waiting = const <AutoGatePr>[];
    log(
      next.enabled
          ? 'auto-gate: on -- ${next.repo} into ${next.base}, gate of '
                '${next.checkout}, every ${next.pollEvery.inSeconds} s, at '
                'most ${next.maxRunning} run(s)'
          : 'auto-gate: off -- ${next.why}',
    );
    _noteRefused(next);
  }

  /// Reads [_refused] again and logs it when it is another: cloud.local.json
  /// may change under one workers config. What a look at the mailboxes said
  /// ([looked]) stands until the next one, or until the configs say otherwise.
  void _noteRefused(AutoGateConfig c, {SchedCloudSigned? looked}) {
    final String? config = c.enabled && c.assistOnly
        ? schedCloudSigned(c.workersConfig).refused
        : null;
    if (looked == null && config == _refusedByConfig && c.assistOnly) return;
    _refusedByConfig = config;
    final String? now = looked == null ? config : looked.refused;
    if (now == _refused) return;
    _refused = now;
    if (now != null) log('auto-gate: $now');
  }

  /// Polls when one is due.
  void tick() {
    if (_closed || !_config.enabled || _polling) return;
    // Retired with nothing left to watch over.
    if (_retired && _running.isEmpty) return;
    final int now = _nowUs();
    if (now < _nextPollUs) return;
    _polling = true;
    unawaited(
      _poll().whenComplete(() => _polling = false).catchError((
        Object e,
        StackTrace st,
      ) {
        log('auto-gate: poll: $e\n$st');
      }),
    );
  }

  /// One poll now, whatever is due (tests).
  Future<void> debugPoll() => _poll();

  Future<void> _poll() async {
    final AutoGateConfig c = _config;
    final List<AutoGatePr> open;
    final List<String>? allowlist;
    try {
      open = AutoGatePr.parseList(await _list(c));
      allowlist = await _allowlist(c);
    } on Object catch (e) {
      if (!identical(c, _config) || _closed) return;
      _previousQueue = const {};
      _unreachable('$e');
      return;
    }
    if (!identical(c, _config) || _closed) return;
    final int now = _nowUs();
    if (_failures > 0) {
      log('auto-gate: GitHub reachable again after $_failures failed poll(s)');
    }
    _failures = 0;
    _failingSinceUs = null;
    _lastError = null;
    _lastPollUs = now;
    _nextPollUs = now + c.pollEvery.inMicroseconds;
    _gateCode = autoGateCodeOf(c.checkout);
    _noteRefused(c);
    final AutoGatePlan plan = autoGatePlan(
      open: open,
      running: running,
      base: c.base,
      allowlist: allowlist,
      settled: _settled,
      previousQueue: c.assistOnly ? _previousQueue : null,
      idleCapacity: !_retired && idleCapacity(),
      maxRunning: _retired ? 0 : c.maxRunning,
    );
    if (c.assistOnly) {
      _previousQueue = <String, Set<String>>{
        for (final AutoGatePr pr in open)
          if (pr.queuedUnits.isNotEmpty &&
              autoGateSkipReason(
                    pr,
                    base: c.base,
                    allowlist: allowlist,
                    assist: true,
                  ) ==
                  null)
            pr.sha: pr.queuedUnits,
      };
    }
    for (final MapEntry<AutoGateClaim, String> e in plan.cancel.entries) {
      _cancel(e.key.pr.sha, e.value);
    }
    for (final AutoGateClaim claim in plan.start) {
      await _start(c, claim);
      if (!identical(c, _config) || _closed) return;
    }
    // Pull requests first; one release run at a time, which ends by itself
    // once GitHub has decided what it runs.
    if (c.assistOnly &&
        !_retired &&
        plan.start.isEmpty &&
        !_running.values.any((_Run r) => r.claim.release) &&
        idleCapacity()) {
      final AutoGateRelease release = await _release(c);
      if (!identical(c, _config) || _closed || _retired) return;
      if (release.cloud case final SchedCloudSigned looked) {
        _noteRefused(c, looked: looked);
      }
      final String? sha = release.sha;
      if (sha != null && _settled(sha) == null) {
        await _start(c, AutoGateClaim.release(sha));
        if (!identical(c, _config) || _closed) return;
      }
    }
    _waiting = plan.waiting;
    _lastSummary =
        '${open.length} open, ${running.length} running, '
        '${plan.waiting.length} waiting';
  }

  void _unreachable(String error) {
    final int now = _nowUs();
    _failures++;
    _failingSinceUs ??= now;
    _lastError = error.split('\n').first.trim();
    Duration wait = _config.pollEvery;
    for (int i = 1; i < _failures && wait < kAutoGateBackoffMax; i++) {
      wait *= 2;
    }
    if (wait > kAutoGateBackoffMax) wait = kAutoGateBackoffMax;
    _nextPollUs = now + wait.inMicroseconds;
    // Once per outage: the status line carries the rest.
    if (_failures == 1) {
      log('auto-gate: cannot list pull requests ($_lastError); backing off');
    }
  }

  /// Why [sha] is not to be run (again), from what this machine knows.
  String? _settled(String sha) {
    final String? common = _common;
    if (common == null) return 'no repository';
    if (_running.containsKey(sha)) return 'its automatic run is stopping';
    final String? gateCode = _gateCode;
    if (gateCode != null &&
        readGateConclusion(gateRecordsDir(common), sha, gateCode: gateCode)) {
      return 'a whole local gate run of this head is on record';
    }
    if (gateRunLockHeld(gateLocksDir(common), sha)) {
      return 'a local gate run of this head is going';
    }
    return _ledger?.read(sha)?.settled(assist: _config.assistOnly);
  }

  Future<void> _start(AutoGateConfig c, AutoGateClaim claim) async {
    final AutoGatePr pr = claim.pr;
    // The boundary itself, whatever the plan said (the fork guard test
    // drives this directly).
    if (pr.fork) {
      throw StateError('auto-gate: refusing to start a fork\'s ${pr.label}');
    }
    final DateTime wall = DateTime.now();
    final AutoGateLedger? ledger = _ledger;
    ledger?.sweep(wall);
    _sweepOld(logDir, wall);
    final File logFile = File(
      '${logDir.path}/${claim.release ? 'release' : 'pr-${pr.number}'}-'
      '${pr.sha.substring(0, 12)}.log',
    );
    ledger?.noteStart(pr.number, pr.sha);
    final AutoGateChild child;
    try {
      logDir.createSync(recursive: true);
      child = await _launch(c, claim, logFile);
    } on Object catch (e) {
      log('auto-gate: ${claim.label}: could not start local_gate: $e');
      return;
    }
    final _Run run = _Run(claim, child, logFile, _nowUs());
    _running[pr.sha] = run;
    // Switching modes while Process.start was pending must not leave a
    // full gate running after the operator selected assistance only.
    if (_closed ||
        !_config.enabled ||
        c.assistOnly != _config.assistOnly ||
        c.checkout != _config.checkout ||
        c.repo != _config.repo ||
        c.base != _config.base) {
      _cancel(pr.sha, 'configuration changed during launch');
    }
    log(
      'auto-gate: started ${claim.label} (${claim.priority.name} priority, pid '
      '${child.pid}, log ${logFile.path})',
    );
    unawaited(
      child.exitCode.then((int code) {
        _running.remove(pr.sha);
        try {
          ledger?.noteEnd(pr.sha, code, cancelled: run.cancelled != null);
        } on FileSystemException catch (e) {
          log('auto-gate: ${claim.label}: ledger: $e');
        }
        log(
          'auto-gate: ${claim.label} ended, exit $code'
          '${run.cancelled == null ? '' : ' (ended here: ${run.cancelled})'}',
        );
      }),
    );
  }

  void _cancel(String sha, String why) {
    final _Run? run = _running[sha];
    if (run == null || run.cancelled != null) return;
    run.cancelled = why;
    log('auto-gate: ending ${run.claim.label}: $why');
    try {
      _kill(run.child.pid);
    } on Object catch (e) {
      log('auto-gate: ending pid ${run.child.pid}: $e');
    }
  }

  void _cancelAll(String why) {
    for (final String sha in _running.keys.toList()) {
      _cancel(sha, why);
    }
  }

  /// The daemon retires for a newer one: nothing more is started, the runs
  /// going are left to finish (a new push, the PR closing or the switch
  /// going off still ends them; the polls go on for that). The newer daemon
  /// leaves their heads alone while their locks are held.
  void retire() {
    if (_closed || _retired) return;
    _retired = true;
    log(
      'auto-gate: retiring -- starting nothing more'
      '${_running.isEmpty ? '' : '; ${_running.length} run(s) left to finish'}',
    );
  }

  /// The daemon shuts down: nothing more is polled and the runs it started
  /// are ended (their heads are claimed again by the next daemon).
  void close(String why) {
    if (_closed) return;
    _cancelAll('the scheduler is $why');
    _closed = true;
  }

  /// For `--status`: the switch, the last poll, what runs and what waits.
  List<String> statusLines() {
    if (!_config.enabled) return <String>['auto-gate: off -- ${_config.why}'];
    final String state = _retired ? 'retiring (starting nothing)' : 'on';
    final int now = _nowUs();
    String ago(int us) {
      final int s = (now - us) ~/ 1000000;
      return s < 120 ? '$s s' : '${s ~/ 60} min';
    }

    final String poll;
    if (_failures > 0) {
      final int inS = ((_nextPollUs - now) / 1000000).ceil().clamp(0, 1 << 31);
      poll =
          'GitHub out of reach for ${ago(_failingSinceUs ?? now)} '
          '($_failures poll(s) failed: $_lastError), next try in $inS s';
    } else if (_lastPollUs == null) {
      poll = 'not polled yet';
    } else {
      poll = 'last poll ${ago(_lastPollUs!)} ago: $_lastSummary';
    }
    return <String>[
      'auto-gate: $state ${_config.assistOnly ? "(assist only) " : ""}-- ${_config.repo} into ${_config.base}, every '
          '${_config.pollEvery.inSeconds} s; $poll',
      if (_refused != null) '  auto-gate: $_refused',
      for (final _Run r in _running.values)
        '  auto-gate running: ${r.claim.label} '
            '(${r.claim.priority.name} priority, ${ago(r.startedUs)}'
            '${r.cancelled == null ? '' : ', stopping: ${r.cancelled}'}'
            ', log ${r.log.path})',
      if (_waiting.isNotEmpty)
        '  auto-gate waiting for an idle slot: '
            '${_waiting.take(8).map((AutoGatePr p) => '#${p.number}').join(' ')}'
            '${_waiting.length > 8 ? ' (+${_waiting.length - 8})' : ''}',
    ];
  }
}

// ------------------------------------------------------------ the real world

/// [AutoGateListFn] over `gh pr list`.
Future<String> autoGateListPrs(AutoGateConfig c) async {
  final ProcessResult r = await runGh(<String>[
    'pr',
    'list',
    '--repo',
    c.repo,
    '--state',
    'open',
    '--base',
    c.base,
    '--limit',
    '200',
    '--json',
    kAutoGateListFields,
  ]).timeout(const Duration(minutes: 2));
  if (r.exitCode != 0) {
    final String err = '${r.stderr}'.trim();
    throw StateError(
      'gh pr list exited ${r.exitCode}'
      '${err.isEmpty ? '' : ': ${err.split('\n').first}'}',
    );
  }
  return '${r.stdout}';
}

/// [AutoGateAllowlistFn]: `ALLOWED_AUTHORS` of the base ref as the checkout
/// has it. Not fetched here -- local_gate.dart fetches the base and applies
/// the rule again before anything of the PR runs; a stale list here only
/// decides whether a run is started.
Future<List<String>?> autoGateReadAllowlist(AutoGateConfig c) async {
  final ProcessResult r = await Process.run(
    'git',
    <String>['show', 'origin/${c.base}:$kMergeAllowlistWorkflow'],
    workingDirectory: c.checkout,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return r.exitCode == 0 ? parseMergeAllowlist('${r.stdout}') : null;
}

/// [AutoGateReleaseFn]: asks GitHub only when there are machines a release may
/// rest on and a signature of this one counts, and looks at the mailboxes only
/// when a run waits. The run itself fetches develop and asks all of it again.
Future<AutoGateRelease> autoGateReleaseWaiting(AutoGateConfig c) async {
  const AutoGateRelease none = (sha: null, cloud: null);
  if (releaseNodes(c.workersConfig).isEmpty ||
      !await releaseSigningOn(
        c.checkout,
        'origin/${c.base}',
        signer: '${c.checkout}/$kReleaseSigner',
      )) {
    return none;
  }
  final ReleaseRun? run = await waitingReleaseRun(c.repo, c.base);
  if (run == null) return none;
  final SchedCloudSigned now = await releaseNodesNow(c.workersConfig);
  return (sha: now.nodes.isEmpty ? null : run.sha, cloud: now);
}

/// [AutoGateCommonDirFn] over git.
String? autoGateCommonDir(String checkout) {
  try {
    final ProcessResult r = Process.runSync(
      'git',
      <String>['rev-parse', '--path-format=absolute', '--git-common-dir'],
      workingDirectory: checkout,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final String out = '${r.stdout}'.trim();
    return r.exitCode == 0 && out.isNotEmpty ? out : null;
  } on ProcessException {
    return null;
  }
}

/// The gate code ([gateCodeHash]) of the local_gate.dart a run in
/// [checkout] executes; null when it cannot be read.
String? autoGateCodeOf(String checkout) {
  try {
    return gateCodeHash(File('$checkout/fushi/tool/local_gate.dart'));
  } on StateError {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// The environment of a gate run the daemon starts, from [env], the
/// environment the daemon was *started* with (SchedDaemon.launchEnv) --
/// never the one it runs under (SchedDaemon.env, with FUSHI_HEAVY_DIR set):
/// to tools from before generation 123, a FUSHI_HEAVY_DIR naming another state
/// than the machine's made that the scheduler's for all code
/// (sched_launch.dart schedScope), and to tools from before generation 93
/// (BUG-6971) any did. Without [kSchedScopeEnv] either (`shared` had an
/// unreleased pre-93 PR's retire the machine's shared daemon, and `test` would
/// opt an isolated FUSHI_HEAVY_DIR in). The gate's dist_test runs belong to
/// whatever scheduler the gated checkout's tools choose. With
/// [kLocalGatePriorityEnv] saying [priority]; nothing inherited.
Map<String, String> autoGateEnvironment(
  Map<String, String> env,
  SchedPriority priority,
) => <String, String>{
  for (final MapEntry<String, String> e in env.entries)
    if (e.key.toUpperCase() != kSchedScopeEnv &&
        e.key.toUpperCase() != kLocalGatePriorityEnv)
      e.key: e.value,
  if (priority == SchedPriority.normal)
    kLocalGatePriorityEnv: SchedPriority.normal.name,
};

/// The command line of [claim]'s gate run (after the dart executable): the
/// PR by number, nothing of the PR's own text.
List<String> autoGateCommand(AutoGateConfig c, AutoGateClaim claim) {
  if (claim.pr.fork) {
    throw StateError('auto-gate: no command for a fork\'s ${claim.pr.label}');
  }
  return <String>[
    'tool/local_gate.dart',
    if (claim.release)
      '--assist-release'
    else ...<String>[
      '--pr=${claim.pr.number}',
      if (c.assistOnly) '--assist-hosted',
    ],
    '--repo=${c.repo}',
  ];
}

/// [AutoGateLaunchFn]: `dart tool/local_gate.dart --pr=<N>` in the
/// checkout's fushi/, output appended to [log] under its size cap
/// ([BoundedLogLines]).
///
/// A plain process, in no job of its own: local_gate.dart's children are
/// supervisors themselves (local_gate.dart _run, BUG-5918). Ended by
/// process tree (test_flow/suite_load_stall.dart killProcessTree).
Future<AutoGateChild> autoGateLaunch(
  AutoGateConfig c,
  AutoGateClaim claim,
  File log, {
  required Map<String, String> environment,
}) async {
  final List<String> args = autoGateCommand(c, claim);
  final String dart = schedDartExecutable(environment);
  // BUG-5918: the gate is not a step job (see above).
  final Process p = await Process.start(
    dart,
    args,
    workingDirectory: '${c.checkout}/fushi',
    environment: autoGateEnvironment(environment, claim.priority),
    includeParentEnvironment: false,
  );
  final BoundedLogLines sink = BoundedLogLines(log)
    ..add(
      '${DateTime.now().toIso8601String()} \$ $dart ${args.join(' ')}   '
      '(in ${c.checkout}/fushi, ${claim.priority.name} priority)',
    );
  Future<void> pipe(Stream<List<int>> s) => s
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .listen(sink.add, onError: (Object _) {})
      .asFuture<void>();
  final Future<void> out = pipe(p.stdout);
  final Future<void> err = pipe(p.stderr);
  unawaited(p.stdin.close().catchError((Object _) {}));
  final Future<int> code = p.exitCode.then((int code) async {
    try {
      await Future.wait(<Future<void>>[
        out,
        err,
      ]).timeout(const Duration(seconds: 10));
    } on Object {
      // A survivor holds the pipes: what came is the log.
    }
    sink.close();
    return code;
  });
  return AutoGateChild(p.pid, code);
}
