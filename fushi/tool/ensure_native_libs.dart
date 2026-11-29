// Makes this checkout's prebuilt native libraries match its source before a
// script starts Flutter itself (`flutter test|drive|run` not through
// tool/heavy.dart): check, and when they do not match prepare them under the
// worktree lock (test_flow/host_native_libs.dart). Exit 0 when they may be
// loaded, 69 when they cannot be made to match (the reason on stderr), 2
// outside a checkout.
//
//   dart fushi/tool/ensure_native_libs.dart        (any directory in the checkout)
//
// Callers: fushi/tool/run_windows_itest.ps1, fushi/tool/design_preview/
// render_previews.{ps1,sh}, the melos `test` / `dev` scripts (pubspec.yaml).
// fushi/test/tools/host_native_libs_entry_guard_test.dart keeps every script
// that starts Flutter on heavy.dart or on this.
import 'dart:io';

import 'test_flow/heavy_lease.dart' show locateCheckoutRoot;
import 'test_flow/host_native_libs.dart';

Future<void> main(List<String> args) async {
  final String? checkout = locateCheckoutRoot();
  if (checkout == null) {
    stderr.writeln('ensure_native_libs: not inside a git checkout');
    exit(2);
  }
  final HostNativeLibsResult r = await ensureHostNativeLibs(
    repoRoot: checkout,
    prepare: runHostNativeStreamed,
  );
  if (!r.ok || r.prepared) stderr.writeln(r.message);
  exit(r.ok ? 0 : 69);
}
