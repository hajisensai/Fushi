// Contract of tool/sched/sched_batch_logs.dart: a remote batch's ssh log and
// streams are removed when it ends clean, kept bounded (first and last half
// of each stream, the cut said) when not, and the kept ones are pruned by
// age and by total size (BUG-5974).

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_batch_logs.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('sched_batch_logs_'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left in the temp directory.
    }
  });

  List<Directory> batches() => dir.listSync().whereType<Directory>().toList();

  test('a clean batch removes its transcript', () async {
    final SchedBatchLog log = SchedBatchLogs(dir).open('self-mac', 1)!;
    log.out(utf8.encode('out\n'));
    log.err(utf8.encode('err\n'));
    File(log.sshLogPath).writeAsStringSync('debug1: x\n');
    expect(log.sshOptions, <String>[
      '-E',
      log.sshLogPath,
      '-o',
      'LogLevel=DEBUG1',
    ]);
    expect(await log.finish(keep: false), isNull);
    expect(batches(), isEmpty);
  });

  test('a kept one holds the streams as they came, named by node and slot '
      '(1-based)', () async {
    final SchedBatchLog log = SchedBatchLogs(dir).open('self mac', 1)!;
    log.out(utf8.encode('a\n'));
    log.out(utf8.encode('b\n'));
    log.err(utf8.encode('e\n'));
    final String? path = await log.finish(keep: true);
    expect(path, isNotNull);
    expect(path, matches(RegExp(r'/\d{8}-\d{6}-self_mac-s2-[0-9a-f]{6}$')));
    expect(File('$path/stdout.log').readAsStringSync(), 'a\nb\n');
    expect(File('$path/stderr.log').readAsStringSync(), 'e\n');
  });

  test('a stream past its bound keeps its first and last half and says '
      'how much was cut between', () async {
    final SchedBatchLog log = SchedBatchLogs(
      dir,
      maxStreamBytes: 10,
    ).open('n', 0)!;
    for (final String chunk in <String>['01234', '567', '89ab', 'cdefgh']) {
      log.out(utf8.encode(chunk));
    }
    // ssh's own log the same, cut in place at the end.
    File(log.sshLogPath).writeAsStringSync('ABCDEFGHIJKLMNOP');
    final String path = (await log.finish(keep: true))!;
    expect(
      File('$path/stdout.log').readAsStringSync(),
      '01234\n[... 8 bytes cut by the scheduler ...]\ndefgh',
    );
    expect(
      File('$path/ssh.log').readAsStringSync(),
      'ABCDE\n[... 6 bytes cut by the scheduler ...]\nLMNOP',
    );
  });

  test('what ssh\'s log says: exit-status / exit-signal and its own lines', () {
    final SchedBatchLog log = SchedBatchLogs(dir).open('n', 0)!;
    expect(log.sshSays().said, isEmpty);
    File(log.sshLogPath).writeAsStringSync(
      'debug1: Authenticated to host\n'
      'debug1: client_input_channel_req: channel 0 rtype exit-signal reply 0\n'
      'Connection to host closed.\n',
    );
    final ({bool exitStatus, bool exitSignal, List<String> said}) w = log
        .sshSays();
    expect(w.exitSignal, isTrue);
    expect(w.exitStatus, isFalse);
    expect(w.said, <String>['Connection to host closed.']);
  });

  test('keeping prunes batches past their age, then the oldest past the '
      'total, never the one just kept', () async {
    DateTime now = DateTime(2026, 12, 8, 12);
    final SchedBatchLogs logs = SchedBatchLogs(
      dir,
      maxTotalBytes: 25,
      keepFor: const Duration(days: 1),
      clock: () => now,
    );
    Future<Directory> keep(String node, int bytes, DateTime at) async {
      final SchedBatchLog l = logs.open(node, 0)!;
      l.out(List<int>.filled(bytes, 120));
      final Directory d = Directory((await l.finish(keep: true))!);
      for (final FileSystemEntity f in d.listSync()) {
        (f as File).setLastModifiedSync(at);
      }
      return d;
    }

    final Directory old = await keep(
      'old',
      1,
      now.subtract(const Duration(days: 3)),
    );
    final Directory a = await keep(
      'a',
      10,
      now.subtract(const Duration(hours: 3)),
    );
    expect(old.existsSync(), isFalse, reason: 'past its age');
    final Directory b = await keep(
      'b',
      10,
      now.subtract(const Duration(hours: 2)),
    );
    expect(a.existsSync() && b.existsSync(), isTrue, reason: '20 <= 25');
    now = now.add(const Duration(minutes: 1));
    final Directory c = await keep('c', 10, now);
    expect(a.existsSync(), isFalse, reason: 'the oldest past the total');
    expect(b.existsSync() && c.existsSync(), isTrue);
  });
}
