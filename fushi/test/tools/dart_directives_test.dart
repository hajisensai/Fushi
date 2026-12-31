// tests-for-changes: **/*.dart
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/test_flow/dart_directives.dart';

/// What the analyzer's parser finds, a value compared with among it (`if (x ==
/// 'y')`: it is no file, and costs nothing).
List<String> _analyzerUris(String text) => <String>[
  for (final Directive d in parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit.directives)
    if (d is UriBasedDirective) ...<String>[
      d.uri.stringValue!,
      if (d is NamespaceDirective)
        for (final Configuration c in d.configurations) ...<String>[
          if (c.value case final StringLiteral v) v.stringValue!,
          c.uri.stringValue!,
        ],
    ],
];

/// The directives a suite's compiled inputs are found by: one left out is a
/// changed file nobody notices.
void main() {
  List<String> uris(String s) => dartDirectiveUris(s).uris;

  test('import, export, part; not part of', () {
    expect(
      uris(
        "library x;\nimport 'a.dart';\nexport \"b.dart\" show B;\n"
        "part 'c.dart';\npart of 'd.dart';\n",
      ),
      <String>['a.dart', 'b.dart', 'c.dart'],
    );
  });

  test('every branch of a conditional import', () {
    expect(
      uris(
        "import 'stub.dart'\n"
        "    if (dart.library.io) 'io.dart'\n"
        "    if (dart.library.js_interop == 'true') 'web.dart';\n",
      ),
      containsAll(<String>['stub.dart', 'io.dart', 'web.dart']),
    );
  });

  test('comments, annotations, one line, indentation, adjacent strings', () {
    expect(
      uris(
        "// import 'no.dart';\n/* import 'no.dart'; /* nested */ */\n"
        "@TestOn('vm')\n@Tags(<String>['a', 'b'])\nlibrary;\n"
        "  import 'a.dart'; import 'b.dart';\n"
        "import /* here */ 'c'\n  '.dart';\nimport r'd.dart';\n"
        "import '''e.dart''';\n",
      ),
      <String>['a.dart', 'b.dart', 'c.dart', 'd.dart', 'e.dart'],
    );
  });

  test('text in the code after the directives is none', () {
    expect(
      uris("import 'a.dart';\nconst String s = '''\nimport 'no.dart';\n''';\n"),
      <String>['a.dart'],
    );
  });

  test('an annotation whose arguments compare, shift or quote', () {
    for (final String a in <String>[
      '@Timeout(Duration(seconds: 2 > 1 ? 30 : 60))',
      '@A(kA < 3)',
      '@A(1 << 2)',
      '@A(8 >> 2, 8 >>> 1)',
      '@A(x >= 1 && y <= 2)',
      '@A<Map<String, List<int>>>(1 > 0)',
      '@A<void Function(int)>.named(<int>[1 << 3])',
      '@a.b.c',
      '@A(const <String, int>{\')\': 1})',
      "@Skip('\${kOn ? ')' : \"'\"} (')",
      "@Skip(r'\${')",
      "@Skip(\'\'\')\'(\'\'\')",
    ]) {
      final ({List<String> uris, bool complete, bool cut}) d =
          dartDirectiveUris("$a\nlibrary;\nimport 'h.dart';\nvar x = 1;\n");
      expect(d.uris, <String>['h.dart'], reason: a);
      expect(d.complete, isTrue, reason: a);
    }
  });

  test('a file that ends in the middle of something says so', () {
    for (final String s in <String>[
      "@A((1)\nlibrary;\nimport 'h.dart';\nclass B {}",
      "import 'h.dart'\n",
      "import 'h.dart",
      "/* import 'h.dart';",
      '@A()\n',
      'impor',
      // Another name than it reads as.
      r"import 'a\x62.dart'; class A {}",
      r"import 'a.dart' if (dart.library.io) 'a\u{62}.dart'; class A {}",
      r"import 'a$b.dart'; class A {}",
      r"part 'a' '\u0062.dart'; class A {}",
    ]) {
      expect(dartDirectiveUris(s).cut, isTrue, reason: s);
      expect(dartDirectiveUris(s).complete, isFalse, reason: s);
    }
    // Nothing but directives: that is all of it.
    for (final String s in <String>['', "export 'a.dart';\n", '// none\n']) {
      expect(dartDirectiveUris(s).cut, isFalse, reason: s);
    }
  });

  // The reader is a second one beside the compiler's: every file we have is
  // read by both.
  test('every file of the checkout: as the analyzer reads it', () {
    final List<String> files =
        '${Process.runSync('git', <String>['ls-files', '-z', '*.dart'], workingDirectory: '..').stdout}'
            .split('\x00')
            .where((String f) => f.isNotEmpty && File('../$f').existsSync())
            .toList();
    expect(files.length, greaterThan(10000));
    final List<String> differ = <String>[];
    for (final String f in files) {
      final String text = File('../$f').readAsStringSync();
      final ({List<String> uris, bool complete, bool cut}) d =
          dartDirectiveUris(text);
      final List<String> theirs = _analyzerUris(text);
      if (d.cut || d.uris.join('\n') != theirs.join('\n')) {
        differ.add('$f: ${d.uris} / $theirs');
      }
    }
    expect(differ, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('says when the head of a file does not show them all', () {
    expect(dartDirectiveUris("import 'a.dart';\n").complete, isFalse);
    expect(dartDirectiveUris("import 'a.dart';\nimport 'b").complete, isFalse);
    expect(dartDirectiveUris("import 'a.dart';\nclass A {}").complete, isTrue);
  });
}
