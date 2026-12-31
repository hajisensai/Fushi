import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_card.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_soft_keyboard.dart';
import 'package:fushi/src/utils/components/fushi_text_field_input_suffix.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

class FushiLogPanel extends StatefulWidget {
  const FushiLogPanel({
    required this.log,
    required this.shareAction,
    super.key,
  });

  final String log;
  final ValueChanged<String> shareAction;

  @override
  State<FushiLogPanel> createState() => _FushiLogPanelState();
}

class _FushiLogPanelState extends State<FushiLogPanel> {
  // TODO-762：日志正文从「单个 `TextField`（maxLines:null, expands:true）全量渲染」
  // 改为按行 `ListView.builder` 懒加载。错误/调试日志最大 ~512KB、数万行
  // monospace，旧实现把整段一次性在 UI 线程做 `TextPainter.layout`（无行虚拟化），
  // 首帧 layout 几百 ms~数秒 → 打开「错误日志」卡顿。改为 ListView.builder 后只对
  // 视口内行做 layout，首帧恒定。选区/复制改由 `SelectionArea` 跨行提供。
  //
  // BUG-119 不回归（最高风险点）：旧实现之所以用 TextField，是为了让 EditableText
  // 当唯一滚动器，避免拖拽选区时被祖先 Scrollable 的 bringIntoView「拽回」。这里
  // 保留同一道防线——把 [_LogSelectionScrollController] 接到 ListView 的 controller：
  // 拖拽选区期间，除「指针贴边 + 朝外侧」的合法边缘自动滚动外，一律拦掉程序化
  // `jumpTo`/`animateTo`（选区把视口往光标/extent 拽回的来源），手动滚动不受影响。
  // SelectionArea 套纯 Text（无 EditableText caret）本就没有旧的 caret bringIntoView
  // 来源，此 gate 作为纵深防御守住不变式。守卫 `log_panel_scroll_select_guard_test`。
  late final _LogSelectionScrollController _scrollController =
      _LogSelectionScrollController();

  // BUG-1582 / flutter#119355：拿到 SelectionArea 的 state 以便主动清选区。
  // `SelectionAreaState.selectableRegion` 是公开 getter，不必把 SelectionArea
  // 换成裸 SelectableRegion（那会连带重写 selectionControls / magnifier 的平台
  // 分流，风险远大于收益）。
  final GlobalKey<SelectionAreaState> _selectionAreaKey =
      GlobalKey<SelectionAreaState>();

  // 当前是否真的有选区。只作清理前的短路判据，不参与渲染，故不进 setState。
  bool _hasSelection = false;

  /// BUG-1582：用户主动滚动后丢弃选区。
  ///
  /// 根因在框架（flutter#119355）：`SelectionArea` 套 `Scrollable` 时，选区端点
  /// 所在的行被 `ListView.builder` 回收/detach 后，`_ScrollableSelectionContainerDelegate`
  /// 仍持有指向它的 `currentSelectionEndIndex`；下一次长按走
  /// `handleSelectWord` → `_updateDragLocationsFromGeometries()`（该方法**无条件**
  /// 执行，同文件 `handleSelectAll` 却有 `currentSelectionStartIndex != -1` 守卫）
  /// → 读到 `SelectionGeometry.endSelectionPoint == null` → `!` 抛空断言。
  /// release 下 `assert(geometry.hasSelection)` 不执行，所以只在真机上炸。
  ///
  /// 为什么「清掉」是正解而不是掩盖：本面板的选区**本就是视口内有界的**——
  /// `ListView.builder` 不构造视口外行，`SelectionArea` 拿不到它们的 Selectable，
  /// 这正是「复制全部」存在的理由（见下方 `Positioned` 注释）。用户滚走之后那份
  /// 选区已经不可用，框架只是崩溃而非优雅降级。把它清掉让模型诚实：选区活在
  /// 你划它的那一屏里。
  ///
  /// 边缘自动滚动（拖拽选区拖到视口边缘）必须放行，否则一拖就自毁选区。
  ///
  /// 判据不能只看「指针是否按下」——本面板对**任何主键按下**都置
  /// [_LogSelectionScrollController.pointerSelectionActive]（它服务的是
  /// `logSelectionScrollDecision` 的拽回拦截，故意粗），拖列表滚动同样会置位。
  /// 真正能分开两者的是 [ScrollUpdateNotification.dragDetails]：
  ///
  /// | 场景 | dragDetails | 指针按下 | 处置 |
  /// |---|---|---|---|
  /// | 滚轮 / 键盘滚动 | null | 否 | 清 |
  /// | 用户拖列表滚动 | 非 null | 是 | 清 |
  /// | 拖后惯性滑动 | null | 否 | 清 |
  /// | **拖选区时的边缘自动滚动** | null（animateTo 驱动） | **是** | **放行** |
  ///
  /// 即只有「非拖拽产生的滚动 + 指针仍按着」这一格才是边缘自动滚动。
  void _dropStaleSelectionOnUserScroll(ScrollUpdateNotification notification) {
    if (!_hasSelection) return;
    final bool edgeAutoScrollDuringDragSelect =
        notification.dragDetails == null &&
        _scrollController.pointerSelectionActive;
    if (edgeAutoScrollDuringDragSelect) return;
    _hasSelection = false;
    _selectionAreaKey.currentState?.selectableRegion.clearSelection();
  }

  /// BUG-2715：行集合被**非滚动**原因换掉时丢弃选区（BUG-1582 的补全）。
  ///
  /// 与 BUG-1582 同一个框架不变式（`scrollable.dart` `_updateDragLocationsFromGeometries`
  /// 假定 `currentSelectionStart/EndIndex` 指向的 Selectable 仍持有选区），但 BUG-1582
  /// 只收口了「用户滚动回收端点行」这一个来源。选区端点行离开 `selectables` 的
  /// 来源其实有三个，另两个与滚动无关：
  ///
  /// 1. **日志内容变化**：错误/调试日志页监听日志服务，新条目一来就整段重拼
  ///    （新条目在最前，所有行下移）→ 行 Text 内容变化 → `RenderParagraph.text`
  ///    走 layout 分支，把旧 `_SelectableFragment` 从 registrar `remove()` 掉再注册新的。
  ///    `_removeSelectable` 只把下标减一，选区端点于是指向一个**没有选区**的片段。
  /// 2. **视口变高度**（转屏 / 分屏 / 键盘）：视口变矮后端点行落出 cacheExtent 被回收，
  ///    同样只做下标减一；外层 `StaticSelectionContainerDelegate` 也会因此读到空端点。
  ///
  /// 之后再长按到**命不中任何 Selectable 的位置**（每条错误日志都有的空行——空文本
  /// 的 `RenderParagraph` 不注册片段；行尾空白；列表内边距），
  /// `_handleSelectBoundary` 不改下标就返回，`handleSelectWord` 随即无条件读陈旧下标
  /// → `startSelectionPoint!` / `endSelectionPoint!` 空断言（release 下 assert 不执行，
  /// 直接 Null check operator）。
  ///
  /// 选区只对「划它时屏幕上那批行」有意义：行被换掉，旧选区指的已经不是同一段
  /// 文字；所以在行集合被换掉时清掉选区，让选区状态与渲染快照同步。纯尾部追加
  /// 不换掉任何既有行（见 [logUpdateReplacesRows]），选区与菜单照常保留
  /// （TODO-1380「日志流追加期间菜单保持打开」）。无条件清（不看 [_hasSelection]）：
  /// 桌面单击留下的折叠选区 plainText 为空，同样持有下标。
  void _dropSelectionForReplacedRows() {
    _hasSelection = false;
    _selectionAreaKey.currentState?.selectableRegion.clearSelection();
  }

  // BUG-2715：上一次看到的视口主轴尺寸，用来从 ScrollMetricsNotification 里
  // 只挑出「视口本身变了」这一种（懒加载列表滚动时 maxScrollExtent 估值也会变，
  // 那由 [_dropStaleSelectionOnUserScroll] 管）。
  double? _lastViewportDimension;

  void _dropSelectionOnViewportResize(ScrollMetricsNotification notification) {
    final double viewport = notification.metrics.viewportDimension;
    final double? previous = _lastViewportDimension;
    _lastViewportDimension = viewport;
    if (previous == null || (previous - viewport).abs() < 0.5) return;
    _dropSelectionForReplacedRows();
  }

  // 整段 log 按行预切一次（不在 build 里反复 split），仅 widget.log 变化时重切。
  // ListView.builder 按 [_lines] 索引懒构造每行，只渲染视口内行。
  late List<String> _lines = _splitLines(widget.log);

  static List<String> _splitLines(String log) => log.split('\n');

  // TODO-1380/BUG-694：右键/长按菜单的自持锚点——面板内最近一次 pointer down 的
  // 全局坐标。框架的 SelectableRegionState.contextMenuAnchors 只在首帧用「右键
  // 位置」当锚点（用一次即清空），之后每次 toolbar 重建（选区几何变化 →
  // SelectionOverlay.markNeedsBuild → overlay entry 重建）都退回 glyph 路径，对
  // startSelectionPoint/endSelectionPoint 做空断言；而本面板是懒加载 ListView +
  // 持续追加的日志流，端点所在行可被滚动回收 / 内容更新 detach（框架
  // getSelectionGeometry 明说 detached/off-screen 时端点可为 null）→ 菜单重建
  // 即崩（Null check operator，崩溃栈见 docs/bugs/BUG-694）。菜单只能由面板内
  // 的一次 pointer down（右键 / 长按）召出，外层 Listener 先于 SelectionArea
  // 看到它；自持该坐标让每次重建都锚在召出位置，幂等且完全不依赖选区几何。
  Offset? _lastPointerDownGlobalPosition;

  @override
  void didUpdateWidget(covariant FushiLogPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.log != widget.log) {
      final List<String> newLines = _splitLines(widget.log);
      // BUG-2715：既有行被换掉时先清选区再换行——此刻旧片段还在 registrar 里，
      // 清得干净。纯尾部追加不动既有行，保留选区。
      if (logUpdateReplacesRows(_lines, newLines)) {
        _dropSelectionForReplacedRows();
      }
      _lines = newLines;
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // 「复制全部」不走 SelectionArea：ListView.builder 不构造视口外行，
  // SelectionArea 拿不到视口外行的 Selectable，「全选→复制」只能拿到当前
  // 视口内的几十行（TODO-762 回归，复核 af417805 实测 5000 行只复制到 38 行）。
  // 错误/调试日志页「复制整段去排障」是核心用途，所以「复制全部」直走
  // [widget.log] 全量、绕开 SelectionArea 的视口限制，保证一定拿到整段日志。
  Future<void> _copyAllToClipboard() async {
    // BUG-925：Windows 平台通道偶发把剪贴板 setData 抛成 PlatformException（剪贴板被
    // 其它进程独占 / 通道竞态）。这是「复制全部」的兜底入口，绝不能让一次复制失败把
    // 异常逃逸到 framework 顶层（与崩溃签名混淆）。失败时降级 debugPrint，不打断 UI。
    try {
      await Clipboard.setData(ClipboardData(text: widget.log));
    } catch (e) {
      debugPrint('[FushiLogPanel] copy-all to clipboard failed: $e');
    }
  }

  // 上下文菜单：覆盖框架默认的「复制」（只拿视口选区）语义。保留默认
  // 项里「全选」之外的那些行为不变，但额外提供两个走全量 [widget.log] 的入口：
  // 「复制全部」（复制整段日志）与「分享」（分享整段日志）。拖拽部分视口
  // 选区的默认「复制」仍可用（对可见内容有效）；但「全选语义」必须给全量。
  Widget _buildContextMenu(
    BuildContext context,
    SelectableRegionState selectableRegionState,
  ) {
    final List<ContextMenuButtonItem> items = <ContextMenuButtonItem>[
      // 增加「复制全部」入口：复制 widget.log 全量，不受视口限制。
      ContextMenuButtonItem(
        label: t.log_copy_all,
        onPressed: () {
          selectableRegionState.hideToolbar();
          _copyAllToClipboard();
        },
      ),
      ...selectableRegionState.contextMenuButtonItems,
      // 分享也用全量（错误/调试日志「分享整段去排障」是核心用途）。
      ContextMenuButtonItem(
        label: t.share,
        onPressed: () {
          selectableRegionState.hideToolbar();
          if (widget.log.isNotEmpty) widget.shareAction(widget.log);
        },
      ),
    ];
    // BUG-1438（与 BUG-129/261/381/781 同族）：[_lastPointerDownGlobalPosition] 是
    // 窗口坐标；换算到菜单所在 Overlay 的本地坐标由 [FushiTextContextMenu] 统一做
    // （`textContextMenuAnchorsInOverlay`），这里只给窗口坐标，不再自己换算一遍。
    final Offset anchor = _lastPointerDownGlobalPosition ?? Offset.zero;
    return FushiTextContextMenu(
      fieldContext: selectableRegionState.context,
      // TODO-1380/BUG-694：锚点自持（[_lastPointerDownGlobalPosition]），不读
      // selectableRegionState.contextMenuAnchors——其 glyph 回退路径对选区端点
      // 空断言，toolbar 重建即崩。null 分支不可达（菜单必由面板内 pointer down
      // 召出），仅作类型收口。
      anchors: TextSelectionToolbarAnchors(primaryAnchor: anchor),
      buttonItems: items,
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle lineStyle = tokens.type.metadata.copyWith(
      color: tokens.surfaces.onSurface,
      fontFamily: 'monospace',
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacing.page),
        child: FushiCard(
          padding: EdgeInsets.zero,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return Stack(
                children: <Widget>[
                  Listener(
                    onPointerDown: (PointerDownEvent event) {
                      // TODO-1380：先记全局坐标当菜单锚点（右键/长按也走这里，
                      // 见 [_lastPointerDownGlobalPosition]），再做主键判定。
                      _lastPointerDownGlobalPosition = event.position;
                      if (event.buttons & kPrimaryButton == 0) return;
                      _scrollController.beginPointerSelection();
                    },
                    onPointerMove: (PointerMoveEvent event) {
                      // 主键松开（拖拽选区结束）→ 解除拦截，恢复程序化滚动。
                      // TODO-822 后拖拽期间不再追踪指针几何，move 只需观测主键状态。
                      if (event.buttons & kPrimaryButton == 0) {
                        _scrollController.endPointerSelection();
                      }
                    },
                    onPointerUp: (_) => _scrollController.endPointerSelection(),
                    onPointerCancel: (_) =>
                        _scrollController.endPointerSelection(),
                    child: FushiSelectionArea(
                      selectionAreaKey: _selectionAreaKey,
                      contextMenuBuilder: _buildContextMenu,
                      // BUG-1582：记住「当前有没有选区」，供
                      // [_dropStaleSelectionOnUserScroll] 短路。不进 setState——
                      // 它不参与渲染，且选区变化本就每帧可发生。
                      onSelectionChanged: (SelectedContent? content) {
                        _hasSelection =
                            content != null && content.plainText.isNotEmpty;
                      },
                      child: NotificationListener<ScrollMetricsNotification>(
                        // BUG-2715：视口变高度（转屏 / 分屏）回收端点行。
                        onNotification:
                            (ScrollMetricsNotification notification) {
                              _dropSelectionOnViewportResize(notification);
                              return false;
                            },
                        child: NotificationListener<ScrollUpdateNotification>(
                          // BUG-1582：挂在 SelectionArea 与 ListView 之间——滚动
                          // 通知自下而上冒泡，这里既拿得到，又不会拦住外层。
                          onNotification:
                              (ScrollUpdateNotification notification) {
                                _dropStaleSelectionOnUserScroll(notification);
                                return false;
                              },
                          child: ListView.builder(
                            controller: _scrollController,
                            padding: EdgeInsets.all(tokens.spacing.card),
                            itemCount: _lines.length,
                            itemBuilder: (BuildContext context, int index) {
                              // TODO-806/TODO-822：单行不换行（softWrap:false）。
                              // 换行会把一行日志拆成多视觉行 → SelectionArea 的单行
                              // 选区命中要对每段 wrap 后的子矩形逐一求交，命中成本随
                              // 行长放大（TODO-806 框选坐标错位、TODO-822 拖拽卡顿的
                              // 放大器）。日志是 monospace，超视口宽的长行在屏幕右侧
                              // 裁切（本列表只纵向滚动、无横向滚动层），看全整段走
                              // 下方常驻「复制全部」（拿 widget.log 未裁剪全量）。
                              //
                              // BUG-925：仅 softWrap:false 时，行 Text 的布局宽度 =
                              // 整行无界单行宽（ListView 只纵向滚动，水平方向没有约束
                              // 收口它）。SelectionArea 对这种无界宽度的 Selectable 做
                              // 命中测试 / getBoxesForSelection 时（单击 / 框选触发），
                              // 会对超出视口的极端横坐标求交，触发越界（与 BUG-413/423
                              // 同族坐标错位）→ 点一下调试日志文字就崩。把每行 Text 的
                              // 布局宽度钉死在视口可用宽度内（ConstrainedBox + ClipRect），
                              // Selectable 的矩形不再越界，同时保留逐行选择能力——超视口
                              // 的长行仍按原设计在右侧裁切（看全整段走「复制全部」）。
                              return ClipRect(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: constraints.maxWidth,
                                  ),
                                  child: Text(
                                    _lines[index],
                                    style: lineStyle,
                                    softWrap: false,
                                    overflow: TextOverflow.clip,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 始终可见的「复制全部」入口：复制 widget.log 全量、绕开
                  // SelectionArea 的视口限制，保证用户一定能拿到整段日志（不会
                  // 退化成只复制视口内的几十行）。
                  Positioned(
                    top: tokens.spacing.card,
                    right: tokens.spacing.card,
                    child: Tooltip(
                      message: t.log_copy_all,
                      // 设计系统分派：MD3 tonal 按压变形；Apple 浮在日志上的玻璃胶囊。
                      child: FushiFilledButton.tonalIcon(
                        onPressed: _copyAllToClipboard,
                        icon: const FushiIcon(FushiIcons.copyAll, size: 18),
                        label: Text(t.log_copy_all),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// BUG-2715：一次日志更新是否会换掉某个**已有文字**的行（`_lines[i]` 非空且
/// 更新后该下标的文字不同或不复存在）。
///
/// 行 i 的 Text 内容一变，`RenderParagraph` 就把旧的选区片段从 registrar 移除，
/// 选区端点可能随之陈旧（见 [_FushiLogPanelState._dropSelectionForReplacedRows]）。
/// 空行不注册片段、新增行只是 add，都不会让端点陈旧——所以纯尾部追加（含「末尾
/// 空行被填上文字」）返回 false；新条目插在最前（错误 / 调试日志页的真实顺序）、
/// 截断、清空都返回 true。
bool logUpdateReplacesRows(List<String> oldLines, List<String> newLines) {
  for (int i = 0; i < oldLines.length; i++) {
    if (oldLines[i].isEmpty) continue;
    if (i >= newLines.length || newLines[i] != oldLines[i]) return true;
  }
  return false;
}

/// BUG-119 拽回判据的纯函数核心：在拖拽选区期间，决定是否放行一次程序化滚动
/// （`jumpTo` / `animateTo`）。从 [_LogSelectionScrollController._allowProgrammaticScroll]
/// 抽出，便于在 widget 渲染之外单测——把不变式钉死，防止有人把拦截逻辑掏空后
/// 结构守卫仍全绿（复核 ③ 指出旧守卫名存实亡）。
///
/// 规则（TODO-934——按滚动 API 区分边缘自动滚动 vs 键盘拽回）：
/// * 选区拖拽未激活 → 一律放行（非选区期的滚动不受影响）。
/// * 位移可忽略（<=0.5px）→ 放行（无实质滚动）。
/// * 选区拖拽激活 + 有实质位移 + 动画滚动（`animateTo`，[animated]=true）→ 放行：
///   这是 `EdgeDraggingAutoScroller` 的边缘自动滚动（拖到边区继续滚动延伸选区），
///   每帧步长被 SDK 钳在 ≤20px，不是一次跳到底。
/// * 选区拖拽激活 + 有实质位移 + 瞬跳滚动（`jumpTo`，[animated]=false）→ 拦截：
///   纯 SelectionArea + Text 结构下，拖拽框选期间唯一会瞬跳的程序化滚动是
///   `_ScrollableSelectionContainerDelegate._jumpToEdge`（键盘 granular/directional
///   扩展选区把视口往 extent 拽回，BUG-119 同源），拖拽期间一律拦掉。
///
/// TODO-934（调试日志框选拖到边区不响应）的根因修复：
/// BUG-423 当时一刀切「拖拽期一律拦掉程序化滚动」止住了卡死，代价是边缘自动滚动
/// 也被拦——拖到边区不再滚动延伸选区。但 BUG-423 把「Selectable 集合单调膨胀」当
/// 根因其实不准确：`ListView.builder` 离屏行会被回收（其 `Selectable` 从
/// `SelectionContainer` `remove()` 掉），`selectables` 大小被钉在「视口 + cacheExtent」
/// 内有界，不随滚动距离膨胀。真正的卡死放大器是 `softWrap:true` 长行——其
/// `RenderParagraph.getBoxesForSelection` 成本随该行换行成的视觉行数 O(N) 放大，
/// 而边缘自动滚动每帧持续重算选区几何。BUG-423 的 `softWrap:false` + BUG-448 的
/// `ConstrainedBox`+`ClipRect`（把每行布局宽度钉死在视口内）已经把每帧几何成本压成
/// O(视口可见内容)、与滚动距离无关——卡死链路已从根上断掉。因此可以安全恢复边缘
/// 自动滚动：放行 `animateTo`（有界一小步），仅保留拦掉 `jumpTo`（键盘拽回，纵深防御）。
///
/// 手动滚动（applyUserOffset / pointerScroll）不经本判据，不受影响。
bool logSelectionScrollDecision({
  required bool pointerSelectionActive,
  required double delta,
  required bool animated,
}) {
  if (!pointerSelectionActive) return true;
  if (delta.abs() <= 0.5) return true;
  // 动画滚动 = 边缘自动滚动（有界一小步），放行以延伸选区；
  // 瞬跳滚动 = 键盘拽回（_jumpToEdge），拖拽期一律拦。
  return animated;
}

class _LogSelectionScrollController extends ScrollController {
  _LogSelectionScrollController()
    : super(debugLabel: 'fushi-log-selection-scroll');

  // 拖拽选区是否激活。这是 [logSelectionScrollDecision] 唯一需要的状态——
  // TODO-822 简化判据后不再追踪指针几何 / 手动滚动标志（边缘自动滚动整条拿掉，
  // 不存在按指针位置/方向区分的特殊情况）。
  bool _pointerSelectionActive = false;

  void beginPointerSelection() {
    _pointerSelectionActive = true;
  }

  void endPointerSelection() {
    _pointerSelectionActive = false;
  }

  /// 拖拽选区是否正在进行。面板据此区分「用户主动滚动」与「拖拽选区期间的边缘
  /// 自动滚动」——只有前者才丢弃失效选区（BUG-1582）。
  bool get pointerSelectionActive => _pointerSelectionActive;

  // [animated]=true 表示来自 animateTo（边缘自动滚动），false 表示来自 jumpTo
  // （键盘拽回）。判据据此放行边缘自动滚动、仅拦掉拽回（TODO-934）。
  bool _allowProgrammaticScroll(double targetOffset, {required bool animated}) {
    // 仅当当前确实附着了唯一 ScrollPosition 时才有「当前像素」可比对；否则
    // 无可拦截的拽回，直接放行（纯判据下沉到 [logSelectionScrollDecision]）。
    if (!hasClients || positions.length != 1) return true;
    return logSelectionScrollDecision(
      pointerSelectionActive: _pointerSelectionActive,
      delta: targetOffset - position.pixels,
      animated: animated,
    );
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _LogSelectionScrollPosition(
      physics: physics,
      context: context,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
      controller: this,
    );
  }

  @override
  Future<void> animateTo(
    double offset, {
    required Duration duration,
    required Curve curve,
  }) {
    if (!_allowProgrammaticScroll(offset, animated: true)) {
      return Future<void>.value();
    }
    return super.animateTo(offset, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    if (!_allowProgrammaticScroll(value, animated: false)) return;
    super.jumpTo(value);
  }
}

class _LogSelectionScrollPosition extends ScrollPositionWithSingleContext {
  _LogSelectionScrollPosition({
    required super.physics,
    required super.context,
    required super.oldPosition,
    required super.debugLabel,
    required this.controller,
  });

  final _LogSelectionScrollController controller;

  // 手动滚动（applyUserOffset / pointerScroll）不 override：它们是用户拖滚动条 /
  // 滚轮的入口，本就该照常生效，不经拦截判据。程序化滚动按 API 区分（TODO-934）：
  // animateTo = 边缘自动滚动（EdgeDraggingAutoScroller，放行以拖到边区延伸选区）、
  // jumpTo = 键盘 granular/directional 扩展的 _jumpToEdge 拽回（拖拽期拦掉）。
  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if (!controller._allowProgrammaticScroll(to, animated: true)) {
      return Future<void>.value();
    }
    return super.animateTo(to, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    if (!controller._allowProgrammaticScroll(value, animated: false)) return;
    super.jumpTo(value);
  }
}

class FushiEditorPanel extends StatelessWidget {
  const FushiEditorPanel({required this.controller, super.key, this.focusNode});

  final TextEditingController controller;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.all(tokens.spacing.page),
      child: FushiCard(
        padding: EdgeInsets.zero,
        child: Stack(
          children: <Widget>[
            TextField(
              controller: controller,
              focusNode: focusNode,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: tokens.type.listSubtitle.copyWith(
                color: tokens.surfaces.onSurface,
                fontFamily: 'monospace',
              ),
              decoration: InputDecoration(
                // 嵌在卡片里的无框输入：不吃全局输入框主题的填充底。
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.all(tokens.spacing.card),
              ),
              selectionControls: fushiTextSelectionHandleControls(context),
              contextMenuBuilder: fushiEditableTextContextMenuBuilder,
              magnifierConfiguration: fushiTextMagnifierConfiguration(context),
            ),
            Positioned(
              top: tokens.spacing.gap,
              right: tokens.spacing.gap,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const FushiHideKeyboardButton(),
                  ?fushiTextFieldInputSuffix(
                    context: context,
                    controller: controller,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
