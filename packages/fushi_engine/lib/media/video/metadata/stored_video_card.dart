/// 库里现存的一张作品卡片，以及「库里的某一集在新卡片里是哪一集」的唯一判据。
///
/// 季集号不是身份：同一部剧，TMDB 一季可以拆成 MAL / AniDB 几个条目，卡片按哪套编号取决于那一轮
/// 展没展开、补充资料取没取到。旧绑定要换到新卡片上，先认分集自己的 id，再认那一季的条目 id，
/// 都说不上话才看号码。
library;

import 'package:fushi_core/fushi_core.dart'
    show isGenericVideoEpisodeTitle, kMediaServerEpisodeIdProvider;
import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart'
    show TmdbSeasonSlice;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/scraper/work_names.dart';

/// 库里的一个正片季：资料源那边的条目 id、集数（0 = 不知道）。
typedef StoredSeasonEntry = ({String? id, int episodes});

/// 库里记着是条目 [entryId] 的季。[entryIds] = 正片季 → 那一季的条目 id。
Set<int> videoEntrySeasonsOf(Map<int, String?> entryIds, String entryId) =>
    <int>{
      for (final MapEntry<int, String?> entry in entryIds.entries)
        if (entry.value == entryId) entry.key,
    };

/// 作品的条目 [entryId] 是卡片上的第几季。[entryIds] = 正片季 → 那一季的条目 id，没记的为 null；
/// [names] 是作品的正名。一季一个条目的资料源（MAL / AniDB / AniList / Bangumi），卡片的季号跟着
/// 文件编、多季展开时续作也排进来，条目自己不一定是第 1 季。依次看：
///
/// 1. 季行记着它的 id。两季记着同一个 id 时取作品名带着的那一季（`Show 2`），名字没说的取最早的。
///    卡片只有这一季、又不是第 1 季时，季号是照文件名编的（条目 `Show`，库里只有 `Show S02E01`），id
///    是跟着写上去的：作品名没带着它、也没有文件作证（[holding]），就说不出；
/// 2. 没有哪一季记着它（旧版本刮的、补充资料给的季行没有 id）：绑着作品自己的文件的那一季
///    （[holding]），没有就是作品名带着的那一季。记着别的条目的季不算；卡片上只有一季也不说明什么，
///    条目 `Show` 的库里可能只放了第 2 季的文件。
///
/// null = 说不出。`videoScrapeEntrySeason` 是给新卡片定季号；这里读的是卡片定下来以后的结果，
/// 刮削核对上一轮、下载认发布编号都问它。
int? videoEntrySeasonOf(
  Map<int, String?> entryIds,
  String entryId,
  WorkNames names, {
  Set<int> holding = const <int>{},
}) {
  final List<int> own = videoEntrySeasonsOf(entryIds, entryId).toList()..sort();
  if (own.isNotEmpty) {
    final int first = own.first;
    if (entryIds.length == 1 &&
        first != 1 &&
        !holding.contains(first) &&
        !names.carries(first)) {
      return null;
    }
    return own.length == 1
        ? own.single
        : own.where(names.carries).firstOrNull ?? own.first;
  }
  final List<int> unnamed = <int>[
    for (final MapEntry<int, String?> entry in entryIds.entries)
      if (entry.value == null) entry.key,
  ]..sort();
  final List<int> held = unnamed.where(holding.contains).toList();
  return held.length == 1
      ? held.single
      : unnamed.where(names.carries).firstOrNull;
}

/// [StoredVideoCard.locate] 的结果：[key] = 认得出来的新位置。[conflict] = 认不出来，而新卡片上
/// 同号的那一季是别的内容，不能照号码沿用。
typedef StoredSlotLocation = ({(int, int)? key, bool conflict});

class StoredVideoCard {
  const StoredVideoCard({
    this.entryProvider,
    this.entries = const <int, StoredSeasonEntry>{},
    this.episodeIds = const <(int, int), Set<(String, String)>>{},
    this.titles = const <(int, int), String>{},
  });

  /// [entries] 的条目 id 是哪个资料源的；一个条目就是整部剧的资料源（TMDB）为 null。
  final VideoMetadataProviderKind? entryProvider;

  /// 正片季 → 条目。没记 id 的季不是这个资料源给的，季号可能是 TMDB 的编号。
  final Map<int, StoredSeasonEntry> entries;

  /// (季, 集) → 那一集在各资料源的 (类型, id)。
  final Map<(int, int), Set<(String, String)>> episodeIds;

  /// 库里的每一集 (季, 集) → 集名；没有集名的是空串。
  final Map<(int, int), String> titles;

  /// 库里记着是条目 [entryId] 的季。
  Set<int> seasonsOf(String entryId) => videoEntrySeasonsOf(<int, String?>{
    for (final MapEntry<int, StoredSeasonEntry> entry in entries.entries)
      entry.key: entry.value.id,
  }, entryId);

  /// [work] 里还列着库里 [slot] 那一集，不管它的卡片编号是什么。
  bool isListedIn((int, int) slot, VideoMetadataWork? work) {
    final Set<(String, String)> ids =
        episodeIds[slot] ?? const <(String, String)>{};
    return work != null &&
        ids.isNotEmpty &&
        work.seasons.any(
          (VideoMetadataSeason season) => season.episodes.any(
            (VideoMetadataEpisode episode) => episode.ids.any(
              (VideoMetadataId id) => ids.contains((id.type, id.value)),
            ),
          ),
        );
  }

  /// 库里的 [slot] 在新卡片 [card] 里是哪一集。[slices] = 卡片季在 TMDB 里的位置。
  StoredSlotLocation locate(
    (int, int) slot,
    VideoMetadataWork card, {
    Map<int, TmdbSeasonSlice> slices = const <int, TmdbSeasonSlice>{},
  }) {
    final (int season, int episode) = slot;
    final Set<(String, String)> ids =
        episodeIds[slot] ?? const <(String, String)>{};
    final Set<(int, int)> keys = <(int, int)>{};
    final Map<(String, String), Set<(int, int)>> matches =
        <(String, String), Set<(int, int)>>{};
    for (final VideoMetadataSeason value in card.seasons) {
      for (final VideoMetadataEpisode row in value.episodes) {
        final (int, int) key = (value.seasonNumber, row.episodeNumber);
        keys.add(key);
        for (final VideoMetadataId id in row.ids) {
          if (ids.contains((id.type, id.value))) {
            (matches[(id.type, id.value)] ??= <(int, int)>{}).add(key);
          }
        }
      }
    }
    // 一个 id 出现在几集上说明不了是哪一集。
    final Set<(int, int)> found = <(int, int)>{
      for (final Set<(int, int)> at in matches.values)
        if (at.length == 1) at.single,
    };
    if (found.length == 1) return (key: found.single, conflict: false);

    final String? entry = entries[season]?.id;
    if (entry != null) {
      final List<(int, int)> moved = <(int, int)>[
        for (final VideoMetadataSeason value in card.seasons)
          if (value.seasonNumber > 0 &&
              _entriesOf(value).contains(entry) &&
              keys.contains((value.seasonNumber, episode)))
            (value.seasonNumber, episode),
      ];
      if (moved.length == 1) return (key: moved.single, conflict: false);
    }
    if (!card.seasons.any(
      (VideoMetadataSeason value) => value.seasonNumber == season,
    )) {
      return (key: null, conflict: false);
    }
    if (entry != null) {
      final Set<String> now = <String>{
        for (final VideoMetadataSeason value in card.seasons)
          if (value.seasonNumber == season) ..._entriesOf(value),
      };
      return (key: null, conflict: now.isNotEmpty && !now.contains(entry));
    }
    // 只有 TMDB 说过这一集：季号多半就是 TMDB 的编号，新卡片的同号季却是 TMDB 的另一段。那张卡片
    // 也可能展开过、用的是卡片编号，库里没记；TMDB 取到时上面按 id 就认出来了，取不到就不猜。
    final TmdbSeasonSlice? slice = slices[season];
    return (
      key: null,
      conflict:
          season > 0 &&
          ids.isNotEmpty &&
          ids.every(((String, String) id) => id.$1 == _tmdbType) &&
          slice != null &&
          slice != (tmdbSeason: season, offset: 0),
    );
  }

  /// 同 [locate]，但没有把握就不照号码认。[locate] 认不出来时，协调器还有补充资料、各季在 TMDB
  /// 里的位置和「这一轮取没取全」可以接着判；直接落一张现成卡片的（NFO、媒体服务器、互联）只有
  /// 这张卡片本身。所以号码只在有凭据时算数：id 对得上、集名相同，或两边都没有说得上内容的 id 而且
  /// 那个集名没有挪到别处。库里没有 [slot] 那一集时没有内容可比，号码就是全部。
  ///
  /// 集名在两张卡片上都只有这一个、又不只是号码时，比 id 和条目不同更可信：资料源会给同一集换 id。
  ///
  /// [conflict] = 卡片上同号的那一集说不清是不是它；两个都没有 = 卡片上没有那一集。
  StoredSlotLocation recognize((int, int) slot, VideoMetadataWork card) {
    final StoredSlotLocation at = locate(slot, card);
    if (at.key != null) return at;
    final Map<(int, int), VideoMetadataEpisode> listed =
        <(int, int), VideoMetadataEpisode>{
          for (final VideoMetadataSeason season in card.seasons)
            for (final VideoMetadataEpisode episode in season.episodes)
              (season.seasonNumber, episode.episodeNumber): episode,
        };
    final VideoMetadataEpisode? episode = listed[slot];
    if (episode == null) return at;
    final String? title = titles[slot]?.trim();
    if (title == null) return at.conflict ? at : (key: slot, conflict: false);
    bool only(Iterable<String> names) =>
        names.where((String name) => name.trim() == title).length == 1;
    if (title == episode.title.trim() &&
        _namesEpisode(title) &&
        only(titles.values) &&
        only(<String>[
          for (final VideoMetadataEpisode other in listed.values) other.title,
        ])) {
      return (key: slot, conflict: false);
    }
    if (at.conflict) return at;
    final Set<(String, String)> ids = _contentIds(slot);
    final bool same;
    if (isOtherEpisode(slot, episode)) {
      same = false;
    } else if (episode.ids.any(
          (VideoMetadataId id) => ids.contains((id.type, id.value)),
        ) ||
        (title.isNotEmpty && title == episode.title.trim())) {
      same = true;
    } else {
      same =
          ids.isEmpty &&
          !episode.ids.any(_isContentId) &&
          (title.isEmpty ||
              !listed.values.any(
                (VideoMetadataEpisode other) => other.title.trim() == title,
              ));
    }
    return (key: same ? slot : null, conflict: !same);
  }

  /// 库里的每一集在 [card] 里是哪一集，只列按内容（id 或独一份的集名）认得出来的。
  Map<(int, int), (int, int)> placesIn(VideoMetadataWork card) {
    final Map<(String, String), Set<(int, int)>> byId =
        <(String, String), Set<(int, int)>>{};
    final Map<String, Set<(int, int)>> byTitle = <String, Set<(int, int)>>{};
    for (final VideoMetadataSeason season in card.seasons) {
      for (final VideoMetadataEpisode episode in season.episodes) {
        final (int, int) key = (season.seasonNumber, episode.episodeNumber);
        for (final VideoMetadataId id in episode.ids) {
          (byId[(id.type, id.value)] ??= <(int, int)>{}).add(key);
        }
        (byTitle[episode.title.trim()] ??= <(int, int)>{}).add(key);
      }
    }
    final Map<String, int> named = <String, int>{};
    for (final String title in titles.values) {
      named.update(title.trim(), (int n) => n + 1, ifAbsent: () => 1);
    }
    final Map<(int, int), (int, int)> places = <(int, int), (int, int)>{};
    titles.forEach(((int, int) slot, String value) {
      final Set<(int, int)> found = <(int, int)>{
        for (final (String, String) id
            in episodeIds[slot] ?? const <(String, String)>{})
          if (byId[id] case final Set<(int, int)> at when at.length == 1)
            at.single,
      };
      final String title = value.trim();
      if (found.length == 1) {
        places[slot] = found.single;
      } else if (found.isEmpty && _namesEpisode(title) && named[title] == 1) {
        if (byTitle[title] case final Set<(int, int)> at when at.length == 1) {
          places[slot] = at.single;
        }
      }
    });
    return places;
  }

  static bool _namesEpisode(String title) =>
      title.isNotEmpty && !isGenericVideoEpisodeTitle(title);

  /// [id] 说的是内容，不是媒体服务器上的条目：只有这种 id 不同才说明不是同一集。
  static bool _isContentId(VideoMetadataId id) =>
      id.type != kMediaServerEpisodeIdProvider;

  Set<(String, String)> _contentIds((int, int) slot) => <(String, String)>{
    for (final (String, String) id
        in episodeIds[slot] ?? const <(String, String)>{})
      if (id.$1 != kMediaServerEpisodeIdProvider) id,
  };

  /// 新资料里排在 [slot] 的 [episode] 与库里那一行不是同一集：同一个资料源给的 id 不同。
  bool isOtherEpisode((int, int) slot, VideoMetadataEpisode episode) {
    final Set<(String, String)> stored = _contentIds(slot);
    final Set<String> types = <String>{
      for (final (String type, _) in stored) type,
    };
    final List<VideoMetadataId> comparable = <VideoMetadataId>[
      for (final VideoMetadataId id in episode.ids)
        if (types.contains(id.type)) id,
    ];
    return comparable.isNotEmpty &&
        !comparable.any(
          (VideoMetadataId id) => stored.contains((id.type, id.value)),
        );
  }

  static final String _tmdbType = VideoMetadataProviderKind.tmdb.name;

  Iterable<String> _entriesOf(VideoMetadataSeason season) => <String>[
    for (final VideoMetadataId id in season.ids)
      if (id.type == entryProvider?.name) id.value,
  ];
}
