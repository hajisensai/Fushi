// The resident heavy-work scheduler (docs/specs/2026-11-30-compute-
// scheduler-redesign.md).
//
//   dart tool/sched.dart serve --state=<dir> [--hash=<h>] [--env=K=V ...]
//       Runs the daemon (clients start it this way, from a compiled kernel
//       file, detached: sched/sched_launch.dart). Exits 3 when another
//       daemon already holds <state>/daemon.lock.
//   dart tool/sched.dart status
//       Prints the running daemon's view (nodes, running tasks, queue).
//   dart tool/sched.dart stop
//       Asks the running daemon to retire: it admits nothing new, finishes
//       what is in flight and exits.
//   dart tool/sched.dart ensure
//       Connects, starting the daemon when none runs, prints its pid, exits.

import 'dart:async';
import 'dart:io';

import 'sched/sched_client.dart';
import 'sched/sched_daemon.dart';
import 'sched/sched_launch.dart';
import 'test_flow/bounded_log.dart';

Future<void> main(List<String> args) async {
  final String verb = args.isEmpty ? 'status' : args.first;
  switch (verb) {
    case 'serve':
      exit(await _serve(args.skip(1).toList()));
    case 'status':
      final SchedClient? c = await schedConnectExisting(purpose: 'status');
      if (c == null) {
        stdout.writeln('scheduler: not running');
        exit(0);
      }
      final SchedStatus s = await c.status();
      s.lines.forEach(stdout.writeln);
      await c.close();
      exit(0);
    case 'stop':
      final SchedEndpoint? ep = SchedEndpoint.read(schedStateDir());
      final int? daemon = await schedRetireExisting();
      if (daemon == null || ep == null) {
        stdout.writeln('scheduler: not running');
        exit(0);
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
      final SchedEndpoint? ep = SchedEndpoint.read(schedStateDir());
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
  String hash = 'dev';
  final Map<String, String> env = Map<String, String>.of(Platform.environment);
  for (final String a in args) {
    if (a.startsWith('--state=')) {
      state = a.substring('--state='.length);
    } else if (a.startsWith('--hash=')) {
      hash = a.substring('--hash='.length);
    } else if (a.startsWith('--env=')) {
      final String kv = a.substring('--env='.length);
      final int eq = kv.indexOf('=');
      if (eq > 0) env[kv.substring(0, eq)] = kv.substring(eq + 1);
    } else {
      stderr.writeln('sched serve: unknown argument $a');
      return 64;
    }
  }
  final Directory stateDir = state == null
      ? schedStateDir(env)
      : Directory(state);
  env['FUSHI_HEAVY_DIR'] = stateDir.parent.path;
  final SchedDaemon daemon = SchedDaemon(
    stateDir: stateDir,
    environment: env,
    hash: hash,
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
