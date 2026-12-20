@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/step_processes.dart';

void main() {
  test(
    'group accounting includes children and ignores unrelated processes',
    () {
      final Directory root = Directory.systemTemp.createTempSync(
        'linux-group-cpu-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      void stat(int pid, int group, String cpu) {
        final Directory dir = Directory('${root.path}/$pid')..createSync();
        // comm may contain closing parentheses, spaces and newlines.
        File('${dir.path}/stat').writeAsStringSync(
          '$pid (helper) with\nspace) S 1 $group 1 0 0 0 0 0 0 0 $cpu 0 0\n',
        );
      }

      stat(12, 12, '10 20 30 40');
      stat(13, 12, '11 22 33 44');
      stat(14, 14, '9999 9999 9999 9999');
      expect(
        linuxGroupCpuTime(root, <int>{12}, 250),
        const Duration(milliseconds: 840),
      );
      expect(
        linuxGroupCpuTime(root, <int>{12, 14}, 100),
        const Duration(milliseconds: 402060),
      );
      expect(linuxGroupCpuTime(root, <int>{12, 15}, 100), isNull);
      expect(linuxGroupCpuTime(root, <int>{12}, 0), isNull);
      stat(16, 12, '1 broken 3 4');
      expect(linuxGroupCpuTime(root, <int>{12}, 100), isNull);
    },
  );

  test('real group retains CPU from a child after wait', () async {
    final StepProcesses steps = StepProcesses();
    addTearDown(steps.close);
    final Process p = await steps.start('sh', <String>[
      '-c',
      r"""echo ready
read go
perl -e '1 while (times)[0] < 0.25' || exit 1
echo finished
read stop
""",
    ]);
    final StreamIterator<String> lines = StreamIterator<String>(
      p.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    addTearDown(lines.cancel);
    expect(await lines.moveNext(), isTrue);
    expect(lines.current, 'ready');
    final Duration? Function() read = steps.cpuTime!;
    final Duration start = read()!;
    p.stdin.writeln('go');
    expect(await lines.moveNext(), isTrue);
    expect(lines.current, 'finished');
    expect(read()! - start, greaterThan(const Duration(milliseconds: 150)));
    p.stdin.writeln('stop');
    expect(await p.exitCode, 0);
    await steps.end(p);
    expect(read(), isNull);
  });
}
