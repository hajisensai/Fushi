part of '../sync_orchestrator.dart';

/// 清单类种类（合集 / 标签 / 作品图谱 / 在线源条目，`kinds/manifest_kind.dart`）的同步内核
/// （架构重构 B2，manifest-kind-kernel）。
///
/// 四个种类、两条通道共用一套「拉 → 锁内并入 → 判要不要推 → 推 → 收尾」：
///
/// - **互联**：GET host 的清单端点（ETag 条件请求）。老 host 没有端点（404）经
///   [_notePeerGapLive] 记一条「对端版本过旧」后跳过这个种类；并集形状的种类按
///   [HostedManifestKind.hostNeedsPush] 判要不要 POST，按设备分份的种类本机那份与 host
///   存着的不同才 PUT。
/// - **文件箱**：清单类种类同住 [kSyncCollectionsNamespace]，各设备各写各的
///   `<fileStem>-<deviceId>.json`，读时把全部设备的文件逐份折叠（版本没变的读本地镜像）。
///   别的设备的文件读不出：跳过、记一条错误、本轮不推进基线；本端的文件读不出：用本机重写。
///   本端从没发布过且本机清单为空：不无中生有地建空文件。只写本端那份，绝不覆盖别人的。
///
/// 内核负责的不变量（descriptor 不能自选）：
/// - **锁边界**：并入只在 [runExclusiveWithSyncStateApply] 里做本地读-改-写，网络全在锁外
///   （BUG-2717：与本机作为 host 处理对端 POST 持同一把窄锁）；
/// - **错误边界**：整段失败直接抛给阶段执行器（取消 / 凭据失效 / 对端离线由它中止整轮）；
///   逐文件的失败经 [_noteDimensionError] 记这一份、接着读下一份；逐文件循环头过检查点。
///
/// 种类各自的并入语义写在 [_ManifestRound] 的子类里（LWW、合集的因果基线、在线源条目的
/// 应用器与联网收尾）。
extension _SyncOrchestratorManifests on SyncOrchestrator {
  /// 清单类种类在 [live] 通道上的阶段。
  _SyncStageSpec _manifestStageSpec(SyncKindId id, {required bool live}) {
    final ManifestKind<CanonicalJsonManifest> kind = syncKindOf(id).manifest!;
    return _SyncStageSpec(
      label: _manifestStageLabel(id, live: live),
      timing: 'collections+tags+metadata',
      // 在线源条目是这一组里最先跑的，由它公布「合集」阶段名。
      phase: id == SyncKindId.onlineLibrary ? SyncPhase.collections : null,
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
      _CollectionsManifestRound(this, report),
      live: live,
    ),
    final OnlineLibraryManifestKind online => _runManifest(
      report,
      online,
      _OnlineLibraryManifestRound(this, report),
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
      await _notePeerGapLive(report, backend, _manifestPeerGap(kind.id));
      return;
    }
    final _ManifestRemote<M> remote = switch (kind.liveShape) {
      ManifestLiveShape.union => _HostUnion<M>(docs.single),
      ManifestLiveShape.perDevice => _DeviceCopies<M>(
        peers: <M>[
          for (final M m in docs)
            if (kind.deviceOf(m) != deviceId) m,
        ],
        own: docs.where((M m) => kind.deviceOf(m) == deviceId).firstOrNull,
      ),
    };
    final M publish = await _mergeManifestLocked(round, remote);
    await round.afterMerge();
    final bool push = switch (remote) {
      _HostUnion<M>(:final M host) =>
        (kind as HostedManifestKind<M>).hostNeedsPush(host, publish),
      _DeviceCopies<M>(:final M? own) => _ownCopyStale(
        kind,
        own,
        publish,
        ownCorrupt: false,
      ),
    };
    if (push) await backend.pushLiveManifest(kind, publish);
    await round.finish(heldBack: false);
  }

  Future<void> _syncManifestCloud<M extends CanonicalJsonManifest>(
    SyncRunReport report,
    ManifestKind<M> kind,
    _ManifestRound<M> round,
  ) async {
    final String ns = await _backend.ensureNamespace(kSyncCollectionsNamespace);
    // 镜像家族名沿用改动前各种类自己的那个（collections / media_links / online_library），
    // 本地镜像不因重构整份作废。
    final String family = kind.fileStem.replaceAll('-', '_');
    final String ownName = kind.fileNameFor(deviceId);
    final List<AssetEntry> files = <AssetEntry>[
      for (final AssetEntry e in await _backend.listChildren(ns))
        if (!e.isFolder && kind.isFileName(e.name)) e,
    ];
    await _retainManifestMirror(family, files);
    final List<M> peers = <M>[];
    M? own;
    bool ownCorrupt = false;
    bool skippedPeer = false;
    AssetEntry? legacySingle;
    for (final AssetEntry e in files) {
      _checkpoint();
      final bool isOwn = e.name == ownName;
      if (kind.absorbsLegacySingleFile &&
          !isOwn &&
          e.name == kind.singleFileName) {
        // per-device 布局前所有设备共写的旧单文件：吸收它的知识，本端文件落地后删掉。
        legacySingle = e;
      }
      try {
        final M m =
            await _readManifestJson(
              family,
              e,
              (Object? json) => kind.decode(json),
            ) ??
            (throw const FormatException('unreadable (null decode)'));
        if (isOwn) {
          own = m;
        } else {
          peers.add(m);
        }
      } catch (err) {
        if (isOwn) {
          ownCorrupt = true;
        } else {
          skippedPeer = true;
        }
        _noteDimensionError(
          report,
          isOwn
              ? 'own ${kind.fileStem} manifest "${e.name}" unreadable; '
                    'republishing from local (self-heal)'
              : 'peer ${kind.fileStem} manifest "${e.name}" unreadable; '
                    'skipped this run',
          err,
        );
      }
    }
    final M publish = await _mergeManifestLocked(
      round,
      _DeviceCopies<M>(peers: peers, own: own),
    );
    await round.afterMerge();
    bool ownWritten = false;
    if (_ownCopyStale(kind, own, publish, ownCorrupt: ownCorrupt)) {
      await _backend.putJsonAsset(ns, ownName, round.fileJson(publish));
      ownWritten = true;
    }
    if (legacySingle != null && (own != null || ownWritten)) {
      await _backend.deleteAsset(legacySingle.id);
    }
    await round.finish(heldBack: skippedPeer);
  }

  /// 锁内并入（只包本地读-改-写）。
  Future<M> _mergeManifestLocked<M extends CanonicalJsonManifest>(
    _ManifestRound<M> round,
    _ManifestRemote<M> remote,
  ) async {
    late final M publish;
    await runExclusiveWithSyncStateApply(() async {
      publish = await round.mergeLocked(remote);
    });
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

/// 清单类种类的阶段标签（报告里的维度名）。
String _manifestStageLabel(SyncKindId id, {required bool live}) =>
    switch ((id, live)) {
      (SyncKindId.collections, true) => 'collections live sync',
      (SyncKindId.collections, false) => 'collections sync',
      (SyncKindId.tags, true) => 'tags live sync',
      (SyncKindId.tags, false) => 'tags cloud sync',
      (SyncKindId.mediaLinks, true) => 'media links live sync',
      (SyncKindId.mediaLinks, false) => 'media links cloud sync',
      (SyncKindId.onlineLibrary, true) => 'online library live sync',
      (SyncKindId.onlineLibrary, false) => 'online library cloud sync',
      _ => throw ArgumentError.value(id, 'id', 'not a manifest kind'),
    };

/// 清单类种类在互联上走不通时记的「对端缺口」维度。
SyncPeerGapDimension _manifestPeerGap(SyncKindId id) => switch (id) {
  SyncKindId.collections => SyncPeerGapDimension.collections,
  SyncKindId.tags => SyncPeerGapDimension.tags,
  SyncKindId.mediaLinks => SyncPeerGapDimension.mediaLinks,
  SyncKindId.onlineLibrary => SyncPeerGapDimension.onlineLibrary,
  _ => throw ArgumentError.value(id, 'id', 'not a manifest kind'),
};

/// 远端那一侧。
sealed class _ManifestRemote<M extends CanonicalJsonManifest> {
  const _ManifestRemote();

  /// 全部可并入的清单（本端自己上次发布的那份也在内）。
  Iterable<M> get all;
}

/// 互联并集种类：host 那一份就是并集。
final class _HostUnion<M extends CanonicalJsonManifest>
    extends _ManifestRemote<M> {
  const _HostUnion(this.host);

  final M host;

  @override
  Iterable<M> get all => <M>[host];
}

/// 按设备分份：别的设备的那几份 + 本端上次发布的那份（没有 / 读不出 = null）。
final class _DeviceCopies<M extends CanonicalJsonManifest>
    extends _ManifestRemote<M> {
  const _DeviceCopies({required this.peers, required this.own});

  final List<M> peers;
  final M? own;

  @override
  Iterable<M> get all => <M>[...peers, if (own case final M mine) mine];
}

/// 一个清单类种类的一轮。构造在读远端之前（合集在这里预取本轮基线时刻）。
abstract base class _ManifestRound<M extends CanonicalJsonManifest> {
  /// 锁内：把 [remote] 并入本机，返回本机此刻要发布的清单。
  Future<M> mergeLocked(_ManifestRemote<M> remote);

  /// 锁外、推之前：要联网的收尾。
  Future<void> afterMerge() async {}

  /// 写进文件箱的 JSON。
  Map<String, dynamic> fileJson(M publish) => publish.toJson();

  /// 推完（或不必推）之后。[heldBack] = 本轮跳过了读不出的别的设备的文件（没读全）。
  Future<void> finish({required bool heldBack}) async {}
}

/// LWW 种类（标签 / 作品图谱）：逐份并入，与顺序无关、重放幂等，没有基线。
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
}

/// 合集：成员并集 + 移出 / 删除墓碑按因果基线裁决 + 手动序整合集 LWW。
///
/// 基线（[SyncRepository.getCollectionsSyncBaselineMs]）在整轮成功后才推进：中途失败保持
/// 旧基线，下轮同一批墓碑重当「新闻」裁决——应用端按目标态调和，重放幂等。跳过了读不出
/// 的别的设备的文件时本轮不推进（没读到那份的墓碑下轮仍当新闻）。
final class _CollectionsManifestRound
    extends _ManifestRound<CollectionManifest> {
  _CollectionsManifestRound(this._o, this._report);

  final SyncOrchestrator _o;
  final SyncRunReport _report;

  /// 竞态修复：**读远端清单之前**预取本轮基线时刻，整轮成功后写这个预取值（而非结束时
  /// 的新 now），否则「IO 期间用户移出的墓碑 removedAt <= 结束才取的 now」会在下轮被判
  /// 旧闻撤销。同时是发布时戳（publishedAt、本端文件的 lastWrittenAt）。
  final int _nextBaseline = DateTime.now().millisecondsSinceEpoch;

  @override
  Future<CollectionManifest> mergeLocked(
    _ManifestRemote<CollectionManifest> remote,
  ) async {
    final FushiDatabase db = _o._db;
    await db.reconcileEpubCollectionMemberKeys();
    final CollectionManifest local = await loadLocalCollectionManifest(db);
    // 时钟回拨钳制：持久化基线晚于 now 时钳到 now，免得基线永远大于一切墓碑时戳。
    int baseline = await SyncRepository(
      db,
    ).getCollectionsSyncBaselineMs(_o._scope);
    if (baseline > _nextBaseline) baseline = _nextBaseline;
    final CollectionSyncOutcome outcome = CollectionSyncEngine.merge(
      local: local,
      // 文件箱：各设备的文件（含本端上轮那份、旧单文件）按文件级 lastWrittenAt 折叠成
      // 远端并集；空并集 = 首轮 / 无对端，退化为「只上传本机」。
      remote: switch (remote) {
        _HostUnion<CollectionManifest>(:final CollectionManifest host) => host,
        final _DeviceCopies<CollectionManifest> copies =>
          CollectionSyncEngine.combinePeers(copies.all.toList()),
      },
      lastSyncedAtMs: baseline,
      nowMs: _nextBaseline,
      // BUG-3657：书系列合集按卷号定序，与书架归组自愈同一判据。
      ruleOrder: await loadBookSeriesRuleOrder(db),
    );
    _report.collectionsUpdated += await applyCollectionLocalChanges(
      db,
      outcome.changes,
    );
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
        _o._db,
      ).setCollectionsSyncBaselineMs(_o._scope, _nextBaseline);
    }
    // v124：基线推进之后再收敛整理器合集（见 convergeCollectionsAfterSync）。
    await runExclusiveWithSyncStateApply(
      () => convergeCollectionsAfterSync(_o._db, baselineMs: _nextBaseline),
    );
  }
}

/// 在线源条目：并入别的设备的清单（本端那份只用来判要不要重发），封面等联网收尾在锁外。
final class _OnlineLibraryManifestRound
    extends _ManifestRound<OnlineLibraryManifest> {
  _OnlineLibraryManifestRound(this._o, this._report);

  final SyncOrchestrator _o;
  final SyncRunReport _report;
  OnlineLibraryApplyResult? _result;

  @override
  Future<OnlineLibraryManifest> mergeLocked(
    _ManifestRemote<OnlineLibraryManifest> remote,
  ) async {
    final List<OnlineLibraryManifest> peers = switch (remote) {
      _DeviceCopies<OnlineLibraryManifest>(
        :final List<OnlineLibraryManifest> peers,
      ) =>
        peers,
      _HostUnion<OnlineLibraryManifest>() => throw StateError(
        'online library manifests are kept per device',
      ),
    };
    _result = await OnlineLibraryApplier(
      _o._db,
    ).apply(peers, ownDeviceId: _o.deviceId);
    return buildLocalOnlineLibraryManifest(_o._db, deviceId: _o.deviceId);
  }

  @override
  Future<void> afterMerge() async {
    final OnlineLibraryApplyResult result = _result!;
    _report.onlineLibraryItemsApplied += result.changed;
    for (final String error in result.errors) {
      _report.errors.add('online library item $error');
    }
    await runOnlineLibraryFollowUps(result.followUps);
  }
}
