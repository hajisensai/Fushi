import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_image_pause.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump_threshold.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_context.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';
import 'package:fushi/src/media/privacy/media_surface_privacy.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/presence/presence_source_playback.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/media_pref_keys.dart'
    show kReaderBookIdentifierPrefix;
import 'package:just_audio/just_audio.dart' show AudioSource;

/// 进程级常驻有声书会话（TODO-291 阶段2）。
///
/// 根因：历史上 [AudiobookPlayerController] 由 reader 页 `State` 创建、`dispose()`
/// 销毁，cue→悬浮窗/媒体通知/位置落库的同步链路也全在 reader 页里。退出书籍页 =
/// reader `dispose` = 杀播放器 + 隐藏悬浮窗 → 「退出书籍后继续听书」做不到。
///
/// [AudiobookSession] 把控制器生命周期、当前书元数据、cue→悬浮窗/通知/落库的常驻
/// 同步从 reader 页里抽出来挂到 AppModel（Riverpod 全局生命周期），让它脱离 reader
/// 页的生命周期常驻运行。reader 在场时通过 [attachReader] 注册 WebView 侧回调
/// （正文跟随高亮 / 跨章 / 边界跳句 / cue 变化）；退出 reader 时 [detachReader] 把这些
/// 回调清成「无 reader」安全默认，但**不 dispose 控制器**——音频继续播、悬浮窗继续
/// 刷字、媒体通知继续更新。只有 [stop]（用户显式停止 / 切到另一本书）才真正销毁控制器
/// 并隐藏悬浮窗 + 清通知。
///
/// 唯一持有者：除本会话外，没有任何代码应当 `dispose()` 这个控制器。reader 页只读
/// [controller] 引用喂给 play bar / 查词等 UI，不再拥有它。
class AudiobookSession extends ChangeNotifier implements SyncAudiobookPlayback {
  AudiobookSession({
    required FushiAudioHandler? Function() audioHandler,
    required bool Function() showFloatingLyric,
    required bool Function() showMediaNotification,
    required FloatingLyricStyle Function() floatingLyricStyle,
    required int Function() floatingLyricVisibleLines,
    required bool Function() floatingLyricClickLookup,
    required FloatingLyricLookupHandler onFloatingLyricLookup,
    required AudioControlStreams controlStreams,
    required FushiDatabase? Function() database,
    required StatCalendar Function() statCalendar,
    required Duration Function() studyIdleTimeout,
    int Function() audioJumpThresholdSec = _defaultAudioJumpThresholdSec,
    int Function() imagePauseSec = _defaultImagePauseSec,
    bool Function() relistenAtNormalSpeed = _defaultRelistenAtNormalSpeed,
    bool Function() pauseOnLookup = _defaultLookupSwitchOff,
    bool Function() restartSentenceAfterLookup = _defaultLookupSwitchOff,
    MediaSessionSeat? mediaSeat,
    PresenceHub? presenceHub,
    MediaSurfacePrivacy? surfacePrivacy,
  }) : _surfacePrivacy = surfacePrivacy,
       _presence = PresencePlaybackReporter(hub: presenceHub),
       _audioJumpThresholdSec = audioJumpThresholdSec,
       _imagePauseSec = imagePauseSec,
       _relistenAtNormalSpeed = relistenAtNormalSpeed,
       _pauseOnLookup = pauseOnLookup,
       _restartSentenceAfterLookup = restartSentenceAfterLookup,
       _audioHandlerGetter = audioHandler,
       _showFloatingLyric = showFloatingLyric,
       _showMediaNotification = showMediaNotification,
       _floatingLyricStyle = floatingLyricStyle,
       _floatingLyricVisibleLines = floatingLyricVisibleLines,
       _floatingLyricClickLookup = floatingLyricClickLookup,
       _onFloatingLyricLookup = onFloatingLyricLookup,
       _defaultFloatingLyricStyle = floatingLyricStyle,
       _defaultFloatingLyricLookup = onFloatingLyricLookup,
       _controlStreams = controlStreams,
       _databaseGetter = database,
       _statCalendar = statCalendar,
       _studyIdleTimeout = studyIdleTimeout,
       _mediaSeat = mediaSeat {
    mediaSeat?.onPreempted = _onMediaSessionPreempted;
    surfacePrivacy?.addListener(_onSurfacePrivacyChanged);
  }

  /// 上锁 / NSFW 在窗口外的判定来源；null = 不判（测试装置）。
  final MediaSurfacePrivacy? _surfacePrivacy;

  /// 当前这本书不该露在 app 窗口外（上锁，含快照没读完）。系统媒体卡、桌面小组件、实时
  /// 活动都据此不显示它的书名 / 作者 / 台词 / 封面，与 `MusicSession.hiddenFromSurfaces`
  /// 同口径；没有会话时为 false。
  bool get hiddenFromSurfaces {
    final SessionBookInfo? book = _book;
    return book != null && (_surfacePrivacy?.hides(book.privacyKeys) ?? false);
  }

  /// 窗口外界面该给当前这本书显示的封面；没有 / 上锁 / 要遮挡（NSFW）为 null。
  String? get surfaceCover {
    final SessionBookInfo? book = _book;
    if (book == null || hiddenFromSurfaces) return null;
    if (_surfacePrivacy?.hidesCover(book.privacyKeys) ?? false) return null;
    return book.coverPath;
  }

  /// 上锁 / NSFW 判定变了：媒体卡立刻重发（暂停时没有进度 tick 会替它重发），其余听本会话。
  void _onSurfacePrivacyChanged() {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    _setMediaItemForCurrentForm(controller);
    _syncMediaNotification(controller);
    notifyListeners();
  }

  /// Discord 动态的后台听书来源（`presence_hub.dart`）。reader 在场时由阅读器 / 漫画 /
  /// PDF 页自己报「在读这本书」，这里清空，避免同一本书两条来源。
  final PresencePlaybackReporter _presence;

  /// [_presence] 此刻报的书（换书才重置开始时间）与本次开始听的时刻。
  String? _presenceBookKey;
  DateTime? _presenceStartedAt;

  /// 有声书在系统媒体会话上的座位（与音乐 / 后台视频互斥，见 [MediaSessionOwner]）。
  /// null = 不参与仲裁（测试装置），照旧直接推通知。
  final MediaSessionSeat? _mediaSeat;

  /// 上一次控制器通知时是否在出声：只在「未播放 → 播放」翻转那一刻认领会话。不在
  /// 每次 notify 都认领——音乐认领后要等有声书的暂停落地，那之间的进度 notify 仍报
  /// 「在播」，逐次认领会把会话又抢回来、反把音乐停掉。
  bool _mediaSeatPlaying = false;

  /// 此刻能往系统媒体会话推内容的 handler：会话归别人（音乐 / 后台视频）时为 null，
  /// 有声书暂停时推的「未播放」态不会盖掉对方的锁屏卡、停书时也不会清掉对方的通知。
  FushiAudioHandler? _handler() =>
      (_mediaSeat?.held ?? true) ? _audioHandlerGetter() : null;

  /// 会话被别人抢走（音乐开播 / 视频进后台继续放声音）：有声书暂停，会话保留。
  void _onMediaSessionPreempted() {
    final AudiobookPlayerController? controller = _controller;
    if (controller != null && controller.isPlaying) {
      unawaited(controller.pause());
    }
  }

  /// 「未播放 → 播放」翻转时认领会话；持有方因此换了就重推本书的媒体卡（锁屏上
  /// 还挂着对方的卡片）。
  void _claimMediaSessionOnPlay(AudiobookPlayerController controller) {
    final bool playing = controller.isPlaying;
    final bool started = playing && !_mediaSeatPlaying;
    _mediaSeatPlaying = playing;
    if (!started) return;
    if (_mediaSeat?.claim() ?? false) _setMediaItemForCurrentForm(controller);
  }

  /// 「返回原位置」跳转距离（秒，设置项 `listening.audiobook_jump_threshold`）。闭包
  /// 注入、每次跳转读实时值：改设置对正在播的会话立即生效，不用重开书。
  final int Function() _audioJumpThresholdSec;

  static int _defaultAudioJumpThresholdSec() =>
      kAudiobookJumpThresholdSecDefault;

  /// 「往回跳时用原速重听」（设置项 `listening.relisten_normal_speed`），同样现读。
  final bool Function() _relistenAtNormalSpeed;

  static bool _defaultRelistenAtNormalSpeed() => false;

  /// 「图片暂停」秒数（全局设置 `listening.image_pause`，拍板台 SKqOPc00k6：所有书
  /// 共用）。闭包注入、每次停留现读：改设置对正在播的会话立即生效，不用重开书。
  final int Function() _imagePauseSec;

  static int _defaultImagePauseSec() => kAudiobookImagePauseSecDefault;

  /// 「查词时暂停」与「查词后从句首重播」（阅读器 / 视频 / 漫画共用的那两个设置）。
  /// 闭包注入、每次查词现读。悬浮字幕点词开的查词卡据此按住 / 放开播放，见
  /// [noteFloatingLyricLookupShown]。
  final bool Function() _pauseOnLookup;
  final bool Function() _restartSentenceAfterLookup;

  static bool _defaultLookupSwitchOff() => false;

  /// 悬浮字幕查词暂停时正在播的那一句：关卡后「从句首重播」跳回它。
  AudioCue? _floatingLyricLookupCue;

  /// 悬浮字幕点词的查词卡弹出来了：按「查词时暂停」按住播放。
  ///
  /// 悬浮字幕的查词卡都开在阅读器之外，阅读器页内弹窗那套「查词时暂停」管不到它
  /// （BUG：悬浮字幕下查词不暂停）。三条来路汇到这一处：
  /// - 桌面、阅读器不在场：app 级点词路由真要弹卡时（`routeFloatingLyricLookup` 的
  ///   `onShown`）；
  /// - 桌面、阅读器在场：阅读器的点词处理器把词交给全局查词卡之后；
  /// - Android：原生浮窗自己拉起独立进程的查词窗，经 channel 回报 `lookupShown`。
  ///
  /// 账记在控制器的主播放器按住账里（[AudiobookPlayerController.holdForFloatingLyricLookup]），
  /// 换书 / 停播时随控制器整份作废。
  void noteFloatingLyricLookupShown() {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    final AudioCue? cue = controller.currentCue;
    if (controller.holdForFloatingLyricLookup(pause: _pauseOnLookup())) {
      _floatingLyricLookupCue = cue;
    }
  }

  /// 悬浮字幕点词的查词卡关掉了：放手，欠着续播就续上。关卡信号是进程级的（别的入口
  /// 开的全局查词卡关掉也会来），没按着时控制器那边什么都不做。
  void noteFloatingLyricLookupClosed() {
    final AudioCue? cue = _floatingLyricLookupCue;
    _floatingLyricLookupCue = null;
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    unawaited(
      controller
          .releaseFloatingLyricLookup(
            restartAt: _restartSentenceAfterLookup() ? cue : null,
          )
          .catchError((Object e, StackTrace stack) {
            ErrorLogService.instance.log(
              'AudiobookSession.floatingLyricLookupResume',
              e,
              stack,
            );
          }),
    );
  }

  /// 制卡后按「关闭弹窗、不续播」关卡之前：销掉悬浮字幕查词欠的续播。
  void noteFloatingLyricLookupPauseDropped() {
    _floatingLyricLookupCue = null;
    _controller?.dropFloatingLyricLookupDebt();
  }

  final FushiAudioHandler? Function() _audioHandlerGetter;
  final bool Function() _showFloatingLyric;
  final bool Function() _showMediaNotification;
  final bool Function() _floatingLyricClickLookup;

  /// 悬浮字幕同时显示句数（1 = 只当前句；0 = 按窗口高度自动，见
  /// [floatingLyricVisibleSpan]）。闭包注入（照 floatingLyricStyle 范式），每次
  /// _syncFloatingLyric 读实时值。
  final int Function() _floatingLyricVisibleLines;
  final AudioControlStreams _controlStreams;

  /// 后台听书学习时钟的库句柄来源（BUG-2558）。闭包注入，照本类其余依赖的范式——
  /// 会话在 `AppModel` 字段初始化期构造，那时 `database` 还没 ready。返回 null =
  /// 本会话不记后台听书统计（库尚未打开 / 不关心统计的测试装置），播放本身不受影响。
  final FushiDatabase? Function() _databaseGetter;

  /// 学习时钟段 dateKey 的统计历法（激活配置的偏好，每次派生现取）。
  final StatCalendar Function() _statCalendar;

  /// 后台听书时钟的空闲门（设置项 `reading.stats_idle_timeout_minutes`）。闭包注入、
  /// 每次起表现读，与阅读器「不在建时钟时快照」同律（BUG-2213）。
  final Duration Function() _studyIdleTimeout;

  /// 悬浮窗样式来源。默认是 AppModel 注入的 app 级主题样式；reader attach 时换成
  /// reader 主题样式（深色书/竖排等），detach 时还原成默认，使后台听书也有合理样式。
  FloatingLyricStyle Function() _floatingLyricStyle;

  /// 悬浮窗（桌面）点词查词路由。app 级默认是 no-op（无 reader / 无弹窗宿主时点词忽略）；
  /// reader attach 时换成 reader 的弹窗查词，detach 时还原。
  FloatingLyricLookupHandler _onFloatingLyricLookup;

  /// app 级默认样式 / 查词（构造时固化），detach 时还原。
  final FloatingLyricStyle Function() _defaultFloatingLyricStyle;
  final FloatingLyricLookupHandler _defaultFloatingLyricLookup;

  /// 还原成 app 级默认样式 / 查词（reader detach 时调）。
  void restoreDefaultSurfaces() {
    _floatingLyricStyle = _defaultFloatingLyricStyle;
    _onFloatingLyricLookup = _defaultFloatingLyricLookup;
    // 无条件重接 channel 点词 handler：绝不能门控在 _showFloatingLyric()。悬浮条
    // 可能在偏好 show_floating_lyric=false 时被临时拉起（手动 toggle），此时若跳过
    // 重接线，channel 的 _onLookupText 会残留为已卸载 reader 页的
    // _lookupFromFloatingLyric——它 `if (!mounted) return` 会静默吞掉每一次点词
    // （tryFloatingLyricGlobalLookup 永不触发）。样式应用才需要条真在显示。
    _setupFloatingLyricHandlers();
    if (_showFloatingLyric()) {
      unawaited(applyFloatingLyricStyle());
    }
  }

  /// reader attach 时安装其主题样式 + 弹窗查词；detach 时调 [restoreDefaultSurfaces]
  /// 还原成 app 级默认。
  void installReaderSurfaces({
    required FloatingLyricStyle Function() floatingLyricStyle,
    required FloatingLyricLookupHandler onFloatingLyricLookup,
  }) {
    _floatingLyricStyle = floatingLyricStyle;
    _onFloatingLyricLookup = onFloatingLyricLookup;
    // 无条件重接 handler（同 [restoreDefaultSurfaces] 的根因）：channel 点词路由
    // 必须始终指向当前 _onFloatingLyricLookup，与偏好开关无关；只有样式应用门控在
    // 条真在显示。
    _setupFloatingLyricHandlers();
    if (_showFloatingLyric()) {
      unawaited(applyFloatingLyricStyle());
    }
  }

  AudiobookPlayerController? _controller;

  /// 当前会话来源的资源释放回调（TTS 朗读：停调度、解除缓存 pin）。在原生播放器
  /// 真正放掉之后才调——播放器还开着文件时解除 pin，淘汰就可能删到它。
  Future<void> Function()? _onReleased;

  /// start/stop 共用的生命周期队列。切书与退出可能来自页面、通知栏和数据迁移等
  /// 不同入口；串行化保证旧控制器已完成最终写入/stop/dispose 后，新一代才可发布。
  Future<void> _lifecycleTail = Future<void>.value();

  Future<T> _enqueueLifecycle<T>(Future<T> Function() operation) {
    final Completer<T> result = Completer<T>();
    _lifecycleTail = _lifecycleTail.then<void>((_) async {
      try {
        result.complete(await operation());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  /// 当前会话持有的控制器（null = 无会话）。reader / play bar / 查词只读引用。
  AudiobookPlayerController? get controller => _controller;

  AudiobookSessionCompanion? _companion;

  /// 随会话同生共死的伴随对象（起会话时由调用方的工厂造出，会话停止时释放）。漫画有声
  /// 用它持有句序驱动：阅读器离开后（后台纯听）仍要按时间表跳过页停留。
  AudiobookSessionCompanion? get companion => _companion;

  SessionBookInfo? _book;

  /// 当前会话的书元数据（null = 无会话）。供首页迷你条 / 通知 / 悬浮窗读取。
  SessionBookInfo? get book => _book;

  /// 是否有正在运行的后台听书会话。
  bool get isActive => _controller != null;

  /// 正在装载或正在停掉的书（bookKey → 几个未完的操作，BUG-6389）。[_controller] 只在
  /// 装载完成之后、停止开始之前非空，而这两头会话都还握着这本书的旧文件与旧 cue：装载要
  /// 几秒，停止要等解码器放掉句柄、把断点按库里的 cue 落盘。
  final Map<String, int> _transitioning = <String, int>{};

  /// 在 [operation] 完成之前把 [bookKey] 记为占用（调用这一刻就生效，不等排队）。
  Future<T> _whileHolding<T>(
    String bookKey,
    Future<T> Function() operation,
  ) async {
    if (bookKey.isEmpty) return operation();
    _transitioning.update(bookKey, (int n) => n + 1, ifAbsent: () => 1);
    try {
      return await operation();
    } finally {
      final int left = _transitioning[bookKey]! - 1;
      if (left == 0) {
        _transitioning.remove(bookKey);
      } else {
        _transitioning[bookKey] = left;
      }
    }
  }

  @override
  bool holdsAudiobook(String sessionBookKey) =>
      sessionBookKey.isNotEmpty &&
      ((isActive && _book?.bookKey == sessionBookKey) ||
          _transitioning.containsKey(sessionBookKey));

  /// 正在放 [sessionBookKey]（且已装载完）时跳到全书 [globalMs]：起播时没等到、随后才到的
  /// 别的设备的位置。不算用户挪的。没在放它返回 false。
  Future<bool> followAudiobookPosition(
    String sessionBookKey,
    int globalMs,
  ) async {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null || _book?.bookKey != sessionBookKey) return false;
    await controller.seekGlobalMs(globalMs, automatic: true);
    return identical(controller, _controller);
  }

  @override
  Future<void> releaseAudiobook(String sessionBookKey) =>
      stopIfPlayingAny(<String>[sessionBookKey]);

  /// 登记为同步的播放端口（[syncAudiobookPlayback]，BUG-6389）；[dispose] 时注销。
  /// 只由进程级会话的宿主（`AudiobookSessionHost`）调。
  void registerAsSyncPlayback() {
    syncAudiobookPlayback = this;
  }

  /// 当前是否有 reader 页 attach（决定 cue 同步是否驱动 WebView 高亮）。
  bool get hasReaderAttached => _reader != null;

  ReaderAudiobookView? _reader;

  // ── audioHandler 控制流订阅（进程级，脱离 reader） ─────────────────────────
  StreamSubscription<void>? _playStreamSub;
  StreamSubscription<Duration>? _seekStreamSub;
  StreamSubscription<void>? _skipNextSub;
  StreamSubscription<void>? _skipPrevSub;
  StreamSubscription<void>? _floatingLyricSub;

  /// 跳句/快进秒数：play bar 与控制流共用的步长读取（从 reader source 单例读，detach
  /// 后仍可读，故由调用方注入闭包，避免会话直接依赖 reader page）。
  int Function() skipActionSeconds = () => 0;

  /// 悬浮窗关闭后落偏好的回调（设置 show_floating_lyric=false），由 AppModel 注入。
  Future<void> Function()? onFloatingLyricClosePersist;

  /// 悬浮窗上次的窗口矩形（Windows；null = 平台默认位置）。AppModel 注入。
  FloatingLyricWindowRect? Function()? floatingLyricWindowRect;

  /// 用户拖动 / 缩放悬浮窗后的持久化回调（AppModel 注入）。
  Future<void> Function(FloatingLyricWindowRect rect)?
  onFloatingLyricBoundsPersist;

  /// 启动一个后台听书会话：创建并 load 控制器、装 persist 回调、订阅 cue 变化与
  /// audioHandler 控制流、按偏好拉起悬浮窗 / 媒体通知。
  ///
  /// 若已有同一本书（[SessionBookInfo.bookKey] 相同）的活动会话，直接复用既有控制器
  /// （reader 重进 / 书架重复点不重复加载）。切到另一本书时先 [stop] 旧会话再起新会话
  /// （用户决策：同一时刻只一本有声书会话）。
  ///
  /// 返回拿到的控制器；加载失败 rethrow（不留半成品会话）。
  Future<AudiobookPlayerController?> start({
    required SessionBookInfo info,
    required List<File> audioFiles,
    required SessionPrefs prefs,
    required SessionPersistCallbacks persist,
    List<AudioCue> cues = const <AudioCue>[],
    List<AudioSource>? audioSources,
    AudiobookRemotePlayback? remote,
    Future<void> Function()? onReleased,
    AudiobookSessionCompanionFactory? companion,
  }) => _whileHolding(
    info.bookKey,
    () => _enqueueLifecycle<AudiobookPlayerController?>(
      () => _startInternal(
        info: info,
        audioFiles: audioFiles,
        prefs: prefs,
        persist: persist,
        cues: cues,
        audioSources: audioSources,
        remote: remote,
        onReleased: onReleased,
        companion: companion,
      ),
    ),
  );

  Future<AudiobookPlayerController?> _startInternal({
    required SessionBookInfo info,
    required List<File> audioFiles,
    required SessionPrefs prefs,
    required SessionPersistCallbacks persist,
    required List<AudioCue> cues,
    List<AudioSource>? audioSources,
    AudiobookRemotePlayback? remote,
    Future<void> Function()? onReleased,
    AudiobookSessionCompanionFactory? companion,
  }) async {
    // 先把上锁 / NSFW 快照读起来，装媒体卡时多半已就绪。
    _surfacePrivacy?.ensureWatching();
    // 远端书：流式音源与句子回放 / 制卡的取音频都由 [remote] 提供；它的释放串在
    // 调用方的释放回调前面，会话结束（含加载失败）时一并收束。
    if (remote != null) {
      final Future<void> Function()? callerReleased = onReleased;
      onReleased = () async {
        await remote.release();
        await callerReleased?.call();
      };
    }
    final AudiobookPlayerController? existing = _controller;
    // 同书复用只对录音有声书成立：同一本 EPUB 的录音有声书与 TTS 朗读是两种会话，
    // 互相顶替、或重新开始朗读时都必须重新加载。
    // 播放端自排 cue 的会话（[SessionBookInfo.cueLayoutId]）只在布局完全相同时复用：
    // 漫画有声补回一句 / 换了节奏，播放列表与 cue 都变了，必须重新加载。
    if (existing != null &&
        _book?.bookKey == info.bookKey &&
        !(_book?.isTtsSource ?? false) &&
        !info.isTtsSource &&
        _book?.cueLayoutId == info.cueLayoutId) {
      // 同书复用：刷新元数据（封面/标题可能更新过）后直接返回。
      _book = info;
      _rewirePersist(existing, persist);
      _syncPresence();
      notifyListeners();
      return existing;
    }
    if (existing != null) {
      // 切书：顶掉旧会话。
      await _stopHolding();
    }

    final AudiobookPlayerController controller = AudiobookPlayerController()
      ..audioJumpThresholdSec = _audioJumpThresholdSec
      ..imagePauseSecReader = _imagePauseSec
      ..relistenAtNormalSpeed = _relistenAtNormalSpeed;
    // BUG-2330：全书 cue 必须在 load **之前**灌进去——load 恢复保存位置时要靠
    // cue 推出的各文件时长把全书毫秒拆成（文件下标, 文件内偏移），否则多文件书
    // 只能裸 seek 进文件 0。setAllBookCues 不碰播放器，提前调无副作用；按位置解析
    // currentCue 的 setChapterCues 仍留在 load 之后（见下）。
    if (cues.isNotEmpty) controller.setAllBookCues(cues);
    try {
      await controller.load(
        audiobook: info.audiobook,
        audioFiles: audioFiles,
        audioSources: audioSources ?? remote?.buildSources(),
        remotePlayback: remote,
        initialFollowAudio: prefs.followAudio,
        initialDelayMs: prefs.delayMs,
        initialSpeed: prefs.speed,
        initialPositionMs: prefs.positionMs,
        initialVolume: prefs.volume,
      );
    } catch (e) {
      controller.dispose();
      await onReleased?.call();
      rethrow;
    }

    // 后台听书无 reader 灌 cue。把解析好的全书 cue 喂进控制器：load() 已 seek 到
    // initialPositionMs，setChapterCues 内部立即按当前位置 _updateCurrentCue 解析
    // currentCue，使悬浮窗在首次开启（无需进书）即有字（TODO-354 根因②）。reader
    // 后续 attach 时仍会按章节重新 setChapterCues 覆盖，行为不变。cues 为空（如 reader
    // 自己接管 cue 加载的路径）时不动控制器，保留既有逻辑。
    if (cues.isNotEmpty) {
      controller.setChapterCues(cues);
    }

    _rewirePersist(controller, persist);
    controller.addListener(_onControllerChanged);
    controller.displayCueChanged.addListener(_onDisplayCueChanged);
    _controller = controller;
    _mediaSeatPlaying = false;
    _book = info;
    _onReleased = onReleased;
    _companion = companion?.call(controller);
    _watchStoredCues();

    // 远端书：后台接上进度同步（开会话 / 续播 / 定期写回）。不 await——开书不能等
    // 服务器；它的失败只记日志，绝不影响播放。
    if (remote != null) {
      unawaited(
        remote
            .attach(
              RemotePlaybackHost(
                isPlaying: () => controller.isPlaying,
                filePosition: () => controller.currentFilePosition,
                restoreTo: (int fileIndex, int positionMs) =>
                    controller.restoreToFileOffset(
                      fileIndex: fileIndex,
                      positionMs: positionMs,
                    ),
                addListener: controller.addListener,
                removeListener: controller.removeListener,
              ),
            )
            .catchError((Object e, StackTrace stack) {
              ErrorLogService.instance.log(
                'AudiobookSession.remoteAttach',
                e,
                stack,
              );
            }),
      );
    }

    _subscribeControlStreams(controller);
    _syncPresence();
    await _startBackgroundSurfaces(controller);

    notifyListeners();
    return controller;
  }

  void _rewirePersist(
    AudiobookPlayerController controller,
    SessionPersistCallbacks persist,
  ) {
    controller.onPositionWrite = persist.onPositionWrite;
    controller.onDelayPersist = persist.onDelayPersist;
    controller.onSpeedPersist = persist.onSpeedPersist;
    controller.onVolumePersist = persist.onVolumePersist;
    controller.onFollowAudioPersist = persist.onFollowAudioPersist;
  }

  /// 装 reader WebView 侧回调：正文跟随高亮 / 跨章导航 / 边界跳句 / cue 变化。
  /// 只在 reader 在场期间生效。重复 attach（同一 reader 重建）覆盖即可。
  void attachReader(ReaderAudiobookView reader) {
    final AudiobookPlayerController? controller = _controller;
    _reader = reader;
    if (controller != null) {
      controller.getCurrentReaderSection = reader.getCurrentReaderSection;
      controller.onCrossChapter = reader.onCueCrossChapter;
      controller.onBoundarySkip = reader.onBoundarySkip;
      // BUG-1107：显式跳句（skipToCue 漏斗）→ reader 抬阅读统计字数水位到目标
      // cue（音频跳过的段落不算已读）。
      controller.onExplicitCueJump = reader.onExplicitCueJump;
      controller.onUserAudioSeek = reader.onUserAudioSeek;
      // 大跨度音频跳转（拖进度 / 点句 / 章节定位）→ reader 记「跳转回退」出发点。
      controller.onBeforeAudioJump = reader.onBeforeAudioJump;
    }
    // BUG-2558：reader 接手统计，后台听书那只必须停——否则同一段时间两只时钟各记一遍。
    _syncStudyClockRunState();
    _syncPresence();
  }

  /// 退出 reader：把 WebView 侧回调清成「无 reader」安全默认，但不 dispose 控制器。
  ///
  /// - [getCurrentReaderSection] 返回 -1 → [AudiobookPlayerController]
  ///   `shouldFollowAudioAcrossChapter` 的 `currentSec < 0` 分支命中，跨章守卫天然不动作
  ///   （没有 WebView 可跳）。
  /// - [onCrossChapter] / [onBoundarySkip] 置 null（边界跳句退化为不跨章）。
  /// 只清这个 reader（避免新 reader attach 后旧 reader 的 detach 误清）。
  void detachReader(ReaderAudiobookView reader) {
    if (!identical(_reader, reader)) return;
    _reader = null;
    final AudiobookPlayerController? controller = _controller;
    if (controller != null) {
      controller.getCurrentReaderSection = () => -1;
      controller.onCrossChapter = null;
      controller.onBoundarySkip = null;
      controller.onExplicitCueJump = null;
      controller.onUserAudioSeek = null;
      controller.onBeforeAudioJump = null;
      // 分页「读到页边就翻」的句内观察回调指向这个 reader 的 WebView，一并撤掉。
      controller.clearCueEdgeWatch();
      // 离开 reader 时把跨章守卫复位，避免 reader 在跳章 await 中途离开导致
      // _chapterTransition 卡 true，会话继续播却永不推进 cue。
      controller.cancelChapterTransition();
    }
    // 退 reader 后悬浮窗换回 app 级默认主题样式 + 默认查词（桌面后台听书点词无弹窗宿主）。
    restoreDefaultSurfaces();
    // BUG-2558：reader 走了，若还在播就由本会话接手计时（「退出书籍页继续听」那一段）。
    _syncStudyClockRunState();
    _syncPresence();
  }

  /// 显式停止会话：dispose 控制器、隐藏悬浮窗、清媒体通知、取消订阅。
  ///
  /// **契约（BUG-1273）**：调用方**不得**在「用户按返回」这类交互关键路径上 await
  /// 本方法。它返回的 Future 覆盖 [_stopInternal] 全程——排队等前序生命周期操作
  /// （[_enqueueLifecycle]）+ 停 native 播放器 + 销毁解码器 + 关悬浮窗/通知。这段
  /// 耗时不可控，而且**只有播放态才真正干活**（没播放时 native 平台压根没激活，
  /// 停止几乎瞬时返回），所以 await 它的交互路径只在播放中卡住。
  ///
  /// 阅读器退出（`onSourcePagePop`）改为 `unawaited(stop())`：会话可见状态
  /// （`isActive` / `book`，书架 NowListeningMiniBar 读它）在 [_stopInternal] 的
  /// 首段就清空并 `notifyListeners()`，那一步只隔一个微任务、远早于 pop 动画首帧，
  /// TODO-831 的「不闪播放条」不受影响；native 资源释放与「用户已经离开这一页」
  /// 没有因果关系，不该挡着 `nav.pop()`。
  ///
  /// 需要「资源真已释放」语义的调用方（如数据根迁移 TODO-1212，rename 前必须确认
  /// 音频文件句柄已放）才 await 全程。
  Future<void> stop() async {
    await _enqueueLifecycle<void>(_stopHolding);
  }

  /// 正在播（或正在装载 / 正在停）的书如果在 [bookKeys] 里，就先停掉会话并**真等到句柄
  /// 放掉**（[stop] 内部 `await disposeAndRelease()`）；否则空操作。排进生命周期队列之后
  /// 再看是哪本：装载中的等它装完再停，期间已切到别的书就不停别人。
  ///
  /// 删除条目 + 「同时删除本地文件」的必经前置：不先停止引用就销毁实体，Windows 上
  /// 音频文件句柄还开着，`File.delete()` 直接 errno 32——用户看到「删除成功」，回头
  /// 发现盘上一个文件没少。
  ///
  /// [bookKeys] 要按 [SessionBookInfo.bookKey] 的口径给：EPUB 有声书是 EPUB 的
  /// bookKey，纯字幕书是 srt_books 的 uid（见 `AudiobookSessionLauncher`）。调用方
  /// 两种都塞进来即可，多给的键不会误伤——只有当前正在播的那个才可能命中。
  Future<void> stopIfPlayingAny(Iterable<String> bookKeys) async {
    if (!bookKeys.any(holdsAudiobook)) return;
    await _enqueueLifecycle<void>(() async {
      if (isActive && bookKeys.contains(_book?.bookKey)) await _stopHolding();
    });
  }

  Future<void> _stopHolding() =>
      _whileHolding(_book?.bookKey ?? '', _stopInternal);

  Future<void> _stopInternal() async {
    final AudiobookPlayerController? controller = _controller;
    final SessionBookInfo? stoppingBook = _book;
    final Future<void> Function()? onReleased = _onReleased;
    _onReleased = null;
    // BUG-2558：在 _book / _controller 被清空**之前**结算后台听书时钟——清空之后判据
    // 恒 false，但那时已经没人持有这只时钟了。
    _retireStudyClock();
    _storedCuesSub?.cancel();
    _storedCuesSub = null;
    final AudiobookSessionCompanion? companion = _companion;
    _companion = null;
    companion?.dispose();
    _reader = null;
    _controller = null;
    _book = null;
    _syncPresence();
    // TODO-831：同步清空 _book/_controller 后立即通知一次，让监听者（书架
    // NowListeningMiniBar）在下面 await stopPlayback / _stopBackgroundSurfaces
    // 之前就见到空会话并收起，不必等末尾那次 notifyListeners。止声/释放解码器的
    // 既有顺序（stopPlayback→dispose，BUG-278/367）不变；末尾 notifyListeners
    // 保留，覆盖 await 期间可能产生的其它监听者。
    notifyListeners();

    _playStreamSub?.cancel();
    _seekStreamSub?.cancel();
    _skipNextSub?.cancel();
    _skipPrevSub?.cancel();
    _floatingLyricSub?.cancel();
    _playStreamSub = null;
    _seekStreamSub = null;
    _skipNextSub = null;
    _skipPrevSub = null;
    _floatingLyricSub = null;

    Object? firstError;
    StackTrace? firstStack;
    void remember(Object error, StackTrace stack) {
      firstError ??= error;
      firstStack ??= stack;
    }

    if (controller != null) {
      controller.removeListener(_onControllerChanged);
      controller.displayCueChanged.removeListener(_onDisplayCueChanged);
      // BUG-278/TODO-367：dispose 前必须真正 stop（释放 native 解码器止声），不能
      // 只 pause（pause 保留解码器，紧随的同步 dispose 又抢不过异步平台拆除，
      // Android 上表现为停止后仍在响）。stopPlayback 可 await 到平台切换 settle，
      // 也 force-flush 位置；之后 dispose 不再与异步平台切换竞争。
      try {
        await controller.stopPlayback();
      } catch (error, stack) {
        remember(error, stack);
      }
      // BUG-3197：stopPlayback 落库的是按**控制器手里那份 cue** 编码的全书毫秒。
      // 会话期间字幕被换过（阅读器内 / 书架重新导入字幕）时，库里已经是新 cue，
      // 仓库层也已把存着的进度换成新编码；旧编码那次落库若留着，下一次开书按
      // 新 cue 一拆就落到别的文件 / 偏移——「重新导入字幕后听书进度被重置」。
      // stop 之后（不是之前：stopPlayback 必须在本段同步进入，它的同步采样与
      // 位置写接链不能被一次读库推到异步缺口之后）按库里那份 cue 把 stop 采样的
      // 位置重新编码再落一次，真实时间位置（文件下标 + 文件内偏移）不变。
      try {
        await _reencodeAgainstStoredCues(controller, stoppingBook);
      } catch (error, stack) {
        ErrorLogService.instance.log(
          'AudiobookSession.reencodeAgainstStoredCues',
          error,
          stack,
        );
      }
      // TODO-1212：用可 await 的 disposeAndRelease 取代同步 dispose()——后者的
      // `_player.dispose()` 是 fire-and-forget，返回时 libmpv 音频文件句柄仍在异步
      // 释放中；数据根迁移在停音频后立即 rename 数据根，句柄未放会撞「文件被占用」。
      // disposeAndRelease 先 `await _player.dispose()` 真放掉句柄再返回。
      try {
        await controller.disposeAndRelease();
      } catch (error, stack) {
        remember(error, stack);
      }
    }
    if (onReleased != null) {
      try {
        await onReleased();
      } catch (error, stack) {
        remember(error, stack);
      }
    }

    try {
      await _stopBackgroundSurfaces();
    } catch (error, stack) {
      remember(error, stack);
    }
    notifyListeners();
    final Object? error = firstError;
    if (error != null) {
      Error.throwWithStackTrace(error, firstStack!);
    }
  }

  /// 监听 cue 表的提交（BUG-3251）：正在播的这本书的字幕被整组替换（书架重新导入 /
  /// 重新匹配 / 互联「只更新字幕」）时，立即把库里的新 cue 交给活控制器，周期位置
  /// 写入从此按新 cue 编码。此前要等到 [stop] 才换编码（BUG-3197），期间 app 被直接
  /// 杀掉，库里留下的就是旧编码，下次开书按新 cue 一拆，断点落到别的文件 / 偏移。
  /// 仓库层把「换 cue + 换算库里进度」放在同一事务里，提交通知一定晚于换算。
  ///
  /// 只跟**这本书自己的** cue（[AudiobookCueStore.watch]）：导入 / 互联写别的书不重读。
  /// 订阅时先到的那一份补上「取完启动材料到起好会话」之间换过的字幕。
  StreamSubscription<List<AudioCue>>? _storedCuesSub;

  void _watchStoredCues() {
    _storedCuesSub?.cancel();
    _storedCuesSub = null;
    final FushiDatabase? db = _databaseGetter();
    final SessionBookInfo? book = _book;
    if (db == null || book == null || book.bookKey.isEmpty) return;
    // TTS 朗读的 cue 不在库里：库里那份是同一本书的录音有声书（或为空），不能拿来
    // 覆盖朗读会话的时间轴。播放端自排 cue 的会话（漫画有声）同理：库里是另一种编码。
    if (book.isTtsSource || book.cueLayoutId != null) return;
    _storedCuesSub = AudiobookCueStore.of(db)
        .watch(_cueOwnerOf(book))
        .listen(
          // 换书 / 停播会撤掉订阅，到这里的一定是在播这本的。
          (List<AudioCue> stored) => _controller?.adoptReplacedBookCues(stored),
          onError: (Object error, StackTrace stack) => ErrorLogService.instance
              .log('AudiobookSession.adoptStoredCues', error, stack),
        );
  }

  /// 这本书的 cue 归谁：字幕书按 uid，EPUB 有声书按 bookKey（与
  /// `AudiobookSessionLauncher` / 阅读器灌 cue 同一份共享仓）。
  static AudiobookCueOwner _cueOwnerOf(SessionBookInfo book) =>
      book.isSrtBookSource
      ? AudiobookCueOwner.srtBook(book.bookKey)
      : AudiobookCueOwner.book(book.bookKey);

  /// BUG-3197：按库里当前那份全书 cue 给 [controller] 的 stop 位置换编码（仅当
  /// 两者推出的文件时长不同，即会话期间字幕被整组替换过）。cue 的命名空间与
  /// `AudiobookSessionLauncher` / 阅读器灌 cue 同源：字幕书按 uid 取扁平 cue，
  /// EPUB 有声书按 bookKey 取全书 cue。
  Future<void> _reencodeAgainstStoredCues(
    AudiobookPlayerController controller,
    SessionBookInfo? book,
  ) async {
    final FushiDatabase? db = _databaseGetter();
    if (db == null || book == null || book.bookKey.isEmpty) return;
    if (book.isTtsSource || book.cueLayoutId != null) return;
    final List<AudioCue> stored = await AudiobookCueStore.of(
      db,
    ).cuesOf(_cueOwnerOf(book));
    await controller.reencodeStoppedPositionForCues(stored);
  }

  // ── 后台听书的学习统计（BUG-2558） ──────────────────────────────────────

  /// **reader 不在场**期间的后台听书学习时钟（BUG-2558）。
  ///
  /// 阅读器那只时钟随 reader 页 `dispose` 一起 `detach()`，于是「退出书籍页 → 锁屏 →
  /// 经媒体中心继续听」这整段过去**没有任何统计写入方**（`docs/plans/2026-09-06-
  /// read-unit-ledger.md` 已记为已知缺口）。本时钟补的就是这一段。
  ///
  /// **与阅读器那只时钟互斥，不是并存**：判据里的 [hasReaderAttached] 保证同一时刻
  /// 至多一只在跑。reader 在场时（哪怕 app 已切后台）由阅读器那只负责，它自己的判据
  /// [studyClockMayRun] 里有同一条「有声书在播则豁免生命周期停表」的豁免；reader 一
  /// 走，交接到这只。两只同时跑就是同一段时间记两遍。
  ///
  /// 只记时长、不记字数：后台没有正文视口，`ReadUnitLedger` 的「翻走即计」无从谈起
  /// （与视频域只计时不计字同律）。身份用 [SessionBookInfo.studyMediaKey]，与阅读器
  /// 同源，所以同一本书前后台听的时长落在同一条统计身份上。
  StudyClock? _studyClock;

  /// 本时钟此刻可跑：reader 不在场 + 有书 + **真在出声**。
  ///
  /// 「在出声」而不是「会话还活着」：媒体中心 / 耳机键按下暂停后会话仍在（通知还挂着、
  /// 随时可续播），但那不是学习时间。用户要的正是这条——后台把有声书停了，统计跟着停。
  bool get _studyClockMayRun =>
      !hasReaderAttached && _book != null && (_controller?.isPlaying ?? false);

  /// 取（必要时建）后台听书时钟。换书时 [_stopInternal] 已把上一只结算掉并置空，
  /// 所以这里建出来的一定绑当前这本书。
  StudyClock? _ensureStudyClock() {
    final SessionBookInfo? book = _book;
    if (book == null) return null;
    final FushiDatabase? db = _databaseGetter();
    if (db == null) return null;
    return _studyClock ??= StudyClock(
      database: db,
      calendar: _statCalendar,
      mediaKind: kActivityMediaBook,
      mediaKey: book.studyMediaKey,
      title: book.title,
      format: book.format.dbValue,
      onWriteError: (Object e, StackTrace st) =>
          ErrorLogService.instance.log('StudyClock.write(audiobook-bg)', e, st),
      handOffWrite: ExitFlushRegistry.instance.run,
    );
  }

  /// 把后台听书时钟对齐到判据（可跑 start、不可跑 stop，两边都对已是该状态的幂等）。
  ///
  /// 调用点必须覆盖判据三个输入的**每一次**翻转：播放态（[_onControllerChanged]，
  /// just_audio 的 `playingStream` 经控制器 notify 传到这里）、reader 在场
  /// （[attachReader] / [detachReader]）、书（[_stopInternal] 单独结算）。
  void _syncStudyClockRunState() {
    if (_studyClockMayRun) {
      final StudyClock? clock = _ensureStudyClock();
      if (clock == null) return;
      // 空闲门每次从设置刷，不在建时钟时快照（与阅读器 `_ensureStudyClock` 同律，
      // BUG-2213）。后台听书唯一的喂门输入是 cue 推进，见 [_touchStudyClockIfPlaying]。
      clock.idleTimeout = _studyIdleTimeout();
      clock.start();
    } else {
      unawaited(_studyClock?.stop());
    }
  }

  /// 后台听书时钟此刻是否在走（行为测试用；生产代码不读）。
  @visibleForTesting
  bool get debugBackgroundStudyClockRunning => _studyClock?.isRunning ?? false;

  /// 播放中每次 cue 推进喂一次空闲门（BUG-2212 同律：后台听书没有滚动回传，不喂门
  /// 的话听一小时只记到空闲门那 10 分钟）。
  void _touchStudyClockIfPlaying(AudiobookPlayerController controller) {
    if (!controller.isPlaying) return;
    _studyClock?.touch();
  }

  /// 把 Discord 动态对齐到「后台在听哪本书」：有书、有控制器、reader 不在场才报；播放 /
  /// 暂停 / 跳转由上报器按锚点判（控制器每次 notify 经这里采样，内容不变不重报）。
  void _syncPresence() {
    final SessionBookInfo? book = _book;
    final AudiobookPlayerController? controller = _controller;
    if (book == null || controller == null || hasReaderAttached) {
      if (book == null) {
        _presenceBookKey = null;
        _presenceStartedAt = null;
      }
      if (_presence.base != null) _presence.clear();
      return;
    }
    if (_presenceBookKey != book.bookKey) {
      _presenceBookKey = book.bookKey;
      _presenceStartedAt = DateTime.now();
    }
    final int fileIndex = controller.currentFilePosition.fileIndex;
    // 漫画有声 / TTS 的「文件」是播放端排的静音条目 / 合成句，不是章。
    final int fileCount = book.cueLayoutId == null && !book.isTtsSource
        ? controller.audioFiles.length
        : 0;
    _presence.report(
      audiobookPresenceActivity(
        book,
        startedAt: _presenceStartedAt,
        fileIndex: fileCount > 1 ? fileIndex : null,
        fileCount: fileCount > 1 ? fileCount : null,
      ),
      isPlaying: () => controller.isPlaying,
      // 全书轴，与 totalDuration 同一时基。
      position: () => _displayPosition(controller.globalPosition),
      duration: () => controller.totalDuration,
      // 对方按墙钟外推进度：要声音实际走的速度。
      speed: () => controller.actualSpeed,
    );
  }

  /// 本会话唯一的显示汇点（`fushi_seek_target_unwrap` 账本登记的那一处）：最佳已知位置
  /// （有 seek 在途时就是目标）交给进度显示——媒体通知（文件内）与 Discord 动态（全书轴）。
  /// 只给显示用；持久化 / wire / 播放器命令不得经这里取位置。
  static Duration _displayPosition(BestKnownPositionMs at) =>
      Duration(milliseconds: at.sinkMs);

  /// Discord 动态此刻报的内容（测试用；生产代码不读）。
  @visibleForTesting
  PresenceActivity? get debugPresenceActivity => _presence.reported;

  /// 结算并放掉后台听书时钟（换书 / 显式停会话 / 释放会话）。
  ///
  /// 同步段（结算 + 封段）在 `stop()` 的首个 await 之前完成，所以这里 `unawaited`
  /// 只是不等落库那一步——与阅读器 [_syncStudyClockRunState] 的用法同律。
  void _retireStudyClock() {
    final StudyClock? clock = _studyClock;
    _studyClock = null;
    if (clock != null) unawaited(clock.stop());
  }

  // ── 控制器 cue 变化的常驻同步 ────────────────────────────────────────────

  void _onControllerChanged() {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    // reader 在场：把 cue 变化转给 reader（WebView 高亮 / lyrics 等），由 reader 自己
    // 决定怎么动 WebView——保留全部既有行为（BUG-060/061/069/072 等）。
    _reader?.onReaderCueChanged();
    // 常驻同步：悬浮窗 + 媒体通知。即便没有 reader（退书后台听书）也照刷。
    _syncFloatingLyric(controller);
    _claimMediaSessionOnPlay(controller);
    _syncMediaNotification(controller);
    // BUG-2558：控制器的 notify 覆盖播放态翻转（`playingStream`）与 cue 推进两件事，
    // 正好是后台听书统计需要的两个信号——起停表对齐判据、播放中喂空闲门。
    _syncStudyClockRunState();
    _touchStudyClockIfPlaying(controller);
    _syncPresence();
    // 给迷你条 / 任何 session 监听者一次刷新（播放态 / cue 文本变了）。
    notifyListeners();
  }

  /// 只有显示句换了（句间静音里提前切到下一句，novel-15）：刷显示面——悬浮字幕、
  /// 媒体通知副标题、迷你条（session 监听者）。不转给 reader：正文高亮在 gap 里按
  /// hold 契约停在上一句。
  void _onDisplayCueChanged() {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    _syncFloatingLyric(controller);
    _syncMediaNotification(controller);
    notifyListeners();
  }

  void _syncFloatingLyric(AudiobookPlayerController controller) {
    if (!_showFloatingLyric()) return;
    final ({int before, int after}) span = floatingLyricVisibleSpan(
      _floatingLyricVisibleLines(),
      autoFillsWindow: !Platform.isAndroid,
    );
    if (span.before == 0 && span.after == 0) {
      // 单句：payload 只有 text（无行标记键）。改用 display cue
      // （TODO-1065, BUG-509）：音频引子期先显示首句、句间 gap 提前显示下一句，
      // 消除首句空窗 / 「等上一句播完才出现」。reader 高亮仍用 currentCue，不受影响。
      final AudioCue? cue = controller.displayCueForFloatingLyric;
      FloatingLyricChannel.updateText(cue?.text ?? '');
    } else {
      // 多句：与 lyrics.part.dart 同源的列表/索引选择（全书快照优先，否则章内），
      // 切上下文窗口 → 组装多行块 + 当前行块内区间，推给原生渲染。
      final List<AudioCue> cues = controller.allBookCuesSnapshot.isNotEmpty
          ? controller.allBookCuesSnapshot
          : controller.chapterCuesSnapshot;
      // display cue 在选定列表中的下标（TODO-1065, BUG-509）：与 N=0 分支同源，
      // 首句前=首句、gap=下一句，让上下文窗口在引子期 / gap 也对齐即将播的句。
      final int index = controller.displayCueIndexIn(cues);
      final FloatingLyricBlock block = buildFloatingLyricBlockRange(
        cues: cues,
        index: index,
        before: span.before,
        after: span.after,
      );
      FloatingLyricChannel.updateText(
        block.text,
        currentLineStart: block.start,
        currentLineLength: block.length,
      );
    }
    FloatingLyricChannel.setPlaybackState(playing: controller.isPlaying);
  }

  /// 设置页改同时显示句数后即时重推悬浮字幕文本（对称 [applyFloatingLyricStyle]）。
  /// 无活动会话时为 no-op（幂等）。
  Future<void> resyncFloatingLyricText() async {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    _syncFloatingLyric(controller);
  }

  /// 把播放态推给 audio_service。「显示媒体通知」开关只决定通知的**形态**，不决定
  /// 推不推（BUG-3777 A）：Android 的前台服务与 PARTIAL_WAKE_LOCK 只在播放态
  /// 「未播放→播放」翻转时建立，不推就没有前台服务、后台久播必被系统冻结；Android
  /// 也不允许无通知的媒体前台服务。所以关着时推最简形态（只有书名 + 播放 / 暂停），
  /// 开着时推完整形态（封面 / 进度条 / 上下句 / 悬浮字幕键 / 当前句副标题）。
  void _syncMediaNotification(AudiobookPlayerController controller) {
    final FushiAudioHandler? handler = _handler();
    if (handler == null) return;
    final bool full = _showsFullMediaCard;
    handler.updatePlaybackState(
      playing: controller.isPlaying,
      // 文件内位置，与 duration 同一时基。
      position: _displayPosition(controller.currentFilePosition),
      // 系统按它外推进度条：要声音实际走的速度。
      speed: controller.actualSpeed,
      duration: controller.duration,
      minimal: !full,
    );
    if (!full) return;
    // 锁屏/媒体通知副标题同属「显示意图」（TODO-1065, BUG-509）：用 display cue
    // 让引子期先显示首句、gap 提前显示下一句。不涉及高亮/进度语义。
    final AudioCue? cue = controller.displayCueForFloatingLyric;
    if (cue != null) {
      handler.updateNotificationSubtitle(
        title: _book?.title ?? 'Fushi',
        subtitle: cue.text,
      );
    }
  }

  // ── 后台表面（悬浮窗 / 通知 / 控制流） ──────────────────────────────────

  Future<void> _startBackgroundSurfaces(
    AudiobookPlayerController controller,
  ) async {
    if (_showFloatingLyric()) {
      final bool canDraw = await FloatingLyricChannel.canDrawOverlays();
      if (canDraw) {
        await showFloatingLyricOverlay();
        _syncFloatingLyric(controller);
      }
    }
    _setMediaItemForCurrentForm(controller);
    _syncMediaNotification(controller);
  }

  Future<void> _stopBackgroundSurfaces() async {
    FloatingLyricChannel.clearEventHandlers();
    await FloatingLyricChannel.hide();
    _handler()?.clearNotification();
    _mediaSeat?.release();
  }

  void _subscribeControlStreams(AudiobookPlayerController controller) {
    _playStreamSub?.cancel();
    _seekStreamSub?.cancel();
    _skipNextSub?.cancel();
    _skipPrevSub?.cancel();
    _floatingLyricSub?.cancel();
    _playStreamSub = _controlStreams.playIntentStream.listen(
      (MediaPlayIntent intent) => applyMediaPlayIntent(controller, intent),
    );
    _seekStreamSub = _controlStreams.seekStream.listen((Duration pos) {
      controller.seekMs(pos.inMilliseconds);
    });
    _skipNextSub = _controlStreams.skipNextStream.listen((_) {
      final int s = skipActionSeconds();
      if (s == 0 && (_companion?.skipLine(1) ?? false)) return;
      if (s == 0) {
        controller.skipToNextCue();
      } else {
        controller.seekRelative(s);
      }
    });
    _skipPrevSub = _controlStreams.skipPreviousStream.listen((_) {
      final int s = skipActionSeconds();
      if (s == 0 && (_companion?.skipLine(-1) ?? false)) return;
      if (s == 0) {
        controller.skipToPrevCue();
      } else {
        controller.seekRelative(-s);
      }
    });
    _floatingLyricSub = _controlStreams.toggleFloatingLyricStream.listen((_) {
      // 通知栏 custom action 翻转悬浮窗：当前显隐状态由偏好决定，调用方注入翻转逻辑。
      onToggleFloatingLyricFromNotification?.call();
    });
  }

  /// 通知栏「悬浮字幕」custom action 的翻转回调（AppModel 注入，含偏好读写 + 提示）。
  Future<void> Function()? onToggleFloatingLyricFromNotification;

  // ── 悬浮窗显隐（会话级，样式由注入的 styleGetter 提供） ─────────────────

  /// 拉起悬浮窗并装事件处理器。供 [start]（按偏好自动拉起）与 [toggleFloatingLyric]
  /// （用户手动开）共用。返回 false = 显示失败（缺权限 / 窗口创建失败）。
  Future<bool> showFloatingLyricOverlay() async {
    final FloatingLyricStyle style = _floatingLyricStyle();
    final bool shown = await FloatingLyricChannel.show(
      fontSize: style.fontSize,
      textColor: style.textColor,
      bgColor: style.bgColor,
      buttonTextColor: style.buttonTextColor,
      buttonBgColor: style.buttonBgColor,
      highlightColor: style.highlightColor,
      activeColor: style.activeColor,
      cornerRadius: style.cornerRadius,
      windowWidth: style.windowWidth,
      clickLookupEnabled: _floatingLyricClickLookup(),
      slotTooltips: _slotTooltips,
      rect: floatingLyricWindowRect?.call(),
      styleExtras: style.nativeStyleArgs,
    );
    if (!shown) return false;
    await _applyFloatingLyricStyle(style);
    _setupFloatingLyricHandlers();
    return true;
  }

  /// 工具条槽位悬停提示文案，**下标与 native `hook_toolbar::kAudiobookSlotActions`
  /// 严格同序**（上一句 / 播放暂停 / 下一句 / 锁定 / 置顶 / 关闭）。
  /// native 不持有 i18n，文案只能由这里按当前 locale 下发；表按 profile 分开存，
  /// 不会和 galgame hook 台词浮窗的提示互相覆盖。
  ///
  /// 🔴 条数必须与 native 槽数**恰好相等**：这两张表靠下标对齐，多一条就从多出来
  /// 的那一位起整体错位，第 N 颗按钮顶着第 N-1 颗的说明——后果不是「说明不准」
  /// 而是「说明指向另一件事」。删 native 槽时必须同拍删掉这里对应的那条。
  /// 守卫：`test/build/gal_hook_toolbar_tooltip_guard_test.dart`。
  List<String> get _slotTooltips => <String>[
    t.floating_lyric_previous,
    t.floating_lyric_play_pause,
    t.floating_lyric_next,
    t.floating_lyric_lock,
    t.floating_lyric_topmost,
    t.floating_lyric_close,
  ];

  Future<void> _applyFloatingLyricStyle(FloatingLyricStyle style) async {
    await FloatingLyricChannel.updateStyle(
      fontSize: style.fontSize,
      textColor: style.textColor,
      bgColor: style.bgColor,
      buttonTextColor: style.buttonTextColor,
      buttonBgColor: style.buttonBgColor,
      highlightColor: style.highlightColor,
      activeColor: style.activeColor,
      cornerRadius: style.cornerRadius,
      windowWidth: style.windowWidth,
      styleExtras: style.nativeStyleArgs,
    );
    await FloatingLyricChannel.setClickLookupEnabled(
      _floatingLyricClickLookup(),
    );
    await FloatingLyricChannel.updateLabels(
      previous: t.floating_lyric_previous,
      playPause: t.floating_lyric_play_pause,
      next: t.floating_lyric_next,
      lock: t.floating_lyric_lock,
      unlock: t.floating_lyric_unlock,
      close: t.floating_lyric_close,
    );
  }

  /// 同步悬浮窗样式（reader 改主题 / 字号后调用）。无活动会话也允许（幂等）。
  Future<void> applyFloatingLyricStyle() =>
      _applyFloatingLyricStyle(_floatingLyricStyle());

  void _setupFloatingLyricHandlers() {
    FloatingLyricChannel.setEventHandlers(
      onLookupText: _onFloatingLyricLookup,
      onPlayPause: () => _controller?.togglePlayPause(),
      onPreviousCue: () => _controller?.skipToPrevCue(),
      onNextCue: () => _controller?.skipToNextCue(),
      onClose: _onFloatingLyricClose,
      // Android：原生浮窗自己拉起查词窗，显示 / 关闭经这两条回报。传方法 tear-off
      // （同一会话恒相等），channel 据此区分「同一宿主重接线」与「换了宿主」。
      onLookupShown: noteFloatingLyricLookupShown,
      onLookupClosed: noteFloatingLyricLookupClosed,
      // 不接 onTogglePassThrough / onToggleTransparency：有声书的槽表里已经
      // **没有**这两颗按钮了（hook_toolbar_window.h 的 kAudiobookSlotActions）。
      //
      // 原来这里各挂了一行 debugPrint，并注释说「native 就地生效、Dart 只做镜像」
      // —— 那句话对 lock / topmost 成立（DispatchControlAction 里就地翻转），对这
      // 两个 action **不成立**：它们经 on_control_ 转给 Dart，Dart 这边只打日志，
      // 于是按钮画得出、点得到、按下去什么也不发生。galgame 那侧有真实现（穿透是
      // hook 浮窗的核心能力），有声书没有。要加回来：先在这里接上真正的翻转，
      // 再把 action 放回槽表。
      onPassThroughChanged: (bool passThrough) {
        // native 可能否决穿透（工具条窗建不出来时），所以真值以这条事件为准。
        debugPrint('[Fushi] floating-lyric pass-through -> $passThrough');
      },
      onLockChanged: (bool locked) {
        debugPrint('[Fushi] floating-lyric position lock -> $locked');
      },
      // 用户拖动 / 拖角缩放后记住窗口矩形，下次拉起原样恢复（Windows）。
      onBoundsChanged: (int left, int top, int width, int height) {
        final FloatingLyricWindowRect rect = FloatingLyricWindowRect(
          left: left,
          top: top,
          width: width,
          height: height,
        );
        if (!rect.isValid) return;
        unawaited(onFloatingLyricBoundsPersist?.call(rect));
      },
    );
  }

  Future<void> _onFloatingLyricClose() async {
    await FloatingLyricChannel.hide();
    FloatingLyricChannel.clearEventHandlers();
    await onFloatingLyricClosePersist?.call();
    notifyListeners();
  }

  /// 翻转悬浮窗显隐。返回 false 表示开启失败（如缺 overlay 权限），调用方据此提示。
  Future<bool> toggleFloatingLyric({required bool currentlyOn}) async {
    if (currentlyOn) {
      await FloatingLyricChannel.hide();
      FloatingLyricChannel.clearEventHandlers();
      notifyListeners();
      return true;
    }
    final bool shown = await showFloatingLyricOverlay();
    if (!shown) return false;
    final AudiobookPlayerController? controller = _controller;
    if (controller != null) {
      _syncFloatingLyric(controller);
    }
    notifyListeners();
    return true;
  }

  void _setMediaItemWithCover(AudiobookPlayerController controller) {
    final FushiAudioHandler? handler = _handler();
    if (handler == null) return;
    Uri? artUri;
    final String? coverPath = surfaceCover;
    if (coverPath != null && File(coverPath).existsSync()) {
      artUri = File(coverPath).uri;
    }
    handler.setMediaItemInfo(
      title: _book?.title ?? 'Fushi',
      artist: _book?.author,
      duration: controller.duration,
      artUri: artUri,
    );
  }

  /// 按开关装媒体卡片：开 = 完整卡片（书名 / 作者 / 时长 / 封面），关 = 最简卡片
  /// （只有书名，见 [FushiAudioHandler.setMinimalMediaItem]）。上锁的书走最简卡片、书名也
  /// 不写：不能像音乐那样整张撤掉——撤卡会停掉前台服务，后台听书跟着断（BUG-3777 A）。
  void _setMediaItemForCurrentForm(AudiobookPlayerController controller) {
    if (_showsFullMediaCard) {
      _setMediaItemWithCover(controller);
      return;
    }
    _handler()?.setMinimalMediaItem(
      title: hiddenFromSurfaces ? 'Fushi' : (_book?.title ?? 'Fushi'),
    );
  }

  bool get _showsFullMediaCard =>
      _showMediaNotification() && !hiddenFromSurfaces;

  /// reader / 设置切换媒体通知时调用：会话在场时只换通知形态（开 → 完整、关 →
  /// 最简），**不**推 idle——idle 会让 audio_service 当场 stop 前台服务，播放中
  /// 关开关等于把后台保活一起关掉（BUG-3777 A）。没有会话时无事可做：通知只随
  /// 会话起停（[_startBackgroundSurfaces] / [_stopBackgroundSurfaces]）。
  ///
  /// 形态以实时偏好为准（每次 cue 同步都重读），调用方须先落偏好再调本方法；
  /// [enabled] 只是调用方的意图记录。
  void onMediaNotificationToggled({required bool enabled}) {
    final AudiobookPlayerController? controller = _controller;
    if (controller == null) return;
    _setMediaItemForCurrentForm(controller);
    _syncMediaNotification(controller);
  }

  @override
  void dispose() {
    // 进程退出：随 AppModel.dispose 一起清。stop 不能 await（dispose 同步），直接拆。
    if (identical(syncAudiobookPlayback, this)) syncAudiobookPlayback = null;
    final AudiobookPlayerController? controller = _controller;
    // BUG-2558：dispose 是同步的，停表必须走 detach()（攒下的写经 ExitFlushRegistry.run
    // 当场落库、退出路径等它）；在这里发起 stop() 就是无人等的事务，会与随后的 db.close()
    // 赛跑（与阅读器 / PDF 的 dispose 同律）。
    _studyClock?.detach();
    _studyClock = null;
    _storedCuesSub?.cancel();
    _storedCuesSub = null;
    _playStreamSub?.cancel();
    _seekStreamSub?.cancel();
    _skipNextSub?.cancel();
    _skipPrevSub?.cancel();
    _floatingLyricSub?.cancel();
    _companion?.dispose();
    _companion = null;
    if (controller != null) {
      controller.removeListener(_onControllerChanged);
      controller.displayCueChanged.removeListener(_onDisplayCueChanged);
      controller.dispose();
    }
    final Future<void> Function()? onReleased = _onReleased;
    _onReleased = null;
    if (onReleased != null) unawaited(onReleased());
    _controller = null;
    _book = null;
    _reader = null;
    _presence.dispose();
    _surfacePrivacy?.removeListener(_onSurfacePrivacyChanged);
    _mediaSeat?.onPreempted = null;
    super.dispose();
  }
}

/// 随会话同生共死的伴随对象，见 [AudiobookSession.companion]。
abstract interface class AudiobookSessionCompanion {
  /// 媒体通知 / 耳机的「上一句 / 下一句」（[delta] = -1 / 1）：伴随对象接管时返回
  /// true（漫画有声的播放列表里夹着静音条目，按 cue 跳会跳进静音）。
  bool skipLine(int delta);

  void dispose();
}

typedef AudiobookSessionCompanionFactory =
    AudiobookSessionCompanion Function(AudiobookPlayerController controller);

/// reader 页向会话暴露的 WebView 侧接口。会话在 cue 变化 / 跨章 / 边界跳句时回调它，
/// 由 reader 自己操作 WebView（高亮 / 章节导航），从而保留全部既有 reader 行为。
abstract class ReaderAudiobookView {
  /// 当前 reader 挂载的章节 index（开书前 -1）。喂给控制器跨章判定参照系。
  int getCurrentReaderSection();

  /// 控制器请求跨章跟随（cue 所属章 != reader 当前章）。
  Future<void> onCueCrossChapter(int sectionIndex);

  /// 章首/章尾跳句越界，reader 负责加载相邻章并 seek。
  Future<void> onBoundarySkip(int delta);

  /// 显式跳句（[AudiobookPlayerController.skipToCue] 漏斗：音量键 / 快捷键 /
  /// 底栏按钮 / 媒体通知）已定位目标 cue。reader 把阅读统计字数水位抬到目标
  /// 位置——音频跳过的段落不算已读（BUG-1107）。
  void onExplicitCueJump(AudioCue cue);

  /// 用户即将把收听位置挪到 [target] 那一句（[AudiobookPlayerController.onUserAudioSeek]）。
  void onUserAudioSeek(AudioCue? target);

  /// 大跨度音频跳转即将发生（[AudiobookPlayerController.onBeforeAudioJump]），
  /// [fromGlobalMs] 是出发点的全书毫秒、[source] 是来源动作：reader 压进「跳转
  /// 回退」历史。
  void onBeforeAudioJump(int fromGlobalMs, JumpSource source);

  /// 控制器 cue / 播放态变化：reader 更新 WebView 正文高亮 / lyrics / 进度。
  @startsPlayback
  void onReaderCueChanged();
}

/// 当前会话书的元数据快照（脱离 reader 页持有，供后台 / 迷你条 / 通知读取）。
class SessionBookInfo {
  const SessionBookInfo({
    required this.bookKey,
    required this.audiobook,
    required this.title,
    required this.mediaIdentifier,
    this.isSrtBookSource = false,
    this.isTtsSource = false,
    this.author,
    this.coverPath,
    this.statsMediaKey,
    this.format = BookFormat.epub,
    this.cueLayoutId,
  });

  final String bookKey;

  /// 这个会话涉及的全部作品身份：会话自己的键（EPUB 的 bookKey / 字幕书的 uid）、阅读器打开
  /// 它时用的键、正文书的 bookKey。上锁 / NSFW 标在其中任何一个上都算这本书的。
  Set<String> get privacyKeys => <String>{
    bookKey,
    ?statsMediaKey,
    if (mediaIdentifier.startsWith(kReaderBookIdentifierPrefix))
      mediaIdentifier.substring(kReaderBookIdentifierPrefix.length),
  };
  final Audiobook audiobook;
  final String title;

  /// 媒体标识（用于「回到书」时按 source 打开，如 `reader_fushi://book/<key>`）。
  final String mediaIdentifier;

  /// True only when this session was resolved from the SrtBooks table.
  ///
  /// Do not infer this from [Audiobook.alignmentFormat]: normal EPUB
  /// audiobooks can also use an SRT alignment file, but their cues live in the
  /// Audiobooks namespace and must be loaded through AudiobookRepository.
  final bool isSrtBookSource;

  /// True when the session plays on-demand TTS synthesis of the EPUB text.
  ///
  /// Its cues live only in memory (one cue per synthesized sentence); stored
  /// cues for the same [bookKey] belong to a recorded audiobook and must never
  /// be adopted into this session.
  final bool isTtsSource;

  final String? author;
  final String? coverPath;

  /// 统计事实表 `study_segments` 的 `media_key`（BUG-2558）。
  ///
  /// **不能直接用 [bookKey]**：SRT 书源分支的 [bookKey] 是 `srt_books.uid`，而阅读器
  /// 那只时钟用的是 `widget.bookKey`（= 传给 `AudiobookSessionLauncher.resolve` 的
  /// 入参），两者对同一本书可能不是同一个串——记岔了就是同一本书在统计中心裂成两条。
  /// [AudiobookSessionLauncher] 两条分支一律填**调用方传进来的那个 key**，与阅读器
  /// 同源。null（旧构造点 / 测试）回退 [bookKey]：EPUB 分支两者本就相等。
  final String? statsMediaKey;

  /// 统计身份，见 [statsMediaKey]。
  String get studyMediaKey => statsMediaKey ?? bookKey;

  /// 非 null = 会话的音频列表与 cue 是播放端在内存里排的（漫画有声把页停留 / 句间
  /// 停顿的静音条目排进播放列表），不是库里那份：库里的 cue 是另一种编码，绝不能采纳
  /// 进这个会话；同书复用也只在布局身份相同时成立。
  final String? cueLayoutId;

  /// 正文书的格式（EPUB / PDF）：后台听书时钟按它记 `study_segments.format`，与
  /// 阅读器那只时钟同一口径（PDF 有声书不能记成 EPUB）。默认 EPUB（TTS 朗读、
  /// standalone 字幕书的生成正文都是 EPUB）。
  final BookFormat format;
}

/// 控制器加载初值（从持久层读出）。
class SessionPrefs {
  const SessionPrefs({
    required this.followAudio,
    required this.delayMs,
    required this.speed,
    required this.positionMs,
    required this.volume,
  });

  final bool followAudio;
  final int delayMs;
  final double speed;
  final int positionMs;
  final double volume;
}

/// 控制器 persist 回调集合（写库）。会话装到控制器上，使位置等设置在退 reader 后
/// 仍持续落库。
class SessionPersistCallbacks {
  const SessionPersistCallbacks({
    required this.onPositionWrite,
    required this.onDelayPersist,
    required this.onSpeedPersist,
    required this.onVolumePersist,
    required this.onFollowAudioPersist,
  });

  final Future<void> Function(String bookKey, int positionMs) onPositionWrite;
  final Future<void> Function(int ms) onDelayPersist;
  final Future<void> Function(double speed) onSpeedPersist;
  final Future<void> Function(double volume) onVolumePersist;
  final Future<void> Function(bool value) onFollowAudioPersist;
}

/// 悬浮窗样式快照（reader 主题相关，由 reader / 设置注入闭包提供，避免会话直接依赖
/// reader 主题状态）。
class FloatingLyricStyle {
  const FloatingLyricStyle({
    required this.fontSize,
    required this.textColor,
    required this.bgColor,
    required this.buttonTextColor,
    required this.buttonBgColor,
    required this.highlightColor,
    required this.activeColor,
    this.cornerRadius = 0,
    this.windowWidth = 0,
    this.fontFamily = '',
    this.fontPath,
    this.bold = true,
    this.verticalText = false,
    this.lineHeight = 1.0,
    this.letterSpacing = 0,
    this.textAlignment = 0,
    this.textPadding = 20,
    this.outlineColor = 0xE0000000,
    this.outlineWidth = 1.6,
    this.currentLineColor = 0,
    this.contextLineOpacity = 0.55,
    this.toolbarArgs = const <String, Object?>{},
  });

  final double fontSize;
  final int textColor;
  final int bgColor;
  final int buttonTextColor;
  final int buttonBgColor;
  final int highlightColor;
  final int activeColor;

  /// TODO-708 P2: 悬浮字幕背景/按钮圆角半径（逻辑 dp）。0 = 平台原生默认观感
  /// （Android 直角 / Windows 14dp），>0 时两端都按该 dp 渲染圆角。
  final int cornerRadius;

  /// TODO-708 P2: 悬浮窗宽度（逻辑 dp）。0 = 平台默认宽（Android 撑满屏 / Windows
  /// 720dip 起始 + 可拖拽），>0 时两端都按该 dp 设窗宽（居中）。
  final int windowWidth;

  // ── 以下字段只有 Windows 原生窗（与 galgame hook 台词浮窗同一个
  // `FloatingLyricWindow`）消费；Android overlay 读不到这些 key，多传是 no-op。
  // 默认值 = 原生 `Style` 结构体默认，老调用点不传时观感不变。

  /// 字族名 / 字体文件（`FontTarget.floatingLyric` 第一条可用 ttf/otf/ttc）。
  final String fontFamily;
  final String? fontPath;
  final bool bold;

  /// 竖排（字从上往下、行从右往左）。只有 Windows 原生窗支持。
  final bool verticalText;
  final double lineHeight;
  final double letterSpacing;

  /// 0 = 居中，1 = 左对齐。
  final int textAlignment;
  final double textPadding;
  final int outlineColor;
  final double outlineWidth;

  /// 多行时当前句字色；alpha 0 = 沿用 [textColor]。
  final int currentLineColor;

  /// 多行时非当前句相对 [textColor] 的不透明度（0..1）。
  final double contextLineOpacity;

  /// M3E 浮动工具条配色（`galHookToolbarThemeArgs` 产出的那组 key）。
  final Map<String, Object?> toolbarArgs;

  /// 下发给原生 `show` / `updateStyle` 的扩展样式字段（历史具名参数之外的部分）。
  Map<String, Object?> get nativeStyleArgs => <String, Object?>{
    'fontFamily': fontFamily,
    if (fontPath != null) 'fontPath': fontPath,
    'bold': bold,
    'verticalText': verticalText,
    'lineHeight': lineHeight,
    'letterSpacing': letterSpacing,
    'textAlignment': textAlignment,
    'textPadding': textPadding,
    'outlineColor': outlineColor,
    'outlineWidth': outlineWidth,
    'currentLineColor': currentLineColor,
    'contextLineOpacity': contextLineOpacity,
    ...toolbarArgs,
  };

  /// TODO-370: 按百分比（0..100）缩放某个 ARGB 颜色的 alpha 通道。100 = 原 alpha 不变
  /// （保持各表面历史观感），调小变更透明。两个悬浮字幕样式构造点（app 级 / reader 级）
  /// 共用此唯一实现，保证「同一个透明度设置，两处一致」。
  static int scaleAlpha(int argb, int opacityPercent) {
    final int pct = opacityPercent.clamp(0, 100);
    final int baseAlpha = (argb >> 24) & 0xFF;
    final int newAlpha = (baseAlpha * pct / 100).round().clamp(0, 255);
    return (newAlpha << 24) | (argb & 0x00FFFFFF);
  }
}

/// 系统媒体控制意图是否需要切换播放态：PLAY / PAUSE 有方向、只在状态不一致时切换
/// （幂等——播放中补发的 PLAY 不得把声音暂停），耳机单击恒切换（BUG-2961）。
bool mediaPlayIntentNeedsToggle(
  MediaPlayIntent intent, {
  required bool isPlaying,
}) => switch (intent) {
  MediaPlayIntent.play => !isPlaying,
  MediaPlayIntent.pause => isPlaying,
  MediaPlayIntent.toggle => true,
};

/// 把系统媒体控制意图落到控制器上。复用 [AudiobookPlayerController.togglePlayPause]
/// 的完整语义（清单句试听终点等），不另开第二条播放入口。
void applyMediaPlayIntent(
  AudiobookPlayerController controller,
  MediaPlayIntent intent,
) {
  if (!mediaPlayIntentNeedsToggle(intent, isPlaying: controller.isPlaying)) {
    return;
  }
  unawaited(controller.togglePlayPause());
}

/// audioHandler 控制流集合（lock-screen / 通知按钮 → 控制器）。由 AppModel 的
/// `AudioController` 提供，会话订阅它在后台也能接 play/seek/skip。
class AudioControlStreams {
  const AudioControlStreams({
    required this.playIntentStream,
    required this.seekStream,
    required this.skipNextStream,
    required this.skipPreviousStream,
    required this.toggleFloatingLyricStream,
  });

  final Stream<MediaPlayIntent> playIntentStream;
  final Stream<Duration> seekStream;
  final Stream<void> skipNextStream;
  final Stream<void> skipPreviousStream;
  final Stream<void> toggleFloatingLyricStream;
}

/// 后台听书的动态作品事实。字幕书（`srt_books`）按 uid 判隐私；EPUB / PDF / 漫画有声与
/// TTS 朗读按 `epub_books` 的 bookKey 判。章节只在多音频文件时按文件序号报（单文件书
/// 没有可报的章）。
PresenceActivity audiobookPresenceActivity(
  SessionBookInfo book, {
  DateTime? startedAt,
  int? fileIndex,
  int? fileCount,
}) => PresenceActivity(
  kind: PresenceKind.audiobook,
  subject: book.isSrtBookSource
      ? PresenceSrtBookSubject(book.bookKey)
      : PresenceBookSubject(book.bookKey),
  title: book.title,
  progress: PresenceAudiobookProgress(
    chapter: fileIndex == null ? null : fileIndex + 1,
    chapterCount: fileCount,
  ),
  startedAt: startedAt,
  studyMediaKind: kActivityMediaBook,
  studyMediaKey: book.studyMediaKey,
);
