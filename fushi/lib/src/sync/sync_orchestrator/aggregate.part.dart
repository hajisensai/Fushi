part of '../sync_orchestrator.dart';

/// 聚合快照（统计 / 收藏）与互联 service-config 域的私有实现（B2 按域拆出）。
/// 公开入口留在 [SyncOrchestrator] 本体（库私有 extension 的成员对别的库不可见）；
/// 方法逐字搬自 SyncOrchestrator，共享库私有作用域（_emit / _tmpFile / 字段）。
extension _SyncOrchestratorAggregate on SyncOrchestrator {
  /// 云后端聚合同步：把本机统计 + 收藏经 [AggregateSyncService] 与其它设备的
  /// per-device 快照并集合并（只增不减 / 值不缩小 / 幂等 / 并集），写回本地并
  /// 上传本机最新快照。无 baseline / 无冲突弹窗（集合 + 单调语义无损）。首次同步
  /// （云上无 `__aggregate__` 快照）优雅退化为「只上传本机快照」，不崩。
  ///
  /// 整段包在 try/catch 里，逐轮错误进 [report.errors] 不中断整体 sweep（与其它
  /// 维度同纪律）。删除不跨端传播；无 schema 变更。
  Future<void> _syncAggregate(SyncRunReport report) async {
    await AggregateSyncService(
      _db,
      scope: _scope,
      localApplyLock: runExclusiveWithSyncStateApply,
      peerSnapshotCache: DirectoryAggregatePeerSnapshotCache(
        () async => Directory(
          p.join(
            AppStorageArea.syncCache.pathUnder(
              (await enginePaths.supportRootDirectory()).path,
            ),
            'aggregate',
          ),
        ),
      ),
    ).sync(
      store: _backend,
      deviceId: deviceId,
      shareStats: syncStats,
      shareWebHistory: syncWebHistory,
    );
  }

  /// Pulls the host's explicitly allowlisted service configuration. The host is
  /// authoritative for keys it publishes; no client→host write exists.
  Future<void> _syncServiceConfigLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    // apikey 同步设定重设计：service-config（host 的外部服务 API key）此前是
    // 无 UI 无开关的隐形通道。开关默认 true（行为不变）；关掉 = 本设备不再向
    // host 请求 service-config（连请求都不发，不是拉回来再丢弃）。
    // 开关在互联页「使用主机的能力」区，随本机是不是互联 client 显隐，这里读同一个判据。
    final SyncRepository repo = SyncRepository(_db);
    if (!kInterconnectClientApplicability.effective<bool>(
      await loadSyncApplicabilityInputs(repo),
      stored: await repo.isInterconnectServiceConfigSyncEnabled(),
      inert: false,
    )) {
      return;
    }
    switch (await backend.getRemoteServiceConfig()) {
      case RemoteServiceConfigReceived(
        :final InterconnectServiceConfigSnapshot snapshot,
      ):
        report.serviceConfigsImported += await snapshot.applyTo(_db);
      case RemoteServiceConfigPlaintextSession():
        // 明文链路上 host 按设计不给（BUG-1311），本地已知、与对端版本无关：
        // 不记、也不去问能力表——明文是存量默认，这里每轮都会走到，正常轮次
        // 不能为它多发一次 GET /api/capabilities。
        return;
      case RemoteServiceConfigEndpointMissing():
        // 端点 404：老 host 记一条「对端版本过旧」（拍板
        // other-sync-peer-version-errors）；host 关了该能力则能力位为 false，不记。
        await _notePeerGapLive(
          report,
          backend,
          SyncPeerGapDimension.serviceConfig,
        );
    }
  }

  /// 互联「来源共享」：把 host 共享给本机（「我的设备」）的服务器来源与插件合并进本机
  /// （规则见 `interconnect_source_share_sync.dart`）。开关默认开；关掉 = 不发请求。
  /// 本机没有插件体系（iOS）时只收服务器来源，插件经互联中继用 host 的。
  Future<void> _syncSourceShareLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final SourceShareResult result = await InterconnectSourceShareSync(
      _db,
      pluginStores:
          sourceSharePluginStores?.call() ?? const <SharedPluginStore>[],
      // 经偏好缓存写回：别等整轮同步结束才刷新缓存（期间设置页拿旧缓存整表写回会抹掉
      // 刚收下的条目，下一轮还会被误判成「本机删了」永久退订）。
      cachedPrefWriter: sourceSharePrefWriter,
    ).run(backend, await backend.connectedHostIdentity());
    report.sourcesShared += result.changed;
    report.sourceShareSignerChanged.addAll(result.signerChanged);
    for (final String error in result.errors) {
      _noteDimensionError(report, 'source share', error);
    }
  }

  /// 互联聚合（统计 + 收藏）live 双向合并（TODO-1056 phase C）。
  ///
  /// 复用 [AggregateSyncService.syncOverClient] 的通道无关核心（GET host 快照 →
  /// materialize 本地 → [AggregateMergeService] 并集折叠 → 写回本地 DB（只 MAX / 并集
  /// upsert，幂等）→ PUT 合并后快照回 host）。IO 由本方法注入：GET 走
  /// [InterconnectSyncBackend.getRemoteAggregateBody]，PUT 走
  /// [InterconnectSyncBackend.putRemoteAggregateBody]。
  ///
  /// host 没有聚合端点（[AggregateLiveSyncOutcome.endpointMissing]：老版本，或没接书库
  /// 服务的 host）时这一维度没法同步：与合集 / 标签同纪律记一条「对端版本过旧」
  /// （[_notePeerGapLive]）。不 PUT 由 [AggregateSyncService.syncOverClient] 自己保证。
  ///
  /// 无 baseline / 无冲突弹窗（集合 + 单调语义无损）；删除不跨端传播；无 schema 变更。
  /// 整段做不下去时直接抛，由 [SyncStageRunner.execute] 裁决。
  Future<void> _syncAggregateLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final AggregateLiveSyncOutcome outcome =
        await AggregateSyncService(
          _db,
          scope: _scope,
          localApplyLock: runExclusiveWithSyncStateApply,
        ).syncOverClient(
          fetchRemote: backend.getRemoteAggregateBody,
          pushMerged: backend.putRemoteAggregateBody,
          shareStats: syncStats,
          shareFavorites: syncFavorites,
          shareWebHistory: syncWebHistory,
        );
    if (outcome == AggregateLiveSyncOutcome.endpointMissing) {
      await _notePeerGapLive(report, backend, SyncPeerGapDimension.aggregate);
    }
  }
}
