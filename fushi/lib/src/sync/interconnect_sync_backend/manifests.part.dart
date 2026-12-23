part of '../interconnect_sync_backend.dart';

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
  /// [AggregateRemoteNotModified]，正文没有下载。老 host 忽略这个头，照回 200 全文。
  Future<AggregateRemoteRead> getRemoteAggregateBody({
    String? ifNoneMatch,
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', '$_apiBase$_aggregatePath');
    if (ifNoneMatch != null) {
      req.setHeader(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
    }
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) return const AggregateRemoteEndpointMissing();
    final String? acceptance = res.header(kAggregateAcceptanceHeader);
    if (res.statusCode == HttpStatus.notModified && ifNoneMatch != null) {
      return AggregateRemoteNotModified(acceptance: acceptance);
    }
    _checkStatus(res.statusCode, 'GET $_aggregatePath');
    return AggregateRemoteSnapshot(
      res.bodyBytes,
      etag: res.header(HttpHeaders.etagHeader),
      acceptance: acceptance,
    );
  }

  /// 向 host 上报（已在 client 端与 host 并集合并的）聚合快照（TODO-1056 phase C）。
  /// host 端用 MAX / 并集 upsert 折叠进自己 DB（幂等）。[body] 是在后台 isolate
  /// 编码好的 UTF-8 JSON 报文体（HBK-AUDIT-028），本 backend 只负责 PUT 搬运。
  /// 返回 host 的回执（哪些行它不收）；老 host 回空体 = null。
  Future<AggregatePushReceipt?> putRemoteAggregateBody(Uint8List body) async {
    await _ensureResolved();
    final _HostRequest req = _request('PUT', '$_apiBase$_aggregatePath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.setHeader(kAggregateReceiptRequestHeader, '1');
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

  /// 清单 GET 的条件请求缓存，键是路由（BUG-5606 审查第 8 条）。只在内存里，与本实例同寿。
  final Map<String, _ManifestEtagSlot> _manifestSlots =
      <String, _ManifestEtagSlot>{};

  /// 当前会话的配对身份：配置签名（地址集 / 启用 / 指纹 / 令牌，见
  /// [_sessionSignature]）+ 选中的 host 身份与凭据。任一变了（取消配对、重新配对、
  /// 换了一台 host），旧 ETag 不再带出去。同一台 host 的地址之间切换不算变。
  String get _manifestScope =>
      '${_configSignature ?? ''}\n${_activeHostIdentity ?? ''}\n'
      '${_activeToken ?? ''}\n${_activeFingerprint ?? ''}';

  /// GET 一条清单 [route]，经 ETag 条件请求复用上一次的解析结果。
  ///
  /// - 上一次拿到的是同一配对身份下带 ETag 的 200：带 `If-None-Match` 去问，host
  ///   回 304 就原样返回缓存的那份对象（不下载、不解析）。清单类型的集合字段在
  ///   `fromJson` 里就是不可变的，调用方改不动它，下一次 304 拿到的仍是原样。
  /// - 老 host（200 不带 ETag）：不缓存，每次整份下载解析（同改动前）。
  /// - 404（老 host 无端点）→ null；连不上 / 超时 / 非 200·304 / 解析失败：清掉这条
  ///   缓存再抛，下一次整份重来。
  /// - 同一路由已有请求在飞（同一配对身份）时共用它的结局，不另发。
  Future<T?> _getManifestConditional<T extends Object>(
    String route,
    T Function(Object? json) decode,
  ) async {
    await _ensureResolved();
    final String scope = _manifestScope;
    final _ManifestEtagSlot? existing = _manifestSlots[route];
    final _ManifestEtagSlot? slot = existing != null && existing.scope == scope
        ? existing
        : null;
    final Future<Object?>? inFlight = slot?.flight;
    if (inFlight != null) return await inFlight as T?;
    final _ManifestEtagSlot mine = _ManifestEtagSlot(scope);
    if (slot != null && slot.value is T && slot.etag != null) {
      mine
        ..etag = slot.etag
        ..value = slot.value;
    }
    _manifestSlots[route] = mine;
    final Future<T?> flight = _revalidateManifest<T>(route, mine, decode);
    mine.flight = flight;
    try {
      return await flight;
    } finally {
      mine.flight = null;
      if (mine.value == null && identical(_manifestSlots[route], mine)) {
        _manifestSlots.remove(route);
      }
    }
  }

  Future<T?> _revalidateManifest<T extends Object>(
    String route,
    _ManifestEtagSlot slot,
    T Function(Object? json) decode,
  ) async {
    final String? cachedEtag = slot.etag;
    final Object? cached = slot.value;
    slot
      ..etag = null
      ..value = null;
    final _HostRequest req = _request('GET', '$_apiBase$route');
    if (cachedEtag != null && cached != null) {
      req.setHeader(HttpHeaders.ifNoneMatchHeader, cachedEtag);
    }
    final _HostReply res = await _send(req);
    if (res.statusCode == HttpStatus.notModified &&
        cachedEtag != null &&
        cached is T) {
      slot
        ..etag = res.header(HttpHeaders.etagHeader) ?? cachedEtag
        ..value = cached;
      return cached;
    }
    if (res.statusCode == 404) {
      return null; // 老 host 无该端点：降级跳过，不崩。
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      // 含没带条件却回来的 304（host 契约外）：没有可复用的东西，按失败处理。
      _checkStatus(res.statusCode, 'GET $route');
      throw SyncBackendError('GET $route: unexpected HTTP ${res.statusCode}');
    }
    final String? etag = res.header(HttpHeaders.etagHeader);
    final T value = res.decode((dynamic json) => decode(json));
    if (etag != null && etag.isNotEmpty) {
      slot
        ..etag = etag
        ..value = value;
    }
    return value;
  }

  /// GET 清单类种类 [kind] 在 host 上的那一份（[ManifestLiveShape.union]）或各设备的那几份
  /// （[ManifestLiveShape.perDevice]，含 host 自己的；单份坏清单只丢那一份）。老 host 无该
  /// 端点（404）→ null，调用方记「对端版本过旧」后跳过这个种类。host 带 ETag 时经条件请求
  /// 复用上一次的结果（[_getManifestConditional]）：client 侧对每个种类都支持，但目前只有
  /// 并集种类的 host 端点发 ETag；在线源条目（`online-items`）的 host 端点暂不发，那条路径
  /// 每轮整份下载。
  Future<List<M>?> getLiveManifests<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
  ) => _getManifestConditional<List<M>>(
    kind.liveEndpointPath,
    (Object? json) => List<M>.unmodifiable(kind.decodeLiveBody(json)),
  );

  /// 把本机清单推给 host：并集种类 POST（host 并入自己 DB），按设备分份的种类 PUT（覆盖
  /// host 存着的本机那份）。host 的应答体不读：收敛已在 client 的 GET + 并入阶段完成。
  Future<void> pushLiveManifest<M extends CanonicalJsonManifest>(
    ManifestKind<M> kind,
    M manifest,
  ) async {
    await _ensureResolved();
    final String route = kind.liveEndpointPath;
    final String method = kind.livePushMethod;
    final _HostRequest req = _request(method, '$_apiBase$route');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, '$method $route');
  }
}
