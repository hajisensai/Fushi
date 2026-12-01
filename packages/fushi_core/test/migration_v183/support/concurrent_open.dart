// 并发升级用例（`concurrent_upgrade_test.dart`）与它起的开库子进程
// （`open_db_process.dart`）共用的协议：子进程的一行输出、开库结果的分类。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show DatabaseHostContext, V183UpgradeBusyException;
import 'package:path/path.dart' as p;

import 'fixture_db.dart';

/// 子进程编译、装好原生库后打出的第一行：此后从 stdin 逐行收库目录。
const String kOpenProcessReady = 'open-process-ready';

/// 子进程每开完一个库打一行：`<前缀><结果>`，结果见 [kOpened] / [kUpgradeBusy] /
/// `error <类型>: <消息>`。
const String kOpenOutcomePrefix = 'open-outcome ';

/// 一方开库成功。
const String kOpened = 'ok';

/// 一方得到「主程序正在升级数据」的类型化失败。
const String kUpgradeBusy = 'upgrade-busy';

/// 开库方的角色：生产上真实的跨进程组合是 Android 主进程与 `:popup` 进程（设计 §7.4）。
enum OpenRole {
  /// 主进程（`isMainProcess: true`）。
  main,

  /// `:popup` 进程（`isMainProcess: false`）。
  popup;

  /// 是不是主进程。
  bool get isMainProcess => this == OpenRole.main;
}

/// 子进程入口文件（绝对路径）。
String get openProcessEntry => p.join(
  fushiCoreTestDirectory,
  'migration_v183',
  'support',
  'open_db_process.dart',
);

/// 用当前代码按 [role]、按生产口径（升级前快照开启，`snapshotBeforeV183: true`）打开
/// [dir] 里的库，返回一行结果（[kOpened] / [kUpgradeBusy] / `error <类型>: <消息>`，消息
/// 压成一行）。快照在任何 SQL 锁之外执行，正是两方最容易互相踩的一步，所以并发用例必须
/// 走生产口径而不是测试默认。
Future<String> openAndClassify(Directory dir, OpenRole role) async {
  try {
    await openWithCurrentCode(
      dir,
      isMainProcess: role.isMainProcess,
      hostContext: DatabaseHostContext.forTests(snapshotBeforeV183: true),
    );
    return kOpened;
  } on Object catch (e) {
    if (isTypedConcurrentUpgradeFailure(e)) return kUpgradeBusy;
    return 'error ${e.runtimeType}: ${'$e'.replaceAll(RegExp(r'\s+'), ' ')}';
  }
}

/// 并发升级时后到一方允许得到的类型化失败：按**真实类型**判，不按类型名或消息字符串——
/// 后者会把包着它的 `DriftRemoteException`（或任何消息里恰好带这个词的异常）一起放过。
/// 开库方拿到的异常就是生产调用方拿到的那个（[openWithCurrentCode] 不拆包），所以生产
/// 开库拦截器没把它还原成类型时这里照样红。「主程序正在升级数据」是
/// [V183UpgradeBusyException]（快照锁被对方持有、或段事务里的 `SQLITE_BUSY`），之外的
/// 任何失败都算红。
bool isTypedConcurrentUpgradeFailure(Object e) => e is V183UpgradeBusyException;
