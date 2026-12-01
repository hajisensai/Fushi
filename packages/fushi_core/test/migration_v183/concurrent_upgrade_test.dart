import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart'
    show
        DatabaseHostContext,
        V183UpgradeBusyException,
        fushiDatabaseFileName,
        kV183SnapshotSuffix;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fixture_db.dart';

/// 两个开库方同时升级同一个旧库（设计 §7.4「主进程 + `:popup`」）。
///
/// 两个开库方各在自己的 isolate 里、各用自己的 [FushiDatabase]（各自的后台连接，主进程
/// `isMainProcess: true`、`:popup` 为 false）同时打开同一个 v182 fixture 副本。判据：
/// - 每一方要么开库成功，要么失败为 [isTypedConcurrentUpgradeFailure] 认的类型化失败
///   （「主程序正在升级数据」），不得出现未分类的 `SQLITE_BUSY` 等异常；
/// - 至少一方成功；
/// - 事后整库导出与单个开库方跑完的结果相同；
/// - 升级前快照（§2.4，生产口径 `snapshotBeforeV183: true`）是完整的 182 形态库：能打开、
///   `user_version = 182`、整库导出与 fixture 逐字节相同，且不留暂存件。快照在任何 SQL 锁
///   之外执行，正是两方最容易互相踩的一步，所以这条用例必须走生产口径而不是测试默认。
///
/// 为什么是 isolate 而不是子进程：`sqlite3` 3.x 的原生库经 build hook 交付，测试里起的
/// 裸 `dart` 子进程拿不到它（`No available native assets`）。SQLite 的锁语义是按连接
/// （文件句柄 + 进程内 inode 锁表）判的，两个独立连接与两个进程在写锁 / busy 上的行为
/// 相同；`FushiDatabase` 里「主进程 / `:popup`」的分支由 `isMainProcess` 区分，这里两种都开。
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v183_conc_'));
  tearDown(() => deleteTempDir(tmp));

  Future<String> openInIsolate(String dir, {required bool isMainProcess}) =>
      Isolate.run(() async {
        try {
          await openWithCurrentCode(
            Directory(dir),
            isMainProcess: isMainProcess,
            hostContext: DatabaseHostContext.forTests(snapshotBeforeV183: true),
          );
          return kOpened;
        } on Object catch (e) {
          return isTypedConcurrentUpgradeFailure(e)
              ? kUpgradeBusy
              : 'error ${e.runtimeType}: $e';
        }
      });

  test('主进程与 :popup 同时升级同一个 v182 库', () async {
    final Directory single = Directory(p.join(tmp.path, 'single'))
      ..createSync();
    materializeFixture(ReleaseFixture.v182, single);
    final String fixtureDump = dumpDatabaseFile(
      p.join(single.path, fushiDatabaseFileName),
      volatileColumns: const <String>{},
    );
    await openWithCurrentCode(
      single,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeV183: true),
    );
    final String expected = dumpDatabaseFile(
      p.join(single.path, fushiDatabaseFileName),
    );

    for (int round = 0; round < 5; round++) {
      final Directory dir = Directory(p.join(tmp.path, 'round_$round'))
        ..createSync();
      materializeFixture(ReleaseFixture.v182, dir);

      final List<String> outcomes = await Future.wait(<Future<String>>[
        openInIsolate(dir.path, isMainProcess: true),
        openInIsolate(dir.path, isMainProcess: false),
      ]);
      for (final String outcome in outcomes) {
        expect(
          outcome == kOpened || outcome == kUpgradeBusy,
          isTrue,
          reason: '第 $round 轮：并发升级出现未分类的失败：$outcome',
        );
      }
      expect(outcomes, contains(kOpened), reason: '第 $round 轮两方都没开成：$outcomes');

      // 快照只能是两方之一完整写出的那一份 182 形态库，不能是半截暂存件改名来的。
      final String dbPath = p.join(dir.path, fushiDatabaseFileName);
      final File snapshot = File('$dbPath$kV183SnapshotSuffix');
      expect(snapshot.existsSync(), isTrue, reason: '第 $round 轮：没有升级前快照');
      expect(
        File('${snapshot.path}.tmp').existsSync(),
        isFalse,
        reason: '第 $round 轮：快照暂存件残留',
      );
      final sqlite3.Database snap = sqlite3.sqlite3.open(
        snapshot.path,
        mode: sqlite3.OpenMode.readOnly,
      );
      try {
        expect(
          snap.select('PRAGMA user_version').first.values.first,
          182,
          reason: '第 $round 轮：快照不是 182 形态',
        );
        expect(
          snap.select('PRAGMA integrity_check').first.values.first,
          'ok',
          reason: '第 $round 轮：快照库损坏',
        );
      } finally {
        snap.close();
      }
      expect(
        dumpDatabaseFile(snapshot.path, volatileColumns: const <String>{}),
        fixtureDump,
        reason: '第 $round 轮：快照内容与 v182 fixture 不同',
      );

      // 失败的那一方（若有）下次启动照常开库：再开一次，确认库已是终态。
      await openWithCurrentCode(
        dir,
        hostContext: DatabaseHostContext.forTests(snapshotBeforeV183: true),
      );
      expect(
        dumpDatabaseFile(p.join(dir.path, fushiDatabaseFileName)),
        expected,
        reason: '第 $round 轮：并发升级后的库与单方升级的结果不同',
      );
    }
  });
}

/// 一方开库成功。
const String kOpened = 'ok';

/// 一方得到「主程序正在升级数据」的类型化失败。
const String kUpgradeBusy = 'upgrade-busy';

/// 并发升级时后到一方允许得到的类型化失败：「主程序正在升级数据」（`runner.dart` 把段事务
/// 里的 `SQLITE_BUSY` 译成 [V183UpgradeBusyException]）。按**真实类型**判，不按类型名或
/// 消息字符串——后者会把包着它的 `DriftRemoteException`（或任何消息里恰好带这个词的异常）
/// 一起放过。开库方拿到的异常就是生产调用方拿到的那个（[openWithCurrentCode] 不拆包），
/// 所以生产开库拦截器没把它还原成原类型时这里照样红。之外的任何失败都算红。
bool isTypedConcurrentUpgradeFailure(Object e) => e is V183UpgradeBusyException;
