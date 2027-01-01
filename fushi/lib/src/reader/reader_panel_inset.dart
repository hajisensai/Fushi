import 'dart:math' as math;
import 'dart:ui' show DisplayFeature;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderSideSheetSide;

/// 小说阅读器侧板打开时正文让位的几何：侧板占了窗口哪一侧的多少，正文区还剩多少。
/// 纯布局，与设计系统无关。

/// 让位后正文区至少要剩的宽度（逻辑 px）。窗口窄到剩不下这么多时侧板照旧盖在正文上
/// （平板档的窄端）：挤成一列两三个字既看不出排版效果也没法读。
const double kReaderPanelMinContentWidth = 280;

/// 侧板（连同旁边的切换条）占用的窗口：停靠边 + 占窗宽的比例。
///
/// 记比例不记像素：面板路由画在界面缩放的画布上，阅读器在中和器之下、用真实视口坐标，
/// 两边的逻辑像素差一个缩放系数，占窗宽的比例则相同。
@immutable
class ReaderPanelOccupancy {
  const ReaderPanelOccupancy({required this.side, required this.fraction});

  final ReaderSideSheetSide side;
  final double fraction;

  /// 正文在宽 [windowWidth] 的窗口里要让出的左右边距；剩下不足
  /// [kReaderPanelMinContentWidth] 时不让。
  EdgeInsets insetsFor(double windowWidth) {
    final double extent = (windowWidth * fraction).ceilToDouble();
    if (extent <= 0 || windowWidth - extent < kReaderPanelMinContentWidth) {
      return EdgeInsets.zero;
    }
    return side == ReaderSideSheetSide.left
        ? EdgeInsets.only(left: extent)
        : EdgeInsets.only(right: extent);
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderPanelOccupancy &&
      other.side == side &&
      (other.fraction - fraction).abs() < 1e-4;

  @override
  int get hashCode => side.hashCode;

  @override
  String toString() => 'ReaderPanelOccupancy($side, $fraction)';
}

/// [data] 去掉被侧板占走的 [inset] 后，正文区自己的 MediaQuery：尺寸变窄，停靠那一侧
/// 不再贴着屏幕边（系统安全区归零）。竖向折痕的坐标是整窗的，正文区不再横跨它，去掉；
/// 横向折痕仍横贯正文区，保留。
MediaQueryData readerContentMediaQuery(MediaQueryData data, EdgeInsets inset) {
  if (inset == EdgeInsets.zero) return data;
  EdgeInsets strip(EdgeInsets value) => value.copyWith(
    left: math.max(0, value.left - inset.left),
    right: math.max(0, value.right - inset.right),
  );
  return data.copyWith(
    size: Size(data.size.width - inset.horizontal, data.size.height),
    padding: strip(data.padding),
    viewPadding: strip(data.viewPadding),
    viewInsets: strip(data.viewInsets),
    systemGestureInsets: strip(data.systemGestureInsets),
    displayFeatures: <DisplayFeature>[
      for (final DisplayFeature feature in data.displayFeatures)
        if (feature.bounds.width > feature.bounds.height) feature,
    ],
  );
}

/// 包在阅读器页面**外面**的让位宿主：侧板占位后把页面看到的 MediaQuery 收窄到正文区。
///
/// 为什么在页面外面：阅读器的分页尺寸、单双页、底栏形态与居中全部从页面 State 的
/// `MediaQuery` 取，在这里收窄一次，它们就都按正文区算，不必逐处扣侧板宽。页面自己用
/// [insetOf] 把内容摆进正文区。
///
/// 何时换上新的占位由页面决定（[ReaderPanelInsetHostState.adopt]）：它要先在旧排版上采
/// 阅读锚。窗口尺寸变化时按同一比例现算，不用谁来通知。结构恒定，让不让位都是同一棵树。
class ReaderPanelInsetHost extends StatefulWidget {
  const ReaderPanelInsetHost({required this.child, super.key});

  final Widget child;

  /// 最近的宿主；没挂宿主的入口（单独挂页面的测试）返回 null，侧板照旧盖在正文上。
  static ReaderPanelInsetHostState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<ReaderPanelInsetHostState>();

  /// 正文区相对整窗的左右边距；没挂宿主时为零。
  static EdgeInsets insetOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_ReaderPanelInsetScope>()
          ?.inset ??
      EdgeInsets.zero;

  @override
  State<ReaderPanelInsetHost> createState() => ReaderPanelInsetHostState();
}

class ReaderPanelInsetHostState extends State<ReaderPanelInsetHost> {
  ReaderPanelOccupancy? _occupancy;

  /// 换成 [next] 会不会改变正文区（同边同宽、或窗口窄到不让位时不会）。
  bool wouldChange(ReaderPanelOccupancy? next) =>
      _insetFor(next) != _insetFor(_occupancy);

  /// 换上新占位，下一帧生效。
  void adopt(ReaderPanelOccupancy? next) {
    if (next == _occupancy) return;
    setState(() => _occupancy = next);
  }

  EdgeInsets _insetFor(ReaderPanelOccupancy? occupancy) =>
      occupancy?.insetsFor(MediaQuery.sizeOf(context).width) ?? EdgeInsets.zero;

  @override
  Widget build(BuildContext context) {
    final EdgeInsets inset = _insetFor(_occupancy);
    return MediaQuery(
      data: readerContentMediaQuery(MediaQuery.of(context), inset),
      child: _ReaderPanelInsetScope(inset: inset, child: widget.child),
    );
  }
}

class _ReaderPanelInsetScope extends InheritedWidget {
  const _ReaderPanelInsetScope({required this.inset, required super.child});

  final EdgeInsets inset;

  @override
  bool updateShouldNotify(_ReaderPanelInsetScope old) => old.inset != inset;
}

/// 量 [child]（侧板 + 切换条）布局后的实际宽，变了就在本帧之后写进 [report]。
///
/// 量实物而不是把面板宽、切换条宽、留白各算一遍：切换条的尺寸归悬浮工具栏管，随设计
/// 系统与字号变。进场滑动只改绘制位置不改布局，所以一次开合只报一次，不逐帧报。
/// [side] 为 null（底部 sheet）时报「不占」。
class ReaderPanelOccupancyReporter extends SingleChildRenderObjectWidget {
  const ReaderPanelOccupancyReporter({
    required this.report,
    required this.side,
    required this.windowWidth,
    required Widget super.child,
    super.key,
  });

  final ValueNotifier<ReaderPanelOccupancy?> report;
  final ReaderSideSheetSide? side;

  /// 面板所在画布的窗宽，与面板宽同一坐标空间。
  final double windowWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPanelOccupancy(report, side, windowWidth);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderPanelOccupancy).update(report, side, windowWidth);
  }
}

class _RenderPanelOccupancy extends RenderProxyBox {
  _RenderPanelOccupancy(this._report, this._side, this._windowWidth);

  ValueNotifier<ReaderPanelOccupancy?> _report;
  ReaderSideSheetSide? _side;
  double _windowWidth;
  bool _scheduled = false;

  void update(
    ValueNotifier<ReaderPanelOccupancy?> report,
    ReaderSideSheetSide? side,
    double windowWidth,
  ) {
    if (identical(report, _report) &&
        side == _side &&
        windowWidth == _windowWidth) {
      return;
    }
    _report = report;
    _side = side;
    _windowWidth = windowWidth;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!attached || !hasSize) return;
      final ReaderSideSheetSide? side = _side;
      _report.value = side == null || _windowWidth <= 0
          ? null
          : ReaderPanelOccupancy(
              side: side,
              fraction: size.width / _windowWidth,
            );
    });
  }
}
