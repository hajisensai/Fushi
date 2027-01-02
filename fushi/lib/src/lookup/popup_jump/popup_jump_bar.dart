/// 弹窗卡片外侧的跳转条：竖条（词典 2/8、词条 2/5）与词典书签两种样式。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_chooser.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_geometry.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/media/video/underlay_composition.dart'
    show UnderlayInputRegion, kUnderlayRegionEdgeInset;
import 'package:fushi/src/shortcuts/popup_wheel_dispatch.dart'
    show tryDispatchDictionaryPopupWheelSignal;
import 'package:fushi/src/shortcuts/shortcut_surface.dart' show ShortcutSurface;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 滚轮停多久才真正跳过去。
const Duration kPopupJumpWheelSettle = Duration(milliseconds: 250);

/// 按住箭头多久开始连续走、每步隔多久。
const Duration kPopupJumpHoldDelay = Duration(milliseconds: 400);
const Duration kPopupJumpHoldStep = Duration(milliseconds: 160);

/// 触控板 / 高精度滚轮攒够这么多才算一格；普通滚轮一格远大于它。
const double _kWheelStep = 40;

/// 网页最晚这么久把新的当前词典报回来，过了就按报来的画。
const Duration _kPendingFallback = Duration(milliseconds: 600);

/// 与 popup.js 共用的文案里 `{名字}` 是字面占位符（不是 slang 参数）。
String popupJumpText(String template, Map<String, Object> values) {
  String text = template;
  values.forEach((String name, Object value) {
    text = text.replaceAll('{$name}', '$value');
  });
  return text;
}

/// 跳转条的颜色与形状，按设计系统分。
@immutable
class _JumpStyle implements FushiSkinStyle {
  const _JumpStyle({
    required this.surface,
    required this.border,
    required this.radius,
    required this.shadows,
  });

  factory _JumpStyle.of(BuildContext context) => fushiStyleBySkin<_JumpStyle>(
    context,
    material: () {
      final ColorScheme scheme = Theme.of(context).colorScheme;
      final bool eink = isEinkTheme(context);
      return _JumpStyle(
        surface: eink ? scheme.surface : scheme.surfaceContainerHigh,
        border: eink ? scheme.onSurface : scheme.outlineVariant,
        radius: 16,
        shadows: eink ? const <BoxShadow>[] : _shadows(context),
      );
    },
    apple: () {
      final FushiAppleColors apple = appleColorsOf(context);
      return _JumpStyle(
        surface: apple.secondaryGroupedBackground,
        border: apple.separator,
        radius: 22,
        shadows: _shadows(context),
      );
    },
  );

  /// 底板，不透明（网页档靠它挖洞，见 [UnderlayInputRegion]）。
  final Color surface;
  final Color border;
  final double radius;

  /// 空 = 没有阴影（墨水屏）。
  final List<BoxShadow> shadows;

  static List<BoxShadow> _shadows(BuildContext context) => <BoxShadow>[
    BoxShadow(
      color: FushiRoleColors.of(context).shadow.withValues(alpha: 0.18),
      blurRadius: 8,
      offset: const Offset(0, 2),
    ),
  ];
}

/// @design dual —— MD3：surfaceContainerHigh 圆角 16 的胶囊；Apple：系统材质面板圆角 22；墨水屏走
/// M3E，黑白实线、无阴影、无动画。竖条里词典、词条各一块。
///
/// 尺寸与各段的排法读同一份 [PopupJumpMetrics]，所以给多大的框就正好铺满。整块不透指针：点它
/// 不会关掉弹窗。
class PopupJumpBar extends StatefulWidget {
  const PopupJumpBar({
    required this.state,
    required this.config,
    required this.side,
    required this.onCommand,
    required this.onDictionary,
    required this.onEntry,
    required this.loadEntries,
    this.onDragStart,
    this.onDragUpdate,
    this.onDragEnd,
    this.shortcutSurface,
    super.key,
  });

  final PopupJumpState state;
  final PopupJumpConfig config;
  final PopupJumpSide side;
  final ValueChanged<PopupJumpCommand> onCommand;

  /// 跳到当前词条的第几本词典。
  final ValueChanged<int> onDictionary;

  /// 跳到第几个词条。
  final ValueChanged<int> onEntry;

  /// 词条列表的内容，打开列表时才取。
  final Future<List<PopupJumpEntry>> Function() loadEntries;

  /// 按住上下拖改位置；null = 没有可拖的余地。
  final VoidCallback? onDragStart;
  final ValueChanged<double>? onDragUpdate;
  final VoidCallback? onDragEnd;

  /// 宿主界面的快捷键分派平面，供跳转条响应弹窗滚轮快捷键（如 `Alt+滚轮`）。
  final ShortcutSurface? shortcutSurface;

  @override
  State<PopupJumpBar> createState() => _PopupJumpBarState();
}

class _PopupJumpBarState extends State<PopupJumpBar> {
  final PopupJumpChooserHandle _chooser = PopupJumpChooserHandle();

  /// 滚轮预选到的词典；null = 没在预选。
  int? _pending;
  double _wheel = 0;
  Timer? _settle;
  Timer? _fallback;

  /// 正开着哪张列表：那块读数亮着。
  PopupJumpList? _open;

  /// 正按住箭头连续走：旁边显示走到哪一本。
  bool _holding = false;

  @override
  void didUpdateWidget(PopupJumpBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool otherDictionaries =
        oldWidget.state.dictTotal != widget.state.dictTotal ||
        oldWidget.state.entryIndex != widget.state.entryIndex;
    if (otherDictionaries) {
      _clearPending();
    } else if (_settle == null &&
        oldWidget.state.dictIndex != widget.state.dictIndex) {
      // 跳完了，网页报了新的当前词典。
      _clearPending();
    }
  }

  @override
  void dispose() {
    _clearPending();
    _chooser.dispose();
    super.dispose();
  }

  void _clearPending() {
    _settle?.cancel();
    _settle = null;
    _fallback?.cancel();
    _fallback = null;
    _pending = null;
    _wheel = 0;
  }

  void _onWheel(double delta) {
    final int total = widget.state.dictTotal;
    if (total < 2) return;
    if (_wheel.sign != delta.sign) _wheel = 0;
    _wheel += delta;
    if (_wheel.abs() < _kWheelStep) return;
    final int step = _wheel > 0 ? 1 : -1;
    _wheel = 0;
    _fallback?.cancel();
    _settle?.cancel();
    setState(() {
      _pending = ((_pending ?? widget.state.dictIndex) + step)
          .clamp(0, total - 1)
          .toInt();
    });
    _settle = Timer(kPopupJumpWheelSettle, () {
      _settle = null;
      final int? target = _pending;
      if (target == null) return;
      if (target == widget.state.dictIndex) {
        setState(_clearPending);
        return;
      }
      widget.onDictionary(target);
      _fallback = Timer(_kPendingFallback, () {
        if (mounted) setState(_clearPending);
      });
    });
  }

  void _openList(BuildContext anchor, PopupJumpList list) {
    final List<PopupJumpSegment> segments = popupJumpSegments(
      widget.config,
      widget.state,
    );
    final bool opened = _chooser.open(
      anchor: anchor,
      side: widget.side,
      onClosed: () {
        if (mounted) setState(() => _open = null);
      },
      builder: (BuildContext context, VoidCallback close) => PopupJumpListPanel(
        state: widget.state,
        touch: widget.config.touch,
        ends: widget.config.showsEnds,
        initial: list,
        lists: <PopupJumpList>[
          if (segments.contains(PopupJumpSegment.dictionaries))
            PopupJumpList.dictionaries,
          if (segments.contains(PopupJumpSegment.entries))
            PopupJumpList.entries,
        ],
        loadEntries: widget.loadEntries,
        onDictionary: (int index) {
          close();
          widget.onDictionary(index);
        },
        onEntry: (int index) {
          close();
          widget.onEntry(index);
        },
        onCommand: (PopupJumpCommand command) {
          close();
          widget.onCommand(command);
        },
      ),
    );
    if (opened) setState(() => _open = list);
  }

  void _openEnds(BuildContext anchor) => _chooser.open(
    anchor: anchor,
    side: widget.side,
    builder: (BuildContext context, VoidCallback close) => PopupJumpEndsPanel(
      state: widget.state,
      touch: widget.config.touch,
      onCommand: (PopupJumpCommand command) {
        close();
        widget.onCommand(command);
      },
    ),
  );

  void _setHolding(bool value) {
    if (_holding == value || !mounted) return;
    setState(() => _holding = value);
  }

  // ── 各段 ────────────────────────────────────────────────

  String _named(String template, String? name, String fallback) =>
      name == null || name.isEmpty
      ? fallback
      : popupJumpText(template, <String, Object>{'name': name});

  Widget _arrow(
    PopupJumpCommand command, {
    required double main,
    required double cross,
  }) {
    final PopupJumpState state = widget.state;
    final bool entry =
        command == PopupJumpCommand.prevEntry ||
        command == PopupJumpCommand.nextEntry;
    final bool up =
        command == PopupJumpCommand.prevDictionary ||
        command == PopupJumpCommand.prevEntry;
    final String label = switch (command) {
      PopupJumpCommand.prevDictionary => _named(
        t.popup_nav_prev_dictionary_named,
        state.prevDictionary,
        t.popup_nav_prev_dictionary,
      ),
      PopupJumpCommand.nextDictionary => _named(
        t.popup_nav_next_dictionary_named,
        state.nextDictionary,
        t.popup_nav_next_dictionary,
      ),
      PopupJumpCommand.prevEntry => t.popup_nav_prev_entry,
      PopupJumpCommand.nextEntry => t.popup_nav_next_entry,
      PopupJumpCommand.top => t.popup_nav_top,
      PopupJumpCommand.bottom => t.popup_nav_bottom,
    };
    return _sized(
      main: main,
      cross: cross,
      child: _JumpButton(
        key: ValueKey<String>('popup-jump-${command.wire}'),
        label: label,
        enabled: state.can.contains(command),
        vertical: widget.side.vertical,
        onFire: () => widget.onCommand(command),
        onHolding: entry ? null : _setHolding,
        child: Icon(
          up ? FushiIcons.expandLess : FushiIcons.expandMore,
          size: 20 * PopupJumpMetrics.of(widget.config).scale,
        ),
      ),
    );
  }

  Widget _endButton(
    PopupJumpCommand command, {
    required double main,
    required double cross,
  }) => _sized(
    main: main,
    cross: cross,
    child: _JumpButton(
      key: ValueKey<String>('popup-jump-${command.wire}'),
      label: command == PopupJumpCommand.top
          ? t.popup_nav_top
          : t.popup_nav_bottom,
      enabled: widget.state.can.contains(command),
      vertical: widget.side.vertical,
      repeats: false,
      onFire: () => widget.onCommand(command),
      child: PopupJumpEndGlyph(
        top: command == PopupJumpCommand.top,
        size: 20 * PopupJumpMetrics.of(widget.config).scale,
      ),
    ),
  );

  Widget _sized({
    required double main,
    required double cross,
    required Widget child,
  }) => widget.side.vertical
      ? SizedBox(width: cross, height: main, child: child)
      : SizedBox(width: main, height: cross, child: child);

  /// 「词典 2/8」「词条 2/5」：小字加数字。
  Widget _count({
    required String caption,
    required int index,
    required int total,
    required bool open,
    bool highlighted = false,
    bool captionShown = true,
  }) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final double scale = PopupJumpMetrics.of(widget.config).scale;
    final bool eink = isEinkTheme(context);
    final Color ink = open
        ? roles.onAccent
        : highlighted
        ? roles.accent
        : roles.label;
    // 垫一块浅底，看得出能点；列表开着时亮成强调色。
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.micro),
      width: double.infinity,
      height: double.infinity,
      margin: EdgeInsets.symmetric(horizontal: 4 * scale, vertical: 2 * scale),
      padding: EdgeInsets.symmetric(horizontal: 2 * scale),
      decoration: BoxDecoration(
        color: open
            ? roles.accent
            : roles.label.withValues(alpha: eink ? 0 : 0.07),
        borderRadius: BorderRadius.all(Radius.circular(12 * scale)),
        border: eink ? Border.all(color: roles.label) : null,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (captionShown)
              Text(
                caption,
                textScaler: TextScaler.linear(scale),
                style: context.fushiType.labelSmall.copyWith(
                  height: 1.2,
                  color: open ? roles.onAccent : roles.secondaryLabel,
                ),
              ),
            Text(
              '$index/$total',
              textScaler: TextScaler.linear(scale),
              style: context.fushiType.labelMediumEmphasized.copyWith(
                height: 1.2,
                color: ink,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dictionaryCount({required double main, required double cross}) {
    final PopupJumpState state = widget.state;
    final int shown = (_pending ?? state.dictIndex) + 1;
    final String name = state.dictionaryName(_pending ?? state.dictIndex);
    return _sized(
      main: main,
      cross: cross,
      child: Listener(
        onPointerSignal: (PointerSignalEvent event) {
          if (event is! PointerScrollEvent) return;
          if (tryDispatchDictionaryPopupWheelSignal(
            context,
            event,
            hostSurface: widget.shortcutSurface,
          )) {
            return;
          }
          GestureBinding.instance.pointerSignalResolver.register(
            event,
            (PointerSignalEvent event) =>
                _onWheel((event as PointerScrollEvent).scrollDelta.dy),
          );
        },
        child: Builder(
          builder: (BuildContext anchor) => _JumpButton(
            key: const ValueKey<String>('popup-jump-dictionaries'),
            label: <String>[
              popupJumpText(t.popup_nav_dictionary_count, <String, Object>{
                'current': shown,
                'total': state.dictTotal,
              }),
              if (name.isNotEmpty) name,
            ].join('\n'),
            enabled: true,
            vertical: widget.side.vertical,
            repeats: false,
            onFire: () => _openList(anchor, PopupJumpList.dictionaries),
            child: _count(
              open: _open == PopupJumpList.dictionaries,
              caption: t.popup_nav_caption_dictionary,
              index: shown,
              total: state.dictTotal,
              highlighted: _pending != null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _entryCount({
    required double main,
    required double cross,
    bool captionShown = true,
  }) {
    final PopupJumpState state = widget.state;
    final Widget count = _count(
      caption: t.popup_nav_caption_entry,
      index: state.entryIndex + 1,
      total: state.entryTotal,
      captionShown: captionShown,
      open: _open == PopupJumpList.entries,
    );
    final String label = popupJumpText(
      t.popup_nav_entry_count,
      <String, Object>{
        'current': state.entryIndex + 1,
        'total': state.entryTotal,
      },
    );
    return _sized(
      main: main,
      cross: cross,
      child: Builder(
        builder: (BuildContext anchor) => _JumpButton(
          key: const ValueKey<String>('popup-jump-entries'),
          label: label,
          enabled: true,
          dimmed: false,
          vertical: widget.side.vertical,
          repeats: false,
          onFire: () => _openList(anchor, PopupJumpList.entries),
          child: count,
        ),
      ),
    );
  }

  /// 竖条：每段一块胶囊，块与块之间空着。
  List<Widget> _barChildren(
    PopupJumpMetrics m,
    Widget Function(Widget child) capsule,
  ) {
    final double cross = m.barThickness;
    final List<Widget> children = <Widget>[];
    for (final PopupJumpSegment segment in popupJumpSegments(
      widget.config,
      widget.state,
    )) {
      if (children.isNotEmpty) {
        children.add(SizedBox.square(dimension: m.barSeparator));
      }
      final List<Widget> cells = switch (segment) {
        PopupJumpSegment.dictionaries => <Widget>[
          _arrow(
            PopupJumpCommand.prevDictionary,
            main: m.barArrow,
            cross: cross,
          ),
          _dictionaryCount(main: m.barLabel, cross: cross),
          _arrow(
            PopupJumpCommand.nextDictionary,
            main: m.barArrow,
            cross: cross,
          ),
        ],
        PopupJumpSegment.entries => <Widget>[
          _arrow(PopupJumpCommand.prevEntry, main: m.barArrow, cross: cross),
          _entryCount(main: m.barLabel, cross: cross),
          _arrow(PopupJumpCommand.nextEntry, main: m.barArrow, cross: cross),
        ],
        PopupJumpSegment.ends => <Widget>[
          _endButton(PopupJumpCommand.top, main: m.barArrow, cross: cross),
          _endButton(PopupJumpCommand.bottom, main: m.barArrow, cross: cross),
        ],
      };
      children.add(capsule(_padded(m, cells)));
    }
    return children;
  }

  Widget _padded(PopupJumpMetrics m, List<Widget> children) => Padding(
    padding: widget.side.vertical
        ? EdgeInsets.symmetric(vertical: m.padding)
        : EdgeInsets.symmetric(horizontal: m.padding),
    child: Flex(
      direction: widget.side.vertical ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: children,
    ),
  );

  List<Widget> _tabChildren(PopupJumpMetrics m) {
    final bool vertical = widget.side.vertical;
    final double cross = vertical ? m.tabsThickness : m.tabsRowHeight;
    return <Widget>[
      for (final PopupJumpSegment segment in popupJumpSegments(
        widget.config,
        widget.state,
      ))
        ...switch (segment) {
          PopupJumpSegment.entries => <Widget>[
            _arrow(PopupJumpCommand.prevEntry, main: m.tabsArrow, cross: cross),
            _entryCount(
              main: vertical ? m.tabsLabelVertical : m.tabsLabel,
              cross: cross,
              captionShown: m.touch || !vertical,
            ),
            _arrow(PopupJumpCommand.nextEntry, main: m.tabsArrow, cross: cross),
          ],
          PopupJumpSegment.dictionaries => <Widget>[
            Expanded(
              child: _DictionaryTabs(
                state: widget.state,
                metrics: m,
                side: widget.side,
                shortcutSurface: widget.shortcutSurface,
                onDictionary: widget.onDictionary,
              ),
            ),
          ],
          PopupJumpSegment.ends => <Widget>[
            _sized(
              main: m.tabsMore,
              cross: cross,
              child: Builder(
                builder: (BuildContext anchor) => _JumpButton(
                  key: const ValueKey<String>('popup-jump-more'),
                  label: t.popup_nav_more,
                  enabled: true,
                  vertical: vertical,
                  repeats: false,
                  onFire: () => _openEnds(anchor),
                  child: Icon(FushiIcons.moreHoriz, size: 18 * m.scale),
                ),
              ),
            ),
          ],
        },
    ];
  }

  /// 预选 / 连续走的时候把走到的那本词典名亮在条旁边，盖在卡片上、不接指针。
  Widget _nameBubble(PopupJumpMetrics m, _JumpStyle style) {
    final String name = widget.state.dictionaryName(
      _pending ?? widget.state.dictIndex,
    );
    if ((_pending == null && !_holding) || name.isEmpty) {
      return const SizedBox.shrink();
    }
    // 词典段总在条的最前面。
    final double along = m.padding + m.barArrow + m.barLabel / 2;
    final Widget bubble = IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: DecoratedBox(
          key: const ValueKey<String>('popup-jump-name'),
          decoration: BoxDecoration(
            color: style.surface,
            borderRadius: FushiM3eShape.smallRadius,
            border: Border.all(color: style.border),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: FushiRoleColors.of(context).label,
              ),
            ),
          ),
        ),
      ),
    );
    Widget shifted(Offset fraction) =>
        FractionalTranslation(translation: fraction, child: bubble);
    const double gap = kPopupJumpGap + 4;
    return switch (widget.side) {
      PopupJumpSide.right => Positioned(
        right: m.barThickness + gap,
        top: along,
        child: shifted(const Offset(0, -0.5)),
      ),
      PopupJumpSide.left => Positioned(
        left: m.barThickness + gap,
        top: along,
        child: shifted(const Offset(0, -0.5)),
      ),
      PopupJumpSide.above => Positioned(
        left: 0,
        top: m.barThickness + gap,
        child: bubble,
      ),
      PopupJumpSide.below => Positioned(
        left: 0,
        bottom: m.barThickness + gap,
        child: bubble,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final bool vertical = widget.side.vertical;
    final bool tabs = widget.config.display == PopupNavDisplay.tabs;
    final PopupJumpMetrics m = PopupJumpMetrics.of(widget.config);
    final _JumpStyle style = _JumpStyle.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final double radius = style.radius * m.scale;
    final BorderRadius corners = BorderRadius.all(Radius.circular(radius));

    Widget capsule(Widget child, {required bool settled}) =>
        UnderlayInputRegion(
          radius: radius,
          inset: kUnderlayRegionEdgeInset,
          enabled: settled,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: style.surface,
              borderRadius: corners,
              boxShadow: style.shadows,
            ),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: corners,
                border: Border.all(color: style.border),
              ),
              child: ClipRRect(borderRadius: corners, child: child),
            ),
          ),
        );

    Widget surface({required bool settled}) => tabs
        ? capsule(_padded(m, _tabChildren(m)), settled: settled)
        : Flex(
            direction: vertical ? Axis.vertical : Axis.horizontal,
            children: _barChildren(
              m,
              (Widget child) => capsule(child, settled: settled),
            ),
          );

    // 从卡片那一侧滑出来并淡入。
    final Offset from = switch (widget.side) {
      PopupJumpSide.right => const Offset(-1, 0),
      PopupJumpSide.left => const Offset(1, 0),
      PopupJumpSide.above => const Offset(0, 1),
      PopupJumpSide.below => const Offset(0, -1),
    };
    final Widget animated = TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.enter,
      builder: (BuildContext context, double value, _) => Opacity(
        opacity: value.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: from * (1 - value) * kPopupJumpGap,
          child: surface(settled: value >= 1),
        ),
      ),
    );

    final bool draggable = vertical && widget.onDragStart != null;
    return IconTheme.merge(
      data: IconThemeData(color: roles.label),
      // 空 onTap 认领落在留白与两块之间的点击；竖排时按住上下拖改位置，拖动一成立内层的点按
      // 自动取消，不算点。
      child: GestureDetector(
        key: const ValueKey<String>('popup-jump-bar'),
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () {},
        onVerticalDragStart: draggable
            ? (DragStartDetails _) => widget.onDragStart!()
            : null,
        onVerticalDragUpdate: draggable
            ? (DragUpdateDetails details) =>
                  widget.onDragUpdate?.call(details.delta.dy)
            : null,
        onVerticalDragEnd: draggable
            ? (DragEndDetails _) => widget.onDragEnd?.call()
            : null,
        onVerticalDragCancel: draggable ? widget.onDragEnd : null,
        // 滚轮落在条上不往下漏；命中的弹窗滚轮快捷键优先派发，其余由词典计数和书签列消费。
        child: Listener(
          onPointerSignal: (PointerSignalEvent event) {
            if (event is PointerScrollEvent &&
                tryDispatchDictionaryPopupWheelSignal(
                  context,
                  event,
                  hostSurface: widget.shortcutSurface,
                )) {
              return;
            }
            GestureBinding.instance.pointerSignalResolver.register(
              event,
              (_) {},
            );
          },
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Positioned.fill(child: animated),
              if (!tabs) _nameBubble(m, style),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一列 / 一排词典书签：当前那本主色且更宽，露在屏幕里的次级色，其余暗色。放不下就在里面滚，
/// 当前那本自动进视野。
class _DictionaryTabs extends StatefulWidget {
  const _DictionaryTabs({
    required this.state,
    required this.metrics,
    required this.side,
    required this.shortcutSurface,
    required this.onDictionary,
  });

  final PopupJumpState state;
  final PopupJumpMetrics metrics;
  final PopupJumpSide side;
  final ShortcutSurface? shortcutSurface;
  final ValueChanged<int> onDictionary;

  @override
  State<_DictionaryTabs> createState() => _DictionaryTabsState();
}

class _DictionaryTabsState extends State<_DictionaryTabs>
    with StateResourceScope<_DictionaryTabs> {
  final ScrollController _scroll = ScrollController();

  double get _extent =>
      widget.side.vertical ? widget.metrics.tabExtent : widget.metrics.tabWidth;

  @override
  void initState() {
    super.initState();
    _revealCurrent(animate: false);
  }

  @override
  void didUpdateWidget(_DictionaryTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.dictIndex != widget.state.dictIndex ||
        oldWidget.state.dictionaries.length !=
            widget.state.dictionaries.length ||
        oldWidget.side.vertical != widget.side.vertical) {
      _revealCurrent(animate: true);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _revealCurrent({required bool animate}) {
    schedulePostFrame((_) {
      if (!mounted || !_scroll.hasClients || widget.state.dictIndex < 0) return;
      final ScrollPosition position = _scroll.position;
      final double start = widget.state.dictIndex * _extent;
      // 前后各留一张，看得出还有。
      final double low = start + _extent * 2 - position.viewportDimension;
      final double high = start - _extent;
      if (position.pixels >= low && position.pixels <= high) return;
      final double target =
          (low > high
                  ? start + _extent / 2 - position.viewportDimension / 2
                  : position.pixels.clamp(low, high))
              .clamp(0.0, position.maxScrollExtent)
              .toDouble();
      if (target == position.pixels) return;
      final Duration duration = fushiMotionDuration(context, FushiMotion.short);
      if (!animate || duration == Duration.zero) {
        _scroll.jumpTo(target);
      } else {
        unawaited(
          _scroll.animateTo(
            target,
            duration: duration,
            curve: FushiMotion.standard,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => FushiEntranceScope(
    child: ListView.builder(
      controller: _scroll,
      scrollDirection: widget.side.vertical ? Axis.vertical : Axis.horizontal,
      padding: EdgeInsets.zero,
      primary: false,
      itemExtent: _extent,
      itemCount: widget.state.dictionaries.length,
      itemBuilder: (BuildContext context, int index) =>
          FushiStaggeredEntrance(index: index, child: _tab(context, index)),
    ),
  );

  Widget _tab(BuildContext context, int index) {
    final PopupJumpDictionary dictionary = widget.state.dictionaries[index];
    final bool current = index == widget.state.dictIndex;
    final bool vertical = widget.side.vertical;
    final PopupJumpMetrics m = widget.metrics;
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final (Color fill, Color ink) = current
        ? (roles.accent, roles.onAccent)
        : dictionary.onScreen
        ? (roles.chipSurface, roles.onChipSurface)
        : (Colors.transparent, roles.secondaryLabel);
    final double visual = math.min(30 * m.scale, _tabCross(m));
    final Widget pill = AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      width: vertical ? (current ? 76 : 64) * m.scale : null,
      height: visual,
      alignment: Alignment.center,
      padding: EdgeInsets.symmetric(horizontal: 6 * m.scale),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: FushiM3eShape.smallRadius,
        border: eink
            ? Border.all(
                color: current || dictionary.onScreen
                    ? scheme.onSurface
                    : scheme.outlineVariant,
              )
            : null,
      ),
      child: Text(
        dictionary.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler: TextScaler.linear(m.scale),
        style:
            (current
                    ? context.fushiType.labelSmallEmphasized
                    : context.fushiType.labelSmall)
                .copyWith(height: 1.2, color: ink),
      ),
    );
    return Listener(
      onPointerSignal: (PointerSignalEvent event) {
        if (event is PointerScrollEvent) {
          tryDispatchDictionaryPopupWheelSignal(
            context,
            event,
            hostSurface: widget.shortcutSurface,
          );
        }
      },
      child: _JumpButton(
        key: ValueKey<String>('popup-jump-tab-$index'),
        label: dictionary.name,
        enabled: true,
        selected: current,
        vertical: vertical,
        repeats: false,
        onFire: () => widget.onDictionary(index),
        child: Align(
          // 书签从卡片那一侧伸出来。
          alignment: switch (widget.side) {
            PopupJumpSide.right => Alignment.centerLeft,
            PopupJumpSide.left => Alignment.centerRight,
            PopupJumpSide.above || PopupJumpSide.below => Alignment.center,
          },
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: vertical ? 3 * m.scale : 2 * m.scale,
            ),
            child: pill,
          ),
        ),
      ),
    );
  }

  double _tabCross(PopupJumpMetrics m) =>
      widget.side.vertical ? m.tabExtent - 2 * m.scale : m.tabsRowHeight - 4;
}

/// 跳转条里的一颗按钮：整格都是命中区，点一下走一步，按住连续走。不抢焦点——键盘仍归弹窗。
class _JumpButton extends StatefulWidget {
  const _JumpButton({
    required this.label,
    required this.enabled,
    required this.vertical,
    required this.onFire,
    required this.child,
    this.repeats = true,
    this.selected = false,
    this.dimmed = true,
    this.onHolding,
    super.key,
  });

  /// tooltip 与无障碍读法。
  final String label;
  final bool enabled;
  final bool vertical;

  /// null = 只是个读数，点了没有动作。
  final VoidCallback? onFire;
  final bool repeats;
  final bool selected;
  final bool dimmed;

  /// 连续走开始 / 结束。
  final ValueChanged<bool>? onHolding;
  final Widget child;

  @override
  State<_JumpButton> createState() => _JumpButtonState();
}

class _JumpButtonState extends State<_JumpButton>
    with StateResourceScope<_JumpButton> {
  Timer? _hold;
  bool _repeated = false;
  bool _hovered = false;

  bool get _live => widget.enabled && widget.onFire != null;

  @override
  void didUpdateWidget(_JumpButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 走到头了：停在这里，松手不再补一步。
    if (!widget.enabled && _hold != null) _stop(notify: false);
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  void _down() {
    _repeated = false;
    if (!_live || !widget.repeats) return;
    _hold?.cancel();
    _hold = Timer(kPopupJumpHoldDelay, () {
      _repeated = true;
      widget.onHolding?.call(true);
      _fireRepeat();
      _hold = Timer.periodic(kPopupJumpHoldStep, (_) => _fireRepeat());
    });
  }

  void _fireRepeat() {
    if (mounted && _live) widget.onFire!();
  }

  void _stop({bool notify = true}) {
    _hold?.cancel();
    _hold = null;
    if (!_repeated) return;
    if (notify) {
      widget.onHolding?.call(false);
    } else {
      schedulePostFrame((_) {
        if (mounted) widget.onHolding?.call(false);
      });
    }
  }

  void _up() {
    final bool repeated = _repeated;
    _stop();
    _repeated = false;
    if (!repeated && _live) widget.onFire!();
  }

  void _cancel() {
    _stop();
    _repeated = false;
  }

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool faded = widget.dimmed && !widget.enabled;
    Widget button = MouseRegion(
      cursor: _live ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTapDown: (_) => _down(),
        onTapUp: (_) => _up(),
        onTapCancel: _cancel,
        child: FushiPressScale(
          enabled: _live,
          scale: 0.9,
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.micro),
            color: _hovered && _live && !isEinkTheme(context)
                ? roles.label.withValues(alpha: 0.08)
                : roles.label.withValues(alpha: 0),
            alignment: Alignment.center,
            child: Opacity(opacity: faded ? 0.38 : 1, child: widget.child),
          ),
        ),
      ),
    );
    // 悬浮歌词那样挂在根 builder 里的宿主没有 Overlay，tooltip 画不出来。
    if (Overlay.maybeOf(context) != null) {
      button = FushiTooltip(
        message: widget.label,
        excludeFromSemantics: true,
        preferBelow: !widget.vertical,
        // 触屏的长按留给「按住连续走」。
        triggerMode: TooltipTriggerMode.manual,
        waitDuration: const Duration(milliseconds: 400),
        child: button,
      );
    }
    return Semantics(
      button: widget.onFire != null,
      enabled: widget.enabled,
      selected: widget.selected ? true : null,
      label: widget.label,
      onTap: _live ? widget.onFire : null,
      excludeSemantics: true,
      child: button,
    );
  }
}
