/// PDF 开书恢复位置：把 viewer 放到存着的那一页，并在版面还没定下来的时候一直停在那一页。
///
/// 逐步加载的文档刚打开时，后面各页的尺寸还没读到、先按首页估，真实尺寸随后分批到位，
/// 版面每到一批就变一次。pdfrx 换版面时按「视口左上角在旧页里的比例」映射，首页比视口矮
/// （横版封面之类）时这个比例放大后会落到前一页，那一页又会被存成新的阅读位置，于是每次
/// 重开都往前退。用户还没动过视口时不需要映射：直接按新版面重新放一次同一页，结果与一开始
/// 就知道真实尺寸完全相同。用户一动（视口不再是我们放的那个），就交还 pdfrx 默认处理。
///
/// 与设计系统无关：纯视口行为，不渲染任何控件。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// 一次开书用一个实例（按身份比较，重建页面不会让 pdfrx 以为换了尺寸策略）。
class PdfRestoreAnchor extends PdfViewerSizeDelegateProvider {
  PdfRestoreAnchor();

  int? _pageNumber;
  Rect _placedRect = Rect.zero;

  /// viewer 刚把 [pageNumber]（1-based）放好时调用（`onViewerReady`）。
  void placed(PdfViewerController controller, int pageNumber) {
    _pageNumber = pageNumber;
    _placedRect = controller.visibleRect;
  }

  /// 视口还是上次放好的样子就按新版面重放一次，返回 true；用户动过返回 false。
  bool _replace(
    PdfViewerController controller,
    Rect oldVisibleRect,
    double coverScale,
  ) {
    final int? pageNumber = _pageNumber;
    if (pageNumber == null) return false;
    if (!_sameRect(oldVisibleRect, _placedRect)) {
      _pageNumber = null;
      return false;
    }
    // 与 pdfrx 打开文档时同一套动作：先定缩放，再放页（goToPage 按当前缩放算落点，
    // 页宽变了而缩放没跟上会放偏）。时长为零时同步落位，紧接着就能读到新的可见区域。
    unawaited(
      controller.setZoom(Offset.zero, coverScale, duration: Duration.zero),
    );
    unawaited(
      controller.goToPage(pageNumber: pageNumber, duration: Duration.zero),
    );
    _placedRect = controller.visibleRect;
    return true;
  }

  static bool _sameRect(Rect a, Rect b) =>
      (a.left - b.left).abs() < 0.5 &&
      (a.top - b.top).abs() < 0.5 &&
      (a.right - b.right).abs() < 0.5 &&
      (a.bottom - b.bottom).abs() < 0.5;

  @override
  PdfViewerSizeDelegate create() => _RestoreAnchorDelegate(
    this,
    const PdfViewerSizeDelegateProviderLegacy().create(),
  );

  @override
  bool operator ==(Object other) => identical(this, other);

  @override
  int get hashCode => identityHashCode(this);
}

/// 除了「换版面时放到哪」，其余全部照 pdfrx 默认策略。
class _RestoreAnchorDelegate implements PdfViewerSizeDelegate {
  _RestoreAnchorDelegate(this._anchor, this._base);

  final PdfRestoreAnchor _anchor;
  final PdfViewerSizeDelegate _base;
  PdfViewerController? _controller;

  @override
  void init(PdfViewerController controller) {
    _controller = controller;
    _base.init(controller);
  }

  @override
  void dispose() {
    _controller = null;
    _base.dispose();
  }

  @override
  PdfViewerLayoutMetrics calculateMetrics({
    required Size viewSize,
    required PdfPageLayout? layout,
    required int? pageNumber,
    required double pageMargin,
    required EdgeInsets? boundaryMargin,
  }) => _base.calculateMetrics(
    viewSize: viewSize,
    layout: layout,
    pageNumber: pageNumber,
    pageMargin: pageMargin,
    boundaryMargin: boundaryMargin,
  );

  @override
  double get onePassRenderingScaleThreshold =>
      _base.onePassRenderingScaleThreshold;

  @override
  void onLayoutInitialized({
    required PdfViewerLayoutSnapshot state,
    required int initialPageNumber,
    required double coverScale,
    required double? alternativeFitScale,
    required PdfPageLayout layout,
    required PdfDocument document,
  }) => _base.onLayoutInitialized(
    state: state,
    initialPageNumber: initialPageNumber,
    coverScale: coverScale,
    alternativeFitScale: alternativeFitScale,
    layout: layout,
    document: document,
  );

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    final PdfViewerController? controller = _controller;
    if (controller != null &&
        _anchor._replace(controller, oldVisibleRect, newState.coverScale)) {
      return;
    }
    _base.onLayoutUpdate(
      oldState: oldState,
      newState: newState,
      currentZoom: currentZoom,
      oldVisibleRect: oldVisibleRect,
      anchorPageNumber: anchorPageNumber,
      isLayoutChanged: isLayoutChanged,
      isViewSizeChanged: isViewSizeChanged,
    );
  }
}
