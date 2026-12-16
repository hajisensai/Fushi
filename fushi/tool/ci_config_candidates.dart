// Filter the workflow's grep candidates, not the normal affected-test set.
// Both the local pre-push and hosted gate call this implementation.
import 'dart:io';

import 'tests_for_changes.dart'
    show extractDeclaredTriggerGlobs, relativeImportClosure;

// Only discard unambiguous local import lines. A fixture string, comment,
// alias with extra code, or import reaching the repository root stays visible.
final RegExp _localImport = RegExp(
  r"^import '(?:\.\./)+tool/[a-zA-Z0-9_/]+\.dart'(?: as \w+)?;?$",
);
final RegExp _configInput = RegExp(
  r'\.github/|\.\./tool/|\$[a-zA-Z_]+/tool/|\.claude/|CLAUDE\.md|'
  r'native/crates|\.iss\b',
);

/// Paths are repository relative. Only drop a match if a local tool
/// import explains it. Unknown candidates and unreadable helpers stay in.
Iterable<String> ciConfigCandidates(
  Iterable<String> files,
  String? Function(String) read,
) sync* {
  final Map<String, bool> relevant = <String, bool>{};
  bool touchesConfig(String path, String text) =>
      relevant.putIfAbsent(path, () {
        if (!path.startsWith('fushi/') ||
            path == 'fushi/test/helpers/workflow_yaml.dart' ||
            path == 'fushi/test/helpers/native_registry.dart') {
          return true;
        }
        if (extractDeclaredTriggerGlobs(
          text,
        ).any((String g) => !g.startsWith('fushi/'))) {
          return true;
        }
        final int depth = path.split('/').length - 2;
        final String prefix = "import '${'../' * depth}tool/";
        bool localImport = false;
        for (final String line in text.split('\n')) {
          if (!_configInput.hasMatch(line)) continue;
          if (!line.startsWith(prefix) ||
              !_localImport.hasMatch(line.trimRight())) {
            return true;
          }
          localImport = true;
        }
        return path.endsWith('_test.dart') &&
            (!localImport || text.contains('.yml'));
      });

  for (final String file in files) {
    bool keep = false;
    relativeImportClosure(file, (String path) {
      final String? source = read(path);
      if (source == null || touchesConfig(path, source)) {
        keep = true;
        return null;
      }
      return source;
    });
    if (keep) yield file;
  }
}

/// Local pre-push already holds app test sources, CI has only filenames.
Iterable<String> selectCiConfigGuards(
  String root,
  Iterable<String> files,
  Map<String, String> known,
) {
  final Map<String, String?> helpers = <String, String?>{};
  return ciConfigCandidates(
    files,
    (String path) =>
        known[path] ??
        helpers.putIfAbsent(path, () {
          if (!path.startsWith('fushi/')) return null;
          final File file = File('$root/$path');
          return file.existsSync() ? file.readAsStringSync() : null;
        }),
  );
}

void main() {
  final List<String> files = <String>[];
  while (true) {
    final String? path = stdin.readLineSync();
    if (path == null) break;
    files.add('fushi/$path');
  }
  for (final String file in selectCiConfigGuards(
    '..',
    files,
    const <String, String>{},
  )) {
    stdout.writeln(file.substring('fushi/'.length));
  }
}
