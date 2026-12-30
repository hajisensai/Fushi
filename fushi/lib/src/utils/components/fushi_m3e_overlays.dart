import 'dart:async';
import 'dart:math' as math;

import 'dart:ui' show SemanticsRole;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveIndicator;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_choice_search.dart';
import 'package:fushi/src/utils/components/fushi_compact_landscape.dart';
import 'package:fushi/src/utils/components/fushi_confirm_popover.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiDisclosureChevron;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiLinearProgressIndicator;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart'
    show FushiTextFieldControl;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

// ===========================================================================
// M3 Expressive 浮层（对话框 / 底部弹层 / 菜单）的共享原语与标准模板
// （用户 2026-10-05「对话框和底部弹窗也统一成 m3e」）。
//
// - 动效：对话框 = 弹簧缩放 + 淡入（[FushiDialogRoute]，由 showAppDialog 统一
//   推）；底部弹层 / 菜单 = 近临界阻尼弹簧（无可见过冲，避免弹层底边露缝）。
//   墨水屏与系统「减弱动态效果」下全部瞬间到位。
// - 形状：M3E 形状库里的「饼干 / 花瓣 / 太阳」装饰形（[FushiExpressiveShape]），
//   对话框图标 hero 用它做底（[FushiDialogHeroIcon]）。
// - 模板：确认 / 文本输入 / 单选 / 多选 / 进度五种标准对话框，全部经
//   showAppDialog + FushiAlertDialog / FushiSimpleDialog：Material 设计系统出
//   M3E，Apple 设计系统自动出 iOS alert / macOS sheet（同一 API）。
// ===========================================================================

// M3 Expressive 浮层动效（用户 2026-10-05「对话框和底部弹窗也统一成 m3e」）：
// 进场走弹簧（[FushiSpringCurve]），退场走 emphasizedAccelerate 快速收回。
// - 对话框：expressive default spatial（stiffness 380、阻尼 0.72，约 4% 回弹），
//   由 FushiDialogRoute 用作缩放曲线（淡入另走 emphasizedDecelerate 前 40%）；
// - 底部弹层：近临界阻尼（0.92，过冲 < 0.2%，弹层底边不离开屏幕底）；
// - 菜单：fast spatial（stiffness 800、阻尼 0.9），下拉展开不越界。

/// 对话框进场时长（弹簧在此时长内基本静止）。
const Duration fushiDialogEnterDuration = Duration(milliseconds: 450);

/// 浮层（对话框 / Apple 对话框）退场时长：快于进场，避免关窗拖泥带水。
const Duration fushiOverlayExitDuration = Duration(milliseconds: 180);

/// 底部弹层进场时长（M3E 与 Apple 两套弹簧都按它截断）。
const Duration fushiSheetEnterDuration = Duration(milliseconds: 420);

/// Apple 对话框进出场时长（临界阻尼弹簧约 0.21 秒落定）。
const Duration fushiAppleDialogDuration = Duration(milliseconds: 220);

const AnimationStyle fushiM3eDialogAnimationStyle = AnimationStyle(
  curve: FushiSpringCurve(
    stiffness: 380,
    dampingRatio: 0.72,
    duration: fushiDialogEnterDuration,
  ),
  duration: fushiDialogEnterDuration,
  reverseCurve: Easing.emphasizedAccelerate,
  reverseDuration: fushiOverlayExitDuration,
);

const AnimationStyle fushiM3eSheetAnimationStyle = AnimationStyle(
  curve: FushiSpringCurve(
    stiffness: 380,
    dampingRatio: 0.92,
    duration: fushiSheetEnterDuration,
  ),
  duration: fushiSheetEnterDuration,
  reverseCurve: Easing.emphasizedAccelerate,
  reverseDuration: Durations.medium1,
);

const AnimationStyle fushiM3eMenuAnimationStyle = AnimationStyle(
  curve: FushiSpringCurve(
    stiffness: 800,
    dampingRatio: 0.9,
    duration: Durations.medium2,
  ),
  duration: Durations.medium2,
  reverseCurve: Easing.emphasizedAccelerate,
  reverseDuration: Durations.short2,
);

/// Apple 设计系统的对话框进出场：只淡入淡出、不缩放（iOS 26 / macOS 26 的
/// alert 不弹簧放大），曲线是临界阻尼弹簧（Apple effects default：刚度
/// 986.96、阻尼比 1，约 0.21 秒落定，绝不过冲）。[FushiDialogRoute] 在 Apple
/// 下自动换用它。
const AnimationStyle fushiAppleDialogAnimationStyle = AnimationStyle(
  curve: FushiSpringCurve(
    stiffness: 986.96,
    dampingRatio: 1,
    duration: fushiAppleDialogDuration,
  ),
  duration: fushiAppleDialogDuration,
  reverseCurve: FushiSpringCurve(
    stiffness: 986.96,
    dampingRatio: 1,
    duration: fushiAppleDialogDuration,
  ),
  reverseDuration: fushiOverlayExitDuration,
);

/// Apple 设计系统的底部弹层进场：临界阻尼弹簧（SwiftUI 感知时长 0.4 秒、
/// bounce 0 → 刚度 (2π/0.4)² ≈ 246.74），没有 M3E 的近临界回弹。
const AnimationStyle fushiAppleSheetAnimationStyle = AnimationStyle(
  curve: FushiSpringCurve(
    stiffness: 246.74,
    dampingRatio: 1,
    duration: fushiSheetEnterDuration,
  ),
  duration: fushiSheetEnterDuration,
  reverseCurve: Easing.emphasizedAccelerate,
  reverseDuration: Durations.medium1,
);

/// 当前设计系统的底部弹层动效：Apple → [fushiAppleSheetAnimationStyle]，
/// 其余 → [fushiM3eSheetAnimationStyle]。系统「减弱动态效果」由调用方处理。
AnimationStyle fushiSheetAnimationStyleOf(BuildContext context) {
  return usesAppleControls(context)
      ? fushiAppleSheetAnimationStyle
      : fushiM3eSheetAnimationStyle;
}

/// 把一个弹簧（[stiffness]、阻尼比 [dampingRatio]、质量 1）按 [duration] 归一化
/// 成 [Curve]：t=1 时弹簧应已基本静止（时长取到弹簧 settle 之后）。欠阻尼时
/// 中途会越过 1（回弹），调用方自己决定能否承受过冲。进场曲线用它代替定时
/// 缓动，是 M3E「spring 物理动效」在 [AnimationStyle] 体系里的落点。
class FushiSpringCurve extends Curve {
  const FushiSpringCurve({
    required this.stiffness,
    required this.dampingRatio,
    required this.duration,
  }) : assert(dampingRatio > 0);

  final double stiffness;
  final double dampingRatio;
  final Duration duration;

  @override
  double transform(double t) {
    // 弹簧在 t=1 时只是「基本」静止（残差 < 1%）；端点钉死，免得路由完成后
    // 停在 0.997 这类值上。
    if (t == 0.0 || t == 1.0) return t;
    return transformInternal(t);
  }

  @override
  double transformInternal(double t) {
    final double omega = math.sqrt(stiffness);
    final double tau =
        t * duration.inMicroseconds / Duration.microsecondsPerSecond;
    final double zeta = dampingRatio;
    if (zeta >= 1) {
      return 1 - (1 + omega * tau) * math.exp(-omega * tau);
    }
    final double omegaD = omega * math.sqrt(1 - zeta * zeta);
    final double envelope = math.exp(-zeta * omega * tau);
    return 1 -
        envelope *
            (math.cos(omegaD * tau) +
                zeta * omega / omegaD * math.sin(omegaD * tau));
  }
}

/// M3E 浮层动效的时长与弹簧参数（唯一真相源）。
abstract final class FushiOverlayMotion {
  /// 对话框进场缩放起点。
  static const double dialogScaleFrom = 0.86;

  /// 对话框退场缩放终点（略缩、快速淡出）。
  static const double dialogScaleTo = 0.94;

  /// hero 图标进场的弹簧（与对话框同一条）。
  static Curve get heroSpring => fushiM3eDialogAnimationStyle.curve!;
  static Duration get heroDuration => fushiM3eDialogAnimationStyle.duration!;
}

/// M3 规范的模态遮罩：scrim @32%。墨水屏交回框架默认（black54，面板边界靠
/// 遮罩明暗区分）。
Color fushiModalScrimColor(BuildContext context) {
  if (isEinkTheme(context)) return Colors.black54;
  return Theme.of(context).colorScheme.scrim.withValues(alpha: 0.32);
}

/// M3E 对话框路由：[DialogRoute] 的全部语义（安全区、主题捕获、遮罩、Esc
/// 关闭、焦点闭环、命名路由语义）原样保留，只把进出场换成「弹簧缩放 + 淡入」：
/// 进场按 [animationStyle] 的弹簧曲线从 [FushiOverlayMotion.dialogScaleFrom]
/// 弹到 1（带轻微回弹），淡入只占前 40%；退场缩到
/// [FushiOverlayMotion.dialogScaleTo] 并快速淡出。[reduceMotion]（墨水屏 /
/// 减弱动态效果）时无动画。Apple 设计系统（按 [context] 判定）下不缩放、不
/// 回弹：改用 [fushiAppleDialogAnimationStyle] 整体淡入淡出。
class FushiDialogRoute<T> extends DialogRoute<T> {
  FushiDialogRoute({
    required super.context,
    required super.builder,
    super.themes,
    super.barrierColor,
    super.barrierDismissible,
    super.barrierLabel,
    super.useSafeArea,
    super.settings,
    super.requestFocus,
    super.anchorPoint,
    super.traversalEdgeBehavior,
    super.fullscreenDialog,
    AnimationStyle animationStyle = fushiM3eDialogAnimationStyle,
    this.reduceMotion = false,
  }) : _apple = usesAppleControls(context),
       _style = _resolveStyle(context, reduceMotion, animationStyle),
       super(
         animationStyle: _resolveStyle(context, reduceMotion, animationStyle),
       );

  final bool reduceMotion;

  /// 推路由时的设计系统：Apple 只淡入淡出（不缩放）。
  final bool _apple;
  final AnimationStyle _style;

  static AnimationStyle _resolveStyle(
    BuildContext context,
    bool reduceMotion,
    AnimationStyle animationStyle,
  ) {
    if (reduceMotion) return AnimationStyle.noAnimation;
    return usesAppleControls(context)
        ? fushiAppleDialogAnimationStyle
        : animationStyle;
  }

  // 时长门控在消费处（与 fushiMotionEnabled 同一判据），不只靠调用方传 reduceMotion。
  @override
  Duration get transitionDuration =>
      fushiRouteMotionDuration(this, super.transitionDuration);

  @override
  Duration get reverseTransitionDuration => fushiRouteMotionDuration(
    this,
    _style.reverseDuration ?? super.transitionDuration,
  );

  CurvedAnimation? _scale;
  CurvedAnimation? _fade;
  Animation<double>? _parent;

  void _ensure(Animation<double> animation) {
    if (_parent == animation) return;
    _scale?.dispose();
    _fade?.dispose();
    _parent = animation;
    _scale = CurvedAnimation(
      parent: animation,
      curve: _style.curve ?? Easing.emphasizedDecelerate,
      reverseCurve: _style.reverseCurve ?? Easing.emphasizedAccelerate,
    );
    _fade = CurvedAnimation(
      parent: animation,
      curve: _apple
          ? (_style.curve ?? Easing.emphasizedDecelerate)
          : const Interval(0, 0.4, curve: Easing.emphasizedDecelerate),
      reverseCurve: _style.reverseCurve ?? Easing.emphasizedAccelerate,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (reduceMotion) return child;
    _ensure(animation);
    final CurvedAnimation scale = _scale!;
    final CurvedAnimation fade = _fade!;
    if (_apple) {
      // Apple：只淡入淡出，没有缩放弹出。
      return AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (BuildContext context, Widget? child) =>
            Opacity(opacity: fade.value.clamp(0.0, 1.0), child: child),
      );
    }
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (BuildContext context, Widget? child) {
        final bool reversing = animation.status == AnimationStatus.reverse;
        final double from = reversing
            ? FushiOverlayMotion.dialogScaleTo
            : FushiOverlayMotion.dialogScaleFrom;
        final double s = from + (1 - from) * scale.value;
        return Opacity(
          opacity: fade.value.clamp(0.0, 1.0),
          child: Transform.scale(scale: s, child: child),
        );
      },
    );
  }

  @override
  void dispose() {
    _scale?.dispose();
    _fade?.dispose();
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// 底部弹层（Material / M3E）
// ---------------------------------------------------------------------------

/// 宽于此（逻辑像素）时 adaptiveModalSheet 不再从底部抽出，而是居中浮动面板。
const double kFushiSheetWideBreakpoint = 600;

/// 窗口高度低于此（横屏手机）时，宽屏浮动面板把竖向留白收紧，给内容多留高度。
/// 与横屏矮窗口判定（[kFushiCompactLandscapeMaxHeight]）同一阈值。
const double kFushiSheetShortWindowHeight = kFushiCompactLandscapeMaxHeight;

/// 窄屏两档高度：半屏档占屏高比例。
const double kFushiSheetHalfFraction = 0.55;

/// 窄屏两档高度：展开档 / 一般封顶占屏高比例（留出状态栏）。
const double kFushiSheetFullFraction = 0.92;

/// M3E 底部弹层本体（窄屏）：自绘拖动条、软键盘抬升、高度封顶与可选两档高度。
/// 只在拖动条区域接两档手势；内容区的滚动不受影响。
class FushiM3eSheetBody extends StatefulWidget {
  const FushiM3eSheetBody({
    super.key,
    required this.child,
    this.showDragHandle = true,
    this.expandable = false,
    this.dragToDismiss = true,
  });

  final Widget child;
  final bool showDragHandle;
  final bool expandable;

  /// 拖动条在收起档下拉是否关闭弹层（`adaptiveModalSheet` 的 isDismissible）；
  /// false 时下拉只收回展开档，不关闭。
  final bool dragToDismiss;

  @override
  State<FushiM3eSheetBody> createState() => _FushiM3eSheetBodyState();
}

class _FushiM3eSheetBodyState extends State<FushiM3eSheetBody> {
  bool _expanded = false;
  double _dragDy = 0;

  void _onDragEnd(DragEndDetails details) {
    final double velocity = details.primaryVelocity ?? 0;
    final double dy = _dragDy;
    _dragDy = 0;
    if (dy < -40 || velocity < -600) {
      if (!_expanded) setState(() => _expanded = true);
    } else if (dy > 40 || velocity > 600) {
      if (_expanded) {
        setState(() => _expanded = false);
      } else if (widget.dragToDismiss) {
        Navigator.of(context).maybePop();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final MediaQueryData media = MediaQuery.of(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double screenH = media.size.height;
    final double cap = widget.expandable && !_expanded
        ? screenH * kFushiSheetHalfFraction
        : screenH * kFushiSheetFullFraction;
    Widget handle = Semantics(
      button: widget.expandable,
      label: widget.expandable
          ? MaterialLocalizations.of(context).expansionTileCollapsedHint
          : null,
      child: SizedBox(
        height: kMinInteractiveDimension,
        child: Center(
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.short),
            width: _expanded ? 48 : 32,
            height: 4,
            decoration: BoxDecoration(
              color: cs.onSurfaceVariant.withValues(alpha: 0.4),
              borderRadius: const BorderRadius.all(Radius.circular(2)),
            ),
          ),
        ),
      ),
    );
    if (widget.expandable) {
      handle = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (DragUpdateDetails d) =>
            _dragDy += d.primaryDelta ?? 0,
        onVerticalDragEnd: _onDragEnd,
        onTap: () => setState(() => _expanded = !_expanded),
        child: handle,
      );
    }
    Widget body = widget.showDragHandle
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              handle,
              Flexible(child: widget.child),
            ],
          )
        : widget.child;
    body = TweenAnimationBuilder<double>(
      tween: Tween<double>(end: cap),
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: fushiM3eSheetAnimationStyle.curve!,
      child: body,
      builder: (BuildContext context, double maxHeight, Widget? child) {
        final Widget capped = ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: child,
        );
        // 展开档撑满档高（内容少也不回缩），收起 / 普通档随内容。
        return widget.expandable && _expanded
            ? SizedBox(height: maxHeight, child: capped)
            : capped;
      },
    );
    // 软键盘弹出：整块弹层抬到键盘上方（BottomSheet 自己不让位）。
    return AnimatedPadding(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: body,
      ),
    );
  }
}

/// M3E 宽屏弹层：居中浮动面板（圆角 28、最宽 640、最高 86% 屏高；横屏矮窗口放宽到
/// [fushiCompactLandscapeMaxWidth] / 整屏减留白，拍板台 MANKlxTTpV），
/// surfaceContainerLow 底（毛玻璃档换玻璃表面）；内容外包 [FushiDialogScope]。
class FushiM3eFloatingSheet extends StatelessWidget {
  const FushiM3eFloatingSheet({
    super.key,
    required this.child,
    this.frosted = false,
  });

  final Widget child;
  final bool frosted;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final MediaQueryData media = MediaQuery.of(context);
    final bool eink = isEinkTheme(context);
    const BorderRadius radius = BorderRadius.all(Radius.circular(28));
    // 横屏手机弹出软键盘后整窗只剩 ~180dp：上下各 24 的留白再吃掉 48，面板就几乎
    // 没有可用高度。矮窗口把竖向留白收到 8。
    final double verticalMargin =
        media.size.height < kFushiSheetShortWindowHeight ? 8 : 24;
    final Widget content = Material(
      type: MaterialType.transparency,
      child: FushiDialogScope(child: child),
    );
    final Widget surface = frosted
        ? FushiGlassSurface(
            borderRadius: radius,
            baseColor: FushiDesignTokens.of(context).surfaces.group,
            child: content,
          )
        : Material(
            color: cs.surfaceContainerLow,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: content,
          );
    return Semantics(
      role: SemanticsRole.dialog,
      child: AnimatedPadding(
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        padding:
            media.viewInsets +
            EdgeInsets.symmetric(horizontal: 24, vertical: verticalMargin),
        child: MediaQuery.removeViewInsets(
          context: context,
          removeLeft: true,
          removeTop: true,
          removeRight: true,
          removeBottom: true,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: math.min(480, media.size.width - 48),
                maxWidth: fushiCompactLandscapeMaxWidth(media.size, 640),
                maxHeight:
                    media.size.height *
                    fushiCompactLandscapeHeightFraction(media.size, 0.86),
              ),
              child: surface,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// M3E 形状库（装饰形）
// ---------------------------------------------------------------------------

/// M3E 形状库里用作装饰底的几种形状（官方 [MaterialShapes] 的子集，见
/// [FushiExpressiveShape.polygon]）。
enum FushiExpressiveShape {
  /// 圆。
  circle,

  /// 4 瓣饼干（四叶草式圆角方）。
  cookie4,

  /// 6 瓣饼干。
  cookie6,

  /// 9 瓣饼干（M3E 加载指示器 / 图标底最常见的那一枚）。
  cookie9,

  /// 8 瓣花。
  flower,

  /// 太阳（12 个浅尖角）。
  sunny,
}

/// [FushiExpressiveShape] 对应的官方 M3E 形状。
extension FushiExpressiveShapePolygon on FushiExpressiveShape {
  RoundedPolygon get polygon => switch (this) {
    FushiExpressiveShape.circle => MaterialShapes.circle,
    FushiExpressiveShape.cookie4 => MaterialShapes.cookie4Sided,
    FushiExpressiveShape.cookie6 => MaterialShapes.cookie6Sided,
    FushiExpressiveShape.cookie9 => MaterialShapes.cookie9Sided,
    FushiExpressiveShape.flower => MaterialShapes.flower,
    FushiExpressiveShape.sunny => MaterialShapes.sunny,
  };
}

/// 把 [FushiExpressiveShape] 画成 [OutlinedBorder]，可直接给 [ShapeDecoration]
/// / [Material.shape] / 裁剪用。[rotation] 为弧度。
class FushiExpressiveShapeBorder extends OutlinedBorder {
  const FushiExpressiveShapeBorder(this.shape, {super.side, this.rotation = 0});

  final FushiExpressiveShape shape;
  final double rotation;

  Path _path(Rect rect) {
    if (shape == FushiExpressiveShape.circle) {
      return Path()..addOval(rect);
    }
    final Path path = MaterialShapeBorder(
      shape: shape.polygon,
      squash: 1,
    ).getOuterPath(rect);
    if (rotation == 0) return path;
    final Offset c = rect.center;
    final Matrix4 spin = Matrix4.identity()
      ..translateByDouble(c.dx, c.dy, 0, 1)
      ..rotateZ(rotation)
      ..translateByDouble(-c.dx, -c.dy, 0, 1);
    return path.transform(spin.storage);
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _path(rect.deflate(side.width));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width == 0) return;
    canvas.drawPath(_path(rect.deflate(side.width / 2)), side.toPaint());
  }

  @override
  ShapeBorder scale(double t) => FushiExpressiveShapeBorder(
    shape,
    side: side.scale(t),
    rotation: rotation,
  );

  @override
  FushiExpressiveShapeBorder copyWith({
    BorderSide? side,
    FushiExpressiveShape? shape,
    double? rotation,
  }) => FushiExpressiveShapeBorder(
    shape ?? this.shape,
    side: side ?? this.side,
    rotation: rotation ?? this.rotation,
  );

  @override
  bool operator ==(Object other) =>
      other is FushiExpressiveShapeBorder &&
      other.shape == shape &&
      other.side == side &&
      other.rotation == rotation;

  @override
  int get hashCode => Object.hash(shape, side, rotation);
}

/// 对话框图标 hero 的色调。
enum FushiHeroTone {
  /// secondaryContainer 底（默认）。
  neutral,

  /// primaryContainer 底（强调 / 成功）。
  primary,

  /// tertiaryContainer 底（提示 / 新功能）。
  tertiary,

  /// errorContainer 底（破坏性操作 / 错误）。
  destructive,
}

/// 对话框图标 hero：借 Cupertino 对话框外壳的外观（[usesAppleControls]：Apple 与
/// Fushi）只画单色图标——iOS / macOS 的 alert 不画装饰底；墨水屏的 M3E 对话框画
/// [size] 见方的形状库装饰底（[_FushiHeroPlate]）。
///
/// 只放在对话框里。整页的大图标用 [FushiPageHeroIcon]：页面不跟着对话框换皮，拿本
/// 组件当页面头图，Fushi 外观下会只剩一枚小图标（BUG-6908），所以 [size] 有上限。
class FushiDialogHeroIcon extends StatelessWidget {
  const FushiDialogHeroIcon({
    super.key,
    this.icon,
    this.child,
    this.tone = FushiHeroTone.neutral,
    this.shape = FushiExpressiveShape.cookie9,
    this.size = 64,
    this.color,
  }) : assert(icon != null || child != null),
       assert(size <= 64, '整页头图用 FushiPageHeroIcon');

  final IconData? icon;

  /// 调用方自带的图标 widget（[icon] 为空时用）；颜色 / 尺寸经 [IconTheme] 给。
  final Widget? child;
  final FushiHeroTone tone;
  final FushiExpressiveShape shape;
  final double size;

  /// 调用方显式给的前景色（如 `iconColor: cs.error`）：底色取它的 16% 淡染，
  /// 优先于 [tone]。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final Widget glyph = icon != null ? FushiIcon(icon) : child!;
    if (usesAppleControls(context)) {
      return _heroGlyph(context, glyph: glyph, tone: tone, color: color);
    }
    return _FushiHeroPlate(
      glyph: glyph,
      tone: tone,
      shape: shape,
      size: size,
      color: color,
    );
  }
}

/// 整页头图的大图标（新手引导每步、数据迁移 / 备份导入的全屏状态页）。
///
/// 页面归 Fushi / Apple 两套设计各画各的（[isGlassDesign]），不跟对话框外壳走：
/// Fushi 与墨水屏恒画 [size] 见方的形状库装饰底，Apple 只画单色图标。
class FushiPageHeroIcon extends StatelessWidget {
  const FushiPageHeroIcon({
    super.key,
    required this.icon,
    this.tone = FushiHeroTone.primary,
    this.size = 96,
    this.appleGlyphColor,
  });

  final IconData icon;
  final FushiHeroTone tone;
  final double size;

  /// 只给 Apple 外观的单色字形色（优先于 [tone] 推导）：状态字形用系统色（完成 =
  /// 系统绿……），装饰底仍按 [tone] 取色。
  final Color? appleGlyphColor;

  @override
  Widget build(BuildContext context) {
    final Widget glyph = FushiIcon(icon);
    if (isGlassDesign(context)) {
      return _heroGlyph(
        context,
        glyph: glyph,
        tone: tone,
        color: appleGlyphColor,
      );
    }
    return _FushiHeroPlate(glyph: glyph, tone: tone, size: size);
  }
}

/// 不带装饰底的单色 hero 图标。
Widget _heroGlyph(
  BuildContext context, {
  required Widget glyph,
  required FushiHeroTone tone,
  Color? color,
}) => IconTheme.merge(
  data: IconThemeData(
    size: 28,
    color:
        color ??
        (tone == FushiHeroTone.destructive
            ? appleColorsOf(context).destructive
            : Theme.of(context).colorScheme.primary),
  ),
  child: glyph,
);

/// [size] 见方的形状库装饰底（默认 9 瓣饼干）+ 居中图标，进场时弹簧放大并轻转
/// （减弱动态效果下静止），墨水屏改描边。画不画由上面两个组件按各自的设计系统判据
/// 决定，这里不再判。
class _FushiHeroPlate extends StatelessWidget {
  const _FushiHeroPlate({
    required this.glyph,
    required this.tone,
    required this.size,
    this.shape = FushiExpressiveShape.cookie9,
    this.color,
  });

  final Widget glyph;
  final FushiHeroTone tone;
  final FushiExpressiveShape shape;
  final double size;
  final Color? color;

  (Color, Color) _colors(ColorScheme cs) {
    if (color != null) {
      return (
        Color.alphaBlend(color!.withValues(alpha: 0.16), cs.surface),
        color!,
      );
    }
    return switch (tone) {
      FushiHeroTone.neutral => (cs.secondaryContainer, cs.onSecondaryContainer),
      FushiHeroTone.primary => (cs.primaryContainer, cs.onPrimaryContainer),
      FushiHeroTone.tertiary => (cs.tertiaryContainer, cs.onTertiaryContainer),
      FushiHeroTone.destructive => (cs.errorContainer, cs.onErrorContainer),
    };
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final (Color bg, Color fg) = _colors(cs);
    final bool eink = isEinkTheme(context);
    // 对话框的图标槽给的是横向撑满的紧约束：不居中的话饼干形会被拉成一条横带。
    final Widget body = Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: eink ? cs.surface : bg,
            shape: FushiExpressiveShapeBorder(
              shape,
              side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
            ),
          ),
          child: Center(
            child: IconTheme.merge(
              data: IconThemeData(
                size: size * 0.44,
                color: eink ? cs.onSurface : fg,
              ),
              child: glyph,
            ),
          ),
        ),
      ),
    );
    // BUG-3211：[AlertDialog] 把 icon 槽放进 `CrossAxisAlignment.stretch` 的 Column，
    // 给的是**紧**宽约束——裸 `SizedBox.square` 会被撑成「满宽 × size 高」，饼干被
    // 拉成横贯对话框的黄色波浪条、图标缩在正中（用户报「顶部奇怪的 99」）。外包
    // Center 把紧约束放松，底板才真是 [size] 见方。
    if (!fushiMotionEnabled(context)) return Center(child: body);
    return Center(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: 1),
        duration: fushiMotionDuration(context, FushiOverlayMotion.heroDuration),
        curve: FushiOverlayMotion.heroSpring,
        child: body,
        builder: (BuildContext context, double v, Widget? child) =>
            Transform.rotate(
              angle: (1 - v) * -0.35,
              child: Transform.scale(scale: 0.5 + 0.5 * v, child: child),
            ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 标准模板
// ---------------------------------------------------------------------------

/// 动作按钮的语义：决定 M3E 下的按钮变体（主操作 filled、次要 text、破坏性
/// error filled）与 Apple 下的胶囊样式。
enum FushiDialogActionKind { primary, secondary, destructive }

/// 一枚标准对话框动作按钮。所有模板都经它出按钮，调用方手搓对话框时也可以
/// 直接用（等价于设计系统分派的 adaptiveDialogAction）。
///
/// [countdown] 非空时按钮带强制倒计时：倒计时内置灰、标签显示「标签 (剩余秒数)」，
/// 归零后才可点。倒计时是本组件自身的能力而不是另一种按钮类型——Apple 设计系统的
/// [FushiAlertDialog] 只按「是不是标准动作键」决定 alert 胶囊排布，倒计时键必须
/// 与其它动作键同型，才不会被当成自定义控件退回横排。
///
/// 倒计时期间按钮的固有宽恒为整段倒计时里最宽的那份标签：两键并排还是竖排按固有宽判断，
/// 跟着秒数变宽窄的话，归零那一刻会从竖排跳成并排，确认键就在手指底下换了位置。
class FushiDialogAction extends StatelessWidget {
  const FushiDialogAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = FushiDialogActionKind.secondary,
    this.autofocus = false,
    this.countdown,
  });

  final String label;
  final VoidCallback? onPressed;
  final FushiDialogActionKind kind;
  final bool autofocus;

  /// 强制等待时长；null 或不大于零 = 普通按钮。
  final Duration? countdown;

  @override
  Widget build(BuildContext context) {
    final Duration? delay = countdown;
    if (delay != null && delay > Duration.zero) {
      String labelAt(int remaining) =>
          remaining > 0 ? '$label ($remaining)' : label;
      return _FushiDialogActionCountdown(
        delay: delay,
        builder: (BuildContext context, int remaining) => _buildButton(
          context,
          text: _SteadyWidthLabel(
            label: labelAt(remaining),
            among: <String>[
              for (int s = _countdownSeconds(delay); s >= 0; s--) labelAt(s),
            ],
          ),
          onPressed: remaining > 0 ? null : onPressed,
        ),
      );
    }
    return _buildButton(context, text: Text(label), onPressed: onPressed);
  }

  Widget _buildButton(
    BuildContext context, {
    required Widget text,
    required VoidCallback? onPressed,
  }) {
    switch (kind) {
      case FushiDialogActionKind.primary:
        return FushiFilledButton(
          onPressed: onPressed,
          autofocus: autofocus,
          child: text,
        );
      case FushiDialogActionKind.destructive:
        if (usesAppleControls(context)) {
          return FushiFilledButton.tonal(
            onPressed: onPressed,
            autofocus: autofocus,
            style: FilledButton.styleFrom(
              foregroundColor: appleColorsOf(context).destructive,
            ),
            child: text,
          );
        }
        final ColorScheme cs = Theme.of(context).colorScheme;
        return FushiFilledButton(
          onPressed: onPressed,
          autofocus: autofocus,
          style: FilledButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
          ),
          child: text,
        );
      case FushiDialogActionKind.secondary:
        return FushiTextButton(
          onPressed: onPressed,
          autofocus: autofocus,
          child: text,
        );
    }
  }
}

/// 标准确认对话框：图标 hero（可选）+ 标题 + 说明 + 「取消 / 确认」。返回 true
/// = 确认；取消、点遮罩、Esc / 手柄 B 都返回 false。[destructive] 时确认键是
/// error 色、hero 是 errorContainer 底。Enter 直接确认（确认键 autofocus）。
///
/// [confirmDelay] 非空时确认键先置灰、标签尾挂剩余秒数，倒计时归零才可点——
/// 给「容易手滑、事后难找回」的操作强制留一个停顿；此时焦点落在取消键上，
/// Enter 不会把倒计时绕过去。
///
/// [nearTrigger]：从按钮直接触发的删除 / 移除不弹居中对话框，在按钮旁边问一句
/// （[showFushiConfirmPopover]）；从菜单等来的、说明太长的仍是对话框。
Future<bool> showFushiConfirmDialog({
  required BuildContext context,
  required String title,
  String? message,
  Widget? content,
  String? confirmLabel,
  String? cancelLabel,
  IconData? icon,
  bool destructive = false,
  bool barrierDismissible = true,
  Duration? confirmDelay,
  bool nearTrigger = false,
}) async {
  if (nearTrigger && content == null && confirmDelay == null) {
    final Future<bool>? asked = showFushiConfirmPopover(
      title: title,
      message: message,
      confirmLabel: confirmLabel ?? t.dialog_ok,
      destructive: destructive,
    );
    if (asked != null) return asked;
  }
  final FushiDialogActionKind confirmKind = destructive
      ? FushiDialogActionKind.destructive
      : FushiDialogActionKind.primary;
  final bool delayed = confirmDelay != null && confirmDelay > Duration.zero;
  final bool? result = await showAppDialog<bool>(
    context: context,
    barrierDismissible: barrierDismissible,
    builder: (BuildContext dialogContext) => FushiAlertDialog(
      icon: icon == null
          ? null
          : FushiDialogHeroIcon(
              icon: icon,
              tone: destructive
                  ? FushiHeroTone.destructive
                  : FushiHeroTone.neutral,
            ),
      title: Text(title),
      content: content ?? (message == null ? null : Text(message)),
      actions: <Widget>[
        FushiDialogAction(
          label: cancelLabel ?? t.dialog_cancel,
          autofocus: delayed,
          onPressed: () => Navigator.of(dialogContext).pop(false),
        ),
        if (delayed)
          FushiDialogAction(
            key: const ValueKey<String>('fushi-confirm-countdown-action'),
            label: confirmLabel ?? t.dialog_ok,
            kind: confirmKind,
            countdown: confirmDelay,
            onPressed: () => Navigator.of(dialogContext).pop(true),
          )
        else
          FushiDialogAction(
            label: confirmLabel ?? t.dialog_ok,
            kind: confirmKind,
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
      ],
    ),
  );
  return result ?? false;
}

int _countdownSeconds(Duration delay) => (delay.inMilliseconds / 1000).ceil();

/// 至少与 [among] 里最宽的一份同宽的单行标签。
class _SteadyWidthLabel extends StatelessWidget {
  const _SteadyWidthLabel({required this.label, required this.among});

  final String label;
  final List<String> among;

  @override
  Widget build(BuildContext context) {
    final TextPainter painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    final TextStyle style = DefaultTextStyle.of(context).style;
    double widest = 0;
    for (final String text in among) {
      painter
        ..text = TextSpan(text: text, style: style)
        ..layout();
      widest = math.max(widest, painter.width);
    }
    painter.dispose();
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: widest.ceilToDouble()),
      child: Text(label, textAlign: TextAlign.center),
    );
  }
}

/// [FushiDialogAction.countdown] 的倒计时状态：按整秒走 [Timer.periodic]，每秒
/// 用剩余秒数重建按钮。不随系统「减弱动态效果」归零——这是交互闸门，不是动效。
class _FushiDialogActionCountdown extends StatefulWidget {
  const _FushiDialogActionCountdown({
    required this.delay,
    required this.builder,
  });

  final Duration delay;
  final Widget Function(BuildContext context, int remaining) builder;

  @override
  State<_FushiDialogActionCountdown> createState() =>
      _FushiDialogActionCountdownState();
}

class _FushiDialogActionCountdownState
    extends State<_FushiDialogActionCountdown>
    with StateResourceScope<_FushiDialogActionCountdown> {
  late int _remaining = _countdownSeconds(widget.delay);
  @override
  void initState() {
    super.initState();
    if (_remaining > 0) {
      ownTimer(
        Timer.periodic(const Duration(seconds: 1), (Timer timer) {
          if (!mounted) return;
          setState(() => _remaining--);
          if (_remaining <= 0) timer.cancel();
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _remaining);
}

/// 标准文本输入对话框。返回 null = 取消；否则返回（默认 trim 后的）文本。
/// [validator] 返回非空字符串时在输入框下显示错误并禁止确认；[allowEmpty]
/// 为 false 时空文本确认键置灰。Enter 提交（多行输入除外）。
Future<String?> showFushiTextInputDialog({
  required BuildContext context,
  required String title,
  String? message,
  String initialValue = '',
  String? labelText,
  String? hintText,
  String? confirmLabel,
  String? cancelLabel,
  IconData? icon,
  bool allowEmpty = false,
  bool trim = true,
  bool obscureText = false,
  int maxLines = 1,
  TextInputType? keyboardType,
  String? Function(String value)? validator,
  Widget Function(TextEditingController controller)? fieldAccessoryBuilder,
}) {
  return showAppDialog<String>(
    context: context,
    builder: (_) => _FushiTextInputDialog(
      title: title,
      message: message,
      initialValue: initialValue,
      labelText: labelText,
      hintText: hintText,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      icon: icon,
      allowEmpty: allowEmpty,
      trim: trim,
      obscureText: obscureText,
      maxLines: maxLines,
      keyboardType: keyboardType,
      validator: validator,
      fieldAccessoryBuilder: fieldAccessoryBuilder,
    ),
  );
}

class _FushiTextInputDialog extends StatefulWidget {
  const _FushiTextInputDialog({
    required this.title,
    required this.message,
    required this.initialValue,
    required this.labelText,
    required this.hintText,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.icon,
    required this.allowEmpty,
    required this.trim,
    required this.obscureText,
    required this.maxLines,
    required this.keyboardType,
    required this.validator,
    this.fieldAccessoryBuilder,
  });

  final String title;
  final String? message;
  final String initialValue;
  final String? labelText;
  final String? hintText;
  final String? confirmLabel;
  final String? cancelLabel;
  final IconData? icon;
  final bool allowEmpty;
  final bool trim;
  final bool obscureText;
  final int maxLines;
  final TextInputType? keyboardType;
  final String? Function(String value)? validator;

  /// 输入框下方、与输入框共用控制器的附加控件（如 AI 提示词输入框的「已保存的
  /// 提示词」按钮）。拿到的是对话框自己的控制器，改它即改输入框。
  final Widget Function(TextEditingController controller)?
  fieldAccessoryBuilder;

  @override
  State<_FushiTextInputDialog> createState() => _FushiTextInputDialogState();
}

class _FushiTextInputDialogState extends State<_FushiTextInputDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialValue)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.initialValue.length,
        );

  String get _value => widget.trim ? _controller.text.trim() : _controller.text;

  String? get _error => widget.validator?.call(_value);

  bool get _canSubmit =>
      (widget.allowEmpty || _value.isNotEmpty) && _error == null;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
  }

  void _onChanged() => setState(() {});

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_canSubmit) return;
    Navigator.of(context).pop(_value);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? error = _controller.text.isEmpty ? null : _error;
    final bool multiline = widget.maxLines != 1;
    return FushiAlertDialog(
      icon: widget.icon == null ? null : FushiDialogHeroIcon(icon: widget.icon),
      title: Text(widget.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.message != null) ...<Widget>[
            Text(widget.message!),
            const SizedBox(height: 16),
          ],
          FushiTextFieldControl(
            controller: _controller,
            autofocus: true,
            obscureText: widget.obscureText,
            maxLines: widget.maxLines,
            keyboardType:
                widget.keyboardType ??
                (multiline ? TextInputType.multiline : TextInputType.text),
            textInputAction: multiline
                ? TextInputAction.newline
                : TextInputAction.done,
            onSubmitted: multiline ? null : (_) => _submit(),
            decoration: InputDecoration(
              labelText: widget.labelText,
              hintText: widget.hintText,
              errorText: error,
              border: const OutlineInputBorder(),
            ),
          ),
          if (error != null && usesAppleControls(context))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                error,
                style: FushiAppleMetrics.of(
                  context,
                ).footnoteStyle(context).copyWith(color: cs.error),
              ),
            ),
          if (widget.fieldAccessoryBuilder != null)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: widget.fieldAccessoryBuilder!(_controller),
            ),
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: widget.cancelLabel ?? t.dialog_cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          label: widget.confirmLabel ?? t.dialog_ok,
          kind: FushiDialogActionKind.primary,
          onPressed: _canSubmit ? _submit : null,
        ),
      ],
    );
  }
}

/// 选择对话框的一项。
@immutable
class FushiChoiceOption<T> {
  const FushiChoiceOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
    this.enabled = true,
    this.pinned = false,
    this.searchTerms = const <String>[],
    this.group = '',
  });

  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;
  final bool enabled;

  /// 固定项（「添加…」「管理…」「跟随默认」这类动作 / 特殊值）：搜索时照常显示。
  final bool pinned;

  /// 除 [label] 外还能搜到这一项的词（如引擎名）。
  final List<String> searchTerms;

  /// 所属分组；空串 = 未分组。对话框给了 [FushiChoiceGroups] 时按它折叠显示。
  final String group;
}

/// 选择对话框的搜索态：查询、过滤后的条目、列表高度与「当前项滚进视野」。单选 /
/// 多选两个模板共用；不够 [kFushiChoiceSearchMinOptions] 条时不出搜索框。
mixin _ChoiceSearchState<T, W extends StatefulWidget> on State<W> {
  final GlobalKey _rowsKey = GlobalKey();
  final GlobalKey _currentKey = GlobalKey();
  String _query = '';

  /// 开始搜索时列表区可见的高度：条目变少时对话框不缩，搜索框不跟着跳。
  double _rowsMinHeight = 0;

  List<FushiChoiceOption<T>> get choiceOptions;
  FushiChoiceSearch? get choiceSearch;
  FushiChoiceGroups? get choiceGroups;

  /// 打开时就要看得见的条目（当前项 / 已勾选的）：它们的组默认展开。
  bool isCurrentChoice(T value);

  List<FushiChoiceOption<T>> get _choices => <FushiChoiceOption<T>>[
    for (final FushiChoiceOption<T> o in choiceOptions)
      if (!o.pinned) o,
  ];

  late final bool _many = _choices.length >= kFushiChoiceSearchMinOptions;
  late final bool searchable = choiceSearch != null && _many;

  late final List<FushiChoiceGroup<FushiChoiceOption<T>>> _groups =
      choiceGroups == null
      ? <FushiChoiceGroup<FushiChoiceOption<T>>>[]
      : groupChoices(
          _choices,
          groupOf: (FushiChoiceOption<T> o) => o.group,
          preferred: choiceGroups!.preferred,
        );

  /// 展开着的组。条目不多时全展开；多时只展开当前项的组与优先的组，都没有就展开
  /// 第一组。
  late final Set<String> _expandedGroups = _initiallyExpanded();

  Set<String> _initiallyExpanded() {
    if (!_many) {
      return <String>{
        for (final FushiChoiceGroup<FushiChoiceOption<T>> g in _groups) g.group,
      };
    }
    final Set<String> open = <String>{
      for (final FushiChoiceGroup<FushiChoiceOption<T>> g in _groups)
        if ((g.group.isNotEmpty &&
                (choiceGroups!.preferred?.call(g.group) ?? false)) ||
            g.items.any((FushiChoiceOption<T> o) => isCurrentChoice(o.value)))
          g.group,
    };
    return open.isEmpty && _groups.isNotEmpty
        ? <String>{_groups.first.group}
        : open;
  }

  /// 打开时滚到当前项。已经整行可见就不动：白滚一段会把排在最前的分组表头切掉。
  void _revealCurrent() {
    if (!searchable) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? current = _currentKey.currentContext;
      if (current == null) return;
      final RenderObject row = current.findRenderObject()!;
      final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
        row,
      );
      final double? offset = Scrollable.maybeOf(current)?.position.pixels;
      if (viewport == null || offset == null) return;
      final bool visible =
          offset <= viewport.getOffsetToReveal(row, 0).offset &&
          offset >= viewport.getOffsetToReveal(row, 1).offset;
      if (!visible) {
        unawaited(
          FushiFocusScroll.ensureVisible(current, duration: Duration.zero),
        );
      }
    });
  }

  List<FushiChoiceOption<T>> _matches() => searchChoices(
    _choices,
    _query,
    labelOf: (FushiChoiceOption<T> o) => o.label,
    termsOf: (FushiChoiceOption<T> o) => <String>[...o.searchTerms, o.group],
  );

  Widget _groupBlock(
    FushiChoiceGroup<FushiChoiceOption<T>> block,
    Widget Function(FushiChoiceOption<T> option, Key? key) row,
  ) {
    final bool expanded = _expandedGroups.contains(block.group);
    return Column(
      key: ValueKey<String>('fushi-choice-group-${block.group}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiChoiceGroupHeader(
          label: block.group.isEmpty ? choiceGroups!.otherLabel : block.group,
          count: block.items.length,
          expanded: expanded,
          onTap: () => setState(() {
            if (!_expandedGroups.remove(block.group)) {
              _expandedGroups.add(block.group);
            }
          }),
        ),
        ClipRect(
          child: FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            alignment: Alignment.topCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (expanded)
                  for (final FushiChoiceOption<T> option in block.items)
                    row(option, ValueKey<T>(option.value)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 搜索结果不分段，行里带上组名，好分辨同名的条目。
  FushiChoiceOption<T> _withGroupName(FushiChoiceOption<T> o) =>
      o.group.isEmpty || _groups.isEmpty
      ? o
      : FushiChoiceOption<T>(
          value: o.value,
          label: o.label,
          subtitle: <String>[
            o.group,
            if (o.subtitle case final String s when s.isNotEmpty) s,
          ].join(' · '),
          icon: o.icon,
          enabled: o.enabled,
        );

  void _onQuery(String query) {
    final BuildContext? rows = _rowsKey.currentContext;
    final ScrollPosition? position = rows == null
        ? null
        : Scrollable.maybeOf(rows)?.position;
    if (_query.isEmpty && rows != null && position != null) {
      _rowsMinHeight = math.max(
        0,
        (rows.size?.height ?? 0) - position.maxScrollExtent,
      );
    }
    setState(() => _query = query);
    if (position != null && position.pixels != 0) position.jumpTo(0);
  }

  Widget _searchField({VoidCallback? onSubmitted}) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: FushiSearchBar(
      key: const ValueKey<String>('fushi-choice-search'),
      hintText: choiceSearch!.hintText,
      onQueryChanged: _onQuery,
      onSubmitted: onSubmitted == null ? null : (_) => onSubmitted(),
    ),
  );

  /// 全部行。[row] 画一项；固定项留在原来的一端（列表前 / 后），搜索时也在。
  Widget _rows(Widget Function(FushiChoiceOption<T> option, Key? key) row) {
    final List<FushiChoiceOption<T>> matches = _matches();
    final int firstChoice = choiceOptions.indexWhere(
      (FushiChoiceOption<T> o) => !o.pinned,
    );
    bool leading(int i) => firstChoice < 0 || i < firstChoice;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: _rowsMinHeight),
      child: Column(
        key: _rowsKey,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < choiceOptions.length; i++)
            if (choiceOptions[i].pinned && leading(i))
              row(choiceOptions[i], null),
          if (_query.isEmpty && _groups.isNotEmpty)
            for (final FushiChoiceGroup<FushiChoiceOption<T>> block in _groups)
              _groupBlock(block, row)
          else
            for (final FushiChoiceOption<T> option in matches)
              // 键只在可搜索时给：过滤换行时行状态跟着条目走。
              row(
                _withGroupName(option),
                searchable ? ValueKey<T>(option.value) : null,
              ),
          if (_query.isNotEmpty && matches.isEmpty)
            Padding(
              key: const ValueKey<String>('fushi-choice-search-empty'),
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
              child: Semantics(
                liveRegion: true,
                child: Text(choiceSearch!.emptyText),
              ),
            ),
          for (int i = 0; i < choiceOptions.length; i++)
            if (choiceOptions[i].pinned && !leading(i))
              row(choiceOptions[i], null),
        ],
      ),
    );
  }
}

/// 可搜索的选择对话框的内容宽：过滤后留下的行再短，对话框也不跟着变窄（屏幕更窄时
/// 由对话框自己的约束收住）。
const double _kSearchableChoiceWidth = 440;

/// 标准单选对话框：点一项即选中并关闭（Enter / 手柄 A 同）。返回 null = 取消。
/// 当前项（[selected]）是 M3E 选中态：secondaryContainer 胶囊底 + 行首对勾；
/// 打开时焦点落在当前项。
///
/// 给了 [search] 且条目够多（[kFushiChoiceSearchMinOptions]）时标题下有搜索框，不随
/// 列表滚走；搜到只剩一项时回车直接选它。给了 [groups] 且条目带分组时按组折叠显示，
/// 搜索结果则不分段。
Future<T?> showFushiChoiceDialog<T>({
  required BuildContext context,
  required String title,
  required List<FushiChoiceOption<T>> options,
  T? selected,
  String? message,
  IconData? icon,
  Widget? Function(T value)? trailingBuilder,
  FushiChoiceSearch? search,
  FushiChoiceGroups? groups,
}) {
  return showAppDialog<T>(
    context: context,
    builder: (_) => _FushiChoiceDialog<T>(
      title: title,
      options: options,
      selected: selected,
      message: message,
      icon: icon,
      trailingBuilder: trailingBuilder,
      search: search,
      groups: groups,
    ),
  );
}

class _FushiChoiceDialog<T> extends StatefulWidget {
  const _FushiChoiceDialog({
    required this.title,
    required this.options,
    required this.selected,
    required this.message,
    required this.icon,
    required this.trailingBuilder,
    required this.search,
    required this.groups,
  });

  final String title;
  final List<FushiChoiceOption<T>> options;
  final T? selected;
  final String? message;
  final IconData? icon;
  final Widget? Function(T value)? trailingBuilder;
  final FushiChoiceSearch? search;
  final FushiChoiceGroups? groups;

  @override
  State<_FushiChoiceDialog<T>> createState() => _FushiChoiceDialogState<T>();
}

class _FushiChoiceDialogState<T> extends State<_FushiChoiceDialog<T>>
    with _ChoiceSearchState<T, _FushiChoiceDialog<T>> {
  @override
  List<FushiChoiceOption<T>> get choiceOptions => widget.options;

  @override
  FushiChoiceSearch? get choiceSearch => widget.search;

  @override
  FushiChoiceGroups? get choiceGroups => widget.groups;

  @override
  bool isCurrentChoice(T value) => value == widget.selected;

  @override
  void initState() {
    super.initState();
    _revealCurrent();
  }

  void _choose(T value) => Navigator.of(context).pop(value);

  /// 搜索框回车：只剩一项能选时选它。
  void _submitSearch() {
    if (_query.isEmpty) return;
    final List<FushiChoiceOption<T>> enabled = <FushiChoiceOption<T>>[
      for (final FushiChoiceOption<T> o in _matches())
        if (o.enabled) o,
    ];
    if (enabled.length == 1) _choose(enabled.single.value);
  }

  Widget _row(FushiChoiceOption<T> option, Key? key) {
    final bool current = option.value == widget.selected;
    return KeyedSubtree(
      key: current && searchable ? _currentKey : key,
      child: FushiChoiceRow(
        label: option.label,
        subtitle: option.subtitle,
        icon: option.icon,
        selected: current,
        autofocus: current,
        trailing: option.enabled
            ? widget.trailingBuilder?.call(option.value)
            : null,
        onTap: option.enabled ? () => _choose(option.value) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget title = _choiceTitle(context, widget.title, widget.icon);
    return FushiSimpleDialog(
      title: searchable
          ? SizedBox(
              width: _kSearchableChoiceWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  title,
                  _searchField(onSubmitted: _submitSearch),
                ],
              ),
            )
          : title,
      children: <Widget>[
        if (widget.message != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Text(widget.message!),
          ),
        _rows(_row),
      ],
    );
  }
}

Widget _choiceTitle(BuildContext context, String title, IconData? icon) {
  if (icon == null || usesAppleControls(context)) return Text(title);
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      FushiDialogHeroIcon(icon: icon, size: 56),
      const SizedBox(height: 16),
      Text(title, textAlign: TextAlign.center),
    ],
  );
}

/// 标准多选对话框：勾选若干项后按确认。返回 null = 取消；否则返回选中集合。
/// [minSelected] 未达到时确认键置灰；[maxSelected] 选满后其余未选项置灰（取消勾选后恢复）。
Future<Set<T>?> showFushiMultiChoiceDialog<T>({
  required BuildContext context,
  required String title,
  required List<FushiChoiceOption<T>> options,
  Set<T> initial = const <Never>{},
  Widget? Function(T value)? trailingBuilder,
  String? message,
  String? confirmLabel,
  String? cancelLabel,
  int minSelected = 0,
  int? maxSelected,
  FushiChoiceSearch? search,
  FushiChoiceGroups? groups,
}) {
  return showAppDialog<Set<T>>(
    context: context,
    builder: (_) => _FushiMultiChoiceDialog<T>(
      title: title,
      options: options,
      initial: initial,
      trailingBuilder: trailingBuilder,
      message: message,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      minSelected: minSelected,
      maxSelected: maxSelected,
      search: search,
      groups: groups,
    ),
  );
}

class _FushiMultiChoiceDialog<T> extends StatefulWidget {
  const _FushiMultiChoiceDialog({
    required this.title,
    required this.options,
    required this.initial,
    required this.trailingBuilder,
    required this.message,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.minSelected,
    required this.maxSelected,
    required this.search,
    required this.groups,
  });

  final String title;
  final List<FushiChoiceOption<T>> options;
  final Set<T> initial;
  final Widget? Function(T value)? trailingBuilder;
  final String? message;
  final String? confirmLabel;
  final String? cancelLabel;
  final int minSelected;
  final int? maxSelected;
  final FushiChoiceSearch? search;
  final FushiChoiceGroups? groups;

  @override
  State<_FushiMultiChoiceDialog<T>> createState() =>
      _FushiMultiChoiceDialogState<T>();
}

class _FushiMultiChoiceDialogState<T> extends State<_FushiMultiChoiceDialog<T>>
    with _ChoiceSearchState<T, _FushiMultiChoiceDialog<T>> {
  late final Set<T> _selected = <T>{...widget.initial};

  @override
  List<FushiChoiceOption<T>> get choiceOptions => widget.options;

  @override
  FushiChoiceSearch? get choiceSearch => widget.search;

  @override
  FushiChoiceGroups? get choiceGroups => widget.groups;

  @override
  bool isCurrentChoice(T value) => widget.initial.contains(value);

  @override
  Widget build(BuildContext context) {
    final bool canSubmit = _selected.length >= widget.minSelected;
    final int? max = widget.maxSelected;
    final bool full = max != null && _selected.length >= max;
    final Widget? message = widget.message == null
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Text(widget.message!),
          );
    final Widget rows = _rows(
      (FushiChoiceOption<T> option, Key? key) => FushiChoiceRow(
        key: key,
        label: option.label,
        subtitle: option.subtitle,
        icon: option.icon,
        selected: _selected.contains(option.value),
        multiSelect: true,
        trailing: option.enabled
            ? widget.trailingBuilder?.call(option.value)
            : null,
        onTap: option.enabled && (!full || _selected.contains(option.value))
            ? () => setState(() {
                if (!_selected.remove(option.value)) {
                  _selected.add(option.value);
                }
              })
            : null,
      ),
    );
    return FushiAlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
      // 有搜索框时只滚列表：标题与搜索框留在原位。
      scrollable: !searchable,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!searchable && message != null) message,
          if (searchable) ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              child: SizedBox(
                width: _kSearchableChoiceWidth,
                child: _searchField(),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[if (message != null) message, rows],
                ),
              ),
            ),
          ] else
            rows,
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: widget.cancelLabel ?? t.dialog_cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          label: widget.confirmLabel ?? t.dialog_ok,
          kind: FushiDialogActionKind.primary,
          onPressed: canSubmit
              ? () => Navigator.of(context).pop(<T>{..._selected})
              : null,
        ),
      ],
    );
  }
}

/// 选择对话框里一组的折叠头：组名 + 条数 + 展开指示。行的外观与焦点交给
/// [FushiSimpleDialogOption]（M3E 状态层行 / Apple 菜单行），Enter / 手柄 A 展开收起。
class FushiChoiceGroupHeader extends StatelessWidget {
  const FushiChoiceGroupHeader({
    required this.label,
    required this.count,
    required this.expanded,
    required this.onTap,
    super.key,
  });

  final String label;
  final int count;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color muted = isGlassDesign(context)
        ? appleColorsOf(context).secondaryLabel
        : theme.colorScheme.onSurfaceVariant;
    return Semantics(
      expanded: expanded,
      child: FushiSimpleDialogOption(
        onPressed: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 28),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(color: muted),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$count',
                style: theme.textTheme.labelMedium?.copyWith(color: muted),
              ),
              const SizedBox(width: 8),
              FushiDisclosureChevron(
                expanded: expanded,
                duration: FushiMotion.short,
                curve: FushiMotion.standard,
                materialSize: 22,
                materialColor: muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选择类对话框 / 菜单式列表的一行。M3E：左右内缩 12、圆角 16 的行，选中 =
/// secondaryContainer 胶囊底 + onSecondaryContainer 前景 + 对勾（单选在行首、
/// 多选是勾选框）；悬停 / 焦点 = onSurface 状态层。Apple：菜单式选项行
/// （[FushiSimpleDialogOption]），选中项行尾对勾。Enter / 手柄 A 激活。
class FushiChoiceRow extends StatelessWidget {
  const FushiChoiceRow({
    super.key,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.icon,
    this.selected = false,
    this.multiSelect = false,
    this.autofocus = false,
    this.trailing,
  });

  final String label;
  final String? subtitle;
  final IconData? icon;
  final bool selected;
  final bool multiSelect;
  final bool autofocus;
  final VoidCallback? onTap;

  /// 独立的行尾操作。放在两套外观的选择命中区外，点击、键盘确认都不选中这一行。
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final Widget choice = _buildChoice(context);
    if (trailing == null) return choice;
    return Row(
      children: <Widget>[
        Expanded(child: choice),
        trailing!,
        const SizedBox(width: 12),
      ],
    );
  }

  Widget _buildChoice(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    if (usesAppleControls(context)) {
      final FushiAppleColors apple = appleColorsOf(context);
      return Semantics(
        selected: selected,
        child: FushiSimpleDialogOption(
          onPressed: onTap,
          child: Row(
            children: <Widget>[
              if (icon != null) ...<Widget>[
                FushiIcon(icon, size: 19),
                const SizedBox(width: 12),
              ],
              Expanded(child: _labels(theme, null)),
              if (selected)
                FushiIcon(FushiIcons.check, size: 18, color: apple.accent),
            ],
          ),
        ),
      );
    }
    final bool eink = isEinkTheme(context);
    final Color fg = selected && !eink ? cs.onSecondaryContainer : cs.onSurface;
    final BorderRadius radius = BorderRadius.circular(selected ? 28 : 16);
    final Widget leading = multiSelect
        ? IgnorePointer(
            child: ExcludeFocus(
              child: Checkbox(value: selected, onChanged: (_) {}),
            ),
          )
        : AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            transitionBuilder: (Widget child, Animation<double> a) =>
                ScaleTransition(scale: a, child: child),
            child: selected
                ? FushiIcon(
                    FushiIcons.check,
                    key: const ValueKey<bool>(true),
                    size: 22,
                    color: fg,
                  )
                : (icon != null
                      ? FushiIcon(
                          icon,
                          key: const ValueKey<bool>(false),
                          size: 22,
                          color: cs.onSurfaceVariant,
                        )
                      : const SizedBox(key: ValueKey<bool>(false), width: 22)),
          );
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: !multiSelect,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
        child: AnimatedContainer(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          decoration: BoxDecoration(
            color: selected
                ? (eink ? cs.surface : cs.secondaryContainer)
                : Colors.transparent,
            borderRadius: radius,
            border: selected && eink ? Border.all(color: cs.onSurface) : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              autofocus: autofocus,
              onTap: onTap,
              borderRadius: radius,
              hoverColor: cs.onSurface.withValues(alpha: 0.08),
              focusColor: cs.onSurface.withValues(alpha: 0.12),
              highlightColor: cs.onSurface.withValues(alpha: 0.1),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Opacity(
                    opacity: onTap == null ? 0.38 : 1,
                    child: Row(
                      children: <Widget>[
                        leading,
                        const SizedBox(width: 16),
                        Expanded(child: _labels(theme, fg)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _labels(ThemeData theme, Color? fg) {
    final TextTheme tt = theme.textTheme;
    final Widget title = Text(
      label,
      style: (tt.bodyLarge ?? const TextStyle()).copyWith(
        color: fg,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
      ),
    );
    if (subtitle == null) return title;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        title,
        Text(
          subtitle!,
          style: (tt.bodyMedium ?? const TextStyle()).copyWith(
            color:
                fg?.withValues(alpha: 0.78) ??
                theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 进度对话框的句柄：任务结束时调用 [close]（可在对话框还没挂上之前调用，
/// 会在挂上后立刻关闭）。[progress] 写 0..1 显示确定进度，写 null 显示不定态；
/// [message] 更新说明文字。
class FushiProgressDialogHandle {
  FushiProgressDialogHandle._({double? initialProgress, String? message})
    : progress = ValueNotifier<double?>(initialProgress),
      message = ValueNotifier<String?>(message);

  final ValueNotifier<double?> progress;
  final ValueNotifier<String?> message;

  VoidCallback? _dismiss;
  bool _closed = false;
  final Completer<void> _done = Completer<void>();

  /// 对话框关闭（[close] / 取消）后完成。
  Future<void> get done => _done.future;

  bool get isClosed => _closed;

  void close() {
    if (_closed) return;
    _closed = true;
    _dismiss?.call();
  }

  void _finish() {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
  }
}

/// 标准进度对话框：标题 + 说明 + M3E 波浪进度条（确定态）/ 形状变形加载
/// 指示器（不定态）；Apple 下是系统细进度条 / 菊花。不可点遮罩关闭；给了
/// [onCancel] 时带「取消」键（Esc / 手柄 B 同），否则只能由 [FushiProgressDialogHandle.close] 关。
FushiProgressDialogHandle showFushiProgressDialog({
  required BuildContext context,
  required String title,
  String? message,
  double? initialProgress,
  VoidCallback? onCancel,
  String? cancelLabel,
}) {
  final FushiProgressDialogHandle handle = FushiProgressDialogHandle._(
    initialProgress: initialProgress,
    message: message,
  );
  unawaited(
    showAppDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _FushiProgressDialog(
        handle: handle,
        title: title,
        onCancel: onCancel,
        cancelLabel: cancelLabel,
      ),
    ).whenComplete(handle._finish),
  );
  return handle;
}

class _FushiProgressDialog extends StatefulWidget {
  const _FushiProgressDialog({
    required this.handle,
    required this.title,
    required this.onCancel,
    required this.cancelLabel,
  });

  final FushiProgressDialogHandle handle;
  final String title;
  final VoidCallback? onCancel;
  final String? cancelLabel;

  @override
  State<_FushiProgressDialog> createState() => _FushiProgressDialogState();
}

class _FushiProgressDialogState extends State<_FushiProgressDialog>
    with StateResourceScope<_FushiProgressDialog> {
  @override
  void initState() {
    super.initState();
    final FushiProgressDialogHandle handle = widget.handle;
    onTeardown(() {
      if (handle._dismiss == _pop) handle._dismiss = null;
    }, slot: #dismiss);
    handle._dismiss = _pop;
    if (widget.handle.isClosed) {
      schedulePostFrame((_) => _pop());
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void _pop() {
    if (!mounted) return;
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    // 在栈顶时走 pop（带退场动效；pop 不经 PopScope 拦截），被别的路由压住时
    // 直接摘掉。
    if (route.isCurrent) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).removeRoute(route);
    }
  }

  void _cancel() {
    widget.onCancel?.call();
    widget.handle.close();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool cancellable = widget.onCancel != null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop && cancellable) _cancel();
      },
      child: FushiAlertDialog(
        title: Text(widget.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ValueListenableBuilder<String?>(
              valueListenable: widget.handle.message,
              builder: (BuildContext context, String? text, _) => text == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(text),
                    ),
            ),
            ValueListenableBuilder<double?>(
              valueListenable: widget.handle.progress,
              builder: (BuildContext context, double? value, _) {
                if (value == null) {
                  return Center(child: adaptiveIndicator(context: context));
                }
                return Row(
                  children: <Widget>[
                    Expanded(
                      child: FushiLinearProgressIndicator(
                        value: value.clamp(0.0, 1.0),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      '${(value.clamp(0.0, 1.0) * 100).round()}%',
                      style: TextStyle(
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
        actions: cancellable
            ? <Widget>[
                FushiDialogAction(
                  label: widget.cancelLabel ?? t.dialog_cancel,
                  onPressed: _cancel,
                ),
              ]
            : null,
      ),
    );
  }
}
