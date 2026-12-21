import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/aggregate_wire_codec.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';

import '../support/app_host_test_assembly.dart';

const List<int> _coverBytes = <int>[0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4];

/// RIFF....WEBP 魔数（BUG-1122 回归：webp 封面必须按 image/webp 下发）。
const List<int> _webpCoverBytes = <int>[
  0x52, 0x49, 0x46, 0x46, 0x08, 0x00, 0x00, 0x00, //
  0x57, 0x45, 0x42, 0x50,
];

/// Fake service：dict 方法存根（不抛，返回空），books 方法真实记录调用。
class _FakeLibraryService implements FushiLibraryHostService {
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
  Future<File> exportDictionary(String name) async {
    throw StateError('not used in books test');
  }

  @override
  Future<void> importDictionary(File packageFile) async {}

  @override
  Future<void> deleteDictionary(String name) async {}

  // ── books ────────────────────────────────────────────────────────────────────
  final List<RemoteBookInfo> books = <RemoteBookInfo>[
    // BUG-1699：带合集归属，守卫端点层字段裁剪不得丢 collection。
    const RemoteBookInfo(
      title: 'Sample',
      hasContent: true,
      collection: RemoteCollectionMembership(
        collectionName: 'Sample Collection',
        collectionType: 'collection',
        sortIndex: 2,
      ),
    ),
  ];
  final List<String> deletedBooks = <String>[];
  final List<String> importedBooks = <String>[];
  final List<({String? title, String tempBasename})> importedBookMeta =
      <({String? title, String tempBasename})>[];
  Error? importBookError;

  @override
  Future<List<RemoteBookInfo>> listBooks() async => books;

  @override
  Future<File> exportBook(String title) async {
    if (!books.any((RemoteBookInfo b) => b.title == title)) {
      throw StateError('book not found: $title');
    }
    final Directory tmp = Directory.systemTemp.createTempSync('hbk_exp');
    final File f = File('${tmp.path}/$title.epub');
    f.writeAsBytesSync(utf8.encode('EPUB:$title'));
    return f;
  }

  @override
  Future<void> importBook(
    File epubFile, {
    String? title,
    String? displayTitle,
    int displayTitleAt = 0,
  }) async {
    if (importBookError != null) {
      throw importBookError!;
    }
    importedBookMeta.add((
      title: title,
      tempBasename: p.basename(epubFile.path),
    ));
    importedBooks.add(await epubFile.readAsString());
  }

  @override
  Future<void> deleteBook(String title) async => deletedBooks.add(title);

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

  // ── local audio stubs ──────────────────────────────────────────────────────
  @override
  Future<List<RemoteLocalAudioInfo>> listLocalAudio() async =>
      <RemoteLocalAudioInfo>[];

  @override
  Future<File> exportLocalAudio(String displayName) async =>
      throw UnimplementedError('not used in books test');

  @override
  Future<void> importLocalAudio(File packageFile) async {}

  @override
  Future<void> deleteLocalAudio(String displayName) async {}

  // ── audiobook stubs ────────────────────────────────────────────────────────
  @override
  Future<List<RemoteAudiobookInfo>> listAudiobooks() async =>
      <RemoteAudiobookInfo>[];

  @override
  Future<File> exportAudiobook(String bookKey) async =>
      throw UnimplementedError('not used in books test');

  @override
  Future<bool> audiobookExists(String bookKey) async => false;

  @override
  Future<void> importAudiobook(
    File packageFile, {
    String? bookKeyOverride,
  }) async {}

  @override
  Future<void> deleteAudiobook(String bookKey) async {}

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
  const String token = 'test-token';
  late String base;
  String authHeader() => 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';

  setUp(() async {
    lib = _FakeLibraryService();
    server = partialSyncServer(
      syncDataDir: Directory.systemTemp.createTempSync('hbk_books_srv').path,
      port: 0,
      token: token,
      allowLan: false,
      libraryService: lib,
    );
    await server.start();
    base = 'http://127.0.0.1:${server.port}';
  });

  tearDown(() async => server.stop());

  // ── capabilities ─────────────────────────────────────────────────────────────

  test(
    'GET /api/capabilities reports books == true when service injected',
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
      expect(live['books'], true);
      c.close();
    },
  );

  // ── list ─────────────────────────────────────────────────────────────────────

  test('GET /api/library/books lists host books with hasContent', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/books'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    final List<dynamic> json =
        jsonDecode(await res.transform(utf8.decoder).join()) as List<dynamic>;
    expect(json.length, 1);
    final Map<dynamic, dynamic> first = json.first as Map<dynamic, dynamic>;
    expect(first['title'], 'Sample');
    expect(first['hasContent'], true);
    // BUG-1699：合集归属经端点层字段裁剪（_remoteBookJsonForRequest）后仍在。
    final Map<dynamic, dynamic>? collection =
        first['collection'] as Map<dynamic, dynamic>?;
    expect(collection, isNotNull, reason: '端点层裁剪不得丢 collection 字段');
    expect(collection!['name'], 'Sample Collection');
    expect(collection['collectionType'], 'collection');
    expect(collection['sortIndex'], 2);
    c.close();
  });

  test('GET /api/library/books exposes and serves book covers', () async {
    final File cover = File(
      '${Directory.systemTemp.createTempSync('hbk_book_cover').path}/cover.png',
    )..writeAsBytesSync(_coverBytes);
    lib.books[0] = RemoteBookInfo.fromJson(<String, Object?>{
      'title': 'Sample',
      'hasContent': true,
      'coverPath': cover.path,
    });
    addTearDown(() => cover.parent.deleteSync(recursive: true));

    final HttpClient c = HttpClient();
    final HttpClientRequest listReq = await c.getUrl(
      Uri.parse('$base/api/library/books'),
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

  test('BUG-1122: .webp book cover is served as image/webp, '
      'not application/octet-stream', () async {
    final File cover = File(
      '${Directory.systemTemp.createTempSync('hbk_book_cover_webp').path}'
      '/cover.webp',
    )..writeAsBytesSync(_webpCoverBytes);
    lib.books[0] = RemoteBookInfo.fromJson(<String, Object?>{
      'title': 'Sample',
      'hasContent': true,
      'coverPath': cover.path,
    });
    addTearDown(() => cover.parent.deleteSync(recursive: true));

    final HttpClient c = HttpClient();
    final HttpClientRequest listReq = await c.getUrl(
      Uri.parse('$base/api/library/books'),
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
    expect(coverRes.headers.contentType?.mimeType, 'image/webp');
    final List<int> body = await coverRes.fold<List<int>>(<int>[], (
      List<int> acc,
      List<int> chunk,
    ) {
      acc.addAll(chunk);
      return acc;
    });
    expect(body, _webpCoverBytes);
    c.close();
  });

  // ── GET single ───────────────────────────────────────────────────────────────

  test('GET /api/library/books/<title> streams epub bytes', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/books/Sample'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200);
    expect(res.headers.contentType?.mimeType, 'application/epub+zip');
    final String body = await res.transform(utf8.decoder).join();
    expect(body, 'EPUB:Sample');
    c.close();
  });

  test('GET /api/library/books/<missing> returns 404', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/books/NoSuchBook'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 404);
    await res.drain<void>();
    c.close();
  });

  // ── PUT ──────────────────────────────────────────────────────────────────────

  test('PUT /api/library/books/<title> imports body', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.putUrl(
      Uri.parse('$base/api/library/books/NewBook'),
    );
    req.headers.set('authorization', authHeader());
    req.add(utf8.encode('EPUB:NewBook'));
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, anyOf(200, 201, 204));
    expect(lib.importedBooks, contains('EPUB:NewBook'));
    c.close();
  });

  // ── DELETE ───────────────────────────────────────────────────────────────────

  test('DELETE /api/library/books/<title> deletes and returns 204', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.deleteUrl(
      Uri.parse('$base/api/library/books/Sample'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, anyOf(200, 204));
    expect(lib.deletedBooks, contains('Sample'));
    c.close();
  });

  // ── auth ─────────────────────────────────────────────────────────────────────

  test('unauthenticated request to /api/library/books returns 401', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/books'),
    );
    // no Authorization header
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 401);
    await res.drain<void>();
    c.close();
  });

  // ── path traversal ───────────────────────────────────────────────────────────

  test('path-traversal title is rejected with 403', () async {
    final HttpClient c = HttpClient();

    // DELETE with path-traversal → must NOT reach lib.deletedBooks.
    final HttpClientRequest delReq = await c.deleteUrl(
      Uri.parse('$base/api/library/books/%2e%2e%2fevil'),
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
      lib.deletedBooks,
      isEmpty,
      reason: 'no deletion must occur for a traversal title',
    );

    // GET with path-traversal → must also be 403.
    final HttpClientRequest getReq = await c.getUrl(
      Uri.parse('$base/api/library/books/%2e%2e%2fevil'),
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

  // 反斜杠是 Windows 的路径分隔符，闸门里 `id.contains('\')` 是**独立**的一支：
  // 已有用例的攻击串全是 `%2e%2e%2f`（含 `/` 且含 `..`），把 `\` 这一支整条删掉
  // 也照样全绿。下面两条专挑「只触发反斜杠这一支」的输入。
  test('反斜杠路径穿越 title 被 403 拒绝（Windows 分隔符）', () async {
    final HttpClient c = HttpClient();

    // `..\evil`：反斜杠 + `..`，Windows 上是真穿越。
    final HttpClientRequest delReq = await c.deleteUrl(
      Uri.parse('$base/api/library/books/..%5Cevil'),
    );
    delReq.headers.set('authorization', authHeader());
    final HttpClientResponse delRes = await delReq.close();
    expect(
      delRes.statusCode,
      403,
      reason: r'DELETE with "..\evil" must be 403 Forbidden',
    );
    await delRes.drain<void>();
    expect(
      lib.deletedBooks,
      isEmpty,
      reason: 'no deletion must occur for a backslash traversal title',
    );

    c.close();
  });

  test('含反斜杠但不含 .. 或 / 的绝对路径被 403 拒绝', () async {
    final HttpClient c = HttpClient();

    // `C:\Windows\win.ini`——**不含** `..`、**不含** `/`，只触发闸门的反斜杠一支。
    // 这条是反斜杠分支唯一的负向验证锚点：删掉 `id.contains('\')` 只有它会红。
    final HttpClientRequest getReq = await c.getUrl(
      Uri.parse('$base/api/library/books/C%3A%5CWindows%5Cwin.ini'),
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
      Uri.parse('$base/api/library/books/C%3A%5CWindows%5Cwin.ini'),
    );
    delReq.headers.set('authorization', authHeader());
    final HttpClientResponse delRes = await delReq.close();
    expect(delRes.statusCode, 403);
    await delRes.drain<void>();
    expect(lib.deletedBooks, isEmpty);

    c.close();
  });

  // `/api/library/books/<id>/cover` 此前**没有任何**穿越用例，且服务层
  // （bookCoverPath）不做第二道校验——删掉那行 _rejectUnsafeAssetId 调用，全套测试
  // 照绿。这条把它钉住。
  test('cover 端点拒绝路径穿越 bookId', () async {
    final HttpClient c = HttpClient();

    for (final String evil in <String>[
      '..%2Fevil', // ../evil
      '..%5Cevil', // ..\evil
      'C%3A%5CWindows%5Cwin.ini', // C:\Windows\win.ini（无 .. 无 /）
    ]) {
      final HttpClientRequest req = await c.getUrl(
        Uri.parse('$base/api/library/books/$evil/cover'),
      );
      req.headers.set('authorization', authHeader());
      final HttpClientResponse res = await req.close();
      expect(
        res.statusCode,
        403,
        reason: 'GET /books/$evil/cover 必须 403（闸门先于封面解析）',
      );
      await res.drain<void>();
    }

    c.close();
  });

  // ── no service injected ──────────────────────────────────────────────────────

  test('books endpoints return 404 when no service injected', () async {
    final FushiSyncServer bare = partialSyncServer(
      syncDataDir: Directory.systemTemp.createTempSync('hbk_bare').path,
      port: 0,
      token: token,
      allowLan: false,
      // libraryService 为 null
    );
    await bare.start();
    final String bareBase = 'http://127.0.0.1:${bare.port}';
    final HttpClient c = HttpClient();
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$bareBase/api/library/books'),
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

  // ── CJK title ────────────────────────────────────────────────────────────────

  test('GET /api/library/books/<CJK-title> 正确解码中文书名', () async {
    lib.books.add(const RemoteBookInfo(title: '三体', hasContent: true));
    final HttpClient c = HttpClient();
    final String encoded = Uri.encodeComponent('三体');
    final HttpClientRequest req = await c.getUrl(
      Uri.parse('$base/api/library/books/$encoded'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, 200, reason: 'GET 三体 应返回 200，双重解码会致 500');
    final String body = await res.transform(utf8.decoder).join();
    expect(body, 'EPUB:三体', reason: 'server 应以正确 CJK 书名（三体）调用 exportBook');
    c.close();
  });

  test('PUT /api/library/books/<CJK-title> 以中文书名导入', () async {
    final HttpClient c = HttpClient();
    final String encoded = Uri.encodeComponent('三体');
    final HttpClientRequest req = await c.putUrl(
      Uri.parse('$base/api/library/books/$encoded'),
    );
    req.headers.set('authorization', authHeader());
    req.add(utf8.encode('EPUB:三体'));
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, anyOf(200, 201, 204), reason: 'PUT 三体 应成功（2xx）');
    expect(
      lib.importedBooks,
      contains('EPUB:三体'),
      reason: 'importBook 应被以正确内容调用',
    );
    c.close();
  });

  test('DELETE /api/library/books/<CJK-title> 以中文书名删除', () async {
    lib.books.add(const RemoteBookInfo(title: '三体', hasContent: true));
    final HttpClient c = HttpClient();
    final String encoded = Uri.encodeComponent('三体');
    final HttpClientRequest req = await c.deleteUrl(
      Uri.parse('$base/api/library/books/$encoded'),
    );
    req.headers.set('authorization', authHeader());
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, anyOf(200, 204), reason: 'DELETE 三体 应成功');
    expect(
      lib.deletedBooks,
      contains('三体'),
      reason: 'deleteBook 应以解码后中文名「三体」被调用',
    );
    c.close();
  });
  // ── progress 端点（GET/PUT /api/library/books/<bookKey>/progress, TODO-767）──

  test('PUT /api/library/books/<key>/progress 写 host 进度，GET 拉回一致', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest put = await c.putUrl(
      Uri.parse('$base/api/library/books/BookProg/progress'),
    );
    put.headers.set('authorization', authHeader());
    put.headers.set('content-type', 'application/json');
    put.write(
      jsonEncode(<String, Object?>{
        'sectionIndex': 3,
        'normCharOffset': 4200,
        'charOffset': 99,
        'updatedAtMs': 1700000000000,
      }),
    );
    final HttpClientResponse putRes = await put.close();
    expect(putRes.statusCode, 200);
    await putRes.drain<void>();

    // host fake 真存了进度。
    expect(lib.bookProgress['BookProg']?.sectionIndex, 3);
    expect(lib.bookProgress['BookProg']?.updatedAtMs, 1700000000000);

    final HttpClientRequest get = await c.getUrl(
      Uri.parse('$base/api/library/books/BookProg/progress'),
    );
    get.headers.set('authorization', authHeader());
    final HttpClientResponse getRes = await get.close();
    expect(getRes.statusCode, 200);
    final Map<String, dynamic> json =
        jsonDecode(await getRes.transform(utf8.decoder).join())
            as Map<String, dynamic>;
    expect(json['sectionIndex'], 3);
    expect(json['normCharOffset'], 4200);
    expect(json['charOffset'], 99);
    expect(json['updatedAtMs'], 1700000000000);
    c.close();
  });

  test('GET 未知书 progress → empty(0/0)', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest get = await c.getUrl(
      Uri.parse('$base/api/library/books/NoSuchBook/progress'),
    );
    get.headers.set('authorization', authHeader());
    final HttpClientResponse res = await get.close();
    expect(res.statusCode, 200);
    final Map<String, dynamic> json =
        jsonDecode(await res.transform(utf8.decoder).join())
            as Map<String, dynamic>;
    expect(json['updatedAtMs'], 0);
    expect(json['sectionIndex'], 0);
    c.close();
  });

  test('progress 端点拒绝路径穿越 bookKey', () async {
    final HttpClient c = HttpClient();
    final HttpClientRequest get = await c.getUrl(
      Uri.parse('$base/api/library/books/..%2Fevil/progress'),
    );
    get.headers.set('authorization', authHeader());
    final HttpClientResponse res = await get.close();
    expect(
      res.statusCode,
      403,
      reason:
          '闸门必须在服务层之前判掉；放成 anyOf(403,404) 会让删掉闸门调用后'
          '仍因「书不存在」返回 404 而测试照绿',
    );
    await res.drain<void>();
    c.close();
  });

  test('PUT progress 含 CJK bookKey 经 URL 解码落到 host', () async {
    final HttpClient c = HttpClient();
    final String encoded = Uri.encodeComponent('三体');
    final HttpClientRequest put = await c.putUrl(
      Uri.parse('$base/api/library/books/$encoded/progress'),
    );
    put.headers.set('authorization', authHeader());
    put.headers.set('content-type', 'application/json');
    put.write(
      jsonEncode(<String, Object?>{
        'sectionIndex': 7,
        'normCharOffset': 1000,
        'charOffset': -1,
        'updatedAtMs': 1700000001234,
      }),
    );
    final HttpClientResponse res = await put.close();
    expect(res.statusCode, 200);
    await res.drain<void>();
    expect(lib.bookProgress['三体']?.sectionIndex, 7);
    c.close();
  });

  test(
    'PUT /api/library/books/<title> 含 Windows 非法字符与保留名时使用安全临时名并透传原始书名',
    () async {
      final List<String> trickyTitles = <String>[
        'ネトゲの嫁は女の子じゃないと思った?',
        'ネトゲの嫁は女の子じゃないと思った? Lv.7',
        'Title: Part*1 "Quoted" <Tag> | Pipe',
        'CON',
      ];
      final List<Object> uncaught = <Object>[];
      await runZonedGuarded(() async {
        final HttpClient c = HttpClient();
        try {
          for (final String title in trickyTitles) {
            final HttpClientRequest put = await c.putUrl(
              Uri.parse(
                '$base/api/library/books/${Uri.encodeComponent(title)}',
              ),
            );
            put.headers.set('authorization', authHeader());
            put.add(utf8.encode('EPUB:$title'));
            final HttpClientResponse res = await put.close();
            final String body = await res.transform(utf8.decoder).join();
            expect(
              res.statusCode,
              200,
              reason: 'title="$title" should succeed, body=$body',
            );
          }
        } finally {
          c.close();
        }
      }, (Object e, StackTrace _) => uncaught.add(e));
      expect(uncaught, isEmpty, reason: '上传不应向 Zone 泄漏未捕获异常');
      expect(
        lib.importedBookMeta.map(
          (({String? title, String tempBasename}) m) => m.title,
        ),
        trickyTitles,
      );
      expect(
        lib.importedBookMeta
            .map((({String? title, String tempBasename}) m) => m.tempBasename)
            .toSet(),
        <String>{'upload.epub'},
      );
      expect(lib.importedBooks, <String>[
        for (final String t in trickyTitles) 'EPUB:$t',
      ]);
    },
  );

  test(
    'PUT /api/library/books/<title> 导入抛错返回 500 含原因且不泄漏 UncaughtZone',
    () async {
      lib.importBookError = StateError('corrupt epub payload');
      final List<Object> uncaught = <Object>[];
      await runZonedGuarded(() async {
        final HttpClient c = HttpClient();
        try {
          final HttpClientRequest put = await c.putUrl(
            Uri.parse(
              '$base/api/library/books/${Uri.encodeComponent('Broken? Book')}',
            ),
          );
          put.headers.set('authorization', authHeader());
          put.add(utf8.encode('BAD'));
          final HttpClientResponse res = await put.close();
          final String body = await res.transform(utf8.decoder).join();
          expect(res.statusCode, 500);
          expect(body, contains('Import failed:'));
          expect(body, contains('corrupt epub payload'));
        } finally {
          c.close();
        }
      }, (Object e, StackTrace _) => uncaught.add(e));
      expect(uncaught, isEmpty);
    },
  );
}
