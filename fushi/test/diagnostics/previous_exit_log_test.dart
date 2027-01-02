// 上次进程退出取证（反馈 WkL9BvD7Z9 / XDV7Mzc2gw / O2eI1Bewe_ 等「Dart 日志无栈」）：
// 各平台摘要的解析、会话标记、Android 假通道，以及最终确实进了反馈上传的日志文本。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/native_attribution_probe.dart';
import 'package:fushi/src/diagnostics/previous_exit_log.dart';
import 'package:fushi/src/feedback/feedback_diagnostics.dart';
import 'package:fushi/src/startup/headless_launch_gate.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/held_marker_file.dart';
import 'package:fushi_launch_presence/fushi_launch_presence.dart';

import '../helpers/source_guard.dart';
import '../helpers/windows_open_file_semantics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('prev_exit_'));
  tearDown(() async {
    await HeldMarkerFile.closeAllForTesting();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶发占用，留给系统清理。
    }
  });

  test('路径脱敏：三种用户目录的用户名都换成 <user>', () {
    expect(
      redactExitReportPaths(
        r'C:\Users\alice\AppData\x.dll /Users/bob/a /home/c/d',
      ),
      r'C:\Users\<user>\AppData\x.dll /Users/<user>/a /home/<user>/d',
    );
  });

  group('会话标记', () {
    File markerFile() => File('${tmp.path}/session_marker.json');

    test('首次启动没有上次会话；停在前台没了 → 严重的未正常退出', () {
      final SessionMarker first = SessionMarker(
        markerFile(),
        pid: 11,
        version: '3.0.1',
      );
      expect(first.start(nowMs: 1000), isNull);
      first.recordLifecycle('resumed', nowMs: 2000);
      first.recordMemoryPressure(nowMs: 2500);

      final PreviousSession? prev = SessionMarker(
        markerFile(),
        pid: 12,
        version: '3.0.1',
      ).start(nowMs: 3000);
      final ExitReportEntry? entry = describeUncleanPreviousSession(prev);
      expect(entry, isNotNull);
      expect(entry!.severe, isTrue);
      expect(entry.source, kPreviousExitUncleanSource);
      expect(entry.text, contains('pid=11'));
      expect(entry.text, contains('lastLifecycle=resumed'));
      expect(entry.text, contains('memoryPressure=1x'));
    });

    test('内存采样只留最近 kSessionMemorySampleCount 次，随标记落盘、进未正常退出摘要（BUG-4075）', () {
      final SessionMarker m = SessionMarker(markerFile(), pid: 21, version: 'v')
        ..start(nowMs: 1);
      m.recordLifecycle('resumed', nowMs: 2);
      for (int i = 0; i < kSessionMemorySampleCount + 2; i++) {
        m.recordMemorySample('s$i');
      }

      final PreviousSession? prev = SessionMarker(
        markerFile(),
        pid: 22,
        version: 'v',
      ).start(nowMs: 3);
      expect(prev!.memorySamples, <String>[
        for (int i = 2; i < kSessionMemorySampleCount + 2; i++) 's$i',
      ]);
      final ExitReportEntry entry = describeUncleanPreviousSession(prev)!;
      expect(entry.text, contains('memory=[${prev.memorySamples.join('; ')}]'));

      // 新会话从空环开始：上次的采样不串进这次。
      final PreviousSession? third = SessionMarker(
        markerFile(),
        pid: 23,
        version: 'v',
      ).start(nowMs: 4);
      expect(third!.memorySamples, isEmpty);
      expect(
        describeUncleanPreviousSession(third)!.text,
        isNot(contains('memory=')),
      );
    });

    test('旧版标记没有 memorySamples / 内容不合法时按空处理', () {
      final PreviousSession? old = PreviousSession.tryParse(
        jsonEncode(<String, Object?>{
          'pid': 1,
          'lifecycle': 'resumed',
          'memorySamples': <Object?>[1, '', 'ok', null],
        }),
      );
      expect(old!.memorySamples, <String>['ok']);
      expect(
        PreviousSession.tryParse(
          jsonEncode(<String, Object?>{'pid': 1, 'memorySamples': 'x'}),
        )!.memorySamples,
        isEmpty,
      );
    });

    test('采样文本：时刻、RSS、探针读数与触发原因；探针抛异常记 probe! 不中断', () async {
      final String line = await describeMemorySample(
        now: DateTime(2026, 11, 5, 9, 8, 7),
        rssBytes: 1903 << 20,
        maxRssBytes: 2070 << 20,
        probes: <MemoryProbe>[
          () => 'srs=1/2',
          () => null,
          () => throw StateError('boom'),
          () async => 'vm=[anon 1.0MB/1]',
          () async => throw StateError('async boom'),
        ],
        trigger: 'pressure',
      );
      expect(
        line,
        '09:08:07 rss=1903MB max=2070MB srs=1/2 probe! vm=[anon 1.0MB/1] '
        'probe! (pressure)',
      );
      expect(
        await describeMemorySample(
          now: DateTime(2026, 1, 1, 23, 59, 0),
          rssBytes: 0,
          maxRssBytes: 0,
        ),
        '23:59:00 rss=0MB max=0MB',
      );
    });

    test('线程数探针：从 /proc/self/status 正文取 Threads 行', () {
      expect(
        parseProcStatusThreads('Name:\tapp\nThreads:\t95\nVmRSS:\t1 kB\n'),
        'thr=95',
      );
      expect(parseProcStatusThreads('Name:\tapp\n'), isNull);
      expect(parseProcStatusThreads(null), isNull);
    });

    test(
      'RSS 分项探针：从 /proc/self/status 正文取 RssAnon / RssFile / RssShmem（BUG-4075）',
      () {
        expect(
          parseProcStatusRssBreakdown(
            'Name:\tapp\nVmRSS:\t3145728 kB\nRssAnon:\t2097152 kB\n'
            'RssFile:\t1022976 kB\nRssShmem:\t25600 kB\nThreads:\t95\n',
          ),
          'anon=2048MB file=999MB shm=25MB',
        );
        // 缺的项不写。
        expect(parseProcStatusRssBreakdown('RssAnon:\t1024 kB\n'), 'anon=1MB');
        expect(parseProcStatusRssBreakdown('Name:\tapp\n'), isNull);
        expect(parseProcStatusRssBreakdown(null), isNull);
      },
    );

    test('startMemorySampling 立即采一次并写进本次会话标记；系统内存压力也采', () async {
      await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: 'v',
        isAndroid: false,
        isWindows: false,
        isMacOS: false,
        isIOS: false,
      );
      addTearDown(PreviousExitLog.stopMemorySampling);
      PreviousExitLog.startMemorySampling(
        probes: <MemoryProbe>[() => 'probe=ok'],
      );
      PreviousExitLog.sampleMemory(trigger: 'pressure');

      final PreviousSession? prev = PreviousSession.tryParse(
        markerFile().readAsStringSync(),
      );
      expect(prev!.memorySamples, hasLength(2));
      expect(
        prev.memorySamples.first,
        matches(RegExp(r'rss=\d+MB max=\d+MB probe=ok \(start\)$')),
      );
      expect(prev.memorySamples.last, endsWith('probe=ok (pressure)'));
    });

    test('firstSampleAfter：开头那一次等它完成才采，期间停掉就不补', () async {
      await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: 'v',
        isAndroid: false,
        isWindows: false,
        isMacOS: false,
        isIOS: false,
      );
      addTearDown(PreviousExitLog.stopMemorySampling);
      int probed = 0;
      String probe() {
        probed++;
        return 'probe=ok';
      }

      List<String> samples() => PreviousSession.tryParse(
        markerFile().readAsStringSync(),
      )!.memorySamples;

      final Completer<void> firstFrame = Completer<void>();
      PreviousExitLog.startMemorySampling(
        probes: <MemoryProbe>[probe],
        firstSampleAfter: firstFrame.future,
      );
      expect(probed, 0, reason: '启动关键路径上不许同步读探针');
      expect(samples(), isEmpty);

      firstFrame.complete();
      await pumpEventQueue();
      expect(probed, 1);
      expect(samples().single, endsWith('probe=ok (start)'));

      // 等待期间被停掉：不补采。
      PreviousExitLog.stopMemorySampling();
      final Completer<void> never = Completer<void>();
      PreviousExitLog.startMemorySampling(
        probes: <MemoryProbe>[probe],
        firstSampleAfter: never.future,
      );
      PreviousExitLog.stopMemorySampling();
      never.complete();
      await pumpEventQueue();
      expect(probed, 1);
    });

    test('异步探针（含 nativeMapsProbe）后台完成后落盘；stop 后晚到结果不回写', () async {
      await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: 'v',
        isAndroid: false,
        isWindows: false,
        isMacOS: false,
        isIOS: false,
      );
      addTearDown(PreviousExitLog.stopMemorySampling);

      final File mapsFile = File('${tmp.path}/maps')
        ..writeAsStringSync(
          '7000000000-7000100000 rw-p 00000000 00:00 0 [anon:dart-oldspace]\n',
        );
      addTearDown(resetNativeAttributionProbe);
      debugDescribeMapsCallsInCurrentIsolate = 0;
      debugNativeMapsPathOverride = mapsFile.path;
      // 验证与 app_main.dart 相同的 const <MemoryProbe>[...] tear-off 兼容性。
      const List<MemoryProbe> constProbes = <MemoryProbe>[
        threadCpuProbe,
        nativeMapsProbe,
      ];
      expect(constProbes, hasLength(2));
      PreviousExitLog.startMemorySampling(
        probes: <MemoryProbe>[() => 'sync=1', nativeMapsProbe],
      );
      await PreviousExitLog.sampleMemory(trigger: 'pressure');
      final PreviousSession? prev = PreviousSession.tryParse(
        markerFile().readAsStringSync(),
      );
      expect(
        prev!.memorySamples.any(
          (String s) =>
              s.contains('sync=1 vm=[dart-oldspace 1.0MB/1] (pressure)'),
        ),
        isTrue,
      );
      expect(debugDescribeMapsCallsInCurrentIsolate, 0);

      // stopMemorySampling 之后晚到的异步探针不得再写入旧标记。
      final int countBefore = prev.memorySamples.length;
      final Completer<String?> lateProbe = Completer<String?>();
      PreviousExitLog.stopMemorySampling();
      PreviousExitLog.startMemorySampling(
        probes: <MemoryProbe>[() => lateProbe.future],
        firstSampleAfter: Completer<void>().future,
      );
      final Future<void> pending = PreviousExitLog.sampleMemory(
        trigger: 'late',
      );
      PreviousExitLog.stopMemorySampling();
      lateProbe.complete('stale=1');
      await pending;
      final PreviousSession? afterStop = PreviousSession.tryParse(
        markerFile().readAsStringSync(),
      );
      expect(afterStop!.memorySamples, hasLength(countBefore));
    });

    test('BUG-4953：上次进程之后装了新版本（iOS 更新时被系统结束）按更新处理、不报闪退', () {
      // 反馈 QL5TsHwY78：27417 启动、进 resumed 后被 TestFlight 装新版结束，下次启动是
      // 27714；平台不留原因、没有 MetricKit 负载，旧判定按「停在前台时没了」弹了闪退报告。
      SessionMarker(markerFile(), pid: 69768, version: '3.3.0-debug.27417')
        ..start(nowMs: 1000)
        ..recordLifecycle('resumed', nowMs: 1094);
      final PreviousSession prev = SessionMarker(
        markerFile(),
        pid: 70000,
        version: '3.3.0-debug.27714',
      ).start(nowMs: 100000)!;

      final ExitReportEntry updated = describeUncleanPreviousSession(
        prev,
        currentVersion: '3.3.0-debug.27714',
      )!;
      expect(updated.kind, PreviousExitKind.appUpdated);
      expect(updated.severe, isFalse);
      expect(updated.text, contains('3.3.0-debug.27714'));
      final PreviousExitVerdict verdict = classifyPreviousExit(
        <ExitReportEntry>[updated],
        version: prev.version,
        nowMs: 100000,
      )!;
      expect(verdict.kind, PreviousExitKind.appUpdated);
      expect(verdict.worthReporting, isFalse);

      // 真有崩溃证据（MetricKit / .ips）时照常按崩溃上报。
      expect(
        classifyPreviousExit(
          <ExitReportEntry>[
            updated,
            const ExitReportEntry(
              kIosCrashDiagnosticSource,
              'signal=11',
              severe: true,
              kind: PreviousExitKind.crash,
            ),
          ],
          version: prev.version,
          nowMs: 100000,
        )!.worthReporting,
        isTrue,
      );

      // 同版本、或任一侧版本未知（没注入 FUSHI_BUILD_VERSION）：仍是疑似闪退。
      for (final String? current in <String?>[
        '3.3.0-debug.27417',
        null,
        '',
        kUnknownSessionVersion,
      ]) {
        const PreviousSession same = PreviousSession(
          pid: 1,
          startedAt: 1,
          version: '3.3.0-debug.27417',
          lifecycle: 'resumed',
          lifecycleAt: 2,
          clean: false,
        );
        expect(
          describeUncleanPreviousSession(same, currentVersion: current)!.kind,
          PreviousExitKind.unexpected,
          reason: 'current=$current',
        );
      }
      expect(
        describeUncleanPreviousSession(
          const PreviousSession(
            pid: 1,
            startedAt: 1,
            version: kUnknownSessionVersion,
            lifecycle: 'resumed',
            lifecycleAt: 2,
            clean: false,
          ),
          currentVersion: '3.3.0-debug.27714',
        )!.kind,
        PreviousExitKind.unexpected,
      );
    });

    test('BUG-4953：iOS 收集链路把版本变了的未正常退出判成更新', () async {
      SessionMarker(markerFile(), pid: 69768, version: '3.3.0-debug.27417')
        ..start(nowMs: 1000)
        ..recordLifecycle('resumed', nowMs: 1094);
      final List<ExitReportEntry> entries = await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: '3.3.0-debug.27714',
        isAndroid: false,
        isWindows: false,
        isMacOS: false,
        isIOS: true,
      );
      final PreviousExitVerdict verdict = classifyPreviousExit(
        entries,
        version: '3.3.0-debug.27417',
        nowMs: 100000,
      )!;
      expect(verdict.kind, PreviousExitKind.appUpdated);
      expect(verdict.worthReporting, isFalse);
    });

    test('停在后台没了只算诊断；正常退出 / detached 不报', () {
      final SessionMarker a = SessionMarker(markerFile(), pid: 1, version: 'v')
        ..start(nowMs: 1);
      a.recordLifecycle('paused', nowMs: 2);
      final ExitReportEntry? bg = describeUncleanPreviousSession(
        SessionMarker(markerFile(), pid: 2, version: 'v').start(nowMs: 3),
      );
      expect(bg!.severe, isFalse);

      final SessionMarker b = SessionMarker(markerFile(), pid: 3, version: 'v')
        ..start(nowMs: 4);
      b.markCleanExit(nowMs: 5);
      expect(
        describeUncleanPreviousSession(
          SessionMarker(markerFile(), pid: 4, version: 'v').start(nowMs: 6),
        ),
        isNull,
      );

      final SessionMarker c = SessionMarker(markerFile(), pid: 5, version: 'v')
        ..start(nowMs: 7);
      c.recordLifecycle('detached', nowMs: 8);
      expect(
        describeUncleanPreviousSession(
          SessionMarker(markerFile(), pid: 6, version: 'v').start(nowMs: 9),
        ),
        isNull,
      );
    });
  });

  test('Android：退出原因分级、trace 摘要脱敏、trim 级别命名', () {
    final List<ExitReportEntry> entries = formatAndroidExitReports(
      <Object?, Object?>{
        'sdk': 34,
        'reasons': <Object?>[
          <Object?, Object?>{
            'reason': 'CRASH_NATIVE',
            'status': 6,
            'description': 'crash',
            'importance': 100,
            'pssKb': 812000,
            'rssKb': 900000,
            'timestamp': 1761550000000,
            'processName': 'app.fushi.reader',
            'pid': 4242,
            'trace': 'signal 11 (SIGSEGV)\nlibflutter.so\n/home/alice/x',
          },
          <Object?, Object?>{
            'reason': 'USER_REQUESTED',
            'status': 0,
            'timestamp': 1761540000000,
            'processName': 'app.fushi.reader:popup',
            'pid': 4100,
          },
        ],
        'trims': <Object?>[
          <Object?, Object?>{
            'level': 15,
            'timestamp': 1761549990000,
            'pid': 4242,
          },
        ],
      },
    );
    expect(entries, hasLength(3));
    expect(entries[0].severe, isTrue);
    expect(entries[0].text, contains('reason=CRASH_NATIVE'));
    expect(entries[0].text, contains('pss=812000KB'));
    expect(entries[0].text, contains('SIGSEGV'));
    expect(entries[0].text, contains('/home/<user>/x'));
    expect(entries[1].severe, isFalse);
    expect(entries[2].source, kAndroidTrimMemorySource);
    expect(entries[2].text, contains('RUNNING_CRITICAL'));
    expect(entries[2].severe, isTrue);
  });

  test('Android：Java 层 CRASH 带落盘栈时报告包含异常类与栈帧', () {
    // 反馈 TlyH9HAD9T / E5IZOyVcbm / Z624TCPsBP / fS-G9X36Xc：系统对 REASON_CRASH 不给
    // trace，原生 JavaCrashCapture 落盘的栈并进 trace 字段，走同一条 trace 显示路径。
    final List<ExitReportEntry>
    entries = formatAndroidExitReports(<Object?, Object?>{
      'sdk': 35,
      'reasons': <Object?>[
        <Object?, Object?>{
          'reason': 'CRASH',
          'status': 0,
          'description': 'crash',
          'importance': 100,
          'pssKb': 0,
          'rssKb': 0,
          'timestamp': 1762614225789,
          'processName': 'app.fushi.reader',
          'pid': 22495,
          'trace':
              'java uncaught exception\n'
              'process=app.fushi.reader pid=22495 thread=main (id=2)\n'
              'at=1762614225700\n'
              'java.lang.OutOfMemoryError: Failed to allocate a 268435456 byte allocation\n'
              '\tat app.fushi.reader.SystemOcrChannel.recognize(SystemOcrChannel.java:120)\n'
              'Caused by: java.lang.IllegalStateException: inner\n'
              '\t... 3 more\n',
        },
      ],
    });
    expect(entries, hasLength(1));
    expect(entries[0].severe, isTrue);
    expect(entries[0].kind, PreviousExitKind.crash);
    expect(entries[0].text, contains('reason=CRASH'));
    expect(
      entries[0].text,
      contains('trace summary:\njava uncaught exception'),
    );
    expect(
      entries[0].text,
      contains('java.lang.OutOfMemoryError: Failed to allocate'),
    );
    expect(
      entries[0].text,
      contains('SystemOcrChannel.recognize(SystemOcrChannel.java:120)'),
    );
    expect(
      entries[0].text,
      contains('Caused by: java.lang.IllegalStateException: inner'),
    );
  });

  test('Android：经真实 MethodChannel 取上次退出原因', () async {
    const MethodChannel channel = MethodChannel('test/process_exit');
    Object? sentArgs;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          expect(call.method, 'consumeExitReports');
          sentArgs = call.arguments;
          return <String, Object?>{
            'sdk': 28,
            'trims': <Object?>[
              <String, Object?>{'level': 80, 'timestamp': 1, 'pid': 9},
            ],
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final List<ExitReportEntry> entries = await PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: 'v',
      isAndroid: true,
      isWindows: false,
      isMacOS: false,
      isIOS: false,
      androidChannel: channel,
      nowMs: 100,
    );
    expect((sentArgs! as Map<Object?, Object?>)['lookbackMs'], isA<int>());
    expect(
      entries.map((ExitReportEntry e) => e.source),
      contains(kAndroidTrimMemorySource),
    );
    expect(
      entries
          .firstWhere(
            (ExitReportEntry e) => e.source == kAndroidTrimMemorySource,
          )
          .text,
      contains('COMPLETE'),
    );
  });

  // 崩溃分诊 e1_jaKAeiF：realme 后台管理 `o-stop(40)` 在 app 进入后台的瞬间杀进程
  // （ApplicationExitInfo importance=400），会话标记还停在 `inactive`，旧判定只看标记 →
  // 「停在前台时没了，疑似闪退」→ 弹闪退报告。同一 pid 的平台记录必须压过标记推断。
  // （`o-stop` 本身后来按厂商停止单独分类（BUG-4370），这里的重要性用例改用不说明原因的
  // OTHER 描述，只测前后台判定。）
  group('Android：同一 pid 的死时重要性压过会话标记的前后台推断', () {
    const MethodChannel channel = MethodChannel('test/process_exit_importance');

    // [reasons] 为 null 模拟 API < 30：原生不读 ApplicationExitInfo，payload 里没有
    // `reasons` 键，`sdk` 记 29。
    Future<PreviousExitVerdict?> verdictFor({
      required String lifecycle,
      required List<Map<String, Object?>>? reasons,
      bool clean = false,
      List<Map<String, Object?>> trims = const <Map<String, Object?>>[],
      List<Map<String, Object?>> uiEvents = const <Map<String, Object?>>[],
    }) async {
      File('${tmp.path}/session_marker.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pid': 19104,
          'startedAt': 1000,
          'version': '3.3.0-debug.23025',
          'lifecycle': lifecycle,
          'lifecycleAt': 4000,
          'clean': clean,
          'initialised': true,
        }),
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (MethodCall call) async => <String, Object?>{
              'sdk': reasons == null ? 29 : 34,
              'reasons': ?reasons,
              'trims': trims,
              'uiEvents': uiEvents,
            },
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final List<ExitReportEntry> entries = await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: '3.3.0-debug.23025',
        isAndroid: true,
        isWindows: false,
        isMacOS: false,
        isIOS: false,
        androidChannel: channel,
        nowMs: 9000,
      );
      return classifyPreviousExit(
        entries,
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
    }

    Map<String, Object?> record({
      required int pid,
      required int importance,
      int timestamp = 5000,
      String reason = 'OTHER',
      String description = '[UNKNOWN] unspecified',
    }) => <String, Object?>{
      'reason': reason,
      'status': 0,
      'description': description,
      'importance': importance,
      'pssKb': 0,
      'rssKb': 1194136,
      'timestamp': timestamp,
      'processName': 'app.fushi.reader',
      'pid': pid,
    };

    test('importance=400（后台）→ 按后台回收，不弹闪退报告', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'inactive',
        reasons: <Map<String, Object?>>[record(pid: 19104, importance: 400)],
      );
      expect(v, isNotNull);
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.worthReporting, isFalse);
      expect(v.summary, contains('androidImportanceAtDeath=400'));
    });

    test('importance=100（前台）→ 仍是疑似闪退', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'inactive',
        reasons: <Map<String, Object?>>[record(pid: 19104, importance: 100)],
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.worthReporting, isTrue);
    });

    test('别的 pid / 早于本会话启动的同号记录不算数，回落到标记推断', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'launching',
        reasons: <Map<String, Object?>>[
          record(pid: 777, importance: 400),
          record(pid: 19104, importance: 400, timestamp: 500),
        ],
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.worthReporting, isTrue);
    });

    // BUG-4266（反馈 vJrUPZW9I8）：125 = IMPORTANCE_FOREGROUND_SERVICE（放歌 / 下载保活 /
    // 悬浮窗），界面可能早已退到后台。标记停在 paused 48 分钟后被 SIGNALED 杀掉，旧判定
    // 按 125 <= 125 直判前台 →「停在前台时没了，疑似闪退」。
    test('importance=125（前台服务）+ 标记停在 paused → 后台回收，不弹闪退报告', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'paused',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, reason: 'SIGNALED'),
        ],
      );
      expect(v, isNotNull);
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.foreground, isFalse);
      expect(v.worthReporting, isFalse);
      expect(v.summary, contains('androidImportanceAtDeath=125'));
      expect(v.summary, contains('停在后台时没了'));
    });

    test('importance=125（前台服务）+ 标记停在 resumed → 仍是疑似闪退', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, reason: 'SIGNALED'),
        ],
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.worthReporting, isTrue);
    });

    // 同一个「125 = 前台服务，界面不一定在前台」的事实，ApplicationExitInfo 条目与会话
    // 标记必须用同一个判定（androidDiedInForeground）：界面早退到后台、只剩前台服务在跑
    // 时被 LOW_MEMORY 杀，旧实现条目仍按 125 判前台 → memoryKill + foreground → 弹闪退报告。
    test('importance=125 + LOW_MEMORY + 标记停在 paused → 后台内存回收，不弹闪退报告', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'paused',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, reason: 'LOW_MEMORY'),
        ],
      );
      expect(v!.kind, PreviousExitKind.memoryKill);
      expect(v.foreground, isFalse);
      expect(v.worthReporting, isFalse);
    });

    test('importance=125 + LOW_MEMORY + 标记停在 resumed → 前台内存回收，照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, reason: 'LOW_MEMORY'),
        ],
      );
      expect(v!.kind, PreviousExitKind.memoryKill);
      expect(v.foreground, isTrue);
      expect(v.worthReporting, isTrue);
    });

    Map<String, Object?> trim(int pid, int level, int timestamp) =>
        <String, Object?>{'level': level, 'timestamp': timestamp, 'pid': pid};
    Map<String, Object?> ui(
      int pid, {
      required bool visible,
      required int at,
    }) => <String, Object?>{'visible': visible, 'timestamp': at, 'pid': pid};

    // BUG-4744（反馈 gTrf6djABo）：pid 19272 前台服务（125）时被 LOW_MEMORY 杀，会话标记
    // 是别的进程的（已 clean），对不上；同一 pid 死前 28 分钟已收到 TRIM_MEMORY_BACKGROUND。
    // 旧判定只看标记 → 对不上按前台 → 弹「低内存闪退」报告。
    test(
      'importance=125 + LOW_MEMORY + 标记对不上 + 同 pid 已 trim BACKGROUND → 后台回收',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'detached',
          clean: true,
          reasons: <Map<String, Object?>>[
            record(pid: 19272, importance: 125, reason: 'LOW_MEMORY'),
          ],
          trims: <Map<String, Object?>>[trim(19272, 40, 3000)],
        );
        expect(v!.kind, PreviousExitKind.memoryKill);
        expect(v.foreground, isFalse);
        expect(v.worthReporting, isFalse);
        expect(v.summary, contains('uiAtDeath=hidden'));
      },
    );

    test('trim 之后界面又可见（原生可见性切换更晚）→ 前台内存回收，照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'detached',
        clean: true,
        reasons: <Map<String, Object?>>[
          record(pid: 19272, importance: 125, reason: 'LOW_MEMORY'),
        ],
        trims: <Map<String, Object?>>[trim(19272, 40, 3000)],
        uiEvents: <Map<String, Object?>>[ui(19272, visible: true, at: 4000)],
      );
      expect(v!.kind, PreviousExitKind.memoryKill);
      expect(v.foreground, isTrue);
      expect(v.worthReporting, isTrue);
      expect(v.summary, contains('uiAtDeath=visible'));
      expect(v.summary, contains('界面可见性切换'));
    });

    test('超长 trace 摘要被截断时 uiAtDeath 标签仍在条目里', () {
      final Map<String, Object?> r = record(
        pid: 19272,
        importance: 125,
        reason: 'CRASH_NATIVE',
      )..['trace'] = 'x' * (kExitSummaryMaxChars * 2);
      final List<ExitReportEntry> entries = formatAndroidExitReports(
        <Object?, Object?>{
          'reasons': <Object?>[r],
          'uiEvents': <Object?>[ui(19272, visible: false, at: 4000)],
        },
      );
      final ExitReportEntry entry = entries.firstWhere(
        (ExitReportEntry e) => e.source == kAndroidExitInfoSource,
      );
      expect(entry.text.length, lessThanOrEqualTo(kExitSummaryMaxChars + 64));
      expect(entry.text, contains('uiAtDeath=hidden'));
    });

    test('原生说界面已隐藏，压过停在 resumed 的会话标记（125）', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, reason: 'SIGNALED'),
        ],
        uiEvents: <Map<String, Object?>>[
          ui(19104, visible: true, at: 1500),
          ui(19104, visible: false, at: 4500),
        ],
      );
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.worthReporting, isFalse);
      expect(v.summary, contains('androidUiAtDeath=hidden'));
    });

    // BUG-5166（反馈 ywhUI7Adc1，realme RMX1971 / Android 10）：API < 30 没有
    // ApplicationExitInfo，旧实现拿不到死亡时刻就丢掉同 pid 的原生证据，标记停在 inactive
    // 按前台算 → 后台被回收却弹「意外退出」。死亡时刻以本次启动（nowMs=9000）为上界。
    test(
      'API 29 无退出记录 + 标记停在 inactive + 同 pid 已 trim UI_HIDDEN → 不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'inactive',
          reasons: null,
          trims: <Map<String, Object?>>[trim(19104, 20, 4700)],
        );
        expect(v, isNotNull);
        expect(v!.foreground, isFalse);
        expect(v.worthReporting, isFalse);
        expect(v.summary, contains('androidUiAtDeath=hidden'));
      },
    );

    test('API 29 无退出记录 + 同 pid 只有 RUNNING_CRITICAL → 照常按前台上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'inactive',
        reasons: null,
        trims: <Map<String, Object?>>[trim(19104, 15, 4700)],
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.foreground, isTrue);
      expect(v.worthReporting, isTrue);
    });

    test('API 29 无退出记录：早于本会话启动的同号 trim（pid 复用）不算', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'inactive',
        reasons: null,
        trims: <Map<String, Object?>>[trim(19104, 20, 500)],
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.worthReporting, isTrue);
    });

    test('有 reasons 但没有这个 pid 的记录 → 同样以本次启动为上界看原生证据', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'inactive',
        reasons: <Map<String, Object?>>[record(pid: 777, importance: 400)],
        trims: <Map<String, Object?>>[trim(19104, 20, 4700)],
      );
      expect(v!.foreground, isFalse);
      expect(v.worthReporting, isFalse);
    });

    test('androidSessionUiVisibleAtDeath：退出记录优先；上界只在 pid 不是本进程时用', () {
      final Map<Object?, Object?> payload = <Object?, Object?>{
        'trims': <Object?>[trim(19104, 20, 4700)],
      };
      expect(
        androidSessionUiVisibleAtDeath(payload, pid: 19104, startedAtMs: 1000),
        isNull,
      );
      expect(
        androidSessionUiVisibleAtDeath(
          payload,
          pid: 19104,
          startedAtMs: 1000,
          nextProcessStartedAtMs: 9000,
          currentPid: 20000,
        ),
        isFalse,
      );
      // 本进程复用了旧 pid：trim 可能是本进程自己的，不用上界。
      expect(
        androidSessionUiVisibleAtDeath(
          payload,
          pid: 19104,
          startedAtMs: 1000,
          nextProcessStartedAtMs: 9000,
          currentPid: 19104,
        ),
        isNull,
      );
      // 有退出记录时用记录的死亡时刻：死在 trim 之前，这条 trim 不算。
      expect(
        androidSessionUiVisibleAtDeath(
          <Object?, Object?>{
            ...payload,
            'reasons': <Object?>[
              record(pid: 19104, importance: 125, timestamp: 4500),
            ],
          },
          pid: 19104,
          startedAtMs: 1000,
          nextProcessStartedAtMs: 9000,
          currentPid: 20000,
        ),
        isNull,
      );
    });

    test('importance=100 是硬事实：原生说隐藏也照样算前台', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'detached',
        clean: true,
        reasons: <Map<String, Object?>>[
          record(pid: 19272, importance: 100, reason: 'LOW_MEMORY'),
        ],
        trims: <Map<String, Object?>>[trim(19272, 40, 3000)],
      );
      expect(v!.foreground, isTrue);
      expect(v.worthReporting, isTrue);
    });

    test('COMPLETE（与 onLowMemory 同值）/ RUNNING_* 不算界面已隐藏，回落到按前台', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'detached',
        clean: true,
        reasons: <Map<String, Object?>>[
          record(pid: 19272, importance: 125, reason: 'LOW_MEMORY'),
        ],
        trims: <Map<String, Object?>>[
          trim(19272, 80, 3000),
          trim(19272, 15, 3500),
        ],
      );
      expect(v!.foreground, isTrue);
      expect(v.worthReporting, isTrue);
    });

    test('androidUiVisibleAtDeath：只认同 pid、死前、起始之后的证据，取最晚一条', () {
      final Map<Object?, Object?> payload = <Object?, Object?>{
        'trims': <Object?>[
          trim(19272, 20, 3000),
          trim(777, 40, 4500),
          trim(19272, 40, 6000),
        ],
        'uiEvents': <Object?>[
          ui(19272, visible: true, at: 500),
          ui(19272, visible: true, at: 4000),
          ui(777, visible: false, at: 4800),
        ],
      };
      expect(
        androidUiVisibleAtDeath(payload, pid: 19272, deathMs: 5000),
        isTrue,
      );
      expect(
        androidUiVisibleAtDeath(payload, pid: 19272, deathMs: 3500),
        isFalse,
      );
      expect(
        androidUiVisibleAtDeath(
          payload,
          pid: 19272,
          deathMs: 2000,
          sinceMs: 1000,
        ),
        isNull,
      );
      expect(androidUiVisibleAtDeath(payload, pid: 1, deathMs: 9000), isNull);
    });

    // BUG-4323（反馈 DyamYE6bPL）：用户撤销运行时权限，系统以 PERMISSION_CHANGE 结束进程
    // （importance=100、标记停在 resumed）。旧 androidExitKind 没有这个分支 → null → 回落到
    // 标记推断「停在前台时没了，疑似闪退」→ 弹闪退报告。
    test(
      'PERMISSION_CHANGE + importance=100 + 标记停在 resumed → 权限变更，不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'resumed',
          reasons: <Map<String, Object?>>[
            record(
              pid: 19104,
              importance: 100,
              reason: 'PERMISSION_CHANGE',
              description: 'permissions revoked',
            ),
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.permissionChanged);
        expect(v.worthReporting, isFalse);
      },
    );

    // BUG-4323（反馈 g8AEGUyQBU）：在系统设置里改「所有文件访问权限」，AOSP
    // StorageManagerService 调 killUid，记成 REASON_OTHER +「[KILL UID] MANAGE_EXTERNAL_STORAGE
    // changed.」。旧实现 OTHER 一律 null → 启动 135ms 后被杀也报成「启动时意外退出」。
    test(
      'OTHER +「[KILL UID] MANAGE_EXTERNAL_STORAGE changed.」→ 权限变更，不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'resumed',
          reasons: <Map<String, Object?>>[
            record(
              pid: 19104,
              importance: 100,
              description: '[KILL UID] MANAGE_EXTERNAL_STORAGE changed.',
            ),
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.permissionChanged);
        expect(v.worthReporting, isFalse);
      },
    );

    test('OTHER + 无关描述 + importance=100 → 照旧回落标记推断（疑似闪退）', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 100, description: 'something else'),
        ],
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.worthReporting, isTrue);
    });

    // BUG-4370（反馈 HqhXJvwgq3）：OnePlus（ColorOS）在最近任务里划掉 app，OPlus 框架以
    // OTHER +「[UNKNOWN] stop app.fushi.reader due to o-stop(40)」停掉进程；死时界面还在最上层
    // （importance=100）、标记停在 inactive。旧实现 OTHER 只认 AOSP 权限描述 → null → 回落
    // 标记推断「停在前台时没了，疑似闪退」→ 弹闪退报告。
    test(
      'OTHER + o-stop + importance=100 + 标记停在 inactive → 厂商停止，不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'inactive',
          reasons: <Map<String, Object?>>[
            record(
              pid: 19104,
              importance: 100,
              description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
            ),
            // 同一时刻被一并结束的 WebView 沙箱子进程，不影响判定。
            <String, Object?>{
              'reason': 'OTHER',
              'status': 0,
              'description': '[ISOLATED NOT NEEDED] isolated not needed',
              'importance': 300,
              'timestamp': 5010,
              'processName':
                  'com.google.android.webview:sandboxed_process0:org.chromium.content.app.SandboxedProcessService0:0',
              'pid': 19300,
            },
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.vendorStopped);
        expect(v.worthReporting, isFalse);
        expect(v.summary, contains('o-stop(40)'));
      },
    );

    test('OTHER + o-stop + importance=400 → 厂商停止，不弹闪退报告', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'paused',
        reasons: <Map<String, Object?>>[
          record(
            pid: 19104,
            importance: 400,
            description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
          ),
        ],
      );
      expect(v!.kind, PreviousExitKind.vendorStopped);
      expect(v.worthReporting, isFalse);
    });

    // BUG-4964（反馈 5wMNgObn0U）：三星 SM-S9180 启动约 2.7 s 后，系统 / 安全组件按 uid 把
    // Fushi 当恶意软件杀掉：同一 pid 的 ApplicationExitInfo 是 OTHER importance=100
    // +「[KILL UID] malware」。旧实现 OTHER 只认 appop 变更 / 厂商停应用 → null → 回落标记
    // 推断「停在前台时没了，疑似闪退」→ 弹闪退报告。
    test(
      'OTHER +「[KILL UID] malware」+ importance=100 + 标记停在 resumed → 安全组件结束，不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'resumed',
          reasons: <Map<String, Object?>>[
            record(
              pid: 19104,
              importance: 100,
              description: '[KILL UID] malware',
            ),
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.securityKilled);
        expect(v.worthReporting, isFalse);
        expect(v.summary, contains('[KILL UID] malware'));
      },
    );

    test('「[KILL UID] malware」不压过真崩溃：同一启动另有 CRASH 记录时照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(
            pid: 19104,
            importance: 100,
            description: '[KILL UID] malware',
          ),
          record(pid: 19104, importance: 100, reason: 'CRASH'),
        ],
      );
      expect(v!.kind, PreviousExitKind.crash);
      expect(v.worthReporting, isTrue);
    });

    test('o-stop 不压过真崩溃：同一启动另有 CRASH 记录时照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(
            pid: 19104,
            importance: 100,
            description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
          ),
          record(pid: 18800, importance: 100, reason: 'CRASH', timestamp: 4500),
        ],
      );
      expect(v!.kind, PreviousExitKind.crash);
      expect(v.worthReporting, isTrue);
    });

    // BUG-4757（反馈 Z9FwhY9377）：小米 Android 13 熄屏后，MIUI 耗电检查以 OTHER +
    // 「ScreenOffCPUCheckKill over … used … threshold …」杀进程（importance=125 前台服务）。
    // 旧 androidExitKind 只认 OPlus o-stop → null → 回落标记推断；标记停在 inactive /
    // launching（无界面引擎收不到生命周期）时就判成「停在前台时没了，疑似闪退」。
    const String screenOffCpuKill =
        'ScreenOffCPUCheckKill over +25m0s475ms used +45m1s910ms '
        '(180.07031%) threshold 6.0';

    test(
      'OTHER + MIUI ScreenOffCPUCheckKill + importance=125 + 标记停在 inactive → 厂商停止，不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'inactive',
          reasons: <Map<String, Object?>>[
            record(pid: 19104, importance: 125, description: screenOffCpuKill),
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.vendorStopped);
        expect(v.worthReporting, isFalse);
        expect(v.summary, contains('ScreenOffCPUCheckKill'));
      },
    );

    test(
      'OTHER + MIUI ScreenOffCPUCheckKill + 标记停在 paused → 厂商停止（不是「多半是系统回收」）',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'paused',
          reasons: <Map<String, Object?>>[
            record(pid: 19104, importance: 125, description: screenOffCpuKill),
          ],
        );
        expect(v!.kind, PreviousExitKind.vendorStopped);
        expect(v.worthReporting, isFalse);
      },
    );

    test('MIUI ScreenOffCPUCheckKill 记录走 log（耗电问题不藏进诊断段），o-stop 不走', () {
      final List<ExitReportEntry> entries = formatAndroidExitReports(
        <Object?, Object?>{
          'reasons': <Map<String, Object?>>[
            record(pid: 19104, importance: 125, description: screenOffCpuKill),
            record(
              pid: 18800,
              importance: 100,
              description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
            ),
          ],
        },
      );
      expect(entries, hasLength(2));
      expect(entries[0].kind, PreviousExitKind.vendorStopped);
      expect(entries[0].severe, isTrue);
      expect(entries[1].kind, PreviousExitKind.vendorStopped);
      expect(entries[1].severe, isFalse);
    });

    test('ScreenOffCPUCheckKill 不压过真崩溃：同一启动另有 CRASH 记录时照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, description: screenOffCpuKill),
          record(pid: 18800, importance: 100, reason: 'CRASH', timestamp: 4500),
        ],
      );
      expect(v!.kind, PreviousExitKind.crash);
      expect(v.worthReporting, isTrue);
    });

    // 反馈 lN8b_hBgKD（小米 HyperOS，SDK 36）：用户在最近任务里划掉 app，MIUI / HyperOS
    // 框架以 OTHER +「SwipeUpClean」结束进程；死时在跑前台服务（importance=125）。旧实现
    // OTHER 不认这段描述 → null → 回落标记推断，界面还在前台时报「停在前台时没了，疑似闪退」。
    for (final String lifecycle in <String>['resumed', 'inactive', 'paused']) {
      for (final String description in <String>[
        'SwipeUpClean',
        '[UNKNOWN] SwipeUpClean',
      ]) {
        test(
          'OTHER +「$description」+ importance=125 + 标记停在 $lifecycle → 厂商停止，不弹闪退报告',
          () async {
            final PreviousExitVerdict? v = await verdictFor(
              lifecycle: lifecycle,
              reasons: <Map<String, Object?>>[
                record(pid: 19104, importance: 125, description: description),
              ],
            );
            expect(v, isNotNull);
            expect(v!.kind, PreviousExitKind.vendorStopped);
            expect(v.worthReporting, isFalse);
            expect(v.summary, contains('SwipeUpClean'));
          },
        );
      }
    }

    // 反馈 PojVLNyNtZ（Xiaomi 22041219G，SDK 34）：MIUI / HyperOS 一键清理以 OTHER +
    //「OneKeyClean」结束进程；死时在跑前台服务（importance=125）。旧实现 OTHER 不认这段描述
    // → null → 回落标记推断，报「停在前台时没了，疑似闪退」。
    for (final String lifecycle in <String>['resumed', 'inactive', 'paused']) {
      for (final String description in <String>[
        'OneKeyClean',
        '[UNKNOWN] OneKeyClean',
      ]) {
        test(
          'OTHER +「$description」+ importance=125 + 标记停在 $lifecycle → 厂商停止，不弹闪退报告',
          () async {
            final PreviousExitVerdict? v = await verdictFor(
              lifecycle: lifecycle,
              reasons: <Map<String, Object?>>[
                record(pid: 23415, importance: 125, description: description),
              ],
            );
            expect(v, isNotNull);
            expect(v!.kind, PreviousExitKind.vendorStopped);
            expect(v.worthReporting, isFalse);
            expect(v.summary, contains('OneKeyClean'));
          },
        );
      }
    }

    test('OneKeyClean 不压过真崩溃：同一启动另有 CRASH 记录时照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 23415, importance: 125, description: 'OneKeyClean'),
          record(pid: 18800, importance: 100, reason: 'CRASH', timestamp: 4500),
        ],
      );
      expect(v!.kind, PreviousExitKind.crash);
      expect(v.worthReporting, isTrue);
    });

    test('SwipeUpClean 不压过真崩溃：同一启动另有 CRASH 记录时照样上报', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'resumed',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 125, description: 'SwipeUpClean'),
          record(pid: 18800, importance: 100, reason: 'CRASH', timestamp: 4500),
        ],
      );
      expect(v!.kind, PreviousExitKind.crash);
      expect(v.worthReporting, isTrue);
    });

    // BUG-4491（反馈 w_dTs9eQ45）：华为 EMUI / HarmonyOS 改「所有文件访问权限」后被 killUid，
    // ApplicationExitInfo 记成 OTHER +「MANAGE_EXTERNAL_STORAGE changed.」，没有 AOSP 的
    // `[KILL UID]` 子原因前缀。旧正则要求前缀 → null → 回落标记推断「停在前台时没了」。
    test(
      'OTHER +「MANAGE_EXTERNAL_STORAGE changed.」（无 [KILL UID] 前缀）→ 权限变更，不弹闪退报告',
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'resumed',
          reasons: <Map<String, Object?>>[
            record(
              pid: 19104,
              importance: 100,
              description: 'MANAGE_EXTERNAL_STORAGE changed.',
            ),
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.permissionChanged);
        expect(v.worthReporting, isFalse);
      },
    );

    // BUG-4490（反馈 rInNABPqPl）：小米 Android 13 缓存进程（importance=400）被冻结时广播
    // 投递失败，系统想让进程自己崩、scheduleCrash 也投不进去，只好以 REASON_CRASH +
    // 「scheduleCrash for 'can't deliver broadcast' failed」结束进程——应用里没崩。旧实现
    // CRASH 一律算崩溃 → 下次启动报「崩溃 x3」。同一启动另有 installPackageLI 的用户强停。
    test(
      "CRASH +「scheduleCrash for 'can't deliver broadcast' failed」→ 不算崩溃，不弹闪退报告",
      () async {
        final PreviousExitVerdict? v = await verdictFor(
          lifecycle: 'resumed',
          reasons: <Map<String, Object?>>[
            record(
              pid: 19104,
              importance: 100,
              reason: 'USER_REQUESTED',
              description: 'stop app.fushi.reader due to installPackageLI',
            ),
            for (final int pid in <int>[18800, 18700, 18600])
              record(
                pid: pid,
                importance: 400,
                reason: 'CRASH',
                timestamp: 4000 - pid ~/ 100,
                description:
                    "scheduleCrash for 'can't deliver broadcast' failed",
              ),
          ],
        );
        expect(v, isNotNull);
        expect(v!.kind, PreviousExitKind.userStopped);
        expect(v.worthReporting, isFalse);
        // 证据照样留在摘要里。
        expect(v.summary, contains("can't deliver broadcast"));
      },
    );

    test('CRASH + scheduleCrash 失败 + 标记停在 paused → 交给标记，按后台回收', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'paused',
        reasons: <Map<String, Object?>>[
          record(
            pid: 19104,
            importance: 400,
            reason: 'CRASH',
            description: "scheduleCrash for 'can't deliver broadcast' failed",
          ),
        ],
      );
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.worthReporting, isFalse);
    });

    test('androidExitKind：CRASH 只在描述是锚定的「scheduleCrash for … failed」时不算崩溃', () {
      expect(
        androidExitKind(
          'CRASH',
          description: "scheduleCrash for 'can't deliver broadcast' failed",
        ),
        isNull,
      );
      expect(
        androidExitKind(
          'CRASH',
          description: "[UNKNOWN] scheduleCrash for 'bad notification' failed",
        ),
        isNull,
      );
      // 应用自己抛出的 Java 异常（包括系统让它崩的 CannotDeliverBroadcastException）照旧算崩溃。
      expect(androidExitKind('CRASH'), PreviousExitKind.crash);
      expect(
        androidExitKind('CRASH', description: "can't deliver broadcast"),
        PreviousExitKind.crash,
      );
      expect(
        androidExitKind(
          'CRASH',
          description:
              "java.lang.IllegalStateException: scheduleCrash for 'x' failed",
        ),
        PreviousExitKind.crash,
      );
      // 只有 CRASH 看这段描述：原生崩溃不改判。
      expect(
        androidExitKind(
          'CRASH_NATIVE',
          description: "scheduleCrash for 'can't deliver broadcast' failed",
        ),
        PreviousExitKind.nativeCrash,
      );
    });

    test('androidExitKind / androidExitSevere：安全组件「malware」整串锚定、只看 OTHER', () {
      for (final String d in <String>[
        '[KILL UID] malware',
        'malware',
        '  [KILL UID] malware  ',
      ]) {
        expect(
          androidExitKind('OTHER', description: d),
          PreviousExitKind.securityKilled,
          reason: d,
        );
        expect(androidExitSevere('OTHER', description: d), isTrue, reason: d);
      }
      for (final String d in <String>[
        '[KILL UID] Malware',
        '[KILL UID] malware detected in plugin',
        'not malware',
        '[KILL UID] malwareX',
      ]) {
        expect(androidExitKind('OTHER', description: d), isNull, reason: d);
        expect(androidExitSevere('OTHER', description: d), isFalse, reason: d);
      }
      // 只有 OTHER 看这段描述：崩溃原因码不改判。
      expect(
        androidExitKind('CRASH', description: '[KILL UID] malware'),
        PreviousExitKind.crash,
      );
    });

    test(
      'androidExitKind / androidExitSevere：MIUI ScreenOffCPUCheckKill 只认开头锚定的标记词',
      () {
        for (final String d in <String>[
          'ScreenOffCPUCheckKill over +25m0s475ms used +45m1s910ms (180.07031%) threshold 6.0',
          '[UNKNOWN] ScreenOffCPUCheckKill over +5m used +1m (20.0%) threshold 6.0',
          'ScreenOffCPUCheckKill',
        ]) {
          expect(
            androidExitKind('OTHER', description: d),
            PreviousExitKind.vendorStopped,
            reason: d,
          );
          expect(androidExitSevere('OTHER', description: d), isTrue, reason: d);
        }
        for (final String d in <String>[
          'crash: ScreenOffCPUCheckKill over +5m',
          'ScreenOffCPUCheckKillX over +5m',
          'screenoffcpucheckkill over +5m',
        ]) {
          expect(androidExitKind('OTHER', description: d), isNull, reason: d);
          expect(
            androidExitSevere('OTHER', description: d),
            isFalse,
            reason: d,
          );
        }
        // 只有 OTHER 看描述：真崩溃带这段文字照旧是崩溃；SIGNALED 照旧交给会话标记。
        const String d = 'ScreenOffCPUCheckKill over +5m used +1m';
        expect(
          androidExitKind('CRASH', description: d),
          PreviousExitKind.crash,
        );
        expect(androidExitKind('SIGNALED', description: d), isNull);
        expect(androidExitSevere('USER_REQUESTED', description: d), isFalse);
        expect(androidExitSevere('CRASH'), isTrue);
        expect(androidExitSevere('OTHER'), isFalse);
      },
    );

    test(
      'androidExitKind：OTHER 只认锚定的 OPlus「stop <包名> due to o-stop(<码>)」形态',
      () {
        expect(
          androidExitKind(
            'OTHER',
            description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
          ),
          PreviousExitKind.vendorStopped,
        );
        expect(
          androidExitKind(
            'OTHER',
            description: 'stop app.fushi.reader due to o-stop(12)',
          ),
          PreviousExitKind.vendorStopped,
        );
        // 前后缀不锚定 / 不是 o-stop 的厂商文本不认。
        expect(
          androidExitKind(
            'OTHER',
            description: 'crash: stop app.fushi.reader due to o-stop(40)',
          ),
          isNull,
        );
        expect(
          androidExitKind(
            'OTHER',
            description: '[UNKNOWN] stop app.fushi.reader due to o-stop',
          ),
          isNull,
        );
        // 只有 OTHER 看描述：真崩溃 / ANR 带这段文字也不改判。
        expect(
          androidExitKind(
            'CRASH',
            description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
          ),
          PreviousExitKind.crash,
        );
        expect(
          androidExitKind(
            'SIGNALED',
            description: '[UNKNOWN] stop app.fushi.reader due to o-stop(40)',
          ),
          isNull,
        );
        expect(
          PreviousExitKind.vendorStopped.worthReporting(foreground: true),
          isFalse,
        );
      },
    );

    test('androidExitKind：OTHER 只认锚定的 MIUI / HyperOS「OneKeyClean」形态', () {
      expect(
        androidExitKind('OTHER', description: 'OneKeyClean'),
        PreviousExitKind.vendorStopped,
      );
      expect(
        androidExitKind('OTHER', description: ' [UNKNOWN] OneKeyClean '),
        PreviousExitKind.vendorStopped,
      );
      for (final String description in <String>[
        'OneKeyCleanX',
        'crash after OneKeyClean',
        'onekeyclean',
        '[unknown] OneKeyClean',
      ]) {
        expect(
          androidExitKind('OTHER', description: description),
          isNull,
          reason: description,
        );
      }
      expect(
        androidExitKind('CRASH', description: 'OneKeyClean'),
        PreviousExitKind.crash,
      );
      expect(androidExitKind('SIGNALED', description: 'OneKeyClean'), isNull);
    });

    test('androidExitKind：OTHER 只认锚定的 MIUI / HyperOS「SwipeUpClean」形态', () {
      expect(
        androidExitKind('OTHER', description: 'SwipeUpClean'),
        PreviousExitKind.vendorStopped,
      );
      expect(
        androidExitKind('OTHER', description: ' [UNKNOWN] SwipeUpClean '),
        PreviousExitKind.vendorStopped,
      );
      // 前后缀不锚定 / 大小写不同 / 别的清理名不认。
      for (final String description in <String>[
        'SwipeUpCleanX',
        'crash after SwipeUpClean',
        'swipeupclean',
        '[unknown] SwipeUpClean',
        'SwipeUpOneKeyClean',
      ]) {
        expect(
          androidExitKind('OTHER', description: description),
          isNull,
          reason: description,
        );
      }
      // 只有 OTHER 看描述：真崩溃 / 不说明问题的原因码带这段文字也不改判。
      expect(
        androidExitKind('CRASH', description: 'SwipeUpClean'),
        PreviousExitKind.crash,
      );
      expect(androidExitKind('SIGNALED', description: 'SwipeUpClean'), isNull);
    });

    test('androidExitKind：OTHER 只认锚定的 AOSP「[KILL UID] <OP> changed」形态', () {
      expect(
        androidExitKind('PERMISSION_CHANGE'),
        PreviousExitKind.permissionChanged,
      );
      expect(
        androidExitKind(
          'OTHER',
          description: '[KILL UID] MANAGE_EXTERNAL_STORAGE changed.',
        ),
        PreviousExitKind.permissionChanged,
      );
      expect(
        androidExitKind(
          'OTHER',
          description: '[KILL UID] SYSTEM_ALERT_WINDOW changed',
        ),
        PreviousExitKind.permissionChanged,
      );
      // 华为 EMUI / HarmonyOS 不加 `[KILL UID]` 子原因前缀（BUG-4491）。
      expect(
        androidExitKind(
          'OTHER',
          description: 'MANAGE_EXTERNAL_STORAGE changed.',
        ),
        PreviousExitKind.permissionChanged,
      );
      expect(
        androidExitKind('OTHER', description: 'settings changed.'),
        isNull,
      );
      expect(androidExitKind('OTHER'), isNull);
      expect(androidExitKind('OTHER', description: 'OneKey Clean'), isNull);
      // 前后缀不锚定的变体不认（避免厂商文本里夹着这段被误判）。
      expect(
        androidExitKind(
          'OTHER',
          description: 'vendor: [KILL UID] MANAGE_EXTERNAL_STORAGE changed.',
        ),
        isNull,
      );
      expect(
        androidExitKind('OTHER', description: '[KILL UID] user cleanup'),
        isNull,
      );
      // BUG-5183（反馈 4u4HnlOcv2）：OnePlus ColorOS 15 改应用权限时记的整串描述。
      expect(
        androidExitKind(
          'OTHER',
          description: '[KILL UID] Permission related app op changed',
        ),
        PreviousExitKind.permissionChanged,
      );
      // 只认这一整串，`[KILL UID]` 下的其它原因 / 大小写变体 / 夹带前后缀都不吞。
      for (final String d in <String>[
        '[KILL UID] permission related app op changed',
        '[KILL UID] Permission related app op changed by malware',
        'x [KILL UID] Permission related app op changed',
        '[KILL UID] Other related app op changed',
      ]) {
        expect(androidExitKind('OTHER', description: d), isNull, reason: d);
      }
      expect(
        androidExitKind('OTHER', description: '[KILL UID] malware'),
        PreviousExitKind.securityKilled,
      );
      // 只有 OTHER 看描述：别的原因码带这段文字也不改判。
      expect(
        androidExitKind(
          'SIGNALED',
          description: '[KILL UID] MANAGE_EXTERNAL_STORAGE changed.',
        ),
        isNull,
      );
      expect(
        PreviousExitKind.permissionChanged.worthReporting(foreground: true),
        isFalse,
      );
    });

    test('androidDiedInForeground：两头是硬事实，101–125 看会话标记，对不上标记按前台', () {
      expect(
        androidDiedInForeground(100, sessionSaysForeground: false),
        isTrue,
      );
      expect(
        androidDiedInForeground(400, sessionSaysForeground: true),
        isFalse,
      );
      expect(
        androidDiedInForeground(125, sessionSaysForeground: false),
        isFalse,
      );
      expect(androidDiedInForeground(125, sessionSaysForeground: true), isTrue);
      expect(androidDiedInForeground(125, sessionSaysForeground: null), isTrue);
      expect(
        androidDiedInForeground(null, sessionSaysForeground: false),
        isFalse,
      );
      expect(
        androidDiedInForeground(null, sessionSaysForeground: null),
        isTrue,
      );
      // 原生界面可见性证据压过标记；两头的硬事实不受它影响。
      expect(
        androidDiedInForeground(
          125,
          sessionSaysForeground: true,
          uiVisible: false,
        ),
        isFalse,
      );
      expect(
        androidDiedInForeground(
          125,
          sessionSaysForeground: null,
          uiVisible: false,
        ),
        isFalse,
      );
      expect(
        androidDiedInForeground(
          125,
          sessionSaysForeground: false,
          uiVisible: true,
        ),
        isTrue,
      );
      expect(
        androidDiedInForeground(
          100,
          sessionSaysForeground: null,
          uiVisible: false,
        ),
        isTrue,
      );
      expect(
        androidDiedInForeground(
          400,
          sessionSaysForeground: null,
          uiVisible: true,
        ),
        isFalse,
      );
    });

    test('后台时原生崩溃照样上报（平台崩溃原因优先）', () async {
      final PreviousExitVerdict? v = await verdictFor(
        lifecycle: 'inactive',
        reasons: <Map<String, Object?>>[
          record(pid: 19104, importance: 400, reason: 'CRASH_NATIVE'),
        ],
      );
      expect(v!.kind, PreviousExitKind.nativeCrash);
      expect(v.worthReporting, isTrue);
    });
  });

  // BUG-4072：无界面拉起的引擎（Android audio_service 被系统媒体续播 / 媒体键拉起、
  // iOS 后台拉起）跑完整 main()，却收不到任何前台生命周期。标记若停在 `launching`
  // （算前台），进程之后在后台被回收就成了「启动即闪退」（0B-NDKFxfS / SGge0zu1FY /
  // ajMNnjGlhY / bZbeHh8l36 / RgaeV2JF62 / d3SS3FJIOH / vHHHx7AvCY）。原生如实回答
  // 「这次有没有界面」，标记记 headless，判定不算前台。
  group('无界面启动：会话标记记 headless，不算前台闪退（BUG-4072）', () {
    const MethodChannel launch = MethodChannel('test/launch_presence');
    const MethodChannel exits = MethodChannel('test/process_exit_headless');

    void answerLaunch({required bool hasUi}) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(launch, (MethodCall call) async {
            expect(call.method, kLaunchPresenceQueryMethod);
            return <String, Object?>{
              kLaunchPresenceHasUiKey: hasUi,
              kLaunchPresenceDetailKey: hasUi
                  ? 'activity=MainActivity importance=100'
                  : 'activity=none importance=125',
            };
          });
    }

    /// Android 退出记录通道：null = 这个引擎上没注册（无界面引擎的真实情况）。
    void answerExits(List<Map<String, Object?>>? reasons) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            exits,
            reasons == null
                ? null
                : (MethodCall call) async => <String, Object?>{
                    'sdk': 34,
                    'reasons': reasons,
                  },
          );
    }

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(launch, null)
        ..setMockMethodCallHandler(exits, null);
    });

    Future<List<ExitReportEntry>> launchProcess({
      required int nowMs,
      bool android = true,
    }) => PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: '3.3.0-debug.23025',
      isAndroid: android,
      isWindows: false,
      isMacOS: false,
      isIOS: !android,
      androidChannel: exits,
      launchChannel: launch,
      nowMs: nowMs,
    );

    PreviousSession readMarker() => PreviousSession.tryParse(
      File('${tmp.path}/session_marker.json').readAsStringSync(),
    )!;

    test('标记状态机：hasUi=false 记 headless；不知道 / 有界面记 launching', () {
      final File f = File('${tmp.path}/session_marker.json');
      SessionMarker(f, pid: 1, version: 'v').start(
        nowMs: 1,
        launch: const LaunchPresence(hasUi: false, detail: 'activity=none'),
      );
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);
      expect(readMarker().launchDetail, 'activity=none');
      expect(readMarker().diedInForeground, isFalse);

      SessionMarker(f, pid: 2, version: 'v').start(nowMs: 2);
      expect(readMarker().lifecycle, 'launching');
      expect(readMarker().diedInForeground, isTrue);

      SessionMarker(
        f,
        pid: 3,
        version: 'v',
      ).start(nowMs: 3, launch: const LaunchPresence(hasUi: true, detail: ''));
      expect(readMarker().lifecycle, 'launching');
      expect(readMarker().launchDetail, isNull);
    });

    test('Android 无界面会话没退出记录、后台没了 → 后台回收，不弹闪退报告', () async {
      answerLaunch(hasUi: false);
      answerExits(null);
      await launchProcess(nowMs: 1000);
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);

      // 下一次进程（用户点开 app，有界面）判定上一个无界面会话。
      answerLaunch(hasUi: true);
      final PreviousExitVerdict? v = classifyPreviousExit(
        await launchProcess(nowMs: 9000),
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
      expect(v, isNotNull);
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.foreground, isFalse);
      expect(v.worthReporting, isFalse);
      expect(v.duringStartup, isTrue, reason: '无界面会话从没走到首页，事实照记');
      expect(v.summary, contains('lastLifecycle=headless'));
      expect(v.summary, contains('launch={activity=none importance=125}'));
      expect(v.summary, contains('无界面启动、从没上过屏时没了'));
      expect(readMarker().lifecycle, 'launching');
    });

    test('无界面启动后界面接上来（收到 resumed）→ 升级为前台，照常判疑似闪退', () async {
      answerExits(null);
      final SessionMarker marker =
          SessionMarker(
            File('${tmp.path}/session_marker.json'),
            pid: 4242,
            version: '3.3.0-debug.23025',
          )..start(
            nowMs: 1000,
            launch: const LaunchPresence(hasUi: false, detail: 'activity=none'),
          );
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);
      // audio_service 的缓存引擎被 MainActivity 接管：生命周期开始到达。
      marker.recordLifecycle('resumed', nowMs: 2000);
      expect(readMarker().lifecycle, 'resumed');
      marker.recordInitialised();

      answerLaunch(hasUi: true);
      final PreviousExitVerdict? v = classifyPreviousExit(
        await launchProcess(nowMs: 9000),
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
      expect(v!.kind, PreviousExitKind.unexpected);
      expect(v.worthReporting, isTrue);
    });

    test('UeCVNnw7Jx：无界面会话本身降级，但同机前台服务期间的真实 LMK kill 照样上报', () async {
      File('${tmp.path}/session_marker.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pid': 31262,
          'startedAt': 1000,
          'version': '3.3.0-debug.23025',
          'lifecycle': kSessionLifecycleHeadless,
          'lifecycleAt': 1000,
          'clean': false,
          'initialised': false,
        }),
      );
      answerLaunch(hasUi: true);
      answerExits(<Map<String, Object?>>[
        <String, Object?>{
          'reason': 'LOW_MEMORY',
          'status': 0,
          'importance': 400,
          'timestamp': 5000,
          'processName': 'app.fushi.reader',
          'pid': 31262,
        },
        <String, Object?>{
          'reason': 'LOW_MEMORY',
          'status': 0,
          'importance': 125,
          'timestamp': 6000,
          'processName': 'app.fushi.reader',
          'pid': 26422,
        },
      ]);
      final PreviousExitVerdict? v = classifyPreviousExit(
        await launchProcess(nowMs: 9000),
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
      expect(v!.kind, PreviousExitKind.memoryKill);
      expect(v.foreground, isTrue, reason: 'pid 26422 importance=125 是前台服务');
      expect(v.worthReporting, isTrue);
    });

    test('iOS 后台拉起同样记 headless，后台没了不算闪退', () async {
      answerLaunch(hasUi: false);
      await launchProcess(nowMs: 1000, android: false);
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);

      answerLaunch(hasUi: true);
      final PreviousExitVerdict? v = classifyPreviousExit(
        await launchProcess(nowMs: 9000, android: false),
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.worthReporting, isFalse);
    });

    // BUG-4265（反馈 1jhwtJQIZq）：iOS 后台拉起时引擎的初始生命周期就是 inactive。
    // foldIntoErrorLog 挂观察者时补记当前生命周期，旧实现把 headless 覆盖成 inactive
    // （算前台），进程之后在后台被回收就判成「启动即闪退」。走真实的折入 + 观察者路径。
    test('iOS 后台拉起：补记的初始 inactive / 后续 hidden、paused 不覆盖 headless', () async {
      final TestWidgetsFlutterBinding binding =
          TestWidgetsFlutterBinding.instance;
      addTearDown(
        () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      answerLaunch(hasUi: false);
      await ErrorLogService.instance.init(directoryOverride: tmp);
      await PreviousExitLog.foldIntoErrorLog(
        collector: (Directory appDir) =>
            launchProcess(nowMs: 1000, android: false),
      );
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);
      expect(readMarker().diedInForeground, isFalse);

      answerLaunch(hasUi: true);
      final PreviousExitVerdict? v = classifyPreviousExit(
        await launchProcess(nowMs: 9000, android: false),
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
      expect(v!.kind, PreviousExitKind.backgroundReclaim);
      expect(v.worthReporting, isFalse);
      expect(v.summary, contains('lastLifecycle=headless'));
      await ErrorLogService.instance.flush();
    });

    test('headless 标记：只有 resumed 升级，detached 照常标 clean', () {
      final File f = File('${tmp.path}/session_marker.json');
      final SessionMarker m = SessionMarker(f, pid: 5, version: 'v')
        ..start(
          nowMs: 1,
          launch: const LaunchPresence(hasUi: false, detail: ''),
        );
      m.recordLifecycle('inactive', nowMs: 2);
      expect(readMarker().lifecycle, kSessionLifecycleHeadless);
      expect(readMarker().lifecycleAt, 1);
      m.recordLifecycle('detached', nowMs: 3);
      expect(readMarker().clean, isTrue);

      final SessionMarker up = SessionMarker(f, pid: 6, version: 'v')
        ..start(
          nowMs: 10,
          launch: const LaunchPresence(hasUi: false, detail: ''),
        );
      up.recordLifecycle('resumed', nowMs: 11);
      up.recordLifecycle('inactive', nowMs: 12);
      expect(readMarker().lifecycle, 'inactive', reason: '上过屏后照常记录');
      expect(readMarker().diedInForeground, isTrue);
    });

    test('桌面不问原生（没有无界面启动），通道不存在时按旧逻辑记 launching', () async {
      int asked = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(launch, (MethodCall call) async {
            asked++;
            return <String, Object?>{kLaunchPresenceHasUiKey: false};
          });
      await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: 'v',
        isAndroid: false,
        isWindows: false,
        isMacOS: false,
        isIOS: false,
        launchChannel: launch,
        nowMs: 1,
      );
      expect(asked, 0);
      expect(readMarker().lifecycle, 'launching');

      // 移动端但这个引擎上没注册通道（MissingPluginException）→ 不知道 → launching。
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(launch, null);
      answerExits(null);
      await launchProcess(nowMs: 2);
      expect(readMarker().lifecycle, 'launching');
    });

    // 方案 C：无界面引擎停在精简入口（lib/src/startup/headless_launch_gate.dart），会话标记
    // 要等界面接上来才 start。上一个有界面会话的标记在这期间原样保留，交给真正有界面的那次
    // 启动判定——不会被无界面引擎消费掉、也不会被它的 `headless` 初值覆写。
    test('方案 C：精简入口等界面期间不读不写上一个会话的标记，界面接上后照常判定', () async {
      final String previousMarker = jsonEncode(<String, Object?>{
        'pid': 777,
        'startedAt': 1000,
        'version': '3.3.0-debug.23025',
        'lifecycle': 'resumed',
        'lifecycleAt': 1500,
        'clean': false,
        'initialised': true,
      });
      final File f = File('${tmp.path}/session_marker.json')
        ..writeAsStringSync(previousMarker);
      final TestWidgetsFlutterBinding binding =
          TestWidgetsFlutterBinding.instance;
      addTearDown(
        () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      answerLaunch(hasUi: false);
      answerExits(null);

      bool fullStartupBegan = false;
      final Future<List<ExitReportEntry>> startup =
          holdHeadlessLaunchUntilUi(
            binding: binding,
            mobile: true,
            channel: launch,
          ).then((HeadlessLaunchOutcome o) {
            expect(o.deferred, isTrue);
            fullStartupBegan = true;
            return launchProcess(nowMs: 9000);
          });
      await pumpEventQueue();
      expect(fullStartupBegan, isFalse);
      expect(
        f.readAsStringSync(),
        previousMarker,
        reason: '无界面引擎不许消费 / 覆写上一个会话的标记',
      );

      // 用户点开 app：Activity 接管这个缓存引擎，resumed 到达，完整初始化开始。
      answerLaunch(hasUi: true);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final PreviousExitVerdict? v = classifyPreviousExit(
        await startup,
        version: '3.3.0-debug.23025',
        nowMs: 9000,
      );
      expect(fullStartupBegan, isTrue);
      expect(v, isNotNull);
      expect(v!.kind, PreviousExitKind.unexpected, reason: '上一个有界面会话照常判定');
      expect(v.summary, contains('pid=777'));
      expect(v.summary, contains('lastLifecycle=resumed'));
      expect(readMarker().pid, isNot(777));
      expect(readMarker().lifecycle, 'launching', reason: '标记初值按有界面记');
    });
  });

  test('Windows：读出崩溃摘要行并清空文件', () async {
    final Directory dumps = Directory('${tmp.path}\\Fushi\\crashdumps')
      ..createSync(recursive: true);
    final File summary = File('${dumps.path}\\crash_summary.log')
      ..writeAsStringSync(
        'time=2026-10-27 10:00:00 code=0xc0000005 at=flutter_windows.dll+0x1a2b '
        r'av=read@0x0 thread=42 frames=flutter_windows.dll+0x1a2b,C:\Users\bob\x.dll+0x10 '
        'dump=hibiki-1-2.dmp\r\n',
      );
    final List<ExitReportEntry> entries = await PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: 'v',
      isAndroid: false,
      isWindows: true,
      isMacOS: false,
      isIOS: false,
      localAppData: tmp.path,
      windowsEventQuery: (String _) async => null,
    );
    final ExitReportEntry crash = entries.firstWhere(
      (ExitReportEntry e) => e.source == kWindowsCrashSummarySource,
    );
    expect(crash.severe, isTrue);
    expect(crash.text, contains('code=0xc0000005'));
    expect(crash.text, contains('flutter_windows.dll+0x1a2b'));
    expect(crash.text, contains(r'C:\Users\<user>\x.dll'));
    expect(summary.readAsStringSync(), isEmpty);
  });

  test('Windows：别的构建的崩溃行不算到自己头上，留给那份构建认领', () async {
    final Directory dumps = Directory('${tmp.path}\\Fushi\\crashdumps')
      ..createSync(recursive: true);
    const String dev =
        r'time=2026-12-22 14:25:34 code=0xc0000005 at=ucrtbase.dll+0x1 '
        r'dump=hibiki-3360-9.dmp pid=3360 exe=D:\my wt\Debug\fushi.exe';
    const String own =
        'time=2026-12-22 15:00:00 code=0xe06d7363 at=KERNELBASE.dll+0x2 '
        r'dump=<not written> pid=77 exe=D:\Fushi\fushi.exe';
    final File summary = File('${dumps.path}\\crash_summary.log')
      ..writeAsStringSync('$dev\r\n$own\r\n');
    Future<List<String>> crashesOf(String exe) async =>
        (await PreviousExitLog.collect(
              diagnosticsDir: tmp,
              version: 'v',
              isAndroid: false,
              isWindows: true,
              isMacOS: false,
              isIOS: false,
              localAppData: tmp.path,
              windowsEventQuery: (String _) async => null,
              windowsExePath: exe,
            ))
            .where(
              (ExitReportEntry e) => e.source == kWindowsCrashSummarySource,
            )
            .map((ExitReportEntry e) => e.text)
            .toList();

    final List<String> installed = await crashesOf(r'd:\fushi\FUSHI.exe');
    expect(installed, hasLength(1));
    expect(installed.single, contains('pid=77'));
    expect(installed.single, isNot(contains('exe=')), reason: '路径不进报告');
    expect(summary.readAsStringSync(), '$dev\r\n');

    final List<String> debug = await crashesOf(r'D:\my wt\Debug\fushi.exe');
    expect(debug.single, contains('pid=3360'));
    expect(summary.readAsStringSync(), isEmpty);
  });

  group('Windows：几份程序共用诊断目录时各认各的（BUG-6905）', () {
    useWindowsOpenFileSemantics(prefix: 'session_marker');

    const String installed = r'D:\Fushi\fushi.exe';
    const String dev = r'D:\my wt\Debug\fushi.exe';

    File marker(String exe) =>
        File('${tmp.path}/${windowsSessionMarkerFileName(exe)}');

    Future<void> seedSession(
      File file, {
      required int pid,
      int startedAt = 1000,
      bool clean = false,
    }) async {
      final SessionMarker m = SessionMarker(file, pid: pid, version: 'unknown')
        ..start(nowMs: startedAt)
        ..recordInitialised()
        ..recordLifecycle('resumed', nowMs: startedAt + 1);
      if (clean) m.markCleanExit(nowMs: startedAt + 2);
      // 死掉的进程不持有句柄（开着时 Windows 上改不了名）。
      await HeldMarkerFile.closeAllForTesting();
    }

    File sessionEndIn(String root) {
      final Directory dir = Directory(root)..createSync(recursive: true);
      return File('${dir.path}\\session_end.log');
    }

    File sessionEnd() => sessionEndIn('${tmp.path}\\Fushi\\crashdumps');

    Future<List<ExitReportEntry>> launch(
      String exe, {
      String? errorEvents,
      String? testRoot,
    }) => PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: 'unknown',
      isAndroid: false,
      isWindows: true,
      isMacOS: false,
      isIOS: false,
      localAppData: tmp.path,
      testRoot: testRoot,
      windowsEventQuery: (String _) async => errorEvents,
      windowsExePath: exe,
    );

    List<PreviousExitKind> kindsOf(List<ExitReportEntry> entries) =>
        <PreviousExitKind>[for (final ExitReportEntry e in entries) ?e.kind];

    test('别的程序没正常退出，不算到自己头上；正主下次启动仍读得到', () async {
      await seedSession(marker(installed), pid: 77, clean: true);
      // 之后开发构建在前台崩溃，Windows 错误报告也按它的 pid 记了一条。
      await seedSession(marker(dev), pid: 3360, startedAt: 5000);
      const String wer =
          "<Event><System><EventID>1000</EventID><TimeCreated SystemTime='t'/>"
          "</System><EventData><Data Name='ProcessId'>0xd20</Data>"
          "<Data Name='ExceptionCode'>c0000005</Data></EventData></Event>";

      expect(kindsOf(await launch(installed, errorEvents: wer)), isEmpty);

      final List<ExitReportEntry> own = await launch(dev, errorEvents: wer);
      expect(kindsOf(own), <PreviousExitKind>[
        PreviousExitKind.unexpected,
        PreviousExitKind.nativeCrash,
      ]);
      expect(own.first.text, contains('pid=3360'));
    });

    test('同一份程序的路径写法不同（大小写 / 正斜杠）仍是同一份标记', () async {
      await seedSession(marker(r'd:/fushi/FUSHI.exe'), pid: 77);
      expect(kindsOf(await launch(installed)), <PreviousExitKind>[
        PreviousExitKind.unexpected,
      ]);
    });

    test('旧版共用的 session_marker.json 只被认领一次，认领后就没了', () async {
      final File legacy = File('${tmp.path}/session_marker.json');
      await seedSession(legacy, pid: 77);

      final List<ExitReportEntry> first = await launch(installed);
      expect(kindsOf(first), <PreviousExitKind>[PreviousExitKind.unexpected]);
      expect(first.single.text, contains('pid=77'));
      expect(legacy.existsSync(), isFalse);

      expect(kindsOf(await launch(dev)), isEmpty);
    });

    test('自己已有标记时不碰旧版还在写的 session_marker.json', () async {
      await seedSession(marker(installed), pid: 77, clean: true);
      final File legacy = File('${tmp.path}/session_marker.json');
      await seedSession(legacy, pid: 3360);
      final String before = legacy.readAsStringSync();

      expect(kindsOf(await launch(installed)), isEmpty);
      expect(legacy.readAsStringSync(), before);
    });

    test('关机时几份程序都开着：各自认领自己的会话结束记录', () async {
      await seedSession(marker(installed), pid: 77);
      await seedSession(marker(dev), pid: 3360);
      final File log = sessionEnd()
        ..writeAsStringSync(
          'pid=77 lparam=0x0 at=9000\r\npid=3360 lparam=0x0 at=9001\r\n',
        );

      expect(
        kindsOf(await launch(dev)),
        contains(PreviousExitKind.systemSessionEnd),
      );
      expect(log.readAsStringSync(), contains('pid=77 '));
      expect(log.readAsStringSync(), isNot(contains('pid=3360 ')));

      expect(
        kindsOf(await launch(installed)),
        contains(PreviousExitKind.systemSessionEnd),
      );
      expect(log.readAsStringSync(), isEmpty);
    });

    test('会话结束记录的 pid 不是自己的：原样留着，正主随后认领', () async {
      await seedSession(marker(installed), pid: 77);
      await seedSession(marker(dev), pid: 3360);
      // 旧版 runner 的格式：只有一行、不带时刻、没有行尾。
      final File log = sessionEnd()..writeAsStringSync('pid=77 lparam=0x0');

      expect(
        kindsOf(await launch(dev)),
        isNot(contains(PreviousExitKind.systemSessionEnd)),
      );
      expect(log.readAsStringSync(), 'pid=77 lparam=0x0');
      expect(
        kindsOf(await launch(installed)),
        contains(PreviousExitKind.systemSessionEnd),
      );
      expect(log.readAsStringSync(), isEmpty);
    });

    test('pid 被复用：早于上次会话启动的会话结束记录不算数', () async {
      const int startedAt = 1700000000000;
      await seedSession(marker(installed), pid: 77, startedAt: startedAt);
      final File log = sessionEnd()
        ..writeAsStringSync('pid=77 lparam=0x0 at=${startedAt - 1}\r\n');
      expect(
        kindsOf(await launch(installed)),
        isNot(contains(PreviousExitKind.systemSessionEnd)),
      );

      // 旧格式没带时刻：按文件修改时间算。
      await seedSession(marker(installed), pid: 77, startedAt: startedAt);
      log
        ..writeAsStringSync('pid=77 lparam=0x0')
        ..setLastModifiedSync(
          DateTime.fromMillisecondsSinceEpoch(startedAt - 60000),
        );
      expect(
        kindsOf(await launch(installed)),
        isNot(contains(PreviousExitKind.systemSessionEnd)),
      );
    });

    test('设了测试根：只读测试根下的证据，不碰安装版在 LOCALAPPDATA 的', () async {
      final String root = '${tmp.path}/testroot';
      await seedSession(marker(dev), pid: 3360);
      const String line = 'pid=3360 lparam=0x0 at=9000\r\n';
      const String crash =
          'time=x code=0xc0000005 at=foo.dll+0x1 dump=a.dmp pid=3360\r\n';
      final File shared = sessionEnd()..writeAsStringSync(line);
      final File isolated = sessionEndIn('$root\\logs\\native\\crashdumps')
        ..writeAsStringSync(line);
      final File sharedCrash = File(
        '${tmp.path}\\Fushi\\crashdumps\\crash_summary.log',
      )..writeAsStringSync(crash);
      final File isolatedCrash = File(
        '$root\\logs\\native\\crashdumps\\crash_summary.log',
      )..writeAsStringSync(crash);

      final List<ExitReportEntry> entries = await launch(dev, testRoot: root);
      expect(
        kindsOf(entries),
        containsAll(<PreviousExitKind>[
          PreviousExitKind.systemSessionEnd,
          PreviousExitKind.nativeCrash,
        ]),
      );
      expect(isolated.readAsStringSync(), isEmpty);
      expect(isolatedCrash.readAsStringSync(), isEmpty);
      expect(shared.readAsStringSync(), line);
      expect(sharedCrash.readAsStringSync(), crash);
    });

    test('runner 写会话结束记录是追加一行，格式与读取端一致', () {
      final String body = maskComments(
        methodBody(
          File('windows/runner/crash_dump.cpp').readAsStringSync(),
          'void RecordSessionEnd(LPARAM lparam)',
        ),
      );
      expect(body, contains(r'"pid=%lu lparam=0x%llx at=%llu\r\n"'));
      expect(body, contains('FILE_APPEND_DATA'));
      expect(body, contains('FILE_SHARE_READ | FILE_SHARE_WRITE'));
      expect(body, contains('OPEN_ALWAYS'));
    });
  });

  test('macOS：.ips 摘要（异常、崩溃线程帧）+ 只取本进程、只取新的', () async {
    final Directory reports = Directory('${tmp.path}/DiagnosticReports')
      ..createSync();
    final String header = jsonEncode(<String, Object?>{
      'app_name': 'fushi',
      'app_version': '3.0.1',
      'bug_type': '309',
      'timestamp': '2026-10-27 10:00:00.00 +0800',
    });
    final String body = jsonEncode(<String, Object?>{
      'exception': <String, Object?>{
        'type': 'EXC_BAD_ACCESS',
        'signal': 'SIGSEGV',
        'codes': '0x1, 0x0',
      },
      'termination': <String, Object?>{'namespace': 'SIGNAL', 'code': 11},
      'faultingThread': 0,
      'usedImages': <Object?>[
        <String, Object?>{'name': 'FlutterMacOS'},
        <String, Object?>{'name': 'AppKit'},
      ],
      'threads': <Object?>[
        <String, Object?>{
          'queue': 'com.apple.main-thread',
          'frames': <Object?>[
            <String, Object?>{'imageIndex': 0, 'imageOffset': 4096},
            <String, Object?>{
              'imageIndex': 1,
              'imageOffset': 255,
              'symbol': '-[NSSavePanel runModal]',
            },
          ],
        },
      ],
    });
    File(
      '${reports.path}/fushi-2026-10-27-100000.ips',
    ).writeAsStringSync('$header\n$body');
    File(
      '${reports.path}/Safari-2026-10-27-100000.ips',
    ).writeAsStringSync('$header\n$body');

    Future<List<ExitReportEntry>> run() => PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: 'v',
      isAndroid: false,
      isWindows: false,
      isMacOS: true,
      isIOS: false,
      macReportsDir: reports,
      macProcessName: 'fushi',
    );
    final List<ExitReportEntry> first = (await run())
        .where((ExitReportEntry e) => e.source == kMacCrashReportSource)
        .toList();
    expect(first, hasLength(1));
    expect(first.single.text, contains('EXC_BAD_ACCESS'));
    expect(first.single.text, contains('FlutterMacOS+0x1000'));
    expect(first.single.text, contains('AppKit+0xff -[NSSavePanel runModal]'));
    // 第二次启动：同一份报告不再重复折入。
    expect(
      (await run()).where(
        (ExitReportEntry e) => e.source == kMacCrashReportSource,
      ),
      isEmpty,
    );
  });

  // BUG-4268（反馈 J1ZWNUeaCT）：3.3.0 启动时把 3.0.1 三天前 dyld「Library missing」的
  // .ips 当成上次闪退上报。只收上次会话启动之后的报告；版本对不上的只作诊断。
  test('macOS：上次会话启动前的 .ips 不收、版本对不上的只作诊断', () async {
    final Directory reports = Directory('${tmp.path}/DiagnosticReports')
      ..createSync();
    String ips(String appVersion) {
      final String header = jsonEncode(<String, Object?>{
        'app_name': 'fushi',
        'app_version': appVersion,
        'bug_type': '309',
        'timestamp': '2026-11-04 17:05:58.00 +0800',
      });
      final String body = jsonEncode(<String, Object?>{
        'exception': <String, Object?>{
          'type': 'EXC_CRASH',
          'signal': 'SIGABRT',
        },
        'termination': <String, Object?>{
          'namespace': 'DYLD',
          'code': 1,
          'indicator': 'Library missing',
        },
      });
      return '$header\n$body';
    }

    final int now = DateTime.now().millisecondsSinceEpoch;
    final int previousStart = now - const Duration(hours: 1).inMilliseconds;
    File('${tmp.path}/session_marker.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'pid': 4321,
        'startedAt': previousStart,
        'version': '3.3.0-debug.24434',
        'lifecycle': 'exit',
        'lifecycleAt': now - 1000,
        'clean': true,
        'initialised': true,
      }),
    );
    // 上次会话启动之前（仍在 7 天回看窗口内）、版本相同：不是上次进程的。
    File('${reports.path}/fushi-2026-11-07-100000.ips')
      ..writeAsStringSync(ips('3.3.0'))
      ..setLastModifiedSync(
        DateTime.fromMillisecondsSinceEpoch(
          previousStart - const Duration(hours: 1).inMilliseconds,
        ),
      );
    // 上次会话期间、版本却是别处的旧副本：只作诊断。
    File('${reports.path}/fushi-2026-11-07-110000.ips')
      ..writeAsStringSync(ips('3.0.1'))
      ..setLastModifiedSync(
        DateTime.fromMillisecondsSinceEpoch(now - 10 * 60 * 1000),
      );

    Future<List<ExitReportEntry>> run(int at) => PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: '3.3.0-debug.24440',
      isAndroid: false,
      isWindows: false,
      isMacOS: true,
      isIOS: false,
      macReportsDir: reports,
      macProcessName: 'fushi',
      nowMs: at,
    );
    final List<ExitReportEntry> entries = await run(now);
    final List<ExitReportEntry> mac = entries
        .where((ExitReportEntry e) => e.source == kMacCrashReportSource)
        .toList();
    expect(mac, hasLength(1), reason: '上次会话启动前的那份不收');
    expect(mac.single.text, contains('version=3.0.1'));
    expect(mac.single.text, contains('只作诊断'));
    expect(mac.single.kind, isNull);
    expect(mac.single.severe, isFalse);
    expect(
      classifyPreviousExit(entries, version: '3.3.0', nowMs: now),
      isNull,
      reason: '上次正常退出、没有属于它的崩溃报告 → 不弹闪退报告',
    );

    // 刚才那次会话（startedAt=now）期间同版本主干崩了（Apple 包的
    // CFBundleShortVersionString 剥掉了预发布段）：照常判崩溃。
    File('${reports.path}/fushi-2026-11-07-120000.ips')
      ..writeAsStringSync(ips('3.3.0'))
      ..setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(now + 5000));
    final PreviousExitVerdict? v = classifyPreviousExit(
      await run(now + 10000),
      version: '3.3.0',
      nowMs: now + 10000,
    );
    expect(v!.kind, PreviousExitKind.crash);
    expect(v.summary, contains('Library missing'));
  });

  test('macOS 崩溃报告版本比对：比数字主干，任一方未知按属于处理', () {
    expect(
      macCrashReportVersionMatches('3.3.0', <String?>['3.3.0-debug.1']),
      isTrue,
    );
    expect(
      macCrashReportVersionMatches('3.0.1', <String?>[
        '3.3.0',
        '3.3.0-debug.2',
      ]),
      isFalse,
    );
    expect(
      macCrashReportVersionMatches('3.0.1', <String?>['3.0.1', '3.3.0']),
      isTrue,
    );
    expect(macCrashReportVersionMatches(null, <String?>['3.3.0']), isTrue);
    expect(
      macCrashReportVersionMatches('3.0.1', <String?>['unknown', null, 'v']),
      isTrue,
    );
  });

  test('iOS：MetricKit 崩溃诊断摘要并删除已读文件', () async {
    final Directory mk = Directory('${tmp.path}/metrickit')..createSync();
    final File payload = File('${mk.path}/crash-1-ab.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'diagnosticMetaData': <String, Object?>{
            'appVersion': '3.0.1',
            'appBuildVersion': '1360',
            'osVersion': 'iPhone OS 18.1',
            'exceptionType': 1,
            'exceptionCode': 0,
            'signal': 11,
            'terminationReason': 'Namespace SIGNAL, Code 11',
          },
          'callStackTree': <String, Object?>{
            'callStacks': <Object?>[
              <String, Object?>{
                'threadAttributed': true,
                'callStackRootFrames': <Object?>[
                  <String, Object?>{
                    'binaryName': 'Flutter',
                    'offsetIntoBinaryTextSegment': 1234,
                    'subFrames': <Object?>[
                      <String, Object?>{
                        'binaryName': 'Runner',
                        'offsetIntoBinaryTextSegment': 99,
                      },
                    ],
                  },
                ],
              },
            ],
          },
        }),
      );
    final List<ExitReportEntry> entries = await PreviousExitLog.collect(
      diagnosticsDir: tmp,
      version: 'v',
      isAndroid: false,
      isWindows: false,
      isMacOS: false,
      isIOS: true,
    );
    final ExitReportEntry crash = entries.firstWhere(
      (ExitReportEntry e) => e.source == kIosCrashDiagnosticSource,
    );
    expect(crash.text, contains('signal=11'));
    expect(crash.text, contains('Flutter+1234'));
    expect(crash.text, contains('Runner+99'));
    expect(payload.existsSync(), isFalse);
  });

  group('BUG-4102：MetricKit 摘要', () {
    // 一条深 [depth] 的单链调用树：头三帧是 abort 的系统帧，后面都是 Runner。
    Map<String, Object?> chain(int depth) {
      Map<String, Object?>? node;
      for (int i = depth - 1; i >= 0; i--) {
        final String bin = i < 3 ? 'libsystem_c.dylib' : 'Runner';
        node = <String, Object?>{
          'binaryName': bin,
          'binaryUUID': bin == 'Runner'
              ? 'AAAAAAAA-0000-0000-0000-000000000001'
              : 'BBBBBBBB-0000-0000-0000-000000000002',
          'offsetIntoBinaryTextSegment': 1000 + i,
          if (node != null) 'subFrames': <Object?>[node],
        };
      }
      return node!;
    }

    test('原生只留崩溃线程的调用树：深帧、镜像 UUID、丢掉的线程数都进摘要', () {
      final String? s = summarizeMetricKitCrash(
        jsonEncode(<String, Object?>{
          'diagnosticMetaData': <String, Object?>{
            'appVersion': '3.3.0',
            'appBuildVersion': '23480',
            'osVersion': 'iPhone OS 27.2 (24B119)',
            'deviceType': 'iPhone18,3',
            'exceptionType': 10,
            'exceptionCode': 0,
            'signal': 6,
            'terminationReason': 'Namespace SIGNAL, Code 0x6',
          },
          'callStackTree': <String, Object?>{
            'callStacksDropped': 41,
            'callStacks': <Object?>[
              <String, Object?>{
                'threadAttributed': true,
                'callStackRootFrames': <Object?>[chain(20)],
              },
            ],
          },
        }),
      );
      expect(s, isNotNull);
      expect(s, contains('app=3.3.0(23480) os=iPhone OS 27.2 (24B119)'));
      expect(s, contains('device=iPhone18,3'));
      // 第 20 帧（旧上限 12 会截掉）。
      expect(s, contains('Runner+1019'));
      expect(s, contains('Runner=AAAAAAAA-0000-0000-0000-000000000001'));
      expect(s, contains('libsystem_c.dylib=BBBBBBBB'));
      expect(s, contains('other threads dropped: 41'));
      // 没有 VM 区域信息时不写空的 `vm region:` 行。
      expect(s, isNot(contains('vm region')));
    });

    test('只剩元数据时明说调用树被丢、带上机型 / 系统 / 构建号', () {
      final String? s = summarizeMetricKitCrash(
        jsonEncode(<String, Object?>{
          'diagnosticMetaData': <String, Object?>{
            'appVersion': '3.3.0',
            'appBuildVersion': '23480',
            'osVersion': 'iPhone OS 27.2 (24B119)',
            'deviceType': 'iPhone18,3',
            'exceptionType': 10,
            'exceptionCode': 0,
            'signal': 6,
            'terminationReason': 'Namespace SIGNAL, Code 0x6',
            'virtualMemoryRegionInfo': '',
            'callStackTreeDropped': 912345,
          },
        }),
      );
      expect(s, contains('app=3.3.0(23480)'));
      expect(s, isNot(contains('null')));
      expect(s, contains('call stack tree dropped: 912345 bytes'));
      expect(s, isNot(contains('vm region')));
    });

    test('原生的元数据兜底写全了 Dart 摘要读的每个键', () {
      final String swift = File(
        'ios/Runner/AppDelegate.swift',
      ).readAsStringSync();
      final int at = swift.indexOf('final class FushiCrashDiagnostics');
      expect(at, isNonNegative);
      final String body = swift.substring(at);
      // 超限先只丢别的线程，再退到元数据。
      final int slim = body.indexOf('attributedThreadOnly(data)');
      final int meta = body.indexOf('"callStackTreeDropped"');
      expect(slim, isNonNegative);
      expect(meta, greaterThan(slim));
      expect(body, contains(r'$0["threadAttributed"] as? Bool'));
      for (final String key in <String>[
        'appVersion',
        'appBuildVersion',
        'osVersion',
        'deviceType',
        'exceptionType',
        'exceptionCode',
        'signal',
        'terminationReason',
        'virtualMemoryRegionInfo',
      ]) {
        expect(body, contains('"$key":'), reason: '兜底元数据缺 $key');
      }
    });
  });

  test('折入后的摘要出现在反馈上传的日志文本里', () async {
    await ErrorLogService.instance.init(directoryOverride: tmp);
    await PreviousExitLog.foldIntoErrorLog(
      collector: (Directory appDir) async => <ExitReportEntry>[
        const ExitReportEntry(
          kAndroidExitInfoSource,
          'reason=LOW_MEMORY pss=1KB',
          severe: true,
        ),
        const ExitReportEntry(
          kAndroidTrimMemorySource,
          'onTrimMemory: UI_HIDDEN',
          severe: false,
        ),
      ],
    );
    final String log = await collectFeedbackLogText(includeDebugLog: true);
    expect(log, contains(kAndroidExitInfoSource));
    expect(log, contains('reason=LOW_MEMORY'));
    expect(log, contains('onTrimMemory: UI_HIDDEN'));
    await ErrorLogService.instance.flush();
  });

  // 拍板台 left3525：活动面包屑（ASR 转录、复习同步）只说明「死的时候在做什么」，严重级
  // 跟同一次启动的会话判定走。修前一律 severe：后台转录时被系统回收也记一条严重错误。
  group('活动面包屑的严重级跟上次会话的前后台判定走', () {
    const String detail =
        'model=kotoba-v2 variant=fp16 profile=mixedAudio need=2100MB '
        'headroom=900MB rss=1500MB';

    void writeMarker(String lifecycle, {bool clean = false}) {
      File('${tmp.path}/session_marker.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'pid': 4242,
          'startedAt': 1000,
          'version': 'v',
          'lifecycle': lifecycle,
          'lifecycleAt': 4000,
          'clean': clean,
          'initialised': true,
        }),
      );
    }

    void writeBreadcrumb() => File(
      '${tmp.path}/activity_asr_transcribe.breadcrumb',
    ).writeAsStringSync('[2026-11-17T07:00:00.000] $detail');

    Future<ExitReportEntry> crumbEntry({
      bool isAndroid = false,
      MethodChannel? androidChannel,
    }) async {
      final List<ExitReportEntry> entries = await PreviousExitLog.collect(
        diagnosticsDir: tmp,
        version: 'v',
        isAndroid: isAndroid,
        isWindows: false,
        isMacOS: false,
        isIOS: false,
        androidChannel: androidChannel,
        nowMs: 9000,
      );
      expect(
        File(
          '${tmp.path}/activity_asr_transcribe.breadcrumb',
        ).readAsStringSync(),
        isEmpty,
      );
      return entries.singleWhere(
        (ExitReportEntry e) => e.source == kActivityCrashRecoveredSource,
      );
    }

    test('停在后台时没了（系统回收）：只作诊断，内容照留', () async {
      writeMarker('paused');
      writeBreadcrumb();
      final ExitReportEntry e = await crumbEntry();
      expect(e.severe, isFalse);
      expect(e.foreground, isFalse);
      expect(e.kind, isNull);
      expect(e.text, contains('asr_transcribe'));
      expect(e.text, contains('need=2100MB'));
      expect(e.text, contains('headroom=900MB'));
      expect(e.text, contains('backgroundReclaim'));
    });

    test('停在前台时没了：仍按严重记', () async {
      writeMarker('resumed');
      writeBreadcrumb();
      final ExitReportEntry e = await crumbEntry();
      expect(e.severe, isTrue);
      expect(e.foreground, isTrue);
      expect(e.text, contains('need=2100MB'));
    });

    test('上次会话标了 clean：只作诊断', () async {
      writeMarker('resumed', clean: true);
      writeBreadcrumb();
      final ExitReportEntry e = await crumbEntry();
      expect(e.severe, isFalse);
    });

    test('没有上次会话标记：前后台未知，按严重记', () async {
      writeBreadcrumb();
      final ExitReportEntry e = await crumbEntry();
      expect(e.severe, isTrue);
    });

    test('Android 同一 pid 死时 importance=400 压过标记的前台推断：只作诊断', () async {
      const MethodChannel channel = MethodChannel('test/process_exit_crumb');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (MethodCall call) async => <String, Object?>{
              'sdk': 34,
              'reasons': <Object?>[
                <String, Object?>{
                  'reason': 'OTHER',
                  'status': 0,
                  'importance': 400,
                  'pid': 4242,
                  'timestamp': 5000,
                  'description': '[UNKNOWN] unspecified',
                  'processName': 'app.fushi.reader',
                },
              ],
            },
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      writeMarker('inactive');
      writeBreadcrumb();
      final ExitReportEntry e = await crumbEntry(
        isAndroid: true,
        androidChannel: channel,
      );
      expect(e.severe, isFalse);
      expect(e.foreground, isFalse);
    });
  });
}
