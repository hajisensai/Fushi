import 'package:fushi/src/restricted/downloads_ui_feature.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/download_notice.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:fushi/src/media/discovery/sources/core_audio_discovery_source.dart';

/// 下载一条发现资源（发现页「下载」与「AI 下载」共用的唯一路径）：按 payloadKind
/// 分流——torrent 交给下载中心（[DownloadsUiFeature.startTorrentItem]）；http 直链进 `discoveryDownloadQueue`
/// （下完自动入库）。失败记日志。返回 [DownloadStartResult]：是否已交给下载后端
/// + 要告诉用户的话——这里**不弹 toast**，页面用 [showDownloadStartNotices] 显示，
/// 桌面控制通道把同一份原因回给 CLI。
///
/// [context] 用于上传同意框等交互；调用方负责「解析中」这类页内状态。
Future<DownloadStartResult> startDiscoveryItemDownload({
  required BuildContext context,
  required AppModel appModel,
  required DiscoveryResourceItem item,
}) async {
  if (!item.isDownloadable) {
    return const DownloadStartResult.declined('这条资源不可下载');
  }
  // 第三方游戏资源站（真红小站 / 内置 AList）：压缩包、安装程序有恶意软件风险，
  // 先给一次风险说明（勾过「不再提示」就跳过），取消 = 这次不下。
  if (item.kind == DiscoveryMediaKind.game &&
      isExternalDiscoverySource(
        appModel.discoveryHost.mediaDiscoveryService,
        item.sourceId,
      )) {
    if (!await confirmDownloadNotice(
          context,
          DownloadNoticeKind.gameResource,
          method: discoveryTransferMethodOf(item.payloadKind),
        ) ||
        !context.mounted) {
      return const DownloadStartResult.declined('未确认游戏资源风险说明（app 内已取消）');
    }
  }
  switch (item.payloadKind) {
    case DiscoveryPayloadKind.torrent:
      final DownloadsUiFeature? downloads = downloadsUiFeature.orNull;
      if (downloads == null) {
        return const DownloadStartResult.declined('本构建不带下载中心');
      }
      return downloads.startTorrentItem(
        context: context,
        appModel: appModel,
        item: item,
      );
    case DiscoveryPayloadKind.httpFile:
      final bool added = appModel.discoveryHost.discoveryDownloadQueue.enqueue(
        item,
        destinationDir: await appModel.discoveryHost.discoveryDownloadDirFor(
          item.kind,
        ),
      );
      return added
          ? DownloadStartResult.started(<DownloadStartNotice>[
              DownloadStartNotice.success(t.discovery_download_queued),
            ])
          : const DownloadStartResult.declined('同一地址已在直链下载队列中');
  }
}
