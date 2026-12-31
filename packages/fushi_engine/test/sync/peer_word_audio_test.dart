import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_service.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/public_word_audio_fetch.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import '../support/host_test_assembly.dart';

/// BUG-6809：对端制卡请求里的 `fields.audio` 不能让主机读本机文件、请求任意地址。
class _Mining
    implements FushiRemoteMiningService, FushiRemoteSourceNoteService {
  /// 最后一次交给落卡侧的单词音频引用。
  String? audio;

  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
    bool originalSentenceAudioMissed = false,
  }) async {
    audio = fields['audio'];
    return const RemoteMineResult(result: 'success');
  }

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) =>
      mineEntry(fields: payload.fields, sentence: payload.sentence);

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async {
    audio = (jsonDecode(payload.rawPayloadJson) as Map)['audio'] as String?;
    return const RemoteMineResult(result: 'success');
  }

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async =>
      AnkiSourceNote(
        sourceId: sourceId,
        note: const AnkiNoteHandle(collection: 'test', noteId: 1),
        fields: const <String, String>{},
      );

  @override
  Future<Map<String, String>> prepareForwardedSourceNote(
    ForwardedMinePayload payload, {
    required AnkiSourceNote original,
  }) async {
    await mineForwarded(payload);
    return const <String, String>{};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected ${invocation.memberName}');
}

class _GameStream implements FushiRemoteGameStreamService {
  Object? audio;

  @override
  Future<shelf.Response> handleRequest(
    shelf.Request request,
    String method,
    String reqPath, {
    String peerIdentity = '',
  }) async {
    audio =
        ((jsonDecode(await request.readAsString()) as Map)['fields']
            as Map)['audio'];
    return shelf.Response.ok('{}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected ${invocation.memberName}');
}

const String _sourceId = '00112233-4455-4677-8899-aabbccddeeff';

String _dataUri(String text) =>
    'data:audio/mpeg;base64,${base64Encode(utf8.encode(text))}';

void main() {
  late Directory tmp;
  late File secret;
  late HttpServer internal;
  late List<Uri> hits;
  late String internalUrl;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('peer_word_audio');
    secret = File(p.join(tmp.path, 'secret.txt'))..writeAsStringSync('secret');
    hits = <Uri>[];
    internal = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    internal.listen((HttpRequest r) {
      hits.add(r.uri);
      r.response
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..write('internal')
        ..close();
    });
    internalUrl = 'http://127.0.0.1:${internal.port}';
  });

  tearDown(() async {
    await internal.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  /// 三个入口各发一次，返回（入口名 → 落卡侧收到的引用, 回包）。
  Future<Map<String, (String?, Map<String, dynamic>)>> send(
    String audio, {
    RemoteMineWordAudioResolver? wordAudio,
    PeerWordAudioFetcher fetch = fetchPublicWordAudio,
  }) async {
    final Map<String, dynamic> fields = <String, dynamic>{
      'expression': '猫',
      'reading': 'ねこ',
      'audio': audio,
    };
    final Map<String, dynamic> forwarded = ForwardedMinePayload(
      rawPayloadJson: jsonEncode(fields),
      sentence: '猫がいる。',

      sourceLink: CardSourceLink(
        kind: CardSourceKind.book,
        uid: 'book',
        sourceId: _sourceId,
        chapterIndex: 0,
        charOffset: 0,
      ),
    ).toJson();
    final _Mining mine = _Mining();
    final _Mining forward = _Mining();
    final _Mining prepare = _Mining();
    return <String, (String?, Map<String, dynamic>)>{
      'mine': (await () async {
        final Map<String, dynamic> r = await buildRemoteMineResponse(
          <String, dynamic>{'fields': fields, 'sentence': ''},
          mining: mine,
          wordAudio: wordAudio,
          fetchAudio: fetch,
        );
        return (mine.audio, r);
      }()),
      'forward': (await () async {
        final Map<String, dynamic> r = await buildForwardedMineResponse(
          forwarded,
          mining: forward,
          wordAudio: wordAudio,
          fetchAudio: fetch,
        );
        return (forward.audio, r);
      }()),
      'source/prepare': (await () async {
        final Map<String, dynamic> r = await buildSourceNoteResponse(
          '/api/anki/source/prepare',
          forwarded,
          mining: prepare,
          wordAudio: wordAudio,
          fetchAudio: fetch,
        );
        return (prepare.audio, r);
      }()),
    };
  }

  test('本机路径与内网地址到不了落卡侧，内网服务一个请求都收不到，回包说明缺音频', () async {
    for (final String ref in <String>[
      secret.path,
      secret.uri.toString(),
      // 表单编码还原之后才露出来的路径 / 地址。
      Uri.encodeComponent(secret.path),
      Uri.encodeComponent('$internalUrl/x.mp3'),
      '$internalUrl/x.mp3',
      '${internalUrl.toUpperCase()}/x.mp3',
      '$internalUrl/api/lookup/audio/file?id=gone',
      'http://localhost:${internal.port}/x.mp3',
      'http:///x.mp3',
    ]) {
      for (final MapEntry<String, (String?, Map<String, dynamic>)> e
          in (await send(ref)).entries) {
        expect(e.value.$1, '', reason: '${e.key}: $ref');
        if (e.key != 'source/prepare') {
          expect(e.value.$2['result'], 'success');
          expect(
            e.value.$2['message'],
            startsWith('Word audio unavailable'),
            reason: '${e.key}: $ref',
          );
        }
      }
    }
    expect(hits, isEmpty);
  });

  test('用不了的引用退到本机自己的音频源，按词条查', () async {
    final List<WordAudioRequest> asked = <WordAudioRequest>[];
    final Map<String, (String?, Map<String, dynamic>)> out = await send(
      '$internalUrl/x.mp3',
      wordAudio: (String token, WordAudioRequest request) async {
        expect(token, isEmpty);
        asked.add(request);
        return _dataUri('own');
      },
    );
    for (final (String?, Map<String, dynamic>) r in out.values) {
      expect(r.$1, _dataUri('own'));
      expect(r.$2.containsKey('message'), isFalse);
    }
    expect(asked, hasLength(3));
    expect(asked.first.expression, '猫');
    expect(asked.first.reading, 'ねこ');
    expect(hits, isEmpty);
  });

  test('data:、本机 token、公网 http 三种正常引用都落得了卡', () async {
    for (final (String?, Map<String, dynamic>) r in (await send(
      _dataUri('inline'),
    )).values) {
      expect(r.$1, _dataUri('inline'));
    }
    for (final (String?, Map<String, dynamic>) r in (await send(
      'http://192.168.1.5:38765/api/lookup/audio/file?id=tok',
      wordAudio: (String token, WordAudioRequest _) async =>
          _dataUri('token $token'),
    )).values) {
      expect(r.$1, _dataUri('token tok'));
    }
    final List<Uri> fetched = <Uri>[];
    for (final (String?, Map<String, dynamic>) r in (await send(
      'https://audio.example/cat.mp3',
      fetch: (Uri url) async {
        fetched.add(url);
        return RemoteAudioLookup(
          bytes: utf8.encode('public'),
          contentType: 'audio/mpeg',
        );
      },
    )).values) {
      expect(r.$1, _dataUri('public'));
      expect(r.$2.containsKey('message'), isFalse);
    }
    expect(fetched, hasLength(3));
  });

  test('随附了单词音频字节的转发载荷：不下载、不查，字节照样随卡走', () async {
    Never unexpected() => fail('不该去取音频');
    final Map<String, dynamic> body = ForwardedMinePayload(
      rawPayloadJson: jsonEncode(<String, String>{'audio': '/phone/a.mp3'}),
      sentence: '',
      wordAudioBytes: utf8.encode('bundled'),
      wordAudioExt: 'mp3',
    ).toJson();
    ForwardedMinePayload? got;
    await buildForwardedMineResponse(
      body,
      mining: _CapturingMining((ForwardedMinePayload v) => got = v),
      wordAudio: (String _, WordAudioRequest __) async => unexpected(),
      fetchAudio: (Uri _) async => unexpected(),
    );
    expect(utf8.decode(got!.wordAudioBytes!), 'bundled');
  });

  group('fetchPublicWordAudio', () {
    /// 只会把 CONNECT 接到 [origin] 的假代理：让「公网 IP」落到本机的假源站上。
    Future<int> tunnelTo(HttpServer origin) async {
      final ServerSocket proxy = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(proxy.close);
      proxy.listen((Socket client) {
        // 客户端超限会直接断开，写到一半的管道错误不算测试失败。
        client.done.ignore();
        Socket? upstream;
        client.listen((Uint8List chunk) async {
          if (upstream != null) {
            upstream!.add(chunk);
            return;
          }
          upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            origin.port,
          );
          upstream!.done.ignore();
          upstream!.listen(
            client.add,
            onDone: client.destroy,
            onError: (Object _) => client.destroy(),
          );
          client.add(ascii.encode('HTTP/1.1 200 OK\r\n\r\n'));
        }, onError: (Object _) => upstream?.destroy());
      });
      return proxy.port;
    }

    late HttpServer origin;
    late int proxyPort;
    late void Function(HttpResponse) reply;

    setUp(() async {
      origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((HttpRequest r) => reply(r.response));
      proxyPort = await tunnelTo(origin);
    });
    tearDown(() => origin.close(force: true));

    Future<RemoteAudioLookup> fetch() => fetchPublicWordAudio(
      Uri.parse('http://93.184.216.34/cat.ogg'),
      proxyDirective: (Uri _) => 'PROXY 127.0.0.1:$proxyPort',
    );

    test('公网地址取得到', () async {
      reply = (HttpResponse r) => r
        ..headers.contentType = ContentType('application', 'octet-stream')
        ..write('ogg bytes')
        ..close();
      final RemoteAudioLookup got = await fetch();
      expect(utf8.decode(got.bytes), 'ogg bytes');
      expect(got.contentType, 'audio/ogg');
    });

    test('重定向到内网：拒绝，内网服务收不到请求', () async {
      reply = (HttpResponse r) => r
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, '$internalUrl/secret')
        ..close();
      await expectLater(fetch(), throwsA(isA<SocketException>()));
      expect(hits, isEmpty);
    });

    test('非 200、超过大小上限都报错', () async {
      reply = (HttpResponse r) => r
        ..statusCode = HttpStatus.notFound
        ..close();
      await expectLater(fetch(), throwsA(isA<HttpException>()));
      reply = (HttpResponse r) async {
        final Uint8List chunk = Uint8List(1024 * 1024);
        try {
          for (int i = 0; i <= kPublicWordAudioMaxBytes ~/ chunk.length; i++) {
            r.add(chunk);
            await r.flush();
          }
          await r.close();
        } on Exception {
          // 客户端超限就断开。
        }
      };
      await expectLater(fetch(), throwsException);
    });
  });

  test('游戏串流制卡走同一道关', () async {
    final InterconnectHostTls tls = await InterconnectHostTls.load(
      dataDir: tmp.path,
    );
    final _GameStream game = _GameStream();
    final FushiSyncServer server = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: 'shared',
      securityContext: tls.securityContext,
      hostFingerprint: tls.fingerprintSha256,
      gameStreamService: game,
      pairedPeerCredentialsProvider: () async => <String, String>{
        'phone': 'peer-token',
      },
    );
    await server.start();
    addTearDown(server.stop);
    final HttpClient client = HttpClient()
      ..badCertificateCallback = (X509Certificate _, String __, int ___) =>
          true;
    addTearDown(() => client.close(force: true));
    for (final String ref in <String>['$internalUrl/x.mp3', secret.path]) {
      final HttpClientRequest request = await client.postUrl(
        Uri.parse('https://127.0.0.1:${server.port}/api/game-stream/mine'),
      );
      request.headers
        ..set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('hibiki:peer-token'))}',
        )
        ..contentType = ContentType.json;
      request.write(
        jsonEncode(<String, Object?>{
          'fields': <String, String>{'expression': '猫', 'audio': ref},
        }),
      );
      final HttpClientResponse response = await request.close();
      expect(response.statusCode, 200);
      await response.drain<void>();
      expect(game.audio, '', reason: ref);
    }
    expect(hits, isEmpty);
  });
}

class _CapturingMining implements FushiRemoteMiningService {
  _CapturingMining(this.onForwarded);

  final void Function(ForwardedMinePayload payload) onForwarded;

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async {
    onForwarded(payload);
    return const RemoteMineResult(result: 'success');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('unexpected ${invocation.memberName}');
}
