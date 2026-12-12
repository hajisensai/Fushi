import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

void main() {
  OpUndo build(Set<String> fields, ConditionalRestore restore) => opCustomUndo(
    ownedFields: fields,
    restore: restore,
    payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
        before,
  );

  test('撤销声明不可空、不可用通配符', () {
    final ConditionalRestore restore = ConditionalRestore(
      (Map<String, Object?> p, Set<String> fields) async =>
          const OpUndoOutcome.done(),
    );
    for (final Set<String> invalid in <Set<String>>[
      <String>{},
      <String>{' '},
      <String>{'*'},
    ]) {
      expect(() => build(invalid, restore), throwsArgumentError);
    }
  });

  test('后端只收到声明时冻结的字段，旧凭据和调用方都不能扩写', () async {
    final Set<String> fields = <String>{'title'};
    int writes = 0;
    final OpUndo undo = build(
      fields,
      ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> ownedFields,
      ) async {
        expect(ownedFields, <String>{'title'});
        expect(() => ownedFields.add('other'), throwsUnsupportedError);
        writes++;
        return const OpUndoOutcome.superseded();
      }),
    );
    fields.add('other');
    final OpUndoOutcome outcome = await undo.revert(<String, Object?>{
      'ownedFields': <String>['other'],
    });
    expect(outcome.status, OpUndoStatus.superseded);
    expect(writes, 1);
  });

  test('持久化记录按正向实际写入的分支限权，旧版或伪造字段不能扩大写入范围', () async {
    final List<Set<String>> writes = <Set<String>>[];
    final OpUndo undo = opCustomUndo(
      ownedFields: const <String>{'title', 'cover'},
      affectedFields: (Map<String, Object?> p) => p.keys.toSet(),
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          before,
      restore: ConditionalRestore((
        Map<String, Object?> p,
        Set<String> fields,
      ) async {
        writes.add(fields);
        return const OpUndoOutcome.done();
      }),
    );
    const OpSpec op = OpSpec(
      id: 'item.set',
      method: 'PUT',
      pattern: '/api/admin/item',
      summary: 'Set fields.',
    );
    final OpUndoRecord receipt = undo.record(
      OpArgs.direct(op),
      <String, Object?>{'title': 'before'},
      null,
    );
    expect(receipt.payload, <String, Object?>{'title': 'before'});
    final Map<String, Object?> permitted = receipt.storagePayload;
    expect((await undo.revert(permitted)).status, OpUndoStatus.done);
    for (final Map<String, Object?> modified in <Map<String, Object?>>[
      <String, Object?>{...permitted, 'cover': 'forged'},
      <String, Object?>{...permitted, 'other': 'forged'},
      <String, Object?>{
        ...permitted,
        '_fushiUndoFields': <String>['other'],
      },
      <String, Object?>{...permitted, '_fushiUndoFields': null},
      <String, Object?>{
        ...permitted,
        '_fushiUndoFields': <Object?>[null],
      },
    ]) {
      expect((await undo.revert(modified)).status, OpUndoStatus.superseded);
    }
    expect(writes, <Set<String>>[
      <String>{'title'},
    ]);
    expect((await undo.revert(receipt.payload)).status, OpUndoStatus.done);
  });

  test('实体消失和存储失败回到统一的撤销状态', () async {
    for (final CtlFailure failure in <CtlFailure>[
      const CtlFailure.notFound('已删除'),
      const CtlFailure.conflict('写冲突'),
    ]) {
      final OpUndo undo = build(
        <String>{'title'},
        ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) async =>
              throw failure,
        ),
      );
      final OpUndoOutcome outcome = await undo.revert(<String, Object?>{});
      expect(
        outcome.status,
        failure.status == 404 ? OpUndoStatus.superseded : OpUndoStatus.failed,
      );
      expect(outcome.message, failure.message);
    }
  });
}
