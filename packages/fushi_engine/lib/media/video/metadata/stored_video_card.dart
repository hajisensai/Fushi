/// 库里现存的一张作品卡片，以及「库里的某一集在新卡片里是哪一集」的唯一判据。
///
/// 季集号不是身份：同一部剧，TMDB 一季可以拆成 MAL / AniDB 几个条目，卡片按哪套编号取决于那一轮
/// 展没展开、补充资料取没取到。旧绑定要换到新卡片上，先认分集自己的 id，再认那一季的条目 id，
/// 都说不上话才看号码。
library;

import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart'
    show TmdbSeasonSlice;
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';

/// 库里的一个正片季：资料源那边的条目 id、集数（0 = 不知道）。
typedef StoredSeasonEntry = ({String? id, int episodes});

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
  Set<int> seasonsOf(String entryId) => <int>{
    for (final MapEntry<int, StoredSeasonEntry> entry in entries.entries)
      if (entry.value.id == entryId) entry.key,
  };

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
  /// 这张卡片本身。所以号码只在有凭据时算数：id 对得上、集名相同，或两边都没记过 id 而且那个集名
  /// 没有挪到别处。库里没有 [slot] 那一集时没有内容可比，号码就是全部。
  ///
  /// [conflict] = 卡片上同号的那一集说不清是不是它；两个都没有 = 卡片上没有那一集。
  StoredSlotLocation recognize((int, int) slot, VideoMetadataWork card) {
    final StoredSlotLocation at = locate(slot, card);
    if (at.key != null || at.conflict) return at;
    final Map<(int, int), VideoMetadataEpisode> listed =
        <(int, int), VideoMetadataEpisode>{
          for (final VideoMetadataSeason season in card.seasons)
            for (final VideoMetadataEpisode episode in season.episodes)
              (season.seasonNumber, episode.episodeNumber): episode,
        };
    final VideoMetadataEpisode? episode = listed[slot];
    if (episode == null) return (key: null, conflict: false);
    final String? title = titles[slot]?.trim();
    if (title == null) return (key: slot, conflict: false);
    final Set<(String, String)> ids =
        episodeIds[slot] ?? const <(String, String)>{};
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
          episode.ids.isEmpty &&
          (title.isEmpty ||
              !listed.values.any(
                (VideoMetadataEpisode other) => other.title.trim() == title,
              ));
    }
    return (key: same ? slot : null, conflict: !same);
  }

  /// 新资料里排在 [slot] 的 [episode] 与库里那一行不是同一集：同一个资料源给的 id 不同。
  bool isOtherEpisode((int, int) slot, VideoMetadataEpisode episode) {
    final Set<(String, String)> stored =
        episodeIds[slot] ?? const <(String, String)>{};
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
