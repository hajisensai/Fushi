import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/interaction_trail.dart';
import 'package:fushi/src/diagnostics/jank_black_box.dart';
import 'package:fushi/src/diagnostics/slow_task_tracer.dart';
import 'package:fushi/src/diagnostics/status_monitor.dart';
import 'package:fushi/src/diagnostics/thread_cpu_sampler.dart';
import 'package:fushi/src/diagnostics/ui_activity_probe.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 可控的假读数（与 status_monitor_test 同形）：[now] / [cpu] 由测试推进。
class _Fake {
  int? cpu = 0;
  int now = 0;
  bool foreground = true;
  int threadSourcesOpened = 0;
  int threadSourcesClosed = 0;
  int memoryReads = 0;
  UiActivitySnapshot ui = (
    pages: <String>['HomePage', 'ReaderPage'],
    tickers: <String, int>{},
  );

  StatusMonitor monitor() => StatusMonitor(
    nowMicros: () => now,
    sources: StatusMonitorSources(
      cpuMicros: () => cpu,
      rssBytes: () => 300 << 20,
      windowsMemory: () {
        memoryReads++;
        return null;
      },
      nativeHeapMb: () => null,
      imageCache: ImageCache.new,
      cores: 4,
      refreshRate: () => 60,
      threadTimes: () {
        threadSourcesOpened++;
        return _FakeThreadSource(this);
      },
      uiActivity: () => ui,
      foreground: () => foreground,
    ),
  );

  /// 推进一拍：[lagMs] 是这一拍比预期晚了多少；[cpuMicros] 是这一拍里用掉的 CPU。
  Future<void> tick(StatusMonitor m, {int lagMs = 0, int cpuMicros = 0}) {
    now += 1000000 + lagMs * 1000;
    cpu = (cpu ?? 0) + cpuMicros;
    return m.sample();
  }
}

class _FakeThreadSource implements ThreadCpuSource {
  _FakeThreadSource(this._fake);

  final _Fake _fake;

  @override
  Future<List<ThreadCpuTime>> read() async => const <ThreadCpuTime>[];

  @override
  void close() => _fake.threadSourcesClosed++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('StatusMonitor 卡顿分段', () {
    test('连续卡顿合成一段，恢复正常时收尾、附上下文并通知', () async {
      final _Fake f = _Fake();
      final StatusMonitor m = f.monitor();
      addTearDown(m.resetForTest);
      final List<StutterEvent> closed = <StutterEvent>[];
      List<String> context(DateTime from, DateTime to) => <String>[
        'ctx ${to.difference(from).inSeconds}s',
      ];
      m
        ..stutterContext = context
        ..onStutterEpisodeClosed = closed.add
        ..acquireLight();

      await f.tick(m, lagMs: 300, cpuMicros: 900000);
      await f.tick(m, lagMs: 700, cpuMicros: 900000);
      expect(m.stutters, hasLength(1), reason: '两秒连续卡顿是一段');
      expect(closed, isEmpty, reason: '段还开着');

      await f.tick(m);
      expect(closed, hasLength(1));
      final StutterEvent e = closed.single;
      expect(e.seconds, 2);
      expect(e.worstLagMs, 700);
      expect(e.pages, <String>['HomePage', 'ReaderPage']);
      expect(e.context.single, startsWith('ctx '));
      expect(m.stutters.single.context, e.context);
      expect(StatusMonitor.describeStutter(e), contains('(2s)'));
    });

    test('一段最长 kStatusMonitorStutterEpisodeMaxSeconds 秒，超出切成新段', () async {
      final _Fake f = _Fake();
      final StatusMonitor m = f.monitor();
      addTearDown(m.resetForTest);
      final List<StutterEvent> closed = <StutterEvent>[];
      m
        ..onStutterEpisodeClosed = closed.add
        ..acquireLight();
      for (int i = 0; i < kStatusMonitorStutterEpisodeMaxSeconds + 2; i++) {
        await f.tick(m, lagMs: 200, cpuMicros: 900000);
      }
      expect(closed, hasLength(1));
      expect(closed.single.seconds, kStatusMonitorStutterEpisodeMaxSeconds);
      expect(m.stutters, hasLength(2));
    });

    test('离开过前台的那一拍不算卡顿（计时器被系统推迟）', () async {
      final _Fake f = _Fake();
      final StatusMonitor m = f.monitor();
      addTearDown(m.resetForTest);
      m.acquireLight();
      f.foreground = false;
      await f.tick(m, lagMs: 5000);
      expect(m.stutters, isEmpty);
      f.foreground = true;
      await f.tick(m, lagMs: 400, cpuMicros: 900000);
      expect(m.stutters, hasLength(1));
    });

    test('长延迟而几乎没用 CPU 视为进程被挂起（系统睡眠），不算卡顿', () async {
      final _Fake f = _Fake();
      final StatusMonitor m = f.monitor();
      addTearDown(m.resetForTest);
      m.acquireLight();
      await f.tick(
        m,
        lagMs: kStatusMonitorSuspendLagMs + 1000,
        cpuMicros: 1000,
      );
      expect(m.stutters, isEmpty);
      // 同样长、但 UI 线程一直在跑：是真卡。
      await f.tick(
        m,
        lagMs: kStatusMonitorSuspendLagMs + 1000,
        cpuMicros: 40000000,
      );
      expect(m.stutters, hasLength(1));
    });

    test('轻量档不起线程读数、不读内存探针；完整档升降不打断采样', () async {
      final _Fake f = _Fake();
      final StatusMonitor m = f.monitor();
      addTearDown(m.resetForTest);
      m.acquireLight();
      expect(m.running, isTrue);
      expect(m.fullSampling, isFalse);
      await f.tick(m);
      expect(f.threadSourcesOpened, 0);
      expect(f.memoryReads, 0);

      m.acquire();
      expect(f.threadSourcesOpened, 1);
      await Future<void>.delayed(Duration.zero);
      await f.tick(m);
      expect(f.memoryReads, 1);

      m.release();
      expect(f.threadSourcesClosed, 1);
      expect(m.running, isTrue, reason: '黑匣子还在用，退回轻量档');
      m.releaseLight();
      expect(m.running, isFalse);
    });
  });

  group('InteractionTrail', () {
    late DateTime clock;
    late InteractionTrail trail;

    setUp(() {
      clock = DateTime(2026, 11, 29, 14);
      trail = InteractionTrail(clock: () => clock);
    });

    void advance(int ms) => clock = clock.add(Duration(milliseconds: ms));

    test('点按 / 长按 / 拖动按按下到抬起合成一条', () {
      trail
        ..handlePointer(
          const PointerDownEvent(pointer: 1, position: Offset(100, 200)),
        )
        ..handlePointer(
          const PointerUpEvent(pointer: 1, position: Offset(102, 201)),
        );
      advance(10);
      trail.handlePointer(
        const PointerDownEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: Offset(10, 10),
        ),
      );
      advance(120);
      trail.handlePointer(
        const PointerUpEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          position: Offset(10, 300),
        ),
      );
      trail.handlePointer(
        const PointerDownEvent(pointer: 3, position: Offset(5, 5)),
      );
      advance(800);
      trail.handlePointer(
        const PointerUpEvent(pointer: 3, position: Offset(5, 5)),
      );
      final List<String> details = <String>[
        for (final TrailEntry e in trail.entries) e.detail,
      ];
      expect(details, <String>[
        'tap(touch) (100,200)',
        'drag(mouse) (10,10)→(10,300) 120ms',
        'long-press(touch) (5,5)',
      ]);
    });

    test('连续滚轮合并成一条并累计位移', () {
      for (int i = 0; i < 3; i++) {
        trail.handlePointer(
          const PointerScrollEvent(
            position: Offset(1, 1),
            scrollDelta: Offset(0, 120),
          ),
        );
        advance(100);
      }
      expect(trail.entries, hasLength(1));
      expect(trail.entries.single.detail, 'wheel(mouse) dy=+360 dx=0');
      expect(trail.entries.single.count, 3);
    });

    test('打字只记次数不记内容；组合键与功能键记键名', () {
      for (final String c in <String>['a', 'b', 'c']) {
        trail.handleKey(
          KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.keyA,
            logicalKey: LogicalKeyboardKey.keyA,
            character: c,
            timeStamp: Duration.zero,
          ),
        );
        advance(50);
      }
      trail.handleKey(
        const KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.arrowDown,
          logicalKey: LogicalKeyboardKey.arrowDown,
          timeStamp: Duration.zero,
        ),
      );
      final List<String> details = <String>[
        for (final TrailEntry e in trail.entries) e.detail,
      ];
      expect(details, <String>['typing ×3', 'Arrow Down']);
      expect(details.join(), isNot(contains('abc')));
    });

    test('describeBetween 只取窗口内的，带相对结束时刻的秒数', () {
      trail.record('route', 'push ReaderRoute');
      advance(2000);
      trail.record('pointer', 'tap(touch) (1,1)');
      advance(500);
      final List<String> lines = trail.describeBetween(
        clock.subtract(const Duration(seconds: 1)),
        clock,
      );
      expect(lines, hasLength(1));
      expect(lines.single, startsWith('-0.5s 14:00:02.000 pointer tap'));
    });
  });

  group('SlowTaskTracer', () {
    tearDown(SlowTaskTracer.resetForTest);

    test('开着时记下慢任务与登记它的调用点；关着时什么都不记', () async {
      SlowTaskTracer.resetForTest();
      void busy() {
        final Stopwatch sw = Stopwatch()..start();
        while (sw.elapsed < kSlowTaskThreshold * 1.5) {}
      }

      Future<void> runIn(bool enabled) {
        SlowTaskTracer.enabled = enabled;
        final Completer<void> done = Completer<void>();
        runZoned(() {
          scheduleQueuedSlowWork(busy, done);
        }, zoneSpecification: SlowTaskTracer.zoneSpecification());
        return done.future;
      }

      await runIn(false);
      expect(SlowTaskTracer.records, isEmpty);

      await runIn(true);
      final SlowTaskRecord r = SlowTaskTracer.records.singleWhere(
        (SlowTaskRecord r) => r.kind == 'task',
      );
      expect(r.micros, greaterThanOrEqualTo(kSlowTaskThreshold.inMicroseconds));
      final String line = r.describe();
      expect(line, contains('scheduleQueuedSlowWork'));
      expect(line, contains('jank_black_box_test.dart'));
      expect(line, isNot(contains('@')), reason: '反馈脱敏会把 x@y.dart 当邮箱');
    });

    test('describeStackOrigin：非符号化栈原样保留前几帧', () {
      final String raw = describeStackOrigin(
        StackTrace.fromString(
          '#00 abs 000000010 virt 0000a _kDartIsolateSnapshotInstructions+0x10\n'
          '#01 abs 000000020 virt 0000b _kDartIsolateSnapshotInstructions+0x20\n',
        ),
      );
      expect(raw, contains('_kDartIsolateSnapshotInstructions+0x10'));
    });
  });

  group('JankBlackBox', () {
    late Directory dir;
    late _Fake fake;
    late StatusMonitor monitor;
    late InteractionTrail trail;
    late JankBlackBox box;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('jank_box_test');
      fake = _Fake();
      monitor = fake.monitor();
      trail = InteractionTrail();
      box = JankBlackBox(monitor: monitor, trail: trail);
    });

    tearDown(() async {
      box.resetForTest();
      monitor.resetForTest();
      trail.resetForTest();
      SlowTaskTracer.resetForTest();
      await dir.delete(recursive: true);
    });

    test('默认开：常驻轻量采样，卡顿段带操作轨迹落盘，反馈读得到', () async {
      await box.init(directoryOverride: dir);
      expect(box.enabled, isTrue);
      expect(box.deepAttribution, isFalse);
      expect(monitor.running, isTrue);
      expect(monitor.fullSampling, isFalse);
      expect(trail.installed, isTrue);

      trail.record('route', 'push ReaderRoute → ReaderPage');
      await fake.tick(monitor, lagMs: 450, cpuMicros: 900000);
      await fake.tick(monitor);
      await box.pending;

      final String log = box.readTailSync();
      expect(log, contains('=== session'));
      expect(log, contains('=== stutter'));
      expect(log, contains('lag=450ms'));
      expect(log, contains('page=[HomePage>ReaderPage]'));
      expect(log, contains('push ReaderRoute → ReaderPage'));
    });

    test('「刚才卡了」写一条标记，含最近的采样', () async {
      await box.init(directoryOverride: dir);
      await fake.tick(monitor);
      final String text = await box.markNow();
      expect(text, contains('=== MARK'));
      expect(text, contains('samples (last ${kJankMarkLookbackSeconds}s)'));
      expect(box.readTailSync(), contains('=== MARK'));
    });

    test('关掉后不再采样、不再落盘；深度归因跟着关', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        JankBlackBox.deepPrefKey: true,
      });
      await box.init(directoryOverride: dir);
      expect(SlowTaskTracer.enabled, isTrue);
      await box.setEnabled(false);
      expect(monitor.running, isFalse);
      expect(trail.installed, isFalse);
      expect(SlowTaskTracer.enabled, isFalse);
      await box.pending; // 会话开头那行
      final int before = box.readTailSync().length;
      expect(before, greaterThan(0));
      monitor.acquire(); // 状态页打开：照常采样，但黑匣子不落盘
      await fake.tick(monitor, lagMs: 400, cpuMicros: 900000);
      await fake.tick(monitor);
      await box.pending;
      expect(box.readTailSync().length, before);
      expect(
        (await SharedPreferences.getInstance()).getBool(
          JankBlackBox.enabledPrefKey,
        ),
        isFalse,
      );
    });

    test('清空记录清掉落盘文件', () async {
      await box.init(directoryOverride: dir);
      await box.markNow();
      expect(box.readTailSync(), isNotEmpty);
      await box.clearLog();
      expect(box.readTailSync(), isEmpty);
    });
  });
}

/// 登记一个会跑得很慢的计时器（调用点要出现在慢任务记录里）。
void scheduleQueuedSlowWork(void Function() work, Completer<void> done) {
  Timer.run(() {
    work();
    // 下一轮再完成，确保慢任务记录在 await 之前已写入。
    Timer.run(done.complete);
  });
}
