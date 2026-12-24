part of '../fushi_sync_server.dart';

/// 同步状态域（B3 按域拆出）：活动流、聚合快照、合集、互联 service-config、Profile 传输、删除墓碑。
/// 方法逐字搬自 FushiSyncServer。
extension _FushiSyncServerSyncState on FushiSyncServer {
  /// GET /api/library/activity — host 最近活动事件（新首页 Activity 面板的互联
  /// 数据源；display-only，client 不落库）。limit 参数钳制 1..500。老 client 不知
  /// 道此端点、老 host 对此路径 404（client 侧优雅降级为空列表）。
  Future<shelf.Response> _handleLibraryActivity(
    shelf.Request request,
    String method,
    FushiLibraryHostService svc,
  ) async {
    if (method != 'GET') return shelf.Response(405);
    final int limit =
        (int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 100).clamp(
          1,
          500,
        );
    final List<RemoteActivityEvent> events = await svc.listActivityEvents(
      limit: limit,
    );
    return shelf.Response.ok(
      jsonEncode(<Map<String, Object?>>[
        for (final RemoteActivityEvent e in events) e.toJson(),
      ]),
      headers: <String, String>{'Content-Type': 'application/json'},
    );
  }

  /// 聚合（统计 + 收藏）跨设备 live 端点（TODO-1056 phase C）。
  ///
  /// GET /api/library/aggregate — materialize host 自己的聚合快照（四张统计表 +
  /// 挖掘计数 + 收藏词 + 收藏句）返回 JSON，供 client 拉取 host 真相源。
  /// GET 带弱 ETag 与收取条件标记（[kAggregateAcceptanceHeader]，304 也带）；
  /// `If-None-Match` 命中回 304 空体，带着旧正文来的只回变了的行（[_conditionalBody]）。
  /// PUT /api/library/aggregate — client 上报（已在 client 端与 host 并集合并的）
  /// 快照，host 用 MAX / 并集 upsert 折叠进自己 DB（幂等，删除不跨端传播）。请求带
  /// [kAggregateReceiptRequestHeader] 时应答体是 [AggregatePushReceipt]，否则照旧空体；再带
  /// [kBodyDeltaHeader]（手上那份正文的 ETag）时回执附上推完之后的正文增量。
  ///
  /// 鉴权：不在中间件豁免名单，故自动走 Basic token 全量校验（已配对 peer 才可访问）。
  /// 容错：坏 JSON → 400；service 未接线 → 404；apply 内部错误经 500 暴露（不静默）。
  Future<shelf.Response> _handleLibraryAggregate(
    shelf.Request request,
    String method,
    String reqPath,
    FushiLibraryHostService svc,
  ) async {
    final HostManifestBodyHost? bodies = _manifestBodies;
    switch (method) {
      // HBK-AUDIT-028：快照的组装、裁剪、折叠与 JSON 编 / 解码都在 host 服务的
      // 后台所有者里做（app 里 host 与 UI 同一个 isolate），这里只搬字节。
      case 'GET':
        if (bodies != null) {
          return _conditionalBody(
            request,
            await bodies.getAggregateManifestBody(),
          );
        }
        return shelf.Response.ok(
          await svc.getAggregateBody(),
          // charset=utf-8 必带：快照里的书名/标题/义项含 CJK，client 用
          // package:http `.body` 默认按 latin1 解码会乱码（同 _jsonResponse）。
          headers: <String, String>{
            'Content-Type': 'application/json; charset=utf-8',
          },
        );
      case 'PUT':
        final Uint8List body = await readBoundedRequestBody(
          request.read(),
          declaredLength: request.contentLength,
          maxBytes: kInterconnectJsonBodyMaxBytes,
        );
        // 非法 UTF-8 / JSON、顶层不是 object（含空体）→ null / false，什么都没写。
        if (bodies != null &&
            request.headers[kAggregateReceiptRequestHeader] == '1') {
          final AggregatePushReceipt? receipt = await bodies
              .applyAggregateBodyWithReceipt(
                body,
                heldEtag: request.headers[kBodyDeltaHeader],
              );
          return receipt == null
              ? shelf.Response(400, body: 'Invalid JSON')
              : jsonResponse(receipt.toJson());
        }
        if (!await svc.applyAggregateBody(body)) {
          return shelf.Response(400, body: 'Invalid JSON');
        }
        return shelf.Response(200);
      default:
        return shelf.Response(405);
    }
  }

  /// 清单体的引擎侧整包编码模块（[HostManifestBodyHost]）；没装回 null，走对象接口。
  HostManifestBodyHost? get _manifestBodies =>
      _libraryModules?.manifestBodies.valueOrNull;

  /// 并集形状的清单类种类（[HostedManifestKind]：合集 / 标签 / 作品图谱）的 live 端点。
  ///
  /// GET 回 host 当前清单；POST 收 client 上报的本端清单，host 并入自己 DB（合集：成员
  /// 并集 + 移出 / 删除墓碑防复活 + 手动序 LWW；标签 / 作品图谱：LWW），回并入后的清单。
  /// 编解码只按 [kind] 一份描述（`kinds/manifest_kind.dart`）。
  ///
  /// 鉴权：不在中间件豁免名单，自动走 Basic token 全量校验（已配对 peer 才可访问）。
  /// 容错：坏 JSON / 非法或高版本清单 → 400，绝不按旧语义误读新字段污染 host 数据。
  ///
  /// 装了 [HostManifestBodyHost] 走字节进字节出（[_handleManifestBody]）；没装走对象接口
  /// [read] / [merge]，在本 isolate 编解码。
  Future<shelf.Response>
  _handleLibraryManifest<M extends CanonicalJsonManifest>(
    shelf.Request request,
    String method,
    HostedManifestKind<M> kind, {
    required Future<M> Function() read,
    required Future<M> Function(M incoming) merge,
  }) async {
    final HostManifestBodyHost? bodies = _manifestBodies;
    if (bodies != null) {
      return _handleManifestBody(request, method, bodies, kind);
    }
    // charset=utf-8 必带：清单含 CJK，client 用 package:http `.body` 默认按 latin1 解码
    // 会乱码（同 aggregate / _jsonResponse）。
    const Map<String, String> jsonHeaders = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
    };
    switch (method) {
      case 'GET':
        return shelf.Response.ok(
          (await read()).canonicalJson(),
          headers: jsonHeaders,
        );
      case 'POST':
        final Map<String, dynamic>? json = await readJsonObjectBody(request);
        if (json == null) return shelf.Response(400, body: 'Invalid JSON');
        final M incoming;
        try {
          incoming = kind.decode(json);
        } on FormatException catch (e) {
          return shelf.Response(400, body: 'Invalid manifest: $e');
        }
        final M merged = await merge(incoming);
        if (request.headers[kPreferHeader] == kPreferMinimal) {
          return shelf.Response(204);
        }
        return shelf.Response.ok(merged.canonicalJson(), headers: jsonHeaders);
      default:
        return shelf.Response(405);
    }
  }

  /// 编码好的报文体 [body] 的条件应答：请求的 `If-None-Match` 按弱比较命中回 304 空体，
  /// 带着认得的旧正文来的（[kBodyDeltaHeader]）只回增量，否则 200 全文（老 client 两个头都
  /// 不发，照旧拿全文）。
  Future<shelf.Response> _conditionalBody(
    shelf.Request request,
    HostManifestBody body,
  ) async {
    final Map<String, String> headers = <String, String>{
      'ETag': body.etag,
      // 允许对端缓存，但每次都要带 ETag 回来问（内容随时会变）。
      'Cache-Control': 'no-cache',
      kAggregateAcceptanceHeader: ?body.acceptance,
    };
    if (ifNoneMatchHits(request.headers['if-none-match'], body.etag)) {
      return shelf.Response.notModified(headers: headers);
    }
    final (Uint8List bytes, Map<String, String> delta) = await _deltaOrWhole(
      request,
      body.bytes,
      body.history,
    );
    return shelf.Response.ok(
      bytes,
      headers: <String, String>{
        ...headers,
        ...delta,
        'Content-Type': 'application/json; charset=utf-8',
      },
    );
  }

  /// 并集清单端点的字节进字节出路径：读库、合并、JSON
  /// 编解码都在 host 服务的后台所有者里做（`host_manifest_bodies.dart`），这里只搬
  /// 字节——app 当 host 时本 isolate 就是 UI isolate。
  ///
  /// GET 带弱 ETag（`W/"…"`，gzip 与明文共用，见 [weakContentEtag]）；请求带的
  /// `If-None-Match` 按弱比较命中就回 304 空体（老 client 不发这个头，照旧拿 200
  /// 全量）。POST 回并入后的清单，与旧对象接口同形（400 文案一致）；client 声明不要
  /// 应答体（[kPreferMinimal]）时回 204。
  Future<shelf.Response> _handleManifestBody(
    shelf.Request request,
    String method,
    HostManifestBodyHost host,
    HostedManifestKind<CanonicalJsonManifest> kind,
  ) async {
    switch (method) {
      case 'GET':
        return _conditionalBody(request, await host.getManifestBody(kind));
      case 'POST':
        final Uint8List bytes = await readBoundedRequestBody(
          request.read(),
          declaredLength: request.contentLength,
          maxBytes: kInterconnectJsonBodyMaxBytes,
        );
        switch (await host.mergeManifestBody(
          kind,
          bytes,
          encodingName: request.encoding?.name,
        )) {
          case HostManifestRejected(:final String message):
            return shelf.Response(400, body: message);
          case HostManifestMerged()
              when request.headers[kPreferHeader] == kPreferMinimal:
            return shelf.Response(204);
          case HostManifestMerged(bytes: final Uint8List merged):
            return shelf.Response.ok(
              merged,
              headers: const <String, String>{
                'Content-Type': 'application/json; charset=utf-8',
              },
            );
        }
      default:
        return shelf.Response(405);
    }
  }

  /// 在线源条目清单跨设备端点（`online_library_sync.dart`）。
  ///
  /// GET — `{"manifests": [...]}`：host 自己的清单（app 当 host）+ 信箱里各设备的；
  /// PUT / POST — 一台设备的清单（`deviceId` 必填），host 存进信箱、app 当 host 时
  /// 并进自己的库，回 204。host 不实现 [OnlineLibrarySyncHost] → 404。
  Future<shelf.Response> _handleLibraryOnlineItems(
    shelf.Request request,
    String method,
    OnlineLibrarySyncHost host,
  ) async {
    switch (method) {
      case 'GET':
        final List<OnlineLibraryManifest> manifests = await host
            .getOnlineLibraryManifests();
        return shelf.Response.ok(
          jsonEncode(kOnlineLibraryManifestKind.perDeviceLiveBody(manifests)),
          headers: const <String, String>{
            'Content-Type': 'application/json; charset=utf-8',
          },
        );
      case 'PUT':
      case 'POST':
        final Map<String, dynamic>? json = await readJsonObjectBody(request);
        if (json == null) return shelf.Response(400, body: 'Invalid JSON');
        final OnlineLibraryManifest incoming;
        try {
          incoming = kOnlineLibraryManifestKind.decode(json);
        } on FormatException catch (e) {
          return shelf.Response(400, body: 'Invalid manifest: $e');
        }
        if (incoming.deviceId.isEmpty) {
          return shelf.Response(400, body: 'Missing deviceId');
        }
        await host.putOnlineLibraryManifest(incoming);
        return shelf.Response(204);
      default:
        return shelf.Response(405);
    }
  }

  /// Host → paired child service configuration.
  ///
  /// This endpoint carries API keys and connection credentials, so its security
  /// boundary is intentionally narrower than the ordinary library API:
  /// HTTPS is mandatory, only a per-peer token is accepted, and no write method
  /// exists. The legacy shared server token remains valid elsewhere for
  /// compatibility but is explicitly rejected here.
  ///
  /// 这三道门（HTTPS、已配对设备、只有 GET）声明在端点表上（host_routes.part 的 `serviceConfig` 功能声明
  /// + 已配对门），由表判，能力位从同一份声明派生。
  Future<shelf.Response> _handleInterconnectServiceConfig(
    InterconnectServiceConfigHost host,
  ) async {
    final InterconnectServiceConfigSnapshot snapshot = await host
        .getInterconnectServiceConfig();
    return shelf.Response.ok(
      jsonEncode(snapshot.toJson()),
      headers: const <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-store',
      },
    );
  }

  /// GET / PUT `/api/interconnect/profile`：互联「配置文件」（Profile）双向搬运。
  ///
  /// 与 `service-config`（自动跟随的小白名单、单向下行）分工不同：这条是用户**显式点
  /// 一次**的整份 Profile 搬运，双向。安全门与 service-config 同级并更严一档：
  ///   * **必须 TLS**——载荷是用户的整套设置，明文链路上
  ///     不给（同 BUG-1311 给 service-config 立的规矩）；
  ///   * **必须已配对 peer token**；以上两道声明在端点表上（host_routes.part 的 `_HostFeatures.profile` 与路由的 `pairedPeer` 门），
  ///     由表判，不在这里；
  ///   * **host 侧用户开关**：默认关。没有这道门，入站 PUT 就是一条「无 UI 无开关的
  ///     隐形写入通道」，正是 BUG-988 点名要避免的形状。开关关着返回 403（而不是 404），
  ///     好让 client 把「host 不支持」与「host 关着」两种情况分开报。
  ///
  /// 载荷就是 Profile 的分享 JSON（`.fushiprofile.json` 的内容），凭据剔除与字体路径
  /// 剥离由 `ProfileRepository.exportProfileToJson` 负责，见
  /// [InterconnectProfileHost] 的文档。入站一律 `createNew` 导入，绝不覆盖 host 上任何
  /// 既有 Profile。
  Future<shelf.Response> _handleInterconnectProfile(
    shelf.Request request,
    String method,
    InterconnectProfileHost host,
  ) async {
    if (!await host.isInterconnectProfileTransferEnabled()) {
      return _interconnectProfileDenied(InterconnectProfileDenial.disabled);
    }
    if (method == 'GET') {
      final String json;
      try {
        json = await host.exportInterconnectProfile();
      } on InterconnectProfileUnavailableException catch (e) {
        // 懂端点、开关开着、只是眼下没东西可给：409 带结构化码，client 如实报给用户。
        engineLog.logDiagnostic('InterconnectProfile', e.message);
        return _interconnectProfileDenied(
          InterconnectProfileDenial.unavailable,
        );
      }
      return shelf.Response.ok(
        json,
        headers: const <String, String>{
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
        },
      );
    }
    final String body = await readBoundedBodyString(request);
    if (body.trim().isEmpty) {
      return shelf.Response(400, body: 'Empty profile payload');
    }
    try {
      final String name = await host.importInterconnectProfile(body);
      return jsonResponse(<String, dynamic>{'name': name});
    } on FormatException catch (e) {
      // 载荷不是合法的 Profile 导出（魔数/版本/结构不对）：400，且 host 侧 DB 零改动
      // （解析在写库之前，见 ProfileRepository.parseProfileExport）。
      return shelf.Response(400, body: 'Invalid profile payload: ${e.message}');
    }
  }

  /// 配置搬运的拒绝响应：`{"error": code}`（反馈 G-ebgSnoK8：不再回英文自由文本，
  /// client 按码给本地化原因）。
  shelf.Response _interconnectProfileDenied(InterconnectProfileDenial denial) =>
      shelf.Response(
        denial.httpStatus,
        body: interconnectProfileDenialBody(denial),
        headers: const <String, String>{
          'Content-Type': 'application/json; charset=utf-8',
          'Cache-Control': 'no-store',
        },
      );

  /// GET `/api/tombstones`：列 host 全部删除墓碑为 JSON 数组，供 client 拉取后与本地
  /// 在库键求交、弹逐条确认删本地（显式确认式删除传播，host→client 消费方向）。走已配对
  /// peer 的 Basic token 校验（与 collections/aggregate 同纪律，未进鉴权豁免名单）。
  ///
  /// host 未实现删除墓碑列举（老 host / 测试 fake）→ 端点表回「没装」的 404，client 侧
  /// getRemoteDeletionTombstones 已优雅降级（不崩、跳过删除墓碑消费）。
  Future<shelf.Response> _handleTombstones(
    String method,
    DeletionTombstoneHost host, {
    required bool receiptClock,
  }) async {
    if (method != 'GET') return shelf.Response(405);
    if (receiptClock && host is PeerDeletionReceiptHost) {
      return shelf.Response(
        204,
        headers: <String, String>{
          PeerDeleteOperation.clockHeader: DateTime.now().millisecondsSinceEpoch
              .toString(),
          'Cache-Control': 'no-store',
        },
      );
    }
    final List<({String mediaType, String itemKey, int deletedAt})> rows =
        await host.listDeletionTombstones();
    final List<Map<String, Object?>> body = <Map<String, Object?>>[
      for (final r in rows)
        <String, Object?>{
          'mediaType': r.mediaType,
          'itemKey': r.itemKey,
          'deletedAt': r.deletedAt,
        },
    ];
    return shelf.Response.ok(
      jsonEncode(body),
      // charset=utf-8 必带：itemKey 可能含 CJK（书名派生 key），client 按 latin1 默认
      // 解码会乱码（同 collections / aggregate）。
      headers: <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
      },
    );
  }
}
