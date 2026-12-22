import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:shelf/shelf.dart' as shelf;

import 'fushi_sync_server_source_corpus.dart';

/// [FushiSyncServer] 与 [FushiApiServer] 共用的查词/制卡 handler 壳与音频 token
/// 存储。抽出前两边各一份，且只有互联侧修了 BUG-908(a) 的上限——合成一份后扩展侧
/// 也有了上限（本文件把这条行为钉死）。两台服务器各自的 HTTP 级用例
/// （`fushi_sync_server_*_test` / `fushi_api_server_*_test`）继续覆盖分发与鉴权。
void main() {
  group('RemoteAudioTokenStore', () {
    late DateTime clock;
    late RemoteAudioTokenStore store;
    final Uint8List mp3 = Uint8List.fromList(utf8.encode('MP3'));

    setUp(() {
      clock = DateTime(2026, 9, 6, 12);
      store = RemoteAudioTokenStore(now: () => clock);
    });

    test('mint 后可 take；id 不可猜（24 字节 base64url）且每次不同', () {
      final String a = store.mint(mp3, 'audio/mpeg');
      final String b = store.mint(mp3, 'audio/mpeg');
      expect(a, isNot(b));
      expect(a.length, 24);
      expect(store.take(a)?.contentType, 'audio/mpeg');
      expect(store.take(null), isNull);
      expect(store.take('nope'), isNull);
    });

    test('TTL：5 分钟无访问被 prune；命中即续期（TODO-766）', () {
      final String id = store.mint(mp3, 'audio/mpeg');

      clock = clock.add(const Duration(minutes: 4));
      expect(store.take(id), isNotNull, reason: '4 分钟内命中 → 续期');

      clock = clock.add(const Duration(minutes: 4));
      expect(store.take(id), isNotNull, reason: '距上次命中 4 分钟 → 仍在窗口内（续期生效）');

      clock = clock.add(const Duration(minutes: 5, seconds: 1));
      expect(store.take(id), isNull, reason: '5 分钟无访问 → 过期');
      expect(store.count, 0);
    });

    test('上限（BUG-908(a)）：时钟不动狂签发时按最旧逐出，总数 <= maxTokens', () {
      final RemoteAudioTokenStore capped = RemoteAudioTokenStore(
        now: () => clock,
        maxTokens: 4,
      );
      final List<String> ids = <String>[];
      for (int i = 0; i < 10; i++) {
        clock = clock.add(const Duration(seconds: 1));
        ids.add(capped.mint(mp3, 'audio/mpeg'));
      }
      expect(capped.count, lessThanOrEqualTo(4));
      expect(capped.take(ids.first), isNull, reason: '最旧的被逐出');
      expect(capped.take(ids.last), isNotNull, reason: '最新的还在');
    });

    test('默认上限 128、TTL 5 分钟——与互联侧 BUG-908(a) 修复值一致', () {
      final RemoteAudioTokenStore defaults = RemoteAudioTokenStore();
      expect(defaults.maxTokens, 128);
      expect(defaults.ttl, const Duration(minutes: 5));
    });
  });

  group('RemoteLookupRoutes', () {
    final Uint8List mp3 = Uint8List.fromList(utf8.encode('MP3'));

    shelf.Request post(String path, Object? body) => shelf.Request(
      'POST',
      Uri.parse('http://127.0.0.1:1$path'),
      body: body is String ? body : jsonEncode(body),
    );

    test('audio：查到即签发 token，URL 指向免鉴权取字节端点；取字节带长度头', () async {
      final RemoteLookupRoutes routes = RemoteLookupRoutes(
        audioTokens: RemoteAudioTokenStore(),
      );

      final shelf.Response res = await routes.audioLookup(
        post('/api/lookup/audio', {'expression': '猫', 'reading': 'ねこ'}),
        _StubLookup(mp3),
      );
      expect(res.statusCode, 200);
      expect(res.headers['content-type'], 'application/json; charset=utf-8');
      final Map<String, dynamic> json =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(json['type'], 'audioResult');
      expect(json['contentType'], 'audio/mpeg');
      final Uri url = Uri.parse(json['url'] as String);
      expect(url.path, '/api/lookup/audio/file');
      expect(url.queryParameters['id'], isNotEmpty);

      final shelf.Response file = routes.serveAudioFile(
        (await routes.admitAudioFile(shelf.Request('GET', url)))!,
        headOnly: false,
      );
      expect(file.statusCode, 200);
      expect(file.headers['content-type'], 'audio/mpeg');
      expect(file.headers['content-length'], '3');
      expect(await file.readAsString(), 'MP3');

      final shelf.Response head = routes.serveAudioFile(
        (await routes.admitAudioFile(shelf.Request('HEAD', url)))!,
        headOnly: true,
      );
      expect(head.statusCode, 200);
      expect(head.headers['content-length'], '3');
    });

    // 反馈 JIzK04ifXB：扩展里选过的发音，令牌过期（批量队列）后仍要落成同一条。
    test('选过的发音：列表带身份，身份随取字节 URL 走，过期后按它找回', () async {
      DateTime clock = DateTime(2026, 12, 22);
      final _ChoiceLookup service = _ChoiceLookup();
      final RemoteLookupRoutes routes = RemoteLookupRoutes(
        audioTokens: RemoteAudioTokenStore(now: () => clock),
        lookup: service,
      );
      const WordAudioRequest word = WordAudioRequest(expression: '猫');
      Future<String> landed(String url) async {
        final Map<String, dynamic> body = await resolveRemoteMineWordAudio(
          <String, dynamic>{
            'fields': <String, dynamic>{'expression': '猫', 'audio': url},
          },
          wordAudio: routes.resolveMineWordAudio,
        );
        final String uri = (body['fields'] as Map)['audio'] as String;
        return utf8.decode(UriData.parse(uri).contentAsBytes());
      }

      final List<dynamic> list =
          jsonDecode(
                await (await routes.audioList(
                  post('/api/lookup/audio/list', word.toJson()),
                  service,
                )).readAsString(),
              )['audioSources']
              as List<dynamic>;
      final Map<String, dynamic> bob = list[1] as Map<String, dynamic>;
      expect(bob['sourceIndex'], '3');
      expect(bob['variantIndex'], '1');
      expect((list[0] as Map<String, dynamic>)['sourceIndex'], '-1');

      final Map<String, dynamic> single =
          jsonDecode(
                await (await routes.audioLookup(
                  post(
                    '/api/lookup/audio',
                    word.withChoice(WordAudioChoiceRef.fromJson(bob)).toJson(),
                  ),
                  service,
                )).readAsString(),
              )
              as Map<String, dynamic>;
      clock = clock.add(const Duration(hours: 1));
      expect(await landed(bob['url'] as String), 'bob');
      expect(await landed(single['url'] as String), 'bob');
      expect(
        await landed((list[0] as Map<String, dynamic>)['url'] as String),
        'default',
      );

      service.choiceAvailable = false;
      expect(await landed(bob['url'] as String), 'default');
    });

    // 「查词 / 制卡接没接」不在共享正文里判：互联 host 由端点表判，扩展服务器在自己的分发里判
    // （`fushi_api_server_extension_endpoints_test` 的「制卡没接」）。这里的正文只收非空 service。
    test(
      'audio：空 expression / 未命中 → {url:null}；非法 JSON → 400；没带 id 的取字节过不了门',
      () async {
        final RemoteLookupRoutes routes = RemoteLookupRoutes(
          audioTokens: RemoteAudioTokenStore(),
        );
        final shelf.Response empty = await routes.audioLookup(
          post('/api/lookup/audio', {'expression': '  '}),
          _StubLookup(mp3),
        );
        expect(jsonDecode(await empty.readAsString())['url'], isNull);

        final shelf.Response none = await routes.audioLookup(
          post('/api/lookup/audio', {'expression': '猫'}),
          _StubLookup(null),
        );
        expect(jsonDecode(await none.readAsString())['url'], isNull);

        expect(
          (await routes.audioLookup(
            post('/api/lookup/audio', '{not json'),
            _StubLookup(mp3),
          )).statusCode,
          400,
        );
        expect(
          await routes.admitAudioFile(
            shelf.Request('GET', Uri.parse('http://h/api/lookup/audio/file')),
          ),
          isNull,
        );
      },
    );

    test(
      'mine / forward / note-type / duplicate：非法 JSON → 400（不碰 service）',
      () async {
        final _NeverCalledMining mining = _NeverCalledMining();
        final RemoteLookupRoutes on = RemoteLookupRoutes(
          audioTokens: RemoteAudioTokenStore(),
          mining: mining,
        );
        for (final Future<shelf.Response> f in <Future<shelf.Response>>[
          on.mine(post('/api/mine', '{bad'), mining),
          on.mineForward(post('/api/mine/forward', ''), mining),
          on.ankiNoteType(
            post('/api/anki/note-type/read', '[1]'),
            mining,
            '/api/anki/note-type/read',
          ),
          on.handleDuplicate(post('/api/duplicate', 'null')),
        ]) {
          final shelf.Response r = await f;
          expect(r.statusCode, 400);
          expect(await r.readAsString(), 'Invalid JSON');
        }
      },
    );

    test('note-type：三条子路径之外 → 404 Unknown endpoint（不碰 service）', () async {
      final RemoteLookupRoutes on = RemoteLookupRoutes(
        audioTokens: RemoteAudioTokenStore(),
      );
      final shelf.Response r = await on.ankiNoteType(
        post('/api/anki/note-type/bogus', {}),
        _NeverCalledMining(),
        '/api/anki/note-type/bogus',
      );
      expect(r.statusCode, 404);
      expect(await r.readAsString(), 'Unknown endpoint');
    });

    test(
      'duplicate：无挖词 service 降级为 {duplicate:false}，但非法 JSON 的 400 优先',
      () async {
        final RemoteLookupRoutes off = RemoteLookupRoutes(
          audioTokens: RemoteAudioTokenStore(),
        );
        final shelf.Response r = await off.handleDuplicate(
          post('/api/duplicate', {'term': '猫'}),
        );
        expect(r.statusCode, 200);
        expect(jsonDecode(await r.readAsString()), {'duplicate': false});
        expect(
          (await off.handleDuplicate(post('/api/duplicate', '{'))).statusCode,
          400,
        );
      },
    );

    test(
      'anki/open（#1409）：无挖词 service → {outcome:failed}，非法 JSON → 400',
      () async {
        final RemoteLookupRoutes off = RemoteLookupRoutes(
          audioTokens: RemoteAudioTokenStore(),
        );
        final shelf.Response r = await off.handleOpenInAnki(
          post('/api/anki/open', {'expression': '猫'}),
        );
        expect(r.statusCode, 200);
        expect(jsonDecode(await r.readAsString()), {'outcome': 'failed'});
        expect(
          (await off.handleOpenInAnki(post('/api/anki/open', '{'))).statusCode,
          400,
        );
      },
    );

    test(
      'readJsonObjectBody：空体 / 非 object / 非法 JSON 一律 null；object 原样返回',
      () async {
        expect(await readJsonObjectBody(post('/x', '')), isNull);
        expect(await readJsonObjectBody(post('/x', '[1,2]')), isNull);
        expect(await readJsonObjectBody(post('/x', '{')), isNull);
        expect(await readJsonObjectBody(post('/x', {'a': 1})), {'a': 1});
      },
    );

    test(
      'jsonResponse / jsonRawResponse：utf-8 charset 不可被 extraHeaders 覆盖（TODO-752a）',
      () async {
        final shelf.Response r = jsonRawResponse(
          '{"a":1}',
          extraHeaders: <String, String>{
            'Content-Type': 'text/plain',
            'X-Extra': 'y',
          },
        );
        expect(r.headers['content-type'], 'application/json; charset=utf-8');
        expect(r.headers['x-extra'], 'y');
        expect(
          await jsonResponse(<String, int>{'a': 1}).readAsString(),
          '{"a":1}',
        );
      },
    );

    test('小写 content-type 同样不可覆盖（HTTP 头名大小写不敏感）', () async {
      // 上一条只喂大写 'Content-Type'——那种情况下 Dart map 里是同一个键，靠后写
      // 覆盖。传小写时 map 里是**两个**键，两条都进 shelf 的 CaseInsensitiveMap，
      // 靠「显式那条排在展开之后」才赢。当前实现是对的（map 字面量迭代序 = 插入
      // 序），但这条正确性完全押在写法顺序上：谁把 extraHeaders 挪到 Content-Type
      // 后面展开、或者改成按精确键名 remove 再展开，小写这一路就会漏，而只喂大写
      // 的上一条测不出来。这条就是补那个盲区的。
      final shelf.Response r = jsonRawResponse(
        '{"a":1}',
        extraHeaders: <String, String>{
          'content-type': 'text/plain',
          'Server-Timing': 'lookup;dur=3',
        },
      );
      expect(
        r.headers['content-type'],
        'application/json; charset=utf-8',
        reason: 'CJK 词典义项会被 client 按 latin1 解码成乱码（TODO-752a）',
      );
      expect(
        r.headers['server-timing'],
        'lookup;dur=3',
        reason: '剔除只能针对 content-type，别的透传头不能被误伤',
      );
    });
  });

  group('源码守卫：两台服务器不再各写一份 handler 壳 / 音频 token 模型', () {
    // B3 拆分后 fushi_sync_server 是主库 + fushi_sync_server/*.part.dart：负向断言
    // 必须扫合并语料，只扫主库会让搬进 part 的重复壳真空通过。
    final Map<String, String Function()> sources = <String, String Function()>{
      '../packages/fushi_engine/lib/sync/fushi_sync_server.dart':
          readFushiSyncServerSource,
      'lib/src/sync/fushi_api_server.dart': () =>
          File('lib/src/sync/fushi_api_server.dart').readAsStringSync(),
    };
    const Map<String, List<String>> banned = <String, List<String>>{
      '../packages/fushi_engine/lib/sync/fushi_sync_server.dart': <String>[
        'class _RemoteAudioToken',
        'Future<shelf.Response> _handleMine(',
        'Future<shelf.Response> _handleMineForward(',
        'Future<shelf.Response> _handleAnkiNoteType(',
        'Future<shelf.Response> _handleDuplicate(',
        'Future<shelf.Response> _handleAudioLookup(',
        '_handleAudioFile(',
        '_generateAudioToken(',
        '_pruneAudioTokens(',
      ],
      'lib/src/sync/fushi_api_server.dart': <String>[
        'class _YomitanAudioToken',
        'Future<shelf.Response> _handleMine(',
        'Future<shelf.Response> _handleMineForward(',
        'Future<shelf.Response> _handleAnkiNoteType(',
        'Future<shelf.Response> _handleDuplicate(',
        'Future<shelf.Response> _handleAudioLookup(',
        '_handleAudioFile(',
        '_generateAudioToken(',
        '_pruneAudioTokens(',
        'createdAt: DateTime.now()',
      ],
    };

    // 正向断言必须是**调用点**。原来写的是 `contains('RemoteLookupRoutes')`，而两个
    // 文件的注释里就写着这个类名——把六条分发全删光、只留注释，那条照样绿。
    // 反馈 biLEesNqWb：fushi_api_server 的按配置生效端点经 `_routesFor(services)` 取同一个
    // 共享壳（按这次扩展请求解析出的配置服务组），也算调用点。
    // 两台服务器调的是同一组端点本体（`mine` 等，只收非空 service）。「挖词 / 查词服务装没装」不在本体
    // 里：互联 host 由端点表判（`InterconnectFeature`），扩展服务器没有端点表、在自己的分发里判一遍
    // （`_miningOr404`）。
    const Map<String, List<String>> sharedCallSites = <String, List<String>>{
      '../packages/fushi_engine/lib/sync/fushi_sync_server.dart': <String>[
        'mine(',
        'mineForward(',
        'ankiNoteType(',
        'handleDuplicate(',
        'audioLookup(',
      ],
      'lib/src/sync/fushi_api_server.dart': <String>[
        'mine(',
        'mineForward(',
        'ankiNoteType(',
        'handleDuplicate(',
        'audioLookup(',
      ],
    };
    // 取音频文件：票据门（admit）+ 服务（serve）两步。互联 host 把 admit 登记成端点表的票据校验器，
    // 扩展服务器没有端点表、在自己的分发里先 admit 再 serve。
    const Map<String, List<String>> audioFileCallSites = <String, List<String>>{
      '../packages/fushi_engine/lib/sync/fushi_sync_server.dart': <String>[
        'admitAudioFile(',
        'serveAudioFile(',
      ],
      'lib/src/sync/fushi_api_server.dart': <String>[
        'admitAudioFile(',
        'serveAudioFile(',
      ],
    };
    // `dart format` 会把带具名参数的长调用折成 `_routesFor(\n services,\n).mine(`，
    // 接收者按空白不敏感匹配。
    final RegExp routesReceiver = RegExp(
      r'(_lookupRoutes|_routesFor\(\s*services,?\s*\))\s*\.',
    );

    banned.forEach((String path, List<String> needles) {
      test(path, () {
        expect(
          File(path).existsSync(),
          isTrue,
          reason: '$path 不存在（请从 fushi/ 包根跑测试）',
        );
        final String src = sources[path]!();
        for (final String site in <String>[
          ...sharedCallSites[path]!,
          ...audioFileCallSites[path]!,
        ]) {
          expect(
            RegExp(routesReceiver.pattern + RegExp.escape(site)).hasMatch(src),
            isTrue,
            reason:
                '$path 少了 `$site`——这条端点没走共享壳，'
                '要么被删了要么又被抄回本地一份',
          );
        }
        for (final String needle in needles) {
          expect(
            src,
            isNot(contains(needle)),
            reason: '$path 里出现 `$needle`——共享壳应只在 remote_lookup_routes.dart 有一份',
          );
        }
      });
    });

    test('音频 token 的 id 必须来自 Random.secure()', () {
      // 这是整个 RemoteAudioTokenStore 唯一的安全属性：id 是能拿到任意查词音频的
      // bearer。换成 Random()（时间种子、可预测）之后，长度断言、`isNot(b)`
      // 断言、TTL 断言、上限断言**全部照绿**——没有任何别的测试会红。
      final String src = File(
        '../packages/fushi_engine/lib/sync/remote_lookup_routes.dart',
      ).readAsStringSync();
      expect(
        src,
        contains('Random.secure()'),
        reason: '音频 token id 是 bearer，必须用密码学随机源',
      );
      expect(
        src,
        isNot(contains('Random()')),
        reason: '出现了可预测的 Random()：token 能被枚举出来',
      );
    });
  });
}

class _ChoiceLookup extends _StubLookup implements FushiRemoteAudioListService {
  _ChoiceLookup() : super(null);

  static const WordAudioChoiceRef bob = WordAudioChoiceRef(
    sourceIndex: 3,
    variant: 'bob',
    variantIndex: 1,
  );
  bool choiceAvailable = true;

  RemoteAudioLookup _audio(String name) => RemoteAudioLookup(
    bytes: Uint8List.fromList(utf8.encode(name)),
    contentType: 'audio/mpeg',
  );

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async {
    if (request.choice == null) return _audio('default');
    return choiceAvailable && request.choice == bob ? _audio('bob') : null;
  }

  @override
  Future<List<RemoteAudioChoice>> listAudio(WordAudioRequest request) async =>
      <RemoteAudioChoice>[
        RemoteAudioChoice(name: 'TTS', variant: '', audio: _audio('tts')),
        RemoteAudioChoice(
          name: 'Forvo',
          variant: 'bob',
          audio: _audio('bob'),
          choice: bob,
        ),
      ];
}

class _StubLookup implements FushiRemoteLookupService {
  _StubLookup(this._bytes);

  final Uint8List? _bytes;

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async {
    final Uint8List? b = _bytes;
    return b == null
        ? null
        : RemoteAudioLookup(bytes: b, contentType: 'audio/mpeg');
  }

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
  }) async => null;
}

/// 本文件只走 404/400/降级路径，任何触达 service 的调用都是错误。
class _NeverCalledMining implements FushiRemoteMiningService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('mining service must not be called: ${invocation.memberName}');
}
