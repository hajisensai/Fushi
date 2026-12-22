import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/host_identity.dart';

/// [url] 刚从 [previousHostId] 改归别的 host（地址归属闸里用户确认了「作为新设备
/// 配对」）：偏好正指向它时改写为旧 host 剩余的代表地址；旧 host 一条地址都不剩
/// → 清空（回本机，与 `resolveDownloadExecution`「解绑后回本机」同一语义）。偏好
/// 按 URL 存，不改写就会把下载静默投给新 host。[rowsAfter] 是改归属后的配对身份账；
/// 旧 host 剩下的地址按 [HostIdentity.of] 认（含被认领到它的老地址）。
Future<void> reconcileDownloadExecutionHostAfterReassign(
  PreferencesRepository prefs,
  HostIdentityBook<FushiClientUrl> rowsAfter, {
  required String url,
  required String previousHostId,
}) async {
  if (prefs.downloadExecutionHostUrl != url) return;
  final List<FushiClientUrl> reps = interconnectPeerRepresentatives(
    rowsAfter,
    rowsAfter.membersOf(HostIdentity.hostId(previousHostId)),
  );
  await prefs.setDownloadExecutionHostUrl(reps.isEmpty ? '' : reps.first.url);
}
