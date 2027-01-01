/// 阅读器「统计」面板：小说阅读器、漫画阅读器与视频播放页共用同一件
/// （[ReaderStatsMedia]：书按字数、漫画按页数、视频按播放时间换单位，页头、色块、
/// 顺序完全一样）。外壳与其它阅读器面板同一个 [ReaderSideSheet]（一行标题 + ×）。
///
/// 自上而下（2027-01-01 面板重设计）：
///
///  1. 主色块 [ReaderPanelHero]：本次阅读 / 观看 · 计时态 + 实时秒表 + 暂停 / 继续键
///     （[ReaderStatisticsSheet.onTogglePause]，与状态行计时块同一入口
///     `ReaderStudyClockController.toggleManualPause`）+ 两个读数（字、字/时；漫画
///     页、页/时）。够高时钉在顶上不随内容滚，矮面板（手机横屏 / 半屏 sheet）随滚；
///  2. 阅读 / 观看位置：每行标签 + 百分比、进度条、「已读 / 总量」+「还需 X」（读口
///     [ReaderStatisticsSheet.progress]，与状态行同源）。估不出时间的行不写「还需」；
///  3. 今日：时长 / 量 / 查词 / 制卡，一张卡一排；
///  4. 近 7 天：柱上直接标数值、今天高亮，没有坐标轴；
///  5. 累计：时长 / 量；
///  6. 「打开完整记录」跳统计中心。
///
/// 账本只在 `StudyClock` 一本，本层不持有任何会话累计副本——会话读数是每秒采样
/// 的函数（同底部状态行）。今日 / 累计按**本书**身份从统一事实面 `loadStatFacts`
/// 切片（统计域 v92 纪律：展示只从 `StatFacts` 派生）。
///
/// 侧栏**不停表**：它不遮正文，正文照常可读；此前的居中对话框经
/// `ReaderStudyClockController.whilePaused` 停表（BUG-2208），那条纪律只对压着正文的弹层成立。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_audio/fushi_audio.dart' show StudySessionTotals;
import 'package:fushi_core/fushi_core.dart' show LookupMiningCounterRow;

import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheet;
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_stats_position.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart'
    show formatStatCharsAxis, formatStatDurationAxis;
import 'package:fushi/src/pages/implementations/stat_chart_entrance.dart';
import 'package:fushi/src/stats/stat_format.dart' show formatStatTime;
import 'package:fushi/src/pages/implementations/stat_trends.dart'
    show computeCph, kMinCphSampleMs;
import 'package:fushi/src/reader/reader_status_footer.dart'
    show readerProgressRatio, readingCharsPerHour;
import 'package:fushi_engine/stats/stat_facts.dart'
    show StatFact, statFactBelongsToBook;
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_counter_text.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiDividerControl;
import 'package:fushi/src/reader/reader_panel_skin.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

export 'package:fushi/src/reader/reader_stats_position.dart';

/// 本书某个统计日的阅读量（迷你柱状图的一根柱子）。
typedef ReaderBookDayStat = ({String dateKey, int chars, int ms});

/// 本书的今日 / 累计阅读量（字数 + 毫秒）+ 今日查词 / 制卡数 + 近 7 天逐日序列。
///
/// [last7Days] 恰 7 项、按日期升序、末项是今天（[StatWindow.lastDayKeys]），没读
/// 的日子补 0——图表横轴不会因为断读而少柱。空态（[kEmptyReaderBookStatTotals]）
/// 为空表，表示「还没加载」。
typedef ReaderBookStatTotals = ({
  int todayChars,
  int todayMs,
  int todayLookups,
  int todayCards,
  int allChars,
  int allMs,
  int todayPages,
  int allPages,
  List<ReaderBookDayStat> last7Days,
});

const ReaderBookStatTotals kEmptyReaderBookStatTotals = (
  todayChars: 0,
  todayMs: 0,
  todayLookups: 0,
  todayCards: 0,
  allChars: 0,
  allMs: 0,
  todayPages: 0,
  allPages: 0,
  last7Days: <ReaderBookDayStat>[],
);

/// 从阅读域日面事实里切出**本书**的今日 / 累计。身份优先 `mediaKey == bookKey`；
/// legacy 无身份行按 title 回退（与阅读统计页的按书分组同一规则）。
///
/// [counters] 是 per-book 查词 / 制卡计数面（`lookup_mining_counters`），只取今日；
/// 身份优先 `bookKey`，`bookKey` 为空的旧行（该列是后补的 `withDefault('')`）按
/// title 回退——与 [dailyBooks] 同一口径。
ReaderBookStatTotals summarizeReaderBookStats(
  Iterable<StatFact> dailyBooks, {
  Iterable<LookupMiningCounterRow> counters = const <LookupMiningCounterRow>[],
  required String bookKey,
  required String? title,
  required StatWindow window,
}) {
  int todayChars = 0;
  int todayMs = 0;
  int allChars = 0;
  int allMs = 0;
  int todayPages = 0;
  int allPages = 0;
  // 近 7 天逐日累加：与「今日」同一个 [StatWindow]（同一锚时刻、同一统计日边界），
  // 跨午夜打开侧栏时柱子与今日卡不会落在两个时刻上（BUG-2219 同款纪律）。
  final List<String> weekKeys = window.lastDayKeys(7);
  final Map<String, ({int chars, int ms})> week =
      <String, ({int chars, int ms})>{
        for (final String key in weekKeys) key: (chars: 0, ms: 0),
      };
  for (final StatFact f in dailyBooks) {
    if (!statFactBelongsToBook(f, bookKey: bookKey, title: title)) continue;
    allChars += f.chars;
    allMs += f.ms;
    allPages += f.pages;
    if (window.isToday(f.dateKey)) {
      todayChars += f.chars;
      todayMs += f.ms;
      todayPages += f.pages;
    }
    final ({int chars, int ms})? day = week[f.dateKey];
    if (day != null) {
      week[f.dateKey] = (chars: day.chars + f.chars, ms: day.ms + f.ms);
    }
  }
  int todayLookups = 0;
  int todayCards = 0;
  for (final LookupMiningCounterRow c in counters) {
    final bool mine = c.bookKey.isNotEmpty
        ? c.bookKey == bookKey
        : (title != null && title.isNotEmpty && c.title == title);
    if (!mine || !window.isToday(c.dateKey)) continue;
    todayLookups += c.lookupCount;
    todayCards += c.mineCount;
  }
  return (
    todayChars: todayChars,
    todayMs: todayMs,
    todayLookups: todayLookups,
    todayCards: todayCards,
    allChars: allChars,
    allMs: allMs,
    todayPages: todayPages,
    allPages: allPages,
    last7Days: List<ReaderBookDayStat>.unmodifiable(<ReaderBookDayStat>[
      for (final String key in weekKeys)
        (dateKey: key, chars: week[key]!.chars, ms: week[key]!.ms),
    ]),
  );
}

/// 预计读完所需毫秒：剩余字数 ÷ 速度（字/时）。速度 ≤ 0 或剩余未知时 null。
int? estimateFinishMs({required int? remainingChars, required double? cph}) {
  if (remainingChars == null || cph == null || cph <= 0) return null;
  if (remainingChars <= 0) return 0;
  return (remainingChars / cph * 3600000).round();
}

/// 预计读完用的速度：本次会话样本够（≥ 1 分钟且有字数）用会话速度，否则退到本书
/// 累计速度；都没有 → null（显示「—」）。
double? readerFinishCph({
  required StudySessionTotals session,
  required ReaderBookStatTotals book,
}) {
  final double? sessionCph = session.chars > 0
      ? computeCph(session.chars, session.durationMs)
      : null;
  if (sessionCph != null && sessionCph > 0) return sessionCph;
  final double? allCph = computeCph(book.allChars, book.allMs);
  return (allCph != null && allCph > 0) ? allCph : null;
}

/// 今日 / 累计卡的速度文案（BUG-2218）：与统计页同一口径 [computeCph]（最小样本
/// [kMinCphSampleMs]），样本不足显示与统计页一致的 `—`，不再把几十秒的脏样本外推成
/// 爆表数字。会话卡是实时秒表，仍走 [readingCharsPerHour] 开局即显 `0`。
String readerBookSpeedLabel(int chars, int ms) {
  final double? cph = computeCph(chars, ms);
  return cph == null ? '—' : '${cph.round()}';
}

/// `h:mm:ss`（恒带小时位，与 Hoshi 一致）。
String formatStatClock(int ms) {
  final int total = ms <= 0 ? 0 : ms ~/ 1000;
  final int h = total ~/ 3600;
  final int m = (total % 3600) ~/ 60;
  final int s = total % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// 千分位整数（`12,640`）。统计侧栏里的字数都走这里，与样稿一致；不引入 intl
/// 的 locale 分隔符差异——阅读面读数用固定逗号。
String formatGroupedInt(int n) {
  final String digits = n.abs().toString();
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return n < 0 ? '-$out' : out.toString();
}

/// 剩余字数：总数 − 已读，任一未知 → null。
int? readerRemainingChars({required int? current, required int? total}) {
  if (current == null || total == null) return null;
  return (total - current).clamp(0, total);
}

/// 漫画预计读完用的「每页毫秒」：本次会话样本够（≥ [kMinCphSampleMs] 且翻过页）用
/// 会话速度，否则退到本书累计；都没有 → null（显示「—」）。
double? mangaMsPerPage({
  required StudySessionTotals session,
  required int sessionPages,
  required ReaderBookStatTotals book,
}) {
  if (sessionPages > 0 && session.durationMs >= kMinCphSampleMs) {
    return session.durationMs / sessionPages;
  }
  if (book.allPages > 0 && book.allMs >= kMinCphSampleMs) {
    return book.allMs / book.allPages;
  }
  return null;
}

/// 每小时页数（漫画会话读数）；样本不足 1 分钟或没翻页 → 0（同 [readingCharsPerHour]
/// 开局即显 0 的口径）。
int readingPagesPerHour({required int pages, required int durationMs}) {
  if (pages <= 0 || durationMs < kMinCphSampleMs) return 0;
  return (pages * 3600000 / durationMs).round();
}

/// 视频本集剩余的真实时长：剩余片长 ÷ 倍速。任一未知 → null。
int? videoRemainingMs({
  required int? positionMs,
  required int? durationMs,
  double speed = 1,
}) {
  if (positionMs == null || durationMs == null || durationMs <= 0) return null;
  final int left = (durationMs - positionMs).clamp(0, durationMs);
  return (left / (speed > 0 ? speed : 1)).round();
}

/// 内容区至少这么高时主色块钉在顶上；更矮（手机横屏、半屏 sheet）时它随内容一起
/// 滚，不把下面的卡片挤没。
const double kReaderStatsPinnedHeroMinHeight = 480;

class ReaderStatisticsSheet extends StatefulWidget {
  const ReaderStatisticsSheet({
    super.key,
    required this.sessionTotals,
    required this.loadBookTotals,
    required this.progress,
    required this.onTogglePause,
    required this.onOpenFullRecords,
    this.media = ReaderStatsMedia.book,
    this.sessionPages,
    this.playbackSpeed,
    this.onClose,
    this.tick = const Duration(seconds: 1),
  });

  /// 学习面口径（见 [ReaderStatsMedia]）。
  final ReaderStatsMedia media;

  /// 本次会话页数读口（漫画；`StudyClock.sessionPages`）。null = 0。
  final int Function()? sessionPages;

  /// 当前倍速读口（视频；本集剩余按它折成真实时长）。null = 1×。
  final double Function()? playbackSpeed;

  /// 页头 ×。null = 关掉自己所在的路由（小说 / 漫画的侧栏路由）；视频面板是页内
  /// 浮层、没有自己的路由，由宿主传。
  final VoidCallback? onClose;

  /// 会话累计读口（每 [tick] 采样一次，账本在 StudyClock）。
  final StudySessionTotals Function() sessionTotals;

  /// 本书今日 / 累计（从统一事实面加载，进侧栏时读一次）。
  final Future<ReaderBookStatTotals> Function() loadBookTotals;

  /// 位置读口（每 [tick] 采样，翻页 / 播放后侧栏里的进度跟着走）。两行的含义随
  /// [media]：书 = 本章 / 全书字数；漫画 = 本章页（当前页从 1 起）/ 章序；视频 =
  /// 本集播放位置毫秒 / 集序（从 1 起）。
  final ReaderPositionSnapshot Function() progress;

  /// 暂停 / 继续手动计时（与状态行计时块同一入口）。
  final VoidCallback onTogglePause;

  /// 「打开完整记录」→ 统计中心。
  final VoidCallback onOpenFullRecords;

  final Duration tick;

  @override
  State<ReaderStatisticsSheet> createState() => _ReaderStatisticsSheetState();
}

class _ReaderStatisticsSheetState extends State<ReaderStatisticsSheet>
    with StateResourceScope<ReaderStatisticsSheet> {
  ReaderBookStatTotals? _book;
  Object? _lastSnapshot;

  /// 面板高度跨过 [kReaderStatsPinnedHeroMinHeight]（拖高 sheet）时主色块换位置，
  /// 状态与焦点跟着走。
  final GlobalKey _heroKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    // 会话 / 位置读数按秒采样，但只在秒 / 字数 / 计时态 / 位置变了才重建
    // （暂停且不翻页时零重建）。
    ownTimer(
      Timer.periodic(widget.tick, (_) {
        if (!mounted) return;
        final StudySessionTotals s = widget.sessionTotals();
        final ReaderPositionSnapshot p = widget.progress();
        final Object snap = (
          seconds: s.durationMs ~/ 1000,
          chars: s.chars,
          pages: widget.sessionPages?.call() ?? 0,
          active: s.active,
          chapter: p.chapterCurrent,
          chapterTotal: p.chapterTotal,
          book: p.bookCurrent,
        );
        if (snap == _lastSnapshot) return;
        setState(() => _lastSnapshot = snap);
      }),
    );
    // 读失败（库被关 / 查询异常）不能成为无人接的异步错误：记进错误日志，今日 /
    // 累计停在空态，侧栏其余实时读数照常（BUG-5051）。
    unawaited(
      widget.loadBookTotals().then(
        (ReaderBookStatTotals totals) {
          if (mounted) setState(() => _book = totals);
        },
        onError: (Object error, StackTrace stack) {
          ErrorLogService.instance.log(
            'ReaderStatisticsSheet.loadBookTotals',
            error,
            stack,
          );
        },
      ),
    );
  }

  /// 本次会话 hero 下挂的两个读数：书 / 视频 = 字数 + 字时（视频是字幕字数）；漫画 =
  /// 页数 + 页时。
  List<_Reading> _sessionReadings(StudySessionTotals session) {
    if (widget.media == ReaderStatsMedia.manga) {
      final int pages = widget.sessionPages?.call() ?? 0;
      return <_Reading>[
        (
          key: 'fushi_reader_stats_session_pages',
          value: formatGroupedInt(pages),
          unit: t.stat_format_pages(n: '').trim(),
        ),
        (
          key: 'fushi_reader_stats_session_pph',
          value: formatGroupedInt(
            readingPagesPerHour(pages: pages, durationMs: session.durationMs),
          ),
          unit: t.reader_stats_pages_per_hour(n: '').trim(),
        ),
      ];
    }
    return <_Reading>[
      (
        key: 'fushi_reader_stats_session_chars',
        value: formatGroupedInt(session.chars),
        unit: t.stat_format_chars(n: '').trim(),
      ),
      (
        key: 'fushi_reader_stats_session_cph',
        value: formatGroupedInt(
          readingCharsPerHour(
            chars: session.chars,
            durationMs: session.durationMs,
          ),
        ),
        unit: t.reader_stats_chars_per_hour(n: '').trim(),
      ),
    ];
  }

  /// 位置卡的行（书：本章 / 全书字数；漫画：本章页 / 章序；视频：本集时间 / 集序）。
  /// 漫画 / 视频的第二行总数 ≤ 1（单章、单集）时不画——「1 / 1」没有信息量；它们没有
  /// 可信的预计时间，[_PositionSpec.remainingMs] 留 null，不写「还需」。
  List<_PositionSpec> _positionRows(
    StudySessionTotals session,
    ReaderBookStatTotals book,
    ReaderPositionSnapshot pos,
  ) {
    switch (widget.media) {
      case ReaderStatsMedia.book:
        final double? cph = readerFinishCph(session: session, book: book);
        int? remaining(int? current, int? total) => estimateFinishMs(
          remainingChars: readerRemainingChars(current: current, total: total),
          cph: cph,
        );
        return <_PositionSpec>[
          (
            label: t.reader_stats_position_chapter,
            current: pos.chapterCurrent,
            total: pos.chapterTotal,
            keySuffix: 'chapter',
            text: _charsProgress,
            remainingMs: remaining(pos.chapterCurrent, pos.chapterTotal),
          ),
          (
            label: t.reader_stats_position_book,
            current: pos.bookCurrent,
            total: pos.bookTotal,
            keySuffix: 'book',
            text: _charsProgress,
            remainingMs: remaining(pos.bookCurrent, pos.bookTotal),
          ),
        ];
      case ReaderStatsMedia.manga:
        final double? msPerPage = mangaMsPerPage(
          session: session,
          sessionPages: widget.sessionPages?.call() ?? 0,
          book: book,
        );
        // 当前页还没翻走，本章剩余 = 总页数 − 当前页 + 1。
        final int? current = pos.chapterCurrent;
        final int? total = pos.chapterTotal;
        final int? pagesLeft = current == null || total == null
            ? null
            : (total - current + 1).clamp(0, total);
        return <_PositionSpec>[
          (
            label: t.reader_stats_position_chapter,
            current: current,
            total: total,
            keySuffix: 'chapter',
            text: (int c, int n) => t.reader_stats_position_progress_pages(
              current: formatGroupedInt(c),
              total: formatGroupedInt(n),
            ),
            remainingMs: pagesLeft == null || msPerPage == null
                ? null
                : (pagesLeft * msPerPage).round(),
          ),
          if ((pos.bookTotal ?? 0) > 1)
            (
              label: t.reader_stats_position_chapters,
              current: pos.bookCurrent,
              total: pos.bookTotal,
              keySuffix: 'book',
              text: (int c, int n) => t.reader_stats_position_progress_chapters(
                current: '$c',
                total: '$n',
              ),
              remainingMs: null,
            ),
        ];
      case ReaderStatsMedia.video:
        return <_PositionSpec>[
          (
            label: t.video_stats_position_episode,
            current: pos.chapterCurrent,
            total: pos.chapterTotal,
            keySuffix: 'chapter',
            text: (int c, int n) =>
                '${formatStatClock(c)} / ${formatStatClock(n)}',
            remainingMs: videoRemainingMs(
              positionMs: pos.chapterCurrent,
              durationMs: pos.chapterTotal,
              speed: widget.playbackSpeed?.call() ?? 1,
            ),
          ),
          if ((pos.bookTotal ?? 0) > 1)
            (
              label: t.video_stats_position_series,
              current: pos.bookCurrent,
              total: pos.bookTotal,
              keySuffix: 'book',
              text: (int c, int n) =>
                  t.video_stats_position_episodes(current: '$c', total: '$n'),
              remainingMs: null,
            ),
        ];
    }
  }

  static String _charsProgress(int current, int total) =>
      t.reader_stats_position_progress(
        current: formatGroupedInt(current),
        total: formatGroupedInt(total),
      );

  /// 今日 / 累计卡的「量」那一格：书 = 字数；漫画 = 页数；视频 = 字幕字数。
  _Metric _amountMetric({
    required int chars,
    required int pages,
    required String key,
  }) => switch (widget.media) {
    ReaderStatsMedia.book => (
      label: t.stat_metric_chars,
      value: formatGroupedInt(chars),
      key: key,
    ),
    ReaderStatsMedia.manga => (
      label: t.stat_metric_pages,
      value: formatGroupedInt(pages),
      key: key,
    ),
    ReaderStatsMedia.video => (
      label: t.stat_metric_subtitle_chars,
      value: formatGroupedInt(chars),
      key: key,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final StudySessionTotals session = widget.sessionTotals();
    final ReaderBookStatTotals book = _book ?? kEmptyReaderBookStatTotals;
    final ReaderPositionSnapshot pos = widget.progress();
    final bool video = widget.media == ReaderStatsMedia.video;
    final Widget hero = KeyedSubtree(
      key: _heroKey,
      child: readerPanelStagger(
        0,
        _SessionHero(
          session: session,
          title: video
              ? t.video_stats_session_title
              : t.reader_stats_session_title,
          readings: _sessionReadings(session),
          onTogglePause: widget.onTogglePause,
        ),
      ),
    );
    // 每块内容是一个错峰进场项：侧栏滑入的同时卡片自上而下依次浮起。
    final List<Widget> blocks = <Widget>[
      _StatsGroup(
        title: video ? t.video_stats_position : t.reader_stats_position,
        padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
        first: true,
        child: _PositionRows(rows: _positionRows(session, book, pos)),
      ),
      _StatsGroup(
        key: const ValueKey<String>('fushi_reader_stats_today'),
        title: t.stat_today,
        child: _MetricCells(
          singleRow: true,
          metrics: <_Metric>[
            (
              label: t.stat_metric_time,
              value: formatStatTime(book.todayMs),
              key: 'fushi_reader_stats_today_time',
            ),
            _amountMetric(
              chars: book.todayChars,
              pages: book.todayPages,
              key: 'fushi_reader_stats_today_chars',
            ),
            (
              label: t.stat_lookup,
              value: '${book.todayLookups}',
              key: 'fushi_reader_stats_today_lookups',
            ),
            (
              label: t.stat_mined,
              value: '${book.todayCards}',
              key: 'fushi_reader_stats_today_cards',
            ),
          ],
        ),
      ),
      _StatsGroup(
        title: t.reader_stats_last_7_days,
        // 书按字数画；漫画 / 视频的字数稀疏（只有 OCR / 字幕才有），按时长画。
        child: _WeekChart(
          days: book.last7Days,
          byTime: widget.media != ReaderStatsMedia.book,
        ),
      ),
      _StatsGroup(
        key: const ValueKey<String>('fushi_reader_stats_all'),
        title: video ? t.video_stats_video_total : t.reader_stats_book_total,
        child: _MetricCells(
          metrics: <_Metric>[
            (
              label: t.stat_metric_time,
              value: formatStatTime(book.allMs),
              key: 'fushi_reader_stats_all_time',
            ),
            _amountMetric(
              chars: book.allChars,
              pages: book.allPages,
              key: 'fushi_reader_stats_all_chars',
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FushiPressScale(
            child: FushiTextButton.icon(
              key: const ValueKey<String>('fushi_reader_stats_full'),
              onPressed: widget.onOpenFullRecords,
              icon: const FushiIcon(FushiIcons.chevronRight, size: 18),
              iconAlignment: IconAlignment.end,
              label: Text(t.reader_stats_full_records_open),
            ),
          ),
        ),
      ),
    ];
    return ReaderSideSheet(
      title: t.media_stats_title,
      scrollable: false,
      onClose: widget.onClose ?? () => Navigator.of(context).maybePop(),
      child: FushiEntranceScope(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool pinned =
                constraints.maxHeight >= kReaderStatsPinnedHeroMinHeight;
            final Widget scroll = SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                kReaderPanelInset,
                pinned ? 0 : 4,
                kReaderPanelInset,
                24,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (!pinned) ...<Widget>[hero, const SizedBox(height: 12)],
                  for (final (int i, Widget block) in blocks.indexed)
                    readerPanelStagger(i + 1, block),
                ],
              ),
            );
            if (!pinned) return scroll;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    kReaderPanelInset,
                    4,
                    kReaderPanelInset,
                    12,
                  ),
                  child: hero,
                ),
                Expanded(child: scroll),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 一组：小标题 + 中性卡。
class _StatsGroup extends StatelessWidget {
  const _StatsGroup({
    super.key,
    required this.title,
    required this.child,
    this.padding = const EdgeInsets.fromLTRB(14, 12, 14, 12),
    this.first = false,
  });

  final String title;
  final Widget child;
  final EdgeInsets padding;

  /// 第一组离主色块近一点。
  final bool first;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      ReaderPanelSectionLabel(
        title,
        padding: EdgeInsets.fromLTRB(4, first ? 4 : 16, 4, 7),
      ),
      ReaderPanelCard(padding: padding, child: child),
    ],
  );
}

/// 主色块下挂的一个读数（值 + 单位）。
typedef _Reading = ({String key, String value, String unit});

/// 本次阅读主色块：计时态 + 秒表 + 形状变形的暂停 / 继续键，下挂两个读数。
///
/// 颜色全部取当前主题，歌词模式注入的封面取色主题照样生效。
class _SessionHero extends StatelessWidget {
  const _SessionHero({
    required this.session,
    required this.title,
    required this.readings,
    required this.onTogglePause,
  });

  final StudySessionTotals session;
  final String title;
  final List<_Reading> readings;
  final VoidCallback onTogglePause;

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = context.fushiType;
    final Color fg = ReaderPanelHero.foregroundOf(context);
    final Color secondary = ReaderPanelHero.secondaryOf(context);
    final String state = session.active
        ? t.reader_stats_clock_running
        : t.reader_stats_clock_paused;
    return ReaderPanelHero(
      key: const ValueKey<String>('fushi_reader_stats_hero'),
      headline: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: <Widget>[...previous, if (current != null) current],
            ),
            child: Text(
              '$title · $state',
              key: ValueKey<String>(
                'fushi_reader_stats_state_${session.active}',
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: type.bodySmall.copyWith(color: secondary),
            ),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: FushiCounterText(
              formatStatClock(session.durationMs),
              key: const ValueKey<String>('fushi_reader_stats_clock'),
              style: type.displaySmall.copyWith(
                color: fg,
                fontWeight: FontWeight.w700,
                height: 1.15,
              ),
            ),
          ),
        ],
      ),
      trailing: Semantics(
        identifier: 'fushi.reader.stats.toggle_pause',
        child: _SessionPauseButton(
          key: const ValueKey<String>('fushi_reader_stats_pause'),
          active: session.active,
          onPressed: onTogglePause,
        ),
      ),
      footer: <Widget>[
        // 两个读数挨着排（不两端对齐）；大字号放不下就折行。
        Wrap(
          spacing: 26,
          runSpacing: 4,
          children: <Widget>[
            for (final _Reading r in readings)
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: <Widget>[
                    FushiCounterText(
                      r.value,
                      key: ValueKey<String>(r.key),
                      style: type.titleLarge.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      r.unit,
                      style: type.bodySmall.copyWith(color: secondary),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// 暂停 / 继续键。M3E：primary 实色按钮，计时中为圆角方、暂停时变形为圆
/// （与有声书播放键同一套 M3E 形状变形语汇）；Apple：强调色实心圆按钮。
class _SessionPauseButton extends StatelessWidget {
  const _SessionPauseButton({
    super.key,
    required this.active,
    required this.onPressed,
  });

  static const double _size = 50;

  final bool active;
  final VoidCallback onPressed;

  String get _tooltip =>
      active ? t.reader_stats_clock_pause : t.reader_stats_clock_resume;

  IconData get _icon => active ? FushiIcons.pause : FushiIcons.play;

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: _buildMaterial,
    apple: (_) => FushiPressScale(
      child: FushiIconButtonControl.filled(
        icon: FushiIcon(_icon, fill: 1),
        constraints: const BoxConstraints.tightFor(width: _size, height: _size),
        tooltip: _tooltip,
        onPressed: onPressed,
      ),
    ),
  );

  Widget _buildMaterial(BuildContext context) {
    final String tooltip = _tooltip;
    final IconData icon = _icon;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Widget glyph = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      transitionBuilder: (Widget child, Animation<double> a) => ScaleTransition(
        scale: a,
        child: FadeTransition(opacity: a, child: child),
      ),
      child: FushiIcon(
        icon,
        key: ValueKey<IconData>(icon),
        color: cs.onPrimary,
        size: 26,
        fill: 1,
      ),
    );
    return FushiPressScale(
      child: FushiTooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: tooltip,
          child: TweenAnimationBuilder<double>(
            // 0 = 圆角方（计时中），1 = 圆（已暂停）；回弹曲线给出 spring 感，
            // 减弱动态效果 / 墨水屏下时长归零即瞬时到位。
            tween: Tween<double>(end: active ? 0 : 1),
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.release,
            builder: (BuildContext context, double pill, Widget? child) {
              final OutlinedBorder shape = FushiMorphBorder(
                radius: 17,
                startPill: pill,
                endPill: pill,
              );
              return SizedBox.square(
                dimension: _size,
                child: DecoratedBox(
                  decoration: ShapeDecoration(color: cs.primary, shape: shape),
                  child: Material(
                    type: MaterialType.transparency,
                    shape: shape,
                    clipBehavior: Clip.antiAlias,
                    child: child,
                  ),
                ),
              );
            },
            child: InkWell(
              onTap: onPressed,
              child: Center(child: glyph),
            ),
          ),
        ),
      ),
    );
  }
}

/// 位置卡的一行：标签 + 当前 / 总数 + 「当前 / 总数」文案的格式化（单位随媒体）+
/// 预计还需时长（null = 估不出，不显示）。
typedef _PositionSpec = ({
  String label,
  int? current,
  int? total,
  String keySuffix,
  String Function(int current, int total) text,
  int? remainingMs,
});

class _PositionRows extends StatelessWidget {
  const _PositionRows({required this.rows});

  final List<_PositionSpec> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      for (final (int i, _PositionSpec row) in rows.indexed) ...<Widget>[
        if (i > 0) const FushiDividerControl(height: 1),
        _PositionRow(row),
      ],
    ],
  );
}

/// 位置一行：`本章 … 92%` / 进度条 / `6,038 / 6,596 字 … 还需 1 分钟`。两行的百分比
/// 同一字级：并排比较的读数字号不一会被读成「排版出错」（2026-10-09 反馈）。
class _PositionRow extends StatelessWidget {
  const _PositionRow(this.row);

  final _PositionSpec row;

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = context.fushiType;
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final double? ratio = readerProgressRatio(
      current: row.current,
      total: row.total,
    );
    final int? remainingMs = row.remainingMs;
    final TextStyle small = type.bodySmall.copyWith(
      color: roles.secondaryLabel,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Expanded(
                child: Text(
                  row.label,
                  style: type.bodyMedium.copyWith(color: roles.label),
                ),
              ),
              const SizedBox(width: 12),
              FushiCounterText(
                ratio == null ? '—' : '${(ratio * 100).round()}%',
                key: ValueKey<String>(
                  'fushi_reader_stats_${row.keySuffix}_pct',
                ),
                style: _valueStyle(context),
              ),
            ],
          ),
          const SizedBox(height: 7),
          // 平直条：两行叠在一张小卡里，波浪会抢过数字（设计稿）。
          FushiLinearProgressIndicator(
            key: ValueKey<String>('fushi_reader_stats_${row.keySuffix}_bar'),
            value: ratio ?? 0,
            minHeight: 5,
            wavy: false,
            // 墨水屏的 secondaryContainer 就是纸色，轨道会看不见。
            backgroundColor: isEinkTheme(context)
                ? roles.accent.withValues(alpha: 0.3)
                : null,
            borderRadius: const BorderRadius.all(Radius.circular(3)),
            semanticsLabel: row.label,
            semanticsValue: ratio == null ? null : '${(ratio * 100).round()}%',
          ),
          const SizedBox(height: 6),
          // 大字号 / 长译文一行放不下时「还需」折到下一行。
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            children: <Widget>[
              Text(
                ratio == null ? '—' : row.text(row.current!, row.total!),
                key: ValueKey<String>(
                  'fushi_reader_stats_${row.keySuffix}_text',
                ),
                style: small,
              ),
              if (remainingMs != null)
                Text(
                  t.reader_stats_time_left(time: formatStatTime(remainingMs)),
                  key: ValueKey<String>(
                    'fushi_reader_stats_finish_${row.keySuffix}',
                  ),
                  style: small,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 卡内读数（百分比 / 今日 / 累计）的字样。
TextStyle _valueStyle(BuildContext context) =>
    context.fushiType.titleMedium.copyWith(
      color: FushiRoleColors.of(context).label,
      fontWeight: FontWeight.w700,
      height: 1.3,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );

/// 一个指标：读数 + 标签，[key] 挂在读数 Text 上（测试 / 探针用）。
typedef _Metric = ({String label, String value, String key});

/// 一张卡里的几个指标。[singleRow] 时按各自自然宽排成一行、两端对齐（今日四格）；
/// 一行真放不下（大字号、长译文）或不要求单行（累计两格）时排成等宽两列。
class _MetricCells extends StatelessWidget {
  const _MetricCells({required this.metrics, this.singleRow = false});

  static const double _gap = 12;

  final List<_Metric> metrics;
  final bool singleRow;

  @override
  Widget build(BuildContext context) {
    final TextStyle value = _valueStyle(context);
    final TextStyle label = context.fushiType.bodySmall.copyWith(
      color: FushiRoleColors.of(context).secondaryLabel,
    );
    Widget cell(_Metric m) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            m.value,
            key: ValueKey<String>(m.key),
            maxLines: 1,
            style: value,
          ),
        ),
        Text(m.label, style: label),
      ],
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (singleRow &&
            _naturalWidth(context, value, label) <= constraints.maxWidth) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[for (final _Metric m in metrics) cell(m)],
          );
        }
        return Column(
          children: <Widget>[
            for (int i = 0; i < metrics.length; i += 2) ...<Widget>[
              if (i > 0) const SizedBox(height: _gap),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: cell(metrics[i])),
                  const SizedBox(width: _gap),
                  Expanded(
                    child: i + 1 < metrics.length
                        ? cell(metrics[i + 1])
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  /// 各格自然宽之和 + 最小间距。
  double _naturalWidth(BuildContext context, TextStyle value, TextStyle label) {
    final TextStyle base = DefaultTextStyle.of(context).style;
    final TextPainter painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    double widthOf(String text, TextStyle style) {
      painter
        ..text = TextSpan(text: text, style: base.merge(style))
        ..layout();
      return painter.width;
    }

    double total = _gap * (metrics.length - 1);
    for (final _Metric m in metrics) {
      total += math
          .max(widthOf(m.value, value), widthOf(m.label, label))
          .ceilToDouble();
    }
    painter.dispose();
    return total;
  }
}

/// 近 7 天迷你柱状图：七根柱子，柱上直接标数值、没数据的日子只留一道底线，末柱是
/// 今天（[ReaderBookStatTotals] 的约定）用强调色。没有坐标轴；柱高进场走
/// [StatChartEntrance]（减弱动态效果时直接到位）。
class _WeekChart extends StatelessWidget {
  const _WeekChart({required this.days, this.byTime = false});

  static const double _maxBarHeight = 58;
  static const double _minBarHeight = 3;
  static const double _barWidth = 24;

  final List<ReaderBookDayStat> days;

  /// 按时长画（漫画 / 视频）；false = 按字数（书）。
  final bool byTime;

  int _valueOf(ReaderBookDayStat d) => byTime ? d.ms : d.chars;

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = context.fushiType;
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final int peak = days.fold<int>(
      0,
      (int m, ReaderBookDayStat d) => math.max(m, _valueOf(d)),
    );
    if (peak <= 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          t.stat_no_data,
          key: const ValueKey<String>('fushi_reader_stats_week_empty'),
          textAlign: TextAlign.center,
          style: type.bodyMedium.copyWith(color: roles.secondaryLabel),
        ),
      );
    }
    return StatChartEntrance(
      key: const ValueKey<String>('fushi_reader_stats_week_chart'),
      replayKey: Object.hashAll(days.map(_valueOf)),
      builder: (BuildContext context, double progress) => Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          for (final (int i, ReaderBookDayStat d) in days.indexed) ...<Widget>[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: _bar(
                context,
                d,
                today: i == days.length - 1,
                height: math.max(
                  _minBarHeight,
                  _valueOf(d) / peak * _maxBarHeight * progress,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _bar(
    BuildContext context,
    ReaderBookDayStat day, {
    required bool today,
    required double height,
  }) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final Radius top = Radius.circular(
      ReaderPanelSkin.of(context).chartBarRadius,
    );
    final bool eink = isEinkTheme(context);
    final int value = _valueOf(day);
    final TextStyle style = context.fushiType.labelSmall.copyWith(
      color: today ? roles.label : roles.secondaryLabel,
      fontWeight: today ? FontWeight.w700 : null,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    Widget label(String text, {Key? key}) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(text, key: key, maxLines: 1, style: style),
    );
    return MergeSemantics(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (value > 0) ...<Widget>[
            label(
              byTime
                  ? formatStatDurationAxis(value)
                  : formatStatCharsAxis(value),
              key: ValueKey<String>('fushi_reader_stats_week_${day.dateKey}'),
            ),
            const SizedBox(height: 3),
          ],
          Container(
            width: _barWidth,
            height: height,
            decoration: BoxDecoration(
              // 今天实心；其余日子用淡一档的强调色，墨水屏没有中间色，画成空心。
              color: today
                  ? roles.accent
                  : eink
                  ? null
                  : roles.accent.withValues(alpha: 0.5),
              border: eink && !today ? Border.all(color: roles.accent) : null,
              borderRadius: BorderRadius.vertical(
                top: top,
                bottom: const Radius.circular(3),
              ),
            ),
          ),
          const SizedBox(height: 6),
          label(today ? t.home_today : _monthDay(day.dateKey)),
        ],
      ),
    );
  }

  /// `2026-12-30` → `12-30`。
  static String _monthDay(String dateKey) =>
      dateKey.length >= 10 ? dateKey.substring(5) : dateKey;
}
