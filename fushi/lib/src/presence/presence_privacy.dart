/// Discord 动态的隐私闸：一条动态能不能离开设备，**只在这里判**（与设计系统无关）。
///
/// 硬规则（不是设置项，`docs/specs/2026-11-28-discord-presence.md`）：作品本身、它所在的
/// 合集或隐私来源被标私密 / 上锁（本次会话已解锁也算）/ NSFW 的，一律不发。三份快照的
/// 判定口径（合集继承、隐私来源、上锁蕴含私密）由各自的 `fushi_engine/privacy/*` 实现，
/// 这里只按身份种类把三条轴并起来，宁可多藏：快照还没读完时一律当作被拦。
library;

import 'dart:async';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/privacy/media_nsfw.dart';
import 'package:fushi_engine/privacy/media_privacy.dart';

import 'package:fushi/src/presence/presence_activity.dart';

/// 判定一次要用的三份快照。
class PresencePrivacyView {
  const PresencePrivacyView({
    required this.privacy,
    required this.lock,
    required this.nsfw,
  });

  final MediaPrivacySnapshot privacy;
  final MediaLockSnapshot lock;
  final MediaNsfwSnapshot nsfw;

  /// 一次读齐三份（几次批查）。
  static Future<PresencePrivacyView> load(FushiDatabase db) async {
    final List<Object> loaded = await Future.wait<Object>(<Future<Object>>[
      MediaPrivacySnapshot.load(db),
      MediaLockSnapshot.load(db),
      MediaNsfwSnapshot.load(db),
    ]);
    return PresencePrivacyView(
      privacy: loaded[0] as MediaPrivacySnapshot,
      lock: loaded[1] as MediaLockSnapshot,
      nsfw: loaded[2] as MediaNsfwSnapshot,
    );
  }
}

/// [subject] 是否被私密 / 上锁 / NSFW 拦下。[view] 为 null（快照未就绪）时一律拦。
bool presenceSubjectBlocked(
  PresenceSubject subject,
  PresencePrivacyView? view,
) {
  if (subject is PresenceReviewSubject) return false;
  if (view == null) return true;
  final MediaPrivacySnapshot p = view.privacy;
  final MediaLockSnapshot l = view.lock;
  final MediaNsfwSnapshot n = view.nsfw;
  return switch (subject) {
    PresenceBookSubject(:final String bookKey) =>
      p.isBookPrivate(bookKey) ||
          l.isBookLocked(bookKey) ||
          n.isBookNsfw(bookKey),
    PresenceSrtBookSubject(:final String uid) =>
      p.isSrtBookPrivate(uid) || l.isSrtBookLocked(uid) || n.isSrtBookNsfw(uid),
    PresenceVideoSubject(:final String bookUid) =>
      p.isVideoPrivate(bookUid) ||
          l.isVideoLocked(bookUid) ||
          n.isVideoNsfw(bookUid),
    PresenceMusicSubject(
      :final String? albumUid,
      :final String? trackUid,
      :final String? coverPath,
      :final String? embeddedFromPath,
    ) =>
      (albumUid == null && trackUid == null) ||
          (albumUid != null &&
              (p.isMusicAlbumPrivate(albumUid) ||
                  l.isMusicAlbumLocked(albumUid))) ||
          (trackUid != null &&
              (p.isMusicTrackPrivate(trackUid) ||
                  l.isMusicTrackLocked(trackUid))) ||
          n.isMusicItemNsfw(
            albumUid: albumUid,
            coverPath: coverPath,
            embeddedFromPath: embeddedFromPath,
          ),
    PresenceGameSubject(:final String gameId, :final bool adult) =>
      adult ||
          p.isGamePrivate(gameId) ||
          l.isGameLocked(gameId) ||
          n.isGameInNsfwCollection(gameId),
    PresenceReviewSubject() => false,
  };
}

/// 三份快照从视频行上读的列：身份、所属来源（隐私来源的条目）、片名（上锁快照按片名
/// 认统计里的条目）。
bool _privacyInputsDiffer(VideoBookRow? before, VideoBookRow? after) =>
    before?.bookUid != after?.bookUid ||
    before?.sourceId != after?.sourceId ||
    before?.title != after?.title;

/// 三份快照的重读触发：先发一次，之后相关表每变一次发一次。表集合 = 三份快照各自
/// `load` 读的表的并集（标记表、合集成员、隐私来源与条目的来源归属、音乐表）。
/// 正在显示的作品被改成私密 / NSFW 时，控制器靠它在下一次重读后立刻清空状态。
///
/// 视频库行不挂表级监听：`video_books` 只许书库行读缓存一家监听
/// （`fushi/test/pages/video_library_projection_guard_test.dart`），这里订阅读缓存的
/// [VideoLibraryProjection.changes]，只认快照读到的列（[_privacyInputsDiffer]）——播放时
/// 每秒一次的断点写入不重读。用手动 [StreamController]，取消能收敛（BUG-834）。
Stream<void> presencePrivacyReloadTriggers(FushiDatabase db) {
  late final StreamController<void> controller;
  final List<StreamSubscription<Object?>> subscriptions =
      <StreamSubscription<Object?>>[];
  void emit() {
    if (!controller.isClosed) controller.add(null);
  }

  controller = StreamController<void>(
    onListen: () {
      emit();
      subscriptions
        ..add(
          db
              .tableUpdates(
                TableUpdateQuery.onAllTables(
                  <ResultSetImplementation<dynamic, dynamic>>[
                    db.mediaPrivacyFlags,
                    db.mediaLockedFlags,
                    db.mediaNsfwFlags,
                    db.mediaCollectionItems,
                    db.mediaSources,
                    db.epubBooks,
                    db.musicTracks,
                  ],
                ),
              )
              .listen((_) => emit()),
        )
        ..add(
          VideoLibraryProjection.of(
            db,
          ).changes(differs: _privacyInputsDiffer).listen((_) => emit()),
        );
    },
    onCancel: () async {
      for (final StreamSubscription<Object?> subscription in subscriptions) {
        await subscription.cancel();
      }
      subscriptions.clear();
    },
  );
  return controller.stream;
}
