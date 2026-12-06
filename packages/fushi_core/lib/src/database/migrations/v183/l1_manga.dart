/// `l1/manga`：漫画进度并成 `manga_chapter_states` 一张表（设计 §3.9，§10.1 第 1 条）。
///
/// v182 的漫画在 `reader_positions` 里还有一行书级位置：本地卷 / 互联单卷那一行是唯一的
/// 进度；章节式在线条目那一行只是「上一章读到哪」的派生副本（BUG-1924）。v183 起漫画的
/// 进度只在章状态上（书级进度是单章作品那一章的投影，`BookProgressShape`），本段把旧行
/// 搬过去、然后删掉全部漫画的 `reader_positions` 行。
///
/// `last_fraction` 的口径在这一跳收成一种（见 `MangaChapterStates.lastFraction`）：v182 章状态
/// 里的 -1 是「无精确偏移」（阅读器翻页模式恒写 -1，互联单卷落地写
/// `charOffset > 0 ? charOffset : -1`），v183 的 -1 只表示「重置 / 回到开头」——单章作品那一章
/// 投影成书级进度后，`isPageBasedResetPosition` 认它是重置标记。v182 的重置只写
/// `reader_positions`、从不写章状态，所以单章作品章状态里的 -1 一律是「无精确偏移」，收成 0
/// （页首）；书级行里的 -1 才是真正的重置标记，照原值搬。章节式作品的章不投影成书级进度，
/// 它们的 -1 不改（阅读器开章只认 `>= 0` 的页内偏移，-1 与 0 读出来一样）。
///
/// 每本漫画（形态判据 [BookProgressShape.of]）：
///
/// | 形态 | 处理 |
/// |---|---|
/// | 章节式（Mihon / Kavita / 网页 / 互联章节式条目） | 书级行是派生副本，直接删 |
/// | 单章（本地卷 `fushi:volume`、互联单卷 = 对端 bookKey） | ① 那一章已有状态时把 `last_fraction < 0` 收成 0（不动 `updated_at`）；② 有书级行时：那一章还没有状态、或状态比书级行旧 → 书级行搬到那一章（`last_page = section_index`、`last_fraction = char_offset` 原值、`updated_at` 取书级行，页数沿用；书级行是重置标记「第 0 页 + -1」时撤掉读完标记，与 v183 的重置同形，否则书已读完（`completed_at`）且那一章还没有读完标记时写 `read_at = completed_at`）；状态不比书级行旧 → 书级行是同一位置的副本（阅读器 / 互联落地两张表同事务写），直接删 |
///
/// 「阅读时刻」`viewed_at`（v183 新列，拍板 review-b3-l1-manga-recency）照 v182 的最近阅读回填：
/// v182 书的最近阅读 = `reader_positions.updated_at` 与各章 `read_at` 取大，而漫画的那一行由
/// 阅读器每翻一页写一次。单章作品：有书级行时那一章的 `viewed_at` = 书级行的时刻（搬过去、
/// 还是当副本删掉都一样）。章节式作品：书级行是「上一章读到哪」的派生副本，时刻落到它
/// 当时写的那一章——不晚于它的章里最近动过的一章（都晚于它时取时刻离它最近的一章；没有任何
/// 章状态时这份时刻无处安放，与 v183 去掉副本后一样丢掉）。没有书级行的作品 `viewed_at`
/// 留 NULL（v182 也只按 `read_at` 算它的最近阅读）。
///
/// 与设计表的两处细化（都更严）：互联单卷的章 key 用它真实的唯一一章（对端 bookKey，
/// 阅读器、书签、章节下载目录都认它），不用 `fushi:volume`；「已有章状态就删」按
/// 「那一章」与时刻 LWW 判——v182 的云同步落地只写 `reader_positions`，互联单卷那一行
/// 可能比章状态新，按「有行就删」会丢掉云上拉回来的进度。
library;

import 'package:drift/drift.dart';

import '../../book_progress_shape.dart';
import '../../database.dart';
import 'segment.dart';

/// `l1/manga` 的段体。
Future<void> runL1Manga(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final List<QueryRow> books = await db
      .customSelect(
        'SELECT b.uid AS uid, b.source_metadata AS source_metadata, '
        'b.completed_at AS completed_at, p.section_index AS section_index, '
        'p.char_offset AS char_offset, p.updated_at AS updated_at '
        'FROM epub_books b '
        'LEFT JOIN reader_positions p ON p.book_uid = b.uid '
        "WHERE b.format = 'manga' AND b.uid <> ''",
      )
      .get();

  int moved = 0;
  int dropped = 0;
  int normalized = 0;
  int viewed = 0;
  for (final QueryRow book in books) {
    final String uid = book.read<String>('uid');
    final int? positionAt = book.readNullable<int>('updated_at');
    final BookProgressShape shape = BookProgressShape.of(
      format: 'manga',
      sourceMetadata: book.readNullable<String>('source_metadata'),
    );
    if (shape is! MangaVolumeProgress) {
      if (positionAt != null) {
        dropped++;
        viewed += await _landChapteredViewedAt(db, uid, positionAt);
      }
      continue;
    }
    final String chapterKey = shape.chapterKey;
    final List<Variable<Object>> key = <Variable<Object>>[
      Variable<String>(uid),
      Variable<String>(chapterKey),
    ];
    final QueryRow? state = await db
        .customSelect(
          'SELECT updated_at, page_count, read_at FROM manga_chapter_states '
          'WHERE book_uid = ?1 AND chapter_key = ?2',
          variables: key,
        )
        .getSingleOrNull();
    if (state != null) {
      normalized += await db.customUpdate(
        'UPDATE manga_chapter_states SET last_fraction = 0 '
        'WHERE book_uid = ?1 AND chapter_key = ?2 AND last_fraction < 0',
        variables: key,
        updates: <TableInfo<Table, Object?>>{db.mangaChapterStates},
      );
    }
    if (positionAt == null) continue;
    final int? stateAt = state?.read<int>('updated_at');
    if (stateAt != null && stateAt >= positionAt) {
      dropped++;
      viewed += await db.customUpdate(
        'UPDATE manga_chapter_states SET viewed_at = ?3 '
        'WHERE book_uid = ?1 AND chapter_key = ?2',
        variables: <Variable<Object>>[...key, Variable<int>(positionAt)],
        updates: <TableInfo<Table, Object?>>{db.mangaChapterStates},
      );
      continue;
    }
    final int page = book.read<int>('section_index');
    final int fraction = book.read<int>('char_offset');
    // v182 `resetBookReadingState` 写的「第 0 页 + -1」：v183 的重置同时撤掉那一章的读完标记。
    final bool isReset = page == 0 && fraction < 0;
    final int? completedAtSec = book.readNullable<int>('completed_at');
    final int? readAt = isReset
        ? null
        : state?.readNullable<int>('read_at') ??
              (completedAtSec == null ? null : completedAtSec * 1000);
    await db.customStatement(
      'INSERT INTO manga_chapter_states '
      '(book_uid, chapter_key, last_page, last_fraction, page_count, read_at, '
      'updated_at, viewed_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7) '
      'ON CONFLICT(book_uid, chapter_key) DO UPDATE SET '
      'last_page = excluded.last_page, last_fraction = excluded.last_fraction, '
      'read_at = excluded.read_at, updated_at = excluded.updated_at, '
      'viewed_at = excluded.viewed_at',
      <Object?>[
        uid,
        chapterKey,
        page,
        fraction,
        state?.readNullable<int>('page_count'),
        readAt,
        positionAt,
      ],
    );
    moved++;
    viewed++;
  }
  final int deleted = await db.customUpdate(
    'DELETE FROM reader_positions WHERE book_uid IN '
    "(SELECT uid FROM epub_books WHERE format = 'manga' AND uid <> '')",
    updates: <TableInfo<Table, Object?>>{db.readerPositions},
    updateKind: UpdateKind.delete,
  );
  ctx.detail['moved'] = moved;
  ctx.detail['dropped'] = dropped;
  ctx.detail['normalized'] = normalized;
  ctx.detail['viewed'] = viewed;
  ctx.detail['deleted'] = deleted;
}

/// 章节式作品 [uid] 的派生书级行时刻 [positionAt] 落到它当时写的那一章（见库文档）。返回
/// 改了几行（0 或 1）。
Future<int> _landChapteredViewedAt(
  FushiDatabase db,
  String uid,
  int positionAt,
) => db.customUpdate(
  'UPDATE manga_chapter_states SET viewed_at = ?2 '
  'WHERE book_uid = ?1 AND chapter_key = ('
  'SELECT chapter_key FROM manga_chapter_states WHERE book_uid = ?1 '
  'ORDER BY CASE WHEN updated_at <= ?2 THEN 0 ELSE 1 END, '
  'CASE WHEN updated_at <= ?2 THEN -updated_at ELSE updated_at END, '
  'chapter_key DESC LIMIT 1)',
  variables: <Variable<Object>>[
    Variable<String>(uid),
    Variable<int>(positionAt),
  ],
  updates: <TableInfo<Table, Object?>>{db.mangaChapterStates},
);
