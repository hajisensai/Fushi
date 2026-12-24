import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/platform/widget_progress.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/optional_host_modules.dart';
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

  /// 引擎此刻对 [jobs] 的进度 / 速度 / 阶段（任务 id → 桌面小组件的词汇）；没在跑的不在表里。
  Future<Map<String, WidgetDownloadLiveState>> liveDownloadStates(
    DownloadCenter downloadCenter,
    List<VideoDownloadJobRow> jobs,
  );

  /// 数据根搬走后，把 [directory] 下内置引擎续传文件里记的绝对路径逐个改写。每个文件改写
  /// 之前先 await [beforeWrite]（迁移账本在这里把原字节刷盘）。
  Future<DataRootPathRebase> rebaseTorrentFastResume(
    String directory,
    String Function(String savePath) rebase, {
    Future<void> Function(File file, Uint8List originalBytes)? beforeWrite,
  });

  /// 代下载、订阅、出借 BT 引擎。
  DownloadHostModules hostModules(DownloadCenter downloadCenter);
}

/// 本机当互联主机时，下载中心出的三个路由模块（建服务器时现建）。
typedef DownloadHostModules = ({
  InterconnectHostModule Function() downloads,
  InterconnectHostModule Function() subscriptions,
  PeerTorrentEngineModuleFactory Function() torrentEngine,
});

/// 见 [DownloadsFeature]。
final RestrictedSlot<DownloadsFeature> downloadsFeature =
    RestrictedSlot<DownloadsFeature>('downloads');
