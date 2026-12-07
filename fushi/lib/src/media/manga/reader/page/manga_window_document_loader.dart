/// 漫画阅读页的窗口文档装载（L4 拆漫画页 State 第三轮 2/2）：按当前导航输入生成
/// 正文 WebView 的整份文档、`loadData`、等文档自证 generation 后收尾（键桥 / 鼠标桥、
/// 落到当前跨页、补 OCR 层），以及翻页时替换当前跨页的密集 OCR 命中层。
///
/// 原先散在 `_MangaFushiPageState` 里：字段 `_loadedSpreads`、`_loadedDocument`、
/// `_navigating`、`_windowLoadDone` / `_windowLoadWaiters`、`_windowGate`、
/// `_viewportOcrPages`；方法 `_buildWindowDocument`、`_currentWindowNavigation`、
/// `_loadInitialWindow`、`_markWindowReady`、`_applyWindowReady`、
/// `_documentStaleAfterSettingsChange`、`_replaceSpreadOcr`、`_replacePageOcrOverlay`、
/// `_loadedPageIndices`、`_visibleOverlayPages`，以及 `_releaseWebView` 里交还加载锁
/// 的那半。由 [MangaReaderNavigator] 持有（当前位置由它给，就绪后由它记进度）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/webview_key_bridge.dart'
    show DictionaryPopupKeyBridgeSync, hostOwnsWebViewPointerInput;
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart'
    show MangaSpreadEntry;
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/mihon/manga_page_provider.dart'
    show MangaReaderSession;
import 'package:fushi/src/media/manga/mihon/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart'
    show mangaTextBoxSignature, mangaTextBoxesOf;
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart'
    show MangaChromeSkin;
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';
import 'package:fushi/src/media/manga/reader/manga_window_document_snapshot.dart';
import 'package:fushi/src/media/manga/reader/manga_window_load_gate.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart' show BuildContext;

/// 漫画正文 WebView 的窗口文档装载器（每个漫画阅读页一份，归 [MangaReaderNavigator]）。
class MangaWindowDocumentLoader {
  MangaWindowDocumentLoader({
    required MangaReaderNavigatorHost host,
    required MangaReaderNavigator navigator,
    required MangaReaderSettingsController settings,
    required MangaReaderInputController input,
    required FushiShortcutRegistry registry,
  }) : _host = host,
       _navigator = navigator,
       _settings = settings,
       _input = input,
       _registry = registry {
    _popupKeySync = DictionaryPopupKeyBridgeSync(
      evaluate: (String source) async =>
          _host.navHostWebView?.evaluateJavascript(source: source),
    );
  }

  final MangaReaderNavigatorHost _host;
  final MangaReaderNavigator _navigator;
  final MangaReaderSettingsController _settings;
  final MangaReaderInputController _input;
  final FushiShortcutRegistry _registry;

  /// 命令键桥里弹窗动作的键只在有可见查词弹窗时截获（BUG-5968）：开关跟随进程级弹窗
  /// 登记处推进当前正文文档，没有活 WebView 时不推。装键桥的是本装载器（[_applyReady]），
  /// 开关也归它：每份新文档的命令键桥装好后 [DictionaryPopupKeyBridgeSync.documentReady]
  /// 补推，[dispose] 撤掉登记处上的监听。
  late final DictionaryPopupKeyBridgeSync _popupKeySync;

  // 密集 OCR 命中层只保留当前 spread；图片页本身全部留在稳定的 lazy strip。
  static const int _kWindowRadius = 0;

  /// 当前稳定文档里物化了 OCR 字符节点的 spread 集合。所有图片页始终留在同一份
  /// lazy-loaded 文档里；这里只跟踪受控的密集命中层。
  Set<int> _loadedSpreads = <int>{};

  /// 屏上那份窗口文档及其装载时的导航输入：改设置时据此判断文档是否真的变了，
  /// 没变就不重载（manga-13，见 [MangaWindowDocumentSnapshot]）。
  final MangaWindowDocumentSnapshot _loadedDocument =
      MangaWindowDocumentSnapshot();

  /// 文档加载在飞守卫。之后所有翻页只移动稳定 strip 并替换当前 OCR 层；所有输入
  /// 仍经导航的翻页队列串行化，避免快速反向操作交叠 DOM 更新。
  bool _navigating = false;

  /// 当前在飞窗口加载的收尾信号与排队等它的重装请求数（[load]）。
  Completer<void>? _loadDone;
  int _loadWaiters = 0;

  /// 窗口文档加载的所有权闸门：generation 与 ready 锁只能经它读写，迟到的旧回调
  /// 不能解开新窗口的锁（BUG-1170），页面销毁时在飞加载被显式放弃（BUG-1171）。
  final MangaWindowLoadGate _gate = MangaWindowLoadGate();

  /// 连续模式下 JS 报告的视口页（窗口就绪时按它补挂 OCR 框）；分页模式为 null。
  List<int>? _viewportOcrPages;

  /// 有文档装载在飞（翻页、卷页预览等这期间不动 DOM）。
  bool get navigating => _navigating;

  /// 新建的 WebView 里还没有任何文档：作废快照，装首窗。
  void webViewCreated() {
    _loadedDocument.invalidate();
    unawaited(load());
  }

  /// WebView 离开组件树（renderer 死亡、「本章未下载」、加载失败）：交还在飞的加载锁，
  /// 屏上文档不再确知。在飞的 `loadData` 的 ready 锁永远等不到 `onLoadStop`，不放弃就会
  /// 挂满 10s 超时再从 `unawaited` 调用点抛未捕获异步异常（BUG-1171 同源），并且
  /// [navigating] 会卡 true 让重建后的 [load] 直接早退成白屏。
  void release() {
    _gate.abandon();
    _loadedDocument.invalidate();
  }

  /// 换章：上一章的视口页作废。
  void resetViewport() => _viewportOcrPages = null;

  /// 条漫滚动报告的视口页（分页模式为 null）。
  void noteViewportPages(List<int>? pages) => _viewportOcrPages = pages;

  /// 页面销毁：加载中的窗口必须以明确状态收尾（BUG-1171）；弹窗键开关的监听一并撤掉。
  void dispose() {
    release();
    _popupKeySync.dispose();
  }

  /// 当前 WebView 窗口文档里已挂上 OCR 框的页（[replaceSpreadOcr] 维护的窗口）。
  Set<int> loadedPageIndices() {
    final List<MangaSpreadEntry> spreads = _navigator.spreads;
    return <int>{
      for (final int spread in _loadedSpreads)
        if (spread >= 0 && spread < spreads.length)
          ...spreads[spread].pageIndices,
    };
  }

  /// 生成当前窗口文档 HTML。
  ///
  /// spread（loadData-per-window）：只物化当前 spread 附近窗口内的 OCR 层，
  /// flex-row + overflow:hidden 视口 + translateX 到当前 spread。webtoon：**整本**
  /// 一次性渲染进单文档，靠文档竖滚翻页，滚动绝不重载（否则在手指下抹掉重建 / 抢滚）。
  ///
  /// 纯函数：文档只由 [navigation]（装载那一刻的导航输入）与当前设置 / 页序状态
  /// 决定，不写任何状态——改设置时要拿装载时的 [navigation] 重建一份比对
  /// （[MangaWindowDocumentSnapshot]），不能有副作用。
  ({String document, Set<int> keptSpreads}) _buildDocument(
    String inlineSelectionJs, {
    required MangaWindowNavigation navigation,
  }) {
    // 气泡浮层 / 逐格读状态不在这里改：落点由调用方传入，消费与复位只在真正
    // 装载新文档的路径上做（[MangaReaderInputController.resetBubbleStateForNewDocument]）。
    final MokuroPayload payload = _host.navHostPayload!;
    final MangaReadingMode mode = _navigator.mode;
    final List<MangaSpreadEntry> spreads = _navigator.spreads;
    final bool isWebtoon = mode.isContinuous;
    final BuildContext context = _host.navHostContext;

    final List<int> keptSpreads = mangaWindowRange(
      spreadCount: spreads.length,
      current: navigation.currentSpread,
      // Continuous mode keeps the immediately adjacent pages queryable while
      // they enter the viewport; spread mode only needs the visible spread.
      radius: isWebtoon ? 1 : _kWindowRadius,
    );
    final Set<int> keptPages = <int>{
      for (final int s in keptSpreads) ...spreads[s].pageIndices,
    };
    final List<MokuroImage> pages = <MokuroImage>[];
    final List<String> imgSrcs = <String>[];
    final List<int> pageSpreadIndices = <int>[];
    final List<int> pagesPerSpread = <int>[];
    final List<int> pageNumbers = <int>[];
    for (int page = 0; page < payload.images.length; page++) {
      final MokuroImage image = payload.images[page];
      pages.add(image);
      imgSrcs.add(
        mangaImageUrl(
          image.url,
          useCustomScheme: webViewUsesCustomSchemeTransport,
          version: _host.navHostPageSessionGeneration,
          scope: _host.navHostPageScope,
          upscaleTag: _host.navHostUpscaleTag(page),
        ),
      );
      final int spreadIndex = mangaSpreadIndexForPage(spreads, page);
      pageSpreadIndices.add(spreadIndex);
      pagesPerSpread.add(
        spreadIndex >= 0 && spreadIndex < spreads.length
            ? spreads[spreadIndex].pageIndices.length
            : 1,
      );
      // 真实整卷页码（data-page，补扫模式回传的 pageIndex 语义）。
      pageNumbers.add(page);
    }
    final String document = mangaWindowDocument(
      pages,
      imgSrcs,
      mode: mode,
      readerPreferences: _settings.preferences,
      hoverKey: _host.navHostHoverLookupKeyFlag,
      readingModeLabel: switch (mode) {
        MangaReadingMode.spread => t.manga_reading_mode_spread,
        MangaReadingMode.pagedVertical => t.manga_reading_mode_vertical,
        MangaReadingMode.webtoon => t.manga_reading_mode_webtoon,
        MangaReadingMode.webtoonGaps => t.manga_reading_mode_gaps,
      },
      spreadDirection: _settings.spreadDirection,
      spreadGutterPx: _navigator.spreadGutterPx,
      zoomPercent: navigation.zoomPercent,
      // 静止倍率 = 设置里的默认缩放；会话里捏出来的放大不算（BUG-3633）。
      restZoomPercent: _settings.restZoomPercent,
      inlineSelectionJs: inlineSelectionJs,
      pageSpreadIndices: pageSpreadIndices,
      pagesPerSpread: pagesPerSpread,
      pageNumbers: pageNumbers,
      currentSpread: navigation.currentSpread,
      restoreFraction: isWebtoon ? navigation.restoreFraction : 0,
      enableMouseTextSelection:
          Platform.isLinux || Platform.isWindows || Platform.isMacOS,
      documentGeneration: navigation.documentGeneration,
      ocrPageIndices: keptPages,
      zoomSensitivity: _settings.zoomSensitivity,
      pageAnimation: _settings.effectivePageAnimation,
      pageAnimationSpeed: _settings.pageAnimationSpeed,
      followDrag: _settings.pageTurnFollowDrag,
      swipeSensitivity: _settings.swipeSensitivity,
      tapZonePaging: _settings.tapZonePaging,
      tapZoneLayout: _settings.tapZoneLayout,
      backgroundCss: _settings.backgroundCss(context),
      // 缩放方式 / 长条边距 / 反转 / 裁边 / 宽页处理 / 识别范围这些视觉项由
      // mangaWindowDocument 直接从 readerPreferences 取（传了 readerPreferences 时
      // 同名参数一律被它覆盖），这里不再逐项传镜像（manga-19）。
      // 这个值是**双击判定窗口**（`isDouble = now - lastTapT <= DBL_MS`），不是动画
      // 时长——关掉「双击缩放动画」不该把双击手势本身废掉（传 0 会被 clamp 成
      // 100ms，常人两击根本打不进这个窗口）。动画开关走 animateDoubleTap，JS 侧的
      // 注释也是这么写的。
      doubleTapAnimationMs: 300,
      // 页图按显示尺寸降采样 / 画质缩放（BUG-4704）对所有页会话都开。在线直读章还没取到的
      // 页在 payload 里是占位尺寸，标成 geometryPendingPages：先挂原图，真实尺寸回填后
      // 页面脚本再换降采样图；已测出尺寸的页（落点页、取到过的页）直接按显示宽度取图。
      fitImagesToDisplay: true,
      geometryPendingPages: _geometryPendingPages(pageNumbers),
      // 气泡放大浮层：展开走 spatial default、收起走 effects default；减弱动态效果
      // 时归零（墨水屏在脚本里按阅读器偏好另判）。
      bubbleZoomOpenMs: fushiMotionDuration(
        context,
        FushiMotion.medium,
      ).inMilliseconds,
      bubbleZoomCloseMs: fushiMotionDuration(
        context,
        FushiMotion.short,
      ).inMilliseconds,
      // 浮层角上按钮（「×」收起 / 「⤢」逐格读）跟随设计系统（契约给出 CSS）。
      bubbleZoomButtonCss: MangaChromeSkin.of(context).bubbleZoomButtonCss,
      bubbleZoomCloseLabel: t.manga_bubble_zoom_close,
      textStripLayout: _settings.textStripLayout,
      bubbleFocusLabel: t.manga_bubble_focus_enter,
      bubbleFocusResume: navigation.bubbleFocusResume,
      textStripEmptyLabel: t.manga_reader_bubble_text_strip_empty,
    );
    return (document: document, keptSpreads: keptSpreads.toSet());
  }

  /// 当前的导航输入（装载新窗口文档时用）。
  MangaWindowNavigation _currentNavigation(int documentGeneration) =>
      MangaWindowNavigation(
        documentGeneration: documentGeneration,
        currentSpread: _navigator.currentSpread,
        restoreFraction: _navigator.currentFraction,
        zoomPercent: _settings.zoomPercent,
        bubbleFocusResume: _input.bubbleFocusResume,
      );

  /// 设置变更后屏上文档是否需要重载（manga-13）。常亮、音量键、全屏、自动识别
  /// 触发方式这类不进文档的项改了，文档逐字不变，不再整份重载、重取页图。
  /// 有装载在飞时一律重载：在飞那份是按发起时的旧设置建的。
  bool documentStaleAfterSettingsChange() {
    if (_navigating || _host.navHostPayload == null) return true;
    final String inlineSelectionJs = ReaderSelectionScripts.source();
    return !_loadedDocument.matches(
      (MangaWindowNavigation navigation) =>
          _buildDocument(inlineSelectionJs, navigation: navigation).document,
    );
  }

  /// （重）加载当前 spread 的窗口文档。设置在飞守卫，让并发翻页不能交叠 loadData；
  /// [_loadedSpreads]（建完文档即同步赋值）只在本次成功后生效，失败回滚为旧文档的
  /// 集合（否则 translateX 目标缺失、transform 归 0）。
  Future<void> load() async {
    // 在飞的加载装的是它发起那一刻的 payload / spread 快照。后到的重装请求（换章、
    // 改设置）不能直接丢掉——丢了屏上就停在旧文档——等它收尾再按当前状态重装。
    while (_navigating) {
      final Completer<void>? inFlight = _loadDone;
      if (inFlight == null) return;
      _loadWaiters++;
      try {
        await inFlight.future;
      } finally {
        _loadWaiters--;
      }
      if (!_host.navHostAlive) return;
    }
    final InAppWebViewController? controller = _host.navHostWebView;
    if (_host.navHostPayload == null || controller == null) return;
    _navigating = true;
    final Completer<void> done = _loadDone = Completer<void>();
    final Set<int> previousLoaded = Set<int>.of(_loadedSpreads);
    final MangaWindowLoadTicket ticket = _gate.begin();
    String loadStage = 'buildDocument';
    final Timer stall = Timer(
      MangaReaderNavigator.turnStallLogAfter,
      () => _navigator.logTurnStall('window load', loadStage),
    );
    // 从这里起屏上文档不再确知（装载失败 / 被放弃时也不能拿旧快照判定「没变」）。
    _loadedDocument.invalidate();
    try {
      loadStage = 'loadData';
      final MangaWindowNavigation navigation = _currentNavigation(
        ticket.generation,
      );
      final ({String document, Set<int> keptSpreads}) built = _buildDocument(
        ReaderSelectionScripts.source(),
        navigation: navigation,
      );
      final String doc = built.document;
      _loadedSpreads = built.keptSpreads;
      // 要换掉的旧文档里的放大浮层 / 逐格读随之作废；落点已随导航输入交给新文档。
      _input.resetBubbleStateForNewDocument(navigation.bubbleFocusResume);
      await controller.loadData(
        data: doc,
        baseUrl: WebUri('https://$kMangaHost/'),
        mimeType: 'text/html',
        encoding: 'utf-8',
      );
      // WebView2's loadData Future only confirms navigation was accepted. The
      // old document can remain visible for another event-loop turn (or a
      // stale onLoadStop can arrive), so keep navigation locked until the
      // loaded document proves it owns this exact generation.
      loadStage = 'awaitDocumentGeneration';
      final MangaWindowLoadOutcome outcome = await ticket.outcome.timeout(
        const Duration(seconds: 10),
      );
      if (outcome == MangaWindowLoadOutcome.abandoned) {
        // 页面已在加载途中销毁（dispose 显式收尾）：不再碰页面，也不把它当
        // 失败上抛——调用方全是 unawaited，抛出等于未捕获异步异常（BUG-1171）。
        return;
      }
      _loadedDocument.record(doc, navigation);
      // 首窗图作为制卡卡图（ERRATA C2）；在跨页序列与当前跨页定型后解析。
      _navigator.documentLoaded();
    } catch (_) {
      _loadedSpreads = previousLoaded;
      rethrow;
    } finally {
      stall.cancel();
      _gate.finish(ticket);
      _navigating = false;
      done.complete();
      // 有重装在排队时不 drain：排着的翻页要落在重装后的新文档上，由那次重装
      // 收尾时再放行。
      if (_loadWaiters == 0) _navigator.drainTurns();
    }
  }

  /// 当前窗口加载完成：记录当前页位置（文档脚本的就绪信号、onLoadStop 与 Windows 的
  /// onReceivedError-as-success 分支共用）。
  Future<void> markReady(InAppWebViewController controller) async {
    if (!_host.navHostAlive) return;
    Object? rawGeneration;
    try {
      rawGeneration = await controller.evaluateJavascript(
        source: 'window.__mangaDocumentGeneration',
      );
    } catch (_) {
      return;
    }
    // 入口闸门（BUG-1153）：这份文档必须自证就是当前 generation。
    if (!MangaWindowGeneration.isCurrent(rawGeneration, _gate.generation)) {
      return;
    }
    // 但入口比一次远远不够（BUG-1170）：下面几个 await 期间窗口可能被换掉
    // （10s 超时放弃旧窗口 → 新一轮 begin() 递增 generation 并换新锁），迟到的旧
    // 回调会解开**新**窗口的锁，导航锁被错误解除，WebView 还在加载旧内容就被判定
    // 就绪。所以这里取本次加载的凭据，每个 await 之后再复问一次归属。
    //
    // 两路就绪信号（文档脚本的 onMangaDocumentReady、load 事件后的 onLoadStop，
    // BUG-5495）各会进来一次：只有先认领到的那路往下做，另一路在这里停手。
    final MangaWindowLoadTicket? ticket = _gate.claimReady(
      MangaWindowGeneration.parse(rawGeneration),
    );
    if (ticket == null) return;
    try {
      await _applyReady(controller, ticket);
    } finally {
      // 中途抛错没收尾：交还认领，让另一路信号还能把这一代文档收尾。
      _gate.releaseReadyClaim(ticket);
    }
  }

  bool _owns(MangaWindowLoadTicket ticket) =>
      _host.navHostAlive && _gate.owns(ticket);

  /// [markReady] 认领到 [ticket] 之后的收尾：装键桥 / 鼠标桥、把视口落到当前跨页、
  /// 补 OCR，最后解开导航锁。每个 await 之后复问归属（BUG-1170）。
  Future<void> _applyReady(
    InAppWebViewController controller,
    MangaWindowLoadTicket ticket,
  ) async {
    await controller.evaluateJavascript(source: mangaNavigationKeyBridgeScript);
    if (!_owns(ticket)) return;
    await controller.evaluateJavascript(source: mangaPanKeyBridgeScript);
    if (!_owns(ticket)) return;
    // 命令键桥：键表按当前绑定实时生成，改键后换窗即生效（与鼠标桥同理）。弹窗动作的
    // 键只在有可见弹窗时截获（BUG-5968），装好后按当前可见性补推开关。
    await controller.evaluateJavascript(
      source: mangaCommandKeyBridgeScript(
        mangaCommandKeyBridgeTokens(_registry),
        popupKeys: mangaPopupKeyBridgeTokens(_registry),
      ),
    );
    if (!_owns(ticket)) return;
    _popupKeySync.documentReady();
    // 鼠标桥：只在**指针归 WebView** 的平台装。Windows 上指针先到 Flutter，页面根
    // Listener（[MangaReaderInputController.handlePointerDown]）已经接住，再装一份就会
    // 双触发。按钮表按当前绑定实时生成，改绑后换窗即生效。
    if (!hostOwnsWebViewPointerInput) {
      await controller.evaluateJavascript(
        source: mangaMouseBridgeScript(mangaMouseBridgeButtons(_registry)),
      );
      if (!_owns(ticket)) return;
    }
    final int spread = _navigator.currentSpread;
    if (_navigator.mode.isContinuous) {
      await controller.evaluateJavascript(
        source:
            'window.__mangaScrollToSpread && '
            'window.__mangaScrollToSpread($spread, ${_navigator.currentFraction});',
      );
    } else {
      await controller.evaluateJavascript(
        source:
            'window.__mangaApplyTranslate && '
            'window.__mangaApplyTranslate($spread);',
      );
    }
    if (!_owns(ticket)) return;
    // OCR may have completed after loadData captured the payload but before
    // this generation became ready. Reconcile only the current viewport so
    // those results cannot disappear until the next page turn.
    final Object? visiblePages = await controller.evaluateJavascript(
      source: 'window.__mangaVisiblePages && window.__mangaVisiblePages();',
    );
    if (!_owns(ticket)) return;
    if (_navigator.mode.isContinuous && visiblePages is List) {
      _viewportOcrPages = visiblePages
          .whereType<num>()
          .map((num page) => page.toInt())
          .toList();
    }
    for (final int pageIndex in _visibleOverlayPages()) {
      final MokuroImage page = _host.navHostPayload!.images[pageIndex];
      if (page.blocks.isNotEmpty) await replacePageOcrOverlay(pageIndex, page);
      if (!_owns(ticket)) return;
    }
    _gate.complete(ticket, MangaWindowLoadOutcome.ready);
    _navigator.windowReady();
  }

  /// [pages]（整卷页码）里真实尺寸还不知道的页：只有在线直读章才有，其余页会话的
  /// manga.json 尺寸都可信，返回 null。
  Set<int>? _geometryPendingPages(Iterable<int> pages) {
    final MangaReaderSession? session = _host.navHostPageSession;
    if (session is! OnlineMangaReaderSession) return null;
    return <int>{
      for (final int page in pages)
        if (!session.hasMeasuredDimensions(page)) page,
    };
  }

  /// 视口里的页（连续模式按 JS 报告的视口，分页模式按当前 entry）。窗口就绪时据此
  /// 补挂已有的 OCR 框。
  List<int> _visibleOverlayPages() {
    final MokuroPayload? payload = _host.navHostPayload;
    if (payload == null) return <int>[];
    final (int start, int end) = _navigator.visiblePageRange();
    final List<int>? viewport = _viewportOcrPages;
    final Iterable<int> pages = _navigator.mode.isContinuous && viewport != null
        ? viewport
        : <int>[for (int page = start; page < end; page++) page];
    return pages
        .where((int page) => page >= 0 && page < payload.images.length)
        .toList();
  }

  /// 替换一页的 OCR 覆盖层（整卷 / 直读识别出结果、窗口就绪补挂）。
  Future<void> replacePageOcrOverlay(int pageIndex, MokuroImage page) async {
    final String boxes = mangaOcrBoxesHtml(page);
    final String textBoxSig = mangaTextBoxSignature(mangaTextBoxesOf(page));
    await _host.navHostWebView?.evaluateJavascript(
      source:
          'window.__mangaReplaceOcr && '
          'window.__mangaReplaceOcr($pageIndex, ${jsonEncode(boxes)}, '
          '${jsonEncode(textBoxSig)});',
    );
    _host.navHostUpscaleAfterOcrChange(pageIndex);
  }

  /// Keep one spread worth of precise OCR hit targets in the stable manga
  /// document. All page images stay in the same lazy-loaded strip, so changing
  /// spreads never destroys the WebView document (and therefore never creates
  /// a keyboard-input gap). Dense magazines remain bounded because character
  /// nodes from the previous spread are removed before the new ones are added.
  Future<void> replaceSpreadOcr(int spreadIndex) async {
    final InAppWebViewController? controller = _host.navHostWebView;
    final MokuroPayload? payload = _host.navHostPayload;
    final List<MangaSpreadEntry> spreads = _navigator.spreads;
    if (controller == null ||
        payload == null ||
        spreadIndex < 0 ||
        spreadIndex >= spreads.length) {
      return;
    }
    final Set<int> spreadIndices = mangaWindowRange(
      spreadCount: spreads.length,
      current: spreadIndex,
      radius: _navigator.mode.isContinuous ? 1 : _kWindowRadius,
    ).toSet();
    final Set<int> pageIndices = <int>{
      for (final int index in spreadIndices) ...spreads[index].pageIndices,
    };
    final Map<String, String> htmlByPage = <String, String>{
      for (final int pageIndex in pageIndices)
        if (pageIndex >= 0 && pageIndex < payload.images.length)
          '$pageIndex': mangaOcrBoxesHtml(payload.images[pageIndex]),
    };
    await controller.evaluateJavascript(
      source:
          '''
(function(){
  var keep = new Set(${jsonEncode(pageIndices.toList())});
  var htmlByPage = ${jsonEncode(htmlByPage)};
  // OCR 层要换：气泡放大浮层里是旧 OCR 的克隆，先收起。
  if (window.__mangaBubbleZoomClose) window.__mangaBubbleZoomClose();
  document.querySelectorAll('.manga-page').forEach(function(page){
    var index = Number(page.getAttribute('data-page'));
    if (!keep.has(index)) {
      if (page.getAttribute('data-ocr-loaded') === '1') {
        page.querySelectorAll('.ocr-box').forEach(function(node){ node.remove(); });
        page.setAttribute('data-ocr-loaded', '0');
      }
      return;
    }
    if (page.getAttribute('data-ocr-loaded') === '1') return;
    (page.querySelector('.manga-source') || page).insertAdjacentHTML('beforeend', htmlByPage[String(index)] || '');
    page.setAttribute('data-ocr-loaded', '1');
  });
  if (window.__mangaTextStripRefresh) window.__mangaTextStripRefresh();
  ${_host.navHostReadAloudReapplyJs}
})();
''',
    );
    _loadedSpreads = spreadIndices;
  }
}
