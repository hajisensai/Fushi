/// 漫画阅读页的翻页导航（L4 拆漫画页 State 第三轮 2/2）：阅读模式与跨页排布、当前
/// 位置、翻页队列、跳页、条漫滚动、换章，以及跳页对话框与导航面板（章节 / 页面 / 书签）的入口。
///
/// 原先散在 `_MangaFushiPageState` 里：字段 `_mode`、`_spreads`、`_pageLayout`、
/// `_spreadGutterPx`、`_spreadAnchorPage`、`_currentSpread` / `_currentPage` /
/// `_currentFraction`、`_pageNotifier`、`_turnQueue`、`_turnStage`、
/// `_einkTurnPendingOnWindowReady`、`_edgeToastShown`、`_switchingChapter` /
/// `_switchingChapterTarget`、`_currentPageImagePath`；方法 `_viewportIsLandscape`、
/// `_resolveSpreadGutter`、`_resolveLayout`、`_soloPagesFor`、`_buildSpreadsFor`、
/// `_anchorSpreadShiftAtCurrentPage`、`_applySpreadLayoutIfChanged`、
/// `_rebuildSpreadsPreservingPage`、`_visiblePageRange`、`_noteVisiblePages`、
/// `_logTurnStall`、`_onMangaTurn`、`_applyMangaTurnStep(Stages)`、
/// `_commitMangaSpread`、`_noteEinkPageTurn`、`_jumpToPageAnchor`、`_onMangaScroll`、
/// `_jumpToPage`、`_updateCurrentPageImagePath`、`_recordProgress`、
/// `_onReachedChapterEdge(Unguarded)`、`_switchToChapter`、
/// `_goToAdjacentChapter(Unguarded)`、`_showChapterPicker(Unguarded)`、
/// `_showPageJumpDialog`、`_showPageGrid`、`_pageThumbnail`、`_currentScreenPages`、
/// `_toggleReadingMode`、`_currentMangaPageFile`、`_mangaPageFileAt`。
///
/// 窗口文档的生成、装载与就绪收尾归 [MangaWindowDocumentLoader]（[window]），本对象
/// 持有它；页面只经 [MangaReaderNavigatorHost] 给正文、WebView 与几个兄弟子域的钩子。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebViewController;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/reader/manga_page_provider.dart';
import 'package:fushi/src/media/manga/reader/online_manga_reader_session.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_navigation_panel.dart';
import 'package:fushi/src/media/manga/reader/manga_page_thumbnail_prefetcher.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_study_stats.dart';
import 'package:fushi/src/media/manga/reader/page/manga_bookmarks_controller.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_prefetcher.dart';
import 'package:fushi/src/media/manga/reader/page/manga_panel_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_progress_recorder.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_chrome_layer.dart'
    show showMangaPageJumpDialog;
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_study_session.dart';
import 'package:fushi/src/media/manga/reader/page/manga_window_document_loader.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_stats_position.dart'
    show ReaderPositionSnapshot;
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/adaptive/fushi_fold_posture.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart' show Bookmark;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart'
    show downloadedChapterKeys;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart';

/// 翻页导航（及其持有的窗口文档装载器）向页面要的东西。
abstract interface class MangaReaderNavigatorHost {
  /// 页面还挂着（`State.mounted`）。
  bool get navHostAlive;

  /// 解析布局（视口横竖、折叠姿态）、生成文档（动效时长、皮肤）与弹面板的 context。
  BuildContext get navHostContext;

  /// 正文 WebView（只在挂着时非 null）。
  InAppWebViewController? get navHostWebView;

  /// 当前正文、页图根目录与页会话（开书 / 换章由装载器换上）。
  MokuroPayload? get navHostPayload;
  String? get navHostImagesDir;
  MangaReaderSession? get navHostPageSession;

  /// 本次页会话的代次与卷作用域（编进页图 URL）。
  int get navHostPageSessionGeneration;
  String? get navHostPageScope;

  /// 当前书行。
  EpubBookRow? get navHostBookRow;

  /// 「本章未下载」态（换章直读失败时退到这里，没有正文）。
  bool get navHostChapterNotDownloaded;

  /// 本书的书签（导航面板的「书签」段）。
  MangaBookmarksController get navHostBookmarks;

  /// 本书封面（与书架同一张）；没有为 null。
  ImageProvider? get navHostCover;

  /// 读一页大约多少毫秒（与统计面板「预计读完」同一口径）；样本不够为 null。
  Future<double?> navHostMsPerPage();

  /// 来源回看态（换章不写书架当前章）。
  bool get navHostSourceReviewActive;

  /// 导航状态变了：页面重建。
  void navHostChanged();

  /// 第 [page] 页已缓存的超分结果标签（编进页图 URL；没有为 null）。
  String? navHostUpscaleTag(int page);

  /// 位置落定在 [page]：给它和邻页排超分。
  void navHostUpscaleAround(int page);

  /// 第 [page] 页的 OCR 层换了：超分文本框跟着重算。
  void navHostUpscaleAfterOcrChange(int page);

  /// 替换 OCR 层之后要补跑的朗读高亮脚本。
  String get navHostReadAloudReapplyJs;

  /// 当前用卷页翻页（分页模式且实际动画为卷页）。
  bool get navHostCurlEnabled;

  /// 卷页翻一页（Flutter 覆盖层播动画，提交时回到 [MangaReaderNavigator.commitSpread]）。
  Future<void> navHostCurlTurn({required bool forward});

  /// 非连续跳转前压「跳转回退」历史的出发点。
  void navHostRecordJumpDeparture({
    required JumpSource source,
    int? targetPage,
  });

  /// 读者真翻了一页（墨水屏「每 N 页全刷」计数）。
  void navHostNotePageTurn();

  /// 正文窗口就绪：键盘焦点收回正文。
  void navHostContentReady();

  /// 悬停查词按住的键在 `MouseEvent` 上的字段名（`HoverLookupModifier.jsEventFlag`），
  /// 写进窗口文档。
  String get navHostHoverLookupKeyFlag;

  /// 悬停查词按住的键的 `KeyboardEvent.key`（`HoverLookupModifier.jsKeyName`），
  /// 写进窗口文档。
  String get navHostHoverLookupKeyName;
}

/// 漫画阅读页翻页导航的唯一持有者。
class MangaReaderNavigator {
  MangaReaderNavigator({
    required MangaReaderNavigatorHost host,
    required MangaReaderSettingsController settings,
    required MangaReaderInputController input,
    required MangaPanelNavigator panels,
    required MangaStudySession study,
    required MangaProgressRecorder progress,
    required MangaChapterPrefetcher chapters,
    required MangaChapterLoader loader,
    required FushiDatabase database,
    required PreferencesRepository prefs,
    required FushiShortcutRegistry registry,
    required String bookKey,
  }) : _host = host,
       _settings = settings,
       _input = input,
       _panels = panels,
       _study = study,
       _progress = progress,
       _chapters = chapters,
       _loader = loader,
       _database = database,
       _prefs = prefs,
       _bookKey = bookKey {
    window = MangaWindowDocumentLoader(
      host: host,
      navigator: this,
      settings: settings,
      input: input,
      registry: registry,
    );
  }

  final MangaReaderNavigatorHost _host;
  final MangaReaderSettingsController _settings;
  final MangaReaderInputController _input;
  final MangaPanelNavigator _panels;
  final MangaStudySession _study;
  final MangaProgressRecorder _progress;
  final MangaChapterPrefetcher _chapters;
  final MangaChapterLoader _loader;
  final FushiDatabase _database;
  final PreferencesRepository _prefs;
  final String _bookKey;

  /// 窗口文档的生成、装载与就绪收尾。
  late final MangaWindowDocumentLoader window;

  MangaReadingMode _mode = MangaReadingMode.spread;
  List<MangaSpreadEntry> _spreads = <MangaSpreadEntry>[];

  /// 最近一次实际生效的布局（由 [_buildSpreadsFor] 记账），视口变化只在解析结果
  /// 真变时才重建跨页序列，避免键盘弹出等无关 metrics 抖动。
  MangaPageLayout _pageLayout = MangaPageLayout.single;

  /// 当前生效的双页铰链缝（逻辑像素，[fushiHingeGutterPx]）；与 [_pageLayout] 同时
  /// 在 [_buildSpreadsFor] 定下，窗口文档按它给两页之间留缝。
  double _spreadGutterPx = 0;

  /// 双页配对锚点（页索引，-1 = 无；见 [buildMangaSpreads] 的 `anchorPage`）。
  /// 会话状态、按卷：换卷 / 换章（[resetForNewVolume]）清掉。由两处设定：单页→双页
  /// （旋转 / 切双页）时取当前聚焦页做一对的前页；在宽页之后的段里拨「错开一页」时
  /// 取当前对的前页，让偏移作用到眼前这一段（反馈 haetN22fJI）。
  int _spreadAnchorPage = -1;

  int _currentSpread = 0;
  int _currentPage = 0;
  double _currentFraction = 0;

  /// 页码指示器专用（避免 webtoon 滚动高频重建整棵 Stack / WebView）。
  final ValueNotifier<int> _pageNotifier = ValueNotifier<int>(0);

  /// 所有翻页输入经它串行化，避免快速反向操作交叠 DOM 更新。
  final MangaTurnQueue _turnQueue = MangaTurnQueue();

  /// 翻页 / 换窗卡顿诊断（BUG-3623）：一步超过 [turnStallLogAfter] 还没返回就
  /// 记一条日志（卡在哪个 await + 闸门状态），**只记录不干预**。翻页队列是串行的，
  /// 任何一步永不返回都会让之后所有滚轮 / 点击 / 滑动翻页静默失效直到重进，
  /// 而那种挂起不抛异常、不进 error_log，此前无从定位。
  String _turnStage = 'idle';
  static const Duration turnStallLogAfter = Duration(seconds: 5);

  /// 「已经是最新 / 第一章了」这一章内是否已经提示过。开新章时归零。
  bool _edgeToastShown = false;

  /// 墨水屏「每 N 页全刷」：翻页撞章边界换了章，这一页要等新章窗口就绪才计——在
  /// 装载之前计会全刷到还没装好图的画面上。
  bool _einkTurnPendingOnWindowReady = false;

  /// 正在换章：挡住换章期间的翻页与重复触发。
  bool _switchingChapter = false;

  /// 正在换去的章（[switchingChapter] 期间有效），加载指示上显示它的章名。
  int? _switchingChapterTarget;

  /// 旧选区 payload 的制卡卡图回退：当前 spread 首页图的绝对文件路径。新 payload
  /// 会以查词控制器记下的命中页精确定位 OCR 命中的页，不能用此值覆盖。
  String? _currentPageImagePath;

  MangaReadingMode get mode => _mode;
  List<MangaSpreadEntry> get spreads => _spreads;
  int get currentSpread => _currentSpread;
  int get currentPage => _currentPage;
  double get currentFraction => _currentFraction;
  double get spreadGutterPx => _spreadGutterPx;
  bool get switchingChapter => _switchingChapter;
  int? get switchingChapterTarget => _switchingChapterTarget;
  String? get currentPageImagePath => _currentPageImagePath;

  /// 当前页（页码指示器、伴屏、朗读据此跟随）。
  ValueListenable<int> get page => _pageNotifier;

  /// 翻页队列、窗口装载或换章还在进行。
  bool get turnInFlight =>
      !_turnQueue.isIdle || window.navigating || _switchingChapter;

  /// 翻页队列排空（WebView 键桥据此等上一步翻完）。
  Future<void> get turnsIdle => _turnQueue.whenIdle;

  void dispose() {
    window.dispose();
    _pageNotifier.dispose();
  }

  void logTurnStall(String what, String stage) {
    ErrorLogService.instance.log(
      'MangaFushiPage.turnStall',
      StateError(
        '$what pending >${turnStallLogAfter.inSeconds}s: stage=$stage '
        'spread=$_currentSpread/${_spreads.length} '
        'navigating=${window.navigating} '
        'switchingChapter=$_switchingChapter '
        'pendingDelta=${_turnQueue.pendingDelta} '
        'draining=${_turnQueue.isDraining} mode=${_mode.name}',
      ),
      StackTrace.current,
    );
  }

  // ── 跨页排布 ─────────────────────────────────────────────────────────

  /// 当前视口是否横屏（宽 > 高）。自动布局的唯一判据。
  bool get _viewportIsLandscape {
    final Size size = MediaQuery.sizeOf(_host.navHostContext);
    return _settings.preferences.pageQuarterTurns.isOdd
        ? size.height > size.width
        : size.width > size.height;
  }

  /// 按当前折叠状态与布局解析铰链缝：只有双页才有「两页之间」。WebView 铺满窗口，
  /// 两页以窗口中线为界居中排列。
  double _resolveSpreadGutter(MangaPageLayout layout) {
    if (layout != MangaPageLayout.double ||
        _settings.preferences.pageQuarterTurns.isOdd) {
      return 0;
    }
    final BuildContext context = _host.navHostContext;
    return fushiHingeGutterPx(
      fold: FushiFoldState.of(context),
      contentCenterX: MediaQuery.sizeOf(context).width / 2,
    );
  }

  /// 解析当前应生效的页布局：webtoon 恒单页（竖滚流布局与双页互斥）；spread 按
  /// 偏好 + 视口横竖（[resolveMangaPageLayout] 纯函数）。
  MangaPageLayout _resolveLayout(MangaReadingMode mode) {
    if (mode.isContinuous) return MangaPageLayout.single;
    return resolveMangaPageLayout(
      preference: _settings.spreadPreference,
      isLandscape: _viewportIsLandscape,
      // 折叠姿态变化与窗口尺寸变化同走 didChangeMetrics → applySpreadLayoutIfChanged。
      bookPosture:
          _settings.preferences.pageQuarterTurns.isEven &&
          FushiFoldState.of(_host.navHostContext).hasSpine,
    );
  }

  /// 每页是否宽页（见开き），按 mokuro 已给的原始像素尺寸判定，不解码图片。
  /// 关闭「宽页独占」偏好时返回空表 = 全部按普通页配对。
  List<bool> _soloPagesFor(MokuroPayload payload) {
    if (!_settings.widePageSolo) return const <bool>[];
    return <bool>[
      for (final MokuroImage image in payload.images)
        isMangaWidePage(width: image.size.width, height: image.size.height),
    ];
  }

  /// 构建跨页序列。webtoon 每页独立；spread 模式按解析出的布局配对（双页两两配对，
  /// 奇数尾页独占；RTL 左右排序由覆盖层 direction:rtl 落实——DOM 序前一页序在右，
  /// 符合日漫右开本）。
  ///
  /// [MangaSpreadEntry] 的两条偏移来源：`spreadOffset` 是「封面算不算第 0 页」
  /// （各家扫描不统一，选错整卷左右页全反，默认 1 = 日漫惯例封面独占）；宽页表
  /// 让见开き页独占一屏并顺带把其后页序重新对齐。
  List<MangaSpreadEntry> _buildSpreadsFor(
    MokuroPayload payload,
    MangaReadingMode mode,
  ) {
    final MangaPageLayout layout = _resolveLayout(mode);
    _pageLayout = layout;
    _spreadGutterPx = _resolveSpreadGutter(layout);
    return buildMangaSpreads(
      payload.images.length,
      soloPages: _soloPagesFor(payload),
      layout: layout,
      spreadOffset: _settings.spreadOffset,
      anchorPage: _spreadAnchorPage,
    );
  }

  /// 装载器开章时按本章生效的模式拆跨页（按页面当前布局：横竖屏、单双页偏好）。
  List<MangaSpreadEntry> spreadsFor(
    MokuroPayload payload,
    MangaReadingMode mode,
  ) => _buildSpreadsFor(payload, mode);

  /// 换卷 / 换章：锚点是页索引，只对当前这一卷有效。
  void resetForNewVolume() => _spreadAnchorPage = -1;

  /// 书架条目选中了一章（换章前）：「已经是最后一章」提示归零。
  void shelfChapterSelected() => _edgeToastShown = false;

  /// 换上装好的一章：模式、跨页与恢复位置（页面在同一次重建里换上书行与正文）。
  /// 页码指示器等页面把本章其余状态换齐后再由 [publishCurrentPage] 通知。
  void adopt(MangaLoadedChapter chapter) {
    window.resetViewport();
    _mode = chapter.mode;
    _spreads = chapter.spreads;
    _currentSpread = chapter.restoredSpread;
    _currentPage = mangaFirstPageOfSpread(
      chapter.spreads,
      chapter.restoredSpread,
    );
    _currentFraction = chapter.restoredFraction;
  }

  /// 把当前页交给页码指示器（换章落在同一页号时不会触发通知）。
  void publishCurrentPage() => _pageNotifier.value = _currentPage;

  /// 拨「错开一页」前调用：当前页落在宽页之后、还没有锚点的段里时，偏移本来作用
  /// 不到这一段（只管首段与锚点段），先把「当前对的前页」记成锚点——按旧偏移它与
  /// 现状一致，偏移一翻，这一段就跟着错开。
  void anchorSpreadShiftAtCurrentPage() {
    final MokuroPayload? payload = _host.navHostPayload;
    if (payload == null || _pageLayout != MangaPageLayout.double) return;
    final int page = mangaFirstPageOfSpread(_spreads, _currentSpread);
    final List<bool> solo = _soloPagesFor(payload);
    final int pageCount = payload.images.length;
    final (int, int)? run = mangaSpreadRunOf(page, pageCount, solo);
    if (run == null || run.$1 == 0) return;
    if (_spreadAnchorPage >= run.$1 && _spreadAnchorPage < run.$2) return;
    _spreadAnchorPage = mangaSpreadAnchorLeading(
      page,
      pageCount: pageCount,
      spreadOffset: _settings.spreadOffset,
      soloPages: solo,
    );
  }

  /// 视口 / 折叠姿态变了（didChangeMetrics 之后一帧）：解析出的布局或铰链缝与当前
  /// 不同才重建跨页序列并保持当前页。
  Future<void> applySpreadLayoutIfChanged() async {
    final MokuroPayload? payload = _host.navHostPayload;
    if (payload == null || _mode != MangaReadingMode.spread) return;
    final MangaPageLayout layout = _resolveLayout(_mode);
    // 横屏双页时半开 / 展平不改变单双页，但铰链缝变了也要重挂文档。
    if (layout == _pageLayout &&
        _resolveSpreadGutter(layout) == _spreadGutterPx) {
      return;
    }
    await _rebuildSpreadsPreservingPage(payload);
  }

  /// 单双页偏好变了：解析出的布局与当前不同才重建。
  Future<void> spreadPreferenceChanged() async {
    final MokuroPayload? payload = _host.navHostPayload;
    if (payload == null || _mode != MangaReadingMode.spread) return;
    if (_resolveLayout(_mode) != _pageLayout) {
      await _rebuildSpreadsPreservingPage(payload);
    }
  }

  /// 以新布局重建跨页序列：保持当前 spread 首页所在页，重挂窗口文档并落一次进度
  /// （sectionIndex 仍是 spread 首页页码，语义不变）。
  Future<void> _rebuildSpreadsPreservingPage(MokuroPayload payload) async {
    final int currentPage = mangaFirstPageOfSpread(_spreads, _currentSpread);
    // 单页→双页（旋转 / 切双页）：以此刻聚焦的那页定位配对，它做一对的前页
    // （阅读方向上先读的那侧：右开本在右、左开本在左），而不是按全卷奇偶把它
    // 配到后页、画面跳成「上一页 + 这页」（反馈 haetN22fJI）。
    if (_pageLayout == MangaPageLayout.single &&
        _resolveLayout(_mode) == MangaPageLayout.double) {
      _spreadAnchorPage = mangaSpreadAnchorLeading(
        currentPage,
        pageCount: payload.images.length,
        spreadOffset: _settings.spreadOffset,
        soloPages: _soloPagesFor(payload),
      );
    }
    final List<MangaSpreadEntry> spreads = _buildSpreadsFor(payload, _mode);
    // 同一页换单元边界（单页↔双页）不是翻页：下一次 arrive 只替换边界、不结算。
    _study.rebaseOnNextArrive();
    _spreads = spreads;
    _currentSpread = mangaSpreadIndexForPage(spreads, currentPage);
    _currentPage = mangaFirstPageOfSpread(spreads, _currentSpread);
    _host.navHostChanged();
    _pageNotifier.value = _currentPage;
    await window.load();
    _updateCurrentPageImagePath();
    recordProgress();
  }

  /// 偏好重读后按 [nextMode] 与新的跨页偏移重排（[MangaReaderSettingsHost.settingsHostRelayout]）。
  /// 返回是否真的重排了；重排时位置保留在当前跨页首页。
  bool relayoutForPreferences(
    MangaReadingMode nextMode, {
    required bool spreadOffsetChanged,
  }) {
    final MokuroPayload? payload = _host.navHostPayload;
    if (payload == null) return false;
    final MangaPageLayout layout = _resolveLayout(nextMode);
    if (nextMode == _mode &&
        !spreadOffsetChanged &&
        layout == _pageLayout &&
        _resolveSpreadGutter(layout) == _spreadGutterPx) {
      return false;
    }
    final int currentPage = mangaFirstPageOfSpread(_spreads, _currentSpread);
    final List<MangaSpreadEntry> spreads = _buildSpreadsFor(payload, nextMode);
    _study.rebaseOnNextArrive();
    _mode = nextMode;
    _spreads = spreads;
    _currentSpread = mangaSpreadIndexForPage(spreads, currentPage);
    _currentPage = currentPage;
    _currentFraction = 0;
    return true;
  }

  /// 偏好重读收尾（[MangaReaderSettingsHost.settingsHostReloadAfterPreferences]）。
  Future<void> reloadAfterPreferences({required bool relayout}) async {
    if (relayout) {
      // 跨页配对变了：分镜光标指着旧跨页的条目，与 [toggleReadingMode] 同样作废。
      _panels.reset();
      _pageNotifier.value = _currentPage;
      noteVisiblePages();
      await window.load();
      if (!_host.navHostAlive) return;
      _updateCurrentPageImagePath();
    } else if (window.documentStaleAfterSettingsChange()) {
      // 视觉项（缩放模式 / 裁边 / 长条边距 / 反转 / tapZone / 背景）都编进窗口
      // 文档，重新加载当前窗口即生效。
      await window.load();
      if (!_host.navHostAlive) return;
    }
    // 模式 / 方向 / 跨页偏移改了都可能换掉当前跨页：当场预热（已检测过的页走缓存，
    // 门控拒绝条漫与关着的分镜导航），不等下一次翻页再懒检测。
    _panels.prewarm();
  }

  /// 页内切换 spread / webtoon，并把用户覆盖写进 `EpubBooks.mangaReadingMode`
  /// （之后开书恒用覆盖值，不再自动判定）。跨布局保当前页。
  Future<void> toggleReadingMode() async {
    final MokuroPayload? payload = _host.navHostPayload;
    final EpubBookRow? row = _host.navHostBookRow;
    if (row == null || payload == null) return;
    final MangaReadingMode next = mangaToggleReadingMode(_mode);
    final int currentPage = mangaFirstPageOfSpread(_spreads, _currentSpread);
    try {
      await (_database.update(
        _database.epubBooks,
      )..where(($EpubBooksTable t) => t.bookKey.equals(_bookKey))).write(
        EpubBooksCompanion(mangaReadingMode: Value<String?>(next.storageKey)),
      );
      if (row.uid.isNotEmpty) {
        // 局部改动走 patch：整行替换会把该书其余覆盖全抹掉，并经 LWW 同步给对端。
        await _database.patchMangaReaderOverride(row.uid, <String, Object?>{
          'mode': next.storageKey,
          'autoMode': false,
        });
      }
    } catch (e, stack) {
      ErrorLogService.instance.log('MangaFushiPage.toggleMode', e, stack);
    }
    if (!_host.navHostAlive) return;
    final List<MangaSpreadEntry> spreads = _buildSpreadsFor(payload, next);
    // 同一页换单元边界（spread↔webtoon）不是翻页：只替换当前单元边界、不结算。
    _study.rebaseOnNextArrive();
    _mode = next;
    _spreads = spreads;
    _currentSpread = mangaSpreadIndexForPage(spreads, currentPage);
    _currentPage = currentPage;
    _currentFraction = 0;
    _host.navHostChanged();
    _panels.reset();
    _pageNotifier.value = _currentPage;
    noteVisiblePages();
    await window.load();
    // 布局变化会换掉当前 spread 背后的页（ERRATA C2）。
    _updateCurrentPageImagePath();
    // 换了模式就换了跨页配对：新代际下的当前跨页当场预热（条漫由门控拒绝）。
    _panels.prewarm();
    FushiToast.show(
      msg: next == MangaReadingMode.webtoon
          ? t.manga_reading_mode_webtoon
          : t.manga_reading_mode_spread,
    );
  }

  // ── 位置 ────────────────────────────────────────────────────────────

  /// 当前可见页的页号半开区间：spread 模式取当前 entry 的页（升序、连续），
  /// webtoon 只有真正成为「当前页」的那页。
  (int, int) visiblePageRange() {
    if (!_mode.isContinuous &&
        _currentSpread >= 0 &&
        _currentSpread < _spreads.length) {
      final List<int> pages = _spreads[_currentSpread].pageIndices;
      return (pages.first, pages.last + 1);
    }
    return (_currentPage, _currentPage + 1);
  }

  /// [pageIndex] 是否属于屏上的当前跨页（条漫里每个跨页单元就是一页）。
  bool isPageOnScreen(int pageIndex) {
    final int spread = _currentSpread;
    if (spread < 0 || spread >= _spreads.length) return false;
    return _spreads[spread].pageIndices.contains(pageIndex);
  }

  /// 位置落定：把当前可见页交给学习统计会话（[MangaStudySession.arrive]）。
  void noteVisiblePages() {
    final (int start, int end) = visiblePageRange();
    // 控制条计时键随暂停旗换图标。
    if (_study.arrive(start, end) && _host.navHostAlive) _host.navHostChanged();
  }

  /// 进度唯一收口：写页码指示器、交学习会话、排超分 / 预下载下一话、防抖落库。
  void recordProgress() {
    // 所有调用点都在若干 await 之后（翻页 / 滚动 / 窗口就绪），迟到的回调必须在这里
    // 被挡掉，否则 ValueNotifier used after being disposed，并留下 dispose 之后才
    // 触发的泄漏定时器（BUG-1171）。
    if (!_host.navHostAlive) return;
    final (int page, double fraction) = mangaProgressForSpread(
      _spreads,
      _currentSpread,
      webtoonFraction: _currentFraction,
      isWebtoon: _mode.isContinuous,
    );
    _currentPage = page;
    _pageNotifier.value = page;
    noteVisiblePages();
    _host.navHostUpscaleAround(page);
    unawaited(_chapters.maybePrefetchNext());
    _progress.schedule(page, fraction);
  }

  /// 解析当前 spread 首页图的绝对文件路径，作为 Anki 卡图（ERRATA C2）。加载 / 翻页 /
  /// 滚动 / 切模式全路径调用；缺文件 / 解析失败置 null（卡图省略而非坏引用）。
  void _updateCurrentPageImagePath() {
    final MokuroPayload? payload = _host.navHostPayload;
    final String? imagesDir = _host.navHostImagesDir;
    if (payload == null || imagesDir == null || _spreads.isEmpty) {
      _currentPageImagePath = null;
      return;
    }
    final int page = mangaFirstPageOfSpread(_spreads, _currentSpread);
    if (page < 0 || page >= payload.images.length) {
      _currentPageImagePath = null;
      return;
    }
    // 在线直读章还没取到的页 → null，制卡时再经 [currentPageFile] 现取。
    _currentPageImagePath = cachedMangaPageImage(
      payload,
      imagesDir,
      _host.navHostPageSession,
      page,
    );
  }

  /// 窗口文档装好（[MangaWindowDocumentLoader.load]）：卡图跟着新文档的当前跨页。
  void documentLoaded() => _updateCurrentPageImagePath();

  /// 窗口就绪（[MangaWindowDocumentLoader] 认领并收尾之后）：补计换章那一页的墨水屏
  /// 翻页、落一次进度、焦点收回正文。
  void windowReady() {
    if (_einkTurnPendingOnWindowReady) {
      _einkTurnPendingOnWindowReady = false;
      _host.navHostNotePageTurn();
    }
    recordProgress();
    // 正文就绪的确定性落焦：整页 autofocus 会抢在 WebView 内容就绪之前，焦点落在
    // 表面层；换窗（翻到下一个加载窗口）同样会重挂平台视图。这里在每个就绪落点
    // 补一次，让首开 / 换窗后第一次按方向键就作用在漫画上。
    _host.navHostContentReady();
  }

  /// 有重装在排队时不 drain：排着的翻页要落在重装后的新文档上，由那次重装收尾时
  /// 再放行。
  void drainTurns() {
    if (!_host.navHostAlive || _spreads.isEmpty) return;
    unawaited(
      _turnQueue.drain(
        // 与章边界那条 drain 同口径：换章期间排队的 step 直接丢掉。
        canApply: _canApplyTurn,
        applyStep: _applyTurnStep,
      ),
    );
  }

  bool _canApplyTurn() =>
      _host.navHostAlive && !window.navigating && !_switchingChapter;

  // ── 翻页 ────────────────────────────────────────────────────────────

  /// 翻一步：条漫按锚点滚到相邻页，分页进翻页队列（键盘 / 手柄 / 菜单同一入口）。
  Future<void> step({required bool forward}) {
    final String direction = forward ? 'next' : 'prev';
    return _mode.isContinuous ? _jumpToPageAnchor(direction) : turn(direction);
  }

  /// 按 [dir] 推进当前 spread（'next' = 页序 +1 / 'prev' = -1，clamp 到书范围）。
  /// 只 JS translateX；同步更新制卡卡图（ERRATA C2）并记进度。
  Future<void> turn(String dir) async {
    if (_spreads.isEmpty) return;
    // 换章装载期间的翻页输入一律丢弃（BUG-3221）。此前这里照常 enqueue：
    // canApply 只是让 drain 暂停，pendingDelta 却一直在累加——用户嫌换章卡、
    // 多滑了几下，新章一装好这些积攒的步数就被逐页消费，「加载完后它还真给
    // 往后翻几页」。这些输入是对着旧章 / 加载画面发的，对新章没有意义。
    if (_switchingChapter) return;
    final int delta = dir == 'next' ? 1 : -1;
    await _turnQueue.enqueue(
      delta,
      maxMagnitude: _spreads.length,
      // 换章期间必须停止 drain：换章是在 applyStep 里 await 的，队列里剩下的
      // step 会在新章上继续消费。长按翻页撞到章尾时，那意味着一次按键连跳好几
      // 章。换章开始时队列被清空（[switchToChapter]），换章期间的输入在上面
      // 就被丢掉，这里只负责暂停 drain。
      canApply: _canApplyTurn,
      applyStep: _applyTurnStep,
    );
  }

  Future<void> _applyTurnStep(int delta) async {
    _input.noteTurnStarted();
    final Timer stall = Timer(
      turnStallLogAfter,
      () => logTurnStall('turn step (delta=$delta)', _turnStage),
    );
    try {
      await applyTurnStepStages(delta);
    } finally {
      stall.cancel();
      _turnStage = 'idle';
    }
  }

  /// 翻页一步的各阶段：宽页半页、分镜、章边界、卷页、落到相邻跨页。卷页不可用时
  /// 卷页控制器以 [allowCurl] = false 回到这里走普通翻页。
  Future<void> applyTurnStepStages(int delta, {bool allowCurl = true}) async {
    if (_settings.preferences.splitWidePages && !_mode.isContinuous) {
      final InAppWebViewController? controller = _host.navHostWebView;
      final MangaReaderSession? session = _host.navHostPageSession;
      final int spread = _currentSpread;
      _turnStage = 'turnWithinPage';
      final Object? consumed = await controller?.evaluateJavascript(
        source:
            '(window.__mangaTurnWithinPage && '
            'window.__mangaTurnWithinPage(${delta > 0})) ? 1 : 0;',
      );
      // This runs inside the existing serialized turn queue. A half-page turn
      // consumes the step once; a replaced session must not receive its tail.
      if (!_host.navHostAlive ||
          !identical(controller, _host.navHostWebView) ||
          !identical(session, _host.navHostPageSession) ||
          spread != _currentSpread ||
          window.navigating ||
          _switchingChapter) {
        return;
      }
      if (MangaWindowGeneration.parse(consumed) == 1) return;
    }
    _turnStage = 'panelTurn';
    if (await _panels.tryTurn(delta > 0)) return;
    final int target = (_currentSpread + delta)
        .clamp(0, _spreads.length - 1)
        .toInt();
    if (target == _currentSpread) {
      // 到头了。v88 前这里就是死钳位直接 return——于是在线漫画读完最后一页就
      // 走不动了，既不翻章也没有任何提示，配合「书架永远开同一章」构成了
      // 「加入书架后只能看第一章」。现在到头 = 换章信号。
      _turnStage = 'chapterEdge';
      await _onReachedChapterEdge(delta);
      return;
    }
    // 卷页：Flutter 覆盖层播动画，提交那一刻才走 [commitSpread] 记账。
    if (allowCurl && _host.navHostCurlEnabled) {
      _turnStage = 'curl';
      await _host.navHostCurlTurn(forward: delta > 0);
      return;
    }
    await commitSpread(target);
  }

  /// 落到相邻跨页并记账（翻页一步的尾段；卷页提交也走这里）。卷页预览
  /// （`__mangaCurlPreview`）只挪了 strip 的像素位置、没改 CURRENT，所以翻页副作用
  /// （闪屏 / 换页复位缩放 / 重试失败页）在这里的 `__mangaApplyTranslate` 跑且只跑一次。
  Future<void> commitSpread(int target) async {
    _currentSpread = target;
    _panels.resetCursor();
    _turnStage = 'applyTranslate';
    await _host.navHostWebView?.evaluateJavascript(
      source: mangaApplyTranslateInvocation(target),
    );
    // 墨水屏「每 N 页全刷」只在读者真翻了一页时计：分页落到相邻跨页（这里）、条漫
    // 按键一步（[_jumpToPageAnchor]）、条漫滚动顶页换了（[onScroll]）、翻页撞章边界
    // 换章后新窗口就绪（[windowReady]）。开章 / 切单双页 / 切布局 / 跳页不是翻页，不计。
    _host.navHostNotePageTurn();
    _turnStage = 'replaceOcr';
    await window.replaceSpreadOcr(target);
    _updateCurrentPageImagePath();
    recordProgress();
    _panels.prewarm();
  }

  Future<void> _jumpToPageAnchor(String dir) async {
    if (_spreads.isEmpty || window.navigating) return;
    final int delta = dir == 'next' ? 1 : -1;
    final int target = (_currentSpread + delta)
        .clamp(0, _spreads.length - 1)
        .toInt();
    if (target == _currentSpread) return;
    _input.noteTurnStarted();
    _currentSpread = target;
    _currentFraction = 0;
    await _host.navHostWebView?.evaluateJavascript(
      source:
          'window.__mangaScrollToSpread && '
          'window.__mangaScrollToSpread($target, 0);',
    );
    _host.navHostNotePageTurn();
    await window.replaceSpreadOcr(target);
    _updateCurrentPageImagePath();
    recordProgress();
  }

  /// webtoon 滚动报告：从 JS 量得的视口更新页内 fraction + 当前页 / spread。
  /// 整本单文档，滚动**绝不**重载——只更新进度与制卡卡图。fraction 是视口顶所在页的
  /// **页内**归一化偏移（与 `__mangaScrollToSpread` 恢复口径一致）。
  Future<void> onScroll(String payloadJson) async {
    if (!_mode.isContinuous || _spreads.isEmpty) return;
    final Object? decoded = jsonDecode(payloadJson);
    if (decoded is! Map) return;
    final Object? visible = decoded['visiblePages'];
    final List<int>? viewportPages = visible is List
        ? visible.whereType<num>().map((num page) => page.toInt()).toList()
        : null;
    final double fraction = (decoded['fraction'] as num?)?.toDouble() ?? 0;
    final int topSpread =
        ((decoded['topPage'] as num?)?.toInt() ?? _currentSpread)
            .clamp(0, _spreads.length - 1)
            .toInt();
    _currentFraction = fraction.clamp(0.0, 1.0);
    final bool spreadChanged = topSpread != _currentSpread;
    _currentSpread = topSpread;
    if (spreadChanged) _host.navHostNotePageTurn();
    await window.followViewport(topSpread, viewportPages);
    if (spreadChanged) _updateCurrentPageImagePath();
    recordProgress();
  }

  /// 跳到 1 起页码 [oneBasedPage]。[fraction]：webtoon 的页内归一化偏移（只有
  /// 「跳转回退」落回原处时非 0）。
  Future<void> jumpToPage(int oneBasedPage, {double fraction = 0}) async {
    final MokuroPayload? payload = _host.navHostPayload;
    if (payload == null || payload.images.isEmpty) return;
    final int page = (oneBasedPage - 1).clamp(0, payload.images.length - 1);
    final int target = mangaSpreadIndexForPage(_spreads, page);
    final double offset = _mode.isContinuous ? fraction.clamp(0.0, 1.0) : 0;
    _panels.reset();
    _currentSpread = target;
    _currentFraction = offset;
    final InAppWebViewController? controller = _host.navHostWebView;
    if (_mode.isContinuous) {
      await controller?.evaluateJavascript(
        source:
            'window.__mangaScrollToSpread && '
            'window.__mangaScrollToSpread($target, $offset);',
      );
    } else {
      await controller?.evaluateJavascript(
        source:
            'window.__mangaApplyTranslate && '
            'window.__mangaApplyTranslate($target);',
      );
    }
    await window.replaceSpreadOcr(target);
    _updateCurrentPageImagePath();
    recordProgress();
    _panels.prewarm();
  }

  // ── 换章 ───────────────────────────────────────────────────────────

  /// 读到当前章的边界（[delta] > 0 = 想往后翻）。
  ///
  /// 失败时清空翻页队列：长按 / 连滑撞到章边界时队列里还攒着步数，它们都冲着这次失败
  /// 的换章去，留着就是每一步再撞一次边界、再失败一次、再弹一次错（换章成功时
  /// [switchToChapter] 同样清队列）。
  Future<void> _onReachedChapterEdge(int delta) => guardMangaChapterNavigation(
    'chapterEdge',
    () => _onReachedChapterEdgeUnguarded(delta),
    mounted: () => _host.navHostAlive,
    onFailure: _turnQueue.clear,
  );

  Future<void> _onReachedChapterEdgeUnguarded(int delta) async {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    if (entry == null || _switchingChapter) return;
    final bool forward = delta > 0;
    if (forward) {
      // 翻到最后一页 = 这一章读完了。先落已读标记再考虑换章：即使没有下一章
      // （追到最新话），「读完了」也必须记上，否则作品页永远显示未读。
      await _progress.markCurrentChapterRead();
    }
    final int? target = await _chapters.adjacentChapterIndex(forward: forward);
    if (target == null) {
      // 一章只提示一次。队列会把长按攒下的 pendingDelta 一步步喂进来，每一步都
      // 撞在同一个边界上——不去重就是一串一模一样的 toast 糊住屏幕。
      if (_host.navHostAlive && !_edgeToastShown) {
        _edgeToastShown = true;
        FushiToast.show(
          msg: forward
              ? t.manga_series_last_chapter_reached
              : t.manga_series_first_chapter_reached,
        );
      }
      return;
    }
    // 换章后的这一页等新窗口就绪再计（见 [_einkTurnPendingOnWindowReady]）。
    _einkTurnPendingOnWindowReady = true;
    await switchToChapter(target, landOnLastPage: !forward);
  }

  /// 切到第 [index] 章。
  ///
  /// [landOnLastPage]：往回翻时应该落在上一章的**最后**一页，否则「往回翻一页」
  /// 会诡异地跳到上一章开头。
  ///
  /// [initialPage]：书签跳转点名的落页（0 起，越界钳到末页）；与 [landOnLastPage]
  /// 互斥，非空时优先。
  Future<void> switchToChapter(
    int index, {
    bool landOnLastPage = false,
    int? initialPage,
  }) async {
    final OnlineMangaLibraryService? service = _loader.shelfService;
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    final EpubBookRow? row = _host.navHostBookRow;
    if (service == null ||
        entry == null ||
        row == null ||
        _switchingChapter ||
        index < 0 ||
        index >= entry.chapters.length) {
      return;
    }
    _switchingChapter = true;
    _switchingChapterTarget = index;
    // 换章也是换页（反馈 8HxGrnNy3x）：新章文档以默认缩放打开，不带上一章
    // 捏出来的放大。条漫的缩放属于整条长图，保留。
    if (_mode.isPaged) _settings.resetSessionZoom();
    _host.navHostChanged();
    // 换章前排队的剩余步（长按 / 连滑撞到章尾时攒下的）属于旧章，丢掉，否则
    // 新章一装好就被继续消费成「自己往后翻几页」（BUG-3221）。
    _turnQueue.clear();
    _input.resetHeldTurn();
    try {
      // 目标章下没下载都能换：已下载从章目录读，未下载在线直读（2026-09-26 用户
      // 撤回设计稿 §1.1），分流在 [MangaChapterLoader.openShelfChapter] 里只做一次。
      // 注意书行在读章时指向**章目录**副本，书根要按 bookKey 从库里的行取。
      final String bookDir = await onlineMangaBookDirectory(
        _database,
        row.bookKey,
      );
      // 换章前把当前章的进度落库，否则「翻到下一章再翻回来」会丢掉刚读的位置。
      await _progress.saveCurrentChapter();
      final OnlineMangaLibraryEntry selected = _host.navHostSourceReviewActive
          ? entry.copyWith(currentChapterIndex: index)
          : await service.selectChapter(
              bookKey: row.bookKey,
              entry: entry,
              chapterKey: entry.chapters[index].key,
            );
      // 选章按 key 写回、交回库里最新的章表（gap-mangamisc-1）：下标以它为准。
      await _loader.openShelfChapter(
        row: row.copyWith(
          extractDir: Value<StoredPath?>(rootRegistry.toStored(bookDir)),
        ),
        service: service,
        entry: selected,
        chapterIndex: selected.currentChapterIndex ?? index,
        landOnLastPage: initialPage == null && landOnLastPage,
        explicitInitialPage: initialPage,
      );
      // 末页是装载时的起始页，不再「装好再跳」（BUG-3222）；这里只把落点记成
      // 本章进度（与翻页同一条路径）。直读失败退到「本章未下载」态时没有正文。
      if ((landOnLastPage || initialPage != null) &&
          _host.navHostAlive &&
          !_host.navHostChapterNotDownloaded) {
        recordProgress();
      }
    } on Exception catch (error, stack) {
      _einkTurnPendingOnWindowReady = false;
      reportMangaChapterNavigationFailure(
        'switchChapter',
        error,
        stack,
        mounted: _host.navHostAlive,
      );
    } finally {
      if (_host.navHostAlive) {
        _switchingChapter = false;
        _host.navHostChanged();
      }
    }
  }

  /// 底栏上一章 / 下一章：与翻过章节边界同一判据（[MangaChapterPrefetcher.adjacentChapterIndex]，
  /// 尊重「跳过已读 / 重复」），但**不**记已读——按钮是跳转，不是读完。
  Future<void> goToAdjacentChapter({required bool forward}) =>
      guardMangaChapterNavigation(
        'adjacentChapter',
        () => _goToAdjacentChapterUnguarded(forward: forward),
        mounted: () => _host.navHostAlive,
      );

  Future<void> _goToAdjacentChapterUnguarded({required bool forward}) async {
    if (_loader.shelfEntry == null || _switchingChapter) return;
    final int? target = await _chapters.adjacentChapterIndex(forward: forward);
    if (!_host.navHostAlive) return;
    if (target == null) {
      FushiToast.show(
        msg: forward
            ? t.manga_series_last_chapter_reached
            : t.manga_series_first_chapter_reached,
      );
      return;
    }
    _host.navHostRecordJumpDeparture(source: JumpSource.chapter);
    await switchToChapter(target);
  }

  // ── 导航面板（章节 / 页面 / 书签）──────────────────────────────────────

  /// 打开导航面板并停在「章节」段；不是书架在线条目时没有章节，不打开。
  Future<void> showChapterPicker() =>
      _showNavigation(MangaNavigationTab.chapters);

  /// 打开导航面板并停在「页面」段；正文没装好时没有页面，不打开。
  Future<void> showPageGrid() => _showNavigation(MangaNavigationTab.pages);

  /// 打开导航面板并停在「书签」段；书行没有 uid 时用不了书签，不打开。
  Future<void> showBookmarks() => _showNavigation(MangaNavigationTab.bookmarks);

  Future<void> _showNavigation(MangaNavigationTab tab) =>
      guardMangaChapterNavigation(
        'navigationPanel',
        () => _showNavigationUnguarded(tab),
        mounted: () => _host.navHostAlive,
      );

  Future<void> _showNavigationUnguarded(MangaNavigationTab tab) async {
    if (!_host.navHostAlive) return;
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    final EpubBookRow? row = _host.navHostBookRow;
    final MangaBookmarksController bookmarks = _host.navHostBookmarks;
    final MangaNavigationTarget? target = await showMangaNavigationPanel(
      context: _host.navHostContext,
      initialTab: tab,
      page: page,
      title: _loader.chapterTitle,
      cover: _host.navHostCover,
      position: _position,
      loadMsPerPage: _host.navHostMsPerPage,
      chapters: entry == null || row == null
          ? null
          : MangaNavigationChapters(
              entry: entry,
              currentChapterKey: _loader.shelfChapterKey,
              initialNewestFirst: _prefs.mangaChapterListNewestFirst,
              onNewestFirstChanged: (bool value) =>
                  unawaited(_prefs.setMangaChapterListNewestFirst(value)),
              load: () => _loadChapterMarks(entry, row),
            ),
      pages: (_host.navHostPayload?.images.length ?? 0) <= 0
          ? null
          : MangaNavigationPages(
              currentPages: _currentScreenPages,
              thumbnail: pageThumbnail,
              createPrefetcher: _createThumbnailPrefetcher,
            ),
      bookmarks: bookmarks.available ? bookmarks.paneActions : null,
    );
    if (target == null || !_host.navHostAlive) return;
    switch (target) {
      case MangaChapterTarget(:final int index):
        if (index != _loader.shelfChapterIndex) {
          _host.navHostRecordJumpDeparture(source: JumpSource.chapter);
        }
        await switchToChapter(index);
      case MangaPageTarget(:final int page):
        _host.navHostRecordJumpDeparture(
          source: JumpSource.gallery,
          targetPage: page,
        );
        await jumpToPage(page + 1);
      case MangaBookmarkTarget(:final Bookmark bookmark):
        await bookmarks.jumpTo(bookmark);
    }
  }

  /// 现在第几页 / 第几章（与统计面板同一口径；拿不到的项为 null）。
  ReaderPositionSnapshot _position() {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    return mangaStatsPosition(
      currentPage: _pageNotifier.value,
      pageCount: _host.navHostPayload?.images.length ?? 0,
      chapterIndex: entry == null ? -1 : _loader.shelfChapterIndex,
      chapterCount: entry?.chapters.length ?? 0,
    );
  }

  /// 各章的已读状态与已下载标记。
  Future<MangaChapterMarks> _loadChapterMarks(
    OnlineMangaLibraryEntry entry,
    EpubBookRow row,
  ) async => (
    states: row.uid.isEmpty
        ? const <String, MangaChapterStateRow>{}
        : await _database.getMangaChapterStates(row.uid),
    downloaded: await downloadedChapterKeys(
      await onlineMangaBookDirectory(_database, row.bookKey),
      entry.chapters.map((OnlineMangaChapter chapter) => chapter.key),
    ),
  );

  /// 在线直读章：还没取到的页经阅读器自己的页会话预取（同一份缓存 / 管线 / 并发
  /// 上限），整章都能预览；本地卷 / 已下载章页图本就在盘上，不需要。
  OnlineMangaThumbnailPrefetcher? _createThumbnailPrefetcher() {
    final MangaReaderSession? session = _host.navHostPageSession;
    return session is OnlineMangaReaderSession && !session.isClosed
        ? OnlineMangaThumbnailPrefetcher(session)
        : null;
  }

  // ── 跳页对话框与缩略图 ────────────────────────────────────

  /// 页码跳转对话框（顶栏页码 / 右键菜单）。
  Future<void> showPageJumpDialog() async {
    final int total = _host.navHostPayload?.images.length ?? 0;
    if (total <= 0) return;
    final int? page = await showMangaPageJumpDialog(
      _host.navHostContext,
      currentPage: _currentPage + 1,
      total: total,
    );
    if (page != null) {
      _host.navHostRecordJumpDeparture(
        source: JumpSource.pageDialog,
        targetPage: page - 1,
      );
      await jumpToPage(page);
    }
  }

  /// 第 [pageIndex] 页的本地缩略图（拖动气泡 / 导航面板的页面段与书签段）。只认已经在盘上
  /// 的页图（本地卷 / 已下载章 / 在线直读会话已缓存的页）：本函数同步、不发请求，
  /// 取不到就返回 null，调用方画页码占位；页面段要预览没取到的页另经
  /// [OnlineMangaThumbnailPrefetcher] 走页会话预取，落盘后这里就能取到。
  ImageProvider? pageThumbnail(int pageIndex) {
    final MokuroPayload? payload = _host.navHostPayload;
    final String? imagesDir = _host.navHostImagesDir;
    if (payload == null || imagesDir == null) return null;
    final String? path = cachedMangaPageImage(
      payload,
      imagesDir,
      _host.navHostPageSession,
      pageIndex,
    );
    if (path == null || !File(path).existsSync()) return null;
    // 页图可能是 AVIF：走本地封面统一入口（AVIF 交原生内核，其余仍是 ResizeImage）。
    return resizedFileImage(File(path), width: 240);
  }

  /// 当前屏上的页（双页 spread 两页都算），导航面板的页面段里高亮它们。
  Set<int> _currentScreenPages() {
    final int page = _pageNotifier.value;
    final int spreadIndex = mangaSpreadIndexForPage(_spreads, page);
    if (spreadIndex >= 0 && spreadIndex < _spreads.length) {
      return _spreads[spreadIndex].pageIndices.toSet();
    }
    return <int>{page};
  }

  // ── 页图文件 ────────────────────────────────────────────────────────

  /// 当前页的页图文件（制卡卡图；已解析的路径失效时按页现取）。
  Future<File?> currentPageFile() async {
    final String? known = _currentPageImagePath;
    if (known != null && await File(known).exists()) return File(known);
    return pageFileAt(_currentPage);
  }

  /// 整卷 0-based 页码 [pageIndex]（与 JS 的 `data-page` 同一口径）对应的页图文件：
  /// 本地卷按 manga.json 解析，在线直读章取会话缓存里已下载的那份。
  Future<File?> pageFileAt(int pageIndex) async {
    final MokuroPayload? payload = _host.navHostPayload;
    final String? imagesDir = _host.navHostImagesDir;
    if (payload == null || imagesDir == null || payload.images.isEmpty) {
      return null;
    }
    final int page = pageIndex.clamp(0, payload.images.length - 1);
    final String? path = resolveMangaPageImage(payload, imagesDir, page);
    if (path != null) return File(path);
    final MangaReaderSession? session = _host.navHostPageSession;
    if (session == null || page >= session.pageCount) return null;
    return session.localFile(page);
  }
}

/// 跳到某个跨页的 JS 调用（翻页提交：CURRENT / 缩放复位 / 闪屏等副作用都在这里）。
String mangaApplyTranslateInvocation(int target) =>
    'window.__mangaApplyTranslate && window.__mangaApplyTranslate($target);';
