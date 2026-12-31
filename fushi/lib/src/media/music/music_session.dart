/// 进程级音乐会话（设计 §7.5）：持有 [MusicPlayerEngine]，接系统媒体会话（锁屏 /
/// 通知 / 耳机键），与有声书互斥——同一时刻只有一方持有媒体会话，另一方暂停。
/// 播放流（最近播放）与逐曲断点（`music_resume.dart`）也在这里落库。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHosts;
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource;
import 'package:fushi_engine/media/music/music_plugin_identity.dart'
    show parseMusicPluginTrackPath;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show parseFushiHostMusicCoverPath, parseFushiHostMusicTrackPath;

import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show isTransientMusicPath;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show youtubeThumbnailFallbackUrl;
import 'package:fushi_engine/privacy/media_nsfw.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/privacy/music_track_privacy.dart';

import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/music/music_embedded_cover_files.dart';
import 'package:fushi/src/media/music/music_history.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_queue_feed.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_resume_points_watch.dart';
import 'package:fushi/src/media/video/video_episode_start_policy.dart';
import 'package:fushi/src/media/music/apple_music/apple_music_favorites.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_favorites.dart';
import 'package:fushi/src/media/music/server/music_server_favorites.dart'
    show MusicServerTrackFavorites;
import 'package:fushi/src/media/music/server/music_server_loudness_measurer.dart'
    show MusicServerLoudnessMeasurer;
import 'package:fushi/src/media/music/server/music_server_playback_reporter.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/presence/presence_source_playback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 一首播完算「听完」的容差。
const Duration kMusicCompletionSlack = Duration(seconds: 2);

/// 断点写入节流：在播时位置每变这么多才写一次（进程被杀最多丢这么多）。
const Duration kMusicResumeWriteStep = Duration(seconds: 5);

/// 断点写入节流：没在播（暂停 / 播完 / 暂停时拖动）时，位置变了这么多就写。
const Duration kMusicResumeIdleWriteStep = Duration(seconds: 1);

/// 系统媒体卡片（通知栏 / 锁屏 / SMTC）进度条用的时长，与应用内进度条同一个口径：
/// 普通曲目 = [MusicPlayItem.playbackDuration]；试听片段不拿整首的元数据时长画
/// 0:30 / 4:00，用引擎拿到的媒体实际长度（[engineDuration]，报出前为 null，反馈 okvRZINcQU）。
Duration? musicMediaSessionDuration(
  MusicPlayItem item,
  Duration? engineDuration,
) => item.isPreview ? engineDuration : item.playbackDuration;

/// 系统媒体卡片的封面地址：`http(s)://` 原样交给系统（audio_service 等自己下载），本地封面
/// 是存在的文件才给。系统下载器没有 404 回退，所以可能 404 的 YouTube 高清缩略图
/// （`maxresdefault`）换成恒存在的 `mqdefault`（[youtubeThumbnailFallbackUrl]，BUG-5896）。
Uri? musicMediaSessionArtUri(String? cover) {
  if (cover == null) return null;
  if (cover.startsWith('http://') || cover.startsWith('https://')) {
    return Uri.parse(youtubeThumbnailFallbackUrl(cover) ?? cover);
  }
  return File(cover).existsSync() ? Uri.file(cover) : null;
}

/// 播放失败的提示文字。
String musicPlaybackFailureText(MusicBackendFailed failure) =>
    switch (failure.reason) {
      MusicPlaybackFailure.cdNoDisc => t.music_cd_play_no_disc(
        device: failure.device ?? '',
      ),
      MusicPlaybackFailure.cdOtherDisc => t.music_cd_play_other_disc(
        device: failure.device ?? '',
      ),
      MusicPlaybackFailure.appleMusicSessionLost =>
        t.music_apple_music_session_lost,
      MusicPlaybackFailure.appleMusicSignedOut =>
        t.music_apple_music_signed_out,
      MusicPlaybackFailure.trackUnavailable ||
      null => t.music_play_failed(error: failure.message),
    };

/// 系统媒体控件 / 锁屏卡上要不要去掉 [item] 的封面：「模糊 NSFW 封面」开着、且曲目
/// 所在专辑（或封面图源）是 NSFW。系统控件上没法打模糊，只能不给图。[snapshot] 还没
/// 读到时，本地专辑的曲目先不给图（fail-closed，读到后立刻补推一次）。
bool musicMediaSessionArtHidden({
  required bool blur,
  required MediaNsfwSnapshot? snapshot,
  required MusicPlayItem item,
}) {
  if (!blur) return false;
  final String? albumUid = item.albumUid;
  if (snapshot == null) return albumUid != null;
  return snapshot.isMusicItemNsfw(
    albumUid: albumUid,
    coverPath: item.coverPath,
    embeddedFromPath: item.embeddedCoverPath,
  );
}

/// 窗口外界面显示的「最近播放」（没有活动会话时）：曲目 + 能给它看的封面。
typedef MusicSurfaceRecent = ({MusicPlayItem item, String? cover});

class MusicSession extends ChangeNotifier {
  MusicSession({
    required this.engine,
    required AudioController audio,
    required AudiobookSession audiobook,
    required FushiDatabase? Function() database,
    required bool Function() showMediaNotification,
    this.isLockedPlugin,
    this.watchLocks,
    this.favorites,
    this.appleMusicFavorites,
    MusicResumeMode Function()? resumeMode,
    required bool hasSystemMediaSession,
    Stream<MediaNsfwSnapshot> Function(FushiDatabase db)? watchNsfw,
    ValueListenable<bool>? blurNsfwCovers,
    PresenceHub? presenceHub,
    MusicEmbeddedCoverFiles? embeddedCovers,
  }) : _audio = audio,
       _embeddedCovers = embeddedCovers ?? MusicEmbeddedCoverFiles.instance,
       _presence = PresencePlaybackReporter(hub: presenceHub),
       _watchNsfw = watchNsfw,
       _blurNsfwCovers = blurNsfwCovers,
       _hasSystemMediaSession = hasSystemMediaSession,
       _audiobook = audiobook,
       _database = database,
       _showMediaNotification = showMediaNotification,
       _resumeMode = resumeMode ?? (() => MusicResumeMode.longTracks) {
    engine
      // 独占 / 指定设备打不开、已自动退回：明确提示，不静默（设计 §14）。
      ..onOutputFallback = (MusicBackendOutputFallback f) {
        FushiToast.show(
          msg: switch (f.reason) {
            MusicOutputFallbackReason.exclusiveUnavailable =>
              t.music_output_fallback_exclusive,
            MusicOutputFallbackReason.deviceUnavailable =>
              t.music_output_fallback_device,
          },
        );
      }
      // 播放失败：音频 CD 没盘 / 换了盘说清楚是哪台光驱，其余带上 mpv 的原文。
      ..onPlaybackFailed = (MusicBackendFailed f) {
        FushiToast.show(msg: musicPlaybackFailureText(f));
      }
      ..onWillPlay = _onWillPlay
      ..onTrackStarted = _onTrackStarted
      ..onTrackLeft = _onTrackLeft
      ..resolveStartPosition = _resolveStartPosition
      ..addListener(_onEngineChanged);
    MediaLockSession.instance.unlocked.addListener(_filterLockedQueue);
    InterconnectMusicHosts.accessRevision.addListener(_onRemoteAccessChanged);
    _audiobook.addListener(_onAudiobookChanged);
    // 会话被别人抢走（视频进后台继续放声音、有声书开播）：音乐暂停，不停会话。
    _audio.seat(MediaSessionOwner.music).onPreempted = _onMediaSessionPreempted;
    // 开关一变就重发当前媒体卡：暂停时没有进度 tick，不主动重发的话锁屏会一直挂着
    // 开关变化前发布的原图（HBK-AUDIT-217）。
    _blurNsfwCovers?.addListener(_onSurfacePrivacyChanged);
    favorites?.addListener(notifyListeners);
    appleMusicFavorites?.addListener(notifyListeners);
    _subs.addAll(<StreamSubscription<Object?>>[
      _audio
          .streamFor(_audio.playIntentStream, MediaSessionOwner.music)
          .listen(_onPlayIntent),
      _audio
          .streamFor(_audio.seekStream, MediaSessionOwner.music)
          .listen((Duration p) => unawaited(engine.seek(p))),
      _audio
          .streamFor(_audio.skipNextStream, MediaSessionOwner.music)
          .listen((_) => unawaited(engine.skipNext())),
      _audio
          .streamFor(_audio.skipPreviousStream, MediaSessionOwner.music)
          .listen((_) => unawaited(engine.skipPrevious())),
      _audio
          .streamFor(_audio.rewindStream, MediaSessionOwner.music)
          .listen(
            (_) => unawaited(engine.seekRelative(const Duration(seconds: -5))),
          ),
      _audio
          .streamFor(_audio.fastForwardStream, MediaSessionOwner.music)
          .listen(
            (_) => unawaited(engine.seekRelative(const Duration(seconds: 5))),
          ),
    ]);
  }

  final MusicPlayerEngine engine;
  final AudioController _audio;

  /// Discord 动态的音乐来源（`presence_hub.dart`）：当前开播的曲目 + 播放锚点。
  final PresencePlaybackReporter _presence;

  /// 在播放期间将来源设为私密时，立即撤回正在展示的动态。
  void refreshPluginPrivacy() {
    _syncPresence();
    refreshMediaSession();
  }

  /// [_presence] 此刻报的曲目（换曲才重建作品事实）。
  String? _presenceTrackUid;

  /// 电台式续播（在线插件的个人电台 / 以某首起电台）：快放完时再取一批拼到队尾。
  late final MusicQueueFeedRunner queueFeeds = MusicQueueFeedRunner(engine);

  /// audio_service 只在 Android / iOS / macOS 有平台实现（系统媒体会话 + 通知 / 锁屏
  /// 控制）；其余平台不为音乐单独起它。生产取 [PlatformServices.hasSystemMediaSession]。
  final bool _hasSystemMediaSession;
  final AudiobookSession _audiobook;
  final FushiDatabase? Function() _database;
  final bool Function() _showMediaNotification;

  /// NSFW 标记快照的来源（生产 = app 端 `watchMediaNsfwSnapshot`）与「模糊 NSFW
  /// 封面」开关：NSFW 专辑的封面不进系统媒体控件 / 锁屏（拍板台
  /// NCzkl6oLnf-adult-cover）。两者缺一 = 不管（测试 / 无库）。开关是可监听的：
  /// 值一变就重发媒体卡（见构造函数）。
  final Stream<MediaNsfwSnapshot> Function(FushiDatabase db)? _watchNsfw;
  final ValueListenable<bool>? _blurNsfwCovers;
  StreamSubscription<MediaNsfwSnapshot>? _nsfwSub;

  /// 首份快照到之前为 null（这段时间本地专辑的曲目一律不带封面，见
  /// [musicMediaSessionArtHidden]）。
  MediaNsfwSnapshot? _nsfw;

  /// 第一次要推媒体卡、库已就绪时才开始订阅（库在会话建好之后才打开）。
  void _ensureNsfwWatch() {
    final Stream<MediaNsfwSnapshot> Function(FushiDatabase db)? watch =
        _watchNsfw;
    if (_nsfwSub != null || watch == null || _blurNsfwCovers == null) return;
    final FushiDatabase? db = _database();
    if (db == null) return;
    _nsfwSub = watch(db).listen(
      (MediaNsfwSnapshot s) {
        _nsfw = s;
        _onSurfacePrivacyChanged();
      },
      onError: (Object e, StackTrace st) =>
          ErrorLogService.instance.log('MusicSession.nsfwWatch', e, st),
    );
  }

  /// 断点续播模式（设置 `music_resume_mode`）。
  final MusicResumeMode Function() _resumeMode;
  final List<StreamSubscription<Object?>> _subs =
      <StreamSubscription<Object?>>[];

  /// 歌曲收藏 = 在线平台账号的「喜欢」（插件 `like` 能力）；没有插件音源的平台为 null。
  /// 收藏状态变化时本会话也 [notifyListeners]；只关心收藏的界面可以直接听它。
  final MusicPluginFavorites? favorites;

  /// Apple Music 整曲的「喜欢」（Apple Music 评分）；本平台不能整曲播放时也在，只是
  /// [AppleMusicFavorites.canFavorite] 为 false。变化时本会话也 [notifyListeners]。
  final AppleMusicFavorites? appleMusicFavorites;

  /// 服务器曲目的播放上报（Jellyfin / Subsonic 的播放次数 / 最近播放）；app 装配，测试 /
  /// 无头入口为 null。挂在本会话的曲目生命周期上（开播 / 换下 / 引擎状态）。
  MusicServerPlaybackReporter? serverReporting;

  /// 服务器没给响度的服务器曲目：播过之后在后台测一次（app 装配，测试 / 无头入口为 null）。
  MusicServerLoudnessMeasurer? serverLoudnessMeasurer;

  /// 服务器曲目（Jellyfin / Subsonic）的收藏；app 装配，测试 / 无头入口为 null。变化时本会话
  /// 也 [notifyListeners]。
  MusicServerTrackFavorites? get serverFavorites => _serverFavorites;
  MusicServerTrackFavorites? _serverFavorites;
  set serverFavorites(MusicServerTrackFavorites? value) {
    _serverFavorites?.removeListener(notifyListeners);
    _serverFavorites = value;
    value?.addListener(notifyListeners);
  }

  /// 这一首能不能收藏：声明了 `like` 的插件曲目、已连接账号时的 Apple Music 整曲，或
  /// Jellyfin / Subsonic 曲目；本地曲目为 false。
  bool canFavorite(MusicPlayItem item) =>
      (favorites?.canFavorite(item) ?? false) ||
      (appleMusicFavorites?.canFavorite(item) ?? false) ||
      (serverFavorites?.canFavorite(item) ?? false);

  /// 这一首是否已在平台上喜欢（同步读内存缓存，首次读时后台拉取）。
  bool isFavorite(MusicPlayItem item) {
    final AppleMusicFavorites? am = appleMusicFavorites;
    if (am != null && am.canFavorite(item)) return am.isFavorite(item);
    final MusicServerTrackFavorites? server = serverFavorites;
    if (server != null && server.canFavorite(item)) {
      return server.isFavorite(item);
    }
    return favorites?.isFavorite(item) ?? false;
  }

  /// 喜欢 ↔ 取消喜欢（调插件；成功后更新缓存并通知）。失败抛出让 UI 提示：
  /// [MusicFavoriteUnsupported]（不能收藏）、[MusicFavoriteLoginRequired]（引导登录）、
  /// `MusicPluginException`（插件 / 平台报错）。
  Future<void> toggleFavorite(MusicPlayItem item) {
    final AppleMusicFavorites? am = appleMusicFavorites;
    if (am != null && am.canFavorite(item)) return am.toggle(item);
    final MusicServerTrackFavorites? server = serverFavorites;
    if (server != null && server.canFavorite(item)) return server.toggle(item);
    final MusicPluginFavorites? f = favorites;
    if (f == null) {
      return Future<void>.error(const MusicFavoriteUnsupported());
    }
    return f.toggle(item);
  }

  bool _audioSessionSubscribed = false;

  /// 音乐全部「临时按住播放」的唯一记账：系统音频打断、歌词页查词 / 副屏查词 /
  /// 对话框、桌面歌词查词共用这一份。按住期间用户自己播起来（观察到的「停 → 播」）
  /// 就不再欠续播，之后用户再暂停，最后一个持有者放手也不替用户续播。
  late final PlaybackHoldSet holds = PlaybackHoldSet(
    CallbackPlaybackHoldTarget(
      // 按住看播放意图：取流中的打开（停着时点开新曲）也要按住、欠续播，否则落定后照样出声。
      isPlaying: () => engine.playIntent,
      pause: () => engine.pause().ignore(),
      resume: () => engine.play().ignore(),
    ),
    playback: engine,
  );

  int? _playEventId;
  MusicPlayItem? _playEventItem;

  bool get isActive => engine.isActive;

  /// 锁屏 / 媒体通知副标题要显示的当前歌词行（设计 §6.2；null = 显示艺人）。由 AppModel
  /// 接到 `MusicLyricsLive.mediaSessionLine`，行变化时调 [refreshMediaSession]。
  String? Function()? mediaSessionLyricLine;

  /// 当前行变了：重发媒体会话元数据。
  void refreshMediaSession() => _publishMediaSession();

  void _onPlayIntent(MediaPlayIntent intent) {
    switch (intent) {
      case MediaPlayIntent.play:
        unawaited(engine.play());
      case MediaPlayIntent.pause:
        unawaited(engine.pause());
      case MediaPlayIntent.toggle:
        unawaited(engine.togglePlayPause());
    }
  }

  /// 系统音频会话（设计 §7.5）：mpv 不管 Android 音频焦点 / iOS AVAudioSession，
  /// 由 audio_session 接——耳机拔出暂停、来电等打断暂停并在系统允许时恢复。
  /// 蓝牙 / 线控按键走 audio_service 的媒体按键（[AudioController] 的意图流）。
  ///
  /// 每次开播都重新 configure：有声书用的是 spokenAudio 模式，两边共用同一个系统会话。
  Future<void> _ensureAudioSession() async {
    final AudioSession session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration(
        avAudioSessionCategory: AVAudioSessionCategory.playback,
        avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.none,
        avAudioSessionMode: AVAudioSessionMode.defaultMode,
        avAudioSessionRouteSharingPolicy:
            AVAudioSessionRouteSharingPolicy.longFormAudio,
        avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
        androidAudioAttributes: AndroidAudioAttributes(
          contentType: AndroidAudioContentType.music,
          usage: AndroidAudioUsage.media,
        ),
        androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
        // 被短暂压低（导航播报等）时系统自己降音量，不暂停。
        androidWillPauseWhenDucked: false,
      ),
    );
    if (_audioSessionSubscribed) return;
    _audioSessionSubscribed = true;
    _subs.add(
      session.becomingNoisyEventStream.listen((_) {
        // 耳机拔出 / 蓝牙断开：立即暂停，不外放。
        if (engine.playIntent) unawaited(engine.pause());
      }),
    );
    _subs.add(session.interruptionEventStream.listen(_onInterruption));
  }

  void _onInterruption(AudioInterruptionEvent event) =>
      applyAudioInterruption(holds, event);

  /// 音乐要开始出声：认领媒体会话，正在放的有声书暂停（不停会话，回去还能接着听）。
  void _onWillPlay() {
    unawaited(
      _ensureAudioSession().then(
        (_) async => (await AudioSession.instance).setActive(true),
      ),
    );
    _audio.claimSession(MediaSessionOwner.music);
    // audio_service 之前只在开书 / 有声书时才起（openMedia）：先放音乐的话 handler 还是
    // null，_publishMediaSession 直接返回——没有锁屏 / 通知控制，桌面小组件的原生按钮也
    // 连不上会话。这里起跑同一份记忆化初始化，就绪后补发一次当前状态。只在 audio_service
    // 有平台实现（系统媒体会话）的平台上起。
    if (_hasSystemMediaSession) {
      unawaited(_audio.initialiseHandler().then((_) => _publishMediaSession()));
    }
    final controller = _audiobook.controller;
    if (controller != null && controller.isPlaying) {
      unawaited(controller.pause());
    }
  }

  /// 媒体会话被另一方认领（[AudioController.claimSession]）：音乐暂停。
  void _onMediaSessionPreempted() {
    if (engine.playIntent) unawaited(engine.pause());
  }

  /// 有声书开始出声：把会话让回去，音乐暂停。
  void _onAudiobookChanged() {
    final controller = _audiobook.controller;
    if (controller == null || !controller.isPlaying) return;
    if (_audio.sessionOwner.value != MediaSessionOwner.audiobook) {
      _audio.claimSession(MediaSessionOwner.audiobook);
    }
    if (engine.playIntent) unawaited(engine.pause());
  }

  void _onTrackStarted(MusicPlayItem item) {
    _startedProgressed = false;
    serverReporting?.trackStarted(item);
    _queuePlayEventWork(() => _startPlayEvent(item));
    // 刮削封面排在播放事件落库之后查：只是给动态补图，不挡最近播放的那笔写。
    _playEventWork = _playEventWork.then(
      (_) => _resolvePresenceCover(item.trackUid),
    );
  }

  void _queuePlayEventWork(Future<void> Function() work) {
    _playEventWork = _playEventWork.then((_) async {
      try {
        await work();
      } on DatabaseWorkCancelledException {
        // 库正在关（退出 / 换库）：这笔播放事件不落库。
      } on Object catch (e, st) {
        // 一笔失败不能断掉后面的：记日志，队列继续。
        ErrorLogService.instance.log('MusicSession.playEvent', e, st);
      }
    });
  }

  /// 播放事件的落库副作用（换下的一首结算、开播的一首记开始、动态封面）按发生顺序串行：
  /// 连切时不交错（并发时后一笔的结算读不到前一笔还没回来的事件 id，前一首永不结算）。
  Future<void> _playEventWork = Future<void>.value();

  /// 测试用：等已开播曲目的播放事件与动态封面都落定。
  @visibleForTesting
  Future<void> get playEventWorkIdle => _playEventWork;

  Future<void> _startPlayEvent(MusicPlayItem next) async {
    final FushiDatabase? db = _database();
    if (db == null) return;
    if (!MusicTrackPrivacy.pathMayLeaveTrace(next.path)) return;
    _playEventItem = next;
    _playEventId = await db.startMusicPlayEvent(
      trackUid: next.trackUid,
      startedAt: DateTime.now().millisecondsSinceEpoch,
      snapshot: musicPlayEventSnapshotOf(next, source: engine.source),
    );
  }

  /// 最近播放的曲目（按曲目去重，新的在前；含在线插件 / 服务器曲目）。没有数据库时为空。
  Future<List<MusicRecentTrack>> recentTracks({int limit = 20}) async {
    final FushiDatabase? db = _database();
    if (db == null) return const <MusicRecentTrack>[];
    return loadRecentMusicTracks(db, limit: limit);
  }

  /// 最近播放的来源（专辑 / 歌单 …，按来源去重，新的在前）。没有数据库时为空。
  Future<List<MusicRecentPlaySource>> recentSources({
    int limit = 20,
    Set<MusicPlaySourceKind>? kinds,
  }) async {
    final FushiDatabase? db = _database();
    if (db == null) return const <MusicRecentPlaySource>[];
    return loadRecentMusicSources(db, limit: limit, kinds: kinds);
  }

  /// 结算当前播放事件。听没听完以 [leave] 为准：后端自然推进换下的就是听完，位置只用来判
  /// 停在曲尾的那几种（交叉淡入在淡出**起点**就推进，按位置判会把淡入长过
  /// [kMusicCompletionSlack] 的每一首都记成没听完，BUG-7028）。试听片段放完不算听完整首。
  Future<void> _finishPlayEvent(MusicTrackLeave leave) async {
    final int? id = _playEventId;
    final MusicPlayItem? item = _playEventItem;
    _playEventId = null;
    _playEventItem = null;
    final FushiDatabase? db = _database();
    if (id == null || item == null || db == null) return;
    final Duration heard = leave.heard;
    final int? durationMs = item.durationMs;
    await db.finishMusicPlayEvent(
      id,
      listenedMs: heard.inMilliseconds,
      completed:
          (leave.completed && !item.isPreview) ||
          (durationMs != null &&
              heard + kMusicCompletionSlack >=
                  Duration(milliseconds: durationMs)),
    );
  }

  void _onEngineChanged() {
    serverReporting?.engineChanged();
    _publishMediaSession();
    _maybeWriteResumePoint();
    // 换曲 / 开播 / 停播都会升引擎的状态修订号，但这里只比曲目 uid，放在位置采样的
    // 早退之前也不会多做事。
    _syncPresence();
    // 引擎只是位置往前走了（[MusicPlayerEngine.stateRevision] 没变）：照常转发通知，
    // 不升本会话的状态修订号。
    final int engineRevision = engine.stateRevision;
    if (engineRevision == _engineRevisionSeen) {
      super.notifyListeners();
      return;
    }
    _engineRevisionSeen = engineRevision;
    _syncRemotePlayback();
    _watchQueueLocks();
    notifyListeners();
  }

  /// 状态修订号：除「引擎只是位置往前走了」之外的每次通知都 +1（口径同
  /// [MusicPlayerEngine.stateRevision]）。只关心曲目 / 播放态 / 是否在播的监听方
  /// （底部播放条）按它跳过位置采样带来的通知。
  int get stateRevision => _stateRevision;
  int _stateRevision = 0;
  int _engineRevisionSeen = -1;

  @override
  void notifyListeners() {
    _stateRevision++;
    super.notifyListeners();
  }

  /// 动态跟着「已开播的那一首」走：换曲重报作品事实，同一首里的播放 / 暂停 / 跳转由
  /// 上报器盯引擎自己判（只在锚点变化时 update）。没有开播的曲目就清空。
  void _syncPresence() {
    final MusicPlayItem? item = engine.startedItem;
    // 专辑锁由动态那边连同私密 / NSFW 一起判（`presenceSubjectBlocked`）。
    if (item == null || !_sourcePrivacy(item).mayAutoShare) {
      if (_presenceTrackUid != null) {
        _presenceTrackUid = null;
        _presence.clear();
      }
      return;
    }
    if (item.trackUid == _presenceTrackUid) return;
    _presenceTrackUid = item.trackUid;
    _presence.report(
      musicPresenceActivity(item, startedAt: DateTime.now()),
      source: engine,
      isPlaying: () => engine.isPlaying,
      position: () => engine.position,
      duration: () => engine.duration ?? item.playbackDuration,
    );
  }

  /// 刮削到的 Cover Art Archive 封面（`music_scrape_meta.cover_url`）；本地封面不报。
  Future<void> _resolvePresenceCover(String trackUid) async {
    final FushiDatabase? db = _database();
    if (db == null) return;
    try {
      final MusicScrapeMetaRow? meta = await db.getMusicScrapeMeta(trackUid);
      final Uri? cover = presenceRemoteCoverUrl(meta?.coverUrl);
      if (cover == null || _presenceTrackUid != trackUid) return;
      _presence.updateBase(
        (PresenceActivity base) => presenceWithCover(base, cover),
      );
    } on DatabaseWorkCancelledException {
      // 库正在关（退出 / 换库）：这首不补图。
    } on Object catch (e, st) {
      ErrorLogService.instance.log('MusicSession.presenceCover', e, st);
    }
  }

  // ── 逐曲断点续播（music_resume.dart）──

  /// 断点写入串行队列：同一首的写与随后的读（再打开时）按提交顺序落库。
  Future<void> _resumeWrites = Future<void>.value();

  /// 断点表的逐笔改动（写 / 删落库后发）：列表 / 详情（[MusicResumePointsWatch]）只更新
  /// 改动的那一首，不整列重查。
  final StreamController<MusicResumePointChange> _resumeChanges =
      StreamController<MusicResumePointChange>.broadcast();
  Stream<MusicResumePointChange> get resumePointChanges =>
      _resumeChanges.stream;

  /// 看 [trackUids] 断点的增量视图（调用方 [MusicResumePointsWatch.dispose]）。
  MusicResumePointsWatch watchResumePoints(Iterable<String> trackUids) =>
      MusicResumePointsWatch(
        changes: _resumeChanges.stream,
        load: (List<String> uids) async {
          final FushiDatabase? db = _database();
          if (db == null) return const <String, MusicResumePointRow>{};
          return db.listMusicResumePoints(uids);
        },
      )..watch(trackUids);

  /// 测试用：等已提交的断点写全部落库。
  @visibleForTesting
  Future<void> get resumeWritesIdle => _resumeWrites;

  /// 最近一次提交写入的（trackUid, 位置毫秒），节流用。
  ({String uid, int ms})? _resumeWritten;

  /// 当前开播这一首在这次打开里真的放到过曲内（位置 > 0）。之前的 0 是「打开了、还没
  /// 放」（「从头播放」/「上一首」/ 自动连播）：不拿它删旧断点——断点留着，真放起来后被
  /// 新位置覆盖。放过之后回到 0（拖回开头）才按位置删。
  bool _startedProgressed = false;

  /// [item] 的断点记不记：后端能从曲内起播（Apple Music 不能）、不是自管队列（电台）、
  /// 续播模式对这首曲长开着。
  bool _resumeTracked(MusicPlayItem item, int? durationMs) {
    if (!MusicTrackPrivacy.pathMayLeaveTrace(item.path)) return false;
    final MusicBackendCapabilities caps = engine.capabilitiesFor(item);
    if (!caps.startAt || caps.externalQueue) return false;
    return musicResumeApplies(mode: _resumeMode(), durationMs: durationMs);
  }

  static int? _durationMsOf(MusicPlayItem item, Duration? reported) =>
      reported != null && reported > Duration.zero
      ? reported.inMilliseconds
      : item.durationMs;

  /// 引擎状态变了：当前曲的位置按节流写盘。在播时每 [kMusicResumeWriteStep]、没在播时
  /// （暂停 / 播完 / 暂停时拖动——系统媒体控件、耳机、进度条都可能）每
  /// [kMusicResumeIdleWriteStep]。打开中 / 断点恢复还没落地时不写（位置是过渡值）。
  void _maybeWriteResumePoint() {
    final MusicPlayItem? item = engine.startedItem;
    if (item == null || engine.resolving || engine.restoringResume) return;
    final int? durationMs = _durationMsOf(item, engine.duration);
    if (!_resumeTracked(item, durationMs)) return;
    final int ms = engine.position.inMilliseconds;
    if (ms > 0) {
      _startedProgressed = true;
    } else if (!_startedProgressed) {
      return;
    }
    final ({String uid, int ms})? last = _resumeWritten;
    final Duration step = engine.isPlaying
        ? kMusicResumeWriteStep
        : kMusicResumeIdleWriteStep;
    if (last != null &&
        last.uid == item.trackUid &&
        (ms - last.ms).abs() < step.inMilliseconds) {
      return;
    }
    _queueResumeWrite(item.trackUid, ms, durationMs);
  }

  /// 一首被换下：按它换下前的位置结算（不节流）。恢复没落地时不写（库里还是原断点）；
  /// 这次打开还没放过（位置 0）不写（见 [_startedProgressed]）；后端自然推进换下的按
  /// 听完删行（交叉淡入推进时的位置停在淡入起点，见 [MusicTrackLeave.completed]）。
  void _onTrackLeft(MusicTrackLeave leave) {
    _queuePlayEventWork(() => _finishPlayEvent(leave));
    serverReporting?.trackLeft(leave);
    serverLoudnessMeasurer?.trackLeft(leave);
    final bool progressed = _startedProgressed;
    _startedProgressed = false;
    if (leave.restoring) return;
    final int? durationMs = _durationMsOf(leave.item, leave.duration);
    if (!_resumeTracked(leave.item, durationMs)) return;
    final int ms = leave.position.inMilliseconds;
    if (!leave.completed && ms <= 0 && !progressed) return;
    _queueResumeWrite(
      leave.item.trackUid,
      ms,
      durationMs,
      finished: leave.completed,
    );
  }

  /// [finished] = 不看位置、按听完删行。
  void _queueResumeWrite(
    String uid,
    int positionMs,
    int? durationMs, {
    bool finished = false,
  }) {
    _resumeWritten = (uid: uid, ms: positionMs);
    final int now = DateTime.now().millisecondsSinceEpoch;
    _resumeWrites = _resumeWrites.then((_) async {
      final FushiDatabase? db = _database();
      if (db == null) return;
      try {
        final MusicResumePointRow? row;
        if (finished ||
            musicResumePointIsFinished(
              positionMs: positionMs,
              durationMs: durationMs,
            )) {
          await db.deleteMusicResumePoint(uid);
          row = null;
        } else {
          await db.upsertMusicResumePoint(
            uid,
            positionMs: positionMs,
            durationMs: durationMs,
            updatedAt: now,
          );
          row = MusicResumePointRow(
            trackUid: uid,
            positionMs: positionMs,
            durationMs: durationMs,
            updatedAt: now,
          );
        }
        _emitResumeChange(MusicResumePointChange(uid, row));
      } on Object catch (e, st) {
        // 一笔写失败（库正在关）不能断掉后面的写：记日志，队列继续。
        ErrorLogService.instance.log('MusicSession.resumePoint', e, st);
      }
    });
  }

  /// 把当前曲此刻的位置写穿并等所有断点写落库：进后台（Android 后台播放可能被杀）与
  /// 退出（`ExitFlushRegistry`）时调。
  Future<void> flushResumePoint() async {
    final MusicPlayItem? item = engine.startedItem;
    if (item != null && !engine.resolving && !engine.restoringResume) {
      final int? durationMs = _durationMsOf(item, engine.duration);
      final int ms = engine.position.inMilliseconds;
      // 这次打开还没放过的 0 不写（见 [_startedProgressed]）：「从头播放」后马上进后台不删断点。
      if (_resumeTracked(item, durationMs) && (ms > 0 || _startedProgressed)) {
        _queueResumeWrite(item.trackUid, ms, durationMs);
      }
    }
    await _resumeWrites;
  }

  /// 打开 [item] 时从哪开始放（引擎的 [MusicPlayerEngine.resolveStartPosition]）。先等
  /// 在途的断点写落库：刚换下的同一首（切走又切回）要读到它刚写的位置。
  Future<Duration> _resolveStartPosition(
    MusicPlayItem item,
    EpisodeStartIntent intent,
  ) async {
    if (!MusicTrackPrivacy.pathMayLeaveTrace(item.path)) return Duration.zero;
    final MusicResumeMode mode = _resumeMode();
    if (!musicResumeApplies(mode: mode, durationMs: item.durationMs)) {
      return Duration.zero;
    }
    await _resumeWrites;
    final FushiDatabase? db = _database();
    if (db == null) return Duration.zero;
    final MusicResumePointRow? row;
    try {
      row = await db.getMusicResumePoint(item.trackUid);
    } on Object catch (e, st) {
      // 读不到断点不能挡住播放：从头放，记日志。
      ErrorLogService.instance.log('MusicSession.resumePoint', e, st);
      return Duration.zero;
    }
    return resolveMusicResumeStart(
      mode: mode,
      intent: intent,
      savedPositionMs: row?.positionMs,
      durationMs: item.durationMs ?? row?.durationMs,
    );
  }

  /// 清掉 [trackUid] 的断点（曲目详情「清除播放位置」）。正在放的就是它时，从此刻起重新记。
  Future<void> clearResumePoint(String trackUid) async {
    if (_resumeWritten?.uid == trackUid) _resumeWritten = null;
    await _resumeWrites;
    await _database()?.deleteMusicResumePoint(trackUid);
    _emitResumeChange(MusicResumePointChange(trackUid, null));
  }

  void _emitResumeChange(MusicResumePointChange change) {
    if (!_resumeChanges.isClosed) _resumeChanges.add(change);
  }

  final bool Function(String pluginId)? isLockedPlugin;
  final Stream<MediaLockSnapshot> Function(FushiDatabase db)? watchLocks;
  StreamSubscription<MediaLockSnapshot>? _locksSub;
  MediaLockSnapshot? _locks;

  MusicTrackPrivacy _sourcePrivacy(MusicPlayItem item) =>
      MusicTrackPrivacy.ofSource(item.path, isPluginLocked: isLockedPlugin);

  /// 连同专辑锁一起判；[locks] 为 null（还没读到）按上锁算，没接上锁快照（测试）不判专辑。
  bool _mayAutoShare(MusicPlayItem item, MediaLockSnapshot? locks) {
    final MusicTrackPrivacy source = _sourcePrivacy(item);
    if (watchLocks == null || !source.mayAutoShare) return source.mayAutoShare;
    return source
        .withLibraryLocks(
          locks,
          trackUid: item.trackUid,
          albumUid: item.albumUid,
        )
        .mayAutoShare;
  }

  void _onRemoteAccessChanged() {
    if (engine.current == null) return;
    _syncPresence();
    _publishMediaSession();
    unawaited(
      engine.hideQueueItems(
        (MusicPlayItem item) =>
            isTransientMusicPath(item.path) && !_hostAuthorized(item),
      ),
    );
  }

  /// 告诉互联 host 正在听什么：在听它上锁的合集时留着权播完，播完 / 停止 / 换到别处就放掉
  /// （拍板台 design-music-private-playback）。
  void _syncRemotePlayback() {
    final InterconnectMusicHosts? hosts = InterconnectMusicHosts.instance;
    if (hosts == null) return;
    final MusicPlayItem? item = engine.ended ? null : engine.current;
    final ({String hostId, String trackUid})? track = item == null
        ? null
        : parseFushiHostMusicTrackPath(item.path);
    final MusicPlaySource? source = engine.source;
    final ({String hostId, String itemId})? from = source?.hostRef;
    final String? collection = track != null && from?.hostId == track.hostId
        ? from?.itemId
        : null;
    hosts.playbackChanged(
      track: track,
      albumId: source?.kind == MusicPlaySourceKind.serverAlbum
          ? collection
          : null,
      playlistId: source?.kind == MusicPlaySourceKind.serverPlaylist
          ? collection
          : null,
      playing: () => engine.playIntent,
    );
  }

  bool _hostAuthorized(MusicPlayItem item) {
    final String? plugin = parseMusicPluginTrackPath(item.path)?.pluginId;
    if (plugin != null) {
      return InterconnectMusicHosts.instance?.isGuestPluginOpen(plugin) == true;
    }
    final String? host = parseFushiHostMusicTrackPath(item.path)?.hostId;
    return host != null &&
        InterconnectMusicHosts.instance?.canPlay(host, item.trackUid) == true;
  }

  void _filterLockedQueue() {
    if (engine.current == null) return;
    final MediaLockSnapshot? snapshot = _locks;
    final MediaVisibility visibility = snapshot == null
        ? MediaVisibility.pending
        : MediaVisibility.fromSnapshot(snapshot);
    unawaited(
      engine.hideQueueItems((MusicPlayItem item) {
        // 本机上锁与远端的临时访问凭证分别判定。首次加载本机快照
        // 不能撤销仍有效的远端授权；远端收回授权也不取决于本机锁。
        if (isTransientMusicPath(item.path)) return !_hostAuthorized(item);
        if (MediaLockSession.instance.isUnlocked) return false;
        return _sourcePrivacy(item).locked ||
            (watchLocks != null &&
                (visibility.hidesMusicTrack(item.trackUid) ||
                    (item.albumUid != null &&
                        visibility.hidesMusicAlbum(item.albumUid!))));
      }),
    );
  }

  void _watchQueueLocks() {
    if (_locksSub != null || engine.current == null) return;
    final Stream<MediaLockSnapshot> Function(FushiDatabase db)? watch =
        watchLocks;
    if (watch == null) return;
    final FushiDatabase? db = _database();
    if (db == null) return;
    _locksSub ??= watch(db).listen(
      (MediaLockSnapshot next) {
        _locks = next;
        _filterLockedQueue();
        _onSurfacePrivacyChanged();
      },
      onError: (Object error, StackTrace stack) {
        _locks = null;
        _filterLockedQueue();
        _onSurfacePrivacyChanged();
        ErrorLogService.instance.log('MusicSession.lockWatch', error, stack);
      },
    );
  }

  bool _suppressNotification(MusicPlayItem item) {
    _watchQueueLocks();
    return !_mayAutoShare(item, _locks);
  }

  // ── 窗口外界面（锁屏 / 小组件 / 实时活动 / 伴屏）看到的曲目与封面 ──────────

  final MusicEmbeddedCoverFiles _embeddedCovers;
  bool _disposed = false;

  /// 上次问封面的那首的内嵌封面来源：换到另一首时重新核对一次文件（标签可能改过）。
  String? _surfaceEmbedded;

  /// NSFW / 上锁的判定变了：窗口外的界面都要重取（锁屏卡直接重发，其余听本会话）。
  void _onSurfacePrivacyChanged() {
    if (_disposed) return;
    _publishMediaSession();
    notifyListeners();
  }

  /// 这一首不该露在 app 窗口外（上锁的专辑 / 曲目 / 插件、互联临时授权的曲目；上锁快照还没
  /// 读到时也算）。锁屏媒体卡、桌面小组件、实时活动都据此整张不显示——即使本次会话已解锁，
  /// 窗口外仍是别人看得到的地方。
  bool hiddenFromSurfaces(MusicPlayItem item) => _suppressNotification(item);

  bool _surfaceArtHidden(MusicPlayItem item) {
    final ValueListenable<bool>? blur = _blurNsfwCovers;
    if (blur == null || _watchNsfw == null) return false;
    _ensureNsfwWatch();
    return musicMediaSessionArtHidden(
      blur: blur.value,
      snapshot: _nsfw,
      item: item,
    );
  }

  /// 窗口外界面该给 [item] 显示的封面：`http(s)://` 地址或本机图片文件；没有 / 要遮挡为 null。
  /// 锁屏媒体卡、小组件、实时活动、伴屏只从这里取，不各自读 [MusicPlayItem.coverPath]——那对
  /// 只有内嵌封面的歌恒为空（反馈 ZlmDvCTNKQ）。
  ///
  /// 内嵌封面要先提取成文件（[MusicEmbeddedCoverFiles]，后台做）：第一次问先回 null，写好后
  /// 重发媒体卡并 [notifyListeners]，各处再取一次就有了。
  String? surfaceCover(MusicPlayItem item) {
    final MusicCoverSource? source = item.coverSource;
    if (source == null || _surfaceArtHidden(item)) return null;
    final String? file = source.coverPath;
    if (file != null) {
      // 互联 host 的封面是要带钉扎证书去取的占位，窗口外的界面认不得，不能当文件路径给出去。
      return parseFushiHostMusicCoverPath(file) == null ? file : null;
    }
    final String? embedded = source.embeddedFromPath;
    if (embedded == null) return null;
    final String? ready = _embeddedCovers.pathOf(embedded);
    if (embedded != _surfaceEmbedded || !_embeddedCovers.isResolved(embedded)) {
      _surfaceEmbedded = embedded;
      unawaited(_resolveSurfaceCover(embedded, ready));
    }
    return ready;
  }

  Future<void> _resolveSurfaceCover(String embedded, String? shown) async {
    final String? path = await _embeddedCovers.resolve(embedded);
    if (_disposed || path == null || path == shown) return;
    _publishMediaSession();
    notifyListeners();
  }

  /// 没有活动会话时窗口外界面显示的最近一首：跳过不该露在窗口外的，封面同样按 NSFW 遮挡。
  Future<MusicSurfaceRecent?> recentForSurfaces() async {
    final FushiDatabase? db = _database();
    if (db == null) return null;
    final MediaLockSnapshot? locks = watchLocks == null
        ? null
        : _locks ?? await MediaLockSnapshot.load(db);
    for (final MusicRecentTrack r in await recentTracks()) {
      final MusicPlayItem item = r.item;
      if (!_mayAutoShare(item, locks)) continue;
      final bool blur = _blurNsfwCovers?.value == true && _watchNsfw != null;
      final bool hideArt =
          blur &&
          musicMediaSessionArtHidden(
            blur: true,
            snapshot: _nsfw ?? await MediaNsfwSnapshot.load(db),
            item: item,
          );
      final MusicCoverSource? source = hideArt ? null : item.coverSource;
      final String? embedded = source?.embeddedFromPath;
      final String? file = source?.coverPath;
      return (
        item: item,
        cover:
            (file != null && parseFushiHostMusicCoverPath(file) == null
                ? file
                : null) ??
            (embedded == null ? null : await _embeddedCovers.resolve(embedded)),
      );
    }
    return null;
  }

  void _publishMediaSession() {
    if (_audio.sessionOwner.value != MediaSessionOwner.music) return;
    if (!_showMediaNotification()) return;
    final FushiAudioHandler? handler = _audio.audioHandler;
    final MusicPlayItem? item = engine.current;
    if (handler == null) return;
    if (item == null || _suppressNotification(item)) {
      if (handler.mediaItem.value != null) handler.clearNotification();
      return;
    }
    // 基础信息与当前歌词行一次组成最终卡片：本方法挂在每个进度 tick 上，分两次推
    // （先无歌词卡、再有歌词卡）会让两张卡交替、去重失效，每 tick 真推两次
    // setMediaItem（BUG-4507）。
    handler.setMediaItemInfo(
      title: item.title,
      artist: item.artist,
      duration: musicMediaSessionDuration(item, engine.duration),
      // 服务器曲库的封面是 http(s) 地址（audio_service 自己下载），本地封面是文件。
      artUri: musicMediaSessionArtUri(surfaceCover(item)),
      subtitle: mediaSessionLyricLine?.call(),
    );
    handler.updatePlaybackState(
      playing: engine.isPlaying,
      position: engine.position,
      speed: engine.currentSettings.speed,
      duration: engine.duration ?? Duration.zero,
    );
  }

  /// 停止音乐并释放媒体会话。停止时的位置经 [MusicPlayerEngine.onTrackLeft] 结算播放事件与断点，
  /// 这里等它落库。
  Future<void> stop() async {
    await engine.stop();
    await _playEventWork;
    await _resumeWrites;
    if (_audio.sessionOwner.value == MediaSessionOwner.music) {
      _audio.audioHandler?.clearNotification();
      _audio.claimSession(MediaSessionOwner.none);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final StreamSubscription<Object?> s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_locksSub?.cancel());
    unawaited(_nsfwSub?.cancel());
    _blurNsfwCovers?.removeListener(_onSurfacePrivacyChanged);
    MediaLockSession.instance.unlocked.removeListener(_filterLockedQueue);
    InterconnectMusicHosts.accessRevision.removeListener(
      _onRemoteAccessChanged,
    );
    _audiobook.removeListener(_onAudiobookChanged);
    _audio.seat(MediaSessionOwner.music).onPreempted = null;
    favorites?.removeListener(notifyListeners);
    favorites?.dispose();
    appleMusicFavorites?.removeListener(notifyListeners);
    appleMusicFavorites?.dispose();
    engine.removeListener(_onEngineChanged);
    holds.dispose();
    _presence.dispose();
    unawaited(_resumeChanges.close());
    queueFeeds.dispose();
    engine.dispose();
    super.dispose();
  }
}

/// 一首曲目的动态作品事实（播放事实由 [PresencePlaybackReporter] 补）。主体的键与
/// `MediaNsfwSnapshot.isMusicItemNsfw` / `MediaLockSnapshot.isMusicTrackLocked` 的入参一致。
PresenceActivity musicPresenceActivity(
  MusicPlayItem item, {
  required DateTime startedAt,
}) => PresenceActivity(
  kind: PresenceKind.music,
  subject: PresenceMusicSubject(
    albumUid: item.albumUid,
    trackUid: item.trackUid,
    coverPath: item.coverPath,
    embeddedFromPath: item.embeddedCoverPath,
  ),
  title: item.title,
  progress: PresenceTrackProgress(artist: item.artist, album: item.album),
  startedAt: startedAt,
  studyMediaKind: kActivityMediaMusic,
  studyMediaKey: item.trackUid,
);
