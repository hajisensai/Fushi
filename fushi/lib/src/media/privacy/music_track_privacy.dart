/// 一首曲目「能不能自动交给外部服务」「能不能在本机留痕」的唯一判据。
///
/// - 上锁的专辑、上锁插件的曲目：不自动交给外部服务（在线歌词、识别、AI 主题、Discord 动态，以及锁屏 / 小组件这些 app
///   窗口外的界面）。本次会话已解锁也一样——解锁只影响 app 内显示。用户当场点的操作（如「生成」）不受限。
/// - 互联临时授权的曲目（用 host 口令解锁后播放的上锁曲目）：同样不自动交给外部服务，而且不在本机留任何痕迹
///   （播放历史、断点、学习统计、歌词缓存、AI 主题缓存）。
/// - 上锁快照还没读到、来源路径不知道：按上锁且临时算（宁可少发、少写）。
///
/// 消费端只问这里，不自己拼「专辑锁 + 插件锁 + 临时授权」（守卫 `music_track_privacy_test.dart`）。
/// 与设计系统无关。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/metadata/music_dlsite_scraper.dart'
    show defaultMusicAlbumsMayAutoShare;
import 'package:fushi_engine/media/music/music_plugin_identity.dart'
    show parseMusicPluginTrackPath;
import 'package:fushi_engine/privacy/media_lock.dart' show MediaLockSnapshot;

import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show isTransientMusicPath;

@immutable
final class MusicTrackPrivacy {
  const MusicTrackPrivacy._({required this.locked, required this.transient});

  /// 说不清是不是受保护的曲目：全都不许。
  static const MusicTrackPrivacy unknown = MusicTrackPrivacy._(
    locked: true,
    transient: true,
  );

  /// 所在专辑或来源插件上了锁。
  final bool locked;

  /// 互联临时授权的曲目。
  final bool transient;

  /// 能不能不经用户当场操作就交给外部服务 / app 窗口外的界面。
  bool get mayAutoShare => !locked && !transient;

  /// 能不能在本机留痕。
  bool get mayLeaveTrace => !transient;

  /// 只按播放路径判（来源插件的锁、临时授权）；专辑锁另经 [withLibraryLocks] 补上。
  factory MusicTrackPrivacy.ofSource(
    String path, {
    required bool Function(String pluginId)? isPluginLocked,
  }) {
    final String? plugin = parseMusicPluginTrackPath(path)?.pluginId;
    return MusicTrackPrivacy._(
      locked: plugin != null && isPluginLocked?.call(plugin) == true,
      transient: isTransientMusicPath(path),
    );
  }

  /// 补上曲库里的锁（专辑、来源插件的入库曲目）。[locks] 为 null（还没读到）按上锁算。
  MusicTrackPrivacy withLibraryLocks(
    MediaLockSnapshot? locks, {
    required String trackUid,
    required String? albumUid,
  }) => MusicTrackPrivacy._(
    locked:
        locked ||
        locks == null ||
        locks.isMusicTrackLocked(trackUid) ||
        (albumUid != null && locks.isMusicAlbumLocked(albumUid)),
    transient: transient,
  );

  /// 现读一份（没有常驻快照的消费端）。[path] 是播放路径；没入库的曲目给得出 [albumUid] 才认得专辑锁。
  static Future<MusicTrackPrivacy> load(
    FushiDatabase db, {
    required String trackUid,
    required String path,
    String? albumUid,
  }) async {
    final MusicTrackPrivacy source = MusicTrackPrivacy.ofSource(
      path,
      isPluginLocked: (String id) => db.lockedMusicPluginIds().contains(id),
    );
    if (!source.mayAutoShare) return source;
    return source.withLibraryLocks(
      await MediaLockSnapshot.load(db),
      trackUid: trackUid,
      albumUid: albumUid,
    );
  }

  /// 临时授权的曲目不留痕，其余都可以。写播放历史 / 断点这类只关心留痕的地方用。
  static bool pathMayLeaveTrace(String path) => !isTransientMusicPath(path);

  /// 整张专辑能不能自动交给外部服务（按专辑 / 整库识别的地方用）。判据只在引擎写一份，
  /// 无头服务端刮削与 app 用同一条。
  static Future<bool Function(String? albumUid)> albumsMayAutoShare(
    FushiDatabase db,
  ) => defaultMusicAlbumsMayAutoShare(db);
}
