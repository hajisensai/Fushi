import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

class Bookmark {
  // json 键名 'bookKey' 是遗留偏好的 wire 面貌，冻结不改；v82 起值语义为书
  // 稳定 uid（遗留 json 里的旧 bookKey 值在迁移落库时被调用方传入的 uid 覆盖）。
  factory Bookmark.fromJson(Map<String, dynamic> json) => Bookmark(
    id: json['id'] as int?,
    sectionIndex: json['sectionIndex'] as int,
    normCharOffset: json['normCharOffset'] as int,
    label: json['label'] as String,
    createdAt: DateTime.parse(json['createdAt'] as String),
    bookUid: json['bookKey'] as String?,
    bookTitle: json['bookTitle'] as String?,
    pageInChapter: json['pageInChapter'] as int?,
    totalPagesInChapter: json['totalPagesInChapter'] as int?,
    charOffset: json['charOffset'] as int? ?? -1,
    chapterKey: json['chapterKey'] as String?,
    customTitle: json['customTitle'] as String?,
    note: json['note'] as String?,
    textEditedAt: json['textEditedAt'] as int? ?? 0,
  );
  Bookmark({
    required this.sectionIndex,
    required this.normCharOffset,
    required this.label,
    required this.createdAt,
    this.id,
    this.bookUid,
    this.bookTitle,
    this.pageInChapter,
    this.totalPagesInChapter,
    this.charOffset = -1,
    this.chapterKey,
    this.customTitle,
    this.note,
    this.textEditedAt = 0,
    this.charAnchor,
    this.charAnchorLength,
    this.preserveSavedPosition = false,
  });

  factory Bookmark.fromRow(BookmarkRow row) => Bookmark(
    id: row.id,
    sectionIndex: row.sectionIndex,
    normCharOffset: row.normCharOffset,
    label: row.label,
    createdAt: DateTime.fromMillisecondsSinceEpoch(row.createdAt),
    bookUid: row.bookUid,
    bookTitle: row.bookTitle,
    pageInChapter: row.pageInChapter,
    totalPagesInChapter: row.totalPagesInChapter,
    charOffset: row.charOffset,
    chapterKey: row.chapterKey,
    customTitle: row.customTitle,
    note: row.note,
    textEditedAt: row.textEditedAt,
  );

  final int? id;
  final int sectionIndex;

  /// 真实书签（[BookmarkRow]）的 `normCharOffset` 是 `(progress*10000).round()` 的
  /// 0-10000 章内进度分数（见 reader 端 `_addBookmarkAtCurrentPosition`）。这是持久
  /// 化语义，跳转端按分数 `/10000` 还原。**不要**把绝对字符锚塞进此字段——收藏句 /
  /// 制卡历史的绝对字符锚走 [charAnchor]（BUG-459）。
  final int normCharOffset;

  /// 加书签时的自动标题（章名 / 页码），正文批注也存在这里（`✎ …`）。编辑书签不改它；
  /// 用户起的标题是 [customTitle]。
  final String label;
  final DateTime createdAt;

  /// 书稳定身份（v82 起 = EpubBooks.uid；非 epub 域沿用其既有稳定键）。
  final String? bookUid;
  final String? bookTitle;
  final int? pageInChapter;
  final int? totalPagesInChapter;

  /// v125：书签页首字符的章内精确字符偏移（与 `ReaderPosition.charOffset` 同计量，
  /// 持久化）。-1 = 没有（旧书签 / 漫画 / PDF），跳转回退 [normCharOffset] 分数。
  final int charOffset;

  /// v125：在线漫画书签所在章的稳定键；其余来源为 null。
  final String? chapterKey;

  /// v188：用户起的标题；null = 没起过，显示自动标题。
  final String? customTitle;

  /// v188：用户写的备注（可多行）；null = 没有。
  final String? note;

  /// v188：[customTitle] / [note] 最近一次编辑的时刻（epoch 毫秒，LWW 戳）；0 = 没编辑过。
  final int textEditedAt;

  /// 没有章名上下文的列表（PDF / 第二块屏 / CLI）显示的标题。
  String get displayTitle => customTitle ?? label;

  /// BUG-459：临时跳转用的「章节内绝对可匹配字符索引」（`getNormalizedOffset` 口径，
  /// 0..数千），与阅读器 `_initialCharOffset` / `ReaderPosition.charOffset` 同计量。
  /// 收藏句 / 制卡历史跳回原文时由 [_CollectionItem.normCharOffset] 透传；非 null 时
  /// 阅读器走精确字符锚恢复（`scrollToCharOffset`），消除把绝对索引误当 0-10000 分数
  /// `/10000≈0` 而恒跳章首的旧 bug。**仅内存传输用，不持久化**（[fromRow]/[fromJson]
  /// 不读它，真实书签恒为 null → 走 [normCharOffset] 分数路径，向后兼容）。
  final int? charAnchor;

  /// BUG-461：收藏句的「章节内可匹配字符长度」（`getNormalizedOffset` 口径，与
  /// [charAnchor] 同计量），由 [_CollectionItem.normCharLength] 透传。非 null 且 > 0 时，
  /// 连续(滚动)模式横排把跳转目标当作字符区间 `[charAnchor, charAnchor+charAnchorLength]`
  /// 整句对齐进可见区（句尾不被阅读底栏切，消除「五五开切句尾」）。**仅内存传输用，不
  /// 持久化**（[fromRow]/[fromJson] 不读它）；null/0 时退回单点句首锚（旧行为，向后兼容）。
  final int? charAnchorLength;

  /// BUG-459：本次跳转是否为「临时浏览跳转」——true 时阅读器进入后**不覆盖**该书
  /// 已保存的 [ReaderPosition]（用户从收藏 / 制卡历史点进来看某句，不应毁掉真正的
  /// 阅读位置）。真实书签 / 普通打开恒 false（照常持久化阅读进度）。
  final bool preserveSavedPosition;

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'sectionIndex': sectionIndex,
    'normCharOffset': normCharOffset,
    'label': label,
    'createdAt': createdAt.toIso8601String(),
    if (bookUid != null) 'bookKey': bookUid,
    if (bookTitle != null) 'bookTitle': bookTitle,
    if (pageInChapter != null) 'pageInChapter': pageInChapter,
    if (totalPagesInChapter != null) 'totalPagesInChapter': totalPagesInChapter,
    if (charOffset >= 0) 'charOffset': charOffset,
    if (chapterKey != null) 'chapterKey': chapterKey,
    if (customTitle != null) 'customTitle': customTitle,
    if (note != null) 'note': note,
    if (textEditedAt > 0) 'textEditedAt': textEditedAt,
  };
}

class BookmarkRepository {
  BookmarkRepository(this._db);

  final FushiDatabase _db;

  // 遗留偏好书签（`bookmarks_<旧 bookKey>`）由 v183 `f5b/state` 段一次并进本表，
  // 这里只读表。
  Future<List<Bookmark>> getBookmarks(String bookUid) async {
    final rows =
        await (_db.select(_db.bookmarks)
              ..where((tbl) => tbl.bookUid.equals(bookUid))
              ..orderBy([(tbl) => OrderingTerm.desc(tbl.createdAt)]))
            .get();
    return rows.map(Bookmark.fromRow).toList();
  }

  Future<int> addBookmark(String bookUid, Bookmark bookmark) async {
    return _db
        .into(_db.bookmarks)
        .insert(
          BookmarksCompanion.insert(
            bookUid: bookUid,
            sectionIndex: bookmark.sectionIndex,
            normCharOffset: bookmark.normCharOffset,
            label: bookmark.label,
            createdAt: bookmark.createdAt.millisecondsSinceEpoch,
            bookTitle: Value(bookmark.bookTitle),
            pageInChapter: Value(bookmark.pageInChapter),
            totalPagesInChapter: Value(bookmark.totalPagesInChapter),
            charOffset: Value(bookmark.charOffset),
            chapterKey: Value(bookmark.chapterKey),
            customTitle: Value(bookmark.customTitle),
            note: Value(bookmark.note),
            textEditedAt: Value(bookmark.textEditedAt),
          ),
        );
  }

  /// 改书签 [id] 的用户标题与备注（空白 = 清空，标题回到自动标题），返回改后的书签；
  /// 书签已不在（别处删了）时返回 null。
  ///
  /// 只写这一组列与它的 LWW 戳：位置锚点、`label`、创建时间都不动，书签在备份合并里的
  /// 身份也就不变。内容没变时不动戳——没改过的书签不该压过别的设备上真正的编辑。
  Future<Bookmark?> editBookmarkText(
    int id, {
    required String? customTitle,
    required String? note,
    DateTime? now,
  }) {
    String? normalized(String? text) {
      final String trimmed = text?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    }

    final String? nextTitle = normalized(customTitle);
    final String? nextNote = normalized(note);
    return _db.transaction(() async {
      final BookmarkRow? row = await (_db.select(
        _db.bookmarks,
      )..where((tbl) => tbl.id.equals(id))).getSingleOrNull();
      if (row == null) return null;
      if (row.customTitle == nextTitle && row.note == nextNote) {
        return Bookmark.fromRow(row);
      }
      final int editedAt = localSyncStampAfter(
        row.textEditedAt,
        nowMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
      );
      await (_db.update(
        _db.bookmarks,
      )..where((tbl) => tbl.id.equals(id))).write(
        BookmarksCompanion(
          customTitle: Value<String?>(nextTitle),
          note: Value<String?>(nextNote),
          textEditedAt: Value<int>(editedAt),
        ),
      );
      return Bookmark.fromRow(
        row.copyWith(
          customTitle: Value<String?>(nextTitle),
          note: Value<String?>(nextNote),
          textEditedAt: editedAt,
        ),
      );
    });
  }

  Future<void> removeBookmarkById(int id) async {
    await (_db.delete(_db.bookmarks)..where((tbl) => tbl.id.equals(id))).go();
  }

  /// 清空全部书签（所有书籍）。收藏夹「清空」面板的书签范围走这里，一次性删表。
  Future<void> clearAllBookmarks() async {
    await _db.delete(_db.bookmarks).go();
  }

  Future<void> removeBookmark(String bookUid, int index) async {
    final bookmarks = await getBookmarks(bookUid);
    if (index < 0 || index >= bookmarks.length) return;
    final int? id = bookmarks[index].id;
    if (id == null) return;
    await removeBookmarkById(id);
  }

  Future<void> removeBookmarkMatching(
    String bookUid, {
    required int sectionIndex,
    required int normCharOffset,
    required DateTime createdAt,
  }) async {
    await (_db.delete(_db.bookmarks)..where(
          (tbl) =>
              tbl.bookUid.equals(bookUid) &
              tbl.sectionIndex.equals(sectionIndex) &
              tbl.normCharOffset.equals(normCharOffset) &
              tbl.createdAt.equals(createdAt.millisecondsSinceEpoch),
        ))
        .go();
  }

  Future<List<Bookmark>> getAllBookmarks() async {
    final rows = await (_db.select(
      _db.bookmarks,
    )..orderBy([(tbl) => OrderingTerm.desc(tbl.createdAt)])).get();
    return rows.map(Bookmark.fromRow).toList();
  }

  Future<void> importLegacyBookmark(String bookUid, Bookmark bookmark) async {
    await addBookmark(bookUid, bookmark);
  }
}
