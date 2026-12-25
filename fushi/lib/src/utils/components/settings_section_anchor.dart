import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderSliverMultiBoxAdaptor;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeVisibleExtent, fushiRevealBelowFloatingChrome;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 盖在 [target] 所在视口顶上的浮动页头高度：库页浮动工具区下取工具区此刻的
/// 可见下沿（[FushiFloatingChromeVisibleExtent]）；否则取 MediaQuery 顶部
/// padding——独立设置页（SettingsKitScaffold）的页头 + 跳转条叠放在正文上，
/// 让位高度就在这里；上下排形态下 SafeArea 已把它清零。不建立依赖（滚动
/// 回调 / 跳转时调用，不在 build 里）。
double _floatingHeaderOcclusionOf(BuildContext target) {
  final double? chrome = FushiFloatingChromeVisibleExtent.maybeOf(
    target,
  )?.value;
  if (chrome != null) return chrome;
  return target.getInheritedWidgetOfExactType<MediaQuery>()?.data.padding.top ??
      0;
}

/// 把 [target] 滚到视口顶 + [occlusion]（叠放页头的下沿）再隔 [gap] 处。
/// 定位失败（未挂载 / 不在可滚动视图里）返回 false。
bool _revealBelowOcclusion(
  BuildContext target, {
  required double occlusion,
  required Duration duration,
  double gap = 8,
}) {
  final RenderObject? object = target.findRenderObject();
  final ScrollableState? scrollable = Scrollable.maybeOf(target);
  if (object == null || scrollable == null || !object.attached) return false;
  final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
    object,
  );
  if (viewport == null) return false;
  _scrollBelowOcclusion(
    target,
    position: scrollable.position,
    reveal: viewport.getOffsetToReveal(object, 0).offset,
    occlusion: occlusion,
    duration: duration,
    gap: gap,
  );
  return true;
}

/// 让滚动内容里 [reveal] 处落到视口顶 + [occlusion] + [gap]。
void _scrollBelowOcclusion(
  BuildContext context, {
  required ScrollPosition position,
  required double reveal,
  required double occlusion,
  required Duration duration,
  double gap = 8,
}) {
  final double to = (reveal - occlusion - gap).clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
  final Duration gated = fushiMotionDuration(context, duration);
  if (gated == Duration.zero) {
    position.jumpTo(to);
  } else {
    position.animateTo(to, duration: gated, curve: FushiMotion.standard);
  }
}

/// 分组在滚动内容里的位置（[offset] = 顶边的内容坐标，不随滚动变）。
typedef _SectionPlace = ({ScrollableState scrollable, double offset});

/// 懒加载列表滚远后回收掉的分组：分组还在，只是没建出来。
class _UnloadedSection {
  _UnloadedSection({
    required this.id,
    required this.title,
    required this.place,
  });

  final String id;
  final String title;
  final _SectionPlace place;

  ScrollPosition get _position => place.scrollable.position;

  /// 顶边相对视口顶（口径同 [SettingsSectionSpy._topOf]）。
  double get top => place.offset - _position.pixels;

  bool get onScreen => top >= 0 && top < _position.viewportDimension;
}

/// 设置页内的分组锚点登记 + 滚动高亮（scroll spy）。
///
/// 页壳（settings kit 的 SettingsKitScaffold）持有一个 spy 并经
/// [SettingsSectionSpyScope] 下发；页内每个**带标题的分组**（共享组件
/// `AdaptiveSettingsSection` / `SettingsSectionHeader` 在构建时自动包一层
/// [SettingsSectionAnchor]）挂载即登记、卸载即注销。schema 详情页与各手写设置
/// 正文（Anki、同步、互联、存储……）因此不用逐页声明分组表，只要用共享分组组件
/// 就自动出现在分组跳转条里。
///
/// 分组顺序按**真实几何位置**排（不是构建顺序），每帧布局后重算一次。
///
/// 懒加载列表会把滚远的分组回收掉，那不等于分组没了：spy 按最后的位置记着它
/// （[_UnloadedSection]），重新建出来时认回去。只认「已挂载」的话，跳转条会随滚动
/// 出现 / 消失；而它一出现就把正文往下推，刚好卡在加载边缘的分组又被推出去回收，
/// 跳转条再消失——停在那里也会无休止地重排。
///
/// 反过来，切换过渡（[AnimatedSwitcher] 等）里正在淡出的旧内容虽然还挂着，已经不是
/// 页面的内容：不算进分组（[_SettingsSectionAnchorState.leaving]），否则新旧两份的
/// 分组同时在册，跳转条会在过渡期间弹出来又收起。
class SettingsSectionSpy extends ChangeNotifier {
  SettingsSectionSpy({this.activationOffset = 72});

  /// 分组顶边越过视口顶 + 这个偏移即算「当前分组」。
  final double activationOffset;

  final Map<String, _SettingsSectionAnchorState> _anchors =
      <String, _SettingsSectionAnchorState>{};
  final List<_UnloadedSection> _unloaded = <_UnloadedSection>[];
  List<(String, String)> _sections = const <(String, String)>[];
  ScrollController? _controller;
  String? _activeId;
  bool _orderScheduled = false;
  bool _disposed = false;

  /// 当前活跃分组 id（无分组 / 都在视口下方时为 null）。
  String? get activeId => _activeId;

  /// 页内的分组 (id, 标题)，按位置从上到下；含建出来过、又被懒加载列表回收的。
  List<(String, String)> get sections => _sections;

  void attach(ScrollController controller) {
    if (identical(_controller, controller)) return;
    _controller?.removeListener(_recomputeActive);
    _controller = controller..addListener(_recomputeActive);
  }

  void _register(_SettingsSectionAnchorState anchor) {
    _anchors[anchor.id] = anchor;
    _scheduleOrder();
  }

  void _unregister(_SettingsSectionAnchorState anchor) {
    if (identical(_anchors[anchor.id], anchor)) _anchors.remove(anchor.id);
    // 不在懒加载列表里的分组，卸载就是没了。
    if (anchor.place case final _SectionPlace place when anchor.lazy) {
      _unloaded.add(
        _UnloadedSection(
          id: anchor.id,
          title: anchor.widget.title,
          place: place,
        ),
      );
    }
    _scheduleOrder();
  }

  /// 标题变化（运行期文案）也要重排。
  void _touched() => _scheduleOrder();

  void _scheduleOrder() {
    if (_orderScheduled || _disposed) return;
    _orderScheduled = true;
    // 登记发生在 build / mount 期间，此时还没有几何；排到这一帧布局之后再算，
    // 并主动要一帧（静止页面上 addPostFrameCallback 本身不会调度帧）。
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _orderScheduled = false;
      if (_disposed) return;
      _recomputeOrder();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 回收掉、滚动视图还在的分组。
  _UnloadedSection? _unloadedOf(String id) {
    for (final _UnloadedSection s in _unloaded) {
      if (s.id == id && s.place.scrollable.mounted) return s;
    }
    return null;
  }

  double? _topOf(_SettingsSectionAnchorState anchor) {
    if (!anchor.mounted) return null;
    final RenderObject? box = anchor.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final ScrollableState? scrollable = Scrollable.maybeOf(anchor.context);
    final RenderObject? viewport = scrollable?.context.findRenderObject();
    if (viewport is! RenderBox) return null;
    return box.localToGlobal(Offset.zero, ancestor: viewport).dy;
  }

  /// 刚建出来的 [anchor] 是不是之前回收掉的那个分组：同一个滚动视图里标题相同，
  /// 或位置没动（标题带数量，回收期间数量变了）。是就接着用原来的 id。
  void _reclaim(_SettingsSectionAnchorState anchor, _SectionPlace place) {
    double distance(_UnloadedSection s) =>
        (s.place.offset - place.offset).abs();
    final List<_UnloadedSection> here =
        <_UnloadedSection>[
          for (final _UnloadedSection s in _unloaded)
            if (identical(s.place.scrollable, place.scrollable)) s,
        ]..sort(
          (_UnloadedSection a, _UnloadedSection b) =>
              distance(a).compareTo(distance(b)),
        );
    final _UnloadedSection? match =
        here
            .where((_UnloadedSection s) => s.title == anchor.widget.title)
            .firstOrNull ??
        here
            .where((_UnloadedSection s) => distance(s) < activationOffset)
            .firstOrNull;
    if (match == null) return;
    _unloaded.remove(match);
    _anchors.remove(anchor.id);
    anchor.id = match.id;
    _anchors[anchor.id] = anchor;
  }

  void _recomputeOrder() {
    _unloaded.removeWhere((_UnloadedSection s) => !s.place.scrollable.mounted);
    final List<(double, String, String)> placed = <(double, String, String)>[];
    for (final _SettingsSectionAnchorState anchor in _anchors.values.toList()) {
      if (anchor.leaving) continue;
      final double? top = _topOf(anchor);
      if (top == null) continue;
      final ScrollableState scrollable = Scrollable.of(anchor.context);
      final _SectionPlace place = (
        scrollable: scrollable,
        offset: top + scrollable.position.pixels,
      );
      if (anchor.place == null) _reclaim(anchor, place);
      anchor.place = place;
      placed.add((top, anchor.id, anchor.widget.title));
    }
    // 布局之后本该在屏幕上却没建出来：分组真的被删了。
    _unloaded.removeWhere((_UnloadedSection s) => s.onScreen);
    for (final _UnloadedSection s in _unloaded) {
      placed.add((s.top, s.id, s.title));
    }
    placed.sort(
      ((double, String, String) a, (double, String, String) b) =>
          a.$1.compareTo(b.$1),
    );
    final List<(String, String)> next = <(String, String)>[
      for (final (double _, String id, String title) in placed) (id, title),
    ];
    final bool changed =
        next.length != _sections.length ||
        <int>[
          for (int i = 0; i < next.length; i++) i,
        ].any((int i) => next[i] != _sections[i]);
    if (changed) {
      _sections = List<(String, String)>.unmodifiable(next);
      notifyListeners();
    }
    _recomputeActive();
  }

  void _recomputeActive() {
    if (_disposed) return;
    String? active;
    for (final (String id, String _) in _sections) {
      final _SettingsSectionAnchorState? anchor = _anchors[id];
      final _UnloadedSection? unloaded = _unloadedOf(id);
      final double? top = anchor != null ? _topOf(anchor) : unloaded?.top;
      if (top == null) continue;
      // 滚到了回收掉的分组这里：布局完核对它是建出来了还是没了。
      if (unloaded?.onScreen ?? false) _scheduleOrder();
      // 浮动工具区 / 叠放页头盖着视口顶的那一段：「到顶」判据跟着下移。
      final double chrome = _floatingHeaderOcclusionOf(
        anchor?.context ?? unloaded!.place.scrollable.context,
      );
      if (top <= activationOffset + chrome) {
        active = id;
      } else {
        break;
      }
    }
    // 滚到底时最后一个分组可能永远到不了顶，此时把它记为当前。
    final ScrollController? controller = _controller;
    if (controller != null &&
        controller.hasClients &&
        _sections.isNotEmpty &&
        controller.positions.first.pixels > 0 &&
        controller.positions.first.extentAfter < 1) {
      active = _sections.last.$1;
    }
    if (active != _activeId) {
      _activeId = active;
      notifyListeners();
    }
  }

  /// 把分组 [id] 滚到视口顶 / 浮动工具区可见下沿之下（经 [FushiFocusScroll]）；
  /// [duration] 在这里经 fushiMotionDuration 门控（eink / 减弱动态效果下归零）。
  void jumpTo(String id, {required Duration duration}) {
    final _SettingsSectionAnchorState? anchor = _anchors[id];
    if (_unloadedOf(id) case final _UnloadedSection unloaded
        when anchor == null) {
      final BuildContext context = unloaded.place.scrollable.context;
      _scrollBelowOcclusion(
        context,
        position: unloaded.place.scrollable.position,
        reveal: unloaded.place.offset,
        occlusion: _floatingHeaderOcclusionOf(context),
        duration: duration,
      );
      _activeId = id;
      notifyListeners();
      return;
    }
    if (anchor == null || !anchor.mounted) return;
    // 在浮动工具区下：落到工具区可见下沿之下，而不是被胶囊挡住的视口顶。
    // 不在工具区下但页头叠放在正文上（独立设置页）：落到页头下沿之下。
    final double occlusion = _floatingHeaderOcclusionOf(anchor.context);
    final bool revealed =
        fushiRevealBelowFloatingChrome(anchor.context, duration: duration) ||
        (occlusion > 0 &&
            _revealBelowOcclusion(
              anchor.context,
              occlusion: occlusion,
              duration: duration,
            ));
    if (!revealed) {
      FushiFocusScroll.ensureVisible(
        anchor.context,
        alignment: 0,
        duration: fushiMotionDuration(anchor.context, duration),
      );
    }
    _activeId = id;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _controller?.removeListener(_recomputeActive);
    super.dispose();
  }
}

/// 把 [spy] 下发给页内分组组件。
class SettingsSectionSpyScope extends InheritedWidget {
  const SettingsSectionSpyScope({
    required this.spy,
    required super.child,
    super.key,
  });

  final SettingsSectionSpy spy;

  static SettingsSectionSpy? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SettingsSectionSpyScope>()?.spy;

  @override
  bool updateShouldNotify(SettingsSectionSpyScope oldWidget) =>
      !identical(spy, oldWidget.spy);
}

/// 标记「已在某个分组锚点之内」：嵌套的分组（分组卡里的小标题）不再单独登记。
class _SettingsSectionAnchorMarker extends InheritedWidget {
  const _SettingsSectionAnchorMarker({required super.child});

  @override
  bool updateShouldNotify(_SettingsSectionAnchorMarker oldWidget) => false;
}

/// 分组锚点：有 [SettingsSectionSpyScope]、标题非空且不在另一个锚点之内时登记
/// 到 spy；否则原样返回 [child]（不影响任何非设置页的使用）。
class SettingsSectionAnchor extends StatelessWidget {
  const SettingsSectionAnchor({
    required this.title,
    required this.child,
    super.key,
  });

  final String? title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final String? label = title?.trim();
    if (label == null || label.isEmpty) return child;
    final SettingsSectionSpy? spy = SettingsSectionSpyScope.maybeOf(context);
    if (spy == null) return child;
    if (context.getInheritedWidgetOfExactType<_SettingsSectionAnchorMarker>() !=
        null) {
      return child;
    }
    return _SettingsSectionAnchor(spy: spy, title: label, child: child);
  }
}

class _SettingsSectionAnchor extends StatefulWidget {
  const _SettingsSectionAnchor({
    required this.spy,
    required this.title,
    required this.child,
  });

  final SettingsSectionSpy spy;
  final String title;
  final Widget child;

  @override
  State<_SettingsSectionAnchor> createState() => _SettingsSectionAnchorState();
}

class _SettingsSectionAnchorState extends State<_SettingsSectionAnchor> {
  /// 重新建出来的分组沿用回收前的 id（[SettingsSectionSpy._reclaim]）。
  late String id = 'settings-section-${identityHashCode(this)}';

  /// 最近一次布局后的位置；null = 还没布局过。
  _SectionPlace? place;

  /// 在懒加载列表里：滚远了会被回收，卸载不代表分组没了。
  late final bool lazy;

  /// 在一段倒放的过渡里（到 [SettingsSectionSpyScope] 为止）：旧内容正在退场。
  /// 整页路由的退场过渡在 scope 之外，不算。
  bool get leaving {
    if (!mounted) return true;
    bool found = false;
    context.visitAncestorElements((Element element) {
      final Widget ancestor = element.widget;
      if (ancestor is SettingsSectionSpyScope) return false;
      final Listenable? transition = switch (ancestor) {
        FadeTransition(:final Animation<double> opacity) => opacity,
        AnimatedWidget(:final Listenable listenable) => listenable,
        _ => null,
      };
      found =
          transition is Animation<Object?> &&
          transition.status == AnimationStatus.reverse;
      return !found;
    });
    return found;
  }

  @override
  void initState() {
    super.initState();
    lazy =
        context.findAncestorRenderObjectOfType<RenderSliverMultiBoxAdaptor>() !=
        null;
    widget.spy._register(this);
  }

  @override
  void didUpdateWidget(_SettingsSectionAnchor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.spy, widget.spy)) {
      oldWidget.spy._unregister(this);
      widget.spy._register(this);
    } else if (oldWidget.title != widget.title) {
      widget.spy._touched();
    }
  }

  @override
  void dispose() {
    widget.spy._unregister(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SettingsSectionAnchorMarker(child: widget.child);
  }
}
