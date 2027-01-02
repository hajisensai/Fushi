// The processes a tool starts for one step (a scheduler batch on this
// machine, a heavy run's command, a native library preparation), each tied
// to everything it starts in turn, so that nothing it leaves behind outlives
// it -- also when it ends by itself:
//
//   * Windows: each in a Job Object of its own (heavy_job.dart HeavyStepJob:
//     kill-on-close; with the step's memory ceiling when it has one), the
//     process created inside it (step_processes_windows.dart: CreateProcessW
//     with PROC_THREAD_ATTRIBUTE_JOB_LIST). Ending one terminates the job.
//   * POSIX (macOS, Linux): each in a process group of its own, started
//     through perl (`setpgrp(0, 0)`, then exec of the command: the group's id
//     is the process's pid). Ending one sends the whole group SIGTERM, gives
//     it [kStepTermGrace], then SIGKILL.
//
// Why: a `flutter test` started with a plain Process.start on macOS exits
// before its flutter_tester children at times; those were adopted by init and
// stayed for good (2026-12-02, about ten of 0.6-1.2 GB each on self-mac).
// Killing "the tree" only reached what was still a descendant at that
// moment, and nothing was collected after a normal end at all.
//
// perl rather than setsid(1): macOS has no setsid command, and perl is part
// of every macOS and mainstream Linux install. Where perl is missing a POSIX
// step does not start (ProcessException, [stepProcessesUnavailable] says
// why): never silently without a group.
//
// A process in a group of its own no longer gets the terminal's Ctrl-C (that
// goes to the foreground group, this tool's): while any group lives, SIGINT /
// SIGTERM / SIGHUP to this tool end every group first and then the tool
// (exit 128 + the signal), as the terminal's signal used to end them.
// Tools that exit() on their own while steps run call
// [endEveryStepProcessNow] first. The groups ignore SIGTTOU / SIGTTIN, so a
// command that sets terminal modes from what is now a background group is
// not stopped for it.
//
// Daemons a step starts to outlive it (POSIX): ending a step signals its own
// group and nothing else (kill(-pgid)), so what left the group is not hit.
// Checked against the sources (2026-12-02), no command-line matching here:
//
//   * Gradle daemon: it leaves on its own. DaemonMain.doAction calls
//     ProcessEnvironment.maybeDetachProcess() ("Detach the process from the
//     parent terminal/console") before daemonStarted() sends the client its
//     address (gradle/gradle 9a5654f4b9,
//     platforms/core-runtime/daemon-server/.../bootstrap/DaemonMain.java);
//     that is NativePlatformBackedProcessEnvironment.detachProcess ->
//     native-platform PosixProcessFunctions.detach -> setsid()
//     (gradle/native-platform 3b1f536851, native-platform/src/main/cpp/
//     posix.cpp). The client waits for that address, so once `gradlew`
//     returns the daemon is in a session -- and a group -- of its own, and
//     the step's end does not reach it. Only with native integration off
//     (org.gradle.native=false: UnsupportedEnvironment.maybeDetachProcess
//     returns false) does it stay in the step's group, and is then ended
//     with the step like any other leftover.
//   * Kotlin compile daemon: started by KotlinCompilerClient.startDaemon
//     with a plain ProcessBuilder.start() (JetBrains/kotlin 9d59942af7,
//     compiler/daemon/daemon-client/src/main/kotlin/KotlinCompilerClient.kt)
//     -- no setsid of its own, so it is in its starter's group. Its starter
//     is the Kotlin Gradle plugin inside the Gradle daemon, which setsid'd
//     above: not the step's group either. Only a build that ran inside the
//     step's own processes (`--no-daemon` building in the client JVM) starts
//     it in the step's group, and that build's step ends it.
//
// On Windows the Job Object is kill-on-close for everything started inside
// it (Java's ProcessBuilder does not ask for breakaway): a daemon a step
// starts ends with the step there, as it did before this file.
//
// Why the Windows process is created in its job rather than started and
// then assigned (Process.start + AssignProcessToJobObject, until
// 2026-12-02): in between, the process already runs, and what it starts
// in that window -- cmd.exe (shellOnWindows) starting the real command, any
// launcher starting its worker -- is born outside the job; once the step's
// process exits normally, nothing ends those. Created with the job in its
// attribute list, the process is a member before its first instruction, so
// everything it ever starts is too. The alternative of letting children
// inherit a job does not fit a step: this tool would have to join the
// step's job first, and since a process cannot leave a job, it would sit in
// every step's kill-on-close job and end with the first. Dart's
// Process.start cannot pass the attribute, hence the FFI start (kernel32 /
// ntdll through dart:ffi + package:ffi, as heavy_job.dart does; no native
// library of our own) with Dart's own command-line quoting, flags and
// stdio semantics.
//
// Under tool/ Process.start is this file's alone (CreateProcessW
// step_processes_windows.dart's), and nothing ends processes by the
// momentary tree (killProcessTree): every other start goes through
// [StepProcesses] / [inStepProcesses] (test/tools/
// step_processes_guard_test.dart holds that, with the structural exceptions
// it names: detached starts, short probes).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'heavy_job.dart' show HeavyStepJob;
import 'step_processes_windows.dart' show startProcessInJob;

/// How long a POSIX group gets between SIGTERM and SIGKILL.
const Duration kStepTermGrace = Duration(seconds: 5);

const Duration _kStepPoll = Duration(milliseconds: 100);

/// What perl runs: a group of its own, terminal stops ignored, then the
/// command ($ARGV[0] the file, the rest its argv). A command that cannot be
/// executed exits 127, as a shell's does.
const String _kPerlGroup =
    r"$SIG{TTOU} = 'IGNORE'; $SIG{TTIN} = 'IGNORE'; "
    r'setpgrp(0, 0) or die "fushi step: setpgrp: $!\n"; '
    r'my $file = shift @ARGV; '
    r'exec {$file} @ARGV; '
    r'print STDERR "fushi step: cannot run $file: $!\n"; exit 127;';

/// Why this machine cannot start step processes, or null when it can
/// (POSIX: perl not found on PATH). The one test of it: the local batches
/// (sched_local_runner.dart), the remote nodes' local ends (ssh, git push:
/// sched_remote_ssh.dart, through [StepProcesses.start]'s
/// ProcessException) and the scheduler's status
/// (sched_remote.dart schedNoStepsLine) all say this text.
String? stepProcessesUnavailable() {
  if (Platform.isWindows) return null;
  if (_posixPerl != null) return null;
  return 'this machine has no perl (none on PATH '
      '${Platform.environment['PATH']}, nor /usr/bin/perl), which every step '
      'process needs for its process group; install perl';
}

/// perl, looked up once on this tool's PATH.
final String? _posixPerl = Platform.isWindows
    ? null
    : _resolvePosix('perl', null, Platform.environment) ??
          (File('/usr/bin/perl').existsSync() ? '/usr/bin/perl' : null);

/// [exe] as execvp would find it with [environment]'s PATH, or null.
String? _resolvePosix(
  String exe,
  String? workingDirectory,
  Map<String, String> environment,
) {
  bool runnable(String path) {
    final FileStat st = FileStat.statSync(path);
    return st.type == FileSystemEntityType.file && st.mode & 0x49 != 0;
  }

  if (exe.contains('/')) {
    final String path = exe.startsWith('/')
        ? exe
        : '${workingDirectory ?? Directory.current.path}/$exe';
    return runnable(path) ? path : null;
  }
  for (final String dir in (environment['PATH'] ?? '/usr/bin:/bin').split(
    ':',
  )) {
    final String base = dir.isEmpty
        ? (workingDirectory ?? Directory.current.path)
        : dir;
    final String path = '$base/$exe';
    if (runnable(path)) return path;
  }
  return null;
}

/// Ends every step process of this tool still running, at once and
/// synchronously (POSIX: SIGTERM, the grace, SIGKILL): for a tool about to
/// exit() while steps run.
void endEveryStepProcessNow() {
  for (final _Unit u in <_Unit>[..._live]) {
    u.endNow();
  }
}

/// What this process has running where its end alone stops nothing (a job in
/// a mailbox, sched_session_queue.dart): called before it goes, by
/// [endToolNow].
final Set<Future<void> Function()> _elsewhere = <Future<void> Function()>{};

/// The longest a tool that was told to go stays for [_elsewhere].
const Duration kCallOffWithin = Duration(seconds: 15);

/// [callOff] runs before this tool goes, on a signal too (POSIX), until
/// [doneElsewhere].
void runsElsewhere(Future<void> Function() callOff) {
  _elsewhere.add(callOff);
  _watchSignals();
}

void doneElsewhere(Future<void> Function() callOff) {
  _elsewhere.remove(callOff);
  _unwatchSignals();
}

Future<Never>? _going;

/// Ends this tool with [code], all its step processes with it, once what it
/// has elsewhere is called off or [kCallOffWithin] is over.
Future<Never> endToolNow(int code) => _going ??= () async {
  try {
    await Future.wait(<Future<void>>[
      for (final Future<void> Function() f in _elsewhere.toList()) f(),
    ]).timeout(kCallOffWithin);
  } on Object {
    // Whoever it was left with ends it by itself in time.
  }
  endEveryStepProcessNow();
  exit(code);
}();

final Set<_Unit> _live = <_Unit>{};
List<StreamSubscription<ProcessSignal>>? _signalWatch;

void _track(_Unit u) {
  _live.add(u);
  _watchSignals();
}

void _watchSignals() {
  if (Platform.isWindows || _signalWatch != null) return;
  _signalWatch = <StreamSubscription<ProcessSignal>>[
    for (final ProcessSignal s in <ProcessSignal>[
      ProcessSignal.sigint,
      ProcessSignal.sigterm,
      ProcessSignal.sighup,
    ])
      s.watch().listen((ProcessSignal got) {
        final int code = 128 + got.signalNumber;
        if (_elsewhere.isNotEmpty) {
          unawaited(endToolNow(code));
          return;
        }
        endEveryStepProcessNow();
        exit(code);
      }),
  ];
}

void _untrack(_Unit u) {
  _live.remove(u);
  _unwatchSignals();
}

void _unwatchSignals() {
  if (_live.isNotEmpty || _elsewhere.isNotEmpty) return;
  final List<StreamSubscription<ProcessSignal>>? w = _signalWatch;
  _signalWatch = null;
  if (w != null) {
    for (final StreamSubscription<ProcessSignal> s in w) {
      unawaited(s.cancel());
    }
  }
}

/// Runs [body] with a [StepProcesses] of its own ([capMb] its ceiling) and
/// closes it after, also when [body] throws: whatever the processes [body]
/// started left behind ends with it. The form for a tool that starts one
/// command (or a few, one after another) and waits for it.
Future<T> inStepProcesses<T>(
  Future<T> Function(StepProcesses steps) body, {
  int? capMb,
}) async {
  final StepProcesses steps = StepProcesses(capMb: capMb);
  try {
    return await body(steps);
  } finally {
    await steps.close();
  }
}

/// The processes of one step. Every [start] puts its process (and all it
/// starts) in a unit of its own -- a Job Object on Windows, a process group
/// on POSIX -- which [end] ends whole: after a timeout, a cancel, and after
/// the process exited by itself (what it left behind).
class StepProcesses {
  /// [capMb]: the memory ceiling of each process's tree (Windows; null:
  /// none, and none under CI / FUSHI_HEAVY=off either).
  StepProcesses({this.capMb});

  final int? capMb;

  final Map<int, _Unit> _units = <int, _Unit>{};
  Duration? _retiredCpu;
  int? _retiredPeak;
  bool _closed = false;

  /// Starts [executable] in a unit of its own. [shellOnWindows]: through
  /// cmd.exe on Windows (flutter.bat); POSIX starts the file itself. [mode]:
  /// [ProcessStartMode.normal] or [ProcessStartMode.inheritStdio] (a step
  /// is never detached). Throws [ProcessException] when it cannot start
  /// (POSIX: also without perl; Windows: also without a job).
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool shellOnWindows = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    if (_closed) throw StateError('StepProcesses used after close()');
    if (mode != ProcessStartMode.normal &&
        mode != ProcessStartMode.inheritStdio) {
      throw ArgumentError.value(mode, 'mode', 'a step process is attached');
    }
    final _Unit u = Platform.isWindows
        ? await _WindowsUnit.start(
            capMb,
            executable,
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            includeParentEnvironment: includeParentEnvironment,
            shell: shellOnWindows,
            mode: mode,
          )
        : await _PosixUnit.start(
            executable,
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            includeParentEnvironment: includeParentEnvironment,
            mode: mode,
          );
    _units[u.process.pid] = u;
    _track(u);
    return u.process;
  }

  /// Ends [process] with everything it started that still runs; after it
  /// exited by itself, what it left behind. Completes once they are gone
  /// (POSIX: SIGTERM, [kStepTermGrace], SIGKILL). Safe to call again.
  Future<void> end(Process process) async {
    final _Unit? u = _units[process.pid];
    if (u == null || u.process != process) return;
    await u.end();
    if (_units[process.pid] != u) return;
    _units.remove(process.pid);
    final Duration? cpu = u.cpuTime();
    if (cpu != null) _retiredCpu = (_retiredCpu ?? Duration.zero) + cpu;
    final int? peak = u.peakMb();
    if (peak != null && (_retiredPeak == null || peak > _retiredPeak!)) {
      _retiredPeak = peak;
    }
    u.release();
    _untrack(u);
  }

  /// Ends every process of the step ([end]).
  Future<void> endAll() => Future.wait(<Future<void>>[
    for (final _Unit u in <_Unit>[..._units.values]) end(u.process),
  ]);

  /// Ends every process and releases the units; [start] refuses after it.
  Future<void> close() async {
    _closed = true;
    await endAll();
  }

  /// User and kernel time. Windows keeps job totals after exit. Linux
  /// samples the active process groups, including reaped child time, for
  /// the lifetime of their leaders. Missing samples are never zero CPU.
  Duration? Function()? get cpuTime {
    if (Platform.isWindows) return _cpuTime;
    if (Platform.isLinux) return _linuxCpuTime;
    return null;
  }

  Duration? _linuxCpuTime() {
    if (_units.isEmpty || _units.values.any((_Unit u) => u.exited)) return null;
    final int? hz = _linuxClockTicks;
    if (hz == null) return null;
    return linuxGroupCpuTime(Directory('/proc'), _units.keys.toSet(), hz);
  }

  Duration? _cpuTime() {
    Duration? sum = _retiredCpu;
    for (final _Unit u in _units.values) {
      final Duration? c = u.cpuTime();
      if (c != null) sum = (sum ?? Duration.zero) + c;
    }
    return sum;
  }

  /// The highest committed memory one process tree of the step reached, in
  /// MB; null where the OS does not say (POSIX).
  int? peakMb() {
    int? peak = _retiredPeak;
    for (final _Unit u in _units.values) {
      final int? p = u.peakMb();
      if (p != null && (peak == null || p > peak)) peak = p;
    }
    return peak;
  }
}

/// User and kernel time of every process this one has started and waited for,
/// and of those they waited for; null on Windows, where a step's job says it
/// ([StepProcesses.cpuTime]).
Duration? endedChildrenCpuTime() {
  if (Platform.isWindows) return null;
  // struct rusage: ru_utime and ru_stime first, each of seconds and
  // microseconds (the latter 32 bits wide on macOS).
  final Pointer<Int64> usage = calloc<Int64>(32);
  try {
    final int Function(int, Pointer<Int64>) get = DynamicLibrary.process()
        .lookupFunction<
          Int32 Function(Int32, Pointer<Int64>),
          int Function(int, Pointer<Int64>)
        >('getrusage');
    if (get(-1, usage) != 0) return null;
    return Duration(
      seconds: usage[0] + usage[2],
      microseconds: (usage[1] & 0xffffffff) + (usage[3] & 0xffffffff),
    );
  } finally {
    calloc.free(usage);
  }
}

// proc_pid_stat(5) expresses CPU time in userspace ticks. Read the
// host rate once, and only when a load watch actually requests a sample.
final int? _linuxClockTicks = _readClockTicks();

int? _readClockTicks() {
  try {
    final ProcessResult result = Process.runSync('getconf', <String>[
      'CLK_TCK',
    ]);
    if (result.exitCode != 0) return null;
    return int.tryParse(result.stdout.toString().trim());
  } on ProcessException {
    return null;
  }
}

/// Read a snapshot for the process groups created by this step. A leader
/// not yet through setpgrp, an inaccessible record or a disappearing group
/// makes this observation inconclusive. Other processes may exit mid-scan.
Duration? linuxGroupCpuTime(Directory proc, Set<int> groups, int hz) {
  if (groups.isEmpty || hz <= 0) return null;
  final Set<int> missing = groups.toSet();
  int ticks = 0;
  try {
    for (final FileSystemEntity entry in proc.listSync(followLinks: false)) {
      if (entry is! Directory) continue;
      final int? pid = int.tryParse(entry.path.split('/').last);
      if (pid == null) continue;
      final String stat;
      try {
        stat = File('${entry.path}/stat').readAsStringSync(encoding: latin1);
      } on PathNotFoundException {
        // A concurrent exit. A lost leader still fails the check below.
        continue;
      }
      // comm (field 2) can include spaces, newlines and closing parentheses.
      final int end = stat.lastIndexOf(') ');
      if (end < 0) return null;
      final List<String> fields = stat.substring(end + 2).split(' ');
      if (fields.length < 15) return null;
      final int? group = int.tryParse(fields[2]); // field 5: pgrp
      if (group == null) return null;
      if (!groups.contains(group)) continue;
      if (pid == group) missing.remove(pid);
      // Fields 14..17: utime, stime, cutime, cstime. Including waited-for
      // children keeps short compilers visible between two samples.
      for (int i = 11; i <= 14; i++) {
        final int? value = int.tryParse(fields[i]);
        if (value == null || value < 0) return null;
        ticks += value;
      }
    }
  } on FileSystemException {
    return null;
  }
  if (missing.isNotEmpty) return null;
  return Duration(microseconds: ticks * Duration.microsecondsPerSecond ~/ hz);
}

abstract class _Unit {
  _Unit(this.process) {
    unawaited(process.exitCode.then((_) => exited = true));
  }

  final Process process;
  bool exited = false;
  Future<void>? _ending;

  Future<void> end() => _ending ??= endOnce();

  Future<void> endOnce();

  void endNow();

  Duration? cpuTime() => null;

  int? peakMb() => null;

  void release() {}
}

class _WindowsUnit extends _Unit {
  _WindowsUnit(super.process, this.job);

  final HeavyStepJob job;

  static Future<_WindowsUnit> start(
    int? capMb,
    String executable,
    List<String> arguments, {
    required String? workingDirectory,
    required Map<String, String>? environment,
    required bool includeParentEnvironment,
    required bool shell,
    required ProcessStartMode mode,
  }) async {
    final HeavyStepJob? job =
        (capMb != null ? HeavyStepJob.open(capMb) : null) ??
        HeavyStepJob.openUncapped();
    if (job == null) {
      // Never silently without a job, as POSIX never runs without a group.
      throw ProcessException(
        executable,
        arguments,
        'Windows refused a Job Object for the step',
        2,
      );
    }
    try {
      return _WindowsUnit(
        startProcessInJob(
          job.handle,
          executable,
          arguments,
          workingDirectory: workingDirectory,
          environment: environment,
          includeParentEnvironment: includeParentEnvironment,
          runInShell: shell,
          mode: mode,
        ),
        job,
      );
    } catch (_) {
      job.close();
      rethrow;
    }
  }

  @override
  Future<void> endOnce() async => endNow();

  /// The process was created inside the job, and so was everything it
  /// started: terminating the job ends all of it, the process itself
  /// included while it runs.
  @override
  void endNow() => job.terminate();

  @override
  Duration? cpuTime() => job.cpuTime();

  @override
  int? peakMb() => job.peakMb();

  @override
  void release() => job.close();
}

class _PosixUnit extends _Unit {
  _PosixUnit(super.process);

  static Future<_PosixUnit> start(
    String executable,
    List<String> arguments, {
    required String? workingDirectory,
    required Map<String, String>? environment,
    required bool includeParentEnvironment,
    required ProcessStartMode mode,
  }) async {
    final String? perl = _posixPerl;
    if (perl == null) {
      throw ProcessException(
        executable,
        arguments,
        stepProcessesUnavailable()!,
        2,
      );
    }
    final String? file = _resolvePosix(
      executable,
      workingDirectory,
      includeParentEnvironment
          ? <String, String>{...Platform.environment, ...?environment}
          : environment ?? const <String, String>{},
    );
    if (file == null) {
      throw ProcessException(
        executable,
        arguments,
        'No such file or directory',
        2,
      );
    }
    return _PosixUnit(
      await Process.start(
        perl,
        <String>['-e', _kPerlGroup, '--', file, executable, ...arguments],
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
        mode: mode,
      ),
    );
  }

  /// The group's id: perl made the process its group's leader.
  int get pgid => process.pid;

  /// Sends [s] to the group, and to the process itself while it has not
  /// exited (until perl's setpgrp the group does not exist yet); whether
  /// anything got it.
  bool _signal(ProcessSignal s) {
    final bool group = Process.killPid(-pgid, s);
    final bool leader = !exited && process.kill(s);
    return group || leader;
  }

  @override
  Future<void> endOnce() async {
    if (!_signal(ProcessSignal.sigterm)) return;
    // Stopped members act on SIGTERM only once continued; SIGCONT doubles
    // as the "anyone left?" probe.
    final Stopwatch sw = Stopwatch()..start();
    while (_signal(ProcessSignal.sigcont)) {
      if (sw.elapsed >= kStepTermGrace) {
        _signal(ProcessSignal.sigkill);
        break;
      }
      await Future<void>.delayed(_kStepPoll);
    }
    // SIGKILL is not ignorable: wait for the members to be reaped.
    for (int i = 0; i < 50 && _signal(ProcessSignal.sigcont); i++) {
      await Future<void>.delayed(_kStepPoll);
    }
  }

  @override
  void endNow() {
    if (!_signal(ProcessSignal.sigterm)) return;
    final Stopwatch sw = Stopwatch()..start();
    while (_signal(ProcessSignal.sigcont)) {
      if (sw.elapsed >= kStepTermGrace) {
        _signal(ProcessSignal.sigkill);
        return;
      }
      sleep(_kStepPoll);
    }
  }
}
