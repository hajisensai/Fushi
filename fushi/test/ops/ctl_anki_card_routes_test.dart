import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/ctl_anki_card_routes.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';

/// 拍板台 W_Qgzh5FzV：AI 助手查找 / 修改 / 删除已有的 Anki 卡片，以及「已有就更新」。
/// 仓库是内存里的一份「Anki」，操作经进程内调用器（AI 助手的入口）执行。
class _FakeAnki extends BaseAnkiRepository {
  static const String collection = 'fake';

  final Map<int, Map<String, String>> cards = <int, Map<String, String>>{};
  bool reachable = true;
  bool forwards = false;
  bool canReadBack = true;
  int _next = 100;

  AnkiNoteHandle handle(int id) =>
      AnkiNoteHandle(collection: collection, noteId: id);

  @override
  bool get forwardsToPairedDevice => forwards;
  @override
  bool get canVerifyExistingCards => true;
  @override
  bool get canUndoOverwrite => canReadBack;
  @override
  bool get canDeleteMinedNotes => canReadBack;

  void _online() {
    if (!reachable) throw Exception('offline');
  }

  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) async => <MinedNoteRef>[
    if (reachable)
      for (final MapEntry<int, Map<String, String>> e in cards.entries)
        if (e.value['Word'] == expression)
          MinedNoteRef(note: handle(e.key), preview: expression),
  ];

  @override
  Future<bool?> probeDuplicate(String expression, String reading) async =>
      reachable
      ? cards.values.any((Map<String, String> c) => c['Word'] == expression)
      : null;

  @override
  Future<bool> isDuplicate(String expression, String reading) async =>
      await probeDuplicate(expression, reading) ?? false;

  @override
  Future<Map<String, String>?> readMinedNoteFields(AnkiNoteHandle note) async {
    _online();
    BaseAnkiRepository.requireNoteCollection(note, collection);
    final Map<String, String>? card = cards[note.noteId];
    return card == null ? null : Map<String, String>.of(card);
  }

  @override
  Future<void> writeMinedNoteFields(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async {
    _online();
    cards[note.noteId]!.addAll(fields);
  }

  @override
  Future<MinedNoteMeta?> minedNoteMeta(AnkiNoteHandle note) async =>
      const MinedNoteMeta(
        noteTypeName: 'Lapis',
        deckNames: <String>['日语'],
        tags: <String>['fushi'],
      );

  @override
  Future<bool> deleteMinedNote(AnkiNoteHandle note) async {
    BaseAnkiRepository.requireNoteCollection(note, collection);
    return cards.remove(note.noteId) != null;
  }

  Map<String, String> _render(String rawPayloadJson) {
    final Map<String, dynamic> raw =
        jsonDecode(rawPayloadJson) as Map<String, dynamic>;
    return <String, String>{
      'Word': raw['expression'] as String,
      'Meaning': raw['glossary'] as String? ?? '',
    };
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    if (!reachable) return const MineOutcome.queued();
    final int id = _next++;
    cards[id] = _render(rawPayloadJson);
    return MineOutcome.success(note: canReadBack ? handle(id) : null);
  }

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    cards[note.noteId]!.addAll(_render(rawPayloadJson));
    return MineOutcome.success(note: note);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeAnki anki;
  late OpCatalog catalog;

  setUp(() {
    anki = _FakeAnki();
    catalog = OpCatalog(
      buildAnkiCardOpsFor(
        anki: () => anki,
        lookup: (LookupQuery query) async => null,
      ),
    );
  });

  Future<OpInvocation> run(String id, Map<String, Object?> args) =>
      OpInvoker(catalog).invoke(id, args, captureUndo: true);

  /// 撤销凭据像真的一样落一趟 JSON（持久化进操作记录）。
  Future<OpUndoOutcome> undo(String id, OpInvocation done) =>
      catalog[id]!.undo!.revert(
        jsonDecode(jsonEncode(done.undo!.storagePayload))
            as Map<String, Object?>,
      );

  Map<String, Object?> ref(int id, [Map<String, Object?>? more]) =>
      <String, Object?>{
        'noteId': '$id',
        'noteCollection': _FakeAnki.collection,
        ...?more,
      };

  test('声明：改字段可撤销、不用确认；删卡不可逆、每次确认', () {
    expect(catalog['anki.note.find']!.risk, OpRisk.read);
    expect(catalog['anki.note.update']!.spec.undoable, isTrue);
    expect(catalog['anki.note.update']!.spec.needsConfirmation, isFalse);
    expect(catalog['anki.note.delete']!.spec.needsConfirmation, isTrue);
    expect(catalog['anki.note.delete']!.consentAlreadyGranted, isFalse);
    expect(catalog['anki.note.delete']!.decl.irreversibleDelete, isTrue);
    expect(catalog['anki.mine']!.spec.needsConfirmation, isTrue);
    expect(catalog['anki.mine']!.spec.undoable, isTrue);
  });

  test('查找：给出编号、牌组、标签与字段；长字段截断并点名', () async {
    anki.cards[7] = <String, String>{'Word': '猫', 'Meaning': 'x' * 30};
    final Map<String, Object?> found =
        (await run('anki.note.find', <String, Object?>{
              'expression': '猫',
              'maxFieldChars': 10,
            })).result!
            as Map<String, Object?>;
    expect(found['count'], 1);
    final Map<String, Object?> note =
        (found['notes']! as List<Object?>).single! as Map<String, Object?>;
    expect(note['noteId'], 7);
    expect(note['noteCollection'], _FakeAnki.collection);
    expect(note['decks'], <String>['日语']);
    expect(note['tags'], <String>['fushi']);
    expect(note['fields'], <String, String>{'Word': '猫', 'Meaning': 'x' * 10});
    expect(note['truncatedFields'], <String>['Meaning']);
  });

  test('查找：真没有回空表；Anki 没应答报错，不说成没有', () async {
    final Map<String, Object?> none =
        (await run('anki.note.find', <String, Object?>{
              'expression': '犬',
            })).result!
            as Map<String, Object?>;
    expect(none['count'], 0);
    anki.reachable = false;
    await expectLater(
      run('anki.note.find', <String, Object?>{'expression': '犬'}),
      throwsA(isA<CtlFailure>()),
    );
  });

  test('改字段：只动点名的；撤销写回旧值；之后又被改过就不覆盖', () async {
    anki.cards[7] = <String, String>{'Word': '猫', 'Meaning': '旧'};
    final OpInvocation done = await run(
      'anki.note.update',
      ref(7, <String, Object?>{
        'fields': <String, Object?>{'Meaning': '新'},
      }),
    );
    expect(anki.cards[7], <String, String>{'Word': '猫', 'Meaning': '新'});
    expect((done.result! as Map<String, Object?>)['changedFields'], <String>[
      'Meaning',
    ]);
    expect((await undo('anki.note.update', done)).status, OpUndoStatus.done);
    expect(anki.cards[7]!['Meaning'], '旧');

    final OpInvocation again = await run(
      'anki.note.update',
      ref(7, <String, Object?>{
        'fields': <String, Object?>{'Meaning': '新'},
      }),
    );
    anki.cards[7]!['Meaning'] = '用户自己改的';
    expect(
      (await undo('anki.note.update', again)).status,
      OpUndoStatus.superseded,
    );
    expect(anki.cards[7]!['Meaning'], '用户自己改的');
  });

  test('改字段：没有的字段、不在的卡、别的收藏都拒绝且不写', () async {
    anki.cards[7] = <String, String>{'Word': '猫', 'Meaning': '旧'};
    Future<Object?> edit(Map<String, Object?> args) =>
        run('anki.note.update', args);
    await expectLater(
      edit(
        ref(7, <String, Object?>{
          'fields': <String, Object?>{'Nope': 'x', 'Meaning': '新'},
        }),
      ),
      throwsA(isA<CtlFailure>().having((e) => e.status, 'status', 400)),
    );
    await expectLater(
      edit(
        ref(8, <String, Object?>{
          'fields': <String, Object?>{'Meaning': '新'},
        }),
      ),
      throwsA(isA<CtlFailure>().having((e) => e.status, 'status', 404)),
    );
    await expectLater(
      edit(<String, Object?>{
        'noteId': '7',
        'noteCollection': 'other',
        'fields': <String, Object?>{'Meaning': '新'},
      }),
      throwsA(isA<CtlFailure>().having((e) => e.status, 'status', 409)),
    );
    expect(anki.cards[7]!['Meaning'], '旧');
  });

  test('删卡：删掉；已经不在回 404', () async {
    anki.cards[7] = <String, String>{'Word': '猫'};
    await run('anki.note.delete', ref(7));
    expect(anki.cards, isEmpty);
    await expectLater(
      run('anki.note.delete', ref(7)),
      throwsA(isA<CtlFailure>().having((e) => e.status, 'status', 404)),
    );
  });

  Map<String, Object?> mineArgs(String glossary, {bool update = false}) =>
      <String, Object?>{
        'word': '猫',
        'reading': 'ねこ',
        'glossary': glossary,
        if (update) 'updateExisting': true,
      };

  test('新建的卡可以撤销；被编辑过就不删', () async {
    final OpInvocation done = await run('anki.mine', mineArgs('cat'));
    expect(anki.cards, hasLength(1));
    expect((await undo('anki.mine', done)).status, OpUndoStatus.done);
    expect(anki.cards, isEmpty);

    final OpInvocation edited = await run('anki.mine', mineArgs('cat'));
    anki.cards.values.single['Meaning'] = '用户补的';
    expect((await undo('anki.mine', edited)).status, OpUndoStatus.superseded);
    expect(anki.cards, hasLength(1));
  });

  test('进了待发队列 / 后端取不回卡：撤销如实报做不到', () async {
    anki.canReadBack = false;
    final OpInvocation external = await run('anki.mine', mineArgs('cat'));
    expect((await undo('anki.mine', external)).status, OpUndoStatus.failed);
    anki.reachable = false;
    final OpInvocation queued = await run('anki.mine', mineArgs('cat'));
    expect((await undo('anki.mine', queued)).status, OpUndoStatus.failed);
  });

  test('已有就更新：有一张更新它（可撤销），没有就新建，几张则拒绝', () async {
    anki.cards[7] = <String, String>{'Word': '猫', 'Meaning': '旧'};
    final OpInvocation done = await run(
      'anki.mine',
      mineArgs('cat', update: true),
    );
    expect((done.result! as Map<String, Object?>)['updatedExisting'], isTrue);
    expect(anki.cards.keys, <int>[7]);
    expect(anki.cards[7]!['Meaning'], contains('cat'));
    expect((await undo('anki.mine', done)).status, OpUndoStatus.done);
    expect(anki.cards[7]!['Meaning'], '旧');

    anki.cards.clear();
    await run('anki.mine', mineArgs('cat', update: true));
    expect(anki.cards, hasLength(1));

    anki.cards[8] = <String, String>{'Word': '猫', 'Meaning': '另一张'};
    await expectLater(
      run('anki.mine', mineArgs('dog', update: true)),
      throwsA(isA<CtlFailure>().having((e) => e.status, 'status', 409)),
    );
    expect(anki.cards[8]!['Meaning'], '另一张');
  });

  test('已有就更新：问不到 Anki 时不新建、不进队列', () async {
    anki.reachable = false;
    await expectLater(
      run('anki.mine', mineArgs('cat', update: true)),
      throwsA(isA<CtlFailure>()),
    );
    expect(anki.cards, isEmpty);
  });

  test('制卡写到配对主机时不可用：本机查不到那边的卡', () {
    anki.forwards = true;
    for (final String id in <String>[
      'anki.note.find',
      'anki.note.update',
      'anki.note.delete',
    ]) {
      expect(catalog[id]!.currentAvailability().isAvailable, isFalse);
    }
  });
}
