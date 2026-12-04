import 'dart:async';

import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';

/// 漫画页交给 [MangaProgressRecorder] 的最小视图：这一刻在读哪本书的哪一章、
/// 屏上是不是一份可记进度的正文，以及「写完一页」之后要通知的旁路。
abstract interface class MangaProgressHost {
  /// 卡片来源回看（隔离会话）期间一笔进度都不写。
  bool get progressSuspended;

  /// 持久化书行的 uid；null = 库里没有这本书的持久行（在线阅读的内存兜底行不算），
  /// 位置与「已读完」都无处可落，整段跳过——不拿 bookKey / 现造 uid 兜底写孤儿行。
  String? get progressBookUid;

  /// 正在读的这一章在 `manga_chapter_states` 里的 key：书架在线条目 = 当前章
  /// （章下标越界时 null，不写）；本地卷 = 它唯一那一章 `kLocalVolumeChapterKey`。
  String? get progressChapterKey;

  /// 当前章在书架体系里的身份；非书架在线条目为 null。Kavita 回报与 tracking 的
  /// 章末去重键都认它。
  String? get progressShelfChapterKey;

  /// 屏上有装载好的正文（书行 + 载荷都在）；「本章未下载」/ 装载失败态没有进度可写。
  bool get progressHasContent;

  /// 当前是条漫（页内滚动记千分比）。
  bool get progressIsContinuous;

  /// 当前 spread 表（双页展开时「末页」看整屏）。
  List<MangaSpreadEntry> get progressSpreads;

  /// 当前载荷页数；没有载荷时为 0。
  int get progressPageCount;

  /// 当前屏的位置（页号 + 条漫页内滚动比例）。
  (int page, double fraction) get progressCurrentPosition;

  /// 当前载荷的末页是否等于整本读完：本地卷一个载荷就是整本，书架在线条目只有读到
  /// 阅读顺序上的最后一话才算（BUG-4356）。
  bool get progressPayloadEndCompletesBook;

  /// 一章的位置已落库：转发给 Kavita 等外部进度同步。
  void onChapterPageSaved(String shelfChapterKey, int page);

  /// 整本读完：写书行「已读完」。
  Future<void> markBookCompleted();

  /// 告诉 tracking 读进度变了（它自己去读状态）。
  void reportTrackingProgress();
}

/// 漫画阅读位置的唯一写入者：进度只有一处——这一章的 `manga_chapter_states`
/// （[MangaProgressStore]，设计 §3.9 / L1）；书级视图由章状态投影。翻页 / 滚动走
/// 600ms debounce，退出 / 退后台 / renderer 死亡走 [flush]，换章前与读到章末走
/// [saveCurrentChapter]，三条路都经同一个 [_writeChapter]。
final class MangaProgressRecorder {
  MangaProgressRecorder({
    required MangaProgressHost host,
    required FushiDatabase Function() database,
  }) : _host = host,
       _database = database;

  final MangaProgressHost _host;
  final FushiDatabase Function() _database;

  Timer? _debounce;
  int _lastSavedPage = -1;
  double _lastSavedFraction = -1;

  /// What this reading session already told tracking: `open`, and one
  /// `end:<chapter>` per chapter (or `end:` for a local volume) reached.
  final Set<String> _trackingReported = <String>{};

  /// 开书 / 换章恢复位置后对齐「已落盘」基线：有存档时记下存档位置（站着不动退出不
  /// 重写），没有存档时置空（第一次 flush 就写）。
  void restoreSaved({int? page, double? fraction}) {
    _lastSavedPage = page ?? -1;
    _lastSavedFraction = fraction ?? -1;
  }

  /// 卡片来源回看转正常阅读：作废回看期间的 debounce，下一次 flush 必写。
  void resumeAfterReview() {
    _debounce?.cancel();
    _lastSavedPage = -1;
  }

  /// 翻页 / 滚动落定：600ms debounce，连续翻页 / 滚动只落最后一次。
  void schedule(int page, double fraction) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), () {
      unawaited(persist(page, fraction));
    });
  }

  /// 把还没落盘的当前位置写掉（debounce 里的那次提前到现在）。
  Future<void> flush() async {
    _debounce?.cancel();
    if (!_host.progressHasContent) return;
    final (int page, double fraction) = _host.progressCurrentPosition;
    if (page != _lastSavedPage ||
        (_host.progressIsContinuous && fraction != _lastSavedFraction)) {
      await persist(page, fraction);
    }
  }

  /// 写一次位置：翻到最后一页同时幂等写「已读完」（章级 readAt；读到整本末话再写书行）。
  Future<void> persist(int page, double fraction) async {
    if (_host.progressSuspended) return;
    _lastSavedPage = page;
    _lastSavedFraction = fraction;
    if (_host.progressBookUid == null) return;
    // 翻到最后一页 → 幂等写「已读完」（判据用总页数；双页展开看整屏，见
    // [mangaSpreadReachesLastPage]）。
    final int pageCount = _host.progressPageCount;
    final bool atLastPage = mangaSpreadReachesLastPage(
      _host.progressIsContinuous
          ? const <MangaSpreadEntry>[]
          : _host.progressSpreads,
      page,
      pageCount,
    );
    await _writeChapter(
      page: page,
      fraction: fraction,
      readAt: atLastPage ? DateTime.now().millisecondsSinceEpoch : null,
    );
    // 「末页」是**当前载荷**的末页：其余章的末页只写上面的章级 readAt。
    if (atLastPage && _host.progressPayloadEndCompletesBook) {
      try {
        await _host.markBookCompleted();
      } catch (e, stack) {
        ErrorLogService.instance.log('MangaFushiPage.markCompleted', e, stack);
      }
    }
    _reportTracking(reachedEnd: atLastPage);
  }

  /// 换章前落下当前章的位置；没装载正文（「本章未下载」态）就没有进度可写：写一行
  /// lastPage 0 会把这章的 updatedAt 推到最新，让作品页「继续阅读」误落到一章没读过
  /// 的上面。
  Future<void> saveCurrentChapter() async {
    if (_host.progressSuspended || !_host.progressHasContent) return;
    if (_host.progressShelfChapterKey == null) return;
    final (int page, double fraction) = _host.progressCurrentPosition;
    await _writeChapter(page: page, fraction: fraction);
  }

  /// 读到当前章的末尾（往后翻撞到章边界）：即使没有下一章（追到最新话），「读完了」
  /// 也必须记上，否则作品页永远显示未读。
  Future<void> markCurrentChapterRead() async {
    if (!_host.progressSuspended &&
        _host.progressHasContent &&
        _host.progressShelfChapterKey != null) {
      final (int page, double fraction) = _host.progressCurrentPosition;
      await _writeChapter(
        page: page,
        fraction: fraction,
        readAt: DateTime.now().millisecondsSinceEpoch,
      );
    }
    _reportTracking(reachedEnd: true);
  }

  /// 唯一的章级写入点。返回是否写成功。
  Future<bool> _writeChapter({
    required int page,
    required double fraction,
    int? readAt,
  }) async {
    final String? bookUid = _host.progressBookUid;
    final String? chapterKey = _host.progressChapterKey;
    if (bookUid == null || chapterKey == null) return false;
    final int pageCount = _host.progressPageCount;
    try {
      await MangaProgressStore(_database()).save(
        bookUid: bookUid,
        chapterKey: chapterKey,
        page: page,
        // webtoon 记页内滚动千分比（0..1000），恢复时换算回 fraction；翻页记 0（页首）。
        // -1 只由「重置阅读状态」写（书架据此认「未读」，[isPageBasedResetPosition]），
        // 阅读器从不写它。
        fraction: _host.progressIsContinuous
            ? mangaWebtoonFractionToCharOffset(fraction)
            : 0,
        pageCount: pageCount > 0 ? pageCount : null,
        readAt: readAt,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage._persistPosition', e, stack);
      return false;
    }
    final String? shelfChapterKey = _host.progressShelfChapterKey;
    if (shelfChapterKey != null) {
      _host.onChapterPageSaved(shelfChapterKey, page);
    }
    return true;
  }

  /// Tells tracking about the read state after a page save: once when reading
  /// starts (a local volume N then counts N-1 volumes as read) and once per
  /// chapter or volume end reached. Tracking reads the state itself.
  void _reportTracking({required bool reachedEnd}) {
    final String key = reachedEnd
        ? 'end:${_host.progressShelfChapterKey ?? ''}'
        : 'open';
    if (!_trackingReported.add(key)) return;
    // Reaching an end also counts as having started.
    _trackingReported.add('open');
    _host.reportTrackingProgress();
  }

  void dispose() {
    _debounce?.cancel();
  }
}
