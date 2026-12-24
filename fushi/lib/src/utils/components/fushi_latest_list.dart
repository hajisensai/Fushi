import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 离最新一条多近（逻辑像素）算「停在最新」。
const double kFushiLatestFollowSlop = 48;

/// 「最新的在最下面」的列表（对话、实时台词）：打开就停在最新一条，停在最新时新内容
/// 到来继续停在最新，翻上去看旧内容时画面不动。纯布局 / 滚动层，不画任何东西，与设计
/// 系统无关。
///
/// ## 为什么是倒序
///
/// 懒构建列表的 `maxScrollExtent` 是按已建出来那几条的平均高度**估**的。正序列表靠
/// 「首帧后跳到估算的末尾」去找末尾，条目高矮差得多时只会停在半路（反馈
/// NFZjAuqxza）。倒序后最新一条是布局的起点、位置恒为 0，与高度无关，不需要事后滚动。
/// 要「打开时停在末尾」的列表一律用本组件，不要再写跳到估算末尾的代码。
///
/// ## 翻上去之后不被推走
///
/// 倒序列表在最新一端增长会把正在看的内容往上推。[_LatestScrollPosition] 在**同一次
/// 布局内**按看着的那一条的实际位置补回来（不是下一帧再跳，没有抖动），所以条目要有
/// 稳定的 [idAt]。
///
/// 内容不满一屏时顶端对齐。
class FushiLatestList extends StatefulWidget {
  const FushiLatestList({
    required this.controller,
    required this.itemCount,
    required this.idAt,
    required this.itemBuilder,
    this.padding,
    this.follow = true,
    this.staggered = false,
    super.key,
  });

  final FushiLatestListController controller;

  /// 条目数；下标按时间顺序，0 最旧、`itemCount - 1` 最新。
  final int itemCount;

  /// 第几条的稳定身份（同一列表内不重复，内容更新时不变）。
  final Object Function(int index) idAt;

  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsetsGeometry? padding;

  /// 停在最新时，新内容到来是否继续停在最新。false = 任何时候都保持画面不动。
  final bool follow;

  /// 条目错峰进场（从最新一条往上错开）；窗口由外层 [FushiEntranceScope] 决定。
  final bool staggered;

  @override
  State<FushiLatestList> createState() => _FushiLatestListState();
}

class _FushiLatestListState extends State<FushiLatestList>
    with StateResourceScope<FushiLatestList> {
  /// 已建出来的条目（渲染对象挂上 / 摘下时自己登记）。
  final Set<_RenderLatestItem> _items = <_RenderLatestItem>{};

  /// 身份 → 列表槽位（0 = 最新）；条目变了就作废，用到时才建。
  Map<Object, int>? _slots;

  @override
  void initState() {
    super.initState();
    _bindController();
  }

  @override
  void didUpdateWidget(FushiLatestList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _slots = null;
    if (!identical(oldWidget.controller, widget.controller)) _bindController();
  }

  void _bindController() {
    final FushiLatestListController controller = widget.controller;
    // 同一槽位：换控制器时先从旧的上摘下来。换皮肤等场合新列表先挂上、旧的后卸，
    // 所以只摘自己。
    onTeardown(() {
      if (identical(controller._list, this)) controller._list = null;
    }, slot: 'controller');
    controller._list = this;
  }

  Object? get _latestId =>
      widget.itemCount == 0 ? null : widget.idAt(widget.itemCount - 1);

  int? _slotOf(Object id) => (_slots ??= <Object, int>{
    for (int i = 0; i < widget.itemCount; i++)
      widget.idAt(i): widget.itemCount - 1 - i,
  })[id];

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ListView.builder(
        controller: widget.controller,
        reverse: true,
        // 不满一屏时列表只占内容那么高，由 Align 顶到上面。
        shrinkWrap: true,
        padding: widget.padding,
        itemCount: widget.itemCount,
        findChildIndexCallback: (Key key) =>
            key is ValueKey<Object> ? _slotOf(key.value) : null,
        itemBuilder: (BuildContext context, int slot) {
          final int index = widget.itemCount - 1 - slot;
          final Object id = widget.idAt(index);
          Widget child = widget.itemBuilder(context, index);
          if (widget.staggered) {
            child = FushiStaggeredEntrance(index: slot, child: child);
          }
          return _LatestItem(
            key: ValueKey<Object>(id),
            id: id,
            items: _items,
            child: child,
          );
        },
      ),
    );
  }
}

/// [FushiLatestList] 的滚动控制器：位置 0 就是最新一条。
class FushiLatestListController extends ScrollController {
  FushiLatestListController({super.debugLabel})
    // 每次打开都从最新一条开始，不恢复上次的位置。
    : super(keepScrollOffset: false);

  _FushiLatestListState? _list;

  /// 是否停在（接近）最新一条；还没挂上列表也算。
  bool get atLatest => !hasClients || position.pixels <= kFushiLatestFollowSlop;

  /// 回到最新一条（用户自己发了一句、点了「回到最新」）。
  void showLatest(BuildContext context) {
    if (!hasClients || position.pixels == 0) return;
    final Duration duration = fushiMotionDuration(context, FushiMotion.short);
    if (duration == Duration.zero) {
      jumpTo(0);
      return;
    }
    unawaited(animateTo(0, duration: duration, curve: FushiMotion.standard));
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _LatestScrollPosition(
    controller: this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

/// 每次布局记下各条目的上沿，下次布局发现看着的那一条被推走了就当场补回来。
class _LatestScrollPosition extends ScrollPositionWithSingleContext {
  _LatestScrollPosition({
    required this.controller,
    required super.physics,
    required super.context,
    super.oldPosition,
    super.debugLabel,
  }) : super(keepScrollOffset: false);

  final FushiLatestListController controller;

  /// 一次布局里最多补几趟：要补回的条目还没建出来时得一屏一屏地找过去。
  static const int _maxPasses = 24;

  /// 上次布局定稿时各条目的上沿离内容底部多远。
  final Map<Object, double> _tops = <Object, double>{};
  double _recordedViewport = 0;
  Object? _recordedLatest;

  /// 定稿之后像素轴被布局修正过多少（懒列表改正估算高度时像素与条目偏移一起动，
  /// 画面没动，不能再补一遍）。
  double _corrections = 0;
  int _passes = 0;

  @override
  void correctBy(double correction) {
    super.correctBy(correction);
    _corrections += correction;
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (_passes < _maxPasses && _keepPlace(maxScrollExtent)) {
      _passes++;
      return false;
    }
    if (!super.applyContentDimensions(minScrollExtent, maxScrollExtent)) {
      return false;
    }
    _passes = 0;
    _record();
    return true;
  }

  void _record() {
    _tops.clear();
    _corrections = 0;
    _recordedViewport = viewportDimension;
    final _FushiLatestListState? list = controller._list;
    _recordedLatest = list?._latestId;
    if (list == null) return;
    for (final _RenderLatestItem item in list._items) {
      final (double, double)? span = item.span;
      if (span != null) _tops[item.id] = span.$2;
    }
  }

  /// 需要改位置时改掉并返回 true（视口随即重排一遍）。
  bool _keepPlace(double maxScrollExtent) {
    final _FushiLatestListState? list = controller._list;
    if (list == null || _tops.isEmpty) return false;
    if (list.widget.follow && pixels <= kFushiLatestFollowSlop) {
      // 停在最新：不补，新内容自然露出来。离底还差一点时来了新的一条就贴到底；
      // 用户正拖着的不抢。
      if (pixels <= 0 ||
          activity!.isScrolling ||
          _recordedLatest == list._latestId) {
        return false;
      }
      return _moveTo(0);
    }

    // 看着的那一条：上沿在画面里的最靠上的一条；一条都没有（一条长消息占满画面）
    // 就取盖住画面顶端的那条。
    Object? anchor;
    double anchorTop = 0;
    double anchorY = double.infinity;
    _tops.forEach((Object id, double top) {
      if (list._slotOf(id) == null) return;
      final double y = _recordedViewport - (top + _corrections) + pixels;
      final bool better =
          anchor == null ||
          (y >= 0
              ? (anchorY < 0 || y < anchorY)
              : (anchorY < 0 && y > anchorY));
      if (!better) return;
      anchor = id;
      anchorTop = top;
      anchorY = y;
    });
    final Object? id = anchor;
    if (id == null) {
      // 整份内容换掉了（换了一场对话 / 换了线程）：从最新一条看起。
      _tops.clear();
      return _moveTo(0);
    }

    final int slot = list._slotOf(id)!;
    int? firstSlot;
    int? lastSlot;
    double firstBottom = 0;
    double lastTop = 0;
    double? top;
    for (final _RenderLatestItem item in list._items) {
      final (double, double)? span = item.span;
      final int? at = list._slotOf(item.id);
      if (span == null || at == null) continue;
      if (at == slot) top = span.$2;
      if (firstSlot == null || at < firstSlot) {
        firstSlot = at;
        firstBottom = span.$1;
      }
      if (lastSlot == null || at > lastSlot) {
        lastSlot = at;
        lastTop = span.$2;
      }
    }
    if (firstSlot == null || lastSlot == null) return false;
    if (top == null) {
      // 一次来的新内容比「画面 + 预建区」还高，那一条没建出来：朝它挪一屏再排。
      if (slot > lastSlot) return lastTop > pixels && _moveTo(lastTop);
      return _moveTo(
        (firstBottom - viewportDimension).clamp(0.0, pixels).toDouble(),
      );
    }
    final double shift =
        (top - anchorTop - _corrections) -
        (viewportDimension - _recordedViewport);
    if (shift.abs() < 0.1) return false;
    return _moveTo((pixels + shift).clamp(0.0, maxScrollExtent).toDouble());
  }

  bool _moveTo(double target) {
    final double delta = target - pixels;
    if (delta.abs() < 0.1) return false;
    correctBy(delta);
    return true;
  }
}

/// 一条：把自己的高度与在列表里的偏移报给 [_LatestScrollPosition]。
class _LatestItem extends SingleChildRenderObjectWidget {
  const _LatestItem({
    required this.id,
    required this.items,
    required super.child,
    super.key,
  });

  final Object id;
  final Set<_RenderLatestItem> items;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLatestItem(id, items);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLatestItem renderObject,
  ) => renderObject.id = id;
}

class _RenderLatestItem extends RenderProxyBox {
  _RenderLatestItem(this.id, this._items);

  Object id;
  final Set<_RenderLatestItem> _items;

  /// 自己记一份高度：视口布局期间框架不许外人读 [size]。
  double _extent = 0;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _items.add(this);
  }

  @override
  void detach() {
    _items.remove(this);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    _extent = size.height;
  }

  /// （下沿, 上沿）离内容底部多远；不在当前布局里（保活桶 / 还没排）时为 null。
  (double, double)? get span {
    RenderObject? node = this;
    while (node != null) {
      final ParentData? data = node.parentData;
      if (data is SliverMultiBoxAdaptorParentData) {
        final double? offset = data.layoutOffset;
        if (data.keptAlive || offset == null) return null;
        return (offset, offset + _extent);
      }
      node = node.parent;
    }
    return null;
  }
}
