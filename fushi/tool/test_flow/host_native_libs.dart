// Before anything on this machine loads the prebuilt native libraries
// (native/<crate>/prebuilt/<host>/, the `host_test_lib`s and the app's
// bundled prebuilts of native/crates.json), they must be what the current
// source builds. Every local entry point that loads them goes through this
// file:
//   * tool/heavy.dart, for every command it runs here except the ones that
//     cannot load them ([heavyCommandSkipsHostNativeLibs]: analyze, mobile /
//     web builds) -- before the queue, and once more read-only after it holds
//     the worktree lock;
//   * tool/pre_push_check.dart, before the gates that run Flutter / Dart
//     tests (pre_push_gate_plan.dart loadsHostNativeLibs);
//   * tool/flutter_test_failures.dart and tool/comprehensive_test_runner.dart;
//   * the scheduler's local batches (sched/sched_local_runner.dart), before
//     a job's first batch here;
//   * scripts that start `flutter test|drive|run` themselves, through
//     `dart fushi/tool/ensure_native_libs.dart -- <command>`
//     ([runWithHostNativeLibs]: the check and the command under one worktree
//     lock): run_windows_itest.ps1, the design preview renderers, the melos
//     test / dev scripts.
// fushi/test/tools/host_native_libs_entry_guard_test.dart fails when a script
// starts Flutter without heavy.dart or that form.
// The dist workers elsewhere build their libraries from the snapshot's
// source (worker_prepare.sh, keyed by the same `key <crate> --features`),
// and CI builds them from source (.github/actions/host-test-libs) and exports
// `host-test-env`: the `<CRATE>_LIB`s and FUSHI_HOST_LIBS_BUILT=server|all --
// the check then answers `external` and nothing is prepared.
//
// Why (2026-11-30): a change to the SRS kernel (native/fushi_fsrs) reached a
// branch while this machine's prebuilt fushi_fsrs.dll was days old. The
// engine / server package tests of pre_push_check loaded the old library and
// failed by the dozen with `SrsCoreException(-1): caches: missing
// defaultDeck` -- the old kernel refusing the new request: a false red. The
// same staleness can hide a real Rust regression as a false green.
// tool/native_libs.ps1 already stamped what it prepared, but nothing that ran
// tests looked at the stamps.
//
// The check and the preparation are the scripts', not this file's: the
// stamp rule is implemented once, in tool/native_crates.py (`host-stale`,
// `stamp-check`), reached through `tool/native_libs.ps1 -Check` /
// `tool/native_libs.sh --check`; preparing is the same script without the
// flag (stamp matches -> skip, a sibling worktree has matching libraries ->
// copy, else build). This file only sequences them: check; when something
// does not match, take this checkout's worktree lock (heavy_job.dart
// withHeavyWorktreeLock: no test of this checkout runs meanwhile, so no
// library is swapped under a process that has it loaded, and two
// preparations do not race), check again, prepare, check a third time; and
// refuses to go on when the libraries still do not match.
import 'dart:convert';
import 'dart:io';

import 'heavy_budget.dart' show HeavyKind;
import 'heavy_job.dart'
    show
        heavyWorktreeLockSkipReason,
        kHeavyWorktreeLockEnv,
        withHeavyWorktreeLock;
import 'step_processes.dart';

/// What `host-stale` (tool/native_crates.py) says, from its `status\t<word>`
/// line -- the only part of its output this file reads.
enum HostNativeStatus {
  /// Every library is what the current source builds.
  fresh,

  /// Something is missing or stale: prepare.
  prepare,

  /// Only crates with uncommitted changes remain: no stamp can vouch for
  /// them; preparing builds them from the work tree.
  dirty,

  /// The caller built what this run loads from this source and said so
  /// (`host-test-env`'s FUSHI_HOST_LIBS_BUILT, with every `<CRATE>_LIB` of
  /// its scope; or a CI platform job's FUSHI_HOST_LIBS_BUILT=app, for the
  /// packaged prebuilts it built and then runs the app with): nothing to
  /// check or prepare.
  external,
}

/// The status of a `host-stale` run's [output], or null when it has none
/// (the check itself failed).
HostNativeStatus? parseHostNativeStatus(String output) {
  for (final String line in const LineSplitter().convert(output)) {
    final List<String> cells = line.trim().split('\t');
    if (cells.length != 2 || cells.first != 'status') continue;
    for (final HostNativeStatus s in HostNativeStatus.values) {
      if (s.name == cells[1]) return s;
    }
  }
  return null;
}

/// The `override` rows of a `host-stale` [output]: `<crate>\t<library>` for
/// every `<CRATE>_LIB` the caller set. Not checked -- the caller's choice --
/// but always shown, whatever the status.
List<String> hostNativeOverrides(String output) => <String>[
  for (final String line in const LineSplitter().convert(output))
    if (line.startsWith('override\t')) line.substring('override\t'.length),
];

/// The outcome of one script run.
typedef HostNativeStep = ({int exitCode, String output});

/// Runs one script command line (argv[0] is the executable) to its end.
typedef HostNativeRunner = Future<HostNativeStep> Function(List<String> argv);

/// Runs its argument while holding this checkout's worktree lock.
typedef HostNativeLock =
    Future<HostNativeLibsResult> Function(
      Future<HostNativeLibsResult> Function() body,
    );

/// The [HostNativeLock] of a caller that already holds the worktree lock
/// (heavy.dart once admitted, [runWithHostNativeLibs]): runs the body as is.
Future<HostNativeLibsResult> hostNativeLockHeld(
  Future<HostNativeLibsResult> Function() body,
) => body();

/// The script command line: the check (`-Check` / `--check`) or the
/// preparation. Windows runs tool/native_libs.ps1, Linux / macOS
/// tool/native_libs.sh.
List<String> hostNativeLibsCommand(
  String repoRoot, {
  required bool check,
  required bool isWindows,
}) => isWindows
    ? <String>[
        'powershell',
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        '$repoRoot/tool/native_libs.ps1',
        if (check) '-Check',
      ]
    : <String>['bash', '$repoRoot/tool/native_libs.sh', if (check) '--check'];

/// What [ensureHostNativeLibs] found and did.
class HostNativeLibsResult {
  const HostNativeLibsResult({
    required this.ok,
    required this.prepared,
    required this.message,
    this.lockWaited = Duration.zero,
  });

  /// The libraries are what the source builds (or are being built from the
  /// work tree of a crate with uncommitted changes, or come from the
  /// caller): loading them is sound.
  final bool ok;

  /// The preparation ran.
  final bool prepared;

  /// One paragraph for the log; for a failure, why nothing may run.
  final String message;

  /// How long the worktree lock took to get (zero when it was not needed):
  /// a caller that queues for a lease afterwards gives the queue only what
  /// is left of its wait limit.
  final Duration lockWaited;

  HostNativeLibsResult _waited(Duration d) => HostNativeLibsResult(
    ok: ok,
    prepared: prepared,
    message: message,
    lockWaited: d,
  );
}

/// Checks the host native libraries of [repoRoot] and prepares them when
/// they do not match the source. [check] runs the check command line,
/// [prepare] the preparation (separate so a caller can stream / watch the
/// long one), [lock] holds the worktree lock around re-check + prepare +
/// re-check (by default [withHeavyWorktreeLock], waiting at most [waitMax]:
/// past it [HeavyWaitTimeout] propagates; [hostNativeLockHeld] for a
/// caller that holds it already). Every `<CRATE>_LIB` override is written to
/// [log] (default stderr), fresh or not.
Future<HostNativeLibsResult> ensureHostNativeLibs({
  required String repoRoot,
  bool? isWindows,
  HostNativeRunner check = runHostNativeCaptured,
  HostNativeRunner prepare = runHostNativeCaptured,
  HostNativeLock? lock,
  Duration? waitMax,
  void Function(String line)? log,
}) async {
  final bool windows = isWindows ?? Platform.isWindows;
  final void Function(String) say = log ?? (String l) => stderr.writeln(l);
  final List<String> checkArgv = hostNativeLibsCommand(
    repoRoot,
    check: true,
    isWindows: windows,
  );
  final List<String> prepareArgv = hostNativeLibsCommand(
    repoRoot,
    check: false,
    isWindows: windows,
  );
  final String script = windows
      ? 'tool/native_libs.ps1'
      : 'tool/native_libs.sh';
  // Said here: PowerShell complains of a missing -File in the system's code
  // page, which was read as UTF-8 and ended the run with a FormatException.
  if (check == runHostNativeCaptured &&
      !File('$repoRoot/$script').existsSync()) {
    return HostNativeLibsResult(
      ok: false,
      prepared: false,
      message: '$repoRoot has no $script: not a checkout of this repository',
    );
  }

  /// The verdict of a check that needs no preparation, or null.
  HostNativeLibsResult? settled(
    HostNativeStatus? status,
    HostNativeStep step, {
    required bool prepared,
  }) => switch (status) {
    null => HostNativeLibsResult(
      ok: false,
      prepared: prepared,
      message:
          '$script check failed (exit ${step.exitCode}, no status line); '
          'not loading native libraries nothing vouches for:\n'
          '${step.output.trim()}',
    ),
    HostNativeStatus.fresh => HostNativeLibsResult(
      ok: true,
      prepared: prepared,
      message: prepared
          ? 'native libraries prepared ($script)'
          : 'native libraries match the source',
    ),
    HostNativeStatus.external => HostNativeLibsResult(
      ok: true,
      prepared: prepared,
      message:
          'native libraries were built by the caller from this source '
          '(FUSHI_HOST_LIBS_BUILT: <CRATE>_LIB for a test host, the packaged '
          'prebuilts for an app run)',
    ),
    HostNativeStatus.prepare || HostNativeStatus.dirty => null,
  };

  final HostNativeStep first = await check(checkArgv);
  final List<String> overrides = hostNativeOverrides(first.output);
  if (overrides.isNotEmpty) {
    say(
      'native libraries: <CRATE>_LIB overrides, loaded instead of prebuilt/ '
      'and not checked (the caller\'s choice):\n'
      '${overrides.map((String o) => '  $o').join('\n')}',
    );
  }
  final HostNativeLibsResult? early = settled(
    parseHostNativeStatus(first.output),
    first,
    prepared: false,
  );
  if (early != null) return early;

  Future<HostNativeLibsResult> locked() async {
    // Again under the lock: another entry point may have prepared them while
    // this one waited for it.
    final HostNativeStep before = await check(checkArgv);
    final HostNativeLibsResult? done = settled(
      parseHostNativeStatus(before.output),
      before,
      prepared: false,
    );
    if (done != null) return done;
    final HostNativeStep prepared = await prepare(prepareArgv);
    if (prepared.exitCode != 0) {
      return HostNativeLibsResult(
        ok: false,
        prepared: true,
        message:
            'the prebuilt native libraries do not match the source and $script '
            'could not prepare them (exit ${prepared.exitCode}); not running '
            'against the old ones (a false red, or a Rust regression hidden '
            'as green).\nWhat did not match:\n${before.output.trim()}'
            '${prepared.output.trim().isEmpty ? '' : '\n$script said:\n${_tail(prepared.output)}'}',
      );
    }
    final HostNativeStep after = await check(checkArgv);
    final HostNativeStatus? status = parseHostNativeStatus(after.output);
    if (status == HostNativeStatus.dirty) {
      return HostNativeLibsResult(
        ok: true,
        prepared: true,
        message:
            'native libraries built from the work tree (uncommitted '
            'changes; no stamp vouches for them):\n${before.output.trim()}',
      );
    }
    return settled(status, after, prepared: true) ??
        HostNativeLibsResult(
          ok: false,
          prepared: true,
          message:
              '$script finished but the native libraries still do not match '
              'the source; not running against them:\n${after.output.trim()}',
        );
  }

  Duration lockWaited = Duration.zero;
  final HostNativeLibsResult r =
      await (lock ??
          (Future<HostNativeLibsResult> Function() body) =>
              withHeavyWorktreeLock(
                repoRoot,
                'native libraries',
                body,
                waitMax: waitMax,
                waited: (Duration d) => lockWaited = d,
              ))(locked);
  return r._waited(lockWaited);
}

/// The check every admitted run makes before it starts (tool/heavy.dart
/// before its command, tool/pre_push_check.dart before each test batch): the
/// libraries were made to match before the queue, but another entry point of
/// the checkout may have swapped them while this one waited. A run that
/// [holdsWorktreeLock] (heavy_job.dart takeHeavyWorktreeLock) keeps everyone
/// else out from now on, so check again under it -- read-only when they
/// match, preparing again (under the same hold) when not. Null for a run
/// without the worktree lock (an analyze, CI, FUSHI_HEAVY=off, nested):
/// nothing here would be protected by a check now.
Future<HostNativeLibsResult?> recheckHostNativeLibsAdmitted({
  required bool holdsWorktreeLock,
  required String repoRoot,
  HostNativeRunner check = runHostNativeCaptured,
  HostNativeRunner prepare = runHostNativeStreamed,
  void Function(String line)? log,
}) async {
  if (!holdsWorktreeLock) return null;
  return ensureHostNativeLibs(
    repoRoot: repoRoot,
    check: check,
    prepare: prepare,
    lock: hostNativeLockHeld,
    log: log,
  );
}

/// Starts [command] (argv[0] the executable) and returns its exit code; the
/// child inherits this process's stdio and gets [environment] on top.
typedef HostNativeCommandRunner =
    Future<int> Function(List<String> command, Map<String, String> environment);

/// Runs [command] with the host native libraries made to match the source
/// first, the check and the command under one hold of this checkout's
/// worktree lock: no preparation of another entry point swaps a library
/// while the command has it loaded, and nothing changes them between the
/// check and the start. What `dart fushi/tool/ensure_native_libs.dart --
/// <command>` does for scripts that start Flutter themselves. Returns the
/// command's exit code, or 69 when the libraries cannot be made to match
/// (the reason on [log]); [HeavyWaitTimeout] propagates past [waitMax].
///
/// The command runs with [kHeavyWorktreeLockEnv] naming this checkout when
/// this process took the lock: a heavy.dart it starts must not wait for the
/// lock its parent holds (it still queues for a machine slot: no slot is held
/// here, so `FUSHI_HEAVY_LEASE` is not set). Its
/// [commandEnvironment] applies to it alone: the check and the preparation
/// run in this process's environment (an isolated USERPROFILE / TEMP meant
/// for the app under test would hide cargo's toolchain from a build).
Future<int> runWithHostNativeLibs({
  required String repoRoot,
  required List<String> command,
  Map<String, String> commandEnvironment = const <String, String>{},
  Duration? waitMax,
  Map<String, String>? environment,
  HostNativeRunner check = runHostNativeCaptured,
  HostNativeRunner prepare = runHostNativeStreamed,
  HostNativeCommandRunner run = runHostNativeCommand,
  HostNativeLock? lock,
  void Function(String line)? log,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final void Function(String) say = log ?? (String l) => stderr.writeln(l);
  // Whether this process takes the lock itself (not on CI / FUSHI_HEAVY=off /
  // under a parent holding it, where withHeavyWorktreeLock runs the body as
  // is and the variable is inherited already).
  final bool holds =
      lock != null || heavyWorktreeLockSkipReason(env, repoRoot) == null;
  int code = 0;
  final HostNativeLibsResult r =
      await (lock ??
          (Future<HostNativeLibsResult> Function() body) =>
              withHeavyWorktreeLock(
                repoRoot,
                'native libraries + ${command.first}',
                body,
                waitMax: waitMax,
                environment: env,
              ))(() async {
        final HostNativeLibsResult native = await ensureHostNativeLibs(
          repoRoot: repoRoot,
          check: check,
          prepare: prepare,
          lock: hostNativeLockHeld,
          log: say,
        );
        if (!native.ok) return native;
        if (native.prepared) say(native.message);
        code = await run(command, <String, String>{
          ...commandEnvironment,
          if (holds) kHeavyWorktreeLockEnv: repoRoot,
        });
        return native;
      });
  if (!r.ok) {
    say(r.message);
    return 69;
  }
  return code;
}

/// Starts [command] with inherited stdio (through the shell on Windows, so a
/// bare `flutter` / `melos` resolves to its .bat) and waits for it.
Future<int> runHostNativeCommand(
  List<String> command,
  Map<String, String> environment,
) async {
  // A path to an existing file starts as is: an .exe then gets its arguments
  // verbatim, and a flutter.bat gets exactly the cmd.exe parsing Windows gives
  // a batch file started by anyone (run_windows_itest.ps1 passes
  // --dart-define values with % / ^ through no more than that). Only a bare
  // name (`flutter`, `melos`) needs the shell to find its .bat on PATH.
  final bool resolved =
      File(command.first).isAbsolute && File(command.first).existsSync();
  // Tied to all it starts (step_processes.dart): what it leaves behind ends
  // with it.
  return inStepProcesses((StepProcesses steps) async {
    try {
      final Process p = await steps.start(
        command.first,
        command.sublist(1),
        environment: environment,
        shellOnWindows: !resolved,
        mode: ProcessStartMode.inheritStdio,
      );
      return await p.exitCode;
    } on ProcessException catch (e) {
      stderr.writeln('cannot start ${command.first}: ${e.message}');
      return 127;
    }
  });
}

String _tail(String output, {int lines = 30}) {
  final List<String> all = const LineSplitter().convert(output.trim());
  return (all.length <= lines ? all : all.sublist(all.length - lines)).join(
    '\n',
  );
}

/// Runs [argv] and collects its output (stdout and stderr, UTF-8 -- the
/// scripts print UTF-8). A command that cannot start at all is exit 127.
Future<HostNativeStep> runHostNativeCaptured(List<String> argv) async {
  try {
    final ProcessResult r = await Process.run(
      argv.first,
      argv.sublist(1),
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    return (exitCode: r.exitCode, output: '${r.stdout}${r.stderr}');
  } on ProcessException catch (e) {
    return (exitCode: 127, output: 'cannot start ${argv.first}: ${e.message}');
  }
}

/// Runs [argv] with its output going straight to this process's stderr as it
/// comes (a build can take minutes), keeping the tail for the message.
Future<HostNativeStep> runHostNativeStreamed(List<String> argv) =>
    // Tied to all it starts (step_processes.dart): a build's compiler
    // processes end with it.
    inStepProcesses((StepProcesses steps) async {
      final Process p;
      try {
        p = await steps.start(argv.first, argv.sublist(1));
      } on ProcessException catch (e) {
        return (
          exitCode: 127,
          output: 'cannot start ${argv.first}: ${e.message}',
        );
      }
      final StringBuffer out = StringBuffer();
      void forward(String chunk) {
        stderr.write(chunk);
        out.write(chunk);
      }

      final Future<void> piped = Future.wait(<Future<void>>[
        p.stdout
            .transform(const Utf8Decoder(allowMalformed: true))
            .forEach(forward),
        p.stderr
            .transform(const Utf8Decoder(allowMalformed: true))
            .forEach(forward),
      ]);
      await p.stdin.close();
      final int code = await p.exitCode;
      // What it left behind first: a leftover holding the pipes would keep
      // them open.
      await steps.end(p);
      await piped;
      return (exitCode: code, output: out.toString());
    });

String _launcherName(String exe) {
  final String last = exe.replaceAll(r'\', '/').split('/').last.toLowerCase();
  return last.replaceFirst(RegExp(r'\.(bat|exe|cmd)$'), '');
}

/// `flutter build` targets that package nothing from the host prebuilts.
const Set<String> _nonHostBuildTargets = <String>{
  'apk',
  'appbundle',
  'aar',
  'ios',
  'ipa',
  'ios-framework',
  'web',
};

/// Whether heavy.dart may run [command] (of [kind]) here without first
/// making the host native libraries match the source. The default is to
/// check: only what cannot load or package them is let through -- an
/// analyze, a gradle / Xcode build, a `flutter build` for a mobile / web
/// target, `pub` / `format`. Judging the other way round (matching what looks
/// like a test) missed every wrapper script that starts Flutter itself.
bool heavyCommandSkipsHostNativeLibs(List<String> command, HeavyKind kind) {
  if (kind == HeavyKind.analyze || kind == HeavyKind.native) return true;
  if (command.isEmpty) return true;
  String name = _launcherName(command.first);
  List<String> rest = command.skip(1).toList();
  if (name == 'fvm' && rest.isNotEmpty) {
    name = _launcherName(rest.first);
    rest = rest.skip(1).toList();
  }
  if (name == 'gradlew' || name == 'gradle' || name == 'xcodebuild') {
    return true;
  }
  final List<String> positional = rest
      .where((String a) => !a.startsWith('-'))
      .toList();
  final String? sub = positional.isEmpty ? null : positional.first;
  if (name == 'flutter' || name == 'dart') {
    if (sub == null) return true; // `flutter --version`
    if (const <String>{'pub', 'format', 'analyze', 'doctor'}.contains(sub)) {
      return true;
    }
    if (name == 'flutter' && sub == 'build') {
      return positional.length > 1 &&
          _nonHostBuildTargets.contains(positional[1]);
    }
  }
  return false;
}
