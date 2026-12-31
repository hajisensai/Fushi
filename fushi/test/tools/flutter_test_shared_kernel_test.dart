@Timeout(Duration(minutes: 8))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/test_flow/flutter_sdk_executables.dart';

/// ci/patches/flutter-sdk 0006 (BUG-7019): `flutter test` compiles the test
/// files of one run into ONE kernel, and each file still runs in a process of
/// its own. Runs the checkout's real `flutter test`, on files under build/
/// (no flutter_test_config.dart applies there).
void main() {
  late Directory dir;
  late Directory temp;

  setUp(() {
    final Directory root = Directory('build/shared_kernel_test')
      ..createSync(recursive: true);
    dir = root.createTempSync('run_');
    temp = Directory(p.join(dir.absolute.path, 'tmp'))..createSync();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void suite(String name, {String extra = ''}) =>
      File(p.join(dir.path, '${name}_test.dart')).writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
$extra
void main() {
  test('$name', () {
    File(r'${p.join(dir.absolute.path, name)}.json').writeAsStringSync(jsonEncode({
      'pid': pid,
      'kernels': [
        for (final FileSystemEntity f
            in Directory(r'${temp.path}').listSync(recursive: true))
          if (f.path.endsWith('.dart.dill')) f.path,
      ],
    }));
  });
}
''');

  Future<Map<String, String>> run(List<String> names) async {
    final ProcessResult r = await Process.run(
      FlutterSdkExecutables.current().flutter(),
      <String>[
        'test',
        '--no-pub',
        '--reporter=json',
        for (final String n in names)
          p.posix.join(p.split(dir.path).join('/'), '${n}_test.dart'),
      ],
      environment: <String, String>{
        'TEMP': temp.path,
        'TMP': temp.path,
        'TMPDIR': temp.path,
      },
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
      runInShell: Platform.isWindows,
    );
    final Map<int, String> tests = <int, String>{};
    final Map<String, String> results = <String, String>{};
    for (final String line in const LineSplitter().convert('${r.stdout}')) {
      if (!line.startsWith('{')) continue;
      final Map<String, Object?> e = jsonDecode(line) as Map<String, Object?>;
      if (e['type'] == 'testStart') {
        final Map<String, Object?> t = e['test']! as Map<String, Object?>;
        tests[t['id']! as int] = '${t['name']}';
      } else if (e['type'] == 'testDone') {
        results[tests[e['testID']]!] = '${e['result']}';
      }
    }
    printOnFailure('${r.stdout}\n${r.stderr}');
    return results;
  }

  Map<String, Object?> seen(String name) =>
      jsonDecode(File(p.join(dir.path, '$name.json')).readAsStringSync())
          as Map<String, Object?>;

  test('one kernel for all files, a process for each', () async {
    suite('a');
    suite('b');
    suite('c');
    final Map<String, String> results = await run(<String>['a', 'b', 'c']);
    for (final String n in <String>['a', 'b', 'c']) {
      expect(results[n], 'success', reason: n);
    }
    final Set<Object?> kernels = <Object?>{
      for (final String n in <String>['a', 'b', 'c'])
        ...seen(n)['kernels']! as List<Object?>,
    };
    expect(kernels, hasLength(1), reason: 'one kernel for the whole run');
    expect(<Object?>{
      for (final String n in <String>['a', 'b', 'c']) seen(n)['pid'],
    }, hasLength(3));
    expect(
      temp.listSync().where(
        (FileSystemEntity f) =>
            p.basename(f.path).startsWith('flutter_test_listener.'),
      ),
      isEmpty,
      reason: 'the kernel goes with the run',
    );
  });

  test('a file that does not compile fails alone', () async {
    suite('a');
    suite('b');
    suite('broken', extra: 'int x = nothingOfThatName;');
    final Map<String, String> results = await run(<String>['a', 'broken', 'b']);
    expect(results['a'], 'success');
    expect(results['b'], 'success');
    expect(results.keys, isNot(contains('broken')));
    expect(
      results.entries
          .where((MapEntry<String, String> e) => e.value != 'success')
          .map((MapEntry<String, String> e) => p.basename(e.key)),
      <String>['broken_test.dart'],
    );
  });
}
