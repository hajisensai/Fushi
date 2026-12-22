import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show MediaSourceRow, VideoDownloadJobLifecycle;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart'
    show InterconnectHostAddress;
import 'package:fushi_engine/sync/sync_backend_type.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart'
    show HostDownloadJob, HostDownloadTarget;
import 'package:fushi/src/sync/interconnect_peer_addresses.dart'
    show groupInterconnectPeers;
import 'package:fushi/src/sync/sync_activity.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart'
    show SyncAssetChannelScope, SyncChannel, syncAssetChannelScopeOf;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show BackupImportMode, BackupImportPreset, backupImportSelectableCategories;

/// `dl add --device <x>` 的执行设备匹配：先按 hostId（[HostIdentity.of]：同一台 host 的
/// 全部地址、被认领到它的老地址都认），再按 host 的任一地址、设备名。找不到返回 null。
HostDownloadTarget? matchDownloadHost(
  List<HostDownloadTarget> targets,
  HostIdentityBook<FushiClientUrl> paired,
  String selector,
) {
  final List<String> hostUrls = <String>[
    for (final FushiClientUrl u in paired.membersOf(
      HostIdentity.hostId(selector),
    ))
      u.url,
  ];
  if (hostUrls.isNotEmpty) {
    for (final HostDownloadTarget target in targets) {
      if (hostUrls.any(target.isPeer)) return target;
    }
    return null;
  }
  for (final HostDownloadTarget target in targets) {
    if (target.isPeer(selector)) return target;
  }
  for (final HostDownloadTarget target in targets) {
    if (target.deviceName == selector) return target;
  }
  return null;
}

/// 能代下载的 host（`dl targets` 的执行设备列表）；hostId 取自配对清单（[HostIdentity.of]）。
Map<String, Object?> downloadHostToWire(
  HostDownloadTarget target,
  HostIdentityBook<FushiClientUrl> paired,
) {
  String? hostId;
  for (final FushiClientUrl u in paired.rows) {
    if (!target.isPeer(u.url)) continue;
    if (paired.identityOf(u) case HostIdIdentity(hostId: final String id)) {
      hostId = id;
      break;
    }
  }
  return <String, Object?>{
    'device': target.label,
    'url': target.baseUrl,
    if (hostId != null) 'hostId': hostId,
    'backend': target.backend,
    'kinds': target.kinds,
    // 能否在 `dl rm --device` 时选择删不删文件（BUG-3437；老 host 为 false）。
    'deleteFilesParam': target.deleteFilesParam,
    // 有没有条件撤销命令。false = 旧版本 host：要记撤销凭据的写操作（AI 助手的新建 /
    // 暂停 / 重试）交给它会被拒绝（`undo_unsupported`，见
    // `DownloadUndoUnsupportedByHost`）。
    'conditionalRestore': target.conditionalRestore,
  };
}

/// 互联 host 上的一条代下载任务（`dl ls --device <host>`）。字段与本机任务同名，
/// 外加执行设备；动作可用性与下载页「远端任务」卡同一判据。
Map<String, Object?> hostDownloadJobToWire(
  HostDownloadJob job, {
  required String device,
}) => <String, Object?>{
  'jobId': job.jobId,
  'title': job.title,
  'lifecycle': job.lifecycle,
  'stage': job.stage,
  'stageProgress': job.stageProgress,
  'updatedAt': job.updatedAt,
  if (job.lastError != null) 'lastError': redactCtlSecrets(job.lastError!),
  'device': device,
  'remote': true,
};

/// 远端任务卡的「已结束」判据：已结束的只能删，未结束的只能取消。
bool hostDownloadJobFinished(HostDownloadJob job) =>
    job.lifecycle == VideoDownloadJobLifecycle.completed ||
    job.lifecycle == VideoDownloadJobLifecycle.cancelled ||
    job.lifecycle == VideoDownloadJobLifecycle.failed;

/// 远端任务卡的「可重试」判据。
bool hostDownloadJobRetryable(HostDownloadJob job) =>
    job.lifecycle == VideoDownloadJobLifecycle.needsAttention ||
    job.lifecycle == VideoDownloadJobLifecycle.failed;
