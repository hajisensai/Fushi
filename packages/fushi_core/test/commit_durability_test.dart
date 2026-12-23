import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<int> _synchronousOf(FushiDatabase db) async =>
    (await db.customSelect('PRAGMA synchronous').getSingle()).read<int>(
      'synchronous',
    );

/// 顶层函数：闭包不捕获测试里的库对象，才能发给后台 isolate。
Future<int> _synchronousInIsolate(FushiSharedConnection connection) =>
    Isolate.run(() async {
      final FushiDatabase db = await connection.open();
      try {
        // 后台连接也能落盘（路径由 sqlite 给，不依赖哪个 isolate 开的库）。
        await db.flushCommitsToDisk();
        return await _synchronousOf(db);
      } finally {
        await db.close();
      }
    });

/// 主库的落盘约定：`synchronous=NORMAL` 开库，删文件之前用 [FushiDatabase.flushCommitsToDisk]。
void main() {
  late Directory dir;
  late String path;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fushi_commit_durability_');
    path = p.join(dir.path, 'fushi.db');
  });
  tearDown(() => dir.delete(recursive: true));

  test('前台与后台 isolate 的连接都是 WAL + synchronous=NORMAL', () async {
    final FushiDatabase db = FushiDatabase.atFile(path);
    addTearDown(db.close);
    expect(await _synchronousOf(db), 1);
    expect(
      (await db.customSelect('PRAGMA journal_mode').getSingle()).read<String>(
        'journal_mode',
      ),
      'wal',
    );
    expect(await _synchronousInIsolate(await db.backgroundConnection()), 1);
  });

  test('落盘屏障事务内外都能调，不动连接的 synchronous，提交与回滚不受影响', () async {
    final FushiDatabase db = FushiDatabase.atFile(path);
    addTearDown(db.close);
    await db.setPref('durability_probe', 'a');
    await db.flushCommitsToDisk();
    await db.writeLockedTransaction<void>(() async {
      await db.setPref('durability_probe', 'b');
      await db.flushCommitsToDisk();
    });
    expect(await db.getPref('durability_probe'), 'b');
    await expectLater(
      db.transaction<void>(() async {
        await db.setPref('durability_probe', 'c');
        await db.flushCommitsToDisk();
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await db.getPref('durability_probe'), 'b');
    expect(await _synchronousOf(db), 1);
  });

  test('没有待落盘的 -wal 时不凭空建一个', () async {
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase(File(path)),
    );
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();
    await db.customStatement('PRAGMA journal_mode=DELETE');
    await db.flushCommitsToDisk();
    expect(File('$path-wal').existsSync(), isFalse);
  });

  test('内存库无事可做', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.flushCommitsToDisk();
  });
}
