// Pure decisions of the machine-wide heavy-run lease (tool/heavy.dart,
// heavy_lease.dart): what a command is, how many may run at once, and the
// memory ceiling of its process tree. No I/O here, so the rules are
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
// next one's may not exceed [defaultHeavyBudgetMb] (5/8 of the RAM). Three
// slots with 12-16 GB ceilings used to promise up to 48 GB on a 64 GB
// desktop already running a dozen agent sessions, and the commit limit ran
// out under everyone. The booking reads only the holders' declared ceilings,
// never the live free memory, so a busy desktop cannot stall it.

/// What kind of work a wrapped command is; decides its cost.
enum HeavyKind { test, analyze, build, other }

/// The limits of one heavy run.
class HeavyNeed {
  const HeavyNeed({
    required this.kind,
    required this.capMb,
    required this.worktreeExclusive,
    this.bookMb,
    this.light = false,
  });

  final HeavyKind kind;

  /// Hard ceiling (Windows job memory limit) for the whole process tree; a
  /// runaway run fails alone instead of paging out the desktop.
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
const HeavyNeed _analyze = HeavyNeed(
  kind: HeavyKind.analyze,
  capMb: 16384,
  bookMb: 8192,
  worktreeExclusive: false,
  light: true,
);
const HeavyNeed _build = HeavyNeed(
  kind: HeavyKind.build,
  capMb: 16384,
  worktreeExclusive: true,
);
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
  HeavyKind.other => _other,
};

String _base(String path) {
  final String name = path.replaceAll(r'\', '/').split('/').last.toLowerCase();
  final int dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/// Classifies `argv` (`flutter test ...`, `dart analyze`, `gradlew.bat
/// assembleRelease`, `powershell -File tool/run_windows_itest.ps1`, ...).
HeavyNeed classifyHeavyCommand(List<String> argv) {
  if (argv.isEmpty) return _other;
  final String exe = _base(argv.first);
  final List<String> rest = argv.skip(1).toList();
  final String? verb = rest
      .where((String a) => !a.startsWith('-'))
      .firstOrNull
      ?.toLowerCase();
  if (exe == 'flutter' || exe == 'dart' || exe == 'fvm') {
    // `fvm flutter test` / `fvm dart analyze`: classify the inner tool.
    if (exe == 'fvm' && rest.isNotEmpty) return classifyHeavyCommand(rest);
    if (exe == 'dart') {
      final HeavyNeed? leased = _leasedDartTool(rest);
      if (leased != null) return leased;
    }
    switch (verb) {
      case 'test':
        return _test;
      case 'analyze':
        return _analyze;
      case 'build':
      case 'run':
        return _build;
    }
    return _other;
  }
  if (exe == 'gradlew' || exe == 'gradle' || exe == 'xcodebuild') {
    return _build;
  }
  final String line = argv.join(' ').toLowerCase();
  if (line.contains('run_windows_itest')) return _build;
  return _other;
}

/// The kinds of step pre_push_check runs under a lease; each step gets its
/// own kind's ceiling in its own job (heavy_lease.dart HeavyStepJob).
const List<HeavyKind> kPrePushStepKinds = <HeavyKind>[
  HeavyKind.test,
  HeavyKind.analyze,
];

/// The memory ceiling around pre_push_check's whole tree. It only has to
/// contain what the steps' own ceilings already allow at one moment: the
/// largest step when they run one after another, a test batch plus an
/// analyze when `--parallel` overlaps the two lanes. (It used to be the test
/// ceiling alone, so an analyze step ran under 12 GB where its own ceiling
/// is 16 GB.)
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
/// none of its own, and its own Job Object nests inside the wrapper's, whose
/// ceiling then binds the whole tree. So the wrapper must book and cap
/// exactly what the tool would have: classifying it as "other" (16 GB)
/// over-booked flutter_test_failures (12 GB) and under-capped
/// `pre_push_check --parallel` (20 GB).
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
      );
    case 'flutter_test_failures':
      return _test;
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

/// The memory the heavy runs' ceilings may book together: 5/8 of the RAM in
/// whole GB (64 GB -> 40 GB, 32 GB -> 20 GB).
///
/// It was half the RAM from 2026-10-19 to 2026-11-20. Replaying the 1973 runs
/// of 11-15..20 through the same admission rules gave 146 h of queueing at
/// 32 GB, 97 h at 36, 86 h at 40 and 79 h at 44: the budget, not the slots,
/// was what the queue waited for, and past 40 GB the gain flattens. The owner
/// picked 40 GB on 2026-11-20.
int defaultHeavyBudgetMb(int totalPhysMb) =>
    ((totalPhysMb / 1024).round() * 5 ~/ 8) * 1024;

/// What a holder that recorded no ceiling (an older checkout's tool) is
/// booked at: the largest ceiling of any kind.
const int kUnknownHolderCapMb = 16384;

/// Why a run with a [needMb] ceiling may not start next to holders booked at
/// [heldCapsMb] within [budgetMb], or null when it fits. A run on an idle
/// machine always starts, even one whose ceiling alone exceeds the budget.
String? heavyBudgetBlocker({
  required int needMb,
  required List<int> heldCapsMb,
  required int budgetMb,
}) {
  if (heldCapsMb.isEmpty) return null;
  final int booked = heldCapsMb.fold(0, (int a, int b) => a + b);
  if (booked + needMb <= budgetMb) return null;
  return 'memory budget: $booked MB booked + $needMb MB > $budgetMb MB';
}

/// A waiter ahead in the queue, as a later waiter sees it: what it books
/// (null: an older checkout's tool recorded none) and when it queued.
typedef HeavyEarlier = ({int? bookedMb, int enqueuedUs});

/// Whether a queued run booking [needMb] may take a free slot ahead of the
/// [earlier] waiters (oldest first, not empty) -- 2026-11-11: a 7.5 GB test
/// at the head that did not fit the budget kept seven 2 GB `dart test` runs
/// waiting behind it with two of three slots idle.
///
/// Only past waiters that cannot start right now: each one's booking is known
/// and does not fit next to the [holders]. And only while the head keeps its
/// place: the runs that started after the head queued (those that went ahead,
/// and analyze runs, which never queue) plus this one must leave the head's
/// booking free, so the head starts as soon as the runs that were there
/// before it are done -- going ahead never delays it.
bool heavyMayGoAhead({
  required int needMb,
  required List<HeavyEarlier> earlier,
  required List<HeavyHolder> holders,
  required int? budgetMb,
}) {
  // No budget: slots alone pace the runs and the head takes the free one.
  if (budgetMb == null || earlier.isEmpty) return false;
  final List<int> held = <int>[for (final HeavyHolder h in holders) h.bookedMb];
  for (final HeavyEarlier e in earlier) {
    final int? booked = e.bookedMb;
    if (booked == null) return false;
    if (heavyBudgetBlocker(
          needMb: booked,
          heldCapsMb: held,
          budgetMb: budgetMb,
        ) ==
        null) {
      return false;
    }
  }
  final HeavyEarlier head = earlier.first;
  int sinceHeadQueued = 0;
  for (final HeavyHolder h in holders) {
    if (h.startedAtMs * 1000 > head.enqueuedUs) sinceHeadQueued += h.bookedMb;
  }
  return sinceHeadQueued + needMb <= budgetMb - head.bookedMb!;
}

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

/// One held slot, as its holder recorded it.
class HeavyHolder {
  const HeavyHolder({
    required this.slot,
    required this.pid,
    required this.startedAtMs,
    required this.label,
    required this.cwd,
    this.capMb,
    this.kind,
  });

  final int slot;
  final int pid;
  final int startedAtMs;
  final String label;
  final String cwd;

  /// The memory the holder booked (its need's [HeavyNeed.bookedMb], which is
  /// its ceiling except for analyze); null when it recorded none.
  final int? capMb;

  /// The [HeavyKind] name of the run; null when an older tool wrote none.
  final String? kind;

  /// What this holder counts against the budget.
  int get bookedMb => capMb ?? kUnknownHolderCapMb;

  Map<String, Object> toJson() => <String, Object>{
    'pid': pid,
    'startedAt': startedAtMs,
    'label': label,
    'cwd': cwd,
    if (capMb != null) 'capMb': capMb!,
    if (kind != null) 'kind': kind!,
  };

  static HeavyHolder? fromJson(int slot, Object? json) {
    if (json is! Map) return null;
    final Object? pid = json['pid'];
    final Object? at = json['startedAt'];
    if (pid is! int || at is! int) return null;
    return HeavyHolder(
      slot: slot,
      pid: pid,
      startedAtMs: at,
      label: '${json['label'] ?? ''}',
      cwd: '${json['cwd'] ?? ''}',
      capMb: json['capMb'] is int ? json['capMb'] as int : null,
      kind: json['kind'] is String ? json['kind'] as String : null,
    );
  }
}

/// True when [peakMb] means the run hit its [capMb] (allocations near the
/// ceiling fail, so the peak stops just short of it).
bool heavyCapHit(int peakMb, int capMb) => peakMb >= capMb - 64;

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
const Set<String> _dartTestBareFlags = <String>{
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
    if (_dartTestBareFlags.contains(flag) && eq < 0) {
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
