/// app 的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 主进程开主库（升级）之后、任何媒体服务启动前执行，不受任何功能模块开关控制；
/// `:popup` 与复习写入宿主不跑（它们不拥有文件布局）。各步骤由负责的 PR 把
/// [PendingHostStep] 换成 `FileHostStep` 实现，并把 [V183HostStepId.implemented] 改成
/// true（升级门按它判，见 `pendingV183Segments`）。两者一致由静态守卫
/// `test/storage/app_host_steps_registry_guard_test.dart` 在 CI 里查（清单要运行期参数，
/// 守卫用占位参数调 [appHostSteps] 构造同一份清单）。
///
/// 每一代主库开库后 `AppModel` 用 [buildAppHostStepRunner] 建**一个**执行器、先跑一遍
/// （[HostStepRunner.run]，失败按各步骤声明的 [HostStepFailurePolicy] 处理）；同一个实例
/// 也是各步骤消费端的重试入口（[HostStepRunner.runStep]，如 LNReader 面的「状态读取失败
/// → 重试」）——不另开导入通道，同一步骤的并发调用由执行器合并。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

import 'package:fushi/src/media/novel/online_book/lnreader_legacy_state.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/restricted/online_novel_feature.dart';
import 'package:fushi/src/storage/app_layout_step.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/app_icon_preferences.dart'
    show retiredIconCustomPathPrefKey;
import 'package:shared_preferences/shared_preferences.dart';

/// app 的步骤实现位（顺序 = [V183HostStepId.on] 的 app 段，执行器构造期校验）。
///
/// [databaseDirectory] 是数据根（support 根：`AppStorageArea.lnreader` 与本地发音库目录由它
/// 派生）；[platformSupportDirectory] 是平台 support 根（窗口图标目录由它派生）；
/// [removeRetiredIconPathPref] 删 v182 存自选图标路径的 SharedPreferences 键（缺省走
/// SharedPreferences，测试注入）；[animeDownloadsDirectory] 是下载数据根（`AppStorageArea.animeDownloads`，旧 JSON 计划
/// 在它的 `plans/` / `subscriptions/` 下）；[resolveLegacyDownloadBackend] 解析这一跳的
/// 下载后端，[resolveLegacySubscriptionTargetSourceId] 解析旧订阅并入新订阅服务时的落地
/// 来源；[onLegacyImportIssue] 收旧计划导入的问题（宿主记日志）。
List<HostStep> appHostSteps({
  required String databaseDirectory,
  required String platformSupportDirectory,
  required Directory animeDownloadsDirectory,
  required LegacyDownloadBackendResolver resolveLegacyDownloadBackend,
  required LegacySubscriptionTargetResolver
  resolveLegacySubscriptionTargetSourceId,
  void Function(LegacyImportIssue issue)? onLegacyImportIssue,
  Future<void> Function()? removeRetiredIconPathPref,
}) => <HostStep>[
  AppLayoutStep(
    supportDirectory: Directory(databaseDirectory),
    platformSupportDirectory: Directory(platformSupportDirectory),
    removeRetiredIconPathPref:
        removeRetiredIconPathPref ?? _removeRetiredIconPathPref,
  ),
  LnReaderLegacyImportStep(
    root: Directory(AppStorageArea.lnreader.pathUnder(databaseDirectory)),
    legacyBuiltinStoreUrl: onlineNovelFeature.orNull?.legacyBuiltinStoreUrl,
  ),
  VideoDownloadLegacyImportStep(
    baseDirectory: animeDownloadsDirectory,
    resolveBackend: resolveLegacyDownloadBackend,
    resolveSubscriptionTargetSourceId: resolveLegacySubscriptionTargetSourceId,
    onIssue: onLegacyImportIssue,
  ),
];

/// v182 的 `app_icon_custom_path`（SharedPreferences）：自选图标落点改由登记区域派生后删掉。
Future<void> _removeRetiredIconPathPref() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  if (prefs.containsKey(retiredIconCustomPathPrefKey)) {
    await prefs.remove(retiredIconCustomPathPrefKey);
  }
}

/// 本代主库的 app 宿主步骤执行器（见库文档；参数原样交给 [appHostSteps]）。
HostStepRunner buildAppHostStepRunner({
  required FushiDatabase database,
  required String databaseDirectory,
  required String platformSupportDirectory,
  required Directory animeDownloadsDirectory,
  required LegacyDownloadBackendResolver resolveLegacyDownloadBackend,
  required LegacySubscriptionTargetResolver
  resolveLegacySubscriptionTargetSourceId,
  void Function(LegacyImportIssue issue)? onLegacyImportIssue,
}) => HostStepRunner(
  db: database,
  side: HostStepSide.app,
  steps: appHostSteps(
    databaseDirectory: databaseDirectory,
    platformSupportDirectory: platformSupportDirectory,
    animeDownloadsDirectory: animeDownloadsDirectory,
    resolveLegacyDownloadBackend: resolveLegacyDownloadBackend,
    resolveLegacySubscriptionTargetSourceId:
        resolveLegacySubscriptionTargetSourceId,
    onLegacyImportIssue: onLegacyImportIssue,
  ),
);
