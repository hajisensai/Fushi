import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/main_window_focus_gate.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_study_clock_controller.dart';
import 'package:fushi/src/stats/read_unit_ledger.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
import 'package:fushi/src/stats/reading_clock_lifecycle.dart';
import 'package:fushi/src/stats/study_cover_tracker.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

/// G6：从阅读器 State 拆出的阅读计时 controller 的行为测试（判据本身见
/// `reader_study_clock_policy_test.dart`，页面接线见
/// `reader_study_clock_gate_guard_static_test.dart`）。这里钉的是 controller 把三枚
/// 停表旗、开始方式门、有声书播放态与审阅会话正确地落到唯一那只时钟上。
void main() {
  late FushiDatabase db;
  late StudyCoverTracker tracker;
  late bool mounted;
  late bool playing;
  late bool sourceReview;
  late int pauseStateChanges;
  late List<String> events;
  StudyClock? created;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tracker = StudyCoverTracker();
    mounted = true;
    playing = false;
    sourceReview = false;
    pauseStateChanges = 0;
    events = <String>[];
    created = null;
  });

  tearDown(() async {
    await db.close();
  });

  ReaderStudyClockController build({
    ReaderStudyClockStartMode mode = ReaderStudyClockStartMode.onOpen,
    DateTime Function()? now,
    StudySegmentSink? sink,
  }) {
    final ReaderStudyClockController c = ReaderStudyClockController(
      createClock: () => created = StudyClock(
        database: db,
        mediaKind: kActivityMediaBook,
        mediaKey: 'book-1',
        title: 'T',
        deviceId: () async => 'dev-A',
        // 默认冻结：只验运行态的用例不触发真实落库。
        now: now ?? () => DateTime(2026, 12, 4, 9),
        sink: sink,
        calendar: () => _kCal,
      ),
      startMode: mode,
      idleTimeout: () => const Duration(minutes: 7),
      sourceReviewActive: () => sourceReview,
      audiobookPlaying: () => playing,
      isMounted: () => mounted,
      onPauseStateChanged: () => pauseStateChanges++,
      beforeCover: () async => events.add('beforeCover'),
      coverTracker: tracker,
    );
    addTearDown(c.dispose);
    return c;
  }

  test('打开即开始：ensure 建表并起表，空闲门每次从设置刷', () {
    final ReaderStudyClockController c = build();
    expect(c.sessionTotals(), (durationMs: 0, chars: 0, active: false));
    final StudyClock clock = c.ensure();
    expect(identical(clock, created), isTrue);
    expect(clock.isRunning, isTrue);
    expect(clock.idleTimeout, const Duration(minutes: 7));
    expect(identical(c.ensure(), clock), isTrue, reason: '幂等：唯一一只时钟');
  });

  test('whilePaused：进入停表、先过选区边界再跑 body、退出按判据续表', () async {
    final ReaderStudyClockController c = build();
    final StudyClock clock = c.ensure();
    final String? result = await c.whilePaused<String>(() async {
      events.add('body');
      expect(c.modalHeld, isTrue);
      expect(clock.isRunning, isFalse);
      return 'ok';
    });
    expect(result, 'ok');
    expect(events, <String>['beforeCover', 'body']);
    expect(c.modalHeld, isFalse);
    expect(clock.isRunning, isTrue);
  });

  test('whilePaused：选区边界之后页面已卸载就不跑 body，计数照样归还', () async {
    final ReaderStudyClockController c = build();
    c.ensure();
    final Future<String?> pending = c.whilePaused<String>(() async {
      events.add('body');
      return 'ok';
    });
    mounted = false;
    expect(await pending, isNull);
    expect(events, <String>['beforeCover']);
    expect(c.modalHeld, isFalse);
  });

  test('嵌套停表：内层结束不提前续表', () async {
    final ReaderStudyClockController c = build();
    final StudyClock clock = c.ensure();
    c.holdModal(true);
    await c.whilePaused<void>(() async {});
    expect(clock.isRunning, isFalse, reason: '面板那层还持有');
    c.holdModal(false);
    expect(clock.isRunning, isTrue);
  });

  testWidgets('BUG-6956：拖选后继续阅读，切窗 20 秒，切回仍由 WebView2 持焦', (tester) async {
    final Map<String, StudySegmentsCompanion> rows =
        <String, StudySegmentsCompanion>{};
    DateTime now = DateTime(2026, 12, 4, 9);
    final ReaderStudyClockController c = build(
      now: () => now,
      sink: (row) async {
        rows[row.uid.value] = row;
      },
    );
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.resumed);
    debugMainWindowFocusGateAppliesOverride = true;
    mainWindowForegroundNotifier.value = true;
    final unbind = watchReadingClockLifecycle(
      setStopped: c.setLifecycleStopped,
      flushPosition: () async {
        events.add('flush');
      },
    );
    try {
      final StudyClock clock = c.ensure();
      now = now.add(const Duration(seconds: 10));
      c.ensure().addChars(50);
      change(AppLifecycleState.inactive);
      now = now.add(const Duration(seconds: 30));
      c.ensure().addChars(150);
      expect(c.sessionTotals(), (durationMs: 40000, chars: 200, active: true));
      mainWindowForegroundNotifier.value = false;
      now = now.add(const Duration(seconds: 20));
      c.ensure().addChars(100);
      expect(c.sessionTotals(), (durationMs: 40000, chars: 200, active: false));
      mainWindowForegroundNotifier.value = true;
      now = now.add(const Duration(seconds: 20));
      c.ensure().addChars(100);
      expect(c.sessionTotals(), (durationMs: 60000, chars: 300, active: true));
      await clock.stop();
      expect(events, <String>['flush']);
      expect(rows.values.map((row) => row.durationMs.value), <int>[
        40000,
        20000,
      ]);
      expect(rows.values.map((row) => row.chars.value), <int>[200, 100]);
    } finally {
      unbind();
      debugMainWindowFocusGateAppliesOverride = null;
      mainWindowForegroundNotifier.value = true;
      change(AppLifecycleState.resumed);
      await created?.stop();
    }
  });

  for (final int offset in <int>[-105, 105]) {
    test('BUG-6964：失焦时偏移 $offset 字，回到原位时累计和已封段都不变', () async {
      final Map<String, StudySegmentsCompanion> rows =
          <String, StudySegmentsCompanion>{};
      DateTime now = DateTime(2026, 12, 4, 9);
      final ReaderStudyClockController c = build(
        now: () => now,
        sink: (StudySegmentsCompanion row) async {
          rows[row.uid.value] = row;
        },
      );
      final StudyClock clock = c.ensure();
      final ReadUnitLedger ledger = ReadUnitLedger(
        isRunning: () => c.ensure().isRunning,
        onCredit: (List<(int, int)> fresh) =>
            c.ensure().addChars(readUnitsLength(fresh)),
        onRetract: (List<(int, int)> retracted) =>
            c.ensure().retractChars(readUnitsLength(retracted)),
      );
      ledger.arrive(0, 400);
      now = now.add(const Duration(seconds: 30));
      ledger.arrive(200, 600);
      c.setLifecycleStopped(true);
      now = now.add(const Duration(seconds: 12));
      ledger.arrive(200 + offset, 600 + offset);
      expect(c.sessionTotals(), (durationMs: 30000, chars: 200, active: false));
      c.setLifecycleStopped(false);
      now = now.add(const Duration(seconds: 1));
      ledger.arrive(200, 600);
      expect(c.sessionTotals(), (durationMs: 31000, chars: 200, active: true));
      ledger.arrive(350, 750);
      await clock.stop();
      expect(clock.sessionTotals().chars, 350);
      expect(
        rows.values.map((StudySegmentsCompanion r) => r.chars.value),
        <int>[200, 150],
      );
    });
  }

  test('生命周期停表；有声书此刻在播则豁免（BUG-2558）', () {
    final ReaderStudyClockController c = build();
    final StudyClock clock = c.ensure();
    c.setLifecycleStopped(true);
    expect(clock.isRunning, isFalse);
    playing = true;
    c.noteAudiobookPlaying(true);
    expect(clock.isRunning, isTrue, reason: '后台听书照常计时');
    playing = false;
    c.noteAudiobookPlaying(false);
    expect(clock.isRunning, isFalse, reason: '媒体中心暂停即停表');
    c.setLifecycleStopped(false);
    expect(clock.isRunning, isTrue);
  });

  test('手动暂停一票否决，并通知页面刷新计时键', () {
    final ReaderStudyClockController c = build();
    final StudyClock clock = c.ensure();
    c.toggleManualPause();
    expect(c.manualPause, isTrue);
    expect(clock.isRunning, isFalse);
    expect(pauseStateChanges, 1);
    c.setLifecycleStopped(false);
    expect(clock.isRunning, isFalse, reason: '回前台也不续手动暂停');
    c.toggleManualPause();
    expect(c.manualPause, isFalse);
    expect(clock.isRunning, isTrue);
  });

  test('手动模式：打开时暂停，ensure 不起表', () {
    final ReaderStudyClockController c = build(
      mode: ReaderStudyClockStartMode.manual,
    );
    expect(c.manualPause, isTrue);
    expect(c.ensure().isRunning, isFalse);
  });

  test('翻页后开始：门放行后 autoStartOnTurn 起表', () {
    final ReaderStudyClockController c = build(
      mode: ReaderStudyClockStartMode.onPageTurn,
    );
    final StudyClock clock = c.ensure();
    expect(clock.isRunning, isFalse);
    // 门判出首次向前翻页（清旗）后才回调 autoStartOnTurn（arriveReadUnitThroughStartGate）。
    expect(
      c.startGate.noteUnitArrival(previous: (0, 100), start: 100, end: 200),
      isTrue,
    );
    c.autoStartOnTurn();
    expect(c.manualPause, isFalse);
    expect(clock.isRunning, isTrue);
    expect(pauseStateChanges, 1);
  });

  test('翻页后开始：有声书开播自动起表', () {
    final ReaderStudyClockController play = build(
      mode: ReaderStudyClockStartMode.onPageTurn,
    );
    final StudyClock clock = play.ensure();
    playing = true;
    play.noteAudiobookPlaying(true);
    expect(play.manualPause, isFalse);
    expect(clock.isRunning, isTrue);
    expect(pauseStateChanges, 1);
  });

  test('审阅会话期间不计时', () {
    sourceReview = true;
    final ReaderStudyClockController c = build();
    final StudyClock clock = c.ensure();
    expect(clock.isRunning, isFalse);
    sourceReview = false;
    c.sync();
    expect(clock.isRunning, isTrue);
  });

  test('dispose：时钟走零 IO 的 detach（停表）', () {
    final ReaderStudyClockController c = build();
    final StudyClock clock = c.ensure();
    c.dispose();
    expect(clock.isRunning, isFalse);
  });
}
