import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';

void main() {
  late Directory dir;
  late File log;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('glog_test');
    log = File('${dir.path}${Platform.pathSeparator}hibiki_glookup.log');
    debugSetGlookupLogFile(log);
    debugSetGlookupLogLineWriter(null);
  });

  tearDown(() async {
    await flushGlookupLog();
    debugSetGlookupLogLineWriter(null);
    debugSetGlookupLogFile(null);
    dir.deleteSync(recursive: true);
  });

  test('逐行追加，不覆盖其它写者已追加的内容', () async {
    glog('first');
    await flushGlookupLog();
    // 模拟 runner 的 NativeGlog 在两行之间追加。
    log.writeAsStringSync('native line\n', mode: FileMode.append);
    glog('second');
    await flushGlookupLog();

    final List<String> lines = log.readAsLinesSync();
    expect(lines, hasLength(3));
    expect(lines[0], endsWith('  first'));
    expect(lines[1], 'native line');
    expect(lines[2], endsWith('  second'));
  });

  test('大量日志按调用顺序写入，原生写者可在行间追加', () async {
    int writes = 0;
    debugSetGlookupLogLineWriter((String line) async {
      await log.writeAsString(line, mode: FileMode.append);
      if (++writes == 1) {
        await log.writeAsString('native line\n', mode: FileMode.append);
      }
    });

    for (int i = 0; i < 1000; i++) {
      glog('line-$i');
    }
    await flushGlookupLog();

    final List<String> lines = log.readAsLinesSync();
    expect(lines, hasLength(1001));
    expect(lines.first, endsWith('  line-0'));
    expect(lines[1], 'native line');
    for (int i = 1; i < 1000; i++) {
      expect(lines[i + 1], endsWith('  line-$i'));
    }
  });

  test('超长行截断并注明截掉的字符数', () async {
    final String long = 'x' * (kGlookupLogMaxLineChars + 25);
    expect(clampGlookupLogLine('short'), 'short');
    expect(
      clampGlookupLogLine(long),
      '${'x' * kGlookupLogMaxLineChars}…(+25 chars)',
    );
    glog(long);
    await flushGlookupLog();
    expect(log.readAsStringSync(), contains('…(+25 chars)'));
  });

  test('超过上限的旧日志整体换名为 .1，新内容写进新文件', () async {
    final RandomAccessFile raf = log.openSync(mode: FileMode.write);
    raf.truncateSync(kGlookupLogMaxBytes + 1);
    raf.closeSync();
    final File stale = File('${log.path}.1')..writeAsStringSync('stale');

    glog('after rotate');
    await flushGlookupLog();

    final File previous = File('${log.path}.1');
    expect(previous.lengthSync(), kGlookupLogMaxBytes + 1);
    expect(stale.path, previous.path);
    expect(log.readAsLinesSync().single, endsWith('  after rotate'));
  });

  test('写盘阻塞时 glog 立即返回，事件循环仍能继续', () async {
    final Completer<void> gate = Completer<void>();
    final List<String> written = <String>[];
    debugSetGlookupLogLineWriter((String line) async {
      await gate.future;
      written.add(line);
    });

    glog('blocked write');
    await Future<void>.delayed(Duration.zero);

    bool flushed = false;
    unawaited(
      flushGlookupLog().then((_) {
        flushed = true;
      }),
    );
    await Future<void>.delayed(Duration.zero);
    expect(flushed, isFalse);

    gate.complete();
    await flushGlookupLog();
    expect(flushed, isTrue);
    expect(written.single, endsWith('  blocked write\n'));
  });

  test('写盘长期拥塞时只保留最新 4096 行并写丢弃摘要', () async {
    final Completer<void> gate = Completer<void>();
    final List<String> written = <String>[];
    debugSetGlookupLogLineWriter((String line) async {
      if (written.isEmpty) await gate.future;
      written.add(line);
    });

    for (int i = 0; i <= kGlookupLogMaxPendingLines + 8; i++) {
      glog('line-$i');
    }
    gate.complete();
    await flushGlookupLog();

    expect(written.first, endsWith('  line-0\n'));
    expect(written[1], contains('glog: dropped 8 oldest pending lines'));
    expect(written[2], endsWith('  line-9\n'));
    expect(written.last, endsWith('  line-4104\n'));
  });
}
