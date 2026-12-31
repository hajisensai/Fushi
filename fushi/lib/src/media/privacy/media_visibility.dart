/// 作品「上锁」的显示口径：**唯一的过滤入口**（拍板台 qiqSbvdxrk）。
///
/// 作品隐私分级：公开 < 私密（不外传）< 上锁（私密 + 未解锁时不显示）。NSFW 是另一条
/// 轴（封面模糊），三样都在作品菜单的同一个「隐私」入口里改（`media_privacy_dialog.dart`）。
///
/// 结构：
/// - [MediaLockSession]：本次会话是否已解锁。**只在内存里**，每次启动都回到隐藏，
///   解锁要过口令或系统验证（`media_lock_auth.dart`）；
/// - `mediaLockSnapshotProvider`（Riverpod 接线都在 `media_visibility_providers.dart`，
///   只有那一层读 AppModel）：`media_locked_flags` + 上锁合集成员的只读快照，表
///   变更时自动重载；
/// - `mediaVisibilityProvider`（同上）：上面两样合成的 [MediaVisibility]——已解锁 = 什么都
///   不藏；快照没读完 = [MediaVisibility.pending]（fail-closed：宁可先藏一瞬，也不让
///   上锁的作品闪出来）；
/// - `MediaVisibilityHost`（同上）：挂在 app 根（`main.dart`，与 `MediaNsfwStateHost` 并排），
///   把 [MediaVisibility] 经 InheritedWidget 广播给所有路由。列表消费端（书架 / 视频库 /
///   游戏库 / 音乐库 / 合集 / 首页卡片 / 搜索）在算出条目列表的地方用
///   [MediaVisibility.of] 拿到它、按作品身份问 `hides*`，不自己判上锁；
/// - 异步 loader（导航预览、桌面小组件、伴屏、控制通道列库）没有 BuildContext，用
///   [MediaVisibility.load] 现读一份，口径相同。
library;

import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdateQuery;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:fushi_audio/fushi_audio_core.dart'
    show kFavoriteSentenceSourceWeb;
import 'package:fushi/src/utils/misc/reload_triggers.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart'
    show TrackingMediaType;
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart'
    show VideoSourceScrapeWork;
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        RemoteActivityEvent,
        RemoteAudiobookInfo,
        RemoteBookInfo,
        RemoteVideoInfo;
import 'package:material_ui/material_ui.dart';

/// 本次会话的解锁状态（进程级单例）。冷启动恒为未解锁；[unlock] 只该由通过了
/// 口令 / 系统验证的界面调用。
final class MediaLockSession {
  MediaLockSession._();

  static final MediaLockSession instance = MediaLockSession._();

  final ValueNotifier<bool> _unlocked = ValueNotifier<bool>(false);

  /// 已解锁 = 上锁的作品本次会话照常显示。
  ValueListenable<bool> get unlocked => _unlocked;

  bool get isUnlocked => _unlocked.value;

  /// 验证通过后调用：本次会话显示上锁的作品，直到 [relock] 或进程退出。
  void unlock() => _unlocked.value = true;

  /// 重新藏起上锁的作品（设置页的开关关掉）。
  void relock() => _unlocked.value = false;

  /// 测试复位用。
  @visibleForTesting
  void resetForTest() => _unlocked.value = false;
}

/// `mediaLockSnapshotProvider` 的流本体：先发一份，之后每次相关表变更重读一份，
/// 内容没变的不再发。
Stream<MediaLockSnapshot> watchMediaLockSnapshot(FushiDatabase db) {
  MediaLockSnapshot? last;
  return _lockReloadTriggers(
    db,
  ).asyncMap((_) => MediaLockSnapshot.load(db)).where((MediaLockSnapshot next) {
    final MediaLockSnapshot? prev = last;
    if (prev != null && next.sameAs(prev)) return false;
    last = next;
    return true;
  });
}

/// 音乐库只看改得动锁的那部分：曲目归属（上锁专辑新扫进来的曲目，
/// [MediaVisibility.hidesMusicTrack]）；远程曲目与播放事件只在有上锁插件时才参与反查
/// （`collectLockedPluginMusic`）。测响度、改标题、播放一首都不重读。
Stream<void> _lockReloadTriggers(FushiDatabase db) => reloadTriggers(
  <Stream<Object?>>[
    db.tableUpdates(
      TableUpdateQuery.onAllTables(<ResultSetImplementation<dynamic, dynamic>>[
        db.mediaLockedFlags,
        db.mediaCollectionItems,
      ]),
    ),
    MusicLibraryProjection.of(db).deltas().where(
      (MusicLibraryDelta? d) =>
          d == null ||
          d.memberTrackUids.isNotEmpty ||
          (d.remoteTracksChanged || d.playEventsChanged) &&
              db.lockedMusicPluginIds().isNotEmpty,
    ),
  ],
);

/// 一份显示口径：哪些作品此刻要从列表里拿掉。
///
/// 三种基本状态：[all]（本次会话已解锁 / 树上没挂 host）什么都不藏；[pending]（快照
/// 没读完）可上锁的一律先藏；其余按快照藏。「本机没有上锁作品」与「已解锁」不同：
/// 前者仍要藏对端标了上锁的远端条目（[hidesRemoteEntry]）。
@immutable
final class MediaVisibility {
  const MediaVisibility._(
    this._snapshot, {
    required bool pending,
    required bool unlocked,
  }) : _pending = pending,
       _unlocked = unlocked;

  /// 按快照藏上锁的作品（快照为空时只藏对端标了上锁的远端条目）。
  factory MediaVisibility.fromSnapshot(MediaLockSnapshot snapshot) =>
      snapshot.isEmpty
      ? nothingLocked
      : MediaVisibility._(snapshot, pending: false, unlocked: false);

  /// 什么都不藏（本次会话已解锁 / 树上没挂 `MediaVisibilityHost`）。
  static const MediaVisibility all = MediaVisibility._(
    null,
    pending: false,
    unlocked: true,
  );

  /// 未解锁、但本机没有上锁的作品：本地条目都不藏，对端标了上锁的远端条目仍藏。
  static const MediaVisibility nothingLocked = MediaVisibility._(
    null,
    pending: false,
    unlocked: false,
  );

  /// 上锁快照还没读完：可上锁的作品一律先藏（fail-closed）。
  static const MediaVisibility pending = MediaVisibility._(
    null,
    pending: true,
    unlocked: false,
  );

  final MediaLockSnapshot? _snapshot;
  final bool _pending;
  final bool _unlocked;

  /// 此刻有没有任何本机条目被藏（false 时消费端可跳过逐条判定）。
  bool get hidesAnything => _pending || _snapshot != null;

  /// 交给按快照过滤的引擎函数（整库地图）：已解锁 = 没有上锁的。
  MediaLockSnapshot get locks => _snapshot ?? MediaLockSnapshot.none;

  /// 按标签宿主种类问。
  bool hides(TagHostKind kind, String entryKey) =>
      _pending || (_snapshot?.isLocked(kind, entryKey) ?? false);

  /// 书 / 漫画 / 在线漫画 / 在线小说（bookKey 或 `epub_books.uid` 都认）。
  bool hidesBook(String bookKey) => hides(TagHostKind.epub, bookKey);

  /// 字幕书 / 有声书（`srt_books.uid`）。
  bool hidesSrtBook(String uid) => hides(TagHostKind.srt, uid);

  /// 能读 / 能听的一部作品：正文书与配对的字幕书是同一部，任一上锁（含所在合集上锁）都算。
  /// 按键取作品的地方用它；手里只有一种键时只给那一种。
  bool hidesReading({String? bookKey, String? srtUid}) =>
      _pending ||
      (bookKey != null && bookKey.isNotEmpty && hidesWork(key: bookKey)) ||
      (srtUid != null && srtUid.isNotEmpty && hidesWork(key: srtUid));

  /// 视频文件（`video_books.book_uid`）。
  bool hidesVideo(String bookUid) => hides(TagHostKind.video, bookUid);

  /// 游戏（`galgames.id`）。
  bool hidesGame(String gameId) => hides(TagHostKind.game, gameId);

  /// 合集（`media_collections.id`）。
  bool hidesCollection(int collectionId) =>
      hides(TagHostKind.collection, collectionTagEntryKey(collectionId));

  /// 音乐专辑（`music_albums.album_uid`）；专辑下的曲目跟着专辑藏。
  bool hidesMusicAlbum(String albumUid) =>
      hides(TagHostKind.musicAlbum, albumUid);

  bool hidesMusicPlugin(String id) =>
      _pending || (_snapshot?.isMusicPluginLocked(id) ?? false);

  /// 作品图谱的一端（人物页的出场作品、关联作品）。
  bool hidesEndpoint(MediaLinkKind kind, String key) => switch (kind) {
    MediaLinkKind.book || MediaLinkKind.audiobook => hidesReading(bookKey: key),
    MediaLinkKind.videoEpisode => hidesVideo(key),
    MediaLinkKind.videoCollection => switch (collectionIdOfTagEntryKey(key)) {
      final int id => hidesCollection(id),
      null => _pending,
    },
    MediaLinkKind.game => hidesGame(key),
    MediaLinkKind.musicTrack => hidesMusicTrack(key),
    MediaLinkKind.musicAlbum => hidesMusicAlbum(key),
  };

  /// 曲目（`music_tracks.track_uid`）：所在专辑上锁就藏。歌单 / 最近播放 / 队列
  /// 这些只拿着 trackUid 的地方用它。
  bool hidesMusicTrack(String trackUid) =>
      _pending || (_snapshot?.isMusicTrackLocked(trackUid) ?? false);

  /// 音乐来源（扫描根）自己上了锁：连这个来源在库里都不说。
  bool hidesMusicSource(MediaSourceRow source) =>
      !_unlocked && source.isMusicLocked;

  /// 合集成员行（`media_collection_items` 的 mediaType / entryKey）。认不出的种类不藏。
  bool hidesCollectionMember(String mediaType, String entryKey) =>
      switch (MediaKind.tryParse(mediaType)) {
        final MediaKind kind => hides(tagHostKindOfMediaKind(kind), entryKey),
        null => false,
      };

  /// 只知道来源键、不知道宿主种类的行（收藏句 / 收藏词 / 制卡历史 / 统计事实 /
  /// 活动流）。[key] 为空（legacy 无身份行）时按 [title] 回退。
  bool hidesWork({String? key, String title = ''}) {
    if (_pending) return true;
    final MediaLockSnapshot? snapshot = _snapshot;
    if (snapshot == null) return false;
    if (key != null && key.isNotEmpty) return snapshot.isSourceKeyLocked(key);
    return snapshot.isTitleLocked(title);
  }

  /// 进度追踪（Bangumi / AniList …）的本地作品键（`TrackingMediaType.value` +
  /// mediaKey）：书 / 书的章、视频、视频合集 / 书系合集（合集 id）、游戏。媒体
  /// 服务器上的远端条目不是本机作品，不藏。
  bool hidesTrackedMedia(String mediaType, String mediaKey) {
    if (!hidesAnything) return false;
    final TrackingMediaType? type = TrackingMediaType.values
        .where((TrackingMediaType t) => t.value == mediaType)
        .firstOrNull;
    return switch (type) {
      TrackingMediaType.book ||
      TrackingMediaType.bookChapter => hidesBook(mediaKey),
      TrackingMediaType.video => hidesVideo(mediaKey),
      TrackingMediaType.videoCollection ||
      TrackingMediaType.bookCollection => switch (int.tryParse(mediaKey)) {
        final int id => hidesCollection(id),
        null => _pending,
      },
      TrackingMediaType.game => hidesGame(mediaKey),
      TrackingMediaType.remoteVideo ||
      TrackingMediaType.remoteSeries ||
      null => false,
    };
  }

  /// 互联对端清单里的条目（远端占位卡 / 远端「继续」）：对端标了上锁
  /// （wire 字段 `locked`）且本机本次会话没解锁就藏。本机快照里有的同键条目照
  /// [hidesWork] 判。
  bool hidesRemoteEntry({required bool lockedOnHost, String? key}) =>
      (lockedOnHost && !_unlocked) || hidesWork(key: key);

  /// 互联对端的书（远端占位卡 / 远端「继续」）。
  bool hidesRemoteBook(RemoteBookInfo book) =>
      hidesRemoteEntry(lockedOnHost: book.locked, key: book.bookKey);

  /// 互联对端的视频。
  bool hidesRemoteVideo(RemoteVideoInfo video) =>
      hidesRemoteEntry(lockedOnHost: video.locked, key: video.id);

  /// 互联对端的字幕书 / 有声书。
  bool hidesRemoteAudiobook(RemoteAudiobookInfo book) =>
      hidesRemoteEntry(lockedOnHost: book.locked, key: book.identity);

  /// 互联对端的活动行（标题就在行里）。
  bool hidesRemoteActivity(RemoteActivityEvent event) =>
      hidesRemoteEntry(lockedOnHost: event.locked, key: event.mediaKey);

  /// 视频刮削作品单元（控制通道 `video works`）：所属合集上锁或任一成员上锁就藏。
  bool hidesVideoScrapeWork(VideoSourceScrapeWork work) {
    if (_pending) return true;
    final MediaCollectionRow? collection = work.collection;
    if (collection != null && hidesCollection(collection.id)) return true;
    return work.members.any((VideoBookRow m) => hidesVideo(m.bookUid));
  }

  /// 收藏句 / 收藏词 / 制卡行的来源作品是否上锁。网页收藏的 [bookKey] 是网址，不是
  /// 作品身份，按 [title] 判。
  bool hidesFavorite({
    required String source,
    String? bookKey,
    String title = '',
  }) => hidesWork(
    key: source == kFavoriteSentenceSourceWeb ? null : bookKey,
    title: title,
  );

  /// 统计事实面去掉上锁作品（[StatFacts.withoutWorks]，每一面与合计都不含它们）。
  /// 没有要藏的时原样返回。总量随之不含上锁作品——解锁前它们在这台设备上就像不存在。
  ///
  /// 同一份 [facts] × 内容相同的口径返回同一个对象（只记最近一种口径，随 [facts]
  /// 回收）：共享事实面没换时重复读不重算，按身份记忆的派生（首页）也不会白算。
  StatFacts visibleStatFacts(StatFacts facts) {
    if (!hidesAnything) return facts;
    final ({MediaVisibility by, StatFacts visible})? last = _visibleOf[facts];
    if (last != null && last.by._hidesSameAs(this)) return last.visible;
    final StatFacts visible = facts.withoutWorks(
      hidesWork: hidesWork,
      hidesFavorite: (FavoriteSentenceStatRow s) => hidesFavorite(
        source: s.source,
        bookKey: s.bookKey,
        title: s.bookTitle,
      ),
    );
    _visibleOf[facts] = (by: this, visible: visible);
    return visible;
  }

  static final Expando<({MediaVisibility by, StatFacts visible})> _visibleOf =
      Expando<({MediaVisibility by, StatFacts visible})>('visibleStatFacts');

  /// 与 [other] 藏的本机作品相同（快照按内容比，不按实例）。
  bool _hidesSameAs(MediaVisibility other) {
    if (identical(this, other)) return true;
    if (_pending != other._pending) return false;
    final MediaLockSnapshot? a = _snapshot;
    final MediaLockSnapshot? b = other._snapshot;
    return a == null || b == null ? a == b : a.sameAs(b);
  }

  /// 现读一份口径（没有 BuildContext 的异步 loader 用）：已解锁 = [all]。
  static Future<MediaVisibility> load(FushiDatabase db) async {
    if (MediaLockSession.instance.isUnlocked) return all;
    final MediaVisibility loaded = MediaVisibility.fromSnapshot(
      await MediaLockSnapshot.load(db),
    );
    // 读快照期间用户解了锁：以解锁为准。
    return MediaLockSession.instance.isUnlocked ? all : loaded;
  }

  /// [context] 下的显示口径；树上没有 `MediaVisibilityHost`（独立的伴屏 / 弹窗
  /// app、纯 UI 测试）时什么都不藏。
  static MediaVisibility of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MediaVisibilityScope>()
          ?.visibility ??
      all;
}

/// 在异步 loader 里算列表、存进 State 的页面（统计页 / 收藏 / 歌单）用：
/// [mediaVisibility] 是此刻的口径（依赖 `MediaVisibilityHost`），口径一变（解锁 /
/// 重新上锁 / 上锁标记改了）就调 [onMediaVisibilityChanged] 让页面重读。
mixin MediaVisibilityDependent<T extends StatefulWidget> on State<T> {
  MediaVisibility? _mediaVisibility;

  /// 此刻的显示口径；第一次 [didChangeDependencies] 之前是 [MediaVisibility.pending]。
  MediaVisibility get mediaVisibility =>
      _mediaVisibility ?? MediaVisibility.pending;

  /// 口径变了（不含第一次拿到）。
  void onMediaVisibilityChanged();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MediaVisibility next = MediaVisibility.of(context);
    final MediaVisibility? previous = _mediaVisibility;
    _mediaVisibility = next;
    if (previous != null && !identical(previous, next)) {
      onMediaVisibilityChanged();
    }
  }
}

/// 把一份 [MediaVisibility] 广播给子树（[MediaVisibility.of] 读）。app 根由
/// `MediaVisibilityHost`（`media_visibility_providers.dart`）挂。
class MediaVisibilityScope extends InheritedWidget {
  const MediaVisibilityScope({
    required this.visibility,
    required super.child,
    super.key,
  });

  final MediaVisibility visibility;

  @override
  bool updateShouldNotify(MediaVisibilityScope oldWidget) =>
      !identical(oldWidget.visibility, visibility);
}

/// 测试 / 独立子树里直接给定口径。
@visibleForTesting
Widget mediaVisibilityScopeForTest({
  required MediaVisibility visibility,
  required Widget child,
}) => MediaVisibilityScope(visibility: visibility, child: child);
