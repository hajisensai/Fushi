import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi/src/sync/interconnect_playback_position_sync.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;
import 'package:fushi_engine/sync/register/register_sync_kernel.dart';

// 远端视频断点的 LWW 判定只有一份：开播位置走 [VideoProgressStore.resumePoint]，库页
// 卡片「看到 X」（已经一次读齐了本机断点）走它的同一条规则 [newestVideoPosition]
// （BUG-4304 / BUG-4303）。互联 host 上 sweep 同步的那个键（当前集 / 单视频 / 合集
// 成员）不走 LWW：开播走与 sweep 同一份三方判定
// （`InterconnectRemotePlaybackSession.startPositionFor`，BUG-4436），卡片也按同一份
// 判定取值（[InterconnectPlaybackPositionSync.displayPosition]）——冲突待裁决时两处都
// 是本机位置，不会卡片写着 host 的进度、点开却从本机位置起播。LWW 只是读不到 host
// 作用域（离线）时两处共同的回退。

/// 清单条目带回的 host 断点属于哪一集：单视频 / 合集成员恒 0；host 播放列表是
/// host 的当前集（清单只带这一集的进度，见播放页 `_resolveRemoteInitialPositionMs`
/// 的 `hostProgressApplies`）。本机断点键按这一集取。
HostEpisodeIndex remoteVideoListedEpisode(RemoteVideoInfo info) =>
    info.isPlaylist ? info.currentEpisode : HostEpisodeIndex.single;

/// 远端视频开播位置（TODO-653/885 → BUG-4304）：本机带戳断点、host 清单快照、
/// 互联 host 此刻的断点三者「取较新时间戳」（[VideoProgressStore.resumePoint]）。
/// 用于非三方场景（媒体服务器、host-playlist 非首集），以及互联三方判定
/// （BUG-4436）读 host 失败时的离线回退（此时 [askHost] 为 false）。
///
/// - 本机断点从进度表读（[VideoProgressStore.resumePoint] 内部读），与互联 sweep 同一口径：
///   sweep 把 host 的新断点落进表，续播就从新位置开始，不会让本机旧断点经实时上报
///   （戳 = now）盖掉 host 的新进度。
/// - [listed] 是清单条目带回的 host 断点（清单不适用于这一集时传 `0@0`）。清单
///   有缓存（`RemoteLibraryCache`）且页面常驻，可能是几分钟前的快照。
/// - 互联 host 是视频进度的真相端（sweep 的 `remotePosition` 读的就是它），开播
///   时再问一次 host 此刻的断点；host 不可达时退回前两者（离线照常能播）。
///   [askHost] 为 false 时不问（调用方刚读 host 失败，再问只会多等一轮超时）。
///
/// 只读，不写本机也不写 host。
Future<int> resolveRemoteVideoResumeMs({
  required FushiDatabase db,
  required RemoteVideoClient client,
  required String uid,
  required HostEpisodeIndex episodeIndex,
  required PlaybackPosition listed,
  bool listedCompleted = false,
  bool askHost = true,
}) async {
  PlaybackPosition host = listed;
  final InterconnectSyncBackend? liveHost = askHost
      ? interconnectHostOf(client)
      : null;
  if (liveHost != null) {
    try {
      final PlaybackPosition live = await liveHost.remoteVideoPosition(
        uid,
        episodeIndex: episodeIndex,
      );
      host = newestVideoPosition(
        listed,
        live,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      debugPrint('[remoteVideoResume] host position read failed: $e');
    }
  }
  final VideoProgressStore store = VideoProgressStore.of(db);
  final VideoProgressKey key = VideoProgressKey(
    uid,
    episodeIndex: episodeIndex.value,
  );
  // BUG-6246：已看过的集在本机重看时，媒体服务器停播低于最小续播门槛（如 Emby 默认
  // MinResumePct = 5%）会保持 Played=true、把断点归零并刷新 LastPlayedDate；若本机
  // 早已标过已看且留着非零重看断点，不再用服务器的 0 覆盖它。尚未看过的集在另一端
  // 看完（local.isCompleted == false）仍照常归零。
  final VideoProgress local = await store.read(key);
  final PlaybackPosition effectiveRemote =
      listedCompleted &&
          host.positionMs <= 0 &&
          local.isCompleted &&
          local.positionMs > 0
      ? (positionMs: 0, updatedAtMs: 0)
      : host;
  final PlaybackPosition winner = await store.resumePoint(
    key,
    remoteSnapshot: effectiveRemote,
  );
  return winner.positionMs < 0 ? 0 : winner.positionMs;
}

/// 远端清单条目换成「本机库断点 vs 清单断点取较新」后的副本（BUG-4303），给库页
/// 卡片的「看到 X」/ 继续观看 / 进度条用。
///
/// 清单是 host 的快照，经 `RemoteLibraryCache`（TTL）缓存，页面又常驻：互联 sweep
/// 把 host 更新的断点落进本机库、或本机刚看完回来，清单里仍是旧值。开播位置早已
/// 认本机库断点（[resolveRemoteVideoResumeMs]），卡片却只认清单，两处显示与实际续播
/// 对不上。这里与开播用同一份判定，本机断点一次查询读齐：
///
/// - [threeWay] 非 null（互联 host 的位置基线，[remoteVideoCardBaselines]）且条目的
///   断点落在 sweep 同步的键上（集号 ≤ 0）→ 三方判定
///   （[InterconnectPlaybackPositionSync.displayPosition]，BUG-4436）；
/// - 其余（媒体服务器、host 播放列表非首集、读不到 host 作用域）→ 取较新时间戳
///   （[newestVideoPosition]，与开播的 [VideoProgressStore.resumePoint] 同一条规则）。
///
/// 结论是清单那份的条目原样返回（同一对象）。
Future<List<RemoteVideoInfo>> withLocalRemoteVideoPositions(
  FushiDatabase db,
  List<RemoteVideoInfo> videos, {
  RegisterBaselineSnapshot? threeWay,
}) async {
  if (videos.isEmpty) return videos;
  final Map<VideoProgressKey, VideoProgress> progress =
      await VideoProgressStore.of(
        db,
      ).readMany(<String>[for (final RemoteVideoInfo v in videos) v.id]);
  if (progress.isEmpty) return videos;
  return <RemoteVideoInfo>[
    for (final RemoteVideoInfo info in videos)
      _withLocalPosition(info, progress, threeWay),
  ];
}

/// 库页卡片用的互联位置基线：[source] 是互联 host 且会话已选定它时给出那台 host
/// 的基线快照，否则 null（媒体服务器 / 云盘没有三方判定；离线时不为此等选路，卡片
/// 退回取较新时间戳，与开播的离线回退同一口径）。
Future<RegisterBaselineSnapshot?> remoteVideoCardBaselines(
  FushiDatabase db,
  Object? source,
) async {
  final InterconnectSyncBackend? host = interconnectHostOf(source);
  if (host == null) return null;
  try {
    return await InterconnectPlaybackPositionSync(
      db: db,
      backend: host,
      kind: PlaybackPositionKind.video,
    ).loadBaselineSnapshotIfResolved();
  } catch (e) {
    // 取不到作用域（配对刚被删、会话正在换 host）：这一轮按离线处理。
    debugPrint('[remoteVideoResume] card baselines unavailable: $e');
    return null;
  }
}

RemoteVideoInfo _withLocalPosition(
  RemoteVideoInfo info,
  Map<VideoProgressKey, VideoProgress> progress,
  RegisterBaselineSnapshot? threeWay,
) {
  final HostEpisodeIndex episode = remoteVideoListedEpisode(info);
  final VideoProgress? localRow =
      progress[VideoProgressKey(info.id, episodeIndex: episode.value)];
  final PlaybackPosition local =
      localRow?.position ?? (positionMs: 0, updatedAtMs: 0);
  final PlaybackPosition listed = (
    positionMs: info.positionMs,
    updatedAtMs: info.positionUpdatedAtMs,
  );
  final PlaybackPosition effectiveListed =
      info.completedAt != null &&
          listed.positionMs <= 0 &&
          (localRow?.isCompleted ?? false) &&
          local.positionMs > 0
      ? (positionMs: 0, updatedAtMs: 0)
      : listed;
  final int nowMs = DateTime.now().millisecondsSinceEpoch;
  final PlaybackPosition winner = threeWay != null && !episode.isPlaylistEpisode
      ? InterconnectPlaybackPositionSync.displayPosition(
          key: info.id,
          local: local,
          remote: effectiveListed,
          snapshot: threeWay,
          nowMs: nowMs,
        )
      : newestVideoPosition(local, effectiveListed, nowMs: nowMs);
  if (winner == listed) return info;
  return info.withPosition(
    positionMs: winner.positionMs,
    positionUpdatedAtMs: winner.updatedAtMs,
  );
}
