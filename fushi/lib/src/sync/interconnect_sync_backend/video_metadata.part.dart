part of '../interconnect_sync_backend.dart';

/// 视频刮削元数据端点与删除墓碑。
///
/// 这里只有端点代码：建请求、读应答、解析。会话（选哪台 host）、凭据、钉扎、超时与
/// 换地址都在 [_InterconnectSession] 的请求漏斗里，经 `InterconnectHostChannel` 出去。
mixin _VideoMetadataEndpoints on _InterconnectSession {
  // ── Live video metadata (interconnect-only, #7) ────────────────────────
  // `docs/specs/2026-09-12-interconnect-scrape-metadata.md`。

  /// 7c：GET host 全部作品刮削元数据（[since] 非 null 只取 updatedAt 更新的）。
  /// 老 host 无端点 404 → null（调用方跳过元数据同步，不崩）。
  Future<List<VideoMetadataWorkEntry>?> getRemoteVideoMetadata({
    int? since,
    String? bookUid,
  }) async {
    await _ensureResolved();
    final String query = Uri(
      queryParameters: <String, String>{
        if (since != null) 'since': '$since',
        if (bookUid != null) 'bookUid': bookUid,
      },
    ).query;
    final _HostRequest req = _request(
      'GET',
      '$_apiBase$_videoMetadataPath${query.isEmpty ? '' : '?$query'}',
    );
    final _HostReply res = await _send(req, timeout: metadataRequestTimeout);
    if (res.statusCode == 404) {
      return null;
    }
    _checkStatus(res.statusCode, 'GET $_videoMetadataPath');
    final Object? decoded = jsonDecode(res.text);
    final List<VideoMetadataWorkEntry> out = <VideoMetadataWorkEntry>[];
    if (decoded is Map && decoded['works'] is List) {
      for (final Object? raw in decoded['works'] as List<Object?>) {
        try {
          out.add(VideoMetadataWorkEntry.fromJson(raw));
        } on FormatException {
          // 单条坏数据跳过，不让整份清单失效。
        }
      }
    }
    return out;
  }

  /// 7a：让 host 按 [query] 搜候选（host 自己的 provider / 主源 / 资料语言配置）。
  Future<List<VideoMetadataCandidateEntry>>
  searchRemoteVideoMetadataCandidates({
    required VideoMetadataWorkKey key,
    required String query,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '$_videoMetadataPath/candidates',
      <String, Object?>{'key': key.toJson(), 'query': query},
    );
    return <VideoMetadataCandidateEntry>[
      if (decoded is Map && decoded['candidates'] is List)
        for (final Object? raw in decoded['candidates'] as List<Object?>)
          VideoMetadataCandidateEntry.fromJson(raw),
    ];
  }

  /// 7a：让 host 用 [lookup] 重刮 [key]。200 / 409 都解成 [VideoMetadataWriteResult]。
  Future<VideoMetadataWriteResult> requestRemoteVideoMetadataScrape({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '$_videoMetadataPath/scrape',
      <String, Object?>{
        'key': key.toJson(),
        'lookup': encodeVideoMetadataLookup(lookup),
      },
    );
    return VideoMetadataWriteResult.fromJson(decoded);
  }

  /// TMDB 备选排序：host 上 [key] 那部剧的全部 episode groups + 当前选定。
  /// host 报合集对应多个作品（409 ambiguousWork）时返回 null 并把 [VideoMetadataWriteResult]
  /// 交给调用方（走 [requestRemoteVideoMetadataScrape] 同款选作品流程）。
  Future<
    ({
      VideoMetadataEpisodeGroupListing? listing,
      VideoMetadataWriteResult? conflict,
    })
  >
  listRemoteVideoMetadataEpisodeGroups({
    required VideoMetadataWorkKey key,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '$_videoMetadataPath/episode-groups',
      <String, Object?>{'key': key.toJson()},
    );
    if (decoded is Map && decoded.containsKey('ok')) {
      return (
        listing: null,
        conflict: VideoMetadataWriteResult.fromJson(decoded),
      );
    }
    return (
      listing: VideoMetadataEpisodeGroupListing.fromJson(decoded),
      conflict: null,
    );
  }

  /// TMDB 备选排序：让 host 选定 [groupId]（null = 默认排序）并按它重刮。
  Future<VideoMetadataWriteResult> setRemoteVideoMetadataEpisodeGroup({
    required VideoMetadataWorkKey key,
    required String? groupId,
  }) async {
    final Object? decoded = await _postMetadataJson(
      '$_videoMetadataPath/episode-group',
      <String, Object?>{'key': key.toJson(), 'groupId': groupId},
    );
    return VideoMetadataWriteResult.fromJson(decoded);
  }

  /// 7b：把本机刮好的 [work] 写回 host。409 identity 冲突也解成结果对象由 UI 决定。
  Future<VideoMetadataWriteResult> putRemoteVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
    required VideoMetadataWork work,
    bool replaceIdentity = false,
  }) async {
    final Object? decoded =
        await _postMetadataJson(_videoMetadataPath, <String, Object?>{
          'key': key.toJson(),
          'lookup': encodeVideoMetadataLookup(lookup),
          'work': encodeVideoMetadataWork(work),
          'replaceIdentity': replaceIdentity,
        }, method: 'PUT');
    return VideoMetadataWriteResult.fromJson(decoded);
  }

  /// 元数据端点共用的 JSON 往返：409 是协议内的可解释拒绝，与 200 一样返回 body；
  /// 其余非 2xx 走 [checkStatus] 抛错。
  Future<Object?> _postMetadataJson(
    String path,
    Map<String, Object?> body, {
    String method = 'POST',
  }) async {
    await _ensureResolved();
    final _HostRequest req = _request(method, '$_apiBase$path');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(body)));
    final _HostReply res = await _send(req, timeout: metadataRequestTimeout);
    // 老 host 没有元数据端点：归一成一种可识别异常，UI 提示「对端不支持」而不是
    // 一句通用错误（审查 #8：客户端不消费能力位，按 404 现场判定同样零破坏）。
    if (res.statusCode == 404) {
      throw const RemoteVideoMetadataUnsupported();
    }
    if (res.statusCode != 409) {
      _checkStatus(res.statusCode, '$method $path');
    }
    return jsonDecode(res.text);
  }

  /// GET 对端 host 当前删除墓碑清单（显式确认式删除传播，host→client 消费方向）。
  /// 老 host 无 `/api/tombstones` 端点返回 404 时优雅降级返回 null（调用方跳过删除墓碑
  /// 消费，绝不因老 server 缺端点崩溃，与 [getRemoteCollectionManifest] 同纪律）。
  /// 返回体是 JSON 数组，逐条 [parseDeletionTombstoneJson] 解码；非法条目安全跳过。
  Future<List<({String mediaType, String itemKey, int deletedAt})>?>
  getRemoteDeletionTombstones() async {
    await _ensureResolved();
    final _HostRequest req = _request('GET', '$_apiBase$_tombstonesPath');
    final _HostReply res = await _send(req);
    if (res.statusCode == 404) {
      return null; // 老 host 无删除墓碑端点：降级跳过，不崩。
    }
    _checkStatus(res.statusCode, 'GET $_tombstonesPath');
    final String body = res.text;
    final Object? decoded = jsonDecode(body);
    final List<({String mediaType, String itemKey, int deletedAt})> out =
        <({String mediaType, String itemKey, int deletedAt})>[];
    if (decoded is List) {
      for (final Object? e in decoded) {
        final parsed = parseDeletionTombstoneJson(e);
        if (parsed != null) out.add(parsed);
      }
    }
    return out;
  }
}
