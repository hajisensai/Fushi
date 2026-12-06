// 启动后清一次临时文件的残留（架构重构 D5）。两类：
//
// 1. **已死进程的会话**（所有平台）：专属临时根里每个进程的在途文件各在自己的会话目录
//    下（fushi_core `scratch_root.dart`）。进程被杀时留下的整卷漫画副本、导出暂存，
//    持锁方一死就可以回收；活着的另一个 Fushi 进程（无头服务端、另一个数据根的开发版）
//    的会话拿不到锁，原样留着。
// 2. **桌面旧版本留在共享临时目录里的固定名目录 / 文件**：专属临时根落地之前，Fushi 的
//    固定名临时目录（`fushi_word_audio`、`fushi_mining_tts`…）直接建在 `%TEMP%` /
//    `/tmp` / macOS 的 `~/Library/Caches` 里。现在它们都在专属临时根之下，旧位置那几份
//    没人再读、存储页也看不到（共享目录不归存储页管），不清就永远躺着。只认登记表里的
//    名字与 [kRetiredSharedTempNames]，而且只认带 `fushi` / `hibiki` 字样的（fushi_core
//    `legacySharedTempLeftovers`）：共享目录里叫通用名字的东西可能是别的程序的。移动端
//    的临时目录本来就在沙盒里、位置没变，不需要这一步。

import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show
        fushiTestRootPath,
        legacySharedTempLeftovers,
        reclaimDeadScratchSessionsSync,
        scratchRootDirectory,
        runIsolateWithRoots;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 日志 source 标签（不是 i18n key）。
const String kScratchRootSweepSource = 'Storage.scratchSweep';

/// 启动后多久开始清：避开首屏与启动期 IO 高峰。
const Duration kScratchRootSweepDelay = Duration(seconds: 45);

/// 登记表里已经没有、旧版本用过的固定名：区域不存在了，名字还留在用户盘上。
///
/// - `fushi_scratch`：被删掉的旧区域 `<path_provider 临时目录>/fushi_scratch`（Windows
///   上它与现在的专属临时根是同一个目录，清扫按路径跳过；macOS 的
///   `~/Library/Caches/fushi_scratch`、Linux 的 `/tmp/fushi_scratch` 是残留）。
/// - `fushi_source_scan`：来源扫描自己的会话根，已并进专属临时根的进程会话。
const Set<String> kRetiredSharedTempNames = <String>{
  'fushi_scratch',
  'fushi_source_scan',
};

/// 旧版本可能留在共享临时目录里的全部顶层名：登记在临时根 / 专属临时根下的（现名 +
/// 旧名），加上 [kRetiredSharedTempNames]。
Set<String> legacySharedTempEntryNames() => <String>{
  ...kAppStorageAreas.topLevelNamesUnder(StorageRootId.temp),
  ...kAppStorageAreas.topLevelNamesUnder(StorageRootId.scratch),
  ...kRetiredSharedTempNames,
};

/// 一次清扫的结果。
typedef ScratchRootSweepResult = ({List<String> deleted, List<String> failed});

/// 清一次：[scratchRoot] 下已死进程的会话，加上 [legacyRoots] 里的旧残留。返回删掉的
/// 路径与删不掉的（别的进程——还开着的旧版本——正用着，留给下次启动）。同步 IO 放后台
/// isolate。
Future<ScratchRootSweepResult> sweepScratchRoot({
  required Directory scratchRoot,
  required List<Directory> legacyRoots,
  required Set<String> legacyNames,
}) => runIsolateWithRoots(() {
  final List<String> failed = <String>[];
  final List<String> deleted = reclaimDeadScratchSessionsSync(
    scratchRoot,
    failures: failed,
  );
  for (final FileSystemEntity entity in legacySharedTempLeftovers(
    legacyRoots: legacyRoots,
    names: legacyNames,
    scratchRoot: scratchRoot,
  )) {
    try {
      entity.deleteSync(recursive: true);
      deleted.add(entity.path);
    } on FileSystemException catch (e) {
      failed.add('${entity.path}: $e');
    }
  }
  return (deleted: deleted, failed: failed);
}, debugName: 'scratch-root-sweep');

/// 生产启动时调一次。旧残留那一半只在桌面、且不在隔离测试根下做（测试根下的进程不该
/// 去动真实的系统临时目录）。
void scheduleScratchRootSweep() {
  Timer(kScratchRootSweepDelay, () async {
    try {
      final bool legacy = isDesktopPlatform && fushiTestRootPath() == null;
      final ScratchRootSweepResult result = await sweepScratchRoot(
        scratchRoot: scratchRootDirectory(),
        legacyRoots: legacy
            ? await AppPaths.legacySharedTempRoots()
            : const <Directory>[],
        legacyNames: legacySharedTempEntryNames(),
      );
      if (result.deleted.isNotEmpty || result.failed.isNotEmpty) {
        ErrorLogService.instance.logDiagnostic(
          kScratchRootSweepSource,
          'deleted=${result.deleted.length} failed=${result.failed.length}'
          '${result.failed.isEmpty ? '' : '\n${result.failed.join('\n')}'}',
        );
      }
    } on Object catch (e, st) {
      ErrorLogService.instance.log(kScratchRootSweepSource, e, st);
    }
  });
}
