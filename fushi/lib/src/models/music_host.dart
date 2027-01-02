/// 音乐域服务（F7 第二轮：从 AppModel 拆出）：进程级音乐会话与跟着引擎走的伴随者（歌词当前行
/// → 桌面歌词 / 锁屏副标题、学习统计、服务器播放上报 / 响度测量 / 收藏）、Apple Music 账号、在线
/// 音源插件管理器与互联中继、歌词服务、服务器曲目解析、刮削 / MV 自动匹配 / 响度扫描，以及音效 /
/// 插件音质 / 输出偏好的写入与下发引擎。
///
/// 宿主（AppModel）经 [MusicContext] 给出偏好、连接、音频控制、平台服务、有声书会话域，以及只有它
/// 拿得到的东西：服务器曲库绑定（`music_servers.dart` 收 AppModel）、桌面歌词点词的查词路由与
/// 「查词卡关掉」信号（查词宿主都 import AppModel）。本文件不 import AppModel
/// （`import_cycle_guard_test`）。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/store_compliance.dart'
    show interconnectPluginRelayAvailable;
import 'package:fushi/src/restricted/music_plugin_feature.dart';
import 'package:fushi/src/sync/interconnect_role.dart'
    show kInterconnectClientApplicability, loadSyncApplicabilityInputs;
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/derived_value_listenable.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show isDefaultVideoSubtitlePipelineOutput;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart'
    show MediaLockSession, watchMediaLockSnapshot;
import 'package:fushi/src/media/music/lyrics/lrclib_client.dart';
import 'package:fushi/src/media/music/lyrics/lyrics_provider_list.dart';
import 'package:fushi/src/media/music/lyrics/music_desktop_lyrics_surface.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/metadata/music_scrape_service.dart';
import 'package:fushi/src/media/nsfw/media_nsfw_cover.dart'
    show watchMediaNsfwSnapshot;
import 'package:fushi/src/media/music/apple_music/apple_music_account.dart';
import 'package:fushi/src/media/music/apple_music/apple_music_favorites.dart';
import 'package:fushi/src/media/music/server/music_server_playback_reporter.dart';
import 'package:fushi/src/media/music/server/music_server_track_ref.dart';
import 'package:fushi_engine/media/music/library/music_library_projection.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show
        MusicServerBrowser,
        MusicHostLyrics,
        MusicServerLyrics,
        MusicServerLyricsProvider;
import 'package:fushi/src/media/music/server/music_server_favorites.dart'
    show MusicServerTrackFavorites;
import 'package:fushi/src/media/music/server/music_server_loudness_measurer.dart'
    show MusicServerLoudnessMeasurer, musicServerMeasuredLoudness;
import 'package:fushi/src/media/music/server/music_server_offline_queue.dart'
    show MusicServerOfflineQueue, musicServerUnreachable;
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart'
    show AppleMusicCatalogClient;
import 'package:fushi_engine/media/music/apple_music/apple_music_personal_client.dart'
    show AppleMusicPersonalClient;
import 'package:fushi/src/media/music/apple_music/apple_music_output_backend.dart'
    show appleMusicBackendRoute;
import 'package:fushi/src/media/music/music_crossfade.dart';
import 'package:fushi/src/media/music/music_smart_transition.dart';
import 'package:fushi/src/media/music/music_routing_backend.dart';
import 'package:fushi/src/media/music/music_audio_effects.dart';
import 'package:fushi/src/media/music/music_audio_effects_host.dart';
import 'package:fushi/src/media/music/music_audio_effects_prefs.dart';
import 'package:fushi/src/media/music/music_study_tracker.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_plugin_quality_host.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart'
    show defaultVideoSubtitleJobsRoot;
import 'package:fushi/src/media/music/music_loudness_scanner.dart';
import 'package:fushi/src/media/music/metadata/music_video_auto_match.dart';
import 'package:fushi/src/media/music/music_resume.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/mpv_music_output_backend.dart';
import 'package:fushi_music/fushi_music.dart'
    show InstalledMusicPlugin, MusicPluginManager, MusicPluginQuality;
import 'package:fushi/src/media/music/plugin_client/music_plugin_gate.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_relay_client.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_favorites.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart';
import 'package:fushi/src/media/music/music_remote_media.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHostLyrics, InterconnectMusicHosts;
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show MusicServerBinding, musicServerBindingLoader;
import 'package:fushi/src/media/music/server/music_server_download_index.dart';
import 'package:fushi/src/media/music/server/music_server_loudness_resolver.dart'
    show BindingMusicServerLoudnessResolver, musicServerLoudnessResolver;
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_context.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/media/music/server/music_server_shared.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';

/// [MusicHost] 对宿主（AppModel）的最小接口：每次用到时现读（不在构造时绑定某一代）。
abstract interface class MusicContext {
  /// 当前装载的偏好仓库（换库窗口里是上一代已装载的值，见 AppModel 的同名判据）。
  PreferencesRepository get prefsRepo;

  /// 宿主的全局广播：转发当前偏好仓库的每次变化（换档案换仓库也跟得上）。
  Listenable get preferenceChanges;

  /// 当前有没有开着的库。装载状态：经本接口的读取同样进 ready-check 账本。
  @loadState
  bool get isDatabaseReady;

  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 数据库目录（插件包与插件存储在它下面）。
  Directory get databaseDirectory;

  /// 进程级常驻服务的生命周期（Apple Music 账号登记在这里）。
  ResourceScope get processLifetime;

  /// 进程级音频控制（媒体会话、控制流）。
  AudioController get audioCtrl;

  /// 平台服务（系统媒体会话、MusicKit 桥）。
  PlatformServices get platformServices;

  /// 有声书会话域（与音乐互斥持有媒体会话；悬浮窗样式 / 矩形与桌面歌词共用）。
  AudiobookSessionHost get audiobookHost;

  /// 本机配置的音乐服务器（Jellyfin / Subsonic / Apple Music / YouTube Music / 互联 host）按
  /// 服务器 ID 的绑定（每次现建客户端）。
  Future<Map<String, MusicServerBinding>> musicServerBindings();

  /// 桌面歌词点词的查词路由（见 [AudiobookSessionContext.routeFloatingLyricLookup]）。
  Future<void> routeFloatingLyricLookup(
    String text,
    int index,
    Rect? wordRect, {
    ModuleId? hostModule,
    VoidCallback? onShown,
  });

  /// 登记「查词卡关掉」（全局查词覆盖窗隐藏 / 主窗口查词宿主整栈关掉）与「制卡后关弹窗、不
  /// 续播」两个信号的监听（进程级，不注销）。
  void listenFloatingLyricLookupEnds({
    required VoidCallback onClosed,
    required VoidCallback onPauseDropped,
  });
}

/// 音乐这一域（架构重构 F7 第二轮）。进程级；状态变化经本类自己的通知发出（[musicHostProvider]
/// 的依赖方据此重建；AppModel 把它接到自己的全局广播上，与拆分前的重建时机一致）。
class MusicHost extends ChangeNotifier
    implements MusicAudioEffectsHost, MusicPluginQualityHost {
  MusicHost(this._context);

  final MusicContext _context;

  FushiDatabase? get _activeMusicDb =>
      _context.isDatabaseReady ? _context.database : null;

  PreferencesRepository get _prefsRepo => _context.prefsRepo;

  MusicPreferences get _musicPrefs => MusicPreferences(_prefsRepo);

  AudioController get _audioCtrl => _context.audioCtrl;

  /// Test seam：注入插件管理器（音乐页一初始化就读插件列表；只接了数据库、没有
  /// 数据目录的测试用它给一个临时目录下的空管理器）。
  @visibleForTesting
  void wireMusicPluginManagerForTesting(MusicPluginManager manager) {
    _musicPluginManager = manager;
  }

  /// Apple Music 账号与本平台的 MusicKit 桥（MusicKit 方案 §3.1 / §4）：播放后端与设置页共用。
  /// 懒建，进程级：账号持有桥订阅，网页桥还持有隐藏的 HeadlessInAppWebView（播放后端只
  /// 借用桥），模型销毁时只拆真正建过的那一份。
  AppleMusicAccount get appleMusicAccount => _appleMusicAccountSlot.obtain(
    _context.processLifetime,
    () => AppleMusicAccount(
      bridge: _context.platformServices.appleMusicBridgeFactory,
      connected: () => _musicPrefs.musicAppleMusicConnected,
      setConnected: (bool v) => _musicPrefs.setMusicAppleMusicConnected(v),
    ),
  );
  late final OwnedSlot<AppleMusicAccount> _appleMusicAccountSlot =
      OwnedSlot<AppleMusicAccount>(
        'appleMusicAccount',
        (AppleMusicAccount account) => account.dispose(),
      );

  /// 播放器「喜欢」用的 Apple Music 评分客户端（懒建，跨账号复用：token 每次现取）。
  AppleMusicPersonalClient? _appleMusicRatingsClient;

  MusicSession? _musicSession;

  /// 进程级音乐会话（音乐模块，docs/specs/2026-10-23-music-module-design.md §7）：独立
  /// libmpv 实例（首次播放才建）、队列 / 无缝 / ReplayGain 编排，与有声书互斥持有
  /// 媒体会话。
  late final MusicSession musicSession = readWithoutSubscribing(
    '首次取用时建会话：会话自己听它读的偏好',
    _createMusicSession,
  );

  /// 音乐会话已经建好时的 [musicSession]；还没建（这次启动没放过歌）为 null，不为
  /// 读当前播放队列去建会话。
  MusicSession? get musicSessionIfStarted => _musicSession;

  MusicLyricsLive? _musicLyricsLive;

  /// 音乐会话建好后才有（插件装卸时据此重拉收藏缓存，不为此去建会话）。
  MusicPluginFavorites? _musicFavorites;
  MusicStudyTracker? _musicStudy;

  /// 音乐会话 + 跟着引擎走的两个常驻伴随者（歌词当前行 → 桌面歌词 / 锁屏副标题；
  /// 学习统计写入面）。三者共用同一个引擎，所以在一处一起建。
  MusicSession _createMusicSession() {
    // 插件曲目在 mpv 后端打开时才取流：装配点先于任何播放装好（管理器仍按需懒建）。
    if (isMusicPluginSourcesUsable) {
      musicPluginPlaybackHost = MusicPluginPlaybackHost(
        manager: () => musicPluginManager,
        quality: musicPluginQualityFor,
      );
    }
    // 网络音乐来源（SFTP / WebDAV / AList）的曲目同样在打开时取流；解析器按来源缓存在
    // 这个进程级装配点里（交叉淡入的两个 mpv 实例共用一份连接）。
    musicRemoteMediaResolver ??= SourceMusicRemoteMediaResolver(
      () => _context.database,
    );
    // 曲库 / 本地歌单里的服务器曲目（v149）：起播 / 取封面的地址按当前服务器配置现算。
    musicServerBindingLoader ??= () => _context.musicServerBindings();
    // 互联共享音乐库（设计 2026-11-23）：已配对 host 的曲库按服务器接进来；host 曲目起播时才
    // 签票取流，封面经同一条钉扎通道取。
    final InterconnectMusicHosts musicHosts =
        InterconnectMusicHosts.instance ??= InterconnectMusicHosts(
          () => SyncRepository(_context.database),
          // 与服务器曲库同一个「码率上限」设置：设了就请 host 转码（design-imusic-q6）。
          maxBitrateKbps: () =>
              musicServerBitrateLimit(_musicPrefs.musicServerMaxBitrate),
        );
    // 已配对设备的曲库并进本机曲库显示（反馈 OS0rqfT2Yf）；页面打开时才刷新。
    InterconnectMusicCatalog.instance ??= InterconnectMusicCatalog(
      musicHosts,
      hidden: () => _musicPrefs.musicDeviceLibraryHidden,
    );
    musicFushiHostTrackOpener ??= musicHosts.openTrackPath;
    // 服务器曲目没随播放项带来的响度（音乐库 / 歌单还原的、Jellyfin 的专辑增益）起播时补查。
    // 服务器也没有时用客户端测的（离线副本的 sidecar / v176 测量列，见
    // music_server_loudness_measurer.dart）。
    musicServerLoudnessResolver ??= _musicServerLoudness;
    // 由专用后端播放的曲目（托管播放）；其余走默认链路（docs/specs/2026-10-31-apple-music-musickit.md
    // §3.3）。Apple Music 整曲：本平台有 MusicKit 播放器才装（Linux / macOS 13 没有，这类曲目
    // 落到 mpv 打不开、按单曲失败）。
    final List<MusicBackendRoute> backendRoutes = <MusicBackendRoute>[
      if (appleMusicAccount.platformSupported)
        appleMusicBackendRoute(() => appleMusicAccount.bridge!),
    ];
    final MusicPlayerEngine engine = MusicPlayerEngine(
      backendFactory: () => MusicRoutingBackend(
        routes: backendRoutes,
        // 交叉淡入（设计 §7.2）：关着时只有一个 mpv 实例、调用原样转发；开了在曲目真边界处
        // 用第二个实例预加载下一首、按样本等功率淡入淡出（music_crossfade.dart）。
        fallback: () => MusicCrossfadeBackend(
          instanceFactory: MpvMusicOutputBackend.new,
          platform: musicOutputPlatformOfHost(),
        ),
      ),
      capabilitiesOf: (MusicPlayItem item) =>
          musicBackendCapabilitiesFor(backendRoutes, item),
      refreshOnEnqueue: _withLatestLoudness,
      gaplessEnabled: () => _musicPrefs.musicGapless,
      replayGainEnabled: () => _musicPrefs.musicReplayGain,
      baseSettings: _musicBaseOutputSettings,
    );
    final MusicSession session = MusicSession(
      engine: engine,
      audio: _audioCtrl,
      hasSystemMediaSession: _context.platformServices.hasSystemMediaSession,
      audiobook: _context.audiobookHost.audiobookSession,
      database: () => _context.isDatabaseReady ? _context.database : null,
      showMediaNotification: () => _prefsRepo.showMediaNotification,
      // NSFW 专辑的封面不进系统媒体控件 / 锁屏。
      // 从宿主的全局广播派生：它转发当前偏好仓库的每次变化（换档案换仓库也跟得上），
      // 开关值真的变了才通知会话重发媒体卡（HBK-AUDIT-217）。
      watchLocks: watchMediaLockSnapshot,
      isLockedPlugin: (String id) => musicPluginManager.isLocked(id),
      watchNsfw: watchMediaNsfwSnapshot,
      blurNsfwCovers: DerivedValueListenable<bool>(
        _context.preferenceChanges,
        () => _prefsRepo.blurNsfwCovers,
      ),
      resumeMode: () => _musicPrefs.musicResumeMode,
      // 歌曲收藏 = 平台账号的「喜欢」（插件 `like`）：首次被问到才拉喜欢集合。
      favorites: _musicFavorites = isMusicPluginSourcesUsable
          ? MusicPluginFavorites(
              MusicPluginManagerLikeHost(() => musicPluginManager),
              onError: (Object e, StackTrace st) =>
                  ErrorLogService.instance.log('MusicPluginFavorites', e, st),
            )
          : null,
      // Apple Music 整曲的「喜欢」= Apple Music 评分（要已连接账号）；iOS 上同样可用。
      appleMusicFavorites: AppleMusicFavorites(
        available: () =>
            _musicPrefs.musicAppleMusicEnabled &&
            appleMusicAccount.canPlayFullTracks,
        client: () => _appleMusicRatingsClient ??= AppleMusicPersonalClient(
          credentials: appleMusicAccount.userCredentials,
          catalog: AppleMusicCatalogClient(
            tokens: appleMusicTokenSource,
            fullTracks: true,
          ),
        ),
        accountChanges: appleMusicAccount,
        onError: (Object e, StackTrace st) =>
            ErrorLogService.instance.log('AppleMusicFavorites', e, st),
      ),
    );
    // 桌面歌词点词查词遵守「查词时暂停」（与歌词页同一个设置）；关卡后续播。
    // 查词卡开着期间用户自己恢复了播放就不再欠续播（`playback: engine` 观察到的
    // 「停 → 播」），之后用户再暂停，关卡也不替用户续播。
    // 与歌词页、系统音频打断同一份记账（会话唯一的 [MusicSession.holds]）。
    final PlaybackHoldSet lookupHolds = session.holds;
    void lookupStarted() => lookupHolds.acquire(
      PlaybackHoldReason.desktopLyricsLookup,
      pause: _musicPrefs.musicLyricsLookupPause,
    );
    void lookupClosed() =>
        lookupHolds.release(PlaybackHoldReason.desktopLyricsLookup);
    // 制卡后「关闭弹窗、不续播」（拍板台 8ldy3d8XFA）：宿主关栈前先销掉欠的续播。
    _context.listenFloatingLyricLookupEnds(
      onClosed: lookupClosed,
      onPauseDropped: lookupHolds.surrender,
    );
    final MusicLyricsLive live = MusicLyricsLive(
      engine: engine,
      service: musicLyrics,
      desktop: FloatingLyricMusicSurface(
        style: _context.audiobookHost.appLevelFloatingLyricStyle,
        clickLookup: () => _prefsRepo.floatingLyricClickLookup,
        windowRect: _context.audiobookHost.floatingLyricWindowRect,
        onBoundsChanged: (FloatingLyricWindowRect rect) => unawaited(
          _context.audiobookHost.persistFloatingLyricWindowRect(rect),
        ),
        // 真要弹查词卡时才暂停（[lookupStarted]）：关卡回调只对弹出过的卡触发，空白文本
        // 不弹卡也就不暂停。
        onLookup: (String text, int index, Rect? wordRect) => unawaited(
          _context.routeFloatingLyricLookup(
            text,
            index,
            wordRect,
            hostModule: ModuleId.music,
            onShown: lookupStarted,
          ),
        ),
        // Android 的浮窗自己拉起查词窗（不经 onLookup）：显示 / 关闭由原生回报。
        onNativeLookupShown: lookupStarted,
        onNativeLookupClosed: lookupClosed,
        onPlayPause: () => unawaited(engine.togglePlayPause()),
        onPrevious: () => unawaited(engine.skipPrevious()),
        onNext: () => unawaited(engine.skipNext()),
        onClose: () => unawaited(setMusicDesktopLyrics(false)),
      ),
      desktopEnabled: () => _musicPrefs.musicDesktopLyrics,
      // 与有声书悬浮字幕同一个「同时显示句数」：自动 = 填满窗口（拖高看到更多行）。
      desktopSpan: () => floatingLyricVisibleSpan(
        _prefsRepo.floatingLyricVisibleLines,
        autoFillsWindow: !Platform.isAndroid,
      ),
      mediaSessionEnabled: () => _musicPrefs.musicLyricsMediaSession,
      sessionOwnerChanged: _audioCtrl.sessionOwner,
      musicOwnsSession: () =>
          _audioCtrl.sessionOwner.value == MediaSessionOwner.music,
      // 音乐让出窗口时，有声书若还挂着悬浮字幕就把它的窗口还回去。
      onDesktopReleased: () {
        final AudiobookSession audiobook =
            _context.audiobookHost.audiobookSession;
        if (audiobook.isActive && _prefsRepo.showFloatingLyric) {
          unawaited(
            audiobook.showFloatingLyricOverlay().then(
              (_) => audiobook.resyncFloatingLyricText(),
            ),
          );
        }
      },
    )..addListener(session.refreshMediaSession);
    session.mediaSessionLyricLine = () => live.mediaSessionLine;
    _musicLyricsLive = live;
    // 与有声书悬浮字幕共用的「同时显示句数」改了：桌面歌词按新行数重推。会话是进程级的，
    // 订阅不注销（没建会话时没人订阅，改设置也不为此建会话）。
    _context.audiobookHost.floatingLyricVisibleLinesChanges.addListener(
      live.onSettingsChanged,
    );
    // 逐曲断点写穿：退出（桌面关窗 / ⌘Q / detach 都经 ExitFlushRegistry.flushAll）与进
    // 后台（Android 后台播放时进程随时可能被杀；AppLifecycleListener 不经 main.dart 里
    // Android 的早返回）。会话是进程级的，两处登记不注销。
    ExitFlushRegistry.instance.register(session.flushResumePoint);
    AppLifecycleListener(onPause: () => unawaited(session.flushResumePoint()));
    // 服务器曲目的播放上报（播放次数 / 最近播放回写到 Jellyfin / Subsonic）；退出时把正在
    // 播的这一首报停止。
    final MusicServerPlaybackReporter serverReporting =
        MusicServerPlaybackReporter(
          engine: engine,
          lookup: musicServerTracks.resolveItem,
          onTargetFailure: musicServerTracks.invalidate,
          onError: (Object e, StackTrace st) => ErrorLogService.instance.log(
            'MusicServerPlaybackReporter',
            e,
            st,
          ),
          isUnreachable: (Object e) => musicServerUnreachable(e),
          // 听够门槛却没送达（连不上 / 配置删了）的播放：记进离线补发队列。
          onUndelivered: (ref, int playedAtMs) => MusicServerOfflineQueue
              .instance
              .enqueuePlay(ref, playedAtMs: playedAtMs),
          // 那台服务器此刻连得通：顺带补发它积压的离线条目。
          onDelivered: (MusicServerBrowser b) =>
              unawaited(MusicServerOfflineQueue.instance.flushServer(b)),
        );
    session.serverReporting = serverReporting;
    // 服务器没给响度的服务器曲目：播过之后在后台测一次（与本地曲库同一个「自动测量」开关）。
    session.serverLoudnessMeasurer = MusicServerLoudnessMeasurer(
      database: () => _context.isDatabaseReady ? _context.database : null,
      serverLoudness: _musicServerLoudness.serverLoudness,
      enabled: () => _musicPrefs.musicLoudnessScan,
    );
    // 「正在播放」里服务器曲目的收藏。
    session.serverFavorites = MusicServerTrackFavorites(
      resolve: musicServerTracks.resolveItem,
    );
    // 下载离线副本时顺带把服务器歌词存进歌词缓存（离线照样有歌词）。
    musicServerDownloadLyricsSaver ??=
        ({
          required String trackUid,
          required int? durationMs,
          required MusicServerLyrics? lyrics,
        }) => musicLyrics.storeServerLyrics(
          trackUid: trackUid,
          durationMs: durationMs,
          lyrics: lyrics,
        );
    // 互联 host 曲目的离线副本：host 上生效的那份歌词（design-imusic-q12）。
    musicServerDownloadHostLyricsSaver ??=
        ({
          required String trackUid,
          required int? durationMs,
          required MusicHostLyrics? lyrics,
        }) => musicLyrics.storeHostLyrics(
          trackUid: trackUid,
          durationMs: durationMs,
          lyrics: lyrics,
        );
    ExitFlushRegistry.instance.register(serverReporting.flush);
    _musicStudy = MusicStudyTracker(
      engine: engine,
      database: () => _context.isDatabaseReady ? _context.database : null,
      statCalendar: () => _prefsRepo.statCalendar,
      listeningCountsAsStudy: () => _musicPrefs.musicListeningCountsAsStudy,
      idleTimeout: () => _prefsRepo.readingIdleTimeout,
      lyricsFor: live.timelineFor,
      setLyricsWanted: live.setStudyWanted,
    );
    // 智能衔接：只在设置选了它、正在放、这一处真是边界时才分析当前与下一首。会话是进程级的，
    // 不注销；它挂在引擎的监听上，与引擎同寿命。
    MusicSmartTransitionController(
      engine: engine,
      platform: musicOutputPlatformOfHost(),
    );
    return _musicSession = session;
  }

  /// 歌词页之外的当前行（桌面歌词 / 锁屏副标题）。
  MusicLyricsLive get musicLyricsLive {
    musicSession;
    return _musicLyricsLive!;
  }

  /// 音乐会话已经建好时的 [musicLyricsLive]；还没建（这次启动没放过歌）为 null，不为
  /// 读它去建会话（设置页歌词预览据此决定用正在播的歌词还是示例歌词）。
  MusicLyricsLive? get musicLyricsLiveIfStarted => _musicLyricsLive;

  /// 音乐学习统计写入面（决策 D4）。
  MusicStudyTracker get musicStudy {
    musicSession;
    return _musicStudy!;
  }

  Future<void> setMusicDesktopLyrics(bool value) async {
    await _musicPrefs.setMusicDesktopLyrics(value);
    musicLyricsLive.onSettingsChanged();
  }

  Future<void> setMusicLyricsMediaSession(bool value) async {
    await _musicPrefs.setMusicLyricsMediaSession(value);
    musicLyricsLive.onSettingsChanged();
    musicSession.refreshMediaSession();
  }

  Future<void> setMusicListeningCountsAsStudy(bool value) async {
    await _musicPrefs.setMusicListeningCountsAsStudy(value);
    musicStudy.onSettingChanged();
  }

  Future<void> setMusicGapless(bool value) async {
    await _musicPrefs.setMusicGapless(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicResumeMode(MusicResumeMode value) async {
    await _musicPrefs.setMusicResumeMode(value);
    notifyListeners();
  }

  Future<void> setMusicReplayGain(bool value) async {
    await _musicPrefs.setMusicReplayGain(value);
    await musicSession.engine.reapplySettings();
  }

  /// 服务器曲目的响度补查：服务器的优先，服务器没有曲目增益时用客户端测的。
  late final BindingMusicServerLoudnessResolver _musicServerLoudness =
      BindingMusicServerLoudnessResolver(
        () => _context.musicServerBindings(),
        measured: (ref) => musicServerMeasuredLoudness(
          ref,
          db: _context.isDatabaseReady ? _context.database : null,
        ),
      );

  /// 播放项 → 服务器曲目（播放上报、服务器歌词）：按当前配置的 Jellyfin / Subsonic 现建
  /// 客户端，缓存到认不出或上报失败为止。
  late final MusicServerTrackResolver musicServerTracks =
      MusicServerTrackResolver(
        () async => <MusicServerBrowser>[
          for (final MusicServerBinding b
              in (await (musicServerBindingLoader ??
                      () => _context.musicServerBindings())())
                  .values)
            b.browser,
        ],
      );

  /// 音乐歌词来源解析与落库（设计 §5.4）：sidecar → 内嵌 → 服务器歌词 / 插件自带 → LRCLIB。
  late final MusicLyricsService musicLyrics = MusicLyricsService(
    database: () => _context.isDatabaseReady ? _context.database : null,
    lrclib: LrclibClient(),
    // 互联 host 曲目：host 上生效的歌词为准，修改写回（design-imusic-q3）。
    hostLyrics: InterconnectMusicHostLyrics(
      () => InterconnectMusicHosts.instance,
    ),
    // 视频库字幕管线以前写在音频旁的 `<主名>.ja.srt`：有 asr 行时不当 sidecar。
    isGeneratedSidecar: (String audioPath, String path) async =>
        isDefaultVideoSubtitlePipelineOutput(
          jobsRoot: await defaultVideoSubtitleJobsRoot(),
          mediaPath: audioPath,
          path: path,
        ),
    onlineEnabled: () => _musicPrefs.musicLyricsOnline,
    serverLyrics: (String trackUid, String path) async {
      final MusicServerResolvedTrack? ref = await musicServerTracks.resolve(
        trackUid: trackUid,
        path: path,
      );
      final MusicServerBrowser? b = ref?.browser;
      if (ref == null || b is! MusicServerLyricsProvider) return null;
      return (
        lyrics: await (b as MusicServerLyricsProvider).lyricsFor(ref.trackId),
      );
    },
    pluginLyrics: isMusicPluginSourcesUsable
        ? (String pluginId, String trackId) =>
              musicPluginManager.source(pluginId).lyrics(trackId)
        : null,
    pluginSearch: isMusicPluginSourcesUsable
        ? (
            String pluginId,
            String title, {
            String? artist,
            String? album,
            int? durationMs,
            String? query,
          }) => musicPluginManager
              .source(pluginId)
              .lyricsSearch(
                title,
                artist: artist,
                album: album,
                durationMs: durationMs,
                query: query,
              )
        : null,
    pluginFetch: isMusicPluginSourcesUsable
        ? (String pluginId, Object ref) =>
              musicPluginManager.source(pluginId).lyricsFetch(ref)
        : null,
    providers: isMusicPluginSourcesUsable
        ? () async => enabledLyricsProviderIds(
            mergeLyricsSourceList(
              parseLyricsProviders(_musicPrefs.musicLyricsProvidersRaw),
              <String>[
                for (final InstalledMusicPlugin p
                    in await musicPluginManager.list())
                  if (p.isLyricsSource && !musicPluginManager.isLocked(p.id))
                    p.id,
              ],
            ),
          )
        : null,
  );

  /// 在线音源插件管理器（docs/specs/2026-10-28-music-plugins.md）：插件包与插件存储都在
  /// `<数据库目录>/music_plugins/`，不进 Drift。按首次访问懒建；没过
  /// [isMusicPluginSourcesAvailable] 的平台别来取。
  MusicPluginManager? _musicPluginManager;
  MusicPluginManager get musicPluginManager =>
      _musicPluginManager ??= _createMusicPluginManager();

  /// 经互联用「我的设备」host 上的插件：本机没有插件运行时的用它们愿意代跑的
  /// （[isMusicPluginRelayClient]）；所有平台都能凭媒体口令临时借用上锁的（拍板台 tDyEtCXue1）。
  /// 随管理器懒建。
  InterconnectMusicPluginRelay? _musicPluginRelay;

  /// 插件账号登录 / 退出后调：收藏（平台「喜欢」）缓存按新账号重拉。
  void onMusicPluginAccountChanged(String pluginId) {
    final MusicPluginFavorites? f = _musicFavorites;
    if (f != null && f.loaded) unawaited(f.refreshPlugin(pluginId));
  }

  MusicPluginManager _createMusicPluginManager() {
    final Directory pluginRoot = Directory(
      AppStorageArea.musicPlugins.pathUnder(_context.databaseDirectory.path),
    );
    // 插件日志是不可信文本：只进诊断日志，不进界面。
    void log(String id, String level, String message) =>
        debugPrint('[music-plugin] $id $level: $message');
    bool sessionUnlocked() => MediaLockSession.instance.unlocked.value;
    InterconnectMusicHosts.hasLocalPlugin = (String id) =>
        Directory('${pluginRoot.path}/$id').existsSync();
    final InterconnectMusicPluginRelay? relay = _musicPluginRelay =
        interconnectPluginRelayAvailable
        ? InterconnectMusicPluginRelay(
            transport: InterconnectMusicPluginRelayTransport(
              () => SyncRepository(_context.database),
            ),
            // 没上锁的插件：本机自己能跑时不走中继（插件包另经「来源共享」装到本机）。
            enabled: () async {
              final FushiDatabase? db = _activeMusicDb;
              if (!isMusicPluginRelayClient || db == null) return false;
              final SyncRepository repo = SyncRepository(db);
              // 「接收共享来源」开关随本机是不是互联 client 显隐，这里读同一个判据。
              return kInterconnectClientApplicability.effective<bool>(
                await loadSyncApplicabilityInputs(repo),
                stored: await repo.isInterconnectSourceShareEnabled(),
                inert: false,
              );
            },
            guestHosts: () => InterconnectMusicHosts.instance,
          )
        : null;
    // 本机能跑插件：受限实现建的管理器（安装 / 运行都在本机）。否则只有使用面，插件全经中继。
    final MusicPluginManager manager;
    if (isMusicPluginSourcesAvailable) {
      manager = musicPluginFeature.required.createManager(
        rootDir: pluginRoot,
        log: log,
        sessionUnlocked: sessionUnlocked,
        relay: relay,
        onLockChanged: () {
          final FushiDatabase? db = _activeMusicDb;
          if (db == null) return;
          db.markTablesUpdated([db.mediaLockedFlags]);
        },
      );
    } else {
      manager = MusicPluginManager(
        rootDir: pluginRoot,
        log: log,
        sessionUnlocked: sessionUnlocked,
        // 插件中继（拍板台 wOMR4_Er7s 方案 b）：互联开着、「接收共享来源」开着时，问已配对
        // host 要它们愿意代跑的插件。
        relay: relay,
      );
    }
    // 装卸 / 启停插件：收藏缓存跟着重拉（还没被问到过的不拉，首次读时自己会拉）。
    MediaLockSession.instance.unlocked.addListener(manager.sessionChanged);
    manager.changes.listen((_) {
      final MusicPluginFavorites? f = _musicFavorites;
      if (f != null) musicSession.refreshPluginPrivacy();
      if (f != null && f.loaded) unawaited(f.refresh());
    });
    return manager;
  }

  /// 音乐刮削（设计 §8）：MusicBrainz 主源 + AcoustID（有应用 key 才用）+ CAA + VGMdb（开关）。
  late final MusicScrapeService musicScrape = MusicScrapeService(
    database: () => _context.isDatabaseReady ? _context.database : null,
    acoustidApiKey: () =>
        resolveMusicAcoustidApiKey(_musicPrefs.musicAcoustidApiKey),
    vgmdbEnabled: () => _musicPrefs.musicVgmdbEnabled,
  );

  /// 本地 MV 后台自动匹配（音乐来源扫完后跑；「有 MV 时背景放 MV」关着不跑）。
  late final MusicVideoAutoMatcher musicVideoAutoMatch = MusicVideoAutoMatcher(
    database: () => _context.isDatabaseReady ? _context.database : null,
    enabled: () => _musicPrefs.musicLyricsMvBackdrop,
  );

  /// 后台响度扫描（缺 ReplayGain 标签的曲目，设计 §7.3）。
  late final MusicLoudnessScanner musicLoudness = MusicLoudnessScanner(
    database: () => _context.isDatabaseReady ? _context.database : null,
    enabled: () => _musicPrefs.musicLoudnessScan,
  );

  Future<void> setMusicLoudnessScan(bool value) async {
    await _musicPrefs.setMusicLoudnessScan(value);
    if (value) unawaited(musicLoudness.schedule());
  }

  /// 曲库页的行不为测响度重建，手上的可能是测完之前的：入队时从行读缓存补。
  MusicPlayItem _withLatestLoudness(MusicPlayItem item) {
    final FushiDatabase? db = _activeMusicDb;
    final MusicTrackRow? row = db == null
        ? null
        : MusicLibraryProjection.of(db).latest?.trackByUid[item.trackUid];
    return row == null ? item : item.withLibraryLoudness(row);
  }

  /// 音乐输出偏好（设计 §7.4）。直接读偏好：音乐会话首次播放才建，那时偏好早已装载；
  /// 换库窗口里读到的是上一代已装载的值（见 [_prefsRepo]），不给出厂值。
  MusicOutputSettings _musicBaseOutputSettings() {
    final MusicPreferences musicPrefs = _musicPrefs;
    return MusicOutputSettings(
      gapless: musicPrefs.musicGapless,
      replayGain: MusicReplayGainMode.off,
      replayGainPreampDb: musicPrefs.musicReplayGainPreampDb,
      exclusive: musicPrefs.musicExclusiveOutput,
      audioDevice: musicPrefs.musicAudioDevice,
      speed: musicPrefs.musicSpeed,
      volume: musicPrefs.musicVolume,
      dsdPcmRate: MusicDsdPcmRate.values.firstWhere(
        (MusicDsdPcmRate r) => r.hz == musicPrefs.musicDsdPcmRate,
        orElse: () => MusicDsdPcmRate.khz176,
      ),
      crossfade: switch (musicPrefs.musicTransitionMode) {
        MusicTransitionMode.off => Duration.zero,
        MusicTransitionMode.crossfade || MusicTransitionMode.smart => Duration(
          milliseconds: musicPrefs.musicCrossfadeMs,
        ),
      },
      crossfadeContinuous: musicPrefs.musicCrossfadeContinuous,
      smartTransition:
          musicPrefs.musicTransitionMode == MusicTransitionMode.smart,
      effects: musicAudioEffects,
    );
  }

  @override
  Listenable get musicAudioEffectsChanges => _prefsRepo;

  @override
  bool get musicAudioEffectsSupported =>
      musicSession.engine.capabilities.signalPath;

  /// 音效设置（偏好 → 值对象；库没开时为默认 = 关）。
  @override
  MusicAudioEffects get musicAudioEffects =>
      readMusicAudioEffectsPrefs(_prefsRepo);

  /// 当前显示的均衡预设（存的预设 + 当前增益，见 [MusicEqPreset.resolve]）。
  @override
  MusicEqPreset get musicEqPreset => readMusicEqPresetPref(_prefsRepo);

  /// 写音效设置（只写变了的偏好），然后重新下发到引擎。[preset] 给了就一并记下（选预设 /
  /// 手动拖推子落到自定义 / 复位回平直）。
  @override
  Future<void> setMusicAudioEffects(
    MusicAudioEffects next, {
    MusicEqPreset? preset,
  }) async {
    await writeMusicAudioEffectsPrefs(_prefsRepo, next, preset: preset);
    await musicSession.engine.reapplySettings();
  }

  @override
  MusicPlayerEngine get musicPlayerEngine => musicSession.engine;

  /// 在线插件默认取流音质。没单独设过时沿用旧行为：由服务器码率上限反推。
  @override
  MusicPluginQuality get musicPluginQuality {
    final MusicPreferences musicPrefs = _musicPrefs;
    final String? wire = musicPrefs.musicPluginQualityWire;
    return wire == null
        ? musicPluginQualityForBitrate(musicPrefs.musicServerMaxBitrate)
        : MusicPluginQuality.fromWire(wire);
  }

  /// 播放器里「只对这首」选的音质（插件占位路径 → 档位）。只活在本次进程里：它是一次性的
  /// 试听选择，不是设置；改默认档时一并清掉（默认档说了算）。
  final Map<String, MusicPluginQuality> _musicPluginQualityOverrides =
      <String, MusicPluginQuality>{};

  /// 这首插件曲目实际按哪一档取流。
  @override
  MusicPluginQuality musicPluginQualityFor(String path) =>
      _musicPluginQualityOverrides[path] ?? musicPluginQuality;

  /// 改默认音质；正在放的插件曲目按新档原位重取（进度、暂停态不变），当前曲不是插件曲目
  /// 而预排的下一首是时只重排下一首。非插件的远程曲目不受影响。
  @override
  Future<void> setMusicPluginQuality(MusicPluginQuality quality) async {
    _musicPluginQualityOverrides.clear();
    await _musicPrefs.setMusicPluginQualityWire(quality.wire);
    await musicSession.engine.reopenCurrent(
      where: (MusicPlayItem item) => isMusicPluginPath(item.path),
    );
  }

  /// 只对 [path] 这首换档（不改默认）；它正在放就原位重取，是预排的下一首就重排下一首。
  @override
  Future<void> setMusicPluginQualityOverride(
    String path,
    MusicPluginQuality quality,
  ) async {
    if (quality == musicPluginQuality) {
      _musicPluginQualityOverrides.remove(path);
    } else {
      _musicPluginQualityOverrides[path] = quality;
    }
    notifyListeners();
    await musicSession.engine.reopenCurrent(
      where: (MusicPlayItem item) => item.path == path,
    );
  }

  Future<void> setMusicReplayGainPreampDb(double value) async {
    await _musicPrefs.setMusicReplayGainPreampDb(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicExclusiveOutput(bool value) async {
    await _musicPrefs.setMusicExclusiveOutput(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicAudioDevice(String value) async {
    await _musicPrefs.setMusicAudioDevice(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicVolume(double value) async {
    await _musicPrefs.setMusicVolume(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicSpeed(double value) async {
    await _musicPrefs.setMusicSpeed(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicDsdPcmRate(int value) async {
    await _musicPrefs.setMusicDsdPcmRate(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicTransitionMode(MusicTransitionMode value) async {
    await _musicPrefs.setMusicTransitionMode(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicCrossfadeMs(int value) async {
    await _musicPrefs.setMusicCrossfadeMs(value);
    await musicSession.engine.reapplySettings();
  }

  Future<void> setMusicCrossfadeContinuous(bool value) async {
    await _musicPrefs.setMusicCrossfadeContinuous(value);
    await musicSession.engine.reapplySettings();
  }

  /// 关插件管理器与中继（Apple Music 账号登记在进程生命周期上，随它收尾）。
  @override
  void dispose() {
    final MusicPluginManager? plugins = _musicPluginManager;
    if (plugins != null) {
      MediaLockSession.instance.unlocked.removeListener(plugins.sessionChanged);
      unawaited(plugins.dispose());
    }
    _musicPluginManager = null;
    _musicPluginRelay?.dispose();
    _musicPluginRelay = null;
    super.dispose();
  }
}
