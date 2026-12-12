/// 手动「立即检查更新」的唯一编排入口。
///
/// 设置页的按钮与更新中心里的「app 新版本」条目都落到这里：检查 → 弹「发现新
/// 版本」对话框 → 应用内下载 + 安装（能自装的平台）/ 前往本平台分发入口（iOS /
/// Linux）。app 版本更新**不再有**任何「打开发布页」的裸跳转——那条链路把用户
/// 丢到浏览器手动下载，而 UpdateChecker 早就有完整的应用内安装。
library;

import 'package:fushi_engine/updates/release_model.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/build_version.dart';
import 'package:fushi/src/utils/misc/platform_updater.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/update_check_cache.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';

/// 手动检查更新与生效通道从宿主读的东西（AppModel 实现）：版本元数据与偏好。窄接口让更新
/// 编排（以及只要它的互联 host 自更新）不经 import 链连到 AppModel。
abstract interface class AppUpdateCheckHost {
  /// 本机版本元数据（初始化后可读）。
  PackageInfo get packageInfo;

  /// 当前这一代的偏好仓库（更新通道、代理、检查缓存）。
  PreferencesRepository get prefsRepo;
}

/// TODO-898：手动「立即检查更新」防连点旗标（模块级）。UI 重入保护真正靠它——
/// UpdateChecker 内部的 `_activeCheckCancellation` 是「中断」语义、不挡重入。
bool _manualCheckInFlight = false;

/// 手动「立即检查更新」编排（TODO-898）。
///
/// 手动语义：`neverRemind: false`（无视用户「免提醒」偏好，主动点就要看到结果）+
/// `autoInstall: false`（发现新版只弹确认对话框，不沿用自动安装偏好静默装）。
/// 三种反馈走 toast：点击即时「检查中」、已是最新、检查失败；发现新版复用
/// UpdateChecker 既有对话框 → 应用内下载安装。
///
/// [channel] 为 null 时按 [appUpdateChannelOf]（设置 / 安装绑定）检查；调用方自己
/// 代表某条时间线时显式传入（BUG-4987：调试版流水线面板的「更新」按钮恒按 debug
/// 时间线查——通道设成 stable 却跑调试包的 TestFlight / 调试 APK 用户，面板说「有新
/// 调试版」，按钮就不能拿 stable manifest 去比、回一句「已是最新」）。
Future<void> checkAppUpdateNow(
  BuildContext context,
  AppUpdateCheckHost host, {
  UpdateChannel? channel,
}) async {
  final UpdateChannel effectiveChannel = channel ?? appUpdateChannelOf(host);
  if (revealDownloadForManualCheck(explicitChannel: channel)) return;
  if (_manualCheckInFlight) {
    // 更新中心条目 / 系统通知也从这里进来：在飞时静默早退等于「点了没反应」。
    FushiToast.show(msg: t.update_checking_now, severity: ToastSeverity.info);
    return;
  }
  _manualCheckInFlight = true;
  // TODO-1024 / BUG-479：缓存优先即时反馈——先读上次检查结果（按当前通道），据它立刻给
  // 「已是最新已知 vX」/「发现新版 vY」（校验中…）的乐观提示，不等网络；网络刷新随后
  // 在后台校验，结果以既有 onUpToDate / 对话框收口。无缓存（首检/畸形/换通道）才退回
  // 原「正在检查…」提示。
  // BUG-1836：同 home_page，半更新态下 exe 版本资源谎报新版本，
  // 据它比较会永判「已是最新」，用户困在旧代码里没有出路。
  final String currentVersion = resolveCurrentAppVersion(
    host.packageInfo.version,
  );
  final String currentBuildNumber = host.packageInfo.buildNumber;
  // BUG-846「谁后用谁」：缓存乐观比较用本机 release sequence（无后缀 `X.Y.Z` 正式版包 /
  // beta/debug 包都能取到），与网络路径 scheduleCheck 同源。远端 seq 从缓存的 latestTag 串
  // 自取（beta/debug 带尾号；正式版无 → 保守走基版本比较，网络刷新随后收口）。
  final int? currentReleaseSeq = currentReleaseSequence(
    version: currentVersion,
    buildNumber: currentBuildNumber,
  );
  final UpdateCheckCacheEntry? cached = cachedEntryForChannel(
    host.prefsRepo.updateCheckCache,
    effectiveChannel,
  );
  if (cached != null) {
    final bool newer = isUpdateVersionNewer(
      cached.latestTag,
      currentVersion,
      effectiveChannel,
      localSeq: currentReleaseSeq,
    );
    FushiToast.show(
      msg: newer
          ? t.update_cached_newer(version: cached.latestTag)
          : t.update_cached_up_to_date(version: cached.latestTag),
      severity: ToastSeverity.info,
    );
  } else {
    FushiToast.show(msg: t.update_checking_now, severity: ToastSeverity.info);
  }
  try {
    await UpdateChecker.scheduleCheck(
      context,
      currentVersion,
      currentBuildNumber: currentBuildNumber,
      neverRemind: false,
      autoInstall: false,
      betaChannel: effectiveChannel == UpdateChannel.beta,
      debugChannel: effectiveChannel == UpdateChannel.debug,
      customProxy: host.prefsRepo.updateCustomProxy,
      // 网络刷新跑完写回缓存，下次手动检查直接乐观显示（恒快）。
      cacheWriter: host.prefsRepo.setUpdateCheckCache,
      onUpToDate: () => FushiToast.show(
        msg: t.update_already_latest,
        severity: ToastSeverity.info,
      ),
      onError: (Object _) => FushiToast.show(
        msg: t.update_check_failed,
        severity: ToastSeverity.error,
      ),
    );
  } finally {
    _manualCheckInFlight = false;
  }
}

/// 手动「检查更新」先把在途下载的浮层拉回来（BUG-5168：浮层点过「隐藏」时，再点
/// 「检查更新」就是要回去看进度，不再查一遍网络）。返回 true = 已拉起、这次检查到此为止。
///
/// [explicitChannel] 是调用方显式代表的时间线（BUG-4987 调试版面板恒按 debug 查）：
/// 只拉回目标版本**恰好属于这条轨**的下载——stable 下载在途时，面板按 debug 查必须照样
/// 去查 debug manifest，不能被 stable 浮层截走（HBK-AUDIT-230）。
///
/// 为 null（设置页 / 更新中心 / 反馈进度，按用户自己的通道查）时拉回任一在途下载：
/// beta / debug 通道按嵌套合集也收正式版 / 预发布（BUG-846），用户通道下在途的下载
/// 可能属于更稳的那条轨；按「生效通道」精确匹配会把它漏掉，退回去重查网络，甚至在
/// 它还在下的时候又弹出另一版的对话框。
bool revealDownloadForManualCheck({UpdateChannel? explicitChannel}) =>
    UpdateChecker.revealActiveDownload(channel: explicitChannel);

/// 当前生效的更新通道：安装方式绑定了通道（Flatpak 的 branch）时用它，否则用设置
/// （与 [UpdateChecker.scheduleCheck] 内的 debug > beta > stable 优先级一致）。
UpdateChannel appUpdateChannelOf(AppUpdateCheckHost host) {
  final UpdateChannel? installed = updaterForCurrentPlatform().installedChannel;
  if (installed != null) return installed;
  if (host.prefsRepo.updateDebugChannel) return UpdateChannel.debug;
  if (host.prefsRepo.updateBetaChannel) return UpdateChannel.beta;
  return UpdateChannel.stable;
}
