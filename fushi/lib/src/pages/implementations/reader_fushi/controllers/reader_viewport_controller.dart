import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/fushi_fold_posture.dart';

/// 视口尺寸变化是否大到需要重排分页（BUG-210 / TODO-146）。
///
/// 桌面端用户报「翻页有时跳回章节开头」。根因不在 JS `paginate`（真实 Chromium
/// 引擎下逐页步进稳健，BUG-169 修复有效），而在 `_syncPageSize` 的旧判定：宽度用
/// **精确浮点不等** `w != lastSyncedWidth`（零容差），高度才用
/// `(h - last).abs() >= 1`（1px 容差）。Windows 桌面（`flutter_inappwebview_windows`
/// fork 渲染 EPUB）在翻页/重绘时常报 sub-pixel 视口宽抖动，零容差让任意 0.x px 宽差
/// 都判 `widthChanged` → 走整章重载（`_navigateToChapter` 重新 load + 粗粒度 progress
/// 恢复）：progress 分辨率低 → 落到错误的、通常更靠前的页（progress<=0 时直接
/// `scrollToProgressPaged` 回 `contentFirstPageScroll` = 章节开头），即用户感知的
/// 「翻页跳回章节开头」。
///
/// 修复 = 让宽、高用**同一个 1px 容差**判定（消除「宽零容差」这个特例）。真正的
/// 旋转 / 窗口 resize 宽度大变（远 > 1px）仍照常重排，零破坏。返回 `(width, height)`
/// 两个布尔；任一为真就按新视口原地重排（`updatePageSize`）。
({bool width, bool height}) readerViewportNeedsRepaginate({
  required double width,
  required double height,
  required double lastWidth,
  required double lastHeight,
  double tolerancePx = 1.0,
}) {
  final bool widthChanged =
      lastWidth > 0 && (width - lastWidth).abs() >= tolerancePx;
  final bool heightChanged = (height - lastHeight).abs() >= tolerancePx;
  return (width: widthChanged, height: heightChanged);
}

/// TODO-690 / BUG-399：桌面窗口拖边框 resize 后阅读器文字渲染错乱、不自动重排，
/// 翻页才恢复。唯一 resize→重排入口曾是 `didChangeMetrics` → `_syncPageSize`，但
/// Windows 拖边框时 `didChangeMetrics` / `MediaQuery.size` 更新滞后，JS 分页几何缓存
/// （`--page-width/height` / `this.pageWidth` / `_contW` / `paginationMetrics`）无人
/// 失效，导致错位。修复用阅读器树内的透明 `LayoutBuilder` 监听约束变化作为更早更可靠
/// 的 resize 通道（[ReaderViewportController.noteLayoutConstraints]）。
///
/// 本纯谓词决定一次新的布局约束相对上次记录的约束，是否大到需要触发尾沿防抖重排：
/// 复用 [readerViewportNeedsRepaginate] 的 1px 容差与 `lastWidth>0` 门控（不另写阈
/// 值），宽或高任一维度变化超阈值即返回 true。`LayoutBuilder` 的 `constraints` 与
/// `_syncPageSize` 读的 `MediaQuery.size` 同处 Neutralizer 反缩放还原后的坐标空间，
/// 数值等价，所以两条路径靠已分页基线（[ReaderViewportController.takeViewportResize]）
/// 天然去重幂等。
bool readerLayoutResizeNeedsRepaginate({
  required double width,
  required double height,
  required double lastWidth,
  required double lastHeight,
  double tolerancePx = 1.0,
}) {
  final ({bool width, bool height}) changed = readerViewportNeedsRepaginate(
    width: width,
    height: height,
    lastWidth: lastWidth,
    lastHeight: lastHeight,
    tolerancePx: tolerancePx,
  );
  return changed.width || changed.height;
}

/// 小说阅读器「视口与排版尺寸」子域（G6 从阅读器 State 拆出）。
///
/// 持有正文排版所依赖的、来自窗口 / 系统的全部几何事实，页面只做编排（拿到「变了」
/// 之后决定回喂 inset、重下发样式、整书重载还是重排分页）：
///
/// - **系统 inset**（[topInset] / [bottomInset]）：`didChangeDependencies` 读到的
///   `viewPadding`，[adoptSystemInsets] 是唯一写点，返回是否变了（TODO-1375：变了要把
///   新 inset 回喂给 WebView 的分页几何）。
/// - **动效开关**（[motionEnabled]）：上次写进正文 CSS 的 `fushiMotionEnabled`；
///   [adoptMotionEnabled] 返回是否变了（变了要失效样式缓存、热下发）。
/// - **折叠屏姿态与窗口尺寸**（[foldState] / [windowSize]）：单双页「自动」与铰链缝
///   看它们（[spreadLayout] / [hingeGutterPx] / [spreadGutterPx] / [columnGap]），判据
///   只此一份；[adoptFoldPosture] 写入并回答「实际生效的单双页 / 铰链缝是否变了」。
/// - **窗口全屏镜像**（[windowFullscreen]）：底栏全屏按钮的图标镜像（真相在 native
///   窗口，切换前先读真值），以及 native 往返的串行闸（[beginFullscreenTransition] /
///   [endFullscreenTransition]）。
/// - **分页尺寸基线**：setup 脚本注入 JS 时实际用的分页尺寸（[notePaginatedSize]，
///   BUG-111）、content-ready 后据它落定的已分页基线（[adoptPaginatedBaseline]）、
///   resize 判定（[takeViewportResize]）、布局约束通道（[noteLayoutConstraints]）与两条
///   resize 通道共享的 ~50ms 尾沿防抖（[armResizeDebounce]，到点调 `onResizeSettled`）。
///
/// 三种 view mode（paginated / continuous / vn）共用这些几何事实，没有 mode 分支。
final class ReaderViewportController {
  ReaderViewportController({required VoidCallback onResizeSettled})
    : _onResizeSettled = onResizeSettled;

  final VoidCallback _onResizeSettled;

  // ── 系统 inset ───────────────────────────────────────────────────

  double _topInset = 0;
  double _bottomInset = 0;
  double _leftInset = 0;
  double _rightInset = 0;

  /// 系统安全区顶部 inset（notch / 状态栏 / 桌面沉浸标题栏）。
  double get topInset => _topInset;

  /// 系统安全区底部 inset（手势条）。
  double get bottomInset => _bottomInset;

  /// 系统安全区左侧 inset（横屏刘海 / 挖孔 / 侧边手势区）。
  double get leftInset => _leftInset;

  /// 系统安全区右侧 inset（横屏刘海 / 挖孔 / 侧边手势区）。
  double get rightInset => _rightInset;

  /// 记下本帧的 `viewPadding`，返回四边安全区 inset 是否有变化。
  bool adoptSystemInsets(EdgeInsets viewPadding) {
    final bool changed =
        viewPadding.top != _topInset ||
        viewPadding.bottom != _bottomInset ||
        viewPadding.left != _leftInset ||
        viewPadding.right != _rightInset;
    _topInset = viewPadding.top;
    _bottomInset = viewPadding.bottom;
    _leftInset = viewPadding.left;
    _rightInset = viewPadding.right;
    return changed;
  }

  // ── 动效开关 ─────────────────────────────────────────────────────

  bool _motionEnabled = true;

  /// 上次写进正文 CSS 的 `fushiMotionEnabled`（系统「减弱动态效果」/ 墨水屏）。
  bool get motionEnabled => _motionEnabled;

  /// 记下本帧的动效开关，返回是否变了。
  bool adoptMotionEnabled(bool enabled) {
    if (enabled == _motionEnabled) return false;
    _motionEnabled = enabled;
    return true;
  }

  // ── 折叠屏姿态与窗口尺寸 ─────────────────────────────────────────

  FushiFoldState _foldState = FushiFoldState.flat;
  Size _windowSize = Size.zero;

  /// 最近一次看到的折叠状态：单双页「自动」看它（只影响本次排版，不写回偏好）。
  FushiFoldState get foldState => _foldState;

  /// 最近一次看到的窗口尺寸（单双页「自动」与中缝位置看它）。
  Size get windowSize => _windowSize;

  /// 本次排版实际的单双页（偏好 + 视图模式 + 横竖排 + 窗口 + 竖向折痕）。正文 CSS、
  /// 铰链缝、卷页纸面都按它，判据只此一份。
  ReaderSpreadLayout spreadLayout(ReaderSettings settings) {
    return resolveReaderSpreadLayout(
      preference: settings.pageSpread,
      viewMode: settings.viewMode,
      writingMode: settings.writingMode,
      hasFoldSpine: _foldState.hasSpine,
      window: _windowSize,
    );
  }

  /// 两页之间的中缝在 [width] 宽的正文视口里的 x（逻辑像素）：正文 content-box 的中线。
  /// 左右页边距是视口宽的百分比、叠加左右系统安全区，改边距或旋转时跟着变。铰链缝与
  /// 卷页的书脊都取这一份。
  double spreadSpineX(ReaderSettings settings, {required double width}) {
    final double marginLeftPx = width * math.max(0, settings.marginLeft) / 100;
    final double marginRightPx =
        width * math.max(0, settings.marginRight) / 100;
    return marginLeftPx +
        _leftInset +
        (width - marginLeftPx - marginRightPx - _leftInset - _rightInset) / 2;
  }

  /// 窗口有竖向折痕时两页之间要让出的铰链缝（逻辑像素，`fushiHingeGutterPx`）；
  /// 没有折痕为 0。按正文 content-box 中线现算。
  double hingeGutterPx(ReaderSettings settings) {
    if (!_foldState.hasSpine) return 0;
    return fushiHingeGutterPx(
      fold: _foldState,
      contentCenterX: spreadSpineX(settings, width: _windowSize.width),
    );
  }

  /// 图片跨页文档（`buildSpreadPageHtml`，两半各占半屏、以窗口中线为界）的铰链缝。
  double get spreadGutterPx => fushiHingeGutterPx(
    fold: _foldState,
    contentCenterX: _windowSize.width / 2,
  );

  /// 本次排版的两页间隙覆盖（盖住铰链；单页 / 无折痕为 null）。
  int? columnGap(ReaderSettings settings) =>
      ReaderContentStyles.foldColumnGapPx(
        hingeGutterPx: hingeGutterPx(settings),
        layout: spreadLayout(settings),
      );

  /// 记下本帧的折叠姿态与窗口尺寸（半开成书本、展开内屏、旋转、拖窗口），返回是否要
  /// 整书重排：只有**实际生效**的单双页或铰链缝变了才要——单双页是结构性布局键（与改
  /// 「单双页」设置同走整书重载，保留阅读位置）。[settings] 为 null（设置未就绪）时只
  /// 记录、不要求重排；当前是图片跨页文档（[spreadDocumentLoaded]）时铰链缝变了也要重挂。
  bool adoptFoldPosture({
    required FushiFoldState fold,
    required Size windowSize,
    required ReaderSettings? settings,
    required bool spreadDocumentLoaded,
  }) {
    if (fold == _foldState && windowSize == _windowSize) return false;
    final ReaderSpreadLayout? beforeLayout = settings == null
        ? null
        : spreadLayout(settings);
    final int? beforeGap = settings == null ? null : columnGap(settings);
    final double beforeSpreadGutter = spreadGutterPx;
    _foldState = fold;
    _windowSize = windowSize;
    if (settings == null) return false;
    final bool spreadChanged =
        spreadDocumentLoaded && beforeSpreadGutter != spreadGutterPx;
    return beforeLayout != spreadLayout(settings) ||
        beforeGap != columnGap(settings) ||
        spreadChanged;
  }

  // ── 窗口全屏镜像 ─────────────────────────────────────────────────

  bool _windowFullscreen = false;
  bool _fullscreenTransitioning = false;

  /// 底栏全屏按钮的图标状态（进/出全屏两个图标）。
  ///
  /// 只是**显示用的镜像**，不是真相源：真相在 native 窗口那边，每次切换都先读它再取反。
  /// 用户改用快捷键（默认 F11）切换时这份镜像会短暂落后一帧图标——不影响任何行为，
  /// 下一次按按钮仍按真值走。
  bool get windowFullscreen => _windowFullscreen;

  /// 把镜像对到 native 回读的值，返回是否变了（变了页面重建换图标）。
  bool adoptWindowFullscreen(bool fullscreen) {
    if (fullscreen == _windowFullscreen) return false;
    _windowFullscreen = fullscreen;
    return true;
  }

  /// 全屏切换的串行闸：native 往返期间再点按钮不重入。已在途返回 false。
  bool beginFullscreenTransition() {
    if (_fullscreenTransitioning) return false;
    _fullscreenTransitioning = true;
    return true;
  }

  /// 放开全屏切换的串行闸（切换的 finally 里调）。
  void endFullscreenTransition() => _fullscreenTransitioning = false;

  // ── 分页尺寸基线与 resize 防抖 ───────────────────────────────────

  /// 已分页基线：`_syncPageSize` 比对的「上次重排时的视口」。
  double _syncedWidth = 0;
  double _syncedHeight = 0;

  /// BUG-111：最近一次 setup 脚本注入 JS 时实际用作 dartPageWidth/Height 的尺寸
  /// （= 当时 MediaQuery 读到的视口）。content-ready 后必须用它作为「已分页基线」，
  /// 而不是用 content-ready 那一刻的当前 MediaQuery——否则初始重排校验永远 no-op。
  /// 界面缩放(scale!=1.0)未 settle 时初始分页宽度会偏窄，靠这条基线让 content-ready
  /// 后的 `_syncPageSize` 检出差异并重排。
  Size _paginatedSize = Size.zero;

  /// 上次喂给防抖判定的布局约束尺寸（与已分页基线同坐标空间，但这条跟踪「约束」而非
  /// 「已分页基线」，避免同一尺寸的多帧重复起 timer）。
  double _constraintWidth = 0;
  double _constraintHeight = 0;

  /// TODO-690 / BUG-399：resize 的尾沿防抖。拖拽停手后最终尺寸落一次重排；dispose 取消。
  Timer? _resizeDebounce;

  // ── 换排版期间的阅读锚 ───────────────────────────────────────────

  /// 引擎在侧板让位前采到的阅读锚（章内学习单位偏移）；不在让位中或采不到为 -1。让位
  /// 让自动双页变单页时要整章重载，那时进度回传正被挡着，恢复目标取它。
  int resizeAnchor = -1;

  /// 正在进行的这次装载只是给同一处换排版：恢复锚要继续持有（`initialAnchorHeld`）。
  /// 每次装载开始时由发起方写。
  bool holdRestoredAnchor = false;

  /// setup 脚本把 [size] 作为 JS 分页的权威宽高下发（BUG-111）。
  void notePaginatedSize(Size size) => _paginatedSize = size;

  /// content-ready：已分页基线取「JS 实际分页用的尺寸」（[notePaginatedSize]），
  /// 不是当前 MediaQuery——这样后续 resize 才与真正生效的版面宽度比对。
  void adoptPaginatedBaseline() {
    _syncedWidth = _paginatedSize.width;
    _syncedHeight = _paginatedSize.height;
  }

  /// [size] 相对已分页基线是否需要重排（BUG-210 / TODO-146：宽、高共用 1px 容差，见
  /// [readerViewportNeedsRepaginate]）。任一维变了就把基线推进到 [size]。
  ({bool width, bool height}) takeViewportResize(Size size) {
    final ({bool width, bool height}) repaginate =
        readerViewportNeedsRepaginate(
          width: size.width,
          height: size.height,
          lastWidth: _syncedWidth,
          lastHeight: _syncedHeight,
        );
    if (repaginate.width || repaginate.height) {
      _syncedWidth = size.width;
      _syncedHeight = size.height;
    }
    return repaginate;
  }

  /// TODO-690 / BUG-399：阅读器树内透明 `LayoutBuilder` 的 resize 通道。
  ///
  /// builder 每帧把 `constraints` 与上次记录的约束比对（[readerLayoutResizeNeedsRepaginate]
  /// 的 1px 容差），超阈值则武装尾沿防抖（[armResizeDebounce]）。builder 内**不做**任何
  /// 几何变换，只读 constraints；约束未变（同一尺寸多帧重建）时早退，不重复起 timer。
  void noteLayoutConstraints(BoxConstraints constraints) {
    final double w = constraints.maxWidth;
    final double h = constraints.maxHeight;
    if (!w.isFinite || !h.isFinite) return;
    final bool needsRepaginate = readerLayoutResizeNeedsRepaginate(
      width: w,
      height: h,
      lastWidth: _constraintWidth,
      lastHeight: _constraintHeight,
    );
    _constraintWidth = w;
    _constraintHeight = h;
    if (!needsRepaginate) return;
    armResizeDebounce();
  }

  /// BUG-438 / TODO-889 / TODO-690：resize→重排的共享 ~50ms 尾沿防抖武装点
  /// （`didChangeMetrics` 与 [noteLayoutConstraints] 共用）。先取消旧 timer 再起新的
  /// （拖拽期不堆积），到点调 `onResizeSettled`（页面的 `_syncPageSize`，它内部的基线
  /// 判定天然去重幂等）。
  void armResizeDebounce() {
    _resizeDebounce?.cancel();
    _resizeDebounce = Timer(const Duration(milliseconds: 50), _onResizeSettled);
  }

  /// 页面销毁：取消 resize 防抖，timer 不在页面销毁后回调。
  void dispose() {
    _resizeDebounce?.cancel();
    _resizeDebounce = null;
  }
}
