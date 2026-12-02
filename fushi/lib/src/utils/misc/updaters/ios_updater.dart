/// iOS 自更新：只检查版本，不下载不安装；按安装来源落到 TestFlight / App Store /
/// 侧载发布页。
library;

import 'dart:io';

import 'package:fushi_engine/updates/release_model.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/src/utils/misc/update_landing.dart';

/// iOS：Apple 平台禁止应用内下载/执行外部可执行文件（即便当前不在 App Store，也守住
/// 合规边界便于将来上架）。永远只「检查版本→前往分发渠道」，[selectAsset] 恒 null 使
/// 上层走 `_showFallbackDialog`。
///
/// 「分发渠道」不是一条：TestFlight 装的包只能从 TestFlight 更新（TestFlight 本身就
/// 会自动更新，这里只是给用户一个手动入口），将来上架后 App Store 装的包只能从
/// App Store 更新，而 GitHub Release 里那个未签名 `fushi-<v>-ios.ipa` 只对 AltStore /
/// Sideloadly 侧载用户有意义。三者由**安装来源**（系统写的收据文件，见
/// [IosInstallSource]）决定，不由更新通道决定——按通道猜会把侧载用户送进 TestFlight
/// （他们进不去）、把 TestFlight 用户送去下一个装不上的 ipa。
class IosUpdater extends PlatformUpdater {
  @override
  bool get supportsUpdateCheck => true;

  @override
  bool get supportsInAppInstall => false;

  @override
  bool get restartsAfterInstall => false;

  @override
  AppStorageArea get updateDownloadsArea => AppStorageArea.updateDownloadsCache;

  @override
  Future<UpdateAsset?> selectAsset(
    List<Map<String, dynamic>> assets, {
    UpdateChannel channel = UpdateChannel.stable,
  }) async => null;

  @override
  Future<UpdateLanding> resolveDownloadLanding(String releaseHtmlUrl) async {
    final IosInstallSource source = await IosInstallSourceResolver.resolve();
    return iosUpdateLanding(source: source, releaseHtmlUrl: releaseHtmlUrl);
  }

  @override
  Future<void> apply(File file, String version) async {
    throw StateError('IosUpdater.apply must not be called');
  }
}
