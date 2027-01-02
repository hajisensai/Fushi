// 库结构：来源库 / Mihon / 互联对端 / 系列 / 书架 / 合集 / 墓碑 / cue / SRT / 阅读位置（God 类拆分 2026-08：part+mixin，仓库 reader_fushi
// part 先例；mixin 是真类成员——可被测试子类 override、虚分派正常
// （extension 方案在此翻车过）；私有 mixin 不进公共 API 面。
part of 'database.dart';

/// 一本书在合集域里的几个键：成员行用 [uid]（v83），墓碑与 wire 用对端认得的键。
final class _EpubMemberIdentity {
  _EpubMemberIdentity({
    required String uid,
    required String bookKey,
    required String wireKey,
    required String? alias,
  }) : tombstoneKey = alias ?? wireKey,
       staleMemberKeys = <String>{bookKey, wireKey, ?alias}
         ..removeWhere((String k) => k.isEmpty || k == uid);

  /// 成员墓碑冻结的键（见 [_FushiDbLibrary.collectionMemberTombstoneKeyOf]）。
  final String tombstoneKey;

  /// 同一本书可能还留着的旧成员行键（v83 前的 bookKey、对端透传键）。
  final Set<String> staleMemberKeys;
}

/// [FushiDatabase.removeFromCollectionAutomatically] 的结果。
enum CollectionAutoRemoveResult {
  /// 已移出（写了成员墓碑，合集所有权不变）。
  removed,

  /// 成员行是用户亲手放进来的（`pinned_by_user`），拒绝移出。
  pinned,

  /// 不是这个合集的成员，什么也没做。
  notMember,
}

/// 一条「收养远端主合集成员」请求（[FushiDatabase.adoptRemoteCollectionMember] /
/// [FushiDatabase.adoptRemoteCollectionMembers] 的参数，字段语义见前者）。
final class RemoteCollectionMemberAdoption {
  const RemoteCollectionMemberAdoption({
    required this.name,
    required this.collectionType,
    required this.mediaType,
    required this.remoteEntryKey,
    required this.sortIndex,
    this.localEntryKey,
    this.userIntent = false,
    this.organizerRemovedKeys = const <String, int>{},
  });

  final String name;
  final String collectionType;
  final MediaKind mediaType;
  final String remoteEntryKey;
  final int sortIndex;
  final String? localEntryKey;
  final bool userIntent;

  /// 只在 [userIntent] 时生效：条目键 → 那次 AI 整理自动移出所在运行的结束时刻
  /// （毫秒，见 [FushiDatabase.adoptRemoteCollectionMember]）。
  final Map<String, int> organizerRemovedKeys;

  /// 落成成员行的键：本机有入库行时是本机键，否则是远端占位键。
  String get targetEntryKey => localEntryKey ?? remoteEntryKey;
}

/// 合集的跨端自然键（合集名 + `media_collections.collection_type`）。
typedef MediaCollectionNaturalKey = ({String name, String type});

/// 同步落地对一个合集成员行的写入（[_FushiDbLibrary.writeCollectionItems]）。
typedef CollectionItemWrite = ({
  int collectionId,
  String mediaType,
  String entryKey,
  int sortIndex,
  bool pinnedByUser,
});

mixin _FushiDbLibrary on _$FushiDatabase, _FushiDbTagsSync, _FushiDbMediaLinks {
  // ── media_sources ───────────────────────────────────────────────
  // TODO-817：网络/本地来源库 CRUD。configJson 绝不裸存明文密码（本地恒 NULL，
  // 网络只存凭据引用键，密码本体 M3 才落）。

  /// 插入一条来源，返回自增 id。返回时根注册表已登记这条来源（本地来源的根），紧接着
  /// 写进来的来源下的路径就是 `fushi-src://<id>/…`；库里此前判给别处、本机上落在它根下的
  /// 值同一事务里改判到它名下（[adoptStoredPathsIntoSource]）。
  Future<int> insertMediaSource(MediaSourcesCompanion source) => transaction(
    () async {
      final int id = await into(mediaSources).insert(source);
      final LibraryInsertCapture? capture = LibraryInsertCapture._of(this);
      if (capture != null) await capture._record(await getMediaSourceById(id));
      await adoptStoredPathsIntoSource(this as FushiDatabase, id);
      await (this as FushiDatabase)._noteDefinedRootsChanged(bumpVersion: true);
      return id;
    },
  );

  /// 把来源 [id] 的根（`media_sources.root_path`，本地来源根的定义）改成 [rootPath]：
  /// 来源目录整体搬了家（服务端数据目录换机恢复、布局步骤搬目录）。来源下的文件存的是相对
  /// 来源根的 `fushi-src://<id>/…`，不用动；返回时根注册表已按新根解析（同一事务里接着
  /// 写的路径按新根判），跨进程水位同时抬一次，别的进程按水位重读。
  ///
  /// 根由来源行的 `transport` / `root_path` 定义，改它们只经这里与 [insertMediaSource]（lint
  /// `fushi_source_root_via_registry`）：绕过写入口的改行不通知根注册表，进程内已解析的路径
  /// 仍按旧根解析，直到重开库（BUG-5857）。来源不存在时什么都不写，返回 false。
  Future<bool> relocateMediaSourceRoot(int id, String rootPath) => transaction(
    () async {
      final int changed =
          await (update(mediaSources)..where((t) => t.id.equals(id))).write(
            MediaSourcesCompanion(rootPath: Value<String>(rootPath)),
          );
      if (changed == 0) return false;
      await (this as FushiDatabase)._noteDefinedRootsChanged(bumpVersion: true);
      return true;
    },
  );

  /// 全部来源，按 sortOrder 升序、id 升序（列表稳定排序）。
  Future<List<MediaSourceRow>> getAllMediaSources() =>
      (select(mediaSources)..orderBy([
            (t) => OrderingTerm(expression: t.sortOrder),
            (t) => OrderingTerm(expression: t.id),
          ]))
          .get();

  /// 全部来源 id 的变更流（来源增删时发一次）。内置引擎保留登记要它派生「来源已删的
  /// 完成种子」（BUG-2776，`watchEmbeddedTorrentResumeIds`）。
  Stream<Set<int>> watchMediaSourceIds() =>
      (selectOnly(
        mediaSources,
      )..addColumns(<Expression<Object>>[mediaSources.id])).watch().map(
        (List<TypedResult> rows) => <int>{
          for (final TypedResult row in rows) row.read(mediaSources.id)!,
        },
      );

  /// 按媒体种类（'video' | 'book'）过滤，仍按 sortOrder、id 升序。
  Future<List<MediaSourceRow>> getMediaSourcesByKind(String mediaKind) =>
      (select(mediaSources)
            ..where((t) => t.mediaKind.equals(mediaKind))
            ..orderBy([
              (t) => OrderingTerm(expression: t.sortOrder),
              (t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  /// 按 id 取单条来源（不存在返回 null）。
  Future<MediaSourceRow?> getMediaSourceById(int id) =>
      (select(mediaSources)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// 还指向来源 [sourceId] 的下载订阅数与未整理完的下载任务数（BUG-2755）。
  ///
  /// 删来源前据此决定要不要让用户选迁移目标：FK setNull 会把这些行的
  /// `target_source_id` 静默清空，订阅从此每轮报「目标来源不可用」、在途任务
  /// 整理时报「受管来源不存在」。「未整理完」= 未完成且仍在
  /// [VideoDownloadJobPlacement.targetSourceRebindable]（文件还没落进来源目录）。
  Future<({int subscriptions, int pendingJobs})>
  countVideoDownloadReferencesToSource(int sourceId) async {
    final Expression<int> subscriptionCount = videoDownloadSubscriptions
        .subscriptionId
        .count();
    final TypedResult subscriptionRow =
        await (selectOnly(videoDownloadSubscriptions)
              ..addColumns(<Expression<Object>>[subscriptionCount])
              ..where(
                videoDownloadSubscriptions.targetSourceId.equals(sourceId),
              ))
            .getSingle();
    final Expression<int> jobCount = videoDownloadJobs.jobId.count();
    final TypedResult jobRow =
        await (selectOnly(videoDownloadJobs)
              ..addColumns(<Expression<Object>>[jobCount])
              ..where(_pendingVideoDownloadJobsOfSource(sourceId)))
            .getSingle();
    return (
      subscriptions: subscriptionRow.read(subscriptionCount) ?? 0,
      pendingJobs: jobRow.read(jobCount) ?? 0,
    );
  }

  /// 被下载管线管理的合集 id（任一下载任务或下载订阅指向它）。这类合集的集序
  /// 不是用户写出来的，而是「按集号」派生的（合集同步平手时据此重算，BUG-2941）。
  Future<Set<int>> downloadManagedCollectionIds() async {
    final List<int?> fromJobs =
        await (selectOnly(videoDownloadJobs, distinct: true)
              ..addColumns(<Expression<Object>>[videoDownloadJobs.collectionId])
              ..where(videoDownloadJobs.collectionId.isNotNull()))
            .map((TypedResult r) => r.read(videoDownloadJobs.collectionId))
            .get();
    final List<int?> fromSubscriptions =
        await (selectOnly(videoDownloadSubscriptions, distinct: true)
              ..addColumns(<Expression<Object>>[
                videoDownloadSubscriptions.collectionId,
              ])
              ..where(videoDownloadSubscriptions.collectionId.isNotNull()))
            .map(
              (TypedResult r) =>
                  r.read(videoDownloadSubscriptions.collectionId),
            )
            .get();
    return <int>{
      for (final int? id in <int?>[...fromJobs, ...fromSubscriptions])
        if (id != null) id,
    };
  }

  Expression<bool> _pendingVideoDownloadJobsOfSource(int sourceId) =>
      videoDownloadJobs.targetSourceId.equals(sourceId) &
      videoDownloadJobs.lifecycle
          .equals(VideoDownloadJobLifecycle.completed)
          .not() &
      videoDownloadJobs.targetSourceRebindable;

  /// 正文从没下载过的网络漫画占位行的 uid（[kRemoteMangaIndexMetadata]）。
  Future<Set<String>> mangaIndexPlaceholderUids() async =>
      (await (selectOnly(epubBooks)
                ..addColumns(<Expression<Object>>[epubBooks.uid])
                ..where(
                  epubBooks.sourceMetadata.equals(kRemoteMangaIndexMetadata) &
                      epubBooks.format.equals(BookFormat.manga.dbValue),
                ))
              .map((TypedResult r) => r.read(epubBooks.uid)!)
              .get())
          .toSet();

  /// 占位行 [bookKey] 的正文已经落位：撤掉占位标记，它从此是普通漫画行。别的
  /// `sourceMetadata`（在线描述符、系列声明等）不碰。
  Future<void> clearMangaIndexPlaceholder(String bookKey) =>
      (update(epubBooks)..where(
            (t) =>
                t.bookKey.equals(bookKey) &
                t.sourceMetadata.equals(kRemoteMangaIndexMetadata),
          ))
          .write(
            const EpubBooksCompanion(sourceMetadata: Value<String?>(null)),
          );

  /// 来源 [sourceId] 即将移除：它名下还没下载过的占位行失去唯一能给它内容的地方。没有
  /// 用户数据的直接删（没有正文，留下只是一张永远打不开、还占着书名的卡片）；带着用户
  /// 数据的撤掉占位标记，变回普通的内容缺失行，重新导入同名卷即恢复。
  Future<void> _settleMangaIndexPlaceholders(int sourceId) async {
    final FushiDatabase db = this as FushiDatabase;
    final List<EpubBookRow> rows =
        await (select(epubBooks)..where(
              (t) =>
                  t.sourceId.equals(sourceId) &
                  t.sourceMetadata.equals(kRemoteMangaIndexMetadata),
            ))
            .get();
    final List<String> untouchedKeys = <String>[];
    for (final EpubBookRow row in rows) {
      final bool untouched =
          row.chapterCount == 0 &&
          !await _inUserCollection(row.uid) &&
          await db.canUndoBookInsert(
            row.bookKey,
            uid: row.uid,
            importedAt: row.importedAt,
          );
      if (untouched) {
        untouchedKeys.add(row.bookKey);
      } else {
        await clearMangaIndexPlaceholder(row.bookKey);
      }
    }
    await db.deleteEpubBooks(untouchedKeys);
  }

  /// 书 [bookUid] 是否在用户的合集里：成员是用户亲手放的，或合集不是规则归组器自动建的
  /// （扫描收尾自动按系列归的组不算用户数据，重扫会照样归出来）。
  Future<bool> _inUserCollection(String bookUid) async =>
      await (select(mediaCollectionItems).join(<Join>[
              innerJoin(
                mediaCollections,
                mediaCollections.id.equalsExp(
                  mediaCollectionItems.collectionId,
                ),
              ),
            ])
            ..where(
              mediaCollectionItems.mediaType.equals(MediaKind.epub.dbValue) &
                  mediaCollectionItems.entryKey.equals(bookUid) &
                  (mediaCollectionItems.pinnedByUser |
                      mediaCollections.origin
                          .equals(CollectionOrigin.rule.dbValue)
                          .not()),
            )
            ..limit(1))
          .getSingleOrNull() !=
      null;

  /// 删除来源：依赖 FK onDelete:setNull，归属本来源的 video_books / epub_books
  /// 自动把 source_id 归 NULL（条目保留，不连坐删）。返回删除行数。例外是还没下载过的
  /// 网络漫画占位行，见 [_settleMangaIndexPlaceholders]。
  ///
  /// 保留下来的条目（以及别的来源下、因同根取 id 小者而写成本来源形态的行）里的
  /// `fushi-src://<id>/…` 在同一事务里按去掉本来源后的根重新判根
  /// （[rehomeStoredPathsOfSource]），删完照样解析得到原处的文件。
  ///
  /// BUG-2755：视频下载的订阅与未整理完的任务也经 FK 指向来源。
  /// - [migrateVideoDownloadsTo] 非 null：同一事务里把订阅与未整理完任务改写到
  ///   该来源（必须是另一个视频来源，否则抛 [ArgumentError]，什么都不删）；
  /// - 否则 [disableVideoDownloadSubscriptions] 为 true 时停用这些订阅（FK 随后把
  ///   目标清空），免得它们每轮检查都报「目标来源不可用」。
  ///
  /// [hostRoots] 是改判时用的受管根，缺省取本进程登记的；在库副本上删来源（备份导出裁剪）
  /// 时传那次操作的根表（同 [rehomeStoredPathsOfSource]）。
  Future<int> deleteMediaSource(
    int id, {
    int? migrateVideoDownloadsTo,
    bool disableVideoDownloadSubscriptions = false,
    StorageRootTable? hostRoots,
  }) => transaction(() async {
    final MediaSourceRow? source = await getMediaSourceById(id);
    final int nowAt = DateTime.now().millisecondsSinceEpoch;
    if (migrateVideoDownloadsTo != null) {
      final MediaSourceRow? target = await getMediaSourceById(
        migrateVideoDownloadsTo,
      );
      if (migrateVideoDownloadsTo == id ||
          target == null ||
          target.mediaKind != SourceLibraryKind.video.dbValue) {
        throw ArgumentError.value(
          migrateVideoDownloadsTo,
          'migrateVideoDownloadsTo',
          'must be another video source',
        );
      }
      await (update(
        videoDownloadSubscriptions,
      )..where((t) => t.targetSourceId.equals(id))).write(
        VideoDownloadSubscriptionsCompanion(
          targetSourceId: Value<int?>(migrateVideoDownloadsTo),
          updatedAt: Value<int>(nowAt),
        ),
      );
      await (update(
        videoDownloadJobs,
      )..where((_) => _pendingVideoDownloadJobsOfSource(id))).write(
        VideoDownloadJobsCompanion(
          targetSourceId: Value<int?>(migrateVideoDownloadsTo),
          updatedAt: Value<int>(nowAt),
        ),
      );
    } else if (disableVideoDownloadSubscriptions) {
      await (update(
        videoDownloadSubscriptions,
      )..where((t) => t.targetSourceId.equals(id) & t.enabled)).write(
        VideoDownloadSubscriptionsCompanion(
          enabled: const Value<bool>(false),
          updatedAt: Value<int>(nowAt),
        ),
      );
    }
    await _settleMangaIndexPlaceholders(id);
    if (source != null && source.isPrivate) {
      // 隐私来源：移除来源保留条目，FK 随后把 source_id 清空，条目就不再「属于
      // 隐私来源」。先把每个条目逐一标成作品级私密，用户的「别上排行榜」意图
      // 跟着条目走，不会因为移除来源而突然公开。
      //
      // **有意跨设备**：`is_private` 是设备本地配置（来源只存在于本机），但
      // 来源一移除，它就不再是这份意图的载体——剩下能表达「这些作品别上
      // 排行榜」的只有作品级标记 `media_privacy_flags`，而那份标记按设计搭
      // 标签清单同步到已配对设备（tag_sync.dart：排行榜只有一台上传设备，别处
      // 标的私密必须到得了它）。所以这里写的是会同步的作品级标记，而不是一个
      // 只留在本机的本地标记：后者在上传设备是另一台时等于没藏。用户在 UI 上
      // 被告知的也正是「移除此来源后，这些条目仍保持私密」
      // （media_source_privacy_hint）。要再公开，逐个作品取消私密。
      for (final String bookKey
          in await (selectOnly(epubBooks)
                ..addColumns(<Expression<Object>>[epubBooks.bookKey])
                ..where(epubBooks.sourceId.equals(id)))
              .map((TypedResult r) => r.read(epubBooks.bookKey)!)
              .get()) {
        await setMediaPrivate(TagHostKind.epub, bookKey, true, at: nowAt);
      }
      for (final String bookUid
          in await (selectOnly(videoBooks)
                ..addColumns(<Expression<Object>>[videoBooks.bookUid])
                ..where(videoBooks.sourceId.equals(id)))
              .map((TypedResult r) => r.read(videoBooks.bookUid)!)
              .get()) {
        await setMediaPrivate(TagHostKind.video, bookUid, true, at: nowAt);
      }
      // 音乐：意图落到曲目所在专辑（专辑是音乐唯一的作品级私密宿主；同专辑别的来源
      // 的曲目随之一起私密，宁可多藏）。没有专辑的散曲没有作品级宿主可落，移除来源
      // 后不再私密——音乐来源的隐私说明里写明（media_source_privacy_hint_music）。
      for (final String albumUid
          in await (selectOnly(musicTracks, distinct: true)
                ..addColumns(<Expression<Object>>[musicTracks.albumUid])
                ..where(
                  musicTracks.sourceId.equals(id) &
                      musicTracks.albumUid.isNotNull(),
                ))
              .map((TypedResult r) => r.read(musicTracks.albumUid)!)
              .get()) {
        await setMediaPrivate(
          TagHostKind.musicAlbum,
          albumUid,
          true,
          at: nowAt,
        );
      }
    }
    if (source != null && source.mediaKind == SourceLibraryKind.video.dbValue) {
      // 来源设置可能刚改过还没重扫；FK 清空 sourceId 前保留最终组织选择。
      await (update(videoBooks)..where((t) => t.sourceId.equals(id))).write(
        VideoBooksCompanion(videoGroupingMode: Value(source.videoGroupingMode)),
      );
    }
    if (source != null) {
      await rehomeStoredPathsOfSource(
        this as FushiDatabase,
        source,
        hostRoots: hostRoots,
      );
    }
    final int deleted = await (delete(
      mediaSources,
    )..where((t) => t.id.equals(id))).go();
    await (this as FushiDatabase)._noteDefinedRootsChanged(bumpVersion: true);
    return deleted;
  });

  /// 回写一次扫描结果（媒体数 / 时间 / 失败原因）。
  Future<void> updateMediaSourceScanResult({
    required int id,
    required int mediaCount,
    required DateTime lastScannedAt,
    String? lastScanError,
  }) => (update(mediaSources)..where((t) => t.id.equals(id))).write(
    MediaSourcesCompanion(
      mediaCount: Value(mediaCount),
      lastScannedAt: Value(lastScannedAt),
      lastScanError: Value(lastScanError),
    ),
  );

  /// 统计某来源当前**累计拥有**的媒体条目数（TODO-1036）。
  ///
  /// [mediaCount] 列记的是「上次扫描新增条目数」（去重跳过的已存在书不计），
  /// 不能当总数显示。这里按种类登记的条目落点（[SourceLibraryKind.itemStore]）直接
  /// COUNT 反向指向本来源的行；漫画是 epub_books 中 `format='manga'` 的行（漫画与书是
  /// 不同的 MediaSources 行，sourceId 天然互不污染；format 过滤只是把值域契约显式化）。
  /// 游戏行不带 sourceId：数 `source_entries` 里本来源认领、且仍在库的游戏。
  Future<int> countMediaBySourceId(int sourceId, SourceLibraryKind kind) async {
    final Expression<int> cnt = countAll();
    final Expression<bool> owned;
    final ResultSetImplementation<HasResultSet, Object?> table;
    switch (kind.itemStore) {
      case SourceItemStore.bookRows:
        table = epubBooks;
        owned = epubBooks.sourceId.equals(sourceId);
      case SourceItemStore.mangaRows:
        table = epubBooks;
        owned =
            epubBooks.sourceId.equals(sourceId) &
            epubBooks.format.equals('manga');
      case SourceItemStore.videoRows:
        table = videoBooks;
        owned = videoBooks.sourceId.equals(sourceId);
      case SourceItemStore.musicTracks:
        // 软删的曲目（文件已不在 / 来源被移除）不算。
        table = musicTracks;
        owned =
            musicTracks.sourceId.equals(sourceId) &
            musicTracks.deletedAt.isNull();
      case SourceItemStore.galgameEntries:
        final QueryRow games = await customSelect(
          'SELECT count(DISTINCT g.id) AS n FROM source_entries e '
          'JOIN galgames g ON g.id = e.media_uid '
          "WHERE e.source_id = ? AND e.entry_role = 'primary'",
          variables: <Variable<Object>>[Variable<int>(sourceId)],
          readsFrom: <ResultSetImplementation<HasResultSet, Object?>>{
            sourceEntries,
            galgames,
          },
        ).getSingle();
        return games.read<int>('n');
    }
    final TypedResult row =
        await (selectOnly(table)
              ..where(owned)
              ..addColumns(<Expression<Object>>[cnt]))
            .getSingle();
    return row.read(cnt) ?? 0;
  }

  /// 整列改写来源的 configJson（目前只用于 iOS 书签过期后回写新书签，见
  /// `SourceFolderAccess`）。调用方负责经 `encodeSourceConfig` 白名单编码。
  Future<void> updateMediaSourceConfigJson(int id, String? configJson) =>
      transaction(() async {
        // 使用旧快照刷新的书签不能清掉刚生效的来源锁。
        final MediaSourceRow? source = await getMediaSourceById(id);
        final String? config = source?.isMusicLocked == true
            ? encodeSourceConfig(<String, Object?>{
                ...decodeSourceConfig(configJson),
                kSourceConfigMusicLockedKey: true,
              })
            : configJson;
        await (update(mediaSources)
              ..where(($MediaSourcesTable t) => t.id.equals(id)))
            .write(MediaSourcesCompanion(configJson: Value<String?>(config)));
      });

  /// 更新来源显示名。
  Future<void> updateMediaSourceLabel(int id, String label) =>
      (update(mediaSources)..where((t) => t.id.equals(id))).write(
        MediaSourcesCompanion(label: Value(label)),
      );

  /// 设置来源的隐私开关（v140，`media_sources.is_private`）。只写这一列。
  Future<void> updateMediaSourcePrivate(int id, bool isPrivate) => transaction(
    () async {
      if (!isPrivate && (await getMediaSourceById(id))?.isMusicLocked == true) {
        throw StateError('Locked music source must stay private');
      }
      await (update(mediaSources)
            ..where(($MediaSourcesTable t) => t.id.equals(id)))
          .write(MediaSourcesCompanion(isPrivate: Value<bool>(isPrivate)));
    },
  );

  /// 设置来源的自动扫描开关（v157，`media_sources.auto_scan`）。只写这一列。
  Future<void> updateMediaSourceAutoScan(int id, bool autoScan) =>
      (update(mediaSources)..where((t) => t.id.equals(id))).write(
        MediaSourcesCompanion(autoScan: Value(autoScan)),
      );

  /// 开着自动扫描的来源（启动 / 回前台的自动扫描调度读它），按来源页同一顺序
  /// （sortOrder, id）。
  Future<List<MediaSourceRow>> getAutoScanMediaSources() =>
      (select(mediaSources)
            ..where((t) => t.autoScan.equals(true))
            ..orderBy([
              (t) => OrderingTerm(expression: t.sortOrder),
              (t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  /// 开着隐私开关的来源 id（排行榜 / Bangumi 等出站路径的私密判定读它）。
  Future<Set<int>> privateMediaSourceIds() async => <int>{
    for (final TypedResult r
        in await (selectOnly(mediaSources)
              ..addColumns(<Expression<Object>>[mediaSources.id])
              ..where(mediaSources.isPrivate.equals(true)))
            .get())
      r.read(mediaSources.id)!,
  };

  /// 把来源的排序权重改成 [orderedIds] 里的次序（来源库 UI 拖拽重排后回写，与
  /// [getAllMediaSources] / [getMediaSourcesByKind] 的 orderBy(sortOrder, id) 对齐）。
  /// 只写 sortOrder 列；一次批写、一次提交，读者看不到只排了一半的顺序。
  Future<void> reorderMediaSources(List<int> orderedIds) => batch((Batch b) {
    for (int i = 0; i < orderedIds.length; i++) {
      b.update(
        mediaSources,
        MediaSourcesCompanion(sortOrder: Value<int>(i)),
        where: ($MediaSourcesTable t) => t.id.equals(orderedIds[i]),
      );
    }
  });

  // ── Mihon manga extensions (v63) ───────────────────────────────

  /// [mediaKind] 为 null 时不分片（全量）；传 `'manga'` / `'anime'` 只取该生态
  /// 的仓库（v107，两个生态共用三张表按 media_kind 列分片）。
  Future<List<MangaExtensionStoreRow>> getMangaExtensionStores({
    String? mediaKind,
  }) =>
      (select(mangaExtensionStores)
            ..where(
              (t) => mediaKind == null
                  ? const Constant(true)
                  : t.mediaKind.equals(mediaKind),
            )
            ..orderBy([
              (t) => OrderingTerm(expression: t.sortOrder),
              (t) => OrderingTerm(expression: t.indexUrl),
            ]))
          .get();

  Future<void> upsertMangaExtensionStore(MangaExtensionStoresCompanion store) =>
      into(mangaExtensionStores).insertOnConflictUpdate(store);

  Future<int> deleteMangaExtensionStore(String indexUrl) => (delete(
    mangaExtensionStores,
  )..where((t) => t.indexUrl.equals(indexUrl))).go();

  Future<List<MangaExtensionRow>> getMangaExtensions({String? mediaKind}) =>
      (select(mangaExtensions)
            ..where(
              (t) => mediaKind == null
                  ? const Constant(true)
                  : t.mediaKind.equals(mediaKind),
            )
            ..orderBy([
              (t) => OrderingTerm(expression: t.name),
              (t) => OrderingTerm(expression: t.packageName),
            ]))
          .get();

  Future<MangaExtensionRow?> getMangaExtension(String packageName) => (select(
    mangaExtensions,
  )..where((t) => t.packageName.equals(packageName))).getSingleOrNull();

  Future<void> upsertMangaExtension(MangaExtensionsCompanion extension) =>
      into(mangaExtensions).insertOnConflictUpdate(extension);

  Future<void> setMangaExtensionEnabled(String packageName, bool enabled) =>
      (update(mangaExtensions)..where((t) => t.packageName.equals(packageName)))
          .write(MangaExtensionsCompanion(enabled: Value(enabled)));

  Future<void> deleteMangaExtension(
    String packageName, {
    required bool clearData,
  }) => _writeMangaSourcePreferences(
    () => transaction(() async {
      if (clearData) {
        await (delete(
          mangaSourcePreferences,
        )..where((t) => t.extensionPackage.equals(packageName))).go();
      }
      await (delete(
        mangaOnlineSources,
      )..where((t) => t.extensionPackage.equals(packageName))).go();
      await (delete(
        mangaExtensions,
      )..where((t) => t.packageName.equals(packageName))).go();
    }),
  );

  Future<List<MangaOnlineSourceRow>> getMangaOnlineSources({
    String? mediaKind,
  }) =>
      (select(mangaOnlineSources)
            ..where(
              (t) => mediaKind == null
                  ? const Constant(true)
                  : t.mediaKind.equals(mediaKind),
            )
            ..orderBy([
              (t) =>
                  OrderingTerm(expression: t.pinned, mode: OrderingMode.desc),
              (t) => OrderingTerm(expression: t.sortOrder),
              (t) => OrderingTerm(expression: t.name),
            ]))
          .get();

  Future<void> replaceMangaOnlineSources(
    String packageName,
    Iterable<MangaOnlineSourcesCompanion> sources,
  ) => transaction(() async {
    final List<MangaOnlineSourceRow> previous = await (select(
      mangaOnlineSources,
    )..where((t) => t.extensionPackage.equals(packageName))).get();
    final Map<String, MangaOnlineSourceRow> settings =
        <String, MangaOnlineSourceRow>{
          for (final MangaOnlineSourceRow row in previous) row.sourceId: row,
        };
    await (delete(
      mangaOnlineSources,
    )..where((t) => t.extensionPackage.equals(packageName))).go();
    for (final MangaOnlineSourcesCompanion source in sources) {
      final String? sourceId = source.sourceId.present
          ? source.sourceId.value
          : null;
      final MangaOnlineSourceRow? old = sourceId == null
          ? null
          : settings[sourceId];
      await into(mangaOnlineSources).insert(
        source.copyWith(
          enabled: old == null ? source.enabled : Value(old.enabled),
          pinned: old == null ? source.pinned : Value(old.pinned),
          sortOrder: old == null ? source.sortOrder : Value(old.sortOrder),
        ),
      );
    }
  });

  Future<void> updateMangaOnlineSourceSettings({
    required String extensionPackage,
    required String sourceId,
    bool? enabled,
    bool? pinned,
    int? sortOrder,
  }) =>
      (update(mangaOnlineSources)..where(
            (t) =>
                t.extensionPackage.equals(extensionPackage) &
                t.sourceId.equals(sourceId),
          ))
          .write(
            MangaOnlineSourcesCompanion(
              enabled: enabled == null ? const Value.absent() : Value(enabled),
              pinned: pinned == null ? const Value.absent() : Value(pinned),
              sortOrder: sortOrder == null
                  ? const Value.absent()
                  : Value(sortOrder),
            ),
          );

  // ── manga_source_preferences：唯一真值 + 本连接的读缓存 ──────────────
  // 本表是 Mihon / Aniyomi 源偏好的唯一真值；扩展宿主（桌面 sidecar、Android
  // 原生宿主）的 SharedPreferences 只是按台账（`HostPreferenceSnapshot`）同步的
  // 缓存。每次桥调用（列表、搜索、取流、逐张页图）都要带上整份快照，所以读路径
  // 走本连接内的内存快照，不再每次查库。
  //
  // 失效只挂在下面这一个写闸门上：本表的写入一律经 [_writeMangaSourcePreferences]
  // （守卫 `manga_source_preferences_cache_guard_test.dart` 钉住，新写法绕过闸门
  // 即红）。还原备份覆盖的是库文件、恢复后换一代连接，本连接的缓存随连接一起丢，
  // 不需要也不能在这里失效。

  /// `(extensionPackage, sourceId)` → 按 preferenceKey 排好序的不可变快照。
  final Map<(String, String), List<MangaSourcePreferenceRow>>
  _mangaSourcePreferenceCache =
      <(String, String), List<MangaSourcePreferenceRow>>{};

  /// 每次写闸门开 / 关都加一：读在查库期间若跨过了一次写，结果可能是写之前的
  /// 旧值，这时只返回、不进缓存。
  int _mangaSourcePreferenceGeneration = 0;

  Future<T> _writeMangaSourcePreferences<T>(Future<T> Function() write) async {
    _invalidateMangaSourcePreferenceCache();
    try {
      return await write();
    } finally {
      _invalidateMangaSourcePreferenceCache();
    }
  }

  void _invalidateMangaSourcePreferenceCache() {
    _mangaSourcePreferenceGeneration++;
    _mangaSourcePreferenceCache.clear();
  }

  /// 一个源的偏好快照（按 preferenceKey 排序、不可变）。同一连接上重复读命中内存。
  Future<List<MangaSourcePreferenceRow>> getMangaSourcePreferences(
    String extensionPackage,
    String sourceId,
  ) async {
    final (String, String) key = (extensionPackage, sourceId);
    final List<MangaSourcePreferenceRow>? cached =
        _mangaSourcePreferenceCache[key];
    if (cached != null) return cached;
    final int generation = _mangaSourcePreferenceGeneration;
    final List<MangaSourcePreferenceRow> rows =
        List<MangaSourcePreferenceRow>.unmodifiable(
          await (select(mangaSourcePreferences)
                ..where(
                  (t) =>
                      t.extensionPackage.equals(extensionPackage) &
                      t.sourceId.equals(sourceId),
                )
                ..orderBy([(t) => OrderingTerm(expression: t.preferenceKey)]))
              .get(),
        );
    if (generation == _mangaSourcePreferenceGeneration) {
      _mangaSourcePreferenceCache[key] = rows;
    }
    return rows;
  }

  /// 一次偏好回读的全部值在一个事务里落库：读者要么看到改之前、要么看到改之后的
  /// 整份快照，不会读到一半新一半旧。
  Future<void> upsertMangaSourcePreferences(
    List<MangaSourcePreferencesCompanion> preferences,
  ) => _writeMangaSourcePreferences(
    () => transaction(() async {
      for (final MangaSourcePreferencesCompanion preference in preferences) {
        await into(mangaSourcePreferences).insertOnConflictUpdate(preference);
      }
    }),
  );

  Future<void> clearMangaSourcePreferences(
    String extensionPackage,
    String sourceId,
  ) => _writeMangaSourcePreferences(
    () =>
        (delete(mangaSourcePreferences)..where(
              (t) =>
                  t.extensionPackage.equals(extensionPackage) &
                  t.sourceId.equals(sourceId),
            ))
            .go(),
  );

  Future<List<MangaTrustedSignerRow>> getMangaTrustedSigners() =>
      select(mangaTrustedSigners).get();

  Future<bool> isMangaSignerTrusted(String fingerprint) async =>
      await (select(
        mangaTrustedSigners,
      )..where((t) => t.fingerprint.equals(fingerprint))).getSingleOrNull() !=
      null;

  Future<void> trustMangaSigner(MangaTrustedSignersCompanion signer) =>
      into(mangaTrustedSigners).insertOnConflictUpdate(signer);

  // ── fushi_paired_peers (TODO-1017 阶段1) ────────────────────────
  // 互联 per-peer 授权凭据 CRUD。🔴 token 是敏感凭据（明文列存，方案待定），
  // 绝不写日志、绝不进 sync/backup 明文导出。

  /// 全部已配对对端，按 pairedAtMs 升序（配对先后稳定排序）、id 升序兜底同戳。
  Future<List<FushiPairedPeerRow>> getPairedPeers() =>
      (select(fushiPairedPeers)..orderBy([
            (t) => OrderingTerm(expression: t.pairedAtMs),
            (t) => OrderingTerm(expression: t.id),
          ]))
          .get();

  /// 按 peerId 幂等 upsert（存在则整行更新）。ON CONFLICT 目标必须显式指定
  /// [peerId]（非主键 id）：不指定时 drift 默认按主键 id 冲突，而 upsert 契约是
  /// 按 peerId 认定同一设备（id 自增每次不同），会误撞 peerId UNIQUE 抛错。
  /// 重复配对同一设备只更新其 token / deviceName / lastSeenIp，不新增行。
  Future<void> upsertPairedPeer(FushiPairedPeersCompanion peer) =>
      into(fushiPairedPeers).insert(
        peer,
        onConflict: DoUpdate((_) => peer, target: [fushiPairedPeers.peerId]),
      );

  /// 吊销一台已配对设备（按 peerId 删行），返回删除的行数（0 = 无此对端）。
  Future<int> revokePairedPeer(String peerId) =>
      (delete(fushiPairedPeers)..where((t) => t.peerId.equals(peerId))).go();

  // ── series (TODO-616 A) ─────────────────────────────────────────
  /// 全部系列，按 sortOrder 升序、id 升序（卡片列表稳定排序）。
  Future<List<SeriesRow>> getAllSeries() =>
      (select(series)..orderBy([
            (t) => OrderingTerm(expression: t.sortOrder),
            (t) => OrderingTerm(expression: t.id),
          ]))
          .get();

  /// 新建系列，返回自增 id。createdAt 用当前毫秒戳，sortOrder 默认排到末尾
  /// （现有最大 sortOrder + 1，空表为 0）。
  Future<int> createSeries(String name) => transaction(() async {
    final int nextOrder = await _nextSeriesSortOrder();
    return into(series).insert(
      SeriesCompanion.insert(
        name: name,
        sortOrder: Value(nextOrder),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
  });

  Future<int> _nextSeriesSortOrder() async {
    final SeriesRow? last =
        await (select(series)
              ..orderBy([(t) => OrderingTerm.desc(t.sortOrder)])
              ..limit(1))
            .getSingleOrNull();
    return last == null ? 0 : last.sortOrder + 1;
  }

  /// 改系列名（只写 name 列）。
  Future<void> updateSeriesName(int id, String name) => (update(
    series,
  )..where((t) => t.id.equals(id))).write(SeriesCompanion(name: Value(name)));

  /// 改系列卡片排序权重（拖拽重排后逐行回写，与 [getAllSeries] orderBy 对齐）。
  Future<void> updateSeriesSortOrder(int id, int sortOrder) =>
      (update(series)..where((t) => t.id.equals(id))).write(
        SeriesCompanion(sortOrder: Value(sortOrder)),
      );

  /// 删系列：依赖 FK onDelete:setNull，归属本系列的 shelf_entries 自动把 seriesId
  /// 归 NULL（成员散回书架，不连坐删条目）。返回删除行数。
  Future<int> deleteSeries(int id) =>
      (delete(series)..where((t) => t.id.equals(id))).go();

  // ── shelf_entries (TODO-616 B 排序 + A 归属) ─────────────────────
  /// 取单条目映射行（不存在返回 null）。
  Future<ShelfEntryRow?> getShelfEntry(MediaKind mediaType, String entryKey) =>
      (select(shelfEntries)..where(
            (t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.equals(entryKey),
          ))
          .getSingleOrNull();

  /// 全部映射行（渲染层一次性批量预取，内存 join 三表 + 远端列表，避免 N+1）。
  Future<List<ShelfEntryRow>> getAllShelfEntries() =>
      select(shelfEntries).get();

  /// 某系列下的全部成员映射行。
  Future<List<ShelfEntryRow>> getShelfEntriesBySeries(int seriesId) =>
      (select(shelfEntries)..where((t) => t.seriesId.equals(seriesId))).get();

  /// 拖拽回写排序权重，按需建行：已有行只改 sortOrder（**不动 seriesId**，部分
  /// 更新避免清空已有归属）；无行则插一条 seriesId=NULL 的新行。
  Future<void> upsertShelfOrder(
    MediaKind mediaType,
    String entryKey,
    int sortOrder,
  ) => transaction(() async {
    final int updated =
        await (update(shelfEntries)..where(
              (t) =>
                  t.mediaType.equals(mediaType.dbValue) &
                  t.entryKey.equals(entryKey),
            ))
            .write(ShelfEntriesCompanion(sortOrder: Value(sortOrder)));
    if (updated == 0) {
      await into(shelfEntries).insert(
        ShelfEntriesCompanion.insert(
          mediaType: mediaType.dbValue,
          entryKey: entryKey,
          sortOrder: Value(sortOrder),
        ),
      );
    }
  });

  /// 批量回写排序权重（退出重排页时一次落盘）：单事务内逐条 update-or-insert，
  /// 避免逐条 [upsertShelfOrder] 的 N 次小事务开销。每个三元组
  /// `(mediaType, entryKey, sortOrder)` 语义同 [upsertShelfOrder]（只改 sortOrder
  /// 不动 seriesId，部分更新保归属）。
  Future<void> batchUpsertShelfOrder(
    List<({MediaKind mediaType, String entryKey, int sortOrder})> orders,
  ) => transaction(() async {
    for (final ({MediaKind mediaType, String entryKey, int sortOrder}) o
        in orders) {
      final int updated =
          await (update(shelfEntries)..where(
                (t) =>
                    t.mediaType.equals(o.mediaType.dbValue) &
                    t.entryKey.equals(o.entryKey),
              ))
              .write(ShelfEntriesCompanion(sortOrder: Value(o.sortOrder)));
      if (updated == 0) {
        await into(shelfEntries).insert(
          ShelfEntriesCompanion.insert(
            mediaType: o.mediaType.dbValue,
            entryKey: o.entryKey,
            sortOrder: Value(o.sortOrder),
          ),
        );
      }
    }
  });

  /// 设/清条目归属系列（[seriesId] 为 null = 移出系列）。按需建行；已有行只改
  /// seriesId（**不动 sortOrder**，部分更新避免重置已有排序）。
  Future<void> setSeriesForEntry(
    MediaKind mediaType,
    String entryKey,
    int? seriesId,
  ) => transaction(() async {
    final int updated =
        await (update(shelfEntries)..where(
              (t) =>
                  t.mediaType.equals(mediaType.dbValue) &
                  t.entryKey.equals(entryKey),
            ))
            .write(ShelfEntriesCompanion(seriesId: Value(seriesId)));
    if (updated == 0) {
      await into(shelfEntries).insert(
        ShelfEntriesCompanion.insert(
          mediaType: mediaType.dbValue,
          entryKey: entryKey,
          seriesId: Value(seriesId),
        ),
      );
    }
  });

  /// 幂等删一条目映射行（删 0 行不报错）。四个删书 DAO 方法的 transaction() 体内
  /// 同事务调用（TODO-616 §0🔴3），删 shelf_entry 与删书行真原子。
  Future<int> deleteShelfEntry(MediaKind mediaType, String entryKey) =>
      (delete(shelfEntries)..where(
            (t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.equals(entryKey),
          ))
          .go();

  // v83：migrateShelfEntryKey（远端书下载后 bookKey 漂移改键，TODO-616 §0🔴2）
  // 已删除——epub 域 entryKey 换稳定 uid 后导入时刻定死、不再漂移；且该路径在删
  // 除前已恒 no-op（唯一能建 downloadId 行的写入方早已随 shelf_reorder_page 消亡）。

  // ── media collections (统一合集：Jellyfin 式容器 + 成员引用) ─────────
  /// 合集两张表（media_collections / media_collection_items）的「数据变了」信号：
  /// 任一表写入即 emit（不带数据，消费方自行重载分组映射）。
  ///
  /// 库页的合集折叠映射是页级快照（进页拉一次），写入方却有很多：后台合集同步
  /// （互联 live 端点 / 云 __collections__ 清单）、备份导入、其它页面的合集编辑。
  /// 靠「每个写入路径各自记得通知页面」必然漏——BUG-1699 实证：互联合集同步落库
  /// 后视频页 _collectionsById 停在首帧快照，host 合集恒散卡直到重启。数据层单一
  /// 事件源让任何写入者天然覆盖，无需逐路登记。
  ///
  /// 用手动 [StreamController] + [tableUpdates]，**不用** drift keyed `.watch()`
  /// （取消订阅遗留 `Timer.run` 挂死 widget 测试，BUG-834，同
  /// [watchDashboardDataChanges] 范式）。
  Stream<void> watchCollectionTablesChanged() {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    controller = StreamController<void>(
      onListen: () {
        updatesSub =
            tableUpdates(
              TableUpdateQuery.onAllTables(
                <ResultSetImplementation<dynamic, dynamic>>[
                  mediaCollections,
                  mediaCollectionItems,
                ],
              ),
            ).listen((_) {
              if (!controller.isClosed) controller.add(null);
            });
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  /// 书架上「有哪些书」变了：书（[epubBooks]）或有声书（[srtBooks]）行被插入或删除
  /// （任何导入 / 删除路径）。行内字段更新（进度、读完、改名）不算。
  ///
  /// 书架的分卷归组随映射重载才跑，书列表自己订阅了书集合，映射却没有：BUG-4521
  /// 两卷先后导入后一直是散卡。同 [watchCollectionTablesChanged]：手动
  /// [StreamController] + [tableUpdates]，不用 drift keyed `.watch()`（BUG-834）。
  Stream<void> watchShelfBookSetChanged() {
    late final StreamController<void> controller;
    StreamSubscription<void>? updatesSub;
    controller = StreamController<void>(
      onListen: () {
        updatesSub =
            tableUpdates(
              TableUpdateQuery.allOf(<TableUpdateQuery>[
                for (final ResultSetImplementation<dynamic, dynamic> table
                    in <ResultSetImplementation<dynamic, dynamic>>[
                      epubBooks,
                      srtBooks,
                    ])
                  for (final UpdateKind kind in <UpdateKind>[
                    UpdateKind.insert,
                    UpdateKind.delete,
                  ])
                    TableUpdateQuery.onTable(table, limitUpdateKind: kind),
              ]),
            ).listen((_) {
              if (!controller.isClosed) controller.add(null);
            });
      },
      onCancel: () async {
        await updatesSub?.cancel();
      },
    );
    return controller.stream;
  }

  /// 全部合集，按 sortOrder 升序、id 升序（卡片列表稳定排序，同 [getAllSeries] 范式）。
  Future<List<MediaCollectionRow>> getAllMediaCollections() =>
      (this as FushiDatabase)._runReadOnlySelect(
        select(mediaCollections)..orderBy([
          (t) => OrderingTerm(expression: t.sortOrder),
          (t) => OrderingTerm(expression: t.id),
        ]),
        mediaCollections,
      );

  /// 「加入合集」候选：只列与条目 ([kind], [entryKey]) **同一库页域**的合集
  /// （[CollectionShelfDomain]：书架 / 漫画库 / 视频库 / 游戏库），排序同
  /// [getAllMediaCollections]。
  ///
  /// BUG-2974：合集表不带种类列，「加入合集」弹窗此前直接取全部合集，书的列表里
  /// 混着视频的合集。合集的域由成员推导（任一成员在本域即算本域合集）；epub 成员按
  /// `epub_books.format` 再分书 / 漫画（成员键是 uid，旧行可能仍是 bookKey，两种
  /// 都认）。空合集（无成员、无从归属）不列出。
  Future<List<MediaCollectionRow>> getMediaCollectionsForEntryDomain(
    MediaKind kind,
    String entryKey,
  ) async => getMediaCollectionsInDomain(
    (await collectionShelfDomainResolver())(kind, entryKey),
  );

  /// 成员键 → 库页域的判定（epub 要分书 / 漫画）。漫画键集只查一次，给逐个判一批条目的
  /// 调用方用。
  Future<CollectionShelfDomain Function(MediaKind kind, String entryKey)>
  collectionShelfDomainResolver() async {
    final Set<String> mangaKeys = await _mangaEntryKeys();
    return (MediaKind kind, String entryKey) =>
        collectionShelfDomainOf(kind, isManga: mangaKeys.contains(entryKey));
  }

  /// 属于库页域 [target] 的全部合集（任一成员落在该域即算），排序同
  /// [getAllMediaCollections]；空合集不列出。「加入合集」候选与「管理合集」页共用。
  Future<List<MediaCollectionRow>> getMediaCollectionsInDomain(
    CollectionShelfDomain target,
  ) async {
    final CollectionShelfDomain Function(MediaKind, String) domainOf =
        await collectionShelfDomainResolver();
    final Set<int> inDomain = <int>{};
    for (final MediaCollectionItemRow item in await getAllCollectionItems()) {
      final MediaKind? memberKind = MediaKind.tryParse(item.mediaType);
      if (memberKind == null) continue;
      if (domainOf(memberKind, item.entryKey) == target) {
        inDomain.add(item.collectionId);
      }
    }
    return <MediaCollectionRow>[
      for (final MediaCollectionRow c in await getAllMediaCollections())
        if (inDomain.contains(c.id)) c,
    ];
  }

  /// 本机一个成员都没有的合集（BUG-5889）：合集 id → 成员行数。
  ///
  /// 「本机有」按成员种类查本机条目表：epub = `epub_books`（uid，或下载落地后尚未
  /// 收敛成 uid 的透传 bookKey）、srt = `srt_books.uid`、video =
  /// `video_books.book_uid`、game = `galgames.id`。视频成员只有 `video/` 开头的文件
  /// 派生键才参与判定：媒体服务器 / 在线视频源收养进来的合集（成员键是服务器条目 id
  /// 等，用户库实测 3145 个 Jellyfin 系列 playlist）条目不在任何设备上，不归这一类。成员行存在但一条都查不上 = 这些
  /// 条目只在别的设备上（合集同步对本机没有的条目照抄透传，见
  /// `applyCollectionLocalChanges`）。只看本机条目表，与库页的标签筛选、上锁、折叠
  /// 归属（成员被更小 id 的合集折走）都无关。含本机不认识的成员种类（对端新版本的
  /// 种类）的合集不算：判不了它在不在本机，宁可不报。
  ///
  /// [collectionIds] 非空时只查这些合集（删除确认按单个合集问）。
  Future<Map<int, int>> getCollectionsWithoutLocalMembers({
    Iterable<int>? collectionIds,
  }) async {
    final List<int>? ids = collectionIds?.toSet().toList(growable: false);
    if (ids != null && ids.isEmpty) return const <int, int>{};
    // 每个已知种类一条「本机有这条成员」分支，由 [_localMemberSqlOf] 的穷尽 switch
    // 给出：新增 [MediaKind] 不补判据就编不过，不会悄悄落到 ELSE 0 被当成「只在
    // 其它设备上」。
    final String known = <String>[
      for (final MediaKind k in MediaKind.values) "'${k.dbValue}'",
    ].join(',');
    final String localBranches = <String>[
      for (final MediaKind k in MediaKind.values)
        "WHEN i.media_type = '${k.dbValue}' AND (${_localMemberSqlOf(k)}) THEN 1",
    ].join(' ');
    final Map<int, int> out = <int, int>{};
    Future<void> run(List<int>? chunk) async {
      final List<QueryRow> rows = await customSelect(
        'SELECT i.collection_id AS cid, COUNT(*) AS n FROM media_collection_items i '
        '${chunk == null ? '' : 'WHERE i.collection_id IN (${List<String>.filled(chunk.length, '?').join(',')}) '}'
        'GROUP BY i.collection_id '
        'HAVING SUM(CASE '
        'WHEN i.media_type NOT IN ($known) THEN 1 '
        '$localBranches '
        'ELSE 0 END) = 0',
        variables: <Variable<Object>>[
          if (chunk != null)
            for (final int id in chunk) Variable<int>(id),
        ],
        readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
          mediaCollectionItems,
          epubBooks,
          srtBooks,
          videoBooks,
          galgames,
        },
      ).get();
      for (final QueryRow r in rows) {
        out[r.read<int>('cid')] = r.read<int>('n');
      }
    }

    if (ids == null) {
      await run(null);
    } else {
      for (final List<int> chunk in _chunkForSqlVariables<int>(
        ids,
        _kVideoDeleteChunkSize,
      )) {
        await run(chunk);
      }
    }
    return out;
  }

  /// [getCollectionsWithoutLocalMembers] 里「成员行 `i` 指向的条目在本机」的 SQL
  /// 条件，按成员种类各查本机条目表。
  static String _localMemberSqlOf(MediaKind kind) => switch (kind) {
    // uid，或下载落地后尚未收敛成 uid 的透传 bookKey。
    MediaKind.epub =>
      'EXISTS (SELECT 1 FROM epub_books b '
          "WHERE b.uid = i.entry_key AND b.uid != '') "
          'OR EXISTS (SELECT 1 FROM epub_books b WHERE b.book_key = i.entry_key)',
    MediaKind.srt =>
      'EXISTS (SELECT 1 FROM srt_books s WHERE s.uid = i.entry_key)',
    // 视频只有文件派生的 `video/<文件名>` 键（本机 / 互联对端的文件，
    // [coreSingleVideoBookUid]）才能断言「在别的设备上」；媒体服务器条目 id、
    // 在线视频源集 id 等来源键的条目在服务器 / 源上，不是别的设备的文件——判不了，
    // 当「在」处理（不进只在其它设备上）。
    MediaKind.video =>
      "substr(i.entry_key, 1, 6) <> 'video/' "
          'OR EXISTS (SELECT 1 FROM video_books v WHERE v.book_uid = i.entry_key)',
    MediaKind.game =>
      'EXISTS (SELECT 1 FROM galgames g WHERE g.id = i.entry_key)',
  };

  /// 漫画格式 epub 行的成员键（uid 与旧 bookKey 都收），供按域分书 / 漫画。
  Future<Set<String>> _mangaEntryKeys() async {
    final Set<String> mangaKeys = <String>{};
    for (final EpubBookRow row in await (select(
      epubBooks,
    )..where((t) => t.format.equals(BookFormat.manga.dbValue))).get()) {
      if (row.uid.isNotEmpty) mangaKeys.add(row.uid);
      mangaKeys.add(row.bookKey);
    }
    return mangaKeys;
  }

  /// 负 id 是视频库叠加出来、还没落库的虚拟合集（BUG-5601）：经
  /// [VirtualCollectionHooks] 读登记表，不查库。
  Future<MediaCollectionRow?> getMediaCollectionById(int id) {
    if (id < 0) {
      final int? real = VirtualCollectionHooks.materializedIdOf?.call(id);
      if (real == null) {
        return Future<MediaCollectionRow?>.value(
          VirtualCollectionHooks.rowOf?.call(id),
        );
      }
      id = real;
    }
    return (select(
      mediaCollections,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  /// 绑定/清除合集的 AniList 系列 id（schema v45，字幕批量下载用）。[anilistId] 为 null
  /// 时清除绑定（回退合集名现解析）。
  Future<void> setMediaCollectionAnilistId(int id, int? anilistId) =>
      _writableCollectionId(id).then(
        (int id) =>
            (update(mediaCollections)..where((t) => t.id.equals(id))).write(
              MediaCollectionsCompanion(anilistId: Value<int?>(anilistId)),
            ),
      );

  /// 更新系列（合集）级音轨偏好（schema v52，恢复同系列音轨记忆）。[audioTrackId]
  /// 为 null 时清除（加载回退各集 per-book / libmpv 默认）。
  Future<void> updateMediaCollectionAudioTrackId(
    int id,
    String? audioTrackId,
  ) => _writableCollectionId(id).then(
    (int id) => (update(mediaCollections)..where((t) => t.id.equals(id))).write(
      MediaCollectionsCompanion(audioTrackId: Value<String?>(audioTrackId)),
    ),
  );

  /// 更新系列（合集）级字幕调轴（音画延迟毫秒，schema v52，恢复同系列调轴记忆）。
  /// [delayMs] 为 null 时清除（加载回退各集 per-book / 0）。
  Future<void> updateMediaCollectionSubtitleDelayMs(int id, int? delayMs) =>
      _writableCollectionId(id).then(
        (int id) =>
            (update(mediaCollections)..where((t) => t.id.equals(id))).write(
              MediaCollectionsCompanion(subtitleDelayMs: Value<int?>(delayMs)),
            ),
      );

  /// 更新系列（合集）级**副字幕**独立调轴（毫秒，schema v86，TODO-2837，同系列
  /// 副轨调轴记忆）。[delayMs] 为 null 时清除（加载回退各集 per-book；两层都
  /// null = 副字幕跟随主字幕调轴）。
  Future<void> updateMediaCollectionSecondarySubtitleDelayMs(
    int id,
    int? delayMs,
  ) => _writableCollectionId(id).then(
    (int id) => (update(mediaCollections)..where((t) => t.id.equals(id))).write(
      MediaCollectionsCompanion(secondarySubtitleDelayMs: Value<int?>(delayMs)),
    ),
  );

  /// 更新系列（合集）级默认字幕语言代码（`ja` / `en` …，schema v91）。
  /// [language] 为 null 时清除（加载回退视频内容语言链 `resolveContentLanguage`，
  /// 绝不是 ja）。
  Future<void> updateMediaCollectionSubtitleLanguage(
    int id,
    String? language,
  ) => _writableCollectionId(id).then(
    (int id) => (update(mediaCollections)..where((t) => t.id.equals(id))).write(
      MediaCollectionsCompanion(subtitleLanguage: Value<String?>(language)),
    ),
  );

  /// 更新系列（合集）级偏好的字幕版本组键（`subtitle_version_groups.dart` 的
  /// 分组键，schema v89）。[releaseGroup] 为 null 时清除（加载走默认选轨）。
  Future<void> updateMediaCollectionSubtitleReleaseGroup(
    int id,
    String? releaseGroup,
  ) => _writableCollectionId(id).then(
    (int id) => (update(mediaCollections)..where((t) => t.id.equals(id))).write(
      MediaCollectionsCompanion(
        subtitleReleaseGroup: Value<String?>(releaseGroup),
      ),
    ),
  );

  /// 设 / 清整部作品的默认内容语言（schema v189）。只写合集这一行：成员没有自己的
  /// 语言时读取侧继承（[WorkContentLanguages]），成员已设的值不动。[language] 为 null
  /// = 清除；清除同样推进戳，才能跨端胜过对端的旧值。
  ///
  /// 戳按 [localSyncStampAfter] 推进：同一毫秒内连改两次、或同步来过一个略快的戳时，
  /// 用户这次改动仍然是最新的。
  Future<void> updateMediaCollectionContentLanguage(
    int id,
    String? language, {
    int? nowMs,
  }) => _writableCollectionId(id).then(
    (int id) => transaction(() async {
      final MediaCollectionRow? row = await getMediaCollectionById(id);
      if (row == null) return;
      await setMediaCollectionContentLanguageState(
        id,
        language: language,
        updatedAtMs: localSyncStampAfter(
          row.contentLanguageUpdatedAt ?? 0,
          nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }),
  );

  /// 同步应用 / 合集合并拆分专用：把作品级内容语言与它的戳原样落库（不写 now）。
  Future<void> setMediaCollectionContentLanguageState(
    int id, {
    required String? language,
    required int? updatedAtMs,
  }) {
    final String tag = language?.trim() ?? '';
    return (update(
      mediaCollections,
    )..where((t) => t.id.equals(_persistedCollectionId(id)))).write(
      MediaCollectionsCompanion(
        contentLanguage: Value<String?>(tag.isEmpty ? null : tag),
        contentLanguageUpdatedAt: Value<int?>(updatedAtMs),
      ),
    );
  }

  /// 成员从 [source] 搬进 / 拆进 [targetId]（合并、按季拆分、改派）时把作品级内容语言
  /// 带过去，否则这些成员会悄悄失去继承值。目标自己设过（含设过又清掉）的不动。
  Future<void> carryCollectionContentLanguage({
    required int targetId,
    required MediaCollectionRow source,
  }) => carryCollectionContentLanguageToAll(<int>[targetId], source: source);

  /// [carryCollectionContentLanguage] 的批量版：一条语句，与目标个数无关。
  Future<void> carryCollectionContentLanguageToAll(
    Iterable<int> targetIds, {
    required MediaCollectionRow source,
  }) async {
    if (source.contentLanguage == null) return;
    final Set<int> targets = <int>{
      for (final int id in targetIds) _persistedCollectionId(id),
    }..remove(source.id);
    if (targets.isEmpty) return;
    await (update(mediaCollections)..where(
          (t) => t.id.isInKeys(targets) & t.contentLanguageUpdatedAt.isNull(),
        ))
        .write(
          MediaCollectionsCompanion(
            contentLanguage: Value<String?>(source.contentLanguage),
            contentLanguageUpdatedAt: Value<int?>(
              source.contentLanguageUpdatedAt,
            ),
          ),
        );
  }

  /// 新建一个合集，规则见 [createMediaCollections]；要建多个就直接用它，不在循环里逐个调
  /// 本方法（lint `fushi_batch_db_writes`）。
  Future<int> createMediaCollection(
    String name, {
    String collectionType = 'collection',
    CollectionOrigin origin = CollectionOrigin.user,
    String? organizeKey,
    int? createdAt,
  }) async => (await createMediaCollections(<MediaCollectionDraft>[
    MediaCollectionDraft(
      name,
      collectionType: collectionType,
      origin: origin,
      organizeKey: organizeKey,
      createdAt: createdAt,
    ),
  ])).single;

  /// 新建 [drafts] 这些合集，返回与 [drafts] 同序的 id：一个事务，查重、清墓碑、插入各
  /// 一次，与个数无关；监听者收到一次变更。
  ///
  /// - 已存在同 `(name, collectionType)` 行的复用其 id，绝不再造重复自然键行（否则同名
  ///   两行让合集同步引擎每轮判不一致永不收敛）；同一批里重复的也只建一行。复用时**不**改
  ///   来源 / 分组键 / 目录（已有合集的来源归它自己）；
  /// - sortOrder 按给定顺序排末尾（现有最大 +1，空表 0）；
  /// - 清同自然键的合集级删除墓碑（重建 = 撤销删除，仿插书清书墓碑 [insertEpubBook]
  ///   一律）；不清成员墓碑——成员重加走 [addAllToCollections] 逐键清。
  Future<List<int>> createMediaCollections(
    List<MediaCollectionDraft> drafts,
  ) async {
    if (drafts.isEmpty) return const <int>[];
    return transaction(() async {
      final Set<String> names = <String>{
        for (final MediaCollectionDraft d in drafts) d.name,
      };
      Map<(String, String), int> ids = await _collectionIdsByNaturalKey(names);
      final Map<(String, String), MediaCollectionDraft> missing =
          <(String, String), MediaCollectionDraft>{};
      for (final MediaCollectionDraft d in drafts) {
        if (!ids.containsKey(d.naturalKey)) {
          missing.putIfAbsent(d.naturalKey, () => d);
        }
      }
      if (missing.isNotEmpty) {
        final Map<String, Set<String>> namesByType = <String, Set<String>>{};
        for (final (String name, String type) in missing.keys) {
          (namesByType[type] ??= <String>{}).add(name);
        }
        for (final MapEntry<String, Set<String>> e in namesByType.entries) {
          await _clearCollectionDeletionTombstones(e.value, e.key);
        }
        final int now = DateTime.now().millisecondsSinceEpoch;
        int order = await _nextMediaCollectionSortOrder();
        await batch(
          (Batch b) =>
              b.insertAll(mediaCollections, <MediaCollectionsCompanion>[
                for (final MediaCollectionDraft d in missing.values)
                  MediaCollectionsCompanion.insert(
                    name: d.name,
                    collectionType: Value(d.collectionType),
                    sortOrder: Value(order++),
                    createdAt: d.createdAt ?? now,
                    origin: Value(d.origin.dbValue),
                    organizeKey: Value(d.organizeKey),
                    sourceFolderPath: Value<StoredPath?>(d.sourceFolderPath),
                  ),
              ]),
        );
        ids = await _collectionIdsByNaturalKey(names);
      }
      return <int>[
        for (final MediaCollectionDraft d in drafts) ids[d.naturalKey]!,
      ];
    });
  }

  /// `(name, collectionType)` → 合集 id；历史重名取 id 最小行，与
  /// [getMediaCollectionByNaturalKey] 同一方向。
  Future<Map<(String, String), int>> _collectionIdsByNaturalKey(
    Set<String> names,
  ) async {
    final Map<(String, String), int> ids = <(String, String), int>{};
    for (final TypedResult r
        in await (selectOnly(mediaCollections)
              ..addColumns(<Expression<Object>>[
                mediaCollections.id,
                mediaCollections.name,
                mediaCollections.collectionType,
              ])
              ..where(mediaCollections.name.isInKeys(names))
              ..orderBy(<OrderingTerm>[OrderingTerm.asc(mediaCollections.id)]))
            .get()) {
      ids.putIfAbsent((
        r.read(mediaCollections.name)!,
        r.read(mediaCollections.collectionType)!,
      ), () => r.read(mediaCollections.id)!);
    }
    return ids;
  }

  /// 用户接手整理器管着的合集（schema v124，spec §5.1）：`ai` / `rule` → `user`，
  /// 永不回退。用户写入口（加减成员、改名、手动排序、合并）都经这里；整理器、同步、
  /// 扫描等自动路径传 `userIntent: false` 绕开。已是 `user` / `folder` 的不动。
  ///
  /// 走类型化 update：drift 只在真改到行时才发 media_collections 变更通知；
  /// `customUpdate(updates: …)` 不论改没改都通知，已是 `user` 的合集每次加成员 /
  /// 手动排序都会白白排一轮合集同步。
  Future<void> _claimCollectionForUser(int id) =>
      _claimCollectionsForUser(<int>[id]);

  Future<void> _claimCollectionsForUser(Iterable<int> ids) =>
      (update(mediaCollections)..where(
            (t) =>
                t.id.isInKeys(ids) &
                t.origin.isInKeys(<String>[
                  CollectionOrigin.ai.dbValue,
                  CollectionOrigin.rule.dbValue,
                ]),
          ))
          .write(
            MediaCollectionsCompanion(
              origin: Value<String>(CollectionOrigin.user.dbValue),
            ),
          );

  /// 写整理身份（同步应用端 / 整理器专用）：来源、分组键、别名原样落库。
  Future<void> setMediaCollectionOrganizeState(
    int id, {
    required CollectionOrigin origin,
    required String? organizeKey,
    required Set<String> organizeAliases,
  }) =>
      (update(
        mediaCollections,
      )..where((t) => t.id.equals(_persistedCollectionId(id)))).write(
        MediaCollectionsCompanion(
          origin: Value(origin.dbValue),
          organizeKey: Value(organizeKey),
          organizeAliases: Value(encodeOrganizeAliases(organizeAliases)),
        ),
      );

  /// 合并时让目标合集吸收 [source] 的分组身份（spec §8.3）：源的键与别名并进目标
  /// 别名；目标还没有键时取两者里的规范键。必须在删源合集**之前**调——删除墓碑上
  /// 的键落在某个活合集的别名里，才不会被读成「用户拒绝」。
  Future<void> absorbOrganizeIdentity({
    required int targetId,
    required MediaCollectionRow source,
  }) => transaction(() async {
    final MediaCollectionRow? target = await getMediaCollectionById(targetId);
    if (target == null) return;
    final Set<String> sourceAliases = decodeOrganizeAliases(
      source.organizeAliases,
    );
    if (source.organizeKey == null && sourceAliases.isEmpty) return;
    final ({String? key, Set<String> aliases}) merged = mergeOrganizeIdentity(
      keyA: target.organizeKey,
      aliasesA: decodeOrganizeAliases(target.organizeAliases),
      keyB: source.organizeKey,
      aliasesB: sourceAliases,
    );
    // 目标已有自己的键时保持它为主键（展示与刮削都跟着它），源键只进别名。
    final String? key = target.organizeKey ?? merged.key;
    await (update(mediaCollections)..where((t) => t.id.equals(targetId))).write(
      MediaCollectionsCompanion(
        organizeKey: Value(key),
        organizeAliases: Value(
          encodeOrganizeAliases(
            <String>{...merged.aliases, if (merged.key != null) merged.key!}
              ..remove(key),
          ),
        ),
      ),
    );
  });

  Future<int> _nextMediaCollectionSortOrder() async {
    final MediaCollectionRow? last =
        await (select(mediaCollections)
              ..orderBy([(t) => OrderingTerm.desc(t.sortOrder)])
              ..limit(1))
            .getSingleOrNull();
    return last == null ? 0 : last.sortOrder + 1;
  }

  /// 改合集名（改 name 列 + 维护跨端合集同步墓碑）。
  ///
  /// 跨端合集是成员/合集**并集**同步：只改 name 而不给旧自然键写合集级墓碑、不清新
  /// 键哨兵，会让「改一次名」在全网多出一个旧名副本永不自愈（旧名在对端并集里复活）。
  /// 故改名事务 = 改 name + 旧 (oldName,type) 清墓碑后写哨兵（同 deleteMediaCollection，
  /// 让对端删掉旧名副本）+ 清新 (name,type) 哨兵墓碑（同 createMediaCollection，
  /// 让新名不被自己旧删除墓碑秒杀）。改成同名(no-op)或目标 id 不存在时不动墓碑。
  Future<void> renameMediaCollection(
    int id,
    String name, {
    bool userIntent = true,
  }) => _writableCollectionId(id).then(
    (int id) => transaction(() async {
      if (userIntent) await _claimCollectionForUser(id);
      final MediaCollectionRow? col = await getMediaCollectionById(id);
      if (col == null || col.name == name) {
        await (update(mediaCollections)..where((t) => t.id.equals(id))).write(
          MediaCollectionsCompanion(name: Value(name)),
        );
        return;
      }
      final String oldName = col.name;
      final String type = col.collectionType;
      // 成员墓碑跟着合集走：「用户移出过 X」是对这个合集的表态，改个名不该把它忘掉
      // （否则改名后 AI 整理 / 同步并集会把移出过的成员放回来）。只搬成员行，不搬
      // 合集级哨兵；新名下已有同一成员的墓碑时取较新的 deletedAt。
      final List<CollectionMemberTombstoneRow> carried =
          await (select(collectionMemberTombstones)..where(
                (t) =>
                    t.collectionName.equals(oldName) &
                    t.collectionType.equals(type) &
                    t.mediaType
                        .equals(FushiDatabase.collectionTombstoneSentinel)
                        .not(),
              ))
              .get();
      await (update(mediaCollections)..where((t) => t.id.equals(id))).write(
        MediaCollectionsCompanion(name: Value(name)),
      );
      for (final CollectionMemberTombstoneRow m in carried) {
        if (m.entryKey.isEmpty) continue;
        final CollectionMemberTombstoneRow? existing =
            await (select(collectionMemberTombstones)..where(
                  (t) =>
                      t.collectionName.equals(name) &
                      t.collectionType.equals(type) &
                      t.mediaType.equals(m.mediaType) &
                      t.entryKey.equals(m.entryKey),
                ))
                .getSingleOrNull();
        if (existing != null && existing.deletedAt >= m.deletedAt) continue;
        await upsertCollectionMemberTombstone(
          collectionName: name,
          collectionType: type,
          mediaType: m.mediaType,
          entryKey: m.entryKey,
          deletedAt: m.deletedAt,
        );
      }
      // 旧 (oldName, type)：清其全部墓碑，只留合集级哨兵（镜像删除，让对端删旧名副本）。
      await (delete(collectionMemberTombstones)..where(
            (t) =>
                t.collectionName.equals(oldName) &
                t.collectionType.equals(type),
          ))
          .go();
      await upsertCollectionMemberTombstone(
        collectionName: oldName,
        collectionType: type,
        mediaType: FushiDatabase.collectionTombstoneSentinel,
        entryKey: FushiDatabase.collectionTombstoneSentinel,
        deletedAt: DateTime.now().millisecondsSinceEpoch,
      );
      // 新 (name, type)：清其合集级哨兵墓碑（否则新名会被自己旧删除墓碑秒杀）。
      await (delete(collectionMemberTombstones)..where(
            (t) =>
                t.collectionName.equals(name) &
                t.collectionType.equals(type) &
                t.mediaType.equals(FushiDatabase.collectionTombstoneSentinel) &
                t.entryKey.equals(FushiDatabase.collectionTombstoneSentinel),
          ))
          .go();
    }),
  );

  /// 改合集卡排序权重（拖拽重排后逐行回写）。
  Future<void> updateMediaCollectionSortOrder(int id, int sortOrder) =>
      _writableCollectionId(id).then(
        (int id) => (update(mediaCollections)..where((t) => t.id.equals(id)))
            .write(MediaCollectionsCompanion(sortOrder: Value(sortOrder))),
      );

  /// 设/清自定义封面成员（null = 回到自动推导）。
  Future<void> updateMediaCollectionCover(int id, String? coverSource) =>
      _writableCollectionId(id).then(
        (int id) => (update(mediaCollections)..where((t) => t.id.equals(id)))
            .write(MediaCollectionsCompanion(coverSource: Value(coverSource))),
      );

  /// 设/清**合集自有**封面图路径（[MediaCollections.coverPath]，schema v61）。
  ///
  /// 与 [updateMediaCollectionCover] 是两回事：那个记「借哪个成员的封面」，这个记
  /// 合集自己那张图的绝对路径。null = 清掉、回落成员借用链。
  /// **只写 media_collections 一行**——不碰任何 [VideoBooks] 成员（BUG-1211）。
  Future<void> updateMediaCollectionCoverPath(int id, StoredPath? coverPath) =>
      _writableCollectionId(id).then(
        (int id) => (update(mediaCollections)..where((t) => t.id.equals(id)))
            .write(MediaCollectionsCompanion(coverPath: Value(coverPath))),
      );

  /// 私密 / 上锁合集（v122 `media_privacy_flags` / v171 `media_locked_flags`）的
  /// 成员离开它之前，把私密 / 上锁落到成员自己身上（fail-closed）。成员的私密 /
  /// 上锁原本只是「在合集里」继承来的：合集被删 / 合并解散 / 按季或按 AniDB 作品
  /// 拆走 / 成员被移出时，继承随成员关系一起消失，那部作品就会在下一轮排行榜上传、
  /// Bangumi 推送里静默变回公开，或者在库里突然露出来——其中 AniDB 拆分是刮削后台
  /// 自动做的，用户根本没表达过「公开」。取消只认用户在作品自己的隐私分级上改回去。
  /// 合集本身两样都没有时什么都不做；成员已有的不重写（不推进时钟）。
  Future<void> _carryCollectionPrivacyToMembers(
    int collectionId,
    Iterable<({String mediaType, String entryKey})> leaving,
  ) async {
    final String collectionKey = collectionTagEntryKey(collectionId);
    final bool private = await isMediaPrivate(
      TagHostKind.collection,
      collectionKey,
    );
    final bool locked = await isMediaLocked(
      TagHostKind.collection,
      collectionKey,
    );
    if (!private && !locked) return;
    final int now = DateTime.now().millisecondsSinceEpoch;
    final List<({String mediaType, String entryKey})> members = leaving.toList(
      growable: false,
    );
    // EPUB 成员键 v83 起是 uid，私密 / 上锁标记键是 bookKey：一次换算完。
    final Map<String, String> bookKeyOf =
        await resolveEpubBookKeysForMembers(<String>[
          for (final (:String mediaType, :String entryKey) in members)
            if (mediaType == MediaKind.epub.dbValue) entryKey,
        ]);
    for (final (:String mediaType, :String entryKey) in members) {
      final MediaKind? kind = MediaKind.tryParse(mediaType);
      // 对端未知种类：本机没有对应宿主、也没有出站路径，无从落标记。
      if (kind == null) continue;
      // 反查不上 = 透传行（原值本就是 bookKey），照抄。
      final String hostKey = kind == MediaKind.epub
          ? (bookKeyOf[entryKey] ?? entryKey)
          : entryKey;
      final TagHostKind host = tagHostKindOfMediaKind(kind);
      if (private && !await isMediaPrivate(host, hostKey)) {
        await setMediaPrivate(host, hostKey, true, at: now);
      }
      if (locked && !await isMediaLocked(host, hostKey)) {
        await setMediaLocked(host, hostKey, true, at: now);
      }
    }
  }

  /// 删合集：显式先删本合集全部成员引用行、再删合集（不依赖 FK cascade，测试/生产
  /// 一致；绝不删条目本身）。返回删除的合集行数。同事务写合集级删除墓碑（空哨兵行，
  /// schema v40 防对端并集同步复活），并清本合集残留成员墓碑（合集已删，成员墓碑
  /// 无意义；留着会误杀日后重建同名合集时对端的成员）。
  ///
  /// [deletedAt]（缺省 now）：合集级墓碑时刻。整理收敛在同步基线推进后删败方时传
  /// 「严格晚于基线」的值——同毫秒的墓碑会被下一轮判成旧闻（v124）。
  ///
  /// [linksMovedTo]：本合集被并进 / 整体搬进的另一个合集 id，作品图谱连接改挂到
  /// 那里；缺省（或目标不存在）= 连接随合集一起删。
  ///
  /// [organizeMerged]：整理器把它并进别的合集时传 true（删除哨兵记下「并掉」，不算
  /// 用户拒绝这个分组）。
  ///
  /// [userIntent]（默认 true）：用户删的整理器合集，删除哨兵记下它的分组键集合（主键 +
  /// 吸收过的别名）= 用户拒绝了这个分组，任何设备上的 AI 都不再建。自动路径（刮削拆分、
  /// 导入清理…）删合集不是用户表态，传 false 只写普通删除墓碑、不记键。
  Future<int> deleteMediaCollection(
    int id, {
    int? deletedAt,
    bool organizeMerged = false,
    bool userIntent = true,
    int? linksMovedTo,
  }) => _writableCollectionId(id).then(
    (int id) => transaction(() async {
      final MediaCollectionRow? col = await getMediaCollectionById(id);
      // 作品图谱：给了 [linksMovedTo]（本合集被并进 / 整体搬进的合集）就先把连着本合集
      // 的连接改挂过去；必须在 [_dropMediaCollectionRow] 之前——它会物理删掉以本合集
      // 为端点的全部连接（没改挂的那些随合集删，BUG-5457 / BUG-5462）。
      if (linksMovedTo != null &&
          linksMovedTo != id &&
          await getMediaCollectionById(linksMovedTo) != null) {
        await retargetMediaLinks(
          from: (
            kind: MediaLinkKind.videoCollection,
            key: collectionTagEntryKey(id),
          ),
          to: (
            kind: MediaLinkKind.videoCollection,
            key: collectionTagEntryKey(linksMovedTo),
          ),
        );
      }
      await _carryCollectionPrivacyToMembers(
        id,
        <({String mediaType, String entryKey})>[
          for (final MediaCollectionItemRow m in await getCollectionItems(id))
            (mediaType: m.mediaType, entryKey: m.entryKey),
        ],
      );
      await (delete(
        mediaCollectionItems,
      )..where((t) => t.collectionId.equals(id))).go();
      final int deleted = await _dropMediaCollectionRow(id);
      if (col != null && deleted > 0) {
        await (delete(collectionMemberTombstones)..where(
              (t) =>
                  t.collectionName.equals(col.name) &
                  t.collectionType.equals(col.collectionType),
            ))
            .go();
        await upsertCollectionMemberTombstone(
          collectionName: col.name,
          collectionType: col.collectionType,
          mediaType: FushiDatabase.collectionTombstoneSentinel,
          entryKey: FushiDatabase.collectionTombstoneSentinel,
          deletedAt: deletedAt ?? DateTime.now().millisecondsSinceEpoch,
          // v124：带上分组键——键若已被别的活合集吸收（合并）就只是去向记录，
          // 否则就是用户拒绝了这个分组（spec §5.2）。
          organizeKey: organizeMerged || userIntent
              ? _deadOrganizeKeySet(col)
              : null,
          organizeMerged: organizeMerged,
        );
      }
      return deleted;
    }),
  );

  /// 某合集全部成员，按 sortIndex 升序、entryKey 升序、mediaType 升序（稳定播放/
  /// 展示序）。
  ///
  /// 三段排序键**恰好等于表的成员身份**（复合主键 `(collectionId, mediaType,
  /// entryKey)` 去掉已被 where 钉死的 collectionId）→ 全序，无并列。
  ///
  /// 末位 mediaType 段是**防御性**的，诚实说明其份量：只排到 entryKey 时，同一合集
  /// 里同 entryKey 的两个不同 mediaType 行（entryKey 是各域裸串——epub=bookKey /
  /// video=bookUid / game=galgames.id，命名空间不交叉是约定、不是 DB 约束）在
  /// sortIndex 也碰撞的情况下，次序就交给了查询计划。当前计划走复合主键索引扫描、
  /// 恰好已经是 mediaType 升序，所以补这一段**今天不改变任何可观测行为**——也因此
  /// 没有能检测其删除的行为测试，别为它编一个假绿守卫。写出来的理由是
  /// [reorderCollectionItems] 拿本查询的结果当槽位基准并**冻结**成永久的致密
  /// sortIndex：喂给冻结操作的读不该依赖计划的巧合。
  ///
  /// 负 id（虚拟合集，BUG-5601）经 [VirtualCollectionHooks] 给出叠加里的成员，同一排序。
  Future<List<MediaCollectionItemRow>> getCollectionItems(int collectionId) {
    if (collectionId < 0) {
      final int? real = VirtualCollectionHooks.materializedIdOf?.call(
        collectionId,
      );
      if (real != null) return getCollectionItems(real);
      return Future<List<MediaCollectionItemRow>>.value(
        VirtualCollectionHooks.itemsOf?.call(collectionId) ??
            const <MediaCollectionItemRow>[],
      );
    }
    return (select(mediaCollectionItems)
          ..where((t) => t.collectionId.equals(collectionId))
          ..orderBy([
            (t) => OrderingTerm(expression: t.sortIndex),
            (t) => OrderingTerm(expression: t.entryKey),
            (t) => OrderingTerm(expression: t.mediaType),
          ]))
        .get();
  }

  /// [collectionIds] 各自的成员行（一条查询），组内排序同 [getCollectionItems]；没有成员
  /// 的合集不出现。负 id（虚拟合集）仍逐个走 [getCollectionItems] 的叠加。
  Future<Map<int, List<MediaCollectionItemRow>>> getItemsOfCollections(
    Iterable<int> collectionIds,
  ) async {
    final Set<int> ids = collectionIds.toSet();
    final Map<int, List<MediaCollectionItemRow>> out =
        <int, List<MediaCollectionItemRow>>{};
    final List<int> stored = ids.where((int id) => id >= 0).toList();
    if (stored.isNotEmpty) {
      for (final MediaCollectionItemRow row
          in await (select(mediaCollectionItems)
                ..where((t) => t.collectionId.isInKeys(stored))
                ..orderBy([
                  (t) => OrderingTerm(expression: t.collectionId),
                  (t) => OrderingTerm(expression: t.sortIndex),
                  (t) => OrderingTerm(expression: t.entryKey),
                  (t) => OrderingTerm(expression: t.mediaType),
                ]))
              .get()) {
        out
            .putIfAbsent(row.collectionId, () => <MediaCollectionItemRow>[])
            .add(row);
      }
    }
    for (final int id in ids.where((int id) => id < 0)) {
      final List<MediaCollectionItemRow> rows = await getCollectionItems(id);
      if (rows.isNotEmpty) out[id] = rows;
    }
    return out;
  }

  /// 视频库（`video_books`）里每条视频的**主合集名**：bookUid → 它所在的 id 最小的
  /// 现存合集的名字（最早建立的那个，一般就是下载 / 导入时自动建的作品合集）。
  /// 不在任何合集里的视频不出现。
  ///
  /// 过滤、连表与分组全在 SQL 侧做，只把「库里每条视频一行」拷回调用方 isolate。
  /// 设置 → 存储页曾为此整表读 [getAllCollectionItems] + [getAllMediaCollections]
  /// 到 UI isolate 再内存过滤——用户库 85k 成员行（几乎全是已不在视频库里的
  /// `video` 成员）/ 3k 合集，真正用得上的只有几百行（BUG-5536）。
  Future<Map<String, String>> videoBookPrimaryCollectionNames() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT g.entry_key AS entry_key, c.name AS name '
      'FROM (SELECT i.entry_key AS entry_key, '
      'MIN(i.collection_id) AS collection_id '
      'FROM media_collection_items i '
      'JOIN video_books v ON v.book_uid = i.entry_key '
      'JOIN media_collections c0 ON c0.id = i.collection_id '
      'WHERE i.media_type = ? '
      'GROUP BY i.entry_key) g '
      'JOIN media_collections c ON c.id = g.collection_id',
      variables: <Variable<Object>>[Variable<String>(MediaKind.video.dbValue)],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        mediaCollectionItems,
        mediaCollections,
        videoBooks,
      },
    ).get();
    return <String, String>{
      for (final QueryRow r in rows)
        r.read<String>('entry_key'): r.read<String>('name'),
    };
  }

  /// 全部合集成员行（一次查询，供渲染层内存分组算组内 sortIndex，替代逐合集
  /// [getCollectionItems] 的 N+1）。按 collectionId、sortIndex、entryKey、mediaType
  /// 升序，与 [getCollectionItems] 同口径（含末位 mediaType 的全序兜底）——同一
  /// collectionId 的行连续且组内有序，调用方按
  /// [MediaCollectionItemRow.collectionId] 分组即等价于逐合集查。
  Future<List<MediaCollectionItemRow>> getAllCollectionItems() =>
      (this as FushiDatabase)._runReadOnlySelect(
        select(mediaCollectionItems)..orderBy([
          (t) => OrderingTerm(expression: t.collectionId),
          (t) => OrderingTerm(expression: t.sortIndex),
          (t) => OrderingTerm(expression: t.entryKey),
          (t) => OrderingTerm(expression: t.mediaType),
        ]),
        mediaCollectionItems,
      );

  /// 只取 [kinds] 这几种条目的合集成员行，排序同 [getAllCollectionItems]。书架 /
  /// 游戏页按自己的条目种类分组用，不读别的种类（媒体服务器镜像的播放列表成员
  /// 可达数万行）。
  Future<List<MediaCollectionItemRow>> getCollectionItemsOfKinds(
    Set<MediaKind> kinds,
  ) =>
      (select(mediaCollectionItems)
            ..where(
              (t) => t.mediaType.isInKeys(<String>[
                for (final MediaKind k in kinds) k.dbValue,
              ]),
            )
            ..orderBy([
              (t) => OrderingTerm(expression: t.collectionId),
              (t) => OrderingTerm(expression: t.sortIndex),
              (t) => OrderingTerm(expression: t.entryKey),
              (t) => OrderingTerm(expression: t.mediaType),
            ]))
          .get();

  /// 「至少含一部库内视频（`video_books` 行）」的合集 id，作子查询用（不出库）。
  JoinedSelectStatement<HasResultSet, dynamic> _libraryVideoCollectionIds() =>
      selectOnly(mediaCollectionItems, distinct: true)
        ..addColumns(<Expression<Object>>[mediaCollectionItems.collectionId])
        ..where(
          mediaCollectionItems.mediaType.equals(MediaKind.video.dbValue) &
              mediaCollectionItems.entryKey.isInQuery(
                selectOnly(videoBooks)
                  ..addColumns(<Expression<Object>>[videoBooks.bookUid]),
              ),
        );

  /// 含库内视频的合集的**全部**成员行（含这些合集里的书 / 别的条目，「成员数按
  /// 合集全部成员计」的判据照常成立），排序同 [getAllCollectionItems]。
  ///
  /// 只按库内视频回答问题的调用方（追踪的未关联清单、来源刮削计划）用它代替
  /// 全表：成员不是库内视频的合集对它们没有贡献。媒体服务器同步来的播放列表
  /// 成员可达数万行，从前每次都整表复制进调用方 isolate，启动期间被反复触发，
  /// 整段时间掉帧。
  Future<List<MediaCollectionItemRow>> getCollectionItemsOfLibraryVideos() =>
      (select(mediaCollectionItems)
            ..where(
              (t) => t.collectionId.isInQuery(_libraryVideoCollectionIds()),
            )
            ..orderBy([
              (t) => OrderingTerm(expression: t.collectionId),
              (t) => OrderingTerm(expression: t.sortIndex),
              (t) => OrderingTerm(expression: t.entryKey),
              (t) => OrderingTerm(expression: t.mediaType),
            ]))
          .get();

  /// [videoUids] 这些视频自己的成员行（不含同合集里的别的条目），排序同
  /// [getAllCollectionItems]。
  Future<List<MediaCollectionItemRow>> getMembershipsOfVideos(
    Set<String> videoUids,
  ) async => videoUids.isEmpty
      ? const <MediaCollectionItemRow>[]
      : await (select(mediaCollectionItems)
              ..where(
                (t) =>
                    t.mediaType.equals(MediaKind.video.dbValue) &
                    t.entryKey.isInKeys(videoUids.toList(growable: false)),
              )
              ..orderBy([
                (t) => OrderingTerm(expression: t.collectionId),
                (t) => OrderingTerm(expression: t.sortIndex),
                (t) => OrderingTerm(expression: t.entryKey),
              ]))
            .get();

  /// 含 [videoUids] 中任一视频的合集的**全部**成员行（无序）。逐本处理的调用方
  /// （自动封面刮削一次一本）只为手上这几部问「是不是多成员合集的子篇」，不必
  /// 读含库内视频的全部合集。按块查，免得撞 SQLite 变量上限。
  Future<List<MediaCollectionItemRow>> getCollectionItemsOfVideos(
    Iterable<String> videoUids,
  ) async {
    final List<String> uids = videoUids.toSet().toList();
    final Set<int> ids = <int>{};
    for (int i = 0; i < uids.length; i += 500) {
      final List<String> chunk = uids.sublist(
        i,
        i + 500 < uids.length ? i + 500 : uids.length,
      );
      ids.addAll(
        await (selectOnly(mediaCollectionItems, distinct: true)
              ..addColumns(<Expression<Object>>[
                mediaCollectionItems.collectionId,
              ])
              ..where(
                mediaCollectionItems.mediaType.equals(MediaKind.video.dbValue) &
                    mediaCollectionItems.entryKey.isInKeys(chunk),
              ))
            .map((TypedResult r) => r.read(mediaCollectionItems.collectionId)!)
            .get(),
      );
    }
    final List<int> idList = ids.toList();
    final List<MediaCollectionItemRow> rows = <MediaCollectionItemRow>[];
    for (int i = 0; i < idList.length; i += 500) {
      final List<int> chunk = idList.sublist(
        i,
        i + 500 < idList.length ? i + 500 : idList.length,
      );
      rows.addAll(
        await (select(
          mediaCollectionItems,
        )..where((t) => t.collectionId.isInKeys(chunk))).get(),
      );
    }
    return rows;
  }

  /// [getCollectionItemsOfLibraryVideos] 那些合集的行，排序同
  /// [getAllMediaCollections]。
  Future<List<MediaCollectionRow>> getCollectionsOfLibraryVideos() =>
      (select(mediaCollections)
            ..where((t) => t.id.isInQuery(_libraryVideoCollectionIds()))
            ..orderBy([
              (t) => OrderingTerm(expression: t.sortOrder),
              (t) => OrderingTerm(expression: t.id),
            ]))
          .get();

  /// `'<mediaType>|<entryKey>'` → 该条目所属的**最小** collectionId（折叠归属：库网格
  /// 里一条目折进 id 最小的合集卡；其余合集卡照常显示、详情页照常含该条目）。单查询
  /// GROUP BY MIN 避免 N+1。
  ///
  /// [kinds] 给了就只算这几种条目（各种类互不影响：键里带 mediaType，MIN 按
  /// (mediaType, entryKey) 分组）。书架 / 游戏页只问自己那几种，不必把媒体服务器
  /// 镜像的数万条视频成员也搬进 Dart。
  Future<Map<String, int>> getPrimaryCollectionIdByEntry({
    Set<MediaKind>? kinds,
  }) async {
    final List<String> types = <String>[
      for (final MediaKind k in kinds ?? const <MediaKind>{}) k.dbValue,
    ];
    final List<QueryRow> rows = await customSelect(
      'SELECT media_type, entry_key, MIN(collection_id) AS cid '
      'FROM media_collection_items '
      '${kinds == null ? '' : 'WHERE media_type IN ($sqlKeyRows) '}'
      'GROUP BY media_type, entry_key',
      variables: <Variable<Object>>[if (kinds != null) sqlKeyParameter(types)],
      readsFrom: {mediaCollectionItems},
    ).get();
    return <String, int>{
      for (final QueryRow r in rows)
        '${r.read<String>('media_type')}|${r.read<String>('entry_key')}': r
            .read<int>('cid'),
    };
  }

  /// [kind] 条目的折叠主归属（与 [getPrimaryCollectionIdByEntry] 同口径的
  /// MIN(collection_id)）及其在主合集里的组内 sortIndex，一条查询、每条目一行。
  ///
  /// 视频库要给远端主机的视频（不在本机 `video_books`）也按合集归组，不能只按本机
  /// 条目收窄；但它只要「主合集 + 组内序」，不必把整张成员表（再加一遍整表
  /// GROUP BY）搬进 Dart。键形同 [getPrimaryCollectionIdByEntry]。
  Future<Map<String, ({int collectionId, int sortIndex})>>
  getPrimaryCollectionMembershipOfKind(MediaKind kind) async {
    final List<QueryRow> rows = await customSelect(
      'SELECT i.entry_key, i.collection_id, i.sort_index '
      'FROM ('
      '  SELECT entry_key, MIN(collection_id) AS cid '
      '  FROM media_collection_items WHERE media_type = ? '
      '  GROUP BY entry_key'
      ') p '
      'JOIN media_collection_items i '
      '  ON i.collection_id = p.cid '
      ' AND i.media_type = ? '
      ' AND i.entry_key = p.entry_key',
      variables: <Variable<Object>>[
        Variable<String>(kind.dbValue),
        Variable<String>(kind.dbValue),
      ],
      readsFrom: {mediaCollectionItems},
    ).get();
    return <String, ({int collectionId, int sortIndex})>{
      for (final QueryRow r in rows)
        kind.compositeKey(r.read<String>('entry_key')): (
          collectionId: r.read<int>('collection_id'),
          sortIndex: r.read<int>('sort_index'),
        ),
    };
  }

  /// 写入前把合集 id 解析成真合集 id：负 id（虚拟合集，BUG-5601）先物化。给按 id
  /// 派生落盘路径的写入口（自设封面文件名等）在写文件**之前**拿到真 id。
  Future<int> writableCollectionId(int id) => _writableCollectionId(id);

  /// 手排过（`order_updated_at > 0`）的合集 → 现有成员最大 `sort_index`。媒体服务器
  /// 剧名临时分组（BUG-5601）把还没落库的集接在这之后，与收养的
  /// [_nextCollectionSortIndex] 同口径；没手排过的合集不在结果里。
  Future<Map<int, int>> maxSortIndexOfManuallyOrderedCollections() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT i.collection_id AS cid, MAX(i.sort_index) AS top '
      'FROM media_collection_items i '
      'JOIN media_collections c ON c.id = i.collection_id '
      'WHERE c.order_updated_at > 0 '
      'GROUP BY i.collection_id',
      readsFrom: {mediaCollections, mediaCollectionItems},
    ).get();
    return <int, int>{
      for (final QueryRow r in rows) r.read<int>('cid'): r.read<int>('top'),
    };
  }

  /// 本机视频（`video_books` 行）自己的合集成员行（每部视频在各合集里的那一行，
  /// 不含合集里别的成员）。视频库的目录合集策略只改本机视频的归属，喂它这些行
  /// 与喂整张成员表结果相同。
  Future<List<MediaCollectionItemRow>> getLibraryVideoMemberRows() =>
      (select(mediaCollectionItems)
            ..where(
              (t) =>
                  t.mediaType.equals(MediaKind.video.dbValue) &
                  t.entryKey.isInQuery(
                    selectOnly(videoBooks)
                      ..addColumns(<Expression<Object>>[videoBooks.bookUid]),
                  ),
            )
            ..orderBy([
              (t) => OrderingTerm(expression: t.collectionId),
              (t) => OrderingTerm(expression: t.sortIndex),
              (t) => OrderingTerm(expression: t.entryKey),
            ]))
          .get();

  /// 首页 dashboard 专用：**只为本机库里还存在的条目**（视频 / EPUB / SRT 书 /
  /// 游戏）一次查出折叠归属主合集（与 [getPrimaryCollectionIdByEntry] 同口径的
  /// MIN(collection_id)）及其在该主合集里的组内 sortIndex。
  ///
  /// 为什么不直接 [getPrimaryCollectionIdByEntry] + [getAllCollectionItems]：两者
  /// 都是全表物化。成员表可以远大于本机库——在线源 / 播放列表合集会把成百上千个
  /// 本机并不存在的集数挂进成员表（实测开发库 3160 个合集、84,735 行成员，本机
  /// 视频只有 216 个），首页为了几十张卡把八万多行跨 isolate 搬进 Dart 再建两张
  /// Map，单这两步就是 640–950 ms，正是首屏「内容出来得慢」的大头。这里先在
  /// SQL 侧按本机条目收窄，再按主键 (collection_id, media_type, entry_key) 回查
  /// sortIndex，结果行数 = 本机已入合集的条目数。
  ///
  /// EPUB 成员键 v83 起是 `epub_books.uid`，旧行可能仍是 bookKey，两种都收。
  /// 键形同 [getPrimaryCollectionIdByEntry]：`'<mediaType>|<entryKey>'`。
  Future<Map<String, ({int collectionId, int sortIndex})>>
  getLocalPrimaryCollectionMembership() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT i.media_type, i.entry_key, i.collection_id, i.sort_index '
      'FROM ('
      '  SELECT media_type, entry_key, MIN(collection_id) AS cid '
      '  FROM media_collection_items '
      "  WHERE (media_type = 'video' "
      '         AND entry_key IN (SELECT book_uid FROM video_books)) '
      "     OR (media_type = 'epub' "
      "         AND (entry_key IN (SELECT uid FROM epub_books WHERE uid != '') "
      '              OR entry_key IN (SELECT book_key FROM epub_books))) '
      "     OR (media_type = 'srt' "
      '         AND entry_key IN (SELECT uid FROM srt_books)) '
      "     OR (media_type = 'game' "
      '         AND entry_key IN (SELECT CAST(id AS TEXT) FROM galgames)) '
      '  GROUP BY media_type, entry_key'
      ') p '
      'JOIN media_collection_items i '
      '  ON i.collection_id = p.cid '
      ' AND i.media_type = p.media_type '
      ' AND i.entry_key = p.entry_key',
      readsFrom: {
        mediaCollectionItems,
        videoBooks,
        epubBooks,
        srtBooks,
        galgames,
      },
    ).get();
    return <String, ({int collectionId, int sortIndex})>{
      for (final QueryRow r in rows)
        '${r.read<String>('media_type')}|${r.read<String>('entry_key')}': (
          collectionId: r.read<int>('collection_id'),
          sortIndex: r.read<int>('sort_index'),
        ),
    };
  }

  Future<int> _nextCollectionSortIndex(int collectionId) async =>
      (await _nextCollectionSortIndexes(<int>[collectionId]))[collectionId]!;

  /// [collectionIds] 各自的尾插位置（现有最大 sortIndex +1，空合集 0）。
  Future<Map<int, int>> _nextCollectionSortIndexes(
    Iterable<int> collectionIds,
  ) async {
    final Expression<int> top = mediaCollectionItems.sortIndex.max();
    final Map<int, int> next = <int, int>{
      for (final int id in collectionIds) id: 0,
    };
    for (final TypedResult r
        in await (selectOnly(mediaCollectionItems)
              ..addColumns(<Expression<Object>>[
                mediaCollectionItems.collectionId,
                top,
              ])
              ..where(mediaCollectionItems.collectionId.isInKeys(next.keys))
              ..groupBy(<Expression<Object>>[
                mediaCollectionItems.collectionId,
              ]))
            .get()) {
      next[r.read(mediaCollectionItems.collectionId)!] = r.read(top)! + 1;
    }
    return next;
  }

  /// 持久化合集专用书键映射。首次有效绑定是 canonical，不抢占其它存量书。
  Future<void> setCollectionBookAlias(String localUid, String remoteKey) =>
      transaction(() async {
        if (localUid.isEmpty || remoteKey.isEmpty) return;
        final EpubBookRow? book = await (select(
          epubBooks,
        )..where((t) => t.uid.equalsIndexedKey(localUid))).getSingleOrNull();
        if (book == null) return;
        await customUpdate(
          'DELETE FROM collection_book_aliases WHERE NOT EXISTS '
          '(SELECT 1 FROM epub_books b '
          "WHERE b.uid = collection_book_aliases.local_uid AND b.uid != '')",
          updates: {collectionBookAliases},
        );
        await into(collectionBookAliases).insert(
          CollectionBookAliasesCompanion.insert(
            localUid: localUid,
            remoteKey: remoteKey,
          ),
          mode: InsertMode.insertOrIgnore,
        );
        final CollectionBookAliasRow? bound =
            await (select(collectionBookAliases)..where(
                  (t) =>
                      t.localUid.equals(localUid) &
                      t.remoteKey.equals(remoteKey),
                ))
                .getSingleOrNull();
        if (bound != null && remoteKey != localUid) {
          await _promoteEpubCollectionPassthroughInTx(
            uid: localUid,
            wireKeys: <String>{remoteKey},
          );
        }
      });

  /// 单本 EPUB 入库或建立别名后，把合集成员表与自定义封面来源中同一本书的 wire 透传键
  /// 升格成本机 `uid`；若同一合集已同时存在 `uid` 行则合并 `pinnedByUser` 并删冗余行。
  Future<int> _promoteEpubCollectionPassthroughInTx({
    required String uid,
    required Iterable<String> wireKeys,
  }) async {
    if (uid.isEmpty) return 0;
    final Set<String> keys = <String>{
      for (final String k in wireKeys)
        if (k.isNotEmpty && k != uid) k,
    };
    if (keys.isEmpty) return 0;
    final List<MediaCollectionItemRow> passthroughRows =
        await (select(mediaCollectionItems)
              ..where(
                (t) =>
                    t.mediaType.equals(MediaKind.epub.dbValue) &
                    t.entryKey.isInKeys(keys),
              )
              ..orderBy([
                (t) => OrderingTerm(expression: t.collectionId),
                (t) => OrderingTerm(expression: t.sortIndex),
                (t) => OrderingTerm(expression: t.entryKey),
              ]))
            .get();
    int changed = 0;
    if (passthroughRows.isNotEmpty) {
      final Map<int, List<MediaCollectionItemRow>> byCollection =
          <int, List<MediaCollectionItemRow>>{};
      for (final MediaCollectionItemRow row in passthroughRows) {
        byCollection
            .putIfAbsent(row.collectionId, () => <MediaCollectionItemRow>[])
            .add(row);
      }
      for (final MapEntry<int, List<MediaCollectionItemRow>> entry
          in byCollection.entries) {
        await _mergeEpubCollectionPassthroughGroupInTx(
          collectionId: entry.key,
          targetUid: uid,
          passthroughRows: entry.value,
        );
        changed += entry.value.length;
      }
    }
    final Set<String> oldCoverSources = <String>{
      for (final String k in keys) MediaKind.epub.compositeKey(k),
    };
    final List<MediaCollectionRow> coverMatches = await (select(
      mediaCollections,
    )..where((t) => t.coverSource.isInKeys(oldCoverSources))).get();
    if (coverMatches.isNotEmpty) {
      await (update(mediaCollections)..where(
            (t) => t.id.isInKeys(<int>[
              for (final MediaCollectionRow c in coverMatches) c.id,
            ]),
          ))
          .write(
            MediaCollectionsCompanion(
              coverSource: Value<String?>(MediaKind.epub.compositeKey(uid)),
            ),
          );
    }
    return changed;
  }

  /// 在同一个合集内把若干指向 [targetUid] 的 EPUB 透传成员行合并到 `targetUid`：
  /// 目标不存在时继承最早透传行的 `sortIndex`，目标已存在时仅按或提升 `pinnedByUser`，
  /// 最后删掉冗余旧键行。
  Future<void> _mergeEpubCollectionPassthroughGroupInTx({
    required int collectionId,
    required String targetUid,
    required List<MediaCollectionItemRow> passthroughRows,
  }) async {
    if (passthroughRows.isEmpty) return;
    final List<MediaCollectionItemRow> sorted =
        List<MediaCollectionItemRow>.of(passthroughRows)..sort((a, b) {
          final int s = a.sortIndex.compareTo(b.sortIndex);
          return s != 0 ? s : a.entryKey.compareTo(b.entryKey);
        });
    final MediaCollectionItemRow? existing =
        await (select(mediaCollectionItems)..where(
              (t) =>
                  t.collectionId.equals(collectionId) &
                  t.mediaType.equals(MediaKind.epub.dbValue) &
                  t.entryKey.equals(targetUid),
            ))
            .getSingleOrNull();
    final bool mergedPinned =
        (existing?.pinnedByUser ?? false) ||
        sorted.any((MediaCollectionItemRow r) => r.pinnedByUser);
    if (existing == null) {
      await into(mediaCollectionItems).insert(
        MediaCollectionItemsCompanion.insert(
          collectionId: collectionId,
          mediaType: MediaKind.epub.dbValue,
          entryKey: targetUid,
          sortIndex: Value<int>(sorted.first.sortIndex),
          pinnedByUser: Value<bool>(mergedPinned),
        ),
        mode: InsertMode.insertOrIgnore,
      );
    } else if (mergedPinned && !existing.pinnedByUser) {
      await (update(mediaCollectionItems)..where(
            (t) =>
                t.collectionId.equals(collectionId) &
                t.mediaType.equals(MediaKind.epub.dbValue) &
                t.entryKey.equals(targetUid),
          ))
          .write(
            const MediaCollectionItemsCompanion(
              pinnedByUser: Value<bool>(true),
            ),
          );
    }
    final Set<String> oldKeys = <String>{
      for (final MediaCollectionItemRow r in sorted)
        if (r.entryKey != targetUid) r.entryKey,
    };
    if (oldKeys.isNotEmpty) {
      await (delete(mediaCollectionItems)..where(
            (t) =>
                t.collectionId.equals(collectionId) &
                t.mediaType.equals(MediaKind.epub.dbValue) &
                t.entryKey.isInKeys(oldKeys),
          ))
          .go();
    }
  }

  /// 全库幂等自愈：把 `media_collection_items` 里已可在本地解析到 `epub_books.uid`
  /// 的滞留 EPUB 透传键（`book_key` / 别名 `remote_key` / 在线漫画远端键）升格为
  /// `uid` 并去重（`cover_source` 同理）。稳态时先做只读 SQL 检查，无滞留行直接返回
  /// `0`（不开写事务、不发 `tableUpdates`）。
  Future<int> reconcileEpubCollectionMemberKeys() async {
    final ({
      Map<({int collectionId, String targetUid}), List<MediaCollectionItemRow>>
      groups,
      Map<int, String> coverUpdates,
    })
    probe = await _loadEpubCollectionReconcilePlan();
    if (probe.groups.isEmpty && probe.coverUpdates.isEmpty) return 0;

    return transaction(() async {
      final ({
        Map<
          ({int collectionId, String targetUid}),
          List<MediaCollectionItemRow>
        >
        groups,
        Map<int, String> coverUpdates,
      })
      plan = await _loadEpubCollectionReconcilePlan();
      int changed = 0;
      for (final MapEntry<
            ({int collectionId, String targetUid}),
            List<MediaCollectionItemRow>
          >
          entry
          in plan.groups.entries) {
        await _mergeEpubCollectionPassthroughGroupInTx(
          collectionId: entry.key.collectionId,
          targetUid: entry.key.targetUid,
          passthroughRows: entry.value,
        );
        changed += entry.value.length;
      }
      for (final MapEntry<int, String> cover in plan.coverUpdates.entries) {
        await (update(
          mediaCollections,
        )..where((t) => t.id.equals(cover.key))).write(
          MediaCollectionsCompanion(coverSource: Value<String?>(cover.value)),
        );
      }
      return changed;
    });
  }

  Future<
    ({
      Map<({int collectionId, String targetUid}), List<MediaCollectionItemRow>>
      groups,
      Map<int, String> coverUpdates,
    })
  >
  _loadEpubCollectionReconcilePlan() async {
    final String epubType = MediaKind.epub.dbValue;
    final List<QueryRow> directRows = await customSelect(
      'SELECT mci.collection_id, mci.entry_key, mci.sort_index, '
      '       mci.pinned_by_user, '
      '       COALESCE(eb_alias.uid, eb_direct.uid) AS target_uid '
      'FROM media_collection_items mci '
      'LEFT JOIN collection_book_aliases cba '
      '  ON cba.remote_key = mci.entry_key '
      'LEFT JOIN epub_books eb_alias '
      "  ON eb_alias.uid = cba.local_uid AND eb_alias.uid <> '' "
      'LEFT JOIN epub_books eb_direct '
      "  ON eb_direct.book_key = mci.entry_key AND eb_direct.uid <> '' "
      'WHERE mci.media_type = ?1 '
      '  AND COALESCE(eb_alias.uid, eb_direct.uid) IS NOT NULL '
      '  AND mci.entry_key <> COALESCE(eb_alias.uid, eb_direct.uid) '
      'ORDER BY mci.collection_id, mci.sort_index, mci.entry_key',
      variables: <Variable<Object>>[Variable<String>(epubType)],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        mediaCollectionItems,
        collectionBookAliases,
        epubBooks,
      },
    ).get();

    final Map<
      ({int collectionId, String targetUid}),
      List<MediaCollectionItemRow>
    >
    groups =
        <
          ({int collectionId, String targetUid}),
          List<MediaCollectionItemRow>
        >{};
    final Set<(int, String)> seenItems = <(int, String)>{};
    for (final QueryRow r in directRows) {
      final int cid = r.read<int>('collection_id');
      final String entryKey = r.read<String>('entry_key');
      final String targetUid = r.read<String>('target_uid');
      if (targetUid.isEmpty || entryKey == targetUid) continue;
      seenItems.add((cid, entryKey));
      groups
          .putIfAbsent((
            collectionId: cid,
            targetUid: targetUid,
          ), () => <MediaCollectionItemRow>[])
          .add(
            MediaCollectionItemRow(
              collectionId: cid,
              mediaType: epubType,
              entryKey: entryKey,
              sortIndex: r.read<int>('sort_index'),
              pinnedByUser: r.read<bool>('pinned_by_user'),
            ),
          );
    }

    final List<QueryRow> onlineMangaBooks = await customSelect(
      'SELECT book_key, uid, source_metadata FROM epub_books '
      "WHERE uid <> '' AND source_metadata LIKE '%hibiki-online-manga%'",
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{epubBooks},
    ).get();
    final Map<String, String> onlineUidByWireKey = <String, String>{};
    for (final QueryRow r in onlineMangaBooks) {
      final String bookKey = r.read<String>('book_key');
      final String uid = r.read<String>('uid');
      final String? meta = r.readNullable<String>('source_metadata');
      final String wireKey = collectionBookWireKey(
        bookKey: bookKey,
        sourceMetadata: meta,
      );
      if (wireKey.isNotEmpty && wireKey != bookKey && wireKey != uid) {
        onlineUidByWireKey.putIfAbsent(wireKey, () => uid);
      }
    }
    if (onlineUidByWireKey.isNotEmpty) {
      final List<String> wireKeys = onlineUidByWireKey.keys.toList();
      const int chunkSize = 500;
      for (int i = 0; i < wireKeys.length; i += chunkSize) {
        final List<String> chunk = wireKeys.sublist(
          i,
          i + chunkSize > wireKeys.length ? wireKeys.length : i + chunkSize,
        );
        final List<MediaCollectionItemRow> rows =
            await (select(mediaCollectionItems)..where(
                  (t) =>
                      t.mediaType.equals(epubType) & t.entryKey.isInKeys(chunk),
                ))
                .get();
        for (final MediaCollectionItemRow row in rows) {
          if (seenItems.contains((row.collectionId, row.entryKey))) continue;
          final String? targetUid = onlineUidByWireKey[row.entryKey];
          if (targetUid == null ||
              targetUid.isEmpty ||
              row.entryKey == targetUid) {
            continue;
          }
          seenItems.add((row.collectionId, row.entryKey));
          groups
              .putIfAbsent((
                collectionId: row.collectionId,
                targetUid: targetUid,
              ), () => <MediaCollectionItemRow>[])
              .add(row);
        }
      }
    }

    final Map<int, String> coverUpdates = <int, String>{};
    final String epubPrefix = '$epubType|';
    final List<MediaCollectionRow> coverRows = await (select(
      mediaCollections,
    )..where((t) => t.coverSource.like('$epubPrefix%'))).get();
    if (coverRows.isNotEmpty) {
      final List<String> rawKeys = <String>{
        for (final MediaCollectionRow c in coverRows)
          if (c.coverSource != null &&
              c.coverSource!.length > epubPrefix.length)
            c.coverSource!.substring(epubPrefix.length),
      }.toList();
      if (rawKeys.isNotEmpty) {
        final Set<String> validUids = <String>{};
        final Map<String, String> uidByAlias = <String, String>{};
        final Map<String, String> uidByBookKey = <String, String>{};
        const int chunkSize = 500;
        for (int i = 0; i < rawKeys.length; i += chunkSize) {
          final List<String> chunk = rawKeys.sublist(
            i,
            i + chunkSize > rawKeys.length ? rawKeys.length : i + chunkSize,
          );
          for (final String u
              in await (selectOnly(epubBooks)
                    ..addColumns([epubBooks.uid])
                    ..where(epubBooks.uid.isInIndexedKeys(chunk)))
                  .map((r) => r.read(epubBooks.uid)!)
                  .get()) {
            validUids.add(u);
          }
          for (final QueryRow r in await customSelect(
            'SELECT cba.remote_key, eb.uid '
            'FROM collection_book_aliases cba '
            'JOIN epub_books eb ON eb.uid = cba.local_uid '
            "WHERE eb.uid != '' "
            '  AND cba.remote_key IN (SELECT value FROM json_each(?1))',
            variables: <Variable<Object>>[Variable<String>(jsonEncode(chunk))],
            readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
              collectionBookAliases,
              epubBooks,
            },
          ).get()) {
            uidByAlias[r.read<String>('remote_key')] = r.read<String>('uid');
          }
          for (final TypedResult r
              in await (selectOnly(epubBooks)
                    ..addColumns([epubBooks.bookKey, epubBooks.uid])
                    ..where(
                      epubBooks.bookKey.isInKeys(chunk) &
                          epubBooks.uid.isNonEmptyKey,
                    ))
                  .get()) {
            uidByBookKey[r.read(epubBooks.bookKey)!] = r.read(epubBooks.uid)!;
          }
        }
        for (final MediaCollectionRow c in coverRows) {
          final String rawKey = c.coverSource!.substring(epubPrefix.length);
          if (rawKey.isEmpty || validUids.contains(rawKey)) continue;
          final String? targetUid =
              uidByAlias[rawKey] ??
              uidByBookKey[rawKey] ??
              onlineUidByWireKey[rawKey];
          if (targetUid != null &&
              targetUid.isNotEmpty &&
              targetUid != rawKey) {
            coverUpdates[c.id] = MediaKind.epub.compositeKey(targetUid);
          }
        }
      }
    }

    return (groups: groups, coverUpdates: coverUpdates);
  }

  /// 只返回父书仍存在的 remoteKey → 本地 UID 映射。
  Future<Map<String, String>> getCollectionBookAliases() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT a.remote_key, a.local_uid FROM collection_book_aliases a '
      "INNER JOIN epub_books b ON b.uid = a.local_uid AND b.uid != ''",
      readsFrom: {collectionBookAliases, epubBooks},
    ).get();
    return <String, String>{
      for (final QueryRow row in rows)
        row.read<String>('remote_key'): row.read<String>('local_uid'),
    };
  }

  /// 「从所有设备删除」这本书时墓碑该写的键：从对端下载、本机落地键与对端不同的
  /// 书（[CollectionBookAliases] 记着对端键，见 RemoteCollectionAdoptionService）写
  /// **对端键**，否则推给 host 认不出、对端消费也对不上（BUG-3443 同类）；其余照旧
  /// 本机 bookKey。必须在删书行**之前**调（[deleteEpubBook] 会级联删掉别名）。
  Future<String> syncDeletionBookKeyOf(String bookKey) async {
    final QueryRow? row = await customSelect(
      'SELECT a.remote_key FROM collection_book_aliases a '
      "INNER JOIN epub_books b ON b.uid = a.local_uid AND b.uid != '' "
      'WHERE b.book_key = ? LIMIT 1',
      variables: [Variable<String>(bookKey)],
      readsFrom: {collectionBookAliases, epubBooks},
    ).getSingleOrNull();
    final String? remoteKey = row?.read<String>('remote_key');
    return remoteKey == null || remoteKey.isEmpty ? bookKey : remoteKey;
  }

  /// 对端书键 → 本机 bookKey（只含父书仍在的别名），供删除墓碑消费端把对端键
  /// 墓碑换算到本机行上。
  Future<Map<String, String>> getPeerToLocalBookKeys() async {
    final List<QueryRow> rows = await customSelect(
      'SELECT a.remote_key, b.book_key FROM collection_book_aliases a '
      "INNER JOIN epub_books b ON b.uid = a.local_uid AND b.uid != ''",
      readsFrom: {collectionBookAliases, epubBooks},
    ).get();
    return <String, String>{
      for (final QueryRow row in rows)
        row.read<String>('remote_key'): row.read<String>('book_key'),
    };
  }

  /// 收养 DTO 携带的主合集成员；远端刷新没有撤销删除或覆盖手动排序的权限。
  /// 返回自然键对应的最小合集 ID；任一身份被墓碑阻止时返回 null。
  /// 占位提升和去重在同一事务完成，不产生用户删除墓碑。
  ///
  /// [userIntent]：用户**亲手**把这部作品加进库 / 下载它（作品页「加入媒体库」、
  /// 下载完成入库）时传 true——同事务先清该自然键的合集级删除墓碑，与
  /// [createMediaCollection]「重建 = 撤销删除」同一语义；否则删过一次合集后，
  /// 用户再怎么显式加入，集都只会散落在库里、永不归组（BUG-5016）。成员级墓碑
  /// （用户把某一集单独移出合集）仍照常拦，只有 [addToCollection] 逐键撤销。
  /// 同步 / 目录刷新 / 后台库更新探针等被动路径保持默认 false，墓碑让路。
  ///
  /// [organizerRemovedKeys]：只在 [userIntent] 时生效——条目键 → 那次 **AI 整理
  /// 自动移出**所在运行的结束时刻（毫秒，墓碑 `deletedAt` 的上界；调用方按本机整理
  /// 记录认出，DAO 不解析整理记录的载荷）。AI 的移出不是用户否决，用户亲手再加入
  /// 这部作品就清掉它留下的成员墓碑、让集回到合集里。只清 `deletedAt <=` 上界的：
  /// 用户之后（加回又）亲手移出写下的新墓碑更晚，照常拦（BUG-5016 / BUG-5518）。
  Future<int?> adoptRemoteCollectionMember({
    required String name,
    required String collectionType,
    required MediaKind mediaType,
    required String remoteEntryKey,
    required int sortIndex,
    String? localEntryKey,
    bool userIntent = false,
    Map<String, int> organizerRemovedKeys = const <String, int>{},
  }) => transaction(() async {
    final ({int? collectionId, bool wrote}) result =
        await _adoptRemoteCollectionMemberInTransaction(
          RemoteCollectionMemberAdoption(
            name: name,
            collectionType: collectionType,
            mediaType: mediaType,
            remoteEntryKey: remoteEntryKey,
            sortIndex: sortIndex,
            localEntryKey: localEntryKey,
            userIntent: userIntent,
            organizerRemovedKeys: organizerRemovedKeys,
          ),
        );
    return result.collectionId;
  });

  /// 整份远端清单的主合集收养：只写**真的变了**的那几条，且全部在一个事务里。
  ///
  /// 库页每拿到一份新清单都要收养一遍。此前逐条调 [adoptRemoteCollectionMember]
  /// ——每条一个事务、四五条语句，清单没变时也照跑一整轮（几千集的媒体服务器库
  /// 就是几千个事务压在打开视频页的路上）。现在先用**一次只读查询**筛掉「收养了
  /// 也不会写任何东西」的条目（见 [_pendingRemoteCollectionAdoptions]），剩下的才进
  /// 同一个事务、逐条走与单条入口**同一份**规则（[_adoptRemoteCollectionMemberInTransaction]），
  /// 墓碑 / 自然键 / 排序 / 占位提升的裁决只有一份实现。
  ///
  /// 返回真的改了库的条数（0 = 本轮无任何写入，调用方不必重载合集映射）。被墓碑
  /// 挡下的条目会进事务重新裁决（规则只有一份，差分不复刻墓碑判据），但不计数。
  Future<int> adoptRemoteCollectionMembers(
    Iterable<RemoteCollectionMemberAdoption> requests,
  ) async {
    final List<RemoteCollectionMemberAdoption> pending =
        await _pendingRemoteCollectionAdoptions(requests.toList());
    if (pending.isEmpty) return 0;
    return transaction(() async {
      int written = 0;
      for (final RemoteCollectionMemberAdoption request in pending) {
        final ({int? collectionId, bool wrote}) result =
            await _adoptRemoteCollectionMemberInTransaction(request);
        if (result.wrote) written++;
      }
      return written;
    });
  }

  /// [adoptRemoteCollectionMembers] 的差分：返回跑一遍规则**可能写库**的请求。
  ///
  /// 一条非用户意图的请求在规则里不写任何东西，当且仅当：自然键对应的合集（重名取
  /// id 最小行，与 [getMediaCollectionByNaturalKey] 同口径）里已有 `targetEntryKey`
  /// 这一成员行，且没有待提升的远端占位行（目标键就是远端键，或远端键那行不在）。
  /// 此时规则要么被墓碑挡下返回 null、要么命中「已在」返回合集 id，两条路都不写。
  /// 用户意图（`userIntent`）的请求总要清合集删除墓碑，一律进写路径。
  ///
  /// 只发**一条**查询：所有相关键经 `json_each` 一次带进去（不受绑定参数个数上限
  /// 约束，也不按块拆成多次查询）。
  Future<List<RemoteCollectionMemberAdoption>>
  _pendingRemoteCollectionAdoptions(
    List<RemoteCollectionMemberAdoption> requests,
  ) async {
    final Set<String> keys = <String>{
      for (final RemoteCollectionMemberAdoption r in requests)
        if (!r.userIntent) ...<String>[r.remoteEntryKey, r.targetEntryKey],
    };
    final Set<(String, String, String, String)> present =
        <(String, String, String, String)>{};
    if (keys.isNotEmpty) {
      final List<QueryRow> rows = await customSelect(
        'WITH primary_collections AS ('
        ' SELECT MIN(id) AS id, name, collection_type FROM media_collections'
        ' GROUP BY name, collection_type) '
        'SELECT p.name AS name, p.collection_type AS collection_type,'
        ' i.media_type AS media_type, i.entry_key AS entry_key '
        'FROM media_collection_items i '
        'INNER JOIN primary_collections p ON p.id = i.collection_id '
        'WHERE i.entry_key IN (SELECT value FROM json_each(?))',
        variables: <Variable<Object>>[
          Variable<String>(jsonEncode(keys.toList())),
        ],
        readsFrom: {mediaCollections, mediaCollectionItems},
      ).get();
      for (final QueryRow row in rows) {
        present.add((
          row.read<String>('name'),
          row.read<String>('collection_type'),
          row.read<String>('media_type'),
          row.read<String>('entry_key'),
        ));
      }
    }
    bool has(RemoteCollectionMemberAdoption r, String entryKey) => present
        .contains((r.name, r.collectionType, r.mediaType.dbValue, entryKey));
    return <RemoteCollectionMemberAdoption>[
      for (final RemoteCollectionMemberAdoption r in requests)
        if (r.userIntent ||
            !has(r, r.targetEntryKey) ||
            (r.targetEntryKey != r.remoteEntryKey && has(r, r.remoteEntryKey)))
          r,
    ];
  }

  /// [adoptRemoteCollectionMember] 的规则本体（调用方负责外层事务）。单条入口与
  /// 批量入口共用这一份，墓碑 / 自然键 / 排序 / 占位提升只在这里裁决。
  ///
  /// `collectionId` 是单条入口的返回值；`wrote` = 本条真的改了库（清了合集删除
  /// 墓碑、建了合集、插了成员行或删了占位行），批量入口据此告诉调用方要不要重载。
  Future<({int? collectionId, bool wrote})>
  _adoptRemoteCollectionMemberInTransaction(
    RemoteCollectionMemberAdoption request,
  ) async {
    // 剧曾物化并被用户改名 / 合并进别的合集（持有 derivedSeriesOrganizeAlias）：
    // 后台刷新收养同样归入认领它的真合集，不按旧剧名另建重复合集（BUG-6245）。
    final MediaCollectionRow? claimant = await collectionClaimingDerivedSeries(
      derivedSeriesOrganizeAlias(request.name, request.collectionType),
    );
    final String name = claimant?.name ?? request.name;
    final String collectionType =
        claimant?.collectionType ?? request.collectionType;
    final MediaKind mediaType = request.mediaType;
    final String remoteEntryKey = request.remoteEntryKey;
    final int sortIndex = request.sortIndex;
    final String? localEntryKey = request.localEntryKey;
    final bool userIntent = request.userIntent;
    final Map<String, int> organizerRemovedKeys = request.organizerRemovedKeys;
    bool wrote = false;
    if (request.userIntent) {
      wrote = await _clearCollectionDeletionTombstone(name, collectionType) > 0;
    } else if (await hasCollectionDeletionTombstone(name, collectionType)) {
      return (collectionId: null, wrote: false);
    }
    final Set<String> keys = <String>{remoteEntryKey};
    if (localEntryKey != null) {
      keys.add(localEntryKey);
      keys.add(await _tombstoneEntryKeyOf(mediaType.dbValue, localEntryKey));
      // Older EPUB removals used the actual local bookKey before a remote
      // alias was known. Keep respecting that domain as well.
      if (mediaType == MediaKind.epub) {
        final EpubBookRow? book =
            await (select(epubBooks)
                  ..where((t) => t.uid.equalsIndexedKey(localEntryKey)))
                .getSingleOrNull();
        if (book != null) keys.add(book.bookKey);
      }
    }
    if (userIntent && organizerRemovedKeys.isNotEmpty) {
      // 只看本条目自己的键（远端键 / 本机键）是否被 AI 移出过：整理记录记的是成员
      // 行的条目键，墓碑记的是它的墓碑键域，两个都清——但只清不晚于那次运行结束的
      // 墓碑，用户后来亲手移出的那条更新、不是 AI 写的。
      final Map<String, int> clearable = <String, int>{};
      void bound(String key, int until) {
        final int? prev = clearable[key];
        if (prev == null || until > prev) clearable[key] = until;
      }

      for (final String k in <String>{remoteEntryKey, ?localEntryKey}) {
        final int? until = organizerRemovedKeys[k];
        if (until == null) continue;
        bound(k, until);
        bound(await _tombstoneEntryKeyOf(mediaType.dbValue, k), until);
      }
      for (final MapEntry<String, int> e in clearable.entries) {
        final int cleared =
            await (delete(collectionMemberTombstones)..where(
                  (t) =>
                      t.collectionName.equals(name) &
                      t.collectionType.equals(collectionType) &
                      t.mediaType.equals(mediaType.dbValue) &
                      t.entryKey.equals(e.key) &
                      t.deletedAt.isSmallerOrEqualValue(e.value),
                ))
                .go();
        if (cleared > 0) wrote = true;
      }
    }
    final CollectionMemberTombstoneRow? removed =
        await (select(collectionMemberTombstones)
              ..where(
                (t) =>
                    t.collectionName.equals(name) &
                    t.collectionType.equals(collectionType) &
                    t.mediaType.equals(mediaType.dbValue) &
                    t.entryKey.isInKeys(keys),
              )
              ..limit(1))
            .getSingleOrNull();
    if (removed != null) return (collectionId: null, wrote: wrote);

    final MediaCollectionRow? existing =
        claimant ?? await getMediaCollectionByNaturalKey(name, collectionType);
    final int collectionId;
    if (existing != null) {
      collectionId = existing.id;
    } else {
      collectionId = await into(mediaCollections).insert(
        MediaCollectionsCompanion.insert(
          name: name,
          collectionType: Value(collectionType),
          sortOrder: Value(await _nextMediaCollectionSortOrder()),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      wrote = true;
    }
    final String targetKey = localEntryKey ?? remoteEntryKey;
    final List<MediaCollectionItemRow> members =
        await (select(mediaCollectionItems)..where(
              (t) =>
                  t.collectionId.equals(collectionId) &
                  t.mediaType.equals(mediaType.dbValue) &
                  t.entryKey.isInKeys(<String>{remoteEntryKey, targetKey}),
            ))
            .get();
    MediaCollectionItemRow? placeholder;
    bool targetExists = false;
    for (final MediaCollectionItemRow member in members) {
      if (member.entryKey == remoteEntryKey) placeholder = member;
      if (member.entryKey == targetKey) targetExists = true;
    }
    if (!targetExists) {
      final int index =
          placeholder?.sortIndex ??
          ((existing?.orderUpdatedAt ?? 0) == 0
              ? sortIndex
              : await _nextCollectionSortIndex(collectionId));
      await into(mediaCollectionItems).insert(
        MediaCollectionItemsCompanion.insert(
          collectionId: collectionId,
          mediaType: mediaType.dbValue,
          entryKey: targetKey,
          sortIndex: Value(index),
          // 远端占位行换成本机键：「用户亲手放进来」跟着搬（v159）。
          pinnedByUser: Value<bool>(placeholder?.pinnedByUser ?? false),
        ),
        mode: InsertMode.insertOrIgnore,
      );
      wrote = true;
    }
    if (targetKey != remoteEntryKey && placeholder != null) {
      await deleteCollectionItemRaw(
        collectionId,
        mediaType.dbValue,
        remoteEntryKey,
      );
      wrote = true;
    }
    return (collectionId: collectionId, wrote: wrote);
  }

  /// 持有媒体服务器剧名别名 [alias]（[derivedSeriesOrganizeAlias]）的真合集，多个时取
  /// 最小 id（与自然键重名同口径）；没有返回 null。
  Future<MediaCollectionRow?> collectionClaimingDerivedSeries(
    String alias,
  ) async {
    final List<MediaCollectionRow> rows =
        await (select(mediaCollections)
              ..where((t) => t.organizeAliases.like('%$alias%'))
              ..orderBy(<OrderClauseGenerator<$MediaCollectionsTable>>[
                (t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    for (final MediaCollectionRow r in rows) {
      if (decodeOrganizeAliases(r.organizeAliases).contains(alias)) return r;
    }
    return null;
  }

  /// 解析媒体服务器剧名对应的真合集：先认持有别名 [derivedSeriesOrganizeAlias]
  /// 的合集（用户改名或合并合集后仍能找到原合集），再回落自然键精确查找。
  Future<MediaCollectionRow?> findDerivedSeriesCollection(
    String name,
    String collectionType,
  ) async {
    final String alias = derivedSeriesOrganizeAlias(name, collectionType);
    return await collectionClaimingDerivedSeries(alias) ??
        await getMediaCollectionByNaturalKey(name, collectionType);
  }

  /// 物化一部「懒收养」的远端剧（BUG-5601）：把 [members] 按收养规则
  /// （[_adoptRemoteCollectionMemberInTransaction]，墓碑 / 自然键 / 排序 / 占位提升同一
  /// 份裁决）在**一个事务**里落库，并把落成的成员行钉住（`pinned_by_user`：用户动过这
  /// 部剧——随同步各端可见，存量清理据此保留它）。
  ///
  /// [userIntent] 为真（改名、打标签、排序等用户动作）：先清该自然键的合集级删除墓碑，
  /// 成员全被成员墓碑挡下或没有成员时也照样建出（空）合集，动作有合集可落。为假（下载
  /// 落地）：用户删过这部剧的合集就让路，返回 null；存量清理删的（v186 `auto_pruned`）
  /// 不算用户删过，清掉哨兵照样物化。返回合集 id（重名取最小 id）。
  Future<int?> materializeRemoteCollection({
    required String name,
    required String collectionType,
    required List<RemoteCollectionMemberAdoption> members,
    bool userIntent = true,
  }) => transaction(() async {
    // 这部剧物化过、之后改了名（或被并进别的合集）：落到持有它别名的真合集上，按它的
    // 名字 / 墓碑裁决，不以原剧名另建一个。
    final String alias = derivedSeriesOrganizeAlias(name, collectionType);
    final MediaCollectionRow? claimant = await collectionClaimingDerivedSeries(
      alias,
    );
    final String targetName = claimant?.name ?? name;
    final String targetType = claimant?.collectionType ?? collectionType;
    if (userIntent) {
      await _clearCollectionDeletionTombstone(targetName, targetType);
    } else if (await hasCollectionDeletionTombstone(targetName, targetType)) {
      // v186：存量清理删的（`auto_pruned`）不是用户的表态，被动落地照样物化并清掉它；
      // 用户删过的照旧让路。
      if (!await _isAutoPrunedCollectionDeletion(targetName, targetType)) {
        return null;
      }
      await _clearCollectionDeletionTombstone(targetName, targetType);
    }
    for (final RemoteCollectionMemberAdoption m in members) {
      await _adoptRemoteCollectionMemberInTransaction(
        claimant == null
            ? m
            : RemoteCollectionMemberAdoption(
                name: targetName,
                collectionType: targetType,
                mediaType: m.mediaType,
                remoteEntryKey: m.remoteEntryKey,
                sortIndex: m.sortIndex,
                localEntryKey: m.localEntryKey,
                userIntent: m.userIntent,
                organizerRemovedKeys: m.organizerRemovedKeys,
              ),
      );
    }
    MediaCollectionRow? row =
        claimant ??
        await getMediaCollectionByNaturalKey(targetName, targetType);
    if (row == null) {
      if (!userIntent) return null;
      final int id = await into(mediaCollections).insert(
        MediaCollectionsCompanion.insert(
          name: name,
          collectionType: Value(collectionType),
          sortOrder: Value(await _nextMediaCollectionSortOrder()),
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      row = await getMediaCollectionById(id);
    }
    final int collectionId = row!.id;
    // 目录里的原剧名记成这个真合集的别名（见 [derivedSeriesOrganizeAlias]）。
    final Set<String> aliases = decodeOrganizeAliases(row.organizeAliases);
    if (aliases.add(alias)) {
      await (update(
        mediaCollections,
      )..where((t) => t.id.equals(collectionId))).write(
        MediaCollectionsCompanion(
          organizeAliases: Value(encodeOrganizeAliases(aliases)),
        ),
      );
    }
    final Set<String> keys = <String>{
      for (final RemoteCollectionMemberAdoption m in members) m.targetEntryKey,
    };
    if (keys.isNotEmpty) {
      await customUpdate(
        'UPDATE media_collection_items SET pinned_by_user = 1 '
        'WHERE collection_id = ? AND media_type = ? '
        'AND entry_key IN (SELECT value FROM json_each(?))',
        variables: <Variable<Object>>[
          Variable<int>(collectionId),
          Variable<String>(MediaKind.video.dbValue),
          Variable<String>(jsonEncode(keys.toList())),
        ],
        updates: {mediaCollectionItems},
      );
    }
    return collectionId;
  });

  /// 加一个条目进合集，规则见 [addAllToCollection]；要加多个就直接用它，不在循环里逐个
  /// 调本方法（lint `fushi_batch_db_writes`）。
  ///
  /// P5：本机已知种类的类型化入口；转移/合并对端未知种类走 [addToCollectionRaw]。
  Future<void> addToCollection(
    int collectionId,
    MediaKind mediaType,
    String entryKey, {
    bool userIntent = true,
  }) => addToCollectionRaw(
    collectionId,
    mediaType.dbValue,
    entryKey,
    userIntent: userIntent,
  );

  /// [addToCollection] 的裸串版：合集合并/转移把**现有成员行原样搬家**时用——
  /// 行值可能是对端未来新增的未知种类（或旧值域残留），tryParse 丢弃会静默丢
  /// 成员（Never break userspace）。新增本机成员一律走类型化 [addToCollection]。
  Future<void> addToCollectionRaw(
    int collectionId,
    String mediaType,
    String entryKey, {
    bool userIntent = true,
    bool? pinnedByUser,
  }) => addAllToCollection(collectionId, <CollectionMemberAddition>[
    CollectionMemberAddition(mediaType, entryKey, pinnedByUser: pinnedByUser),
  ], userIntent: userIntent);

  /// 把 [members] 加进一个合集，规则见 [addAllToCollections]；要往多个合集里加就直接用
  /// 它，不在循环里逐个合集调本方法（lint `fushi_batch_db_writes`）。
  Future<void> addAllToCollection(
    int collectionId,
    Iterable<CollectionMemberAddition> members, {
    bool userIntent = true,
    bool skipTombstoned = false,
  }) => addAllToCollections(
    <int, Iterable<CollectionMemberAddition>>{collectionId: members},
    userIntent: userIntent,
    skipTombstoned: skipTombstoned,
  );

  /// 把 [membersOf]（合集 id → 成员，按给定顺序尾插；已是成员的幂等）加进各自的合集：
  /// 一个事务，查成员资格、合集行、书籍身份、墓碑各只查一次，插入一批提交，语句数与
  /// 成员数、合集数无关；监听者收到一次变更。单个加入（[addToCollection] /
  /// [addToCollectionRaw] / [addAllToCollection]）就是它的特例，规则只有这一份：
  ///
  /// - 同事务清同键成员墓碑（schema v40：重新加入 = 撤销移出——否则跨端同步的成员
  ///   墓碑会把刚加回的成员再删掉，防复活变成禁重加）；
  /// - [userIntent]（默认 true）：用户加成员即接手整理器管着的合集（v124
  ///   [_claimCollectionsForUser]）。规则归组、AI 整理、同步、扫描等自动路径传 false；
  /// - [CollectionMemberAddition.pinnedByUser]（v159，缺省跟随 [userIntent]）：成员行记成
  ///   「用户亲手放进来」，AI 整理不再移出（[removeFromCollectionAutomatically]）。只升
  ///   不降：传 false 时新插入的行为 0，已是 1 的行不改回 0。整理撤销「移出」传
  ///   `userIntent: false` + `pinnedByUser: true`（用户否决了这次移出，但不接手合集
  ///   所有权）；合并 / 收敛把成员搬家时传源行的值；
  /// - 同一本书还挂着旧键（v83 前的 bookKey / 对端键）的成员行：新行顶替它的位置与钉住
  ///   标记，旧行删掉；
  /// - [skipTombstoned]：合集里已有移出墓碑的成员跳过（不替用户撤销移出）；
  /// - 什么都没变就不写、不发变更通知：扫描 / 规则归组每轮对全部既有成员重调，
  ///   合集观察者不该每轮白跑一次合集同步。
  Future<void> addAllToCollections(
    Map<int, Iterable<CollectionMemberAddition>> membersOf, {
    bool userIntent = true,
    bool skipTombstoned = false,
  }) async {
    final Map<int, List<CollectionMemberAddition>> incoming =
        <int, List<CollectionMemberAddition>>{};
    for (final MapEntry<int, Iterable<CollectionMemberAddition>> e
        in membersOf.entries) {
      final List<CollectionMemberAddition> members = e.value.toList(
        growable: false,
      );
      if (members.isEmpty) continue;
      // 虚拟合集先物化，可能与另一项落到同一个真合集。
      (incoming[await _writableCollectionId(e.key)] ??=
              <CollectionMemberAddition>[])
          .addAll(members);
    }
    if (incoming.isEmpty) return;
    await transaction(() async {
      if (userIntent) await _claimCollectionsForUser(incoming.keys);
      final Map<int, MediaCollectionRow> collections =
          <int, MediaCollectionRow>{
            for (final MediaCollectionRow row in await (select(
              mediaCollections,
            )..where((t) => t.id.isInKeys(incoming.keys))).get())
              row.id: row,
          };
      final String epub = MediaKind.epub.dbValue;
      final Map<String, _EpubMemberIdentity> books =
          await _epubMemberIdentities(<String>[
            for (final CollectionMemberAddition m in incoming.values.expand(
              (List<CollectionMemberAddition> e) => e,
            ))
              if (m.mediaType == epub) m.entryKey,
          ]);
      _EpubMemberIdentity? bookOf(CollectionMemberAddition m) =>
          m.mediaType == epub ? books[m.entryKey] : null;
      String tombstoneKeyOf(CollectionMemberAddition m) =>
          bookOf(m)?.tombstoneKey ?? m.entryKey;
      final Set<String> entryKeys = <String>{
        for (final _EpubMemberIdentity b in books.values) ...b.staleMemberKeys,
      };
      final Set<String> tombstoneKeys = <String>{};
      for (final CollectionMemberAddition m in incoming.values.expand(
        (List<CollectionMemberAddition> e) => e,
      )) {
        entryKeys.add(m.entryKey);
        tombstoneKeys.add(tombstoneKeyOf(m));
      }
      // 这些合集名下、涉及本批成员的移出墓碑。墓碑按自然键记，历史重名的合集共用。
      final Map<(String, String), Set<CollectionMemberKey>> tombstones =
          <(String, String), Set<CollectionMemberKey>>{};
      for (final CollectionMemberTombstoneRow t
          in await (select(collectionMemberTombstones)..where(
                (t) =>
                    t.collectionName.isInKeys(<String>{
                      for (final MediaCollectionRow c in collections.values)
                        c.name,
                    }) &
                    t.entryKey.isInKeys(tombstoneKeys),
              ))
              .get()) {
        (tombstones[(t.collectionName, t.collectionType)] ??=
                <CollectionMemberKey>{})
            .add((mediaType: t.mediaType, entryKey: t.entryKey));
      }
      // 本批涉及的键此刻的成员行；下面逐个套用规则时跟着改，末尾一次落库。
      final Map<int, Map<CollectionMemberKey, ({int sortIndex, bool pinned})>>
      presentIn =
          <int, Map<CollectionMemberKey, ({int sortIndex, bool pinned})>>{};
      for (final MediaCollectionItemRow row
          in await (select(mediaCollectionItems)..where(
                (t) =>
                    t.collectionId.isInKeys(incoming.keys) &
                    t.entryKey.isInKeys(entryKeys),
              ))
              .get()) {
        (presentIn[row.collectionId] ??=
            <CollectionMemberKey, ({int sortIndex, bool pinned})>{})[(
          mediaType: row.mediaType,
          entryKey: row.entryKey,
        )] = (
          sortIndex: row.sortIndex,
          pinned: row.pinnedByUser,
        );
      }
      Map<int, int>? tails;
      final List<MediaCollectionItemsCompanion> insertions =
          <MediaCollectionItemsCompanion>[];
      for (final MapEntry<int, List<CollectionMemberAddition>> e
          in incoming.entries) {
        final int id = e.key;
        final MediaCollectionRow? collection = collections[id];
        final Set<CollectionMemberKey> removedByUser = collection == null
            ? const <CollectionMemberKey>{}
            : tombstones[(collection.name, collection.collectionType)] ??
                  const <CollectionMemberKey>{};
        final Map<CollectionMemberKey, ({int sortIndex, bool pinned})> present =
            presentIn[id] ??
            <CollectionMemberKey, ({int sortIndex, bool pinned})>{};
        final Set<CollectionMemberKey> inserted = <CollectionMemberKey>{};
        final Set<CollectionMemberKey> pinned = <CollectionMemberKey>{};
        final Set<CollectionMemberKey> replaced = <CollectionMemberKey>{};
        final Set<CollectionMemberKey> readmitted = <CollectionMemberKey>{};
        for (final CollectionMemberAddition m in e.value) {
          final CollectionMemberKey key = m.key;
          final CollectionMemberKey tombstone = (
            mediaType: m.mediaType,
            entryKey: tombstoneKeyOf(m),
          );
          if (removedByUser.contains(tombstone)) {
            if (skipTombstoned) continue;
            readmitted.add(tombstone);
          }

          final List<CollectionMemberKey> stale =
              <CollectionMemberKey>[
                for (final String k
                    in bookOf(m)?.staleMemberKeys ?? const <String>{})
                  if (present.containsKey((mediaType: epub, entryKey: k)))
                    (mediaType: epub, entryKey: k),
              ]..sort((CollectionMemberKey a, CollectionMemberKey b) {
                final int byIndex = present[a]!.sortIndex.compareTo(
                  present[b]!.sortIndex,
                );
                return byIndex != 0
                    ? byIndex
                    : a.entryKey.compareTo(b.entryKey);
              });
          final bool pin =
              (m.pinnedByUser ?? userIntent) ||
              stale.any((CollectionMemberKey k) => present[k]!.pinned);
          final ({int sortIndex, bool pinned})? existing = present[key];
          if (existing == null) {
            final int index;
            if (stale.isNotEmpty) {
              index = present[stale.first]!.sortIndex;
            } else {
              tails ??= await _nextCollectionSortIndexes(incoming.keys);
              index = tails[id]!;
              tails[id] = index + 1;
            }
            present[key] = (sortIndex: index, pinned: pin);
            inserted.add(key);
          } else if (pin && !existing.pinned) {
            present[key] = (sortIndex: existing.sortIndex, pinned: true);
            if (!inserted.contains(key)) pinned.add(key);
          }
          for (final CollectionMemberKey k in stale) {
            present.remove(k);
            pinned.remove(k);
            if (!inserted.remove(k)) replaced.add(k);
          }
        }

        // 下面三种只在真有旧键 / 要补钉 / 要撤销移出时才写，扫描归组走不到。
        if (replaced.isNotEmpty) await _deleteCollectionItems(id, replaced);
        for (final MapEntry<String, Set<String>> e in _entryKeysByMediaType(
          pinned,
        ).entries) {
          await (update(mediaCollectionItems)..where(
                (t) =>
                    t.collectionId.equals(id) &
                    t.mediaType.equals(e.key) &
                    t.entryKey.isInKeys(e.value),
              ))
              .write(
                const MediaCollectionItemsCompanion(
                  pinnedByUser: Value<bool>(true),
                ),
              );
        }
        for (final MapEntry<String, Set<String>> e in _entryKeysByMediaType(
          readmitted,
        ).entries) {
          await (delete(collectionMemberTombstones)..where(
                (t) =>
                    t.collectionName.equals(collection!.name) &
                    t.collectionType.equals(collection.collectionType) &
                    t.mediaType.equals(e.key) &
                    t.entryKey.isInKeys(e.value),
              ))
              .go();
        }
        for (final CollectionMemberKey k in inserted) {
          insertions.add(
            MediaCollectionItemsCompanion.insert(
              collectionId: id,
              mediaType: k.mediaType,
              entryKey: k.entryKey,
              sortIndex: Value(present[k]!.sortIndex),
              pinnedByUser: Value<bool>(present[k]!.pinned),
            ),
          );
        }
      }
      if (insertions.isEmpty) return;
      await batch(
        (Batch b) => b.insertAll(
          mediaCollectionItems,
          insertions,
          mode: InsertMode.insertOrIgnore,
        ),
      );
    });
  }

  static Map<String, Set<String>> _entryKeysByMediaType(
    Iterable<CollectionMemberKey> keys,
  ) {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final CollectionMemberKey k in keys) {
      (out[k.mediaType] ??= <String>{}).add(k.entryKey);
    }
    return out;
  }

  Future<void> _deleteCollectionItems(
    int collectionId,
    Iterable<CollectionMemberKey> keys,
  ) async {
    for (final MapEntry<String, Set<String>> e in _entryKeysByMediaType(
      keys,
    ).entries) {
      await (delete(mediaCollectionItems)..where(
            (t) =>
                t.collectionId.equals(collectionId) &
                t.mediaType.equals(e.key) &
                t.entryKey.isInKeys(e.value),
          ))
          .go();
    }
  }

  /// 配对有声书（`srt_books.book_key` 非空，书架上由 SRT 卡顶替原书卡）继承原书
  /// （`epub|<uid>`，旧行 `epub|<bookKey>`）所属合集：每个「原书在、SRT 不在、且该
  /// 合集没有 `('srt', srtUid)` 成员移出墓碑」的合集补一行 `('srt', srtUid)`，紧邻
  /// 原书之后，全表落成致密 `sortIndex`。
  ///
  /// 为什么落库而不是在渲染层把 SRT 卡映射到原书的归属：合集归属的消费方遍布书架
  /// 折叠、合集详情、首页、互联 host、操作目录、制卡溯源……每处都得记得「被顶替的
  /// 书去查原书键」是纪律不是结构；成员行在库里，所有消费方天然一致。
  ///
  /// 判据按**合集逐个**算，不是「SRT 已在任一合集就整体跳过」：原书同属 A、B 而 SRT
  /// 只在 A 时 B 里同样要补，否则 B 的书架卡与详情页少这一卷。用户意图由成员墓碑
  /// 表达——用户从某合集移出过这张卡（墓碑键非 epub 域原样 = srt uid）就不再加回。
  /// 只对支持有声书的格式（[BookFormat.supportsAudiobook]，与顶替规则同口径）生效。
  ///
  /// 自动整理：不 bump `orderUpdatedAt`、不接管合集（[reorderCollectionItemsAutomatically]
  /// 同一不变量）；`pinnedByUser` 继承原书行（SRT 卡是原书在书架上的替身）。
  ///
  /// 一条集合查询选出全部缺口（稳态返回空集，可放在 `BookSeriesGrouper.groupAll`
  /// 这种热路径上），只对真缺的合集写。[srtUid] 给定时只处理这一本（导入 / 制作
  /// 落库后调用，须在 `srt_books` 行写好 `book_key` 之后）。返回实际补过行的合集 id。
  Future<List<int>> inheritPairedSrtCollections({
    String? srtUid,
  }) => transaction(() async {
    final String epub = MediaKind.epub.dbValue;
    final String srt = MediaKind.srt.dbValue;
    final List<QueryRow> rows = await customSelect(
      'SELECT i.collection_id AS cid, s.uid AS srt_uid, '
      '       i.entry_key AS anchor, i.pinned_by_user AS pinned, '
      '       e.format AS format '
      'FROM srt_books s '
      'JOIN epub_books e ON e.book_key = s.book_key '
      'JOIN media_collection_items i '
      '  ON i.media_type = ?1 '
      " AND (i.entry_key = e.book_key OR (e.uid <> '' AND i.entry_key = e.uid)) "
      'JOIN media_collections c ON c.id = i.collection_id '
      "WHERE s.book_key <> '' AND s.uid <> '' "
      '${srtUid == null ? '' : 'AND s.uid = ?3 '}'
      'AND NOT EXISTS (SELECT 1 FROM media_collection_items x '
      '  WHERE x.collection_id = i.collection_id '
      '    AND x.media_type = ?2 AND x.entry_key = s.uid) '
      'AND NOT EXISTS (SELECT 1 FROM collection_member_tombstones t '
      '  WHERE t.collection_name = c.name '
      '    AND t.collection_type = c.collection_type '
      '    AND t.media_type = ?2 AND t.entry_key = s.uid) '
      'ORDER BY i.collection_id, s.uid, i.sort_index, i.entry_key',
      variables: <Variable<Object>>[
        Variable<String>(epub),
        Variable<String>(srt),
        if (srtUid != null) Variable<String>(srtUid),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
        srtBooks,
        epubBooks,
        mediaCollectionItems,
        mediaCollections,
        collectionMemberTombstones,
      },
    ).get();
    // collectionId → srtUid → (原书成员键, pinned)。原书同时挂 uid 与 bookKey
    // 两行时取排序靠前那行当锚点，pinned 取或。
    final Map<int, Map<String, ({String anchor, bool pinned})>> gaps =
        <int, Map<String, ({String anchor, bool pinned})>>{};
    for (final QueryRow r in rows) {
      if (!BookFormat.parseOrEpub(r.read<String>('format')).supportsAudiobook) {
        continue;
      }
      final Map<String, ({String anchor, bool pinned})> byUid = gaps
          .putIfAbsent(
            r.read<int>('cid'),
            () => <String, ({String anchor, bool pinned})>{},
          );
      final String uid = r.read<String>('srt_uid');
      final bool pinned = r.read<bool>('pinned');
      final ({String anchor, bool pinned})? prev = byUid[uid];
      byUid[uid] = prev == null
          ? (anchor: r.read<String>('anchor'), pinned: pinned)
          : (anchor: prev.anchor, pinned: prev.pinned || pinned);
    }
    final List<int> updated = gaps.keys.toList()..sort();
    if (updated.isEmpty) return updated;
    await batch(
      (Batch b) =>
          b.insertAll(mediaCollectionItems, <MediaCollectionItemsCompanion>[
            for (final int collectionId in updated)
              for (final MapEntry<String, ({String anchor, bool pinned})> g
                  in gaps[collectionId]!.entries)
                MediaCollectionItemsCompanion.insert(
                  collectionId: collectionId,
                  mediaType: srt,
                  entryKey: g.key,
                  pinnedByUser: Value<bool>(g.value.pinned),
                ),
          ], mode: InsertMode.insertOrIgnore),
    );
    final List<(List<MediaCollectionItemRow>, List<CollectionMemberKey>)>
    orders = <(List<MediaCollectionItemRow>, List<CollectionMemberKey>)>[];
    for (final MapEntry<int, List<MediaCollectionItemRow>> e
        in (await getItemsOfCollections(updated)).entries) {
      final Map<String, ({String anchor, bool pinned})> byUid = gaps[e.key]!;
      final Map<String, List<CollectionMemberKey>> afterAnchor =
          <String, List<CollectionMemberKey>>{};
      for (final MapEntry<String, ({String anchor, bool pinned})> g
          in byUid.entries) {
        afterAnchor
            .putIfAbsent(g.value.anchor, () => <CollectionMemberKey>[])
            .add((mediaType: srt, entryKey: g.key));
      }
      final List<CollectionMemberKey> order = <CollectionMemberKey>[];
      for (final MediaCollectionItemRow item in e.value) {
        if (item.mediaType == srt && byUid.containsKey(item.entryKey)) {
          continue; // 新插入的行由下面的锚点带入。
        }
        order.add((mediaType: item.mediaType, entryKey: item.entryKey));
        if (item.mediaType == epub) {
          order.addAll(
            afterAnchor[item.entryKey] ?? const <CollectionMemberKey>[],
          );
        }
      }
      orders.add((e.value, order));
    }
    await _writeDenseCollectionOrders(orders);
    return updated;
  });

  /// uid → bookKey 反向换算口（v83；resolveEpubBookUid 的对偶，住本 mixin 是
  /// 因为 on 链拓扑——misc mixin 在本 mixin 之上）。出 wire / 写 bookKey 域
  /// 墓碑前用。书不在库返回 null——透传行（远端 epub 的 entryKey 本就是对端
  /// bookKey）反查不上时直接沿用原值即闭环。
  Future<String?> resolveEpubBookKeyByUid(String uid) async {
    if (uid.isEmpty) return null;
    final String? bookKey =
        await (selectOnly(epubBooks)
              ..addColumns([epubBooks.bookKey])
              ..where(epubBooks.uid.equalsIndexedKey(uid)))
            .map((r) => r.read(epubBooks.bookKey))
            .getSingleOrNull();
    return bookKey;
  }

  /// 合集 epub 成员行键 → 本机书 bookKey 的批量换算（[resolveEpubBookKeyByUid] 的
  /// 批量版）。v83 起成员行 entryKey 是书行 uid，v83 前的存量行是 bookKey：两种都认。
  /// 不在本机库的键（远端透传行）不出现在结果里。按 bookKey 读书的消费者（书图刮削层
  /// 等）拿合集成员前必须经此换算，不能把 entryKey 当 bookKey 用。
  Future<Map<String, String>> resolveEpubBookKeysForMembers(
    Iterable<String> entryKeys,
  ) async {
    final List<String> keys = <String>{
      for (final String k in entryKeys)
        if (k.isNotEmpty) k,
    }.toList();
    final Map<String, String> out = <String, String>{};
    // 分批绑定参数（每批两组 IN），不撞 SQLite 变量上限。
    const int chunk = 400;
    for (int i = 0; i < keys.length; i += chunk) {
      final List<String> part = keys.sublist(
        i,
        i + chunk < keys.length ? i + chunk : keys.length,
      );
      final Set<String> wanted = part.toSet();
      final List<TypedResult> rows =
          await (selectOnly(epubBooks)
                ..addColumns(<Expression<Object>>[
                  epubBooks.bookKey,
                  epubBooks.uid,
                ])
                ..where(
                  epubBooks.uid.isInIndexedKeys(part) |
                      epubBooks.bookKey.isInKeys(part),
                ))
              .get();
      for (final TypedResult r in rows) {
        final String bookKey = r.read(epubBooks.bookKey)!;
        final String uid = r.read(epubBooks.uid)!;
        if (wanted.contains(uid)) out[uid] = bookKey;
        // 一个键既是某本书的 uid 又是另一本的 bookKey 时按 uid 认（成员键的本义）。
        if (wanted.contains(bookKey)) out.putIfAbsent(bookKey, () => bookKey);
      }
    }
    return out;
  }

  /// 合集成员行 [rows] 里本机书的 bookKey（按成员顺序、去重），经
  /// [resolveEpubBookKeysForMembers] 换算；不在本机库的成员跳过。
  Future<List<String>> epubMemberBookKeys(
    Iterable<MediaCollectionItemRow> rows,
  ) async {
    final List<String> entryKeys = <String>[
      for (final MediaCollectionItemRow r in rows)
        if (r.mediaType == MediaKind.epub.dbValue) r.entryKey,
    ];
    final Map<String, String> bookKeyOf = await resolveEpubBookKeysForMembers(
      entryKeys,
    );
    return <String>{for (final String k in entryKeys) ?bookKeyOf[k]}.toList();
  }

  /// 成员墓碑键域归一（v83）：墓碑冻结在 **bookKey 域**（= wire 域）——它是
  /// 跨端防复活证据，必须在成员行消亡后仍可与对端（bookKey 键）直比。epub 成
  /// 员行键是本机 uid → 写/清墓碑前反查 bookKey；反查不上 = 透传行（原值本就
  /// 是对端 bookKey）照抄即闭环。非 epub 域键原样。
  /// 成员行键 → 与 [collectionMemberTombstoneKeysFor] 可直比的墓碑键
  /// （`mediaType NUL 墓碑域 entryKey`）。
  Future<String> collectionMemberTombstoneKeyOf(
    String mediaType,
    String entryKey,
  ) async =>
      '$mediaType\u0000${await _tombstoneEntryKeyOf(mediaType, entryKey)}';

  /// 某合集自然键下的全部成员移出墓碑键（`mediaType NUL entryKey`，墓碑域）。
  /// 合并 / 整理把成员并进来前用它跳过用户移出过的成员。
  Future<Set<String>> collectionMemberTombstoneKeysFor(
    String collectionName,
    String collectionType,
  ) async => <String>{
    for (final CollectionMemberTombstoneRow t
        in await (select(collectionMemberTombstones)..where(
              (t) =>
                  t.collectionName.equals(collectionName) &
                  t.collectionType.equals(collectionType),
            ))
            .get())
      if (t.mediaType.isNotEmpty && t.entryKey.isNotEmpty)
        '${t.mediaType}\u0000${t.entryKey}',
  };

  /// 被用户拒绝的整理分组键（spec §5.2 / §8.5）：带键、不是「并掉」的合集级删除
  /// 哨兵里，键不在任何活合集的 organizeKey / organizeAliases 里的那些。
  Future<Set<String>> getRejectedOrganizeKeys() async =>
      (await getRejectedOrganizeGroups()).keys.toSet();

  /// 被用户拒绝的分组键 → 当时的合集名。哨兵上的键是**集合**（被删合集的主键 + 吸收过
  /// 的别名，[encodeOrganizeAliases] 编码），集合里每个键都算拒绝——另一台设备的 AI
  /// 用另一种原名算出别名里的那个键时，同样不再建。
  ///
  /// 「允许再次建议」不在这里清：同步会把对端仍带着键的哨兵写回来。它是设备本地的放行
  /// 名单（app 偏好），由调用方从结果里减掉；放行后再建出的同键活合集让这个键从「拒绝」
  /// 里自然消失（下面的 live 判据），并经同步传到每台设备。
  Future<Map<String, String>> getRejectedOrganizeGroups() async {
    final Set<String> live = <String>{};
    for (final MediaCollectionRow c in await select(mediaCollections).get()) {
      if (c.organizeKey != null) live.add(c.organizeKey!);
      live.addAll(decodeOrganizeAliases(c.organizeAliases));
    }
    final Map<String, String> out = <String, String>{};
    for (final CollectionMemberTombstoneRow t in await _rejectionTombstones()) {
      for (final String k in decodeOrganizeAliases(t.organizeKey)) {
        if (!live.contains(k)) out.putIfAbsent(k, () => t.collectionName);
      }
    }
    return out;
  }

  /// 分组键 [key] 是不是被用户拒绝了（[getRejectedOrganizeGroups] 里有没有它），不读全部
  /// 合集。
  Future<bool> isOrganizeKeyRejected(String key) async {
    final bool deleted = (await _rejectionTombstones()).any(
      (CollectionMemberTombstoneRow t) =>
          decodeOrganizeAliases(t.organizeKey).contains(key),
    );
    return deleted && (await getMediaCollectionsWithOrganizeKey(key)).isEmpty;
  }

  /// 主键或吸收过的别名是 [key] 的合集（不论来源），按 id 升序。
  Future<List<MediaCollectionRow>> getMediaCollectionsWithOrganizeKey(
    String key,
  ) async => <MediaCollectionRow>[
    for (final MediaCollectionRow row
        in await (select(mediaCollections)
              ..where(
                (t) =>
                    t.organizeKey.equals(key) |
                    t.organizeAliases.equals('').not(),
              )
              ..orderBy([(t) => OrderingTerm(expression: t.id)]))
            .get())
      if (row.organizeKey == key ||
          decodeOrganizeAliases(row.organizeAliases).contains(key))
        row,
  ];

  /// 带着分组键、不是「并掉」的合集级删除哨兵。
  Future<List<CollectionMemberTombstoneRow>> _rejectionTombstones() =>
      (select(collectionMemberTombstones)..where(
            (t) =>
                t.mediaType.equals(FushiDatabase.collectionTombstoneSentinel) &
                t.entryKey.equals(FushiDatabase.collectionTombstoneSentinel) &
                t.organizeKey.isNotNull() &
                t.organizeMerged.equals(false),
          ))
          .get();

  /// 删除哨兵上要记的分组键集合（主键 + 别名，编码成一个字符串）；都没有 → null。
  static String? _deadOrganizeKeySet(MediaCollectionRow col) {
    final Set<String> keys = <String>{
      if (col.organizeKey != null) col.organizeKey!,
      ...decodeOrganizeAliases(col.organizeAliases),
    };
    return keys.isEmpty ? null : encodeOrganizeAliases(keys);
  }

  Future<String> _tombstoneEntryKeyOf(String mediaType, String entryKey) async {
    if (mediaType != MediaKind.epub.dbValue) return entryKey;
    final Map<String, _EpubMemberIdentity> books = await _epubMemberIdentities(
      <String>[entryKey],
    );
    return books[entryKey]?.tombstoneKey ?? entryKey;
  }

  /// epub 成员行键（uid）→ 这本书在合集域里的其它身份。库里没有的（远端透传行）不在
  /// 结果里：它的键本就是对端 bookKey，照抄。
  Future<Map<String, _EpubMemberIdentity>> _epubMemberIdentities(
    Iterable<String> uids,
  ) async {
    final Set<String> wanted = <String>{
      for (final String uid in uids)
        if (uid.isNotEmpty) uid,
    };
    if (wanted.isEmpty) return const <String, _EpubMemberIdentity>{};
    final List<TypedResult> books =
        await (selectOnly(epubBooks)
              ..addColumns(<Expression<Object>>[
                epubBooks.uid,
                epubBooks.bookKey,
                epubBooks.sourceMetadata,
              ])
              ..where(epubBooks.uid.isInIndexedKeys(wanted)))
            .get();
    if (books.isEmpty) return const <String, _EpubMemberIdentity>{};
    final Map<String, String> aliases = <String, String>{
      for (final CollectionBookAliasRow a in await (select(
        collectionBookAliases,
      )..where((t) => t.localUid.isInKeys(wanted))).get())
        a.localUid: a.remoteKey,
    };
    return <String, _EpubMemberIdentity>{
      for (final TypedResult r in books)
        r.read(epubBooks.uid)!: _EpubMemberIdentity(
          uid: r.read(epubBooks.uid)!,
          bookKey: r.read(epubBooks.bookKey)!,
          wireKey: collectionBookWireKey(
            bookKey: r.read(epubBooks.bookKey)!,
            sourceMetadata: r.read(epubBooks.sourceMetadata),
          ),
          alias: aliases[r.read(epubBooks.uid)!],
        ),
    };
  }

  /// 移出一个成员，规则见 [removeAllFromCollection]；要移出多个就直接用它，不在循环里
  /// 逐个调本方法（lint `fushi_batch_db_writes`）。
  ///
  /// P5：本机已知种类的类型化入口；按成员**行值**移出（可能未知种类）走
  /// [removeFromCollectionRaw]。
  Future<void> removeFromCollection(
    int collectionId,
    MediaKind mediaType,
    String entryKey, {
    bool userIntent = true,
  }) => removeFromCollectionRaw(
    collectionId,
    mediaType.dbValue,
    entryKey,
    userIntent: userIntent,
  );

  /// 自动路径（AI 整理）移出一个成员，规则见 [removeAllFromCollectionAutomatically]。
  Future<CollectionAutoRemoveResult> removeFromCollectionAutomatically(
    int collectionId,
    String mediaType,
    String entryKey,
  ) async {
    final CollectionMemberKey key = (mediaType: mediaType, entryKey: entryKey);
    return (await removeAllFromCollectionAutomatically(
      collectionId,
      <CollectionMemberKey>[key],
    ))[key]!;
  }

  /// 自动路径（AI 整理）移出 [members]（AI 库管家设计稿 §7），返回每个成员的结局。成员行
  /// `pinned_by_user == 1`（用户亲手放进来 / 撤销过 AI 的移出）→ 拒绝
  /// （[CollectionAutoRemoveResult.pinned]）；不是成员 → [CollectionAutoRemoveResult.
  /// notMember]；其余一次按 [removeAllFromCollection]（`userIntent: false`）移出：写成员
  /// 墓碑（防同步把它并回来）、**不改合集所有权**（不把 `origin` 转成 `user`，见
  /// `docs/specs/2026-10-20-ai-library-organize-design.md` §5.1）。移空自删沿用
  /// [removeAllFromCollection] 的语义（合集清单里 0 成员的活合集会被各端同步删掉，
  /// 本机单独保留空壳也留不住）。
  Future<Map<CollectionMemberKey, CollectionAutoRemoveResult>>
  removeAllFromCollectionAutomatically(
    int collectionId,
    Iterable<CollectionMemberKey> members,
  ) => transaction(() async {
    _requirePersistedCollectionId(collectionId);
    final Set<CollectionMemberKey> wanted = members.toSet();
    final Map<CollectionMemberKey, bool> pinned = <CollectionMemberKey, bool>{
      for (final MediaCollectionItemRow row
          in await (select(mediaCollectionItems)..where(
                (t) =>
                    t.collectionId.equals(collectionId) &
                    t.entryKey.isInKeys(<String>{
                      for (final CollectionMemberKey m in wanted) m.entryKey,
                    }),
              ))
              .get())
        (mediaType: row.mediaType, entryKey: row.entryKey): row.pinnedByUser,
    };
    final Map<CollectionMemberKey, CollectionAutoRemoveResult> results =
        <CollectionMemberKey, CollectionAutoRemoveResult>{
          for (final CollectionMemberKey m in wanted)
            m: switch (pinned[m]) {
              null => CollectionAutoRemoveResult.notMember,
              true => CollectionAutoRemoveResult.pinned,
              false => CollectionAutoRemoveResult.removed,
            },
        };
    await removeAllFromCollection(collectionId, <CollectionMemberKey>[
      for (final CollectionMemberKey m in wanted)
        if (results[m] == CollectionAutoRemoveResult.removed) m,
    ], userIntent: false);
    return results;
  });

  /// [removeFromCollection] 的裸串版：详情页按现有成员行移出时，行值可能是对端
  /// 未来新增的未知种类——必须能原样移出，tryParse 丢弃会让该成员永远移不掉。
  Future<void> removeFromCollectionRaw(
    int collectionId,
    String mediaType,
    String entryKey, {
    bool userIntent = true,
  }) => removeAllFromCollection(collectionId, <CollectionMemberKey>[
    (mediaType: mediaType, entryKey: entryKey),
  ], userIntent: userIntent);

  /// 把 [members] 移出合集：一个事务、一批删行、一批写墓碑，监听者收到一次变更。单个
  /// 移出（[removeFromCollection] / [removeFromCollectionRaw]）就是一个元素的批量。
  ///
  /// 移空后自动删该合集（沿用旧 removeEntryFromSeries 语义，避免留 0 成员孤儿合集卡）。
  /// 同事务写成员移出墓碑（schema v40：跨端合集同步是成员并集，无墓碑则本端移出的成员会
  /// 被对端并集复活）。移空自删**不**写合集级墓碑：用户意图只是移出成员，合集在对端若还有
  /// 其它成员应继续存在（成员墓碑已足够收敛）。
  Future<void> removeAllFromCollection(
    int collectionId,
    Iterable<CollectionMemberKey> members, {
    bool userIntent = true,
  }) async {
    final Set<CollectionMemberKey> leaving = members.toSet();
    if (leaving.isEmpty) return;
    final int id = await _writableCollectionId(collectionId);
    await transaction(() async {
      if (userIntent) await _claimCollectionForUser(id);
      final MediaCollectionRow? collection = await getMediaCollectionById(id);
      await _carryCollectionPrivacyToMembers(id, leaving);
      await _deleteCollectionItems(id, leaving);
      if (collection != null) {
        // v83：墓碑冻结 bookKey 域（见 [_EpubMemberIdentity.tombstoneKey]）——uid 域
        // 墓碑会原样出 wire（本机 uid 泄漏）、对端匹配不上（移出不传播、本端下轮并集
        // 复活刚移出的成员）。
        final String epub = MediaKind.epub.dbValue;
        final Map<String, _EpubMemberIdentity> books =
            await _epubMemberIdentities(<String>[
              for (final CollectionMemberKey m in leaving)
                if (m.mediaType == epub) m.entryKey,
            ]);
        final int now = DateTime.now().millisecondsSinceEpoch;
        await batch(
          (Batch b) => b.insertAllOnConflictUpdate(
            collectionMemberTombstones,
            <CollectionMemberTombstonesCompanion>[
              for (final CollectionMemberKey m in leaving)
                _localTombstone(
                  collectionName: collection.name,
                  collectionType: collection.collectionType,
                  mediaType: m.mediaType,
                  entryKey:
                      (m.mediaType == epub
                          ? books[m.entryKey]?.tombstoneKey
                          : null) ??
                      m.entryKey,
                  deletedAt: now,
                ),
            ],
          ),
        );
      }
      final MediaCollectionItemRow? remaining =
          await (select(mediaCollectionItems)
                ..where((t) => t.collectionId.equals(id))
                ..limit(1))
              .getSingleOrNull();
      if (remaining == null) await _dropMediaCollectionRow(id);
    });
  }

  /// 合集内重排：[ordered] 表达**它点名的那批成员之间的新相对顺序**，本方法负责把它
  /// 合并回全表并把 sortIndex 回写成致密 `0..n-1`（退出重排页一次落盘）。同事务 bump
  /// 本合集 orderUpdatedAt = now（schema v40 跨端手动序整合集 LWW 的比较键，只有真实
  /// 人为改序走这里；同步应用对端顺序走 [setCollectionOrderUpdatedAt] 镜像对端时间戳，
  /// 绝不 bump now——否则同步会伪装成更新的人为改序）。
  ///
  /// BUG-1194 根因修复——**不变量归 DAO 所有，不是各调用方的自觉**：
  /// 合集详情页天然只渲染成员子集（视频详情页按 mediaType 只显示 video；书架网格详情页
  /// 按标签过滤），而 `media_collection_items.mediaType` 无 CHECK 约束、一个合集可混多种
  /// 种类（「加入合集」弹窗列全表不按种类过滤；合集同步/备份合并按 `(name, collectionType)`
  /// 自然键对齐并原样并入对端裸串 mediaType，两端各建同名合集同步一轮即混合）。旧实现
  /// 直接按 [ordered] 的下标写 sortIndex：调用方只要传子集，未点名的成员就留着旧
  /// sortIndex 与新写的致密 `0..n-1` **碰撞**，[getCollectionItems] 平手退化按 entryKey
  /// 排，用户在网格详情页排好的跨种类顺序被打乱，还随同事务 bump 的 orderUpdatedAt 以
  /// LWW 赢家身份推给全部对端。修在页面里治标——每个现有和将来的调用方都得自己记得
  /// 合并；修在这里治本：**传子集是合法用法**，未点名的成员由本方法保证留在原槽位。
  ///
  /// 顺带自愈：任何一次重排都把全表写成致密序，历史遗留的碰撞 sortIndex 就此消除。
  /// 合并规则（含并发移出/重复键的容错）见 [mergeCollectionOrder]。
  Future<void> reorderCollectionItems(
    int collectionId,
    List<CollectionMemberKey> ordered,
  ) => _reorderCollections(<int, List<CollectionMemberKey>>{
    collectionId: ordered,
  }, bumpOrderUpdatedAt: true);

  /// 自动整理合集成员顺序，不把机器扫描伪装成用户手动排序。
  ///
  /// 与 [reorderCollectionItems] 拥有相同的子集合并与致密 sortIndex 不变量，唯一
  /// 差别是不更新 `orderUpdatedAt`。来源扫描、迁移等确定性整理应走这里；交互式拖拽
  /// 仍必须走 [reorderCollectionItems]，让跨端 LWW 能识别真正的用户意图。
  ///
  /// 要排多个合集就直接用 [reorderCollectionsAutomatically]。
  Future<void> reorderCollectionItemsAutomatically(
    int collectionId,
    List<CollectionMemberKey> ordered,
  ) => _reorderCollections(<int, List<CollectionMemberKey>>{
    collectionId: ordered,
  }, bumpOrderUpdatedAt: false);

  /// [reorderCollectionItemsAutomatically] 的批量版（合集 id → 新相对顺序）：一个事务、
  /// 语句数与合集数无关。
  Future<void> reorderCollectionsAutomatically(
    Map<int, List<CollectionMemberKey>> orders,
  ) => _reorderCollections(orders, bumpOrderUpdatedAt: false);

  Future<void> _reorderCollections(
    Map<int, List<CollectionMemberKey>> orders, {
    required bool bumpOrderUpdatedAt,
  }) async {
    if (orders.isEmpty) return;
    final Map<int, List<CollectionMemberKey>> wanted =
        <int, List<CollectionMemberKey>>{
          for (final MapEntry<int, List<CollectionMemberKey>> e
              in orders.entries)
            await _writableCollectionId(e.key): e.value,
        };
    await transaction(() async {
      // 手动排序 = 用户接手（v124）；自动整理序不接手。
      if (bumpOrderUpdatedAt) await _claimCollectionsForUser(wanted.keys);
      // 事务内取当前全表顺序作槽位基准（[getItemsOfCollections] 的
      // sortIndex→entryKey→mediaType 全序 = 用户此刻看到的顺序；那三段键就是成员
      // 身份，无并列，故本次冻结出的致密序确定、不随查询计划变）。
      final Map<int, List<MediaCollectionItemRow>> current =
          await getItemsOfCollections(wanted.keys);
      await _writeDenseCollectionOrders(
        <(List<MediaCollectionItemRow>, List<CollectionMemberKey>)>[
          for (final MapEntry<int, List<MediaCollectionItemRow>> e
              in current.entries)
            (
              e.value,
              mergeCollectionOrder(
                all: <CollectionMemberKey>[
                  for (final MediaCollectionItemRow r in e.value)
                    _memberKeyOf(r),
                ],
                subset: wanted[e.key]!,
                keyOf: (CollectionMemberKey k) => k,
              ),
            ),
        ],
      );
      if (bumpOrderUpdatedAt) {
        await (update(
          mediaCollections,
        )..where((t) => t.id.isInKeys(wanted.keys))).write(
          MediaCollectionsCompanion(
            orderUpdatedAt: Value(DateTime.now().millisecondsSinceEpoch),
          ),
        );
      }
    });
  }

  static CollectionMemberKey _memberKeyOf(MediaCollectionItemRow row) =>
      (mediaType: row.mediaType, entryKey: row.entryKey);

  /// 把每个合集**全表**成员的新顺序落成致密 `sortIndex = 0..n-1`（每项：此刻的成员行、
  /// 新顺序）。合集成员序的唯一写入口：手动 / 自动重排与配对有声书继承合集
  /// （[inheritPairedSrtCollections]）共用，不变量只在这一处。调用方负责事务。
  Future<void> _writeDenseCollectionOrders(
    List<(List<MediaCollectionItemRow>, List<CollectionMemberKey>)> orders,
  ) async {
    // 只改槽位真变了的行，一行都没变就不写：规则归组每轮自动补排已排好的合集，照写会
    // 白排一轮合集同步。
    final List<(MediaCollectionItemRow, int)> moved =
        <(MediaCollectionItemRow, int)>[];
    for (final (
          List<MediaCollectionItemRow> rows,
          List<CollectionMemberKey> order,
        )
        in orders) {
      final Map<CollectionMemberKey, MediaCollectionItemRow> byKey =
          <CollectionMemberKey, MediaCollectionItemRow>{
            for (final MediaCollectionItemRow r in rows) _memberKeyOf(r): r,
          };
      for (int i = 0; i < order.length; i++) {
        final MediaCollectionItemRow row = byKey[order[i]]!;
        if (row.sortIndex != i) moved.add((row, i));
      }
    }
    if (moved.isEmpty) return;
    await batch((Batch b) {
      for (final (MediaCollectionItemRow row, int index) in moved) {
        b.update(
          mediaCollectionItems,
          MediaCollectionItemsCompanion(sortIndex: Value<int>(index)),
          where: (t) =>
              t.collectionId.equals(row.collectionId) &
              t.mediaType.equals(row.mediaType) &
              t.entryKey.equals(row.entryKey),
        );
      }
    });
  }

  /// 删条目时清其全部合集引用（逻辑外键无 DB cascade，删书路径主动调用）；被清空的
  /// 合集随之删除。
  Future<void> removeEntryFromAllCollections(
    MediaKind mediaType,
    String entryKey,
  ) => removeEntriesFromAllCollections(mediaType, <String>[entryKey]);

  /// [removeEntryFromAllCollections] 的批量版（BUG-2754：批量删视频一次清完，
  /// 不再每条一个事务）。语义逐条等价：先删这些条目的全部成员行，再把因此变空
  /// 的合集连同其标签映射删掉。`IN (...)` 按块走，避开 999 绑定变量上限。
  Future<void> removeEntriesFromAllCollections(
    MediaKind mediaType,
    Iterable<String> entryKeys,
  ) => transaction(() async {
    final List<String> keys = entryKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return;
    final Set<int> ids = <int>{};
    for (final List<String> chunk in _chunkForSqlVariables<String>(
      keys,
      _kVideoDeleteChunkSize,
    )) {
      final List<MediaCollectionItemRow> affected =
          await (select(mediaCollectionItems)..where(
                (t) =>
                    t.mediaType.equals(mediaType.dbValue) &
                    t.entryKey.isInKeys(chunk),
              ))
              .get();
      if (affected.isEmpty) continue;
      ids.addAll(affected.map((MediaCollectionItemRow e) => e.collectionId));
      await (delete(mediaCollectionItems)..where(
            (t) =>
                t.mediaType.equals(mediaType.dbValue) &
                t.entryKey.isInKeys(chunk),
          ))
          .go();
    }
    if (ids.isEmpty) return;
    final Set<int> stillPopulated = <int>{};
    for (final List<int> chunk in _chunkForSqlVariables<int>(
      ids.toList(growable: false),
      _kVideoDeleteChunkSize,
    )) {
      final List<MediaCollectionItemRow> remaining = await (select(
        mediaCollectionItems,
      )..where((t) => t.collectionId.isInKeys(chunk))).get();
      stillPopulated.addAll(
        remaining.map((MediaCollectionItemRow e) => e.collectionId),
      );
    }
    for (final int cid in ids.difference(stillPopulated)) {
      await _dropMediaCollectionRow(cid);
    }
  });

  // ── collection tombstones (成员移出/合集删除墓碑, schema v40) ─────
  // 多端库联合视图 §2.3：合集跨端并集同步的防复活地基。表结构见
  // [CollectionMemberTombstones]（自然键 + 空哨兵行 = 合集级墓碑）。

  /// 全部墓碑行（成员移出 + 合集级哨兵），同步引擎构建本地清单用。
  Future<List<CollectionMemberTombstoneRow>>
  getAllCollectionMemberTombstones() =>
      select(collectionMemberTombstones).get();

  /// 按自然键取合集行（同步应用端把清单自然键解析回本地自增 id）。表无 (name,
  /// collectionType) 唯一约束（历史 schema），万一重名取 id 最小行，与
  /// [getPrimaryCollectionIdByEntry] 的折叠方向一致。
  Future<MediaCollectionRow?> getMediaCollectionByNaturalKey(
    String name,
    String collectionType,
  ) =>
      (select(mediaCollections)
            ..where(
              (t) =>
                  t.name.equals(name) & t.collectionType.equals(collectionType),
            )
            ..orderBy([(t) => OrderingTerm(expression: t.id)])
            ..limit(1))
          .getSingleOrNull();

  /// [keys] 这些自然键各自的合集行；没有的不在表里。重名取 id 最小的一行
  /// （同 `getMediaCollectionByNaturalKey`）。
  Future<Map<MediaCollectionNaturalKey, MediaCollectionRow>>
  getMediaCollectionsByNaturalKeys(
    Iterable<MediaCollectionNaturalKey> keys,
  ) async {
    final Set<MediaCollectionNaturalKey> wanted = keys.toSet();
    final Map<MediaCollectionNaturalKey, MediaCollectionRow> out =
        <MediaCollectionNaturalKey, MediaCollectionRow>{};
    if (wanted.isEmpty) return out;
    for (final MediaCollectionRow row
        in await (select(mediaCollections)
              ..where(
                ($MediaCollectionsTable t) => t.name.isInKeys(<String>{
                  for (final MediaCollectionNaturalKey key in wanted) key.name,
                }),
              )
              ..orderBy(<OrderingTerm Function($MediaCollectionsTable)>[
                ($MediaCollectionsTable t) => OrderingTerm(expression: t.id),
              ]))
            .get()) {
      final MediaCollectionNaturalKey key = (
        name: row.name,
        type: row.collectionType,
      );
      if (wanted.contains(key)) out.putIfAbsent(key, () => row);
    }
    return out;
  }

  /// [getMediaCollectionByNaturalKey] 的批量版：名字 → 合集行。
  Future<Map<String, MediaCollectionRow>> getMediaCollectionsByName(
    String collectionType,
    Iterable<String> names,
  ) async {
    final Map<String, MediaCollectionRow> out = <String, MediaCollectionRow>{};
    if (names.isEmpty) return out;
    for (final MediaCollectionRow row
        in await (select(mediaCollections)
              ..where(
                (t) =>
                    t.name.isInKeys(names) &
                    t.collectionType.equals(collectionType),
              )
              ..orderBy([(t) => OrderingTerm(expression: t.id)]))
            .get()) {
      out.putIfAbsent(row.name, () => row);
    }
    return out;
  }

  /// 名字在 [names] 里、类型是 [collectionType] 的合集各自的墓碑；一条都没有的不在结果里。
  Future<Map<String, CollectionTombstones>> getCollectionTombstonesOf(
    String collectionType,
    Iterable<String> names,
  ) async {
    final Map<String, CollectionTombstones> out =
        <String, CollectionTombstones>{};
    if (names.isEmpty) return out;
    for (final CollectionMemberTombstoneRow row
        in await (select(collectionMemberTombstones)..where(
              (t) =>
                  t.collectionName.isInKeys(names) &
                  t.collectionType.equals(collectionType),
            ))
            .get()) {
      final bool whole =
          row.mediaType == FushiDatabase.collectionTombstoneSentinel &&
          row.entryKey == FushiDatabase.collectionTombstoneSentinel;
      final CollectionTombstones? known = out[row.collectionName];
      final Set<CollectionMemberKey> removed =
          known?.removed ?? <CollectionMemberKey>{};
      if (!whole) {
        removed.add((mediaType: row.mediaType, entryKey: row.entryKey));
      }
      out[row.collectionName] = (
        deleted: whole || (known?.deleted ?? false),
        removed: removed,
      );
    }
    return out;
  }

  /// 该自然键是否存在**合集级**删除墓碑（空哨兵行）。
  ///
  /// BUG-1739：扫描/自动归组等**非用户显式**的合集创建路径用它判「用户删过
  /// 这个合集」——有墓碑就不自动重建，否则删除会被下一次来源重扫按自然键
  /// 原样撤销（用户视角＝「合集无法删除」）。用户显式重建仍走
  /// [createMediaCollection]（清墓碑 = 撤销删除），两种意图各有一个入口。
  Future<bool> hasCollectionDeletionTombstone(
    String name,
    String collectionType,
  ) async =>
      await (select(collectionMemberTombstones)
            ..where(
              (t) =>
                  t.collectionName.equals(name) &
                  t.collectionType.equals(collectionType) &
                  t.mediaType.equals(
                    FushiDatabase.collectionTombstoneSentinel,
                  ) &
                  t.entryKey.equals(FushiDatabase.collectionTombstoneSentinel),
            )
            ..limit(1))
          .getSingleOrNull() !=
      null;

  /// 该自然键的合集级删除哨兵是存量清理写的（v186 `auto_pruned`，BUG-5601）。
  Future<bool> _isAutoPrunedCollectionDeletion(
    String name,
    String collectionType,
  ) async =>
      await (select(collectionMemberTombstones)
            ..where(
              (t) =>
                  t.collectionName.equals(name) &
                  t.collectionType.equals(collectionType) &
                  t.mediaType.equals(
                    FushiDatabase.collectionTombstoneSentinel,
                  ) &
                  t.entryKey.equals(FushiDatabase.collectionTombstoneSentinel) &
                  t.autoPruned.equals(true),
            )
            ..limit(1))
          .getSingleOrNull() !=
      null;

  /// 删掉该自然键的**合集级**删除墓碑（空哨兵行）＝撤销「用户删了这个合集」。
  /// 只供用户显式重建 / 显式加入的入口用（[createMediaCollection]、
  /// [adoptRemoteCollectionMember] 的 `userIntent`）；成员墓碑不动。
  Future<int> _clearCollectionDeletionTombstone(
    String name,
    String collectionType,
  ) => _clearCollectionDeletionTombstones(<String>[name], collectionType);

  Future<int> _clearCollectionDeletionTombstones(
    Iterable<String> names,
    String collectionType,
  ) =>
      (delete(collectionMemberTombstones)..where(
            (t) => _isCollectionDeletionTombstone(t, names, collectionType),
          ))
          .go();

  static Expression<bool> _isCollectionDeletionTombstone(
    $CollectionMemberTombstonesTable t,
    Iterable<String> names,
    String collectionType,
  ) =>
      t.collectionName.isInKeys(names) &
      t.collectionType.equals(collectionType) &
      t.mediaType.equals(FushiDatabase.collectionTombstoneSentinel) &
      t.entryKey.equals(FushiDatabase.collectionTombstoneSentinel);

  /// upsert 一条墓碑（重复移出刷新 deletedAt，单行 LWW）。
  Future<void> upsertCollectionMemberTombstone({
    required String collectionName,
    required String collectionType,
    required String mediaType,
    required String entryKey,
    required int deletedAt,
    String? organizeKey,
    bool organizeMerged = false,
    bool autoPruned = false,
  }) => into(collectionMemberTombstones).insertOnConflictUpdate(
    _localTombstone(
      collectionName: collectionName,
      collectionType: collectionType,
      mediaType: mediaType,
      entryKey: entryKey,
      deletedAt: deletedAt,
      organizeKey: organizeKey,
      organizeMerged: organizeMerged,
      autoPruned: autoPruned,
    ),
  );

  /// 本机写下的一条墓碑行。
  static CollectionMemberTombstonesCompanion _localTombstone({
    required String collectionName,
    required String collectionType,
    required String mediaType,
    required String entryKey,
    required int deletedAt,
    String? organizeKey,
    bool organizeMerged = false,
    bool autoPruned = false,
  }) => CollectionMemberTombstonesCompanion.insert(
    collectionName: collectionName,
    collectionType: collectionType,
    mediaType: mediaType,
    entryKey: entryKey,
    deletedAt: deletedAt,
    // v125：本机亲手移出 / 删除的进库时刻就是 deletedAt——显式清空，免得 upsert
    // 撞上同键旧行时沿用旧的同步进库戳（早于新 deletedAt，对端会误判旧闻）。
    publishedAt: const Value<int?>(null),
    organizeKey: Value(organizeKey),
    organizeMerged: Value(organizeMerged),
    // v186：显式写——撞上同键旧哨兵时不沿用它的「自动清理」标记（本机写的删除都是
    // 用户 / 整理器的，自动清理走 pruneUnusedRemoteSeriesCollections 自己写）。
    autoPruned: Value(autoPruned),
  );

  /// 删一条成员墓碑（重新加入清墓碑；不存在 no-op）。
  Future<void> deleteCollectionMemberTombstone({
    required String collectionName,
    required String collectionType,
    required String mediaType,
    required String entryKey,
  }) =>
      (delete(collectionMemberTombstones)..where(
            (t) =>
                t.collectionName.equals(collectionName) &
                t.collectionType.equals(collectionType) &
                t.mediaType.equals(mediaType) &
                t.entryKey.equals(entryKey),
          ))
          .go();

  /// 同步应用端专用：把某合集自然键下的全部墓碑行整体替换成 [rows]（本地墓碑
  /// 镜像合并后清单；是否含合集级哨兵行由 rows 决定）。
  Future<void> replaceCollectionTombstonesFor(
    String collectionName,
    String collectionType,
    List<CollectionMemberTombstonesCompanion> rows,
  ) => replaceCollectionTombstones(
    <MediaCollectionNaturalKey, List<CollectionMemberTombstonesCompanion>>{
      (name: collectionName, type: collectionType): rows,
    },
  );

  /// [replaceCollectionTombstonesFor] 的批量版：每个自然键名下的墓碑换成它的那几行，
  /// 整批一次写完。
  Future<void> replaceCollectionTombstones(
    Map<MediaCollectionNaturalKey, List<CollectionMemberTombstonesCompanion>>
    rowsByCollection,
  ) async {
    if (rowsByCollection.isEmpty) return;
    await batch((Batch batch) {
      for (final MapEntry<
            MediaCollectionNaturalKey,
            List<CollectionMemberTombstonesCompanion>
          >
          e
          in rowsByCollection.entries) {
        batch.deleteWhere(
          collectionMemberTombstones,
          ($CollectionMemberTombstonesTable t) =>
              t.collectionName.equals(e.key.name) &
              t.collectionType.equals(e.key.type),
        );
        batch.insertAll(collectionMemberTombstones, e.value);
      }
    });
  }

  /// 同步应用端专用：orderUpdatedAt 镜像成清单里的值（不是 now——同步应用不是
  /// 人为改序，写 now 会让两端时间戳互相追赶、掩盖真正的手动序 LWW）。
  Future<void> setCollectionOrderUpdatedAt(int id, int orderUpdatedAtMs) =>
      (update(
        mediaCollections,
      )..where((t) => t.id.equals(_persistedCollectionId(id)))).write(
        MediaCollectionsCompanion(orderUpdatedAt: Value(orderUpdatedAtMs)),
      );

  /// 同步应用端专用：按显式 sortIndex upsert 一条成员行（不走尾插、不清墓碑——
  /// 墓碑状态由清单镜像 [replaceCollectionTombstonesFor] 统一处理）。
  ///
  /// [pinnedByUser]（v159）与本机已有值取或：清单说了 1 就升到 1，清单没说（0 /
  /// 旧对端缺字段）不把本机的 1 改回 0。
  Future<void> upsertCollectionItemAt(
    int collectionId,
    String mediaType,
    String entryKey,
    int sortIndex, {
    bool pinnedByUser = false,
  }) => writeCollectionItems(
    upserts: <CollectionItemWrite>[
      (
        collectionId: collectionId,
        mediaType: mediaType,
        entryKey: entryKey,
        sortIndex: sortIndex,
        pinnedByUser: pinnedByUser,
      ),
    ],
  );

  /// 同步应用端专用：删一条成员行（不写墓碑、不触发移空自删——空壳收尾由同步
  /// 应用端按合并后清单统一决定）。
  Future<void> deleteCollectionItemRaw(
    int collectionId,
    String mediaType,
    String entryKey,
  ) => writeCollectionItems(
    deletes: <({int collectionId, String mediaType, String entryKey})>[
      (collectionId: collectionId, mediaType: mediaType, entryKey: entryKey),
    ],
  );

  /// 同步应用端专用：一批成员行先删后写，一次写完。[upserts] 每条的语义见
  /// [upsertCollectionItemAt]，[deletes] 见 [deleteCollectionItemRaw]。
  Future<void> writeCollectionItems({
    Iterable<({int collectionId, String mediaType, String entryKey})> deletes =
        const <({int collectionId, String mediaType, String entryKey})>[],
    Iterable<CollectionItemWrite> upserts = const <CollectionItemWrite>[],
  }) async {
    if (deletes.isEmpty && upserts.isEmpty) return;
    await batch((Batch batch) {
      for (final ({int collectionId, String mediaType, String entryKey}) d
          in deletes) {
        batch.deleteWhere(
          mediaCollectionItems,
          ($MediaCollectionItemsTable t) =>
              t.collectionId.equals(d.collectionId) &
              t.mediaType.equals(d.mediaType) &
              t.entryKey.equals(d.entryKey),
        );
      }
      for (final CollectionItemWrite w in upserts) {
        batch.insert(
          mediaCollectionItems,
          MediaCollectionItemsCompanion.insert(
            collectionId: w.collectionId,
            mediaType: w.mediaType,
            entryKey: w.entryKey,
            sortIndex: Value(w.sortIndex),
            pinnedByUser: Value<bool>(w.pinnedByUser),
          ),
          onConflict: DoUpdate(
            ($MediaCollectionItemsTable old) =>
                MediaCollectionItemsCompanion.custom(
                  sortIndex: Variable<int>(w.sortIndex),
                  pinnedByUser:
                      old.pinnedByUser | Variable<bool>(w.pinnedByUser),
                ),
          ),
        );
      }
    });
  }

  /// 同步应用端专用：一批合集行各改各的列（id → 要写的列），一次写完。
  Future<void> updateMediaCollectionRows(
    Map<int, MediaCollectionsCompanion> updates,
  ) async {
    if (updates.isEmpty) return;
    await batch((Batch batch) {
      for (final MapEntry<int, MediaCollectionsCompanion> e
          in updates.entries) {
        final int id = _persistedCollectionId(e.key);
        batch.update(
          mediaCollections,
          e.value,
          where: ($MediaCollectionsTable t) => t.id.equals(id),
        );
      }
    });
  }

  /// 同步应用端专用：原样删除合集行 + 其全部成员引用行，**不写任何墓碑**——
  /// 墓碑状态由同步应用端按合并后清单镜像（对比用户路径
  /// [deleteMediaCollection] 会写 now 时间戳的合集级墓碑）。
  Future<void> deleteMediaCollectionRaw(int id) => transaction(() async {
    _requirePersistedCollectionId(id);
    await _carryCollectionPrivacyToMembers(
      id,
      <({String mediaType, String entryKey})>[
        for (final MediaCollectionItemRow m in await getCollectionItems(id))
          (mediaType: m.mediaType, entryKey: m.entryKey),
      ],
    );
    await (delete(
      mediaCollectionItems,
    )..where((t) => t.collectionId.equals(id))).go();
    await _dropMediaCollectionRow(id);
  });

  /// 删一行合集，连同按合集 id 挂着、没有外键 cascade 的引用：合集标签映射与作品
  /// 图谱里以它为端点（`video_collection:<id>`）的连接（BUG-5462）。全部删合集路径
  /// （用户删除、移空自删、删条目连带清空、同步解散）都经这里，调用方负责事务与成员行。
  ///
  /// 连接**物理删除**而不是写墓碑：本机合集 id 自增不复用，端点一旦删掉就再也解析
  /// 不回来，留着只是「不在库中」的死卡；墓碑在这里也不对——它的语义是「用户否决了
  /// 这一对」。跨端不受影响：作品图谱同步按合集自然键 `<type>:<name>` 对齐，本机没有
  /// 该合集的连接本来就不发出、对端发来也跳过（`media_link_sync.dart`）；同名合集
  /// 以后再出现，对端的连接会照常同步回来。整理器撤销要还原的连接由
  /// [FushiDatabase.captureMediaCollectionSnapshot] 在删之前记下。返回删掉的合集行数。
  Future<int> _dropMediaCollectionRow(int id) async {
    final String key = collectionTagEntryKey(id);
    await deleteTagAssignmentsForHost(TagHostKind.collection, key);
    final String kind = MediaLinkKind.videoCollection.dbValue;
    await (delete(mediaLinks)..where(
          (t) =>
              (t.fromKind.equals(kind) & t.fromKey.equals(key)) |
              (t.toKind.equals(kind) & t.toKey.equals(key)),
        ))
        .go();
    return (delete(mediaCollections)..where((t) => t.id.equals(id))).go();
  }

  // ── audio cues ──────────────────────────────────────────────────
  // [bookKey] is the owner key: either an audiobook bookKey OR an srt_books.uid
  // (SRT books still key their cues on their own uid string).
  Future<List<AudioCueRow>> getCuesForChapter(
    String bookKey,
    String chapterHref,
  ) =>
      (select(audioCues)
            ..where(
              (t) =>
                  t.bookKey.equals(bookKey) & t.chapterHref.equals(chapterHref),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.sentenceIndex)]))
          .get();

  Future<List<AudioCueRow>> getCuesForBook(String bookKey) =>
      (select(audioCues)
            ..where((t) => t.bookKey.equals(bookKey))
            ..orderBy([
              (t) => OrderingTerm.asc(t.audioFileIndex),
              (t) => OrderingTerm.asc(t.startMs),
              (t) => OrderingTerm.asc(t.sentenceIndex),
            ]))
          .get();

  /// [bookKeys] 里名下有 cue 的命名空间（[chapterHref] 非空时只看那一章）；只探
  /// `idx_audio_cues_book_chapter_sentence`，不读 cue 行。
  Future<Set<String>> bookKeysWithCues(
    Iterable<String> bookKeys, {
    String? chapterHref,
  }) async {
    final List<String> keys = bookKeys.toSet().toList(growable: false);
    if (keys.isEmpty) return const <String>{};
    final List<QueryRow> rows = await customSelect(
      'SELECT k.value AS book_key FROM ($sqlKeyRows) AS k '
      'WHERE EXISTS (SELECT 1 FROM audio_cues c WHERE c.book_key = k.value'
      '${chapterHref == null ? '' : ' AND c.chapter_href = ?'})',
      variables: <Variable<Object>>[
        sqlKeyParameter(keys),
        if (chapterHref != null) Variable<String>(chapterHref),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{audioCues},
    ).get();
    return <String>{for (final QueryRow r in rows) r.read<String>('book_key')};
  }

  /// [bookKey]（给了 [chapterHref] 就只算那一章）这组 cue 的版本：条数 + 最大行号。只走
  /// 索引，不读 cue 正文。cue 只会整组删掉重插（[replaceCuesForBook] / 删书 / 备份合并的
  /// 整行插入），行号是 AUTOINCREMENT、删了也不复用，所以换过一组就一定变——哪条连接、
  /// 裸 SQL 还是 DAO 写的都一样。没有原地改 cue 的写口（守卫
  /// `audiobook_cue_store_guard_test`）：加了就得一并改这里的判据。
  Future<({int count, int maxId})> audioCueVersion(
    String bookKey, {
    String? chapterHref,
  }) async {
    final QueryRow row = await customSelect(
      'SELECT COUNT(*) AS n, COALESCE(MAX(id), 0) AS m FROM audio_cues '
      'WHERE book_key = ?${chapterHref == null ? '' : ' AND chapter_href = ?'}',
      variables: <Variable<Object>>[
        Variable<String>(bookKey),
        if (chapterHref != null) Variable<String>(chapterHref),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{audioCues},
    ).getSingle();
    return (count: row.read<int>('n'), maxId: row.read<int>('m'));
  }

  /// 这组 cue 里每个音频文件下标的最大 `end_ms`（范围同 [audioCueVersion]）。全书毫秒的
  /// 换算只需要这个，不必把整本 cue 读回来。
  Future<Map<int, int>> audioCueMaxEndByFile(
    String bookKey, {
    String? chapterHref,
  }) async => <int, int>{
    for (final QueryRow row in await customSelect(
      'SELECT audio_file_index AS f, MAX(end_ms) AS e FROM audio_cues '
      'WHERE book_key = ?${chapterHref == null ? '' : ' AND chapter_href = ?'} '
      'GROUP BY audio_file_index',
      variables: <Variable<Object>>[
        Variable<String>(bookKey),
        if (chapterHref != null) Variable<String>(chapterHref),
      ],
      readsFrom: <ResultSetImplementation<dynamic, dynamic>>{audioCues},
    ).get())
      row.read<int>('f'): row.read<int>('e'),
  };

  Future<AudioCueRow?> findCue(
    String bookKey,
    String chapterHref,
    int sentenceIndex,
  ) =>
      (select(audioCues)..where(
            (t) =>
                t.bookKey.equals(bookKey) &
                t.chapterHref.equals(chapterHref) &
                t.sentenceIndex.equals(sentenceIndex),
          ))
          .getSingleOrNull();

  /// 整组替换命名空间 [bookKey] 下的 cue。cue 落在哪个命名空间**只由 [bookKey] 决定**：
  /// 每条 companion 自带的 `book_key` 一律改写成 [bookKey]。调用方解析字幕时手上常是
  /// 另一个键（字幕书 uid），若照 companion 写，就会先删空 [bookKey] 再把新 cue 写进别的
  /// 命名空间——会话按身份读 [bookKey]，换完字幕 cue 全丢（v183 I1 复审）。
  Future<void> replaceCuesForBook(
    String bookKey,
    List<AudioCuesCompanion> cues,
  ) => replaceCuesForBooks(<String, List<AudioCuesCompanion>>{bookKey: cues});

  /// [replaceCuesForBook] 的批量版（bookKey → 新的全部 cue）：一个事务、一句删、一批插。
  Future<void> replaceCuesForBooks(
    Map<String, List<AudioCuesCompanion>> cuesByBook,
  ) => transaction(() async {
    if (cuesByBook.isEmpty) return;
    await (delete(
      audioCues,
    )..where((t) => t.bookKey.isInKeys(cuesByBook.keys))).go();
    await batch((b) {
      cuesByBook.forEach((String bookKey, List<AudioCuesCompanion> cues) {
        for (final AudioCuesCompanion c in cues) {
          b.insert(audioCues, c.copyWith(bookKey: Value<String>(bookKey)));
        }
      });
    });
  });

  /// 命名空间 [bookKey] 下这组 cue 的代次：整组换过就变，没换就不变；不读 cue 内容（只扫
  /// `idx_audio_cues_book_chapter_sentence`）。没有 cue 也是一个确定的值。
  ///
  /// cue 只有 [replaceCuesForBook] 一个改写口，它先删后插，而主键是 AUTOINCREMENT——用过的
  /// id 不会再发，所以换过的一组 id 必与之前的不同。同样的内容重写一遍代次也会变，要比
  /// 内容的调用方另算（有声书的内容指纹）。
  Future<String> cueGenerationOf(String bookKey) async {
    final Expression<int> count = audioCues.id.count();
    final Expression<int> first = audioCues.id.min();
    final Expression<int> last = audioCues.id.max();
    final TypedResult row =
        await (selectOnly(audioCues)
              ..addColumns(<Expression<int>>[count, first, last])
              ..where(audioCues.bookKey.equals(bookKey)))
            .getSingle();
    return '${row.read(count) ?? 0}:${row.read(first) ?? 0}:'
        '${row.read(last) ?? 0}';
  }

  // ── srt books ───────────────────────────────────────────────────
  Future<List<SrtBookRow>> getAllSrtBooks() => (select(
    srtBooks,
  )..orderBy([(t) => OrderingTerm.desc(t.importedAt)])).get();

  Future<SrtBookRow?> getSrtBookByUid(String uid) =>
      (select(srtBooks)..where((t) => t.uid.equals(uid))).getSingleOrNull();

  Future<SrtBookRow?> getSrtBookByBookKey(String bookKey) => (select(
    srtBooks,
  )..where((t) => t.bookKey.equals(bookKey))).getSingleOrNull();

  /// 冲突解析与 `insertOnConflictUpdate` 相同（按主键 `id`），只多一条 v118 规则：
  /// `localAddedAt`（本机开始拥有的时刻）插入时未携带 → now，冲突转更新时**永不
  /// 改写**——整行 save 是编辑，不是重新拥有（语义见 [FushiDatabase.insertEpubBook]）。
  Future<void> upsertSrtBook(SrtBooksCompanion book) {
    final LibraryInsertCapture? capture = LibraryInsertCapture._of(this);
    // uid 是唯一键，冲突更新只认自增主键。带 id 的 save 一律当编辑。
    if (capture == null || book.id.present || !book.uid.present)
      return _saveSrtBook(book);
    return transaction(() async {
      await _saveSrtBook(book);
      await capture._record(await getSrtBookByUid(book.uid.value));
    });
  }

  Future<void> _saveSrtBook(SrtBooksCompanion book) => into(srtBooks).insert(
    book.localAddedAt.present
        ? book
        : book.copyWith(
            localAddedAt: Value<int?>(DateTime.now().millisecondsSinceEpoch),
          ),
    onConflict: DoUpdate(
      (_) => book.copyWith(localAddedAt: const Value<int?>.absent()),
    ),
  );

  /// Deletes the SRT book row + its cues. Returns the number of srt_books rows
  /// actually removed (0 when [uid] matched no row) so batch deletion can count
  /// only genuine deletions instead of optimistically assuming success
  /// (BUG-439).
  Future<int> deleteSrtBookByUid(String uid) => transaction(() async {
    await (delete(audioCues)..where((t) => t.bookKey.equals(uid))).go();
    // TODO-616：同事务清 shelf_entry（mediaType='srt'、entryKey=uid）。
    await deleteShelfEntry(MediaKind.srt, uid);
    // v83 顺手修的历史缺口：srt 删除此前不清合集成员行（与 epub 同修，
    // 见 deleteEpubBook）。
    await removeEntryFromAllCollections(MediaKind.srt, uid);
    await deleteTagAssignmentsForHost(TagHostKind.srt, uid);
    // v155：单本刮削资料 / 附加图（逻辑外键）同事务清。
    await _purgeItemScrapeRows(this, MediaKind.srt, <String>[uid]);
    // v137：远端音频绑定同事务清（逻辑外键，没有级联）。
    await (delete(
      remoteAudioBindings,
    )..where((t) => t.srtBookUid.equals(uid))).go();
    await deleteMediaServerBookLinksOf(hostKind: 'srt', uids: <String>[uid]);
    return (delete(srtBooks)..where((t) => t.uid.equals(uid))).go();
  });

  // ── media server book links（v195，设备本地）───────────────────────
  /// 归属或任一侧的阅读 / 收听位置变了：书类进度同步据此重新对账。
  Stream<void> mediaServerBookProgressChanges() => tableUpdates(
    TableUpdateQuery.onAllTables([
      readerPositions,
      mangaChapterStates,
      audiobookProgressRecords,
      mediaServerBookLinks,
    ]),
  );

  Future<List<MediaServerBookLinkRow>> getAllMediaServerBookLinks() =>
      select(mediaServerBookLinks).get();

  Future<MediaServerBookLinkRow?> getMediaServerBookLink(
    String hostKind,
    String hostUid,
  ) =>
      (select(mediaServerBookLinks)..where(
            (t) => t.hostKind.equals(hostKind) & t.hostUid.equals(hostUid),
          ))
          .getSingleOrNull();

  /// 按主键插入或整行覆盖。
  Future<void> upsertMediaServerBookLink(MediaServerBookLinksCompanion row) =>
      into(mediaServerBookLinks).insertOnConflictUpdate(row);

  /// 只改 [row] 里给出的列，而且只在这行还指着 [accountId] 的 [itemId] 时改：网络请求期间
  /// 归属换了 / 书删了，旧请求的结果不得写进新归属。
  Future<void> updateMediaServerBookLink(
    MediaServerBookLinksCompanion row, {
    required String accountId,
    required String itemId,
  }) async {
    await (update(mediaServerBookLinks)..where(
          (t) =>
              t.hostKind.equals(row.hostKind.value) &
              t.hostUid.equals(row.hostUid.value) &
              t.accountId.equals(accountId) &
              t.itemId.equals(itemId),
        ))
        .write(row);
  }

  /// 删除书 / 有声书时同事务清归属（逻辑外键）。
  Future<void> deleteMediaServerBookLinksOf({
    required String hostKind,
    required Iterable<String> uids,
  }) async {
    if (uids.isEmpty) return;
    await (delete(
          mediaServerBookLinks,
        )..where((t) => t.hostKind.equals(hostKind) & t.hostUid.isInKeys(uids)))
        .go();
  }

  /// 字幕书 uid → 播放状态的命名空间（身份的 `progress_key`；没有身份的老行是 uid 本身）。
  /// 与 `SrtBookRepository.stateKeyOf` 同口径的批读。
  Future<Map<String, String>> srtBookProgressKeysOf(
    Iterable<String> uids,
  ) async {
    if (uids.isEmpty) return const <String, String>{};
    final List<TypedResult> rows =
        await (selectOnly(srtBooks).join(<Join>[
                leftOuterJoin(
                  audiobookIdentities,
                  audiobookIdentities.audiobookId.equalsExp(
                    srtBooks.audiobookId,
                  ),
                ),
              ])
              ..addColumns(<Expression<Object>>[
                srtBooks.uid,
                audiobookIdentities.progressKey,
              ])
              ..where(srtBooks.uid.isInKeys(uids)))
            .get();
    return <String, String>{
      for (final TypedResult row in rows)
        row.read(srtBooks.uid)!:
            row.read(audiobookIdentities.progressKey) ??
            row.read(srtBooks.uid)!,
    };
  }

  // ── remote audio bindings（v137，设备本地）─────────────────────────
  Future<RemoteAudioBindingRow?> getRemoteAudioBinding(String srtBookUid) =>
      (select(
        remoteAudioBindings,
      )..where((t) => t.srtBookUid.equals(srtBookUid))).getSingleOrNull();

  Future<List<RemoteAudioBindingRow>> getAllRemoteAudioBindings() =>
      select(remoteAudioBindings).get();

  /// 按 [RemoteAudioBindingsCompanion.srtBookUid] 插入或整行覆盖。
  Future<void> upsertRemoteAudioBinding(RemoteAudioBindingsCompanion row) =>
      into(remoteAudioBindings).insertOnConflictUpdate(row);

  /// 只改进度同步的时刻列（`local_progress_at` / `server_progress_at` /
  /// `progress_synced_at`，v138）。不读改写整行：本机写入时间与「对齐」两路回调
  /// 并发落库，整行覆盖会互相盖掉对方刚写的列。没有这行（绑定已删）时是空操作。
  Future<void> updateRemoteAudioProgressMarks(
    String srtBookUid, {
    int? localProgressAt,
    int? serverProgressAt,
    int? progressSyncedAt,
  }) async {
    final RemoteAudioBindingsCompanion marks = RemoteAudioBindingsCompanion(
      localProgressAt: localProgressAt == null
          ? const Value<int?>.absent()
          : Value<int?>(localProgressAt),
      serverProgressAt: serverProgressAt == null
          ? const Value<int?>.absent()
          : Value<int?>(serverProgressAt),
      progressSyncedAt: progressSyncedAt == null
          ? const Value<int?>.absent()
          : Value<int?>(progressSyncedAt),
    );
    await (update(
      remoteAudioBindings,
    )..where((t) => t.srtBookUid.equals(srtBookUid))).write(marks);
  }

  Future<int> deleteRemoteAudioBinding(String srtBookUid) => (delete(
    remoteAudioBindings,
  )..where((t) => t.srtBookUid.equals(srtBookUid))).go();

  // ── reader positions ────────────────────────────────────────────
  // v82 起键 = 书稳定 uid（epub 书 = epub_books.uid；非 epub 域沿用其既有
  // 稳定键）。调用方持 bookKey 时先经 resolveEpubBookUid 换算。
  Future<ReaderPositionRow?> getReaderPosition(String bookUid) => (select(
    readerPositions,
  )..where((t) => t.bookUid.equals(bookUid))).getSingleOrNull();

  /// BUG-777: bulk read for the shelf's "last read at" map (bookUid ->
  /// updatedAt). One query instead of N per-book lookups.
  Future<List<ReaderPositionRow>> getAllReaderPositions() =>
      select(readerPositions).get();

  /// [bookUids] 这些书的阅读位置，按 bookUid 建表（无行的书不在结果里）。按 500 个
  /// 一批查（SQLite 绑定变量上限）。
  Future<Map<String, ReaderPositionRow>> getReaderPositionsFor(
    Iterable<String> bookUids,
  ) async {
    final List<String> uids = bookUids.toSet().toList();
    final Map<String, ReaderPositionRow> out = <String, ReaderPositionRow>{};
    const int chunkSize = 500;
    for (int i = 0; i < uids.length; i += chunkSize) {
      final List<String> chunk = uids.sublist(
        i,
        i + chunkSize > uids.length ? uids.length : i + chunkSize,
      );
      for (final ReaderPositionRow row in await (select(
        readerPositions,
      )..where((t) => t.bookUid.isInKeys(chunk))).get()) {
        out[row.bookUid] = row;
      }
    }
    return out;
  }

  /// 书级进度任一写入的数据层信号（不带内容，消费方自己重读）：`reader_positions` 与
  /// `manga_chapter_states` 两张表——漫画的书级进度是章状态的投影（设计 §3.9）。
  ///
  /// 写者不止本机阅读器与本机发起的同步：本机作为互联 host 时，对端经
  /// `putBookProgress` 推来的进度也落这两张表，而那条路径不经过本机同步收尾的
  /// 刷新通知。库页据此失效进度缓存，任何写入者天然覆盖。
  Stream<void> watchBookPositionsChanged() => tableUpdates(
    TableUpdateQuery.onAllTables(<ResultSetImplementation<dynamic, dynamic>>[
      readerPositions,
      mangaChapterStates,
    ]),
  ).map((_) {});

  /// 写一行 `reader_positions`。**只收非漫画书**（设计 §3.9）：漫画的进度唯一真相源是
  /// `manga_chapter_states`（`BookProgressShape`）；漫画书的 uid 写到这里是调用方走错了口，
  /// 抛 [ArgumentError]，不静默留一份第二真相。
  ///
  /// 整行 upsert。它是书级落库原语 [_FushiDbContentMisc.putBookPosition] 文字书分支的
  /// 后端；产品代码里只有书级进度仓 `ReaderProgressStore`（`fushi_audio`）经那个原语落库
  /// （BUG-5905）：裁决（比较后写入、来源时刻、会话基线）都在那里，别处直接调就绕开了
  /// 裁决——analyzer 规则 `fushi_reader_position_single_writer` 守着两个入口。
  Future<void> upsertReaderPosition(ReaderPositionsCompanion pos) async {
    await _requireNonMangaPositionOwner(pos.bookUid.value);
    await into(readerPositions).insert(
      pos,
      onConflict: DoUpdate((old) => pos, target: [readerPositions.bookUid]),
    );
  }

  /// [bookUid] 是漫画书时抛 [ArgumentError]（`reader_positions` 不收漫画，见
  /// [upsertReaderPosition]）。不在 `epub_books` 里的 uid（字幕书等非 epub 域）放行。
  Future<void> _requireNonMangaPositionOwner(String bookUid) async {
    final String? format =
        await (selectOnly(epubBooks)
              ..addColumns(<Expression<Object>>[epubBooks.format])
              ..where(epubBooks.uid.equalsIndexedKey(bookUid))
              ..limit(1))
            .map((TypedResult r) => r.read(epubBooks.format))
            .getSingleOrNull();
    if (format == BookFormat.manga.dbValue) {
      throw ArgumentError.value(
        bookUid,
        'bookUid',
        'manga progress lives in manga_chapter_states, not reader_positions',
      );
    }
  }
}

/// 合集写入口的负 id 解析（BUG-5601）：负 id 是视频库叠加出来、还没落库的虚拟合集。
/// 用户动作写到它时经 [VirtualCollectionHooks.materialize] 先物化成真合集（同一部剧的
/// 全部成员按收养规则落库并钉住）再写，各个写入口不必逐个先物化；没装钩子（纯核心 /
/// 服务端）或物化不出来时报错，不悄悄写出 `collection_id < 0` 的脏行。
Future<int> _writableCollectionId(int id) async {
  if (id > 0) return id;
  final Future<int> Function(int id)? materialize =
      VirtualCollectionHooks.materialize;
  if (id == 0 || materialize == null) _requirePersistedCollectionId(id);
  return materialize!(id);
}

/// 同步应用端 / 自动路径的护栏：这些入口只会拿到真合集 id，负 id 说明上游漏了物化。
void _requirePersistedCollectionId(int id) {
  if (id <= 0) {
    throw ContractError.value(
      id,
      'collectionId',
      'virtual collection must be materialized before writing',
    );
  }
}

int _persistedCollectionId(int id) {
  _requirePersistedCollectionId(id);
  return id;
}

/// 虚拟合集（负 id）的解析钩子（BUG-5601）。
///
/// 视频库把媒体服务器目录按剧名叠加成临时分组，分组以负 id 的合集行出现在折叠、详情
/// 页、菜单里。读路径（[FushiDatabase.getMediaCollectionById] /
/// [FushiDatabase.getCollectionItems]）经这里认负 id（已物化的转读真合集），用户写
/// 路径经 [materialize] 先落库，调用方不必逐个分叉。登记表在 fushi_engine
/// （`VirtualCollectionRegistry`）里，进程单例构造时装上钩子。
abstract final class VirtualCollectionHooks {
  static MediaCollectionRow? Function(int id)? rowOf;
  static List<MediaCollectionItemRow>? Function(int id)? itemsOf;

  /// 已物化的虚拟 id → 真合集 id；还没物化返回 null。
  static int? Function(int id)? materializedIdOf;

  /// 物化虚拟 id，返回真合集 id（失败抛错）。
  static Future<int> Function(int id)? materialize;
}
