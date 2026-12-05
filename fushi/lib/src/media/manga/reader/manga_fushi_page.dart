import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/gestures.dart';
import 'package:fushi/src/models/app_model.dart'
    show
        audioControllerProvider,
        audiobookHostProvider,
        dictionaryLookupProvider,
        preferencesRepositoryProvider;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show Consumer, WidgetRef;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart'
    show TtsServices;
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart'
    show openTtsVoiceSettingsPage;
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/manga/manga_module.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_section.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi/src/media/manga/manga_reading_stats.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/media/manga/manga_panel_navigation.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/mihon/manga_page_provider.dart';
import 'package:fushi/src/media/manga/library/manga_adjacent_chapter.dart';
import 'package:fushi/src/media/manga/mihon/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart';
import 'package:fushi/src/media/manga/reader/manga_read_aloud_bar.dart';
import 'package:fushi/src/media/manga/reader/manga_read_aloud_controller.dart';
import 'package:fushi/src/media/manga/reader/manga_lookup_pause.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_playback_driver.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart';
import 'package:fushi/src/media/manga/manga_bubble_focus_js.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart' show MediaItemAppLookup;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarItem;
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart'
    show
        FushiTitleBarColorScope,
        FushiTitleBarColors,
        FushiTitleBarRevealScope,
        fushiTitleBarColorsOn;
import 'package:fushi/src/media/manga/download/manga_download_service.dart'
    show MangaDownloadService;
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_prefetcher.dart';
import 'package:fushi/src/media/manga/reader/page/manga_page_resource_server.dart';
import 'package:fushi/src/media/manga/reader/page/manga_panel_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_progress_recorder.dart';
import 'package:fushi/src/media/manga/reader/page/manga_lookup_mining_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi/src/media/manga/reader/page/manga_fullscreen_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_chrome_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_chrome_layer.dart';
import 'package:fushi/src/media/manga/reader/page/manga_study_session.dart';
import 'package:fushi/src/media/manga/reader/page/manga_bookmarks_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_page_actions_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_webview_bridge.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_jump_history_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_kavita_sync_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_page_curl_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_upscale_glue.dart';
import 'package:fushi/src/media/manga/reader/page/manga_read_aloud_support.dart';
import 'package:fushi/src/media/manga/reader/page/manga_companion_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_controller_lookup_target.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_wiring.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_study_stats.dart';
import 'package:fushi/src/pages/implementations/statistics_center_page.dart';
import 'package:fushi/src/reader/reader_statistics_sheet.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi/src/focus/page_focus_ownership.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent;
import 'package:fushi/src/shortcuts/window_fullscreen_hosts.dart'
    show WindowFullscreenHost;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show InputBinding, MouseBinding;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart'
    show DictionaryPopupInputSpec, dictionaryPopupInputSpecArrowPageTurn;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/media/manga/library/manga_resume_point.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderHeaderAction, ReaderSideSheetSide, showReaderSideSheet;
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/stats/read_unit_ledger.dart';
import 'package:fushi/src/stats/study_clock_run_gate.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show MethodChannelSystemOcr, SystemOcrModelSetup;
import 'package:fushi/src/ocr/system_ocr_setup_dialog.dart'
    show showSystemOcrSetupDialog;
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/webview/webview_menu_dismiss_bridge.dart';
import 'package:fushi/src/media/video/video_exit_flush.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi/src/media/manga/download/online_manga_download_gate.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';

/// 正文 WebView 的 `preventGestureDelay`：iOS 上触摸直接进 WKWebView，不经 Flutter
/// 手势竞技场延后投递（反馈 P2jQzOBBag，原因见 `_buildWebViewSurface`）。页内 JS
/// 的双击 / 长按 / 双指点按判据都按 DOM pointer 事件的时间算，投递必须实时。
/// 守卫：test/media/manga/manga_webview_gesture_policy_test.dart。
const bool kMangaWebViewPreventGestureDelay = true;

/// 漫画阅读器页面（漫画 OCR P1：L5 媒体源路由 / L6 渲染 / L7 查词+制卡）。
///
/// 与 EPUB 的 [ReaderFushiPage]、PDF 的 [ReaderPdfPage] 平行的「第三种书」：mokuro
/// 页图 + 透明 OCR 覆盖层在 WebView 里渲染（文档由 [mangaWindowDocument] 生成），
/// 汇入同一批共享设施：[BaseSourcePageState.searchDictionaryResult]（查词弹窗）、
/// [MangaProgressStore]（每章阅读进度；本地卷是单章作品，章 key [kLocalVolumeChapterKey]）、
/// [StudyClock]（时长 / OCR 字数 / 页数统计，「读过」判据见 [ReadUnitLedger]、
/// 换算见 [mangaStatsForPages]）、[AnkiMiningContext]（制卡，
/// 卡图=当前页图文件路径）。
///
/// 身份统一 `hoshi://book/<bookKey>`（无漫画专属 scheme 特例），关书自动同步天然工作。
/// 存储契约：`p.join(row.extractDir, row.epubPath)` 指向 `manga.json`；页图在
/// `<书目录>/images/<manga.json 里 url 的相对路径>`（url 恒正斜杠，落盘按平台分隔符）。
///
/// 页面拥有专属虚拟域 [kMangaHost]（`manga.local`，与阅读器 `fushi.local` 互异，两个
/// 拦截器绝不混叠），经带路径穿越守卫的拦截器 serve 本地页图。spread 模式窗口化
/// loadData-per-window + translateX 翻页；webtoon 整本单文档竖滚（不窗口化）。
///
/// 选词接线（防串框契约 ERRATA H2/C1）：本页注册**恰好一个**
/// `onTextSelected` Dart handler；全工程唯一的 pointerup 选词监听内嵌在
/// [mangaWindowDocument]（调 `fushiSelection.selectFromPosition(node, 0, 40, x, y)`，
/// 第三参 maxLength 漏传会让扫描 gate 恒假、查词全程哑火），本页绝不再注册第二个。
class MangaFushiPage extends BaseSourcePage {
  const MangaFushiPage({
    super.key,
    required super.item,
    required this.bookKey,
    this.initialChapterIndex,
    this.initialPage,
    this.initialChapterKey,
    this.sourceReview,
    this.ocrEnginesOverride,
    this.lensDisclosureOverride,
    this.systemOcrSetupOverride,
  });

  /// 在线漫画：调用方点名要开的章（下标，见 [mangaReaderOpenChapterIndex]）。null =
  /// 没点名（直接开书），按「重新打开位置」偏好选章。本地卷忽略。
  final int? initialChapterIndex;

  /// 调用方点名的起始页（0 起计，越界钳到末页）；只作用于首次装载——本地卷取代
  /// 书级保存位置，在线章取代该章的章级进度。null = 按保存位置恢复。桌面控制通道
  /// `library open --page` 用它。
  final int? initialPage;

  /// 在线漫画：调用方按章稳定键点名要开的章（书签跳转用，见
  /// `MangaFushiSource.buildLaunchPage`）。优先于 [initialChapterIndex]；章键已不在
  /// 章节列表里时退回「没点名」，并且不再套用 [initialPage]（那一页属于找不到的章）。
  /// 本地卷忽略。
  final String? initialChapterKey;

  /// 进入即整卷识别用的引擎集合（测试缝；生产经 [resolveMangaOcrWizardEngines]）。
  final MangaOcrWizardEngines? ocrEnginesOverride;

  /// Google Lens 上传同意闸门（测试缝；生产是 [ensureGoogleLensDisclosure]）。
  final GoogleLensDisclosureGate? lensDisclosureOverride;

  /// 系统 OCR 引导弹窗查状态 / 下载用的平台口（测试缝；生产是
  /// [MethodChannelSystemOcr]）。
  final SystemOcrModelSetup? systemOcrSetupOverride;

  /// `EpubBooks` 主键（净化后的标题），由 `hoshi://book/<bookKey>` 解析而来。
  ///
  /// 在线书架条目也只带 bookKey：读哪一章由 `sourceMetadata` 的
  /// `currentChapterIndex` 决定，且该章必须已下载（设计稿 2026-09-12 §1），阅读器
  /// 不再有任何在线取图路径。
  final String bookKey;

  /// Immutable card locator. Its position is applied only on the initial load.
  final CardSourceLink? sourceReview;

  @override
  BaseSourcePageState<MangaFushiPage> createState() => _MangaFushiPageState();
}

class _MangaFushiPageState extends BaseSourcePageState<MangaFushiPage>
    with WidgetsBindingObserver
    implements
        MangaPanelNavigatorHost,
        MangaProgressHost,
        MangaPageResourceHost,
        MangaChapterPrefetchHost,
        MangaReaderOcrHost,
        MangaLookupMiningHost,
        MangaReaderInputHost,
        MangaChapterLoaderHost,
        MangaFullscreenHost,
        MangaReaderChromeHost,
        MangaBookmarksHost,
        MangaPageActionsHost,
        MangaWebViewBridgeHost,
        MangaReaderSettingsHost,
        MangaReaderNavigatorHost,
        MangaJumpHistoryHost,
        MangaPageCurlHost,
        MangaKavitaSyncHost,
        MangaUpscaleGlueHost,
        MangaReadAloudPageHost,
        MangaCompanionHost,
        MangaControllerLookupHost {
  InAppWebViewController? _controller;

  @override
  Object? get popupBodyWebViewId => _controller?.getViewId();

  @override
  ModuleId? get lookupHostModule => ModuleId.manga;

  /// BUG-2553：查词弹窗开着时全屏 dismiss barrier 盖在 WebView 之上，barrier 收到的
  /// 是**全局**指针坐标；要转发给覆盖层选字，必须用 WebView 自己的 RenderBox 逆映成
  /// WebView 局部（CSS）坐标——WebView 在页面 Stack 里可能被 chrome/安全区挤过，
  /// 原点 ≠ barrier 原点。挂在死亡守卫 [WebViewDeathGuard] 的重建子树**外面**：
  /// GlobalKey 若挂在重建子树里，重建时元素会被 reparent 复用，WebView 就不是新的了。
  final GlobalKey _webViewHostKey = GlobalKey(debugLabel: 'manga_webview_host');
  double _barrierHoverLastDx = -1;
  double _barrierHoverLastDy = -1;
  EpubBookRow? _bookRow;

  /// 桌面控制通道遥控面（见 [_MangaPageSessionRemote]）。
  late final _MangaPageSessionRemote _sessionRemote = _MangaPageSessionRemote(
    this,
  );

  /// 当前选中的在线章还没下载、在线直读也没成（源不可用 / 取不到页）：正文区显示
  /// 「本章未下载」态（入队 / 选章两个出口），
  /// 顶部 chrome 不显示，返回键照常在。下载服务把这一章下完后自动装载。
  bool _chapterNotDownloaded = false;

  /// 当前章是在线直读（未下载，页经 [OnlineMangaReaderSession] 懒取）。
  ///
  /// 为真时阅读器内一切 OCR 入口 / 自动识别 / 任务接回都关着：设计稿 2026-09-12
  /// §1.2 / §1.3 仍有效，OCR 只对下载完成的章在阅读器外起。
  bool _streamingChapter = false;

  /// 相邻章解析与「预下载下一话」，见 [MangaChapterPrefetcher]。
  late final MangaChapterPrefetcher _chapters = MangaChapterPrefetcher(
    host: this,
  );

  /// P4 写侧收敛：查词 / 制卡计数归属本书（此前漫画漏覆写，全落 '' 汇总桶）。
  /// 口径照抄 EPUB 阅读器（reader_fushi_page 的同名覆写）：[bookKey] 存书身份
  /// （在线阅读的兜底行同样以 widget.bookKey 为身份键），title 恒 raw
  /// （`_bookRow?.title`，统计聚合键不过 display-title 门面）。
  @override
  ({String? bookKey, String? title})? get lookupBookIdentity =>
      (bookKey: widget.bookKey, title: _bookRow?.title);

  /// v82：阅读位置子表键（= **持久化**书行的 `uid`）。与 [_bookRow] 分开存：
  /// 在线阅读无持久行时 [_bookRow] 是现造 uid 的内存兜底行（v81，仅供 UI 元数据），
  /// 那个随机 uid 不在库里、绝不能拿去写 reader_positions（每次会话都变，写了就是
  /// 永远 JOIN 不上的孤儿行）。null = 无持久行/旧行空 uid → 位置读写跳过。
  String? _bookUid;

  /// 书签（按页，复用 Bookmarks 表）。书签归属的书身份是持久书行 uid，与 [_bookUid]
  /// 分开：在线直读章不经本地装载，[_bookUid] 可能一直为 null，但书架条目本身是
  /// 持久行，书签照样能记。
  late final MangaBookmarksController _bookmarks;

  /// `<书目录>/images`（页图根，拦截器/封面解析的穿越守卫边界）。
  String? _imagesDir;
  MangaReaderSession? _pageSession;
  MokuroPayload? _payload;
  bool _loadFailed = false;

  /// AI 分镜导航（检测器、会话缓存、游标、预热、开关订阅），见 [MangaPanelNavigator]。
  late final MangaPanelNavigator _panels;

  /// 界面（chrome）显隐：持久显隐、顶栏形态、悬浮唤出，见
  /// [MangaReaderChromeController]；界面件由 [MangaReaderChromeLayer] 画。
  final MangaReaderChromeController _chrome = MangaReaderChromeController();

  /// 桌面窗口全屏 / 移动端全屏偏好的系统栏沉浸，见 [MangaFullscreenController]。
  late final MangaFullscreenController _fullscreen = MangaFullscreenController(
    host: this,
  );

  /// 每装一次页会话（开书 / 换章）取一个新代次，编进页图 URL
  /// （[mangaImageUrl]）。代次取自进程级计数器而不是每个阅读器各数
  /// 各的：后者每次新开阅读器都从 1 起，退出再开另一卷时代次与上一卷相同。
  int _pageSessionGeneration = 0;
  static int _pageSessionGenerationCounter = 0;

  /// 当前页会话的卷作用域（[mangaPageScope]），随 [_imagesDir] 定。
  String? _pageScope;

  /// 低清页 AI 超分接线（偏好 `aiUpscale` 开着、本地章才有），见 [MangaUpscaleGlue]。
  late final MangaUpscaleGlue _upscale;

  /// WebView 页图服务（拦截 / 自定义 scheme、降采样、超分替换），见
  /// [MangaPageResourceServer]。
  late final MangaPageResourceServer _resources = MangaPageResourceServer(
    host: this,
  );

  /// renderer 死亡处置（救命动作 = 下面 [InAppWebView.onRenderProcessGone] 传了
  /// 非 null 回调，否则 Android 会连坐杀掉整个 app）。
  ///
  /// 抢救三件事，缺一都会在重建后出错：
  /// - `_flushPosition()`：600ms debounce（[_recordProgress]）里还没落盘的页码；
  /// - `_windowGate.abandon()`：renderer 死时若有 `loadData` 在飞，它的 ready 锁
  ///   永远等不到 `onLoadStop`，会挂满 10s 超时再从 `unawaited` 调用点抛未捕获
  ///   异步异常（BUG-1171 同源），并且 `_nav.window.navigating` 会卡 true 让重建后的
  ///   `_loadInitialWindow()` 直接早退成白屏；
  /// - `_controller = null`：报废的 controller 上 `evaluateJavascript` 只会抛。
  ///
  /// 重建安全性：恢复锚是 `_nav.currentSpread` / `_nav.currentFraction`，它们由 JS 的
  /// `onMangaScroll` / `onMangaTurn` 实时更新，永远是**当前真实位置**，不是进入
  /// 本章时的快照 —— 所以重建后 `onWebViewCreated → _loadInitialWindow() →
  /// _markWindowReady()` 把同一个 spread 重新应用回去，不会写回退的进度。
  late final WebViewDeathGuard _webViewDeathGuard = WebViewDeathGuard(
    surface: 'manga_reader',
    flushBeforeRebuild: () async {
      _releaseWebView();
      await _flushPosition();
    },
    afterRebuild: () {
      if (mounted) setState(() {});
    },
  );

  /// WebView 离开组件树时交还它的 controller 与在飞的加载锁（renderer 死亡、
  /// 「本章未下载」、加载失败三条路都走这里）。`_controller` 只在 WebView 挂着时
  /// 非 null：换章重装（[loaderHostAdoptChapter]）据此判断是在现有文档上重装，还是等
  /// 重新挂上的 WebView 由 `onWebViewCreated` 装首窗——拿已销毁的 controller
  /// 去 `loadData` 要么抛、要么空等满 10 秒超时（BUG-2884）。
  void _releaseWebView() {
    _nav.window.release();
    _controller = null;
  }

  /// 正文装不出来（书行缺失 / manga.json 缺失 / 卡片定位页越界 / 书架在线条目开章
  /// 抛错）的唯一落点：先结算离开的旧章（换章失败时屏上还挂着上一章，末页不能漏记），
  /// 再释放 WebView、置失败态。[row] 非空时一并挂上（错误页要书名）。
  void _presentLoadFailure({EpubBookRow? row}) {
    _study.settleLeavingChapter();
    _releaseWebView();
    setState(() {
      if (row != null) _bookRow = row;
      _loadFailed = true;
    });
  }

  /// 整卷 / 直读 OCR（任务观察、边看边识别、Lens 闸门、重排候选），见
  /// [MangaReaderOcrController]。
  late final MangaReaderOcrController _ocr;

  /// Dual-screen companion (claim, snapshot, panel commands); idle while the
  /// companion is not up.
  late final MangaCompanionController _companion;

  /// Controller lookup mode adapter (S6, hold L1 / Select), see
  /// [MangaControllerLookupTarget].
  late final MangaControllerLookupTarget _controllerLookup;

  /// 漫画朗读（页文字等待者、现场合成 / 成品音频会话），见 [MangaReadAloudSupport]。
  late final MangaReadAloudSupport _readAloud;

  /// 落点动作（右键菜单、长按页图、中键跳句），见 [MangaPageActionsController]。
  late final MangaPageActionsController _pageActions;

  /// 正文 WebView 的 JS → Dart 消息分派，见 [MangaWebViewBridge]。
  late final MangaWebViewBridge _webBridge;

  /// 查词与制卡（L7），见 [MangaLookupMiningController]。
  late final MangaLookupMiningController _lookup;

  /// 阅读设置（本章生效偏好、页内开关、设置侧栏与快捷设置），见
  /// [MangaReaderSettingsController]。
  late final MangaReaderSettingsController _settings;

  /// 翻页导航（阅读模式与跨页、位置、翻页队列、跳页、换章）与窗口文档装载，见
  /// [MangaReaderNavigator]。
  late final MangaReaderNavigator _nav;

  /// 跳转记录（返回 / 前进、面板、顶栏图标与滑块刻度），见 [MangaJumpHistoryController]。
  late final MangaJumpHistoryController _jump;

  /// 卷页翻页，见 [MangaPageCurlController]。
  late final MangaPageCurlController _curl;

  /// Kavita 条目的进度同步，见 [MangaKavitaSyncController]。
  late final MangaKavitaSyncController _kavita;

  /// 键盘 / 手柄 / 鼠标 / WebView 键桥 / 音量键的输入解析与分派，以及逐格读状态，
  /// 见 [MangaReaderInputController]。
  late final MangaReaderInputController _input;

  @override
  bool get popupVerticalWriting => _lookup.popupVerticalWriting;

  /// 学习统计会话（阅读时钟 / 计时门 / 开始方式门 / 「读过」账本），见
  /// [MangaStudySession]。
  late final MangaStudySession _study;

  /// 阅读位置的唯一写入者（章级表单一真相源），见 [MangaProgressRecorder]。
  late final MangaProgressRecorder _progress;

  /// 开书 / 换章装载、书架在线条目的「章」上下文与「本章未下载」态的下载监视，
  /// 见 [MangaChapterLoader]。
  late final MangaChapterLoader _loader;

  /// 页内遮挡（非路由，[StudyCoverTracker] 看不见）的唯一喂点：「屏上没有可读正文」
  /// 的两个旗（[_loadFailed] / [_chapterNotDownloaded]）只在 `setState` 里改，所以在
  /// 这里按 [mangaStudyContentAbsent] 对齐一次即覆盖全部写点，不必逐处记得喂门。
  /// 结论没变时 [StudyClockRunGate.setLocallyCovered] 是 no-op。
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _study.setContentAbsent(
      mangaStudyContentAbsent(
        loadFailed: _loadFailed,
        chapterNotDownloaded: _chapterNotDownloaded,
      ),
    );
  }

  // ── MangaProgressHost ───────────────────────────────────────────────

  @override
  bool get progressSuspended => _sourceReviewActive;

  @override
  String? get progressBookUid => _bookUid;

  @override
  String? get progressShelfChapterKey => _loader.shelfChapterKey;

  @override
  bool get progressHasContent => _bookRow != null && _payload != null;

  @override
  bool get progressIsContinuous => _nav.mode.isContinuous;

  @override
  List<MangaSpreadEntry> get progressSpreads => _nav.spreads;

  @override
  int get progressPageCount => _payload?.images.length ?? 0;

  @override
  (int page, double fraction) get progressCurrentPosition =>
      (_nav.currentPage, _nav.currentFraction);

  /// 「末页」是**当前载荷**的末页：本地卷一个载荷就是整本，书架在线条目一个载荷
  /// 只是一章。整本「读完」只在读到阅读顺序上的最后一话时才成立
  /// （[mangaChapterCompletesSeries]，BUG-4356）。
  @override
  bool get progressPayloadEndCompletesBook {
    final OnlineMangaLibraryEntry? shelfEntry = _loader.shelfEntry;
    return shelfEntry == null ||
        mangaChapterCompletesSeries(
          chapters: shelfEntry.chapters,
          chapterIndex: _loader.shelfChapterIndex,
        );
  }

  /// 章进度落库后转发给 Kavita 同步（防抖上报；非 Kavita 条目为空操作）。
  @override
  void onChapterPageSaved(String shelfChapterKey, int page) =>
      _kavita.onChapterPageSaved(shelfChapterKey, page);

  @override
  Future<void> markBookCompleted() => appModel.database
      .markEpubBookCompletedIfUnset(widget.bookKey, DateTime.now());

  @override
  void reportTrackingProgress() =>
      appModel.reportPagedBookTrackingProgress(widget.bookKey);

  @override
  bool get progressAlive => mounted;

  @override
  void followProgressLanding(int page, double fraction) =>
      unawaited(_nav.jumpToPage(page + 1, fraction: fraction));

  /// 漫画正文的键盘焦点节点（本页唯一持有者）。
  final FocusNode _focusNode = FocusNode(debugLabel: 'mangaKeyboard');

  /// 本页键盘焦点的单一所有者：所有回收走它，判据集中在 [_canOwnMangaFocus]。
  ///
  /// 统一前漫画页**一处焦点回收都没有**（视频页 29 处、阅读器页 28 处），而它同样
  /// 把正文交给原生 WebView 渲染——桌面上用户在漫画 WebView 里点/拖一次，OS 焦点
  /// 就归了 WebView2，整页 `autofocus: true` 只在首帧生效、之后再没有任何路径把
  /// 焦点要回来，方向键翻页从此失效且**无自愈**。
  late final PageFocusOwnership _focusOwnership = PageFocusOwnership(
    node: _focusNode,
    canOwn: _canOwnMangaFocus,
  );

  /// 「漫画正文此刻应当持有键盘」的统一判据。
  bool _canOwnMangaFocus(FocusReclaimCause cause) {
    if (!mounted) return false;
    // 任何原因都不能夺走压在本页上面的路由（设置侧边弹窗 / 章节列表 / 看图）的
    // 焦点：设置面板每改一项都会整窗重载 → contentReady，早先只有 appResumed
    // 查这一条，于是焦点被收回正文、面板里的 Esc 与方向键全部失效。词典弹窗是
    // 原生 WebView 而非路由，不受此限。
    final ModalRoute<Object?>? owner = ModalRoute.of(context);
    if (owner != null && !owner.isCurrent) return false;
    switch (cause) {
      // 与阅读器**相反**：阅读器在词典弹窗可见时让位（弹窗自持焦点，BUG-136），
      // 漫画不能让——[mangaInputActionForShortcut] 规定弹窗可见时左右键
      // 仍要「关弹窗并翻页」、Escape 要关弹窗，这些键必须抵达 [MangaReaderInputController.handleKey]。
      // 词典弹窗是纯原生 WebView、没有 Flutter 焦点节点，不主动收回就全部落空。
      case FocusReclaimCause.popupRendered:
        return isDictionaryShown;
      case FocusReclaimCause.gesture:
      case FocusReclaimCause.popupDismissed:
      case FocusReclaimCause.contentReady:
      case FocusReclaimCause.overlayClosed:
      case FocusReclaimCause.surfaceRemounted:
      // 本页顶部 chrome（页码 + 阅读模式切换）是常驻的，不参与焦点遍历，
      // 显隐后重新确认焦点仍在正文即可。
      case FocusReclaimCause.chromeToggled:
        return true;
      // 回前台是全局生命周期回调，本页上方可能压着全屏看图路由 / 对话框；
      // 此时抢焦点会夺走它们的键盘（Never break userspace）。
      case FocusReclaimCause.appResumed:
        return true;
    }
  }

  @override
  void initState() {
    super.initState();
    // 装配点：各子对象共用同一份偏好仓库（经 Provider 取一次，不直取 AppModel）。
    final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
    _ocr = MangaReaderOcrController(
      host: this,
      registry: ref.read(mangaOcrJobRegistryProvider),
      prefs: prefs,
      ocrService: () => ref.read(mangaOcrServiceProvider),
    );
    _panels = MangaPanelNavigator(host: this, prefs: prefs);
    _lookup = MangaLookupMiningController(
      host: this,
      prefs: prefs,
      database: appModelNoUpdate.database,
      panels: _panels,
      matchSearch: ref.read(dictionaryLookupProvider),
    );
    _controllerLookup = MangaControllerLookupTarget(
      host: this,
      navigator: _nav,
      prefs: prefs,
    )..attach();
    _input = MangaReaderInputController(host: this);
    _chrome.addListener(_onChromeChanged);
    _study = MangaStudySession(
      startMode: prefs.readerStudyClockStartMode,
      payload: () => _payload,
      suspended: () => _sourceReviewActive,
    );
    _progress = MangaProgressRecorder(
      host: this,
      database: () => appModelNoUpdate.database,
    );
    _loader = MangaChapterLoader(
      host: this,
      database: appModelNoUpdate.database,
      prefs: prefs,
      libraryService:
          appModelNoUpdate.onlineSourcesHost.onlineMangaLibraryService,
      downloads: () => appModelNoUpdate.mangaDownloadService,
      temporaryDirectory: () => appModelNoUpdate.temporaryDirectory,
      progress: _progress,
      ocr: _ocr,
      bookKey: widget.bookKey,
      initialPage: widget.initialPage,
      initialChapterIndex: widget.initialChapterIndex,
      initialChapterKey: widget.initialChapterKey,
      sourceReview: widget.sourceReview,
    );
    _bookmarks = MangaBookmarksController(
      host: this,
      database: appModelNoUpdate.database,
      chapter: _loader,
    );
    _settings = MangaReaderSettingsController(
      host: this,
      prefs: prefs,
      database: appModelNoUpdate.database,
      fullscreen: _fullscreen,
      ocr: _ocr,
      panels: _panels,
    );
    _nav = MangaReaderNavigator(
      host: this,
      settings: _settings,
      input: _input,
      panels: _panels,
      study: _study,
      progress: _progress,
      chapters: _chapters,
      loader: _loader,
      database: appModelNoUpdate.database,
      prefs: prefs,
      registry: appModelNoUpdate.shortcutRegistry,
      bookKey: widget.bookKey,
    );
    _nav.page.addListener(_onReaderPageChanged);
    _readAloud = MangaReadAloudSupport(
      host: this,
      navigator: _nav,
      settings: _settings,
      ocr: _ocr,
      study: _study,
      prefs: prefs,
      database: appModelNoUpdate.database,
      audioCtrl: ref.read(audioControllerProvider),
      audiobookHost: ref.read(audiobookHostProvider),
      production: appModelNoUpdate,
      bookKey: widget.bookKey,
    );
    _jump = MangaJumpHistoryController(
      host: this,
      navigator: _nav,
      loader: _loader,
      settings: _settings,
      prefs: prefs,
    );
    _curl = MangaPageCurlController(
      host: this,
      navigator: _nav,
      settings: _settings,
    );
    _kavita = MangaKavitaSyncController(
      host: this,
      database: appModelNoUpdate.database,
      prefs: prefs,
      navigator: _nav,
      loader: _loader,
    );
    _upscale = MangaUpscaleGlue(
      host: this,
      settings: _settings,
      navigator: _nav,
    );
    final MediaItem? item = widget.item;
    _companion = MangaCompanionController(
      host: this,
      input: _input,
      navigator: _nav,
      loader: _loader,
      settings: _settings,
      ocr: _ocr,
      jump: _jump,
      readAloud: _readAloud,
      prefs: prefs,
      database: appModelNoUpdate.database,
      bookKey: widget.bookKey,
      itemImageUrl: item?.imageUrl,
      itemCoverOverride: item == null
          ? null
          : () => item
                .getMediaSource(appModel: appModelNoUpdate)
                .resolveOverrideThumbnailFile(
                  appModel: appModelNoUpdate,
                  item: item,
                ),
    );
    _pageActions = MangaPageActionsController(
      host: this,
      database: appModelNoUpdate.database,
      registry: appModelNoUpdate.shortcutRegistry,
      audioProduction: appModelNoUpdate,
      bookKey: widget.bookKey,
    );
    _webBridge = MangaWebViewBridge(
      host: this,
      registry: appModelNoUpdate.shortcutRegistry,
      input: _input,
      chrome: _chrome,
      study: _study,
      actions: _pageActions,
    );
    WidgetsBinding.instance.addObserver(this);
    // 桌面控制通道（`fushi_cli reader ...`）的遥控面；dispose 注销。
    readerSessionRemotes.register(_sessionRemote);
    _fullscreen.attach();
    // 进程退出兜底：把未落盘的页码 + 学习段 flush 掉（与 EPUB/PDF 阅读器同纪律）。
    ExitFlushRegistry.instance.register(_flushForExit);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loader.loadBook());
    // TODO-2936：应用「漫画」媒体类型 / 本书 book 级的 Profile 绑定（与 EPUB/
    // 视频阅读器同范式：非致命、与开书链并行；漫画的 bookKey 就是 Profile 的
    // book 级 entryKey，见 book_format_convert.dart 的身份说明）。
    unawaited(_resolveAndApplyMangaProfile());
  }

  /// 解析并应用 Profile 绑定（逐叶子：作品 > 'manga' 媒体类型 > 语言 > 默认组合）。
  ///
  /// 漫画与 EPUB 共用 `epub_books` 表，语言取该行的 `language` 列。**注意当前它
  /// 对漫画基本恒为 NULL**：`manga_importer` 的插入不带 language（CBZ / 图片包
  /// 没有任何语言声明可读，PDF 也没有稳定的 `dc:language` 对应物），只有用户手动
  /// 指定过的行才有值。通道在此接通，值有没有是数据侧的事——恒 NULL 时语言级整级
  /// 跳过，行为与接通前逐字节一致。
  Future<void> _resolveAndApplyMangaProfile() async {
    String? languageTag;
    try {
      languageTag = (await appModel.database.getEpubBook(
        widget.bookKey,
      ))?.language;
    } catch (e, st) {
      debugPrint('[MangaFushi] 读内容语言失败（非致命，退回媒体类型绑定）: $e\n$st');
    }
    await ref
        .read(profileViewModelProvider.notifier)
        .enterWorkSession(
          owner: this,
          bookUid: widget.bookKey,
          languageTag: languageTag,
          mediaType: ProfileMediaKind.manga,
        );
  }

  SourceReviewSession? _sourceReviewSession;
  bool _reviewContinued = false;
  bool _disposedDuringSourceReview = false;
  bool get _sourceReviewActive =>
      _disposedDuringSourceReview ||
      (_sourceReviewSession?.isReview ??
          (widget.sourceReview != null && !_reviewContinued));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _study.attachRoute(ModalRoute.of(context));
    _companion.syncClaim();
    // 系统「减弱动态效果」/ 墨水屏主题切换要立即传到 WebView（翻页动画降成无）。
    _settings.updateMotionEnabled(
      pageTurnMotionEnabledOf(context, eink: false),
    );
    final SourceReviewSession? session = SourceReviewScope.maybeOf(context);
    if (identical(session, _sourceReviewSession)) return;
    _sourceReviewSession?.removeListener(_onSourceReviewChanged);
    _sourceReviewSession = session;
    session?.addListener(_onSourceReviewChanged);
  }

  void _onSourceReviewChanged() {
    if (!mounted || _sourceReviewActive || _reviewContinued) return;
    _reviewContinued = true;
    _progress.rearmAfterSourceReview();
    _study.resetLedger();
    if (_bookRow != null && _payload != null) {
      _ensureStudyClock();
      _nav.noteVisiblePages();
    }
    unawaited(_continueSourceReading());
    setState(() {});
  }

  /// 来源回看结束、转为正常阅读：把正在看的这一章记成书架的当前章，再落一次进度。两步各自是
  /// 一次导航边界（[guardMangaChapterNavigation]）：章已被源刷新移出章表时选章失败、给提示，
  /// 进度照样落。
  Future<void> _continueSourceReading() async {
    final OnlineMangaLibraryService? service = _loader.shelfService;
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    if (service != null &&
        entry != null &&
        _loader.shelfChapterIndex >= 0 &&
        _loader.shelfChapterIndex < entry.chapters.length) {
      final String chapterKey = entry.chapters[_loader.shelfChapterIndex].key;
      await guardMangaChapterNavigation(
        'continueSourceReading',
        () => service.selectChapter(
          bookKey: widget.bookKey,
          entry: entry,
          chapterKey: chapterKey,
        ),
        mounted: () => mounted,
      );
    }
    await guardMangaChapterNavigation(
      'continueSourceReading.flush',
      _flushPosition,
      mounted: () => mounted,
    );
  }

  @override
  void dispose() {
    _resources.dispose();
    _upscale.dispose();
    _webBridge.dispose();
    _readAloud.dispose();
    // 反馈 kEFPY4cuKZ：离开这部作品 = 撤掉它的作品级配置覆盖层。
    WorkProfileScope.instance.leave(this);
    _curl.dispose();
    // ONNX session 每本书新建一份（模型 9 MB 级），不关就是每开一本书泄漏一份；
    // 还在建的那份落地后由检测器槽自己关掉。
    _panels.dispose();
    readerSessionRemotes.unregister(_sessionRemote);
    _controllerLookup.detach();
    _companion.dispose();
    _disposedDuringSourceReview = _sourceReviewActive;
    _sourceReviewSession?.removeListener(_onSourceReviewChanged);
    _fullscreen.dispose();
    // 交还音量键所有权：必须早于其它拆栈，且无条件执行。
    _input.dispose();
    ExitFlushRegistry.instance.unregister(_flushForExit);
    WidgetsBinding.instance.removeObserver(this);
    // 加载中的窗口必须以明确状态收尾：否则窗口装载会挂满 10s 超时，
    // 再从 unawaited 调用点抛出未捕获异步异常（BUG-1171）。
    _nav.dispose();
    _progress.dispose();
    _loader.dispose();
    _jump.dispose();
    // BUG-2449：这里只是不再观察；整卷 OCR 任务归注册表所有，退出页面照跑。
    _ocr.dispose();
    final MangaReaderSession? pageSession = _pageSession;
    _pageSession = null;
    // 在线 OCR 靠这个会话取页图：任务还在跑就由注册表在任务结束时关。
    if (pageSession != null && !_ocr.ownsSession(pageSession)) {
      unawaited(_closePageSession(pageSession));
    }
    // 崩溃 / 异常拆栈的兜底（正常退出走 onSourcePagePop 的 await 路径）：dispose
    // 是同步的，这里**一笔 DB 写都不许发起**——无人 await 的事务与随后的
    // `db.close()` 互等。关书不是翻走：站着的那页不结算（`ReadUnitLedger` 类文档），
    // detach 只停表，攒下的写和最后的位置一起交给退出汇合点统一 await。
    // 时钟为空 = 本页从没开始计时，整段跳过。
    _study.dispose();
    ExitFlushRegistry.instance.defer(_flushPosition);
    // 异常拆栈兜底（正常退出已在 onSourcePagePop 收掉）：只推已排队的进度，
    // 不 await 网络。
    _kavita.close();
    _chrome
      ..removeListener(_onChromeChanged)
      ..dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onChromeChanged() {
    if (mounted) setState(() {});
  }

  // ── MangaFullscreenHost ──────────────────────────────────────────────

  @override
  bool get fullscreenHostAlive => mounted;

  @override
  void fullscreenHostChanged() => setState(() {});

  Future<void> _closePageSession(MangaReaderSession session) async {
    await session.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 朗读是音频播放，按「画面是否可见」暂停（inactive 不停），与学习计时的
    // 判据不同，不能并进下面的分支。
    _readAloud.onAppLifecycleChanged(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      // 切屏 / 进后台自动暂停阅读计时（BUG-892）：stop 先结算部分窗口再封段落库。
      _study.setLifecycleStopped(true);
      unawaited(_flushPosition());
    } else if (state == AppLifecycleState.resumed) {
      // BUG-892 同款纪律：start() 只重锚 tick 起点并开新段，后台时长不会被计入。
      // 仍被路由盖着时不续表（BUG-3994）。
      _study.setLifecycleStopped(false);
      // OS 层焦点丢失后 Flutter 不保证归还到原节点：切窗回来若不收回，翻页键全死。
      _focusOwnership.reclaim(FocusReclaimCause.appResumed);
    }
  }

  @override
  Future<void> onSourcePagePop() async {
    // 有声漫画退出即停（默认）/ 后台续播（可选），与小说阅读器同一开关。放在第一个
    // await 之前：书架迷你条从首帧就见空会话，不闪播放条（TODO-831）。
    _readAloud.stopAudioUnlessBackground('MangaFushiPage.popStopAudio');
    await _fullscreen.releaseOwnedFullscreen();
    // 关书不是翻走：站着的那页不结算（`ReadUnitLedger` 类文档），只落盘 + 停表。
    // 返回书架的正常路径：await 落盘，保证书架 recency/进度立刻正确。
    await _flushPosition();
    await _study.stop();
    // Kavita：位置已落库并转发，这里限时 flush 后释放（不 await 网络）。
    _kavita.close();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // 旋转/窗口尺寸变化：自动布局可能在单页↔双页间翻转。didChangeMetrics 触发时
    // MediaQuery 可能尚未反映新尺寸，推迟到帧后再解析；只有解析结果真变才重建。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_nav.applySpreadLayoutIfChanged());
    });
  }

  // ── MangaChapterLoaderHost ───────────────────────────────────────────

  @override
  bool get loaderHostAlive => mounted;

  @override
  bool get loaderHostSourceReviewActive => _sourceReviewActive;

  @override
  EpubBookRow? get loaderHostBookRow => _bookRow;

  @override
  MokuroPayload? get loaderHostPayload => _payload;

  @override
  MangaReaderSession? get loaderHostPageSession => _pageSession;

  @override
  bool get loaderHostStreaming => _streamingChapter;

  @override
  bool get loaderHostChapterNotDownloaded => _chapterNotDownloaded;

  @override
  bool get loaderHostSwitchingChapter => _nav.switchingChapter;

  @override
  void loaderHostBookRowLoaded(EpubBookRow row) {
    _bookmarks.bindBook(row.uid);
  }

  @override
  void loaderHostResetForNewVolume() {
    // 锚点是页索引，只对当前这一卷有效。
    _nav.resetForNewVolume();
    // 朗读的页号同理：换章 / 重载正文即停。
    _readAloud.onChapterReset();
  }

  @override
  void loaderHostPresentLoadFailure({EpubBookRow? row}) =>
      _presentLoadFailure(row: row);

  @override
  void loaderHostApplySettings(MangaLoadedSettings settings) {
    final MangaReaderPreferences readerPreferences = settings.readerPreferences;
    _settings.applyLoaded(settings);
    _chrome.floating = settings.chromeFloating;
    _input.applyVolumeKeyPaging(
      readerPreferences.volumeKeys,
      invertDirection: readerPreferences.invertVolumeKeys,
    );
  }

  @override
  Future<void> loaderHostSetFullscreen(bool fullscreen) =>
      _fullscreen.setWindowFullscreen(fullscreen);

  @override
  ({MangaReadingMode mode, List<MangaSpreadEntry> spreads}) loaderHostLayoutFor(
    MokuroPayload payload, {
    required MangaReaderPreferences preferences,
    required bool hasModeOverride,
    String? legacyMode,
  }) {
    final MangaReadingMode mode = mangaResolveReaderMode(
      preferences: preferences,
      payload: payload,
      hasModeOverride: hasModeOverride,
      legacyMode: legacyMode,
    );
    return (mode: mode, spreads: _nav.spreadsFor(payload, mode));
  }

  @override
  void loaderHostBindBookUid(String? bookUid) => _bookUid = bookUid;

  @override
  Future<void> loaderHostAdoptChapter(MangaLoadedChapter chapter) async {
    _ensureStudyClock();
    // 同一 State 内换章 = 页号坐标系重用（新章页号从 0 起）：先结算离开的旧章
    // 末页（翻走即计），再清并集；首次打开是 no-op。
    _study.settleLeavingChapter();
    final MokuroPayload payload = chapter.payload;
    final MangaReaderSession? previousPageSession = _pageSession;
    // 换章：上一章直读识别的页图目录随会话一起关，识别器先停。
    _ocr.beginChapter();
    _pageSession = chapter.pageSession;
    _pageSessionGeneration = ++_pageSessionGenerationCounter;
    _pageScope = mangaPageScope(chapter.imagesDir);
    _upscale.sync(force: true);
    _resources.bindLocalPages(chapter.relativePagePaths);
    if (previousPageSession != null && !_ocr.ownsSession(previousPageSession)) {
      unawaited(previousPageSession.close());
    }
    setState(() {
      _bookRow = chapter.row;
      _imagesDir = chapter.imagesDir;
      _payload = payload;
      _ocr.adoptPayload(payload);
      _nav.adopt(chapter);
      _progress.restoreSaved(
        page: chapter.hasSavedPosition ? chapter.restoredPage : null,
        fraction: chapter.hasSavedPosition ? chapter.restoredFraction : null,
      );
      _chapterNotDownloaded = false;
      _streamingChapter = chapter.streaming;
      _loadFailed = false;
    });
    _panels.reset();
    _panels.prewarm();
    _nav.publishCurrentPage();
    // A chapter switch can land on the same page index (no notifier event).
    _companion.syncClaim();
    _companion.publishNow();
    // 首屏页成为当前单元：开书直接停在恢复位置时不会再有落进度，
    // 翻走时才入账（存档页不预置，续读也计一次）。
    _nav.noteVisiblePages();
    // 本卷的漫画有声正在后台播（退出阅读器继续听、再回来）：接回当宿主。
    _readAloud.attachActiveAudio();
    // 换章 = 同一个 WebView 换正文。首次打开由 onWebViewCreated 装首窗；换章时
    // WebView 一直挂在树上、那条回调不会再来，必须在这里按新 payload 重装窗口
    // 文档——否则屏上留着旧章文档，只有页码 / OCR 层跟着变成新章（跨章后「只有
    // 第一页更新了」）。调用方（换章落末页）随后在新文档上 translate，所以要 await。
    if (_controller != null) await _nav.window.load();
    if (!mounted) return;
    _ocr.onChapterPresented(
      row: chapter.row,
      payload: payload,
      streaming: chapter.streaming,
    );
  }

  @override
  void loaderHostShelfChapterSelected() => _nav.shelfChapterSelected();

  @override
  Future<int?> loaderHostAttachKavita(
    EpubBookRow row,
    OnlineMangaLibraryEntry entry,
    OnlineMangaChapter chapter,
  ) => _kavita.attach(row, entry, chapter);

  @override
  void loaderHostNoteKavitaLanding(int? page) => _kavita.noteLanding(page);

  @override
  void loaderHostPresentNotDownloaded(EpubBookRow row) {
    _ocr.detachVolumeObserver();
    // 换章 = 翻走旧章末页：下面 `_payload` 置空前先结算（见 [MangaStudySession.settleLeavingChapter]）。
    _study.settleLeavingChapter();
    _releaseWebView();
    setState(() {
      _bookRow = row;
      // 换章直读失败时这里还挂着旧章正文：清掉，免得旧页码被当成新章进度落库。
      _payload = null;
      _readAloud.onChapterReset();
      _ocr.clearChapterFlags();
      _chapterNotDownloaded = true;
    });
  }

  @override
  void loaderHostPatchPayload(MokuroPayload payload) => _payload = payload;

  // ── MangaReaderSettingsHost ──────────────────────────────────────────

  @override
  bool get settingsHostAlive => mounted;

  @override
  BuildContext get settingsHostContext => context;

  @override
  EpubBookRow? get settingsHostBookRow => _bookRow;

  @override
  MokuroPayload? get settingsHostPayload => _payload;

  @override
  MangaReadingMode get settingsHostMode => _nav.mode;

  @override
  Future<Object?>? settingsHostEvaluateJavascript(String source) =>
      _controller?.evaluateJavascript(source: source);

  @override
  void settingsHostChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget settingsHostOcrSettings() => Consumer(
    builder: (BuildContext context, WidgetRef ocrRef, Widget? child) =>
        wiredMangaOcrSettingsSection(
          ocrRef,
          presentation: MangaOcrSettingsPresentation.readerPanel,
          onEngineChanged: () => unawaited(_ocr.maybeStartVolume()),
        ),
  );

  @override
  MangaControlLayout settingsHostControlLayoutFor({required bool compact}) =>
      appModel.mangaControlLayoutFor(compact: compact);

  @override
  Future<void> settingsHostSetControlLayoutFor({
    required bool compact,
    required MangaControlLayout layout,
  }) => appModel.setMangaControlLayoutFor(compact: compact, layout: layout);

  @override
  bool settingsHostRelayout(
    MangaReadingMode nextMode, {
    required bool spreadOffsetChanged,
  }) => _nav.relayoutForPreferences(
    nextMode,
    spreadOffsetChanged: spreadOffsetChanged,
  );

  @override
  void settingsHostPreferencesApplied(MangaReaderPreferences preferences) {
    _input.applyVolumeKeyPaging(
      preferences.volumeKeys,
      invertDirection: preferences.invertVolumeKeys,
    );
    _upscale.sync();
  }

  @override
  Future<void> settingsHostReloadAfterPreferences({required bool relayout}) =>
      _nav.reloadAfterPreferences(relayout: relayout);

  @override
  Future<void> settingsHostSpreadPreferenceChanged() =>
      _nav.spreadPreferenceChanged();

  @override
  void settingsHostAnchorSpreadShift() => _nav.anchorSpreadShiftAtCurrentPage();

  @override
  Future<void> settingsHostReloadDocument() => _nav.window.load();

  @override
  bool get settingsHostKeepScreenAwake =>
      ReaderFushiSource.instance.keepScreenAwake;

  @override
  Future<void> settingsHostSetKeepScreenAwake(bool value) =>
      ReaderFushiSource.instance.setKeepScreenAwake(value);

  // ── MangaReaderNavigatorHost ─────────────────────────────────────────

  @override
  bool get navHostAlive => mounted;

  @override
  BuildContext get navHostContext => context;

  @override
  InAppWebViewController? get navHostWebView => _controller;

  @override
  MokuroPayload? get navHostPayload => _payload;

  @override
  String? get navHostImagesDir => _imagesDir;

  @override
  MangaReaderSession? get navHostPageSession => _pageSession;

  @override
  int get navHostPageSessionGeneration => _pageSessionGeneration;

  @override
  String? get navHostPageScope => _pageScope;

  @override
  EpubBookRow? get navHostBookRow => _bookRow;

  @override
  bool get navHostChapterNotDownloaded => _chapterNotDownloaded;

  @override
  bool get navHostSourceReviewActive => _sourceReviewActive;

  @override
  void navHostChanged() {
    if (mounted) setState(() {});
  }

  @override
  String? navHostUpscaleTag(int page) => _upscale.tagIfCached(page);

  @override
  void navHostUpscaleAround(int page) => _upscale.around(page);

  @override
  void navHostUpscaleAfterOcrChange(int page) => _upscale.afterOcrChange(page);

  @override
  String get navHostReadAloudReapplyJs => _readAloud.reapplyJs;

  @override
  bool get navHostCurlEnabled => _curl.enabled;

  @override
  Future<void> navHostCurlTurn({required bool forward}) =>
      _curl.turn(forward: forward);

  @override
  void navHostRecordJumpDeparture({
    required JumpSource source,
    int? targetPage,
  }) => _jump.recordDeparture(source: source, targetPage: targetPage);

  // ── 跳转记录 / 卷页 / Kavita / 超分 宿主口 ─────────────────────────────

  @override
  bool get jumpHostAlive => mounted;

  @override
  BuildContext get jumpHostContext => context;

  @override
  MokuroPayload? get jumpHostPayload => _payload;

  @override
  bool get jumpHostChapterNotDownloaded => _chapterNotDownloaded;

  @override
  bool get jumpHostChromeActionsEnabled =>
      _chrome.actionsEnabled(contentReady: _chromeContentReady);

  @override
  void jumpHostChanged() => setState(() {});

  @override
  bool get curlHostAlive => mounted;

  @override
  InAppWebViewController? get curlHostWebView => _controller;

  @override
  void curlHostReclaimFocusForGesture() =>
      _focusOwnership.reclaim(FocusReclaimCause.gesture);

  @override
  bool get kavitaHostAlive => mounted;

  @override
  BuildContext get kavitaHostContext => context;

  @override
  bool get kavitaHostSourceReviewActive => _sourceReviewActive;

  @override
  MokuroPayload? get kavitaHostPayload => _payload;

  @override
  bool get upscaleHostAlive => mounted;

  @override
  MangaReaderSession? get upscaleHostPageSession => _pageSession;

  @override
  int get upscaleHostPageSessionGeneration => _pageSessionGeneration;

  @override
  String? get upscaleHostPageScope => _pageScope;

  @override
  MokuroPayload? get upscaleHostPayload => _payload;

  @override
  InAppWebViewController? get upscaleHostWebView => _controller;

  @override
  bool get readAloudHostAlive => mounted;

  @override
  BuildContext get readAloudHostContext => context;

  @override
  MokuroPayload? get readAloudHostPayload => _payload;

  @override
  MangaReaderSession? get readAloudHostPageSession => _pageSession;

  @override
  bool get readAloudHostChapterNotDownloaded => _chapterNotDownloaded;

  @override
  bool get readAloudHostStreamingChapter => _streamingChapter;

  @override
  InAppWebViewController? get readAloudHostWebView => _controller;

  @override
  void readAloudHostChanged() {
    if (mounted) setState(() {});
  }

  @override
  String? readAloudHostOverrideTitle(String bookKey) =>
      ReaderFushiSource.instance.overrideTitleForBookKey(bookKey);

  @override
  bool get readAloudHostPauseOnLookup =>
      ReaderFushiSource.instance.pauseOnLookup;

  @override
  bool get readAloudHostRestartSentenceAfterLookup =>
      ReaderFushiSource.instance.restartSentenceAfterLookup;

  @override
  Future<void> readAloudHostOpenTtsVoiceSettings(TtsServices tts) =>
      openTtsVoiceSettingsPage(context, tts);

  @override
  bool get companionHostAlive => mounted;

  @override
  Route<Object?>? get companionHostRoute => ModalRoute.of(context);

  @override
  EpubBookRow? get companionHostBookRow => _bookRow;

  @override
  MokuroPayload? get companionHostPayload => _payload;

  @override
  String? get companionHostImagesDir => _imagesDir;

  @override
  int get companionHostPageSessionGeneration => _pageSessionGeneration;

  @override
  void companionHostCountLookup() => recordCompanionLookup();

  @override
  MangaOcrWizardEngines companionHostOcrEngines() => ocrHostEngines();

  @override
  Future<bool> companionHostConfirmLensUpload() => ocrHostConfirmLensUpload();

  @override
  bool get controllerLookupHostAlive => mounted;

  @override
  BuildContext get controllerLookupHostContext => context;

  @override
  MokuroPayload? get controllerLookupHostPayload => _payload;

  @override
  InAppWebViewController? get controllerLookupHostWebView => _controller;

  @override
  void navHostNotePageTurn() => appModel.einkFullRefresh.notePageTurn();

  @override
  void navHostContentReady() =>
      _focusOwnership.reclaim(FocusReclaimCause.contentReady);

  @override
  String get navHostHoverLookupKeyFlag =>
      ReaderFushiSource.instance.hoverLookupModifier.jsEventFlag;

  // ── MangaPageResourceHost ────────────────────────────────────────────

  @override
  MangaReaderSession? get resourcePageSession => _pageSession;

  @override
  String? get resourceImagesDir => _imagesDir;

  @override
  List<MokuroImage>? get resourcePageImages => _payload?.images;

  @override
  int get resourceSessionGeneration => _pageSessionGeneration;

  /// URL 上的 `sr=` 标签对应的结果文件（没有 / 被淘汰 / 超分已关返回 null）。
  @override
  String? upscaleCachedPath(int page, String tag) =>
      _upscale.cachedPath(page, tag);

  /// 拦截器看到本页以 [fitWidth] 的显示宽度被请求：显示得比原图大才值得超分。
  @override
  void noteUpscaleDemand(
    int page,
    int? fitWidth,
    Future<Uint8List> Function() loadSource,
  ) => _upscale.noteDemand(page, fitWidth, loadSource);

  /// [pageIndex] 是否属于屏上的当前跨页（条漫里每个跨页单元就是一页）。
  @override
  bool resourcePageOnScreen(int pageIndex) => _nav.isPageOnScreen(pageIndex);

  /// 桌面自绘顶栏该跟的颜色＝本页最顶上一排像素。2026-10 重设计后顶栏是离页顶
  /// [kMangaChromeTopGap] 的浮动胶囊，最顶一排恒是页面底色——除非回看横幅在顶
  /// （固定态顶栏收起时它贴页顶）。
  FushiTitleBarColors _desktopTitleBarColors(BuildContext context) {
    final Color background = _settings.backgroundColor(context);
    // 固定态顶栏可见时横幅贴在让出的区域下沿，最顶一排仍是底色；其余情况横幅
    // 贴页顶（悬浮胶囊浮在它上面、不占最顶一排）。
    if (_sourceReviewSession != null && _chrome.topInset(context) == 0) {
      final ColorScheme scheme = Theme.of(context).colorScheme;
      return (
        background: scheme.secondaryContainer,
        foreground: scheme.onSecondaryContainer,
      );
    }
    return fushiTitleBarColorsOn(background);
  }

  // ── 翻页导航 ─────────────────────────────────────────────────────────

  @override
  bool get panelHostAlive => mounted;

  @override
  bool get panelHostIsWebtoon => _nav.mode.isWebtoon;

  @override
  MangaReaderSession? get panelHostSession => _pageSession;

  @override
  List<MangaSpreadEntry> get panelHostSpreads => _nav.spreads;

  @override
  int get panelHostCurrentSpread => _nav.currentSpread;

  @override
  String get panelHostSpreadDirection => _settings.spreadDirection;

  @override
  Future<void> focusPanel(int pageIndex, PanelRect panel) async {
    await _controller?.evaluateJavascript(
      source: mangaFocusPanelJavascript(pageIndex, panel),
    );
    if (mounted) setState(() {});
  }

  // ── MangaChapterPrefetchHost ─────────────────────────────────────────

  @override
  bool get prefetchHostAlive => mounted;

  @override
  OnlineMangaLibraryEntry? get prefetchShelfEntry => _loader.shelfEntry;

  @override
  int get prefetchChapterIndex => _loader.shelfChapterIndex;

  @override
  EpubBookRow? get prefetchBookRow => _bookRow;

  @override
  MangaReaderPreferences get prefetchPreferences => _settings.preferences;

  @override
  int get prefetchCurrentPage => _nav.currentPage;

  @override
  int get prefetchPageCount => _payload?.images.length ?? 0;

  @override
  bool get prefetchBlocked =>
      _chapterNotDownloaded ||
      _streamingChapter ||
      _nav.switchingChapter ||
      _sourceReviewActive;

  @override
  FushiDatabase get prefetchDatabase => appModel.database;

  @override
  MangaDownloadService get prefetchDownloads => appModel.mangaDownloadService;

  @override
  ShortcutSurface? get dictionaryPopupInputSurface => ShortcutSurface.manga;

  /// 漫画在弹窗可见时**仍要**处理翻页与关词典：左右键关弹窗并翻页、关词典键只关
  /// 弹窗。旧桥把这三个键硬编码成 `ArrowLeft/ArrowRight/Escape`，用户改键后弹窗
  /// 持焦的路径仍按老键位响应；现在 token 表由注册表当前绑定导出，改键自动跟随。
  @override
  Set<ShortcutAction> get dictionaryPopupForwardedActions =>
      const <ShortcutAction>{
        ShortcutAction.mangaPageForward,
        ShortcutAction.mangaPageBackward,
        ShortcutAction.mangaDismissDict,
        // 「返回上一级」（默认 Esc）：弹窗持焦时也要能关弹窗。它在 universal scope，
        // [resolveDictionaryPopupInputToken] 会在 manga 未命中后回落到 universal。
        ShortcutAction.globalBack,
        ShortcutAction.globalToggleFullscreen,
      };

  static const Set<ShortcutAction> _kPopupPageTurnActions = <ShortcutAction>{
    ShortcutAction.mangaPageForward,
    ShortcutAction.mangaPageBackward,
  };

  /// 弹窗持焦时交回宿主的键：翻页动作**只交回裸 ← / →**（BUG-5364，与小说同一套
  /// [withPopupArrowPageTurnKeys]）。翻页动作的其余键位（PageDown / ↓ / ↑ / 空格）
  /// 留给弹窗滚动释义——此前整组翻页键位都被截走，弹窗里这些键一按就关弹窗翻页。
  /// 鼠标翻页键照旧交回（[dictionaryPopupForwardedActions] 仍含翻页动作，鼠标那条
  /// 落地判据不变）。
  @override
  DictionaryPopupInputSpec get dictionaryPopupInputSpec =>
      dictionaryPopupInputSpecArrowPageTurn(
        registry: appModel.shortcutRegistry,
        surface: ShortcutSurface.manga,
        forwardedActions: dictionaryPopupForwardedActions,
        pageTurnActions: _kPopupPageTurnActions,
      );

  @override
  bool onDictionaryPopupInputToken(String token) {
    // 鼠标 token 不参与「跨页方向校正」（那是方向键专属语义），交回基类按注册表
    // 动作直接执行（关词典）。
    if (MouseBinding.deserialize(token) != null) {
      return super.onDictionaryPopupInputToken(token);
    }
    return _input.handleBridgeToken(token);
  }

  /// 词典弹窗渲染完成（指针唤出路径）：把 Flutter 焦点收回正文。
  ///
  /// 弹窗是纯原生 WebView，指针唤出它时 OS 焦点落在弹窗上。漫画在弹窗可见时
  /// **仍要**处理左右键（关弹窗并翻页）与 Escape（关弹窗），不收回这些键就全部
  /// 落空——弹窗层的宿主按键转发（`onHostInputToken` / `dictionaryPopupKeyToken`）
  /// 只覆盖弹窗自己收到的键，覆盖不了「焦点悬空」的情况。
  @override
  void onDictionaryPopupRendered(int index) {
    super.onDictionaryPopupRendered(index);
    _settings.setLookupOpen(true);
    _focusOwnership.reclaim(FocusReclaimCause.popupRendered);
  }

  /// 查词会按住朗读 / 漫画有声（[MangaReadAloudSupport.lookupOpened]）：制卡后
  /// 「关闭弹窗、不续播」先撤掉那份标记，随后 [onAllPopupsDismissed] 就不恢复播放。
  @override
  void dropLookupPauseMark() => _readAloud.dropLookupPauseMark();

  /// 整条查词弹窗栈关闭：键盘所有权无条件回到正文，否则用户被困死（收不到任何键）。
  /// BUG-2554：同时清掉覆盖层里的被查词高亮（fire-and-forget，半销毁 WebView 上
  /// eval 抛也不能阻断焦点归还）。
  @override
  void onAllPopupsDismissed() {
    super.onAllPopupsDismissed();
    _settings.setLookupOpen(false);
    _readAloud.lookupClosed(MangaLookupSource.page, resume: true);
    _focusOwnership.reclaim(FocusReclaimCause.popupDismissed);
    unawaited(_lookup.clearHighlight());
  }

  @override
  void onDismissBarrierPointerSignal(PointerSignalEvent event) =>
      _input.handleBarrierPointerSignal(event);

  /// 读者翻页：在跑的整卷任务改道到这页。起点只在开跑时定一次，而手机上本地
  /// 模型一页几十秒、读者翻得比识别快，不改道的话翻到的页永远还没轮到，体感就是
  /// 「要等整卷识别完才能查词」。
  void _onReaderPageChanged() {
    final int page = _nav.page.value;
    _ocr.onReaderPageChanged(page);
    _companion.publishNow();
    _controllerLookup.onPageChanged();
    _readAloud.onPageChanged(page);
  }

  // ── MangaReaderInputHost ─────────────────────────────────────────────

  @override
  bool get inputHostAlive => mounted;

  @override
  FushiShortcutRegistry get inputHostRegistry => appModel.shortcutRegistry;

  @override
  bool get inputHostReverseArrowPageTurn =>
      appModel.prefsRepo.mangaReverseArrowPageTurn;

  @override
  bool get inputHostRtl => _settings.spreadDirection == 'rtl';

  @override
  MangaReadingMode get inputHostMode => _nav.mode;

  @override
  bool get inputHostDictionaryShown => isDictionaryShown;

  @override
  void inputHostClearDictionary() => clearDictionaryResult();

  @override
  bool get inputHostReadAloudActive => _readAloud.active;

  @override
  bool get inputHostTurnInFlight => _nav.turnInFlight;

  @override
  Duration get inputHostTurnAnimation => _settings.turnAnimation;

  @override
  bool get inputHostSourceReviewActive => _sourceReviewActive;

  @override
  Future<Object?>? inputHostEvaluateJavascript(String source) =>
      _controller?.evaluateJavascript(source: source);

  @override
  void inputHostChanged() {
    if (mounted) setState(() {});
  }

  @override
  void inputHostTouchStudy() => _study.touch();

  @override
  void inputHostToggleFullscreen() =>
      unawaited(_fullscreen.toggleWindowFullscreen());

  @override
  void inputHostToggleChrome() => _chrome.toggleVisible();

  @override
  void inputHostOpenStatistics() => unawaited(_openMangaStatistics());

  @override
  void inputHostToggleStudyClock() => _toggleStudyClockManualPause();

  @override
  void inputHostToggleBookmark() => unawaited(_bookmarks.toggleHere());

  @override
  void inputHostReadAloudShortcut(MangaReaderInputAction action) =>
      _readAloud.onShortcut(action);

  @override
  void inputHostExit() => unawaited(Navigator.of(context).maybePop());

  @override
  void inputHostTurn({required bool forward}) =>
      unawaited(_nav.step(forward: forward));

  // ── MangaReaderOcrHost ───────────────────────────────────────────────

  @override
  bool get ocrHostAlive => mounted;

  @override
  String get ocrHostBookKey => widget.bookKey;

  @override
  EpubBookRow? get ocrHostBookRow => _bookRow;

  @override
  MokuroPayload? get ocrHostPayload => _payload;

  @override
  MangaReaderSession? get ocrHostPageSession => _pageSession;

  @override
  int get ocrHostCurrentPage => _nav.currentPage;

  @override
  bool get ocrHostStreamingChapter => _streamingChapter;

  @override
  bool get ocrHostChapterNotDownloaded => _chapterNotDownloaded;

  @override
  bool get ocrHostLoadFailed => _loadFailed;

  @override
  bool get ocrHostSourceReviewActive => _sourceReviewActive;

  @override
  String get ocrHostVolumeTitle => _loader.volumeDisplayTitle;

  @override
  String get ocrHostTrigger => _settings.preferences.ocrTrigger;

  @override
  MangaOcrWizardEngines ocrHostEngines() =>
      widget.ocrEnginesOverride ??
      resolveMangaOcrWizardEngines(context: context, db: appModel.database);

  @override
  Future<bool> ocrHostConfirmLensUpload() =>
      (widget.lensDisclosureOverride ?? ensureGoogleLensDisclosure)(context);

  @override
  Future<MangaOcrBackgroundJob?> ocrHostOpenRerunWizard(
    EpubBookRow row,
    int startPage,
  ) => MangaModule.openBookOcr(
    context: context,
    db: appModel.database,
    book: row,
    startPage: startPage,
    onlyMissing: false,
  );

  @override
  void ocrHostShowSystemOcrSetup() {
    unawaited(
      showSystemOcrSetupDialog(
        context,
        language: appModel.prefsRepo.mangaOcrLensLanguage,
        setup: widget.systemOcrSetupOverride ?? const MethodChannelSystemOcr(),
      ),
    );
  }

  @override
  void ocrHostApplyPayload(MokuroPayload payload) {
    setState(() => _payload = payload);
  }

  @override
  Future<void> ocrHostReplacePageOverlay(int pageIndex, MokuroImage page) =>
      _nav.window.replacePageOcrOverlay(pageIndex, page);

  @override
  Set<int> ocrHostLoadedPageIndices() => _nav.window.loadedPageIndices();

  @override
  void ocrHostChanged() {
    if (mounted) setState(() {});
  }

  @override
  void ocrHostPageRecognized() => _companion.publishNow();

  @override
  Iterable<int> get ocrPendingTextPages => _readAloud.waitingPages;

  @override
  void ocrPageTextArrived(int pageIndex, MokuroImage page) =>
      _readAloud.pageTextArrived(pageIndex, page);

  @override
  void ocrPageTextFailed(int pageIndex) => _readAloud.pageTextFailed(pageIndex);

  @override
  void ocrPageTextUnavailable(MangaPageTextUnavailableReason reason) =>
      _readAloud.failWaiters(reason);

  @override
  void ocrPageTextSourcesChanged() => _readAloud.settleOrphanWaiters();

  @override
  void ocrVolumeTextSettled(MokuroPayload payload) =>
      _readAloud.volumeSettled(payload);

  @override
  void ocrVolumeTextRecovered() => _readAloud.recheckAudioAgainstOcr();

  // ── 查词（L7）────────────────────────────────────────────────────────

  /// 处理 OCR 文字命中后的选词 payload：查词与制卡上下文由
  /// [MangaLookupMiningController.processSelection] 处理，这里只接手柄查词模式。
  ///
  /// [controllerLookup] 是手柄查词模式盖在 payload 上的令牌（点按 / 悬停为 null）：
  /// 认领到对应请求时，查询词截到它的右端上限，查完把高亮长度（无结果 / 去了副屏
  /// = 0）交回给模式。
  Future<void> processMangaSelection(
    ReaderSelectionData data, {
    Object? controllerLookup,
  }) async {
    final MangaControllerLookupRequest? request = _controllerLookup.takeRequest(
      controllerLookup,
    );
    int matched = 0;
    try {
      matched = await _lookup.processSelection(
        data,
        maxQueryGraphemes: request?.maxGraphemes,
        measureMatch: request != null,
      );
    } finally {
      request?.complete(matched);
    }
  }

  // ── 制卡（L7）：BaseSourcePageState 契约，一行转发 ─────────────────────

  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) => _lookup.buildAdvancedMiningSections();

  @override
  Future<MinePopupResult> onMineFromPopup(Map<String, String> fields) =>
      _lookup.mine(fields);

  @override
  Future<MinePopupResult> onMinedCardActionFromPopup(
    Map<String, String> fields, {
    bool openChooser = false,
  }) => _sourceReviewSession != null
      ? _lookup.mine(fields)
      : super.onMinedCardActionFromPopup(fields, openChooser: openChooser);

  @override
  Future<MinePopupResult> onUpdateFromPopup(
    int noteId,
    Map<String, String> fields,
  ) => _lookup.mine(fields, overwriteNoteId: noteId);

  // ── MangaLookupMiningHost ────────────────────────────────────────────

  @override
  bool get lookupHostAlive => mounted;

  @override
  String get lookupHostBookKey => widget.bookKey;

  @override
  MokuroPayload? get lookupHostPayload => _payload;

  @override
  String? get lookupHostImagesDir => _imagesDir;

  @override
  MangaReaderSession? get lookupHostPageSession => _pageSession;

  @override
  String? get lookupHostChapterKey => _loader.shelfChapterKey;

  @override
  int get lookupHostCurrentPage => _nav.currentPage;

  @override
  String? get lookupHostCurrentPageImagePath => _nav.currentPageImagePath;

  @override
  Future<File?> lookupHostCurrentPageFile() => _nav.currentPageFile();

  @override
  bool get lookupHostStreamingChapter => _streamingChapter;

  @override
  String? get lookupHostBookUid => _bookUid;

  @override
  String? get lookupHostBookTitle => _bookRow?.title;

  @override
  SourceReviewSession? get lookupHostReviewSession => _sourceReviewSession;

  @override
  BaseAnkiRepository get lookupHostAnkiRepository =>
      ref.read(ankiRepositoryProvider);

  @override
  Size get lookupHostScreenSize => MediaQuery.of(context).size;

  @override
  double get lookupHostChromeTopInset => _chrome.topInset(context);

  @override
  InAppWebViewController? get lookupHostWebView => _controller;

  @override
  void lookupHostSetCurrentSentence(String sentence) {
    appModel.currentMediaSource?.setCurrentSentence(
      selection: FushiTextSelection(text: sentence),
    );
  }

  @override
  void lookupHostNoteSentence(MangaLookupSentence? sentence) =>
      _readAloud.noteLookupSentence(sentence);

  @override
  void lookupHostOpenedOnPage() =>
      _readAloud.lookupOpened(MangaLookupSource.page);

  @override
  double? get lookupHostReadAloudVolume {
    final MangaAudioPlaybackDriver? audio = _readAloud.audio;
    return audio != null && !audio.isDisposed && audio.bookKey == widget.bookKey
        ? audio.volume
        : null;
  }

  /// v92：建好并启动本页唯一的阅读时钟（幂等，回看态不建），见
  /// [MangaStudySession.ensureClock]。
  void _ensureStudyClock() {
    _study.ensureClock(
      database: appModel.database,
      mediaKey: widget.bookKey,
      title: _bookRow?.title ?? widget.bookKey,
      format: BookFormat.manga.dbValue,
      idleTimeout: appModel.prefsRepo.readingIdleTimeout,
      prefs: appModelNoUpdate.prefsRepo,
    );
  }

  /// 进程退出 / 退后台的统一 flush（[ExitFlushRegistry]）：只落位置。退出不是翻走，
  /// 站着的那页不结算（`ReadUnitLedger` 类文档）；学习段由时钟 stop / detach 写穿。
  Future<void> _flushForExit() async {
    await _flushPosition();
  }

  /// 落盘：未写的位置（[MangaProgressRecorder.flush]）+ 学习段部分窗口
  /// （[MangaStudySession.flush]，不停表）。
  Future<void> _flushPosition() async {
    await _progress.flush();
    await _study.flush();
  }

  /// 集成测试探针：在正文 WebView 里跑一段脚本（BUG-2813 点字命中取证）。
  @visibleForTesting
  Future<Object?> debugEvaluateJavascript(String source) async =>
      _controller?.evaluateJavascript(source: source);

  /// 集成测试探针：经 DevTools 协议给正文 WebView 投真实输入（`Input.dispatchMouseEvent`
  /// 走 Chromium 的输入管线，页面收到的是真 pointer 事件，不是脚本合成的）。
  @visibleForTesting
  Future<Object?> debugCallDevToolsProtocolMethod(
    String method,
    Map<String, dynamic> parameters,
  ) async => _controller?.callDevToolsProtocolMethod(
    methodName: method,
    parameters: parameters,
  );

  /// 集成测试取证：抓取正文 WebView 的实际渲染像素。
  @visibleForTesting
  Future<Uint8List?> debugCaptureWebView() async =>
      _controller?.takeScreenshot();

  @visibleForTesting
  Future<Object?> debugReaderDomSnapshot() async =>
      _controller?.evaluateJavascript(
        source: """
    JSON.stringify({
      filter: document.querySelector('.manga-source img') ? getComputedStyle(document.querySelector('.manga-source img')).filter : null,
      direction: document.querySelector('.manga-spread') ? getComputedStyle(document.querySelector('.manga-spread')).direction : null,
      page: document.querySelector('.manga-page')?.getAttribute('data-page'),
      source: document.querySelector('.manga-source')?.style.transform
    })
  """,
      );

  /// 播放卡按钮提示里括注的快捷键（`暂停 (K)`）：桌面才挂，取各动作的第一个键盘
  /// 绑定，跟着用户在快捷键设置里的改动走。
  MangaPlaybackKeyHints get _readAloudKeyHints {
    String? keyOf(ShortcutAction action) {
      if (!isDesktopPlatform) return null;
      final List<InputBinding> keys = appModel.shortcutRegistry
          .bindingsFor(action)
          .keyboardBindings;
      return keys.isEmpty ? null : keys.first.displayLabel;
    }

    return MangaPlaybackKeyHints(
      playPause: keyOf(ShortcutAction.mangaAudioPlayPause),
      previous: keyOf(ShortcutAction.mangaAudioPreviousLine),
      next: keyOf(ShortcutAction.mangaAudioNextLine),
    );
  }

  // ── UI ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // 漫画页是**窗口全屏的合法宿主**之一：全屏键（默认 F11）只在小说 / 漫画 / 视频里
    // 能进入全屏，靠的就是下面那层 [WindowFullscreenHost] 声明。用局部变量而不是把
    // 整棵树往里缩一级，纯粹是为了不给这个文件制造一次全量重缩进的 diff。
    final Widget page = PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) async {
        if (didPop) return;
        // Cache the navigator before either async cleanup step; this callback
        // must not read BuildContext after an await.
        final NavigatorState navigator = Navigator.of(context);
        // Fullscreen is a presentation layer above the reader route. Back/Esc
        // leaves that layer first and keeps the current WebView/page intact.
        if (await _fullscreen.exitOwnedFullscreenBeforePop()) return;
        if (!mounted) return;
        // 上面那次 await 期间外部导航（长按图标快捷方式 / 卡片来源回跳）可能已经
        // 经 closeActive 收页；也可能连按两次返回。退出流程只许跑一遍。
        if (!claimSourceExit()) return;
        // BUG-2119 口径（视频页 / 小说页 / PDF 页同此）：**退出不等落库**。
        // onWillPop 是位置 flush + closeMedia 两笔 drift 写，而一条 SQLITE_BUSY 后
        // 未 reset 的写语句能让整条连接上每次 COMMIT 都抛错（2026-09-04 真机）；
        // 旧写法 `await onWillPop(); navigator.pop();` 一旦挂在那个 await 上就再也
        // pop 不了：`canPop: false` 已经关掉了 iOS 的侧滑返回，iOS 又没有系统返回
        // 键，页内的返回按钮按下去也没反应，用户只能杀进程重开。
        exitAfterPersist(
          persist: onWillPop,
          exit: () => navigator.pop(),
          onPersistError: (Object error, StackTrace stack) => ErrorLogService
              .instance
              .log('MangaFushi.exitFlush', error, stack),
        );
      },
      child: Scaffold(
        // 底色跟随「漫画 · 底色」偏好；与 WebView 文档的 html,body 同源
        // （[_backgroundCssValue]），否则正文边界会切出一条色差带。
        backgroundColor: _settings.backgroundColor(context),
        resizeToAvoidBottomInset: false,
        // 屏幕尺寸 Stack：WebView 以 scale 1.0、inset 0 渲染，buildDictionary() 是
        // 全出血 sibling，calcPopupPosition 才能把 JS getClientRects 视口坐标直接
        // 当屏幕坐标（弹窗坐标契约）。buildDictionary() 绝不嵌进有 padding/偏移/
        // 滚动的子树。
        // 键盘兜底必须包住正文、chrome 和词典弹层。旧结构只包正文 WebView，
        // 词典 WebView 获得焦点后变成 sibling，左右键/Escape 不再经过本处理器。
        //
        // 手柄同理：桌面轮询路径把 GamepadButtonIntent 派给 primaryFocus 所在
        // 子树的 Actions，Android 的 gameButton* 键事件经全局 wrapper 转成同一
        // Intent——Actions 必须是正文 WebView 与词典弹层的共同祖先，词典 WebView
        // 持焦时手柄键才仍经过本页（先关弹窗再退页的两级阶梯，而非全局 maybePop）。
        body: Actions(
          actions: <Type, Action<Intent>>{
            GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
              onInvoke: (GamepadButtonIntent intent) =>
                  _input.handleGamepadButton(intent.button),
            ),
          },
          child: Focus(
            focusNode: _focusNode,
            autofocus: true,
            onKeyEvent: _input.handleKey,
            // 鼠标通道与键盘/手柄挂在同一层，作用域同样是「正文 WebView + chrome +
            // 词典弹层」的共同祖先。`translucent` 让本层自己占住命中（默认
            // deferToChild 在空白区收不到按下）；[Listener] 不进手势竞技场也不消费
            // 事件，下层 WebView / 弹层照常收到同一次按下。
            //
            // ⚠️ 本 Listener 只覆盖**指针归 Flutter 的**那部分：原生 WebView（正文页图
            // 与 OCR 文本层）在 Windows 之外会把指针整个吃掉，那片区域由页内 JS 的鼠标
            // 桥回传（见注入处）。两条路按平台互斥，不会重复触发。
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _input.handlePointerDown,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 固定态顶栏让位：WebView 顶部下移，JS 视口坐标经
                  // [_chrome.topInset(context)] 换算回屏幕坐标（选区 / 右键菜单两处）。
                  Positioned.fill(
                    top: _chrome.topInset(context),
                    bottom: _chrome.bottomInset(
                      context,
                      contentReady: _chromeContentReady,
                    ),
                    child: _buildBody(),
                  ),
                  // 卷页覆盖层（与 WebView 同框，不吃指针）。
                  if (_curl.enabled)
                    Positioned.fill(
                      top: _chrome.topInset(context),
                      bottom: _chrome.bottomInset(
                        context,
                        contentReady: _chromeContentReady,
                      ),
                      child: _curl.buildOverlay(),
                    ),
                  // 全局悬浮球的场景按钮（零尺寸，见 [_buildMangaFloatingBallScene]）。
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 0,
                    height: 0,
                    child: _buildMangaFloatingBallScene(),
                  ),
                  if (_sourceReviewSession
                      case final SourceReviewSession session)
                    Positioned(
                      // 固定态顶栏占布局高（含状态栏），横幅贴它下沿；悬浮态
                      // 顶栏不占位，横幅自己让出状态栏。
                      top: _chrome.topInset(context),
                      left: 0,
                      right: 0,
                      // 横幅自己带 SafeArea（状态栏 + 横屏刘海），外面不能再套一层
                      // SafeArea：外层先把左右 padding 扣掉，刘海那一侧就成了横幅底色
                      // 以外的空白条（BUG-4733）。固定态顶栏已让出状态栏，这里只摘掉
                      // 顶部 padding，免得横幅再让一遍。
                      child: MediaQuery.removePadding(
                        context: context,
                        removeTop: _chrome.topInset(context) > 0,
                        child: SourceReviewBanner(
                          runHidden: runWithLookupPopupHidden,
                          session: session,
                          onReturn: () =>
                              unawaited(Navigator.of(context).maybePop()),
                        ),
                      ),
                    ),
                  // 界面层：OCR 角落、顶栏、换章加载指示、底栏、逐格读浮条、隐藏态
                  // 页码角标与唤回按钮（见 [MangaReaderChromeLayer]）。
                  Positioned.fill(child: MangaReaderChromeLayer(host: this)),
                  // 查词弹窗层：必须在同一个键盘 Focus 子树里，否则原生词典
                  // WebView 持焦后会吞掉翻页键。
                  //
                  // 必须是本 Stack 的**最后一个**孩子（反馈 8HcJchWAcr）：弹窗是模态
                  // 浮层，它的全屏 dismiss barrier 要盖住 chrome——此前 chrome 排在
                  // 弹窗之后，弹窗开着时点底栏按钮直接打开快捷设置 / 页面网格。iOS 上
                  // 后果更重：弹窗是带圆角裁剪的平台视图，engine 把排在它**之后**的
                  // Flutter 内容（chrome、由 chrome 打开的面板）并进**这一个**平台视图
                  // 的 overlay 层，再按它的圆角形状裁剪（`flow/view_slicer.cc`
                  // SliceViews 对 j<=i 的平台视图取并集挂到第 i 个视图上 +
                  // `FlutterPlatformViewsController.mm` ApplyNonRectClipToOverlayCanvas），
                  // 弹窗外的 chrome 整块消失、只在弹窗圆角矩形里露出来。弹窗排最后，
                  // chrome 只叠在正文 WebView（无非矩形裁剪）之上，弹窗之后没有 Flutter
                  // 内容。守卫：test/pages/manga_fushi_page_test.dart。
                  Positioned.fill(
                    key: const ValueKey<String>('manga_dictionary_host'),
                    child: buildDictionary(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // 桌面自绘顶栏挂在 Navigator 外只认根主题 surface；漫画页最顶上一排可能是
    // 顶栏（固定 / 悬浮暗条）、回看横幅或「漫画 · 底色」（黑 / 白 / 灰），都
    // 与 surface 不同源，不上报就在页顶切出一条异色带。零布局。
    return WindowFullscreenHost(
      child: FushiTitleBarColorScope(
        colors: _desktopTitleBarColors(context),
        // 顶栏（固定 / 悬浮唤出）画着时沉浸标题行跟着浮出：唤出工具栏即可拖窗口 /
        // 点窗口按钮（BUG-4115，与视频页控制条、EPUB 阅读器同一套）；栏收起时
        // 标题行照旧隐去，页图顶端照常点。判据与顶栏的 [MangaChromeReveal] 同源。
        child: FushiTitleBarRevealScope(
          revealed: _chrome.barPainted(contentReady: _chromeContentReady),
          child: page,
        ),
      ),
    );
  }

  /// 正文是否就绪（与界面可见性无关）。加载失败 / 本章未下载都算没有正文。
  ///
  /// 单独成一个判据是因为隐藏态下仍要画页码角标，而「动作组是否有意义」
  /// （[MangaReaderChromeController.actionsEnabled]）把可见性也算了进去，在隐藏态恒假。
  bool get _chromeContentReady =>
      _bookRow != null && !_loadFailed && !_chapterNotDownloaded;

  // ── MangaReaderChromeHost ─────────────────────────────────────────────

  @override
  MangaReaderChromeController get chromeHostChrome => _chrome;

  @override
  MangaReaderOcrController get chromeHostOcr => _ocr;

  @override
  MangaReaderInputController get chromeHostInput => _input;

  @override
  MangaFullscreenController get chromeHostFullscreen => _fullscreen;

  @override
  MangaStudySession get chromeHostStudy => _study;

  @override
  MangaPanelNavigator get chromeHostPanels => _panels;

  @override
  MangaChapterLoader get chromeHostLoader => _loader;

  @override
  ValueListenable<int> get chromeHostPage => _nav.page;

  @override
  bool get chromeHostContentReady => _chromeContentReady;

  @override
  int get chromeHostPageCount => _payload?.images.length ?? 0;

  @override
  List<MangaSpreadEntry> get chromeHostSpreads => _nav.spreads;

  @override
  MangaReadingMode get chromeHostMode => _nav.mode;

  @override
  String get chromeHostSpreadDirection => _settings.spreadDirection;

  @override
  MangaSpreadPreference get chromeHostSpreadPreference =>
      _settings.spreadPreference;

  @override
  MangaReaderPreferences get chromeHostReaderPreferences =>
      _settings.preferences;

  @override
  MangaTextStripLayout get chromeHostTextStripLayout =>
      _settings.textStripLayout;

  @override
  bool get chromeHostSwitchingChapter => _nav.switchingChapter;

  @override
  int? get chromeHostSwitchingChapterTarget => _nav.switchingChapterTarget;

  @override
  bool get chromeHostSourceReviewActive => _sourceReviewActive;

  @override
  bool get chromeHostShowOcrBoxes => _settings.showOcrBoxes;

  @override
  bool get chromeHostReadAloudActive => _readAloud.active;

  @override
  bool get chromeHostBookmarksAvailable => _bookmarks.available;

  @override
  bool get chromeHostBookmarkedHere => _bookmarks.bookmarkedHere;

  @override
  bool get chromeHostPanelNavigationPref =>
      appModel.prefsRepo.mangaPanelNavigation;

  @override
  ({String orientation, String? character, String? selected, int zoom})?
  get chromeHostDebugHit {
    final MangaWebViewDebugHit? hit = _webBridge.debugHit;
    if (hit == null) return null;
    return (
      orientation: hit.orientation,
      character: hit.character,
      selected: hit.selected,
      zoom: _settings.zoomPercent,
    );
  }

  /// 布局编辑器写偏好后本页 setState，下一帧即按新布局排。
  @override
  MangaControlLayout chromeHostControlLayout({required bool compact}) =>
      appModel.mangaControlLayoutFor(compact: compact);

  @override
  List<FushiToolbarItem> chromeHostJumpToolbarItems() => _jump.toolbarItems();

  @override
  MangaChromeAction? chromeHostJumpHistoryMenuAction() => _jump.menuAction();

  @override
  ({List<double> back, List<double> forward})? chromeHostJumpMarks() =>
      _jump.marks();

  @override
  ImageProvider? chromeHostPageThumbnail(int pageIndex) =>
      _nav.pageThumbnail(pageIndex);

  /// 朗读 / 有声播放期间替换底栏工具栏那一行的播放条（与小说阅读器的有声书播放条
  /// 同一思路，用户 2026-11-21）；没在播放时为 null（照常画工具栏）。
  ///
  /// 播放条与工具栏同高、坐在同一个槽里，所以固定态正文让位高度不变、悬浮态照旧浮在
  /// 页图上并跟着底栏一起收起。底栏原有按钮并进播放条中段（[middle]）。
  @override
  Widget? chromeHostPlaybackBar(Widget? Function() middle) {
    final MangaAudioPlaybackDriver? audio = _readAloud.audio;
    if (audio != null) {
      return MangaAudioPlaybackBar(
        key: ValueKey<MangaAudioPlaybackDriver>(audio),
        driver: audio,
        keyHints: _readAloudKeyHints,
        onStop: _readAloud.stopAudio,
        onExportClip: () => unawaited(_readAloud.exportClip()),
        exportingClip: _readAloud.clipExporting,
        middle: middle(),
      );
    }
    final MangaReadAloudController? readAloud = _readAloud.controller;
    if (readAloud != null && readAloud.isActive) {
      return MangaReadAloudBar(
        key: ValueKey<MangaReadAloudController>(readAloud),
        controller: readAloud,
        keyHints: _readAloudKeyHints,
        onVoice: () => unawaited(_readAloud.switchVoice()),
        middle: middle(),
      );
    }
    return null;
  }

  @override
  void chromeHostShowChapterPicker() => unawaited(_nav.showChapterPicker());

  @override
  void chromeHostShowPageGrid() => unawaited(_nav.showPageGrid());

  @override
  void chromeHostToggleReadingMode() => unawaited(_nav.toggleReadingMode());

  @override
  void chromeHostCycleSpreadPreference() =>
      unawaited(_settings.cycleSpreadPreference());

  @override
  void chromeHostToggleDirection() => unawaited(_settings.toggleDirection());

  @override
  void chromeHostShowQuickSettings() =>
      unawaited(_settings.showQuickSettings());

  @override
  void chromeHostToggleReadAloud() => unawaited(_readAloud.toggle());

  @override
  void chromeHostToggleTextStrip() => unawaited(_settings.toggleTextStrip());

  @override
  void chromeHostToggleOcrBoxes() => unawaited(_settings.toggleOcrBoxes());

  @override
  void chromeHostShowBookmarks() => unawaited(_bookmarks.showSheet());

  @override
  void chromeHostShowReaderSettings() =>
      unawaited(_settings.showReaderSettings());

  @override
  void chromeHostJumpToPage(int pageIndex, {required JumpSource source}) {
    _jump.recordDeparture(source: source, targetPage: pageIndex);
    unawaited(_nav.jumpToPage(pageIndex + 1));
  }

  @override
  void chromeHostShowPageJumpDialog() => unawaited(_nav.showPageJumpDialog());

  @override
  void chromeHostGoToAdjacentChapter({required bool forward}) =>
      unawaited(_nav.goToAdjacentChapter(forward: forward));

  @override
  void chromeHostOpenStatistics() => unawaited(_openMangaStatistics());

  @override
  void chromeHostToggleStudyClock() => _toggleStudyClockManualPause();

  // ── 书签宿主（MangaBookmarksHost）──────────────────────────────────────

  @override
  bool get bookmarksHostAlive => mounted;

  @override
  BuildContext get bookmarksHostContext => context;

  @override
  bool get bookmarksHostContentLoaded => _payload != null;

  @override
  (int, int) bookmarksHostVisiblePageRange() => _nav.visiblePageRange();

  @override
  int get bookmarksHostCurrentPage => _nav.currentPage;

  @override
  String? get bookmarksHostRowTitle => _bookRow?.title;

  @override
  ImageProvider? bookmarksHostPageThumbnail(int pageIndex) =>
      _nav.pageThumbnail(pageIndex);

  @override
  Future<void> bookmarksHostJumpToPage(int pageIndex) =>
      _nav.jumpToPage(pageIndex + 1);

  @override
  Future<void> bookmarksHostSwitchToChapter(
    int chapterIndex, {
    required int initialPage,
  }) => _nav.switchToChapter(chapterIndex, initialPage: initialPage);

  @override
  void bookmarksHostChanged() => setState(() {});

  // ── 落点动作宿主（MangaPageActionsHost）────────────────────────────────

  @override
  bool get pageActionsHostAlive => mounted;

  @override
  BuildContext get pageActionsHostContext => context;

  @override
  MokuroPayload? get pageActionsHostPayload => _payload;

  @override
  bool get pageActionsHostRtl => _settings.spreadDirection == 'rtl';

  @override
  int get pageActionsHostZoomPercent => _settings.zoomPercent;

  @override
  double get pageActionsHostWebViewTopInset => _chrome.topInset(context);

  @override
  EpubBookRow? get pageActionsHostBookRow => _bookRow;

  @override
  Future<File?> pageActionsHostPageFileAt(int pageIndex) =>
      _nav.pageFileAt(pageIndex);

  @override
  bool pageActionsHostCanPlayFrom(MangaLookupSentence sentence) =>
      _readAloud.canPlayFromSentence(sentence);

  @override
  void pageActionsHostPlayFrom(MangaLookupSentence sentence) =>
      _readAloud.playFromSentence(sentence);

  @override
  void pageActionsHostReclaimFocus() =>
      _focusOwnership.reclaim(FocusReclaimCause.gesture);

  @override
  Future<void> pageActionsHostStep({required bool forward}) =>
      _nav.step(forward: forward);

  @override
  Future<void> pageActionsHostShowPageJumpDialog() => _nav.showPageJumpDialog();

  @override
  Future<void> pageActionsHostToggleDirection() =>
      _settings.setSpreadDirection(_settings.rtl ? 'ltr' : 'rtl');

  @override
  Future<void> pageActionsHostSetZoomPercent(int percent) =>
      _settings.setZoomPercent(percent);

  // ── WebView 消息宿主（MangaWebViewBridgeHost）──────────────────────────

  @override
  bool get webViewHostAlive => mounted;

  @override
  void webViewHostChanged() => setState(() {});

  @override
  bool get webViewHostSettingsOpen => _settings.settingsOpen;

  @override
  void webViewHostReclaimFocus() =>
      _focusOwnership.reclaim(FocusReclaimCause.gesture);

  @override
  Future<void> webViewHostSelection(
    ReaderSelectionData data, {
    Object? controllerLookup,
  }) => processMangaSelection(data, controllerLookup: controllerLookup);

  @override
  void webViewHostPageCurlDrag(List<dynamic> args) => _curl.onDrag(args);

  @override
  Future<void> webViewHostTurn(String direction) => _nav.turn(direction);

  @override
  Future<void> get webViewHostTurnsIdle => _nav.turnsIdle;

  @override
  void webViewHostZoomReported(int percent) {
    // 捏合 / Ctrl+滚轮每一步都回报一次：不为每一步重建整个阅读页，只有 debug
    // 命中胶囊显示倍率（见 [MangaReaderSettingsController.noteZoomReported]）。
    final bool changed = _settings.noteZoomReported(percent);
    if (kDebugMode && changed && mounted) setState(() {});
  }

  @override
  Future<void> webViewHostScroll(String payloadJson) =>
      _nav.onScroll(payloadJson);

  @override
  Future<void> webViewHostDocumentReady(
    InAppWebViewController controller,
  ) async {
    await _nav.window.markReady(controller);
    await _settings.syncAutoScrollPause();
  }

  // ── 学习计时 / 统计侧栏（对齐小说阅读器 chrome.part 的同名入口）──────────────

  /// 手动暂停 / 继续学习计时（[MangaStudySession.toggleManualPause]，切后台期间点
  /// 「继续」只清旗、回前台再起表）。setState 让控制条计时键换图标；统计侧栏按秒
  /// 采样 `sessionTotals().active` 自己跟上。
  void _toggleStudyClockManualPause() {
    setState(_study.toggleManualPause);
  }

  /// 统计侧栏位置读口（见 [mangaStatsPosition]）。
  ReaderPositionSnapshot _mangaStatsPositionSnapshot() {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    return mangaStatsPosition(
      currentPage: _nav.currentPage,
      pageCount: _payload?.images.length ?? 0,
      chapterIndex: entry == null ? -1 : _loader.shelfChapterIndex,
      chapterCount: entry?.chapters.length ?? 0,
    );
  }

  /// 本书今日 / 累计：只经统一事实面 `loadStatFacts`（统计域 v92 读取纪律），身份
  /// 与时钟的 `mediaKey` 同为 `widget.bookKey`。
  Future<ReaderBookStatTotals> _loadMangaBookStatTotals() async {
    final StatFacts facts = await loadStatFacts(
      appModel.database,
      activityLimit: 0,
      includeCounters: true,
      scope: StatFactsScope.media(
        mediaKind: kActivityMediaBook,
        mediaKey: widget.bookKey,
        title: _bookRow?.title,
      ),
    );
    return summarizeReaderBookStats(
      facts.dailyBooks,
      counters: facts.counters.lookupCounters,
      bookKey: widget.bookKey,
      title: _bookRow?.title,
      now: DateTime.now(),
    );
  }

  /// 控制条「统计」：右侧侧栏（窄屏底部升起）——实时秒表 + 暂停键 / 本次页数与页时 /
  /// 本章页与章序 / 今日 / 本书累计 / 预计读完 / 打开完整记录。
  ///
  /// 侧栏不遮正文（小说同款），路由构造时就声明豁免学习计时，开着照常计时；其余
  /// 侧板 / 对话框仍由 [StudyCoverTracker] 判成「被盖住」停表。
  Future<void> _openMangaStatistics() async {
    if (!mounted || _sourceReviewActive) return;
    final ValueNotifier<bool> transparent = ValueNotifier<bool>(true);
    bool openFullRecords = false;
    try {
      await showReaderSideSheet<void>(
        context: context,
        side: ReaderSideSheetSide.right,
        bottomSheetWhenCompact: true,
        studyClockTransparentWhen: transparent,
        builder: (BuildContext sheetContext) => ReaderStatisticsSheet(
          media: ReaderStatsMedia.manga,
          bookTitle: _loader.shelfEntry?.series.title ?? _bookRow?.title ?? '',
          sessionTotals: _study.sessionTotals,
          sessionPages: () => _study.sessionPages,
          loadBookTotals: _loadMangaBookStatTotals,
          progress: _mangaStatsPositionSnapshot,
          onTogglePause: _toggleStudyClockManualPause,
          onOpenFullRecords: () {
            openFullRecords = true;
            Navigator.of(sheetContext).maybePop();
          },
        ),
      );
    } finally {
      // 路由出栈时观察器已同步退订（didPop 先于这里的 await 恢复）。
      transparent.dispose();
    }
    if (openFullRecords && mounted) await _openStatisticsCenter();
  }

  /// 统计侧栏「打开完整记录」→ 统计中心（阅读 tab）。全页路由压住正文，由
  /// [StudyCoverTracker] 自动停表，回来续表。
  Future<void> _openStatisticsCenter() async {
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            const StatisticsCenterPage(initialTab: StatsCenterTab.reading),
      ),
    );
  }

  /// 全局悬浮球（docs/specs/2026-09-28-floating-ball.md）的漫画场景按钮：上 / 下
  /// 一页、识别框开关、整卷 OCR（手动 / 重跑，与顶栏同条件）、章节目录（仅书架在线
  /// 条目）。翻页走与键盘 / 手柄同一个 [MangaReaderInputController.execute]；其余与顶栏
  /// 同名按钮同一执行体。正文没就绪时不给按钮（与顶栏动作组同一判据）。
  ///
  /// 键是 [kMangaFloatingBallButtons] 里的 id；显示哪几颗由 设置 → 悬浮球 → 漫画
  /// 决定。应用内悬浮球关闭时宿主不渲染，这里无条件挂载也无副作用。
  /// 悬浮球「AI」取的当前页面上下文（漫画页）。
  Map<String, Object?> _mangaAiContext() {
    final int total = _nav.spreads.length;
    return <String, Object?>{
      'itemKind': 'manga',
      'itemId': _bookUid ?? _bookmarks.bookUid ?? widget.bookKey,
      'itemTitle': _bookRow?.title,
      'position': total > 0
          ? 'page ${_nav.currentPage + 1} · spread ${_nav.currentSpread + 1}/$total'
          : 'page ${_nav.currentPage + 1}',
    };
  }

  Widget _buildMangaFloatingBallScene() {
    if (!_chrome.actionsEnabled(contentReady: _chromeContentReady)) {
      return FloatingBallScene(
        scope: FloatingBallScope.manga,
        aiContext: _mangaAiContext,
        actions: const <String, ReaderHeaderAction>{},
      );
    }
    // 图标跟文字走（上一页 ‹ / 下一页 ›），不按右→左翻页镜像：球是一列竖排的
    // 「图标 + 文字」，与页面左右没有空间对应，镜像后成了「上一页 ›」，用户
    // 当成画反了（BUG-3365 截图）。
    return FloatingBallScene(
      scope: FloatingBallScope.manga,
      aiContext: _mangaAiContext,
      actions: <String, ReaderHeaderAction>{
        'previous': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_previous'),
          icon: Icons.chevron_left,
          label: t.shortcut_action_manga_page_backward,
          onPressed: () => _input.execute(
            MangaReaderInputAction.previous,
            source: MangaReaderInputSource.floatingBall,
          ),
        ),
        'next': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_next'),
          icon: Icons.chevron_right,
          label: t.shortcut_action_manga_page_forward,
          onPressed: () => _input.execute(
            MangaReaderInputAction.next,
            source: MangaReaderInputSource.floatingBall,
          ),
        ),
        'ocr_boxes': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_ocr_boxes'),
          icon: _settings.showOcrBoxes
              ? Icons.highlight_alt
              : Icons.highlight_alt_outlined,
          label: t.manga_ocr_boxes_toggle,
          onPressed: () => unawaited(_settings.toggleOcrBoxes()),
        ),
        if (_ocr.showManualVolumeAction)
          'ocr_volume': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_ocr_volume'),
            icon: Icons.document_scanner_outlined,
            label: t.manga_reader_ocr_volume,
            onPressed: () =>
                unawaited(_ocr.maybeStartVolume(userInitiated: true)),
          ),
        if (_ocr.showRerunVolumeAction)
          'ocr_rerun': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_ocr_rerun'),
            icon: Icons.document_scanner_outlined,
            label: t.manga_reader_ocr_rerun,
            onPressed: () => unawaited(_ocr.rerunVolume()),
          ),
        if (_loader.shelfEntry != null)
          'chapters': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_chapters'),
            icon: Icons.list_alt_outlined,
            label: t.manga_series_chapters_action,
            onPressed: _nav.switchingChapter
                ? null
                : () => unawaited(_nav.showChapterPicker()),
          ),
      },
    );
  }

  Widget _buildBody() {
    if (_loadFailed) {
      return Center(
        child: Text(
          t.book_file_not_found,
          style: const TextStyle(color: Colors.white70),
        ),
      );
    }
    if (_chapterNotDownloaded) return _buildChapterNotDownloaded();
    if (_bookRow == null || _imagesDir == null || _payload == null) {
      return const FushiLoadingView();
    }
    // 平台无关的「内容已加载」标记：非 Linux 是原生 WebView，Linux 是无后端占位
    // （`manga_webview` key 仅存在于前者，随宿主平台变化）。加载成功的普适可观察
    // 契约挂这里，widget 测试三端（含 Linux CI）一致命中，不再依赖平台门控的
    // WebView key。
    return KeyedSubtree(
      key: const ValueKey<String>('manga_content_ready'),
      child: KeyedSubtree(key: _webViewHostKey, child: _buildWebView()),
    );
  }

  /// barrier 全局坐标 → WebView 局部（CSS）坐标；WebView 不在树上 / 未布局时返回
  /// null（调用方退回默认「点空白关栈」）。逻辑像素与 CSS 像素同尺度，不乘 DPR，
  /// 与阅读器 `onDismissBarrierTap` 同口径。
  Offset? _webViewLocalFromGlobal(Offset globalPos) {
    final RenderObject? obj = _webViewHostKey.currentContext
        ?.findRenderObject();
    if (obj is! RenderBox || !obj.attached || !obj.hasSize) return null;
    return obj.globalToLocal(globalPos);
  }

  /// BUG-2553：弹窗开着时点 barrier 不再一律清栈，而是把点击转发到覆盖层选字：
  ///   • 命中新字（'hit'）→ JS fire onTextSelected → [processMangaSelection] 里
  ///     `prunePopupStack(0)` 复用热槽无缝换词，与阅读器/fushi.moe 同交互；
  ///   • 再点同一个字（'same'，JS 已按开关语义清掉选区）或点空白（'miss'）→ 关栈。
  /// WebView 不可用时退回默认清栈（不应发生：barrier 在屏说明 WebView 也在树上）。
  @override
  void onDismissBarrierTap(Offset globalPos) {
    final Offset? local = _webViewLocalFromGlobal(globalPos);
    final InAppWebViewController? controller = _controller;
    if (local == null || controller == null) {
      clearDictionaryResult();
      return;
    }
    unawaited(_forwardBarrierTap(controller, local));
  }

  Future<void> _forwardBarrierTap(
    InAppWebViewController controller,
    Offset local,
  ) async {
    Object? raw;
    try {
      raw = await controller.evaluateJavascript(
        source:
            'window.__mangaBarrierTapAt ? '
            'window.__mangaBarrierTapAt(${local.dx}, ${local.dy}) : "miss"',
      );
    } catch (e, stack) {
      // 半销毁 WebView 上 evaluateJavascript 会抛（BUG-005 同根因）：按旧语义关栈。
      ErrorLogService.instance.log('MangaFushiPage.barrierTap', e, stack);
    }
    if (!mounted) return;
    if (mangaBarrierTapClosesPopup(raw)) clearDictionaryResult();
  }

  /// 桌面 Shift 悬停连查：弹窗一开 barrier 就挡住了 WebView DOM 自己的 mousemove
  /// 监听，这里是唯一还能接 hover 的入口。8px 平方阈值与阅读器一致，避免每像素抖动
  /// 都 eval 一次。悬停路径命中同一个字由 JS 短路（不重复 fire）。
  @override
  void onDismissBarrierHover(PointerHoverEvent event) {
    if (!_settings.preferences.lookupOnHover &&
        !ReaderFushiSource.instance.hoverLookupModifier.isPressed()) {
      _barrierHoverLastDx = -1;
      _barrierHoverLastDy = -1;
      return;
    }
    final double dx = event.position.dx - _barrierHoverLastDx;
    final double dy = event.position.dy - _barrierHoverLastDy;
    if (_barrierHoverLastDx >= 0 && dx * dx + dy * dy < 16) return;
    _barrierHoverLastDx = event.position.dx;
    _barrierHoverLastDy = event.position.dy;
    final Offset? local = _webViewLocalFromGlobal(event.position);
    final InAppWebViewController? controller = _controller;
    if (local == null || controller == null) return;
    unawaited(
      controller
          .evaluateJavascript(
            source:
                'window.__mangaBarrierHoverAt && '
                'window.__mangaBarrierHoverAt(${local.dx}, ${local.dy});',
          )
          .catchError((Object e, StackTrace stack) {
            ErrorLogService.instance.log(
              'MangaFushiPage.barrierHover',
              e,
              stack,
            );
            return null;
          }),
    );
  }

  /// 「本章未下载」态：未下载的章在线直读失败时的退路（入队 / 换章）。
  ///
  /// 两个出口：把本章交给下载队列（下完自动装载）、换到别的章。返回键由外层
  /// 无条件提供，这里不再画第二个。
  Widget _buildChapterNotDownloaded() {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    final String chapterName =
        entry != null &&
            _loader.shelfChapterIndex >= 0 &&
            _loader.shelfChapterIndex < entry.chapters.length
        ? entry.chapters[_loader.shelfChapterIndex].name
        : '';
    // 本态恒画在黑底阅读区上：Apple 浅色 app 的主按钮是黑色强调色，压在黑底上
    // 直接隐形，整块换成恒深色档主题（MD3 / 深色 app 原样，结构不变）。
    return FushiAppleDarkTier(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const FushiIcon(
                Icons.cloud_download_outlined,
                size: 48,
                color: Colors.white70,
              ),
              const SizedBox(height: 12),
              Text(
                t.manga_chapter_not_downloaded,
                key: const ValueKey<String>('manga_chapter_not_downloaded'),
                style: const TextStyle(color: Colors.white70),
                textAlign: TextAlign.center,
              ),
              if (chapterName.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  chapterName,
                  style: const TextStyle(color: Colors.white54),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  // 按运行时的下载合规门（Kavita 在 iOS 只直读不下载）。
                  if (_loader.shelfEntry == null ||
                      onlineMangaChapterDownloadsAvailable(
                        _loader.shelfEntry!.runtime,
                      ))
                    FushiFilledButton.icon(
                      key: const ValueKey<String>(
                        'manga_reader_enqueue_download',
                      ),
                      onPressed: () =>
                          unawaited(_loader.enqueueCurrentChapterDownload()),
                      icon: const FushiIcon(Icons.download),
                      label: Text(t.manga_chapter_download_action),
                    ),
                  FushiOutlinedButton.icon(
                    key: const ValueKey<String>('manga_reader_pick_chapter'),
                    onPressed: _nav.switchingChapter
                        ? null
                        : () => unawaited(_nav.showChapterPicker()),
                    icon: const FushiIcon(Icons.list_alt_outlined),
                    label: Text(t.manga_series_chapters_action),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 构造原生 WebView（widget 测试宿主的加载早退路径永不触达这里）。
  Widget _buildWebView() {
    // 重建 key 挂在 WebView **之上**：`manga_webview` 这个 ValueKey 是集成测试
    // finder 的锚点，不能随代次变化。
    return KeyedSubtree(
      key: _webViewDeathGuard.rebuildKey,
      child: _buildWebViewSurface(),
    );
  }

  Widget _buildWebViewSurface() {
    return InAppWebView(
      key: const ValueKey<String>('manga_webview'),
      // 反馈 P2jQzOBBag（iOS 分页模式双击缩放几乎总是先弹控制层）：漫画的全部手势
      // 都在页内 JS 里判（manga_overlay_html.dart 的双击窗口按 DOM pointer 事件的
      // 时间算），Flutter 侧不挂任何会与它竞争的识别器。iOS 引擎默认的 eager 策略
      // 却给平台视图装一个 delaysTouchesBegan/Ended 的延迟识别器，WKWebView 派发
      // DOM 触摸事件的识别器必须等它失败——也就是等 Flutter 手势竞技场裁决、
      // acceptGesture 经平台通道回到原生——才收得到这次触摸。第二击的 pointerdown
      // 因此晚到（竞技场到松手才裁决时与 pointerup 一起到），挂起的空白单击先发出，
      // 悬浮栏被切出来。这里让触摸直接进 WebView：上游这个选项的实现按旧类名找
      // 识别器、早已是空操作，pub-cache 覆盖补丁把它映射到 doNotBlockGesture（见
      // ci/patches/hosted/flutter_inappwebview_ios-1.1.2/PATCHES.md）；盖在 WebView
      // 上的 Flutter 层（查词 barrier、悬浮栏、对话框）仍由引擎的同步命中测试拦住。
      // 只作用于 iOS。
      preventGestureDelay: kMangaWebViewPreventGestureDelay,
      initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
        WebViewMenuDismissBridge.userScript,
      ]),
      initialSettings: InAppWebViewSettings(
        verticalScrollBarEnabled: false,
        horizontalScrollBarEnabled: false,
        scrollbarFadingEnabled: false,
        databaseEnabled: false,
        domStorageEnabled: false,
        useShouldInterceptRequest: true,
        resourceCustomSchemes: const <String>[kMangaResourceScheme],
        transparentBackground: true,
        // BUG-3356 同款：WKWebView 的 `allowsBackForwardNavigationGestures` 在
        // inappwebview 里默认 true，屏幕边缘横滑是 WebView 自己的历史前进 / 后退。
        // spread 模式每越出窗口就重新 `loadData` 一份窗口文档，历史里堆着旧窗口，
        // 侧滑会把画面退回旧 spread 窗口（宿主的 `_nav.currentSpread` 却没动）。翻页 / 跨章
        // 完全由宿主拥有，WebView 历史不对应任何阅读动作，关掉。只作用于 iOS / macOS。
        allowsBackForwardNavigationGestures: false,
      ),
      onWebViewCreated: (InAppWebViewController controller) {
        _controller = controller;
        notifyPopupBodyWebViewChanged();
        // 页内 JS → Dart 的全部消息（含 ERRATA H2/C1 唯一的 onTextSelected）。
        _webBridge.install(controller);
        // 新建的 WebView 里还没有任何文档：装首窗。
        _nav.window.webViewCreated();
      },
      shouldInterceptRequest:
          (InAppWebViewController controller, WebResourceRequest request) =>
              _resources.interceptRequest(request.url),
      onLoadResourceWithCustomScheme:
          (InAppWebViewController controller, WebResourceRequest request) =>
              _resources.loadCustomScheme(request),
      onReceivedError:
          (
            InAppWebViewController controller,
            WebResourceRequest request,
            WebResourceError error,
          ) async {
            if (!(request.isForMainFrame ?? false)) return;
            // Windows WebView2 对未解析虚拟域的主帧导航报错，即使 shouldInterceptRequest
            // 已提供文档。视作加载完成（镜像 reader_fushi 的同款处理）。
            if (Platform.isWindows && request.url.host == kMangaHost) {
              unawaited(_nav.window.markReady(controller));
            }
          },
      // 就绪信号的兜底路：文档脚本发的 onMangaDocumentReady 没到时（桥没在文档
      // 脚本执行前注入）由 load 事件之后的它收尾；已被认领的这一代它直接跳过。
      onLoadStop: (InAppWebViewController controller, WebUri? url) async {
        await _nav.window.markReady(controller);
        await _settings.syncAutoScrollPause();
      },
      // 非 null 本身就是救命动作：Java 侧据此 `return true`，不再连坐杀 app。
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_webViewDeathGuard.handleWebContentTerminated()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(
                _webViewDeathGuard.handleDeath(
                  didCrash: detail.didCrash,
                  rendererPriorityAtExit: detail.rendererPriorityAtExit,
                ),
              ),
    );
  }
}

/// 漫画阅读页对桌面控制通道（`fushi_cli reader ...`）的遥控实现：翻页走
/// [MangaReaderInputController.execute]（翻页键 / 悬浮球同一入口，含
/// webtoon 锚点跳页与跨话翻页），跳页走页码跳转的 `_jumpToPage`，切话走章节列表
/// 的 `_switchToChapter`。正文没装好时快照为 null、动作为 no-op。
class _MangaPageSessionRemote implements ReaderSessionRemote {
  _MangaPageSessionRemote(this._state);

  final _MangaFushiPageState _state;

  MokuroPayload? get _payload => _state.mounted ? _state._payload : null;

  @override
  ReaderSessionSnapshot? snapshot() {
    final MokuroPayload? payload = _payload;
    if (payload == null) return null;
    final OnlineMangaLibraryEntry? entry = _state._loader.shelfEntry;
    final bool online = entry != null && _state._loader.shelfChapterIndex >= 0;
    return ReaderSessionSnapshot(
      kind: ReaderSessionKind.manga,
      bookKey: _state.widget.bookKey,
      title: _state._bookRow?.title,
      contentReady: !_state._nav.switchingChapter,
      pageIndex: _state._nav.currentPage,
      pageCount: payload.images.length,
      chapterIndex: online ? _state._loader.shelfChapterIndex : null,
      chapterCount: online ? entry.chapters.length : null,
    );
  }

  @override
  Future<void> turnPage({required bool forward}) async {
    if (_payload == null) return;
    _state._input.execute(
      forward ? MangaReaderInputAction.next : MangaReaderInputAction.previous,
      source: MangaReaderInputSource.remote,
    );
  }

  @override
  Future<bool> goToPage(int pageIndex) async {
    final MokuroPayload? payload = _payload;
    if (payload == null ||
        pageIndex < 0 ||
        pageIndex >= payload.images.length) {
      return false;
    }
    _state._jump.recordDeparture(
      source: JumpSource.remote,
      targetPage: pageIndex,
    );
    await _state._nav.jumpToPage(pageIndex + 1);
    return true;
  }

  @override
  Future<bool> goToChapter(int chapterIndex, {double progress = 0}) async {
    final OnlineMangaLibraryEntry? entry = _state._loader.shelfEntry;
    if (_payload == null ||
        entry == null ||
        chapterIndex < 0 ||
        chapterIndex >= entry.chapters.length) {
      return false;
    }
    if (chapterIndex != _state._loader.shelfChapterIndex) {
      _state._jump.recordDeparture(source: JumpSource.remote);
    }
    await _state._nav.switchToChapter(chapterIndex);
    return _state.mounted && _state._loader.shelfChapterIndex == chapterIndex;
  }

  @override
  Future<bool> goToBookPercent(double percent) async => false;
}
