// The dist worker config (`fushi/tool/dist_test/workers.local.json`, see
// `workers.example.json` next to it) and the plumbing every remote node of
// the scheduler (sched_remote_ssh.dart) shares: ssh options, shim request
// lines, decoding a worker's exit codes, the limits of its prepare steps.
// Pure apart from reading the environment; unit-tested
// (test/tools/sched_worker_config_test.dart).
//
// Connections only ever go from this machine to a worker. Every ssh / git
// call carries [kDistSshOptions], which turn off agent, X11 and port
// forwarding: with agent forwarding on, an admin of the worker could use this
// machine's agent to log in elsewhere as you.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../test_flow/dist_plan.dart'
    show DistPlatform, kDistItestCapability, kDistToolchainMissing;
import '../test_flow/heavy_budget.dart'
    show HeavyBudgetShare, kHeavyBudgetShare;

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

/// The same on a remote Windows worker (worker_run.sh's `max_chars`; Git
/// Bash starts flutter without cmd.exe, so only Windows' 32767 cap applies).
const int kRemoteWindowsMaxCommandChars = 24000;

/// The ssh client for remote commands. On Windows the system OpenSSH
/// (native Win32 pipes): Git for Windows' msys `ssh.exe`, which PATH often
/// finds first, emulates select() over the pipes Dart hands it and stalled a
/// batch mid-line (the remote run had finished; the stream never arrived).
/// `FUSHI_DIST_SSH` overrides. The snapshot push keeps git's own ssh.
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

/// The line a worker script writes to **stdout** as the last thing before
/// it exits from work it started (worker_proc.sh `WP_EXIT`, `wp_exit`):
/// `<marker> <nonce> <exit code>[ <field>...]` ([DistExitStatus]) -- at the end of a batch / analyze /
/// build / prepare (worker_watch.sh) and in its TERM / INT / HUP trap. On stdout, after everything the
/// work printed there, so whoever reads it has the work's whole output
/// (BUG-5974). Not written when the script turns the work down before it
/// starts (busy, refused, short of memory, toolchain missing): those keep
/// their tags ([distRemoteExitCode]). Not part of the step's output. Read
/// with [DistExitLine] only.
const String kDistExitMarker = '::fushi-dist exit::';

/// The exit line one remote step may end with ([kDistExitMarker]), and the
/// only reader of it. The scheduler makes a [nonce] for each step and sends
/// it in the step's environment (`DIST_EXIT_NONCE`, [env]); worker_proc.sh
/// takes it out of the environment before the work starts, so nothing the
/// work prints can know it. A line counts only when it is, byte for byte,
/// `<marker> <nonce> <code>` and the **last line** of the step's stdout:
/// a test or a build log that prints a marker line (its own nonce, an old
/// one, padded, or followed by more output) is output, not the step's end,
/// and a session cut after such a line has no exit line -- the link, not a
/// verdict (BUG-5974).
final class DistExitLine {
  DistExitLine(this.nonce) : _prefix = '$kDistExitMarker $nonce ' {
    if (!_nonceShape.hasMatch(nonce)) {
      throw ArgumentError.value(nonce, 'nonce', 'not 16-64 lowercase hex');
    }
  }

  /// A fresh line for one step: 128 bits from a secure source.
  factory DistExitLine.fresh([Random? random]) {
    final Random r = random ?? Random.secure();
    return DistExitLine(
      <String>[
        for (int i = 0; i < 16; i++)
          r.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join(),
    );
  }

  static final RegExp _nonceShape = RegExp(r'^[0-9a-f]{16,64}$');
  static final RegExp _code = RegExp(r'^-?[0-9]{1,9}$');
  static final RegExp _field = RegExp(r'^([a-z][a-z-]*)=([0-9][0-9/]*)$');
  static final RegExp _overCap = RegExp(r'^([0-9]{1,9})/([0-9]{1,9})$');
  static final RegExp _count = RegExp(r'^[0-9]{1,9}$');

  final String nonce;
  final String _prefix;

  /// The environment word that sends [nonce] to the worker script.
  String get env => 'DIST_EXIT_NONCE=$nonce';

  /// How the work ended, as [line] says when it is this step's exit line,
  /// exactly (no trimming: a padded line is output); null for any other
  /// line. After the code, single-space-separated `<key>=<value>` fields
  /// ([DistExitStatus]): a known key with a malformed value makes the line
  /// output (no exit line), an unknown key is passed over (a newer
  /// worker's). Whether it is the last line is the caller's to know
  /// ([DistExitTail], [split]).
  DistExitStatus? status(String line) {
    if (!line.startsWith(_prefix)) return null;
    final List<String> words = line.substring(_prefix.length).split(' ');
    if (!_code.hasMatch(words.first)) return null;
    ({int capMb, int seenMb})? overCap;
    int? oomKills;
    for (final String w in words.skip(1)) {
      final RegExpMatch? f = _field.firstMatch(w);
      if (f == null) return null;
      final String value = f[2]!;
      switch (f[1]!) {
        case kDistExitOverCapField:
          final RegExpMatch? o = _overCap.firstMatch(value);
          if (o == null || overCap != null) return null;
          overCap = (capMb: int.parse(o[1]!), seenMb: int.parse(o[2]!));
        case kDistExitOomKillField:
          if (!_count.hasMatch(value) || oomKills != null) return null;
          oomKills = int.parse(value);
      }
    }
    return DistExitStatus(
      code: int.parse(words.first),
      overCap: overCap,
      oomKills: oomKills,
    );
  }

  /// The code of [status], for a step whose fields do not matter (a
  /// prepare: worker_watch.sh samples no memory).
  int? code(String line) => status(line)?.code;

  /// A step's whole stdout read at once: the code of its exit line when its
  /// last line is one (null otherwise) and the output without that line.
  ({int? marked, String out}) split(String stdout) {
    final List<String> lines = const LineSplitter().convert(stdout);
    final int? marked = lines.isEmpty ? null : code(lines.last);
    if (marked == null) return (marked: null, out: stdout);
    lines.removeLast();
    return (marked: marked, out: lines.map((String l) => '$l\n').join());
  }
}

/// [DistExitLine] over a step's stdout as it streams, line by line: a line
/// that looks like the exit line is held back until the next one comes (it
/// was output, and goes on as such) or the stream ends (it was the last:
/// [marked]).
final class DistExitTail {
  DistExitTail(this.line, this.onOutput);

  /// Null: the step was sent no nonce, so it has no exit line.
  final DistExitLine? line;

  /// Every line of the step's output, in order.
  final void Function(String line) onOutput;

  String? _held;
  DistExitStatus? _heldStatus;

  /// The next stdout line.
  void add(String l) {
    final String? held = _held;
    if (held != null) {
      _held = null;
      _heldStatus = null;
      onOutput(held);
    }
    final DistExitStatus? c = line?.status(l);
    if (c != null) {
      _held = l;
      _heldStatus = c;
      return;
    }
    onOutput(l);
  }

  /// What the exit line says once stdout has ended: the last line's when
  /// it was the exit line.
  DistExitStatus? get marked => _heldStatus;
}

/// The exit line's field ([DistExitStatus.overCap]) `over-cap=<cap>/<seen>`:
/// the work's sampler ended it past its memory ceiling (worker_proc.sh
/// wp_mem_watch / wp_work_end).
const String kDistExitOverCapField = 'over-cap';

/// The exit line's field ([DistExitStatus.oomKills]) `oom-kill=<n>`: the
/// kernel's OOM killer ended processes on the machine while the work ran.
const String kDistExitOomKillField = 'oom-kill';

/// How a remote work ended, as its exit line says it ([DistExitLine]):
/// its exit code and what makes that code no verdict. The one source of
/// those facts (BUG-5993): the worker's sampler ends a `flutter test` past
/// its ceiling with a TERM, and flutter exits 0 on it, so the code alone
/// reads as green; the stderr line that once said "over its ceiling" was
/// lost on self-mac's long batches and 100+ suites went down as red. Said
/// in the same line as the code, the two arrive together or not at all.
final class DistExitStatus {
  const DistExitStatus({required this.code, this.overCap, this.oomKills});

  /// The work's exit code.
  final int code;

  /// The work's sampler ended it past [capMb] (its ceiling DIST_MEM_CAP_MB,
  /// or the estimate it outgrew while the machine ran short) at [seenMb].
  final ({int capMb, int seenMb})? overCap;

  /// Processes the kernel's OOM killer ended on the machine while the work
  /// ran (the machine's counter: another slot's kills count too).
  final int? oomKills;

  /// The code when the work ended the way a SIGKILL from outside ends it
  /// -- 137 (128 + 9), or 247 (flutter analyze when its analysis server got
  /// -9) -- and its own sampler did not end it: the kernel's OOM killer
  /// (Linux) or jetsam (macOS). Nothing that ran to its end exits so.
  int? get killedExit =>
      overCap == null && (code == 137 || code == 247) ? code : null;

  @override
  bool operator ==(Object other) =>
      other is DistExitStatus &&
      other.code == code &&
      other.overCap == overCap &&
      other.oomKills == oomKills;

  @override
  int get hashCode => Object.hash(code, overCap, oomKills);

  @override
  String toString() =>
      'DistExitStatus($code'
      '${overCap == null ? '' : ', over-cap ${overCap!.capMb}/${overCap!.seenMb}'}'
      '${oomKills == null ? '' : ', oom-kill $oomKills'})';
}

/// The line worker_run.sh writes to stderr when, as its batch ends, its own
/// temp directory (TMPDIR of the tests) or what it put there is gone
/// (worker_proc.sh `WP_TMP_GONE`): `<marker> <what>`. Something outside
/// the batch removed it while the batch ran (BUG-5973). Not part of the
/// step's output.
const String kDistTmpGoneMarker = '::fushi-dist tmp-gone::';

/// The line worker_run.sh writes to stderr for each temp directory of an
/// earlier batch of its checkout it removes before it starts
/// (worker_proc.sh `WP_SWEPT`): `<marker> <path>`. If that batch was still
/// running, this is who removed its temp directory (BUG-5973). Not part of
/// the step's output.
const String kDistSweptMarker = '::fushi-dist swept::';

/// What a [kDistTmpGoneMarker] / [kDistSweptMarker] line says (null: the
/// line is neither).
({String? tmpGone, String? swept})? distWorkerTmpLine(String line) {
  final String l = line.trim();
  if (l.startsWith('$kDistTmpGoneMarker ')) {
    return (
      tmpGone: l.substring(kDistTmpGoneMarker.length).trim(),
      swept: null,
    );
  }
  if (l.startsWith('$kDistSweptMarker ')) {
    return (tmpGone: null, swept: l.substring(kDistSweptMarker.length).trim());
  }
  return null;
}

/// How a remote step's ssh session ended, as far as this end can tell
/// ([distRemoteEnd]).
sealed class DistRemoteEnd {
  const DistRemoteEnd();
}

/// The worker script said, as its last line, the exit code of its work
/// ([kDistExitMarker]): that is the step's verdict, whatever ssh's own exit
/// code (a 255 included: the work's own 255 is red, not a dropped link).
final class DistRemoteMarked extends DistRemoteEnd {
  const DistRemoteMarked(this.status);
  final DistExitStatus status;
  int get code => status.code;
}

/// The step was sent a nonce and its work started (ssh exited 0, or it
/// printed on stdout), yet no exit line came: how the work ended was lost
/// on the way, and its code is no verdict (BUG-5993: a batch its sampler
/// ended went down as ssh's 0). A turn-down before the work starts prints
/// nothing on stdout and exits non-zero ([DistRemoteUnmarked]).
final class DistRemoteNoExitLine extends DistRemoteEnd {
  const DistRemoteNoExitLine(this.sshExit);
  final int sshExit;
}

/// ssh exited [kSshConnectionFailure] and no exit line came: the
/// connection failed (or dropped before the work could report), a failure
/// of the node and no verdict on the work.
final class DistRemoteConnectionLost extends DistRemoteEnd {
  const DistRemoteConnectionLost(this.sshExit);
  final int sshExit;
}

/// ssh's exit code is negative and no exit line came: the remote command
/// was ended by a signal (Windows OpenSSH reports a remote `exit-signal`
/// so, measured 2026-12-08: -1 with nothing on stderr). The process ended
/// abnormally; its code is no verdict on the work.
final class DistRemoteAbnormal extends DistRemoteEnd {
  const DistRemoteAbnormal(this.sshExit);
  final int sshExit;
}

/// No exit line (a turn-down before the work started, or a worker whose
/// scripts predate the line): ssh's exit code, read back from the stderr
/// tag where a Windows sshd squashed it ([distRemoteExitCode]).
final class DistRemoteUnmarked extends DistRemoteEnd {
  const DistRemoteUnmarked(this.code);
  final int code;
}

/// How a remote step ended: [marked] is what its exit line said
/// ([DistExitLine]: this step's nonce, the last line of its stdout), null
/// when none came; [exitLineSent]: the step was sent a nonce, so a work
/// that started owes one ([DistRemoteNoExitLine]); [sshExit] is ssh's exit
/// code. Every ssh step is read
/// through this -- batches, prepares and the control steps (lock, kill,
/// install, probe), which have no exit line -- so a dropped link or a
/// remote process ended by a signal is never taken for an exit code of the
/// far end's script.
DistRemoteEnd distRemoteEnd(
  int sshExit, {
  required DistExitStatus? marked,
  required bool exitLineSent,
  required bool printedNothing,
  required String stderr,
}) {
  if (marked != null) return DistRemoteMarked(marked);
  if (sshExit == kSshConnectionFailure) {
    return DistRemoteConnectionLost(sshExit);
  }
  if (sshExit < 0) return DistRemoteAbnormal(sshExit);
  if (exitLineSent && (sshExit == 0 || !printedNothing)) {
    return DistRemoteNoExitLine(sshExit);
  }
  return DistRemoteUnmarked(
    distRemoteExitCode(sshExit, printedNothing: printedNothing, stderr: stderr),
  );
}

/// What a session that brought no exit code of the far end's script was
/// ([DistRemoteConnectionLost], [DistRemoteAbnormal],
/// [DistRemoteNoExitLine]), in words; null for
/// one that did ([DistRemoteMarked], [DistRemoteUnmarked]).
String? distRemoteNoAnswer(DistRemoteEnd end) => switch (end) {
  DistRemoteConnectionLost(sshExit: final int e) =>
    'ssh connection failed (exit $e, no exit line from the worker)',
  DistRemoteAbnormal(sshExit: final int e) =>
    'the remote process ended abnormally (ssh exit $e: ended by a signal, '
        'no exit line from the worker)',
  DistRemoteNoExitLine(sshExit: final int e) =>
    'the work ran but its exit line never came (ssh exit $e): how it '
        'ended was lost on the way, no verdict',
  DistRemoteMarked() || DistRemoteUnmarked() => null,
};

enum DistWorkerKind {
  /// This checkout (the scheduler's local node).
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
    this.scratchDir,
    this.path = const <String>[],
    this.prepareEnv = const <String, String>{},
    this.concurrency,
    this.capabilities = const <String>{},
    this.slots = 1,
    this.nativePeer,
    this.slotIndex = 1,
    this.memBudgetShare = kHeavyBudgetShare,
    this.dedicatedMemory = false,
    this.standby = false,
  });

  /// The share of the machine's RAM its heavy work may book, its limit
  /// (heavy_budget.dart defaultHeavyBudgetMb): `"memBudgetShare": "4/5"` in
  /// workers.local.json, else [kHeavyBudgetShare] (3/4). For a machine whose
  /// owner sets its own share (2026-12-02: the dedicated workers self-linux,
  /// self-mac and wight-mac at 4/5, no desktop of anyone's to leave room
  /// for; their worker's admission by available memory stays the guard).
  /// The node's limit is never more than its RAM less what it keeps free
  /// (sched_model.dart schedRemoteLimitMb), whatever the share: a share
  /// near the whole RAM would otherwise let the scheduler send batches the
  /// worker could never admit.
  /// Not on a `kind: local` entry: this machine's budget is
  /// FUSHI_HEAVY_BUDGET_MB.
  final HeavyBudgetShare memBudgetShare;

  /// Explicitly opt a dedicated worker into a smaller OS reserve. Never
  /// infer this from the host name or an existing budget share.
  final bool dedicatedMemory;

  /// A remote its owner keeps in reserve (workers.local.json `standby`):
  /// its time is priced above a regular remote's and below this machine's
  /// (sched_model.dart SchedNode.timePrice), so it takes a batch when it is
  /// faster than a regular remote slot by more than that price.
  final bool standby;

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

  /// `"scratchDir"` (ssh-trusted only): the absolute directory on the worker
  /// its batches' temp roots go in (worker_run.sh DIST_SCRATCH_DIR,
  /// BUG-5982) -- on disk, never a tmpfs. Null: the worker's own setting
  /// (~/.fushi-dist/scratch-dir), else /var/tmp. A shim worker's is its
  /// owner's setting there.
  final String? scratchDir;

  /// Entries prepended to the remote PATH (a non-interactive ssh shell does
  /// not read the login profile). `$HOME` is expanded remotely.
  final List<String> path;

  /// Extra environment for the prepare step only (pub get / native builds /
  /// hook downloads), e.g. a proxy. Tests run without it, as on CI.
  final Map<String, String> prepareEnv;

  /// `flutter test --concurrency`; null = flutter's default.
  final int? concurrency;

  /// As written in the config. Only the configured kinds count
  /// (dist_plan.dart kDistConfiguredCapabilities: golden, realdata, itest);
  /// host executables listed here (ffmpeg, chrome ... in older configs) are
  /// ignored: the scheduler's probe finds them (sched_exes.dart).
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
    scratchDir: scratchDir,
    path: path,
    prepareEnv: prepareEnv,
    concurrency: concurrency,
    capabilities: capabilities,
    nativePeer: workdir,
    slotIndex: index,
    memBudgetShare: memBudgetShare,
    dedicatedMemory: dedicatedMemory,
    standby: standby,
  );

  static final RegExp _name = RegExp(r'^[A-Za-z0-9_-]+$');
  static final RegExp _host = RegExp(r'^[A-Za-z0-9_.-]+@[A-Za-z0-9_.:-]+$');
  static final RegExp _relPath = RegExp(r'^[A-Za-z0-9_./-]+$');
  static final RegExp _pathEntry = RegExp(r'^[A-Za-z0-9_./$~-]+$');
  static final RegExp _envKey = RegExp(r'^[A-Z_][A-Z0-9_]*$');
  static final RegExp _absPath = RegExp(r'^/[A-Za-z0-9_./-]*$');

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
        'scratchDir',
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
    final String scratch = str('scratchDir');
    if (scratch.isNotEmpty) {
      if (kind != DistWorkerKind.sshTrusted) {
        throw DistConfigError(
          'worker $name: "scratchDir" is for ssh-trusted workers (a local '
          'batch uses this machine\'s temp dir)',
        );
      }
      if (!_absPath.hasMatch(scratch) || scratch.split('/').contains('..')) {
        throw DistConfigError(
          'worker $name: "scratchDir" must be a plain absolute path',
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
    final Object? dedicated = json['dedicatedMemory'];
    if (json.containsKey('dedicatedMemory') &&
        (dedicated is! bool || kind == DistWorkerKind.local)) {
      throw DistConfigError(
        'worker $name: dedicatedMemory must be a boolean on a remote worker',
      );
    }
    final Object? standby = json['standby'];
    if (json.containsKey('standby') &&
        (standby is! bool || kind == DistWorkerKind.local)) {
      throw DistConfigError(
        'worker $name: standby must be a boolean on a remote worker',
      );
    }
    final Object? slots = json['slots'];
    if (slots != null && (slots is! int || slots < 1 || slots > 8)) {
      throw DistConfigError('worker $name: slots must be 1..8');
    }
    if (kind == DistWorkerKind.local && slots != null && slots != 1) {
      throw DistConfigError('worker $name: a local worker has one slot');
    }
    final String identity = str('identity');
    HeavyBudgetShare share = kHeavyBudgetShare;
    if (json.containsKey('memBudgetShare')) {
      if (kind == DistWorkerKind.local) {
        throw DistConfigError(
          'worker $name: "memBudgetShare" is for other machines; this '
          'machine\'s budget is FUSHI_HEAVY_BUDGET_MB',
        );
      }
      final RegExpMatch? m = RegExp(
        r'^\s*(\d+)\s*/\s*(\d+)\s*$',
      ).firstMatch(str('memBudgetShare'));
      final int? num = m == null ? null : int.tryParse(m[1]!);
      final int? den = m == null ? null : int.tryParse(m[2]!);
      if (num == null || den == null || num < 1 || num > den) {
        throw DistConfigError(
          'worker $name: "memBudgetShare" must be a fraction of the RAM '
          'like "4/5" (0 < share <= 1)',
        );
      }
      share = (num: num, den: den);
    }
    return DistWorkerConfig(
      name: name,
      kind: kind,
      platform: platform,
      host: host,
      identity: identity.isEmpty ? null : identity,
      workdir: workdir,
      seedRepo: seed.isEmpty ? null : seed,
      scratchDir: scratch.isEmpty ? null : scratch,
      path: path,
      prepareEnv: prepareEnv,
      concurrency: concurrency as int?,
      capabilities: <String>{
        for (final Object? c
            in (json['capabilities'] as List<Object?>?) ?? <Object?>[])
          if (c is String) c,
      },
      slots: (slots as int?) ?? 1,
      memBudgetShare: share,
      dedicatedMemory: dedicated == true,
      standby: standby == true,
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

/// Each worker of a config [readDistWorkers] accepts, by name, as its entry
/// is written there (SchedRemoteEntry.spec): the whole entry, so no field can
/// be forgotten here.
Map<String, String> distWorkerSpecs(String text) => <String, String>{
  for (final Object? w
      in (jsonDecode(text) as Map<String, Object?>)['workers']!
          as List<Object?>)
    if (w is Map<String, Object?>) '${w['name']}': jsonEncode(w),
};

/// POSIX single-quote.
String shellQuote(String s) => "'${s.replaceAll("'", r"'\''")}'";

/// worker_shim.sh's `hello` (`key=value` lines).
Map<String, String> parseDistHello(String text) => <String, String>{
  for (final String line in const LineSplitter().convert(text))
    if (line.contains('='))
      line.substring(0, line.indexOf('=')).trim(): line
          .substring(line.indexOf('=') + 1)
          .trim(),
};

class DistWorkerError implements Exception {
  DistWorkerError(this.message, {this.waited = Duration.zero});
  final String message;

  /// How long the step that failed took, the worker's own wait included
  /// (its queue): the ask began this long before the error.
  final Duration waited;
  @override
  String toString() => message;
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

/// How much longer than the queue wait it asked for an ask for a checkout
/// (`lock` / `init`) may take: the connection, and worker_kill.sh ending
/// what a run that is gone left on the checkout (TERM, 10 s, KILL).
const Duration kDistTakeGrace = Duration(seconds: 90);

/// The line a worker script writes to stderr every 30 s while a batch, an
/// analyze or a build runs (tool/dist_test/worker_proc.sh `WP_ALIVE`): the
/// write is how it notices that this end is gone. Not part of the step's
/// output.
const String kDistAliveMarker = '::fushi-dist alive::';

/// The line a worker script writes to stderr as its work ends
/// (worker_proc.sh `WP_PEAK`): `<marker> <MB>`, the most memory its work's
/// process groups took together, sampled every 0.2 s for the first two
/// seconds and every 2 s after, the sample taken as it started left out
/// (resident set of every process in the group: the remote counterpart of
/// this machine's Job peak). Not part of the step's output. A value of 0 or
/// less is no measurement ([distWorkerMemoryLine]).
const String kDistPeakMarker = '::fushi-dist peak-mb::';

/// The line a worker script writes in place of [kDistPeakMarker] when it
/// measured no peak (worker_proc.sh `WP_PEAK_NONE`): `<marker> <why>` --
/// the work ended before a second look, or this machine's process memory
/// cannot be read (Git Bash). Not sampled is no measurement and never a 0:
/// such a run adds nothing to what its memory key books.
const String kDistPeakNoneMarker = '::fushi-dist peak-none::';

/// The line a worker script writes to stderr when the machine cannot give
/// its work the memory the scheduler estimated (worker_proc.sh
/// `WP_MEM_SHORT`, wp_mem_admit): `<marker> <need> <available> <held>
/// <floor>` in MB -- what the machine had available, what other admitted
/// works still hold back, and what is to stay free. The script then exits
/// [kDistMemShortExit] without starting anything.
const String kDistMemShortMarker = '::fushi-dist mem-short::';
const int kDistMemShortExit = 77;

/// What a worker said about the machine's memory when it refused a work
/// ([kDistMemShortMarker]), in MB.
typedef DistMemShort = ({int needMb, int availMb, int heldMb, int floorMb});

/// The line a worker script writes to stderr when it admitted its work
/// (worker_proc.sh `WP_MEM_ROOM`, wp_mem_admit): `<marker> <MB>`, the most
/// the machine could have granted at that moment (available - held -
/// floor), the work itself not counted. A worker older than it says
/// nothing (BUG-6441).
const String kDistMemRoomMarker = '::fushi-dist mem-room::';

/// What a worker's memory lines on stderr say ([distWorkerMemoryLine]):
/// accounting (its peak) and a turn-down before anything started
/// (mem-short), or the room it was admitted in. Never how a work that ran ended -- past its ceiling, the
/// OOM killer, a SIGKILL from outside: that is the exit line's alone
/// ([DistExitStatus], BUG-5993), so nothing here can make a code a verdict
/// or not.
typedef DistWorkerMemory = ({
  int? peakMb,
  String? peakNone,
  DistMemShort? memShort,
  int? roomMb,
});

/// What a worker's memory lines in [line] say: its peak, that the machine
/// could not admit it, or the room it was admitted in; null for any other line.
DistWorkerMemory? distWorkerMemoryLine(String line) {
  final String l = line.trim();
  List<int>? numbers(String marker, int count) {
    if (!l.startsWith('$marker ')) return null;
    final List<int?> w = <int?>[
      for (final String s
          in l.substring(marker.length).trim().split(RegExp(r'\s+')))
        int.tryParse(s),
    ];
    if (w.length != count || w.contains(null)) return null;
    return <int>[for (final int? n in w) n!];
  }

  if (l.startsWith('$kDistPeakNoneMarker ') || l == kDistPeakNoneMarker) {
    final String why = l.substring(kDistPeakNoneMarker.length).trim();
    return (
      peakMb: null,
      peakNone: why.isEmpty ? 'not sampled' : why,
      memShort: null,
      roomMb: null,
    );
  }
  final List<int>? peak = numbers(kDistPeakMarker, 1);
  if (peak != null) {
    // A scheduler older than the sampler's first-sample rule (or anything
    // else) saying 0: no process took nothing, so it measured nothing.
    return (
      peakMb: peak[0] > 0 ? peak[0] : null,
      peakNone: peak[0] > 0 ? null : 'reported ${peak[0]} MB',
      memShort: null,
      roomMb: null,
    );
  }
  final List<int>? short = numbers(kDistMemShortMarker, 4);
  if (short != null) {
    return (
      peakMb: null,
      peakNone: null,
      memShort: (
        needMb: short[0],
        availMb: short[1],
        heldMb: short[2],
        floorMb: short[3],
      ),
      roomMb: null,
    );
  }
  final List<int>? room = numbers(kDistMemRoomMarker, 1);
  if (room != null) {
    return (peakMb: null, peakNone: null, memShort: null, roomMb: room[0]);
  }
  return null;
}

/// Output of a prepare that says the machine itself refuses what every
/// prepare needs, whatever the snapshot: the line that says so, or null.
/// Such a node is quarantined at once (sched_remote_nodes.dart
/// SchedRemoteNodeState.noteInfra) instead of being
/// tried again with every new dependency set (2026-12-02: wight-win failed
/// 139 of 140 batches in `pub get`, "untrusted mount point", errno 448 --
/// Windows refusing to traverse junctions in that session, BUG-5745).
///
/// Not a 448 on a path under .dart_tool/fushi_patched: those junctions came
/// from the snapshot's own patched_pub.dart, one from before BUG-5805 (the
/// current one copies there on Windows), so that is the snapshot's prepare
/// failure; a node must not go unhealthy for hours because one run came
/// from an old branch.
String? distMachineFailureLine(String output) {
  for (final String line in output.split('\n')) {
    final String l = line.toLowerCase();
    if (!l.contains('untrusted mount point') &&
        !l.contains('errno = 448') &&
        !line.contains('不受信任的装入点')) {
      continue;
    }
    if (l.replaceAll(r'\', '/').contains('.dart_tool/fushi_patched/')) {
      continue;
    }
    return line.trim();
  }
  return null;
}

/// Output of a test batch that ran no test (no event of `flutter test
/// --reporter json` came back) that says the machine itself would not let
/// it -- a file of the checkout held by a process outside the batch, access
/// refused -- or what [distMachineFailureLine] says: the line that says so,
/// or null. Such a batch is no verdict on its units; the node is
/// quarantined at once (BUG-6029: wight-win ended every batch in 40 s with
/// `Flutter failed to delete file at ".../native_assets/windows/
/// sqlite3.dll". The flutter tool cannot access the file or directory.`,
/// and 1017 suites went down as new reds that never started).
///
/// Read only for a batch with no test event: a test's own output may say
/// any of these.
String? distNodeRefusalLine(String output) {
  final String? machine = distMachineFailureLine(output);
  if (machine != null) return machine;
  for (final String line in output.split('\n')) {
    final String l = line.toLowerCase();
    if (l.contains('failed to delete file') ||
        l.contains('cannot access the file') ||
        l.contains('being used by another process') ||
        l.contains('access is denied') ||
        l.contains('device or resource busy') ||
        line.contains('拒绝访问') ||
        line.contains('另一个程序正在使用此文件')) {
      return line.trim();
    }
  }
  return null;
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

/// The ref of the base commit kept on every worker checkout
/// (sched_remote_ssh.dart schedPushRefspecs).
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
