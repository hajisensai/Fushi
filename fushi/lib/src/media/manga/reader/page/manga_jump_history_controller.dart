/// 漫画阅读器「跳转记录」（与小说阅读器 `reader_fushi/jump_history.part.dart`、
/// 视频播放器同一套口径，共用 [JumpHistory] 与 `fushi_jump_history_controls.dart`）。
///
/// L4 拆漫画页 State 第三轮：原先是 `manga_jump_history.part.dart` 里的
/// `_MangaJumpBack` 扩展加 State 上的 `_jumpHistory` / `_jumpHistoryRestoring` /
/// `_jumpHistoryPrefs` / `_jumpHistoryAutoHide` 四个字段与 `_markMangaJumpHistoryDirty`，
/// 现整块收进本控制器；页面只经 [MangaJumpHistoryHost] 给它正文与 chrome 状态。
///
/// 记录口径：**非连续**跳转在动手之前记下出发点——章节目录选章、底栏上一章 /
/// 下一章按钮、页码滑块拖动松手、跳页对话框、页面一览、「回到开头」、桌面控制
/// 通道（`fushi_cli reader`）跳页 / 跳章。逐页翻页、分镜导航、webtoon 锚点翻页、
/// 翻过章节边界自动换章、换单双页 / 阅读模式时的保位重排都**不**记。历史只活在
/// 本次阅读会话（页面生命周期），不落库。
///
/// 呈现（所有者 2026-11-02 定稿）：
///  * 顶栏动作胶囊最前面一组纯图标：↶ 返回，走过返回后多出 ↷ 前进；落点只进
///    tooltip。长按 / 右键打开「跳转记录」面板。没跳转过不出现，跟着顶栏显隐，
///    顶栏收着时跳转不做任何提示。设置可关（关了照样记录）、可按秒自动隐藏
///    （[JumpHistoryAutoHide]，只藏图标）。
///  * 「⋯」里的「跳转记录」：有历史时才有，打开面板（点哪条跳哪条，页头清除）。
///  * 底栏页码滑块上画**同一话内**的返回 / 前进落点刻度；跨话的点只在面板里。
library;

import 'dart:async';

import 'package:fushi/src/media/manga/library/online_manga_chapter_updates.dart'
    show mangaChapterDisplayName;
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/reader/manga_chapter_navigation_guard.dart';
import 'package:fushi/src/media/manga/reader/manga_jump_point.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart'
    show MangaChromeAction, MangaChromeSlot, mangaJumpMarkFraction;
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarItem;
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart' show BuildContext;

/// 跳转记录控制器向页面要的东西：页面还在不在、弹面板用的 context、正文、
/// 「本章未下载」态、chrome 动作是否可用，以及历史变了时重建 chrome。
abstract interface class MangaJumpHistoryHost {
  /// 页面还挂着（`State.mounted`）。
  bool get jumpHostAlive;

  /// 弹「跳转记录」面板用的 context。
  BuildContext get jumpHostContext;

  /// 当前正文；加载失败时为 null。
  MokuroPayload? get jumpHostPayload;

  /// 当前是「本章未下载」态。
  bool get jumpHostChapterNotDownloaded;

  /// 顶栏 / 「⋯」动作此刻可用（正文就绪、不在卡片来源回看等）。
  bool get jumpHostChromeActionsEnabled;

  /// 历史 / 图标显隐变了：重建 chrome。
  void jumpHostChanged();
}

/// 跳转记录：历史栈、返回 / 前进 / 面板、顶栏图标、「⋯」入口与滑块刻度。
class MangaJumpHistoryController {
  MangaJumpHistoryController({
    required MangaJumpHistoryHost host,
    required MangaReaderNavigator navigator,
    required MangaChapterLoader loader,
    required MangaReaderSettingsController settings,
    required PreferencesRepository prefs,
  }) : _host = host,
       _nav = navigator,
       _loader = loader,
       _settings = settings,
       _prefsRepo = prefs;

  final MangaJumpHistoryHost _host;
  final MangaReaderNavigator _nav;
  final MangaChapterLoader _loader;
  final MangaReaderSettingsController _settings;
  final PreferencesRepository _prefsRepo;

  /// 「跳转回退」历史：非连续跳转前压出发点。
  final JumpHistory<MangaJumpPoint> _history = JumpHistory<MangaJumpPoint>(
    isSamePlace: MangaJumpPoint.isSamePlace,
  );

  /// 正在执行返回 / 前进：期间的跳转不再入栈。
  bool _restoring = false;

  /// 「跳转记录」三项设置（顶栏图标 / 刻度 / 自动隐藏）：只在这三项变化时通知，
  /// 据此重建 chrome，设置一改图标与刻度立刻跟上。首次用到才建；[dispose] 只释放
  /// 建过的那份（没走到顶栏就退出的页面不必建）。
  JumpHistoryPrefsListenable get _prefs =>
      _prefsOrNull ??= JumpHistoryPrefsListenable.fromRepository(_prefsRepo)
        ..addListener(_markDirty);
  JumpHistoryPrefsListenable? _prefsOrNull;

  /// 顶栏跳转图标的自动隐藏计时（时长取 [_prefs]；到时只藏图标，历史 / 面板 /
  /// 刻度照旧）。到点通知时重建 chrome。同样首次用到才建。
  JumpHistoryAutoHide get _autoHide =>
      _autoHideOrNull ??= JumpHistoryAutoHide(prefs: _prefs)
        ..addListener(_markDirty);
  JumpHistoryAutoHide? _autoHideOrNull;

  void dispose() {
    _autoHideOrNull?.dispose();
    _prefsOrNull?.dispose();
  }

  void _markDirty() {
    if (_host.jumpHostAlive) _host.jumpHostChanged();
  }

  /// 当前位置。正文没装好（加载失败）返回 null；「本章未下载」态仍给章 + 第 0 页，
  /// 这样换去一个打不开的章之后还能「返回」原处。
  MangaJumpPoint? _currentPoint() {
    final MokuroPayload? payload = _host.jumpHostPayload;
    final String? chapterKey = _loader.shelfChapterKey;
    if (payload == null) {
      if (_host.jumpHostChapterNotDownloaded && chapterKey != null) {
        return MangaJumpPoint(chapterKey: chapterKey, page: 0, pageCount: 0);
      }
      return null;
    }
    return MangaJumpPoint(
      chapterKey: chapterKey,
      page: _nav.currentPage,
      pageCount: payload.images.length,
      fraction: _nav.mode.isContinuous ? _nav.currentFraction : 0,
    );
  }

  /// 非连续跳转入口在动手**之前**调用（同步：位置全在 Dart 侧）。
  ///
  /// [targetPage]：章内跳页的落点（0-based）。落点就在当前屏（同一 spread）时
  /// 不算跳转——滑块拖了又放回原处、跳页框填当前页都不该留历史。[source] 是这次
  /// 跳转的动作（面板副标题）。
  void recordDeparture({required JumpSource source, int? targetPage}) {
    if (_restoring || _nav.switchingChapter || !_host.jumpHostAlive) return;
    if (targetPage != null &&
        mangaSpreadIndexForPage(_nav.spreads, targetPage) ==
            _nav.currentSpread) {
      return;
    }
    final MangaJumpPoint? here = _currentPoint();
    if (here == null) return;
    _history.recordDeparture(here, source: source);
    _onChanged(jumped: true);
  }

  /// 历史变了：重建 chrome（图标 / 刻度 / 菜单项）；[jumped] = 刚发生一次跳转
  /// （含返回 / 前进 / 面板跳转），自动隐藏重新计时。
  void _onChanged({required bool jumped}) {
    if (!_host.jumpHostAlive) return;
    if (jumped) {
      _autoHide.markJump();
    } else {
      _markDirty();
    }
  }

  /// 走 [steps] 步：负 = 返回 N 步，正 = 前进 N 步（面板里点某一行同此）。
  Future<void> _walk(int steps) async {
    if (steps == 0 || _restoring || _nav.switchingChapter) return;
    final MangaJumpPoint? here = _currentPoint();
    if (here == null) return;
    final MangaJumpPoint? target = steps > 0
        ? _history.goForwardSteps(here, steps)
        : _history.goBackSteps(here, -steps);
    if (target == null) return;
    _restoring = true;
    _onChanged(jumped: true);
    try {
      await _restore(target);
    } finally {
      _restoring = false;
    }
  }

  /// 跳回历史里的一个落点（可能跨章）：一次导航边界（[guardMangaChapterNavigation]）。
  Future<void> _restore(MangaJumpPoint point) => guardMangaChapterNavigation(
    'restoreJumpPoint',
    () => _restoreUnguarded(point),
    mounted: () => _host.jumpHostAlive,
  );

  Future<void> _restoreUnguarded(MangaJumpPoint point) async {
    final String? chapterKey = point.chapterKey;
    if (chapterKey != null && chapterKey != _loader.shelfChapterKey) {
      final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
      final int index = entry?.indexOfChapterKey(chapterKey) ?? -1;
      // 章已不在列表里（源刷新后被删）：落不了地，丢掉这一步。
      if (index < 0) return;
      await _nav.switchToChapter(index, initialPage: point.page);
      if (!_host.jumpHostAlive || _loader.shelfChapterKey != chapterKey) {
        return;
      }
      // 跨章装载只按页落地；webtoon 的页内偏移再补一步。
      if (point.fraction > 0 && _nav.mode.isContinuous) {
        await _nav.jumpToPage(point.page + 1, fraction: point.fraction);
      }
      return;
    }
    await _nav.jumpToPage(point.page + 1, fraction: point.fraction);
  }

  void _clear() {
    _history.clear();
    _autoHide.reset();
    _onChanged(jumped: false);
  }

  String? _chapterNameOf(String? chapterKey) {
    final OnlineMangaLibraryEntry? entry = _loader.shelfEntry;
    if (entry == null || chapterKey == null) return null;
    final int index = entry.indexOfChapterKey(chapterKey);
    if (index < 0) return null;
    return mangaChapterDisplayName(entry.chapters[index]);
  }

  /// 落点文案；[alwaysShowChapter] 见 [mangaJumpPointLabel]（面板用 true）。
  String _label(MangaJumpPoint point, {bool alwaysShowChapter = false}) =>
      mangaJumpPointLabel(
        point: point,
        currentChapterKey: _loader.shelfChapterKey,
        chapterName: _chapterNameOf(point.chapterKey),
        alwaysShowChapter: alwaysShowChapter,
      );

  /// 打开「跳转记录」面板：各行与当前位置都是 `第 N 话 · 页码`。
  Future<void> _showPanel() async {
    if (!_host.jumpHostAlive) return;
    final MangaJumpPoint? here = _currentPoint();
    await showJumpHistoryPanel<MangaJumpPoint>(
      context: _host.jumpHostContext,
      history: _history,
      labelOf: (MangaJumpPoint p) => _label(p, alwaysShowChapter: true),
      currentLabel: here == null ? '' : _label(here, alwaysShowChapter: true),
      onWalk: (int steps) => unawaited(_walk(steps)),
      onClear: _clear,
    );
  }

  /// 顶栏动作胶囊最前面的返回 / 前进图标；设置关了、没历史、过了自动隐藏时限、
  /// 正文没就绪时为空。
  List<FushiToolbarItem> toolbarItems() {
    if (!_host.jumpHostChromeActionsEnabled ||
        !jumpHistoryToolbarVisible(
          enabled: _prefs.value.toolbar,
          hasHistory: !_history.isEmpty,
          expired: _autoHide.expired,
        )) {
      return const <FushiToolbarItem>[];
    }
    final MangaJumpPoint? back = _history.backTarget;
    final MangaJumpPoint? forward = _history.forwardTarget;
    return jumpHistoryToolbarItems(
      backLabel: back == null ? null : _label(back),
      forwardLabel: forward == null ? null : _label(forward),
      onBack: () => unawaited(_walk(-1)),
      onForward: () => unawaited(_walk(1)),
      onOpenPanel: () => unawaited(_showPanel()),
    );
  }

  /// 「⋯」里的「跳转记录」入口：有历史时才有（顶栏图标关掉 / 自动隐藏后仍能开面板）。
  MangaChromeAction? menuAction() {
    if (!_host.jumpHostChromeActionsEnabled || _history.isEmpty) return null;
    final FushiToolbarItem item = jumpHistoryPanelMenuItem(
      onOpen: () => unawaited(_showPanel()),
    );
    return MangaChromeAction(
      key: item.key,
      icon: item.icon,
      label: item.label,
      slot: MangaChromeSlot.overflow,
      onPressed: item.onPressed,
    );
  }

  /// 页码滑块上的落点刻度：只画本话内的点（跨话的只在面板里）；设置关了为 null。
  ({List<double> back, List<double> forward})? marks() {
    if (!_prefs.value.progressMarks || _history.isEmpty) return null;
    final int pageCount = _host.jumpHostPayload?.images.length ?? 0;
    final String? chapterKey = _loader.shelfChapterKey;
    final bool rtl = _settings.spreadDirection == 'rtl';
    return jumpHistoryMarkFractions<MangaJumpPoint>(
      _history,
      (MangaJumpPoint p) => p.chapterKey != chapterKey
          ? null
          : mangaJumpMarkFraction(
              pageIndex: p.page,
              pageCount: pageCount,
              rtl: rtl,
            ),
    );
  }
}
