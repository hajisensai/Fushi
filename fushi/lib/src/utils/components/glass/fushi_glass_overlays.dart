import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/menu_overlay_scroll_boundary.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent;
import 'package:fushi/src/shortcuts/input_binding.dart' show GamepadButton;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_apple_toast_hud.dart';
import 'package:fushi/src/utils/components/fushi_compact_landscape.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart'
    show fushiDialogGlassSettings;
import 'package:fushi/src/utils/components/fushi_menu_presence.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show
        FushiDialogAction,
        FushiDialogActionKind,
        FushiDialogHeroIcon,
        fushiM3eMenuAnimationStyle;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart'
    show FushiSheetAction;
import 'package:fushi/src/utils/components/glass/fushi_dialog_content_scroll.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

export 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart'
    show
        FushiAppleMenuCheck,
        FushiAppleMenuDivider,
        FushiAppleMenuSectionHeader,
        FushiMenuItemData;

// 浮层族（对话框 / 弹出菜单 / 下拉 / 提示条）的「设计系统分派」包装：构造参数
// 与 Material 原控件逐个同名同型，调用点只改类名。MD3 设计系统下原样构造原控件
// （像素、焦点、语义一字不差）；Apple 设计系统下用库组件：
// - 纯文字短提示 = 库的 `GlassDialog`（[_FushiGlassAlert]）；
// - 带表单 / 列表 / 自定义内容的对话框 = 库的 [GlassContainer] 面板
//   （[FushiAppleDialogPanel]）：`GlassDialog` 只收字符串标题与 1–3 个文字动作，
//   内容又放在无界高度的滚动区里，列表 / Expanded 放不进去；
// - 菜单 = 库的 `GlassMenu`；提示条 = 库的 `GlassToast`（[FushiAppleNotice]）。

/// macOS 26 sheet 的圆角。
const double _kSheetRadius = 24;

/// sheet 内边距：桌面 20、移动 24。
double _sheetPad(BuildContext context) =>
    fushiAppleCompact(context) ? 20 * fushiAppleMacScale(context) : 24;

/// sheet（表单 / 列表等复杂内容）的宽度范围（窄到 300 会挤坏内容）。
const double _kGlassDialogFormMinWidth = 320;
const double _kGlassDialogFormMaxWidth = 520;

/// MD3 对话框宽度规范（280–560）。
const BoxConstraints _kMd3DialogConstraints = BoxConstraints(
  minWidth: 280,
  maxWidth: 560,
);

/// 对话框里滚动条离面板右缘的内缩（逻辑像素）。
const double kFushiDialogScrollbarCrossInset = 8;

/// MD3 对话框的默认圆角（M3 规范 extra-large = 28）。
const double _kMd3DialogCornerRadius = 28;

/// 对话框面板内的滚动条内缩：右缘让出 [kFushiDialogScrollbarCrossInset]，首尾各让出
/// 面板圆角半径，拇指与轨道不再贴着、压过圆角（11-20 反馈 #7：声音选择弹窗的滚动条
/// 贴在圆角外缘一直画到底边）。只改子树的 `ScrollbarThemeData` 两个边距，外观其余
/// 照旧走全局主题；面板内所有自动包上的 / 显式的 `FushiScrollbar` 一并受益。
class FushiDialogScrollbarInset extends StatelessWidget {
  const FushiDialogScrollbarInset({
    super.key,
    required this.cornerRadius,
    required this.child,
  });

  /// 面板圆角半径；≤ 0（全屏）时不内缩首尾。
  final double cornerRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ScrollbarThemeData base = ScrollbarTheme.of(context);
    return ScrollbarTheme(
      data: base.copyWith(
        crossAxisMargin: kFushiDialogScrollbarCrossInset,
        mainAxisMargin: math.max(0, cornerRadius),
      ),
      child: child,
    );
  }
}

/// MD3 对话框面板的圆角半径：调用方 shape > 主题 shape > 规范 28。只认圆角矩形族
/// （其它形状取规范值）。
double _md3DialogCornerRadius(BuildContext context, ShapeBorder? shape) {
  final ShapeBorder? effective = shape ?? DialogTheme.of(context).shape;
  final BorderRadiusGeometry? radius = switch (effective) {
    RoundedRectangleBorder(:final BorderRadiusGeometry borderRadius) =>
      borderRadius,
    RoundedSuperellipseBorder(:final BorderRadiusGeometry borderRadius) =>
      borderRadius,
    ContinuousRectangleBorder(:final BorderRadiusGeometry borderRadius) =>
      borderRadius,
    _ => null,
  };
  if (radius == null) return _kMd3DialogCornerRadius;
  final BorderRadius resolved = radius.resolve(Directionality.maybeOf(context));
  return math.max(resolved.topRight.x, resolved.bottomRight.x);
}

/// 与 Material [Dialog] 相同的默认外边距。
const EdgeInsets _kDialogInsetPadding = EdgeInsets.symmetric(
  horizontal: 40,
  vertical: 24,
);

/// 对话框外边距的单一解析：调用方 > 主题 > Material 默认，横屏矮窗口再经
/// [fushiCompactLandscapeInset] 收紧（拍板台 MANKlxTTpV：横屏手机上下 24+24 的
/// 留白吃掉 ~12% 的屏高）。MD3 与 Apple 外壳共用。
EdgeInsets _resolveDialogInset(BuildContext context, EdgeInsets? insetPadding) {
  return fushiCompactLandscapeInset(
    MediaQuery.sizeOf(context),
    insetPadding ??
        DialogTheme.of(context).insetPadding ??
        _kDialogInsetPadding,
  );
}

/// MD3 对话框默认约束（[_kMd3DialogConstraints]），横屏矮窗口放宽宽度上限
/// （[fushiCompactLandscapeConstraints]）；调用方显式给的约束照用。
BoxConstraints _resolveMd3DialogConstraints(
  BuildContext context,
  BoxConstraints? constraints,
) {
  return constraints ??
      fushiCompactLandscapeConstraints(
        MediaQuery.sizeOf(context),
        _kMd3DialogConstraints,
      );
}

// ===========================================================================
// 对话框
// ===========================================================================

/// Apple 设计系统的对话框面板：库的 [GlassContainer]。面板内包
/// [FushiDialogScope]（列表行改菜单式选中）与透明 [Material]（内容里的 InkWell
/// 仍有墨水宿主）。
class FushiAppleDialogPanel extends StatelessWidget {
  const FushiAppleDialogPanel({
    super.key,
    required this.child,
    required this.radius,
    this.tint,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;

  /// 圆角；0 = 全屏对话框（实色铺满，没有玻璃）。
  final double radius;

  /// 调用方显式给的面板底色（透明 / null = 默认玻璃）。
  final Color? tint;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final Widget inner = FushiDialogScope(
      child: Material(
        type: MaterialType.transparency,
        child: FushiDialogScrollbarInset(
          cornerRadius: radius,
          // 面板是浮起面：深色的分组底抬一级，否则表单分组和面板同色、看不出是一张卡。
          // 全屏形态（radius 0）就是页面底，不抬。
          child: radius <= 0 ? child : FushiAppleElevatedScope(child: child),
        ),
      ),
    );
    final Color? explicitTint = tint != null && tint!.a > 0 ? tint : null;
    if (radius <= 0) {
      return ColoredBox(
        color: (explicitTint ?? fushiGlassPlatformViewFallback(context))
            .withValues(alpha: 1),
        child: inner,
      );
    }
    return GlassContainer(
      useOwnLayer: true,
      platformViewBackdrop: FushiOverPlatformView.of(context),
      quality: fushiGlassQuality(context, prominent: true),
      settings: fushiDialogGlassSettings(context, tint: explicitTint),
      shape: LiquidRoundedSuperellipse(borderRadius: radius),
      clipBehavior: clipBehavior == Clip.none ? Clip.antiAlias : clipBehavior,
      child: inner,
    );
  }
}

/// Apple 对话框外壳：布局语义照抄 Material [Dialog]（键盘让位、外边距、对齐、
/// 尺寸约束、语义角色），表面换成 [FushiAppleDialogPanel]。
class _FushiGlassDialogShell extends StatelessWidget {
  const _FushiGlassDialogShell({
    required this.child,
    this.radius = _kSheetRadius,
    this.tint,
    this.insetPadding,
    this.alignment,
    this.constraints,
    this.defaultConstraints = const BoxConstraints(minWidth: 280),
    this.clipBehavior,
    this.semanticsRole = SemanticsRole.dialog,
    this.insetAnimationDuration = const Duration(milliseconds: 100),
    this.insetAnimationCurve = Curves.decelerate,
    this.fullscreen = false,
  });

  final Widget child;
  final double radius;
  final Color? tint;
  final EdgeInsets? insetPadding;
  final AlignmentGeometry? alignment;
  final BoxConstraints? constraints;
  final BoxConstraints defaultConstraints;
  final Clip? clipBehavior;
  final SemanticsRole semanticsRole;
  final Duration insetAnimationDuration;
  final Curve insetAnimationCurve;
  final bool fullscreen;

  @override
  Widget build(BuildContext context) {
    final DialogThemeData dialogTheme = DialogTheme.of(context);
    final Widget surface = FushiAppleDialogPanel(
      radius: fullscreen ? 0 : radius,
      tint: tint,
      clipBehavior: clipBehavior ?? Clip.antiAlias,
      child: child,
    );
    if (fullscreen) {
      return Semantics(role: semanticsRole, child: surface);
    }
    final EdgeInsets effectivePadding =
        MediaQuery.viewInsetsOf(context) +
        _resolveDialogInset(context, insetPadding);
    final BoxConstraints effectiveConstraints =
        constraints ??
        fushiCompactLandscapeConstraints(
          MediaQuery.sizeOf(context),
          defaultConstraints,
        );
    return Semantics(
      role: semanticsRole,
      child: AnimatedPadding(
        padding: effectivePadding,
        duration: fushiMotionDuration(context, insetAnimationDuration),
        curve: insetAnimationCurve,
        child: MediaQuery.removeViewInsets(
          removeLeft: true,
          removeTop: true,
          removeRight: true,
          removeBottom: true,
          context: context,
          child: Align(
            alignment: alignment ?? dialogTheme.alignment ?? Alignment.center,
            child: ConstrainedBox(
              constraints: effectiveConstraints,
              child: surface,
            ),
          ),
        ),
      ),
    );
  }
}

/// Apple 对话框标题：17 semibold（桌面 15），label 色。
TextStyle _glassDialogTitleStyle(BuildContext context) {
  final ThemeData theme = Theme.of(context);
  return (theme.textTheme.titleLarge ?? const TextStyle()).copyWith(
    fontSize: fushiAppleCompact(context)
        ? 15 * fushiAppleMacScale(context)
        : 17,
    fontWeight: FontWeight.w600,
    height: 1.3,
    letterSpacing: 0,
    color: appleColorsOf(context).label,
  );
}

/// Apple 对话框正文：15（桌面 13），label 色。
TextStyle _glassDialogContentStyle(BuildContext context) {
  final ThemeData theme = Theme.of(context);
  return (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
    fontSize: fushiAppleCompact(context)
        ? 13 * fushiAppleMacScale(context)
        : 15,
    color: appleColorsOf(context).label,
    height: 1.35,
  );
}

/// macOS 26 sheet 的底部动作区：右对齐、间距 8，放不下时右对齐竖排；
/// 文字按钮在 [FushiDialogActionScope] 里画成系统灰胶囊。
Widget _glassSheetActions(
  List<Widget> actions, {
  MainAxisAlignment? alignment,
  OverflowBarAlignment? overflowAlignment,
  VerticalDirection? overflowDirection,
  double? overflowSpacing,
}) {
  return FushiDialogActionScope(
    child: OverflowBar(
      alignment: alignment ?? MainAxisAlignment.end,
      spacing: 8,
      overflowAlignment: overflowAlignment ?? OverflowBarAlignment.end,
      overflowDirection: overflowDirection ?? VerticalDirection.down,
      overflowSpacing: overflowSpacing ?? 8,
      children: actions,
    ),
  );
}

/// 内容是不是「纯文字」：是的话用库的 alert（[_FushiGlassAlert]），否则（表单 /
/// 列表 / 自绘）按表单式对话框排版（左对齐、宽度放宽）。
bool _isPlainTextContent(Widget? content) =>
    content == null ||
    content is Text ||
    content is SelectableText ||
    content is RichText;

/// 从调用方的动作按钮里读出的 alert 动作（库的 [GlassDialogAction] 只收文字与
/// 回调）。读不出来的动作（复选框、长按、自定义控件）返回 null，整个对话框改用
/// 表单面板，按钮原样保留。
@immutable
class _GlassAlertActionSpec {
  const _GlassAlertActionSpec({
    required this.label,
    required this.onPressed,
    this.destructive = false,
    this.primary = false,
    this.autofocus = false,
    this.foreground,
    this.countdown,
    this.key,
  });

  /// 调用方写在按钮上的 key，原样挂到库建出来的按钮上。
  final Key? key;
  final String label;
  final VoidCallback? onPressed;
  final bool destructive;

  /// 主操作样式（filled）。
  final bool primary;
  final bool autofocus;
  final Color? foreground;
  final Duration? countdown;

  /// [wrapperKey]：外层包装（[KeyedSubtree] / [FushiSheetAction]）的 key，按钮自己
  /// 没有 key 时用它。
  static _GlassAlertActionSpec? of(
    BuildContext context,
    Widget widget, {
    Key? wrapperKey,
  }) {
    final Key? key = widget.key ?? wrapperKey;
    return switch (widget) {
      FushiSheetAction(:final Widget child) => of(
        context,
        child,
        wrapperKey: key,
      ),
      KeyedSubtree(:final Widget child) => of(context, child, wrapperKey: key),
      FushiDialogAction() => _GlassAlertActionSpec(
        key: key,
        label: widget.label,
        onPressed: widget.onPressed,
        destructive: widget.kind == FushiDialogActionKind.destructive,
        primary: widget.kind == FushiDialogActionKind.primary,
        autofocus: widget.autofocus,
        countdown: widget.countdown,
      ),
      FushiTextButton() when widget.onLongPress == null => _button(
        context,
        key: key,
        label: widget.child ?? widget.label,
        onPressed: widget.onPressed,
        style: widget.style,
        destructive: widget.destructive,
        autofocus: widget.autofocus,
      ),
      FushiOutlinedButton() when widget.onLongPress == null => _button(
        context,
        key: key,
        label: widget.child ?? widget.label,
        onPressed: widget.onPressed,
        style: widget.style,
        destructive: widget.destructive,
        autofocus: widget.autofocus,
      ),
      FushiFilledButton() when widget.onLongPress == null => _button(
        context,
        key: key,
        label: widget.child ?? widget.label,
        onPressed: widget.onPressed,
        style: widget.style,
        filled: true,
        autofocus: widget.autofocus,
      ),
      ButtonStyleButton() when widget.onLongPress == null => _button(
        context,
        key: key,
        label: widget.child,
        onPressed: widget.onPressed,
        style: widget.style,
        filled: widget is FilledButton || widget is ElevatedButton,
        autofocus: widget.autofocus,
      ),
      _ => null,
    };
  }

  static _GlassAlertActionSpec? _button(
    BuildContext context, {
    required Key? key,
    required Widget? label,
    required VoidCallback? onPressed,
    required ButtonStyle? style,
    required bool autofocus,
    bool destructive = false,
    bool filled = false,
  }) {
    final String? text = label is Text ? label.data : null;
    if (text == null) return null;
    final Color error = Theme.of(context).colorScheme.error;
    final Color red = appleColorsOf(context).destructive;
    final Color? foreground =
        (label as Text).style?.color ??
        style?.foregroundColor?.resolve(const <WidgetState>{});
    final Color? background = style?.backgroundColor?.resolve(
      const <WidgetState>{},
    );
    final bool isDestructive =
        destructive ||
        foreground == error ||
        foreground == red ||
        background == error ||
        background == red;
    return _GlassAlertActionSpec(
      key: key,
      label: text,
      onPressed: onPressed,
      destructive: isDestructive,
      primary: filled && !isDestructive,
      autofocus: autofocus,
      // filled 按钮的字色是配它自己底色的，alert 里没有那块底。
      foreground: isDestructive || filled ? null : foreground,
    );
  }

  /// [actions] 全部读得出、且是库 alert 收得下的 1–3 个时返回列表，否则 null。
  static List<_GlassAlertActionSpec>? listOf(
    BuildContext context,
    List<Widget>? actions,
  ) {
    if (actions == null || actions.isEmpty || actions.length > 3) return null;
    final List<_GlassAlertActionSpec> specs = <_GlassAlertActionSpec>[];
    for (final Widget action in actions) {
      final _GlassAlertActionSpec? spec = of(context, action);
      if (spec == null) return null;
      specs.add(spec);
    }
    return specs;
  }
}

/// 纯文字 alert：库的 [GlassDialog]（键盘让位、标题正文滚动、两个动作放不下转
/// 竖排、Enter 触发默认动作都由它做）。这里补：倒计时动作（未到期禁用、标签带
/// 剩余秒数）、手柄 A 触发默认动作（库只接 Enter），以及 Apple 外观的默认动作用
/// 中性洗色底而不是强调色（用户 2026-11-24）；Fushi 外观的主操作铺主题色。
class _FushiGlassAlert extends StatefulWidget {
  const _FushiGlassAlert({required this.dialog, required this.actions});

  final FushiAlertDialog dialog;
  final List<_GlassAlertActionSpec> actions;

  @override
  State<_FushiGlassAlert> createState() => _FushiGlassAlertState();
}

class _FushiGlassAlertState extends State<_FushiGlassAlert>
    with StateResourceScope<_FushiGlassAlert> {
  int _elapsed = 0;

  int _remaining(_GlassAlertActionSpec spec) {
    return math.max(0, _seconds(spec.countdown) - _elapsed);
  }

  static int _seconds(Duration? delay) =>
      delay == null ? 0 : (delay.inMilliseconds / 1000).ceil();

  bool get _counting =>
      widget.actions.any((_GlassAlertActionSpec spec) => _remaining(spec) > 0);

  @override
  void initState() {
    super.initState();
    if (!_counting) return;
    ownTimer(
      Timer.periodic(const Duration(seconds: 1), (Timer timer) {
        if (!mounted) return;
        setState(() => _elapsed++);
        if (!_counting) timer.cancel();
      }),
    );
  }

  /// 默认动作：调用方标了 autofocus 的，否则唯一的主操作。
  _GlassAlertActionSpec? get _defaultAction {
    for (final _GlassAlertActionSpec spec in widget.actions) {
      if (spec.autofocus) return spec;
    }
    final Iterable<_GlassAlertActionSpec> primary = widget.actions.where(
      (_GlassAlertActionSpec spec) => spec.primary,
    );
    return primary.length == 1 ? primary.first : null;
  }

  @override
  Widget build(BuildContext context) {
    final FushiAlertDialog dialog = widget.dialog;
    final FushiAppleColors apple = appleColorsOf(context);
    final Widget? icon = dialog.icon;
    final Widget? title = dialog.title;
    final Widget? body = dialog.content;
    final String? titleText = title is Text ? title.data : null;
    final String? bodyText = body is Text ? body.data : null;
    // 库的标题 / 正文只收字符串；有图标或富文本标题时整段头部走 content。
    final bool nativeTitle =
        icon == null && (title == null || titleText != null);
    final Widget? content;
    if (nativeTitle) {
      content = bodyText == null ? body : null;
    } else {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (icon != null)
            IconTheme.merge(
              data: IconThemeData(
                color: dialog.iconColor ?? apple.label,
                size: 28,
              ),
              child: icon,
            ),
          if (icon != null && (title != null || body != null))
            const SizedBox(height: 10),
          if (title != null)
            DefaultTextStyle.merge(
              style: _glassDialogTitleStyle(context),
              child: title,
            ),
          if (title != null && body != null) const SizedBox(height: 8),
          if (body != null) body,
        ],
      );
    }

    final _GlassAlertActionSpec? defaultAction = _defaultAction;
    VoidCallback? callbackOf(_GlassAlertActionSpec spec) =>
        _remaining(spec) > 0 ? null : spec.onPressed;
    // Fushi 设计的主操作铺主题色；Apple 照 iOS 27 只加粗、不着色。还在倒计时的不着色。
    final bool themed = !isGlassDesign(context);
    bool accented(_GlassAlertActionSpec spec) =>
        themed && spec.primary && callbackOf(spec) != null;
    final double? maxWidth = dialog.constraints?.maxWidth;
    Widget alert = GlassDialog(
      title: nativeTitle ? titleText : null,
      message: nativeTitle ? bodyText : null,
      content: content,
      maxWidth: maxWidth != null && maxWidth.isFinite ? maxWidth : null,
      settings: fushiDialogGlassSettings(
        context,
        tint: (dialog.backgroundColor?.a ?? 0) > 0
            ? dialog.backgroundColor
            : null,
      ),
      quality: fushiGlassQuality(context, prominent: true),
      platformViewBackdrop: FushiOverPlatformView.of(context),
      actions: <GlassDialogAction>[
        for (final _GlassAlertActionSpec spec in widget.actions)
          GlassDialogAction(
            key: spec.key,
            label: _remaining(spec) > 0
                ? '${spec.label} (${_remaining(spec)})'
                : spec.label,
            // 并排还是竖排按整段倒计时里最宽的标签定：跟着秒数判断的话，归零那一刻
            // 会从竖排跳成并排，确认键就在手指底下换了位置。
            layoutLabels: <String>[
              for (int s = _seconds(spec.countdown); s > 0; s--)
                '${spec.label} ($s)',
            ],
            onPressed: callbackOf(spec),
            isPrimary: identical(spec, defaultAction),
            isDestructive: spec.destructive,
            tintColor: accented(spec)
                ? apple.accent
                : identical(spec, defaultAction)
                ? fushiAppleActionWash(context)
                : null,
            foregroundColor: spec.destructive
                ? apple.destructive
                : accented(spec)
                ? apple.onAccent
                : spec.foreground ?? apple.label,
          ),
      ],
    );
    if (defaultAction != null) {
      final VoidCallback? activate = callbackOf(defaultAction);
      alert = Actions(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (ActivateIntent _) {
              activate?.call();
              return null;
            },
          ),
        },
        child: alert,
      );
    }
    final String? label = dialog.semanticLabel;
    if (label != null) {
      alert = Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        namesRoute: true,
        label: label,
        child: alert,
      );
    }
    return Padding(
      padding: dialog.insetPadding ?? const EdgeInsets.all(16),
      // 自定义头部里依赖 Material 祖先的内容（可选中文本的菜单等）照常工作。
      child: Material(type: MaterialType.transparency, child: alert),
    );
  }
}

/// [AlertDialog] 的设计系统分派版。
class FushiAlertDialog extends StatelessWidget {
  const FushiAlertDialog({
    super.key,
    this.icon,
    this.iconPadding,
    this.iconColor,
    this.title,
    this.titlePadding,
    this.titleTextStyle,
    this.content,
    this.contentPadding,
    this.contentTextStyle,
    this.actions,
    this.actionsPadding,
    this.actionsAlignment,
    this.actionsOverflowAlignment,
    this.actionsOverflowDirection,
    this.actionsOverflowButtonSpacing,
    this.buttonPadding,
    this.backgroundColor,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.semanticLabel,
    this.insetPadding,
    this.clipBehavior,
    this.shape,
    this.alignment,
    this.constraints,
    this.scrollable,
  });

  final Widget? icon;
  final EdgeInsetsGeometry? iconPadding;
  final Color? iconColor;
  final Widget? title;
  final EdgeInsetsGeometry? titlePadding;
  final TextStyle? titleTextStyle;
  final Widget? content;
  final EdgeInsetsGeometry? contentPadding;
  final TextStyle? contentTextStyle;
  final List<Widget>? actions;
  final EdgeInsetsGeometry? actionsPadding;
  final MainAxisAlignment? actionsAlignment;
  final OverflowBarAlignment? actionsOverflowAlignment;
  final VerticalDirection? actionsOverflowDirection;
  final double? actionsOverflowButtonSpacing;
  final EdgeInsetsGeometry? buttonPadding;
  final Color? backgroundColor;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final String? semanticLabel;
  final EdgeInsets? insetPadding;
  final Clip? clipBehavior;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final BoxConstraints? constraints;

  /// null（默认）= 内容区「装得下原样、装不下就滚」（[FushiDialogContentScroll]）：
  /// 含输入框的对话框在键盘弹出 / 小窗口里不再溢出，调用点不必再手包
  /// `SingleChildScrollView`；吃满剩余高度的内容（列表）布局不变。
  /// true = [AlertDialog.scrollable]（标题与内容一起滚，内容拿无界高度）；
  /// false = 不套任何滚动，内容自己管高度。
  final bool? scrollable;

  @override
  Widget build(BuildContext context) {
    if (!usesAppleControls(context)) {
      return FushiDialogScrollbarInset(
        cornerRadius: _md3DialogCornerRadius(context, shape),
        child: AlertDialog(
          icon: _md3HeroIcon(),
          iconPadding: iconPadding,
          iconColor: iconColor,
          title: title,
          titlePadding: titlePadding,
          titleTextStyle: titleTextStyle,
          content: _scrollableContent(),
          contentPadding: contentPadding,
          contentTextStyle: contentTextStyle,
          actions: actions,
          actionsPadding: actionsPadding,
          actionsAlignment: actionsAlignment,
          actionsOverflowAlignment: actionsOverflowAlignment,
          actionsOverflowDirection: actionsOverflowDirection,
          actionsOverflowButtonSpacing: actionsOverflowButtonSpacing,
          buttonPadding: buttonPadding,
          backgroundColor: backgroundColor,
          elevation: elevation,
          shadowColor: shadowColor,
          surfaceTintColor: surfaceTintColor,
          semanticLabel: semanticLabel,
          insetPadding: _resolveDialogInset(context, insetPadding),
          clipBehavior: clipBehavior,
          shape: shape,
          alignment: alignment,
          constraints: _resolveMd3DialogConstraints(context, constraints),
          scrollable: scrollable ?? false,
        ),
      );
    }
    return _buildGlass(context);
  }

  /// 内容区按 [scrollable] 套滚动外壳（null 才套，见字段注释）。
  Widget? _scrollableContent() {
    final Widget? raw = content;
    if (raw == null || scrollable != null) return raw;
    return FushiDialogContentScroll(child: raw);
  }

  /// M3E：调用方给的图标包进形状库装饰底（[FushiDialogHeroIcon]，9 瓣饼干 +
  /// secondaryContainer；给了 [iconColor] 时按该色淡染）。已经是 hero 的原样用。
  Widget? _md3HeroIcon() {
    final Widget? raw = icon;
    if (raw == null || raw is FushiDialogHeroIcon) return raw;
    return FushiDialogHeroIcon(color: iconColor, child: raw);
  }

  /// Apple 形态，按内容分两种：
  /// - 纯文字 = 库的 alert（[_FushiGlassAlert]）；
  /// - 其余（含动作不是普通按钮 / 多于三个、调用方指定了对齐）= macOS 26 sheet：
  ///   标题靠左（调用方的 icon 缩成标题左侧的单色小图标），内容左对齐，动作右
  ///   对齐成一排胶囊，宽 320–520。
  Widget _buildGlass(BuildContext context) {
    final List<_GlassAlertActionSpec>? alertActions =
        _isPlainTextContent(content) && alignment == null
        ? _GlassAlertActionSpec.listOf(context, actions)
        : null;
    return alertActions == null
        ? _buildAppleSheet(context)
        : _FushiGlassAlert(dialog: this, actions: alertActions);
  }

  Widget _wrapTitle(BuildContext context) {
    return DefaultTextStyle(
      style: titleTextStyle ?? _glassDialogTitleStyle(context),
      textAlign: TextAlign.start,
      child: Semantics(
        namesRoute:
            semanticLabel == null &&
            defaultTargetPlatform != TargetPlatform.iOS,
        container: true,
        child: title!,
      ),
    );
  }

  Widget _wrapContent(BuildContext context) {
    return DefaultTextStyle(
      style: contentTextStyle ?? _glassDialogContentStyle(context),
      textAlign: TextAlign.start,
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        child: _scrollableContent()!,
      ),
    );
  }

  /// 把头 / 内容 / 动作三段拼成面板里的列；[scrollable] 时头与内容一起滚。
  Widget _assemble(
    List<Widget> head,
    Widget? contentWidget,
    Widget? actionsWidget,
  ) {
    final List<Widget> columnChildren;
    if (scrollable ?? false) {
      columnChildren = <Widget>[
        if (head.isNotEmpty || contentWidget != null)
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ...head,
                  if (contentWidget != null) contentWidget,
                ],
              ),
            ),
          ),
        if (actionsWidget != null) actionsWidget,
      ];
    } else {
      columnChildren = <Widget>[
        ...head,
        if (contentWidget != null) Flexible(child: contentWidget),
        if (actionsWidget != null) actionsWidget,
      ];
    }
    Widget dialogChild = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: columnChildren,
    );
    if (semanticLabel != null) {
      dialogChild = Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        namesRoute: true,
        label: semanticLabel,
        child: dialogChild,
      );
    }
    return dialogChild;
  }

  Widget _buildAppleSheet(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final double pad = _sheetPad(context);
    final bool compact = fushiAppleCompact(context);
    final double macScale = fushiAppleMacScale(context);
    final bool hasHead = title != null || icon != null;
    final List<Widget> head = <Widget>[
      if (hasHead)
        Padding(
          padding:
              titlePadding ??
              EdgeInsets.fromLTRB(pad, pad, pad, content == null ? pad : 0),
          child: Row(
            children: <Widget>[
              // 调用方的 icon 不再是左上角彩色方块：缩成标题左侧的单色小图标。
              if (icon != null) ...<Widget>[
                IconTheme(
                  data: IconThemeData(
                    color: iconColor ?? apple.secondaryLabel,
                    size: compact ? 17 * macScale : 20,
                  ),
                  child: icon!,
                ),
                if (title != null) SizedBox(width: compact ? 8 * macScale : 10),
              ],
              if (title != null) Expanded(child: _wrapTitle(context)),
            ],
          ),
        ),
    ];
    final Widget? contentWidget = content == null
        ? null
        : Padding(
            padding:
                contentPadding ??
                EdgeInsets.fromLTRB(pad, hasHead ? 12 : pad, pad, pad),
            child: _wrapContent(context),
          );
    Widget? actionsWidget;
    final List<Widget>? acts = actions;
    if (acts != null && acts.isNotEmpty) {
      actionsWidget = Padding(
        padding: actionsPadding ?? EdgeInsets.fromLTRB(pad, 0, pad, pad),
        child: _glassSheetActions(
          acts,
          alignment: actionsAlignment,
          overflowAlignment: actionsOverflowAlignment,
          overflowDirection: actionsOverflowDirection,
          overflowSpacing: actionsOverflowButtonSpacing,
        ),
      );
    }
    return _FushiGlassDialogShell(
      radius: _kSheetRadius,
      tint: backgroundColor,
      insetPadding: insetPadding,
      alignment: alignment,
      constraints: constraints,
      defaultConstraints: const BoxConstraints(
        minWidth: _kGlassDialogFormMinWidth,
        maxWidth: _kGlassDialogFormMaxWidth,
      ),
      clipBehavior: clipBehavior,
      semanticsRole: SemanticsRole.alertDialog,
      // 表单式按内容取宽（夹在 320–520 之间）。
      child: IntrinsicWidth(
        child: _assemble(head, contentWidget, actionsWidget),
      ),
    );
  }
}

/// [SimpleDialog] 的默认内边距（与 Material 同值），Apple 下据此判断调用方
/// 有没有改过。
const EdgeInsets _kSimpleDialogTitlePadding = EdgeInsets.fromLTRB(
  24.0,
  24.0,
  24.0,
  0.0,
);
const EdgeInsets _kSimpleDialogContentPadding = EdgeInsets.fromLTRB(
  0.0,
  12.0,
  0.0,
  16.0,
);

/// [SimpleDialog] 的设计系统分派版。
class FushiSimpleDialog extends StatelessWidget {
  const FushiSimpleDialog({
    super.key,
    this.title,
    this.titlePadding = _kSimpleDialogTitlePadding,
    this.titleTextStyle,
    this.children,
    this.contentPadding = _kSimpleDialogContentPadding,
    this.contentTextStyle,
    this.backgroundColor,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.semanticLabel,
    this.insetPadding,
    this.clipBehavior,
    this.shape,
    this.alignment,
    this.constraints,
  });

  final Widget? title;
  final EdgeInsetsGeometry titlePadding;
  final TextStyle? titleTextStyle;
  final List<Widget>? children;
  final EdgeInsetsGeometry contentPadding;
  final TextStyle? contentTextStyle;
  final Color? backgroundColor;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final String? semanticLabel;
  final EdgeInsets? insetPadding;
  final Clip? clipBehavior;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context) {
    if (!usesAppleControls(context)) {
      return FushiDialogScrollbarInset(
        cornerRadius: _md3DialogCornerRadius(context, shape),
        child: SimpleDialog(
          title: title,
          titlePadding: titlePadding,
          titleTextStyle: titleTextStyle,
          contentPadding: contentPadding,
          contentTextStyle: contentTextStyle,
          backgroundColor: backgroundColor,
          elevation: elevation,
          shadowColor: shadowColor,
          surfaceTintColor: surfaceTintColor,
          semanticLabel: semanticLabel,
          insetPadding: _resolveDialogInset(context, insetPadding),
          clipBehavior: clipBehavior,
          shape: shape,
          alignment: alignment,
          constraints: _resolveMd3DialogConstraints(context, constraints),
          children: children,
        ),
      );
    }
    // macOS 26 sheet 形态的选择列表：标题靠左，下面是菜单式选项行。默认
    // 内边距（Material 的 24 / 12 / 16）换成 sheet 的节奏；调用方显式改过
    // 的照用。
    final double pad = _sheetPad(context);
    final EdgeInsetsGeometry effectiveTitlePadding =
        titlePadding == _kSimpleDialogTitlePadding
        ? EdgeInsets.fromLTRB(pad, pad, pad, 6)
        : titlePadding;
    final EdgeInsetsGeometry effectiveContentPadding =
        contentPadding == _kSimpleDialogContentPadding
        ? EdgeInsets.fromLTRB(0, title == null ? 8 : 0, 0, 8)
        : contentPadding;
    Widget body = IntrinsicWidth(
      stepWidth: 20,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 280),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (title != null)
              Padding(
                padding: effectiveTitlePadding,
                child: DefaultTextStyle(
                  style: titleTextStyle ?? _glassDialogTitleStyle(context),
                  textAlign: TextAlign.start,
                  child: Semantics(
                    namesRoute:
                        semanticLabel == null &&
                        defaultTargetPlatform != TargetPlatform.iOS,
                    container: true,
                    child: title,
                  ),
                ),
              ),
            if (children != null)
              Flexible(
                child: SingleChildScrollView(
                  padding: effectiveContentPadding,
                  child: DefaultTextStyle(
                    style:
                        contentTextStyle ?? _glassDialogContentStyle(context),
                    child: ListBody(children: children!),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (semanticLabel != null) {
      body = Semantics(
        scopesRoute: true,
        explicitChildNodes: true,
        namesRoute: true,
        label: semanticLabel,
        child: body,
      );
    }
    return _FushiGlassDialogShell(
      tint: backgroundColor,
      insetPadding: insetPadding,
      alignment: alignment,
      constraints: constraints,
      defaultConstraints: const BoxConstraints(minWidth: 280, maxWidth: 440),
      clipBehavior: clipBehavior,
      child: body,
    );
  }
}

/// [SimpleDialogOption] 的设计系统分派版。玻璃下是一条 iOS 菜单式选项行
/// （无底，悬停 / 焦点 / 按下铺中性灰高亮，Enter / 手柄 A 走 ActivateIntent）。
class FushiSimpleDialogOption extends StatelessWidget {
  const FushiSimpleDialogOption({
    super.key,
    this.onPressed,
    this.padding,
    this.child,
  });

  final VoidCallback? onPressed;
  final EdgeInsets? padding;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    if (!usesAppleControls(context)) {
      // M3E：选项行左右内缩 12、圆角 16 的状态层（不再横贯整个对话框），
      // 文字起点与默认 SimpleDialogOption（左 24）对齐。
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Material(
          type: MaterialType.transparency,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(16)),
          ),
          clipBehavior: Clip.antiAlias,
          child: SimpleDialogOption(
            onPressed: onPressed,
            padding:
                padding ??
                const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            child: child,
          ),
        ),
      );
    }
    final FushiAppleColors apple = appleColorsOf(context);
    final bool compact = fushiAppleCompact(context);
    final double macScale = fushiAppleMacScale(context);
    final Color fg = onPressed != null ? apple.label : apple.tertiaryLabel;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 * macScale : 10),
      child: FushiCupertinoButtonGate(
        enabled: onPressed != null,
        child: CupertinoButton(
          onPressed: onPressed,
          focusColor: apple.accent,
          minimumSize: Size(0, compact ? 36 * macScale : 44),
          borderRadius: BorderRadius.circular(compact ? 8 * macScale : 12),
          alignment: AlignmentDirectional.centerStart,
          padding:
              padding ??
              EdgeInsets.symmetric(
                vertical: 6,
                horizontal: compact ? 12 * macScale : 14,
              ),
          child: IconTheme.merge(
            data: IconThemeData(color: fg),
            child: DefaultTextStyle(
              style: DefaultTextStyle.of(context).style.copyWith(color: fg),
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}

/// [Dialog] 的设计系统分派版（含 `.fullscreen`）。
class FushiDialog extends StatelessWidget {
  const FushiDialog({
    super.key,
    this.backgroundColor,
    this.elevation,
    this.shadowColor,
    this.surfaceTintColor,
    this.insetAnimationDuration = const Duration(milliseconds: 100),
    this.insetAnimationCurve = Curves.decelerate,
    this.insetPadding,
    this.clipBehavior,
    this.shape,
    this.alignment,
    this.child,
    this.semanticsRole = SemanticsRole.dialog,
    this.constraints,
  }) : _fullscreen = false;

  const FushiDialog.fullscreen({
    super.key,
    this.backgroundColor,
    this.insetAnimationDuration = Duration.zero,
    this.insetAnimationCurve = Curves.decelerate,
    this.child,
    this.semanticsRole = SemanticsRole.dialog,
  }) : elevation = 0,
       shadowColor = null,
       surfaceTintColor = null,
       insetPadding = EdgeInsets.zero,
       clipBehavior = Clip.none,
       shape = null,
       alignment = null,
       constraints = null,
       _fullscreen = true;

  final Color? backgroundColor;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final Duration insetAnimationDuration;
  final Curve insetAnimationCurve;
  final EdgeInsets? insetPadding;
  final Clip? clipBehavior;
  final ShapeBorder? shape;
  final AlignmentGeometry? alignment;
  final Widget? child;
  final SemanticsRole semanticsRole;
  final BoxConstraints? constraints;
  final bool _fullscreen;

  @override
  Widget build(BuildContext context) {
    // 嵌入动画（键盘推起时的内边距补间）随墨水屏 / 减弱动态效果归零；三条分支
    // 共用一个门控后的时长。
    final Duration inset = fushiMotionDuration(context, insetAnimationDuration);
    if (!usesAppleControls(context)) {
      if (_fullscreen) {
        return Dialog.fullscreen(
          backgroundColor: backgroundColor,
          insetAnimationDuration: inset,
          insetAnimationCurve: insetAnimationCurve,
          semanticsRole: semanticsRole,
          child: child,
        );
      }
      return FushiDialogScrollbarInset(
        cornerRadius: _md3DialogCornerRadius(context, shape),
        child: Dialog(
          backgroundColor: backgroundColor,
          elevation: elevation,
          shadowColor: shadowColor,
          surfaceTintColor: surfaceTintColor,
          insetAnimationDuration: inset,
          insetAnimationCurve: insetAnimationCurve,
          insetPadding: _resolveDialogInset(context, insetPadding),
          clipBehavior: clipBehavior,
          shape: shape,
          alignment: alignment,
          semanticsRole: semanticsRole,
          constraints: constraints,
          child: child,
        ),
      );
    }
    return _FushiGlassDialogShell(
      tint: backgroundColor,
      insetPadding: insetPadding,
      alignment: alignment,
      constraints: constraints,
      clipBehavior: clipBehavior,
      semanticsRole: semanticsRole,
      insetAnimationDuration: inset,
      insetAnimationCurve: insetAnimationCurve,
      fullscreen: _fullscreen,
      child: child ?? const SizedBox.shrink(),
    );
  }
}

// ===========================================================================
// 弹出菜单
// ===========================================================================

// ---------------------------------------------------------------------------
// 菜单定位与展开（用户 2026-10-04「下拉框这些弹出位置也优化一下」）
//
// 两套设计系统同一条定位规则（showFushiMenu / FushiPopupMenuButton /
// FushiOverflowMenu / 各下拉都走这里）：
// - 菜单在触发器**下方 6px** 展开、起始缘对齐触发器起始缘（RTL 对齐右缘），
//   宽度不小于触发器（不超过各自的最大宽度）；**不再盖住触发器**（Material
//   PopupMenuButton 默认 over 会把菜单顶对齐按钮顶）；
// - 下方放不下就翻到上方（同样 6px）；水平越界向内平移；距屏幕 / 窗口边至少
//   8px（再让开系统安全区与软键盘）；两侧都放不下时限高、菜单内滚动。
// - 右键菜单这类「点」锚（≤2px）不留间距，左上角落在点上。
// 动效：Apple = liquid_glass_widgets `GlassMenu` 的原生形变（水滴拉出、液态脖子、
// 文字随面板缩放聚焦、收回时按钮被顶一下），菜单从按钮处长出并盖住按钮（iOS 27
// 同）；上面的 6px 间距只用于 MD3 与减弱动态效果。见 [FushiGlassMenu]。
// MD3 = 淡入 + 从锚定边向外的下拉展开（翻到上方时自下而上）。
// 系统「减少动态效果」与墨水屏（fushiMotionEnabled）下直接出现。
// ---------------------------------------------------------------------------

/// 菜单与触发器之间的间距。
const double _kMenuAnchorGap = 6;

/// 菜单与屏幕 / 窗口边（安全区内）的最小距离。
const double _kMenuScreenMargin = 8;

/// 限高滚动时菜单至少保留的高度：锚点上下都只剩一条缝时不硬塞进缝里，
/// 改为在安全区内平移（允许压住触发器），避免菜单只剩一两行。
const double _kMenuMinScrollHeight = 120;

/// 尺寸 ≤ 这个值的锚视为「点」（右键 / 长按位置），不留间距、不变形圆角。
const double _kMenuPointAnchorExtent = 2;

/// MD3 菜单默认时长（调用方给了 popUpAnimationStyle 就用调用方的）：M3E
/// fast spatial 弹簧展开（[fushiM3eMenuAnimationStyle]）。
final Duration _kMd3MenuOpenDuration = fushiM3eMenuAnimationStyle.duration!;
final Duration _kMd3MenuCloseDuration =
    fushiM3eMenuAnimationStyle.reverseDuration!;

/// MD3 菜单默认宽度（与 Material 弹出菜单一致：112–280）。
const BoxConstraints _kMd3MenuConstraints = BoxConstraints(
  minWidth: 112,
  maxWidth: 280,
);

// ---------------------------------------------------------------------------
// 菜单锚点（BUG-261 / 381 / 781 同类的根因收口）
//
// 锚点只有三种来源：触发器控件（[fushiMenuAnchorPosition]）、一个已拿到的渲染盒
// （[fushiMenuBoxPosition]）、指针按下处的窗口坐标（[fushiMenuPointerPosition]）。
// 三者都在**菜单路由布局时**、用路由**实际所在的 Overlay** 的渲染盒换算：
//
// - 旧写法是每个调用点自己 `Overlay.of(context)` / `Navigator.of(context).overlay`
//   取一个 Overlay、算好 [RelativeRect] 再交给 [showFushiMenu]。算坐标用的 Overlay
//   与菜单真正压进去的 Overlay 不是同一个（嵌套 Overlay / rootNavigator 不一致）、
//   或两者之间隔着一层界面缩放（全局 / 视频面板的 [FushiAppUiScale]）时，菜单就偏离
//   指针——这是同一个缺陷在四十多个调用点各自显形（反馈 LfgX1EKRTa / 1gDCLJDr8C）。
// - 现在 [showFushiMenu] 只收 [PopupMenuPositionBuilder]，调用点只描述「锚在哪」
//   （窗口坐标 / 控件），换算由这里在路由自己的坐标系里做，调用点写不出错的那一种。
// ---------------------------------------------------------------------------

/// 菜单路由所在 Overlay 的渲染盒（[context] 是路由页面里的 context）。
RenderBox? _menuOverlayBox(BuildContext context) {
  final RenderObject? overlay = Overlay.maybeOf(
    context,
  )?.context.findRenderObject();
  if (overlay is! RenderBox || !overlay.attached || !overlay.hasSize) {
    return null;
  }
  return overlay;
}

/// 窗口坐标 [globalPosition] 在**菜单路由所在 Overlay** 里的本地坐标（[context] 是
/// 路由页面里的 context；Overlay 还没排好版时原样返回）。自带菜单路由（不经
/// [showFushiMenu]）要把右键锚点定位进 Overlay 时只能经它换算，不许在路由外
/// `Overlay.of` / `Navigator.overlay` 自取盒子算（那是「算坐标的 Overlay 与菜单
/// 实际压进的不是同一个」的缺陷来源，见 context_menu_unified_guard_test）。
Offset fushiMenuOverlayLocalPosition(
  BuildContext context,
  Offset globalPosition,
) => _menuOverlayBox(context)?.globalToLocal(globalPosition) ?? globalPosition;

/// 以渲染盒 [box] 为锚的菜单位置：默认整块盒子矩形（菜单在其下方 6px 展开、至少
/// 与它同宽）；[rect] 给出盒内的一块子矩形（如只取底边 / 右缘）时以它为锚。
PopupMenuPositionBuilder fushiMenuBoxPosition(
  RenderBox box, {
  Rect Function(Size size)? rect,
}) => _boxPosition(() => box, rect);

/// 以 [anchor] 的渲染盒为锚的菜单位置（整块触发器矩形，菜单在其下方 6px
/// 展开、至少与它同宽）。下拉 / 自定义触发器调 [showFushiMenu] 时用它；[rect]
/// 同 [fushiMenuBoxPosition]。
PopupMenuPositionBuilder fushiMenuAnchorPosition(
  BuildContext anchor, {
  Rect Function(Size size)? rect,
}) =>
    _boxPosition(() => anchor.mounted ? anchor.findRenderObject() : null, rect);

PopupMenuPositionBuilder _boxPosition(
  RenderObject? Function() boxOf,
  Rect Function(Size size)? rect,
) {
  RelativeRect? last;
  return (BuildContext context, BoxConstraints constraints) {
    final RenderObject? box = boxOf();
    final RenderBox? overlay = _menuOverlayBox(context);
    // 菜单开着时触发器可能被卸载（列表滚走 / 页面重建）；此后的重新布局
    // 沿用最后一次算出的位置，而不是读已失效的渲染盒。
    if (box is! RenderBox || overlay == null || !box.attached || !box.hasSize) {
      return last ?? RelativeRect.fromSize(Rect.zero, constraints.biggest);
    }
    final Rect local = MatrixUtils.transformRect(
      box.getTransformTo(overlay),
      rect?.call(box.size) ?? Offset.zero & box.size,
    );
    return last = RelativeRect.fromRect(local, Offset.zero & overlay.size);
  };
}

/// 以窗口坐标 [globalPosition]（`PointerEvent.position` / 右键派发的锚点）为
/// 「点」锚的菜单位置：菜单左上角落在该点（放不下就向内翻 / 平移）。
PopupMenuPositionBuilder fushiMenuPointerPosition(Offset globalPosition) =>
    fushiMenuGlobalRectPosition(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
    );

/// 以窗口坐标矩形 [globalRect] 为锚的菜单位置（调用方手里只有窗口坐标时用；
/// 有触发器控件 / 渲染盒就用 [fushiMenuAnchorPosition] / [fushiMenuBoxPosition]）。
PopupMenuPositionBuilder fushiMenuGlobalRectPosition(Rect globalRect) =>
    (BuildContext context, BoxConstraints constraints) {
      final RenderBox? overlay = _menuOverlayBox(context);
      final Rect local = overlay == null
          ? globalRect
          : Rect.fromPoints(
              overlay.globalToLocal(globalRect.topLeft),
              overlay.globalToLocal(globalRect.bottomRight),
            );
      return RelativeRect.fromRect(
        local,
        Offset.zero & (overlay?.size ?? constraints.biggest),
      );
    };

/// [box] 在窗口坐标里的矩形（沿真实渲染变换链，界面缩放下尺寸也按窗口量算；
/// `localToGlobal(Offset.zero) & box.size` 在缩放下尺寸是错的）。
Rect fushiGlobalRectOf(RenderBox box) =>
    MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);

/// 桌面右键 / 指针处上下文菜单的唯一入口：在 [globalPosition]（窗口坐标）弹出
/// 设计系统菜单（MD3 = M3E 菜单面，Apple = 玻璃菜单）。
///
/// 菜单项只收 [FushiMenuItemData]（`FushiPopupMenuItem`：图标 + 文字的 M3E 行，
/// Apple 下画原生菜单行）与 [PopupMenuDivider]——右键菜单在各页面长得一样，不再
/// 各自拼 `PopupMenuItem(child: Row(…))`。长按 / 键盘 / 手柄打开、没有指针坐标的
/// 路径仍由调用方决定（多半是底部面板或以触发器为锚的 [showFushiMenu]）。
Future<T?> showFushiContextMenu<T>({
  required BuildContext context,
  required Offset globalPosition,
  required List<PopupMenuEntry<T>> items,
  T? initialValue,
  bool useRootNavigator = false,
}) {
  assert(
    items.every(
      (PopupMenuEntry<T> e) => e is FushiMenuItemData || e is PopupMenuDivider,
    ),
    'showFushiContextMenu items must be FushiPopupMenuItem / PopupMenuDivider',
  );
  return showFushiMenu<T>(
    context: context,
    positionBuilder: fushiMenuPointerPosition(globalPosition),
    items: items,
    initialValue: initialValue,
    useRootNavigator: useRootNavigator,
  );
}

/// 菜单宽度至少等于触发器宽度（不超过 [constraints] 的最大宽度）。
BoxConstraints _menuAtLeastAnchorWidth(
  BoxConstraints constraints,
  double anchorWidth,
) {
  if (anchorWidth <= 0) return constraints;
  final double minWidth = math.max(
    constraints.minWidth,
    math.min(anchorWidth, constraints.maxWidth),
  );
  return constraints.copyWith(minWidth: minWidth);
}

/// [showMenu] 的设计系统分派版，签名逐参一致——只有一处不同：位置只收
/// [positionBuilder]（[fushiMenuAnchorPosition] / [fushiMenuBoxPosition] /
/// [fushiMenuPointerPosition]），不收调用点自己算好的 `RelativeRect`，锚点一律
/// 由菜单路由在自己所在的 Overlay 里换算（见「菜单锚点」节）。两套设计系统都推同一条
/// [_FushiMenuRoute]（定位规则见上），区别只在面板与动效：MD3 是 Material
/// 菜单面（参数 / PopupMenuTheme 照用）+ 淡入下拉展开；Apple 是玻璃面板 +
/// 从触发器变形展开。菜单项仍是调用方给的 [PopupMenuEntry]
/// （[PopupMenuItem.handleTap] 照常 `Navigator.pop(value)`），打开时焦点落在
/// [initialValue] 对应项（否则第一项），方向键沿框架 / 全局焦点引擎在项间
/// 移动，Enter / 手柄 A 激活，Esc / 手柄 B / 点屏障关闭；取消关闭后焦点回到
/// 打开前的焦点（键盘打开时就是触发器）。
Future<T?> showFushiMenu<T>({
  required BuildContext context,
  required PopupMenuPositionBuilder positionBuilder,
  required List<PopupMenuEntry<T>> items,
  T? initialValue,
  double? elevation,
  Color? shadowColor,
  Color? surfaceTintColor,
  String? semanticLabel,
  ShapeBorder? shape,
  EdgeInsetsGeometry? menuPadding,
  Color? color,
  bool useRootNavigator = false,
  BoxConstraints? constraints,
  Clip clipBehavior = Clip.none,
  RouteSettings? routeSettings,
  AnimationStyle? popUpAnimationStyle,
  bool? requestFocus,
}) {
  assert(items.isNotEmpty);
  assert(debugCheckHasMaterialLocalizations(context));
  final bool apple = usesFluidMenu(context);
  final MaterialLocalizations l10n = MaterialLocalizations.of(context);
  // 与 showMenu 一致：Apple 平台的 MD3 菜单不读「弹出菜单」标签。
  String? label = semanticLabel;
  if (apple) {
    label ??= l10n.popupMenuLabel;
  } else {
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        break;
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
      case TargetPlatform.linux:
      case TargetPlatform.windows:
        label ??= l10n.popupMenuLabel;
    }
  }
  final NavigatorState navigator = Navigator.of(
    context,
    rootNavigator: useRootNavigator,
  );
  final FocusNode? returnFocus = FocusManager.instance.primaryFocus;
  // 「键盘 / 手柄打开」= 传统焦点高亮模式下，打开时有具体控件（通常就是
  // 触发器）持有焦点。只有这时才把焦点落进菜单项；鼠标 / 触摸打开不预先
  // 高亮某一项（与 macOS / iOS 原生菜单一致）。
  final bool keyboardOpened =
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional &&
      returnFocus != null &&
      returnFocus is! FocusScopeNode;
  final _FushiMenuRoute<T> route = _FushiMenuRoute<T>(
    apple: apple,
    triggerHost: apple
        ? FushiMenuTriggerRef.of(context.findRenderObject())
        : null,
    focusItemOnOpen: keyboardOpened,
    positionBuilder: positionBuilder,
    items: items,
    initialValue: initialValue,
    elevation: elevation,
    shadowColor: shadowColor,
    surfaceTintColor: surfaceTintColor,
    semanticLabel: label,
    shape: shape,
    menuPadding: menuPadding,
    color: color,
    constraints: constraints,
    clipBehavior: clipBehavior,
    barrierLabel: l10n.menuDismissLabel,
    popUpAnimationStyle: popUpAnimationStyle,
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
    settings: routeSettings,
    requestFocus: requestFocus,
  );
  // 在场登记由路由自己按生命周期管（install 登记，didComplete / dispose 注销），
  // 不靠 push 返回的 future：菜单开着时整个 Navigator 被销毁，future 不会完成。
  // 任何时刻至多一个菜单：平台视图（macOS WebView）吞掉点击时旧菜单的遮罩收不到
  // 事件，不先关掉就会一层层叠上去（反馈 U_8sCB0h_f）。
  FushiMenuPresence.instance.dismissAll();
  return navigator.push(route).then<T?>((T? value) {
    // 取消（Esc / B / 点外面）后把焦点还给打开前的节点：路由出栈时
    // 下层作用域只会恢复「它记得的」焦点，触发器若是被代码 / 手柄聚焦的，
    // 这里显式补一次。选中某项后不抢焦点（选项可能已推了新页面）。
    if (value == null) _restoreMenuReturnFocus(returnFocus);
    return value;
  });
}

void _restoreMenuReturnFocus(FocusNode? node) {
  final BuildContext? ctx = node?.context;
  if (node == null || ctx == null || !ctx.mounted) return;
  if (!node.canRequestFocus || node.hasFocus) return;
  final ModalRoute<Object?>? route = ModalRoute.of(ctx);
  if (route != null && !route.isCurrent) return;
  node.requestFocus();
}

class _FushiMenuRoute<T> extends PopupRoute<T>
    with FushiGlassMenuRouteMixin<T> {
  _FushiMenuRoute({
    required this.apple,
    required this.triggerHost,
    required this.focusItemOnOpen,
    required this.positionBuilder,
    required this.items,
    required this.initialValue,
    required this.elevation,
    required this.shadowColor,
    required this.surfaceTintColor,
    required this.semanticLabel,
    required this.shape,
    required this.menuPadding,
    required this.color,
    required this.constraints,
    required this.clipBehavior,
    required this.barrierLabel,
    required this.popUpAnimationStyle,
    required this.capturedThemes,
    super.settings,
    super.requestFocus,
  });

  final bool apple;

  @override
  bool get usesGlassMenu => apple;

  /// Apple：菜单从哪枚按钮长出来（null = 锚点不是按钮，菜单从零长出）。
  final FushiMenuTriggerRef? triggerHost;

  /// 打开时是否把焦点落进菜单项（当前项，否则第一项）。
  final bool focusItemOnOpen;
  final PopupMenuPositionBuilder positionBuilder;
  final List<PopupMenuEntry<T>> items;
  final T? initialValue;
  final double? elevation;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final String? semanticLabel;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? menuPadding;
  final Color? color;
  final BoxConstraints? constraints;
  final Clip clipBehavior;
  final AnimationStyle? popUpAnimationStyle;
  final CapturedThemes capturedThemes;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  /// 调用方显式要了无动画（[AnimationStyle.noAnimation]）。墨水屏与系统减弱动效
  /// 走 [fushiRouteMotionDuration]（同 fushiMotionEnabled 一处判据，HBK-AUDIT-042）。
  bool get _noAnimation => popUpAnimationStyle?.duration == Duration.zero;

  @override
  Duration get transitionDuration {
    if (_noAnimation) return Duration.zero;
    // Apple 的弹簧时长由弹簧本身决定，不吃调用方的 MD3 动效时长。
    return fushiRouteMotionDuration(
      this,
      apple
          ? kFushiGlassMenuOpenDuration
          : popUpAnimationStyle?.duration ?? _kMd3MenuOpenDuration,
    );
  }

  @override
  Duration get reverseTransitionDuration {
    if (_noAnimation) return Duration.zero;
    return fushiRouteMotionDuration(
      this,
      apple
          ? kFushiGlassMenuCloseDuration
          : popUpAnimationStyle?.reverseDuration ?? _kMd3MenuCloseDuration,
    );
  }

  /// 面板展开进度（MD3 用；Apple 不形变时恒为就位）。
  CurvedAnimation? _progress;

  /// 内容不透明度。
  CurvedAnimation? _opacity;

  void _ensureCurves(Animation<double> animation) {
    if (_progress != null) return;
    _progress = CurvedAnimation(
      parent: animation,
      curve: popUpAnimationStyle?.curve ?? fushiM3eMenuAnimationStyle.curve!,
      reverseCurve:
          popUpAnimationStyle?.reverseCurve ??
          fushiM3eMenuAnimationStyle.reverseCurve!,
    );
    // 与 Material 弹出菜单同节奏：前 1/3 淡入，关闭时前 2/3 淡出。
    _opacity = CurvedAnimation(
      parent: animation,
      curve: const Interval(0, 1 / 3),
      reverseCurve: const Interval(0, 2 / 3),
    );
  }

  /// [FushiMenuPresence] 的注销回调；null = 未登记 / 已注销。
  VoidCallback? _unregisterPresence;

  void _releasePresence() {
    final VoidCallback? unregister = _unregisterPresence;
    _unregisterPresence = null;
    unregister?.call();
  }

  @override
  void install() {
    super.install();
    _unregisterPresence ??= FushiMenuPresence.instance.register(this);
  }

  @override
  void didComplete(T? result) {
    // 出栈（选中 / 取消 / 被移除）即不在场，退场动效期间不再算菜单开着。
    _releasePresence();
    super.didComplete(result);
  }

  @override
  void dispose() {
    // Navigator 整体销毁时路由只 dispose、不 didComplete：这里兜住，登记不泄漏。
    _releasePresence();
    triggerHost?.release();
    _progress?.dispose();
    _opacity?.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    _ensureCurves(animation);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final RelativeRect relative = positionBuilder(context, box);
        final Rect anchor = relative.toRect(Offset.zero & box.biggest);
        final bool point =
            anchor.width <= _kMenuPointAnchorExtent &&
            anchor.height <= _kMenuPointAnchorExtent;
        if (apple) {
          return capturedThemes.wrap(
            _FushiGlassMenuPage<T>(
              route: this,
              anchor: anchor,
              minWidth: point ? 0 : anchor.width,
            ),
          );
        }
        final MediaQueryData mq = MediaQuery.of(context);
        // 系统栏与软键盘都要让开：逐边取两者较大值。
        final EdgeInsets safeArea = EdgeInsets.fromLTRB(
          math.max(mq.padding.left, mq.viewInsets.left),
          math.max(mq.padding.top, mq.viewInsets.top),
          math.max(mq.padding.right, mq.viewInsets.right),
          math.max(mq.padding.bottom, mq.viewInsets.bottom),
        );
        final BoxConstraints menuConstraints = _menuAtLeastAnchorWidth(
          constraints ?? _kMd3MenuConstraints,
          point ? 0 : anchor.width,
        );
        final Widget content = FadeTransition(
          opacity: _opacity!,
          child: capturedThemes.wrap(
            FushiHeldFingerSurface(
              child: _FushiMenuBody<T>(
                route: this,
                constraints: menuConstraints,
              ),
            ),
          ),
        );
        return _FushiMenuLayout(
          anchor: anchor,
          progress: _progress!,
          textDirection: Directionality.of(context),
          safeArea: safeArea,
          children: <Widget>[content],
        );
      },
    );
  }
}

/// Apple 菜单路由的页面：把库的菜单（[FushiGlassMenu]）放到触发器所在的矩形上，
/// 第一帧排好后打开。
class _FushiGlassMenuPage<T> extends StatefulWidget {
  const _FushiGlassMenuPage({
    required this.route,
    required this.anchor,
    required this.minWidth,
  });

  final _FushiMenuRoute<T> route;

  /// 锚点矩形（菜单路由 Overlay 坐标）。
  final Rect anchor;
  final double minWidth;

  @override
  State<_FushiGlassMenuPage<T>> createState() => _FushiGlassMenuPageState<T>();
}

class _FushiGlassMenuPageState<T> extends State<_FushiGlassMenuPage<T>> {
  /// 锚点就是那枚按钮时的宿主与它的矩形。
  FushiMenuTriggerRef? _host;
  late final Rect _origin = _resolveOrigin();

  Rect _resolveOrigin() {
    final Rect anchor = widget.anchor;
    final RenderFushiMenuTriggerHost? host = widget.route.triggerHost?.host;
    final RenderBox? overlay = _menuOverlayBox(context);
    if (host != null && host.attached && host.hasSize && overlay != null) {
      final Rect rect = MatrixUtils.transformRect(
        host.getTransformTo(overlay),
        Offset.zero & host.size,
      );
      // 调用方锚在按钮的一条边上（rect 参数）时不算从按钮长出。
      if (fushiRectOverlap(rect, anchor) >= 0.6) {
        _host = widget.route.triggerHost;
        return rect;
      }
    }
    // 右键点：库要一个有尺寸的起点。
    return anchor.topLeft &
        Size(math.max(1, anchor.width), math.max(1, anchor.height));
  }

  void _select(PopupMenuItem<T> item) {
    final _FushiMenuRoute<T> route = widget.route;
    if (route.glassClosing.value || !route.isCurrent) return;
    Navigator.pop<T>(context, item.value);
    // 回调可能同步打开新路由，必须先关闭当前菜单。
    item.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final _FushiMenuRoute<T> route = widget.route;
    return Stack(
      children: <Widget>[
        Positioned.fromRect(
          rect: _origin,
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.bodyLarge ?? const TextStyle(),
            child: FushiGlassMenu(
              route: route,
              focusFirst: route.requestFocus && route.focusItemOnOpen,
              host: () => _host,
              constraints: route.constraints,
              minWidth: widget.minWidth,
              semanticLabel: route.semanticLabel,
              items: (BuildContext context) => fushiGlassPopupItems<T>(
                context,
                route.items,
                initialValue: route.initialValue,
                onSelected: _select,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 菜单的定位 + 展开动效布局。子节点：Apple 为 [玻璃面板, 内容]，MD3 为
/// [内容]。内容按最终尺寸布局一次（文字不随动画重排），MD3 的裁剪按进度插值；
/// Apple 走到这里只在减弱动态效果时，面板直接就位。
class _FushiMenuLayout extends MultiChildRenderObjectWidget {
  const _FushiMenuLayout({
    required this.anchor,
    required this.progress,
    required this.textDirection,
    required this.safeArea,
    required super.children,
  });

  final Rect anchor;
  final Animation<double> progress;
  final TextDirection textDirection;
  final EdgeInsets safeArea;

  @override
  _RenderFushiMenuLayout createRenderObject(BuildContext context) {
    return _RenderFushiMenuLayout(
      anchor: anchor,
      progress: progress,
      textDirection: textDirection,
      safeArea: safeArea,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFushiMenuLayout renderObject,
  ) {
    renderObject
      ..anchor = anchor
      ..progress = progress
      ..textDirection = textDirection
      ..safeArea = safeArea;
  }
}

class _FushiMenuLayoutParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFushiMenuLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FushiMenuLayoutParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FushiMenuLayoutParentData> {
  _RenderFushiMenuLayout({
    required Rect anchor,
    required Animation<double> progress,
    required TextDirection textDirection,
    required EdgeInsets safeArea,
  }) : _anchor = anchor,
       _progress = progress,
       _textDirection = textDirection,
       _safeArea = safeArea;

  Rect get anchor => _anchor;
  Rect _anchor;
  set anchor(Rect value) {
    if (value == _anchor) return;
    _anchor = value;
    markNeedsLayout();
  }

  Animation<double> get progress => _progress;
  Animation<double> _progress;
  set progress(Animation<double> value) {
    if (identical(value, _progress)) return;
    if (attached) _progress.removeListener(markNeedsLayout);
    _progress = value;
    if (attached) _progress.addListener(markNeedsLayout);
    markNeedsLayout();
  }

  TextDirection get textDirection => _textDirection;
  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  EdgeInsets get safeArea => _safeArea;
  EdgeInsets _safeArea;
  set safeArea(EdgeInsets value) {
    if (value == _safeArea) return;
    _safeArea = value;
    markNeedsLayout();
  }

  /// 菜单最终矩形（本盒坐标）。
  Rect _menuRect = Rect.zero;

  /// 菜单是否翻到了触发器上方。
  bool _above = false;

  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FushiMenuLayoutParentData) {
      child.parentData = _FushiMenuLayoutParentData();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _progress.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void dispose() {
    _clipRectLayer.layer = null;
    super.dispose();
  }

  RenderBox? get _surface => childCount > 1 ? firstChild : null;
  RenderBox get _content => lastChild!;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    final RenderBox content = _content;
    final Rect safe = Rect.fromLTRB(
      _safeArea.left + _kMenuScreenMargin,
      _safeArea.top + _kMenuScreenMargin,
      math.max(
        _safeArea.left + _kMenuScreenMargin,
        size.width - _safeArea.right - _kMenuScreenMargin,
      ),
      math.max(
        _safeArea.top + _kMenuScreenMargin,
        size.height - _safeArea.bottom - _kMenuScreenMargin,
      ),
    );
    final bool point =
        _anchor.width <= _kMenuPointAnchorExtent &&
        _anchor.height <= _kMenuPointAnchorExtent;
    final double gap = point ? 0 : _kMenuAnchorGap;
    final double spaceBelow = safe.bottom - (_anchor.bottom + gap);
    final double spaceAbove = _anchor.top - gap - safe.top;

    content.layout(
      BoxConstraints(maxWidth: safe.width, maxHeight: safe.height),
      parentUsesSize: true,
    );
    Size menu = content.size;
    final bool fitsBelow = menu.height <= spaceBelow;
    final bool fitsAbove = menu.height <= spaceAbove;
    _above = !fitsBelow && (fitsAbove || spaceAbove > spaceBelow);
    final double room = _above ? spaceAbove : spaceBelow;
    if (menu.height > room &&
        room >= math.min(menu.height, _kMenuMinScrollHeight)) {
      // 两侧都放不下全部：限在较宽裕的一侧，菜单内滚动。
      content.layout(
        BoxConstraints(maxWidth: safe.width, maxHeight: math.max(0, room)),
        parentUsesSize: true,
      );
      menu = content.size;
    }
    // Apple（有玻璃面板 [_surface]）：锚点在屏幕后半边时面板末端对齐锚点末端、
    // 向内展开（iOS / macOS 菜单从屏幕边上的按钮往里长，不贴着锚点起始边伸出
    // 去再被屏幕边推回）。MD3 维持起始边对齐。
    final bool apple = _surface != null;
    final bool rtl = _textDirection == TextDirection.rtl;
    final bool inTrailingHalf = rtl
        ? _anchor.center.dx < safe.center.dx
        : _anchor.center.dx > safe.center.dx;
    final bool alignEnd = rtl != (apple && inTrailingHalf);
    double x = alignEnd ? _anchor.right - menu.width : _anchor.left;
    double y = _above ? _anchor.top - gap - menu.height : _anchor.bottom + gap;
    x = x.clamp(safe.left, math.max(safe.left, safe.right - menu.width));
    y = y.clamp(safe.top, math.max(safe.top, safe.bottom - menu.height));
    _menuRect = Offset(x, y) & menu;
    (content.parentData! as _FushiMenuLayoutParentData).offset =
        _menuRect.topLeft;

    final RenderBox? surface = _surface;
    if (surface != null) {
      surface.layout(BoxConstraints.tight(_menuRect.size));
      (surface.parentData! as _FushiMenuLayoutParentData).offset =
          _menuRect.topLeft;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? surface = _surface;
    if (surface != null) {
      context.paintChild(
        surface,
        offset + (surface.parentData! as _FushiMenuLayoutParentData).offset,
      );
    }
    final RenderBox content = _content;
    final Offset contentOffset =
        (content.parentData! as _FushiMenuLayoutParentData).offset;
    void paintContent(PaintingContext context, Offset offset) {
      context.paintChild(content, offset + contentOffset);
    }

    final double f = surface != null ? 1 : _progress.value.clamp(0.0, 1.0);
    if (f >= 1) {
      _clipRectLayer.layer = null;
      paintContent(context, offset);
      return;
    }
    // 从锚定边向外展开；横向与远端多留一圈给 Material 阴影。
    const double shadow = 24;
    final double shown = _menuRect.height * f;
    final Rect clip = _above
        ? Rect.fromLTRB(
            _menuRect.left - shadow,
            _menuRect.bottom - shown,
            _menuRect.right + shadow,
            _menuRect.bottom + shadow,
          )
        : Rect.fromLTRB(
            _menuRect.left - shadow,
            _menuRect.top - shadow,
            _menuRect.right + shadow,
            _menuRect.top + shown,
          );
    _clipRectLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      clip,
      paintContent,
      oldLayer: _clipRectLayer.layer,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}

class _FushiMenuBody<T> extends StatefulWidget {
  const _FushiMenuBody({required this.route, required this.constraints});

  final _FushiMenuRoute<T> route;

  /// 已并入「至少与触发器同宽」的宽度约束。
  final BoxConstraints constraints;

  @override
  State<_FushiMenuBody<T>> createState() => _FushiMenuBodyState<T>();
}

class _FushiMenuBodyState<T> extends State<_FushiMenuBody<T>>
    with StateResourceScope<_FushiMenuBody<T>> {
  /// 每个菜单项外包一个不可聚焦的 Focus 节点，只用来在打开后找到「该项里
  /// 第一个可聚焦后代」（PopupMenuItem 的 InkWell / Apple 菜单行），把初始
  /// 焦点落过去。
  late final List<FocusNode> _entryNodes = <FocusNode>[
    for (int i = 0; i < widget.route.items.length; i++)
      FocusNode(
        debugLabel: 'FushiMenuEntry#$i',
        canRequestFocus: false,
        skipTraversal: true,
      ),
  ];

  @override
  void initState() {
    super.initState();
    schedulePostFrame((_) => _focusInitial());
  }

  int get _initialIndex {
    final T? initialValue = widget.route.initialValue;
    if (initialValue == null) return -1;
    return widget.route.items.indexWhere(
      (PopupMenuEntry<T> e) => e.represents(initialValue),
    );
  }

  void _focusInitial() {
    if (!mounted ||
        !widget.route.requestFocus ||
        !widget.route.focusItemOnOpen) {
      return;
    }
    final int initial = _initialIndex;
    final List<int> order = <int>[
      if (initial >= 0) initial,
      for (int i = 0; i < _entryNodes.length; i++)
        if (i != initial) i,
    ];
    for (final int i in order) {
      final Iterable<FocusNode> targets = _entryNodes[i].traversalDescendants;
      if (targets.isNotEmpty) {
        targets.first.requestFocus();
        return;
      }
    }
  }

  @override
  void dispose() {
    for (final FocusNode node in _entryNodes) {
      node.dispose();
    }
    super.dispose();
  }

  /// MD3（M3 Expressive）菜单项：调用方的 [PopupMenuEntry] 原样放；
  /// initialValue 对应项铺 secondaryContainer 圆角块（左右内缩 4、圆角 12——
  /// M3E 菜单的当前项不再横贯整个容器）；[PopupMenuDivider] 画成左右内缩 12
  /// 的分组线（M3E 的分隔线同样不贯穿容器）。
  Widget _md3Entry(
    BuildContext context,
    PopupMenuEntry<T> entry, {
    required bool highlighted,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    if (entry is PopupMenuDivider) {
      return SizedBox(
        height: entry.height,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Divider(
              height: 1,
              thickness: entry.thickness ?? 1,
              color: entry.color ?? cs.outlineVariant,
            ),
          ),
        ),
      );
    }
    // 结构化菜单项自己画选中底，这里再铺一层就叠成两块。
    if (!highlighted ||
        (entry is FushiMenuItemData && (entry as FushiMenuItemData).selected)) {
      return entry;
    }
    // 当前项的底色必须由 [Material] 承载，不能用 ColoredBox / DecoratedBox：菜单项
    // 里的 InkWell / ListTile 把水波和底色画在**最近的 Material** 上，即菜单容器
    // 那层；中间夹一个不透明的装饰盒就把它们整个盖住（按下无水波，ListTile 的
    // debug 断言「background color or ink splashes may be invisible」）。
    if (isEinkTheme(context)) {
      return Material(color: Theme.of(context).highlightColor, child: entry);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Material(
        color: cs.secondaryContainer,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        clipBehavior: Clip.antiAlias,
        child: entry,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final _FushiMenuRoute<T> route = widget.route;
    final int initial = _initialIndex;
    final List<Widget> children = <Widget>[
      for (int i = 0; i < route.items.length; i++)
        Focus(
          focusNode: _entryNodes[i],
          child: _md3Entry(context, route.items[i], highlighted: i == initial),
        ),
    ];
    final PopupMenuThemeData popupTheme = PopupMenuTheme.of(context);
    final EdgeInsetsGeometry padding =
        route.menuPadding ??
        popupTheme.menuPadding ??
        const EdgeInsets.symmetric(vertical: 8);
    Widget menu = ConstrainedBox(
      constraints: widget.constraints,
      child: IntrinsicWidth(
        stepWidth: 56,
        child: Semantics(
          role: SemanticsRole.menu,
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: route.semanticLabel,
          child: SingleChildScrollView(
            padding: padding,
            child: ListBody(children: children),
          ),
        ),
      ),
    );
    final ColorScheme cs = Theme.of(context).colorScheme;
    menu = Material(
      shape:
          route.shape ??
          popupTheme.shape ??
          const RoundedRectangleBorder(borderRadius: FushiBorderRadius.menu),
      color: route.color ?? popupTheme.color ?? cs.surfaceContainer,
      // 菜单项的 InkWell 在这层 Material 上画悬停、焦点与水波。滚动视口只裁
      // 子树，裁不到这里的墨迹。PopupMenuButton 默认传 Clip.none，也须按实际
      // shape 收边，否则首末行会在圆角外留下方角（拍板台 3oMJSJNnRr）。
      clipBehavior: route.clipBehavior == Clip.none
          ? Clip.antiAlias
          : route.clipBehavior,
      type: MaterialType.card,
      elevation: route.elevation ?? popupTheme.elevation ?? 3,
      shadowColor: route.shadowColor ?? popupTheme.shadowColor ?? cs.shadow,
      surfaceTintColor:
          route.surfaceTintColor ??
          popupTheme.surfaceTintColor ??
          Colors.transparent,
      child: menu,
    );
    // 手柄 B 关掉本菜单（焦点随之回触发器），不冒泡成全局「返回」——
    // 全局返回 pop 的是根 Navigator，菜单在嵌套 Navigator 上时会退掉整页。
    return Actions(
      actions: <Type, Action<Intent>>{
        GamepadButtonIntent: CallbackAction<GamepadButtonIntent>(
          onInvoke: (GamepadButtonIntent intent) {
            if (intent.button != GamepadButton.b) return null;
            Navigator.of(context).maybePop();
            return true;
          },
        ),
      },
      child: FocusTraversalGroup(child: menu),
    );
  }
}

/// [PopupMenuButton] 的设计系统分派版。**继承** [PopupMenuButton]，State 也是
/// [PopupMenuButtonState] 子类——仓库里 `GlobalKey<PopupMenuButtonState<T>>`
/// + `showButtonMenu()` 的写法（`FushiOverflowMenu`）改名后照常工作。
/// 两套设计系统的菜单都走 [showFushiMenu]（统一定位：按钮下方 6px、不盖住
/// 按钮；`position` 的 over / under 不再区分）。MD3 下按钮外观走父类 build；
/// 玻璃下按钮是玻璃按钮（`color` / `shape` / `elevation` 这类 MD3 表面参数在
/// 玻璃菜单里不生效）。
class FushiPopupMenuButton<T> extends PopupMenuButton<T> {
  const FushiPopupMenuButton({
    super.key,
    required super.itemBuilder,
    super.initialValue,
    super.onOpened,
    super.onSelected,
    super.onCanceled,
    super.tooltip,
    super.elevation,
    super.shadowColor,
    super.surfaceTintColor,
    super.padding,
    super.menuPadding,
    super.child,
    super.borderRadius,
    super.splashRadius,
    super.icon,
    super.iconSize,
    super.offset,
    super.enabled,
    super.shape,
    super.color,
    super.iconColor,
    super.enableFeedback,
    super.constraints,
    super.position,
    super.clipBehavior,
    super.useRootNavigator,
    super.popUpAnimationStyle,
    super.routeSettings,
    super.style,
    super.requestFocus,
  });

  /// 标准「文字 + 下拉」触发器（如「传输 ▾」）：触发器是 [FushiMenuLabelTrigger]
  /// ——MD3 主色加粗字 + `expand_more`；Apple 强调色字 +
  /// `chevron.up.chevron.down`（iOS pull-down 按钮）。调用方不再手拼
  /// Text + arrow_drop_down。
  FushiPopupMenuButton.labeled({
    super.key,
    required String label,
    required super.itemBuilder,
    super.initialValue,
    super.onOpened,
    super.onSelected,
    super.onCanceled,
    super.tooltip,
    super.elevation,
    super.shadowColor,
    super.surfaceTintColor,
    super.padding,
    super.menuPadding,
    super.borderRadius,
    super.splashRadius,
    super.offset,
    super.enabled,
    super.shape,
    super.color,
    super.enableFeedback,
    super.constraints,
    super.position,
    super.clipBehavior,
    super.useRootNavigator,
    super.popUpAnimationStyle,
    super.routeSettings,
    super.style,
    super.requestFocus,
  }) : super(child: FushiMenuLabelTrigger(label: label));

  @override
  PopupMenuButtonState<T> createState() => _FushiPopupMenuButtonState<T>();
}

/// 「文字 + 下拉箭头」菜单触发器的外观（不含点击行为；放进
/// [FushiPopupMenuButton] / `FushiOverflowMenu` 的 `child`）。
/// - MD3：主色 w600 字 + 20 号 `expand_more`，左右 12 / 上下 8；
/// - Apple：中性灰胶囊 pop-up 按钮（[FushiApplePopUpButtonFace]，`label` 色字 +
///   `chevron.up.chevron.down`，不着强调色）；调用方显式给 [color] 时仍画无底
///   「字 + 双箭头」形态。
class FushiMenuLabelTrigger extends StatelessWidget
    implements FushiShapedMenuTrigger {
  const FushiMenuLabelTrigger({required this.label, this.color, super.key});

  /// MD3 文字按钮形态：全圆角。
  @override
  ShapeBorder menuTriggerShape(BuildContext context) => const StadiumBorder();

  final String label;

  /// 覆盖字与箭头颜色（默认正文色：下拉显示的是当前值，不是动作，不着强调色）。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final bool glass = isGlassDesign(context);
    if (glass && color == null) {
      // Apple：与其余下拉同一枚中性灰胶囊 pop-up 按钮（不着强调色）。
      return FushiApplePopUpButtonFace(label: label);
    }
    final Color foreground =
        color ??
        (glass
            ? appleColorsOf(context).label
            : Theme.of(context).colorScheme.onSurface);
    return Padding(
      padding: glass
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 6)
          : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: foreground,
                fontSize: glass ? 15 : null,
                fontWeight: glass ? FontWeight.w500 : FontWeight.w600,
              ),
            ),
          ),
          SizedBox(width: glass ? 4 : 2),
          FushiIcon(
            glass
                ? CupertinoIcons.chevron_up_chevron_down
                : FushiIcons.expandMore,
            size: glass ? 13 : 20,
            color: foreground,
          ),
        ],
      ),
    );
  }
}

class _FushiPopupMenuButtonState<T> extends PopupMenuButtonState<T> {
  bool _glassExpanded = false;
  RelativeRect? _lastPosition;

  /// MD3 自定义触发器的可视形状：调用方显式给的 [PopupMenuButton.borderRadius]
  /// 优先，其次是触发器自己声明的形状（[FushiShapedMenuTrigger]）。都没有时
  /// 返回 null，走框架默认外观。
  ShapeBorder? _materialTriggerShape(BuildContext context) {
    final Widget? child = widget.child;
    if (child == null) return null;
    final BorderRadius? radius = widget.borderRadius;
    if (radius != null) return RoundedRectangleBorder(borderRadius: radius);
    if (child is FushiShapedMenuTrigger) {
      return (child as FushiShapedMenuTrigger).menuTriggerShape(context);
    }
    return null;
  }

  /// MD3 自定义触发器：悬停 / 按压 / 焦点状态层与可视胶囊**同一个形状**、并
  /// 画在触发器**之上**（2026-10-05 用户反馈：书架「阅读状态」筛选 chip 的灰色
  /// 反馈范围与高亮胶囊对不上）。框架 [PopupMenuButton] 把 InkWell 直接包在
  /// child 外：状态层是 child 的外接矩形（未给 borderRadius 时）且画在最近的
  /// Material 上、位于 child 之下——实底胶囊盖住了中间，只在胶囊外的四角露出
  /// 一圈灰。这里把状态层放进一块按同一形状裁剪的透明 Material，叠在 child 上。
  Widget _buildShapedMaterialTrigger(BuildContext context, ShapeBorder shape) {
    final bool enableFeedback =
        widget.enableFeedback ??
        PopupMenuTheme.of(context).enableFeedback ??
        true;
    final NavigationMode mode =
        MediaQuery.maybeNavigationModeOf(context) ?? NavigationMode.traditional;
    final bool canRequestFocus = switch (mode) {
      NavigationMode.traditional => widget.enabled,
      NavigationMode.directional => true,
    };
    final Widget trigger = Stack(
      children: <Widget>[
        widget.child!,
        Positioned.fill(
          child: Material(
            type: MaterialType.transparency,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey<String>('fushi-popup-trigger-ink'),
              customBorder: shape,
              onTap: widget.enabled ? showButtonMenu : null,
              canRequestFocus: canRequestFocus,
              radius: widget.splashRadius,
              enableFeedback: enableFeedback,
            ),
          ),
        ),
      ],
    );
    return Semantics(
      expanded: _glassExpanded,
      child: Tooltip(
        message:
            widget.tooltip ?? MaterialLocalizations.of(context).showMenuTooltip,
        child: trigger,
      ),
    );
  }

  /// 菜单锚 = 按钮矩形（加 [PopupMenuButton.offset]）。图标按钮的点击区比
  /// 可见按钮大一圈 padding，上下各收掉一半，间距按看得见的按钮量。
  RelativeRect _anchorPosition(
    BuildContext menuContext,
    BoxConstraints constraints,
  ) {
    final RenderObject? button = mounted ? context.findRenderObject() : null;
    // 换算到菜单路由实际所在的 Overlay（见「菜单锚点」节）。
    final RenderBox? overlay = _menuOverlayBox(menuContext);
    if (button is! RenderBox ||
        overlay == null ||
        !button.attached ||
        !button.hasSize) {
      return _lastPosition ??
          RelativeRect.fromSize(Rect.zero, constraints.biggest);
    }
    Rect rect = MatrixUtils.transformRect(
      button.getTransformTo(overlay),
      Offset.zero & button.size,
    ).shift(widget.offset);
    if (widget.child == null) {
      final double inset = widget.padding.vertical / 4;
      if (rect.height > 2 * inset) {
        rect = Rect.fromLTRB(
          rect.left,
          rect.top + inset,
          rect.right,
          rect.bottom - inset,
        );
      }
    }
    return _lastPosition = RelativeRect.fromRect(
      rect,
      Offset.zero & overlay.size,
    );
  }

  @override
  void showButtonMenu() {
    final List<PopupMenuEntry<T>> items = widget.itemBuilder(context);
    if (items.isEmpty) return;
    widget.onOpened?.call();
    setState(() => _glassExpanded = true);
    showFushiMenu<T?>(
      context: context,
      items: items,
      initialValue: widget.initialValue,
      positionBuilder: _anchorPosition,
      elevation: widget.elevation,
      shadowColor: widget.shadowColor,
      surfaceTintColor: widget.surfaceTintColor,
      shape: widget.shape,
      color: widget.color,
      menuPadding: widget.menuPadding,
      constraints: widget.constraints,
      clipBehavior: widget.clipBehavior,
      useRootNavigator: widget.useRootNavigator,
      popUpAnimationStyle: widget.popUpAnimationStyle,
      routeSettings: widget.routeSettings,
      requestFocus: widget.requestFocus,
    ).then<void>((T? newValue) {
      if (!mounted) return;
      setState(() => _glassExpanded = false);
      if (newValue == null) {
        widget.onCanceled?.call();
        return;
      }
      widget.onSelected?.call(newValue);
    });
  }

  @override
  Widget build(BuildContext context) => FushiMenuPressHold(
    onOpen: widget.enabled ? showButtonMenu : null,
    child: _buildTrigger(context),
  );

  Widget _buildTrigger(BuildContext context) {
    if (!isGlassDesign(context)) {
      final ShapeBorder? shape = _materialTriggerShape(context);
      // 外壳让菜单能带走 / 顶回这枚按钮（流体形变）。
      return FushiMenuTriggerHost(
        child: shape == null
            ? super.build(context)
            : _buildShapedMaterialTrigger(context, shape),
      );
    }
    final String tooltip =
        widget.tooltip ?? MaterialLocalizations.of(context).showMenuTooltip;
    if (widget.child != null) {
      // 自定义触发器是 iOS plain 按钮（无底，按下变淡），不是玻璃块。
      Widget button = Semantics(
        expanded: _glassExpanded,
        child: FushiPlainButton(
          onPressed: widget.enabled ? showButtonMenu : null,
          borderRadius: BorderRadius.circular(12),
          semanticLabel: tooltip,
          child: widget.child!,
        ),
      );
      if (tooltip.isNotEmpty) {
        button = FushiTooltip(message: tooltip, child: button);
      }
      return button;
    }
    final PopupMenuThemeData popupMenuTheme = PopupMenuTheme.of(context);
    final IconThemeData iconTheme = IconTheme.of(context);
    return FushiIconButtonControl(
      icon: Semantics(
        expanded: _glassExpanded,
        // iOS 26 的「更多」是 SF ellipsis。
        child: widget.icon ?? const FushiIcon(CupertinoIcons.ellipsis),
      ),
      padding: widget.padding,
      splashRadius: widget.splashRadius,
      iconSize: widget.iconSize ?? popupMenuTheme.iconSize ?? iconTheme.size,
      color: widget.iconColor ?? popupMenuTheme.iconColor ?? iconTheme.color,
      tooltip: tooltip,
      onPressed: widget.enabled ? showButtonMenu : null,
      enableFeedback: widget.enableFeedback,
      style: widget.style,
    );
  }
}

// ===========================================================================
// MenuAnchor
// ===========================================================================

/// [MenuAnchor] 的设计系统分派版。
class FushiMenuAnchor extends StatelessWidget {
  const FushiMenuAnchor({
    super.key,
    this.controller,
    this.childFocusNode,
    this.style,
    this.alignmentOffset = Offset.zero,
    this.reservedPadding,
    this.layerLink,
    this.clipBehavior = Clip.hardEdge,
    @Deprecated(
      'Use consumeOutsideTap instead. '
      'This feature was deprecated after v3.16.0-8.0.pre.',
    )
    this.anchorTapClosesMenu = false,
    this.consumeOutsideTap = false,
    this.onOpen,
    this.onClose,
    this.crossAxisUnconstrained = true,
    this.useRootOverlay = false,
    this.animated = false,
    this.onAnimationStatusChanged,
    required this.menuChildren,
    this.builder,
    this.child,
    this.appleTrigger,
    this.pressToOpen = true,
  });

  /// [builder] 画的是打开菜单的按钮，触摸按住即开（[FushiMenuPressHold]）。按钮此刻
  /// 不能打开菜单（禁用、点按另有去处）时传 false。[child] 是菜单的定位物、不是按钮，
  /// 不受影响。
  final bool pressToOpen;

  /// Apple：真按钮不在 [builder] / [child] 里时（页头排序菜单）指出它，菜单从它
  /// 身上长出来。
  final BuildContext? Function()? appleTrigger;

  final MenuController? controller;
  final FocusNode? childFocusNode;
  final MenuStyle? style;
  final Offset? alignmentOffset;
  final EdgeInsetsGeometry? reservedPadding;
  final LayerLink? layerLink;
  final Clip clipBehavior;
  @Deprecated(
    'Use consumeOutsideTap instead. '
    'This feature was deprecated after v3.16.0-8.0.pre.',
  )
  final bool anchorTapClosesMenu;
  final bool consumeOutsideTap;
  final VoidCallback? onOpen;
  final VoidCallback? onClose;
  final bool crossAxisUnconstrained;
  final bool useRootOverlay;
  final bool animated;
  final ValueChanged<AnimationStatus>? onAnimationStatusChanged;
  final List<Widget> menuChildren;
  final MenuAnchorChildBuilder? builder;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    if (usesFluidMenu(context)) {
      return MenuOverlayScrollBoundary(
        child: FushiGlassMenuAnchor(
          controller: controller,
          childFocusNode: childFocusNode,
          style: style,
          useRootOverlay: useRootOverlay,
          onOpen: onOpen,
          onClose: onClose,
          trigger: appleTrigger,
          menuChildren: menuChildren,
          builder: (BuildContext context, MenuController menu, Widget? child) =>
              MenuOverlayScrollBoundary.anchor(
                child: builder != null
                    ? _pressable(menu, builder!(context, menu, child))
                    : child ?? const SizedBox.shrink(),
              ),
          child: child,
        ),
      );
    }
    final MenuAnchorChildBuilder? anchorBuilder = builder;
    // BUG-3359：菜单面板的滚动通知截在锚点这一层，不冒泡进页面（见
    // [MenuOverlayScrollBoundary]）；锚点自身（child / builder 的产物）照常冒泡。
    final Widget menu = MenuAnchor(
      controller: controller,
      childFocusNode: childFocusNode,
      style: style,
      // 与 showFushiMenu 同一条定位：菜单在锚下方 6px（翻到上方时 MenuAnchor
      // 自己把这 6px 镜像到上方）；调用方显式给了非零偏移就照用。
      alignmentOffset: alignmentOffset == null || alignmentOffset == Offset.zero
          ? const Offset(0, _kMenuAnchorGap)
          : alignmentOffset,
      reservedPadding: reservedPadding,
      layerLink: layerLink,
      clipBehavior: clipBehavior,
      // ignore: deprecated_member_use
      anchorTapClosesMenu: anchorTapClosesMenu,
      consumeOutsideTap: consumeOutsideTap,
      onOpen: onOpen,
      onClose: onClose,
      crossAxisUnconstrained: crossAxisUnconstrained,
      useRootOverlay: useRootOverlay,
      animated: animated,
      onAnimationStatusChanged: onAnimationStatusChanged,
      // 整张菜单是一块滑选范围；排法与 [MenuAnchor] 自己的那一列相同。
      menuChildren: <Widget>[
        FushiHeldFingerSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: menuChildren,
          ),
        ),
      ],
      builder: anchorBuilder == null
          ? null
          : (BuildContext context, MenuController controller, Widget? child) =>
                MenuOverlayScrollBoundary.anchor(
                  child: _pressable(
                    controller,
                    anchorBuilder(context, controller, child),
                  ),
                ),
      child: anchorBuilder == null && child != null
          ? MenuOverlayScrollBoundary.anchor(child: child!)
          : child,
    );
    return MenuOverlayScrollBoundary(child: menu);
  }

  Widget _pressable(MenuController menu, Widget trigger) => FushiMenuPressHold(
    onOpen: pressToOpen
        ? () {
            if (!menu.isOpen) menu.open();
          }
        : null,
    child: trigger,
  );
}

// ===========================================================================
// 下拉
// ===========================================================================

/// MD3 下拉箭头一律换成 iOS pull-down 的 `chevron.up.chevron.down`；调用方
/// 给的其它图标（或显式隐藏用的空盒子）原样保留。
Widget _pullDownChevron(Widget? icon, double size) {
  final IconData? data = icon is Icon ? icon.icon : null;
  final bool materialArrow =
      data == Icons.arrow_drop_down ||
      data == Icons.expand_more ||
      data == Icons.keyboard_arrow_down ||
      data == Icons.arrow_drop_down_rounded;
  if (icon != null && !materialArrow) return icon;
  return FushiIcon(CupertinoIcons.chevron_up_chevron_down, size: size);
}

/// 玻璃下拉的「字段」按钮：公共 pop-up 按钮外观 [FushiApplePopUpButtonFace]
/// （iOS 27 tertiaryFill 灰填充胶囊 / macOS 27 secondaryFill 圆角 6 的 pop-up
/// button，当前值 + 行尾 `chevron.up.chevron.down`），实色内容层控件、不是
/// 玻璃。[expanded]（表单里撑满的下拉，含 DropdownButtonFormField）撑满父级，
/// iOS 非 dense 时高 44 与并排输入框对齐；否则内容自适应宽。底由
/// [FushiPlainButton] 画（悬停 / 按下叠前景色、键盘焦点环），Enter / 手柄 A /
/// 点击都打开统一的 Apple 菜单面板。调用方的 MD3 内边距 / 图标尺寸不沿用。
Widget _glassDropdownField(
  BuildContext context, {
  required Widget value,
  required VoidCallback? onTap,
  required FocusNode? focusNode,
  required bool autofocus,
  required bool expanded,
  required bool dense,
  required String semanticLabel,
  Widget? leading,
  Widget? icon,
  Color? iconColor,
  TextStyle? style,
  AlignmentGeometry alignment = AlignmentDirectional.centerStart,
}) {
  final bool desktop = FushiApplePopUpButtonFace.desktopOf(context);
  final bool enabled = onTap != null;
  final double height = expanded && !desktop && !dense
      ? 44
      : FushiApplePopUpButtonFace.defaultHeightOf(context);
  final double chevronSize = desktop ? 10 * fushiAppleMacScale(context) : 12;
  Widget? chevron = icon == null ? null : _pullDownChevron(icon, chevronSize);
  if (chevron != null && iconColor != null) {
    chevron = IconTheme.merge(
      data: IconThemeData(color: iconColor),
      child: chevron,
    );
  }
  return FushiMenuPressHold(
    onOpen: onTap,
    child: FushiPlainButton(
      onPressed: onTap,
      focusNode: focusNode,
      autofocus: autofocus,
      borderRadius: FushiApplePopUpButtonFace.radiusOf(context, height),
      fill: FushiApplePopUpButtonFace.fillOf(context),
      semanticLabel: semanticLabel.isEmpty ? null : semanticLabel,
      child: FushiApplePopUpButtonFace(
        labelWidget: value,
        leading: leading,
        chevron: chevron,
        style: style,
        contentAlignment: alignment,
        expand: expanded,
        height: height,
        enabled: enabled,
        paintFill: false,
      ),
    ),
  );
}

double _anchorWidth(BuildContext anchor) {
  final RenderObject? box = anchor.findRenderObject();
  return box is RenderBox && box.hasSize ? box.size.width : 0;
}

/// [DropdownButton] 的设计系统分派版。
///
/// @design dual —— MD3 原样 [DropdownButton]；Apple 下按钮本体是公共 pop-up
/// 外观 [FushiApplePopUpButtonFace]（iOS 27 灰填充胶囊 / macOS 27 pop-up
/// button），点开走统一的 Apple 菜单面板（[DropdownMenuItem] 映射成同值的
/// [PopupMenuItem]）。
class FushiDropdownButton<T> extends StatefulWidget {
  const FushiDropdownButton({
    super.key,
    required this.items,
    this.selectedItemBuilder,
    this.value,
    this.hint,
    this.disabledHint,
    required this.onChanged,
    this.onTap,
    this.elevation = 8,
    this.style,
    this.underline,
    this.icon,
    this.iconDisabledColor,
    this.iconEnabledColor,
    this.iconSize = 24.0,
    this.isDense = false,
    this.isExpanded = false,
    this.itemHeight = kMinInteractiveDimension,
    this.menuWidth,
    this.focusColor,
    this.focusNode,
    this.autofocus = false,
    this.dropdownColor,
    this.menuMaxHeight,
    this.enableFeedback,
    this.alignment = AlignmentDirectional.centerStart,
    this.borderRadius,
    this.padding,
    this.barrierDismissible = true,
    this.mouseCursor,
    this.dropdownMenuItemMouseCursor,
  });

  final List<DropdownMenuItem<T>>? items;
  final DropdownButtonBuilder? selectedItemBuilder;
  final T? value;
  final Widget? hint;
  final Widget? disabledHint;
  final ValueChanged<T?>? onChanged;
  final VoidCallback? onTap;
  final int elevation;
  final TextStyle? style;
  final Widget? underline;
  final Widget? icon;
  final Color? iconDisabledColor;
  final Color? iconEnabledColor;
  final double iconSize;
  final bool isDense;
  final bool isExpanded;
  final double? itemHeight;
  final double? menuWidth;
  final Color? focusColor;
  final FocusNode? focusNode;
  final bool autofocus;
  final Color? dropdownColor;
  final double? menuMaxHeight;
  final bool? enableFeedback;
  final AlignmentGeometry alignment;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool barrierDismissible;
  final MouseCursor? mouseCursor;
  final MouseCursor? dropdownMenuItemMouseCursor;

  @override
  State<FushiDropdownButton<T>> createState() => _FushiDropdownButtonState<T>();
}

class _FushiDropdownButtonState<T> extends State<FushiDropdownButton<T>> {
  bool get _enabled =>
      widget.onChanged != null &&
      widget.items != null &&
      widget.items!.isNotEmpty;

  int get _selectedIndex {
    final List<DropdownMenuItem<T>>? items = widget.items;
    if (items == null || widget.value == null) return -1;
    return items.indexWhere(
      (DropdownMenuItem<T> item) => item.value == widget.value,
    );
  }

  Future<void> _open(BuildContext anchor) async {
    widget.onTap?.call();
    final List<DropdownMenuItem<T>> items = widget.items!;
    final double width = widget.menuWidth ?? _anchorWidth(anchor);
    final _FushiDropdownSelection<T>? picked =
        await showFushiMenu<_FushiDropdownSelection<T>>(
          context: context,
          positionBuilder: fushiMenuAnchorPosition(anchor),
          initialValue: _selectedIndex >= 0
              ? _FushiDropdownSelection<T>(items[_selectedIndex].value)
              : null,
          constraints: BoxConstraints(
            minWidth: width,
            maxWidth: math.max(width, 5 * 56),
            maxHeight: widget.menuMaxHeight ?? double.infinity,
          ),
          items: <PopupMenuEntry<_FushiDropdownSelection<T>>>[
            for (final DropdownMenuItem<T> item in items)
              PopupMenuItem<_FushiDropdownSelection<T>>(
                value: _FushiDropdownSelection<T>(item.value),
                enabled: item.enabled,
                onTap: item.onTap,
                height: widget.itemHeight ?? kMinInteractiveDimension,
                child: item.child,
              ),
          ],
        );
    if (!mounted || picked == null) return;
    widget.onChanged?.call(picked.value);
  }

  @override
  Widget build(BuildContext context) {
    if (!usesFluidMenu(context)) {
      return DropdownButton<T>(
        items: widget.items,
        selectedItemBuilder: widget.selectedItemBuilder,
        value: widget.value,
        hint: widget.hint,
        disabledHint: widget.disabledHint,
        onChanged: widget.onChanged,
        onTap: widget.onTap,
        elevation: widget.elevation,
        style: widget.style,
        underline: widget.underline,
        icon: widget.icon,
        iconDisabledColor: widget.iconDisabledColor,
        iconEnabledColor: widget.iconEnabledColor,
        iconSize: widget.iconSize,
        isDense: widget.isDense,
        isExpanded: widget.isExpanded,
        itemHeight: widget.itemHeight,
        menuWidth: widget.menuWidth,
        focusColor: widget.focusColor,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        dropdownColor:
            widget.dropdownColor ?? Theme.of(context).popupMenuTheme.color,
        menuMaxHeight: widget.menuMaxHeight,
        enableFeedback: widget.enableFeedback,
        alignment: widget.alignment,
        borderRadius:
            widget.borderRadius ?? const BorderRadius.all(Radius.circular(12)),
        padding: widget.padding,
        barrierDismissible: widget.barrierDismissible,
        mouseCursor: widget.mouseCursor,
        dropdownMenuItemMouseCursor: widget.dropdownMenuItemMouseCursor,
      );
    }
    final int index = _selectedIndex;
    Widget value;
    if (index >= 0) {
      value = widget.selectedItemBuilder != null
          ? widget.selectedItemBuilder!(context)[index]
          : widget.items![index].child;
    } else {
      value =
          (_enabled ? widget.hint : (widget.disabledHint ?? widget.hint)) ??
          const SizedBox.shrink();
    }
    return Builder(
      builder: (BuildContext anchor) => _glassDropdownField(
        anchor,
        value: value,
        onTap: _enabled ? () => _open(anchor) : null,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        expanded: widget.isExpanded,
        dense: widget.isDense,
        semanticLabel: '',
        icon: widget.icon,
        iconColor: _enabled
            ? widget.iconEnabledColor
            : widget.iconDisabledColor,
        style: widget.style,
        alignment: widget.alignment,
      ),
    );
  }
}

/// 菜单值的盒子：让 `null` 也能是一个可选值（路由返回 null 只表示取消）。
@immutable
class _FushiDropdownSelection<T> {
  const _FushiDropdownSelection(this.value);

  final T? value;

  @override
  bool operator ==(Object other) =>
      other is _FushiDropdownSelection<T> && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

/// [DropdownMenu] 的设计系统分派版。
///
/// @design dual —— Apple 下按钮本体是 [FushiApplePopUpButtonFace]（标签 +
/// 当前项），点开走统一的 Apple 菜单面板；不提供输入过滤 / 搜索（仓库调用点都是纯选择）。选中后同步写回
/// [controller]（若给了）并回调 [onSelected]。
class FushiDropdownMenu<T> extends StatefulWidget {
  const FushiDropdownMenu({
    super.key,
    this.enabled = true,
    this.width,
    this.menuHeight,
    this.leadingIcon,
    this.trailingIcon,
    this.showTrailingIcon = true,
    this.trailingIconFocusNode,
    this.label,
    this.hintText,
    this.helperText,
    this.errorText,
    this.selectedTrailingIcon,
    this.enableFilter = false,
    this.enableSearch = true,
    this.keyboardType,
    this.textStyle,
    this.textAlign = TextAlign.start,
    this.inputDecorationTheme,
    this.decorationBuilder,
    this.menuStyle,
    this.controller,
    this.initialSelection,
    this.onSelected,
    this.focusNode,
    this.requestFocusOnTap,
    this.selectOnly = false,
    this.expandedInsets,
    this.filterCallback,
    this.searchCallback,
    this.alignmentOffset,
    required this.dropdownMenuEntries,
    this.inputFormatters,
    this.closeBehavior = DropdownMenuCloseBehavior.all,
    this.maxLines = 1,
    this.textInputAction,
    this.cursorHeight,
    this.restorationId,
    this.menuController,
    this.scrollPadding = const EdgeInsets.all(20.0),
  });

  final bool enabled;
  final double? width;
  final double? menuHeight;
  final Widget? leadingIcon;
  final Widget? trailingIcon;
  final bool showTrailingIcon;
  final FocusNode? trailingIconFocusNode;
  final Widget? label;
  final String? hintText;
  final String? helperText;
  final String? errorText;
  final Widget? selectedTrailingIcon;
  final bool enableFilter;
  final bool enableSearch;
  final TextInputType? keyboardType;
  final TextStyle? textStyle;
  final TextAlign textAlign;
  final Object? inputDecorationTheme;
  final DropdownMenuDecorationBuilder? decorationBuilder;
  final MenuStyle? menuStyle;
  final TextEditingController? controller;
  final T? initialSelection;
  final ValueChanged<T?>? onSelected;
  final FocusNode? focusNode;
  final bool? requestFocusOnTap;
  final bool selectOnly;
  final EdgeInsetsGeometry? expandedInsets;
  final FilterCallback<T>? filterCallback;
  final SearchCallback<T>? searchCallback;
  final Offset? alignmentOffset;
  final List<DropdownMenuEntry<T>> dropdownMenuEntries;
  final List<TextInputFormatter>? inputFormatters;
  final DropdownMenuCloseBehavior closeBehavior;
  final int? maxLines;
  final TextInputAction? textInputAction;
  final double? cursorHeight;
  final String? restorationId;
  final MenuController? menuController;
  final EdgeInsets scrollPadding;

  @override
  State<FushiDropdownMenu<T>> createState() => _FushiDropdownMenuState<T>();
}

class _FushiDropdownMenuState<T> extends State<FushiDropdownMenu<T>> {
  late T? _selected = widget.initialSelection;

  @override
  void didUpdateWidget(FushiDropdownMenu<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSelection != widget.initialSelection) {
      _selected = widget.initialSelection;
    }
  }

  DropdownMenuEntry<T>? get _selectedEntry {
    for (final DropdownMenuEntry<T> e in widget.dropdownMenuEntries) {
      if (e.value == _selected) return e;
    }
    return null;
  }

  Future<void> _open(BuildContext anchor) async {
    final double width = _anchorWidth(anchor);
    final DropdownMenuEntry<T>? current = _selectedEntry;
    final _FushiDropdownSelection<T>? picked =
        await showFushiMenu<_FushiDropdownSelection<T>>(
          context: context,
          positionBuilder: fushiMenuAnchorPosition(anchor),
          initialValue: current == null
              ? null
              : _FushiDropdownSelection<T>(current.value),
          constraints: BoxConstraints(
            minWidth: width,
            maxWidth: math.max(width, 5 * 56),
            maxHeight: widget.menuHeight ?? double.infinity,
          ),
          items: <PopupMenuEntry<_FushiDropdownSelection<T>>>[
            for (final DropdownMenuEntry<T> e in widget.dropdownMenuEntries)
              PopupMenuItem<_FushiDropdownSelection<T>>(
                value: _FushiDropdownSelection<T>(e.value),
                enabled: e.enabled,
                child: Row(
                  children: <Widget>[
                    if (e.leadingIcon != null) ...<Widget>[
                      e.leadingIcon!,
                      const SizedBox(width: 12),
                    ],
                    Expanded(child: e.labelWidget ?? Text(e.label)),
                    if (e.trailingIcon != null) ...<Widget>[
                      const SizedBox(width: 12),
                      e.trailingIcon!,
                    ],
                  ],
                ),
              ),
          ],
        );
    if (!mounted || picked == null) return;
    setState(() => _selected = picked.value);
    final DropdownMenuEntry<T>? entry = _selectedEntry;
    if (widget.controller != null && entry != null) {
      widget.controller!.text = entry.label;
    }
    widget.onSelected?.call(picked.value);
  }

  /// MD3 下带标题的下拉字段：与 [FushiTextFieldControl] 同一条
  /// [fushiMd3FieldDecoration]（填充式边框，标题浮在填充块内）。
  ///
  /// 不经它时 DropdownMenu 落到全局输入框主题的「无描边 OutlineInputBorder」：
  /// 浮起的标题按描边式骑在边框线上，而填充框根本没有可见描边，标题一半露在
  /// 填充块上沿外（反馈 jIlpJV-xW4「文字显示不全」的同类）。尾部箭头留空，由
  /// DropdownMenu 照旧补默认的展开按钮；调用方的 [inputDecorationTheme] 里的
  /// dense / 内边距先并进来，紧凑行内下拉的尺寸不变。
  InputDecoration _md3LabelledDecoration(
    BuildContext context,
    MenuController controller,
  ) {
    final Object? rawTheme = widget.inputDecorationTheme;
    final InputDecorationThemeData? base = rawTheme is InputDecorationTheme
        ? rawTheme.data
        : rawTheme as InputDecorationThemeData?;
    final InputDecoration decoration = InputDecoration(
      label: widget.label,
      hintText: widget.hintText,
      helperText: widget.helperText,
      errorText: widget.errorText,
      prefixIcon: widget.leadingIcon,
      isDense: base?.isDense,
      contentPadding: base?.contentPadding,
    );
    return fushiMd3FieldDecoration(context, decoration) ?? decoration;
  }

  @override
  Widget build(BuildContext context) {
    if (!usesFluidMenu(context) ||
        // 边输边筛的下拉要一个能打字的输入框。
        (widget.enableFilter && !isGlassDesign(context))) {
      // BUG-3359：下拉面板是 OverlayPortal 浮层，滚动通知会冒泡进页面（顶栏跟着
      // 收起、下拉被重建后滚回选中项，列表拨不下去）。截在下拉这一层；锚点是本
      // 下拉自己的输入框，它的横向滚动对页面也没有意义，一并截下。
      // 带标题时装饰整份由 [_md3LabelledDecoration] 给（label / hint / helper /
      // error 都在里面）；DropdownMenu 断言 decorationBuilder 与这四个参数互斥。
      // 2026-11 M3E：表单式下拉（没有调用方给的 inputDecorationTheme，即不是
      // 工具条行内档）不带标题也走 M3 填充式装饰；行内档保持原样。
      final DropdownMenuDecorationBuilder? decorationBuilder =
          widget.decorationBuilder ??
          (widget.label == null && widget.inputDecorationTheme != null
              ? null
              : _md3LabelledDecoration);
      final bool ownDecoration =
          widget.decorationBuilder == null && decorationBuilder != null;
      // 活动指示线按焦点 / 悬停 / 错误以 FushiMotion 补间（FushiFieldIndicatorHost）。
      final Widget dropdown = FushiFieldIndicatorHost(
        enabled: widget.enabled,
        error: widget.errorText != null,
        builder: (BuildContext context) => DropdownMenu<T>(
          enabled: widget.enabled,
          width: widget.width,
          menuHeight: widget.menuHeight,
          leadingIcon: widget.leadingIcon,
          trailingIcon: widget.trailingIcon,
          showTrailingIcon: widget.showTrailingIcon,
          trailingIconFocusNode: widget.trailingIconFocusNode,
          label: ownDecoration ? null : widget.label,
          hintText: ownDecoration ? null : widget.hintText,
          helperText: ownDecoration ? null : widget.helperText,
          errorText: ownDecoration ? null : widget.errorText,
          selectedTrailingIcon: widget.selectedTrailingIcon,
          enableFilter: widget.enableFilter,
          enableSearch: widget.enableSearch,
          keyboardType: widget.keyboardType,
          textStyle: widget.textStyle,
          textAlign: widget.textAlign,
          inputDecorationTheme: widget.inputDecorationTheme,
          decorationBuilder: decorationBuilder,
          menuStyle: widget.menuStyle,
          controller: widget.controller,
          initialSelection: widget.initialSelection,
          onSelected: widget.onSelected,
          focusNode: widget.focusNode,
          requestFocusOnTap: widget.requestFocusOnTap,
          selectOnly: widget.selectOnly,
          expandedInsets: widget.expandedInsets,
          filterCallback: widget.filterCallback,
          searchCallback: widget.searchCallback,
          alignmentOffset: widget.alignmentOffset,
          dropdownMenuEntries: widget.dropdownMenuEntries,
          inputFormatters: widget.inputFormatters,
          closeBehavior: widget.closeBehavior,
          maxLines: widget.maxLines,
          textInputAction: widget.textInputAction,
          cursorHeight: widget.cursorHeight,
          restorationId: widget.restorationId,
          menuController: widget.menuController,
          scrollPadding: widget.scrollPadding,
        ),
      );
      return MenuOverlayScrollBoundary(child: dropdown);
    }
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final DropdownMenuEntry<T>? entry = _selectedEntry;
    final Widget current = entry != null
        ? (entry.labelWidget ?? Text(entry.label))
        : Text(
            widget.hintText ?? '',
            style: TextStyle(color: apple.secondaryLabel),
          );
    final Widget value = widget.label == null
        ? current
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              DefaultTextStyle.merge(
                style: (theme.textTheme.labelSmall ?? const TextStyle())
                    .copyWith(color: apple.secondaryLabel),
                child: widget.label!,
              ),
              current,
            ],
          );
    final bool expanded = widget.expandedInsets != null;
    Widget field = Builder(
      builder: (BuildContext anchor) => _glassDropdownField(
        anchor,
        value: value,
        onTap: widget.enabled && widget.dropdownMenuEntries.isNotEmpty
            ? () => _open(anchor)
            : null,
        focusNode: widget.focusNode,
        autofocus: false,
        expanded: expanded || widget.width != null,
        dense: false,
        semanticLabel: entry?.label ?? widget.hintText ?? '',
        leading: widget.leadingIcon,
        icon: widget.showTrailingIcon
            ? widget.trailingIcon
            : const SizedBox.shrink(),
        style: widget.textStyle,
      ),
    );
    if (widget.width != null && !expanded) {
      field = SizedBox(width: widget.width, child: field);
    }
    final String? note = widget.errorText ?? widget.helperText;
    if (note != null) {
      field = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          field,
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 0),
            child: Text(
              note,
              style: (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
                color: widget.errorText != null
                    ? apple.destructive
                    : apple.secondaryLabel,
              ),
            ),
          ),
        ],
      );
    }
    if (expanded) {
      field = Padding(padding: widget.expandedInsets!, child: field);
    }
    return field;
  }
}

// ===========================================================================
// SnackBar
// ===========================================================================

/// [SnackBar] 的设计系统分派版。**必须仍是 SnackBar**（调用点是
/// `ScaffoldMessenger.showSnackBar(...)`，类型签名只收 SnackBar），构造参数
/// 与父类逐个一致。构造时拿不到 context，所以分派推迟到 build：[content]
/// 与 [action] 的 getter 返回包装 widget，各自在 build 时判 [isGlassDesign]——
/// MD3 下原样渲染原内容 / 原 [SnackBarAction]（像素不变）；Apple 下是库的
/// `GlassToast`（[FushiAppleNotice]，底部居中），动作画在 toast 里，SnackBar
/// 自己的动作槽让空。排队 / 计时 / 滑动关闭仍由 ScaffoldMessenger 管。
///
/// SnackBar 自身的 Material 底色要在主题里清成透明（`snackBarTheme`
/// backgroundColor 透明 + elevation 0），否则 toast 外还有一层底。
class FushiSnackBar extends SnackBar {
  const FushiSnackBar({
    super.key,
    required super.content,
    super.backgroundColor,
    super.elevation,
    super.margin,
    super.padding,
    super.width,
    super.shape,
    super.hitTestBehavior,
    super.behavior,
    super.action,
    super.actionOverflowThreshold,
    super.showCloseIcon,
    super.closeIconColor,
    super.duration,
    super.persist,
    super.animation,
    super.onVisible,
    super.dismissDirection,
    super.clipBehavior,
  });

  /// 是否由本组件补一个显式关闭按钮。
  ///
  /// 带动作的 SnackBar 默认 [persist]（`persist ?? action != null`）：不会自己
  /// 消失，而 [showCloseIcon] 默认关——用户只剩「横滑」这一条想不到的路，提示就
  /// 一直钉在底部（反馈 9WaqDjw84y）。凡是常驻的提示条都必须有看得见的关闭入口；
  /// 调用方显式要了原生关闭图标（`showCloseIcon: true`）就不重复画。
  bool get _closable => persist && super.showCloseIcon != true;

  @override
  Widget get content => _FushiSnackBarContent(
    content: super.content,
    action: super.action,
    closable: _closable,
  );

  @override
  SnackBarAction? get action {
    final SnackBarAction? raw = super.action;
    return raw == null ? null : _FushiSnackBarAction(raw, closable: _closable);
  }
}

/// 常驻提示条的关闭按钮（MD3 画在动作槽里动作之后，Apple 是 toast 旁边一枚库的
/// 玻璃圆钮——`GlassToast` 自己没有关闭入口）。
class _FushiSnackBarCloseButton extends StatelessWidget {
  const _FushiSnackBarCloseButton({required this.glass});

  final bool glass;

  @override
  Widget build(BuildContext context) {
    const ValueKey<String> key = ValueKey<String>('fushi-snackbar-close');
    final String label = MaterialLocalizations.of(context).closeButtonTooltip;
    void close() => ScaffoldMessenger.of(
      context,
    ).hideCurrentSnackBar(reason: SnackBarClosedReason.dismiss);
    if (glass) {
      return GlassButton(
        key: key,
        icon: const FushiIcon(CupertinoIcons.xmark),
        iconSize: 17,
        iconColor: appleColorsOf(context).secondaryLabel,
        width: 48,
        height: 48,
        label: label,
        useOwnLayer: true,
        quality: fushiGlassQuality(context, prominent: true),
        settings: fushiDialogGlassSettings(context),
        onTap: close,
      );
    }
    return FushiIconButtonControl(
      key: key,
      tooltip: label,
      onPressed: close,
      // 显式取提示条底色上的前景色：MD3 提示条底是 inverseSurface，按钮默认
      // 的 onSurfaceVariant 与它同深浅，深色 / 自定义主题下 × 几乎看不见
      // （反馈 eiFcN3DZQ3）。与原生 showCloseIcon 同口径。
      icon: FushiIcon(
        FushiIcons.close,
        size: 20,
        color:
            SnackBarTheme.of(context).closeIconColor ??
            Theme.of(context).colorScheme.onInverseSurface,
      ),
    );
  }
}

class _FushiSnackBarContent extends StatefulWidget {
  const _FushiSnackBarContent({
    required this.content,
    required this.action,
    required this.closable,
  });

  final Widget content;
  final SnackBarAction? action;
  final bool closable;

  @override
  State<_FushiSnackBarContent> createState() => _FushiSnackBarContentState();
}

class _FushiSnackBarContentState extends State<_FushiSnackBarContent> {
  /// 动作只触发一次（同 [SnackBarAction]）。
  bool _triggered = false;

  void _runAction(SnackBarAction action) {
    if (_triggered) return;
    _triggered = true;
    action.onPressed();
    ScaffoldMessenger.of(
      context,
    ).hideCurrentSnackBar(reason: SnackBarClosedReason.action);
  }

  @override
  Widget build(BuildContext context) {
    final Widget content = widget.content;
    if (!isGlassDesign(context)) return content;
    final SnackBarAction? action = widget.action;
    final String? message = content is Text ? content.data : null;
    final Widget notice = FushiAppleNotice(
      message: message,
      content: message == null ? content : null,
      // 库的动作字色取自类型：中性是灰字，像禁用；带动作时用 info（系统蓝）。
      type: action == null ? GlassToastType.neutral : GlassToastType.info,
      action: action == null
          ? null
          : GlassToastAction(
              label: action.label,
              onPressed: () => _runAction(action),
            ),
    );
    // 按内容取宽并居中（SnackBar 本身撑满宽度，toast 不跟着撑）。
    return Center(
      heightFactor: 1,
      child: widget.closable
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(child: notice),
                const SizedBox(width: 8),
                const _FushiSnackBarCloseButton(glass: true),
              ],
            )
          : notice,
    );
  }
}

/// SnackBar 自己动作槽里的那一个：MD3 下原样渲染原 [SnackBarAction]，
/// Apple 下让空（动作已在 toast 里）。
class _FushiSnackBarAction extends SnackBarAction {
  _FushiSnackBarAction(this.raw, {required this.closable})
    : super(
        textColor: raw.textColor,
        disabledTextColor: raw.disabledTextColor,
        backgroundColor: raw.backgroundColor,
        disabledBackgroundColor: raw.disabledBackgroundColor,
        label: raw.label,
        onPressed: raw.onPressed,
      );

  final SnackBarAction raw;
  final bool closable;

  @override
  State<SnackBarAction> createState() => _FushiSnackBarActionState();
}

class _FushiSnackBarActionState extends State<SnackBarAction> {
  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) return const SizedBox.shrink();
    final _FushiSnackBarAction action = widget as _FushiSnackBarAction;
    if (!action.closable) return action.raw;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        action.raw,
        const _FushiSnackBarCloseButton(glass: false),
      ],
    );
  }
}

/// [DropdownButtonFormField] 的设计系统分派版。MD3 下原样构造原控件；玻璃
/// 下是 [FormField] + [FushiDropdownButton]（[FushiApplePopUpButtonFace] 按钮
/// + 统一 Apple 菜单面板；@design dual），
/// `decoration` 的 labelText / label / hintText / helperText / errorText /
/// prefixIcon / suffixIcon 画在字段周围，validator / onSaved /
/// autovalidateMode 语义与原控件一致。作 inset grouped 分组的一整行
/// （[FushiAppleFormRowScope]）时是「左标题 + 行尾当前值」的选择行。
class FushiDropdownButtonFormField<T> extends StatelessWidget
    implements FushiAppleFormRowField {
  const FushiDropdownButtonFormField({
    super.key,
    required this.items,
    this.selectedItemBuilder,
    @Deprecated('Use initialValue instead.') this.value,
    this.initialValue,
    this.hint,
    this.disabledHint,
    required this.onChanged,
    this.onTap,
    this.elevation = 8,
    this.style,
    this.icon,
    this.iconDisabledColor,
    this.iconEnabledColor,
    this.iconSize = 24.0,
    this.isDense = true,
    this.isExpanded = false,
    this.itemHeight,
    this.focusColor,
    this.focusNode,
    this.autofocus = false,
    this.dropdownColor,
    this.decoration,
    this.onSaved,
    this.validator,
    this.errorBuilder,
    this.forceErrorText,
    this.autovalidateMode,
    this.menuMaxHeight,
    this.enableFeedback,
    this.alignment = AlignmentDirectional.centerStart,
    this.borderRadius,
    this.padding,
    this.barrierDismissible = true,
    this.mouseCursor,
    this.dropdownMenuItemMouseCursor,
  });

  final List<DropdownMenuItem<T>>? items;
  final DropdownButtonBuilder? selectedItemBuilder;
  final T? value;
  final T? initialValue;
  final Widget? hint;
  final Widget? disabledHint;
  final ValueChanged<T?>? onChanged;
  final VoidCallback? onTap;
  final int elevation;
  final TextStyle? style;
  final Widget? icon;
  final Color? iconDisabledColor;
  final Color? iconEnabledColor;
  final double iconSize;
  final bool isDense;
  final bool isExpanded;
  final double? itemHeight;
  final Color? focusColor;
  final FocusNode? focusNode;
  final bool autofocus;
  final Color? dropdownColor;
  final InputDecoration? decoration;
  final FormFieldSetter<T>? onSaved;
  final FormFieldValidator<T>? validator;
  final FormFieldErrorBuilder? errorBuilder;
  final String? forceErrorText;
  final AutovalidateMode? autovalidateMode;
  final double? menuMaxHeight;
  final bool? enableFeedback;
  final AlignmentGeometry alignment;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool barrierDismissible;
  final MouseCursor? mouseCursor;
  final MouseCursor? dropdownMenuItemMouseCursor;

  // ignore: deprecated_member_use_from_same_package
  T? get _initial => initialValue ?? value;

  @override
  Widget build(BuildContext context) {
    if (!usesFluidMenu(context)) {
      return FushiFieldIndicatorHost(
        enabled: onChanged != null,
        error:
            forceErrorText != null ||
            decoration?.errorText != null ||
            decoration?.error != null,
        builder: (BuildContext context) => DropdownButtonFormField<T>(
          items: items,
          selectedItemBuilder: selectedItemBuilder,
          initialValue: _initial,
          hint: hint,
          disabledHint: disabledHint,
          onChanged: onChanged,
          onTap: onTap,
          elevation: elevation,
          style: style,
          icon: icon,
          iconDisabledColor: iconDisabledColor,
          iconEnabledColor: iconEnabledColor,
          iconSize: iconSize,
          isDense: isDense,
          isExpanded: isExpanded,
          itemHeight: itemHeight,
          focusColor: focusColor,
          focusNode: focusNode,
          autofocus: autofocus,
          dropdownColor:
              dropdownColor ?? Theme.of(context).popupMenuTheme.color,
          decoration: fushiMd3FieldDecoration(context, decoration),
          onSaved: onSaved,
          validator: validator,
          errorBuilder: errorBuilder,
          forceErrorText: forceErrorText,
          autovalidateMode: autovalidateMode,
          menuMaxHeight: menuMaxHeight,
          enableFeedback: enableFeedback,
          alignment: alignment,
          borderRadius:
              borderRadius ?? const BorderRadius.all(Radius.circular(12)),
          padding: padding,
          barrierDismissible: barrierDismissible,
          mouseCursor: mouseCursor,
          dropdownMenuItemMouseCursor: dropdownMenuItemMouseCursor,
        ),
      );
    }
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final InputDecoration deco = decoration ?? const InputDecoration();
    return FormField<T>(
      initialValue: _initial,
      onSaved: onSaved,
      validator: validator,
      errorBuilder: errorBuilder,
      forceErrorText: forceErrorText,
      autovalidateMode: autovalidateMode,
      enabled: deco.enabled && onChanged != null,
      builder: (FormFieldState<T> field) {
        final Widget? label =
            deco.label ??
            (deco.labelText == null ? null : Text(deco.labelText!));
        final String? error = field.errorText ?? deco.errorText;
        final FushiAppleFormRowScope? rowScope = FushiAppleFormRowScope.maybeOf(
          context,
        );
        final String? helper = deco.helperText ?? rowScope?.helper;
        final String? note = error ?? helper;
        final Widget? noteText = note == null
            ? null
            : Text(
                note,
                maxLines: deco.helperMaxLines ?? deco.errorMaxLines ?? 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: error != null
                      ? apple.destructive
                      : apple.secondaryLabel,
                ),
              );
        Widget button({required bool expanded}) => FushiDropdownButton<T>(
          items: items,
          selectedItemBuilder: selectedItemBuilder,
          value: field.value,
          hint: hint ?? (deco.hintText == null ? null : Text(deco.hintText!)),
          disabledHint: disabledHint,
          onChanged: onChanged == null
              ? null
              : (T? v) {
                  field.didChange(v);
                  onChanged!(v);
                },
          onTap: onTap,
          style: style,
          icon: icon,
          iconDisabledColor: iconDisabledColor,
          iconEnabledColor: iconEnabledColor,
          iconSize: iconSize,
          isDense: isDense,
          isExpanded: expanded,
          itemHeight: itemHeight,
          focusNode: focusNode,
          autofocus: autofocus,
          menuMaxHeight: menuMaxHeight,
          enableFeedback: enableFeedback,
          alignment: alignment,
          padding: padding,
          barrierDismissible: barrierDismissible,
        );
        if (rowScope != null) {
          final String? scopeLabel = rowScope.label;
          return _buildFormRow(
            context,
            leading: rowScope.leading,
            label: scopeLabel == null ? label : Text(scopeLabel),
            labelColor: error != null ? apple.destructive : apple.label,
            prefix: deco.prefixIcon,
            suffix: deco.suffixIcon,
            note: noteText,
            button: button,
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (label != null)
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 6),
                child: DefaultTextStyle.merge(
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: error != null
                        ? apple.destructive
                        : apple.secondaryLabel,
                  ),
                  child: label,
                ),
              ),
            Row(
              children: <Widget>[
                if (deco.prefixIcon != null) ...<Widget>[
                  deco.prefixIcon!,
                  const SizedBox(width: 8),
                ],
                Expanded(child: button(expanded: true)),
                if (deco.suffixIcon != null) ...<Widget>[
                  const SizedBox(width: 8),
                  deco.suffixIcon!,
                ],
              ],
            ),
            if (noteText != null)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 6),
                child: noteText,
              ),
          ],
        );
      },
    );
  }

  /// 分组里的一整行：左标题、行尾当前值按钮，说明 / 错误在行内下方；度量与文本
  /// 表单行同一组（[FushiAppleMetrics]）。没有标题时按钮占满整行。
  Widget _buildFormRow(
    BuildContext context, {
    required Widget? leading,
    required Widget? label,
    required Color labelColor,
    required Widget? prefix,
    required Widget? suffix,
    required Widget? note,
    required Widget Function({required bool expanded}) button,
  }) {
    final FushiAppleMetrics metrics = FushiAppleMetrics.of(context);
    final bool desktop = metrics.desktop;
    final double scale = metrics.scale;
    return Container(
      constraints: BoxConstraints(minHeight: metrics.rowMinHeight),
      alignment: AlignmentDirectional.centerStart,
      padding: EdgeInsets.symmetric(
        horizontal: metrics.rowHorizontal,
        vertical: desktop ? 4 * scale : 6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (leading != null) leading,
              if (prefix != null) ...<Widget>[prefix, const SizedBox(width: 8)],
              if (label != null) ...<Widget>[
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: desktop ? 180 * scale : 150,
                  ),
                  child: DefaultTextStyle.merge(
                    style: metrics
                        .titleStyle(context)
                        .copyWith(color: labelColor),
                    child: label,
                  ),
                ),
                SizedBox(width: (desktop ? 12 : 16) * scale),
              ],
              Expanded(
                child: label == null
                    ? button(expanded: true)
                    : Align(
                        alignment: AlignmentDirectional.centerEnd,
                        heightFactor: 1,
                        // 按当前值取宽，放不下时在剩余宽度里省略。
                        child: IntrinsicWidth(child: button(expanded: false)),
                      ),
              ),
              if (suffix != null) ...<Widget>[const SizedBox(width: 8), suffix],
            ],
          ),
          if (note != null)
            Padding(
              padding: EdgeInsets.only(top: 4 * scale),
              child: note,
            ),
        ],
      ),
    );
  }
}
