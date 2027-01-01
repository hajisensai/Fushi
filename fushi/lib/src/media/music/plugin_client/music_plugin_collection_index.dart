/// 在线歌单 / 专辑已加载曲目上的派生数据：歌单里找歌、常听的歌手。
///
/// 插件的 `playlist` / `album` 一次回整份曲目，不分页；但插件可能只回得出一部分（平台
/// 限额、下架曲目），缓存与新结果也会先后换上。所以一份曲目一个对象、换了曲目就重建，
/// 所有口径都是「已加载的」，[partial] 时界面要说明。
library;

import 'dart:math' as math;

import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/media/media_search_text.dart';

/// 「常听的歌手」里的一位。
class MusicPluginTopArtist {
  const MusicPluginTopArtist({
    required this.artist,
    required this.count,
    this.coverUrl,
  });

  final MusicPluginArtistRef artist;

  /// 这张歌单里有几首是这位参与的（合唱的每位都算一首）。
  final int count;

  /// 曲目数据里没有歌手头像，用这位的第一张歌曲封面；都没有为 null。
  final String? coverUrl;
}

class MusicPluginCollectionIndex {
  MusicPluginCollectionIndex(this.tracks, {int? declaredCount})
    : total = math.max(declaredCount ?? 0, tracks.length);

  /// 少于这么多首的歌手不算「常听」：全是一首的歌单排不出先后。
  static const int minTopArtistTracks = 2;
  static const int maxTopArtists = 4;

  final List<MusicPluginTrack> tracks;

  /// 平台说的总数；没说或比实际回来的还少时就是实际回来的数。
  final int total;

  bool get partial => tracks.length < total;

  /// 每首可搜的文字（曲名、歌手、专辑各自归一化后分行拼起来，不会跨字段误命中）。
  late final List<String> _searchTexts = <String>[
    for (final MusicPluginTrack t in tracks)
      <String>[
        t.title,
        for (final MusicPluginArtistRef a in t.artists) a.name,
        ?t.albumTitle,
      ].map(normalizeMediaSearchText).join('\n'),
  ];

  /// 命中 [query] 的曲目下标，按原次序。空格隔开的几段要都命中（可以分别落在曲名、
  /// 歌手、专辑里）；空查询 = 全部。
  List<int> find(String query) {
    final List<String> needles = <String>[
      for (final String part in query.split(RegExp(r'\s+')))
        if (normalizeMediaSearchText(part) case final String n
            when n.isNotEmpty)
          n,
    ];
    return <int>[
      for (int i = 0; i < tracks.length; i++)
        if (needles.every(_searchTexts[i].contains)) i,
    ];
  }

  /// 按曲目数从多到少，一样多按先出现的。同名不同 id 是两位；只有名字、没有 id 的并进
  /// 唯一同名的那位。
  late final List<MusicPluginTopArtist> topArtists = _countArtists();

  List<MusicPluginTopArtist> _countArtists() {
    final Map<String, Set<String>> idsByName = <String, Set<String>>{};
    for (final MusicPluginTrack t in tracks) {
      for (final MusicPluginArtistRef a in t.artists) {
        if (a.id case final String id) {
          (idsByName[a.name] ??= <String>{}).add(id);
        }
      }
    }
    final Map<(String?, String), _ArtistTally> tallies =
        <(String?, String), _ArtistTally>{};
    for (final MusicPluginTrack t in tracks) {
      final Set<(String?, String)> seen = <(String?, String)>{};
      for (final MusicPluginArtistRef a in t.artists) {
        final Set<String>? ids = idsByName[a.name];
        final String? id =
            a.id ?? (ids != null && ids.length == 1 ? ids.single : null);
        if (!seen.add((id, a.name))) continue;
        final _ArtistTally tally = tallies[(id, a.name)] ??= _ArtistTally();
        tally.count++;
        tally.coverUrl ??= t.coverUrl;
      }
    }
    final List<MapEntry<(String?, String), _ArtistTally>> ranked =
        <MapEntry<(String?, String), _ArtistTally>>[
          for (final MapEntry<(String?, String), _ArtistTally> e
              in tallies.entries)
            if (e.value.count >= minTopArtistTracks) e,
        ];
    // List.sort 不稳定：次序相同的按出现先后补一个键。
    final Map<(String?, String), int> order = <(String?, String), int>{
      for (final (int i, MapEntry<(String?, String), _ArtistTally> e)
          in ranked.indexed)
        e.key: i,
    };
    ranked.sort((
      MapEntry<(String?, String), _ArtistTally> a,
      MapEntry<(String?, String), _ArtistTally> b,
    ) {
      final int byCount = b.value.count.compareTo(a.value.count);
      return byCount != 0 ? byCount : order[a.key]!.compareTo(order[b.key]!);
    });
    return <MusicPluginTopArtist>[
      for (final MapEntry<(String?, String), _ArtistTally> e in ranked.take(
        maxTopArtists,
      ))
        MusicPluginTopArtist(
          artist: MusicPluginArtistRef(id: e.key.$1, name: e.key.$2),
          count: e.value.count,
          coverUrl: e.value.coverUrl,
        ),
    ];
  }
}

class _ArtistTally {
  int count = 0;
  String? coverUrl;
}
