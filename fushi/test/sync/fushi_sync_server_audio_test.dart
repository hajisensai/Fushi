import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';

import '../support/app_host_test_assembly.dart';

/// Fake 库服务：本地音频 + 有声书方法真实记录调用；dict/books 方法存根。
class _FakeLibraryService
    implements FushiLibraryHostService, AudiobookDelayHost {
  // BUG-1004：host 端裁 mining 句子音频（本测试不涉及，返 null 即可）。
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
  }) async => null;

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

  // ── dict stubs ──────────────────────────────────────────────────────────────
  @override
  Future<List<RemoteDictionaryInfo>> listDictionaries() async =>
      <RemoteDictionaryInfo>[];

  @override
  Future<File> exportDictionary(String name) async =>
      throw UnimplementedError('not used in audio test');

  @override
  Future<void> importDictionary(File packageFile) async {}

  @override
  Future<void> deleteDictionary(String name) async {}

  // ── books stubs ─────────────────────────────────────────────────────────────
  @override
  Future<List<RemoteBookInfo>> listBooks() async => <RemoteBookInfo>[];

  @override
  Future<File> exportBook(String title) async =>
      throw UnimplementedError('not used in audio test');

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

  // ── 本地音频（真实记录）────────────────────────────────────────────────────────
  final List<RemoteLocalAudioInfo> localAudioEntries = <RemoteLocalAudioInfo>[
    const RemoteLocalAudioInfo(displayName: 'NHK'),
  ];
  final List<String> deletedLocalAudio = <String>[];

  /// importLocalAudio 收到的文件内容（string 形式）。
  final List<String> importedLocalAudio = <String>[];

  @override
  Future<List<RemoteLocalAudioInfo>> listLocalAudio() async =>
      localAudioEntries;

  @override
  Future<File> exportLocalAudio(String displayName) async {
    if (!localAudioEntries.any(
      (RemoteLocalAudioInfo a) => a.displayName == displayName,
    )) {
      throw StateError('local audio not found: $displayName');
    }
    final Directory tmp = Directory.systemTemp.createTempSync('hbk_la_exp');
    final File f = File('${tmp.path}/$displayName.localaudio');
    f.writeAsBytesSync(utf8.encode('LOCALAUDIO:$displayName'));
    return f;
  }

  @override
  Future<void> importLocalAudio(File packageFile) async {
    importedLocalAudio.add(await packageFile.readAsString());
  }

  @override
  Future<void> deleteLocalAudio(String displayName) async =>
      deletedLocalAudio.add(displayName);

  // ── 有声书（真实记录）──────────────────────────────────────────────────────────
  final List<RemoteAudiobookInfo> audiobookEntries = <RemoteAudiobookInfo>[
    const RemoteAudiobookInfo(bookKey: 'sample_book', title: 'Sample Book'),
  ];
  final List<String> deletedAudiobooks = <String>[];

  /// importAudiobook 收到的 (content, bookKeyOverride) 对。
  final List<(String, String?)> importedAudiobooks = <(String, String?)>[];

  /// BUG-471a 性能回归 spy：position 路由不得调用重量级 exportAudiobook
  /// （真实实现会整包打 zip 写临时文件），只应走廉价的 audiobookExists。
  int exportAudiobookCalls = 0;
  int audiobookExistsCalls = 0;

  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() async => audiobookEntries;

  @override
  Future<File> exportAudiobook(String bookKey) async {
    exportAudiobookCalls++;
    if (!audiobookEntries.any(
      (RemoteAudiobookInfo ab) => ab.bookKey == bookKey,
    )) {
      throw StateError('audiobook not found: $bookKey');
    }
    final Directory tmp = Directory.systemTemp.createTempSync('hbk_ab_exp');
    final File f = File('${tmp.path}/$bookKey.audiobook');
    f.writeAsBytesSync(utf8.encode('AUDIOBOOK:$bookKey'));
    return f;
  }

  @override
  Future<bool> audiobookExists(String bookKey) async {
    audiobookExistsCalls++;
    return audiobookEntries.any(
      (RemoteAudiobookInfo ab) => ab.bookKey == bookKey,
    );
  }

  @override
  Future<void> importAudiobook(
    File packageFile, {
    String? bookKeyOverride,
  }) async {
    importedAudiobooks.add((await packageFile.readAsString(), bookKeyOverride));
  }

  @override
  Future<void> deleteAudiobook(String bookKey) async =>
      deletedAudiobooks.add(bookKey);

  // ── 有声书断点（真实记录，BUG-471）──────────────────────────────────────────────
  final Map<String, ({int positionMs, int updatedAtMs})> audiobookPositions =
      <String, ({int positionMs, int updatedAtMs})>{};

  @override
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  ) async => audiobookPositions[bookKey] ?? (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  ) async {
    audiobookPositions[bookKey] = (
      positionMs: positionMs < 0 ? 0 : positionMs,
      updatedAtMs: updatedAtMs,
    );
  }

  // ── 有声书调轴（互联完整支持批次，in-memory 镜像 host LWW 语义）────────────────
  final Map<String, ({int delayMs, int updatedAtMs})> audiobookDelays =
      <String, ({int delayMs, int updatedAtMs})>{};

  @override
  Future<({int delayMs, int updatedAtMs})> getAudiobookDelay(
    String identity,
  ) async => audiobookDelays[identity] ?? (delayMs: 0, updatedAtMs: 0);

  @override
  Future<void> putAudiobookDelay(
    String identity,
    int delayMs,
    int updatedAtMs,
  ) async {
    final ({int delayMs, int updatedAtMs}) current =
        audiobookDelays[identity] ?? (delayMs: 0, updatedAtMs: 0);
    audiobookDelays[identity] = resolveDelayLww(
      aDelayMs: current.delayMs,
      aUpdatedAtMs: current.updatedAtMs,
      bDelayMs: delayMs,
      bUpdatedAtMs: updatedAtMs,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
  }

  // ── video stubs (P4-1) ────────────────────────────────────────────────────
  @override
  Future<List<RemoteVideoInfo>> listVideos() async => <RemoteVideoInfo>[];

  @override
  Future<bool> videoExists(String id, {int episodeIndex = 0}) async => false;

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
  }) async {}

  @override
  Future<File?> resolveVideoFile(String id, {int episodeIndex = 0}) async =>
      null;

  @override
  Future<File?> resolveVideoSubtitle(
    String id, {
    String langCode = 'ja',
    int episodeIndex = 0,
  }) async => null;

  @override
  Future<({int positionMs, int updatedAtMs})> getVideoPosition(
    String id, {
    int episodeIndex = 0,
  }) async => (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  }) async {}
}

void main() {
  late FushiSyncServer server;
  late _FakeLibraryService lib;
  const String token = 'test-token-audio';
  late String base;
  String authHeader() => 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

  setUp(() async {
    lib = _FakeLibraryService();
    server = partialSyncServer(
      syncDataDir: Directory.systemTemp.createTempSync('hbk_audio_srv').path,
      port: 0,
      token: token,
      allowLan: false,
      libraryService: lib,
    );
    await server.start();
    base = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async => server.stop());

  // ════════════════════════════════════════════════════════════════════════════
  // capabilities
  // ════════════════════════════════════════════════════════════════════════════

  test(
    'GET /api/capabilities reports audio == true when service injected',
    () async {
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
        live['audio'],
        true,
        reason: 'audio capability must be true when library service is set',
      );
      c.close();
    },
  );

  // ════════════════════════════════════════════════════════════════════════════
  // /api/library/localaudio
  // ════════════════════════════════════════════════════════════════════════════

  group('local audio', () {
    // ── list ──────────────────────────────────────────────────────────────────

    test('GET /api/library/localaudio lists entries', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/localaudio'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      final List<dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join()) as List<dynamic>;
      expect(json.length, 1);
      final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
      expect(first['displayName'], 'NHK');
      c.close();
    });

    // ── GET single ────────────────────────────────────────────────────────────

    test('GET /api/library/localaudio/<name> streams bytes', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/localaudio/NHK'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      expect(res.headers.contentType?.mimeType, 'application/octet-stream');
      final String body = await res.transform(utf8.decoder).join();
      expect(body, 'LOCALAUDIO:NHK');
      c.close();
    });

    test('GET /api/library/localaudio/<missing> returns 404', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/localaudio/NoSuchEntry'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      c.close();
    });

    // ── PUT ───────────────────────────────────────────────────────────────────

    test('PUT /api/library/localaudio/<name> imports body', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.putUrl(
        Uri.parse('$base/api/library/localaudio/NewAudio'),
      );
      req.headers.set('authorization', authHeader());
      req.add(utf8.encode('LOCALAUDIO:NewAudio'));
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, anyOf(200, 201, 204));
      expect(lib.importedLocalAudio, contains('LOCALAUDIO:NewAudio'));
      c.close();
    });

    // ── DELETE ────────────────────────────────────────────────────────────────

    test(
      'DELETE /api/library/localaudio/<name> returns 204 and records call',
      () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest req = await c.deleteUrl(
          Uri.parse('$base/api/library/localaudio/NHK'),
        );
        req.headers.set('authorization', authHeader());
        final HttpClientResponse res = await req.close();
        expect(res.statusCode, anyOf(200, 204));
        expect(lib.deletedLocalAudio, contains('NHK'));
        c.close();
      },
    );

    // ── 401 unauthenticated ───────────────────────────────────────────────────

    test('unauthenticated request returns 401', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/localaudio'),
      );
      // 不设 Authorization 头
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 401);
      await res.drain<void>();
      c.close();
    });

    // ── path traversal 403 ────────────────────────────────────────────────────

    test('含反斜杠的 displayName 被 403 拒绝（Windows 分隔符）', () async {
      final HttpClient c = HttpClient();

      // 不含 `..`、不含 `/`，只触发闸门的反斜杠一支。
      final HttpClientRequest getReq = await c.getUrl(
        Uri.parse('$base/api/library/localaudio/C%3A%5CWindows%5Cwin.ini'),
      );
      getReq.headers.set('authorization', authHeader());
      final HttpClientResponse getRes = await getReq.close();
      expect(
        getRes.statusCode,
        403,
        reason: r'GET with "C:\Windows\win.ini" must be 403 Forbidden',
      );
      await getRes.drain<void>();

      final HttpClientRequest delReq = await c.deleteUrl(
        Uri.parse('$base/api/library/localaudio/C%3A%5CWindows%5Cwin.ini'),
      );
      delReq.headers.set('authorization', authHeader());
      final HttpClientResponse delRes = await delReq.close();
      expect(delRes.statusCode, 403);
      await delRes.drain<void>();
      expect(
        lib.deletedLocalAudio,
        isEmpty,
        reason: 'no deletion must occur for a backslash name',
      );

      c.close();
    });

    test('path-traversal displayName is rejected with 403', () async {
      final HttpClient c = HttpClient();

      final HttpClientRequest delReq = await c.deleteUrl(
        Uri.parse('$base/api/library/localaudio/%2e%2e%2fevil'),
      );
      delReq.headers.set('authorization', authHeader());
      final HttpClientResponse delRes = await delReq.close();
      expect(
        delRes.statusCode,
        403,
        reason: 'DELETE with "../evil" must be 403 Forbidden',
      );
      await delRes.drain<void>();
      expect(
        lib.deletedLocalAudio,
        isEmpty,
        reason: 'no deletion must occur for a traversal name',
      );

      final HttpClientRequest getReq = await c.getUrl(
        Uri.parse('$base/api/library/localaudio/%2e%2e%2fevil'),
      );
      getReq.headers.set('authorization', authHeader());
      final HttpClientResponse getRes = await getReq.close();
      expect(
        getRes.statusCode,
        403,
        reason: 'GET with "../evil" must be 403 Forbidden',
      );
      await getRes.drain<void>();

      c.close();
    });

    // ── no service injected → 404 ─────────────────────────────────────────────

    test('localaudio endpoints return 404 when no service injected', () async {
      final FushiSyncServer bare = partialSyncServer(
        syncDataDir: Directory.systemTemp.createTempSync('hbk_la_bare').path,
        port: 0,
        token: token,
        allowLan: false,
        // libraryService 为 null
      );
      await bare.start();
      final String bareBase = 'http://127.0.0.1:${bare.port}';
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$bareBase/api/library/localaudio'),
      );
      req.headers.set(
        'authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      c.close();
      await bare.stop();
    });

    // ── CJK displayName ───────────────────────────────────────────────────────

    test('GET /api/library/localaudio/<CJK> 正确解码中文名', () async {
      lib.localAudioEntries.add(
        const RemoteLocalAudioInfo(displayName: '日本語音声'),
      );
      final HttpClient c = HttpClient();
      final String encoded = Uri.encodeComponent('日本語音声');
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/localaudio/$encoded'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200, reason: 'GET 日本語音声 应返回 200，双重解码会致 500');
      final String body = await res.transform(utf8.decoder).join();
      expect(
        body,
        'LOCALAUDIO:日本語音声',
        reason: 'server 应以正确 CJK 名调用 exportLocalAudio',
      );
      c.close();
    });

    test('DELETE /api/library/localaudio/<CJK> 以中文名删除', () async {
      lib.localAudioEntries.add(
        const RemoteLocalAudioInfo(displayName: '日本語音声'),
      );
      final HttpClient c = HttpClient();
      final String encoded = Uri.encodeComponent('日本語音声');
      final HttpClientRequest req = await c.deleteUrl(
        Uri.parse('$base/api/library/localaudio/$encoded'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, anyOf(200, 204));
      expect(
        lib.deletedLocalAudio,
        contains('日本語音声'),
        reason: 'deleteLocalAudio 应以解码后中文名被调用',
      );
      c.close();
    });
  });

  // ════════════════════════════════════════════════════════════════════════════
  // /api/library/audiobooks
  // ════════════════════════════════════════════════════════════════════════════

  group('audiobooks', () {
    // ── list ──────────────────────────────────────────────────────────────────

    test('GET /api/library/audiobooks lists entries', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/audiobooks'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      final List<dynamic> json =
          jsonDecode(await res.transform(utf8.decoder).join()) as List<dynamic>;
      expect(json.length, 1);
      final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
      expect(first['bookKey'], 'sample_book');
      expect(first['title'], 'Sample Book');
      c.close();
    });

    // ── GET single ────────────────────────────────────────────────────────────

    test('GET /api/library/audiobooks/<key> streams bytes', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/audiobooks/sample_book'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200);
      expect(res.headers.contentType?.mimeType, 'application/octet-stream');
      final String body = await res.transform(utf8.decoder).join();
      expect(body, 'AUDIOBOOK:sample_book');
      c.close();
    });

    test('GET /api/library/audiobooks/<missing> returns 404', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/audiobooks/no_such_book'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      c.close();
    });

    // ── PUT（含 bookKeyOverride 断言）────────────────────────────────────────

    test(
      'PUT /api/library/audiobooks/<key> imports body and passes bookKeyOverride',
      () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest req = await c.putUrl(
          Uri.parse('$base/api/library/audiobooks/new_book'),
        );
        req.headers.set('authorization', authHeader());
        req.add(utf8.encode('AUDIOBOOK:new_book'));
        final HttpClientResponse res = await req.close();
        expect(res.statusCode, anyOf(200, 201, 204));
        // 断言 fake 收到了正确内容 AND bookKeyOverride == 'new_book'
        expect(
          lib.importedAudiobooks,
          contains(('AUDIOBOOK:new_book', 'new_book')),
          reason: 'importAudiobook 应收到 bookKeyOverride == "new_book"',
        );
        c.close();
      },
    );

    // ── DELETE ────────────────────────────────────────────────────────────────

    test(
      'DELETE /api/library/audiobooks/<key> returns 204 and records call',
      () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest req = await c.deleteUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book'),
        );
        req.headers.set('authorization', authHeader());
        final HttpClientResponse res = await req.close();
        expect(res.statusCode, anyOf(200, 204));
        expect(lib.deletedAudiobooks, contains('sample_book'));
        c.close();
      },
    );

    // ── 401 unauthenticated ───────────────────────────────────────────────────

    test('unauthenticated request returns 401', () async {
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/audiobooks'),
      );
      // 不设 Authorization 头
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 401);
      await res.drain<void>();
      c.close();
    });

    // ── path traversal 403 ────────────────────────────────────────────────────

    // `/api/library/audiobooks/<key>/position` 此前**没有任何**穿越用例，且服务层
    // （getAudiobookPosition / putAudiobookPosition）不做第二道校验——删掉那行
    // _rejectUnsafeAssetId 调用，全套测试照绿。这条把它钉住。
    test('position 端点拒绝路径穿越 bookKey（GET 与 PUT）', () async {
      final HttpClient c = HttpClient();

      for (final String evil in <String>[
        '..%2Fevil', // ../evil
        '..%5Cevil', // ..\evil
        'C%3A%5CWindows%5Cwin.ini', // C:\Windows\win.ini（无 .. 无 /）
      ]) {
        final HttpClientRequest getReq = await c.getUrl(
          Uri.parse('$base/api/library/audiobooks/$evil/position'),
        );
        getReq.headers.set('authorization', authHeader());
        final HttpClientResponse getRes = await getReq.close();
        expect(
          getRes.statusCode,
          403,
          reason:
              'GET /audiobooks/$evil/position 必须 403'
              '（闸门先于 audiobookExists 查询）',
        );
        await getRes.drain<void>();

        final HttpClientRequest putReq = await c.putUrl(
          Uri.parse('$base/api/library/audiobooks/$evil/position'),
        );
        putReq.headers.set('authorization', authHeader());
        putReq.headers.set('content-type', 'application/json');
        putReq.write(
          jsonEncode(<String, Object?>{
            'positionMs': 1,
            'positionUpdatedAtMs': 2,
          }),
        );
        final HttpClientResponse putRes = await putReq.close();
        expect(
          putRes.statusCode,
          403,
          reason: 'PUT /audiobooks/$evil/position 必须 403，不得写脏 prefs',
        );
        await putRes.drain<void>();
      }

      c.close();
    });

    // 反斜杠是 Windows 的路径分隔符，闸门里 `id.contains('\')` 是**独立**的一支；
    // 上面两条既有用例的攻击串都含 `/`，把这一支整条删掉照样全绿。
    test('含反斜杠的 bookKey 被 403 拒绝（Windows 分隔符）', () async {
      final HttpClient c = HttpClient();

      final HttpClientRequest delReq = await c.deleteUrl(
        Uri.parse('$base/api/library/audiobooks/C%3A%5CWindows%5Cwin.ini'),
      );
      delReq.headers.set('authorization', authHeader());
      final HttpClientResponse delRes = await delReq.close();
      expect(
        delRes.statusCode,
        403,
        reason: r'DELETE with "C:\Windows\win.ini" must be 403 Forbidden',
      );
      await delRes.drain<void>();
      expect(
        lib.deletedAudiobooks,
        isEmpty,
        reason: 'no deletion must occur for a backslash key',
      );

      c.close();
    });

    test('path-traversal bookKey is rejected with 403', () async {
      final HttpClient c = HttpClient();

      final HttpClientRequest delReq = await c.deleteUrl(
        Uri.parse('$base/api/library/audiobooks/%2e%2e%2fevil'),
      );
      delReq.headers.set('authorization', authHeader());
      final HttpClientResponse delRes = await delReq.close();
      expect(
        delRes.statusCode,
        403,
        reason: 'DELETE with "../evil" must be 403 Forbidden',
      );
      await delRes.drain<void>();
      expect(
        lib.deletedAudiobooks,
        isEmpty,
        reason: 'no deletion must occur for a traversal key',
      );

      final HttpClientRequest getReq = await c.getUrl(
        Uri.parse('$base/api/library/audiobooks/%2e%2e%2fevil'),
      );
      getReq.headers.set('authorization', authHeader());
      final HttpClientResponse getRes = await getReq.close();
      expect(
        getRes.statusCode,
        403,
        reason: 'GET with "../evil" must be 403 Forbidden',
      );
      await getRes.drain<void>();

      c.close();
    });

    // ── no service injected → 404 ─────────────────────────────────────────────

    test('audiobooks endpoints return 404 when no service injected', () async {
      final FushiSyncServer bare = partialSyncServer(
        syncDataDir: Directory.systemTemp.createTempSync('hbk_ab_bare').path,
        port: 0,
        token: token,
        allowLan: false,
        // libraryService 为 null
      );
      await bare.start();
      final String bareBase = 'http://127.0.0.1:${bare.port}';
      final HttpClient c = HttpClient();
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$bareBase/api/library/audiobooks'),
      );
      req.headers.set(
        'authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 404);
      await res.drain<void>();
      c.close();
      await bare.stop();
    });

    // ── CJK bookKey ───────────────────────────────────────────────────────────

    test('GET /api/library/audiobooks/<CJK> 正确解码中文 bookKey', () async {
      lib.audiobookEntries.add(
        const RemoteAudiobookInfo(bookKey: '三体有声书', title: '三体'),
      );
      final HttpClient c = HttpClient();
      final String encoded = Uri.encodeComponent('三体有声书');
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/audiobooks/$encoded'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, 200, reason: 'GET 三体有声书 应返回 200，双重解码会致 500');
      final String body = await res.transform(utf8.decoder).join();
      expect(
        body,
        'AUDIOBOOK:三体有声书',
        reason: 'server 应以正确 CJK key 调用 exportAudiobook',
      );
      c.close();
    });

    test('PUT /api/library/audiobooks/<CJK> 传递正确的 bookKeyOverride', () async {
      final HttpClient c = HttpClient();
      final String encoded = Uri.encodeComponent('三体有声书');
      final HttpClientRequest req = await c.putUrl(
        Uri.parse('$base/api/library/audiobooks/$encoded'),
      );
      req.headers.set('authorization', authHeader());
      req.add(utf8.encode('AUDIOBOOK:三体有声书'));
      final HttpClientResponse res = await req.close();
      expect(
        res.statusCode,
        anyOf(200, 201, 204),
        reason: 'PUT 三体有声书 应成功（2xx）',
      );
      expect(
        lib.importedAudiobooks,
        contains(('AUDIOBOOK:三体有声书', '三体有声书')),
        reason: 'importAudiobook 应以 bookKeyOverride="三体有声书" 被调用',
      );
      c.close();
    });

    test('DELETE /api/library/audiobooks/<CJK> 以中文 key 删除', () async {
      lib.audiobookEntries.add(
        const RemoteAudiobookInfo(bookKey: '三体有声书', title: '三体'),
      );
      final HttpClient c = HttpClient();
      final String encoded = Uri.encodeComponent('三体有声书');
      final HttpClientRequest req = await c.deleteUrl(
        Uri.parse('$base/api/library/audiobooks/$encoded'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(res.statusCode, anyOf(200, 204));
      expect(
        lib.deletedAudiobooks,
        contains('三体有声书'),
        reason: 'deleteAudiobook 应以解码后中文 key 被调用',
      );
      c.close();
    });

    // ── /position 端点（BUG-471）────────────────────────────────────────────
    group('position', () {
      test('PUT then GET /position round-trips position + timestamp', () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest put = await c.putUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book/position'),
        );
        put.headers.set('authorization', authHeader());
        put.headers.set('content-type', 'application/json');
        put.add(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'positionMs': 123456,
              'positionUpdatedAtMs': 7000,
            }),
          ),
        );
        final HttpClientResponse putRes = await put.close();
        expect(putRes.statusCode, 200);
        await putRes.drain<void>();
        expect(lib.audiobookPositions['sample_book']?.positionMs, 123456);

        final HttpClientRequest get = await c.getUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book/position'),
        );
        get.headers.set('authorization', authHeader());
        final HttpClientResponse getRes = await get.close();
        expect(getRes.statusCode, 200);
        final Map<String, dynamic> json =
            jsonDecode(await getRes.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        expect(json['positionMs'], 123456);
        expect(json['positionUpdatedAtMs'], 7000);
        c.close();
      });

      test('GET/PUT /position uses cheap existence gate, never exportAudiobook '
          '(BUG-471a perf regression)', () async {
        final HttpClient c = HttpClient();
        // PUT
        final HttpClientRequest put = await c.putUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book/position'),
        );
        put.headers.set('authorization', authHeader());
        put.headers.set('content-type', 'application/json');
        put.add(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'positionMs': 42,
              'positionUpdatedAtMs': 100,
            }),
          ),
        );
        await (await put.close()).drain<void>();
        // GET
        final HttpClientRequest get = await c.getUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book/position'),
        );
        get.headers.set('authorization', authHeader());
        await (await get.close()).drain<void>();
        c.close();

        // 路由必须走廉价的 audiobookExists 而非整包打 zip 的 exportAudiobook。
        expect(
          lib.exportAudiobookCalls,
          0,
          reason: 'position 路由不得触发重量级 exportAudiobook 整包导出（性能回归）',
        );
        expect(
          lib.audiobookExistsCalls,
          greaterThanOrEqualTo(2),
          reason: 'GET 与 PUT 各应走一次廉价存在性闸门',
        );
      });

      test('GET /position for missing audiobook returns 404', () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest req = await c.getUrl(
          Uri.parse('$base/api/library/audiobooks/no_such_book/position'),
        );
        req.headers.set('authorization', authHeader());
        final HttpClientResponse res = await req.close();
        expect(
          res.statusCode,
          404,
          reason: 'host 无该有声书时 /position 必须 404，防任意 key 写脏 prefs',
        );
        await res.drain<void>();
        expect(lib.audiobookPositions.containsKey('no_such_book'), isFalse);
        c.close();
      });

      test(
        'PUT /position for missing audiobook returns 404 (no write)',
        () async {
          final HttpClient c = HttpClient();
          final HttpClientRequest put = await c.putUrl(
            Uri.parse('$base/api/library/audiobooks/no_such_book/position'),
          );
          put.headers.set('authorization', authHeader());
          put.headers.set('content-type', 'application/json');
          put.add(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'positionMs': 9999,
                'positionUpdatedAtMs': 5000,
              }),
            ),
          );
          final HttpClientResponse res = await put.close();
          expect(res.statusCode, 404);
          await res.drain<void>();
          expect(lib.audiobookPositions.containsKey('no_such_book'), isFalse);
          c.close();
        },
      );
    });

    // ── /delay 端点（互联完整支持批次：有声书调轴跨设备同步）───────────────────
    group('delay', () {
      Future<int> putDelay(String key, int delayMs, int updatedAtMs) async {
        final HttpClient c = HttpClient();
        final HttpClientRequest put = await c.putUrl(
          Uri.parse('$base/api/library/audiobooks/$key/delay'),
        );
        put.headers.set('authorization', authHeader());
        put.headers.set('content-type', 'application/json');
        put.add(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'delayMs': delayMs,
              'delayUpdatedAtMs': updatedAtMs,
            }),
          ),
        );
        final HttpClientResponse res = await put.close();
        await res.drain<void>();
        c.close();
        return res.statusCode;
      }

      test('PUT then GET /delay round-trips（负值保真）+ 旧戳拒绝', () async {
        expect(await putDelay('sample_book', -1500, 7000), 200);
        expect(lib.audiobookDelays['sample_book']?.delayMs, -1500);
        // 滞后设备旧戳不得回退（LWW 严格较新者胜）。
        expect(await putDelay('sample_book', 999, 5000), 200);
        expect(lib.audiobookDelays['sample_book']?.delayMs, -1500);

        final HttpClient c = HttpClient();
        final HttpClientRequest get = await c.getUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book/delay'),
        );
        get.headers.set('authorization', authHeader());
        final HttpClientResponse res = await get.close();
        expect(res.statusCode, 200);
        final Map<String, dynamic> json =
            jsonDecode(await res.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        expect(json['delayMs'], -1500);
        expect(json['delayUpdatedAtMs'], 7000);
        c.close();
      });

      test('PUT /delay for missing audiobook returns 404 (no write)', () async {
        expect(await putDelay('no_such_book', 1000, 7000), 404);
        expect(
          lib.audiobookDelays.containsKey('no_such_book'),
          isFalse,
          reason: '存在性闸门：任意 key 上报不得写脏',
        );
      });

      test('未鉴权 GET /delay 401（Basic 闸门内）', () async {
        final HttpClient c = HttpClient();
        final HttpClientRequest get = await c.getUrl(
          Uri.parse('$base/api/library/audiobooks/sample_book/delay'),
        );
        final HttpClientResponse res = await get.close();
        expect(res.statusCode, 401);
        await res.drain<void>();
        c.close();
      });
    });
  });
}
