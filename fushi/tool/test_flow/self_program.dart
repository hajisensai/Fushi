// What program this process is: a `dart` that runs a source, or one compiled to
// machine code (light_client.dart).
//
// flutter_sdk_store.dart needs it, and ci/apply-patches.sh runs that one before
// any pub get, where no package can be resolved: `dart:` libraries only
// (test/build/pre_pub_get_tools_guard_test.dart).
import 'dart:io';

/// The `dart` this program was compiled with; empty: it is no compiled one.
const String _builtWith = String.fromEnvironment('FUSHI_LIGHT_CLIENT_DART');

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
