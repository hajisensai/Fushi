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

  test(
    '未传 confirm 先预览不写入；dryRun=false 无 confirm 报 400；确认导入后重复导入跳过；写后通知界面；模块关 422',
    () async {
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

      expect(await call(const <String, Object?>{}), <String, Object?>{
        'dryRun': true,
        'wouldImport': 1,
        'imported': 0,
        'skipped': 0,
        'matched': 1,
        'total': 1,
        'excluded': 0,
      });
      expect(
        () => call(const <String, Object?>{'dryRun': false}),
        _status(400),
      );
      await pumpEventQueue();
      expect(changed, 0);
      expect(
        await call(const <String, Object?>{'confirm': true}),
        <String, Object?>{
          'dryRun': false,
          'imported': 1,
          'skipped': 0,
          'matched': 1,
          'total': 1,
          'excluded': 0,
        },
      );
      await pumpEventQueue();
      expect(changed, greaterThan(0));
      expect(
        await call(const <String, Object?>{'confirm': true}),
        <String, Object?>{
          'dryRun': false,
          'imported': 0,
          'skipped': 1,
          'matched': 1,
          'total': 1,
          'excluded': 0,
        },
      );
      enabled = false;
      expect(
        () => call(const <String, Object?>{'confirm': true}),
        _status(422),
      );
    },
  );

  test('按语言与起止时间预览并仅导入匹配项（真实 store）', () async {
    final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore();
    addTearDown(db.close);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'jp-book',
        uid: const Value<String>('uid-jp-book'),
        title: 'JP Book',
        epubPath: '/jp.epub',
        extractDir: StoredPath.external('/jp'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        language: const Value<String?>('ja'),
      ),
    );
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'en-book',
        uid: const Value<String>('uid-en-book'),
        title: 'EN Book',
        epubPath: '/en.epub',
        extractDir: StoredPath.external('/en'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        language: const Value<String?>('en'),
      ),
    );
    await db
        .into(db.minedSentences)
        .insert(
          MinedSentencesCompanion.insert(
            expression: const Value<String>('雪'),
            reading: const Value<String>('ゆき'),
            source: 'book',
            bookKey: const Value<String?>('jp-book'),
            dateKey: '2026-09-02',
            createdAt: DateTime(2026, 9, 2, 10).millisecondsSinceEpoch,
          ),
        );
    await db
        .into(db.minedSentences)
        .insert(
          MinedSentencesCompanion.insert(
            expression: const Value<String>('snow'),
            source: 'book',
            bookKey: const Value<String?>('en-book'),
            dateKey: '2026-09-02',
            createdAt: DateTime(2026, 9, 2, 11).millisecondsSinceEpoch,
          ),
        );

    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
      database: () => db,
    ).single;
    Future<Map<String, Object?>> call(Map<String, Object?> body) async =>
        (await route.invoke(
              CtlCall(method: 'POST', path: kSrsMinedImportCtlPath, body: body),
            ))!
            as Map<String, Object?>;

    final Map<String, Object?> preview = await call(const <String, Object?>{
      'language': 'ja',
      'since': '2026-09-02',
      'until': '2026-09-02',
    });
    expect(preview['dryRun'], isTrue);
    expect(preview['wouldImport'], 1);
    expect(preview['excluded'], 1);

    final Map<String, Object?> imported = await call(const <String, Object?>{
      'language': 'ja',
      'since': '2026-09-02',
      'until': '2026-09-02',
      'confirm': true,
    });
    expect(imported['dryRun'], isFalse);
    expect(imported['imported'], 1);
    expect(imported['excluded'], 1);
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
