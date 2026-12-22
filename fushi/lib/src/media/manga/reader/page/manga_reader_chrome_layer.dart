/// 漫画阅读页的界面层（chrome）构建（L4 拆漫画页 State 第 6 批）。
///
/// 原先是 `_MangaFushiPageState` 里的 `_buildTopChrome` / `_buildBottomChrome` /
/// `_buildOcrStatusCorner` / `_chromeActionFor` 一族与 `build` 里的几块 Stack 子项。
/// 本层只读宿主给的只读视图 [MangaReaderChromeHost]（状态 + 命令），自己不持有
/// 状态；显隐状态在 [MangaReaderChromeController]。
///
/// 本身不分设计系统：两套外观的差异都在 [MangaChromeSkin] 契约与
/// `manga_reader_chrome.dart` 的界面件里。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/services.dart'
    show FilteringTextInputFormatter, TextInputFormatter;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart'
    show mangaChapterDisplayName;
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_bubble_focus_js.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/reader/manga_bubble_focus_bar.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_fullscreen_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_panel_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_chrome_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_study_session.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarFab, FushiToolbarItem;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart'
    show MangaOcrAcceleration;
import 'package:material_ui/material_ui.dart';

/// 界面层向页面要的只读视图：状态读数与命令。页面（`_MangaFushiPageState`）实现它。
abstract interface class MangaReaderChromeHost {
  /// 显隐状态（持久显隐、顶栏形态、悬浮唤出）。
  MangaReaderChromeController get chromeHostChrome;

  /// 整卷 / 直读 OCR（进度浮标、报错提示、识别本卷 / 重跑 / 取消）。
  MangaReaderOcrController get chromeHostOcr;

  /// 逐格读浮条的状态与命令。
  MangaReaderInputController get chromeHostInput;

  /// 桌面窗口全屏（全屏按钮）。
  MangaFullscreenController get chromeHostFullscreen;

  /// 学习计时（计时键的暂停旗）。
  MangaStudySession get chromeHostStudy;

  /// AI 分镜导航（状态胶囊）。
  MangaPanelNavigator get chromeHostPanels;

  /// 书架章上下文与章标题。
  MangaChapterLoader get chromeHostLoader;

  /// 当前页（0 起）；翻页只写它、不重建整页，界面件随它重建。
  ValueListenable<int> get chromeHostPage;

  /// 正文是否就绪（与界面可见性无关）：加载失败 / 本章未下载都算没有正文。
  bool get chromeHostContentReady;

  /// 当前载荷页数（0 = 没有正文）。
  int get chromeHostPageCount;

  /// 当前跨页表（页码读数按它给区间）。
  List<MangaSpreadEntry> get chromeHostSpreads;

  MangaReadingMode get chromeHostMode;

  /// 已生效的翻页方向（`rtl` / `ltr`）。
  String get chromeHostSpreadDirection;

  MangaSpreadPreference get chromeHostSpreadPreference;

  MangaReaderPreferences get chromeHostReaderPreferences;

  /// 文字条的版式（逐格读浮条要让到它上方）。
  MangaTextStripLayout get chromeHostTextStripLayout;

  /// 正在换章、换去的那一章（加载指示与章节按钮禁用）。
  bool get chromeHostSwitchingChapter;
  int? get chromeHostSwitchingChapterTarget;

  /// 卡片来源回看中（没有计时、统计、文字条入口）。
  bool get chromeHostSourceReviewActive;

  /// 「显示识别范围」开关。
  bool get chromeHostShowOcrBoxes;

  /// 朗读 / 有声播放中。
  bool get chromeHostReadAloudActive;

  /// 有没有书签身份（在线源预览没有）、当前屏有没有书签。
  bool get chromeHostBookmarksAvailable;
  bool get chromeHostBookmarkedHere;

  /// 分镜导航偏好开着。
  bool get chromeHostPanelNavigationPref;

  /// debug 下 OCR 命中信息胶囊的内容；release 或没命中时为 null。
  ({String orientation, String? character, String? selected, int zoom})?
  get chromeHostDebugHit;

  /// 当前窗口宽度下生效的工具栏布局。
  MangaControlLayout chromeHostControlLayout({required bool compact});

  /// 跳转记录：顶栏图标、「⋯」入口、滑块刻度。
  List<FushiToolbarItem> chromeHostJumpToolbarItems();
  MangaChromeAction? chromeHostJumpHistoryMenuAction();

  /// 「⋯」里恒在的「本作品配置：…」（拍板台 design-avatar-combo-placement ④）；没进作品会话或
  /// 只有一份配置且没有绑定时 null。
  MangaChromeAction? chromeHostWorkComboMenuAction();
  ({List<double> back, List<double> forward})? chromeHostJumpMarks();

  /// 第 [pageIndex] 页的本地缩略图（拖动气泡）。
  ImageProvider? chromeHostPageThumbnail(int pageIndex);

  /// 朗读 / 有声播放期间替换工具栏那一行的播放条；没在播放时为 null。[middle]
  /// 是播放条中段（底栏原有按钮），只在真有播放条时才求值。
  Widget? chromeHostPlaybackBar(Widget? Function() middle);

  // ── 命令 ──
  void chromeHostShowChapterPicker();
  void chromeHostShowPageGrid();
  void chromeHostToggleReadingMode();
  void chromeHostCycleSpreadPreference();

  /// 方向键：以在途目标为准取反（连点不吞）。
  void chromeHostToggleDirection();
  void chromeHostShowQuickSettings();
  void chromeHostToggleReadAloud();
  void chromeHostToggleTextStrip();
  void chromeHostToggleOcrBoxes();
  void chromeHostShowBookmarks();
  void chromeHostShowReaderSettings();

  /// 非连续跳页（记跳转出发点后跳到 0 起的 [pageIndex]）。
  void chromeHostJumpToPage(int pageIndex, {required JumpSource source});
  void chromeHostShowPageJumpDialog();
  void chromeHostGoToAdjacentChapter({required bool forward});
  void chromeHostOpenStatistics();
  void chromeHostToggleStudyClock();
}

/// 漫画阅读页的界面层：OCR 角落、顶栏、换章加载指示、底栏、逐格读浮条、隐藏态
/// 页码角标与唤回按钮（叠放次序与拆出前一致）。
class MangaReaderChromeLayer extends StatelessWidget {
  const MangaReaderChromeLayer({super.key, required this.host});

  final MangaReaderChromeHost host;

  MangaReaderChromeController get _chrome => host.chromeHostChrome;

  /// 顶栏动作是否有意义：没有正文（加载失败 / 本章未下载）时只剩返回键。
  bool get _actionsEnabled =>
      _chrome.actionsEnabled(contentReady: host.chromeHostContentReady);

  bool get _rtl => host.chromeHostSpreadDirection == 'rtl';

  @override
  Widget build(BuildContext context) {
    final bool contentReady = host.chromeHostContentReady;
    final bool barPainted = _chrome.barPainted(contentReady: contentReady);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // OCR 进度浮标 + 报错提示：顶栏下沿的右上角，不随顶栏收起（查词弹窗盖在
        // 它们上面）。
        _buildOcrStatusCorner(context),
        // 顶栏 = 返回键 + 标题/页码 + 动作组。
        //
        // 返回键是本页**唯一**的出口，它的可见性只能由用户意图（显隐状态）决定，
        // 绝不能再挂内容状态门控：加载失败或一直没就绪时，正文区只剩一行「找不到
        // 书籍文件」，按钮若跟着一起消失——漫画正文是原生 WebView、空白点击已被
        // 翻页占用，页内没有第二条退出通道；iOS 又没有系统返回键，
        // `PopScope(canPop: false)` 还顺手关掉了侧滑返回——用户只能杀进程。出口
        // 不是内容的一部分，不随内容存亡。
        //
        // 所以栏本体只受持久显隐（固定态）/ 加悬浮唤出态门控；内容门控只落在栏里
        // 的**动作组**上：没有正文时页码 / 布局 / 缩放全无意义，栏只剩返回键。
        //
        // 栏是浮动胶囊，显隐经 [MangaChromeReveal] 做 fade + slide（顶部向上退、
        // 底部向下退），退场播完才卸载。
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: MangaChromeReveal(
            // 正文就绪前后各是一个 Reveal：悬浮态加载中无条件画栏（出口），书一
            // 就绪就该**立即**收起，而不是对着首屏页图播一段退场；之后的显隐
            // （中央点击 / M 键）才走动效。
            key: ValueKey<bool>(contentReady),
            visible: barPainted,
            // 翻页只写页码、不 setState：书签键的实心 / 空心要跟页走，所以 chrome
            // 随页码重建（动作表是轻量值对象）。
            child: ValueListenableBuilder<int>(
              valueListenable: host.chromeHostPage,
              builder: (BuildContext context, int _, Widget? _) =>
                  _buildTopChrome(context),
            ),
          ),
        ),
        // 换章装载中：正文上盖一层加载指示（BUG-3221）。章末不再弹「下一章」卡片
        // ——翻过末页本来就直接换章，换章真正缺的是「正在加载」的反馈。
        Positioned.fill(child: _buildChapterSwitchingOverlay()),
        // 底部 chrome = 页码滑块胶囊 + 悬浮工具栏。可见性与顶栏同判据，但额外要求
        // 有正文——没有页就没有可跳的页，工具栏动作也无意义。
        //
        // 滑块单独 ExcludeFocus：Slider 是可 Tab 到的焦点节点，拿到焦点后左右
        // 方向键被它自己的 Shortcuts 吃掉、到不了 MangaReaderInputController.handleKey
        // （docs/agent/focus-ownership.md）；鼠标/触摸拖动不经焦点。工具栏按钮与
        // 顶栏按钮一样可 Tab 遍历（Enter 确认），方向键照常冒泡到本页翻页。
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: MangaChromeReveal(
            fromTop: false,
            visible: _actionsEnabled && barPainted,
            child: ValueListenableBuilder<int>(
              valueListenable: host.chromeHostPage,
              builder: (BuildContext context, int _, Widget? _) =>
                  _buildBottomChrome(context),
            ),
          ),
        ),
        // 逐格读底部浮条（触屏）：‹ 序号 › ✕。桌面走键盘 / 滚轮，不出浮条。文字条
        // 开着时让到它上方。
        if (!isDesktopPlatform)
          Positioned(
            left: 0,
            right: 0,
            bottom:
                MediaQuery.paddingOf(context).bottom +
                mangaTextStripReserve(
                  host.chromeHostReaderPreferences,
                  host.chromeHostTextStripLayout,
                ).bottom +
                kMangaChromeBottomGap,
            child: MangaChromeReveal(
              fromTop: false,
              visible: host.chromeHostInput.bubbleFocusActive,
              child: Center(
                child: MangaBubbleFocusBar(
                  index: host.chromeHostInput.bubbleFocusIndex,
                  total: host.chromeHostInput.bubbleFocusTotal,
                  rtl: _rtl,
                  onStep: host.chromeHostInput.stepBubbleFocus,
                  onExit: host.chromeHostInput.exitBubbleFocus,
                ),
              ),
            ),
          ),
        // 隐藏界面时角落常驻页码：全出血阅读下唯一的进度可见性。
        if (!_chrome.visible &&
            contentReady &&
            host.chromeHostReaderPreferences.showPageNumber)
          Positioned(
            bottom: 8,
            left: 8,
            child: SafeArea(
              child: MangaHiddenPageBadge(
                pageListenable: host.chromeHostPage,
                label: _pageLabel,
              ),
            ),
          ),
        // BUG-1888：隐藏态唯一的唤回入口。与返回键同理不挂内容门控——否则「隐藏
        // 界面后内容加载失败」会把唤回按钮一并抹掉，连带返回键再也叫不回来。
        if (!_chrome.visible)
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              child: Opacity(
                opacity: 0.35,
                child: FushiIconButtonControl(
                  key: const ValueKey<String>('manga_chrome_show_button'),
                  tooltip: t.manga_interface_show,
                  iconSize: 20,
                  color: Colors.white,
                  icon: const FushiIcon(Icons.visibility_outlined),
                  onPressed: _chrome.toggleVisible,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 换章装载中的加载指示（BUG-3221），显示正在换去的那一章的章名。
  Widget _buildChapterSwitchingOverlay() {
    final OnlineMangaLibraryEntry? entry = host.chromeHostLoader.shelfEntry;
    final int? target = host.chromeHostSwitchingChapterTarget;
    return MangaChapterSwitchingOverlay(
      visible: host.chromeHostSwitchingChapter,
      label: t.manga_chapter_switching_loading,
      chapterName:
          entry != null &&
              target != null &&
              target >= 0 &&
              target < entry.chapters.length
          ? mangaChapterDisplayName(entry.chapters[target])
          : null,
    );
  }

  /// 识别框开关（查词的入口）作为一颗动作：优先级最高，工具栏放不下时最后才降到
  /// 右上角。落在哪儿（M3E 底栏 FAB / Apple 工具栏里的普通开关）由
  /// [MangaChromeSkin.primaryAsFab] / [MangaChromeSkin.primaryInToolbar] 定。与
  /// 快捷键 / 悬浮球同一执行体。
  MangaChromeAction _ocrBoxesToggleAction({
    MangaChromeSlot slot = MangaChromeSlot.toolbar,
  }) {
    final bool on = host.chromeHostShowOcrBoxes;
    return MangaChromeAction(
      key: const ValueKey<String>('manga_ocr_boxes_toggle'),
      // 开 = 实心。
      icon: on ? Icons.highlight_alt : Icons.highlight_alt_outlined,
      label: t.manga_ocr_boxes_toggle,
      slot: slot,
      priority: MangaControlItem.ocrBoxes.foldPriority,
      active: on,
      onPressed: host.chromeHostToggleOcrBoxes,
    );
  }

  /// 这一帧的 chrome 排布：哪些动作在顶部胶囊 / 底部工具栏 / 「更多」。顶栏与
  /// 底栏各算一次（纯函数、动作表是轻量值对象），两边读到的是同一份结论。
  MangaChromePlan _chromePlan(BuildContext context) {
    final bool ready = _actionsEnabled;
    final MangaChromeSkin skin = MangaChromeSkin.of(context);
    return planMangaChrome(
      width: MediaQuery.sizeOf(context).width,
      groups: ready
          ? _chromeActionGroups(context)
          : const <List<MangaChromeAction>>[],
      // 识别框开关是 FAB 时另占 FAB 宽；是工具栏按钮时它已在动作表里。
      hasFab: ready && skin.primaryAsFab(_ocrBoxesToggleAction()) != null,
    );
  }

  Widget _buildTopChrome(BuildContext context) {
    final bool ready = _actionsEnabled;
    final MangaChromePlan plan = _chromePlan(context);
    final MangaChapterLoader loader = host.chromeHostLoader;
    final bool hasChapters = loader.shelfEntry != null;
    return MangaReaderTopBar(
      key: const ValueKey<String>('manga_reader_top_bar'),
      title: ready ? loader.chapterTitle : '',
      subtitle: ready ? loader.seriesTitle : null,
      floating: _chrome.floating,
      backTooltip: MaterialLocalizations.of(context).backButtonTooltip,
      onBack: () => Navigator.of(context).maybePop(),
      // 点标题 = 打开导航（与小说阅读器同口径）：书架在线条目是章节目录，本地卷
      // 没有「章」，给页面一览。
      onTitleTap: !ready
          ? null
          : hasChapters
          ? (host.chromeHostSwitchingChapter
                ? null
                : host.chromeHostShowChapterPicker)
          : host.chromeHostShowPageGrid,
      titleTooltip: hasChapters
          ? t.manga_series_chapters_action
          : t.manga_reader_page_grid,
      status: ready ? _buildChromeStatus() : null,
      actions: plan.top,
      overflowActions: <MangaChromeAction>[
        if (host.chromeHostJumpHistoryMenuAction()
            case final MangaChromeAction a)
          a,
        ...plan.overflow,
        if (host.chromeHostWorkComboMenuAction() case final MangaChromeAction a)
          a,
      ],
      jumpItems: host.chromeHostJumpToolbarItems(),
    );
  }

  /// 底部 chrome：页码滑块胶囊（整卷 1 页时不画）叠在悬浮工具栏（+ FAB）上方。
  Widget _buildBottomChrome(BuildContext context) {
    final MangaChromePlan plan = _chromePlan(context);
    final bool hasChapters = host.chromeHostLoader.shelfEntry != null;
    final MangaChromeAction? fab = MangaChromeSkin.of(
      context,
    ).primaryAsFab(_ocrBoxesToggleAction());
    return MangaReaderBottomChrome(
      key: const ValueKey<String>('manga_reader_bottom_chrome'),
      slider: ExcludeFocus(
        child: MangaReaderBottomBar(
          key: const ValueKey<String>('manga_reader_bottom_bar'),
          pageCount: host.chromeHostPageCount,
          pageListenable: host.chromeHostPage,
          currentPage: () => host.chromeHostPage.value,
          rtl: _rtl,
          onPageCommitted: (int pageIndex) => host.chromeHostJumpToPage(
            pageIndex,
            source: JumpSource.progressBar,
          ),
          onPageTap: host.chromeHostShowPageJumpDialog,
          pageTapTooltip: t.manga_jump_to_page,
          onPreviousChapter: hasChapters
              ? () => host.chromeHostGoToAdjacentChapter(forward: false)
              : null,
          onNextChapter: hasChapters
              ? () => host.chromeHostGoToAdjacentChapter(forward: true)
              : null,
          previousChapterTooltip: t.manga_series_previous_chapter,
          nextChapterTooltip: t.manga_series_next_chapter,
          pagePreview: host.chromeHostPageThumbnail,
          bubbleLabel: _pageLabelFor,
          jumpMarks: host.chromeHostJumpMarks(),
        ),
      ),
      toolbar:
          host.chromeHostPlaybackBar(() => _playbackBarMiddle(context, plan)) ??
          MangaReaderToolbar(
            groups: plan.toolbar,
            // FAB = 本页主操作：识别框开关（查词的入口）。开 = 圆角方、关 = 圆，按
            // M3E 弹簧形状变形；与快捷键 / 悬浮球同一执行体。没有 FAB 的设计系统
            // 里它在工具栏动作表里（[MangaChromeSkin.primaryInToolbar]）。
            fab: fab == null
                ? null
                : KeyedSubtree(
                    key: fab.key,
                    child: FushiToolbarFab(
                      icon: fab.icon,
                      tooltip: fab.label,
                      rounded: fab.active,
                      morphing: true,
                      onPressed: fab.onPressed,
                    ),
                  ),
          ),
    );
  }

  /// 播放条中段：底栏工具栏原有的按钮（同一份动作表、同一执行体），识别框开关是
  /// FAB 时再补上它（平时是工具栏旁的 FAB；是工具栏按钮时它本来就在动作表里）。
  Widget? _playbackBarMiddle(BuildContext context, MangaChromePlan plan) {
    final List<MangaChromeAction> actions = <MangaChromeAction>[
      for (final List<MangaChromeAction> g in plan.toolbar) ...g,
      if (_actionsEnabled)
        ?MangaChromeSkin.of(context).primaryAsFab(_ocrBoxesToggleAction()),
    ];
    if (actions.isEmpty) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final MangaChromeAction a in actions)
          FushiIconButton(
            key: a.key,
            icon: a.icon,
            tooltip: a.label,
            padTouchTarget: true,
            busy: a.busy,
            selected: a.active && !a.busy,
            enabled: a.onPressed != null,
            onTap: a.onPressed,
          ),
      ],
    );
  }

  /// 页码胶囊文案：双页 spread 显示区间（如 `3-4 / 40`），单页原样。
  String? _pageLabel() {
    if (host.chromeHostPageCount <= 0) return null;
    return _pageLabelFor(host.chromeHostPage.value);
  }

  /// 任意 0-based 页号的读数（滑块拖动气泡用）：落在双页 spread 里时给区间。
  String _pageLabelFor(int page) {
    final int pageCount = host.chromeHostPageCount;
    final List<MangaSpreadEntry> spreads = host.chromeHostSpreads;
    final int spreadIndex = mangaSpreadIndexForPage(spreads, page);
    final MangaSpreadEntry? entry =
        (spreadIndex >= 0 && spreadIndex < spreads.length)
        ? spreads[spreadIndex]
        : null;
    return (entry != null && entry.isSpread)
        ? '${entry.pageIndices.first + 1}-'
              '${entry.pageIndices.last + 1} / $pageCount'
        : '${page + 1} / $pageCount';
  }

  /// 右上角 OCR 角落：进度浮标与报错提示是两个**独立**的部件，各自进出场。
  ///
  /// 进度浮标按偏好 `ocrProgressBadge` 完整 / 贴边 / 隐藏（反馈 IpdWk54b_G）；报错
  /// 提示（没有可用引擎）不看这项——隐藏的是进度，报错照样要看得见。整卷 / 边看边
  /// 识别的失败另走 FushiToast，同样不经过进度浮标。
  Widget _buildOcrStatusCorner(BuildContext context) {
    final MangaOcrProgressBadgeStyle style =
        host.chromeHostReaderPreferences.ocrProgressBadge;
    final Widget? badge = _buildOcrProgressBadge(
      docked: style == MangaOcrProgressBadgeStyle.edge,
    );
    final Widget? error = _buildOcrErrorNotice();
    const double inset = kMangaChromeEdgeInset + 4;
    final EdgeInsets badgePadding = style == MangaOcrProgressBadgeStyle.edge
        ? EdgeInsets.only(right: MediaQuery.paddingOf(context).right)
        : const EdgeInsets.only(left: inset, right: inset);
    return Positioned(
      top: MediaQuery.paddingOf(context).top + kMangaChromeBarHeight,
      left: 0,
      right: 0,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: <Widget>[
          _ocrCornerSwitcher(
            context,
            style == MangaOcrProgressBadgeStyle.hidden ? null : badge,
            badgePadding,
          ),
          _ocrCornerSwitcher(
            context,
            error,
            EdgeInsets.only(
              left: inset,
              right: inset,
              top: badge != null && style != MangaOcrProgressBadgeStyle.hidden
                  ? 6
                  : 0,
            ),
          ),
        ],
      ),
    );
  }

  /// 角落部件的进出场：淡入淡出 + 纵向展开（另一颗随之平滑让位），时长走动效
  /// token（减弱动态效果 / 墨水屏归零）。
  Widget _ocrCornerSwitcher(
    BuildContext context,
    Widget? child,
    EdgeInsets padding,
  ) {
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      reverseDuration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: Alignment.topRight,
        children: <Widget>[...previous, ?current],
      ),
      transitionBuilder: (Widget child, Animation<double> animation) =>
          FadeTransition(
            opacity: animation,
            child: SizeTransition(
              sizeFactor: animation,
              axisAlignment: -1,
              child: child,
            ),
          ),
      child: child == null
          ? const SizedBox.shrink(
              key: ValueKey<String>('manga_ocr_corner_empty'),
            )
          : Padding(
              key: ValueKey<Key?>(child.key),
              padding: padding,
              child: child,
            ),
    );
  }

  /// OCR 进度浮标：整卷任务进度 `OCR 12/40 · DirectML`（BUG-1163：当前真正生效的
  /// 推理后端常驻显示，降级时琥珀色）/ 边看边识别中 / 排队中。只管进度；报错见
  /// [_buildOcrErrorNotice]。[docked] = 贴边形态。与顶栏可见性无关——隐藏界面时
  /// 进度也要看得见。
  Widget? _buildOcrProgressBadge({required bool docked}) {
    if (!host.chromeHostContentReady) return null;
    final MangaReaderOcrController ocr = host.chromeHostOcr;
    if (ocr.volumeRunning) {
      final MangaOcrAcceleration? accel = ocr.volumeAcceleration;
      // 远程引擎先上传再识别，两段各自从 0 数到总页数：上传段换成上传文案，
      // 免得同一条「OCR x/y」走完又从 0 再走一遍（BUG-3605）。
      final String progress = ocr.volumeTotal <= 0
          ? 'OCR · ${t.manga_ocr_wizard_running}'
          : ocr.volumeUploading
          ? 'OCR · ${t.manga_remote_ocr_uploading(done: ocr.volumeDone, total: ocr.volumeTotal)}'
          : 'OCR ${ocr.volumeDone}/${ocr.volumeTotal}';
      return MangaOcrProgressBadge(
        key: const ValueKey<String>('manga_ocr_acceleration_label'),
        text: accel == null ? progress : '$progress · ${accel.label}',
        shortText: ocr.volumeTotal > 0
            ? '${ocr.volumeDone}/${ocr.volumeTotal}'
            : null,
        warning: accel?.degraded ?? false,
        progress: ocr.volumeTotal > 0 ? ocr.volumeDone / ocr.volumeTotal : null,
        docked: docked,
      );
    }
    if (ocr.streamBusy) {
      return MangaOcrProgressBadge(
        key: const ValueKey<String>('manga_stream_ocr_badge'),
        text: 'OCR · ${t.manga_ocr_wizard_running}',
        docked: docked,
      );
    }
    if (ocr.volumeQueued) {
      return MangaOcrProgressBadge(
        key: const ValueKey<String>('manga_ocr_queued_badge'),
        text: 'OCR · ${t.manga_reader_ocr_queued}',
        shortText: 'OCR',
        busy: false,
        docked: docked,
      );
    }
    return null;
  }

  /// OCR 报错提示：自动识别找不到可用引擎时常驻（直到改了引擎 / 排上任务）。与
  /// 进度浮标互不依附，进度浮标隐藏 / 贴边时它照样完整显示。
  Widget? _buildOcrErrorNotice() {
    if (!host.chromeHostContentReady) return null;
    final MangaReaderOcrController ocr = host.chromeHostOcr;
    if (ocr.volumeNoEngine &&
        !ocr.volumeSettled &&
        host.chromeHostReaderPreferences.ocrTrigger == 'automatic') {
      return MangaOcrErrorNotice(
        key: const ValueKey<String>('manga_ocr_no_engine_notice'),
        text: t.manga_reader_ocr_unavailable_short,
      );
    }
    return null;
  }

  /// 页码右侧的状态胶囊：分镜导航状态；debug 下再挂一颗命中信息胶囊。
  Widget? _buildChromeStatus() {
    final List<Widget> chips = <Widget>[];
    // 与分镜导航同一判据：pagedVertical 也走分页几何、分镜导航对它照常工作，chip
    // 只认 spread 会让那个模式下有导航没状态。
    if (host.chromeHostPanelNavigationPref && host.chromeHostMode.isPaged) {
      final MangaPanelNavigator panels = host.chromeHostPanels;
      final PanelDetectionStatus? status = panels.status;
      if (status != null) {
        final String label = switch (status) {
          PanelDetectionStatus.ready =>
            panels.cursorIndex >= 0
                ? t.manga_panel_index(index: '${panels.cursorIndex + 1}')
                : t.manga_panel_navigation,
          PanelDetectionStatus.empty => t.manga_panel_none,
          PanelDetectionStatus.unavailable => t.manga_panel_model_unavailable,
          PanelDetectionStatus.failed => t.manga_panel_detect_failed,
        };
        chips.add(
          MangaChromeStatusChip(
            key: const ValueKey<String>('manga_panel_status'),
            text: label,
            warning:
                status == PanelDetectionStatus.failed ||
                status == PanelDetectionStatus.unavailable,
          ),
        );
      }
    }
    final ({String orientation, String? character, String? selected, int zoom})?
    hit = host.chromeHostDebugHit;
    if (kDebugMode && hit != null) {
      chips.add(
        MangaChromeStatusChip(
          key: const ValueKey<String>('manga_ocr_hit_debug'),
          text:
              '${hit.orientation == 'vertical' ? '竖排' : '横排'}'
              ' · ${hit.character ?? ''}'
              ' · ${hit.selected ?? ''}'
              ' · ${hit.zoom}%',
        ),
      );
    }
    if (chips.isEmpty) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < chips.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(width: 6),
          chips[i],
        ],
      ],
    );
  }

  /// chrome 全部动作，按用户的工具栏布局（[MangaControlLayout]）声明：底部工具栏、
  /// 右上角、「更多」三组，组内顺序 = 布局里的顺序。每颗带固定的收起优先级
  /// [MangaControlItem.foldPriority]（越大越晚收起）：
  ///
  ///  * 底部纯图标工具栏放不下时按优先级从低到高降到右上角；
  ///  * 右上角默认全部平铺，放不下才从尾部收进「⋯」；
  ///  * 「更多」里的恒在「⋯」里。
  ///
  /// 对当前书不适用的按钮（本地卷的章节目录、非手动触发的识别本卷、识别框开关是
  /// FAB 时的那颗……）在这里返回 null、不渲染，但仍留在布局里。
  List<List<MangaChromeAction>> _chromeActionGroups(BuildContext context) {
    // 当前窗口宽度下生效的工具栏布局（< [kMangaControlCompactWidth] 用窄窗那份）。
    final MangaControlLayout layout = host.chromeHostControlLayout(
      compact: MediaQuery.sizeOf(context).width < kMangaControlCompactWidth,
    );
    final MangaChromeSkin skin = MangaChromeSkin.of(context);
    List<MangaChromeAction> group(
      MangaControlSlot from,
      MangaChromeSlot to,
    ) => <MangaChromeAction>[
      for (final MangaControlItem item in layout.itemsIn(from))
        if (_chromeActionFor(skin, item, to) case final MangaChromeAction a) a,
    ];
    return <List<MangaChromeAction>>[
      group(MangaControlSlot.toolbar, MangaChromeSlot.toolbar),
      group(MangaControlSlot.top, MangaChromeSlot.top),
      group(MangaControlSlot.overflow, MangaChromeSlot.overflow),
    ];
  }

  IconData get _spreadPreferenceIcon =>
      switch (host.chromeHostSpreadPreference) {
        MangaSpreadPreference.auto => Icons.auto_awesome_motion_outlined,
        MangaSpreadPreference.single => Icons.crop_portrait_outlined,
        MangaSpreadPreference.double => Icons.menu_book_outlined,
      };

  String get _spreadPreferenceLabel =>
      switch (host.chromeHostSpreadPreference) {
        MangaSpreadPreference.auto => t.spread_auto,
        MangaSpreadPreference.single => t.spread_off,
        MangaSpreadPreference.double => t.spread_on,
      };

  /// 布局里的一颗按钮 → chrome 动作；不适用于当前书 / 运行态时返回 null。
  MangaChromeAction? _chromeActionFor(
    MangaChromeSkin skin,
    MangaControlItem item,
    MangaChromeSlot slot,
  ) {
    final int priority = item.foldPriority;
    final MangaReadingMode mode = host.chromeHostMode;
    final MangaReaderOcrController ocr = host.chromeHostOcr;
    switch (item) {
      case MangaControlItem.chapters:
        // 章节目录：只有书架里的在线条目才有「章」。本地卷（一卷一条目、无章节）
        // 和源浏览预览（没有书架身份）都不显示，免得给出一个点开必然是空的入口。
        if (host.chromeHostLoader.shelfEntry == null) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_chapters'),
          icon: Icons.list_alt_outlined,
          label: t.manga_series_chapters_action,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostSwitchingChapter
              ? null
              : host.chromeHostShowChapterPicker,
        );
      case MangaControlItem.pageGrid:
        // 页面一览：全部页缩略图网格，点一页跳过去。
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_page_grid_button'),
          icon: Icons.grid_view_rounded,
          label: t.manga_reader_page_grid,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostShowPageGrid,
        );
      case MangaControlItem.readingMode:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_mode_toggle_button'),
          icon: mode.isContinuous
              ? Icons.view_day_outlined
              : Icons.auto_stories_outlined,
          label: t.manga_mode_toggle,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostToggleReadingMode,
        );
      case MangaControlItem.spreadPreference:
        // 布局偏好（自动/单页/双页）循环切换：只对 spread 模式有意义，webtoon 恒
        // 单页。
        if (mode != MangaReadingMode.spread) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_spread_preference_button'),
          icon: _spreadPreferenceIcon,
          label: '${t.spread_mode}: $_spreadPreferenceLabel',
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostCycleSpreadPreference,
        );
      case MangaControlItem.direction:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_direction_button'),
          icon: _rtl ? Icons.arrow_back : Icons.arrow_forward,
          label: _rtl ? t.manga_direction_rtl : t.manga_direction_ltr,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostToggleDirection,
        );
      case MangaControlItem.quickSettings:
        // 快捷设置（方向 / 单双页 / 缩放 / 底色 / 亮度）；底部有「全部设置」。
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_quick_settings_button'),
          icon: Icons.tune_rounded,
          label: t.manga_reader_quick_settings,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostShowQuickSettings,
        );
      case MangaControlItem.readAloud:
        final bool reading = host.chromeHostReadAloudActive;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_read_aloud_button'),
          icon: reading
              ? FushiIcons.filled(FushiIcons.voice)
              : FushiIcons.voice,
          label: reading ? t.manga_read_aloud_stop : t.manga_read_aloud_start,
          slot: slot,
          priority: priority,
          active: reading,
          onPressed: host.chromeHostToggleReadAloud,
        );
      case MangaControlItem.textStrip:
        if (host.chromeHostSourceReviewActive) return null;
        final bool stripOn = host.chromeHostReaderPreferences.bubbleTextStrip;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_text_strip_button'),
          icon: stripOn
              ? FushiIcons.filled(FushiIcons.subtitles)
              : FushiIcons.subtitles,
          label: t.manga_reader_bubble_text_strip,
          slot: slot,
          priority: priority,
          active: stripOn,
          onPressed: host.chromeHostToggleTextStrip,
        );
      case MangaControlItem.ocrBoxes:
        // 没有 FAB 的设计系统里识别框开关是一颗普通开关按钮（开 = 强调色字形）；
        // 有 FAB 时它是 FAB，这里不出。
        return skin.primaryInToolbar(_ocrBoxesToggleAction(slot: slot));
      case MangaControlItem.ocrCancel:
        // 整卷 OCR 运行时给一个取消入口（真停任务；本页不会再自动排回去）。
        if (!ocr.volumeRunning) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_ocr_cancel_button'),
          icon: Icons.stop_circle_outlined,
          label: t.dialog_cancel,
          slot: slot,
          priority: priority,
          onPressed: ocr.cancelVolume,
        );
      case MangaControlItem.fullscreen:
        final MangaFullscreenController fullscreen = host.chromeHostFullscreen;
        if (!fullscreen.supported) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_fullscreen_button'),
          icon: fullscreen.isWindowFullscreen
              ? Icons.fullscreen_exit_rounded
              : Icons.fullscreen_rounded,
          label: t.shortcut_action_global_toggle_fullscreen,
          slot: slot,
          priority: priority,
          // The controller itself serializes native transitions. Keeping the
          // button enabled avoids rebuilding it as permanently disabled when the
          // final state update occurs before the transition's finally block
          // clears its guard.
          onPressed: () => unawaited(fullscreen.toggleWindowFullscreen()),
        );
      case MangaControlItem.bookmarks:
        // 书签：要有持久书行（在线源预览没有书身份）。当前屏已有书签 = 实心 +
        // 选中底。
        if (!host.chromeHostBookmarksAvailable) return null;
        final bool marked = host.chromeHostBookmarkedHere;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_bookmarks_button'),
          icon: marked ? FushiIcons.bookmark : FushiIcons.bookmarkAdd,
          label: t.manga_reader_bookmarks,
          slot: slot,
          priority: priority,
          active: marked,
          onPressed: host.chromeHostShowBookmarks,
        );
      case MangaControlItem.settings:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_settings_button'),
          icon: Icons.settings_outlined,
          label: t.manga_reader_settings,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostShowReaderSettings,
        );
      case MangaControlItem.ocrVolume:
        // 默认进入即整卷识别；触发方式设成「手动」或本作品停用时才给这个入口。
        if (!ocr.showManualVolumeAction) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_ocr_volume_button'),
          icon: Icons.document_scanner_outlined,
          label: t.manga_reader_ocr_volume,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(ocr.maybeStartVolume(userInitiated: true)),
        );
      case MangaControlItem.backToStart:
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_start_button'),
          icon: mode.isContinuous || mode == MangaReadingMode.pagedVertical
              ? Icons.vertical_align_top
              : (_rtl ? Icons.last_page : Icons.first_page),
          label: t.manga_reader_back_to_start,
          slot: slot,
          priority: priority,
          onPressed: () =>
              host.chromeHostJumpToPage(0, source: JumpSource.restart),
        );
      case MangaControlItem.ocrRerun:
        if (!ocr.showRerunVolumeAction) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_ocr_rerun_button'),
          icon: Icons.document_scanner_outlined,
          label: t.manga_reader_ocr_rerun,
          slot: slot,
          priority: priority,
          onPressed: () => unawaited(ocr.rerunVolume()),
        );
      case MangaControlItem.hideChrome:
        // BUG-1888：隐藏界面。与快捷键（默认 M / 手柄 Y）同一个执行体。
        return MangaChromeAction(
          key: const ValueKey<String>('manga_chrome_hide_button'),
          icon: Icons.visibility_off_outlined,
          label: t.manga_interface_hide,
          slot: slot,
          priority: priority,
          onPressed: _chrome.toggleVisible,
        );
      case MangaControlItem.statistics:
        // 回看态（卡片来源隔离会话）不建时钟，没有可看的会话统计。
        if (host.chromeHostSourceReviewActive) return null;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_statistics_button'),
          icon: FushiIcons.statistics,
          label: t.reading_statistics,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostOpenStatistics,
        );
      case MangaControlItem.studyTimer:
        if (host.chromeHostSourceReviewActive) return null;
        // 图标 / 文案按手动暂停旗换，文案是「按下去会怎样」（同小说计时键）。
        final bool paused = host.chromeHostStudy.manualPause;
        return MangaChromeAction(
          key: const ValueKey<String>('manga_reader_study_timer_button'),
          icon: paused ? FushiIcons.timerOff : FushiIcons.timer,
          label: paused
              ? t.reader_stats_clock_resume
              : t.reader_stats_clock_pause,
          slot: slot,
          priority: priority,
          onPressed: host.chromeHostToggleStudyClock,
        );
    }
  }
}

/// 跳页框：输入 1 起的页号；取消 / 输入不成数时返回 null。
Future<int?> showMangaPageJumpDialog(
  BuildContext context, {
  required int currentPage,
  required int total,
}) {
  String input = '$currentPage';
  return showAppDialog<int>(
    context: context,
    builder: (BuildContext dialogContext) => FushiAlertDialog(
      title: Text(t.manga_jump_to_page),
      content: FushiTextFormFieldControl(
        initialValue: input,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
        ],
        decoration: InputDecoration(
          labelText: t.manga_page_number_hint(total: total),
        ),
        onFieldSubmitted: (String value) =>
            Navigator.pop(dialogContext, int.tryParse(value)),
        onChanged: (String value) => input = value,
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(t.dialog_cancel),
        ),
        FushiFilledButton(
          onPressed: () => Navigator.pop(dialogContext, int.tryParse(input)),
          child: Text(t.dialog_ok),
        ),
      ],
    ),
  );
}
