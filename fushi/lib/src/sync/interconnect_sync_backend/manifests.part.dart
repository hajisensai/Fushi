part of '../interconnect_sync_backend.dart';

/// 整份清单端点：聚合（统计 + 收藏）、合集、标签、作品图谱、在线书架。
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
  Future<AggregateRemoteRead> getRemoteAggregateBody() async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', '$_apiBase$_aggregatePath');
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) return const AggregateRemoteEndpointMissing();
    _checkStatus(res.statusCode, 'GET $_aggregatePath');
    return AggregateRemoteSnapshot(res.bodyBytes);
  }

  /// 向 host 上报（已在 client 端与 host 并集合并的）聚合快照（TODO-1056 phase C）。
  /// host 端用 MAX / 并集 upsert 折叠进自己 DB（幂等）。[body] 是在后台 isolate
  /// 编码好的 UTF-8 JSON 报文体（HBK-AUDIT-028），本 backend 只负责 PUT 搬运。
  Future<void> putRemoteAggregateBody(Uint8List body) async {
    await _ensureResolved();
    final _HostRequest req = _request('PUT', '$_apiBase$_aggregatePath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(body);
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT $_aggregatePath');
  }

  // ── Live collections (interconnect-only) ──────────────────────────
  // 合集双向同步（多端库联合视图 §2.3 任务5.3）：直打 /api/library/collections，
  // 不经资产层的 __collections__ 资产（互联资产层是 live 端点适配，语义不同）。读-合并-写：GET host 清单 → 引擎合并 → 应用本地 → POST 合并后清单。

  /// 三条清单 GET（合集 / 标签 / 作品图谱）的条件请求缓存，键是路由（BUG-5606 审查
  /// 第 8 条）。只在内存里，与本实例同寿。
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

  /// GET 对端 host 当前合集清单（读）。老 host 无该端点返回 404 时优雅降级返回 null
  /// （调用方跳过整个合集同步步骤，绝不因老 server 缺端点崩溃，与 [getRemoteAggregateBody]
  /// 的 404 降级同纪律）。返回的清单已按 [CollectionManifest.fromJson] 解码；host 带
  /// ETag 时经条件请求复用上一次的结果（[_getManifestConditional]）。
  Future<CollectionManifest?> getRemoteCollectionManifest() =>
      _getManifestConditional<CollectionManifest>(
        _collectionsPath,
        CollectionManifest.fromJson,
      );

  /// POST 本端合并后清单到对端 host（写），host 并入自己 DB（成员并集 + 墓碑防复活 +
  /// 手动序 LWW）并返回其合并结果。返回体供调用方核对/调试；互联读-合并-写的收敛
  /// 已在 client 端 GET+merge 阶段完成，本方法只负责把结果推给 host 落库。
  Future<CollectionManifest> putRemoteCollectionManifest(
    CollectionManifest manifest,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request('POST', '$_apiBase$_collectionsPath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'POST $_collectionsPath');
    return res.decode((dynamic json) => CollectionManifest.fromJson(json));
  }

  // ── Live tags (interconnect-only) ─────────────────────────────────────
  // 互联标签同步（`tag_sync.dart`）：直打 /api/library/tags，同合集清单的读-合并-写。

  /// GET 对端 host 标签清单。老 host 无端点（404）返回 null，调用方跳过标签维度。
  /// 经条件请求复用上一次的结果（[_getManifestConditional]）。
  Future<TagManifest?> getRemoteTagManifest() =>
      _getManifestConditional<TagManifest>(_tagsPath, TagManifest.fromJson);

  /// POST 本机标签清单到 host，host 按 LWW 并入自己 DB 并回并入后的清单。
  Future<TagManifest> putRemoteTagManifest(TagManifest manifest) async {
    await _ensureResolved();
    final _HostRequest req = _request('POST', '$_apiBase$_tagsPath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'POST $_tagsPath');
    return res.decode((dynamic json) => TagManifest.fromJson(json));
  }

  // ── Live media links (interconnect-only) ──────────────────────────────
  // 互联作品图谱同步（`media_link_sync.dart`）：直打 /api/library/media-links。

  /// GET 对端 host 作品图谱清单。老 host 无端点（404）返回 null，调用方跳过。
  /// 经条件请求复用上一次的结果（[_getManifestConditional]）。
  Future<MediaLinkManifest?> getRemoteMediaLinkManifest() =>
      _getManifestConditional<MediaLinkManifest>(
        _mediaLinksPath,
        MediaLinkManifest.fromJson,
      );

  /// POST 本机作品图谱清单到 host，host 按整行 LWW 并入并回并入后的清单。
  Future<MediaLinkManifest> putRemoteMediaLinkManifest(
    MediaLinkManifest manifest,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request('POST', '$_apiBase$_mediaLinksPath');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'POST $_mediaLinksPath');
    return res.decode((dynamic json) => MediaLinkManifest.fromJson(json));
  }

  // ── Live online library items (interconnect-only) ──────────────────────
  // 在线源条目清单（`online_library_sync.dart`，拍板台 mY5VWg1nD-）。

  /// GET host 上的各设备在线源条目清单（含 host 自己的）。老 host 无端点（404）
  /// 返回 null，调用方记「对端版本过旧」后跳过。
  Future<List<OnlineLibraryManifest>?> getRemoteOnlineLibraryManifests() async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$kOnlineLibraryItemsPath',
    );
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null;
    }
    _checkStatus(res.statusCode, 'GET $kOnlineLibraryItemsPath');
    return res.decode((Object? decoded) {
      final Object? list = decoded is Map ? decoded['manifests'] : null;
      if (list is! List) {
        throw const FormatException('online library manifests: bad body');
      }
      final List<OnlineLibraryManifest> out = <OnlineLibraryManifest>[];
      for (final Object? raw in list) {
        // 单份坏清单只丢那一份（那台设备下次推送时覆盖），不让整轮作废。
        try {
          out.add(OnlineLibraryManifest.fromJson(raw));
        } on FormatException {
          continue;
        }
      }
      return out;
    });
  }

  /// PUT 本机在线源条目清单到 host。
  Future<void> putRemoteOnlineLibraryManifest(
    OnlineLibraryManifest manifest,
  ) async {
    await _ensureResolved();
    final _HostRequest req = _request(
      'PUT',
      '$_apiBase$kOnlineLibraryItemsPath',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(manifest.canonicalJson()));
    final _HostReply res = await _send(req);
    _checkStatus(res.statusCode, 'PUT $kOnlineLibraryItemsPath');
  }
}
