part of '../interconnect_sync_backend.dart';

/// 一次清单 GET 的结局（老 host 无端点 = null）。
typedef _ManifestList = Future<List<CanonicalJsonManifest>?>;

/// 在飞的一次清单 GET 与它发起时的配对身份。
typedef _ManifestFlight = ({String scope, _ManifestList flight});

/// 整份清单端点：聚合（统计 + 收藏）与清单类种类（合集、标签、作品图谱、在线源条目，
/// `kinds/manifest_kind.dart`——四种共用下面一对 GET / 推送，按种类描述取路径与编解码）。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _ManifestEndpoints on _InterconnectSession {
  // ── 聚合（统计 + 收藏，TODO-1056 phase C）────────────────────────────────────

  /// 拉取 host 端聚合快照的**原始响应体**（UTF-8 JSON 字节，TODO-1056 phase C）。
  /// host 没有该端点（404：老版本，或没接书库服务）= [AggregateRemoteEndpointMissing]
  /// ——host 上 GET 与 PUT 是同一个处理器，调用方据此不再 PUT、按「对端版本过旧」提示
  /// （[AggregateSyncService.syncOverClient] 收手的判据就是它）。
  ///
  /// HBK-AUDIT-028：本 backend 只搬字节、不解码。整份快照的 UTF-8 / JSON 解码在
  /// [AggregateSyncService.syncOverClient] 里与折叠同一次后台计算完成（对比弹窗走
  /// [AggregateSyncService.readingStatCountsByTitle]），不落在调用方（UI）isolate。
  ///
  /// [ifNoneMatch] 是调用方手上那份副本的 ETag：host 内容没变回 304 =
  /// [AggregateRemoteNotModified]，正文没有下载；变了但 host 还记得那份副本 =
  /// [AggregateRemoteDelta]，只有变了的行。老 host 忽略这两个头，照回 200 全文。
  Future<AggregateRemoteRead> getRemoteAggregateBody({
    String? ifNoneMatch,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', '$_apiBase$_aggregatePath');
    if (ifNoneMatch != null) {
      req.setHeader(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
      req.setHeader(kBodyDeltaHeader, ifNoneMatch);
    }
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) return const AggregateRemoteEndpointMissing();
    final String? acceptance = res.header(kAggregateAcceptanceHeader);
    if (res.statusCode == HttpStatus.notModified && ifNoneMatch != null) {
      return AggregateRemoteNotModified(acceptance: acceptance);
    }
    _checkStatus(res.statusCode, 'GET $_aggregatePath');
    final String? etag = res.header(HttpHeaders.etagHeader);
    if (res.header(kBodyDeltaHeader) != null) {
      return AggregateRemoteDelta(
        res.bodyBytes,
        etag: etag ?? '',
        acceptance: acceptance,
      );
    }
    return AggregateRemoteSnapshot(
      res.bodyBytes,
      etag: etag,
      acceptance: acceptance,
    );
  }

  /// 向 host 上报（已在 client 端与 host 并集合并的）聚合快照（TODO-1056 phase C）。
  /// host 端用 MAX / 并集 upsert 折叠进自己 DB（幂等）。[body] 是在后台 isolate
  /// 编码好的 UTF-8 JSON 报文体（HBK-AUDIT-028），本 backend 只负责 PUT 搬运。
  /// 返回 host 的回执（哪些行它不收）；老 host 回空体 = null。[heldEtag] 是手上那份 host
  /// 正文的 ETag，给了回执会附上推完之后的正文增量（[AggregatePushReceipt.copy]）。
  Future<AggregatePushReceipt?> putRemoteAggregateBody(
    Uint8List body, {
    String? heldEtag,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request('PUT', '$_apiBase$_aggregatePath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.setHeader(kAggregateReceiptRequestHeader, '1');
    if (heldEtag != null) req.setHeader(kBodyDeltaHeader, heldEtag);
    req.add(body);
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT $_aggregatePath');
    return res.bodyBytes.isEmpty
        ? null
        : res.decode(AggregatePushReceipt.fromJson);
  }

  // ── 清单类种类（互联 live 端点）───────────────────────────────────────
  // 直打 host 的清单端点，不经资产层的 __collections__ 资产（互联资产层是 live 端点适配，
  // 语义不同）。读-合并-写由编排器的清单内核做（`sync_orchestrator/manifest_sync.part.dart`）。

  /// 在飞的清单 GET，键是路由（只给 [getLiveManifests]：一轮里可能并发问同一条）。
  final Map<String, _ManifestFlight> _manifestFlights =
      <String, _ManifestFlight>{};

  /// GET 清单类种类 [kind] 在 host 上的那一份（[ManifestLiveShape.union]）或各设备的那几份
  /// （[ManifestLiveShape.perDevice]，含 host 自己的；单份坏清单只丢那一份）。老 host 无该
  /// 端点（404）→ null，调用方记「对端版本过旧」后跳过这个种类。经条件请求复用上一次的
  /// 结果（[_getConditional]），同一配对身份下同一路由已有请求在飞时共用它的结局。
  Future<List<M>?> getLiveManifests<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
  ) async {
    await _ensureResolved();
    final String route = kind.liveEndpointPath;
    final String scope = _conditionalScope;
    if (_manifestFlights[route] case final _ManifestFlight running
        when running.scope == scope) {
      return _manifestsOf<M>(await running.flight);
    }
    // 缓存与在飞请求一律按清单基类存：[M] 是调用处推断出来的，不能决定复用不复用。
    final _ManifestList flight = _getConditional<List<CanonicalJsonManifest>>(
      route,
      (_HostReply res) => res.decode(
        (Object? json) =>
            List<CanonicalJsonManifest>.unmodifiable(kind.decodeLiveBody(json)),
      ),
      absentOn: const <int>{404},
    );
    _manifestFlights[route] = (scope: scope, flight: flight);
    try {
      return _manifestsOf<M>(await flight);
    } finally {
      if (identical(_manifestFlights[route]?.flight, flight)) {
        _manifestFlights.remove(route);
      }
    }
  }

  static List<M>? _manifestsOf<M extends CanonicalJsonManifest>(
    List<CanonicalJsonManifest>? manifests,
  ) => manifests == null ? null : List<M>.unmodifiable(manifests);

  /// 把本机清单推给 host：并集种类 POST（host 并入自己 DB），按设备分份的种类 PUT（覆盖
  /// host 存着的本机那份）。host 的应答体不读（[kPreferMinimal] 告诉它不用发）：收敛已在 client
  /// 的 GET + 并入阶段完成。
  Future<void> pushLiveManifest<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
    M manifest,
  ) async {
    await _ensureResolved();
    final String route = kind.liveEndpointPath;
    final String method = kind.livePushMethod;
    final _HostRequest req = _request(method, '$_apiBase$route');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.setHeader(kPreferHeader, kPreferMinimal);
    req.add(utf8.encode(manifest.canonicalJson()));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, '$method $route');
  }
}
