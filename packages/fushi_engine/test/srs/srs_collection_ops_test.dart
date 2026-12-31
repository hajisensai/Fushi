// 远程复习库的操作目录（srs_collection_ops.dart）的守卫。
//
// 「远程这边到底支持什么」现在由类型回答：页面拿的是窄接口 SrsCollection，主机分派表对 SrsCollectionOp 穷举
// （缺一臂编译不过）。这里守类型管不到的四件事：
// 1. 主机分派表每一臂绑的是它自己那个操作（绑错了类型上也过得去）；
// 2. 线上的名字只增不改：存量的操作名与读 / 写分类冻结在下面这张表里；
// 3. 请求经目录编码再解码得到原请求（两端共用同一份编解码，对不上就是目录写错了）；
// 4. 线格式金样：每个操作的请求键名、目录自己定形状的回包，逐字节钉成字面量（两端共用编解码，所以「编码再
//    解码」的往返测不出改键名——金样才测得出）。领域类型定形状的回包由真主机回包的骨架钉住
//    （srs_remote_store_test.dart「回包骨架」）。改金样 = 换代（srs_remote_generation.dart）。
import 'dart:convert';

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

/// 线上的操作名 → 是不是写操作。冻结：只许往目录里加新名字，这里的一个都不能少、不能改名、不能换读写分类
/// （同代的另一端按这些名字说话；要改就换代）。
const Map<String, bool> _frozen = <String, bool>{
  'hello': false,
  'rwkvStart': false,
  'dayContext': false,
  'deckTree': false,
  'deckSummaries': false,
  'limitUnitLegacyDecks': false,
  'todayReviewSummary': false,
  'dueCost': false,
  'deckSummary': false,
  'studyState': false,
  'cardRow': false,
  'cardRows': false,
  'cardsOfNote': false,
  'cardDetail': false,
  'renderCard': false,
  'preview': false,
  'notes': false,
  'noteTypeRefs': false,
  'allNoteTypeRefs': false,
  'noteTypeViews': false,
  'history': false,
  'entityEdits': false,
  'expandFields': false,
  'syncConflicts': false,
  'instantDueCardIds': false,
  'instantRecallNow': false,
  'instantRecallAt': false,
  'previewNoteTypeChange': false,
  'editHistory': false,
  'canonicalIds': false,
  'deviceNames': false,
  'noteIdsOfType': false,
  'sourceTypeOf': false,
  'noteStates': false,
  'trash': false,
  'browseCommand': false,
  'answerAndStudy': true,
  'undo': true,
  'resetCard': true,
  'resetCardWithReceipt': true,
  'resetCards': true,
  'setDueDays': true,
  'extendTodayLimits': true,
  'changeNoteType': true,
  'migrateLegacyLapis': true,
  'rescheduleDeck': true,
  'createNote': true,
  'updateNote': true,
  'deleteNote': true,
  'restoreNote': true,
  'setSuspended': true,
  'buryUntil': true,
  'setFlag': true,
  'moveCard': true,
  'editFields': true,
  'editFieldsBatch': true,
  'editFieldsUndoable': true,
  'revertEdits': true,
  'writeEdits': true,
};

const SrsCustomStudy _custom = SrsCustomStudy(
  mode: SrsCustomStudyMode.filter,
  sinceMs: 7,
  days: 2,
  limit: 30,
  states: <SrsCustomStudyState>{SrsCustomStudyState.due},
  tags: <String>['t'],
  source: 'book::k',
  notes: <String>['n1', 'n2'],
);
const String _customJson =
    '{"mode":"filter","since":7,"days":2,"limit":30,"states":["due"],"tags":["t"],"source":"book::k","notes":["n1","n2"]}';

const SrsNoteTypeChangeRequest _typeChange = (
  noteIds: <String>['n1'],
  targetTypeId: 't',
  fieldMap: <String, String?>{'a': 'b', 'c': null},
  templateMap: <String, String?>{'x': 'y'},
);
const String _typeChangeJson =
    '{"notes":["n1"],"target":"t","fieldMap":{"a":"b","c":null},"templateMap":{"x":"y"}}';

const List<SrsFieldChange> _changes = <SrsFieldChange>[
  SrsFieldChange(SrsEntityKind.note, 'n1', 'f/x', 'v'),
];
const String _changesJson = '{"changes":[["note","n1","f/x","v"]]}';

/// 线格式金样（请求）：每个操作一份带齐可选字段的请求 → 请求体 `args` 的字面量。对目录穷举（加了操作不在这里
/// 给金样编译不过）；改了键名 / 形状这里就红——那是换代（`kSrsRemoteWireGeneration`），不是随手改。
(Map<String, Object?>, String) _requestGolden(
  SrsCollectionOp<Object?, Object?> op,
) => switch (op) {
  SrsCollectionOp.hello => (SrsCollectionOp.hello.encodeRequest(null), '{}'),
  SrsCollectionOp.rwkvStart => (
    SrsCollectionOp.rwkvStart.encodeRequest(true),
    '{"force":true}',
  ),
  SrsCollectionOp.dayContext => (
    SrsCollectionOp.dayContext.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.deckTree => (
    SrsCollectionOp.deckTree.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.deckSummaries => (
    SrsCollectionOp.deckSummaries.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.limitUnitLegacyDecks => (
    SrsCollectionOp.limitUnitLegacyDecks.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.todayReviewSummary => (
    SrsCollectionOp.todayReviewSummary.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.dueCost => (
    SrsCollectionOp.dueCost.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.deckSummary => (
    SrsCollectionOp.deckSummary.encodeRequest('d'),
    '{"deck":"d"}',
  ),
  SrsCollectionOp.studyState => (
    SrsCollectionOp.studyState.encodeRequest((
      deck: 'd',
      exclude: <String>{'a'},
      custom: _custom,
    )),
    '{"deck":"d","exclude":["a"],"custom":$_customJson}',
  ),
  SrsCollectionOp.cardRow => (
    SrsCollectionOp.cardRow.encodeRequest('c'),
    '{"card":"c"}',
  ),
  SrsCollectionOp.cardRows => (
    SrsCollectionOp.cardRows.encodeRequest(<String>['c']),
    '{"cards":["c"]}',
  ),
  SrsCollectionOp.cardsOfNote => (
    SrsCollectionOp.cardsOfNote.encodeRequest('n'),
    '{"note":"n"}',
  ),
  SrsCollectionOp.cardDetail => (
    SrsCollectionOp.cardDetail.encodeRequest('c'),
    '{"card":"c"}',
  ),
  SrsCollectionOp.renderCard => (
    SrsCollectionOp.renderCard.encodeRequest((
      card: 'c',
      tts: const SrsCardTtsOptions.review(templateTags: false),
    )),
    '{"card":"c","tts":{"tags":false,"fill":true}}',
  ),
  SrsCollectionOp.preview => (
    SrsCollectionOp.preview.encodeRequest('c'),
    '{"card":"c"}',
  ),
  SrsCollectionOp.notes => (
    SrsCollectionOp.notes.encodeRequest(<String>['n']),
    '{"ids":["n"]}',
  ),
  SrsCollectionOp.noteTypeRefs => (
    SrsCollectionOp.noteTypeRefs.encodeRequest(<String>['t']),
    '{"ids":["t"]}',
  ),
  SrsCollectionOp.allNoteTypeRefs => (
    SrsCollectionOp.allNoteTypeRefs.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.noteTypeViews => (
    SrsCollectionOp.noteTypeViews.encodeRequest(<String>['t']),
    '{"ids":["t"]}',
  ),
  SrsCollectionOp.history => (
    SrsCollectionOp.history.encodeRequest('c'),
    '{"card":"c"}',
  ),
  SrsCollectionOp.entityEdits => (
    SrsCollectionOp.entityEdits.encodeRequest((
      kind: SrsEntityKind.noteType,
      id: 't',
    )),
    '{"kind":"notetype","id":"t"}',
  ),
  SrsCollectionOp.expandFields => (
    SrsCollectionOp.expandFields.encodeRequest((
      fields: <String, String>{'f': 'v'},
      dropMissing: true,
    )),
    '{"fields":{"f":"v"},"dropMissing":true}',
  ),
  SrsCollectionOp.syncConflicts => (
    SrsCollectionOp.syncConflicts.encodeRequest((
      kind: SrsEntityKind.deck,
      id: 'd',
    )),
    '{"entityKind":"deck","entityId":"d"}',
  ),
  SrsCollectionOp.instantDueCardIds => (
    SrsCollectionOp.instantDueCardIds.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.instantRecallNow => (
    SrsCollectionOp.instantRecallNow.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.instantRecallAt => (
    SrsCollectionOp.instantRecallAt.encodeRequest((
      cardId: 'c',
      atMs: <int>[1, 2],
    )),
    '{"cardId":"c","at":[1,2]}',
  ),
  SrsCollectionOp.previewNoteTypeChange => (
    SrsCollectionOp.previewNoteTypeChange.encodeRequest(_typeChange),
    _typeChangeJson,
  ),
  SrsCollectionOp.editHistory => (
    SrsCollectionOp.editHistory.encodeRequest((
      kind: SrsEntityKind.card,
      id: 'c',
    )),
    '{"kind":"card","id":"c"}',
  ),
  SrsCollectionOp.canonicalIds => (
    SrsCollectionOp.canonicalIds.encodeRequest(<String>['x']),
    '{"ids":["x"]}',
  ),
  SrsCollectionOp.deviceNames => (
    SrsCollectionOp.deviceNames.encodeRequest(null),
    '{}',
  ),
  SrsCollectionOp.noteIdsOfType => (
    SrsCollectionOp.noteIdsOfType.encodeRequest((type: 't', limit: 5)),
    '{"type":"t","limit":5}',
  ),
  SrsCollectionOp.sourceTypeOf => (
    SrsCollectionOp.sourceTypeOf.encodeRequest(<String>['n1', 'n2']),
    '{"ids":["n1","n2"]}',
  ),
  SrsCollectionOp.noteStates => (
    SrsCollectionOp.noteStates.encodeRequest(<String>['n1', 'n2']),
    '{"ids":["n1","n2"]}',
  ),
  SrsCollectionOp.trash => (
    SrsCollectionOp.trash.encodeRequest((
      ids: <String>['n1'],
      limit: 5,
      offset: 2,
    )),
    '{"ids":["n1"],"limit":5,"offset":2}',
  ),
  SrsCollectionOp.browseCommand => (
    SrsCollectionOp.browseCommand.encodeRequest((
      op: SrsKernelOp.browseClose,
      args: <String, Object?>{'session': 3},
    )),
    '{"request":{"session":3,"op":"browse_close"}}',
  ),
  SrsCollectionOp.answerAndStudy => (
    SrsCollectionOp.answerAndStudy.encodeRequest((
      card: 'c',
      rating: 3,
      durationMs: 1200,
      questionMs: 800,
      deck: 'd',
      custom: _custom,
      checkBase: true,
      base: 'l0',
    )),
    '{"card":"c","rating":3,"durationMs":1200,"questionMs":800,"deck":"d",'
        '"custom":$_customJson,'
        '"checkBase":true,"base":"l0"}',
  ),
  SrsCollectionOp.undo => (
    SrsCollectionOp.undo.encodeRequest((card: 'c', log: 'l')),
    '{"card":"c","log":"l"}',
  ),
  SrsCollectionOp.resetCard => (
    SrsCollectionOp.resetCard.encodeRequest('c'),
    '{"card":"c"}',
  ),
  SrsCollectionOp.resetCardWithReceipt => (
    SrsCollectionOp.resetCardWithReceipt.encodeRequest('c'),
    '{"card":"c"}',
  ),
  SrsCollectionOp.resetCards => (
    SrsCollectionOp.resetCards.encodeRequest(<String>['c']),
    '{"cards":["c"]}',
  ),
  SrsCollectionOp.setDueDays => (
    SrsCollectionOp.setDueDays.encodeRequest(<String, int>{'c': 4}),
    '{"days":{"c":4}}',
  ),
  SrsCollectionOp.extendTodayLimits => (
    SrsCollectionOp.extendTodayLimits.encodeRequest((
      deck: 'd',
      newCards: 5,
      reviews: 6,
    )),
    '{"deck":"d","newCards":5,"reviews":6}',
  ),
  SrsCollectionOp.changeNoteType => (
    SrsCollectionOp.changeNoteType.encodeRequest(_typeChange),
    _typeChangeJson,
  ),
  SrsCollectionOp.migrateLegacyLapis => (
    SrsCollectionOp.migrateLegacyLapis.encodeRequest((
      source: 's',
      notes: <String>['n'],
      deck: 'd',
    )),
    '{"source":"s","notes":["n"],"deck":"d"}',
  ),
  SrsCollectionOp.rescheduleDeck => (
    SrsCollectionOp.rescheduleDeck.encodeRequest('d'),
    '{"deck":"d"}',
  ),
  SrsCollectionOp.createNote => (
    SrsCollectionOp.createNote.encodeRequest((
      type: 't',
      fields: <String, String>{'f': 'v'},
      deck: 'd',
      tags: <String>['g'],
      source: const SrsSourceRef(SrsSourceKind.web, <String, Object?>{
        'url': 'u',
      }),
      guid: 'gu',
      createdAt: 9,
    )),
    '{"type":"t","fields":{"f":"v"},"deck":"d","tags":["g"],'
        '"source":{"kind":"web","url":"u"},"guid":"gu","createdAt":9}',
  ),
  SrsCollectionOp.updateNote => (
    SrsCollectionOp.updateNote.encodeRequest((
      note: 'n',
      fields: <String, String>{'f': 'v'},
      tags: <String>['g'],
    )),
    '{"note":"n","fields":{"f":"v"},"tags":["g"]}',
  ),
  SrsCollectionOp.deleteNote => (
    SrsCollectionOp.deleteNote.encodeRequest('n'),
    '{"note":"n"}',
  ),
  SrsCollectionOp.restoreNote => (
    SrsCollectionOp.restoreNote.encodeRequest('n'),
    '{"note":"n"}',
  ),
  SrsCollectionOp.setSuspended => (
    SrsCollectionOp.setSuspended.encodeRequest((card: 'c', value: true)),
    '{"card":"c","value":true}',
  ),
  SrsCollectionOp.buryUntil => (
    SrsCollectionOp.buryUntil.encodeRequest((card: 'c', day: 8)),
    '{"card":"c","day":8}',
  ),
  SrsCollectionOp.setFlag => (
    SrsCollectionOp.setFlag.encodeRequest((card: 'c', flag: 2)),
    '{"card":"c","flag":2}',
  ),
  SrsCollectionOp.moveCard => (
    SrsCollectionOp.moveCard.encodeRequest((card: 'c', deck: 'd')),
    '{"card":"c","deck":"d"}',
  ),
  SrsCollectionOp.editFields => (
    SrsCollectionOp.editFields.encodeRequest((
      kind: SrsEntityKind.note,
      id: 'n',
      values: <String, Object?>{'f/x': 'v'},
      machine: true,
    )),
    '{"kind":"note","id":"n","values":{"f/x":"v"},"machine":true}',
  ),
  SrsCollectionOp.editFieldsBatch => (
    SrsCollectionOp.editFieldsBatch.encodeRequest(_changes),
    _changesJson,
  ),
  SrsCollectionOp.editFieldsUndoable => (
    SrsCollectionOp.editFieldsUndoable.encodeRequest(_changes),
    _changesJson,
  ),
  SrsCollectionOp.revertEdits => (
    SrsCollectionOp.revertEdits.encodeRequest(
      const SrsEditUndo(<SrsEditUndoItem>[
        SrsEditUndoItem(
          kind: SrsEntityKind.note,
          entityId: 'n',
          key: 'f/x',
          before: 'a',
          after: 'b',
          writer: 'dev',
          seq: 3,
        ),
      ]),
    ),
    '{"undo":[$_undoItemJson]}',
  ),
  SrsCollectionOp.writeEdits => (
    SrsCollectionOp.writeEdits.encodeRequest(const <SrsEditSpec>[
      SrsEditSpec(SrsEntityKind.deck, 'd', 'name', 'N'),
    ]),
    '{"specs":[["deck","d","name","N"]]}',
  ),
  SrsCollectionOp.undoLogs => (
    SrsCollectionOp.undoLogs.encodeRequest(<(String, String)>[('c', 'l')]),
    '{"logs":[["c","l"]]}',
  ),
  SrsCollectionOp.resetDeckParams => (
    SrsCollectionOp.resetDeckParams.encodeRequest('d'),
    '{"deck":"d"}',
  ),
};

const String _undoItemJson =
    '{"k":"note","e":"n","f":"f/x","b":"a","a":"b","w":"dev","s":3}';

/// 内核视图在线上的样子：`{id, e, v, f?}`（`e` 修改记录、`v` 内核算好的那一项原样、`f` 只有笔记带）。
const String _kernelViewsJson =
    '[{"id":"n1","e":[["{\\"k\\":1}",7],["{}",null]],"v":{"x":1},"f":{"f1":"a"}},'
    '{"id":"d1","e":[],"v":{}}]';

/// 线格式金样（回包）：形状由目录 / 线格式层自己定的操作，给回包 `result` 的字面量；null = 形状是领域类型的
/// （见测试里的说明）。对目录穷举。
List<String>? _resultGoldens(
  SrsCollectionOp<Object?, Object?> op,
) => switch (op) {
  SrsCollectionOp.hello ||
  SrsCollectionOp.rwkvStart ||
  SrsCollectionOp.resetCard ||
  SrsCollectionOp.changeNoteType ||
  SrsCollectionOp.updateNote ||
  SrsCollectionOp.deleteNote ||
  SrsCollectionOp.restoreNote ||
  SrsCollectionOp.setSuspended ||
  SrsCollectionOp.buryUntil ||
  SrsCollectionOp.setFlag ||
  SrsCollectionOp.moveCard ||
  SrsCollectionOp.resetDeckParams => <String>['null'],
  SrsCollectionOp.deckTree ||
  SrsCollectionOp.notes ||
  SrsCollectionOp.noteTypeViews => <String>[_kernelViewsJson, '[]'],
  SrsCollectionOp.noteTypeRefs ||
  SrsCollectionOp.allNoteTypeRefs => <String>['[{"id":"t","tag":"g"}]'],
  // BUG-5940：预演只有卡片计数，不再逐条笔记带新字段值过线。
  SrsCollectionOp.previewNoteTypeChange => <String>[
    '{"from":{"id":"a","tag":"g"},"to":{"id":"b","tag":"h"},"linked":1,"dropped":2}',
  ],
  SrsCollectionOp.sourceTypeOf => <String>[
    '{"type":{"id":"t","tag":"g"}}',
    '{"mixed":true}',
    '{"missing":"n"}',
  ],
  // BUG-6013：只读笔记缓存行的几项，不带正文与修改记录。
  SrsCollectionOp.noteStates => <String>[
    '{"n":{"type":"t","tags":["a"],"deletedAt":null,"createdAt":5}}',
    '{"n":{"type":"t","tags":[],"deletedAt":7,"createdAt":5}}',
    '{}',
  ],
  SrsCollectionOp.trash => <String>[
    '{"n":7,"notes":[{"id":"n","type":"t","deck":"d","deletedAt":5,'
        '"label":"猫","media":true,"pending":false},{"id":"m","type":"t",'
        '"deck":null,"deletedAt":4,"label":"","media":false,"pending":true}]}',
    '{"n":0,"notes":[]}',
  ],
  SrsCollectionOp.limitUnitLegacyDecks ||
  SrsCollectionOp.canonicalIds ||
  SrsCollectionOp.noteIdsOfType => <String>['["a","b"]'],
  SrsCollectionOp.instantDueCardIds => <String>['null', '["c"]'],
  SrsCollectionOp.instantRecallNow => <String>['null', '{"c":0.42}'],
  SrsCollectionOp.instantRecallAt => <String>['null', '[0.9,0.42]'],
  SrsCollectionOp.expandFields ||
  SrsCollectionOp.deviceNames => <String>['{"a":"b"}'],
  SrsCollectionOp.entityEdits => <String>['[["{}",5],["{\\"k\\":1}",null]]'],
  SrsCollectionOp.resetCardWithReceipt => <String>['"l"', 'null'],
  SrsCollectionOp.undo => <String>['true', 'false'],
  SrsCollectionOp.migrateLegacyLapis ||
  SrsCollectionOp.rescheduleDeck ||
  SrsCollectionOp.undoLogs => <String>['2'],
  SrsCollectionOp.createNote => <String>['"n"'],
  SrsCollectionOp.extendTodayLimits => <String>['{"n":3,"r":4}'],
  SrsCollectionOp.editFieldsUndoable => <String>['[$_undoItemJson]', '[]'],
  SrsCollectionOp.editHistory => <String>[
    '[{"key":"f/x","value":{"a":1},"writer":"w","device":"d","at":42,'
        '"machine":true,"tagAdded":"t","purged":true}]',
  ],
  SrsCollectionOp.dayContext ||
  SrsCollectionOp.deckSummaries ||
  SrsCollectionOp.todayReviewSummary ||
  SrsCollectionOp.dueCost ||
  SrsCollectionOp.deckSummary ||
  SrsCollectionOp.studyState ||
  SrsCollectionOp.cardRow ||
  SrsCollectionOp.cardRows ||
  SrsCollectionOp.cardsOfNote ||
  SrsCollectionOp.cardDetail ||
  SrsCollectionOp.renderCard ||
  SrsCollectionOp.preview ||
  SrsCollectionOp.history ||
  SrsCollectionOp.syncConflicts ||
  SrsCollectionOp.browseCommand ||
  SrsCollectionOp.answerAndStudy ||
  SrsCollectionOp.resetCards ||
  SrsCollectionOp.setDueDays ||
  SrsCollectionOp.editFields ||
  SrsCollectionOp.editFieldsBatch ||
  SrsCollectionOp.revertEdits ||
  SrsCollectionOp.writeEdits => null,
};

void main() {
  test('撤销回包不明确时拒绝解码，不能视为已处理', () {
    for (final Object? invalid in <Object?>[null, 'false', 0]) {
      expect(
        () => SrsCollectionOp.undo.decodeResult(invalid),
        throwsA(isA<SrsRemoteWireError>()),
      );
      expect(
        () => SrsCollectionOp.revertEdits.decodeResult(invalid),
        throwsA(isA<SrsRemoteWireError>()),
      );
    }
    expect(
      () => SrsCollectionOp.revertEdits.decodeResult(<String, Object?>{
        'reverted': 0,
        'kept': <Object?>[null],
      }),
      throwsA(isA<SrsRemoteWireError>()),
    );
  });

  test('主机分派表：每个操作绑的处理函数就是它自己的', () {
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values) {
      expect(
        SrsRemoteStoreService.debugHandlerOpOf(op),
        same(op),
        reason: op.name,
      );
    }
  });

  test('线上的名字只增不改：存量操作名与读写分类都在', () {
    final Map<String, bool> now = <String, bool>{
      for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values)
        op.wire: op.write,
    };
    expect(now.length, SrsCollectionOp.values.length, reason: '线上的名字不能重复');
    for (final MapEntry<String, bool> e in _frozen.entries) {
      expect(now[e.key], e.value, reason: e.key);
    }
    expect(SrsCollectionOp.wireNames, now.keys.toList());
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values) {
      expect(SrsCollectionOp.tryParse(op.wire), same(op));
    }
    expect(SrsCollectionOp.tryParse('sync2Command'), isNull);
    expect(SrsCollectionOp.tryParse(null), isNull);
  });

  test('线格式金样·请求：每个操作带齐可选字段的请求逐字节等于金样，解码再编码不变', () {
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values) {
      final (Map<String, Object?> encoded, String golden) = _requestGolden(op);
      expect(jsonEncode(encoded), golden, reason: op.name);
      // 主机那一侧：金样解得开，解出来的请求再编码还是它（键名两端同一份）。
      final Object? decoded = (op as dynamic).decodeRequest(
        (jsonDecode(golden) as Map).cast<String, Object?>(),
      );
      expect(
        jsonEncode((op as dynamic).encodeRequest(decoded)),
        golden,
        reason: '${op.name}（解码再编码）',
      );
    }
  });

  test('线格式金样·回包：形状由目录自己定的操作，金样解码再编码逐字节不变', () {
    int pinned = 0;
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values) {
      final List<String>? goldens = _resultGoldens(op);
      // null = 回包形状是领域类型自己的 toJson / 要牌组树才解得开：由真主机回包的骨架金样钉住
      // （srs_remote_store_test.dart「回包骨架」）。
      if (goldens == null) continue;
      pinned++;
      for (final String golden in goldens) {
        final Object? decoded = (op as dynamic).decodeResult(
          jsonDecode(golden),
        );
        expect(
          jsonEncode((op as dynamic).encodeResult(decoded)),
          golden,
          reason: op.name,
        );
      }
    }
    expect(pinned, greaterThan(30));
  });

  test('请求编码再解码得到原请求', () {
    expect(
      SrsCollectionOp.cardRow.decodeRequest(
        SrsCollectionOp.cardRow.encodeRequest('c1'),
      ),
      'c1',
    );
    final SrsStudyQuery study = SrsCollectionOp.studyState.decodeRequest(
      SrsCollectionOp.studyState.encodeRequest((
        deck: 'd',
        exclude: <String>{'a', 'b'},
        custom: null,
      )),
    );
    expect(study.deck, 'd');
    expect(study.exclude, <String>{'a', 'b'});
    expect(study.custom, isNull);

    final SrsAnswerRequest answer = SrsCollectionOp.answerAndStudy
        .decodeRequest(
          SrsCollectionOp.answerAndStudy.encodeRequest((
            card: 'c',
            rating: 3,
            durationMs: 1200,
            questionMs: 700,
            deck: null,
            custom: null,
            checkBase: true,
            base: null,
          )),
        );
    expect(answer.card, 'c');
    expect(answer.rating, 3);
    expect(answer.durationMs, 1200);
    expect(answer.questionMs, 700);
    // 「核对基准，且基准是『还没有日志』」与「不核对」是两回事。
    expect(answer.checkBase, isTrue);
    expect(answer.base, isNull);
    expect(
      SrsCollectionOp.answerAndStudy.encodeRequest((
        card: 'c',
        rating: 3,
        durationMs: 0,
        questionMs: null,
        deck: null,
        custom: null,
        checkBase: false,
        base: null,
      )).keys,
      isNot(anyOf(contains('checkBase'), contains('questionMs'))),
    );
    // 旧客户端不发翻面前用时：解出来是 null（没记），不是 0。
    expect(
      SrsCollectionOp.answerAndStudy.decodeRequest(<String, Object?>{
        'card': 'c',
        'rating': 3,
        'durationMs': 900,
      }).questionMs,
      isNull,
    );

    final SrsNoteTypeChangeRequest change = SrsCollectionOp.changeNoteType
        .decodeRequest(
          SrsCollectionOp.changeNoteType.encodeRequest((
            noteIds: <String>['n1'],
            targetTypeId: 't',
            fieldMap: <String, String?>{'a': 'b', 'c': null},
            templateMap: <String, String?>{},
          )),
        );
    expect(change.noteIds, <String>['n1']);
    expect(change.fieldMap, <String, String?>{'a': 'b', 'c': null});

    expect(
      SrsCollectionOp.syncConflicts.decodeRequest(
        SrsCollectionOp.syncConflicts.encodeRequest(null),
      ),
      isNull,
    );
    final SrsEntityRef? one = SrsCollectionOp.syncConflicts.decodeRequest(
      SrsCollectionOp.syncConflicts.encodeRequest((
        kind: SrsEntityKind.deck,
        id: 'd1',
      )),
    );
    expect(one, (kind: SrsEntityKind.deck, id: 'd1'));

    final List<SrsFieldChange> changes = SrsCollectionOp.editFieldsBatch
        .decodeRequest(
          SrsCollectionOp.editFieldsBatch.encodeRequest(<SrsFieldChange>[
            const SrsFieldChange(SrsEntityKind.note, 'n1', 'f/x', 'v'),
          ]),
        );
    expect(changes.single.kind, SrsEntityKind.note);
    expect(changes.single.entityId, 'n1');
    expect(changes.single.key, 'f/x');
    expect(changes.single.value, 'v');
  });

  test('请求里的不可信内容在解码时就被拒', () {
    Matcher badRequest() => throwsA(
      isA<SrsRemoteStoreError>().having(
        (SrsRemoteStoreError e) => e.code,
        'code',
        SrsRemoteStoreError.badRequest,
      ),
    );
    // profile 级设置实体远程不能点名。
    expect(
      () => SrsCollectionOp.entityEdits.decodeRequest(<String, Object?>{
        'kind': SrsEntityKind.profile.wire,
        'id': 'x',
      }),
      badRequest(),
    );
    expect(
      () => SrsCollectionOp.editFieldsBatch.decodeRequest(<String, Object?>{
        'changes': <Object?>[
          <Object?>[SrsEntityKind.profile.wire, 'x', 'k', 1],
        ],
      }),
      badRequest(),
    );
    // 身份记录远程不开。
    expect(
      () => SrsCollectionOp.writeEdits.decodeRequest(<String, Object?>{
        'specs': <Object?>[],
        'records': <Object?>[<String, Object?>{}],
      }),
      badRequest(),
    );
    expect(
      SrsCollectionOp.writeEdits.decodeRequest(<String, Object?>{
        'specs': <Object?>[],
        'records': <Object?>[],
      }),
      isEmpty,
    );
    // 浏览命令只放行内核目录里的浏览会话命令。
    for (final String kernelOp in <String>['apply', 'seal_file', 'nope']) {
      expect(
        () => SrsCollectionOp.browseCommand.decodeRequest(<String, Object?>{
          'request': <String, Object?>{'op': kernelOp},
        }),
        badRequest(),
        reason: kernelOp,
      );
    }
    // 一次归一的条数有上限。
    expect(
      () => SrsCollectionOp.canonicalIds.decodeRequest(<String, Object?>{
        'ids': List<String>.filled(100000, 'x'),
      }),
      badRequest(),
    );
    expect(
      () => SrsCollectionOp.noteStates.decodeRequest(<String, Object?>{
        'ids': List<String>.filled(100000, 'x'),
      }),
      badRequest(),
    );
    // BUG-6013：一次物化的笔记视图有上限（与本机 notes() 同一个 kSrsNoteViewsMax）；按不同的 ID 计。
    final List<String> views = <String>[
      for (int i = 0; i <= kSrsNoteViewsMax; i++) 'n$i',
    ];
    expect(
      () =>
          SrsCollectionOp.notes.decodeRequest(<String, Object?>{'ids': views}),
      badRequest(),
    );
    expect(
      SrsCollectionOp.notes.decodeRequest(<String, Object?>{
        'ids': <String>[...views.sublist(1), 'n1'],
      }),
      hasLength(kSrsNoteViewsMax + 1),
    );
    for (final Map<String, Object?> page in <Map<String, Object?>>[
      <String, Object?>{'limit': 0},
      <String, Object?>{'limit': kSrsNoteViewsMax + 1},
      <String, Object?>{'offset': -1},
      <String, Object?>{'ids': views},
    ]) {
      expect(
        () => SrsCollectionOp.trash.decodeRequest(page),
        badRequest(),
        reason: '$page',
      );
    }
  });

  test('解码要用牌组树的操作：不给树直接报错，不悄悄解成别的', () {
    final List<SrsCollectionOp<Object?, Object?>> inTree =
        <SrsCollectionOp<Object?, Object?>>[
          for (final SrsCollectionOp<Object?, Object?> op
              in SrsCollectionOp.values)
            if (op.needsTree) op,
        ];
    expect(inTree, <SrsCollectionOp<Object?, Object?>>[
      SrsCollectionOp.deckSummaries,
      SrsCollectionOp.deckSummary,
      SrsCollectionOp.studyState,
      SrsCollectionOp.answerAndStudy,
    ]);
    for (final SrsCollectionOp<Object?, Object?> op in inTree) {
      expect(() => op.decodeResult(null), throwsStateError, reason: op.name);
    }
  });

  test('修改历史的一条：线格式与内核 history 命令的键互逆', () {
    final Map<String, Object?> kernel = <String, Object?>{
      'key': 'f/x',
      'value': <String, Object?>{'a': 1},
      'writer': 'w',
      'device': 'd',
      'at': 42,
      'machine': true,
      'tagAdded': 't',
      'purged': true,
    };
    final Object? wire = SrsCollectionOp.editHistory.encodeResult(
      SrsRemoteWire.historyEntriesFrom(<Object?>[kernel]),
    );
    expect(wire, <Object?>[kernel]);
    expect(SrsCollectionOp.editHistory.decodeResult(wire).single.tagAdded, 't');
  });
}
