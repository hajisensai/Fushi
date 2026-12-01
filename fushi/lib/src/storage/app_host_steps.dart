/// app 的 v183 宿主文件步骤清单（第 3 批 P0，设计 §2.5）。
///
/// 主进程开主库（升级）之后、任何媒体服务启动前执行，不受任何功能模块开关控制；
/// `:popup` 与复习写入宿主不跑（它们不拥有文件布局）。各步骤由负责的 PR 把
/// [PendingHostStep] 换成 `FileHostStep` 实现，并把 [V183HostStepId.implemented] 改成
/// true（升级门按它判，见 `pendingV183Segments`）。两者一致由静态守卫
/// `test/storage/app_host_steps_registry_guard_test.dart` 在 CI 里查（清单要运行期参数，
/// 守卫用占位参数调 [appHostSteps] 构造同一份清单）。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';

/// app 的步骤实现位（顺序 = [V183HostStepId.on] 的 app 段，执行器构造期校验）。
///
/// [animeDownloadsDirectory] 是下载数据根（`AppStorageArea.animeDownloads`，旧 JSON 计划
/// 在它的 `plans/` / `subscriptions/` 下）；[resolveLegacyDownloadBackend] 解析这一跳的
/// 下载后端，[resolveLegacySubscriptionTargetSourceId] 解析旧订阅并入新订阅服务时的落地
/// 来源；[onLegacyImportIssue] 收旧计划导入的问题（宿主记日志）。
List<HostStep> appHostSteps({
  required Directory animeDownloadsDirectory,
  required LegacyDownloadBackendResolver resolveLegacyDownloadBackend,
  required LegacySubscriptionTargetResolver
  resolveLegacySubscriptionTargetSourceId,
  void Function(LegacyImportIssue issue)? onLegacyImportIssue,
}) => <HostStep>[
  const PendingHostStep(V183HostStepId.d2LayoutApp),
  const PendingHostStep(V183HostStepId.m2LnreaderImport),
  VideoDownloadLegacyImportStep(
    baseDirectory: animeDownloadsDirectory,
    resolveBackend: resolveLegacyDownloadBackend,
    resolveSubscriptionTargetSourceId: resolveLegacySubscriptionTargetSourceId,
    onIssue: onLegacyImportIssue,
  ),
];

/// 跑 app 的宿主文件步骤（[steps] 由 [appHostSteps] 给）。
Future<HostStepReport> runAppHostSteps(
  FushiDatabase db, {
  required List<HostStep> steps,
}) => HostStepRunner(db: db, side: HostStepSide.app, steps: steps).run();
