/// 查词卡的外壳：卡片本身加外侧的跳转条。
library;

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_bar.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_controller.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_geometry.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart' show ShortcutSurface;
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 铺满宿主 [Stack] 的一层：[builder] 建的卡片（自带 [Positioned] 的卡片）在下，跳转条在上。
///
/// 结构恒定：卡片永远是里层 Stack 的第一个孩子，跳转条的有无只改第二个，卡片里的平台视图
/// 不会因此搬家（BUG-135 / 941 / 1692）。本层自己不接指针，卡片和跳转条以外的地方照旧落到
/// 下面的关窗遮罩上。
///
/// 纯布局，与设计系统无关；跳转条的外观见 [PopupJumpBar]。
class PopupJumpFrame extends StatefulWidget {
  const PopupJumpFrame({
    required this.card,
    required this.safe,
    required this.visible,
    required this.builder,
    this.enabled = true,
    this.selection,
    this.wrapBar,
    this.shortcutSurface,
    super.key,
  });

  /// 卡片想占的矩形（已让过软键盘）；四面都放不下跳转条时实际会矮一截。
  final Rect card;

  /// 能画的区域（屏幕去掉安全区、宿主预留、软键盘）。
  final Rect safe;

  /// 被查的词，与 [card] 同一坐标系；跳转条不盖住它。
  final Rect? selection;

  /// 这一层此刻在屏上；停在屏外的层不画跳转条。
  final bool visible;

  /// false = 跳转条归更外面的外壳（卡片里又嵌了一摞弹窗层的独立查词窗）。
  final bool enabled;

  /// 与宿主给卡片内容套的是同一个包装（视频页的悬停探针）：指针移到条上不算离开弹窗。
  final Widget Function(Widget child)? wrapBar;

  /// 宿主界面的快捷键分派平面，供跳转条响应弹窗滚轮快捷键（如 `Alt+滚轮`）。
  final ShortcutSurface? shortcutSurface;

  /// 按实际矩形建卡片；返回的根必须恒为同一种 [Positioned]。
  final Widget Function(BuildContext context, Rect card) builder;

  @override
  State<PopupJumpFrame> createState() => _PopupJumpFrameState();
}

class _PopupJumpFrameState extends State<PopupJumpFrame>
    with StateResourceScope<PopupJumpFrame> {
  final PopupJumpController _controller = PopupJumpController();

  /// 正在拖：0..1 的上下位置；null = 用偏好里的。
  double? _dragPosition;
  bool _rebuildScheduled = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 网页在自己的 build 里登记 / 改状态时本层已经建过，只能排到帧后再重建。
  void _onControllerChanged() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      if (mounted) setState(() {});
      return;
    }
    if (_rebuildScheduled) return;
    _rebuildScheduled = true;
    schedulePostFrame((_) {
      _rebuildScheduled = false;
      if (mounted) setState(() {});
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 实际给卡片的矩形。
  Rect _card() {
    final PopupJumpConfig? config = _controller.config;
    if (!widget.enabled ||
        !widget.visible ||
        config == null ||
        popupJumpSegments(config, PopupJumpState.nominal).isEmpty) {
      return widget.card;
    }
    return yieldPopupJumpCard(
      card: widget.card,
      safe: widget.safe,
      selection: widget.selection,
      // 让位按 100% 大小让；调得更大的在这条里缩到放得下。
      thickness: _extent(
        config.withSize(math.min(1, config.size)),
        PopupJumpState.nominal,
        vertical: false,
      ).thickness,
      fits: (Rect card) =>
          fitPopupJump(
            config,
            (PopupJumpConfig c) => _place(c, PopupJumpState.nominal, card),
          ) !=
          null,
    );
  }

  PopupJumpExtent _extent(
    PopupJumpConfig config,
    PopupJumpState state, {
    required bool vertical,
  }) => PopupJumpMetrics.of(config).extent(
    display: config.display,
    segments: popupJumpSegments(config, state),
    tabs: state.dictionaries.length,
    vertical: vertical,
  );

  PopupJumpPlacement? _place(
    PopupJumpConfig config,
    PopupJumpState state,
    Rect card,
  ) {
    if (popupJumpSegments(config, state).isEmpty) return null;
    return resolvePopupJumpPlacement(
      card: card,
      safe: widget.safe,
      selection: widget.selection,
      left: config.left,
      position: _dragPosition ?? config.position / 100,
      vertical: _extent(config, state, vertical: true),
      horizontal: _extent(config, state, vertical: false),
    );
  }

  Widget? _buildBar(Rect card) {
    if (!widget.enabled) return null;
    final PopupJumpConfig? config = _controller.config;
    if (config == null) return null;
    final PopupJumpSource? source = _controller.active;
    final PopupJumpState state = source?.state ?? PopupJumpState.hidden;
    if (!widget.visible) {
      // 停在屏外时的几何不作数。没显示过的层先按「在外面」告诉网页，免得第一次查词先在正文
      // 里画一行再撤掉；真正上屏时下面会按实际位置改正。
      if (!_everPlaced) {
        _controller.setOutside(
          popupJumpSegments(config, PopupJumpState.nominal).isNotEmpty,
        );
      }
      return null;
    }
    final ({PopupJumpConfig config, PopupJumpPlacement placement})? fitted =
        fitPopupJump(
          config,
          (PopupJumpConfig c) =>
              _place(c, state.visible ? state : PopupJumpState.nominal, card),
        );
    final PopupJumpPlacement? placement = fitted?.placement;
    _everPlaced = true;
    _controller.setOutside(placement != null);
    if (fitted == null || placement == null) return null;
    if (source == null || !state.visible) return null;
    Widget bar = PopupJumpBar(
      state: state,
      config: fitted.config,
      side: placement.side,
      shortcutSurface: widget.shortcutSurface,
      onCommand: source.jump,
      onDictionary: source.jumpToDictionary,
      onEntry: source.jumpToEntry,
      loadEntries: source.entries,
      onDragStart: placement.travel > 0
          ? () => setState(() => _dragPosition = config.position / 100)
          : null,
      onDragUpdate: (double delta) {
        final double? from = _dragPosition;
        if (from == null || placement.travel <= 0) return;
        setState(
          () =>
              _dragPosition = (from + delta / placement.travel).clamp(0.0, 1.0),
        );
      },
      onDragEnd: () {
        final double? to = _dragPosition;
        if (to == null) return;
        setState(() => _dragPosition = null);
        source.commitPosition((to * 100).round());
      },
    );
    bar = widget.wrapBar?.call(bar) ?? bar;
    return Positioned.fromRect(
      rect: placement.rect,
      // 自成一层：macOS 把「画在平台视图之上的矩形」划走弹窗的指针（BUG-1692），只该划走
      // 跳转条自己这一块。
      child: RepaintBoundary(child: bar),
    );
  }

  bool _everPlaced = false;

  @override
  Widget build(BuildContext context) {
    final Rect card = _card();
    final Widget child = widget.builder(context, card);
    return Positioned.fill(
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          if (widget.enabled)
            PopupJumpScope(controller: _controller, child: child)
          else
            child,
          ?_buildBar(card),
        ],
      ),
    );
  }
}
