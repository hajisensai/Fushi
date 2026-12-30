part of '../local_library_host_service.dart';

/// 书籍域（B4 按域拆出）：清单（标签 / 主合集 / 改名 / 进度）、导出 / 导入 / 删除、阅读进度、封面路径。
/// 持有自己的装配期依赖（见构造器）。
@hostAssembly
final class LocalBookLibraryHost extends _LibraryHostModule
    with _LocalLibraryHostShared
    implements BookLibraryHost, BookProgressBatchHost {
  LocalBookLibraryHost({
    required LibraryHostContext context,
    required LibraryBookImporter importBookFromFile,
    required LibraryOverrideTitleAdopter adoptOverrideTitle,
    required HostSlot<LibraryBookDiskCleanup> bookDiskCleanup,
    required HostSlot<OnlineMangaHostReader> onlineMangaReader,
    required LocalProgressOnlyHost progressOnly,
  }) : _importBookFromFile = importBookFromFile,
       _progressOnly = progressOnly,
       _adoptOverrideTitle = adoptOverrideTitle,
       _bookDiskCleanup = bookDiskCleanup,
       _onlineMangaReaderSlot = onlineMangaReader,
       super(context);

  /// 书籍导入回调。BUG-1503：返回落地后的真实 bookKey（重名加 `(2)` 后缀会改变派生键），
  /// 供 [importBook] 把推送方随行的显示名挂到正确的书上。
  final LibraryBookImporter _importBookFromFile;

  /// 书不在库时的进度记录（progress-only，与有声书 / 视频模块共用一个）。
  final LocalProgressOnlyHost _progressOnly;

  /// 推送方随书带来的显示名 → host 本机 override（LWW）。app 注入
  /// `ReaderFushiSource.adoptOverrideTitleIfNewer`（要写穿 MediaSource 内存缓存）；
  /// 无头服务端注入只写 DB 的实现（`adoptOverrideTitleInDb`）。
  final LibraryOverrideTitleAdopter _adoptOverrideTitle;

  /// 书籍磁盘清理（槽位没接时只执行 DB 删除，跳过 AudiobookStorage / SrtBook 清理）。
  /// 删行成功后才调；`srtUids` 是删行前取到的这本书名下全部字幕书行的 uid。
  /// app 传 `ReaderFushiSource.cleanupBookFilesForHostDelete`。
  final HostSlot<LibraryBookDiskCleanup> _bookDiskCleanup;
  LibraryBookDiskCleanup? get _cleanupBookOnDisk =>
      _bookDiskCleanup.valueOrNull;

  /// 在线漫画按需取页（槽位没接 = 只供 host 已下载的章，清单里据此不标在线章）。
  final HostSlot<OnlineMangaHostReader> _onlineMangaReaderSlot;
  OnlineMangaHostReader? get _onlineMangaReader =>
      _onlineMangaReaderSlot.valueOrNull;
  // ── 书籍 ─────────────────────────────────────────────────────────────────

  /// bookKey → 标签名列表 的一趟映射（TODO-1165，避免逐条 N+1 查询）。
  /// 复用 DB 层 SQL 过滤的批查（review-reuse-2：内层 map 的 key 即标签名，
  /// 别再全表拉 assignments 手工 join）。
  Future<Map<String, List<String>>> _tagNamesByBookKey() async =>
      (await _db.allBookTagAddedAtByName()).map(
        (String key, Map<String, int> byName) =>
            MapEntry(key, byName.keys.toList()),
      );

  /// host 当前书库清单（从 EpubBooks 表读）。
  /// [RemoteBookInfo.hasContent] 为 true 当且仅当该书存在可导出的 EPUB 根目录；
  /// PDF 书的原件在盘上时标 [RemoteBookInfo.hasPdfContent]（反馈 Jq1_ujHa4t）。
  @override
  Future<List<RemoteBookInfo>> listBooks() async {
    // BUG-3441：分卷按系列归组以前只在书架页打开时跑——host 没开过书架（或是无头
    // 服务端）时清单里 3、4 卷的 collection 恒为 null，client 收不到归属、只能摆散卡，
    // 合集详情页也不会有这两卷。出清单前先归一次（幂等；书架没变过时不重跑）。用同步
    // 状态窄锁（与合集清单落库同表同锁）而非 _runExclusive：后者在 app 里罩着整个
    // 自动同步轮，清单请求会被卡到对端超时。归组失败不挡清单，照旧按已有归属出。
    try {
      await _runSyncStateExclusive(() async {
        await BookSeriesGrouping.of(_db).settle();
      });
    } catch (e, stack) {
      engineLog.log('LocalLibraryHostService.listBooks.groupSeries', e, stack);
    }
    final List<EpubBookRow> rows = await _db.getAllEpubBooks();
    // 该书是否已配「可经 live-sync 导出」的有声书。判据必须与 [listAudiobooks] /
    // [exportAudiobook] 完全同源——仅 Audiobooks 行还不够，导出格式需 srtBookUid，
    // 故只有同时具备 SrtBooks 行的 bookKey 才算可下载（TODO-778）。否则 EPUB 对齐
    // 有声书（有 Audiobook 无 SrtBook）会亮徽章 + 可点下载，但 exportAudiobook
    // 抛 StateError → 服务端 404。
    final Set<String> audiobookKeys = await _srtBackedAudiobookKeys();
    final Set<String> subtitleBodyKeys = await _standaloneSubtitleBodyKeys();
    final Map<String, List<String>> tagsByBookKey = await _tagNamesByBookKey();
    // tags 稳健档：host 为每本书带上标签 LWW 时钟（名→加入戳）+ 移除墓碑，供 client
    // mergeRemoteBookTags 传播 host 侧的删除/改名、防复活（旧 client 忽略这些键、按
    // tags 名单只增，向后兼容）。批量一趟查（旧实现逐书 2 次查询，大库清单端点 O(N)
    // 次 DB 往返）。
    final Map<String, Map<String, int>> tagAddedAtByKey = await _db
        .allBookTagAddedAtByName();
    final Map<String, Map<String, int>> tagTombByKey = await _db
        .allTagTombstonesByName(MediaKind.epub);
    final Map<String, RemoteCollectionMembership> membership =
        await _primaryCollectionMembership();
    // BUG-1488：host 上用户改过的书名（`preferences` 的 override 覆盖层）随清单
    // 下发，否则 peer 永远只看得到 raw `epub_books.title`。一趟 prefs 读。
    final Map<String, OverrideTitleEntry> overrideTitles =
        await _overrideTitleByBookKey();
    // 阅读进度内联（首页仪表盘「继续」的互联数据源）：percent 与本地首页同源同算
    // （MediaItems.position/duration），最近阅读时刻取书的最近阅读时刻（getBookLastReadAt）。
    // 各一趟批查；旧 client 忽略这两个 additive 字段。
    final Map<String, ({int percent, int updatedAtMs})> progressByKey =
        await _bookProgressByKey();
    final Map<String, MangaReaderOverrideRow> readerOverridesByUid =
        <String, MangaReaderOverrideRow>{
          for (final MangaReaderOverrideRow row
              in await _db.getAllMangaReaderOverrides())
            row.bookUid: row,
        };
    // BUG-812：srt-backed 有声书（同 bookKey 既有 EpubBooks 又有 SrtBooks 行）加入合集
    // 时以 **`srt|<uid>`** 存进成员表（本地书架把它当 SRT 卡渲染、经 srt|uid 折叠），
    // 而非 `epub|<bookKey>`。互联 client 把这类书作为 EPUB 占位卡收下，只查 `epub|bookKey`
    // 会 miss → RemoteBookInfo.collection=null → 有声书不折进合集。这里补一趟
    // bookKey→srtUid 映射，供下面按 srt 成员键兜底查归属，让有声书 EPUB 卡也带上
    // collection（client 经现有注入循环折进合集，与本地书架对称、不依赖后台 sweep）。
    final Map<String, String> srtUidByBookKey = <String, String>{
      for (final SrtBookRow s in await _db.getAllSrtBooks())
        if (s.bookKey.isNotEmpty) s.bookKey: s.uid,
    };
    // 上锁的书（含在上锁合集里的）标 locked：对端未解锁时不出占位卡 / 「继续」。
    final MediaLockSnapshot locks = await MediaLockSnapshot.load(_db);
    // 逐书的文件探测（封面 / EPUB 根 / 漫画页表 / PDF 原件 / 章目录）整批在后台
    // isolate 里做：app 当 host 时本 isolate 就是 UI isolate（host_background_io.dart）。
    final List<HostBookProbe> probes = await probeHostBooks(
      <HostBookProbeInput>[
        for (final EpubBookRow r in rows) HostBookProbeInput.fromRow(r),
      ],
    );
    return <RemoteBookInfo>[
      for (int i = 0; i < rows.length; i++)
        _bookInfo(
          rows[i],
          probes[i],
          overrideTitles: overrideTitles,
          readerOverridesByUid: readerOverridesByUid,
          audiobookKeys: audiobookKeys,
          subtitleBodyKeys: subtitleBodyKeys,
          tagsByBookKey: tagsByBookKey,
          tagAddedAtByKey: tagAddedAtByKey,
          tagTombByKey: tagTombByKey,
          membership: membership,
          srtUidByBookKey: srtUidByBookKey,
          progressByKey: progressByKey,
          locks: locks,
        ),
    ];
  }

  /// [listBooks] 的一行：DB 批查结果 + 这本书的文件探测结果 [probe] → 清单条目。
  RemoteBookInfo _bookInfo(
    EpubBookRow r,
    HostBookProbe probe, {
    required Map<String, OverrideTitleEntry> overrideTitles,
    required Map<String, MangaReaderOverrideRow> readerOverridesByUid,
    required Set<String> audiobookKeys,
    required Set<String> subtitleBodyKeys,
    required Map<String, List<String>> tagsByBookKey,
    required Map<String, Map<String, int>> tagAddedAtByKey,
    required Map<String, Map<String, int>> tagTombByKey,
    required Map<String, RemoteCollectionMembership> membership,
    required Map<String, String> srtUidByBookKey,
    required Map<String, ({int percent, int updatedAtMs})> progressByKey,
    required MediaLockSnapshot locks,
  }) {
    final String? coverPath = probe.coverPath;
    final BookFormat format = BookFormat.parseOrEpub(r.format);
    return RemoteBookInfo(
      title: r.title,
      // BUG-1488：只在真改过名时非 null（toJson 亦只在与 title 不同时写键）。
      displayTitle: overrideTitles[r.bookKey]?.title,
      // BUG-1502：改名时刻随行，让 client 端做 LWW 而不是 insert-if-absent。
      displayTitleAt: overrideTitles[r.bookKey]?.updatedAt ?? 0,
      bookKey: r.bookKey,
      // hasContent（EPUB 内容树可导出）按 format 门控（互联完整支持批次）：由
      // EPUB 转化来的漫画行 extractDir 里仍留着 EPUB 解压树，旧判据会把它当可
      // 下载 EPUB 打包——把整套页图 + manga.json 塞进 zip，client 落地成一本
      // 夹带全部页图的「文字书」、漫画身份静默丢失（坏包）。漫画内容走
      // hasMangaContent + 漫画包通道。
      // 在线小说占位书（LNReader）不算可下载内容：对端收到的会是一本补不全的
      // 书（见 isLnReaderOnlineBookMetadata）。
      hasContent: probe.hasContent,
      format: format.dbValue,
      hasMangaContent: probe.hasMangaContent,
      // 反馈 Jq1_ujHa4t：PDF 此前在这里没有任何内容位（hasContent 是 EPUB 判据、
      // 恒 false），对端书架按内容位过滤 → host 上的 PDF 在对端整本隐形，同步还报
      // 「无新增」。PDF 原件在盘上即可下载（包 = 原件，见 pdf_sync_package.dart）。
      hasPdfContent: probe.hasPdfContent,
      // BUG-2474：在线书架条目（Mihon / Aidoku）根目录只有占位 manga.json，
      // hasMangaContent 恒 false，但它按章下载的页图就在 <extractDir>/chapters/
      // 下——标 hasMangaChapters，对端以多章在线作品收下、逐章从这里拉。清单级
      // 只做一次目录列举（廉价判据），逐章完整性在按章端点上把关。
      // 本机运行时能按需取页的在线条目（[OnlineMangaHostReader]）章章可读，
      // 一章没下也要出现在对端——iPhone 没有在线源宿主，互联是它读这些漫画的
      // 唯一途径。
      hasMangaChapters:
          format == BookFormat.manga &&
          (probe.hasMangaChapterDirs ||
              _servesOnlineMangaChapters(_onlineMangaReader, r)),
      mangaReadingMode: r.mangaReadingMode,
      mangaReaderOverridesJson: _readerOverridesJson(
        readerOverridesByUid[r.uid],
      ),
      mangaReaderOverrideUpdatedAt: readerOverridesByUid[r.uid]?.updatedAt ?? 0,
      mangaReaderOverrideDeleted: readerOverridesByUid[r.uid]?.deleted ?? false,
      hasEmbeddedCover: coverPath != null,
      coverPath: coverPath,
      hasAudiobook: audiobookKeys.contains(r.bookKey),
      isSubtitleBookBody: subtitleBodyKeys.contains(r.bookKey),
      tags: tagsByBookKey[r.bookKey] ?? const <String>[],
      tagsAddedAt: tagAddedAtByKey[r.bookKey] ?? const <String, int>{},
      tagTombstones: tagTombByKey[r.bookKey] ?? const <String, int>{},
      // 合集成员键（v83）：epub 成员行 entryKey = 本机 epub_books.uid，书侧组键
      // 用 r.uid（§2.3 任务5.1 的 wire 面貌仍是 bookKey，与本地键域无关）。
      // epub|bookKey 兜底：sync 落地的透传行（书当时还没下载）在下一轮 apply
      // 收敛前仍以对端 bookKey 为键，窗口期内按 bookKey 也查一把，归属不闪断。
      // srt-backed 有声书兜底：该书以 srt|uid 入合集时，epub 两键都 miss，
      // 回退查 srt|uid（BUG-812）。散卡（三键都无）= null。
      collection:
          membership[MediaKind.epub.compositeKey(r.uid)] ??
          membership[MediaKind.epub.compositeKey(r.bookKey)] ??
          (srtUidByBookKey[r.bookKey] != null
              ? membership[MediaKind.srt.compositeKey(
                  srtUidByBookKey[r.bookKey]!,
                )]
              : null),
      progressPercent: progressByKey[r.bookKey]?.percent ?? 0,
      progressUpdatedAtMs: progressByKey[r.bookKey]?.updatedAtMs ?? 0,
      // client 书架排序要与本地条目同一把尺子：不下发入库时刻，对端只能给远端
      // 占位卡造负数假戳，「导入时间」/「最近阅读」两档下远端书恒沉底。
      importedAt: r.importedAt,
      // BUG-1119：EpubBooks 行都是可下载 EPUB，显式标 epub（srt-backed 有声书
      // 的 EPUB 卡语义仍是 epub——与本地 _bookMediaKind 按 hoshi://book/ 身份判
      // epub 一致，勿标成 srt 造成两端同书异 kind）。standalone SRT 书（身份
      // hoshi://srtbook/<uid>，无 EpubBooks 行）今天不在本清单，进清单是独立
      // follow-up。
      kind: MediaKind.epub,
      locked: locks.isBookLocked(r.bookKey),
    );
  }

  /// 库行覆写文本 → 书目下发的规范化 JSON 对象文本（墓碑 / 空 / 坏文本 = `'{}'`）。
  String _readerOverridesJson(MangaReaderOverrideRow? row) {
    if (row == null || row.deleted || row.overridesJson.isEmpty) return '{}';
    try {
      return canonicalMangaReaderOverridesJson(jsonDecode(row.overridesJson));
    } on FormatException {
      return '{}';
    }
  }

  /// 批查「bookKey → 用户自定义显示名」（BUG-1488）。
  ///
  /// 改名不改 `epub_books.title`（标题派生 bookKey 是跨端身份，改列 = 十来张子表
  /// 连坐改键），而是往 `preferences` 写一行覆盖，key 形如
  /// `src:reader_fushi:override_title://fushi://book/<bookKey>`。三段前缀分别由
  /// [dbSourcePrefKey] / [MediaSource.overrideTitleKeyFor] /
  /// [ReaderFushiSource.mediaIdentifierFor] 各自的真相源拼出，本层零硬编码字符串。
  ///
  /// 只认**规范**键形态：BUG-1317 之前的旧键（源键出现两次）由读取期回退在 host
  /// 自己的书架上就地重写成规范键，而改名动作本身恒写规范键，所以旧形态只可能
  /// 属于「BUG-1317 之前改的名 + 此后从未在本机显示过」的书，可忽略。
  /// bookKey → (host 上的显示名, 它的 LWW 毫秒戳)。
  ///
  /// BUG-1502：戳来自 `preferences.updated_at`，随清单一起下发，让 client 端能对
  /// 「本机也改过名」的书做 last-write-wins（此前只能 insert-if-absent，host 的
  /// **第二次**改名永远传不过去）。实现共享给推书方向（BUG-1503），见
  /// [readOverrideTitlesByBookKey]。
  Future<Map<String, OverrideTitleEntry>> _overrideTitleByBookKey() =>
      readOverrideTitlesByBookKey(_db);

  /// 批查全库书籍阅读进度「bookKey → (percent 0..100, 最近阅读毫秒戳)」。
  ///
  /// percent 与本地首页仪表盘「继续」完全同算：`MediaItems.position/duration`
  /// （书的 MediaItem.mediaIdentifier = `hoshi://book/<bookKey>`）；时刻取书的最近阅读
  /// 时刻（[FushiDatabase.getBookLastReadAt]，漫画的进度只在章状态上）。全表读，无逐书查询。
  Future<Map<String, ({int percent, int updatedAtMs})>>
  _bookProgressByKey() async {
    // v82：进度键 = 书 uid，wire/mediaId 面貌仍是 bookKey——
    // 经 epub_books 反查（uid → bookKey）后出 wire。
    final Map<String, String> bookKeyByUid = <String, String>{
      for (final EpubBookRow b in await _db.getAllEpubBooks())
        if (b.uid.isNotEmpty) b.uid: b.bookKey,
    };
    final Map<String, int> updatedAtByKey = <String, int>{
      for (final MapEntry<String, int> e
          in (await _db.getBookLastReadAt()).entries)
        if (bookKeyByUid[e.key] case final String key) key: e.value,
    };
    final Map<String, ({int percent, int updatedAtMs})> out =
        <String, ({int percent, int updatedAtMs})>{};
    for (final MediaOpenHistoryRow m in await _db.getAllMediaOpenHistory()) {
      final RegExpMatch? match = _fushiBookKeyPattern.firstMatch(m.mediaId);
      if (match == null) continue;
      final String bookKey = match.group(1)!;
      if (m.duration <= 0 || m.position <= 0) continue;
      out[bookKey] = (
        percent: ((m.position / m.duration) * 100).clamp(0, 100).round(),
        updatedAtMs: updatedAtByKey[bookKey] ?? 0,
      );
    }
    return out;
  }

  /// 即时把书名为 [title] 的书 extractDir 重打包成 .epub 临时文件，返回该文件。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。
  /// [title] 含路径穿越字符时抛 [ArgumentError]；
  /// 书不存在或 extractDir 为空/不存在时抛 [StateError]。
  @override
  Future<File> exportBook(String title) async {
    _assertSafeName(title);
    final List<EpubBookRow> rows = await _db.getAllEpubBooks();
    final EpubBookRow? row = _findBookByTitleOrKey(rows, title);
    if (row == null) {
      throw StateError('book not found: $title');
    }
    final BookFormat format = BookFormat.parseOrEpub(row.format);
    // 漫画（互联完整支持批次）：包 = 书目录整树 zip（manga.json 标记 + 页图），
    // 与 EPUB 包同端点、导入侧内容嗅探分流。扩展名仍 .epub（端点/tmp 命名契约
    // 不变，内容即真相）。
    if (format == BookFormat.manga) {
      final Directory tmpDir = await createScratchTemp('fushi_book_export');
      // 临时目录独占：固定安全文件名保留 `.epub` 扩展名（Content-Type 判定），
      // 避免长 bookKey / 遗留特殊字符在 Windows 上写盘失败。
      final File out = File(p.join(tmpDir.path, 'book.epub'));
      final bool ok = await repackageMangaBook(
        rootRegistry.localPathOrEmpty(row.extractDir),
        out.path,
      );
      if (!ok) {
        await _deleteTempDir(tmpDir);
        throw StateError('manga book has no exportable content: $title');
      }
      return out;
    }
    // PDF（反馈 Jq1_ujHa4t）：包 = PDF 原件本身（导入时已原样拷进书目录，没有解压
    // 树、无需重打包）。拷一份到临时目录交给端点——导出缓存会持有并在 TTL 后删除
    // 返回的文件，不能把书目录里的原件直接交出去。扩展名用 `.pdf`，端点按扩展名给
    // Content-Type；接收方按内容嗅探分流，不看扩展名。
    if (format == BookFormat.pdf) {
      if (!await hasExportablePdfContentAsync(row)) {
        throw StateError('pdf book has no file on disk: $title');
      }
      final Directory tmpDir = await createScratchTemp('fushi_book_export');
      final File out = File(p.join(tmpDir.path, 'book.pdf'));
      await File(pdfBookFilePath(row)).copy(out.path);
      return out;
    }
    if (format != BookFormat.epub ||
        isLnReaderOnlineBookMetadata(row.sourceMetadata)) {
      // 不是 EPUB / 在线小说占位书：与旧行为一致抛 StateError → 404。
      throw StateError('book has no exportable EPUB root: $title');
    }

    final Directory tmpDir = await createScratchTemp('fushi_book_export');
    // 保留 `.epub` 扩展名（Content-Type 判定）；临时目录独占，用固定安全文件名。
    final File out = File(p.join(tmpDir.path, 'book.epub'));
    // EPUB 根目录的判定与打包在同一个后台 isolate 里（repackageExtractedEpub）：
    // 找不到根 = 没有可导出的 EPUB 树，与旧行为一致抛 StateError → 404。
    final bool ok = await repackageExtractedEpub(
      rootRegistry.localPathOrEmpty(row.extractDir),
      out.path,
    );
    if (!ok) {
      await _deleteTempDir(tmpDir);
      throw StateError('book has no exportable EPUB root: $title');
    }
    return out;
  }

  /// 把 [epubFile] 导入 host 书库。
  ///
  /// PDF 原件不走这里：服务器按内容嗅探后交给 `pdfBooks` 模块（[LocalPdfBookImportHost]）。
  ///
  /// BUG-1503：回调返回**落地后的真实 bookKey**（`EpubImporter.importFromPath` 的
  /// 返回值），显示名才有地方挂——它不能由 [displayTitle] 或 URL 里的 title 推，
  /// 重名时 importer 会加 `(2)` 后缀，派生键随之不同。
  @override
  Future<void> importBook(
    File epubFile, {
    String? title,
    String? displayTitle,
    int displayTitleAt = 0,
  }) async {
    final LibraryBookImporter importer = _importBookFromFile;
    String? bookKey;
    await _runExclusive(() async {
      bookKey = await importer(epubFile, title: title);
    });
    await _adoptPushedDisplayTitle(
      bookKey: bookKey,
      displayTitle: displayTitle,
      displayTitleAt: displayTitleAt,
    );
  }

  /// 把推送方随书带来的显示名落成 host 本机的 override，last-write-wins
  /// （BUG-1503 + BUG-1502）。
  ///
  /// 与 client 端下载后的采纳（`_adoptRemoteBookDisplayTitle`）和备份合并
  /// （`BackupMergeEngine._mergeOverrideTitlePrefs`）共用同一条裁决规则：严格更新
  /// 才覆盖、平局保留本机、本机没有该行则无条件采纳。三条通道语义不一致就等于没修。
  ///
  /// 走 `MediaSource.adoptOverrideTitleIfNewer` 而不是裸写 DB：host 是个正在跑的
  /// app，`MediaSource` 有一层内存偏好缓存，只写 DB 的话 host 书架会一直显示旧名
  /// 直到重启（而且 `getPreference` 的 miss 会把 null 反写进缓存）。
  Future<void> _adoptPushedDisplayTitle({
    required String? bookKey,
    required String? displayTitle,
    required int displayTitleAt,
  }) async {
    if (bookKey == null ||
        bookKey.isEmpty ||
        displayTitle == null ||
        displayTitle.isEmpty) {
      return;
    }
    // 无头服务端注入引擎的只写 DB 实现（LWW 判据同 app）；app 注入的版本多做一步写穿
    // MediaSource 内存缓存。
    try {
      await _adoptOverrideTitle(
        bookKey: bookKey,
        title: displayTitle,
        updatedAt: displayTitleAt,
      );
    } catch (e, stack) {
      // 书已经入库了——显示名没落上不该把整个 PUT 变成 HTTP 500。
      engineLog.log(
        'LocalLibraryHostService.adoptPushedDisplayTitle',
        e,
        stack,
      );
    }
  }

  /// 从 host 书库删除书名为 [title] 的书（DB 行 + 磁盘目录）。
  /// [title] 含路径穿越字符时抛 [ArgumentError]。
  ///
  /// [dismissFromSources]：配对设备上的用户删的，与 host 自己删同一件事，host 的库根下次扫描不再
  /// 加回来（默认）。服务端管理端清理不属于任何现有库根的条目时为假：同一本书还在现有库根里的，
  /// 以库根为准、下次扫描照常入库。
  @override
  Future<void> deleteBook(
    String title, {
    bool dismissFromSources = true,
  }) async {
    _assertSafeName(title);
    EpubBookRow? removed;
    Future<void> remove() => _runDeletion(
      (PeerDeleteOperation? operation) async {
        final List<EpubBookRow> rows = await _db.getAllEpubBooks();
        final EpubBookRow? row = _findBookByTitleOrKey(rows, title);
        if (row == null) return; // 幂等：不存在则静默跳过
        if (operation != null && (row.localAddedAt ?? 0) > operation.cutoff) {
          return;
        }

        // DB 行外的清理（[_cleanupBookOnDisk]：override 书名与封面）放到删行**成功之后**——
        // 先清再删行失败，书留着而它的封面已经没了。解压目录、有声书 / 配对字幕书持久目录
        // 是这些行的受管文件，删行触发器释放引用、由回收器删（BUG-5825）。

        // DB 事务：删除 EpubBooks 行及其所有关联行（readerPositions / bookmarks /
        // srtBooks / audioCues / audiobooks）。见 HBK-AUDIT-041。
        // TODO-1195 part B：用户删书记墓碑，避免旧备份合并导入时复活。
        final int deleted = await _db.deleteEpubBook(
          row.bookKey,
          tombstone: true,
          dismissSourceKinds: dismissFromSources ? null : const <String>{},
        );
        if (deleted > 0) removed = row;
        // BUG-2945：再记同步删除墓碑。上面的 tombstone 只防旧备份复活，其它设备
        // 拉 /api/tombstones 读的是 sync_deletion_tombstones——host 不写，「从所有
        // 设备删除」就只删掉了发起端与 host 两份。
        if (deleted > 0) {
          await _writeHostSyncTombstone(
            SyncTombstoneKind.book,
            row.bookKey,
            cloudFolderName: sanitizeTtuFilename(row.title),
          );
        }

        // 解压目录是这一行的受管文件：删行触发器已释放引用，由唯一回收器
        // `ManagedFileKeeper` 删（BUG-5825），这里不碰磁盘。
      },
      afterCommit: () async {
        if (removed case final EpubBookRow row) {
          await _cleanupBookOnDisk?.call(row);
        }
      },
    );
    if (!dismissFromSources) return remove();
    // 删行与回执同一个事务：来源里原件的指纹要在开事务之前取好。
    final EpubBookRow? target = _findBookByTitleOrKey(
      await _db.getAllEpubBooks(),
      title,
    );
    await _db.withSourceDismissalFingerprints(
      mediaTypes: kBookRowSourceMediaTypes,
      uids: <String>[?target?.uid],
      action: remove,
    );
  }

  /// 读 host 端书 [bookKey] 的阅读进度（TODO-767）。书在库 → 直读 host 自己的书级进度
  /// （[FushiDatabase.getBookPosition]，与 host 本地阅读该书时同一真相源；单卷漫画是它那
  /// 一章状态的投影，设计 §3.9），读前先收养这个书键的 progress-only 记录（[ProgressOnlyHost]）；
  /// 书不在库 → 这个书键的记录。都没有 / 章节式漫画返回 [RemoteBookProgress.empty]。
  @override
  Future<RemoteBookProgress> getBookProgress(String bookKey) async {
    await _progressOnly._ensureAdopted();
    return _syncStateLocked(
      () => _db.transaction(() => _bookProgressInTransaction(bookKey)),
    );
  }

  /// [getBookProgress] 的事务内实现（写入路径在自己的事务里复用）：先收养再读。
  Future<RemoteBookProgress> _bookProgressInTransaction(String bookKey) async {
    // v82：wire 键 bookKey → 本地子表键 uid 换算。
    final EpubBookRow? book = await _db.getEpubBook(bookKey);
    if (book == null || book.uid.isEmpty) {
      return await _progressOnly._bookRecord(bookKey) ??
          RemoteBookProgress.empty;
    }
    await _progressOnly._adoptBook(bookKey, book);
    return _remoteProgressOf(await _db.getBookPosition(book.uid));
  }

  static RemoteBookProgress _remoteProgressOf(BookPosition? p) => p == null
      ? RemoteBookProgress.empty
      : RemoteBookProgress(
          sectionIndex: p.sectionIndex,
          normCharOffset: p.normCharOffset,
          charOffset: p.charOffset,
          updatedAtMs: p.updatedAt,
        );

  /// 进度仓的落库位置 → wire 面貌（无精确锚为 -1，与 [getBookProgress] 读行同口径）。
  static RemoteBookProgress _remoteBookProgressOf(ReaderPosition p) =>
      RemoteBookProgress(
        sectionIndex: p.sectionIndex,
        normCharOffset: p.normCharOffset,
        charOffset: p.charOffset ?? -1,
        updatedAtMs: p.updatedAt,
      );

  /// 全库书籍进度一次读齐（[BookProgressBatchHost]，反馈 kM-Gb_Xnu-）。
  ///
  /// 与 [getBookProgress] 同口径：书库的书经 epub_books 换算成本地 uid 读书级进度（书不在
  /// 库 / uid 为空 / 无书级进度的书不进结果）；不在书库的书键给它的 progress-only 记录。读前
  /// 先确保本连接的全量收养跑过，书库的书压过同键记录（收养后本不会两边都有）。全表读，无逐书
  /// 查询。
  @override
  Future<Map<String, RemoteBookProgress>> getAllBookProgress() async {
    await _progressOnly._ensureAdopted();
    final Map<String, String> bookKeyByUid = <String, String>{
      for (final EpubBookRow b in await _db.getAllEpubBooks())
        if (b.uid.isNotEmpty) b.uid: b.bookKey,
    };
    final Set<String> libraryKeys = bookKeyByUid.values.toSet();
    return <String, RemoteBookProgress>{
      for (final MapEntry<String, RemoteBookProgress> e
          in (await _progressOnly._allBookRecords()).entries)
        if (!libraryKeys.contains(e.key)) e.key: e.value,
      for (final BookPosition p in (await _db.getAllBookPositions()).values)
        if (bookKeyByUid[p.bookUid] case final String key)
          key: _remoteProgressOf(p),
    };
  }

  /// 把 client 上报的书 [bookKey] 进度写入 host 自己的书级进度（TODO-767）。旧口径（无前置条件、丢弃回执），等价于
  /// [putBookProgressChecked]`(expected: null)`。
  @override
  Future<void> putBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {
    await putBookProgressChecked(bookKey, progress);
  }

  /// 带回执与可选前置条件的书进度写入（BUG-4431，[LivePositionWriteHost]）。判定口径
  /// 只在 [resolveRegisterWrite] 一处。
  ///
  /// 书在库 → 先收养这个书键的 progress-only 记录，再写 host 自己的书级进度。书不在库 →
  /// 写这个书键的记录：已有就照常更新；没有且 [createProgressOnly] → 新建（受
  /// [kProgressOnlyRecordLimit] 约束）；否则 missing，不写（规则见 [ProgressOnlyHost]）。
  /// `reader_positions` 从不写孤儿行：那张表无外键也无 GC，孤儿行会在 host 之后导入同名书时
  /// 被当成它的位置（进度污染）；记录住在自己的表里，经书级进度仓显式收养。
  Future<LiveBookProgressWriteOutcome> putBookProgressChecked(
    String bookKey,
    RemoteBookProgress progress, {
    List<BookProgressBaseline>? expected,
    bool createProgressOnly = false,
  }) async {
    await _progressOnly._ensureAdopted();
    // 窄锁而非 _runExclusive：后者在 app 里罩着整个自动同步轮（含云备份，动辄
    // 几分钟），对端这条单行 PUT 排在后面拿不到响应头，15s 判超时——而 host 等锁
    // 放开后照样落库，对端便漏记「已对齐」，下一轮误报进度冲突。读-比较-写整段在
    // 锁内，两个对端并发上报不会互相用旧值盖掉对方。
    //
    // 锁只串住对端之间；本机出站同步（云导入 / 互联 client 落地）与本机阅读器不拿
    // 这把锁，前者经书级进度仓（`ReaderProgressStore` 的 `DecidedAgainst`）在事务里比较后
    // 写入（BUG-3537）。这里的读-比较-写也放进同一个 DB 事务，两边才互不插队：否则
    // 出站落地正好写在本端「读 current」与「写 winner」之间时，会被这里按旧的
    // current 算出的 winner 盖掉。前置条件也在同一事务里比较，才是原子的。书在不在库
    // 也在事务里判，收养与判定之间不插进别的写者。
    late LiveBookProgressWriteOutcome outcome;
    await _runSyncStateExclusive(
      () => _db.transaction(() async {
        final EpubBookRow? hostBook = await _db.getEpubBook(bookKey);
        if (hostBook == null || hostBook.uid.isEmpty) {
          outcome = await _progressOnly._putBook(
            bookKey,
            progress,
            expected: expected,
            createProgressOnly: createProgressOnly,
          );
          return;
        }
        // 章节式漫画没有书级进度（设计 §3.9）：与「不在库」同一个回执，不落任何一行
        // （同键记录在收养时删掉：它落不进任何地方）。
        if (!hostBook.progressShape.hasBookLevel) {
          await _progressOnly._adoptBook(bookKey, hostBook);
          outcome = const LiveBookProgressWriteOutcome(
            result: LiveWriteResult.missing,
            current: RemoteBookProgress.empty,
          );
          return;
        }
        final RemoteBookProgress current = await _bookProgressInTransaction(
          bookKey,
        );
        // 未来时间戳防护在判定函数里：上报戳截到 host 当前时刻 + 余量，已存的
        // 超限毒戳按 0 比较。
        final ({LiveWriteResult result, RemoteBookProgress next}) decision =
            resolveRegisterWrite(
              kBookProgressRegister,
              current: current,
              incoming: progress,
              expected: expected,
              nowMs: DateTime.now().millisecondsSinceEpoch,
            );
        if (decision.result != LiveWriteResult.applied) {
          outcome = LiveBookProgressWriteOutcome(
            result: decision.result,
            current: decision.next,
          );
          return;
        }
        final RemoteBookProgress next = decision.next;
        // 裁决（寄存器语义）对着同一事务里刚读到的 current 做出，落地经书级进度仓的比较后
        // 写入（文字书一行、单卷漫画那一章的章状态由数据层按形态分派），写入与广播走同一个
        // 写口。回给对端的是进度仓的结论：写进去了就回落库后的那一行；被挡下（本端在判定后
        // 变了）就回前置条件不符与现行行，绝不在没落库时告诉对端「已落地」。
        final ReaderProgressOutcome landed = await _commitHostBookProgress(
          _db,
          bookUid: hostBook.uid,
          progress: next,
          guard: DecidedAgainst(current.updatedAtMs),
        );
        outcome = switch (landed) {
          ReaderProgressWritten(:final ReaderPosition position) =>
            LiveBookProgressWriteOutcome(
              result: LiveWriteResult.applied,
              current: _remoteBookProgressOf(position),
            ),
          ReaderProgressKept(current: final ReaderPosition? now) =>
            LiveBookProgressWriteOutcome(
              result: LiveWriteResult.preconditionFailed,
              current: now == null
                  ? RemoteBookProgress.empty
                  : _remoteBookProgressOf(now),
            ),
          // 只有会话写入会判「已在位」，外来写入不会。
          ReaderProgressAligned() => throw StateError(
            'adopted progress write reported aligned',
          ),
        };
      }),
    );
    return outcome;
  }

  /// 按 [id]（downloadId：bookKey 或 title）单查书封面磁盘路径（对称
  /// [videoCoverPath]）。优先按 bookKey 单行查；未命中（旧 client 用 title 当
  /// downloadId）回退全表按 title/bookKey 匹配——仍只是一次 DB 查询 + 几次 stat，
  /// 没有旧 listBooks 的逐书标签/有声书/合集重活。
  @override
  Future<String?> bookCoverPath(String id) async {
    EpubBookRow? row = await _db.getEpubBook(id);
    row ??= _findBookByTitleOrKey(await _db.getAllEpubBooks(), id);
    if (row == null) return null;
    return resolveEpubCoverFilePathAsync(
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      coverPath: row.coverPath,
    );
  }

  /// 导出失败时清掉刚建的临时目录（best-effort）。
  Future<void> _deleteTempDir(Directory dir) async {
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // 随系统临时目录策略清理。
    }
  }
}

// ── 本域私有的顶层 helper（原 LocalLibraryHostService 的 private static；mixin 体内看不到
//    宿主类的 static，故提到库顶层）。

EpubBookRow? _findBookByTitleOrKey(
  List<EpubBookRow> rows,
  String titleOrBookKey,
) => rows.cast<EpubBookRow?>().firstWhere(
  (EpubBookRow? r) => r!.bookKey == titleOrBookKey || r.title == titleOrBookKey,
  orElse: () => null,
);

final RegExp _fushiBookKeyPattern = RegExp(r'^fushi://book/(.+)$');

/// 本机作互联 host 时，对端来源的书级进度落到 host 书 [bookUid] 的**唯一**提交点：对端
/// `putBookProgress`（寄存器裁决后比较后写入，[DecidedAgainst]）与 progress-only 记录收养
/// （来源严格较新才落，[SourceNewer]）都经这里交给书级进度仓（裁决、外来戳截断、向开着的
/// 阅读器会话广播落地都在进度仓里，BUG-5655）。须在调用方的事务里调。
Future<ReaderProgressOutcome> _commitHostBookProgress(
  FushiDatabase db, {
  required String bookUid,
  required RemoteBookProgress progress,
  required ReaderProgressGuard guard,
}) => ReaderProgressStore(db).commit(
  AdoptedProgressWrite(
    bookUid: bookUid,
    sectionIndex: progress.sectionIndex,
    normCharOffset: progress.normCharOffset,
    charAnchor: progress.charOffset >= 0
        ? ReaderCharAnchor.exact(progress.charOffset)
        : ReaderCharAnchor.none,
    sourceStamp: progress.updatedAtMs,
    guard: guard,
  ),
);
