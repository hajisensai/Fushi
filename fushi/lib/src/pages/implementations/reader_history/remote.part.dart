// GENERATED-NOTE: extracted from reader_fushi_history_page.dart (TODO-587).
part of '../reader_fushi_history_page.dart';

/// 同一份远端清单可同时出现在多张书架。确认后先占住这一项，直至删除请求结束。
/// 只影响同一来源、同一类条目；不写「从本机隐藏」，新清单中的重新上传仍可见。
typedef _ShelfDeleteKey = ({String source, String domain, String id});

final ChangeNotifierProvider<_ShelfDeletes> _shelfDeletesProvider =
    ChangeNotifierProvider<_ShelfDeletes>(
      (ref) => _ShelfDeletes(ref.read(remoteLibraryCacheProvider)),
    );

class _ShelfDeletes extends ChangeNotifier {
  _ShelfDeletes(this._cache);
  final RemoteLibraryCache _cache;
  final Set<_ShelfDeleteKey> _pending = <_ShelfDeleteKey>{};
  final Map<_ShelfDeleteKey, int> _deletedAt = <_ShelfDeleteKey, int>{};
  int _revision = 0;

  // 成功后仅遮住删除前发出的请求及其旧快照。清单重拉失败时，回退快照也必须过这个门。
  bool hidden(_ShelfDeleteKey key, int revision) =>
      _pending.contains(key) || (_deletedAt[key] ?? 0) > revision;

  // 空闲时书架每次重建无需为每张卡构造键、查表。
  bool hidesBook(_RemoteBookState state, RemoteBookInfo book) =>
      (_pending.isNotEmpty || state.revision != _revision) &&
      hidden(state.bookKey(book), state.revision);

  bool hidesSrt(_RemoteBookState state, RemoteAudiobookInfo book) =>
      (_pending.isNotEmpty || state.revision != _revision) &&
      hidden(state.srtKey(book), state.revision);

  bool begin(_ShelfDeleteKey key, int revision) {
    if (hidden(key, revision)) return false;
    _pending.add(key);
    notifyListeners();
    return true;
  }

  void finish(_ShelfDeleteKey key, {required bool deleted}) {
    _pending.remove(key);
    if (deleted) {
      // 离开页面也要作废发起删除时的来源。已有请求即使迟到也不能再占据缓存槽。
      _cache.invalidateSource(key.source);
      _deletedAt[key] = ++_revision;
    }
    if (hasListeners) notifyListeners();
  }
}

/// remote domain methods extracted via part-of (TODO-587); shared private scope.
extension _ReaderHistoryRemote on _ReaderFushiHistoryPageState {
  Future<OwnLibraryRemoteSources<RemoteBookClient>>
  _resolveRemoteBookSources() async {
    final Future<List<RemoteBookClient>> Function()? injected =
        _pageWidget.remoteBookSourcesLoader;
    if (injected != null) {
      return OwnLibraryRemoteSources<RemoteBookClient>(
        sources: await injected(),
        failures: const <OwnLibraryRemoteSourceFailure>[],
      );
    }

    // 互联（局域网 fushi server）对端的 live 库与云盘备份后端（经
    // CloudRemoteBookClient 适配，TODO-665 阶段1）**并存**（拍板台
    // pr4581-remote-sources）：能用的都列，同一本书只留互联那条。判定与「已从本机
    // 移除的远端书」找回列表、视频库共用一条。
    return resolveShelfRemoteBookSources(appModel.database);
  }

  /// 当前远端来源里身份为 [sourceId] 的那个；来源已不可用（开关关掉 / 未配对）时 null。
  RemoteBookClient? _remoteBookSourceById(String? sourceId) {
    if (sourceId == null) return null;
    for (final RemoteBookClient client in _remoteBookSources) {
      if (client.remoteLibrarySourceId == sourceId) return client;
    }
    return null;
  }

  /// 产出这本远端书的来源（书架上每本远端书按条目找回自己的来源，拍板台
  /// pr4581-remote-sources）；来源已不可用时 null。
  RemoteBookClient? _remoteBookOwnerOf(RemoteBookInfo book) =>
      _remoteBookSourceById(_lastRemoteState?.bookSources[book.downloadId]);

  /// 产出这本纯 SRT 远端有声书的来源；来源已不可用时 null。
  RemoteBookClient? _remoteSrtOwnerOf(RemoteAudiobookInfo book) =>
      _remoteBookSourceById(_lastRemoteState?.srtSources[book.identity]);

  /// 是否应该去问远端要书列表。
  ///
  /// BUG-1181：漫画书架（`mangaOnly`）和书架是**同一个 State 类**的两个实例，都注册了
  /// [_onShellTabActivated]，且该回调判的是 `== HomeTab.books`。于是切到书架会触发两次
  /// 完整拉取，漫画那次的结果在 build 里被 `!_mangaOnly` 直接丢掉——纯浪费一整轮网络。
  ///
  /// BUG-1182：`showRemoteEntries` 开关此前只在 build 的 `showRemote` 处生效（本文件
  /// 上游 `reader_fushi_history_page.dart` 的 remote 门控），拉取照发不误。关掉「显示
  /// 远端条目」的用户仍然全额付网络代价，只是结果被丢弃。门控前移到取数之前。
  /// 用 `appModelNoUpdate`（不 watch）：本门控只读 prefsRepo，与 AppModel 的通知无关；
  /// 而本 getter 会在 prefsRepo 回调等非 build 时机被调用，那里 `ref.watch` 非法。
  /// 互联完整支持批次：漫画书架不再被排除在远端之外——host 的漫画（format='manga'
  /// + hasMangaContent）以占位卡出现在漫画书架并可下载（漫画包通道）。BUG-1181 担心
  /// 的「双份拉取浪费」由共享 TTL 缓存（BUG-1180）吸收：两个书架命中同一份清单。
  ///
  /// 「同步与备份 + 互联」模块（[ModuleId.sync]）关掉时同样在此早退：远端书列表来自
  /// 互联对端 / 云盘后端，属该模块。门控放在取数之前（与 BUG-1182 同一位置）才能做到
  /// **零网络请求**，而不是拉完再丢。
  bool get _shouldLoadRemoteBooks =>
      appModelNoUpdate.prefsRepo.showRemoteEntries &&
      _moduleVisibility.isEnabled(ModuleId.sync);

  Future<_RemoteBookState?> _loadRemoteBooks({
    bool forceRefresh = false,
  }) async {
    if (!_shouldLoadRemoteBooks) {
      _remoteBookSources = const <RemoteBookClient>[];
      return null;
    }
    final OwnLibraryRemoteSources<RemoteBookClient> resolved =
        await _resolveRemoteBookSources();
    if (!mounted) return null;
    for (final OwnLibraryRemoteSourceFailure failure in resolved.failures) {
      debugPrint('[reader-shelf] remote book source failed: ${failure.error}');
    }
    _remoteBookSources = resolved.sources;
    if (resolved.sources.isEmpty) {
      // 一个来源都没有：没配（null = 不显示远端区），或配了但解析失败（失败态）。
      return resolved.failures.isEmpty
          ? null
          : const _RemoteBookState(books: <RemoteBookInfo>[], failed: true);
    }
    // 各来源各自取清单、各自过本端去重 / 隐藏 / 墓碑（这些都按来源身份记账），
    // 再按来源优先级合并（[_mergeRemoteBookStates]）。
    final List<_RemoteBookState> perSource =
        await Future.wait(<Future<_RemoteBookState>>[
          for (final RemoteBookClient client in resolved.sources)
            _loadRemoteBooksFrom(client, forceRefresh: forceRefresh),
        ]);
    return _mergeRemoteBookStates(<({String sourceId, _RemoteBookState state})>[
      for (int i = 0; i < perSource.length; i++)
        (
          sourceId: resolved.sources[i].remoteLibrarySourceId,
          state: perSource[i],
        ),
    ], sourceFailed: resolved.failures.isNotEmpty);
  }

  /// 一个远端来源的书架远端态（取清单 + 本端去重 / 隐藏 / 墓碑过滤）。拉取失败 →
  /// `failed` 态（不抛）。
  Future<_RemoteBookState> _loadRemoteBooksFrom(
    RemoteBookClient client, {
    required bool forceRefresh,
  }) async {
    final String sourceId = client.remoteLibrarySourceId;
    final int revision = ref.read(_shelfDeletesProvider)._revision;
    try {
      // 「从所有设备删除」过的书（BUG-3508）：墓碑送达 host 前 host 清单里还有它，
      // 本地行一删去重就命不中，刚删的书会以云端占位卡回到书架上。**先于取清单读**
      // （见 loadPendingRemoteDeletionKeys）。
      final Set<String> deletedBookKeys = await loadPendingRemoteDeletionKeys(
        appModel.database,
        SyncTombstoneKind.book,
        remoteLibrarySourceId: client.remoteLibrarySourceId,
      );
      // BUG-1180：经共享缓存取清单——切回书架 tab（[_onShellTabActivated]）不再必然
      // 打一轮网络，TTL 内直接复用；首页 dashboard 刚拉过的同一份列表也在这里命中。
      // 缓存只包住「问对端要清单」这一步，下面的本地库查询与去重仍每次照跑，所以本地
      // 新增/删除的书立即反映在混排网格里。
      // 槽 = 来源身份 + 域（BUG-1202）：互联对端与云盘书库都往 books 域写，共用一个
      // 槽会让「关掉互联开关 / 换云盘后端」之后 TTL 内看到上一个来源的书。
      final List<RemoteBookInfo> books = await _remoteCache.read(
        sourceId: client.remoteLibrarySourceId,
        key: RemoteLibraryCacheKeys.books,
        forceRefresh: forceRefresh,
        fetch: client.listRemoteBooks,
      );
      final RemoteCollectionAdoptionService adoption =
          RemoteCollectionAdoptionService(appModel.database);
      await adoption.adoptBooks(books);
      // #6: 远端与本地是同一本书时（同 bookKey）不在混排网格重复展示（只显示本地卡）。
      final List<EpubBookMeta> localBooks = await appModel.database
          .getEpubBookMetas();
      final Set<String> localKeys = <String>{
        ...localBooks.map((EpubBookMeta r) => r.bookKey),
        ...(await CollectionBookIdentityIndex.load(
          appModel.database,
        )).uidByKey.keys,
      };
      // BUG-2505：本端已有 EPUB 但还没有配套有声书的 bookKey，要与远端 hasAudiobook
      // 对上——这些书被下面的去重整条藏掉，它们的有声书只能从本地书卡菜单补拉。
      // 漫画架与有声书无交集，不查。
      //
      // BUG-2551：判据是「音频**文件**此刻还在不在」，不是「有没有 Audiobooks 行」。
      // 一本零音频 / 断链的本地有声书（坏包落地、或引用导入后原文件被移走）在表里
      // 和正常有声书长得一模一样，按行算就会被当成「本端已有有声书」——于是
      // BUG-2505 好不容易补上的那个补拉入口又被挡掉：用户第一次没下成功之后，
      // 书架上再也找不到第二次下载的地方。
      final Set<String> localAudiobookKeys = <String>{};
      if (!_mangaOnly) {
        for (final AudiobookRow ab
            in await appModel.database.getAllAudiobooks()) {
          if (await audiobookAudioIsIntact(
            audioPathsJson: ab.audioPathsJson,
            audioRoot: rootRegistry.tryResolveNullable(ab.audioRoot),
          )) {
            localAudiobookKeys.add(ab.bookKey);
          }
        }
      }
      // 分架过滤（互联完整支持批次）：普通书架 = 可下载 EPUB / PDF 原件
      // （hasBookShelfContent；PDF 见反馈 Jq1_ujHa4t——此前只认 hasContent，host 上
      // 的 PDF 在这里整本被滤掉）；漫画
      // 书架 = 可读漫画（format='manga' + hasMangaContent 的单卷漫画包，或
      // hasMangaChapters 的对端在线条目——BUG-2474：后者根目录只有占位 manga.json，
      // 按 hasMangaContent 判永远 false，修复前整体从漫画架消失）。判据与互联漫画源
      // 的清单过滤共用一条（[InterconnectMangaCatalog.isReadableRemoteManga]）。
      // 两架互斥，同一条目绝不重复出现。
      final List<RemoteBookInfo> withContent = _mangaOnly
          ? books.where(InterconnectMangaCatalog.isReadableRemoteManga).toList()
          // BUG-4197：独立字幕书的正文不单独成卡——字幕书本身按 uid 出现在有声书
          // 占位里，下载时收端按 cue 再生成正文。
          : books
                .where(
                  (RemoteBookInfo book) =>
                      book.hasBookShelfContent && !book.isSubtitleBookBody,
                )
                .toList();
      // 章节式条目加入本机后是一条 runtime=interconnect 的在线书架行，bookKey 由
      // 身份推导（与对端 bookKey 不同），按对端键去重永远命不中——按本机会得到的
      // 键再去一次重，否则加入后占位卡与本地卡并排出现。
      final List<RemoteBookInfo> notAdopted = <RemoteBookInfo>[
        for (final RemoteBookInfo book in withContent)
          if (!book.hasMangaChapters ||
              !localKeys.contains(
                InterconnectMangaCatalog.localBookKeyFor(book.downloadId),
              ))
            book,
      ];
      // 纯 SRT（standalone）远端有声书：仅互联后端有 live 有声书 API。列出对端全部
      // 有声书，只留 standalone（bookKey 空、身份=uid）且本地无同 uid SrtBook 的项，
      // 作为可下载占位卡。云盘后端无此 API → 空列表（占位卡不出现，与能力边界一致）。
      // 漫画书架与有声书无交集，恒空。
      final _RemoteSrtLists remoteSrt = _mangaOnly
          ? (
              audiobooks: const <RemoteAudiobookInfo>[],
              refetch: const <String, RemoteAudiobookInfo>{},
              revisions: const <String, String>{},
              failed: false,
            )
          : await _loadStandaloneRemoteSrtAudiobooks(
              client,
              forceRefresh: forceRefresh,
            );
      // 「仅从本机移除」过的远端书不再出占位卡（对端那份不动）。互联按对端身份区分：
      // 在 A 机隐藏的书换到 B 机不受牵连。
      final Map<String, RemoteBookInfo> audiobookRefetch =
          remoteAudiobookRefetchCandidates(
            remote: withContent,
            localBookKeys: localKeys,
            localAudiobookKeys: localAudiobookKeys,
            keyOf: sanitizeTtuFilename,
          );
      final List<HiddenRemoteBook> hidden =
          appModelNoUpdate.prefsRepo.hiddenRemoteBooks;
      final String? sourceHost = hidden.isEmpty
          ? null
          : await remoteBookSourceHost(appModel.database, client);
      // 有声书版本记录（「有更新」「冲突」两个判据共用一次读）。
      final Map<String, String> bookRefetchIds = <String, String>{
        for (final MapEntry<String, RemoteBookInfo> e
            in audiobookRefetch.entries)
          e.key: e.value.downloadId,
      };
      final String revisionSource = await remoteAudiobookRevisionSource(
        appModelNoUpdate.database,
        client,
      );
      final Map<String, RemoteAudiobookRevisionRecord> storedRevisions =
          (await RemoteAudiobookRevisionStore(
            appModelNoUpdate.database,
          ).load()).forSource(revisionSource);
      final _RemoteBookState state = _RemoteBookState(
        books: dedupeRemoteBooks(
          remote: filterOutLocallyDeletedRemoteBooks(
            remote: <RemoteBookInfo>[
              for (final RemoteBookInfo book in notAdopted)
                if (!isRemoteBookHidden(
                  hidden,
                  sourceId: client.remoteLibrarySourceId,
                  sourceHost: sourceHost,
                  remoteId: book.downloadId,
                ))
                  book,
            ],
            deletedKeys: deletedBookKeys,
            keyOf: sanitizeTtuFilename,
          ),
          localBookKeys: localKeys,
          keyOf: sanitizeTtuFilename,
        ),
        audiobookOnly: remoteAudiobookOnlyCandidates(
          remote: withContent,
          localBookKeys: localKeys,
          localAudiobookKeys: localAudiobookKeys,
          keyOf: sanitizeTtuFilename,
        ),
        audiobookRefetch: audiobookRefetch,
        srtAudiobooks: remoteSrt.audiobooks,
        srtRefetch: remoteSrt.refetch,
        srtFailed: remoteSrt.failed,
        // 本机下载过、host 上之后换过音频 / 字幕的有声书：书卡副行与菜单提示有更新。
        audiobookUpdates: remoteAudiobookUpdateKeys(
          bookRefetch: bookRefetchIds,
          srtRefetchUids: remoteSrt.refetch.keys,
          remoteRevisions: remoteSrt.revisions,
          stored: storedRevisions,
          sourceId: revisionSource,
        ),
        // 同步 sweep 判出两端都改过的有声书：菜单多一项「保留本机这份」（BUG-6374）。
        audiobookConflicts: <String, String>{
          for (final String key in remoteAudiobookConflictKeys(
            bookRefetch: bookRefetchIds,
            remoteRevisions: remoteSrt.revisions,
            stored: storedRevisions,
            sourceId: revisionSource,
          ))
            key: revisionSource,
        },
      );
      return state.attributedTo(sourceId, revision);
    } on Exception catch (e) {
      // spec §2.4 离线语义：拉取失败 → 这个来源的占位卡不出现（failed 门控）。
      debugPrint('[reader-shelf] remote book list failed ($sourceId): $e');
      return const _RemoteBookState(books: <RemoteBookInfo>[], failed: true);
    }
  }

  /// 非强制的远端书重载：本地有声书列表变动、占位卡落地成本地书等「本地确实变了」
  /// 的事件走这里。远端清单本身经 [RemoteLibraryCache] 的 TTL 判断是否真要联网，
  /// 所以不会变成一轮网络往返（BUG-1180）。要**强制**穿透缓存只有一个入口：
  /// 用户显式下拉刷新（[_pullToRefreshBooks]）。切回 tab 的对账不走这里，见
  /// [_reconcileRemoteBooksOnActivation]。
  void _refreshRemoteBooks() {
    _rebuild(() {
      _remoteBooksFuture = _loadRemoteBooks();
    });
  }

  /// 切回本书架所在 tab 时的远端对账（BUG-992）：重算一遍远端态，**内容变了才换上**。
  ///
  /// BUG-4847：这里曾无条件走 [_refreshRemoteBooks]——换 future 那一下整页重建
  /// 一遍，future 完成（TTL 内是下一帧）再整页重建一遍，书架网格连同全部卡片每次
  /// 切回都白建两轮（实测两帧 33 + 24 ms）。绝大多数切回远端态一字未变，于是先在
  /// 后台算完、与屏上那份比内容（[_remoteBookStateSignature]），相同就什么都不动。
  Future<void> _reconcileRemoteBooksOnActivation() async {
    final Future<_RemoteBookState?>? shownFuture = _remoteBooksFuture;
    // 首次取数还没发起（书列表未就绪）：交给 build 里那条 `??=`。
    if (shownFuture == null) return;
    final Future<_RemoteBookState?> pending = _loadRemoteBooks();
    final _RemoteBookState? next = await pending;
    final _RemoteBookState? shown = await shownFuture;
    if (!mounted) return;
    // 对账期间别处已经换上了更新的一次取数（下拉刷新、本地变动）：以那一次为准。
    if (!identical(_remoteBooksFuture, shownFuture)) return;
    if (shown?.revision == next?.revision &&
        _remoteBookStateSignature(shown) == _remoteBookStateSignature(next)) {
      return;
    }
    _rebuild(() {
      _remoteBooksFuture = pending;
    });
  }

  /// 下拉刷新 = **手动同步**：先跑一遍云备份 / 互联同步，再强制重拉远端书列表（并失效
  /// 本地书 / 有声书列表 provider 一并重读），await 全程完成后指示器才收起。
  ///
  /// 顶层 tab 保活（[HomePage] 的 `_keepAliveTabs`）后，切回书架不再隐式重拉远端，
  /// 故给用户一个**显式**强制刷新入口——对端设备 / 云盘新增的书，不重启 app 也能刷出来。
  ///
  /// 同步必须排在重读列表**之前**：同步会往本地库里落新书和新进度，先刷列表就会漏掉
  /// 本次同步的产物，用户得再下拉一次才看得见。没配同步后端时
  /// [runPullToRefreshSync] 直接返回 notConfigured（且不弹提示），退化成纯列表
  /// 刷新——与加同步之前的行为一字不差。
  /// [_loadRemoteBooks] 内部吞异常返回 failed 态，await 不会抛，指示器必定收起；
  /// 失败态在 await 后消费成一条可见 SnackBar（BUG-1693 批审计 P1——此前
  /// `failed:true` 置了没人读，显式下拉失败与成功在 UI 上一模一样）。
  Future<void> _pullToRefreshBooks() async {
    // 同步模块关掉时只摘掉「同步」这一段（门在 [runPullToRefreshSync] 里），下拉手势
    // 本身保留（后半段重读本地列表照跑）——下拉刷新本地书架与同步无关，一起关掉是误伤。
    await runPullToRefreshSync(context: context, appModel: appModel);
    if (!mounted) return;
    ref.invalidate(fushiBooksProvider);
    ref.invalidate(srtBooksProvider);
    _batchAudiobookInfoFuture = null;
    _batchAudiobookInfoResult = const <String, _AudiobookInfo>{};
    // 显式下拉 = 用户要最新的：强制穿透 [RemoteLibraryCache] 的 TTL（BUG-1180）。
    final Future<_RemoteBookState?> future = _loadRemoteBooks(
      forceRefresh: true,
    );
    _rebuild(() {
      _remoteBooksFuture = future;
      // 合集折叠映射也一并重载：下拉刷新前若后台同步落了新合集成员，只失效书列表
      // 而不重载 _shelfMapsFuture 会让新成员仍不成组（合集不渲染）。
      _shelfMapsFuture = _loadShelfMaps();
    });
    final _RemoteBookState? state = await future;
    if (!mounted) return;
    // 对齐视频侧 [_pullToRefresh]：显式刷新失败必须可见。只给一句本地化、可执行
    // 的友好提示；原始异常（TimeoutException / SocketException 等开发者文本）绝不
    // 进 UI，只留在 [_loadRemoteBooks] 的 debugPrint 供排查。
    if (state != null && state.anyFailed) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_list_failed)));
    }
  }

  /// 多端库联合视图占位卡（spec 2026-07-12 §2.1）：正常书卡尺寸 + 远端封面 +
  /// 副行「☁ 未下载」（[_remoteCardTaskView]），混排进书架主网格（[_ShelfBookSlot.remote]
  /// → [_buildShelfGroupCard] 散卡路径）。短按复用现有下载→入库链
  /// （[_downloadRemoteBook]），完成后原地变正常卡（下载后 dedup 去重隐藏占位）。
  ///
  /// [selectable]（默认 true）= 多选态可勾选（BUG-2458：勾选后经批量栏「下载」一起
  /// 下）；合集行成员卡传 false，与本地成员卡同规则。壳（[_bookCardShell]）在多选
  /// 态把点击接成勾选，只有非多选态点击才走下载。
  /// [focusIdPrefix]：合集详情页渲染路径传 'collection-detail-' 隔离焦点 id 命名
  /// 空间（BUG-1009——详情页 push 在书架之上，两条路由同时存活，同名 focusId 会被
  /// 焦点注册表按 id 覆盖）；书架路径恒空串（id 不变）。
  Widget _buildRemoteBookCard(
    RemoteBookInfo book, {
    bool selectable = true,
    String focusIdPrefix = '',
  }) {
    final String safeKey = _safeRemoteBookKey(book.title);
    return _bookCardShell(
      slotAspectRatio: kShelfBookCardAspectRatio,
      cardKey: ValueKey<String>('remote_book_card_$safeKey'),
      focusId: FushiFocusId(
        '${focusIdPrefix}reader-shelf-remote-book-$safeKey',
      ),
      selectionKey: selectable ? _remoteBookSelectionKey(book) : null,
      onTap: () => _downloadRemoteBook(book),
      // 短按仍直接下载（无本地副本不能直接读，下载合理）；长按 / 桌面右键
      // （_bookCardShell.onSecondaryTap 同绑 onLongPress）改弹选项面板，与本地
      // 书卡长按一致（TODO-768 / BUG-416）。
      onLongPress: () => _showRemoteBookDialog(book),
      // 下载态订阅挂在卡自己这层（BUG-3337，见 [_remoteBookTaskBadge]）。
      child: Consumer(
        builder: (BuildContext _, WidgetRef taskRef, Widget? __) {
          final _RemoteCardTaskView view = _remoteCardTaskView(
            taskRef: taskRef,
            taskId: InterconnectDownloadManager.bookTaskId(book.downloadId),
            safeKey: safeKey,
            keyPrefix: 'remote_book',
            audiobook: book.hasAudiobook,
          );
          return _bookCardLayout(
            // BUG-1488：上屏名走 host 下发的显示名（host 改过名即用改后的），身份键
            // （safeKey / _downloadingBooks / downloadId）仍恒用 raw title。
            title: book.displayName,
            // 封面上不压角标（2026-10-25 库页定版）：类型、☁ 未下载、下载失败全进
            // 副行；原右上下载按钮撤掉——点卡片本身就是下载（[onTap]）。
            cover: _buildRemoteBookCover(book),
            meta: view.meta,
            // 进行中 → 铺满封面的压暗 + 进度环（同时副行写百分比 + 进度条）。
            loadingOverlay: view.overlay,
          );
        },
      ),
    );
  }

  /// BUG-2458：批量栏「下载」——把选中的远端占位卡（EPUB / 纯 SRT 有声书）逐个
  /// 交给既有单本下载链（[_downloadRemoteBook] / [_downloadRemoteSrtAudiobook]，
  /// 任务归 [InterconnectDownloadManager] 所有、与本页生命周期无关），先退出
  /// 多选态；进度 / 失败落在各卡副行上（[_remoteCardTaskView]）。
  ///
  /// 选中键只是身份，占位对象要回到最近一次远端目录里找：目录已刷新、该书已
  /// 下载入库被去重隐藏的键自然找不到，跳过即可。
  ///
  /// **串行**：管理器只按 id 去重、无并发上限，「全选 → 下载」若一帧内扇出 N 个
  /// 并行 HTTP + N 个并行导入落库，对手机端互联 host 是真实压力；逐本 await
  /// 让批量与用户逐张点的节奏等价。服务不可达在进循环前判一次，只提示一次
  /// （单本路径每次各弹一条）。
  ///
  /// BUG-3337：勾中的**合集**也参与——下它格子里画着的云端成员
  /// （[_remoteMembersByCollection]），即「合集一键全部下载」。散卡与合集成员按
  /// 下载身份去重，同一本不会排两次。
  Future<void> _batchDownloadSelectedRemote() async {
    final Set<String> keys = _selectedRemoteKeys;
    final List<_ShelfBookSlot> collectionMembers =
        _selectedCollectionRemoteMembers;
    if (keys.isEmpty && collectionMembers.isEmpty) return;
    final _RemoteBookState? state = _lastRemoteState;
    _exitSelectionMode();
    if (state == null && collectionMembers.isEmpty) return;
    if (_remoteBookSources.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    final List<_ShelfBookSlot> targets = <_ShelfBookSlot>[
      if (state != null)
        for (final RemoteBookInfo book in state.books)
          if (keys.contains(_remoteBookSelectionKey(book)))
            _ShelfBookSlot(remote: book),
      if (state != null)
        for (final RemoteAudiobookInfo book in state.srtAudiobooks)
          if (keys.contains(_remoteSrtSelectionKey(book)))
            _ShelfBookSlot(remoteSrt: book),
      ...collectionMembers,
    ];
    await _dispatchRemoteBooks(_pendingRemoteBooks(targets));
  }

  Map<String, _ShelfBookSlot> _pendingRemoteBooks(
    Iterable<_ShelfBookSlot> slots,
  ) {
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    final Map<String, _ShelfBookSlot> pending = <String, _ShelfBookSlot>{};
    for (final _ShelfBookSlot slot in slots) {
      final RemoteBookInfo? book = slot.remote;

      final String id = book != null
          ? InterconnectDownloadManager.bookTaskId(book.downloadId)
          : InterconnectDownloadManager.srtAudiobookTaskId(
              slot.remoteSrt!.identity,
            );
      if (_reservedRemoteBookTasks.contains(id)) continue;
      final InterconnectDownloadTask? task = manager.taskFor(id);
      if (task == null ||
          task.status == InterconnectDownloadStatus.failed ||
          task.status == InterconnectDownloadStatus.completed) {
        pending.putIfAbsent(id, () => slot);
      }
    }
    return pending;
  }

  Future<void> _downloadCollectionBooks(BuildContext detail, int id) async {
    if (!mounted) return;
    Map<String, _ShelfBookSlot> pending() => _pendingRemoteBooks(
      (_remoteMembersByCollection[id] ?? const <_ShelfBookSlot>[]).where(
        (_ShelfBookSlot slot) => slot.remote?.hasMangaChapters != true,
      ),
    );
    final Set<String> selected = pending().keys.toSet();
    if (selected.isEmpty) {
      ScaffoldMessenger.of(detail).showSnackBar(
        FushiSnackBar(content: Text(t.collection_detail_download_none)),
      );
      return;
    }
    final bool confirmed = await showFushiConfirmDialog(
      context: detail,
      title: t.collection_detail_download_books,
      message: t.collection_detail_download_confirm(count: selected.length),
      confirmLabel: t.collection_detail_download_books,
      icon: FushiIcons.download,
    );
    if (!confirmed || !mounted) return;
    // A refreshed catalogue may contain additional books the user never confirmed.
    await _dispatchRemoteBooks(
      pending()..removeWhere((String key, _) => !selected.contains(key)),
    );
  }

  Future<void> _dispatchRemoteBooks(Map<String, _ShelfBookSlot> targets) async {
    _reservedRemoteBookTasks.addAll(targets.keys);
    try {
      for (final MapEntry<String, _ShelfBookSlot> entry in targets.entries) {
        if (!mounted) return;
        final InterconnectDownloadTask? task = ref
            .read(interconnectDownloadManagerProvider)
            .taskFor(entry.key);
        if (task != null && (task.isRunning || task.isPaused)) continue;
        final RemoteBookInfo? book = entry.value.remote;
        if (book != null) {
          await _downloadRemoteBook(book);
        } else {
          await _downloadRemoteSrtAudiobook(entry.value.remoteSrt!);
        }
      }
    } finally {
      _reservedRemoteBookTasks.removeAll(targets.keys);
    }
  }

  /// 多选里勾中的合集折进格子的云端成员（[_remoteMembersByCollection]），按合集
  /// 选中序展开。批量栏「下载」的可用态与派发共用这一份。
  List<_ShelfBookSlot> get _selectedCollectionRemoteMembers => <_ShelfBookSlot>[
    for (final int id in _selectedCollectionIds)
      ...?_remoteMembersByCollection[id],
  ];

  /// 远端占位卡的下载态（BUG-1561 书侧补齐；2026-10-25 库页定版起不再画封面角标，
  /// 全进封面下的副行）：进行中 → 铺满封面的进度层 + 副行百分比 / 进度条；失败 →
  /// 错误语气「下载失败」（tooltip 带 [InterconnectDownloadManager] 存的本地化失败
  /// 原因）；其余（无任务 / 已完成）→「☁ 未下载」（有声书前缀「有声书 ·」）。
  ///
  /// 下载任务的所有者是 app 级管理器、与本页生命周期无关；失败态此前**只**通过
  /// 下载方法里的 SnackBar 出现，页面已 dispose 时被 `if (!mounted) return;` 吃掉
  /// → 用户永远不知道下载挂了。副行让失败态落在卡片上，重进页面照样看得到；
  /// 再点一次下载即重试（新任务顶掉旧失败态）。与视频侧
  /// `_remoteDownloadBadge`（home_video_page.dart）同范式。
  ///
  /// [taskRef] 必须是卡片**自己**那层 [Consumer] 的 ref（BUG-3337）：合集详情页是
  /// push 在书架之上的独立路由，成员卡由书架经 `memberCardBuilder` 造出来，但详情页
  /// 不会因书架重建而重建——此前这里用书架页自己的 `ref.watch`，订阅挂在书架上，
  /// 详情页里的卡永远停在点击那一刻的状态（进度不走、和合集外不一致）。订阅跟着卡
  /// 走，合集内外就是同一个组件、同一个进度来源；顺带书架页也不再因进度整页重建。
  _RemoteCardTaskView _remoteCardTaskView({
    required WidgetRef taskRef,
    required String taskId,
    required String safeKey,
    required String keyPrefix,
    required bool audiobook,
  }) {
    // 只订阅副行可见的状态（整数百分比），字节级进度回报不整页重建（BUG-2944）。
    final InterconnectDownloadBadgeState? task = taskRef.watch(
      interconnectDownloadManagerProvider.select(
        (m) => m.badgeStateFor(taskId),
      ),
    );
    String withKind(String status) =>
        audiobook ? '${t.section_audiobook} · $status' : status;
    switch (task?.status) {
      case InterconnectDownloadStatus.running:
        // 多阶段书任务：副行写「下载中 38%」/「导入中…」/「有声书 45%」，环下
        // 写阶段名——与正文落地后接手的本地卡（[_landedDownloadOverlay]）同一口径。
        final double? progress = _stageOverlayProgress(task!);
        final String status = _stageStatusText(task);
        return _RemoteCardTaskView(
          overlay: RemoteDownloadProgressBadge(
            key: ValueKey<String>('${keyPrefix}_downloading_$safeKey'),
            progress: progress,
            tooltip: status,
            caption: task.stage == null
                ? null
                : interconnectDownloadStageLabel(task.stage!),
          ),
          meta: _ShelfMetaSpec(
            status: status,
            icon: FushiIcons.cloudDownload,
            progress: progress,
          ),
        );
      case InterconnectDownloadStatus.failed:
        final String? error = task!.error;
        return _RemoteCardTaskView(
          meta: _ShelfMetaSpec(
            key: ValueKey<String>('${keyPrefix}_download_failed_$safeKey'),
            status: t.shelf_card_meta_download_failed,
            icon: Icons.error_outline,
            tone: ShelfMetaTone.error,
            tooltip: error == null || error.isEmpty
                ? t.remote_book_download_failed
                : '${t.remote_book_download_failed}: $error',
          ),
        );
      case InterconnectDownloadStatus.paused:
      case InterconnectDownloadStatus.completed:
      case null:
        // 远端 / 未下载（原封面左下 ☁ 角标 + 左上类型角标 + 右上下载按钮）。
        return _RemoteCardTaskView(
          meta: _ShelfMetaSpec(
            key: ValueKey<String>('${keyPrefix}_cloud_badge_$safeKey'),
            // 「远端 · 未下载」：没有封面角标后，远端身份只靠这一行认出来
            // （用户 2026-10-25 追问「怎么知道是远端的」）。
            status: withKind(
              '${t.home_remote_source} · ${t.shelf_card_meta_not_downloaded}',
            ),
            icon: FushiIcons.cloud,
            tooltip: t.remote_book_download,
          ),
        );
    }
  }

  /// 长按 / 桌面右键远端书卡：弹出与本地书卡一致的封面背景动作面板
  /// （[MediaItemDialogFrame] 复用，不重写），列出可对该远端书执行的动作。
  ///
  /// 动作：
  /// * 「下载」→ 复用 [_downloadRemoteBook]（与短按、封面下载按钮同一入口，
  ///   内部已对重复下载去重）。
  /// * 「信息」→ 弹基本元数据（书名 + 是否含有声书）。
  /// * 「仅从本机移除」→ 恒显示：只把这张占位卡从本机书架隐藏（按来源 + 远端身份
  ///   记进 [PreferencesRepository.hiddenRemoteBooks]），对端 / 云盘那份不动。
  /// * 「同时从远端删除」→ 仅当 host 允许 client 删除时显示。判据 = 当前远端来源是
  ///   [InterconnectSyncBackend]（已配对互联 host）：host 对任一鉴权通过的已配对
  ///   peer 开放 `DELETE /api/library/books/<id>`，没有按 peer 的只读权限；云盘
  ///   备份来源（[CloudRemoteBookClient]）同样提供：删书文件夹 + 发布云删除墓碑。
  ///   二次确认写明是哪台 host 上的哪本书（反馈 nvlhtczbro）。只在对端此刻在线、
  ///   可达时可点：菜单打开即重探 host（[RemoteDeleteAvailabilityBuilder]），探测中 /
  ///   离线 / 配对被拒时禁用并写明原因（反馈 R8duEiqRuy，所有者 2026-10-31 拍板）。
  ///   host 删除后自己记同步删除墓碑（`sync_deletion_tombstones`），其它已下载这本书
  ///   的 peer 经 `/api/tombstones` 收到删除——不是只删 host 上的文件。
  ///
  /// [removeFromCollection] 非空 = 合集详情页成员语境，菜单补「移出合集」
  /// （BUG-2969：合集内外同一个菜单，见 [_showCollectionMemberMenu]）。
  void _showRemoteBookDialog(
    RemoteBookInfo book, {
    VoidCallback? removeFromCollection,
  }) {
    final _RemoteBookState? state = _lastRemoteState;
    if (state == null ||
        !state.bookSources.containsKey(book.downloadId) ||
        ref.read(_shelfDeletesProvider).hidesBook(state, book)) {
      return;
    }
    final RemoteBookClient? client = _remoteBookOwnerOf(book);
    final InterconnectSyncBackend? hostDeleter = interconnectHostOf(client);
    // 云盘备份来源也能从远端删（反馈 R8duEiqRuy 那本书来自云盘，所有者 2026-10-31
    // 追加）：六种云盘后端都支持递归删书文件夹，删除走云墓碑（见
    // [CloudRemoteBookClient.deleteRemoteBook]）。
    final CloudRemoteBookClient? cloudDeleter = client is CloudRemoteBookClient
        ? client
        : null;
    final Future<RemoteSourceReachability> Function()? probe =
        hostDeleter?.probeHostReachability ??
        cloudDeleter?.probeRemoteReachability;
    showMediaItemActions<void>(
      context: context,
      builder: (BuildContext dialogContext) => RemoteDeleteAvailabilityBuilder(
        probe: probe,
        kind: client?.remoteSourceKind ?? RemoteBookSourceKind.interconnect,
        builder: (BuildContext _, String? deleteDisabledReason) =>
            MediaItemDialogFrame(
              coverMaterial: ShelfCoverMaterial.glossyBook,
              cover: _buildRemoteBookCover(book),
              coverBackdrop: _remoteBookCoverBackdrop(book),
              title: book.displayName,
              showLaunchAction: false,
              listActions: _removeFromCollectionActions(
                dialogContext,
                removeFromCollection,
              ),
              quickActions: <DialogQuickAction>[
                DialogQuickAction(
                  label: t.remote_book_download,
                  icon: Icons.download_outlined,
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    _downloadRemoteBook(book);
                  },
                ),
                // 「信息」弹窗目前只有一条附加元数据（是否含有声书）；无附加信息时弹出
                // 即空壳，隐藏入口（巡检 PR-3 最小改法——待远端元数据丰富后再放开）。
                if (book.hasAudiobook)
                  DialogQuickAction(
                    label: t.remote_book_info,
                    icon: Icons.info_outline,
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      _showRemoteBookInfo(book);
                    },
                  ),
              ],
              dangerActions: <DialogDangerAction>[
                if (client != null)
                  DialogDangerAction(
                    label: t.remote_book_hide_local,
                    icon: FushiIcons.visibilityOff,
                    muted: true,
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      _hideRemoteBookLocally(book, client);
                    },
                  ),
                if (probe != null)
                  DialogDangerAction(
                    label: t.remote_book_delete_everywhere,
                    disabledReason: deleteDisabledReason,
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      if (hostDeleter != null) {
                        _confirmDeleteRemoteBook(book, hostDeleter, state);
                      } else {
                        _confirmDeleteCloudRemoteBook(
                          book,
                          cloudDeleter!,
                          state,
                        );
                      }
                    },
                  ),
              ],
            ),
      ),
    );
  }

  /// 「仅从本机移除」：把远端书记进本机隐藏清单并立刻从网格摘掉，对端不发任何请求。
  /// 给一条带「撤销」的提示，误点能当场找回。
  Future<void> _hideRemoteBookLocally(
    RemoteBookInfo book,
    RemoteBookClient client,
  ) async {
    final PreferencesRepository prefs = appModelNoUpdate.prefsRepo;
    final InterconnectSyncBackend? liveHost = interconnectHostOf(client);
    final ({String? identity, String label})? host = liveHost != null
        ? await _describeInterconnectHost(liveHost)
        : null;
    // 写偏好即可：书架订阅了偏好变更（[_onPrefsChangedForRemoteGate]），隐藏清单
    // 一变就重取远端列表——找回列表里「恢复」也走同一条路。互联来源按 host 记账，
    // [PreferencesRepository.hideRemoteBook] 在库事务里规范化 host 键再记；这台 host
    // 刚被忘记就不记（书也不会再出现在书架上）。
    final HiddenRemoteBook? hidden = await prefs.hideRemoteBook(
      sourceId: client.remoteLibrarySourceId,
      book: book,
      sourceLabel: host?.label,
      hostKey: host?.identity,
    );
    if (hidden == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(t.remote_book_hidden_message),
        action: SnackBarAction(
          label: t.undo,
          // 按条目删（removeHiddenRemoteBooks 在库事务里规范化 host 键再比对）：提示
          // 显示期间配对写口可能已把这台 host 的键并走。
          onPressed: () =>
              prefs.removeHiddenRemoteBooks(<HiddenRemoteBook>[hidden]),
        ),
      ),
    );
  }

  /// 当前互联对端的身份与展示名（[describeInterconnectHost]）：「彻底删除」二次确认
  /// 点名用展示名，「仅从本机移除」按身份记。
  Future<({String? identity, String label})> _describeInterconnectHost(
    InterconnectSyncBackend backend,
  ) async {
    HostIdentityBook<FushiClientUrl> book = HostIdentityBook<FushiClientUrl>(
      const <FushiClientUrl>[],
    );
    try {
      book = await SyncRepository(appModel.database).getHostIdentityBook();
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.interconnectHostLabel',
        e,
        stack,
      );
    }
    return describeInterconnectHost(book, backend);
  }

  /// 合集详情页成员语境下菜单末尾的「移出合集」（本地书卡 / SRT 卡 / 远端占位卡
  /// 同一条，BUG-2969）；[removeFromCollection] 为 null（书架语境）返回空表。
  List<DialogListAction> _removeFromCollectionActions(
    BuildContext dialogContext,
    VoidCallback? removeFromCollection,
  ) {
    if (removeFromCollection == null) return const <DialogListAction>[];
    return <DialogListAction>[
      DialogListAction(
        label: t.collection_remove_member,
        icon: Icons.remove_circle_outline,
        onPressed: () {
          Navigator.pop(dialogContext);
          removeFromCollection();
        },
      ),
    ];
  }

  /// 展示远端书的基本元数据（书名 + 是否含有声书）。纯信息弹窗。
  void _showRemoteBookInfo(RemoteBookInfo book) {
    showAppDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        title: Text(book.displayName),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (book.hasAudiobook) Text(t.remote_book_info_has_audiobook),
          ],
        ),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(t.dialog_close),
          ),
        ],
      ),
    );
  }

  /// 删除互联后端上的远端书（含其有声书），删完强制刷新远端列表。仅互联后端可达
  /// （[InterconnectSyncBackend.deleteRemoteBook] / [deleteRemoteAudiobook]）。
  ///
  /// 身份键统一用 [RemoteBookInfo.downloadId]（= `bookKey ?? title`），与下载 / 有声书
  /// 删除同键（BUG-414 定下的纪律）。host 端 `_findBookByTitleOrKey` 两种键都能命中，
  /// 故对老 host 也安全；此前这里单独传 `book.title` 属遗漏。
  Future<void> _confirmDeleteRemoteBook(
    RemoteBookInfo book,
    InterconnectSyncBackend backend,
    _RemoteBookState state,
  ) async {
    final _ShelfDeleteKey key = state.bookKey(book);
    final _ShelfDeletes deletes = ref.read(_shelfDeletesProvider);
    if (deletes.hidden(key, state.revision)) return;
    // 确认文案是给人看的 → 显示名（BUG-1488）；下面的删除仍走 downloadId 身份键。
    // 写明是哪台 host 上的哪本书（反馈 nvlhtczbro）。
    final String host = (await _describeInterconnectHost(backend)).label;
    if (!mounted) return;
    final bool? confirmed = await _confirmRemoteDelete(
      book.displayName,
      message: t.remote_book_delete_everywhere_confirm(
        name: book.displayName,
        host: host,
      ),
      confirmLabel: t.remote_book_delete_everywhere,
    );
    if (confirmed != true || !mounted || !deletes.begin(key, state.revision)) {
      return;
    }
    // BUG-1565：删除是**两次**远端调用（书 + 有声书），必须分别记账。旧实现只有
    // 一个 failed 布尔：书删成功、有声书删失败时，它弹「无法在对端设备上删除」并
    // 直接 return 不刷新 —— 两句都是假的。书其实已经从 host 消失了，列表不刷新就
    // 留一张点了必 404 的幽灵卡，提示语还告诉用户「没删掉」，与实情正好相反。
    bool bookDeleted = false;
    bool audiobookFailed = false;
    try {
      await backend.deleteRemoteBook(book.downloadId);
      bookDeleted = true;
      if (book.hasAudiobook) {
        await backend.deleteRemoteAudiobook(book.downloadId);
      }
    } catch (e, stack) {
      audiobookFailed = bookDeleted;
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.deleteRemoteBook',
        e,
        stack,
      );
    } finally {
      deletes.finish(key, deleted: bookDeleted);
    }
    if (!mounted) return;
    // 书删掉了就必须刷新（哪怕有声书没删掉），否则幽灵卡留在原地。
    if (bookDeleted) _forceRefreshRemoteBooks();
    if (!bookDeleted) {
      // 书本身没删掉：书还在原处，提示与实情一致。
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_delete_failed)));
      return;
    }
    if (audiobookFailed) {
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_delete_audiobook_partial)),
      );
    }
  }

  /// 从云盘备份删除远端书（[CloudRemoteBookClient.deleteRemoteBook]：先发布删除墓碑、
  /// 再删书文件夹），删完强制刷新远端列表。二次确认写明是哪个云盘上的哪本书，以及
  /// 其它设备下次同步会确认是否一并删除。失败如实提示，不假装删成功。
  Future<void> _confirmDeleteCloudRemoteBook(
    RemoteBookInfo book,
    CloudRemoteBookClient client,
    _RemoteBookState state,
  ) async {
    final _ShelfDeleteKey key = state.bookKey(book);
    final _ShelfDeletes deletes = ref.read(_shelfDeletesProvider);
    if (deletes.hidden(key, state.revision)) return;
    final bool? confirmed = await _confirmRemoteDelete(
      book.displayName,
      message: t.remote_book_delete_cloud_confirm(
        name: book.displayName,
        backend: syncBackendLabel(client.backendType),
      ),
      confirmLabel: t.remote_book_delete_everywhere,
    );
    if (confirmed != true || !mounted || !deletes.begin(key, state.revision)) {
      return;
    }
    bool failed = false;
    try {
      await client.deleteRemoteBook(book);
    } catch (e, stack) {
      failed = true;
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.deleteCloudRemoteBook',
        e,
        stack,
      );
    } finally {
      deletes.finish(key, deleted: !failed);
    }
    if (!mounted) return;
    if (failed) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_delete_failed)));
      return;
    }
    _forceRefreshRemoteBooks();
  }

  /// 所有远端来源只决定图源，卡片与长按菜单共用，布局不按后端分叉。
  ImageProvider? _remoteBookNetworkCover(RemoteBookInfo book) {
    final RemoteBookClient? client = _remoteBookOwnerOf(book);
    if (client is CloudRemoteBookClient) {
      final CloudBookCover? cover = client.coverFor(book);
      if (cover == null) return null;
      return ResizeImage(
        RemoteCoverImage(cover.key, cover, cacheKey: cover.key),
        width: 480,
        allowUpscaling: false,
      );
    }
    // TODO-1235：互联仍走钉扎客户端，按来源和书名缓存。
    final String? coverUrl = book.coverUrl;
    final RemoteCoverFetcher? fetcher = remoteCoverFetcherFor(client);
    if (coverUrl == null || coverUrl.isEmpty || fetcher == null) return null;
    return RemoteCoverImage(coverUrl, fetcher, cacheKey: book.title);
  }

  ImageProvider? _remoteBookCoverBackdrop(RemoteBookInfo book) {
    return presentCoverImage(book.coverPath) ?? _remoteBookNetworkCover(book);
  }

  Widget _buildRemoteBookCover(RemoteBookInfo book) {
    final String safeKey = _safeRemoteBookKey(book.title);
    final ImageProvider? local = presentCoverImage(book.coverPath);
    if (local != null) {
      return FadeInImage(
        key: ValueKey<String>('remote_book_cover_$safeKey'),
        imageErrorBuilder: (_, __, ___) =>
            _coverPlaceholderIcon(Icons.menu_book_outlined),
        placeholder: MemoryImage(kTransparentImage),
        // BUG-959: 降采样解码，已下载书封面同样避免整帧撑爆 ImageCache。
        image: local,
        fit: _bookCardCoverFit,
      );
    }
    final ImageProvider? image = _remoteBookNetworkCover(book);
    if (image != null) {
      return Image(
        image: image,
        key: ValueKey<String>('remote_book_cover_$safeKey'),
        fit: _bookCardCoverFit,
        errorBuilder: (_, __, ___) =>
            _coverPlaceholderIcon(Icons.menu_book_outlined),
      );
    }
    return _coverPlaceholderIcon(Icons.menu_book_outlined);
  }

  /// 下载远端书。任务本体挂在 app 级 [InterconnectDownloadManager]（BUG-1561
  /// 视频侧范式的书侧补齐）：下载/导入全程与本页生命周期无关，切 tab / 退页后
  /// 照样推进到底；失败态存在管理器里，由占位卡副行上的「下载失败」
  /// （[_remoteBookTaskBadge]）恒定可见，不再只靠会被 `!mounted` 吃掉的 SnackBar。
  Future<void> _downloadRemoteBook(RemoteBookInfo book) async {
    final RemoteBookClient? client = _remoteBookOwnerOf(book);
    // #3: 服务不可达 / 未鉴权时给明确提示，不再静默 return（用户点了像没反应）。
    if (client == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    // BUG-2474：对端的在线漫画没有可搬的整卷包——「下载」= 以互联运行时加入本机
    // 漫画书架，之后章节走既有的在线章下载链（先下载再读）从对端逐章拉。
    if (book.hasMangaChapters) {
      await _adoptRemoteChapteredManga(book, client);
      return;
    }
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    // 同一本书已在下载中：忽略重复点击（卡片 tap/长按/按钮都指向这里；管理器
    // 自身也对同键 running 任务去重）。
    if (manager.isRunning(
      InterconnectDownloadManager.bookTaskId(book.downloadId),
    )) {
      return;
    }
    final File dest = await _remoteBookDestination(book);
    try {
      await manager.startBookDownload(
        downloadId: book.downloadId,
        title: book.displayName,
        dest: dest,
        stages: _remoteBookDownloadStages(book, client),
        run: (File target, {void Function(double progress)? onProgress}) =>
            _runRemoteBookDownload(
              book,
              client,
              target,
              manager: manager,
              onProgress: onProgress,
            ),
      );
    } on _RemoteAudiobookException catch (e, stack) {
      // EPUB 已成功入库，只是有声书没拉到：给专用可见提示（不静默吞），并照常
      // 刷新书架（EPUB 行已在）。不再走下方成功路径弹「下载成功」。
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.downloadRemoteAudiobook',
        e.cause,
        stack,
      );
      if (!mounted) return;
      ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
      _refreshSrtBooks();
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_book_audiobook_download_failed)),
      );
      return;
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.downloadRemoteBook',
        e,
        stack,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_book_download_failed)),
      );
      return;
    }
    if (!mounted) return;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _refreshSrtBooks();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_downloaded)));
  }

  /// 把对端的章节式在线漫画收进本机漫画书架（BUG-2474）。
  ///
  /// 走 `OnlineSourcesHost.onlineMangaLibraryService(interconnect)` 这条唯一分派点：入库后它
  /// 就是一条普通的在线书架条目，作品页 / 章节下载 / 阅读器对它零特判。加入前先经
  /// adapter 刷新一次拿对端已下载的章表（清单条目本身不带章），失败则不建行——空章
  /// 条目对用户毫无意义，且作品页会再刷新一次，重复建行只会留下一张空卡。
  ///
  /// 只有互联对端能端章节（云盘后端的清单不会带 hasMangaChapters），非互联 client
  /// 走不可达提示而不是静默。
  Future<void> _adoptRemoteChapteredManga(
    RemoteBookInfo book,
    RemoteBookClient client,
  ) async {
    if (interconnectHostOf(client) == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    final OnlineMangaLibraryService service = appModel.onlineSourcesHost
        .onlineMangaLibraryService(OnlineMangaRuntimeKind.interconnect);
    final OnlineMangaLibraryEntry seed = InterconnectMangaCatalog.entryFor(
      book,
    );
    try {
      final OnlineMangaRefreshResult refreshed = await service.adapter.refresh(
        seed,
      );
      await service.add(
        OnlineMangaLibraryEntry(
          runtime: seed.runtime,
          extensionPackage: seed.extensionPackage,
          sourceId: seed.sourceId,
          series: refreshed.series,
          chapters: refreshed.chapters,
        ),
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.adoptRemoteChapteredManga',
        e,
        stack,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_book_download_failed)),
      );
      return;
    }
    if (!mounted) return;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    // 远端去重（notAdopted）只在 _loadRemoteBooks 里算：不重载一次，占位卡会与刚
    // 落地的本地卡并排到切 tab 为止（正是上面注释说要避免的）。TTL 内不打网络。
    _refreshRemoteBooks();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.remote_manga_added_to_shelf)));
  }

  /// 远端书下载任务本体（在 [InterconnectDownloadManager] 的任务里跑，**不得
  /// 依赖本页存活**）：拉 EPUB/漫画包 → 导入落库 → 回填阅读模式/标签/显示名/
  /// 进度 → 按需接有声书包。DB 写入经 [appModel]（dispose 后回落缓存实例，见
  /// base_page.dart），与页面生命周期无关。阶段 / 进度 / 落地的本地书键都直报
  /// [manager]（null 只出现在测试直调），书架页从任务上读，不另存页面态。
  Future<void> _runRemoteBookDownload(
    RemoteBookInfo book,
    RemoteBookClient client,
    File dest, {
    InterconnectDownloadManager? manager,
    void Function(double progress)? onProgress,
  }) async {
    final String taskId = InterconnectDownloadManager.bookTaskId(
      book.downloadId,
    );
    // 每个阶段的进度各自 0..1（阶段名由任务的 stage 说明，见
    // [InterconnectDownloadStage]）——不再把正文 / 有声书硬折成前后两半。
    await client.getRemoteBook(book.downloadId, dest, onProgress: onProgress);
    manager?.reportStage(taskId, InterconnectDownloadStage.importing);
    // 后续有声书失败可重试，已经落地的 EPUB/漫画必须复用实际行。
    final CollectionBookIdentityIndex identities =
        await CollectionBookIdentityIndex.load(appModel.database);
    final String? existingUid = identities.uidByKey[book.downloadId];
    final EpubBookRow? existingBook = existingUid == null
        ? null
        : await appModel.database.getEpubBookByUid(existingUid);
    final bool hasExistingContent =
        existingBook != null &&
        switch (BookFormat.parseOrEpub(existingBook.format)) {
          BookFormat.manga => hasExportableMangaContent(
            rootRegistry.localPathOrEmpty(existingBook.extractDir),
          ),
          BookFormat.pdf => hasExportablePdfContent(existingBook),
          BookFormat.epub =>
            resolveExtractedEpubRoot(
                  rootRegistry.localPathOrEmpty(existingBook.extractDir),
                ) !=
                null,
        };
    final String? localBookKey =
        (hasExistingContent ? existingBook.bookKey : null) ??
        await _importRemoteBookFile(dest, title: book.title);
    // BUG-3452：刚从对端落地的书沿用它在对端的入库时刻。书架「最近阅读」对没有
    // 阅读记录的书回落到入库时刻、「导入时间」直接按它排；不改的话入库时刻 = 下载
    // 那一刻，对端没读过的书一下完就顶到最前，和下载前占位卡的位置（同样按 host
    // 的入库时刻排）对不上。只动这次新导入的行：已在本机的书（有声书补拉重试）
    // 是用户自己的入库记录，不改；旧 host 不带该字段时保持本机时刻。
    // 只改 importedAt（原始入库时刻）：本机开始拥有的时刻 localAddedAt 由
    // insertEpubBook 记成落地那一刻、这里不动——删除墓碑仲裁与首页「最近添加」
    // 读的是它（v118）。
    final int? hostImportedAt = book.importedAt;
    if (!hasExistingContent &&
        localBookKey != null &&
        hostImportedAt != null &&
        hostImportedAt > 0) {
      final FushiDatabase db = appModel.database;
      await (db.update(db.epubBooks)
            ..where(($EpubBooksTable t) => t.bookKey.equals(localBookKey)))
          .write(EpubBooksCompanion(importedAt: Value<int>(hostImportedAt)));
    }
    if (localBookKey != null) {
      final EpubBookRow? localBook = await appModel.database.getEpubBook(
        localBookKey,
      );
      if (localBook != null) {
        await RemoteCollectionAdoptionService(
          appModel.database,
        ).adoptBook(book, localBook: localBook);
      }
      // 先把「本地卡接手这条任务的进度」登记到任务上，再让占位卡让位：本地卡
      // 一出现就带着任务遮罩，中间没有一帧「普通书」。
      manager?.reportLanded(taskId, localBookKey);
      // 本机身份（入库行 + 别名 + 合集归属）此刻已齐：占位卡让位，不等整个
      // 任务（进度回填、有声书包）跑完。
      _onRemoteBookLanded(book.downloadId);
    }
    // 漫画：把 host 端按本阅读模式作为初始值落地（互联完整支持批次；一次性，
    // 之后两端各自记忆）。best-effort，不阻塞下载主流程。
    if (localBookKey != null &&
        book.format == BookFormat.manga.dbValue &&
        book.mangaReadingMode != null) {
      try {
        final FushiDatabase db = appModel.database;
        await (db.update(
          db.epubBooks,
        )..where(($EpubBooksTable t) => t.bookKey.equals(localBookKey))).write(
          EpubBooksCompanion(
            mangaReadingMode: Value<String?>(book.mangaReadingMode),
          ),
        );
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderFushiHistoryPage.adoptRemoteMangaReadingMode',
          e,
          stack,
        );
      }
    }
    if (localBookKey != null &&
        book.format == BookFormat.manga.dbValue &&
        (book.hasMangaReaderOverrides || book.mangaReaderOverrideDeleted) &&
        book.mangaReaderOverrideUpdatedAt >= 0) {
      try {
        final EpubBookRow? localBook = await appModel.database.getEpubBook(
          localBookKey,
        );
        if (localBook != null && localBook.uid.isNotEmpty) {
          await appModel.database.mergeMangaReaderOverride(
            localBook.uid,
            overridesJson: book.mangaReaderOverridesJson,
            updatedAt: book.mangaReaderOverrideUpdatedAt,
            deleted: book.mangaReaderOverrideDeleted,
          );
        }
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderFushiHistoryPage.adoptRemoteMangaReaderOverride',
          e,
          stack,
        );
      }
    }
    // v83：旧「远端书下载后 bookKey 漂移改键迁移」（TODO-616 §0🔴2）已删——
    // epub 域 entryKey 换稳定 uid 后导入时刻定死；且该路径删除前已恒 no-op
    //（能建 downloadId 行的写入方早随 shelf_reorder_page 消亡）。
    // tags 稳健档：LWW 合并 host 传来的标签时钟 + 移除墓碑（删除/改名跨端传播、
    // 防复活）。host 带 tagsAddedAt/tagTombstones（v2）→ mergeRemoteBookTags；旧 host
    // 只有 tags 名单 → 合成 addedAt=1 退化为「只增 + 尊重本地移除墓碑」（向后兼容）。
    // localBookKey 为 null（注入测试 importer 不返 key）即跳过。
    if (localBookKey != null &&
        (book.tagsAddedAt.isNotEmpty ||
            book.tagTombstones.isNotEmpty ||
            book.tags.isNotEmpty)) {
      final Map<String, int> remoteAddedAt = book.tagsAddedAt.isNotEmpty
          ? book.tagsAddedAt
          : <String, int>{
              for (final String name in book.tags)
                if (name.isNotEmpty) name: 1,
            };
      await appModel.database.mergeRemoteBookTags(
        localBookKey,
        remoteAddedAt: remoteAddedAt,
        remoteTombstones: book.tagTombstones,
      );
    }
    // BUG-1488：把 host 上的自定义书名一并落成本地 override，否则下载后的本地卡
    // 又变回原始书名（本地书的显示名只认 override 偏好，raw title 来自 EPUB 元
    // 数据）。放在标签之后、进度之前，与它们同样独立吞错。
    await _adoptRemoteBookDisplayTitle(book, localBookKey);
    // BUG-813：把该书在 host 端的阅读进度 + 有声书播放断点一并拉回本地，手动下载
    // 远端书时不再丢「阅读记录」（放在有声书下载之前、独立吞错，保证进度回填不被
    // 有声书失败连带跳过）。
    await _downloadRemoteBookProgress(book, client, localBookKey);
    // BUG-3452：刚写进的对端阅读时刻要进「最近阅读」排序。最后阅读时间 provider
    // 平时只在关书时失效，不失效的话这本书查不到阅读记录、回落到入库时刻。
    if (mounted) ref.invalidate(bookLastReadAtProvider);
    // EPUB 导入成功后才接有声书；EPUB 失败已在上面 throw，不会走到这里。
    // 失败包成 [_RemoteAudiobookException] 上抛：任务在管理器里落 failed 账，
    // [_downloadRemoteBook] 的 catch 再按「EPUB 已入库」给专用提示。
    manager?.reportStage(taskId, InterconnectDownloadStage.audiobook);
    await _downloadRemoteAudiobook(
      book,
      client,
      localBookKey,
      onProgress: onProgress,
      onBytes: manager == null
          ? null
          : (int received, int? total) =>
                manager.reportBytes(taskId, received, total),
    );
  }

  /// 远端书下载任务会经过的阶段：正文 → 导入；对端有配套有声书、且来源能端
  /// 有声书（互联后端，或测试注入的有声书钩子——与 [_downloadRemoteAudiobook]
  /// 的门同一判据）时再加有声书阶段。不在表里的阶段 [InterconnectDownloadManager
  /// .reportStage] 不认，所以没有有声书的书不会出现空的有声书阶段。
  List<InterconnectDownloadStage> _remoteBookDownloadStages(
    RemoteBookInfo book,
    RemoteBookClient client,
  ) {
    final bool audiobook =
        book.hasAudiobook &&
        (interconnectHostOf(client) != null ||
            _pageWidget.remoteAudiobookFetcher != null ||
            _pageWidget.remoteAudiobookImporter != null);
    return <InterconnectDownloadStage>[
      InterconnectDownloadStage.content,
      InterconnectDownloadStage.importing,
      if (audiobook) InterconnectDownloadStage.audiobook,
    ];
  }

  /// 对端书在本机落地（入库 + 别名 / 合集归属已写完）后的书架收尾（BUG-3452）。
  ///
  /// 占位卡的去重与合集折叠此前只在整个下载任务结束后才重算（[_downloadRemoteBook]
  /// 尾部的刷新），而本地卡在入库那一刻就经书集合流冒出来：中间这段（拉进度、下
  /// 有声书包，后者可以很久）里旧占位卡还在——合集归属已提升到本地 uid 后它掉出
  /// 合集、以「未下载」散卡挂在合集外，合集里本地卡与占位卡并存时册数翻倍。
  ///
  /// 这里立刻：① 把它记进 [_landedRemoteDownloadIds]，渲染时不再画它的占位卡；
  /// ② 重载折叠映射（新书的 uid / 入库时刻 / 合集归属）与远端清单（TTL 内不联网，
  /// 只按本地现状重新去重）。那一轮远端清单回来后去重已是权威结果，记号随即摘掉
  /// ——本地书之后被删，占位卡照常回来。任务在 app 级管理器里跑、页面可能已卸载：
  /// 未挂载时什么都不做（重建的页面实例首帧就会按 DB 现状重新取数）。
  void _onRemoteBookLanded(String downloadId) {
    if (!mounted) return;
    // 交接顺序：先重载折叠映射（新书的 uid / 入库时刻 / 合集归属），**映射到位
    // 之后**才在同一帧里藏占位卡、放出本地卡——此前两步同时发生，本地卡先以
    // 「入库时刻 0、不在合集」的散卡出现在别处，映射回来再跳回原位。等映射期间
    // 本地卡被折叠规则挡着（[_foldShelfUnits]），占位卡带着同一条任务的进度顶着。
    final Future<void> maps = _loadShelfMaps();
    // 块体而非箭头：setState 的回调不得返回 Future（赋值表达式的值就是 Future）。
    _rebuild(() {
      _shelfMapsFuture = maps;
    });
    unawaited(
      maps.then((_) {
        if (!mounted) return;
        _landedRemoteDownloadIds.add(downloadId);
        final Future<_RemoteBookState?> reload = _loadRemoteBooks();
        // 先于 FutureBuilder 的订阅注册：同一轮完成回调里先摘记号、再按新清单重建。
        unawaited(
          reload.then((_) => _landedRemoteDownloadIds.remove(downloadId)),
        );
        _rebuild(() {
          _remoteBooksFuture = reload;
        });
      }),
    );
  }

  /// EPUB 导入成功后，把 host 端用户改过的书名落成本地 override（BUG-1488）。
  ///
  /// 本地书的显示名唯一来源是 `override_title://` 偏好；下载落库的 raw title 来自
  /// EPUB 元数据（还可能因同名冲突加了 `(2)` 后缀），所以不落 override 的话，母
  /// 设备改的名字在子设备上永远看不到。
  ///
  /// 裁决走 last-write-wins（BUG-1502）：host 的改名戳（`displayTitleAt`）严格晚于
  /// 本机这行的戳才覆盖，平局保留本机，本机没有 override 则无条件采纳。所以 host
  /// 的**第二次**改名也能落到「本机也改过名」的这台设备上，而旧 host（不带时刻 →
  /// 0）退化成原来的 insert-if-absent，绝不覆盖本机用户刚改的名字。
  /// host 没改过名（[RemoteBookInfo.displayTitle] 为 null）时是纯 no-op。
  Future<void> _adoptRemoteBookDisplayTitle(
    RemoteBookInfo book,
    String? localBookKey,
  ) async {
    final String? remoteTitle = book.displayTitle;
    if (localBookKey == null || remoteTitle == null || remoteTitle.isEmpty) {
      return;
    }
    try {
      final ReaderFushiSource source = ReaderFushiSource.instance;
      await source.adoptOverrideTitleIfNewer(
        item: source.overrideTitleMediaItemForBookKey(localBookKey),
        title: remoteTitle,
        updatedAt: book.displayTitleAt,
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.adoptRemoteBookDisplayTitle',
        e,
        stack,
      );
    }
  }

  /// EPUB 导入成功后，把该书在 host 端的**阅读进度**（reader_positions）与**有声书
  /// 播放断点**（prefs）拉回本地（BUG-813）。此前进度双向同步只在整库「立即同步」
  /// sweep 里对**已在本地**的书跑（[SyncOrchestrator._syncBookProgressLive] /
  /// `_syncAudiobookPositionLive`），手动下载动作本身零回填 → 下到的书「没有阅读记录」。
  ///
  /// 契约与 sweep 同源：用 host 端真实 key [RemoteBookInfo.downloadId] 拉取，写本地用
  /// 刚导入的 [localBookKey]（标题派生 key 可能漂移，BUG-414）。live progress API 仅
  /// 存在于互联后端；云盘后端跳过（真实能力边界）。新下载的书本地无既有进度，host
  /// 侧有记录（updatedAtMs>0）即直接落库。书进度与有声书断点各自 try/catch 吞错，
  /// 绝不阻断主下载。
  Future<void> _downloadRemoteBookProgress(
    RemoteBookInfo book,
    RemoteBookClient client,
    String? localBookKey,
  ) async {
    if (localBookKey == null) return;

    // 书阅读进度 → 本地书级进度（新书本地无记录，host 有记录即落）。
    // `remoteBookProgress` 是 [RemoteBookClient] 接口方法（互联 + 云盘后端都实现），
    // 故不按后端类型门控——两种远端来源下载都能带回阅读进度。
    try {
      final RemoteBookProgress remote = await client.remoteBookProgress(
        book.downloadId,
      );
      // v82：子表键 = 书 uid。刚导入的书必有行，反查不到（异常路径）直接跳过。
      final String? localUid = await appModel.database.resolveEpubBookUid(
        localBookKey,
      );
      // 书级进度经书级进度仓落（BUG-5655；存放处按形态由数据层分派：文字书一行、单卷漫画
      // 那一章的状态）；章节式漫画没有书级进度。一次性回填，没有基线可比：host 的进度
      // 严格新于本地（或本地没有）才落。
      if (remote.updatedAtMs > 0 && localUid != null) {
        final FushiDatabase db = appModel.database;
        if ((await db.bookProgressShapeOf(localUid)).hasBookLevel) {
          await ReaderProgressStore(db).commit(
            AdoptedProgressWrite(
              bookUid: localUid,
              sectionIndex: remote.sectionIndex,
              normCharOffset: remote.normCharOffset,
              charAnchor: remote.charOffset >= 0
                  ? ReaderCharAnchor.exact(remote.charOffset)
                  : ReaderCharAnchor.none,
              sourceStamp: remote.updatedAtMs,
              guard: const SourceNewer(),
            ),
          );
        }
      }
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.downloadRemoteBookProgress',
        e,
        stack,
      );
    }

    // 有声书播放断点 → prefs（与 resume/播放写键空间同源，见 sync sweep）。
    // `remoteAudiobookPosition` 仅互联后端具备（live API），故此段按类型门控。
    final InterconnectSyncBackend? liveHost = book.hasAudiobook
        ? interconnectHostOf(client)
        : null;
    if (liveHost != null) {
      await backfillRemoteAudiobookPosition(
        client: liveHost,
        database: appModel.database,
        remoteKey: book.downloadId,
        localKey: localBookKey,
        logSource: 'ReaderFushiHistoryPage.downloadRemoteAudiobookPosition',
      );
    }
  }

  /// EPUB 导入成功后，按需补下该书的有声书包（750a 手动下载补音频）。
  ///
  /// 仅当远端书带有声书（[RemoteBookInfo.hasAudiobook]）才动作；下载经
  /// [fetchRemoteAudiobook]（live API 仅存在于互联后端，
  /// 云盘后端 [CloudRemoteBookClient] 无此能力，按类型分支跳过——这是真实能力
  /// 边界，非掩盖性特例）。解包经 [SyncAssetPackageService.importAudioDatabasePackage]，
  /// 用刚导入的本地 EPUB 的 [localBookKey] 作 `bookKeyOverride` 把音频绑定到本地书。
  ///
  /// 下载用的远端 bookKey = [RemoteBookInfo.downloadId]（= host 传来的真实
  /// `bookKey ?? title`），与 EPUB 下载（getRemoteBook(book.downloadId)）同源，
  /// 即 host 端 `Audiobooks.bookKey`（= host EPUB 的 bookKey）。不要再按书名
  /// 重算 ttu 文件名——书名重名加后缀或迁移时会算出 host 不存在的 key 致 404
  /// （BUG-414 回归根因）。
  ///
  /// 失败处理：有声书下载/导入失败抛出 [_RemoteAudiobookException]，由调用方
  /// 转成可见错误提示（不静默吞）；EPUB 已成功入库，故不回滚 EPUB。
  Future<void> _downloadRemoteAudiobook(
    RemoteBookInfo book,
    RemoteBookClient client,
    String? localBookKey, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    bool fresh = false,
    bool reuseLocal = true,
  }) async {
    if (!book.hasAudiobook) return;
    // 注入式测试钩子：绕过 backend 类型门，直接驱动下载/导入接线（与
    // [_pageWidget.remoteBookImporter] 同模式，让接线在 widget 测试可落地）。
    final Future<File> Function(String remoteBookKey)? injectedFetch =
        _pageWidget.remoteAudiobookFetcher;
    final Future<void> Function(File package, String? bookKeyOverride)?
    injectedImport = _pageWidget.remoteAudiobookImporter;

    // 生产路径：有声书 live API 仅存在于互联后端。云盘后端无此能力，按类型分支
    // 跳过（真实能力边界）。注入钩子缺省时才据此门控。
    if (injectedFetch == null &&
        injectedImport == null &&
        interconnectHostOf(client) == null) {
      return;
    }

    // host 传来的真实 bookKey（= `book.bookKey ?? book.title`），与 EPUB 下载
    // (:getRemoteBook(book.downloadId)) 同源。书名重名/迁移时按书名重算 ttu 文件名
    // 会算出 host 不存在的 key 致 404（BUG-414），故复用 downloadId 消除不对称。
    final String remoteBookKey = book.downloadId;
    File? audioTmp;
    try {
      final File package = injectedFetch != null
          ? await injectedFetch(remoteBookKey)
          : await _remoteAudiobookDestination(book);
      audioTmp = package;
      final SyncAssetPackageService packages = SyncAssetPackageService(
        db: appModel.database,
      );
      Future<void> install() => injectedImport != null
          ? injectedImport(package, localBookKey)
          : packages.importAudioDatabasePackage(
              packageFile: package,
              audioDatabaseRoot: _audiobookDatabaseRoot(),
              bookKeyOverride: localBookKey,
              // 「下载更新」/「重新下载」是用户自己点的：本机这本正在播的话，等新文件整套
              // 就绪再停下、换过去（BUG-6374）。首次下载时本机没有这本，空操作。
              stopPlayback: true,
            );
      if (injectedFetch != null) {
        await install();
      } else {
        await fetchRemoteAudiobook(
          client: interconnectHostOf(client)!,
          packages: packages,
          remoteIdentity: remoteBookKey,
          localIdentity: localBookKey,
          dest: package,
          install: install,
          // 原始 0..1 = 有声书阶段的进度（整书任务此时已切到有声书阶段；只补
          // 有声书的任务（BUG-2505）整条就这一个阶段）。传输层数得出字节就一并
          // 报，后台任务弹层据此写「144 / 320 MB」。
          onProgress: _audiobookTransferProgress(onProgress, onBytes),
          reuseLocal: reuseLocal,
          fresh: fresh,
        );
      }
      if (localBookKey != null) {
        await recordRemoteAudiobookPackageDownload(
          db: appModelNoUpdate.database,
          client: client,
          key: remoteAudiobookRevisionKeyForBook(localBookKey),
          package: package,
        );
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.downloadRemoteAudiobook',
        e,
        stack,
      );
      // 包成可见错误：调用方 catch 后弹专用提示，不与 EPUB 失败混淆。
      throw _RemoteAudiobookException(e);
    } finally {
      // 临时音频包用完即删（导入已落盘到 audiobook 根目录，不依赖临时文件）。
      if (audioTmp != null && injectedFetch == null) {
        try {
          if (audioTmp.existsSync()) audioTmp.deleteSync();
        } catch (_) {
          // best-effort temp cleanup
        }
      }
    }
  }

  /// [_downloadRemoteAudiobook] 的传输回调：比例照转 [onProgress]，带字节时再转
  /// [onBytes]（总量 = 已传 ÷ 比例，比例为 0 时未知）。
  static SyncTransferProgress? _audiobookTransferProgress(
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
  ) {
    if (onBytes == null) return syncTransferFractionOnly(onProgress);
    return (double fraction, [int? bytesDone]) {
      onProgress?.call(fraction);
      if (bytesDone != null) {
        onBytes(
          bytesDone,
          fraction > 0 ? (bytesDone / fraction).round() : null,
        );
      }
    };
  }

  /// 本地已有这本书、只从对端补拉它的有声书（BUG-2505）。
  ///
  /// 「只下到书、没下到有声书」（有声书包拉取失败 / host 后来才配音）之后，远端卡按
  /// 「本端已有」被整条藏掉、配套有声书又不是 standalone 占位卡，书架上此前没有任何
  /// 补拉入口；唯一的自动补拉藏在「上传有声书文件」开关驱动的 sweep 里。这里给本地
  /// 书卡菜单一个显式动作：任务挂 app 级 [InterconnectDownloadManager]（键与整书下载
  /// 同为 [InterconnectDownloadManager.bookTaskId]——同一本书的整书任务与补音频任务
  /// 互斥，不会并跑两条），拉包 + 解包复用 [_downloadRemoteAudiobook]，随后与整书
  /// 下载同样回填 host 端听书断点（[_downloadRemoteBookProgress] 的有声书段）。
  Future<void> _downloadRemoteAudiobookOnly(
    RemoteBookInfo book,
    String localBookKey,
  ) async {
    final RemoteBookClient? client = _remoteBookOwnerOf(book);
    if (client == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    // 同一本书已有在跑的任务（含自动同步 sweep 的补拉，B5trcDxSnf）就不再并跑。
    if (manager.isRunning(
          InterconnectDownloadManager.bookTaskId(book.downloadId),
        ) ||
        manager.isBookDownloadRunning(localBookKey)) {
      return;
    }
    // 管理器要一个 dest 作任务登记；本任务的临时包路径由 [_downloadRemoteAudiobook]
    // 自己解析并用完即删，这里传同一路径只为登记。
    final File dest = await _remoteAudiobookDestination(book);
    final String taskId = InterconnectDownloadManager.bookTaskId(
      book.downloadId,
    );
    try {
      await manager.startBookDownload(
        downloadId: book.downloadId,
        title: book.displayName,
        dest: dest,
        landedBookKey: localBookKey,
        stages: const <InterconnectDownloadStage>[
          InterconnectDownloadStage.audiobook,
        ],
        run: (File target, {void Function(double progress)? onProgress}) =>
            _downloadRemoteAudiobook(
              book,
              client,
              localBookKey,
              onProgress: onProgress,
              onBytes: (int received, int? total) =>
                  manager.reportBytes(taskId, received, total),
            ),
      );
    } on Exception catch (e, stack) {
      final Object cause = e is _RemoteAudiobookException ? e.cause : e;
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.downloadRemoteAudiobookOnly',
        cause,
        stack,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_book_audiobook_download_failed)),
      );
      return;
    } finally {}
    // 与整书下载同样把 host 端听书断点拉回来（best-effort，独立吞错）。
    final InterconnectSyncBackend? liveHost = interconnectHostOf(client);
    if (liveHost != null) {
      await backfillRemoteAudiobookPosition(
        client: liveHost,
        database: appModel.database,
        remoteKey: book.downloadId,
        localKey: localBookKey,
        logSource: 'ReaderFushiHistoryPage.downloadRemoteAudiobookPosition',
      );
    }
    if (!mounted) return;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _refreshSrtBooks();
    // 远端候选表（audiobookOnly）只在 _loadRemoteBooks 里算：不重载一次，菜单会
    // 一直留着「从对端下载有声书」到切 tab 为止。TTL 内不打网络。
    _refreshRemoteBooks();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_downloaded)));
  }

  /// 本机这本有声书（记录键 [key]）在对端有更新：下载后 host 换过音频 / 字幕。
  bool _remoteAudiobookHasUpdate(String key) =>
      _shouldLoadRemoteBooks &&
      (_lastRemoteState?.audiobookUpdates.contains(key) ?? false);

  /// 本机这本 EPUB 有声书（本机 bookKey）处在同步 sweep 判出的冲突里（BUG-6374）。
  bool _remoteAudiobookInConflict(String bookKey) =>
      _shouldLoadRemoteBooks &&
      (_lastRemoteState?.audiobookConflicts.containsKey(
            remoteAudiobookRevisionKeyForBook(bookKey),
          ) ??
          false);

  /// 冲突里的「保留本机这份」：记下用户的选择（[RemoteAudiobookRevisionStore.keepLocalForConflict]），
  /// 当场跑一次互联同步，sweep 把本机这份推给对端（与平时的推送同一条路：进度行、删除
  /// 墓碑闸门、推完记对齐点）。同步已在跑 / 这次没跑成时选择照样留着，下一轮照推。
  /// 「用对端那份」就是同一菜单里的「下载更新」。
  Future<void> _keepLocalAudiobookVersion(String bookKey) async {
    final String key = remoteAudiobookRevisionKeyForBook(bookKey);
    final String? sourceId = _lastRemoteState?.audiobookConflicts[key];
    if (sourceId == null) return;
    final bool marked = await RemoteAudiobookRevisionStore(
      appModel.database,
    ).keepLocalForConflict(key, sourceId: sourceId);
    if (!mounted) return;
    if (marked) {
      await runInterconnectSyncWithFeedback(
        context: context,
        appModel: appModel,
      );
    }
    if (!mounted) return;
    _refreshRemoteBooks();
  }

  /// 书卡 / 纯字幕书详情里「从对端更新字幕」「重新下载有声书」两项。[updateAvailable]
  /// （host 上下载之后换过内容）时重新下载那项改叫「下载更新」、换下载图标、排第一。
  /// [keepLocal] 非 null（同步判出冲突，BUG-6374）时再加「保留本机这份」，排在「下载
  /// 更新」之后：两项就是冲突的两个解法。
  List<DialogAction> _remoteRefetchActions({
    required bool updateAvailable,
    required VoidCallback refreshSubtitles,
    required VoidCallback redownload,
    VoidCallback? keepLocal,
  }) {
    final DialogListAction subtitles = DialogListAction(
      label: t.remote_book_subtitles_refresh,
      icon: FushiIcons.subtitles,
      group: DialogActionGroup.content,
      onPressed: refreshSubtitles,
    );
    final DialogListAction whole = DialogListAction(
      label: updateAvailable
          ? t.remote_book_audiobook_update_download
          : t.remote_book_audiobook_redownload,
      icon: updateAvailable ? FushiIcons.cloudDownload : FushiIcons.cloudSync,
      group: DialogActionGroup.content,
      onPressed: redownload,
    );
    final DialogListAction? keep = keepLocal == null
        ? null
        : DialogListAction(
            label: t.remote_book_audiobook_keep_local,
            icon: FushiIcons.cloudUpload,
            group: DialogActionGroup.content,
            onPressed: keepLocal,
          );
    return updateAvailable
        ? <DialogAction>[whole, ?keep, subtitles]
        : <DialogAction>[subtitles, whole, ?keep];
  }

  /// 本机已有书**和**有声书时，从互联对端重新拉取它：[subtitlesOnly] 为 true 只拉
  /// 字幕侧（对齐文件 + 字幕 + cue，几十 KB），否则整本有声书重下（`?fresh=1`
  /// 绕过 host 的导出缓存）。用于 host 上重新转录 / 重新对齐 / 换了字幕之后。
  /// [updateOnly]（「下载更新」）：本机已有的文件不再传；「重新下载」整本重取，本机文件坏了
  /// 也能靠它换掉。
  ///
  /// 与补拉（[_downloadRemoteAudiobookOnly]）同一套任务挂法：app 级
  /// [InterconnectDownloadManager]、键 [InterconnectDownloadManager.bookTaskId]
  /// （与整书下载 / 补拉互斥，不会两条并跑写同一本书）。**刻意不回填 host 的听书
  /// 断点**：这是「本机已经在听的书换一份字幕」，本机的阅读进度 / 听书断点 / 统计
  /// 都是用户在本机的真实状态，导入只换字幕侧的列与 cue（见
  /// [SyncAssetPackageService.importAudioSubtitlePackage]）。
  Future<void> _refetchRemoteAudiobook(
    RemoteBookInfo book,
    String localBookKey, {
    required bool subtitlesOnly,
    bool updateOnly = false,
  }) async {
    final RemoteBookClient? client = _remoteBookOwnerOf(book);
    final InterconnectSyncBackend? liveHost = interconnectHostOf(client);
    if (liveHost == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    // 同一本书已有在跑的任务（含自动同步 sweep 的补拉，B5trcDxSnf）就不再并跑。
    if (manager.isRunning(
          InterconnectDownloadManager.bookTaskId(book.downloadId),
        ) ||
        manager.isBookDownloadRunning(localBookKey)) {
      return;
    }
    final File dest = await _remoteAudiobookDestination(book);
    final String taskId = InterconnectDownloadManager.bookTaskId(
      book.downloadId,
    );
    try {
      await manager.startBookDownload(
        downloadId: book.downloadId,
        title: book.displayName,
        dest: dest,
        landedBookKey: localBookKey,
        stages: const <InterconnectDownloadStage>[
          InterconnectDownloadStage.audiobook,
        ],
        run: (File target, {void Function(double progress)? onProgress}) =>
            subtitlesOnly
            ? _runRemoteAudiobookSubtitleRefetch(
                book,
                liveHost,
                localBookKey,
                target,
                onProgress: onProgress,
              )
            : _downloadRemoteAudiobook(
                book,
                liveHost,
                localBookKey,
                onProgress: onProgress,
                onBytes: (int received, int? total) =>
                    manager.reportBytes(taskId, received, total),
                fresh: true,
                reuseLocal: updateOnly,
              ),
      );
    } on Exception catch (e, stack) {
      final Object cause = e is _RemoteAudiobookException ? e.cause : e;
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.refetchRemoteAudiobook',
        cause,
        stack,
      );
      if (!mounted) return;
      final String message;
      if (cause is AudiobookSubtitleRefreshException &&
          cause.reason == AudiobookSubtitleRefreshFailure.audioMismatch) {
        message = t.remote_book_subtitles_audio_mismatch;
      } else if (subtitlesOnly) {
        message = t.remote_book_subtitles_refresh_failed;
      } else {
        message = t.remote_book_audiobook_download_failed;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(message)));
      return;
    } finally {}
    if (!mounted) return;
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _refreshSrtBooks();
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(
          subtitlesOnly
              ? t.remote_book_subtitles_refreshed
              : t.remote_book_audiobook_redownloaded,
        ),
      ),
    );
  }

  /// 「只更新字幕」任务本体：拉字幕侧包到 [target] → 原位导入 → 删临时包。
  /// 本机没有这本有声书 / 本机音频条数与 host 不同时导入在写盘前抛
  /// [AudiobookSubtitleRefreshException]，调用方据此提示改走整本重下。
  Future<void> _runRemoteAudiobookSubtitleRefetch(
    RemoteBookInfo book,
    InterconnectSyncBackend client,
    String localBookKey,
    File target, {
    void Function(double progress)? onProgress,
  }) async {
    final File package = File(p.setExtension(target.path, '.fushisubs'));
    try {
      await client.getRemoteAudiobookSubtitles(
        book.downloadId,
        package,
        onProgress: syncTransferFractionOnly(onProgress),
      );
      await SyncAssetPackageService(
        db: appModel.database,
      ).importAudioSubtitlePackage(
        packageFile: package,
        audioDatabaseRoot: _audiobookDatabaseRoot(),
        bookKeyOverride: localBookKey,
      );
      // 只换了字幕侧：**不**记内容版本。host 若同时换了音频（条数相同时上面不会抛
      // audioMismatch），记下 host 当前版本就把这次换音频藏起来了；「有更新」提示
      // 留着，直到整包下载更新。
    } finally {
      try {
        if (package.existsSync()) package.deleteSync();
      } catch (_) {
        // best-effort temp cleanup
      }
    }
  }

  /// 拉取对端「纯 SRT（standalone）有声书」清单：仅互联后端有 live 有声书 API，
  /// 只留 standalone（bookKey 空、身份=uid）且本地无同 uid SrtBook 的项作占位卡。
  /// 云盘后端无此能力 → 空列表（占位卡不出现，与真实能力边界一致，不静默 fail-open）。
  ///
  /// BUG-1693 批审计 P3：清单拉取**失败**不再降级成「空」——返回 `failed: true`，
  /// 由 [_RemoteBookState.srtFailed] 汇入下拉刷新的失败提示；旧实现返回空列表，
  /// 有声书占位卡静默消失、与「对端真没有」不可区分。
  ///
  /// 同一份清单顺带算出 `refetch`：本端已有同 uid 纯字幕书的对端条目，喂纯字幕书
  /// 详情（长按对话框）里的「从对端更新字幕 / 重新下载有声书」
  /// （[remoteStandaloneSrtRefetchCandidates]，与占位卡互斥）。
  Future<_RemoteSrtLists> _loadStandaloneRemoteSrtAudiobooks(
    RemoteBookClient client, {
    bool forceRefresh = false,
  }) async {
    final InterconnectSyncBackend? liveHost = interconnectHostOf(client);
    if (liveHost == null) {
      return (
        audiobooks: const <RemoteAudiobookInfo>[],
        refetch: const <String, RemoteAudiobookInfo>{},
        revisions: const <String, String>{},
        failed: false,
      );
    }
    List<RemoteAudiobookInfo> all;
    try {
      // BUG-1180：与书清单同缓存策略——切回 tab 不再重打这一枪。
      all = await _remoteCache.read(
        sourceId: client.remoteLibrarySourceId,
        key: RemoteLibraryCacheKeys.audiobooks,
        forceRefresh: forceRefresh,
        fetch: liveHost.listRemoteAudiobooks,
      );
    } catch (e) {
      debugPrint('[reader-shelf] remote audiobook list failed: $e');
      return (
        audiobooks: const <RemoteAudiobookInfo>[],
        refetch: const <String, RemoteAudiobookInfo>{},
        revisions: const <String, String>{},
        failed: true,
      );
    }
    final List<SrtBookRow> localSrt = await appModel.database.getAllSrtBooks();
    final Set<String> localUids = localSrt.map((SrtBookRow r) => r.uid).toSet();
    // BUG-2551：本地已有同 uid 行**不等于**已经拿到这本的音频。一次落成零音频 /
    // 断链的本地行会让占位卡永久消失——用户第一次没下成功之后就再也下不了。
    //
    // 但 standalone 纯字幕书**合法地**没有音频，不能一律「音频不完好就重新挂卡」，
    // 否则纯字幕书会永远挂着一张下不完的下载卡。所以要两个条件同时成立才留卡：
    // 对端那本**确实有音频**（`hasAudio == true`；旧 host 不下发 → null → 不留卡，
    // 保持旧行为），而本地这本的音频不完好。
    final Map<String, SrtBookRow> localByUid = <String, SrtBookRow>{
      for (final SrtBookRow r in localSrt) r.uid: r,
    };
    final Set<String> needsAudio = <String>{};
    for (final RemoteAudiobookInfo ab in all) {
      if (!ab.isStandaloneSrt || ab.identity.isEmpty) continue;
      if (ab.hasAudio != true) continue;
      final SrtBookRow? local = localByUid[ab.identity];
      if (local == null) continue;
      if (!await audiobookAudioIsIntact(
        audioPathsJson: local.audioPathsJson,
        audioRoot: rootRegistry.tryResolveNullable(local.audioRoot),
      )) {
        needsAudio.add(ab.identity);
      }
    }
    return (
      audiobooks: <RemoteAudiobookInfo>[
        for (final RemoteAudiobookInfo ab in all)
          if (ab.isStandaloneSrt &&
              ab.identity.isNotEmpty &&
              (!localUids.contains(ab.identity) ||
                  needsAudio.contains(ab.identity)))
            ab,
      ],
      refetch: remoteStandaloneSrtRefetchCandidates(
        remote: all,
        localSrtUids: localUids,
        excludeUids: needsAudio,
      ),
      revisions: <String, String>{
        for (final RemoteAudiobookInfo ab in all)
          if (ab.identity.isNotEmpty && ab.contentRevision != null)
            ab.identity: ab.contentRevision!,
      },
      failed: false,
    );
  }

  /// 纯 SRT 远端有声书占位卡：耳机占位封面 + 副行「☁ 有声书 · 未下载」/ 进度。短按
  /// 走 [_downloadRemoteSrtAudiobook]（拉包 → importAudioDatabasePackage 纯 SRT 分支
  /// → 落 SrtBooks 行），完成后原地变本地 SRT 卡（重拉远端列表按 uid dedup 隐藏占位）。
  /// [focusIdPrefix]：同 [_buildRemoteBookCard]，合集详情页传前缀隔离焦点 id。
  Widget _buildRemoteSrtCard(
    RemoteAudiobookInfo book, {
    bool selectable = true,
    String focusIdPrefix = '',
  }) {
    final String title = book.title ?? book.identity;
    final String safeKey = _safeRemoteBookKey(title);
    return _bookCardShell(
      slotAspectRatio: kShelfBookCardAspectRatio,
      cardKey: ValueKey<String>('remote_srt_card_$safeKey'),
      focusId: FushiFocusId('${focusIdPrefix}reader-shelf-remote-srt-$safeKey'),
      // BUG-2458：与远端 EPUB 卡同规则，多选态可勾选、批量下载。
      selectionKey: selectable ? _remoteSrtSelectionKey(book) : null,
      onTap: () => _downloadRemoteSrtAudiobook(book),
      // 长按 / 右键：弹动作面板，与远端 EPUB 卡（[_showRemoteBookDialog]）一致
      // （巡检 PR-3——旧行为长按直接开始下载，重手势与轻点击等价且不可预览动作）。
      onLongPress: () => _showRemoteSrtDialog(book),
      // 下载态订阅挂在卡自己这层（BUG-3337，见 [_remoteBookTaskBadge]）。
      child: Consumer(
        builder: (BuildContext _, WidgetRef taskRef, Widget? __) {
          final _RemoteCardTaskView view = _remoteCardTaskView(
            taskRef: taskRef,
            taskId: InterconnectDownloadManager.srtAudiobookTaskId(
              book.identity,
            ),
            safeKey: safeKey,
            keyPrefix: 'remote_srt',
            audiobook: true,
          );
          // 同远端 EPUB 卡：封面不压角标，类型 / ☁ / 失败进副行，进行中铺满封面。
          return _bookCardLayout(
            title: title,
            cover: _coverPlaceholderIcon(Icons.headphones_outlined),
            meta: view.meta,
            loadingOverlay: view.overlay,
          );
        },
      ),
    );
  }

  /// 长按 / 桌面右键纯 SRT 远端占位卡：弹与远端 EPUB 卡一致的动作面板
  /// （[MediaItemDialogFrame] 复用）。
  ///
  /// 动作：「下载」+「删除」。此处曾注明「互联删除 API 面向 EPUB 关联包，standalone
  /// SRT 不接删除，真实能力边界」——那条描述偏保守：`DELETE /api/library/audiobooks/
  /// <identity>` 的 host 端 identity 解析同时查 `Audiobooks(bookKey)` 与 `SrtBooks(uid)`，
  /// 传 uid 本就能命中，缺的只是这个 UI 入口。
  void _showRemoteSrtDialog(
    RemoteAudiobookInfo book, {
    VoidCallback? removeFromCollection,
  }) {
    final _RemoteBookState? state = _lastRemoteState;
    if (state == null ||
        !state.srtSources.containsKey(book.identity) ||
        ref.read(_shelfDeletesProvider).hidesSrt(state, book)) {
      return;
    }
    final String title = book.title ?? book.identity;
    final RemoteBookClient? client = _remoteSrtOwnerOf(book);
    final InterconnectSyncBackend? deleter = interconnectHostOf(client);
    showMediaItemActions<void>(
      context: context,
      // 与远端 EPUB 卡同一条可用性规则：对端此刻在线、可达才可删（R8duEiqRuy）。
      builder: (BuildContext dialogContext) => RemoteDeleteAvailabilityBuilder(
        probe: deleter?.probeHostReachability,
        builder: (BuildContext _, String? deleteDisabledReason) =>
            MediaItemDialogFrame(
              coverMaterial: ShelfCoverMaterial.glossyBook,
              cover: _coverPlaceholderIcon(Icons.headphones_outlined),
              title: title,
              showLaunchAction: false,
              listActions: _removeFromCollectionActions(
                dialogContext,
                removeFromCollection,
              ),
              quickActions: <DialogQuickAction>[
                DialogQuickAction(
                  label: t.remote_book_download,
                  icon: Icons.download_outlined,
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    _downloadRemoteSrtAudiobook(book);
                  },
                ),
              ],
              dangerActions: <DialogDangerAction>[
                if (deleter != null)
                  DialogDangerAction(
                    label: t.remote_book_delete_everywhere,
                    disabledReason: deleteDisabledReason,
                    onPressed: () {
                      Navigator.pop(dialogContext);
                      _confirmDeleteRemoteSrt(book, deleter, state);
                    },
                  ),
              ],
            ),
      ),
    );
  }

  /// 删除互联对端 host 上的纯 SRT 有声书（身份键 = uid），删完强制刷新远端列表。
  /// 反馈与 [_confirmDeleteRemoteBook] 同款：失败必给可见提示，不静默。
  Future<void> _confirmDeleteRemoteSrt(
    RemoteAudiobookInfo book,
    InterconnectSyncBackend backend,
    _RemoteBookState state,
  ) async {
    final _ShelfDeleteKey key = state.srtKey(book);
    final _ShelfDeletes deletes = ref.read(_shelfDeletesProvider);
    if (deletes.hidden(key, state.revision)) return;
    final String title = book.title ?? book.identity;
    final bool? confirmed = await _confirmRemoteDelete(title);
    if (confirmed != true || !mounted || !deletes.begin(key, state.revision)) {
      return;
    }
    bool failed = false;
    try {
      await backend.deleteRemoteAudiobook(book.identity);
    } catch (e, stack) {
      failed = true;
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.deleteRemoteSrt',
        e,
        stack,
      );
    } finally {
      deletes.finish(key, deleted: !failed);
    }
    if (!mounted) return;
    if (failed) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_delete_failed)));
      return;
    }
    _forceRefreshRemoteBooks();
  }

  /// 远端删除的统一二次确认框。
  ///
  /// 文案**不能**用 `sync_compare_delete_confirm`（「本地数据保留」）：这里的卡片
  /// 按构造就是本机没有的条目 —— `dedupeRemoteBooks` 把标题键已存在于本地的远端
  /// 条目全部滤掉了。所以「本地数据保留」保留的是空集，读起来却像「删了本机还留
  /// 着一份」，而实际确认之后对端的 DB 行、阅读进度、书签、有声书和整个 extractDir
  /// 页图目录全没了，用户手上一份都不剩。用说实话的对端专用文案。
  Future<bool?> _confirmRemoteDelete(
    String name, {
    String? message,
    String? confirmLabel,
  }) {
    return showAppDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => FushiAlertDialog(
        key: const ValueKey<String>('remote_book_delete_confirm'),
        title: Text(name),
        content: Text(message ?? t.sync_peer_book_delete_confirm(name: name)),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(t.dialog_cancel),
          ),
          FushiTextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(confirmLabel ?? t.dialog_delete),
          ),
        ],
      ),
    );
  }

  /// 远端删除后的列表重取：**必须** forceRefresh 穿透 [RemoteLibraryCache] 的 TTL。
  /// 非强制的 [_refreshRemoteBooks] 会命中缓存，让刚删掉的条目在 TTL 内继续显示成
  /// 幽灵卡片（远端书删除的既有毛病）。
  void _forceRefreshRemoteBooks() {
    // 强刷 = 该来源整库可能已变（删远端书等）：全域失效（不止 books——
    // activity 槽不失效的话，首页时间轴 TTL 内继续显示已删条目的活动）。
    // 删的是哪个来源上的书不必区分：所有当前来源一并失效，重取一轮。
    for (final RemoteBookClient client in _remoteBookSources) {
      _remoteCache.invalidateSource(client.remoteLibrarySourceId);
    }
    _rebuild(() {
      _remoteBooksFuture = _loadRemoteBooks(forceRefresh: true);
    });
  }

  /// 下载纯 SRT 远端有声书：`getRemoteAudiobook(identity=uid)` 拉 `.fushiaudio` 包 →
  /// `importAudioDatabasePackage` 纯 SRT 分支落 SrtBooks 行（bookKey 恒空、cue 走 uid）。
  /// 只互联后端可达（云盘无 live 有声书 API）。完成后刷新书架（占位卡按 uid dedup 隐藏）。
  /// 任务挂 app 级 [InterconnectDownloadManager]（BUG-1561 书侧补齐）：离页后
  /// 照样推进，失败态由占位卡副行「下载失败」恒定可见。
  Future<void> _downloadRemoteSrtAudiobook(RemoteAudiobookInfo book) async {
    final RemoteBookClient? client = _remoteSrtOwnerOf(book);
    final InterconnectSyncBackend? liveHost = interconnectHostOf(client);
    if (liveHost == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    if (manager.isRunning(
      InterconnectDownloadManager.srtAudiobookTaskId(book.identity),
    )) {
      return;
    }
    final File audioTmp = await _remoteSrtDestination(book);
    try {
      await manager.startSrtAudiobookDownload(
        identity: book.identity,
        title: book.title ?? book.identity,
        dest: audioTmp,
        run: (File target, {void Function(double progress)? onProgress}) =>
            _runRemoteSrtAudiobookDownload(
              book,
              liveHost,
              target,
              onProgress: onProgress,
            ),
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.downloadRemoteSrtAudiobook',
        e,
        stack,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.remote_book_download_failed)),
      );
      return;
    }
    // BUG-1637：下载后回填 host 端听书断点（与 srt-backed 路径的
    // [_downloadRemoteBookProgress] 有声书段对称——此前纯 SRT 下载完从 0 开始，
    // 且 sweep 交集键 bug 让它之后也永远同步不上）。standalone 的 identity=uid
    // 恰为本地进度行的 progress key，写穿即正确的行。best-effort。
    await backfillRemoteAudiobookPosition(
      client: liveHost,
      database: appModel.database,
      remoteKey: book.identity,
      localKey: book.identity,
      logSource: 'ReaderFushiHistoryPage.downloadRemoteSrtAudiobookPosition',
    );
    if (!mounted) return;
    _refreshSrtBooks(); // 失效本地 SRT provider + 重拉远端（按 uid dedup 隐藏占位）
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_downloaded)));
  }

  /// 纯 SRT 有声书下载任务本体：[fetchRemoteAudiobook]（identity=uid）拉包到
  /// [target] → `importAudioDatabasePackage` 纯 SRT 分支落库 → 删临时包。首次下载与
  /// 详情里的「重新下载有声书」共用；[fresh] 让 host 作废 15 分钟导出缓存
  /// （host 刚重新转录时，不带它拿回来的还是改之前打的包）。
  Future<void> _runRemoteSrtAudiobookDownload(
    RemoteAudiobookInfo book,
    InterconnectSyncBackend client,
    File target, {
    void Function(double progress)? onProgress,
    bool fresh = false,
    bool reuseLocal = true,
  }) async {
    try {
      final SyncAssetPackageService packages = SyncAssetPackageService(
        db: appModel.database,
      );
      await fetchRemoteAudiobook(
        client: client,
        packages: packages,
        remoteIdentity: book.identity,
        localIdentity: book.identity,
        dest: target,
        install: () => packages.importAudioDatabasePackage(
          packageFile: target,
          audioDatabaseRoot: _audiobookDatabaseRoot(),
          // 纯 SRT 包无 audiobook 段：importAudioDatabasePackage 走 standalone
          // 分支、忽略 bookKeyOverride，bookKey 保持空、身份=uid。二次导入同一 uid
          // 按 uid 原位更新（BUG-3098）。用户自己点的重新下载：正在播就在切换前停下。
          stopPlayback: true,
        ),
        onProgress: syncTransferFractionOnly(onProgress),
        reuseLocal: reuseLocal,
        fresh: fresh,
      );
      await recordRemoteAudiobookPackageDownload(
        db: appModelNoUpdate.database,
        client: client,
        key: remoteAudiobookRevisionKeyForSrt(book.identity),
        package: target,
      );
    } finally {
      // 临时音频包成功/失败都即删（导入已落盘到 audiobook 根目录，不依赖
      // 临时文件）。
      try {
        if (target.existsSync()) target.deleteSync();
      } catch (_) {
        /* best-effort */
      }
    }
  }

  /// 本端纯字幕书 [uid] 在对端的「重新拉取」候选（详情对话框入口的门）。
  RemoteAudiobookInfo? _remoteSrtRefetchFor(String uid) =>
      _shouldLoadRemoteBooks ? _lastRemoteState?.srtRefetch[uid] : null;

  /// 纯字幕（standalone SRT）有声书：从互联对端重新拉取。[subtitlesOnly] 为 true
  /// 只拉字幕侧（`/subtitles` 端点 → `importAudioSubtitlePackage` standalone 分支：
  /// 只换 srtPath 与 cue，音频不动），否则整本重下（`?fresh=1`；[updateOnly] 时只下本机
  /// 没有的文件）。与书卡的
  /// [_refetchRemoteAudiobook] 同一套语义：**不回填 host 的听书断点**，本机进度 /
  /// 断点 / 调轴都保留；失败按 [AudiobookSubtitleRefreshFailure] 给对应提示。
  /// 任务挂 app 级 [InterconnectDownloadManager] 的纯 SRT 槽（与首次下载互斥）。
  Future<void> _refetchRemoteSrtAudiobook(
    RemoteAudiobookInfo book, {
    required bool subtitlesOnly,
    bool updateOnly = false,
  }) async {
    final RemoteBookClient? client = _remoteSrtOwnerOf(book);
    final InterconnectSyncBackend? liveHost = interconnectHostOf(client);
    if (liveHost == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(t.remote_book_unavailable)));
      return;
    }
    final InterconnectDownloadManager manager = ref.read(
      interconnectDownloadManagerProvider,
    );
    if (manager.isRunning(
      InterconnectDownloadManager.srtAudiobookTaskId(book.identity),
    )) {
      return;
    }
    final File dest = await _remoteSrtDestination(book);
    try {
      await manager.startSrtAudiobookDownload(
        identity: book.identity,
        title: book.title ?? book.identity,
        dest: dest,
        run: (File target, {void Function(double progress)? onProgress}) =>
            subtitlesOnly
            ? _runRemoteSrtSubtitleRefetch(
                book,
                liveHost,
                target,
                onProgress: onProgress,
              )
            : _runRemoteSrtAudiobookDownload(
                book,
                liveHost,
                target,
                onProgress: onProgress,
                fresh: true,
                reuseLocal: updateOnly,
              ),
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderFushiHistoryPage.refetchRemoteSrtAudiobook',
        e,
        stack,
      );
      if (!mounted) return;
      final String message;
      if (e is AudiobookSubtitleRefreshException &&
          e.reason == AudiobookSubtitleRefreshFailure.audioMismatch) {
        message = t.remote_book_subtitles_audio_mismatch;
      } else if (subtitlesOnly) {
        message = t.remote_book_subtitles_refresh_failed;
      } else {
        message = t.remote_book_audiobook_download_failed;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(FushiSnackBar(content: Text(message)));
      return;
    }
    if (!mounted) return;
    _refreshSrtBooks();
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(
          subtitlesOnly
              ? t.remote_book_subtitles_refreshed
              : t.remote_book_audiobook_redownloaded,
        ),
      ),
    );
  }

  /// 纯字幕书「只更新字幕」任务本体：拉字幕侧包 → standalone 分支原位导入 → 删临时包。
  Future<void> _runRemoteSrtSubtitleRefetch(
    RemoteAudiobookInfo book,
    InterconnectSyncBackend client,
    File target, {
    void Function(double progress)? onProgress,
  }) async {
    final File package = File(p.setExtension(target.path, '.fushisubs'));
    try {
      await client.getRemoteAudiobookSubtitles(
        book.identity,
        package,
        onProgress: syncTransferFractionOnly(onProgress),
      );
      await SyncAssetPackageService(
        db: appModel.database,
      ).importAudioSubtitlePackage(
        packageFile: package,
        audioDatabaseRoot: _audiobookDatabaseRoot(),
      );
      // 只换了字幕侧：不记内容版本（理由同 [_runRemoteAudiobookSubtitleRefetch]）。
    } finally {
      try {
        if (package.existsSync()) package.deleteSync();
      } catch (_) {
        // best-effort temp cleanup
      }
    }
  }

  /// 纯 SRT 有声书包下载临时目标文件（`.fushiaudio`）。
  Future<File> _remoteSrtDestination(RemoteAudiobookInfo book) async {
    final String safeKey = _safeRemoteBookKey(book.title ?? book.identity);
    return _remoteTempFile(
      area: AppStorageArea.remoteAudiobookDownloadsTemp,
      identity: InterconnectDownloadManager.srtAudiobookTaskId(book.identity),
      fileName: 'srt_$safeKey.fushiaudio',
    );
  }

  /// 有声书包下载临时目标文件（`.fushiaudio`）。
  Future<File> _remoteAudiobookDestination(RemoteBookInfo book) async {
    return _remoteTempFile(
      area: AppStorageArea.remoteAudiobookDownloadsTemp,
      identity: InterconnectDownloadManager.bookTaskId(book.downloadId),
      fileName: '${_safeRemoteBookKey(book.title)}.fushiaudio',
    );
  }

  /// 本地有声书解包落盘根目录（与 [LocalLibraryHostService] 同源
  /// `<appDirectory>/audiobooks`，确保导入位置与 host 导入一致）。
  Directory _audiobookDatabaseRoot() => Directory(
    EngineStorageArea.audiobooks.pathUnder(appModel.appDirectory.path),
  );

  Future<File> _remoteBookDestination(RemoteBookInfo book) async {
    final Future<File> Function(RemoteBookInfo book)? injected =
        _pageWidget.remoteBookDownloadDestination;
    if (injected != null) return injected(book);
    return _remoteTempFile(
      area: AppStorageArea.remoteBookDownloadsTemp,
      identity: InterconnectDownloadManager.bookTaskId(book.downloadId),
      fileName: '${_safeRemoteBookKey(book.title)}.epub',
    );
  }

  /// 三种远端下载临时落点的共用骨架（BUG-3337）：按**任务身份**分目录
  /// （[remoteDownloadTempFile]），书名派生的 [fileName] 只作 basename。
  Future<File> _remoteTempFile({
    required AppStorageArea area,
    required String identity,
    required String fileName,
  }) async {
    final File file = remoteDownloadTempFile(
      root: await AppPaths.areaDirectory(area),
      identity: identity,
      fileName: fileName,
    );
    await file.parent.create(recursive: true);
    return file;
  }

  /// 导入下载到本地的书包（EPUB / 漫画包 / PDF 原件），返回本地入库的 bookKey
  /// （= `sanitizeTtuFilename` 后的存储标题，可能因同名冲突重命名而与远端书名派生
  /// key 不同）。注入的测试 importer 不返回 key 时返回 null（音频接线据此降级跳过
  /// override 绑定）。
  Future<String?> _importRemoteBookFile(File file, {String? title}) async {
    final Future<String?> Function(File file)? injected =
        _pageWidget.remoteBookImporter;
    if (injected != null) {
      return injected(file);
    }
    // 按内容嗅探分流（PDF / 漫画包 / EPUB），与「同步对比」弹窗下载同一个入口。
    // 标题用 [title]（远端 raw title——漫画 / PDF 的身份键 bookKey 由它派生）而非
    // 本地临时文件名（`_safeRemoteBookKey` 已把非 ASCII 打成下划线，会漂键）。
    return importSyncedBookFile(
      db: appModel.database,
      file: file,
      title: title,
      epubFileName: p.basename(file.path),
    );
  }

  String _safeRemoteBookKey(String title) =>
      sanitizeTtuFilename(title).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
}

/// 远端占位卡的下载态在卡上的呈现（[_ReaderHistoryRemote._remoteCardTaskView]）：
/// [overlay] 是进行中铺满封面的进度层（无任务 / 失败为 null），[meta] 是副行。
class _RemoteCardTaskView {
  const _RemoteCardTaskView({required this.meta, this.overlay});

  final _ShelfMetaSpec meta;
  final Widget? overlay;
}

/// [_ReaderHistoryRemote._loadStandaloneRemoteSrtAudiobooks] 的返回：占位卡清单、
/// 详情重拉候选（按 uid）、清单是否拉取失败。
typedef _RemoteSrtLists = ({
  List<RemoteAudiobookInfo> audiobooks,
  Map<String, RemoteAudiobookInfo> refetch,
  // 对端清单里每本有声书（含 EPUB 有声书）的内容版本，身份 → contentRevision。
  Map<String, String> revisions,
  bool failed,
});

class _RemoteBookState {
  const _RemoteBookState({
    required this.books,
    this.audiobookOnly = const <String, RemoteBookInfo>{},
    this.audiobookRefetch = const <String, RemoteBookInfo>{},
    this.srtAudiobooks = const <RemoteAudiobookInfo>[],
    this.srtRefetch = const <String, RemoteAudiobookInfo>{},
    this.failed = false,
    this.srtFailed = false,
    this.sourceFailed = false,
    this.audiobookUpdates = const <String>{},
    this.audiobookConflicts = const <String, String>{},
    this.bookSources = const <String, String>{},
    this.srtSources = const <String, String>{},
    this.revision = 0,
  });

  final int revision;

  _ShelfDeleteKey bookKey(RemoteBookInfo book) => (
    source: bookSources[book.downloadId]!,
    domain: RemoteLibraryCacheKeys.books,
    id: book.downloadId,
  );

  _ShelfDeleteKey srtKey(RemoteAudiobookInfo book) => (
    source: srtSources[book.identity]!,
    domain: RemoteLibraryCacheKeys.audiobooks,
    id: book.identity,
  );

  /// 远端书 [RemoteBookInfo.downloadId] → 产出它的来源身份（`remoteLibrarySourceId`），
  /// 覆盖 [books] / [audiobookOnly] / [audiobookRefetch] 里的每一条（拍板台
  /// pr4581-remote-sources：多个来源并存，每本书按条目找回自己的来源）。
  final Map<String, String> bookSources;

  /// 纯 SRT 远端有声书 [RemoteAudiobookInfo.identity] → 产出它的来源身份，覆盖
  /// [srtAudiobooks] / [srtRefetch]。
  final Map<String, String> srtSources;

  /// 有来源整体拉取失败（解析失败或清单失败），但至少还有一个来源成功：成功来源的
  /// 占位卡照常渲染，下拉刷新据此给失败提示。全部失败才是 [failed]。
  final bool sourceFailed;

  /// 把这份单来源状态里的每一条归到来源 [sourceId]。
  _RemoteBookState attributedTo(String sourceId, int revision) =>
      _RemoteBookState(
        revision: revision,
        books: books,
        audiobookOnly: audiobookOnly,
        audiobookRefetch: audiobookRefetch,
        srtAudiobooks: srtAudiobooks,
        srtRefetch: srtRefetch,
        failed: failed,
        srtFailed: srtFailed,
        sourceFailed: sourceFailed,
        audiobookUpdates: audiobookUpdates,
        audiobookConflicts: audiobookConflicts,
        bookSources: <String, String>{
          for (final RemoteBookInfo book in <RemoteBookInfo>[
            ...books,
            ...audiobookOnly.values,
            ...audiobookRefetch.values,
          ])
            book.downloadId: sourceId,
        },
        srtSources: <String, String>{
          for (final RemoteAudiobookInfo book in <RemoteAudiobookInfo>[
            ...srtAudiobooks,
            ...srtRefetch.values,
          ])
            book.identity: sourceId,
        },
      );

  /// 该提示「对端有更新」的本机有声书（记录键，见 `remote_audiobook_revision.dart`）。
  final Set<String> audiobookUpdates;

  /// 同步 sweep 判出冲突（两端都改过、或早已分叉）的本机有声书（记录键，
  /// [remoteAudiobookConflictKeys]）→ 冲突的那台对端（记录来源，
  /// [remoteAudiobookRevisionSource]）：菜单给「保留本机这份」，选择只记给这台。
  final Map<String, String> audiobookConflicts;

  final List<RemoteBookInfo> books;

  /// 本端已有书、缺有声书、对端有配套有声书的远端条目，按本端 bookKey 索引
  /// （[remoteAudiobookOnlyCandidates]，BUG-2505）。这些书不在 [books] 里（已按
  /// 本端已有去重藏掉），它们的有声书只能从本地书卡菜单的「从对端下载有声书」补拉。
  final Map<String, RemoteBookInfo> audiobookOnly;

  /// 本端已有书**和**有声书、对端也有配套有声书的远端条目，按本端 bookKey 索引
  /// （[remoteAudiobookRefetchCandidates]）：书卡菜单「从对端更新字幕 / 重新下载
  /// 有声书」的候选。与 [audiobookOnly] 互斥。
  final Map<String, RemoteBookInfo> audiobookRefetch;

  /// 纯 SRT（standalone）远端有声书（互联后端 listRemoteAudiobooks 的 standalone 项，
  /// 本地无同 uid 的 SrtBook）。云盘后端无 live 有声书 API → 恒空。
  final List<RemoteAudiobookInfo> srtAudiobooks;

  /// 本端已有同 uid 纯字幕书的对端 standalone 有声书，按 uid 索引
  /// （[remoteStandaloneSrtRefetchCandidates]）：纯字幕书详情里「从对端更新字幕 /
  /// 重新下载有声书」的候选。与 [srtAudiobooks] 占位卡互斥。
  final Map<String, RemoteAudiobookInfo> srtRefetch;

  /// 远端目录拉取失败（离线/未配对/后端不可达）：占位卡不渲染（spec §2.4）。
  final bool failed;

  /// 纯 SRT 有声书清单**单独**拉取失败（书清单成功）：书占位卡照常渲染、有声书
  /// 占位卡缺席，但下拉刷新据此给可见失败提示（BUG-1693 批审计 P3——此前被
  /// 降级成「空」，静默消失）。与 [failed] 分开存：书清单失败才意味着来源整体
  /// 不可达（门控全部占位卡），有声书清单失败不该连坐藏掉拉取成功的书。
  final bool srtFailed;

  /// 任一远端清单（书 / standalone 有声书，任一来源）拉取失败——下拉刷新失败提示的口径。
  bool get anyFailed => failed || srtFailed || sourceFailed;
}

/// 多个远端书来源的书架远端态按来源优先级（[parts] 的顺序：互联 > 云盘）合并成一份
/// （拍板台 pr4581-remote-sources）。
///
/// - 书：[mergeRemoteBookListings]，同一本书只留优先级高的来源那条，归属随之；
/// - 「本端已有书、对端有有声书」两张候选表按本端 bookKey 索引，先到先得；
/// - 纯 SRT 有声书按 uid 去重，先到先得；
/// - 失败：全部来源失败才是 `failed`（占位卡全不渲染，与单来源时一致）；部分失败记
///   `sourceFailed`，成功来源照常渲染。[sourceFailed] = 有来源连解析都失败了。
///
/// 只有一个来源且它成功时原样返回它（与并存之前逐字相同）。
_RemoteBookState _mergeRemoteBookStates(
  List<({String sourceId, _RemoteBookState state})> parts, {
  required bool sourceFailed,
}) {
  final List<({String sourceId, _RemoteBookState state})> ok =
      <({String sourceId, _RemoteBookState state})>[
        for (final ({String sourceId, _RemoteBookState state}) p in parts)
          if (!p.state.failed) p,
      ];
  final bool anySourceFailed = sourceFailed || ok.length != parts.length;
  if (ok.isEmpty) {
    return const _RemoteBookState(books: <RemoteBookInfo>[], failed: true);
  }
  if (ok.length == 1 && !anySourceFailed) return ok.single.state;
  final MergedRemoteBooks merged =
      mergeRemoteBookListings(<RemoteBookSourceListing>[
        for (final ({String sourceId, _RemoteBookState state}) p in ok)
          RemoteBookSourceListing(sourceId: p.sourceId, books: p.state.books),
      ], keyOf: sanitizeTtuFilename);
  final Map<String, String> bookSources = <String, String>{...merged.owners};
  final Map<String, RemoteBookInfo> audiobookOnly = <String, RemoteBookInfo>{};
  final Map<String, RemoteBookInfo> audiobookRefetch =
      <String, RemoteBookInfo>{};
  final List<RemoteAudiobookInfo> srtAudiobooks = <RemoteAudiobookInfo>[];
  final Map<String, RemoteAudiobookInfo> srtRefetch =
      <String, RemoteAudiobookInfo>{};
  final Map<String, String> srtSources = <String, String>{};
  final Set<String> audiobookUpdates = <String>{};
  final Map<String, String> audiobookConflicts = <String, String>{};
  bool srtFailed = false;
  void claimBook(
    Map<String, RemoteBookInfo> into,
    String localKey,
    RemoteBookInfo book,
    String sourceId,
  ) {
    if (into.containsKey(localKey)) return;
    into[localKey] = book;
    bookSources.putIfAbsent(book.downloadId, () => sourceId);
  }

  for (final ({String sourceId, _RemoteBookState state}) p in ok) {
    for (final MapEntry<String, RemoteBookInfo> e
        in p.state.audiobookOnly.entries) {
      claimBook(audiobookOnly, e.key, e.value, p.sourceId);
    }
    for (final MapEntry<String, RemoteBookInfo> e
        in p.state.audiobookRefetch.entries) {
      claimBook(audiobookRefetch, e.key, e.value, p.sourceId);
    }
    for (final RemoteAudiobookInfo book in p.state.srtAudiobooks) {
      if (srtSources.containsKey(book.identity)) continue;
      srtSources[book.identity] = p.sourceId;
      srtAudiobooks.add(book);
    }
    for (final MapEntry<String, RemoteAudiobookInfo> e
        in p.state.srtRefetch.entries) {
      if (srtRefetch.containsKey(e.key)) continue;
      srtRefetch[e.key] = e.value;
      srtSources.putIfAbsent(e.value.identity, () => p.sourceId);
    }
    audiobookUpdates.addAll(p.state.audiobookUpdates);
    p.state.audiobookConflicts.forEach(
      (String key, String source) =>
          audiobookConflicts.putIfAbsent(key, () => source),
    );
    srtFailed = srtFailed || p.state.srtFailed;
  }
  return _RemoteBookState(
    revision: ok.first.state.revision,
    books: merged.books,
    audiobookOnly: audiobookOnly,
    audiobookRefetch: audiobookRefetch,
    srtAudiobooks: srtAudiobooks,
    srtRefetch: srtRefetch,
    srtFailed: srtFailed,
    sourceFailed: anySourceFailed,
    audiobookUpdates: audiobookUpdates,
    audiobookConflicts: audiobookConflicts,
    bookSources: bookSources,
    srtSources: srtSources,
  );
}

/// [_RemoteBookState] 的内容签名：两份状态签名相同 ⇔ 书架据它画出来的东西相同。
/// 每个状态对象只算一次（[_remoteBookStateSignatures]）。
final Expando<String> _remoteBookStateSignatures = Expando<String>();

String _remoteBookStateSignature(_RemoteBookState? state) {
  if (state == null) return '';
  return _remoteBookStateSignatures[state] ??= jsonEncode(<Object?>[
    state.failed,
    state.srtFailed,
    state.sourceFailed,
    // 归属换了（同一本书改由另一个来源提供）也算变：下载 / 删除走的来源不同。
    (state.bookSources.entries
        .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
        .toList()
      ..sort()),
    (state.srtSources.entries
        .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
        .toList()
      ..sort()),
    <Object?>[
      for (final RemoteBookInfo book in state.books) _remoteBookSignature(book),
    ],
    <String, Object?>{
      for (final MapEntry<String, RemoteBookInfo> e
          in state.audiobookOnly.entries)
        e.key: _remoteBookSignature(e.value),
    },
    <String, Object?>{
      for (final MapEntry<String, RemoteBookInfo> e
          in state.audiobookRefetch.entries)
        e.key: _remoteBookSignature(e.value),
    },
    <Object?>[
      for (final RemoteAudiobookInfo audiobook in state.srtAudiobooks)
        audiobook.toJson(),
    ],
    <String, Object?>{
      for (final MapEntry<String, RemoteAudiobookInfo> e
          in state.srtRefetch.entries)
        e.key: e.value.toJson(),
    },
    state.audiobookUpdates.toList()..sort(),
    state.audiobookConflicts.keys.toList()..sort(),
  ]);
}

/// 线上字段（[RemoteBookInfo.toJson]）之外，再带上本端解析出的下载身份与封面路径。
List<Object?> _remoteBookSignature(RemoteBookInfo book) => <Object?>[
  book.downloadId,
  book.coverPath,
  book.toJson(),
];

/// 有声书下载/导入失败的内部信号：[_downloadRemoteBook] 据此与 EPUB 失败区分，
/// 弹专用提示而非通用「下载失败」。[cause] 是底层真实异常（已记日志）。
class _RemoteAudiobookException implements Exception {
  const _RemoteAudiobookException(this.cause);
  final Object cause;

  @override
  String toString() => '_RemoteAudiobookException: $cause';
}

/// 互联下载编排里「把 host 端听书断点拉回本机」的唯一实现（gap-novelmisc-6：整书下载、
/// 补拉有声书、纯 SRT 有声书下载三处原先各抄一份）。
///
/// 用 host 端真实 key [remoteKey] 拉，写本机进度行 [localKey]（`audiobook_progress`，
/// 与 resume / 播放 / sync sweep 同源）。host 没有记录（updatedAtMs == 0）不写；按 LWW
/// 落地（[AudiobookStateStore.applyPositionIfNewer]：本机已有更新的断点就不盖）；拉取或
/// 落库出错记进 [logSource] 后吞掉——best-effort，绝不阻断主下载。
Future<void> backfillRemoteAudiobookPosition({
  required InterconnectSyncBackend client,
  required FushiDatabase database,
  required String remoteKey,
  required String localKey,
  required String logSource,
}) async {
  try {
    final ({int positionMs, int updatedAtMs}) pos = await client
        .remoteAudiobookPosition(remoteKey);
    if (pos.updatedAtMs <= 0) return;
    await AudiobookStateStore(database).applyPositionIfNewer(
      localKey,
      positionMs: pos.positionMs,
      stampMs: pos.updatedAtMs,
    );
  } catch (e, stack) {
    ErrorLogService.instance.log(logSource, e, stack);
  }
}
