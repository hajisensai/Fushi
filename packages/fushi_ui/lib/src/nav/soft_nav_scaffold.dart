import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/controls/soft_button.dart';
import 'package:fushi_ui/src/controls/soft_segmented.dart' show SoftSelection;
import 'package:fushi_ui/src/controls/soft_tooltip.dart';
import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/foundation/fushi_width_class.dart';
import 'package:fushi_ui/src/motion/fushi_spring.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';
import 'package:fushi_ui/src/soft/soft_control.dart';
import 'package:fushi_ui/src/soft/soft_surface.dart';

@immutable
class FushiNavItem {
  const FushiNavItem({
    required this.icon,
    required this.label,
    required this.lobes,
    this.selectedIcon,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;

  /// 选中团的瓣数。每个模块一个，靠形状就能认出来。
  final int lobes;
}

/// 主导航骨架：一整个身体。窗口窄时趴在底部，变宽就沿着墙角爬到左边，
/// 再宽一点把文字伸出来。按住可以在各项之间滑，松手就到。
class FushiSoftNavScaffold extends StatefulWidget {
  const FushiSoftNavScaffold({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    required this.builder,
  }) : assert(items.length > 1),
       // 还要留一块给选中处顶出来的轮廓。
       assert(items.length < SoftBody.maxBlobs);

  final List<FushiNavItem> items;
  final int selected;
  final ValueChanged<int> onSelected;

  /// 页面内容。它铺满整个窗口、从导航底下穿过，要避开导航的部分自己让出 insets。
  final Widget Function(BuildContext context, EdgeInsets insets) builder;

  @override
  State<FushiSoftNavScaffold> createState() => _FushiSoftNavScaffoldState();
}

class _FushiSoftNavScaffoldState extends State<FushiSoftNavScaffold>
    with
        SingleTickerProviderStateMixin,
        SoftControlState<FushiSoftNavScaffold> {
  late final SoftSelection _selection = SoftSelection(driver, widget.selected);
  late final SpringValue _lobes = driver.create(1.7, FushiSprings.release);

  /// 每一项各自爬：0 在底部，1 在侧边。打头的先走，后面的跟上。
  List<SpringValue> _climb = <SpringValue>[];
  late final SpringValue _labels = driver.create(
    0,
    FushiSprings.morph,
    tolerance: 0.002,
  );
  FushiWidthClass? _class;
  int? _sliding;
  int _focused = -1;

  @override
  void didUpdateWidget(FushiSoftNavScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _climb.forEach(driver.remove);
      _climb = <SpringValue>[];
      _sliding = null;
      _focused = -1;
      focusRing.jumpTo(0);
    }
    if (_sliding == null && oldWidget.selected != widget.selected) {
      _selection.moveTo(widget.selected.toDouble());
      _lobes.kick(14);
    }
  }

  void _settle(FushiWidthClass next) {
    final double side = next.hasSideNavigation ? 1 : 0;
    final double labels = next.hasNavigationLabels ? 1 : 0;
    if (_climb.length != widget.items.length) {
      _climb = <SpringValue>[
        for (int i = 0; i < widget.items.length; i++)
          driver.create(side, FushiSprings.morph, tolerance: 0.001),
      ];
      _labels.jumpTo(labels);
    } else if (_class != next) {
      for (int i = 0; i < _climb.length; i++) {
        final int order = side == 1 ? i : _climb.length - 1 - i;
        _climb[i]
          ..spring = FushiSpring(0.48 + 0.05 * order, 0.8)
          ..animateTo(side);
      }
      _labels.animateTo(labels);
    }
    _class = next;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final Size size = box.biggest;
      final FushiWidthClass width = FushiWidthClass.of(size.width);
      _settle(width);
      final _NavMetrics m = _NavMetrics(
        size: size,
        safe: MediaQuery.paddingOf(context),
        count: widget.items.length,
        rtl: isRtl,
      );
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          widget.builder(context, m.insets(width)),
          _nav(m, width),
        ],
      );
    },
  );

  /// 当前每一项占的矩形：底部的格子与侧边的格子之间走一个 L 形。
  List<Rect> _cells(_NavMetrics m) => <Rect>[
    for (int i = 0; i < widget.items.length; i++)
      m.along(i, _climb[i].value, _labels.value),
  ];

  List<SoftBody> _bodies(_NavMetrics m, FushiPalette p) {
    final List<Rect> cells = _cells(m);
    final double labels = _labels.value.clamp(0.0, 1.0);
    final Rect at = _selection.resolve(cells);
    final double stretch = _selection.high - _selection.low;
    final Rect core = Rect.lerp(
      Rect.fromCenter(
        center: at.center,
        width: 46 + math.max(0, at.width - cells.first.width),
        height: 46 + math.max(0, at.height - cells.first.height),
      ),
      at.deflate(7),
      labels,
    )!;
    final int shown = _sliding ?? widget.selected;
    return <SoftBody>[
      SoftBody(
        goo: 18,
        lift: 8,
        blobs: <SoftBlob>[
          for (int i = 0; i < cells.length; i++)
            SoftBlob(
              center: cells[i].center,
              halfWidth: cells[i].width / 2 + 6,
              halfHeight: cells[i].height / 2 + 4,
              radius: 28,
              color: p.body,
            ),
          SoftBlob.rect(core.inflate(10), radius: 30, color: p.body),
        ],
        cores: <SoftCore>[
          SoftCore(
            rect: core,
            radius: 22,
            color: p.selected,
            lobes: widget.items[shown].lobes,
            // 拉长的时候先收起花瓣，停稳了再长出来。
            lobeDepth: (_lobes.value * (1 - labels) * (1 - stretch * 4)).clamp(
              0.0,
              5.0,
            ),
          ),
        ],
        dentAt: touch.at,
        dentDepth: touch.depth.value,
        dentRadius: 28,
        focus: focusRing.value,
        focusRect: _focused < 0 ? null : cells[_focused],
      ),
    ];
  }

  int _nearest(_NavMetrics m, Offset p) {
    final List<Rect> cells = _cells(m);
    int best = 0;
    for (int i = 1; i < cells.length; i++) {
      if ((cells[i].center - p).distanceSquared <
          (cells[best].center - p).distanceSquared) {
        best = i;
      }
    }
    return best;
  }

  void _slide(_NavMetrics m, Offset p) {
    touch.at = p;
    final int at = _nearest(m, p);
    if (at == _sliding) return;
    setState(() => _sliding = at);
    _selection.moveTo(at.toDouble());
  }

  void _drop() {
    final int? at = _sliding;
    if (at == null) return;
    setState(() => _sliding = null);
    _choose(at);
    settleAfterHost(() {
      if (_sliding == null) _selection.moveTo(widget.selected.toDouble());
    });
  }

  void _choose(int i) {
    if (i == widget.selected) {
      _lobes.kick(18);
    } else {
      _selection.moveTo(i.toDouble());
      widget.onSelected(i);
    }
  }

  Widget _nav(_NavMetrics m, FushiWidthClass width) {
    final FushiPalette p = FushiUiTheme.paletteOf(context);
    final bool labels = width.hasNavigationLabels;
    return SoftSurface(
      driver: driver,
      bodies: (Size size, FushiPalette p) => _bodies(m, p),
      // 只有各项自己接事件，空白处照样点得到底下的页面。
      child: Listener(
        behavior: HitTestBehavior.deferToChild,
        onPointerDown: (PointerDownEvent e) => touch.press(e.localPosition),
        onPointerUp: (_) => touch.release(),
        onPointerCancel: (_) => touch.release(),
        child: MouseRegion(
          opaque: false,
          hitTestBehavior: HitTestBehavior.deferToChild,
          onHover: (e) => touch.hover(e.localPosition),
          onExit: (_) => touch.hover(null),
          child: GestureDetector(
            behavior: HitTestBehavior.deferToChild,
            excludeFromSemantics: true,
            onPanStart: (DragStartDetails d) => _slide(m, d.localPosition),
            onPanUpdate: (DragUpdateDetails d) => _slide(m, d.localPosition),
            onPanEnd: (_) => _drop(),
            onPanCancel: _drop,
            child: Flow(
              clipBehavior: Clip.none,
              delegate: _NavFlow(state: this, metrics: m, width: width),
              children: <Widget>[
                for (int i = 0; i < widget.items.length; i++)
                  _icon(i, p, width),
                for (int i = 0; i < widget.items.length; i++)
                  IgnorePointer(
                    ignoring: !labels,
                    child: ExcludeSemantics(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _choose(i),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: ListenableBuilder(
                            listenable: driver,
                            builder: (BuildContext context, Widget? child) =>
                                SoftLabel(
                                  label: widget.items[i].label,
                                  color: _color(i, p),
                                ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _color(int i, FushiPalette p) =>
      Color.lerp(p.ink, p.onSelected, _selection.coverage(i))!;

  Widget _icon(int i, FushiPalette p, FushiWidthClass width) {
    final FushiNavItem item = widget.items[i];
    final bool on = i == (_sliding ?? widget.selected);
    final Widget button = Semantics(
      button: true,
      inMutuallyExclusiveGroup: true,
      selected: i == widget.selected,
      label: item.label,
      onTap: () => _choose(i),
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (bool show) {
          if (show) _focused = i;
          if (show || _focused == i) focusRing.animateTo(show ? 1 : 0);
          driver.wake();
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _choose(i);
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: () => _choose(i),
          child: ListenableBuilder(
            listenable: driver,
            builder: (BuildContext context, Widget? child) => Icon(
              on ? item.selectedIcon ?? item.icon : item.icon,
              size: 24,
              color: _color(i, p),
            ),
          ),
        ),
      ),
    );
    if (width.hasNavigationLabels || Overlay.maybeOf(context) == null) {
      return button;
    }
    return FushiSoftTooltip(
      message: item.label,
      side: !width.hasSideNavigation
          ? AxisDirection.up
          : isRtl
          ? AxisDirection.left
          : AxisDirection.right,
      child: button,
    );
  }
}

/// 导航在底部和侧边各自的位置，以及两者之间怎么走。
@immutable
class _NavMetrics {
  const _NavMetrics({
    required this.size,
    required this.safe,
    required this.count,
    required this.rtl,
  });

  static const double _railWidth = 56;
  static const double _labelledWidth = 152;
  static const double _margin = 22;

  final Size size;
  final EdgeInsets safe;
  final int count;

  /// 右到左语言：整套镜像，侧栏在右边。
  final bool rtl;

  double get _sideInset => rtl ? safe.right : safe.left;

  double get _barCell => math.min(72, (size.width - 36) / count);
  double get _railCell =>
      math.min(60, (size.height - safe.vertical - 40) / count);

  Rect _bar(int i) => Rect.fromCenter(
    center: Offset(
      size.width / 2 + (i - (count - 1) / 2) * _barCell,
      size.height - math.max(safe.bottom, 10) - 38,
    ),
    width: _barCell,
    height: 52,
  );

  Rect _rail(int i, double labels) {
    final double w = lerpDouble(_railWidth, _labelledWidth, labels)!;
    return Rect.fromCenter(
      center: Offset(
        _sideInset + _margin + w / 2,
        safe.top +
            (size.height - safe.vertical) / 2 +
            (i - (count - 1) / 2) * _railCell,
      ),
      width: w,
      height: _railCell,
    );
  }

  Rect along(int i, double t, double labels) {
    final Rect a = _bar(i);
    final Rect b = _rail(i, labels);
    final double dx = b.center.dx - a.center.dx;
    final double dy = b.center.dy - a.center.dy;
    final double total = dx.abs() + dy.abs();
    final double walked = total * t;
    // 先贴着底边走到墙角，再顺着墙往上。
    final Offset center = walked <= dx.abs()
        ? a.center + Offset(dx.sign * walked, 0)
        : Offset(b.center.dx, a.center.dy + dy.sign * (walked - dx.abs()));
    return Rect.fromCenter(
      center: rtl ? Offset(size.width - center.dx, center.dy) : center,
      width: lerpDouble(a.width, b.width, t.clamp(0, 1))!,
      height: lerpDouble(a.height, b.height, t.clamp(0, 1))!,
    );
  }

  EdgeInsets insets(FushiWidthClass width) {
    if (!width.hasSideNavigation) {
      return EdgeInsets.only(bottom: math.max(safe.bottom, 10) + 78);
    }
    final double side =
        _sideInset +
        _margin * 2 +
        (width.hasNavigationLabels ? _labelledWidth : _railWidth);
    return rtl ? EdgeInsets.only(right: side) : EdgeInsets.only(left: side);
  }

  Size cell(FushiWidthClass width) => width.hasSideNavigation
      ? Size(_railWidth, _railCell)
      : Size(_barCell, 52);

  @override
  bool operator ==(Object other) =>
      other is _NavMetrics &&
      other.size == size &&
      other.safe == safe &&
      other.count == count &&
      other.rtl == rtl;

  @override
  int get hashCode => Object.hash(size, safe, count, rtl);
}

/// 图标和文字跟着弹簧走，只改绘制位置，不重新布局。
class _NavFlow extends FlowDelegate {
  _NavFlow({required this.state, required this.metrics, required this.width})
    : super(repaint: state.driver);

  final _FushiSoftNavScaffoldState state;
  final _NavMetrics metrics;
  final FushiWidthClass width;

  static const double _labelWidth = 96;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(
        i < metrics.count
            ? metrics.cell(width)
            : Size(_labelWidth, metrics._railCell),
      );

  @override
  void paintChildren(FlowPaintingContext context) {
    final List<Rect> cells = state._cells(metrics);
    final double labels = state._labels.value.clamp(0.0, 1.0);
    for (int i = 0; i < metrics.count; i++) {
      final Size s = context.getChildSize(i)!;
      final double x = lerpDouble(
        cells[i].center.dx,
        metrics.rtl
            ? cells[i].right - _NavMetrics._railWidth / 2
            : cells[i].left + _NavMetrics._railWidth / 2,
        labels,
      )!;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(
          x - s.width / 2,
          cells[i].center.dy - s.height / 2,
          0,
        ),
      );
    }
    if (labels <= 0.01) return;
    for (int i = 0; i < metrics.count; i++) {
      context.paintChild(
        metrics.count + i,
        opacity: labels,
        transform: Matrix4.translationValues(
          metrics.rtl
              ? cells[i].right - _NavMetrics._railWidth + 6 - _labelWidth
              : cells[i].left + _NavMetrics._railWidth - 6,
          cells[i].center.dy - context.getChildSize(i)!.height / 2,
          0,
        ),
      );
    }
  }

  @override
  bool shouldRelayout(_NavFlow old) =>
      old.metrics != metrics || old.width != width;

  @override
  bool shouldRepaint(_NavFlow old) => true;
}
