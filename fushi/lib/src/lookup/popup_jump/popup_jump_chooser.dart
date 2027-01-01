/// 跳转条点开的两张列表：选词典（可打字筛选）、到顶 / 到底。
///
/// 与「弹窗设置」面板一样是推进弹窗所在 Navigator 的 [PopupRoute]，画在弹窗之上；Esc / 系统返回
/// 先关它、不关弹窗（`LookupOverlayNavigator.registerPanel`）。点外面只关列表。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupSurface, FushiSearchField;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

const double _kPanelGap = 8;
const double _kPanelMargin = 8;
const double _kPanelPadding = 8;
const double _kColumnWidth = 176;
const double _kSearchHeight = 48;
const double _kMaxPanelHeight = 460;

typedef PopupJumpPanelBuilder =
    Widget Function(BuildContext context, VoidCallback close);

/// 开着的那张列表；跳转条卸载时列表跟着关。
class PopupJumpChooserHandle {
  _PopupJumpPanelRoute? _route;

  /// 在 [anchor] 旁边（触屏从底部）打开。没有 Navigator 可推的宿主里不做任何事。
  void open({
    required BuildContext anchor,
    required bool touch,
    required Size size,
    required PopupJumpPanelBuilder builder,
  }) {
    if (_route != null) return;
    final NavigatorState? navigator = Navigator.maybeOf(anchor);
    final RenderObject? box = anchor.findRenderObject();
    final RenderObject? host = navigator?.context.findRenderObject();
    if (navigator == null ||
        host == null ||
        box is! RenderBox ||
        !box.hasSize) {
      return;
    }
    final _PopupJumpPanelRoute route = _PopupJumpPanelRoute(
      anchor: MatrixUtils.transformRect(
        box.getTransformTo(host),
        Offset.zero & box.size,
      ),
      touch: touch,
      size: size,
      themes: InheritedTheme.capture(from: anchor, to: navigator.context),
      builder: builder,
    );
    _route = route;
    unawaited(
      navigator.push<void>(route).whenComplete(() {
        if (identical(_route, route)) _route = null;
      }),
    );
  }

  void dispose() {
    final _PopupJumpPanelRoute? route = _route;
    _route = null;
    if (route == null) return;
    // 卸载发生在 build 期间，那时不能改 Navigator。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }
}

class _PopupJumpPanelRoute extends PopupRoute<void> {
  _PopupJumpPanelRoute({
    required this.anchor,
    required this.touch,
    required this.size,
    required this.themes,
    required this.builder,
  });

  final Rect anchor;
  final bool touch;
  final Size size;
  final CapturedThemes themes;
  final PopupJumpPanelBuilder builder;

  @override
  Color? get barrierColor => touch ? Colors.black38 : null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => t.popup_find_close;

  @override
  Duration get transitionDuration =>
      fushiRouteMotionDuration(this, FushiMotion.short);

  @override
  void install() {
    super.install();
    LookupOverlayNavigator.registerPanel(this);
  }

  @override
  void dispose() {
    LookupOverlayNavigator.unregisterPanel(this);
    super.dispose();
  }

  void _close() {
    if (isCurrent) navigator?.pop();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    Builder(
      builder: (BuildContext context) => CustomSingleChildLayout(
        delegate: _PanelLayout(
          anchor: anchor,
          touch: touch,
          size: size,
          inset:
              MediaQuery.paddingOf(context) +
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        ),
        child: RepaintBoundary(
          child: FushiPopupSurface(
            key: const ValueKey<String>('popup-jump-panel'),
            elevation: isEinkTheme(context) ? 0 : 3,
            child: builder(context, _close),
          ),
        ),
      ),
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final Animation<double> curved = CurvedAnimation(
      parent: animation,
      curve: FushiMotion.standard,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: Offset(0, touch ? 0.08 : 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

class _PanelLayout extends SingleChildLayoutDelegate {
  const _PanelLayout({
    required this.anchor,
    required this.touch,
    required this.size,
    required this.inset,
  });

  final Rect anchor;
  final bool touch;
  final Size size;
  final EdgeInsets inset;

  Rect _area(Size screen) =>
      inset.deflateRect(Offset.zero & screen).deflate(_kPanelMargin);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final Rect area = _area(constraints.biggest);
    return BoxConstraints.tightFor(
      width: math.max(
        0,
        math.min(touch ? math.max(size.width, 560.0) : size.width, area.width),
      ),
      height: math.max(0, math.min(size.height, area.height)),
    );
  }

  @override
  Offset getPositionForChild(Size screen, Size child) {
    final Rect area = _area(screen);
    if (touch) {
      return Offset(
        area.left + (area.width - child.width) / 2,
        area.bottom - child.height,
      );
    }
    final double right = anchor.right + _kPanelGap;
    final double left = anchor.left - _kPanelGap - child.width;
    final double x = right + child.width <= area.right
        ? right
        : left >= area.left
        ? left
        : (anchor.center.dx - child.width / 2).clamp(
            area.left,
            math.max(area.left, area.right - child.width),
          );
    final double y = (anchor.center.dy - child.height / 2).clamp(
      area.top,
      math.max(area.top, area.bottom - child.height),
    );
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_PanelLayout oldDelegate) =>
      oldDelegate.anchor != anchor ||
      oldDelegate.touch != touch ||
      oldDelegate.size != size ||
      oldDelegate.inset != inset;
}

double _rowHeight({required bool touch}) => touch ? 48 : 34;

/// 当前词条的全部词典：按词典顺序多列排，顶上打字筛选，打开时当前那本已经在视野里。
///
/// 面板底板用 [FushiPopupSurface]、输入框用 [FushiSearchField]，它们各自分设计系统；行的颜色
/// 走 [FushiRoleColors]。
class PopupJumpDictionaryPanel extends StatefulWidget {
  const PopupJumpDictionaryPanel({
    required this.state,
    required this.touch,
    required this.ends,
    required this.onDictionary,
    required this.onCommand,
    super.key,
  });

  final PopupJumpState state;
  final bool touch;

  /// 末尾带到顶 / 到底。
  final bool ends;
  final ValueChanged<int> onDictionary;
  final ValueChanged<PopupJumpCommand> onCommand;

  static int _columnsFor(int count) => count <= 10
      ? 1
      : count <= 28
      ? 2
      : 3;

  /// 面板想要多大；实际再按屏幕夹。
  static Size sizeFor({
    required int count,
    required bool touch,
    required bool ends,
  }) {
    final int columns = touch
        ? math.min(2, _columnsFor(count))
        : _columnsFor(count);
    final int rows = (count / columns).ceil();
    final double row = _rowHeight(touch: touch);
    return Size(
      math.max(240, columns * _kColumnWidth) + _kPanelPadding * 2,
      math.min(
        _kMaxPanelHeight,
        _kPanelPadding * 2 +
            _kSearchHeight +
            math.max(1, rows) * row +
            (ends ? row + _kPanelPadding : 0),
      ),
    );
  }

  @override
  State<PopupJumpDictionaryPanel> createState() =>
      _PopupJumpDictionaryPanelState();
}

class _PopupJumpDictionaryPanelState extends State<PopupJumpDictionaryPanel> {
  final TextEditingController _filter = TextEditingController();
  final FocusNode _focus = FocusNode();
  ScrollController? _scroll;
  late List<int> _shown = _matching('');

  @override
  void dispose() {
    _filter.dispose();
    _focus.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  List<int> _matching(String query) {
    final String needle = query.trim().toLowerCase();
    return <int>[
      for (int i = 0; i < widget.state.dictionaries.length; i++)
        if (needle.isEmpty ||
            widget.state.dictionaries[i].name.toLowerCase().contains(needle))
          i,
    ];
  }

  void _onFilter(String query) {
    setState(() => _shown = _matching(query));
    final ScrollController? scroll = _scroll;
    if (scroll != null && scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final double row = _rowHeight(touch: widget.touch);
    return Padding(
      padding: const EdgeInsets.all(_kPanelPadding),
      child: Column(
        children: <Widget>[
          SizedBox(
            height: _kSearchHeight,
            child: Align(
              alignment: Alignment.topCenter,
              child: FushiSearchField(
                fieldKey: const ValueKey<String>('popup-jump-filter'),
                controller: _filter,
                focusNode: _focus,
                hintText: t.popup_nav_dictionary_filter,
                // 触屏上先看列表，要筛再点，免得键盘一上来就占掉半屏。
                autofocus: !widget.touch,
                onChanged: _onFilter,
                onClear: () {
                  _filter.clear();
                  _onFilter('');
                },
                onSubmitted: (_) {
                  if (_shown.isNotEmpty) widget.onDictionary(_shown.first);
                },
              ),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints box) {
                final int wanted = PopupJumpDictionaryPanel._columnsFor(
                  widget.state.dictionaries.length,
                );
                final int columns = math.max(
                  1,
                  math.min(wanted, box.maxWidth ~/ (_kColumnWidth - 16)),
                );
                return _grid(columns, row, box.maxHeight);
              },
            ),
          ),
          if (widget.ends) ...<Widget>[
            const SizedBox(height: _kPanelPadding),
            SizedBox(
              height: row,
              child: Row(
                children: <Widget>[
                  for (final PopupJumpCommand command
                      in const <PopupJumpCommand>[
                        PopupJumpCommand.top,
                        PopupJumpCommand.bottom,
                      ])
                    Expanded(
                      child: _EndRow(
                        command: command,
                        enabled: widget.state.can.contains(command),
                        onTap: () => widget.onCommand(command),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _grid(int columns, double row, double viewport) {
    final ScrollController scroll = _scroll ??= ScrollController(
      initialScrollOffset: _offsetOfCurrent(columns, row, viewport),
    );
    return FushiEntranceScope(
      child: GridView.builder(
        controller: scroll,
        primary: false,
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent: row,
        ),
        itemCount: _shown.length,
        itemBuilder: (BuildContext context, int position) {
          final int index = _shown[position];
          final PopupJumpDictionary dictionary =
              widget.state.dictionaries[index];
          final int first = (scroll.initialScrollOffset / row).floor();
          return FushiStaggeredEntrance(
            index: math.max(0, position ~/ columns - first),
            child: _PanelRow(
              key: ValueKey<String>('popup-jump-dictionary-$index'),
              label: dictionary.name,
              current: index == widget.state.dictIndex,
              onScreen: dictionary.onScreen,
              onTap: () => widget.onDictionary(index),
            ),
          );
        },
      ),
    );
  }

  /// 当前那本放在视野中间。
  double _offsetOfCurrent(int columns, double row, double viewport) {
    final int current = math.max(0, widget.state.dictIndex) ~/ columns;
    final int rows = (_shown.length / columns).ceil();
    return (current * row + row / 2 - viewport / 2)
        .clamp(0.0, math.max(0.0, rows * row - viewport))
        .toDouble();
  }
}

/// 到顶 / 到底两行。
class PopupJumpEndsPanel extends StatelessWidget {
  const PopupJumpEndsPanel({
    required this.state,
    required this.touch,
    required this.onCommand,
    super.key,
  });

  final PopupJumpState state;
  final bool touch;
  final ValueChanged<PopupJumpCommand> onCommand;

  static Size sizeFor({required bool touch}) =>
      Size(200, _kPanelPadding * 2 + _rowHeight(touch: touch) * 2);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(_kPanelPadding),
    child: Column(
      children: <Widget>[
        for (final PopupJumpCommand command in const <PopupJumpCommand>[
          PopupJumpCommand.top,
          PopupJumpCommand.bottom,
        ])
          Expanded(
            child: _EndRow(
              command: command,
              enabled: state.can.contains(command),
              onTap: () => onCommand(command),
            ),
          ),
      ],
    ),
  );
}

class _EndRow extends StatelessWidget {
  const _EndRow({
    required this.command,
    required this.enabled,
    required this.onTap,
  });

  final PopupJumpCommand command;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _PanelRow(
    key: ValueKey<String>('popup-jump-panel-${command.wire}'),
    label: command == PopupJumpCommand.top
        ? t.popup_nav_top
        : t.popup_nav_bottom,
    leading: PopupJumpEndGlyph(top: command == PopupJumpCommand.top, size: 18),
    onTap: enabled ? onTap : null,
  );
}

class _PanelRow extends StatelessWidget {
  const _PanelRow({
    required this.label,
    required this.onTap,
    this.current = false,
    this.onScreen = false,
    this.leading,
    super.key,
  });

  final String label;
  final bool current;
  final bool onScreen;
  final Widget? leading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool eink = isEinkTheme(context);
    final Color ink = current ? roles.onAccent : roles.label;
    const BorderRadius radius = FushiM3eShape.smallRadius;
    return Semantics(
      button: true,
      selected: current ? true : null,
      enabled: onTap != null,
      child: FushiPressScale(
        enabled: onTap != null,
        child: Padding(
          padding: const EdgeInsets.all(1),
          child: Material(
            color: current ? roles.accent : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: eink && current
                  ? BorderSide(color: roles.label)
                  : BorderSide.none,
            ),
            child: InkWell(
              borderRadius: radius,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Opacity(
                  opacity: onTap == null ? 0.38 : 1,
                  child: Row(
                    children: <Widget>[
                      if (leading != null) ...<Widget>[
                        IconTheme.merge(
                          data: IconThemeData(color: ink),
                          child: leading!,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: ink,
                                fontWeight: current ? FontWeight.w600 : null,
                              ),
                        ),
                      ),
                      // 正露在屏幕里的那几本。
                      if (onScreen && !current)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: roles.accent,
                            shape: BoxShape.circle,
                          ),
                          child: const SizedBox.square(dimension: 6),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 到顶 / 到底：箭头顶着一条横线。
class PopupJumpEndGlyph extends StatelessWidget {
  const PopupJumpEndGlyph({required this.top, required this.size, super.key});

  final bool top;
  final double size;

  @override
  Widget build(BuildContext context) {
    final Color color =
        IconTheme.of(context).color ?? FushiRoleColors.of(context).label;
    final Widget line = Container(
      width: size * 0.6,
      height: math.max(1.5, size * 0.09),
      color: color,
    );
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Icon(top ? FushiIcons.expandLess : FushiIcons.expandMore, size: size),
          Align(
            alignment: top ? const Alignment(0, -0.6) : const Alignment(0, 0.6),
            child: line,
          ),
        ],
      ),
    );
  }
}
