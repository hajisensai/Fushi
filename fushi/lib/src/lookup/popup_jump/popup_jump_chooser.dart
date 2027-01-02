/// 跳转条点开的列表：词典与词条（同一个面板里切换，多了可打字筛选）、到顶 / 到底。
///
/// 与「弹窗设置」面板一样是推进弹窗所在 Navigator 的 [PopupRoute]，画在弹窗之上；Esc / 系统返回
/// 先关它、不关弹窗（`LookupOverlayNavigator.registerPanel`）。点外面只关列表。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/lookup_overlay_navigator.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_bar.dart'
    show popupJumpText;
import 'package:fushi/src/lookup/popup_jump/popup_jump_geometry.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveSegmentedButton;
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupSurface, FushiSearchField;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

const double _kPanelGap = 8;
const double _kPanelMargin = 8;
const double _kPanelPadding = 8;
const double _kColumnWidth = 176;
const double _kSearchHeight = 48;
const double _kMaxPanelHeight = 460;
const double _kHeaderHeight = 48;
const double _kMinPanelWidth = 300;

/// 多到这个数才给筛选框。
const int _kFilterFrom = 9;

enum PopupJumpList { dictionaries, entries }

typedef PopupJumpPanelBuilder =
    Widget Function(BuildContext context, VoidCallback close);

/// 开着的那张列表；跳转条卸载时列表跟着关。
class PopupJumpChooserHandle {
  _PopupJumpPanelRoute? _route;

  /// 在 [anchor] 旁边打开，返回开没开成：没有 Navigator 可推的宿主里不做任何事。
  bool open({
    required BuildContext anchor,
    required PopupJumpSide side,
    required PopupJumpPanelBuilder builder,
    VoidCallback? onClosed,
  }) {
    if (_route != null) return false;
    final NavigatorState? navigator = Navigator.maybeOf(anchor);
    final RenderObject? box = anchor.findRenderObject();
    final RenderObject? host = navigator?.context.findRenderObject();
    if (navigator == null ||
        host == null ||
        box is! RenderBox ||
        !box.hasSize) {
      return false;
    }
    final _PopupJumpPanelRoute route = _PopupJumpPanelRoute(
      anchor: MatrixUtils.transformRect(
        box.getTransformTo(host),
        Offset.zero & box.size,
      ),
      side: side,
      themes: InheritedTheme.capture(from: anchor, to: navigator.context),
      builder: builder,
    );
    _route = route;
    unawaited(
      navigator.push<void>(route).whenComplete(() {
        if (identical(_route, route)) _route = null;
        onClosed?.call();
      }),
    );
    return true;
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
    required this.side,
    required this.themes,
    required this.builder,
  });

  final Rect anchor;
  final PopupJumpSide side;
  final CapturedThemes themes;
  final PopupJumpPanelBuilder builder;

  @override
  Color? get barrierColor => null;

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
          side: side,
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
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

/// 列表贴着跳转条开、不挡住它：先放背着卡片的外侧，放不下就盖在卡片上。面板自己报想要多大。
class _PanelLayout extends SingleChildLayoutDelegate {
  const _PanelLayout({
    required this.anchor,
    required this.side,
    required this.inset,
  });

  final Rect anchor;
  final PopupJumpSide side;
  final EdgeInsets inset;

  Rect _area(Size screen) =>
      inset.deflateRect(Offset.zero & screen).deflate(_kPanelMargin);

  /// 跳转条前（左 / 上）后（右 / 下）各有多少地方。
  ({double before, double after}) _room(Rect area) => side.vertical
      ? (
          before: math.min(anchor.left - _kPanelGap, area.right) - area.left,
          after: area.right - math.max(anchor.right + _kPanelGap, area.left),
        )
      : (
          before: math.min(anchor.top - _kPanelGap, area.bottom) - area.top,
          after: area.bottom - math.max(anchor.bottom + _kPanelGap, area.top),
        );

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final Rect area = _area(constraints.biggest);
    final ({double before, double after}) room = _room(area);
    final double most = math.max(0, math.max(room.before, room.after));
    return side.vertical
        ? BoxConstraints(maxWidth: most, maxHeight: math.max(0, area.height))
        : BoxConstraints(maxWidth: math.max(0, area.width), maxHeight: most);
  }

  @override
  Offset getPositionForChild(Size screen, Size child) {
    final Rect area = _area(screen);
    final ({double before, double after}) room = _room(area);
    final double wanted = side.vertical ? child.width : child.height;
    final bool outerIsAfter =
        side == PopupJumpSide.right || side == PopupJumpSide.below;
    final bool after = outerIsAfter
        ? room.after >= wanted
        : room.before < wanted;
    double within(double value, double low, double high) =>
        value.clamp(low, math.max(low, high)).toDouble();
    if (side.vertical) {
      return Offset(
        after
            ? math.max(anchor.right + _kPanelGap, area.left)
            : math.min(anchor.left - _kPanelGap, area.right) - child.width,
        within(
          anchor.center.dy - child.height / 2,
          area.top,
          area.bottom - child.height,
        ),
      );
    }
    return Offset(
      within(
        anchor.center.dx - child.width / 2,
        area.left,
        area.right - child.width,
      ),
      after
          ? math.max(anchor.bottom + _kPanelGap, area.top)
          : math.min(anchor.top - _kPanelGap, area.bottom) - child.height,
    );
  }

  @override
  bool shouldRelayout(_PanelLayout oldDelegate) =>
      oldDelegate.anchor != anchor ||
      oldDelegate.side != side ||
      oldDelegate.inset != inset;
}

double _rowHeight({required bool touch}) => touch ? 48 : 34;

int _columnsFor(int count) => count <= 10
    ? 1
    : count <= 28
    ? 2
    : 3;

/// 词典列表与词条列表：顶上切换，右边到顶 / 到底；词典按顺序多列排，词条一行一个（词、读音、几本
/// 词典收了它、第一条释义）。打开时当前那一项已经在视野里。
///
/// 面板底板用 [FushiPopupSurface]、输入框用 [FushiSearchField]、切换用 [adaptiveSegmentedButton]，
/// 它们各自分设计系统；行的颜色走 [FushiRoleColors]。
class PopupJumpListPanel extends StatefulWidget {
  const PopupJumpListPanel({
    required this.state,
    required this.touch,
    required this.ends,
    required this.lists,
    required this.initial,
    required this.loadEntries,
    required this.onDictionary,
    required this.onEntry,
    required this.onCommand,
    super.key,
  });

  final PopupJumpState state;
  final bool touch;

  /// 带到顶 / 到底。
  final bool ends;

  /// 能切换的几张；只有一张时顶上写它的名字。
  final List<PopupJumpList> lists;
  final PopupJumpList initial;
  final Future<List<PopupJumpEntry>> Function() loadEntries;
  final ValueChanged<int> onDictionary;
  final ValueChanged<int> onEntry;
  final ValueChanged<PopupJumpCommand> onCommand;

  @override
  State<PopupJumpListPanel> createState() => _PopupJumpListPanelState();
}

class _PopupJumpListPanelState extends State<PopupJumpListPanel> {
  final TextEditingController _filter = TextEditingController();
  final FocusNode _focus = FocusNode();
  late PopupJumpList _list = widget.initial;

  /// null = 还没取回来。
  List<PopupJumpEntry>? _entries;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (_list == PopupJumpList.entries) unawaited(_load());
  }

  @override
  void dispose() {
    _filter.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_entries != null || _loading) return;
    _loading = true;
    final List<PopupJumpEntry> entries = await widget.loadEntries();
    _loading = false;
    if (mounted) setState(() => _entries = entries);
  }

  void _show(PopupJumpList list) {
    if (list == _list) return;
    setState(() {
      _list = list;
      _filter.clear();
    });
    if (list == PopupJumpList.entries) unawaited(_load());
  }

  bool get _dictionaries => _list == PopupJumpList.dictionaries;

  int get _count => _dictionaries
      ? widget.state.dictionaries.length
      : widget.state.entryTotal;

  int get _current =>
      _dictionaries ? widget.state.dictIndex : widget.state.entryIndex;

  List<int> _shown() {
    final String needle = _filter.text.trim().toLowerCase();
    final List<String> texts = _dictionaries
        ? <String>[
            for (final PopupJumpDictionary d in widget.state.dictionaries)
              d.name,
          ]
        : <String>[
            for (final PopupJumpEntry e in _entries ?? const <PopupJumpEntry>[])
              '${e.term}\n${e.reading}\n${e.gloss}',
          ];
    return <int>[
      for (int i = 0; i < texts.length; i++)
        if (needle.isEmpty || texts[i].toLowerCase().contains(needle)) i,
    ];
  }

  void _pick(int index) =>
      _dictionaries ? widget.onDictionary(index) : widget.onEntry(index);

  String _name(PopupJumpList list) => list == PopupJumpList.dictionaries
      ? t.popup_nav_caption_dictionary
      : t.popup_nav_caption_entry;

  Widget _header() => SizedBox(
    height: _kHeaderHeight,
    child: Row(
      children: <Widget>[
        Expanded(
          child: widget.lists.length > 1
              ? adaptiveSegmentedButton<PopupJumpList>(
                  context: context,
                  tonal: true,
                  segments: <ButtonSegment<PopupJumpList>>[
                    for (final PopupJumpList list in widget.lists)
                      ButtonSegment<PopupJumpList>(
                        value: list,
                        label: Text(
                          '${_name(list)} '
                          '${list == PopupJumpList.dictionaries ? widget.state.dictTotal : widget.state.entryTotal}',
                          key: ValueKey<String>('popup-jump-list-${list.name}'),
                          maxLines: 1,
                        ),
                      ),
                  ],
                  selected: <PopupJumpList>{_list},
                  onSelectionChanged: (Set<PopupJumpList> next) =>
                      _show(next.single),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    _dictionaries
                        ? t.popup_nav_choose_dictionary
                        : t.popup_nav_choose_entry,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.fushiType.titleSmall,
                  ),
                ),
        ),
        if (widget.ends) ...<Widget>[
          const SizedBox(width: 4),
          for (final PopupJumpCommand command in const <PopupJumpCommand>[
            PopupJumpCommand.top,
            PopupJumpCommand.bottom,
          ])
            _EndButton(
              command: command,
              width: widget.touch ? 48 : 36,
              enabled: widget.state.can.contains(command),
              onTap: () => widget.onCommand(command),
            ),
        ],
      ],
    ),
  );

  Widget _search(List<int> shown) => SizedBox(
    height: _kSearchHeight,
    child: Align(
      alignment: Alignment.topCenter,
      child: FushiSearchField(
        fieldKey: const ValueKey<String>('popup-jump-filter'),
        controller: _filter,
        focusNode: _focus,
        hintText: _dictionaries
            ? t.popup_nav_dictionary_filter
            : t.popup_nav_entry_filter,
        // 触屏上先看列表，要筛再点，免得键盘一上来就占掉半屏。
        autofocus: !widget.touch,
        onChanged: (_) => setState(() {}),
        onClear: () => setState(_filter.clear),
        onSubmitted: (_) {
          if (shown.isNotEmpty) _pick(shown.first);
        },
      ),
    ),
  );

  Widget _row(BuildContext context, int index) {
    if (_dictionaries) {
      final PopupJumpDictionary dictionary = widget.state.dictionaries[index];
      return _PanelRow(
        key: ValueKey<String>('popup-jump-dictionary-$index'),
        label: dictionary.name,
        current: index == _current,
        onScreen: dictionary.onScreen,
        onTap: () => _pick(index),
      );
    }
    final PopupJumpEntry entry = _entries![index];
    return _PanelRow(
      key: ValueKey<String>('popup-jump-entry-$index'),
      label: entry.term,
      note: entry.reading,
      trailing: entry.dictionaries > 0
          ? popupJumpText(t.popup_nav_entry_dictionaries, <String, Object>{
              'count': entry.dictionaries,
            })
          : '',
      detail: entry.gloss,
      current: index == _current,
      onTap: () => _pick(index),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double text = MediaQuery.textScalerOf(context).scale(1);
    final double row =
        (_dictionaries
            ? _rowHeight(touch: widget.touch)
            : widget.touch
            ? 56
            : 50) *
        math.max(1, text);
    final int wanted = !_dictionaries
        ? 1
        : widget.touch
        ? math.min(2, _columnsFor(_count))
        : _columnsFor(_count);
    final bool filter = _count >= _kFilterFrom;
    final List<int> shown = _shown();
    final Size size = Size(
      math.max(_kMinPanelWidth, wanted * _kColumnWidth) + _kPanelPadding * 2,
      math.min(
        _kMaxPanelHeight,
        _kPanelPadding * 2 +
            _kHeaderHeight +
            (filter ? _kSearchHeight : 0) +
            math.max(1, (_count / wanted).ceil()) * row,
      ),
    );
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      width: size.width,
      height: size.height,
      padding: const EdgeInsets.all(_kPanelPadding),
      child: Column(
        children: <Widget>[
          _header(),
          if (filter) _search(shown),
          Expanded(
            child: LayoutBuilder(
              // 换列表、内容刚取回来：从头建一张，重新定位到当前那一项。
              key: ValueKey<(PopupJumpList, bool)>((
                _list,
                _dictionaries || _entries != null,
              )),
              builder: (BuildContext context, BoxConstraints box) => _PanelGrid(
                columns: math.max(
                  1,
                  math.min(wanted, box.maxWidth ~/ (_kColumnWidth - 16)),
                ),
                row: row,
                viewport: box.maxHeight,
                shown: shown,
                current: _current,
                filter: _filter.text,
                itemBuilder: _row,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PanelGrid extends StatefulWidget {
  const _PanelGrid({
    required this.columns,
    required this.row,
    required this.viewport,
    required this.shown,
    required this.current,
    required this.filter,
    required this.itemBuilder,
  });

  final int columns;
  final double row;
  final double viewport;

  /// 要列的那几项的下标。
  final List<int> shown;
  final int current;
  final String filter;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<_PanelGrid> createState() => _PanelGridState();
}

class _PanelGridState extends State<_PanelGrid> {
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: _offsetOfCurrent(),
  );

  @override
  void didUpdateWidget(_PanelGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter && _scroll.hasClients) {
      _scroll.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 当前那一项放在视野中间。
  double _offsetOfCurrent() {
    final int current = math.max(0, widget.current) ~/ widget.columns;
    final int rows = (widget.shown.length / widget.columns).ceil();
    return (current * widget.row + widget.row / 2 - widget.viewport / 2)
        .clamp(0.0, math.max(0.0, rows * widget.row - widget.viewport))
        .toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final int first =
        _scroll.initialScrollOffset ~/ widget.row * widget.columns;
    return FushiEntranceScope(
      child: GridView.builder(
        controller: _scroll,
        primary: false,
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: widget.columns,
          mainAxisExtent: widget.row,
        ),
        itemCount: widget.shown.length,
        itemBuilder: (BuildContext context, int position) =>
            FushiStaggeredEntrance(
              index: math.max(0, position - first) ~/ widget.columns,
              child: widget.itemBuilder(context, widget.shown[position]),
            ),
      ),
    );
  }
}

/// 列表右上角的到顶 / 到底。
class _EndButton extends StatelessWidget {
  const _EndButton({
    required this.command,
    required this.width,
    required this.enabled,
    required this.onTap,
  });

  final PopupJumpCommand command;
  final double width;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bool top = command == PopupJumpCommand.top;
    final String label = top ? t.popup_nav_top : t.popup_nav_bottom;
    return FushiTooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: FushiPressScale(
          enabled: enabled,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: ValueKey<String>('popup-jump-panel-${command.wire}'),
              borderRadius: FushiM3eShape.smallRadius,
              onTap: enabled ? onTap : null,
              child: SizedBox(
                width: width,
                height: _kHeaderHeight,
                child: Opacity(
                  opacity: enabled ? 1 : 0.38,
                  child: PopupJumpEndGlyph(top: top, size: 20),
                ),
              ),
            ),
          ),
        ),
      ),
    );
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

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 200,
    height: _kPanelPadding * 2 + _rowHeight(touch: touch) * 2,
    child: Padding(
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
    this.note = '',
    this.trailing = '',
    this.detail = '',
    super.key,
  });

  final String label;

  /// 名字后面的小字（读音）、行尾的小字（几本）、第二行（释义）；空 = 没有。
  final String note;
  final String trailing;
  final String detail;
  final bool current;
  final bool onScreen;
  final Widget? leading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool eink = isEinkTheme(context);
    final Color ink = current && eink ? roles.onAccent : roles.label;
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
            color: !current
                ? Colors.transparent
                : eink
                ? roles.accent
                : roles.accent.withValues(alpha: 0.16),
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
                      Expanded(child: _text(context, ink, roles)),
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

  Widget _text(BuildContext context, Color ink, FushiRoleColors roles) {
    final Color dim = current && isEinkTheme(context)
        ? ink
        : roles.secondaryLabel;
    final TextStyle small = context.fushiType.bodySmall.copyWith(color: dim);
    final bool alone = detail.isEmpty && note.isEmpty && trailing.isEmpty;
    final Widget name = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style:
          (alone ? context.fushiType.bodyMedium : context.fushiType.bodyLarge)
              .copyWith(
                color: ink,
                fontWeight: current ? FontWeight.w600 : null,
              ),
    );
    if (alone) return name;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: <Widget>[
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Flexible(flex: 3, child: name),
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 2,
                    child: Text(
                      note,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: small,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing.isNotEmpty) Text(trailing, maxLines: 1, style: small),
          ],
        ),
        if (detail.isNotEmpty)
          Text(
            detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: small,
          ),
      ],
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
