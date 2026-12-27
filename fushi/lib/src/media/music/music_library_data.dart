/// 曲库页一次读出的快照 + 行 → 播放项的换算（纯 Dart，可单测）。
library;

import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerAlbum, MusicServerArtist;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_remote_tracks.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';

/// 曲库快照。
class MusicLibrarySnapshot {
  MusicLibrarySnapshot({
    required this.albums,
    required this.tracks,
    required this.artists,
    required this.playlists,
    List<MusicDiscSourceRow> discs = const <MusicDiscSourceRow>[],
    this.playlistTrackCounts = const <String, int>{},
    this.playlistEntryTrackUids = const <String, List<String>>{},
    this.remoteTracks = const <MusicRemoteEntry>[],
    this.deviceTracks = const <MusicRemoteEntry>[],
    this.deviceAlbums = const <MusicServerAlbumRef>[],
    this.artistDevices = const <String, MusicArtistDevices>{},
    this.deviceOnlyArtists = const <String>{},
    Map<String, List<MusicRemoteEntry>> deviceTracksByArtist =
        const <String, List<MusicRemoteEntry>>{},
  }) : _deviceTracksByArtist = deviceTracksByArtist,
       albumByUid = <String, MusicAlbumRow>{
         for (final MusicAlbumRow a in albums) a.albumUid: a,
       },
       discByUid = <String, MusicDiscSourceRow>{
         for (final MusicDiscSourceRow d in discs) d.discUid: d,
       },
       _trackByUid = <String, MusicTrackRow>{
         for (final MusicTrackRow t in tracks) t.trackUid: t,
       };

  static final MusicLibrarySnapshot empty = MusicLibrarySnapshot(
    albums: const <MusicAlbumRow>[],
    tracks: const <MusicTrackRow>[],
    artists: const <MusicArtistRow>[],
    playlists: const <MusicPlaylistRow>[],
  );

  final List<MusicAlbumRow> albums;
  final List<MusicTrackRow> tracks;
  final List<MusicArtistRow> artists;
  final List<MusicPlaylistRow> playlists;

  /// 各本地歌单的条目数（歌单 uid → 条数；没有条目的歌单不在里面）。
  final Map<String, int> playlistTrackCounts;

  /// 各本地歌单条目的曲目 uid（歌单 uid → 按位置排的 trackUid）。藏专辑时据此重算
  /// [playlistTrackCounts]（上锁专辑的曲目不计数）；空 = 没读（测试快照）。
  final Map<String, List<String>> playlistEntryTrackUids;
  final Map<String, MusicAlbumRow> albumByUid;

  /// 加入了音乐库的远程曲目（YouTube / 在线插件 / 服务器曲目，最近加入的在前；v148 / v149）。
  /// 合规门没过的平台上只剩服务器曲目（[musicRemoteKindAvailable]）。
  final List<MusicRemoteEntry> remoteTracks;

  /// 已配对设备上的曲目（[withDevices] 并进来的，反馈 OS0rqfT2Yf；本机曲库里已有同一 uid 的不在
  /// 里面）。含用户另外「加入音乐库」过的，那些同时在 [remoteTracks] 里。
  final List<MusicRemoteEntry> deviceTracks;

  /// 已配对设备上的专辑，按设备顺序。
  final List<MusicServerAlbumRef> deviceAlbums;

  /// 艺人 uid → TA 在哪些设备上有曲目（纯本机的艺人不在里面）。只在设备上有的艺人也列在
  /// [artists] 里，行是现造的、不在库里。
  final Map<String, MusicArtistDevices> artistDevices;

  /// [artists] 里只在设备上有的那些（现造的行）。
  final Set<String> deviceOnlyArtists;

  final Map<String, List<MusicRemoteEntry>> _deviceTracksByArtist;

  /// 某位艺人在已配对设备上的曲目。
  List<MusicRemoteEntry> deviceTracksOfArtist(String artistUid) =>
      _deviceTracksByArtist[artistUid] ?? const <MusicRemoteEntry>[];

  /// 「歌曲」分区的条目：本地曲目在前，加入音乐库的远程曲目、设备曲目随后（同一条队列）。快照
  /// 不可变，算一次。
  late final List<MusicLibraryEntry> songEntries = () {
    final Set<String> added = <String>{
      for (final MusicRemoteEntry r in remoteTracks) r.trackUid,
    };
    return <MusicLibraryEntry>[
      for (final MusicTrackRow t in tracks) MusicLocalEntry(t),
      ...remoteTracks,
      for (final MusicRemoteEntry d in deviceTracks)
        if (!added.contains(d.trackUid)) d,
    ];
  }();

  /// 光盘来源（`music_disc_sources`）：盘是一张带 `DVD` / `BD` 角标的专辑（§9.2）。
  final Map<String, MusicDiscSourceRow> discByUid;

  /// 专辑的光盘来源；不是光盘专辑为 null。
  MusicDiscSourceRow? discOf(MusicAlbumRow album) {
    final String? uid = album.discUid;
    return uid == null ? null : discByUid[uid];
  }

  final Map<String, MusicTrackRow> _trackByUid;

  /// 曲库里什么都没有：没有曲目，也没有（还没导入章节的）光盘专辑、加入的远程曲目与本地
  /// 歌单（歌单可以只装远程曲目，此时曲库没有一首本地曲目也不是空的）。
  bool get isEmpty =>
      tracks.isEmpty &&
      albums.isEmpty &&
      remoteTracks.isEmpty &&
      deviceTracks.isEmpty &&
      deviceAlbums.isEmpty &&
      playlists.isEmpty;

  /// 专辑内嵌封面所在的音频文件（[MusicAlbumRow.coverTrackUid] → 路径）。
  String? embeddedCoverPathOf(MusicAlbumRow album) {
    final String? uid = album.coverTrackUid;
    return uid == null ? null : trackPathOf(uid);
  }

  /// 曲库里某首本地曲目的音频路径（[musicPlayItemOf] 的 `trackPathOf`）；不在曲库为 null。
  String? trackPathOf(String trackUid) =>
      rootRegistry.tryResolveNullable(_trackByUid[trackUid]?.path);

  /// 某张专辑的曲目，按碟号 / 轨号排（新列表，调用方可改）。
  ///
  /// 专辑墙每建一格都要取一次：按专辑分好、排好的表在快照上只建一次，不再每格扫一遍
  /// 全库曲目再排序（BUG-5897：曲目多的库滚专辑墙时每滚进一行就扫几遍全库）。
  List<MusicTrackRow> tracksOfAlbum(String albumUid) => List<MusicTrackRow>.of(
    _tracksByAlbum[albumUid] ?? const <MusicTrackRow>[],
  );

  late final Map<String, List<MusicTrackRow>> _tracksByAlbum = () {
    final Map<String, List<MusicTrackRow>> byAlbum =
        <String, List<MusicTrackRow>>{};
    for (final MusicTrackRow t in tracks) {
      final String? album = t.albumUid;
      if (album != null) (byAlbum[album] ??= <MusicTrackRow>[]).add(t);
    }
    return <String, List<MusicTrackRow>>{
      for (final MapEntry<String, List<MusicTrackRow>> e in byAlbum.entries)
        e.key: sortAlbumTracks(e.value),
    };
  }();

  /// 只换歌单的次序（刚拖完、还没等到重读）；其余原样。没并过设备的本机快照用。
  MusicLibrarySnapshot withPlaylists(List<MusicPlaylistRow> ordered) =>
      MusicLibrarySnapshot(
        albums: albums,
        tracks: tracks,
        artists: artists,
        playlists: ordered,
        discs: discByUid.values.toList(),
        playlistTrackCounts: playlistTrackCounts,
        playlistEntryTrackUids: playlistEntryTrackUids,
        remoteTracks: remoteTracks,
      );

  /// 去掉 [hiddenAlbum] 判为藏起来的专辑与它们的曲目（上锁且未解锁的专辑，
  /// 拍板台 qiqSbvdxrk；判据由调用方经 `MediaVisibility.hidesMusicAlbum` 给）。没有
  /// 要藏的就原样返回。
  MusicLibrarySnapshot withoutAlbums(
    bool Function(String albumUid) hiddenAlbum,
  ) {
    if (!albums.any((MusicAlbumRow a) => hiddenAlbum(a.albumUid))) return this;
    bool hiddenTrack(String trackUid) {
      final String? album = _trackByUid[trackUid]?.albumUid;
      return album != null && hiddenAlbum(album);
    }

    return MusicLibrarySnapshot(
      albums: <MusicAlbumRow>[
        for (final MusicAlbumRow a in albums)
          if (!hiddenAlbum(a.albumUid)) a,
      ],
      tracks: <MusicTrackRow>[
        for (final MusicTrackRow t in tracks)
          if (t.albumUid == null || !hiddenAlbum(t.albumUid!)) t,
      ],
      artists: artists,
      playlists: playlists,
      discs: discByUid.values.toList(),
      // 歌单卡上的「N 首」也不数上锁专辑的曲目（歌单页本身同样不列它们）。
      playlistTrackCounts: playlistEntryTrackUids.isEmpty
          ? playlistTrackCounts
          : <String, int>{
              for (final MapEntry<String, List<String>> e
                  in playlistEntryTrackUids.entries)
                if (e.value.where((String uid) => !hiddenTrack(uid)).length
                    case final int n when n > 0)
                  e.key: n,
            },
      playlistEntryTrackUids: <String, List<String>>{
        for (final MapEntry<String, List<String>> e
            in playlistEntryTrackUids.entries)
          e.key: <String>[
            for (final String uid in e.value)
              if (!hiddenTrack(uid)) uid,
          ],
      },
      remoteTracks: remoteTracks,
    );
  }

  /// 并进已配对设备的曲库（反馈 OS0rqfT2Yf）：曲目、专辑、艺人一次并齐，歌曲 / 专辑 / 艺人视图与
  /// 搜索都读这一份，不各自再并。只在内存里，不写库。
  ///
  /// - 本机曲库已有的曲目（同一 uid）不重复列；曲目全都在本机的专辑也不列；
  /// - 几台设备有同一首时列第一台连得上的；同一张专辑也只列一张，归属同一规则，且只归给有曲目
  ///   由它列出的设备；
  /// - 本机上了锁的专辑 / 曲目（[visibility]，按同一 uid 认）在设备那份里也不列；
  /// - 用户「加入音乐库」过的设备曲目补上来源设备（在线与否跟着设备走）。
  MusicLibrarySnapshot withDevices(
    List<MusicDeviceLibrary> devices, {
    MediaVisibility visibility = MediaVisibility.all,
  }) {
    if (devices.isEmpty) return this;
    final Map<String, MusicDeviceSource> byHost = <String, MusicDeviceSource>{
      for (final MusicDeviceLibrary d in devices) d.device.hostKey: d.device,
    };
    // 在线的设备优先认领同一首；列出的顺序仍按设备顺序。
    final Map<String, String> owner = <String, String>{};
    for (final bool online in const <bool>[true, false]) {
      for (final MusicDeviceLibrary d in devices) {
        if (d.device.online != online) continue;
        for (final MusicDeviceTrack t in d.tracks) {
          owner.putIfAbsent(t.row.trackUid, () => d.device.hostKey);
        }
      }
    }
    final Map<String, int?> addedAt = <String, int?>{
      for (final MusicRemoteEntry r in remoteTracks)
        r.trackUid: r.track.libraryAddedAt,
    };
    final List<MusicRemoteEntry> entries = <MusicRemoteEntry>[];
    final Map<String, List<MusicRemoteEntry>> byArtist =
        <String, List<MusicRemoteEntry>>{};
    final Map<String, List<MusicDeviceSource>> artistSources =
        <String, List<MusicDeviceSource>>{};
    // 设备 → 有曲目由它列出的专辑；设备 → 知道曲目的专辑（旧版本设备只取前若干张的曲目）。
    final Map<String, Set<String>> claimedAlbums = <String, Set<String>>{};
    final Map<String, Set<String>> knownAlbums = <String, Set<String>>{};
    final Map<(String, String), String> freshCovers =
        <(String, String), String>{};
    final Map<String, Set<String>> artistAlbums = <String, Set<String>>{};
    for (final MusicDeviceLibrary d in devices) {
      final Set<String> claimed = claimedAlbums[d.device.hostKey] = <String>{};
      final Set<String> known = knownAlbums[d.device.hostKey] = <String>{};
      for (final MusicDeviceTrack t in d.tracks) {
        final String uid = t.row.trackUid;
        final String? album = t.row.albumId;
        final bool local = _trackByUid.containsKey(uid);
        if (album != null) {
          known.add(album);
          if (!local && owner[uid] == d.device.hostKey) claimed.add(album);
          if (!albumByUid.containsKey(album) &&
              !visibility.hidesMusicAlbum(album)) {
            for (final String artist in t.artistIds) {
              (artistAlbums[artist] ??= <String>{}).add(album);
            }
          }
        }
        if (t.row.coverRef case final String cover) {
          freshCovers[(d.device.hostKey, uid)] = cover;
        }
        if (local ||
            owner[uid] != d.device.hostKey ||
            visibility.hidesMusicTrack(uid) ||
            (album != null && visibility.hidesMusicAlbum(album))) {
          continue;
        }
        final int? added = addedAt[uid];
        final MusicRemoteEntry entry = MusicRemoteEntry(
          added == null
              ? t.row
              : t.row.copyWith(libraryAddedAt: Value<int?>(added)),
          device: d.device,
        );
        entries.add(entry);
        for (final String artist in t.artistIds) {
          (byArtist[artist] ??= <MusicRemoteEntry>[]).add(entry);
          final List<MusicDeviceSource> sources = artistSources[artist] ??=
              <MusicDeviceSource>[];
          if (!sources.contains(d.device)) sources.add(d.device);
        }
      }
    }
    bool lists(MusicDeviceLibrary d, MusicServerAlbum a) =>
        !visibility.hidesMusicAlbum(a.id) &&
        (claimedAlbums[d.device.hostKey]!.contains(a.id) ||
            !knownAlbums[d.device.hostKey]!.contains(a.id));
    final Map<String, String> albumOwner = <String, String>{};
    for (final bool online in const <bool>[true, false]) {
      for (final MusicDeviceLibrary d in devices) {
        if (d.device.online != online) continue;
        for (final MusicServerAlbum a in d.albums) {
          if (lists(d, a)) albumOwner.putIfAbsent(a.id, () => d.device.hostKey);
        }
      }
    }
    final List<MusicServerAlbumRef> albumRefs = <MusicServerAlbumRef>[
      for (final MusicDeviceLibrary d in devices)
        for (final MusicServerAlbum a in d.albums)
          if (albumOwner[a.id] == d.device.hostKey)
            MusicServerAlbumRef(browser: d.browser, album: a, device: d.device),
    ];

    // 艺人：同一位（uid 由名字派生）并成一行；只在设备上有的补一行现造的。
    final Set<String> localArtists = <String>{
      for (final MusicArtistRow a in artists) a.artistUid,
    };
    final Map<String, MusicArtistDevices> artistInfo =
        <String, MusicArtistDevices>{};
    final List<MusicArtistRow> deviceArtists = <MusicArtistRow>[];
    for (final MusicDeviceLibrary d in devices) {
      for (final MusicServerArtist a in d.artists) {
        // 一首能列的都没有（全在本机 / 全被藏起来）的艺人不算设备上的。
        final List<MusicDeviceSource>? sources = artistSources[a.id];
        if (sources == null || !sources.contains(d.device)) continue;
        final MusicArtistDevices? prev = artistInfo[a.id];
        artistInfo[a.id] = MusicArtistDevices(
          devices: sources,
          // 按专辑 uid 去重数，几台设备上的同一张只算一次；曲目没带专辑时用设备报的数。
          albumCount:
              artistAlbums[a.id]?.length ??
              math.max(prev?.albumCount ?? 0, a.albumCount ?? 0),
          coverUrl:
              prev?.coverUrl ?? d.browser.coverUri(a.coverRef)?.toString(),
        );
        if (prev == null && !localArtists.contains(a.id)) {
          deviceArtists.add(
            MusicArtistRow(artistUid: a.id, name: a.name, addedAt: 0),
          );
        }
      }
    }
    return MusicLibrarySnapshot(
      albums: albums,
      tracks: tracks,
      artists: deviceArtists.isEmpty
          ? artists
          : _mergeArtistsByName(artists, deviceArtists),
      playlists: playlists,
      discs: discByUid.values.toList(),
      playlistTrackCounts: playlistTrackCounts,
      playlistEntryTrackUids: playlistEntryTrackUids,
      remoteTracks: <MusicRemoteEntry>[
        for (final MusicRemoteEntry r in remoteTracks)
          if (r.kind == MusicRemoteTrackKind.fushiHost &&
              byHost[r.track.sourceKey] != null)
            MusicRemoteEntry(
              // 封面引用取设备此刻给的（加进曲库之后设备可能把专辑标了 NSFW）。
              switch (freshCovers[(r.track.sourceKey, r.trackUid)]) {
                final String cover => r.track.copyWith(
                  coverRef: Value<String?>(cover),
                ),
                null => r.track,
              },
              server: r.server,
              device: byHost[r.track.sourceKey],
            )
          else
            r,
      ],
      deviceTracks: entries,
      deviceAlbums: albumRefs,
      artistDevices: artistInfo,
      deviceOnlyArtists: <String>{
        for (final MusicArtistRow a in deviceArtists) a.artistUid,
      },
      deviceTracksByArtist: byArtist,
    );
  }

  /// 本机艺人保持原顺序，设备上的艺人按名字插进去（不重排本机那份）。
  static List<MusicArtistRow> _mergeArtistsByName(
    List<MusicArtistRow> local,
    List<MusicArtistRow> device,
  ) {
    int compare(MusicArtistRow a, MusicArtistRow b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase());
    final List<MusicArtistRow> extra = List<MusicArtistRow>.of(device)
      ..sort(compare);
    final List<MusicArtistRow> out = <MusicArtistRow>[];
    int j = 0;
    for (final MusicArtistRow a in local) {
      while (j < extra.length && compare(extra[j], a) < 0) {
        out.add(extra[j++]);
      }
      out.add(a);
    }
    return out..addAll(extra.skip(j));
  }

  /// 见 [loadMusicLibrary]；只要快照的调用方用这个。
  static Future<MusicLibrarySnapshot> load(
    FushiDatabase db, {
    bool? remoteAvailable,
    MusicServerBindingLoader? servers,
  }) async => (await loadMusicLibrary(
    db,
    remoteAvailable: remoteAvailable,
    servers: servers,
  )).snapshot;
}

/// 本机曲库的快照，连同它按哪份行、哪份可见性算出来的。
typedef MusicLibraryLoad = ({
  MusicLibraryRows rows,
  MediaVisibility visibility,
  MusicLibrarySnapshot snapshot,
});

/// 从共用的行读缓存（[MusicLibraryProjection]）算出此刻的本机曲库，上锁的专辑 / 曲目不在
/// 里面。先取行再取锁：扫描刚提交时不会用旧的可见性展示新条目。
///
/// [remoteAvailable] 缺省按真实平台的合规门（[musicRemoteTracksAvailable]）；[servers] 缺省
/// 走进程级装配点 [musicServerBindingLoader]（只在有服务器曲目时才读）。
Future<MusicLibraryLoad> loadMusicLibrary(
  FushiDatabase db, {
  bool? remoteAvailable,
  MusicServerBindingLoader? servers,
}) async {
  final MusicLibraryRows rows = await MusicLibraryProjection.of(db).current();
  final List<MusicRemoteEntry> remote = await musicRemoteEntriesOf(
    rows.remoteTracks,
    online: remoteAvailable ?? musicRemoteTracksAvailable,
    servers: servers,
  );
  final MediaVisibility visibility = await MediaVisibility.load(db);
  final Set<String> hidden = <String>{
    for (final List<String> uids in rows.playlistEntryTrackUids.values)
      ...uids.where(visibility.hidesMusicTrack),
    for (final MusicTrackRow t in rows.tracks)
      if (visibility.hidesMusicTrack(t.trackUid) ||
          (t.albumUid != null && visibility.hidesMusicAlbum(t.albumUid!)))
        t.trackUid,
    for (final MusicRemoteEntry r in remote)
      if (visibility.hidesMusicTrack(r.trackUid)) r.trackUid,
  };
  final Set<String> visibleArtists = hidden.isEmpty || rows.artists.isEmpty
      ? const <String>{}
      : await db.creditedMusicArtistUids(excludingTracks: hidden);
  final Map<String, List<String>> entries = hidden.isEmpty
      ? rows.playlistEntryTrackUids
      : <String, List<String>>{
          for (final MapEntry<String, List<String>> e
              in rows.playlistEntryTrackUids.entries)
            e.key: <String>[
              for (final String uid in e.value)
                if (!hidden.contains(uid)) uid,
            ],
        };
  final MusicLibrarySnapshot snapshot = MusicLibrarySnapshot(
    albums: <MusicAlbumRow>[
      for (final MusicAlbumRow a in rows.albums)
        if (!visibility.hidesMusicAlbum(a.albumUid)) a,
    ],
    tracks: hidden.isEmpty
        ? rows.tracks
        : <MusicTrackRow>[
            for (final MusicTrackRow t in rows.tracks)
              if (!hidden.contains(t.trackUid)) t,
          ],
    artists: hidden.isEmpty
        ? rows.artists
        : <MusicArtistRow>[
            for (final MusicArtistRow a in rows.artists)
              if (visibleArtists.contains(a.artistUid)) a,
          ],
    playlists: sortMusicPlaylists(
      rows.playlists,
      await readMusicPlaylistSort(db),
    ),
    discs: rows.discs,
    playlistTrackCounts: <String, int>{
      for (final MapEntry<String, List<String>> entry in entries.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.length,
    },
    playlistEntryTrackUids: entries,
    remoteTracks: <MusicRemoteEntry>[
      for (final MusicRemoteEntry r in remote)
        if (!hidden.contains(r.trackUid)) r,
    ],
  );
  return (rows: rows, visibility: visibility, snapshot: snapshot);
}

/// 曲库 / 歌单里的一首：本地曲库曲目，或只能串流的远程曲目（v148）。两者 uid 命名空间不同，
/// 播放项的 uid 就是这里的 [trackUid]。
sealed class MusicLibraryEntry {
  const MusicLibraryEntry();

  String get trackUid;
  String get title;
  String? get artist;
  int? get durationMs;

  /// 换成播放项；远程曲目的种类不认识（将来版本写的）或服务器曲目在这台设备上不可用时
  /// 回 null。
  ///
  /// [trackPathOf] 查专辑选定的内嵌封面曲目的路径（见 [musicPlayItemOf]）。
  MusicPlayItem? playItem(
    Map<String, MusicAlbumRow> albums, {
    MusicTrackPathOf? trackPathOf,
  });
}

/// 本地曲库曲目。
final class MusicLocalEntry extends MusicLibraryEntry {
  const MusicLocalEntry(this.track);

  final MusicTrackRow track;

  @override
  String get trackUid => track.trackUid;
  @override
  String get title => track.title;
  @override
  String? get artist => track.artistCredit;
  @override
  int? get durationMs => track.durationMs;

  @override
  MusicPlayItem playItem(
    Map<String, MusicAlbumRow> albums, {
    MusicTrackPathOf? trackPathOf,
  }) => musicPlayItemOf(
    track,
    album: track.albumUid == null ? null : albums[track.albumUid!],
    trackPathOf: trackPathOf,
  );
}

/// 远程曲目（YouTube / 在线插件 / 服务器曲目）。
final class MusicRemoteEntry extends MusicLibraryEntry {
  const MusicRemoteEntry(this.track, {this.server, this.device});

  final MusicRemoteTrackRow track;

  /// 服务器曲目所在的服务器（当前配置）；这台设备没配它时为 null。其它种类恒为 null。
  final MusicServerBinding? server;

  /// 互联设备曲目来自哪台设备、现在连不连得上（曲库页并进来的才有）；其它种类与还不知道是哪台
  /// 时为 null。
  final MusicDeviceSource? device;

  /// 设备离线、又没有离线副本：列着但放不了，点了提示。
  bool get deviceOffline =>
      device?.online == false && musicRemoteLocalCopyOf(track) == null;

  MusicRemoteTrackKind? get kind => MusicRemoteTrackKind.fromWire(track.kind);

  /// 现在能不能播：种类认识，且服务器曲目的服务器在这台设备上配着，或有离线副本（v175）。
  bool get available => switch (kind) {
    null => false,
    MusicRemoteTrackKind.server =>
      server != null || musicRemoteLocalCopyOf(track) != null,
    // 互联 host 曲目：知道设备离线时不可用（不进队列）；不知道的（歌单页等）起播时才找 host，离线按
    // 单曲播放失败。下了离线副本的放本机文件，恒可用。
    MusicRemoteTrackKind.fushiHost => !deviceOffline,
    MusicRemoteTrackKind.youtube || MusicRemoteTrackKind.plugin => true,
  };

  /// 封面地址（服务器曲目按当前配置现算）。
  String? get coverUrl => musicRemoteCoverUrlOf(track, server: server);

  @override
  String get trackUid => track.trackUid;
  @override
  String get title => track.title;
  @override
  String? get artist => track.artist;
  @override
  int? get durationMs => track.durationMs;

  @override
  MusicPlayItem? playItem(
    Map<String, MusicAlbumRow> albums, {
    MusicTrackPathOf? trackPathOf,
  }) => deviceOffline ? null : musicPlayItemOfRemote(track, server: server);
}

/// 远程曲目行 → 条目：滤掉种类不认识的（将来版本写的）与本平台不显示的（[online] 为合规门，
/// 见 [musicRemoteKindAvailable]）；有服务器曲目时读一次当前的服务器配置（[servers] 缺省
/// [musicServerBindingLoader]，未装配 = 服务器曲目全部不可用），把服务器绑到条目上。
/// 配置没了的服务器曲目照样列出（显示为不可用），不删行。
Future<List<MusicRemoteEntry>> musicRemoteEntriesOf(
  Iterable<MusicRemoteTrackRow> rows, {
  required bool online,
  MusicServerBindingLoader? servers,
}) async {
  final List<MusicRemoteTrackRow> shown = <MusicRemoteTrackRow>[
    for (final MusicRemoteTrackRow r in rows)
      if (MusicRemoteTrackKind.fromWire(r.kind)
          case final MusicRemoteTrackKind k
          when musicRemoteKindAvailable(k, online: online))
        r,
  ];
  final bool anyServer = shown.any(
    (MusicRemoteTrackRow r) => r.kind == MusicRemoteTrackKind.server.wire,
  );
  final MusicServerBindingLoader? loader = anyServer
      ? servers ?? musicServerBindingLoader
      : null;
  final Map<String, MusicServerBinding> bound = loader == null
      ? const <String, MusicServerBinding>{}
      : await loader();
  return <MusicRemoteEntry>[
    for (final MusicRemoteTrackRow r in shown)
      MusicRemoteEntry(
        r,
        server: r.kind == MusicRemoteTrackKind.server.wire
            ? bound[r.sourceKey]
            : null,
      ),
  ];
}

/// 歌单里的一条：条目 id（删这一条用；同一首可以出现两次）+ 解析出的曲目。
class MusicPlaylistItem {
  const MusicPlaylistItem({required this.entryId, required this.entry});

  final int entryId;
  final MusicLibraryEntry entry;
}

/// 读一个本地歌单的条目并解析成曲目（按位置排）。解析不到的条目跳过、不删行：本地曲目
/// 在这台设备的曲库里没有（歌单来自别的设备的备份），或 YouTube / 插件曲目在这个平台上不可用
/// （[remoteAvailable] 为 false，缺省按真实平台的合规门）。服务器曲目的服务器在这台设备上
/// 没配时条目仍列出、显示为不可用（[MusicRemoteEntry.available]）。
///
/// [hiddenTrack] 判为藏起来的本地曲目（上锁且未解锁的专辑里的，由调用方经
/// `MediaVisibility.hidesMusicTrack` 给）不列、不进播放队列。
Future<List<MusicPlaylistItem>> loadMusicPlaylistItems(
  FushiDatabase db,
  String playlistUid, {
  bool? remoteAvailable,
  MusicServerBindingLoader? servers,
  bool Function(String trackUid)? hiddenTrack,
}) async {
  final List<MusicPlaylistEntryRow> rows = await db.listMusicPlaylistEntries(
    playlistUid,
  );
  final Iterable<String> uids = rows.map(
    (MusicPlaylistEntryRow r) => r.trackUid,
  );
  final Map<String, MusicTrackRow> local = await db.listMusicTracksByUid(uids);
  final Map<String, MusicRemoteEntry> remote = <String, MusicRemoteEntry>{
    for (final MusicRemoteEntry e in await musicRemoteEntriesOf(
      (await db.listMusicRemoteTracks(uids)).values,
      online: remoteAvailable ?? musicRemoteTracksAvailable,
      servers: servers,
    ))
      e.trackUid: e,
  };
  final bool Function(String) hide =
      hiddenTrack ?? (await MediaVisibility.load(db)).hidesMusicTrack;
  return <MusicPlaylistItem>[
    for (final MusicPlaylistEntryRow r in rows)
      if (local[r.trackUid] case final MusicTrackRow t when !hide(t.trackUid))
        MusicPlaylistItem(entryId: r.id, entry: MusicLocalEntry(t))
      else if (remote[r.trackUid] case final MusicRemoteEntry e
          when !hide(e.trackUid))
        MusicPlaylistItem(entryId: r.id, entry: e),
  ];
}

/// 专辑曲目排序：碟号 → 轨号 → CUE 起点 → 标题（缺号排后）。
List<MusicTrackRow> sortAlbumTracks(List<MusicTrackRow> tracks) {
  int cmpNullable(int? a, int? b) {
    if (a == b) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  return List<MusicTrackRow>.of(tracks)
    ..sort((MusicTrackRow a, MusicTrackRow b) {
      final int disc = cmpNullable(a.discNo, b.discNo);
      if (disc != 0) return disc;
      final int no = cmpNullable(a.trackNo, b.trackNo);
      if (no != 0) return no;
      final int cue = cmpNullable(a.cueStartMs, b.cueStartMs);
      if (cue != 0) return cue;
      return a.title.compareTo(b.title);
    });
}

/// 按碟号分组（专辑页「碟 1 / 碟 2」）。只有一碟（或都没碟号）时返回单组 key null。
Map<int?, List<MusicTrackRow>> groupTracksByDisc(List<MusicTrackRow> sorted) {
  final Map<int?, List<MusicTrackRow>> out = <int?, List<MusicTrackRow>>{};
  final Set<int?> discs = sorted.map((MusicTrackRow t) => t.discNo).toSet();
  if (discs.length <= 1) {
    out[null] = sorted;
    return out;
  }
  for (final MusicTrackRow t in sorted) {
    out.putIfAbsent(t.discNo, () => <MusicTrackRow>[]).add(t);
  }
  return out;
}

/// 按曲目 uid 查本地曲目的音频路径（查不到为 null）。只会拿专辑的
/// [MusicAlbumRow.coverTrackUid] 来查——调用方手里只有那一首的路径时可以直接回它。
typedef MusicTrackPathOf = String? Function(String trackUid);

/// [tracks] 的 uid → 路径查表（同一张专辑的曲目列表常用来查封面曲目）。
MusicTrackPathOf musicTrackPathsOf(Iterable<MusicTrackRow> tracks) {
  final Map<String, String> byUid = <String, String>{
    for (final MusicTrackRow t in tracks)
      t.trackUid: rootRegistry.localPathOrEmpty(t.path),
  };
  return (String uid) => byUid[uid];
}

/// 本地曲目用哪张封面——曲目行、播放项（播放页 / 播放条 / 队列）共用的唯一一处规则
/// （BUG-4494 / BUG-5504）：优先本曲内嵌封面，没有才取专辑的目录图或代表曲目。
MusicCoverSource musicLocalCoverSourceOf(
  MusicTrackRow track, {
  MusicAlbumRow? album,
  MusicTrackPathOf? trackPathOf,
}) {
  final String? coverUid = album?.coverTrackUid;
  return musicCoverSourceOf(
    track: track,
    album: album,
    albumEmbeddedPath: coverUid == null
        ? null
        : coverUid == track.trackUid
        ? rootRegistry.localPathOrEmpty(track.path)
        : trackPathOf?.call(coverUid),
  );
}

/// 曲目行 → 播放项。封面按 [musicLocalCoverSourceOf]（与曲目行同一规则）；[coverPath]
/// 是调用方给的目录封面覆盖（非空时不带内嵌来源）。
MusicPlayItem musicPlayItemOf(
  MusicTrackRow track, {
  MusicAlbumRow? album,
  String? coverPath,
  MusicTrackPathOf? trackPathOf,
}) {
  final MusicCoverSource cover = musicLocalCoverSourceOf(
    track,
    album: album,
    trackPathOf: trackPathOf,
  );
  final String? dirCover = coverPath == null || coverPath.isEmpty
      ? cover.coverPath
      : coverPath;
  return MusicPlayItem(
    trackUid: track.trackUid,
    path: rootRegistry.localPathOrEmpty(track.path),
    title: track.title,
    startMs: track.cueStartMs,
    endMs: track.cueEndMs,
    artist: track.artistCredit ?? album?.albumArtistCredit,
    album: album?.title,
    albumUid: track.albumUid,
    discNo: track.discNo,
    trackNo: track.trackNo,
    durationMs: track.durationMs,
    coverPath: dirCover,
    embeddedCoverPath: dirCover == null ? cover.embeddedFromPath : null,
    codec: track.codec,
    sampleRate: track.sampleRate,
    bitDepth: track.bitDepth,
    channels: track.channels,
    rgTrackGain: track.rgTrackGain,
    rgTrackPeak: track.rgTrackPeak,
    rgAlbumGain: track.rgAlbumGain,
    rgAlbumPeak: track.rgAlbumPeak,
    sourceId: track.sourceId,
  );
}
