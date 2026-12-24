part of '../sync_orchestrator.dart';

/// 清单类种类（合集 / 标签 / 作品图谱 / 在线源条目 / 书的读完标记 / 通知状态 / 视频的归档标记，`kinds/manifest_kind.dart`）的同步内核
/// （架构重构 B2，manifest-kind-kernel）。
///
/// 全部种类、两条通道共用一套「拉 → 锁内并入 → 判要不要推 → 推 → 收尾」：
///
/// - **互联**：GET host 的清单端点（带 ETag 条件请求，内容没变回 304）。老 host 没有端点（404）经 [_notePeerGapLive] 记一条「对端
///   版本过旧」后跳过这个种类；并集种类（[HostedManifestKind]）按
///   [HostedManifestKind.hostNeedsPush] 判要不要 POST，按设备分份的种类
///   （[PerDeviceManifestKind]）本机那份与 host 存着的不同才 PUT。
/// - **文件箱**：清单类种类同住 [kSyncCollectionsNamespace]，各设备各写各的
///   `<fileStem>-<deviceId>.json`，读时把全部设备的文件逐份折叠（[_readPerDeviceFiles]，与
///   书级清单同一个原语）。别的设备的文件读不出：跳过、记一条错误、本轮不推进基线；本端的
///   文件读不出：用本机重写。本端从没发布过且本机清单为空：不无中生有地建空文件。只写本端
///   那份，绝不覆盖别人的。
///
/// 内核负责的不变量（种类不能自选）：
/// - **锁边界**：并入只在 [runExclusiveWithSyncStateApply] 里做本地读-改-写，网络全在锁外
///   （BUG-2717：与本机作为 host 处理对端 POST 持同一把窄锁）。轮次（[_ManifestRound] 的
///   子类）只拿本地依赖（数据库、通道作用域、设备 id、报告计数），**类型上够不到**同步后端；
///   要联网的收尾经 [_ManifestRound.afterMerge] 在锁外跑。
/// - **错误边界**：整段失败直接抛给阶段执行器（取消 / 凭据失效 / 对端离线由它中止整轮）；
///   逐文件的失败经 [_noteDimensionError] 记这一份、接着读下一份；逐文件循环头过检查点。
///
/// 种类各自的并入语义写在 [_ManifestRound] 的子类里（LWW、合集的因果基线、在线源条目的
/// 应用器与联网收尾）。
extension _SyncOrchestratorManifests on SyncOrchestrator {
  /// 清单类种类在 [live] 通道上的阶段。[phase] 由阶段表声明（这一组里最先跑的那个阶段公布）。
  _SyncStageSpec _manifestStageSpec(
    SyncKindId id, {
    required bool live,
    SyncPhase? phase,
  }) {
    final ManifestKind<CanonicalJsonManifest> kind = syncKindOf(id).manifest!;
    return _SyncStageSpec(
      label: live ? kind.liveStageLabel : kind.cloudStageLabel,
      timing: 'collections+tags+metadata',
      phase: phase,
      body: (_StageRun s) => _syncManifestKind(s.report, kind, live: live),
    );
  }

  /// 按子类取到具体的清单类型，再交给类型参数化的内核（并入语义随种类走）。
  Future<void> _syncManifestKind(
    SyncRunReport report,
    ManifestKind<CanonicalJsonManifest> kind, {
    required bool live,
  }) => switch (kind) {
    final TagsManifestKind tags => _runManifest(
      report,
      tags,
      _LwwManifestRound<TagManifest>(
        _db,
        tags,
        (int n) => report.tagsUpdated += n,
      ),
      live: live,
    ),
    final MediaLinksManifestKind links => _runManifest(
      report,
      links,
      _LwwManifestRound<MediaLinkManifest>(
        _db,
        links,
        (int n) => report.mediaLinksUpdated += n,
      ),
      live: live,
    ),
    final CollectionsManifestKind collections => _runManifest(
      report,
      collections,
      _CollectionsManifestRound(
        _db,
        _scope,
        (int n) => report.collectionsUpdated += n,
      ),
      live: live,
    ),
    // 书的读完标记（BUG-5948）：落地经数据库层的落地写口，不报给追番；落了标记要刷新
    // 书架 / 首页（[SyncRunReport.bookFinishMarksApplied] 是刷新信号）。
    final BookFinishMarksManifestKind marks => _runManifest(
      report,
      marks,
      _LwwManifestRound<BookFinishMarkManifest>(
        _db,
        marks,
        (int n) => report.bookFinishMarksApplied += n,
      ),
      live: live,
    ),
    // 更新中心与红点自己监听 `update_feed_entries` 刷新，不另发刷新信号。
    final NoticeStatesManifestKind notices => _runManifest(
      report,
      notices,
      _LwwManifestRound<NoticeStateManifest>(
        _db,
        notices,
        (int n) => report.noticeStatesApplied += n,
      ),
      live: live,
    ),
    // 视频的归档标记（拍板台 design-video-archive-sync-ask1）：并入账本后按本机有没有原件
    // 落到条目上（[LwwManifestKind.settle]）。
    final VideoArchiveMarksManifestKind marks => _runManifest(
      report,
      marks,
      _LwwManifestRound<VideoArchiveMarkManifest>(
        _db,
        marks,
        (int n) => report.videoArchiveMarksApplied += n,
      ),
      live: live,
    ),
    final OnlineLibraryManifestKind online => _runManifest(
      report,
      online,
      _OnlineLibraryManifestRound(_db, deviceId, report),
      live: live,
    ),
  };

  Future<void> _runManifest<M extends CanonicalJsonManifest>(
    SyncRunReport report,
    ManifestKind<M> kind,
    _ManifestRound<M> round, {
    required bool live,
  }) async {
    // 按设备分份、又没有单文件退路的种类：认不出哪份是自己的，不跑。
    if (deviceId.isEmpty && kind.singleFileName == null) return;
    if (live) {
      await _syncManifestLive(report, _liveHost, kind, round);
    } else {
      await _syncManifestCloud(report, kind, round);
    }
  }

  Future<void> _syncManifestLive<M extends CanonicalJsonManifest>(
    SyncRunReport report,
    InterconnectSyncBackend backend,
    ManifestKind<M> kind,
    _ManifestRound<M> round,
  ) async {
    final List<M>? docs = await backend.getLiveManifests(kind);
    if (docs == null) {
      await _notePeerGapLive(report, backend, kind.peerGap);
      return;
    }
    switch (kind) {
      case final HostedManifestKind<M> hosted:
        final M host = docs.single;
        final M publish = await _mergeManifest(round, _HostUnion<M>(host));
        if (hosted.hostNeedsPush(host, publish)) {
          await backend.pushLiveManifest(kind, publish);
        }
      case final PerDeviceManifestKind<M> perDevice:
        final M? own = docs
            .where((M m) => perDevice.deviceOf(m) == deviceId)
            .firstOrNull;
        final M publish = await _mergeManifest(
          round,
          _DeviceCopies<M>(
            peers: <M>[
              for (final M m in docs)
                if (perDevice.deviceOf(m) != deviceId) m,
            ],
            own: own,
          ),
        );
        if (_ownCopyStale(kind, own, publish, ownCorrupt: false)) {
          await backend.pushLiveManifest(kind, publish);
        }
    }
    await round.finish(heldBack: false);
  }

  Future<void> _syncManifestCloud<M extends CanonicalJsonManifest>(
    SyncRunReport report,
    ManifestKind<M> kind,
    _ManifestRound<M> round,
  ) async {
    final String ns = await _backend.ensureNamespace(kSyncCollectionsNamespace);
    final String ownName = kind.fileNameFor(deviceId);
    final _PerDeviceFiles<M> read = await _readPerDeviceFiles<M>(
      report,
      namespaceId: ns,
      // 镜像家族名沿用改动前各种类自己的那个（collections / media_links / online_library），
      // 本地镜像不因重构整份作废。
      family: kind.fileStem.replaceAll('-', '_'),
      matches: kind.isFileName,
      ownName: ownName,
      decode: kind.decode,
      describe: '${kind.fileStem} manifest',
      ownConsequence: 'republishing from local (self-heal)',
      peerConsequence: 'skipped this run',
    );
    // per-device 布局前所有设备共写的旧单文件：吸收它的知识（它在 peers 里），本端文件落地
    // 后删掉。
    final AssetEntry? legacySingle = kind.absorbsLegacySingleFile
        ? read.entries
              .where(
                (AssetEntry e) =>
                    e.name == kind.singleFileName && e.name != ownName,
              )
              .firstOrNull
        : null;
    final M publish = await _mergeManifest(
      round,
      _DeviceCopies<M>(peers: read.peers, own: read.own),
    );
    bool ownWritten = false;
    if (_ownCopyStale(kind, read.own, publish, ownCorrupt: read.ownCorrupt)) {
      await _backend.putJsonAsset(ns, ownName, round.fileJson(publish));
      ownWritten = true;
    }
    if (legacySingle != null && (read.own != null || ownWritten)) {
      await _backend.deleteAsset(legacySingle.id);
    }
    await round.finish(heldBack: read.skippedPeer);
  }

  /// 锁内并入（只包本地读-改-写），然后在锁外跑要联网 / 看本机文件的收尾。
  Future<M> _mergeManifest<M extends CanonicalJsonManifest>(
    _ManifestRound<M> round,
    _ManifestRemote<M> remote,
  ) async {
    late final M publish;
    await runExclusiveWithSyncStateApply(() async {
      publish = await round.mergeLocked(remote);
    });
    await round.afterMerge();
    return publish;
  }

  /// 本端那份（[own]，读不出时 [ownCorrupt]）是否要用 [publish] 重写：内容变了才写；
  /// 本端从没发布过且没东西可发布时不建空文件；读不出的本端文件一定重写（自愈）。
  bool _ownCopyStale<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
    M? own,
    M publish, {
    required bool ownCorrupt,
  }) {
    if (own == null && !ownCorrupt && kind.isEmpty(publish)) return false;
    return publish.canonicalJson() != own?.canonicalJson();
  }
}

/// 文件箱上「每台设备一份」的文件的读取原语：清单类种类与书级清单（`book_change.part.dart`）
/// 共用这一份「列命名空间 → 过滤 → 清理镜像 → 逐份读（版本没变读镜像）→ 拆本端 / 别的设备 →
/// 坏文件记一条」。
extension _SyncOrchestratorPerDeviceFiles on SyncOrchestrator {
  /// 读 [namespaceId] 下名字满足 [matches] 的全部文件。名字等于 [ownName] 的是本端那份。
  ///
  /// 逐文件循环头过检查点；一份读不出经 [_noteDimensionError] 记
  /// `own|peer <describe> "<name>" unreadable; <consequence>`，接着读下一份（中止整轮的
  /// 错误照抛）。读回 null（文件在列举后被删）与形状不符同等对待。
  Future<_PerDeviceFiles<T>> _readPerDeviceFiles<T extends Object>(
    SyncRunReport report, {
    required String namespaceId,
    required String family,
    required bool Function(String name) matches,
    required String ownName,
    required T Function(Object? json) decode,
    required String describe,
    required String ownConsequence,
    required String peerConsequence,
  }) async {
    final List<AssetEntry> entries = <AssetEntry>[
      for (final AssetEntry e in await _backend.listChildren(namespaceId))
        if (!e.isFolder && matches(e.name)) e,
    ];
    await _retainManifestMirror(family, entries);
    final List<T> peers = <T>[];
    final List<AssetEntry> unreadable = <AssetEntry>[];
    T? own;
    bool ownCorrupt = false;
    bool skippedPeer = false;
    for (final AssetEntry e in entries) {
      _checkpoint();
      final bool isOwn = e.name == ownName;
      try {
        final T value =
            await _readManifestJson(family, e, decode) ??
            (throw const FormatException('unreadable (null decode)'));
        if (isOwn) {
          own = value;
        } else {
          peers.add(value);
        }
      } catch (err) {
        if (isOwn) {
          ownCorrupt = true;
        } else {
          skippedPeer = true;
        }
        unreadable.add(e);
        _noteDimensionError(
          report,
          isOwn
              ? 'own $describe "${e.name}" unreadable; $ownConsequence'
              : 'peer $describe "${e.name}" unreadable; $peerConsequence',
          err,
        );
      }
    }
    return _PerDeviceFiles<T>(
      entries: entries,
      own: own,
      peers: peers,
      ownCorrupt: ownCorrupt,
      skippedPeer: skippedPeer,
      unreadable: unreadable,
    );
  }
}

/// [_SyncOrchestratorPerDeviceFiles._readPerDeviceFiles] 的结果。
final class _PerDeviceFiles<T extends Object> {
  const _PerDeviceFiles({
    required this.entries,
    required this.own,
    required this.peers,
    required this.ownCorrupt,
    required this.skippedPeer,
    required this.unreadable,
  });

  /// 列到的全部匹配文件（含读不出的）。
  final List<AssetEntry> entries;

  /// 本端那份；没有或读不出为 null。
  final T? own;

  /// 别的设备的那几份（读得出的）。
  final List<T> peers;

  /// 本端那份存在但读不出。
  final bool ownCorrupt;

  /// 有别的设备的文件读不出（本轮没读全）。
  final bool skippedPeer;

  /// 读不出的那几份（本端的也在内）。
  final List<AssetEntry> unreadable;
}

/// 远端那一侧。
sealed class _ManifestRemote<M extends CanonicalJsonManifest> {
  const _ManifestRemote();

  /// 全部可并入的清单（本端自己上次发布的那份也在内）。
  Iterable<M> get all;

  /// 别人的知识：并集 host 的那一份 / 别的设备的那几份（不含本端上次发布的那份）。
  Iterable<M> get others;
}

/// 互联并集种类：host 那一份就是并集。
final class _HostUnion<M extends CanonicalJsonManifest>
    extends _ManifestRemote<M> {
  const _HostUnion(this.host);

  final M host;

  @override
  Iterable<M> get all => <M>[host];

  @override
  Iterable<M> get others => <M>[host];
}

/// 按设备分份：别的设备的那几份 + 本端上次发布的那份（没有 / 读不出 = null）。
final class _DeviceCopies<M extends CanonicalJsonManifest>
    extends _ManifestRemote<M> {
  const _DeviceCopies({required this.peers, required this.own});

  final List<M> peers;
  final M? own;

  @override
  Iterable<M> get all => <M>[...peers, if (own case final M mine) mine];

  @override
  Iterable<M> get others => peers;
}

/// 一个清单类种类的一轮。构造在读远端之前（合集在这里预取本轮基线时刻）。
///
/// **只拿本地依赖**（数据库、通道作用域、设备 id、报告计数），不持 [SyncOrchestrator] /
/// 同步后端：[mergeLocked] 在同步状态窄锁里跑，类型上就够不到网络
/// （`interconnect_host_sync_lock_test.dart` 的源码守卫钉住）。
abstract base class _ManifestRound<M extends CanonicalJsonManifest> {
  /// 锁内：把 [remote] 并入本机，返回本机此刻要发布的清单。
  Future<M> mergeLocked(_ManifestRemote<M> remote);

  /// 锁外、推之前：要联网或要看本机文件（可能在卡住的网络盘上）的收尾。
  Future<void> afterMerge() async {}

  /// 写进文件箱的 JSON。
  Map<String, dynamic> fileJson(M publish) => publish.toJson();

  /// 推完（或不必推）之后。[heldBack] = 本轮跳过了读不出的别的设备的文件（没读全）。
  Future<void> finish({required bool heldBack}) async {}
}

/// LWW 种类（[LwwManifestKind]）：逐份并入，与顺序无关、重放幂等，没有基线。
final class _LwwManifestRound<M extends CanonicalJsonManifest>
    extends _ManifestRound<M> {
  _LwwManifestRound(this._db, this._kind, this._count);

  final FushiDatabase _db;
  final LwwManifestKind<M> _kind;
  final void Function(int changed) _count;

  @override
  Future<M> mergeLocked(_ManifestRemote<M> remote) async {
    for (final M m in remote.all) {
      _count(await _kind.apply(_db, m));
    }
    return _kind.loadLocal(_db);
  }

  @override
  Future<void> afterMerge() async => _count(await _kind.settle(_db));
}

/// 合集：成员并集 + 移出 / 删除墓碑按因果基线裁决 + 手动序整合集 LWW。
///
/// 基线（[SyncRepository.getCollectionsSyncBaselineMs]）在整轮成功后才推进：中途失败保持
/// 旧基线，下轮同一批墓碑重当「新闻」裁决——应用端按目标态调和，重放幂等。跳过了读不出
/// 的别的设备的文件时本轮不推进（没读到那份的墓碑下轮仍当新闻）。
final class _CollectionsManifestRound
    extends _ManifestRound<CollectionManifest> {
  _CollectionsManifestRound(this._db, this._scope, this._count);

  final FushiDatabase _db;
  final SyncChannelScope _scope;
  final void Function(int changed) _count;

  /// 竞态修复：**读远端清单之前**预取本轮基线时刻，整轮成功后写这个预取值（而非结束时
  /// 的新 now），否则「IO 期间用户移出的墓碑 removedAt <= 结束才取的 now」会在下轮被判
  /// 旧闻撤销。同时是发布时戳（publishedAt、本端文件的 lastWrittenAt）。
  final int _nextBaseline = DateTime.now().millisecondsSinceEpoch;

  @override
  Future<CollectionManifest> mergeLocked(
    _ManifestRemote<CollectionManifest> remote,
  ) async {
    await _db.prepareCollectionsForManifest();
    final CollectionManifest local = await loadLocalCollectionManifest(_db);
    // 时钟回拨钳制：持久化基线晚于 now 时钳到 now，免得基线永远大于一切墓碑时戳。
    final SyncRepository repo = SyncRepository(_db);
    int baseline = await repo.getCollectionsSyncBaselineMs(_scope);
    if (baseline > _nextBaseline) baseline = _nextBaseline;
    // 文件箱：各设备的文件（含本端上轮那份、旧单文件）按文件级 lastWrittenAt 折叠成
    // 远端并集；空并集 = 首轮 / 无对端，退化为「只上传本机」。
    final CollectionManifest union = switch (remote) {
      _HostUnion<CollectionManifest>(:final CollectionManifest host) => host,
      final _DeviceCopies<CollectionManifest> copies =>
        CollectionSyncEngine.combinePeers(copies.all.toList()),
    };
    final Set<CollectionTombstoneId> settled = await repo
        .getSettledCollectionTombstones(_scope);
    final CollectionSyncOutcome outcome = CollectionSyncEngine.merge(
      local: local,
      remote: union,
      lastSyncedAtMs: baseline,
      nowMs: _nextBaseline,
      settled: settled,
      // BUG-3657：书系列合集按卷号定序，与书架归组自愈同一判据。
      ruleOrder: await loadBookSeriesRuleOrder(_db),
    );
    _count(await applyCollectionLocalChanges(_db, outcome.changes));
    // BUG-6443：落库即已裁决，不等推送——推送成功而回包丢了时基线不推进，用户加回后
    // 下一轮照样会撞上自己那条墓碑。
    final Set<CollectionTombstoneId> next =
        CollectionSyncEngine.settledAfterMerge(
          merged: outcome.merged,
          remote: union,
          lastSyncedAtMs: baseline,
          settled: settled,
        );
    if (!setEquals(next, settled)) {
      await repo.setSettledCollectionTombstones(_scope, next);
    }
    return outcome.merged;
  }

  /// 写盘时盖发布时刻，供对端折叠裁决。
  @override
  Map<String, dynamic> fileJson(CollectionManifest publish) =>
      publish.withLastWrittenAt(_nextBaseline).toJson();

  @override
  Future<void> finish({required bool heldBack}) async {
    if (!heldBack) {
      await SyncRepository(
        _db,
      ).setCollectionsSyncBaselineMs(_scope, _nextBaseline);
    }
    // v124：基线推进之后再收敛整理器合集（见 convergeCollectionsAfterSync）。
    await runExclusiveWithSyncStateApply(
      () => convergeCollectionsAfterSync(_db, baselineMs: _nextBaseline),
    );
  }
}

/// 在线源条目：并入别的设备的清单（本端那份只用来判要不要重发），封面等联网收尾在锁外。
final class _OnlineLibraryManifestRound
    extends _ManifestRound<OnlineLibraryManifest> {
  _OnlineLibraryManifestRound(this._db, this._deviceId, this._report);

  final FushiDatabase _db;
  final String _deviceId;
  final SyncRunReport _report;
  OnlineLibraryApplyResult? _result;

  @override
  Future<OnlineLibraryManifest> mergeLocked(
    _ManifestRemote<OnlineLibraryManifest> remote,
  ) async {
    _result = await OnlineLibraryApplier(
      _db,
    ).apply(remote.others.toList(), ownDeviceId: _deviceId);
    return buildLocalOnlineLibraryManifest(_db, deviceId: _deviceId);
  }

  @override
  Future<void> afterMerge() async {
    final OnlineLibraryApplyResult result = _result!;
    _report.onlineLibraryItemsApplied += result.changed;
    for (final String error in result.errors) {
      _report.errors.add('online library item $error');
    }
    await runCoverFollowUps(result.followUps);
  }
}
