// What waits for the scheduler weighs next to nothing, whichever way it was
// started (tool/claude_hooks/heavy_client.mjs, BUG-7006).
// tests-for-changes: fushi/tool/heavy.dart, fushi/tool/dist_test.dart
// tests-for-changes: tool/claude_hooks/heavy_client.mjs
// tests-for-changes: tool/claude_hooks/heavy_exec.mjs, tool/heavy_enter.sh
@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/heavy_job.dart' show processTreesMb;
import '../helpers/heavy_entry_fixture.dart';

/// Two dozen of them at once are normal on a coding session's machine.
/// Measured 2026-12-31: 14 to 19 MB; from source 304 to 409.
const int kWaitingClientMostMb = 60;

void main() {
  final HeavyEntryFixture fx = HeavyEntryFixture.install();
  late Directory work;

  setUp(() => work = Directory.systemTemp.createTempSync('light_client'));
  tearDown(() => work.deleteSync(recursive: true));

  Future<Process> start(String exe, List<String> args) async {
    final Process p = await Process.start(
      exe,
      args,
      environment: <String, String>{
        ...fx.env,
        'FUSHI_HEAVY_SLOTS': '1',
        'DART': fx.dart,
      }..remove('DIST_CHECKOUT'),
      includeParentEnvironment: false,
    );
    fx.children.add(p);
    return p;
  }

  test('a command that queues waits in $kWaitingClientMostMb MB at most, by '
      'every way in', () async {
    await fx.startDaemon(slots: 1);
    final Process holder = await start(fx.dart, <String>[
      'tool/heavy.dart',
      '--',
      'sleep',
      '600',
    ]);
    unawaited(holder.stdout.drain<void>());
    unawaited(holder.stderr.drain<void>());
    await Future<void>.delayed(Duration.zero);

    const String client = '../tool/claude_hooks';
    final Map<String, (String, List<String>)> ways =
        <String, (String, List<String>)>{
          'the hook': (
            'node',
            <String>['$client/heavy_exec.mjs', 'flutter', 'test', _some],
          ),
          'a script': (
            'bash',
            <String>['-c', '. ../tool/heavy_enter.sh; heavy_through sleep 1'],
          ),
          'heavy.dart, typed': (
            fx.dart,
            <String>['tool/heavy.dart', '--', 'sleep', '1'],
          ),
        };
    for (final MapEntry<String, (String, List<String>)> w in ways.entries) {
      final Process p = await start(w.value.$1, w.value.$2);
      final StringBuffer said = StringBuffer();
      final Completer<void> queued = Completer<void>();
      void hear(String line) {
        said.writeln(line);
        // In the queue, or for another run of this checkout (the one this
        // suite is part of, on a worker): it waits as the same process.
        if ((line.contains('queued') || line.contains('waiting for it')) &&
            !queued.isCompleted) {
          queued.complete();
        }
      }

      for (final Stream<List<int>> s in <Stream<List<int>>>[
        p.stdout,
        p.stderr,
      ]) {
        s.transform(utf8.decoder).transform(const LineSplitter()).listen(hear);
      }
      unawaited(
        p.exitCode.then((int c) {
          if (!queued.isCompleted) {
            queued.completeError('${w.key} ended with $c:\n$said');
          }
        }),
      );
      await queued.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () => fail('${w.key} never queued:\n$said'),
      );
      expect(
        processTreesMb(<int>{p.pid}),
        lessThanOrEqualTo(kWaitingClientMostMb),
        reason: '${w.key}:\n$said',
      );
      p.kill();
      await p.exitCode;
    }
  }, timeout: const Timeout(Duration(minutes: 8)));

  test('dist_test.dart goes on as the compiled client too', () async {
    final Process p = await start(fx.dart, <String>[
      'tool/dist_test.dart',
      '--status',
    ]);
    final String err = await p.stderr.transform(utf8.decoder).join();
    unawaited(p.stdout.drain<void>());
    expect(await p.exitCode, 0, reason: err);
    expect(
      Directory('.dart_tool').listSync().map((FileSystemEntity e) => e.path),
      contains(contains('client-dist_test-')),
      reason: err,
    );
  }, timeout: const Timeout(Duration(minutes: 4)));
}

/// Any suite; it is not run.
const String _some = 'test/tools/cgroup_memory_test.dart';
