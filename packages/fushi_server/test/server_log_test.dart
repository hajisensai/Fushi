import 'dart:io';

import 'package:fushi_server/src/server_log.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 服务端日志落盘：写失败不拖垮进程、恢复后接着写、滚动守住上限。
void main() {
  late Directory tmp;
  late Directory logs;
  late File file;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_log_');
    logs = Directory(p.join(tmp.path, 'logs'));
    file = File(p.join(logs.path, 'fushi_server.log'));
  });

  tearDown(() => tmp.delete(recursive: true));

  /// 让日志文件写不进去：`logs` 原地变成一个普通文件。
  void breakLogs() {
    if (logs.existsSync()) logs.renameSync(p.join(tmp.path, 'logs-moved'));
    File(logs.path).writeAsStringSync('');
  }

  test('起来时就写不了：不抛、不留未处理的异步错误，行照样进 recent；修好后接着写', () async {
    breakLogs();
    final ServerLog log = ServerLog(file: file, retryInterval: Duration.zero);
    await log.open();
    log.info('while broken');
    await pumpEventQueue();
    expect(log.recent, contains(endsWith('[info] while broken')));

    File(logs.path).deleteSync();
    log.info('after repair');
    await log.close();
    final String text = file.readAsStringSync();
    expect(text, contains('[info] after repair'));
    expect(text, contains('log file writable again'));
  });

  test('写着写着写不了（滚动时重建失败）：降级、只报一次，修好后接着写', () async {
    final ServerLog log = ServerLog(
      file: file,
      maxBytes: 200,
      retryInterval: Duration.zero,
    );
    await log.open();
    log.info('before');
    // Windows 上改不动装着已打开文件的目录，由上一条用例覆盖。
    breakLogs();
    for (int i = 0; i < 10; i++) {
      log.info('line $i ${'x' * 100}');
    }
    await pumpEventQueue();
    expect(log.recent.where((String l) => l.contains('line ')), hasLength(10));
    expect(
      log.recent.where((String l) => l.contains('cannot write')),
      hasLength(1),
    );

    File(logs.path).deleteSync();
    log.info('after repair');
    await log.close();
    expect(file.readAsStringSync(), contains('[info] after repair'));
  }, testOn: '!windows');

  test('真的盘满（/dev/full）：不抛、不留未处理的异步错误', () async {
    logs.createSync();
    Link(file.path).createSync('/dev/full');
    final ServerLog log = ServerLog(file: file, retryInterval: Duration.zero);
    await log.open();
    log
      ..info('a')
      ..info('b');
    await log.close();
    await pumpEventQueue();
    expect(log.recent, contains(endsWith('[info] b')));
  }, testOn: 'linux');

  test('没到重试间隔不碰文件；close 之后不再重开', () async {
    breakLogs();
    final ServerLog log = ServerLog(file: file);
    await log.open();
    File(logs.path).deleteSync();
    log.info('too early');
    expect(file.existsSync(), isFalse);
    await log.close();

    final ServerLog closed = ServerLog(
      file: file,
      retryInterval: Duration.zero,
    );
    await closed.open();
    await closed.close();
    closed.info('late');
    expect(file.readAsStringSync(), isEmpty);
    expect(closed.recent, contains(endsWith('[info] late')));
  });

  test('滚动按字节计、旧文件先关再改名：当前文件不超上限，相邻两份首尾相接', () async {
    const int maxBytes = 2000;
    final ServerLog log = ServerLog(file: file, maxBytes: maxBytes);
    await log.open();
    int last = 0;
    for (int i = 0; i < 200; i++) {
      log.info('中文日志第 $i 行');
      last = i;
      // 每次写完都已落盘，且最多只多出最后一行。
      expect(file.lengthSync(), lessThan(maxBytes + 100));
    }
    await log.close();
    final List<int> numbers = <int>[
      for (final File f in <File>[File('${file.path}.1'), file])
        for (final RegExpMatch m in RegExp(
          r'第 (\d+) 行',
        ).allMatches(f.readAsStringSync()))
          int.parse(m.group(1)!),
    ];
    expect(numbers, <int>[for (int i = numbers.first; i <= last; i++) i]);
  });

  test('重开接着上次的大小算上限', () async {
    logs.createSync();
    file.writeAsStringSync('${'o' * 300}\n');
    final ServerLog log = ServerLog(file: file, maxBytes: 200);
    await log.open();
    log.info('new');
    await log.close();
    expect(File('${file.path}.1').readAsStringSync(), contains('[info] new'));
    expect(file.readAsStringSync(), isEmpty);
  });
}
