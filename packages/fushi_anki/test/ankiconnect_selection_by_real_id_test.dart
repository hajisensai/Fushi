import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/per_item_multi.dart';

// BUG-6819（issue #5726）：AnkiConnect 后端曾拿列表下标当牌组 / 笔记类型 id，Anki 里
// 增删一个之后刷新，选中项静默变成相邻的另一个。

/// Anki 端的牌组与笔记类型：名字 → 真实 id，清单按名字排序（同 Anki）。
class _FakeAnki {
  // 内置牌组的真实 id 恒为 1，正好等于旧存档里的第二个下标。
  final Map<String, int> decks = <String, int>{
    'Default': 1,
    'Japanese': 1700000000001,
    'Mining': 1700000000002,
  };
  final Map<String, int> models = <String, int>{
    'Basic': 1600000000001,
    'Vocab': 1600000000002,
  };
  final List<String> addedToDecks = <String>[];

  static Map<String, int> _sorted(Map<String, int> m) => <String, int>{
    for (final String k in m.keys.toList()..sort()) k: m[k]!,
  };

  late final http.Client client = MockClient((http.Request request) async {
    final Map<String, dynamic> body =
        jsonDecode(request.body) as Map<String, dynamic>;
    return http.Response.bytes(
      utf8.encode(jsonEncode(answerAnkiRequest(body, _answer))),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  });

  Object? _answer(String action, Map<String, dynamic> p) {
    switch (action) {
      case 'version':
        return 6;
      case 'deckNames':
        return _sorted(decks).keys.toList();
      case 'deckNamesAndIds':
        return _sorted(decks);
      case 'modelNames':
        return _sorted(models).keys.toList();
      case 'modelNamesAndIds':
        return _sorted(models);
      case 'modelFieldNames':
        return <String>['${p['modelName']} front', 'Back'];
      case 'getActiveProfile':
        return 'User 1';
      case 'addNote':
        addedToDecks.add((p['note'] as Map)['deckName'] as String);
        return 1800000000001;
      case 'canAddNotesWithErrorDetail':
        return <Object?>[
          for (final Object? _ in p['notes'] as List<Object?>)
            <String, Object?>{'canAdd': true, 'error': null},
        ];
    }
    throw AnkiConnectException('unsupported action');
  }
}

class _Store implements AnkiSettingsStore {
  _Store([this.json]);

  String? json;

  @override
  Future<String?> read() async => json;

  @override
  Future<void> write(String value) async => json = value;
}

AnkiConnectRepository _repo(_FakeAnki anki, _Store store) =>
    AnkiConnectRepository(
      service: AnkiConnectService(host: '127.0.0.1', client: anki.client),
      settingsStore: store,
    );

/// 旧版存档：id = 列表下标。
AnkiSettings _legacy({
  required List<String> decks,
  required String deck,
  required List<String> models,
  required String model,
}) => AnkiSettings(
  selectedDeckId: decks.indexOf(deck),
  selectedDeckName: deck,
  selectedNoteTypeId: models.indexOf(model),
  selectedNoteTypeName: model,
  availableDecks: <AnkiDeck>[
    for (int i = 0; i < decks.length; i++) AnkiDeck(id: i, name: decks[i]),
  ],
  availableNoteTypes: <AnkiNoteType>[
    for (int i = 0; i < models.length; i++)
      AnkiNoteType(
        id: i,
        name: models[i],
        fields: <String>['${models[i]} front', 'Back'],
      ),
  ],
  fieldMappings: <String, String>{'$model front': '{expression}'},
);

Future<AnkiSettings> _refresh(AnkiConnectRepository repo) async {
  expect(await repo.fetchConfiguration(), isA<AnkiFetchSuccess>());
  return repo.loadSettings();
}

Future<MineOutcome> _mine(AnkiConnectRepository repo) => repo.mineEntry(
  rawPayloadJson: jsonEncode(<String, Object?>{
    'expression': '食べる',
    'reading': 'たべる',
  }),
  context: const AnkiMiningContext(sentence: ''),
);

void main() {
  setUp(AnkiConnectRepository.resetDuplicateCheckCooldown);
  tearDown(AnkiConnectRepository.resetDuplicateCheckCooldown);

  Future<(AnkiConnectRepository, _FakeAnki)> selected() async {
    final _FakeAnki anki = _FakeAnki();
    final AnkiConnectRepository repo = _repo(anki, _Store());
    final AnkiSettings first = await _refresh(repo);
    final AnkiNoteType vocab = first.availableNoteTypes.last;
    await repo.updateSettings(
      (AnkiSettings s) => s.copyWith(
        selectedDeckId: s.availableDecks[1].id,
        selectedDeckName: s.availableDecks[1].name,
        selectedNoteTypeId: vocab.id,
        selectedNoteTypeName: vocab.name,
        fieldMappings: <String, String>{'Vocab front': '{expression}'},
      ),
    );
    return (repo, anki);
  }

  test('Anki 里增删牌组与笔记类型后刷新，选中项与字段映射不变，卡进原牌组', () async {
    final (AnkiConnectRepository repo, _FakeAnki anki) = await selected();

    anki.decks['English'] = 1700000000003;
    anki.models['Cloze'] = 1600000000003;
    AnkiSettings s = await _refresh(repo);
    expect(s.selectedDeckName, 'Japanese');
    expect(s.selectedDeckId, 1700000000001);
    expect(s.selectedNoteTypeName, 'Vocab');
    expect(s.selectedNoteTypeId, 1600000000002);
    expect(s.fieldMappings['Vocab front'], '{expression}');

    anki.decks
      ..remove('English')
      ..remove('Default');
    anki.models.remove('Basic');
    s = await _refresh(repo);
    expect(s.selectedDeckName, 'Japanese');
    expect(s.selectedNoteTypeName, 'Vocab');

    expect((await _mine(repo)).deckName, 'Japanese');
    expect(anki.addedToDecks, <String>['Japanese']);
  });

  test('Anki 里给选中的牌组改名后刷新，跟着真实 id 走', () async {
    final (AnkiConnectRepository repo, _FakeAnki anki) = await selected();
    anki.decks['Nihongo'] = anki.decks.remove('Japanese')!;
    expect((await _refresh(repo)).selectedDeckName, 'Nihongo');
  });

  test('选中内置牌组（真实 id 1）再给它改名，刷新后仍是它', () async {
    final (AnkiConnectRepository repo, _FakeAnki anki) = await selected();
    await repo.updateSettings(
      (AnkiSettings s) =>
          s.copyWith(selectedDeckId: 1, selectedDeckName: 'Default'),
    );
    anki.decks['Zatsu'] = anki.decks.remove('Default')!;
    expect((await _refresh(repo)).selectedDeckName, 'Zatsu');
  });

  group('旧存档（id 是列表下标）', () {
    final AnkiSettings legacy = _legacy(
      decks: <String>['Default', 'Japanese', 'Mining'],
      deck: 'Japanese',
      models: <String>['Basic', 'Vocab'],
      model: 'Vocab',
    );

    test('第一次刷新按名字对回，不命中真实 id 为 1 的内置牌组', () async {
      final _FakeAnki anki = _FakeAnki()..decks['English'] = 1700000000003;
      final AnkiSettings s = await _refresh(
        _repo(anki, _Store(jsonEncode(legacy.toJson()))),
      );
      expect(s.selectedDeckName, 'Japanese');
      expect(s.selectedDeckId, 1700000000001);
      expect(s.selectedNoteTypeName, 'Vocab');
      expect(s.selectedNoteTypeId, 1600000000002);
      expect(s.fieldMappings['Vocab front'], '{expression}');
    });

    test('只有 id 没有名字：先从旧清单取名字再对回', () async {
      final Map<String, dynamic> json = legacy.toJson()
        ..remove('selectedDeckName')
        ..remove('selectedNoteTypeName');
      final AnkiSettings s = await _refresh(
        _repo(_FakeAnki(), _Store(jsonEncode(json))),
      );
      expect(s.selectedDeckName, 'Japanese');
      expect(s.selectedNoteTypeName, 'Vocab');
    });

    test('选中的牌组已在 Anki 删掉：不把下标 1 当成内置牌组', () async {
      final _FakeAnki anki = _FakeAnki()..decks.remove('Japanese');
      final AnkiSettings s = await _refresh(
        _repo(anki, _Store(jsonEncode(legacy.toJson()))),
      );
      expect(s.selectedDeckName, 'Mining');
    });

    test('没刷新之前照常制卡进原牌组', () async {
      final _FakeAnki anki = _FakeAnki();
      final MineOutcome outcome = await _mine(
        _repo(anki, _Store(jsonEncode(legacy.toJson()))),
      );
      expect(outcome.result, MineResult.success);
      expect(anki.addedToDecks, <String>['Japanese']);
    });
  });

  // 清单全局一份、选中项随 Profile 走：刷新后切到旧 Profile，快照里仍是下标。
  group('旧 Profile 快照叠在已刷新的清单上', () {
    AnkiSettings overlay(String deck, int index) =>
        AnkiSettings.fromJson(<String, dynamic>{
          'selectedDeckId': index,
          'selectedDeckName': deck,
          'availableDecks': <Object?>[
            <String, Object?>{'id': 1, 'name': 'Default'},
            <String, Object?>{'id': 1700000000001, 'name': 'Japanese'},
          ],
        });

    test('下标撞上内置牌组的 id：按名字对回真实 id', () {
      expect(overlay('Japanese', 1).selectedDeckId, 1700000000001);
      expect(overlay('Japanese', 2).selectedDeckId, 1700000000001);
    });

    test('名字已不在清单里：视为未选中，而不是选中内置牌组', () {
      final AnkiSettings s = overlay('Gone', 1);
      expect(s.selectedDeckId, isNull);
      expect(s.isConfigured, isFalse);
    });

    test('真实 id 命中但牌组改过名：信 id', () {
      expect(overlay('Old name', 1700000000001).selectedDeckId, 1700000000001);
    });
  });
}
