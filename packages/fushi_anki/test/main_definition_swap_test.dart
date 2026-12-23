import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_platform/fushi_channels.dart';

import 'support/per_item_multi.dart';

/// 拍板 b3m0LAqu-p：已经做好的卡片，事后把主释义换成另一本词典的释义。只写主释义
/// 字段，其余字段（用户手改过的）与标签不提交；可撤销；换过之后又被改过就不撤。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String payload({Map<String, Object?> extra = const <String, Object?>{}}) =>
      jsonEncode(<String, Object?>{
        'expression': '仕業',
        'reading': 'しわざ',
        'glossary': '<b>甲</b><b>乙</b>',
        'glossaryFirst': '<b>甲</b>',
        'singleGlossaries': jsonEncode(<String, String>{
          '甲辞典': '<b>甲</b>',
          '乙辞典': '<b>乙</b>',
        }),
        'audio': 'https://example.invalid/word.mp3',
        ...extra,
      });

  AnkiSettings settings({String main = '{glossary-first}'}) => AnkiSettings(
    selectedDeckId: 1,
    selectedNoteTypeId: 2,
    availableDecks: const <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
    availableNoteTypes: const <AnkiNoteType>[
      AnkiNoteType(
        id: 2,
        name: 'Lapis',
        fields: <String>['Expression', 'MainDefinition', 'Glossary', 'Hint'],
      ),
    ],
    fieldMappings: <String, String>{
      'Expression': '{expression}',
      'MainDefinition': main,
      'Glossary': '{glossary}',
    },
    tags: 'mine',
  );

  Map<String, String> card() => <String, String>{
    'Expression': '仕業',
    'MainDefinition': '自分で書いた語釈',
    'Glossary': '手で直した',
    'Hint': 'JLPT N1',
  };

  group('主释义字段判据', () {
    test('只认主释义占位符组成的模板', () {
      bool main(String t) => AnkiHandlebarRenderer.isMainDefinitionTemplate(t);
      expect(main('{glossary-first}'), isTrue);
      expect(main('<div>{selected-glossary}</div>'), isTrue);
      expect(main('{glossary-first-2}'), isTrue);
      expect(main('{glossary-first-7}'), isTrue);
      expect(main('{glossary}'), isFalse);
      expect(main('{glossary-first}<br>{sentence}'), isFalse);
      expect(main('{single-glossary-甲辞典}'), isFalse);
      expect(main('固定文字'), isFalse);
    });
  });

  group('AnkiConnect', () {
    late _Service service;
    AnkiConnectRepository repo([AnkiSettings? s]) =>
        _ConnectRepo(service, s ?? settings());
    const AnkiNoteHandle otherCollection = AnkiNoteHandle(
      collection: 'elsewhere',
      noteId: 7,
    );
    final AnkiNoteHandle note = AnkiNoteHandle(
      collection: AnkiNoteHandle.ankiConnectCollection(
        host: 'localhost',
        port: 8765,
        profile: 'User 1',
      ),
      noteId: 7,
    );
    setUp(() => service = _Service(card()));

    Future<MainDefinitionSwap> swap(
      AnkiConnectRepository r, {
      String dictionary = '乙辞典',
      String? raw,
      void Function(MainDefinitionSwap pending)? onWriting,
    }) => r.swapMainDefinition(
      note: note,
      rawPayloadJson: raw ?? payload(),
      dictionary: dictionary,
      onWriting: onWriting ?? (_) {},
    );

    test('只提交主释义字段，不加标签、不取单词音频；撤销还原手写内容', () async {
      final AnkiConnectRepository r = repo();
      final MainDefinitionSwap done = await swap(r);
      expect(service.writes, hasLength(1));
      expect(service.writes.single.keys, <String>['MainDefinition']);
      expect(service.fields!['MainDefinition'], contains('乙'));
      expect(service.fields!['MainDefinition'], isNot(contains('甲')));
      expect(service.fields!['Glossary'], '手で直した');
      expect(service.fields!['Hint'], 'JLPT N1');
      expect(service.tagCalls, 0);
      expect(service.stored, isEmpty);

      await r.undoMainDefinitionSwap(done);
      expect(service.fields, card());
    });

    test('「高级制卡」手写过主释义的载荷：换的仍是词典释义', () async {
      await swap(
        repo(),
        raw: payload(
          extra: <String, Object?>{
            MiningRequestOverrides.wireKey: jsonEncode(
              const MiningRequestOverrides(
                fieldValues: <String, String>{'MainDefinition': '别的卡的手写'},
              ).toJson(),
            ),
          },
        ),
      );
      expect(service.fields!['MainDefinition'], contains('乙'));
      expect(service.fields!['MainDefinition'], isNot(contains('手写')));
    });

    test('换过之后主释义又被改过：不撤，也不写', () async {
      final AnkiConnectRepository r = repo();
      final MainDefinitionSwap done = await swap(r);
      service.fields!['MainDefinition'] = '后来又改的';
      await expectLater(
        r.undoMainDefinitionSwap(done),
        throwsA(_failure(MainDefinitionSwapFailure.changedSince)),
      );
      expect(service.fields!['MainDefinition'], '后来又改的');
    });

    test('没有主释义字段 / 词典没有这个词 / 卡已删 / 换了收藏：都不写', () async {
      await expectLater(
        swap(repo(settings(main: '{glossary-first}{sentence}'))),
        throwsA(_failure(MainDefinitionSwapFailure.noMainDefinitionField)),
      );
      await expectLater(
        swap(repo(), dictionary: '丙辞典'),
        throwsA(_failure(MainDefinitionSwapFailure.dictionaryHasNoEntry)),
      );
      await expectLater(
        repo().swapMainDefinition(
          note: otherCollection,
          rawPayloadJson: payload(),
          dictionary: '乙辞典',
          onWriting: (_) => fail('must not write'),
        ),
        throwsA(isA<AnkiNoteCollectionMismatch>()),
      );
      service.fields = null;
      await expectLater(
        swap(repo()),
        throwsA(_failure(MainDefinitionSwapFailure.noteGone)),
      );
      expect(service.writes, isEmpty);
    });

    test('同名字段在别的笔记类型的卡上：拒绝，不写、不存媒体', () async {
      service.modelName = 'Basic';
      await expectLater(
        swap(repo()),
        throwsA(_failure(MainDefinitionSwapFailure.otherNoteType)),
      );
      expect(service.writes, isEmpty);
      expect(service.stored, isEmpty);
      expect(service.fields, card());
    });

    test('写成了但回读失败：替换算成功，照样撤得回', () async {
      final AnkiConnectRepository r = repo();
      service.failReadAfterWrite = true;
      final MainDefinitionSwap done = await swap(r);
      expect(service.fields!['MainDefinition'], contains('乙'));
      service.failReadAfterWrite = false;
      await r.undoMainDefinitionSwap(done);
      expect(service.fields, card());
    });

    for (final bool applied in <bool>[true, false]) {
      test('写入报错（Anki 端${applied ? '已' : '没'}生效）：写之前交出的记录撤得回', () async {
        final AnkiConnectRepository r = repo();
        MainDefinitionSwap? pending;
        service.failWrite = applied ? _FailWrite.applied : _FailWrite.lost;
        await expectLater(
          swap(r, onWriting: (MainDefinitionSwap s) => pending = s),
          throwsA(isA<AnkiConnectException>()),
        );
        service.failWrite = null;
        final int writes = service.writes.length;
        await r.undoMainDefinitionSwap(pending!);
        expect(service.fields, card());
        expect(service.writes.length - writes, applied ? 1 : 0);
      });
    }

    test('连着换：中间一次没写成也回到最初；被别处改过的从那次算起', () async {
      final AnkiConnectRepository r = repo();
      MainDefinitionSwap? log;
      void remember(MainDefinitionSwap s) => log = s.following(log);
      remember(await swap(r, dictionary: '甲辞典', onWriting: remember));
      service.failWrite = _FailWrite.lost;
      await expectLater(
        swap(r, onWriting: remember),
        throwsA(isA<AnkiConnectException>()),
      );
      service.failWrite = null;
      expect(service.fields!['MainDefinition'], contains('甲'));
      await r.undoMainDefinitionSwap(log!);
      expect(service.fields, card());

      log = null;
      remember(await swap(r, dictionary: '甲辞典', onWriting: remember));
      service.fields!['MainDefinition'] = '後で書き直した';
      remember(await swap(r, onWriting: remember));
      await r.undoMainDefinitionSwap(log!);
      expect(service.fields!['MainDefinition'], '後で書き直した');
    });

    test('只带主释义用得到的词典图片', () {
      final MainDefinitionRequest request = MainDefinitionRequest.parse(
        payload(
          extra: <String, Object?>{
            'singleGlossaries': jsonEncode(<String, String>{
              '甲辞典': '<img src="fushi_dict_1.png">',
              '乙辞典': '<img src="fushi_dict_2.png">',
            }),
            'dictionaryMedia': jsonEncode(<Map<String, String>>[
              <String, String>{
                'dictionary': '甲辞典',
                'path': 'a.png',
                'filename': 'fushi_dict_1.png',
              },
              <String, String>{
                'dictionary': '乙辞典',
                'path': 'b.png',
                'filename': 'fushi_dict_2.png',
              },
            ]),
          },
        ),
        '乙辞典',
      );
      expect(
        request
            .plan(settings().fieldMappings)
            .payload
            .dictionaryMedia
            .map((DictionaryMedia m) => m.path),
        <String>['b.png'],
      );
    });
  });

  test('AnkiDroid：同一套规则，只点名主释义字段、不清空其余字段', () async {
    final Map<String, String> fields = card();
    final List<Map<Object?, Object?>> writes = <Map<Object?, Object?>>[];
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(FushiChannels.anki, (
      MethodCall call,
    ) async {
      switch (call.method) {
        case 'requestAnkidroidPermissions':
          return true;
        case 'notesInfo':
          return Map<String, String>.of(fields);
        case 'updateNoteFields':
          final Map<Object?, Object?> args =
              call.arguments as Map<Object?, Object?>;
          writes.add(args);
          fields.addAll(
            (args['fieldValues']! as Map<Object?, Object?>)
                .cast<String, String>(),
          );
          return null;
      }
      fail('unexpected channel call: ${call.method}');
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(FushiChannels.anki, null),
    );
    final AnkiRepository repo = _DroidRepo(settings());
    final MainDefinitionSwap done = await repo.swapMainDefinition(
      note: const AnkiNoteHandle(collection: 'com.ichi2.anki', noteId: 7),
      rawPayloadJson: payload(),
      dictionary: '乙辞典',
      onWriting: (_) {},
    );
    expect(
      (writes.single['fieldValues']! as Map<Object?, Object?>).keys,
      <String>['MainDefinition'],
    );
    expect(writes.single['clearUnspecified'], isNot(true));
    expect(writes.single['tags'], isNull);
    expect(fields['MainDefinition'], contains('乙'));
    await repo.undoMainDefinitionSwap(done);
    expect(fields, card());
  });
}

Matcher _failure(MainDefinitionSwapFailure failure) =>
    isA<MainDefinitionSwapException>().having(
      (MainDefinitionSwapException e) => e.failure,
      'failure',
      failure,
    );

/// 写请求报错时 Anki 端到底写没写。
enum _FailWrite { applied, lost }

class _Service extends AnkiConnectService with PerItemMulti {
  _Service(this.fields);

  Map<String, String>? fields;
  final List<Map<String, String>> writes = <Map<String, String>>[];
  final List<String> stored = <String>[];
  int tagCalls = 0;
  String modelName = 'Lapis';
  _FailWrite? failWrite;
  bool failReadAfterWrite = false;

  @override
  Future<String> activeProfile() async => 'User 1';

  @override
  Future<AnkiConnectNoteInfo?> noteInfo(int noteId) async {
    if (failReadAfterWrite && writes.isNotEmpty) {
      throw AnkiConnectException('timed out');
    }
    final Map<String, String>? now = fields;
    return now == null
        ? null
        : (modelName: modelName, fields: Map<String, String>.of(now));
  }

  @override
  Future<void> updateNoteFields(int noteId, Map<String, String> patch) async {
    writes.add(Map<String, String>.of(patch));
    if (failWrite != _FailWrite.lost) fields!.addAll(patch);
    if (failWrite != null) throw AnkiConnectException('timed out');
  }

  @override
  Future<void> addTags(int noteId, List<String> tags) async => tagCalls++;

  @override
  Future<bool> mediaFileExists(String filename) async => false;

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async => stored.add(filename);
}

class _ConnectRepo extends AnkiConnectRepository {
  _ConnectRepo(AnkiConnectService service, this.settings)
    : super(service: service);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

class _DroidRepo extends AnkiRepository {
  _DroidRepo(this.settings);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}
