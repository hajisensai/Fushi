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

  // The batches' directories (`.staging` is where they are made).
  List<Directory> batches() => dir
      .listSync()
      .whereType<Directory>()
      .where(
        (Directory d) =>
            !d.path.replaceAll(r'\', '/').split('/').last.startsWith('.'),
      )
      .toList();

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
    log.finish(keep: false);
  });

  test('a running batch is marked from the moment its directory appears '
      'until it finishes, and no prune takes it -- by age or by size; one '
      'whose mark outlived keepFor (its scheduler died) goes', () async {
    DateTime now = DateTime(2026, 12, 8, 12);
    final SchedBatchLogs logs = SchedBatchLogs(
      dir,
      maxTotalBytes: 5,
      keepFor: const Duration(days: 1),
      clock: () => now,
    );
    final SchedBatchLog running = logs.open('run', 0)!;
    final File mark = File('${running.dir.path}/$kSchedBatchOpenMark');
    expect(mark.existsSync(), isTrue);
    mark.setLastModifiedSync(now);
    running.out(List<int>.filled(50, 120));
    File(running.sshLogPath).writeAsStringSync('x' * 50);
    // Over the total and (by its files) old: still running, so kept.
    for (final FileSystemEntity f in running.dir.listSync()) {
      if (f is File && f.path != mark.path) {
        f.setLastModifiedSync(now.subtract(const Duration(days: 3)));
      }
    }
    final SchedBatchLog other = logs.open('other', 0)!;
    other.out(List<int>.filled(50, 120));
    final Directory kept = Directory((await other.finish(keep: true))!);
    expect(running.dir.existsSync(), isTrue);
    expect(kept.existsSync(), isTrue, reason: 'the one just kept is spared');
    logs.prune();
    expect(kept.existsSync(), isFalse, reason: 'over the total, finished');
    expect(running.dir.existsSync(), isTrue);

    await running.finish(keep: false);
    expect(running.dir.existsSync(), isFalse);

    // A batch whose scheduler died: nothing holds its files any more, and
    // its mark stays; kept while the mark is within keepFor, gone after.
    final Directory dead = Directory('${dir.path}/20261208-120000-dead-s1-0')
      ..createSync();
    File('${dead.path}/$kSchedBatchOpenMark')
      ..writeAsStringSync('pid=1\n')
      ..setLastModifiedSync(now);
    File('${dead.path}/stdout.log')
      ..writeAsStringSync('x' * 50)
      ..setLastModifiedSync(now.subtract(const Duration(days: 3)));
    logs.prune();
    expect(dead.existsSync(), isTrue, reason: 'marked within keepFor');
    now = now.add(const Duration(days: 2));
    logs.prune();
    expect(dead.existsSync(), isFalse);

    final SchedBatchLog done = logs.open('done', 0)!;
    final String path = (await done.finish(keep: true))!;
    expect(File('$path/$kSchedBatchOpenMark').existsSync(), isFalse);
  });

  test(
    'ssh\'s log past its bound while the batch runs is reported once, '
    'on its own every sshLogCheckEvery; never after the batch ended',
    () async {
      final SchedBatchLog log = SchedBatchLogs(
        dir,
        maxStreamBytes: 10,
        sshLogCheckEvery: const Duration(milliseconds: 20),
      ).open('n', 0)!;
      final List<int> over = <int>[];
      log.onSshLogOver = over.add;
      File(log.sshLogPath).writeAsStringSync('ABCDEFGHIJ');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(over, isEmpty, reason: 'at the bound');
      File(log.sshLogPath).writeAsStringSync('KL', mode: FileMode.append);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(over, <int>[12]);
      File(log.sshLogPath).writeAsStringSync('MN', mode: FileMode.append);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(over, <int>[12], reason: 'once');
      // Kept: cut to its first and last half once ssh is done with it.
      final String path = (await log.finish(keep: true))!;
      expect(
        File('$path/ssh.log').readAsStringSync(),
        'ABCDE\n[... 4 bytes cut by the scheduler ...]\nJKLMN',
      );

      final SchedBatchLog ended = SchedBatchLogs(
        dir,
        maxStreamBytes: 10,
        sshLogCheckEvery: const Duration(milliseconds: 20),
      ).open('n', 1)!;
      ended.onSshLogOver = over.add;
      await ended.finish(keep: false);
      File(ended.sshLogPath)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('x' * 100);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(over, <int>[12]);
    },
  );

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
