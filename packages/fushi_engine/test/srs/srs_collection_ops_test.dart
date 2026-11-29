// 远程复习库的操作目录（srs_collection_ops.dart）的守卫。
//
// 「远程这边到底支持什么」现在由类型回答：页面拿的是窄接口 SrsCollection，主机分派表对 SrsCollectionOp 穷举
// （缺一臂编译不过）。这里守类型管不到的三件事：
// 1. 主机分派表每一臂绑的是它自己那个操作（绑错了类型上也过得去）；
// 2. 线上的名字只增不改：存量的操作名与读 / 写分类冻结在下面这张表里；
// 3. 请求经目录编码再解码得到原请求（两端共用同一份编解码，对不上就是目录写错了）。
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

/// 握手键（`ops`）出现之前就在线上的操作名 → 是不是写操作。冻结：只许往目录里加新名字，这里的一个都不能少、
/// 不能改名、不能换读写分类（旧客户端 / 旧主机按这些名字说话）。
const Map<String, bool> _frozen = <String, bool>{
  'hello': false,
  'rwkvStart': false,
  'dayContext': false,
  'deckTree': false,
  'deckSummaries': false,
  'limitUnitLegacyDecks': false,
  'todayReviewSummary': false,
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
  'previewNoteTypeChange': false,
  'editHistory': false,
  'canonicalIds': false,
  'deviceNames': false,
  'noteIdsOfType': false,
  'browseCommand': false,
  'answerAndStudy': true,
  'undo': true,
  'resetCard': true,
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

void main() {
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
    // 「老主机也有」的操作恰好是冻结表里这些：握手键之后加的操作必须标 baseline: false（否则对着不回报
    // 操作集合的老主机会被当成支持），存量操作也不能被改成非 baseline。
    expect(<String>{
      for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values)
        if (op.baseline) op.wire,
    }, _frozen.keys.toSet());
    expect(SrsCollectionOp.wireNames, now.keys.toList());
    for (final SrsCollectionOp<Object?, Object?> op in SrsCollectionOp.values) {
      expect(SrsCollectionOp.tryParse(op.wire), same(op));
    }
    expect(SrsCollectionOp.tryParse('sync2Command'), isNull);
    expect(SrsCollectionOp.tryParse(null), isNull);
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
            deck: null,
            custom: null,
            checkBase: true,
            base: null,
          )),
        );
    expect(answer.card, 'c');
    expect(answer.rating, 3);
    expect(answer.durationMs, 1200);
    // 「核对基准，且基准是『还没有日志』」与「不核对」是两回事。
    expect(answer.checkBase, isTrue);
    expect(answer.base, isNull);
    expect(
      SrsCollectionOp.answerAndStudy
          .encodeRequest((
            card: 'c',
            rating: 3,
            durationMs: 0,
            deck: null,
            custom: null,
            checkBase: false,
            base: null,
          ))
          .containsKey('checkBase'),
      isFalse,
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
