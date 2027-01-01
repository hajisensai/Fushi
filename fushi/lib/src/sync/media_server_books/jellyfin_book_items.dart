/// Jellyfin 书籍库条目的读法：发现源（浏览 / 下载）、书类进度同步、有声书在线播放共用。
library;

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_engine/media/music/server/jellyfin_music_parse.dart'
    show jellyfinItemsOf, jellyfinTicksToMs;

import 'package:fushi/src/sync/jellyfin_video_client.dart';

/// 一页条目的原始 JSON。
class JellyfinBookItemsPage {
  const JellyfinBookItemsPage(this.items, {required this.hasMore});

  final List<Map<String, Object?>> items;
  final bool hasMore;
}

/// 一台服务器、一个用户眼里的书籍库条目。[api] 归调用方。
class JellyfinBookItems {
  const JellyfinBookItems(this.api, this.userId);

  final JellyfinApi api;
  final String userId;

  Future<Map<String, Object?>> item(String itemId) async {
    final Object? json = await api.getDecodedJson(
      '/Users/$userId/Items/${Uri.encodeComponent(itemId)}',
      const <String, String>{'Fields': 'Path,CanDownload,MediaSources'},
    );
    return json is Map<String, Object?>
        ? json
        : throw const FormatException('not a Jellyfin item');
  }

  Future<JellyfinBookItemsPage> page({
    required String parentId,
    required int startIndex,
    required int limit,
    String? includeItemType,
    String? searchTerm,
    bool? recursive,
  }) async {
    final Object? json = await api
        .getDecodedJson('/Users/$userId/Items', <String, String>{
          'ParentId': parentId,
          if (recursive ?? searchTerm != null) 'Recursive': 'true',
          if (includeItemType != null) 'IncludeItemTypes': includeItemType,
          if (searchTerm != null) 'SearchTerm': searchTerm,
          'StartIndex': '$startIndex',
          'Limit': '$limit',
          'Fields': 'Path,CanDownload,ProductionYear',
          'SortBy': 'SortName',
          'SortOrder': 'Ascending',
        });
    final List<Map<String, Object?>> items = jellyfinItemsOf(json);
    final Object? total = json is Map<String, Object?>
        ? json['TotalRecordCount']
        : null;
    return JellyfinBookItemsPage(
      items,
      hasMore: total is int && total > startIndex + items.length,
    );
  }

  /// 文件夹直属的全部音频：「整个文件夹当一本」的各个文件。
  Future<List<Map<String, Object?>>> folderAudio(String folderId) async {
    final List<Map<String, Object?>> tracks = <Map<String, Object?>>[];
    bool hasMore = true;
    while (hasMore) {
      final JellyfinBookItemsPage next = await page(
        parentId: folderId,
        includeItemType: 'AudioBook',
        recursive: false,
        startIndex: tracks.length,
        limit: 200,
      );
      tracks.addAll(next.items);
      hasMore = next.hasMore && next.items.isNotEmpty;
    }
    return tracks;
  }

  /// 有声书条目的音轨表（`ino` = 服务器条目 id）：单个音频一条；文件夹则是里面的每个音频，
  /// 顺序与下载入库时同一份规则（[orderAudiobookFiles]），第 i 条就是本机第 i 个文件。
  ///
  /// 服务器没给出其中某个的时长（还没扫描完）时返回空表：缺一条，后面全部错位。
  Future<List<RemoteAudioTrack>> audioTracks(String itemId) async {
    final Map<String, Object?> root = await item(itemId);
    final List<Map<String, Object?>> items = root['IsFolder'] == true
        ? await folderAudio(itemId)
        : <Map<String, Object?>>[root];
    final Map<String, Map<String, Object?>> byName =
        <String, Map<String, Object?>>{
          for (final Map<String, Object?> track in items)
            jellyfinBookFileName(track): track,
        };
    if (byName.length != items.length) return const <RemoteAudioTrack>[];
    final List<RemoteAudioTrack> tracks = <RemoteAudioTrack>[];
    int start = 0;
    for (final String name in orderAudiobookFiles(byName.keys)) {
      final Map<String, Object?> track = byName[name]!;
      final String? id = jellyfinText(track['Id']);
      final int duration = jellyfinTicksToMs(track['RunTimeTicks']) ?? 0;
      if (id == null || duration <= 0) return const <RemoteAudioTrack>[];
      tracks.add(
        RemoteAudioTrack(
          ino: id,
          startOffsetMs: start,
          durationMs: duration,
          filename: name,
          sizeBytes: jellyfinFileSize(track),
        ),
      );
      start += duration;
    }
    return tracks;
  }
}

/// 条目在服务器上的文件名。
String jellyfinBookFileName(Map<String, Object?> item) {
  if (jellyfinText(item['Path']) case final String path) {
    return jellyfinPathSegments(path).last;
  }
  // 兼容层不给路径时：有声书还有容器格式可用。
  final String title =
      jellyfinText(item['Name']) ?? jellyfinText(item['Id']) ?? '';
  final String? container = jellyfinText(item['Container'])?.split(',').first;
  return container == null ? title : '$title.$container';
}

/// 服务器可能是 Windows：路径两种分隔符都要认。
List<String> jellyfinPathSegments(String path) =>
    path.split(RegExp(r'[\\/]')).where((String s) => s.isNotEmpty).toList();

/// 原文件大小；没给（列表查询不带 `MediaSources`）为 null。
int? jellyfinFileSize(Map<String, Object?> item) {
  if (item['MediaSources'] case <Object?>[
    final Map<String, Object?> source,
    ...,
  ]) {
    final Object? size = source['Size'];
    if (size is int && size > 0) return size;
  }
  return null;
}

String? jellyfinText(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;
