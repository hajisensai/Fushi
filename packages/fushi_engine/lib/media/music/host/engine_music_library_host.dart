/// 互联共享音乐库的 host 读写层（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §4.1）。
///
/// app 当 host 与无头服务端构造**同一个**实现（拍板 design-imusic-q11 选 a：先放进引擎，不写两遍），只依赖
/// `fushi_core` 数据库与 `fushi_music`：
/// - `anime_episode` 类 MV 经视频库行展开成集（[themeSongFilesOf]，与主题曲比对同一个判据）；
/// - 内嵌封面经 `fushi_music` 在后台 isolate 读（原生库不在时只出目录封面）。
/// 两者都可由测试替换（[MusicHostAnimeEpisodeFile] / [MusicHostEmbeddedCover]）。
///
/// 曲目字节怎么给（[trackSource]，统一流票 `musicTrack`）：
/// - 本机文件：原样按 Range 直出（bit-perfect）；
/// - 网络来源（SFTP / WebDAV / AList，design-imusic-q4）：host 用自己的来源凭据代读，Range 透传
///   （[LibraryMediaUpstream]），凭据不出 host；
/// - 光盘标题 / CDDA（design-imusic-q5）：按章节 / 轨起止截成 FLAC 缓存文件（[MusicStreamMaterializer]）；
/// - client 带码率上限（design-imusic-q6）且源码率高于上限：转成 AAC 缓存文件。
/// 只有这台 host 确实给不出字节时才标 [RemoteMusicTrack.unplayableReason]（没装网络来源解析器的
/// 无头服务端、非 Windows 上的 CDDA）。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_engine/media/music/disc/music_disc_media.dart'
    show isMusicDiscTitlePath, musicDvdDemuxerSource;
import 'package:fushi_engine/media/music/host/music_host_disc_art.dart';
import 'package:fushi_engine/media/music/host/music_stream_materializer.dart';
import 'package:fushi_engine/media/music/lyrics/music_local_lyrics.dart';
import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart';
import 'package:fushi_engine/media/music/music_disc_art_scan.dart'
    show musicAlbumTitleKey;
import 'package:fushi_engine/media/music/metadata/music_video_match.dart'
    show MusicVideoKind, kMusicVideoExtensions, parseAnimeEpisodeMusicVideoRef;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show musicHostAlbumCoverRef, musicHostTrackCoverRef, parseMusicHostCoverRef;
import 'package:fushi_engine/media/video/dvd/dvd_ffmpeg_input.dart'
    show DvdTitleInput, encodeDvdTitleInput;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show dvdDiscRootForTitlePath, dvdTitleNumberForPath, isDvdTitlePath;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show youtubeVideoIdOrNull;
import 'package:fushi_engine/media/video/video_local_files.dart'
    show themeSongFilesOf;
import 'package:fushi_engine/sync/library_media_streams.dart';
import 'package:fushi_engine/sync/remote_music_dto.dart';
import 'package:fushi_music/fushi_music.dart'
    show EmbeddedLyrics, readMusicEmbeddedCover;
import 'package:path/path.dart' as p;

/// `anime_episode` 类 MV 引用 → host 本机文件；解析不到为 null。
typedef MusicHostAnimeEpisodeFile =
    Future<File?> Function(String bookUid, int episodeIndex);

/// 曲目文件的内嵌封面字节；没有为 null。
typedef MusicHostEmbeddedCover = Future<Uint8List?> Function(String audioPath);

/// 网络来源曲目 → host 能读的上游地址（+ 头部）。app 当 host 装它（来源解析器在 app 里）；
/// 无头服务端没有网络来源，不装 → 这类曲目标 `networkSource`。解析不出回 null。
typedef MusicHostNetworkSource =
    Future<({Uri url, Map<String, String> headers})?> Function(
      MusicTrackRow track,
    );

/// 封面：文件或内存字节，二选一。
typedef MusicHostCover = ({File? file, Uint8List? bytes});

/// host 上的 MV 匹配器（design-imusic-q9：客户端请 host 重新匹配 / 手动绑定）。匹配要解码、算声纹，
/// 只在 host 本机对 host 文件跑；实现由 app 注入（`MusicVideoService`），无头服务端没有（这组路由没装，
/// 端点表回 404，见 [EngineMusicLibraryHost.videoMatching]）。
abstract interface class MusicHostVideoMatcher {
  /// 重新找本机 MV（文件名预筛 + 声纹对齐，过门自动绑定）。回这次绑上的个数。
  Future<int> rematch(String trackUid);

  /// 待确认候选（[RemoteMusicVideoCandidateSource]）。
  Future<List<RemoteMusicVideoCandidate>> candidates(
    String trackUid,
    String source,
  );

  /// 绑定一个候选（用户确认；YouTube 会尝试对齐求偏移）。
  Future<void> bind(String trackUid, RemoteMusicVideoCandidate candidate);
}

/// 歌单写操作的错误（路由映射成 4xx）。
class MusicHostWriteError implements Exception {
  const MusicHostWriteError(this.status, this.message);

  final int status;
  final String message;

  @override
  String toString() => 'MusicHostWriteError($status, $message)';
}

class EngineMusicLibraryHost {
  EngineMusicLibraryHost({
    required FushiDatabase? Function() database,
    MusicHostAnimeEpisodeFile? animeEpisodeFile,
    MusicHostEmbeddedCover? embeddedCover,
    MusicHostNetworkSource? networkSource,
    MusicStreamMaterializer? materializer,
    bool? cddaSupported,
    MusicLocalLyrics? localLyrics,
    MusicHostDiscArt? discArt,
    this.videoMatcher,
    this.verifyPasscode,
    DateTime Function()? now,
  }) : _database = database,
       _localLyrics = localLyrics ?? MusicLocalLyrics(),
       _discArt = discArt ?? MusicHostDiscArt(),
       _animeEpisodeFile = animeEpisodeFile,
       _embeddedCover = embeddedCover ?? _readEmbeddedCover,
       _networkSource = networkSource,
       _materializer = materializer ?? MusicStreamMaterializer(),
       _cddaSupported = cddaSupported ?? Platform.isWindows,
       _now = now ?? DateTime.now;

  final Future<bool> Function(String passcode)? verifyPasscode;
  bool _authorizedRead = false;

  /// 验证动作不改变任何本机 UI 状态。返回只对当前连接和口令代次有效的访问租约。
  Future<MusicReadLease?> unlockForPeer(String passcode) async {
    final FushiDatabase db = _db;
    final MediaLockCredential? before = await db.mediaLockCredential();
    if (before?.verifier == null ||
        !(await verifyPasscode?.call(passcode) ?? false)) {
      return null;
    }
    final MusicReadLease lease = MusicReadLease._(this, db, before!);
    return await lease.valid() ? lease : null;
  }

  final MusicHostNetworkSource? _networkSource;
  final MusicStreamMaterializer _materializer;

  /// 专辑目录里的盘面扫描图（与 app 曲库同一份识别规则）。
  final MusicHostDiscArt _discArt;

  /// 本地歌词层（与 app 的本机播放同一份 sidecar / 内嵌规则，BUG-5300）。
  final MusicLocalLyrics _localLyrics;

  /// MV 匹配器（null = 这台 host 不接受远程匹配 / 绑定）。
  final MusicHostVideoMatcher? videoMatcher;

  /// 远程 MV 匹配 / 绑定这一组操作；没装匹配器为 null。「装没装」只有这一个出口：互联模块的功能声明
  /// 读它（能力位 `videoMatch` 与那三条路由同源），拿到的对象上没有「再判一次」的位置。
  late final MusicHostVideoMatching? videoMatching = switch (videoMatcher) {
    final MusicHostVideoMatcher m => MusicHostVideoMatching._(this, m),
    null => null,
  };

  /// CDDA 能不能截：只有 Windows 有按扇区读光驱的实现（macOS 的 CD 挂成 AIFF 文件，入库就是本机文件）。
  final bool _cddaSupported;

  /// 这首经互联放不了的原因（这台 host 给不出字节）；能放为 null。
  String? unplayableReason(MusicTrackRow t) => switch (musicHostTrackOrigin(
    t,
  )) {
    MusicHostTrackOrigin.localFile || MusicHostTrackOrigin.discTitle => null,
    MusicHostTrackOrigin.networkSource =>
      _networkSource == null ? RemoteMusicUnplayable.networkSource : null,
    MusicHostTrackOrigin.cdda =>
      _cddaSupported ? null : RemoteMusicUnplayable.cdda,
  };

  final FushiDatabase? Function() _database;
  final MusicHostAnimeEpisodeFile? _animeEpisodeFile;
  final MusicHostEmbeddedCover _embeddedCover;
  final DateTime Function() _now;

  int get _nowMs => _now().millisecondsSinceEpoch;

  FushiDatabase get _db {
    final FushiDatabase? db = _database();
    if (db == null) throw StateError('music database not ready');
    return db;
  }

  /// 数据库就绪（能力位据此报 `music`）。
  bool get available => _database() != null;

  // 共享端始终按持久化隐私判断。来源内曲目的专辑、包含受保护曲目的
  // 歌单也不公开，避免封面、聚合计数或歌单位置泄露。每次取流重新检查。
  String get _hiddenAlbums =>
      _authorizedRead ? 'SELECT NULL WHERE 0' : _protectedAlbums;
  String get _hiddenTracks =>
      _authorizedRead ? 'SELECT NULL WHERE 0' : _protectedTracks;
  String get _hiddenPlaylists =>
      _authorizedRead ? 'SELECT NULL WHERE 0' : _protectedPlaylists;
  static final String _protectedAlbums =
      '''
    SELECT entry_key FROM media_privacy_flags
      WHERE media_kind = '${TagHostKind.musicAlbum.dbValue}'
      AND private_at IS NOT NULL AND (cleared_at IS NULL OR private_at > cleared_at)
    UNION SELECT entry_key FROM media_locked_flags
      WHERE media_kind = '${TagHostKind.musicAlbum.dbValue}'
      AND locked_at IS NOT NULL AND (cleared_at IS NULL OR locked_at > cleared_at)
    UNION SELECT album_uid FROM music_tracks WHERE album_uid IS NOT NULL
      AND source_id IN (SELECT id FROM media_sources WHERE is_private = 1)
    UNION SELECT scan_album_uid FROM music_tracks WHERE scan_album_uid IS NOT NULL
      AND source_id IN (SELECT id FROM media_sources WHERE is_private = 1)
    ''';
  static final String _protectedTracks =
      '''
    SELECT track_uid FROM music_tracks WHERE
      source_id IN (SELECT id FROM media_sources WHERE is_private = 1)
      OR album_uid IN ($_protectedAlbums) OR scan_album_uid IN ($_protectedAlbums)
    ''';
  static final String _protectedPlaylists =
      '''
    SELECT playlist_uid FROM music_playlist_entries WHERE track_uid IN ($_protectedTracks)
    ''';

  Future<bool> _hidden(FushiDatabase db, String query, String uid) async =>
      (await db
              .customSelect(
                'SELECT ? IN ($query) AS blocked',
                variables: <Variable<String>>[Variable<String>(uid)],
              )
              .getSingle())
          .read<int>('blocked') !=
      0;

  Future<Set<String>> _ids(FushiDatabase db, String query) async =>
      (await db
              .customSelect(query)
              .map((QueryRow row) => row.data.values.first as String)
              .get())
          .toSet();

  Future<MusicTrackRow?> _publicTrack(FushiDatabase db, String uid) async {
    final MusicTrackRow? row = await db.getMusicTrack(uid);
    if (row == null ||
        row.deletedAt != null ||
        await _hidden(db, _hiddenTracks, uid)) {
      return null;
    }
    return row;
  }

  // ── 专辑 ────────────────────────────────────────────────────────────────

  Future<RemoteMusicPage<RemoteMusicAlbum>> listAlbums({
    int offset = 0,
    int limit = kRemoteMusicPageLimit,
    String sort = 'name',
  }) async {
    final List<RemoteMusicAlbum> all = await _albumsWhere(null);
    switch (sort) {
      case 'newest':
        all.sort(
          (RemoteMusicAlbum a, RemoteMusicAlbum b) =>
              (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0),
        );
      case 'artist':
        all.sort(
          (RemoteMusicAlbum a, RemoteMusicAlbum b) => _cmp(
            a.artist ?? '',
            b.artist ?? '',
            then: () => _cmp(a.title, b.title),
          ),
        );
      case 'year':
        all.sort(
          (RemoteMusicAlbum a, RemoteMusicAlbum b) =>
              (b.year ?? 0).compareTo(a.year ?? 0) != 0
              ? (b.year ?? 0).compareTo(a.year ?? 0)
              : _cmp(a.title, b.title),
        );
      default:
        break; // 库里已按 title_sort / title 排好。
    }
    return _page(all, offset, limit);
  }

  Future<List<RemoteMusicAlbum>> _albumsWhere(Set<String>? onlyUids) async {
    final FushiDatabase db = _db;
    final Map<String, _AlbumAgg> agg = await _albumAggregates(db);
    final List<MusicAlbumRow> rows = await db.listMusicAlbums();
    final Set<String> hidden = await _ids(db, _hiddenAlbums);
    final Set<String> nsfw = await db.nsfwEntryKeys(TagHostKind.musicAlbum);
    return <RemoteMusicAlbum>[
      for (final MusicAlbumRow a in rows)
        if (!hidden.contains(a.albumUid) &&
            (onlyUids == null || onlyUids.contains(a.albumUid)))
          _albumDto(a, agg[a.albumUid], nsfw: nsfw.contains(a.albumUid)),
    ];
  }

  RemoteMusicAlbum _albumDto(
    MusicAlbumRow a,
    _AlbumAgg? agg, {
    required bool nsfw,
  }) => RemoteMusicAlbum(
    id: a.albumUid,
    title: a.title,
    artist: a.albumArtistCredit,
    artistId: agg?.albumArtistUid,
    year: agg?.year ?? _yearOf(a.releaseDate),
    trackCount: agg?.count,
    durationMs: agg?.durationMs,
    coverRef: musicHostAlbumCoverRef(a.albumUid),
    updatedAt: a.updatedAt,
    nsfw: nsfw,
  );

  /// 一张专辑的曲目（按碟号 / 轨号）。
  Future<List<RemoteMusicTrack>> albumTracks(String albumUid) async {
    final FushiDatabase db = _db;
    final MusicAlbumRow? album = await db.getMusicAlbum(albumUid);
    final List<MusicTrackRow> rows = await db.listMusicTracks(
      albumUid: albumUid,
    );
    if (await _hidden(db, _hiddenAlbums, albumUid)) {
      return const <RemoteMusicTrack>[];
    }
    rows.sort(_trackOrder);
    return _tracksDto(
      db,
      rows,
      albums: <String, MusicAlbumRow>{if (album != null) albumUid: album},
    );
  }

  // ── 整库曲目 ────────────────────────────────────────────────────────────

  /// 整库曲目的一页（按专辑 / 碟号 / 轨号），带署名艺人 id：client 把整库并进自己的曲库显示用。
  Future<RemoteMusicPage<RemoteMusicTrack>> listTracks({
    int offset = 0,
    int limit = kRemoteMusicTrackPageLimit,
  }) async {
    final FushiDatabase db = _db;
    final int start = offset < 0 ? 0 : offset;
    final int size = limit.clamp(1, kRemoteMusicTrackPageLimit);
    Expression<bool> public($MusicTracksTable t) =>
        t.deletedAt.isNull() &
        CustomExpression<bool>('track_uid NOT IN ($_hiddenTracks)');
    final Expression<int> count = db.musicTracks.trackUid.count();
    final int total =
        (await (db.selectOnly(db.musicTracks)
                  ..addColumns(<Expression<Object>>[count])
                  ..where(public(db.musicTracks)))
                .getSingle())
            .read(count) ??
        0;
    final List<MusicTrackRow> rows =
        await (db.select(db.musicTracks)
              ..where(public)
              ..orderBy(<OrderingTerm Function($MusicTracksTable)>[
                ($MusicTracksTable t) => OrderingTerm(expression: t.albumUid),
                ($MusicTracksTable t) => OrderingTerm(expression: t.discNo),
                ($MusicTracksTable t) => OrderingTerm(expression: t.trackNo),
                ($MusicTracksTable t) => OrderingTerm(expression: t.trackUid),
              ])
              ..limit(size, offset: start))
            .get();
    final Map<String, List<String>> artists = await _artistsOfTracks(
      db,
      <String>[for (final MusicTrackRow t in rows) t.trackUid],
    );
    final int end = start + rows.length;
    return RemoteMusicPage<RemoteMusicTrack>(
      items: await _tracksDto(db, rows, artists: artists),
      nextOffset: rows.isNotEmpty && end < total ? end : null,
      total: total,
    );
  }

  Future<Map<String, List<String>>> _artistsOfTracks(
    FushiDatabase db,
    List<String> trackUids,
  ) async {
    final List<MusicTrackCreditRow> rows =
        await (db.select(db.musicTrackCredits)
              ..where(
                ($MusicTrackCreditsTable c) =>
                    c.trackUid.isIn(trackUids) &
                    c.role.isIn(const <String>['artist', 'album_artist']),
              )
              ..orderBy(<OrderingTerm Function($MusicTrackCreditsTable)>[
                ($MusicTrackCreditsTable c) => OrderingTerm(expression: c.ord),
              ]))
            .get();
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final MusicTrackCreditRow c in rows) {
      (out[c.trackUid] ??= <String>{}).add(c.artistUid);
    }
    return <String, List<String>>{
      for (final MapEntry<String, Set<String>> e in out.entries)
        e.key: e.value.toList(),
    };
  }

  // ── 艺人 ────────────────────────────────────────────────────────────────

  Future<RemoteMusicPage<RemoteMusicArtist>> listArtists({
    int offset = 0,
    int limit = kRemoteMusicPageLimit,
  }) async {
    final FushiDatabase db = _db;
    final List<MusicArtistRow> rows = await db.listMusicArtists();
    final Map<String, int> albumCounts = await _artistAlbumCounts(db);
    return _page(
      <RemoteMusicArtist>[
        for (final MusicArtistRow a in rows)
          if (albumCounts.containsKey(a.artistUid))
            RemoteMusicArtist(
              id: a.artistUid,
              name: a.name,
              albumCount: albumCounts[a.artistUid],
            ),
      ],
      offset,
      limit,
    );
  }

  Future<List<RemoteMusicAlbum>> artistAlbums(String artistUid) async {
    final List<MusicTrackRow> tracks = await _db.listMusicTracksByArtist(
      artistUid,
    );
    final Set<String> albumUids = <String>{
      for (final MusicTrackRow t in tracks) ?t.albumUid,
    };
    if (albumUids.isEmpty) return const <RemoteMusicAlbum>[];
    return _albumsWhere(albumUids);
  }

  // ── 歌单 ────────────────────────────────────────────────────────────────

  Future<RemoteMusicPage<RemoteMusicPlaylist>> listPlaylists({
    int offset = 0,
    int limit = kRemoteMusicPageLimit,
  }) async {
    final FushiDatabase db = _db;
    final Map<String, int> counts = await db.countMusicPlaylistEntries();
    final Set<String> hidden = await _ids(db, _hiddenPlaylists);
    return _page(
      <RemoteMusicPlaylist>[
        for (final MusicPlaylistRow pl in await listMusicPlaylistsSorted(db))
          if (!hidden.contains(pl.playlistUid))
            _playlistDto(pl, counts[pl.playlistUid]),
      ],
      offset,
      limit,
    );
  }

  RemoteMusicPlaylist _playlistDto(MusicPlaylistRow pl, int? count) =>
      RemoteMusicPlaylist(
        id: pl.playlistUid,
        title: pl.name,
        trackCount: count,
        editable: pl.rulesJson == null,
        updatedAt: pl.updatedAt,
      );

  /// 歌单曲目（歌单自身顺序）。引用到 host 本机曲库以外（YouTube / 插件 / 服务器）的条目跳过：
  /// 那些在客户端各有自己的来源与合规门，不借互联绕开（设计 §4.2）。
  Future<List<RemoteMusicTrack>> playlistTracks(String playlistUid) async {
    final FushiDatabase db = _db;
    if (await _hidden(db, _hiddenPlaylists, playlistUid)) {
      return const <RemoteMusicTrack>[];
    }
    final List<MusicPlaylistEntryRow> entries = await db
        .listMusicPlaylistEntries(playlistUid);
    final Map<String, MusicTrackRow> byUid = await db.listMusicTracksByUid(
      entries.map((MusicPlaylistEntryRow e) => e.trackUid),
    );
    final List<(MusicPlaylistEntryRow, MusicTrackRow)> live =
        <(MusicPlaylistEntryRow, MusicTrackRow)>[
          for (final MusicPlaylistEntryRow e in entries)
            if (byUid[e.trackUid] case final MusicTrackRow t
                when t.deletedAt == null)
              (e, t),
        ];
    final List<RemoteMusicTrack> dtos = await _tracksDto(db, <MusicTrackRow>[
      for (final (MusicPlaylistEntryRow _, MusicTrackRow t) in live) t,
    ]);
    return <RemoteMusicTrack>[
      for (int i = 0; i < live.length; i++)
        _withEntry(dtos[i], live[i].$1.id.toString()),
    ];
  }

  // ── 搜索 / 单曲 ─────────────────────────────────────────────────────────

  Future<RemoteMusicSearchResult> search(String query, {int limit = 30}) async {
    final String q = query.trim().toLowerCase();
    if (q.isEmpty) return const RemoteMusicSearchResult();
    final int cap = limit.clamp(1, kRemoteMusicPageLimit);
    final FushiDatabase db = _db;
    final Map<String, int> albumCounts = await _artistAlbumCounts(db);
    final Set<String> hidden = await _ids(db, _hiddenPlaylists);
    bool hit(String? s) => s != null && s.toLowerCase().contains(q);
    final List<RemoteMusicAlbum> albums = <RemoteMusicAlbum>[
      for (final RemoteMusicAlbum a in await _albumsWhere(null))
        if (hit(a.title) || hit(a.artist)) a,
    ].take(cap).toList();
    final List<RemoteMusicArtist> artists = <RemoteMusicArtist>[
      for (final MusicArtistRow a in await db.listMusicArtists())
        if (albumCounts.containsKey(a.artistUid) && hit(a.name))
          RemoteMusicArtist(id: a.artistUid, name: a.name),
    ].take(cap).toList();
    final String like = '%${q.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    final List<MusicTrackRow> trackRows =
        await (db.select(db.musicTracks)
              ..where(
                ($MusicTracksTable t) =>
                    t.deletedAt.isNull() &
                    CustomExpression<bool>(
                      'track_uid NOT IN ($_hiddenTracks)',
                    ) &
                    (t.title.lower().like(like) |
                        t.artistCredit.lower().like(like)),
              )
              ..orderBy(<OrderingTerm Function($MusicTracksTable)>[
                ($MusicTracksTable t) => OrderingTerm(expression: t.title),
              ])
              ..limit(cap))
            .get();
    final List<RemoteMusicPlaylist> playlists = <RemoteMusicPlaylist>[
      for (final MusicPlaylistRow pl in await listMusicPlaylistsSorted(db))
        if (!hidden.contains(pl.playlistUid) && hit(pl.name))
          _playlistDto(pl, null),
    ].take(cap).toList();
    return RemoteMusicSearchResult(
      albums: albums,
      artists: artists,
      tracks: await _tracksDto(db, trackRows),
      playlists: playlists,
    );
  }

  /// 单曲详情（客户端解析歌单 / 历史里的 uid 时用）；不在库 / 已删为 null。
  Future<RemoteMusicTrack?> track(String trackUid) async {
    final FushiDatabase db = _db;
    final MusicTrackRow? row = await _publicTrack(db, trackUid);
    if (row == null || row.deletedAt != null) return null;
    return (await _tracksDto(db, <MusicTrackRow>[row])).single;
  }

  // ── 流 / 封面 ───────────────────────────────────────────────────────────

  /// 统一流票 `musicTrack` 的「请求 → 字节来源」：只认在库、这台 host 给得出字节的曲目。
  ///
  /// 回的说明（随签票响应给 client）：`transcoded` / `codec` / `bitrateKbps`（转了码）、
  /// `segmentApplied`（文件就是这一首，CUE / 章节起止已截好，client 不再拼 EDL 段）。
  Future<LibraryMediaSource?> trackSource(LibraryMediaRequest request) async {
    final MusicTrackRow? row = await _publicTrack(_db, request.id);
    if (row == null || row.deletedAt != null) return null;
    if (unplayableReason(row) != null) return null;
    final int? cap = _bitrateCap(request.options);
    // 源本身就不超过上限（有损小码率）时不转：转了只会更差。
    final int? sourceKbps = row.bitrate == null
        ? null
        : (row.bitrate! / 1000).round();
    final int? kbps = cap != null && (sourceKbps == null || sourceKbps > cap)
        ? cap
        : null;
    final int? start = row.cueStartMs;
    final int? end = row.cueEndMs;
    final String version = '${row.fileMtimeAt}|${row.fileSize}';
    Map<String, Object?> info({required bool segment}) => <String, Object?>{
      'transcoded': kbps != null,
      if (kbps != null) 'codec': 'aac',
      if (kbps != null) 'bitrateKbps': kbps,
      'segmentApplied': segment,
    };
    Future<LibraryMediaSource> cut(MusicMaterializeInput input) async {
      try {
        final File f = await _materializer.materialize(
          input,
          startMs: start,
          endMs: end,
          bitrateKbps: kbps,
        );
        return LibraryMediaFile(f, info: info(segment: true));
      } on MusicMaterializeException catch (e) {
        throw LibraryMediaUnavailable(500, e.message);
      } on Exception catch (e) {
        throw LibraryMediaUnavailable(500, '$e');
      }
    }

    switch (musicHostTrackOrigin(row)) {
      case MusicHostTrackOrigin.localFile:
        final File f = File(rootRegistry.localPathOrEmpty(row.path));
        if (!await f.exists()) return null;
        // 下载要整首（CUE 虚拟曲目也截成单独的文件）；播放时整文件 + client 拼 EDL 段即可。
        final bool wantSegment =
            request.options[kMusicStreamOptionSegment] == true && start != null;
        if (kbps == null && !wantSegment) {
          return LibraryMediaFile(f, info: info(segment: false));
        }
        return cut(MusicFfmpegInput(f.path, version: version));
      case MusicHostTrackOrigin.networkSource:
        final ({Uri url, Map<String, String> headers})? up;
        try {
          up = await _networkSource!(row);
        } on Object catch (e) {
          throw LibraryMediaUnavailable(502, 'Source unreachable: $e');
        }
        if (up == null) {
          throw const LibraryMediaUnavailable(502, 'Source unavailable');
        }
        if (kbps == null &&
            !(request.options[kMusicStreamOptionSegment] == true &&
                start != null)) {
          return LibraryMediaUpstream(
            up.url,
            headers: up.headers,
            info: info(segment: false),
          );
        }
        return cut(
          MusicFfmpegInput(
            up.url.toString(),
            headers: up.headers,
            version: version,
          ),
        );
      case MusicHostTrackOrigin.discTitle:
        final String? input = _discTitleInput(
          rootRegistry.localPathOrEmpty(row.path),
        );
        if (input == null) return null;
        return cut(MusicFfmpegInput(input, version: version));
      case MusicHostTrackOrigin.cdda:
        return cut(
          MusicCddaInput(
            rootRegistry.localPathOrEmpty(row.path).substring('cdda://'.length),
            discId: row.albumUid ?? row.trackUid,
          ),
        );
    }
  }

  static int? _bitrateCap(Map<String, Object?> options) {
    final Object? v = options[kMusicStreamOptionMaxBitrate];
    if (v is! num) return null;
    final int k = v.toInt();
    // 不合理的值当没给（不让 client 把 host 拖去转 8 kbps）。
    return k >= 32 && k <= 1411 ? k : null;
  }

  /// 光盘标题曲目的 ffmpeg 输入：DVD → `dvdvideo` title 输入；BD → `.mpls` 本身（原盘适配器改写）。
  static String? _discTitleInput(String path) {
    if (isDvdTitlePath(path)) {
      final String? root = dvdDiscRootForTitlePath(path);
      final int? title = dvdTitleNumberForPath(path);
      if (root == null || title == null) return null;
      return encodeDvdTitleInput(
        DvdTitleInput(disc: musicDvdDemuxerSource(root), title: title),
      );
    }
    return path;
  }

  /// 统一流票 `musicVideo` 的「id → 文件」：host 本机能解析成文件的绑定（`local` 含蓝光 `.m2ts`、
  /// `anime_episode`）。YouTube 绑定没有 host 字节，不签票。
  Future<File?> videoFile(String videoId) async {
    final int? id = int.tryParse(videoId);
    if (id == null) return null;
    final FushiDatabase db = _db;
    final MusicVideoRow? row = await (db.select(
      db.musicVideos,
    )..where(($MusicVideosTable t) => t.id.equals(id))).getSingleOrNull();
    if (row == null || await _publicTrack(db, row.trackUid) == null) {
      return null;
    }
    return _videoRowFile(row);
  }

  /// MV 绑在哪首曲目上；没有这条为 null。
  Future<String?> videoTrackUid(String videoId) async {
    final int? id = int.tryParse(videoId);
    if (id == null) return null;
    final FushiDatabase db = _db;
    final MusicVideoRow? row = await (db.select(
      db.musicVideos,
    )..where(($MusicVideosTable t) => t.id.equals(id))).getSingleOrNull();
    return row?.trackUid;
  }

  Future<File?> _videoRowFile(MusicVideoRow row) async {
    switch (row.kind) {
      case MusicVideoKind.local:
        final File f = File(row.ref);
        return await f.exists() ? f : null;
      case MusicVideoKind.animeEpisode:
        final ({String bookUid, int episodeIndex})? ref =
            parseAnimeEpisodeMusicVideoRef(row.ref);
        if (ref == null) return null;
        final File? f = await (_animeEpisodeFile ?? _animeEpisode)(
          ref.bookUid,
          ref.episodeIndex,
        );
        return f != null && await f.exists() ? f : null;
      default:
        return null;
    }
  }

  /// 封面（[musicHostAlbumCoverRef] / [musicHostTrackCoverRef]）：专辑目录封面优先，没有再取代表
  /// 曲目的内嵌封面。都没有为 null。
  Future<MusicHostCover?> cover(String ref) async {
    final FushiDatabase db = _db;
    var (:String? albumUid, :String? trackUid, nsfw: _) =
        parseMusicHostCoverRef(ref);
    if (trackUid != null) {
      final MusicTrackRow? target = await _publicTrack(db, trackUid);
      if (target == null) return null;
      albumUid = target.albumUid;
    } else if (albumUid == null) {
      return null;
    }
    if (albumUid != null && await _hidden(db, _hiddenAlbums, albumUid)) {
      return null;
    }
    final MusicAlbumRow? album = albumUid == null
        ? null
        : await db.getMusicAlbum(albumUid);
    // 与 app 同一条规则（[loadMusicCoverSource]）：单曲保留自己的内嵌图，缺图时用专辑封面。
    final MusicTrackRow? track = trackUid == null
        ? null
        : await _publicTrack(db, trackUid);
    if (album?.coverTrackUid case final String uid) {
      if (await _hidden(db, _hiddenTracks, uid)) return null;
    }
    final MusicCoverSource pick = await loadMusicCoverSource(
      db,
      track: track,
      album: album,
    );
    final String? coverPath = pick.coverPath;
    if (coverPath != null && !_isRemoteCover(coverPath)) {
      final File f = File(coverPath);
      if (await f.exists()) return (file: f, bytes: null);
    }
    String? embeddedPath = pick.embeddedFromPath;
    if (embeddedPath == null && album != null) {
      // 老库专辑可能还没选定封面曲目：取第一首带内嵌封面的本机曲目。
      for (final MusicTrackRow t in await db.listMusicTracks(
        albumUid: album.albumUid,
      )) {
        if (t.hasEmbeddedCover &&
            musicHostTrackOrigin(t) == MusicHostTrackOrigin.localFile) {
          embeddedPath = rootRegistry.localPathOrEmpty(t.path);
          break;
        }
      }
    }
    if (embeddedPath == null || !_isLocalAudioPath(embeddedPath)) return null;
    final Uint8List? bytes = await _embeddedCover(embeddedPath);
    return bytes == null || bytes.isEmpty ? null : (file: null, bytes: bytes);
  }

  // ── 光盘与盘面图 ────────────────────────────────────────────────────────

  /// 「光盘」：从光盘添加的专辑 + 专辑目录里认得出盘面扫描图的专辑。按内容判的图还没判完时
  /// [RemoteMusicDiscs.pending] 为真，判完再问就有了。
  Future<RemoteMusicDiscs> discs() async {
    final List<MusicAlbumRow> albums = await _visibleAlbums();
    final ({Map<String, MusicHostDiscImage> found, bool pending}) art =
        await _findDiscArt(albums, await _db.listMusicTracks());
    return RemoteMusicDiscs(
      items: <RemoteMusicDisc>[
        for (final MusicAlbumRow a in albums)
          if (a.discUid != null || art.found.containsKey(a.albumUid))
            RemoteMusicDisc(
              albumId: a.albumUid,
              art: art.found[a.albumUid]?.stamp,
            ),
      ],
      pending: art.pending,
    );
  }

  /// 专辑的盘面图（长边不超过 [kMusicHostDiscArtLongEdge]）；没有 / 不公开为 null。
  Future<Uint8List?> discArt(String albumUid) async {
    final List<MusicAlbumRow> visible = await _visibleAlbums();
    final String? title = visible
        .where((MusicAlbumRow a) => a.albumUid == albumUid)
        .firstOrNull
        ?.title;
    if (title == null) return null;
    // 图只在同名的几个版本之间借（[shareMusicDiscArtAcrossVersions]），认这几张就够。
    final String key = musicAlbumTitleKey(title);
    final List<MusicAlbumRow> versions = <MusicAlbumRow>[
      for (final MusicAlbumRow a in visible)
        if (a.albumUid == albumUid || musicAlbumTitleKey(a.title) == key) a,
    ];
    final MusicHostDiscImage? image =
        (await _findDiscArt(versions, <MusicTrackRow>[
          for (final MusicAlbumRow a in versions)
            ...await _db.listMusicTracks(albumUid: a.albumUid),
        ])).found[albumUid];
    return image == null ? null : readMusicHostDiscImage(image);
  }

  /// 请求方看得见的专辑。
  Future<List<MusicAlbumRow>> _visibleAlbums() async {
    final FushiDatabase db = _db;
    final Set<String> hidden = await _ids(db, _hiddenAlbums);
    return <MusicAlbumRow>[
      for (final MusicAlbumRow a in await db.listMusicAlbums())
        if (!hidden.contains(a.albumUid)) a,
    ];
  }

  /// 在 [albums]（都看得见）里找盘面图；[tracks] 里看不见的曲目不算。
  Future<({Map<String, MusicHostDiscImage> found, bool pending})> _findDiscArt(
    List<MusicAlbumRow> albums,
    List<MusicTrackRow> tracks,
  ) async {
    final Set<String> hidden = await _ids(_db, _hiddenTracks);
    final Map<String, List<String>> paths = <String, List<String>>{};
    for (final MusicTrackRow t in tracks) {
      final String? album = t.albumUid;
      if (album == null || hidden.contains(t.trackUid)) continue;
      (paths[album] ??= <String>[]).add(rootRegistry.localPathOrEmpty(t.path));
    }
    return _discArt.find(<String, ({String title, List<String> trackPaths})>{
      for (final MusicAlbumRow a in albums)
        if (paths[a.albumUid] case final List<String> own)
          a.albumUid: (title: a.title, trackPaths: own),
    });
  }

  /// 视频库 bookUid + 集号 → 本机文件（[themeSongFilesOf] 展开播放列表，只留本机路径）。
  Future<File?> _animeEpisode(String bookUid, int episodeIndex) async {
    final VideoBookRow? row = await VideoBookRepository(
      _db,
    ).getByBookUid(bookUid);
    if (row == null) return null;
    for (final ({int index, String path}) f in themeSongFilesOf(row)) {
      if (f.index == episodeIndex) return File(f.path);
    }
    return null;
  }

  // ── 歌词 ────────────────────────────────────────────────────────────────

  /// host 上这首生效的歌词（引擎层，不联网）：库里的行按 [preferredMusicLyricRow]（用户手动指定 >
  /// sidecar > 内嵌 > 生成字幕 > 插件 > LRCLIB …）取；库里没有时现读同目录 sidecar 原文（客户端自己解析）。
  /// 都没有为 null（路由回 204）。
  Future<RemoteMusicLyrics?> lyrics(String trackUid) async {
    final FushiDatabase db = _db;
    final MusicTrackRow? track = await _publicTrack(db, trackUid);
    if (track == null || track.deletedAt != null) return null;
    final List<MusicLyricRow> rows = await (db.select(
      db.musicLyrics,
    )..where(($MusicLyricsTable l) => l.trackUid.equals(trackUid))).get();
    final MusicLyricRow? best = preferredMusicLyricRow(rows);
    if (best != null) {
      return RemoteMusicLyrics(
        source: best.source,
        format: best.format,
        raw: best.raw,
        offsetMs: best.offsetMs,
        timingQuality: best.timingQuality,
        isUserEdited: best.isUserEdited,
        updatedAt: best.updatedAt,
      );
    }
    // CUE 虚拟曲目与非本机文件没有 sidecar（与 `MusicLyricsTrackRef.readsLocalLyrics` 同口径）。
    if (track.cueStartMs != null ||
        musicHostTrackOrigin(track) != MusicHostTrackOrigin.localFile) {
      return null;
    }
    // 与 app 本机播放同一个本地歌词层：sidecar（含 UltraStar 头部识别）→ 文件内嵌。
    final LyricSidecarFile? side = (await _localLyrics.sidecars(
      rootRegistry.localPathOrEmpty(track.path),
    )).primary;
    if (side != null) {
      try {
        return RemoteMusicLyrics(
          source: MusicLyricsSource.sidecar,
          format: side.ext,
          raw: await File(side.path).readAsBytes(),
          updatedAt: _nowMs,
        );
      } on FileSystemException {
        // 读不了：往内嵌回落。
      }
    }
    final EmbeddedLyrics? emb;
    try {
      emb = await _localLyrics.bestEmbedded(
        rootRegistry.localPathOrEmpty(track.path),
        durationMs: track.durationMs,
      );
    } on Object {
      // 歌词原生库不可用 / 文件读不了：当作没有内嵌歌词。
      return null;
    }
    if (emb == null || emb.raw.isEmpty) return null;
    return RemoteMusicLyrics(
      source: MusicLyricsSource.embedded,
      format: emb.format,
      raw: emb.raw,
      updatedAt: _nowMs,
    );
  }

  /// 写回整首歌词偏移（design-imusic-q3）：改 [source] 那一行，按 [updatedAt] LWW——比库里旧的写入
  /// 不生效（另一台设备后调的为准）。返回生效后的偏移；这一行不存在时 null（404）。
  Future<int?> setLyricsOffset(
    String trackUid, {
    required String source,
    required int offsetMs,
    required int updatedAt,
  }) async {
    final FushiDatabase db = _db;
    return db.transaction(() async {
      final MusicLyricRow? row =
          await (db.select(db.musicLyrics)..where(
                ($MusicLyricsTable l) =>
                    l.trackUid.equals(trackUid) & l.source.equals(source),
              ))
              .getSingleOrNull();
      if (row == null || await _publicTrack(db, row.trackUid) == null) {
        return null;
      }
      if (updatedAt < row.updatedAt) return row.offsetMs;
      await (db.update(db.musicLyrics)..where(
            ($MusicLyricsTable l) =>
                l.trackUid.equals(trackUid) & l.source.equals(source),
          ))
          .write(
            MusicLyricsCompanion(
              offsetMs: Value<int>(offsetMs),
              updatedAt: Value<int>(updatedAt),
            ),
          );
      return offsetMs;
    });
  }

  /// 写回「换歌词来源」（design-imusic-q3）：客户端选定的一份写成 host 上的手动指定（`user` 行，
  /// `is_user_edited`）。原文由客户端按本机同一写法备好（TTML；ASS / SSA 原样），时间轴缓存留空，
  /// host 用到时现解析；换掉的那份留着可换回（[keepReplacedMusicLyrics]）。曲目不在库回 false。
  Future<bool> chooseLyrics(
    String trackUid, {
    required String format,
    required Uint8List raw,
    required int offsetMs,
  }) async {
    final FushiDatabase db = _db;
    final MusicTrackRow? track = await _publicTrack(db, trackUid);
    if (track == null || track.deletedAt != null) return false;
    final int now = _nowMs;
    await db.transaction(() async {
      await keepReplacedMusicLyrics(
        db,
        trackUid,
        format: format,
        raw: raw,
        nowMs: now,
      );
      await db
          .into(db.musicLyrics)
          .insertOnConflictUpdate(
            MusicLyricsCompanion(
              trackUid: Value<String>(trackUid),
              source: const Value<String>(MusicLyricsSource.user),
              format: Value<String>(format),
              raw: Value<Uint8List>(raw),
              timelineCache: const Value<Uint8List?>(null),
              timelineVersion: const Value<int>(0),
              isUserEdited: const Value<bool>(true),
              offsetMs: Value<int>(offsetMs),
              updatedAt: Value<int>(now),
            ),
          );
    });
    return true;
  }

  // ── MV ─────────────────────────────────────────────────────────────────

  /// 一首曲目在 host 上的 MV 绑定：`local` / `anime_episode` 只出解析得到文件的（文件不在、光盘没插
  /// 的不出）；`youtube` 带地址下发（design-imusic-q7），由客户端按自己的 YouTube 合规门取流。
  Future<List<RemoteMusicVideo>> videos(String trackUid) async {
    final FushiDatabase db = _db;
    if (await _publicTrack(db, trackUid) == null) {
      return const <RemoteMusicVideo>[];
    }
    final List<RemoteMusicVideo> out = <RemoteMusicVideo>[];
    for (final MusicVideoRow row in await db.listMusicVideos(trackUid)) {
      if (row.kind == MusicVideoKind.youtube) {
        out.add(_videoDto(row, youtubeRef: row.ref));
        continue;
      }
      if (await _videoRowFile(row) != null) out.add(_videoDto(row));
    }
    return out;
  }

  RemoteMusicVideo _videoDto(MusicVideoRow row, {String? youtubeRef}) =>
      RemoteMusicVideo(
        videoId: row.id,
        kind: row.kind,
        offsetMs: row.offsetMs,
        confidence: row.confidence,
        isUserBound: row.isUserBound,
        youtubeRef: youtubeRef,
        label: musicVideoRowLabel(row),
        updatedAt: row.updatedAt,
      );

  Future<MusicTrackRow> _liveTrack(String trackUid) async {
    final MusicTrackRow? t = await _publicTrack(_db, trackUid);
    if (t == null || t.deletedAt != null) {
      throw const MusicHostWriteError(404, 'Track not found');
    }
    return t;
  }

  /// 解绑这首的一条 MV（只认属于 [trackUid] 的绑定）。绑定不存在回 false。
  Future<bool> unbindVideo(String trackUid, int videoId) async {
    final FushiDatabase db = _db;
    final MusicVideoRow? row =
        await (db.select(db.musicVideos)..where(
              ($MusicVideosTable t) =>
                  t.id.equals(videoId) & t.trackUid.equals(trackUid),
            ))
            .getSingleOrNull();
    if (row == null || await _publicTrack(db, trackUid) == null) return false;
    await db.deleteMusicVideo(videoId);
    return true;
  }

  /// 写回 MV 对齐微调（design-imusic-q3），按 [updatedAt] LWW。绑定不存在回 null。
  Future<int?> setVideoOffset(
    int videoId, {
    required int offsetMs,
    required int updatedAt,
  }) async {
    final FushiDatabase db = _db;
    return db.transaction(() async {
      final MusicVideoRow? row =
          await (db.select(db.musicVideos)
                ..where(($MusicVideosTable t) => t.id.equals(videoId)))
              .getSingleOrNull();
      if (row == null || await _publicTrack(db, row.trackUid) == null) {
        return null;
      }
      if (updatedAt < row.updatedAt) return row.offsetMs;
      await (db.update(
        db.musicVideos,
      )..where(($MusicVideosTable t) => t.id.equals(videoId))).write(
        MusicVideosCompanion(
          offsetMs: Value<int>(offsetMs),
          updatedAt: Value<int>(updatedAt),
        ),
      );
      return offsetMs;
    });
  }

  // ── 歌单写回（design-imusic-q3：照合集，客户端的修改写回 host）───────────

  Future<RemoteMusicPlaylist> createPlaylist(
    String name, {
    List<String> trackUids = const <String>[],
  }) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) throw const MusicHostWriteError(400, 'empty name');
    final FushiDatabase db = _db;
    final List<String> uids = await _knownTrackUids(db, trackUids);
    final MusicPlaylistRow row = await db.createMusicPlaylist(
      trimmed,
      at: _nowMs,
      trackUids: uids,
    );
    return _playlistDto(row, uids.length);
  }

  Future<void> addToPlaylist(String playlistUid, List<String> trackUids) async {
    final FushiDatabase db = _db;
    await _editablePlaylist(db, playlistUid);
    final List<String> uids = await _knownTrackUids(db, trackUids);
    if (uids.isEmpty) return;
    await db.addMusicPlaylistEntries(playlistUid, uids, at: _nowMs);
  }

  Future<void> removeFromPlaylist(
    String playlistUid,
    List<String> entryIds,
  ) async {
    final FushiDatabase db = _db;
    await _editablePlaylist(db, playlistUid);
    await db.removeMusicPlaylistEntries(playlistUid, <int>[
      for (final String id in entryIds) ?int.tryParse(id),
    ], at: _nowMs);
  }

  Future<void> movePlaylistEntry(
    String playlistUid,
    String entryId,
    int newIndex,
  ) async {
    final FushiDatabase db = _db;
    await _editablePlaylist(db, playlistUid);
    final int? id = int.tryParse(entryId);
    final List<int> order = <int>[
      for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
        playlistUid,
      ))
        e.id,
    ];
    if (id == null || !order.remove(id)) {
      throw const MusicHostWriteError(404, 'entry not found');
    }
    order.insert(newIndex.clamp(0, order.length), id);
    await db.reorderMusicPlaylist(playlistUid, order, at: _nowMs);
  }

  Future<void> renamePlaylist(String playlistUid, String name) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) throw const MusicHostWriteError(400, 'empty name');
    final FushiDatabase db = _db;
    await _editablePlaylist(db, playlistUid, allowSmart: true);
    await db.renameMusicPlaylist(playlistUid, trimmed, at: _nowMs);
  }

  Future<void> deletePlaylist(String playlistUid) async {
    final FushiDatabase db = _db;
    await _editablePlaylist(db, playlistUid, allowSmart: true);
    await db.deleteMusicPlaylist(playlistUid, at: _nowMs);
  }

  Future<MusicPlaylistRow> _editablePlaylist(
    FushiDatabase db,
    String playlistUid, {
    bool allowSmart = false,
  }) async {
    final MusicPlaylistRow? row = await db.getMusicPlaylist(playlistUid);
    if (row == null || await _hidden(db, _hiddenPlaylists, playlistUid)) {
      throw const MusicHostWriteError(404, 'playlist not found');
    }
    if (!allowSmart && row.rulesJson != null) {
      throw const MusicHostWriteError(409, 'smart playlist');
    }
    return row;
  }

  /// 只收 host 曲库里在的曲目（客户端不能借歌单往 host 里塞 host 不认识的 uid）。
  Future<List<String>> _knownTrackUids(
    FushiDatabase db,
    List<String> trackUids,
  ) async {
    final Map<String, MusicTrackRow> rows = await db.listMusicTracksByUid(
      trackUids,
    );
    final Set<String> hidden = await _ids(db, _hiddenTracks);
    return <String>[
      for (final String uid in trackUids)
        if (!hidden.contains(uid))
          if (rows[uid] case final MusicTrackRow t when t.deletedAt == null)
            uid,
    ];
  }

  // ── 内部 ────────────────────────────────────────────────────────────────

  Future<List<RemoteMusicTrack>> _tracksDto(
    FushiDatabase db,
    List<MusicTrackRow> rows, {
    Map<String, MusicAlbumRow>? albums,
    Map<String, List<String>> artists = const <String, List<String>>{},
  }) async {
    if (rows.isEmpty) return const <RemoteMusicTrack>[];
    final Map<String, MusicAlbumRow> albumRows = <String, MusicAlbumRow>{
      ...?albums,
    };
    for (final String uid in <String>{
      for (final MusicTrackRow t in rows) ?t.albumUid,
    }) {
      if (albumRows.containsKey(uid)) continue;
      final MusicAlbumRow? a = await db.getMusicAlbum(uid);
      if (a != null) albumRows[uid] = a;
    }
    final Set<String> nsfw = await db.nsfwEntryKeys(TagHostKind.musicAlbum);
    final Set<String> withVideos = await _tracksWithVideos(db, <String>[
      for (final MusicTrackRow t in rows) t.trackUid,
    ]);
    return <RemoteMusicTrack>[
      for (final MusicTrackRow t in rows)
        _trackDto(
          t,
          t.albumUid == null ? null : albumRows[t.albumUid],
          hasVideos: withVideos.contains(t.trackUid),
          artistIds: artists[t.trackUid] ?? const <String>[],
          nsfw: nsfw.contains(t.albumUid),
        ),
    ];
  }

  RemoteMusicTrack _trackDto(
    MusicTrackRow t,
    MusicAlbumRow? album, {
    required bool hasVideos,
    required List<String> artistIds,
    required bool nsfw,
  }) {
    final String ext = p
        .extension(rootRegistry.localPathOrEmpty(t.path))
        .replaceFirst('.', '')
        .toLowerCase();
    return RemoteMusicTrack(
      id: t.trackUid,
      title: t.title,
      artist: t.artistCredit,
      album: album?.title,
      albumId: t.albumUid,
      discNo: t.discNo,
      trackNo: t.trackNo,
      durationMs: t.durationMs,
      container: ext.isEmpty ? null : ext,
      codec: t.codec,
      bitrateKbps: t.bitrate == null ? null : (t.bitrate! / 1000).round(),
      sampleRate: t.sampleRate,
      bitDepth: t.bitDepth,
      channels: t.channels,
      sizeBytes: t.cueStartMs == null ? t.fileSize : null,
      coverRef: t.albumUid != null
          ? musicHostAlbumCoverRef(t.albumUid!)
          : (t.hasEmbeddedCover ? musicHostTrackCoverRef(t.trackUid) : null),
      cueStartMs: t.cueStartMs,
      cueEndMs: t.cueEndMs,
      isVideo: kMusicVideoExtensions.contains(ext),
      unplayableReason: unplayableReason(t),
      hasVideos: hasVideos,
      updatedAt: t.fileMtimeAt,
      artistIds: artistIds,
      nsfw: nsfw,
    );
  }

  Future<Set<String>> _tracksWithVideos(
    FushiDatabase db,
    List<String> trackUids,
  ) async {
    final Set<String> out = <String>{};
    for (int i = 0; i < trackUids.length; i += 500) {
      final List<String> chunk = trackUids.sublist(
        i,
        i + 500 > trackUids.length ? trackUids.length : i + 500,
      );
      final List<MusicVideoRow> rows = await (db.select(
        db.musicVideos,
      )..where(($MusicVideosTable t) => t.trackUid.isIn(chunk))).get();
      out.addAll(<String>[for (final MusicVideoRow r in rows) r.trackUid]);
    }
    return out;
  }

  Future<Map<String, _AlbumAgg>> _albumAggregates(FushiDatabase db) async {
    final Set<ResultSetImplementation<dynamic, dynamic>> tables =
        <ResultSetImplementation<dynamic, dynamic>>{
          db.musicTracks,
          db.musicTrackCredits,
        };
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT album_uid, COUNT(*) AS n, SUM(duration_ms) AS dur, '
          'MAX(year) AS year FROM music_tracks WHERE deleted_at IS NULL '
          'AND album_uid IS NOT NULL GROUP BY album_uid',
          readsFrom: tables,
        )
        .get();
    // 专辑艺人：该专辑任一在库曲目上 role = album_artist 的署名（按 ord 取第一个）。
    final List<QueryRow> credits = await db
        .customSelect(
          'SELECT t.album_uid AS album_uid, c.artist_uid AS artist_uid '
          'FROM music_track_credits c JOIN music_tracks t '
          'ON t.track_uid = c.track_uid WHERE t.deleted_at IS NULL '
          "AND t.album_uid IS NOT NULL AND c.role = 'album_artist' "
          'ORDER BY t.album_uid, c.ord',
          readsFrom: tables,
        )
        .get();
    final Map<String, String> albumArtist = <String, String>{};
    for (final QueryRow r in credits) {
      albumArtist.putIfAbsent(
        r.read<String>('album_uid'),
        () => r.read<String>('artist_uid'),
      );
    }
    return <String, _AlbumAgg>{
      for (final QueryRow r in rows)
        r.read<String>('album_uid'): _AlbumAgg(
          count: r.read<int>('n'),
          durationMs: r.readNullable<int>('dur'),
          year: r.readNullable<int>('year'),
          albumArtistUid: albumArtist[r.read<String>('album_uid')],
        ),
    };
  }

  Future<Map<String, int>> _artistAlbumCounts(FushiDatabase db) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT c.artist_uid AS artist_uid, '
          'COUNT(DISTINCT t.album_uid) AS n FROM music_track_credits c '
          'JOIN music_tracks t ON t.track_uid = c.track_uid '
          'WHERE t.deleted_at IS NULL AND t.track_uid NOT IN ($_hiddenTracks) '
          "AND c.role IN ('artist', 'album_artist') GROUP BY c.artist_uid",
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            db.musicTracks,
            db.musicTrackCredits,
          },
        )
        .get();
    return <String, int>{
      for (final QueryRow r in rows)
        r.read<String>('artist_uid'): r.read<int>('n'),
    };
  }

  static RemoteMusicPage<T> _page<T>(List<T> all, int offset, int limit) {
    final int start = offset.clamp(0, all.length);
    final int size = limit.clamp(1, kRemoteMusicPageLimit);
    final int end = (start + size).clamp(0, all.length);
    return RemoteMusicPage<T>(
      items: all.sublist(start, end),
      nextOffset: end < all.length ? end : null,
      total: all.length,
    );
  }

  static RemoteMusicTrack _withEntry(RemoteMusicTrack t, String entryId) =>
      RemoteMusicTrack(
        id: t.id,
        title: t.title,
        artist: t.artist,
        album: t.album,
        albumId: t.albumId,
        discNo: t.discNo,
        trackNo: t.trackNo,
        durationMs: t.durationMs,
        container: t.container,
        codec: t.codec,
        bitrateKbps: t.bitrateKbps,
        sampleRate: t.sampleRate,
        bitDepth: t.bitDepth,
        channels: t.channels,
        sizeBytes: t.sizeBytes,
        coverRef: t.coverRef,
        playlistEntryId: entryId,
        cueStartMs: t.cueStartMs,
        cueEndMs: t.cueEndMs,
        isVideo: t.isVideo,
        unplayableReason: t.unplayableReason,
        hasVideos: t.hasVideos,
        updatedAt: t.updatedAt,
        artistIds: t.artistIds,
        nsfw: t.nsfw,
      );

  static int _trackOrder(MusicTrackRow a, MusicTrackRow b) {
    final int d = (a.discNo ?? 0).compareTo(b.discNo ?? 0);
    if (d != 0) return d;
    final int n = (a.trackNo ?? 1 << 20).compareTo(b.trackNo ?? 1 << 20);
    return n != 0 ? n : a.title.compareTo(b.title);
  }

  static int _cmp(String a, String b, {int Function()? then}) {
    final int c = a.toLowerCase().compareTo(b.toLowerCase());
    return c != 0 || then == null ? c : then();
  }

  static int? _yearOf(String? releaseDate) =>
      releaseDate == null || releaseDate.length < 4
      ? null
      : int.tryParse(releaseDate.substring(0, 4));
}

class _AlbumAgg {
  const _AlbumAgg({
    required this.count,
    this.durationMs,
    this.year,
    this.albumArtistUid,
  });

  final int count;
  final int? durationMs;
  final int? year;
  final String? albumArtistUid;
}

bool _isRemoteCover(String path) =>
    path.startsWith('http://') || path.startsWith('https://');

/// 本机音频文件路径（不是 `scheme://` 形式的网络来源 / 插件路径）。
bool _isLocalAudioPath(String path) =>
    !RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]+://').hasMatch(path);

/// MV 绑定在列表里显示的名字：本机文件名 / YouTube 视频 id / 其余原样（与 app 曲目详情同一规则）。
String musicVideoRowLabel(MusicVideoRow row) => switch (row.kind) {
  MusicVideoKind.local => p.basename(row.ref),
  MusicVideoKind.youtube => youtubeVideoIdOrNull(row.ref) ?? row.ref,
  _ => row.ref,
};

/// 曲目字节从哪来。
enum MusicHostTrackOrigin { localFile, networkSource, discTitle, cdda }

/// 按路径判曲目来源：`cdda://` 整盘、光盘 title 身份路径、网络来源（有 sourceId 的远程地址）、本机文件。
MusicHostTrackOrigin musicHostTrackOrigin(MusicTrackRow t) {
  final String lower = rootRegistry.localPathOrEmpty(t.path).toLowerCase();
  if (lower.startsWith('cdda://')) return MusicHostTrackOrigin.cdda;
  if (isMusicDiscTitlePath(rootRegistry.localPathOrEmpty(t.path))) {
    return MusicHostTrackOrigin.discTitle;
  }
  if (t.sourceId != null &&
      (lower.startsWith('sftp://') ||
          lower.startsWith('https://') ||
          lower.startsWith('http://'))) {
    return MusicHostTrackOrigin.networkSource;
  }
  return MusicHostTrackOrigin.localFile;
}

/// 内嵌封面（读整个文件头里的图片块，放后台 isolate）。没有封面 / 读不出来时
/// [readMusicEmbeddedCover] 回 null；`fushi_music` 是硬依赖，加载失败照样抛给调用方。
Future<Uint8List?> _readEmbeddedCover(String audioPath) =>
    runIsolateWithRoots(() => readMusicEmbeddedCover(audioPath));

/// 远程 MV 匹配 / 绑定（design-imusic-q9）：只有装了匹配器的 host 才有这个对象
/// （[EngineMusicLibraryHost.videoMatching]）。
final class MusicHostVideoMatching {
  MusicHostVideoMatching._(this._host, this._matcher);

  final EngineMusicLibraryHost _host;
  final MusicHostVideoMatcher _matcher;

  /// 请 host 重新找本机 MV。回这次绑上的个数。
  Future<int> rematch(String trackUid) async {
    await _host._liveTrack(trackUid);
    return _matcher.rematch(trackUid);
  }

  /// host 给的待确认 MV 候选。
  Future<List<RemoteMusicVideoCandidate>> candidates(
    String trackUid,
    String source,
  ) async {
    if (source != RemoteMusicVideoCandidateSource.anime &&
        source != RemoteMusicVideoCandidateSource.online) {
      throw const MusicHostWriteError(400, 'Unknown candidate source');
    }
    await _host._liveTrack(trackUid);
    return _matcher.candidates(trackUid, source);
  }

  /// 客户端选定的候选绑到这首（用户确认绑定）。回绑定后的列表。
  Future<List<RemoteMusicVideo>> bind(
    String trackUid,
    RemoteMusicVideoCandidate candidate,
  ) async {
    await _host._liveTrack(trackUid);
    await _matcher.bind(trackUid, candidate);
    return _host.videos(trackUid);
  }
}

final class MusicReadLease {
  MusicReadLease._(this._host, this._connection, this._credential);
  final EngineMusicLibraryHost _host;
  final FushiDatabase _connection;
  final MediaLockCredential _credential;

  Future<bool> valid() async =>
      identical(_host._database(), _connection) &&
      await _connection.mediaLockCredential() == _credential &&
      identical(_host._database(), _connection);

  /// 仅路由层在只读 GET / HEAD、流票解析时取得独立视图，不切换共享 host。
  Future<EngineMusicLibraryHost?> readView() async {
    if (!await valid()) return null;
    return EngineMusicLibraryHost(
      database: () =>
          identical(_host._database(), _connection) ? _connection : null,
      animeEpisodeFile: _host._animeEpisodeFile,
      embeddedCover: _host._embeddedCover,
      networkSource: _host._networkSource,
      materializer: _host._materializer,
      cddaSupported: _host._cddaSupported,
      localLyrics: _host._localLyrics,
      discArt: _host._discArt,
      now: _host._now,
    ).._authorizedRead = true;
  }
}
