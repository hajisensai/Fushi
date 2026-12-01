import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart' show fushiDatabaseFileName;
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
/// - 事后整库导出与单个开库方跑完的结果相同。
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
    await openWithCurrentCode(single);
    final String expected = dumpDatabaseFile(
      p.join(single.path, fushiDatabaseFileName),
    );

    for (int round = 0; round < 3; round++) {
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

      // 失败的那一方（若有）下次启动照常开库：再开一次，确认库已是终态。
      await openWithCurrentCode(dir);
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

/// 并发升级时后到一方允许得到的类型化失败：按**真实类型**判，不按类型名或消息字符串——
/// 后者会把包着它的 `DriftRemoteException`（或任何消息里恰好带这个词的异常）一起放过。
/// 开库方拿到的异常就是生产调用方拿到的那个（[openWithCurrentCode] 不拆包），所以生产
/// 开库拦截器没把它还原成类型时这里照样红。P0 落地该异常类型前没有允许的失败。
bool isTypedConcurrentUpgradeFailure(Object e) => false;
