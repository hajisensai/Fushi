// 并发升级用例（`concurrent_upgrade_test.dart`）与它起的开库子进程
// （`open_db_process.dart`）共用的协议：子进程的一行输出、开库结果的分类。
import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show V183UpgradeBusyException;
import 'package:path/path.dart' as p;

import '../../support/dart_executable.dart';
import 'fixture_db.dart';

/// 子进程启动后打出的第一行：此后从 stdin 逐行收库目录。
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

/// 用 `dart build cli` 把 [openProcessEntry] 编进 `<outDir>/bundle/`，返回可执行文件路径。
///
/// 不用 `dart run <脚本>` 起 JIT 子进程：JIT 子进程的 sqlite3 映射来自 workspace 共享的
/// `.dart_tool/native_assets.yaml`（kernel service 在 package_config 旁边读），它由最后一个
/// `dart run` / `dart test` 写、指向那个进程自己的 `dart_native_assets_*` 临时目录，进程退出时
/// 目录即删；`dart run` 先写后编，中间被并发的另一个 dartdev 进程改写，就会映射到别人的、随时
/// 消失的目录。`dart build cli` 把 native assets 打进 `bundle/lib/`，映射属于产物自己；
/// 两个角色跑同一个产物，也只编译一次。
Future<String> buildOpenProcessExecutable(String outDir) async {
  final ProcessResult r = await Process.run(dartExecutable(), <String>[
    'build',
    'cli',
    '--target',
    openProcessEntry,
    '-o',
    outDir,
  ], workingDirectory: p.dirname(fushiCoreTestDirectory));
  if (r.exitCode != 0) {
    throw StateError(
      'dart build cli 失败 ${r.exitCode}:\n${r.stdout}\n${r.stderr}',
    );
  }
  final String exe = p.join(
    outDir,
    'bundle',
    'bin',
    Platform.isWindows ? 'open_db_process.exe' : 'open_db_process',
  );
  if (!File(exe).existsSync()) {
    throw StateError('dart build cli 没产出 $exe:\n${r.stdout}');
  }
  return exe;
}

/// 用当前代码按 [role] 打开 [dir] 里的库，返回一行结果（[kOpened] / [kUpgradeBusy] /
/// `error <类型>: <消息>`，消息压成一行）。
Future<String> openAndClassify(Directory dir, OpenRole role) async {
  try {
    await openWithCurrentCode(dir, isMainProcess: role.isMainProcess);
    return kOpened;
  } on Object catch (e) {
    if (isTypedConcurrentUpgradeFailure(e)) return kUpgradeBusy;
    return 'error ${e.runtimeType}: ${'$e'.replaceAll(RegExp(r'\s+'), ' ')}';
  }
}

/// 并发升级时后到一方允许得到的类型化失败：按**真实类型**判，不按类型名或消息字符串——
/// 后者会把包着它的 `DriftRemoteException`（或任何消息里恰好带这个词的异常）一起放过。
/// 开库方拿到的异常就是生产调用方拿到的那个（[openWithCurrentCode] 不拆包），所以生产
/// 开库拦截器没把它还原成类型时这里照样红。唯一允许的失败是 P0 的
/// [V183UpgradeBusyException]（另一进程持有升级锁）。
bool isTypedConcurrentUpgradeFailure(Object e) => e is V183UpgradeBusyException;
