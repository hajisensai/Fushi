import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 表更新跟着最外层事务走（[FushiDatabase.transaction]）：嵌套多少层都只在提交成功后
/// 广播一次，回滚一次不发；提交过的变化一次不漏。
void main() {
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 30));

  void contract(String name, FushiDatabase Function(Directory dir) open) {
    group(name, () {
      late Directory dir;
      late FushiDatabase db;
      late List<Set<String>> updates;
      late StreamSubscription<Set<TableUpdate>> sub;

      setUp(() async {
        dir = await Directory.systemTemp.createTemp('fushi_tx_updates_');
        db = open(dir);
        await db.customSelect('SELECT 1').get();
        updates = <Set<String>>[];
        sub = db.tableUpdates().listen(
          (Set<TableUpdate> u) =>
              updates.add(<String>{for (final TableUpdate t in u) t.table}),
        );
      });
      tearDown(() async {
        await sub.cancel();
        await db.close();
        await dir.delete(recursive: true);
      });

      Future<void> write(int i) => db.setSyncBaseline('k$i', 'test', i);

      test('外层里 N 个嵌套事务只广播一次，且在提交之后', () async {
        int during = -1;
        await db.transaction(() async {
          for (int i = 0; i < 20; i++) {
            await db.transaction(() => db.transaction(() => write(i)));
          }
          await db.setPref('tx_updates_probe', '1');
          await settle();
          during = updates.length;
        });
        await settle();
        expect(during, 0, reason: '提交前不许惊动监听者');
        expect(updates, hasLength(1));
        expect(
          updates.single,
          containsAll(<String>['sync_baselines', 'preferences']),
        );
      });

      test('事务返回时监听者已经收到：按写入代次判缓存的读取方写完就读不会读到旧的', () async {
        for (int i = 0; i < 5; i++) {
          await db.transaction(() => db.transaction(() => write(i)));
          expect(updates, hasLength(i + 1));
        }
      });

      test('听到偏好表变化的那一刻，偏好缓存已经是提交后的值', () async {
        await db.prefsCore.load();
        final List<Object?> seen = <Object?>[];
        final StreamSubscription<void> prefs = db.watchPrefRowsChanged().listen(
          (_) => seen.add(db.prefsCore.getUntyped('theme')),
        );
        await db.setPref('theme', 's:blue');
        await db.transaction(() => db.setPref('theme', 's:red'));
        expect(seen, <Object?>['blue', 'red']);
        await prefs.cancel();
      });

      test('外面的 watch 只重查一次，拿到的是提交后的值', () async {
        final List<int> counts = <int>[];
        final StreamSubscription<int> watch = db
            .customSelect(
              "SELECT COUNT(*) AS c FROM sync_baselines WHERE dimension='test'",
              readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
                db.syncBaselines,
              },
            )
            .watchSingle()
            .map((QueryRow r) => r.read<int>('c'))
            .listen(counts.add);
        await settle();
        await db.transaction(() async {
          for (int i = 0; i < 5; i++) {
            await db.transaction(() => write(i));
          }
        });
        await settle();
        expect(counts, <int>[0, 5]);
        await db.transaction(() => write(5));
        await settle();
        expect(counts, <int>[0, 5, 6], reason: '单层事务照常刷新');
        await watch.cancel();
      });

      test('最外层回滚：一次不发，此后的写照常发', () async {
        await expectLater(
          db.transaction(() async {
            await db.transaction(() => write(1));
            await write(2);
            throw const FormatException('rollback');
          }),
          throwsFormatException,
        );
        await settle();
        expect(updates, isEmpty);
        await write(3);
        await settle();
        expect(updates, hasLength(1));
      });

      test('内层单独回滚（保存点）：只丢内层那一份', () async {
        await db.transaction(() async {
          await db.transaction(() => write(1));
          await expectLater(
            db.transaction(() async {
              await db.setPref('tx_updates_rolled_back', '1');
              throw const FormatException('savepoint');
            }),
            throwsFormatException,
          );
          await db.transaction(() => write(2));
        });
        await settle();
        expect(updates, <Set<String>>[
          <String>{'sync_baselines'},
        ]);
      });

      test('事务里自己监听的流：内层一提交就重查，回滚的内层不惊动它', () async {
        final List<int> counts = <int>[];
        await db.transaction(() async {
          final StreamSubscription<int> watch = db
              .customSelect(
                "SELECT COUNT(*) AS c FROM sync_baselines "
                "WHERE dimension='test'",
                readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
                  db.syncBaselines,
                },
              )
              .watchSingle()
              .map((QueryRow r) => r.read<int>('c'))
              .listen(counts.add);
          await settle();
          await db.transaction(() => write(1));
          await settle();
          expect(counts, <int>[0, 1]);
          await expectLater(
            db.transaction(() async {
              await write(2);
              throw const FormatException('savepoint');
            }),
            throwsFormatException,
          );
          await settle();
          expect(counts, <int>[0, 1]);
          await watch.cancel();
        });
        await settle();
        expect(updates, hasLength(1));
      });

      test('没被 await 的内层晚于外层结束：更新不丢', () async {
        final Completer<void> began = Completer<void>();
        late Future<void> loose;
        await db.transaction(() async {
          await write(1);
          loose = db.transaction(() async {
            await write(2);
            began.complete();
            await settle();
          });
          await began.future;
        });
        await loose;
        await settle();
        final int committed = await db
            .customSelect(
              "SELECT COUNT(*) AS c FROM sync_baselines WHERE dimension='test'",
            )
            .map((QueryRow r) => r.read<int>('c'))
            .getSingle();
        expect(committed, 2);
        expect(updates, isNotEmpty);
        expect(updates.last, <String>{'sync_baselines'});
      });
    });
  }

  contract(
    '前台连接',
    (Directory dir) => FushiDatabase.forTesting(
      NativeDatabase(
        File(p.join(dir.path, 'fg.db')),
        setup: registerFushiSqlFunctions,
      ),
    ),
  );
  contract('后台 isolate 连接', (Directory dir) => FushiDatabase(dir.path));

  test('别的 isolate 经共享连接写：嵌套事务也只转来一次', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'fushi_tx_updates_shared_',
    );
    final FushiDatabase db = FushiDatabase(dir.path);
    final FushiSharedConnection shared = await db.backgroundConnection();
    int signals = 0;
    final StreamSubscription<Set<TableUpdate>> sub = db
        .tableUpdates(TableUpdateQuery.onTable(db.syncBaselines))
        .listen((_) => signals++);
    await _writeInOtherIsolate(shared);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(signals, 1);
    await sub.cancel();
    await db.close();
    await dir.delete(recursive: true);
  });
}

Future<void> _writeInOtherIsolate(
  FushiSharedConnection shared,
) => runIsolateWithRoots(() async {
  final FushiDatabase other = await shared.open();
  try {
    await other.transaction(() async {
      for (int i = 0; i < 10; i++) {
        await other.transaction(() => other.setSyncBaseline('s$i', 'test', i));
      }
    });
    try {
      await other.transaction(() async {
        await other.transaction(() => other.setSyncBaseline('gone', 'test', 1));
        throw const FormatException('rollback');
      });
    } on FormatException {
      // 期望的回滚：不该有第二次通知。
    }
  } finally {
    await other.close();
  }
});
