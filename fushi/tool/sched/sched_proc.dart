// Process plumbing of the scheduler's batches on this machine
// (sched_local_runner.dart) and of the remote nodes' ssh steps
// (sched_remote_ssh.dart): the test environment, bash on Windows, collecting
// a child's output under a stall watchdog and a ceiling. Every one of those
// processes is started and ended through test_flow/step_processes.dart
// (StepProcesses), so ending one ends all it started, after a normal exit
// too. Unit-tested (test/tools/sched_worker_config_test.dart).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sched_worker_config.dart' show DistWorkerError;

/// Path characters per local `flutter test` process (cmd.exe stops at 8191).
const int kLocalMaxCommandChars = 6000;

/// bash for the worker-side scripts run on this machine: Git for Windows' own
/// on Windows (never the WSL `bash.exe` System32 may put first on PATH).
String distBashExecutable() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path'], stdoutEncoding: utf8, stderrEncoding: utf8).stdout}'
          .trim();
  // <Git>/mingw64/libexec/git-core -> <Git>/bin/bash.exe
  return '${File(exec).parent.parent.parent.path}/bin/bash.exe';
}

/// Proxy variables never reach a test process: CI has none, and a
/// `NO_PROXY=127.0.0.1` makes ffmpeg drop an explicit `-http_proxy`, which
/// turns the media relay tests red on a machine that only set a proxy for
/// GitHub. ssh workers get them only in the prepare step (prepareEnv).
const Set<String> kDistStrippedTestEnv = <String>{
  'HTTP_PROXY',
  'HTTPS_PROXY',
  'ALL_PROXY',
  'NO_PROXY',
};

/// [parent] without [kDistStrippedTestEnv] (case-insensitively).
Map<String, String> distTestEnvironment(Map<String, String> parent) =>
    <String, String>{
      for (final MapEntry<String, String> e in parent.entries)
        if (!kDistStrippedTestEnv.contains(e.key.toUpperCase())) e.key: e.value,
    };

/// Test processes per batch on a worker configured for [configured] (null:
/// flutter's default) when the caller capped them at [cap] (an explicit
/// `flutter test -j N` handed to dist_test): the lower of the two.
int? distEffectiveConcurrency(int? configured, int? cap) {
  if (cap == null) return configured;
  if (configured == null) return cap;
  return configured < cap ? configured : cap;
}

/// A prepare step that stopped making progress and was killed: silent for
/// its whole stall limit here (the link died without either end noticing),
/// past its ceiling, or ended by the worker's own watch
/// (tool/dist_test/worker_watch.sh, exit [kDistWorkerStalledExit]). A
/// failure of this worker, not "busy for now": it is dropped, not asked
/// again.
class DistWorkerStalled extends DistWorkerError {
  DistWorkerStalled(super.message, {super.waited});
}

/// This machine's own native library preparation (`tool/native_libs.ps1` /
/// `tool/native_libs.sh` through host_native_libs.dart, kind `local`): how
/// long it may print nothing, and how long it may take in all -- the limits
/// worker_prepare.sh gives its native phase, with the silence limit raised
/// because only output can be watched from here.
const Duration kDistLocalNativeStall = Duration(minutes: 20);
const Duration kDistLocalNativeCeiling = Duration(minutes: 90);

/// How long [collectDistProcess] waits for a process's stdout / stderr to
/// close once it exited: a grandchild that outlived it (or the kill) may
/// hold the pipes open, which must not turn into the silent hang the stall
/// watchdog exists for.
const Duration kDistPipeDrain = Duration(seconds: 10);

/// Collects [p]'s output and exit code. With [stallAfter], [kill] is called
/// once [p] printed nothing on stdout or stderr for that long (looked at
/// every quarter of it, at most every 5 s), and the result says `stalled`;
/// with [onceStreaming] the silence only counts from the first output on (a
/// step that reports as it goes when the far end can, and all at once at its
/// end when it cannot). With [ceiling], [kill] is called once [p] ran that
/// long whatever it printed, and the result says `overran`.
/// Once [p] exited, [afterExit] (StepProcesses.end) ends what it left
/// behind, so no survivor holds its pipes open; they then get
/// [kDistPipeDrain] to close, and what came by then is the output.
/// [heard] is called for every bit of output as it comes.
Future<({ProcessResult result, bool stalled, bool overran})> collectDistProcess(
  Process p, {
  Duration? stallAfter,
  bool onceStreaming = false,
  Duration? ceiling,
  required Future<void> Function() kill,
  Future<void> Function()? afterExit,
  void Function()? heard,
}) async {
  final Stopwatch quiet = Stopwatch()..start();
  bool stalled = false;
  bool overran = false;
  bool streaming = !onceStreaming;
  void end() => unawaited(
    kill().catchError((Object _) {
      // Already gone, or taskkill missing: the exit / drain below copes.
    }),
  );
  Timer? watchdog;
  if (stallAfter != null) {
    final Duration tick = stallAfter ~/ 4 < const Duration(seconds: 5)
        ? stallAfter ~/ 4
        : const Duration(seconds: 5);
    watchdog = Timer.periodic(tick, (Timer t) {
      if (!streaming || quiet.elapsed < stallAfter) return;
      t.cancel();
      stalled = true;
      end();
    });
  }
  final Timer? limit = ceiling == null
      ? null
      : Timer(ceiling, () {
          if (stalled) return;
          overran = true;
          end();
        });
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  Future<void> drain(Stream<List<int>> s, StringBuffer into) => s
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach((String chunk) {
        quiet.reset();
        streaming = true;
        into.write(chunk);
        heard?.call();
      });
  final Future<void> outDone = drain(p.stdout, out);
  final Future<void> errDone = drain(p.stderr, err);
  final int code = await p.exitCode;
  watchdog?.cancel();
  limit?.cancel();
  if (afterExit != null) await afterExit();
  try {
    await Future.wait(<Future<void>>[outDone, errDone]).timeout(kDistPipeDrain);
  } on TimeoutException {
    // Held open by a survivor (one outside [afterExit]'s reach): keep what
    // arrived.
  }
  return (
    result: ProcessResult(p.pid, code, out.toString(), err.toString()),
    stalled: stalled,
    overran: overran,
  );
}
