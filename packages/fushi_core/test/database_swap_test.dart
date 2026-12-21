// 换库协议（拍板 design-db-swap-handover，`database_swap.dart`）：开着库的连接持开库共享锁，
// 换库只经 runDatabaseSwap 拿排他锁；拿不到先让别的进程交出库、再试一次，还拿不到整体拒绝。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/database_swap.dart'
    show DatabaseOpenLock;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compiled_script.dart';

void main() {
  late Directory tmp;
  late String dir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('db_swap_');
    dir = tmp.path;
  });

  tearDown(() {
    registerDatabaseHolderEviction(null);
    tmp.deleteSync(recursive: true);
  });

  test('锁文件名以主库名为前缀，落在库目录里', () {
    expect(kDatabaseOpenLockFileName, '$fushiDatabaseFileName.open.lock');
    expect(databaseOpenLockPath(dir), p.join(dir, kDatabaseOpenLockFileName));
  });

  group('同一进程', () {
    test('开着的库占着共享锁：换库被拒、换库体不跑；关库后立刻能换', () async {
      final FushiDatabase db = FushiDatabase(dir);
      await db.customSelect('SELECT 1').get();
      bool ran = false;
      await expectLater(
        runDatabaseSwap<void>(dir, (_) async => ran = true),
        throwsA(isA<DatabaseSwapBusyException>()),
      );
      expect(ran, isFalse);
      // close 等开库 isolate 真的退出、锁已放：紧接着换库不撞锁。
      await db.close();
      await runDatabaseSwap<void>(dir, (_) async => ran = true);
      expect(ran, isTrue);
    });

    test('拿不到锁时调登记的交出做法一次，交出之后换库照常进行', () async {
      final FushiDatabase db = FushiDatabase(dir);
      await db.customSelect('SELECT 1').get();
      int evictions = 0;
      registerDatabaseHolderEviction(() async {
        evictions++;
        await db.close();
      });
      final int result = await runDatabaseSwap<int>(dir, (_) async => 42);
      expect(result, 42);
      expect(evictions, 1);
    });

    test('交出之后仍有连接开着：只试一次就整体拒绝', () async {
      final DatabaseOpenLock holder = DatabaseOpenLock.acquireShared(dir);
      int evictions = 0;
      registerDatabaseHolderEviction(() async => evictions++);
      bool ran = false;
      await expectLater(
        runDatabaseSwap<void>(dir, (_) async => ran = true),
        throwsA(isA<DatabaseSwapBusyException>()),
      );
      expect(evictions, 1);
      expect(ran, isFalse);
      holder.release();
    });

    test('换库途中本进程开活库（回灌设置）不受拦，嵌套换库沿用外层租约', () async {
      await runDatabaseSwap<void>(dir, (DatabaseSwapLease outer) async {
        final FushiDatabase db = FushiDatabase(dir);
        await db.customSelect('SELECT 1').get();
        await db.close();
        await runDatabaseSwap<void>(dir, (DatabaseSwapLease inner) async {
          expect(identical(inner, outer), isTrue);
        });
      });
      // 外层放锁之后别人照常能开。
      DatabaseOpenLock.acquireShared(dir).release();
    });

    test('换库体抛错也放锁', () async {
      await expectLater(
        runDatabaseSwap<void>(dir, (_) async => throw StateError('boom')),
        throwsStateError,
      );
      DatabaseOpenLock.acquireShared(dir).release();
      expect(File(databaseOpenLockPath(dir)).readAsStringSync(), isEmpty);
    });

    test('vacate 放锁并删掉旧目录里的锁文件', () async {
      await runDatabaseSwap<void>(dir, (DatabaseSwapLease lease) async {
        expect(File(databaseOpenLockPath(dir)).existsSync(), isTrue);
        lease.vacate();
        expect(File(databaseOpenLockPath(dir)).existsSync(), isFalse);
      });
    });
  });

  group('别的进程（真的子进程）', () {
    // 子进程脚本在 setUpAll 里编成 kernel 快照一次（见 support/compiled_script.dart）。
    final CompiledDartScript child = compiledDartScript(
      'test/support/database_swap_child.dart',
    );
    Future<({Process process, Stream<String> lines})> spawn(String mode) async {
      final Process process = await child.start(<String>[dir, mode]);
      final Stream<String> lines = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream();
      unawaited(process.stderr.drain<void>());
      return (process: process, lines: lines);
    }

    test('别的进程开着库：换库先请它交出（结束进程），等它退出后换库成功', () async {
      final (:Process process, :Stream<String> lines) = await spawn(
        'hold-open',
      );
      expect(await lines.first.timeout(const Duration(minutes: 2)), 'held');
      // 没登记交出做法时直接拒绝。
      await expectLater(
        runDatabaseSwap<void>(dir, (_) async {}),
        throwsA(isA<DatabaseSwapBusyException>()),
      );
      // 登记的做法与 Android 主进程相同：结束持有进程、等它退出（内核放掉它的锁）。
      registerDatabaseHolderEviction(() async {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      });
      bool ran = false;
      await runDatabaseSwap<void>(dir, (_) async => ran = true);
      expect(ran, isTrue);
    });

    test('BUG-6060：换库进程崩溃后共享锁拒开，恢复持排他锁回灌后才放行', () async {
      final (:Process process, :Stream<String> lines) = await spawn(
        'crash-restore',
      );
      expect(await lines.first, 'marked');
      expect(await process.exitCode, 42);
      final File marker = File(
        p.join(dir, databaseRestorePendingMarkerFileName),
      );
      expect(marker.existsSync(), isTrue);
      final refused = await spawn('try-open');
      expect(await refused.lines.first, 'busy:$kDatabaseSwapStepId');
      expect(await refused.process.exitCode, 0);
      for (final bool primary in <bool>[false, true]) {
        final FushiDatabase db = FushiDatabase(dir, isMainProcess: primary);
        final Matcher busy = throwsA(
          isA<V183UpgradeBusyException>().having(
            (V183UpgradeBusyException e) => e.segmentId,
            'step',
            kDatabaseSwapStepId,
          ),
        );
        await expectLater(db.customSelect('SELECT 1').get(), busy);
        await expectLater(db.close(), busy);
      }
      expect(File(fushiDatabasePathIn(dir)).existsSync(), isFalse);
      await runDatabaseSwap<void>(dir, (_) async {
        final FushiDatabase db = FushiDatabase(dir);
        await db.customSelect('SELECT 1').get();
        await db.close();
        await marker.delete();
      });
      final opened = await spawn('try-open');
      expect(await opened.lines.first, 'opened');
      expect(await opened.process.exitCode, 0);
    });

    test('换库进行中别的进程开库被拒（swap），放锁后照常能开', () async {
      await runDatabaseSwap<void>(dir, (_) async {
        final (:Process process, :Stream<String> lines) = await spawn(
          'try-open',
        );
        expect(
          await lines.first.timeout(const Duration(minutes: 2)),
          'busy:$kDatabaseSwapStepId',
        );
        expect(await process.exitCode, 0);
      });
      final (:Process process, :Stream<String> lines) = await spawn('try-open');
      expect(await lines.first.timeout(const Duration(minutes: 2)), 'opened');
      expect(await process.exitCode, 0);
    });
  });
}
