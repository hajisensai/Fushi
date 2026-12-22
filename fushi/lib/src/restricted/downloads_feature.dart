import 'dart:io';

import 'package:fushi/src/models/download_center.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// 下载中心（torrent 引擎、任务流水线、订阅、「浏览」页）对公共代码露出的那几件事。
///
/// 没装（iOS）时：下载中心就是 [DownloadCenter] 本身，其余入口本来就过不了
/// `ModuleId.browse` / `StoreRestrictedCapability.downloads` 的门。
abstract interface class DownloadsFeature {
  /// 建带任务流水线与内置引擎的下载中心。
  DownloadCenter createDownloadCenter(DownloadCenterContext context);

  /// 宿主步骤 `n1/legacy_plans_final`：旧 JSON 下载计划 / 订阅的最后一次导入。
  HostStep legacyDownloadImportStep({
    required FushiDatabase database,
    required DownloadCenter downloadCenter,
    required Directory animeDownloadsDirectory,
  });
}

/// 见 [DownloadsFeature]。
final RestrictedSlot<DownloadsFeature> downloadsFeature =
    RestrictedSlot<DownloadsFeature>('downloads');
