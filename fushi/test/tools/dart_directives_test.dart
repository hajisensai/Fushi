import 'package:test/test.dart';

import '../../tool/test_flow/dart_directives.dart';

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

  test('says when the head of a file does not show them all', () {
    expect(dartDirectiveUris("import 'a.dart';\n").complete, isFalse);
    expect(dartDirectiveUris("import 'a.dart';\nimport 'b").complete, isFalse);
    expect(dartDirectiveUris("import 'a.dart';\nclass A {}").complete, isTrue);
  });
}
