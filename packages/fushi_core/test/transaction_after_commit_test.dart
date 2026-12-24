import 'dart:async';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// BUG-6429：事务里要发的进程内广播经 [FushiDatabase.afterCommit]，跟着最外层提交走，
/// 并在事务外的 Zone 里执行；排队写经 [FushiDatabase.runOutsideTransaction]。
void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  test('嵌套事务里登记的动作等最外层提交后按序执行一次', () async {
    final List<String> ran = <String>[];
    await db.transaction(() async {
      await db.transaction(() async => db.afterCommit(() => ran.add('inner')));
      db.afterCommit(() => ran.add('outer'));
      expect(ran, isEmpty, reason: '最外层还没提交');
    });
    expect(ran, <String>['inner', 'outer']);
  });

  test('回滚的那一层登记的动作丢弃，外层自己的照常执行', () async {
    final List<String> ran = <String>[];
    await db.transaction(() async {
      db.afterCommit(() => ran.add('outer'));
      try {
        await db.transaction<void>(() async {
          db.afterCommit(() => ran.add('inner'));
          throw const FormatException('rollback');
        });
      } on FormatException {
        // 期望的内层回滚。
      }
    });
    expect(ran, <String>['outer']);

    await expectLater(
      db.transaction<void>(() async {
        await db.transaction(
          () async => db.afterCommit(() => ran.add('dropped')),
        );
        throw const FormatException('rollback');
      }),
      throwsFormatException,
    );
    expect(ran, <String>['outer']);
  });

  test('不在事务里立刻执行', () {
    bool ran = false;
    db.afterCommit(() => ran = true);
    expect(ran, isTrue);
  });

  test('动作里发起的查询走库本身，读得到提交后的值，也能再开事务', () async {
    late final Future<String?> read;
    late final Future<void> write;
    await db.transaction(() async {
      await db.setPref('probe', '1');
      db.afterCommit(() {
        read = db.getPref('probe');
        write = db.transaction(() => db.setPref('probe2', '2'));
      });
    });
    expect(await read.timeout(const Duration(seconds: 5)), '1');
    await write.timeout(const Duration(seconds: 5));
    expect(await db.getPref('probe2'), '2');
  });

  test('事务结束后还留在它 Zone 里的代码：两个入口都回到事务外', () async {
    final Completer<void> ended = Completer<void>();
    late final Future<String?> viaAfterCommit;
    late final Future<String?> viaOutside;
    late final Future<void> escaped;
    await db.transaction(() async {
      await db.setPref('probe', '1');
      escaped = ended.future.then((_) {
        db.afterCommit(() => viaAfterCommit = db.getPref('probe'));
        viaOutside = db.runOutsideTransaction(() => db.getPref('probe'));
      });
    });
    ended.complete();
    await escaped;
    expect(await viaAfterCommit.timeout(const Duration(seconds: 5)), '1');
    expect(await viaOutside.timeout(const Duration(seconds: 5)), '1');
  });

  test('事务还开着时 runOutsideTransaction 当场抛，不死锁', () async {
    await db.transaction(() async {
      expect(
        () => db.runOutsideTransaction(() => db.getPref('probe')),
        throwsA(isA<DatabaseTransactionOpenException>()),
      );
    });
  });
}
