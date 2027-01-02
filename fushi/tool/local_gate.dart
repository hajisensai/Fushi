// tests-for-changes: tools/browser-extension/** tools/popup/*
// The local merge gate: the stable part of the PR fast gate, run on this
// machine's scheduler (tool/sched/, dist_test.dart: the local / self-linux /
// self-mac / wight-win nodes) instead of the GitHub-hosted runners, and
// reported on the commit as `local-gate/<item>` commit statuses. The develop
// ruleset requires those statuses (docs/agent/rules-detail.md "合并走集成 PR").
//
//   cd fushi
//   dart tool/local_gate.dart --pr=5002 --assist-hosted  # queued units only
//   dart tool/local_gate.dart --release-static=develop  # analysis + guards
//                                       # of a commit about to be released
//                                       # (test_flow/release_static.dart)
//   dart tool/local_gate.dart --assist-release  # shards of the full run a
//                          # develop commit waits with (release_assist.dart)
//   dart tool/local_gate.dart --pr=5002          # a pull request's head commit
//   dart tool/local_gate.dart --ref=integ/1207   # a branch / commit (base:
//                                                # origin/develop, --base=)
//   dart tool/local_gate.dart --pr=5002 --dry-run    # plan only, no statuses
//   dart tool/local_gate.dart --pr=5002 --only=analyze,tests
//   options: --repo=owner/name (hajisensai/Fushi), --workdir=DIR (the throwaway
//   worktree, must not exist; default <checkout parent>/fushi-wt/
//   local-gate-<sha>-<run id>), --keep (leave it), --no-status (run, report
//   nothing to GitHub), --keep-hosted (do not cancel the hosted runs once
//   green)
//
// The develop ruleset requires one status, `gate`, and either side may set it
// -- whichever finishes first (a ruleset cannot say "A or B", so both write
// the same context). Its one meaning, for both writers: **the change brings
// no new red** into the checks (2026-12-08). The two prove it differently:
//  - this tool: an item is green when every red it finds is one the merge
//    base has too (test_flow/local_gate_baseline.dart: per failing test on
//    the same node, per analyzer diagnostic) and every such pre-existing red
//    is named by an open BUG file; `gate` when every item is green;
//  - main.yml's `gate-status`: the hosted fast gate entirely green, no red at
//    all -- a stricter proof of the same claim (it compares with nothing, so
//    it cannot tell a pre-existing red from a new one; with develop red it
//    simply never writes `gate`, and this tool is the way through).
// Both only ever write `gate` = success: a pending or failure from the slower
// side would overwrite the faster side's green. The per-item detail lives in
// `local-gate/<item>` (and in the hosted jobs). Once green here, the commit's
// own PR runs can be cancelled after readback. A newer push, another PR,
// a push workflow or a manual run must never lose its checks.
//
// Pre-existing reds (head red, merge base red the same way): the item stays
// green, its status and stdout list them, and each must be named by an open
// BUG file (`[ ] ①`, in docs/bugs/ of the head or of the base branch) --
// one that is not keeps the item red until a BUG registers it, so a red
// develop carries is never passed over unrecorded. Only the suites / the
// analyze that were red at the head run again at the merge base (a throwaway
// worktree of it, set up only then), each on the node it was red on.
// Blind spot: a failing test counts as pre-existing by its full name alone
// -- one that fails at the merge base and fails at the head in another way
// is not seen as new (test_flow/local_gate_baseline.dart, file header).
//
// Re-use (test_flow/local_gate_reuse.dart): every result is recorded with what
// it read (<git common dir>/fushi-local-gate/records/). format / analyze
// answer from a green run whose input key (the blobs the item reads +
// toolchain) is the same, without running; browser-extension re-uses the
// mirror, popup and extension checks whose observed reads are unchanged at
// the head but always installs and runs test/js (no lockfile); tests /
// packages re-use the suites of a recorded run when everything changed since
// is documentation (docs/, .github/, .claude/, root *.md), running again
// only the suites tests_for_changes says read those files -- and every
// suite the item covers at the head that the record has no fair run of
// (the tests selection; a package's every test/**_test.dart). Only records
// written by the same gate code (its hash, [gateCodeHash]) answer. The
// status says which commit a result was re-used from.
//
// Why local (2026-12-07): the hosted runners queued PR jobs for hours (median
// ~6 h that day) and "CI red cannot merge" would have waited on that queue.
// Why not a self-hosted Actions runner instead: the repository is public, so a
// fork PR's workflow would execute arbitrary code on this machine. Here only
// someone with push rights decides which commit runs (for a fork PR: after it
// is allowed to merge at all, see "合并 PR 看作者").
//
// Items (each one status; the hosted main.yml still runs everything as a
// reference, it no longer blocks the merge):
//   format             bash tool/dart_format.sh check (history-guard.yml)
//   browser-extension  mirror check + node:test suites (main.yml browser-extension)
//   analyze            full `flutter analyze` of fushi/ (dist_test --analyze;
//                      with cloud machines first by top-level directory)
//   tests              when the fast selection cannot judge the commit
//                      ([hostedFullReason], main.yml plan's pattern): the
//                      full suite's work units, shared with the hosted
//                      shards (see "Units" below). Otherwise the fast gate's
//                      test selection (pre_push_check --list
//                      --app-tests-only, the same as main.yml affected-tests)
//                      plus the directory-enumerating guards
//                      (tests_for_changes --scope-guards), on dist_test
//   packages           dist_test --package= for each changed workspace package
//                      that has tests (packages/fushi_server: server-gate.yml);
//                      for all of them when the hosted run tests all of them
//                      ([hostedTestsEveryPackage])
//
// Units (2026-12-09; test_flow/unit_status.dart has the design): a full run
// splits fushi/test into the n file shards of main.yml's unit-tests matrix,
// partitioned by one pinned timing table. Shard i is the unit
// `unit-tests/<i>-of-<n>`, done when that status is success for the
// partition's digest. The hosted shard skips a done unit and posts its own
// green; this tool takes the units from the highest index down (the hosted
// shards that are already running last), re-reads the statuses before each,
// runs the unit's file list on dist_test with gate priority -- judged as the
// fast selection is, against the merge base -- and posts success only when
// every suite of the unit ran here and passed -- never failure: a red unit
// stays with whoever ran it, and a unit with pre-existing reds or suites left
// to CI passes this gate without being posted (the hosted shard still runs
// it). The tests item is green when every unit is success for one digest, or
// is success or ran here without a new red.
// Why "when the hosted run is full" and not "always for integ PRs": `gate`
// must mean the same whichever side sets it. The hosted side sets it after
// the fast gate when plan says fast, after every unit when plan says full; a
// local gate that asked for less on a full commit would let it merge on the
// weaker check, one that always ran units would make integ PRs whose hosted
// run is fast wait on 160 suite-minutes nobody else needs.
//
// Cloud machines (sched/sched_remote_cloud.dart; 2026-12-24, 主人拍板「全量检查
// 也上云」): where the owner has some, tests, packages and analyze go to them
// first. One can only say green, and only where the logs prove it
// (test_flow/cloud_credit.dart); every suite, or the analyze, for which they do
// not is run again without one and judged by that run. The merge base's runs
// never go there. docs/agent/cloud-units.md "合并门".
//
// A verdict is the exit code AND the number that actually ran: a test item in
// which nothing ran is a failure, never a pass, and a red run is compared with
// the merge base only when every suite it was given got a fair run (no
// infrastructure failure, not unplaceable) -- otherwise it is red as it is.
// One run per head at a time (test_flow/local_gate_lock.dart): a second run
// of a head being gated is refused before it posts anything; a run that died
// holding it is taken over and what it left removed. A run only ever removes
// the worktrees it recorded as its own (their paths carry its run id).
//
// Statuses (test_flow/local_gate_status.dart): each write is retried a few
// times (an idempotent POST), and before the exit every context this run
// wrote is read back from GitHub and written again where it differs; one that
// still differs is named and turns a green exit into 74.
//
// Exit code: 0 every item green (no new red), 1 some item red, 64 usage, 70
// could not set up the commit or a test dependency, 74 green here but GitHub
// could not be made to show it, 75 another run of this head is going, 77
// not permitted.
//
// Who may be merged ("合并 PR 看作者", 拍板 infra-pr-merge-gate-prt-policy):
// with --pr the PR author must be on the merge allowlist (ALLOWED_AUTHORS in
// .github/workflows/pr-merge-gate.yml, read from the base ref) or the PR must
// carry the `merge-approved` label; otherwise nothing runs and the exit is 77.
// --ref only takes a commit already on an origin branch. main.yml's
// merge-permission job applies the same rule before ci-required /
// gate-status, so `gate` is never set for a PR
// that may not be merged.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sched/sched_cloud_standing.dart' show SchedCloudStandings;
import 'sched/sched_launch.dart'
    show
        SchedReleased,
        kSchedGenerationFile,
        kSchedScopeEnv,
        schedParseGenerationRecord,
        schedReadReleased;
import 'sched/sched_model.dart'
    show
        kSchedAssistCloudEnv,
        kSchedAssistPurpose,
        kSchedGateCodexEnv,
        SchedCloudProvider,
        kSchedNoCloudEnv,
        SchedPriority,
        kSchedPriorityEnv,
        localGatePriority;
import 'sched/sched_remote_cloud.dart'
    show
        SchedCloudSigned,
        schedAssistUnits,
        schedCloudAssistNodeNames,
        schedCloudCounts,
        schedCloudReadyNodeNames;
import 'sched/sched_suites.dart' show schedDiscoverSuites;
import 'sched/sched_worker_config.dart';
import 'test_flow/cloud_credit.dart';
import 'test_flow/dist_plan.dart' show distSuiteExcludedWhole;
import 'test_flow/gh.dart' show kLocalGateDefaultRepo;
import 'test_flow/git_bash.dart';
import 'test_flow/heavy_analyze_split.dart' show heavyAnalyzeParts;
import 'test_flow/heavy_exit_codes.dart' show kHeavyHopelessExit;
import 'test_flow/heavy_job.dart' show heavyStateDir;
import 'test_flow/heavy_offload.dart' show heavyOffloadConfig;
import 'test_flow/hosted_queue.dart';
import 'test_flow/setup_steps.dart';
import 'test_flow/suite_timings.dart' show kSuiteTimingsPath, readHostedSkips;
import 'test_flow/unit_status.dart';
import 'test_flow/git_changed_paths.dart';
import 'test_flow/git_objects.dart' show commitsHere;
import 'test_flow/local_gate_baseline.dart';
import 'test_flow/local_gate_lock.dart';
import 'test_flow/local_gate_reads.dart';
import 'test_flow/local_gate_reuse.dart';
import 'test_flow/local_gate_status.dart';
import 'test_flow/merge_permission.dart';
import 'test_flow/pre_push_selection.dart' show kCiSkippedPackages;
import 'test_flow/release_assist.dart';
import 'test_flow/release_static.dart';
import 'test_flow/shared_jobs.dart';
import 'tests_for_changes.dart'
    show
        RepoFs,
        changeTriggersReference,
        extractDeclaredTriggerGlobs,
        extractRepoPathReferences,
        globToRegExp;

export 'test_flow/gh.dart' show kLocalGateDefaultRepo;
export 'test_flow/merge_permission.dart';
export 'test_flow/local_gate_reuse.dart' show kLocalGateItems;

const String kLocalGateContextPrefix = 'local-gate/';

/// The one status the develop ruleset requires (see the file header).
const String kGateContext = 'gate';

/// GitHub truncates nothing for us: a status description over 140 characters
/// is a 422.
const int kStatusDescriptionMax = 140;

const String _usage =
    'usage: dart tool/local_gate.dart (--pr=<N> | --ref=<ref>) [--base=<ref>] '
    '[--repo=owner/name] [--only=format,browser-extension,analyze,tests,packages] '
    '[--workdir=DIR] [--keep] [--dry-run] [--no-status] [--keep-hosted] [--assist-hosted]\n'
    '       dart tool/local_gate.dart --assist-release [--repo=owner/name] [--dry-run]\n'
    '       dart tool/local_gate.dart --release-static=<sha|develop> [--repo=owner/name] [--no-status]';

/// The command line.
class LocalGateOptions {
  const LocalGateOptions({
    this.pr,
    this.ref,
    this.base,
    this.repo = kLocalGateDefaultRepo,
    this.items = kLocalGateItems,
    this.workdir,
    this.keep = false,
    this.dryRun = false,
    this.postStatus = true,
    this.cancelHosted = true,
    this.assistHosted = false,
    this.assistCloud = true,
    this.assistRelease = false,
    this.releaseStatic,
  });

  /// Throws [FormatException] for anything it does not take.
  factory LocalGateOptions.parse(List<String> args) {
    int? pr;
    String? ref;
    String? base;
    String repo = kLocalGateDefaultRepo;
    List<String> items = kLocalGateItems;
    String? workdir;
    bool keep = false;
    bool dryRun = false;
    bool postStatus = true;
    bool cancelHosted = true;
    bool assistHosted = false;
    bool assistRelease = false;
    String? releaseStatic;
    bool explicitItems = false;
    for (int i = 0; i < args.length; i++) {
      final String a = args[i];
      String value(String name) {
        if (a.startsWith('$name=')) return a.substring(name.length + 1);
        if (a == name && i + 1 < args.length) return args[++i];
        throw FormatException('$name needs a value');
      }

      if (a == '--pr' || a.startsWith('--pr=')) {
        final String v = value('--pr');
        pr = int.tryParse(v);
        if (pr == null || pr <= 0) {
          throw FormatException('--pr takes a pull request number, not "$v"');
        }
      } else if (a == '--ref' || a.startsWith('--ref=')) {
        ref = value('--ref');
      } else if (a == '--base' || a.startsWith('--base=')) {
        base = value('--base');
      } else if (a == '--repo' || a.startsWith('--repo=')) {
        repo = value('--repo');
        if (!RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(repo)) {
          throw FormatException('--repo takes owner/name, not "$repo"');
        }
      } else if (a == '--only' || a.startsWith('--only=')) {
        explicitItems = true;
        final List<String> wanted = value('--only')
            .split(',')
            .map((String s) => s.trim())
            .where((String s) => s.isNotEmpty)
            .toList();
        final List<String> unknown = <String>[
          for (final String s in wanted)
            if (!kLocalGateItems.contains(s)) s,
        ];
        if (wanted.isEmpty || unknown.isNotEmpty) {
          throw FormatException(
            '--only takes items of ${kLocalGateItems.join(',')}'
            '${unknown.isEmpty ? '' : ' (unknown: ${unknown.join(',')})'}',
          );
        }
        items = <String>[
          for (final String s in kLocalGateItems)
            if (wanted.contains(s)) s,
        ];
      } else if (a == '--workdir' || a.startsWith('--workdir=')) {
        workdir = value('--workdir');
      } else if (a == '--keep') {
        keep = true;
      } else if (a == '--dry-run') {
        dryRun = true;
      } else if (a == '--no-status') {
        postStatus = false;
      } else if (a == '--assist-hosted') {
        assistHosted = true;
      } else if (a == '--assist-release') {
        assistRelease = true;
      } else if (a.startsWith('--release-static=')) {
        releaseStatic = value('--release-static');
        if (!RegExp(r'^(develop|[0-9a-f]{7,40})$').hasMatch(releaseStatic)) {
          throw FormatException(
            '--release-static takes a commit or develop, not "$releaseStatic"',
          );
        }
      } else if (a == '--keep-hosted') {
        cancelHosted = false;
      } else {
        throw FormatException('unknown argument "$a"');
      }
    }
    if (releaseStatic != null) {
      if (args.any(
        (String a) =>
            !a.startsWith('--release-static=') &&
            !a.startsWith('--repo=') &&
            a != '--no-status',
      )) {
        throw const FormatException(
          'only --repo= and --no-status go with --release-static',
        );
      }
      return LocalGateOptions(
        repo: repo,
        postStatus: postStatus,
        cancelHosted: false,
        releaseStatic: releaseStatic,
      );
    }
    if (assistRelease) {
      if (pr != null ||
          ref != null ||
          base != null ||
          workdir != null ||
          assistHosted ||
          explicitItems ||
          !postStatus ||
          keep) {
        throw const FormatException(
          '--assist-release takes the commit release.yml waits with; only '
          '--repo and --dry-run go with it',
        );
      }
      return LocalGateOptions(
        repo: repo,
        items: const <String>['tests'],
        dryRun: dryRun,
        cancelHosted: false,
        assistHosted: true,
        assistRelease: true,
      );
    }
    if ((pr == null) == (ref == null)) {
      throw const FormatException('give exactly one of --pr=<N> / --ref=<ref>');
    }
    if (assistHosted) {
      if (pr == null || base != null || !postStatus || explicitItems) {
        throw const FormatException(
          '--assist-hosted needs --pr and owns its test selection, base and unit statuses',
        );
      }
      items = const <String>['tests'];
      cancelHosted = false;
    }
    return LocalGateOptions(
      pr: pr,
      ref: ref,
      base: base,
      repo: repo,
      items: items,
      workdir: workdir,
      keep: keep,
      dryRun: dryRun,
      postStatus: postStatus,
      cancelHosted: cancelHosted,
      assistHosted: assistHosted,
    );
  }

  final int? pr;
  final String? ref;
  final String? base;
  final String repo;
  final List<String> items;
  final String? workdir;
  final bool keep;
  final bool dryRun;
  final bool postStatus;

  /// Cancel only matching PR runs once GitHub confirms this commit's gate.
  final bool cancelHosted;

  /// Contribute only verified units. Never post an item or whole gate,
  /// store a gate verdict, cancel hosted work or wait for hosted results.
  final bool assistHosted;

  /// Whether assistance may use cloud machines. False when none can take this
  /// head ([assistReachesCloud]): the owner's own machines run its units.
  final bool assistCloud;

  /// Assistance for the full run of a develop commit in release.yml
  /// (test_flow/release_assist.dart) instead of a pull request's.
  final bool assistRelease;

  /// The commit of develop whose analysis and guards are asked for before it
  /// is released ([_releaseStatic]).
  final String? releaseStatic;

  /// This run on the owner's own machines only.
  LocalGateOptions withoutCloud() => LocalGateOptions(
    pr: pr,
    ref: ref,
    base: base,
    repo: repo,
    items: items,
    workdir: workdir,
    keep: keep,
    dryRun: dryRun,
    postStatus: postStatus,
    cancelHosted: cancelHosted,
    assistHosted: assistHosted,
    assistCloud: false,
  );

  // A manual --assist-hosted invocation lacks the scheduler launcher's
  // priority override. It must not jump ahead of regular development work.
  SchedPriority priority(Map<String, String> env) =>
      assistHosted ? SchedPriority.normal : localGatePriority(env);
}

/// Exit code when the PR's author may not be merged (EX_NOPERM).
const int kLocalGateNotPermitted = 77;

/// A commit status state (the subset this tool posts).
enum GateState { pending, success, failure, error }

/// [description] cut to what the statuses API accepts.
String clipStatusDescription(String description) {
  final String oneLine = description.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (oneLine.length <= kStatusDescriptionMax) return oneLine;
  return '${oneLine.substring(0, kStatusDescriptionMax - 1)}…';
}

/// The `gh` arguments that set the `local-gate/<item>` status of [sha].
List<String> statusCommand({
  required String repo,
  required String sha,
  required String item,
  required GateState state,
  required String description,
  String? targetUrl,
}) {
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) {
    throw ArgumentError.value(sha, 'sha', 'a full 40-hex commit id');
  }
  if (!kLocalGateItems.contains(item)) {
    throw ArgumentError.value(item, 'item', 'not a local gate item');
  }
  return <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=${state.name}',
    '-f',
    'context=$kLocalGateContextPrefix$item',
    '-f',
    'description=${clipStatusDescription(description)}',
    if (targetUrl != null) ...<String>['-f', 'target_url=$targetUrl'],
  ];
}

/// The `gh` arguments that set the ruleset's `gate` status of [sha] to
/// success. There is deliberately no state parameter: `gate` is only ever
/// written green (see the file header).
List<String> gateStatusCommand({
  required String repo,
  required String sha,
  required String description,
}) {
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(sha)) {
    throw ArgumentError.value(sha, 'sha', 'a full 40-hex commit id');
  }
  return <String>[
    'api',
    '--method',
    'POST',
    'repos/$repo/statuses/$sha',
    '-f',
    'state=success',
    '-f',
    'context=$kGateContext',
    '-f',
    'description=${clipStatusDescription('local: $description')}',
  ];
}

/// Never infer the run's commit or PR from a branch name. An old local
/// process can finish after a new push or a fork can reuse a branch name.
List<int> hostedRunsToCancel(
  List<dynamic> runs, {
  required String repo,
  required String branch,
  required String sha,
  required int pr,
}) {
  final List<int> ids = <int>[];
  for (final Object? r in runs) {
    if (r is! Map<String, dynamic> ||
        r['event'] != 'pull_request' ||
        r['head_sha'] != sha ||
        r['head_branch'] != branch ||
        !const <String>{
          'queued',
          'in_progress',
          'pending',
          'waiting',
          'requested',
        }.contains(r['status'])) {
      continue;
    }
    final Object? source = r['head_repository'];
    final Object? pulls = r['pull_requests'];
    final Object? id = r['id'];
    if (source is Map<String, dynamic> &&
        source['full_name'] == repo &&
        pulls is List &&
        pulls.length == 1 &&
        pulls.single is Map<String, dynamic> &&
        (pulls.single as Map<String, dynamic>)['number'] == pr &&
        id is int &&
        id > 0) {
      ids.add(id);
    }
  }
  return ids;
}

/// Concurrent shard claimants can share a read, but never reuse a completed
/// "current" answer. Only a confirmed different SHA stops further claims.
class UnitHeadCheck {
  UnitHeadCheck(this.sha, this.readHead);

  final String sha;
  final Future<String?> Function() readHead;
  Future<bool>? _pending;
  bool _moved = false;
  bool get superseded => _moved;

  Future<bool> moved() =>
      _pending ??= _check().whenComplete(() => _pending = null);

  Future<bool> _check() async {
    if (_moved) return true;
    final String? head = await readHead();
    if (head != null &&
        RegExp(r'^[0-9a-f]{40}$').hasMatch(head) &&
        head != sha) {
      _moved = true;
    }
    return _moved;
  }
}

Future<void> cancelVerifiedHostedRuns({
  required LocalGateOptions options,
  required String sha,
  required String? branch,
  required bool fork,
  required bool verified,
  required GhRunner gh,
}) async {
  final int? pr = options.pr;
  if (!verified ||
      !options.cancelHosted ||
      !options.postStatus ||
      options.dryRun ||
      fork ||
      pr == null ||
      branch == null ||
      branch.isEmpty) {
    return;
  }
  final ProcessResult list = await gh(<String>[
    'api',
    'repos/${options.repo}/actions/runs?event=pull_request&head_sha=$sha&per_page=100',
  ]);
  if (list.exitCode != 0) {
    stderr.writeln('local_gate: cannot list hosted runs, leaving them alone');
    return;
  }
  final Object? payload;
  try {
    payload = jsonDecode('${list.stdout}');
  } on FormatException {
    stderr.writeln(
      'local_gate: unreadable run list, leaving hosted runs alone',
    );
    return;
  }
  if (payload is! Map<String, dynamic> || payload['workflow_runs'] is! List) {
    return;
  }
  final List<int> ids = hostedRunsToCancel(
    payload['workflow_runs'] as List<dynamic>,
    repo: options.repo,
    branch: branch,
    sha: sha,
    pr: pr,
  );
  for (final int id in ids) {
    final ProcessResult r = await gh(<String>[
      'run',
      'cancel',
      '$id',
      '--repo',
      options.repo,
    ]);
    if (r.exitCode == 0) {
      stdout.writeln('  cancellation requested for PR #$pr run $id on $sha');
    } else {
      stderr.writeln('local_gate: could not cancel run $id: ${r.stderr}');
    }
  }
}

/// One item's verdict.
class GateVerdict {
  const GateVerdict(
    this.ok,
    this.summary, {
    this.reds = const <GateRed>[],
    this.suites = const <String, String>{},
    this.packages = const <String, GateItemRecord>{},
    this.key,
    this.reads,
    this.setupFailed = false,
  });
  const GateVerdict.pass(String summary) : this(true, summary);
  const GateVerdict.fail(String summary) : this(false, summary);
  const GateVerdict.error(String summary)
    : this(false, summary, setupFailed: true);

  /// A setup error leaves no test outcome to record or re-use.
  final bool setupFailed;
  GateState get state {
    if (setupFailed) return GateState.error;
    return ok ? GateState.success : GateState.failure;
  }

  final bool ok;
  final String summary;

  /// Every red found, new and pre-existing (test_flow/local_gate_baseline.dart).
  final List<GateRed> reds;

  /// tests: suite -> status (local_gate_reuse.dart kSuite*).
  final Map<String, String> suites;

  /// packages: one record per package.
  final Map<String, GateItemRecord> packages;

  /// The input key of a keyed item (local_gate_reuse.dart gateItemKey) or of
  /// an observed one (local_gate_reads.dart gateObservedKey).
  final String? key;

  /// An observed item: what its run read (null: not observed in full).
  final GateReads? reads;

  GateVerdict copyWith({
    bool? ok,
    String? summary,
    List<GateRed>? reds,
    Map<String, String>? suites,
    Map<String, GateItemRecord>? packages,
    String? key,
  }) => GateVerdict(
    ok ?? this.ok,
    summary ?? this.summary,
    reds: reds ?? this.reds,
    suites: suites ?? this.suites,
    packages: packages ?? this.packages,
    key: key ?? this.key,
    reads: reads,
    setupFailed: setupFailed,
  );

  GateItemRecord toRecord() => GateItemRecord(
    ok: ok,
    summary: summary,
    key: key,
    suites: suites,
    reds: reds,
    packages: packages,
    reads: reads,
  );

  @override
  String toString() {
    if (setupFailed) return 'ERROR: $summary';
    return '${ok ? 'PASS' : 'FAIL'}: $summary';
  }
}

/// An --only run extends this commit's record. Keep other items' results,
/// but a setup error has no verdict and must not complete a whole gate run
/// (including when an older result of that item was on file).
Map<String, GateItemRecord> recordedGateItems(
  GateRecord? earlier,
  Map<String, GateVerdict> found,
) => <String, GateItemRecord>{
  if (earlier != null)
    for (final MapEntry<String, GateItemRecord> e in earlier.items.entries)
      if (!found.containsKey(e.key)) e.key: e.value,
  for (final MapEntry<String, GateVerdict> e in found.entries)
    if (!e.value.setupFailed) e.key: e.value.toRecord(),
};

/// The verdict of an item whose head run was red, from its classified
/// [reds]: green when none is new. [ran] says what ran (for the summary).
GateVerdict verdictFromReds(
  List<GateRed> reds, {
  required String ran,
  Map<String, String> suites = const <String, String>{},
}) {
  final List<GateRed> fresh = <GateRed>[
    for (final GateRed r in reds)
      if (r.kind == GateRedKind.fresh) r,
  ];
  final List<GateRed> machine = <GateRed>[
    for (final GateRed r in reds)
      if (r.kind == GateRedKind.machine) r,
  ];
  final int old = reds.length - fresh.length - machine.length;
  if (fresh.isNotEmpty) {
    final List<String> subjects = <String>{
      for (final GateRed r in fresh) r.subject,
    }.toList();
    return GateVerdict(
      false,
      '${fresh.length} new red(s) in ${subjects.length}: '
      '${subjects.take(3).join(', ')}${subjects.length > 3 ? ', ...' : ''}'
      '${old == 0 ? '' : '; $old pre-existing'}'
      '${machineRedsText(machine)}',
      reds: reds,
      suites: suites,
    );
  }
  return GateVerdict(
    true,
    'no new red ($ran); $old pre-existing${machineRedsText(machine)}',
    reds: reds,
    suites: suites,
  );
}

/// The [GateRedKind.machine] ones of [reds] in a few words, to go behind a
/// summary: how many suites were red on which machine alone. '' when none.
String machineRedsText(Iterable<GateRed> reds) {
  final Map<String, Set<String>> byNode = <String, Set<String>>{};
  for (final GateRed r in reds) {
    if (r.kind == GateRedKind.machine) {
      (byNode[r.node ?? '?'] ??= <String>{}).add(r.subject);
    }
  }
  return <String>[
    for (final MapEntry<String, Set<String>> e in byNode.entries)
      "; ${e.value.length} suite(s) ${e.key}'s own fault: "
          '${e.value.take(2).map((String s) => s.split('/').last).join(', ')}'
          '${e.value.length > 2 ? ', ...' : ''}',
  ].join();
}

/// [v] with its pre-existing reds checked against [registry]: green only
/// when every one is named by an open BUG; the summary names the BUGs, or
/// the reds no BUG names.
GateVerdict withRegistry(GateVerdict v, GateBugRegistry registry) {
  final List<GateRed> old = <GateRed>[
    for (final GateRed r in v.reds)
      if (r.kind == GateRedKind.preexisting) r,
  ];
  if (old.isEmpty) return v;
  final Set<String> bugs = <String>{};
  final List<GateRed> unregistered = <GateRed>[];
  for (final GateRed r in old) {
    final String? id = registry.bugFor(r);
    if (id == null) {
      unregistered.add(r);
    } else {
      bugs.add(id.split('-').take(2).join('-'));
    }
  }
  if (unregistered.isNotEmpty) {
    final List<String> subjects = <String>{
      for (final GateRed r in unregistered) r.subject,
    }.toList();
    return v.copyWith(
      ok: false,
      summary:
          '${unregistered.length} pre-existing red(s) in no open BUG '
          '(dart run tool/bug.dart new): ${subjects.take(3).join(', ')}'
          '${subjects.length > 3 ? ', ...' : ''}; ${v.summary}',
    );
  }
  return v.copyWith(
    summary: '${v.summary} (${(bugs.toList()..sort()).join(' ')})',
  );
}

String? _lastLineStarting(String output, String prefix) {
  String? hit;
  for (final String line in const LineSplitter().convert(output)) {
    if (line.startsWith(prefix)) hit = line;
  }
  return hit;
}

/// What [judgeDistTest] says of a green run of nothing.
const String kNoTestsRan = '0 tests ran';

/// dist_test.dart's tests verdict: exit 0, `DIST TEST VERDICT: PASSED` and at
/// least one test ran.
GateVerdict judgeDistTest(int exitCode, String output) {
  final String? line = _lastLineStarting(output, 'DIST TEST VERDICT:');
  if (line == null) {
    return GateVerdict.fail('no DIST TEST VERDICT line (exit $exitCode)');
  }
  final RegExpMatch? ran = RegExp(r'(\d+) tests ran').firstMatch(line);
  final int tests = ran == null ? 0 : int.parse(ran.group(1)!);
  final String verdict = line.substring('DIST TEST VERDICT:'.length).trim();
  if (exitCode != 0 || !verdict.startsWith('PASSED')) {
    return GateVerdict.fail('exit $exitCode: $verdict');
  }
  if (tests == 0) return const GateVerdict.fail(kNoTestsRan);
  final RegExpMatch? suites = RegExp(r'(\d+) of (\d+) suites').firstMatch(line);
  final RegExpMatch? left = RegExp(
    r'(\d+) suite\(s\) not run here',
  ).firstMatch(line);
  return GateVerdict.pass(
    '$tests tests passed'
    '${suites == null ? '' : ' in ${suites.group(1)}/${suites.group(2)} suites'}'
    '${left == null ? '' : ', ${left.group(1)} suite(s) no node can run'}',
  );
}

/// The suites of a merge gate's run [head] of [files] that run again without
/// cloud machines: with any there, whatever [unproven] says is not proven
/// green, and whatever got no fair run (on one of its platforms), which they
/// may be the reason of. Empty when no cloud machine was given any of it, all
/// of [files] when the journal cannot be read whole or the run was not
/// [finished] ([gateRunFinished]): what was never handed out has no line
/// anywhere, and a suite that has its fair run may still lack the one of its
/// other platform (BUG-6438).
Set<String> gateSuitesAgain(
  GateDistRun head,
  CloudUnproven unproven,
  List<String> files, {
  required bool finished,
  bool hostedUnit = false,
}) => !unproven.used
    ? const <String>{}
    : unproven.unreadable || !finished
    ? files.toSet()
    : <String>{
        ...unproven.why.keys,
        ...head.noFairRun,
        // Waiting the same wait for the same machine again brings nothing.
        ...hostedUnit
            ? head.unplaceable.difference(head.unservedCopies)
            : head.unplaceable,
        ...head.unretried,
        ...head.unaccounted(files),
      };

/// Whether the dist_test run that left [dir] went to its end, red or green:
/// only then does it write its summary (sched_dist_job.dart `_finish`). One cut
/// off (timed out, taken over, the scheduler gone) leaves none.
bool gateRunFinished(Directory dir) =>
    File('${dir.path}/summary.md').existsSync();

/// [files] without the suites every test of which `--exclude-tags golden`
/// leaves out: dist_test does not plan them, so they would be waited for, or
/// asked for again, in vain (BUG-6438). All of [files] when nothing else is
/// left: a run of nothing stays no result.
List<String> gateRunnableSuites(String appDir, List<String> files) {
  bool runs(String f) {
    final File source = File('$appDir/$f');
    return !source.existsSync() ||
        !distSuiteExcludedWhole(source.readAsStringSync(), const <String>{
          'golden',
        });
  }

  final List<String> kept = files.where(runs).toList();
  return kept.isEmpty ? files : kept;
}

/// [v], what [judgeDistTest] says of [run] (exit code [exitCode]) of a unit
/// that stands for a hosted shard, or green when all it lacks is copies for a
/// platform the hosted shard does not run on ([GateDistRun.unservedCopies]).
GateVerdict judgeHostedUnit(
  GateVerdict v,
  int exitCode,
  GateDistRun run,
  List<String> files,
) {
  if (v.ok ||
      exitCode != kHeavyHopelessExit ||
      run.unservedCopies.isEmpty ||
      run.red.isNotEmpty ||
      run.noFairRun.isNotEmpty ||
      run.unretried.isNotEmpty ||
      run.unplaceable.difference(run.unservedCopies).isNotEmpty ||
      run.unaccounted(files).isNotEmpty) {
    return v;
  }
  return GateVerdict.pass(
    '${files.length} suites green; no machine was free for the extra copy '
    'on another platform of ${run.unservedCopies.length}: '
    '${run.unservedCopies.take(5).join(', ')}',
  );
}

/// The verdict of a run of [files] whose suites [again] ran a second time:
/// [head] is both runs together (GateDistRun.replaced), [later] what
/// [judgeDistTest] says of the second. Green only when that one is and every
/// suite of either is accounted for and green.
GateVerdict judgeRunAgain(
  GateDistRun head,
  GateVerdict later, {
  required List<String> files,
  required Set<String> again,
  bool hostedUnit = false,
}) {
  final String ran =
      '${files.length - again.length} of ${files.length} suites settled with '
      'cloud machines, ${again.length} again without: ${later.summary}';
  final int open = <String>{
    ...head.noFairRun,
    ...hostedUnit
        ? head.unplaceable.difference(head.unservedCopies)
        : head.unplaceable,
    ...head.unaccounted(files),
  }.length;
  // Of a few suites every test may be filtered out (golden); of all of them
  // that is no result.
  final bool laterOk =
      later.ok || (later.summary == kNoTestsRan && again.length < files.length);
  if (laterOk && head.red.isEmpty && open == 0) return GateVerdict.pass(ran);
  return GateVerdict.fail(
    '${head.red.length} red, $open without a fair run; $ran',
  );
}

/// dist_test.dart --analyze's verdict: exit 0 and `DIST ANALYZE: ... -> exit 0`.
GateVerdict judgeDistAnalyze(int exitCode, String output) {
  final String? line = _lastLineStarting(output, 'DIST ANALYZE:');
  final RegExpMatch? issues = RegExp(
    r'^(\d+) issues? found',
    multiLine: true,
  ).firstMatch(output);
  if (line == null) {
    // Placed on this machine, dist_test runs the analyze itself and prints
    // no DIST ANALYZE line: the analyzer's own summary and the exit code.
    if (exitCode == 0 &&
        RegExp(r'^No issues found!', multiLine: true).hasMatch(output)) {
      return GateVerdict.pass('flutter analyze clean (ran here)');
    }
    return GateVerdict.fail(
      issues == null
          ? 'no analyzer verdict (exit $exitCode)'
          : 'exit $exitCode, ${issues.group(1)} issue(s) (ran here)',
    );
  }
  final String verdict = line.substring('DIST ANALYZE:'.length).trim();
  if (exitCode != 0 || !RegExp(r'-> exit 0\s*$').hasMatch(line)) {
    return GateVerdict.fail(
      'exit $exitCode${issues == null ? '' : ', ${issues.group(1)} issue(s)'}: $verdict',
    );
  }
  return GateVerdict.pass('flutter analyze clean ($verdict)');
}

/// The green verdict of the analyze run as parts ([runs]: per top-level
/// directory, test_flow/heavy_analyze_split.dart heavyAnalyzeParts), or why
/// there is none: every part must be clean by the whole run's own rules,
/// and by [cloudAnalyzeUnproven] where a cloud machine ran it. Never a red:
/// the whole app is then analyzed again without a cloud machine, and that
/// run is judged.
({GateVerdict? green, String why}) judgeAnalyzeParts(
  Map<String, ({int exitCode, String output})> runs,
) {
  final List<String> bad = <String>[];
  final List<String> ran = <String>[];
  runs.forEach((String part, ({int exitCode, String output}) r) {
    final String node = gateAnalyzeNode(r.output);
    final GateVerdict v = judgeDistAnalyze(r.exitCode, r.output);
    final String? why = v.ok
        ? cloudAnalyzeUnproven(node, r.exitCode, r.output)
        : v.summary;
    why == null ? ran.add('$part on $node') : bad.add('$part: $why');
  });
  if (runs.isEmpty) bad.add('no parts');
  return bad.isEmpty
      ? (
          green: GateVerdict.pass('flutter analyze clean (${ran.join(', ')})'),
          why: '',
        )
      : (green: null, why: bad.join('; '));
}

/// `node --test`'s verdict: exit 0 and at least one test ran.
GateVerdict judgeNodeTests(int exitCode, String output) {
  final RegExpMatch? tests = RegExp(
    r'^(?:ℹ|#) tests (\d+)\s*$',
    multiLine: true,
  ).firstMatch(output);
  final int n = tests == null ? 0 : int.parse(tests.group(1)!);
  if (exitCode != 0) return GateVerdict.fail('node --test exit $exitCode');
  if (n == 0) return const GateVerdict.fail('0 node tests ran');
  return GateVerdict.pass('$n node tests passed');
}

/// The browser-extension job of main.yml. Only the mirror, popup and
/// extension checks are reproducible from the observed checkout and Node.
/// test/js ignores its lockfile. Even a cached success must install and run
/// it again: npm can resolve different transitive dependencies (BUG-6498).
Future<GateVerdict> runBrowserExtensionGate({
  required String workdir,
  required File log,
  required GateTree tree,
  required String nodeToolchain,
  required List<GateRecord> records,
  required String mergeBase,
  Future<({int exitCode, String output})> Function(
    String exe,
    List<String> args,
    String cwd,
    Map<String, String>? environment,
  )?
  runner,
}) async {
  Future<_Ran> run(
    String exe,
    List<String> args,
    String cwd, [
    Map<String, String>? environment,
  ]) async {
    if (runner == null) {
      return _run(exe, args, cwd: cwd, log: log, environment: environment);
    }
    final ({int exitCode, String output}) r = await runner(
      exe,
      args,
      cwd,
      environment,
    );
    return _Ran(r.exitCode, r.output);
  }

  const String item = 'browser-extension';
  final GateRecord? cached = reusableByReads(
    records,
    item,
    tree: tree,
    toolchain: nodeToolchain,
    mergeBase: mergeBase,
  );
  final GateReads? reads;
  final String summary;
  if (cached != null) {
    reads = cached.items[item]!.reads;
    summary =
        'mirror, popup and extension reused from ${cached.sha.substring(0, 10)}';
    log.writeAsStringSync('$summary (same inputs)\n', mode: FileMode.append);
  } else {
    final Directory observe = Directory(
      '${log.parent.path}/browser-extension-reads',
    );
    final Map<String, String> env = gateReadRecorderEnv(
      dir: observe,
      root: workdir,
    );
    final _Ran mirror = await run(
      'node',
      <String>['tools/browser-extension/scripts/sync-mirrors.mjs', '--check'],
      workdir,
      env,
    );
    if (mirror.exitCode != 0) {
      return GateVerdict.fail('mirror check exit ${mirror.exitCode}');
    }
    final String extension = '$workdir/tools/browser-extension';
    List<String> suitesIn(String dir, String suffix) =>
        Directory(dir)
            .listSync()
            .whereType<File>()
            .map((File f) => f.uri.pathSegments.last)
            .where((String n) => n.endsWith(suffix))
            .toList()
          ..sort();
    final _Ran tests = await run(
      'node',
      <String>['--test', ...suitesIn(extension, '.test.js')],
      extension,
      env,
    );
    final GateVerdict v = judgeNodeTests(tests.exitCode, tests.output);
    if (!v.ok) return v;
    final _Ran popup = await run(
      'node',
      <String>[
        '--test',
        for (final String name in suitesIn('$workdir/tools/popup', '.test.mjs'))
          'tools/popup/$name',
      ],
      workdir,
      env,
    );
    final GateVerdict split = judgeNodeTests(popup.exitCode, popup.output);
    if (!split.ok) return split;
    summary = 'extension: ${v.summary}; popup: ${split.summary}';
    final GateReadsResult seen = collectGateReads(
      dir: observe,
      workdir: workdir,
      tree: tree,
    );
    reads = seen.reads;
    if (reads == null) {
      log.writeAsStringSync(
        'reads not observed in full (${seen.blind}); '
        'this result will not be re-used\n',
        mode: FileMode.append,
      );
    }
  }

  // These two commands are outside the recorded subset. Keep the recorder's
  // untracked-file check strict, including any node_modules it actually sees.
  final String js = '$workdir/test/js';
  final _Ran install = await run(
    Platform.isWindows ? 'npm.cmd' : 'npm',
    const <String>['install'],
    js,
    const <String, String>{
      'npm_config_ignore_scripts': 'true',
      'npm_config_audit': 'false',
    },
  );
  if (install.exitCode != 0) {
    return GateVerdict.error(
      'test/js did not run: npm install exit ${install.exitCode}',
    );
  }
  final _Ran jsdom = await run('node', const <String>['--test'], js);
  final GateVerdict behavior = judgeNodeTests(jsdom.exitCode, jsdom.output);
  if (!behavior.ok) {
    return behavior.copyWith(summary: 'test/js: ${behavior.summary}');
  }
  return GateVerdict(
    true,
    '$summary; test/js: ${behavior.summary}',
    key: reads == null
        ? null
        : gateObservedKey(
            item: item,
            tree: tree,
            toolchain: nodeToolchain,
            reads: reads,
            version: kLocalGateRecordVersion,
          ),
    reads: reads,
  );
}

/// The test files of `pre_push_check.dart --list`, relative to `fushi/`. It
/// prints them repo-relative (`  fushi/test/x_test.dart  [why]`); a bare
/// `test/...` is taken as already relative.
///
/// BUG-5916 (2026-12-07): this only matched the bare form, so every listed
/// test was dropped and the tests item ran the scope guards alone -- the
/// path / import-selected tests the hosted affected-tests runs (and that were
/// red on develop) never ran here. [prePushListCount] cross-checks the count.
List<String> parsePrePushList(String output) => <String>[
  for (final RegExpMatch m in RegExp(
    r'^\s+(?:fushi/)?(test/\S+_test\.dart)\s+\[',
    multiLine: true,
  ).allMatches(output))
    m.group(1)!,
];

/// The count `pre_push_check.dart --list` announces (`  app tests: N = ...`),
/// or null when the line is missing.
int? prePushListCount(String output) {
  final RegExpMatch? m = RegExp(
    r'^\s*app tests: (\d+)\b',
    multiLine: true,
  ).firstMatch(output);
  return m == null ? null : int.parse(m.group(1)!);
}

/// The selection is only trusted when every announced test was parsed: a
/// format drift must turn the item red, not silently shrink what it runs.
String? prePushListMismatch(String output) {
  final int? announced = prePushListCount(output);
  final int parsed = parsePrePushList(output).toSet().length;
  if (announced == null) {
    // Its one legitimate count-less output: no change against the base.
    if (parsed == 0 && output.contains('nothing to check')) return null;
    return 'pre_push_check --list printed no app tests count';
  }
  if (announced != parsed) {
    return 'pre_push_check --list announced $announced app tests, '
        'parsed $parsed';
  }
  return null;
}

/// A plain path list (one per line, as tests_for_changes prints it).
List<String> parsePathList(String output) => <String>[
  for (final String line in const LineSplitter().convert(output))
    if (line.trim().isNotEmpty && !line.trimLeft().startsWith('#')) line.trim(),
];

/// The workspace packages whose tests the change needs: `packages/<name>` of a
/// changed file, without fushi_server (server-gate.yml) and without packages
/// that have no tests ([hasTests]). [every] (the packages of the checkout) when
/// the hosted run tests all of them ([hostedTestsEveryPackage]).
List<String> changedPackages(
  Iterable<String> changed,
  bool Function(String package) hasTests, {
  Iterable<String> every = const <String>[],
}) {
  final Set<String> out = <String>{
    for (final String package in every)
      if (package != 'packages/fushi_server' &&
          !kCiSkippedPackages.contains(package.split('/').last) &&
          hasTests(package))
        package,
  };
  for (final String path in changed) {
    final RegExpMatch? m = RegExp(r'^packages/([^/]+)/').firstMatch(path);
    if (m == null || m.group(1) == 'fushi_server') continue;
    final String package = 'packages/${m.group(1)}';
    if (hasTests(package)) out.add(package);
  }
  return out.toList()..sort();
}

// ---- units of the full suite ----------------------------------------------

/// How many units the local gate hands out at once: a unit stops counting once
/// next to none of its suites waits for a machine any more
/// ([LocalUnitQueue.feeding]), so that its tail -- the last suites, the re-runs
/// of its reds, the merge-base comparison -- does not leave the machines without
/// work.
const int kLocalGateUnitConcurrency = 2;

/// The regular expression main.yml's plan matches changed files against to
/// decide a full run (`pattern='^(...)'` of its "Decide fast gate vs full
/// suite" step), or null when the step or the line is missing. Read from the
/// gated commit's own main.yml: that is the file its hosted run uses.
RegExp? parseFullSuitePattern(String mainWorkflow) =>
    _planPattern(mainWorkflow, 'pattern');

/// The pattern of the same step for changes after which every package is tested
/// (`all_packages='^(...)'`: trees package tests read), or null when the commit
/// has no such rule.
RegExp? parseAllPackagesPattern(String mainWorkflow) =>
    _planPattern(mainWorkflow, 'all_packages');

/// Whether the hosted run of the commit tests every package, not only the
/// changed ones: always in a full run, else when a changed file matches
/// main.yml's all_packages.
bool hostedTestsEveryPackage({
  required bool full,
  required List<String> changed,
  required RegExp? allPackages,
}) => full || (allPackages != null && changed.any(allPackages.hasMatch));

RegExp? _planPattern(String mainWorkflow, String variable) {
  final int step = mainWorkflow.indexOf(
    '- name: Decide fast gate vs full suite',
  );
  if (step < 0) return null;
  final RegExpMatch? m = RegExp(
    "^\\s*$variable='([^']+)'\\s*\$",
    multiLine: true,
  ).firstMatch(mainWorkflow.substring(step));
  if (m == null) return null;
  try {
    return RegExp(m.group(1)!);
  } on FormatException {
    return null;
  }
}

/// Why this gate runs the full suite on this commit, or null when the fast
/// selection is enough. The rule of plan's "Decide fast gate vs full suite"
/// step (main.yml), with two cases the hosted run leaves to develop because a
/// merge does not wait for it (2026-12-31), and this one does not: a fork PR,
/// and a changed file matching [pattern], which the selection cannot judge. In
/// order: not a pull request (`--ref`: the hosted
/// equivalent is a workflow_dispatch), a base other than develop, a fork PR, the `full-ci` label, an empty or possibly truncated
/// change list, or a changed file matching [pattern] (null: the pattern could
/// not be read -- fail safe, full).
String? hostedFullReason({
  required bool pullRequest,
  required String? baseRef,
  required bool fork,
  required List<String> labels,
  required List<String> changed,
  required RegExp? pattern,
}) {
  if (!pullRequest) return 'not a pull request (the hosted run is a dispatch)';
  if (baseRef != 'develop') return 'base branch is $baseRef';
  if (fork) return 'fork PR';
  if (labels.contains('full-ci')) return 'full-ci label';
  if (changed.isEmpty) return 'empty changed-file list';
  if (changed.length >= 3000) return 'changed-file list may be truncated';
  if (pattern == null) return "main.yml plan's full-suite pattern not found";
  for (final String path in changed) {
    if (pattern.hasMatch(path)) return 'changed $path';
  }
  return null;
}

/// Why the hosted run of a pull request is the full one, or null when it is the
/// fast gate: main.yml's "Decide fast gate vs full suite" itself, without what
/// [hostedFullReason] adds for this gate. A fork's is never assisted.
String? hostedUnitsReason({
  required String? baseRef,
  required List<String> labels,
  required List<String> changed,
}) {
  if (baseRef != 'develop') return 'base branch is $baseRef';
  if (labels.contains('full-ci')) return 'full-ci label';
  if (changed.isEmpty) return 'empty changed-file list';
  if (changed.length >= 3000) return 'changed-file list may be truncated';
  return null;
}

/// The units of `0..total-1` the hosted run is running right now: its
/// `unit-tests (<i>/<total>)` check runs that are in progress. [checkRuns]
/// are `{name, status}` objects of the commit's check runs.
Set<int> hostedRunningUnits(List<Map<String, dynamic>> checkRuns, int total) {
  final RegExp name = RegExp(r'^unit-tests \((\d+)/(\d+)\)$');
  return <int>{
    for (final Map<String, dynamic> r in checkRuns)
      if (r['status'] == 'in_progress')
        if (name.firstMatch('${r['name']}') case final RegExpMatch m)
          if (int.parse(m.group(2)!) == total && int.parse(m.group(1)!) < total)
            int.parse(m.group(1)!),
  };
}

/// Only an unambiguous queued Actions check for this exact head counts.
/// A second active or finished check takes precedence over a queued copy.
Set<int> queuedHostedUnits(
  List<Map<String, dynamic>> checks,
  String sha,
  int total,
) {
  final Set<int> queued = <int>{};
  final Set<int> unavailable = <int>{};
  for (final Map<String, dynamic> row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    for (int i = 0; i < total; i++) {
      if (row['name'] != 'unit-tests ($i/$total)') continue;
      (row['status'] == 'queued' ? queued : unavailable).add(i);
    }
  }
  return queued.difference(unavailable);
}

// GitHub creates no shard checks until host-test-libs finishes. While
// that dependency queues, offer only the last shard to the idle worker.
// The caller must verify the owning plan and its full-suite timing log.
// Any matrix evidence (even from a different partition) ends speculation.
Set<int> assistCandidates(
  List<Map<String, dynamic>> checks,
  String sha,
  int total,
) {
  final queued = queuedHostedUnits(checks, sha, total);
  if (queued.isNotEmpty ||
      total < 1 ||
      queuedLibraryJobs(checks, sha).isEmpty) {
    return queued;
  }
  return {total - 1};
}

/// A failed request, including malformed or incomplete pagination, is
/// different from a successful request that found no waiting work.
Future<List<Map<String, dynamic>>?> hostedChecks(
  String repo,
  String sha, {
  GhRunner runner = runGh,
}) async {
  final ProcessResult r = await runner(<String>[
    'api',
    '--paginate',
    'repos/$repo/commits/$sha/check-runs?per_page=100',
    '--jq',
    '.check_runs[] | {name, status, conclusion, details_url, head_sha, app: .app.slug} | @json',
  ]);
  if (r.exitCode != 0) {
    stderr.writeln('  [units] could not list hosted checks: ${r.stderr}');
    return null;
  }
  final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[];
  try {
    for (final String line in const LineSplitter().convert(
      r.stdout.toString(),
    )) {
      if (line.trim().isEmpty) continue;
      Object? value = jsonDecode(line);
      if (value is String) value = jsonDecode(value);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('invalid check run');
      }
      rows.add(value);
    }
  } on FormatException catch (e) {
    stderr.writeln('  [units] unreadable checks: ${e.message}');
    return null;
  }
  return rows;
}

/// A timing label is scheduling input, never evidence of passing a unit.
/// The plan resolves it before the matrix starts. The commit pin is not
/// published until shard zero *finishes*, often after the queue is empty.
typedef HostedUnitPlan = ({String run, String job});

HostedUnitPlan? queuedUnitPlan(
  List<Map<String, dynamic>> checks,
  String repo,
  String sha,
  int total,
) {
  final Set<int> queued = queuedHostedUnits(checks, sha, total);
  final Set<String> names = queued.isEmpty
      ? queuedLibraryJobs(checks, sha)
      : {for (final i in queued) 'unit-tests ($i/$total)'};
  final Set<String> runs = {};
  final Set<HostedUnitPlan> plans = {};
  final url = RegExp(
    '^https://github[.]com/${RegExp.escape(repo)}/actions/runs/'
    r'([0-9]+)/job/([0-9]+)$',
    caseSensitive: false,
  );
  for (final row in checks) {
    if (row['app'] != 'github-actions' || row['head_sha'] != sha) continue;
    final match = url.firstMatch('${row['details_url']}');
    if (names.contains(row['name']) && row['status'] == 'queued') {
      if (match == null) return null;
      runs.add(match[1]!);
    } else if (match != null &&
        row['name'] == 'plan' &&
        row['status'] == 'completed' &&
        row['conclusion'] == 'success') {
      plans.add((run: match[1]!, job: match[2]!));
    }
  }
  if (runs.length != 1) return null;
  return plans.where((p) => p.run == runs.single).singleOrNull;
}

/// The runner starting is too early: until its unit check finishes it can
/// still reuse our result. Require the test step itself on the exact plan.
Future<bool> hostedTestsStarted({
  required String repo,
  required String sha,
  required HostedUnitPlan plan,
  required int index,
  required int total,
  GhRunner runner = runGh,
}) async {
  try {
    final response = await runner([
      'api',
      'repos/$repo/actions/runs/${plan.run}/jobs?filter=latest&per_page=100',
    ]);
    if (response.exitCode != 0) return false;
    final data = jsonDecode(response.stdout.toString());
    if (data is! Map || data['jobs'] is! List) return false;
    final jobs = data['jobs'] as List;
    if (jobs.length != data['total_count']) return false;
    Map? job(String name) => jobs
        .whereType<Map>()
        .where(
          (j) =>
              j['name'] == name &&
              j['head_sha'] == sha &&
              j['run_id'].toString() == plan.run,
        )
        .singleOrNull;
    final owner = job('plan');
    if (owner == null ||
        owner['id'].toString() != plan.job ||
        owner['conclusion'] != 'success') {
      return false;
    }
    final shard = job('unit-tests ($index/$total)');
    final steps = shard?['steps'];
    if (steps is! List) return false;
    final test = steps
        .whereType<Map>()
        .where(
          (s) =>
              s['name'] ==
              'Run unit tests (main app, file shard $index/$total)',
        )
        .singleOrNull;
    return test?['status'] == 'in_progress' ||
        (test?['status'] == 'completed' && test?['conclusion'] == 'success');
  } on FormatException {
    return false;
  } on ProcessException {
    return false;
  }
}

/// Only the helper's own client consumes the signal. Never kill a process
/// by PID or cancel an Actions run when the matrix catches up.
Future<T> whileAssisting<T>({
  required File signal,
  required Future<bool> Function() started,
  UnitHeadCheck? head,
  required Future<T> Function() run,
  Duration interval = const Duration(minutes: 1),
}) async {
  bool checking = false;
  final timer = Timer.periodic(interval, (timer) async {
    if (checking) return;
    checking = true;
    try {
      // A superseded PR can leave thousands of tests running before
      // the next claim. Only a confirmed different head ends this work.
      final bool moved = head != null && await head.moved();
      if (!timer.isActive || (!moved && !await started())) return;
      if (timer.isActive && signal.parent.existsSync()) {
        final output = moved
            ? File('${signal.parent.path}/$kMovedUnitFile')
            : signal;
        output.writeAsStringSync('started');
        timer.cancel();
      }
    } on ProcessException {
      // A failed probe is not evidence. Try again on the next tick.
    } on FileSystemException {
      // The client may not have opened its directory yet.
    } finally {
      checking = false;
    }
  });
  try {
    return await run();
  } finally {
    timer.cancel();
  }
}

/// Read only the exact unit_status_ci.dart resolve record. Do not log the
/// job's output, guess the newest artifact, or publish a pin from this read.
Future<String?> hostedPlanTable(
  String repo,
  String sha,
  HostedUnitPlan plan, {
  GhRunner runner = runGh,
}) async {
  final r = await runner(['api', 'repos/$repo/actions/jobs/${plan.job}/logs']);
  if (r.exitCode != 0) return null;
  final record = RegExp(
    r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z Units of '
    '${RegExp.escape(sha)}: table '
    r'(\S+)(?: \(pinned earlier; the newest pick was \S+\))?$',
  );
  final labels = const LineSplitter()
      .convert(r.stdout.toString())
      .map(record.firstMatch)
      .whereType<RegExpMatch>()
      .map((m) => m[1]!);
  final label = labels.singleOrNull;
  return label != null && tableArtifactId(label) != null ? label : null;
}

/// The order the local gate takes units in: from the highest index down --
/// when the hosted matrix is short of runners its shards start from index 0
/// up, so the two sides work from opposite ends -- and the units a hosted
/// shard is running right now last: they are probably done by the time the
/// rest is, and the statuses are re-read before each unit.
List<int> unitClaimOrder(int total, Set<int> hostedRunning) => <int>[
  for (int i = total - 1; i >= 0; i--)
    if (!hostedRunning.contains(i)) i,
  for (int i = total - 1; i >= 0; i--)
    if (hostedRunning.contains(i)) i,
];

/// The hosted gate and the local final read accept the same proof: one
/// complete partition for this commit. A missing or partial read proves
/// nothing, even if units from different partitions cover all indices.
GateVerdict? completedUnitVerdict(List<CommitStatus>? statuses, int total) {
  if (statuses == null) return null;
  final String? complete = fullyGreenDigest(statuses, total: total);
  return complete == null
      ? null
      : GateVerdict.pass(
          '$total/$total units green (digest $complete; all confirmed on GitHub)',
        );
}

typedef HostedPlacement = ({Set<int> running, Set<int> queued});

/// A claim is exclusive within this gate. Workers requesting work together
/// share only the in-flight GitHub reads. A later claim sees the latest
/// hosted placements; an in-progress check is never evidence of success.
class LocalUnitQueue {
  LocalUnitQueue({
    required this.total,
    required this.digest,
    required this.readStatuses,
    required this.readPlacement,
    this.queuedOnly = false,
    this.width = kLocalGateUnitConcurrency,
  }) : _remaining = <int>{for (int i = 0; i < total; i++) i};

  final int total;
  final String digest;
  final Future<List<CommitStatus>?> Function() readStatuses;
  final Future<HostedPlacement> Function() readPlacement;
  final bool queuedOnly;

  /// How many units run at once. What a unit still has to run on this machine
  /// (a few suites a cloud machine cannot) must not leave those idle.
  final int width;
  final Set<int> _remaining;
  final List<int> greenElsewhere = <int>[];
  Future<HostedPlacement>? _pending;
  Future<List<CommitStatus>?>? _reading;

  // Share concurrent requests only. Each subsequent poll sees a fresh list
  // scoped to the head SHA by statusListCommand, just like claim().
  Future<List<CommitStatus>?> _statuses() =>
      _reading ??= readStatuses().whenComplete(() => _reading = null);

  Future<bool> confirmed(int index) async {
    try {
      final statuses = await _statuses();
      return statuses != null &&
          unitGreen(statuses, index: index, total: total, digest: digest);
    } on ProcessException {
      return false;
    }
  }

  bool get hasWork => _remaining.isNotEmpty;
  int _out = 0;

  Future<void> Function()? _worker;
  Completer<void>? _idle;
  (Object, StackTrace)? _failed;
  int _workers = 0;

  /// [width] workers, each of which claims unit after unit, and one more for
  /// each unit that is [feeding] no longer; done once all of them are.
  Future<void> runWorkers(Future<void> Function() worker) async {
    _worker = worker;
    final Completer<void> idle = _idle = Completer<void>();
    for (int w = 0; w < width; w++) {
      _startWorker();
    }
    await idle.future;
    if (_failed case (final Object e, final StackTrace st)?) {
      Error.throwWithStackTrace(e, st);
    }
  }

  void _startWorker() {
    _workers++;
    unawaited(
      _worker!()
          .then<void>(
            (_) {},
            onError: (Object e, StackTrace st) => _failed ??= (e, st),
          )
          .whenComplete(() {
            if (--_workers == 0) _idle!.complete();
          }),
    );
  }

  /// Runs [unit], a claimed one, and lets another worker start as soon as
  /// [handedOut] is there: what is left of the unit then is its tail. True: the
  /// worker of [unit] is to stop after it, the other one took its place.
  Future<({T result, bool replaced})> feeding<T>(
    File handedOut,
    Future<T> Function() unit, {
    Duration every = const Duration(seconds: 2),
  }) async {
    // A run of this head before left one.
    if (handedOut.existsSync()) handedOut.deleteSync();
    bool replaced = false;
    final Timer look = Timer.periodic(every, (Timer t) {
      if (!handedOut.existsSync()) return;
      t.cancel();
      if (!hasWork) return;
      replaced = true;
      _startWorker();
    });
    try {
      return (result: await unit(), replaced: replaced);
    } finally {
      look.cancel();
    }
  }

  /// [claim], and for a helper: while another of its units still runs, waits
  /// for one to be queued (the matrix may not exist yet when the first is
  /// claimed). Pair each unit with [finished].
  Future<({int index, bool hosted})?> next({
    Duration every = const Duration(seconds: 60),
  }) async {
    while (true) {
      ({int index, bool hosted})? c;
      try {
        c = await claim();
      } on Object {
        // GitHub not readable: no new unit, and no harm to the one that runs.
        if (!queuedOnly || _out == 0) rethrow;
      }
      if (c != null) {
        _out++;
        return c;
      }
      if (!queuedOnly || !hasWork || _out == 0) return null;
      await Future<void>.delayed(every);
    }
  }

  /// A unit of [next] is over, whatever came of it.
  void finished() => _out--;

  Future<HostedPlacement> _refresh() async {
    final (statuses, placement) = await (_statuses(), readPlacement()).wait;
    if (queuedOnly && statuses == null) {
      throw StateError('cannot confirm unit statuses');
    }
    if (statuses != null) {
      // Success for one partition is immutable on this commit. Never
      // combine partial results for two partitions. The final verdict
      // still reads all statuses back independently.
      final bool covered = fullyGreenDigest(statuses, total: total) != null;
      _remaining.removeWhere((int i) {
        if (!covered &&
            !unitGreen(statuses, index: i, total: total, digest: digest)) {
          return false;
        }
        greenElsewhere.add(i);
        return true;
      });
    }
    return placement;
  }

  Future<({int index, bool hosted})?> claim() async {
    if (!hasWork) return null;
    final HostedPlacement placement = await (_pending ??= _refresh()
        .whenComplete(() => _pending = null));
    // No await between choosing and removing: other workers may have
    // resumed from the same read and taken the last unit.
    for (final int index in unitClaimOrder(total, placement.running)) {
      if (queuedOnly &&
          (!placement.queued.contains(index) ||
              placement.running.contains(index))) {
        continue;
      }
      if (_remaining.remove(index)) {
        return (index: index, hosted: placement.running.contains(index));
      }
    }
    return null;
  }
}

/// Whether a unit's run ([v], what `runSuites` judged over its [files]) is
/// whole and green -- the only kind of unit written as a green status: every
/// suite of it ran here and passed. A suite left to CI (no node here can run
/// it) or red, pre-existing or not, leaves the unit for the hosted shard.
bool unitWhollyGreen(GateVerdict v, List<String> files) =>
    v.ok &&
    v.reds.isEmpty &&
    files.every((String f) => v.suites[f] == kSuitePass);

// ---- running --------------------------------------------------------------

class _Ran {
  const _Ran(this.exitCode, this.output);
  final int exitCode;
  final String output;
}

/// Runs `dart tool/dist_test.dart [args]` in [cwd] (a checkout's `fushi/`)
/// at this run's priority -- the merge gate's, unless whoever started this
/// run lowered it ([localGatePriority]: the scheduler's automatic claim of
/// an ordinary pull request, sched/sched_auto_gate.dart). Every dist_test
/// run of the gate goes through here (test/tools/sched_priority_test.dart).
///
/// The priority goes in [kSchedPriorityEnv], not as `--priority=gate`: the
/// merge base's runs use the base's own dist_test.dart, which may not know
/// a flag the head added and would refuse the run (exit 64), leaving the
/// head's reds without a baseline (2026-12-09). A variable it does not know
/// it ignores.
///
/// [cloud]: cloud machines may take it ([_gateOnCloud]). Only for a run whose
/// result the caller checks (test_flow/cloud_credit.dart cloudUnproven,
/// cloudAnalyzeUnproven) and runs again without them where it does not hold;
/// never for a merge base's run, which excuses a red.
Future<_Ran> _runDistTest(
  LocalGateOptions options,
  String dart,
  List<String> args, {
  required String cwd,
  required File log,
  String? greenOutput,
  bool cloud = false,
}) => _run(
  dart,
  <String>['tool/dist_test.dart', ...args],
  cwd: cwd,
  log: log,
  environment: <String, String>{
    kSchedPriorityEnv: options.priority(Platform.environment).name,
    if (options.assistHosted)
      kAssistOutputEnv: args
          .singleWhere((a) => a.startsWith('--output-dir='))
          .substring('--output-dir='.length),
    if (cloud || (options.assistHosted && options.assistCloud))
      ...gateCloudEnvironment(
        options.assistHosted,
        schedCloudAssistNodeNames(
          heavyOffloadConfig(Platform.environment, _toolApp),
        ),
      ),
    if ((cloud || options.assistHosted) && gateHeadUsesShared('$cwd/tool'))
      kSchedScopeEnv: 'shared',
    if (greenOutput != null) kGreenUnitOutputEnv: greenOutput,
  },
);

/// A gate can be newer than dist_test in its target checkout. Only authorize
/// the old +cloud spelling when the owner lets Claude count. An older client
/// ignores the Codex opt-in, so the daemon will never send it to codex-N.
Map<String, String> gateCloudEnvironment(bool assist, Iterable<String> nodes) {
  final Set<SchedCloudProvider?> providers = nodes
      .map(SchedCloudProvider.ofNode)
      .toSet();
  return <String, String>{
    if (providers.contains(SchedCloudProvider.claude))
      if (assist) kSchedAssistCloudEnv: '1' else kSchedNoCloudEnv: '',
    if (providers.contains(SchedCloudProvider.codex))
      kSchedGateCodexEnv: assist ? kSchedAssistPurpose : 'dist_test',
  };
}

/// Which of [nodes] a checkout whose scheduler is of [generation] can name
/// (its dist_test.dart parses --workers itself) and ask for. This gate and the
/// shared scheduler may know a cloud provider that the checkout predates
/// ([SchedCloudProvider.since]); null: not even its generation is known.
List<String> gateNodesKnownTo(int? generation, Iterable<String> nodes) =>
    <String>[
      for (final String node in nodes)
        if ((SchedCloudProvider.ofNode(node)?.since ?? 0) <= (generation ?? 0))
          node,
    ];

/// The cloud nodes that may count for a merge gate of the checkout [app]
/// and that it knows ([gateNodesKnownTo]).
List<String> _gateCloudNodes(String app) => gateNodesKnownTo(
  _gateGeneration(app),
  schedCloudAssistNodeNames(heavyOffloadConfig(Platform.environment, _toolApp)),
);

/// The generation of the scheduler of the checkout [app].
int? _gateGeneration(String app) {
  final File record = File('$app/tool/$kSchedGenerationFile');
  return record.existsSync()
      ? schedParseGenerationRecord(record.readAsStringSync())?.generation
      : null;
}

/// How many units of the checkout [app] to run at once in hosted shards'
/// place: by the cloud machines beside the workers [config] that its own
/// scheduler can ask for and that there is capacity on now, as the shared
/// scheduler last saw it (under [heavyDir]) -- a reserve that it would not
/// use counts for nothing.
int gateAssistWidth(
  String app, {
  required String? config,
  required Directory heavyDir,
}) {
  final SchedCloudStandings clouds = SchedCloudStandings(heavyDir);
  return schedAssistUnits(
    gateNodesKnownTo(
      _gateGeneration(app),
      schedCloudReadyNodeNames(config, out: clouds.out, short: clouds.short),
    ).length,
  );
}

/// Whether the gated commit, whose scheduler is in [toolDir], should talk to
/// this machine's shared scheduler although develop has a newer one by now.
/// Left to itself such a checkout runs a private one, whose jobs reach the
/// shared one without that word before generation 70 (BUG-6499), so every new
/// generation on develop kept all open pull requests off the cloud machines
/// (2026-12-24, #5637). The shared scheduler serves older clients as they are.
/// Not for a commit whose scheduler is newer or another one: that one is not
/// released, and nothing of it may drive the shared one.
bool gateHeadUsesShared(
  String toolDir, {
  SchedReleased? Function(String toolDir) released = schedReadReleased,
}) {
  final File record = File('$toolDir/$kSchedGenerationFile');
  final SchedReleased? head = record.existsSync()
      ? schedParseGenerationRecord(record.readAsStringSync())
      : null;
  final SchedReleased? now = released(toolDir);
  return head != null &&
      now != null &&
      head.generation >= SchedCloudProvider.claude.since &&
      head.generation < now.generation;
}

/// Whether cloud machines may run tests and the analyze of a merge gate run:
/// its owner has some and lets them count (SchedCloudConfig.countForCi), and
/// did not keep this very run off them.
bool _gateOnCloud(LocalGateOptions options) =>
    !options.assistHosted &&
    (Platform.environment[kSchedNoCloudEnv] ?? '').isEmpty &&
    schedCloudCounts(heavyOffloadConfig(Platform.environment, _toolApp));

/// The nodes an analyze in parts may go to: every one but this machine, which
/// the parts would keep busier than one whole run (each resolves most of the
/// app again). Empty: none.
List<String> _gateOtherNodes(String app) {
  final String? config = heavyOffloadConfig(Platform.environment, _toolApp);
  if (config == null) return const <String>[];
  try {
    return <String>[
      for (final DistWorkerConfig w in readDistWorkers(
        File(config).readAsStringSync(),
      ))
        if (w.kind != DistWorkerKind.local) w.name,
      ..._gateCloudNodes(app),
    ];
  } on DistConfigError {
    return const <String>[];
  }
}

/// Whether the cloud machines [nodes] can run anything of a commit with the
/// scheduler [head] while [released] is develop's, as assistance: one of them
/// must be known to it, and its word that they may be used must arrive. A
/// commit that changes the scheduler gets one of its own, which passes that
/// word on to the shared one since [kGateDelegatesCloudSince]. Where this is
/// false the units still run, on the owner's own machines
/// ([LocalGateOptions.withoutCloud]): refusing them left every machine idle
/// beside a queue on GitHub (BUG-6899).
bool assistReachesCloud(
  SchedReleased? head,
  SchedReleased? released,
  Iterable<String> nodes,
) =>
    head != null &&
    released != null &&
    gateNodesKnownTo(head.generation, nodes).isNotEmpty &&
    (head.generation < released.generation ||
        head == released ||
        head.generation >= kGateDelegatesCloudSince);

/// The first scheduler generation whose private daemon hands its jobs to the
/// shared one with the cloud machines they may go to (BUG-6499).
const int kGateDelegatesCloudSince = 70;

/// The app directory of this very script.
final String _toolApp = File(Platform.script.toFilePath()).parent.parent.path;

/// The environment of everything a gate runs: what comes of it may be posted
/// as a commit status, so none of it goes to a cloud machine but the units
/// that stand in for hosted shards (sched_model.dart kSchedAssistCloudEnv)
/// and what [own] says may, by its own [kSchedNoCloudEnv] (_runDistTest).
Map<String, String> gateChildEnvironment(Map<String, String>? own) =>
    <String, String>{
      kSchedNoCloudEnv: '1',
      kSchedGateCodexEnv: '0',
      kSchedAssistCloudEnv: '0',
      ...?own,
    };

/// Runs [exe] in [cwd], output to [log] and returned (stdout + stderr).
///
/// A plain `Process.start`, not a StepProcesses job: the commands here are
/// supervisors of their own (dist_test / heavy put themselves in a Job
/// Object and spawn the scheduler daemon outside every job), and inside a
/// step job both dist_test clients of a gate run died mid-run (BUG-5918;
/// step_processes_guard_test.dart lists this site).
Future<_Ran> _run(
  String exe,
  List<String> args, {
  required String cwd,
  required File log,
  String? stdinText,
  Map<String, String>? environment,
}) async {
  final IOSink sink = log.openWrite(mode: FileMode.append);
  sink.writeln('\$ $exe ${args.join(' ')}   (in $cwd)');
  final StringBuffer out = StringBuffer();
  final Process p;
  try {
    // BUG-5918: not a step job (see above).
    p = await Process.start(
      exe,
      args,
      workingDirectory: cwd,
      environment: gateChildEnvironment(environment),
    );
  } on ProcessException catch (e) {
    sink.writeln('could not start: $e');
    await sink.close();
    return _Ran(127, 'could not start $exe: $e');
  }
  void take(String s) {
    out.write(s);
    sink.write(s);
  }

  final Future<void> a = p.stdout.transform(utf8.decoder).forEach(take);
  final Future<void> b = p.stderr.transform(utf8.decoder).forEach(take);
  if (stdinText != null) p.stdin.write(stdinText);
  await p.stdin.close();
  final int code = await p.exitCode;
  await Future.wait(<Future<void>>[a, b]);
  sink.writeln('-> exit $code');
  await sink.close();
  return _Ran(code, out.toString());
}

String _git(String cwd, List<String> args) {
  final ProcessResult r = Process.runSync(
    'git',
    args,
    workingDirectory: cwd,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw ProcessException('git', args, '${r.stderr}'.trim(), r.exitCode);
  }
  return '${r.stdout}'.trim();
}

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(_usage);
    return;
  }
  final LocalGateOptions o;
  try {
    o = LocalGateOptions.parse(args);
  } on FormatException catch (e) {
    stderr.writeln('local_gate: ${e.message}\n$_usage');
    exitCode = 64;
    return;
  }
  exitCode = o.releaseStatic != null
      ? await _releaseStatic(o)
      : o.assistRelease
      ? await _assistRelease(o)
      : await _gate(o);
}

/// Whether the files [changed] (repository-relative) can affect a test of the
/// workspace package [package] (`packages/<name>`) of the checkout [fs]: a
/// change inside the package, anything that is not documentation
/// ([isGateDocsPath]), or a documentation file one of the package's Dart
/// sources names by path literal / declared scan scope (the
/// tests_for_changes.dart index rules, applied to the package's sources).
bool packageReadsChanged(String package, List<String> changed, RepoFs fs) {
  if (changed.any((String c) => c.startsWith('$package/'))) return true;
  if (!changed.every(isGateDocsPath)) return true;
  final Directory dir = Directory('${fs.root.path}/$package');
  if (!dir.existsSync()) return true;
  for (final FileSystemEntity e in dir.listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart')) continue;
    final String rel = e.path.replaceAll(r'\', '/');
    if (rel.contains('/.dart_tool/') || rel.contains('/build/')) continue;
    final String source = e.readAsStringSync();
    final Set<String> refs = extractRepoPathReferences(source, fs);
    final List<RegExp> globs = <RegExp>[
      for (final String g in extractDeclaredTriggerGlobs(source))
        globToRegExp(g),
    ];
    for (final String c in changed) {
      if (refs.any((String r) => changeTriggersReference(c, r, fs))) {
        return true;
      }
      if (globs.any((RegExp g) => g.hasMatch(c))) return true;
    }
  }
  return false;
}

/// The files of a `git cat-file --batch` answer [bytes] to requests for
/// [paths] (in that order): path -> text; a missing object is left out.
Map<String, String> parseCatFileBatch(List<int> bytes, List<String> paths) {
  final Map<String, String> out = <String, String>{};
  int at = 0;
  for (final String path in paths) {
    final int nl = bytes.indexOf(10, at);
    if (nl < 0) break;
    final String header = utf8.decode(bytes.sublist(at, nl));
    at = nl + 1;
    final List<String> parts = header.split(' ');
    if (parts.length != 3 || parts[1] != 'blob') continue;
    final int size = int.parse(parts[2]);
    out[path] = utf8.decode(bytes.sublist(at, at + size), allowMalformed: true);
    at += size + 1;
  }
  return out;
}

/// The BUG files (`docs/bugs/*.md`) of [rev] in [root]: path -> text.
Future<Map<String, String>> _bugFilesAt(String root, String rev) async {
  final ProcessResult ls = Process.runSync(
    'git',
    <String>['ls-tree', '--name-only', rev, 'docs/bugs/'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (ls.exitCode != 0) return const <String, String>{};
  final List<String> paths = parsePathList(
    '${ls.stdout}',
  ).where((String p) => p.endsWith('.md')).toList();
  if (paths.isEmpty) return const <String, String>{};
  final Process p = await Process.start('git', <String>[
    'cat-file',
    '--batch',
  ], workingDirectory: root);
  final Future<List<int>> out = p.stdout.fold<List<int>>(
    <int>[],
    (List<int> acc, List<int> chunk) => acc..addAll(chunk),
  );
  final Future<void> err = p.stderr.drain<void>();
  p.stdin.write(paths.map((String path) => '$rev:$path\n').join());
  await p.stdin.close();
  final List<int> bytes = await out;
  await err;
  await p.exitCode;
  return parseCatFileBatch(bytes, paths);
}

/// The open BUGs of the head [sha] and of the base branch [base] together
/// (a BUG may be registered on either side).
Future<GateBugRegistry> _registry(String root, String sha, String base) async {
  final Map<String, String> files = <String, String>{
    ...await _bugFilesAt(root, base),
    ...await _bugFilesAt(root, sha),
  };
  return GateBugRegistry(openBugsOf(files));
}

bool _existsAt(String root, String rev, String path) =>
    Process.runSync(
      'git',
      <String>['cat-file', '-e', '$rev:$path'],
      workingDirectory: root,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).exitCode ==
    0;

final RegExp _fullSha = RegExp(r'^[0-9a-f]{40}$');

/// A recorded run whose suites the head may re-use, and what changed since.
typedef GatePrior = ({GateRecord record, List<String> changed});

/// Of [records], the one closest to [sha] (fewest changed files) among those
/// with a tests / packages result and only documentation changed since.
/// A record without a whole commit id (cut short on disk) is no prior.
GatePrior? _priorFor(String root, String sha, List<GateRecord> records) {
  GatePrior? best;
  final List<GateRecord> able = <GateRecord>[
    for (final GateRecord r in records.take(30))
      if (r.items.containsKey('tests') || r.items.containsKey('packages')) r,
  ];
  // The head of a PR pushed over since may be gone here.
  final Set<String> here = commitsHere(root, <String>[
    for (final GateRecord r in able)
      if (_fullSha.hasMatch(r.sha)) r.sha,
  ]);
  for (final GateRecord r in able) {
    if (!here.contains(r.sha)) continue;
    final List<String> changed;
    try {
      changed = gitChangedPathsBetween(root, r.sha, sha);
    } on ProcessException {
      continue; // Its trees are gone.
    }
    if (!changed.every(isGateDocsPath)) continue;
    if (best == null || changed.length < best.changed.length) {
      best = (record: r, changed: changed);
    }
  }
  return best;
}

/// The Node job needs only the tracked checkout, like its hosted job.
/// Re-running test/js alone must not force the Flutter bootstrap.
bool gateNeedsBootstrap(Iterable<String> items) =>
    items.any((String item) => item != 'browser-extension');

/// Sets up a throwaway worktree of [commit] at [workdir] the way a checkout
/// is set up for work (setup_worktree.ps1 / bootstrap.sh, then the i18n
/// sources).
Future<_Ran> _setUpWorktree({
  required String root,
  required String workdir,
  required String commit,
  required File log,
  required GateRunLock lock,
  bool assistOnly = false,
  bool bootstrap = true,
  String what = 'setup',
}) async {
  // A path that is there already is not this run's to remove (its run id
  // makes it new unless --workdir named an existing one).
  if (FileSystemEntity.typeSync(workdir) != FileSystemEntityType.notFound) {
    log.writeAsStringSync(
      '$workdir already exists; not this run\'s to remove\n',
      mode: FileMode.append,
    );
    return const _Ran(73, 'worktree path already exists');
  }
  lock.own(workdir);
  // What it is at goes to the output and onto the record while it runs: the
  // scripts' own output is in [log] only (BUG-7125).
  lock.begin(what);
  final SetupWatch watch = SetupWatch(
    workdir,
    (String line) => stdout.writeln('  [$what] $line'),
  );
  final Timer look = Timer.periodic(
    const Duration(seconds: 2),
    (_) => watch.look(),
  );
  try {
    return await _setUp(
      root: root,
      workdir: workdir,
      commit: commit,
      log: log,
      assistOnly: assistOnly,
      bootstrap: bootstrap,
    );
  } finally {
    look.cancel();
    watch.look();
    lock.end(what);
    final SetupRun? run = readSetupRun(workdir);
    if (run != null) {
      final String table = run
          .table(DateTime.now())
          .map((String l) => '  [$what] $l\n')
          .join();
      stdout.write('  [$what] what each step took:\n$table');
      log.writeAsStringSync(table, mode: FileMode.append);
    }
  }
}

Future<_Ran> _setUp({
  required String root,
  required String workdir,
  required String commit,
  required File log,
  required bool assistOnly,
  required bool bootstrap,
}) async {
  _Ran setup = await _run(
    'git',
    <String>['worktree', 'add', '--detach', workdir, commit],
    cwd: root,
    log: log,
  );
  if (!bootstrap) return setup;
  if (setup.exitCode == 0) {
    // The hosted queue can drain during setup. Do not prepare native
    // binaries speculatively. dist_test verifies and prepares them on
    // the executing node before any local or remote test batch.
    final bootstrapEnv = assistOnly
        ? const <String, String>{'FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE': '1'}
        : null;
    setup = Platform.isWindows
        ? await _run(
            'powershell',
            <String>[
              '-NoProfile',
              '-ExecutionPolicy',
              'Bypass',
              '-File',
              'tool/setup_worktree.ps1',
            ],
            cwd: workdir,
            environment: bootstrapEnv,
            log: log,
          )
        : await _run(
            resolveBash(),
            <String>['tool/bootstrap.sh'],
            cwd: workdir,
            environment: bootstrapEnv,
            log: log,
          );
  }
  if (setup.exitCode == 0) {
    setup = await _run(
      Platform.resolvedExecutable,
      <String>['tool/gen_i18n.dart'],
      cwd: '$workdir/fushi',
      log: log,
    );
  }
  return setup;
}

/// Empties the dist_test output directory [path]: dist_test appends to its
/// batches.jsonl, and a second run of the same commit must not read the
/// first one's batches as its own.
void _fresh(String path) {
  final Directory d = Directory(path);
  if (d.existsSync()) d.deleteSync(recursive: true);
}

String _elapsed(Duration d) => '${d.inMinutes}m${d.inSeconds % 60}s';

Future<int> _gate(LocalGateOptions o) async {
  final String here = Directory.current.path;
  final String root = _git(here, <String>['rev-parse', '--show-toplevel']);

  // ---- which commit, against what --------------------------------------
  String sha;
  String base;
  String? branch;
  // What main.yml's plan decides from (hostedFullReason).
  String? prBase;
  bool fork = false;
  bool watchGreen = false;
  List<String> labels = <String>[];
  if (o.pr != null) {
    final ProcessResult view = runGhSync(<String>[
      'pr',
      'view',
      '${o.pr}',
      '--repo',
      o.repo,
      '--json',
      'headRefOid,baseRefName,headRefName,state,author,labels,isCrossRepository',
    ]);
    if (view.exitCode != 0) {
      stderr.writeln('local_gate: gh pr view ${o.pr}: ${view.stderr}');
      return 70;
    }
    final Map<String, dynamic> pr =
        jsonDecode('${view.stdout}') as Map<String, dynamic>;
    sha = pr['headRefOid'] as String;
    branch = pr['headRefName'] as String?;
    prBase = pr['baseRefName'] as String?;
    fork = pr['isCrossRepository'] == true;
    watchGreen =
        !o.assistHosted &&
        o.postStatus &&
        pr['isCrossRepository'] == false &&
        pr['state'] == 'OPEN';
    if (o.assistHosted &&
        (pr['isCrossRepository'] != false || pr['state'] != 'OPEN')) {
      stderr.writeln('LOCAL ASSIST: needs an open same-repository PR');
      return kLocalGateNotPermitted;
    }
    labels = <String>[
      for (final Object? l in (pr['labels'] as List<dynamic>? ?? <dynamic>[]))
        if (l is Map<String, dynamic>) '${l['name']}',
    ];
    base = o.base ?? 'origin/${pr['baseRefName']}';
    _git(root, <String>[
      'fetch',
      '--quiet',
      'origin',
      'refs/pull/${o.pr}/head',
      '+refs/heads/${pr['baseRefName']}:refs/remotes/origin/${pr['baseRefName']}',
    ]);
    final String fetched = _git(root, <String>['rev-parse', 'FETCH_HEAD']);
    if (fetched != sha) {
      stderr.writeln(
        'local_gate: PR #${o.pr} moved while fetching ($sha -> $fetched); run again',
      );
      return 70;
    }
    // Who may be merged is checked before anything of the PR runs here: a
    // non-allowlisted PR's code is not executed on this machine, and it never
    // gets `gate` without the approval
    // label. The allowlist is read from the base ref, not from the PR.
    final ProcessResult listed = Process.runSync(
      'git',
      <String>['show', 'origin/${pr['baseRefName']}:$kMergeAllowlistWorkflow'],
      workingDirectory: root,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final String? denied = mergeNotPermittedReason(
      author:
          ((pr['author'] as Map<String, dynamic>?)?['login'] as String?) ?? '',
      labels: labels,
      allowlist: listed.exitCode == 0
          ? parseMergeAllowlist('${listed.stdout}')
          : null,
    );
    if (denied != null) {
      stderr.writeln(
        'local_gate: PR #${o.pr} is not permitted to merge: $denied',
      );
      return kLocalGateNotPermitted;
    }
  } else {
    _git(root, <String>['fetch', '--quiet', 'origin']);
    sha = _git(root, <String>['rev-parse', '${o.ref}^{commit}']);
    // Only a commit already on an origin branch (pushed by someone with write
    // access) may be gated by ref; anything else -- a fork PR's head fetched
    // from refs/pull/N/head, say -- goes through --pr and its author check.
    final String onOrigin = _git(root, <String>[
      'branch',
      '--remotes',
      '--contains',
      sha,
      '--list',
      'origin/*',
    ]);
    if (onOrigin.isEmpty) {
      stderr.writeln(
        'local_gate: $sha is on no origin branch; gate a pull request with '
        '--pr=<N> (the PR author is checked against the merge allowlist)',
      );
      return kLocalGateNotPermitted;
    }
    base = o.base ?? 'origin/develop';
  }
  final String mergeBase = _git(root, <String>['merge-base', base, sha]);
  final List<String> changed = gitChangedPathsBetween(root, mergeBase, sha);

  final String commonDir = _git(root, <String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  final String mainCheckout = Directory(commonDir).parent.path;
  final String wtParent = '${Directory(mainCheckout).parent.path}/fushi-wt';

  // Full suite as shared units, or the fast selection: the decision of the
  // commit's hosted run (see "Units" in the file header).
  final ProcessResult workflowAtSha = Process.runSync(
    'git',
    <String>['show', '$sha:.github/workflows/main.yml'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final String mainWorkflow = workflowAtSha.exitCode == 0
      ? '${workflowAtSha.stdout}'
      : '';
  String? fullReason = hostedFullReason(
    pullRequest: o.pr != null,
    baseRef: prBase,
    fork: fork,
    labels: labels,
    changed: changed,
    pattern: parseFullSuitePattern(mainWorkflow),
  );
  final int? unitTotal = parseUnitShardCount(mainWorkflow);
  final bool unitsSupported =
      unitTotal != null &&
      Process.runSync(
            'git',
            <String>['cat-file', '-e', '$sha:fushi/tool/unit_status_ci.dart'],
            workingDirectory: root,
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          ).exitCode ==
          0;
  if (fullReason == null && unitsSupported) {
    // Hosted shard zero records the table only on a full run (main.yml unit-tests).
    final List<CommitStatus>? statuses = _readStatuses(o.repo, sha);
    if (statuses != null && pinnedTable(statuses) != null) {
      fullReason = 'the hosted run pinned $kUnitTableContext (a full run)';
    }
  }
  // Assistance does what the hosted run does, and that one is the fast gate
  // also for changes this gate runs everything for ([hostedFullReason]).
  List<SharedJob> shared = <SharedJob>[];
  if (o.assistHosted &&
      hostedUnitsReason(baseRef: prBase, labels: labels, changed: changed) ==
          null) {
    final String? packages = hostedChangedPackages(changed, <RegExp?>[
      parseFullSuitePattern(mainWorkflow),
      parseAllPackagesPattern(mainWorkflow),
    ]);
    shared = <SharedJob?>[
      SharedJob.extension(mainWorkflow),
      SharedJob.affected(mainWorkflow),
      if (packages != null) SharedJob.packages(mainWorkflow, packages),
    ].nonNulls.toList();
  }
  final int? units = shared.isEmpty && fullReason != null && unitsSupported
      ? unitTotal
      : null;

  stdout.writeln(
    'local_gate: ${o.pr != null ? 'PR #${o.pr} ' : '${o.ref} '}$sha '
    'vs $base (merge base ${mergeBase.substring(0, 12)}), '
    '${changed.length} changed file(s); items: ${o.items.join(', ')}',
  );
  stdout.writeln(
    units != null
        ? '  tests: the full suite as $units units shared with the hosted shards ($fullReason)'
        : fullReason != null
        ? '  tests: the fast selection; the hosted run is full ($fullReason) but this commit predates units'
        : '  tests: the fast selection (the hosted run is the fast gate)',
  );

  HostedUnitPlan? assistPlan;
  String? assistTable;
  if (o.assistHosted) {
    if (units == null && shared.isEmpty) {
      stdout.writeln('LOCAL ASSIST: no shared full suite on $sha');
      return 1;
    }
    final Iterable<String> nodes = schedCloudAssistNodeNames(
      heavyOffloadConfig(Platform.environment, _toolApp),
    );
    if (nodes.isNotEmpty) {
      final ProcessResult record = Process.runSync(
        'git',
        <String>['show', '$sha:fushi/tool/$kSchedGenerationFile'],
        workingDirectory: root,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      if (!assistReachesCloud(
        record.exitCode == 0
            ? schedParseGenerationRecord('${record.stdout}')
            : null,
        schedReadReleased('$_toolApp/tool'),
        nodes,
      )) {
        stdout.writeln(
          'LOCAL ASSIST: the scheduler of $sha cannot hand work to cloud '
          'machines; its shards run on our own machines only',
        );
        o = o.withoutCloud();
      }
    }
    final List<Map<String, dynamic>>? checks = await hostedChecks(o.repo, sha);
    if (checks == null) return 70;
    final int queued = units == null
        ? shared.fold(
            0,
            (int n, SharedJob j) => n + j.candidates(checks, sha).length,
          )
        : assistCandidates(checks, sha, units).length;
    stdout.writeln(
      'LOCAL ASSIST: $queued eligible '
      '${units == null ? 'part(s) of the fast gate' : 'unit(s)'} on $sha',
    );
    if (queued == 0) return 0;
    // What does not wait now is not come back to: the checkout is only set up
    // for what is left.
    shared.removeWhere((SharedJob j) => j.candidates(checks, sha).isEmpty);
    if (units != null) {
      final plan = queuedUnitPlan(checks, o.repo, sha, units);
      if (plan == null) {
        stderr.writeln(
          'LOCAL ASSIST: cannot identify one successful hosted plan',
        );
        return 70;
      }
      assistPlan = plan;
      assistTable = await hostedPlanTable(o.repo, sha, plan);
      if (assistTable == null) {
        stderr.writeln(
          'LOCAL ASSIST: no verified timing table for run ${plan.run}',
        );
        return 70;
      }
      stdout.writeln('LOCAL ASSIST: run ${plan.run}, table $assistTable');
    }
    if (o.dryRun) return 0;
  }

  // ---- what earlier runs answer ------------------------------------------
  final Directory recordsDir = gateRecordsDir(commonDir);
  // Only results judged by this very gate code answer.
  final String gateCode = gateCodeHash(File(Platform.script.toFilePath()));
  final List<GateRecord> records = readGateRecords(
    recordsDir,
    gateCode: gateCode,
  );
  final String lsTree = _git(root, <String>[
    'ls-tree',
    '-r',
    '--full-tree',
    sha,
  ]);
  final GateTree tree = GateTree.parse(lsTree);
  final ProcessResult nodeV = Process.runSync('node', <String>['--version']);
  final String nodeVersion = nodeV.exitCode == 0
      ? '${nodeV.stdout}'.trim()
      : 'none';
  final String nodeToolchain = '${Platform.version} | node $nodeVersion';
  final Map<String, String> keys = <String, String>{
    for (final String item in kGateKeyedItems)
      if (o.items.contains(item))
        item: gateItemKey(
          item: item,
          lsTree: lsTree,
          toolchain: Platform.version,
        ),
  };
  // What each item found (recorded, re-used later) and the verdict that
  // counts (with the BUG register applied; the register changes without the
  // item's inputs changing, so it is applied on every run, never recorded).
  final Map<String, GateVerdict> found = <String, GateVerdict>{};
  final Map<String, GateVerdict> verdicts = <String, GateVerdict>{};
  final Map<String, String> reusedFrom = <String, String>{};
  for (final MapEntry<String, String> k in keys.entries) {
    final GateRecord? r = reusableByKey(
      records,
      k.key,
      k.value,
      mergeBase: mergeBase,
    );
    if (r == null) continue;
    final GateItemRecord i = r.items[k.key]!;
    found[k.key] = GateVerdict(true, i.summary, reds: i.reds, key: k.value);
    reusedFrom[k.key] = r.sha;
  }
  // A matching read record only covers part of browser-extension. Let
  // runBrowserExtensionGate consume it; it cannot settle the whole item.
  final GatePrior? prior = _priorFor(root, sha, records);
  // The same tree and merge base as a recorded run: its tests / packages
  // results are the results, nothing to select or run again.
  for (final String item in <String>['tests', 'packages']) {
    if (o.assistHosted || !o.items.contains(item) || prior == null) continue;
    final GateItemRecord? i = prior.record.items[item];
    if (i == null ||
        !i.ok ||
        prior.changed.isNotEmpty ||
        prior.record.mergeBase != mergeBase) {
      continue;
    }
    found[item] = GateVerdict(
      true,
      i.summary,
      reds: i.reds,
      suites: i.suites,
      packages: i.packages,
    );
    reusedFrom[item] = prior.record.sha;
  }
  // Only pay for an extra early read when it can avoid Flutter bootstrap.
  // Otherwise _runUnits reads after setup, so it can also see shards that
  // finished while the checkout was prepared.
  if (units != null &&
      o.items.contains('tests') &&
      !found.containsKey('tests') &&
      !gateNeedsBootstrap(
        o.items.where(
          (String item) => item != 'tests' && !found.containsKey(item),
        ),
      )) {
    final GateVerdict? confirmed = completedUnitVerdict(
      _readStatuses(o.repo, sha),
      units,
    );
    if (confirmed != null) {
      found['tests'] = confirmed;
      reusedFrom['tests'] = sha;
    }
  }
  for (final String item in o.items) {
    stdout.writeln(
      '  [$item] ${reusedFrom.containsKey(item) ? 're-used from ${reusedFrom[item]}' : 'runs'}',
    );
  }
  if (prior != null) {
    stdout.writeln(
      '  suites re-usable from ${prior.record.sha} '
      '(${prior.changed.length} documentation file(s) changed since)',
    );
  }
  if (o.dryRun) return 0;

  // ---- one run of this head at a time (test_flow/local_gate_lock.dart) ----
  // Before any status is posted or any file of a running gate is touched.
  final GateLockAttempt attempt = acquireGateRunLock(
    dir: gateLocksDir(commonDir),
    sha: sha,
  );
  final GateRunLock lock;
  switch (attempt) {
    case GateLockBusy(:final GateLockHolder? holder):
      stderr.writeln(
        'local_gate: another run of $sha is going '
        '(${holder ?? 'its ledger not written yet'}); not starting a second',
      );
      return kLocalGateAlreadyRunning;
    case GateLockAcquired(lock: final GateRunLock held):
      lock = held;
  }
  try {
    // Runs that died holding a lock -- of this head, or of one never gated
    // again since -- left their worktrees in their ledgers.
    final GateLockHolder? died = lock.died;
    if (died != null) {
      stdout.writeln('  an earlier run of this head died ($died)');
      await lock.reapDied(root);
    }
    for (final GateLockHolder h in await reapDeadGateRuns(
      dir: gateLocksDir(commonDir),
      root: root,
      except: sha,
    )) {
      stdout.writeln('  removed what a dead run of another head left ($h)');
    }
    // This run's own paths: the run id keeps them apart from any other run's
    // (a dead one's leftovers that could not be removed included), and only
    // what the ledger lists is ever removed.
    final String workdir =
        o.workdir ??
        '$wtParent/local-gate-${sha.substring(0, 12)}-${lock.runId}';
    final String baseWorkdir =
        '$wtParent/local-gate-base-${mergeBase.substring(0, 8)}-'
        '${sha.substring(0, 8)}-${lock.runId}';
    final Directory logs = Directory(
      '${Directory.systemTemp.path}/fushi-local-gate/${sha.substring(0, 12)}',
    )..createSync(recursive: true);
    stdout.writeln('  run ${lock.runId}: worktree $workdir, logs ${logs.path}');

    // Every status write is retried, and read back before the exit
    // (test_flow/local_gate_status.dart).
    final GateStatusBook statuses = GateStatusBook(runGh);
    final int verdict = await () async {
      Future<void> report(
        String item,
        GateState state,
        String description,
      ) async {
        stdout.writeln('  [$item] ${state.name}: $description');
        if (!o.postStatus || o.assistHosted) return;
        if (!await statuses.write(
          '$kLocalGateContextPrefix$item',
          state.name,
          statusCommand(
            repo: o.repo,
            sha: sha,
            item: item,
            state: state,
            description: description,
          ),
        )) {
          stderr.writeln(
            '  [$item] could not post the status after '
            '${statuses.attempts} tries',
          );
        }
      }

      final Stopwatch wall = Stopwatch()..start();
      Future<GateBugRegistry>? registryOnce;
      Future<GateBugRegistry> registry() =>
          registryOnce ??= _registry(root, sha, base);
      void listReds(String item, GateVerdict v) {
        for (final GateRed r in v.reds) {
          stdout.writeln(
            '    [$item] ${switch (r.kind) {
              GateRedKind.fresh => 'NEW',
              GateRedKind.preexisting => 'pre-existing',
              GateRedKind.machine => 'MACHINE FAULT',
            }}: $r',
          );
        }
      }

      Future<void> settle(String name, GateVerdict v, Stopwatch t) async {
        found[name] = v;
        // Assistance publishes only wholly green units and never accepts
        // pre-existing failures, so it needs no baseline or BUG registry.
        final GateVerdict checked = o.assistHosted
            ? v
            : withRegistry(v, await registry());
        verdicts[name] = checked;
        listReds(name, checked);
        await report(
          name,
          checked.state,
          reusedFrom.containsKey(name)
              ? 'reused from ${reusedFrom[name]!.substring(0, 10)} (same inputs): '
                    '${checked.summary}'
              : '${checked.summary} (${_elapsed(t.elapsed)})',
        );
      }

      for (final String item in o.items) {
        if (reusedFrom.containsKey(item)) {
          await settle(item, found[item]!, Stopwatch());
        } else {
          await report(
            item,
            GateState.pending,
            'running on the local scheduler',
          );
        }
      }

      final List<String> toRun = <String>[
        for (final String i in o.items)
          if (!reusedFrom.containsKey(i)) i,
      ];
      Future<String?>? baseTreeOnce;
      if (toRun.isNotEmpty) {
        // ---- the throwaway worktree -------------------------------------------
        final File setupLog = File('${logs.path}/setup.log');
        if (setupLog.existsSync()) setupLog.deleteSync();
        final _Ran setup = await _setUpWorktree(
          root: root,
          workdir: workdir,
          commit: sha,
          assistOnly: o.assistHosted,
          bootstrap: shared.isEmpty
              ? gateNeedsBootstrap(toRun)
              : gateNeedsBootstrap(shared.map((SharedJob j) => j.name)),
          log: setupLog,
          lock: lock,
        );
        if (setup.exitCode != 0) {
          for (final String item in toRun) {
            await report(
              item,
              GateState.error,
              'could not set up the commit (exit ${setup.exitCode}); see setup.log',
            );
          }
          stderr.writeln('local_gate: setup failed, ${setupLog.path}');
          return 70;
        }

        final String dart = Platform.resolvedExecutable;
        final String app = '$workdir/fushi';
        final bool onCloud = _gateOnCloud(o);

        // The merge base, set up once and only when some red needs comparing.
        Future<String?> baseTree() => baseTreeOnce ??= () async {
          final File log = File('${logs.path}/setup-base.log');
          if (log.existsSync()) log.deleteSync();
          final _Ran r = await _setUpWorktree(
            root: root,
            workdir: baseWorkdir,
            commit: mergeBase,
            log: log,
            lock: lock,
            what: 'setup of the merge base',
          );
          if (r.exitCode != 0) {
            stderr.writeln(
              'local_gate: could not set up the merge base (exit ${r.exitCode}); '
              'every red counts as new. ${log.path}',
            );
            return null;
          }
          return baseWorkdir;
        }();

        /// The merge-base side of [head]'s red suites: each re-run at the merge
        /// base on the node it was red on. [package] null: app tests.
        Future<List<GateRed>> compareTests({
          required String item,
          required GateDistRun head,
          required String? package,
          required File log,
          String? tag,
        }) async {
          final String dir = package ?? 'fushi';
          final List<GateSuiteRun> red = head.red;
          final Set<String> absent = <String>{
            for (final GateSuiteRun r in red)
              if (!_existsAt(root, mergeBase, '$dir/${r.suite}')) r.suite,
          };
          final Map<String, List<String>> byNode = <String, List<String>>{};
          for (final GateSuiteRun r in red) {
            if (!absent.contains(r.suite) && gateNeedsBaseRun(head, r)) {
              byNode.putIfAbsent(r.node, () => <String>[]).add(r.suite);
            }
          }
          final Map<String, GateDistRun?> baseRuns = <String, GateDistRun?>{};
          final String? bw = byNode.isEmpty ? null : await baseTree();
          if (bw != null) {
            final String runTag =
                tag ??
                (package == null ? 'tests' : package.replaceAll('/', '-'));
            await Future.wait(<Future<void>>[
              for (final MapEntry<String, List<String>> e in byNode.entries)
                () async {
                  final String out = '${logs.path}/base-$runTag-${e.key}';
                  _fresh(out);
                  final File list = File('$out.txt')
                    ..writeAsStringSync('${e.value.join('\n')}\n');
                  await _runDistTest(
                    o,
                    dart,
                    <String>[
                      if (package != null) '--package=$package',
                      '--files-from=${list.path}',
                      '--workers=${e.key}',
                      '--output-dir=$out',
                      if (package == null) ...<String>[
                        '--exclude-tags',
                        'golden',
                      ],
                    ],
                    cwd: '$bw/fushi',
                    log: log,
                  );
                  baseRuns[e.key] = readGateDistRun(
                    Directory(out),
                    filtered: package == null,
                  );
                }(),
            ]);
          }
          return classifyTestReds(
            item: item,
            head: head,
            base: baseRuns,
            absentAtBase: absent,
            subjectOf: package == null ? null : (String s) => '$package/$s',
          );
        }

        /// Runs [files] -- always the explicit list, so that every suite asked
        /// for is accounted for in the verdict -- and judges them against the
        /// merge base; [reused] are the suites answered from a record.
        Future<GateVerdict> runSuites({
          required String item,
          required String? package,
          required List<String> files,
          required Map<String, String> reused,
          required List<GateRed> reusedReds,
          required String reusedNote,
          required File log,
          String? tag,
          File? timings,
        }) async {
          // [tag] names the run's list and output directory; the units of a
          // full run each pass their own, so that they can run side by side.
          final String runTag =
              tag ?? (package == null ? 'tests' : package.replaceAll('/', '-'));
          final String out = '${logs.path}/dist-$runTag';
          final List<String> args = <String>[
            if (package != null) '--package=$package',
            '--files-from=${logs.path}/$runTag.txt',
            '--output-dir=$out',
            if (package == null) ...<String>['--exclude-tags', 'golden'],
          ];
          File(
            '${logs.path}/$runTag.txt',
          ).writeAsStringSync('${files.join('\n')}\n');
          _fresh(out);
          final _Ran r = await _runDistTest(
            o,
            dart,
            args,
            cwd: app,
            log: log,
            greenOutput: watchGreen && tag != null ? out : null,
            cloud: onCloud,
          );
          if (watchGreen &&
              tag != null &&
              r.exitCode != 0 &&
              (r.output.contains(
                    'DIST TEST VERDICT: NOT RUN - $kGreenUnitReason',
                  ) ||
                  r.output.contains(
                    'DIST TEST VERDICT: NOT RUN - $kMovedUnitReason',
                  ))) {
            return judgeDistTest(r.exitCode, r.output);
          }
          GateDistRun head = readGateDistRun(
            Directory(out),
            filtered: package == null,
          );
          // Only the units of a full run name themselves.
          final bool hostedUnit = tag != null;
          GateVerdict v = judgeDistTest(r.exitCode, r.output);
          if (hostedUnit) v = judgeHostedUnit(v, r.exitCode, head, files);
          bool comparable = r.exitCode == 1 && v.summary.contains('FAILED');
          // A cloud machine's word counts only for what its event log proves
          // green. Everything else of a run it had a part in -- red there,
          // skipped, cut off, no fair run -- runs again without one, and what
          // comes of that is the result.
          final CloudUnproven unproven = onCloud
              ? cloudUnproven(
                  Directory(out),
                  skippedByHosted: package == null
                      ? readHostedSkips(
                          timings ?? File('$app/$kSuiteTimingsPath'),
                        )
                      : null,
                )
              : const CloudUnproven.none();
          final Set<String> again = gateSuitesAgain(
            head,
            unproven,
            files,
            finished: gateRunFinished(Directory(out)),
            hostedUnit: hostedUnit,
          );
          if (again.isNotEmpty) {
            log.writeAsStringSync(
              '${again.length} suite(s) not proven green on a cloud machine; '
              'again without one:\n'
              '${<String>[for (final String s in again) unproven.why[s]?.first ?? '$s: no fair run'].map((String w) => '  $w\n').join()}',
              mode: FileMode.append,
            );
            stdout.writeln(
              '  [$item] $runTag: ${again.length} of ${files.length} suite(s) '
              'not proven green on a cloud machine, again without one',
            );
            final String outAgain = '$out-again';
            final File list = File('${logs.path}/$runTag-again.txt')
              ..writeAsStringSync('${again.join('\n')}\n');
            _fresh(outAgain);
            final String againWhat =
                '$runTag: ${again.length} suite(s) again without a cloud machine';
            lock.begin(againWhat);
            final _Ran r2 = await _runDistTest(
              o,
              dart,
              <String>[
                if (package != null) '--package=$package',
                '--files-from=${list.path}',
                '--output-dir=$outAgain',
                if (package == null) ...<String>['--exclude-tags', 'golden'],
              ],
              cwd: app,
              log: log,
            );
            lock.end(againWhat);
            final GateDistRun second = readGateDistRun(
              Directory(outAgain),
              filtered: package == null,
            );
            GateVerdict v2 = judgeDistTest(r2.exitCode, r2.output);
            if (hostedUnit) {
              v2 = judgeHostedUnit(v2, r2.exitCode, second, again.toList());
            }
            head = head.replaced(again, second);
            v = judgeRunAgain(
              head,
              v2,
              files: files,
              again: again,
              hostedUnit: hostedUnit,
            );
            comparable =
                v2.ok ||
                v2.summary == kNoTestsRan ||
                (r2.exitCode == 1 && v2.summary.contains('FAILED'));
          }
          final Map<String, String> suites = gateSuiteStatuses(head, reused);
          if (v.ok) {
            return GateVerdict(
              true,
              '${v.summary}$reusedNote',
              reds: reusedReds,
              suites: suites,
            );
          }
          if (o.assistHosted) return v;
          final List<String> unaccounted = <String>{
            ...head.noFairRun,
            ...head.unplaceable,
            ...head.unaccounted(files),
          }.toList();
          // Compared only as "these suites ran and are red": dist_test's red exit
          // with a FAILED verdict, every suite accounted for.
          if (!comparable || unaccounted.isNotEmpty || head.red.isEmpty) {
            // Not a clean "these suites are red": nothing to compare.
            return GateVerdict(
              false,
              '${v.summary}${unaccounted.isEmpty ? '' : ' (${unaccounted.length} suite(s) without a fair run)'}',
              reds: reusedReds,
              suites: suites,
            );
          }
          final String compareWhat =
              '$runTag: ${head.red.length} red suite(s) at the merge base';
          lock.begin(compareWhat);
          final List<GateRed> reds = await compareTests(
            item: item,
            head: head,
            package: package,
            log: log,
            tag: tag,
          );
          lock.end(compareWhat);
          // A red suite is pre-existing only when every failing test of it is.
          for (final GateSuiteRun s in head.red) {
            final String subject = package == null
                ? s.suite
                : '$package/${s.suite}';
            final Set<GateRedKind> kinds = <GateRedKind>{
              for (final GateRed r in reds)
                if (r.subject == subject) r.kind,
            };
            suites[s.suite] = kinds.contains(GateRedKind.fresh)
                ? kSuiteRed
                : kinds.contains(GateRedKind.machine)
                ? kSuiteMachine
                : kSuitePreexisting;
          }
          final GateVerdict c = verdictFromReds(
            <GateRed>[...reusedReds, ...reds],
            ran: '${head.suites.length} suite(s) ran$reusedNote',
            suites: suites,
          );
          return c;
        }

        Future<void> item(
          String name,
          Future<GateVerdict> Function(File) body,
        ) async {
          if (!toRun.contains(name)) return;
          final Stopwatch t = Stopwatch()..start();
          final File log = File('${logs.path}/$name.log');
          if (log.existsSync()) log.deleteSync();
          GateVerdict v;
          lock.begin(name);
          try {
            v = await body(log);
          } on Object catch (e) {
            v = GateVerdict.fail('local_gate error: $e');
          } finally {
            lock.end(name);
          }
          if (keys.containsKey(name)) v = v.copyWith(key: keys[name]);
          await settle(name, v, t);
        }

        // Cheap and local first, then the scheduler's work side by side.
        await item('format', (File log) async {
          final _Ran r = await _run(
            resolveBash(),
            <String>['tool/dart_format.sh', 'check'],
            cwd: workdir,
            log: log,
          );
          return r.exitCode == 0
              ? const GateVerdict.pass('every owned Dart file is formatted')
              : GateVerdict.fail('dart_format.sh check exit ${r.exitCode}');
        });
        await item(
          'browser-extension',
          (File log) => runBrowserExtensionGate(
            workdir: workdir,
            log: log,
            tree: tree,
            nodeToolchain: nodeToolchain,
            records: records,
            mergeBase: mergeBase,
          ),
        );
        await Future.wait(<Future<void>>[
          item('analyze', (File log) async {
            // The whole app takes 10 to 17 GB, often more than a cloud machine
            // has; its largest top-level directory 12 (BUG-6445). So there
            // it goes out in parts, and whole only without them.
            final List<String> parts = onCloud
                ? heavyAnalyzeParts(app) ?? const <String>[]
                : const <String>[];
            final List<String> others = parts.isEmpty
                ? const <String>[]
                : _gateOtherNodes(app);
            if (others.isNotEmpty) {
              final Map<String, ({int exitCode, String output})> runs =
                  <String, ({int exitCode, String output})>{};
              await Future.wait(<Future<void>>[
                for (final String part in parts)
                  () async {
                    final String out = '${logs.path}/dist-analyze-$part';
                    _fresh(out);
                    final _Ran p = await _runDistTest(
                      o,
                      dart,
                      <String>[
                        '--analyze',
                        '--workers=${others.join(',')}',
                        '--output-dir=$out',
                        part,
                      ],
                      cwd: app,
                      log: File('${logs.path}/analyze-$part.log'),
                      cloud: onCloud,
                    );
                    runs[part] = (exitCode: p.exitCode, output: p.output);
                  }(),
              ]);
              final ({GateVerdict? green, String why}) split =
                  judgeAnalyzeParts(runs);
              if (split.green case final GateVerdict green) return green;
              stdout.writeln(
                '  [analyze] not proven clean in parts (${split.why}), '
                'again whole and without a cloud machine',
              );
            }
            _fresh('${logs.path}/dist-analyze');
            final _Ran r = await _runDistTest(
              o,
              dart,
              <String>[
                '--analyze',
                // The run's logs outlive the throwaway worktree.
                '--output-dir=${logs.path}/dist-analyze',
              ],
              cwd: app,
              log: log,
            );
            final GateVerdict v = judgeDistAnalyze(r.exitCode, r.output);
            if (v.ok) return v;
            final List<AnalyzerDiagnostic> head = parseAnalyzerDiagnostics(
              r.output,
            );
            if (head.isEmpty || analyzerIssueCount(r.output) != head.length) {
              // Not "these diagnostics": the analyzer did not finish, or its
              // output is not what is parsed here. Nothing to compare.
              return v;
            }
            // The merge base is analyzed on the node the head was, as the
            // tests' reds are compared on the node they were red on: a run
            // elsewhere (that it was placed elsewhere included) is no baseline.
            final String node = gateAnalyzeNode(r.output);
            List<AnalyzerDiagnostic>? atBase;
            final String? bw = await baseTree();
            if (bw != null) {
              _fresh('${logs.path}/base-analyze');
              final _Ran b = await _runDistTest(
                o,
                dart,
                <String>[
                  '--analyze',
                  '--workers=$node',
                  '--output-dir=${logs.path}/base-analyze',
                ],
                cwd: '$bw/fushi',
                log: log,
              );
              if (gateAnalyzeNode(b.output) == node) {
                if (judgeDistAnalyze(b.exitCode, b.output).ok) {
                  atBase = const <AnalyzerDiagnostic>[];
                } else {
                  final List<AnalyzerDiagnostic> d = parseAnalyzerDiagnostics(
                    b.output,
                  );
                  if (d.isNotEmpty &&
                      analyzerIssueCount(b.output) == d.length) {
                    atBase = d;
                  }
                }
              }
            }
            return verdictFromReds(
              classifyDiagnostics(head: head, base: atBase),
              ran: '${head.length} diagnostic(s)',
            );
          }),
          item('tests', (File log) async {
            if (shared.isNotEmpty) {
              return _runShared(
                o: o,
                jobs: shared,
                mainWorkflow: mainWorkflow,
                sha: sha,
                app: app,
                dart: dart,
                logs: logs,
                log: log,
                runExtension: (File partLog) => runBrowserExtensionGate(
                  workdir: workdir,
                  log: partLog,
                  tree: tree,
                  nodeToolchain: nodeToolchain,
                  records: records,
                  mergeBase: mergeBase,
                ),
                runTests:
                    (
                      String tag,
                      String? package,
                      List<String> files,
                      File partLog,
                    ) => runSuites(
                      item: 'tests',
                      package: package,
                      files: files,
                      reused: const <String, String>{},
                      reusedReds: const <GateRed>[],
                      reusedNote: '',
                      log: partLog,
                      tag: tag,
                    ),
              );
            }
            if (units != null) {
              return _runUnits(
                lock: lock,
                watchGreen: watchGreen,
                assistPlan: assistPlan,
                assistTable: assistTable,
                o: o,
                sha: sha,
                total: units,
                app: app,
                dart: dart,
                logs: logs,
                log: log,
                runUnit:
                    (
                      String unit,
                      List<String> files,
                      File unitLog,
                      File timings,
                    ) => runSuites(
                      item: 'tests',
                      package: null,
                      files: files,
                      reused: const <String, String>{},
                      reusedReds: const <GateRed>[],
                      reusedNote: '',
                      log: unitLog,
                      tag: unit,
                      timings: timings,
                    ),
              );
            }
            final _Ran selected = await _run(
              dart,
              <String>[
                'tool/pre_push_check.dart',
                '--base=$mergeBase',
                '--list',
                '--app-tests-only',
                '--hub-limit=1000000',
              ],
              cwd: app,
              log: log,
            );
            if (selected.exitCode != 0) {
              return GateVerdict.fail(
                'pre_push_check --list exit ${selected.exitCode}',
              );
            }
            final String? mismatch = prePushListMismatch(selected.output);
            if (mismatch != null) return GateVerdict.fail(mismatch);
            final _Ran scoped = await _run(
              dart,
              <String>['tool/tests_for_changes.dart', '--scope-guards'],
              cwd: app,
              log: log,
            );
            if (scoped.exitCode != 0) {
              return GateVerdict.fail(
                'tests_for_changes --scope-guards exit ${scoped.exitCode}',
              );
            }
            final List<String> files = <String>{
              ...parsePrePushList(selected.output),
              ...parsePathList(scoped.output),
            }.toList()..sort();
            if (files.isEmpty) {
              return const GateVerdict.fail('no test selected');
            }
            Map<String, String> reused = const <String, String>{};
            List<GateRed> reusedReds = const <GateRed>[];
            String note = '';
            final GateItemRecord? was = prior?.record.items['tests'];
            if (prior != null && was != null) {
              Set<String> affected = <String>{};
              if (prior.changed.isNotEmpty) {
                final _Ran hit = await _run(
                  dart,
                  <String>['tool/tests_for_changes.dart', ...prior.changed],
                  cwd: app,
                  log: log,
                );
                if (hit.exitCode != 0) {
                  return GateVerdict.fail(
                    'tests_for_changes over the change since '
                    '${prior.record.sha.substring(0, 10)} exit ${hit.exitCode}',
                  );
                }
                affected = parsePathList(hit.output).toSet();
              }
              reused = planGateSuites(
                all: files,
                prior: was.suites,
                priorMergeBase: prior.record.mergeBase,
                mergeBase: mergeBase,
                changedSince: prior.changed,
                affected: affected,
              ).reused;
              reusedReds = <GateRed>[
                for (final GateRed r in was.reds)
                  if (r.kind == GateRedKind.preexisting &&
                      reused[r.subject] == kSuitePreexisting)
                    r,
              ];
              if (reused.isNotEmpty) {
                note =
                    '; ${reused.length} suite(s) reused from '
                    '${prior.record.sha.substring(0, 10)}';
              }
            }
            final List<String> run = gateSuitesToRun(files, reused);
            if (run.isEmpty) {
              return GateVerdict(
                true,
                'all ${files.length} selected suites reused from '
                '${prior!.record.sha.substring(0, 10)}',
                reds: reusedReds,
                suites: reused,
              );
            }
            return runSuites(
              item: 'tests',
              package: null,
              files: gateRunnableSuites(app, run),
              reused: reused,
              reusedReds: reusedReds,
              reusedNote: note,
              log: log,
            );
          }),
          item('packages', (File log) async {
            final List<String> packages = changedPackages(
              changed,
              (String p) => Directory('$workdir/$p/test').existsSync(),
              every:
                  hostedTestsEveryPackage(
                    full: fullReason != null,
                    changed: changed,
                    allPackages: parseAllPackagesPattern(mainWorkflow),
                  )
                  ? _git(root, <String>[
                      'ls-tree',
                      '--name-only',
                      sha,
                      'packages/',
                    ]).split('\n')
                  : const <String>[],
            );
            if (packages.isEmpty) {
              return const GateVerdict.pass(
                'no workspace package with tests changed',
              );
            }
            final RepoFs fs = RepoFs(Directory(workdir));
            final Map<String, GateItemRecord> each = <String, GateItemRecord>{};
            final List<String> summaries = <String>[];
            bool ok = true;
            for (final String p in packages) {
              // The package's every suite at the head -- the same enumeration
              // dist_test --package runs -- is what has to be covered; a record
              // only knows the suites that got a fair run.
              final List<String> all = schedDiscoverSuites(
                '$workdir/$p',
                const <String>['test'],
              ).keys.toList();
              if (all.isEmpty) {
                each[p] = GateVerdict.fail('no test/**_test.dart').toRecord();
                ok = false;
                summaries.add('${p.substring('packages/'.length)} no suites');
                continue;
              }
              final GateItemRecord? was =
                  prior?.record.items['packages']?.packages[p];
              final ({Map<String, String> reused, List<String> run}) plan =
                  planGateSuites(
                    all: all,
                    prior:
                        prior != null &&
                            was != null &&
                            !packageReadsChanged(p, prior.changed, fs)
                        ? was.suites
                        : null,
                    priorMergeBase: prior?.record.mergeBase ?? '',
                    mergeBase: mergeBase,
                    changedSince: prior?.changed ?? const <String>[],
                    affected: const <String>{},
                  );
              final Map<String, String> reused = plan.reused;
              final List<GateRed> reusedReds = <GateRed>[
                for (final GateRed r in was?.reds ?? const <GateRed>[])
                  if (r.kind == GateRedKind.preexisting &&
                      reused[r.subject.substring(p.length + 1)] ==
                          kSuitePreexisting)
                    r,
              ];
              final List<String> run = plan.run;
              final String note = reused.isEmpty
                  ? ''
                  : '; ${reused.length} suite(s) reused from '
                        '${prior!.record.sha.substring(0, 10)}';
              final GateVerdict v = run.isEmpty
                  ? GateVerdict(
                      true,
                      'all ${reused.length} suites reused from '
                      '${prior!.record.sha.substring(0, 10)}',
                      reds: reusedReds,
                      suites: reused,
                    )
                  : await runSuites(
                      item: 'packages',
                      package: p,
                      files: run,
                      reused: reused,
                      reusedReds: reusedReds,
                      reusedNote: note,
                      log: log,
                    );
              each[p] = v.toRecord();
              ok = ok && v.ok;
              summaries.add('${p.substring('packages/'.length)} ${v.summary}');
            }
            return GateVerdict(
              ok,
              summaries.join('; '),
              reds: <GateRed>[
                for (final GateItemRecord r in each.values) ...r.reds,
              ],
              packages: each,
            );
          }),
        ]);
      }

      if (o.assistHosted) {
        final GateVerdict? result = found['tests'];
        stdout.writeln(
          'LOCAL ASSIST: ${result?.summary ?? 'no result'}; no gate issued',
        );
        return result != null && result.ok ? 0 : 1;
      }
      // An --only run of a commit adds to that commit's record.
      final GateRecord? earlier = records
          .where((GateRecord r) => r.sha == sha && r.mergeBase == mergeBase)
          .firstOrNull;
      writeGateRecord(
        recordsDir,
        GateRecord(
          sha: sha,
          mergeBase: mergeBase,
          at: DateTime.now(),
          gateCode: gateCode,
          items: recordedGateItems(earlier, found),
        ),
      );
      if (verdicts.values.any((GateVerdict v) => v.setupFailed)) {
        stderr.writeln('LOCAL GATE: INCOMPLETE - $sha (test setup failed)');
        return 70;
      }
      final bool green = o.items.every((String i) => verdicts[i]?.ok ?? false);
      final int preexisting = <GateVerdict>[...verdicts.values].fold<int>(
        0,
        (int n, GateVerdict v) =>
            n +
            v.reds
                .where((GateRed r) => r.kind == GateRedKind.preexisting)
                .length,
      );
      final String machine = machineRedsText(<GateRed>[
        for (final GateVerdict v in verdicts.values) ...v.reds,
      ]);
      // `gate` only when the whole gate ran: an --only subset is not the gate.
      final bool whole = o.items.length == kLocalGateItems.length;
      if (green && whole && o.postStatus) {
        final bool posted = await statuses.write(
          kGateContext,
          GateState.success.name,
          gateStatusCommand(
            repo: o.repo,
            sha: sha,
            description:
                'no new red in any local-gate item'
                '${preexisting == 0 ? '' : ' ($preexisting pre-existing, all in open BUGs)'}'
                ' in ${_elapsed(wall.elapsed)}$machine',
          ),
        );
        stdout.writeln(
          posted
              ? '  [gate] success (local)'
              : '  [gate] could not post after ${statuses.attempts} tries',
        );
      }
      stdout.writeln('  where the time went (start, how long, what):');
      lock.timeTable().forEach((String l) => stdout.writeln('  $l'));
      stdout.writeln(
        'LOCAL GATE: ${green ? 'PASSED' : 'FAILED'} - $sha in '
        '${_elapsed(wall.elapsed)}; '
        '${o.items.map((String i) => '$i ${verdicts[i]?.ok ?? false ? 'ok' : 'red'}${reusedFrom.containsKey(i) ? ' (reused)' : ''}').join(', ')}'
        '${preexisting == 0 ? '' : '; $preexisting pre-existing red(s)'}$machine',
      );
      return green ? 0 : 1;
    }();
    if (!o.postStatus || o.assistHosted) return verdict;
    // What GitHub shows must be what was concluded here.
    final List<String>? differ = await statuses.reconcile(
      repo: o.repo,
      sha: sha,
    );
    if (differ != null && differ.isEmpty) {
      await cancelVerifiedHostedRuns(
        options: o,
        sha: sha,
        branch: branch,
        fork: fork,
        verified:
            verdict == 0 &&
            statuses.wanted[kGateContext] == GateState.success.name &&
            !statuses.failed.contains(kGateContext),
        gh: runGh,
      );
      return verdict;
    }
    stderr.writeln(
      differ == null
          ? 'local_gate: could not read the statuses of $sha back from GitHub; '
                'they may not show this result'
          : 'local_gate: GitHub does not show what this run concluded for '
                '${differ.map((String c) => '$c (${statuses.wanted[c]})').join(', ')}'
                ' -- the status could not be written',
    );
    // A red verdict stays the exit; a green one is not green on GitHub.
    return verdict == 0 ? kLocalGateStatusNotWritten : verdict;
  } finally {
    // Only this run's own worktrees (its ledger), however the run ends.
    for (final String w in lock.owned) {
      if (o.keep || await removeOwnedWorktree(root, w)) lock.disown(w);
    }
    lock.release();
  }
}

/// `--release-static=` (test_flow/release_static.dart): whether the release of a
/// commit would go red on the analysis or a guard. 0: it would not; 1: it
/// would, and on what; 70: could not be found out; 75: another run of it is
/// going; 77: not a commit of develop. What GitHub found out already
/// (tool/release_static.py) is not run again.
Future<int> _releaseStatic(LocalGateOptions o) async {
  final String root = _git(Directory.current.path, <String>[
    'rev-parse',
    '--show-toplevel',
  ]);
  _git(root, <String>[
    'fetch',
    '--quiet',
    'origin',
    '+refs/heads/develop:refs/remotes/origin/develop',
  ]);
  const String develop = 'refs/remotes/origin/develop';
  final String sha = _git(root, <String>[
    'rev-parse',
    '--verify',
    '${o.releaseStatic == 'develop' ? develop : o.releaseStatic}^{commit}',
  ]);
  if (Process.runSync(
        'git',
        <String>['merge-base', '--is-ancestor', sha, develop],
        workingDirectory: root,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).exitCode !=
      0) {
    stderr.writeln('RELEASE STATIC: $sha is not on develop');
    return kLocalGateNotPermitted;
  }
  final Directory logs = Directory(
    '${Directory.systemTemp.path}/fushi-local-gate/'
    'static-${sha.substring(0, 12)}',
  )..createSync(recursive: true);
  final File log = File('${logs.path}/static.log');
  final ProcessResult asked = await Process.run(
    Platform.isWindows ? 'python' : 'python3',
    <String>['tool/release_static.py', sha],
    workingDirectory: Directory(_toolApp).parent.path,
    environment: <String, String>{'GITHUB_REPOSITORY': o.repo},
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (asked.exitCode != 0) {
    stderr.writeln('RELEASE STATIC: NOT KNOWN\n${asked.stderr}');
    return 70;
  }
  final Map<String, dynamic> known =
      jsonDecode('${asked.stdout}') as Map<String, dynamic>;
  switch (known['state']) {
    case 'passed':
      stdout.writeln('RELEASE STATIC: PASSED - ${known['why']}');
      return 0;
    case 'red':
      stderr.writeln('RELEASE STATIC: RED on GitHub\n${known['why']}');
      return 1;
  }

  final String commonDir = _git(root, <String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  // Its own lock: whoever helps the full run of this commit meanwhile
  // (--assist-release) is not in the way, nor is this to them.
  final Directory locks = Directory(
    '${gateLocksDir(commonDir).parent.path}/static-locks',
  );
  final GateLockAttempt attempt = acquireGateRunLock(dir: locks, sha: sha);
  if (attempt is! GateLockAcquired) {
    stderr.writeln('RELEASE STATIC: another run of $sha is going');
    return kLocalGateAlreadyRunning;
  }
  final GateRunLock lock = attempt.lock;
  try {
    await lock.reapDied(root);
    await reapDeadGateRuns(dir: locks, root: root, except: sha);
    final String workdir =
        '${Directory(commonDir).parent.parent.path}/fushi-wt/'
        'local-gate-${sha.substring(0, 12)}-${lock.runId}';
    final _Ran setup = await _setUpWorktree(
      root: root,
      workdir: workdir,
      commit: sha,
      log: log,
      lock: lock,
    );
    if (setup.exitCode != 0) {
      stderr.writeln('RELEASE STATIC: NOT KNOWN\nsetup failed, ${log.path}');
      return 70;
    }
    final String app = '$workdir/fushi';
    final String dart = Platform.resolvedExecutable;

    Future<ReleaseStatic> analyze() async {
      final Directory out = Directory('${logs.path}/dist-analyze');
      _fresh(out.path);
      final _Ran r = await _runDistTest(
        o,
        dart,
        <String>['--analyze', '--output-dir=${out.path}'],
        cwd: app,
        log: File('${logs.path}/analyze.log'),
      );
      final GateVerdict v = judgeDistAnalyze(r.exitCode, r.output);
      return judgeReleaseAnalyze(
        ok: v.ok,
        summary: v.summary,
        output: r.output,
      );
    }

    Future<ReleaseStatic> standalone() async {
      final _Ran r = await _run(
        resolveBash(),
        <String>['tool/analyze_standalone.sh'],
        cwd: workdir,
        log: File('${logs.path}/standalone.log'),
      );
      return judgeReleaseStandalone(exitCode: r.exitCode, output: r.output);
    }

    Future<ReleaseStatic> guards() async {
      final _Ran listed = await _run(
        dart,
        <String>['tool/tests_for_changes.dart', '--scope-guards'],
        cwd: app,
        log: log,
      );
      return judgeReleaseGuards(
        listed.exitCode == 0
            ? (parsePathList(listed.output)..sort())
            : const <String>[],
        run: (List<String> files, {required bool hosted}) async {
          final String tag = hosted ? 'guards-hosted' : 'guards';
          final Directory out = Directory('${logs.path}/dist-$tag');
          _fresh(out.path);
          final File list = File('${logs.path}/$tag.txt')
            ..writeAsStringSync('${files.join('\n')}\n');
          final _Ran r = await _runDistTest(
            o,
            dart,
            <String>[
              if (hosted) '--as-hosted',
              '--files-from=${list.path}',
              '--output-dir=${out.path}',
              '--exclude-tags',
              'golden',
            ],
            cwd: app,
            log: File('${logs.path}/$tag.log'),
          );
          final GateVerdict v = judgeDistTest(r.exitCode, r.output);
          return (
            ok: v.ok,
            summary: v.summary,
            suites: readGateDistRun(out, filtered: true).suites,
          );
        },
      );
    }

    final ReleaseStatic found = (await Future.wait(<Future<ReleaseStatic>>[
      if (known['analysis'] != true) ...<Future<ReleaseStatic>>[
        analyze(),
        standalone(),
      ],
      guards(),
    ])).reduce((ReleaseStatic a, ReleaseStatic b) => a + b);
    for (final String r in found.red) {
      stderr.writeln('RED $r');
    }
    for (final String u in found.unknown) {
      stderr.writeln('NOT KNOWN $u');
    }
    if (!found.green) {
      stderr.writeln('RELEASE STATIC: NOT PASSED, logs in ${logs.path}');
      return found.exitCode;
    }
    stdout.writeln('RELEASE STATIC: PASSED - ran here');
    if (!o.postStatus) return 0;
    // So that the next ask need not run it again; without it, it only does.
    final ProcessResult wrote = await runGh(<String>[
      'api',
      '-X',
      'POST',
      'repos/${o.repo}/statuses/$sha',
      '-f',
      'state=success',
      '-f',
      'context=$kReleaseStaticContext',
      '-f',
      'description=analyze and guards green on our machines',
    ]);
    if (wrote.exitCode != 0) {
      stderr.writeln('could not write $kReleaseStaticContext: ${wrote.stderr}');
    }
    return 0;
  } finally {
    for (final String w in lock.owned) {
      if (await removeOwnedWorktree(root, w)) lock.disown(w);
    }
    lock.release();
  }
}

/// `--assist-release` (test_flow/release_assist.dart). 0: nothing to do, or
/// everything it ran is signed; 1: some shard is not; 70: no setup; 75: another
/// run of the commit is going.
Future<int> _assistRelease(LocalGateOptions o) async {
  // Before anything is asked or set up: with no such machine there is nothing
  // to come of it.
  final String? config = heavyOffloadConfig(Platform.environment, _toolApp);
  final (nodes: Set<String> trusted, :String? refused) = await releaseNodesNow(
    config,
  );
  if (refused != null) stdout.writeln('RELEASE ASSIST: $refused');
  if (trusted.isEmpty) {
    stdout.writeln(
      'RELEASE ASSIST: no machine whose logs a release may rest on '
      '(docs/agent/ci.md)',
    );
    return 0;
  }
  final String root = _git(Directory.current.path, <String>[
    'rev-parse',
    '--show-toplevel',
  ]);
  _git(root, <String>[
    'fetch',
    '--quiet',
    'origin',
    '+refs/heads/develop:refs/remotes/origin/develop',
  ]);
  const String develop = 'refs/remotes/origin/develop';
  final String signer = '${Directory(_toolApp).parent.path}/$kReleaseSigner';
  if (!await releaseSigningOn(root, develop, signer: signer)) {
    stdout.writeln('RELEASE ASSIST: signing is not turned on here');
    return 0;
  }
  final ReleaseRun? run = await waitingReleaseRun(o.repo, 'develop');
  if (run == null) {
    stdout.writeln('RELEASE ASSIST: no full run waits');
    return 0;
  }
  final String sha = run.sha;
  if (Process.runSync(
        'git',
        <String>['merge-base', '--is-ancestor', sha, develop],
        workingDirectory: root,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).exitCode !=
      0) {
    stderr.writeln('RELEASE ASSIST: $sha is not on develop');
    return kLocalGateNotPermitted;
  }
  final int? total = releaseShardCount(
    _git(root, <String>['show', '$sha:.github/workflows/release.yml']),
  );
  if (total == null) return 0;
  stdout.writeln('RELEASE ASSIST: run ${run.id} of $sha waits');
  if (o.dryRun) return 0;

  final String commonDir = _git(root, <String>[
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  final GateLockAttempt attempt = acquireGateRunLock(
    dir: gateLocksDir(commonDir),
    sha: sha,
  );
  if (attempt is! GateLockAcquired) return kLocalGateAlreadyRunning;
  final GateRunLock lock = attempt.lock;
  try {
    await lock.reapDied(root);
    final String workdir =
        '${Directory(commonDir).parent.parent.path}/fushi-wt/'
        'local-gate-${sha.substring(0, 12)}-${lock.runId}';
    final Directory logs = Directory(
      '${Directory.systemTemp.path}/fushi-local-gate/'
      'release-${sha.substring(0, 12)}',
    );
    _fresh(logs.path);
    logs.createSync(recursive: true);
    final File log = File('${logs.path}/release.log');
    final _Ran setup = await _setUpWorktree(
      root: root,
      workdir: workdir,
      commit: sha,
      log: log,
      lock: lock,
      assistOnly: true,
    );
    if (setup.exitCode != 0) {
      stderr.writeln('RELEASE ASSIST: setup failed, ${log.path}');
      return 70;
    }
    final String app = '$workdir/fushi';
    final String dart = Platform.resolvedExecutable;
    Future<String?> gh(List<String> args) async {
      final ProcessResult r = await runGh(args);
      return r.exitCode == 0 ? '${r.stdout}' : null;
    }

    // The checked-in table is not one release.yml takes a signature for.
    final (String? table, _) = await _pickTable(o, app, logs, log);
    final String? timings = table == null || table.isEmpty
        ? null
        : await _downloadTable(o, table, logs, gh);
    final List<CommitStatus>? statuses = _readStatuses(o.repo, sha);
    if (timings == null || statuses == null) {
      stderr.writeln('RELEASE ASSIST: no timing table or no statuses');
      return 70;
    }
    final _Ran cut = await _run(
      dart,
      <String>[
        'tool/unit_status_ci.dart',
        'partition',
        '--total=$total',
        '--suite-timings=$timings',
      ],
      cwd: app,
      log: File('${logs.path}/partition.log'),
    );
    final String json = const LineSplitter()
        .convert(cut.output)
        .lastWhere((String l) => l.startsWith('{'), orElse: () => '');
    if (cut.exitCode != 0 || json.isEmpty) return 70;
    final File partition = File('${logs.path}/partition.json')
      ..writeAsStringSync(json);
    final List<List<String>> shards = <List<String>>[
      for (final Object? s
          in (jsonDecode(json) as Map<String, dynamic>)['shards'] as List)
        (s as List<dynamic>).cast<String>(),
    ];
    final File key = File('${logs.path}/release_shard_key.pub')
      ..writeAsStringSync(
        _git(root, <String>['show', '$develop:$kReleaseKeyPath']),
      );
    final Set<String> nodes = gateNodesKnownTo(
      _gateGeneration(app),
      trusted,
    ).toSet();
    final bool cloud = nodes.any(
      (String n) => SchedCloudProvider.ofNode(n) != null,
    );
    if (shards.length != total || nodes.isEmpty) {
      stderr.writeln('RELEASE ASSIST: ${shards.length} shards, nodes $nodes');
      return 70;
    }
    final ({List<int> signed, Map<int, String> not}) result =
        await signReleaseShards(
          left: <int>{
            for (int i = 0; i < total; i++) i,
          }.difference(signedShards(statuses, total, table!)),
          width: cloud
              ? gateAssistWidth(app, config: config, heavyDir: heavyStateDir())
              : kLocalGateUnitConcurrency,
          waits: () => releaseRunWaits(o.repo, run),
          run: (int i) async {
            final SchedCloudSigned now = await releaseNodesNow(config);
            final Set<String> usable = nodes.intersection(now.nodes);
            if (usable.isEmpty) return (null, now.refused ?? 'no machine left');
            final String tag = 'release-$i-of-$total';
            final Directory out = Directory('${logs.path}/dist-$tag');
            final File files = File('${logs.path}/$tag.txt')
              ..writeAsStringSync('${shards[i].join('\n')}\n');
            stdout.writeln('  [release] $tag: ${shards[i].length} suites');
            final _Ran r = await whileAssisting(
              signal: File('${out.path}/$kHostedStartedFile'),
              started: () async => await releaseRunWaits(o.repo, run) == false,
              run: () => _runDistTest(
                usable.any((String n) => SchedCloudProvider.ofNode(n) != null)
                    ? o
                    : o.withoutCloud(),
                dart,
                <String>[
                  '--as-hosted',
                  '--files-from=${files.path}',
                  '--workers=${usable.join(',')}',
                  '--output-dir=${out.path}',
                  '--exclude-tags',
                  'golden',
                ],
                cwd: app,
                log: File('${logs.path}/$tag.log'),
              ),
            );
            final GateVerdict v = judgeDistTest(r.exitCode, r.output);
            stdout.writeln('  [release] $tag: $v');
            if (!v.ok) return (null, v.summary);
            return releaseEvidence(
              out,
              sha: sha,
              exitCode: r.exitCode,
              nodes: usable,
              now: () => releaseNodesNow(config),
              skippedByHosted: readHostedSkips(File(timings)),
            );
          },
          sign: (int i, Map<String, Object?> evidence) async {
            final File proof = File('${logs.path}/evidence-$i.json')
              ..writeAsStringSync(jsonEncode(evidence));
            final _Ran s = await _run(
              'node',
              <String>[
                signer,
                'sign',
                '--repo=${o.repo}',
                '--commit=$sha',
                '--shard=$i/$total',
                '--table=$table',
                '--partition=${partition.path}',
                '--timings=$timings',
                '--evidence=${proof.path}',
                '--public-key=${key.path}',
              ],
              cwd: root,
              log: log,
            );
            final String line = const LineSplitter()
                .convert(s.output)
                .firstWhere((String l) => l.startsWith('{'), orElse: () => '');
            if (s.exitCode != 0 || line.isEmpty) return s.output.trim();
            final Map<String, dynamic> status =
                jsonDecode(line) as Map<String, dynamic>;
            return await gh(<String>[
                      'api',
                      '-X',
                      'POST',
                      'repos/${o.repo}/statuses/$sha',
                      '-f',
                      'state=success',
                      '-f',
                      'context=${status['context']}',
                      '-f',
                      'description=${status['description']}',
                    ]) ==
                    null
                ? 'could not write its status'
                : null;
          },
        );
    stdout.writeln(
      'RELEASE ASSIST: signed ${result.signed}'
      '${result.not.isEmpty ? '' : '; left to GitHub: ${result.not}'}',
    );
    return result.not.isEmpty ? 0 : 1;
  } finally {
    for (final String w in lock.owned) {
      if (await removeOwnedWorktree(root, w)) lock.disown(w);
    }
    lock.release();
  }
}

/// Every status of [sha], or null when gh cannot list them (the caller must
/// then treat no unit as green and pin nothing).
List<CommitStatus>? _readStatuses(String repo, String sha) {
  final ProcessResult r = runGhSync(statusListCommand(repo: repo, sha: sha));
  if (r.exitCode != 0) {
    stderr.writeln('  [units] could not list the statuses: ${r.stderr}');
    return null;
  }
  try {
    return parseStatusLines('${r.stdout}');
  } on FormatException catch (e) {
    stderr.writeln('  [units] unreadable statuses: ${e.message}');
    return null;
  }
}

/// Whether what cloud machines ran of [tag] may stand for the hosted shard's
/// result; says why not. [timings] null: what the hosted one skips is not
/// known, so nothing may have been skipped.
CloudCredit _assistCredit(String tag, Directory logs, File? timings) {
  final CloudCredit cloud = cloudCredit(
    Directory('${logs.path}/dist-$tag'),
    skippedByHosted: timings == null ? null : readHostedSkips(timings),
  );
  if (cloud.why.isNotEmpty) {
    stdout.writeln(
      '  [units] $tag: left to GitHub, not counted (a suite the machine '
      'itself gets wrong belongs in kSchedCloudUnfit):',
    );
    for (final String w in cloud.why.take(20)) {
      stdout.writeln('    $w');
    }
  }
  return cloud;
}

/// The tests item of assistance on a fast run: the parts of [jobs]
/// (test_flow/shared_jobs.dart) that still wait for a hosted machine, each
/// chosen the way the hosted one chooses, and a commit status for each that is
/// wholly green. A red one says nothing: the hosted job runs it.
Future<GateVerdict> _runShared({
  required LocalGateOptions o,
  required List<SharedJob> jobs,
  required String mainWorkflow,
  required String sha,
  required String app,
  required String dart,
  required Directory logs,
  required File log,
  required Future<GateVerdict> Function(File log) runExtension,
  required Future<GateVerdict> Function(
    String tag,
    String? package,
    List<String> files,
    File log,
  )
  runTests,
}) async {
  final String workdir = Directory(app).parent.path;
  Future<String?> gh(List<String> args) async {
    final ProcessResult r = await runGh(args);
    log.writeAsStringSync(
      '\$ gh ${args.join(' ')}\n${r.stdout}${r.stderr}-> exit ${r.exitCode}\n',
      mode: FileMode.append,
    );
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  // The list the hosted run chooses by, asked the same way (main.yml).
  final String? listed = await gh(<String>[
    'api',
    '--paginate',
    'repos/${o.repo}/pulls/${o.pr}/files?per_page=100',
    '--jq',
    '.[] | .filename, (.previous_filename // empty)',
  ]);
  if (listed == null || listed.trim().isEmpty) {
    return const GateVerdict.fail('could not list the changed files');
  }
  final File changed = File('${logs.path}/shared-changed.txt')
    ..writeAsStringSync(listed);
  final Map<SharedJob, String> inputs = <SharedJob, String>{
    for (final SharedJob j in jobs)
      j: j.inputs(
        const LineSplitter().convert(
          j.name == kExtensionJob
              ? extensionFiles(workdir, mainWorkflow, logs)
              : listed,
        ),
      ),
  };
  final UnitHeadCheck head = UnitHeadCheck(
    sha,
    () async => (await gh(<String>[
      'api',
      'repos/${o.repo}/pulls/${o.pr}',
      '--jq',
      '.head.sha',
    ]))?.trim(),
  );

  final Set<String> taken = <String>{};
  Future<(SharedJob, int)?> choose() async {
    if (await head.moved()) return null;
    final List<Map<String, dynamic>>? checks = await hostedChecks(o.repo, sha);
    final List<CommitStatus>? statuses = _readStatuses(o.repo, sha);
    // Not known: nothing new is begun.
    if (checks == null || statuses == null) return null;
    for (final SharedJob j in jobs) {
      final Set<int> waiting = j.candidates(checks, sha);
      // From the other end than the hosted matrix ([unitClaimOrder]).
      for (int i = j.total - 1; i >= 0; i--) {
        if (waiting.contains(i) &&
            !j.green(statuses, i, inputs[j]!) &&
            taken.add(j.context(i))) {
          return (j, i);
        }
      }
    }
    return null;
  }

  // One at a time, so that two workers do not take the same one.
  Future<(SharedJob, int)?> turn = Future<(SharedJob, int)?>.value();
  Future<(SharedJob, int)?> next() => turn = turn.then((_) => choose());

  final List<String> green = <String>[];
  final Map<String, String> not = <String, String>{};

  /// What a green status of the part says; null: not green ([not] says why),
  /// or GitHub has it now.
  Future<String?> done(SharedJob job, int index) async {
    final String context = job.context(index);
    final String name = context.replaceAll('/', '-');
    final File partLog = File('${logs.path}/$name.log');
    if (job.name == kExtensionJob) {
      stdout.writeln('  [tests] $context: running');
      final GateVerdict v = await runExtension(partLog);
      stdout.writeln('  [tests] $context: $v');
      if (v.ok) return 'local ${v.summary}';
      not[context] = v.summary;
      return null;
    }
    final ({List<(String?, List<String>)> runs, String? wrong}) what =
        job.name == kPackageJob
        ? await _packageRuns(
            job,
            index,
            mainWorkflow: mainWorkflow,
            workdir: workdir,
            list: File('${logs.path}/$name.txt'),
            log: partLog,
          )
        : await _affectedRuns(
            job,
            index,
            dart: dart,
            app: app,
            changed: changed,
            log: partLog,
          );
    if (what.wrong != null) {
      not[context] = what.wrong!;
      return null;
    }
    bool cloud = false;
    final List<String> said = <String>[];
    for (final (String? package, List<String> files) in what.runs) {
      final String tag = package == null
          ? name
          : '$name-${package.split('/').last}';
      stdout.writeln('  [tests] $tag: running ${files.length} suites');
      final File signal = File('${logs.path}/dist-$tag/$kHostedStartedFile');
      final GateVerdict v = await whileAssisting(
        signal: signal,
        head: head,
        started: () async {
          final List<Map<String, dynamic>>? checks = await hostedChecks(
            o.repo,
            sha,
          );
          return checks != null && job.begun(checks, sha).contains(index);
        },
        run: () => runTests(tag, package, files, partLog),
      );
      stdout.writeln('  [tests] $tag: $v');
      if (signal.existsSync()) return null; // GitHub has it now.
      if (!unitWhollyGreen(v, files)) {
        not[context] = v.summary;
        return null;
      }
      final CloudCredit credit = _assistCredit(
        tag,
        logs,
        package == null ? File('$app/$kSuiteTimingsPath') : null,
      );
      if (credit.why.isNotEmpty) {
        not[context] = 'not proven';
        return null;
      }
      cloud |= credit.ran;
      said.add(v.summary);
    }
    return '${cloud ? 'cloud' : 'local'} ${said.join('; ')}';
  }

  Future<void> worker() async {
    for (
      (SharedJob, int)? part = await next();
      part != null;
      part = await next()
    ) {
      final (SharedJob job, int index) = part;
      final String? detail = await done(job, index);
      if (detail == null) continue;
      if (await gh(
            job.statusCommand(
              repo: o.repo,
              sha: sha,
              index: index,
              inputs: inputs[job]!,
              detail: detail,
            ),
          ) ==
          null) {
        not[job.context(index)] = 'could not write its status';
        continue;
      }
      green.add(job.context(index));
    }
  }

  final int width = o.assistCloud
      ? gateAssistWidth(
          app,
          config: heavyOffloadConfig(Platform.environment, _toolApp),
          heavyDir: heavyStateDir(),
        )
      : kLocalGateUnitConcurrency;
  final int parts = jobs.fold(0, (int n, SharedJob j) => n + j.total);
  await Future.wait(<Future<void>>[
    for (int i = 0; i < width && i < parts; i++) worker(),
  ]);
  if (head.superseded) {
    return GateVerdict.fail('PR #${o.pr} moved off $sha');
  }
  final String said =
      'wrote ${green.length} part(s) of the fast gate green'
      '${not.isEmpty ? '' : '; left to GitHub: $not'}';
  return not.isEmpty ? GateVerdict.pass(said) : GateVerdict.fail(said);
}

/// The artifact of the newest timing table, as a hosted run picks it (empty:
/// the checked-in one); null with the exit code when it could not be told.
Future<(String?, int)> _pickTable(
  LocalGateOptions o,
  String app,
  Directory logs,
  File log,
) async {
  final File out = File('${logs.path}/pick.out');
  if (out.existsSync()) out.deleteSync();
  final _Ran pick = await _run(
    resolveBash(),
    <String>['tool/test_flow/suite_timings_ci.sh', 'pick'],
    cwd: app,
    log: log,
    environment: <String, String>{
      'GITHUB_OUTPUT': out.path.replaceAll(r'\', '/'),
      'GITHUB_REPOSITORY': o.repo,
    },
  );
  final RegExpMatch? picked = out.existsSync()
      ? RegExp(
          r'^artifact=(\d*)\s*$',
          multiLine: true,
        ).firstMatch(out.readAsStringSync())
      : null;
  return (pick.exitCode == 0 ? picked?.group(1) : null, pick.exitCode);
}

/// The timing table [artifact] as a file under [logs]; null: not to be had.
Future<String?> _downloadTable(
  LocalGateOptions o,
  String artifact,
  Directory logs,
  Future<String?> Function(List<String> args) gh,
) async {
  final String? runId = (await gh(<String>[
    'api',
    'repos/${o.repo}/actions/artifacts/$artifact',
    '--jq',
    '.workflow_run.id',
  ]))?.trim();
  final Directory dir = Directory('${logs.path}/suite-timings');
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  if (runId == null ||
      runId.isEmpty ||
      await gh(<String>[
            'run',
            'download',
            runId,
            '--repo',
            o.repo,
            '--name',
            'suite-timings',
            '--dir',
            dir.path,
          ]) ==
          null) {
    return null;
  }
  final String file = '${dir.path}/suite_timings.json';
  return File(file).existsSync() ? file : null;
}

/// The suites of one shard of affected-tests: main.yml's own command, listing.
Future<({List<(String?, List<String>)> runs, String? wrong})> _affectedRuns(
  SharedJob job,
  int index, {
  required String dart,
  required String app,
  required File changed,
  required File log,
}) async {
  final _Ran selected = await _run(
    dart,
    <String>[
      'tool/pre_push_check.dart',
      ...job.flags.trim().split(RegExp(r'\s+')),
      '--list',
      '--file-shard=$index/${job.total}',
      '--files-from=${changed.path}',
    ],
    cwd: app,
    log: log,
  );
  final List<String> files = gateRunnableSuites(
    app,
    parsePrePushList(selected.output),
  );
  return (
    runs: <(String?, List<String>)>[(null, files)],
    wrong: selected.exitCode != 0
        ? 'pre_push_check --list exit ${selected.exitCode}'
        : prePushListMismatch(selected.output) ??
              (files.isEmpty ? 'no test selected' : null),
  );
}

/// The packages and suites of one group of package-tests: main.yml's own step,
/// which lists them instead of running them ([kPackageListEnv]).
Future<({List<(String?, List<String>)> runs, String? wrong})> _packageRuns(
  SharedJob job,
  int index, {
  required String mainWorkflow,
  required String workdir,
  required File list,
  required File log,
}) async {
  final String? script = packageListScript(mainWorkflow);
  if (script == null) {
    return (
      runs: const <(String?, List<String>)>[],
      wrong: 'its step cannot list',
    );
  }
  list.writeAsStringSync('');
  final _Ran listed = await _run(
    resolveBash(),
    <String>['-c', script],
    cwd: workdir,
    log: log,
    environment: <String, String>{
      'PACKAGE_GROUP': job.parts[index],
      'CHANGED_PACKAGES': job.flags,
      kPackageListEnv: list.path.replaceAll(r'\', '/'),
    },
  );
  final List<(String?, List<String>)> runs = <(String?, List<String>)>[
    for (final List<String> words in list.readAsLinesSync().map(
      (String l) => l.trim().split(' '),
    ))
      (
        'packages/${words.first}',
        words.length > 1
            ? words.sublist(1)
            : (schedDiscoverSuites(
                '$workdir/packages/${words.first}',
                const <String>['test'],
              ).keys.toList()..sort()),
      ),
  ];
  // A group with nothing of what is selected (a few packages changed) is green
  // on GitHub; from here that looks like a list gone wrong, so GitHub says it.
  return (
    runs: runs,
    wrong: listed.exitCode != 0
        ? 'listing its packages: exit ${listed.exitCode}'
        : runs.isEmpty || runs.any(((String?, List<String>) r) => r.$2.isEmpty)
        ? 'no test selected'
        : null,
  );
}

/// The tests item on a full run: the units of the full suite, shared with the
/// hosted shards (see "Units" in the file header).
///
/// [runUnit] runs one unit's suites here and judges them as the fast
/// selection is judged (against the merge base: `gate` means "no new red").
/// A unit's status is written only when it ran fully green -- the hosted
/// shard skips on it, and the hosted gate asks for every unit green -- so a
/// unit red here with pre-existing reds only counts for this gate's verdict.
Future<GateVerdict> _runUnits({
  required bool watchGreen,
  required HostedUnitPlan? assistPlan,
  required String? assistTable,
  required LocalGateOptions o,
  required String sha,
  required int total,
  required String app,
  required String dart,
  required Directory logs,
  required File log,
  required GateRunLock lock,
  required Future<GateVerdict> Function(
    String tag,
    List<String> files,
    File log,
    File timings,
  )
  runUnit,
}) async {
  Future<String?> gh(List<String> args) async {
    final ProcessResult r = await runGh(args);
    log.writeAsStringSync(
      '\$ gh ${args.join(' ')}\n${r.stdout}${r.stderr}-> exit ${r.exitCode}\n',
      mode: FileMode.append,
    );
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  // ---- the timing table: the pinned one, else pin the newest pick ---------
  final List<CommitStatus>? first = _readStatuses(o.repo, sha);
  if (first == null) {
    return const GateVerdict.fail('could not read the commit statuses');
  }
  final UnitHeadCheck? head = o.pr == null || !o.postStatus
      ? null
      : UnitHeadCheck(sha, () async {
          final String? value = await gh(<String>[
            'api',
            'repos/${o.repo}/pulls/${o.pr}',
            '--jq',
            '.head.sha',
          ]);
          if (o.assistHosted && value?.trim() != sha) {
            throw StateError('cannot confirm current PR head for assistance');
          }
          return value?.trim();
        });
  // The final verdict already accepts a single complete partition for
  // this SHA. No need to fetch its (possibly expired) timing artifact,
  // repartition the checkout or claim each completed unit in turn.
  final GateVerdict? complete = completedUnitVerdict(first, total);
  if (complete != null) {
    if (head != null && await head.moved()) {
      return GateVerdict.fail(
        'PR #${o.pr} moved off $sha; stopped claiming units',
      );
    }
    return complete;
  }
  final String table;
  final String? pinned = pinnedTable(first);
  if (o.assistHosted) {
    if (assistPlan == null ||
        assistTable == null ||
        (pinned != null && pinned != assistTable)) {
      return const GateVerdict.fail(
        'missing or conflicting hosted timing table',
      );
    }
    final checks = await hostedChecks(o.repo, sha);
    if (checks == null) {
      return const GateVerdict.fail('could not refresh hosted queue');
    }
    if (assistCandidates(checks, sha, total).isEmpty) {
      return const GateVerdict.pass(
        'hosted queue drained during setup; no units claimed',
      );
    }
    if (queuedUnitPlan(checks, o.repo, sha, total) != assistPlan) {
      return const GateVerdict.fail('hosted plan changed during setup');
    }
    table = assistTable;
  } else if (pinned != null) {
    table = pinned;
  } else {
    final (String? picked, int exit) = await _pickTable(o, app, logs, log);
    if (picked == null) {
      return GateVerdict.fail('suite_timings_ci.sh pick exit $exit');
    }
    final String pickedLabel = tableLabel(picked);
    List<CommitStatus> after = first;
    if (o.postStatus) {
      await gh(
        tablePinCommand(
          repo: o.repo,
          sha: sha,
          table: pickedLabel,
          by: 'local',
        ),
      );
      // Re-read: a hosted shard that pinned first wins (pinnedTable: oldest).
      after = _readStatuses(o.repo, sha) ?? first;
    }
    table = pinnedTable(after) ?? pickedLabel;
  }
  String? tablePath;
  final String artifact = tableArtifactId(table)!;
  if (artifact.isNotEmpty) {
    tablePath = await _downloadTable(o, artifact, logs, gh);
    if (tablePath == null) {
      return GateVerdict.fail('could not download the pinned table $table');
    }
  }

  // ---- the partition, by the commit's own code (as its hosted shards) ----
  final _Ran part = await _run(
    dart,
    <String>[
      'tool/unit_status_ci.dart',
      'partition',
      '--total=$total',
      if (tablePath != null) '--suite-timings=$tablePath',
    ],
    cwd: app,
    log: File('${logs.path}/units-partition.log'),
  );
  final String json = const LineSplitter()
      .convert(part.output)
      .lastWhere((String l) => l.startsWith('{'), orElse: () => '');
  if (part.exitCode != 0 || json.isEmpty) {
    return GateVerdict.fail('unit_status_ci partition exit ${part.exitCode}');
  }
  final Map<String, dynamic> parsed = jsonDecode(json) as Map<String, dynamic>;
  final String digest = parsed['digest'] as String;
  final List<List<String>> shards = <List<String>>[
    for (final Object? s in parsed['shards'] as List<dynamic>)
      (s as List<dynamic>).cast<String>(),
  ];
  if (shards.length != total) {
    return GateVerdict.fail(
      'partition has ${shards.length} shards, not $total',
    );
  }
  stdout.writeln('  [units] $total units, table $table, digest $digest');

  // ---- claim, run, post ---------------------------------------------------
  final LocalUnitQueue queue = LocalUnitQueue(
    total: total,
    digest: digest,
    readStatuses: () async {
      final String? raw = await gh(statusListCommand(repo: o.repo, sha: sha));
      if (raw == null) return null;
      try {
        return parseStatusLines(raw);
      } on FormatException catch (e) {
        stderr.writeln('  [units] unreadable statuses: ${e.message}');
        return null;
      }
    },
    queuedOnly: o.assistHosted,
    width: o.assistHosted && o.assistCloud
        ? gateAssistWidth(
            app,
            config: heavyOffloadConfig(Platform.environment, _toolApp),
            heavyDir: heavyStateDir(),
          )
        : kLocalGateUnitConcurrency,
    readPlacement: () async {
      final List<Map<String, dynamic>>? rows = await hostedChecks(o.repo, sha);
      if (rows == null && o.assistHosted) {
        throw StateError('cannot verify hosted queue; no new assistance');
      }
      final List<Map<String, dynamic>> checks =
          rows ?? const <Map<String, dynamic>>[];
      return (
        running: hostedRunningUnits(checks, total),
        queued:
            o.assistHosted &&
                queuedUnitPlan(checks, o.repo, sha, total) == assistPlan
            ? assistCandidates(checks, sha, total)
            : <int>{},
      );
    },
  );
  final List<int> ranHere = <int>[];
  final List<int> greenElsewhere = queue.greenElsewhere;
  final Map<int, String> red = <int, String>{};
  // Units that ran here without a new red but not wholly green (pre-existing
  // reds, suites left to CI): they pass this gate, never written as green.
  final Map<int, GateVerdict> notWhole = <int, GateVerdict>{};

  final File timings = File(tablePath ?? '$app/$kSuiteTimingsPath');
  bool superseded = false;
  Future<void> worker() async {
    bool replaced = false;
    while (!replaced && queue.hasWork) {
      if (head != null && await head.moved()) {
        superseded = true;
        return;
      }
      final claim = await queue.next();
      if (claim == null) return;
      try {
        final int i = claim.index;
        stdout.writeln(
          '  [units] ${unitContext(i, total)}: running ${shards[i].length} suites'
          '${claim.hosted ? ' (the hosted shard is running it too)' : ''}',
        );
        final tag = 'unit-$i-of-$total';
        Future<GateVerdict> run() =>
            runUnit(tag, shards[i], File('${logs.path}/$tag.log'), timings);
        final marker = watchGreen ? kGreenUnitFile : kHostedStartedFile;
        final signal = File('${logs.path}/dist-$tag/$marker');
        final String label =
            '${unitContext(i, total)} (${shards[i].length} suites)';
        Future<GateVerdict> judged() async {
          return o.assistHosted && assistPlan != null
              ? await whileAssisting(
                  signal: signal,
                  started: () => hostedTestsStarted(
                    repo: o.repo,
                    sha: sha,
                    plan: assistPlan,
                    index: i,
                    total: total,
                  ),
                  run: run,
                )
              : watchGreen
              ? await whileAssisting(
                  signal: signal,
                  head: head,
                  started: () => queue.confirmed(i),
                  run: run,
                )
              : await run();
        }

        final ({GateVerdict result, bool replaced}) ran;
        lock.begin(label);
        try {
          ran = o.assistHosted
              ? (result: await judged(), replaced: false)
              : await queue.feeding(
                  File('${logs.path}/dist-$tag/$kHandedOutFile'),
                  judged,
                );
        } finally {
          lock.end(label);
        }
        replaced = ran.replaced;
        final GateVerdict v = ran.result;
        if (watchGreen && head?.superseded == true) {
          superseded = true;
          return;
        }
        if (watchGreen &&
            signal.existsSync() &&
            v.summary.endsWith('NOT RUN - $kGreenUnitReason') &&
            await queue.confirmed(i)) {
          greenElsewhere.add(i);
          stdout.writeln('  [units] $tag: verified elsewhere; no local credit');
          continue;
        }
        if (o.assistHosted &&
            signal.existsSync() &&
            v.summary.endsWith('NOT RUN - $kHostedYieldReason')) {
          stdout.writeln(
            '  [units] $tag: hosted tests started; no local credit',
          );
          continue;
        }
        stdout.writeln('  [units] ${unitContext(i, total)}: $v');
        if (!v.ok) {
          // Never written to the unit's status: the hosted shard may green it.
          red[i] = v.summary;
          continue;
        }
        if (!unitWhollyGreen(v, shards[i])) {
          notWhole[i] = v;
          continue;
        }
        // Green is not enough when a cloud machine says so: nothing may have
        // been left out there that GitHub's own shard runs.
        final CloudCredit cloud = o.assistHosted
            ? _assistCredit(tag, logs, timings)
            : const CloudCredit.none();
        if (cloud.why.isNotEmpty) {
          notWhole[i] = v;
          continue;
        }
        ranHere.add(i);
        // A merge gate's unit was checked as it ran (runSuites).
        final CloudUnproven rested = cloudUnproven(
          Directory('${logs.path}/dist-$tag'),
          skippedByHosted: null,
        );
        if (o.postStatus) {
          await gh(
            unitStatusCommand(
              repo: o.repo,
              sha: sha,
              index: i,
              total: total,
              description: unitDescription(
                digest: digest,
                table: table,
                by: cloud.ran || rested.ran ? 'cloud' : 'local',
                detail: v.summary,
              ),
            ),
          );
        }
      } finally {
        queue.finished();
      }
    }
  }

  await queue.runWorkers(worker);

  if (superseded) {
    return GateVerdict.fail(
      'PR #${o.pr} moved off $sha; stopped claiming units',
    );
  }

  // ---- the verdict: every unit success for one digest --------------------
  final List<CommitStatus> last =
      _readStatuses(o.repo, sha) ?? <CommitStatus>[];
  final String? covering = fullyGreenDigest(last, total: total, prefer: digest);
  // With statuses posted, only what GitHub shows counts (a post that failed
  // is not a green unit); with --no-status, the units run green here count.
  final bool countLocal = !o.postStatus;
  final List<int> missing = <int>[
    for (int i = 0; i < total; i++)
      if (!(countLocal && ranHere.contains(i)) &&
          !notWhole.containsKey(i) &&
          !unitGreen(last, index: i, total: total, digest: digest))
        i,
  ];
  final List<GateRed> preexisting = <GateRed>[
    for (final GateVerdict v in notWhole.values) ...v.reds,
  ];
  ranHere.sort();
  greenElsewhere.sort();
  final String who =
      'ran here: ${ranHere.isEmpty ? '-' : ranHere.join(',')}; '
      'green elsewhere: ${greenElsewhere.isEmpty ? '-' : greenElsewhere.join(',')}';
  if (o.assistHosted) {
    final bool verified =
        ranHere.isEmpty ||
        ranHere.every(
          (int i) => unitGreen(last, index: i, total: total, digest: digest),
        );
    if (!verified || red.isNotEmpty || notWhole.isNotEmpty) {
      return GateVerdict.fail(
        'partial assistance incomplete: verified=$verified, red=${red.keys}, incomplete=${notWhole.keys}; $who',
      );
    }
    return GateVerdict.pass(
      'contributed ${ranHere.length} verified units; $who',
    );
  }
  final List<GateRed> machine = <GateRed>[
    for (final GateRed r in preexisting)
      if (r.kind == GateRedKind.machine) r,
  ];
  if (covering != null) {
    return GateVerdict(
      true,
      '$total/$total units green (digest $covering; $who)',
      reds: machine,
    );
  }
  if (missing.isEmpty) {
    final List<int> pre = notWhole.keys.toList()..sort();
    return GateVerdict(
      true,
      '${total - pre.length}/$total units green, '
      '${pre.isEmpty ? '' : 'unit(s) ${pre.join(',')} without a new red but not wholly green '}'
      '(digest $digest; $who)${machineRedsText(machine)}',
      reds: preexisting,
    );
  }
  return GateVerdict.fail(
    '${total - missing.length}/$total units green (digest $digest; $who); '
    'not green: ${missing.map((int i) => '$i${red[i] == null ? '' : ' (${red[i]})'}').join(', ')}',
  );
}
