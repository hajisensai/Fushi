// 词典 / 剪贴板 / EPUB 书目 / 书与统计墓碑（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// 一条要删统计的视频身份（[_FushiDbContentMisc.deleteVideoStatisticsForIdentities]）：
/// [title] 是删前的库内标题（墓碑与歧义复核的判据），[bookUid] 是稳定身份。
typedef VideoStatisticsIdentity = ({String title, String bookUid});

/// [_FushiDbContentMisc.syncDictionaryHistory] 的一条保留行：[resultJson] 为 null
/// 表示正文不变、只改 [position]。
typedef DictionaryHistoryRetainedRow = ({
  int id,
  int position,
  String? resultJson,
});

/// [_FushiDbContentMisc.syncDictionaryHistory] 的结果。
typedef DictionaryHistorySyncResult = ({
  List<int> insertedIds,
  List<int> missingIds,
});

/// [_FushiDbContentMisc.saveMangaChapterStates] 的一项：一章的新进度。
/// `pageCount` / `readAt` 为 null = 沿用既有值；`clearRead` = 把已读标记撤掉。
typedef MangaChapterStateWrite = ({
  String chapterKey,
  int lastPage,
  int? pageCount,
  int? readAt,
  bool clearRead,
});

/// [_FushiDbContentMisc.getAllBookPositions] 每次 `IN (...)` 的书数（远低于 SQLite 绑定变量上限）。
const int _kBookPositionChunk = 500;

mixin _FushiDbContentMisc
    on _$FushiDatabase, _FushiDbLibrary, _FushiDbTagsSync {
  /// 游玩会话行的 `date_key` 派生，见 [_FushiDbStatistics.galgameSessionDateKeyOf]。
  Future<String> galgameSessionDateKeyOf(int endMs);

  // ── dictionary metadata ─────────────────────────────────────────
  Future<List<DictionaryMetaRow>> getAllDictionaryMetadata() =>
      select(dictionaryMetadata).get();

  Future<void> upsertDictionaryMeta(DictionaryMetadataCompanion meta) =>
      into(dictionaryMetadata).insertOnConflictUpdate(meta);

  Future<int> deleteDictionaryMeta(String name) =>
      (delete(dictionaryMetadata)..where((t) => t.name.equals(name))).go();

  /// 把 profile 快照拥有的四列（顺序 + 语言可见性 + 折叠 + 语言覆盖）写回一本
  /// **已安装**的词典行，返回受影响行数。
  ///
  /// 0 = 这本词典当前不在库里（快照比库旧，或它在别处被删了）。调用方据此**跳过**
  /// 而不是插一行——`insertOnConflictUpdate` 会凭空造出一行没有磁盘目录的幽灵元
  /// 数据，之后每次查词都会去 load 一个不存在的词典。
  ///
  /// 刻意不碰 `formatKey` / `type` / `metadataJson`：那三列是「装的是什么」的安装
  /// 事实，唯一写者是导入路径；profile 只拥有「怎么排、开不开」（BUG-1994）。
  Future<int> applyDictionaryMetaProfileColumns({
    required String name,
    required int order,
    required String hiddenLanguagesJson,
    required String collapsedLanguagesJson,
    required String expandedLanguagesJson,
    required String? languageOverride,
    // metadataJson 整体是安装事实，profile 不回写；只有调用方已把其中属于用户
    // 设置的键（混合词典汉字部分的开关 / 位置）合并进 live 值时才传，null = 不动。
    String? metadataJson,
  }) => (update(dictionaryMetadata)..where((t) => t.name.equals(name))).write(
    DictionaryMetadataCompanion(
      order: Value(order),
      hiddenLanguagesJson: Value(hiddenLanguagesJson),
      collapsedLanguagesJson: Value(collapsedLanguagesJson),
      expandedLanguagesJson: Value(expandedLanguagesJson),
      languageOverride: Value(languageOverride),
      metadataJson: metadataJson == null
          ? const Value<String>.absent()
          : Value<String>(metadataJson),
    ),
  );

  Future<int> clearAllDictionaryMeta() => delete(dictionaryMetadata).go();

  // ── remote dictionary metadata（v153，服务器托管词典的本机目录行）──────
  Future<List<RemoteDictionaryMetaRow>> getAllRemoteDictionaryMetadata() =>
      select(remoteDictionaryMetadata).get();

  /// 目录刷新的写入：新行整行插入（[row] 须带 `order`，`hidden` 缺省 = 启用）；
  /// 已有行**只**更新目录列（type / formatKey / revision / displayName /
  /// sourceLanguage / lastSeenAt / missingSince 中 [row] 给出的那些），配置拥有的
  /// `order` / `hidden` 一律不动——刷新目录绝不能把用户在某个配置里排好的顺序冲掉。
  Future<void> upsertRemoteDictionaryCatalog(
    RemoteDictionaryMetadataCompanion row,
  ) => into(remoteDictionaryMetadata).insert(
    row,
    onConflict: DoUpdate(
      (_) => RemoteDictionaryMetadataCompanion(
        type: row.type,
        formatKey: row.formatKey,
        revision: row.revision,
        displayName: row.displayName,
        sourceLanguage: row.sourceLanguage,
        lastSeenAt: row.lastSeenAt,
        missingSince: row.missingSince,
      ),
      target: <Column<Object>>[
        remoteDictionaryMetadata.hostId,
        remoteDictionaryMetadata.name,
      ],
    ),
  );

  /// 写配置拥有的两列（顺序 / 开关），返回受影响行数。0 = 本机没有这条目录行：
  /// 调用方跳过，**绝不**凭配置快照插一行（目录只由刷新建立）。
  Future<int> setRemoteDictionaryProfileColumns({
    required String hostId,
    required String name,
    required int order,
    required bool hidden,
  }) =>
      (update(
        remoteDictionaryMetadata,
      )..where((t) => t.hostId.equals(hostId) & t.name.equals(name))).write(
        RemoteDictionaryMetadataCompanion(
          order: Value<int>(order),
          hidden: Value<bool>(hidden),
        ),
      );

  /// 写本机显示名（v154，设备本地）；[localDisplayName] 为 null 或空白 = 清掉、回到
  /// host 的显示名。返回受影响行数（0 = 没有这条目录行）。
  Future<int> setRemoteDictionaryLocalDisplayName({
    required String hostId,
    required String name,
    required String? localDisplayName,
  }) {
    final String? trimmed = localDisplayName?.trim();
    return (update(
      remoteDictionaryMetadata,
    )..where((t) => t.hostId.equals(hostId) & t.name.equals(name))).write(
      RemoteDictionaryMetadataCompanion(
        localDisplayName: Value<String?>(
          trimmed == null || trimmed.isEmpty ? null : trimmed,
        ),
      ),
    );
  }

  /// 把 [hostId] 上的 [names] 标成「从 host 目录里消失」（已标过的保留最早时刻）。
  Future<int> markRemoteDictionariesMissing(
    String hostId,
    Iterable<String> names,
    int at,
  ) {
    final List<String> list = names.toList(growable: false);
    if (list.isEmpty) return Future<int>.value(0);
    return (update(remoteDictionaryMetadata)..where(
          (t) =>
              t.hostId.equals(hostId) &
              t.name.isInKeys(list) &
              t.missingSince.isNull(),
        ))
        .write(
          RemoteDictionaryMetadataCompanion(missingSince: Value<int?>(at)),
        );
  }

  /// 把 [hostId] 上的 [names] 标成「在 host 目录里」：清 `missingSince`、记 `lastSeenAt`。
  Future<int> markRemoteDictionariesPresent(
    String hostId,
    Iterable<String> names,
    int at,
  ) {
    final List<String> list = names.toList(growable: false);
    if (list.isEmpty) return Future<int>.value(0);
    return (update(
      remoteDictionaryMetadata,
    )..where((t) => t.hostId.equals(hostId) & t.name.isInKeys(list))).write(
      RemoteDictionaryMetadataCompanion(
        missingSince: const Value<int?>(null),
        lastSeenAt: Value<int>(at),
      ),
    );
  }

  /// 忘掉一台 host 的全部目录行（连同各配置在 live 表里的顺序 / 开关）。
  Future<int> deleteRemoteDictionariesForHost(String hostId) => (delete(
    remoteDictionaryMetadata,
  )..where((t) => t.hostId.equals(hostId))).go();

  /// 忘掉一条目录行（UI 的「忘掉」：host 上已经没有这本）。
  Future<int> deleteRemoteDictionary(String hostId, String name) => (delete(
    remoteDictionaryMetadata,
  )..where((t) => t.hostId.equals(hostId) & t.name.equals(name))).go();

  // ── dictionary history ──────────────────────────────────────────
  Future<List<DictionaryHistoryRow>> getAllDictionaryHistory() => (select(
    dictionaryHistory,
  )..orderBy([(t) => OrderingTerm.asc(t.position)])).get();

  Future<void> replaceAllDictionaryHistory(
    List<DictionaryHistoryCompanion> items,
  ) => transaction(() async {
    await delete(dictionaryHistory).go();
    await batch((b) {
      for (final item in items) {
        b.insert(dictionaryHistory, item);
      }
    });
  });

  /// 查词历史增量落库（BUG-4956）：一次事务里删掉不在 [retained] 里的行、改写保留行的
  /// `position`（[DictionaryHistoryRetainedRow.resultJson] 非空时连同正文）、插入
  /// [inserted]。单条 `resultJson` 是 0.26–1.5 MB，整表重写每次查词都要把十条全部
  /// 重新编码、跨 isolate 拷贝、绑定一遍；增量写只碰新增 / 正文变了的那一条。
  ///
  /// 返回插入行的 id（与 [inserted] 同序）和库里已不存在的保留行 id（调用方的行身份
  /// 过期了，例如表被别处整表替换：那几条要作为新行重写）。
  Future<DictionaryHistorySyncResult> syncDictionaryHistory({
    required List<DictionaryHistoryRetainedRow> retained,
    required List<DictionaryHistoryCompanion> inserted,
  }) => transaction(() async {
    await (delete(dictionaryHistory)..where(
          (t) => t.id.isNotInKeys(<int>[
            for (final DictionaryHistoryRetainedRow r in retained) r.id,
          ]),
        ))
        .go();
    final List<int> missingIds = <int>[];
    for (final DictionaryHistoryRetainedRow r in retained) {
      final String? json = r.resultJson;
      final int changed =
          await (update(
            dictionaryHistory,
          )..where((t) => t.id.equals(r.id))).write(
            DictionaryHistoryCompanion(
              position: Value(r.position),
              resultJson: json == null ? const Value.absent() : Value(json),
            ),
          );
      if (changed == 0) missingIds.add(r.id);
    }
    final List<int> insertedIds = <int>[
      for (final DictionaryHistoryCompanion item in inserted)
        await into(dictionaryHistory).insert(item),
    ];
    return (insertedIds: insertedIds, missingIds: missingIds);
  });

  Future<int> clearDictionaryHistory() => delete(dictionaryHistory).go();

  // ── clipboard history ──────────────────
  Future<List<ClipboardHistoryRow>> getAllClipboardHistory() => (select(
    clipboardHistory,
  )..orderBy([(t) => OrderingTerm.asc(t.position)])).get();

  Future<void> replaceAllClipboardHistory(
    List<ClipboardHistoryCompanion> items,
  ) => transaction(() async {
    await delete(clipboardHistory).go();
    await batch((b) {
      for (final item in items) {
        b.insert(clipboardHistory, item);
      }
    });
  });

  Future<int> clearClipboardHistory() => delete(clipboardHistory).go();

  // ── epub books ──────────────────────────────────────────────────
  Future<List<EpubBookRow>> getAllEpubBooks() => (select(
    epubBooks,
  )..orderBy([(t) => OrderingTerm.desc(t.importedAt)])).get();

  /// 全部书的瘦投影（[EpubBookMeta]，与 [getAllEpubBooks] 同序：importedAt 降序）。
  ///
  /// 只要 title / uid / importedAt / format 等小列的调用方（书架映射、统计事实面、
  /// 导入重复检查、远端去重）走这里，不再把每本几十 KB 的 `chaptersJson` / `tocJson`
  /// 整库拉一遍再丢掉。
  ///
  /// [matchingBookKey]：只取与这本书「同名判定」相关的行——它自己、与它库内标题
  /// 同名的书、以及标题等于 [orTitle] 的书。统计事实面按书读时靠这一小撮行判
  /// 「标题在库里是否唯一」（legacy 无身份行按标题反查身份），结果与整库判定一致。
  ///
  /// [uids]：只取这些 uid 的书（合集成员按 uid 整批取卡片信息用）。
  /// [sharingTitle]：只取入库判重要看的行——与标题 [sharingTitle] 同身份
  /// （[sanitizeTtuFilename] 相同）的书，以及占着它的后缀名 `[sharingTitle] (n)` 的书。
  /// 书行的 `book_key` 就是净化后的标题（在线漫画行例外，按 `title` 认），所以这是
  /// 主键 / 标题索引上的几次定位，与书库大小无关；每导入一本书都要判几次重，整表读
  /// 会让一轮扫描是「新书数 × 书库」。返回的是候选行，是否同名仍由调用方按净化键定。
  Future<List<EpubBookMeta>> getEpubBookMetas({
    Iterable<String>? uids,
    String? matchingBookKey,
    String? orTitle,
    String? sharingTitle,
  }) async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[
            epubBooks.bookKey,
            epubBooks.uid,
            epubBooks.title,
            epubBooks.format,
            epubBooks.importedAt,
            epubBooks.localAddedAt,
            epubBooks.extractDir,
            epubBooks.completedAt,
          ])
          ..orderBy(<OrderingTerm>[OrderingTerm.desc(epubBooks.importedAt)]);
    if (uids != null) query.where(epubBooks.uid.isInIndexedKeys(uids));
    if (matchingBookKey != null) {
      final Expression<bool> sameTitleAsBook = epubBooks.title.isInQuery(
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[epubBooks.title])
          ..where(epubBooks.bookKey.equals(matchingBookKey)),
      );
      query.where(
        orTitle == null || orTitle.isEmpty
            ? epubBooks.bookKey.equals(matchingBookKey) | sameTitleAsBook
            : epubBooks.bookKey.equals(matchingBookKey) |
                  sameTitleAsBook |
                  epubBooks.title.equals(orTitle),
      );
    }
    if (sharingTitle != null) {
      // `X (` 开头的串 = `>= 'X ('` 且 `< 'X )'`（`)` 是 `(` 的后一个码位）。
      Expression<bool> suffixed(GeneratedColumn<String> column, String stem) =>
          column.isBiggerOrEqualValue('$stem(') &
          column.isSmallerThanValue('$stem)');
      final String suffixStem = '$sharingTitle ';
      final String suffixKeyStem = sanitizeTtuFilename('$suffixStem(');
      query.where(
        epubBooks.bookKey.equals(sanitizeTtuFilename(sharingTitle)) |
            epubBooks.title.equals(sharingTitle) |
            suffixed(
              epubBooks.bookKey,
              suffixKeyStem.substring(0, suffixKeyStem.length - 1),
            ) |
            suffixed(epubBooks.title, suffixStem),
      );
    }
    final List<TypedResult> rows = await query.get();
    return rows
        .map(
          (TypedResult row) => EpubBookMeta(
            bookKey: row.read(epubBooks.bookKey)!,
            uid: row.read(epubBooks.uid)!,
            title: row.read(epubBooks.title)!,
            format: row.read(epubBooks.format)!,
            importedAt: row.read(epubBooks.importedAt)!,
            localAddedAt: row.read(epubBooks.localAddedAt),
            extractDir: row.readWithConverter<StoredPath?, String>(
              epubBooks.extractDir,
            ),
            completedAt: row.read(epubBooks.completedAt),
          ),
        )
        .toList(growable: false);
  }

  /// 一本书每章字数的逗号串（`epub_books` 行上的标量表达式），口径见
  /// [getEpubBookShelfRows]；书单与它的内容戳共用同一份，不会各算各的。
  static const String _sectionCharsSql =
      // 嵌套 CASE 而不是 AND：SQLite 只保证 CASE 分支惰性求值，AND 两侧
      // 都可能被求值，而 json_type 碰到非法 JSON 会直接抛错。
      'CASE WHEN json_valid(chapters_json) THEN '
      "CASE WHEN json_type(chapters_json) = 'array' THEN ("
      'SELECT group_concat('
      "CASE WHEN c.type = 'object' THEN "
      "CASE WHEN json_type(c.value, '\$.characters') IN ('integer', 'real') "
      "THEN CAST(json_extract(c.value, '\$.characters') AS INTEGER) "
      "ELSE 0 END ELSE 0 END, ',' ORDER BY c.key) "
      'FROM json_each(epub_books.chapters_json) AS c'
      ') END END';

  /// 书架投影（[EpubBookShelfRow]，与 [getAllEpubBooks] 同序：importedAt 降序）。
  /// [bookKey] 非空时只取那一本（单本重建 MediaItem 与整架同一条派生，不分叉）。
  ///
  /// 每章字数在 SQLite 侧用 `json_each` 抽成逗号串，整段 `chapters_json` /
  /// `toc_json` 不出库。`chapters_json` 不是合法 JSON 数组时（空串、损坏）
  /// `CASE` 短路，不让一本坏行把整个书架查询炸掉；数组元素不是对象、或
  /// `characters` 缺失 / 不是数字时该章记 0。`group_concat(... ORDER BY key)`
  /// 钉死数组顺序（聚合顺序不能依赖扫描顺序）。
  Future<List<EpubBookShelfRow>> getEpubBookShelfRows({String? bookKey}) async {
    final List<QueryRow> rows = await customSelect(
      'SELECT book_key, uid, title, author, cover_path, extract_dir, '
      'chapter_count, format, source_metadata, '
      '$_sectionCharsSql AS section_chars '
      'FROM epub_books '
      '${bookKey == null ? '' : 'WHERE book_key = ? '}'
      'ORDER BY imported_at DESC',
      variables: <Variable<Object>>[
        if (bookKey != null) Variable<String>(bookKey),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{epubBooks},
    ).get();
    return rows
        .map((QueryRow row) {
          final String? chars = row.read<String?>('section_chars');
          return EpubBookShelfRow(
            bookKey: row.read<String>('book_key'),
            uid: row.read<String>('uid'),
            title: row.read<String>('title'),
            author: row.read<String?>('author'),
            coverPath: row.read<String?>('cover_path'),
            extractDir: const OptionalStoredPathConverter().fromSql(
              row.read<String>('extract_dir'),
            ),
            chapterCount: row.read<int>('chapter_count'),
            format: row.read<String>('format'),
            sourceMetadata: row.read<String?>('source_metadata'),
            sectionChars: chars == null || chars.isEmpty
                ? const <int>[]
                : chars.split(',').map(int.parse).toList(growable: false),
          );
        })
        .toList(growable: false);
  }

  /// 分卷归组投影（[EpubBookSeriesFacts]，与 [getAllEpubBooks] 同序）：归组只要
  /// 身份 / 书名 / 格式 / `sourceMetadata`，不把章节与目录 JSON 整表拉出来。
  Future<List<EpubBookSeriesFacts>> getEpubBookSeriesFacts() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[
            epubBooks.bookKey,
            epubBooks.uid,
            epubBooks.title,
            epubBooks.format,
            epubBooks.sourceMetadata,
            epubBooks.language,
          ])
          ..orderBy(<OrderingTerm>[OrderingTerm.desc(epubBooks.importedAt)]);
    final List<TypedResult> rows = await query.get();
    return rows
        .map(
          (TypedResult row) => EpubBookSeriesFacts(
            bookKey: row.read(epubBooks.bookKey)!,
            uid: row.read(epubBooks.uid)!,
            title: row.read(epubBooks.title)!,
            format: row.read(epubBooks.format)!,
            sourceMetadata: row.read(epubBooks.sourceMetadata),
            language: row.read(epubBooks.language),
          ),
        )
        .toList(growable: false);
  }

  /// 书架书单的内容戳：[getEpubBookShelfRows] 会读到的列每本书拼成一条（同序）。书行被写
  /// 之后与装载时那份相等 = 书单不用重载（BUG-793：任意导入 / 删除 / 改列路径都覆盖，
  /// 读完标记这类与书单无关的列不算变化）。
  ///
  /// 章节那一段用书单同一份每章字数（[_sectionCharsSql]），不拿 `chapters_json` 的长度
  /// 代替：字数按新口径重算、字幕书换字幕都只改数字，位数不变时整份 JSON 长度也不变，
  /// 书架进度就会停在旧总字数上。
  Future<List<String>> getEpubBookShelfStamp() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT book_key || char(31) || uid || char(31) || title || char(31) || '
      "IFNULL(author, char(30)) || char(31) || IFNULL(cover_path, char(30)) || "
      'char(31) || extract_dir || char(31) || chapter_count || char(31) || '
      'format || char(31) || imported_at || char(31) || '
      "IFNULL($_sectionCharsSql, char(30)) || char(31) || "
      'IFNULL(source_metadata, char(30)) AS stamp '
      'FROM epub_books ORDER BY imported_at DESC',
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{epubBooks},
    ).get();
    return rows
        .map((QueryRow row) => row.read<String>('stamp'))
        .toList(growable: false);
  }

  /// `book_key` → 本机稳定 uid；空 uid 行不进表（查不到 = 无阅读记录）。
  Future<Map<String, String>> getEpubBookUidsByKey() async {
    final List<TypedResult> rows =
        await (selectOnly(epubBooks)..addColumns(<Expression<Object>>[
              epubBooks.bookKey,
              epubBooks.uid,
            ]))
            .get();
    return <String, String>{
      for (final TypedResult row in rows)
        if (row.read(epubBooks.uid)! case final String uid when uid.isNotEmpty)
          row.read(epubBooks.bookKey)!: uid,
    };
  }

  Future<EpubBookRow?> getEpubBook(String bookKey) => (select(
    epubBooks,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  /// 按 extractDir 反查书（CSS 编辑器只有 extractDir，需拿 bookKey 记 book_custom_css）。
  Future<EpubBookRow?> getEpubBookByExtractDir(StoredPath extractDir) =>
      (select(epubBooks)
            ..where((t) => t.extractDir.equalsValue(extractDir))
            ..limit(1))
          .getSingleOrNull();

  // ── 读完标记（`completed_at` + 它的 LWW 戳 `completed_stamp_at`，v187 段 4）──
  //
  // 这一对列只经下面三个写口写（`insertEpubBook` 收到带标记的行时同样盖戳），守卫
  // `fushi/test/database/epub_book_finish_mark_single_writer_test.dart`：
  // - 本机写（手动标记 / 取消、阅读器读到末尾、外部阅读器导入、重置进度）盖
  //   [localSyncStampAfter]——严格新于已存戳，时钟略快的对端写下的戳也压得住；
  // - 落地对端的标记（互联 / 云同步）只在对端戳按 [syncStampToLand] 严格较新时写，戳取
  //   对端的（截到未来余量内）。
  // 标记与戳在同一个事务里读-比较-写，没有「只写标记、忘了盖戳」的写法。

  /// 本机把 [bookKey] 的书标记为「已读完」（[at] 非 null）或清除完成（[at] == null），
  /// 并盖本机写的戳。书架卡菜单 / 批量 / 合集动作 / CLI·AI 操作（经 `setBooksFinished`）、
  /// 重置进度（`clearBooksFinished`）调用。返回受影响行数。有声书共用同一列（其配对
  /// EpubBooks 行的 bookKey），故无需 SRT 专用方法。
  ///
  /// 值没变（取消一本本来就没读完的书）也盖戳：这是用户此刻的意图，同步时它要压过别的
  /// 设备更早写下的标记（与视频「标记未看」同一语义）。
  Future<int> setEpubBookCompleted(
    String bookKey,
    DateTime? at, {
    int? nowMs,
  }) => setEpubBooksCompleted(<String>[bookKey], at, nowMs: nowMs);

  /// [setEpubBookCompleted] 的批量版（单本就是一个元素的批量）：一个事务，戳一次读齐，
  /// 盖同一个新戳的书一条语句写。多本不在循环里逐本调（lint `fushi_batch_db_writes`）。
  Future<int> setEpubBooksCompleted(
    Iterable<String> bookKeys,
    DateTime? at, {
    int? nowMs,
  }) async {
    final Set<String> keys = bookKeys.toSet();
    if (keys.isEmpty) return 0;
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      final Map<int, List<String>> byStamp = <int, List<String>>{};
      for (final TypedResult row
          in await (selectOnly(epubBooks)
                ..addColumns(<Expression<Object>>[
                  epubBooks.bookKey,
                  epubBooks.completedStampAt,
                ])
                ..where(epubBooks.bookKey.isInKeys(keys)))
              .get()) {
        final int stamp = localSyncStampAfter(
          row.read(epubBooks.completedStampAt)!,
          nowMs: now,
        );
        (byStamp[stamp] ??= <String>[]).add(row.read(epubBooks.bookKey)!);
      }
      int written = 0;
      for (final MapEntry<int, List<String>> e in byStamp.entries) {
        written +=
            await (update(
              epubBooks,
            )..where((t) => t.bookKey.isInKeys(e.value))).write(
              EpubBooksCompanion(
                completedAt: Value<DateTime?>(at),
                completedStampAt: Value<int>(e.key),
              ),
            );
      }
      return written;
    });
  }

  /// 读到全书末尾时自动写完成时间戳——仅在当前未完成（completed_at IS NULL）时写入，
  /// 幂等：已手动/已自动完成过的书重复读到末尾不刷新时间戳（也不重盖戳），绝不覆盖用户
  /// 已手动清除的状态（用户取消完成后再读到末尾会重新自动置上，属预期）。写了就盖本机写
  /// 的戳。返回受影响行数。
  Future<int> markEpubBookCompletedIfUnset(
    String bookKey,
    DateTime at, {
    int? nowMs,
  }) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      final int? stored = await _epubBookCompletedStamp(
        bookKey,
        onlyUnfinished: true,
      );
      if (stored == null) return 0;
      return (update(epubBooks)
            ..where((t) => t.bookKey.equals(bookKey) & t.completedAt.isNull()))
          .write(
            EpubBooksCompanion(
              completedAt: Value<DateTime?>(at),
              completedStampAt: Value<int>(
                localSyncStampAfter(stored, nowMs: now),
              ),
            ),
          );
    });
  }

  /// 落地对端的读完标记（互联 / 云同步的唯一落地写口）：对端戳 [stampAt] 按
  /// [syncStampToLand] 严格新于本机已存戳才写，含显式取消（[completedAtMs] 为 null 或
  /// ≤ 0）；写下的戳是对端的（截到未来余量内）。本机没有这本书 / 对端戳不新 → 不写，
  /// 返回 false。不报给追番：那是别的设备上的标记（`LibraryFinishTracking` 只管本机
  /// 亲手标的）。
  Future<bool> landEpubBookCompleted(
    String bookKey, {
    required int? completedAtMs,
    required int stampAt,
    int? nowMs,
  }) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() async {
      final int? stored = await _epubBookCompletedStamp(bookKey);
      if (stored == null) return false;
      final int? landed = syncStampToLand(stampAt, stored, nowMs: now);
      if (landed == null) return false;
      await (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
        EpubBooksCompanion(
          completedAt: Value<DateTime?>(
            completedAtMs != null && completedAtMs > 0
                ? DateTime.fromMillisecondsSinceEpoch(completedAtMs)
                : null,
          ),
          completedStampAt: Value<int>(landed),
        ),
      );
      return true;
    });
  }

  /// 本机写过读完标记的书（`completed_stamp_at > 0`，含显式取消过的）：bookKey →
  /// （标记时刻毫秒，null = 未读完 / 已取消；戳）。同步清单（引擎
  /// `loadLocalBookFinishMarkManifest`）从这里读。
  Future<Map<String, ({int? completedAtMs, int stampAt})>>
  getEpubBookFinishMarks() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[
            epubBooks.bookKey,
            epubBooks.completedAt,
            epubBooks.completedStampAt,
          ])
          ..where(epubBooks.completedStampAt.isBiggerThanValue(0));
    return <String, ({int? completedAtMs, int stampAt})>{
      for (final TypedResult row in await query.get())
        row.read(epubBooks.bookKey)!: (
          completedAtMs: row
              .read(epubBooks.completedAt)
              ?.millisecondsSinceEpoch,
          stampAt: row.read(epubBooks.completedStampAt)!,
        ),
    };
  }

  /// [bookKey] 这本书已存的读完标记戳；书不在库（[onlyUnfinished] 时：或已读完）→ null。
  Future<int?> _epubBookCompletedStamp(
    String bookKey, {
    bool onlyUnfinished = false,
  }) async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[epubBooks.completedStampAt])
          ..where(
            onlyUnfinished
                ? epubBooks.bookKey.equals(bookKey) &
                      epubBooks.completedAt.isNull()
                : epubBooks.bookKey.equals(bookKey),
          )
          ..limit(1);
    final TypedResult? row = await query.getSingleOrNull();
    return row?.read(epubBooks.completedStampAt);
  }

  /// 当前所有「已完成」书的 bookKey 集合（completed_at 非 null），供书架概览
  /// 「Completed」统计与卡片完成角标一次性取用（EPUB 小说卡按自身 bookKey、有声书
  /// SRT 卡按其配对 bookKey 命中同一集合）。
  Future<Set<String>> getCompletedEpubBookKeys() async {
    final List<TypedResult> rows = await _completedEpubBookKeysQuery().get();
    return rows.map((TypedResult row) => row.read(epubBooks.bookKey)!).toSet();
  }

  /// [getCompletedEpubBookKeys] 的响应式版本：`epub_books` 每次写入都重跑，读完集
  /// 的任何写口（书架菜单 / 批量、阅读器读到末尾、ctl / AI ops、互联同步）写库后
  /// 消费方自动拿到新值，不再靠各写点手动失效 provider。消费方按集合 `.distinct`。
  Stream<Set<String>> watchCompletedEpubBookKeys() =>
      _completedEpubBookKeysQuery().watch().map(
        (List<TypedResult> rows) => <String>{
          for (final TypedResult row in rows) row.read(epubBooks.bookKey)!,
        },
      );

  JoinedSelectStatement<HasResultSet, dynamic> _completedEpubBookKeysQuery() =>
      selectOnly(epubBooks)
        ..addColumns(<Expression<Object>>[epubBooks.bookKey])
        ..where(epubBooks.completedAt.isNotNull());

  /// 写过读完标记的书 → 它的戳（`completed_stamp_at > 0`）。自动同步观察者
  /// （`installCollectionsSyncWatcher`）据它在本机标记 / 取消后排一轮轻量同步：戳在每个
  /// 写口都会前进，连「取消一本本来就没读完的书」这种值不变的写也看得见。
  Stream<Map<String, int>> watchEpubBookFinishMarkStamps() =>
      (selectOnly(epubBooks)
            ..addColumns(<Expression<Object>>[
              epubBooks.bookKey,
              epubBooks.completedStampAt,
            ])
            ..where(epubBooks.completedStampAt.isBiggerThanValue(0)))
          .watch()
          .map(
            (List<TypedResult> rows) => <String, int>{
              for (final TypedResult row in rows)
                row.read(epubBooks.bookKey)!: row.read(
                  epubBooks.completedStampAt,
                )!,
            },
          );

  /// v115：还没有 ISBN 的 EPUB（`format='epub'` 且 `isbn IS NULL`）的
  /// `(bookKey, extractDir)`，供引擎侧 `backfillEpubIsbns` 只读 OPF 回填。PDF /
  /// 漫画不在内：前者没有 OPF，后者的解压树是页图 + manga.json。
  Future<List<({String bookKey, StoredPath? extractDir})>>
  getEpubBooksMissingIsbn() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[
            epubBooks.bookKey,
            epubBooks.extractDir,
          ])
          ..where(
            epubBooks.isbn.isNull() &
                epubBooks.format.equals(BookFormat.epub.dbValue),
          );
    final List<TypedResult> rows = await query.get();
    return <({String bookKey, StoredPath? extractDir})>[
      for (final TypedResult row in rows)
        (
          bookKey: row.read(epubBooks.bookKey)!,
          extractDir: row.readWithConverter<StoredPath?, String>(
            epubBooks.extractDir,
          ),
        ),
    ];
  }

  /// v115：只写一本书的 ISBN（调用方负责传已规范化的 ISBN-13）。只在列仍为空时
  /// 写入——回填与用户/导入已写的值并发时不覆盖先到的值。返回受影响行数。
  Future<int> setEpubBookIsbnIfMissing(String bookKey, String isbn) =>
      (update(epubBooks)
            ..where((t) => t.bookKey.equals(bookKey) & t.isbn.isNull()))
          .write(EpubBooksCompanion(isbn: Value<String?>(isbn)));

  /// 还没写过 `sourceMetadata` 的 EPUB（`format='epub'` 且列为空）的
  /// `(bookKey, extractDir)`，供引擎侧 `backfillEpubSeries` 只读 OPF 回填系列声明
  /// （n4KC1azJvw）。导入时已写过系列描述符（含「没有声明」标记）或带别的描述符
  /// （在线 / 网页小说）的书不在内。
  Future<List<({String bookKey, StoredPath? extractDir})>>
  getEpubBooksMissingSourceMetadata() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(epubBooks)
          ..addColumns(<Expression<Object>>[
            epubBooks.bookKey,
            epubBooks.extractDir,
          ])
          ..where(
            epubBooks.sourceMetadata.isNull() &
                epubBooks.format.equals(BookFormat.epub.dbValue),
          );
    final List<TypedResult> rows = await query.get();
    return <({String bookKey, StoredPath? extractDir})>[
      for (final TypedResult row in rows)
        (
          bookKey: row.read(epubBooks.bookKey)!,
          extractDir: row.readWithConverter<StoredPath?, String>(
            epubBooks.extractDir,
          ),
        ),
    ];
  }

  /// 只在 `sourceMetadata` 仍为空时写入（回填与导入 / 在线描述符并发时不覆盖先到
  /// 的值）。返回受影响行数。
  Future<int> setEpubBookSourceMetadataIfMissing(
    String bookKey,
    String sourceMetadata,
  ) =>
      (update(epubBooks)..where(
            (t) => t.bookKey.equals(bookKey) & t.sourceMetadata.isNull(),
          ))
          .write(
            EpubBooksCompanion(sourceMetadata: Value<String?>(sourceMetadata)),
          );

  /// Inserts a book; returns its bookKey (the primary key) on success.
  ///
  /// v81：companion 未携带（或空）本机稳定 uid 时在此**单点自动生成**——
  /// 全部导入方（epub/manga/pdf/远端下载/格式重建）零改动即获得身份列。
  ///
  /// v118：`localAddedAt`（本机开始拥有的时刻）同样在此单点补齐——未携带即
  /// 当时 now。本地导入、互联下载、云同步拉下全经这里落行，所以「本机首次拥有」
  /// 只有这一个写入口；互联下载随后把 `importedAt` 改写成对端入库时刻（BUG-3452），
  /// 不碰本列。备份恢复 / 合并导入是整行 SQL 搬运、不经此处，**保留备份内的值**：
  /// 备份是某一时刻的快照，恢复它是重现当时的拥有事实，而不是用户在知道某次删除
  /// 之后又主动取回了它——快照之后别处发生的「从所有设备删除」理应照常对它弹确认；
  /// 写成恢复时刻会让一次整库恢复把快照之后被删掉的所有条目静默留下。
  ///
  /// v187 段 4：读完标记的戳不由调用方给——行带着已读完的 `completedAt` 落库时在此
  /// 盖本机写的戳（= 现在），否则为 0（与读完标记的其余写口同一纪律，见
  /// [setEpubBookCompleted]）。
  Future<String> insertEpubBook(EpubBooksCompanion book) async {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final bool finished =
        book.completedAt.present && book.completedAt.value != null;
    final EpubBooksCompanion stamped = book.copyWith(
      completedStampAt: Value<int>(finished ? nowMs : 0),
    );
    final EpubBooksCompanion withLocalAddedAt = stamped.localAddedAt.present
        ? stamped
        : stamped.copyWith(localAddedAt: Value<int?>(nowMs));
    final EpubBooksCompanion withUid =
        (withLocalAddedAt.uid.present && withLocalAddedAt.uid.value.isNotEmpty)
        ? withLocalAddedAt
        : withLocalAddedAt.copyWith(uid: Value(generateEpubBookUid()));
    // 三条语句一个事务：一次 fsync 而非三次，且书架那类表级
    // 监听只在提交时收到一次失效，而不是每条语句各触发一次书架重算。
    await transaction(() async {
      await into(epubBooks).insert(withUid);
      final LibraryInsertCapture? capture = LibraryInsertCapture._of(this);
      if (capture != null)
        await capture._record(await getEpubBook(withUid.bookKey.value));
      final String wireKey = collectionBookWireKey(
        bookKey: withUid.bookKey.value,
        sourceMetadata: withUid.sourceMetadata.present
            ? withUid.sourceMetadata.value
            : null,
      );
      await _promoteEpubCollectionPassthroughInTx(
        uid: withUid.uid.value,
        wireKeys: <String>{withUid.bookKey.value, wireKey},
      );
      // Re-adding a book cancels any prior deletion tombstone so a later merge
      // may bring its data again (TODO-1195 part B).
      await clearBookTombstone(book.bookKey.value);
      // 删除传播：重新导入同 bookKey 的书清除其 sync 删除墓碑（防「删了又加、墓碑还在」
      // 被 compare 误判成待删）。
      await clearSyncDeletionTombstone('book', book.bookKey.value);
    });
    return book.bookKey.value;
  }

  /// 按本机稳定 uid 取书（v81；身份与展示解耦的读取口）。
  Future<EpubBookRow?> getEpubBookByUid(String uid) => (select(
    epubBooks,
  )..where((t) => t.uid.equalsIndexedKey(uid))).getSingleOrNull();

  /// bookKey → 本机稳定 uid 换算口（v82；wire/备份/旧偏好等 bookKey 面貌
  /// 冻结的通道在落 uid 键子表前经此换算）。书不在库返回 null——调用方沿用
  /// no-op 语义（host service 写入闸门同款），不得用 bookKey 兜底写入。
  Future<String?> resolveEpubBookUid(String bookKey) async {
    final String? uid =
        await (selectOnly(epubBooks)
              ..addColumns([epubBooks.uid])
              ..where(epubBooks.bookKey.equals(bookKey)))
            .map((r) => r.read(epubBooks.uid))
            .getSingleOrNull();
    return (uid == null || uid.isEmpty) ? null : uid;
  }

  // uid → bookKey 反向换算口 resolveEpubBookKeyByUid（[resolveEpubBookUid]
  // 的对偶）定义在 database_library.part.dart——墓碑键域归一
  // （_tombstoneEntryKeyOf）在那个 mixin 里，而本 mixin 在 on 链上位于其上，
  // 方法只能住在被依赖侧。

  // ── book tombstones (TODO-1195 part B) ──────────────────────────────
  /// Records that [bookKey] was deleted, so a subsequent backup MERGE import
  /// never resurrects it from an old backup. Idempotent (upsert on the PK).
  Future<void> insertBookTombstone(String bookKey) =>
      into(bookTombstones).insertOnConflictUpdate(
        BookTombstonesCompanion.insert(
          bookKey: bookKey,
          deletedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );

  /// Removes the deletion tombstone for [bookKey] (called when the book is
  /// re-added). Returns the number of rows deleted (0 when none existed).
  Future<int> clearBookTombstone(String bookKey) =>
      (delete(bookTombstones)..where((t) => t.bookKey.equals(bookKey))).go();

  /// The set of book_keys currently tombstoned (deleted and not re-added).
  Future<Set<String>> getBookTombstoneKeys() async {
    final List<BookTombstoneRow> rows = await select(bookTombstones).get();
    return rows.map((BookTombstoneRow r) => r.bookKey).toSet();
  }

  // ── statistics tombstones (TODO-1204 后续：统计删除) ─────────────────

  /// 记一条统计删除墓碑 (title, sourceType)：用户在统计页删除某本书/视频的统计后，
  /// 云同步 [applySnapshotToLocal] 与备份合并 MAX-union INSERT 会跳过它，避免 peer /
  /// 旧备份把删掉的书统计复活。幂等（upsert on PK {title, sourceType}）。
  Future<void> insertStatisticsTombstone(String title, String sourceType) =>
      into(statisticsTombstones).insertOnConflictUpdate(
        StatisticsTombstonesCompanion.insert(
          title: title,
          sourceType: sourceType,
          deletedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );

  /// 写入 / 抬高一条按身份墓碑：同键只在 [deletedAt] 严格更大时覆盖（碑戳只增
  /// 不减，BUG-2220）。本机删除与同步 / 备份落地都经这里。比较按 [syncStampNewer]、
  /// 落地戳截到 [capFutureSyncStamp]（BUG-3367 毒戳纪律）；返回写完之后这块碑**实际存着**
  /// 的删除戳（对端的毒戳碑没压过已存碑时就是已存值），调用方拿它判哪些段被压
  /// （[applyStudySegmentTombstone]）。
  ///
  /// v105：碑按 [profileId]（null = 当前激活 Profile）分区。
  Future<int> upsertStudySegmentTombstone({
    required String mediaKind,
    required String mediaKey,
    required int deletedAt,
    int? profileId,
    int? nowMs,
  }) async {
    final int scope = profileId ?? await resolveActiveProfileId();
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    await into(studySegmentTombstones).insert(
      _studySegmentTombstoneRow(
        scope,
        mediaKind,
        mediaKey,
        capFutureSyncStamp(deletedAt, nowMs: now),
      ),
      onConflict: _studySegmentTombstoneRaise(deletedAt, nowMs: now),
    );
    final StudySegmentTombstoneRow stored =
        await (select(studySegmentTombstones)..where(
              (t) =>
                  t.profileId.equals(scope) &
                  t.mediaKind.equals(mediaKind) &
                  t.mediaKey.equals(mediaKey),
            ))
            .getSingle();
    return stored.deletedAt;
  }

  StudySegmentTombstonesCompanion _studySegmentTombstoneRow(
    int profileId,
    String mediaKind,
    String mediaKey,
    int deletedAt,
  ) => StudySegmentTombstonesCompanion.insert(
    profileId: Value(profileId),
    mediaKind: mediaKind,
    mediaKey: mediaKey,
    deletedAt: deletedAt,
  );

  /// 同键碑只在 [deletedAt] 严格更大时覆盖（碑戳只增不减，BUG-2220）；「更大」按
  /// [storedSyncStampOlderThan]，写下的是 [capFutureSyncStamp] 截过的戳。
  DoUpdate<$StudySegmentTombstonesTable, StudySegmentTombstoneRow>
  _studySegmentTombstoneRaise(int deletedAt, {required int nowMs}) => DoUpdate(
    (old) => StudySegmentTombstonesCompanion(
      deletedAt: Value(capFutureSyncStamp(deletedAt, nowMs: nowMs)),
    ),
    target: [
      studySegmentTombstones.profileId,
      studySegmentTombstones.mediaKind,
      studySegmentTombstones.mediaKey,
    ],
    where: (old) =>
        storedSyncStampOlderThan(old.deletedAt, deletedAt, nowMs: nowMs),
  );

  /// v92：删某媒体的 `study_segments` 事实 + 立按身份的墓碑（同一事务）。墓碑
  /// 语义（BUG-2214 / BUG-2220）：压制 `startAt < deletedAt` 的段——删除之后开始的
  /// 新段（时钟下一次开段）自然存活，墓碑不需要清、也永不退场；碑戳只增不减
  /// （重复删只抬高、绝不倒退）。
  ///
  /// v105：只删 [profileId]（null = 当前激活 Profile）的段、只立该 Profile 的碑。
  Future<int> deleteStudySegmentsForMedia({
    required String mediaKind,
    required String mediaKey,
    int? profileId,
  }) => deleteStudySegmentsForMediaKeys(
    mediaKind: mediaKind,
    mediaKeys: <String>[mediaKey],
    profileId: profileId,
  );

  /// [deleteStudySegmentsForMedia] 的批量形态（BUG-4748）：一个事务、`IN` 分块删段，
  /// 每个身份一条碑走同一个 batch——视频库一次删上万条时不再是上万个事务。
  /// 语义与逐条调用一致（同一 Profile 判据、同一碑戳只增规则）。返回删掉的段数。
  Future<int> deleteStudySegmentsForMediaKeys({
    required String mediaKind,
    required Iterable<String> mediaKeys,
    int? profileId,
  }) {
    final List<String> keys = mediaKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return Future<int>.value(0);
    return transaction(() async {
      final int scope = profileId ?? await resolveActiveProfileId();
      final int deletedAt = DateTime.now().millisecondsSinceEpoch;
      int removed = 0;
      for (final List<String> chunk in _chunkForSqlVariables<String>(
        keys,
        _kVideoDeleteChunkSize,
      )) {
        removed +=
            await (delete(studySegments)..where(
                  (t) =>
                      t.profileId.equals(scope) &
                      t.mediaKind.equals(mediaKind) &
                      t.mediaKey.isInKeys(chunk),
                ))
                .go();
      }
      await batch((Batch b) {
        for (final String key in keys) {
          b.insert(
            studySegmentTombstones,
            _studySegmentTombstoneRow(scope, mediaKind, key, deletedAt),
            onConflict: _studySegmentTombstoneRaise(
              deletedAt,
              nowMs: deletedAt,
            ),
          );
        }
      });
      return removed;
    });
  }

  /// v92：清空某媒体种类的全部段（统计页「清空全部」）。BUG-2215：清空前对该种类
  /// **每个身份**逐一立碑（`deletedAt = now`）再删行——否则互联 / 云同步下次聚合把
  /// 对端持有的全部历史整批回灌。新墓碑语义只压制 `startAt < deletedAt` 的段，立碑
  /// 不再「毒化身份空间」：之后再读同一本书开的新段照常存活。返回删掉的段数。
  ///
  /// v105：只清 [profileId]（null = 当前激活 Profile）的段与碑。
  Future<int> clearStudySegments(String mediaKind, {int? profileId}) =>
      transaction(() async {
        final int scope = profileId ?? await resolveActiveProfileId();
        final int now = DateTime.now().millisecondsSinceEpoch;
        final List<QueryRow> keys = await customSelect(
          'SELECT DISTINCT media_key FROM study_segments '
          'WHERE profile_id = ? AND media_kind = ?',
          variables: [Variable.withInt(scope), Variable.withString(mediaKind)],
          readsFrom: {studySegments},
        ).get();
        for (final QueryRow row in keys) {
          await upsertStudySegmentTombstone(
            mediaKind: mediaKind,
            mediaKey: row.read<String>('media_key'),
            deletedAt: now,
            profileId: scope,
          );
        }
        return (delete(studySegments)..where(
              (t) => t.profileId.equals(scope) & t.mediaKind.equals(mediaKind),
            ))
            .go();
      });

  /// 用户在时段明细里删某媒体某几天的统计：段**写零**而不是删行——零值就是一次新的
  /// 绝对值写（`updatedAt = now`），经既有 LWW 同步（`upsertStudySegmentsIfNewer` /
  /// 聚合 merge 同 uid 取 updatedAt 大者）自然传到对端，不需要 per-uid 墓碑或新 wire
  /// 字段；读取端对零行本就无贡献（活动流过滤、日面求和为 0、最近观看排除）。
  /// 返回改写的行数。
  ///
  /// v105：只写零当前激活 Profile 的段（时段明细里看到的就是这一份）。
  Future<int> zeroStudySegmentsOnDays({
    required String mediaKind,
    required String mediaKey,
    required Set<String> dateKeys,
  }) async {
    if (dateKeys.isEmpty || mediaKey.isEmpty) return 0;
    final int profileId = await resolveActiveProfileId();
    return (update(studySegments)..where(
          (t) =>
              t.profileId.equals(profileId) &
              t.mediaKind.equals(mediaKind) &
              t.mediaKey.equals(mediaKey) &
              t.dateKey.isInKeys(dateKeys),
        ))
        .write(
          StudySegmentsCompanion(
            durationMs: const Value(0),
            chars: const Value(0),
            pages: const Value(0),
            lookups: const Value(0),
            updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
  }

  /// 按 uid 写零（会话流「删这一次会话」的段侧原语，与 [zeroStudySegmentsOnDays]
  /// 同语义：零值 = 一次新的绝对值写，经 uid LWW 同步传到对端；**不**立按身份的
  /// 墓碑——墓碑压制 `startAt < deletedAt` 的全部段，会连这本书的整段历史一起压死）。
  /// 返回改写的行数。
  Future<int> zeroStudySegmentsByUids(Set<String> uids) {
    if (uids.isEmpty) return Future<int>.value(0);
    return (update(studySegments)..where((t) => t.uid.isInKeys(uids))).write(
      StudySegmentsCompanion(
        durationMs: const Value(0),
        chars: const Value(0),
        pages: const Value(0),
        lookups: const Value(0),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// 删一次学习会话（统计页会话流每行的垃圾桶）：组成它的段写零（同步安全）；游戏
  /// 会话另有 `galgame_sessions` 骨架行 [gameSessionId]，硬删（游戏统计不出本机，
  /// BUG-2221）。同一事务。不动收藏 / 制卡历史 / 查词计数、不立墓碑、不动视频覆盖并集
  /// （与按天删同一「只清纯统计」边界）。
  Future<void> deleteStudySession({
    required Set<String> segmentUids,
    int? gameSessionId,
  }) => transaction(() async {
    await zeroStudySegmentsByUids(segmentUids);
    if (gameSessionId != null) {
      await (delete(
        galgameSessions,
      )..where((t) => t.id.equals(gameSessionId))).go();
    }
  });

  /// 批量删学习会话（统计页会话区块的「清除全部会话」）：语义与 [deleteStudySession]
  /// 逐条调用逐字节一致（段写零 + 游戏骨架行硬删、不立墓碑），只是收进**一个**事务
  /// ——会话流常年几十上百条，逐条一个事务在移动端能卡住整个 UI 帧。
  Future<void> deleteStudySessions({
    required Set<String> segmentUids,
    List<int> gameSessionIds = const <int>[],
  }) => transaction(() async {
    await zeroStudySegmentsByUids(segmentUids);
    if (gameSessionIds.isNotEmpty) {
      await (delete(
        galgameSessions,
      )..where((t) => t.id.isInKeys(gameSessionIds))).go();
    }
  });

  /// 编辑一次学习会话（统计页会话流每行的铅笔）：按 uid 逐段写**绝对值**
  /// （起止时刻 / dateKey / hour / 字数），游戏会话另有 `galgame_sessions` 骨架行
  /// 同步平移。同一事务。
  ///
  /// 与 [deleteStudySession] 同一条纪律：调用方**不要**直接进这里，走
  /// `fushi/lib/src/stats/study_sessions.dart` 的 `applyStudySessionEdit`——它先让
  /// 段 uid 在在跑的 `StudyClock` 上退役，否则时钟下一个 tick 会把刚改完的段按旧
  /// 绝对值原样写回去（「改了又弹回来」）。
  ///
  /// [insertSegments] 是游戏会话的特例：游玩骨架行可能一条字数段都没有（纯时长
  /// 会话），此时改字数没有任何行可写，只能新建一条与骨架区间相交的 chars-only 段
  /// ——正是 hook 记字数时写的那种行，下次派生会被同一个骨架吸收回去。
  ///
  /// 段墓碑（`startAt < deletedAt` 压制）在这里**不**拦：编辑是用户的显式绝对值写。
  /// 只有「先清空该媒体统计立了碑、又把老会话往更早的日期改」这一条极窄路径能撞上
  /// ——那种行本地存活、下次同步落地时被碑压掉，与手动改早任何一段的结果一致。
  Future<void> updateStudySession({
    required List<StudySegmentsCompanion> segments,
    List<StudySegmentsCompanion> insertSegments =
        const <StudySegmentsCompanion>[],
    int? gameSessionId,
    int? gameStartMs,
    int? gameEndMs,
  }) async {
    // 骨架行的日键在事务之外派生（读偏好表）：deferred 事务里先读后写会在升写锁时撞上
    // 别的进程直接回 SQLITE_BUSY（见 [recordMiningEvent]）。
    final String? gameDateKey = gameEndMs == null
        ? null
        : await galgameSessionDateKeyOf(gameEndMs);
    await transaction(() async {
      for (final StudySegmentsCompanion row in segments) {
        await (update(
          studySegments,
        )..where((t) => t.uid.equals(row.uid.value))).write(row);
      }
      for (final StudySegmentsCompanion row in insertSegments) {
        await into(
          studySegments,
        ).insertOnConflictUpdate(await _stampStudySegmentProfile(row));
      }
      if (gameSessionId != null &&
          gameStartMs != null &&
          gameEndMs != null &&
          gameDateKey != null) {
        await (update(
          galgameSessions,
        )..where((t) => t.id.equals(gameSessionId))).write(
          GalgameSessionsCompanion(
            startMs: Value(gameStartMs),
            endMs: Value(gameEndMs),
            // 日键随结束时刻重派生，与落库同一实现（BUG-5700）。
            dateKey: Value(gameDateKey),
          ),
        );
      }
    });
  }

  /// 时段明细 sheet 的「删这一条」（BUG-2108 用户诉求：看着不对的数据要能删）：
  /// 删某媒体在 [dateKeys] 这几天的**全部统计事实**——正是 sheet 那一行求和用到的
  /// 行集，不多不少。
  ///  * v92 段：按 uid 写零（[zeroStudySegmentsOnDays]，同步安全）；
  ///  * legacy 日行：按域删行（阅读按 title、视频按 bookUid / 无身份按 title）；
  ///    legacy wire 是 title 粒度 MAX-union，对端若还持有这几行会复活——旧数据的
  ///    旧口径已知边界，单机无影响；
  ///  * 游戏：删该游戏这几天的 galgame_sessions + legacy 活动行的 game 字数行
  ///    （游玩会话不进互联同步，无副作用）。
  /// 不动收藏 / 制卡历史 / 查词计数（与按媒体删同一「只清纯统计」边界）；不立墓碑
  /// （按天删不是「忘掉这部」，覆盖并集也不动——之后重看仍不计）。
  Future<void> deleteStatFactsOnDays({
    required String mediaKind,
    required String mediaKey,
    required String title,
    required Set<String> dateKeys,
  }) => transaction(() async {
    if (dateKeys.isEmpty) return;
    await zeroStudySegmentsOnDays(
      mediaKind: mediaKind,
      mediaKey: mediaKey,
      dateKeys: dateKeys,
    );
    // v105：游戏骨架行按当前 Profile 删；legacy 行只有归属 Profile 看得见，
    // 别的 Profile 的 sheet 里根本没有这几行可删（不再另设门）。
    final int profileId = await resolveActiveProfileId();
    final bool legacyVisible = await legacyStatsVisibleTo(profileId);
    switch (mediaKind) {
      case kActivityMediaBook:
        if (!legacyVisible) break;
        await (delete(readingStatistics)..where(
              (t) => t.title.equals(title) & t.dateKey.isInKeys(dateKeys),
            ))
            .go();
      case kActivityMediaVideo:
        if (!legacyVisible) break;
        await (delete(videoWatchStatistics)..where(
              (t) =>
                  (mediaKey.isNotEmpty
                      ? t.bookUid.equals(mediaKey)
                      : (t.bookUid.isNull() | t.bookUid.equals('')) &
                            t.title.equals(title)) &
                  t.dateKey.isInKeys(dateKeys),
            ))
            .go();
      case kActivityMediaGame:
        if (mediaKey.isNotEmpty) {
          await (delete(galgameSessions)..where(
                (t) =>
                    t.profileId.equals(profileId) &
                    t.gameId.equals(mediaKey) &
                    t.dateKey.isInKeys(dateKeys),
              ))
              .go();
        }
        if (!legacyVisible) break;
        await (delete(activityEvents)..where(
              (t) =>
                  t.eventType.equals(kActivityGame) &
                  (mediaKey.isNotEmpty
                      ? t.mediaKey.equals(mediaKey)
                      : t.title.equals(title)) &
                  t.dateKey.isInKeys(dateKeys),
            ))
            .go();
    }
  });

  /// 清除 (title, sourceType) 的统计删除墓碑（用户又读该书 / 查词、新写当日统计时
  /// 调用，让该书统计重新生效）。返回删除的行数（无墓碑时 0）。
  Future<int> clearStatisticsTombstone(String title, String sourceType) =>
      (delete(statisticsTombstones)..where(
            (t) => t.title.equals(title) & t.sourceType.equals(sourceType),
          ))
          .go();

  /// 当前全部统计墓碑键 (title, sourceType) 集合，供 [applySnapshotToLocal] 在写回
  /// 合并快照时按键跳过被删的书统计。
  Future<Set<(String, String)>> getStatisticsTombstoneKeys() async {
    final List<StatisticsTombstoneRow> rows = await select(
      statisticsTombstones,
    ).get();
    return rows
        .map((StatisticsTombstoneRow r) => (r.title, r.sourceType))
        .toSet();
  }

  /// 删除某本书（按 [title] 聚合）的**纯统计**：阅读时长/字数（reading_statistics）与
  /// 查词/制卡计数（lookup_mining_counters 的 book 行）。同一事务内立一条 book 墓碑，
  /// 防止云同步 / 备份合并把 peer / 旧备份里的旧数字复活。
  ///
  /// **不触碰用户内容**：不删 mined_sentences（制卡历史，收藏夹页展示、可跳回原文）、
  /// 不删 favorite_words / favorite_sentences（收藏）。小时日志（reading_hourly_logs）
  /// 只按 (dateKey, hour) 聚合、不带 title，无法按书精确清理，故不动（全局时段分布仍
  /// 含该书历史贡献，属已知精度边界）。
  ///
  /// v92：[bookKey] 非空时同一事务连带删该书的 `study_segments` 事实并立按身份的
  /// 墓碑（legacy 行仍按 title 删、按 (title, sourceType) 立碑——两套墓碑各管各的
  /// wire 家族）。
  Future<void> deleteReadingStatisticsForTitle(
    String title, {
    String? bookKey,
  }) => transaction(() async {
    if (bookKey != null && bookKey.isNotEmpty) {
      await deleteStudySegmentsForMedia(
        mediaKind: kActivityMediaBook,
        mediaKey: bookKey,
      );
    }
    await (delete(readingStatistics)..where((t) => t.title.equals(title))).go();
    await (delete(lookupMiningCounters)..where(
          (t) =>
              t.title.equals(title) &
              t.sourceType.equals(FushiDatabase.statSourceBook),
        ))
        .go();
    await insertStatisticsTombstone(title, FushiDatabase.statSourceBook);
  });

  /// 删除某视频的纯统计：观看时长/字幕字数（video_watch_statistics）与查词/制卡
  /// 计数（lookup_mining_counters 的 video 行）。同一事务内立一条 video 墓碑防复活。
  /// 与 [deleteReadingStatisticsForTitle] 同样不动收藏 / 制卡历史 / 小时日志。
  ///
  /// v76（v39 的删除侧收尾）：旧版按 [title] 连坐删——删 A 视频统计把同名 B 的
  /// per-uid 行一起删掉。改为身份感知：
  ///  - [bookUid] 非空 = 删该 uid 的行；[includeUnattributed] 再连带该 title 的
  ///    无身份遗留行（读取端把 unique-title 遗留行归并进该 uid 的 tile，删 tile
  ///    即删其展示的全部行——见 stat_shared 的身份分组契约）；
  ///  - [bookUid] 为 null = 只删该 title 的无身份遗留行（歧义遗留 tile）。
  ///    无身份判定 NULL 与 '' 都算（review-10：与展示层 `bookUid ?? ''` 的判据
  ///    对齐，防止未来写入方存 '' 造出「显示得出、删不掉」的行）。
  ///
  /// 墓碑维持 (title, sourceType) 粒度、且覆盖被删 uid 行的**无歧义**历史 title
  /// （review-6：改名视频的旧 title 行也被本删除清掉，墓碑不跟上会从旧备份复活；
  /// review4-1：历史 title 逐个过与展示层同源的歧义复核——库表同名 ≥2 或存在其它
  /// 身份的统计行 → 该 title 的无身份行显示在别的 tile 里，不扫不立碑）。
  /// wire 协议是 title 粒度，更细的墓碑对同步复活无判别力——代价是**双向**已知
  /// 限制：①被删视频的统计不被 peer 复活（目的）；②本 tile 自身 title 的同名幸存
  /// 视频来自 peer/备份的统计贡献同样被压制，直到其新的本地活动清碑（副作用；
  /// review-3 要求写明的另一半）。随 wire 升级 per-uid 一并解除。
  Future<void> deleteVideoStatisticsForIdentity({
    required String title,
    String? bookUid,
    bool includeUnattributed = false,
  }) {
    if (bookUid != null) {
      return deleteVideoStatisticsForIdentities(<VideoStatisticsIdentity>[
        (title: title, bookUid: bookUid),
      ], includeUnattributed: includeUnattributed);
    }
    // 歧义遗留 tile：tile 展示面就是该 title 的无身份行本身，按用户意图删，并立
    // 该 title 的碑。
    return transaction(() async {
      await _sweepUnattributedVideoStatistics(<String>[title]);
      await insertStatisticsTombstone(title, FushiDatabase.statSourceVideo);
    });
  }

  /// [deleteVideoStatisticsForIdentity]（有身份形态）的批量版（BUG-4748）：视频库
  /// 一次删上万条视频时，逐条调用 = 上万个事务 × 每条十来条查询。这里**一个事务**、
  /// 所有 `IN (...)` 分块、墓碑走 batch，查询数与条数无关（只与分块数有关）。
  ///
  /// 结果与按任意顺序逐条调用 [deleteVideoStatisticsForIdentity] 完全一致：
  /// - 每个身份的 study_segments + 按身份碑 + 「已看过区间」偏好（含按集 `#ep`
  ///   键）+ 该 uid 的观看行 / 查词计数行全删；
  /// - 自身 title 恒立碑；被删 uid 涉足的历史 title 过同一套歧义复核（库表同名
  ///   ≥2，或还有**其它**非空身份的统计行）才立碑 / 扫面。复核放在**全部**目标
  ///   uid 的行删完之后做：逐条调用时最后一个碰到某 title 的目标看到的正是「只剩
  ///   非目标身份」的状态，任何一条能为它立碑当且仅当这里能立碑，两者等价且与
  ///   顺序无关。
  ///
  /// `bookUid` 为 '' 的身份照原语义处理（只删 '' 行，不碰段与偏好）。
  Future<void> deleteVideoStatisticsForIdentities(
    Iterable<VideoStatisticsIdentity> identities, {
    bool includeUnattributed = false,
  }) {
    final List<VideoStatisticsIdentity> targets = identities.toList(
      growable: false,
    );
    if (targets.isEmpty) return Future<void>.value();
    return transaction(() async {
      final List<String> uids = <String>{
        for (final VideoStatisticsIdentity target in targets) target.bookUid,
      }.toList(growable: false);
      final List<String> identified = <String>[
        for (final String uid in uids)
          if (uid.isNotEmpty) uid,
      ];
      // v92：有身份即连带删 study_segments 事实 + 按身份立碑。BUG-2108：连带
      // 忘掉「已看过的片内区间」——删统计 = 当没看过，之后重看重新计首次覆盖。
      if (identified.isNotEmpty) {
        await deleteStudySegmentsForMediaKeys(
          mediaKind: kActivityMediaVideo,
          mediaKeys: identified,
        );
        await (this as FushiDatabase).deleteMediaPlayCoverage(
          kMediaPlayCoverageVideo,
          mediaUids: identified,
        );
      }
      // 本 tile 自身的 title 恒立碑（被删行的防复活；同名幸存者被连带压制是
      // wire title 粒度的已知限制，见 [deleteVideoStatisticsForIdentity] doc）。
      final Set<String> tombstoneTitles = <String>{
        for (final VideoStatisticsIdentity target in targets) target.title,
      };
      // 被删 uid 涉足的其它历史 title（改名视频）候选。
      final Set<String> candidateTitles = <String>{...tombstoneTitles};
      for (final List<String> chunk in _chunkForSqlVariables<String>(
        uids,
        _kVideoDeleteChunkSize,
      )) {
        final List<VideoWatchStatisticRow> watchRows = await (select(
          videoWatchStatistics,
        )..where((t) => t.bookUid.isInKeys(chunk))).get();
        final List<LookupMiningCounterRow> counterRows =
            await (select(lookupMiningCounters)..where(
                  (t) =>
                      t.bookKey.isInKeys(chunk) &
                      t.sourceType.equals(FushiDatabase.statSourceVideo),
                ))
                .get();
        candidateTitles
          ..addAll(watchRows.map((VideoWatchStatisticRow r) => r.title))
          ..addAll(counterRows.map((LookupMiningCounterRow r) => r.title));
        await (delete(
          videoWatchStatistics,
        )..where((t) => t.bookUid.isInKeys(chunk))).go();
        await (delete(lookupMiningCounters)..where(
              (t) =>
                  t.bookKey.isInKeys(chunk) &
                  t.sourceType.equals(FushiDatabase.statSourceVideo),
            ))
            .go();
      }
      // '' 不是合法的墓碑/扫面 title：no-book 计数行的 title 就是 ''，给它立碑
      // 会永久压制全部无书查词计数的同步，且没有任何写入方能清（清碑都守
      // isNotEmpty；review3-7）。
      candidateTitles.remove('');
      // 歧义复核（review4-1，与展示层吸收判据同源）：库表同名 ≥2（= 页面
      // ambiguousTitles 判据）或该 title 上还有**其它**非空身份的统计行（= owners
      // ≥2 判据）→ 该 title 的无身份行被展示层否决吸收、显示在别的 orphan/幸存者
      // tile 里，不属于本 tile 展示面——不扫（扫了是越权连坐）也不立碑（立碑压制
      // 幸存同名视频的同步）。目标 uid 的行上面已删，这里查到的非空身份必是别人。
      final Set<String> ambiguous = await _ambiguousVideoStatisticTitles(
        candidateTitles,
      );
      final Set<String> sweepTitles = <String>{
        for (final String candidate in candidateTitles)
          if (!ambiguous.contains(candidate)) candidate,
      };
      tombstoneTitles.addAll(sweepTitles);
      if (includeUnattributed && sweepTitles.isNotEmpty) {
        await _sweepUnattributedVideoStatistics(sweepTitles);
      }
      final int now = DateTime.now().millisecondsSinceEpoch;
      await batch((Batch b) {
        b.insertAllOnConflictUpdate(
          statisticsTombstones,
          <StatisticsTombstonesCompanion>[
            for (final String tombstoneTitle in tombstoneTitles)
              StatisticsTombstonesCompanion.insert(
                title: tombstoneTitle,
                sourceType: FushiDatabase.statSourceVideo,
                deletedAt: now,
              ),
          ],
        );
      });
    });
  }

  /// [titles] 里过不了歧义复核的那些：库表同名 ≥2，或还挂着非空身份的观看行 /
  /// 视频查词计数行。调用方须先删掉自己目标 uid 的行。
  Future<Set<String>> _ambiguousVideoStatisticTitles(
    Iterable<String> titles,
  ) async {
    final Set<String> out = <String>{};
    for (final List<String> chunk in _chunkForSqlVariables<String>(
      titles.toList(growable: false),
      _kVideoDeleteChunkSize,
    )) {
      final Map<String, int> libraryCount = <String, int>{};
      for (final TypedResult row
          in await (selectOnly(videoBooks)
                ..addColumns(<Expression<Object>>[videoBooks.title])
                ..where(videoBooks.title.isInKeys(chunk)))
              .get()) {
        final String title = row.read(videoBooks.title)!;
        libraryCount[title] = (libraryCount[title] ?? 0) + 1;
      }
      libraryCount.forEach((String title, int n) {
        if (n >= 2) out.add(title);
      });
      for (final TypedResult row
          in await (selectOnly(videoWatchStatistics, distinct: true)
                ..addColumns(<Expression<Object>>[videoWatchStatistics.title])
                ..where(
                  videoWatchStatistics.title.isInKeys(chunk) &
                      videoWatchStatistics.bookUid.isNotNull() &
                      videoWatchStatistics.bookUid.equals('').not(),
                ))
              .get()) {
        out.add(row.read(videoWatchStatistics.title)!);
      }
      for (final TypedResult row
          in await (selectOnly(lookupMiningCounters, distinct: true)
                ..addColumns(<Expression<Object>>[lookupMiningCounters.title])
                ..where(
                  lookupMiningCounters.title.isInKeys(chunk) &
                      lookupMiningCounters.sourceType.equals(
                        FushiDatabase.statSourceVideo,
                      ) &
                      lookupMiningCounters.bookKey.equals('').not(),
                ))
              .get()) {
        out.add(row.read(lookupMiningCounters.title)!);
      }
    }
    return out;
  }

  /// 删 [titles] 下的**无身份**视频统计行（NULL 与 '' 都算，review-10）。
  Future<void> _sweepUnattributedVideoStatistics(
    Iterable<String> titles,
  ) async {
    for (final List<String> chunk in _chunkForSqlVariables<String>(
      titles.toSet().toList(growable: false),
      _kVideoDeleteChunkSize,
    )) {
      await (delete(videoWatchStatistics)..where(
            (t) =>
                t.title.isInKeys(chunk) &
                (t.bookUid.isNull() | t.bookUid.equals('')),
          ))
          .go();
      await (delete(lookupMiningCounters)..where(
            (t) =>
                t.bookKey.equals('') &
                t.title.isInKeys(chunk) &
                t.sourceType.equals(FushiDatabase.statSourceVideo),
          ))
          .go();
    }
  }

  /// 删除某游戏（[gameId] = `galgames.id`）的**纯统计**：v92 `study_segments` 段
  /// （按身份立碑防互联/云同步复活）、当前 Profile 的游玩会话 `galgame_sessions`
  /// （游戏时长真相源）与 legacy 活动表里 v92 前的 hook 字数行。
  ///
  /// 与 [deleteReadingStatisticsForTitle] 同一「只清纯统计」边界：不动游戏本体行、
  /// 收藏、制卡历史。游戏没有 per-game 查词/制卡计数行（lookup_mining_counters 只有
  /// book / video 两个 sourceType），故无需清。legacy 行只在当前 Profile 看得见时
  /// 才清（v105，与 [deleteStatFactsOnDays] 同一判据）。
  Future<void> deleteGameStatisticsForId(String gameId) =>
      transaction(() async {
        if (gameId.isEmpty) return;
        await deleteStudySegmentsForMedia(
          mediaKind: kActivityMediaGame,
          mediaKey: gameId,
        );
        final int profileId = await resolveActiveProfileId();
        await (delete(galgameSessions)..where(
              (t) => t.profileId.equals(profileId) & t.gameId.equals(gameId),
            ))
            .go();
        if (!await legacyStatsVisibleTo(profileId)) return;
        await (delete(activityEvents)..where(
              (t) =>
                  t.eventType.equals(kActivityGame) & t.mediaKey.equals(gameId),
            ))
            .go();
      });

  /// TODO-1322: 一键清空**全部阅读统计**（book 域纯统计数字）：阅读时长 / 字数
  /// (reading_statistics)、按小时时段日志 (reading_hourly_logs)、per-book 查词 / 制卡
  /// 计数 (lookup_mining_counters 的 book 行) 与全局按日制卡计数 (mining_statistics 的
  /// book 行)。一次事务原子清空。
  ///
  /// **绝不触碰用户内容**：收藏词 / 句 (favorite_words / favorite_sentences)、制卡历史
  /// (mined_sentences，收藏夹页展示、可跳回原文)、书籍 / 词典本体一律保留（与 per-book
  /// [deleteReadingStatisticsForTitle] 同一「只清纯统计」边界）。
  ///
  /// 与 per-book 删除不同：这是**本地整体重置**，legacy 家族不逐标题写墓碑——title
  /// 墓碑是定向删除的防同步复活机制，全量重置若逐 title 立碑会永久毒化标题命名空间、
  /// 阻断以后重新导入这些书的统计；legacy 行云同步下次聚合仍可能从云端 MAX-union 回灌
  /// （旧数据的旧口径，已知边界）。v92 段则**逐身份立碑**（[clearStudySegments]，
  /// BUG-2215）：新墓碑语义只压制清空之前开始的段，之后再读照常计。
  ///
  /// v105：v92 段只清当前激活 Profile 的；legacy 家族与计数面没有 Profile 维度，
  /// 只在当前 Profile 看得见 legacy 行（[legacyStatsVisibleTo]）时才连带清——
  /// 别的 Profile 看不见的历史不能被它的「清空全部」抹掉。
  Future<void> clearAllReadingStatistics() => transaction(() async {
    final int profileId = await resolveActiveProfileId();
    await clearStudySegments(kActivityMediaBook, profileId: profileId);
    if (!await legacyStatsVisibleTo(profileId)) return;
    await delete(readingStatistics).go();
    await delete(readingHourlyLogs).go();
    await (delete(
      lookupMiningCounters,
    )..where((t) => t.sourceType.equals(FushiDatabase.statSourceBook))).go();
    await (delete(
      miningStatistics,
    )..where((t) => t.sourceType.equals(FushiDatabase.statSourceBook))).go();
  });

  /// TODO-1322: 一键清空**全部视频统计**（video 域纯统计数字）：观看时长 / 字幕字数
  /// (video_watch_statistics)、按小时时段日志 (video_hourly_logs)、per-video 查词 / 制卡
  /// 计数 (lookup_mining_counters 的 video 行) 与全局按日制卡计数 (mining_statistics 的
  /// video 行)。与 [clearAllReadingStatistics] 对称，同样不动收藏 / 制卡历史 / 视频本体；
  /// legacy 家族不写 title 墓碑，v92 段逐身份立碑（[clearStudySegments]，BUG-2215）。
  ///
  /// v105：同 [clearAllReadingStatistics]——段按当前 Profile 清，legacy / 计数面
  /// 只在当前 Profile 看得见 legacy 行时连带清。覆盖并集偏好不进 Profile 排除表，
  /// 本就随 Profile 快照各存各的，直接清 live 行即只清当前 Profile 的那份。
  Future<void> clearAllVideoStatistics() => transaction(() async {
    final int profileId = await resolveActiveProfileId();
    await clearStudySegments(kActivityMediaVideo, profileId: profileId);
    // BUG-2108：清统计 = 全部当没看过，覆盖并集一并清（`media_play_coverage` 不随
    // Profile，见 F5b）。
    await (this as FushiDatabase).deleteMediaPlayCoverage(
      kMediaPlayCoverageVideo,
    );
    if (!await legacyStatsVisibleTo(profileId)) return;
    await delete(videoWatchStatistics).go();
    await delete(videoHourlyLogs).go();
    await (delete(
      lookupMiningCounters,
    )..where((t) => t.sourceType.equals(FushiDatabase.statSourceVideo))).go();
    await (delete(
      miningStatistics,
    )..where((t) => t.sourceType.equals(FushiDatabase.statSourceVideo))).go();
  });

  Future<void> updateEpubBookPath(String bookKey, String epubPath) =>
      (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
        EpubBooksCompanion(epubPath: Value(epubPath)),
      );

  /// Update a book's author (BUG-220). Unlike a title rename (which would
  /// change the primary key bookKey = sanitized title and require a cascading
  /// re-key), the author column is NOT the primary key, so this is a plain
  /// UPDATE with no cascading re-key. Pass a blank/empty [author] to clear
  /// it (stored as NULL) so the detail dialog hides the author line.
  Future<void> updateEpubBookAuthor(String bookKey, String? author) {
    final String? trimmed = author?.trim();
    final String? value = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    return (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
      EpubBooksCompanion(author: Value(value)),
    );
  }

  /// 「书 ↔ 漫画」转化：就地改写一本书的**身份格式**及其连带的产物指针列。
  ///
  /// 主键 `bookKey` 不变，因此 `(mediaType='epub', entryKey=bookKey)` 这个统一媒体
  /// 身份完全不动——合集成员 / 标签 / 阅读进度 / 统计 / Profile / 墓碑全部原地存活，
  /// 零悬挂引用。变的只是「这本书用哪个阅读器打开、产物在哪」：
  /// - [format]：[BookFormat]（阅读器路由的唯一真相源）。收枚举而非裸串——这是
  ///   本列唯一不受常量约束的落库入口，收裸串就等于把「写进未知值」的可能性留在
  ///   运行期，而未知值会让路由静默 fallback 到 EPUB 阅读器、在解析路径出错；
  /// - [epubPath]：漫画指向 `manga.json`，书指向原始 `.epub`/`.pdf` 文件名；
  /// - [coverPath]：漫画取首页页图相对路径，书取原封面。**null = 保持原封面不变**
  ///   （与相邻的 [updateEpubBookContentPaths] 同一约定）——转化从不以「清空封面」
  ///   为目的，若用 `Value(null)` 写穿，调用方一旦漏传就把用户封面静默抹掉；
  /// - [chapterCount] / [chaptersJson]：漫画是页数 + `'[]'`，EPUB 是章数 + 每章
  ///   字数数组（转回书时必须**重新解析**原文件得到，转漫画时被覆盖会丢，故反向
  ///   转化是重建而非撤销）；
  /// - [mangaReadingMode]：仅 `format='manga'` 的行有意义，转成非漫画时必须清 null
  ///   （表约定：其它书身份恒 null）。**这一列 null 是有意义的取值**（漫画上 =
  ///   「跟随页图比例自动判定」，非漫画上 = 唯一合法值），故与 [coverPath] 相反，
  ///   必须无条件写穿，不能沿用「null = 不变」。
  ///
  /// 不动 `extractDir`（三种格式共用同一个书目录）。
  ///
  /// 书级进度跟着格式换存放处（设计 §3.9）：文字书 / PDF 在 `reader_positions`，漫画在它
  /// 那一章的 `manga_chapter_states`。同一个事务里按旧形态读出、删掉旧处、按新形态原值
  /// 写回（PDF ↔ 漫画页码一一对应；EPUB 的章下标与此前一样原样带过去），不在
  /// `reader_positions` 里留漫画行。
  Future<void> updateEpubBookFormat(
    String bookKey, {
    required BookFormat format,
    required String epubPath,
    required int chapterCount,
    required String chaptersJson,
    String? coverPath,
    String? mangaReadingMode,
    Value<String?> tocJson = const Value.absent(),
    Value<String?> textChapterRule = const Value.absent(),
  }) => transaction(() async {
    final EpubBookRow? before = await (select(
      epubBooks,
    )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();
    await (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
      EpubBooksCompanion(
        format: Value(format.dbValue),
        epubPath: Value(epubPath),
        chapterCount: Value(chapterCount),
        chaptersJson: Value(chaptersJson),
        coverPath: coverPath == null ? const Value.absent() : Value(coverPath),
        mangaReadingMode: Value(mangaReadingMode),
        tocJson: tocJson,
        textChapterRule: textChapterRule,
      ),
    );
    if (before == null || before.uid.isEmpty) return;
    final BookProgressShape from = before.progressShape;
    final BookProgressShape to = BookProgressShape.of(
      format: format.dbValue,
      sourceMetadata: before.sourceMetadata,
    );
    if (from == to) return;
    final BookPosition? carried = await _bookPositionFor(before.uid, from);
    if (carried == null) return;
    await _deleteBookPosition(before.uid, from);
    if (to.hasBookLevel) await _putBookPosition(carried, to);
  });

  /// v87：改写一本书的内容语言（BCP-47），决定正文用哪条字体链。
  ///
  /// null 是**有意义的取值**（= 未知，阅读器不写 `font-family`，保持浏览器默认），
  /// 所以无条件写穿，不沿用「null = 不变」的约定——与相邻 [updateEpubBookFormat]
  /// 处理 `mangaReadingMode` 的理由相同。
  Future<void> updateEpubBookLanguage(String bookKey, String? language) =>
      (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
        EpubBooksCompanion(language: Value(language)),
      );

  /// v87：改写视频的内容语言（BCP-47）。决定字幕用哪条字体链。
  /// null = 未指定，字幕层退回「当前字幕轨的 language」，再没有则用历史兜底链。
  Future<void> updateVideoBookLanguage(String bookUid, String? language) =>
      (update(videoBooks)..where((t) => t.bookUid.equals(bookUid))).write(
        VideoBooksCompanion(language: Value(language)),
      );

  /// v87：改写字幕书/有声书的内容语言（BCP-47）。null = 未知。
  Future<void> updateSrtBookLanguage(String uid, String? language) =>
      (update(srtBooks)..where((t) => t.uid.equals(uid))).write(
        SrtBooksCompanion(language: Value(language)),
      );

  /// v87：改写 galgame 的文本语言（BCP-47）。null = 未知。
  Future<void> updateGalgameLanguage(String id, String? language) =>
      (update(galgames)..where((t) => t.id.equals(id))).write(
        GalgamesCompanion(language: Value(language)),
      );

  /// TODO-1192: 重写一本书的 `chaptersJson`（每章元数据 + `characters` 计数 +
  /// `charCaliber` 口径版本）。开书时若发现落库计数是旧口径（含标点/括号/空白），
  /// 按新口径 `countStudyChars` 后台重算后回写，使书架总字数与后续统计对齐
  /// hoshi。`chaptersJson` 不是主键（bookKey = sanitized title），plain UPDATE，
  /// 无级联 re-key。
  Future<void> updateEpubBookChaptersJson(
    String bookKey,
    String chaptersJson,
  ) => (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
    EpubBooksCompanion(chaptersJson: Value(chaptersJson)),
  );

  /// 就地重写一本书的正文章节元数据（`chapterCount` + `chaptersJson`），不动
  /// bookKey / extractDir / format / 封面。
  ///
  /// 字幕书换字幕时正文由新 cue 重新生成（[EpubImporter.rebuildExtractedInPlace]），
  /// 章节数与每章字数随之变化，必须与解压树同一次写入对齐；沿用
  /// [updateEpubBookChaptersJson] 的理由——`chaptersJson` 不是主键，plain UPDATE，
  /// 无级联 re-key。与 [updateEpubBookFormat] 的区别是**不碰 format/epubPath**，
  /// 避免为了改两列而把无关列一起重写。
  ///
  /// [tocJson]：解压树整棵换掉时（就地恢复，UXtYShn4Yj）目录 href 必须与新树同一次
  /// 写入；默认 absent = 不动目录列。[textChapterRule]（新树的分章写法）同理。
  Future<void> updateEpubBookChapters(
    String bookKey, {
    required int chapterCount,
    required String chaptersJson,
    Value<String?> tocJson = const Value.absent(),
    Value<String?> textChapterRule = const Value.absent(),
  }) => (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
    EpubBooksCompanion(
      chapterCount: Value(chapterCount),
      chaptersJson: Value(chaptersJson),
      tocJson: tocJson,
      textChapterRule: textChapterRule,
    ),
  );

  /// Persist the non-sensitive restart descriptor for a Mihon-backed manga.
  ///
  /// Online manga deliberately reuse [EpubBooks] so the existing shelf,
  /// collections, tags and reader identity keep working. The descriptor only
  /// contains extension/source identities, manga metadata and chapter URLs;
  /// cookies, request headers and bearer tokens must never be written here.
  ///
  /// [tocJson]：解压树换了 / OPF 续了章时，目录与章节同一次写入（UXtYShn4Yj 同类）；
  /// 默认 absent = 不动目录列。[textChapterRule]（新树的分章写法）同理。
  Future<void> updateEpubBookMihonState(
    String bookKey, {
    required String sourceMetadata,
    required int chapterCount,
    required String chaptersJson,
    Value<String?> tocJson = const Value.absent(),
    Value<String?> textChapterRule = const Value.absent(),
  }) => (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
    EpubBooksCompanion(
      sourceMetadata: Value(sourceMetadata),
      chapterCount: Value(chapterCount),
      chaptersJson: Value(chaptersJson),
      tocJson: tocJson,
      textChapterRule: textChapterRule,
    ),
  );

  /// 描述符的读-改-写，在**一个事务里**重读当前 `sourceMetadata` 再写回
  /// （gap-mangamisc-1）。
  ///
  /// 在线漫画描述符有几个写方（源刷新、选章、订阅开关、后台更新探针），各自拿着
  /// 自己手上的快照整份写回，就会互相回滚：进作品页几秒内点订阅，随后落库的那次
  /// 源刷新用的是进页时的快照，把订阅位写回旧值。[rewrite] 收到的是事务内读到的
  /// 当前值，只改它负责的字段；返回 null = 不写。行不存在时不调用 [rewrite]、
  /// 返回 null。[rewrite] 抛错整个事务回滚、原样抛给调用方。
  Future<R?> rewriteEpubBookMihonState<R>(
    String bookKey,
    ({String sourceMetadata, int chapterCount, String chaptersJson, R result})?
    Function(String? currentSourceMetadata)
    rewrite,
  ) => transaction<R?>(() async {
    final EpubBookRow? row = await getEpubBook(bookKey);
    if (row == null) return null;
    final ({
      String sourceMetadata,
      int chapterCount,
      String chaptersJson,
      R result,
    })?
    next = rewrite(row.sourceMetadata);
    if (next == null) return null;
    await updateEpubBookMihonState(
      bookKey,
      sourceMetadata: next.sourceMetadata,
      chapterCount: next.chapterCount,
      chaptersJson: next.chaptersJson,
    );
    return next.result;
  });

  // ── manga_chapter_states（v89）─────────────────────────────────────
  //
  // 「章」的读取状态。为什么不并进 reader_positions：那张表 bookUid 是
  // unique()，一本书恒一条，表达不了「这本书的第 37 章读到第 8 页」。

  /// 有章状态的书 uid 集合（一条查询）：互联同步判断「本机的在线漫画有没有可同步的章进度」用，
  /// 不必逐本读章表。
  Future<Set<String>> getMangaChapterStateBookUids() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT DISTINCT book_uid FROM manga_chapter_states',
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        mangaChapterStates,
      },
    ).get();
    return <String>{for (final QueryRow r in rows) r.read<String>('book_uid')};
  }

  /// 一本书的全部章状态，按 `chapterKey` 索引。
  ///
  /// 作品页一次读全量而不是逐章查：章节列表本来就要整屏渲染，N 次单行查询在
  /// 几百章的长篇上是纯粹的往返浪费。
  Future<Map<String, MangaChapterStateRow>> getMangaChapterStates(
    String bookUid,
  ) async {
    if (bookUid.isEmpty) return const <String, MangaChapterStateRow>{};
    final List<MangaChapterStateRow> rows = await (select(
      mangaChapterStates,
    )..where((t) => t.bookUid.equals(bookUid))).get();
    return <String, MangaChapterStateRow>{
      for (final MangaChapterStateRow row in rows) row.chapterKey: row,
    };
  }

  /// 全部书的章状态：书 uid → (chapterKey → 行)。书架列书一次取完（同
  /// `ReaderProgressStore.findAllByBookUid` 的理由：逐本查是 N 次串行往返）。
  /// 在线漫画的书架进度按章 `readAt` 算（BUG-4356），所以书架需要它。
  Future<Map<String, Map<String, MangaChapterStateRow>>>
  getAllMangaChapterStatesByBook() async {
    final List<MangaChapterStateRow> rows = await select(
      mangaChapterStates,
    ).get();
    final Map<String, Map<String, MangaChapterStateRow>> byBook =
        <String, Map<String, MangaChapterStateRow>>{};
    for (final MangaChapterStateRow row in rows) {
      (byBook[row.bookUid] ??=
              <String, MangaChapterStateRow>{})[row.chapterKey] =
          row;
    }
    return byBook;
  }

  /// 「哪些章已读」集合（`bookUid` + U+0000 + `chapterKey`，按书 uid、章 key 排序）。
  ///
  /// 书架在线漫画进度由章 `readAt` 决定（BUG-4356），作品页「标记已读 / 未读」、
  /// Kavita 对齐、阅读器读到章末都只写这张表、不碰书行；书架在本表被写后拿它当内容戳，
  /// 翻页写 lastPage 时集合不变、不重载。只投影两列、只取已读行。
  ///
  /// 两列分别取回、在 Dart 侧拼键：不在 SQL 里 `||` 拼 `Constant('\u0000')`——
  /// drift 的 [Constant] 会把字符串**内联**进 SQL 文本，SQLite 分词器遇 NUL 即
  /// 截断字面量，语句直接报 unrecognized token。
  Future<List<String>> getMangaChapterReadKeys() async {
    final List<TypedResult> rows =
        await (selectOnly(mangaChapterStates)
              ..addColumns(<Expression<Object>>[
                mangaChapterStates.bookUid,
                mangaChapterStates.chapterKey,
              ])
              ..where(mangaChapterStates.readAt.isNotNull())
              ..orderBy(<OrderingTerm>[
                OrderingTerm.asc(mangaChapterStates.bookUid),
                OrderingTerm.asc(mangaChapterStates.chapterKey),
              ]))
            .get();
    return rows
        .map(
          (TypedResult row) =>
              '${row.read(mangaChapterStates.bookUid)!}\u0000'
              '${row.read(mangaChapterStates.chapterKey)!}',
        )
        .toList(growable: false);
  }

  Future<MangaChapterStateRow?> getMangaChapterState({
    required String bookUid,
    required String chapterKey,
  }) {
    if (bookUid.isEmpty || chapterKey.isEmpty) {
      return Future<MangaChapterStateRow?>.value();
    }
    return (select(mangaChapterStates)..where(
          (t) => t.bookUid.equals(bookUid) & t.chapterKey.equals(chapterKey),
        ))
        .getSingleOrNull();
  }

  /// 记录一次章内进度。
  ///
  /// [readAt] 只在**读完**该章时传：它是「已读」的唯一判据，一旦置上就不再被
  /// 后续的普通进度写入抹掉（重读一遍不该把已读标记退回未读）。传 null 表示
  /// 「本次不改变已读状态」，而不是「标记未读」——清除已读走
  /// [clearMangaChapterRead]，让两种意图在调用点就分开。
  ///
  /// [lastFraction] 的口径见 `MangaChapterStates.lastFraction`：缺省 0（页首）；-1 是
  /// 「重置 / 回到开头」标记，只由书级进度仓写重置位置时落下（[putBookPosition]），
  /// 这里不传。
  ///
  /// [viewed] 为真 = 这次写来自阅读器（在看这一章）：`viewedAt` 记此刻，书的最近阅读跟着
  /// 走；缺省 false = 状态维护（Kavita 对账等），`viewedAt` 沿用旧值
  /// （`MangaChapterStates.viewedAt`）。
  Future<void> saveMangaChapterState({
    required String bookUid,
    required String chapterKey,
    required int lastPage,
    int lastFraction = 0,
    int? pageCount,
    int? readAt,
    bool viewed = false,
  }) async {
    if (bookUid.isEmpty || chapterKey.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    final MangaChapterStateRow? existing = await getMangaChapterState(
      bookUid: bookUid,
      chapterKey: chapterKey,
    );
    await into(mangaChapterStates).insertOnConflictUpdate(
      MangaChapterStatesCompanion.insert(
        bookUid: bookUid,
        chapterKey: chapterKey,
        lastPage: Value<int>(lastPage),
        lastFraction: Value<int>(lastFraction),
        // 整行覆盖 upsert 会清空没传的列，所以未知页数必须回填既有值而不是
        // 让它退回 NULL。
        pageCount: Value<int?>(pageCount ?? existing?.pageCount),
        readAt: Value<int?>(readAt ?? existing?.readAt),
        updatedAt: localSyncStampAfter(existing?.updatedAt ?? 0, nowMs: now),
        viewedAt: Value<int?>(viewed ? now : existing?.viewedAt),
      ),
    );
  }

  /// 一次写多章的进度（Kavita 对账 / 批量标已读、未读）：**一个事务、同一个
  /// `updatedAt`**（gap-mangamisc-2）。
  ///
  /// 逐章调 [saveMangaChapterState] 时每章各取一次 `DateTime.now()`，按章表顺序
  /// （新 → 旧）写下来，最后写的最旧那章 `updatedAt` 最大——「继续阅读」按
  /// `updatedAt` 最大选章，于是落到已读过的旧章。同一时间戳下它按章表顺序取最先
  /// 出现（最新）的那章。不能把 `updatedAt` 置 0 绕开：同步按它做 LWW。
  ///
  /// 每项的列语义同 [saveMangaChapterState]：`pageCount` / `readAt` 为 null 时沿用
  /// 既有值；`clearRead` 为真时 `readAt` 置空（同 [clearMangaChapterRead]）。
  ///
  /// 批量写来自服务器 / 标记，不带页内偏移：`lastFraction` 写 0（页首）；`clearRead`
  /// 的项是「标未读 = 回到开头」，写回到开头的标记 -1（`MangaChapterStates.lastFraction`）。
  /// 都不是阅读：`viewedAt` 沿用旧值，书的最近阅读不动。
  Future<void> saveMangaChapterStates({
    required String bookUid,
    required List<MangaChapterStateWrite> writes,
  }) async {
    if (bookUid.isEmpty || writes.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    await transaction(() async {
      final Map<String, MangaChapterStateRow> existing =
          await getMangaChapterStates(bookUid);
      final int stamp = _mangaChapterLocalStamp(existing, <String>[
        for (final MangaChapterStateWrite write in writes) write.chapterKey,
      ], nowMs: now);
      for (final MangaChapterStateWrite write in writes) {
        if (write.chapterKey.isEmpty) continue;
        final MangaChapterStateRow? row = existing[write.chapterKey];
        await into(mangaChapterStates).insertOnConflictUpdate(
          MangaChapterStatesCompanion.insert(
            bookUid: bookUid,
            chapterKey: write.chapterKey,
            lastPage: Value<int>(write.lastPage),
            lastFraction: Value<int>(write.clearRead ? -1 : 0),
            pageCount: Value<int?>(write.pageCount ?? row?.pageCount),
            readAt: Value<int?>(
              write.clearRead ? null : (write.readAt ?? row?.readAt),
            ),
            updatedAt: stamp,
            viewedAt: Value<int?>(row?.viewedAt),
          ),
        );
      }
    });
  }

  /// 跨设备落地章状态（互联按章 LWW，`fushi_engine` 的 `landMangaChapterStates`）：一个事务内
  /// 读出既有行，逐行问 [replaces]（既有行 / 没有 = null，待写行），为真才**原样**整行写下（含
  /// `updatedAt`——它是「继续阅读」选章的依据，换成本机此刻会让刚同步来的旧章被当成最近读的）。
  /// 返回写下的章 key。读-比较-写在同一事务里，与本机阅读器的进度写入互不插队。
  ///
  /// [rows] 的 `bookUid` 一律以参数 [bookUid] 为准。写下的行 `viewedAt` 取既有与待写的较大者
  /// （`MangaChapterStates.viewedAt`：本机看过就是看过，对端那份不知道本机的阅读；对端是旧版、
  /// 不带这一项时也不抹掉本机的）。
  Future<List<String>> upsertMangaChapterStatesWhere({
    required String bookUid,
    required List<MangaChapterStateRow> rows,
    required bool Function(
      MangaChapterStateRow? existing,
      MangaChapterStateRow incoming,
    )
    replaces,
  }) async {
    if (bookUid.isEmpty || rows.isEmpty) return const <String>[];
    return transaction(() async {
      final Map<String, MangaChapterStateRow> existing =
          await getMangaChapterStates(bookUid);
      final List<String> written = <String>[];
      for (final MangaChapterStateRow row in rows) {
        if (row.chapterKey.isEmpty) continue;
        final MangaChapterStateRow? current = existing[row.chapterKey];
        if (!replaces(current, row)) continue;
        final int? viewedAt = switch ((current?.viewedAt, row.viewedAt)) {
          (final int a, final int b) => a > b ? a : b,
          (final int? a, final int? b) => a ?? b,
        };
        await into(mangaChapterStates).insertOnConflictUpdate(
          row
              .copyWith(bookUid: bookUid, viewedAt: Value<int?>(viewedAt))
              .toCompanion(false),
        );
        written.add(row.chapterKey);
      }
      return written;
    });
  }

  // ── 书级进度（设计 §3.9 L1）──────────────────────────────────────
  //
  // 书级进度的读口与落库原语：文字书落 `reader_positions`，单章漫画落那一章的
  // `manga_chapter_states`（无损投影），章节式漫画没有书级进度。形态判据只有
  // [BookProgressShape.of] 一处。读：书架、继续阅读、互联 / 云同步、host 端点都经这里；
  // 写：一律经书级进度仓 `ReaderProgressStore`（它是 [putBookPosition] 唯一的调用方），
  // 不直接碰 `reader_positions`（它的写入口拒收漫画书）。

  /// [bookUid] 的书级进度形态；不在 `epub_books` 里的 uid（字幕书等非 epub 域）按文字书。
  Future<BookProgressShape> bookProgressShapeOf(String bookUid) async {
    final TypedResult? row =
        await (selectOnly(epubBooks)
              ..addColumns(<Expression<Object>>[
                epubBooks.format,
                epubBooks.sourceMetadata,
              ])
              ..where(epubBooks.uid.equalsIndexedKey(bookUid))
              ..limit(1))
            .getSingleOrNull();
    if (row == null) return const TextBookProgress();
    return BookProgressShape.of(
      format: row.read(epubBooks.format)!,
      sourceMetadata: row.read(epubBooks.sourceMetadata),
    );
  }

  /// 一本书的书级进度；没有记录 / 章节式漫画返回 null。
  Future<BookPosition?> getBookPosition(String bookUid) async {
    if (bookUid.isEmpty) return null;
    return _bookPositionFor(bookUid, await bookProgressShapeOf(bookUid));
  }

  /// [bookUids] 这些书的书级进度（没有记录 / 章节式漫画的不在内），与逐本
  /// [getBookPosition] 同口径，形态、位置行、单章漫画的章状态各一次批读。
  Future<Map<String, BookPosition>> getBookPositionsFor(
    Iterable<String> bookUids,
  ) async {
    final Set<String> uids = <String>{
      for (final String uid in bookUids)
        if (uid.isNotEmpty) uid,
    };
    if (uids.isEmpty) return const <String, BookPosition>{};
    final Map<String, BookProgressShape> manga = <String, BookProgressShape>{
      for (final TypedResult row
          in await (selectOnly(epubBooks)
                ..addColumns(<Expression<Object>>[
                  epubBooks.uid,
                  epubBooks.format,
                  epubBooks.sourceMetadata,
                ])
                ..where(epubBooks.uid.isInIndexedKeys(uids)))
              .get())
        if (BookProgressShape.of(
              format: row.read(epubBooks.format)!,
              sourceMetadata: row.read(epubBooks.sourceMetadata),
            )
            case final BookProgressShape shape when shape is! TextBookProgress)
          row.read(epubBooks.uid)!: shape,
    };
    final Map<String, BookPosition> out = <String, BookPosition>{
      for (final ReaderPositionRow row in (await getReaderPositionsFor(
        uids.difference(manga.keys.toSet()),
      )).values)
        row.bookUid: _bookPositionOfRow(row),
    };
    if (manga.isEmpty) return out;
    for (final MangaChapterStateRow state in await (select(
      mangaChapterStates,
    )..where((t) => t.bookUid.isInKeys(manga.keys))).get()) {
      if (manga[state.bookUid] case MangaVolumeProgress(
        :final String chapterKey,
      ) when chapterKey == state.chapterKey) {
        out[state.bookUid] = _bookPositionOfState(state);
      }
    }
    return out;
  }

  /// 全部书的书级进度（书 uid → 进度），书架 / 继续阅读 / 同步 sweep 一次读齐：
  /// `reader_positions` 一趟、漫画书一趟、单章漫画的章状态按块各一趟，无逐书查询。
  Future<Map<String, BookPosition>> getAllBookPositions() async {
    final Map<String, BookPosition> out = <String, BookPosition>{
      for (final ReaderPositionRow row in await getAllReaderPositions())
        row.bookUid: _bookPositionOfRow(row),
    };
    final Map<String, String> volumeKeyByUid = await _mangaVolumeChapterKeys();
    final List<String> uids = volumeKeyByUid.keys.toList();
    for (int start = 0; start < uids.length; start += _kBookPositionChunk) {
      final List<String> chunk = uids.sublist(
        start,
        start + _kBookPositionChunk > uids.length
            ? uids.length
            : start + _kBookPositionChunk,
      );
      final List<MangaChapterStateRow> states = await (select(
        mangaChapterStates,
      )..where((t) => t.bookUid.isInKeys(chunk))).get();
      for (final MangaChapterStateRow state in states) {
        if (volumeKeyByUid[state.bookUid] != state.chapterKey) continue;
        out[state.bookUid] = _bookPositionOfState(state);
      }
    }
    return out;
  }

  /// 书级进度的**落库原语**：按形态写 [position]（`updatedAt` 原样落库）。文字书 upsert
  /// `reader_positions`；单章漫画写那一章的状态（页数 / 已读标记沿用既有值，阅读时刻 =
  /// 这份进度的时刻）；章节式漫画没有书级进度，抛 [ArgumentError]。
  ///
  /// **只有**书级进度仓 `ReaderProgressStore`（`fushi_audio`）在它的事务里、裁决之后调它
  /// （BUG-5655）：比较后写入、来源时刻、未来戳截断、会话基线、向开着的阅读器广播落地都在
  /// 进度仓，别处直接调就绕开了这一切。analyzer 规则 `fushi_reader_position_single_writer`
  /// 把它与 [upsertReaderPosition] 一样当数据库写入 API 守着。读形态与写入的原子性由
  /// 进度仓的事务提供（它的读当前行、裁决、落库同在一个事务里）。
  Future<void> putBookPosition(BookPosition position) async =>
      _putBookPosition(position, await bookProgressShapeOf(position.bookUid));

  /// 只改一章的篇幅与读完标记（不动位置列与 `updatedAt` / `viewedAt`）：书级进度仓给单章
  /// 漫画落位置时、与位置同一事务的附带写入（阅读器记页数与读完、重置撤掉读完）。
  /// [pageCount] / [readAt] 为 null 沿用既有值；[unread] 为真撤掉读完标记（与 [readAt]
  /// 互斥）。没有这一章的行时不写（位置先落，行才存在）。
  Future<void> updateMangaChapterExtent({
    required String bookUid,
    required String chapterKey,
    int? pageCount,
    int? readAt,
    bool unread = false,
  }) async {
    assert(!unread || readAt == null, 'unread and readAt are exclusive');
    if (bookUid.isEmpty || chapterKey.isEmpty) return;
    if (pageCount == null && readAt == null && !unread) return;
    await (update(mangaChapterStates)..where(
          (t) => t.bookUid.equals(bookUid) & t.chapterKey.equals(chapterKey),
        ))
        .write(
          MangaChapterStatesCompanion(
            pageCount: pageCount == null
                ? const Value<int?>.absent()
                : Value<int?>(pageCount),
            readAt: unread
                ? const Value<int?>(null)
                : readAt == null
                ? const Value<int?>.absent()
                : Value<int?>(readAt),
          ),
        );
  }

  /// 每本书最近一次阅读的时刻（书 uid → 毫秒），按形态取：
  ///
  /// - 文字书：`reader_positions.updatedAt`（漫画书在那张表里没有行）；
  /// - 漫画（单章与章节式一样）：各章「阅读时刻」`viewedAt` 取大。它只由阅读器与对端阅读器
  ///   写（`MangaChapterStates.viewedAt`）：v182 的阅读器每翻一页都在 `reader_positions` 写一份
  ///   书级行，那份时刻就是漫画的最近阅读；v183 去掉了这份行，阅读时刻落在章上。不认章
  ///   `updatedAt`：作品页「标为未读」、Kavita 后台对账也刷新它，v182 不会把书因此顶到最近
  ///   阅读前面（拍板 review-b3-l1-manga-recency）；
  /// - 所有漫画章另取 `readAt`：在线漫画只在作品页「标记已读」（或 Kavita 对齐）过的章也算
  ///   读过（BUG-5332）。
  ///
  /// 两种来源在一条 UNION 里一起算；单章漫画只有那一章（章 key 见 [BookProgressShape]），
  /// 所以「各章取大」对它就是那一章。没在阅读器里看过、也没标记读完的章不算。
  Future<Map<String, int>> getBookLastReadAt() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT book_uid AS uid, MAX(at) AS at FROM ('
      ' SELECT book_uid, updated_at AS at FROM reader_positions'
      ' UNION ALL'
      ' SELECT book_uid, MAX(COALESCE(viewed_at, 0), COALESCE(read_at, 0)) AS at'
      ' FROM manga_chapter_states'
      ' WHERE viewed_at IS NOT NULL OR read_at IS NOT NULL'
      ') GROUP BY book_uid',
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        readerPositions,
        mangaChapterStates,
      },
    ).get();
    return <String, int>{
      for (final QueryRow row in rows)
        row.read<String>('uid'): row.read<int>('at'),
    };
  }

  Future<BookPosition?> _bookPositionFor(
    String bookUid,
    BookProgressShape shape,
  ) async {
    switch (shape) {
      case TextBookProgress():
        final ReaderPositionRow? row = await getReaderPosition(bookUid);
        return row == null ? null : _bookPositionOfRow(row);
      case MangaVolumeProgress(:final String chapterKey):
        final MangaChapterStateRow? state = await getMangaChapterState(
          bookUid: bookUid,
          chapterKey: chapterKey,
        );
        return state == null ? null : _bookPositionOfState(state);
      case MangaChapteredProgress():
        return null;
    }
  }

  Future<void> _putBookPosition(
    BookPosition position,
    BookProgressShape shape,
  ) async {
    switch (shape) {
      case TextBookProgress():
        await upsertReaderPosition(
          ReaderPositionsCompanion(
            bookUid: Value<String>(position.bookUid),
            sectionIndex: Value<int>(position.sectionIndex),
            normCharOffset: Value<int>(position.normCharOffset),
            charOffset: Value<int>(position.charOffset),
            updatedAt: Value<int>(position.updatedAt),
          ),
        );
      case MangaVolumeProgress(:final String chapterKey):
        final MangaChapterStateRow? existing = await getMangaChapterState(
          bookUid: position.bookUid,
          chapterKey: chapterKey,
        );
        await into(mangaChapterStates).insertOnConflictUpdate(
          MangaChapterStatesCompanion.insert(
            bookUid: position.bookUid,
            chapterKey: chapterKey,
            lastPage: Value<int>(position.sectionIndex),
            lastFraction: Value<int>(position.charOffset),
            pageCount: Value<int?>(existing?.pageCount),
            readAt: Value<int?>(existing?.readAt),
            updatedAt: position.updatedAt,
            // 单章作品的书级进度只来自阅读器（本机 / 互联与云同步带来的对端阅读器）与重置，
            // 都按 v182 书级行的口径算一次阅读：阅读时刻 = 这份进度的时刻。
            viewedAt: Value<int?>(position.updatedAt),
          ),
        );
      case MangaChapteredProgress():
        throw ArgumentError.value(
          position.bookUid,
          'bookUid',
          'a chaptered manga has no book-level progress',
        );
    }
  }

  Future<void> _deleteBookPosition(
    String bookUid,
    BookProgressShape shape,
  ) async {
    switch (shape) {
      case TextBookProgress():
        await (delete(
          readerPositions,
        )..where((t) => t.bookUid.equals(bookUid))).go();
      case MangaVolumeProgress(:final String chapterKey):
        await (delete(mangaChapterStates)..where(
              (t) =>
                  t.bookUid.equals(bookUid) & t.chapterKey.equals(chapterKey),
            ))
            .go();
      case MangaChapteredProgress():
        break;
    }
  }

  /// 单章漫画书 uid → 那一章的 key（[BookProgressShape.of]）。
  Future<Map<String, String>> _mangaVolumeChapterKeys() async {
    final List<TypedResult> rows =
        await (selectOnly(epubBooks)
              ..addColumns(<Expression<Object>>[
                epubBooks.uid,
                epubBooks.sourceMetadata,
              ])
              ..where(epubBooks.format.equals(BookFormat.manga.dbValue)))
            .get();
    final Map<String, String> out = <String, String>{};
    for (final TypedResult row in rows) {
      final String uid = row.read(epubBooks.uid)!;
      if (uid.isEmpty) continue;
      final BookProgressShape shape = BookProgressShape.of(
        format: BookFormat.manga.dbValue,
        sourceMetadata: row.read(epubBooks.sourceMetadata),
      );
      if (shape case MangaVolumeProgress(:final String chapterKey)) {
        out[uid] = chapterKey;
      }
    }
    return out;
  }

  static BookPosition _bookPositionOfRow(ReaderPositionRow row) => BookPosition(
    bookUid: row.bookUid,
    sectionIndex: row.sectionIndex,
    normCharOffset: row.normCharOffset,
    charOffset: row.charOffset,
    updatedAt: row.updatedAt,
  );

  static BookPosition _bookPositionOfState(MangaChapterStateRow state) =>
      BookPosition(
        bookUid: state.bookUid,
        sectionIndex: state.lastPage,
        normCharOffset: 0,
        charOffset: state.lastFraction,
        updatedAt: state.updatedAt,
      );

  /// 显式把一章标回未读（作品页的「标为未读」动作）。
  Future<void> clearMangaChapterRead({
    required String bookUid,
    required String chapterKey,
  }) => clearMangaChaptersRead(
    bookUid: bookUid,
    chapterKeys: <String>[chapterKey],
  );

  /// 批量把多章标回未读（作品页章节多选「标为未读」）：一个事务，按块
  /// `IN (...)` 更新（块大小远低于 SQLite 绑定变量上限）。
  Future<void> clearMangaChaptersRead({
    required String bookUid,
    required List<String> chapterKeys,
  }) async {
    final List<String> keys = <String>[
      for (final String key in chapterKeys)
        if (key.isNotEmpty) key,
    ];
    if (bookUid.isEmpty || keys.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    const int chunk = 500;
    await transaction(() async {
      final int stamp = _mangaChapterLocalStamp(
        await getMangaChapterStates(bookUid),
        keys,
        nowMs: now,
      );
      for (int start = 0; start < keys.length; start += chunk) {
        final List<String> part = keys.sublist(
          start,
          start + chunk > keys.length ? keys.length : start + chunk,
        );
        await (update(mangaChapterStates)..where(
              (t) => t.bookUid.equals(bookUid) & t.chapterKey.isInKeys(part),
            ))
            .write(
              MangaChapterStatesCompanion(
                readAt: const Value<int?>(null),
                updatedAt: Value<int>(stamp),
              ),
            );
      }
    });
  }

  /// 批量标记已读（作品页的「标记此章及更早为已读」）。
  Future<void> markMangaChaptersRead({
    required String bookUid,
    required List<String> chapterKeys,
  }) async {
    if (bookUid.isEmpty || chapterKeys.isEmpty) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    await transaction(() async {
      final int stamp = _mangaChapterLocalStamp(
        await getMangaChapterStates(bookUid),
        chapterKeys,
        nowMs: now,
      );
      await batch((Batch batch) {
        for (final String chapterKey in chapterKeys) {
          if (chapterKey.isEmpty) continue;
          batch.insert(
            mangaChapterStates,
            MangaChapterStatesCompanion.insert(
              bookUid: bookUid,
              chapterKey: chapterKey,
              // 新行没有位置：页首（列缺省的 -1 是重置标记，不能落到这里）。
              lastFraction: const Value<int>(0),
              readAt: Value<int?>(now),
              updatedAt: stamp,
            ),
            onConflict: DoUpdate(
              (_) => MangaChapterStatesCompanion(
                readAt: Value<int?>(now),
                updatedAt: Value<int>(stamp),
              ),
            ),
          );
        }
      });
    });
  }

  /// 本机一次写多章（同一个戳）要盖的戳：对每一章都是 [localSyncStampAfter]——严格新于
  /// 那一章已存的可信戳（时钟略快的对端落下的戳也压得过，毒戳按 0 不续），取其中最大的。
  /// 章状态按章 LWW 同步，本机动作的戳不严格新于已存戳就推不出去。
  static int _mangaChapterLocalStamp(
    Map<String, MangaChapterStateRow> existing,
    Iterable<String> chapterKeys, {
    required int nowMs,
  }) {
    int stamp = nowMs;
    for (final String key in chapterKeys) {
      final int after = localSyncStampAfter(
        existing[key]?.updatedAt ?? 0,
        nowMs: nowMs,
      );
      if (after > stamp) stamp = after;
    }
    return stamp;
  }

  /// Rewrites a book's on-disk content paths (full-data backup restore rebases
  /// absolute paths to this device's roots). Only supplied fields are written;
  /// null leaves a column unchanged.
  Future<void> updateEpubBookContentPaths(
    String bookKey, {
    String? epubPath,
    StoredPath? extractDir,
    String? coverPath,
  }) => (update(epubBooks)..where((t) => t.bookKey.equals(bookKey))).write(
    EpubBooksCompanion(
      epubPath: epubPath == null ? const Value.absent() : Value(epubPath),
      extractDir: extractDir == null ? const Value.absent() : Value(extractDir),
      coverPath: coverPath == null ? const Value.absent() : Value(coverPath),
    ),
  );

  /// Deletes a book and all of its dependent rows in one transaction. When
  /// [tombstone] is true (a user-initiated shelf/library delete), a
  /// `book_tombstones` row is recorded so a later backup MERGE import never
  /// resurrects this book from an old backup (TODO-1195 part B). Internal
  /// deletes that are NOT user intent (e.g. an import-rollback, or stripping a
  /// book from an export copy) pass the default false so no tombstone leaks.
  ///
  /// 用户删书（[tombstone]）同时在来源成员表记「已移除」，扫描来源文件夹不再把它加回来
  /// （[SourceDismissalsDao.dismissSourceEntriesOf]）。[dismissSourceKinds] 只给不能照记的那几种
  /// 用户删除：空集 = 全不记（保留已下载章节以便重新入库、撤销导入）；原始音频也一起删掉时
  /// 不含有声书（那种来源的归组单元随音频一起没了）。
  Future<int> deleteEpubBook(
    String bookKey, {
    bool tombstone = false,
    Set<String>? dismissSourceKinds,
  }) => deleteEpubBooks(
    <String>[bookKey],
    tombstone: tombstone,
    dismissSourceKinds: dismissSourceKinds,
  );

  /// [deleteEpubBook] 的整批版：每张依赖表一条 DELETE，一次提交，语句数与书数无关。
  /// 返回删掉的书行数。
  Future<int> deleteEpubBooks(
    Iterable<String> bookKeys, {
    bool tombstone = false,
    Set<String>? dismissSourceKinds,
  }) async {
    final List<String> keys = bookKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return 0;
    final Set<String> dismissed =
        dismissSourceKinds ??
        (tombstone ? kBookRowSourceMediaTypes : const <String>{});
    Future<List<String>> loadUids() async => <String>[
      for (final TypedResult row
          in await (selectOnly(epubBooks)
                ..addColumns(<Expression<Object>>[epubBooks.uid])
                ..where(epubBooks.bookKey.isInKeys(keys)))
              .get())
        if (row.read(epubBooks.uid) case final String uid when uid.isNotEmpty)
          uid,
    ];
    Future<int> remove() => transaction(() async {
      // v82：uid 键子表（reader_positions/bookmarks/book_custom_css/
      // revealed_images）按书行 uid 显式清理——这些表刻意无 SQL FK（uid 唯一
      // 性是 partial 索引，FK 会 mismatch），本函数即全量级联的唯一真相源，
      // 与 runtime foreign_keys pragma 状态无关。
      final List<String> uids = await loadUids();
      if (dismissed.isNotEmpty) {
        await dismissSourceEntriesOf(mediaTypes: dismissed, uids: uids);
      }
      if (uids.isNotEmpty) {
        await (delete(
          collectionBookAliases,
        )..where((t) => t.localUid.isInKeys(uids))).go();
        await (delete(
          readerPositions,
        )..where((t) => t.bookUid.isInKeys(uids))).go();
        await (delete(bookmarks)..where((t) => t.bookUid.isInKeys(uids))).go();
        await (delete(
          bookCustomCss,
        )..where((t) => t.bookUid.isInKeys(uids))).go();
        await (delete(
          mangaReaderOverrides,
        )..where((t) => t.bookUid.isInKeys(uids))).go();
        await (delete(
          revealedImages,
        )..where((t) => t.bookUid.isInKeys(uids))).go();
        // v89：每章状态同族（uid 键、刻意无 FK），随书一起清，否则重装同一部
        // 在线漫画会捡到上一次的已读标记。
        await (delete(
          mangaChapterStates,
        )..where((t) => t.bookUid.isInKeys(uids))).go();
      }
      // v103：章节下载任务按 bookKey 记（device-local、刻意无 FK），随书清掉，
      // 否则删书后任务行僵在下载中心、worker 还会去续一本已不存在的书。
      // （直接写表而不经 `deleteMangaDownloadJobsForBook`：那个 mixin 在 with 链上
      // 排在本 mixin 之后，`on` 不到。）
      await (delete(
        mangaDownloadJobs,
      )..where((t) => t.bookKey.isInKeys(keys))).go();
      // SRT books linked to this epub key their cues on srt_books.uid, NOT
      // the epub bookKey, so delete those cues before dropping the srt rows.
      // (HBK-AUDIT-041 follow-up: deleteEpubBook owns the full cascade; the
      // reader source no longer deletes these rows itself.)
      final List<String> srtUids =
          await (selectOnly(srtBooks)
                ..addColumns(<Expression<Object>>[srtBooks.uid])
                ..where(srtBooks.bookKey.isInKeys(keys)))
              .map((TypedResult r) => r.read(srtBooks.uid)!)
              .get();
      // Audiobook + its cues are keyed directly by bookKey now.
      await (delete(
        audioCues,
      )..where((t) => t.bookKey.isInKeys(<String>[...srtUids, ...keys]))).go();
      // v155：单本刮削资料 / 附加图是逻辑外键，随宿主同事务清（附属 SRT 行一并清；
      // 图片文件由删除路径之后的 ItemImageStore 回收扫）。
      await _purgeItemScrapeRows(this, MediaKind.srt, srtUids);
      // v195：媒体服务器归属，书与附属有声书各一侧（逻辑外键）。
      await (delete(mediaServerBookLinks)..where(
            (t) =>
                (t.hostKind.equals('epub') & t.hostUid.isInKeys(uids)) |
                (t.hostKind.equals('srt') & t.hostUid.isInKeys(srtUids)),
          ))
          .go();
      await (delete(srtBooks)..where((t) => t.bookKey.isInKeys(keys))).go();
      // v77：标签映射是逻辑外键，随宿主显式清理（附属 SRT 行也一并清）。
      for (final (TagHostKind kind, List<String> hosts)
          in <(TagHostKind, List<String>)>[
            (TagHostKind.srt, srtUids),
            (TagHostKind.epub, keys),
          ]) {
        if (hosts.isEmpty) continue;
        await (delete(tagAssignments)..where(
              (t) =>
                  t.mediaKind.equals(kind.dbValue) & t.entryKey.isInKeys(hosts),
            ))
            .go();
      }
      await (delete(audiobooks)..where((t) => t.bookKey.isInKeys(keys))).go();
      // TODO-616：同事务清 shelf_entry。v83 起 epub 域 entryKey = uid。
      // 若该书还登记过 'srt' 行（EPUB 附属有声书），deleteAudiobookByBookKey 已
      // 幂等清，此处只清 'epub' 行。
      if (uids.isNotEmpty) {
        await (delete(shelfEntries)..where(
              (t) =>
                  t.mediaType.equals(MediaKind.epub.dbValue) &
                  t.entryKey.isInKeys(uids),
            ))
            .go();
        // v83 顺手修的历史缺口：epub 删除此前不清合集成员行 → 计数虚高、
        // 移空自删失效、孤儿被 sync 原样发布。与 video/game 删除路径对齐。
        await removeEntriesFromAllCollections(MediaKind.epub, uids);
        await _purgeItemScrapeRows(this, MediaKind.epub, uids);
      }
      if (tombstone) {
        final int now = DateTime.now().millisecondsSinceEpoch;
        await batch(
          (Batch b) => b.insertAllOnConflictUpdate(
            bookTombstones,
            <BookTombstonesCompanion>[
              for (final String key in keys)
                BookTombstonesCompanion.insert(bookKey: key, deletedAt: now),
            ],
          ),
        );
      }
      return (delete(epubBooks)..where((t) => t.bookKey.isInKeys(keys))).go();
    });
    return dismissed.isEmpty
        ? remove()
        : withSourceDismissalFingerprints(
            mediaTypes: dismissed,
            uids: await loadUids(),
            action: remove,
          );
  }
}

/// 删除前在同一事务中检查真实入库身份和会被连带清除的用户数据。
/// 书架投影可能把已有 EPUB 折叠到字幕书卡下，不参与此处判断。
extension BookInsertUndoChecks on FushiDatabase {
  /// [withAudiobook]：这次导入连有声书一起装的（有声书包），有声书登记不算使用痕迹，由调用方
  /// 自己判它之后有没有改过。
  Future<bool> canUndoBookInsert(
    String bookKey, {
    required String uid,
    required int importedAt,
    bool withAudiobook = false,
  }) async {
    if (uid.isEmpty || bookKey.isEmpty) return false;
    final EpubBookRow? current = await getEpubBook(bookKey);
    if (current == null ||
        current.uid != uid ||
        current.importedAt != importedAt ||
        current.completedAt != null ||
        current.completedStampAt != 0) {
      return false;
    }
    return await getReaderPosition(uid) == null &&
        // 移除书会同时清除音频登记和字幕配对。两张表分别查键即可，
        // 撤销前不需要把可能很大的音频对齐数据读进内存。
        (withAudiobook ||
            await (selectOnly(audiobooks)
                          ..addColumns([audiobooks.bookKey])
                          ..where(audiobooks.bookKey.equals(bookKey))
                          ..limit(1))
                        .getSingleOrNull() ==
                    null &&
                await (selectOnly(srtBooks)
                          ..addColumns([srtBooks.bookKey])
                          ..where(srtBooks.bookKey.equals(bookKey))
                          ..limit(1))
                        .getSingleOrNull() ==
                    null) &&
        await (select(bookmarks)
                  ..where((t) => t.bookUid.equals(uid))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        await (select(mangaChapterStates)
                  ..where((t) => t.bookUid.equals(uid))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        await (select(mangaDownloadJobs)
                  ..where((t) => t.bookKey.equals(bookKey))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        await (select(readingStatistics)
                  ..where((t) => t.title.equals(current.title))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        await (select(bookCustomCss)
                  ..where((t) => t.bookUid.equals(uid))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        await (select(revealedImages)
                  ..where((t) => t.bookUid.equals(uid))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        await (select(mangaReaderOverrides)
                  ..where((t) => t.bookUid.equals(uid))
                  ..limit(1))
                .getSingleOrNull() ==
            null &&
        (await getTagsForBook(bookKey)).isEmpty;
  }

  /// 书 [bookKey] 此刻与「用户用过 / 改过没有」有关的全部行，逐表编码成可比较的文本；
  /// 书不在返回 null。
  ///
  /// 给「入库时就带着进度、标签、有声书一起落地」的导入（从对端下载）做撤销判据：那些表
  /// 本来就不空，[canUndoBookInsert] 的「都是空的」用不上，改为导入收尾时取一次、撤销时
  /// 再取一次，两次相同才算没动过。[mediaIds] = 这本书在打开记录里的身份。
  ///
  /// 不含合集内排序、书架排序与对端键别名：后台同步会自己改它们，与用户无关。
  Future<List<String>?> bookStateRows(
    String bookKey, {
    required List<String> mediaIds,
  }) async {
    final EpubBookRow? book = await getEpubBook(bookKey);
    if (book == null) return null;
    final List<String> srtUids =
        await (selectOnly(srtBooks)
              ..addColumns(<Expression<Object>>[srtBooks.uid])
              ..where(srtBooks.bookKey.equals(bookKey)))
            .map((TypedResult r) => r.read(srtBooks.uid)!)
            .get();
    // 各表的宿主键口径不一（bookKey / uid / 配套字幕书 uid），全给上：多认只会更保守。
    final List<String> keys = <String>[bookKey, book.uid, ...srtUids];
    final List<String> state = <String>[];
    Future<void> add(
      TableInfo<Table, Object?> table,
      Expression<String> key,
      List<String> values, {
      List<Expression<Object>>? columns,
    }) async {
      final List<TypedResult> rows =
          await (selectOnly(table)
                ..addColumns(columns ?? table.$columns)
                ..where(key.isInKeys(values)))
              .get();
      // 行的先后不算状态。
      final List<String> encoded = <String>[
        for (final TypedResult row in rows)
          jsonEncode(
            row.rawData.data,
            toEncodable: (Object? v) => v is List<int> ? base64Encode(v) : '$v',
          ),
      ]..sort();
      state.add('${table.actualTableName}:${encoded.join('\n')}');
    }

    await add(epubBooks, epubBooks.bookKey, <String>[bookKey]);
    await add(readerPositions, readerPositions.bookUid, keys);
    await add(bookmarks, bookmarks.bookUid, keys);
    await add(bookCustomCss, bookCustomCss.bookUid, keys);
    await add(revealedImages, revealedImages.bookUid, keys);
    await add(mangaReaderOverrides, mangaReaderOverrides.bookUid, keys);
    await add(mangaChapterStates, mangaChapterStates.bookUid, keys);
    await add(mangaDownloadJobs, mangaDownloadJobs.bookKey, keys);
    await add(readingStatistics, readingStatistics.title, <String>[book.title]);
    await add(studySegments, studySegments.mediaKey, keys);
    await add(tagAssignments, tagAssignments.entryKey, keys);
    await add(
      mediaCollectionItems,
      mediaCollectionItems.entryKey,
      keys,
      columns: <Expression<Object>>[mediaCollectionItems.collectionId],
    );
    await add(itemScrapeMeta, itemScrapeMeta.entryKey, keys);
    await add(itemImages, itemImages.entryKey, keys);
    await add(mediaLinks, mediaLinks.fromKey, keys);
    await add(mediaLinks, mediaLinks.toKey, keys);
    await add(bookProfiles, bookProfiles.bookKey, keys);
    await add(mediaPrivacyFlags, mediaPrivacyFlags.entryKey, keys);
    await add(mediaNsfwFlags, mediaNsfwFlags.entryKey, keys);
    await add(mediaLockedFlags, mediaLockedFlags.entryKey, keys);
    await add(favoriteSentences, favoriteSentences.bookKey, keys);
    await add(minedSentences, minedSentences.bookKey, keys);
    await add(mediaOpenHistory, mediaOpenHistory.mediaId, mediaIds);
    await add(audiobooks, audiobooks.bookKey, keys);
    await add(srtBooks, srtBooks.bookKey, keys);
    await add(
      audiobookProgressRecords,
      audiobookProgressRecords.progressKey,
      keys,
    );
    await add(
      audiobookPlaybackSettings,
      audiobookPlaybackSettings.progressKey,
      keys,
    );
    // 逐句字幕可以有几万行，只取会随改动变的汇总。
    await add(
      audioCues,
      audioCues.bookKey,
      keys,
      columns: <Expression<Object>>[
        countAll(),
        audioCues.startMs.sum(),
        audioCues.endMs.sum(),
        audioCues.cueText.length.sum(),
      ],
    );
    return state;
  }
}
