import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// 交给外部 AI 判断的项：有上限、不静默丢、能续读，写回成功即移除，写回只给宿主真有的操作。
class _Host implements OpAiRouteHost {
  _Host(this.ops, this.info);

  final Set<String> ops;
  final AiFeatureRouteInfo info;

  @override
  bool get aiEnabled => true;
  @override
  bool hasOp(String op) => ops.contains(op);
  @override
  AiRoute? resolve(String feature) => AiRoute.agent;
  @override
  AiFeatureRouteInfo describe(String feature) => info;
  @override
  Future<void> remember(AiRouteChoice choice) async {}
}

AiCallContext _context({OpAiRouteHost? host}) => AiCallContext(
  origin: CtlCallOrigin.mcp,
  routes: const <String, AiRoute>{'f': AiRoute.agent},
  host: host,
);

AiPendingItem _item(
  int i, {
  String question = 'Q',
  String padding = '',
  Set<String>? keys,
}) => AiPendingItem(
  feature: 'f',
  question: question,
  input: <String, Object?>{'i': i, 'padding': padding},
  writeBack: <Map<String, Object?>>[
    <String, Object?>{
      'op': 'x.write',
      'args': <String, Object?>{'id': '$i'},
    },
  ],
  keys: keys ?? <String>{'$i'},
  answeredBy: (String op, Map<String, Object?> args) =>
      op == 'x.write' ? <String>['${args['id']}'] : const <String>[],
);

Map<String, Object?> _info(Map<String, Object?> page) =>
    page[kAiPendingInfoKey]! as Map<String, Object?>;
List<Map<String, Object?>> _items(Map<String, Object?> page) =>
    page[kAiPendingKey]! as List<Map<String, Object?>>;

void main() {
  test('一页页续读：总数如实，提示词每页只给一份，边答边翻不漏不重', () {
    final AiCallContext context = _context();
    for (int i = 1; i <= 7; i++) {
      context.handOver(_item(i));
    }
    final AiPendingLog log = context.pending;
    Map<String, Object?> page = log.page(limit: 3);
    expect(_info(page)['total'], 7);
    expect(_info(page)['returned'], 3);
    expect(_info(page)['questions'], <String, String>{'f': 'Q'});
    expect('Q'.allMatches(jsonEncode(page)).length, 1);
    expect(AiPendingLog.byId('${_info(page)['id']}'), same(log));

    final List<Object?> seen = <Object?>[];
    while (true) {
      for (final Map<String, Object?> item in _items(page)) {
        seen.add((item['input']! as Map)['i']);
        aiPendingAnswered('x.write', <String, Object?>{'id': seen.last});
      }
      final Object? next = _info(page)['nextAfter'];
      if (next == null) break;
      page = log.page(after: next as int, limit: 3);
    }
    expect(seen, <int>[1, 2, 3, 4, 5, 6, 7]);
    expect(log.isEmpty, isTrue);
  });

  test('字节也分页，但一页至少给一份', () {
    final AiCallContext context = _context();
    for (int i = 0; i < 3; i++) {
      context.handOver(_item(i, padding: 'x' * 1000));
    }
    expect(_items(context.pending.page(pageBytes: 1500)), hasLength(1));
    expect(_items(context.pending.page(pageBytes: 10)), hasLength(1));
    expect(_items(context.pending.page(pageBytes: 9000)), hasLength(3));
  });

  test('同一问不重复；不同的提示词各存一份', () {
    final AiCallContext context = _context()
      ..handOver(_item(1))
      ..handOver(_item(1))
      ..handOver(_item(2, question: 'Q2'));
    expect(context.pending.total, 2);
    expect(_info(context.pending.page())['questions'], <String, String>{
      'f': 'Q',
      'f#2': 'Q2',
    });
  });

  for (final (String name, AiPendingLog log) in <(String, AiPendingLog)>[
    ('条数', AiPendingLog(maxItems: 2)),
    ('字节', AiPendingLog(maxBytes: 400)),
  ]) {
    test('超出$name上限：不留正文，但计进总数、说明有几份、键仍算没答', () {
      final AiCallContext context = AiCallContext(
        origin: CtlCallOrigin.mcp,
        pending: log,
      );
      for (int i = 1; i <= 5; i++) {
        context.handOver(_item(i, padding: 'y' * 80));
      }
      final Map<String, Object?> info = _info(log.page());
      expect(info['total'], 5);
      expect(info['notKept'], isPositive);
      expect(info['returned'], 5 - (info['notKept']! as int));
      expect(log.isWaitingFor('f', '5'), isTrue);
      aiPendingAnswered('x.write', <String, Object?>{'id': '1'});
      expect(log.isWaitingFor('f', '1'), isFalse);
    });
  }

  test('一份问几项：逐项答掉，答完才移除；试跑、别的操作、对不上的参数不算', () {
    final AiCallContext context = _context()
      ..handOver(_item(1, keys: <String>{'a', 'b'}));
    final AiPendingLog log = context.pending;
    final List<String> answered = <String>[];
    log.listen((AiPendingItem _, Set<String> keys, {required bool open}) {
      answered.addAll(<String>[for (final String k in keys) '$open $k']);
    });
    aiPendingAnswered('x.write', <String, Object?>{'id': 'a', 'dryRun': true});
    aiPendingAnswered('x.other', <String, Object?>{'id': 'a'});
    aiPendingAnswered('x.write', <String, Object?>{'id': 'z'});
    expect(answered, isEmpty);
    aiPendingAnswered('x.write', <String, Object?>{'id': 'a'});
    expect(_items(log.page()).single['keys'], <String>['b']);
    // 「判断完了、不用写」，再撤销。
    expect(log.done(1), <String>{'b'});
    expect(log.isEmpty, isTrue);
    expect(log.done(1), isNull);
    expect(log.reopen(1, <String>['b']), isTrue);
    expect(log.isWaitingFor('f', 'b'), isTrue);
    expect(answered, <String>['false a', 'false b', 'true b']);
  });

  group('写回只给这个宿主真有的操作', () {
    const AiFeatureRouteInfo info = AiFeatureRouteInfo(
      sends: 'S',
      agentPath: <String>['server.write', 'gone'],
      unavailableReason: 'WHY',
    );
    Map<String, Object?> only(Set<String> ops, AiPendingItem item) {
      final AiCallContext context = _context(host: _Host(ops, info))
        ..handOver(item);
      return _items(context.pending.page()).single;
    }

    test('都有：原样', () {
      final Map<String, Object?> item = only(<String>{'x.write'}, _item(1));
      expect(item['writeBack'], _item(1).writeBack);
      expect(item, isNot(contains('note')));
    });

    test('一个都没有：换成宿主自己那套（也只留真有的）与做不了的理由', () {
      final Map<String, Object?> item = only(<String>{
        'server.write',
      }, _item(1));
      expect(item['writeBack'], <Map<String, Object?>>[
        <String, Object?>{'op': 'server.write'},
      ]);
      expect(item['note'], 'WHY');
    });
  });

  test('路由的唯一入口：写操作成功才算写回，失败、只读的不算；结果只带一页', () async {
    CtlRoute write(String id, OpRisk risk, {bool fails = false}) {
      final OpSpec spec = OpSpec(
        id: id,
        method: 'POST',
        pattern: '/$id/:id',
        summary: 's',
        risk: risk,
        params: const <OpParam>[
          OpParam.entityRef(
            'id',
            description: 'd',
            required: true,
            inPath: true,
          ),
        ],
      );
      return spec
          .bind(
            handler: (OpArgs _) async =>
                fails ? throw const CtlFailure.badRequest('no') : null,
            undo: risk == OpRisk.write
                ? opCustomUndo(
                    payloadOf: (CtlCall _, Map<String, Object?> _, Object? _) =>
                        const <String, Object?>{},
                    ownedFields: const <String>{'x'},
                    restore: ConditionalRestore(
                      (Map<String, Object?> _, Set<String> _) async =>
                          const OpUndoOutcome.done(),
                    ),
                  )
                : null,
          )
          .route;
    }

    Future<void> call(CtlRoute route, String id) async {
      try {
        await route.invoke(
          CtlCall(
            method: 'POST',
            path: '/x',
            params: <String, String>{'id': id},
            origin: CtlCallOrigin.cli,
          ),
        );
      } on CtlFailure catch (_) {}
    }

    final AiCallContext context = _context()..handOver(_item(1));
    await call(write('x.write', OpRisk.write, fails: true), '1');
    await call(write('x.write', OpRisk.read), '1');
    await call(write('x.write', OpRisk.write), '2');
    expect(context.pending.total, 1);
    await call(write('x.write', OpRisk.write), '1');
    expect(context.pending.isEmpty, isTrue);
  });

  test('后台任务的状态：给最近一份的第一页，更早的给 id 与条数', () {
    final AiCallContext a = _context()..handOver(_item(1));
    final AiCallContext b = _context()..handOver(_item(2));
    final Map<String, Object?> page = aiPendingPageOf(<AiPendingLog>[
      a.pending,
      b.pending,
      _context().pending,
    ]);
    expect((_items(page).single['input']! as Map)['i'], 2);
    expect(
      ((_info(page)['earlier']! as List<Object?>).single! as Map)['total'],
      1,
    );
    expect(aiPendingPageOf(const <AiPendingLog>[]), isEmpty);
  });
}
