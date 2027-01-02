// The scheduler's world as the placement policy sees it (sched_policy.dart).
//
// One resident scheduler (tool/sched.dart, sched_daemon.dart) is the only
// place that decides where heavy work runs: on this machine or on another
// one of the dist workers. Every entry (heavy.dart, dist_test.dart,
// pre_push_check.dart, flutter_test_failures.dart) is a client of it
// (sched_client.dart). Design: docs/specs/2026-11-30-compute-scheduler-redesign.md.
//
// Pure data: no IO, no clocks. The daemon builds a [SchedWorld] from its live
// state; the policy turns it into [SchedPlacement]s; `--replay` builds worlds
// from history and runs the same policy.

import '../test_flow/dist_plan.dart'
    show
        DistPlatform,
        distAnalyzeScopeParent,
        kDistMemHeavySuiteMb,
        kDistTestBatchBaseMb;
import '../test_flow/heavy_budget.dart'
    show
        HeavyCompile,
        HeavyBudgetShare,
        defaultHeavyBudgetMb,
        kHeavyBudgetShare;
import '../test_flow/heavy_history.dart'
    show heavyBookFromPeaks, kHeavyMeasuredMaxSamples;
import '../test_flow/heavy_worktree_key.dart';

/// What a millisecond of run time on this machine costs next to one on a
/// regular remote node ([SchedNode.timePrice]): a batch that may go
/// elsewhere runs here only when this machine finishes it more than twice
/// as fast as the best remote slot would, cold start included. This
/// machine is the one the developer works on and the only node for what
/// cannot leave it (builds, itests), so its time is the dearest
/// -- but it has a price, not a rank: before generation 46 placement
/// compared finish times alone (and this machine, usually the fastest,
/// took most single-unit jobs); a strict "remotes first" order instead
/// sent a 3 s analyze to a cold remote for 23 s and a compile check to a
/// node three times slower while this machine sat idle (review of #5182,
/// decision pr5182b, 2026-12-14).
const double kSchedLocalTimePrice = 2.0;

/// The same for a standby remote ([SchedNode.standby]): between a regular
/// remote and this machine.
const double kSchedStandbyTimePrice = 1.5;

/// The name of this machine's node. Every other node is a dist worker slot
/// group named as in workers.local.json.
const String kSchedLocalNode = 'local';

/// A checkout as the scheduler keeps worktree-exclusive local runs apart:
/// made only from a path, through the one spelling of a checkout's identity
/// (heavy_worktree_key.dart heavyWorktreeKey: absolute, links resolved,
/// `/`, case-folded where the file system is). A raw path string does not
/// type-check where one is wanted, so two spellings of one checkout cannot
/// compare as two (2026-11-30: `D:\...` from heavy.dart and `D:/...` from
/// jobs did, and both wrote one build/). sched_protocol.dart makes it from
/// the wire field `worktreeRoot`; test/tools/sched_protocol_test.dart keeps
/// that the only maker in the daemon.
extension type const SchedWorktree._(String key) {
  SchedWorktree.of(String root) : this._(heavyWorktreeKey(root));

  /// One that another scheduler wrote down ([key], in a grant or slot file). As
  /// it stands: a key is no path (`/d:/a` on Windows), and made one again it
  /// kept the next scheduler from starting there.
  const SchedWorktree.fromKey(String key) : this._(key);
}

/// What a job is. [test] and [itest] split into units that run in batches on
/// any eligible node; the others are a single unit.
///
/// [guest]: a registered operation in another repository (heavy_commands.dart).
enum SchedJobKind { test, itest, analyze, build, native, guest, other }

/// A job's priority class. Placement orders jobs by class first (higher
/// first) and only then by the fairness rules within a class, so a job of a
/// higher class never waits behind one of a lower class for a slot that
/// frees; a running batch is never preempted. A [gate] job also holds this
/// machine's memory for itself the moment memory is what keeps it off here
/// (sched_policy.dart, memory reservation), instead of after
/// kSchedReserveAfter like a [normal] one, and a [normal] job's
/// reservation never holds memory against it.
///
/// [gate] is the merge gate's (tool/local_gate.dart starts every
/// dist_test.dart with [kSchedPriorityEnv]`=gate`; nothing else asks,
/// which test/tools/sched_priority_test.dart keeps so): the check that decides
/// whether develop may move, which every agent waits for. 2026-12-09: a
/// gate run took 80 min of wall time of which its batches ran 33 min; the
/// rest it queued behind ordinary dev-session test / analyze jobs ("7
/// job(s) ahead, about 469 min").
///
/// [urgent] is work that makes everybody faster or unblocks them, before all
/// others within a share of each machine's time (sched_urgent.dart). Nobody asks
/// for it by name: it is what a request that says why it is urgent has
/// ([of]).
enum SchedPriority {
  normal,
  gate,
  urgent;

  /// What the wire and the command line call a class; null for anything else,
  /// [urgent] included, which goes with a reason and not with a name.
  static SchedPriority? parse(String text) {
    for (final SchedPriority p in named) {
      if (p.name == text) return p;
    }
    return null;
  }

  /// What its caller wants is each suite's own result, not whether all pass.
  bool get judgesEverySuite => this == gate;

  static const List<SchedPriority> named = <SchedPriority>[normal, gate];

  /// The class of a request of [asked] that says it is [urgent] because of
  /// that; the gate stays the gate.
  static SchedPriority of(SchedPriority asked, String? urgent) =>
      asked == normal && urgent != null ? SchedPriority.urgent : asked;
}

/// Whether whoever started this run named its class: a merge gate does.
bool schedPriorityStated(Map<String, String> environment) =>
    environment.containsKey(kSchedPriorityEnv);

/// The same spelling must identify a cloud result to the scheduler and to
/// the gate that checks its event log. Only the slot number varies.
enum SchedCloudProvider {
  claude('cloud', since: 58),
  codex('codex', since: 71);

  const SchedCloudProvider(this.prefix, {required this.since});
  final String prefix;

  /// The first scheduler generation (sched_protocol.dart kSchedGeneration)
  /// whose clients can name this provider's nodes and say that a run, one in
  /// a hosted shard's place included, may go to them.
  final int since;

  /// Whose machines this provider's are the reserve of
  /// (sched_cloud_standing.dart schedCloudMayUse); null: of none.
  SchedCloudProvider? get standsInFor => this == codex ? claude : null;

  /// Ends the hello purpose of a client whose jobs may go to it
  /// ([schedPurposeWith]).
  String get purposeSuffix => ' +$prefix';

  String nodeName(int machine) => '$prefix-$machine';

  static final Map<String, SchedCloudProvider> _byPrefix = {
    for (final SchedCloudProvider provider in values) provider.prefix: provider,
  };
  static final RegExp _node = RegExp(r'^(.+)-[1-9]\d*$');

  static final Map<String, SchedCloudProvider?> _byNode =
      <String, SchedCloudProvider?>{};

  static SchedCloudProvider? ofNode(String name) =>
      _byNode.putIfAbsent(name, () => _byPrefix[_node.firstMatch(name)?[1]]);
}

/// Same-generation assisted test clients identify themselves at hello.
/// Cross-generation delegates retain their existing normal scheduling.
const String kSchedAssistPurpose = 'dist_assist';

/// Ends the hello purpose of a client whose jobs may go to a cloud machine
/// ([SchedNode.cloud]). A cloud session is not allowed to say what CI goes
/// by; this machine's tool/local_gate.dart does, with its owner's sign-in. It
/// sets [kSchedNoCloudEnv] for everything it runs, but for what it checks
/// before believing it (test_flow/cloud_credit.dart), unless the owner turned
/// that off (SchedCloudConfig.countForCi): the unit shards it runs in place
/// of queued hosted ones ([kSchedAssistPurpose], [kSchedAssistCloudEnv]), and
/// the merge gate's own tests and analyze, of which anything but a proven
/// green runs again without a cloud machine. A client that says nothing -- an
/// older checkout's gate -- gets no cloud machine.
const String kSchedCloudPurposeSuffix = ' +cloud';
const String kSchedNoCloudEnv = 'FUSHI_SCHED_NO_CLOUD';
const String kSchedAssistCloudEnv = 'FUSHI_SCHED_ASSIST_CLOUD';

/// A pre-Codex gate verifies only cloud-N. Preserve its +cloud as Claude
/// alone, even when that gate talks to a new daemon via a shared scheduler.
/// An older dist_test ignores the new variable and can only request Claude.
const String kSchedGateCodexEnv = 'FUSHI_SCHED_GATE_CODEX';

String schedPurpose(String purpose, Map<String, String> environment) {
  final bool assist = purpose == kSchedAssistPurpose;
  final bool claude = assist
      ? environment[kSchedAssistCloudEnv] == '1'
      : (environment[kSchedNoCloudEnv] ?? '').isEmpty;
  final bool codex =
      environment[kSchedGateCodexEnv] == purpose ||
      (!assist &&
          !environment.containsKey(kSchedPriorityEnv) &&
          !environment.containsKey(kSchedNoCloudEnv) &&
          !environment.containsKey(kSchedGateCodexEnv));
  return schedPurposeWith(purpose, <SchedCloudProvider>{
    if (claude) SchedCloudProvider.claude,
    if (codex) SchedCloudProvider.codex,
  });
}

/// The one spelling of a hello purpose whose jobs may go to [providers]'
/// machines, read back by [schedPurposeParts]. Claude's word comes last: a
/// daemon that knows no other looks for it at the end
/// ([kSchedCloudPurposeSuffix]).
String schedPurposeWith(String base, Set<SchedCloudProvider> providers) =>
    <String>[
      base,
      for (final SchedCloudProvider p in SchedCloudProvider.values.reversed)
        if (providers.contains(p)) p.purposeSuffix,
    ].join();

/// What a client is ([base]) and the cloud machines its jobs may go to.
({String base, Set<SchedCloudProvider> providers}) schedPurposeParts(
  String purpose,
) {
  String base = purpose;
  final Set<SchedCloudProvider> providers = <SchedCloudProvider>{};
  for (final SchedCloudProvider p in SchedCloudProvider.values) {
    if (!base.endsWith(p.purposeSuffix)) continue;
    base = base.substring(0, base.length - p.purposeSuffix.length);
    providers.add(p);
  }
  return (base: base, providers: providers);
}

Set<SchedCloudProvider> schedCloudProviders(String purpose) =>
    schedPurposeParts(purpose).providers;

/// Whether a session of hello [purpose] runs a unit in a hosted shard's
/// place, with or without the cloud machines.
bool schedAssists(String purpose) =>
    schedPurposeParts(purpose).base == kSchedAssistPurpose;

/// Suites of the app that come out differently on a cloud machine because of
/// the machine, not the code, and what about it: they run elsewhere, so that
/// one of them does not spoil the unit it is in. When a unit is left to GitHub
/// over a suite like these (local_gate.dart prints which), it belongs here.
/// Measured 2026-12-23 (docs/agent/cloud-units.md).
const Map<String, String> kSchedCloudUnfit = <String, String>{
  'test/build/baked_secret_files_untracked_guard_test.dart':
      'its git (2.43) fetches no missing object from file://',
  'test/media/source_library/webdav_source_file_system_test.dart': 'no IPv6',
  'test/media/video/picked_video_copy_adoption_test.dart': 'runs as root',
  'test/media/video/video_cover_extractor_test.dart':
      'its ffmpeg (6.1) reads no cover attached to an mkv',
  'test/reader/custom_font_weight_css_test.dart':
      'its Chrome shows a lower page than the window asked for',
  'test/reader/paginated_page_first_fixed_point_test.dart':
      'its Chrome shows a lower page than the window asked for',
  'test/tools/dist_shim_test.dart': 'ends processes as root in a container',
  'test/tools/dist_shim_update_install_test.dart':
      'ends processes as root in a container',
  'test/tools/dist_shim_update_test.dart':
      'ends processes as root in a container',
  'test/utils/net/android_system_proxy_test.dart': 'a proxy is configured',
  'test/utils/net/app_proxy_local_bypass_test.dart': 'a proxy is configured',
};

/// With less than this left to run (at this machine's speed), a job that a
/// cloud machine could take may still run here: a quick targeted test is not
/// worth the way there. Anything longer leaves this machine alone while one
/// is up (sched_policy.dart _sparedBar).
const int kSchedCloudSpareMs = 20000;

/// With at least this left to run, a job of tests that a cloud machine could
/// take waits for one that is coming ([SchedNode.coming]) instead of starting
/// here: one is there about 3 and ready about 5 minutes after it was asked
/// for (measured 2026-12-24). An analyze of whole directories of the app
/// ([SchedJob.analyzesTrees]) always does: the app's took the owner's machine
/// 24 to 29 minutes, its `lib` a cloud machine 6.
const int kSchedCloudWaitMs = 300000;

/// Why no cloud machine takes an analyze of the whole app at once: killed at
/// 13357 MB there (2026-12-24), 10 to 17 GB elsewhere. Its parts fit
/// ([kSchedCloudAnalyzeMb]).
const String kSchedCloudWholeAnalyze =
    'an analyze of the whole app takes more memory than it has; its parts fit';

/// What an analyze of a part of the app is estimated to take on a cloud
/// machine before one has measured it: its `lib` peaked at 11462 and
/// its `test` at 11290 MB there (2026-12-24), and some room. The room of the
/// last probe, all of a 16 GB machine, would be asked for otherwise, and a
/// few MB less free than at the probe turned it away.
const int kSchedCloudAnalyzeMb = 12800;

/// Share measurements among transient slots of the same provider. Different
/// cloud images can have different limits and preparation costs.
String schedMeasuredAs(String name) =>
    SchedCloudProvider.ofNode(name)?.prefix ?? name;

/// Assistance may use spare capacity but never outrank foreground work.
/// [quick]: a small job of somebody writing code (sched_quick.dart), before
/// everything but urgent work for as long as its share lasts
/// (sched_policy.dart _JobState.rank). An urgent job that owes the others
/// ([urgentSpent]) lets everybody else go first, which is what bounds it: in
/// the fair order of the ordinary ones a stream of short urgent jobs would
/// still go before every longer one. It goes first again once they had as much.
int schedServiceRank(
  SchedPriority priority,
  bool assist, {
  bool quick = false,
  bool urgentSpent = false,
}) => assist
    ? -2
    : switch (priority) {
        SchedPriority.urgent when !urgentSpent => 4,
        SchedPriority.urgent => quick ? 3 : -1,
        SchedPriority.gate => 2,
        SchedPriority.normal => quick ? 3 : 0,
      };

/// The environment variable a dist_test.dart client takes its
/// [SchedPriority] from when no `--priority=` is given.
///
/// An environment variable and not only the flag because the merge gate
/// runs the merge base's own dist_test.dart too, which may predate any
/// option the head added: 2026-12-09 every base run of a gate exited 64 on
/// `--priority=gate` (a base without the option), so no red had a baseline
/// and 2300 old reds counted as new. A variable an older client does not
/// know it ignores (its job queues as normal) instead of refusing the run.
const String kSchedPriorityEnv = 'FUSHI_SCHED_PRIORITY';

/// The environment variable that lowers a whole tool/local_gate.dart run to
/// [SchedPriority.normal]: set to `normal` by the scheduler's automatic gate
/// claim of an ordinary pull request (sched_auto_gate.dart), which must not
/// push ahead of the dev sessions' jobs. Anything else, or nothing -- every
/// run a person or a merge task starts, and the automatic claim of an
/// `integ/*` pull request -- is [SchedPriority.gate].
///
/// A variable, not a flag, for the reason [kSchedPriorityEnv] is one: the
/// daemon starts the gate of the checkout it is configured with, whose
/// local_gate.dart may predate a flag and would refuse the run (exit 64);
/// one that predates the variable runs at gate priority, as it always did.
/// It can only lower: no value of it asks for more than a gate run has.
const String kLocalGatePriorityEnv = 'FUSHI_LOCAL_GATE_PRIORITY';

/// The priority of a local_gate.dart run started in [env]
/// ([kLocalGatePriorityEnv]).
SchedPriority localGatePriority(Map<String, String> env) =>
    env[kLocalGatePriorityEnv] == SchedPriority.normal.name
    ? SchedPriority.normal
    : SchedPriority.gate;

/// How a slot is named in every log line, note and status: the node and
/// the slot counted from 1 (`self-linux#1`), the way a worker numbers its
/// checkouts (`work`, `work-2`; the shim's `lock 1 ...`). Slots are 0-based
/// everywhere in code; this is the one place they are shown.
/// (2026-12-04, review of #4869: the daemon wrote `self-linux#0`, the
/// remote node's messages inside the same line `self-linux#1`, for one
/// slot.)
String schedSlotLabel(String node, int slot) => '$node${schedSlotMark(slot)}';

/// [slot] alone as [schedSlotLabel] shows it (`#1`).
String schedSlotMark(int slot) => '#${slot + 1}';

/// One machine. A remote node with `slots: 2` in workers.local.json is ONE
/// node with [slots] = 2, not two nodes.
class SchedNode {
  const SchedNode({
    required this.name,
    required this.platform,
    required this.capabilities,
    required this.slots,
    this.lightSlots = 0,
    this.memBudgetMb,
    this.memRoomMb,
    this.speed = 1.0,
    this.overheadMs,
    this.prepareMs,
    this.freshPrepareMs,
    this.healthy = true,
    this.unhealthyWhy,
    this.flutterVersion,
    this.cannotPrepare = const <String>{},
    this.warm = const <int, String>{},
    this.foreignBookedMb = 0,
    this.cpuMilli,
    this.cpuOthersMilli = 0,
    this.foreignSlots = 0,
    this.foreignLanes = const <int>{},
    this.foreignWorktrees = const <SchedWorktree>{},
    this.lockedWorktrees = const <SchedWorktree>{},
    this.compileThreads,
    this.compileOthers = 0,
    this.busySlots = const <int>{},
    this.measuredMb = const <String, int>{},
    this.trialOnly = false,
    this.standby = false,
    this.ownPlatformOnly = false,
    this.cloud = false,
    this.coming = false,
    this.sparing = false,
    this.askable,
    this.reserveWhy,
    this.guestMost,
    this.guestProbePending = false,
    this.guestWarm = const <String>{},
    this.arrivingMs,
    this.foreseen = false,
    this.loadMs,
    this.attended = true,
  });

  /// This machine as it will be: asked for, and there in [ms].
  SchedNode expectedIn(int ms) => _as(arrivingMs: ms, coming: true);

  /// This machine once it is there ([arrivingMs]). What it can do is not known
  /// before it says so: [foreseen]. A newly arrived machine starts cold, with
  /// none of an earlier boot's warm checkouts or guest caches.
  SchedNode get arrived => _as(
    healthy: true,
    coming: false,
    foreseen: true,
    warm: const <int, String>{},
    guestWarm: const <String>{},
  );

  /// This machine as it was before anybody asked for it.
  SchedNode get unasked => _as(coming: false);

  SchedNode _as({
    int? arrivingMs,
    bool? healthy,
    bool? coming,
    bool foreseen = false,
    Map<int, String>? warm,
    Set<String>? guestWarm,
  }) => SchedNode(
    name: name,
    platform: platform,
    capabilities: capabilities,
    slots: slots,
    lightSlots: lightSlots,
    memBudgetMb: memBudgetMb,
    memRoomMb: memRoomMb,
    speed: speed,
    overheadMs: overheadMs,
    prepareMs: prepareMs,
    freshPrepareMs: freshPrepareMs,
    healthy: healthy ?? this.healthy,
    unhealthyWhy: unhealthyWhy,
    flutterVersion: flutterVersion,
    cannotPrepare: cannotPrepare,
    warm: warm ?? this.warm,
    foreignBookedMb: foreignBookedMb,
    cpuMilli: cpuMilli,
    cpuOthersMilli: cpuOthersMilli,
    foreignSlots: foreignSlots,
    foreignLanes: foreignLanes,
    foreignWorktrees: foreignWorktrees,
    lockedWorktrees: lockedWorktrees,
    busySlots: busySlots,
    measuredMb: measuredMb,
    trialOnly: trialOnly,
    standby: standby,
    ownPlatformOnly: ownPlatformOnly,
    cloud: cloud,
    coming: coming ?? this.coming,
    sparing: sparing,
    askable: askable,
    reserveWhy: reserveWhy,
    guestMost: guestMost,
    guestProbePending: guestProbePending,
    guestWarm: guestWarm ?? this.guestWarm,
    arrivingMs: arrivingMs,
    foreseen: foreseen,
    loadMs: loadMs,
    attended: attended,
  );

  final String name;

  /// How many [SchedJobKind.guest] runs may have a regular slot here at once
  /// (heavy_budget.dart heavyGuestMost); null: as many as there are slots.
  final int? guestMost;

  /// No worker has arrived yet. It can be asked to probe its tools, but no
  /// source may be sent until this very machine reports them.
  final bool guestProbePending;

  /// The prepare keys of the guest jobs that ran here to an end: the machine
  /// has their dependencies compiled.
  final Set<String> guestWarm;

  /// A cloud machine (sched_remote_cloud.dart): takes only jobs that say so
  /// ([SchedJob.cloudOk]).
  final bool cloud;

  /// A [cloud] machine that is not there yet, was asked for and should be in
  /// a few minutes (sched_remote_cloud.dart SchedWakeable.coming): long work waits for it
  /// instead of starting here (sched_policy.dart _sparedBar).
  final bool coming;

  /// A machine that is not there yet, was asked for and should be in so long.
  /// The one word on it for everything that looks ahead: how long a job waits
  /// (sched_policy.dart schedEta) and whether one more is asked for
  /// (schedWorthAsking) must not differ on it (BUG-6921).
  final int? arrivingMs;

  /// Not seen yet but taken to have arrived ([arrived]), by a look ahead.
  final bool foreseen;

  /// A [cloud] machine that is asked for only when the work is worth it, even
  /// the first (sched_remote_cloud.dart SchedWakeable.sparing).
  final bool sparing;

  /// Whether an absent [cloud] machine can still be asked for in this
  /// round. A machine resting after a failed ask is no alternative to a
  /// reserve for a unit that only these two could run. Null in a snapshot
  /// without live wake information: follow [reserveWhy].
  final bool? askable;

  /// A [cloud] machine that is a reserve not needed now
  /// ([SchedCloudProvider.standsInFor]), and why: it takes only jobs that may
  /// not go to the machines it is the reserve of, unit by unit.
  final String? reserveWhy;
  bool get local => name == kSchedLocalNode;

  /// This machine is somebody's to work on: what can run elsewhere is kept off
  /// it, by its price ([timePrice]) and while a cloud machine is there or
  /// coming (sched_policy.dart _sparedBar). Not so one made for a session
  /// (test_flow/session_machine.dart): nobody sits at it, and it is a machine
  /// like the others. 2026-12-31 one of 4 cores stood idle for 1258 of the 1449
  /// seconds in which two cloud machines did 512 files, and for 746 of 1102 in a
  /// round of 1011, spared for nobody.
  final bool attended;

  /// A remote node its owner keeps in reserve (workers.local.json
  /// `standby`): its time costs more than a regular remote's ([timePrice]).
  final bool standby;

  /// A remote node whose owner lets it take only the units pinned to its
  /// platform and no other (worker_shim limits `OWN_PLATFORM_ONLY`): what
  /// any other machine can run stays off it (sched_policy.dart
  /// _unitNeedsBar).
  final bool ownPlatformOnly;

  /// What a millisecond of a batch's run here costs, in milliseconds on a
  /// regular remote node: [kSchedLocalTimePrice] for this machine when
  /// somebody works on it ([attended]),
  /// [kSchedStandbyTimePrice] for a [standby] remote, 1 for the rest. The
  /// one number by which placement prefers one class of node to another
  /// (sched_policy.dart _cost): every choice between slots compares
  /// estimated run times at these prices, so a dearer node takes a batch
  /// exactly when it is faster by more than its price.
  double get timePrice => local && attended
      ? kSchedLocalTimePrice
      : (standby ? kSchedStandbyTimePrice : 1.0);
  final DistPlatform platform;
  final Set<String> capabilities;

  /// Concurrent heavy tasks (tests, builds, other; analyze on remote nodes).
  final int slots;

  /// Extra lanes only analyze tasks use (this machine: kLightSlotCount); an
  /// analyze task prefers a light lane and falls back to a regular slot.
  final int lightSlots;

  /// Memory all running tasks together may book: defaultHeavyBudgetMb of
  /// the node's RAM (this machine: FUSHI_HEAVY_BUDGET_MB or its own RAM; a
  /// remote node: [schedRemoteLimitMb] of the RAM its probe reported,
  /// SchedProbe.memTotalMb -- its share, never more than its worker could
  /// ever admit). Null = RAM unknown (a shim older than `mem_total_mb`):
  /// slots only. It is also the node's limit: a job one batch of which
  /// books more here (SchedJob.memMbOn) cannot run on it at all
  /// (sched_policy.dart _memoryLimitBar).
  /// 2026-12-02: remote nodes had no budget, so self-linux (16 GB, no swap,
  /// slots 2) ran a full analyze next to a test batch and the kernel's OOM
  /// killer took the analysis server (flutter analyze exit 247 = -9).
  final int? memBudgetMb;

  /// A remote node only: what its worker's admission could grant now with
  /// no fushi work on the machine ([schedRemoteRoomMb] of the
  /// `mem_idle_mb` its last probe reported), never more than
  /// [memBudgetMb]; null when not known (a shim, older worker files, no
  /// fresh probe). The admission's own reading of the machine, so a batch
  /// asked for no more than it is admitted on the machine idle -- where
  /// [memBudgetMb], from the RAM alone, may say more than the admission
  /// ever grants (2026-12-08: self-mac's limit 13056 MB, 11.5 GB available
  /// idle; an unmeasured analyze asked for the limit and was refused every
  /// time, BUG-5969). It moves with what the owner's other programs take,
  /// so it is never a reason a job cannot run there ([memBudgetMb] is):
  /// what an unmeasured job books there is held to it ([schedBookMbOn]),
  /// what a batch is estimated to take is held to it (sched_daemon
  /// _remoteMemory), and a job whose smallest batch needs more waits for
  /// the node as unavailable (sched_daemon _jobView, SchedJob.memShortWhy).
  final int? memRoomMb;

  /// [memBudgetMb] held to [memRoomMb]: what an estimate there may say.
  int? get memRoomOrBudgetMb {
    final int? budget = memBudgetMb;
    final int? room = memRoomMb;
    if (room == null) return budget;
    return budget == null || room < budget ? room : budget;
  }

  /// This machine's compiler threads (sched_compile.dart SchedCompilePool);
  /// null: not counted (a remote node has one job a slot). [compileOthers] of
  /// them are neither free nor a running compile's own
  /// ([SchedRunning.threads]): lent out, or another scheduler's.
  final int? compileThreads;
  final int compileOthers;

  /// Wall ms per weight ms (DistSpeed.factor); lower is faster.
  final double speed;

  /// What every test batch here takes besides its tests, measured
  /// (sched_stats.dart schedOverheadMs): the way there and back, starting and
  /// ending the process. Null: not measured yet.
  final int? overheadMs;

  /// How long a test batch here is at it before its first test, measured
  /// (sched_stats.dart schedFirstTestMs), without [overheadMs]: compiling and
  /// loading. No part of [speed]: a new machine has to do it just the same.
  /// Null: not measured yet.
  final int? loadMs;

  /// What getting a slot here ready for a job took, measured (sched_stats.dart
  /// schedOverheadMs over the journal's `prepareMs`): from another commit, and
  /// from nothing ([freshPrepareMs]: a cloud machine just started installs its
  /// packages and builds the native libraries). Null: not measured yet.
  final int? prepareMs;
  final int? freshPrepareMs;

  /// False: no new task goes here ([unhealthyWhy] says why: unreachable,
  /// paused, low disk, wrong Flutter, worker setup too old).
  final bool healthy;
  final String? unhealthyWhy;

  /// The Flutter version the node runs; a job pinned to another version
  /// (fushi/.fvmrc of its snapshot) does not go here. Null = unknown (not
  /// probed yet): treated as unhealthy for remote nodes.
  final String? flutterVersion;

  /// Prepare keys (snapshot tree identity, see [SchedJob.prepareKey]) this
  /// node failed to prepare recently (e.g. pub get could not reach github):
  /// jobs with such a key do not go here until the daemon forgets it.
  final Set<String> cannotPrepare;

  /// Slot index -> snapshot commit already checked out and prepared there.
  final Map<int, String> warm;

  /// Only this machine, during the transition: memory and regular slots held
  /// by tools outside the scheduler (older checkouts' heavy.dart file locks,
  /// a retiring daemon). They count against [memBudgetMb] and [slots].
  final int foreignBookedMb;
  final int foreignSlots;

  /// Light lanes (kLightSlotBase + i) someone else holds (transition layer):
  /// taken for analyze like [foreignSlots] are for the rest.
  final Set<int> foreignLanes;

  /// Its processors, in thousandths of a core; null: work is not booked against
  /// them there.
  final int? cpuMilli;

  /// How much of [cpuMilli] is busy beyond what the work of this scheduler
  /// there has booked: programs that are no scheduled run, other schedulers'
  /// work, and runs that take more than they booked.
  final int cpuOthersMilli;

  /// Worktrees held exclusively by local tasks of other schedulers (from
  /// grant / slot records): no worktree-exclusive run on the same checkout
  /// overlaps across generations.
  final Set<SchedWorktree> foreignWorktrees;

  /// Worktrees whose lock somebody has who has no slot for it: not to be had by
  /// a run that takes that lock ([SchedJob.locksWorktree]) before it is free.
  final Set<SchedWorktree> lockedWorktrees;

  /// The worktrees that nobody of this scheduler has and [job] cannot have.
  Set<SchedWorktree> worktreesTakenFor(SchedJob job) => job.locksWorktree
      ? <SchedWorktree>{...foreignWorktrees, ...lockedWorktrees}
      : foreignWorktrees;

  /// Remote slots that answered busy (someone else's run holds the slot's
  /// lock) and are not asked again yet. Taken, and for a time nobody here
  /// knows: unlike this scheduler's own running tasks they have no expected
  /// end, so no decision may count on them freeing (hold-back, the earliest
  /// finish, speculation, the ETA). 2026-11-30: they were fed to the policy
  /// as running tasks ending when the backoff did, so a single-unit job kept
  /// holding back from a free local slot for a "soon free" remote slot that
  /// stayed busy, for six minutes.
  final Set<int> busySlots;

  /// Per memory key ([schedMemKey]: the kind, and the scope of an analyze),
  /// what one batch needs here (this machine too, since BUG-5976) by its measured peaks
  /// (sched_stats.dart schedMeasuredBookMb) -- or more, when a batch of it
  /// was ended past this node's limit (sched_daemon.dart _measuredOn). A
  /// key without such a measurement is not in the map ([schedBookMbOn]).
  final Map<String, int> measuredMb;

  /// A remote node coming out of quarantine (sched_remote_nodes.dart
  /// SchedQuarantineState.trialOpen): healthy, but its next batch is a
  /// single unit, so a node that still fails holds one unit, not a batch
  /// cut for a working node (BUG-5975: wight-win took batches of up to 120
  /// suites and failed every one).
  final bool trialOnly;
}

/// One unit of work: a test suite (path relative to the package), an itest
/// file, or the whole of a single-unit job (analyze / build / other: path is
/// a label).
class SchedUnit {
  const SchedUnit({
    required this.id,
    required this.path,
    required this.weightMs,
    this.platforms,
    this.capabilities = const <String>{},
    this.memHeavy = false,
    this.guessed = false,
    this.spawns = false,
    this.confirms = false,
  });

  /// Unique within its job.
  final int id;
  final String path;

  /// Estimated wall time on a speed-1.0 node (suite_timings.json weight, or
  /// the median of the kind for single-unit jobs).
  final int weightMs;

  /// Null: any platform.
  final Set<DistPlatform>? platforms;
  final Set<String> capabilities;

  /// Its tester alone takes dist_plan.dart kDistMemHeavySuiteMb
  /// (DistUnit.memHeavy): a batch holds no more of them than its ceiling
  /// does (sched_policy.dart schedMemHeavyMost).
  final bool memHeavy;

  /// [weightMs] is no measurement of this unit (dist_plan.dart
  /// DistUnit.guessed): good enough to plan with, not to time a node by
  /// (sched_work.dart schedSpeedWeightMs).
  final bool guessed;

  /// Its tests start processes (sched_dist_job.dart distSuiteSpawns): the
  /// class a node can be bad at on its own (sched_node_wary.dart).
  final bool spawns;

  /// It only tells more about a verdict there is already: the re-run of a red
  /// suite on another machine (sched_dist_job.dart). Worth a turn in the queue
  /// of a machine that has one, not a wait for one that is off
  /// (sched_daemon.dart _checkPlaceable).
  final bool confirms;

  /// Only some nodes can take it (dist_plan DistUnit.pinned): batched first.
  bool get pinned => platforms != null || capabilities.isNotEmpty;
}

/// What memory of a [kind] job is measured and booked under: the kind, or
/// for a job of one [scope] (an analyze's: what it analyzes,
/// test_flow/heavy_analyze_split.dart heavyAnalyzeScope) that kind and
/// scope. 2026-12-02: the parts of a split whole-app analyze measured and
/// booked as "analyze" took the whole run's 16 GB each, and their small
/// peaks would have pulled the whole run's booking down.
String schedMemKey(SchedJobKind kind, String? scope) =>
    scope == null ? kind.name : '${kind.name}:$scope';

/// Whether batches under memory key [key] ([schedMemKey]) are all of one
/// shape, so that one ended at a node's ceiling says what every next one
/// needs there (sched_daemon.dart _pastCap: a hard floor, and past the
/// node's budget "cannot run there"): an analyze of one scope, a build. Not
/// a test (nor an itest): its batches are cut from a queue to the node's slots and
/// concurrency, one fat batch is no measure of the others, and its key
/// carries only the shape the client knows (heavy_budget.dart
/// testMemScope) -- its over-the-ceiling end counts as one more peak
/// sample of that key, and the batch goes elsewhere (review of #4794: one
/// fat batch barred every test from a 16 GB node for 14 days).
bool schedMemKeyFixedShape(String key) => !<String>{
  SchedJobKind.test.name,
  SchedJobKind.itest.name,
}.contains(key.split(':').first);

/// The memory keys a job of [kind] and [scope] books by, its own first and
/// then each enclosing one ([schedMemKey]; dist_plan.dart
/// distAnalyzeScopeParent): a part of a split analyze, then its whole
/// package, then the kind. A key not measured on a node books the first
/// measured one after it there, its prior ([schedBookMbOn]).
List<String> schedMemKeyChain(SchedJobKind kind, String? scope) => <String>[
  for (String? s = scope; s != null; s = distAnalyzeScopeParent(s))
    schedMemKey(kind, s),
  kind.name,
];

/// The first of [keys] ([schedMemKeyChain]) that [measuredMb] holds a
/// measurement for: the job's own, else its prior; null when none.
int? schedMeasuredOrPrior(Map<String, int> measuredMb, List<String> keys) {
  for (final String k in keys) {
    final int? mb = measuredMb[k];
    if (mb != null) return mb;
  }
  return null;
}

/// What one batch of a job books on [node]: what it was measured to need
/// there, else its prior held to the node's budget.
///
/// Measured: this machine -- the client's booking [memMb] when the client
/// says it is authoritative ([memMeasured]: a measurement of runs here,
/// heavy_history heavyMeasuredBookMb / heavyPastCapMb, or an explicit
/// `heavy.dart --cap-mb`, BUG-6156), else what this scheduler's
/// batches of the job's memory key took here ([SchedNode.measuredMb] of
/// this machine, the same rule as another's: BUG-5976, dist_test sent the
/// test ceiling for every batch and they booked 12288 MB at a median peak
/// of 1-5 GB); another machine -- what batches of
/// the job's own memory key, the first of [keys] ([schedMemKeyChain]),
/// measured there ([SchedNode.measuredMb]: p95 + 10% of the peaks its
/// worker reported, heavy_history heavyBookFromPeaks, or more once one was
/// ended past the node's ceiling). A measurement past the node's budget
/// means the job cannot run there (sched_policy.dart _memoryLimitBar).
///
/// Not measured, the prior: this machine -- the client's booking (its own
/// prior: the enclosing scope's measurement here, else the kind's fixed
/// booking); another machine -- what the first enclosing key measured there
/// (a part of a split analyze: the whole package's runs), else the kind's
/// ceiling [capMb] (the client's number says nothing about another OS:
/// 2026-12-02 a full analyze booked at the Windows desktop's 8 GB was
/// OOM-killed on self-linux in 36 of 64 runs). A prior is held to the
/// node's budget, so an unmeasured job can always try a node: it then runs
/// there alone, under a ceiling of that budget (schedRemoteCapMb; this
/// machine: its Job), and what it peaks at is its measurement from then on.
/// 2026-12-02: booked at the 16 GB ceiling, a build that only the 12-13 GB
/// workers could take could never run anywhere and so was never measured.
int schedBookMbOn(
  List<String> keys, {
  required int memMb,
  required bool memMeasured,
  required int capMb,
  required SchedNode node,
}) {
  final int? measured = node.local
      ? (memMeasured ? memMb : node.measuredMb[keys.first])
      : node.measuredMb[keys.first];
  if (measured != null) return measured;
  final int prior = node.local
      ? memMb
      : schedMeasuredOrPrior(node.measuredMb, keys.skip(1).toList()) ?? capMb;
  final int? budget = node.memRoomOrBudgetMb;
  return budget != null && budget < prior ? budget : prior;
}

/// What a batch taking [mb] ([SchedJob.memMbOn]) books against [node]'s
/// budget: [mb], held to the node's room ([SchedNode.memRoomMb]) when that
/// is known and above 0. The room is all a remote node's worker could
/// grant with no fushi work there, which is also the budget there
/// ([SchedNode.memRoomOrBudgetMb]); a booking past it would not fit even
/// with nothing booked, so the job would wait for memory that never frees.
/// Whether a batch of the job fits the room at all is judged elsewhere, by
/// what its worker is asked for (the batch's size class, sched_daemon
/// _remoteMemory / _roomOf): no fit makes the node unavailable to the job,
/// a wait bounded by kSchedStalledFor. A room of 0 admits nothing and is
/// that judgment's to say, not a 0 MB booking's. This machine has no room:
/// [mb] as is.
///
/// BUG-6031 (2026-12-10): self-mac's room was 9444 MB and the `test` key
/// measured 9984 MB over batches of every size; a 1-suite batch of 3
/// Mac-only suites needed less than the room, so the node was available,
/// yet booked at the key's 9984 MB it never fit "0/9444 MB booked" and a
/// local_gate waited over an hour on it -- a wait for memory, which no
/// stall clock bounds because other work there is expected to end.
int schedRoomBookMb(int mb, SchedNode node) {
  final int? room = node.memRoomMb;
  return room != null && room > 0 && room < mb ? room : mb;
}

/// The ceiling a remote worker holds one batch to (DIST_MEM_CAP_MB,
/// worker_proc.sh wp_mem_watch): the kind's ceiling [capMb], and never more
/// than the node's limit -- its budget, [schedRemoteLimitMb] of its RAM, the
/// same number that decides whether the job may go there at all -- so a
/// runaway is ended and reported (and its peak books the kind past the
/// limit there from then on) instead of taken by the kernel's OOM killer
/// with whatever else runs there. [memTotalMb] null (RAM unknown): [capMb].
/// [share]: the node's `memBudgetShare` (DistWorkerConfig.memBudgetShare).
///
/// [pastCapMb]: the most a batch of the job's memory key reached when it
/// was ended at its ceiling there (sched_daemon _pastCap). At or past the
/// kind's ceiling the key needs more than the kind is given, so a batch is
/// held to the node's whole limit instead -- it finishes and its peak is a
/// measurement -- rather than being ended at the same ceiling run after
/// run (2026-12-02: a part of a split analyze met the 16 GB ceiling; a
/// node with more to give would have ended it there forever). Past the
/// limit itself the key cannot run there at all (_memoryLimitBar).
int schedRemoteCapMb(
  int capMb,
  int? memTotalMb, {
  HeavyBudgetShare share = kHeavyBudgetShare,
  int? pastCapMb,
  bool dedicatedMemory = false,
}) {
  if (memTotalMb == null) return capMb;
  final int limit = schedRemoteLimitMb(
    memTotalMb,
    share: share,
    dedicatedMemory: dedicatedMemory,
  );
  if (pastCapMb != null && pastCapMb >= capMb) return limit;
  return capMb < limit ? capMb : limit;
}

/// What a remote machine keeps free for its system (DIST_MEM_FLOOR_MB): an
/// eighth of its RAM on shared machines, a sixteenth when explicitly
/// dedicated. Always leave at least 1 GiB, including on unknown machines.
/// Use this for both placement and live admission, independently of the
/// configured aggregate budget and of the measured demand of each task.
int schedRemoteReserveMb(int? memTotalMb, {bool dedicatedMemory = false}) {
  final int reserve = (memTotalMb ?? 0) ~/ (dedicatedMemory ? 16 : 8);
  return reserve < 1024 ? 1024 : reserve;
}

/// A remote node's limit and budget (SchedNode.memBudgetMb, sched_daemon
/// _RemoteNode.memBudgetMb): [share] of its RAM (defaultHeavyBudgetMb,
/// DistWorkerConfig.memBudgetShare), and never more than the RAM less what
/// the machine keeps free ([schedRemoteReserveMb]) -- the most its worker
/// could ever admit (worker_proc.sh wp_mem_admit: available - held - floor
/// >= need, and available is at most the RAM). The one structural judgment
/// by memory of a remote node: a batch booked past it cannot run there at
/// all (sched_policy.dart _memoryLimitBar, a "cannot"), and what the worker
/// is asked for is held to it ([schedRemoteCapMb] -> [schedRemoteNeedMb]),
/// so whatever its worker says when it turns a batch down for memory
/// (mem-short) is about what else holds the machine's memory now, never
/// that the batch could not fit there: the scheduler treats it as the node
/// being unavailable for a backoff, bounded by kSchedStalledFor, and never
/// as a reason the job cannot run there. 2026-12-02: a share near the whole
/// RAM ("1/1") gave budgets the worker could never admit, and a mem-short
/// answer was then taken for "cannot run there" -- for a passing shortage
/// too (another run holding the memory), ending suites that could have
/// run a few minutes later.
int schedRemoteLimitMb(
  int memTotalMb, {
  HeavyBudgetShare share = kHeavyBudgetShare,
  bool dedicatedMemory = false,
}) {
  final int budget = defaultHeavyBudgetMb(memTotalMb, share: share);
  final int admissible =
      memTotalMb -
      schedRemoteReserveMb(memTotalMb, dedicatedMemory: dedicatedMemory);
  return budget < admissible ? budget : admissible;
}

/// A remote node's room: what its worker's admission (worker_proc.sh
/// wp_mem_admit: available - held - floor >= need) could grant with no
/// fushi work on the machine -- [idleMb], what the node reported it would
/// have available so (`mem_idle_mb`, wp_mem_idle_mb), less what it keeps
/// free ([schedRemoteReserveMb]) -- held to its limit [limitMb]
/// ([schedRemoteLimitMb]) and to 0. The admission's own measure of the
/// machine, so a batch estimated within it is admitted once the machine has
/// no other fushi work; SchedNode.memRoomMb says how the scheduler uses it.
int schedRemoteRoomMb(
  int idleMb, {
  required int? memTotalMb,
  required int limitMb,
  bool dedicatedMemory = false,
}) {
  final int room =
      idleMb -
      schedRemoteReserveMb(memTotalMb, dedicatedMemory: dedicatedMemory);
  if (room < 0) return 0;
  return room < limitMb ? room : limitMb;
}

/// What one batch is estimated to take on a remote node, for its worker's
/// admission (DIST_MEM_NEED_MB, worker_proc.sh wp_mem_admit): what batches
/// of the kind measured there ([measuredMb]), else the client's own booking
/// [memMb], held to the ceiling [capMb]. Unlike the booking
/// ([schedBookMbOn]) not the ceiling for an unmeasured kind: the worker
/// checks the estimate against what the machine really has, and its sampler
/// ends a batch that outgrows it once the machine runs short -- reported,
/// its peak measured, so the next estimate is the measurement.
/// [heavyMb]: what the batch's heavy suites take at least
/// ([schedMemHeavyNeedMb]), a floor under the measurement.
int schedRemoteNeedMb({
  required int? measuredMb,
  required int memMb,
  required int capMb,
  int heavyMb = 0,
}) {
  final int sized = measuredMb ?? memMb;
  // What its heavy suites take (schedMemHeavyNeedMb) is a floor whatever
  // its size class measured (BUG-5993).
  final int need = sized < heavyMb ? heavyMb : sized;
  return need < capMb ? need : capMb;
}

/// The smaller of two measurements; either alone when the other is null.
int? schedLeastMeasured(int? a, int? b) =>
    a == null ? b : (b == null || a <= b ? a : b);

/// How many peaks per node and memory key a daemon keeps: the newest
/// kHeavyMeasuredMaxSamples of every size book the key, and each size class
/// ([schedBatchMeasuredMb]) needs enough of its own among them.
const int kSchedPeakSamplesKept = 4 * kHeavyMeasuredMaxSamples;

/// One remote batch's measured peak and how many units it ran (null: not
/// recorded, sched_peaks.dart before units were).
typedef SchedPeakSample = ({int mb, int? units});

/// The size class of a batch of [units]: the next power of two (1, 2, 4,
/// 8, ...). A batch is booked by the batches of its class and the smaller
/// ones ([schedBatchMeasuredMb]).
int schedUnitsClass(int units) {
  int c = 1;
  while (c < units) {
    c *= 2;
  }
  return c;
}

/// What a test batch of [units] needs on a node by what batches of no more
/// than its size class ([schedUnitsClass]) took there ([samples], oldest
/// first): p95 + 10% of their peaks (heavyBookFromPeaks, as
/// sched_stats.dart schedMeasuredBookMb), null with too
/// few of them -- then the key's measurement over every size stands.
///
/// Why by size (BUG-5917, 2026-12-07): a key's p95 is set by its fattest
/// batches. self-mac's `test` key booked 7680 MB, so with a 16 GB machine's
/// 8.5 GB available and 2 GB kept free, no batch was ever admitted there --
/// not even the 2 suites only a Mac may run, so every PR selecting them
/// stalled. Measured over 14 days (8141 test batches on 4 nodes) a batch's
/// peak grows with its size: self-mac p95 5.3 GB for 1-2 suites against
/// 7.3-9.2 GB for 32+, local 5.8 against 9.5 GB. Peaks do not shrink with
/// size below one suite's, so the class takes the smaller batches in too.
///
/// A batch never books more than a bigger class does: with few samples
/// per class a smaller class's p95 can land above a bigger one's (self-mac:
/// 1 suite 6400, up to 2 suites 6144 MB), or a small class has too few
/// of its own; the least booking of its class and every bigger one with
/// enough samples stands.
int? schedBatchMeasuredMb(List<SchedPeakSample> samples, int units) {
  int most = 0;
  for (final SchedPeakSample s in samples) {
    if (s.units != null && s.units! > most) most = s.units!;
  }
  int? least;
  for (int c = schedUnitsClass(units); ; c *= 2) {
    least = schedLeastMeasured(
      least,
      heavyBookFromPeaks(<int>[
        for (final SchedPeakSample s in samples)
          if (s.units != null && s.units! <= c) s.mb,
      ]),
    );
    if (c >= most) return least;
  }
}

/// How many [SchedUnit.memHeavy] suites one test batch may hold under a
/// ceiling of [ceilingMb] (the batch's DIST_MEM_CAP_MB there, or this
/// machine's kind ceiling): what is left after kDistTestBatchBaseMb, at
/// kDistMemHeavySuiteMb each, and always one -- a node that cannot hold even
/// that ends it past its ceiling, and its peak books the key from then on.
/// The count, not the batch's size, is what takes such a batch past its
/// ceiling (BUG-5993: five whole-repo AST guards in one `--concurrency=5`
/// batch on self-mac's 12 GB, booked by its size class like any other).
int schedMemHeavyMost(int ceilingMb) {
  final int most = (ceilingMb - kDistTestBatchBaseMb) ~/ kDistMemHeavySuiteMb;
  return most < 1 ? 1 : most;
}

/// What a test batch holding [heavy] [SchedUnit.memHeavy] suites takes at
/// least, in MB (0 for none: its size class's measurement stands alone).
int schedMemHeavyNeedMb(int heavy) =>
    heavy <= 0 ? 0 : kDistTestBatchBaseMb + heavy * kDistMemHeavySuiteMb;

/// What work takes of a machine beside its place: memory, and processors in
/// thousandths of a core. Both are booked, kept free for who waits longest and
/// fitted by one rule (sched_policy.dart schedBudgetFits).
class SchedTake {
  const SchedTake({this.mb = 0, this.cpu = 0});
  final int mb;
  final int cpu;

  static const SchedTake none = SchedTake();

  SchedTake operator +(SchedTake o) =>
      SchedTake(mb: mb + o.mb, cpu: cpu + o.cpu);
  SchedTake operator *(int n) => SchedTake(mb: mb * n, cpu: cpu * n);

  @override
  bool operator ==(Object other) =>
      other is SchedTake && other.mb == mb && other.cpu == cpu;
  @override
  int get hashCode => Object.hash(mb, cpu);
}

/// Half a refused batch of [units], at least one (SchedJob.memShortUnits).
int schedHalfBatch(int units) => units > 1 ? units ~/ 2 : 1;

/// A job as the policy sees it.
class SchedJob {
  const SchedJob({
    required this.id,
    required this.session,
    required this.kind,
    required this.submittedUs,
    required this.pending,
    this.running = 0,
    this.runningSpeculative = 0,
    this.localAllowed = true,
    this.remoteAllowed = false,
    this.guestTools = const <String>{},
    this.remoteWhy,
    this.nodes,
    this.avoid = const <String, Set<int>>{},
    this.avoidWhy = const <String, Map<int, String>>{},
    required this.memMb,
    required this.capMb,
    this.memMeasured = false,
    this.cpuMilli = 0,
    this.memScope,
    this.analyzesTrees = false,
    this.light = false,
    this.compile,
    this.threads = 1,
    this.worktreeExclusive,
    this.localCopies,
    this.locksWorktree = false,
    this.copyPrepareMs = 0,
    this.flutterVersion,
    this.prepareKey,
    this.blockedSinceUs,
    this.runningUnits = const <SchedUnit>[],
    this.memShortWhy = const <String, String>{},
    this.memShortUnits = const <String, int>{},
    this.isolateHeavy = const <String>{},
    this.memShortCongested = const <String>{},
    this.priority = SchedPriority.normal,
    this.assistHosted = false,
    this.quick = false,
    this.waitLeft,
    bool cloudOk = false,
    Set<SchedCloudProvider>? cloudProviders,
  }) : cloudProviders =
           cloudProviders ??
           (cloudOk
               ? const <SchedCloudProvider>{SchedCloudProvider.claude}
               : const <SchedCloudProvider>{});

  /// Only the providers this client can verify ([schedCloudProviders]).
  final Set<SchedCloudProvider> cloudProviders;
  bool get cloudOk => cloudProviders.isNotEmpty;

  final String id;

  /// The client connection it belongs to (fairness is per job, not session).
  final String session;
  final SchedJobKind kind;
  final int submittedUs;

  /// Units not placed yet. Empty with [running] > 0: the job's tail.
  final List<SchedUnit> pending;

  /// Batches of this job running now (all nodes), and how many of those are
  /// speculative duplicates.
  final int running;
  final int runningSpeculative;

  final bool localAllowed;
  final bool remoteAllowed;

  /// The tools the daemon requires for the cloud reproduction of a guest
  /// command. Local execution uses the caller's original command and PATH.
  final Set<String> guestTools;

  /// With ![remoteAllowed]: why, when it is something other than the job's
  /// own (no snapshot): a private daemon's (sched_daemon.dart
  /// kSchedPrivateRemoteWhy).
  final String? remoteWhy;

  /// Null: every node; else only these node names (dist_test --workers).
  final Set<String>? nodes;

  /// Node name -> unit ids that must not go to that node
  /// again (a rerun of a red suite on another machine; a unit that hit an
  /// infrastructure failure there).
  final Map<String, Set<int>> avoid;

  /// Node name -> unit id -> why it is in [avoid]; said, never judged by.
  final Map<String, Map<int, String>> avoidWhy;

  /// What one batch of this job books on this machine (heavy_budget
  /// testBookMb / measured book / heavyNeedFor().bookedMb); on any node it
  /// books [memMbOn] of it, counted against that node's
  /// [SchedNode.memBudgetMb].
  final int memMb;

  /// The most one batch of this job may take (heavy_budget's ceiling of its
  /// kind): what it books on another machine until batches of its kind
  /// measured there, and the worker's ceiling there (DIST_MEM_CAP_MB).
  final int capMb;

  /// [memMb] is the client's authoritative booking for this machine: what
  /// runs of this job measured here or an explicit `heavy.dart --cap-mb`
  /// (BUG-6156); else an estimate (the kind's fixed booking or an enclosing
  /// scope's measurement), which is held to the budget.
  final bool memMeasured;

  /// What part of its kind this job is, for memory ([schedMemKey]); null:
  /// the kind as a whole.
  final String? memScope;

  /// The key its memory is measured and booked under ([schedMemKey]).
  String get memKey => schedMemKey(kind, memScope);

  /// [memKey], then the keys it books by while not measured
  /// ([schedMemKeyChain]).
  List<String> get memKeys => schedMemKeyChain(kind, memScope);

  /// What one batch of this job takes on [node] ([schedBookMbOn]): the
  /// structural number its limit judges (sched_policy.dart
  /// _memoryLimitBar).
  int memMbOn(SchedNode node) => schedBookMbOn(
    memKeys,
    memMb: memMb,
    memMeasured: memMeasured,
    capMb: capMb,
    node: node,
  );

  /// What one batch of this job books against [node]'s budget now
  /// ([memMbOn] held to the node's room, [schedRoomBookMb]): what slot
  /// placement fits and a placement books (sched_policy.dart _slotBar,
  /// start).
  int bookMbOn(SchedNode node) => schedRoomBookMb(memMbOn(node), node);

  /// What one batch keeps busy on this machine (sched_cpu.dart), in thousandths
  /// of a core.
  final int cpuMilli;

  /// [bookMbOn], and [cpuMilli] held to what [node] has.
  SchedTake takeOn(SchedNode node) => SchedTake(
    mb: bookMbOn(node),
    cpu: switch (node.cpuMilli) {
      final int all => cpuMilli < all ? cpuMilli : all,
      null => 0,
    },
  );

  /// An analyze of directories of the app, and not of the app as a whole nor
  /// of some files: left to a cloud machine (sched_policy.dart _sparedBar).
  final bool analyzesTrees;

  /// Analyze: may use a light lane.
  final bool light;

  /// How it compiles on this machine; null: not at all.
  final HeavyCompile? compile;

  /// The compiler threads it needs to start there ([HeavyCompile.waits]).
  final int threads;

  /// Worktree root when its local runs write build/ (HeavyNeed
  /// .worktreeExclusive): no two such local tasks of one worktree overlap.
  final SchedWorktree? worktreeExclusive;

  /// The worktree of a job whose local batches need not run in it: one runs
  /// there while nothing else does, any more at the same time each in a
  /// checkout of its own at the job's snapshot (sched_local_checkouts.dart).
  /// Null: [worktreeExclusive] says it all.
  final SchedWorktree? localCopies;

  /// Its run takes the worktree's lock ([SchedNode.lockedWorktrees]).
  final bool locksWorktree;

  /// How long the next such checkout takes to get ready.
  final int copyPrepareMs;

  /// fushi/.fvmrc of the job's snapshot; remote nodes must match.
  final String? flutterVersion;

  /// Identity of the full preparation inputs, including native sources;
  /// see [SchedNode.cannotPrepare].
  final String? prepareKey;

  /// Since when the job has waited, counted from the first round this
  /// machine's memory kept it out (schedBlockedSince; cleared when a batch
  /// of it starts); a job blocked longer than kSchedReserveAfter reserves
  /// its share (see the policy).
  final int? blockedSinceUs;

  /// The units of this job's running batches (handed out, not finished).
  /// The policy needs their platforms, capabilities and weights to place a
  /// speculative copy of a running batch; a running task with a unit id
  /// missing here is never copied.
  final List<SchedUnit> runningUnits;

  /// Node name -> why that node's worker recently turned a batch of this
  /// job down for memory (SchedRemoteFailureKind.memory): no batch of this
  /// job goes there until its backoff ends -- unavailable for now, never a
  /// "cannot" (its budget there is held to what the worker could ever
  /// admit, sched_model.dart schedRemoteLimitMb). A fact of this job's need
  /// against the room the machine had, so only this job rests there: other
  /// jobs, whose batches need what they need, still go (BUG-5969: a refusal
  /// was the node's, shared by every scheduler of this machine through its
  /// record, and one fat job's 13 GB batches on a 16 GB Mac kept the Mac off
  /// for every job of every scheduler most of a night).
  final Map<String, String> memShortWhy;

  /// Node name -> the most units the next batch of this job takes there
  /// since that node's worker refused one of its batches for memory, until
  /// a batch of it runs there again; a node not in the map: no limit. Units
  /// only some nodes may run go first (sched_policy.dart _cut). A batch's
  /// need follows its size (schedBatchMeasuredMb), so a machine short for
  /// one batch fits a smaller one: the daemon sets the most whose need fits
  /// the room the worker reported, 1 when none does, half the refused batch
  /// ([schedHalfBatch]) when the worker did not say (BUG-5917: a 16 GB Mac
  /// refused every fat batch, and the 5 Mac-only suites always rode in
  /// one, until they stalled out as not run). Per job like [memShortWhy]:
  /// the need is this job's.
  final Map<String, int> memShortUnits;

  /// A heavy tester alone exceeded the worker's reported room. On these
  /// nodes a heavy probe runs alone. Ordinary batches still respect the
  /// time budget and [memShortUnits] even while heavy work remains queued.
  final Set<String> isolateHeavy;

  /// The nodes of [memShortWhy] whose refusal was congestion: when the
  /// worker turned the batch down, other admitted work held part of the
  /// machine's memory (its `held` > 0) or other runs were on the node, so
  /// the room comes back as they end. A refusal with nothing else there
  /// says the machine has no room for the batch even idle, and is not
  /// (SchedOutlet.congested).
  final Set<String> memShortCongested;

  /// Its class (see [SchedPriority]): placement serves every job of a
  /// higher class before any of a lower one.
  final SchedPriority priority;
  final bool assistHosted;

  /// A small job of somebody writing code (sched_quick.dart).
  final bool quick;

  /// How much longer it waits for its first batch to be given a slot before it
  /// gives up (`--wait-max-min`); null: as long as it takes, or it has begun.
  final Duration? waitLeft;

  int get pendingMs =>
      pending.fold<int>(0, (int s, SchedUnit u) => s + u.weightMs);
}

/// A batch running now.
class SchedRunning {
  const SchedRunning({
    required this.task,
    required this.job,
    required this.node,
    required this.slot,
    required this.units,
    required this.memMb,
    required this.startedUs,
    required this.estMs,
    this.light = false,
    this.worktreeExclusive,
    this.duplicateOf,
    this.preparing,
    this.guest = false,
    this.threads = 0,
    this.cpuMilli = 0,
  });

  /// What it has of [SchedNode.cpuMilli].
  final int cpuMilli;

  /// Of a [SchedJobKind.guest] job ([SchedNode.guestMost]).
  final bool guest;

  /// The compiler threads that are its own while it runs: of a compile that
  /// waited for one (HeavyCompile.waits), else 0.
  final int threads;

  final String task;
  final String job;
  final String node;

  /// Slot index on the node (light lanes: kLightSlotBase + i).
  final int slot;
  final List<int> units;
  final int memMb;
  final int startedUs;

  /// Expected wall time on that node (weights x node speed).
  final int estMs;
  final bool light;
  final SchedWorktree? worktreeExclusive;

  /// A speculative copy of that task (first to finish wins).
  final String? duplicateOf;

  /// Set while its slot is only getting ready: how long that is expected to
  /// take from [startedUs] on (part of [estMs]), and the [units]. None of them
  /// has begun, so any other slot may still have them
  /// (sched_policy.dart _Round.placeReclaimed).
  final SchedPreparing? preparing;
}

/// [SchedRunning.preparing].
typedef SchedPreparing = ({int estMs, List<SchedUnit> units});

class SchedWorld {
  const SchedWorld({
    required this.nowUs,
    required this.nodes,
    required this.jobs,
    required this.running,
  });

  final int nowUs;
  final List<SchedNode> nodes;
  final List<SchedJob> jobs;
  final List<SchedRunning> running;
}

/// One decision: run [units] of [job] on [slot] of [node].
class SchedPlacement {
  const SchedPlacement({
    required this.job,
    required this.node,
    required this.slot,
    required this.units,
    required this.memMb,
    this.cpuMilli = 0,
    required this.estMs,
    this.light = false,
    this.duplicateOf,
    this.ahead = false,
    this.prepareMs = 0,
    this.takenFrom = const <String>{},
    List<int>? foreseen,
  }) : foreseen = foreseen ?? units;

  final String job;
  final String node;
  final int slot;
  final List<int> units;
  final int memMb;
  final int cpuMilli;
  final int estMs;
  final bool light;

  /// A quick job's batch started ahead of a gate job that waits and could
  /// have had the slot: it counts against the quick jobs' share.
  final bool ahead;

  /// Set for a speculative copy of a running task.
  final String? duplicateOf;

  /// How much of [estMs] is getting the slot ready.
  final int prepareMs;

  /// The tasks, still getting ready ([SchedRunning.preparing]), that [units]
  /// are taken from; empty: they were pending.
  final Set<String> takenFrom;

  /// What it will likely run, [estMs] long: more than [units] on a slot that
  /// takes long to get ready and books one of them only.
  final List<int> foreseen;

  @override
  String toString() =>
      'SchedPlacement($job -> ${schedSlotLabel(node, slot)} units=$units mem=$memMb est=$estMs'
      '${light ? ' light' : ''}${duplicateOf == null ? '' : ' dup=$duplicateOf'}'
      '${takenFrom.isEmpty ? '' : ' from=${takenFrom.join(',')}'})';
}
