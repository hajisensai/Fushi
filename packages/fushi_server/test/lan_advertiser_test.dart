@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_server/src/lan_advertiser.dart';
import 'package:test/test.dart';

import 'support/poll_until.dart';

/// 局域网广播子进程的看护：退出要记原因、按退避重启，停机后不再拉起。
void main() {
  late List<Process> launched;
  late _RecordingLog log;

  setUp(() {
    launched = <Process>[];
    log = _RecordingLog();
    final EngineLogSink previous = engineLog;
    engineLog = log;
    addTearDown(() => engineLog = previous);
  });

  LanAdvertiser advertiser(
    String script, {
    Duration first = Duration.zero,
    Duration max = Duration.zero,
    Duration spawnDelay = Duration.zero,
  }) => LanAdvertiser(
    deviceName: 'nas',
    deviceId: 'id',
    port: 1,
    tlsEnabled: false,
    firstRestartDelay: first,
    maxRestartDelay: max,
    startProcess: (String _, List<String> _) async {
      await Future<void>.delayed(spawnDelay);
      final Process p = await Process.start('/bin/sh', <String>['-c', script]);
      launched.add(p);
      return p;
    },
  );

  test('子进程退出：记下退出码与原因，重新拉起', () async {
    final LanAdvertiser adv = advertiser(
      'echo "Failed to create client object: Daemon not running" >&2; exit 1',
    );
    await adv.start();
    await pollUntil(() => launched.length >= 3, reason: '退出后重启两次');
    await adv.stop();
    expect(
      log.lines,
      contains(allOf(contains('exited with code 1'), contains('Daemon not'))),
    );
  });

  test('连续退出：重启间隔翻倍，封顶', () async {
    final LanAdvertiser adv = advertiser(
      'exit 1',
      first: const Duration(milliseconds: 1000),
      max: const Duration(milliseconds: 3000),
    );
    await adv.start();
    await pollUntil(
      () =>
          log.lines.where((String l) => l.contains('restarting in')).length >=
          4,
      reason: '四次退出',
    );
    await adv.stop();
    expect(
      <String>[
        for (final String l in log.lines)
          if (l.contains('restarting in')) l.split('restarting in ').last,
      ].take(4),
      <String>['1s', '2s', '3s', '3s'],
    );
  });

  test('广播程序没装：只报一行，不反复试', () async {
    int attempts = 0;
    final LanAdvertiser adv = LanAdvertiser(
      deviceName: 'nas',
      deviceId: 'id',
      port: 1,
      tlsEnabled: false,
      firstRestartDelay: Duration.zero,
      maxRestartDelay: Duration.zero,
      startProcess: (String exe, List<String> args) {
        attempts++;
        throw ProcessException(exe, args, 'not found');
      },
    );
    await adv.start();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(attempts, 1);
    expect(adv.isAdvertising, isFalse);
    expect(log.lines, contains(contains('no mDNS publisher available')));
  });

  test('任意时刻停机：之后不再拉起，也不留活着的子进程', () async {
    final Random random = Random(20261224);
    for (int round = 0; round < 25; round++) {
      launched.clear();
      final LanAdvertiser adv = advertiser(
        // 一半的轮次子进程自己退（停机撞上重启），一半一直活着。
        round.isEven ? 'exit 1' : 'exec sleep 60',
        spawnDelay: Duration(milliseconds: random.nextInt(4)),
      );
      final Future<void> starting = adv.start();
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(25)));
      await adv.stop();
      await starting;
      // 停机那一刻正在起的子进程（起来就被杀）也算进来。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final int settled = launched.length;
      await Future.wait(<Future<int>>[
        for (final Process p in launched) p.exitCode,
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(launched, hasLength(settled), reason: 'round $round');
      expect(adv.isAdvertising, isFalse);
    }
  });
}

class _RecordingLog implements EngineLogSink {
  final List<String> lines = <String>[];

  @override
  void log(String source, Object error, [StackTrace? stack]) =>
      lines.add('$error');

  @override
  void logDiagnostic(String source, Object info) => lines.add('$info');

  @override
  void logFatal(String source, Object error, [StackTrace? stack]) =>
      lines.add('$error');
}
