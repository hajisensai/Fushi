import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/collection_season_groups.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';

/// 合集分栏的**唯一读取入口**：给一批成员的文件名派生键，批量读手动分栏与手动
/// 季集指定、目录指定的季号，合成生效分栏（优先级见 [resolveCollectionSection]，拍板台 iR6ccUys9H）。
///
/// 合集详情页季 tab、播放器剧集面板、「为合集获取字幕」分季、tracking 多季判定都
/// 走这里——同一个文件在哪一栏，各处口径一致。按表批量查询，不逐成员往返。
///
/// 目录上的季号只是线索（[LocalEpisodeKey.hint]）的文件，派生键是没核对过的猜测：刮削
/// 已经把它绑到某一季的，派生键改用那一季，分栏与分集绑定不各说各话。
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
    derivedKeyByUid.entries,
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
  final Map<int, Map<String, String>> derivedByCollection =
      <int, Map<String, String>>{
        for (final MapEntry<int, List<VideoBookRow>> entry
            in videosByCollection.entries)
          entry.key: _derivedKeysOf(entry.value),
      };
  final List<MapEntry<String, String>> derivedKeys = <MapEntry<String, String>>[
    for (final Map<String, String> derived in derivedByCollection.values)
      ...derived.entries,
  ];
  if (derivedKeys.isEmpty) {
    return <int, List<String>>{
      for (final int id in videosByCollection.keys) id: const <String>[],
    };
  }
  final _SectionOverrides overrides = await _loadSectionOverrides(
    db,
    derivedKeys,
  );
  return <int, List<String>>{
    for (final MapEntry<int, Map<String, String>> entry
        in derivedByCollection.entries)
      entry.key: <String>[
        for (final MapEntry<String, String> derived in entry.value.entries)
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

/// 一批视频的手动分栏、手动季集指定、目录指定的季号，以及季号要以刮削结果为准的文件的季号。
typedef _SectionOverrides = ({
  Map<String, String> manual,
  Map<String, (int season, int episode)> pins,
  Map<String, int> directorySeasons,
  Map<String, int> scrapedSeasons,
});

Future<_SectionOverrides> _loadSectionOverrides(
  FushiDatabase db,
  Iterable<MapEntry<String, String>> derivedKeys,
) async {
  final Set<String> uids = <String>{
    for (final MapEntry<String, String> derived in derivedKeys) derived.key,
  };
  return (
    manual: await db.getVideoCollectionSectionOverrides(uids),
    pins: await db.getPinnedVideoEpisodes(uids),
    directorySeasons: await _directorySeasonsOf(db, derivedKeys),
    scrapedSeasons: await _scrapedSeasonsOfHinted(db, derivedKeys),
  );
}

/// 所在目录指定过季号的正片文件 → 那一季。没有集号的（PV、特典）不归哪一季管；原盘分集的集号
/// 是盘内顺序，由派生键（[collectionGroupKeysForPaths]）说它是不是一集。
Future<Map<String, int>> _directorySeasonsOf(
  FushiDatabase db,
  Iterable<MapEntry<String, String>> derivedKeys,
) async {
  final AssignedDirectorySeasons assigned = await AssignedDirectorySeasons.load(
    db,
  );
  if (assigned.isEmpty) return const <String, int>{};
  final Map<String, String> derivedKeyOf = <String, String>{
    for (final MapEntry<String, String> derived in derivedKeys)
      derived.key: derived.value,
  };
  final Map<String, int> result = <String, int>{};
  for (final VideoBookRow row in await db.getVideoBooksByBookUids(
    derivedKeyOf.keys,
  )) {
    final int? season = assigned.seasonOf(row.videoPath);
    if (season == null) continue;
    final String path = rootRegistry.localPathOrEmpty(row.videoPath);
    if (seasonNumberOfGroupKey(derivedKeyOf[row.bookUid]!) != null ||
        (!isAudioOnlyMediaPath(path) &&
            localEpisodeOfPath(path, directorySeason: season) != null)) {
      result[row.bookUid] = season;
    }
  }
  return result;
}

/// 派生键与刮削结果不是同一季、而路径上的季号又只是线索的文件 → 刮削结果的季号。
///
/// 季号明写在文件名上、或目录就是以作品命名的，照派生键（刮削按另一套编号绑定时，分栏仍跟
/// 用户的文件走）。只绑着特典的不改（[FushiDatabase.getScrapedVideoSeasons] 不收它们）：那是
/// 特典匹配，不是对这个季号的结论。
Future<Map<String, int>> _scrapedSeasonsOfHinted(
  FushiDatabase db,
  Iterable<MapEntry<String, String>> derivedKeys,
) async {
  final Map<String, int> scraped = await db.getScrapedVideoSeasons(<String>{
    for (final MapEntry<String, String> derived in derivedKeys)
      if (seasonNumberOfGroupKey(derived.value) != null) derived.key,
  });
  final Set<String> differing = <String>{
    for (final MapEntry<String, String> derived in derivedKeys)
      if (scraped[derived.key] case final int season
          when season != seasonNumberOfGroupKey(derived.value))
        derived.key,
  };
  if (differing.isEmpty) return const <String, int>{};
  return <String, int>{
    for (final VideoBookRow row in await db.getVideoBooksByBookUids(differing))
      // 目录指定过的不看刮削结果，由 [_resolveSection] 先取走。
      if (seasonFollowsScrape(
        rootRegistry.localPathOrEmpty(row.videoPath),
        directorySeason: null,
      ))
        row.bookUid: scraped[row.bookUid]!,
  };
}

/// 这个文件路径上的季号只是线索（写在对不上名字的目录上，或只是作品名末尾的裸数字）：有刮削
/// 结果时以刮削结果为准。用户给目录指定过季号（[directorySeason]）的不是。
bool seasonFollowsScrape(String path, {required int? directorySeason}) =>
    localEpisodeOfPath(path, directorySeason: directorySeason)?.hint != null;

/// 本机文件属于第几季，没写按第 1 季。[scrapedSeason] 是刮削绑到的季号
/// （[FushiDatabase.getScrapedVideoSeasons]），没刮过为 null。与分栏派生键同一判据，不含手动
/// 分栏。[directorySeason] 是用户给所在目录指定的季号，没有为 null。
int localVideoSeason(
  String path, {
  required int? scrapedSeason,
  required int? directorySeason,
}) =>
    scrapedSeason != null &&
        seasonFollowsScrape(path, directorySeason: directorySeason)
    ? scrapedSeason
    : parseVideoPath(path, directorySeason: directorySeason).season ?? 1;

CollectionSectionResolution _resolveSection(
  _SectionOverrides overrides,
  String uid,
  String derivedKey,
) => resolveCollectionSection(
  derivedKey: switch (overrides.scrapedSeasons[uid]) {
    final int season when seasonNumberOfGroupKey(derivedKey) != null =>
      's$season',
    _ => derivedKey,
  },
  manualKey: overrides.manual[uid],
  pinnedSeason: overrides.pins[uid]?.$1,
  directorySeason: overrides.directorySeasons[uid],
);
