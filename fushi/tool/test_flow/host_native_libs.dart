// Before anything on this machine loads the prebuilt native libraries
// (native/<crate>/prebuilt/<host>/, the `host_test_lib`s and the app's
// bundled prebuilts of native/crates.json), they must be what the current
// source builds. Every local entry point that loads them calls
// [ensureHostNativeLibs] first:
//   * tool/heavy.dart, for every command it runs here except the ones that
//     cannot load them ([heavyCommandSkipsHostNativeLibs]: analyze, mobile /
//     web builds);
//   * tool/pre_push_check.dart, before the gates that run Flutter / Dart
//     tests (pre_push_gate_plan.dart loadsHostNativeLibs);
//   * tool/flutter_test_failures.dart and tool/comprehensive_test_runner.dart;
//   * dist_test's local worker (dist_workers.dart), before it takes tests;
//   * scripts that start `flutter test|drive|run` themselves, through
//     tool/ensure_native_libs.dart (run_windows_itest.ps1, the design preview
//     renderers, the melos test / dev scripts).
// fushi/test/tools/host_native_libs_entry_guard_test.dart fails when a script
// starts Flutter without heavy.dart or the check.
// The dist workers elsewhere build their libraries from the snapshot's
// source (worker_prepare.sh, keyed by the same `key <crate> --features`),
// and CI builds them from source (.github/actions/host-test-libs) and points
// the tests at them through every `<CRATE>_LIB` -- the check then answers
// `external` and nothing is prepared.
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
// does not match, take this checkout's worktree lock (heavy_lease.dart
// withHeavyWorktreeLock: no test of this checkout runs meanwhile, so no
// library is swapped under a process that has it loaded, and two
// preparations do not race), check again, prepare, check a third time; and
// refuses to go on when the libraries still do not match.
import 'dart:convert';
import 'dart:io';

import 'heavy_budget.dart' show HeavyKind;
import 'heavy_lease.dart' show withHeavyWorktreeLock;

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

  /// Every host test library comes from `<CRATE>_LIB` (CI's host-test-libs
  /// built them from this source): nothing to check or prepare.
  external,

  /// A `<CRATE>_LIB` override points at a library stamped for another
  /// source; preparing does not write there, so nothing can fix it here.
  blocked,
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

/// The outcome of one script run.
typedef HostNativeStep = ({int exitCode, String output});

/// Runs one script command line (argv[0] is the executable) to its end.
typedef HostNativeRunner = Future<HostNativeStep> Function(List<String> argv);

/// Runs its argument while holding this checkout's worktree lock.
typedef HostNativeLock =
    Future<HostNativeLibsResult> Function(
      Future<HostNativeLibsResult> Function() body,
    );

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
  });

  /// The libraries are what the source builds (or are being built from the
  /// work tree of a crate with uncommitted changes, or are the caller's
  /// `<CRATE>_LIB` overrides): loading them is sound.
  final bool ok;

  /// The preparation ran.
  final bool prepared;

  /// One paragraph for the log; for a failure, why nothing may run.
  final String message;
}

/// Checks the host native libraries of [repoRoot] and prepares them when
/// they do not match the source. [check] runs the check command line,
/// [prepare] the preparation (separate so a caller can stream / watch the
/// long one), [lock] holds the worktree lock around re-check + prepare +
/// re-check (by default [withHeavyWorktreeLock]).
Future<HostNativeLibsResult> ensureHostNativeLibs({
  required String repoRoot,
  bool? isWindows,
  HostNativeRunner check = runHostNativeCaptured,
  HostNativeRunner prepare = runHostNativeCaptured,
  HostNativeLock? lock,
}) async {
  final bool windows = isWindows ?? Platform.isWindows;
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
    HostNativeStatus.blocked => HostNativeLibsResult(
      ok: false,
      prepared: prepared,
      message:
          'a <CRATE>_LIB override points at a library built from another '
          'source; unset it or rebuild that library:\n${step.output.trim()}',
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
      message: 'native libraries come from <CRATE>_LIB (built by the caller)',
    ),
    HostNativeStatus.prepare || HostNativeStatus.dirty => null,
  };

  final HostNativeStep first = await check(checkArgv);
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

  return (lock ??
      (Future<HostNativeLibsResult> Function() body) =>
          withHeavyWorktreeLock(repoRoot, 'native libraries', body))(locked);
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
Future<HostNativeStep> runHostNativeStreamed(List<String> argv) async {
  final Process p;
  try {
    p = await Process.start(argv.first, argv.sublist(1));
  } on ProcessException catch (e) {
    return (exitCode: 127, output: 'cannot start ${argv.first}: ${e.message}');
  }
  final StringBuffer out = StringBuffer();
  void forward(String chunk) {
    stderr.write(chunk);
    out.write(chunk);
  }

  await p.stdin.close();
  await Future.wait(<Future<void>>[
    p.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(forward),
    p.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(forward),
  ]);
  return (exitCode: await p.exitCode, output: out.toString());
}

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
  if (kind == HeavyKind.analyze) return true;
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
