@TestOn('linux')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/suite_reads.dart';
import '../helpers/suite_checkout.dart';

/// 真起进程验证记录器（suite_reads.c / suite_reads.sh）：读、问、列、找不到、自建，
/// 子进程、清空环境的子进程与 git 都要看得见。看漏一个就是假绿。
void main() {
  late Directory tmp;
  late SuiteCheckout c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('suite_reads_test_');
    c = SuiteCheckout(tmp);
    for (final String f in <String>['suite_reads.sh', 'suite_reads.c']) {
      c.write(
        'fushi/tool/test_flow/$f',
        File('tool/test_flow/$f').readAsStringSync(),
      );
    }
    c.write('README.md', 'x');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<SuiteReads> record(String script) async {
    final SuiteReadsRecorder? r = await SuiteReadsRecorder.begin(
      c.path,
      dart: false,
    );
    if (r == null) fail('this machine cannot record (no C compiler?)');
    final ProcessResult ran = await Process.run(
      'bash',
      <String>['-c', script],
      workingDirectory: '${c.path}/fushi',
      environment: <String, String>{
        ...r.environment,
        // As a flutter_tester sets it for all it starts.
        'FUSHI_READS_LOG': '${r.environment['FUSHI_READS_DIR']}/suite.reads',
      },
    );
    expect(ran.exitCode, 0, reason: '${ran.stderr}');
    final SuiteReads all = SuiteReads();
    splitSuiteReads(await r.finish()).reads.forEach(all.addAll);
    return all;
  }

  test('each kind of look', () async {
    final SuiteReads r = await record(
      'cat assets/one.txt; ls ../docs; test -e assets/none.txt; '
      'test -f assets/two.txt; mkdir build; echo x > build/out; true',
    );
    expect(r.lost, isEmpty);
    expect(r.of(SuiteLook.read), contains('fushi/assets/one.txt'));
    expect(r.of(SuiteLook.listed), contains('docs'));
    expect(r.of(SuiteLook.missing), contains('fushi/assets/none.txt'));
    expect(r.of(SuiteLook.asked), contains('fushi/assets/two.txt'));
    expect(
      r.of(SuiteLook.made),
      containsAll(<String>['fushi/build', 'fushi/build/out']),
    );
  });

  test(
    'a child of a child, and one started with an empty environment',
    () async {
      final SuiteReads r = await record(
        "bash -c 'bash -c \"cat assets/one.txt\"'; "
        'env -i /bin/cat assets/two.txt; ln -s ../docs/note.md link; cat link',
      );
      expect(r.lost, isEmpty);
      expect(
        r.of(SuiteLook.read),
        containsAll(<String>[
          'fushi/assets/one.txt',
          'fushi/assets/two.txt',
          'docs/note.md',
        ]),
      );
    },
  );

  test(
    'git on the checkout: its arguments; on another repository none',
    () async {
      expect(
        (await record('git ls-files > /dev/null')).git,
        contains(contains('ls-files')),
      );
      expect(
        (await record(
          'd=\$(mktemp -d); git init -q "\$d"; git -C "\$d" status > /dev/null; '
          'rm -rf "\$d"',
        )).git,
        isEmpty,
      );
    },
  );

  test('a record cut off on the way is none', () {
    final String line = suiteReadsLine('P\t1\ta\nL\tx\nR\t1\n');
    expect(
      splitSuiteReads(<String>[line, '{"type":"done"}']).reads,
      hasLength(1),
    );
    final ({List<String> lines, List<SuiteReads> reads}) cut = splitSuiteReads(
      <String>[line.substring(0, line.length - 9), '{"type":"done"}'],
    );
    expect(cut.reads, isEmpty);
    expect(cut.lines, <String>['{"type":"done"}']);
  });
}
