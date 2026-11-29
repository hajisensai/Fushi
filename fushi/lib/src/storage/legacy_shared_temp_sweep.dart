// 桌面旧版本留在**共享**临时目录里的固定名目录，启动后清一次（架构重构 D5）。
//
// 专属临时根落地之前，Fushi 的固定名临时目录（`fushi_word_audio`、`fushi_mining_tts`…）
// 直接建在 `%TEMP%` / `/tmp` / macOS 的 `~/Library/Caches` 里。现在它们都在专属临时根
// 之下，旧位置那几份没人再读、存储页也看不到（共享目录不归存储页管），不清就永远躺着。
//
// 只认登记表里的名字，而且只认带 `fushi` / `hibiki` 字样的（fushi_core
// `legacySharedTempLeftovers`）：共享目录里叫通用名字的东西可能是别的程序的。移动端的
// 临时目录本来就在沙盒里、位置没变，不需要这一步。

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart'
    show fushiTestRootPath, legacySharedTempLeftovers, scratchRootDirectory;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 日志 source 标签（不是 i18n key）。
const String kLegacySharedTempSweepSource = 'Storage.legacyTempSweep';

/// 启动后多久开始清：避开首屏与启动期 IO 高峰。
const Duration kLegacySharedTempSweepDelay = Duration(seconds: 45);

/// 登记在临时根 / 专属临时根下的全部顶层名（现名 + 旧名）。
Set<String> registeredTempEntryNames() => <String>{
  ...kAppStorageAreas.topLevelNamesUnder(StorageRootId.temp),
  ...kAppStorageAreas.topLevelNamesUnder(StorageRootId.scratch),
};

/// 清一次 [legacyRoots] 里的旧残留，返回删掉的路径；删不掉的进 [failures]。同步 IO 放
/// 后台 isolate。
Future<List<String>> sweepLegacySharedTemp({
  required List<Directory> legacyRoots,
  required Directory scratchRoot,
  required Set<String> names,
  List<String>? failures,
}) async {
  final ({List<String> deleted, List<String> failed}) result =
      await Isolate.run(() {
        final List<String> deleted = <String>[];
        final List<String> failed = <String>[];
        for (final Directory dir in legacySharedTempLeftovers(
          legacyRoots: legacyRoots,
          names: names,
          scratchRoot: scratchRoot,
        )) {
          try {
            dir.deleteSync(recursive: true);
            deleted.add(dir.path);
          } on FileSystemException catch (e) {
            // 别的进程（还开着的旧版本）正用着：留给下次启动。
            failed.add('${dir.path}: $e');
          }
        }
        return (deleted: deleted, failed: failed);
      }, debugName: 'legacy-temp-sweep');
  failures?.addAll(result.failed);
  return result.deleted;
}

/// 生产启动时调一次。只在桌面、且不在隔离测试根下跑（测试根下的进程不该去动真实的
/// 系统临时目录）。
void scheduleLegacySharedTempSweep() {
  if (!isDesktopPlatform || fushiTestRootPath() != null) return;
  Timer(kLegacySharedTempSweepDelay, () async {
    try {
      final List<String> failures = <String>[];
      final List<String> deleted = await sweepLegacySharedTemp(
        legacyRoots: await AppPaths.legacySharedTempRoots(),
        scratchRoot: scratchRootDirectory(),
        names: registeredTempEntryNames(),
        failures: failures,
      );
      if (deleted.isNotEmpty || failures.isNotEmpty) {
        ErrorLogService.instance.logDiagnostic(
          kLegacySharedTempSweepSource,
          'deleted=${deleted.length} failed=${failures.length}'
          '${failures.isEmpty ? '' : '\n${failures.join('\n')}'}',
        );
      }
    } on Object catch (e, st) {
      ErrorLogService.instance.log(kLegacySharedTempSweepSource, e, st);
    }
  });
}
