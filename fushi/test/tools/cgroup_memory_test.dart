// The memory this process may still have is its control groups', not
// /proc/meminfo's (heavy_job.dart readCgroupMemory).
// tests-for-changes: fushi/tool/test_flow/heavy_job.dart
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_job.dart';

const int _mb = 1 << 20;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cgroup'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void put(String path, String text) => File('${tmp.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  CgroupMemory? read() =>
      readCgroupMemory(root: '${tmp.path}/fs', self: '${tmp.path}/self');
  int? kills() =>
      readCgroupOomKills(root: '${tmp.path}/fs', self: '${tmp.path}/self');

  test(
    'v2: the tightest of the groups above it; files it can drop are free',
    () {
      put('self', '0::/session/shell\n');
      put('fs/session/shell/memory.max', 'max\n');
      put('fs/session/shell/memory.current', '${9000 * _mb}\n');
      put('fs/session/memory.max', '${12000 * _mb}\n');
      put('fs/session/memory.current', '${10000 * _mb}\n');
      put(
        'fs/session/memory.stat',
        'anon 1\ninactive_file ${1000 * _mb}\nactive_file ${600 * _mb}\n',
      );
      put('fs/session/shell/memory.events', 'low 0\noom 3\noom_kill 2\n');
      expect(read(), (limitMb: 12000, availMb: 3300));
      expect(kills(), 2);
    },
  );

  test('v1, and a path of a tree this container does not see', () {
    put('self', '9:cpu,cpuacct:/x\n4:memory:/outside/box\n');
    put('fs/memory/memory.limit_in_bytes', '${8000 * _mb}');
    put('fs/memory/memory.usage_in_bytes', '${7500 * _mb}');
    put('fs/memory/memory.stat', 'total_inactive_file ${500 * _mb}\n');
    put('fs/memory/memory.oom_control', 'under_oom 0\noom_kill 7\n');
    expect(read(), (limitMb: 8000, availMb: 1000));
    expect(kills(), 7);
  });

  test('no limit, or nothing there: null, the machine as it is', () {
    expect(read(), isNull);
    expect(kills(), isNull);
    put('self', '4:memory:/\n');
    put('fs/memory/memory.limit_in_bytes', '9223372036854771712');
    put('fs/memory/memory.usage_in_bytes', '1');
    expect(read(), isNull);
  });

  test('a process tree is counted with all it started', () async {
    final Process p = await Process.start('bash', <String>[
      '-c',
      'sleep 30 & echo up; wait',
    ]);
    addTearDown(p.kill);
    // Until its own program runs it has next to no memory.
    expect(await p.stdout.transform(utf8.decoder).first, 'up\n');
    expect(processTreesMb(<int>{p.pid}), inInclusiveRange(1, 64));
    expect(processTreesMb(<int>{pid}), greaterThan(64));
  }, testOn: 'linux');
}
