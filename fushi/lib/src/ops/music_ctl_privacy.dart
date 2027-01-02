import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart'
    show musicLyricsTrackRefOf;
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart'
    show MusicLyricsTrackRef;
import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/music/music_player_engine.dart'
    show MusicPlayerEngine;
import 'package:fushi/src/media/music/music_remote_tracks.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/models/music_host.dart' show MusicHost;
import 'package:fushi/src/ops/ctl_library_lookup.dart';

// 控制通道 / AI 看得见哪些音乐：与书、视频同一份判据（[MediaVisibility]，app 里解锁后本次
// 会话都看得见；拍板 design-ctl-lock-session）。这里只放音乐域共用的取法，不另立口径。

Future<MusicTrackRow> requireCtlMusicTrack(FushiDatabase db, CtlCall call) =>
    CtlLibraryLookup(db).requireMusicTrack(call.params['uid'] ?? '');

/// 控制通道 / AI 按 uid 解析出的可播放曲目（本地曲库、当前播放队列或已入库远程曲目）。
typedef CtlMusicPlayableTrack = ({
  MusicLyricsTrackRef lyricsRef,
  String? albumUid,
  bool isLocalLibraryTrack,
});

/// 正在播放与队列里的曲目（音乐会话还没建时返回空表，不为此拉起 libmpv）。
List<MusicPlayItem> ctlMusicPlayingTracks(MusicHost host) {
  final MusicPlayerEngine? engine = host.musicSessionIfStarted?.engine;
  if (engine == null) return const <MusicPlayItem>[];
  return <MusicPlayItem>[?engine.current, ...engine.queue];
}

/// 控制通道的本地曲目行 → 歌词服务要的曲目信息（与界面同一口径：没有曲目艺人时用专辑艺人）。
Future<MusicLyricsTrackRef> ctlMusicLyricsTrackRef(
  FushiDatabase db,
  MusicTrackRow track,
) async {
  final MusicAlbumRow? album = track.albumUid == null
      ? null
      : await db.getMusicAlbum(track.albumUid!);
  return MusicLyricsTrackRef(
    trackUid: track.trackUid,
    path: rootRegistry.localPathOrEmpty(track.path),
    title: track.title,
    artist: track.artistCredit ?? album?.albumArtistCredit,
    album: album?.title,
    durationMs: track.durationMs,
    cueStartMs: track.cueStartMs,
  );
}

/// 控制通道 / AI 看得见队列里的哪一条播放项（`music now` 队列过滤与按 uid 解析共用）。
///
/// - 凭别的设备的口令临时放的（临时授权 / 借用插件）：不给控制通道 / AI 看；
/// - 上锁曲目、上锁专辑、上锁插件的曲目不给看；
/// - 远程占位路径（插件 / YouTube / 互联 host）受平台合规门约束；
/// - 服务器曲目（[MusicPlayItem.serverTrack] 非空）可见；
/// - 其余本地文件曲目由 [isVisibleLocal] 决定（必须已在本地曲库中验过未删除且未上锁）。
bool ctlMusicPlayItemVisible(
  MusicPlayItem item, {
  required MediaVisibility visibility,
  bool? remoteAvailable,
  bool isVisibleLocal = false,
}) {
  if (!MusicTrackPrivacy.pathMayLeaveTrace(item.path)) return false;
  if (visibility.hidesMusicTrack(item.trackUid) ||
      (item.albumUid != null && visibility.hidesMusicAlbum(item.albumUid!))) {
    return false;
  }
  final MusicRemoteIdentity? remote = musicRemoteIdentityOfPath(item.path);
  if (remote != null) {
    if (!musicRemoteKindAvailable(
      remote.kind,
      online: remoteAvailable ?? musicRemoteTracksAvailable,
    )) {
      return false;
    }
    return remote.kind != MusicRemoteTrackKind.plugin ||
        !visibility.hidesMusicPlugin(remote.sourceKey);
  }
  if (item.serverTrack != null) return true;
  return isVisibleLocal;
}

/// 控制通道 / AI 按 uid 解析一首曲目（支持歌词 / 歌词动画主题等不限于本地文件的操作）：
/// 1. 本地曲库（[CtlLibraryLookup.musicTrack]：已判删除、曲目 / 专辑 / 来源锁）；
/// 2. 当前播放项 / 队列里的远程 / 服务器曲目（[playingTracks]，与 `music now` 同口径判可见性；
///    本地文件曲目仍只认第 1 步，不绕过删除或来源锁）；
/// 3. 已登记的远程曲目（`music_remote_tracks`：加入音乐库或歌单的插件 / YouTube / 服务器 /
///    互联 host 曲目，按平台合规门与媒体锁过滤）。
///
/// 找不到、上锁或临时授权一律返回 null。
Future<CtlMusicPlayableTrack?> resolveCtlMusicPlayableTrack(
  FushiDatabase db,
  String uid, {
  Iterable<MusicPlayItem> Function()? playingTracks,
  bool? remoteAvailable,
  MusicServerBindingLoader? servers,
}) async {
  if (uid.isEmpty) return null;
  final MusicTrackRow? local = await CtlLibraryLookup(db).musicTrack(uid);
  if (local != null) {
    return (
      lyricsRef: await ctlMusicLyricsTrackRef(db, local),
      albumUid: local.albumUid,
      isLocalLibraryTrack: true,
    );
  }
  final MediaVisibility visibility = await MediaVisibility.load(db);
  if (visibility.hidesMusicTrack(uid)) return null;
  if (playingTracks != null) {
    for (final MusicPlayItem item in playingTracks()) {
      if (item.trackUid != uid) continue;
      if (ctlMusicPlayItemVisible(
        item,
        visibility: visibility,
        remoteAvailable: remoteAvailable,
        isVisibleLocal: false,
      )) {
        return (
          lyricsRef: musicLyricsTrackRefOf(item),
          albumUid: item.albumUid,
          isLocalLibraryTrack: false,
        );
      }
    }
  }
  final Map<String, MusicRemoteTrackRow> remotes = await db
      .listMusicRemoteTracks(<String>[uid]);
  final MusicRemoteTrackRow? remoteRow = remotes[uid];
  if (remoteRow == null) return null;
  final List<MusicRemoteEntry> entries = await musicRemoteEntriesOf(
    <MusicRemoteTrackRow>[remoteRow],
    online: remoteAvailable ?? musicRemoteTracksAvailable,
    servers: servers,
  );
  if (entries.isEmpty) return null;
  final MusicRemoteEntry entry = entries.single;
  if (visibility.hidesMusicEntry(entry)) return null;
  final MusicPlayItem? item = musicPlayItemOfRemote(
    entry.track,
    server: entry.server,
  );
  if (item == null ||
      !MusicTrackPrivacy.pathMayLeaveTrace(item.path) ||
      (item.albumUid != null && visibility.hidesMusicAlbum(item.albumUid!))) {
    return null;
  }
  return (
    lyricsRef: musicLyricsTrackRefOf(item),
    albumUid: item.albumUid,
    isLocalLibraryTrack: false,
  );
}

/// 同 [resolveCtlMusicPlayableTrack]；找不到或不可见时抛 404（与真不存在同一文案）。
Future<CtlMusicPlayableTrack> requireCtlMusicPlayableTrack(
  FushiDatabase db,
  CtlCall call, {
  Iterable<MusicPlayItem> Function()? playingTracks,
  bool? remoteAvailable,
  MusicServerBindingLoader? servers,
}) async {
  final String uid = call.params['uid'] ?? '';
  final CtlMusicPlayableTrack? found = await resolveCtlMusicPlayableTrack(
    db,
    uid,
    playingTracks: playingTracks,
    remoteAvailable: remoteAvailable,
    servers: servers,
  );
  if (found == null) {
    throw CtlFailure.notFound('曲库或播放队列里没有曲目 $uid（见 music tracks / music now）');
  }
  return found;
}

extension CtlMusicVisibility on MediaVisibility {
  /// 歌单 / 队列里的一条：本地曲目按曲目判，插件曲目另看插件自己上没上锁。
  bool hidesMusicEntry(MusicLibraryEntry entry) =>
      hidesMusicTrack(entry.trackUid) ||
      (entry is MusicRemoteEntry &&
          entry.kind == MusicRemoteTrackKind.plugin &&
          hidesMusicPlugin(entry.track.sourceKey));
}

Future<int> ctlMusicTrackCount(FushiDatabase db) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  return (await db.listMusicTracks())
      .where((MusicTrackRow t) => !visibility.hidesMusicTrack(t.trackUid))
      .length;
}

/// 避免以相同目录、父目录或子目录重复登记，绕过已上锁的扫描根。
Future<void> requireCtlMusicPaths(FushiDatabase db, List<String> paths) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  for (final MediaSourceRow row in await db.getMediaSourcesByKind(
    SourceLibraryKind.music.dbValue,
  )) {
    if (!visibility.hidesMusicSource(row) || row.transport != 'local') continue;
    for (final String path in paths) {
      if (p.equals(path, row.rootPath) ||
          p.isWithin(row.rootPath, path) ||
          p.isWithin(path, row.rootPath)) {
        throw CtlFailure.notFound('路径不可用');
      }
    }
  }
}
