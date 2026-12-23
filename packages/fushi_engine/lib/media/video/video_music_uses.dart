/// 音乐库此刻用着哪些视频文件、原盘、视频条目——删视频原件前的护栏
/// （`video_archive.dart`）。「谁在用」只在这里查一次，两类引用都算：
///
/// - 曲目本身（`music_tracks.path`）：原盘章节导成的曲目指着 `.mpls` / DVD 虚拟标题，`.mp4`
///   曲目就是视频文件；
/// - MV 绑定（`music_videos`）：`local` 指着本机视频文件，同发布的原盘会把
///   `BDMV/STREAM/*.m2ts` 直接绑成某首歌的 MV（后台自动匹配也写）；`anime_episode` 指着
///   视频库的一集。
///
/// 用户「从音乐库移除」的曲目（`hidden_at`）不算；只是文件暂时找不到的（`deleted_at`）仍算。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/media_extensions.dart' show kVideoExtensions;
import 'package:fushi_engine/media/music/metadata/music_video_match.dart'
    show MusicVideoKind, parseAnimeEpisodeMusicVideoRef;
import 'package:fushi_engine/media/video/disc/disc_streams.dart';
import 'package:fushi_engine/media/video/video_originals.dart';

/// 见库文档。值都是曲目 uid 集合。
class MusicLibraryVideoUses {
  MusicLibraryVideoUses._();

  /// 直接用着的文件（`platformPathKey`）。
  final Map<String, Set<String>> _files = <String, Set<String>>{};

  /// 用着整张盘的标题（[discUnitKey]）：盘上任何码流都可能是它的。
  final Map<String, Set<String>> _discTitles = <String, Set<String>>{};

  /// 用着盘上某个码流文件（[discUnitKey]）。
  final Map<String, Set<String>> _discStreams = <String, Set<String>>{};

  /// 用着视频库的条目（bookUid）。
  final Map<String, Set<String>> _entries = <String, Set<String>>{};

  static Future<MusicLibraryVideoUses> load(FushiDatabase db) async {
    final MusicLibraryVideoUses out = MusicLibraryVideoUses._();
    final $MusicTracksTable tracks = db.musicTracks;
    for (final TypedResult row
        in await (db.selectOnly(tracks)
              ..addColumns(<Expression<Object>>[tracks.trackUid, tracks.path])
              ..where(tracks.hiddenAt.isNull()))
            .get()) {
      final StoredPath? stored = row.readWithConverter<StoredPath?, String>(
        tracks.path,
      );
      // 先看扩展名再换算成本机路径：曲库绝大多数行是纯音频，与视频无关。
      if (stored == null || !_videoLike(storedPathNamingText(stored))) continue;
      await out._addPath(
        rootRegistry.tryResolve(stored),
        row.read(tracks.trackUid)!,
      );
    }
    final $MusicVideosTable videos = db.musicVideos;
    for (final TypedResult row
        in await (db.selectOnly(videos).join(<Join<HasResultSet, dynamic>>[
                innerJoin(tracks, tracks.trackUid.equalsExp(videos.trackUid)),
              ])
              ..addColumns(<Expression<Object>>[
                videos.trackUid,
                videos.kind,
                videos.ref,
              ])
              ..where(
                tracks.hiddenAt.isNull() &
                    videos.kind.isIn(const <String>[
                      MusicVideoKind.local,
                      MusicVideoKind.animeEpisode,
                    ]),
              ))
            .get()) {
      final String trackUid = row.read(videos.trackUid)!;
      final String ref = row.read(videos.ref)!;
      if (ref.isEmpty) continue;
      if (row.read(videos.kind) == MusicVideoKind.animeEpisode) {
        if (parseAnimeEpisodeMusicVideoRef(ref) case (
          :final String bookUid,
          episodeIndex: _,
        )) {
          _add(out._entries, bookUid, trackUid);
        }
        continue;
      }
      // 绑定时写的是本机路径，v183 迁移过的是逻辑路径文本：两种都先认成 StoredPath。
      await out._addPath(
        rootRegistry.tryResolve(rootRegistry.toStored(ref)),
        trackUid,
      );
    }
    return out;
  }

  static bool _videoLike(String path) {
    final String ext = p.extension(path).toLowerCase();
    return kVideoExtensions.contains(ext) ||
        const <String>{'.mpls', '.dvdtitle', '.iso'}.contains(ext);
  }

  static void _add(Map<String, Set<String>> to, String key, String trackUid) =>
      (to[key] ??= <String>{}).add(trackUid);

  Future<void> _addPath(String? path, String trackUid) async {
    if (path == null || path.isEmpty) return;
    if (discUnitForMemberPath(path) case final DiscUnit disc) {
      _add(_discTitles, discUnitKey(disc), trackUid);
      final ResolvedPathIdentity realDisc = await resolveDiscUnitRealKey(disc);
      if (realDisc.key case final String realKey) {
        _add(_discTitles, realKey, trackUid);
      }
      return;
    }
    _add(_files, platformPathKey(path), trackUid);
    final ResolvedPathIdentity realFile = await resolveRealPathIdentity(path);
    if (realFile.key case final String realKey) {
      _add(_files, realKey, trackUid);
    }
    if (discUnitForStreamFilePath(path) case final DiscUnit disc) {
      _add(_discStreams, discUnitKey(disc), trackUid);
      final ResolvedPathIdentity realDisc = await resolveDiscUnitRealKey(disc);
      if (realDisc.key case final String realKey) {
        _add(_discStreams, realKey, trackUid);
      }
    }
  }

  /// 删掉 [bookUid] 这一行的原件（[originals]）会让哪些曲目失去文件或 MV。
  /// 可选传入已解析的真实物理路径键，避免同一文件/原盘经别名路径入库时漏判（BUG-6384）。
  Set<String> tracksUsing(
    String bookUid,
    VideoOriginals originals, {
    Iterable<String> titleDiscKeys = const <String>[],
    Iterable<String> discKeys = const <String>[],
    Iterable<String> fileKeys = const <String>[],
  }) => <String>{
    ...?_entries[bookUid],
    for (final String path in originals.files)
      ...?_files[platformPathKey(path)],
    for (final String key in fileKeys) ...?_files[key],
    for (final String disc in originals.titleDiscs.keys) ...?_discStreams[disc],
    for (final String disc in titleDiscKeys) ...?_discStreams[disc],
    for (final String disc in originals.discKeys) ...?_discTitles[disc],
    for (final String disc in discKeys) ...?_discTitles[disc],
  };
}
