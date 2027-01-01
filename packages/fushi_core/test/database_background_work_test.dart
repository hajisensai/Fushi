// BUG-5387：换库（备份恢复 / 合并导入 / 迁移 / 退出）前，后台写库工作必须被取消并
// 停稳，库才关；停稳之后旧工作的任何 SQL 都发不出去（哪怕发给另一个库实例）。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

FushiDatabase _memoryDb() => FushiDatabase.forTesting(NativeDatabase.memory());

/// 一个「不再推进」的 Zone：微任务进它自己的队列、没人冲（组件测试用例体结束后的
/// FakeAsync Zone 就是这样）。[flush] 手动把攒下的微任务跑掉。
final class _ParkedZone {
  final List<void Function()> _queue = <void Function()>[];

  late final Zone zone = Zone.current.fork(
    specification: ZoneSpecification(
      scheduleMicrotask:
          (Zone self, ZoneDelegate parent, Zone zone, void Function() f) {
            _queue.add(() => zone.run(f));
          },
    ),
  );

  void flush() {
    while (_queue.isNotEmpty) {
      _queue.removeAt(0)();
    }
  }
}

void main() {
  test('close() 取消并等待在跑的后台写手，取消后的写入一条都不落库', () async {
    final FushiDatabase db = _memoryDb();
    await db.setPref('seed', '0');
    final Completer<void> firstWritten = Completer<void>();
    final Completer<void> release = Completer<void>();
    final List<int> written = <int>[];
    bool workExited = false;
    Object? workError;

    // 模拟媒体库扫描：逐条写，每条之间要等一个不经数据库的慢操作（读文件 / 网络）。
    final Future<void> work = db
        .runBackgroundWork<void>('test.scan', (DatabaseWorkToken token) async {
          for (int i = 0; i < 100; i++) {
            await db.setPref('scan_$i', '$i');
            written.add(i);
            if (i == 0) {
              firstWritten.complete();
              await release.future;
            }
          }
        })
        .catchError((Object e) {
          workError = e;
        })
        .whenComplete(() => workExited = true);

    await firstWritten.future;
    expect(db.backgroundWork.inFlightLabels, <String>['test.scan']);

    // 读 seed 证明关库前库还活着；随后开始关库（恢复备份走的就是这条）。
    final Future<void> closing = db.close();
    // 关库必须等工作退出：工作还卡在 release 上时 close 不能完成。
    bool closed = false;
    unawaited(closing.then((_) => closed = true));
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse, reason: '后台工作没退出，close 不能先完成');
    expect(workExited, isFalse);

    release.complete();
    await closing;
    await work;
    expect(workExited, isTrue);
    expect(workError, isA<DatabaseWorkCancelledException>());
    expect(written, <int>[0], reason: '取消之后的写入一条都不能发出去');
    expect(db.backgroundWork.inFlightLabels, isEmpty);
  });

  test('关库开始后不再接新的后台工作', () async {
    final FushiDatabase db = _memoryDb();
    await db.close();
    bool ran = false;
    await expectLater(
      db.runBackgroundWork<void>('late', (_) async => ran = true),
      throwsA(isA<DatabaseWorkCancelledException>()),
    );
    expect(ran, isFalse);
  });

  test('被取消的工作里事务半截回滚，旧库读出的行身份写不进新库', () async {
    final FushiDatabase oldDb = _memoryDb();
    final FushiDatabase newDb = _memoryDb();
    await oldDb.setPref('row', 'old-identity');
    final Completer<void> inTransaction = Completer<void>();
    final Completer<void> release = Completer<void>();

    // 模拟刮削 / 封面回填：从旧库读到行身份，在等慢操作期间库被换掉，之后才写。
    final Future<Object?> work = oldDb
        .runBackgroundWork<void>('test.scrape', (
          DatabaseWorkToken token,
        ) async {
          final String? identity = await oldDb.getPref('row');
          await oldDb.transaction(() async {
            await oldDb.setPref('half', 'written');
            inTransaction.complete();
            await release.future;
            await oldDb.setPref('half2', 'written');
          });
          // 换库之后旧工作拿着旧身份去写「当前库」（新库实例）也必须被拦下。
          await newDb.setPref('stale', identity!);
        })
        .then<Object?>((_) => null, onError: (Object e) => e);

    await inTransaction.future;
    final Future<void> closing = oldDb.quiesceBackgroundWork();
    release.complete();
    await closing;
    expect(await work, isA<DatabaseWorkCancelledException>());
    expect(await oldDb.getPref('half'), isNull, reason: '半截事务必须回滚');
    expect(await newDb.getPref('stale'), isNull);
    await oldDb.close();
    await newDb.close();
  });

  test('guard：等不经数据库的慢操作时，关库立即放行、不等它跑完', () async {
    final FushiDatabase db = _memoryDb();
    final Completer<String> slowHash = Completer<String>();
    final Future<Object?> work = db
        .runBackgroundWork<String>(
          'test.hash',
          (DatabaseWorkToken token) => token.guard(slowHash.future),
        )
        .then<Object?>((String v) => v, onError: (Object e) => e);
    await Future<void>.delayed(Duration.zero);
    await db.close();
    expect(await work, isA<DatabaseWorkCancelledException>());
    // 慢操作之后才完成，也不会成为未处理的异步错误。
    slowHash.complete('late');
  });

  test('不在后台工作里的普通查询不受影响', () async {
    final FushiDatabase db = _memoryDb();
    await db.setPref('k', 'v');
    expect(await db.getPref('k'), 'v');
    expect(DatabaseWorkToken.current, isNull);
    await db.close();
  });

  test('guard / onCancelled 结束即注销：长寿命的库上取消回调不随操作数累积', () async {
    final FushiDatabase db = _memoryDb();
    await db.runBackgroundWork<void>('test.manyFiles', (
      DatabaseWorkToken token,
    ) async {
      for (int i = 0; i < 500; i++) {
        await token.guard(Future<int>.value(i));
        await expectLater(
          token.guard(Future<int>.error(StateError('bad file $i'))),
          throwsStateError,
        );
      }
      final void Function() unlink = token.onCancelled(() {});
      expect(db.backgroundWork.pendingCancelListenerCount, 1);
      unlink();
    });
    expect(db.backgroundWork.pendingCancelListenerCount, 0);
    await db.close();
  });

  test('onCancelled：关库时触发；库已在关时登记当场触发', () async {
    final FushiDatabase db = _memoryDb();
    final Completer<void> release = Completer<void>();
    int fired = 0;
    final Future<void> work = db.runBackgroundWork<void>('test.scrape', (
      DatabaseWorkToken token,
    ) async {
      final void Function() unlink = token.onCancelled(() => fired++);
      try {
        await release.future;
      } finally {
        unlink();
      }
      token.onCancelled(() => fired++);
    });
    final Future<void> closing = db.close();
    expect(fired, 1);
    release.complete();
    await work;
    await closing;
    expect(fired, 2);
    expect(db.backgroundWork.pendingCancelListenerCount, 0);
  });

  test('在本库自己的后台工作里关库直接报错，不自等挂死', () async {
    final FushiDatabase db = _memoryDb();
    await expectLater(
      db.runBackgroundWork<void>('test.self', (_) => db.close()),
      throwsStateError,
    );
    expect(db.backgroundWork.isClosing, isFalse);
    await db.close();
  });

  // ---- 审查遗留（review-merge-1124-leftovers #1）：漏登记的写手也撞不上已关的连接 ----

  test('close() 封口：没登记的写手关库期间 / 关库后发的 SQL 一律被拦成取消', () async {
    final FushiDatabase db = _memoryDb();
    final Completer<void> release = Completer<void>();
    // 一份登记过的工作吊着关库，制造「封口了、连接还没关」的窗口。
    final Future<Object?> registered = db
        .runBackgroundWork<void>('test.slow', (DatabaseWorkToken token) async {
          await release.future;
        })
        .then<Object?>((_) => null, onError: (Object e) => e);
    final Future<void> closing = db.close();
    expect(db.backgroundWork.isSealed, isTrue);

    // 漏登记的写手（不在任何后台工作 Zone 里）：封口后的写入被拦下，不落库。
    await expectLater(
      db.setPref('unregistered', 'x'),
      throwsA(
        isA<DatabaseWorkCancelledException>().having(
          (DatabaseWorkCancelledException e) => e.label,
          'label',
          DatabaseWorkInterceptor.unregisteredLabel,
        ),
      ),
    );
    release.complete();
    await closing;
    expect(await registered, isNull);

    // 连接关掉以后再来：仍是可识别的取消，不是 drift 的「connection was closed」。
    await expectLater(
      db.getPref('unregistered'),
      throwsA(isA<DatabaseWorkCancelledException>()),
    );
  });

  // 有事务开着时，别的语句过了封口检查就排在它后面；关库不等它们（页面加载这类读不登记），
  // 轮到时连接已经关了。CI 上是「作品页的读在用例结束后抛 StateError」。
  test('关库前已放行、还排在事务后面的语句：拿到的是取消，不是 drift 的「库没开」', () async {
    final FushiDatabase db = _memoryDb();
    await db.setPref('seed', '0');
    final Completer<void> inTransaction = Completer<void>();
    final Completer<void> release = Completer<void>();
    final Future<void> writer = db
        .transaction(() async {
          await db.setPref('tx', 'a');
          inTransaction.complete();
          await release.future;
        })
        .then<void>((_) {}, onError: (Object _) {});
    await inTransaction.future;
    final Future<Object?> queued = db.executor
        .runSelect('SELECT 1', const <Object?>[])
        .then<Object?>((_) => null, onError: (Object e) => e);
    await db.close();
    release.complete();
    expect(await queued, isA<DatabaseWorkCancelledException>());
    await writer;
  });

  test('封口让漏登记写手的在途事务整体回滚', () async {
    final Directory dir = await Directory.systemTemp.createTemp('fushi_seal_');
    addTearDown(() => dir.delete(recursive: true));
    final File file = File('${dir.path}/seal.db');
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase(file));
    await db.setPref('seed', '1');
    final Completer<void> inTransaction = Completer<void>();
    final Completer<void> release = Completer<void>();
    final Future<Object?> writer = db
        .transaction(() async {
          await db.setPref('tx1', 'a');
          inTransaction.complete();
          await release.future;
          await db.setPref('tx2', 'b');
        })
        .then<Object?>((_) => null, onError: (Object e) => e);
    await inTransaction.future;
    db.backgroundWork.seal();
    release.complete();
    expect(await writer, isA<DatabaseWorkCancelledException>());
    await expectLater(
      db.getPref('tx1'),
      throwsA(isA<DatabaseWorkCancelledException>()),
    );
    await db.close();
    // 重开同一个文件：封口前已写的 seed 在，半截事务的 tx1 不在。
    final FushiDatabase reopened = FushiDatabase.forTesting(
      NativeDatabase(file),
    );
    expect(await reopened.getPref('seed'), '1');
    expect(await reopened.getPref('tx1'), isNull, reason: '半截事务必须回滚');
    await reopened.close();
  });

  test('cancelled 信号：关库时完成；工作结束即注销，不在库上留回调', () async {
    final FushiDatabase db = _memoryDb();
    // 跑完的工作：取过信号也不留回调。
    await db.runBackgroundWork<void>('test.done', (
      DatabaseWorkToken token,
    ) async {
      unawaited(token.cancelled);
      expect(db.backgroundWork.pendingCancelListenerCount, 1);
    });
    expect(db.backgroundWork.pendingCancelListenerCount, 0);

    final Completer<void> started = Completer<void>();
    bool signalled = false;
    final Future<Object?> work = db
        .runBackgroundWork<void>('test.net', (DatabaseWorkToken token) async {
          final Future<void> signal = token.cancelled.then(
            (_) => signalled = true,
          );
          started.complete();
          await signal;
          token.throwIfCancelled();
        })
        .then<Object?>((_) => null, onError: (Object e) => e);
    await started.future;
    await db.close();
    expect(signalled, isTrue);
    expect(await work, isA<DatabaseWorkCancelledException>());
  });

  test('abortOnCancel：工作里关库时调中止；工作外是空操作', () async {
    int abortedOutside = 0;
    DatabaseWorkToken.abortOnCancel(() => abortedOutside++)();
    expect(abortedOutside, 0);

    final FushiDatabase db = _memoryDb();
    final Completer<void> started = Completer<void>();
    final Completer<void> killed = Completer<void>();
    final Future<Object?> work = db
        .runBackgroundWork<void>('test.ffmpeg', (DatabaseWorkToken _) async {
          final void Function() unlink = DatabaseWorkToken.abortOnCancel(
            killed.complete,
          );
          started.complete();
          try {
            await killed.future; // 「子进程」被杀才结束
          } finally {
            unlink();
          }
        })
        .then<Object?>((_) => null, onError: (Object e) => e);
    await started.future;
    await db.close();
    expect(killed.isCompleted, isTrue);
    expect(await work, isNull);
    expect(db.backgroundWork.pendingCancelListenerCount, 0);
  });

  test('在本库自己的后台工作里关库：不封口、库保持可用', () async {
    final FushiDatabase db = _memoryDb();
    await expectLater(
      db.runBackgroundWork<void>('test.self', (_) => db.close()),
      throwsStateError,
    );
    expect(db.backgroundWork.isSealed, isFalse);
    await db.setPref('still', 'open');
    expect(await db.getPref('still'), 'open');
    await db.close();
  });

  test('关库后工作里冒出的非取消异常（被中止的请求等）归一成取消；关库前的异常原样', () async {
    final FushiDatabase db = _memoryDb();
    await expectLater(
      db.runBackgroundWork<void>(
        'test.realFailure',
        (DatabaseWorkToken _) async => throw const FormatException('bad'),
      ),
      throwsA(isA<FormatException>()),
    );

    final Completer<void> started = Completer<void>();
    final Future<void> work = db.runBackgroundWork<void>('test.fetch', (
      DatabaseWorkToken token,
    ) async {
      started.complete();
      // 模拟可中止请求：关库信号一到就抛请求被中止（不是 DatabaseWorkCancelledException）。
      await token.cancelled;
      throw const HttpException('request aborted');
    });
    final Future<Object?> outcome = work.then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    await started.future;
    await db.close();
    final Object? error = await outcome;
    expect(error, isA<DatabaseWorkCancelledException>());
    expect((error! as DatabaseWorkCancelledException).label, 'test.fetch');
  });

  group('debugReleaseWorkInStalledZones（测试宿主：用例体 Zone 不再推进）', () {
    tearDown(
      () => DatabaseBackgroundWork.debugReleaseWorkInStalledZones = false,
    );

    /// 在 [parked] 里开一份工作，等一个在工作里发起的「I/O」（future 生在 parked 里，
    /// 完成后的续体排进 parked 的队列——FakeAsync 里真实文件 I/O 就是这样）。返回的
    /// completer 由用例在外面完成，模拟 I/O 完成。
    Future<Completer<void>> startParkedWork(
      FushiDatabase db,
      _ParkedZone parked,
      List<String> log,
    ) {
      final Completer<Completer<void>> started = Completer<Completer<void>>();
      parked.zone.run(() {
        unawaited(
          db
              .runBackgroundWork<void>('test.parked', (
                DatabaseWorkToken _,
              ) async {
                final Completer<void> io = Completer<void>();
                started.complete(io);
                await io.future;
                log.add('resumed');
                await db.setPref('parked', '1');
                log.add('written');
              })
              .then<void>((_) {}, onError: (Object e) => log.add('error:$e')),
        );
      });
      return started.future;
    }

    test('开关打开：续体停在不推进的 Zone 里的工作，关库不再等它，它也写不进库', () async {
      DatabaseBackgroundWork.debugReleaseWorkInStalledZones = true;
      final FushiDatabase db = _memoryDb();
      final _ParkedZone parked = _ParkedZone();
      final List<String> log = <String>[];
      (await startParkedWork(db, parked, log)).complete();
      expect(db.backgroundWork.inFlightLabels, <String>['test.parked']);

      await db.close().timeout(const Duration(seconds: 5));
      expect(db.backgroundWork.inFlightLabels, isEmpty);
      expect(log, isEmpty, reason: '被放掉的工作一行都没再跑');

      // 就算那个 Zone 后来又被推了，库已封口，写入被拦成取消。
      parked.flush();
      await Future<void>.delayed(Duration.zero);
      parked.flush();
      await Future<void>.delayed(Duration.zero);
      parked.flush();
      expect(log, contains('resumed'));
      expect(log, isNot(contains('written')));
    });

    test('开关打开：能推进的工作关库照样等它真正退出（生产语义不变）', () async {
      DatabaseBackgroundWork.debugReleaseWorkInStalledZones = true;
      final FushiDatabase db = _memoryDb();
      final Completer<void> release = Completer<void>();
      final Completer<void> started = Completer<void>();
      bool exited = false;
      final Future<void> work = db
          .runBackgroundWork<void>('test.live', (DatabaseWorkToken _) async {
            started.complete();
            await release.future;
            await db.setPref('live', '1');
          })
          .then<void>((_) {}, onError: (Object _) {})
          .whenComplete(() => exited = true);
      await started.future;

      bool closed = false;
      final Future<void> closing = db.close().then((_) => closed = true);
      for (int i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(closed, isFalse, reason: '活着的工作没退出，close 不能先完成');
      expect(db.backgroundWork.inFlightLabels, <String>['test.live']);

      release.complete();
      await closing;
      await work;
      expect(exited, isTrue);
    });

    test('开关关着（生产）：不推进的 Zone 里的工作关库也一直等', () async {
      final FushiDatabase db = _memoryDb();
      final _ParkedZone parked = _ParkedZone();
      final List<String> log = <String>[];
      (await startParkedWork(db, parked, log)).complete();

      bool closed = false;
      final Future<void> closing = db.close().then((_) => closed = true);
      for (int i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(closed, isFalse);

      for (int i = 0; i < 5 && !closed; i++) {
        parked.flush();
        await Future<void>.delayed(Duration.zero);
      }
      await closing.timeout(const Duration(seconds: 5));
      expect(log, isNot(contains('written')));
    });
  });

  // BUG-5853：widget 测试里，停在已结束 FakeAsync 里的查询曾占着 drift 的开库锁
  // （`DelegatedDatabase._openingLock`，每条查询的 ensureOpen 与 close 共用）不放，之后的
  // 查询与关库都永远等不到。库开好之后 ensureOpen 不再进那把锁：停住的只是那一条查询自己。
  group('开好之后查询不经开库锁互相牵连', () {
    test('停在不推进的 Zone 里的查询：别的查询照常返回，关库不挂', () async {
      final FushiDatabase db = _memoryDb();
      // 在真事件循环里开库。
      await db.customSelect('SELECT 1').get();

      final _ParkedZone parked = _ParkedZone();
      bool parkedDone = false;
      parked.zone.run(() {
        unawaited(
          db.customSelect('SELECT 2').get().then((_) => parkedDone = true),
        );
      });
      expect(parkedDone, isFalse);

      // 真事件循环里的查询不排在那条停住的查询后面。
      final List<QueryRow> rows = await db
          .customSelect('SELECT 3 AS v')
          .get()
          .timeout(const Duration(seconds: 5));
      expect(rows.single.read<int>('v'), 3);

      await db.close().timeout(const Duration(seconds: 5));
      expect(parkedDone, isFalse);
    });
  });
}
