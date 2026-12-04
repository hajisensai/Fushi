/// 章节式漫画各章进度的读写口（设计 §3.9 L1 漫画进度单表）。
///
/// 漫画的进度只在 `manga_chapter_states`（每章一行）：在线章节式作品每章一行；本地卷是
/// 单章作品，那一章的 key 是冻结常量 [kLocalVolumeChapterKey]；互联单卷的那一章是对端
/// bookKey（[BookProgressShape]）。不再有 `reader_positions` 里的第二份「书级」漫画位置
/// （v183 起那张表拒收漫画书）。
///
/// 每本书的进度只有一个所有者、一条写路径：
/// - **单章作品**（本地卷、互联单卷）的那一章就是它的书级进度，归书级进度仓
///   `ReaderProgressStore`（`fushi_audio`）：阅读器会话、重置、同步 / 互联落地、host 收
///   PUT、远程回填都经它裁决、落库、广播落地（BUG-5655）。本类的 [save] 拒收这种书。
/// - **章节式作品**没有书级进度，阅读器存某一章的进度经本类 [save]。
///
/// 读不分形态：[chapter] 读任一章（开章恢复、作品页续读）。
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

  /// 阅读器存章节式作品一章的进度。[fraction] 同 [MangaChapterProgress.fraction]；
  /// [readAt] 只在**读完**该章时传（null = 不改已读状态，不是「标记未读」）；[pageCount]
  /// 为 null 时沿用既有值。时刻取本机此刻，同时记成这一章的阅读时刻（书的最近阅读跟着
  /// 走）。
  ///
  /// 单章作品（[BookProgressShape.hasBookLevel]）抛 [ContractError]（调用方违约）：它那一章是书级进度，
  /// 归书级进度仓（见库文档），从这里写就绕开了它的裁决与落地广播。
  Future<void> save({
    required String bookUid,
    required String chapterKey,
    required int page,
    required int fraction,
    int? pageCount,
    int? readAt,
  }) async {
    if (bookUid.isEmpty || chapterKey.isEmpty) return;
    if ((await _db.bookProgressShapeOf(bookUid)) is! MangaChapteredProgress) {
      throw ContractError.value(
        bookUid,
        'bookUid',
        'a single-chapter work keeps its progress at book level '
            '(ReaderProgressStore), not per chapter',
      );
    }
    await _db.saveMangaChapterState(
      bookUid: bookUid,
      chapterKey: chapterKey,
      lastPage: page,
      lastFraction: fraction,
      pageCount: pageCount,
      readAt: readAt,
      viewed: true,
    );
  }

  static MangaChapterProgress _progressOf(MangaChapterStateRow row) => (
    chapterKey: row.chapterKey,
    page: row.lastPage,
    fraction: row.lastFraction,
    pageCount: row.pageCount,
    readAt: row.readAt,
    updatedAt: row.updatedAt,
  );
}
