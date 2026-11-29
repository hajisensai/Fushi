// Before anything on this machine loads the prebuilt native libraries
// (native/<crate>/prebuilt/<host>/, the `host_test_lib`s and the app's
// bundled prebuilts of native/crates.json), they must be what the current
// source builds. Every local entry point that loads them calls
// [ensureHostNativeLibs] first:
//   * tool/heavy.dart, for a command it runs here that loads them
//     ([heavyCommandLoadsHostNativeLibs]);
//   * tool/pre_push_check.dart, before the gates that run Flutter / Dart
//     tests (pre_push_gate_plan.dart loadsHostNativeLibs);
//   * tool/flutter_test_failures.dart, run directly;
//   * dist_test's local worker (dist_workers.dart), before it takes tests.
// The dist workers elsewhere build their libraries from the snapshot's
// source (worker_prepare.sh, keyed by the same `key <crate> --features`),
// and CI builds them from source (.github/actions/host-test-libs), so
// neither goes through here; on CI ([hostNativeLibsSkipReason]) nothing is
// checked.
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
// does not match, prepare; check again; and refuses to go on when the
// libraries still do not match.
import 'dart:convert';
import 'dart:io';

/// `host-stale` exit codes (tool/native_crates.py): everything matches.
const int kHostNativeFresh = 0;

/// Only crates with uncommitted changes remain: no stamp can vouch for them,
/// and preparing builds them from the work tree every time.
const int kHostNativeOnlyDirty = 3;

/// Something is missing or stale: prepare.
const int kHostNativeNeedsPrepare = 4;

/// The outcome of one script run.
typedef HostNativeStep = ({int exitCode, String output});

/// Runs one script command line (argv[0] is the executable) to its end.
typedef HostNativeRunner = Future<HostNativeStep> Function(List<String> argv);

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

/// Why nothing is checked in [environment], or null when it is. CI builds
/// the libraries from source itself and points the tests at them
/// (`<CRATE>_LIB`, .github/actions/host-test-libs); its checkout has no
/// stamps.
String? hostNativeLibsSkipReason(Map<String, String> environment) =>
    environment['CI'] == 'true' ? 'CI builds them from source' : null;

/// What [ensureHostNativeLibs] found and did.
class HostNativeLibsResult {
  const HostNativeLibsResult({
    required this.ok,
    required this.prepared,
    required this.message,
  });

  /// The libraries are what the source builds (or are being built from the
  /// work tree of a crate with uncommitted changes): loading them is sound.
  final bool ok;

  /// The preparation ran.
  final bool prepared;

  /// One paragraph for the log; for a failure, why nothing may run.
  final String message;
}

/// Checks the host native libraries of [repoRoot] and prepares them when
/// they do not match the source. [check] runs the check command line,
/// [prepare] the preparation (separate so a caller can stream / watch the
/// long one); both default to [runHostNativeCaptured].
Future<HostNativeLibsResult> ensureHostNativeLibs({
  required String repoRoot,
  bool? isWindows,
  HostNativeRunner check = runHostNativeCaptured,
  HostNativeRunner prepare = runHostNativeCaptured,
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
  final HostNativeStep before = await check(checkArgv);
  if (before.exitCode == kHostNativeFresh) {
    return const HostNativeLibsResult(
      ok: true,
      prepared: false,
      message: 'native libraries match the source',
    );
  }
  if (before.exitCode != kHostNativeNeedsPrepare &&
      before.exitCode != kHostNativeOnlyDirty) {
    return HostNativeLibsResult(
      ok: false,
      prepared: false,
      message:
          '$script check failed (exit ${before.exitCode}); not loading '
          'native libraries nothing vouches for:\n${before.output.trim()}',
    );
  }
  final HostNativeStep prepared = await prepare(prepareArgv);
  if (prepared.exitCode != 0) {
    return HostNativeLibsResult(
      ok: false,
      prepared: true,
      message:
          'the prebuilt native libraries do not match the source and $script '
          'could not prepare them (exit ${prepared.exitCode}); not running '
          'against the old ones (a false red, or a Rust regression hidden as '
          'green).\nWhat did not match:\n${before.output.trim()}'
          '${prepared.output.trim().isEmpty ? '' : '\n$script said:\n${_tail(prepared.output)}'}',
    );
  }
  final HostNativeStep after = await check(checkArgv);
  if (after.exitCode == kHostNativeFresh ||
      after.exitCode == kHostNativeOnlyDirty) {
    return HostNativeLibsResult(
      ok: true,
      prepared: true,
      message:
          'native libraries prepared ($script):\n${before.output.trim()}'
          '${after.exitCode == kHostNativeOnlyDirty ? '\n(built from the work tree: uncommitted changes)' : ''}',
    );
  }
  return HostNativeLibsResult(
    ok: false,
    prepared: true,
    message:
        '$script finished but the native libraries still do not match the '
        'source (check exit ${after.exitCode}); not running against them:\n'
        '${after.output.trim()}',
  );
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

String _norm(String p, bool isWindows) {
  final String s = p.replaceAll(r'\', '/').replaceFirst(RegExp(r'/+$'), '');
  return isWindows ? s.toLowerCase() : s;
}

/// The desktop targets whose `flutter build` packages the host prebuilts.
const Set<String> _hostBuildTargets = <String>{'windows', 'linux', 'macos'};

/// Whether [command], about to run here from [cwd] inside [checkout], loads
/// or packages the host native libraries: a `flutter test` / `dart test`
/// anywhere in the checkout (the app and the packages), a `flutter build
/// windows|linux|macos` / `flutter run` / `flutter drive`, or
/// run_windows_itest.ps1. A repo tool that runs tests itself
/// (pre_push_check, flutter_test_failures) checks on its own and is not
/// matched here.
bool heavyCommandLoadsHostNativeLibs(
  List<String> command, {
  required String cwd,
  required String checkout,
  required bool isWindows,
}) {
  if (command.isEmpty) return false;
  final String root = _norm(checkout, isWindows);
  final String here = _norm(cwd, isWindows);
  if (here != root && !here.startsWith('$root/')) return false;
  String name = _launcherName(command.first);
  List<String> rest = command.skip(1).toList();
  if (name == 'fvm' && rest.isNotEmpty) {
    name = _launcherName(rest.first);
    rest = rest.skip(1).toList();
  }
  final List<String> positional = rest
      .where((String a) => !a.startsWith('-'))
      .toList();
  final String? sub = positional.isEmpty ? null : positional.first;
  switch (name) {
    case 'flutter':
      if (sub == 'test' || sub == 'run' || sub == 'drive') return true;
      return sub == 'build' &&
          positional.length > 1 &&
          _hostBuildTargets.contains(positional[1]);
    case 'dart':
      // `dart test`, and `dart run test` (package:test's executable).
      return sub == 'test' ||
          (sub == 'run' &&
              positional.length > 1 &&
              positional[1].split(':').first == 'test');
    case 'powershell':
    case 'pwsh':
      return rest.any(
        (String a) =>
            a.replaceAll(r'\', '/').split('/').last == 'run_windows_itest.ps1',
      );
  }
  return false;
}
