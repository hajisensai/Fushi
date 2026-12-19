/// 媒体服务器入库条目的重开规格与编号槽位（`VideoBooks.streamSpecJson`）——纯数据模型。
///
/// 从 `media_server_library.dart`（入库 / 封面 / 元数据服务，依赖封面服务与 `AppModel`）
/// 拆出（参照 `anime_source_book_spec.dart`）：同步层（`online_library_items.dart`）
/// 只要解析规格与分集槽位做跨端去重，不该为此 import 整个入库服务，避免把同步编排层
/// 拖进 `AppModel` 的 import 环（`import_cycle_guard_test`）。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';

import 'package:fushi/src/media/video/media_server/media_server_browser.dart';

/// 媒体服务器入库条目的重开规格（落 `VideoBooks.streamSpecJson`）。
@immutable
class MediaServerBookSpec {
  const MediaServerBookSpec({
    required this.serverId,
    required this.info,
    this.workId,
  });

  /// spec 的类型标记：与直链 spec / 在线视频源 spec 同列共存，互不误读。
  static const String kind = 'media-server';

  /// [MediaServerBrowser.serverId] / `MediaServerConfig.sourceId`（服务器 + 账号）。
  final String serverId;

  /// 条目快照（不含令牌：封面 URL 与断点在编码时剥掉，见 [encode]）。
  final RemoteVideoInfo info;

  /// 所属作品：集 = 剧 id，电影 = 自身 id。详情页按它判「这部作品在不在库」，
  /// 重开时按它挑同一部剧的连播成员。
  final String? workId;

  String get itemId => info.id;

  String encode() {
    // 封面 URL 可能带访问令牌（Jellyfin `api_key`），断点是入库那一刻的旧值：都不
    // 落库。重开时按服务器现取（见 `buildMediaServerLaunch`）。
    final Map<String, Object?> json = info.toJson()
      ..remove('coverUrl')
      ..remove('positionMs')
      ..remove('positionUpdatedAtMs');
    return jsonEncode(<String, Object?>{
      'kind': kind,
      'serverId': serverId,
      'workId': ?workId,
      'info': json,
    });
  }

  /// 解析失败（不是本种 spec / 旧数据 / 坏 JSON）返回 null，**绝不抛**。
  static MediaServerBookSpec? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?> || decoded['kind'] != kind) {
        return null;
      }
      final String serverId = decoded['serverId']?.toString() ?? '';
      final Object? info = decoded['info'];
      if (serverId.isEmpty || info is! Map) return null;
      final RemoteVideoInfo parsed = RemoteVideoInfo.fromJson(
        info.cast<String, Object?>(),
      );
      if (parsed.id.isEmpty) return null;
      final String? workId = decoded['workId']?.toString();
      return MediaServerBookSpec(
        serverId: serverId,
        info: parsed,
        workId: workId == null || workId.isEmpty ? null : workId,
      );
    } on Object {
      return null;
    }
  }
}

/// 一部入库的媒体服务器作品：服务器 + 作品 id（剧 id / 电影自身 id）。
typedef MediaServerLibraryWork = ({String serverId, String workId});

/// 媒体服务器分集在作品内的编号槽位（用于识别服务器重建索引后换掉 itemId 的同一集）。
typedef MediaServerEpisodeSlot = ({int? seasonNumber, int episodeNumber});

final RegExp _kEpisodeCodePattern = RegExp(
  r'\bS(\d+)E(\d+)\b',
  caseSensitive: false,
);

/// 服务器分集条目的编号槽位；无集号返回 null（不参与槽位替换匹配）。
MediaServerEpisodeSlot? mediaServerEpisodeSlotOfItem(MediaServerItem item) {
  if (item.type != MediaServerItemType.episode) return null;
  final int? episode = item.episodeNumber;
  if (episode == null) return null;
  return (seasonNumber: item.seasonNumber, episodeNumber: episode);
}

/// 已入库媒体服务器行的编号槽位：先解 spec 里的 [mediaServerEpisodeSortIndex]，
/// 缺失时回落标题里的 `SxxExx`；无号返回 null。
MediaServerEpisodeSlot? mediaServerEpisodeSlotOfRow(VideoBookRow row) {
  final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
    row.streamSpecJson,
  );
  if (spec == null) return null;
  return mediaServerEpisodeSlotOfSpec(spec);
}

/// [MediaServerBookSpec] 的编号槽位；非编号分集返回 null。
MediaServerEpisodeSlot? mediaServerEpisodeSlotOfSpec(MediaServerBookSpec spec) {
  final int? sortIndex = spec.info.collection?.sortIndex;
  if (sortIndex != null && sortIndex > 0) {
    final int episode = sortIndex % kMediaServerSeasonSlotWidth;
    final int season = sortIndex ~/ kMediaServerSeasonSlotWidth;
    if (episode != kMediaServerUnnumberedSlot) {
      return (
        seasonNumber: season == kMediaServerUnnumberedSlot ? null : season,
        episodeNumber: episode,
      );
    }
  }
  final RegExpMatch? match = _kEpisodeCodePattern.firstMatch(spec.info.title);
  if (match == null) return null;
  return (
    seasonNumber: int.parse(match.group(1)!),
    episodeNumber: int.parse(match.group(2)!),
  );
}

/// [row] 若是媒体服务器入库行，返回它所属的作品；否则 null。纯函数，不读库。
MediaServerLibraryWork? mediaServerWorkOfRow(VideoBookRow row) {
  if (!isMediaServerVideoPath(rootRegistry.tryResolveNullable(row.videoPath))) {
    return null;
  }
  final MediaServerBookSpec? spec = MediaServerBookSpec.tryParse(
    row.streamSpecJson,
  );
  if (spec == null) return null;
  return (serverId: spec.serverId, workId: spec.workId ?? spec.itemId);
}
