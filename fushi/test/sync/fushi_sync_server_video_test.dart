import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';

import '../support/app_host_test_assembly.dart';

const List<int> _coverBytes = <int>[0x89, 0x50, 0x4e, 0x47, 5, 6, 7, 8];

DateTime _uniqueSubtitleCacheMtime(String seed) {
  final int offsetMs = seed.hashCode & 0x3fffffff;
  return DateTime.fromMillisecondsSinceEpoch(1700000000000 + offsetMs);
}

/// Fake 库服务：视频方法真实、其他方法存根。
///
/// 包含一个 id 含斜杠的视频（bookUid = `video/sample`），指向临时视频文件和字幕文件。
class _FakeLibraryService
    implements FushiLibraryHostService, VideoPlaybackSyncHost {
  @override
  Future<List<RemoteActivityEvent>> listActivityEvents({
    int limit = 100,
  }) async => const <RemoteActivityEvent>[];

  @override
  Future<String?> videoCoverPath(String id) async {
    for (final RemoteVideoInfo v in await listVideos()) {
      if (v.id == id) return v.coverPath;
    }
    return null;
  }

  @override
  Future<String?> bookCoverPath(String id) async {
    for (final RemoteBookInfo b in await listBooks()) {
      if (b.downloadId == id || b.title == id) return b.coverPath;
    }
    return null;
  }

  @override
  Future<Uint8List> getAggregateBody() async =>
      encodeAggregateWireJson(const AggregateSnapshot().toJson());

  @override
  Future<bool> applyAggregateBody(Uint8List body) async => true;

  @override
  Future<CollectionManifest> getCollectionManifest() async =>
      CollectionManifest.empty;

  @override
  Future<CollectionManifest> mergeCollectionManifest(
    CollectionManifest incoming,
  ) async => incoming;

  _FakeLibraryService() {
    // 创建临时视频文件（内容为已知字节）
    final Directory tmp = Directory.systemTemp.createTempSync('hbk_vid_test');
    videoFile = File('${tmp.path}/sample.mp4');
    videoFile.writeAsBytesSync(_videoBytes);
    videoFile.setLastModifiedSync(_uniqueSubtitleCacheMtime(tmp.path));
    // 创建临时字幕文件：用 ASS 覆盖远端 sidecar 不能退化成 .srt 的协议契约。
    subtitleFile = File('${tmp.path}/sample.ja.ass');
    subtitleFile.writeAsStringSync(
      '[Script Info]\n'
      'Title: test\n'
      '[Events]\n'
      'Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,テスト\n',
    );
    coverFile = File('${tmp.path}/sample.png')..writeAsBytesSync(_coverBytes);
    // TODO-885 多集播放列表 fake：两集各自的视频文件（按 episodeIndex 反查）。
    ep0File = File('${tmp.path}/ep0.mp4')
      ..writeAsBytesSync(<int>[10, 11, 12, 13]);
    ep1File = File('${tmp.path}/ep1.mp4')
      ..writeAsBytesSync(<int>[20, 21, 22, 23, 24]);
    ep1SubFile = File('${tmp.path}/ep1.ja.srt')..writeAsStringSync('ep1 sub');
  }

  static final List<int> _videoBytes = List<int>.generate(16, (int i) => i);

  late final File videoFile;
  late final File subtitleFile;
  late final File coverFile;
  late final File ep0File;
  late final File ep1File;
  late final File ep1SubFile;

  /// id 含斜杠，模拟真实 VideoBooks.bookUid
  static const String videoId = 'video/sample';

  /// TODO-885 多集播放列表 id（含斜杠）。
  static const String playlistId = 'video/playlist';

  @override
  Future<List<RemoteVideoInfo>> listVideos() async {
    // 镜像生产 _videoInfoFromRow：清单条目带上 host 记录的播放进度（TODO-653）
    // 与字幕调轴（BUG-1620）。
    final ({int positionMs, int updatedAtMs}) p = await getVideoPosition(
      videoId,
    );
    final VideoPlaybackSyncState d = await getVideoPlayback(videoId);
    return <RemoteVideoInfo>[
      RemoteVideoInfo.fromJson(<String, Object?>{
        'id': videoId,
        'title': 'Sample Video',
        'sizeBytes': 16,
        'hasSubtitle': true,
        'coverPath': coverFile.path,
        'positionMs': p.positionMs,
        'positionUpdatedAtMs': p.updatedAtMs,
        'delayMs': d.delayMs,
        'delayUpdatedAtMs': d.delayAt,
        // BUG-1699：合集归属必须穿过端点层的字段裁剪（_remoteVideoJsonForRequest
        // 的 remove/补回）活着到 wire——此前端点层零断言，裁剪逻辑改坏不转红。
        'collection': <String, Object?>{
          'name': 'Sample Collection',
          'collectionType': 'collection',
          'sortIndex': 3,
        },
      }),
    ];
  }

  final List<({String id, String title, String? fileName})> uploaded =
      <({String id, String title, String? fileName})>[];

  @override
  Future<bool> videoExists(String id, {int episodeIndex = 0}) async {
    // 与真实实现同契约：只认「DB 行」+ 播放列表下标（playlistId 有 0/1 两集）。
    if (id == playlistId) return episodeIndex == 0 || episodeIndex == 1;
    if (episodeIndex != 0) return false;
    return id == videoId || uploaded.any((u) => u.id == id);
  }

  @override
  Future<void> importVideoSubtitle(
    File subtitleFile, {
    required String id,
    required String suffix,
  }) async {}

  @override
  Future<void> importVideo(
    File videoFile, {
    required String id,
    required String title,
    String? originalFileName,
  }) async {
    uploaded.add((id: id, title: title, fileName: originalFileName));
  }

  @override
  Future<File?> resolveVideoFile(String id, {int episodeIndex = 0}) async {
    if (id == videoId) return videoFile;
    if (id == playlistId) {
      if (episodeIndex == 0) return ep0File;
      if (episodeIndex == 1) return ep1File;
      return null; // 越界安全拒绝。
    }
    return null;
  }

  @override
  Future<File?> resolveVideoSubtitle(
    String id, {
    String langCode = 'ja',
    int episodeIndex = 0,
  }) async {
    if (id == videoId) return subtitleFile;
    if (id == playlistId && episodeIndex == 1) return ep1SubFile;
    return null;
  }

  /// BUG-1004：host 端裁音频段 fake——已知视频 + 合法区间时返回一个**独立临时目录**里的
  /// 音频文件（服务端回传后会 deleteSync 该文件父目录，故绝不能落在共享 tmp）。记录入参供断言。
  static const List<int> clipBytes = <int>[0xAA, 0xBB, 0xCC, 0xDD];
  int? lastClipStartMs;
  int? lastClipEndMs;
  int? lastClipEpisode;
  int? lastClipAudioIndex;

  @override
  Future<File?> clipVideoAudio(
    String id, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  }) async {
    lastClipStartMs = startMs;
    lastClipEndMs = endMs;
    lastClipEpisode = episodeIndex;
    lastClipAudioIndex = audioStreamIndex;
    if (endMs <= startMs) return null;
    final File? f = await resolveVideoFile(id, episodeIndex: episodeIndex);
    if (f == null) return null;
    final Directory d = Directory.systemTemp.createTempSync('hbk_clip_fake');
    return File('${d.path}/clip.aac')..writeAsBytesSync(clipBytes);
  }

  // ── dict stubs ──────────────────────────────────────────────────────────────
  @override
  Future<List<RemoteDictionaryInfo>> listDictionaries() async =>
      <RemoteDictionaryInfo>[];

  @override
  Future<File> exportDictionary(String name) async =>
      throw UnimplementedError('not used in video test');

  @override
  Future<void> importDictionary(File packageFile) async {}

  @override
  Future<void> deleteDictionary(String name) async {}

  // ── books stubs ─────────────────────────────────────────────────────────────
  @override
  Future<List<RemoteBookInfo>> listBooks() async => <RemoteBookInfo>[];

  @override
  Future<File> exportBook(String title) async =>
      throw UnimplementedError('not used in video test');

  @override
  Future<void> importBook(
    File epubFile, {
    String? title,
    String? displayTitle,
    int displayTitleAt = 0,
  }) async {}

  @override
  Future<void> deleteBook(String title) async {}

  final Map<String, RemoteBookProgress> bookProgress =
      <String, RemoteBookProgress>{};

  @override
  Future<RemoteBookProgress> getBookProgress(String bookKey) async =>
      bookProgress[bookKey] ?? RemoteBookProgress.empty;

  @override
  Future<void> putBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {
    final RemoteBookProgress current =
        bookProgress[bookKey] ?? RemoteBookProgress.empty;
    // 与真 host 同一判定（`putBookProgress` 即无前置条件的 `resolveRegisterWrite`）。
    bookProgress[bookKey] = resolveRegisterWrite(
      kBookProgressRegister,
      current: current,
      incoming: progress,
      expected: null,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    ).next;
  }

  // ── local audio stubs ───────────────────────────────────────────────────────
  @override
  Future<List<RemoteLocalAudioInfo>> listLocalAudio() async =>
      <RemoteLocalAudioInfo>[];

  @override
  Future<File> exportLocalAudio(String displayName) async =>
      throw UnimplementedError('not used in video test');

  @override
  Future<void> importLocalAudio(File packageFile) async {}

  @override
  Future<void> deleteLocalAudio(String displayName) async {}

  // ── audiobook stubs ─────────────────────────────────────────────────────────
  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() async =>
      <RemoteAudiobookInfo>[];

  @override
  Future<File> exportAudiobook(String bookKey) async =>
      throw UnimplementedError('not used in video test');

  @override
  Future<bool> audiobookExists(String bookKey) async => false;

  @override
  Future<void> importAudiobook(
    File packageFile, {
    String? bookKeyOverride,
  }) async {}

  @override
  Future<void> deleteAudiobook(String bookKey) async {}

  // ── video position（真实内存实现，TODO-653 端点往返测试用）──────────────────
  final Map<String, ({int positionMs, int updatedAtMs})> videoPositions =
      <String, ({int positionMs, int updatedAtMs})>{};

  static String _posKey(String id, int episodeIndex) =>
      episodeIndex <= 0 ? id : '$id#ep$episodeIndex';

  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  ) async => (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) async {}

  @override
  Future<({int positionMs, int updatedAtMs})> getVideoPosition(
    String id, {
    int episodeIndex = 0,
  }) async =>
      videoPositions[_posKey(id, episodeIndex)] ??
      (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) async {
    final String key = _posKey(id, episodeIndex);
    final ({int positionMs, int updatedAtMs}) current =
        videoPositions[key] ?? (positionMs: 0, updatedAtMs: 0);
    videoPositions[key] = resolvePositionLww(
      localPositionMs: current.positionMs,
      localUpdatedAtMs: current.updatedAtMs,
      remotePositionMs: positionMs < 0 ? 0 : positionMs,
      remoteUpdatedAtMs: updatedAtMs,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  // ── 播放偏好跨设备同步（in-memory 镜像 host 逐字段 LWW 语义）─────────────────

  final Map<String, VideoPlaybackSyncState> videoPlayback =
      <String, VideoPlaybackSyncState>{};

  @override
  Future<VideoPlaybackSyncState> getVideoPlayback(String id) async =>
      videoPlayback[id] ?? const VideoPlaybackSyncState();

  @override
  Future<void> putVideoPlayback(
    String id,
    VideoPlaybackSyncState incoming,
  ) async {
    videoPlayback[id] = VideoPlaybackSyncState.merge(
      videoPlayback[id] ?? const VideoPlaybackSyncState(),
      incoming,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  }
}

/// 不实现 [VideoPlaybackSyncHost] 的最小库服务——只为「老 host 能力探测负向」用例存在。
/// playback 路由在触达任何库方法前先 `is` 探测能力 → 404，故其余成员留 noSuchMethod。
/// 认 `clipaudio?discTitle=` 的库服务（远端原盘会话）。
class _DiscTitleAudioLibraryService extends _FakeLibraryService
    implements VideoDiscTitleAudioHost {
  String? lastDiscTitle;
  String? lastDiscTitleId;

  @override
  Future<File?> clipVideoDiscTitleAudio(
    String id, {
    required String discTitle,
    required int startMs,
    required int endMs,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  }) async {
    lastDiscTitleId = id;
    lastDiscTitle = discTitle;
    lastClipStartMs = startMs;
    lastClipEndMs = endMs;
    lastClipAudioIndex = audioStreamIndex;
    final Directory d = Directory.systemTemp.createTempSync('hbk_clip_disc');
    return File('${d.path}/clip.aac')
      ..writeAsBytesSync(_FakeLibraryService.clipBytes);
  }
}

class _NoDelayCapabilityService implements FushiLibraryHostService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('BUG-1620 负向用例不应触达库方法');
}

void main() {
  late FushiSyncServer server;
  late _FakeLibraryService lib;
  late _EmbeddedSubtitleFfmpegBackend ffmpeg;
  const String token = 'test-token-video';
  late String base;
  String authHeader() => 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

  setUp(() async {
    ffmpeg = _EmbeddedSubtitleFfmpegBackend();
    setFfmpegBackendForTesting(ffmpeg);
    lib = _FakeLibraryService();
    server = partialSyncServer(
      syncDataDir: Directory.systemTemp.createTempSync('hbk_vid_srv').path,
      port: 0,
      token: token,
      allowLan: false,
      libraryService: lib,
    );
    await server.start();
    base = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async {
    setFfmpegBackendForTesting(null);
    await server.stop();
  });

  // ── capabilities ─────────────────────────────────────────────────────────────

  test('GET /api/capabilities 包含 videos == true', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/capabilities'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    final Map<String, dynamic> json =
        jsonDecode(await res.transform(utf8.decoder).join())
            as Map<String, dynamic>;
    final Map<dynamic, dynamic> live =
        json['liveLibrary'] as Map<dynamic, dynamic>;
    expect(
      live['videos'],
      true,
      reason: '注入了 libraryService 时 videos 能力应为 true',
    );
    c.close();
  });

  // ── list ─────────────────────────────────────────────────────────────────────

  test('GET /api/library/videos 列出视频（需 Basic 鉴权）', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    final List<dynamic> json =
        jsonDecode(await res.transform(utf8.decoder).join()) as List<dynamic>;
    expect(json.length, 1);
    final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
    expect(first['id'], 'video/sample', reason: 'id 含斜杠应被正确序列化');
    expect(first['title'], 'Sample Video');
    expect(first['hasSubtitle'], true);
    // BUG-1699：合集归属经端点层字段裁剪后仍在（客户端据此把远端占位卡折进合集）。
    final Map<dynamic, dynamic>? collection =
        first['collection'] as Map<dynamic, dynamic>?;
    expect(
      collection,
      isNotNull,
      reason: '端点层裁剪（_remoteVideoJsonForRequest）不得丢 collection 字段',
    );
    expect(collection!['name'], 'Sample Collection');
    expect(collection['collectionType'], 'collection');
    expect(collection['sortIndex'], 3);
    c.close();
  });

  // ── clipaudio（BUG-1004：host 端裁 mining 句子音频）──────────────────────────

  test('GET clipaudio 返回裁好的音频字节（audio/aac，Basic 鉴权，透传入参）', () async {
    final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse(
        '$base/api/library/videos/$encodedId/clipaudio'
        '?startMs=1000&endMs=3000&audioStreamIndex=2&ac=1&bitrate=64k',
      ),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    expect(res.headers.contentType?.mimeType, 'audio/aac');
    final List<int> bytes = await res.fold<List<int>>(<int>[], (
      List<int> a,
      List<int> b,
    ) {
      a.addAll(b);
      return a;
    });
    expect(bytes, _FakeLibraryService.clipBytes);
    expect(lib.lastClipStartMs, 1000);
    expect(lib.lastClipEndMs, 3000);
    expect(lib.lastClipAudioIndex, 2);
    c.close();
  });

  test('GET clipaudio 非法区间（endMs<=startMs / 缺参）→ 400', () async {
    final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse(
        '$base/api/library/videos/$encodedId/clipaudio?startMs=3000&endMs=1000',
      ),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 400);
    c.close();
  });

  test('GET clipaudio 未知视频 → 404', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse(
        '$base/api/library/videos/video/nope/clipaudio?startMs=0&endMs=1000',
      ),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 404);
    c.close();
  });

  group('clipaudio?discTitle=（远端原盘会话按盘 + title 裁音频）', () {
    Future<(int, Map<dynamic, dynamic>)> capabilities(String at) async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$at/api/capabilities'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      final Map<String, dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      c.close();
      return (res.statusCode, json['liveLibrary'] as Map<dynamic, dynamic>);
    }

    Future<int> get(String at, String query) async {
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$at/api/library/videos/$encodedId/clipaudio?$query'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      await res.drain<void>();
      c.close();
      return res.statusCode;
    }

    test('不实现的 host：能力位 false，带 discTitle 的请求 404、不退回按行裁', () async {
      final (int code, Map<dynamic, dynamic> live) = await capabilities(base);
      expect(code, 200);
      expect(live[kVideoClipAudioDiscTitleCapability], isFalse);
      expect(live[kVideoClipAudioDiscTitleAngleCapability], isFalse);
      expect(live[kVideoClipAudioDiscTitleDvdCapability], isFalse);
      expect(live[kVideoClipAudioDiscTitleDvdAngleCapability], isFalse);
      expect(
        await get(
          base,
          'startMs=0&endMs=1000&discTitle=BDMV/PLAYLIST/00005.mpls',
        ),
        404,
      );
      expect(lib.lastClipStartMs, isNull, reason: '不能照 <id> 那一行裁出别的 title');
    });

    test('实现的 host：能力位 true，discTitle 透传；与 episode 同给 → 400', () async {
      final _DiscTitleAudioLibraryService disc =
          _DiscTitleAudioLibraryService();
      final FushiSyncServer discServer = partialSyncServer(
        syncDataDir: Directory.systemTemp.createTempSync('hbk_vid_disc').path,
        port: 0,
        token: token,
        allowLan: false,
        libraryService: disc,
      );
      await discServer.start();
      try {
        final String at = 'http://127.0.0.1:${discServer.port}';
        final (int _, Map<dynamic, dynamic> live) = await capabilities(at);
        expect(live[kVideoClipAudioDiscTitleCapability], isTrue);
        expect(live[kVideoClipAudioDiscTitleAngleCapability], isTrue);
        expect(live[kVideoClipAudioDiscTitleDvdCapability], isTrue);
        expect(live[kVideoClipAudioDiscTitleDvdAngleCapability], isTrue);
        expect(
          await get(
            at,
            'startMs=0&endMs=90000&audioStreamIndex=1'
            '&discTitle=BDMV/PLAYLIST/00005.mpls',
          ),
          200,
        );
        expect(disc.lastDiscTitleId, _FakeLibraryService.videoId);
        expect(disc.lastDiscTitle, 'BDMV/PLAYLIST/00005.mpls');
        expect(disc.lastClipEndMs, 90000);
        expect(disc.lastClipAudioIndex, 1);
        expect(disc.lastClipEpisode, isNull, reason: '没走按行裁的 clipVideoAudio');
        expect(
          await get(
            at,
            'startMs=0&endMs=1000&episode=1'
            '&discTitle=BDMV/PLAYLIST/00005.mpls',
          ),
          400,
        );
      } finally {
        await discServer.stop();
      }
    });
  });

  test('GET clipaudio 未鉴权 → 401（不在 /stream 豁免名单）', () async {
    final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse(
        '$base/api/library/videos/$encodedId/clipaudio?startMs=0&endMs=1000',
      ),
    );
    // 不设 Authorization 头
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 401);
    c.close();
  });

  test('GET /api/library/videos exposes and serves video covers', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest listReq = await c.getUrl(
      Uri.parse('$base/api/library/videos'),
    );
    listReq.headers.set('authorization', authHeader());
    final HttpClientResponse listRes = await listReq.close();
    expect(listRes.statusCode, 200);
    final List<dynamic> json =
        jsonDecode(await listRes.transform(utf8.decoder).join())
            as List<dynamic>;
    final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
    expect(first['hasCover'], true);
    final Uri coverUri = Uri.parse(first['coverUrl'] as String);

    final HttpClientRequest coverReq = await c.getUrl(coverUri);
    coverReq.headers.set('authorization', authHeader());
    final HttpClientResponse coverRes = await coverReq.close();
    expect(coverRes.statusCode, 200);
    expect(coverRes.headers.contentType?.mimeType, 'image/png');
    final List<int> body = await coverRes.fold<List<int>>(<int>[], (
      List<int> acc,
      List<int> chunk,
    ) {
      acc.addAll(chunk);
      return acc;
    });
    expect(body, _coverBytes);
    c.close();
  });

  test('GET /api/library/videos 未鉴权返回 401', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos'),
    );
    // 不设 Authorization 头
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 401);
    await res.drain<void>();
    c.close();
  });

  // ── streamurl ──────────────────────────────────────────────────────────────

  test(
    'GET /api/library/videos/<id>/streamurl 返回含 token 的 stream url',
    () async {
      final HttpClient c = HttpClient();
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/$encodedId/streamurl'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      final Map<String, dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      expect(json['url'], isNotNull, reason: '应有 stream url');
      final String url = json['url'] as String;
      expect(url, contains('/stream'), reason: 'url 应指向 stream 端点');
      expect(url, contains('token='), reason: 'url 应携带 token 参数');
      expect(json['subtitleUrl'], isNotNull, reason: '有字幕时应返回 subtitleUrl');
      expect(
        json['subtitleFileName'],
        'sample.ja.ass',
        reason: '远端字幕协议必须保留 sidecar 扩展名，客户端才不会按 .srt 误解析',
      );
      c.close();
    },
  );

  test('GET /api/library/videos/<id>/streamurl 未鉴权返回 401', () async {
    final HttpClient c = HttpClient();
    final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos/$encodedId/streamurl'),
    );
    // 不设 Authorization 头
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 401);
    await res.drain<void>();
    c.close();
  });

  // ── stream（token 鉴权，豁免 Basic）──────────────────────────────────────────

  test(
    'GET /api/library/videos/<id>/streamurl exposes embedded subtitle tracks',
    () async {
      final HttpClient c = HttpClient();
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/$encodedId/streamurl'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      final Map<String, dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join())
              as Map<String, dynamic>;

      final List<dynamic> tracks =
          json['embeddedSubtitleTracks'] as List<dynamic>;
      expect(tracks, hasLength(3));
      final Map<String, dynamic> subrip = (tracks[0] as Map)
          .cast<String, dynamic>();
      final Map<String, dynamic> movText = (tracks[1] as Map)
          .cast<String, dynamic>();
      final Map<String, dynamic> pgs = (tracks[2] as Map)
          .cast<String, dynamic>();

      expect(subrip['streamIndex'], 0);
      expect(subrip['codec'], 'subrip');
      expect(subrip['isText'], isTrue);
      expect(subrip['url'], contains('embeddedStreamIndex=0'));
      expect(subrip['fileName'], endsWith('.srt'));
      expect(movText['codec'], 'mov_text');
      expect(movText['fileName'], endsWith('.srt'));
      expect(pgs['codec'], 'hdmv_pgs_subtitle');
      expect(pgs['isText'], isFalse);
      expect(pgs.containsKey('url'), isFalse);
      c.close();
    },
  );

  test(
    'GET /api/library/videos/<id>/subtitle extracts embedded text subtitle',
    () async {
      final HttpClient c = HttpClient();
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final Uri subtitleUri = Uri.parse(
        '$base/api/library/videos/$encodedId/subtitle?embeddedStreamIndex=0',
      );
      final HttpClientRequest req = await c.getUrl(subtitleUri);
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();

      expect(res.statusCode, 200);
      final String body = await res.transform(utf8.decoder).join();
      expect(body, contains('Remote embedded subtitle'));
      expect(ffmpeg.extractedSubtitleIndices, contains(0));
      expect(
        ffmpeg.extractedSubtitleIndices,
        contains(1),
        reason: 'remote extraction should reuse the all-text-track demux path',
      );
      c.close();
    },
  );

  test(
    'GET embedded graphical subtitle returns 404 instead of fake text',
    () async {
      final HttpClient c = HttpClient();
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final Uri subtitleUri = Uri.parse(
        '$base/api/library/videos/$encodedId/subtitle?embeddedStreamIndex=2',
      );
      final HttpClientRequest req = await c.getUrl(subtitleUri);
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();

      expect(res.statusCode, 404);
      await res.drain<void>();
      c.close();
    },
  );

  group('video stream', () {
    /// 取得有效 stream url（含 token）。
    Future<String> getStreamUrl(HttpClient c) async {
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/$encodedId/streamurl'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200, reason: '取流地址应成功');
      final Map<String, dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      return json['url'] as String;
    }

    test('GET stream（不带 Basic、带有效 token）→ 200 全量 + Accept-Ranges', () async {
      final HttpClient c = HttpClient();
      final String streamUrl = await getStreamUrl(c);
      final HttpClientRequest req = await c.getUrl(Uri.parse(streamUrl));
      // 故意不设 Authorization 头（测试豁免 Basic）
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      expect(
        res.headers.value('accept-ranges'),
        'bytes',
        reason: '应携带 Accept-Ranges: bytes',
      );
      final List<int> body = await res.fold(<int>[], (
        List<int> a,
        List<int> b,
      ) {
        return a..addAll(b);
      });
      expect(body.length, 16, reason: '应返回全部 16 字节');
      expect(
        body,
        List<int>.generate(16, (int i) => i),
        reason: '内容应与 fake 视频文件一致',
      );
      c.close();
    });

    test(
      'GET stream 带 Range: bytes=0-3 → 206 + Content-Range + 4 字节',
      () async {
        final HttpClient c = HttpClient();
        final String streamUrl = await getStreamUrl(c);
        final HttpClientRequest req = await c.getUrl(Uri.parse(streamUrl));
        req.headers.set('range', 'bytes=0-3');
        final HttpClientResponse res = await req.close();
        expect(res.statusCode, 206, reason: 'Range 请求应返回 206 Partial Content');
        expect(
          res.headers.value('content-range'),
          'bytes 0-3/16',
          reason: 'Content-Range 应为 bytes 0-3/16',
        );
        final List<int> body = await res.fold(<int>[], (
          List<int> a,
          List<int> b,
        ) {
          return a..addAll(b);
        });
        expect(body.length, 4, reason: 'body 应为 4 字节');
        expect(body, <int>[0, 1, 2, 3], reason: '字节内容应为 0..3');
        c.close();
      },
    );

    test('GET stream 带无效 token → 403', () async {
      final HttpClient c = HttpClient();
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final HttpClientRequest req = await c.getUrl(
        Uri.parse(
          '$base/api/library/videos/$encodedId/stream?token=invalid_token_xyz',
        ),
      );
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 403, reason: '无效 token 应返回 403，不能泄漏文件内容');
      await res.drain<void>();
      c.close();
    });

    test('GET stream token 对应不同 video id → 403', () async {
      final HttpClient c = HttpClient();
      // 先取一个合法 token
      final String streamUrl = await getStreamUrl(c);
      final Uri streamUri = Uri.parse(streamUrl);
      final String tokenValue = streamUri.queryParameters['token']!;
      // 用合法 token 但配一个不存在的 id
      final HttpClientRequest req = await c.getUrl(
        Uri.parse(
          '$base/api/library/videos/video/other/stream?token=$tokenValue',
        ),
      );
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, anyOf(403, 404), reason: '合法 token 配错误 id 应被拒绝');
      await res.drain<void>();
      c.close();
    });

    test('GET stream 不带 token 且不带 Basic → 401', () async {
      final HttpClient c = HttpClient();
      final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/$encodedId/stream'),
      );
      // 不带任何鉴权
      final HttpClientResponse res = await req.close();
      expect(
        res.statusCode,
        anyOf(401, 403),
        reason: '豁免 Basic 后但无 token，handler 应拒绝',
      );
      await res.drain<void>();
      c.close();
    });
  });

  // ── subtitle ─────────────────────────────────────────────────────────────────

  test('GET /api/library/videos/<id>/subtitle（带 Basic）→ 200 字幕内容', () async {
    final HttpClient c = HttpClient();
    final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos/$encodedId/subtitle'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    expect(res.headers.contentType?.mimeType, 'text/plain');
    final String body = await res.transform(utf8.decoder).join();
    expect(body, contains('テスト'), reason: '应返回字幕内容');
    c.close();
  });

  test('GET /api/library/videos/<id>/subtitle 未鉴权返回 401', () async {
    final HttpClient c = HttpClient();
    final String encodedId = Uri.encodeFull(_FakeLibraryService.videoId);
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos/$encodedId/subtitle'),
    );
    // 不设 Authorization 头
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 401);
    await res.drain<void>();
    c.close();
  });

  test('GET /api/library/videos/<missing-id>/subtitle 返回 404', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos/video/no_such/subtitle'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 404);
    await res.drain<void>();
    c.close();
  });

  // ── path traversal ────────────────────────────────────────────────────────────

  test('id 含 .. 的穿越尝试 → 403 或 404', () async {
    final HttpClient c = HttpClient();

    // streamurl 端点：`/api/library/videos/../evil/streamurl`
    final HttpClientRequest req1 = await c.getUrl(
      Uri.parse(
        '$base/api/library/videos/${Uri.encodeFull('../evil')}/streamurl',
      ),
    );
    req1.headers.set('authorization', authHeader());
    final HttpClientResponse res1 = await req1.close();
    expect(res1.statusCode, anyOf(400, 403, 404), reason: '含 .. 的 id 应被拒绝');
    await res1.drain<void>();

    // subtitle 端点
    final HttpClientRequest req2 = await c.getUrl(
      Uri.parse(
        '$base/api/library/videos/${Uri.encodeFull('../evil')}/subtitle',
      ),
    );
    req2.headers.set('authorization', authHeader());
    final HttpClientResponse res2 = await req2.close();
    expect(
      res2.statusCode,
      anyOf(400, 403, 404),
      reason: '含 .. 的 id 在 subtitle 端点应被拒绝',
    );
    await res2.drain<void>();

    c.close();
  });

  // ── no service injected ───────────────────────────────────────────────────────

  test('无 service 注入时视频端点返回 404', () async {
    final FushiSyncServer bare = partialSyncServer(
      syncDataDir: Directory.systemTemp.createTempSync('hbk_vid_bare').path,
      port: 0,
      token: token,
      allowLan: false,
      // libraryService 为 null
    );
    await bare.start();
    final String bareBase = 'http://127.0.0.1:${bare.port}';
    final HttpClient c = HttpClient();

    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$bareBase/api/library/videos'),
    );
    req.headers.set(
      'authorization',
      'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
    );
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 404, reason: '无 libraryService 时视频列表应返回 404');
    await res.drain<void>();

    c.close();
    await bare.stop();
  });

  // ── video position（TODO-653 跨设备进度同步端点往返）──────────────────────────

  Future<int> putPosition(int positionMs, int updatedAtMs) async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.putUrl(
      Uri.parse('$base/api/library/videos/video%2Fsample/position'),
    );
    req.headers.set('authorization', authHeader());
    req.headers.set('content-type', 'application/json');
    req.write(
      jsonEncode(<String, Object?>{
        'positionMs': positionMs,
        'positionUpdatedAtMs': updatedAtMs,
      }),
    );
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    c.close();
    return res.statusCode;
  }

  Future<Map<String, dynamic>> getPosition() async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos/video%2Fsample/position'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    final Map<String, dynamic> json =
        jsonDecode(await res.transform(utf8.decoder).join())
            as Map<String, dynamic>;
    c.close();
    return json;
  }

  test('GET position 初始无记录返回 0/0', () async {
    final Map<String, dynamic> json = await getPosition();
    expect(json['positionMs'], 0);
    expect(json['positionUpdatedAtMs'], 0);
  });

  test('PUT 进度 → GET 读回同值（跨设备往返）', () async {
    expect(await putPosition(600000, 1700000000000), 200);
    final Map<String, dynamic> json = await getPosition();
    expect(json['positionMs'], 600000, reason: 'A 设备写入的进度应在 host 落定');
    expect(json['positionUpdatedAtMs'], 1700000000000);
  });

  test('PUT 较新时间戳覆盖；较旧时间戳被拒（取较新者）', () async {
    expect(await putPosition(600000, 1700000000000), 200);
    // 较新上报覆盖。
    expect(await putPosition(900000, 1700000005000), 200);
    Map<String, dynamic> json = await getPosition();
    expect(json['positionMs'], 900000);
    expect(json['positionUpdatedAtMs'], 1700000005000);
    // 较旧的滞后上报（来自落后设备）不得回退已存的新进度。
    expect(await putPosition(120000, 1699999990000), 200);
    json = await getPosition();
    expect(json['positionMs'], 900000, reason: '旧时间戳不应回退新进度');
    expect(json['positionUpdatedAtMs'], 1700000005000);
  });

  test('PUT 未知视频 id 返回 404（不写脏 prefs）', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.putUrl(
      Uri.parse('$base/api/library/videos/video%2Fmissing/position'),
    );
    req.headers.set('authorization', authHeader());
    req.headers.set('content-type', 'application/json');
    req.write(
      jsonEncode(<String, Object?>{
        'positionMs': 1000,
        'positionUpdatedAtMs': 1700000000000,
      }),
    );
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 404, reason: '未知视频 id 应被拒绝');
    await res.drain<void>();
    c.close();
  });

  test('listVideos 带回 host 进度，供 client 跨设备恢复', () async {
    expect(await putPosition(420000, 1700000000000), 200);
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/videos'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    final List<dynamic> json =
        jsonDecode(await res.transform(utf8.decoder).join()) as List<dynamic>;
    final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
    expect(first['positionMs'], 420000, reason: 'host 进度应随清单条目带回，client 据此恢复');
    expect(first['positionUpdatedAtMs'], 1700000000000);
    c.close();
  });

  // ── 播放偏好跨设备同步端点（BUG-1620 起步，泛化为 /playback；与 /position 对称）──
  group('video playback sync endpoint', () {
    Future<int> putPlayback(
      Map<String, Object?> body, {
      String encodedId = 'video%2Fsample',
    }) async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.putUrl(
        Uri.parse('$base/api/library/videos/$encodedId/playback'),
      );
      req.headers.set('authorization', authHeader());
      req.headers.set('content-type', 'application/json');
      req.write(jsonEncode(body));
      final HttpClientResponse res = await req.close();
      await res.drain<void>();
      c.close();
      return res.statusCode;
    }

    Future<Map<String, dynamic>> getPlayback() async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/video%2Fsample/playback'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      final Map<String, dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      c.close();
      return json;
    }

    test('GET 初始无记录返回空状态；PUT 全字段 → GET 读回（负值/清除保真）', () async {
      Map<String, dynamic> json = await getPlayback();
      expect(json.containsKey('delayAt'), isFalse);

      expect(
        await putPlayback(<String, Object?>{
          'delayMs': -1500,
          'delayAt': 1700000000000,
          'audioTrackId': '3',
          'audioTrackAt': 1700000000000,
          'secondarySubtitleSource': 'embedded:4',
          'secondarySubtitleAt': 1700000000000,
          'secondaryDelayMs': 250,
          'secondaryDelayAt': 1700000000000,
        }),
        200,
      );
      json = await getPlayback();
      expect(json['delayMs'], -1500, reason: '负调轴保真');
      expect(json['audioTrackId'], '3');
      expect(json['secondarySubtitleSource'], 'embedded:4');
      expect(json['secondaryDelayMs'], 250);
      // 带戳清除（副字幕调轴回跟随）：值缺席 + at 更新。
      expect(
        await putPlayback(<String, Object?>{'secondaryDelayAt': 1700000005000}),
        200,
      );
      json = await getPlayback();
      expect(
        json.containsKey('secondaryDelayMs'),
        isFalse,
        reason: '带戳清除必须覆盖旧值',
      );
      expect(json['secondaryDelayAt'], 1700000005000);
    });

    test('逐字段严格较新者胜：旧戳单字段 PUT 不回退也不影响其它字段', () async {
      expect(
        await putPlayback(<String, Object?>{
          'delayMs': 2000,
          'delayAt': 1700000005000,
          'audioTrackId': '1',
          'audioTrackAt': 1700000005000,
        }),
        200,
      );
      expect(
        await putPlayback(<String, Object?>{
          'delayMs': -999,
          'delayAt': 1699999990000,
        }),
        200,
      );
      final Map<String, dynamic> json = await getPlayback();
      expect(json['delayMs'], 2000, reason: '旧时间戳不应回退新调轴');
      expect(json['audioTrackId'], '1', reason: '未携带的字段不受影响');
    });

    test('PUT/GET 未知视频 id 返回 404（存在性闸门，不写脏）', () async {
      expect(
        await putPlayback(<String, Object?>{
          'delayMs': 1,
          'delayAt': 1700000000000,
        }, encodedId: 'video%2Fmissing'),
        404,
      );
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/video%2Fmissing/playback'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      c.close();
    });

    test('未鉴权请求被拒（playback 端点在 Basic 鉴权闸门内）', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos/video%2Fsample/playback'),
      );
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 401, reason: '无 Basic 头必须 401，不得泄露播放偏好');
      await res.drain<void>();
      c.close();
    });

    test('listVideos 带回 host 调轴 + 时间戳，供 client LWW 决议', () async {
      expect(
        await putPlayback(<String, Object?>{
          'delayMs': -1500,
          'delayAt': 1700000000000,
        }),
        200,
      );
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/videos'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      final List<dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join()) as List<dynamic>;
      final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
      expect(first['delayMs'], -1500);
      expect(first['delayUpdatedAtMs'], 1700000000000);
      c.close();
    });

    test(
      '老 host（无 VideoPlaybackSyncHost 能力）→ 404（client best-effort 降级）',
      () async {
        final FushiSyncServer legacy = partialSyncServer(
          syncDataDir: Directory.systemTemp
              .createTempSync('hbk_vid_nodelay')
              .path,
          port: 0,
          token: token,
          allowLan: false,
          libraryService: _NoDelayCapabilityService(),
        );
        await legacy.start();
        try {
          final HttpClient c = HttpClient();
          final HttpClientRequest req = await c.getUrl(
            Uri.parse(
              'http://127.0.0.1:${legacy.port}'
              '/api/library/videos/video%2Fsample/playback',
            ),
          );
          req.headers.set('authorization', authHeader());
          final HttpClientResponse res = await req.close();
          expect(res.statusCode, 404, reason: '能力探测负向应落 404，与老 host 行为一致');
          await res.drain<void>();
          c.close();
        } finally {
          await legacy.stop();
        }
      },
    );
  });

  // ── TODO-885 per-episode streamurl / subtitle / position ──────────────────
  group('TODO-885 remote playlist per-episode', () {
    String enc(String id) => Uri.encodeFull(id);

    Future<Map<String, dynamic>> streamUrlForEpisode(
      HttpClient c,
      int episode,
    ) async {
      final HttpClientRequest req = await c.getUrl(
        Uri.parse(
          '$base/api/library/videos/${enc(_FakeLibraryService.playlistId)}'
          '/streamurl?episode=$episode',
        ),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200, reason: 'episode $episode streamurl ok');
      return jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
    }

    test(
      'streamurl?episode=N streams that episode file (DB-only lookup)',
      () async {
        final HttpClient c = HttpClient();
        final Map<String, dynamic> j1 = await streamUrlForEpisode(c, 1);
        final String url1 = j1['url'] as String;
        expect(url1, contains('/stream'));
        expect(
          url1,
          contains('episode=1'),
          reason: 'stream url must carry the episode index',
        );

        // 拉 ep1 流，断言拿到的是 ep1 的字节（5 字节），不是 ep0。
        final HttpClientRequest streamReq = await c.getUrl(Uri.parse(url1));
        final HttpClientResponse streamRes = await streamReq.close();
        expect(streamRes.statusCode, 200);
        final List<int> body = await streamRes.fold(<int>[], (
          List<int> a,
          List<int> b,
        ) {
          return a..addAll(b);
        });
        expect(body, <int>[
          20,
          21,
          22,
          23,
          24,
        ], reason: 'episode 1 stream must serve ep1 bytes, not ep0');
        c.close();
      },
    );

    test('streamurl?episode=N exposes that episode sidecar subtitle', () async {
      final HttpClient c = HttpClient();
      final Map<String, dynamic> j1 = await streamUrlForEpisode(c, 1);
      expect(
        j1['subtitleUrl'],
        isNotNull,
        reason: 'episode 1 has a sidecar subtitle',
      );
      final Uri subUri = Uri.parse(j1['subtitleUrl'] as String);
      expect(
        subUri.queryParameters['episode'],
        '1',
        reason: 'subtitle url must carry the episode index',
      );
      final HttpClientRequest subReq = await c.getUrl(subUri);
      subReq.headers.set('authorization', authHeader());
      final HttpClientResponse subRes = await subReq.close();
      expect(subRes.statusCode, 200);
      final String subBody = await subRes.transform(utf8.decoder).join();
      expect(subBody, contains('ep1 sub'));
      c.close();

      // episode 0 has no sidecar -> no subtitleUrl.
      final HttpClient c2 = HttpClient();
      final Map<String, dynamic> j0 = await streamUrlForEpisode(c2, 0);
      expect(
        j0['subtitleUrl'],
        isNull,
        reason: 'episode 0 has no sidecar subtitle',
      );
      c2.close();
    });

    test(
      'out-of-range episode index is rejected (404, no path traversal)',
      () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest req = await c.getUrl(
          Uri.parse(
            '$base/api/library/videos/${enc(_FakeLibraryService.playlistId)}'
            '/streamurl?episode=99',
          ),
        );
        req.headers.set('authorization', authHeader());
        final HttpClientResponse res = await req.close();
        expect(
          res.statusCode,
          404,
          reason: 'unknown episode index must not resolve any file',
        );
        await res.drain<void>();
        c.close();
      },
    );

    test('position?episode=N is isolated per episode', () async {
      final HttpClient c = HttpClient();
      // PUT ep1 position.
      final HttpClientRequest put = await c.putUrl(
        Uri.parse(
          '$base/api/library/videos/${enc(_FakeLibraryService.playlistId)}'
          '/position?episode=1',
        ),
      );
      put.headers.set('authorization', authHeader());
      put.headers.set('content-type', 'application/json');
      put.write(
        jsonEncode(<String, Object?>{
          'positionMs': 88000,
          'positionUpdatedAtMs': 1700000000000,
        }),
      );
      final HttpClientResponse putRes = await put.close();
      expect(putRes.statusCode, 200);
      await putRes.drain<void>();

      // GET ep1 -> 88000.
      final HttpClientRequest get1 = await c.getUrl(
        Uri.parse(
          '$base/api/library/videos/${enc(_FakeLibraryService.playlistId)}'
          '/position?episode=1',
        ),
      );
      get1.headers.set('authorization', authHeader());
      final HttpClientResponse get1Res = await get1.close();
      final Map<String, dynamic> j1 =
          jsonDecode(await get1Res.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      expect(j1['positionMs'], 88000);

      // GET ep0 -> still 0 (per-episode isolation).
      final HttpClientRequest get0 = await c.getUrl(
        Uri.parse(
          '$base/api/library/videos/${enc(_FakeLibraryService.playlistId)}'
          '/position?episode=0',
        ),
      );
      get0.headers.set('authorization', authHeader());
      final HttpClientResponse get0Res = await get0.close();
      final Map<String, dynamic> j0 =
          jsonDecode(await get0Res.transform(utf8.decoder).join())
              as Map<String, dynamic>;
      expect(
        j0['positionMs'],
        0,
        reason: 'episode 0 must not inherit episode 1 progress',
      );
      c.close();
    });
  });
}

class _EmbeddedSubtitleFfmpegBackend implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async =>
      const FfmpegRunResult(returnCode: 0, output: '{"format":{}}');

  final List<int> extractedSubtitleIndices = <int>[];

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    if (args.contains('-hide_banner')) {
      return const FfmpegRunResult(
        returnCode: 1,
        output: '''
  Stream #0:0: Video: h264
  Stream #0:1(jpn): Subtitle: subrip (srt) (default)
  Stream #0:2(eng): Subtitle: mov_text (tx3g)
  Stream #0:3(jpn): Subtitle: hdmv_pgs_subtitle
''',
      );
    }

    for (int i = 0; i < args.length - 2; i++) {
      if (args[i] == '-map' && args[i + 1].startsWith('0:s:')) {
        final int index = int.parse(args[i + 1].substring('0:s:'.length));
        extractedSubtitleIndices.add(index);
        final File output = File(args[i + 2]);
        output.parent.createSync(recursive: true);
        output.writeAsStringSync(_subtitleTextFor(output.path, index));
      }
    }
    return const FfmpegRunResult(returnCode: 0, output: '');
  }

  String _subtitleTextFor(String outputPath, int index) {
    if (outputPath.toLowerCase().endsWith('.ass')) {
      return '''
[Script Info]
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Remote embedded subtitle $index
''';
    }
    return '''
1
00:00:01,000 --> 00:00:02,000
Remote embedded subtitle $index
''';
  }
}
