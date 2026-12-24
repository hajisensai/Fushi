part of '../sync_orchestrator.dart';

/// 视频刮削元数据（host → 客户端，7c）互联 live 通道。
/// `docs/specs/2026-09-12-interconnect-scrape-metadata.md` §2/§3。
extension _SyncOrchestratorVideoMetadata on SyncOrchestrator {
  /// 拉 host 全部作品刮削元数据并落本地（[RemoteVideoMetadataLanding]）。
  ///
  /// 放在合集同步**之后**：合集级作品按自然键解析本地合集行，行得先由合集清单
  /// 同步建出来。老 host 无端点（404 → null）跳过，并经 [_notePeerGapLive] 记一条
  /// 「对端版本过旧」（拍板 other-sync-peer-version-errors：静默跳过会让用户以为
  /// 简介 / 评分 / 分集名已经同步）。单条 apply 失败记日志、不中断。
  ///
  /// 增量：只拉 host updatedAt 晚于上次见过的作品（审查 #4：全库逐表装载 + 数 MB JSON
  /// 不能每轮重来），基线每轮都推进。本机还没有目标的作品（合集下一轮才同步到 / 视频还
  /// 没下载）记在账上（[VideoMetadataPullLedger]），目标出现后按键补拉。
  Future<void> _syncVideoMetadataLive(
    SyncRunReport report,
    InterconnectSyncBackend backend,
  ) async {
    final SyncRepository repo = SyncRepository(_db);
    final String host = await backend.connectedHostIdentity();
    final VideoMetadataPullLedger before = await repo
        .getVideoMetadataPullLedger(_scope);
    final int stored = await repo.getVideoMetadataSyncSinceMs(_scope);
    final bool sameHost = before.belongsTo(host);
    final int since = sameHost ? stored : 0;
    final Uint8List? body = await backend.getRemoteVideoMetadataBody(
      since: since > 0 ? since : null,
    );
    if (body == null) {
      await _notePeerGapLive(
        report,
        backend,
        SyncPeerGapDimension.videoMetadata,
      );
      return;
    }
    final Map<VideoMetadataWorkKey, PulledVideoMetadata> works =
        <VideoMetadataWorkKey, PulledVideoMetadata>{
          if (sameHost) ...before.works,
        };
    final RemoteVideoMetadataLanding landing =
        await RemoteVideoMetadataLanding.open(_db, body);
    final List<RemoteVideoMetadataHead> changed = landing.works;
    final Set<VideoMetadataWorkKey> changedKeys = <VideoMetadataWorkKey>{
      for (final RemoteVideoMetadataHead e in changed) e.key,
    };
    final Map<VideoMetadataWorkKey, int> targets;
    try {
      // 目标在落库**之前**取：途中目标换了一个，记下的是旧的，下一轮照样补拉。
      targets = await localVideoMetadataTargets(_db, <VideoMetadataWorkKey>{
        ...works.keys,
        ...changedKeys,
      });
      await _applyVideoMetadata(report, landing, targets, works);
    } finally {
      await landing.close();
    }
    final Map<VideoMetadataWorkKey, PulledVideoMetadata> arrived =
        <VideoMetadataWorkKey, PulledVideoMetadata>{
          for (final VideoMetadataWorkKey key in VideoMetadataPullLedger(
            works: works,
          ).due(targets))
            if (!changedKeys.contains(key)) key: works[key]!,
        };
    if (arrived.isNotEmpty) {
      final RemoteVideoMetadataLanding pulled = await _pullArrivedMetadata(
        report,
        backend,
        arrived,
      );
      try {
        await _applyVideoMetadata(report, pulled, targets, works);
      } finally {
        await pulled.close();
      }
      // host 上已经没有的作品：这个目标不再问，目标换了再问。
      for (final VideoMetadataWorkKey key in arrived.keys.toSet().difference(
        <VideoMetadataWorkKey>{
          for (final RemoteVideoMetadataHead e in pulled.works) e.key,
        },
      )) {
        works[key] = PulledVideoMetadata(
          updatedAt: works[key]!.updatedAt,
          target: targets[key],
        );
      }
    }
    // 途中换了 host（会话重新选址）：这一轮记的账混了两台的，不要。
    if (await backend.connectedHostIdentity() != host) return;
    int newest = since;
    for (final RemoteVideoMetadataHead e in changed) {
      if (e.updatedAt > newest) newest = e.updatedAt;
    }
    if (newest == stored &&
        before.host == host &&
        mapEquals(works, before.works)) {
      return;
    }
    await repo.saveVideoMetadataPull(
      _scope,
      sinceMs: newest,
      ledger: VideoMetadataPullLedger(host: host, works: works),
    );
  }

  /// 落库并记账：处理完的记上它的目标（[targets]），没落成的记 null。
  Future<void> _applyVideoMetadata(
    SyncRunReport report,
    RemoteVideoMetadataLanding landing,
    Map<VideoMetadataWorkKey, int> targets,
    Map<VideoMetadataWorkKey, PulledVideoMetadata> works,
  ) async {
    final RemoteVideoMetadataApplyResult result = await landing.apply(
      onError: (Object e, StackTrace stack) {
        debugPrint('[sync] video metadata apply failed: $e');
        _noteDimensionError(report, 'video metadata apply', e);
      },
    );
    report.videoMetadataUpdated += result.applied;
    for (final RemoteVideoMetadataHead e in landing.works) {
      works[e.key] = PulledVideoMetadata(
        updatedAt: e.updatedAt,
        target: result.settled.contains(e.key) ? targets[e.key] : null,
      );
    }
  }

  /// 补拉目标刚出现的 [arrived]。host 没有按键端点（老版本）时按它们里最早的 `updatedAt`
  /// 起拉一次、只留要的；之后目标没再变就不会重来。
  Future<RemoteVideoMetadataLanding> _pullArrivedMetadata(
    SyncRunReport report,
    InterconnectSyncBackend backend,
    Map<VideoMetadataWorkKey, PulledVideoMetadata> arrived,
  ) async {
    if ((await _roundHostCapabilities(
      report,
      backend,
    )).has(HostCapability.videoMetadataByKeys)) {
      return RemoteVideoMetadataLanding.open(
        _db,
        await backend.getRemoteVideoMetadataBodyByKeys(arrived.keys.toList()),
      );
    }
    final int since = arrived.values
        .map((PulledVideoMetadata w) => w.updatedAt - 1)
        .reduce(math.min);
    return RemoteVideoMetadataLanding.open(
      _db,
      await backend.getRemoteVideoMetadataBody(
            since: since > 0 ? since : null,
          ) ??
          Uint8List(0),
      only: arrived.keys.toSet(),
    );
  }
}
