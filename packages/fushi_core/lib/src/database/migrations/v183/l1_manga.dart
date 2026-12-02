/// `l1/manga`：漫画进度并成 `manga_chapter_states` 一张表（设计 §3.9，§10.1 第 1 条）。
///
/// v182 的漫画在 `reader_positions` 里还有一行书级位置：本地卷 / 互联单卷那一行是唯一的
/// 进度；章节式在线条目那一行只是「上一章读到哪」的派生副本（BUG-1924）。v183 起漫画的
/// 进度只在章状态上（书级进度是单章作品那一章的投影，`BookProgressShape`），本段把旧行
/// 搬过去、然后删掉全部漫画的 `reader_positions` 行。
///
/// 每本有 `reader_positions` 行的漫画（形态判据 [BookProgressShape.of]）：
///
/// | 形态 | 处理 |
/// |---|---|
/// | 章节式（Mihon / Kavita / 网页 / 互联章节式条目） | 派生副本，直接删 |
/// | 单章（本地卷 `fushi:volume`、互联单卷 = 对端 bookKey）且那一章还没有状态，或状态比书级行旧 | 书级行 → 那一章：`last_page = section_index`、`last_fraction = char_offset`（逐位同口径，含重置标记 -1）、`updated_at` 取书级行；页数沿用；书已读完（`completed_at`）且该章还没有已读标记时写 `read_at = completed_at` |
/// | 单章且那一章的状态不比书级行旧 | 书级行是同一位置的副本（阅读器 / 互联落地两张表同事务写），直接删 |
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
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT b.uid AS uid, b.source_metadata AS source_metadata, '
        'b.completed_at AS completed_at, p.section_index AS section_index, '
        'p.char_offset AS char_offset, p.updated_at AS updated_at, '
        's.updated_at AS state_updated_at, s.page_count AS page_count, '
        's.read_at AS read_at '
        'FROM epub_books b '
        'JOIN reader_positions p ON p.book_uid = b.uid '
        'LEFT JOIN manga_chapter_states s '
        '  ON s.book_uid = b.uid AND s.chapter_key = ?1 '
        "WHERE b.format = 'manga' AND b.uid <> ''",
        variables: <Variable<Object>>[Variable<String>(kLocalVolumeChapterKey)],
      )
      .get();

  int moved = 0;
  int dropped = 0;
  for (final QueryRow row in rows) {
    final String uid = row.read<String>('uid');
    final BookProgressShape shape = BookProgressShape.of(
      format: 'manga',
      sourceMetadata: row.readNullable<String>('source_metadata'),
    );
    if (shape is! MangaVolumeProgress) {
      dropped++;
      continue;
    }
    // 互联单卷的那一章不是 `fushi:volume`，上面的 LEFT JOIN 没取到它，单独读。
    final QueryRow? state = shape.chapterKey == kLocalVolumeChapterKey
        ? (row.readNullable<int>('state_updated_at') == null ? null : row)
        : await db
              .customSelect(
                'SELECT updated_at AS state_updated_at, page_count, read_at '
                'FROM manga_chapter_states WHERE book_uid = ?1 AND chapter_key = ?2',
                variables: <Variable<Object>>[
                  Variable<String>(uid),
                  Variable<String>(shape.chapterKey),
                ],
              )
              .getSingleOrNull();
    final int positionAt = row.read<int>('updated_at');
    final int? stateAt = state?.read<int>('state_updated_at');
    if (stateAt != null && stateAt >= positionAt) {
      dropped++;
      continue;
    }
    final int? completedAtSec = row.readNullable<int>('completed_at');
    final int? readAt =
        state?.readNullable<int>('read_at') ??
        (completedAtSec == null ? null : completedAtSec * 1000);
    await db.customStatement(
      'INSERT INTO manga_chapter_states '
      '(book_uid, chapter_key, last_page, last_fraction, page_count, read_at, '
      'updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7) '
      'ON CONFLICT(book_uid, chapter_key) DO UPDATE SET '
      'last_page = excluded.last_page, last_fraction = excluded.last_fraction, '
      'read_at = excluded.read_at, updated_at = excluded.updated_at',
      <Object?>[
        uid,
        shape.chapterKey,
        row.read<int>('section_index'),
        row.read<int>('char_offset'),
        state?.readNullable<int>('page_count'),
        readAt,
        positionAt,
      ],
    );
    moved++;
  }
  final int deleted = await db.customUpdate(
    'DELETE FROM reader_positions WHERE book_uid IN '
    "(SELECT uid FROM epub_books WHERE format = 'manga' AND uid <> '')",
    updates: <TableInfo<Table, Object?>>{db.readerPositions},
    updateKind: UpdateKind.delete,
  );
  ctx.detail['moved'] = moved;
  ctx.detail['dropped'] = dropped;
  ctx.detail['deleted'] = deleted;
}
