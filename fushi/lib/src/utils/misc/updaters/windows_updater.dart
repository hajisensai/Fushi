/// Windows 自更新：选 Inno 安装包；安装经 `fushi_update_launcher` 交接（等本进程退出、
/// 必要时 UAC 提权、锁文件后复核哈希），并负责安装诊断（注册表安装位置、占用进程）。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/galgame_helper_installer.dart'
    show kGalgameHelperInstallDirectoryName;
import 'package:fushi/src/platform/app_exit_coordinator.dart';
import 'package:fushi/src/platform/desktop/windows_native_pre_exit.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/src/utils/misc/update_handoff.dart';
import 'package:fushi/src/utils/misc/update_transfer.dart';
import 'package:fushi_engine/platform/desktop/windows_process_query.dart';
import 'package:fushi_engine/utils/misc/helper_process_registry.dart';
import 'package:fushi_core/sha256_digest.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';

/// 本平台的包 = Inno 安装包；轨道判据在 release 模型的 [assetMatchesChannel]。
bool _windowsAssetMatchesChannel(String name, UpdateChannel channel) =>
    name.endsWith('-windows-setup.exe') && assetMatchesChannel(name, channel);

class WindowsUpdater extends PlatformUpdater {
  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => true;

  @override
  bool get restartsAfterInstall => true;

  @override
  AppStorageArea get updateDownloadsArea => AppStorageArea.updateDownloads;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async {
    for (final UpdateAsset asset in downloadableReleaseAssets(assets)) {
      if (_windowsAssetMatchesChannel(asset.name, channel)) return asset;
    }
    return null;
  }

  @override
  Future<bool> shouldBackOffAutoInstall({
    required String version,
    required Directory updatesDir,
  }) async {
    final File marker = WindowsUpdateHandoff.markerFile(updatesDir);
    if (await WindowsUpdateHandoff.shouldBackOffAutoInstall(
      markerFile: marker,
      candidateVersion: version,
    )) {
      return true;
    }
    // BUG-6881：即便线上刚发了更新的构建，只要上一轮更新交接仍在运行，
    // 自动安装也必须退避，绝不并发拉起第二条更新链。
    final WindowsUpdateHandoffRecord? pending = await WindowsUpdateHandoff.read(
      marker,
    );
    return isWindowsUpdateInProgress(pendingLauncherPid: pending?.launcherPid);
  }

  @override
  Future<void> apply(File file, String version) async {
    await WindowsInstaller.runAndExit(
      file.path,
      targetVersion: version,
      handoffMarkerFile: WindowsUpdateHandoff.markerFile(file.parent),
      expectedSha256: UpdateDownloadTrust.verifiedSha256For(file),
    );
  }

  @override
  bool get hasInstallerHandoff => true;

  @override
  Future<UpdateHandoffOutcome?> reconcileHandoff({
    required String currentVersion,
    required Directory updatesDir,
  }) async {
    final WindowsUpdateHandoffResult? result =
        await WindowsUpdateHandoff.reconcile(
          markerFile: WindowsUpdateHandoff.markerFile(updatesDir),
          currentVersion: currentVersion,
          isUpdateInProgress: (WindowsUpdateHandoffRecord record) =>
              isWindowsUpdateInProgress(pendingLauncherPid: record.launcherPid),
        );
    if (result == null) return null;
    final bool installed =
        result.status == WindowsUpdateHandoffStatus.installed;

    // TODO-1089 根因修复：握手确认已成功安装到目标版本时，被这次更新安装的 setup.exe
    // 生命周期就此终结——立刻回收它，而不是等 7 天 GC 兜底（BUG-517）。纯函数守卫：仅
    // 安装成功分支、路径非空、且必须是 updates 根目录下的直属文件才删，绝不越界删任意路径。
    final String? installerToDelete = installerToDeleteAfterSuccessfulHandoff(
      installed: installed,
      installerPath: result.record.installerPath,
      updatesDirPath: updatesDir.path,
    );
    if (installerToDelete != null) {
      try {
        final File installer = File(installerToDelete);
        if (await installer.exists()) await installer.delete();
      } catch (e, stack) {
        // best-effort：删失败（AV/索引器占用等）不影响成功提示；下次 7 天 GC 兜底。
        ErrorLogService.instance.log(
          'UpdateChecker.windowsHandoff.deleteInstaller',
          e,
          stack,
        );
      }
    }

    // TODO-1149 根因修复：安装成功时被这次更新用的下载 `.staging` 暂存根也生命周期终结
    // （promote 只删了内层 {id} 子目录，留下空根）——与安装包一起立刻回收。纯函数守卫同
    // 安装包：仅安装成功、路径为 updates 根直属文件、按命名规则重建的 `.staging` 目录才删。
    final String? stagingDirToDelete = stagingDirToDeleteAfterSuccessfulHandoff(
      installed: installed,
      installerPath: result.record.installerPath,
      updatesDirPath: updatesDir.path,
    );
    if (stagingDirToDelete != null) {
      try {
        final Directory stagingDir = Directory(stagingDirToDelete);
        if (await stagingDir.exists()) {
          await stagingDir.delete(recursive: true);
        }
      } catch (e, stack) {
        // best-effort：删失败（AV/句柄占用等）不影响成功提示；下次 GC 按 mtime 兜底。
        ErrorLogService.instance.log(
          'UpdateChecker.windowsHandoff.deleteStaging',
          e,
          stack,
        );
      }
    }

    ErrorLogService.instance.log(
      'UpdateChecker.windowsHandoff',
      'status=${result.status.name}, target=${result.record.targetVersion}, '
          'current=$currentVersion, installer=${result.record.installerPath}, '
          'launcherPid=${result.record.launcherPid ?? 'unknown'}, '
          'pid=${result.record.installerPid ?? 'unknown'}, '
          'log=${result.record.innoLogPath}, '
          'logExists=${result.record.innoLogExists}, '
          'failureType=${result.record.installerFailureType ?? 'unknown'}',
    );
    return windowsHandoffOutcome(result);
  }
}

/// Windows 交接记录 → 与平台无关的对账结果：正文按状态取，未成功时把安装器失败摘要、
/// Inno 日志、安装位置、占用进程、launcher 写下的提权 / 复核结论逐行列成诊断。
UpdateHandoffOutcome windowsHandoffOutcome(WindowsUpdateHandoffResult result) {
  final WindowsUpdateHandoffRecord record = result.record;
  final UpdateHandoffStatus status = switch (result.status) {
    WindowsUpdateHandoffStatus.installed => UpdateHandoffStatus.installed,
    WindowsUpdateHandoffStatus.incomplete => UpdateHandoffStatus.incomplete,
    WindowsUpdateHandoffStatus.launchFailed => UpdateHandoffStatus.launchFailed,
  };
  final String message = switch (result.status) {
    WindowsUpdateHandoffStatus.installed => t.update_install_success_message(
      version: record.targetVersion,
    ),
    WindowsUpdateHandoffStatus.incomplete =>
      t.update_install_incomplete_message,
    WindowsUpdateHandoffStatus.launchFailed =>
      t.update_install_launch_failed_message(version: record.targetVersion),
  };
  if (status == UpdateHandoffStatus.installed) {
    return UpdateHandoffOutcome(
      status: status,
      targetVersion: record.targetVersion,
      message: message,
    );
  }
  String processPath(WindowsProcessInfo process) =>
      process.path ?? process.name ?? 'unknown';
  final List<UpdateHandoffNote> notes = <UpdateHandoffNote>[
    if (record.installerFailureSummary != null)
      UpdateHandoffNote(
        t.update_install_failure_summary(
          summary: record.installerFailureSummary!,
        ),
        prominent: true,
      ),
    UpdateHandoffNote(
      t.update_install_log_path(path: record.innoLogPath),
      prominent: true,
    ),
    if (record.currentExecutablePath != null)
      UpdateHandoffNote(
        t.update_install_current_executable(
          path: record.currentExecutablePath!,
        ),
      ),
    if (record.targetInstallDir != null)
      UpdateHandoffNote(
        t.update_install_target_dir(path: record.targetInstallDir!),
      ),
    for (final WindowsDetectedInstallLocation location
        in record.detectedInstallLocations)
      if (location.path.isNotEmpty)
        UpdateHandoffNote(
          t.update_install_detected_location(
            source: location.source,
            path: location.path,
          ),
        ),
    if (record.pathMismatchWarning != null)
      UpdateHandoffNote(
        t.update_install_path_mismatch(warning: record.pathMismatchWarning!),
      ),
    for (final WindowsProcessInfo process in record.runningFushiProcesses)
      UpdateHandoffNote(
        t.update_install_running_process(
          pid: process.pid,
          path: processPath(process),
        ),
      ),
    for (final WindowsProcessInfo process in record.libmpvModuleHolders)
      UpdateHandoffNote(
        t.update_install_libmpv_holder(
          pid: process.pid,
          path: processPath(process),
        ),
      ),
    // 被 hook 的游戏 / `--hold` 的 injector host 正占着 helper 组件：这是「更新装不上」
    // 里唯一需要用户去关**游戏**而不是关 Fushi 的一类，必须与 libmpv 占用者分开说（BUG-1675）。
    for (final WindowsProcessInfo process in record.galHookModuleHolders)
      UpdateHandoffNote(
        t.update_install_gal_hook_holder(
          pid: process.pid,
          path: processPath(process),
        ),
      ),
    for (final WindowsInnoDeleteFileFailure failure
        in record.innoLogDeleteFileFailures)
      UpdateHandoffNote(
        t.update_install_deletefile_failure(
          path: failure.path,
          code: failure.code,
        ),
      ),
    if (record.runningFushiProcesses.isNotEmpty ||
        record.libmpvModuleHolders.isNotEmpty ||
        record.galHookModuleHolders.isNotEmpty ||
        record.innoLogDeleteFileFailures.isNotEmpty)
      UpdateHandoffNote(
        t.update_install_manual_close_retry,
        prominent: true,
        selectable: false,
      ),
    if (record.diagnostics.hasLockEvidence)
      UpdateHandoffNote(
        t.update_install_restart_windows_hint,
        prominent: true,
        selectable: false,
      ),
    if (record.launcherPid != null)
      UpdateHandoffNote(
        t.update_install_launcher_pid(pid: record.launcherPid!),
      ),
    if (record.parentExitObserved != null)
      UpdateHandoffNote(
        record.parentExitObserved!
            ? t.update_install_parent_exit_observed
            : t.update_install_parent_exit_not_observed,
        selectable: false,
      ),
    if (record.installerPid != null)
      UpdateHandoffNote(
        t.update_install_installer_pid(pid: record.installerPid!),
      ),
    if (record.innoLogExists != null)
      UpdateHandoffNote(
        record.innoLogExists!
            ? t.update_install_log_observed
            : t.update_install_log_not_observed,
        selectable: false,
      ),
    // 提权安装（BUG-3567）没起来的两种可由用户处置的原因：UAC 被拒、安装包没过
    // launcher 的锁定后哈希复核。字段由 update_launcher.cpp 写入。
    if (record.extraFields['installerElevationDeclined'] == true)
      UpdateHandoffNote(
        t.update_install_elevation_declined,
        prominent: true,
        selectable: false,
      ),
    if (record.extraFields['installerIntegrityCheckFailed'] == true)
      UpdateHandoffNote(
        t.update_install_integrity_failed,
        prominent: true,
        selectable: false,
      ),
    if (record.launchError != null) UpdateHandoffNote(record.launchError!),
  ];
  return UpdateHandoffOutcome(
    status: status,
    targetVersion: record.targetVersion,
    message: message,
    notes: notes,
  );
}

/// Inno Setup 静默安装参数：
/// - `/VERYSILENT` + `/SP-`：抑制整个向导、跳过初始「准备安装」提示。
/// - `/SUPPRESSMSGBOXES`：配合 `/VERYSILENT` 抑制 Inno 的错误/选择弹窗，避免
///   `DeleteFile failed code 5` 把用户留在 Select action。
/// - `/NOCLOSEAPPLICATIONS` + `/NOFORCECLOSEAPPLICATIONS`：禁止 Inno /
///   RestartManager 自动关闭或强制结束任何残留 Fushi / libmpv 持有进程。
/// - `/NORESTARTAPPLICATIONS`：不让 RestartManager 自动拉起被它管理的应用。
/// - `/NORESTART`：禁止安装器重启**操作系统**（我们只想重启 app，不重启系统）。
/// - `/DIR=`：应用内更新只写当前运行 `fushi.exe` 所在目录，不追随注册表或历史路径。
/// - [kWindowsInstallerNoRelaunchSwitch]（仅 [suppressAppRelaunch]）：提权安装时
///   `fushi.iss` 跳过 `[Run]` 自启——被 UAC 提权的安装器拉起的 app 会继承管理员令牌，
///   改由仍是普通权限的 launcher 在安装结束后拉回 app。
List<String> windowsInstallerArgs(
  String installerPath, {
  String? logPath,
  String? targetInstallDir,
  bool suppressAppRelaunch = false,
}) => <String>[
  '/VERYSILENT',
  '/SP-',
  '/SUPPRESSMSGBOXES',
  '/NOCLOSEAPPLICATIONS',
  '/NOFORCECLOSEAPPLICATIONS',
  '/NORESTARTAPPLICATIONS',
  '/NORESTART',
  if (targetInstallDir != null && targetInstallDir.trim().isNotEmpty)
    '/DIR=$targetInstallDir',
  '/LOG=${logPath ?? windowsInstallerLogPath(installerPath)}',
  if (suppressAppRelaunch) kWindowsInstallerNoRelaunchSwitch,
];

/// `fushi.iss` 的 `ShouldLaunchAppAfterInstall` 认的开关名，两侧须一致。
const String kWindowsInstallerNoRelaunchSwitch = '/FUSHINORELAUNCH';

/// launcher 的提权开关：用 UAC（`ShellExecuteExW` + `runas`）启动安装器。
const String kWindowsUpdateLauncherElevateFlag = '--elevate';

/// 提权时必带：安装包应有的 SHA-256（发布方公布的那个）。launcher 以「拒绝写 / 删 /
/// 改名共享」打开安装包、在**持有该句柄**的状态下重算哈希，对得上才经 UAC 拉起，并一直
/// 握着句柄到安装器结束——校验之后、提权执行之前，同用户的其它进程换不掉这个文件
/// （安装包在用户可写的 updates 目录里，BUG-3567）。
const String kWindowsUpdateLauncherInstallerSha256Flag = '--installer-sha256';

const String kWindowsUpdateLauncherExecutable = 'fushi_update_launcher.exe';

/// BUG-6881：Windows 自更新链路的三个跨进程命名互斥量，与 `update_launcher.cpp` /
/// `fushi.iss` / `main.cpp` 逐字一致，由守卫 `windows_installer_launch_gate_guard_test.dart`
/// 钉住。
const String kWindowsUpdateLauncherMutex = 'FushiUpdateLauncherMutex';
const String kWindowsSetupInProgressMutex = 'FushiSetupInProgressMutex';
const String kWindowsInstallInProgressMutex = 'FushiInstallInProgressMutex';

/// Windows 上是否已有更新交接（launcher / Inno Setup / 目录替换门）正在进行中（BUG-6881）。
///
/// 判据合两层：
/// 1. 跨进程命名互斥量（新版 launcher 与安装器始终持有）；
/// 2. 存量旧版 launcher 兼容：旧版 `fushi_update_launcher.exe` 尚未建
///    [kWindowsUpdateLauncherMutex]，若 marker 里记着 [pendingLauncherPid]，再确认
///    该 PID 仍在运行且镜像名以 `fushi_update_launcher` 开头（防 PID 复用误判）。
bool isWindowsUpdateInProgress({
  int? pendingLauncherPid,
  bool Function(String mutexName)? mutexExists,
  WindowsProcessEntry? Function(int pid)? lookupProcessById,
}) {
  final bool Function(String mutexName) probeMutex =
      mutexExists ?? windowsNamedMutexExists;
  if (probeMutex(kWindowsUpdateLauncherMutex) ||
      probeMutex(kWindowsSetupInProgressMutex) ||
      probeMutex(kWindowsInstallInProgressMutex)) {
    return true;
  }
  if (pendingLauncherPid != null && pendingLauncherPid > 0) {
    final WindowsProcessEntry? entry =
        (lookupProcessById ?? windowsProcessById)(pendingLauncherPid);
    if (entry != null &&
        entry.name.toLowerCase().startsWith('fushi_update_launcher')) {
      return true;
    }
  }
  return false;
}

/// 「改名让路」在安装目录里留下的 launcher 残留名（`fushi.iss` 的
/// `MakeWayForRunningLauncher`）。它和 [kWindowsUpdateLauncherExecutable] 是**同一份
/// 可执行映像**，只是换了个文件名，照样能拉起 Inno。
const String kWindowsUpdateLauncherStaleExecutable =
    'fushi_update_launcher.old.exe';

String windowsUpdateLauncherPath({String? currentExecutablePath}) {
  final String executablePath =
      currentExecutablePath ?? Platform.resolvedExecutable;
  final int sep = _lastPathSeparatorIndex(executablePath);
  if (sep < 0) return kWindowsUpdateLauncherExecutable;
  return '${executablePath.substring(0, sep)}'
      '${Platform.pathSeparator}$kWindowsUpdateLauncherExecutable';
}

/// 解析一个**实际存在**的 launcher 可执行文件：先要原件，原件不在就用「改名让路」
/// 留下的 `.old` 残留。两个都没有返回 null（调用方据此抛 not found）。
///
/// 根因（BUG-1831）：BUG-1786 的「改名让路」把 launcher 从「必然存在的文件」变成了
/// **可以永久消失的文件**。改名之后 `fushi_update_launcher.exe` 这个路径是空的，Inno
/// 往里写的是一个**新建**文件——而 Inno 的回滚会删除本次新建的文件（只有被覆盖的文件
/// 才原样保留）。于是任何一次「改名让路后仍然回滚」的安装都留下：原件已改名成 `.old`、
/// 新件被回滚删掉 ⇒ 安装目录里**再也没有** launcher。
///
/// 此后每一次应用内更新都在 `runAndExit` 抛 `update launcher not found`，安装器一次都
/// 起不来（连 Inno 日志都不会产生），BUG-1786 备注里「下一次应用内更新即自愈」的通道
/// 被自己切断，用户只剩手动跑安装包一条路。现场：`{app}` 下只有
/// `fushi_update_launcher.old.exe`，`data\app.so` 停在四天前。
///
/// `.old` 与原件是同一份映像，拿它当 stage 源即可自愈：这次更新照常跑完，Inno 会把
/// 新 launcher 装回原位。
/// 让路残留名的公共前缀。让路目标一旦删不掉就退让到带序号的名字
/// （`fushi_update_launcher.old1.exe`…），所以这里按**前缀**认而不是逐个名字硬编码
/// ——两侧靠一份命名约定对齐，不靠一张必须同步维护的名字清单。
const String kWindowsUpdateLauncherStalePrefix = 'fushi_update_launcher.old';

String? resolveWindowsUpdateLauncherSource({
  required String installedLauncherPath,
  bool Function(String path)? exists,
  List<String> Function(String dirPath)? listDirectory,
}) {
  final bool Function(String path) probe =
      exists ?? (String path) => File(path).existsSync();
  if (probe(installedLauncherPath)) return installedLauncherPath;

  final int sep = _lastPathSeparatorIndex(installedLauncherPath);
  if (sep < 0) return null;
  final String dirPath = installedLauncherPath.substring(0, sep);
  String joined(String name) => '$dirPath${Platform.pathSeparator}$name';

  // 常态残留名优先，命中就不必列目录。
  final String stalePath = joined(kWindowsUpdateLauncherStaleExecutable);
  if (probe(stalePath)) return stalePath;

  // 带序号的退让名（`.old1.exe`…）。名字不固定，只能扫。
  final List<String> Function(String dirPath) list =
      listDirectory ??
      (String path) {
        try {
          return Directory(path)
              .listSync(followLinks: false)
              .whereType<File>()
              .map(
                (File f) =>
                    f.path.substring(_lastPathSeparatorIndex(f.path) + 1),
              )
              .toList();
        } catch (_) {
          return const <String>[];
        }
      };
  final List<String> candidates =
      list(dirPath)
          .where(
            (String name) =>
                name.toLowerCase().startsWith(
                  kWindowsUpdateLauncherStalePrefix,
                ) &&
                name.toLowerCase().endsWith('.exe'),
          )
          .toList()
        ..sort();
  for (final String name in candidates) {
    final String path = joined(name);
    if (probe(path)) return path;
  }
  return null;
}

List<String> windowsUpdateLauncherArgs({
  required String markerPath,
  required int parentProcessId,
  required String installerPath,
  required List<String> installerArgs,
  String? appExecutablePath,
  String? elevatedInstallerSha256,
}) => <String>[
  // 非 null = 经 UAC 提权启动安装器；提权只接受带着已校验哈希的安装包，
  // 所以两者绑成一个参数，不存在「提权但不带哈希」的组合。
  if (elevatedInstallerSha256 != null) ...<String>[
    kWindowsUpdateLauncherElevateFlag,
    kWindowsUpdateLauncherInstallerSha256Flag,
    _requireSha256Hex(elevatedInstallerSha256),
  ],
  '--marker',
  markerPath,
  '--parent-pid',
  '$parentProcessId',
  '--installer',
  installerPath,
  // BUG-1786：launcher 从安装目录外的副本运行，副本同目录没有 fushi.exe，
  // 「安装失败就把 app 拉回来」这一环必须拿到显式路径才不至于失效。
  if (appExecutablePath != null &&
      appExecutablePath.trim().isNotEmpty) ...<String>[
    '--app-exe',
    appExecutablePath,
  ],
  '--',
  ...installerArgs,
];

String _requireSha256Hex(String value) {
  final String normalized = value.trim().toLowerCase();
  if (!isSha256Hex(normalized)) {
    throw ArgumentError.value(
      value,
      'elevatedInstallerSha256',
      'must be a 64-char hex SHA-256 digest',
    );
  }
  return normalized;
}

/// launcher 副本的落地目录名（在 updates 目录下，**安装目录之外**）。
const String kWindowsUpdateLauncherStageDirName = 'launcher';

/// 把 `{app}\fushi_update_launcher.exe` 复制到 [stageRoot]（updates 目录）下的
/// 副本并返回副本路径；任何一步失败都返回 null，由调用方回退到安装目录里的原件。
///
/// 根因（BUG-1786）：launcher 的职责是**在安装目录被整体重写期间存活**——等 app 退出、
/// 拉起 Inno、等 Inno 结束、必要时把 app 拉回来。可它自己就住在那个被重写的目录里，
/// 于是 Inno 复制到 `fushi_update_launcher.exe` 时必然撞上「文件正被使用」：
/// `DeleteFile failed; code 5`，而 `/SUPPRESSMSGBOXES` 让 Inno 对这个「Abort/Retry/
/// Ignore」弹窗**默认取 Abort**，整包回滚。排在它后面的 `data\app.so`（全部 Dart 代码）
/// 与 `flutter_assets\` 一个都装不上，而字母序排在它之前的 `fushi.exe` 已经落地并被保留
/// ——新 exe + 旧 Dart 代码的半更新态，且版本号（读自 exe 资源）显示为新版。
///
/// 修法与 BUG-1708 处理注入运行时同一原则：**谁要在安装期间存活，谁就不能住在安装目录里**。
/// 从副本运行后安装目录里的 launcher 不再被任何进程持有，Inno 可以正常替换它。
Future<String?> stageWindowsUpdateLauncher({
  required String launcherPath,
  required Directory stageRoot,
  Future<void> Function(File source, String destination)? copyFile,
}) async {
  try {
    final File source = File(launcherPath);
    if (!await source.exists()) return null;
    final Directory stageDir = Directory(
      '${stageRoot.path}${Platform.pathSeparator}'
      '$kWindowsUpdateLauncherStageDirName',
    );
    await stageDir.create(recursive: true);
    // 上一轮的副本可能仍被那一次的 launcher 持有（它要活到 Inno 结束）。固定名写不进去
    // 就退让到带序号的名字——绝不因为一个残留副本放弃整次更新。序号有界，避免无限重试。
    for (int attempt = 0; attempt < 8; attempt++) {
      final String name = attempt == 0
          ? kWindowsUpdateLauncherExecutable
          : 'fushi_update_launcher-$attempt.exe';
      final String destination =
          '${stageDir.path}${Platform.pathSeparator}$name';
      try {
        if (copyFile != null) {
          await copyFile(source, destination);
        } else {
          await source.copy(destination);
        }
        return destination;
      } catch (_) {
        // 这个名字占用中，换下一个。
      }
    }
    return null;
  } catch (_) {
    // best-effort：副本失败不阻断更新，回退到安装目录里的原件（退化成旧行为）。
    return null;
  }
}

/// 提权安装时 Inno 日志的落点：安装目录本身（`{app}`）。只在探针判定当前用户在
/// [installDir] 里建不了文件时使用——这正是同用户进程无法在此预置 junction / 硬链接 /
/// 符号链接的保证；普通用户对安装目录有读权限，reconcile 能照常读回。文件名带本次交接
/// 时刻，避免读到上一轮提权安装留下的旧日志；`fushi.iss` 安装成功后清掉其余的
/// [kWindowsElevatedInstallLogPrefix]`*.log`，卸载时一并删除。
String windowsElevatedInstallerLogPath(String installDir, DateTime startedAt) {
  final String dir = installDir.replaceFirst(RegExp(r'[\\/]+$'), '');
  return '$dir${Platform.pathSeparator}'
      '$kWindowsElevatedInstallLogPrefix'
      '${startedAt.toUtc().millisecondsSinceEpoch}.log';
}

/// 与 `fushi.iss` 的 `CleanupStaleElevatedInstallLogs` / `[UninstallDelete]` 一致。
const String kWindowsElevatedInstallLogPrefix = 'fushi-update-install-';

String windowsInstallerLogPath(String installerPath) {
  final int sep = _lastPathSeparatorIndex(installerPath);
  final String dir = sep >= 0 ? installerPath.substring(0, sep) : '';
  final String name = sep >= 0
      ? installerPath.substring(sep + 1)
      : installerPath;
  final String stem = name.toLowerCase().endsWith('.exe')
      ? name.substring(0, name.length - 4)
      : name;
  final String logName = '$stem.install.log';
  if (dir.isEmpty) return logName;
  return '$dir${Platform.pathSeparator}$logName';
}

int _lastPathSeparatorIndex(String path) {
  final int slash = path.lastIndexOf('/');
  final int backslash = path.lastIndexOf(r'\');
  return slash > backslash ? slash : backslash;
}

/// 下载产物是否是真正的 Windows 可执行文件：PE 文件以 DOS「MZ」魔数
/// (0x4D 0x5A) 开头。GFW 下走的 GitHub 代理镜像（ghfast.top / ghproxy）可能用
/// HTTP 200 回一个 HTML 限流/错误页，被原样写进 `fushi-<v>.exe`；把这种字节喂给
/// `Process.start` 在 Windows 上行为不可控（ERROR_BAD_EXE_FORMAT 等），必须先拦掉。
bool isWindowsExecutableHeader(List<int> header) =>
    header.length >= 2 && header[0] == 0x4D && header[1] == 0x5A;

class WindowsInstallerStartedProcess {
  const WindowsInstallerStartedProcess({required this.pid});

  final int? pid;
}

class WindowsInstaller {
  static Future<WindowsInstallerStartedProcess> _startDetachedLauncherProcess(
    String executable,
    List<String> args,
  ) async {
    final Process process = await Process.start(
      executable,
      args,
      mode: ProcessStartMode.detached,
    );
    return WindowsInstallerStartedProcess(pid: process.pid);
  }

  /// 启动延迟 launcher（分离进程）后退出本进程。launcher 等当前 PID 退出后
  /// 再启动 Inno，让安装器看到 AppMutex 已释放。
  ///
  /// 根因修复（Windows 点自动更新崩溃）：
  /// 1. 先校验下载产物确实是 PE 可执行文件，避免把代理 HTML/截断文件喂给
  ///    `Process.start`（曾导致行为不可控）。
  /// 2. 仅当 launcher 进程**确实启动成功**后才 `exit(0)`；启动失败抛
  ///    [UpdateInstallerException]（上层 catch → SnackBar），绝不让本进程在没有
  ///    接班者的情况下静默消失（用户视角即「崩溃」）。
  static Future<void> runAndExit(
    String installerPath, {
    String? targetVersion,
    File? handoffMarkerFile,
    DateTime Function()? now,
    String? currentExecutablePath,
    Future<WindowsInstallerDiagnostics> Function()? collectDiagnostics,
    Future<WindowsInstallerStartedProcess> Function(
      String executable,
      List<String> args,
    )?
    startProcess,
    void Function(int code)? exitProcess,
    Future<WindowsInstallDirWriteProbe> Function(Directory dir)?
    probeInstallDirWritable,
    String? expectedSha256,
    Future<String> Function(File file)? hashFile,
    bool Function(int pid)? grantForegroundTo,
    bool Function()? isUpdateInProgress,
  }) async {
    final WindowsUpdateHandoffRecord? existingHandoff =
        handoffMarkerFile != null
        ? await WindowsUpdateHandoff.read(handoffMarkerFile)
        : null;
    final bool updateAlreadyRunning = isUpdateInProgress != null
        ? isUpdateInProgress()
        : Platform.isWindows &&
              isWindowsUpdateInProgress(
                pendingLauncherPid: existingHandoff?.launcherPid,
              );
    if (updateAlreadyRunning) {
      // BUG-6881：已有更新交接 / 安装器在途，拒绝并发启动第二条链。
      // 刻意不写 marker、不删安装包、不调 _markLaunchFailed：绝不能破坏正在进行中的
      // 那一轮交接记录与安装包。
      ErrorLogService.instance.log(
        'WindowsInstaller.concurrentBlocked',
        'Refusing to start a second Windows update handoff while an update '
            'launcher or installer is already running (target=$targetVersion, '
            'existingLauncherPid=${existingHandoff?.launcherPid ?? 'unknown'}).',
      );
      throw UpdateInstallerException(
        'Another Fushi update installation is already in progress. '
        'Wait for it to finish before retrying.',
      );
    }

    final DateTime Function() clock = now ?? DateTime.now;
    // 提权安装时改写到受保护位置，见 [windowsElevatedInstallerLogPath]。
    String innoLogPath = windowsInstallerLogPath(installerPath);
    final String resolvedExecutablePath =
        currentExecutablePath ?? Platform.resolvedExecutable;
    final Directory currentInstallDir = File(resolvedExecutablePath).parent;
    final bool hasInjectedDiagnostics = collectDiagnostics != null;

    // Validate the downloaded file BEFORE collecting diagnostics. Diagnostics
    // shell out to `reg`, `powershell Get-CimInstance` and `tasklist /M` (a
    // whole-machine module enumeration that costs seconds); spending that on a
    // download we are about to delete is pure waste, and it made the user wait
    // ~10s just to be told "update failed". Failing fast here also means the
    // handoff marker is never written for an installer that can never launch.
    final File installer = File(installerPath);
    try {
      if (!installer.existsSync()) {
        throw UpdateInstallerException('installer not found: $installerPath');
      }
      final List<int> header = await _readHeaderBytes(installer);
      if (!isWindowsExecutableHeader(header)) {
        // 下载的不是真正的安装器（多半是代理返回的 HTML/损坏文件）：删掉脏文件，
        // 抛错让上层提示「更新失败」并保留 app 存活，而不是硬启动一个坏 exe。
        try {
          installer.deleteSync();
        } catch (_) {
          /* best-effort cleanup */
        }
        throw UpdateInstallerException(
          'downloaded file is not a Windows executable: $installerPath',
        );
      }
      // BUG-3567：安装包放在用户可写的 updates 目录里，下载时的校验之后它仍可能被换掉
      // （CLI `update download` 与 `update install` 之间可以隔任意久）。交接前按发布方
      // 公布的哈希再核一次：对不上就删掉、不交接。
      if (expectedSha256 != null) {
        final String expected = expectedSha256.trim().toLowerCase();
        final String actual = (await (hashFile ?? _sha256OfInstaller)(
          installer,
        )).toLowerCase();
        if (actual != expected) {
          try {
            installer.deleteSync();
          } catch (_) {
            /* best-effort cleanup */
          }
          throw UpdateInstallerException(
            'installer SHA-256 mismatch (expected $expected, got $actual): '
            '$installerPath',
          );
        }
      }
    } catch (e, stack) {
      await _markLaunchFailed(handoffMarkerFile, e, clock(), stack);
      rethrow;
    }

    final WindowsInstallerDiagnostics rawDiagnostics =
        collectDiagnostics != null
        ? await collectDiagnostics()
        : Platform.isWindows
        ? await collectWindowsInstallerDiagnostics(
            currentExecutablePath: resolvedExecutablePath,
            currentProcessId: pid,
          )
        : WindowsInstallerDiagnostics(
            currentExecutablePath: resolvedExecutablePath,
            currentInstallDir: currentInstallDir.path,
            targetInstallDir: currentInstallDir.path,
            detectedInstallLocations: <WindowsDetectedInstallLocation>[
              WindowsDetectedInstallLocation(
                source: 'current',
                path: currentInstallDir.path,
              ),
            ],
          );
    final String targetInstallDir =
        rawDiagnostics.targetInstallDir ?? currentInstallDir.path;
    final WindowsInstallerDiagnostics diagnostics = rawDiagnostics.copyWith(
      currentExecutablePath:
          rawDiagnostics.currentExecutablePath ?? resolvedExecutablePath,
      currentInstallDir:
          rawDiagnostics.currentInstallDir ?? currentInstallDir.path,
      targetInstallDir: targetInstallDir,
    );
    final DateTime handoffStartedAt = clock();
    if (targetVersion != null && handoffMarkerFile != null) {
      await WindowsUpdateHandoff.writePending(
        markerFile: handoffMarkerFile,
        targetVersion: targetVersion,
        installerPath: installerPath,
        innoLogPath: innoLogPath,
        startedAt: handoffStartedAt,
        diagnostics: diagnostics,
      );
      ErrorLogService.instance.log(
        'WindowsInstaller.handoff',
        'Prepared Windows update handoff: target=$targetVersion, '
            'installer=$installerPath, targetDir=$targetInstallDir, '
            'log=$innoLogPath',
      );
    }

    try {
      final bool useDelayedLauncher = handoffMarkerFile != null;
      // 安装目录以当前权限写不进去（典型是手动提权装进了 C:\Program Files）：
      // 不再让用户「以管理员身份重开 Fushi」——只把安装器本身经 UAC 提权，app 继续以
      // 普通权限运行。提权只能由 launcher 做（它在 app 退出后才拉起安装器），所以没有
      // launcher 的直启路径仍按旧行为报错。
      //
      // 只有「拒绝访问」才提权：磁盘满、受控文件夹访问、路径坏掉这类失败，管理员权限也
      // 救不了，弹 UAC 只会让用户白点一次再看到同一个失败。提权还要求发布方公布了安装包
      // 的 SHA-256：launcher 会在锁住文件后按它复核，拿不到就不提权执行（BUG-3567）。
      bool elevateInstaller = false;
      final Future<WindowsInstallDirWriteProbe> Function(Directory dir)?
      probeWritable =
          probeInstallDirWritable ??
          (Platform.isWindows ? probeWindowsInstallTargetWritable : null);
      final WindowsInstallDirWriteProbe writeProbe = probeWritable == null
          ? WindowsInstallDirWriteProbe.writable
          : await probeWritable(Directory(targetInstallDir));
      if (writeProbe != WindowsInstallDirWriteProbe.writable) {
        final String? cannotElevateReason =
            writeProbe != WindowsInstallDirWriteProbe.accessDenied
            ? 'the failure is not a permission problem'
            : !useDelayedLauncher
            ? 'there is no update launcher to elevate the installer'
            : expectedSha256 == null
            ? 'the release did not publish a SHA-256 digest for '
                  'the installer, so it cannot be verified before '
                  'running it as administrator'
            : null;
        if (cannotElevateReason != null) {
          throw UpdateInstallerException(
            'Cannot write to installation directory: $targetInstallDir '
            '($cannotElevateReason). Close Fushi and run the installer as '
            'administrator, or reinstall Fushi to a user-writable folder.',
          );
        }
        elevateInstaller = true;
        // 提权的 Inno 不能把日志写进用户可写的 updates 目录：同用户进程可以预先在
        // 那里放 junction / 符号链接，把一次管理员身份的写重定向到任意位置。改写进
        // 安装目录本身——探针刚证明当前用户在那里建不了文件，也就放不了链接；
        // 普通权限仍可读，reconcile 照常按 marker 里的路径读回（BUG-3567）。
        innoLogPath = windowsElevatedInstallerLogPath(
          targetInstallDir,
          handoffStartedAt,
        );
        if (targetVersion != null && handoffMarkerFile != null) {
          await WindowsUpdateHandoff.writePending(
            markerFile: handoffMarkerFile,
            targetVersion: targetVersion,
            installerPath: installerPath,
            innoLogPath: innoLogPath,
            startedAt: handoffStartedAt,
            diagnostics: diagnostics,
          );
        }
        ErrorLogService.instance.log(
          'WindowsInstaller.elevate',
          'Install dir $targetInstallDir is not writable with the current '
              'privileges; the update launcher will start the installer '
              'elevated (UAC) and relaunch Fushi unelevated afterwards.',
        );
      }
      // 先收干净我们自己拉起的辅助子进程（ffmpeg/ffprobe 的可执行文件就在安装目录里），
      // 再把安装交出去。它们不随 app 退出而死（Dart 的 Process.start 不绑 job object），
      // 留一个还在转码的 ffmpeg 就足以让 Inno 在复制阶段 `DeleteFile failed; code 5`
      // 并**整包回滚**——而那时 app 已经退出，用户只看到「关掉了没再打开」（BUG-1708）。
      // 必须在启动 launcher 之前完成：launcher 等到本进程一退出就立刻拉起 Inno。
      final int reaped = await HelperProcessRegistry.instance.terminateAll();
      if (reaped > 0) {
        ErrorLogService.instance.log(
          'WindowsInstaller.reapHelpers',
          'Terminated $reaped helper subprocess(es) before handing off to the '
              'installer (they hold files inside $targetInstallDir).',
        );
      }
      if (Platform.isWindows || hasInjectedDiagnostics) {
        _throwIfWindowsInstallBlocked(diagnostics, innoLogPath);
      }

      final List<String> args = windowsInstallerArgs(
        installerPath,
        logPath: innoLogPath,
        targetInstallDir: Platform.isWindows ? targetInstallDir : null,
        suppressAppRelaunch: elevateInstaller,
      );
      final String installedLauncherPath = windowsUpdateLauncherPath(
        currentExecutablePath: resolvedExecutablePath,
      );
      // BUG-1786：从安装目录**外**的副本运行 launcher。留在安装目录里运行等于自己占着
      // 自己的文件，Inno 复制到它必然 code 5 → /SUPPRESSMSGBOXES 默认 Abort → 整包回滚，
      // data\app.so（全部 Dart 代码）永远装不上。副本失败则退化成旧行为，不阻断更新。
      // BUG-1831：原件可能已被「改名让路 + 本次安装回滚」的组合抹掉，安装目录里只剩
      // `fushi_update_launcher.old.exe`。它是同一份映像，拿它接着走即可自愈；不接受
      // 它就等于让这台机器永远发不出更新（安装器一次都起不来，连日志都不会有）。
      final String launcherSourcePath =
          resolveWindowsUpdateLauncherSource(
            installedLauncherPath: installedLauncherPath,
          ) ??
          installedLauncherPath;
      if (useDelayedLauncher && launcherSourcePath != installedLauncherPath) {
        ErrorLogService.instance.log(
          'WindowsInstaller.staleLauncher',
          'Update launcher missing at $installedLauncherPath; falling back to '
              'the rename-out-of-the-way leftover at $launcherSourcePath '
              '(same image). This install will put the real one back.',
        );
      }
      final String? stagedLauncherPath =
          useDelayedLauncher && Platform.isWindows
          ? await stageWindowsUpdateLauncher(
              launcherPath: launcherSourcePath,
              stageRoot: handoffMarkerFile.parent,
            )
          : null;
      if (useDelayedLauncher) {
        ErrorLogService.instance.log(
          'WindowsInstaller.stageLauncher',
          stagedLauncherPath != null
              ? 'Running update launcher from a staged copy outside the '
                    'install dir: $stagedLauncherPath'
              : 'Staging the update launcher failed; falling back to the '
                    'in-place copy at $installedLauncherPath '
                    '(Inno may abort on it).',
        );
      }
      final String executable = useDelayedLauncher
          ? (stagedLauncherPath ?? launcherSourcePath)
          : installerPath;
      final List<String> launchArgs = useDelayedLauncher
          ? windowsUpdateLauncherArgs(
              markerPath: handoffMarkerFile.path,
              parentProcessId: pid,
              installerPath: installerPath,
              installerArgs: args,
              appExecutablePath: resolvedExecutablePath,
              elevatedInstallerSha256: elevateInstaller ? expectedSha256 : null,
            )
          : args;
      if (useDelayedLauncher &&
          startProcess == null &&
          Platform.isWindows &&
          !File(executable).existsSync()) {
        throw UpdateInstallerException(
          'update launcher not found: $executable',
        );
      }
      ErrorLogService.instance.log(
        'WindowsInstaller.launch',
        useDelayedLauncher
            ? 'Launching Windows update launcher: $executable '
                  'parent=$pid installer=$installerPath'
            : 'Launching Windows installer: $installerPath',
      );
      final Future<WindowsInstallerStartedProcess> Function(
        String executable,
        List<String> args,
      )
      start = startProcess ?? _startDetachedLauncherProcess;
      final WindowsInstallerStartedProcess started = await start(
        executable,
        launchArgs,
      );
      // UAC 同意框只在发起方窗口处于前台时直接弹出，否则只在任务栏闪烁。此刻用户刚
      // 点了「更新」，本进程就是前台进程，是唯一有权把前台让给 launcher 的一方；
      // 定向让渡（不用 ASFW_ANY），launcher 发起提权前再自己置前台（BUG-3567）。
      final int? launcherPid = started.pid;
      if (elevateInstaller && launcherPid != null && launcherPid > 0) {
        final bool granted =
            (grantForegroundTo ??
            (Platform.isWindows
                ? _allowSetForegroundWindow
                : (int _) => false))(launcherPid);
        ErrorLogService.instance.log(
          'WindowsInstaller.elevate',
          'AllowSetForegroundWindow(launcher pid=$launcherPid) -> $granted',
        );
      }
      ErrorLogService.instance.log(
        'WindowsInstaller.launch',
        useDelayedLauncher
            ? 'Windows update launcher launched: '
                  'target=${targetVersion ?? 'unknown'}, '
                  'launcherPid=${started.pid ?? 'unknown'}, log=$innoLogPath'
            : 'Windows installer launched: target=${targetVersion ?? 'unknown'}, '
                  'pid=${started.pid ?? 'unknown'}, log=$innoLogPath',
      );
    } on ProcessException catch (e) {
      final exception = UpdateInstallerException(
        'failed to launch update installer handoff: ${e.message}',
      );
      await _markLaunchFailed(
        handoffMarkerFile,
        exception,
        clock(),
        StackTrace.current,
      );
      throw exception;
    } catch (e, stack) {
      await _markLaunchFailed(handoffMarkerFile, e, clock(), stack);
      rethrow;
    }

    // launcher 已成功启动（分离进程）。当前实例只让出自己的 AppMutex / exe 锁；
    // 其他 fushi.exe / WebView2 实例交给安装器自己的 fushi.iss InitializeSetup 处理
    // （先 WM_CLOSE 优雅关闭给落盘机会，再按 image 名强制结束），而不是靠 Inno
    // 的 RestartManager（已用 /NOCLOSEAPPLICATIONS + /NOFORCECLOSEAPPLICATIONS 关掉）。
    // 只有安装器杀不掉的真外部锁（非 Fushi/WebView2 占用目标目录 libmpv）才在 preflight
    // 硬中止并要求用户手动关闭（见 _throwIfWindowsInstallBlocked，TODO-1181）。
    await Future<void>.delayed(Duration.zero);
    // 主动让位给安装器是正常退出：不标 clean 的话下次启动会把这次更新当成
    // 「停在前台时没了，疑似闪退」弹闪退报告（反馈 3PqGTEsweI / 9ZYafFWPky /
    // hfzlMGXJWr / msySECp2Cy 都是 WindowsInstaller.handoff 之后的这种误报）。意图先于
    // 原生 teardown 落盘，teardown 卡住 / 被安装器强杀也不误报；结束经唯一出口标 clean。
    final AppExitCoordinator coordinator = AppExitCoordinator.instance;
    coordinator.begin('updateHandoff');
    await coordinator.runStep(
      'native pre-exit',
      () => WindowsNativePreExit.prepareForExit(WindowsExitReason.update),
    );
    coordinator.terminate('updateHandoff', exitWith: exitProcess);
  }

  static Future<String> _sha256OfInstaller(File file) =>
      ffcSha256File(file.path);

  static bool _allowSetForegroundWindow(int pid) {
    try {
      final int Function(int) allow = DynamicLibrary.open('user32.dll')
          .lookupFunction<Int32 Function(Uint32), int Function(int)>(
            'AllowSetForegroundWindow',
          );
      return allow(pid) != 0;
    } catch (_) {
      return false;
    }
  }

  static Future<List<int>> _readHeaderBytes(File file) async {
    final RandomAccessFile raf = await file.open();
    try {
      return await raf.read(2);
    } finally {
      await raf.close();
    }
  }

  /// 启动安装器前的最后一道占用检查。**只对安装器无法自愈的真外部锁硬中止**；能被
  /// 安装器按 image 名关闭的进程（其他 `fushi.exe` 实例 / WebView2 子进程）不再中止。
  ///
  /// 根因（TODO-1181）：`fushi.iss` 的 `InitializeSetup()` 在 Inno 的 AppMutex 检查
  /// 之前，先对 `fushi.exe` 树发 `WM_CLOSE`（优雅关闭，给正在写 DB 的其他实例落盘机会）、
  /// 轮询 `FushiSingleInstanceMutex` 释放，再按 image 名强制结束 `fushi.exe` +
  /// `msedgewebview2.exe`。即安装器本就能自己关掉其他 Fushi 实例并解开 mutex 死锁。旧的
  /// Dart 预检却在**启动安装器之前**就因「检测到其他 fushi.exe」硬 throw，用户永远走不到
  /// 这段自愈，只能被迫手动关进程——是过度防御。故这里改为：安装器杀得掉的占用进程只记警告、
  /// 继续启动安装器交给 `.iss` 处理；只有安装器**确实**处置不掉的外部锁（镜像不在安装目录
  /// 树内、也不是 Fushi/WebView2 的进程，见 [_installerCanClose]）才保留硬中止。
  static void _throwIfWindowsInstallBlocked(
    WindowsInstallerDiagnostics diagnostics,
    String innoLogPath,
  ) {
    final List<WindowsProcessInfo> blockers = _blockingWindowsInstallProcesses(
      diagnostics,
    );
    if (blockers.isEmpty) return;

    final String target = diagnostics.targetInstallDir ?? 'unknown';
    final List<WindowsProcessInfo> externalLocks = blockers
        .where(
          (WindowsProcessInfo process) => !_installerCanClose(
            process,
            targetInstallDir: diagnostics.targetInstallDir,
          ),
        )
        .toList(growable: false);
    if (externalLocks.isEmpty) {
      // 只剩安装器能强杀的 fushi.exe / WebView2 实例：不中止，记警告后继续启动安装器，
      // 由 .iss InitializeSetup 的 WM_CLOSE(优雅落盘)→强杀 序列关掉它们并解开 mutex。
      ErrorLogService.instance.log(
        'WindowsInstaller.installBlockersDeferred',
        'Other Fushi/WebView2 processes are still running; continuing the '
            'update and letting the installer close them (WM_CLOSE then '
            'force-terminate via fushi.iss). Target: $target. '
            'Deferred: ${_summarizeBlockingProcesses(blockers)}. '
            'Installer log: $innoLogPath',
      );
      return;
    }

    // 外部锁分两类，**成因与处置都不同**，所以报错必须分开说（BUG-2055）：
    // ① [WindowsInstallerDiagnostics.galHookModuleHolders] —— 被 Fushi 自己的语音捕获
    //   组件注入的程序（游戏，或任何被附着过的窗口）。它持有 `voice_hook/<arch>/` 下的
    //   hook DLL 直到自身退出，这不是「别的软件在捣乱」，而是 Fushi 注进去的。旧文案把
    //   所有占用者统称 `non-Fushi process`，等于把成因指向一个与 Fushi 无关的第三方程序 ——
    //   用户照着这句话去找占用者，永远找不到自己正在玩的那个游戏为什么算「非 Fushi 程序」。
    //   手动运行安装器那条路径（`fushi.iss` 的 `LockedGalHookComponent` 提示）早就把成因
    //   讲清楚了；应用内更新是同一件事，不该比它更差。
    // ② 其余外部锁 —— 真正与 Fushi 无关的进程占住了安装目录里的文件。
    final Set<int> galHookHolderPids = diagnostics.galHookModuleHolders
        .map((WindowsProcessInfo process) => process.pid)
        .toSet();
    final List<WindowsProcessInfo> hookHolders = externalLocks
        .where(
          (WindowsProcessInfo process) =>
              galHookHolderPids.contains(process.pid),
        )
        .toList(growable: false);
    final List<WindowsProcessInfo> otherLocks = externalLocks
        .where(
          (WindowsProcessInfo process) =>
              !galHookHolderPids.contains(process.pid),
        )
        .toList(growable: false);

    final StringBuffer message = StringBuffer(
      'Fushi cannot install while another process is using files in the '
      'target directory (the installer cannot close it automatically). '
      'Target: $target. ',
    );
    if (hookHolders.isNotEmpty) {
      message.write(
        "Fushi's voice capture component is injected into these programs and "
        'stays loaded until they exit, so the installer cannot replace it: '
        '${_summarizeBlockingProcesses(hookHolders)}. '
        'Save your progress and close them, then retry the installer. ',
      );
    }
    if (otherLocks.isNotEmpty) {
      message.write(
        'These non-Fushi processes are holding files in the target directory: '
        '${_summarizeBlockingProcesses(otherLocks)}. '
        'Close them manually, then retry the installer. ',
      );
    }
    message.write('Installer log: $innoLogPath');
    throw UpdateInstallerException(message.toString());
  }

  /// 该占用进程是否由安装器自己处置得掉。判据与 `fushi.iss` 的**实际能力**对齐，而不是
  /// 一张写死的 image 名清单：
  ///
  /// - `PrepareToInstall` 第一步就是 `KillProcessesUnderDir({app})`，它按**镜像路径**
  ///   强制结束主模块位于安装目录树内的**任何**进程；唯一被显式跳过的
  ///   `fushi_update_launcher.exe` 由 `MakeWayForRunningLauncher` 改名让路，同样不需要
  ///   用户插手。
  /// - `InitializeSetup` 另外按 image 名关掉 `fushi.exe` / `hibiki.exe` 和 WebView2 的
  ///   `msedgewebview2.exe`（WebView2 的镜像不在安装目录里，只能按名字认）。
  ///
  /// 旧实现只认那三个名字，于是安装目录里的其它自有子进程 —— 以 `--hold` 常驻的
  /// `voice_hook/<arch>/fushi_voice_injector.exe`、`unity_audio_runtime/` 下的提取器 ——
  /// 会被判成「安装器杀不掉的外部锁」，在**交接给安装器之前**硬中止更新，而安装器本来
  /// 一步就能清掉它们。判据按名字写死，每新增一个自有子进程就得补一条特例；改问「镜像
  /// 是否在安装目录树内」，这类特例整类消失（BUG-2055）。
  static bool _installerCanClose(
    WindowsProcessInfo process, {
    required String? targetInstallDir,
  }) {
    if (_processImageIsUnderDirectory(process, targetInstallDir)) return true;
    final String name = _windowsImageName(process);
    // 过渡期两个 exe 名都认（安装器 fushi.iss 会同时结束两者）。
    return name == 'fushi.exe' ||
        name == 'hibiki.exe' ||
        name == 'msedgewebview2.exe';
  }

  /// 进程主模块是否位于 [directory] 目录**树内**。
  ///
  /// 必须比到路径分隔符：裸 `startsWith` 会让 `D:\APP\Fushi2\x.exe` 落进
  /// `D:\APP\Fushi`，把一个真外部锁误判成安装器处理得掉 —— 更新照常交接，随后在复制
  /// 阶段失败，而那次失败在 `/VERYSILENT` 下是静默的（BUG-1675 的失败形状）。
  static bool _processImageIsUnderDirectory(
    WindowsProcessInfo process,
    String? directory,
  ) {
    final String dir = _normalizeWindowsPath(directory ?? '');
    final String path = _normalizeWindowsPath(process.path ?? '');
    if (dir.isEmpty || path.isEmpty) return false;
    return path.startsWith('$dir\\');
  }

  /// 取进程的 Windows image 名（小写）：优先 [WindowsProcessInfo.name]，缺失时退回
  /// [WindowsProcessInfo.path] 的最后一段，保证 name 未被填充的诊断也能正确归类。
  static String _windowsImageName(WindowsProcessInfo process) {
    final String name = (process.name ?? '').trim();
    if (name.isNotEmpty) return name.toLowerCase();
    final String path = (process.path ?? '').trim();
    if (path.isEmpty) return '';
    final int sep = _lastPathSeparatorIndex(path);
    return (sep >= 0 ? path.substring(sep + 1) : path).toLowerCase();
  }

  static String _summarizeBlockingProcesses(
    List<WindowsProcessInfo> processes,
  ) => processes
      .map(
        (WindowsProcessInfo process) =>
            'PID ${process.pid}: ${process.path ?? process.name ?? 'unknown'}',
      )
      .join('; ');

  static List<WindowsProcessInfo> _blockingWindowsInstallProcesses(
    WindowsInstallerDiagnostics diagnostics,
  ) {
    final Map<int, WindowsProcessInfo> blockers = <int, WindowsProcessInfo>{};
    for (final WindowsProcessInfo process
        in diagnostics.runningFushiProcesses) {
      blockers[process.pid] = process;
    }
    // libmpvModuleHolders 现在由 Restart Manager 按**目标目录里那个文件**给出
    // （见 [queryWindowsLibmpvModuleHolders]），每一个都已经是货真价实的占用者，
    // 无需再按 exe 路径 / 进程名过滤——旧的那层过滤是为了把 `tasklist /M` 的
    // 全机同名 DLL 结果收窄回来，同时也把「exe 在别处却持有我们这份 libmpv」
    // 的外部进程一并漏掉了。特殊情况就此消失。
    for (final WindowsProcessInfo process in diagnostics.libmpvModuleHolders) {
      blockers[process.pid] = process;
    }
    // galgame helper 组件的占用者（正在被 hook 的游戏 + `--hold` 的 injector host）。
    // 与 libmpv 同一条道理：Inno 换不掉被占用的文件，而静默安装参数会把这次失败吞掉，
    // 落地成「新本体 + 旧 helper」，下次开游戏就是 protocol_mismatch（BUG-1675）。
    for (final WindowsProcessInfo process in diagnostics.galHookModuleHolders) {
      blockers[process.pid] = process;
    }
    return blockers.values.toList(growable: false);
  }

  static Future<void> _markLaunchFailed(
    File? handoffMarkerFile,
    Object error,
    DateTime failedAt,
    StackTrace stack,
  ) async {
    ErrorLogService.instance.log('WindowsInstaller.launchFailed', error, stack);
    if (handoffMarkerFile == null) return;
    try {
      await WindowsUpdateHandoff.markLaunchFailed(
        markerFile: handoffMarkerFile,
        error: error.toString(),
        failedAt: failedAt,
      );
    } catch (e, s) {
      ErrorLogService.instance.log('WindowsInstaller.markLaunchFailed', e, s);
    }
  }
}

Future<WindowsInstallerDiagnostics> collectWindowsInstallerDiagnostics({
  required String currentExecutablePath,
  int? currentProcessId,
}) async {
  final String currentInstallDir = File(currentExecutablePath).parent.path;
  final String targetInstallDir = currentInstallDir;
  final List<WindowsDetectedInstallLocation> detectedInstallLocations =
      <WindowsDetectedInstallLocation>[
        WindowsDetectedInstallLocation(
          source: 'current',
          path: currentInstallDir,
        ),
        ...await queryWindowsRegisteredInstallLocations(),
        ...detectWindowsHistoricalInstallLocations(),
      ];
  final List<WindowsProcessInfo> runningFushiProcesses =
      (await queryWindowsFushiProcesses())
          .where(
            (WindowsProcessInfo process) =>
                currentProcessId == null || process.pid != currentProcessId,
          )
          .toList(growable: false);
  final List<WindowsProcessInfo> libmpvModuleHolders =
      (await queryWindowsLibmpvModuleHolders(targetInstallDir))
          .where(
            (WindowsProcessInfo process) =>
                currentProcessId == null || process.pid != currentProcessId,
          )
          .toList(growable: false);
  final List<WindowsProcessInfo> galHookModuleHolders =
      (await queryWindowsGalHookModuleHolders(targetInstallDir))
          .where(
            (WindowsProcessInfo process) =>
                currentProcessId == null || process.pid != currentProcessId,
          )
          .toList(growable: false);

  return WindowsInstallerDiagnostics(
    currentExecutablePath: currentExecutablePath,
    currentInstallDir: currentInstallDir,
    targetInstallDir: targetInstallDir,
    detectedInstallLocations: detectedInstallLocations,
    runningFushiProcesses: runningFushiProcesses,
    libmpvModuleHolders: libmpvModuleHolders,
    galHookModuleHolders: galHookModuleHolders,
    pathMismatchWarning: windowsInstallPathMismatchWarning(
      targetInstallDir: targetInstallDir,
      locations: detectedInstallLocations,
    ),
  );
}

Future<List<WindowsDetectedInstallLocation>>
queryWindowsRegisteredInstallLocations() async {
  if (!Platform.isWindows) return const <WindowsDetectedInstallLocation>[];
  const String appId = r'{8F2C1A3E-7B4D-4E9A-9C21-0A1B2C3D4E5F}_is1';
  const String uninstallSubKey =
      r'Software\Microsoft\Windows\CurrentVersion\Uninstall\' + appId;
  const List<(WindowsRegistryRoot, String)> keys =
      <(WindowsRegistryRoot, String)>[
        (WindowsRegistryRoot.currentUser, uninstallSubKey),
        (WindowsRegistryRoot.localMachine, uninstallSubKey),
      ];
  final List<WindowsDetectedInstallLocation> result =
      <WindowsDetectedInstallLocation>[];
  for (final (WindowsRegistryRoot root, String subKey) in keys) {
    try {
      result.addAll(
        windowsRegistryInstallLocations(
          installLocation:
              readWindowsRegistryString(root, subKey, 'InstallLocation') ??
              readWindowsRegistryString(root, subKey, 'Inno Setup: App Path'),
          displayIcon: readWindowsRegistryString(root, subKey, 'DisplayIcon'),
        ),
      );
    } catch (_) {
      // Registry diagnostics are best-effort; absence should not block update.
    }
  }
  return _dedupeInstallLocations(result);
}

/// **纯函数**：把已读出的注册表值折成安装位置列表。
///
/// 取值方式（原先是 `reg query` 子进程，现在是 `RegQueryValueExW`）与折算规则
/// 分离，规则这层因此始终可单测，不依赖 Windows。
List<WindowsDetectedInstallLocation> windowsRegistryInstallLocations({
  required String? installLocation,
  required String? displayIcon,
}) {
  final List<WindowsDetectedInstallLocation> result =
      <WindowsDetectedInstallLocation>[];
  if (installLocation != null && installLocation.isNotEmpty) {
    result.add(
      WindowsDetectedInstallLocation(
        source: 'registered',
        path: installLocation,
      ),
    );
  }

  if (displayIcon != null && displayIcon.isNotEmpty) {
    final String path = _stripDisplayIconSuffix(displayIcon);
    // fushi.exe 是改名后的主 exe；\hibiki.exe 保留识别旧版注册表残留安装。
    if (path.toLowerCase().endsWith(r'\fushi.exe') ||
        path.toLowerCase().endsWith('/fushi.exe') ||
        path.toLowerCase().endsWith(r'\hibiki.exe') ||
        path.toLowerCase().endsWith('/hibiki.exe')) {
      result.add(
        WindowsDetectedInstallLocation(
          source: 'registered',
          path: File(path).parent.path,
        ),
      );
    }
  }
  return _dedupeInstallLocations(result);
}

List<WindowsDetectedInstallLocation> detectWindowsHistoricalInstallLocations() {
  if (!Platform.isWindows) return const <WindowsDetectedInstallLocation>[];
  final List<String> candidates = <String>[
    r'D:\Program\Hibiki',
    r'D:\APP\Hibiki',
    if ((Platform.environment['LOCALAPPDATA'] ?? '').isNotEmpty)
      '${Platform.environment['LOCALAPPDATA']}\\Hibiki',
  ];
  return _dedupeInstallLocations(<WindowsDetectedInstallLocation>[
    for (final String path in candidates)
      if (Directory(path).existsSync())
        WindowsDetectedInstallLocation(source: 'historical', path: path),
  ]);
}

String? windowsInstallPathMismatchWarning({
  required String targetInstallDir,
  required List<WindowsDetectedInstallLocation> locations,
}) {
  final List<WindowsDetectedInstallLocation> mismatches = locations
      .where(
        (WindowsDetectedInstallLocation location) =>
            location.path.isNotEmpty &&
            !_windowsPathEquals(location.path, targetInstallDir),
      )
      .toList(growable: false);
  if (mismatches.isEmpty) return null;
  final String details = mismatches
      .map(
        (WindowsDetectedInstallLocation location) =>
            '${location.source}: ${location.path}',
      )
      .join('; ');
  return 'Install locations differ from the running Fushi directory '
      '$targetInstallDir. This update will install only to the running '
      'directory. Other locations are left untouched; remove old shortcuts or '
      'old install folders manually if they are no longer needed. Detected: '
      '$details';
}

/// 我们自己的 image 名（含改名前的旧包，老安装仍在跑 hibiki.exe）。
const Set<String> kFushiImageNames = <String>{'fushi.exe', 'hibiki.exe'};

/// 走 Win32 快照，**不生成 powershell 子进程**（AV 行为检测把
/// 「进程 spawn powershell 查全机进程」算成高权重恶意信号，见
/// `windows_process_query.dart` 文件头）。语义与原 `Get-CimInstance
/// Win32_Process -Filter "Name = 'fushi.exe' OR Name = 'hibiki.exe'"` 等价。
Future<List<WindowsProcessInfo>> queryWindowsFushiProcesses() async {
  if (!Platform.isWindows) return const <WindowsProcessInfo>[];
  try {
    return windowsProcessesByNames(kFushiImageNames)
        .map(
          (WindowsProcessEntry entry) => WindowsProcessInfo(
            pid: entry.pid,
            name: entry.name,
            path: entry.path,
          ),
        )
        .toList(growable: false);
  } catch (_) {
    return const <WindowsProcessInfo>[];
  }
}

/// 目标安装目录里那个 `libmpv-2.dll` 现在被谁占着。
///
/// 原实现是 `tasklist /M libmpv-2.dll`：扫**全机每个进程的模块表**找同名 DLL，
/// 再由 [WindowsInstaller._blockingWindowsInstallProcesses] 按 exe 路径过滤回来。
/// 那是本次 AV 行为检测告警里权重最高的剩余动作（全机模块枚举），而且**答非所问**
/// ——它按 DLL 名匹配任意路径下的副本，却漏掉「exe 在别处、但正持有我们这一份
/// libmpv 的外部进程」，而那恰恰是硬中止分支要拦的情况（漏了的后果就是放行安装、
/// 然后 Inno 在拷贝阶段 `DeleteFile code 5` 失败，即 BUG-1459 的症状）。
///
/// 改用 Restart Manager 直接问「谁持有这个路径的文件」：不枚举无关进程，且返回的
/// 每一个都是货真价实的占用者，无需再按路径过滤。这也是安装器判占用的标准做法。
Future<List<WindowsProcessInfo>> queryWindowsLibmpvModuleHolders(
  String targetInstallDir,
) async {
  if (!Platform.isWindows || targetInstallDir.isEmpty) {
    return const <WindowsProcessInfo>[];
  }
  try {
    final String libmpv =
        '$targetInstallDir${Platform.pathSeparator}libmpv-2.dll';
    return (await windowsProcessesHoldingFile(libmpv))
        .map(
          (WindowsProcessEntry entry) => WindowsProcessInfo(
            pid: entry.pid,
            name: entry.name,
            path: entry.path,
          ),
        )
        .toList(growable: false);
  } catch (_) {
    return const <WindowsProcessInfo>[];
  }
}

/// 目标安装目录里的 galgame helper 组件（`voice_hook/<arch>/` 下的 exe/dll）现在被谁占着。
///
/// 与 [queryWindowsLibmpvModuleHolders] 同一个机制、同一个理由，但占用者不是本机的
/// 播放器进程而是**用户正在玩的游戏**：
/// - `fushi_voice_hook.dll` 被注入游戏进程后由该进程持有，直到游戏退出；
/// - `fushi_voice_injector.exe` 以 `--hold` 跑 host 模式维持共享内存，同样活到游戏退出
///   （injector_main.cpp 用法段）；
/// - `LunaHook*.dll` / `LunaHost*.dll` 由上面两者加载。
///
/// 🔴 这就是 protocol_mismatch 的根因（BUG-1675）：用户在游戏还开着时更新 Fushi，Inno
/// 的 `[Files]` 换不掉这些被锁的文件，而应用内更新用的是
/// `/VERYSILENT /SUPPRESSMSGBOXES`（见 [windowsSilentInstallArgs]），**这次失败是静默的**。
/// 落地结果是新 `fushi.exe`（读取端编译进当前 `kSharedVersion`）配旧 injector（写出旧版本号
/// 的共享内存段），下次启动游戏就是 `voice_hook open protocol_mismatch shm=13/want 15`。
/// 那条提示叫用户「关掉游戏重开」——对这个场景永远无效，因为坏的是磁盘上的文件。
///
/// 把这些文件纳入占用检测后，[WindowsInstaller._throwIfWindowsInstallBlocked] 会在**交接给
/// 安装器之前**硬中止并指名占用进程，坏状态从此不再产生。
///
/// 只查 `.exe` / `.dll`：同目录的 `.txt` / `.tpk` / `COPYING` 不会被任何进程加载，查了也只是
/// 白跑 Restart Manager 会话。目录不存在（未装 helper / 非 Windows 包）→ 空列表。
Future<List<WindowsProcessInfo>> queryWindowsGalHookModuleHolders(
  String targetInstallDir,
) async {
  if (!Platform.isWindows || targetInstallDir.isEmpty) {
    return const <WindowsProcessInfo>[];
  }
  try {
    final Directory root = Directory(
      '$targetInstallDir${Platform.pathSeparator}'
      '$kGalgameHelperInstallDirectoryName',
    );
    if (!root.existsSync()) return const <WindowsProcessInfo>[];
    final List<String> binaries = <String>[
      for (final FileSystemEntity entity in listTreeSync(root.path))
        if (entity is File &&
            (entity.path.toLowerCase().endsWith('.dll') ||
                entity.path.toLowerCase().endsWith('.exe')))
          entity.path,
    ];
    // 全部文件登记进同一个 Restart Manager 会话：要的只是占用者集合（一个游戏进程
    // 通常同时持有 hook DLL 和它加载的 LunaHook DLL，结果已按 pid 去重）。逐文件开
    // 会话在这 28 个文件上实测 ~1 s 同步 FFI，正卡在下载完成→退出交给安装器之间。
    return (await windowsProcessesHoldingFiles(binaries))
        .map(
          (WindowsProcessEntry entry) => WindowsProcessInfo(
            pid: entry.pid,
            name: entry.name,
            path: entry.path,
          ),
        )
        .toList(growable: false);
  } catch (_) {
    return const <WindowsProcessInfo>[];
  }
}

/// 走 Win32 快照，**不生成 powershell 子进程**（理由同
/// [queryWindowsFushiProcesses]）。
Future<Map<int, WindowsProcessInfo>> queryWindowsProcessInfoForPids(
  Iterable<int> pids,
) async {
  final List<int> uniquePids = pids.toSet().where((int pid) => pid > 0).toList()
    ..sort();
  if (!Platform.isWindows || uniquePids.isEmpty) {
    return const <int, WindowsProcessInfo>{};
  }
  try {
    return windowsProcessesByIds(uniquePids).map(
      (int pid, WindowsProcessEntry entry) => MapEntry<int, WindowsProcessInfo>(
        pid,
        WindowsProcessInfo(pid: entry.pid, name: entry.name, path: entry.path),
      ),
    );
  } catch (_) {
    return const <int, WindowsProcessInfo>{};
  }
}

List<WindowsDetectedInstallLocation> _dedupeInstallLocations(
  Iterable<WindowsDetectedInstallLocation> locations,
) {
  final Set<String> seen = <String>{};
  final List<WindowsDetectedInstallLocation> result =
      <WindowsDetectedInstallLocation>[];
  for (final WindowsDetectedInstallLocation location in locations) {
    if (location.path.trim().isEmpty) continue;
    final String key = _normalizeWindowsPath(location.path);
    if (!seen.add(key)) continue;
    result.add(location);
  }
  return result;
}

String _stripDisplayIconSuffix(String value) {
  String path = value.trim();
  if (path.startsWith('"')) {
    final int closing = path.indexOf('"', 1);
    if (closing > 0) path = path.substring(1, closing);
  }
  return path.replaceFirst(RegExp(r',\d+$'), '').trim();
}

bool _windowsPathEquals(String a, String b) {
  return _normalizeWindowsPath(a) == _normalizeWindowsPath(b);
}

String _normalizeWindowsPath(String path) {
  return path
      .trim()
      .replaceAll('/', r'\')
      .replaceFirst(RegExp(r'\\+$'), '')
      .toLowerCase();
}

/// [probeWindowsInstallTargetWritable] 的结论。
enum WindowsInstallDirWriteProbe {
  /// 当前权限能在安装目录里建文件。
  writable,

  /// `ERROR_ACCESS_DENIED`：权限不够（典型是 `C:\Program Files`），提权能解决。
  accessDenied,

  /// 其它失败（磁盘满、受控文件夹访问、路径无效…），提权解决不了。
  failed,
}

/// Win32 `ERROR_ACCESS_DENIED`。
const int _kWin32ErrorAccessDenied = 5;

/// 以当前进程权限实测 [installDir] 是否可写（真建一个探针文件再删掉——ACL / 继承 /
/// 拒绝项的组合只有让系统自己判最可靠）。失败原因写进日志，由调用方决定是提权交接
/// 还是报错。
Future<WindowsInstallDirWriteProbe> probeWindowsInstallTargetWritable(
  Directory installDir,
) async {
  final File probe = File(
    '${installDir.path}${Platform.pathSeparator}.fushi-update-write-test',
  );
  try {
    await installDir.create(recursive: true);
    await probe.writeAsString('fushi updater preflight', flush: true);
    return WindowsInstallDirWriteProbe.writable;
  } on FileSystemException catch (e) {
    ErrorLogService.instance.log(
      'WindowsInstaller.installDirNotWritable',
      'Cannot write to installation directory ${installDir.path} with the '
          'current privileges: $e',
    );
    return e.osError?.errorCode == _kWin32ErrorAccessDenied
        ? WindowsInstallDirWriteProbe.accessDenied
        : WindowsInstallDirWriteProbe.failed;
  } catch (e) {
    ErrorLogService.instance.log(
      'WindowsInstaller.installDirNotWritable',
      'Cannot write to installation directory ${installDir.path}: $e',
    );
    return WindowsInstallDirWriteProbe.failed;
  } finally {
    try {
      if (await probe.exists()) await probe.delete();
    } catch (_) {
      // Best-effort cleanup; a failed cleanup should not hide the real result.
    }
  }
}
