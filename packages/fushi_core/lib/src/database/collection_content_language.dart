import 'package:drift/drift.dart';

import 'database.dart';
import 'media_kind.dart';

/// 「条目声明的内容语言」：单集自己的值 > 所在作品的默认语言（`media_collections.
/// content_language`，schema v189，反馈 b-dEyxLcFh）。
///
/// 全链优先级（高 → 低），前两档在这里，后两档归调用方（`resolveContentLanguage`）：
/// 1. 单集：条目行自己的 `language`。用户在条目菜单里选的，或（只有 EPUB）导入时从
///    `dc:language` 回填的——两者同一列，分不开，所以书自己写明的语言总是胜过作品；
/// 2. 作品：所在合集的默认语言。条目同时在几个设了语言的合集里时，正以哪个合集打开就
///    用哪个（`preferredCollectionId`），否则取 id 最小的；
/// 3. 文件：字幕轨声明的语言 / 刮削到的原语言；
/// 4. 全局默认内容语言。
///
/// 同步只改第 2 档（合集清单按 `content_language_updated_at` 新者胜）；单集的值不随
/// 合集同步，同步也不会覆盖它。
///
/// 继承在**读取时**算，不往成员行里写：改 / 清作品语言立刻对全部未单独设置的成员生效，
/// 后加进来的集也自动继承。
final class WorkContentLanguages {
  WorkContentLanguages._(this._byEntry);

  /// 成员键 → 它所在、且设了默认语言的合集（按合集 id 升序）。
  final Map<String, List<({int collectionId, String language})>> _byEntry;

  /// 读 [kind] 类条目的作品语言。[entryKey] 非 null 时只读这一条；null = 全库（列表 /
  /// 批量一次读完再逐条问）。
  ///
  /// 书（[MediaKind.epub]）的键是 `book_key`：成员表里书按 `epub_books.uid` 存，本机没有
  /// 这本书的透传行照存对端 `book_key`，两种都认。其余种类的键就是成员键。
  static Future<WorkContentLanguages> load(
    FushiDatabase db,
    MediaKind kind, {
    String? entryKey,
  }) async {
    final bool book = kind == MediaKind.epub;
    final String key = book
        ? 'COALESCE(b.book_key, i.entry_key)'
        : 'i.entry_key';
    // 从「设了语言的合集」出发再按主键找成员：media_collection_items 没有按条目的索引，
    // 反过来会全表扫。
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT $key AS k, c.id AS cid, c.content_language AS lang '
          'FROM media_collections c '
          'CROSS JOIN media_collection_items i ON i.collection_id = c.id '
          "${book ? "LEFT JOIN epub_books b ON b.uid = i.entry_key AND b.uid != '' " : ''}"
          "WHERE c.content_language IS NOT NULL AND c.content_language <> '' "
          'AND i.media_type = ? '
          "${entryKey == null ? '' : 'AND $key = ? '}"
          'ORDER BY c.id',
          variables: <Variable<Object>>[
            Variable<String>(kind.dbValue),
            if (entryKey != null) Variable<String>(entryKey),
          ],
          readsFrom: {
            db.mediaCollections,
            db.mediaCollectionItems,
            if (book) db.epubBooks,
          },
        )
        .get();
    final Map<String, List<({int collectionId, String language})>> byEntry =
        <String, List<({int collectionId, String language})>>{};
    for (final QueryRow r in rows) {
      (byEntry[r.read<String>('k')] ??=
              <({int collectionId, String language})>[])
          .add((
            collectionId: r.read<int>('cid'),
            language: r.read<String>('lang'),
          ));
    }
    return WorkContentLanguages._(byEntry);
  }

  /// 有作品语言可继承的成员键。
  Iterable<String> get entryKeys => _byEntry.keys;

  /// [entryKey] 从作品继承到的语言；没有返回 null。
  String? inheritedFor(String entryKey, {int? preferredCollectionId}) {
    final List<({int collectionId, String language})>? entries =
        _byEntry[entryKey];
    if (entries == null) return null;
    for (final ({int collectionId, String language}) e in entries) {
      if (e.collectionId == preferredCollectionId) return e.language;
    }
    return entries.first.language;
  }

  /// [entryKey] 声明的语言：自己的 [own] 非空用它，否则继承作品的；都没有返回 null。
  String? declaredFor(
    String entryKey, {
    required String? own,
    int? preferredCollectionId,
  }) => (own?.trim().isNotEmpty ?? false)
      ? own
      : inheritedFor(entryKey, preferredCollectionId: preferredCollectionId);
}

/// 单条版的 [WorkContentLanguages.declaredFor]：[own] 非空时不查库。
Future<String?> declaredContentLanguage(
  FushiDatabase db,
  MediaKind kind,
  String entryKey, {
  required String? own,
  int? preferredCollectionId,
}) async => (own?.trim().isNotEmpty ?? false)
    ? own
    : (await WorkContentLanguages.load(
        db,
        kind,
        entryKey: entryKey,
      )).inheritedFor(entryKey, preferredCollectionId: preferredCollectionId);

/// 书（[bookKey]，含漫画 / PDF）声明的语言：`epub_books.language`，没有则继承作品的。
/// 有声书的卡可能是以字幕书（`srt_books.uid`）的身份进的合集，正文书自己不在合集里时
/// 按它配对的字幕书所在的作品继承。
Future<String?> declaredBookContentLanguage(
  FushiDatabase db,
  String bookKey,
) async {
  final String? own = await declaredContentLanguage(
    db,
    MediaKind.epub,
    bookKey,
    own: (await db.getEpubBook(bookKey))?.language,
  );
  if (own != null || bookKey.isEmpty) return own;
  final List<SrtBookRow> paired =
      await (db.select(db.srtBooks)
            ..where(($SrtBooksTable t) => t.bookKey.equals(bookKey))
            ..orderBy(<OrderClauseGenerator<$SrtBooksTable>>[
              ($SrtBooksTable t) => OrderingTerm.asc(t.id),
            ]))
          .get();
  for (final SrtBookRow srt in paired) {
    final String? inherited = await declaredContentLanguage(
      db,
      MediaKind.srt,
      srt.uid,
      own: null,
    );
    if (inherited != null) return inherited;
  }
  return null;
}

/// 字幕书（[uid]）声明的语言：`srt_books.language`，没有则继承它所在作品的，再没有取
/// 正文书的（[declaredBookContentLanguage]）。
Future<String?> declaredSrtBookContentLanguage(
  FushiDatabase db,
  String uid,
) async {
  final SrtBookRow? row = await db.getSrtBookByUid(uid);
  final String? declared = await declaredContentLanguage(
    db,
    MediaKind.srt,
    uid,
    own: row?.language,
  );
  if (declared != null || row == null || row.bookKey.isEmpty) return declared;
  return declaredBookContentLanguage(db, row.bookKey);
}
