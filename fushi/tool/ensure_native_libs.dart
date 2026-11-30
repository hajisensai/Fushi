// Runs a command that loads this checkout's prebuilt native libraries
// (`flutter test|drive|run` started by a script, not through tool/heavy.dart)
// with the libraries made to match the source first: check, prepare under the
// worktree lock when they do not match, then run the command -- the check and
// the command under one hold of the lock (test_flow/host_native_libs.dart
// runWithHostNativeLibs), so no other entry point swaps a library the command
// has loaded.
//
//   dart fushi/tool/ensure_native_libs.dart [--wait-max-min=N] [--env=NAME=VALUE ...] -- <command> [args...]
//
// --env sets a variable for the command alone (run_windows_itest.ps1 gives
// the app an isolated APPDATA / USERPROFILE / TEMP; the check and a build
// keep the caller's, where cargo / rustup find their toolchain).
//
// Exit: the command's own code; 69 when the libraries cannot be made to match
// (the reason on stderr, the command not started); 75 when the worktree lock
// was not free within --wait-max-min (`... gives up: ...`, as heavy.dart);
// 64 for a usage error; 2 outside a checkout.
//
// Callers: fushi/tool/run_windows_itest.ps1, fushi/tool/design_preview/
// render_previews.{ps1,sh}, the melos `test` / `dev` scripts (pubspec.yaml).
// fushi/test/tools/host_native_libs_entry_guard_test.dart requires every
// script that starts Flutter to start it through heavy.dart or this form.
import 'dart:io';

import 'test_flow/heavy_lease.dart' show HeavyLeaseTimeout, locateCheckoutRoot;
import 'test_flow/host_native_libs.dart';

Future<void> main(List<String> args) async {
  final int dashes = args.indexOf('--');
  if (dashes < 0 || dashes == args.length - 1) {
    stderr.writeln(
      'usage: dart fushi/tool/ensure_native_libs.dart [--wait-max-min=N] -- '
      '<command> [args...]',
    );
    exit(64);
  }
  Duration? waitMax;
  final Map<String, String> commandEnv = <String, String>{};
  for (final String a in args.take(dashes)) {
    if (a.startsWith('--env=') && a.indexOf('=', 6) > 6) {
      final int eq = a.indexOf('=', 6);
      commandEnv[a.substring(6, eq)] = a.substring(eq + 1);
      continue;
    }
    final int? minutes = a.startsWith('--wait-max-min=')
        ? int.tryParse(a.substring('--wait-max-min='.length))
        : null;
    if (minutes == null) {
      stderr.writeln('ensure_native_libs: unknown option $a');
      exit(64);
    }
    waitMax = minutes > 0 ? Duration(minutes: minutes) : null;
  }
  final String? checkout = locateCheckoutRoot();
  if (checkout == null) {
    stderr.writeln('ensure_native_libs: not inside a git checkout');
    exit(2);
  }
  try {
    exit(
      await runWithHostNativeLibs(
        repoRoot: checkout,
        command: args.sublist(dashes + 1),
        commandEnvironment: commandEnv,
        waitMax: waitMax,
      ),
    );
  } on HeavyLeaseTimeout catch (e) {
    stderr.writeln(e.message);
    exit(75);
  }
}
