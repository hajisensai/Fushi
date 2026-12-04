/// 漫画进度的唯一读写口（设计 §3.9 L1 漫画进度单表）。
///
/// 漫画的进度只在 `manga_chapter_states`（每章一行）：在线章节式作品每章一行；本地卷是
/// 单章作品，那一章的 key 是冻结常量 [kLocalVolumeChapterKey]；互联单卷的那一章是对端
/// bookKey（[BookProgressShape]）。阅读器存进度、开章恢复、作品页续读都经本类，不再有
/// `reader_positions` 里的第二份「书级」漫画位置（v183 起那张表拒收漫画书）。
///
/// 书级视图（书架进度、继续阅读、互联 / 云同步、host 端点）不经本类：它们按书统一走
/// `FushiDatabase.getBookPosition` / `getAllBookPositions` / `putBookPosition*`，单章漫画在
/// 那里被无损投影成书级进度，章节式漫画没有书级进度。
library;

import 'package:fushi_core/fushi_core.dart';

/// 一章读到哪。
typedef MangaChapterProgress = ({
  String chapterKey,
  int page,

  /// webtoon 页内千分比（0..1000）；翻页 / 双页恒 0；-1 = 「重置进度」写回的开头。
  int fraction,

  /// 该章总页数；没拉过页表时 null。
  int? pageCount,

  /// 读完时刻（毫秒）；null = 没读完。
  int? readAt,
  int updatedAt,
});

/// 漫画进度存储（见库文档）。
final class MangaProgressStore {
  /// 见字段。
  const MangaProgressStore(this._db);

  final FushiDatabase _db;

  /// [bookUid] 的 [chapterKey] 那一章读到哪；没读过返回 null。
  Future<MangaChapterProgress?> chapter({
    required String bookUid,
    required String chapterKey,
  }) async {
    if (bookUid.isEmpty || chapterKey.isEmpty) return null;
    final MangaChapterStateRow? row = await _db.getMangaChapterState(
      bookUid: bookUid,
      chapterKey: chapterKey,
    );
    return row == null ? null : _progressOf(row);
  }

  /// 阅读器存一章的进度。[fraction] 同 [MangaChapterProgress.fraction]；[readAt] 只在
  /// **读完**该章时传（null = 不改已读状态，不是「标记未读」）；[pageCount] 为 null 时
  /// 沿用既有值。时刻取本机此刻，同时记成这一章的阅读时刻（书的最近阅读跟着走）。
  Future<void> save({
    required String bookUid,
    required String chapterKey,
    required int page,
    required int fraction,
    int? pageCount,
    int? readAt,
  }) => _db.saveMangaChapterState(
    bookUid: bookUid,
    chapterKey: chapterKey,
    lastPage: page,
    lastFraction: fraction,
    pageCount: pageCount,
    readAt: readAt,
    viewed: true,
  );

  static MangaChapterProgress _progressOf(MangaChapterStateRow row) => (
    chapterKey: row.chapterKey,
    page: row.lastPage,
    fraction: row.lastFraction,
    pageCount: row.pageCount,
    readAt: row.readAt,
    updatedAt: row.updatedAt,
  );
}
