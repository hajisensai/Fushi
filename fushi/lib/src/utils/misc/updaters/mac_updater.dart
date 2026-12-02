/// macOS 自更新：选 `-macos-arm64.zip`；安装由分离 shell 脚本在本进程退出后替换
/// `.app` 并重启，结果经 [MacUpdateHandoff] 在下次启动对账。
library;

import 'dart:io';

import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/platform/app_exit_coordinator.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/mac_update_handoff.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/src/utils/misc/update_transfer.dart'
    show updatePathLeafName;

/// macOS 更新产物由 CI `release-desktop.yml` 的 macos job 以
/// `ditto -c -k --keepParent fushi.app` 打成 `fushi-<version>-macos-arm64.zip`；轨道
/// 判据（版本串内嵌的 `-<channel>.<seq>`）在 release 模型的 [assetMatchesChannel]。
///
/// 2026-10 起 macOS 版只出 Apple Silicon（arm64），资产名从 `-macos.zip` 改成
/// `-macos-arm64.zip`：已发出去的旧版本（universal，可能跑在 Intel Mac 上）的更新器
/// 只认 `-macos.zip`，改名让它们**选不中** arm64-only 的包——否则 Intel Mac 上的旧版
/// 会自动下载、替换成一个根本启动不了的 app。本版本只跑在 arm64 上，两种名字都认
/// （旧名的包是 universal，在 arm64 上照常能跑）。
bool _isMacosAssetName(String name) =>
    name.endsWith('-macos-arm64.zip') || name.endsWith('-macos.zip');

bool _macosAssetMatchesChannel(String name, UpdateChannel channel) =>
    _isMacosAssetName(name) && assetMatchesChannel(name, channel);

/// macOS：去沙盒后的应用内自替换（Phase 3）。选 `-macos-arm64.zip` 包；apply 交给
/// [MacInstaller.runAndExit]——解压→写握手标记→分离脚本等本进程退出后替换
/// `/Applications/fushi.app` 并重启→`exit(0)`。替换失败由脚本回滚旧版本、下次
/// 启动经 [MacUpdateHandoff.reconcile] 提示，绝不留坏档。
class MacUpdater extends PlatformUpdater {
  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => true;

  @override
  bool get restartsAfterInstall => true;

  @override
  AppStorageArea get updateDownloadsArea => AppStorageArea.updateDownloadsCache;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async {
    for (final UpdateAsset asset in downloadableReleaseAssets(assets)) {
      if (_macosAssetMatchesChannel(asset.name, channel)) return asset;
    }
    return null;
  }

  @override
  Future<bool> shouldBackOffAutoInstall({
    required String version,
    required Directory updatesDir,
  }) => MacUpdateHandoff.shouldBackOffAutoInstall(
    markerFile: MacUpdateHandoff.markerFile(updatesDir),
    candidateVersion: version,
  );

  @override
  Future<void> apply(File file, String version) async {
    await MacInstaller.runAndExit(file.path, targetVersion: version);
  }

  @override
  bool get hasInstallerHandoff => true;

  /// 读握手标记，据「当前版本是否已到目标」+ 脚本写的 result 判定替换结果，然后清理本轮
  /// scratch。成功 → 标记已删；未完成 → 保留标记供退避，结果里给「前往下载」入口。
  @override
  Future<UpdateHandoffOutcome?> reconcileHandoff({
    required String currentVersion,
    required Directory updatesDir,
  }) async {
    final MacUpdateHandoffResult? result = await MacUpdateHandoff.reconcile(
      markerFile: MacUpdateHandoff.markerFile(updatesDir),
      resultFile: MacUpdateHandoff.resultFile(updatesDir),
      currentVersion: currentVersion,
    );
    if (result == null) return null;
    // 标记本身仅在成功时已被 reconcile 删除，未完成时保留供退避，故清理排除标记与 result。
    cleanupMacUpdateScratch(updatesDir);
    ErrorLogService.instance.log(
      'UpdateChecker.macHandoff',
      'status=${result.status.name}, target=${result.record.targetVersion}, '
          'current=$currentVersion, '
          'message=${result.message ?? ''}',
    );
    return macHandoffOutcome(result);
  }
}

/// macOS 换包握手结果 → 与平台无关的对账结果。未完成时脚本写下的原因作为一行诊断，
/// 并给「前往下载」入口（换包没落地只能重试或手动重装）。
UpdateHandoffOutcome macHandoffOutcome(MacUpdateHandoffResult result) {
  final String version = result.record.targetVersion;
  if (result.status == MacUpdateHandoffStatus.installed) {
    return UpdateHandoffOutcome(
      status: UpdateHandoffStatus.installed,
      targetVersion: version,
      message: t.update_install_success_message(version: version),
    );
  }
  final String detail = (result.message ?? '').trim();
  return UpdateHandoffOutcome(
    status: UpdateHandoffStatus.incomplete,
    targetVersion: version,
    message: t.update_mac_install_incomplete_message,
    notes: <UpdateHandoffNote>[
      if (detail.isNotEmpty) UpdateHandoffNote(detail, prominent: true),
    ],
    offersReleasePage: true,
  );
}

/// best-effort 清理 macOS 替换 scratch（`mac-update-*.sh` / `.log` / `.backup` /
/// `.extracted` 等），排除握手标记与 result 文件（未完成时它们需保留供退避）。避免这些
/// 非临时后缀的普通文件被旧包回收当「安装包」占用 keep-newest 名额。
void cleanupMacUpdateScratch(Directory updatesDir) {
  try {
    if (!updatesDir.existsSync()) return;
    const String keepMarker = MacUpdateHandoff.markerFileName;
    const String keepResult = MacUpdateHandoff.resultFileName;
    for (final FileSystemEntity entity in updatesDir.listSync()) {
      final String name = updatePathLeafName(entity.path);
      if (!name.startsWith('mac-update-')) continue;
      if (name == keepMarker || name == keepResult) continue;
      try {
        if (entity is Directory) {
          entity.deleteSync(recursive: true);
        } else {
          entity.deleteSync();
        }
      } catch (e, stack) {
        ErrorLogService.instance.log('UpdateChecker.macScratch', e, stack);
      }
    }
  } catch (e, stack) {
    ErrorLogService.instance.log('UpdateChecker.macScratch', e, stack);
  }
}

// ── macOS 安装器（Phase 3：去沙盒后应用内自替换）───────────────────────────────

class MacSwapStartedProcess {
  const MacSwapStartedProcess({required this.pid});

  final int? pid;
}

/// **纯函数**：从运行中可执行文件路径反解出所属 `.app` 包路径。
///
/// macOS 下 `Platform.resolvedExecutable` 形如
/// `/Applications/fushi.app/Contents/MacOS/fushi`，取从右起第一个以 `.app` 结尾的
/// 路径段，返回到该段为止的前缀（即 bundle 根）。没有 `.app` 段（如以裸二进制运行、
/// 命令行测试）→ null，调用方据此拒绝应用内替换、回退打开发布页。
String? macAppBundlePathForExecutable(String executablePath) {
  final List<String> parts = executablePath.split('/');
  for (int i = parts.length - 1; i >= 0; i--) {
    if (parts[i].endsWith('.app')) {
      return parts.sublist(0, i + 1).join('/');
    }
  }
  return null;
}

/// POSIX 单引号转义：把字符串包进单引号，内部单引号用 `'\''` 拆开重接。
String _shSingleQuote(String value) => "'${value.replaceAll("'", r"'\''")}'";

/// **纯函数**：生成 macOS 更新替换脚本。等父进程（[parentPid]）退出→把旧
/// [targetAppPath] 移到 [backupPath]（可逆，不先删）→`ditto` 把新 [newAppPath] 拷入
/// 原位→去 quarantine→`open` 重启；任何一步失败即回滚旧包并 `open` 之，**绝不留坏档**。
/// 结果写进 [resultPath]（`{"status":"installed"|"failed","message":"..."}`），供下次
/// 启动 [MacUpdateHandoff.reconcile] 判定。抽成纯函数便于单测断言脚本结构。
String buildMacSwapScript({
  required int parentPid,
  required String newAppPath,
  required String targetAppPath,
  required String backupPath,
  required String extractDir,
  required String resultPath,
  required String logPath,
}) {
  final StringBuffer b = StringBuffer();
  b.writeln('#!/bin/sh');
  b.writeln(
    '# Fushi macOS in-app update swap (Phase 3). Waits for the running',
  );
  b.writeln(
    '# app to exit, then swaps the .app bundle and relaunches. Restores',
  );
  b.writeln(
    '# the previous bundle on any failure so a botched swap never leaves',
  );
  b.writeln('# the user without a working app.');
  b.writeln('set -u');
  b.writeln('PARENT_PID=$parentPid');
  b.writeln('NEW_APP=${_shSingleQuote(newAppPath)}');
  b.writeln('TARGET_APP=${_shSingleQuote(targetAppPath)}');
  b.writeln('BACKUP=${_shSingleQuote(backupPath)}');
  b.writeln('EXTRACT_DIR=${_shSingleQuote(extractDir)}');
  b.writeln('RESULT=${_shSingleQuote(resultPath)}');
  b.writeln('LOG=${_shSingleQuote(logPath)}');
  b.writeln(
    r'''log() { echo "$(date '+%Y-%m-%dT%H:%M:%S') $1" >> "$LOG" 2>/dev/null || true; }''',
  );
  b.writeln(
    r'''write_result() { printf '{"status":"%s","message":"%s"}' "$1" "$2" > "$RESULT" 2>/dev/null || true; }''',
  );
  b.writeln(
    '# Wait (bounded ~60s) for the parent process to exit. Uses a `ps`',
  );
  b.writeln(
    '# liveness probe (never terminates anything) so the swap only starts',
  );
  b.writeln('# once Fushi has quit on its own and released the bundle.');
  b.writeln('i=0');
  b.writeln(r'while ps -p "$PARENT_PID" > /dev/null 2>&1; do');
  b.writeln(r'  i=$((i + 1))');
  b.writeln(r'  [ "$i" -gt 300 ] && break');
  b.writeln('  sleep 0.2');
  b.writeln('done');
  b.writeln('sleep 0.5');
  b.writeln('fail() {');
  b.writeln(r'  log "FAIL: $1"');
  b.writeln(r'  write_result failed "$1"');
  b.writeln(
    r'  open "$TARGET_APP" 2>/dev/null || open "$BACKUP" 2>/dev/null || true',
  );
  b.writeln(r'  rm -rf "$EXTRACT_DIR" 2>/dev/null || true');
  b.writeln('  exit 1');
  b.writeln('}');
  b.writeln(r'[ -d "$NEW_APP" ] || fail "extracted app bundle missing"');
  b.writeln(
    '# Move the old bundle aside (reversible) rather than deleting first.',
  );
  b.writeln(r'rm -rf "$BACKUP" 2>/dev/null || true');
  b.writeln(r'if [ -d "$TARGET_APP" ]; then');
  b.writeln(
    r'  mv "$TARGET_APP" "$BACKUP" || fail "cannot move current app aside"',
  );
  b.writeln('fi');
  b.writeln(r'if /usr/bin/ditto "$NEW_APP" "$TARGET_APP"; then');
  b.writeln(
    r'  /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true',
  );
  b.writeln(r'  rm -rf "$BACKUP" 2>/dev/null || true');
  b.writeln(r'  rm -rf "$EXTRACT_DIR" 2>/dev/null || true');
  b.writeln(r'  log "OK swapped -> $TARGET_APP"');
  b.writeln('  write_result installed ""');
  b.writeln(r'  open "$TARGET_APP" || fail "installed but relaunch failed"');
  b.writeln('  exit 0');
  b.writeln('else');
  b.writeln('  # Restore the previous bundle.');
  b.writeln(r'  rm -rf "$TARGET_APP" 2>/dev/null || true');
  b.writeln(r'  [ -d "$BACKUP" ] && mv "$BACKUP" "$TARGET_APP"');
  b.writeln(
    r'  fail "failed to copy new app into place; restored previous version"',
  );
  b.writeln('fi');
  return b.toString();
}

/// PK zip 魔数（0x50 0x4B）。GFW 代理镜像可能 HTTP 200 回 HTML 限流页被原样写进
/// `.zip`，解压/替换前先拦掉（对齐 Windows 的 MZ 校验）。
bool isZipHeader(List<int> header) =>
    header.length >= 2 && header[0] == 0x50 && header[1] == 0x4B;

class MacInstaller {
  /// 解压下载好的 `-macos-arm64.zip`→写握手标记与替换脚本→分离启动脚本→退出本进程，
  /// 让脚本在本进程退出后替换 `/Applications/fushi.app` 并重启。
  ///
  /// 根因防护（对齐 Windows 的崩溃防护）：
  /// 1. 先校验产物确实是 zip（PK 魔数），拦掉代理 HTML/截断文件。
  /// 2. 解压产物无 `.app` / 找不到运行中 bundle → 抛 [UpdateInstallerException]
  ///    （上层 catch → SnackBar），绝不在没有接班脚本时静默退出。
  /// 3. 仅当分离脚本**确实启动成功**后才 `exit(0)`。
  static Future<void> runAndExit(
    String zipPath, {
    required String targetVersion,
    String? currentExecutablePath,
    int? currentPid,
    Future<MacSwapStartedProcess> Function(String scriptPath)? startProcess,
    void Function(int code)? exitProcess,
    DateTime Function()? now,
  }) async {
    final DateTime Function() clock = now ?? DateTime.now;
    final File zip = File(zipPath);

    // 1. 校验是真 zip。
    List<int> head;
    final RandomAccessFile raf = await zip.open();
    try {
      head = await raf.read(4);
    } finally {
      await raf.close();
    }
    if (!isZipHeader(head)) {
      throw UpdateInstallerException(
        'Downloaded macOS update is not a valid zip archive '
        '(${head.length} bytes read); refusing to install.',
      );
    }

    // 2. 反解运行中 app bundle 路径。
    final String execPath =
        currentExecutablePath ?? Platform.resolvedExecutable;
    final String? appBundle = macAppBundlePathForExecutable(execPath);
    if (appBundle == null) {
      throw UpdateInstallerException(
        'Cannot locate the running .app bundle from "$execPath"; in-app '
        'update requires Fushi launched as an .app.',
      );
    }

    // 3. 解压到 updates 目录下的暂存目录。
    final Directory updatesDir = zip.parent;
    final Directory extractDir = Directory(
      '${updatesDir.path}${Platform.pathSeparator}'
      'mac-update-$targetVersion.extracted',
    );
    if (await extractDir.exists()) {
      await extractDir.delete(recursive: true);
    }
    await extractDir.create(recursive: true);
    final ProcessResult unzip = await Process.run('/usr/bin/ditto', <String>[
      '-x',
      '-k',
      zipPath,
      extractDir.path,
    ]);
    if (unzip.exitCode != 0) {
      throw UpdateInstallerException(
        'Failed to extract macOS update zip (ditto exit ${unzip.exitCode}): '
        '${unzip.stderr}',
      );
    }

    // 4. 在解压目录里找唯一 `.app`。
    final String? newApp = _findAppBundleIn(extractDir);
    if (newApp == null) {
      throw UpdateInstallerException(
        'Extracted macOS update contains no .app bundle under '
        '${extractDir.path}.',
      );
    }

    // 5. 写握手标记 + 替换脚本。
    final File markerFile = MacUpdateHandoff.markerFile(updatesDir);
    final File resultFile = MacUpdateHandoff.resultFile(updatesDir);
    await MacUpdateHandoff.writePending(
      markerFile: markerFile,
      targetVersion: targetVersion,
      targetAppPath: appBundle,
      startedAt: clock(),
    );
    final int parentPid = currentPid ?? pid;
    final String backupPath =
        '${updatesDir.path}${Platform.pathSeparator}'
        'mac-update-$targetVersion.backup';
    final String logPath =
        '${updatesDir.path}${Platform.pathSeparator}'
        'mac-update-$targetVersion.log';
    final String script = buildMacSwapScript(
      parentPid: parentPid,
      newAppPath: newApp,
      targetAppPath: appBundle,
      backupPath: backupPath,
      extractDir: extractDir.path,
      resultPath: resultFile.path,
      logPath: logPath,
    );
    final File scriptFile = File(
      '${updatesDir.path}${Platform.pathSeparator}'
      'mac-update-$targetVersion.sh',
    );
    await scriptFile.writeAsString(script, flush: true);

    // 6. 分离启动脚本（脚本自己等本进程退出后再替换）。
    final MacSwapStartedProcess started =
        await (startProcess ?? _startDetachedScript)(scriptFile.path);
    if (started.pid == null) {
      // 脚本没起来 = 不会有替换发生，本轮失败此刻已由上层 catch → SnackBar 告知。
      // 删掉刚写的握手标记，避免下次启动 reconcile 误报「更新未完成」重复打扰。
      try {
        if (await markerFile.exists()) await markerFile.delete();
      } catch (_) {
        // best-effort：删失败也无大碍，reconcile 幂等只提示一次。
      }
      throw UpdateInstallerException(
        'Failed to start the macOS update swap script; keeping the current '
        'version.',
      );
    }

    // 7. 退出本进程，让脚本接管替换。主动退出 = 正常退出，标 clean，免得下次启动
    // 把这次更新误报成闪退（同 Windows 安装器交接）。
    AppExitCoordinator.instance.terminate(
      'updateHandoff',
      exitWith: exitProcess,
    );
  }

  static Future<MacSwapStartedProcess> _startDetachedScript(
    String scriptPath,
  ) async {
    final Process process = await Process.start('/bin/sh', <String>[
      scriptPath,
    ], mode: ProcessStartMode.detached);
    return MacSwapStartedProcess(pid: process.pid);
  }

  static String? _findAppBundleIn(Directory dir) {
    try {
      for (final FileSystemEntity entity in dir.listSync()) {
        if (entity is Directory && entity.path.endsWith('.app')) {
          return entity.path;
        }
      }
    } catch (_) {
      // 目录读取失败 → 返回 null，调用方抛「无 .app」错误。
    }
    return null;
  }
}
