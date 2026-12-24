part of '../fushi_sync_server.dart';

/// 视频刮削元数据端点（`docs/specs/2026-09-12-interconnect-scrape-metadata.md` §1.3）。
///
/// | 方法 | 路径 | 语义 |
/// |---|---|---|
/// | GET  | `/api/library/metadata?since=<ms>&bookUid=<uid>` | 7c：host 全部作品（增量按 updatedAt；带 bookUid 只回该视频的作品） |
/// | POST | `/api/library/metadata/works` | 7c：`{keys: [key…]}` → 只回这几部作品（能力位 `videoMetadataByKeys`） |
/// | POST | `/api/library/metadata/candidates` | 7a：`{key, query}` → 候选列表 |
/// | POST | `/api/library/metadata/scrape` | 7a：`{key, lookup}` → host 重刮 |
/// | PUT  | `/api/library/metadata` | 7b：`{key, lookup, work, replaceIdentity}` → host 落库 |
/// | POST | `/api/library/metadata/episode-groups` | `{key}` → TMDB 备选排序清单 + 当前选定 |
/// | POST | `/api/library/metadata/episode-group` | `{key, groupId?}` → host 选定排序并重刮 |
///
/// 鉴权走中间件（无豁免）。host 不实现 [VideoMetadataHost] → 404（老 host 天然如此，
/// client 静默跳过）。可解释拒绝回 409 + [VideoMetadataWriteResult] JSON；坏 JSON /
/// 缺字段 400。
extension _FushiSyncServerVideoMetadata on FushiSyncServer {
  /// 按键取：应答与 7c 的 GET 同形。host 没有的键不在结果里，client 据此不再问。
  Future<shelf.Response> _handleVideoMetadataByKeys(
    shelf.Request request,
    String method,
    VideoMetadataHost host,
  ) async {
    if (method != 'POST') return shelf.Response(405);
    final Map<String, dynamic>? json = await readJsonObjectBody(request);
    if (json == null) return shelf.Response(400, body: 'Invalid JSON');
    final Object? raw = json['keys'];
    if (raw is! List<Object?>) {
      return shelf.Response(400, body: 'Invalid body: keys missing');
    }
    final List<VideoMetadataWorkKey> keys;
    try {
      keys = <VideoMetadataWorkKey>[
        for (final Object? key in raw) VideoMetadataWorkKey.fromJson(key),
      ];
    } on FormatException catch (e) {
      return shelf.Response(400, body: 'Invalid body: $e');
    }
    return _worksResponse(await host.encodeVideoMetadataByKeys(keys));
  }

  /// [body] 是 host 编码好的 `{"works": […]}`。
  shelf.Response _worksResponse(Uint8List body) => shelf.Response.ok(
    body,
    headers: const <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
    },
  );

  Future<shelf.Response> _handleLibraryVideoMetadata(
    shelf.Request request,
    String method,
    String reqPath,
    VideoMetadataHost host,
  ) async {
    if (reqPath == syncLiveEndpointPath(SyncKindId.videoMetadata)) {
      switch (method) {
        case 'GET':
          final int? since = int.tryParse(
            request.url.queryParameters['since'] ?? '',
          );
          final String? bookUid = request.url.queryParameters['bookUid'];
          return _worksResponse(
            await host.encodeVideoMetadataListing(
              since: since,
              bookUid: bookUid == null || bookUid.isEmpty ? null : bookUid,
            ),
          );
        case 'PUT':
          final Map<String, dynamic>? json = await readJsonObjectBody(request);
          if (json == null) return shelf.Response(400, body: 'Invalid JSON');
          final VideoMetadataWorkKey key;
          final VideoMetadataLookup? lookup;
          final VideoMetadataWork work;
          try {
            key = VideoMetadataWorkKey.fromJson(json['key']);
            lookup = decodeVideoMetadataLookup(json['lookup']);
            final Object? rawWork = json['work'];
            if (rawWork is! Map) throw const FormatException('work missing');
            work = decodeVideoMetadataWork(rawWork.cast<String, Object?>());
          } on FormatException catch (e) {
            return shelf.Response(400, body: 'Invalid body: $e');
          }
          if (lookup == null) {
            return shelf.Response(400, body: 'Invalid body: lookup missing');
          }
          final VideoMetadataWriteResult result = await host.putVideoMetadata(
            key: key,
            lookup: lookup,
            work: work,
            replaceIdentity: json['replaceIdentity'] == true,
          );
          return _writeResultResponse(result);
        default:
          return shelf.Response(405);
      }
    }

    if (reqPath == '/api/library/metadata/candidates') {
      if (method != 'POST') return shelf.Response(405);
      final Map<String, dynamic>? json = await readJsonObjectBody(request);
      if (json == null) return shelf.Response(400, body: 'Invalid JSON');
      final VideoMetadataWorkKey key;
      try {
        key = VideoMetadataWorkKey.fromJson(json['key']);
      } on FormatException catch (e) {
        return shelf.Response(400, body: 'Invalid body: $e');
      }
      final Object? query = json['query'];
      if (query is! String) {
        return shelf.Response(400, body: 'Invalid body: query missing');
      }
      final List<VideoMetadataCandidateEntry> candidates = await host
          .searchVideoMetadataCandidates(key: key, query: query);
      return jsonResponse(<String, Object?>{
        'candidates': <Object?>[
          for (final VideoMetadataCandidateEntry c in candidates) c.toJson(),
        ],
      });
    }

    if (reqPath == '/api/library/metadata/scrape') {
      if (method != 'POST') return shelf.Response(405);
      final Map<String, dynamic>? json = await readJsonObjectBody(request);
      if (json == null) return shelf.Response(400, body: 'Invalid JSON');
      final VideoMetadataWorkKey key;
      final VideoMetadataLookup? lookup;
      try {
        key = VideoMetadataWorkKey.fromJson(json['key']);
        lookup = decodeVideoMetadataLookup(json['lookup']);
      } on FormatException catch (e) {
        return shelf.Response(400, body: 'Invalid body: $e');
      }
      if (lookup == null) {
        return shelf.Response(400, body: 'Invalid body: lookup missing');
      }
      final VideoMetadataWriteResult result = await host.scrapeVideoMetadata(
        key: key,
        lookup: lookup,
      );
      return _writeResultResponse(result);
    }

    return shelf.Response.notFound('Not found');
  }

  /// `POST /api/library/metadata/episode-groups` 与 `…/episode-group`：TMDB 备选排序（Shoko
  /// PreferredAlternateOrderingID）。可选能力：host 不实现 [VideoMetadataOrderingHost] 时由端点表回
  /// 「没装」的 404（host_routes.part 的 `videoMetadataOrdering`），客户端归一成「对端不支持」。
  Future<shelf.Response> _handleVideoMetadataOrdering(
    shelf.Request request,
    String reqPath,
    VideoMetadataOrderingHost ordering,
  ) async {
    final Map<String, dynamic>? json = await readJsonObjectBody(request);
    if (json == null) return shelf.Response(400, body: 'Invalid JSON');
    final VideoMetadataWorkKey key;
    try {
      key = VideoMetadataWorkKey.fromJson(json['key']);
    } on FormatException catch (e) {
      return shelf.Response(400, body: 'Invalid body: $e');
    }
    if (reqPath.endsWith('/episode-groups')) {
      final VideoMetadataEpisodeGroupListing? listing = await ordering
          .listVideoMetadataEpisodeGroups(key: key);
      if (listing == null) {
        return _writeResultResponse(
          const VideoMetadataWriteResult.conflict(
            VideoMetadataConflict.ambiguousWork,
          ),
        );
      }
      return jsonResponse(listing.toJson());
    }
    final Object? groupId = json['groupId'];
    if (groupId != null && groupId is! String) {
      return shelf.Response(400, body: 'Invalid body: groupId');
    }
    return _writeResultResponse(
      await ordering.setVideoMetadataEpisodeGroup(
        key: key,
        groupId: groupId as String?,
      ),
    );
  }

  /// 成功 200、可解释拒绝 409，body 都是 [VideoMetadataWriteResult.toJson]。
  shelf.Response _writeResultResponse(VideoMetadataWriteResult result) {
    final String body = jsonEncode(result.toJson());
    return shelf.Response(
      result.isOk ? 200 : 409,
      body: body,
      headers: <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
      },
    );
  }
}
