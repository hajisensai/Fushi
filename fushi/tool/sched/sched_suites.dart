// Which suites a test job of a package covers: every `*_test.dart` under the
// paths it is given. A leaf on its own (dart:io only) so that what needs the
// same enumeration as dist_test -- tool/local_gate.dart, which must cover a
// package's every suite -- does not reach the whole scheduler with it.
import 'dart:io';

/// A request that cannot be planned.
class SchedPlanError implements Exception {
  const SchedPlanError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// `*_test.dart` under [paths] (files or directories inside `test/` of the
/// package at [base]) -> bytes, keyed by their path relative to [base].
/// Throws [SchedPlanError].
Map<String, int> schedDiscoverSuites(String base, List<String> paths) {
  final Map<String, int> bytes = <String, int>{};
  for (final String raw in paths) {
    final String path = raw.endsWith('/')
        ? raw.substring(0, raw.length - 1)
        : raw;
    if (path != 'test' && !path.startsWith('test/')) {
      throw SchedPlanError('only paths under test/ can be distributed: $raw');
    }
    final File file = File('$base/$path');
    if (file.existsSync()) {
      bytes[path] = file.lengthSync();
      continue;
    }
    final Directory dir = Directory('$base/$path');
    if (!dir.existsSync()) throw SchedPlanError('no such test path: $raw');
    final int strip = dir.path.length - path.length;
    for (final FileSystemEntity e in dir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (e is File && e.path.endsWith('_test.dart')) {
        bytes[e.path.substring(strip).replaceAll(r'\', '/')] = e.lengthSync();
      }
    }
  }
  // Path order, whatever order the file system lists them in.
  return <String, int>{
    for (final String p in bytes.keys.toList()..sort()) p: bytes[p]!,
  };
}
