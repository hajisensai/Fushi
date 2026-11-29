import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import '../support/app_host_test_assembly.dart';

void main() {
  group('FushiSyncServer', () {
    late FushiSyncServer server;
    late Directory tempDir;
    late String token;
    // 客户端写回调收到的相对路径（钩子在构造时给）。
    late List<String> clientWrites;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fushi_server_test_');
      final syncDataDir = Directory('${tempDir.path}/sync-data');
      await syncDataDir.create();
      final rootDir = Directory('${syncDataDir.path}/$kSyncRootFolderName');
      await rootDir.create();
      final bookDir = Directory('${rootDir.path}/TestBook');
      await bookDir.create();
      await File('${bookDir.path}/progress_1234_0.5.json').writeAsString(
        jsonEncode({
          'dataId': 0,
          'exploredCharCount': 500,
          'progress': 0.5,
          'lastBookmarkModified': 1234,
        }),
      );

      token = FushiSyncServer.generateToken();
      clientWrites = <String>[];
      server = partialSyncServer(
        syncDataDir: tempDir.path,
        port: 0,
        token: token,
        allowLan: true,
        onClientWrite: clientWrites.add,
      );
    });

    tearDown(() async {
      await server.stop();
      await tempDir.delete(recursive: true);
    });

    test('generateToken produces 256-bit+ base64url token', () {
      final t = FushiSyncServer.generateToken();
      expect(t.length, greaterThanOrEqualTo(40));
      final decoded = base64Url.decode(base64Url.normalize(t));
      expect(decoded.length, 32); // 256 bits
    });

    test('onClientWrite：鉴权通过的 PUT / DELETE 成功后回调相对路径；未鉴权或失败不回调', () async {
      final List<String> writes = clientWrites;
      await server.start();
      final HttpClient client = HttpClient();
      Future<int> send(String method, String path, {bool auth = true}) async {
        final HttpClientRequest request = await client.openUrl(
          method,
          Uri.parse('http://localhost:${server.port}/$path'),
        );
        if (auth) {
          request.headers.set(
            'Authorization',
            'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
          );
        }
        if (method == 'PUT') request.add(utf8.encode('x'));
        final HttpClientResponse response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      }

      const String file = '$kSyncRootFolderName/TestBook/written.bin';
      expect(await send('PUT', file, auth: false), 401);
      expect(writes, isEmpty);
      expect(await send('PUT', file), 201);
      expect(await send('GET', file), 200);
      expect(await send('DELETE', file), anyOf(200, 204));
      expect(writes, <String>[file, file]);
      // 鉴权通过、但写失败（删不存在的文件 → 404）：不回调。
      expect(await send('DELETE', file), 404);
      expect(writes, <String>[file, file]);
      client.close();
    });

    test('starts and stops without error', () async {
      await server.start();
      expect(server.isRunning, isTrue);
      expect(server.port, isNot(0));
      await server.stop();
      expect(server.isRunning, isFalse);
    });

    test('rejects unauthenticated requests', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.openUrl(
        'PROPFIND',
        Uri.parse('http://localhost:${server.port}/$kSyncRootFolderName/'),
      );
      request.headers.set('Depth', '0');
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 401);
      client.close();
    });

    test('rejects wrong token', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.openUrl(
        'PROPFIND',
        Uri.parse('http://localhost:${server.port}/$kSyncRootFolderName/'),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:wrongtoken'))}',
      );
      request.headers.set('Depth', '0');
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 401);
      client.close();
    });

    test('accepts authenticated PROPFIND on root', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.openUrl(
        'PROPFIND',
        Uri.parse('http://localhost:${server.port}/$kSyncRootFolderName/'),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      request.headers.set('Depth', '1');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, 207);
      expect(body, contains('TestBook'));
      client.close();
    });

    test('GET returns file contents', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.getUrl(
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/TestBook/progress_1234_0.5.json',
        ),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, 200);
      final json = jsonDecode(body) as Map<String, dynamic>;
      expect(json['exploredCharCount'], 500);
      client.close();
    });

    test('PUT creates new file', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.openUrl(
        'PUT',
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/TestBook/test.json',
        ),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      request.headers.set('Content-Type', 'application/json');
      request.add(utf8.encode('{"hello":"world"}'));
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 201);

      final file = File(
        '${tempDir.path}/sync-data/$kSyncRootFolderName/TestBook/test.json',
      );
      expect(file.existsSync(), isTrue);
      expect(jsonDecode(file.readAsStringSync()), {'hello': 'world'});
      client.close();
    });

    test('PUT 写到一半：目标仍是旧内容、PROPFIND 不列临时文件；写完原子替换', () async {
      // SRS 迁移按「新根上已有同名」判断新副本已在、随后删原件：host 的 PUT 不能让半截文件被看见。
      await server.start();
      final Directory book = Directory(
        '${tempDir.path}/sync-data/$kSyncRootFolderName/TestBook',
      );
      final File target = File('${book.path}/seg.bin')
        ..writeAsStringSync('old');
      final String auth = 'Basic ${base64Encode(utf8.encode('hibiki:$token'))}';
      final HttpClient client = HttpClient();
      final HttpClientRequest put = await client.openUrl(
        'PUT',
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/TestBook/seg.bin',
        ),
      );
      put.headers.set('Authorization', auth);
      put.contentLength = 6;
      put.add(utf8.encode('new'));
      await put.flush();
      bool tempSeen = false;
      for (int i = 0; i < 250 && !tempSeen; i++) {
        tempSeen = book.listSync().any(
          (FileSystemEntity e) => e.path.contains('.fushi-put-'),
        );
        if (!tempSeen) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      expect(tempSeen, isTrue, reason: '请求体在写同目录的临时文件');
      expect(target.readAsStringSync(), 'old');
      final HttpClientRequest find = await client.openUrl(
        'PROPFIND',
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/TestBook/',
        ),
      );
      find.headers.set('Authorization', auth);
      find.headers.set('Depth', '1');
      final HttpClientResponse listed = await find.close();
      final String xml = await listed.transform(utf8.decoder).join();
      expect(xml, contains('seg.bin'));
      expect(xml, isNot(contains('.fushi-put-')));
      put.add(utf8.encode('!!!'));
      final HttpClientResponse done = await put.close();
      await done.drain<void>();
      expect(done.statusCode, 204);
      expect(target.readAsStringSync(), 'new!!!');
      expect(
        book.listSync().where(
          (FileSystemEntity e) => e.path.contains('.fushi-put-'),
        ),
        isEmpty,
      );
      client.close();
    });

    test('DELETE removes file', () async {
      await server.start();
      final testFile = File(
        '${tempDir.path}/sync-data/$kSyncRootFolderName/TestBook/to_delete.json',
      );
      await testFile.writeAsString('{}');
      expect(testFile.existsSync(), isTrue);

      final client = HttpClient();
      final request = await client.openUrl(
        'DELETE',
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/TestBook/to_delete.json',
        ),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 204);
      expect(testFile.existsSync(), isFalse);
      client.close();
    });

    test('MKCOL creates directory', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.openUrl(
        'MKCOL',
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/NewBook/',
        ),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 201);
      expect(
        Directory(
          '${tempDir.path}/sync-data/$kSyncRootFolderName/NewBook',
        ).existsSync(),
        isTrue,
      );
      client.close();
    });

    test('rejects path traversal attempts', () async {
      await server.start();
      final client = HttpClient();
      for (final path in [
        '/../../../etc/passwd',
        '/$kSyncRootFolderName/../../etc/passwd',
        '/%2e%2e/%2e%2e/etc/passwd',
      ]) {
        final request = await client.getUrl(
          Uri.parse('http://localhost:${server.port}$path'),
        );
        request.headers.set(
          'Authorization',
          'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
        );
        final response = await request.close();
        await response.drain<void>();
        expect(
          response.statusCode,
          anyOf(403, 404),
          reason: 'Path $path should be rejected',
        );
      }
      client.close();
    });

    test('HEAD returns file metadata', () async {
      await server.start();
      final client = HttpClient();
      final request = await client.openUrl(
        'HEAD',
        Uri.parse(
          'http://localhost:${server.port}/$kSyncRootFolderName/TestBook/progress_1234_0.5.json',
        ),
      );
      request.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
      );
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 200);
      expect(response.headers.value('content-type'), 'application/json');
      client.close();
    });

    test(
      'remote dictionary lookup requires auth and returns popup payload',
      () async {
        final FushiSyncServer lookupServer = partialSyncServer(
          syncDataDir: tempDir.path,
          port: 0,
          token: token,
          allowLan: true,
          remoteLookupService: _FakeRemoteLookupService(),
        );
        await server.stop();
        server = lookupServer;
        await server.start();

        final client = HttpClient();
        final unauthenticated = await client.postUrl(
          Uri.parse('http://localhost:${server.port}/api/lookup/dictionary'),
        );
        unauthenticated.headers.contentType = ContentType.json;
        unauthenticated.add(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'term': '猫',
              'wildcards': false,
              'maximumTerms': 3,
            }),
          ),
        );
        final rejected = await unauthenticated.close();
        await rejected.drain<void>();
        expect(rejected.statusCode, 401);

        final request = await client.postUrl(
          Uri.parse('http://localhost:${server.port}/api/lookup/dictionary'),
        );
        request.headers
          ..set(
            'Authorization',
            'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
          )
          ..contentType = ContentType.json;
        request.add(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'term': '猫',
              'wildcards': true,
              'maximumTerms': 3,
            }),
          ),
        );
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;

        expect(response.statusCode, 200);
        expect(json['type'], 'dictionaryResult');
        expect(json['result'], isA<Map<String, dynamic>>());
        expect(json['popupJson'], contains('remote meaning'));
        client.close();
      },
    );

    test(
      'remote audio lookup returns a naked-player URL guarded by opaque id',
      () async {
        final FushiSyncServer lookupServer = partialSyncServer(
          syncDataDir: tempDir.path,
          port: 0,
          token: token,
          allowLan: true,
          remoteLookupService: _FakeRemoteLookupService(),
        );
        await server.stop();
        server = lookupServer;
        await server.start();

        final client = HttpClient();
        final unauthenticated = await client.postUrl(
          Uri.parse('http://localhost:${server.port}/api/lookup/audio'),
        );
        unauthenticated.headers.contentType = ContentType.json;
        unauthenticated.add(
          utf8.encode(
            jsonEncode(<String, dynamic>{'expression': '猫', 'reading': 'ねこ'}),
          ),
        );
        final rejected = await unauthenticated.close();
        await rejected.drain<void>();
        expect(rejected.statusCode, 401);

        final request = await client.postUrl(
          Uri.parse('http://localhost:${server.port}/api/lookup/audio'),
        );
        request.headers
          ..set(
            'Authorization',
            'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
          )
          ..contentType = ContentType.json;
        request.add(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'expression': '猫',
              'reading': 'ねこ',
              'path': '../../secret.mp3',
            }),
          ),
        );
        final response = await request.close();
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;

        expect(response.statusCode, 200);
        expect(json['type'], 'audioResult');
        expect(json['contentType'], 'audio/mpeg');
        final String url = json['url'] as String;
        expect(url, contains('/api/lookup/audio/file?id='));
        expect(url, isNot(contains('secret.mp3')));

        final invalidRequest = await client.getUrl(
          Uri.parse(
            'http://localhost:${server.port}/api/lookup/audio/file?id=missing',
          ),
        );
        final invalidResponse = await invalidRequest.close();
        await invalidResponse.drain<void>();
        // 不认得的 id：端点表的票据门回 403 `invalid_ticket`。
        expect(invalidResponse.statusCode, 403);

        final fileRequest = await client.getUrl(Uri.parse(url));
        final fileResponse = await fileRequest.close();
        final bytes = await fileResponse.fold<List<int>>(
          <int>[],
          (List<int> previous, List<int> element) => previous..addAll(element),
        );
        expect(fileResponse.statusCode, 200);
        expect(fileResponse.headers.value('content-type'), 'audio/mpeg');
        expect(bytes, <int>[1, 2, 3, 4]);
        client.close();
      },
    );

    test('remote audio file id expires before naked playback', () async {
      DateTime now = DateTime(2026, 1, 1, 12);
      final FushiSyncServer lookupServer = partialSyncServer(
        syncDataDir: tempDir.path,
        port: 0,
        token: token,
        allowLan: true,
        remoteLookupService: _FakeRemoteLookupService(),
        now: () => now,
      );
      await server.stop();
      server = lookupServer;
      await server.start();

      final client = HttpClient();
      final request = await client.postUrl(
        Uri.parse('http://localhost:${server.port}/api/lookup/audio'),
      );
      request.headers
        ..set(
          'Authorization',
          'Basic ${base64Encode(utf8.encode('hibiki:$token'))}',
        )
        ..contentType = ContentType.json;
      request.add(
        utf8.encode(
          jsonEncode(<String, dynamic>{'expression': '猫', 'reading': 'ねこ'}),
        ),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      final json = jsonDecode(body) as Map<String, dynamic>;
      final String url = json['url'] as String;

      now = now.add(const Duration(minutes: 5, seconds: 1));
      final fileRequest = await client.getUrl(Uri.parse(url));
      final fileResponse = await fileRequest.close();
      await fileResponse.drain<void>();

      expect(response.statusCode, 200);
      // 过期的 id 过不了票据门：403 `invalid_ticket`。
      expect(fileResponse.statusCode, 403);
      client.close();
    });
  });

  group('FushiSyncServer.generateToken', () {
    test('produces unique tokens', () {
      final tokens = List.generate(10, (_) => FushiSyncServer.generateToken());
      expect(tokens.toSet().length, 10);
    });
  });
}

class _FakeRemoteLookupService implements FushiRemoteLookupService {
  @override
  Future<LookupOutcome> lookup(LookupQuery query) async =>
      LookupOutcome.ofResult(
        await searchDictionary(
          term: query.rawTerm,
          wildcards: query.wildcards,
          maximumTerms: query.maxTerms,
        ),
      );

  Future<DictionarySearchResult?> searchDictionary({
    required String term,
    required bool wildcards,
    required int maximumTerms,
  }) async {
    final DictionarySearchResult result = DictionarySearchResult(
      searchTerm: term,
      entries: <DictionaryEntry>[
        DictionaryEntry(
          dictionaryName: 'remote',
          word: term,
          reading: 'ねこ',
          meaning: 'remote meaning',
        ),
      ],
    );
    return result;
  }

  @override
  Future<RemoteAudioLookup?> lookupAudio({
    required String expression,
    required String reading,
  }) async {
    return RemoteAudioLookup(
      bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      contentType: 'audio/mpeg',
    );
  }
}
