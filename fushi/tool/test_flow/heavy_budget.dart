// Pure decisions about heavy runs on this machine: what a command is, how many
// may run at once, what it books and the memory ceiling of its process tree.
// The scheduler's local node takes its numbers from here
// (tool/sched/sched_daemon.dart); the entries classify their commands with it. No I/O here, so the rules are
// unit-tested (test/tools/heavy_budget_test.dart).
//
// Why (2026-09-30 / 10-01): several agents ran `flutter test` / analyze /
// builds at once on the user's desktop. The old gate counted dart.exe
// processes every 30 s (all waiters saw "2 busy" and started together), ran
// anyway after 30 min, and only pre_push_check used it.
//
// There is no live-memory admission (removed 2026-10-03, owner's call):
// waiting for "available RAM above a reserve" kept agents queued for many
// minutes on a busy desktop while a slot sat free, and every other agent
// queued behind them.
//
// Instead (2026-10-19, owner's call) runs are booked against a fixed budget:
// the memory ceilings ([HeavyNeed.capMb]) of the runs holding slots plus the
// next one's may not exceed [defaultHeavyBudgetMb] (3/4 of the RAM). Three
// slots with 12-16 GB ceilings used to promise up to 48 GB on a 64 GB
// desktop already running a dozen agent sessions, and the commit limit ran
// out under everyone. The booking reads only the holders' declared ceilings,
// never the live free memory, so a busy desktop cannot stall it.

import 'heavy_commands.dart';

/// What kind of work a wrapped command is; decides its cost.
enum HeavyKind {
  test,
  analyze,
  build,

  /// cargo, cmake, ctest and the scripts that run them. It takes no slot: it
  /// waits only for one of this machine's compiler threads and for its memory
  /// next to other compiles ([HeavyCompile], sched_compile.dart), because a
  /// caller may hold this checkout's worktree lock or a slot of its own while
  /// it waits.
  native,

  /// cargo in another repository that is registered here (heavy_commands.dart
  /// kHeavyGuestRepos). Unlike [native] it queues: several agents review such
  /// a repository at once, and each cargo takes every core.
  guest,
  other,
}

/// How a run compiles, and so what it takes of this machine's compiler
/// threads (sched/sched_compile.dart).
enum HeavyCompile {
  /// Starts compiles that each ask for their own, and compiles nothing
  /// itself (tool/native_libs.*). It starts at once: one of those that waits
  /// would otherwise wait for it.
  coordinator,

  /// cargo: a thread to begin with, more from its jobserver.
  jobserver,

  /// cmake, ninja, make, ctest: as many as are free when it starts.
  fixed,

  /// A run that also compiles (flutter build, gradle, xcodebuild, another
  /// repository's checks), or that goes on when it has compiled (cargo run).
  /// It may wait for a compile, or never end: it never waits for a
  /// thread, and no compile waits for it to end.
  shared,

  /// The same for one that knows no jobserver (make and ninja elsewhere).
  sharedFixed;

  /// Whether it waits for its first thread. Such a run waits for nothing
  /// else, or two could wait for each other.
  bool get waits => this == jobserver || this == fixed;
  bool get usesJobserver => this == jobserver || this == shared;
}

/// How runs of [kind] compile unless the command says more
/// (heavy_compile.dart heavyCompileOf). Null: not at all. Every new kind has
/// to be decided here.
HeavyCompile? heavyCompileForKind(HeavyKind kind) => switch (kind) {
  HeavyKind.native => HeavyCompile.jobserver,
  HeavyKind.build || HeavyKind.guest => HeavyCompile.shared,
  // A test's libraries are prepared by a coordinator of its own.
  HeavyKind.test || HeavyKind.analyze || HeavyKind.other => null,
};

/// How a run of [kind] compiles whose client does not say: one from before
/// generation 96 (sched_protocol.dart). Of a native one nothing is known but
/// that it may be a tool/native_libs.* that waits inside for a library another
/// one compiles, so it is no compile that others may wait for: it starts at
/// once, as it did, and what cargo runs in it takes threads as they are free.
HeavyCompile? heavyCompileUnsaid(HeavyKind kind) =>
    kind == HeavyKind.native ? HeavyCompile.shared : heavyCompileForKind(kind);

/// The limits of one heavy run.
class HeavyNeed {
  const HeavyNeed({
    required this.kind,
    required this.capMb,
    required this.worktreeExclusive,
    this.bookMb,
    this.light = false,
    this.capsItsOwnCommands = false,
  });

  final HeavyKind kind;

  /// The kind's ceiling: what a run books when nothing measured says
  /// otherwise ([bookedMb]) and what one batch is held to on another
  /// machine (sched_model.dart schedRemoteCapMb). On this machine the
  /// process tree's Job is held to the machine's limit instead
  /// ([heavyLocalCeilingMb]), so a run fails at the ceiling only when it
  /// outgrows what this machine could give it at all.
  final int capMb;

  /// Runs that write the checkout's build/ (native assets, sqlite3.dll,
  /// result files) must not overlap inside one worktree.
  final bool worktreeExclusive;

  /// What the run counts against the budget when that is below [capMb]
  /// (see [bookedMb]); null books the ceiling itself.
  final int? bookMb;

  /// A light run (analyze) takes no regular slot and no queue ticket: it holds
  /// one of [kLightSlotCount] separate slots and only has to fit the memory
  /// budget, so it never makes a test or build wait for a slot and never
  /// waits behind one.
  final bool light;

  /// A repo tool that holds each command it runs to the ceiling itself
  /// (pre_push_check.dart, flutter_test_failures.dart: their own
  /// HeavyStepJob per step / batch). heavy.dart wrapping one runs it in a
  /// job without a ceiling: the tool watches its commands and records them,
  /// and inside their ceiling it would be starved by them (BUG-5877).
  final bool capsItsOwnCommands;

  /// What this run books against the budget.
  int get bookedMb => bookMb ?? capMb;
}

/// Light runs hold `slot-<kLightSlotBase + i>.lock`; every holder enumerates
/// all slot files, so they book the budget for every checkout's tool.
const int kLightSlotBase = 100;

/// At most this many light runs at once (two analyzes book 16 GB: most of a
/// 32 GB machine's 20 GB budget; they still have to fit the budget next to
/// the tests and builds).
const int kLightSlotCount = 2;

/// Native runs ([HeavyKind.native]) are numbered from here, above the light
/// lanes. There is always a free number: what they wait for is a thread.
const int kNativeSlotBase = 200;

const HeavyNeed _test = HeavyNeed(
  kind: HeavyKind.test,
  capMb: 12288,
  worktreeExclusive: true,
);

// Test booking (2026-11-05, measured Job peaks of `flutter test` with
// --concurrency=4 on this desktop, cold build/test_cache):
//   closure  1039 files (only flutter_test)  1 file   3331 MB
//   closure  2276 files (widget + material)  1 file   4832 MB
//   closure  8683 files (whole app)          1 file   4759 MB
//   whole app                                4 files  5593 MB
// About 3.3 GB is flutter_tools + the platform kernel whatever the test
// compiles, so booking the 12 GB ceiling for every run promised 2-3x what
// tests use and let only one test run at a time in a 16 GB budget. A run is
// booked from its import closure (heavy_test_closure.dart) and its tester
// count; the ceiling stays as the hard limit for a runaway.

/// A test whose import closure stays at about flutter_test's own size.
const int kSmallTestClosureFiles = 1500;

/// What a pure-Dart `dart test` run books. It runs every suite in isolates
/// of one VM, without flutter_tools or a frontend_server: a fushi_engine
/// suite peaked at 765 MB (2026-11-05), so whole-package runs fit too.
const int kDartTestBookMb = 2048;

/// What a `flutter test` / `dart test` run books: [closureFiles] is its
/// import closure (null when it runs whole directories or the closure could
/// not be read: book the ceiling), [testers] the test processes it starts
/// (min of its concurrency and its file count), [flutter] false for
/// `dart test`.
int testBookMb({
  required int? closureFiles,
  required int testers,
  bool flutter = true,
}) {
  if (!flutter) return kDartTestBookMb;
  if (closureFiles == null) return _test.capMb;
  final int base = closureFiles <= kSmallTestClosureFiles ? 4096 : 6144;
  final int extraTesters = (testers - 1).clamp(0, 64);
  final int booked = base + 512 * extraTesters;
  return booked < _test.capMb ? booked : _test.capMb;
}

/// The shape a test run's memory is classed by, on this machine (its
/// history scope, heavy_history.dart) and on every node (its scheduler
/// memory key `test:<shape>`, sched_model.dart schedMemKey) alike -- the
/// same inputs as [testBookMb]: `dart` for a `dart test` (one VM, any
/// size), else its import-closure bucket (`small` up to
/// [kSmallTestClosureFiles] files, `large`, `dir` for whole directories /
/// an unread closure) and, when they are fixed, its test processes
/// (`:j<n>`; null: each node's own concurrency, which its measurements
/// there already are of). Batches of different shapes are never one
/// class: before 2026-12-02 every remote test batch was the key `test`,
/// so one fat batch's peak set what the smallest ones booked (review of
/// #4794).
String testMemScope({
  required int? closureFiles,
  required int? testers,
  bool flutter = true,
}) {
  if (!flutter) return 'dart';
  final String bucket = closureFiles == null
      ? 'dir'
      : closureFiles <= kSmallTestClosureFiles
      ? 'small'
      : 'large';
  return testers == null ? bucket : '$bucket:j${testers.clamp(1, 64)}';
}

/// The `--concurrency` / `-j` a test argv sets, or null.
int? testConcurrencyOf(List<String> argv) {
  for (int i = 0; i < argv.length; i++) {
    final String a = argv[i];
    if (a.startsWith('--concurrency=')) {
      return int.tryParse(a.substring('--concurrency='.length));
    }
    if ((a == '--concurrency' || a == '-j') && i + 1 < argv.length) {
      return int.tryParse(argv[i + 1]);
    }
    if (a.startsWith('-j') && a.length > 2) {
      return int.tryParse(a.substring(2));
    }
  }
  return null;
}

// Analyze (2026-10-25, measured): 1004 local runs peaked at p50 3.4 GB /
// p90 4.0 GB / max 7.8 GB, never hit the 8 GB ceiling, and the analysis
// server averages under one core. Holding a regular slot and booking the
// full ceiling made tests queue behind it (11 h of queueing on analyze across
// those runs) for a job that is mostly memory, so it books ~p90 and is light.
// 2026-11-10 the app had grown: of 201 full analyzes under the 8 GB ceiling
// since 10-25, 42 died on it (0xC0000409, dartvm `Could not start thread`);
// the 159 that finished peaked at p50 7.0 / p90 8.0 GB, and 20 runs with a
// higher --cap-mb went up to 8.7 GB (p50 7.4). The ceiling is now 16 GB
// (owner's call, "32 GB machine, give it at least 16 GB") and it books 8 GB,
// ~p90: booking 4.5 GB had let the budget promise memory analyze then used.
// 2026-12-02 the fixed 8 GB went: whole-app runs peaked at 11-17 GB, and the
// parts of a split analyze booked it while taking 7-16 GB. An analyze books
// what runs of its scope measured, else the enclosing scope's measurement,
// else this ceiling (heavy_history.dart heavyLocalBook).
const HeavyNeed _analyze = HeavyNeed(
  kind: HeavyKind.analyze,
  capMb: 16384,
  worktreeExclusive: false,
  light: true,
);
const HeavyNeed _build = HeavyNeed(
  kind: HeavyKind.build,
  capMb: 16384,
  worktreeExclusive: true,
);
// 4 GB is an estimate until its runs are measured (heavy_history.dart
// heavyLocalBook).
// cargo locks its own target/, and nothing of it is in the app's build/.
const HeavyNeed _native = HeavyNeed(
  kind: HeavyKind.native,
  capMb: 16384,
  bookMb: 4096,
  worktreeExclusive: false,
  light: true,
);
// Its work tree is not this repository's: no lock is written there. cargo
// keeps two runs of one target/ apart itself.
const HeavyNeed _guest = HeavyNeed(
  kind: HeavyKind.guest,
  capMb: 16384,
  bookMb: 8192,
  worktreeExclusive: false,
);

/// What tests of scripts book until runs of theirs are measured
/// (heavy_workspace_run.dart): one interpreter per test file and core. Those
/// of tool/claude_hooks took 0.1 GB together on 4 cores (2026-12-31).
const int kHeavyScriptTestMb = 2048;
const HeavyNeed _other = HeavyNeed(
  kind: HeavyKind.other,
  capMb: 16384,
  worktreeExclusive: true,
);

/// The [HeavyNeed] for a kind (pre_push_check leases per step by kind).
HeavyNeed heavyNeedFor(HeavyKind kind) => switch (kind) {
  HeavyKind.test => _test,
  HeavyKind.analyze => _analyze,
  HeavyKind.build => _build,
  HeavyKind.native => _native,
  HeavyKind.guest => _guest,
  HeavyKind.other => _other,
};

/// What a gate script of another repository takes (heavy_commands.dart
/// HeavyGuestRepo.scripts): it holds its place without queueing, and starts,
/// times and caps its own commands.
const HeavyNeed kHeavyGuestScriptNeed = HeavyNeed(
  kind: HeavyKind.native,
  capMb: 16384,
  bookMb: 4096,
  worktreeExclusive: false,
  light: true,
  capsItsOwnCommands: true,
);

/// How many runs of [HeavyKind.guest] this machine has going at once, on
/// [cores] cores: each compiles on all of them. The memory budget and the
/// regular slots hold them too; this keeps slots free for this repository's
/// own work. A run that is over in seconds takes a light lane instead.
int heavyGuestMost(int cores) => cores >= 16 ? 2 : 1;

String _base(String path) {
  final String name = path.replaceAll(r'\', '/').split('/').last.toLowerCase();
  final int dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/// What [argv]'s tool is asked to do: its first word that is no option and no
/// toolchain (`cargo +nightly test`).
String? heavyVerbOf(List<String> argv) => argv
    .skip(1)
    .where((String a) => !a.startsWith('-') && !a.startsWith('+'))
    .firstOrNull
    ?.toLowerCase();

/// Classifies `argv` (`flutter test ...`, `dart analyze`, `gradlew.bat
/// assembleRelease`, `powershell -File tool/run_windows_itest.ps1`, ...).
HeavyNeed classifyHeavyCommand(List<String> argv) {
  if (argv.isEmpty) return _other;
  final String exe = _base(argv.first);
  final List<String> rest = argv.skip(1).toList();
  final String? verb = heavyVerbOf(argv);
  // `fvm flutter test` / `fvm dart analyze`: classify the inner tool.
  if (exe == 'fvm' && rest.isNotEmpty) return classifyHeavyCommand(rest);
  if (exe == 'dart') {
    final HeavyNeed? leased = _leasedDartTool(rest);
    if (leased != null) return leased;
  }
  for (final HeavyCommand c in kHeavyCommands) {
    if (!c.exe.contains(exe)) continue;
    if (!c.runs(verb)) continue;
    if (c.firstArg != null && rest.firstOrNull != c.firstArg) continue;
    return heavyNeedFor(c.kind);
  }
  final ({String path, int args})? script = heavyScriptOperand(argv);
  final HeavyKind? kind = script == null
      ? null
      : heavyScriptAt(script.path)?.kind;
  return kind == null ? _other : heavyNeedFor(kind);
}

/// The kinds of step pre_push_check runs under a lease; each step books by
/// its own kind and runs in a job of its own (heavy_job.dart HeavyStepJob).
const List<HeavyKind> kPrePushStepKinds = <HeavyKind>[
  HeavyKind.test,
  HeavyKind.analyze,
];

/// The kind's ceiling of a pre_push_check run, what it books when wrapped
/// in heavy.dart ([_leasedDartTool]): what the steps' own kind ceilings
/// allow at one moment -- the largest step when they run one after
/// another, a test batch plus an analyze when `--parallel` overlaps the
/// two lanes. Only a booking: on this machine each step is held to the
/// machine's limit in its own job ([heavyLocalCeilingMb]) and the tool
/// itself to none ([HeavyNeed.capsItsOwnCommands]).
int prePushCheckCapMb({required bool parallel}) {
  final List<int> caps = <int>[
    for (final HeavyKind kind in kPrePushStepKinds) heavyNeedFor(kind).capMb,
  ];
  return parallel
      ? caps.fold<int>(0, (int sum, int cap) => sum + cap)
      : caps.reduce((int a, int b) => a > b ? a : b);
}

/// The need of a repo tool that takes the heavy lease itself
/// (`dart [run] tool/pre_push_check.dart ...`,
/// `dart [run] tool/flutter_test_failures.dart ...`), or null for any other
/// dart command.
///
/// Wrapped in tool/heavy.dart such a tool sees the wrapper's lease and takes
/// none of its own. So the wrapper must book exactly what the tool would
/// have: classifying it as "other" (16 GB) over-booked
/// flutter_test_failures (12 GB) and under-booked
/// `pre_push_check --parallel` (20 GB). It does not cap it: the tool holds
/// each of its commands to the ceiling itself, and a ceiling around the tool
/// too would starve the tool when one of them reached it
/// ([HeavyNeed.capsItsOwnCommands], BUG-5877).
HeavyNeed? _leasedDartTool(List<String> rest) {
  final List<String> positional = rest
      .where((String a) => !a.startsWith('-'))
      .toList();
  if (positional.isEmpty) return null;
  final String script =
      positional.first.toLowerCase() == 'run' && positional.length > 1
      ? positional[1]
      : positional.first;
  switch (_base(script)) {
    case 'pre_push_check':
      return HeavyNeed(
        kind: HeavyKind.test,
        capMb: prePushCheckCapMb(parallel: rest.contains('--parallel')),
        worktreeExclusive: true,
        capsItsOwnCommands: true,
      );
    case 'flutter_test_failures':
      return HeavyNeed(
        kind: _test.kind,
        capMb: _test.capMb,
        worktreeExclusive: _test.worktreeExclusive,
        capsItsOwnCommands: true,
      );
  }
  return null;
}

/// Test-runner processes a `flutter test` gets when the caller did not pick
/// a number: the default (cores - 2) starts a dozen flutter_testers that each
/// load the whole app kernel, which is where a run's memory peak comes from.
const int kDefaultTestConcurrency = 4;

/// [argv] with `--concurrency=$kDefaultTestConcurrency` inserted after the
/// `test` verb of a `flutter test` (also via fvm) that sets no `--concurrency`
/// / `-j` of its own; every other command comes back unchanged.
List<String> withDefaultTestConcurrency(List<String> argv) {
  if (argv.isEmpty) return argv;
  final String exe = _base(argv.first);
  if (exe == 'fvm') {
    return <String>[argv.first, ...withDefaultTestConcurrency(argv.sublist(1))];
  }
  if (exe != 'flutter') return argv;
  final int verb = argv.indexWhere((String a) => !a.startsWith('-'), 1);
  if (verb < 0 || argv[verb].toLowerCase() != 'test') return argv;
  final bool explicit = argv.any(
    (String a) =>
        a == '-j' ||
        a.startsWith('-j') ||
        a == '--concurrency' ||
        a.startsWith('--concurrency='),
  );
  if (explicit) return argv;
  return <String>[
    ...argv.sublist(0, verb + 1),
    '--concurrency=$kDefaultTestConcurrency',
    ...argv.sublist(verb + 1),
  ];
}

/// Concurrent heavy runs this machine allows: one per 20 GB of RAM, 1..4.
/// (64 GB -> 3: three runs of 4 testers each next to a desktop in use.)
int defaultHeavySlots(int totalPhysMb) =>
    (totalPhysMb ~/ (20 * 1024)).clamp(1, 4);

/// A share of a machine's RAM: [num]/[den].
typedef HeavyBudgetShare = ({int num, int den});

/// The share of its RAM a machine's heavy runs may book unless its worker
/// config says otherwise (workers.local.json `memBudgetShare`,
/// sched_worker_config.dart): three quarters, a quarter left to the system
/// and the desktop.
const HeavyBudgetShare kHeavyBudgetShare = (num: 3, den: 4);

/// [share] of [totalPhysMb], rounded down to 256 MB: the one place a node's
/// budget is derived, this machine's and every dist worker's
/// (sched_daemon.dart _RemoteNode.memBudgetMb).
int heavyBudgetShareMb(int totalPhysMb, HeavyBudgetShare share) =>
    totalPhysMb * share.num ~/ share.den ~/ 256 * 256;

/// The memory the heavy runs' ceilings may book together, on this machine
/// and on every dist worker alike (sched_daemon.dart SchedNode.memBudgetMb):
/// [share] of the RAM, by default [kHeavyBudgetShare] (64 GB -> about 48 GB,
/// 16 GB -> about 12 GB); a worker whose config gives a `memBudgetShare`
/// books that share of its RAM instead (held to its RAM less what it keeps
/// free, sched_model.dart schedRemoteLimitMb). It is also the most one
/// batch may take on a remote node (sched_model.dart schedRemoteCapMb) and
/// the line past which a job is not placed on a node at all
/// (sched_policy.dart, "cannot run there"); the node's own admission by its
/// available memory (worker_proc.sh wp_mem_admit) keeps 3/4 from pressing a
/// busy machine.
///
/// It was half the RAM from 2026-10-19 to 2026-11-20 and 5/8 from then to
/// 2026-12-02. Replaying the 1973 runs of 11-15..20 through the same
/// admission rules gave 146 h of queueing at 32 GB, 97 h at 36, 86 h at 40
/// and 79 h at 44. 2026-12-02 the owner raised it to 3/4: at 5/8 the 16 GB
/// workers (10 GB) could never take a full analyze (14 GB measured on
/// self-linux), which still queued for them, and the queue waited 72 min.
int defaultHeavyBudgetMb(
  int totalPhysMb, {
  HeavyBudgetShare share = kHeavyBudgetShare,
}) => heavyBudgetShareMb(totalPhysMb, share);

/// What a slot holder that recorded no ceiling (an older checkout's tool,
/// sched_daemon's transition layer) is booked at: the largest ceiling of any
/// kind.
const int kUnknownHolderCapMb = 16384;

/// What makes two submissions the same run: the directory and the wrapped
/// command, with the tool named as typed or by full path (`flutter`,
/// `D:/sdk/bin/flutter.bat`) counting as one. Compared case-insensitively on
/// Windows paths only through the directory; arguments are compared as given.
String heavyRunKey({required String cwd, required List<String> argv}) {
  final String dir = cwd.replaceAll(r'\', '/').toLowerCase();
  final String trimmed = dir.endsWith('/')
      ? dir.substring(0, dir.length - 1)
      : dir;
  if (argv.isEmpty) return trimmed;
  return <String>[trimmed, _base(argv.first), ...argv.skip(1)].join('\n');
}

/// A reading of the machine's memory, in MB. [availCommitMb] is commit
/// limit minus commit charge (Windows); null where the OS has no such notion.
class MemorySnapshot {
  const MemorySnapshot({
    required this.totalPhysMb,
    required this.availPhysMb,
    this.availCommitMb,
  });

  final int totalPhysMb;
  final int availPhysMb;
  final int? availCommitMb;
}

/// True when [peakMb] means the run hit its [capMb] (allocations near the
/// ceiling fail, so the peak stops just short of it).
bool heavyCapHit(int peakMb, int capMb) => peakMb >= capMb - 64;

/// The memory ceiling of a heavy run's Job Object on this machine: the
/// machine's whole limit [limitMb] (heavy_job.dart heavyBudgetMb: its
/// budget, 3/4 of the RAM by default), the same line past which a job
/// cannot run here at all (sched_policy.dart _memoryLimitBar); the kind's
/// ceiling [kindCapMb] only where the RAM is unknown or when it is the
/// higher one (an explicit `--cap-mb`).
///
/// A kind's ceiling ([HeavyNeed.capMb]) is what a run books when nothing
/// measured says otherwise and what one batch is held to on another machine
/// (sched_model.dart schedRemoteCapMb), never this machine's Job ceiling:
/// the Job is the guard against a runaway taking the desktop, and the
/// booking against the budget is what paces the runs. 2026-12-05
/// (BUG-5862): 49 local runs since 11-28 died at the kind's 16 GB / 12 GB
/// ceiling (0xC0000409, dartvm `Could not start thread DartWorker: 22` --
/// the commit the Job refused), every one with its Job peak at the ceiling,
/// while the machine had over 100 GB of commit left; analyzes of this repo
/// finish at p95 14.6 GB and up to 28.7 GB, and a ceiling lifted only after
/// a class had died at it (heavy_history.dart heavyPastCapMb) left every new
/// analyze scope to die once first.
int heavyLocalCeilingMb({required int kindCapMb, required int? limitMb}) =>
    limitMb != null && limitMb > kindCapMb ? limitMb : kindCapMb;

/// The environment variable a lease holder passes to its process tree: a
/// nested tool (pre_push_check under tool/heavy.dart) must not queue again
/// for a slot its own parent holds, nor wait on the worktree lock its parent
/// holds (that would deadlock).
const String kHeavyLeaseEnv = 'FUSHI_HEAVY_LEASE';

/// Why no lease is taken in [env], or null when one is. CI runners are
/// single-tenant; `FUSHI_HEAVY=off` is the manual escape.
String? heavyLeaseSkipReason(Map<String, String> env) {
  if (env['CI'] == 'true') return 'CI';
  if ((env['FUSHI_HEAVY'] ?? '').toLowerCase() == 'off') {
    return 'FUSHI_HEAVY=off';
  }
  final String parent = env[kHeavyLeaseEnv] ?? '';
  if (parent.isNotEmpty) return 'held by parent pid $parent';
  return null;
}

/// `flutter test` flags `dart test` takes as is (with their separate value
/// where they have one); `--no-pub` is flutter_tools' own and is dropped.
const Set<String> _dartTestFlagsWithValue = <String>{
  '--concurrency',
  '-j',
  '--plain-name',
  '--name',
  '-n',
  '--reporter',
  '-r',
  '--file-reporter',
  '--tags',
  '-t',
  '--exclude-tags',
  '-x',
  '--timeout',
  '--test-randomize-ordering-seed',
  '--total-shards',
  '--shard-index',
};

/// Bare `dart test` flags shared with `flutter test` (heavy_offload.dart
/// judges a scheduler batch's options of a pure Dart package by these).
const Set<String> kDartTestBareFlags = <String>{
  '--chain-stack-traces',
  '--no-chain-stack-traces',
  '--run-skipped',
  '--fail-fast',
};

/// The `dart test` argv that runs the same files as [argv] (a
/// `flutter test` typed in a pure Dart package, test_entry.dart), or
/// null when [argv] uses a flag `dart test` does not share (`--dart-define`,
/// `--update-goldens`, `--coverage`, a device, ...): then it stays a
/// flutter test. The dart executable sits next to flutter in the SDK's bin.
List<String>? dartTestCommandFor(List<String> argv) {
  if (argv.isEmpty) return null;
  final String first = argv.first.replaceAll(r'\', '/');
  final int slash = first.lastIndexOf('/');
  final String name = first.substring(slash + 1).toLowerCase();
  final String? dartName = switch (name) {
    'flutter' => 'dart',
    'flutter.bat' => 'dart.bat',
    'flutter.exe' => 'dart.exe',
    _ => null,
  };
  if (dartName == null) return null;
  final int verb = argv.indexWhere((String a) => !a.startsWith('-'), 1);
  if (verb < 0 || argv[verb].toLowerCase() != 'test') return null;
  final List<String> out = <String>[
    '${argv.first.substring(0, slash + 1)}$dartName',
    'test',
  ];
  for (int i = verb + 1; i < argv.length; i++) {
    final String a = argv[i];
    if (!a.startsWith('-')) {
      out.add(a);
      continue;
    }
    if (a == '--no-pub') continue;
    final int eq = a.indexOf('=');
    final String flag = eq < 0 ? a : a.substring(0, eq);
    if (kDartTestBareFlags.contains(flag) && eq < 0) {
      out.add(a);
    } else if (_dartTestFlagsWithValue.contains(flag)) {
      out.add(a);
      if (eq < 0) {
        if (i + 1 >= argv.length) return null;
        out.add(argv[++i]);
      }
    } else if (a.startsWith('-j') && int.tryParse(a.substring(2)) != null) {
      out.add(a);
    } else {
      return null;
    }
  }
  return out;
}
