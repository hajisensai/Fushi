import 'dart:async';

import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_progress_recorder.dart';
import 'package:fushi/src/media/manga/reader/page/manga_study_session.dart';

/// 来源回看接线向页面要的东西：页面还在不在、正文是否已装好、续读时起表 / 记可见页、
/// 落一次进度，以及回看态翻转后重建页面。
abstract interface class MangaSourceReviewHost {
  /// 页面还挂着（`State.mounted`）。
  bool get reviewHostAlive;

  /// 书行与正文都已装好（续读时才有可起表 / 可记的页）。
  bool get reviewHostContentLoaded;

  /// 转为正常阅读后起学习时钟并记下当前可见页。
  void reviewHostStartReading();

  /// 落盘：未写的位置 + 学习段部分窗口。
  Future<void> reviewHostFlushPosition();

  /// 回看态翻转：重建页面（顶栏 / 进度条随之换形态）。
  void reviewHostChanged();
}

/// 来源回看（从卡片「回到原文」进来）的会话监听与「转为正常阅读」续读。
///
/// 回看期间阅读器只看不记：进度、学习计时、Kavita 同步、OCR 入口都读 [active] 停着。
/// 用户在回看条上点「继续阅读」后会话翻成非回看态，这里一次性重新武装进度、清掉回看
/// 账本、起表，并把正在看的这一章记成书架的当前章。
class MangaSourceReviewController {
  MangaSourceReviewController({
    required MangaSourceReviewHost host,
    required MangaChapterLoader loader,
    required MangaProgressRecorder progress,
    required MangaStudySession study,
    required String bookKey,
    required bool openedForReview,
  }) : _host = host,
       _loader = loader,
       _progress = progress,
       _study = study,
       _bookKey = bookKey,
       _openedForReview = openedForReview;

  final MangaSourceReviewHost _host;
  final MangaChapterLoader _loader;
  final MangaProgressRecorder _progress;
  final MangaStudySession _study;
  final String _bookKey;

  /// 页面以回看入口打开（`widget.sourceReview != null`）。
  final bool _openedForReview;

  SourceReviewSession? _session;
  bool _continued = false;
  bool _disposedDuringReview = false;

  /// 当前挂着的回看会话（回看条与制卡回跳要它）；null = 不是从回看入口来的。
  SourceReviewSession? get session => _session;

  /// 处在回看态：会话说是回看，或没会话时以回看入口打开且还没续读。拆栈时冻结成
  /// 拆栈那一刻的值，dispose 之后的收尾（退出 flush 等）照旧按回看态跳过写入。
  bool get active =>
      _disposedDuringReview ||
      (_session?.isReview ?? (_openedForReview && !_continued));

  /// 依赖变化时对齐当前路由上的回看会话（`SourceReviewScope.maybeOf`）。
  void attach(SourceReviewSession? session) {
    if (identical(session, _session)) return;
    _session?.removeListener(_onSessionChanged);
    _session = session;
    session?.addListener(_onSessionChanged);
  }

  void dispose() {
    _disposedDuringReview = active;
    _session?.removeListener(_onSessionChanged);
  }

  void _onSessionChanged() {
    if (!_host.reviewHostAlive || active || _continued) return;
    _continued = true;
    _progress.rearmAfterSourceReview();
    _study.resetLedger();
    if (_host.reviewHostContentLoaded) _host.reviewHostStartReading();
    unawaited(_continueReading());
    _host.reviewHostChanged();
  }

  /// 来源回看结束、转为正常阅读：把正在看的这一章记成书架的当前章，再落一次进度。两步各自是
  /// 一次导航边界（[guardMangaChapterNavigation]）：章已被源刷新移出章表时选章失败、给提示，
  /// 进度照样落。
  Future<void> _continueReading() async {
    final OnlineMangaLibraryService? service = _loader.shelfService;
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    if (service != null &&
        entry != null &&
        _loader.shelfChapterIndex >= 0 &&
        _loader.shelfChapterIndex < entry.chapters.length) {
      final String chapterKey = entry.chapters[_loader.shelfChapterIndex].key;
      await guardMangaChapterNavigation(
        'continueSourceReading',
        () => service.selectChapter(
          bookKey: _bookKey,
          entry: entry,
          chapterKey: chapterKey,
        ),
        mounted: () => _host.reviewHostAlive,
      );
    }
    await guardMangaChapterNavigation(
      'continueSourceReading.flush',
      _host.reviewHostFlushPosition,
      mounted: () => _host.reviewHostAlive,
    );
  }
}
