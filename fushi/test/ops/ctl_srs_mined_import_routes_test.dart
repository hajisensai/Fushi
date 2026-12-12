import 'dart:async';
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_srs_mined_import_routes.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';

import '../srs/srs_test_support.dart';

Matcher _status(int status) => throwsA(
  isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('要 confirm；导入后重复导入全部跳过；写后通知界面；模块关 422', () async {
    final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
    addTearDown(db.close);
    await db
        .into(db.minedSentences)
        .insert(
          MinedSentencesCompanion.insert(
            expression: const Value<String>('雪'),
            reading: const Value<String>('ゆき'),
            sentence: const Value<String>('雪が降る。'),
            source: 'book',
            dateKey: '2026-09-01',
            createdAt: 1000,
          ),
        );
    // 写后不通知界面：库自己发变更事件（本机写入）。
    int changed = 0;
    final StreamSubscription<SrsStoreChange> changes = store.changes.listen((
      SrsStoreChange c,
    ) {
      if (c.needsPush) changed++;
    });
    addTearDown(changes.cancel);
    bool enabled = true;
    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => enabled),
      ),
      database: () => db,
    ).single;
    Future<Object?> call(Map<String, Object?> body) => route.invoke(
      CtlCall(
        method: 'POST',
        path: kSrsMinedImportCtlPath,
        params: const <String, String>{},
        body: body,
      ),
    );

    expect(() => call(const <String, Object?>{}), _status(400));
    await pumpEventQueue();
    expect(changed, 0);
    expect(
      await call(const <String, Object?>{'confirm': true}),
      <String, Object?>{'imported': 1, 'skipped': 0},
    );
    await pumpEventQueue();
    expect(changed, greaterThan(0));
    expect(
      await call(const <String, Object?>{'confirm': true}),
      <String, Object?>{'imported': 0, 'skipped': 1},
    );
    enabled = false;
    expect(() => call(const <String, Object?>{'confirm': true}), _status(422));
  });

  test(
    '执行途中库被关（SrsCoreClosedException）：409 conflict，不落成 500（BUG-5724）',
    () async {
      final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
      addTearDown(db.close);
      await db
          .into(db.minedSentences)
          .insert(
            MinedSentencesCompanion.insert(
              expression: const Value<String>('雪'),
              sentence: const Value<String>('雪が降る。'),
              source: 'book',
              dateKey: '2026-09-01',
              createdAt: 1000,
            ),
          );
      final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
        srs: SrsCtlDeps(
          store: () async => store,
          gates: OpGates.fake(moduleOn: (ModuleId _) => true),
        ),
        database: () => db,
      ).single;
      await store.core.close();
      await expectLater(
        route.invoke(
          CtlCall(
            method: 'POST',
            path: kSrsMinedImportCtlPath,
            params: const <String, String>{},
            body: const <String, Object?>{'confirm': true},
          ),
        ),
        throwsA(
          isA<CtlFailure>()
              .having((CtlFailure f) => f.status, 'status', 409)
              .having((CtlFailure f) => f.code, 'code', 'conflict'),
        ),
      );
    },
  );
}
