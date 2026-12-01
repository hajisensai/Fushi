/// 自更新的平台安装层：一个接口（[PlatformUpdater] / [PackageManagedUpdater]）、一个
/// 选平台的工厂（[updaterForCurrentPlatform]）、各平台一个实现文件：
///
/// * `updaters/android_updater.dart` —— APK 选包（ABI）+ 系统安装器。
/// * `updaters/windows_updater.dart` —— Inno 安装包 + launcher 交接 + 安装诊断。
/// * `updaters/mac_updater.dart` —— zip 包 + 分离脚本换 `.app`。
/// * `updaters/ios_updater.dart` —— 只检查、按安装来源落到分发渠道。
/// * `flatpak_updater.dart` —— 由 Flatpak portal 拉取部署。
///
/// 平台判断只在 [updaterForCurrentPlatform] 出现一次；跨平台的差异（选包、安装、
/// 落地页、自动安装退避、换包交接对账）都是接口上的方法，调用方不写 `Platform.isX`。
/// release / 资产模型与版本判据在 `package:fushi_engine/updates/release_model.dart`。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:fushi/src/utils/misc/flatpak_updater.dart';
import 'package:fushi/src/utils/misc/update_checker.dart'
    show UpdateDownloadCancellation;
import 'package:fushi/src/utils/misc/update_landing.dart';
import 'package:fushi/src/utils/misc/updaters/android_updater.dart';
import 'package:fushi/src/utils/misc/updaters/ios_updater.dart';
import 'package:fushi/src/utils/misc/updaters/mac_updater.dart';
import 'package:fushi/src/utils/misc/updaters/windows_updater.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi_engine/utils/misc/sha256_digest.dart';

export 'package:fushi_engine/updates/release_model.dart'
    show UpdateAsset, UpdateChannel;
export 'package:fushi/src/utils/misc/updaters/android_updater.dart';
export 'package:fushi/src/utils/misc/updaters/ios_updater.dart';
export 'package:fushi/src/utils/misc/updaters/mac_updater.dart';
export 'package:fushi/src/utils/misc/updaters/windows_updater.dart';
export 'update_handoff.dart'
    show
        WindowsDetectedInstallLocation,
        WindowsInnoDeleteFileFailure,
        WindowsInstallerDiagnostics,
        WindowsProcessInfo,
        parseWindowsInnoDeleteFileFailures;

/// 本进程**亲手**按发布方公布的 SHA-256 校验通过的更新包（BUG-3567）。
///
/// 安装包落在用户可写的 updates 目录，旁边的 `.meta.json` 同样可写，都不能当「这个文件
/// 已校验」的凭据；只有下载引擎在本进程里刚核过的结论可信。下载完成（或复用已完成的
/// 下载）且资产带有公布的哈希时由下载层登记；安装层据此决定能否把安装器经 UAC 提权，
/// 并把这个哈希交给 launcher 在锁住文件后复核。进程内状态：重启后清空，届时重新下载 /
/// 复用会再走一遍校验并重新登记。
abstract final class UpdateDownloadTrust {
  static final Map<String, String> _verified = <String, String>{};

  static String _key(String path) => File(path).absolute.path.toLowerCase();

  /// 下载层：[file] 已按 [sha256Digest]（发布方公布的值）校验通过。
  static void recordVerified(File file, String sha256Digest) {
    final String? digest = normalizeSha256Digest(sha256Digest);
    if (digest == null) return;
    _verified[_key(file.path)] = digest;
  }

  /// 安装层：[file] 在本进程里按公布哈希校验过的话返回那个哈希，否则 null。
  static String? verifiedSha256For(File file) => _verified[_key(file.path)];

  @visibleForTesting
  static void debugReset() => _verified.clear();
}

/// 每平台的更新策略：选包（[selectAsset]）+ 安装（[apply]）。
/// 共享的 GitHub 拉取/版本比较/下载浮层仍在 UpdateChecker。
abstract class PlatformUpdater {
  /// 当前平台是否支持「检查更新」（iOS/未实现桌面也为 true，只是 apply=打开发布页）。
  bool get supportsUpdateCheck;

  /// 当前平台是否支持「应用内安装」（决定是否显示自动安装、是否走下载→apply）。
  bool get supportsInAppInstall;

  /// 从 release 的 [assets]（每项含 name / browser_download_url）挑本平台可安装包的
  /// 下载 URL；null = 无适配包（上层回退打开发布页）。
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  });

  /// 应用已下载到 [file] 的更新。仅在 [supportsInAppInstall] 为 true 时被调用。
  Future<void> apply(File file, String version);

  /// 本安装绑定的更新通道；非 null 时**覆盖**设置里的通道。只有「装哪条轨由安装方式
  /// 决定、应用内换不了」的平台才返回值（Flatpak：portal 只能更新已安装的 branch）。
  UpdateChannel? get installedChannel => null;

  /// 不能应用内安装时，「前往下载」按钮该落到哪里。默认 = GitHub release 网页
  /// （[releaseHtmlUrl]），即所有桌面/未实现平台的既有行为。
  ///
  /// 做成平台方法而不是在 update_checker 里 `if (Platform.isIOS)`：「本平台的更新
  /// 从哪儿来」和「本平台怎么选包/怎么装」是同一个问题的三个面，属于同一个
  /// [PlatformUpdater]；散到调用方就会出现「某个入口忘了分流」的静默空档。
  Future<UpdateLanding> resolveDownloadLanding(String releaseHtmlUrl) async =>
      UpdateLanding(url: releaseHtmlUrl, kind: UpdateLandingKind.releasePage);

  /// 上一轮对 [version] 这个确切版本的应用内安装是否没落地（换包交接标记仍在）。是则
  /// 自动安装退回手动确认，打断「装不成 → 重启 → 又自动装」死循环（TODO-1197/1198）。
  /// 只有经跨进程交接安装的平台（Windows launcher、macOS 换包脚本）有这份标记；其余
  /// 平台恒 false。读标记出错由调用方按 fail-open 处理。
  Future<bool> shouldBackOffAutoInstall({
    required String version,
    required Directory updatesDir,
  }) async => false;
}

/// 更新由系统包管理器取回并安装、Fushi 不下载文件的平台（Linux Flatpak，见
/// [FlatpakUpdater]）。
///
/// 下载 → [apply] 的两步换成 [stage]（包管理器拉取并部署，本进程仍跑旧版）→
/// [restartIntoStagedUpdate]（启动新版并退出本进程）。所有入口（对话框 / 自动安装 /
/// 控制通道 / 互联 host 远程更新）按 `updater is PackageManagedUpdater` 分流，不伪造下载文件。
abstract class PackageManagedUpdater extends PlatformUpdater {
  /// 拉取并部署 [version]。进度 0..1 经 [onProgress]；[cancellation] 取消时以
  /// `UpdateDownloadCancelledException` 结束。
  Future<void> stage(
    String version, {
    required void Function(double progress) onProgress,
    UpdateDownloadCancellation? cancellation,
  });

  /// 启动已部署的新版本并退出本进程。
  Future<void> restartIntoStagedUpdate(String version);

  @override
  Future<void> apply(File file, String version) async {
    throw StateError('PackageManagedUpdater has no downloaded file to apply');
  }
}

/// 本平台能否「应用内安装」（单一真相源 = 本平台 [PlatformUpdater.supportsInAppInstall]）：
/// Android / Windows / macOS 恒可；Linux 只在发布通道的 Flatpak 里可（[FlatpakUpdater]）；
/// iOS 禁止应用内安装可执行文件，永远只「检查→打开发布页」（[IosUpdater]）。
bool platformSupportsInAppInstall() =>
    updaterForCurrentPlatform().supportsInAppInstall;

/// Flutter `--split-per-abi` 产出的 Android ABI 标签（CI 的 `app-<abi>-release.apk`
/// 即据此重命名为 `fushi-<version>-<abi>.apk`，见 `.github/workflows/release.yml`）。
/// 作为「stable release 资产命名」单一真相源的一部分，供 [synthesizeStableAssetNames]
/// 在没有 GitHub API 资产清单时（TODO-404：纯 GFW 下检查只能拿到 302 跳转里的 tag）
/// 重建候选资产名。
const List<String> kAndroidReleaseAbis = <String>[
  'arm64-v8a',
  'armeabi-v7a',
  'x86_64',
];

/// **纯函数**：按 release 资产命名规则，为某个 stable [version]（已 normalize、不带前导
/// `v`）合成「本应存在于该 release 的可安装资产名」列表。
///
/// 根因背景（TODO-404 / BUG-292）：纯 GFW 且无代理时，更新「检查」打 `api.github.com`
/// 必被镜像 403，唯一可成功的是 `github.com/.../releases/latest` 的 302 网页跳转——但
/// 它只给得到 tag，给不到 GitHub API 的 `assets` 清单。下载阶段又必须知道精确资产名才
/// 能拼出 `releases/download/<tag>/<name>`。命名规则本就是确定的（CI 固定生成），故这里
/// 据 [kAndroidReleaseAbis] + Windows setup 命名把候选资产名重建出来，喂回现有
/// `selectAsset`（Android 仍按设备真实 ABI 自行挑、Windows 直接命中 setup），不在
/// update_checker 里硬编码命名、不绕过既有挑包逻辑。
///
/// 只覆盖「能应用内安装」的平台（Android / Windows，见 [platformSupportsInAppInstall]）；
/// 其余平台 `selectAsset` 本就返 null（走打开发布页），无需合成。仅用于 **stable** 通道
/// （beta/debug 的列表网页经镜像 403，改读 CI 发到 `update-manifest` 分支的 latest.json，
/// 由其自带 assets 清单，见 `update_checker_release.dart` 的 `buildReleaseFromManifest`，TODO-705）。
List<String> synthesizeStableAssetNames(String version) {
  final List<String> names = <String>[
    // 终态全 fushi（2026-08-07 用户拍板）。Windows 走「更新桥」（Phase 5）：
    // 本行已切 fushi——从本提交发布的最后一个 hibiki-* 名安装包即桥版本，
    // 老用户升到桥后即可识别后续 fushi-* 资产。Android 无更新桥（跨包名不能
    // 就地更新，迁移链即通道），其 APK 行保持旧名直到老包停止发布。
    'fushi-$version-windows-setup.exe',
    'fushi-$version-macos-arm64.zip',
    for (final String abi in kAndroidReleaseAbis) 'fushi-$version-$abi.apk',
  ];
  return List<String>.unmodifiable(names);
}

/// 所有平台都至少支持「检查更新 → 打开发布页」。
bool platformSupportsUpdateCheck() => true;

PlatformUpdater updaterForCurrentPlatform() {
  if (Platform.isAndroid) return AndroidUpdater();
  if (Platform.isWindows) return WindowsUpdater();
  if (Platform.isMacOS) return MacUpdater();
  if (Platform.isIOS) return IosUpdater();
  if (Platform.isLinux) {
    final FlatpakInstallation? flatpak = FlatpakInstallation.current();
    if (flatpak != null) return FlatpakUpdater(installation: flatpak);
  }
  return UnsupportedUpdater();
}

/// 本产品族（`app.fushi.reader`）的发布资产名前缀。CI 对全平台产物统一按
/// `fushi-<version>-<平台后缀>` 命名，[synthesizeStableAssetNames] 合成的候选名同源。
const String kFushiAssetPrefix = 'fushi-';

/// **纯函数**：资产是否属于本产品族（BUG-1481）。
///
/// 改名过渡期两个产品从同一个 GitHub 仓库发版（桥包 `app.hibiki.reader` 的 `hibiki-*`
/// 与本体的 `fushi-*`），历史 release 里还躺着更早的无前缀资产。而挑包判据只看平台后缀
/// （`.apk` / `-windows-setup.exe` / `-macos-arm64.zip`），区分不出产品族——Android 上装到别族
/// 就是跨包名跨签名，系统直接拒（`INSTALL_FAILED_UPDATE_INCOMPATIBLE`）或并存成第二个
/// 空 app；桌面上则是把自己覆盖安装成已退场的老产品。
///
/// 判据用**白名单**而非「排除 hibiki-」：本族是新产品、资产名是闭集，全部由 CI 生成，
/// 没有需要兼容的无前缀历史产物（那些全属 hibiki 族）。白名单 fail-closed——真出现命名
/// 漂移是「不更新」，不是「装错产品」，方向上是安全的那侧；漂移由
/// `platform_updater_product_test.dart` 里 [synthesizeStableAssetNames] 的一致性用例挡住。
bool assetBelongsToThisProduct(String name) =>
    name.startsWith(kFushiAssetPrefix);

/// 从 asset map 安全取出可下载的 (name, url)。
///
/// 产品族过滤放在这里而不是各 `selectAsset`：这是所有平台把原始 asset map 变成候选的
/// **唯一漏斗**（Android / Windows / macOS / Flatpak 实现都经它），在漏斗上过滤意味着新增平台
/// 自动继承约束，也不存在「某个调用点忘了传 product 参数」这种静默装错包的空档。
/// 本族没有任何「有意去装别族产物」的场景，所以不需要把它做成可选参数。
Iterable<UpdateAsset> downloadableReleaseAssets(
  List<Map<String, dynamic>> assets,
) sync* {
  for (final Map<String, dynamic> a in assets) {
    final UpdateAsset asset = UpdateAsset.fromReleaseAsset(a);
    if (asset.name.isEmpty || asset.url.isEmpty) continue;
    if (!assetBelongsToThisProduct(asset.name)) continue;
    yield asset;
  }
}

/// Flatpak 以外的 Linux（没有发布的安装包）：可检查但不能自装，回退打开发布页。
class UnsupportedUpdater extends PlatformUpdater {
  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => false;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async => null;

  @override
  Future<void> apply(File file, String version) async {
    throw StateError('UnsupportedUpdater.apply must not be called');
  }
}

/// Windows 安装器启动/校验失败。被 UpdateChecker 的下载流程 catch → SnackBar 优雅
/// 降级，绝不让损坏下载或启动失败演化成「app 静默消失」式崩溃。
class UpdateInstallerException implements Exception {
  UpdateInstallerException(this.message);

  final String message;

  @override
  String toString() => 'UpdateInstallerException: $message';
}
