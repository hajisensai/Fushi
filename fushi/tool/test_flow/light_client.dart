// The program a queued command waits in (tool/claude_hooks/heavy_client.mjs
// says why, and builds it): heavy.dart and dist_test.dart compiled to machine
// code, 19 MB each while they wait. From source each carries the compiler that
// compiled it, 300 MB and more.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// The `dart` this program was compiled with; empty: it is no compiled one.
const String _builtWith = String.fromEnvironment('FUSHI_LIGHT_CLIENT_DART');

/// heavy_client.mjs could not build it and says so.
const bool _fromSource = bool.fromEnvironment('FUSHI_CLIENT_FROM_SOURCE');

/// Whether this is a compiled client.
const bool kLightClient = _builtWith != '';

/// The `dart` this process runs on, for whatever it has another one do.
/// [Platform.resolvedExecutable] is the client itself in a compiled one.
String get selfDart => kLightClient ? _builtWith : Platform.resolvedExecutable;

/// What starts this very program again.
List<String> selfCommand() => <String>[
  Platform.resolvedExecutable,
  if (!kLightClient) Platform.script.toFilePath(),
];

/// The fushi/tool this program is of: a compiled one lies in the checkout's
/// fushi/.dart_tool.
String selfToolDir() {
  final Directory at = File.fromUri(Platform.script).parent;
  return kLightClient ? '${at.parent.path}/tool' : at.path;
}

/// Typed as `dart tool/<name>.dart ...`, this goes on as the compiled client,
/// in the same process: the same pid, streams, directory and environment. Returns
/// where it stays what it is: compiled already, no waiting ahead (CI, a run
/// within a run), Windows (which cannot replace a process; the hook and
/// heavy_enter.ps1 start the client itself), no node.
void becomeLightClient(String name, List<String> args) {
  final Map<String, String> env = Platform.environment;
  if (kLightClient ||
      _fromSource ||
      Platform.isWindows ||
      !Platform.script.path.endsWith('/tool/$name.dart') ||
      env['CI'] == 'true' ||
      env['FUSHI_HEAVY'] == 'off' ||
      (env['FUSHI_HEAVY_LEASE'] ?? '').isNotEmpty ||
      (env['DIST_CHECKOUT'] ?? '').isNotEmpty) {
    return;
  }
  final String client = File.fromUri(
    Platform.script,
  ).parent.parent.parent.uri.resolve('tool/claude_hooks/heavy_client.mjs').path;
  if (!File(client).existsSync()) return;
  String? node;
  for (final String dir in (env['PATH'] ?? '').split(':')) {
    if (dir.startsWith('/') && File('$dir/node').existsSync()) {
      node = '$dir/node';
      break;
    }
  }
  if (node == null) return;
  final List<String> argv = <String>[node, client, name, ...args];
  final Pointer<Pointer<Utf8>> list = calloc<Pointer<Utf8>>(argv.length + 1);
  for (final (int i, String a) in argv.indexed) {
    list[i] = a.toNativeUtf8();
  }
  // Comes back only when it failed: then this process goes on.
  DynamicLibrary.process().lookupFunction<
    Int Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>),
    int Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>)
  >('execv')(list[0], list);
}
