// A test run that stops making progress while a suite is loading is cut off
// after minutes, not after the half hour heavy.dart's CPU-idle limit takes,
// and the suites it had not finished are run once more.
//
// "No progress" is two things at once: the runner reports no event, and the
// run's process tree uses no CPU. A load that is merely slow (a cold compile
// on a machine out of memory went 13 minutes without an event, 2026-11-29)
// still burns CPU and is left alone; the hang this is for used none.
//
// Why (2026-11-29): a packages/fushi_engine run sat in one suite's loading
// stage for 30 minutes until tool/heavy.dart ended it as idle; the suite was
// green alone and the whole package green on the next run. Nothing named the
// suite, and the slot was held the whole time. The runner's JSON events say
// exactly which suites are loading (`loading <path>` tests) and when the
// last event came, so every local runner that reads them watches for this:
// tool/heavy.dart (through `--file-reporter json:`), tool/pre_push_check.dart
// and tool/flutter_test_failures.dart.
//
// A test that hangs after its suite has loaded is the other half
// ([kTestHungLimit]): flutter's own timeout for a widget test is ten minutes,
// and one that waited for an answer nobody gave held the only slot of its
// machine for all of them, eleven jobs behind it (2026-12-31). Its
// flutter_tester is ended: that is a failure of that test, by name, and the
// run goes on with the other suites. Nothing is retried.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'flutter_test_failure_filter.dart';
import 'pre_push_selection.dart' show descendantPids;

/// No reporter event and no CPU work for this long while a suite is
/// loading: the load is stuck. (heavy.dart's own limit for a tree that uses no
/// CPU is 30 minutes, whatever it is doing.)
const Duration kSuiteLoadStallLimit = Duration(minutes: 6);

/// The same of a test that is running: it hangs. Longer than any test waits
/// for a clock alone.
const Duration kTestHungLimit = Duration(minutes: 4);

/// CPU time the run's tree has to use within [kSuiteLoadWorkWindow] to count
/// as working: a compiler that is paging still does; idle VMs' timers stay
/// far below it.
const Duration kSuiteLoadWorkCpu = Duration(seconds: 1);
const Duration kSuiteLoadWorkWindow = Duration(minutes: 1);

/// Follows a JSON reporter stream: which suites are loading, which have run
/// to the end, when the last event came.
class SuiteLoadWatch {
  SuiteLoadWatch({
    this.limit = kSuiteLoadStallLimit,
    this.hungLimit = kTestHungLimit,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _lastEvent = _lastReport = _now();
  }

  final Duration limit;
  final Duration hungLimit;
  final DateTime Function() _now;
  late DateTime _lastEvent;
  late DateTime _lastReport;
  bool _failed = false;

  /// Recovery must never trade a reported test error for a green rerun.
  bool get reportedFailure => _failed;

  /// No captured stdout, test names or exception text in hosted progress.
  /// Only print suite paths and counts when the reporter has gone quiet.
  String? quietProgress(Duration threshold) {
    final Duration silence = _now().difference(_lastReport);
    if (silence < threshold) return null;
    final Set<String> paths = <String>{
      for (final int id in _active)
        if (_suitePaths[_testSuite[id]] case final String path) path,
    };
    return 'No reporter event for ${silence.inSeconds}s: '
        'done=$_reportedDone, completed=${_done.values.fold<int>(0, (int a, int b) => a + b)}, '
        'loading=${_loadingTests.length}, active suites=${jsonEncode(paths.take(8).toList())}';
  }

  final Map<int, String> _suitePaths = <int, String>{};
  final Map<int, int> _testSuite = <int, int>{};
  final Map<int, String> _loadingTests = <int, String>{};
  final Map<int, String> _testNames = <int, String>{};
  final Set<int> _active = <int>{};
  final Set<int> _failedLoads = <int>{};
  bool _reportedDone = false;
  final Map<int, int> _expected = <int, int>{};
  final Map<int, int> _done = <int, int>{};

  /// Feeds one line of the stream (non-JSON lines are ignored).
  void addLine(String line) {
    if (!line.startsWith('{')) return;
    final Object? event;
    try {
      event = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (event is! Map<String, Object?>) return;
    _lastEvent = _lastReport = _now();
    switch (event['type']) {
      case 'suite':
        final Object? suite = event['suite'];
        if (suite is Map<String, Object?> && suite['id'] is int) {
          _suitePaths[suite['id']! as int] = '${suite['path']}';
        }
      case 'group':
        final Object? group = event['group'];
        if (group is Map<String, Object?> &&
            group['parentID'] == null &&
            group['suiteID'] is int) {
          _expected[group['suiteID']! as int] =
              (group['testCount'] as num?)?.toInt() ?? 0;
        }
      case 'testStart':
        final Object? test = event['test'];
        if (test is! Map<String, Object?> || test['id'] is! int) return;
        final int id = test['id']! as int;
        _active.add(id);
        final int? suite = test['suiteID'] as int?;
        if (suite != null) _testSuite[id] = suite;
        final String name = _testNames[id] = '${test['name']}';
        if (name.startsWith('loading ')) {
          _loadingTests[id] =
              _suitePaths[suite] ?? name.substring('loading '.length);
        }
      case 'error':
        _failed = true;
        final Object? id = event['testID'];
        if (id is int &&
            event['isFailure'] == false &&
            _loadingTests.containsKey(id) &&
            !_expected.containsKey(_testSuite[id])) {
          _failedLoads.add(id);
        }
      case 'done':
        _reportedDone = true;
      case 'testDone':
        if (event['result'] == 'failure' || event['result'] == 'error') {
          _failed = true;
        }
        final Object? id = event['testID'];
        if (id is! int) return;
        _active.remove(id);
        _testNames.remove(id);
        _failedLoads.remove(id);
        if (_loadingTests.remove(id) != null) return;
        if (event['hidden'] == true) return;
        final int? suite = _testSuite[id];
        if (suite != null) _done[suite] = (_done[suite] ?? 0) + 1;
    }
  }

  /// A failed loader can leave its stream open forever. A still-running
  /// test, a second loader without an error or a partially run group means
  /// we cannot infer that only broken loaders remain.
  bool get _onlyFailedLoads =>
      !_reportedDone &&
      _active.isNotEmpty &&
      _active.every(_failedLoads.contains) &&
      _expected.entries.every((e) => (_done[e.key] ?? 0) == e.value);

  /// The run's tree did CPU work ([SuiteLoadGuard] reads it): a sign of
  /// life like an event.
  void noteWork() => _lastEvent = _now();

  /// This watch's clock.
  DateTime get now => _now();

  /// Suites whose load has started and not ended.
  List<String> get loading => _loadingTests.values.toSet().toList()..sort();

  /// The [loading] suites once neither an event nor [noteWork] has come for
  /// [limit]; empty before. With no test running and none loading it is the
  /// runner itself: before its first event, too (2026-12-31: one ran its build
  /// hooks and then did nothing, with no child, no CPU and no event, on the only
  /// slot of its machine). A compiler at work uses CPU ([noteWork]).
  List<String> stalled() => _now().difference(_lastEvent) < limit
      ? const <String>[]
      : _loadingTests.isNotEmpty
      ? loading
      : _active.isEmpty && !_reportedDone
      ? const <String>['(no suite: the runner itself)']
      : const <String>[];

  /// Nothing but a load can go on: no test runs, and the run is not over.
  bool get awaitsLoad =>
      !_reportedDone && _active.every(_loadingTests.containsKey);

  /// The tests that are running (`suite: name`) once neither an event nor
  /// [noteWork] has come for [hungLimit]; empty before.
  List<String> hung() => _now().difference(_lastEvent) < hungLimit
      ? const <String>[]
      : <String>[
          for (final int id in _active)
            if (!_loadingTests.containsKey(id))
              '${_suitePaths[_testSuite[id]] ?? '?'}: ${_testNames[id]}',
        ];

  /// Suites every test of which has completed.
  Set<String> get finished => <String>{
    for (final MapEntry<int, int> e in _expected.entries)
      if ((_done[e.key] ?? 0) >= e.value) ?_suitePaths[e.key],
  };

  /// The lines of [lines] (the stream this watch was fed) that belong to a
  /// [finished] suite: what a cut-off attempt contributes to the verdict.
  /// The rest -- suites still loading or mid-run -- is run again.
  List<String> finishedLines(Iterable<String> lines) {
    final Set<int> keep = <int>{
      for (final MapEntry<int, String> e in _suitePaths.entries)
        if (finished.contains(e.value)) e.key,
    };
    final List<String> out = <String>[];
    for (final String line in lines) {
      if (!line.startsWith('{')) continue;
      final Object? event;
      try {
        event = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (event is! Map<String, Object?>) continue;
      final int? suite = switch (event['type']) {
        'suite' => (event['suite'] as Map<String, Object?>?)?['id'] as int?,
        'group' =>
          (event['group'] as Map<String, Object?>?)?['suiteID'] as int?,
        'testStart' =>
          (event['test'] as Map<String, Object?>?)?['suiteID'] as int?,
        'testDone' || 'error' || 'print' => _testSuite[event['testID']],
        _ => null,
      };
      if (suite != null && keep.contains(suite)) out.add(line);
    }
    return out;
  }
}

/// [path] (as a reporter prints it: relative or absolute, either slash) is
/// the suite [file] (relative to the package).
bool sameSuite(String path, String file) {
  String norm(String p) => p.replaceAll(r'\', '/').toLowerCase();
  final String a = norm(path);
  final String b = norm(file);
  return a == b || a.endsWith('/$b') || b.endsWith('/$a');
}

/// What to run after a load stall: [files] without the suites that finished,
/// or null (the whole command again) when the run named no files or
/// directories were among them.
List<String>? rerunAfterLoadStall(List<String> files, Set<String> finished) {
  if (files.isEmpty || files.any((String f) => !f.endsWith('.dart'))) {
    return null;
  }
  return <String>[
    for (final String f in files)
      if (!finished.any((String done) => sameSuite(done, f))) f,
  ];
}

/// The verdict input of a run whose first attempt was cut off on a load
/// stall: the first attempt's finished suites ([firstFinishedLines]) plus
/// the retry. The cut-off attempt has no `done` event; the retry's decides
/// whether the harness finished, and an error in either makes it a failure.
FlutterTestRunSummary mergeAfterLoadStall(
  List<String> firstFinishedLines,
  FlutterTestRunSummary retry,
) {
  final FlutterTestRunSummary first = parseFlutterTestJsonEvents(
    firstFinishedLines,
  );
  return FlutterTestRunSummary(
    errors: <FlutterTestErrorEvent>[...first.errors, ...retry.errors],
    success: retry.success == null
        ? null
        : retry.success! && first.errors.isEmpty,
    testsCompleted: first.testsCompleted + retry.testsCompleted,
  );
}

/// The line every runner prints when it cuts a run off.
String loadStallMessage(
  List<String> suites,
  Duration limit, {
  bool again = false,
  String? lostCompiler,
}) =>
    '${lostCompiler == null ? '$kSuiteLoadStalled${again ? ' again' : ''}: '
              'no test event and no CPU use for ${limit.inMinutes} min' : '$kCompilerKilled${again ? ' again' : ''}: $lostCompiler'} '
    'while loading ${suites.isEmpty ? 'the first suite' : suites.join(', ')}'
    '${again ? '; not retried a second time' : '; ending the run and retrying once'}';

/// How a run is said to have been cut short (the start of an `infraError`):
/// without a verdict, and what the machine did, not the tests.
const String kCompilerKilled = 'compiler killed';
const String kSuiteLoadStalled = 'suite load stalled';
const List<String> kLocalRunLosses = <String>[
  kCompilerKilled,
  kSuiteLoadStalled,
];

/// Whether `flutter test` still has its compiler. It starts one
/// frontend_server, asks it for one suite after the other, and does not notice
/// when it goes: it waits for the answer for ever, with no child, no CPU and,
/// before the first suite, no event (2026-12-31: the kernel had ended five for
/// memory, up to 4.4 GB each). So this looks for it. Seen before and gone now,
/// while suites are still to be loaded and nothing else goes on: it was ended.
/// A compile that failed is no such case, flutter starts the next one at once.
class CompilerWatch {
  CompilerWatch({required bool Function() there, int? Function()? kills})
    : _there = there,
      _kills = kills,
      _before = kills?.call();
  final bool Function() _there;
  final int? Function()? _kills;
  final int? _before;
  bool _seen = false;
  bool _gone = false;

  /// How many processes the kernel ended for memory since this began.
  int get killed => switch ((_before, _kills?.call())) {
    (final int before, final int now) => now - before,
    _ => 0,
  };

  /// One look. Gone twice in a row and [idle]: true.
  bool lost({required bool idle}) {
    if (_there()) {
      _seen = true;
      return _gone = false;
    }
    final bool gone = idle && _seen;
    final bool again = gone && _gone;
    _gone = gone;
    return again;
  }
}

/// Whether a frontend_server runs under [root]; null where that is not looked
/// for: Windows ends nobody for memory, and says its command lines slowly.
CompilerWatch? compilerWatchOf(int root, {int? Function()? kills}) =>
    Platform.isWindows
    ? null
    : CompilerWatch(kills: kills, there: () => _compilerUnder(root));

bool _compilerUnder(int root) {
  try {
    final ProcessResult r = Process.runSync('ps', <String>[
      '-Ao',
      'pid=,ppid=,args=',
    ]);
    // Unreadable: nothing is judged by it.
    if (r.exitCode != 0) return true;
    final List<(int, int)> table = <(int, int)>[];
    final Set<int> compilers = <int>{};
    for (final String line in const LineSplitter().convert('${r.stdout}')) {
      final RegExpMatch? m = RegExp(
        r'^\s*(\d+)\s+(\d+)\s+(.*)$',
      ).firstMatch(line);
      if (m == null) continue;
      final int pid = int.parse(m[1]!);
      table.add((pid, int.parse(m[2]!)));
      if (m[3]!.contains('frontend_server')) compilers.add(pid);
    }
    return descendantPids(root, table).any(compilers.contains);
  } on ProcessException {
    return true;
  }
}

/// Checks a [SuiteLoadWatch] every [every] while a test process runs and
/// calls [onStall] once, with the suites, when its load has stalled.
///
/// [cpuTime] reads the CPU time the run's process tree has used so far (its
/// Windows job or Linux process group). Where there is
/// none (null: unsupported host) nothing is judged -- silence alone
/// does not tell a hung load from a slow one.
class SuiteLoadGuard {
  SuiteLoadGuard({
    required void Function(List<String> suites) onStall,
    required Duration? Function()? cpuTime,
    SuiteLoadWatch? watch,
    Duration every = const Duration(seconds: 10),
    bool enabled = true,
    this.recoverFailedLoads = false,
    this.onHung,
    this.compiler,
  }) : watch = watch ?? SuiteLoadWatch(),
       _cpuTime = cpuTime,
       _onStall = onStall {
    if (!enabled || cpuTime == null) return;
    _cpuMark = cpuTime();
    _cpuMarkAt = this.watch.now;
    _timer = Timer.periodic(every, (_) => check());
  }

  final SuiteLoadWatch watch;

  /// Whether the run still has its compiler ([CompilerWatch]).
  final CompilerWatch? compiler;

  /// How it was lost, with [stalledSuites] what it was to compile; null: it
  /// was not.
  String? lostCompiler;

  /// Told the tests that hang ([SuiteLoadWatch.hung]), once until something
  /// happens again.
  final void Function(List<String> tests)? onHung;
  bool _toldHung = false;

  /// Only the scheduler's per-file runner can recover unfinished files.
  final bool recoverFailedLoads;
  Duration? _stalledAfter;
  Duration get stalledAfter => _stalledAfter ?? watch.limit;
  final Duration? Function()? _cpuTime;
  final void Function(List<String> suites) _onStall;
  Timer? _timer;
  Duration? _cpuMark;
  late DateTime _cpuMarkAt;

  /// Whether anything is judged at all.
  bool get watching => _timer != null;

  /// One look (the timer's; tests call it).
  void check() {
    if (_timer == null || stalledSuites != null) return;
    final Duration? cpu = _cpuTime!();
    // Unreadable right now: no verdict on this look.
    if (cpu == null) {
      _cpuMark = null;
      return;
    }
    final Duration? mark = _cpuMark;
    final DateTime now = watch.now;
    bool failedLoadIdle = false;
    if (mark == null || cpu < mark) {
      // After a gap or a counter reset, prove a fresh idle interval.
      // Do not charge time we could not observe to a stalled loader.
      watch.noteWork();
      _cpuMark = cpu;
      _cpuMarkAt = now;
      return;
    } else if (cpu - mark >= kSuiteLoadWorkCpu) {
      watch.noteWork();
      _cpuMark = cpu;
      _cpuMarkAt = now;
    } else if (now.difference(_cpuMarkAt) >= kSuiteLoadWorkWindow) {
      // The entire measured idle window must follow the last event. A
      // loader may have failed minutes before other suites finish.
      failedLoadIdle =
          recoverFailedLoads &&
          watch._onlyFailedLoads &&
          !_cpuMarkAt.isBefore(watch._lastEvent);
      // Less than the threshold in a whole window: not work. Start the
      // next window, so that trickles do not add up over minutes.
      _cpuMark = cpu;
      _cpuMarkAt = now;
    }
    if (compiler?.lost(idle: watch.awaitsLoad && now != _cpuMarkAt) ?? false) {
      lostCompiler =
          'the frontend_server of this run is gone and flutter waits for it '
          '(the kernel ended ${compiler!.killed} process(es) for memory '
          'since the run began)';
      stalledSuites = watch.loading;
      _onStall(watch.loading);
      return;
    }
    final List<String> hung = watch.hung();
    if (hung.isEmpty) {
      _toldHung = false;
    } else if (!_toldHung) {
      _toldHung = true;
      onHung?.call(hung);
    }
    final List<String> suites = failedLoadIdle
        ? watch.loading
        : watch.stalled();
    if (failedLoadIdle) _stalledAfter = kSuiteLoadWorkWindow;
    if (suites.isEmpty) return;
    stalledSuites = suites;
    _onStall(suites);
  }

  /// The suites the run was cut off on; null while it has not been.
  List<String>? stalledSuites;

  void stop() => _timer?.cancel();
}

/// Whether a test argv loads its suites one by one, so that a silent loading
/// stage means a stuck load. `--experimental-faster-testing` (CI's shards)
/// compiles every suite of the run into one kernel first: minutes without an
/// event are its normal start.
bool loadsSuitesOneByOne(List<String> argv) =>
    !argv.contains('--experimental-faster-testing');

/// Follows a growing `--file-reporter json:` file into [guard] (for a runner
/// whose console output belongs to the caller): poll with [pump], call
/// [close] at the end.
class JsonReportTail {
  JsonReportTail(this.file, this.guard);

  final File file;
  final SuiteLoadGuard guard;
  int _offset = 0;
  String _partial = '';
  Timer? _timer;

  void start({Duration every = const Duration(seconds: 5)}) {
    _timer = Timer.periodic(every, (_) => pump());
  }

  /// Reads what the runner appended since the last poll. Runs on a timer
  /// in the middle of someone else's test run: a file that cannot be opened
  /// or read right now (mid-write, locked, the OS out of resources -- errno
  /// 1450 took tool/heavy.dart down from here, 2026-11-29) is the next
  /// poll's, never an error of the run.
  void pump() {
    RandomAccessFile? raf;
    try {
      if (!file.existsSync()) return;
      raf = file.openSync();
      final int length = raf.lengthSync();
      if (length <= _offset) return;
      raf.setPositionSync(_offset);
      final List<int> bytes = raf.readSync(length - _offset);
      _offset = length;
      final List<String> lines =
          '$_partial${utf8.decode(bytes, allowMalformed: true)}'.split('\n');
      _partial = lines.removeLast();
      lines.forEach(guard.watch.addLine);
    } on FileSystemException {
      // Next poll.
    } finally {
      try {
        raf?.closeSync();
      } on FileSystemException {
        // Nothing to do about a handle the OS will not close.
      }
    }
  }

  void close() {
    _timer?.cancel();
    guard.stop();
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // A leftover temp file is harmless.
    }
  }
}

/// `(pid, parent pid)` of every process on this machine; empty when unreadable.
List<(int, int)> processTable() {
  try {
    final ProcessResult r = Platform.isWindows
        ? Process.runSync('powershell', <String>[
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'''Get-CimInstance Win32_Process | ForEach-Object { "$($_.ProcessId) $($_.ParentProcessId)" }''',
          ])
        : Process.runSync('ps', <String>['-Ao', 'pid=,ppid=']);
    if (r.exitCode != 0) return const <(int, int)>[];
    return <(int, int)>[
      for (final String line in const LineSplitter().convert(
        r.stdout as String,
      ))
        if (RegExp(r'^\s*(\d+)\s+(\d+)\s*$').firstMatch(line)
            case final RegExpMatch m)
          (int.parse(m.group(1)!), int.parse(m.group(2)!)),
    ];
  } on ProcessException {
    return const <(int, int)>[];
  }
}

/// The line a runner prints when it ends the testers of tests that hang.
String testHungMessage(List<String> tests, Duration limit, int ended) =>
    'test hung: no test event and no CPU use for ${limit.inMinutes} min in '
    '${tests.join(', ')}; '
    '${ended == 0 ? 'it has no process of its own to end' : 'ended its flutter_tester: that fails it, the run goes on'}';

/// Kills the flutter_testers under [root], and says how many. `flutter test`
/// reports the test each of them was in as failed and goes on. None: a
/// `dart test`, whose suites are isolates of one process.
int endTestersUnder(int root) {
  final Set<int> testers = _testers();
  int ended = 0;
  if (testers.isEmpty) return ended;
  for (final int pid in descendantPids(root, processTable())) {
    // Not SIGKILL: flutter takes that for its own (flutter_tester_device.dart),
    // and says nothing of it.
    if (testers.contains(pid) && Process.killPid(pid)) {
      ended++;
    }
  }
  return ended;
}

/// The pids of this machine's flutter_testers; empty when unreadable.
Set<int> _testers() {
  try {
    final ProcessResult r = Platform.isWindows
        ? Process.runSync('tasklist.exe', <String>[
            '/FI',
            'IMAGENAME eq flutter_tester.exe',
            '/FO',
            'CSV',
            '/NH',
          ])
        : Process.runSync('ps', <String>['-Ao', 'pid=,comm=']);
    if (r.exitCode != 0) return const <int>{};
    final RegExp one = Platform.isWindows
        ? RegExp(r'^"flutter_tester\.exe","(\d+)"', caseSensitive: false)
        : RegExp(r'^\s*(\d+)\s+(?:.*/)?flutter_tester$');
    return <int>{
      for (final String line in const LineSplitter().convert('${r.stdout}'))
        if (one.firstMatch(line.trimRight()) case final RegExpMatch m)
          int.parse(m[1]!),
    };
  } on ProcessException {
    return const <int>{};
  }
}

/// Kills the process [root] and every descendant (flutter_tester,
/// frontend_server, a shell's child, git push's ssh ...). By exact pid, never
/// by process name: dart.exe is also the IDE's analysis server.
///
/// The one implementation the tools under fushi/tool end a process tree
/// with (heavy.dart, pre_push_check.dart, flutter_test_failures.dart, the
/// dist workers); test/tools/suite_load_stall_test.dart keeps it the only
/// one.
void killProcessTree(int root) {
  if (Platform.isWindows) {
    // /T takes the whole tree.
    Process.runSync('taskkill.exe', <String>['/PID', '$root', '/T', '/F']);
    return;
  }
  for (final int pid in <int>[...descendantPids(root, processTable()), root]) {
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

/// [killProcessTree], and how many processes that was (one more read of the
/// process table first: taskkill's own output is localized).
int killProcessTreeCounted(int root) {
  final int count = descendantPids(root, processTable()).length + 1;
  killProcessTree(root);
  return count;
}
