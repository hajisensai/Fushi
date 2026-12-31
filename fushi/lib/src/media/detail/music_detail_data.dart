/// 音乐详情页（专辑 / 歌单 / 单曲）的派生数据：收听记录、同艺人的其他专辑、哪些曲目
/// 有歌词、文件大小与位置。只读库，不联网、不写库。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart'
    show MusicLyricsSource, kMusicLyricsNoneFormat;
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show musicAlbumEmbeddedCoverPath;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/stats/stat_window.dart';

/// 「收听记录」卡的数据。
@immutable
class MusicListeningStats {
  const MusicListeningStats({
    required this.totalMs,
    required this.plays,
    required this.completed,
    required this.lastPlayedKey,
    required this.isLastPlayedToday,
    required this.dayKeys,
    required this.dayMs,
  });

  final int totalMs;
  final int plays;
  final int completed;

  /// 最近一次播放的统计日（`yyyy-MM-dd`）。
  final String lastPlayedKey;
  final bool isLastPlayedToday;

  /// 最近 14 个统计日，升序；[dayMs] 与它等长。
  final List<String> dayKeys;
  final List<int> dayMs;
}

/// 读 [trackUids] 的收听记录；一次都没放过为 null。
Future<MusicListeningStats?> loadMusicListeningStats(
  FushiDatabase db,
  Set<String> trackUids, {
  DateTime? now,
}) async {
  if (trackUids.isEmpty) return null;
  final ({int completed, int? lastStartedAt, int listenedMs, int plays}) total =
      await db.musicListeningTotals(trackUids);
  final int? last = total.lastStartedAt;
  if (last == null) return null;
  final StatCalendar calendar = await db.resolveActiveStatCalendar();
  final StatWindow window = StatWindow(now ?? DateTime.now(), calendar);
  final List<String> dayKeys = window.lastDayKeys(14);
  final Map<String, int> byDay = <String, int>{};
  // 统计日的起点不早于同名日历日的午夜，从那里取就不会漏。
  for (final ({int listenedMs, int startedAt}) e
      in await db.listMusicListeningSince(
        trackUids,
        sinceMs: DateTime.parse(dayKeys.first).millisecondsSinceEpoch,
      )) {
    final String key = calendar.dateKeyOf(
      DateTime.fromMillisecondsSinceEpoch(e.startedAt),
    );
    byDay[key] = (byDay[key] ?? 0) + e.listenedMs;
  }
  final String lastKey = calendar.dateKeyOf(
    DateTime.fromMillisecondsSinceEpoch(last),
  );
  return MusicListeningStats(
    totalMs: total.listenedMs,
    plays: total.plays,
    completed: total.completed,
    lastPlayedKey: lastKey,
    isLastPlayedToday: window.isToday(lastKey),
    dayKeys: dayKeys,
    dayMs: <int>[for (final String k in dayKeys) byDay[k] ?? 0],
  );
}

/// 一批曲目的收听记录，跟着播放流更新（在本页听完一首，卡片上的数就变）。
class MusicListeningStatsWatch extends ChangeNotifier {
  MusicListeningStatsWatch(this._db) {
    _updates = MusicLibraryProjection.of(_db)
        .deltas()
        .where((MusicLibraryDelta? d) => d == null || d.playEventsChanged)
        .listen((MusicLibraryDelta? _) => unawaited(_load()));
  }

  final FushiDatabase _db;
  late final StreamSubscription<MusicLibraryDelta?> _updates;
  Set<String> _uids = const <String>{};
  int _generation = 0;
  bool _disposed = false;

  MusicListeningStats? get stats => _stats;
  MusicListeningStats? _stats;

  /// 有没有收听记录。页面只跟它重建（卡片出现 / 消失）；数字变了由卡片自己刷新，
  /// 听一首歌不该把整页重建一遍。
  ValueListenable<bool> get hasStats => _hasStats;
  final ValueNotifier<bool> _hasStats = ValueNotifier<bool>(false);

  /// 换成看 [trackUids]；同一批不重读。
  void watch(Set<String> trackUids) {
    if (setEquals(trackUids, _uids)) return;
    _uids = trackUids;
    unawaited(_load());
  }

  Future<void> _load() async {
    final int generation = ++_generation;
    final MusicListeningStats? next = await loadMusicListeningStats(_db, _uids);
    if (_disposed || generation != _generation) return;
    _stats = next;
    _hasStats.value = next != null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_updates.cancel());
    _hasStats.dispose();
    super.dispose();
  }
}

/// 「XX 的其他专辑」。
@immutable
class MusicMoreAlbums {
  const MusicMoreAlbums({
    required this.artist,
    required this.albums,
    required this.embeddedCovers,
    required this.artistInLibrary,
  });

  final String artist;
  final List<MusicAlbumRow> albums;

  /// 没有目录封面的专辑 → 有内嵌封面的那首的路径。
  final Map<String, String> embeddedCovers;

  /// 艺人表里有这个名字（「查看全部」打得开艺人页）。
  final bool artistInLibrary;
}

/// 横排最多几张；再多去艺人页看。
const int kMusicMoreAlbumsLimit = 12;

/// 与 [album] 同一专辑艺人的其他专辑，新的在前；没有为 null。合辑（Various Artists）
/// 之间没有关系，不列。
Future<MusicMoreAlbums?> loadMusicMoreAlbums(
  FushiDatabase db,
  MusicAlbumRow album,
  MediaVisibility visibility,
) async {
  final String artist = album.albumArtistCredit?.trim() ?? '';
  if (artist.isEmpty || artist.toLowerCase() == 'various artists') return null;
  final List<MusicAlbumRow> albums =
      <MusicAlbumRow>[
        for (final MusicAlbumRow a in await db.listMusicAlbums())
          if (a.albumUid != album.albumUid &&
              a.albumArtistCredit?.trim() == artist &&
              !visibility.hidesMusicAlbum(a.albumUid))
            a,
      ]..sort(
        (MusicAlbumRow a, MusicAlbumRow b) =>
            (b.releaseDate ?? '').compareTo(a.releaseDate ?? ''),
      );
  if (albums.isEmpty) return null;
  final List<MusicAlbumRow> shown = albums
      .take(kMusicMoreAlbumsLimit)
      .toList(growable: false);
  final Map<String, String> embedded = <String, String>{};
  for (final MusicAlbumRow a in shown) {
    if (a.coverPath != null) continue;
    final String? path = await musicAlbumEmbeddedCoverPath(db, a);
    if (path != null) embedded[a.albumUid] = path;
  }
  final String folded = artist.toLowerCase();
  return MusicMoreAlbums(
    artist: artist,
    albums: shown,
    embeddedCovers: embedded,
    artistInLibrary: (await db.listMusicArtists()).any(
      (MusicArtistRow a) => a.name.toLowerCase() == folded,
    ),
  );
}

/// [trackUids] 里已经有歌词的曲目。
Future<Set<String>> loadMusicTracksWithLyrics(
  FushiDatabase db,
  Iterable<String> trackUids,
) => db.musicTracksWithLyrics(
  trackUids,
  noneFormat: kMusicLyricsNoneFormat,
  previousSource: MusicLyricsSource.userPrevious,
);

final RegExp _uriScheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]+://');

/// 曲目文件的总大小与所在文件夹。只算本机文件；整轨 CUE 的几首共用一个文件，只算一次。
/// 不在同一个文件夹时 [folder] 是它们共同的上级；没有共同上级（跨盘）为 null。
({int bytes, String? folder}) musicTrackFiles(Iterable<MusicTrackRow> tracks) {
  final Map<String, int> sizes = <String, int>{
    for (final MusicTrackRow t in tracks)
      if (rootRegistry.localPathOrEmpty(t.path) case final String path
          when path.isNotEmpty && !_uriScheme.hasMatch(path))
        path: t.fileSize,
  };
  List<String>? common;
  for (final String path in sizes.keys) {
    final List<String> parts = p.split(p.dirname(path));
    final List<String>? previous = common;
    if (previous == null) {
      common = parts;
      continue;
    }
    int n = 0;
    while (n < previous.length && n < parts.length && previous[n] == parts[n]) {
      n++;
    }
    common = previous.sublist(0, n);
  }
  // 只剩盘符 / 根目录等于没说。
  return (
    bytes: sizes.values.fold(0, (int a, int b) => a + b),
    folder: common == null || common.length < 2 ? null : p.joinAll(common),
  );
}
