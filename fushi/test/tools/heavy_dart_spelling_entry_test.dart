// tool/heavy.dart given Dart tests another way than `dart test` (BUG-6921),
// end to end: the real heavy.dart against a real scheduler of this test's own
// (helpers/heavy_entry_fixture.dart). Not in heavy_entry_test.dart, which has
// a Windows-only case and so runs on Windows alone.

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_budget.dart';
import '../helpers/heavy_entry_fixture.dart';

void main() {
  final HeavyEntryFixture fx = HeavyEntryFixture.install();

  test('another spelling of dart test is that run; a test file run by dart '
      'itself runs as typed, books as a test, and is not remembered', () async {
    await fx.startDaemon();
    final String mini = heavyMiniCheckout(fx.tmp, fx.repoRoot);
    final ProcessResult runner = await fx.run(<String>[
      '--no-cache',
      '--',
      'dart',
      'run',
      'test:test',
      'test/a_test.dart',
    ], mini);
    expect(runner.exitCode, 0, reason: '${runner.stdout}\n${runner.stderr}');
    expect('${runner.stdout}', contains('DIST TEST VERDICT: PASSED'));

    // Its arguments and its exit code are its own.
    File('$mini/test/direct_test.dart').writeAsStringSync(
      "import 'dart:io';\n\nvoid main(List<String> args) {\n"
      "  print('direct \$args');\n  exitCode = int.parse(args.last);\n}\n",
    );
    for (final int code in <int>[0, 7]) {
      final ProcessResult direct = await fx.run(<String>[
        '--',
        'dart',
        'test/direct_test.dart',
        '-j',
        '$code',
      ], mini);
      expect(
        direct.exitCode,
        code,
        reason: '${direct.stdout}\n${direct.stderr}',
      );
      expect('${direct.stdout}', contains('direct [-j, $code]'));
      expect('${direct.stderr}', matches(RegExp(r'-> exit \d, slot \d+')));
    }
    final Map<String, Object?> record =
        jsonDecode(
              File('${fx.tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(record['kind'], 'test');
    expect(record['staticMb'], kDartTestBookMb);
    final Directory results = Directory('${fx.tmp.path}/heavy/results');
    expect(
      results.existsSync() ? results.listSync().whereType<File>() : <File>[],
      isEmpty,
    );
  }, timeout: const Timeout(Duration(minutes: 6)));
}
