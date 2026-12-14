import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_study_clock_controller.dart';
import 'package:fushi/src/stats/reader_study_clock_start_mode.dart';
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
  }) {
    final ReaderStudyClockController c = ReaderStudyClockController(
      createClock: () => created = StudyClock(
        database: db,
        mediaKind: kActivityMediaBook,
        mediaKey: 'book-1',
        title: 'T',
        deviceId: () async => 'dev-A',
        // 冻结的时钟：本组只验运行态，零时长 = 停表不落库（不与 tearDown 的
        // db.close 赛跑）。
        now: () => DateTime(2026, 12, 4, 9),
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
