// tests-for-changes: fushi/tool/**
// The state-directory logs grow through one capped append
// (tool/test_flow/bounded_log.dart): tasks.jsonl used to have no cap at all
// while daemon.log and history.jsonl each carried their own (2026-11-30).

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/bounded_log.dart';

void main() {
  test('appends whole lines; past the cap keeps the newer half', () {
    final Directory dir = Directory.systemTemp.createTempSync('bounded-log-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File f = File('${dir.path}/x.jsonl');
    for (int i = 0; i < 100; i++) {
      appendBoundedLog(f, '{"i":$i}\n', maxBytes: 400);
      expect(f.lengthSync(), lessThanOrEqualTo(400 + 10));
    }
    final List<String> lines = f.readAsLinesSync();
    expect(lines.last, '{"i":99}');
    // Cut at a line start: every line is whole.
    for (final String l in lines) {
      expect(l, matches(RegExp(r'^\{"i":\d+\}$')));
    }
    expect(lines.length, lessThan(100));
  });

  test('a child\'s lines: one write per event-loop turn, under the cap, '
      'nothing after close', () async {
    final Directory dir = Directory.systemTemp.createTempSync('bounded-log-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File f = File('${dir.path}/run.log');
    final BoundedLogLines log = BoundedLogLines(f, maxBytes: 400)
      ..add('first')
      ..add('second');
    // Pending until the turn ends: a burst is one append, not one per line.
    expect(f.existsSync(), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(f.readAsLinesSync(), <String>['first', 'second']);
    for (int i = 0; i < 200; i++) {
      log.add('line $i');
      if (i.isEven) await Future<void>.delayed(Duration.zero);
    }
    log
      ..add('last')
      ..close()
      ..add('after close');
    await Future<void>.delayed(Duration.zero);
    final List<String> lines = f.readAsLinesSync();
    expect(f.lengthSync(), lessThanOrEqualTo(400 + 20));
    expect(lines.last, 'last');
    for (final String l in lines) {
      expect(l, matches(RegExp(r'^(line \d+|last)$')));
    }
  });

  test(
    'a lost write of a child\'s lines goes to onError, not to the caller',
    () {
      final Directory dir = Directory.systemTemp.createTempSync('bounded-log-');
      addTearDown(() => dir.deleteSync(recursive: true));
      // A directory where the file should be: every append fails.
      final List<FileSystemException> errors = <FileSystemException>[];
      BoundedLogLines(File(dir.path), onError: errors.add)
        ..add('x')
        ..close();
      expect(errors, hasLength(1));
    },
  );

  test('state-directory logs append through appendBoundedLog only', () {
    // Every `FileMode.append` under tool/ is the capped append itself, a lock
    // file opened in append mode (never written), or a log of one run's own
    // directory (bounded by the run).
    const Set<String> perRunLogs = <String>{
      // .codex-test/flutter-test/flutter_test.jsonl of one
      // flutter_test_failures.dart run, emptied when the run starts. The
      // verdict and the suite timings are read from all of it: it must not be
      // halved.
      'tool/test_flow/test_groups.dart',
      // .codex-test/dist/<runId>/run.log, batches.jsonl, <what>.<node>.log
      'tool/sched/sched_dist_job.dart',
      // GitHub Actions' $GITHUB_ENV / $GITHUB_PATH command files (one line
      // each per `ensure`), owned and discarded by the runner per job.
      'tool/flutter_sdk_store.dart',
      // %TEMP%/fushi-local-gate/<sha>/<item>.log: deleted when the run
      // starts that item (setup.log when the run starts), one run's output.
      'tool/local_gate.dart',
      // GitHub Actions' $GITHUB_OUTPUT (a few key=value lines per step),
      // owned and discarded by the runner per step.
      'tool/unit_status_ci.dart',
      // <checkout>/.dart_tool/fushi_setup_steps.jsonl: two lines per lock a
      // setup waits for; every setup begins the file anew (setup_steps.sh).
      'tool/test_flow/said_lock.dart',
      // <state>/auto-gate/pr-<N>-<sha12>.log: one auto-claimed local_gate
      // run's output per (PR, head SHA) (the ledger does not start a settled
      // SHA again), swept after kAutoGateKeepFor.
      'tool/sched/sched_auto_gate.dart',
    };
    final List<String> offenders = <String>[];
    int seen = 0;
    for (final FileSystemEntity e in Directory(
      'tool',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (path == 'tool/test_flow/bounded_log.dart') continue;
      final List<String> lines = e.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        if (!lines[i].contains('FileMode.append')) continue;
        seen++;
        final String after = lines
            .sublist(i, (i + 12).clamp(0, lines.length))
            .join('\n');
        final bool lockFile =
            lines[i].contains('openSync(mode: FileMode.append)') &&
            (after.contains('lockSync') || after.contains('lockSaying('));
        if (lockFile || perRunLogs.contains(path)) continue;
        offenders.add('$path:${i + 1}: ${lines[i].trim()}');
      }
    }
    expect(seen, greaterThan(0), reason: 'the scan found nothing to judge');
    expect(
      offenders,
      isEmpty,
      reason:
          'a log under the heavy / scheduler state directory must grow through '
          'appendBoundedLog (tool/test_flow/bounded_log.dart), or it grows '
          'without bound',
    );
  });
}
