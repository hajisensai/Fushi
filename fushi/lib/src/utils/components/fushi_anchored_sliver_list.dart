/// 只摆整份列表里的一段、并能就地展开 / 收起的懒列表：段的起点变了，正在看的那几行
/// 仍停在屏幕原处。
///
/// 纯布局，与设计系统无关：不画任何东西，三种外观同一份。
///
/// 为什么要在渲染层做：展开等于在已显示的行**上方**插进若干行，而框架的 [SliverList]
/// 按下标沿用旧偏移——原来排第 0 行的位置换成了整份的第 0 行，视口里直接变成开头。
/// 在 State 里等一帧再 `jumpTo` 会先画出一帧错的，也只能靠估位逼近；布局期间用
/// `scrollOffsetCorrection` 改滚动位置，同一帧里就对准了。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 懒列表，摆 [itemKeys] 这一段。[folded] 翻转的那次更新保持视口锚点：视口里第一条在新
/// 旧两段里都有的行留在原处；一条都没有（在别处收起）就把 [fallbackIndex] 那行摆到视口
/// 偏上处。其它更新（换序、筛选、内容变化）与 [SliverList] 完全一样。
class FushiAnchoredSliverList extends SliverMultiBoxAdaptorWidget {
  FushiAnchoredSliverList({
    required List<String> itemKeys,
    required bool folded,
    required int fallbackIndex,
    required NullableIndexedWidgetBuilder itemBuilder,
    Key? key,
  }) : this._(
         key: key,
         itemKeys: itemKeys,
         indexByKey: <String, int>{
           for (int i = 0; i < itemKeys.length; i++) itemKeys[i]: i,
         },
         folded: folded,
         fallbackIndex: fallbackIndex,
         itemBuilder: itemBuilder,
       );

  FushiAnchoredSliverList._({
    required this.itemKeys,
    required this.indexByKey,
    required this.folded,
    required this.fallbackIndex,
    required NullableIndexedWidgetBuilder itemBuilder,
    super.key,
  }) : super(
         delegate: SliverChildBuilderDelegate(
           itemBuilder,
           childCount: itemKeys.length,
           findChildIndexCallback: (Key key) =>
               key is ValueKey<String> ? indexByKey[key.value] : null,
         ),
       );

  /// 每行的稳定身份；[SliverChildBuilderDelegate] 建出来的行要以
  /// `ValueKey<String>(itemKeys[i])` 作 key。
  final List<String> itemKeys;
  final Map<String, int> indexByKey;

  /// 此刻是否只摆了一段。
  final bool folded;
  final int fallbackIndex;

  // 与 [SliverList] 相同：布局要用已有行的偏移，挪走的行原位得补一个。
  @override
  SliverMultiBoxAdaptorElement createElement() =>
      SliverMultiBoxAdaptorElement(this, replaceMovedChildren: true);

  @override
  RenderFushiAnchoredSliverList createRenderObject(BuildContext context) =>
      RenderFushiAnchoredSliverList(
        childManager: context as SliverMultiBoxAdaptorElement,
        itemKeys: itemKeys,
        indexByKey: indexByKey,
        folded: folded,
        fallbackIndex: fallbackIndex,
      );

  // element 先更新 render object 再重排行（[SliverMultiBoxAdaptorElement.update]），
  // 所以这一刻行与偏移都还是上一帧的，锚点从这里取。
  @override
  void updateRenderObject(
    BuildContext context,
    RenderFushiAnchoredSliverList renderObject,
  ) => renderObject.updateWindow(
    itemKeys: itemKeys,
    indexByKey: indexByKey,
    folded: folded,
    fallbackIndex: fallbackIndex,
  );
}

/// 要留在原处的一行。[key] 为 null = 退到 `fallbackIndex`；[top] 是它相对视口顶边的位置。
typedef _Anchor = ({String? key, double top, double averageExtent});

class RenderFushiAnchoredSliverList extends RenderSliverList {
  RenderFushiAnchoredSliverList({
    required super.childManager,
    required List<String> itemKeys,
    required Map<String, int> indexByKey,
    required bool folded,
    required int fallbackIndex,
  }) : _itemKeys = itemKeys,
       _indexByKey = indexByKey,
       _folded = folded,
       _fallbackIndex = fallbackIndex;

  /// 退到 `fallbackIndex` 时那行摆在视口的什么高度（与「跳到上次的位置」一致）。
  static const double _fallbackAlignment = 0.3;

  List<String> _itemKeys;
  Map<String, int> _indexByKey;
  bool _folded;
  int _fallbackIndex;
  _Anchor? _anchor;

  void updateWindow({
    required List<String> itemKeys,
    required Map<String, int> indexByKey,
    required bool folded,
    required int fallbackIndex,
  }) {
    if (folded != _folded) {
      // 布局之前又翻了一次：行已经重排过，仍以第一次取到的为准。
      _anchor ??= _captureAnchor(indexByKey);
      if (_anchor != null) markNeedsLayout();
    }
    _itemKeys = itemKeys;
    _indexByKey = indexByKey;
    _folded = folded;
    _fallbackIndex = fallbackIndex;
  }

  /// 列表起点相对视口顶边的位置（滚过去了就是负的）。
  double get _leadingEdge =>
      constraints.viewportMainAxisExtent -
      constraints.remainingPaintExtent -
      constraints.scrollOffset;

  /// 视口里一行都没有（列表还没滚到 / 已滚过）时返回 null：没有要留住的东西。
  _Anchor? _captureAnchor(Map<String, int> nextIndexByKey) {
    final SliverGeometry? geometry = this.geometry;
    if (geometry == null || !geometry.visible) return null;
    final double average = _averageExtent();
    bool anyVisible = false;
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      final double? offset = childScrollOffset(c);
      if (offset == null || !c.hasSize) continue;
      final double top = _leadingEdge + offset;
      if (top + paintExtentOf(c) <= 0) continue;
      if (top >= constraints.viewportMainAxisExtent) break;
      anyVisible = true;
      final String key = _itemKeys[indexOf(c)];
      if (nextIndexByKey.containsKey(key)) {
        return (key: key, top: top, averageExtent: average);
      }
    }
    if (!anyVisible) return null;
    return (
      key: null,
      top: constraints.viewportMainAxisExtent * _fallbackAlignment,
      averageExtent: average,
    );
  }

  double _averageExtent() {
    double total = 0;
    int count = 0;
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      if (!c.hasSize) continue;
      total += paintExtentOf(c);
      count++;
    }
    return count == 0 ? 0 : total / count;
  }

  void _setOffset(RenderBox child, double offset) =>
      (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
          offset;

  /// 把滚动位置改 [delta]（不越过页面顶端），由视口在同一帧里重新布局。返回是否需要改。
  bool _correctBy(double delta) {
    final double pixels = constraints.precedingScrollExtent - _leadingEdge;
    final double correction = math.max(delta, -pixels);
    if (correction.abs() < precisionErrorTolerance) return false;
    geometry = SliverGeometry(scrollOffsetCorrection: correction);
    return true;
  }

  @override
  void performLayout() {
    final _Anchor? anchor = _anchor;
    _anchor = null;
    if (anchor != null && _restoreAnchor(anchor)) return;
    if (_reconcileLeadingOffset()) return;
    super.performLayout();
  }

  /// 让锚点那行回到它原来的位置；返回 true = 已要求视口按新的滚动位置重排。
  ///
  /// 上方的行只往回量一屏多：量到第一行就有准确的起点，量不到的部分按平均行高估——
  /// 上千章时长按一下不必把上面几百行都建一遍，估差由 [_reconcileLeadingOffset] 收。
  bool _restoreAnchor(_Anchor anchor) {
    final int? index = anchor.key == null
        ? _fallbackIndex
        : _indexByKey[anchor.key];
    if (index == null || index < 0 || index >= _itemKeys.length) return false;
    childManager.didStartLayout();
    childManager.setDidUnderflow(false);
    int stale = 0;
    RenderBox? row = firstChild;
    while (row != null && indexOf(row) < index) {
      stale++;
      row = childAfter(row);
    }
    if (row == null || indexOf(row) != index) stale = childCount;
    collectGarbage(stale, 0);
    if (firstChild == null && !addInitialChild(index: index)) return false;
    final BoxConstraints box = constraints.asBoxConstraints();
    firstChild!.layout(box, parentUsesSize: true);
    final double reach = constraints.viewportMainAxisExtent * 1.5;
    double above = 0;
    while (indexOf(firstChild!) > 0 && above < reach) {
      final RenderBox? lead = insertAndLayoutLeadingChild(
        box,
        parentUsesSize: true,
      );
      if (lead == null) break;
      above += paintExtentOf(lead);
    }
    final double start = indexOf(firstChild!) * anchor.averageExtent;
    _setOffset(firstChild!, start);
    return _correctBy(_leadingEdge + start + above - anchor.top);
  }

  /// 起点是估的（见 [_restoreAnchor]）时，往上翻迟早会对不上：先到第一行而偏移不是 0，
  /// 或偏移用完了还没到第一行。框架遇到前者直接把第一行按到 0，屏上的行跟着跳；这里
  /// 把差额记进滚动位置，看到的行不动。
  bool _reconcileLeadingOffset() {
    final RenderBox? first = firstChild;
    if (first == null || indexOf(first) == 0 || !first.hasSize) return false;
    double? offset = childScrollOffset(first);
    if (offset == null) return false;
    // 列表起点还在屏上：上面的内容（页头）不能动，一直量到第一行、从 0 排起。
    final bool leadingVisible = constraints.scrollOffset == 0;
    final double needed = constraints.scrollOffset + constraints.cacheOrigin;
    if (!leadingVisible && offset <= needed) return false;
    childManager.didStartLayout();
    childManager.setDidUnderflow(false);
    final BoxConstraints box = constraints.asBoxConstraints();
    while (indexOf(firstChild!) > 0 && (leadingVisible || offset! > needed)) {
      final RenderBox? lead = insertAndLayoutLeadingChild(
        box,
        parentUsesSize: true,
      );
      if (lead == null) break;
      offset = offset! - paintExtentOf(lead);
      _setOffset(lead, offset);
    }
    final int index = indexOf(firstChild!);
    if (index > 0 && offset! >= 0) return false;
    final double actual = index * _averageExtent();
    _setOffset(firstChild!, actual);
    return !leadingVisible && _correctBy(actual - offset!);
  }
}

/// 会把子 sliver 的滚动修正往上报的 [SliverCrossAxisGroup]。
///
/// 框架那份只取 `scrollExtent` 最大的子几何，子列表要求修正滚动位置时（几何里别的都是
/// 0）整条要求被丢掉：视口不重排，那一列这一帧当成空的。并排的列里有懒列表时用这个。
class FushiSliverCrossAxisGroup extends SliverCrossAxisGroup {
  const FushiSliverCrossAxisGroup({required super.slivers, super.key});

  @override
  RenderSliverCrossAxisGroup createRenderObject(BuildContext context) =>
      _RenderCorrectingSliverCrossAxisGroup();
}

class _RenderCorrectingSliverCrossAxisGroup extends RenderSliverCrossAxisGroup {
  @override
  void performLayout() {
    super.performLayout();
    for (RenderSliver? c = firstChild; c != null; c = childAfter(c)) {
      final double? correction = c.geometry!.scrollOffsetCorrection;
      if (correction != null) {
        geometry = SliverGeometry(scrollOffsetCorrection: correction);
        return;
      }
    }
  }
}
