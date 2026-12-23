part of '../local_library_host_service.dart';

/// 同步状态域（B4 按域拆出）：Profile 传输、互联 service-config、活动流、聚合快照、合集清单、删除墓碑。
/// 持有自己的装配期依赖（见构造器）。
@hostAssembly
final class LocalLibrarySyncStateHost extends _LibraryHostModule
    with _LocalLibraryHostShared
    implements
        LibrarySyncStateHost,
        DeletionTombstoneHost,
        PeerDeletionReceiptHost,
        PeerPushDeletionGate,
        InterconnectServiceConfigHost,
        TagSyncHost,
        MediaLinkSyncHost,
        BookFinishMarkSyncHost,
        NoticeStateSyncHost,
        VideoArchiveMarkSyncHost,
        HostManifestBodyHost {
  LocalLibrarySyncStateHost({required LibraryHostContext context})
    : super(context);
  @override
  Future<InterconnectServiceConfigSnapshot>
  getInterconnectServiceConfig() async {
    return InterconnectServiceConfigSnapshot.fromPreferences(
      await _db.getAllPrefs(),
    );
  }

  /// host 最近 [limit] 条活动事件（新首页 Activity 面板互联数据源）。
  @override
  Future<List<RemoteActivityEvent>> listActivityEvents({
    int limit = 100,
  }) async {
    // v92：活动流唯一数据源是统一事实面（legacy 活动行 ∪ 段 ∪ 游玩会话合成行），
    // 与本机首页同一份；否则 client 看不到 host 在 v92 之后的任何阅读 / 观看。
    final List<ActivityEventRow> rows = (await loadStatFacts(
      _db,
      activityLimit: limit,
    )).activityRows;
    // 上锁作品的活动行标 locked：对端未解锁时不显示（标题就在行里）。
    final MediaLockSnapshot locks = await MediaLockSnapshot.load(_db);
    return <RemoteActivityEvent>[
      for (final ActivityEventRow r in rows)
        RemoteActivityEvent(
          eventType: r.eventType,
          mediaType: r.mediaType,
          title: r.title,
          dateKey: r.dateKey,
          timestampMs: r.timestampMs,
          mediaKey: r.mediaKey,
          durationMs: r.durationMs,
          charsDelta: r.charsDelta,
          locked: switch (r.mediaKey) {
            final String key when key.isNotEmpty => locks.isSourceKeyLocked(
              key,
            ),
            _ => locks.isTitleLocked(r.title),
          },
        ),
    ];
  }

  // ── 聚合（统计 + 收藏，TODO-1056 phase C）────────────────────────────────────

  /// 读 host 端当前聚合快照的报文体。直接复用云后端 phase B 的
  /// [AggregateSyncService.materializeLocalSnapshot]（同一 DB 读取逻辑，经
  /// [AggregateSyncService.encodeLocalWireBody] 在后台所有者里组装 + 编码），保证
  /// 互联与云通道 materialize 结果字节等价、无第二套实现。
  ///
  /// 浏览历史族按 **host 本机**的「同步浏览历史」裁（默认关）：host 用户没打开就不把
  /// 自己的浏览轨迹发给任何已配对设备，哪怕对端开着。统计 / 收藏仍由 client 侧许可
  /// 裁（既有行为）。
  @override
  Future<Uint8List> getAggregateBody() async =>
      (await getAggregateManifestBody()).bytes;

  /// 上面那份报文体连同 ETag 与收取条件标记；库没变就用上一次的（
  /// [HostManifestBodyCaches.aggregate]）。
  @override
  Future<HostManifestBody> getAggregateManifestBody() =>
      _manifestBodyCaches.value.aggregate.get();

  /// 把 client 上报的聚合快照报文体折叠进 host DB。用
  /// [AggregateSyncService.foldIntoLocal]（先 materialize host 自己 → MAX / 并集
  /// 合并 incoming → apply），保证 host 侧也满足 never-shrinks：client 上报的某字段
  /// 即便小于 host 当前值（并发 / GET 后 host 又涨），MAX 折叠让 host 值不被缩小；
  /// 幂等（重复 apply 同一快照不变）；删除不跨端传播。经 [_runSyncStateExclusive]
  /// 与本机出站同步的聚合落库串行，避免读-改-写交错丢更新；**不**排在 host 自己的
  /// 整轮同步后面（BUG-2717：否则对端 PUT 15s 拿不到响应头即超时）。
  ///
  /// host 没打开「同步浏览历史」时，对端上报的历史族（含墓碑）整族丢弃不落库——与
  /// GET 同一判据，host 不参与历史同步就两个方向都不参与。
  ///
  /// HBK-AUDIT-028：解码、裁剪、重读、合并、写回都在
  /// [AggregateSyncService.applyWireBody] 的后台所有者里做；写锁照旧包住「重读 →
  /// 合并 → 写回」（解码在锁外，不拉长锁的持有时间）。
  @override
  Future<bool> applyAggregateBody(Uint8List body) async =>
      _aggregateInbound().applyWireBody(
        body,
        stats: true,
        favorites: true,
        webHistory: await readWebHistorySyncEnabled(_db),
      );

  /// [applyAggregateBody]，并回执哪些行没收（client 带了要回执的头才走这里）。
  /// [heldEtag] 给了就把落库之后的正文也算出来（顺手进 [HostManifestBodyCaches.aggregate]，
  /// 下一次 GET 不必再算），回执附上相对它的增量。
  ///
  /// 库连接与它的缓存在第一个 await 之前一起取定：中途库换代，算出来的仍是旧库的正文，
  /// 只许进旧库那份缓存。
  @override
  Future<AggregatePushReceipt?> applyAggregateBodyWithReceipt(
    Uint8List body, {
    String? heldEtag,
  }) async {
    final AggregateSyncService inbound = _aggregateInbound();
    final ({String etag, HostManifestBodyCache bodies})? copyFor =
        heldEtag == null
        ? null
        : (etag: heldEtag, bodies: _manifestBodyCaches.value.aggregate);
    return inbound.applyWireBodyWithReceipt(
      body,
      stats: true,
      favorites: true,
      webHistory: await readWebHistorySyncEnabled(_db),
      copyFor: copyFor,
    );
  }

  AggregateSyncService _aggregateInbound() =>
      AggregateSyncService(_db, localApplyLock: _runSyncStateExclusive);

  // ── 合集清单（多端库联合视图 §2.3 任务5.2）──────────────────────────────────

  /// 读 host 合集全量快照清单。直接复用云后端同一 [loadLocalCollectionManifest]（同一
  /// DB 读取逻辑），保证互联与云通道 materialize 结果字节等价、无第二套实现。
  @override
  Future<CollectionManifest> getCollectionManifest() =>
      loadLocalCollectionManifest(_db);

  /// 把 client 上报的合集清单并入 host DB 并返回合并后清单。
  ///
  /// 与 client 清单内核的合集轮次（app `manifest_sync.part.dart`）核心完全同构，仅
  /// 通道不同：`CollectionSyncEngine.merge`（host 自身 `sync_collections_baseline_ms`
  /// 因果基线）→ [applyCollectionLocalChanges] 把本地变更集落 host DB → 推进 host
  /// 基线 → 返回合并后清单（client 端再拿它重跑引擎收敛，双端同一并集）。
  ///
  /// 基线的角色：区分「未见过的移出/删除墓碑」（新闻 → 生效）与「本端已裁决过、
  /// 成员/合集仍在即代表之后重加/重建」（旧闻 → 活胜）。host 每次合并成功后推进基线，
  /// 使已应用的墓碑成为「旧闻」，日后本端或对端重加时不被旧墓碑再删（收敛正确性依赖
  /// 此推进，见 collection_sync_engine 注释）。
  ///
  /// 经 [_runSyncStateExclusive] 串行：读清单→合并→落库→推基线整体互斥，避免与
  /// 本机出站同步的合集落库交错（BUG-2717：不再等 host 自己的整轮同步）。重放同一
  /// 清单幂等（应用端按目标态调和）。
  @override
  Future<CollectionManifest> mergeCollectionManifest(
    CollectionManifest incoming,
  ) => _mergeCollectionsLocked((int baseline) async {
    final CollectionSyncOutcome outcome = await mergeIncomingCollectionManifest(
      _db,
      incoming,
      lastSyncedAtMs: baseline,
    );
    return (changes: outcome.changes.entries, merged: outcome.merged);
  });

  /// 合集合并的锁内流程（对象接口与报文体接口共用一份）：[merge] 拿 host 自己那本
  /// 基线算出变更集与合并结果 → 变更集落 host DB → 推进基线 → 收敛整理器合集。
  ///
  /// 经 [_runSyncStateExclusive] 串行：读清单→合并→落库→推基线整体互斥，避免与
  /// 本机出站同步的合集落库交错（BUG-2717：不再等 host 自己的整轮同步）。重放同一
  /// 清单幂等（应用端按目标态调和）。
  ///
  /// [reconcile] / [needsConvergence] 让报文体路径把「全表读」的两步放进后台所有者：
  /// 缺省在本 isolate 做（对象接口）。[needsConvergence] 说 false 时跳过整理器合集
  /// 收敛（没有可并的、也没有提议，收敛本身就是 no-op）。
  Future<T> _mergeCollectionsLocked<T>(
    Future<({List<CollectionManifestEntry> changes, T merged})> Function(
      int baseline,
    )
    merge, {
    Future<void> Function()? reconcile,
    Future<bool> Function()? needsConvergence,
  }) async {
    late T merged;
    await _runSyncStateExclusive(() async {
      if (reconcile != null) {
        await reconcile();
      } else {
        await _db.prepareCollectionsForManifest();
      }
      // BUG-1579：host 收 POST 走**自己那本账**（[SyncChannelScope.host]）。它与
      // 本机作为 client 跑的云/互联通道是三条独立的因果轴：共用一个键时，client
      // 通道刚推进的基线会把对端 POST 来的移出墓碑判成旧闻 → 引擎按「活胜」撤销
      // → 再回传给对端，用户的移出被自己另一条通道悄悄撤销。
      final int baseline = await readCollectionsSyncBaselineMs(
        _db,
        SyncChannelScope.host,
      );
      final ({List<CollectionManifestEntry> changes, T merged}) outcome =
          await merge(baseline);
      // 落库在本 isolate：解散合集要回收封面文件，路径根与图片缓存是 host 进程
      // 装配的全局钩子（后台 isolate 里没有）。变更集通常为空或很小。
      await applyCollectionLocalChanges(
        _db,
        CollectionLocalChanges(outcome.changes),
      );
      final int nextBaseline = DateTime.now().millisecondsSinceEpoch;
      await writeCollectionsSyncBaselineMs(
        _db,
        SyncChannelScope.host,
        nextBaseline,
      );
      // v124：基线推进之后再收敛整理器合集（见 convergeCollectionsAfterSync）。
      if (needsConvergence == null || await needsConvergence()) {
        await convergeCollectionsAfterSync(_db, baselineMs: nextBaseline);
      }
      merged = outcome.merged;
    });
    return merged;
  }

  // ── 清单报文体（后台现算，host_manifest_bodies.dart）─────────────────────

  /// 各清单报文体缓存（[HostManifestBodyCaches]）。合集：数据源表有写入即作废（[collectionManifestSourceTables]）；
  /// 下载任务 / 订阅表的写入只在「由下载管理的合集」变了时作废
  /// （[collectionManifestProjectedTables]，下载进行中它们写得勤）。
  /// 其余清单按库变更戳核对（[hostManifestStamp]）。
  ///
  /// 缓存与它的两条表写入订阅都**属于建它时的那条连接**（[LibraryHostContext.bind]）：库换代后第一次
  /// 读就把旧的连同订阅一起收掉、对着新连接重建，不会回旧库的清单与 ETag，也不会挂在已关的旧连接上。
  late final LibraryBound<FushiDatabase, HostManifestBodyCaches>
  _manifestBodyCaches = _context.bind(
    build: (FushiDatabase db) => HostManifestBodyCaches(
      db: db,
      collections: HostManifestBodyCache(
        invalidations: () => collectionManifestInvalidations(db),
        projectedUpdates: () => collectionManifestProjectedUpdates(db),
        projection: () => collectionManifestProjection(db),
        compute: (BodyHistory? previous) =>
            _encodeManifestInBackground(db, kCollectionsManifestKind, previous),
      ),
      compute:
          (
            HostedManifestKind<CanonicalJsonManifest> kind,
            BodyHistory? previous,
          ) => _encodeManifestInBackground(db, kind, previous),
      computeAggregate: (BodyHistory? previous) async =>
          AggregateSyncService(db).encodeLocalWireBody(
            stats: true,
            favorites: true,
            webHistory: await readWebHistorySyncEnabled(db),
            previous: previous,
          ),
    ),
    retire: (HostManifestBodyCaches stale) => stale.close(),
  );

  @override
  Future<HostManifestBody> getManifestBody(
    HostedManifestKind<CanonicalJsonManifest> kind,
  ) => _manifestBodyCaches.value.of(kind).get();

  Future<HostManifestBody> _encodeManifestInBackground(
    FushiDatabase db,
    HostedManifestKind<CanonicalJsonManifest> kind,
    BodyHistory? previous,
  ) async {
    final AggregateSyncOwner owner = await AggregateSyncOwner.spawn(db);
    try {
      final (TransferableTypedData bytes, String etag, BodyHistory history) =
          await owner.run(encodeLocalManifestCommand(kind, previous));
      return HostManifestBody(
        bytes: bytes.materialize().asUint8List(),
        etag: etag,
        history: history,
      );
    } finally {
      await owner.close();
    }
  }

  /// 解码在锁外（不拉长锁的持有时间），合并 / 落库在锁内；JSON 编解码与清单组装
  /// 都在后台所有者里，本 isolate 只落合集变更集（见 [_mergeCollectionsLocked]）。
  @override
  Future<HostManifestMergeResult> mergeManifestBody(
    HostedManifestKind<CanonicalJsonManifest> kind,
    Uint8List body, {
    String? encodingName,
  }) async {
    final AggregateSyncOwner owner = await AggregateSyncOwner.spawn(_db);
    try {
      final String? rejected = await owner.run(
        decodeIncomingManifestCommand(
          kind,
          TransferableTypedData.fromList(<TypedData>[body]),
          encodingName,
        ),
      );
      if (rejected != null) return HostManifestRejected(rejected);
      final TransferableTypedData merged;
      switch (kind) {
        case CollectionsManifestKind():
          merged = await _mergeCollectionsLocked(
            (int baseline) async {
              final (
                List<CollectionManifestEntry> changes,
                TransferableTypedData bytes,
              ) = await owner.run(
                mergeIncomingCollectionsCommand(baseline),
              );
              return (changes: changes, merged: bytes);
            },
            reconcile: () => owner.run(reconcileCollectionMemberKeysCommand()),
            needsConvergence: () =>
                owner.run(collectionsNeedConvergenceCommand()),
          );
        case final LwwManifestKind<CanonicalJsonManifest> lww:
          late TransferableTypedData bytes;
          await _runSyncStateExclusive(() async {
            bytes = await owner.run(applyIncomingLwwManifestCommand(lww));
          });
          // 要看本机文件的收尾在本 isolate 做（存储根表是 host 进程装配的，后台没有），且在锁外：
          // 原件可能在卡住的网络盘上。
          await lww.settle(_db);
          merged = bytes;
      }
      return HostManifestMerged(merged.materialize().asUint8List());
    } finally {
      await owner.close();
    }
  }

  // ── 标签清单（互联标签同步，tag_sync.dart）────────────────────────────────

  @override
  Future<TagManifest> getTagManifest() => kTagsManifestKind.loadLocal(_db);

  /// 把 client 上报的标签清单按 LWW 并入 host DB，返回并入后的 host 清单。按名
  /// 合并与顺序无关、重放幂等，所以不需要合集那样的因果基线；与本机出站同步的
  /// 标签落库经 [_runSyncStateExclusive] 串行，避免读-改-写交错。
  @override
  Future<TagManifest> mergeTagManifest(TagManifest incoming) =>
      _mergeLwwManifest(kTagsManifestKind, incoming);

  // ── 作品图谱清单（互联作品图谱同步，media_link_sync.dart）──────────────────

  @override
  Future<MediaLinkManifest> getMediaLinkManifest() =>
      kMediaLinksManifestKind.loadLocal(_db);

  /// 把 client 上报的作品图谱清单按整行 LWW 并入 host DB，返回并入后的 host
  /// 清单。与标签清单同一把窄锁（[_runSyncStateExclusive]）。
  @override
  Future<MediaLinkManifest> mergeMediaLinkManifest(
    MediaLinkManifest incoming,
  ) => _mergeLwwManifest(kMediaLinksManifestKind, incoming);

  // ── 书读完标记清单（BUG-5948，book_finish_mark_sync.dart）────────────────────

  /// host 的回包额外带库里全部书的 wire 书键（[BookFinishMarkManifest.heldKeys]，
  /// [BookFinishMarksManifestKind.loadHostView]）：client 只推 host 落得了地的标记。
  @override
  Future<BookFinishMarkManifest> getBookFinishMarkManifest() =>
      kBookFinishMarksManifestKind.loadHostView(_db);

  /// 把 client 上报的读完标记逐书按戳并入 host 的 `epub_books`（数据库层的同一个落地写口
  /// `landEpubBookCompleted`），返回并入后的 host 清单。与标签清单同一把窄锁
  /// （[_runSyncStateExclusive]）。
  @override
  Future<BookFinishMarkManifest> mergeBookFinishMarkManifest(
    BookFinishMarkManifest incoming,
  ) => _mergeLwwManifest(kBookFinishMarksManifestKind, incoming);

  // ── 通知已读 / 清除状态清单（反馈 Zb7o3jYFLb，notice_state_sync.dart）────────

  @override
  Future<NoticeStateManifest> getNoticeStateManifest() =>
      kNoticeStatesManifestKind.loadLocal(_db);

  /// 与标签清单同一把窄锁（[_runSyncStateExclusive]）。
  @override
  Future<NoticeStateManifest> mergeNoticeStateManifest(
    NoticeStateManifest incoming,
  ) => _mergeLwwManifest(kNoticeStatesManifestKind, incoming);
  // ── 视频归档标记清单（拍板台 design-video-archive-sync-ask1，video_archive_sync.dart）────

  @override
  Future<VideoArchiveMarkManifest> getVideoArchiveMarkManifest() =>
      kVideoArchiveMarksManifestKind.loadHostView(_db);

  /// 把 client 上报的归档标记逐条按戳并入 host 账本，再按 host 自己有没有原件落到条目上
  /// （[LwwManifestKind.settle]）；任何情况下都不动文件。
  @override
  Future<VideoArchiveMarkManifest> mergeVideoArchiveMarkManifest(
    VideoArchiveMarkManifest incoming,
  ) => _mergeLwwManifest(kVideoArchiveMarksManifestKind, incoming);

  /// LWW 清单（[LwwManifestKind]）并入 host DB 并读回：与本机出站同步的落库经
  /// [_runSyncStateExclusive] 串行，避免读-改-写交错。
  Future<M> _mergeLwwManifest<M extends CanonicalJsonManifest>(
    LwwManifestKind<M> kind,
    M incoming,
  ) async {
    late M merged;
    await _runSyncStateExclusive(() async {
      await kind.apply(_db, incoming);
      merged = await kind.loadHostView(_db);
    });
    await kind.settle(_db); // 锁外：要看本机文件（[LwwManifestKind.settle]）。
    return merged;
  }

  @override
  Future<List<({String mediaType, String itemKey, int deletedAt})>>
  listDeletionTombstones() async {
    final List<SyncDeletionTombstoneRow> rows = await _db
        .getSyncDeletionTombstones();
    return <({String mediaType, String itemKey, int deletedAt})>[
      for (final SyncDeletionTombstoneRow r in rows)
        // v125：只随聚合快照走的种类（浏览器历史 / 书签）不进删除确认清单。
        if (!(SyncTombstoneKind.tryParse(
              r.mediaType,
            )?.propagatesViaAggregateSnapshotOnly ??
            false))
          (mediaType: r.mediaType, itemKey: r.itemKey, deletedAt: r.deletedAt),
    ];
  }

  /// 对端推送导入的删除墓碑闸门（反馈 Et3pmRzo0k，见 [PeerPushDeletionGate]）。
  ///
  /// 只读 host 自己的 `sync_deletion_tombstones`——host 本机「从所有设备删除」与对端经
  /// DELETE 端点推来的删除（`deleteBook` / `deleteAudiobook` / `deleteVideo` 写的墓碑）
  /// 都落在这张表里，正是 `/api/tombstones` 下发给各端的那一份。
  @override
  Future<bool> vetoesPeerPush({
    required List<SyncTombstoneKind> kinds,
    required String itemKey,
    required int? presentSinceAt,
  }) async {
    final DeletionTombstoneEntries own = <String, Map<String, int>>{};
    for (final SyncTombstoneKind kind in kinds) {
      own[kind.dbValue] = <String, int>{
        for (final SyncDeletionTombstoneRow r
            in await _db.getSyncDeletionTombstonesOfType(kind.dbValue))
          r.itemKey: r.deletedAt,
      };
    }
    return peerTombstoneVetoesPush(
      peerTombstones: own,
      mediaTypes: <String>[for (final SyncTombstoneKind k in kinds) k.dbValue],
      itemKeys: <String>[itemKey],
      presentSinceAt: presentSinceAt,
    );
  }
}
