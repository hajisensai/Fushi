// tests-for-changes: fushi/test/** tool/**
// Guard: every suite that starts a browser is one to the batches of a shard
// (dist_plan.dart distSuiteLoad), whoever starts it for the suite. One that is
// not runs beside three other testers as if it kept no core busy, and fails by
// its clock (release run 53103587807: lookup_offset_index_test).
//
// The suites here are found without the tags and the markers that the plan goes
// by: from the browser driver and from the variable that names the browser, over
// the imports of scripts and of test helpers.
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/test_flow/dart_directives.dart';
import '../../tool/test_flow/dist_plan.dart';
import '../helpers/dart_decl_ast.dart';

const String _driver = '../tool/reader_pitch_headless/cdp_client.mjs';

/// The files of [root] with [extension] and what each says.
Map<String, String> _sources(String root, String extension) => <String, String>{
  for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
    if (e is File && e.path.endsWith(extension))
      p.posix.normalize(e.path.replaceAll(r'\', '/')): e.readAsStringSync(),
};

/// What a script imports, as it is written there.
List<String> _scriptImports(String source) => <String>[
  for (final RegExpMatch m in RegExp(
    r'''(?:^|\n)\s*(?:import|export)\b[^'";]*['"]([^'"]+)['"]''',
  ).allMatches(source))
    m[1]!,
];

/// [seeds] and every file of [sources] that imports one, over any number;
/// [importsOf] reads the imports of a source.
Set<String> _importersOf(
  Set<String> seeds,
  Map<String, String> sources,
  List<String> Function(String source) importsOf,
) {
  final Map<String, Set<String>> imports = <String, Set<String>>{
    for (final MapEntry<String, String> e in sources.entries)
      e.key: <String>{
        for (final String uri in importsOf(e.value))
          p.posix.normalize(p.posix.join(p.posix.dirname(e.key), uri)),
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

/// The scripts that the Dart code of [source] names: each by its path, in a
/// string of its own.
Iterable<String> _scriptsNamedIn(String source) => !source.contains('.mjs')
    ? const <String>[]
    : nodesOf<SimpleStringLiteral>(DartSource(source).unit)
          .map((SimpleStringLiteral s) => s.value)
          .where((String value) => value.endsWith('.mjs'));

void main() {
  test('no suite starts a browser unseen', () {
    final Set<String> scripts = _importersOf(
      <String>{_driver},
      <String, String>{
        ..._sources('test', '.mjs'),
        ..._sources('../tool', '.mjs'),
      },
      _scriptImports,
    );
    // Without its extension, or this file would name a script itself.
    expect(
      scripts.map(p.posix.basenameWithoutExtension),
      contains('lookup_offset_index_harness'),
    );
    final Map<String, String> dart = _sources('test', '.dart');
    final RegExp browserVariable = RegExp(
      r"environment\[\s*'CHROME_EXECUTABLE'",
    );
    final Set<String> suites = _importersOf(
      <String>{
        for (final MapEntry<String, String> e in dart.entries)
          if (e.value.contains(browserVariable) ||
              _scriptsNamedIn(e.value).any(
                // The driver starts nothing by itself: a script that imports it
                // does. Helpers and guards name it to ask it or to read it.
                (String path) => path != _driver && scripts.contains(path),
              ))
            e.key,
      },
      dart,
      (String source) => dartDirectiveUris(source).uris,
    ).where((String f) => f.endsWith('_test.dart')).toSet();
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
