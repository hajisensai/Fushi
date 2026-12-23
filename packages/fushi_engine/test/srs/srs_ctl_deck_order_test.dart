// 牌组「出卡顺序」三项设置的控制通道读写（srs_ctl_ops.dart `srsDeckOrderOps`）：可选值与 fushi_srs 的枚举一致、
// 读给实际生效的值与来源、写进牌组设置页用的同一组寄存器、可撤销、跟随上级的牌组拒写。
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/srs/srs_ctl_ops.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';

Map<String, Object?> _map(Object? v) => Map<String, Object?>.from(v! as Map);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('操作声明的可选值就是枚举的 wire 值', () {
    expect(SrsDeckOps.newOrder.enumValues, <String>[
      for (final SrsNewCardOrder o in SrsNewCardOrder.values) o.wire,
    ]);
    expect(SrsDeckOps.newMix.enumValues, <String>[
      for (final SrsNewCardMix m in SrsNewCardMix.values) m.wire,
    ]);
    expect(SrsDeckOps.reviewOrder.enumValues, <String>[
      for (final SrsReviewCardOrder o in SrsReviewCardOrder.values) o.wire,
    ]);
  });

  group('读写', () {
    late SrsDbStore store;
    late String root;
    late String kid;
    late List<FushiOp> ops;

    setUp(() async {
      int t = DateTime.utc(2026, 12, 23, 12).millisecondsSinceEpoch;
      store = await openTestStore(
        profileUid: '01928c3e-0000-7000-8000-0000000000e3',
        deviceId: 'a',
        now: () => t++,
      );
      root = await store.createDeck('Root');
      kid = await store.createDeck('Kid', parentId: root);
      ops = srsDeckOrderOps(
        SrsCtlHost(open: (String? profile) async => SrsCtlTarget(store)),
        idPrefix: '',
        scopeParams: const <OpParam>[],
      ).toList();
    });

    Future<Map<String, Object?>> read(String deck) async => _map(
      await ops.first.route.invoke(
        CtlCall(
          method: 'GET',
          path: SrsDeckOps.order.pattern,
          query: <String, String>{'deck': deck},
        ),
      ),
    );

    CtlCall writeCall(Map<String, Object?> body) => CtlCall(
      method: 'POST',
      path: SrsDeckOps.updateOrder.pattern,
      body: body,
    );

    test('按全名改成 frequencyWaiting：没给的不动，子牌组随继承，撤销写回', () async {
      expect(await read(root), <String, Object?>{
        'deck': root,
        'name': 'Root',
        'newOrder': 'frequency',
        'newMix': 'afterReviews',
        'reviewOrder': 'retrievability',
      });
      final OpInvocation done =
          await OpInvoker(
            OpCatalog.build(<CtlRoute>[
              for (final FushiOp op in ops) op.route,
            ], const <OpDescription>[]),
          ).invoke(
            SrsDeckOps.updateOrder.id,
            <String, Object?>{'deck': 'Root', 'newOrder': 'frequencyWaiting'},
            caller: OpCaller.model,
            captureUndo: true,
          );
      expect(_map(done.result)['newOrder'], 'frequencyWaiting');
      expect(_map(done.result)['newMix'], 'afterReviews');
      final SrsDeckTree tree = await store.deckTree();
      expect(tree[root]!.newCardOrder, SrsNewCardOrder.frequencyWaiting);
      final Map<String, Object?> inherited = await read(kid);
      expect(inherited['newOrder'], 'frequencyWaiting');
      expect(_map(inherited['inheritedFrom'])['deck'], root);

      final Map<String, Object?> payload = _map(
        jsonDecode(jsonEncode(done.undo!.payload)),
      );
      expect((await ops.last.undo!.revert(payload)).status, OpUndoStatus.done);
      expect((await read(root))['newOrder'], 'frequency');
    });

    test('坏值、空改动、没有这个牌组、跟随上级的牌组都拒绝，不写任何东西', () async {
      Future<void> rejects(Map<String, Object?> body, int status) =>
          expectLater(
            ops.last.route.invoke(writeCall(body)),
            throwsA(
              isA<CtlFailure>().having(
                (CtlFailure f) => f.status,
                'status',
                status,
              ),
            ),
          );
      await rejects(<String, Object?>{'deck': root, 'newOrder': 'oldest'}, 400);
      await rejects(<String, Object?>{'deck': root}, 400);
      await rejects(<String, Object?>{
        'deck': 'nope',
        'newOrder': 'position',
      }, 404);
      await rejects(<String, Object?>{
        'deck': kid,
        'newOrder': 'position',
      }, 400);
      final SrsDeckTree tree = await store.deckTree();
      expect(tree[kid]!.edits[SrsFieldKeys.deckNewOrder], isNull);
      expect(tree[root]!.newCardOrder, SrsNewCardOrder.frequency);
    });
  });
}
