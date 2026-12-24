import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/collection_season_groups.dart';

/// 合集分栏的**唯一读取入口**：给一批成员的文件名派生键，批量读手动分栏与手动
/// 季集指定，合成生效分栏（优先级见 [resolveCollectionSection]，拍板台 iR6ccUys9H）。
///
/// 合集详情页季 tab、播放器剧集面板、「为合集获取字幕」分季、tracking 多季判定都
/// 走这里——同一个文件在哪一栏，各处口径一致。两次批量查询，不逐成员往返。
///
/// [derivedKeyByUid]：`book_uid → 文件名派生键`（调用方按各自口径派生：详情页 /
/// tracking 用 `videoPath`，字幕面板路径解不出再退标题）。远端成员（本机没有
/// `video_books` 行）不要放进来，它们只有派生键。
Future<Map<String, CollectionSectionResolution>> loadCollectionSections(
  FushiDatabase db,
  Map<String, String> derivedKeyByUid,
) async {
  if (derivedKeyByUid.isEmpty) {
    return const <String, CollectionSectionResolution>{};
  }
  final _SectionOverrides overrides = await _loadSectionOverrides(
    db,
    derivedKeyByUid.keys,
  );
  return <String, CollectionSectionResolution>{
    for (final MapEntry<String, String> entry in derivedKeyByUid.entries)
      entry.key: _resolveSection(overrides, entry.key, entry.value),
  };
}

/// [loadCollectionSections] 的只要键版本：`book_uid → 生效分栏键`，派生键按
/// `videoPath` 整批派生（[collectionGroupKeysForPaths]：切了集的原盘上分集进第 1 季、
/// 整条标题进 PV·特典）。
Future<Map<String, String>> loadCollectionGroupKeysForVideos(
  FushiDatabase db,
  Iterable<VideoBookRow> videos,
) async => <String, String>{
  for (final MapEntry<String, CollectionSectionResolution> entry
      in (await loadCollectionSections(db, _derivedKeysOf(videos))).entries)
    entry.key: entry.value.groupKey,
};

/// 多个合集各自的生效分栏键（与各自成员同序同长），手动分栏 / 季集指定只查一次。
/// 派生键仍按**每个合集自己的成员**整批派生，与逐个调
/// [loadCollectionGroupKeysForVideos] 的结果相同。
Future<Map<int, List<String>>> loadCollectionGroupKeysByCollection(
  FushiDatabase db,
  Map<int, List<VideoBookRow>> videosByCollection,
) async {
  final Set<String> uids = <String>{
    for (final List<VideoBookRow> videos in videosByCollection.values)
      for (final VideoBookRow video in videos) video.bookUid,
  };
  if (uids.isEmpty) {
    return <int, List<String>>{
      for (final int id in videosByCollection.keys) id: const <String>[],
    };
  }
  final _SectionOverrides overrides = await _loadSectionOverrides(db, uids);
  return <int, List<String>>{
    for (final MapEntry<int, List<VideoBookRow>> entry
        in videosByCollection.entries)
      entry.key: <String>[
        for (final MapEntry<String, String> derived in _derivedKeysOf(
          entry.value,
        ).entries)
          _resolveSection(overrides, derived.key, derived.value).groupKey,
      ],
  };
}

/// `book_uid → 文件名派生键`，与 [videos] 同序。
Map<String, String> _derivedKeysOf(Iterable<VideoBookRow> videos) {
  final List<VideoBookRow> rows = videos.toList(growable: false);
  final List<String> derived = collectionGroupKeysForPaths(<String>[
    for (final VideoBookRow video in rows)
      rootRegistry.localPathOrEmpty(video.videoPath),
  ]);
  return <String, String>{
    for (int i = 0; i < rows.length; i++) rows[i].bookUid: derived[i],
  };
}

/// 一批视频的手动分栏与手动季集指定。
typedef _SectionOverrides = ({
  Map<String, String> manual,
  Map<String, VideoEpisodeBindingOverrideRow> pins,
});

Future<_SectionOverrides> _loadSectionOverrides(
  FushiDatabase db,
  Iterable<String> uids,
) async => (
  manual: await db.getVideoCollectionSectionOverrides(uids),
  pins: await db.getVideoEpisodeBindingOverrides(uids),
);

CollectionSectionResolution _resolveSection(
  _SectionOverrides overrides,
  String uid,
  String derivedKey,
) => resolveCollectionSection(
  derivedKey: derivedKey,
  manualKey: overrides.manual[uid],
  pinnedSeason: overrides.pins[uid]?.seasonNumber,
);
