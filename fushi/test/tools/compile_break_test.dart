@TestOn('vm')
library;

import 'dart:convert';

import 'package:test/test.dart';

import '../../tool/test_flow/compile_break.dart';

const String _root = '/root/fushi-dist/b30b015f459ae8e4/fushi';

/// As flutter says it (batch 20270101-090313 of cloud-14).
String _failed(String suite, String error) => jsonEncode(<String, Object?>{
  'testID': 1,
  'error':
      'Failed to load "$_root/$suite":\n'
      'Compilation failed for testPath=$_root/$suite: $error\n'
      '    ? (await runIsolateWithRoots(() => read(filePath))) ??\n'
      '                                                       ^\n.',
  'stackTrace': '',
  'isFailure': false,
  'type': 'error',
  'time': 130266,
});

const String _shared =
    '../packages/fushi_engine/lib/a.dart:188:51: Error: A value of type '
    "'String?' can't be returned.";

void main() {
  test('one suite that fails at a line of the app or a package proves it', () {
    final CompileBreakWatch w = CompileBreakWatch();
    expect(w.addLine('The test files do not compile together; ...'), isNull);
    final CompileBreak? b = w.addLine(_failed('test/a_test.dart', _shared));
    expect(b?.place, '../packages/fushi_engine/lib/a.dart:188:51');
    expect('$b', contains("A value of type 'String?'"));
    expect(
      w.addLine(_failed('test/a_test.dart', "lib/b.dart:1:2: Error: x")),
      isNotNull,
    );
  });

  test('a helper of the tests is broken for all once two suites say so', () {
    final CompileBreakWatch w = CompileBreakWatch();
    const String helper = "test/helpers/h.dart:3:1: Error: Expected ';'.";
    expect(w.addLine(_failed('test/a_test.dart', helper)), isNull);
    expect(
      w.addLine(_failed('test/a_test.dart', helper)),
      isNull,
      reason: 'the same suite again is one suite',
    );
    expect(
      w.addLine(_failed('test/b_test.dart', helper))?.suites,
      hasLength(2),
    );
  });

  test('broken test files are their own business: the others run', () {
    final CompileBreakWatch w = CompileBreakWatch();
    for (final String s in <String>['a', 'b', 'c']) {
      expect(
        w.addLine(
          _failed(
            'test/${s}_test.dart',
            "test/${s}_test.dart:3:1: Error: Expected ';' after this.",
          ),
        ),
        isNull,
      );
    }
  });

  test('a suite that fails otherwise says nothing of the code', () {
    final CompileBreakWatch w = CompileBreakWatch(suitesNeeded: 1);
    expect(
      w.addLine(
        jsonEncode(<String, Object?>{
          'type': 'error',
          'error': 'Expected: a\n  lib/a.dart:1:1: Error: printed by a test',
        }),
      ),
      isNull,
    );
  });
}
