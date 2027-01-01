// tests-for-changes: fushi/test/**
// Guard: every suite that starts a browser is one to the batches of a shard
// (dist_plan.dart distSuiteLoad), whoever starts it for the suite. One that is
// not runs beside three other testers as if it kept no core busy, and fails by
// its clock (release run 53103587807: lookup_offset_index_test).
//
// The suites here are found without the tags and the markers that the plan goes
// by: from the browser driver and from the variable that names the browser, over
// the imports of scripts and of test helpers.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart';
import '../../tool/test_flow/test_file_shards.dart';

const String _driver = '../tool/reader_pitch_headless/cdp_client.mjs';

/// The files of [root] with [extension] and what each says.
Map<String, String> _sources(String root, String extension) => <String, String>{
  for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
    if (e is File && e.path.endsWith(extension))
      p.posix.normalize(e.path.replaceAll(r'\\', '/')): e.readAsStringSync(),
};

/// [seeds] and every file of [sources] that imports one, over any number.
Set<String> _importersOf(Set<String> seeds, Map<String, String> sources) {
  final RegExp import = RegExp(
    r'''(?:^|\n)\s*(?:import|export)\b[^'";]*['"]([^'"]+)['"]''',
  );
  final Map<String, Set<String>> imports = <String, Set<String>>{
    for (final MapEntry<String, String> e in sources.entries)
      e.key: <String>{
        for (final RegExpMatch m in import.allMatches(e.value))
          p.posix.normalize(p.posix.join(p.posix.dirname(e.key), m[1]!)),
      },
  };
  final Set<String> all = <String>{...seeds};
  for (int before = -1; before != all.length;) {
    before = all.length;
    for (final MapEntry<String, Set<String>> e in imports.entries) {
      if (e.value.any(all.contains)) all.add(e.key);
    }
  }
  return all;
}

void main() {
  test('no suite starts a browser unseen', () {
    final Set<String> scripts = _importersOf(
      <String>{_driver},
      <String, String>{
        ..._sources('test', '.mjs'),
        ..._sources('../tool', '.mjs'),
      },
    );
    expect(scripts, contains('test/reader/lookup_offset_index_harness.mjs'));
    final Map<String, String> dart = _sources('test', '.dart');
    // A script is named by its path, in a string of its own.
    final RegExp started = RegExp(r'''['"]([^'"\s]+\.mjs)['"]''');
    final Set<String> suites = _importersOf(<String>{
      for (final MapEntry<String, String> e in dart.entries)
        if (e.value.contains("environment['CHROME_EXECUTABLE']") ||
            started
                .allMatches(e.value)
                .any(
                  (RegExpMatch m) =>
                      scripts.contains(m[1]) &&
                      // helpers/node_runtime.dart asks the driver for a browser.
                      (m[1] != _driver || e.key.endsWith('_test.dart')),
                ))
          e.key,
    }, dart).where((String f) => f.endsWith('_test.dart')).toSet();
    expect(suites.length, greaterThan(50));
    expect(
      <String>[
        for (final String suite in suites)
          if (distSuiteLoad(dart[suite]!) != SuiteLoad.browser) suite,
      ]..sort(),
      isEmpty,
      reason: "These start a browser: give them @Tags(<String>['chrome']).",
    );
  });
}
