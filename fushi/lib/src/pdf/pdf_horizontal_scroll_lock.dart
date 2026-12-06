/// PDF 阅读器「锁定横向滚动」（拍板台 bL6GJbaxsI）：放大后只许上下滚、不许左右滚。
///
/// pdfrx 的视口平移有三条互不相干的入口，锁只在其中一条上生效就会从另外两条漏出去：
///  1. 触摸 / 触控板拖动与惯性甩动——`InteractiveViewer` 的 [PdfViewerParams.panAxis]；
///  2. 鼠标滚轮（含 Shift+滚轮转横向、链接浮层转发的滚轮）——
///     [PdfViewerParams.interactionDelegateProvider] 的 `pan`，**不看** `panAxis`；
///  3. 方向键 ← / →——pdfrx 内置键处理直接改矩阵，同样不看 `panAxis`。
///
/// 所以锁的全部参数只从本文件的 [PdfHorizontalScrollLock] 一处派生，阅读页把三项一起
/// 喂给 `PdfViewerParams`，不在调用点各写各的（守卫：
/// `test/pdf/pdf_horizontal_scroll_lock_test.dart`）。缩放（双指 / Ctrl+滚轮）不受锁影响：
/// 锁的是平移方向，不是缩放焦点。
///
/// 与设计系统无关：纯视口行为，不渲染任何控件。
library;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// 横向是否还有可滚的余量（页面放大到比视口宽）：只有这时「锁定横向滚动」才有意义，
/// 阅读页据此决定顶栏里要不要露出锁按钮。[documentWidth] / [visibleWidth] 同为文档
/// 坐标（`PdfViewerController.documentSize.width` / `visibleRect.width`）。
bool pdfOverflowsHorizontally({
  required double documentWidth,
  required double visibleWidth,
}) => documentWidth - visibleWidth > _kOverflowEpsilon;

/// 不到 1 个文档单位的差是适配宽度时的浮点误差，不算能横滚。
const double _kOverflowEpsilon = 1.0;

/// 一份「锁 / 不锁」对应的全部 pdfrx 视口参数。值相等即参数相等（`PdfViewerParams`
/// 按值比较，每次 build 新建也不会让 pdfrx 以为参数变了）。
@immutable
class PdfHorizontalScrollLock {
  const PdfHorizontalScrollLock({required this.locked});

  /// 是否锁定横向滚动。
  final bool locked;

  /// 手势平移轴：锁定时只许竖向（惯性甩动同一条路径，一并只走竖向）。
  PanAxis get panAxis => locked ? PanAxis.vertical : PanAxis.free;

  /// 滚轮平移：锁定时丢掉横向分量（含 Shift+滚轮转出来的横向）。
  PdfViewerScrollInteractionDelegateProvider get interactionDelegateProvider =>
      locked
      ? const _VerticalOnlyInteractionDelegateProvider()
      : const PdfViewerScrollInteractionDelegateProviderInstant();

  /// 键盘：锁定时吃掉 ← / →（不平移），其余键交还 pdfrx 默认处理。顶层函数的
  /// tear-off 是规范化常量，参数比较稳定。
  PdfViewerOnKeyCallback? get onKey =>
      locked ? _swallowHorizontalArrowKey : null;

  @override
  bool operator ==(Object other) =>
      other is PdfHorizontalScrollLock && other.locked == locked;

  @override
  int get hashCode => locked.hashCode;
}

/// 锁定时的键处理：← / → 返回 true（已处理、什么都不做），其余返回 null 走默认。
bool? _swallowHorizontalArrowKey(
  PdfViewerKeyHandlerParams params,
  LogicalKeyboardKey key,
  bool isRealKeyPress,
) {
  if (key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight) {
    return true;
  }
  return null;
}

/// 包一层 pdfrx 默认的 Instant 滚轮委托，平移时把横向分量清零；缩放原样转交。
class _VerticalOnlyInteractionDelegateProvider
    extends PdfViewerScrollInteractionDelegateProvider {
  const _VerticalOnlyInteractionDelegateProvider();

  @override
  PdfViewerScrollInteractionDelegate create() =>
      VerticalOnlyInteractionDelegate(
        const PdfViewerScrollInteractionDelegateProviderInstant().create(),
      );

  @override
  bool operator ==(Object other) =>
      other is _VerticalOnlyInteractionDelegateProvider;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// 平移只留竖向分量的委托包装（公开只为单测直接驱动 [pan]）。
@visibleForTesting
class VerticalOnlyInteractionDelegate
    implements PdfViewerScrollInteractionDelegate {
  VerticalOnlyInteractionDelegate(this._inner);

  final PdfViewerScrollInteractionDelegate _inner;

  @override
  void init(PdfViewerController controller, TickerProvider vsync) =>
      _inner.init(controller, vsync);

  @override
  void dispose() => _inner.dispose();

  @override
  void stop() => _inner.stop();

  @override
  void pan(Offset delta, PdfViewerLayoutMetrics layoutMetrics) {
    if (delta.dy == 0) return;
    _inner.pan(Offset(0, delta.dy), layoutMetrics);
  }

  @override
  void zoom(
    double scale,
    Offset focalPoint,
    PdfViewerLayoutMetrics layoutMetrics,
  ) => _inner.zoom(scale, focalPoint, layoutMetrics);
}
