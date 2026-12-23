import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_study_stats.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_source_review_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_study_session.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheetSide, showReaderSideSheet;
import 'package:fushi/src/reader/reader_statistics_sheet.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:material_ui/material_ui.dart';

/// 统计侧栏接线向页面要的东西：页面还在不在、弹侧栏的 context、正文页数与书名、
/// 计时键换图标时重建，以及「打开完整记录」去统计中心（全页路由归页面装配）。
abstract interface class MangaStatisticsHost {
  /// 页面还挂着（`State.mounted`）。
  bool get statsHostAlive;

  /// 弹统计侧栏用的 context。
  BuildContext get statsHostContext;

  /// 当前正文的页数（没装好为 0）。
  int get statsHostPageCount;

  /// 书行标题（统计身份同口径的 raw 标题；没装好为 null）。
  String? get statsHostBookTitle;

  /// 学习计时暂停态变了：重建（控制条计时键换图标）。
  void statsHostChanged();

  /// 打开统计中心（阅读 tab）。
  Future<void> statsHostOpenStatisticsCenter();
}

/// 学习计时手动暂停与统计侧栏（对齐小说阅读器 chrome.part 的同名入口）：位置快照、
/// 本书今日 / 累计、侧栏本体与「打开完整记录」。
class MangaStatisticsController {
  MangaStatisticsController({
    required MangaStatisticsHost host,
    required MangaStudySession study,
    required MangaChapterLoader loader,
    required MangaReaderNavigator navigator,
    required MangaSourceReviewController review,
    required FushiDatabase database,
    required String bookKey,
  }) : _host = host,
       _study = study,
       _loader = loader,
       _nav = navigator,
       _review = review,
       _database = database,
       _bookKey = bookKey;

  final MangaStatisticsHost _host;
  final MangaStudySession _study;
  final MangaChapterLoader _loader;
  final MangaReaderNavigator _nav;
  final MangaSourceReviewController _review;
  final FushiDatabase _database;
  final String _bookKey;

  /// 手动暂停 / 继续学习计时（[MangaStudySession.toggleManualPause]，切后台期间点
  /// 「继续」只清旗、回前台再起表）。随后重建让控制条计时键换图标；统计侧栏按秒
  /// 采样 `sessionTotals().active` 自己跟上。
  void toggleManualPause() {
    _study.toggleManualPause();
    _host.statsHostChanged();
  }

  /// 统计侧栏位置读口（见 [mangaStatsPosition]）。
  ReaderPositionSnapshot positionSnapshot() {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    return mangaStatsPosition(
      currentPage: _nav.currentPage,
      pageCount: _host.statsHostPageCount,
      chapterIndex: entry == null ? -1 : _loader.shelfChapterIndex,
      chapterCount: entry?.chapters.length ?? 0,
    );
  }

  /// 本书今日 / 累计：只经统一事实面 `loadStatFacts`（统计域 v92 读取纪律），身份
  /// 与时钟的 `mediaKey` 同为 bookKey。
  Future<ReaderBookStatTotals> loadBookTotals() async {
    final String? title = _host.statsHostBookTitle;
    final StatFacts facts = await loadRawStatFacts(
      _database,
      use: StatRawUse.openedWork,
      activityLimit: 0,
      includeCounters: true,
      scope: StatFactsScope.media(
        mediaKind: kActivityMediaBook,
        mediaKey: _bookKey,
        title: title,
      ),
    );
    return summarizeReaderBookStats(
      facts.dailyBooks,
      counters: facts.counters.lookupCounters,
      bookKey: _bookKey,
      title: title,
      window: StatWindow(
        DateTime.now(),
        await _database.resolveActiveStatCalendar(),
      ),
    );
  }

  /// 控制条「统计」：右侧侧栏（窄屏底部升起）——实时秒表 + 暂停键 / 本次页数与页时 /
  /// 本章页与章序 / 今日 / 本书累计 / 预计读完 / 打开完整记录。
  ///
  /// 侧栏不遮正文（小说同款），路由构造时就声明豁免学习计时，开着照常计时；其余
  /// 侧板 / 对话框仍由 `StudyCoverTracker` 判成「被盖住」停表。全页的统计中心压住
  /// 正文，由 `StudyCoverTracker` 自动停表，回来续表。
  Future<void> open() async {
    if (!_host.statsHostAlive || _review.active) return;
    final ValueNotifier<bool> transparent = ValueNotifier<bool>(true);
    bool openFullRecords = false;
    try {
      await showReaderSideSheet<void>(
        context: _host.statsHostContext,
        side: ReaderSideSheetSide.right,
        bottomSheetWhenCompact: true,
        studyClockTransparentWhen: transparent,
        builder: (BuildContext sheetContext) => ReaderStatisticsSheet(
          media: ReaderStatsMedia.manga,
          bookTitle:
              _loader.shelfEntry?.series.title ??
              _host.statsHostBookTitle ??
              '',
          sessionTotals: _study.sessionTotals,
          sessionPages: () => _study.sessionPages,
          loadBookTotals: loadBookTotals,
          progress: positionSnapshot,
          onTogglePause: toggleManualPause,
          onOpenFullRecords: () {
            openFullRecords = true;
            Navigator.of(sheetContext).maybePop();
          },
        ),
      );
    } finally {
      // 路由出栈时观察器已同步退订（didPop 先于这里的 await 恢复）。
      transparent.dispose();
    }
    if (openFullRecords && _host.statsHostAlive) {
      await _host.statsHostOpenStatisticsCenter();
    }
  }
}
