import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show fushiTestRootPath;
import 'package:path/path.dart' as p;

export 'package:fushi_core/fushi_core.dart' show fushiTestRootPath;

const String _dartDefineTestRoot = String.fromEnvironment('FUSHI_TEST_ROOT');
const String _dartDefineTestRunId = String.fromEnvironment('FUSHI_TEST_RUN_ID');

String? fushiTestRunId({
  Map<String, String>? environment,
  String dartDefineRunId = _dartDefineTestRunId,
}) {
  final String raw = dartDefineRunId.trim().isNotEmpty
      ? dartDefineRunId
      : (environment ?? Platform.environment)['FUSHI_TEST_RUN_ID'] ?? '';
  return raw.trim().isEmpty ? null : raw.trim();
}

Directory? fushiTestDirectory(
  String child, {
  Map<String, String>? environment,
  String dartDefineRoot = _dartDefineTestRoot,
}) {
  final String? root = fushiTestRootPath(
    environment: environment,
    dartDefineRoot: dartDefineRoot,
  );
  if (root == null) {
    return null;
  }
  final Directory directory = Directory(p.join(root, child));
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }
  return directory;
}
