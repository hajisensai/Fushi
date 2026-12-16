import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 拖拽重排中「被抬起的那一项」的统一浮层（[FushiReorderableColumn] /
/// `FushiReorderableGrid` 的自绘浮层；页面里自写的拖拽代理也应套它）。
///
/// - MD3 Expressive：拖拽态 = 浮起面（tokens.surfaces.search）叠 dragged 状态层
///   + elevation 8 投影、无 surface tint，圆角默认 16（M3E 列表行的「按下 / 拖拽」
///   形变档 [FushiM3eShape.listActive]）；抬起瞬间用 expressive spatial 弹簧放大到
///   1.03（带过冲），像被手指捏起来。
/// - Apple（iOS 26 / macOS 26）：抬起的行是实色二级分组底（不是玻璃）+ 一圈
///   柔和的大半径阴影 + 轻微放大 1.02（UITableView 拖拽 lift 的观感），圆角默认 10。
/// - 墨水屏：无阴影（灰阶抖动），改一圈实描边标出抬起项。
///
/// 结构恒定：Transform → Material → child 三层在两套设计系统下都在，只换参数。
class FushiReorderDragProxy extends StatelessWidget {
  const FushiReorderDragProxy({
    required this.child,
    super.key,
    this.borderRadius,
    this.transparent = false,
  });

  final Widget child;

  /// 浮层圆角；null 走设计系统默认（MD3 16 / Apple 10）。
  final BorderRadius? borderRadius;

  /// 行内容自带背景（封面网格单元等）时传 true：浮层只画阴影不涂底色。
  final bool transparent;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    // 列表行的拖拽浮层属于内容层（[usesAppleContentLayer]）：Fushi 设计也是 Apple 浮层。
    final bool apple = usesAppleContentLayer(context);
    final BorderRadius radius =
        borderRadius ??
        BorderRadius.all(
          Radius.circular(apple ? 10 : FushiM3eShape.listActive),
        );
    final Color fill;
    final double elevation;
    final Color shadowColor;
    if (apple) {
      final FushiAppleColors palette = appleColorsOf(context);
      fill = palette.secondaryGroupedBackground;
      elevation = eink ? 0 : 16;
      shadowColor = Colors.black.withValues(
        alpha: cs.brightness == Brightness.dark ? 0.6 : 0.22,
      );
    } else {
      // surfaceContainerHigh（搜索 / 浮起面那一阶）叠 M3 dragged 状态层
      // （onSurface 16%），比页面与卡片都高一层。
      fill = eink
          ? FushiDesignTokens.of(context).surfaces.search
          : Color.alphaBlend(
              cs.onSurface.withValues(alpha: 0.16 * 0.5),
              FushiDesignTokens.of(context).surfaces.search,
            );
      elevation = eink ? 0 : 8;
      shadowColor = cs.shadow;
    }
    final bool animate = fushiMotionEnabled(context);
    final double liftScale = !animate ? 1.0 : (apple ? 1.02 : 1.03);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: animate ? 1.0 : liftScale, end: liftScale),
      duration: fushiMotionDuration(context, Durations.medium3),
      // MD3：expressive fast spatial（带过冲）；Apple：平滑无过冲。
      curve: apple
          ? context.fushiMotion.effectsDefault.curve
          : context.fushiMotion.spatialFast.curve,
      builder: (BuildContext context, double scale, Widget? child) =>
          Transform.scale(scale: scale, child: child),
      child: Material(
        type: MaterialType.canvas,
        color: transparent ? Colors.transparent : fill,
        elevation: elevation,
        shadowColor: shadowColor,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        // 浮层复制已可见的行，不重播子行的进场；proxy 自身的 lift 仍保留。
        child: FushiEntranceScope(enabled: false, child: child),
      ),
    );
  }
}

/// 行内容构造器：返回**不含任何拖拽监听**的纯行内容（开关/按钮照常可点）。
typedef FushiReorderItemBuilder =
    Widget Function(BuildContext context, int index);

/// 为某个 index 返回稳定 Key（行身份，用于测高与浮层复制）。
typedef FushiReorderKeyBuilder = Key Function(int index);

/// 「item[from] 移到最终下标 to」——调用方实现为 `removeAt(from); insert(to, item)`。
typedef FushiReorderCallback = void Function(int from, int to);

/// 自实现的竖向「拖拽重排」列表，专为运行在祖先 [Transform.scale]
/// （`FushiAppUiScale` 的浏览器式整体缩放）之下而设计。
///
/// **起拖时机按输入设备区分**（修「Win 端鼠标必须长按等待才能拖动排序」）：
/// - 鼠标 / 触控板 / 触控笔等精确指针 → [ImmediateMultiDragGestureRecognizer]，
///   按下左键移动即拖（桌面用户「按住左键就能拖」的预期）。
/// - 触摸屏 → [DelayedMultiDragGestureRecognizer]（默认 `kLongPressTimeout` ~500ms），
///   保留长按起拖，快速滑动仍交给外层列表滚动。
/// 旧实现用 `GestureDetector.onLongPress*`，对所有平台一律强制长按，桌面鼠标也得等。
///
/// **为什么不用 `ReorderableListView`**：Flutter SDK 的拖拽代理
/// （`reorderable_list.dart` 的 `_DragItemProxy`）用「全局坐标 − overlay 原点」的
/// 纯平移把代理放进 Overlay 本地坐标系、不认祖先缩放变换；当整棵树被 `Transform.scale`
/// 缩放时，代理实际落点按 `(1−s)×(指针到 overlay 原点距离)` 漂移、缩小时一拖即飞出屏幕。
/// 这是 SDK 对 Transform 内 Reorderable/Draggable 的已知坐标缺陷，app 内改不了那段数学。
///
/// **本组件如何同时做到「视觉随缩放一致」+「拖拽零偏移」**：
/// - 不借助任何 Overlay。拖拽中的浮层复制就渲染在本列表自身的 [Stack] 里
///   （`Positioned`，列表本地坐标），随整棵子树被祖先 `Transform.scale` 统一缩放
///   → 视觉与其余缩放界面完全一致。
/// - 所有指针坐标都用本列表 `RenderBox.globalToLocal(globalPosition)` 转成**本地坐标**
///   再定位浮层。`globalToLocal` 自动消掉祖先的任意缩放/平移，故浮层在任意缩放系数下
///   都精确跟手、零偏移（无 SDK 的全局↔本地空间错配）。
///
/// 上下箭头按钮等其它重排路径不受影响（它们直接改父列表 + setState）。
///
/// 横向排布用姊妹件 [FushiReorderableRow]（同一套实现，只换主轴）。
class FushiReorderableColumn extends StatefulWidget {
  const FushiReorderableColumn({
    required this.itemCount,
    required this.itemBuilder,
    required this.keyForIndex,
    required this.onReorder,
    this.spacing = 0,
    this.feedbackBorderRadius,
    this.useDragHandles = false,
    this.touchDragEnabled = true,
    super.key,
  }) : axis = Axis.vertical;

  const FushiReorderableColumn._withAxis({
    required this.axis,
    required this.itemCount,
    required this.itemBuilder,
    required this.keyForIndex,
    required this.onReorder,
    required this.spacing,
    required this.feedbackBorderRadius,
    required this.useDragHandles,
    required this.touchDragEnabled,
  });

  /// 主轴：本类公开构造恒为竖向，[FushiReorderableRow] 走横向。
  final Axis axis;

  /// 触摸屏是否参与重排（长按起拖）。false 时触屏手势全部留给外层：
  /// 滑动交给滚动、长按交给行自己的菜单（如浏览器标签条：触屏横滑平移、长按出菜单）。
  final bool touchDragEnabled;

  final int itemCount;
  final FushiReorderItemBuilder itemBuilder;
  final FushiReorderKeyBuilder keyForIndex;

  /// 「item[from] 移到最终下标 to」。起拖时机按输入设备区分（见类注释）：
  /// 鼠标等精确指针按下即拖，触摸屏长按（`kLongPressTimeout`）再拖。
  final FushiReorderCallback onReorder;

  /// 仅 [FushiReorderableDragHandle] 区域起拖；行体保留长按菜单 / 横滑删除。
  /// 默认 false 延续既有整行拖动行为。
  final bool useDragHandles;

  /// 相邻行（横向时为相邻列）之间的间距，由**列表**插入（而非塞进每个 item 自带 padding）。
  /// 这样拖拽中的浮层复制只包住行内容本身、不会把行间空隙也涂成背景色
  /// （item 自带 bottom padding 时，浮层的 [Material] 会把空隙连同行一起涂色，
  /// 表现为「被拖行下方多出一条背景」）。默认 0：行紧贴，行为与历史一致。
  final double spacing;

  /// 拖拽浮层复制的圆角（裁切到此半径）。给本身是圆角卡片的行（如词典行的
  /// `FushiCard`）传卡片半径，使浮层 [Material] 的矩形背景不在圆角处露出底色；
  /// null 时浮层为直角（与历史一致，适合无自带背景的设置行）。
  final BorderRadius? feedbackBorderRadius;

  @override
  State<FushiReorderableColumn> createState() => _FushiReorderableColumnState();
}

class _FushiReorderableColumnState extends State<FushiReorderableColumn> {
  /// 显示顺序：display 位置 → 原始 index（拖拽中实时变化；提交后重置为恒等）。
  late List<int> _display;

  /// 每行的测量 GlobalKey，按行身份 [FushiReorderableColumn.keyForIndex] 索引
  /// （不按下标）：父列表在中间插入 / 删除行后，各行仍挂回自己的 GlobalKey，
  /// 不会把旧行的子树 state（进场动画等）挪给占了它下标的新行。
  final Map<Key, GlobalKey> _rowKeys = <Key, GlobalKey>{};

  /// 本列表根 [Stack] 的 key，用于 `globalToLocal` 把指针转成本地坐标。
  final GlobalKey _rootKey = GlobalKey();

  int? _dragOriginal; // 正在拖拽的原始 index（null = 未拖拽）
  int _dragStartDi = 0; // 起拖时被拖行的 display 下标（提交 from，不依赖「起始必恒等」）
  double _feedbackStart = 0; // 浮层复制在主轴上的本地起点（列表本地坐标）
  double _grabOffset = 0; // 抓取点相对被拖行主轴起点的本地偏移
  final Map<int, double> _extents = <int, double>{}; // 原始 index → 主轴尺寸

  bool get _vertical => widget.axis == Axis.vertical;

  // ── 拖拽近视口边缘自动滚动（本列表常挂在 SingleChildScrollView 内，行数超一屏时
  //    需能把浮层拖到视口外的槽位；横向标签条同理沿横轴滚）此前缺这段，长列表里第 1 项**拖不到**第 30 项，
  //    只能拖到当前可见范围的边界）。起拖时抓最近的祖先 [ScrollableState]，指针进入
  //    视口上/下边缘带就按帧步进 [ScrollPosition.jumpTo]，滚动后用最近一次指针全局
  //    坐标重跑 [_updateDrag]（`globalToLocal` 已消滚动位移，浮层/目标槽随内容自洽）。
  //    无祖先 Scrollable（如离屏测试）时 [_scrollable] 为 null，整段降级为不滚动。
  //    与 2D 姊妹件 [FushiReorderableGrid] 同款实现。──
  ScrollableState? _scrollable;
  Offset _lastPointerGlobal = Offset.zero;
  double _autoScrollStepSigned = 0; // 当前每帧步进（含方向）；0 = 不滚
  bool _autoScrollScheduled = false;

  /// 触发自动滚动的视口主轴两端边缘带宽（指针进入即滚）。
  static const double _autoScrollEdge = 64.0;

  /// 自动滚动每帧步进（像素）。
  static const double _autoScrollStep = 16.0;

  @override
  void initState() {
    super.initState();
    _resetDisplay();
  }

  @override
  void didUpdateWidget(covariant FushiReorderableColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemCount != widget.itemCount ||
        oldWidget.axis != widget.axis) {
      _resetDisplay();
      _stopAutoScroll();
      _dragOriginal = null;
    }
  }

  void _resetDisplay() {
    _display = List<int>.generate(widget.itemCount, (int i) => i);
    // 修剪已不在列表里的行 key / 尺寸，避免无界增长。
    final Set<Key> live = <Key>{
      for (int i = 0; i < widget.itemCount; i++) widget.keyForIndex(i),
    };
    _rowKeys.removeWhere((Key k, _) => !live.contains(k));
    _extents.removeWhere((int i, _) => i >= widget.itemCount);
  }

  GlobalKey _rowKeyOf(int original) =>
      _rowKeys.putIfAbsent(widget.keyForIndex(original), GlobalKey.new);

  /// 指针在本列表主轴上的本地坐标（`globalToLocal` 消掉祖先缩放 / 平移）。
  double _localMain(Offset globalPosition) {
    final RenderObject? ro = _rootKey.currentContext?.findRenderObject();
    final Offset local = ro is RenderBox && ro.hasSize
        ? ro.globalToLocal(globalPosition)
        : globalPosition;
    return _vertical ? local.dy : local.dx;
  }

  /// 读取当前各行主轴尺寸（起拖时行已布局，可同步读 GlobalKey 的 size）。
  void _measureExtents() {
    for (int i = 0; i < widget.itemCount; i++) {
      final RenderObject? ro = _rowKeyOf(i).currentContext?.findRenderObject();
      if (ro is RenderBox && ro.hasSize) {
        _extents[i] = _vertical ? ro.size.height : ro.size.width;
      }
    }
  }

  double _extentOf(int original) => _extents[original] ?? 0;

  /// display 位置 di 的槽起点（按当前 _display 累加主轴尺寸 + 间距）。
  /// di 之前有 di 个间距（每相邻两行一个），故加 `spacing * di`。
  double _slotStart(int di) {
    double start = 0;
    for (int k = 0; k < di; k++) {
      start += _extentOf(_display[k]);
    }
    return start + widget.spacing * di;
  }

  double get _totalExtent {
    if (_display.isEmpty) return 0;
    double total = 0;
    for (final int oi in _display) {
      total += _extentOf(oi);
    }
    return total + widget.spacing * (_display.length - 1);
  }

  void _startDrag(int original, Offset globalPosition) {
    _measureExtents();
    final int di = _display.indexOf(original);
    final double start = _slotStart(di);
    final double localMain = _localMain(globalPosition);
    _scrollable = context.findAncestorStateOfType<ScrollableState>();
    _lastPointerGlobal = globalPosition;
    setState(() {
      _dragOriginal = original;
      _dragStartDi = di;
      _grabOffset = (localMain - start).clamp(0.0, _extentOf(original));
      _feedbackStart = start;
    });
  }

  void _updateDrag(Offset globalPosition) {
    final int? dragged = _dragOriginal;
    if (dragged == null) return;
    _lastPointerGlobal = globalPosition;
    _maybeAutoScroll(globalPosition);
    final double draggedExtent = _extentOf(dragged);
    final double maxStart = (_totalExtent - draggedExtent).clamp(
      0.0,
      double.infinity,
    );
    final double newStart = (_localMain(globalPosition) - _grabOffset).clamp(
      0.0,
      maxStart,
    );

    // 浮层中心落在哪个槽 → 目标 display 下标（以下以竖向表述，横向同理）。
    // 用 `<=`（含边界）而非 `<`：拖到最顶端时 newStart 被 clamp 到 0，等高行的浮层中心恰好停在第一行中点
    // （centerY == h/2 == 第一槽中点）。若用严格 `<`，该相等边界判否 → target
    // 永远到不了 0、被拖行卡在索引 1（非第一项无法拖到第一、且浮层在上而空位在下）。
    // 含边界后相等即归入当前槽，第一项可达；末项边界对称由默认 length-1 兜底，不受影响。
    final double center = newStart + draggedExtent / 2;
    int target = _display.length - 1;
    double acc = 0;
    for (int di = 0; di < _display.length; di++) {
      final double extent = _extentOf(_display[di]);
      if (center <= acc + extent / 2) {
        target = di;
        break;
      }
      acc += extent + widget.spacing; // 跨到下一槽起点时要算上行间距
    }

    final int currentDi = _display.indexOf(dragged);
    setState(() {
      _feedbackStart = newStart;
      if (target != currentDi) {
        _display.removeAt(currentDi);
        _display.insert(target, dragged);
      }
    });
  }

  void _endDrag() {
    final int? dragged = _dragOriginal;
    if (dragged == null) return;
    _stopAutoScroll();
    final int from = _dragStartDi; // 起拖时的 display 下标（= 父列表中的起始位置）
    final int to = _display.indexOf(dragged);
    setState(() {
      _dragOriginal = null;
      _display = List<int>.generate(widget.itemCount, (int i) => i);
    });
    if (to != from) widget.onReorder(from, to);
  }

  /// 指针近视口边缘则设定本帧步进并驱动帧循环；离开边缘带 / 到滚动界则停。
  void _maybeAutoScroll(Offset globalPosition) {
    final ScrollableState? sc = _scrollable;
    if (sc == null || !sc.mounted) {
      _autoScrollStepSigned = 0;
      return;
    }
    final RenderObject? ro = sc.context.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) {
      _autoScrollStepSigned = 0;
      return;
    }
    // 仅与本列表同主轴的 Scrollable 参与（异轴祖先误滚防御）。
    if (sc.position.axis != widget.axis) {
      _autoScrollStepSigned = 0;
      return;
    }
    final ScrollPosition pos = sc.position;
    // 完整变换取**屏幕**矩形：本组件运行在 FushiAppUiScale 的祖先缩放之下
    //（BUG-778），`localToGlobal(zero) & size` 把缩放后的原点和未缩放的布局
    // 尺寸混拼——scale<1 时底边高估、边缘带够不到（自动滚动失效），scale>1
    // 时边缘带侵入视口中部（误触发）。transformRect 连尺寸一起过变换。
    final Rect viewport = MatrixUtils.transformRect(
      ro.getTransformTo(null),
      Offset.zero & ro.size,
    );
    final double pointer = _vertical ? globalPosition.dy : globalPosition.dx;
    final double lead = _vertical ? viewport.top : viewport.left;
    final double trail = _vertical ? viewport.bottom : viewport.right;
    double step = 0;
    if (pointer < lead + _autoScrollEdge && pos.pixels > pos.minScrollExtent) {
      step = -_autoScrollStep;
    } else if (pointer > trail - _autoScrollEdge &&
        pos.pixels < pos.maxScrollExtent) {
      step = _autoScrollStep;
    }
    _autoScrollStepSigned = step;
    if (step != 0 && !_autoScrollScheduled) {
      _autoScrollScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback(_autoScrollTick);
    }
  }

  /// 帧回调：滚动一步 → 用最近一次指针坐标重跑拖拽（浮层/目标槽随内容自洽）→
  /// 重新评估边缘带决定是否续帧。拖拽已结束 / 已 unmount / 已到滚动界即停。
  void _autoScrollTick(Duration _) {
    _autoScrollScheduled = false;
    if (!mounted || _dragOriginal == null || _autoScrollStepSigned == 0) return;
    final ScrollableState? sc = _scrollable;
    if (sc == null || !sc.mounted) return;
    final ScrollPosition pos = sc.position;
    final double next = (pos.pixels + _autoScrollStepSigned).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if (next != pos.pixels) pos.jumpTo(next);
    _updateDrag(_lastPointerGlobal);
  }

  void _stopAutoScroll() {
    _autoScrollStepSigned = 0;
    _scrollable = null;
  }

  @override
  Widget build(BuildContext context) {
    final int? dragged = _dragOriginal;
    final Widget gap = _vertical
        ? SizedBox(height: widget.spacing)
        : SizedBox(width: widget.spacing);
    return Stack(
      key: _rootKey,
      children: <Widget>[
        Flex(
          direction: widget.axis,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int di = 0; di < _display.length; di++) ...<Widget>[
              if (di > 0) gap,
              _buildSlot(_display[di]),
            ],
          ],
        ),
        if (dragged != null)
          Positioned(
            // 竖向：主轴定 top、横向撑满；横向：主轴定 left + 宽度、纵向撑满。
            top: _vertical ? _feedbackStart : 0,
            bottom: _vertical ? null : 0,
            left: _vertical ? 0 : _feedbackStart,
            right: _vertical ? 0 : null,
            width: _vertical ? null : _extentOf(dragged),
            child: IgnorePointer(
              // 浮层只包行内容（不含行间距，间距由上面的 Column 统一插入）；
              // 抬起观感统一走 [FushiReorderDragProxy]（两套设计系统各自的拖拽浮起）。
              child: FushiReorderDragProxy(
                borderRadius: widget.feedbackBorderRadius,
                child: widget.itemBuilder(context, dragged),
              ),
            ),
          ),
      ],
    );
  }

  /// 拖拽被取消（手势竞技场把指针夺走 / 路由销毁 / dispose）：放弃本次重排、
  /// 复位到原序，**不提交 onReorder**（中间态不是用户意图的最终顺序）。与 `_endDrag`
  /// 区分，避免取消时误提交一次重排；并守 mounted 防 dispose 期 setState。
  void _cancelDrag() {
    if (_dragOriginal == null) return;
    _stopAutoScroll();
    if (!mounted) {
      _dragOriginal = null;
      return;
    }
    setState(() {
      _dragOriginal = null;
      _display = List<int>.generate(widget.itemCount, (int i) => i);
    });
  }

  /// 鼠标/触控板/触控笔等**精确指针**：按下移动即拖（桌面「按住左键就能拖」）。
  /// `unknown`（部分桌面/合成指针）归此组与桌面默认即拖一致；即时识别器仍需越过
  /// slop 才接管，不会「碰一下就拖飞」。`trackpad` 走的是**单指拖动**指针序列
  /// （= 模拟左键拖），两指滚动走 `PointerScrollEvent` 不进 MultiDrag 竞技场，不冲突。
  static const Set<PointerDeviceKind> _immediateDragDevices =
      <PointerDeviceKind>{
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.unknown,
      };

  /// 触摸屏：长按起拖（避免与列表滚动争用，快速滑动仍交给滚动）。
  static const Set<PointerDeviceKind> _delayedDragDevices = <PointerDeviceKind>{
    PointerDeviceKind.touch,
  };

  /// 两套 MultiDrag 识别器共用的起拖入口：识别器一旦在手势竞技场胜出就回调，
  /// 返回 [_ReorderDrag] 把后续 update/end/cancel 桥接到全局坐标拖拽逻辑。
  Drag _onMultiDragStart(int original, Offset globalPosition) {
    _startDrag(original, globalPosition);
    return _ReorderDrag(
      onUpdate: _updateDrag,
      onEnd: _endDrag,
      onCancel: _cancelDrag,
    );
  }

  Widget _buildSlot(int original) {
    final Widget content = KeyedSubtree(
      key: _rowKeyOf(original),
      child: widget.itemBuilder(context, original),
    );
    // 被拖行在原位保留高度但透明（充当随实时重排移动的「空位」），可见的是浮层复制。
    final Widget slot = _dragOriginal == original
        ? Opacity(opacity: 0.0, child: content)
        : content;
    if (widget.useDragHandles) {
      return _FushiReorderHandleScope(
        key: widget.keyForIndex(original),
        wrap: (Widget child) => _buildDragDetector(original, child),
        child: slot,
      );
    }
    return _buildDragDetector(
      original,
      slot,
      key: widget.keyForIndex(original),
    );
  }

  Widget _buildDragDetector(int original, Widget child, {Key? key}) {
    // 稳定行 key 由整行识别器或 handle scope 持有；重排时识别器不中断。
    return RawGestureDetector(
      key: key,
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        // 鼠标等精确指针：按下即拖（修 Win 端必须长按等待才能排序）。
        ImmediateMultiDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
              ImmediateMultiDragGestureRecognizer
            >(
              () => ImmediateMultiDragGestureRecognizer(
                supportedDevices: _immediateDragDevices,
              ),
              (ImmediateMultiDragGestureRecognizer instance) {
                instance.onStart = (Offset position) =>
                    _onMultiDragStart(original, position);
              },
            ),
        // 触摸屏：长按再拖（touchDragEnabled=false 时不装，触屏手势全留给外层）。
        if (widget.touchDragEnabled)
          DelayedMultiDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                DelayedMultiDragGestureRecognizer
              >(
                () => DelayedMultiDragGestureRecognizer(
                  supportedDevices: _delayedDragDevices,
                ),
                (DelayedMultiDragGestureRecognizer instance) {
                  instance.onStart = (Offset position) =>
                      _onMultiDragStart(original, position);
                },
              ),
      },
      child: child,
    );
  }
}

/// [FushiReorderableColumn] 的横向姊妹件：同一套「浮层渲染在列表自身 Stack、
/// 指针经 `globalToLocal` 消掉祖先缩放」的实现，只把主轴换成横轴（BUG-778 同根因：
/// SDK 横向 `ReorderableListView` 的 Overlay 代理在界面缩放非 100% 时同样漂移）。
///
/// 放进横向 `SingleChildScrollView` 即可横滚；拖到视口左右边缘带时自动沿横轴滚动。
/// 鼠标 / 触控板 / 笔越过拖动阈值才拾起（单击、中键、右键照常）；触屏是否长按起拖
/// 由 [touchDragEnabled] 决定。
class FushiReorderableRow extends StatelessWidget {
  const FushiReorderableRow({
    required this.itemCount,
    required this.itemBuilder,
    required this.keyForIndex,
    required this.onReorder,
    this.spacing = 0,
    this.feedbackBorderRadius,
    this.touchDragEnabled = true,
    super.key,
  });

  final int itemCount;
  final FushiReorderItemBuilder itemBuilder;
  final FushiReorderKeyBuilder keyForIndex;

  /// 「item[from] 移到最终下标 to」。
  final FushiReorderCallback onReorder;

  /// 相邻项之间的横向间距。
  final double spacing;

  /// 拖拽浮层复制的圆角。
  final BorderRadius? feedbackBorderRadius;

  /// 触摸屏是否长按起拖；false 时触屏横滑全给外层滚动、长按全给项自己的菜单。
  final bool touchDragEnabled;

  @override
  Widget build(BuildContext context) => FushiReorderableColumn._withAxis(
    axis: Axis.horizontal,
    itemCount: itemCount,
    itemBuilder: itemBuilder,
    keyForIndex: keyForIndex,
    onReorder: onReorder,
    spacing: spacing,
    feedbackBorderRadius: feedbackBorderRadius,
    useDragHandles: false,
    touchDragEnabled: touchDragEnabled,
  );
}

/// [FushiReorderableColumn.useDragHandles] 的起拖区域。使用原列表的本地坐标
/// 拖拽实现，避免 SDK 重排 Overlay 在 UI 缩放下发生坐标漂移。
class FushiReorderableDragHandle extends StatelessWidget {
  const FushiReorderableDragHandle({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final _FushiReorderHandleScope? scope = context
        .dependOnInheritedWidgetOfExactType<_FushiReorderHandleScope>();
    // 拖动浮层是 IgnorePointer 包住的行副本，位于 scope 外，无需再安装手势。
    return scope?.wrap(child) ?? child;
  }
}

class _FushiReorderHandleScope extends InheritedWidget {
  const _FushiReorderHandleScope({
    required this.wrap,
    required super.child,
    super.key,
  });

  final Widget Function(Widget child) wrap;

  @override
  bool updateShouldNotify(_FushiReorderHandleScope oldWidget) =>
      wrap != oldWidget.wrap;
}

/// 把 [MultiDragGestureRecognizer] 的拖拽回调桥接到 [_FushiReorderableColumnState]
/// 的全局坐标拖拽逻辑（`_startDrag`/`_updateDrag`/`_endDrag` 都吃全局坐标，
/// 内部再用 `globalToLocal` 消祖先缩放）。
class _ReorderDrag extends Drag {
  _ReorderDrag({
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
  });

  final void Function(Offset globalPosition) onUpdate;
  final VoidCallback onEnd;
  final VoidCallback onCancel;

  @override
  void update(DragUpdateDetails details) => onUpdate(details.globalPosition);

  @override
  void end(DragEndDetails details) => onEnd();

  // 取消 ≠ 结束：放弃本次拖拽、回到原序，不提交 onReorder。
  @override
  void cancel() => onCancel();
}
