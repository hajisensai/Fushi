/// Workers of `tool/dist_test.dart`: the local checkout, and machines reached
/// over ssh. Config: `tool/dist_test/workers.local.json` (git-ignored; see
/// `workers.example.json` next to it).
///
/// Connections only ever go from this machine to a worker. Every ssh / git
/// call carries [kDistSshOptions], which turn off agent, X11 and port
/// forwarding: with agent forwarding on, an admin of the worker could use this
/// machine's agent to log in elsewhere as you.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dist_coverage.dart';
import 'dist_plan.dart';
import 'dist_results.dart';
import 'dist_snapshot.dart';
import 'flutter_sdk_executables.dart';
import 'heavy_budget.dart';
import 'heavy_history.dart';
import 'heavy_lease.dart';
import 'host_native_libs.dart';
import 'suite_load_stall.dart' show killProcessTree;

/// Options on every ssh connection (also used as `GIT_SSH_COMMAND` for the
/// snapshot push).
const List<String> kDistSshOptions = <String>[
  '-o', 'BatchMode=yes', //
  '-o', 'ForwardAgent=no',
  '-o', 'ForwardX11=no',
  '-o', 'ClearAllForwardings=yes',
  '-o', 'PermitLocalCommand=no',
  '-o', 'ConnectTimeout=15',
  '-o', 'ServerAliveInterval=15',
  '-o', 'ServerAliveCountMax=4',
];

/// Path characters per local `flutter test` process (cmd.exe stops at 8191).
const int kLocalMaxCommandChars = 6000;

/// The same on a remote Windows worker (worker_run.sh's `max_chars`; Git
/// Bash starts flutter without cmd.exe, so only Windows' 32767 cap applies).
const int kRemoteWindowsMaxCommandChars = 24000;

/// The ssh client for remote commands. On Windows the system OpenSSH
/// (native Win32 pipes): Git for Windows' msys `ssh.exe`, which PATH often
/// finds first, emulates select() over the pipes Dart hands it and stalled a
/// batch mid-line (the remote run had finished; the stream never arrived).
/// `FUSHI_DIST_SSH` overrides. The snapshot push keeps git's own ssh.
/// bash for the worker-side scripts run on this machine: Git for Windows' own
/// on Windows (never the WSL `bash.exe` System32 may put first on PATH).
String distBashExecutable() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  // <Git>/mingw64/libexec/git-core -> <Git>/bin/bash.exe
  return '${File(exec).parent.parent.parent.path}/bin/bash.exe';
}

String distSshExecutable([Map<String, String>? environment]) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String? override = env['FUSHI_DIST_SSH'];
  if (override != null && override.isNotEmpty) return override;
  if (Platform.isWindows) {
    final String system =
        '${env['SystemRoot'] ?? r'C:\Windows'}'
        r'\System32\OpenSSH\ssh.exe';
    if (File(system).existsSync()) return system;
  }
  return 'ssh';
}

/// The ssh program git uses for the snapshot push: `FUSHI_DIST_SSH` when set
/// (so a test transport carries both), otherwise git's own `ssh`.
String distGitSshProgram([Map<String, String>? environment]) {
  final String? override =
      (environment ?? Platform.environment)['FUSHI_DIST_SSH'];
  if (override != null && override.isNotEmpty) {
    // GIT_SSH_COMMAND goes through git's sh: forward slashes, quoted.
    return shellQuote(override.replaceAll('\\', '/'));
  }
  return 'ssh';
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

/// A remote checkout lock without a heartbeat for this long is taken over:
/// its coordinator died (worker_run.sh touches it every minute while a batch
/// runs, and no other step takes that long).
const int kDistLockStaleMinutes = 15;

/// How long one ask waits in a worker's own queue for its checkout
/// (tool/dist_test/worker_slot.sh `take`) before it comes back busy. Below
/// that script's PRESENT window plus the pause before the next ask, so a run
/// that keeps asking stays "asking right now" there and keeps its place.
const int kDistQueueWaitSeconds = 25;

/// A worker that turned a run down ([DistWorkerBusy]) is asked again this
/// long after the ask that it turned down began.
const Duration kDistBusyAskAgain = Duration(seconds: 30);

/// The least pause between two asks: what is left of [kDistBusyAskAgain]
/// after an ask that waited in the worker's queue
/// ([kDistQueueWaitSeconds]).
const Duration kDistQueueAskAgain = Duration(seconds: 3);

/// The pause before a worker that turned an ask down is asked again, by how
/// long that ask [waited] there. An ask that waited in the worker's queue
/// has spent the time already and comes back within worker_slot.sh's
/// PRESENT window, so its place is kept; one turned down at once (paused,
/// short of disk, a shim without the queue) gets the whole
/// [kDistBusyAskAgain] -- what a worker was configured to do says nothing
/// about what this ask did (2026-11-15: every such answer was asked again
/// after 3 s, an ssh connection each).
Duration distBusyPause(Duration waited) {
  final Duration left = kDistBusyAskAgain - waited;
  return left > kDistQueueAskAgain ? left : kDistQueueAskAgain;
}

/// How often a worker that gave its checkout up between two batches asks for
/// it back before it is dropped, one ask per [kDistBusyAskAgain] whether it
/// waited in the queue or was turned down at once (30 minutes): the runs
/// ahead of it are in the same queue, so only a hung one gets this far.
const int kDistResumeAsks = 60;

/// ssh's own exit code for connection-level failures.
const int kSshConnectionFailure = 255;

/// `worker_shim.sh`: the worker refuses work for now (paused by its owner,
/// low memory / disk). Not a failure of the batch.
const int kDistShimBusy = 75;

/// `worker_shim.sh`: the request itself is refused (unknown verb, bad
/// argument).
const int kDistShimRefused = 2;

/// The exit code a failed remote command meant, read back from the tag the
/// shim and the worker scripts put on the stderr line they turn work down
/// with (`busy: ` [kDistShimBusy], `error: ` [kDistShimRefused],
/// `toolchain: ` [kDistToolchainMissing]) when nothing came on stdout.
/// A Windows worker's sshd runs the shim through its account's shell, which
/// reports every failure as 1 (2026-10-30: the shim's exit 2 arrived as 1,
/// and a busy worker read as three red batches); the tag survives that.
int distRemoteExitCode(
  int exitCode, {
  required bool printedNothing,
  required String stderr,
}) {
  if (exitCode == 0 || !printedNothing) return exitCode;
  final String last = stderr.trim().split('\n').last.trim();
  if (last.startsWith('busy: ')) return kDistShimBusy;
  if (last.startsWith('toolchain: ')) return kDistToolchainMissing;
  if (last.startsWith('error: ')) return kDistShimRefused;
  return exitCode;
}

enum DistWorkerKind {
  /// This checkout, through the machine-wide heavy lease.
  local,

  /// A machine of your own reached by ssh with a normal shell.
  sshTrusted,

  /// Someone else's machine: the key is pinned to `worker_shim.sh` there
  /// (`restrict,command=`), so every request is one of the shim's verbs and
  /// the coordinator never gets a shell. Paths, PATH, proxy and limits are
  /// the owner's settings on that machine, not part of this config.
  sshShim,
}

class DistConfigError implements Exception {
  DistConfigError(this.message);
  final String message;
  @override
  String toString() => message;
}

class DistWorkerConfig {
  const DistWorkerConfig({
    required this.name,
    required this.kind,
    required this.platform,
    this.host,
    this.identity,
    this.workdir = 'fushi-dist/work',
    this.seedRepo,
    this.path = const <String>[],
    this.prepareEnv = const <String, String>{},
    this.concurrency,
    this.capabilities = const <String>{},
    this.slots = 1,
    this.nativePeer,
    this.slotIndex = 1,
  });

  final String name;
  final DistWorkerKind kind;
  final DistPlatform platform;

  /// `user@host` for ssh workers.
  final String? host;

  /// Private key for this worker only (`-i`, with `IdentitiesOnly=yes`).
  final String? identity;

  /// Checkout directory on the worker, relative to the remote home.
  final String workdir;

  /// Existing clone on the worker (relative to its home) whose objects seed a
  /// fresh [workdir] through `objects/info/alternates`, so the first push only
  /// sends what that clone lacks.
  final String? seedRepo;

  /// Entries prepended to the remote PATH (a non-interactive ssh shell does
  /// not read the login profile). `$HOME` is expanded remotely.
  final List<String> path;

  /// Extra environment for the prepare step only (pub get / native builds /
  /// hook downloads), e.g. a proxy. Tests run without it, as on CI.
  final Map<String, String> prepareEnv;

  /// `flutter test --concurrency`; null = flutter's default.
  final int? concurrency;
  final Set<String> capabilities;

  /// Independent checkouts on this machine, each running its own
  /// `flutter test`. One process compiles its suites one at a time (measured
  /// on the M4 Mac: ~1.4 s per suite whatever `--concurrency` is), so more
  /// processes is what uses more cores; they cannot share a checkout (they
  /// fight over build/native_assets). ssh workers only.
  final int slots;

  /// Primary slot's checkout (relative to the remote home) a secondary slot
  /// copies matching native libraries from instead of building them again.
  final String? nativePeer;

  /// Which of the machine's [slots] this is (1-based); the shim addresses its
  /// checkouts by it.
  final int slotIndex;

  /// Slot [index] (2..[slots]) of this machine: its own checkout next to the
  /// primary one, seeded from the primary's objects.
  DistWorkerConfig slot(int index) => DistWorkerConfig(
    name: '$name.$index',
    kind: kind,
    platform: platform,
    host: host,
    identity: identity,
    workdir: '$workdir-$index',
    seedRepo: workdir,
    path: path,
    prepareEnv: prepareEnv,
    concurrency: concurrency,
    capabilities: capabilities,
    nativePeer: workdir,
    slotIndex: index,
  );

  static final RegExp _name = RegExp(r'^[A-Za-z0-9_-]+$');
  static final RegExp _host = RegExp(r'^[A-Za-z0-9_.-]+@[A-Za-z0-9_.:-]+$');
  static final RegExp _relPath = RegExp(r'^[A-Za-z0-9_./-]+$');
  static final RegExp _pathEntry = RegExp(r'^[A-Za-z0-9_./$~-]+$');
  static final RegExp _envKey = RegExp(r'^[A-Z_][A-Z0-9_]*$');

  static DistWorkerConfig fromJson(Map<String, Object?> json) {
    String str(String key, {bool required = false}) {
      final Object? v = json[key];
      if (v is String) return v;
      if (required || v != null) {
        throw DistConfigError(
          'worker ${json['name']}: "$key" must be a '
          'string',
        );
      }
      return '';
    }

    final String name = str('name', required: true);
    if (!_name.hasMatch(name)) {
      throw DistConfigError('worker name "$name": use [A-Za-z0-9_-]');
    }
    final DistWorkerKind kind = switch (str('kind', required: true)) {
      'local' => DistWorkerKind.local,
      'ssh-trusted' => DistWorkerKind.sshTrusted,
      'ssh-shim' => DistWorkerKind.sshShim,
      final String other => throw DistConfigError(
        'worker $name: unknown kind "$other" (local / ssh-trusted / ssh-shim)',
      ),
    };
    final DistPlatform platform = switch (str('os', required: true)) {
      'windows' => DistPlatform.windows,
      'macos' => DistPlatform.macos,
      'linux' => DistPlatform.linux,
      final String other => throw DistConfigError(
        'worker $name: unknown os "$other" (windows / macos / linux)',
      ),
    };
    if (kind == DistWorkerKind.sshShim) {
      for (final String key in <String>[
        'workdir',
        'seedRepo',
        'path',
        'prepareEnv',
      ]) {
        if (json.containsKey(key)) {
          throw DistConfigError(
            'worker $name: "$key" is the machine owner\'s setting on an '
            'ssh-shim worker (~/.fushi-worker), not part of this config',
          );
        }
      }
    }
    if (kind == DistWorkerKind.sshShim &&
        ((json['capabilities'] as List<Object?>?) ?? const <Object?>[])
            .contains(kDistItestCapability)) {
      // The shim runs unit tests only (worker_run.sh is reached with a
      // numeric concurrency); integration tests build and launch the app on
      // the machine's desktop, which is not what its owner signed up for.
      throw DistConfigError(
        'worker $name: "$kDistItestCapability" is for your own machines '
        '(kind "local" or "ssh-trusted"), not an ssh-shim worker',
      );
    }
    if (platform == DistPlatform.linux &&
        ((json['capabilities'] as List<Object?>?) ?? const <Object?>[])
            .contains(kDistItestCapability)) {
      // Integration tests build and drive the desktop app: Windows through
      // tool/run_windows_itest.ps1, macOS in worker_run.sh's itest mode.
      // Neither exists for a (headless) Linux worker.
      throw DistConfigError(
        'worker $name: "$kDistItestCapability" runs on Windows and macOS '
        'workers only',
      );
    }
    if (kind == DistWorkerKind.sshTrusted && platform == DistPlatform.windows) {
      throw DistConfigError(
        'worker $name: a Windows worker is reached through the shim '
        '(kind "ssh-shim"; Windows sshd does not give a POSIX shell)',
      );
    }
    String? host;
    if (kind != DistWorkerKind.local) {
      host = str('host', required: true);
      if (!_host.hasMatch(host)) {
        throw DistConfigError('worker $name: host must be user@host');
      }
    }
    final String workdir = json['workdir'] == null
        ? 'fushi-dist/work'
        : str('workdir');
    final String seed = str('seedRepo');
    for (final String p in <String>[workdir, if (seed.isNotEmpty) seed]) {
      if (!_relPath.hasMatch(p) || p.split('/').contains('..')) {
        throw DistConfigError(
          'worker $name: "$p" must be a plain path '
          'relative to the remote home',
        );
      }
    }
    final List<String> path = <String>[
      for (final Object? e in (json['path'] as List<Object?>?) ?? <Object?>[])
        e is String && _pathEntry.hasMatch(e)
            ? e
            : throw DistConfigError('worker $name: bad path entry "$e"'),
    ];
    final Map<String, String> prepareEnv = <String, String>{};
    final Object? env = json['prepareEnv'];
    if (env is Map<String, Object?>) {
      for (final MapEntry<String, Object?> e in env.entries) {
        if (!_envKey.hasMatch(e.key) || e.value is! String) {
          throw DistConfigError('worker $name: bad prepareEnv "${e.key}"');
        }
        prepareEnv[e.key] = e.value! as String;
      }
    }
    final Object? concurrency = json['concurrency'];
    if (concurrency != null && (concurrency is! int || concurrency < 1)) {
      throw DistConfigError('worker $name: concurrency must be >= 1');
    }
    final Object? slots = json['slots'];
    if (slots != null && (slots is! int || slots < 1 || slots > 8)) {
      throw DistConfigError('worker $name: slots must be 1..8');
    }
    if (kind == DistWorkerKind.local && slots != null && slots != 1) {
      throw DistConfigError('worker $name: a local worker has one slot');
    }
    final String identity = str('identity');
    return DistWorkerConfig(
      name: name,
      kind: kind,
      platform: platform,
      host: host,
      identity: identity.isEmpty ? null : identity,
      workdir: workdir,
      seedRepo: seed.isEmpty ? null : seed,
      path: path,
      prepareEnv: prepareEnv,
      concurrency: concurrency as int?,
      capabilities: <String>{
        for (final Object? c
            in (json['capabilities'] as List<Object?>?) ?? <Object?>[])
          if (c is String) c,
      },
      slots: (slots as int?) ?? 1,
    );
  }
}

/// Reads `{"workers": [...]}`.
List<DistWorkerConfig> readDistWorkers(String text) {
  final Object? decoded = jsonDecode(text);
  final Object? workers = decoded is Map<String, Object?>
      ? decoded['workers']
      : null;
  if (workers is! List<Object?>) {
    throw DistConfigError('expected {"workers": [...]}');
  }
  final List<DistWorkerConfig> configs = <DistWorkerConfig>[
    for (final Object? w in workers)
      w is Map<String, Object?>
          ? DistWorkerConfig.fromJson(w)
          : throw DistConfigError('worker entries must be objects'),
  ];
  final Set<String> names = <String>{};
  for (final DistWorkerConfig c in configs) {
    if (!names.add(c.name)) throw DistConfigError('duplicate worker ${c.name}');
  }
  if (configs
          .where((DistWorkerConfig c) => c.kind == DistWorkerKind.local)
          .length >
      1) {
    throw DistConfigError('at most one local worker');
  }
  return configs;
}

/// POSIX single-quote.
String shellQuote(String s) => "'${s.replaceAll("'", r"'\''")}'";

/// The raw result of one batch process.
class DistBatchRun {
  const DistBatchRun({
    required this.exitCode,
    required this.lines,
    this.infraError,
    this.busy,
    this.coverage = const <String>[],
  });

  final int exitCode;
  final List<String> lines;

  /// lcov texts of a `--coverage` batch (taken out of [lines]), one per
  /// `flutter test` process; unchecked worker data (dist_coverage.dart).
  final List<String> coverage;

  /// The run did not get a fair chance (connection lost, timed out, killed);
  /// the scheduler may hand the batch to another worker.
  final String? infraError;

  /// The worker turned the batch down before running it ([kDistShimBusy]):
  /// its owner paused it, or memory is short. Nothing ran.
  final String? busy;

  /// Paused by the owner: no point asking again during this run.
  bool get paused => busy != null && busy!.contains('paused');
}

/// Work `dist_test.dart` hands whole to one other machine, instead of test
/// batches: `flutter analyze`, or a compile check.
class DistJob {
  const DistJob.analyze() : build = null;
  const DistJob.build(DistBuild this.build);

  final DistBuild? build;

  String get label => build == null ? 'analyze' : 'build ${build!.label}';
}

/// worker_shim.sh's `hello` (`key=value` lines).
Map<String, String> parseDistHello(String text) => <String, String>{
  for (final String line in const LineSplitter().convert(text))
    if (line.contains('='))
      line.substring(0, line.indexOf('=')).trim(): line
          .substring(line.indexOf('=') + 1)
          .trim(),
};

/// Why a worker whose `hello` said [hello] cannot take [job]; null when it
/// can. [shim]: an ssh-shim worker (a trusted one runs whatever script its
/// checkout has, so only its toolchains matter).
String? distJobBlocker(
  Map<String, String> hello,
  DistJob job, {
  required bool shim,
}) {
  final DistBuild? build = job.build;
  if (build == null) {
    if (shim && hello['analyze'] != 'yes') {
      return 'its shim predates analyze (the owner re-runs worker_setup)';
    }
  } else {
    final String? have = hello['build'];
    if (have == null) {
      return 'its shim predates builds (the owner re-runs worker_setup)';
    }
    if (have == 'off') return 'builds turned off by the owner (ALLOW_BUILD=0)';
    if (!have.split(',').contains(build.toolchain.name)) {
      return 'no ${build.toolchain.name} toolchain there'
          '${have.isEmpty ? '' : ' (has: $have)'}';
    }
  }
  if (hello['paused'] == 'yes') return kDistPausedByOwner;
  return null;
}

/// [SshDistWorker.jobBlocker]'s answer for a machine that did not answer.
const String kDistUnreachable = 'unreachable';

/// [distJobBlocker]'s answer for a paused machine.
const String kDistPausedByOwner = 'paused by the owner';

/// A job blocker that may be gone later (paused, unreachable), unlike a
/// missing toolchain or an old shim.
bool distJobBlockerIsTransient(String blocker) =>
    blocker == kDistPausedByOwner || blocker.startsWith(kDistUnreachable);

class DistWorkerError implements Exception {
  DistWorkerError(this.message, {this.waited = Duration.zero});
  final String message;

  /// How long the step that failed took, the worker's own wait included
  /// (its queue): the ask began this long before the error.
  final Duration waited;
  @override
  String toString() => message;
}

/// A prepare step the worker turned down for now (shim / `init` exit
/// [kDistShimBusy]: its checkout locked by another run, paused, short of
/// disk). Nothing was taken there; asking again later may succeed.
class DistWorkerBusy extends DistWorkerError {
  DistWorkerBusy(super.message, {super.waited});
}

/// The machine did not answer at all (ssh exit [kSshConnectionFailure] at
/// the first step of a prepare): nothing of the run is the cause.
class DistWorkerUnreachable extends DistWorkerError {
  DistWorkerUnreachable(super.message, {super.waited});
}

/// What the worker's queue said to a `yield` (worker_slot.sh): true when the
/// checkout is no longer this run's (`yielded` to a waiting run, or `lost`
/// to a takeover), false for `kept` and for anything unreadable -- a run
/// that keeps a checkout it should have given up only makes the others
/// wait, one that drops a checkout it still has would run a batch on
/// another run's commit.
bool distYielded(String stdout) {
  final String last = stdout.trim().split('\n').last.trim();
  return last == 'yielded' || last == 'lost';
}

/// [attempt], asked again each time it throws [DistWorkerBusy], after
/// [distBusyPause] of how long that ask waited on the worker, at most
/// [retries] times in a row (then that busy error propagates; any other
/// error at once). [stillWanted] is asked after each wait: false ends it
/// with null (someone else did the work meanwhile). [said] gets one line
/// per retry, [answered] every busy answer; [pause] is the sleep (tests). Used for a worker that turns a run down at its `lock` /
/// `init` (prepare) the way `--busy-retries` already covered a batch turned
/// down at its start (2026-11-10: three locked Mac slots made every run
/// decline at once whatever `--busy-retries` said).
Future<T?> distRetryWhileBusy<T>(
  Future<T> Function() attempt, {
  required int retries,
  bool Function()? stillWanted,
  void Function(String line)? said,
  void Function(DistWorkerBusy busy)? answered,
  Future<void> Function(Duration length)? pause,
}) async {
  int busy = 0;
  while (true) {
    try {
      return await attempt();
    } on DistWorkerBusy catch (e) {
      answered?.call(e);
      if (++busy > retries) rethrow;
      final Duration wait = distBusyPause(e.waited);
      said?.call('${e.message}; asking again in ${wait.inSeconds}s');
      await (pause ?? Future<void>.delayed)(wait);
      if (stillWanted != null && !stillWanted()) return null;
    }
  }
}

/// Whether a whole pass over the workers (analyze / a compile check) is
/// worth another after [round] (0-based): only when some worker turned it
/// down just for now ([busy]), [retries] allows it and the caller's machine
/// has not taken the run meanwhile ([lost]).
bool distJobAskAgain({
  required bool busy,
  required int round,
  required int retries,
  required bool lost,
}) => busy && round < retries && !lost;

/// Test processes per batch on a worker configured for [configured] (null:
/// flutter's default) when the caller capped them at [cap] (an explicit
/// `flutter test -j N` handed to dist_test): the lower of the two.
int? distEffectiveConcurrency(int? configured, int? cap) {
  if (cap == null) return configured;
  if (configured == null) return cap;
  return configured < cap ? configured : cap;
}

abstract class DistWorker {
  DistWorker(this.config);

  final DistWorkerConfig config;

  String get name => config.name;

  /// The physical machine (slots of one machine share it).
  String get machine => config.host ?? 'local';

  /// Integration tests only on a machine's first slot: one desktop app under
  /// test per machine (they share its screen, GPU and app-level services).
  bool eligible(DistUnit unit) =>
      unit.eligibleFor(config.platform, config.capabilities) &&
      (!isDistItestPath(unit.path) || config.slotIndex == 1);

  /// Path characters per test process this worker starts for a batch (0: no
  /// limit, one process); see worker_run.sh's `max_chars`.
  int get maxCommandChars => config.platform == DistPlatform.windows
      ? kRemoteWindowsMaxCommandChars
      : 0;

  /// How many test processes [batch] runs as here.
  int processCount(DistBatch batch) => maxCommandChars <= 0
      ? 1
      : splitByPathChars(batch.files, maxCommandChars).length;

  /// Gets the worker onto [snapshot] with dependencies and native libraries
  /// ready. Throws [DistWorkerError]; [log] receives the step output.
  Future<void> prepare(DistSnapshot snapshot, String runId, IOSink log);

  /// Asked by [prepare] once this worker holds its remote checkout, before
  /// anything is pushed: false makes it back out (the run was meanwhile
  /// admitted on the calling machine, `dist_test.dart --offload-claim`).
  bool Function(DistWorker worker)? onLocked;

  /// Throws when [onLocked] says this run is no longer this worker's; the
  /// checkout lock is then released by [finish] as after any failed prepare.
  void claimAfterLock() {
    final bool Function(DistWorker)? hook = onLocked;
    if (hook != null && !hook(this)) {
      throw DistWorkerError(
        '$name: the run was admitted on the calling machine meanwhile',
      );
    }
  }

  /// One batch of [package]'s suites ([kDistAppPackage] or `packages/<name>`;
  /// a pure Dart package runs under `dart test`). With `--coverage` among
  /// [flutterArgs] the batch's lcov comes back in [DistBatchRun.coverage].
  Future<DistBatchRun> run(
    DistBatch batch, {
    required String package,
    required List<String> flutterArgs,
    required IOSink stderrLog,
    required Duration timeout,
    int? concurrencyCap,
  });

  /// `flutter analyze --no-pub [options] [paths]` of the prepared checkout
  /// (tool/dist_test/worker_analyze.sh); [DistBatchRun.lines] is its stdout.
  /// Only other machines analyze: the point is to take the work off this one.
  Future<DistBatchRun> analyze(
    List<String> paths, {
    required List<String> options,
    required IOSink stderrLog,
    required Duration timeout,
  });

  /// The compile check [build] of the prepared checkout
  /// (tool/dist_test/worker_build.sh); [DistBatchRun.lines] is its log.
  /// Nothing it builds comes back. Other machines only, like [analyze].
  Future<DistBatchRun> build(
    DistBuild build, {
    required IOSink stderrLog,
    required Duration timeout,
  });

  /// Why this worker cannot take [job] right now, asked before anything is
  /// pushed or prepared there; null when it can.
  Future<String?> jobBlocker(DistJob job);

  /// Seconds [prepare] may wait in the worker's own queue for its checkout
  /// before it throws [DistWorkerBusy] (0: one look). Remote workers only.
  int queueWaitSeconds = 0;

  /// The key this worker's machine has in the breaker file
  /// (dist_breaker.dart): the config entry's name, shared by its slots.
  String get breakerKey => name.split('.').first;

  /// Gave its checkout up to a waiting run after a batch ([rest]); [resume]
  /// gets it back before the next one.
  bool get resting => false;

  /// After a batch: lets a run that waits for this worker's checkout have
  /// it (worker_slot.sh `yield`). The run keeps its place in the scheduler;
  /// the worker is [resting] until [resume].
  Future<void> rest(String runId) async {}

  /// Queues for the checkout again and puts the run's snapshot back on it.
  /// False when [stillWanted] turned false while it waited (nothing left for
  /// this worker); throws [DistWorkerError] when it cannot come back.
  Future<bool> resume(
    IOSink log, {
    required bool Function() stillWanted,
  }) async => true;

  /// Stops waiting on a [prepare] still under way (the run needs this worker
  /// no more): it fails soon after, and [finish] then releases the worker.
  Future<void> abandon() async {}

  /// Kills whatever batch is in flight (Ctrl-C).
  Future<void> cancel();

  /// Drops run-scoped state (snapshot ref, lease).
  Future<void> finish(String runId);

  /// One line for `--status`.
  Future<String> status();
}

/// How long `git push --progress` of the snapshot may print nothing before
/// the push is killed and the worker dropped ([DistWorkerStalled]).
///
/// Measured 2026-11-20 over every prepare log on this machine (~420 pushes):
/// a successful push took at most 198 s in all (wight-mac), p99 88 s on
/// wight-win, and git prints progress at least once a second while objects
/// move. The failed ones went through the relay (domain.ztmy.asia) and hung
/// silent until the far end closed the connection after 312-984 s, holding
/// up every suite only that worker could run. ssh's ServerAlive probes do
/// not catch it: the relay keeps answering them.
///
/// Silence is only a dead link because nothing silent runs inside the push:
/// receive-pack's auto gc (after the ref report, before the push returns)
/// is off on every worker checkout (`receive.autogc false`: the trusted
/// init, worker_shim.sh, and worker_prepare.sh, which runs `git gc --auto`
/// itself), and the checkouts have no hooks.
const Duration kDistPushStall = Duration(seconds: 120);

/// A prepare step that stopped making progress and was killed: silent for
/// its whole stall limit here (the link died without either end noticing),
/// past its ceiling, or ended by the worker's own watch
/// (tool/dist_test/worker_watch.sh, exit [kDistWorkerStalledExit]). A
/// failure of this worker, not "busy for now": it is dropped, not asked
/// again.
class DistWorkerStalled extends DistWorkerError {
  DistWorkerStalled(super.message, {super.waited});
}

/// worker_watch.sh: a phase of the prepare made no progress (no output, no
/// CPU time) for its stall limit or ran past its ceiling; the watch killed
/// its process group and gave the checkout lock up. The reason is the
/// `stalled: ` line it ends its stderr with (which also survives a Windows
/// sshd that reports every failure as 1).
const int kDistWorkerStalledExit = 76;

/// Whether a failed prepare step ([exitCode], [stderr]) was ended by the
/// worker's watch for making no progress.
bool distWorkerSaidStalled(int exitCode, String stderr) =>
    exitCode != 0 &&
    (exitCode == kDistWorkerStalledExit ||
        stderr.trim().split('\n').last.trim().startsWith('stalled: '));

/// How long a prepare that reports as it goes (worker_watch.sh: the step's
/// output as it comes, and a line every 30 s without any) may print nothing
/// before the link counts as dead. Counted from its first output on: a
/// worker behind a shim that predates the watch prints the whole log at the
/// end and is bounded by [kDistPrepareCeiling] only.
const Duration kDistPrepareStall = Duration(seconds: 150);

/// The most a whole prepare step may take, whatever it prints. The worker's
/// watch ends a phase long before (its ceilings add up to less than this for
/// a first build of every crate); this bounds a worker that cannot report.
const Duration kDistPrepareCeiling = Duration(hours: 3);

/// The most `git checkout` + `git clean` of a pushed snapshot may take on a
/// trusted worker (seconds on a warm checkout; it prints nothing while it
/// works, so only a ceiling can bound it).
const Duration kDistCheckoutCeiling = Duration(minutes: 15);

/// The most one short exchange with a worker may take (`yield`, `drop`,
/// `kill`, `hello`, the status line): worker_kill.sh at its longest (TERM,
/// 10 s, KILL) plus the connection, several times over. ssh's own
/// ServerAlive probes end a connection whose far end is gone; this ends one
/// whose relay keeps answering them while nothing behind it does.
const Duration kDistControlCeiling = Duration(minutes: 3);

/// How much longer than the queue wait it asked for an ask for a checkout
/// (`lock` / `init`) may take: the connection, and worker_kill.sh ending
/// what a run that is gone left on the checkout (TERM, 10 s, KILL).
const Duration kDistTakeGrace = Duration(seconds: 90);

/// This machine's own native library preparation (`tool/native_libs.ps1` /
/// `tool/native_libs.sh` through host_native_libs.dart, kind `local`): how
/// long it may print nothing, and how long it may take in all -- the limits
/// worker_prepare.sh gives its native phase, with the silence limit raised
/// because only output can be watched from here.
const Duration kDistLocalNativeStall = Duration(minutes: 20);
const Duration kDistLocalNativeCeiling = Duration(minutes: 90);

/// The line a worker script writes to stderr every 30 s while a batch, an
/// analyze or a build runs (tool/dist_test/worker_proc.sh `WP_ALIVE`): the
/// write is how it notices that this end is gone. Not part of the step's
/// output.
const String kDistAliveMarker = '::fushi-dist alive::';

/// Kills a prepare step [p] with its children (git push's ssh; a shell's
/// child on Windows), the local end only.
Future<void> distKillStepTree(Process p) async => killProcessTree(p.pid);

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
/// After [p] exits its pipes get [kDistPipeDrain] to close; what came by
/// then is the output.
Future<({ProcessResult result, bool stalled, bool overran})> collectDistProcess(
  Process p, {
  Duration? stallAfter,
  bool onceStreaming = false,
  Duration? ceiling,
  required Future<void> Function() kill,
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
      });
  final Future<void> outDone = drain(p.stdout, out);
  final Future<void> errDone = drain(p.stderr, err);
  final int code = await p.exitCode;
  watchdog?.cancel();
  limit?.cancel();
  try {
    await Future.wait(<Future<void>>[outDone, errDone]).timeout(kDistPipeDrain);
  } on TimeoutException {
    // Held open by a survivor: keep what arrived.
  }
  return (
    result: ProcessResult(p.pid, code, out.toString(), err.toString()),
    stalled: stalled,
    overran: overran,
  );
}

/// [stderr] of a `--progress` git command with each `\r`-redrawn line
/// reduced to its last state (the log keeps what was finally shown).
String distCollapseProgress(String stderr) => stderr
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map(
      (String l) =>
          l.split('\r').lastWhere((String s) => s.isNotEmpty, orElse: () => ''),
    )
    .join('\n');

/// The last non-empty progress state in [stderr] (`\r` or `\n` separated),
/// or `no output at all`.
String distLastProgressLine(String stderr) {
  final List<String> parts = stderr
      .split(RegExp(r'[\r\n]'))
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toList();
  return parts.isEmpty ? 'no output at all' : 'last: ${parts.last}';
}

/// The workers of one config entry: one per slot.
List<DistWorker> createDistWorkers(
  DistWorkerConfig config, {
  required String repoRoot,
}) {
  switch (config.kind) {
    case DistWorkerKind.local:
      return <DistWorker>[LocalDistWorker(config, repoRoot: repoRoot)];
    case DistWorkerKind.sshTrusted:
    case DistWorkerKind.sshShim:
      final SshDistWorker primary = SshDistWorker(config, repoRoot: repoRoot);
      return <DistWorker>[
        primary,
        for (int i = 2; i <= config.slots; i++)
          SshDistWorker(config.slot(i), repoRoot: repoRoot, primary: primary),
      ];
  }
}

/// Collects a child's stdout lines, mirrors its stderr into [stderrLog], and
/// enforces [timeout] by calling [kill].
Future<DistBatchRun> _drive(
  Process process, {
  required IOSink stderrLog,
  required Duration timeout,
  required Future<void> Function() kill,
  required int Function(int exitCode)? connectionFailure,
  StringBuffer? stderrCopy,
}) async {
  const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);
  final List<String> lines = <String>[];
  final Future<void> out = process.stdout
      .transform(decoder)
      .transform(const LineSplitter())
      .forEach(lines.add);
  final Future<void> err = process.stderr
      .transform(decoder)
      .transform(const LineSplitter())
      .forEach((String line) {
        // The worker's probe of this connection, not output of the step.
        if (line.trim() == kDistAliveMarker) return;
        stderrLog.writeln(line);
        stderrCopy?.writeln(line);
      });
  bool timedOut = false;
  final Timer timer = Timer(timeout, () {
    timedOut = true;
    unawaited(kill());
  });
  final int exitCode = await process.exitCode;
  timer.cancel();
  await Future.wait(<Future<void>>[out, err]);
  String? infra;
  if (timedOut) {
    infra = 'timed out after ${timeout.inMinutes} min and was killed';
  } else if (connectionFailure != null &&
      connectionFailure(exitCode) == kSshConnectionFailure) {
    infra = 'ssh connection failed (exit $exitCode)';
  }
  return DistBatchRun(exitCode: exitCode, lines: lines, infraError: infra);
}

class LocalDistWorker extends DistWorker {
  LocalDistWorker(super.config, {required this.repoRoot});

  final String repoRoot;
  HeavyLease? _lease;

  /// The run [_lease] is held for, its label and how long it has held the
  /// slot: [finish] writes them as one history line (heavy_history.dart).
  String _leaseLabel = '';
  final Stopwatch _leaseHeld = Stopwatch();

  /// The first non-zero exit of a batch while [_lease] was held (0: none).
  int _leaseExit = 0;
  Process? _process;

  /// The integration test app is built (once per run, [_runItests]).
  bool _itestBuilt = false;

  String get _fushiDir => '$repoRoot/fushi';

  @override
  int get maxCommandChars => kLocalMaxCommandChars;

  /// Called when whoever started this process is gone while the lease is
  /// held (heavy_lease.dart HeavyLeaseGuard), instead of leaving at once:
  /// dist_test.dart stops every worker first.
  void Function()? onCallerGone;

  /// The current [prepare]'s abandon token. One per call: a worker the
  /// scheduler let go may be prepared again for the leftovers while the
  /// abandoned call still sits in the heavy queue (it notices only at its
  /// next poll), and that call must stay abandoned -- revived, it would take
  /// the slot and this checkout's worktree lock, and the new call would wait
  /// for that lock forever.
  DistLocalLeaseWait? _wait;

  @override
  Future<void> abandon() async => _wait?.abandoned = true;

  /// Runs the native library preparation [argv] in [repoRoot], bounded like
  /// a remote prepare's native phase (worker_prepare.sh): cargo prints as it
  /// compiles, so silence for [kDistLocalNativeStall], or
  /// [kDistLocalNativeCeiling] in all, means it hangs.
  Future<HostNativeStep> _prepareNativeLibs(
    List<String> argv,
    IOSink log,
  ) async {
    final Process p = await Process.start(
      argv.first,
      argv.sublist(1),
      workingDirectory: repoRoot,
    );
    unawaited(p.stdin.close());
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await collectDistProcess(
          p,
          stallAfter: kDistLocalNativeStall,
          ceiling: kDistLocalNativeCeiling,
          kill: () => distKillStepTree(p),
        );
    final ProcessResult r = done.result;
    log
      ..write(r.stdout)
      ..write(r.stderr);
    if (done.stalled || done.overran) {
      throw DistWorkerStalled(
        '${argv.join(' ')} '
        '${done.stalled ? 'printed nothing for ${kDistLocalNativeStall.inMinutes} min' : 'was still running after ${kDistLocalNativeCeiling.inMinutes} min'} '
        'and was killed',
      );
    }
    return (exitCode: r.exitCode, output: '${r.stdout}${r.stderr}');
  }

  @override
  Future<void> prepare(DistSnapshot snapshot, String runId, IOSink log) async {
    final DistLocalLeaseWait wait = DistLocalLeaseWait();
    _wait = wait;
    // pub workspace: the resolution lands in the workspace root's .dart_tool.
    if (!File('$repoRoot/.dart_tool/package_config.json').existsSync() &&
        !File('$_fushiDir/.dart_tool/package_config.json').existsSync()) {
      throw DistWorkerError(
        'local checkout has no pub get yet; run '
        'tool/setup_worktree.ps1 first',
      );
    }
    // The prebuilt native libraries this checkout's tests load must be what
    // its source builds (test_flow/host_native_libs.dart: check, prepare when
    // they do not match, refuse when they cannot be) -- on every host, as a
    // remote prepare builds them from the snapshot (worker_prepare.sh).
    if (hostNativeLibsSkipReason(Platform.environment) == null) {
      final HostNativeLibsResult native = await ensureHostNativeLibs(
        repoRoot: repoRoot,
        check: (List<String> argv) async {
          final HostNativeStep r = await runHostNativeCaptured(argv);
          log.write(r.output);
          return r;
        },
        prepare: (List<String> argv) => _prepareNativeLibs(argv, log),
      );
      if (!native.ok) throw DistWorkerError(native.message);
    }
    // One flutter test at a time in this checkout, like every other heavy
    // run on this machine; held for the whole dist run. Queued like any
    // heavy run, and left as soon as [abandon] says the others did it all
    // (the slot is never used once abandoned: [DistLocalLeaseWait]).
    _leaseLabel = 'dist_test local worker $runId';
    final HeavyLease lease = await acquireHeavyLease(
      need: heavyNeedFor(HeavyKind.test),
      label: _leaseLabel,
      worktreeRoot: repoRoot,
      rival: wait,
      // Held for the whole dist run, most of it waiting on other machines
      // with nothing running here: no CPU time says nothing about this
      // holder. Its batches have their own timeouts.
      idleLimit: null,
    );
    final void Function()? gone = onCallerGone;
    if (gone != null) lease.onLost = (_) => gone();
    if (wait.abandoned) {
      // Admitted on a lane that skips slots (nested lease, CI) after the
      // scheduler had let go of this worker: nothing may run on it.
      lease.release();
      throw DistWorkerError('$name: no longer needed');
    }
    _lease = lease;
    _leaseExit = 0;
    _leaseHeld
      ..reset()
      ..start();
  }

  @override
  Future<DistBatchRun> run(
    DistBatch batch, {
    required String package,
    required List<String> flutterArgs,
    required IOSink stderrLog,
    required Duration timeout,
    int? concurrencyCap,
  }) async {
    final DistBatchRun result = await _runBatch(
      batch,
      package: package,
      flutterArgs: flutterArgs,
      stderrLog: stderrLog,
      timeout: timeout,
      concurrencyCap: concurrencyCap,
    );
    if (_leaseExit == 0) _leaseExit = result.exitCode;
    return result;
  }

  Future<DistBatchRun> _runBatch(
    DistBatch batch, {
    required String package,
    required List<String> flutterArgs,
    required IOSink stderrLog,
    required Duration timeout,
    int? concurrencyCap,
  }) async {
    if (batch.files.any(isDistItestPath)) {
      return _runItests(batch, stderrLog: stderrLog, timeout: timeout);
    }
    final String dir = '$repoRoot/$package';
    final bool dart =
        distTestRunnerOf(File('$dir/pubspec.yaml').readAsStringSync()) ==
        'dart';
    final bool coverage = flutterArgs.contains('--coverage');
    final List<String> args = <String>[
      for (final String a in flutterArgs)
        if (a != '--coverage') a,
    ];
    // cmd.exe (flutter.bat) caps a command line at 8191 characters, so a big
    // batch runs as several back-to-back processes; their event streams are
    // concatenated (each starts with its own `start` event).
    final List<String> lines = <String>[];
    final List<String> lcov = <String>[];
    final Stopwatch elapsed = Stopwatch()..start();
    int exitCode = 0;
    int part = 0;
    for (final List<String> chunk in splitByPathChars(
      batch.files,
      kLocalMaxCommandChars,
    )) {
      final File? covFile = coverage
          ? File(
              '${Directory.systemTemp.path}/dist_cov_${pid}_${batch.id}_${part++}.info',
            )
          : null;
      final Process process = await Process.start(
        dart
            ? FlutterSdkExecutables.current().dart()
            : FlutterSdkExecutables.current().flutter(),
        <String>[
          'test',
          if (!dart) '--no-pub',
          '--reporter',
          'json',
          // The heavy lease books memory for heavy.dart's default. One at a
          // time with coverage ([kDistCoverageConcurrency]).
          if (covFile != null)
            '--concurrency=$kDistCoverageConcurrency'
          else
            '--concurrency=${distEffectiveConcurrency(config.concurrency ?? kDefaultTestConcurrency, concurrencyCap)}',
          if (covFile != null) ...<String>[
            '--coverage',
            '--coverage-path=${covFile.path}',
          ],
          ...args,
          ...chunk,
        ],
        workingDirectory: dir,
        environment: distTestEnvironment(Platform.environment),
        includeParentEnvironment: false,
        runInShell: Platform.isWindows,
      );
      _process = process;
      await process.stdin.close();
      final DistBatchRun run;
      try {
        final Duration left = timeout - elapsed.elapsed;
        run = await _drive(
          process,
          stderrLog: stderrLog,
          timeout: left.isNegative ? Duration.zero : left,
          kill: () async => killProcessTree(process.pid),
          connectionFailure: null,
        );
      } finally {
        _process = null;
      }
      if (covFile != null && covFile.existsSync()) {
        lcov.add(covFile.readAsStringSync());
        covFile.deleteSync();
      }
      lines.addAll(run.lines);
      if (exitCode == 0) exitCode = run.exitCode;
      if (run.infraError != null) {
        return DistBatchRun(
          exitCode: run.exitCode,
          lines: lines,
          infraError: run.infraError,
          coverage: lcov,
        );
      }
    }
    return DistBatchRun(exitCode: exitCode, lines: lines, coverage: lcov);
  }

  /// Integration tests: the app is built once per run from the generated
  /// entry (tool/dist_test/itest_entry.sh), then each file is one
  /// `flutter drive` launch of that binary under a fresh data root (they
  /// assume a fresh install), off-screen and never taking the focus. Windows
  /// launches go through tool/run_windows_itest.ps1, the one place that
  /// isolates the app's data, WebView2 profile and user directories there;
  /// on macOS the FUSHI_TEST_* switches are set here.
  Future<DistBatchRun> _runItests(
    DistBatch batch, {
    required IOSink stderrLog,
    required Duration timeout,
  }) async {
    if (!batch.files.every(isDistItestPath)) {
      throw DistWorkerError('integration tests run in batches of their own');
    }
    final Stopwatch elapsed = Stopwatch()..start();
    Duration left() {
      final Duration d = timeout - elapsed.elapsed;
      return d.isNegative ? Duration.zero : d;
    }

    final List<String> reports = <String>[];
    int exitCode = 0;
    String? buildFailure;
    if (!_itestBuilt) {
      final DistBatchRun build = await _runLogged(
        await Process.start(
          FlutterSdkExecutables.current().flutter(),
          <String>[
            'build',
            Platform.isWindows ? 'windows' : 'macos',
            '--debug',
            '--no-pub',
            '-t',
            await _writeItestEntry(),
          ],
          workingDirectory: _fushiDir,
          runInShell: Platform.isWindows,
        ),
        stderrLog: stderrLog,
        timeout: left(),
        header: '== building the integration test app',
      );
      if (build.infraError != null) {
        return DistBatchRun(
          exitCode: build.exitCode,
          lines: const <String>[],
          infraError: build.infraError,
        );
      }
      if (build.exitCode == 0) {
        _itestBuilt = true;
      } else {
        buildFailure = build.lines.skip(build.lines.length - 40).join('\n');
      }
    }
    for (final String file in batch.files) {
      final Stopwatch sw = Stopwatch()..start();
      int status;
      String tail;
      if (buildFailure != null) {
        status = 1;
        tail = 'the app did not build:\n$buildFailure';
      } else {
        final DistBatchRun run = await _runLogged(
          await _startItest(file),
          stderrLog: stderrLog,
          timeout: left(),
          header: '== $file',
        );
        if (run.infraError != null) {
          return DistBatchRun(
            exitCode: run.exitCode,
            lines: expandDistItestReports(reports),
            infraError: run.infraError,
          );
        }
        status = run.exitCode;
        final Directory? evidence = _itestEvidence(run.lines);
        tail = _itestTail(run.lines, evidence);
        // A green launch's evidence (isolated data root, ~20 MB) is of no
        // further use; a red one's stays for the triage.
        if (status == 0 && evidence != null && evidence.existsSync()) {
          try {
            evidence.deleteSync(recursive: true);
          } on FileSystemException {
            // WebView2 can hold its profile a moment past the app's exit;
            // a leftover directory only costs disk.
          }
        }
      }
      if (exitCode == 0) exitCode = status;
      reports.add(
        distItestReport(
          path: file,
          exitCode: status,
          ms: sw.elapsedMilliseconds,
          tail: tail,
        ),
      );
    }
    return DistBatchRun(
      exitCode: exitCode,
      lines: expandDistItestReports(reports),
    );
  }

  /// Writes [kDistItestEntryPath] when its content changed (an unchanged
  /// file keeps the build incremental); returns its path.
  Future<String> _writeItestEntry() async {
    final ProcessResult r = await Process.run(distBashExecutable(), <String>[
      'tool/dist_test/itest_entry.sh',
    ], workingDirectory: _fushiDir);
    if (r.exitCode != 0) {
      throw DistWorkerError('itest_entry.sh failed: ${r.stderr}');
    }
    final File entry = File('$_fushiDir/$kDistItestEntryPath');
    final String text = '${r.stdout}';
    if (!entry.existsSync() || entry.readAsStringSync() != text) {
      entry
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }
    return kDistItestEntryPath;
  }

  Future<Process> _startItest(String file) {
    if (Platform.isWindows) {
      return Process.start('powershell', <String>[
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        '$_fushiDir/tool/run_windows_itest.ps1',
        '-Target',
        kDistItestEntryPath,
        '-ApplicationBinary',
        // Absolute: flutter looks a relative binary up on PATH on Windows.
        File(
          '$_fushiDir/build/windows/x64/runner/Debug/fushi.exe',
        ).absolute.path,
        '-DistItest',
        file,
      ], workingDirectory: _fushiDir);
    }
    final Directory root = Directory.systemTemp.createTempSync('dist_itest_');
    return Process.start(
      FlutterSdkExecutables.current().flutter(),
      <String>[
        'drive',
        '--no-pub',
        '-d',
        'macos',
        '--driver=test_driver/integration_test.dart',
        '-t',
        kDistItestEntryPath,
        '--use-application-binary=build/macos/Build/Products/Debug/fushi.app',
      ],
      workingDirectory: _fushiDir,
      environment: <String, String>{
        ...distTestEnvironment(Platform.environment),
        'FUSHI_TEST_HIDDEN': '1',
        'FUSHI_TEST_ROOT': root.path,
        'FUSHI_TEST_RUN_ID': 'dist-itest-$pid',
        'FUSHI_DIST_ITEST': file,
      },
      includeParentEnvironment: false,
    );
  }

  /// The evidence directory run_windows_itest.ps1 printed, if any.
  Directory? _itestEvidence(List<String> output) {
    const String marker = '[itest] evidence: ';
    for (final String line in output.reversed) {
      final int at = line.indexOf(marker);
      if (at >= 0) return Directory(line.substring(at + marker.length).trim());
    }
    return null;
  }

  /// The end of a launch's output: on Windows the runner keeps flutter's
  /// output in [evidence]/command.log.
  String _itestTail(List<String> output, Directory? evidence) {
    final File? log = evidence == null
        ? null
        : File('${evidence.path}/command.log');
    final List<String> all = log != null && log.existsSync()
        ? log.readAsLinesSync()
        : output;
    // The app's progress lines (tests run / skipped) plus the end of output.
    return <String>[
      ...all.where(kDriveProgressLine.hasMatch),
      '...',
      ...all.skip(all.length > 40 ? all.length - 40 : 0),
    ].join('\n');
  }

  /// Runs [process] to the end with its output (stdout and stderr) in
  /// [stderrLog] under [header]; the stdout lines come back for the tail.
  Future<DistBatchRun> _runLogged(
    Process process, {
    required IOSink stderrLog,
    required Duration timeout,
    required String header,
  }) async {
    stderrLog.writeln(header);
    _process = process;
    await process.stdin.close();
    try {
      final DistBatchRun run = await _drive(
        process,
        stderrLog: stderrLog,
        timeout: timeout,
        kill: () async => killProcessTree(process.pid),
        connectionFailure: null,
      );
      stderrLog
        ..writeAll(run.lines, '\n')
        ..writeln();
      return run;
    } finally {
      _process = null;
    }
  }

  @override
  Future<DistBatchRun> analyze(
    List<String> paths, {
    required List<String> options,
    required IOSink stderrLog,
    required Duration timeout,
  }) => throw DistWorkerError(
    'analyze is only handed to other machines; run it here directly',
  );

  @override
  Future<DistBatchRun> build(
    DistBuild build, {
    required IOSink stderrLog,
    required Duration timeout,
  }) => throw DistWorkerError(
    'compile checks are only handed to other machines; build here directly',
  );

  @override
  Future<String?> jobBlocker(DistJob job) async => 'this machine';

  @override
  Future<void> cancel() async {
    final Process? p = _process;
    if (p != null) killProcessTree(p.pid);
  }

  @override
  Future<void> finish(String runId) async {
    final HeavyLease? lease = _lease;
    if (lease == null) return;
    _lease = null;
    lease.release();
    _leaseHeld.stop();
    // Held a slot (and booked the budget) for the whole dist run: one
    // history line like a heavy.dart run, so `heavy.dart --stats / --replay`
    // see it. None when no slot was taken (nested under a lease, CI).
    if (lease.slot != null) {
      appendHeavyHistory(
        heavyStateDir(),
        heavyHolderEntry(
          via: kHeavyViaDistLocal,
          need: heavyNeedFor(HeavyKind.test),
          label: _leaseLabel,
          cwd: repoRoot,
          queued: lease.waited,
          ran: _leaseHeld.elapsed,
          exitCode: _leaseExit,
        ),
      );
    }
  }

  @override
  Future<String> status() async {
    final List<HeavyHolder> holders = readHeavyHolders(
      heavyStateDir(),
      heavySlotCount(readMemorySnapshot()),
    );
    return 'local, ${Platform.numberOfProcessors} cores, '
        '${holders.length} heavy slot(s) busy';
  }
}

/// One [LocalDistWorker.prepare]'s heavy-lease wait as a [HeavyLeaseRival]:
/// the "other side" is the rest of the dist run, which "took it" once the
/// scheduler abandoned this call. Checked under the admission gate too, so a
/// slot freed at that very moment is never used by a call nobody wants.
class DistLocalLeaseWait implements HeavyLeaseRival {
  bool abandoned = false;

  @override
  bool get tookIt => abandoned;

  @override
  bool claimHere() => !abandoned;
}

class SshDistWorker extends DistWorker {
  SshDistWorker(super.config, {required this.repoRoot, this.primary});

  final String repoRoot;

  /// Set on secondary slots: they prepare after the primary, so its native
  /// libraries can be copied instead of built twice in parallel.
  final SshDistWorker? primary;
  final Completer<void> _prepared = Completer<void>();

  /// This run holds the checkout's lock.
  bool _locked = false;

  /// This run asked for the checkout: a ticket in its queue, the pushed ref
  /// or the lock may be there, and [finish] drops them.
  bool _asked = false;
  bool _resting = false;

  /// A shim installed before worker_slot.sh: `lock` takes no wait and there
  /// is no `yield`, so the checkout stays this run's until [finish].
  bool _legacyShim = false;

  /// What [prepare] put on the checkout, for [resume].
  DistSnapshot? _snapshot;
  String? _runId;
  Process? _process;

  @override
  bool get resting => _resting;

  bool get _shim => config.kind == DistWorkerKind.sshShim;

  List<String> get _sshBase => <String>[
    ...kDistSshOptions,
    if (config.identity != null) ...<String>[
      '-i',
      config.identity!,
      '-o',
      'IdentitiesOnly=yes',
    ],
    config.host!,
  ];

  /// Remote shell prefix that only sets PATH.
  String get _pathPrefix => config.path.isEmpty
      ? ''
      : 'export PATH="${config.path.join(':')}:\$PATH"; ';

  /// Remote shell prefix: PATH, then into the checkout.
  String get _prefix =>
      '${_pathPrefix}cd "\$HOME"/${shellQuote(config.workdir)} && ';

  /// `-n`: no stdin to forward, so ssh can finish as soon as the remote
  /// command does.
  Future<ProcessResult> _ssh(String remoteCommand) =>
      _control(<String>['-n', ..._sshBase, remoteCommand]);

  /// One short exchange with the worker outside a prepare step or a batch
  /// (`yield`, `drop` / `finish`, `kill`, `hello`, the status line), with
  /// [input] on its stdin. Bounded by [kDistControlCeiling] like every other
  /// connection: past it the ssh is killed and the answer is a connection
  /// failure ([kSshConnectionFailure]) that says so -- a run must be able to
  /// end, and to release its lease here, whatever a worker does.
  Future<ProcessResult> _control(List<String> args, {String? input}) async {
    final Process p = await Process.start(distSshExecutable(), args);
    await _feed(p, input);
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await collectDistProcess(
          p,
          ceiling: kDistControlCeiling,
          kill: () => distKillStepTree(p),
        );
    if (!done.overran) return done.result;
    return ProcessResult(
      p.pid,
      kSshConnectionFailure,
      done.result.stdout,
      '${done.result.stderr}\n$name did not answer within '
      '${kDistControlCeiling.inSeconds}s; the connection was dropped\n',
    );
  }

  /// The prepare step's process (ssh / git push) while one runs.
  Process? _stepProcess;

  /// [abandon] was called: no further prepare step starts.
  bool _abandoned = false;

  /// Runs one prepare step ([what], for the error) as a process [abandon]
  /// can stop. With [stallAfter] the step is killed once it printed nothing
  /// (stdout or stderr) for that long -- with [onceStreaming], counted from
  /// its first output on -- and fails with [DistWorkerStalled]: for a step
  /// that reports progress while it works (`git push --progress`, a prepare
  /// under worker_watch.sh), silence means the link died without either end
  /// noticing. With [ceiling] it is killed, and fails the same way, once it
  /// ran that long. Every step has at least one of the two: no step waits
  /// for a worker without a bound.
  Future<ProcessResult> _step(
    String what,
    String executable,
    List<String> args, {
    Map<String, String>? environment,
    String? workingDirectory,
    String? input,
    Duration? stallAfter,
    bool onceStreaming = false,
    Duration? ceiling,
  }) async {
    assert(
      stallAfter != null || ceiling != null,
      '$what: a step needs a bound',
    );
    if (_abandoned) throw DistWorkerError('$name: no longer needed');
    final Stopwatch watch = Stopwatch()..start();
    final Process p = await Process.start(
      executable,
      args,
      environment: environment,
      workingDirectory: workingDirectory,
    );
    _stepProcess = p;
    await _feed(p, input);
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await collectDistProcess(
          p,
          stallAfter: stallAfter,
          onceStreaming: onceStreaming,
          ceiling: ceiling,
          kill: () => _killStep(p),
        );
    _stepProcess = null;
    final ProcessResult r = done.result;
    if (_abandoned) throw DistWorkerError('$name: no longer needed');
    if (done.stalled || done.overran) {
      final String last = distLastProgressLine('${r.stderr}${r.stdout}');
      throw DistWorkerStalled(
        done.stalled
            ? '$what on $name printed nothing for ${stallAfter!.inSeconds}s '
                  'and was killed ($last)'
            : '$what on $name was still running after '
                  '${ceiling!.inSeconds}s and was killed ($last)',
        waited: watch.elapsed,
      );
    }
    return r;
  }

  /// Kills [p] with its children (git push's ssh), local end only.
  Future<void> _killStep(Process p) => distKillStepTree(p);

  @override
  Future<void> abandon() async {
    _abandoned = true;
    final Process? p = _stepProcess;
    if (p == null) return;
    // The local end (with git push's ssh child). A remote prepare goes with
    // it: worker_watch.sh notices at its next write that the session is
    // gone, kills the prepare's process group and gives the lock up.
    await _killStep(p);
  }

  /// Writes [input] (if any) to [p]'s stdin and closes it. A process that
  /// ended before reading it all is its own exit code's business.
  Future<void> _feed(Process p, String? input) async {
    try {
      if (input != null) p.stdin.write(input);
      await p.stdin.close();
    } on Object {
      // Broken pipe: the exit code says what happened.
    }
  }

  /// A remote command with [input] on its stdin (a script for `bash -s`).
  Future<ProcessResult> _sshInput(String remoteCommand, String input) =>
      _control(<String>[..._sshBase, remoteCommand], input: input);

  /// tool/dist_test/worker_slot.sh as this checkout has it. A trusted
  /// machine gets it on stdin: the checkout there may hold any commit.
  String _slotScript() => File(
    '$repoRoot/fushi/tool/dist_test/worker_slot.sh',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  /// `bash -s -- <verb> <checkout> <runId> [extra]` for a trusted machine.
  String _slotCommand(String verb, String runId, [String extra = '']) =>
      'bash -s -- $verb "\$HOME"/${shellQuote(config.workdir)} $runId'
      '${extra.isEmpty ? '' : ' $extra'}';

  /// Logs one prepare step and throws for a failed one: [DistWorkerBusy]
  /// when the worker only turned it down for now, [DistWorkerUnreachable]
  /// when [reach] (the run's first contact) got no connection at all.
  void _report(
    String step,
    ProcessResult r,
    Stopwatch watch,
    IOSink log, {
    bool reach = false,
  }) {
    log
      ..writeln('== $step (exit ${r.exitCode}, ${watch.elapsed.inSeconds}s)')
      ..write(r.stdout)
      ..write(r.stderr);
    if (r.exitCode == 0) return;
    final String tail = '${r.stderr}'.trim().split('\n').last;
    final String message = '$step failed on $name (exit ${r.exitCode}): $tail';
    if (distWorkerSaidStalled(r.exitCode, '${r.stderr}')) {
      throw DistWorkerStalled(message, waited: watch.elapsed);
    }
    if (distRemoteExitCode(
          r.exitCode,
          printedNothing: '${r.stdout}'.trim().isEmpty,
          stderr: '${r.stderr}',
        ) ==
        kDistShimBusy) {
      throw DistWorkerBusy(message, waited: watch.elapsed);
    }
    if (reach && r.exitCode == kSshConnectionFailure) {
      throw DistWorkerUnreachable(message, waited: watch.elapsed);
    }
    throw DistWorkerError(message, waited: watch.elapsed);
  }

  Future<void> _sshChecked(
    String step,
    String command,
    IOSink log, {
    Duration? stallAfter,
    bool onceStreaming = false,
    required Duration ceiling,
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    final ProcessResult r;
    try {
      r = await _step(
        step,
        distSshExecutable(),
        <String>['-n', ..._sshBase, command],
        stallAfter: stallAfter,
        onceStreaming: onceStreaming,
        ceiling: ceiling,
      );
    } on DistWorkerStalled catch (e) {
      log.writeln('== $step (stalled, ${watch.elapsed.inSeconds}s)\n$e');
      rethrow;
    }
    _report(step, r, watch, log);
  }

  @override
  Future<void> prepare(DistSnapshot snapshot, String runId, IOSink log) async {
    await primary?._prepared.future;
    try {
      await _prepare(snapshot, runId, log);
    } finally {
      if (!_prepared.isCompleted) _prepared.complete();
    }
  }

  Future<void> _prepare(DistSnapshot snapshot, String runId, IOSink log) async {
    final String step = _shim ? 'lock' : 'init';
    if (queueWaitSeconds > 0 && !_prepared.isCompleted) {
      // One look first. A checkout that is in use is waited for in its
      // queue, and the machine's other slots (which only wait for this one
      // to copy its native libraries) must not wait along: they prepare now.
      try {
        await _take(runId, log, step: step, wait: 0);
      } on DistWorkerBusy {
        _prepared.complete();
        await _take(runId, log, step: step);
      }
    } else {
      await _take(runId, log, step: step);
    }
    claimAfterLock();
    await _push(
      snapshot,
      runId,
      _shim ? shimCheckoutName(config.slotIndex) : config.workdir,
      log,
    );
    await _onto(snapshot, log);
    _snapshot = snapshot;
    _runId = runId;
  }

  /// Takes the checkout's lock for [runId] through the worker's queue
  /// (worker_slot.sh `take`): one run per checkout, the oldest one asking
  /// first, waiting there up to [queueWaitSeconds]. The lock's mtime is the
  /// heartbeat (the worker script at work touches it while it lives and
  /// makes progress); one silent for [kDistLockStaleMinutes] belongs to a
  /// coordinator that died and is taken over. The ask itself is bounded
  /// ([kDistTakeGrace] past its queue wait) and fails with
  /// [DistWorkerStalled] beyond that.
  Future<void> _take(
    String runId,
    IOSink log, {
    required String step,
    int? wait,
  }) async {
    _asked = true;
    final int waitSeconds = wait ?? queueWaitSeconds;
    final Stopwatch watch = Stopwatch()..start();
    final ProcessResult r;
    if (_shim) {
      r = await _takeShim(runId, waitSeconds);
    } else {
      final String workdir = shellQuote(config.workdir);
      final String seed = config.seedRepo == null
          ? ''
          : ' && { [ -s .git/objects/info/alternates ] || '
                '[ ! -d "\$HOME"/${shellQuote(config.seedRepo!)}/.git/objects ] || '
                'echo "\$HOME"/${shellQuote(config.seedRepo!)}/.git/objects '
                '> .git/objects/info/alternates; }';
      r = await _step(
        step,
        distSshExecutable(),
        ceiling: Duration(seconds: waitSeconds) + kDistTakeGrace,
        input: _slotScript(),
        <String>[
          ..._sshBase,
          '${_pathPrefix}mkdir -p "\$HOME"/$workdir && cd "\$HOME"/$workdir && '
              '{ [ -d .git ] || git init -q; }$seed && '
              // No gc inside receive-pack: it runs after the ref report and
              // before the push returns, printing nothing (kDistPushStall).
              // worker_prepare.sh runs `git gc --auto` instead.
              'git config receive.autogc false && '
              '${_slotCommand('take', runId, '$waitSeconds')}',
        ],
      );
    }
    try {
      _report(step, r, watch, log, reach: true);
    } on DistWorkerUnreachable {
      // Nothing of this run got there: nothing for [finish] to drop.
      _asked = false;
      rethrow;
    }
    _locked = true;
  }

  /// The shim's `lock`, with the queue wait when it knows that argument.
  Future<ProcessResult> _takeShim(String runId, int waitSeconds) async {
    final String slot = '${config.slotIndex}';
    Future<ProcessResult> lock(List<String> args) => _step(
      'lock',
      distSshExecutable(),
      <String>['-n', ..._sshBase, shimRequest('lock', args)],
      ceiling: Duration(seconds: waitSeconds) + kDistTakeGrace,
    );
    if (!_legacyShim) {
      final ProcessResult r = await lock(<String>[slot, runId, '$waitSeconds']);
      final bool refused =
          distRemoteExitCode(
                r.exitCode,
                printedNothing: '${r.stdout}'.trim().isEmpty,
                stderr: '${r.stderr}',
              ) ==
              kDistShimRefused &&
          '${r.stderr}'.contains('usage: lock');
      if (!refused) return r;
      _legacyShim = true;
    }
    return lock(<String>[slot, runId]);
  }

  /// Puts [snapshot] (already pushed) on the locked checkout: checkout, then
  /// worker_prepare.sh (dependencies, native libraries; a second or two when
  /// nothing changed). Runs that take turns on a checkout batch by batch
  /// switch it between their snapshots on every turn: the native library
  /// sets and the dependency warm-up are kept per content key on the worker
  /// (worker_cache.sh), so a turn back costs a copy and a `pub get`, not a
  /// build.
  Future<void> _onto(DistSnapshot snapshot, IOSink log) async {
    if (_shim) {
      await _sshChecked(
        'prepare',
        shimRequest('prepare', <String>[
          '${config.slotIndex}',
          snapshot.commit,
        ]),
        log,
        stallAfter: kDistPrepareStall,
        onceStreaming: true,
        ceiling: kDistPrepareCeiling,
      );
      return;
    }
    final String env = <String>[
      for (final MapEntry<String, String> e in config.prepareEnv.entries)
        '${e.key}=${shellQuote(e.value)}',
      if (config.nativePeer != null)
        'DIST_NATIVE_PEER="\$HOME"/${shellQuote(config.nativePeer!)}',
    ].join(' ');
    await _sshChecked(
      'checkout',
      '${_prefix}git checkout -q --detach --force ${snapshot.commit} && '
          "git clean -qfd -e 'native/*/prebuilt/' -e 'native/*/target/'",
      log,
      ceiling: kDistCheckoutCeiling,
    );
    // worker_prepare.sh runs itself under worker_watch.sh, which is all that
    // holds this connection: it passes the prepare's output on as it comes
    // (the output itself goes to a file there -- pub / cargo / flutter can
    // leave a daemon behind that inherits stdout, and an inherited ssh
    // channel keeps the connection open forever; seen on the Mac: prepare
    // finished, ssh never returned), ends a phase that makes no progress,
    // and ends the whole prepare once this connection is gone.
    await _sshChecked(
      'prepare',
      '$_prefix${env.isEmpty ? '' : 'env $env '}'
          'bash fushi/tool/dist_test/worker_prepare.sh',
      log,
      stallAfter: kDistPrepareStall,
      onceStreaming: true,
      ceiling: kDistPrepareCeiling,
    );
  }

  @override
  Future<void> rest(String runId) async {
    if (!_locked || _legacyShim || _abandoned) return;
    final ProcessResult r;
    try {
      r = _shim
          ? await _ssh(
              shimRequest('yield', <String>['${config.slotIndex}', runId]),
            )
          : await _sshInput(
              '$_pathPrefix${_slotCommand('yield', runId)}',
              _slotScript(),
            );
    } on Object {
      return; // could not ask: the checkout stays this run's
    }
    if (r.exitCode != 0) {
      if (_shim &&
          distRemoteExitCode(
                r.exitCode,
                printedNothing: '${r.stdout}'.trim().isEmpty,
                stderr: '${r.stderr}',
              ) ==
              kDistShimRefused) {
        _legacyShim = true;
      }
      return;
    }
    if (distYielded('${r.stdout}')) {
      _locked = false;
      _resting = true;
    }
  }

  @override
  Future<bool> resume(
    IOSink log, {
    required bool Function() stillWanted,
  }) async {
    final DistSnapshot? snapshot = _snapshot;
    final String? runId = _runId;
    if (!_resting || snapshot == null || runId == null) return true;
    final int configured = queueWaitSeconds;
    queueWaitSeconds = kDistQueueWaitSeconds;
    try {
      // The same pauses as a first prepare: a worker that answers at once
      // (paused meanwhile, short of disk) is not asked every 3 s.
      final bool? back = await distRetryWhileBusy<bool>(
        () async {
          await _take(runId, log, step: 'take again');
          return true;
        },
        retries: kDistResumeAsks - 1,
        stillWanted: stillWanted,
      );
      if (back == null) return false;
    } finally {
      queueWaitSeconds = configured;
    }
    await _onto(snapshot, log);
    _resting = false;
    return true;
  }

  /// Pushes the snapshot to `refs/dist/<runId>` of the checkout at
  /// [remotePath] (an ssh-shim worker maps `work` / `work-N` to its own
  /// checkouts).
  Future<void> _push(
    DistSnapshot snapshot,
    String runId,
    String remotePath,
    IOSink log,
  ) async {
    final String sshCommand = <String>[
      distGitSshProgram(),
      for (final String a in _sshBase.sublist(0, _sshBase.length - 1))
        shellQuote(a),
    ].join(' ');
    final Stopwatch watch = Stopwatch()..start();
    final ProcessResult push;
    try {
      push = await _step(
        'git push',
        'git',
        <String>[
          'push',
          // Progress on stderr even though it is a pipe: the stall watchdog
          // listens to it ([kDistPushStall]).
          '--progress',
          '${config.host}:$remotePath',
          ...distPushRefspecs(snapshot, runId),
        ],
        workingDirectory: repoRoot,
        environment: <String, String>{'GIT_SSH_COMMAND': sshCommand},
        stallAfter: kDistPushStall,
      );
    } on DistWorkerStalled catch (e) {
      log.writeln('== push (stalled, ${watch.elapsed.inSeconds}s)\n$e');
      rethrow;
    }
    log
      ..writeln('== push (exit ${push.exitCode}, ${watch.elapsed.inSeconds}s)')
      ..write(push.stdout)
      ..write(distCollapseProgress('${push.stderr}'));
    if (push.exitCode != 0) {
      throw DistWorkerError(
        'git push to $name failed: '
        '${'${push.stderr}'.trim()}',
      );
    }
  }

  @override
  Future<DistBatchRun> run(
    DistBatch batch, {
    required String package,
    required List<String> flutterArgs,
    required IOSink stderrLog,
    required Duration timeout,
    int? concurrencyCap,
  }) async {
    for (final String f in batch.files) {
      if (!isSafeDistTestPath(f)) {
        throw DistWorkerError('refusing to send unsafe test path "$f"');
      }
    }
    if (!isDistPackageDir(package)) {
      throw DistWorkerError('refusing to send package "$package"');
    }
    final bool itest = batch.files.any(isDistItestPath);
    if (itest && (_shim || !batch.files.every(isDistItestPath))) {
      throw DistWorkerError(
        'integration tests run alone and never through the shim',
      );
    }
    // worker_run.sh (from the pushed snapshot, behind any shim) takes the
    // package option off and runs that package's suites.
    final List<String> args = <String>[
      if (package != kDistAppPackage)
        '$kDistPackageOption=${package.split('/').last}',
      ...flutterArgs,
    ];
    final String remote;
    if (itest) {
      remote = '${_prefix}bash fushi/tool/dist_test/worker_run.sh itest';
    } else if (_shim) {
      remote = shimRequest('run', <String>[
        '${config.slotIndex}',
        '${distEffectiveConcurrency(config.concurrency, concurrencyCap) ?? 0}',
        ...args,
      ]);
    } else {
      remote =
          '${_prefix}bash fushi/tool/dist_test/worker_run.sh '
          '${<String>['${distEffectiveConcurrency(config.concurrency, concurrencyCap) ?? 0}', ...args.map(shellQuote)].join(' ')}';
    }
    final Process process = await Process.start(distSshExecutable(), <String>[
      ..._sshBase,
      remote,
    ]);
    _process = process;
    process.stdin.write('${batch.files.join('\n')}\n');
    await process.stdin.close();
    final StringBuffer errors = StringBuffer();
    final DistBatchRun run;
    try {
      run = await _drive(
        process,
        stderrLog: stderrLog,
        timeout: timeout,
        kill: _killRemote,
        connectionFailure: (int code) => code,
        stderrCopy: errors,
      );
    } finally {
      _process = null;
    }
    final int code = distRemoteExitCode(
      run.exitCode,
      printedNothing: run.lines.isEmpty,
      stderr: errors.toString(),
    );
    if (code == kDistShimBusy) {
      final String reason = errors.toString().trim().split('\n').last.trim();
      return DistBatchRun(
        exitCode: code,
        lines: const <String>[],
        busy: reason.isEmpty ? 'busy' : reason,
      );
    }
    if (itest) {
      return DistBatchRun(
        exitCode: run.exitCode,
        lines: expandDistItestReports(run.lines),
        infraError: run.infraError,
      );
    }
    final ({List<String> lines, List<String> lcov}) split = splitDistCoverage(
      run.lines,
    );
    return DistBatchRun(
      exitCode: run.exitCode,
      lines: split.lines,
      infraError: run.infraError,
      coverage: split.lcov,
    );
  }

  @override
  Future<DistBatchRun> analyze(
    List<String> paths, {
    required List<String> options,
    required IOSink stderrLog,
    required Duration timeout,
  }) async {
    for (final String p in paths) {
      if (!isSafeDistAnalyzePath(p)) {
        throw DistWorkerError('refusing to send unsafe analyze path "$p"');
      }
    }
    return _job(
      _shim
          ? shimRequest('analyze', <String>['${config.slotIndex}', ...options])
          : '${_prefix}bash fushi/tool/dist_test/worker_analyze.sh '
                '${options.map(shellQuote).join(' ')}',
      input: paths.isEmpty ? '' : '${paths.join('\n')}\n',
      stderrLog: stderrLog,
      timeout: timeout,
    );
  }

  @override
  Future<DistBatchRun> build(
    DistBuild build, {
    required IOSink stderrLog,
    required Duration timeout,
  }) {
    // Builds download (Gradle, CMake), so they get the prepare step's
    // environment (the owner's prepare.env behind a shim).
    final String env = <String>[
      for (final MapEntry<String, String> e in config.prepareEnv.entries)
        '${e.key}=${shellQuote(e.value)}',
    ].join(' ');
    return _job(
      _shim
          ? shimRequest('build', <String>[
              '${config.slotIndex}',
              ...build.request,
            ])
          : '$_prefix${env.isEmpty ? '' : 'env $env '}'
                'bash fushi/tool/dist_test/worker_build.sh '
                '${build.request.map(shellQuote).join(' ')}',
      input: '',
      stderrLog: stderrLog,
      timeout: timeout,
    );
  }

  /// One [analyze] / [build] request: [input] on its stdin, its stdout
  /// collected. Turned down (busy), refused by an older shim, or a missing
  /// toolchain come back as not run, not as a red result.
  Future<DistBatchRun> _job(
    String remote, {
    required String input,
    required IOSink stderrLog,
    required Duration timeout,
  }) async {
    final Process process = await Process.start(distSshExecutable(), <String>[
      ..._sshBase,
      remote,
    ]);
    _process = process;
    process.stdin.write(input);
    await process.stdin.close();
    final StringBuffer errors = StringBuffer();
    final DistBatchRun run;
    try {
      run = await _drive(
        process,
        stderrLog: stderrLog,
        timeout: timeout,
        kill: _killRemote,
        connectionFailure: (int code) => code,
        stderrCopy: errors,
      );
    } finally {
      _process = null;
    }
    final String reason = errors.toString().trim().split('\n').last.trim();
    final int code = distRemoteExitCode(
      run.exitCode,
      printedNothing: run.lines.isEmpty,
      stderr: errors.toString(),
    );
    if (code == kDistShimBusy) {
      return DistBatchRun(
        exitCode: code,
        lines: const <String>[],
        busy: reason.isEmpty ? 'busy' : reason,
      );
    }
    // A shim installed before the verb existed refuses it: this machine
    // cannot take the work, which is not a red result.
    if (_shim && code == kDistShimRefused) {
      return DistBatchRun(
        exitCode: code,
        lines: const <String>[],
        infraError: 'refused by the worker shim: $reason',
      );
    }
    if (code == kDistToolchainMissing) {
      return DistBatchRun(
        exitCode: code,
        lines: const <String>[],
        infraError: reason.isEmpty ? 'toolchain missing' : reason,
      );
    }
    return run;
  }

  @override
  Future<String?> jobBlocker(DistJob job) async {
    // A trusted machine runs the checkout's own analyze script; only a
    // build depends on what is installed there.
    if (!_shim && job.build == null) return null;
    final ProcessResult r = await _hello();
    if (r.exitCode != 0) {
      return '$kDistUnreachable (exit ${r.exitCode})';
    }
    return distJobBlocker(parseDistHello('${r.stdout}'), job, shim: _shim);
  }

  /// The shim's `hello`. A trusted machine has no shim installed: the same
  /// script goes over on stdin, so both kinds report their toolchains alike.
  Future<ProcessResult> _hello() async {
    if (_shim) return _ssh('hello');
    return _sshInput(
      '${_pathPrefix}SSH_ORIGINAL_COMMAND=hello bash -s',
      File(
        '$repoRoot/fushi/tool/dist_test/worker_shim.sh',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );
  }

  Future<void> _killRemote() async {
    _process?.kill();
    await _ssh(
      _shim
          ? shimRequest('kill', <String>['${config.slotIndex}'])
          : '${_prefix}bash fushi/tool/dist_test/worker_kill.sh',
    );
  }

  @override
  Future<void> cancel() async {
    if (_process != null) await _killRemote();
  }

  @override
  Future<void> finish(String runId) async {
    if (!_asked) return;
    _asked = false;
    _locked = false;
    _resting = false;
    if (_shim) {
      await _ssh(shimRequest('finish', <String>['${config.slotIndex}', runId]));
      return;
    }
    // The run's place in the queue, its ref and (if it has it) the lock.
    await _sshInput(
      '$_pathPrefix${_slotCommand('drop', runId)}',
      _slotScript(),
    );
  }

  @override
  Future<String> status() async {
    if (_shim) {
      final ProcessResult r = await _ssh('hello');
      if (r.exitCode != 0) {
        return 'unreachable (exit ${r.exitCode}): '
            '${'${r.stderr}'.trim().split('\n').last}';
      }
      return const LineSplitter()
          .convert('${r.stdout}'.trim())
          .map((String l) => l.trim())
          .join(', ');
    }
    final ProcessResult r = await _ssh(
      '$_pathPrefix'
      r'printf "%s, " "$(flutter --version 2>/dev/null | head -1)"; '
      r'printf "%s cores, " "$(sysctl -n hw.ncpu 2>/dev/null || nproc)"; '
      r'printf "%s" "$(uptime | sed "s/.*load/load/")"',
    );
    if (r.exitCode != 0) {
      return 'unreachable (exit ${r.exitCode}): '
          '${'${r.stderr}'.trim().split('\n').last}';
    }
    return '${r.stdout}'.trim();
  }
}

/// What a run pushes to a worker's checkout: the snapshot under its run's ref
/// (deleted again when the run finishes), and HEAD under [kDistBaseRef], which
/// stays. receive-pack advertises refs only, not the detached HEAD the batches
/// run on, so without a ref that outlives the run the next push finds no
/// common history and sends the whole repository again (measured 2026-10-30:
/// 596 s to wight-win, all history sent again). Forced: the next run's HEAD
/// need not descend from this one.
List<String> distPushRefspecs(DistSnapshot snapshot, String runId) => <String>[
  '${snapshot.commit}:refs/dist/$runId',
  '+${snapshot.base}:$kDistBaseRef',
];

/// The ref [distPushRefspecs] keeps on every worker checkout.
const String kDistBaseRef = 'refs/dist/base';

/// Name of slot [slot]'s checkout on an ssh-shim worker, as `git push`
/// addresses it (the shim maps it under its own home).
String shimCheckoutName(int slot) => slot == 1 ? 'work' : 'work-$slot';

/// Words the shim accepts in a request: no quoting, no shell syntax, so the
/// request reaches it unchanged through sshd / cmd.exe / bash
/// (worker_shim.sh checks the same patterns).
final RegExp _shimWord = RegExp(r'^[A-Za-z0-9_,.:=+-]+$');

/// flutter test options the shim passes on: `--name`, `--name=value`, or a
/// plain value after one.
final RegExp _shimFlutterArg = RegExp(
  r'^(--[a-z][a-z-]*(=[A-Za-z0-9_,.:+-]*)?|[A-Za-z0-9_,.:+][A-Za-z0-9_,.:+-]*)$',
);

/// One request line for `worker_shim.sh`. Throws [DistWorkerError] for an
/// argument the shim would refuse, so the run stops here with the reason
/// instead of on the worker.
String shimRequest(String verb, List<String> args) {
  for (final String a in args) {
    if (!_shimWord.hasMatch(a) ||
        (verb == 'run' && !_shimFlutterArg.hasMatch(a))) {
      throw DistWorkerError(
        'ssh-shim workers only take plain flutter test options; '
        'cannot send "$a"',
      );
    }
  }
  return <String>[verb, ...args].join(' ');
}
