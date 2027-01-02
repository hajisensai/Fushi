/// 查词弹窗「最大宽 / 高」的实时预览：把当前设置下的弹窗缩小画在这块屏幕上（设置页、小说
/// 阅读器快捷设置与「弹窗设置」面板共用）。
///
/// 滑杆写的是**上限**，真实尺寸还要经 [resolvePopupRect] 按当前屏幕、底部停靠、
/// 竖排避让夹一次——用户拖到 2000 但手机只有 400 宽时，只看滑杆读数会以为弹窗
/// 有 2000 宽。这里用与宿主同一个 [resolvePopupRect] 在缩小的「屏幕」里画出
/// 弹窗落点，并报出当前屏幕上的实际尺寸，几何真值只有一份。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/gestures.dart'
    show GestureDisposition, PanGestureRecognizer;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_geometry.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart'
    show resolvePopupRect;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show
        kLookupPopupMaxHeight,
        kLookupPopupMaxWidth,
        kLookupPopupMinHeight,
        kLookupPopupMinWidth;

/// 预览里「被查的词」放在哪：横排取屏幕左中偏上的一个词，竖排取右侧一列里的
/// 一个字。只是示意位置，但与真实阅读的典型落点同向，避让方向（上下 / 左右）
/// 与正文里一致。尺寸是逻辑像素（与 [screen] 同系）。
Rect lookupPopupPreviewSelection({
  required Size screen,
  required bool verticalWriting,
}) {
  if (verticalWriting) {
    return Rect.fromLTWH(screen.width * 0.62, screen.height * 0.24, 26, 52);
  }
  return Rect.fromLTWH(screen.width * 0.28, screen.height * 0.36, 52, 26);
}

/// 预览里弹窗的矩形：与 base_source_page `_calculatePopupPosition` 走同一个
/// [resolvePopupRect]，参数同义（[maxWidth] / [maxHeight] 已乘界面缩放）。
/// 纯函数，单元可测。
Rect lookupPopupPreviewRect({
  required Size screen,
  required double maxWidth,
  required double maxHeight,
  required bool bottomDocked,
  required bool verticalWriting,
  double topReserve = 0,
  double padding = 6,
}) {
  return resolvePopupRect(
    selectionRect: lookupPopupPreviewSelection(
      screen: screen,
      verticalWriting: verticalWriting,
    ),
    screen: screen,
    bottomDocked: bottomDocked,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    padding: padding,
    topReserve: topReserve,
    verticalWriting: verticalWriting,
  );
}

/// 缩小版弹窗长什么样：全部取自弹窗显示偏好，设置一改就跟着变。
@immutable
class LookupPopupPreviewLook {
  const LookupPopupPreviewLook({
    required this.columns,
    required this.nav,
    required this.navLeft,
    required this.navPosition,
    required this.navSize,
    required this.navGroups,
    required this.pinned,
    required this.wrap,
    this.background,
  });

  factory LookupPopupPreviewLook.of(
    PreferencesRepository prefs, {
    required int columns,
    Color? background,
  }) => LookupPopupPreviewLook(
    columns: columns,
    nav: prefs.popupNavDisplay,
    navLeft: prefs.popupNavLeft,
    navPosition: prefs.popupNavPosition / 100,
    navSize: prefs.popupNavSize / 100,
    navGroups: PopupNavGroup.values.where(prefs.popupNavGroupEnabled).toSet(),
    pinned: prefs.popupHeaderButtons.zone(PopupHeaderButtonTier.pinned).length,
    wrap: prefs.popupHeaderOverflowWrap,
    background: background,
  );

  /// 释义最多几列。
  final int columns;
  final PopupNavDisplay nav;
  final bool navLeft;

  /// 跳转条的上下位置，0 = 最上，1 = 最下。
  final double navPosition;

  /// 跳转条的大小倍率，1 = 默认。
  final double navSize;

  /// 跳转条留着哪几组；空 = 没有跳转条。
  final Set<PopupNavGroup> navGroups;

  /// 常驻词头行的按钮数（含跟在词头后面的发音）。
  final int pinned;

  /// 常驻按钮放不下时换第二排。
  final bool wrap;

  /// 用户自定的弹窗底色；null = 跟主题。
  final Color? background;

  @override
  bool operator ==(Object other) =>
      other is LookupPopupPreviewLook &&
      other.columns == columns &&
      other.nav == nav &&
      other.navLeft == navLeft &&
      other.navPosition == navPosition &&
      other.navSize == navSize &&
      setEquals(other.navGroups, navGroups) &&
      other.pinned == pinned &&
      other.wrap == wrap &&
      other.background == background;

  @override
  int get hashCode => Object.hash(
    columns,
    nav,
    navLeft,
    navPosition,
    navSize,
    navSize,
    navGroups,
    pinned,
    wrap,
    background,
  );
}

/// 拖完右下角：只给拖动过的那一维（设置里的数），没拖的为 null——上限可能比屏幕还大，只上下拖时不能
/// 顺手把宽度改成此刻画出来的宽。
typedef LookupPopupResized = void Function({double? width, double? height});

/// 缩小的屏幕 + 被查词 + 缩小版弹窗。随设置实时重建（schema 的 refresh 会重建本行），弹窗
/// 矩形用 [AnimatedPositioned] 过渡，时长走 [fushiMotionDuration]（墨水屏 / 减弱动效归零）。
/// 两套设计系统只换颜色、不换结构。
///
/// 给了 [onResized] 时，离被查词最远的那个角（通常是右下角）有一个可拖的圆点：拖动途中只动
/// 预览，松手才回一次新的最大宽高。键盘用同一页的宽高滑杆。底部停靠的弹窗宽度铺满、高度从
/// 下往上长，没有可拖的角，不画圆点。
class LookupPopupSizePreview extends StatefulWidget {
  const LookupPopupSizePreview({
    required this.maxWidth,
    required this.maxHeight,
    required this.bottomDocked,
    required this.verticalWriting,
    required this.look,
    this.onResized,
    this.uiScale = 1,
    this.sharedHint = false,
    this.maxFrameHeight = 200,
    this.screenOverride,
    super.key,
  });

  /// 已乘 [uiScale] 的最大宽 / 高（逻辑像素）。
  final double maxWidth;
  final double maxHeight;
  final bool bottomDocked;
  final bool verticalWriting;
  final LookupPopupPreviewLook look;

  /// 拖完圆点的新最大宽高（已除掉 [uiScale]，就是偏好里存的数）。null = 只看不拖。
  final LookupPopupResized? onResized;

  /// 界面缩放：弹窗盒子按它放大。
  final double uiScale;

  /// 下面加一行「宽高是所有弹窗共用的」。
  final bool sharedHint;

  /// 缩小的屏幕最多画多高。
  final double maxFrameHeight;

  /// 测试注入；null = 当前窗口（MediaQuery）。
  final Size? screenOverride;

  static const double _maxPreviewWidth = 320;

  @override
  State<LookupPopupSizePreview> createState() => _LookupPopupSizePreviewState();
}

class _LookupPopupSizePreviewState extends State<LookupPopupSizePreview> {
  /// 拖动途中的最大宽高（已乘界面缩放）；null = 没在拖。
  /// 拖动起点（画出来的大小）与走过的距离；null = 没在拖。
  Size? _dragFrom;
  Offset _dragged = Offset.zero;
  double? _dragWidth;
  double? _dragHeight;

  double _clamp(double value, double min, double max) =>
      value.clamp(min * widget.uiScale, max * widget.uiScale);

  void _startResize(Size shown) => setState(() {
    _dragFrom = shown;
    _dragged = Offset.zero;
    _dragWidth = _dragHeight = null;
  });

  /// [delta] 换算到屏幕尺度；哪一维离开起点超过 [slop]（指针走了手抖那么多）才算在拖它。
  void _resizeBy(Offset delta, double slop) {
    _dragged += delta;
    final Size from = _dragFrom!;
    setState(() {
      if (_dragWidth != null || _dragged.dx.abs() >= slop) {
        _dragWidth = _clamp(
          from.width + _dragged.dx,
          kLookupPopupMinWidth,
          kLookupPopupMaxWidth,
        );
      }
      if (_dragHeight != null || _dragged.dy.abs() >= slop) {
        _dragHeight = _clamp(
          from.height + _dragged.dy,
          kLookupPopupMinHeight,
          kLookupPopupMaxHeight,
        );
      }
    });
  }

  void _finishResize() {
    final double? width = _dragWidth;
    final double? height = _dragHeight;
    _endDrag();
    if (width == null && height == null) return;
    double? setting(double? shown) =>
        shown == null ? null : (shown / widget.uiScale).roundToDouble();
    widget.onResized!(width: setting(width), height: setting(height));
  }

  void _endDrag() =>
      setState(() => _dragFrom = _dragWidth = _dragHeight = null);

  @override
  Widget build(BuildContext context) {
    final Size screen = widget.screenOverride ?? MediaQuery.sizeOf(context);
    final double topReserve = widget.screenOverride == null
        ? MediaQuery.paddingOf(context).top
        : 0;
    final Rect selection = lookupPopupPreviewSelection(
      screen: screen,
      verticalWriting: widget.verticalWriting,
    );
    final Rect popup = lookupPopupPreviewRect(
      screen: screen,
      maxWidth: _dragWidth ?? widget.maxWidth,
      maxHeight: _dragHeight ?? widget.maxHeight,
      bottomDocked: widget.bottomDocked,
      verticalWriting: widget.verticalWriting,
      topReserve: topReserve,
    );
    final double columnMin = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => _kColumnMinWidth * 1.5,
      _ => _kColumnMinWidth,
    };
    final bool draggable = widget.onResized != null && !widget.bottomDocked;
    // 拖的是离被查词最远的角：弹窗在词下面 / 右边时就是右下角。
    final bool gripLeft = popup.right <= selection.left;
    final bool gripTop = popup.bottom <= selection.top;

    final ({Rect popup, PopupJumpPlacement? placement, bool tabs, int parts})
    jump = _jumpPreview(
      look: widget.look,
      screen: screen,
      topReserve: topReserve,
      popup: popup,
      selection: selection,
      uiScale: widget.uiScale,
      touch: switch (Theme.of(context).platform) {
        TargetPlatform.android || TargetPlatform.iOS => true,
        _ => false,
      },
    );

    final _PreviewPalette palette = _PreviewPalette.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final TextStyle? caption = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: roles.secondaryLabel);
    final Duration motion = _dragFrom != null
        ? Duration.zero
        : fushiMotionDuration(context, FushiMotion.short);

    return Padding(
      key: const ValueKey<String>('lookup_popup_size_preview'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double safeW = math.max(1, screen.width);
          final double safeH = math.max(1, screen.height);
          final double available = constraints.maxWidth.isFinite
              ? math.min(
                  constraints.maxWidth,
                  LookupPopupSizePreview._maxPreviewWidth,
                )
              : LookupPopupSizePreview._maxPreviewWidth;
          final double scale = math.min(
            available / safeW,
            widget.maxFrameHeight / safeH,
          );
          final Size box = Size(safeW * scale, safeH * scale);
          Rect scaled(Rect r) => Rect.fromLTWH(
            r.left * scale,
            r.top * scale,
            r.width * scale,
            r.height * scale,
          );
          final Rect sel = scaled(selection);
          final Rect pop = scaled(jump.popup);
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Center(
                child: Container(
                  key: const ValueKey<String>(
                    'lookup_popup_size_preview_frame',
                  ),
                  width: box.width,
                  height: box.height,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: palette.frameFill,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: roles.separator),
                  ),
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _TextLinesPainter(
                            color: palette.textLine,
                            vertical: widget.verticalWriting,
                          ),
                        ),
                      ),
                      Positioned.fromRect(
                        rect: sel,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: roles.accent.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      AnimatedPositioned(
                        key: const ValueKey<String>(
                          'lookup_popup_size_preview_popup',
                        ),
                        duration: motion,
                        curve: FushiMotion.standard,
                        left: pop.left,
                        top: pop.top,
                        width: pop.width,
                        height: pop.height,
                        child: CustomPaint(
                          painter: _MiniPopupPainter(
                            look: widget.look,
                            columns: math.min(
                              widget.look.columns,
                              math.max(
                                1,
                                popup.width / widget.uiScale ~/ columnMin,
                              ),
                            ),
                            fill: widget.look.background ?? palette.popupFill,
                            ink: roles.label,
                            faint: roles.secondaryLabel,
                            accent: roles.accent,
                            navInline: jump.parts > 0 && jump.placement == null,
                          ),
                        ),
                      ),
                      if (jump.placement case final PopupJumpPlacement placed)
                        AnimatedPositioned(
                          key: const ValueKey<String>(
                            'lookup_popup_size_preview_jump',
                          ),
                          duration: motion,
                          curve: FushiMotion.standard,
                          left: placed.rect.left * scale,
                          top: placed.rect.top * scale,
                          width: placed.rect.width * scale,
                          height: placed.rect.height * scale,
                          child: IgnorePointer(
                            child: CustomPaint(
                              painter: _MiniJumpPainter(
                                vertical: placed.side.vertical,
                                towardsLeft: placed.side == PopupJumpSide.right,
                                tabs: jump.tabs,
                                parts: jump.parts,
                                fill: palette.navFill,
                                line: roles.separator,
                                ink: roles.secondaryLabel,
                                accent: roles.accent,
                              ),
                            ),
                          ),
                        ),
                      if (draggable)
                        AnimatedPositioned(
                          duration: motion,
                          curve: FushiMotion.standard,
                          // 弹窗贴着屏幕边时圆点收进来一点，不被屏幕框裁掉。
                          left:
                              (gripLeft ? pop.left : pop.right).clamp(
                                _kGripInset,
                                math.max(_kGripInset, box.width - _kGripInset),
                              ) -
                              _kGripHit / 2,
                          top:
                              (gripTop ? pop.top : pop.bottom).clamp(
                                _kGripInset,
                                math.max(_kGripInset, box.height - _kGripInset),
                              ) -
                              _kGripHit / 2,
                          width: _kGripHit,
                          height: _kGripHit,
                          child: _SizeGrip(
                            color: roles.accent,
                            ring: widget.look.background ?? palette.popupFill,
                            cursor: gripLeft == gripTop
                                ? SystemMouseCursors.resizeUpLeftDownRight
                                : SystemMouseCursors.resizeUpRightDownLeft,
                            onStart: () =>
                                // 从看得见的尺寸拖起：上限比屏幕大时也立刻跟手。
                                _startResize(popup.size),
                            onUpdate: (Offset delta) => _resizeBy(
                              Offset(
                                (gripLeft ? -delta.dx : delta.dx) / scale,
                                (gripTop ? -delta.dy : delta.dy) / scale,
                              ),
                              _kDragSlop / scale,
                            ),
                            onEnd: _finishResize,
                            onCancel: _endDrag,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                t.lookup_popup_size_preview_effective(
                  width: popup.width.round(),
                  height: popup.height.round(),
                ),
                key: const ValueKey<String>(
                  'lookup_popup_size_preview_caption',
                ),
                style: caption,
                textAlign: TextAlign.center,
              ),
              if (widget.sharedHint) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  t.lookup_popup_size_shared_hint,
                  style: caption,
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 一维上走过这么多（图上的逻辑像素）才算在拖那一维。
const double _kDragSlop = 4;

/// 圆点的命中区边长。
const double _kGripHit = 44;

/// 圆点中心离屏幕框至少这么远（半径 6 + 描边 + 框线）。
const double _kGripInset = 9;

/// 真弹窗里一列词典至少这么宽，不够就减列（popup.js 的 `DICT_COLUMN_MIN_WIDTH`，触屏放宽到
/// 1.5 倍）。
const double _kColumnMinWidth = 170;

class _SizeGrip extends StatelessWidget {
  const _SizeGrip({
    required this.color,
    required this.ring,
    required this.cursor,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
  });

  final Color color;
  final Color ring;
  final MouseCursor cursor;
  final VoidCallback onStart;
  final ValueChanged<Offset> onUpdate;
  final VoidCallback onEnd;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: MouseRegion(
      cursor: cursor,
      child: RawGestureDetector(
        key: const ValueKey<String>('lookup_popup_size_preview_grip'),
        behavior: HitTestBehavior.opaque,
        gestures: <Type, GestureRecognizerFactory>{
          _ImmediatePan: GestureRecognizerFactoryWithHandlers<_ImmediatePan>(
            _ImmediatePan.new,
            (_ImmediatePan pan) => pan
              ..onStart = ((_) => onStart())
              ..onUpdate = ((DragUpdateDetails d) => onUpdate(d.delta))
              ..onEnd = ((_) => onEnd())
              ..onCancel = onCancel,
          ),
        },
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: ring, width: 1.5),
            ),
            child: const SizedBox.square(dimension: 12),
          ),
        ),
      ),
    ),
  );
}

/// 按下就归它：预览常在可滚动的面板里，等位移过阈会先输给外层的竖向滚动。
class _ImmediatePan extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// 这份设置下跳转条摆在哪、画几格：与真弹窗同一个 [resolvePopupJumpPlacement]。[placement]
/// 为 null 而 [parts] > 0 = 四面都没地方，网页在正文上方自己留一行。
({Rect popup, PopupJumpPlacement? placement, bool tabs, int parts})
_jumpPreview({
  required LookupPopupPreviewLook look,
  required Size screen,
  required double topReserve,
  required Rect popup,
  required Rect selection,
  required double uiScale,
  required bool touch,
}) {
  final PopupJumpConfig config = PopupJumpConfig(
    display: look.nav,
    touch: touch,
    left: look.navLeft,
    groups: look.navGroups,
    scale: uiScale,
    size: look.navSize,
  );
  final List<PopupJumpSegment> segments = popupJumpSegments(
    config,
    PopupJumpState.nominal,
  );
  final bool tabs = look.nav == PopupNavDisplay.tabs;
  if (segments.isEmpty) {
    return (popup: popup, placement: null, tabs: tabs, parts: 0);
  }
  final int dictionaries = PopupJumpState.nominal.dictionaries.length;
  final Rect safe = Rect.fromLTRB(
    0,
    math.min(topReserve, screen.height),
    screen.width,
    screen.height,
  );
  PopupJumpPlacement? place(PopupJumpConfig fitted, Rect card) {
    final PopupJumpMetrics metrics = PopupJumpMetrics.of(fitted);
    PopupJumpExtent extent({required bool vertical}) => metrics.extent(
      display: look.nav,
      segments: segments,
      tabs: dictionaries,
      vertical: vertical,
    );
    return resolvePopupJumpPlacement(
      card: card,
      safe: safe,
      selection: selection,
      left: look.navLeft,
      position: look.navPosition,
      vertical: extent(vertical: true),
      horizontal: extent(vertical: false),
    );
  }

  // 四面都放不下时弹窗让出一条，与真弹窗同一条规则。
  final Rect card = yieldPopupJumpCard(
    card: popup,
    safe: safe,
    selection: selection,
    thickness: PopupJumpMetrics.of(config.withSize(math.min(1, config.size)))
        .extent(
          display: look.nav,
          segments: segments,
          tabs: dictionaries,
          vertical: false,
        )
        .thickness,
    fits: (Rect card) =>
        fitPopupJump(config, (PopupJumpConfig c) => place(c, card)) != null,
  );
  return (
    popup: card,
    placement: fitPopupJump(
      config,
      (PopupJumpConfig c) => place(c, card),
    )?.placement,
    tabs: tabs,
    parts: tabs
        ? segments.contains(PopupJumpSegment.dictionaries)
              ? dictionaries
              : segments.length
        : segments.length,
  );
}

/// 缩小版跳转条：竖条每段是一枚胶囊，上下箭头夹一个读数；书签是一列长短不一的小条。
class _MiniJumpPainter extends CustomPainter {
  const _MiniJumpPainter({
    required this.vertical,
    required this.towardsLeft,
    required this.tabs,
    required this.parts,
    required this.fill,
    required this.line,
    required this.ink,
    required this.accent,
  });

  final bool vertical;

  /// 卡片在左边：书签从左缘伸出来。
  final bool towardsLeft;
  final bool tabs;
  final int parts;
  final Color fill;
  final Color line;
  final Color ink;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect box = Offset.zero & size;
    final Radius round = Radius.circular(
      tabs ? 2 : math.min(size.width, size.height) / 2,
    );
    canvas
      ..drawRRect(RRect.fromRectAndRadius(box, round), Paint()..color = fill)
      ..drawRRect(
        RRect.fromRectAndRadius(box, round).deflate(0.25),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = line,
      );
    final double length = vertical ? size.height : size.width;
    final double cross = vertical ? size.width : size.height;
    // 沿排列方向 [along]、垂直方向 [across] 的一小条。
    void mark(
      double along,
      double span,
      double across,
      double w,
      Color color,
    ) => canvas.drawRRect(
      RRect.fromRectAndRadius(
        vertical
            ? Rect.fromLTWH(across, along, w, span)
            : Rect.fromLTWH(along, across, span, w),
        const Radius.circular(1),
      ),
      Paint()..color = color,
    );
    if (tabs) {
      final double step = length / parts;
      for (int i = 0; i < parts; i++) {
        final bool current = i == 1 || parts == 1;
        final double w = cross * (!vertical || current ? 0.84 : 0.66);
        mark(
          step * i + step * 0.2,
          step * 0.6,
          !vertical || towardsLeft ? cross * 0.08 : cross * 0.92 - w,
          w,
          current ? accent : ink.withValues(alpha: 0.4),
        );
      }
      return;
    }
    final double step = length / (parts * 3);
    for (int i = 0; i < parts * 3; i++) {
      final bool readout = i % 3 == 1;
      final double w = cross * (readout ? 0.6 : 0.3);
      mark(
        step * (i + 0.5) - math.min(1.2, step * 0.2),
        math.min(2.4, step * 0.4),
        (cross - w) / 2,
        w,
        readout ? accent : ink,
      );
    }
  }

  @override
  bool shouldRepaint(_MiniJumpPainter old) =>
      old.vertical != vertical ||
      old.towardsLeft != towardsLeft ||
      old.tabs != tabs ||
      old.parts != parts ||
      old.fill != fill ||
      old.line != line ||
      old.ink != ink ||
      old.accent != accent;
}

/// 缩小版弹窗：词头行（词、按钮、「⋯」）、释义列。只表达结构与配色，不画真字；跳转条在卡片外面，
/// 见 [_MiniJumpPainter]。
class _MiniPopupPainter extends CustomPainter {
  const _MiniPopupPainter({
    required this.look,
    required this.columns,
    required this.fill,
    required this.ink,
    required this.faint,
    required this.accent,
    required this.navInline,
  });

  final LookupPopupPreviewLook look;

  /// 这么宽的弹窗实际排几列。
  final int columns;
  final Color fill;
  final Color ink;
  final Color faint;
  final Color accent;

  /// 卡片四面都放不下跳转条：正文上方留出一行。
  final bool navInline;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 8 || size.height < 8) return;
    final Rect box = Offset.zero & size;
    final RRect shell = RRect.fromRectAndRadius(box, const Radius.circular(6));
    canvas
      ..drawRRect(shell, Paint()..color = fill)
      ..save()
      ..clipRRect(shell);
    // 弹窗在预览里越大，里面的笔画也粗一点。
    final double u = (size.shortestSide / 90).clamp(0.8, 1.6);
    void bar(double left, double top, double width, double height, Color c) =>
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(left, top, math.max(0, width), height),
            Radius.circular(height / 2),
          ),
          Paint()..color = c,
        );
    final double pad = 7 * u;

    // 词头行：词 + 发音在左，常驻按钮和「⋯」在右。
    final double headMid = 9 * u;
    final double wordWidth = math.min(34 * u, size.width * 0.3);
    bar(pad, headMid - 3 * u, wordWidth, 6 * u, ink);
    final double dot = 2.6 * u;
    final double step = 8 * u;
    canvas.drawCircle(
      Offset(pad + wordWidth + step * 0.8, headMid),
      dot * 0.8,
      Paint()..color = faint,
    );
    // 「⋯」占一格，发音跟在词头后面不占。
    final int buttons = math.max(1, look.pinned - 1);
    final double free = size.width - pad * 2 - wordWidth - step * 2;
    final int fits = math.max(1, (free / step).floor() - 1);
    final int inline = math.min(buttons, fits);
    double x = size.width - pad - dot;
    for (int i = -1; i <= 1; i++) {
      canvas.drawCircle(
        Offset(x + i * 2 * u, headMid),
        0.8 * u,
        Paint()..color = faint,
      );
    }
    void dots(int count, double y, {required bool lead}) {
      for (int i = 0; i < count; i++) {
        x -= step;
        final bool mine = lead && i == 0;
        canvas.drawCircle(
          Offset(x, y),
          mine ? dot * 1.25 : dot,
          Paint()..color = mine ? accent : faint.withValues(alpha: 0.55),
        );
      }
    }

    dots(inline, headMid, lead: true);
    double bodyTop = headMid + 9 * u;
    if (look.wrap && buttons > inline) {
      x = size.width - pad + step - dot;
      dots(math.min(buttons - inline, fits + 1), bodyTop, lead: false);
      bodyTop += 8 * u;
    }

    if (navInline) {
      bar(pad, bodyTop - 2 * u, size.width - pad * 2, 5 * u, accent);
      bodyTop += 8 * u;
    }
    final double left = pad;
    final double right = size.width - pad;

    // 释义：每列一个词典名加几行字。
    final double gap = 7 * u;
    final double width = (right - left - gap * (columns - 1)) / columns;
    const List<double> lines = <double>[1, 0.86, 0.94, 0.6];
    for (int c = 0; c < columns; c++) {
      final double cx = left + c * (width + gap);
      double y = bodyTop;
      for (int block = 0; y < size.height; block++) {
        bar(cx, y, width * (block.isEven ? 0.42 : 0.55), 3 * u, accent);
        y += 6 * u;
        for (final double w in lines.take(2 + (c + block) % 3)) {
          bar(cx, y, width * w, 2 * u, faint.withValues(alpha: 0.45));
          y += 4.6 * u;
        }
        y += 4 * u;
      }
    }

    canvas
      ..restore()
      ..drawRRect(
        shell.deflate(0.6),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = accent,
      );
  }

  @override
  bool shouldRepaint(_MiniPopupPainter old) =>
      old.look != look ||
      old.columns != columns ||
      old.fill != fill ||
      old.ink != ink ||
      old.faint != faint ||
      old.accent != accent ||
      old.navInline != navInline;
}

/// 预览屏幕里的「正文」：横排画行、竖排画列，只是示意。
class _TextLinesPainter extends CustomPainter {
  const _TextLinesPainter({required this.color, required this.vertical});

  final Color color;
  final bool vertical;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()..color = color;
    const double inset = 8;
    const double thickness = 3;
    const double gap = 7;
    if (vertical) {
      for (
        double x = size.width - inset - thickness;
        x > inset;
        x -= thickness + gap
      ) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, inset, thickness, size.height - inset * 2),
            const Radius.circular(1.5),
          ),
          paint,
        );
      }
      return;
    }
    for (double y = inset; y < size.height - inset; y += thickness + gap) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(inset, y, size.width - inset * 2, thickness),
          const Radius.circular(1.5),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_TextLinesPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.vertical != vertical;
}

/// 预览缩略图的面色：屏幕底、屏幕上的正文、弹窗卡面（与真弹窗同一底色）、跳转条。
@immutable
class _PreviewPalette implements FushiSkinStyle {
  const _PreviewPalette({
    required this.frameFill,
    required this.textLine,
    required this.popupFill,
    required this.navFill,
  });

  factory _PreviewPalette.of(BuildContext context) =>
      fushiStyleBySkin<_PreviewPalette>(
        context,
        material: () {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return _PreviewPalette(
            frameFill: scheme.surfaceContainerLow,
            textLine: scheme.outlineVariant,
            popupFill: scheme.surface,
            navFill: scheme.primaryContainer,
          );
        },
        apple: () {
          final FushiAppleColors apple = appleColorsOf(context);
          return _PreviewPalette(
            frameFill: apple.groupedBackground,
            textLine: apple.tertiaryFill,
            popupFill: apple.secondaryGroupedBackground,
            navFill: apple.fill,
          );
        },
      );

  final Color frameFill;
  final Color textLine;
  final Color popupFill;
  final Color navFill;
}
