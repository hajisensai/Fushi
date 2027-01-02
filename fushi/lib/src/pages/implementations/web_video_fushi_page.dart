import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/lookup/lookup_popup_pop_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show FushiRubySpan;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarReader;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/utils/components/fushi_adaptive_action_strip.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show fushiTopBarActionsBudget;
import 'package:fushi/src/focus/panel_focus_scope.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';
import 'package:fushi/src/media/playback_route_marks.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_m3e_chrome.dart';
import 'package:fushi/src/media/video/video_m3e_panel_theme.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/media/video/video_current_line_copy.dart';
import 'package:fushi/src/media/video/video_mining_text.dart';
import 'package:fushi/src/media/video/video_simultaneous_cues.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_subtitle_jump_panel.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/media/video/video_study_accrual_arbiter.dart';
import 'package:fushi/src/media/video/video_watch_tracker.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/src/media/video/web_video_bridge.dart';
import 'package:fushi/src/media/video/web_video_host_fullscreen.dart';
import 'package:fushi/src/media/video/web_video_hosting.dart';
import 'package:fushi/src/media/video/web_video_mine_snapshot.dart';
import 'package:fushi/src/media/video/web_video_seek_ledger.dart';
import 'package:fushi/src/media/video/web_video_session.dart';
import 'package:fushi/src/media/video/web_video_track_selection.dart';
import 'package:fushi/src/media/video/web_video_subtitle_generation.dart';
import 'package:fushi/src/media/video/web_video_subtitle_media.dart'
    show
        kWebVideoGeneratedTrackLang,
        webVideoGeneratedSubtitleLanguage,
        webVideoGeneratedTrackKey;
import 'package:fushi/src/web_adblock/web_adblock_service.dart'
    show WebAdblockService, webAdblockServiceProvider;
import 'package:fushi/src/media/video/web_video_shaders.dart';
import 'package:fushi/src/media/video/video_shader_tier.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/mining/advanced_mining/video_advanced_mining.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/immersion_capture.dart'
    show ImmersionCaptureResult, transcodeClipToCapture;
import 'package:fushi/src/mining/immersion_mining_engine.dart';
import 'package:fushi/src/mining/omitted_mining_media.dart';
import 'package:fushi/src/mining/mining_image_mode_target.dart';
import 'package:fushi/src/mining/web_mine_clip.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart';
import 'package:fushi/src/mining/web_mine_idle.dart';
import 'package:fushi/src/mining/web_mine_queue_run.dart';
import 'package:fushi/src/mining/web_mine_queue_store.dart';
import 'package:fushi/src/mining/web_mine_replay.dart';
import 'package:fushi/src/mining/web_mine_site_gate.dart';
import 'package:fushi/src/media/video/web_mine_auto_status.dart';
import 'package:fushi/src/media/video/web_mine_queue_dialog.dart';
import 'package:fushi/src/media/video/web_mine_return_state.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show
        AdvancedMiningSections,
        AdvancedMiningSentenceSection,
        AdvancedMiningSubmission;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show AdvancedMineFields, DictionaryPopupRealmKeyWebView, MinePopupResult;
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show MiningMediaCompression;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/popup_body_static_layer.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart'
    show
        RemoteFavoriteVideoPage,
        VideoFushiPage,
        favoriteSourceUnavailableException,
        miningClipTimeMs,
        resolveRemoteFavoriteVideoPage,
        resolveVideoLookupAnchorCue,
        subtitleLookupTerm;
import 'package:fushi/src/media/favorites/favorite_video_origin_failure.dart';
import 'package:fushi/src/media/video/remote_client_teardown.dart'
    show closeOwnedRemoteVideoClient;
import 'package:fushi/src/sync/remote_video_client.dart' show RemoteVideoClient;
import 'package:fushi/src/pages/implementations/subtitle_workbench_page.dart'
    show AppSubtitleWorkbenchHost;
import 'package:fushi/src/media/video/subtitle/remote_online_subtitle_search.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_search_seed.dart';
import 'package:fushi/src/media/video/video_remote_binding_support.dart';
import 'package:fushi/src/media/video/video_resource_check.dart'
    show isLocalVideoResourceMissing;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/sync/video_remote_host.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show RemoteMineResult;
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_engine/sync/video_remote_service.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/window_fullscreen_hosts.dart'
    show WindowFullscreenHost;
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/platform/desktop/window_fullscreen_lease.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi/src/utils/overlay_entry_lifecycle.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 内置网页播放器（Windows）：**网页视频制卡队列重放的后台宿主**（可捕获档，软件 DRM，帧可截）。
/// 用户看网页视频只用原生播放器页（「制卡优先」/「画质优先」两档同一套控件，拍板
/// cbKi3PN0G7-r2）；本页只由制卡交接打开——原生播放器页跑队列（[autoRunMineQueue] +
/// [returnHostingAfterMining]，跑完换回那一档）与后台空闲制卡（[closeAfterMining]）。重放之外它仍是
/// 完整的观看页（字幕列表面板、画面字幕叠层逐词查词、收藏句、快捷键），交接途中用户回来也能用。
///
/// 字幕从哪来：与浏览器扩展**同一份** `subtitle-providers.js`（站点 bridge 抓整集明文字幕轨 +
/// HTML5 textTracks 收割 + DOM 采样 live 轨）在主世界 document-start 注入，胶水
/// `web_video_glue.js` 把 store 变化与播放态投给本页（契约见 [web_video_bridge.dart]）。
///
/// 画面帧归站点（PlayReady 硬件档受保护输出），本页不碰像素；超分 / 截图 / 录制走独立的
/// 制卡环境（计划 P2/P3），观看体验不受影响。
class WebVideoFushiPage extends ConsumerStatefulWidget {
  const WebVideoFushiPage({
    required this.bookUid,
    required this.repo,
    this.softwareDrm = true,
    this.autoRunMineQueue = false,
    this.returnHostingAfterMining,
    this.idleAutoMining = false,
    this.mineReturnState,
    this.closeAfterMining = false,
    this.returnToBrowser = false,
    this.playlistCollectionId,
    this.youtubePlaylistId,
    super.key,
  });

  /// 选集面板的列表上下文（拍板台 zGXhhMAglH，与 `VideoFushiPage` 同名入参同义）：本集所在的
  /// 合集 / 打开它的 YouTube 播放列表。每集一本流媒体书，换集 = 换到那一本的播放页。
  final int? playlistCollectionId;
  final String? youtubePlaylistId;

  /// 交接来源是浏览器交接过来的播放器层（`VideoFushiPage.webBackToBrowser`）：换回原生播放器页
  /// 时原样带回，那边离开观看页才知道该回到下面那个浏览器标签页、而不是再压一个浏览器。
  final bool returnToBrowser;

  /// 本页是后台空闲自动制卡打开的（[WebMineBackgroundRunner]：用户没开着播放页）：
  /// 跑完 / 让位 / 放弃后直接关页，不恢复播放状态。
  final bool closeAfterMining;

  /// 打开后画面一就绪就自动跑本书的制卡队列（原生播放器页「跑制卡队列」的交接）。
  final bool autoRunMineQueue;

  /// 非 null = 本页是制卡交接（原生播放器页那一档的帧在别的页 / 画质优先截不到，换到本页重放）：
  /// 跑完 / 停止 / 让位后原地换回原生播放器页的这一档，并把 [mineReturnState] 带回去。
  final WebVideoHosting? returnHostingAfterMining;

  /// 交接的这一轮是**空闲自动制卡**（有输入即让位、只用静音录音）；false = 用户点的。
  final bool idleAutoMining;

  /// 重放前用户的播放状态（站点字幕轨 / 音轨 / 位置）。交接页：重放按其中的音轨录音，结束后
  /// 带回原档；非交接页（被换回来的那一页）：画面就绪后原样恢复。见 [WebMineReturnState]。
  final WebMineReturnState? mineReturnState;

  /// 书架流媒体书 uid（`video/stream/…`，与 mpv 视频页共用同一条 [VideoBooks] 行）。
  final String bookUid;
  final VideoBookRepository repo;

  /// 软件 DRM 档：Chrome UA + document-start EME 垫片（拒 PlayReady、Widevine 降软件级）。
  ///
  /// **默认 true，这不是降级而是唯一可行档**（2026-08-29 真机，见计划 §5.2）：fork 的显示链路是
  /// 对 WebView2 visual 的 WGC 捕获，硬件 PlayReady 在这条链路上直接报 Netflix D7703；软件档
  /// 给 Netflix 1080p（与 Chrome 关硬件加速同档），且帧可捕获 → 超分 / 截图 / 制卡全部可用。
  /// 传 false 只在 fork 将来有 HWND 窗口宿主模式（不经捕获）时才有意义。
  final bool softwareDrm;

  /// 可捕获（内置档）WebView2 环境：进程级单例（同一 user data folder 只能有一套浏览器参数），
  /// 建 WebView 的只有本页的内置档（制卡队列重放）；登录回抄（[syncWebVideoLoginToBrowser]）也读
  /// 它；原生播放器页「制卡优先」档也用这一份。「画质优先」档用的是窗口宿主档环境
  /// （[webVideoWindowedEnvironment]），不是这份。
  /// 实现见 [webVideoCapturableEnvironment]。
  static String capturableUserDataFolder() =>
      webVideoCapturableUserDataFolder();

  static Future<WebViewEnvironment> capturableEnvironment() =>
      webVideoCapturableEnvironment();

  /// 打开本页的唯一入口：路由层包 [FushiAppUiScaleNeutralizer]（WebView2 是平台纹理，
  /// 落在缩放画布里会被栅格化再放大 → 糊；与 `VideoFushiPage.neutralized` 同理）。
  static Widget neutralized({
    required String bookUid,
    required VideoBookRepository repo,
    bool autoRunMineQueue = false,
    WebVideoHosting? returnHostingAfterMining,
    bool idleAutoMining = false,
    WebMineReturnState? mineReturnState,
    bool closeAfterMining = false,
    bool returnToBrowser = false,
    int? playlistCollectionId,
    String? youtubePlaylistId,
  }) => FushiAppUiScaleNeutralizer(
    child: WebVideoFushiPage(
      bookUid: bookUid,
      repo: repo,
      autoRunMineQueue: autoRunMineQueue,
      returnHostingAfterMining: returnHostingAfterMining,
      idleAutoMining: idleAutoMining,
      mineReturnState: mineReturnState,
      closeAfterMining: closeAfterMining,
      returnToBrowser: returnToBrowser,
      playlistCollectionId: playlistCollectionId,
      youtubePlaylistId: youtubePlaylistId,
    ),
  );

  /// 集成测试钩子（debug/profile only，assert 注册；与 `HomePage.debugSelectTab` 同范式）：
  /// 离屏 / 非焦点下焦点驱动偶发不触发，真机验证用这些直达读状态 / 开列表 / seek。
  @visibleForTesting
  static WebVideoDebugSnapshot Function()? debugSnapshot;
  @visibleForTesting
  static VoidCallback? debugToggleList;
  @visibleForTesting
  static Future<void> Function(int ms)? debugSeek;

  /// 在站点页面里求值（诊断用：location / 标题 / 正文片段），返回 JSON 字符串。
  @visibleForTesting
  static Future<String?> Function(String js)? debugEvalJs;

  /// CDP 截图（页面 UI 可见；受保护视频区为黑），返回 PNG 字节。
  @visibleForTesting
  static Future<Uint8List?> Function()? debugScreenshot;

  /// 制卡队列真机钩子：把当前 cue（无则位置附近最近一条）按弹窗制卡同一路径入队，
  /// 回队列行 id；`debugRunMineQueue` 跑完整个队列（重放录音/截帧 → 引擎）后返回
  /// 一次重放抓到的媒体大小与 warning（引擎落卡结果：成功的行直接出表、warning 记诊断日志，
  /// 失败的行留在队列里看 status/error，见 [WebMineQueueStore.markDone]）。
  @visibleForTesting
  static Future<int?> Function(Map<String, String> fields)?
  debugEnqueueCurrentCue;
  @visibleForTesting
  static Future<List<WebMineReplayCapture>> Function()? debugRunMineQueue;

  /// P2：fork 是否确认超分着色器链已启用；切档钩子供同一时刻做开/关对照截图。
  @visibleForTesting
  static bool Function()? debugShaderActive;
  @visibleForTesting
  static Future<void> Function(VideoShaderTier tier)? debugSelectShaderTier;

  @override
  ConsumerState<WebVideoFushiPage> createState() => _WebVideoFushiPageState();
}

/// 队列重放的宿主适配：位置/播放态取页面状态轮询，seek/播/停走页面 JS，截图走 CDP。
class _WebMineHost implements WebMineReplayHost {
  _WebMineHost(this._page);

  final _WebVideoFushiPageState _page;

  @override
  int? get positionMs => _page._state?.positionMs;

  @override
  bool get isPlaying => _page._state?.isPlaying ?? false;

  @override
  Future<void> seek(int ms) => _page._seekMs(ms);

  @override
  Future<void> play() {
    _page._siteGate.verifyCapture();
    return _page._play();
  }

  @override
  Future<void> pause() => _page._pause();

  @override
  Future<Uint8List?> screenshot() async {
    try {
      return await _page._session?.controller?.takeScreenshot().timeout(
        const Duration(seconds: 8),
      );
    } catch (e) {
      ErrorLogService.instance.log('web_video', 'screenshot: $e');
      return null;
    }
  }

  @override
  Future<Uint8List?> frame() async {
    try {
      return await _page._session?.controller
          ?.takeScreenshot(
            screenshotConfiguration: ScreenshotConfiguration(
              compressFormat: CompressFormat.JPEG,
              quality: 85,
            ),
          )
          .timeout(const Duration(seconds: 2));
    } catch (e) {
      ErrorLogService.instance.logDiagnostic('web_video', 'frame: $e');
      return null;
    }
  }
}

/// 一句卡最终用的图片 / 音频（[_WebVideoFushiPageState._resolveCardMedia]）。
typedef _WebMineCardMedia = ({
  VideoMiningImageMode imageMode,
  Uint8List? cover,
  String coverName,
  Uint8List? audio,
  List<String> warnings,
});

/// [WebVideoFushiPage.debugSnapshot] 的只读快照。
typedef WebVideoDebugSnapshot = ({
  bool hasVideo,
  int? positionMs,
  bool playing,
  int trackCount,
  String? activeTrackKey,
  int cueCount,
  int currentCueIndex,
  String videoKey,
  bool listVisible,
});

/// 一次制卡从页面读走的东西：被查那句，以及按锚点字幕冻结的时间窗与所在视频（没有锚点 =
/// 纯字段制卡）。
typedef _WebMiningInputs = ({String sentence, WebVideoMineSnapshot? snapshot});

class _WebVideoFushiPageState extends ConsumerState<WebVideoFushiPage>
    with DictionaryPageMixin, StateResourceScope<WebVideoFushiPage>
    implements PopupBodyWebViewProvider {
  /// 缓存的 [AppModel]（浮层在 LayoutBuilder 回调里读，widget 失活后 `ref.read` 会抛）。
  late final AppModel _appModel = ref.read(appProvider);

  /// 本页站点（登录 cookie 进出都按它的 host）；环境准备好之前为 null。
  Uri? _siteUri;

  /// 软件 DRM 垫片：本页恒为可捕获档（制卡重放要截帧），见 [WebVideoFushiPage.softwareDrm]。
  bool get _softwareDrm => widget.softwareDrm;

  /// 超分档（计划 P2）：与 mpv 页同一套 Anime4K 文件，经 fork 的 libplacebo 通道跑在
  /// 页面帧上。`_shaderActive` = fork 确认已启用（DLL 缺失 / 解析失败都为 false）。
  VideoShaderTier _shaderTier = VideoShaderTier.off;
  bool _shaderActive = false;

  /// 只当 cue 仓库 + 字幕定位器用的 controller：永不 [VideoPlayerController.load]，
  /// 位置 / 播放态经 [VideoPlayerController.applyExternalPlaybackState] 由页面 JS 注入。
  final VideoPlayerController _controller = VideoPlayerController();

  late final DictionaryPopupController _popup = DictionaryPopupController(
    lowMemory: false,
    onLookupStackDepthChanged: recordLookupStackDepth,
    lookupSource: SrsLookupSource.video,
  );

  final VideoSubtitleHitTester _subtitleHitTester = VideoSubtitleHitTester();
  final VideoSubtitleListHitTester _listHitTester =
      VideoSubtitleListHitTester();
  final ValueNotifier<int> _searchRequests = ValueNotifier<int>(0);

  final FocusNode _focusNode = FocusNode(debugLabel: 'web-video-page');
  late final PageFocusOwnership _focusOwnership = PageFocusOwnership(
    node: _focusNode,
    canOwn: (FocusReclaimCause _) => mounted && !_popup.hasVisiblePopup,
  );

  /// 站点 WebView 的宿主会话（与原生播放器页的网页档同一个 [WebVideoSession]，gap-webvideo-11）：
  /// 环境与登录 cookie、注入脚本、WebView 设置（广告拦截 / 网站设置权限）、JS 调用包装与消息
  /// 分派、进程死亡后的重建（BUG-4983：在途 JS 调用随表面作废、回到死前页面）都在会话里。
  /// 准备好（[WebVideoSession.prepare]）之后才赋值，就绪前不建 WebView。
  WebVideoSession? _session;

  /// 表面的「代」（[WebVideoSession.surfaceGeneration]，每次进程死亡 +1）：重放循环与静音预起
  /// 据此判断录到 / 起好的东西是不是同一个表面上的。
  int get _surfaceGeneration => _session?.surfaceGeneration ?? 0;

  @override
  Object? get popupBodyWebViewId => _session?.controller?.getViewId();
  VideoBookRow? _row;

  /// 本集声明的内容语言：自己的 > 所在作品的默认语言（随 [_row] 一起读好）。
  String? _contentLanguage;
  String? _failReason;

  /// 站点当前视频身份、它名下的字幕轨与当前选择（与原生播放器页的网页档同一份
  /// [WebVideoTrackSelection]）。
  final WebVideoTrackSelection _trackSel = WebVideoTrackSelection();

  /// 用户（或手机遥控）这次会话里亲手选过轨：读回的生成字幕不再抢着选中。
  bool _trackUserChosen = false;

  /// 这本书登记的生成字幕（原生播放器页「生成字幕」管线产物，`video_books.subtitleSource`）：
  /// 打开时读回后挂到这一集的视频 key 下（[_installGeneratedTrack]）；站点换视频 key 时重挂。
  ({String path, List<AudioCue> cues})? _generatedSubtitle;

  /// 手机遥控绑定（[_registerRemote]）；null = 没登记（制卡交接页 / 已离页）。
  VideoRemotePlaybackBinding? _remoteBinding;
  final VideoRemoteCueCache _remoteCueCache = VideoRemoteCueCache();

  /// 播放控制意图计数（[_seekMs] / [_play] / [_pause] 等每次 +1），手机遥控的 `controlRevision`。
  int _remoteControlRevision = 0;

  /// 手机试听的终点（播放器轴毫秒）：播到就暂停；null = 没在试听。
  int? _remotePreviewEndMs;

  /// 手机「在线搜索字幕」的执行体（候选按 id 记在里面，随本页释放）。
  late final RemoteOnlineSubtitleSearch _remoteOnlineSubtitles =
      RemoteOnlineSubtitleSearch(
        registry: _appModel.downloadCenter.subtitleSearchRegistry,
        preferredLanguageFor: AppSubtitleWorkbenchHost(
          _appModel,
        ).preferredLanguageFor,
        saveDirectory: AppPaths.videoSubtitlesDirectory,
      );
  WebVideoPlaybackState? _state;

  /// M3E 顶栏胶囊的显隐（[VideoM3eChromeSlide] 的输入）：本页顶栏只随全屏整体卸载，
  /// 挂载即可见；每次（重新）挂载都从上方弹入。
  final ValueNotifier<bool> _m3eChromeVisible = ValueNotifier<bool>(true);

  /// M3E 顶栏下拉菜单钮：外观归 [VideoM3eIconButton]，菜单经这些 key 弹出
  /// （见 [_m3eMenuButton]）。
  final GlobalKey<PopupMenuButtonState<VideoShaderTier>> _shaderMenuKey =
      GlobalKey<PopupMenuButtonState<VideoShaderTier>>();
  final GlobalKey<PopupMenuButtonState<String>> _trackMenuKey =
      GlobalKey<PopupMenuButtonState<String>>();

  bool _listVisible = false;

  bool _hideNativeSubtitles = true;
  bool _overlayHidden = false;

  /// 窗口全屏（Fushi 切的）与站点 DOM 全屏分开记（[WebVideoHostFullscreen]，BUG-5414 备注）。
  final WebVideoHostFullscreen _fullscreen = WebVideoHostFullscreen();

  /// 查词按住播放的记账（与本地视频页同一个 [PlaybackHoldSet]）。
  late final PlaybackHoldSet _playbackHolds = PlaybackHoldSet(
    CallbackPlaybackHoldTarget(
      isPlaying: () => _controller.isPlaying,
      pause: () => unawaited(_playbackHoldCommand = _pause()),
      resume: () => unawaited(_playbackHoldCommand = _play()),
    ),
  );

  /// 最近一次由持有集合下发的暂停 / 续播（手机遥控查词要等它做完再回读播放态）。
  Future<void> _playbackHoldCommand = Future<void>.value();
  AudioCue? _lastLookupCue;

  /// 与 [_lastLookupCue] 同一刻记下的被查那句（同时显示的多行合一），制卡写进卡片。
  String _lastLookupSentence = '';
  final MiningSentenceDraft _miningDraft = MiningSentenceDraft();

  OverlayEntry? _popupOverlayEntry;
  bool _overlayInert = false;

  int _lastPersistedSec = -1;
  VideoWatchTracker? _watchTracker;

  /// 学习计时门（与本地视频页 / 漫画 / PDF 同一判据 [studyClockGateMayRun]）：真后台
  /// 停、失焦时仍在播才计、被根导航上的路由盖住停。只在 tracker 采样期间起表
  /// （队列重放 / 后台制卡页不采样，见 [_syncWatchTracker]）。
  ///
  /// 与本地视频页同一装配：起表时从设置刷空闲门；焦点在本 app 的桌面查词窗里（窗口
  /// 宿主档点词弹的就是它）不算失焦——暂停查词也算时间；每次落定向跨面仲裁
  /// [VideoStudyAccrualArbiter] 报到。
  late final StudyClockRunGate _studyClockGate = StudyClockRunGate.forClock(
    () {
      final VideoWatchTracker? tracker = _watchTracker;
      if (tracker == null || !tracker.isSampling) return null;
      return tracker.clock;
    },
    idleTimeout: () => _appModel.prefsRepo.readingIdleTimeout,
    focusHeldByOwnWindow: () =>
        GlobalLookupController.instance.desktopLookupInFlight,
    onApplied: (bool running, bool appForeground) =>
        _studyAccrualClaim.update(running: running, foreground: appForeground),
  );

  /// 本页在视频跨面入账仲裁里的登记；时钟的 `isActive` 读它的 [timeAllowed]。
  late final VideoStudyAccrualClaim _studyAccrualClaim =
      VideoStudyAccrualArbiter.instance.claim(
        surface: VideoStudySurface.inApp,
        settle: () => _watchTracker?.clock.flushNow(),
      );

  /// 计时开始方式已按偏好设定过（本页首次建 tracker 时一次）。
  bool _studyStartModeApplied = false;

  /// 手动暂停旗翻转（含开始方式的自动起表）→ 重建顶栏计时键。
  void _onStudyManualPauseChanged() {
    if (mounted) setState(() {});
  }

  /// 顶栏计时键：手动停 / 续学习计时（与本地视频页控制条计时键同一入口语义）。
  void _toggleStudyClockManualPause() => _studyClockGate.toggleManualPause();

  void _onStudyLifecycleChanged(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
        _studyClockGate.setUnfocused(true);
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _studyClockGate.setLifecycleStopped(true);
      case AppLifecycleState.resumed:
        _studyClockGate.setUnfocused(false);
        _studyClockGate.setLifecycleStopped(false);
      case AppLifecycleState.detached:
        break;
    }
  }

  /// 本视频已收藏句缓存（`text|startMs`），列表面板星标同步读。
  final Set<String> _favoritedKeys = <String>{};

  /// 自动制卡队列（schema v90 `web_mine_queue`）：观看时入队，本页可捕获档逐句重放落卡。
  late final WebMineQueueStore _mineQueue = WebMineQueueStore(
    _appModel.database,
  );
  int _minePending = 0;

  /// 重放失败留在队列里的行数（视频到不了、录音 / 落卡失败、重复卡）：角标数的是
  /// 待办 + 失败，失败行要在「制卡队列」列表里看得见、能重试，不能只在结果胶囊里一闪。
  int _mineFailed = 0;
  bool _mineRunning = false;
  final WebMineSiteGate _siteGate = WebMineSiteGate();
  bool _stopReplay = false;
  bool get _mineStopRequested => _stopReplay;
  set _mineStopRequested(bool value) {
    _stopReplay = value;
    if (value) _siteGate.interrupt();
  }

  ({int done, int total})? _mineProgress;
  bool _autoRunTriggered = false;

  /// 本轮是空闲自动制卡（静音重放、有输入即让位），不是用户点的。
  bool _mineAuto = false;

  /// 空闲自动制卡给用户看的状态胶囊（结果态留到用户关掉）。
  WebMineAutoStatus? _autoStatus;

  /// 空闲判定 + 让位（仅 Windows：判据是 `GetLastInputInfo`，静音录音也只有 Windows）。
  WebMineIdleScheduler? _idleScheduler;

  /// 内置档第一次开播时查一次上次崩溃留下的「会话音量被压低」残留（见
  /// [LoopbackGalAudioSource.restoreDuckedSessions]）。
  bool _duckResidueChecked = false;

  /// 空闲交接页在 WebView 建出来之前就起好的静音采集（站点一加载就会自动播放，等开跑再
  /// 压低就外放了几秒）。开跑时由 [_startReplayAudio] 接手；没开跑就离页由 dispose 停掉。
  ({LoopbackGalAudioSource source, PcmFormat format})? _preStartedAudio;
  Future<void>? _preStartFuture;

  /// 最近一次静音采集起不来的原因码（[LoopbackGalAudioSource.lastStartError]）。
  String? _silentStartError;

  /// 本页静音采集因暂时性原因（找不到进程 / 忙）失败过：本页不再自动开跑。系统不支持
  /// 则是进程级的 [WebMineIdleScheduler.silentCaptureUnavailable]。
  bool _autoGaveUp = false;

  /// [_closeAfterMining] 已经关过页（让位 / 放弃 / 跑完可能先后都走到收尾）。
  bool _closedAfterMining = false;

  /// 本页是制卡宿主（交接页 / 后台制卡页），不是用户自己在看的那一页：WebView 一建好
  /// 就要静音（站点会自动播放），也不做用户本人才有的「会话音量残留还原」。
  bool get _isMiningHost =>
      widget.returnHostingAfterMining != null || widget.closeAfterMining;

  /// 本页此刻的播放头是不是用户自己的观看进度。队列重放期间的 seek / 播放是机器驱动；制卡
  /// 宿主页（[_isMiningHost]）则整页都是：开跑前站点自动播放，跑完到换回原档 / 关页之间停在
  /// 最后一句重放处。不是用户的播放头就不写续播点、不计观看时长（BUG-4834）。
  bool get _playheadIsUsers => !_mineRunning && !_isMiningHost;

  /// 自动制卡已触发、但还在起音频 / 读队列（[_mineRunning] 尚未置位）时用户回来了：
  /// 开跑那一刻直接让位。
  bool _autoYieldRequested = false;

  /// 本轮重放前用户的状态（交接页取 [WebVideoFushiPage.mineReturnState]，原页取开跑时的快照）。
  WebMineReturnState? _replayOrigin;

  /// 待恢复的播放状态：画面就绪后由 [_applyPendingRestore] 逐拍对齐（站点轨清单可能晚到）。
  WebMineRestoreTracker? _pendingRestore;

  /// 重放途中表面死了、重建出来的新页面还没轮到收尾恢复（[_applyPendingRestore] 在
  /// [_mineRunning] 期间不动）：这段时间站点自动播放一律就地暂停。新页面不在死前那份静音采集
  /// 的进程树里，本轮收尾又会还原会话音量——不停下就是用户不在场时外放。收尾（cleanup）清掉，
  /// 交给按开跑前状态的恢复接手。
  bool _holdRebuiltSurfacePaused = false;

  /// 真机钩子收集：非 null 时每句重放抓到的媒体都记一份（只在 debugRunMineQueue 内）。
  List<WebMineReplayCapture>? _debugCaptures;

  @override
  AppModel get mixinAppModel => _appModel;

  @override
  ThemeData get mixinTheme => Theme.of(context);

  @override
  String get dictionarySourceType => kStatSourceVideo;

  /// 制卡后「关闭弹窗、不续播」（拍板台 8ldy3d8XFA）：撤掉查词暂停标记，随后
  /// [_popNestedPopupAt] 关栈时就不续播。
  @override
  void dropLookupPauseMark() => _playbackHolds.surrender();

  /// 查词 / 制卡计数归属 = 观看时长同一身份（时钟 `mediaKey` = [WebVideoFushiPage.bookUid]），
  /// 与本地视频页 `_studyStatsIdentity` 同律；此前未覆写，网页档的查词 / 制卡只进汇总。
  @override
  ({String? bookKey, String? title})? get lookupBookIdentity =>
      (bookKey: widget.bookUid, title: _row?.title ?? '');

  @override
  ModuleId? get lookupHostModule => ModuleId.video;

  @override
  ShortcutSurface? get dictionaryPopupInputSurface => ShortcutSurface.video;

  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions => <ShortcutAction>{
    ...ShortcutAction.actionsForScope(ShortcutScope.video),
    ShortcutAction.globalBack,
  };

  @override
  bool onDictionaryPopupInputToken(String token) {
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: _appModel.shortcutRegistry,
      token: token,
      surface: ShortcutSurface.video,
    );
    if (hit == null) return false;
    // 弹窗自己的键已在弹窗上执行（BUG-5968），其余已绑视频键先关顶层浮层。
    if (hit.ranOnPopup) return true;
    _popNestedPopupAt(_popup.lastVisibleIndex);
    return true;
  }

  /// 学习时钟段 dateKey 的统计历法读取器（激活配置，绑在 ProviderContainer 上）：
  /// initState 里取一次，时钟在页面卸载后的收尾 flush 照样能调。
  late final StatCalendar Function() _activeStatCalendar;

  @override
  void initState() {
    super.initState();
    _activeStatCalendar = activeStatCalendarReader(
      ProviderScope.containerOf(context, listen: false),
    );
    _controller.bindSeekBackend(_seekLedger);
    attachLookupCounter(_popup);
    // 生命周期 → [_studyClockGate]（本页不是 WidgetsBindingObserver）。
    final AppLifecycleListener studyLifecycle = AppLifecycleListener(
      onStateChange: _onStudyLifecycleChanged,
    );
    onTeardown(studyLifecycle.dispose);
    // 开着网页视频直接退出 app：不走 dispose，由退出路径来取最后一笔（BUG-2251）。
    final ExitFlushCallback exitFlush = ExitFlushRegistry.instance.register(
      _flushForExit,
    );
    onTeardown(() => ExitFlushRegistry.instance.unregister(exitFlush));
    listenTo(_studyClockGate.manualPauseListenable, _onStudyManualPauseChanged);
    // 桌面查词窗被关掉：焦点不再「在本 app 的查词窗里」，计时门按真实失焦重判。
    GlobalLookupController.instance.addHiddenListener(_studyClockGate.sync);
    onTeardown(
      () => GlobalLookupController.instance.removeHiddenListener(
        _studyClockGate.sync,
      ),
    );
    _popup.bodyStaticLayer.resolveBody = () => popupBodyWebViewId;
    onTeardown(
      () => _popup.bodyStaticLayer.resolveBody = null,
      slot: #resolveBody,
    );
    _controller.addListener(_onControllerChanged);
    assert(() {
      WebVideoFushiPage.debugSnapshot = () => (
        hasVideo: _state?.hasVideo ?? false,
        positionMs: _state?.positionMs,
        playing: _state?.isPlaying ?? false,
        trackCount: _trackSel.tracks.length,
        activeTrackKey: _trackSel.activeKey,
        cueCount: _controller.cues.length,
        currentCueIndex: _controller.currentCueIndex,
        videoKey: _trackSel.videoKey,
        listVisible: _listVisible,
      );
      WebVideoFushiPage.debugToggleList = _toggleList;
      WebVideoFushiPage.debugSeek = _seekMs;
      WebVideoFushiPage.debugEvalJs = (String js) async =>
          _session?.evaluateRaw(js);
      WebVideoFushiPage.debugScreenshot = () async =>
          _session?.controller?.takeScreenshot();
      WebVideoFushiPage
          .debugEnqueueCurrentCue = (Map<String, String> fields) async {
        final List<AudioCue> cues = _controller.cues;
        final int pos = _state?.positionMs ?? 0;
        final AudioCue? cue =
            _controller.currentCue ??
            (cues.isEmpty ? null : cues[nearestCueIndexAtOrBefore(cues, pos)]);
        if (cue == null) return null;
        _lastLookupCue = cue;
        _lastLookupSentence = '';
        await onMineEntry(fields);
        final List<WebMineQueueRow> rows = await _mineQueue.pending(
          widget.bookUid,
        );
        return rows.isEmpty ? null : rows.last.id;
      };
      WebVideoFushiPage.debugRunMineQueue = () async {
        _debugCaptures = <WebMineReplayCapture>[];
        await _runMineQueue();
        return _debugCaptures ?? const <WebMineReplayCapture>[];
      };
      WebVideoFushiPage.debugShaderActive = () => _shaderActive;
      WebVideoFushiPage.debugSelectShaderTier = _selectShaderTier;
      return true;
    }());
    // BUG-2230：`_init` 的异常必须有归宿。它是 fire-and-forget，内部又有几处**真会抛**
    // 的 await（`rootBundle.loadString` 资源缺失、`WebViewEnvironment.create` 在 WebView2
    // Runtime 缺失 / 用户数据目录被占用时直接抛、会话准备里抄登录 cookie 的 IO）。
    // 从前抛出后 `_failReason` 恒 null、`_row` 恒 null ⇒ 页面永久停在**无 AppBar 的转圈**
    // 分支上，桌面端没有系统返回键 ⇒ 用户进来就出不去（与 BUG-2229 同构）。
    if (widget.idleAutoMining) {
      // 空闲自动制卡页（交接页 / 后台制卡页）的开跑截止：页面开了却一直没开跑（加载失败、
      // 站点停在登录 / 选人页、打开时队列已被别处跑空）就按放弃收尾，不让一页无人值守的
      // 网页视频挂到用户回来、也不让后台调度卡在这一本上。
      ownTimer(Timer(kWebMineAutoStartTimeout, _onAutoStartTimeout));
    }
    unawaited(_initGuarded());
  }

  /// 空闲自动制卡页到点仍没开跑：整轮放弃（交接页换回原档，后台制卡页关页）。
  void _onAutoStartTimeout() {
    if (!mounted || _autoRunTriggered || _mineRunning) return;
    _autoRunTriggered = true;
    ErrorLogService.instance.log(
      'web_video.mineQueue',
      'idle auto mining never started: '
          'row=${_row != null} hasVideo=${_state?.hasVideo ?? false} '
          'pending=$_minePending fail=$_failReason',
    );
    _finishMining(auto: true, status: const WebMineAutoUnavailable());
  }

  /// [_init] 的异常边界：任何未预期失败都落进已有的**带 AppBar** 失败态，
  /// 而不是把用户锁在无出口的加载态里。
  Future<void> _initGuarded() async {
    try {
      await _init();
    } on Exception catch (e, st) {
      // release 版 Windows 上 stdout 无人接收，debugPrint 等于丢弃——而 BUG-2230
      // 的立论就是「异常无归宿」。给了用户归宿（失败终态）就不能把诊断也扔了：
      // WebViewEnvironment.create 失败 / 资源缺失 / cookie 拷贝 IO 错这三类根因
      // 只有落进 error_log 才区分得出来。
      ErrorLogService.instance.log('web_video', 'init failed: $e', st);
      debugPrint('WebVideoFushiPage init failed: $e\n$st');
      if (!mounted) return;
      setState(() => _failReason = t.video_load_failed_generic);
    }
  }

  /// 把本页路由登记成「播放页」：底下的浏览页据此让网页别跟着播（BUG-4084）。
  final PlaybackRouteMark _playbackRouteMark = PlaybackRouteMark();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playbackRouteMark.attach(ModalRoute.of(context));
    _studyClockGate.attach(ModalRoute.of(context));
  }

  @override
  void dispose() {
    _overlayInert = true;
    _playbackRouteMark.dispose();
    assert(() {
      WebVideoFushiPage.debugSnapshot = null;
      WebVideoFushiPage.debugToggleList = null;
      WebVideoFushiPage.debugSeek = null;
      WebVideoFushiPage.debugEvalJs = null;
      WebVideoFushiPage.debugScreenshot = null;
      WebVideoFushiPage.debugEnqueueCurrentCue = null;
      WebVideoFushiPage.debugRunMineQueue = null;
      WebVideoFushiPage.debugShaderActive = null;
      WebVideoFushiPage.debugSelectShaderTier = null;
      return true;
    }());
    _mineStopRequested = true;
    _unregisterRemote();
    // 本页（可捕获档）里登录的站点会话抄回共享 cookie 罐（app 内浏览器，BUG-3801）。
    final Uri? site = _siteUri;
    if (site != null) unawaited(syncWebVideoLoginToBrowser(site));
    _idleScheduler?.dispose();
    // 交接页没开跑就离开：停掉预起的静音采集（native 随即还原会话音量）。
    unawaited(_preStartedAudio?.source.stop());
    _preStartedAudio = null;
    // 当场写、不推迟：退出路径会等在途的写（[ExitFlushRegistry.track]，BUG-2251）。
    unawaited(_watchTracker?.close());
    _watchTracker = null;
    // 先摘监听再释放计时门。
    releaseResources();
    _studyClockGate.dispose();
    _studyAccrualClaim.release();
    // 机器驱动的播放头不是用户的续播点，[_recordProgress] 自己会挡（[_playheadIsUsers]）。
    unawaited(ExitFlushRegistry.instance.track(_flushPosition()));
    final OverlayEntry? entry = _popupOverlayEntry;
    if (entry != null) {
      removeAndDisposeOwnedOverlayEntry(entry);
      _popupOverlayEntry = null;
    }
    if (_fullscreen.window) {
      // 全屏中退页：窗口全屏态不随路由消失，本页切进去的必须亲手还回去，否则回到书架
      // 的是一扇没有标题栏、盖着任务栏的巨窗；借用来的（用户自己开的）原样留着
      // （BUG-6025，[WindowFullscreenLease]）。
      unawaited(WindowFullscreenLease.exit());
      if (Platform.isWindows) {
        FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: false);
      }
    }
    _session?.dispose();
    _session = null;
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    unawaited(_seekLedger.dispose());
    _popup.dispose();
    _searchRequests.dispose();
    _m3eChromeVisible.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // ── 初始化 ────────────────────────────────────────────────────────────

  Future<void> _init() async {
    final VideoBookRow? row = await widget.repo.getByBookUid(widget.bookUid);
    if (!mounted) return;
    if (row == null) {
      setState(() => _failReason = t.video_load_failed_not_found);
      return;
    }
    final Uri? uri = Uri.tryParse(rootRegistry.localPathOrEmpty(row.videoPath));
    if (uri == null || uri.host.isEmpty) {
      setState(() => _failReason = t.video_load_failed_not_found);
      return;
    }
    _shaderTier = webVideoShaderTierFromPref(
      _appModel.prefsRepo.getPref(kWebVideoShaderTierPrefKey),
    );
    // 环境 / 登录 cookie / 注入脚本 / 广告拦截与原生播放器页的网页档同一个会话
    //（web_video_session.dart）；内置档从共享罐抄登录态（BUG-3801）也在 prepare 里。
    final WebAdblockService adblock = ref.read(webAdblockServiceProvider);
    await warmWebVideoAdblock(adblock, logTag: 'web_video.adblockLoad');
    if (!mounted) return;
    final WebVideoSession session = WebVideoSession(
      bookUid: widget.bookUid,
      pageUrl: rootRegistry.localPathOrEmpty(row.videoPath),
      hosting: WebVideoHosting.builtin,
      softwareDrm: _softwareDrm,
      // Flutter 叠层画在 WebView 上面、WebView 照常收输入，整页始终是播放页。
      underlay: false,
      pageLookup: false,
      hideNativeSubtitles: _hideNativeSubtitles,
      adblock: adblock,
      browserPrefs: _appModel.prefsRepo,
      onTrack: _onTrack,
      onState: _onState,
      onSeekDone: _onSeekDone,
      onKeyToken: _onKeyToken,
      onSurfaceCreated: _onSurfaceCreated,
      onDocumentReady: _onDocumentReady,
      onProcessGone: _onSurfaceGone,
    );
    try {
      await session.prepare(shortcuts: _appModel.shortcutRegistry);
    } catch (_) {
      session.dispose();
      rethrow;
    }
    // 读失败非致命：退回这一集自己的值。
    final String? contentLanguage =
        await declaredContentLanguage(
          _appModel.database,
          MediaKind.video,
          row.bookUid,
          own: row.language,
        ).catchError((Object e, StackTrace st) {
          debugPrint('[WebVideo] 读作品内容语言失败（非致命）: $e\n$st');
          return row.language;
        });
    if (!mounted) {
      session.dispose();
      return;
    }
    _siteUri = uri;
    unawaited(_refreshFavoriteCache());
    unawaited(_refreshMinePending());
    setState(() {
      _row = row;
      _contentLanguage = contentLanguage;
      _session = session;
    });
    if (Platform.isWindows) _startIdleScheduler();
    _registerRemote();
    unawaited(_restoreGeneratedSubtitle(row));
    // 被制卡交接换回来的这一页：画面就绪后把重放前的集 / 轨 / 位置还原。
    if (widget.returnHostingAfterMining == null) {
      _beginRestore(widget.mineReturnState);
    }
    schedulePostFrame((_) => _seedWarmPopup());
  }

  /// WebView 进程死后、表面重建前（BUG-4983，[WebVideoSession.onProcessGone]）。会话已作废死
  /// 表面（在途 JS 调用以 null 结束、控制器置空、表面换代）并记下死前所在的页面，随后换环境、
  /// 重建回到那里。宿主 State 不随表面重建，页面自己绑在死表面上的东西在这里作废，否则新
  /// WebView 起来之前它们一直被当成活的：最后一拍播放态（重放循环拿它判「播到了没有」）、
  /// 超分确认、绑在死前浏览器进程上的静音预起。然后按死前快照恢复集 / 轨 / 位置；正在重放时
  /// 不恢复——本轮会因表面换代结束，收尾时按开跑前的状态恢复（[_beginRestore]）。
  Future<void> _onSurfaceGone() async {
    final WebVideoPlaybackState? last = _state;
    _shaderActive = false;
    _state = null;
    _siteGate.surfaceGone();
    _seekLedger.abort(); // 渲染进程没了：在途的 seek 不会再有回执
    final ({LoopbackGalAudioSource source, PcmFormat format})? pre =
        _preStartedAudio;
    _preStartedAudio = null;
    _preStartFuture = null;
    if (pre != null) unawaited(pre.source.stop());
    if (last != null &&
        !_mineRunning &&
        !_isMiningHost &&
        _pendingRestore == null) {
      _beginRestore(WebMineReturnState.of(last));
    }
    if (_mineRunning) _holdRebuiltSurfacePaused = true;
  }

  /// 新建（含进程死亡后重建）的 WebView 就绪：挂绑在这个 WebView 上的东西。
  void _onSurfaceCreated(InAppWebViewController _) {
    _popup.bodyStaticLayer.bodyChanged();
    if (_isMiningHost && Platform.isWindows) {
      // 控制器建好 = 浏览器进程已在；站点还没加载完、还没自动播放。后台制卡页同样
      // 要预起：它没有交接档，但站点照样一加载就带声音自动播放。
      _preStartFuture ??= _preStartSilentAudio();
    }
    unawaited(_applyShaderTier());
  }

  /// 每个文档加载完（会话已重投整轨）：重挂属于当前文档、整页导航会丢的页面状态。
  void _onDocumentReady() {
    _seekLedger.abort(); // 上一份文档里在途的 seek 随文档一起没了
    unawaited(_setNativeSubtitlesHidden(_hideNativeSubtitles || _mineRunning));
    // BUG-2260：队列换集走 loadUrl 整页重载，上一份文档里的 chrome 隐藏 <style> 随之消失，
    // 之后每张卡都带控制条/分级提示。隐藏态归 Dart 所有，新文档就绪时按 _mineRunning 重挂。
    unawaited(_setPlayerChromeHidden(_mineRunning));
  }

  void _seedWarmPopup() {
    if (!mounted) return;
    _popup.lowMemory = _appModel.prefsRepo.lowMemoryMode;
    setState(() => _popup.seedWarmSlot());
    _syncPopupOverlay();
  }

  // ── JS → Dart ─────────────────────────────────────────────────────────

  void _onTrack(WebVideoTrack track) {
    _trackSel.tracks[track.key] = track;
    _reselectTrack(updatedKey: track.key);
  }

  /// 轨集 / 当前视频变化后重选当前轨并灌进 controller（同轨更新也要灌：live 轨边看边长）。
  /// 选择与重灌判据和原生播放器页的网页档同一份 [WebVideoTrackSelection.reselect]。
  void _reselectTrack({String? updatedKey}) {
    final WebVideoTrackReselect r = _trackSel.reselect(
      updatedKey: updatedKey,
      preferredLanguage: webVideoPreferredSubtitleLanguage(
        subtitleWorkbenchLanguage: _appModel.prefsRepo.jimakuDefaultLanguage,
        bookLanguage: _contentLanguage,
        defaultContentLanguage: _appModel.defaultContentLanguage,
      ),
    );
    if (!r.reload) return;
    _controller.setCues(r.cues);
    final int? pos = _state?.positionMs;
    if (pos != null) _controller.updateCueForPosition(pos);
    if (r.changed && mounted) setState(() {});
  }

  void _onState(WebVideoPlaybackState state) {
    final bool videoChanged = state.videoKey != _trackSel.videoKey;
    _state = state;
    _siteGate.publish(state);
    if (videoChanged) {
      final bool generatedWasActive =
          _trackSel.activeKey != null &&
          _trackSel.activeKey == webVideoGeneratedTrackKey(_trackSel.videoKey);
      _seekLedger.abort(); // 上一个视频上在途的 seek 不会再有回执
      _trackSel.beginVideo(state.videoKey);
      _reselectTrack();
      _installGeneratedTrack(
        select: webVideoGeneratedTrackReselectOnVideoChange(
          generatedWasActive: generatedWasActive,
          userChosen: _trackUserChosen,
          subtitlesOff: _trackSel.subtitlesOff,
        ),
      );
    }
    final int? pos = state.positionMs;
    final int? previewEnd = _remotePreviewEndMs;
    if (pos != null && previewEnd != null && pos >= previewEnd) {
      // 手机试听的那段放到终点：停下（与原生播放器 playRangeMs 到点暂停同义）。试听自己的
      // 收尾不是「有人动过播放」，不走计数的 [_pause]（与扩展 remotePlayRange 同）。
      _remotePreviewEndMs = null;
      unawaited(_js('window.__fushiWebVideo.pause()'));
    }
    if (pos != null) {
      _controller.applyExternalPlaybackState(
        positionMs: pos,
        playing: state.isPlaying,
        durationMs: state.durationMs,
      );
      // 机器驱动的播放头（队列重放期间 / 制卡宿主页全程）不算观看进度、不计观看时长。
      if (_playheadIsUsers) {
        _maybeRecordProgress(pos);
        _syncWatchTracker();
      }
    }
    // 站点自己的全屏只改「站点全屏」那一位：不覆盖 Fushi 切的窗口全屏（否则全屏键进窗口全屏
    // 后下一拍快照 fs=false 就把它改回「没全屏」）。
    if (_fullscreen.reportSite(state.fullscreen) && mounted) setState(() {});
    if (!_duckResidueChecked &&
        state.isPlaying &&
        !_mineRunning &&
        !_isMiningHost &&
        Platform.isWindows) {
      // 用户自己开播时内置档会话若还停在 -100 dB（上次静音重放中途进程被杀），就地还原。
      _duckResidueChecked = true;
      unawaited(
        LoopbackGalAudioSource.restoreDuckedSessions(
          WebVideoFushiPage.capturableUserDataFolder(),
        ),
      );
    }
    if (_holdRebuiltSurfacePaused && state.isPlaying) {
      // 机器的收尾动作，不是有人动过播放：不走计数的 [_pause]（与试听到点暂停同）。
      unawaited(_js('window.__fushiWebVideo.pause()'));
    }
    _applyPendingRestore(state);
    _maybeAutoRunMineQueue();
  }

  void _onKeyToken(String token) {
    final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
      registry: _appModel.shortcutRegistry,
      token: token,
      surface: ShortcutSurface.video,
    );
    if (hit == null || hit.ranOnPopup) return;
    final ShortcutAction action = hit.action;
    if (_popup.hasVisiblePopup) {
      _popNestedPopupAt(_popup.lastVisibleIndex);
      return;
    }
    videoActionCallbacks(_shortcutActions())[action]?.call();
  }

  // ── Dart → JS ─────────────────────────────────────────────────────────

  /// 页面命令（`window.__fushiWebVideo.*`）走会话的唯一包装 [WebVideoSession.evaluate]：WebView
  /// 还没建 / 已死返回 null，进程死亡时在途调用以 null 结束，不把重放循环挂死。
  Future<Object?> _js(String expression) async =>
      _session?.evaluate(expression);

  // 播放控制意图都记一笔 [_remoteControlRevision]（手机遥控据此判断查词期间电脑上有没有
  // 人动过播放，语义同 [VideoPlayerController.remoteControlRevision]）。
  //
  // seek 只有这一个出口。每次都先在控制器的 [SeekTracker] 里登记成在途（[cue] 非空 =
  // 跳到这一句，高亮钉在它上面；否则是普通跳转，字幕按目标位置算），再带序号发给页面；
  // glue / bridge 在途时把连发的 seek 合并成「落地后补发最后一个」。收场只听页面的事实
  // （[_seekLedger]）：回执、没发出去、换了视频、换了文档、渲染进程没了。连按 ←/→ 的
  // 相对跳转以在途目标为基准（[VideoPlayerController.resumePositionMs]），而不是以还没
  // 追上的轮询位置为基准对同一落点反复 seek。
  Future<void> _seekMs(int ms, {AudioCue? cue}) async {
    _remoteControlRevision++;
    if (cue != null) {
      unawaited(_controller.skipToCue(cue));
    } else {
      _controller.notifyExternalSeek(ms);
    }
    final int id = _seekLedger.begin();
    final Object? result = await _js('window.__fushiWebVideo.seek($ms, $id)');
    if (result != 'bridge' && result != 'direct') _seekLedger.notSent(id);
  }

  /// 站点 `<video>` 上在途的 seek：本页控制器的 seek 后端
  /// （[VideoPlayerController.bindSeekBackend]）。
  final WebVideoSeekLedger _seekLedger = WebVideoSeekLedger();

  /// seek 回执写日志的判据与限流状态（与播放器后端同一份，BUG-4186 诊断）。
  final WebVideoSeekDoneLog _seekDoneLog = WebVideoSeekDoneLog();

  int _relativeSeekBaseMs() =>
      _controller.resumePositionMs?.sinkMs ?? _state?.positionMs ?? 0;

  void _onSeekDone(WebVideoSeekDone? done) {
    if (done == null) return;
    final String? line = _seekDoneLog.lineFor(done);
    if (line != null) ErrorLogService.instance.log('web_video', line);
    _seekLedger.done(id: done.id, ok: done.ok);
  }

  @startsPlayback
  Future<void> _play() {
    _remoteControlRevision++;
    return _js('window.__fushiWebVideo.play()');
  }

  Future<void> _pause() {
    _remoteControlRevision++;
    return _js('window.__fushiWebVideo.pause()');
  }

  Future<void> _togglePlay() {
    _remoteControlRevision++;
    return _js('window.__fushiWebVideo.toggle()');
  }

  Future<void> _setRate(double rate) {
    _remoteControlRevision++;
    return _js('window.__fushiWebVideo.setRate($rate)');
  }

  Future<void> _setNativeSubtitlesHidden(bool hidden) =>
      _js('window.__fushiWebVideo.setNativeSubtitlesHidden($hidden)');
  Future<void> _setPlayerChromeHidden(bool hidden) =>
      _js('window.__fushiWebVideo.setPlayerChromeHidden($hidden)');

  Future<void> _seekRelative(int deltaMs) {
    final int pos = _relativeSeekBaseMs();
    return _seekMs((pos + deltaMs).clamp(0, 1 << 31));
  }

  Future<void> _seekToCueOffset(int delta) async {
    final List<AudioCue> cues = _controller.cues;
    if (cues.isEmpty) return;
    final int current = _controller.currentCueIndex;
    final int target = current < 0
        ? (delta < 0
              ? nearestCueIndexAtOrBefore(cues, _state?.positionMs ?? 0)
              : 0)
        : (current + delta).clamp(0, cues.length - 1);
    if (target < 0) return;
    await _seekMs(cues[target].startMs);
  }

  Future<void> _adjustRate(double delta) =>
      _setRate(((_state?.rate ?? 1.0) + delta).clamp(0.25, 4.0));

  // ── 进度 / 统计登记（与视频页远端分支同口径）──────────────────────────

  void _maybeRecordProgress(int posMs) {
    final int sec = posMs ~/ 1000;
    if (sec == _lastPersistedSec) return;
    _lastPersistedSec = sec;
    unawaited(_recordProgress(posMs));
  }

  /// 续播点写库的唯一出口（每秒一次的 [_maybeRecordProgress]、dispose / 切宿主档的
  /// [_flushPosition] 都经这里），所以「不是用户的播放头不写」只在这里判一次。进度表按
  /// 远端流的门槛记（[VideoProgressSource.remotePlayback]：近起点不算看过）。
  Future<void> _recordProgress(int posMs) async {
    if (!_playheadIsUsers || _row == null) return;
    try {
      await VideoProgressStore.of(_appModel.database).record(
        VideoProgressKey(widget.bookUid),
        posMs,
        source: VideoProgressSource.remotePlayback,
        durationMs: _state?.durationMs,
      );
    } catch (e) {
      ErrorLogService.instance.log('web_video', 'persist: $e');
    }
  }

  Future<void> _flushPosition() async {
    final int? pos = _state?.positionMs;
    if (pos == null) return;
    await _recordProgress(pos);
  }

  /// 进程退出 / 退后台的统一 flush（[ExitFlushRegistry]）：续播点与观看统计。**不停**采样：
  /// 安卓失焦也走这里，本页没有「回前台重启采样」，停着的画面不再发快照来续。
  Future<void> _flushForExit() async {
    await Future.wait<void>(<Future<void>>[
      _flushPosition(),
      _watchTracker?.flushNow() ?? Future<void>.value(),
    ]);
  }

  /// 每条站点播放快照都过一次（队列重放 / 制卡宿主页除外，见 [_playheadIsUsers]）：按需建 tracker、采样没在
  /// 跑就续上，起不起表交给 [_studyClockGate]。暂停**不**停采样、不停表（2026-11-07：
  /// 暂停查词也是学习时间，挂机由空闲门截断）；播放态经 `onPlayingChanged` 喂门。
  void _syncWatchTracker() {
    final VideoBookRow? row = _row;
    if (row == null) return;
    VideoWatchTracker? tracker = _watchTracker;
    if (tracker == null) {
      final FushiDatabase db = _appModel.database;
      // 计时开始方式（与小说 / 本地视频页同一偏好）：赶在 tracker 第一次报播放态之前。
      if (!_studyStartModeApplied) {
        _studyStartModeApplied = true;
        _studyClockGate.applyStartMode(
          _appModel.prefsRepo.readerStudyClockStartMode,
        );
      }
      tracker = VideoWatchTracker(
        bookUid: widget.bookUid,
        // v92：观看时长 + 字幕字数走唯一时钟 StudyClock。与本地视频页同一构造（墙钟
        // + 阅读面同一空闲设置）——网页档只是换了播放宿主，统计语义不该因此分叉。
        clock: StudyClock(
          database: db,
          calendar: _activeStatCalendar,
          mediaKind: kActivityMediaVideo,
          mediaKey: widget.bookUid,
          title: row.title,
          // 起表时再由计时门从设置刷（[applyStudyClockRun]）。
          idleTimeout: _appModel.prefsRepo.readingIdleTimeout,
          // 与浏览器扩展视频同时播放时只一边入账时长（[VideoStudyAccrualArbiter]）。
          isActive: () => _studyAccrualClaim.timeAllowed,
          onWriteError: (Object e, StackTrace st) => ErrorLogService.instance
              .log('StudyClock.write(web-video)', e, st),
          handOffWrite: ExitFlushRegistry.instance.run,
        ),
        loadCoverage: () =>
            db.getMediaPlayCoverage(kMediaPlayCoverageVideo, widget.bookUid),
        saveCoverage: (String json) => db.setMediaPlayCoverage(
          kMediaPlayCoverageVideo,
          widget.bookUid,
          json,
        ),
        onPlayingChanged: _studyClockGate.setPlaying,
      )..attach(_controller);
      _watchTracker = tracker;
    }
    if (!tracker.isSampling) {
      tracker.start();
      _studyClockGate.sync();
    }
  }

  // ── 自动制卡队列（计划 P3）────────────────────────────────────────────────

  /// 观看时点「制卡」**只入队**：观看档可能是硬件 DRM 的 4K 窗口宿主（画面不可捕获、无本地
  /// 媒体源），录不了句子音频/截不了帧。之后在本页（可捕获的 1080p 内置档）按队列逐句重放
  /// 录音 + 截帧再落卡。行里冻结点击那一刻的 Anki 字段（词典释义等）与 cue 时间窗。
  /// 无锚点 cue（还没查过词 / 无字幕轨）时退回 mixin 的纯字段制卡，行为与改动前一致。
  ///
  /// YouTube 例外（gap-webvideo-4）：与原生播放器页网页档、手机遥控同一条分流
  /// （[mineWebVideoCueDirectOrQueue]），按视频 id + 字幕时间窗从真实视频流后台直裁，裁不出来
  /// 才退回队列。
  @override
  Future<MinePopupResult> onMineEntry(Map<String, String> fields) async {
    final _WebMiningInputs inputs = _miningInputsOf(fields);
    final WebVideoMineSnapshot? snapshot = inputs.snapshot;
    if (snapshot == null) {
      final MinePopupResult result = await super.onMineEntry(
        withVideoMiningSentence(fields, inputs.sentence),
      );
      if (result.ankiConnect) _miningDraft.clear();
      return result;
    }
    if (await _mineLocalCue(snapshot.withFields(fields))) {
      _miningDraft.clear();
      FushiToast.show(msg: t.web_video_mine_background);
      return const MinePopupResult.queued();
    }
    _miningDraft.clear();
    FushiToast.show(msg: t.web_video_mine_queued(count: _minePending));
    // 卡还没真落地：不把弹窗按钮画成 ✓（弹窗侧「未知结局不重画」契约，TODO-448）。
    return const MinePopupResult.told();
  }

  /// 覆盖最新那张卡：没有可裁的媒体，只覆盖字段，句子补上被查的那句。
  @override
  Future<MinePopupResult> onUpdateEntry(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async {
    final MinePopupResult result = await super.onUpdateEntry(
      note,
      withVideoMiningSentence(fields, _miningInputsOf(fields).sentence),
    );
    if (result.ankiConnect) _miningDraft.clear();
    return result;
  }

  /// 高级制卡用提交那一刻冻结的；一键「+」当场取。
  _WebMiningInputs _miningInputsOf(Map<String, String> fields) =>
      AdvancedMineFields.inputsOf<_WebMiningInputs>(fields) ??
      _captureMiningInputs();

  ({List<List<AudioCue>> sentences, int index})? _webSubtitleSentenceAnchor() {
    final AudioCue? anchor = _lastLookupCue ?? _controller.currentCue;
    if (anchor == null) return null;
    final List<AudioCue> cues = _controller.cueStreamOwning(anchor);
    if (cues.isEmpty) return null;
    final List<List<AudioCue>> sentences = groupSimultaneousCues(
      foldSignRuns(cues),
    );
    final int idx = sentences.indexWhere(
      (List<AudioCue> group) =>
          group.any((AudioCue c) => isSameShownCue(c, anchor)),
    );
    if (idx < 0) return null;
    return (sentences: sentences, index: idx);
  }

  Future<int> _setWebSentenceContext(int prevCount, int nextCount) async {
    final ({List<List<AudioCue>> sentences, int index})? located =
        _webSubtitleSentenceAnchor();
    if (located == null) {
      _miningDraft.setContext();
      return _miningDraft.length;
    }
    final ({List<List<AudioCue>> prev, List<List<AudioCue>> next}) around =
        cueContextNeighbors<List<AudioCue>>(
          cues: located.sentences,
          anchorIndex: located.index,
          prevCount: prevCount,
          nextCount: nextCount,
        );
    MiningDraftSentence toEntry(List<AudioCue> group) => MiningDraftSentence(
      sentence: joinSimultaneousCueText(group),
      audioRange: AudioPlaybackRange(
        audioFileIndex: 0,
        startMs: group.first.startMs,
        endMs: group.first.endMs,
      ),
    );
    _miningDraft.setContext(
      prev: <MiningDraftSentence>[
        for (final List<AudioCue> group in around.prev) toEntry(group),
      ],
      next: <MiningDraftSentence>[
        for (final List<AudioCue> group in around.next) toEntry(group),
      ],
    );
    return _miningDraft.length;
  }

  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) async {
    final ({List<List<AudioCue>> sentences, int index})? located =
        _webSubtitleSentenceAnchor();
    final bool hasNeighbours = located != null && located.sentences.length > 1;
    if (!_miningDraft.isLocked && !hasNeighbours) {
      return AdvancedMiningSections.none;
    }
    return AdvancedMiningSections(
      sentence: AdvancedMiningSentenceSection(
        draft: _miningDraft,
        fetchPreview: () async => buildSentenceContextPreview(
          draft: _miningDraft,
          current: _lastLookupSentence.trim(),
          currentOffset: null,
        ),
        setContext: _setWebSentenceContext,
        editSentence: (SentenceContextSlot slot, int index, String text) async {
          _miningDraft.editSentence(slot: slot, index: index, text: text);
        },
        removeSentence:
            (SentenceContextSlot slot, int index, bool removed) async {
              _miningDraft.setSentenceRemoved(
                slot: slot,
                index: index,
                removed: removed,
              );
            },
        setLocked: (bool locked) async {
          if (!locked) {
            _miningDraft.unlock();
            return;
          }
          final AudioCue? anchor = _lastLookupCue ?? _controller.currentCue;
          final String current = _lastLookupSentence.trim();
          if (current.isEmpty) return;
          _miningDraft.lock(
            MiningDraftSentence(
              sentence: current,
              audioRange: anchor == null
                  ? null
                  : AudioPlaybackRange(
                      audioFileIndex: 0,
                      startMs: anchor.startMs,
                      endMs: anchor.endMs,
                    ),
            ),
          );
        },
      ),
    );
  }

  _WebMiningInputs _captureMiningInputs() {
    final AudioCue? cue = _lastLookupCue ?? _controller.currentCue;
    final VideoBookRow? row = _row;
    final String base = _lastLookupSentence.trim();
    final String sentence = _miningDraft.isLocked
        ? _miningDraft.composeText('')
        : (base.isEmpty ? '' : _miningDraft.composeText(base));
    return (
      sentence: sentence,
      snapshot: cue == null || row == null
          ? null
          : _localMineSnapshot(cue, row),
    );
  }

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(
        isCurrent,
        capture: (_) => _captureMiningInputs(),
      );

  /// 本页一句制卡（弹窗 / 顶层查词窗口）的分流：YouTube 在后台直裁（返回 true，结局由 toast
  /// 报），其它站点入队（返回 false 时已入队）。
  Future<bool> _mineLocalCue(WebVideoMineSnapshot snapshot) async {
    final String? youtubeId = snapshot.youtubeVideoId;
    if (youtubeId == null) {
      await _enqueueMine(snapshot);
      return false;
    }
    unawaited(
      _mineYoutubeCueInBackground(
        snapshot,
        youtubeId,
        () => _enqueueMine(snapshot),
      ),
    );
    return true;
  }

  /// 本页弹窗制一句卡的快照：句子是查词那一刻被点的那句（[resolveVideoMiningText]），时间窗
  /// 与主 / 副字幕原文按锚点 cue 取，都换到播放器轴。
  /// 弹窗字段随后才到（[WebVideoMineSnapshot.withFields]）。
  WebVideoMineSnapshot _localMineSnapshot(AudioCue cue, VideoBookRow row) {
    final int delayMs = _controller.delayMsForCue(cue);
    final ({String sentence, String? cueSentence}) text =
        resolveVideoMiningText(
          lookupSentence: _lastLookupSentence,
          origin: VideoLookupTextOrigin.subtitle,
          cue: cue,
          cueStream: _controller.cueStreamOwning(cue),
          draft: _miningDraft,
        );
    final AudioPlaybackRange? merged = _miningDraft.composeAudioRange(
      AudioPlaybackRange(
        audioFileIndex: 0,
        startMs: cue.startMs,
        endMs: cue.endMs,
      ),
    );
    return _mineSnapshot(
      row: row,
      fields: const <String, String>{},
      sentence: text.sentence,
      cueSentence: text.cueSentence,
      startMs: merged?.startMs ?? cue.startMs,
      endMs: merged?.endMs ?? cue.endMs,
      delayMs: delayMs,
      cueStream: _controller.cueStreamOwning(cue),
    );
  }

  /// 主 / 副字幕现在选着的那条轨是不是语音识别生成的：生成字幕固定占一个轨 key，其余本机
  /// 字幕（手机下载的）是人写的，站点轨也不是本机识别的。
  Future<bool> _speechSubtitleTrack({required bool secondary}) =>
      Future<bool>.value(
        (secondary ? _trackSel.secondaryKey : _trackSel.activeKey) ==
            webVideoGeneratedTrackKey(_trackSel.videoKey),
      );

  /// 点下这一刻冻结字段、时间窗、所在视频与地址：YouTube 直裁失败退回入队时已过了几秒，用户
  /// 可能换了集。[startMs] / [endMs] 是未留白的字幕时间，[delayMs] 是所属流的调轴。
  WebVideoMineSnapshot _mineSnapshot({
    required VideoBookRow row,
    required Map<String, String> fields,
    required String sentence,
    required String? cueSentence,
    required int startMs,
    required int endMs,
    required int delayMs,
    required List<AudioCue> cueStream,
  }) {
    final ({int clipStartMs, int clipEndMs}) window = _paddedMiningWindow(
      startMs,
      endMs,
      delayMs: delayMs,
    );
    final int sentenceStartMs = miningClipTimeMs(startMs, delayMs);
    final int sentenceEndMs = miningClipTimeMs(endMs, delayMs);
    final String href = _state?.href.isNotEmpty == true
        ? _state!.href
        : rootRegistry.localPathOrEmpty(row.videoPath);
    return WebVideoMineSnapshot(
      bookUid: widget.bookUid,
      videoKey: _trackSel.videoKey,
      href: href,
      documentTitle: _barTitle(row),
      fields: fields,
      sentence: sentence,
      cueSentence: cueSentence,
      // 主 / 副字幕原文（拍板台 design-di6Ket2Np7-web-queue）：未留白的窗，与本机制卡同一实现。
      subtitleTracks: _controller.subtitleTrackTextsInWindow(
        windowStartMs: sentenceStartMs,
        windowEndMs: sentenceEndMs,
      ),
      speechSubtitle: _speechSubtitleTrack(
        secondary: identical(cueStream, _controller.secondaryCues),
      ),
      sentenceStartMs: sentenceStartMs,
      sentenceEndMs: sentenceEndMs,
      clipStartMs: window.clipStartMs,
      clipEndMs: window.clipEndMs,
      pageClip:
          _session?.pageMediaClip(
            href,
            startMs: window.clipStartMs,
            endMs: window.clipEndMs,
          ) ??
          Future<PageMediaClip?>.value(),
    );
  }

  Future<void> _enqueueMine(WebVideoMineSnapshot snapshot) async {
    await snapshot.enqueueTo(_mineQueue);
    await _refreshMinePending();
  }

  /// YouTube 后台直裁的结局只剩 toast 能告诉用户（弹窗早已收下）；拿不到媒体退回队列，与取
  /// 媒体无关的失败（Anki 未配置 / 落卡失败等）当场报失败。
  Future<void> _mineYoutubeCueInBackground(
    WebVideoMineSnapshot snapshot,
    String youtubeId,
    Future<void> Function() enqueue,
  ) async {
    final RemoteMineResult? res;
    try {
      res = await mineWebVideoCueDirectOrQueue(
        mineDirect: () async => _appModel.syncHost
            .createRemoteMiningService()
            .mineImmersion(await snapshot.directPayload(youtubeId)),
        enqueue: enqueue,
        onFallback: (String reason) => ErrorLogService.instance.log(
          'web_video.mine',
          'YouTube direct mine failed, queued for replay: $reason',
        ),
      );
    } catch (e, st) {
      // 连退回入队都失败（库写不进去）。
      ErrorLogService.instance.log('web_video.mine', e, st);
      if (mounted) {
        FushiToast.showMine(
          msg: t.card_export_failed,
          status: MineToastStatus.failed,
          term: snapshot.fields['expression'],
          reading: snapshot.fields['reading'],
        );
      }
      return;
    }
    if (!mounted) return;
    if (res == null) {
      FushiToast.show(msg: t.web_video_mine_queued(count: _minePending));
    } else if (res.result == 'duplicate') {
      FushiToast.showMine(
        msg: t.card_duplicate,
        status: MineToastStatus.duplicate,
        term: snapshot.fields['expression'],
        reading: snapshot.fields['reading'],
      );
    } else if (res.result == 'success') {
      FushiToast.showMine(
        msg: t.card_exported(deck: res.deckName ?? ''),
        status: MineToastStatus.added,
        term: snapshot.fields['expression'],
        reading: snapshot.fields['reading'],
      );
      // 与队列落卡同一笔统计（[_mineQueuedRow]）：改走直裁不该让 YouTube 的卡不再计数。
      unawaited(recordMined());
    } else {
      FushiToast.showMine(
        msg: t.card_export_failed_detail(
          reason: res.message ?? res.detail ?? res.result,
        ),
        status: MineToastStatus.failed,
        term: snapshot.fields['expression'],
        reading: snapshot.fields['reading'],
      );
    }
  }

  /// 重读待办 / 失败张数刷新角标，返回待办张数（null = 页已卸载）。不带自动开跑的副作用：
  /// 「制卡队列」列表改了队列时只刷角标。
  Future<int?> _refreshMineCounts() async {
    final int n = await _mineQueue.pendingCount(widget.bookUid);
    final int open = await _mineQueue.openCount(widget.bookUid);
    if (!mounted) return null;
    setState(() {
      _minePending = n;
      _mineFailed = open - n;
    });
    return n;
  }

  Future<void> _refreshMinePending() async {
    final int? n = await _refreshMineCounts();
    if (n == null) return;
    if (n == 0 &&
        widget.idleAutoMining &&
        !_autoRunTriggered &&
        !_mineRunning) {
      // 空闲自动制卡页打开时队列已被别处跑空：没东西可做，直接收尾（同 [_runMineQueue]
      // 读到空队列），不留一页无人值守的网页视频。
      _autoRunTriggered = true;
      _finishMining(auto: true, status: null);
      return;
    }
    _maybeAutoRunMineQueue();
  }

  void _maybeAutoRunMineQueue() {
    if (!widget.autoRunMineQueue || _autoRunTriggered || _mineRunning) return;
    if (_minePending == 0 || !(_state?.hasVideo ?? false)) return;
    _autoRunTriggered = true;
    unawaited(_runMineQueue(auto: widget.idleAutoMining));
  }

  // ── 空闲自动制卡（web_mine_idle.dart）──────────────────────────────────

  void _startIdleScheduler() {
    final WebMineIdleScheduler scheduler = WebMineIdleScheduler(
      canStart: _canStartIdleMining,
      onIdle: _onIdleForMining,
      onUserActive: _onUserActiveDuringMining,
    );
    _idleScheduler = scheduler;
    scheduler.start();
    // 空闲交接打开的本页：这一轮从打开起就算自动制卡，交接途中来了输入也要让位。
    if (widget.idleAutoMining) scheduler.adoptRun();
  }

  /// 用户已暂停（本页没在播）、队列非空、画面就绪；交接页自己的那一轮由
  /// [_maybeAutoRunMineQueue] 起，不归这里。
  bool _canStartIdleMining() =>
      mounted &&
      widget.returnHostingAfterMining == null &&
      !widget.closeAfterMining &&
      !_mineRunning &&
      !WebMineIdleScheduler.silentCaptureUnavailable &&
      !_autoGaveUp &&
      !WebMineIdleGiveUps.instance.isBookGivenUp(widget.bookUid) &&
      _minePending > 0 &&
      _row != null &&
      (_state?.hasVideo ?? false) &&
      !(_state?.isPlaying ?? false);

  void _onIdleForMining() => unawaited(_runMineQueue(auto: true));

  /// 用户回来了：在跑就录完当前这句即停；交接页还没开跑就直接换回原档。
  void _onUserActiveDuringMining() {
    if (_mineRunning) {
      if (_mineAuto) _mineStopRequested = true;
      return;
    }
    _autoYieldRequested = true;
    if (widget.idleAutoMining && !_autoRunTriggered) {
      _autoRunTriggered = true;
      _finishMining(auto: true, status: null);
    }
  }

  /// 一轮重放结束（手动 / 自动都走这里）：交接页换回原档并带回重放前的状态（胶囊会随页消失，
  /// 改发 Toast）；原页留结果胶囊。[status] null = 没东西可做（队列已空），不打扰用户。
  void _finishMining({required bool auto, required WebMineAutoStatus? status}) {
    if (auto) _idleScheduler?.runFinished();
    if (widget.closeAfterMining) {
      _closeAfterMining(auto: auto, status: status);
      return;
    }
    final WebVideoHosting? back = widget.returnHostingAfterMining;
    if (back == null) {
      if (mounted && status != null) setState(() => _autoStatus = status);
      return;
    }
    // 空闲自动制卡时用户不在场：换回原档后的整页重载会让站点自动播放，一律停在暂停。
    final WebMineReturnState? origin = _replayOrigin ?? widget.mineReturnState;
    switch (status) {
      case final WebMineAutoFinished finished:
        FushiToast.show(msg: webMineFinishedText(finished, forToast: true));
      case WebMineAutoUnavailable():
        FushiToast.show(msg: t.web_video_mine_auto_unavailable);
      case WebMineAutoRunning() || null:
        break;
    }
    unawaited(
      _returnToPlayer(
        hosting: back,
        mineReturnState: auto ? origin?.paused() : origin,
      ),
    );
  }

  /// 后台空闲自动制卡打开的页：跑出结果才发 Toast（用户可能不在场，回来时看得到），
  /// 然后关页交还给 [WebMineBackgroundRunner]。只关一次。
  void _closeAfterMining({
    required bool auto,
    required WebMineAutoStatus? status,
  }) {
    if (_closedAfterMining) return;
    _closedAfterMining = true;
    // 出错中止即使一行没处理（准备步骤抛出）也要说：用户回来时总得知道这一轮没成。
    if (status case final WebMineAutoFinished finished
        when finished.ok + finished.failed > 0 || finished.errored) {
      FushiToast.show(msg: webMineFinishedText(finished, forToast: true));
    }
    if (!mounted) return;
    // 关的是本页这条路由，不是导航栈顶：用户不在场时栈顶可能另有东西（maybePop 会弹错，
    // 本页留着、后台调度一直以为在跑）。
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null) return;
    final NavigatorState navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  /// 当前播放状态的快照（站点还没报状态时 null）。
  WebMineReturnState? _currentReturnState() {
    final WebVideoPlaybackState? state = _state;
    return state == null ? null : WebMineReturnState.of(state);
  }

  /// 站点字幕轨：空串 = 关掉（glue 选 none 轨）。
  Future<void> _selectSiteTextTrack(String id) =>
      _js('window.__fushiWebVideo.selectNetflixTrack(${jsonEncode(id)})');

  Future<void> _selectSiteAudioTrack(String id) =>
      _js('window.__fushiWebVideo.selectNetflixAudioTrack(${jsonEncode(id)})');

  /// 每句重放前把站点调成「录音用」的样子：字幕轨关掉（截帧不带字幕——CSS 藏字幕层之外再兜
  /// 一道，站点换了字幕层类名也不漏），音轨对齐用户重放前在听的那条（整页导航 / 交接后站点会
  /// 按账号默认重选）。
  Future<void> _prepareSiteForReplay() async {
    final int generation = _surfaceGeneration;
    final String videoKey = _trackSel.videoKey;
    await _setNativeSubtitlesHidden(true);
    if (_state?.siteTrackCurrent.isNotEmpty == true) {
      await _selectSiteTextTrack('');
    }
    await _siteGate.alignAudio(
      videoKey: videoKey,
      audio: _replayOrigin?.siteAudioTrack ?? '',
      select: _selectSiteAudioTrack,
      stopped: () =>
          !mounted || _mineStopRequested || _surfaceGeneration != generation,
    );
  }

  /// 原页一轮结束：把重放前的集 / 轨 / 位置原样还回去（[_applyPendingRestore] 逐拍对齐）。
  void _beginRestore(WebMineReturnState? want) {
    if (want == null) return;
    _pendingRestore = WebMineRestoreTracker(want, now: DateTime.now());
    final WebVideoPlaybackState? state = _state;
    if (state != null) _applyPendingRestore(state);
  }

  /// 每拍站点状态到来时对齐一次；每项动作最多首发 + 一次补发（[WebMineRestoreTracker]）。
  void _applyPendingRestore(WebVideoPlaybackState state) {
    final WebMineRestoreTracker? tracker = _pendingRestore;
    if (tracker == null || _mineRunning) return;
    final WebMineRestorePlan? plan = tracker.step(state, DateTime.now());
    if (plan == null) {
      _pendingRestore = null;
      return;
    }
    final String? href = plan.navigateHref;
    if (href != null) {
      unawaited(_session?.loadUrl(href) ?? Future<void>.value());
      return;
    }
    final String? text = plan.selectTextTrack;
    if (text != null) unawaited(_selectSiteTextTrack(text));
    final String? audio = plan.selectAudioTrack;
    if (audio != null) unawaited(_selectSiteAudioTrack(audio));
    final int? seek = plan.seekMs;
    if (seek != null) unawaited(_seekMs(seek));
    // 恢复是机器动作，不走计数的 [_play] / [_pause]。
    switch (plan.setPlaying) {
      case true:
        unawaited(_js('window.__fushiWebVideo.play()'));
      case false:
        unawaited(_js('window.__fushiWebVideo.pause()'));
      case null:
        break;
    }
  }

  /// 制卡交接页：WebView 控制器一建好（浏览器进程已在、站点还没播起来）就开静音采集，
  /// 之后 Chromium 新建的音频会话一出现就被压低（站点自动播放不外放）。
  Future<void> _preStartSilentAudio() async {
    final LoopbackGalAudioSource silent = LoopbackGalAudioSource(
      userDataFolder: WebVideoFushiPage.capturableUserDataFolder(),
      silent: true,
    );
    final int surfaceGen = _surfaceGeneration;
    final PcmFormat? format = await silent.start();
    // 起的途中表面死了：这份采集绑的是死前的浏览器进程，[_onSurfaceGone] 已作废本次
    // 预起，新 WebView 建好时会重起一份。
    if (!mounted || surfaceGen != _surfaceGeneration) {
      await silent.stop();
      return;
    }
    if (format == null) {
      ErrorLogService.instance.log(
        'web_video.mineQueue',
        'silent pre-start failed: ${silent.lastStartError}',
      );
      _noteSilentStartFailure(silent.lastStartError);
      // 手动交接照跑（开跑时退回整机混音）；只有空闲自动这一轮整轮放弃、换回原档。
      if (widget.idleAutoMining && !_autoRunTriggered && !_mineRunning) {
        _autoRunTriggered = true;
        _finishMining(auto: true, status: const WebMineAutoUnavailable());
      }
      return;
    }
    _preStartedAudio = (source: silent, format: format);
  }

  /// 静音采集起不来：系统不支持 → 进程级不再自动制卡；其余（找不到进程 / 忙）只让本页放弃。
  void _noteSilentStartFailure(String? code) {
    if (code == 'unsupported') {
      WebMineIdleScheduler.silentCaptureUnavailable = true;
    } else {
      _autoGaveUp = true;
    }
  }

  /// 重放的音频来源。优先静音进程树（只录内置档 WebView2、不出扬声器）；起不来时
  /// 手动跑退回整机混音（会外放、混进别的声音，与改动前同一行为），自动跑回 null（放弃，
  /// 绝不在用户不在场时外放）。非 Windows 一律 null（只截帧）。
  Future<({LoopbackGalAudioSource source, PcmFormat? format})?>
  _startReplayAudio({required bool auto}) async {
    await _preStartFuture;
    final ({LoopbackGalAudioSource source, PcmFormat format})? pre =
        _preStartedAudio;
    if (pre != null) {
      _preStartedAudio = null;
      return (source: pre.source, format: pre.format);
    }
    final LoopbackGalAudioSource silent = LoopbackGalAudioSource(
      userDataFolder: WebVideoFushiPage.capturableUserDataFolder(),
      silent: true,
    );
    final PcmFormat? silentFormat = Platform.isWindows
        ? await silent.start()
        : null;
    if (silentFormat != null) return (source: silent, format: silentFormat);
    if (Platform.isWindows) {
      ErrorLogService.instance.log(
        'web_video.mineQueue',
        'silent capture unavailable: ${silent.lastStartError}',
      );
    }
    _silentStartError = silent.lastStartError;
    if (auto) return null;
    final LoopbackGalAudioSource mix = LoopbackGalAudioSource();
    return (source: mix, format: await mix.start());
  }

  /// 队列行属于别的视频（换集后入队的）：先导航过去等画面就绪。没等完就被叫停（用户回来
  /// 让位 / 手动停止 / 页面卸载）回 [WebMineNavigateOutcome.interrupted]，与等满期限的
  /// 超时分开——前者不是这一行的错，行要留在待办（BUG-4832）。
  Future<WebMineNavigateOutcome> _navigateForMining(WebMineQueueRow row) async {
    final WebVideoSession? session = _session;
    if (session == null || session.controller == null) {
      return WebMineNavigateOutcome.timedOut;
    }
    final int surfaceGen = session.surfaceGeneration;
    await session.loadUrl(row.href);
    if (!mounted ||
        _mineStopRequested ||
        session.surfaceGeneration != surfaceGen) {
      return WebMineNavigateOutcome.interrupted;
    }
    final WebMineNavigateOutcome outcome = await _siteGate.waitForVideo(
      row.videoKey,
    );
    if (outcome != WebMineNavigateOutcome.ready) return outcome;
    // 画面就绪可能早于 onLoadStop；开录前再挂一次（页面侧按 style id 幂等）。
    await _setPlayerChromeHidden(true);
    if (!mounted ||
        _mineStopRequested ||
        session.surfaceGeneration != surfaceGen) {
      return WebMineNavigateOutcome.interrupted;
    }
    return WebMineNavigateOutcome.ready;
  }

  /// 逐句重放落卡。[auto] = 空闲自动制卡：只用静音录音（起不来就整轮放弃）、用户一有
  /// 输入就录完当前这句即停、结果留在状态胶囊里。
  Future<void> _runMineQueue({bool auto = false}) async {
    if (_mineRunning || _row == null) {
      if (auto) _idleScheduler?.runFinished();
      return;
    }
    // 交接页的输入可能早于这一轮（adoptRun 已记下），只有原页的新一轮才清零。
    if (auto && !widget.idleAutoMining) {
      _autoYieldRequested = false;
    }
    final WebMineIdleGiveUps giveUps = WebMineIdleGiveUps.instance;
    final List<WebMineQueueRow> queued = await _mineQueue.pending(
      widget.bookUid,
    );
    if (!mounted) return;
    // 自动跑不再去本次空闲里已经到不了的视频（BUG-4832）；用户自己点的照跑。
    final List<WebMineQueueRow> rows = auto
        ? giveUps.startable(widget.bookUid, queued)
        : queued;
    if (rows.isEmpty) {
      if (!auto) FushiToast.show(msg: t.web_video_mine_queue_empty);
      if (auto) giveUps.settleAfterRound(widget.bookUid, queued);
      _finishMining(auto: auto, status: null);
      return;
    }
    // 先起音频再接管页面：静音模式在握手返回前就把会话压低了，之后的 seek / 播放不出声。
    final ({LoopbackGalAudioSource source, PcmFormat? format})? audio =
        await _startReplayAudio(auto: auto);
    if (!mounted) {
      await audio?.source.stop();
      return;
    }
    if (audio == null) {
      _noteSilentStartFailure(_silentStartError);
      _finishMining(auto: true, status: const WebMineAutoUnavailable());
      return;
    }
    final LoopbackGalAudioSource loopback = audio.source;
    final PcmFormat? format = audio.format;
    final WebMineQueueTally tally = WebMineQueueTally();
    WebMineQueueRowsEnd? rowsEnd;
    bool sawError = false;
    void onMineError(Object error, StackTrace stack) {
      sawError = true;
      ErrorLogService.instance.log('web_video.mineQueue', error, stack);
    }

    // 表面的代（BUG-4983）：本轮只认开跑时这一个 WebView。死了（重建出来的是另一个页面）或
    // 已报废（重建预算用尽、控制器一直是 null），在途那一行留待办、本轮结束。
    final int surfaceGen = _surfaceGeneration;
    bool surfaceLost() =>
        _session?.controller == null || _surfaceGeneration != surfaceGen;
    final WebMineReturnState? origin =
        widget.mineReturnState ?? _currentReturnState();
    // 空闲自动制卡：用户不在场，收尾恢复一律停在暂停（表面重建 / 整页重载后站点会自动播放）。
    _replayOrigin = auto ? origin?.paused() : origin;
    _pendingRestore = null;
    _holdRebuiltSurfacePaused = false;
    // 采集起好之后的每一步都在 [runWebMineQueueRound] 里：哪一步抛出，后面的还原步骤
    // （停采集 = 还原会话音量、复位运行态）与整轮收尾 [_finishMining] 都照常执行（BUG-4829）。
    await runWebMineQueueRound(
      onError: onMineError,
      body: () async {
        setState(() {
          _mineRunning = true;
          _mineAuto = auto;
          _mineStopRequested = auto && _autoYieldRequested;
          _mineProgress = (done: 0, total: rows.length);
          _autoStatus = WebMineAutoRunning(
            done: 0,
            total: rows.length,
            auto: auto,
          );
        });
        unawaited(_watchTracker?.stop());
        // 采样已同步停下：计时门再落定一次，时钟读口给 null → 回报 running=false，
        // 跨面仲裁里的登记随之让出，重放期间浏览器扩展视频照常入账。
        _studyClockGate.sync();
        if (_popup.hasVisiblePopup) _popNestedPopupAt(0);
        // 封面不带站点控制栏（Dart 驱动的 seek/pause 会让控件浮出来）；字幕轨关掉、音轨对齐。
        await _setPlayerChromeHidden(true);
        final String tempDir = (await AppPaths.sessionTempDirectory()).path;
        final PreferencesRepository prefs = _appModel.prefsRepo;
        final MiningMediaCompression compression =
            MiningMediaCompression.resolve(
              imageTier: prefs.miningImageQuality,
              audioTier: prefs.miningAudioQuality,
              audioFormat: prefs.miningAudioFormat,
              format: prefs.videoMiningAnimatedFormat,
            );
        // 图片模式按目标模板生效（模板不原样渲染图片字段时片段改动图），录之前定下：
        // 动图 / 片段模式要在重放期间连续采帧，静图模式只截中点一张。
        final VideoMiningImageMode imageMode =
            await resolveTargetMiningImageMode(
              prefs.videoMiningImageMode,
              repo: ref.read(ankiRepositoryProvider),
            );
        final WebMineReplayRunner runner = WebMineReplayRunner(
          host: _WebMineHost(this),
          captureFrames: !imageMode.isStill,
          audioSource: format == null ? null : loopback,
          encodeAudio: (GalAudioSlice slice) => pcmSliceToAacBytes(
            pcm: slice.pcm,
            format: slice.format,
            tempDir: tempDir,
            outputExtension: compression.audioFormat.extension,
            audioChannels: compression.audioChannels,
            audioBitrate: compression.audioBitrate,
          ),
        );
        // 行的先后、失败 / 留待办的判定都在 [runWebMineQueueRows]。
        rowsEnd = await runWebMineQueueRows(
          rows: groupWebMineRowsByVideo(
            rows,
            currentVideoKey: _trackSel.videoKey,
          ),
          tally: tally,
          currentVideoKey: () => _trackSel.videoKey,
          shouldStop: () => !mounted || _mineStopRequested,
          navigate: _navigateForMining,
          mineRow: (WebMineQueueRow row) async {
            await _prepareSiteForReplay();
            if (surfaceLost() || _mineStopRequested) {
              throw StateError('web_mine_interrupted');
            }
            // 这张卡自己的选择（「高级制卡」/ 制卡按钮方案：不要音频、不要图片、图片方式）
            // 随字段冻结在行里，重放时与直裁走同一个解析口。
            final VideoMiningMediaChoice media = await _rowMediaChoice(
              row,
              imageMode,
            );
            final WebMineReplayCapture cap = await _siteGate.capture(
              videoKey: row.videoKey,
              audio: _replayOrigin?.siteAudioTrack ?? '',
              run: () => runner.capture(
                cueStartMs: row.cueStartMs,
                cueEndMs: row.cueEndMs,
                captureFrames: !media.omitCover && !media.imageMode.isStill,
              ),
            );
            // 录的途中表面死了：抓到的是死页面（停住的画面、空音频）或重建后别处的东西，
            // 不能落成卡。抛出 → 这一行留待办（[runWebMineQueueRows] 的 surfaceLost）。
            if (surfaceLost()) throw StateError('web_video_surface_lost');
            _debugCaptures?.add(cap);
            final String? error = await _mineQueuedRow(
              row,
              cap,
              compression,
              tempDir,
              media,
            );
            return error == null;
          },
          markFailed: (WebMineQueueRow row, String error) =>
              _mineQueue.markFailed(row.id, error),
          onError: onMineError,
          surfaceLost: surfaceLost,
          onUnreachable: (String videoKey) =>
              giveUps.giveUpVideo(widget.bookUid, videoKey),
          onProgress: () {
            if (!mounted) return;
            setState(() {
              _mineProgress = (done: tally.done, total: rows.length);
              _autoStatus = WebMineAutoRunning(
                done: tally.done,
                total: rows.length,
                auto: auto,
              );
            });
          },
        );
      },
      cleanup: <Future<void> Function()>[
        // 一句播到一半抛出、或表面死后重建出的新页面在自动播放：先停下，否则下一步还原会话
        // 音量后会外放。
        () async {
          if (sawError || surfaceLost()) await _pause();
        },
        // 先停采集（native 随即把压低的会话音量还原），再还原站点外观与播放状态。
        loopback.stop,
        () => _setPlayerChromeHidden(false),
        () => _setNativeSubtitlesHidden(_hideNativeSubtitles),
        () async {
          if (!mounted) return;
          setState(() {
            _mineRunning = false;
            _mineAuto = false;
            _mineProgress = null;
          });
          _holdRebuiltSurfacePaused = false;
          // 原页：集 / 字幕轨 / 音轨 / 位置原样还回去；交接页把它带回原档（[_finishMining]）。
          if (widget.returnHostingAfterMining == null &&
              !widget.closeAfterMining) {
            _beginRestore(_replayOrigin);
          }
          unawaited(_refreshMinePending());
        },
        // 自动跑：出了错（准备步骤抛出 / 某一行抛出 / 重放表面进程死亡），或剩下的待办全在
        // 到不了的视频上——这本书本次空闲不再开跑。用户还没回来，空闲调度几秒后就会原样再撞
        // 一次（进程死亡多半是内存压力，立刻再跑只会再死）；窗口宿主档每撞一次还是一趟整页
        // 交接，所以记在进程级的 [WebMineIdleGiveUps] 而不是本页。
        () async {
          if (!auto) return;
          if (webMineRoundEndedOnError(rowsEnd)) {
            giveUps.giveUpBook(widget.bookUid);
          } else if (giveUps.unreachableVideos(widget.bookUid).isNotEmpty) {
            giveUps.settleAfterRound(
              widget.bookUid,
              await _mineQueue.pending(widget.bookUid),
            );
          }
        },
      ],
    );
    _finishMining(
      auto: auto,
      status: WebMineAutoFinished(
        ok: tally.ok,
        failed: tally.failed,
        remaining: queued.length - tally.done,
        auto: auto,
        errored: webMineRoundEndedOnError(rowsEnd),
      ),
    );
  }

  /// 这一行实际用的媒体选择：设置（[preferred]，已按目标模板生效）叠上行里冻结的覆盖项。
  Future<VideoMiningMediaChoice> _rowMediaChoice(
    WebMineQueueRow row,
    VideoMiningImageMode preferred,
  ) async {
    final Map<String, String> fields = decodeWebMineFields(row.fieldsJson);
    final VideoMiningMediaChoice choice = resolveVideoMiningMediaChoice(
      preferred: preferred,
      overrides: MiningRequestOverrides.readFrom(fields),
    );
    final VideoMiningImageMode mode = choice.imageMode == preferred
        ? preferred
        : await resolveTargetMiningImageMode(
            choice.imageMode,
            repo: ref.read(ankiRepositoryProvider),
          );
    // 片段 = 画面 + 句子声音；不要音频时出动图（与引擎同一降级）。
    final VideoMiningImageMode effective = choice.omitAudio && mode.isVideoClip
        ? VideoMiningImageMode.gif
        : mode;
    // 没有字段要图片就不必连续采帧。
    final OmittedMiningMedia omitted = await resolveOmittedMiningMedia(
      repo: ref.read(ankiRepositoryProvider),
      fields: fields,
      omitCover: choice.omitCover,
      omitAudio: choice.omitAudio,
    );
    return (
      imageMode: effective,
      omitAudio: omitted.audio(inClip: effective.isVideoClip),
      omitCover: omitted.cover,
      coverMosaic: choice.coverMosaic,
    );
  }

  /// 抓到的媒体 + 行里冻结的字段 → 沉浸制卡引擎。返回 null = 成功；否则失败原因
  /// （已写进队列行 error 列）。
  Future<String?> _mineQueuedRow(
    WebMineQueueRow row,
    WebMineReplayCapture cap,
    MiningMediaCompression compression,
    String tempDir,
    VideoMiningMediaChoice choice,
  ) async {
    final String? title = _row?.title;
    final _WebMineCardMedia media = await _resolveCardMedia(
      cap,
      compression,
      tempDir,
      choice.imageMode,
    );
    final ImmersionMiningResult res;
    try {
      res = await ImmersionMiningEngine().mine(
        ImmersionMiningRequest(
          fields: decodeWebMineFields(row.fieldsJson),
          clipStartMs: row.cueStartMs,
          clipEndMs: row.cueEndMs,
          sentence: row.sentence,
          cueSentence: row.cueSentence,
          // 入队时冻结的主 / 副字幕原文（v187 列），不按重放这一刻的字幕轨重取。
          subtitleTracks: row.subtitleTracks,
          speechSubtitle: Future<bool>.value(row.speechSubtitle),
          providedClipWindow: cap.clipWindow,
          documentTitle: title,
          sourceUrl: row.href,
          source: AnkiMiningSource.video,
          bookTitleTag: _appModel.prefsRepo.autoAddBookNameToTags
              ? BaseAnkiRepository.sanitizeTitleTag(title)
              : null,
          imageMode: media.imageMode,
          providedCoverBytes: media.cover,
          providedCoverName: media.coverName,
          providedAudioBytes: media.audio,
          providedAudioName:
              'web_video_audio.${compression.audioFormat.extension}',
          // 录不到音（无 loopback / 站点静音）也出截图卡：用户排队等的是这张卡，
          // 缺音频只记一条诊断日志（行落卡后直接出表，见 [WebMineQueueStore.markDone]），
          // 不整行报废。
          requireAudio: false,
          omitAudio: choice.omitAudio,
          omitCover: choice.omitCover,
          coverMosaic: choice.coverMosaic,
          stillFormat: _appModel.prefsRepo.videoMiningStillFormat,
        ),
        compression: compression,
        tempDir: tempDir,
        repo: ref.read(ankiRepositoryProvider),
      );
    } on Exception catch (e, st) {
      ErrorLogService.instance.log('web_video.mineQueue', e, st);
      await _mineQueue.markFailed(row.id, '$e');
      return '$e';
    }
    if (res.aborted) {
      final String reason = res.abortReason ?? 'aborted';
      await _mineQueue.markFailed(row.id, reason);
      return reason;
    }
    final Object? answered = res.outcome;
    if (answered is! MineOutcome) {
      await _mineQueue.markFailed(row.id, 'no_outcome');
      return 'no_outcome';
    }
    // 复习的后台制卡只排在内存里：等它写完再决定这一行出不出队（[MineOutcome.settled]）。
    final MineOutcome outcome = await answered.settled();
    // 重复卡记固定标记：列表据此显示「Anki 里已有」，「全部重试」据此跳过它，
    // 否则批量重试会一遍遍重跑同一张、再撞一次重复。
    if (outcome.result == MineResult.duplicate) {
      await _mineQueue.markFailed(row.id, WebMineQueueStore.duplicateError);
      return WebMineQueueStore.duplicateError;
    }
    final described = describeMineOutcome(outcome);
    if (!described.success) {
      await _mineQueue.markFailed(row.id, described.message);
      return described.message;
    }
    if (described.record) unawaited(recordMined());
    final List<String> warnings = <String>[...cap.warnings, ...media.warnings];
    await _mineQueue.markDone(
      row.id,
      note: outcome.note,
      warning: warnings.isEmpty ? null : warnings.join(','),
    );
    return null;
  }

  /// 重放抓到的媒体 → 卡上的图片 / 音频。动图 / 片段模式把帧序列与句子音频合成中间
  /// 片段，再走与浏览器扩展录制片段同一条 [transcodeClipToCapture] 出音画同步片段或
  /// 动图；任何一步失败都退回中点那张封面（记 warning，不让整张卡失败）。
  Future<_WebMineCardMedia> _resolveCardMedia(
    WebMineReplayCapture cap,
    MiningMediaCompression compression,
    String tempDir,
    VideoMiningImageMode imageMode,
  ) async {
    final _WebMineCardMedia still = (
      imageMode: VideoMiningImageMode.currentFrame,
      cover: cap.cover,
      coverName: 'web_video_cover.png',
      audio: cap.audio,
      warnings: const <String>[],
    );
    if (imageMode.isStill || cap.frames.length < 2) return still;
    // 片段 = 画面 + 句子声音一个文件；没录到音就没有片段可言，改出动图（与引擎
    // 「不要音频 + 视频片段」同一降级目标）。
    final VideoMiningImageMode mode = imageMode.isVideoClip && cap.audio == null
        ? VideoMiningImageMode.gif
        : imageMode;
    final Uint8List? clip = await composeWebMineClip(
      capture: cap,
      audioExtension: compression.audioFormat.extension,
      tempDir: tempDir,
    );
    if (clip == null) {
      return (
        imageMode: still.imageMode,
        cover: still.cover,
        coverName: still.coverName,
        audio: still.audio,
        warnings: const <String>['clip_compose_failed'],
      );
    }
    final ImmersionCaptureResult res = await transcodeClipToCapture(
      clip,
      durationMs: cap.clipDurationMs,
      compression: compression,
      tempDir: tempDir,
      imageMode: mode,
      format: _appModel.prefsRepo.videoMiningAnimatedFormat,
      stillFormat: _appModel.prefsRepo.videoMiningStillFormat,
      clipFormat: _appModel.prefsRepo.videoMiningClipFormat,
    );
    final Uint8List? cover = res.gifBytes;
    if (!res.ok || cover == null) {
      ErrorLogService.instance.log(
        'web_video.mineClip',
        'transcode failed: ${res.error}',
      );
      return (
        imageMode: still.imageMode,
        cover: still.cover,
        coverName: still.coverName,
        audio: still.audio,
        warnings: const <String>['clip_transcode_failed'],
      );
    }
    if (res.coverIsVideo) {
      // 片段自带句子音频：引擎把同一个文件既当封面又当音频。
      return (
        imageMode: VideoMiningImageMode.videoClip,
        cover: cover,
        coverName: 'web_video_clip.${res.clipFormat.fileExtension}',
        audio: null,
        warnings: const <String>[],
      );
    }
    return (
      imageMode: VideoMiningImageMode.gif,
      cover: cover,
      coverName: 'web_video_clip.${res.animatedFormat.fileExtension}',
      // 动图模式用回取的原始编码音频，不吃转码那一遍的二次压缩。
      audio: cap.audio ?? res.audioBytes,
      warnings: const <String>[],
    );
  }

  // ── 收藏句（与视频页同一 FavoriteSentenceRepository / 来源标记）───────────

  String _favKey(String text, int? startMs) => '$startMs|${text.trim()}';

  Future<void> _refreshFavoriteCache() async {
    final List<FavoriteSentence> all = await FavoriteSentenceRepository(
      _appModel.database,
    ).getAll();
    if (!mounted) return;
    setState(() {
      _favoritedKeys
        ..clear()
        ..addAll(
          all
              .where(
                (FavoriteSentence s) =>
                    s.bookKey == widget.bookUid &&
                    s.source == kFavoriteSentenceSourceVideo,
              )
              .map((FavoriteSentence s) => _favKey(s.text, s.normCharOffset)),
        );
    });
  }

  bool _isCueFavorited(AudioCue cue) =>
      _favoritedKeys.contains(_favKey(cue.text, cue.startMs)) ||
      _favoritedKeys.contains(_favKey(cue.text, null));

  /// 收藏这句那一刻冻结的主 / 副字幕原文（v187，拍板台
  /// `design-favorite-mining-subtitle-tracks`）：[cue] 未 pad 的区间按所属流调轴换到播放器轴
  /// 取，与本页入队制卡同一实现，批量制卡据此带双字幕。
  SubtitleTrackTexts? _favoriteSubtitleTracksFor(AudioCue cue) =>
      _controller.subtitleTrackTextsForCueRange(
        anchor: cue,
        startMs: cue.startMs,
        endMs: cue.endMs,
      );

  Future<void> _toggleFavoriteCue(AudioCue cue) async {
    final String sentence = cue.text.trim();
    if (sentence.isEmpty) return;
    final FavoriteSentenceRepository repo = FavoriteSentenceRepository(
      _appModel.database,
    );
    if (_isCueFavorited(cue)) {
      final List<FavoriteSentence> all = await repo.getAll();
      for (final FavoriteSentence s in all) {
        if (s.bookKey == widget.bookUid &&
            s.source == kFavoriteSentenceSourceVideo &&
            s.text.trim() == sentence &&
            (s.normCharOffset == cue.startMs || s.normCharOffset == null)) {
          await repo.removeById(s.id);
        }
      }
    } else {
      final SubtitleTrackTexts? tracks = _favoriteSubtitleTracksFor(cue);
      await repo.add(
        FavoriteSentence(
          text: sentence,
          bookTitle: _row?.title ?? widget.bookUid,
          createdAt: DateTime.now(),
          bookKey: widget.bookUid,
          sectionIndex: null,
          normCharOffset: cue.startMs,
          normCharLength: (cue.endMs - cue.startMs).clamp(0, 1 << 31).toInt(),
          source: kFavoriteSentenceSourceVideo,
          dateKey: await _appModel.database.resolveActiveStatDateKey(
            DateTime.now(),
          ),
          primarySubtitle: tracks?.primary,
          secondarySubtitle: tracks?.secondary,
        ),
      );
    }
    await _refreshFavoriteCache();
  }

  Future<void> _toggleFavoriteCurrent() async {
    final AudioCue? cue = _lastLookupCue ?? _controller.currentCue;
    if (cue == null) return;
    await _toggleFavoriteCue(cue);
  }

  /// 字幕列表行内复制。走 [AppModel.copyToClipboard]：写剪贴板 + 按平台决定要不要
  /// 弹「已复制」toast（Android 13+ 系统自带提示，不重复）。网页视频页没有视频页那套
  /// OSD，此前这里复制完毫无反馈。
  /// 返回是否真的写了剪贴板（[VideoSubtitleJumpPanel.onCopyCue] 的契约）：空句不算
  /// 成功，面板据此决定要不要把行内按钮切成 ✓。
  bool _copyCue(AudioCue cue) {
    // 反馈 rLCxUJ-2i4：与这行同时显示的同一句其它行一起复制（与视频页同一判据）。
    final String text = simultaneousCueText(
      _controller.cueStreamOwning(cue),
      cue,
    );
    if (text.isEmpty) return false;
    _appModel.copyToClipboard(text);
    return true;
  }

  @override
  int? get lookupTextShownMs =>
      _controller.shownMsOf(_lastLookupCue ?? _controller.currentCue);

  @override
  String? get popupBaseSentence =>
      (_lastLookupCue ?? _controller.currentCue)?.text;

  /// 快捷键「复制当前台词」（_Eb0txdN4H，与视频页同口径）：正在显示的那句，句间
  /// 空隙里回落到最近查词 / 当前句。
  void _copyCurrentSubtitle() {
    final String? text = videoCurrentLineCopyText(
      activeCues: _controller.activeCues,
      cues: _controller.cues,
      fallback: _controller.currentCue ?? _lastLookupCue,
    );
    if (text == null) return;
    _appModel.copyToClipboard(text);
  }

  // ── 查词（与视频页 `_lookupAt` 同步骤）──────────────────────────────────

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _handleSubtitleLookupTap(
    String sentence,
    int graphemeIndex,
    Rect charRect,
    AudioCue? cue,
  ) {
    unawaited(_lookupAt(sentence, graphemeIndex, charRect, overrideCue: cue));
  }

  void _handleListLookup(AudioCue cue, int graphemeIndex, Rect charRect) {
    unawaited(_lookupAt(cue.text, graphemeIndex, charRect, overrideCue: cue));
  }

  Future<void> _lookupAt(
    String sentence,
    int graphemeIndex,
    Rect charRect, {
    AudioCue? overrideCue,
  }) async {
    final String term = subtitleLookupTerm(sentence, graphemeIndex);
    if (term.isEmpty) return;
    // 「查词时暂停」与视频页 / 阅读器共用（BUG-5934）。
    _playbackHolds.acquire(
      PlaybackHoldReason.lookup,
      pause: ReaderFushiSource.instance.pauseOnLookup,
    );
    _lastLookupCue = resolveVideoLookupAnchorCue(
      overrideCue: overrideCue,
      currentCue: _controller.currentCue,
      cues: _controller.miningCues,
      positionMs: _controller.positionMs ?? 0,
      delayMs: _controller.miningDelayMs,
    );
    final AudioCue? anchor = _lastLookupCue;
    _lastLookupSentence = videoLookupMiningSentence(
      cues: anchor == null
          ? const <AudioCue>[]
          : _controller.cueStreamOwning(anchor),
      anchor: anchor,
      tappedSentence: sentence,
    );
    _miningDraft.clear();
    await pushNestedPopup(
      query: term,
      selectionRect: charRect,
      controller: _popup,
      replaceStack: true,
      reuseWarmSlot: true,
      autoRead: true,
    );
  }

  /// 制卡交接跑完 / 让位：同一本书换回原生播放器页的那一档（[VideoFushiPage.webHosting]），
  /// 重放前的集 / 轨 / 位置一并带回去（[VideoFushiPage.webReturnState]）。本页只当制卡重放的
  /// 后台宿主，用户看的播放器只有原生播放器页（拍板 cbKi3PN0G7-r2）。
  Future<void> _returnToPlayer({
    required WebVideoHosting hosting,
    WebMineReturnState? mineReturnState,
  }) async {
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => VideoFushiPage.neutralized(
          bookUid: widget.bookUid,
          repo: widget.repo,
          webReturnState: mineReturnState,
          webBackToBrowser: widget.returnToBrowser,
          webHosting: hosting,
          playlistCollectionId: widget.playlistCollectionId,
          youtubePlaylistId: widget.youtubePlaylistId,
        ),
      ),
    );
  }

  // ── 超分档（计划 P2）────────────────────────────────────────────

  Future<void> _applyShaderTier() async {
    final Object? viewId = _session?.platformViewId;
    if (viewId == null) return;
    bool ok = false;
    try {
      final List<String> texts = await loadWebVideoShaderTexts(_shaderTier);
      final bool accepted = await applyWebVideoShaders(viewId, texts);
      ok = accepted && texts.isNotEmpty;
      // 诊断（进 error_log）：档位 / 文本数 / fork 是否收下——三者分别对应文件缺失、
      // DLL 缺失、通道不通，真机排障时不用猜。
      ErrorLogService.instance.log(
        'web_video',
        'shaders tier=${_shaderTier.name} texts=${texts.length} '
            'accepted=$accepted viewId=$viewId',
      );
    } catch (e) {
      ErrorLogService.instance.log('web_video', 'shaders: $e');
    }
    if (!mounted) return;
    setState(() => _shaderActive = ok);
  }

  Future<void> _selectShaderTier(VideoShaderTier tier) async {
    _shaderTier = tier;
    await _appModel.prefsRepo.setPref(kWebVideoShaderTierPrefKey, tier.name);
    await _applyShaderTier();
  }

  String _shaderTierLabel(VideoShaderTier tier) => switch (tier) {
    VideoShaderTier.off => t.video_shader_tier_off,
    VideoShaderTier.low => t.video_shader_tier_low,
    VideoShaderTier.medium => t.video_shader_tier_medium,
    VideoShaderTier.high => t.video_shader_tier_high,
    VideoShaderTier.ultra => t.video_shader_tier_ultra,
  };

  void _popNestedPopupAt(int index) {
    if (index <= 0 &&
        _popup.entries.isNotEmpty &&
        _popup.entries.first.isWarmSlot) {
      _popup.entries.first.webViewKey.webViewState?.clearSelection();
    }
    setState(() => _popup.dismissAt(index));
    if (!_popup.hasVisiblePopup) {
      _playbackHolds.release(PlaybackHoldReason.lookup);
      _focusOwnership.reclaim(FocusReclaimCause.popupDismissed);
    }
  }

  /// 返回键关一层（[LookupPopupPopScope]）；只有搜索期占位时没有可见层，撤掉它。
  void _dismissTopPopup() {
    final int top = _popup.lastVisibleIndex;
    _popNestedPopupAt(top < 0 ? 0 : top);
  }

  void _onDismissBarrierTap(Offset globalPos) {
    final SubtitleCharHit? hit = _subtitleHitTester.hitTest(
      globalPos,
      exactOnly: true,
    );
    if (hit != null && _popup.lastVisibleIndex <= 0) {
      _handleSubtitleLookupTap(
        hit.sentence,
        hit.graphemeIndex,
        hit.charRect,
        hit.cue,
      );
      return;
    }
    final SubtitleListHit? listHit = _listHitTester.hitTest(
      globalPos,
      exactOnly: true,
    );
    if (listHit != null) {
      _handleListLookup(listHit.cue, listHit.graphemeIndex, listHit.anchorRect);
      return;
    }
    _popNestedPopupAt(0);
  }

  void _syncPopupOverlay() {
    if (!mounted) return;
    if (_popup.entries.isEmpty) {
      final OverlayEntry? entry = _popupOverlayEntry;
      if (entry != null) {
        removeAndDisposeOwnedOverlayEntry(entry);
        _popupOverlayEntry = null;
      }
      return;
    }
    if (_popupOverlayEntry != null) {
      _popupOverlayEntry!.markNeedsBuild();
      return;
    }
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final OverlayEntry entry = OverlayEntry(builder: _buildPopupOverlay);
    _popupOverlayEntry = entry;
    overlay.insert(entry);
  }

  Widget _buildPopupOverlay(BuildContext overlayContext) {
    if (!mounted || _overlayInert) return const SizedBox.shrink();
    // BUG-2953：浮层自带导航层，弹窗里唤出的菜单画在浮层之上（见 LookupOverlayNavigator）。
    return LookupOverlayNavigator(
      child: FushiAppUiScaleNeutralizer(
        child: Theme(
          data: _appModel.overrideDictionaryTheme ?? Theme.of(overlayContext),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (!mounted || _overlayInert) return const SizedBox.shrink();
              final Size screen = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              return Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  if (shouldShowLookupDismissBarrier(
                    hasVisiblePopup: _popup.hasVisiblePopup,
                    isSearching: _popup.isSearchingUi,
                    hiddenByDialog: lookupPopupHiddenByDialog,
                  ))
                    Positioned.fill(
                      child: LookupDismissBarrier(
                        onTapDismiss: _onDismissBarrierTap,
                        onSwipeDismiss: () =>
                            _popNestedPopupAt(_popup.lastVisibleIndex),
                        swipeEnabled:
                            ReaderFushiSource.instance.enableSwipeToClose,
                        // BUG-2770：触摸半边未设置时所有平台默认开。
                        touchSwipeEnabled:
                            ReaderFushiSource.instance.enableTouchSwipeToClose,
                        sensitivity:
                            ReaderFushiSource.instance.dismissSwipeSensitivity,
                        shortcutSurface: dictionaryPopupInputSurface,
                        // 弹窗可见时 barrier 吃掉全部指针，页面根收不到——「浮窗矩形
                        // 之外」按鼠标非主键这半边只能在这里接（见钩子文档）。
                        onNonPrimaryButtonDown:
                            onDismissBarrierNonPrimaryButton,
                      ),
                    ),
                  if (_popup.isSearchingUi && _popup.pendingRect != null)
                    buildPopupLoadingPlaceholder(
                      rect: _popup.pendingRect!,
                      screen: screen,
                      controller: _popup,
                    ),
                  for (int i = 0; i < _popup.entries.length; i++)
                    buildNestedPopupLayer(
                      index: i,
                      screen: screen,
                      controller: _popup,
                      onPush:
                          (
                            String text,
                            Rect rect,
                            List<FushiRubySpan> rubySpans,
                            String contextSentence,
                          ) => pushNestedPopup(
                            query: text,
                            selectionRect: rect,
                            controller: _popup,
                            autoRead: true,
                            rubySpans: rubySpans,
                            contextSentence: contextSentence,
                          ),
                      onPop: _popNestedPopupAt,
                    ),
                  ...buildParkedRealmLayers(screen: screen, controller: _popup),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // ── 快捷键（与视频页同一注册表、同一动作集合）────────────────────────────

  /// 短 / 长步进（键盘 ←/→ 与 Shift+←/→、手机遥控步进键）：秒数与本地视频页同一份
  /// asbplayer 配置（seekSeconds / longSeekSeconds），用的时候现读，设置页改了立即生效。
  VideoAsbplayerConfig get _asbConfig =>
      VideoAsbplayerConfig.decode(_appModel.prefsRepo.videoAsbplayerConfig);

  int get _shortSeekMs => _asbConfig.seekMs;

  int get _longSeekMs => _asbConfig.longSeekMs;

  VideoPlayerShortcutActions _shortcutActions() {
    void noop() {}
    return VideoPlayerShortcutActions(
      togglePlayPause: () => unawaited(_togglePlay()),
      play: () => unawaited(_play()),
      pause: () => unawaited(_pause()),
      previousSubtitle: () => unawaited(_seekToCueOffset(-1)),
      nextSubtitle: () => unawaited(_seekToCueOffset(1)),
      seekBackward: () => unawaited(_seekRelative(-_shortSeekMs)),
      seekForward: () => unawaited(_seekRelative(_shortSeekMs)),
      longSeekBackward: () => unawaited(_seekRelative(-_longSeekMs)),
      longSeekForward: () => unawaited(_seekRelative(_longSeekMs)),
      toggleShaderCompare: noop,
      // 音量走 glue（Netflix 上是正片播放器的 setVolume / setMuted），不直写 <video>.volume。
      volumeUp: () => unawaited(_js('window.__fushiWebVideo.nudgeVolume(0.1)')),
      volumeDown: () =>
          unawaited(_js('window.__fushiWebVideo.nudgeVolume(-0.1)')),
      toggleMute: () => unawaited(_js('window.__fushiWebVideo.toggleMute()')),
      speedUp: () => unawaited(_adjustRate(0.25)),
      speedDown: () => unawaited(_adjustRate(-0.25)),
      resetSpeed: () => unawaited(_setRate(1.0)),
      toggleHoldSpeed: noop,
      // 网页视频没有逐帧：±40 ms 在 Netflix 上每按一次就是一次完整的 DRM 重定位（可连发），
      // 与原生控制条档对网页视频的处理一致，落空。
      previousFrame: noop,
      nextFrame: noop,
      screenshot: noop,
      // 网页视频页没有 media_kit 帧可取（画面在 WebView 里），两条截图动作同样落空。
      screenshotSubtitled: noop,
      ocrFrame: noop,
      toggleFullscreen: () => unawaited(_toggleFullscreen()),
      // 内置网页播放器没有小窗：画面是站点自己的播放器在 WebView2 里渲染的，
      // 把主窗缩成小窗只会得到一个塞不下网页布局的窗口，系统画中画更拿不到这条
      // 纹理。诚实 no-op（与本页其它拿不到的能力同待遇，见 toggleShaderCompare）。
      toggleMiniWindow: noop,
      // 没有小窗自然也没有小窗 chrome。
      toggleMiniChrome: noop,
      toggleSubtitleList: _toggleList,
      searchSubtitleList: () {
        if (!_listVisible) _toggleList();
        _searchRequests.value++;
      },
      // 全屏字幕浏览器只在内置播放器页；这里给最接近的字幕列表。
      openSubtitleBrowser: _toggleList,
      toggleImmersiveLock: noop,
      toggleSubtitleBlur: noop,
      cycleSubtitleObscure: noop,
      toggleSubtitleHide: () {
        setState(() => _overlayHidden = !_overlayHidden);
      },
      cycleSecondarySubtitleObscure: noop,
      toggleSecondarySubtitleHide: noop,
      toggleFavoriteSentence: () => unawaited(_toggleFavoriteCurrent()),
      // 重播类动作一律起播（Dbd86l4kA-，与本地视频页同口径）；只跳不播的是
      // previousSubtitle / nextSubtitle。
      replayCurrentSubtitle: () {
        final AudioCue? cue = _controller.currentCue ?? _lastLookupCue;
        if (cue != null) unawaited(_seekMs(cue.startMs).then((_) => _play()));
      },
      replayPreviousSubtitle: () =>
          unawaited(_seekToCueOffset(-1).then((_) => _play())),
      // 复制当前台词（_Eb0txdN4H）；网页视频页没有副字幕轨（副字幕遮蔽同为 noop）。
      copyCurrentSubtitle: _copyCurrentSubtitle,
      copyCurrentSecondarySubtitle: noop,
      // 循环当前句依赖本地播放器的位置 tick 回绕，网页视频页（WebView 播放）不支持。
      toggleLoopCurrentSubtitle: noop,
      previousChapter: noop,
      nextChapter: noop,
      openSubtitleAlign: noop,
      subtitleDelayIncrease: () =>
          _controller.setDelayMs(_controller.delayMs + 100),
      subtitleDelayDecrease: () =>
          _controller.setDelayMs(_controller.delayMs - 100),
      alignSubtitleToPrev: noop,
      alignSubtitleToNext: noop,
      enterCaret: noop,
      // 网页档没有统计侧栏；停续计时与顶栏计时键同一入口。
      showMediaInfo: noop,
      openStudyStatistics: noop,
      toggleStudyClock: _toggleStudyClockManualPause,
      escape: _onEscape,
    );
  }

  Map<ShortcutActivator, VoidCallback> _keyboardShortcuts() =>
      guardVideoShortcutsWithPopupDismiss(
        buildVideoPlayerShortcutsFromRegistry(
          _appModel.shortcutRegistry,
          _shortcutActions(),
        ),
        isPopupVisible: () => _popup.hasVisiblePopup,
        dismissPopup: () => _popNestedPopupAt(_popup.lastVisibleIndex),
      );

  void _onEscape() {
    if (_popup.hasVisiblePopup) {
      _popNestedPopupAt(_popup.lastVisibleIndex);
    } else if (_fullscreen.window) {
      unawaited(_toggleFullscreen());
    } else if (_fullscreen.site) {
      // 站点自己的全屏由页面退（Fushi 没有切窗口全屏，不碰 runner）。
      unawaited(_js('document.exitFullscreen && document.exitFullscreen()'));
    } else if (_listVisible) {
      _toggleList();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _toggleList() {
    setState(() => _listVisible = !_listVisible);
    if (!_listVisible) _listHitTester.unbind();
  }

  /// 本页全屏的唯一执行体：F 键 / 全屏按钮 / F11（[buildVideoPlayerShortcutsFromRegistry]
  /// 把 `globalToggleFullscreen` 映射到这里，BUG-2462）三者同路。
  ///
  /// 窗口全屏经 [WindowFullscreenLease]（BUG-6025）：它按平台落到原生实现（Windows
  /// runner 保边框全屏，BUG-1933；macOS / Linux media_kit 原生全屏），只在本页真把窗口
  /// 切进全屏时退出才切回，借用来的全屏（用户自己开的）原样留着。与
  /// `fullscreen.part.dart` 同序：进入前先藏 app frame，退出时等 runner 同步还原窗口
  /// 矩形后再亮出 frame（早亮会在退出过程闪一下标题栏）。
  Future<void> _toggleFullscreen() async {
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) return;
    final bool enter = _fullscreen.toggleWindow();
    setState(() {});
    if (enter && Platform.isWindows) {
      FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: true);
    }
    try {
      if (enter) {
        await WindowFullscreenLease.enter();
      } else {
        await WindowFullscreenLease.exit();
      }
    } catch (e) {
      ErrorLogService.instance.log('web_video', 'fullscreen: $e');
    }
    if (!enter && Platform.isWindows) {
      FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: false);
    }
    _focusOwnership.reclaimAfterFrame(FocusReclaimCause.chromeToggled);
  }

  void _selectTrack(String? key) {
    _trackUserChosen = true;
    _trackSel.choose(key);
    _reselectTrack();
  }

  /// 字幕轨在菜单 / 手机里的名字：live 轨与生成字幕用固定文案，其余是站点给的语言。
  String _trackLabel(WebVideoTrack track) {
    if (track.isLive) return t.web_video_track_live;
    if (track.lang == kWebVideoGeneratedTrackLang) {
      return t.web_video_track_generated;
    }
    return track.lang;
  }

  // ── 生成字幕（只读回）──────────────────────────────────────────────────────
  //
  // 「生成字幕」入口在原生播放器页的网页档（两档都给，拍板 cbKi3PN0G7-r2）；本页是机器驱动的
  // 制卡重放宿主，不给入口，只把这本书登记的生成字幕读回挂成一条轨，与用户在播放器里看到的
  // 字幕一致。

  /// 页面此刻所在的这一集（[webVideoBookSubtitleEpisode]）；站内点去了别的视频时 null。
  WebVideoSubtitleEpisode? get _subtitleEpisode {
    final VideoBookRow? row = _row;
    final WebVideoPlaybackState? state = _state;
    if (row == null || state == null) return null;
    return webVideoBookSubtitleEpisode(
      bookUid: widget.bookUid,
      bookVideoPath: rootRegistry.localPathOrEmpty(row.videoPath),
      title: row.title,
      href: state.href,
      audioTrack: state.siteAudioTrackCurrent,
    );
  }

  /// 重进时读回这本书登记的生成字幕（`subtitleSource`，由管线落点写）：文件还在就作为生成
  /// 字幕轨装上（站点视频 key 还没到时，到了再挂）。
  Future<void> _restoreGeneratedSubtitle(VideoBookRow row) async {
    final String source;
    if (localSubtitleFileOf(row.subtitleSource) case final String path
        when await File(path).exists()) {
      source = path;
    } else {
      return;
    }
    final List<AudioCue> cues = await loadVideoRemoteSubtitleFile(
      source,
      widget.bookUid,
    );
    if (!mounted || cues.isEmpty || _generatedSubtitle != null) return;
    _generatedSubtitle = (path: source, cues: cues);
    _installGeneratedTrack(
      select: !_trackUserChosen && !_trackSel.subtitlesOff,
    );
  }

  /// 把这本书的生成字幕挂到当前站点视频 key 下：只在页面还停在这本书那一集上时挂（站内点去
  /// 别的视频不挂）；[select] 时钉住它（撤掉还在途的站点轨请求，免得后到的站点轨抢走）。
  void _installGeneratedTrack({required bool select}) {
    final ({String path, List<AudioCue> cues})? generated = _generatedSubtitle;
    if (generated == null ||
        _trackSel.videoKey.isEmpty ||
        _subtitleEpisode == null) {
      return;
    }
    final String key = webVideoGeneratedTrackKey(_trackSel.videoKey);
    _trackSel.tracks[key] = WebVideoTrack(
      key: key,
      videoKey: _trackSel.videoKey,
      lang: kWebVideoGeneratedTrackLang,
      cues: generated.cues,
      languageCode: webVideoGeneratedSubtitleLanguage(generated.path),
    );
    if (select) {
      _trackSel.subtitlesOff = false;
      _trackSel.pendingKey = null;
      _trackSel.pinnedKey = key;
    }
    _reselectTrack();
    if (mounted) setState(() {});
  }

  // ── 手机遥控 ───────────────────────────────────────────────────────────
  //
  // 与原生播放器页同一个遥控宿主协议（[VideoRemotePlaybackBinding]）：播放动作变成页面 JS，
  // 句子列表 / 试听 / 制卡时间窗走共用件（video_remote_binding_support.dart）。制卡交接页
  // （跑队列的机器驱动重放）不登记——那边的播放不归手机管。

  /// 会话身份：书 + 站点视频（站内换片 = 新会话）。
  String _remoteIdentity() => '${widget.bookUid}|${_trackSel.videoKey}';

  void _registerRemote() {
    if (widget.autoRunMineQueue || widget.returnHostingAfterMining != null) {
      return;
    }
    final VideoRemotePlaybackBinding binding = VideoRemotePlaybackBinding(
      // 手机遥控查词与页内查词同一份记账。
      playbackHolds: _playbackHolds,
      playbackHoldsSettled: () => _playbackHoldCommand,
      identity: _remoteIdentity,
      title: () {
        final VideoBookRow? row = _row;
        return row == null ? '' : _barTitle(row);
      },
      bookUid: () => widget.bookUid,
      sectionIndex: () => 0,
      cues: () => _remoteCueCache.read(
        primary: _controller.cues,
        primaryDelayMs: _controller.delayMs,
        key: _trackSel.activeKey ?? '',
      ),
      state: () => <String, Object?>{
        'positionMs': _state?.positionMs ?? 0,
        'durationMs': _state?.durationMs ?? 0,
        'playing': _state?.isPlaying ?? false,
        'speed': _state?.rate ?? 1.0,
        'controlRevision': _remoteControlRevision,
        // 手机短 / 长步进键的秒数（`seekStep` 由本页按同一组值执行）。
        'seekSeconds': _asbConfig.seekSeconds,
        'longSeekSeconds': _asbConfig.longSeekSeconds,
        'primaryTrack': _trackSel.activeKey,
        'secondaryTrack': null,
        'primaryDelayMs': _controller.delayMs,
        'secondaryDelayMs': 0,
        'volume': ((_state?.volume ?? 1.0) * 100).round(),
        'episodeIndex': 0,
        'episodeCount': 0,
        'caret': 'none',
      },
      command: _runRemoteCommand,
      mine: _mineRemoteCue,
      // 手机收藏的那一行：行上的字幕时基区间按所属流调轴换到播放器轴取，与本页收藏同一取法。
      favoriteSubtitleTracks: (VideoRemoteCue cue) =>
          _controller.subtitleTrackTextsInWindow(
            windowStartMs: miningClipTimeMs(cue.startMs, cue.delayMs),
            windowEndMs: miningClipTimeMs(cue.endMs, cue.delayMs),
          ),
      previewAudio: (VideoRemoteCue anchor, int startMs, int endMs) async {
        final ({int clipStartMs, int clipEndMs}) window = _remoteMiningWindow(
          anchor,
          startMs,
          endMs,
        );
        if (window.clipEndMs <= window.clipStartMs) return false;
        _requireRemoteControllable();
        _remotePreviewEndMs = window.clipEndMs;
        await _seekMs(window.clipStartMs);
        await _play();
        return true;
      },
      stopAudio: () async {
        _remotePreviewEndMs = null;
        await _pause();
      },
      openFavorite: _openRemoteFavorite,
      addListener: _controller.addListener,
      removeListener: _controller.removeListener,
      favoritesChanged: _refreshFavoriteCache,
      setVolume: (int volume) {
        _requireRemoteControllable();
        _remoteControlRevision++;
        return _js(
          'window.__fushiWebVideo.setVolume(${(volume / 100).clamp(0.0, 1.0)},'
          ' false)',
        );
      },
      subtitleTracks: () async => _remoteSubtitleOptions(),
      selectSubtitleTrack: _selectRemoteSubtitleOption,
      searchSubtitles: (String? query, int? episode) =>
          _remoteOnlineSubtitles.search(
            RemoteOnlineSubtitleContext(
              seriesQuery: _row?.title ?? '',
              seed: const SubtitleSearchSeed(),
            ),
            query: query,
            episode: episode,
          ),
      downloadSubtitle: _downloadRemoteSubtitle,
      // 手机短 / 长步进：与本页键盘 ←/→、Shift+←/→ 同一组步长。
      seekStep: ({required bool forward, required bool long}) {
        _requireRemoteControllable();
        final int ms = long ? _longSeekMs : _shortSeekMs;
        return _seekRelative(forward ? ms : -ms);
      },
      close: () async {
        if (!mounted) throw const VideoRemoteException(409, 'no_video');
        if (!await Navigator.of(context).maybePop()) {
          throw const VideoRemoteException(409, 'host_busy');
        }
      },
    );
    final VideoRemotePlaybackBinding? previous = _remoteBinding;
    _remoteBinding = binding;
    _appModel.syncHost.videoRemoteHost.register(binding);
    if (previous != null) {
      _appModel.syncHost.videoRemoteHost.unregister(previous);
    }
  }

  void _unregisterRemote() {
    final VideoRemotePlaybackBinding? binding = _remoteBinding;
    if (binding != null) _appModel.syncHost.videoRemoteHost.unregister(binding);
    _remoteBinding = null;
  }

  /// 制卡队列在重放时播放归机器驱动：手机的播放类动作一律回「电脑忙」。
  void _requireRemoteControllable() {
    if (!mounted) throw const VideoRemoteException(409, 'no_video');
    if (_mineRunning) throw const VideoRemoteException(409, 'host_busy');
  }

  Future<void> _runRemoteCommand(
    String action,
    Map<String, dynamic> body,
  ) async {
    _requireRemoteControllable();
    switch (action) {
      case 'play':
        await _play();
      case 'pause':
        await _pause();
      case 'seek':
      case 'seekCue':
        final int position = (body['positionMs'] as num).toInt();
        final int? duration = _state?.durationMs;
        _remotePreviewEndMs = null;
        await _seekMs(position.clamp(0, duration ?? position));
        if (action == 'seekCue') await _play();
      default:
        throw const VideoRemoteException(400, 'invalid_action');
    }
  }

  /// 试听 / 制卡共用的时间窗：加首尾留白后按调轴换到播放器轴。
  ({int clipStartMs, int clipEndMs}) _remoteMiningWindow(
    VideoRemoteCue anchor,
    int startMs,
    int endMs,
  ) => _paddedMiningWindow(startMs, endMs, delayMs: anchor.delayMs);

  ({int clipStartMs, int clipEndMs}) _paddedMiningWindow(
    int startMs,
    int endMs, {
    required int delayMs,
  }) {
    final ({int startMs, int endMs}) padded = videoRemotePaddedMiningRange(
      startMs: startMs,
      endMs: endMs,
      cues: _controller.cues,
      headPadMs: _appModel.prefsRepo.miningAudioHeadPadMs,
      tailPadMs: _appModel.prefsRepo.miningAudioTailPadMs,
    );
    return (
      clipStartMs: miningClipTimeMs(padded.startMs, delayMs),
      clipEndMs: miningClipTimeMs(padded.endMs, delayMs),
    );
  }

  /// 手机字幕轨列表：与顶栏字幕菜单同一份（当前站点视频采到的轨 + 手机下载的字幕）。
  List<VideoRemoteSubtitleOption> _remoteSubtitleOptions() =>
      <VideoRemoteSubtitleOption>[
        for (final WebVideoTrack track in _currentVideoTracks())
          VideoRemoteSubtitleOption(
            id: videoRemoteSubtitleOptionId(track.key),
            label: _trackLabel(track),
            kind: track.key.contains('|download:') ? 'external' : 'embedded',
            selected: track.key == _trackSel.activeKey,
            selectable: true,
          ),
      ];

  Future<void> _selectRemoteSubtitleOption(String? id) async {
    if (!mounted) throw const VideoRemoteException(409, 'no_video');
    if (id == null) {
      _selectTrack(null);
      return;
    }
    for (final WebVideoTrack track in _currentVideoTracks()) {
      if (videoRemoteSubtitleOptionId(track.key) == id) {
        _selectTrack(track.key);
        return;
      }
    }
    throw const VideoRemoteException(404, 'subtitle_track_missing');
  }

  /// 手机在线下载的字幕：解析成 cue、作为当前站点视频的一条轨登记并选中（本页字幕都按
  /// 「站点视频 → 轨」管，[_reselectTrack] 按轨重灌 controller）。下载期间站内换了片就
  /// 回 409 `session_changed`，不把上一个视频的字幕挂到新视频上。
  Future<VideoRemoteSubtitleApply> _downloadRemoteSubtitle(String id) async {
    final String identity = _remoteIdentity();
    final String path = await _remoteOnlineSubtitles.download(id);
    final List<AudioCue> cues = await loadVideoRemoteSubtitleFile(
      path,
      widget.bookUid,
    );
    return () async {
      if (!mounted) throw const VideoRemoteException(409, 'no_video');
      if (_remoteIdentity() != identity) {
        throw const VideoRemoteException(409, 'session_changed');
      }
      if (cues.isEmpty) {
        throw const VideoRemoteException(409, 'subtitle_track_unavailable');
      }
      final String name = p.basename(path);
      final String key = '${_trackSel.videoKey}|download:$name';
      _trackSel.tracks[key] = WebVideoTrack(
        key: key,
        videoKey: _trackSel.videoKey,
        lang: name,
        cues: cues,
      );
      _selectTrack(key);
    };
  }

  /// 手机点开收藏：本书的收藏就地跳到那句并播放；别的书交给视频页打开（与原生播放器页
  /// 同一入口，它按书的片源自己分流到本地 / 远端 / 网页档）；没有本机库行的（在远端
  /// 条目上收藏的）按收藏时记下的来源回去（[resolveRemoteFavoriteVideoPage]）。
  Future<void> _openRemoteFavorite(FavoriteSentence favorite) async {
    final String? uid = favorite.bookKey;
    if (uid == null || uid.isEmpty) {
      throw favoriteSourceUnavailableException(
        FavoriteVideoOriginFailure.noLink,
      );
    }
    if (uid == widget.bookUid) {
      _requireRemoteControllable();
      final VideoRemoteCue cue = matchVideoRemoteFavoriteCue(
        _remoteCueCache.read(
          primary: _controller.cues,
          primaryDelayMs: _controller.delayMs,
          key: _trackSel.activeKey ?? '',
        ),
        favorite,
      );
      await _seekMs(miningClipTimeMs(cue.startMs, cue.delayMs));
      await _play();
      return;
    }
    final VideoBookRow? row = await widget.repo.getByBookUid(uid);
    if (row == null) {
      final RemoteFavoriteVideoPage page = await resolveRemoteFavoriteVideoPage(
        appModel: _appModel,
        ref: ref,
        repo: widget.repo,
        favorite: favorite,
      );
      if (!context.mounted) {
        final RemoteVideoClient? owned = page.ownedClient;
        if (owned != null) closeOwnedRemoteVideoClient(owned);
        throw const VideoRemoteException(409, 'no_video');
      }
      _unregisterRemote();
      unawaited(
        Navigator.of(context).pushReplacement(
          adaptivePageRoute<void>(
            context: context,
            builder: (_) => page.build(false),
          ),
        ),
      );
      return;
    }
    if (await isLocalVideoResourceMissing(
      rootRegistry.tryResolveNullable(row.videoPath),
    )) {
      throw favoriteSourceUnavailableException(
        FavoriteVideoOriginFailure.localFileMissing,
      );
    }
    if (!context.mounted) throw const VideoRemoteException(409, 'no_video');
    _unregisterRemote();
    unawaited(
      Navigator.of(context).pushReplacement(
        adaptivePageRoute<void>(
          context: context,
          builder: (_) => VideoFushiPage.neutralized(
            bookUid: uid,
            repo: widget.repo,
            initialRemoteFavorite: favorite,
            initialEpisodeIndex: favorite.sectionIndex,
            initialSubtitleListVisible: false,
          ),
        ),
      ),
    );
  }

  /// 遥控制卡：与本页制卡同一条分流（[mineWebVideoCueDirectOrQueue]）。YouTube 按视频 id +
  /// 时间窗（与手机试听同一个窗）从真实视频流裁音频与画面、当场出卡，裁不出来退回队列；其它
  /// 站点冻结字段与字幕时间窗进本页制卡队列，之后在可捕获档逐句重放落卡（手机收到「已收下」）。
  Future<Map<String, Object?>> _mineRemoteCue(
    VideoRemoteCue cue,
    Map<String, dynamic> request,
    VideoRemoteMineSelection selection,
  ) async {
    final VideoBookRow? row = _row;
    if (!mounted || row == null) {
      throw const VideoRemoteException(409, 'no_video');
    }
    final VideoRemoteMineRequest parsed = parseVideoRemoteMineRequest(request);
    final WebVideoMineSnapshot snapshot = _mineSnapshot(
      row: row,
      fields: parsed.fields,
      sentence: videoRemoteMineSentence(selection, parsed.sentence),
      cueSentence: selection.cueSentence,
      startMs: selection.startMs,
      endMs: selection.endMs,
      delayMs: cue.delayMs,
      cueStream: _controller.miningCues,
    );
    Future<void> enqueue() async {
      await _enqueueMine(snapshot);
      if (mounted) {
        FushiToast.show(msg: t.web_video_mine_queued(count: _minePending));
      }
    }

    final String? youtubeId = snapshot.youtubeVideoId;
    if (youtubeId != null) {
      final RemoteMineResult? res = await mineWebVideoCueDirectOrQueue(
        mineDirect: () async => _appModel.syncHost
            .createRemoteMiningService()
            .mineImmersion(await snapshot.directPayload(youtubeId)),
        enqueue: enqueue,
        onFallback: (String reason) => ErrorLogService.instance.log(
          'web_video.mine',
          'remote YouTube direct mine failed, queued for replay: $reason',
        ),
      );
      if (res != null) {
        return <String, Object?>{
          'success': res.result == 'success',
          if (res.result == 'duplicate') 'duplicate': true,
          if (res.result != 'success' && res.result != 'duplicate')
            'error': 'mining_failed',
        };
      }
    } else {
      await enqueue();
    }
    return <String, Object?>{
      ...const MinePopupResult.queued().toJson(),
      'success': true,
    };
  }

  // ── build ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPopupOverlay());
    final ColorScheme cs = Theme.of(context).colorScheme;
    // 失败 / 加载态的页底：M3E（非墨水屏）深色模式与播放页同一块黑底、日间模式是
    // 面板方案的浅色 surface（[videoM3ePanelBackdrop]），正文进面板主题；
    // Apple / 墨水屏保持主题页底（墨水屏不铺大面积黑）。
    final Color? stateBackground = VideoPanelSkin.of(context).stateBackdrop(cs);
    final String? fail = _failReason;
    if (fail != null) {
      return Scaffold(
        appBar: _buildChromeBar(cs: cs),
        backgroundColor: stateBackground,
        // 加载失败走统一空状态（M3E error 色块 / Apple ContentUnavailableView），
        // 不再是光秃秃一行居中文字。
        body: VideoM3ePanelTheme(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.error,
            message: fail,
            tone: FushiPlaceholderTone.error,
          ),
        ),
      );
    }
    final VideoBookRow? row = _row;
    final WebVideoSession? session = _session;
    if (row == null || session == null) {
      // BUG-2230：加载态也必须带 AppBar（= 返回键）。出口不是内容的一部分、不随内容
      // 存亡（漫画页 manga_fushi_page 早已是这个口径）：本页的正常退出入口在
      // [_buildAppBar]，而那只挂在下面的**就绪**分支上；WebView2 环境创建 / 资源加载
      // 慢或悬挂时，桌面端没有系统返回键，用户就被钉在这个转圈上。M3E 下这条「AppBar」
      // 是只有返回胶囊的顶栏（[_buildChromeBar]）。
      return Scaffold(
        appBar: _buildChromeBar(cs: cs),
        backgroundColor: stateBackground,
        body: const VideoM3ePanelTheme(child: FushiLoadingView()),
      );
    }
    // 网页流媒体页属于视频模块，同样是**窗口全屏的合法宿主**（见
    // [WindowFullscreenHosts]）。上面两条早退分支（加载失败 / 尚未就绪）故意不声明：
    // 那两种状态下页面还没有内容，没有可全屏的东西。
    final Widget page = CallbackShortcuts(
      bindings: _keyboardShortcuts(),
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        child: Scaffold(
          // Apple：页面底是 surface、只有画面区垫黑——顶栏（FushiAppBar，恒透明）
          // 画在 Scaffold 底色上，整页黑底会让它变成黑条（标题按 onSurface 取色，
          // 浅色主题下黑字压黑底看不见）。M3E：顶栏是与原生播放器同一套深色浮动
          // 胶囊，整页黑底，胶囊浮在画面上方的黑带里。
          backgroundColor: FushiRoleColors.of(context).playerPageBackground,
          appBar: _fullscreen.chromeHidden
              ? null
              : _buildChromeBar(row: row, cs: cs),
          body: Row(
            children: <Widget>[
              Expanded(
                child: ColoredBox(
                  color: Colors.black,
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(child: WebVideoSurface(session: session)),
                      if (!_overlayHidden)
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: _controller.currentCue == null,
                            child: VideoSubtitleOverlay(
                              controller: _controller,
                              onCharTap: _handleSubtitleLookupTap,
                              hoverAutoLookupEnabled:
                                  ReaderFushiSource.instance.hoverAutoLookup,
                              hoverLookupModifier: ReaderFushiSource
                                  .instance
                                  .hoverLookupModifier,
                              hitTester: _subtitleHitTester,
                              isCueFavorited: _isCueFavorited,
                              fontFamily: _appModel.subtitleFontFamily,
                            ),
                          ),
                        ),
                      // 空闲自动制卡状态。截帧走 WebView 自己的 CapturePreview，不含
                      // Flutter 叠层，胶囊不会进封面。
                      PositionedDirectional(
                        top: 12,
                        start: 16,
                        end: 16,
                        child: Center(
                          child: WebMineAutoStatusChip(
                            status: _autoStatus,
                            onDismiss: () => setState(() => _autoStatus = null),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_listVisible) _listPanelEntrance(_buildListPanel(cs)),
            ],
          ),
        ),
      ),
    );
    // 站点自己进 DOM 全屏时同样收起桌面自绘顶栏（窗口按钮组不浮在全屏画面上，与浏览页
    // BUG-5414 同一个声明式 scope）；Fushi 的窗口全屏由 [_toggleFullscreen] 命令式收起。
    return WindowFullscreenHost(
      child: FushiTitleBarContentFullscreenScope(
        enabled: _fullscreen.site,
        // 查词弹窗挂在根 Overlay：开着时返回先关一层，不离开本页。
        child: LookupPopupPopScope(
          popup: _popup,
          isOpen: () => _popup.hasVisiblePopup || _popup.isSearchingUi,
          closeTop: _dismissTopPopup,
          child: page,
        ),
      ),
    );
  }

  // ── 顶栏 chrome ───────────────────────────────────────────────────────

  /// M3E 顶栏图标钮直径（与原生播放器 `_m3eButtonExtent` 的 1x 档同值）。
  static const double _kM3eBarExtent = 40;

  /// M3E 顶栏黑带高度：48 高的胶囊（40 钮 + 上下各 4）+ 上下各 8 的呼吸。
  static const double _kM3eStripHeight = 64;

  /// 顶栏的唯一出口。Apple 设计系统沿用 [FushiAppBar]（与改动前相同）；其余（M3E，
  /// 含墨水屏）与原生播放器同一套浮动胶囊——「返回 + 标题」一枚、右侧按钮组一枚
  /// （[VideoM3eFloatingSurface] + [VideoM3eIconButton]）。
  ///
  /// [row] 为 null = 失败 / 加载态：只有返回（BUG-2230 的出口，不随内容存亡）。
  ///
  /// 胶囊排在画面**上方**的黑带里而不是压在画面上（重放截帧不含 Flutter 叠层，但画面区
  /// 留给站点视频本身）。
  PreferredSizeWidget _buildChromeBar({
    VideoBookRow? row,
    required ColorScheme cs,
  }) {
    return fushiAppBarBySkin(
      context,
      material: () => PreferredSize(
        preferredSize: const Size.fromHeight(_kM3eStripHeight),
        child: _buildM3eTopBar(row),
      ),
      apple: () => row == null ? FushiAppBar() : _buildAppBar(row, cs),
    );
  }

  /// 当前视频的可选字幕轨（有 cue 的才列）。
  List<WebVideoTrack> _currentVideoTracks() => _trackSel.currentTracks;

  String _barTitle(VideoBookRow row) =>
      _state?.title.isNotEmpty == true ? _state!.title : row.title;

  /// 超分档。low = mpv 内置缩放档，网页帧没有 mpv 缩放器，这里不列。
  List<PopupMenuEntry<VideoShaderTier>> _shaderMenuItems(
    BuildContext context,
  ) => <PopupMenuEntry<VideoShaderTier>>[
    for (final VideoShaderTierSpec spec in shaderTiersFor())
      if (spec.tier != VideoShaderTier.low)
        CheckedPopupMenuItem<VideoShaderTier>(
          value: spec.tier,
          checked: spec.tier == _shaderTier,
          child: Text(_shaderTierLabel(spec.tier)),
        ),
  ];

  List<PopupMenuEntry<String>> _trackMenuItems(BuildContext context) {
    final List<WebVideoTrack> mine = _currentVideoTracks();
    return <PopupMenuEntry<String>>[
      if (mine.isEmpty)
        PopupMenuItem<String>(
          enabled: false,
          child: Text(t.web_video_no_tracks),
        ),
      for (final WebVideoTrack track in mine)
        CheckedPopupMenuItem<String>(
          value: track.key,
          checked: track.key == _trackSel.activeKey,
          child: Text(_trackLabel(track)),
        ),
    ];
  }

  /// 制卡队列钮的字形：队列张数（待办 + 失败）徽标压在卡片图标上。
  Widget _minePendingGlyph() => FushiBadgeControl.count(
    count: _minePending + _mineFailed,
    isLabelVisible: _minePending + _mineFailed > 0,
    child: const FushiIcon(FushiIcons.ankiCard),
  );

  /// 点队列钮：打开「制卡队列」列表（失败行带原因、可重试 / 移除），用户点「开始制卡」才开跑。
  Future<void> _openMineQueueList() async {
    final bool start = await showWebMineQueueDialog(
      context: context,
      store: _mineQueue,
      bookUid: widget.bookUid,
      startLabel: (int pending) => t.web_video_mine_queue_start,
      onChanged: () => unawaited(_refreshMineCounts()),
    );
    final int? pending = await _refreshMineCounts();
    if (!start || pending == null || pending == 0 || _mineRunning) return;
    unawaited(_runMineQueue());
  }

  void _toggleNativeSubtitlesHidden() {
    setState(() => _hideNativeSubtitles = !_hideNativeSubtitles);
    unawaited(_setNativeSubtitlesHidden(_hideNativeSubtitles));
  }

  /// M3E 顶栏：黑带里的两枚浮动胶囊，挂载时从上方弹入（[VideoM3eChromeSlide]，
  /// 与原生播放器顶栏同一根弹簧；墨水屏 / 减弱动态效果下直接到位）。
  Widget _buildM3eTopBar(VideoBookRow? row) {
    final FushiTypography type = context.fushiType;
    // 胶囊前景跟胶囊底走（随 app 日间 / 深色模式，墨水屏恒白）。
    final Color fg = videoM3eChromeForegroundOf(context);
    final ({int done, int total})? progress = row == null
        ? null
        : _mineProgress;
    final String title = row == null ? '' : _barTitle(row);
    final Widget back = FushiTooltip(
      message: t.back,
      child: VideoM3eIconButton(
        icon: const FushiIcon(FushiIcons.back),
        onPressed: () => unawaited(Navigator.of(context).maybePop()),
        extent: _kM3eBarExtent,
      ),
    );
    final bool hasText = title.isNotEmpty || progress != null;
    final Widget? titleBlock = !hasText
        ? null
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (title.isNotEmpty)
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.titleMediumEmphasized.copyWith(
                    color: fg,
                    height: 1.25,
                  ),
                ),
              if (progress != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SizedBox(
                      width: 96,
                      child: FushiLinearProgressIndicator(
                        value: progress.total <= 0
                            ? null
                            : progress.done / progress.total,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        t.web_video_mine_queue_running(
                          done: progress.done,
                          total: progress.total,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodySmall.tabular.copyWith(
                          color: fg.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          );
    final Widget titlePill = VideoM3eFloatingSurface(
      enabled: true,
      padding: titleBlock == null
          ? const EdgeInsets.all(4)
          : const EdgeInsets.fromLTRB(4, 4, 16, 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          back,
          if (titleBlock != null) ...<Widget>[
            const SizedBox(width: 8),
            Flexible(child: titleBlock),
          ],
        ],
      ),
    );
    final List<FushiAdaptiveAction> actions = row == null
        ? const <FushiAdaptiveAction>[]
        : _webBarActions(_WebBarForm.capsule);
    return SafeArea(
      bottom: false,
      child: SizedBox(
        height: _kM3eStripHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: VideoM3eChromeSlide(
            enabled: true,
            visible: _m3eChromeVisible,
            hiddenOffset: const Offset(0, -16),
            // 动作默认全部平铺，窄窗放不下才收进「⋯」（用户 2026-10-06）：预算 =
            // 整行宽扣掉返回胶囊、标题保底与间距，再扣动作胶囊自己的内边距 8。
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) => Row(
                children: <Widget>[
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: titlePill,
                    ),
                  ),
                  if (actions.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 8),
                    VideoM3eFloatingSurface(
                      enabled: true,
                      padding: const EdgeInsets.all(4),
                      child: FushiAdaptiveActionStrip(
                        key: const ValueKey<String>('web-video-top-actions'),
                        moreKey: const ValueKey<String>(
                          'web-video-top-actions-more',
                        ),
                        foldFromStart: true,
                        maxWidth:
                            fushiTopBarActionsBudget(
                              maxWidth: box.maxWidth,
                              leadingCount: 1,
                              hasTitle: true,
                            ) -
                            8,
                        actions: actions,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 顶栏动作（M3E 与 Apple 同一组、同一顺序）。列表**末尾优先级最高**
  /// （[FushiAdaptiveActionStrip.foldFromStart]）：窗口窄到放不下时先收进
  /// 「⋯」的是最左的宿主 / 超分档，全屏与字幕列表最后收。[form] 决定平铺形态
  /// （[_WebBarForm]）。
  List<FushiAdaptiveAction> _webBarActions(_WebBarForm form) {
    final bool capsule = form == _WebBarForm.capsule;
    Widget iconButton({
      required String tooltip,
      required Widget icon,
      required VoidCallback? onPressed,
      bool selected = false,
      VideoM3eButtonTone tone = VideoM3eButtonTone.neutral,
    }) => capsule
        ? _m3eIconAction(
            tooltip: tooltip,
            icon: icon,
            onPressed: onPressed,
            selected: selected,
            tone: tone,
          )
        : FushiIconButtonControl(
            tooltip: tooltip,
            icon: icon,
            onPressed: onPressed,
          );

    // 子菜单型动作收进「⋯」时就地展开：标题行 + 原菜单项（选中回调包成 value）。
    List<PopupMenuEntry<VoidCallback>> folded<T>(
      String header,
      List<PopupMenuEntry<T>> entries,
      void Function(T value) onSelected,
    ) => <PopupMenuEntry<VoidCallback>>[
      PopupMenuItem<VoidCallback>(
        enabled: false,
        height: 28,
        child: Text(header, style: Theme.of(context).textTheme.labelSmall),
      ),
      for (final PopupMenuEntry<T> e in entries)
        if (e is CheckedPopupMenuItem<T>)
          CheckedPopupMenuItem<VoidCallback>(
            value: () => onSelected(e.value as T),
            checked: e.checked,
            enabled: e.enabled,
            child: e.child,
          )
        else if (e is PopupMenuItem<T>)
          PopupMenuItem<VoidCallback>(
            value: () => onSelected(e.value as T),
            enabled: e.enabled && e.value != null,
            child: e.child,
          ),
    ];

    Widget menu<T>({
      required GlobalKey<PopupMenuButtonState<T>> menuKey,
      required String tooltip,
      required IconData icon,
      required PopupMenuItemBuilder<T> itemBuilder,
      required PopupMenuItemSelected<T> onSelected,
      bool selected = false,
    }) => capsule
        ? _m3eMenuButton<T>(
            menuKey: menuKey,
            tooltip: tooltip,
            icon: icon,
            itemBuilder: itemBuilder,
            onSelected: onSelected,
            selected: selected,
          )
        : FushiPopupMenuButton<T>(
            tooltip: tooltip,
            icon: FushiIcon(FushiIcons.resolve(icon, filled: selected)),
            onSelected: onSelected,
            itemBuilder: itemBuilder,
          );

    return <FushiAdaptiveAction>[
      FushiAdaptiveAction(
        icon: FushiIcons.ai,
        label: t.video_shader_tier_off,
        onPressed: null,
        selected: _shaderActive,
        inlineBuilder: (BuildContext _) => menu<VideoShaderTier>(
          menuKey: _shaderMenuKey,
          tooltip: t.video_shader_tier_off,
          icon: FushiIcons.ai,
          selected: _shaderActive,
          itemBuilder: _shaderMenuItems,
          onSelected: (VideoShaderTier tier) =>
              unawaited(_selectShaderTier(tier)),
        ),
        foldedEntries: (BuildContext c) => folded<VideoShaderTier>(
          t.video_shader_tier_off,
          _shaderMenuItems(c),
          (VideoShaderTier tier) => unawaited(_selectShaderTier(tier)),
        ),
      ),
      if (_mineRunning)
        FushiAdaptiveAction(
          icon: FushiIcons.stop,
          label: t.web_video_mine_queue_stop,
          onPressed: () => _mineStopRequested = true,
          inlineBuilder: (BuildContext _) => iconButton(
            tooltip: t.web_video_mine_queue_stop,
            icon: const FushiIcon(FushiIcons.stop),
            tone: VideoM3eButtonTone.error,
            onPressed: () => _mineStopRequested = true,
          ),
        )
      else
        FushiAdaptiveAction(
          icon: FushiIcons.ankiCard,
          label: t.web_video_mine_queue_open(count: _minePending + _mineFailed),
          onPressed: _minePending + _mineFailed == 0
              ? null
              : () => unawaited(_openMineQueueList()),
          inlineBuilder: (BuildContext _) => iconButton(
            tooltip: t.web_video_mine_queue_open(
              count: _minePending + _mineFailed,
            ),
            icon: _minePendingGlyph(),
            onPressed: _minePending + _mineFailed == 0
                ? null
                : () => unawaited(_openMineQueueList()),
          ),
        ),
      FushiAdaptiveAction(
        icon: FushiIcons.subtitles,
        label: t.web_video_track_menu,
        onPressed: null,
        selected: _trackSel.activeKey != null,
        inlineBuilder: (BuildContext _) => menu<String>(
          menuKey: _trackMenuKey,
          tooltip: t.web_video_track_menu,
          icon: FushiIcons.subtitles,
          selected: _trackSel.activeKey != null,
          itemBuilder: _trackMenuItems,
          onSelected: _selectTrack,
        ),
        foldedEntries: (BuildContext c) => folded<String>(
          t.web_video_track_menu,
          _trackMenuItems(c),
          _selectTrack,
        ),
      ),
      FushiAdaptiveAction(
        icon: _hideNativeSubtitles
            ? FushiIcons.visibilityOff
            : FushiIcons.visibility,
        label: t.web_video_hide_native_subtitles,
        onPressed: _toggleNativeSubtitlesHidden,
        selected: _hideNativeSubtitles,
        inlineBuilder: (BuildContext _) => iconButton(
          tooltip: t.web_video_hide_native_subtitles,
          icon: FushiIcon(
            _hideNativeSubtitles
                ? FushiIcons.visibilityOff
                : FushiIcons.visibility,
          ),
          selected: _hideNativeSubtitles,
          onPressed: _toggleNativeSubtitlesHidden,
        ),
      ),
      FushiAdaptiveAction(
        icon: FushiIcons.listView,
        label: t.video_subtitle_list,
        onPressed: _toggleList,
        selected: _listVisible,
        inlineBuilder: (BuildContext _) => iconButton(
          tooltip: t.video_subtitle_list,
          icon: FushiIcon(
            FushiIcons.resolve(FushiIcons.listView, filled: _listVisible),
          ),
          selected: _listVisible,
          onPressed: _toggleList,
        ),
      ),
      // 学习计时停 / 续（文案是「按下去会怎样」，同小说计时键）。「手动开始」的开始方式
      // 下这是唯一的起表入口，不能没有。
      FushiAdaptiveAction(
        icon: _studyClockGate.manualPause
            ? FushiIcons.timerOff
            : FushiIcons.timer,
        label: _studyClockGate.manualPause
            ? t.reader_stats_clock_resume
            : t.reader_stats_clock_pause,
        onPressed: _toggleStudyClockManualPause,
        selected: _studyClockGate.manualPause,
        inlineBuilder: (BuildContext _) => iconButton(
          tooltip: _studyClockGate.manualPause
              ? t.reader_stats_clock_resume
              : t.reader_stats_clock_pause,
          icon: FushiIcon(
            _studyClockGate.manualPause
                ? FushiIcons.timerOff
                : FushiIcons.timer,
          ),
          selected: _studyClockGate.manualPause,
          onPressed: _toggleStudyClockManualPause,
        ),
      ),
      FushiAdaptiveAction(
        icon: FushiIcons.fullscreen,
        label: t.video_control_fullscreen,
        onPressed: () => unawaited(_toggleFullscreen()),
        inlineBuilder: (BuildContext _) => iconButton(
          tooltip: t.video_control_fullscreen,
          icon: const FushiIcon(FushiIcons.fullscreen),
          onPressed: () => unawaited(_toggleFullscreen()),
        ),
      ),
    ];
  }

  /// M3E 顶栏的一枚图标钮（tooltip + [VideoM3eIconButton]）。
  Widget _m3eIconAction({
    required String tooltip,
    required Widget icon,
    required VoidCallback? onPressed,
    bool selected = false,
    VideoM3eButtonTone tone = VideoM3eButtonTone.neutral,
  }) => FushiTooltip(
    message: tooltip,
    child: VideoM3eIconButton(
      icon: icon,
      onPressed: onPressed,
      extent: _kM3eBarExtent,
      selected: selected,
      tone: tone,
    ),
  );

  /// M3E 顶栏的下拉菜单钮。外观、Tab 聚焦、Enter / 手柄 A 触发都归
  /// [VideoM3eIconButton]；菜单仍由 [FushiPopupMenuButton] 弹出（锚点 / 动效 / 方向键
  /// 与其它菜单同一套），按钮经 [menuKey] 调 `showButtonMenu`。触发器本身
  /// `enabled: false` 只为不再在按钮外叠一层可聚焦的 InkWell（双焦点停靠）。
  ///
  /// 菜单在面板中性深色主题（[VideoM3ePanelTheme]）下弹出，与播放器其它浮层同色；
  /// 按钮本身换回页面主题，tonal 配色与其它顶栏钮同一种子。
  Widget _m3eMenuButton<T>({
    required GlobalKey<PopupMenuButtonState<T>> menuKey,
    required String tooltip,
    required IconData icon,
    required PopupMenuItemBuilder<T> itemBuilder,
    required PopupMenuItemSelected<T> onSelected,
    bool selected = false,
  }) {
    final ThemeData chromeTheme = Theme.of(context);
    return VideoM3ePanelTheme(
      child: FushiPopupMenuButton<T>(
        key: menuKey,
        enabled: false,
        tooltip: tooltip,
        onSelected: onSelected,
        itemBuilder: itemBuilder,
        child: Theme(
          data: chromeTheme,
          child: VideoM3eIconButton(
            icon: FushiIcon(FushiIcons.resolve(icon, filled: selected)),
            onPressed: () => menuKey.currentState?.showButtonMenu(),
            extent: _kM3eBarExtent,
            selected: selected,
          ),
        ),
      ),
    );
  }

  /// 字幕列表侧板的进场：从右侧弹入（spatial 弹簧；墨水屏 / 减弱动态效果下时长归零
  /// 直接到位）。只做位移不做宽度动画——画面区是 WebView2，逐帧改尺寸代价高。
  Widget _listPanelEntrance(Widget panel) {
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: spring.duration,
      curve: spring.curve,
      child: panel,
      builder: (BuildContext context, double v, Widget? child) =>
          Transform.translate(offset: Offset((1 - v) * 32, 0), child: child),
    );
  }

  /// Apple 设计系统的顶栏（[FushiAppBar]，与改动前同一结构；字形换成语义图标，
  /// Apple 下由 [FushiIcon] 自动映射 SF 风格）。
  PreferredSizeWidget _buildAppBar(VideoBookRow row, ColorScheme cs) {
    final ({int done, int total})? progress = _mineProgress;
    return FushiAppBar(
      title: Text(
        progress != null
            ? t.web_video_mine_queue_running(
                done: progress.done,
                total: progress.total,
              )
            : _barTitle(row),
        overflow: TextOverflow.ellipsis,
      ),
      actions: <Widget>[
        // 同 M3E 顶栏：动作默认全部平铺，窄窗放不下才收进「⋯」。
        FushiAdaptiveActionStrip(
          key: const ValueKey<String>('web-video-top-actions'),
          moreKey: const ValueKey<String>('web-video-top-actions-more'),
          foldFromStart: true,
          reservedWidth: FushiAdaptiveActionStrip.titleBarReservedWidth,
          actions: _webBarActions(_WebBarForm.titleBar),
        ),
      ],
    );
  }

  Widget _buildListPanel(ColorScheme cs) {
    final double panelWidth = (MediaQuery.sizeOf(context).width * 0.32).clamp(
      280.0,
      480.0,
    );
    return PanelFocusScope(
      visible: true,
      restoreFocus: () =>
          _focusOwnership.reclaim(FocusReclaimCause.overlayClosed),
      child: VideoSubtitleJumpPanel(
        key: const ValueKey<String>('web-video-subtitle-jump-panel'),
        controller: _controller,
        onTapCue: (AudioCue cue) => unawaited(_seekMs(cue.startMs, cue: cue)),
        onLookupCue: _handleListLookup,
        hitTester: _listHitTester,
        onCopyCue: _copyCue,
        onFavoriteCue: _toggleFavoriteCue,
        isCueFavorited: _isCueFavorited,
        fontFamily: _appModel.subtitleFontFamily,
        initialAutoScroll: _appModel.prefsRepo.videoSubtitleListAutoScroll,
        onAutoScrollChanged: (bool value) => unawaited(
          _appModel.prefsRepo.setVideoSubtitleListAutoScroll(value),
        ),
        initialTapLookup: _appModel.prefsRepo.videoSubtitleListTapLookup,
        onTapLookupChanged: (bool value) =>
            unawaited(_appModel.prefsRepo.setVideoSubtitleListTapLookup(value)),
        initialShowEffects: _appModel.prefsRepo.videoSubtitleListShowEffects,
        onShowEffectsChanged: (bool value) => unawaited(
          _appModel.prefsRepo.setVideoSubtitleListShowEffects(value),
        ),
        initialFilter: videoSubtitleListFilterFromName(
          _appModel.prefsRepo.videoSubtitleListFilter,
        ),
        onFilterChanged: (VideoSubtitleListFilter value) => unawaited(
          _appModel.prefsRepo.setVideoSubtitleListFilter(value.name),
        ),
        initialFontScaleIndex:
            _appModel.prefsRepo.videoSubtitleListFontScaleIndex,
        onFontScaleIndexChanged: (int value) => unawaited(
          _appModel.prefsRepo.setVideoSubtitleListFontScaleIndex(value),
        ),
        hoverAutoLookupEnabled: ReaderFushiSource.instance.hoverAutoLookup,
        hoverLookupModifier: ReaderFushiSource.instance.hoverLookupModifier,
        onClose: _toggleList,
        colorScheme: cs,
        title: t.video_subtitle_list,
        emptyHint: t.web_video_no_tracks,
        width: panelWidth,
        searchActivators: <ShortcutActivator>[
          for (final InputBinding b
              in _appModel.shortcutRegistry
                  .bindingsFor(ShortcutAction.videoSearchSubtitleList)
                  .keyboardBindings)
            b.toActivator(includeRepeats: false),
        ],
        searchRequests: _searchRequests,
      ),
    );
  }
}

/// 网页视频顶栏动作的平铺形态：[capsule] = M3E 浮动胶囊里的
/// [VideoM3eIconButton]；[titleBar] = Apple 顶栏的 [FushiIconButtonControl] /
/// [FushiPopupMenuButton]。
enum _WebBarForm { capsule, titleBar }
