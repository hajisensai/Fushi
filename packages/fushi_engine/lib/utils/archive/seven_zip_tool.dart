/// 本机没有可用的 7-Zip（没装，或版本低于 `kMinSevenZipVersion`）时由宿主下载一份的
/// 装配口：钉死的发行包表 [kSevenZipTool] 与进程级来源 [SevenZipProvisioning]。
///
/// 解 RAR 的唯一入口 `ArchiveUnpacker` 找不到 7-Zip 时经这里向宿主要一份（app 弹确认框、
/// 下载、校验、落位）；`SevenZipLocator` 也经这里认已经装好的那份。无头服务端不装来源，
/// 行为不变（`toolMissing` / `toolOutdated`）。
library;

import 'dart:ffi' show Abi;

import 'package:fushi_engine/utils/tools/pinned_tool.dart';

/// 钉死的 7-Zip 版本，与 Windows 随包脚本 `tools/bundle_7za.ps1` 的 `$Version` 一致
/// （守卫 `seven_zip_provisioning_test.dart`）。
///
/// - macOS / Linux：官方 release `ip7z/7zip` 的 `7z<ver>-{mac,linux-x64,linux-arm64}.tar.xz`
///   （mac 是通用二进制），可执行文件是包根的 `7zz`。
/// - Windows：官方只有安装器（要 7-Zip 才解得开），所以用本仓 `vendored-binaries` release 里
///   按内容寻址的 zip——由 `tools/package_7zip_windows.py` 把随包脚本从官方安装器
///   （SHA-256 钉死）取出的 `7z.exe` + `7z.dll` + `License.txt` 原样重打，可逐字节复现。
///
/// 升版本：照 `tools/package_7zip_windows.py` 文件头的步骤，四个包的 url / sizeBytes /
/// sha256 一起换。
const PinnedTool kSevenZipTool = PinnedTool(
  id: '7zip',
  version: '26.02',
  packages: <Abi, PinnedToolPackage>{
    Abi.windowsX64: PinnedToolPackage(
      url:
          'https://github.com/hajisensai/Fushi/releases/download/'
          'vendored-binaries/dd77adbc41b3ae35-7zip-26.02-windows-x64.zip',
      sizeBytes: 2489015,
      sha256:
          'dd77adbc41b3ae35fee8828572d21a8056e5004a3875dddc76ebbde11f97eb46',
      format: PinnedToolArchiveFormat.zip,
      executable: '7z.exe',
    ),
    Abi.macosArm64: _macPackage,
    Abi.macosX64: _macPackage,
    Abi.linuxX64: PinnedToolPackage(
      url:
          'https://github.com/ip7z/7zip/releases/download/26.02/'
          '7z2602-linux-x64.tar.xz',
      sizeBytes: 1571416,
      sha256:
          '41aaba7b1235304ab5aa0624530c67ae829496cd29e875925271efdccc28c03e',
      format: PinnedToolArchiveFormat.tarXz,
      executable: '7zz',
    ),
    Abi.linuxArm64: PinnedToolPackage(
      url:
          'https://github.com/ip7z/7zip/releases/download/26.02/'
          '7z2602-linux-arm64.tar.xz',
      sizeBytes: 1326944,
      sha256:
          '70ea6cc737ae1495ea2d7eb20ef3120fe579bd3f1a83a9d2362b62ec5bde2bba',
      format: PinnedToolArchiveFormat.tarXz,
      executable: '7zz',
    ),
  },
);

const PinnedToolPackage _macPackage = PinnedToolPackage(
  url: 'https://github.com/ip7z/7zip/releases/download/26.02/7z2602-mac.tar.xz',
  sizeBytes: 1859992,
  sha256: '1cf6760579502f87e591ff5c73a005ec50b3e4d6f507e8b038382d563c3175b9',
  format: PinnedToolArchiveFormat.tarXz,
  executable: '7zz',
);

/// 一次「要一份 7-Zip」的请求。
final class SevenZipProvisionRequest {
  const SevenZipProvisionRequest({
    required this.archivePath,
    this.rejectedVersion,
  });

  /// 正要解的归档（界面上显示文件名）。
  final String archivePath;

  /// 本机有 7-Zip 但太旧时它的版本说明（`SevenZipLocator.rejectedVersion`）；本机根本
  /// 没有 7-Zip 为 null。
  final String? rejectedVersion;
}

/// 宿主提供的 7-Zip 来源。
abstract interface class SevenZipProvisioner {
  /// 已经装好的那份的可执行文件路径；没装返回 null。只看磁盘，不提示、不联网。
  Future<String?> installed();

  /// 向用户确认后下载安装，返回可执行文件路径；用户不要、下载失败返回 null。
  Future<String?> provision(SevenZipProvisionRequest request);
}

/// 进程级 7-Zip 来源（宿主启动时装一次，与 `ArchivePasswords.provider` 同一套路）。
abstract final class SevenZipProvisioning {
  static SevenZipProvisioner? provider;
}
