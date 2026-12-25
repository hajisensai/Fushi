// tool/heavy.dart end to end on Windows only: the console it was started
// from, and the peak a run's Job Object measures. The rest of the entry
// point is heavy_entry_test.dart, on any machine.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_daemon.dart';
import '../helpers/heavy_entry_fixture.dart';

void main() {
  final HeavyEntryFixture fx = HeavyEntryFixture.install();

  test('a run here records the peak its job measured', () async {
    await fx.startDaemon();
    final String cwd = '${fx.tmp.path}/plain';
    for (final String file in <String>['a.dart', 'b.dart']) {
      File('$cwd/$file').writeAsStringSync('void main() {}\n');
    }
    final ProcessResult r = await fx.run(<String>[
      '--cap-mb=4096',
      '--',
      'dart',
      'analyze',
      'a.dart',
      'b.dart',
    ], cwd);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    final Map<String, Object?> record =
        jsonDecode(
              File('${fx.tmp.path}/heavy/history.jsonl').readAsLinesSync().last,
            )
            as Map<String, Object?>;
    expect(record['peakMb'], isPositive);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the console it was started from gone: the run ends with 78 and takes '
      'its command with it', () async {
    final SchedDaemon d = await fx.startDaemon();
    // A headless console of its own whose host is then killed -- what a
    // stopped tool call does; stdout / stderr go to a file, as an agent's
    // pipes do.
    final Process host = await Process.start(
      'conhost.exe',
      <String>[
        '--headless',
        'cmd.exe',
        '/c',
        fx.dart,
        fx.heavy,
        '--',
        'ping',
        '-n',
        '300',
        '127.0.0.1',
        '>',
        '${fx.tmp.path}/run.log',
        '2>&1',
      ],
      workingDirectory: '${fx.tmp.path}/plain',
      environment: fx.env,
      includeParentEnvironment: false,
    );
    fx.children.add(host);
    unawaited(host.stdout.drain<void>());
    unawaited(host.stderr.drain<void>());
    await untilHolds(
      () => d.debugWorld().running.isNotEmpty,
      timeout: const Duration(minutes: 2),
    );
    // The command itself has started (ping wrote its first line): only
    // then is it a run the caller's going ends. Killed between the grant
    // and the start, heavy does not start it at all and says only "the
    // caller is gone ... Not running it." (exit 78, no `-> exit` line):
    // the 2026-11-30 red of this test was that race, not a heavy bug.
    // The console's code page decides ping's bytes (GBK on a Chinese
    // Windows): read leniently.
    final File log = File('${fx.tmp.path}/run.log');
    String logText() => log.existsSync()
        ? utf8.decode(log.readAsBytesSync(), allowMalformed: true)
        : '';
    await untilHolds(
      () => logText()
          .split('\n')
          .any(
            (String l) =>
                l.trim().isNotEmpty &&
                !l.startsWith('heavy') &&
                !l.startsWith('sched'),
          ),
      timeout: const Duration(minutes: 1),
    );
    Process.killPid(host.pid);
    // heavy writes history before it prints the exit line. Seeing the
    // record alone does not mean redirected stderr has reached run.log.
    final File history = File('${fx.tmp.path}/heavy/history.jsonl');
    await untilHolds(
      () =>
          logText().contains('-> exit 78') &&
          history.existsSync() &&
          history.readAsLinesSync().any(
            (String l) => (jsonDecode(l) as Map<String, Object?>)['exit'] == 78,
          ),
      timeout: const Duration(minutes: 1),
    );
    // The lease went with it.
    await untilHolds(() => d.debugWorld().running.isEmpty);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
