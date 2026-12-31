// The resident heavy-work scheduler (docs/specs/2026-11-30-compute-
// scheduler-redesign.md).
//
//   dart tool/sched.dart serve --state=<dir> [--resources=<dir>]
//         [--hash=<h>] [--heavy=<dir>] [--idle-exit-s=<n>] [--private]
//         [--env=K=V ...]
//       --heavy: where the machine's slot / grant files live (default: the
//       state's parent); a private daemon (sched_launch.dart schedScope)
//       has its own state but the machine's capacity files.
//       --private: a private daemon, which gives no work to other machines
//       (SchedDaemon.drivesRemotes; its clients hand such jobs to the
//       shared one).
//       Runs the daemon (clients start it this way, from a compiled kernel
//       file, detached, with the resources bundled next to it:
//       sched/sched_launch.dart). --resources may be left out only when run
//       from source (then this tool/ is it). Exits 3 when another daemon
//       already holds <state>/daemon.lock, 64 on bad arguments.
//   dart tool/sched.dart status
//       Prints the view of the daemon this checkout uses (nodes, running
//       tasks, queue): the shared one or its private one (schedScope).
//   dart tool/sched.dart stop
//       Asks that daemon to retire: it admits nothing new, finishes what is
//       in flight and exits.
//   dart tool/sched.dart ensure
//       Connects, starting the daemon when none runs, prints its pid, exits.

import 'dart:async';
import 'dart:io';

import 'sched/sched_client.dart';
import 'sched/sched_daemon.dart';
import 'sched/sched_launch.dart';
import 'sched/sched_remote.dart' show schedNoStepsLine;
import 'test_flow/bounded_log.dart';
import 'test_flow/step_processes.dart' show stepProcessesUnavailable;

Future<void> main(List<String> args) async {
  final String verb = args.isEmpty ? 'status' : args.first;
  switch (verb) {
    case 'serve':
      exit(await _serve(args.skip(1).toList()));
    case 'status':
      final SchedClient? c = await schedConnectExisting(purpose: 'status');
      if (c == null) {
        stdout.writeln('scheduler: not running');
        final String? noSteps = schedNoStepsLine(stepProcessesUnavailable());
        if (noSteps != null) stdout.writeln(noSteps);
        exit(0);
      }
      final SchedStatus s = await c.status();
      s.lines.forEach(stdout.writeln);
      await c.close();
      exit(0);
    case 'stop':
      final SchedEndpoint? ep = SchedEndpoint.read(
        schedScope(toolDir: schedToolDir()).stateDir,
      );
      final int? daemon = await schedRetireExisting();
      if (ep == null || (daemon == null && !await schedEndpointAnswers(ep))) {
        stdout.writeln('scheduler: not running');
        exit(0);
      }
      if (daemon == null) {
        stdout.writeln(
          'scheduler (pid ${ep.pid}, generation ${ep.generation}) does not '
          'retire for this checkout; see its daemon.log',
        );
        exit(1);
      }
      stdout.writeln('scheduler (pid $daemon) retiring');
      final Stopwatch sw = Stopwatch()..start();
      while (await schedEndpointAnswers(ep)) {
        if (sw.elapsed > const Duration(seconds: 30)) {
          stdout.writeln(
            'scheduler (pid $daemon) still finishing work in flight; it '
            'exits when that is done',
          );
          exit(0);
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      stdout.writeln('scheduler (pid $daemon) stopped');
      exit(0);
    case 'ensure':
      final SchedClient c = await SchedClient.connect(
        purpose: 'ensure',
        log: stderr.writeln,
      );
      final SchedEndpoint? ep = SchedEndpoint.read(
        schedScope(toolDir: schedToolDir()).stateDir,
      );
      stdout.writeln('scheduler pid ${ep?.pid ?? '?'}');
      await c.close();
      exit(0);
    default:
      stderr.writeln('usage: dart tool/sched.dart serve|status|stop|ensure');
      exit(64);
  }
}

Future<int> _serve(List<String> args) async {
  String? state;
  String? resources;
  String? heavy;
  Duration? idleExit;
  bool private = false;
  bool released = false;
  String hash = 'dev';
  final List<String> bad = <String>[];
  final Map<String, String> env = Map<String, String>.of(Platform.environment);
  for (final String a in args) {
    if (a.startsWith('--state=')) {
      state = a.substring('--state='.length);
    } else if (a.startsWith('--resources=')) {
      resources = a.substring('--resources='.length);
    } else if (a.startsWith('--heavy=')) {
      heavy = a.substring('--heavy='.length);
    } else if (a.startsWith('--idle-exit-s=')) {
      final int? s = int.tryParse(a.substring('--idle-exit-s='.length));
      if (s == null || s <= 0) {
        bad.add('sched serve: bad $a');
      } else {
        idleExit = Duration(seconds: s);
      }
    } else if (a == '--private') {
      private = true;
    } else if (a == '--released') {
      released = true;
    } else if (a.startsWith('--hash=')) {
      hash = a.substring('--hash='.length);
    } else if (a.startsWith('--env=')) {
      final String kv = a.substring('--env='.length);
      final int eq = kv.indexOf('=');
      if (eq > 0) env[kv.substring(0, eq)] = kv.substring(eq + 1);
    } else {
      bad.add('sched serve: unknown argument $a');
    }
  }
  final Directory stateDir =
      (state == null ? schedStateDir(env) : Directory(state)).absolute;
  // A daemon started detached (WMI on Windows) has no stderr anyone reads:
  // a refusal to start goes to daemon.log too.
  int refuse(String why) {
    stderr.writeln(why);
    try {
      stateDir.createSync(recursive: true);
      appendBoundedLog(
        File('${stateDir.path}/daemon.log'),
        '${DateTime.now().toIso8601String()} not started: $why\n',
      );
    } on FileSystemException {
      // stderr has it.
    }
    return 64;
  }

  if (bad.isNotEmpty) return refuse(bad.join('; '));
  if (resources == null) {
    // From source (`dart tool/sched.dart serve`): this script's tool/. A
    // kernel under bin/ is always given --resources by its launcher.
    final String script = Platform.script.toFilePath();
    if (!script.endsWith('.dart')) {
      return refuse('sched serve: --resources=<dir> is required');
    }
    resources = File(script).absolute.parent.path;
  }
  final SchedResources loaded;
  try {
    loaded = SchedResources.load(resources);
  } on StateError catch (e) {
    return refuse(e.message);
  }
  final Directory heavyDir = heavy == null
      ? stateDir.parent
      : Directory(heavy).absolute;
  // The daemon names its state in its own environment (SchedDaemon.env);
  // [env] stays what it was started with (SchedDaemon.launchEnv).
  final SchedDaemon daemon = SchedDaemon(
    stateDir: stateDir,
    heavyDir: heavyDir,
    idleExit: idleExit ?? kSchedIdleExit,
    environment: env,
    hash: hash,
    resources: loaded,
    drivesRemotes: !private,
    released: released,
  );
  final Completer<int> exitCode = Completer<int>();
  runZonedGuarded(
    () async {
      try {
        await daemon.start();
      } on SchedDaemonLocked catch (e) {
        stderr.writeln('$e');
        exitCode.complete(3);
        return;
      }
      await daemon.done;
      if (!exitCode.isCompleted) exitCode.complete(0);
    },
    (Object e, StackTrace st) {
      // An error no handler caught: written down, never silently dropped;
      // the daemon keeps serving (every request path ends its own work).
      try {
        appendBoundedLog(
          File('${stateDir.path}/daemon.log'),
          '${DateTime.now().toIso8601String()} uncaught: $e\n$st\n',
        );
      } on FileSystemException {
        stderr.writeln('sched: uncaught: $e\n$st');
      }
    },
  );
  return exitCode.future;
}
