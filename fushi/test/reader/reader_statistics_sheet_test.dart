import 'package:fushi/src/stats/stat_window.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/stat_trends.dart'
    show kMinCphSampleMs;
import 'package:fushi/src/pages/implementations/stat_shared.dart'
    show formatStatTime;
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_statistics_sheet.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        LookupMiningCounterRow,
        StatCalendar,
        kActivityMediaBook;
import 'package:fushi_audio/fushi_audio.dart' show StudySessionTotals;

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

StatFact _fact({
  required String dateKey,
  required int chars,
  required int ms,
  int pages = 0,
  String mediaKey = 'book-1',
  String title = 'Book',
}) {
  return StatFact(
    mediaKind: kActivityMediaBook,
    mediaKey: mediaKey,
    title: title,
    format: '',
    dateKey: dateKey,
    hour: -1,
    ms: ms,
    chars: chars,
    pages: pages,
    lastActiveMs: 0,
  );
}

LookupMiningCounterRow _counter({
  required String dateKey,
  required int lookups,
  required int mines,
  String bookKey = 'book-1',
}) => LookupMiningCounterRow(
  id: 0,
  bookKey: bookKey,
  title: 'Book',
  sourceType: 'reader',
  dateKey: dateKey,
  lookupCount: lookups,
  mineCount: mines,
);

void main() {
  group('summarizeReaderBookStats', () {
    test('按本书身份切片：今日 + 累计 + 今日查词/制卡；legacy 无身份行按 title 回退', () {
      final DateTime now = DateTime(2026, 9, 6, 12);
      final String today = _kCal.dateKeyOf(now);
      final ReaderBookStatTotals totals = summarizeReaderBookStats(
        <StatFact>[
          _fact(dateKey: today, chars: 1000, ms: 60000),
          _fact(dateKey: '2026-09-01', chars: 5000, ms: 300000),
          // legacy：无 mediaKey，按 title 回退命中
          _fact(
            dateKey: '2026-08-30',
            chars: 700,
            ms: 42000,
            mediaKey: '',
            title: 'Book',
          ),
          // 其它书不计
          _fact(dateKey: today, chars: 999, ms: 999, mediaKey: 'other'),
        ],
        counters: <LookupMiningCounterRow>[
          _counter(dateKey: today, lookups: 83, mines: 12),
          // 昨天 / 其它书都不进「今天」
          _counter(dateKey: '2026-09-05', lookups: 5, mines: 1),
          _counter(dateKey: today, lookups: 7, mines: 7, bookKey: 'other'),
          // legacy：bookKey 为空，按 title 回退命中
          _counter(dateKey: today, lookups: 2, mines: 1, bookKey: ''),
        ],
        bookKey: 'book-1',
        title: 'Book',
        window: StatWindow(now, _kCal),
      );
      expect(totals.todayChars, 1000);
      expect(totals.todayMs, 60000);
      expect(totals.todayLookups, 85);
      expect(totals.todayCards, 13);
      expect(totals.allChars, 6700);
      expect(totals.allMs, 402000);
    });

    test('近 7 天逐日序列：恰 7 项升序、末项今天、断读补 0、窗口外与其它书不计', () {
      final DateTime now = DateTime(2026, 9, 6, 12);
      final String today = _kCal.dateKeyOf(now);
      final String twoDaysAgo = FushiDatabase.statDateKeyPlusDays(today, -2);
      final String eightDaysAgo = FushiDatabase.statDateKeyPlusDays(today, -8);
      final ReaderBookStatTotals totals = summarizeReaderBookStats(
        <StatFact>[
          _fact(dateKey: today, chars: 1000, ms: 60000),
          // 同一天两条事实（不同格式 / 会话）累加进同一根柱子。
          _fact(dateKey: twoDaysAgo, chars: 300, ms: 20000),
          _fact(dateKey: twoDaysAgo, chars: 200, ms: 10000),
          // 窗口外：进累计不进 7 天序列。
          _fact(dateKey: eightDaysAgo, chars: 5000, ms: 300000),
          // 其它书：哪里都不计。
          _fact(dateKey: today, chars: 999, ms: 999, mediaKey: 'other'),
        ],
        bookKey: 'book-1',
        title: 'Book',
        window: StatWindow(now, _kCal),
      );
      final List<ReaderBookDayStat> week = totals.last7Days;
      expect(week, hasLength(7));
      expect(week.last.dateKey, today);
      expect(week.first.dateKey, FushiDatabase.statDateKeyPlusDays(today, -6));
      for (int i = 1; i < week.length; i++) {
        expect(week[i].dateKey.compareTo(week[i - 1].dateKey), greaterThan(0));
      }
      expect(week.last.chars, 1000);
      expect(week[4].dateKey, twoDaysAgo);
      expect(week[4].chars, 500);
      expect(week[4].ms, 30000);
      expect(
        week.fold<int>(0, (int a, ReaderBookDayStat d) => a + d.chars),
        1500,
      );
      expect(totals.allChars, 6500);
      expect(kEmptyReaderBookStatTotals.last7Days, isEmpty);
    });
  });

  group('estimateFinishMs / readerFinishCph / readerRemainingChars', () {
    test('剩余字数 ÷ 速度；速度缺失返回 null，剩余 0 返回 0', () {
      expect(estimateFinishMs(remainingChars: 3600, cph: 3600), 3600000);
      expect(estimateFinishMs(remainingChars: 100, cph: null), isNull);
      expect(estimateFinishMs(remainingChars: 100, cph: 0), isNull);
      expect(estimateFinishMs(remainingChars: 0, cph: 1000), 0);
      expect(estimateFinishMs(remainingChars: null, cph: 1000), isNull);
    });

    test('剩余字数 = 总数 − 已读，钳到 [0, total]；未知为 null', () {
      expect(readerRemainingChars(current: 30, total: 100), 70);
      expect(readerRemainingChars(current: 120, total: 100), 0);
      expect(readerRemainingChars(current: null, total: 100), isNull);
      expect(readerRemainingChars(current: 1, total: null), isNull);
    });

    test('会话样本够用会话速度，否则退到本书累计速度', () {
      const ReaderBookStatTotals book = (
        todayChars: 0,
        todayMs: 0,
        todayLookups: 0,
        todayCards: 0,
        allChars: 6000,
        allMs: 3600000,
        todayPages: 0,
        allPages: 0,
        last7Days: <ReaderBookDayStat>[],
      );
      expect(
        readerFinishCph(
          session: (durationMs: 120000, chars: 200, active: true),
          book: book,
        ),
        6000,
      );
      expect(
        readerFinishCph(
          session: (durationMs: 30000, chars: 50, active: true),
          book: book,
        ),
        6000,
      );
      expect(
        readerFinishCph(
          session: (durationMs: 0, chars: 0, active: false),
          book: kEmptyReaderBookStatTotals,
        ),
        isNull,
      );
    });
  });

  group('readerBookSpeedLabel（BUG-2218：今日 / 累计速度套最小样本门槛）', () {
    test('样本不足 1 分钟显示 —，与统计页 computeCph 同口径', () {
      expect(readerBookSpeedLabel(11000, 30000), '—');
      expect(readerBookSpeedLabel(0, 0), '—');
      expect(readerBookSpeedLabel(100, kMinCphSampleMs - 1), '—');
    });
    test('样本够则四舍五入到整数字/时', () {
      expect(readerBookSpeedLabel(100, kMinCphSampleMs), '6000');
      expect(readerBookSpeedLabel(6000, 3600000), '6000');
    });
    test('会话秒表口径不变：readingCharsPerHour 开局即 0、不设门槛', () {
      expect(readingCharsPerHour(chars: 100, durationMs: 30000), 12000);
    });
  });

  test('formatStatClock 恒带小时位；formatGroupedInt 千分位', () {
    expect(formatStatClock(0), '0:00:00');
    expect(formatStatClock(41000), '0:00:41');
    expect(formatStatClock(3723000), '1:02:03');
    expect(formatGroupedInt(0), '0');
    expect(formatGroupedInt(999), '999');
    expect(formatGroupedInt(1000), '1,000');
    expect(formatGroupedInt(12640), '12,640');
    expect(formatGroupedInt(86420), '86,420');
    expect(formatGroupedInt(1234567), '1,234,567');
  });

  group('漫画 / 视频预计口径', () {
    test('每页毫秒：会话样本够用会话，否则退本书累计，都没有为 null', () {
      const ReaderBookStatTotals book = (
        todayChars: 0,
        todayMs: 0,
        todayLookups: 0,
        todayCards: 0,
        allChars: 0,
        allMs: 3600000,
        todayPages: 0,
        allPages: 120,
        last7Days: <ReaderBookDayStat>[],
      );
      expect(
        mangaMsPerPage(
          session: (durationMs: 120000, chars: 0, active: true),
          sessionPages: 4,
          book: book,
        ),
        30000,
      );
      expect(
        mangaMsPerPage(
          session: (durationMs: 30000, chars: 0, active: true),
          sessionPages: 4,
          book: book,
        ),
        30000,
        reason: '会话不足 1 分钟退到累计 3600000 / 120',
      );
      expect(
        mangaMsPerPage(
          session: (durationMs: 0, chars: 0, active: false),
          sessionPages: 0,
          book: kEmptyReaderBookStatTotals,
        ),
        isNull,
      );
    });

    test('页时：不足 1 分钟为 0', () {
      expect(readingPagesPerHour(pages: 10, durationMs: 30000), 0);
      expect(readingPagesPerHour(pages: 10, durationMs: 600000), 60);
    });

    test('视频剩余 = 剩余片长 ÷ 倍速，未知为 null', () {
      expect(videoRemainingMs(positionMs: 0, durationMs: 60000), 60000);
      expect(
        videoRemainingMs(positionMs: 30000, durationMs: 60000, speed: 1.5),
        20000,
      );
      expect(videoRemainingMs(positionMs: 90000, durationMs: 60000), 0);
      expect(videoRemainingMs(positionMs: null, durationMs: 60000), isNull);
      expect(videoRemainingMs(positionMs: 0, durationMs: 0), isNull);
    });

    test('summarizeReaderBookStats 同时累加页数', () {
      final DateTime now = DateTime(2026, 11, 7, 12);
      final String today = _kCal.dateKeyOf(now);
      final ReaderBookStatTotals totals = summarizeReaderBookStats(
        <StatFact>[
          _fact(dateKey: today, chars: 0, ms: 60000, pages: 7),
          _fact(dateKey: '2026-10-01', chars: 0, ms: 60000, pages: 5),
          _fact(dateKey: today, chars: 0, ms: 60000, pages: 9, mediaKey: 'x'),
        ],
        bookKey: 'book-1',
        title: null,
        window: StatWindow(now, _kCal),
      );
      expect(totals.todayPages, 7);
      expect(totals.allPages, 12);
    });
  });

  group('ReaderStatisticsSheet', () {
    const StudySessionTotals session = (
      durationMs: 1458000, // 0:24:18
      chars: 12640,
      active: true,
    );
    const ReaderBookStatTotals book = (
      todayChars: 12640,
      todayMs: 1440000,
      todayLookups: 83,
      todayCards: 12,
      allChars: 62140,
      allMs: 29640000,
      todayPages: 46,
      allPages: 318,
      last7Days: <ReaderBookDayStat>[
        (dateKey: '2026-09-30', chars: 0, ms: 0),
        (dateKey: '2026-10-01', chars: 4200, ms: 900000),
        (dateKey: '2026-10-02', chars: 0, ms: 0),
        (dateKey: '2026-10-03', chars: 8800, ms: 1800000),
        (dateKey: '2026-10-04', chars: 3100, ms: 700000),
        (dateKey: '2026-10-05', chars: 6400, ms: 1200000),
        (dateKey: '2026-10-06', chars: 12640, ms: 1440000),
      ],
    );

    Future<void> pumpSheet(
      WidgetTester tester, {
      double width = 400,
      double height = 1200,
      double textScale = 1,
      ThemeData? theme,
      VoidCallback? onTogglePause,
      VoidCallback? onClose,
      ReaderBookStatTotals totals = book,
      VoidCallback? onOpenFullRecords,
      StudySessionTotals Function()? sessionTotals,
      ReaderStatsMedia media = ReaderStatsMedia.book,
      ReaderPositionSnapshot? position,
      int sessionPages = 0,
      double speed = 1,
    }) async {
      tester.view.physicalSize = Size(width, height);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: ReaderStatisticsSheet(
              sessionTotals: sessionTotals ?? () => session,
              loadBookTotals: () async => totals,
              progress: () =>
                  position ??
                  (
                    chapterCurrent: 1842,
                    chapterTotal: 4930,
                    bookCurrent: 24680,
                    bookTotal: 86420,
                  ),
              onTogglePause: onTogglePause ?? () {},
              onOpenFullRecords: onOpenFullRecords ?? () {},
              media: media,
              sessionPages: () => sessionPages,
              playbackSpeed: () => speed,
              onClose: onClose,
              tick: const Duration(days: 1),
            ),
          ),
        ),
      );
      // MD3 Expressive 波浪进度条确定态也持续流动（repeat ticker），
      // pumpAndSettle 永不收敛：先让 loadBookTotals 落地，再推过 250ms 的值补间。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    // 计时 ticker 是 Timer.periodic：不卸载会留 pending timer 把测试判红。
    Future<void> disposeSheet(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox.shrink());

    testWidgets('漫画口径：会话页数 + 页时、本章页位置 + 章序、今日 / 累计按页数', (
      WidgetTester tester,
    ) async {
      await pumpSheet(
        tester,
        media: ReaderStatsMedia.manga,
        sessionPages: 30,
        position: (
          chapterCurrent: 12,
          chapterTotal: 40,
          bookCurrent: 3,
          bookTotal: 12,
        ),
      );
      expect(tester.takeException(), isNull);
      // 1458s 翻 30 页 → 74 页/时。
      expect(
        tester
            .widget<FushiCounterText>(
              find.byKey(
                const ValueKey<String>('fushi_reader_stats_session_pph'),
              ),
            )
            .text,
        '74',
      );
      expect(
        find.text(t.reader_stats_pages_per_hour(n: '').trim()),
        findsOneWidget,
      );
      expect(find.text(t.media_stats_title), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_session_cph')),
        findsNothing,
      );
      expect(
        find.text(
          t.reader_stats_position_progress_pages(current: '12', total: '40'),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          t.reader_stats_position_progress_chapters(current: '3', total: '12'),
        ),
        findsOneWidget,
      );
      final Text today = tester.widget<Text>(
        find.byKey(const ValueKey<String>('fushi_reader_stats_today_chars')),
      );
      expect(today.data, '46');
      expect(find.text(t.stat_metric_pages), findsNWidgets(2));
      // 本章还需 = 29 页 × 48.6 秒；「全部章节」估不出时间，不编。
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey<String>('fushi_reader_stats_finish_chapter'),
              ),
            )
            .data,
        t.reader_stats_time_left(time: formatStatTime(1409400)),
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_finish_book')),
        findsNothing,
      );
      await disposeSheet(tester);
    });

    testWidgets('视频口径：本集时间位置 + 集序、本集剩余按倍速、字幕字数、同一页头', (
      WidgetTester tester,
    ) async {
      int closes = 0;
      await pumpSheet(
        tester,
        media: ReaderStatsMedia.video,
        speed: 2,
        onClose: () => closes++,
        position: (
          chapterCurrent: 600000,
          chapterTotal: 1440000,
          bookCurrent: 3,
          bookTotal: 12,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text(t.media_stats_title), findsOneWidget);
      // 视频面板没有自己的路由：× 走宿主给的关闭。
      await tester.tap(
        find.byKey(const ValueKey<String>('fushi_side_sheet_close')),
      );
      expect(closes, 1);
      expect(
        find.text(
          '${t.video_stats_session_title} · ${t.reader_stats_clock_running}',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_finish_book')),
        findsNothing,
      );
      expect(find.text('0:10:00 / 0:24:00'), findsOneWidget);
      expect(
        find.text(t.video_stats_position_episodes(current: '3', total: '12')),
        findsOneWidget,
      );
      expect(find.text(t.stat_metric_subtitle_chars), findsNWidgets(2));
      // 剩 14 分钟片长、2× 播放 → 真实 7 分钟。
      final Text finish = tester.widget<Text>(
        find.byKey(const ValueKey<String>('fushi_reader_stats_finish_chapter')),
      );
      expect(
        finish.data,
        t.reader_stats_time_left(time: formatStatTime(420000)),
      );
      await disposeSheet(tester);
    });

    testWidgets('视频单集：不画集序行', (WidgetTester tester) async {
      await pumpSheet(
        tester,
        media: ReaderStatsMedia.video,
        position: (
          chapterCurrent: 0,
          chapterTotal: 1440000,
          bookCurrent: 1,
          bookTotal: 1,
        ),
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_book_bar')),
        findsNothing,
      );
      await disposeSheet(tester);
    });

    testWidgets('六块齐全：秒表 / 位置（含还需）/ 今日 / 近 7 天 / 累计 / 完整记录', (
      WidgetTester tester,
    ) async {
      await pumpSheet(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(t.media_stats_title), findsOneWidget);
      expect(find.text('0:24:18'), findsOneWidget);
      expect(
        find.text(
          '${t.reader_stats_session_title} · ${t.reader_stats_clock_running}',
        ),
        findsOneWidget,
      );
      // 阅读位置两条进度条 + 百分比（37% / 29%）。
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_chapter_bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_book_bar')),
        findsOneWidget,
      );
      expect(find.text('37%'), findsOneWidget);
      expect(find.text('29%'), findsOneWidget);
      expect(
        find.text(
          t.reader_stats_position_progress(current: '1,842', total: '4,930'),
        ),
        findsOneWidget,
      );
      // 今天：四张指标卡，查词 / 制卡来自 per-book 计数面。
      String valueOf(String key) =>
          tester.widget<Text>(find.byKey(ValueKey<String>(key))).data!;
      expect(valueOf('fushi_reader_stats_today_chars'), '12,640');
      expect(valueOf('fushi_reader_stats_today_lookups'), '83');
      expect(valueOf('fushi_reader_stats_today_cards'), '12');
      expect(find.text(t.stat_lookup), findsOneWidget);
      expect(find.text(t.stat_mined), findsOneWidget);
      // 本书累计字数千分位。
      expect(valueOf('fushi_reader_stats_all_chars'), '62,140');
      // 近 7 天迷你柱状图有数据时画图表，不出空态。
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_week_chart')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_week_empty')),
        findsNothing,
      );
      expect(
        tester
            .widget<FushiCounterText>(
              find.byKey(
                const ValueKey<String>('fushi_reader_stats_session_chars'),
              ),
            )
            .text,
        '12,640',
      );
      // 速度 12640 字 / 1458 秒：两行各自的「还需」就写在那一行里。
      for (final (String key, int chars) in <(String, int)>[
        ('fushi_reader_stats_finish_chapter', 4930 - 1842),
        ('fushi_reader_stats_finish_book', 86420 - 24680),
      ]) {
        expect(
          valueOf(key),
          t.reader_stats_time_left(
            time: formatStatTime((chars / 12640 * 1458000).round()),
          ),
        );
      }
      // 每个面板只有一块主色块，没有第三色卡，统计卡里不放图标。
      expect(find.byType(ReaderPanelHero), findsOneWidget);
      expect(
        tester
            .widgetList<ReaderPanelCard>(find.byType(ReaderPanelCard))
            .where(
              (ReaderPanelCard c) => c.tone != ReaderPanelCardTone.neutral,
            ),
        hasLength(1),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('fushi_reader_stats_today')),
          matching: find.byType(FushiIcon),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_full')),
        findsOneWidget,
      );
      await disposeSheet(tester);
    });

    testWidgets('本章 / 全书百分比同一字级（2026-10-09 反馈：字号不一致）', (
      WidgetTester tester,
    ) async {
      await pumpSheet(tester);
      double pctFontSize(String key) => tester
          .widget<FushiCounterText>(find.byKey(ValueKey<String>(key)))
          .style!
          .fontSize!;

      expect(
        pctFontSize('fushi_reader_stats_chapter_pct'),
        pctFontSize('fushi_reader_stats_book_pct'),
      );
      await disposeSheet(tester);
    });

    testWidgets('暂停键与「打开完整记录」接到回调；暂停态换图标与文案', (WidgetTester tester) async {
      int pauses = 0;
      int opens = 0;
      bool active = true;
      await pumpSheet(
        tester,
        onTogglePause: () => pauses++,
        onOpenFullRecords: () => opens++,
        sessionTotals: () => (
          durationMs: session.durationMs,
          chars: session.chars,
          active: active,
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('fushi_reader_stats_pause')),
      );
      expect(pauses, 1);
      // 指标卡 + 近 7 天图表之后「打开完整记录」在首屏之下，先滚进视口。
      final Finder full = find.byKey(
        const ValueKey<String>('fushi_reader_stats_full'),
      );
      await tester.ensureVisible(full);
      await tester.pump();
      await tester.tap(full);
      expect(opens, 1);
      expect(find.byIcon(FushiIcons.pause), findsOneWidget);

      active = false;
      await pumpSheet(
        tester,
        onTogglePause: () => pauses++,
        sessionTotals: () => (
          durationMs: session.durationMs,
          chars: session.chars,
          active: active,
        ),
      );
      expect(find.byIcon(FushiIcons.play), findsOneWidget);
      expect(find.textContaining(t.reader_stats_clock_paused), findsOneWidget);
      await disposeSheet(tester);
    });

    for (final double width in <double>[320, 400, 420, 600]) {
      testWidgets('宽 $width 不溢出（窄底板 / 右侧栏 / 宽底板）', (WidgetTester tester) async {
        await pumpSheet(tester, width: width);
        expect(tester.takeException(), isNull);
        await disposeSheet(tester);
      });
    }

    testWidgets('今日四格一排；大字号放不下时排成两列，不溢出', (WidgetTester tester) async {
      double rowOf(String key) =>
          tester.getTopLeft(find.byKey(ValueKey<String>(key))).dy;
      const String time = 'fushi_reader_stats_today_time';
      const String chars = 'fushi_reader_stats_today_chars';
      const String lookups = 'fushi_reader_stats_today_lookups';
      const String cards = 'fushi_reader_stats_today_cards';
      // 测试字体每个字形一个字宽（真实字体约一半），面板宽按比例放大。
      await pumpSheet(tester, width: 640);
      for (final String key in <String>[chars, lookups, cards]) {
        expect(rowOf(key), rowOf(time), reason: key);
      }
      await disposeSheet(tester);
      await pumpSheet(tester, width: 400, textScale: 2);
      expect(tester.takeException(), isNull);
      expect(rowOf(chars), rowOf(time));
      expect(rowOf(lookups), greaterThan(rowOf(time)));
      expect(rowOf(cards), rowOf(lookups));
      await disposeSheet(tester);
    });

    testWidgets('近 7 天：柱上标数值、没数据的日子不标、今天写「今天」', (WidgetTester tester) async {
      Finder bar(String day) =>
          find.byKey(ValueKey<String>('fushi_reader_stats_week_$day'));
      await pumpSheet(tester);
      expect(tester.widget<Text>(bar('2026-10-06')).data, '12.6K');
      expect(bar('2026-10-01'), findsOneWidget);
      expect(bar('2026-10-02'), findsNothing);
      expect(find.text('10-05'), findsOneWidget);
      expect(find.text('10-06'), findsNothing);
      await disposeSheet(tester);
      // 漫画 / 视频按时长。
      await pumpSheet(tester, media: ReaderStatsMedia.manga);
      expect(
        tester.widget<Text>(bar('2026-10-06')).data,
        t.stat_axis_minutes(n: 24),
      );
      await disposeSheet(tester);
    });

    testWidgets('估不出速度时不写「还需」', (WidgetTester tester) async {
      await pumpSheet(
        tester,
        totals: kEmptyReaderBookStatTotals,
        sessionTotals: () => (durationMs: 5000, chars: 0, active: true),
      );
      for (final String row in <String>['chapter', 'book']) {
        expect(
          find.byKey(ValueKey<String>('fushi_reader_stats_finish_$row')),
          findsNothing,
        );
      }
      await disposeSheet(tester);
    });

    testWidgets('主色块：够高时钉住不随内容滚，矮面板随滚；换位时不丢焦点', (WidgetTester tester) async {
      final Finder hero = find.byKey(
        const ValueKey<String>('fushi_reader_stats_hero'),
      );
      final Finder full = find.byKey(
        const ValueKey<String>('fushi_reader_stats_full'),
      );
      await pumpSheet(tester, height: 640);
      double top = tester.getTopLeft(hero).dy;
      await tester.ensureVisible(full);
      await tester.pump();
      expect(tester.getTopLeft(hero).dy, top);

      final Finder pauseIcon = find.byIcon(FushiIcons.pause);
      final FocusNode pause = Focus.of(tester.element(pauseIcon))
        ..requestFocus();
      await tester.pump();
      expect(pause.hasPrimaryFocus, isTrue);

      await pumpSheet(tester, height: 400);
      expect(tester.takeException(), isNull);
      expect(pause.hasPrimaryFocus, isTrue);
      await tester.ensureVisible(hero);
      await tester.pump();
      top = tester.getTopLeft(hero).dy;
      await tester.ensureVisible(full);
      await tester.pump();
      expect(tester.getTopLeft(hero).dy, lessThan(top));
      await disposeSheet(tester);
    });

    for (final (String name, ThemeData theme) in <(String, ThemeData)>[
      ('Fushi', ThemeData()),
      (
        'Apple',
        ThemeData(
          extensions: const <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off, glassDesign: true),
          ],
        ),
      ),
      (
        '墨水屏',
        ThemeData(
          extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(true)],
        ),
      ),
    ]) {
      testWidgets('$name 外观：三种口径、窄面板大字号都不溢出，暂停键 50', (
        WidgetTester tester,
      ) async {
        for (final ReaderStatsMedia media in ReaderStatsMedia.values) {
          for (final double scale in <double>[1, 2]) {
            await pumpSheet(
              tester,
              width: 320,
              height: 700,
              textScale: scale,
              theme: theme,
              media: media,
            );
            expect(tester.takeException(), isNull, reason: '$media ×$scale');
            expect(
              tester.getSize(
                find.byKey(const ValueKey<String>('fushi_reader_stats_pause')),
              ),
              const Size.square(50),
            );
            await disposeSheet(tester);
          }
        }
      });
    }

    testWidgets('暂停键与「打开完整记录」可被 Tab 焦点遍历到', (WidgetTester tester) async {
      await pumpSheet(tester);
      const ValueKey<String> pauseKey = ValueKey<String>(
        'fushi_reader_stats_pause',
      );
      const ValueKey<String> fullKey = ValueKey<String>(
        'fushi_reader_stats_full',
      );
      final Set<Key> reached = <Key>{};
      for (int i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final BuildContext? focused =
            FocusManager.instance.primaryFocus?.context;
        if (focused == null) continue;
        focused.visitAncestorElements((Element e) {
          final Key? k = e.widget.key;
          if (k == pauseKey || k == fullKey) {
            reached.add(k!);
            return false;
          }
          return true;
        });
      }
      expect(reached, containsAll(<Key>[pauseKey, fullKey]));
      await disposeSheet(tester);
    });

    testWidgets('本书近 7 天无阅读时显示空态而不是空图表', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderStatisticsSheet(
              sessionTotals: () => session,
              loadBookTotals: () async => kEmptyReaderBookStatTotals,
              progress: () => (
                chapterCurrent: null,
                chapterTotal: null,
                bookCurrent: null,
                bookTotal: null,
              ),
              onTogglePause: () {},
              onOpenFullRecords: () {},
              tick: const Duration(days: 1),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_week_empty')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await disposeSheet(tester);
    });

    // BUG-5051：loadBookTotals 失败曾是无人接的异步错误（`.then` 没有 onError）。
    testWidgets('本书累计读取失败：记错误日志、停在空态、不抛未处理异常', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final int before = ErrorLogService.instance.entries
          .where(
            (ErrorLogEntry e) =>
                e.source == 'ReaderStatisticsSheet.loadBookTotals',
          )
          .length;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderStatisticsSheet(
              sessionTotals: () => session,
              loadBookTotals: () async => throw StateError('db closed'),
              progress: () => (
                chapterCurrent: null,
                chapterTotal: null,
                bookCurrent: null,
                bookTotal: null,
              ),
              onTogglePause: () {},
              onOpenFullRecords: () {},
              tick: const Duration(days: 1),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(
        ErrorLogService.instance.entries
            .where(
              (ErrorLogEntry e) =>
                  e.source == 'ReaderStatisticsSheet.loadBookTotals',
            )
            .length,
        before + 1,
      );
      expect(
        find.byKey(const ValueKey<String>('fushi_reader_stats_week_empty')),
        findsOneWidget,
      );
      await disposeSheet(tester);
    });
  });
}
