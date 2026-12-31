// `srs.trash.restore` 的条件撤销：撤销 = 重新删除；恢复之后又被删掉的，撤销不动后来那次删除。
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';

import '../srs/srs_test_support.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('恢复已删除的笔记：撤销重新删除；之后又被删掉的不动', () async {
    final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
    addTearDown(db.close);
    final OpContext context = OpContext(ref: _UnusedRef());
    debugOverrideSrsCtlDeps(
      context,
      SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
    );
    final OpCatalog catalog = buildAppOpCatalog(
      context,
      buildDomainOpRoutes(context),
    );
    final OpInvoker invoker = OpInvoker(catalog);
    final String note = await store.createNote(
      noteTypeId: store.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): '魚',
      },
    );
    await store.deleteNote(note);
    Future<int?> deletedAt() async => (await store.note(note))!.deletedAt;
    Future<OpUndoRecord> restore() async {
      final OpInvocation done = await invoker.invoke(
        'srs.trash.restore',
        <String, Object?>{'all': true},
        caller: OpCaller.model,
        captureUndo: true,
      );
      expect((done.result! as Map<String, Object?>)['restored'], 1);
      expect(await deletedAt(), isNull);
      return done.undo!;
    }

    Future<OpUndoStatus> undo(OpUndoRecord record) async =>
        (await catalog['srs.trash.restore']!.undo!.revert(
          jsonDecode(jsonEncode(record.payload)) as Map<String, Object?>,
        )).status;

    expect(await undo(await restore()), OpUndoStatus.done);
    expect(await deletedAt(), isNotNull);

    final OpUndoRecord late = await restore();
    await store.deleteNote(note);
    final int? again = await deletedAt();
    expect(await undo(late), OpUndoStatus.superseded);
    expect(await deletedAt(), again);
  });
}
