import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_engine/dictionary/word_audio_resolver.dart';
import 'package:fushi_engine/models/audio_source_config.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart';
import 'package:fushi_engine/sync/public_word_audio_fetch.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/server_database_host_context.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/word_audio_host.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

/// 服务端给单词发音（拍板 k4qVa1M4J4）：本地音频库 + 在线来源，同一份优先级；在线请求只连
/// 公网、限流、短时缓存；设置接口读写与 app 同一份配置。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late ServerPaths paths;
  late ServerPrefs prefs;
  late LocalAudioLibraryStore store;

  const WordAudioRequest neko = WordAudioRequest(
    expression: '猫',
    reading: 'ねこ',
  );
  final Uint8List mp3 = Uint8List.fromList(<int>[0x49, 0x44, 0x33, 1, 2, 3]);

  setUp(() async {
    WordAudioSourceResolver.debugResetRemoteFailureCooldown();
    tmp = await Directory.systemTemp.createTemp('fushi_server_word_audio_');
    paths = ServerPaths(p.join(tmp.path, 'data'));
    await paths.ensureLayout();
    // 与生产同一套装配：服务端的偏好登记表 + 根目录，路径类偏好才会存成逻辑路径。
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: serverDatabaseHostContext(paths),
    );
    rootRegistry.registerRoots(serverStorageRoots(paths));
    prefs = await ServerPrefs.open(db);
    store = LocalAudioLibraryStore(
      db: db,
      prefs: prefs,
      databaseDirectory: paths.localAudioLibraries,
    );
  });

  tearDown(() async {
    WordAudioSourceResolver.debugResetRemoteFailureCooldown();
    await db.close();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  /// 登记一份真的本地音频库：[rows] = (词, 读音, 子来源, 字节)。
  Future<String> addLibrary(
    int number,
    String name,
    List<(String, String?, String, List<int>)> rows, {
    bool enabled = true,
  }) async {
    final String path = p.join(
      paths.localAudioLibraries.path,
      'local_audio_$number.db',
    );
    await Directory(p.dirname(path)).create(recursive: true);
    final FushiDatabase mk = FushiDatabase.forTesting(
      NativeDatabase(
        File(path),
        setup: (raw) {
          raw.execute(
            'CREATE TABLE IF NOT EXISTS entries (expression TEXT, '
            'reading TEXT, file TEXT, source TEXT)',
          );
          raw.execute(
            'CREATE TABLE IF NOT EXISTS android (file TEXT, source TEXT, '
            'data BLOB)',
          );
          for (int i = 0; i < rows.length; i++) {
            final (String word, String? reading, String source, List<int> d) =
                rows[i];
            raw.execute('INSERT INTO entries VALUES (?, ?, ?, ?)', <Object?>[
              word,
              reading,
              '$i.mp3',
              source,
            ]);
            raw.execute('INSERT INTO android VALUES (?, ?, ?)', <Object?>[
              '$i.mp3',
              source,
              Uint8List.fromList(d),
            ]);
          }
        },
      ),
    );
    await mk.customSelect('SELECT 1').get();
    await mk.close();
    await prefs.setPref(
      LocalAudioLibraryStore.entriesPrefKey,
      jsonEncode(<Object?>[
        for (final LocalAudioDbEntry e in store.entries) e.toJson(),
        LocalAudioDbEntry(
          path: path,
          displayName: name,
          enabled: enabled,
        ).toJson(),
      ]),
    );
    return path;
  }

  Future<void> saveSources(List<AudioSourceConfig> sources) =>
      prefs.setPref(LocalAudioReferenceKeys.sources, <Map<String, dynamic>>[
        for (final AudioSourceConfig s in sources) s.toJson(),
      ]);

  ServerWordAudio build(
    Future<PublicWordAudioResponse> Function(Uri url) fetch, {
    WordAudioOutboundLimiter? limiter,
    DateTime Function() now = DateTime.now,
  }) => ServerWordAudio(
    prefs: prefs,
    libraries: () => store.entries,
    fetch: fetch,
    limiter: limiter,
    now: now,
  );

  Future<PublicWordAudioResponse> refuse(Uri url) =>
      throw StateError('unexpected request to $url');

  PublicWordAudioResponse ok(List<int> bytes, String type) => (
    statusCode: 200,
    bytes: Uint8List.fromList(bytes),
    contentType: ContentType.parse(type),
  );

  PublicWordAudioResponse listOf(List<Map<String, String>> sources) => ok(
    utf8.encode(
      jsonEncode(<String, Object?>{
        'type': 'audioSourceList',
        'audioSources': sources,
      }),
    ),
    'application/json',
  );

  group('本地音频库', () {
    test('按读音取到字节；没有的词是 null；关掉的库不用', () async {
      await addLibrary(1, 'NHK', <(String, String?, String, List<int>)>[
        ('猫', 'ねこ', 'nhk16', <int>[1, 2, 3]),
      ]);
      await addLibrary(2, 'Off', <(String, String?, String, List<int>)>[
        ('犬', 'いぬ', 'nhk16', <int>[9]),
      ], enabled: false);
      final ServerWordAudio audio = build(refuse);
      final RemoteAudioLookup? hit = await audio.lookup(neko);
      expect(hit?.bytes, <int>[1, 2, 3]);
      expect(hit?.contentType, 'audio/mpeg');
      expect(
        await audio.lookup(
          const WordAudioRequest(expression: '犬', reading: 'いぬ'),
        ),
        isNull,
      );
      expect(audio.enabledEntries, <String>['localAudio:NHK']);
    });

    test('菜单列出全部子来源；按选中的那条身份重新取到同一段', () async {
      await addLibrary(1, 'NHK', <(String, String?, String, List<int>)>[
        ('猫', 'ねこ', 'nhk16', <int>[1]),
        ('猫', null, 'forvo', <int>[2]),
      ]);
      final ServerWordAudio audio = build(refuse);
      final List<RemoteAudioChoice> choices = await audio.list(neko);
      expect(choices.map((RemoteAudioChoice c) => c.name).toSet(), <String>{
        'NHK',
      });
      expect(choices.map((RemoteAudioChoice c) => c.variant), <String>[
        'nhk16',
        'forvo',
      ]);
      final RemoteAudioLookup? again = await audio.lookup(
        neko.withChoice(choices[1].choice),
      );
      expect(again?.bytes, <int>[2]);
    });

    test('库文件坏了只跳过它，继续下一个来源', () async {
      final String path = await addLibrary(
        1,
        'Broken',
        <(String, String?, String, List<int>)>[
          ('猫', 'ねこ', 'nhk16', <int>[1]),
        ],
      );
      File(path).writeAsBytesSync(List<int>.filled(4096, 7));
      await addLibrary(2, 'Good', <(String, String?, String, List<int>)>[
        ('猫', 'ねこ', 'nhk16', <int>[5]),
      ]);
      expect((await build(refuse).lookup(neko))?.bytes, <int>[5]);
    });
  });

  group('在线来源', () {
    test('没存过来源时一条在线请求都不发', () async {
      final ServerWordAudio audio = build(refuse);
      expect(await audio.lookup(neko), isNull);
      expect(audio.enabledEntries, isEmpty);
    });

    test('地址直接回音频：代入词与读音，字节原样给', () async {
      await saveSources(<AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(
          url: 'https://a.example/tts?t={term}&r={reading}',
        ),
      ]);
      final List<Uri> seen = <Uri>[];
      final ServerWordAudio audio = build((Uri url) async {
        seen.add(url);
        return ok(mp3, 'audio/mpeg');
      });
      final RemoteAudioLookup? hit = await audio.lookup(neko);
      expect(hit?.bytes, mp3);
      expect(hit?.contentType, 'audio/mpeg');
      expect(seen.single.queryParameters, <String, String>{
        't': '猫',
        'r': 'ねこ',
      });
    });

    test('列表来源：取首条；菜单给全部；404 当没有、落到下一个来源', () async {
      await saveSources(<AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(url: 'https://none.example/{term}'),
        AudioSourceConfig.remoteAudio(
          url: 'https://list.example/{term}',
          label: 'My list',
        ),
      ]);
      final ServerWordAudio audio = build((Uri url) async {
        switch (url.host) {
          case 'none.example':
            return (statusCode: 404, bytes: Uint8List(0), contentType: null);
          case 'list.example':
            return listOf(<Map<String, String>>[
              <String, String>{'name': 'A', 'url': 'https://cdn.example/a.mp3'},
              <String, String>{'name': 'B', 'url': 'https://cdn.example/b.ogg'},
              // 不是 http(s) 的一律不认。
              <String, String>{'name': 'X', 'url': 'file:///etc/passwd'},
              <String, String>{'name': 'Y', 'url': '/etc/passwd'},
            ]);
          default:
            return url.path == '/a.mp3'
                ? ok(<int>[1], 'audio/mpeg')
                : ok(<int>[2], 'application/octet-stream');
        }
      });
      expect((await audio.lookup(neko))?.bytes, <int>[1]);
      final List<RemoteAudioChoice> choices = await audio.list(neko);
      expect(choices.map((RemoteAudioChoice c) => c.variant), <String>[
        'A',
        'B',
      ]);
      expect(choices.first.name, 'My list');
      expect(choices.last.audio.contentType, 'audio/ogg');
      expect(choices.last.choice?.sourceIndex, 1);
    });

    test('先后顺序就是优先级：在线来源排在本地库前面时先用它', () async {
      final String path = await addLibrary(
        1,
        'NHK',
        <(String, String?, String, List<int>)>[
          ('猫', 'ねこ', 'nhk16', <int>[1]),
        ],
      );
      final AudioSourceConfig online = AudioSourceConfig.remoteAudio(
        url: 'https://a.example/{term}',
      );
      final AudioSourceConfig local = AudioSourceConfig.localAudio(
        label: 'NHK',
        path: path,
        enabled: true,
      );
      final ServerWordAudio audio = build(
        (Uri _) async => ok(mp3, 'audio/mpeg'),
      );
      await saveSources(<AudioSourceConfig>[online, local]);
      expect((await audio.lookup(neko))?.bytes, mp3);
      await saveSources(<AudioSourceConfig>[local, online]);
      expect((await audio.lookup(neko))?.bytes, <int>[1]);
    });
  });

  group('只连公网', () {
    late HttpServer inside;
    late int hits;

    setUp(() async {
      hits = 0;
      inside = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      inside.listen((HttpRequest r) async {
        hits++;
        r.response.add(mp3);
        await r.response.close();
      });
    });

    tearDown(() => inside.close(force: true));

    test('来源指向本机 / 局域网：当关着，一条请求都不发', () async {
      await saveSources(<AudioSourceConfig>[
        for (final String host in <String>[
          '127.0.0.1:${inside.port}',
          'localhost:${inside.port}',
          '192.168.1.2',
          '10.0.0.1',
          '169.254.169.254',
          '[::1]:${inside.port}',
        ])
          AudioSourceConfig.remoteAudio(url: 'http://$host/{term}'),
      ]);
      final ServerWordAudio audio = build(fetchPublicWordAudioResponse);
      expect(await audio.lookup(neko), isNull);
      expect(await audio.list(neko), isEmpty);
      expect(audio.enabledEntries, isEmpty);
      expect(hits, 0);
    });

    test('公网来源的列表里塞了内网音频地址：不连，回没有发音', () async {
      await saveSources(<AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(url: 'https://evil.example/{term}'),
      ]);
      final ServerWordAudio audio = build(
        (Uri url) async => url.host == 'evil.example'
            ? listOf(<Map<String, String>>[
                <String, String>{
                  'name': 'x',
                  'url': 'http://127.0.0.1:${inside.port}/secret.mp3',
                },
              ])
            : fetchPublicWordAudioResponse(url),
      );
      expect(await audio.lookup(neko), isNull);
      expect(await audio.list(neko), isEmpty);
      expect(hits, 0);
    });
  });

  group('限流与缓存', () {
    test('同一个词短时间内只打一次站点；过期后重新取；同时问的并成一次', () async {
      await saveSources(<AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(url: 'https://a.example/{term}'),
      ]);
      DateTime now = DateTime(2026);
      int requests = 0;
      final ServerWordAudio audio = build((Uri _) async {
        requests++;
        return ok(mp3, 'audio/mpeg');
      }, now: () => now);
      await Future.wait(<Future<Object?>>[
        audio.lookup(neko),
        audio.lookup(neko),
      ]);
      await audio.lookup(neko);
      expect(requests, 1);
      now = now.add(kServerWordAudioCacheTtl);
      await audio.lookup(neko);
      expect(requests, 2);
    });

    test('站点出错的回答不缓存成「没有发音」', () async {
      await saveSources(<AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(url: 'https://a.example/{term}'),
      ]);
      int status = 503;
      final ServerWordAudio audio = build(
        (Uri _) async => status == 200
            ? ok(mp3, 'audio/mpeg')
            : (statusCode: status, bytes: Uint8List(0), contentType: null),
      );
      expect(await audio.lookup(neko), isNull);
      status = 200;
      expect((await audio.lookup(neko))?.bytes, mp3);
    });

    test('每个站点按窗口计数，超了直接拒；别的站点不受影响；过了窗口恢复', () async {
      DateTime now = DateTime(2026);
      final WordAudioOutboundLimiter limiter = WordAudioOutboundLimiter(
        maxPerHost: 2,
        now: () => now,
      );
      Future<int> one() async => 1;
      await limiter.run('a', one);
      await limiter.run('a', one);
      await expectLater(
        limiter.run('a', one),
        throwsA(isA<WordAudioRateLimitedException>()),
      );
      expect(await limiter.run('b', one), 1);
      now = now.add(const Duration(minutes: 1));
      expect(await limiter.run('a', one), 1);
    });

    test('同时在跑的不超过上限，多的排队、都会跑完', () async {
      final WordAudioOutboundLimiter limiter = WordAudioOutboundLimiter(
        maxConcurrent: 2,
      );
      int running = 0;
      int peak = 0;
      final List<Completer<void>> gates = <Completer<void>>[];
      final Future<List<void>> all = Future.wait(<Future<void>>[
        for (int i = 0; i < 5; i++)
          limiter.run('h$i', () async {
            running++;
            if (running > peak) peak = running;
            final Completer<void> gate = Completer<void>();
            gates.add(gate);
            await gate.future;
            running--;
          }),
      ]);
      for (int i = 0; i < 5; i++) {
        while (gates.length <= i) {
          await Future<void>.delayed(Duration.zero);
        }
        gates[i].complete();
      }
      await all;
      expect(peak, 2);
    });
  });

  group('整个主机', () {
    late HeadlessHost host;
    late AdminApi api;

    setUp(() async {
      await addLibrary(1, 'NHK', <(String, String?, String, List<int>)>[
        ('猫', 'ねこ', 'nhk16', <int>[1, 2, 3]),
      ]);
      final ServerConfig config = ServerConfig.defaults(
        dataDir: paths.dataDir,
      ).copyWith(port: 0, bind: '127.0.0.1', tls: false, adminToken: 'tok');
      final File configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
      await config.save(configFile);
      final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
      host = HeadlessHost(
        srsRwkvHttpClient: noNetworkHttpClient,
        config: config,
        paths: paths,
        db: db,
        prefs: prefs,
        identity: identity,
      );
      api = AdminApi(
        AdminContext(
          config: config,
          configFile: configFile,
          paths: paths,
          log: ServerLog(file: File(p.join(tmp.path, 'server.log'))),
          db: db,
          identity: identity,
          host: host,
          startedAt: DateTime.now(),
        ),
      );
    });

    Future<(int, Map<String, dynamic>)> admin(
      String method, [
      Object? body,
    ]) async {
      final shelf.Response r = await api.handle(
        shelf.Request(
          method,
          Uri.parse('http://localhost/api/admin/word-audio'),
          body: body == null ? null : jsonEncode(body),
        ),
      );
      return (
        r.statusCode,
        Map<String, dynamic>.from(jsonDecode(await r.readAsString()) as Map),
      );
    }

    test('互联：查词响应带来源，♪ 与菜单拿到能取的音频地址', () async {
      await host.start();
      final HttpClient client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await host.stop();
      });
      Future<Map<String, dynamic>> post(String path, Object body) async {
        final HttpClientRequest req = await client.postUrl(
          Uri.parse('http://127.0.0.1:${host.port}$path'),
        );
        req.headers
          ..set(
            'Authorization',
            'Basic ${base64Encode(utf8.encode('hibiki:${host.identity.hostToken}'))}',
          )
          ..contentType = ContentType.json;
        req.write(jsonEncode(body));
        final HttpClientResponse res = await req.close();
        expect(res.statusCode, 200, reason: path);
        return Map<String, dynamic>.from(
          jsonDecode(await utf8.decodeStream(res)) as Map,
        );
      }

      final Map<String, dynamic> looked = await post(
        '/api/lookup/dictionary',
        <String, Object?>{'term': '猫'},
      );
      expect(looked['audioSources'], <String>['localAudio:NHK']);

      final Map<String, dynamic> audio = await post(
        '/api/lookup/audio',
        neko.toJson(),
      );
      final HttpClientResponse file = await (await client.getUrl(
        Uri.parse(audio['url'] as String),
      )).close();
      expect(await file.expand((List<int> b) => b).toList(), <int>[1, 2, 3]);

      final Map<String, dynamic> list = await post(
        '/api/lookup/audio/list',
        neko.toJson(),
      );
      expect(
        (list['audioSources'] as List).single,
        containsPair('name', 'NHK'),
      );
    });

    test('设置：保存顺序、名字与开关，下一次查词立即按新的来', () async {
      final (int status, Map<String, dynamic> before) = await admin('GET');
      expect(status, 200);
      final Map<String, dynamic> local = Map<String, dynamic>.from(
        (before['sources'] as List).single as Map,
      );
      expect(local, <String, Object?>{
        'id': 'local:local_audio_1.db',
        'kind': 'local',
        'name': 'NHK',
        'enabled': true,
        'usable': true,
      });

      final (int saved, Map<String, dynamic> after) = await admin(
        'PUT',
        <String, Object?>{
          'sources': <Object?>[
            <String, Object?>{
              'kind': 'online',
              'name': ' Mine ',
              'url': 'https://a.example/{term}',
              'enabled': false,
            },
            <String, Object?>{
              'kind': 'local',
              'id': local['id'],
              'enabled': false,
            },
          ],
        },
      );
      expect(saved, 200, reason: '$after');
      expect(
        (after['sources'] as List).map((Object? s) {
          final Map<String, dynamic> m = Map<String, dynamic>.from(s! as Map);
          return '${m['kind']}/${m['name']}/${m['enabled']}';
        }),
        <String>['online/Mine/false', 'local/NHK/false'],
      );
      expect(host.localAudio.entries.single.enabled, isFalse);
      expect(await host.wordAudio.lookup(neko), isNull);
      expect(host.wordAudio.enabledEntries, isEmpty);

      // 没列出来的本地库不会丢。
      final (int emptied, Map<String, dynamic> rest) = await admin(
        'PUT',
        <String, Object?>{'sources': <Object?>[]},
      );
      expect(emptied, 200);
      expect((rest['sources'] as List).single, containsPair('name', 'NHK'));
    });

    test('app 写的互联源服务端不用，但保存时原样留着', () async {
      await saveSources(<AudioSourceConfig>[
        AudioSourceConfig.fushiRemote(enabled: true),
      ]);
      expect((await admin('GET')).$2['sources'], hasLength(1));
      await admin('PUT', <String, Object?>{'sources': <Object?>[]});
      expect(
        host.wordAudio.savedSources.first,
        AudioSourceConfig.fushiRemote(enabled: true),
      );
    });

    test('库文件路径在库里存成逻辑路径，不写死数据目录', () async {
      await admin('PUT', <String, Object?>{
        'sources': <Object?>[
          <String, Object?>{'kind': 'local', 'id': 'local:local_audio_1.db'},
        ],
      });
      final List<PreferenceRow> rows = await db.localAudioReferenceRows();
      final String raw = rows
          .firstWhere(
            (PreferenceRow r) => r.key == LocalAudioReferenceKeys.sources,
          )
          .value;
      expect(raw, contains('local_audio_1.db'));
      expect(raw, isNot(contains(tmp.path)));
    });

    test('非法的一项让整份都不保存', () async {
      for (final Object? bad in <Object?>[
        <String, Object?>{'kind': 'online', 'url': 'https://a.example/x'},
        <String, Object?>{'kind': 'online', 'url': 'http://127.0.0.1/{term}'},
        <String, Object?>{'kind': 'online', 'url': 'http://nas.local/{term}'},
        <String, Object?>{'kind': 'online', 'url': 'ftp://a.example/{term}'},
        <String, Object?>{'kind': 'local', 'id': 'local:nope.db'},
        <String, Object?>{'kind': 'what'},
        <String, Object?>{
          'kind': 'online',
          'url': 'https://b.example/{term}',
          'enabled': 'yes',
        },
        'x',
      ]) {
        final (int status, Map<String, dynamic> _) = await admin(
          'PUT',
          <String, Object?>{
            'sources': <Object?>[
              <String, Object?>{
                'kind': 'online',
                'url': 'https://ok.example/{term}',
              },
              bad,
            ],
          },
        );
        expect(status, 400, reason: '$bad');
        expect(host.wordAudio.savedSources, isEmpty, reason: '$bad');
      }
    });
  });
}
