/// `VideoMediaReference` 的 JSON 编解码——v94 `identity_json` 列的唯一 wire
/// 形状（BUG-2003）。
///
/// 编解码放在一起：入队/建订阅写它，管线 subtitle/scrape 阶段与订阅轮询读它，
/// 两侧共用同一份字段名，避免各写一次而悄悄漂开。解码对任何损坏/缺字段都退化
/// 成 null（调用方回退旧的「任务列重建」路径），绝不让一条陈旧行把管线炸掉；可选字段
/// 类型不符按缺省处理（逐字段判型，不强转）。
library;

import 'dart:convert';

import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';

String encodeVideoMediaReference(
  VideoMediaReference reference,
) => jsonEncode(<String, Object?>{
  'providerId': reference.providerId,
  'mediaId': reference.mediaId,
  'mediaKind': reference.mediaKind.name,
  'discoveryCategory': reference.discoveryCategory.name,
  'title': reference.title,
  if (reference.originalTitle != null) 'originalTitle': reference.originalTitle,
  if (reference.aliases.isNotEmpty) 'aliases': reference.aliases,
  if (reference.year != null) 'year': reference.year,
  if (reference.season != null) 'season': reference.season,
  if (reference.episode != null) 'episode': reference.episode,
  if (reference.tmdbId != null) 'tmdbId': reference.tmdbId,
  if (reference.imdbId != null) 'imdbId': reference.imdbId,
  if (reference.tvdbId != null) 'tvdbId': reference.tvdbId,
  if (reference.anidbId != null) 'anidbId': reference.anidbId,
  if (reference.anilistId != null) 'anilistId': reference.anilistId,
  if (reference.bangumiId != null) 'bangumiId': reference.bangumiId,
  if (reference.externalIds.isNotEmpty) 'externalIds': reference.externalIds,
});

VideoMediaReference? decodeVideoMediaReference(String? json) {
  if (json == null || json.trim().isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, Object?>) return null;
  final Map<String, Object?> map = decoded;
  String? stringAt(String key) {
    final Object? value = map[key];
    return value is String ? value : null;
  }

  final String? providerId = stringAt('providerId');
  final String? mediaId = stringAt('mediaId');
  final String? title = stringAt('title');
  final VideoMetadataMediaKind? mediaKind = VideoMetadataMediaKind.values
      .asNameMap()[stringAt('mediaKind') ?? ''];
  final VideoDiscoveryCategory? category = VideoDiscoveryCategory.values
      .asNameMap()[stringAt('discoveryCategory') ?? ''];
  if (providerId == null ||
      mediaId == null ||
      title == null ||
      mediaKind == null ||
      category == null) {
    return null;
  }
  int? intAt(String key) {
    final Object? value = map[key];
    return value is int ? value : null;
  }

  return VideoMediaReference(
    providerId: providerId,
    mediaId: mediaId,
    mediaKind: mediaKind,
    discoveryCategory: category,
    title: title,
    originalTitle: stringAt('originalTitle'),
    aliases: <String>[
      if (map['aliases'] case final List<Object?> aliases)
        for (final Object? alias in aliases)
          if (alias is String) alias,
    ],
    year: intAt('year'),
    season: intAt('season'),
    episode: intAt('episode'),
    tmdbId: intAt('tmdbId'),
    imdbId: stringAt('imdbId'),
    tvdbId: intAt('tvdbId'),
    anidbId: intAt('anidbId'),
    anilistId: intAt('anilistId'),
    bangumiId: intAt('bangumiId'),
    externalIds: <String, String>{
      if (map['externalIds'] case final Map<String, Object?> ids)
        for (final MapEntry<String, Object?>(:String key, :Object? value)
            in ids.entries)
          if (value is String) key: value,
    },
  );
}

const String _kOwnerWorkKeysField = 'ownerWorkKeys';

/// 把显式记录的作品归属键编码进 `VideoDownloadJobs.identityJson`（#6293）。
///
/// 手动磁力 / 种子任务与非视频发现导入任务没有 `VideoMediaReference` 时，
/// `decodeVideoMediaReference` 仍安全返回 null；已有 `VideoMediaReference` 的任务
/// 通过 [withDownloadWorkOwnership] 合并同一字段，互不干扰。
String? encodeDownloadWorkOwnership(Iterable<String> ownerWorkKeys) {
  final List<String> normalized = _normalizeOwnerWorkKeys(ownerWorkKeys);
  if (normalized.isEmpty) return null;
  return jsonEncode(<String, Object?>{_kOwnerWorkKeysField: normalized});
}

/// 从 `VideoDownloadJobs.identityJson` 读出显式记录的作品归属键列表。
List<String> decodeDownloadWorkOwnership(String? json) {
  if (json == null || json.trim().isEmpty) return const <String>[];
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return const <String>[];
  }
  if (decoded is! Map<String, Object?>) return const <String>[];
  final Object? raw = decoded[_kOwnerWorkKeysField];
  if (raw is! List<Object?>) return const <String>[];
  return _normalizeOwnerWorkKeys(<String>[
    for (final Object? item in raw)
      if (item is String) item,
  ]);
}

/// 把新的作品归属键合并进已有 `identityJson`（保留原有的 `VideoMediaReference`
/// 字段以及此前记录的归属键）。
String? withDownloadWorkOwnership(
  String? existingJson,
  Iterable<String> ownerWorkKeys,
) {
  final List<String> incoming = _normalizeOwnerWorkKeys(ownerWorkKeys);
  if (incoming.isEmpty) return existingJson;
  Map<String, Object?> map = <String, Object?>{};
  if (existingJson != null && existingJson.trim().isNotEmpty) {
    try {
      final Object? decoded = jsonDecode(existingJson);
      if (decoded is Map<String, Object?>) {
        map = <String, Object?>{...decoded};
      }
    } on FormatException {
      // 损坏的旧 JSON 按空对象覆盖，只保留新写入的归属键。
    }
  }
  final List<String> merged = _normalizeOwnerWorkKeys(<String>[
    ...decodeDownloadWorkOwnership(existingJson),
    ...incoming,
  ]);
  map[_kOwnerWorkKeysField] = merged;
  return jsonEncode(map);
}

List<String> _normalizeOwnerWorkKeys(Iterable<String> keys) {
  final List<String> out = <String>[];
  final Set<String> seen = <String>{};
  for (final String raw in keys) {
    final String key = raw.trim();
    if (key.isEmpty || !seen.add(key)) continue;
    out.add(key);
  }
  return out;
}
