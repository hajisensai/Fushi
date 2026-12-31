import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

// 搜索的共享层（用户 2026-10-05「搜索框和输入框也统一成 m3e」）。
//
// - [FushiSearchBar]：M3 Expressive search bar——全圆角胶囊、leading 放大镜
//   或返回箭头、trailing 动作 / 头像。在 [FushiSearchField]（形态层：MD3 胶囊、
//   Apple UISearchBar 胶囊、macOS 原生）之上补齐行为层：查询防抖、IME 组字期间
//   不出查询、Esc 清空 / 失焦并归还焦点、聚焦时向两侧舒展（M3E docked bar 的
//   24→12 外边距）。
// - [showFushiSearchView] / [FushiSearchAnchor]：M3E search view——窄屏展开为
//   全屏搜索页、宽屏为挂在搜索栏下的 docked 面板，含最近搜索 / 建议 / 结果分区；
//   展开收起是从搜索栏出发的弹簧容器变换（[_FushiSearchSpringCurve]），减弱动态效果 /
//   墨水屏下退化为淡入淡出。
//
// 规范依据：m3.material.io/components/search（full-screen：container-low 底、
// container-high 56 头部、leading 变返回箭头 + 清空钮；docked：container-high、
// 外边距 24→12 舒展；打开 = 从 bar 出发的 container transform on spatial
// spring，Esc / 返回 / 点外部关闭）；material-components-android Search.md 的
// Expressive contained 样式（bar 在 view 里视觉上延续、bouncy 动效只给
// Expressive 主题）。Apple 设计系统对应 iOS UISearchBar：圆角 10 的
// tertiaryFill 搜索框（按下高亮、不缩放、无水波纹）+ 「取消」；搜索视图直接
// 落在目标位置，表面与内容按 Apple effects 弹簧（临界阻尼）淡入淡出——没有
// 从搜索栏出发的容器变换，也没有弹性过冲。

/// 搜索框 Esc 的处理方式。
enum FushiSearchEscapeBehavior {
  /// 不认领 Esc（交给页面 / 对话框，例如关闭对话框）。
  none,

  /// 有内容时清空并认领；空框时放行给页面（默认：页面级 Esc 语义不变）。
  clear,

  /// 有内容时清空；空框时失焦并把焦点还给之前的焦点（或 [FushiSearchBar.restoreFocusTo]）。
  clearThenUnfocus,
}

/// 查询驱动：监听 [controller]，把「用户确定下来的查询」交给 [onQuery]。
///
/// - IME 组字期间（composing 区间非空）不出查询：日文 / 中文输入法打到一半的
///   假名不会触发搜索，提交（选词 / 回车确认）后才出。
/// - [debounce] 为零时即时过滤，否则停止输入 [debounce] 后才出。
/// - 同一查询不重复出（组字结束但文本未变、程序化重设同值都不触发）。
class FushiSearchQueryDriver {
  FushiSearchQueryDriver({
    required this.controller,
    required this.onQuery,
    this.debounce = Duration.zero,
  }) : _last = controller.text {
    controller.addListener(_onValue);
  }

  final TextEditingController controller;
  final ValueChanged<String> onQuery;
  Duration debounce;
  String _last;
  Timer? _timer;

  /// 最近一次交出去的查询。
  String get lastQuery => _last;

  /// 当前是否在 IME 组字中。
  bool get composing {
    final TextRange range = controller.value.composing;
    return range.isValid && !range.isCollapsed;
  }

  void _onValue() {
    if (composing) {
      // 组字期间作废尚未出发的防抖：那是组字前的旧文本。
      _timer?.cancel();
      return;
    }
    final String text = controller.text;
    if (text == _last) {
      _timer?.cancel();
      return;
    }
    _timer?.cancel();
    if (debounce == Duration.zero) {
      _emit(text);
    } else {
      _timer = Timer(debounce, () => _emit(controller.text));
    }
  }

  void _emit(String text) {
    if (text == _last) return;
    _last = text;
    onQuery(text);
  }

  /// 立即交出当前文本（提交 / 清空时用，跳过防抖）。
  void flush() {
    _timer?.cancel();
    if (composing) return;
    _emit(controller.text);
  }

  void dispose() {
    _timer?.cancel();
    controller.removeListener(_onValue);
  }
}

/// IME 组字中的回车 / Esc 属于输入法（确认候选 / 取消组字），搜索层一律放行。
bool _isComposing(TextEditingController controller) {
  final TextRange range = controller.value.composing;
  return range.isValid && !range.isCollapsed;
}

bool _hasModifier() {
  final HardwareKeyboard k = HardwareKeyboard.instance;
  return k.isControlPressed ||
      k.isShiftPressed ||
      k.isAltPressed ||
      k.isMetaPressed;
}

/// M3 Expressive search bar。
///
/// 形态交给 [FushiSearchField]（两套设计系统 + macOS 原生），这里只加行为：
/// [onQueryChanged] 经 [FushiSearchQueryDriver]（防抖 + IME 组字门），
/// [onSubmitted] 立即交出当前文本，清空钮清空并交出空查询，Esc 见
/// [escapeBehavior]。[controller] / [focusNode] 可由调用方持有，否则自建。
class FushiSearchBar extends StatefulWidget {
  const FushiSearchBar({
    required this.hintText,
    super.key,
    this.controller,
    this.focusNode,
    this.onQueryChanged,
    this.onSubmitted,
    this.onClear,
    this.debounce = Duration.zero,
    this.size = FushiSearchFieldSize.regular,
    this.leading,
    this.onBack,
    this.trailing = const <Widget>[],
    this.avatar,
    this.showClear = true,
    this.escapeBehavior = FushiSearchEscapeBehavior.clear,
    this.restoreFocusTo,
    this.onEscape,
    this.expandOnFocus = false,
    this.autofocus = false,
    this.fieldKey,
    this.clearButtonKey,
    this.focusId,
  });

  final String hintText;
  final TextEditingController? controller;
  final FocusNode? focusNode;

  /// 查询变化（防抖后、组字结束后）。即时过滤用默认零防抖。
  final ValueChanged<String>? onQueryChanged;

  /// 键盘提交（回车 / 软键盘「搜索」）：立即交出当前文本，不等防抖。
  final ValueChanged<String>? onSubmitted;

  /// 清空钮 / Esc 清空之后的额外回调（查询已经以空串交给 [onQueryChanged]）。
  final VoidCallback? onClear;
  final Duration debounce;
  final FushiSearchFieldSize size;

  /// 自定义 leading（替换放大镜）。与 [onBack] 二选一。
  final Widget? leading;

  /// 给了就把 leading 换成返回箭头（M3E：搜索页 / 嵌在顶栏里的搜索栏）。
  final VoidCallback? onBack;

  /// 尾部动作（排在清空 / 输入辅助钮之后）。
  final List<Widget> trailing;

  /// 尾部头像（M3E search bar 的 trailing avatar），排在最后。
  final Widget? avatar;
  final bool showClear;
  final FushiSearchEscapeBehavior escapeBehavior;

  /// [FushiSearchEscapeBehavior.clearThenUnfocus] 失焦后把焦点交给它；为空时
  /// 交还给所在焦点域之前的焦点。
  final FocusNode? restoreFocusTo;

  /// Esc 失焦后的回调（例如收起顶栏里的搜索态）。
  final VoidCallback? onEscape;

  /// 聚焦时左右各舒展 12（M3E docked search bar 的外边距 24→12）。只在搜索栏
  /// 左右有留白可让的布局里打开。
  final bool expandOnFocus;
  final bool autofocus;
  final Key? fieldKey;
  final Key? clearButtonKey;
  final FushiFocusId? focusId;

  @override
  State<FushiSearchBar> createState() => _FushiSearchBarState();
}

class _FushiSearchBarState extends State<FushiSearchBar>
    with StateResourceScope<FushiSearchBar> {
  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;
  late FushiSearchQueryDriver _driver;
  bool _focused = false;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());
  FocusNode get _focusNode =>
      widget.focusNode ??
      (_ownedFocusNode ??= FocusNode(debugLabel: 'fushi-search-bar'));

  @override
  void initState() {
    super.initState();
    _driver = _createDriver();
    listenTo(_focusNode, _onFocus, slot: #focus);
  }

  FushiSearchQueryDriver _createDriver() => FushiSearchQueryDriver(
    controller: _controller,
    debounce: widget.debounce,
    onQuery: (String q) => widget.onQueryChanged?.call(q),
  );

  @override
  void didUpdateWidget(FushiSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _driver.dispose();
      _driver = _createDriver();
    } else {
      _driver.debounce = widget.debounce;
    }
    if (oldWidget.focusNode != widget.focusNode) {
      listenTo(_focusNode, _onFocus, slot: #focus);
    }
  }

  @override
  void dispose() {
    _driver.dispose();
    // 先摘焦点监听，再释放自有对象。
    releaseResources();
    _ownedController?.dispose();
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _onFocus() {
    final bool focused = _focusNode.hasFocus;
    if (focused == _focused) return;
    setState(() => _focused = focused);
  }

  void _submit(String _) {
    _driver.flush();
    widget.onSubmitted?.call(_controller.text);
  }

  void _clear() {
    _controller.clear();
    _driver.flush();
    widget.onClear?.call();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (widget.escapeBehavior == FushiSearchEscapeBehavior.none) {
      return KeyEventResult.ignored;
    }
    if (!_focusNode.hasFocus || _hasModifier()) return KeyEventResult.ignored;
    if (_isComposing(_controller)) return KeyEventResult.ignored;
    if (_controller.text.isNotEmpty) {
      _clear();
      return KeyEventResult.handled;
    }
    if (widget.escapeBehavior != FushiSearchEscapeBehavior.clearThenUnfocus) {
      return KeyEventResult.ignored;
    }
    final FocusNode? restore = widget.restoreFocusTo;
    if (restore != null && restore.canRequestFocus) {
      restore.requestFocus();
    } else {
      _focusNode.unfocus(
        disposition: UnfocusDisposition.previouslyFocusedChild,
      );
    }
    widget.onEscape?.call();
    return KeyEventResult.handled;
  }

  Widget? _leading(BuildContext context) {
    if (widget.leading != null) return widget.leading;
    final VoidCallback? onBack = widget.onBack;
    if (onBack == null) return null;
    final bool large = widget.size.standalone;
    return FushiIconButton(
      icon: FushiIcons.back,
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      size: large ? kFushiSearchFieldLargeIconSize : kFushiSearchFieldIconSize,
      padding: large ? const EdgeInsets.all(12) : const EdgeInsets.all(4),
      onTap: onBack,
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget? avatar = widget.avatar;
    Widget bar = FushiSearchField(
      fieldKey: widget.fieldKey,
      clearButtonKey: widget.clearButtonKey,
      focusId: widget.focusId,
      controller: _controller,
      focusNode: _focusNode,
      hintText: widget.hintText,
      size: widget.size,
      autofocus: widget.autofocus,
      leading: _leading(context),
      trailing: <Widget>[
        ...widget.trailing,
        if (avatar != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, end: 4),
            child: SizedBox.square(
              dimension: 32,
              child: ClipOval(child: avatar),
            ),
          ),
      ],
      // 查询由 [_driver] 统一交出（含组字门与防抖），这里不重复。
      onChanged: (_) {},
      onSubmitted: _submit,
      onClear: widget.showClear ? _clear : null,
    );
    bar = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: bar,
    );
    if (!widget.expandOnFocus) return bar;
    if (usesAppleContentLayer(context)) {
      // iOS 搜索栏聚焦不舒展（M3E docked bar 的 24→12 是 Expressive 语言，
      // 且 release 曲线带回弹）：保持静止态外边距。
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: bar,
      );
    }
    return AnimatedPadding(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: _focused ? FushiMotion.release : FushiMotion.standard,
      padding: EdgeInsets.symmetric(horizontal: _focused ? 0 : 12),
      child: bar,
    );
  }
}

/// 弹簧驱动的曲线：把 [spring] 从 0 到 1 的 [SpringSimulation] 映射到动画的
/// 0..1 时间轴上（时长 = [duration]），末端强制落在 1。阻尼比 < 1 时带一点
/// 过冲回弹——M3 Expressive 的 spatial spring 观感，而 route / 隐式动画仍可
/// 按固定时长驱动。
class _FushiSearchSpringCurve extends Curve {
  _FushiSearchSpringCurve({SpringDescription? spring})
    : _simulation = SpringSimulation(spring ?? fushiSearchViewSpring, 0, 1, 0);

  static const Duration _defaultDuration = Duration(milliseconds: 500);

  final Duration duration = _defaultDuration;
  final SpringSimulation _simulation;

  @override
  double transformInternal(double t) {
    final double seconds = t * duration.inMicroseconds / 1e6;
    return _simulation.x(seconds);
  }
}

/// 搜索视图容器变换的弹簧：M3E「default spatial」刚度、阻尼比 0.8（展开时一点
/// 弹性，对应 contained search view 的 bouncy 动效）。取官方 token
/// [Springs.expressiveDefaultSpatial]。
const SpringDescription fushiSearchViewSpring =
    Springs.expressiveDefaultSpatial;

/// 搜索视图形态。
enum FushiSearchViewMode {
  /// 宽度 < [kFushiSearchViewDockedBreakpoint] 全屏，否则 docked。
  auto,
  fullScreen,
  docked,
}

/// [FushiSearchViewMode.auto] 的分界宽度（M3 compact / medium 窗口分界）。
const double kFushiSearchViewDockedBreakpoint = 600;

/// 解析搜索视图形态。
FushiSearchViewMode resolveFushiSearchViewMode(
  FushiSearchViewMode mode,
  double width,
) {
  if (mode != FushiSearchViewMode.auto) return mode;
  return width < kFushiSearchViewDockedBreakpoint
      ? FushiSearchViewMode.fullScreen
      : FushiSearchViewMode.docked;
}

/// 结果区构建：[query] 非空时调用（为空时显示最近搜索 / 建议）。返回的控件
/// 应自带滚动。
typedef FushiSearchResultsBuilder =
    Widget Function(BuildContext context, String query);

/// 建议构建：按当前查询给出建议词（同步、轻量）。
typedef FushiSearchSuggestionsBuilder = List<String> Function(String query);

/// 打开 M3E 搜索视图。返回用户提交的查询（选中最近搜索 / 建议也算提交）；
/// 关闭（返回、Esc、点外部）返回 null。
///
/// [anchorContext] 给出搜索栏所在的控件（通常是 [FushiSearchAnchor] 自己），
/// 容器变换从它的矩形出发；docked 面板也挂在它下面。为空时从顶部居中出发。
/// 关闭后焦点交还 [returnFocusTo]（为空时由 Navigator 交还给打开前的焦点）。
Future<String?> showFushiSearchView({
  required BuildContext context,
  required String hintText,
  BuildContext? anchorContext,
  String initialQuery = '',
  FushiSearchResultsBuilder? resultsBuilder,
  FushiSearchSuggestionsBuilder? suggestionsBuilder,
  List<String> recentSearches = const <String>[],
  ValueChanged<String>? onRemoveRecent,
  ValueChanged<String>? onQueryChanged,
  ValueChanged<String>? onSubmitted,
  Duration debounce = Duration.zero,
  List<Widget> trailing = const <Widget>[],
  FushiSearchViewMode mode = FushiSearchViewMode.auto,
  FocusNode? returnFocusTo,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  Rect? anchor;
  final RenderObject? box = (anchorContext ?? context).findRenderObject();
  final RenderObject? overlay = navigator.overlay?.context.findRenderObject();
  if (anchorContext != null &&
      box is RenderBox &&
      box.hasSize &&
      overlay is RenderBox) {
    anchor = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  }
  final String? result = await navigator.push<String>(
    _FushiSearchViewRoute(
      appleFade: usesAppleContentLayer(context)
          ? context.fushiMotion.effectsDefault
          : null,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      config: _FushiSearchViewConfig(
        hintText: hintText,
        initialQuery: initialQuery,
        resultsBuilder: resultsBuilder,
        suggestionsBuilder: suggestionsBuilder,
        recentSearches: recentSearches,
        onRemoveRecent: onRemoveRecent,
        onQueryChanged: onQueryChanged,
        onSubmitted: onSubmitted,
        debounce: debounce,
        trailing: trailing,
        mode: mode,
      ),
      anchorRect: anchor,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
  if (returnFocusTo != null && returnFocusTo.canRequestFocus) {
    returnFocusTo.requestFocus();
  }
  return result;
}

class _FushiSearchViewConfig {
  const _FushiSearchViewConfig({
    required this.hintText,
    required this.initialQuery,
    required this.resultsBuilder,
    required this.suggestionsBuilder,
    required this.recentSearches,
    required this.onRemoveRecent,
    required this.onQueryChanged,
    required this.onSubmitted,
    required this.debounce,
    required this.trailing,
    required this.mode,
  });

  final String hintText;
  final String initialQuery;
  final FushiSearchResultsBuilder? resultsBuilder;
  final FushiSearchSuggestionsBuilder? suggestionsBuilder;
  final List<String> recentSearches;
  final ValueChanged<String>? onRemoveRecent;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<String>? onSubmitted;
  final Duration debounce;
  final List<Widget> trailing;
  final FushiSearchViewMode mode;
}

/// MD3 搜索视图从搜索栏展开到全屏的时长（M3 规范的 SearchView 展开节奏）。
const Duration _kSearchViewOpenDuration = Duration(milliseconds: 500);

class _FushiSearchViewRoute extends PopupRoute<String> {
  _FushiSearchViewRoute({
    required this.capturedThemes,
    required this.config,
    required this.anchorRect,
    required this.barrierLabel,
    required this.appleFade,
  });

  /// Apple 设计系统的淡入淡出弹簧（effects，临界阻尼）；null = MD3 容器变换。
  final FushiSpringSpec? appleFade;

  final CapturedThemes capturedThemes;
  final _FushiSearchViewConfig config;
  final Rect? anchorRect;

  @override
  final String? barrierLabel;

  @override
  bool get barrierDismissible => true;

  @override
  Color? get barrierColor => null;

  @override
  Duration get transitionDuration => fushiRouteMotionDuration(
    this,
    appleFade?.duration ?? _kSearchViewOpenDuration,
  );

  @override
  Duration get reverseTransitionDuration => fushiRouteMotionDuration(
    this,
    appleFade?.duration ?? FushiMotion.longReverse,
  );

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return capturedThemes.wrap(
      _FushiSearchViewFrame(
        animation: animation,
        anchorRect: anchorRect,
        config: config,
        appleFade: appleFade,
      ),
    );
  }
}

/// 容器变换外框：表面矩形从搜索栏插值到目标（全屏 / docked），圆角从胶囊
/// 插值到目标圆角，内容在后半程淡入；关闭时反向。Apple（[appleFade] 非空）
/// 不做容器变换：表面直接落在目标矩形，整体按 effects 弹簧淡入淡出。
class _FushiSearchViewFrame extends StatefulWidget {
  const _FushiSearchViewFrame({
    required this.animation,
    required this.anchorRect,
    required this.config,
    required this.appleFade,
  });

  final Animation<double> animation;
  final Rect? anchorRect;
  final _FushiSearchViewConfig config;
  final FushiSpringSpec? appleFade;

  @override
  State<_FushiSearchViewFrame> createState() => _FushiSearchViewFrameState();
}

class _FushiSearchViewFrameState extends State<_FushiSearchViewFrame> {
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: widget.animation,
    curve: _FushiSearchSpringCurve(),
    reverseCurve: FushiMotion.exit,
  );

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  static const double _dockedMaxHeight = 520;
  static const double _dockedMinWidth = 360;
  static const double _dockedMaxWidth = 720;

  Rect _dockedTarget(Rect anchor, Size screen) {
    double width = (anchor.width + 24).clamp(_dockedMinWidth, _dockedMaxWidth);
    width = width.clamp(0, screen.width - 16);
    double left = anchor.center.dx - width / 2;
    left = left.clamp(8, screen.width - width - 8);
    final double top = anchor.top;
    final double maxHeight = (screen.height - top - 16).clamp(
      120,
      _dockedMaxHeight,
    );
    return Rect.fromLTWH(left, top, width, maxHeight);
  }

  @override
  Widget build(BuildContext context) {
    final bool motion = fushiMotionEnabled(context);
    final bool apple = usesAppleContentLayer(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size screen = constraints.biggest;
        final FushiSearchViewMode mode = resolveFushiSearchViewMode(
          widget.config.mode,
          screen.width,
        );
        final bool full = mode == FushiSearchViewMode.fullScreen;
        final double barHeight = apple
            ? (isGlassDesign(context) ? 36 : 40)
            : kFushiSearchFieldLargeHeight;
        final Rect anchor =
            widget.anchorRect ??
            Rect.fromCenter(
              center: Offset(
                screen.width / 2,
                MediaQuery.paddingOf(context).top + 8 + barHeight / 2,
              ),
              width: (screen.width - 32).clamp(0, _dockedMaxWidth),
              height: barHeight,
            );
        final Rect target = full
            ? Offset.zero & screen
            : _dockedTarget(anchor, screen);
        final double targetRadius = full ? 0 : (apple ? 14 : 28);
        final Color surface = apple
            ? appleColorsOf(context).secondaryGroupedBackground
            : (full ? cs.surfaceContainerLow : cs.surfaceContainerHigh);
        final Widget body = _FushiSearchViewBody(
          config: widget.config,
          fullScreen: full,
        );
        return AnimatedBuilder(
          animation: _curve,
          child: body,
          builder: (BuildContext context, Widget? child) {
            final double raw = widget.animation.value;
            final FushiSpringSpec? appleFade = widget.appleFade;
            // Apple：无容器变换（矩形 / 圆角恒为目标值），表面与内容同步淡入。
            final double t = appleFade != null || !motion ? 1 : _curve.value;
            final Rect rect = Rect.lerp(anchor, target, t)!;
            final double radius = lerpDouble(
              anchor.height / 2,
              targetRadius,
              t.clamp(0.0, 1.0),
            )!.clamp(0.0, double.infinity);
            final double appleOpacity = appleFade == null
                ? 1
                : appleFade.curve.transform(raw).clamp(0.0, 1.0);
            final double contentOpacity = appleFade != null
                ? 1
                : (motion ? const Interval(0.3, 1).transform(raw) : 1);
            final double surfaceOpacity = appleFade != null
                ? appleOpacity
                : (motion ? 1 : raw);
            return Stack(
              children: <Widget>[
                Positioned.fromRect(
                  rect: rect,
                  child: Opacity(
                    opacity: surfaceOpacity,
                    child: Material(
                      color: surface,
                      elevation: full ? 0 : 3,
                      shadowColor: cs.shadow,
                      surfaceTintColor: Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(radius),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Opacity(
                        opacity: contentOpacity,
                        child: OverflowBox(
                          alignment: Alignment.topLeft,
                          minWidth: target.width,
                          maxWidth: target.width,
                          minHeight: target.height,
                          maxHeight: target.height,
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _FushiSearchViewBody extends StatefulWidget {
  const _FushiSearchViewBody({required this.config, required this.fullScreen});

  final _FushiSearchViewConfig config;
  final bool fullScreen;

  @override
  State<_FushiSearchViewBody> createState() => _FushiSearchViewBodyState();
}

class _FushiSearchViewBodyState extends State<_FushiSearchViewBody> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.config.initialQuery,
  );
  final FocusNode _focusNode = FocusNode(debugLabel: 'fushi-search-view');
  late final FushiSearchQueryDriver _driver;
  late String _query = widget.config.initialQuery;
  late final List<String> _recent = List<String>.of(
    widget.config.recentSearches,
  );

  @override
  void initState() {
    super.initState();
    _driver = FushiSearchQueryDriver(
      controller: _controller,
      debounce: widget.config.debounce,
      onQuery: _onQuery,
    );
  }

  @override
  void dispose() {
    _driver.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQuery(String query) {
    setState(() => _query = query);
    widget.config.onQueryChanged?.call(query);
  }

  void _submit(String text) {
    _driver.flush();
    final String query = text.trim();
    if (query.isEmpty) return;
    widget.config.onSubmitted?.call(query);
    Navigator.of(context).pop(query);
  }

  void _clear() {
    _controller.clear();
    _driver.flush();
    _focusNode.requestFocus();
  }

  void _close() => Navigator.of(context).maybePop();

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape || _hasModifier()) {
      return KeyEventResult.ignored;
    }
    if (_isComposing(_controller)) return KeyEventResult.ignored;
    _close();
    return KeyEventResult.handled;
  }

  void _removeRecent(String entry) {
    setState(() => _recent.remove(entry));
    widget.config.onRemoveRecent?.call(entry);
  }

  Widget _buildHeader(BuildContext context) {
    final bool apple = usesAppleContentLayer(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    if (apple) {
      // iOS UISearchBar：搜索胶囊 + 「取消」。
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (BuildContext context, TextEditingValue value, _) {
                  return FushiTextFieldControl(
                    controller: _controller,
                    focusNode: _focusNode,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: widget.config.hintText,
                      prefixIcon: const FushiIcon(
                        FushiIcons.search,
                        size: kFushiSearchFieldIconSize,
                      ),
                      suffixIcon: value.text.isEmpty
                          ? null
                          : FushiIconButton(
                              icon: FushiIcons.cancel,
                              tooltip: t.clear,
                              size: kFushiSearchFieldIconSize,
                              padding: const EdgeInsets.all(4),
                              onTap: _clear,
                            ),
                    ),
                    onSubmitted: _submit,
                  );
                },
              ),
            ),
            ...widget.config.trailing,
            FushiTextButton(onPressed: _close, child: Text(t.cancel)),
          ],
        ),
      );
    }
    final TextStyle text = (theme.textTheme.bodyLarge ?? const TextStyle())
        .copyWith(
          color: cs.onSurface,
          height: 1.25,
          leadingDistribution: TextLeadingDistribution.even,
        );
    return Container(
      constraints: const BoxConstraints(
        minHeight: kFushiSearchFieldLargeHeight,
      ),
      color: widget.fullScreen ? cs.surfaceContainerHigh : null,
      padding: const EdgeInsetsDirectional.only(start: 4, end: 4),
      child: Row(
        children: <Widget>[
          FushiIconButton(
            icon: FushiIcons.back,
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            size: kFushiSearchFieldLargeIconSize,
            padding: const EdgeInsets.all(12),
            onTap: _close,
          ),
          Expanded(
            child: FushiTextFieldControl(
              controller: _controller,
              focusNode: _focusNode,
              autofocus: true,
              style: text,
              textAlignVertical: TextAlignVertical.center,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: widget.config.hintText,
                hintStyle: text.copyWith(color: cs.onSurfaceVariant),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              ),
              onSubmitted: _submit,
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _controller,
            builder: (BuildContext context, TextEditingValue value, _) {
              return AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                transitionBuilder: (Widget child, Animation<double> a) =>
                    ScaleTransition(
                      scale: a,
                      child: FadeTransition(opacity: a, child: child),
                    ),
                child: value.text.isEmpty
                    ? const SizedBox.shrink()
                    : FushiIconButton(
                        key: const ValueKey<String>('fushi-search-view-clear'),
                        icon: FushiIcons.close,
                        tooltip: t.clear,
                        size: kFushiSearchFieldLargeIconSize,
                        padding: const EdgeInsets.all(12),
                        onTap: _clear,
                      ),
              );
            },
          ),
          ...widget.config.trailing,
        ],
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String text,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return FushiListItem(
      leading: FushiIcon(icon),
      title: Text(text),
      trailing: trailing,
      onTap: onTap,
    );
  }

  void _pick(String entry) {
    _controller.value = TextEditingValue(
      text: entry,
      selection: TextSelection.collapsed(offset: entry.length),
    );
    _submit(entry);
  }

  Widget _buildDefaultSections(BuildContext context) {
    final List<String> suggestions =
        widget.config.suggestionsBuilder?.call(_query) ?? const <String>[];
    final bool showRecent = _query.isEmpty && _recent.isNotEmpty;
    if (!showRecent && suggestions.isEmpty) {
      final FushiSearchResultsBuilder? results = widget.config.resultsBuilder;
      return results == null ? const SizedBox.shrink() : results(context, '');
    }
    final List<Widget> children = <Widget>[
      if (showRecent) ...<Widget>[
        FushiSectionTitle.group(t.search_view_recent_title),
        for (final String entry in _recent)
          _row(
            icon: FushiIcons.history,
            text: entry,
            onTap: () => _pick(entry),
            trailing: widget.config.onRemoveRecent == null
                ? null
                : FushiIconButton(
                    icon: FushiIcons.close,
                    tooltip: t.search_view_recent_remove,
                    size: 18,
                    onTap: () => _removeRecent(entry),
                  ),
          ),
      ],
      if (suggestions.isNotEmpty) ...<Widget>[
        FushiSectionTitle.group(t.search_view_suggestions_title),
        for (final String entry in suggestions)
          _row(icon: FushiIcons.search, text: entry, onTap: () => _pick(entry)),
      ],
    ];
    return FushiEntranceScope(
      replayKey: _query.isEmpty,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: children.length,
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) => children[index],
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final FushiSearchResultsBuilder? results = widget.config.resultsBuilder;
    if (_query.isEmpty || results == null) {
      return _buildDefaultSections(context);
    }
    return results(context, _query);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget header = _buildHeader(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.fullScreen)
            ColoredBox(
              color: usesAppleContentLayer(context)
                  ? Colors.transparent
                  : Theme.of(context).colorScheme.surfaceContainerHigh,
              child: SafeArea(bottom: false, child: header),
            )
          else
            header,
          Divider(height: 1, thickness: 1, color: tokens.surfaces.outline),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: _buildContent(context),
            ),
          ),
        ],
      ),
    );
  }
}

/// 打开 [showFushiSearchView] 的搜索栏（M3E SearchAnchor）：静止时是一枚
/// 胶囊（放大镜 + 当前查询或占位 + 尾部动作），点按 / 回车展开搜索视图，
/// 容器变换从这枚胶囊出发；收起后焦点回到它。
class FushiSearchAnchor extends StatefulWidget {
  const FushiSearchAnchor({
    required this.hintText,
    super.key,
    this.query = '',
    this.resultsBuilder,
    this.suggestionsBuilder,
    this.recentSearches = const <String>[],
    this.onRemoveRecent,
    this.onQueryChanged,
    this.onSubmitted,
    this.debounce = Duration.zero,
    this.size = FushiSearchFieldSize.large,
    this.trailing = const <Widget>[],
    this.avatar,
    this.mode = FushiSearchViewMode.auto,
  });

  final String hintText;

  /// 当前查询（显示在胶囊里，并作为展开时的初始文本）。
  final String query;
  final FushiSearchResultsBuilder? resultsBuilder;
  final FushiSearchSuggestionsBuilder? suggestionsBuilder;
  final List<String> recentSearches;
  final ValueChanged<String>? onRemoveRecent;
  final ValueChanged<String>? onQueryChanged;
  final ValueChanged<String>? onSubmitted;
  final Duration debounce;
  final FushiSearchFieldSize size;
  final List<Widget> trailing;
  final Widget? avatar;
  final FushiSearchViewMode mode;

  @override
  State<FushiSearchAnchor> createState() => _FushiSearchAnchorState();
}

class _FushiSearchAnchorState extends State<FushiSearchAnchor> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'fushi-search-anchor');
  bool _open = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _openView() async {
    if (_open) return;
    setState(() => _open = true);
    await showFushiSearchView(
      context: context,
      anchorContext: context,
      hintText: widget.hintText,
      initialQuery: widget.query,
      resultsBuilder: widget.resultsBuilder,
      suggestionsBuilder: widget.suggestionsBuilder,
      recentSearches: widget.recentSearches,
      onRemoveRecent: widget.onRemoveRecent,
      onQueryChanged: widget.onQueryChanged,
      onSubmitted: widget.onSubmitted,
      debounce: widget.debounce,
      mode: widget.mode,
      returnFocusTo: _focusNode,
    );
    if (mounted) setState(() => _open = false);
  }

  @override
  Widget build(BuildContext context) {
    // 展开期间把胶囊藏起来：容器变换的表面从这里「长」出去（Apple 在原位淡入），
    // 原位留空。
    return Opacity(
      opacity: _open ? 0 : 1,
      child: FushiSearchEntryButton(
        hintText: widget.hintText,
        query: widget.query,
        onPressed: _openView,
        focusNode: _focusNode,
        size: widget.size,
        trailing: widget.trailing,
        avatar: widget.avatar,
      ),
    );
  }
}

/// 长得像搜索栏的按钮：放大镜 + 占位（或当前查询）+ 尾部动作，点按 / 回车去真正
/// 能输入的地方（[FushiSearchAnchor] 的搜索视图、音乐的二级搜索页）。自己不接输入。
///
/// - [FushiSearchFieldSize.page]（浏览页 / 在线区的页内搜索框）：Fushi 与墨水屏是
///   高 48、圆角 14 的描边框，Apple 是大标题下的独立搜索胶囊；
/// - 其余档：墨水屏是 M3E 全圆角胶囊，Fushi / Apple 是圆角 10 的实色框。
class FushiSearchEntryButton extends StatelessWidget {
  const FushiSearchEntryButton({
    required this.hintText,
    required this.onPressed,
    super.key,
    this.query = '',
    this.focusNode,
    this.size = FushiSearchFieldSize.large,
    this.trailing = const <Widget>[],
    this.avatar,
  });

  final String hintText;
  final VoidCallback onPressed;

  /// 当前查询；空 = 显示 [hintText]。
  final String query;
  final FocusNode? focusNode;
  final FushiSearchFieldSize size;
  final List<Widget> trailing;
  final Widget? avatar;

  /// 这一处的外观。与同档的 [FushiSearchField] 同尺寸同底色，两者并排或先后出现
  /// 时看着是同一个搜索框。
  _FushiSearchEntryLook _look(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool glass = isGlassDesign(context);
    if (size.inPage) {
      if (glass) {
        final double macScale = fushiAppleMacScale(context);
        final bool desktop = FushiAppleMetrics.of(context).desktop;
        final double height = desktop
            ? 28 * macScale
            : kFushiAppleSearchBarHeight;
        return (
          height: height,
          shape: const StadiumBorder(),
          fill: appleColorsOf(context).tertiaryFill,
          hint: appleColorsOf(context).secondaryLabel,
          icon: CupertinoIcons.search,
          iconSize: desktop ? 14 * macScale : kFushiAppleSearchBarIconSize,
          start: desktop ? 8 * macScale : kFushiAppleSearchBarHorizontalPadding,
          gap: desktop ? 6 * macScale : kFushiAppleSearchBarIconGap,
          end: 4,
        );
      }
      final bool eink = isEinkTheme(context);
      final ({double height, double radius}) geometry = size.md3Geometry;
      return (
        height: geometry.height,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(geometry.radius),
          side: BorderSide(color: eink ? cs.onSurface : cs.outlineVariant),
        ),
        fill: eink ? cs.surface : FushiDesignTokens.of(context).surfaces.card,
        hint: cs.onSurfaceVariant,
        icon: FushiIcons.search,
        iconSize: kFushiSearchFieldLargeIconSize,
        start: 16,
        gap: 12,
        end: 8,
      );
    }
    if (usesAppleContentLayer(context)) {
      return (
        // Fushi 设计的工具条控件都是 40 高（与 [FushiTextFieldControl] 的搜索框
        // 同口径）。
        height: glass ? 36 : 40,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(10)),
        ),
        fill: appleColorsOf(context).tertiaryFill,
        hint: appleColorsOf(context).secondaryLabel,
        icon: FushiIcons.search,
        iconSize: kFushiSearchFieldIconSize,
        start: 12,
        gap: 8,
        end: 4,
      );
    }
    final bool large = size == FushiSearchFieldSize.large;
    return (
      height: large ? kFushiSearchFieldLargeHeight : kFushiSearchFieldHeight,
      shape: const StadiumBorder(),
      fill: cs.surfaceContainerHigh,
      hint: cs.onSurfaceVariant,
      icon: FushiIcons.search,
      iconSize: large
          ? kFushiSearchFieldLargeIconSize
          : kFushiSearchFieldIconSize,
      start: large ? 16 : 12,
      gap: large ? 12 : 8,
      end: large ? 8 : 4,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final _FushiSearchEntryLook look = _look(context);
    final bool roomy =
        size.inPage ||
        (size == FushiSearchFieldSize.large && !usesAppleContentLayer(context));
    final bool hasQuery = query.isNotEmpty;
    final TextStyle text =
        ((roomy ? theme.textTheme.bodyLarge : theme.textTheme.bodyMedium) ??
                const TextStyle())
            .copyWith(
              color: hasQuery ? cs.onSurface : look.hint,
              height: 1.25,
              leadingDistribution: TextLeadingDistribution.even,
            );
    final Widget? avatar = this.avatar;
    final Widget content = SizedBox(
      // 大字号下跟着字高长，不裁字（与 [FushiSearchField] 同一算法）。
      height: math.max(look.height, textLineHeight(context, text) + 12),
      child: Row(
        children: <Widget>[
          SizedBox(width: look.start),
          FushiIcon(look.icon, size: look.iconSize, color: look.hint),
          SizedBox(width: look.gap),
          Expanded(
            child: Text(
              hasQuery ? query : hintText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text,
            ),
          ),
          ...trailing,
          if (avatar != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: SizedBox.square(
                dimension: 32,
                child: ClipOval(child: avatar),
              ),
            ),
          SizedBox(width: look.end),
        ],
      ),
    );
    if (isGlassDesign(context) ||
        (!size.inPage && usesAppleContentLayer(context))) {
      // iOS 搜索框（UISearchTextField）：tertiaryFill 实色框；按下叠一层高亮
      // （[FushiPlainButton] 的有底形态），不缩放、无水波纹。
      return FushiPlainButton(
        focusNode: focusNode,
        onPressed: onPressed,
        fill: look.fill,
        borderRadius: size.inPage
            ? BorderRadius.circular(look.height)
            : const BorderRadius.all(Radius.circular(10)),
        semanticLabel: hintText,
        child: content,
      );
    }
    return FushiPressScale(
      child: Material(
        color: look.fill,
        shape: look.shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: focusNode,
          onTap: onPressed,
          hoverColor: cs.onSurface.withValues(
            alpha: kFushiFieldHoverStateOpacity,
          ),
          focusColor: cs.onSurface.withValues(alpha: 0.10),
          child: Semantics(
            button: true,
            label: hintText,
            excludeSemantics: trailing.isEmpty && avatar == null,
            child: content,
          ),
        ),
      ),
    );
  }
}

typedef _FushiSearchEntryLook = ({
  double height,
  ShapeBorder shape,
  Color fill,
  Color hint,
  IconData icon,
  double iconSize,
  double start,
  double gap,
  double end,
});
