import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_route_ops.dart';

import '../helpers/ai_route_test_kit.dart';

/// 「判断完了、不用写」的撤销：收得回就把问题放回清单，结论已经被用掉就如实说收不回，
/// 不冒充成功。
void main() {
  late OpInvoker invoker;
  setUp(() {
    final List<FushiOp> ops = buildAiRouteOpsFor(host: MemoryAiRoutes().host);
    invoker = OpInvoker(
      OpCatalog.build(<CtlRoute>[
        for (final FushiOp op in ops) op.route,
      ], const <OpDescription>[]),
    );
  });

  Future<(AiPendingLog, OpUndoRecord)> doneWith({required bool back}) async {
    final AiCallContext context = AiCallContext(
      origin: CtlCallOrigin.mcp,
      routes: const <String, AiRoute>{'f': AiRoute.agent},
    );
    withAiSettle(
      (Set<String> _, AiSettlement how) => how != AiSettlement.reopened || back,
      () => context.handOver(
        AiPendingItem(
          feature: 'f',
          question: 'Q',
          input: const <String, Object?>{'i': 1},
          writeBack: const <Map<String, Object?>>[],
          keys: const <String>{'a', 'b'},
        ),
      ),
    );
    final Map<String, Object?> info =
        context.pending.page()[kAiPendingInfoKey]! as Map<String, Object?>;
    final OpInvocation done = await invoker.invoke(
      'ai.pending.done',
      <String, Object?>{'id': info['id'], 'n': 1},
      caller: OpCaller.model,
      captureUndo: true,
    );
    expect(context.pending.isEmpty, isTrue);
    return (context.pending, done.undo!);
  }

  Future<OpUndoOutcome> undo(OpUndoRecord record) =>
      invoker.catalog['ai.pending.done']!.undo!.revert(record.storagePayload);

  test('收得回：问题回到清单', () async {
    final (AiPendingLog log, OpUndoRecord record) = await doneWith(back: true);
    expect((await undo(record)).status, OpUndoStatus.done);
    expect(log.isEmpty, isFalse);
  });

  test('结论已经被用掉：不放回清单，回 superseded', () async {
    final (AiPendingLog log, OpUndoRecord record) = await doneWith(back: false);
    expect((await undo(record)).status, OpUndoStatus.superseded);
    expect(log.isEmpty, isTrue);
  });
}
