import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/per_item_multi.dart';

/// AnkiConnect 每 25 ms 才接一条连接，往返数就是耗时。这里钉往返数（不钉时间），以及
/// 合批不许换来的退让：谁失败算谁的、部分失败照旧处理、老端点照旧能用。
class _FakeAnki {
  _FakeAnki({this.models = const <String>['Fushi']});

  final List<String> models;

  /// 每次 HTTP 往返一条（值 = 外层 action 与它的请求体）。
  final List<({String action, String body})> requests =
      <({String action, String body})>[];

  final Map<String, String> media = <String, String>{};
  final List<String> deleted = <String>[];
  final Set<String> cards = <String>{};
  final List<Map<String, dynamic>> notes = <Map<String, dynamic>>[];

  /// 这些 action 回 `unsupported action`。
  final Set<String> unsupported = <String>{};

  /// 存这些文件时回业务错误。
  bool Function(String filename) rejectStore = (_) => false;

  /// 非空时传输层直接断开。
  bool offline = false;
  bool addNoteIsDuplicate = false;

  /// 下一条请求处理完、应答之前等它（模拟在途）。
  Completer<void>? holdNextReply;

  /// 同上，只压 `addNote` 的应答。
  Completer<void>? holdAddNote;

  List<String> get actions => <String>[for (final r in requests) r.action];

  late final http.Client client = MockClient((http.Request request) async {
    final Map<String, dynamic> body =
        jsonDecode(request.body) as Map<String, dynamic>;
    requests.add((action: body['action'] as String, body: request.body));
    if (offline) throw const SocketException('Connection refused');
    final Map<String, Object?> reply = unsupported.contains(body['action'])
        ? <String, Object?>{'result': null, 'error': 'unsupported action'}
        : answerAnkiRequest(body, _answer);
    final Completer<void>? hold = body['action'] == 'addNote'
        ? holdAddNote
        : holdNextReply;
    holdNextReply = null;
    await hold?.future;
    return http.Response.bytes(
      utf8.encode(jsonEncode(reply)),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  });

  Object? _answer(String action, Map<String, dynamic> p) {
    if (unsupported.contains(action)) {
      throw AnkiConnectException('unsupported action');
    }
    switch (action) {
      case 'version':
        return 6;
      case 'deckNamesAndIds':
        return <String, int>{'Mining': 1700000000001};
      case 'modelNamesAndIds':
        return <String, int>{
          for (int i = 0; i < models.length; i++) models[i]: 1600000000000 + i,
        };
      case 'modelFieldNames':
        final String name = p['modelName'] as String;
        if (name.startsWith('Broken')) {
          throw AnkiConnectException('model was not found: $name');
        }
        return <String>['$name front', '$name back'];
      case 'getActiveProfile':
        return 'User 1';
      case 'getMediaFilesNames':
        return <String>[if (media.containsKey(p['pattern'])) p['pattern']];
      case 'storeMediaFile':
        final String name = p['filename'] as String;
        if (rejectStore(name)) throw AnkiConnectException('disk full: $name');
        media[name] = (p['data'] ?? p['path']) as String;
        return name;
      case 'deleteMediaFile':
        deleted.add(p['filename'] as String);
        media.remove(p['filename']);
        return null;
      case 'addNote':
        if (addNoteIsDuplicate) {
          throw AnkiConnectException(kAnkiConnectDuplicateError);
        }
        notes.add(p['note'] as Map<String, dynamic>);
        return 1700000000000 + notes.length;
      case 'canAddNotesWithErrorDetail':
        return <Object?>[
          for (final Object? note in p['notes'] as List<Object?>)
            cards.contains(((note! as Map)['fields'] as Map).values.single)
                ? <String, Object?>{
                    'canAdd': false,
                    'error': kAnkiConnectDuplicateError,
                  }
                : <String, Object?>{'canAdd': true, 'error': null},
        ];
      case 'findNotes':
        return <int>[
          for (final String card in cards)
            if ((p['query'] as String).contains('Expression:$card"')) 7,
        ];
    }
    throw AnkiConnectException('unsupported action');
  }
}

class _Store implements AnkiSettingsStore {
  _Store(this.json);

  String json;

  @override
  Future<String?> read() async => json;

  @override
  Future<void> write(String value) async => json = value;
}

AnkiSettings _settings() => const AnkiSettings(
  ankiConnectHost: '127.0.0.1',
  selectedDeckId: 0,
  selectedNoteTypeId: 0,
  availableDecks: <AnkiDeck>[AnkiDeck(id: 0, name: 'Mining')],
  availableNoteTypes: <AnkiNoteType>[
    AnkiNoteType(
      id: 0,
      name: 'Fushi',
      fields: <String>['Expression', 'Meaning', 'Audio', 'Picture', 'Sentence'],
    ),
  ],
  fieldMappings: <String, String>{
    'Expression': '{expression}',
    'Meaning': '{glossary}',
    'Audio': '{audio}',
    'Picture': '{card-image}',
    'Sentence': '{sentence-audio}',
  },
);

AnkiConnectRepository _repo(_FakeAnki anki, {String host = '127.0.0.1'}) =>
    AnkiConnectRepository(
      service: AnkiConnectService(host: host, client: anki.client),
      settingsStore: _Store(jsonEncode(_settings().toJson())),
    );

List<AnkiNoteType> _types(AnkiFetchResult result) =>
    (result as AnkiFetchSuccess).noteTypes;

void main() {
  setUp(AnkiConnectRepository.resetDuplicateCheckCooldown);
  tearDown(AnkiConnectRepository.resetDuplicateCheckCooldown);

  group('刷新配置', () {
    test('字段名按块一次读齐，往返数不随笔记类型个数增长', () async {
      final _FakeAnki anki = _FakeAnki(
        models: <String>[for (int i = 0; i < 250; i++) 'M$i'],
      );

      final AnkiFetchResult result = await _repo(anki).fetchConfiguration();

      expect(anki.actions, <String>[
        'version',
        'deckNamesAndIds',
        'modelNamesAndIds',
        'multi',
        'multi',
        'multi',
      ]);
      expect(_types(result), hasLength(250));
      for (final int i in <int>[0, 99, 100, 249]) {
        expect(_types(result)[i].name, 'M$i');
        expect(_types(result)[i].fields, <String>['M$i front', 'M$i back']);
      }
    });

    test('再次刷新重新问 Anki，拿到新加的笔记类型', () async {
      final List<String> models = <String>['A', 'B'];
      final AnkiConnectRepository repo = _repo(_FakeAnki(models: models));
      await repo.fetchConfiguration();
      models.add('C');
      final AnkiFetchResult again = await repo.fetchConfiguration();
      expect(_types(again).map((AnkiNoteType t) => t.name), <String>[
        'A',
        'B',
        'C',
      ]);
    });

    test('某个笔记类型读不到：整次刷新报那一个的错误', () async {
      final _FakeAnki anki = _FakeAnki(
        models: <String>['A', 'Broken 1', 'B', 'Broken 2'],
      );
      final AnkiFetchResult result = await _repo(anki).fetchConfiguration();
      expect(
        (result as AnkiFetchError).message,
        'model was not found: Broken 1',
      );
    });

    test('端点没有 multi：退回逐条读，结果一样', () async {
      final _FakeAnki anki = _FakeAnki(models: <String>['A', 'B', 'C'])
        ..unsupported.add('multi');
      final AnkiFetchResult result = await _repo(anki).fetchConfiguration();
      expect(_types(result).map((AnkiNoteType t) => t.fields.first), <String>[
        'A front',
        'B front',
        'C front',
      ]);
      expect(anki.actions.where((String a) => a == 'multi'), hasLength(1));
      expect(
        anki.actions.where((String a) => a == 'modelFieldNames'),
        hasLength(3),
      );
    });
  });

  group('制卡媒体', () {
    const String dictionary = 'batched-round-trips-test';
    late Directory temp;
    late File cover;
    late File sentenceAudio;
    late File wordAudio;
    final List<File> cached = <File>[];

    File writeFile(String name, List<int> bytes) =>
        File('${temp.path}/$name')..writeAsBytesSync(bytes);

    String cacheName(int i) =>
        ankiDictionaryMediaCacheFilename(dictionary, 'gaiji/$i.svg');

    void cacheDictionaryMedia(int count, {int size = 8}) {
      Directory(ankiDictionaryMediaCacheDirPath()).createSync(recursive: true);
      for (int i = 0; i < count; i++) {
        cached.add(
          File('${ankiDictionaryMediaCacheDirPath()}/${cacheName(i)}')
            ..writeAsBytesSync(Uint8List(size)..fillRange(0, size, 65 + i)),
        );
      }
    }

    String payload(Iterable<int> gaiji, {String audio = ''}) =>
        jsonEncode(<String, Object>{
          'expression': '言葉',
          'audio': audio,
          'glossary': <String>[
            for (final int i in gaiji) '<img src="fushi_dict_$i.svg">',
          ].join(),
          'dictionaryMedia': jsonEncode(<Map<String, String>>[
            for (final int i in gaiji)
              <String, String>{
                'dictionary': dictionary,
                'path': 'gaiji/$i.svg',
                'filename': 'fushi_dict_$i.svg',
              },
          ]),
        });

    setUp(() {
      temp = Directory.systemTemp.createTempSync('fushi_batched_media');
      cover = writeFile('cover.gif', <int>[1, 2, 3]);
      sentenceAudio = writeFile('sentence.aac', <int>[4, 5, 6]);
      wordAudio = writeFile('word.mp3', <int>[7, 8, 9]);
    });

    tearDown(() {
      for (final File file in cached) {
        if (file.existsSync()) file.deleteSync();
      }
      cached.clear();
      temp.deleteSync(recursive: true);
    });

    test('一张卡的全部本机媒体：一次查存在 + 一次存', () async {
      cacheDictionaryMedia(12);
      final _FakeAnki anki = _FakeAnki();

      final MineOutcome outcome = await _repo(anki).mineEntry(
        rawPayloadJson: payload(<int>[
          for (int i = 0; i < 12; i++) i,
        ], audio: wordAudio.path),
        context: AnkiMiningContext(
          sentence: 's',
          coverPath: cover.path,
          sentenceAudioPath: sentenceAudio.path,
        ),
      );

      expect(outcome.result, MineResult.success);
      expect(outcome.audioWarning, isNull);
      expect(anki.actions, <String>[
        'multi',
        'multi',
        'getActiveProfile',
        'addNote',
      ]);
      expect(anki.media, hasLength(15));
      final Map<String, dynamic> fields =
          anki.notes.single['fields'] as Map<String, dynamic>;
      for (int i = 0; i < 12; i++) {
        expect(fields['Meaning'], contains(cacheName(i)));
      }
      expect(fields['Picture'], contains('fushi_cover_'));
      expect(fields['Sentence'], contains('[sound:fushi_audio_'));
      expect(fields['Audio'], contains('[sound:fushi_audio_'));
    });

    test('批内只有单词音频存失败：卡照建并带原因，只清那一个', () async {
      cacheDictionaryMedia(3);
      final _FakeAnki anki = _FakeAnki()
        ..rejectStore = (String name) => name.endsWith('.mp3');

      final MineOutcome outcome = await _repo(anki).mineEntry(
        rawPayloadJson: payload(<int>[0, 1, 2], audio: wordAudio.path),
        context: AnkiMiningContext(sentence: 's', coverPath: cover.path),
      );

      expect(outcome.result, MineResult.success);
      expect(outcome.audioWarning, isNotNull);
      expect(anki.deleted, hasLength(1));
      expect(anki.deleted.single, endsWith('.mp3'));
      expect(anki.media, hasLength(4));
      expect(anki.notes.single['fields'], isNot(contains('Audio')));
    });

    test('批内一个必需文件存失败：不建卡、报它的错误、只撤这次新传的', () async {
      cacheDictionaryMedia(3);
      final _FakeAnki anki = _FakeAnki()
        ..media[cacheName(0)] = 'already in Anki'
        ..rejectStore = (String name) => name == cacheName(1);

      final MineOutcome outcome = await _repo(anki).mineEntry(
        rawPayloadJson: payload(<int>[0, 1, 2]),
        context: AnkiMiningContext(sentence: 's', coverPath: cover.path),
      );

      expect(outcome.result, MineResult.error);
      expect('${outcome.error}', contains('disk full: ${cacheName(1)}'));
      expect(anki.notes, isEmpty);
      expect(anki.media.keys, <String>[cacheName(0)]);
      expect(anki.deleted, isNot(contains(cacheName(0))));
    });

    test('判重复后撤掉的新媒体也是一次往返删完', () async {
      cacheDictionaryMedia(5);
      final _FakeAnki anki = _FakeAnki()..addNoteIsDuplicate = true;

      final MineOutcome outcome = await _repo(anki).mineEntry(
        rawPayloadJson: payload(<int>[0, 1, 2, 3, 4]),
        context: const AnkiMiningContext(sentence: 's'),
      );

      expect(outcome.result, MineResult.duplicate);
      expect(anki.media, isEmpty);
      expect(anki.actions, <String>[
        'multi',
        'multi',
        'getActiveProfile',
        'addNote',
        'multi',
      ]);
    });

    test('老端点不认识批里的 getMediaFilesNames：照旧报错，不盲存', () async {
      cacheDictionaryMedia(2);
      final _FakeAnki anki = _FakeAnki()..unsupported.add('getMediaFilesNames');

      final MineOutcome outcome = await _repo(anki).mineEntry(
        rawPayloadJson: payload(<int>[0, 1]),
        context: const AnkiMiningContext(sentence: 's'),
      );

      expect(outcome.result, MineResult.error);
      expect('${outcome.error}', contains('unsupported action'));
      expect(anki.media, isEmpty);
      expect(anki.notes, isEmpty);
    });

    test('端点没有 multi：退回逐条，卡照样建成', () async {
      cacheDictionaryMedia(2);
      final _FakeAnki anki = _FakeAnki()..unsupported.add('multi');

      final MineOutcome outcome = await _repo(anki).mineEntry(
        rawPayloadJson: payload(<int>[0, 1]),
        context: AnkiMiningContext(sentence: 's', coverPath: cover.path),
      );

      expect(outcome.result, MineResult.success);
      expect(anki.media, hasLength(3));
      expect(anki.actions.where((String a) => a == 'multi'), hasLength(1));
    });

    test('远端 Anki：base64 按字节分块，超大文件单独走一条', () async {
      const int mib = 1024 * 1024;
      cacheDictionaryMedia(5, size: 3 * mib ~/ 2);
      final File huge = writeFile('huge.gif', Uint8List(6 * mib));
      final _FakeAnki anki = _FakeAnki();

      final MineOutcome outcome = await _repo(anki, host: '192.0.2.10')
          .mineEntry(
            rawPayloadJson: payload(<int>[0, 1, 2, 3, 4]),
            context: AnkiMiningContext(sentence: 's', coverPath: huge.path),
          );

      expect(outcome.result, MineResult.success);
      // 查存在 1 次；存：超大封面 1 条，5 个 1.5 MiB 按 4 MiB 分成 2+2+1。
      final List<({String action, String body})> stores = anki.requests
          .where((r) => r.body.contains('"storeMediaFile"'))
          .toList();
      expect(stores, hasLength(4));
      for (final ({String action, String body}) store in stores) {
        final int files = '"filename"'.allMatches(store.body).length;
        expect(
          files == 1 || store.body.length < 6 * mib,
          isTrue,
          reason: '合批的请求体不超过 4 MiB 原始字节的 base64',
        );
      }
      for (int i = 0; i < 5; i++) {
        expect(base64Decode(anki.media[cacheName(i)]!).toSet(), <int>{
          65 + i,
        }, reason: '分块不能把内容配错文件名');
      }
    });

    test('两张都失败、共用媒体但次序相反：撤销不互相等死', () async {
      cacheDictionaryMedia(2);
      final _FakeAnki anki = _FakeAnki()..addNoteIsDuplicate = true;
      final AnkiConnectRepository repo = _repo(anki);

      final List<MineOutcome> outcomes = await Future.wait(
        <Future<MineOutcome>>[
          for (final List<int> order in <List<int>>[
            <int>[0, 1],
            <int>[1, 0],
          ])
            repo.mineEntry(
              rawPayloadJson: payload(order),
              context: const AnkiMiningContext(sentence: 's'),
            ),
        ],
      ).timeout(const Duration(seconds: 20));

      expect(
        outcomes.map((MineOutcome o) => o.result),
        everyElement(MineResult.duplicate),
      );
      expect(anki.media, isEmpty);
    });

    test('两张并发的卡各有一个不同的共用媒体没存进去：都报错收场，不互相等死', () async {
      cacheDictionaryMedia(2);
      final Map<String, int> attempts = <String, int>{};
      final _FakeAnki anki = _FakeAnki();
      // 先到的那张卡存不进 1 号，后到的那张存不进 0 号；各自存成的正是对方要撤的。
      anki.rejectStore = (String name) {
        final int attempt = attempts[name] = (attempts[name] ?? 0) + 1;
        return attempt == (name == cacheName(1) ? 1 : 2);
      };
      final AnkiConnectRepository repo = _repo(anki);

      final List<MineOutcome> outcomes = await Future.wait(
        <Future<MineOutcome>>[
          for (int i = 0; i < 2; i++)
            repo.mineEntry(
              rawPayloadJson: payload(<int>[0, 1]),
              context: const AnkiMiningContext(sentence: 's'),
            ),
        ],
      ).timeout(const Duration(seconds: 10));

      expect(
        outcomes.map((MineOutcome o) => o.result),
        everyElement(MineResult.error),
      );
      expect(anki.media, isEmpty);
    });

    test('查到的「已存在」其实是另一张未落定的卡刚传的：那张撤销时不删', () async {
      cacheDictionaryMedia(2);
      final Completer<void> firstReply = Completer<void>();
      final _FakeAnki anki = _FakeAnki()
        ..addNoteIsDuplicate = true
        ..holdAddNote = firstReply;
      final AnkiConnectRepository repo = _repo(anki);
      Future<MineOutcome> mine() => repo.mineEntry(
        rawPayloadJson: payload(<int>[0, 1]),
        context: const AnkiMiningContext(sentence: 's'),
      );

      final Future<MineOutcome> first = mine();
      while (!anki.actions.contains('addNote')) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      anki
        ..addNoteIsDuplicate = false
        ..holdAddNote = null;
      expect((await mine()).result, MineResult.success);
      firstReply.complete();

      expect((await first).result, MineResult.duplicate);
      expect(anki.media.keys, <String>[cacheName(0), cacheName(1)]);
    });
  });

  group('查重', () {
    // 生产里每次桥调用都新建一个仓库（各有各的连接对象），合批要跨实例成立，所以
    // 这里走真 HTTP，不注入共用的 service。
    test('一屏词条各建各的仓库、各问各的：合成两次往返，答案不串', () async {
      final _FakeAnki anki = _FakeAnki()..cards.addAll(<String>['w3', 'w15']);
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final List<String> actions = <String>[];
      server.listen((HttpRequest request) async {
        final Map<String, dynamic> body =
            jsonDecode(await utf8.decodeStream(request))
                as Map<String, dynamic>;
        actions.add(body['action'] as String);
        // 首条应答压住一拍，让其余词条在它在途时到齐。
        await Future<void>.delayed(const Duration(milliseconds: 200));
        request.response.write(
          jsonEncode(answerAnkiRequest(body, anki._answer)),
        );
        await request.response.close();
      });
      final String settings = jsonEncode(
        _settings().copyWith(ankiConnectPort: server.port).toJson(),
      );

      final List<bool> answers = await Future.wait(<Future<bool>>[
        for (int i = 0; i < 16; i++)
          AnkiConnectRepository(
            settingsStore: _Store(settings),
          ).isDuplicateFor('w$i', '', null),
      ]);

      expect(actions, <String>[
        'canAddNotesWithErrorDetail',
        'canAddNotesWithErrorDetail',
      ]);
      expect(answers, <bool>[for (int i = 0; i < 16; i++) i == 3 || i == 15]);
    });

    test('单条查重立刻发出，不为凑批等待', () async {
      final _FakeAnki anki = _FakeAnki();
      expect(await _repo(anki).probeDuplicate('w', ''), isFalse);
      expect(anki.requests, hasLength(1));
    });

    test('在途期间制好的卡：之后的回问问到新状态，不并进旧的那批', () async {
      final _FakeAnki anki = _FakeAnki();
      final Completer<void> reply = anki.holdNextReply = Completer<void>();
      final AnkiConnectRepository repo = _repo(anki);

      final Future<bool?> before = repo.probeDuplicate('w', '');
      while (anki.requests.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      anki.cards.add('w');
      final Future<bool?> after = repo.probeDuplicate('w', '');
      await Future<void>.delayed(Duration.zero);
      reply.complete();

      expect(await before, isFalse);
      expect(await after, isTrue);
    });

    test('主机不可达：排着的那些不再各付一次超时，也不冒充「不重复」', () async {
      final _FakeAnki anki = _FakeAnki()..offline = true;
      final AnkiConnectRepository repo = _repo(anki);

      final List<bool?> answers = await Future.wait(<Future<bool?>>[
        for (int i = 0; i < 16; i++) repo.probeDuplicate('w$i', ''),
      ]);

      expect(answers, everyElement(isNull));
      expect(anki.requests, hasLength(1));
      expect(AnkiConnectRepository.isDuplicateCheckInCooldown, isTrue);
    });

    test('老版 AnkiConnect：退回按字段名查也是合批的，答案不串', () async {
      final _FakeAnki anki = _FakeAnki()
        ..unsupported.add('canAddNotesWithErrorDetail')
        ..cards.add('w2');
      final AnkiConnectRepository repo = _repo(anki);

      final List<bool?> answers = await Future.wait(<Future<bool?>>[
        for (int i = 0; i < 5; i++) repo.probeDuplicate('w$i', ''),
      ]);

      expect(answers, <bool>[false, false, true, false, false]);
      expect(anki.actions, <String>[
        'canAddNotesWithErrorDetail',
        'findNotes',
        'canAddNotesWithErrorDetail',
        'multi',
      ]);
    });

    test('duplicatesForAdd：某条应答形状不对只算那一条没问到', () async {
      final AnkiConnectService service = AnkiConnectService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode(<String, Object?>{
              'result': <Object?>[
                <String, Object?>{
                  'canAdd': false,
                  'error': kAnkiConnectDuplicateError,
                },
                'garbage',
                <String, Object?>{'canAdd': false, 'error': 'deck not found'},
              ],
              'error': null,
            }),
            200,
          ),
        ),
      );
      AnkiDuplicateProbe probe(String word) => (
        deckName: 'D',
        modelName: 'M',
        firstFieldName: 'F',
        firstFieldValue: word,
        scope: AnkiDuplicateScope.deck,
      );
      expect(
        await service.duplicatesForAdd(<AnkiDuplicateProbe>[
          probe('a'),
          probe('b'),
          probe('c'),
        ]),
        <bool?>[true, null, false],
      );
    });
  });
}
