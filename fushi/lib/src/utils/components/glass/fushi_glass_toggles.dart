import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_intrinsic_size.dart';
import 'package:fushi/src/utils/components/fushi_horizontal_edge_fade.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_segment_widths.dart';
import 'package:fushi/src/utils/components/fushi_solid_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics, fushiAppleMacScale, fushiControlsUseMacMetrics;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart'
    show HorizontalDragScrollable;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:liquid_glass_widgets/widgets/shared/glass_focus_region.dart'
    show GlassFocusRegion;

// 选择类控件（开关 / 滑块 / 复选 / 单选 / 列表行变体 / 分段按钮）的「设计系统
// 分派」包装：构造参数与 Material 原控件逐个同名同型（含同名命名构造器），调用
// 点只改类名。MD3 设计系统下原样构造原控件并转发全部参数（像素、焦点、语义
// 一字不差）；「玻璃」设计系统下控件本体一律是 `liquid_glass_widgets` 的组件，
// 库里没有的用 `cupertino_ui`：
//
// - Switch → [FushiAppleSwitch]（[GlassSwitch]）；
// - Slider → [FushiAppleSlider]（[GlassSlider]），RangeSlider → 同一条轨上的两枚
//   [GlassSlider]（两个库都没有区间滑块）；
// - Checkbox → [CupertinoCheckbox]，Radio → [CupertinoRadio]；
// - *ListTile → [GlassListTile] 排版 + 整行一个焦点停靠点（与 Material 同：行内
//   控件 ExcludeFocus，Enter / 手柄 A 经 ActivateIntent 切换）；iOS 单选行是
//   行尾对勾（[CupertinoRadio] 的 checkmark 样式）；
// - SegmentedButton → 单选 [FushiAppleSegmentedControl]（[GlassSegmentedControl]），
//   多选 / 允许空选 / 富文本段是一排 [GlassToggle.button]。
//
// 以上是 Apple 设计系统。Fushi 设计不用液态玻璃（用户 2026-12-23）：开关 / 滑条 /
// 分段本体换成 `fushi_solid_controls.dart` 的实色件，外层行为仍是这一份。
//
// 这里只补库没有的行为（点轨道跳值、次级进度、刻度、命中区、悬停提示），不画
// 控件外观。画质档位由 [FushiGlassScope] 映射的库主题带下来。
//
// 颜色一律取 Apple 系统色（`appleColorsOf`）。

const Set<WidgetState> _kNoStates = <WidgetState>{};
const Set<WidgetState> _kSelectedStates = <WidgetState>{WidgetState.selected};

/// 禁用态玻璃控件：不可聚焦、不吃指针、按 Material 禁用不透明度变淡。
Widget _glassDisabled(Widget child) {
  return ExcludeFocus(
    child: IgnorePointer(child: Opacity(opacity: 0.38, child: child)),
  );
}

/// 转发 `onFocusChange`：观察子树焦点变化，自身不占焦点停靠点。
Widget _glassFocusObserver(ValueChanged<bool>? onFocusChange, Widget child) {
  if (onFocusChange == null) return child;
  return Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: onFocusChange,
    child: child,
  );
}

/// Apple 复选 / 单选的点击目标边长：iOS 44pt 最小触控区；macOS 控件本身
/// 就是点击区（16 的方框 / 圆钮外留 4 px 焦点环余量）。不用 Material 的
/// 48dp / 视觉密度度量。
double _appleToggleTapTarget({required bool desktop, required double size}) {
  return desktop ? size + 8 : math.max(44, size);
}

/// 把命中区补到 [dimension] 见方：[child] 居中，落在它外面的点按转给它的中心
/// （与 Material 按钮的 InputPadding 同一做法）。纯布局 / 命中，不画东西。
class _AppleTapTarget extends SingleChildRenderObjectWidget {
  const _AppleTapTarget({required this.dimension, required super.child});

  final double dimension;

  @override
  _RenderAppleTapTarget createRenderObject(BuildContext context) =>
      _RenderAppleTapTarget(dimension);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAppleTapTarget renderObject,
  ) {
    renderObject.dimension = dimension;
  }
}

class _RenderAppleTapTarget extends RenderShiftedBox {
  _RenderAppleTapTarget(this._dimension) : super(null);

  double _dimension;
  set dimension(double value) {
    if (value == _dimension) return;
    _dimension = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) => _dimension;

  @override
  double computeMaxIntrinsicWidth(double height) => _dimension;

  @override
  double computeMinIntrinsicHeight(double width) => _dimension;

  @override
  double computeMaxIntrinsicHeight(double width) => _dimension;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      constraints.constrain(Size.square(_dimension));

  @override
  void performLayout() {
    size = constraints.constrain(Size.square(_dimension));
    final RenderBox? content = child;
    if (content == null) return;
    content.layout(constraints.loosen(), parentUsesSize: true);
    (content.parentData! as BoxParentData).offset = Alignment.center
        .alongOffset(size - content.size as Offset);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (super.hitTest(result, position: position)) return true;
    final RenderBox? content = child;
    if (content == null || !size.contains(position)) return false;
    final Offset center = content.size.center(Offset.zero);
    return result.addWithPaintOffset(
      offset: position - center,
      position: position,
      hitTest: (BoxHitTestResult result, Offset _) =>
          content.hitTest(result, position: center),
    );
  }
}

/// 勾选类控件的边长：iOS 22，macOS 16（× 放大系数）。
double _appleToggleSize(BuildContext context, double scale) =>
    (_appleDesktopMetrics(context) ? 16 * fushiAppleMacScale(context) : 22) *
    scale;

/// 复选框的边长：Apple 同 [_appleToggleSize]；Fushi 的圆形勾选触屏 24，桌面行矮，
/// 用 20。
double _checkboxSize(BuildContext context, double scale) =>
    isGlassDesign(context)
    ? _appleToggleSize(context, scale)
    : (_appleDesktopMetrics(context) ? 20 : 24) * scale;

/// cupertino_ui 的 [CupertinoCheckbox]，按平台档缩放（库固定画 14 的方框）：
/// 触屏是 iOS 圆形勾选（[CircleBorder]，未选中只有一圈 tertiaryLabel 细边），
/// 桌面是库默认的 macOS 圆角方框。选中底是强调色（[isError] 时 destructive），
/// 勾是它的 onAccent；禁用态配色走库默认。
///
/// Fushi 设计：同一个 [CupertinoCheckbox] 只负责点按、焦点与读屏，画面换成
/// [FushiSolidCheckMark]。
Widget _appleCheckbox(
  BuildContext context, {
  required bool? value,
  required ValueChanged<bool?>? onChanged,
  bool tristate = false,
  FocusNode? focusNode,
  bool autofocus = false,
  MouseCursor? mouseCursor,
  Color? activeColor,
  WidgetStateProperty<Color?>? fillColor,
  Color? checkColor,
  bool isError = false,
  String? semanticLabel,
  double scale = 1.0,
}) {
  final FushiAppleColors apple = appleColorsOf(context);
  final bool desktop = _appleDesktopMetrics(context);
  final bool enabled = onChanged != null;
  final bool solid = !isGlassDesign(context);
  final double size = _checkboxSize(context, scale);
  final double factor = size / CupertinoCheckbox.width;
  final Color tint = isError
      ? apple.destructive
      : (fillColor?.resolve(_kSelectedStates) ?? activeColor ?? apple.accent);
  final Widget control = SizedBox.square(
    dimension: size,
    child: FittedBox(
      child: CupertinoCheckbox(
        value: value,
        // Material 的部分选中（null）不要求 tristate，库的断言要求。
        tristate: tristate || value == null,
        onChanged: onChanged,
        focusNode: focusNode,
        autofocus: autofocus,
        mouseCursor:
            mouseCursor ??
            (enabled ? SystemMouseCursors.click : SystemMouseCursors.basic),
        fillColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.disabled)) return null;
          if (states.contains(WidgetState.selected)) return tint;
          return desktop ? null : const Color(0x00FFFFFF);
        }),
        checkColor: enabled ? (checkColor ?? appleOnAccent(tint)) : null,
        focusColor: apple.accent.withValues(alpha: 0.6),
        side: isError
            ? BorderSide(color: apple.destructive, width: 1.5 / factor)
            : (desktop
                  ? null
                  : BorderSide(
                      color: apple.tertiaryLabel,
                      width: 1.5 / factor,
                    )),
        shape: desktop ? null : const CircleBorder(),
        tapTargetSize: const Size.square(CupertinoCheckbox.width),
        semanticLabel: semanticLabel,
      ),
    ),
  );
  if (!solid) return control;
  return Opacity(
    opacity: enabled ? 1 : 0.38,
    child: _SolidCheckboxFace(
      focusColor: apple.accent.withValues(alpha: 0.6),
      mark: FushiSolidCheckMark(
        value: value,
        size: size,
        fill: tint,
        check: checkColor ?? appleOnAccent(tint),
        ring: isError
            ? apple.destructive
            : Theme.of(
                context,
              ).colorScheme.onSurfaceVariant.withValues(alpha: 0.45),
      ),
      control: control,
    ),
  );
}

/// Fushi 复选框的画面：[control] 全透明、只负责交互，看得见的是 [mark]。
/// [control] 自带的焦点环跟着透明了，键盘 / 手柄焦点由这里另画一圈。
class _SolidCheckboxFace extends StatefulWidget {
  const _SolidCheckboxFace({
    required this.focusColor,
    required this.mark,
    required this.control,
  });

  final Color focusColor;
  final Widget mark;
  final Widget control;

  @override
  State<_SolidCheckboxFace> createState() => _SolidCheckboxFaceState();
}

class _SolidCheckboxFaceState extends State<_SolidCheckboxFace>
    with StateResourceScope<_SolidCheckboxFace> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    final FocusManager focus = FocusManager.instance;
    focus.addHighlightModeListener(_onHighlightMode);
    onTeardown(() => focus.removeHighlightModeListener(_onHighlightMode));
  }

  void _onHighlightMode(FocusHighlightMode _) {
    if (mounted && _focused) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final bool ring =
        _focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: <Widget>[
        widget.mark,
        if (ring)
          Positioned(
            left: -3,
            top: -3,
            right: -3,
            bottom: -3,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: widget.focusColor, width: 2),
                ),
              ),
            ),
          ),
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          includeSemantics: false,
          onFocusChange: (bool value) => setState(() => _focused = value),
          child: Opacity(
            opacity: 0,
            alwaysIncludeSemantics: true,
            child: widget.control,
          ),
        ),
      ],
    );
  }
}

/// [CupertinoRadio] 圆钮的固有边长（外径 14 + 焦点环余量），见 cupertino_ui
/// `radio.dart` 的 `_size` / `_kOuterRadius`。
const double _kCupertinoRadioBox = 18;
const double _kCupertinoRadioDiameter = 14;

/// 列表行里的纯展示勾选 / 单选：焦点、指针、语义都由整行承担。
Widget _appleToggleDisplay(Widget control) => ExcludeSemantics(
  child: ExcludeFocus(child: IgnorePointer(child: control)),
);

/// 纯展示单选钮用的组：只报「选没选中」，不登记到页面上的 [RadioGroup]（登记由
/// 列表行自己做，重复登记会触发组内唯一选中的断言）。
class _DisplayRadioRegistry extends RadioGroupRegistry<bool> {
  _DisplayRadioRegistry({required this.checked});

  final bool checked;

  @override
  bool? get groupValue => checked;

  @override
  ValueChanged<bool?> get onChanged => (bool? _) {};

  @override
  void registerClient(RadioClient<bool> radio) {}

  @override
  void unregisterClient(RadioClient<bool> radio) {}
}

/// 列表行里的单选标记：桌面是 [CupertinoRadio] 圆钮，触屏是它的 checkmark 样式
/// （未选中留出同宽空位，行内文字不随选中跳动）。
Widget _appleRadioDisplay(
  BuildContext context, {
  required bool checked,
  required bool enabled,
  required double scale,
  Color? color,
}) {
  final FushiAppleColors apple = appleColorsOf(context);
  final bool desktop = _appleDesktopMetrics(context);
  final Color tint = color ?? apple.accent;
  return _appleToggleDisplay(
    SizedBox.square(
      dimension: desktop
          ? _appleToggleSize(context, scale) *
                _kCupertinoRadioBox /
                _kCupertinoRadioDiameter
          : 24 * scale,
      child: FittedBox(
        child: CupertinoRadio<bool>(
          value: true,
          groupRegistry: _DisplayRadioRegistry(checked: checked),
          useCheckmarkStyle: !desktop,
          // 库的禁用色是半透明白，对勾画在浅底上看不见：触屏自己给禁用色。
          enabled: enabled || !desktop,
          activeColor: enabled ? tint : apple.tertiaryLabel,
          fillColor: enabled ? appleOnAccent(tint) : null,
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Switch
// ---------------------------------------------------------------------------

/// MD3（M3 Expressive）开关默认带 thumb 图标：开 = 对勾、关 = 叉（关态圆钮
/// 由 16 撑到 24，按下 28，M3 位移曲线 easeOutBack 带回弹）。调用方显式给了
/// thumbIcon 的照用；墨水屏交回主题（只在开态画勾，保持以前的观感）。
WidgetStateProperty<Icon?>? _md3SwitchThumbIcon(BuildContext context) {
  if (isEinkTheme(context)) return null;
  return fushiExpressiveSwitchThumbIcon(Theme.of(context).colorScheme);
}

/// [Switch] 的设计系统分派版。
class FushiSwitch extends StatelessWidget {
  const FushiSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeColor,
    this.activeThumbColor,
    this.activeTrackColor,
    this.inactiveThumbColor,
    this.inactiveTrackColor,
    this.activeThumbImage,
    this.onActiveThumbImageError,
    this.inactiveThumbImage,
    this.onInactiveThumbImageError,
    this.thumbColor,
    this.trackColor,
    this.trackOutlineColor,
    this.trackOutlineWidth,
    this.thumbIcon,
    this.materialTapTargetSize,
    this.dragStartBehavior = DragStartBehavior.start,
    this.mouseCursor,
    this.focusColor,
    this.hoverColor,
    this.overlayColor,
    this.splashRadius,
    this.focusNode,
    this.onFocusChange,
    this.autofocus = false,
    this.padding,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeColor;
  final Color? activeThumbColor;
  final Color? activeTrackColor;
  final Color? inactiveThumbColor;
  final Color? inactiveTrackColor;
  final ImageProvider? activeThumbImage;
  final ImageErrorListener? onActiveThumbImageError;
  final ImageProvider? inactiveThumbImage;
  final ImageErrorListener? onInactiveThumbImageError;
  final WidgetStateProperty<Color?>? thumbColor;
  final WidgetStateProperty<Color?>? trackColor;
  final WidgetStateProperty<Color?>? trackOutlineColor;
  final WidgetStateProperty<double?>? trackOutlineWidth;
  final WidgetStateProperty<Icon?>? thumbIcon;
  final MaterialTapTargetSize? materialTapTargetSize;
  final DragStartBehavior dragStartBehavior;
  final MouseCursor? mouseCursor;
  final Color? focusColor;
  final Color? hoverColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double? splashRadius;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) return _buildGlass(context);
    return Switch(
      value: value,
      onChanged: onChanged,
      activeColor: activeColor,
      activeThumbColor: activeThumbColor,
      activeTrackColor: activeTrackColor,
      inactiveThumbColor: inactiveThumbColor,
      inactiveTrackColor: inactiveTrackColor,
      activeThumbImage: activeThumbImage,
      onActiveThumbImageError: onActiveThumbImageError,
      inactiveThumbImage: inactiveThumbImage,
      onInactiveThumbImageError: onInactiveThumbImageError,
      thumbColor: thumbColor,
      trackColor: trackColor,
      trackOutlineColor: trackOutlineColor,
      trackOutlineWidth: trackOutlineWidth,
      thumbIcon: thumbIcon ?? _md3SwitchThumbIcon(context),
      materialTapTargetSize: materialTapTargetSize,
      dragStartBehavior: dragStartBehavior,
      mouseCursor: mouseCursor,
      focusColor: focusColor,
      hoverColor: hoverColor,
      overlayColor: overlayColor,
      splashRadius: splashRadius,
      focusNode: focusNode,
      onFocusChange: onFocusChange,
      autofocus: autofocus,
      padding: padding,
    );
  }

  Widget _buildGlass(BuildContext context) {
    final bool enabled = onChanged != null;
    final Size size = _appleSwitchSize(context);
    // 上下补到 Material 开关的布局高度（padded 48 / shrinkWrap 40），切换设计
    // 系统不跳行高；开关本体在其中垂直居中。
    final double target =
        (materialTapTargetSize ?? Theme.of(context).materialTapTargetSize) ==
            MaterialTapTargetSize.shrinkWrap
        ? 40
        : kMinInteractiveDimension;
    final double vertical = math.max(0, (target - size.height) / 2);
    Widget control = _glassSwitchVisual(
      context,
      value: value,
      onChanged: onChanged,
      focusNode: focusNode,
      autofocus: autofocus,
      activeThumbColor: activeThumbColor,
      activeTrackColor: activeTrackColor,
      inactiveThumbColor: inactiveThumbColor,
      inactiveTrackColor: inactiveTrackColor,
      thumbColor: thumbColor,
      trackColor: trackColor,
    );
    control = Padding(
      padding:
          padding ?? EdgeInsets.symmetric(horizontal: 2, vertical: vertical),
      child: control,
    );
    // 紧约束（如被父级撑宽）下居中，而不是让手势区与画面错位。
    control = Center(widthFactor: 1, heightFactor: 1, child: control);
    if (!enabled) return _glassDisabled(control);
    return _glassFocusObserver(onFocusChange, control);
  }
}

/// 把 Material 的颜色参数折算成 [FushiAppleSwitch] 的参数（null = 走 Apple
/// 默认配色）。[onChanged] 为 null 时是纯展示（调用方负责禁用态）。
Widget _glassSwitchVisual(
  BuildContext context, {
  required bool value,
  required ValueChanged<bool>? onChanged,
  FocusNode? focusNode,
  bool autofocus = false,
  Color? activeThumbColor,
  Color? activeTrackColor,
  Color? inactiveThumbColor,
  Color? inactiveTrackColor,
  WidgetStateProperty<Color?>? thumbColor,
  WidgetStateProperty<Color?>? trackColor,
}) {
  return FushiAppleSwitch(
    value: value,
    onChanged: onChanged,
    focusNode: focusNode,
    autofocus: autofocus,
    activeTrackColor: activeTrackColor ?? trackColor?.resolve(_kSelectedStates),
    inactiveTrackColor: inactiveTrackColor ?? trackColor?.resolve(_kNoStates),
    activeThumbColor: thumbColor?.resolve(_kSelectedStates) ?? activeThumbColor,
    inactiveThumbColor: thumbColor?.resolve(_kNoStates) ?? inactiveThumbColor,
  );
}

/// Apple 控件的尺寸档：桌面（macOS / Windows / Linux）用 macOS 的紧凑尺寸，
/// 触屏平台用 iOS 尺寸。按 Theme 的 platform 判（与键盘步长同一判据，测试可
/// 覆写）。
bool _appleDesktopMetrics(BuildContext context) {
  // Fushi 设计一律 iPhone 尺寸（见 [fushiControlsUseMacMetrics]）。
  if (!isGlassDesign(context)) return false;
  return switch (Theme.of(context).platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };
}

/// Apple 开关轨道尺寸：iOS 26 / 27 `UISwitch` 的 63×28 全胶囊（库 [GlassSwitch]
/// 注释里的 iOS 27.2 模拟器实测值）。触屏与桌面窄窗（< 600）用它。
const Size kFushiAppleSwitchSize = Size(63, 28);

/// macOS 27 宽窗的紧凑开关：高 22。宽取 42 而不是 NSSwitch 的 38——库的圆钮是
/// 轨高 − 4 × 37/24 的横向胶囊（≈ 28 宽），38 宽只剩 6 px 行程，开关看不出动。
const Size kFushiAppleCompactSwitchSize = Size(42, 22);

/// 开关尺寸：判据与 [FushiAppleMetrics] 的 iOS / 桌面分档同一个（桌面宽窗紧凑，
/// 触屏与桌面窄窗 iOS 尺寸）。[FushiSwitch] 据此补齐 Material 行高。
Size _appleSwitchSize(BuildContext context) => !isGlassDesign(context)
    ? kFushiSolidSwitchSize
    : fushiControlsUseMacMetrics(context)
    ? kFushiAppleCompactSwitchSize * fushiAppleMacScale(context)
    : kFushiAppleSwitchSize;

/// Apple 设计系统下 [FushiSwitch] 与开关列表行的开关：直接用库的
/// [GlassSwitch]（iOS 26 / 27 `UISwitch` 形态，**不是玻璃面**，内容层控件）。
///
/// 几何：触屏与桌面窄窗 [kFushiAppleSwitchSize]（63×28 全胶囊轨，圆钮是横向
/// 拉长的白色胶囊，库按轨高 − 4 × 37/24 算，≈37×24，iOS 27.2 实测尺寸）；桌面
/// 宽窗 [kFushiAppleCompactSwitchSize]（42×22，macOS 27 系统设置）。配色：开 = 库默认 systemGreen
/// （调用方显式给 [activeTrackColor] 时用它）、关 = 库的 iOS 27 灰轨（深
/// rgba(235,235,245,.30) / 浅 rgba(60,60,67,.30)，[inactiveTrackColor] 可覆盖）、
/// 圆钮白（[activeThumbColor] / [inactiveThumbColor] 按当前状态覆盖）。
///
/// 按下 / 拖动时圆钮浮起成液态玻璃透镜（库默认行为），画质跟随
/// [FushiGlassScope] 映射的主题档位（[glassMaterialOf]）：高级档 premium 透镜、
/// 标准档 standard 着色器、精简 / 实色档 minimal（无着色器、交互态不挂
/// BackdropFilter，只是圆钮淡出成浅色填充）。静止时不挂任何着色器层。
///
/// 交互全在库里：点击、横拖（3 px slop；位移 < 5 px 且慢的「拖动」按点击处理，
/// 鼠标按下抖动不会吞掉点击）、焦点 + Enter（[ActivateIntent]）、读屏 toggled /
/// tap 语义、RTL 镜像、系统「开关标签」。
///
/// [onChanged] 为 null 时是**纯展示**（列表行里的行内开关、预览）：不吃手势、
/// 不进焦点遍历、不变淡（禁用态的变淡由调用方决定，见 [FushiSwitch] 的
/// `_glassDisabled`），只对读屏报 toggled。
class FushiAppleSwitch extends StatelessWidget {
  const FushiAppleSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.focusNode,
    this.autofocus = false,
    this.activeTrackColor,
    this.inactiveTrackColor,
    this.activeThumbColor,
    this.inactiveThumbColor,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final FocusNode? focusNode;
  final bool autofocus;
  final Color? activeTrackColor;
  final Color? inactiveTrackColor;
  final Color? activeThumbColor;
  final Color? inactiveThumbColor;

  static void _displayOnly(bool _) {}

  @override
  Widget build(BuildContext context) {
    final ValueChanged<bool>? changed = onChanged;
    final Size size = _appleSwitchSize(context);
    final Widget control = !isGlassDesign(context)
        ? FushiSolidSwitch(
            value: value,
            onChanged: changed ?? _displayOnly,
            focusNode: focusNode,
            autofocus: autofocus,
            activeTrackColor: activeTrackColor,
            inactiveTrackColor: inactiveTrackColor,
            activeThumbColor: activeThumbColor,
            inactiveThumbColor: inactiveThumbColor,
          )
        : GlassSwitch(
            value: value,
            // 纯展示也给一个空回调：库在 onChanged 为 null 时按禁用态画 50% 透明，
            // 而这里的纯展示要原样显示（外层已经挡掉手势 / 焦点 / 语义）。
            onChanged: changed ?? _displayOnly,
            // 开态是库默认的 systemGreen。
            activeColor: activeTrackColor,
            inactiveColor: inactiveTrackColor,
            thumbColor:
                (value ? activeThumbColor : inactiveThumbColor) ?? Colors.white,
            width: size.width,
            height: size.height,
            focusNode: focusNode,
            autofocus: autofocus,
            // 不给库的英文默认标签「Switch」；行标题由外层行语义合并提供。
            semanticLabel: '',
          );
    if (changed != null) return control;
    return Semantics(
      container: true,
      toggled: value,
      enabled: false,
      child: ExcludeSemantics(
        child: ExcludeFocus(child: IgnorePointer(child: control)),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Slider
// ---------------------------------------------------------------------------

/// [Slider] 的设计系统分派版。
class FushiSlider extends StatelessWidget {
  const FushiSlider({
    super.key,
    required this.value,
    this.secondaryTrackValue,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.label,
    this.activeColor,
    this.inactiveColor,
    this.secondaryActiveColor,
    this.thumbColor,
    this.overlayColor,
    this.mouseCursor,
    this.semanticFormatterCallback,
    this.focusNode,
    this.autofocus = false,
    this.allowedInteraction,
    this.padding,
    this.showValueIndicator,
    this.year2023,
    this.ticks = const <double>[],
    this.size,
    this.axis = Axis.horizontal,
  });

  final double value;
  final double? secondaryTrackValue;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;
  final String? label;
  final Color? activeColor;
  final Color? inactiveColor;
  final Color? secondaryActiveColor;
  final Color? thumbColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final MouseCursor? mouseCursor;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final FocusNode? focusNode;
  final bool autofocus;
  final SliderInteraction? allowedInteraction;
  final EdgeInsetsGeometry? padding;
  final ShowValueIndicator? showValueIndicator;
  final bool? year2023;

  /// 轨道上的竖线刻度（量程内的分数 0~1，例如全书进度条的章首）。只有 Apple
  /// 设计系统读——MD3 的刻度由调用方经 [SliderTheme] 的 trackShape 画。
  final List<double> ticks;

  /// M3 Expressive 滑块尺寸档（轨道 16 / 24 / 40 / 56 / 96，竖条把手随之加高，
  /// 只影响 MD3）。null = 主题默认（XS，16 粗轨道）。
  final FushiSliderSize? size;

  /// [Axis.vertical] = 竖直滑块（M3 Expressive vertical slider）：底端为
  /// [min]、顶端为 [max]，方向键上 / 右增大、下 / 左减小（Material 滑块本身
  /// 对上下键就是增减）。竖直时不弹数值气泡（气泡会随旋转横躺）。
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final Widget slider = usesAppleControls(context)
        ? _buildGlass(context)
        : _buildMd3(context);
    if (axis == Axis.horizontal) return slider;
    // 竖直：整体逆时针转 90°，布局尺寸随之互换（RotatedBox 参与布局）。
    return RotatedBox(quarterTurns: 3, child: slider);
  }

  Widget _buildMd3(BuildContext context) {
    final FushiSliderSize? sliderSize = size;
    final ShowValueIndicator? valueIndicator = axis == Axis.vertical
        ? ShowValueIndicator.never
        : showValueIndicator;
    Widget slider = _buildMd3Slider(valueIndicator);
    if (sliderSize != null && !isEinkTheme(context)) {
      slider = SliderTheme(
        data: fushiSliderSizeTheme(SliderTheme.of(context), sliderSize),
        child: slider,
      );
    }
    // 竖直：Material Slider 在有界高度下会吃满父级给的最大高度，旋转后就成了
    // 横向吃满父级宽度的一大块（命中区与布局都按整宽算）。按 Slider 自己的固有
    // 高度（轨道 / 把手 / 光晕里最高的那个）定厚度，旋转后才是一根竖条
    // （BUG-3057）。Apple 分支自带定高，不需要。
    if (axis == Axis.vertical) slider = IntrinsicHeight(child: slider);
    return slider;
  }

  Widget _buildMd3Slider(ShowValueIndicator? showValueIndicator) {
    return Slider(
      value: value,
      secondaryTrackValue: secondaryTrackValue,
      onChanged: onChanged,
      onChangeStart: onChangeStart,
      onChangeEnd: onChangeEnd,
      min: min,
      max: max,
      divisions: divisions,
      label: label,
      activeColor: activeColor,
      inactiveColor: inactiveColor,
      secondaryActiveColor: secondaryActiveColor,
      thumbColor: thumbColor,
      overlayColor: overlayColor,
      mouseCursor: mouseCursor,
      semanticFormatterCallback: semanticFormatterCallback,
      focusNode: focusNode,
      autofocus: autofocus,
      allowedInteraction: allowedInteraction,
      padding: padding,
      showValueIndicator: showValueIndicator,
      year2023: year2023,
    );
  }

  Widget _buildGlass(BuildContext context) {
    Widget slider = FushiAppleSlider(
      value: value,
      secondaryTrackValue: secondaryTrackValue,
      onChanged: onChanged,
      onChangeStart: onChangeStart,
      onChangeEnd: onChangeEnd,
      min: min,
      max: max,
      divisions: divisions,
      label: label,
      activeColor: activeColor,
      inactiveColor: inactiveColor,
      secondaryActiveColor: secondaryActiveColor,
      thumbColor: thumbColor,
      semanticFormatterCallback: semanticFormatterCallback,
      focusNode: focusNode,
      autofocus: autofocus,
      ticks: ticks,
      fitCrossExtent: axis == Axis.vertical,
    );
    if (padding != null) slider = Padding(padding: padding!, child: slider);
    return slider;
  }
}

/// Apple 滑块几何：[GlassSlider] 的 thumbRadius（圆钮高 = 1.6 倍、宽再 ×37/24）、
/// 轨道粗与控件布局高。触屏与桌面窄窗是 iOS 27（37×24 圆钮、6 px 轨、高 44），
/// 桌面宽窗是 macOS 27 系统设置（圆钮高 14、4 px 轨、高 28）；判据与
/// [FushiAppleMetrics] 同一个。
typedef _AppleSliderMetrics = ({
  double thumbRadius,
  double track,
  double height,
});

_AppleSliderMetrics _appleSliderMetrics(BuildContext context) {
  if (fushiControlsUseMacMetrics(context)) {
    final double s = fushiAppleMacScale(context);
    return (thumbRadius: 8.75 * s, track: 4 * s, height: 28 * s);
  }
  return (thumbRadius: 15, track: 6, height: 44);
}

/// 圆钮按住时最高 = thumbRadius × 1.6 × 1.3（见 [FushiSolidSlider]）。
const double _kAppleSliderHeldThumbHeight = 1.6 * 1.3;

/// 把圆钮缩到按住放大后也不超出 [crossExtent]（只缩不放）：并排的竖推子列宽常比
/// 标准圆钮还窄，照原尺寸画会一个叠一个。
_AppleSliderMetrics _fitAppleSliderMetrics(
  _AppleSliderMetrics m,
  double crossExtent,
) => (
  thumbRadius: math.min(
    m.thumbRadius,
    crossExtent / _kAppleSliderHeldThumbHeight,
  ),
  track: m.track,
  height: m.height,
);

/// [FushiAppleSlider] 轨道两端各让出的宽（一个圆钮半径）：叠在滑块上的标记按它
/// 内缩，才与滑块落在同一段轨道上。
double fushiAppleSliderTrackInset(BuildContext context) =>
    _appleSliderMetrics(context).thumbRadius;

/// [FushiAppleSlider] 圆钮的高：把滑块压进更矮的行时，行高不能小于它，否则圆钮
/// 会盖到上下的内容。
double fushiAppleSliderThumbHeight(BuildContext context) =>
    _appleSliderMetrics(context).thumbRadius * 1.6;

/// 无界宽宿主里滑块的宽（与 Material Slider 的最小轨道宽同值）。
const double _kAppleSliderUnboundedWidth = 144;

/// 垫在 [GlassSlider] 下面的轨道标记，只画库滑块没有的内容：次级进度段
/// （缓冲）、离散点、竖线刻度；区间滑块另用它画两枚圆钮共用的底轨。分数都是
/// **视觉坐标**（0 = 左端，已按 RTL 翻转），两端各内缩 [inset] = 库里圆钮中心的
/// 行程。
class _AppleSliderMarksPainter extends CustomPainter {
  const _AppleSliderMarksPainter({
    required this.inset,
    required this.trackHeight,
    this.rail,
    this.band,
    this.bandColor = const Color(0x00000000),
    this.divisions,
    this.dotColor = const Color(0x00000000),
    this.marks = const <double>[],
    this.markColor = const Color(0x00000000),
  });

  final double inset;
  final double trackHeight;

  /// 整条底轨的颜色；null = 底轨由库滑块画。
  final Color? rail;

  /// 底轨上的一段（次级进度 / 区间已选段）。
  final (double, double)? band;
  final Color bandColor;
  final int? divisions;
  final Color dotColor;
  final List<double> marks;
  final Color markColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double usable = size.width - inset * 2;
    if (usable <= 0) return;
    final double cy = size.height / 2;
    void segment(double left, double right, Color color) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            left,
            cy - trackHeight / 2,
            right,
            cy + trackHeight / 2,
          ),
          Radius.circular(trackHeight / 2),
        ),
        Paint()..color = color,
      );
    }

    final Color? base = rail;
    if (base != null) segment(0, size.width, base);
    final (double, double)? range = band;
    if (range != null && range.$2 > range.$1) {
      // 轨道本身通到两端，圆钮中心的行程内缩：满格时段也要通到头。
      segment(
        range.$1 <= 0 ? 0 : inset + usable * range.$1,
        range.$2 >= 1 ? size.width : inset + usable * range.$2,
        bandColor,
      );
    }
    // 格距不足 8px 时不画（一串点比没有更乱）。
    final int? div = divisions;
    if (div != null && div > 0 && usable / div >= 8) {
      final Paint dot = Paint()..color = dotColor;
      for (int i = 0; i <= div; i++) {
        canvas.drawCircle(
          Offset(inset + usable * i / div, cy),
          trackHeight / 4,
          dot,
        );
      }
    }
    if (marks.isEmpty) return;
    final Paint mark = Paint()
      ..color = markColor
      ..strokeWidth = 1.5;
    final double half = trackHeight / 2 + 3;
    for (final double f in marks) {
      final double x = inset + usable * f.clamp(0.0, 1.0);
      canvas.drawLine(Offset(x, cy - half), Offset(x, cy + half), mark);
    }
  }

  @override
  bool shouldRepaint(_AppleSliderMarksPainter oldDelegate) =>
      oldDelegate.inset != inset ||
      oldDelegate.trackHeight != trackHeight ||
      oldDelegate.rail != rail ||
      oldDelegate.band != band ||
      oldDelegate.bandColor != bandColor ||
      oldDelegate.divisions != divisions ||
      oldDelegate.dotColor != dotColor ||
      oldDelegate.markColor != markColor ||
      !listEquals(oldDelegate.marks, marks);
}

/// 离散化：有 divisions 时吸附到最近一格。
double _appleDiscretize(double v, double min, double max, int? divisions) {
  final double range = max - min;
  final double clamped = range > 0 ? v.clamp(min, max).toDouble() : min;
  if (divisions == null || divisions <= 0 || range <= 0) return clamped;
  final double steps = ((clamped - min) / range * divisions).roundToDouble();
  return min + steps / divisions * range;
}

/// Apple 设计系统下的 [FushiSlider]：库的 [GlassSlider]（iOS 26 / 27 `UISlider`，
/// 拖动时圆钮浮起成玻璃透镜，档位跟库主题）。焦点、方向键（传统导航模式下含
/// ↑/↓）、读屏增减、禁用变淡、RTL 都由库做。
///
/// 库滑块只能拖，这里在外面补：点轨道跳值、起拖即跳到指针下（与 Material Slider
/// 同，鼠标点按抖 1 px 也不会没反应）、次级进度段与刻度（垫在滑块下面，见
/// [_AppleSliderMarksPainter]）、无界宽宿主的宽度。
class FushiAppleSlider extends StatefulWidget {
  const FushiAppleSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.secondaryTrackValue,
    this.onChangeStart,
    this.onChangeEnd,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.label,
    this.activeColor,
    this.inactiveColor,
    this.secondaryActiveColor,
    this.thumbColor,
    this.semanticFormatterCallback,
    this.semanticLabel,
    this.focusNode,
    this.autofocus = false,
    this.ticks = const <double>[],
    this.showDivisions = true,
    this.fitCrossExtent = false,
  });

  /// 圆钮随横向可用空间缩小（竖推子并排时用，见 [_fitAppleSliderMetrics]）。
  final bool fitCrossExtent;

  /// 轨道上的竖线刻度（量程内分数 0~1，见 [FushiSlider.ticks]）。
  final List<double> ticks;

  /// 画离散点（区间滑块的点由它自己的底轨画）。
  final bool showDivisions;

  final double value;
  final ValueChanged<double>? onChanged;
  final double? secondaryTrackValue;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;

  /// Material 的数值气泡文案；iOS / macOS 滑块没有气泡，读屏读 value 语义。
  final String? label;
  final Color? activeColor;
  final Color? inactiveColor;
  final Color? secondaryActiveColor;
  final Color? thumbColor;
  final SemanticFormatterCallback? semanticFormatterCallback;

  /// 读屏名称；null = 由外层行的语义提供。
  final String? semanticLabel;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<FushiAppleSlider> createState() => _FushiAppleSliderState();
}

class _FushiAppleSliderState extends State<FushiAppleSlider> {
  late double _latest = _clamped(widget.value);

  /// 这一帧实际画的几何：指针换算成值时要与它同一份。
  late _AppleSliderMetrics _metrics;

  /// 按在滑块上的指针（全局坐标）；null = 没有指针，回调来自键盘 / 读屏。
  Offset? _pointer;

  @override
  void didUpdateWidget(FushiAppleSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    _latest = _clamped(widget.value);
  }

  bool get _rtl => Directionality.of(context) == TextDirection.rtl;

  double get _range => widget.max - widget.min;

  double _clamped(double v) =>
      _range > 0 ? v.clamp(widget.min, widget.max).toDouble() : widget.min;

  double _discretize(double v) =>
      _appleDiscretize(v, widget.min, widget.max, widget.divisions);

  /// 值在轨道上的视觉分数（已按 RTL 翻转）。
  double _visual(double v) {
    if (_range <= 0) return _rtl ? 1 : 0;
    final double f = ((v - widget.min) / _range).clamp(0.0, 1.0);
    return _rtl ? 1 - f : f;
  }

  double _valueAt(Offset global) {
    final RenderBox box = context.findRenderObject()! as RenderBox;
    final double inset = _metrics.thumbRadius;
    final double usable = box.size.width - inset * 2;
    if (usable <= 0) return _latest;
    double t = ((box.globalToLocal(global).dx - inset) / usable).clamp(
      0.0,
      1.0,
    );
    if (_rtl) t = 1 - t;
    return _discretize(widget.min + t * _range);
  }

  void _emit(double v) {
    if (v == _latest) return;
    setState(() => _latest = v);
    widget.onChanged?.call(v);
  }

  void _handleStart(double _) {
    widget.onChangeStart?.call(_latest);
    final Offset? pointer = _pointer;
    if (pointer != null) _emit(_valueAt(pointer));
  }

  void _handleTapUp(TapUpDetails details) {
    widget.onChangeStart?.call(_latest);
    _emit(_valueAt(details.globalPosition));
    widget.onChangeEnd?.call(_latest);
  }

  @override
  Widget build(BuildContext context) {
    final _AppleSliderMetrics m = _appleSliderMetrics(context);
    // 里面有 LayoutBuilder：固有尺寸由这里回答（对话框会问，BUG-6355）。
    return FushiIntrinsicSize(
      width: _kAppleSliderUnboundedWidth,
      minWidth: m.thumbRadius * 2,
      height: m.height,
      fillsBoundedWidth: true,
      child: widget.fitCrossExtent
          ? LayoutBuilder(
              builder: (BuildContext context, BoxConstraints c) =>
                  _buildSlider(context, _fitAppleSliderMetrics(m, c.maxHeight)),
            )
          : _buildSlider(context, m),
    );
  }

  Widget _buildSlider(BuildContext context, _AppleSliderMetrics m) {
    _metrics = m;
    final FushiAppleColors apple = appleColorsOf(context);
    final bool enabled = widget.onChanged != null;
    // 空量程（min == max）：库会拿 0 做除数，给它一段假量程并挡掉操作。
    final bool degenerate = _range <= 0;
    final int? divisions = (widget.divisions ?? 0) > 0
        ? widget.divisions
        : null;
    final SemanticFormatterCallback? format = widget.semanticFormatterCallback;
    final Color inactive = widget.inactiveColor ?? apple.fill;

    final double? secondary = widget.secondaryTrackValue;
    (double, double)? band;
    if (secondary != null && secondary > _latest) {
      final double a = _visual(_latest);
      final double b = _visual(secondary);
      band = _rtl ? (b, a) : (a, b);
    }
    final bool hasMarks =
        band != null ||
        (divisions != null && widget.showDivisions) ||
        widget.ticks.isNotEmpty;

    final ValueChanged<double>? changed = enabled
        ? (double v) => _emit(_discretize(v))
        : null;
    final String Function(double)? formatter = degenerate
        ? (double _) => format?.call(widget.min) ?? '0%'
        : format;
    // 有次级段时底轨改由下层画：调用方给的底轨色可能不透明，会盖住它。
    final Color rail = band == null ? inactive : const Color(0x00000000);
    Widget slider = !isGlassDesign(context)
        ? FushiSolidSlider(
            key: ObjectKey(widget.focusNode),
            value: degenerate ? 0 : _latest,
            min: degenerate ? 0 : widget.min,
            max: degenerate ? 1 : widget.max,
            divisions: degenerate ? null : divisions,
            onChanged: changed,
            onChangeStart: _handleStart,
            onChangeEnd: (double _) => widget.onChangeEnd?.call(_latest),
            label: widget.semanticLabel,
            semanticFormatterCallback: formatter,
            activeColor: widget.activeColor ?? apple.accent,
            inactiveColor: rail,
            thumbColor: widget.thumbColor ?? Colors.white,
            thumbRadius: m.thumbRadius,
            trackHeight: m.track,
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
          )
        : GlassSlider(
            // 库的焦点节点只在 initState 取一次，换节点时重建。
            key: ObjectKey(widget.focusNode),
            value: degenerate ? 0 : _latest,
            min: degenerate ? 0 : widget.min,
            max: degenerate ? 1 : widget.max,
            divisions: degenerate ? null : divisions,
            onChanged: changed,
            onChangeStart: _handleStart,
            onChangeEnd: (double _) => widget.onChangeEnd?.call(_latest),
            label: widget.semanticLabel,
            semanticFormatterCallback: formatter,
            activeColor: widget.activeColor ?? apple.accent,
            inactiveColor: rail,
            thumbColor: widget.thumbColor ?? Colors.white,
            thumbRadius: m.thumbRadius,
            trackHeight: m.track,
            focusNode: widget.focusNode,
            autofocus: widget.autofocus,
          );
    // 库滑块自身高（圆钮直径 + 16）与控件布局高不同，也可能被紧约束父级撑高：
    // 一律按库的高度居中摆。
    final double sliderHeight = m.thumbRadius * 2 + 16;
    slider = OverflowBox(
      minHeight: sliderHeight,
      maxHeight: sliderHeight,
      child: slider,
    );
    if (degenerate) {
      slider = ExcludeFocus(child: IgnorePointer(child: slider));
    } else if (enabled) {
      slider = Listener(
        onPointerDown: (PointerDownEvent e) => _pointer = e.position,
        onPointerMove: (PointerMoveEvent e) => _pointer = e.position,
        onPointerUp: (PointerUpEvent _) => _pointer = null,
        onPointerCancel: (PointerCancelEvent _) => _pointer = null,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapUp: _handleTapUp,
            child: slider,
          ),
        ),
      );
    }

    return LimitedBox(
      maxWidth: _kAppleSliderUnboundedWidth,
      child: SizedBox(
        height: m.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned.fill(
              child: hasMarks
                  ? CustomPaint(
                      painter: _AppleSliderMarksPainter(
                        inset: m.thumbRadius,
                        trackHeight: m.track,
                        rail: band == null ? null : inactive,
                        band: band,
                        bandColor:
                            widget.secondaryActiveColor ?? apple.tertiaryLabel,
                        divisions: widget.showDivisions ? divisions : null,
                        dotColor: apple.label.withValues(alpha: 0.16),
                        marks: <double>[
                          for (final double f in widget.ticks) _rtl ? 1 - f : f,
                        ],
                        markColor: apple.secondaryLabel,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Positioned.fill(child: slider),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// RangeSlider
// ---------------------------------------------------------------------------

/// [RangeSlider] 的设计系统分派版。玻璃下见 [_GlassRangeSlider]：两枚圆钮各是
/// 一个焦点停靠点，方向键与 [FushiSlider] 同键位。
class FushiRangeSlider extends StatelessWidget {
  // Material 的 RangeSlider 构造器本身不是 const（断言读 values 字段）。
  // ignore: prefer_const_constructors_in_immutables
  FushiRangeSlider({
    super.key,
    required this.values,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.labels,
    this.activeColor,
    this.inactiveColor,
    this.overlayColor,
    this.mouseCursor,
    this.semanticFormatterCallback,
    this.padding,
    this.year2023,
  });

  final RangeValues values;
  final ValueChanged<RangeValues>? onChanged;
  final ValueChanged<RangeValues>? onChangeStart;
  final ValueChanged<RangeValues>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;
  final RangeLabels? labels;
  final Color? activeColor;
  final Color? inactiveColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final WidgetStateProperty<MouseCursor?>? mouseCursor;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final EdgeInsetsGeometry? padding;
  final bool? year2023;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) {
      Widget slider = _GlassRangeSlider(
        values: values,
        onChanged: onChanged,
        onChangeStart: onChangeStart,
        onChangeEnd: onChangeEnd,
        min: min,
        max: max,
        divisions: divisions,
        labels: labels,
        activeColor: activeColor,
        inactiveColor: inactiveColor,
        semanticFormatterCallback: semanticFormatterCallback,
      );
      if (padding != null) slider = Padding(padding: padding!, child: slider);
      return onChanged == null ? _glassDisabled(slider) : slider;
    }
    return RangeSlider(
      values: values,
      onChanged: onChanged,
      onChangeStart: onChangeStart,
      onChangeEnd: onChangeEnd,
      min: min,
      max: max,
      divisions: divisions,
      labels: labels,
      activeColor: activeColor,
      inactiveColor: inactiveColor,
      overlayColor: overlayColor,
      mouseCursor: mouseCursor,
      semanticFormatterCallback: semanticFormatterCallback,
      padding: padding,
      year2023: year2023,
    );
  }
}

/// 区间滑块：`liquid_glass_widgets` 与 `cupertino_ui` 都没有，用两枚
/// [FushiAppleSlider]（[GlassSlider]）叠在同一条底轨上组成。起点那枚的量程是
/// `[min, end]`、终点那枚是 `[start, max]`，各自只占对应的那段宽度，圆钮中心因此
/// 正好落在整条轨的同一刻度上，也天然不会互相越过。底轨与已选段由
/// [_AppleSliderMarksPainter] 画，两枚滑块自己的轨道透明。
class _GlassRangeSlider extends StatefulWidget {
  const _GlassRangeSlider({
    required this.values,
    required this.onChanged,
    required this.onChangeStart,
    required this.onChangeEnd,
    required this.min,
    required this.max,
    required this.divisions,
    required this.labels,
    required this.activeColor,
    required this.inactiveColor,
    required this.semanticFormatterCallback,
  });

  final RangeValues values;
  final ValueChanged<RangeValues>? onChanged;
  final ValueChanged<RangeValues>? onChangeStart;
  final ValueChanged<RangeValues>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;
  final RangeLabels? labels;
  final Color? activeColor;
  final Color? inactiveColor;
  final SemanticFormatterCallback? semanticFormatterCallback;

  @override
  State<_GlassRangeSlider> createState() => _GlassRangeSliderState();
}

class _GlassRangeSliderState extends State<_GlassRangeSlider> {
  late RangeValues _latest = widget.values;

  @override
  void didUpdateWidget(_GlassRangeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    _latest = widget.values;
  }

  double get _range => widget.max - widget.min;

  /// 值在整条轨上的逻辑分数（0 = min）。
  double _fraction(double v) =>
      _range <= 0 ? 0 : ((v - widget.min) / _range).clamp(0.0, 1.0);

  void _emit({double? start, double? end}) {
    // 子量程的吸附有浮点误差，按整条轨的格子再落一次。
    double snap(double v) =>
        _appleDiscretize(v, widget.min, widget.max, widget.divisions);
    final RangeValues next = RangeValues(
      start == null ? _latest.start : math.min(snap(start), _latest.end),
      end == null ? _latest.end : math.max(snap(end), _latest.start),
    );
    if (next == _latest) return;
    setState(() => _latest = next);
    widget.onChanged?.call(next);
  }

  /// 子量程 `[from, to]` 里的格数。
  int? _divisionsIn(double from, double to) {
    final int? divisions = widget.divisions;
    if (divisions == null || divisions <= 0 || _range <= 0) return null;
    return ((to - from) / _range * divisions).round();
  }

  String _semanticValue(double v) =>
      widget.semanticFormatterCallback?.call(v) ??
      '${(_fraction(v) * 100).round()}%';

  Widget _thumb({
    required double value,
    required double from,
    required double to,
    required String? label,
    required ValueChanged<double> onChanged,
  }) {
    return FushiAppleSlider(
      value: value,
      min: from,
      max: to,
      divisions: _divisionsIn(from, to),
      onChanged: onChanged,
      onChangeStart: (double _) => widget.onChangeStart?.call(_latest),
      onChangeEnd: (double _) => widget.onChangeEnd?.call(_latest),
      activeColor: const Color(0x00000000),
      inactiveColor: const Color(0x00000000),
      showDivisions: false,
      semanticLabel: label,
      semanticFormatterCallback: _semanticValue,
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final _AppleSliderMetrics m = _appleSliderMetrics(context);
    final TextDirection direction = Directionality.of(context);
    final bool rtl = direction == TextDirection.rtl;
    final double a = _fraction(_latest.start);
    final double b = _fraction(_latest.end);
    // 里面有 LayoutBuilder：固有尺寸由这里回答（对话框会问，BUG-6355）。
    return FushiIntrinsicSize(
      width: _kAppleSliderUnboundedWidth,
      minWidth: m.thumbRadius * 2,
      height: m.height,
      fillsBoundedWidth: true,
      child: LimitedBox(
        maxWidth: _kAppleSliderUnboundedWidth,
        child: SizedBox(
          height: m.height,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double width = constraints.maxWidth;
              final double usable = math.max(0, width - m.thumbRadius * 2);
              // 点按归离它近的那枚圆钮：以两枚圆钮的中点分左右。
              final double middle = m.thumbRadius + usable * (a + b) / 2;
              final double split = rtl ? width - middle : middle;
              Widget half({
                required bool left,
                required double start,
                required double end,
                required Widget child,
              }) {
                return Positioned.fill(
                  child: ClipRect(
                    clipBehavior: Clip.none,
                    clipper: _RangeHalfHitClipper(split: split, left: left),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        Positioned.directional(
                          textDirection: direction,
                          start: start,
                          end: end,
                          top: 0,
                          bottom: 0,
                          child: child,
                        ),
                      ],
                    ),
                  ),
                );
              }

              return Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _AppleSliderMarksPainter(
                        inset: m.thumbRadius,
                        trackHeight: m.track,
                        rail: widget.inactiveColor ?? apple.fill,
                        band: rtl ? (1 - b, 1 - a) : (a, b),
                        bandColor: widget.activeColor ?? apple.accent,
                        divisions: widget.divisions,
                        dotColor: apple.label.withValues(alpha: 0.16),
                      ),
                    ),
                  ),
                  half(
                    left: !rtl,
                    start: 0,
                    end: usable * (1 - b),
                    child: _thumb(
                      value: _latest.start,
                      from: widget.min,
                      to: _latest.end,
                      label: widget.labels?.start,
                      onChanged: (double v) => _emit(start: v),
                    ),
                  ),
                  half(
                    left: rtl,
                    start: usable * a,
                    end: 0,
                    child: _thumb(
                      value: _latest.end,
                      from: _latest.start,
                      to: widget.max,
                      label: widget.labels?.end,
                      onChanged: (double v) => _emit(end: v),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 区间滑块半边的命中范围（[Clip.none]：只用来分指针，不裁画面）。
class _RangeHalfHitClipper extends CustomClipper<Rect> {
  const _RangeHalfHitClipper({required this.split, required this.left});

  final double split;
  final bool left;

  @override
  Rect getClip(Size size) => left
      ? Rect.fromLTRB(0, 0, split, size.height)
      : Rect.fromLTRB(split, 0, size.width, size.height);

  @override
  bool shouldReclip(_RangeHalfHitClipper oldClipper) =>
      oldClipper.split != split || oldClipper.left != left;
}

// ---------------------------------------------------------------------------
// Checkbox
// ---------------------------------------------------------------------------

/// [Checkbox] 的设计系统分派版。
class FushiCheckbox extends StatelessWidget {
  const FushiCheckbox({
    super.key,
    required this.value,
    this.tristate = false,
    required this.onChanged,
    this.mouseCursor,
    this.activeColor,
    this.fillColor,
    this.checkColor,
    this.focusColor,
    this.hoverColor,
    this.overlayColor,
    this.splashRadius,
    this.materialTapTargetSize,
    this.visualDensity,
    this.focusNode,
    this.autofocus = false,
    this.shape,
    this.side,
    this.isError = false,
    this.semanticLabel,
  });

  final bool? value;
  final bool tristate;
  final ValueChanged<bool?>? onChanged;
  final MouseCursor? mouseCursor;
  final Color? activeColor;
  final WidgetStateProperty<Color?>? fillColor;
  final Color? checkColor;
  final Color? focusColor;
  final Color? hoverColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double? splashRadius;
  final MaterialTapTargetSize? materialTapTargetSize;
  final VisualDensity? visualDensity;
  final FocusNode? focusNode;
  final bool autofocus;
  final OutlinedBorder? shape;
  final BorderSide? side;
  final bool isError;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) {
      final double size = _checkboxSize(context, 1);
      return _AppleTapTarget(
        dimension: _appleToggleTapTarget(
          desktop: _appleDesktopMetrics(context),
          size: size,
        ),
        child: _appleCheckbox(
          context,
          value: value,
          tristate: tristate,
          onChanged: onChanged,
          focusNode: focusNode,
          autofocus: autofocus,
          mouseCursor: mouseCursor,
          activeColor: activeColor,
          fillColor: fillColor,
          checkColor: checkColor,
          isError: isError,
          semanticLabel: semanticLabel,
        ),
      );
    }
    return Checkbox(
      value: value,
      tristate: tristate,
      onChanged: onChanged,
      mouseCursor: mouseCursor,
      activeColor: activeColor,
      fillColor: fillColor,
      checkColor: checkColor,
      focusColor: focusColor,
      hoverColor: hoverColor,
      overlayColor: overlayColor,
      splashRadius: splashRadius,
      materialTapTargetSize: materialTapTargetSize,
      visualDensity: visualDensity,
      focusNode: focusNode,
      autofocus: autofocus,
      shape: shape,
      side: side,
      isError: isError,
      semanticLabel: semanticLabel,
    );
  }
}

/// Material 复选框的切换序：false → true → (tristate ? null : false)，null → false。
bool? _nextCheckboxValue(bool? value, bool tristate) {
  switch (value) {
    case false:
      return true;
    case true:
      return tristate ? null : false;
    case null:
      return false;
  }
}

// ---------------------------------------------------------------------------
// Radio
// ---------------------------------------------------------------------------

/// [Radio] 的设计系统分派版。支持新 [RadioGroup] API 与已弃用的
/// `groupValue` / `onChanged`；登记到组、方向键选择、空格切换与「Tab 只停已选
/// 项」由 [Radio] / [CupertinoRadio] 自己做。
class FushiRadio<T> extends StatelessWidget {
  const FushiRadio({
    super.key,
    required this.value,
    this.groupValue,
    this.onChanged,
    this.mouseCursor,
    this.toggleable = false,
    this.activeColor,
    this.fillColor,
    this.focusColor,
    this.hoverColor,
    this.overlayColor,
    this.splashRadius,
    this.materialTapTargetSize,
    this.visualDensity,
    this.focusNode,
    this.autofocus = false,
    this.enabled,
    this.groupRegistry,
    this.backgroundColor,
    this.side,
    this.innerRadius,
  });

  final T value;
  final T? groupValue;
  final ValueChanged<T?>? onChanged;
  final MouseCursor? mouseCursor;
  final bool toggleable;
  final Color? activeColor;
  final WidgetStateProperty<Color?>? fillColor;
  final Color? focusColor;
  final Color? hoverColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double? splashRadius;
  final MaterialTapTargetSize? materialTapTargetSize;
  final VisualDensity? visualDensity;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? enabled;
  final RadioGroupRegistry<T>? groupRegistry;
  final WidgetStateProperty<Color?>? backgroundColor;
  final BorderSide? side;
  final WidgetStateProperty<double?>? innerRadius;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) return _buildGlass(context);
    return Radio<T>(
      value: value,
      groupValue: groupValue,
      onChanged: onChanged,
      mouseCursor: mouseCursor,
      toggleable: toggleable,
      activeColor: activeColor,
      fillColor: fillColor,
      focusColor: focusColor,
      hoverColor: hoverColor,
      overlayColor: overlayColor,
      splashRadius: splashRadius,
      materialTapTargetSize: materialTapTargetSize,
      visualDensity: visualDensity,
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: enabled,
      groupRegistry: groupRegistry,
      backgroundColor: backgroundColor,
      side: side,
      innerRadius: innerRadius,
    );
  }

  Widget _buildGlass(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool isEnabled =
        enabled ??
        (onChanged != null ||
            groupRegistry != null ||
            RadioGroup.maybeOf<T>(context) != null);
    final Color tint =
        fillColor?.resolve(_kSelectedStates) ?? activeColor ?? apple.accent;
    final double size = _appleToggleSize(context, 1);
    return _AppleTapTarget(
      dimension: _appleToggleTapTarget(
        desktop: _appleDesktopMetrics(context),
        size: size,
      ),
      child: SizedBox.square(
        dimension: size * _kCupertinoRadioBox / _kCupertinoRadioDiameter,
        child: FittedBox(
          child: CupertinoRadio<T>(
            value: value,
            groupValue: groupValue,
            onChanged: onChanged,
            groupRegistry: groupRegistry,
            enabled: enabled,
            toggleable: toggleable,
            mouseCursor:
                mouseCursor ??
                (isEnabled
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic),
            activeColor: tint,
            fillColor: isEnabled ? appleOnAccent(tint) : null,
            focusColor: apple.accent.withValues(alpha: 0.6),
            focusNode: focusNode,
            autofocus: autofocus,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 列表行变体共用的玻璃行
// ---------------------------------------------------------------------------

/// 玻璃下的「选择类列表行」：iOS 设置行（行高 44 起、label 色标题、
/// secondaryLabel 副标题，实色内容层，不是玻璃），[GlassListTile] 排版，整行是
/// 一个焦点停靠点（Enter / 手柄 A → ActivateIntent → [onTap]），行内 [control]
/// 只做展示。
class _GlassToggleTile extends StatefulWidget {
  const _GlassToggleTile({
    required this.focusNode,
    required this.autofocus,
    required this.enabled,
    required this.onTap,
    required this.onFocusChange,
    required this.title,
    required this.subtitle,
    required this.secondary,
    required this.control,
    required this.controlLeading,
    required this.selected,
    required this.tileColor,
    required this.selectedTileColor,
    required this.hoverColor,
    required this.contentPadding,
    required this.dense,
    required this.isThreeLine,
    required this.shape,
    required this.mouseCursor,
    required this.enableFeedback,
    required this.horizontalTitleGap,
    required this.minTileHeight,
    this.checked,
    this.mixed = false,
    this.toggled,
    this.inMutuallyExclusiveGroup = false,
  });

  final FocusNode? focusNode;
  final bool autofocus;
  final bool enabled;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onFocusChange;
  final Widget? title;
  final Widget? subtitle;
  final Widget? secondary;
  final Widget control;
  final bool controlLeading;
  final bool selected;
  final Color? tileColor;
  final Color? selectedTileColor;
  final Color? hoverColor;
  final EdgeInsetsGeometry? contentPadding;
  final bool? dense;
  final bool? isThreeLine;
  final ShapeBorder? shape;
  final MouseCursor? mouseCursor;
  final bool? enableFeedback;
  final double? horizontalTitleGap;
  final double? minTileHeight;
  final bool? checked;
  final bool mixed;
  final bool? toggled;
  final bool inMutuallyExclusiveGroup;

  @override
  State<_GlassToggleTile> createState() => _GlassToggleTileState();
}

class _GlassToggleTileState extends State<_GlassToggleTile> {
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;

  late final Map<Type, Action<Intent>> _actions = <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (ActivateIntent intent) {
        _activate();
        return null;
      },
    ),
  };

  void _activate() {
    if (!widget.enabled) return;
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final TextTheme tt = theme.textTheme;
    final bool enabled = widget.enabled;
    final bool dense = widget.dense ?? false;
    // iOS 行的选中态不染标题（选中由行尾对勾 / 开关表达），禁用整行变灰。
    final Color titleColor = enabled ? apple.label : apple.tertiaryLabel;
    final Color subtitleColor = enabled
        ? apple.secondaryLabel
        : apple.tertiaryLabel;

    final Widget? leading = widget.controlLeading
        ? widget.control
        : widget.secondary;
    final Widget? trailing = widget.controlLeading
        ? widget.secondary
        : widget.control;

    Widget body = GlassListTile(
      title: widget.title ?? const SizedBox.shrink(),
      subtitle: widget.subtitle,
      trailing: trailing,
      contentPadding: EdgeInsets.zero,
      titleStyle:
          (dense ? tt.bodyMedium : tt.bodyLarge)?.copyWith(color: titleColor) ??
          TextStyle(color: titleColor),
      subtitleStyle: (tt.bodyMedium ?? const TextStyle()).copyWith(
        fontSize: 13,
        color: subtitleColor,
      ),
    );
    if (leading != null) {
      body = Row(
        children: <Widget>[
          IconTheme.merge(
            data: IconThemeData(color: subtitleColor),
            child: leading,
          ),
          SizedBox(width: widget.horizontalTitleGap ?? 12),
          Expanded(child: body),
        ],
      );
    }
    // iOS 行高：单行 44，带副标题 58，三行 76。
    final double minHeight =
        widget.minTileHeight ??
        (dense || widget.subtitle == null
            ? 44
            : ((widget.isThreeLine ?? false) ? 76 : 58));
    body = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding:
            widget.contentPadding ??
            const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        // heightFactor: 1 = 行高取内容高（再由上面的 minHeight 托底）。不写时
        // Align 在有界高度下会撑满上限：行直接当对话框 content 时会把整个
        // 对话框拉到窗口高（BUG-5892）；宽度照旧撑满（行要占满整宽）。
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          heightFactor: 1,
          child: body,
        ),
      ),
    );

    final Color base =
        (widget.selected ? widget.selectedTileColor : widget.tileColor) ??
        Colors.transparent;
    final bool highlight = enabled && (_pressed || _hovered || _focused);
    // 按下 / 悬停 / 焦点是 iOS 行高亮的中性灰（systemFill），不是 MD3 的
    // onSurface 叠层。
    final Color overlay = widget.hoverColor ?? apple.tertiaryFill;
    final Color fill = highlight ? Color.alphaBlend(overlay, base) : base;
    final BorderSide ring = _focused
        ? BorderSide(color: apple.accent, width: 2)
        : BorderSide.none;
    final ShapeBorder shape = switch (widget.shape) {
      final OutlinedBorder outlined => outlined.copyWith(side: ring),
      final ShapeBorder other when !_focused => other,
      _ => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: ring,
      ),
    };

    final Widget decorated = AnimatedContainer(
      duration: _pressed
          ? Duration.zero
          : fushiMotionDuration(context, Durations.short3),
      curve: Curves.easeOutCubic,
      decoration: ShapeDecoration(color: fill, shape: shape),
      child: body,
    );

    return MergeSemantics(
      child: Semantics(
        enabled: enabled,
        checked: widget.checked,
        mixed: widget.mixed ? true : null,
        toggled: widget.toggled,
        inMutuallyExclusiveGroup: widget.inMutuallyExclusiveGroup ? true : null,
        selected: widget.selected ? true : null,
        onTap: enabled && widget.onTap != null ? _activate : null,
        child: FocusableActionDetector(
          enabled: enabled,
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          actions: _actions,
          mouseCursor: enabled
              ? (widget.mouseCursor ?? SystemMouseCursors.click)
              : SystemMouseCursors.basic,
          onFocusChange: widget.onFocusChange,
          onShowFocusHighlight: (bool v) => setState(() => _focused = v),
          onShowHoverHighlight: (bool v) => setState(() => _hovered = v),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
            onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
            onTapCancel: enabled
                ? () => setState(() => _pressed = false)
                : null,
            onTap: enabled && widget.onTap != null
                ? () {
                    if (widget.enableFeedback ?? true) {
                      Feedback.forTap(context);
                    }
                    _activate();
                  }
                : null,
            child: decorated,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// CheckboxListTile
// ---------------------------------------------------------------------------

/// [CheckboxListTile] 的设计系统分派版。
class FushiCheckboxListTile extends StatelessWidget {
  const FushiCheckboxListTile({
    super.key,
    required this.value,
    required this.onChanged,
    this.mouseCursor,
    this.activeColor,
    this.fillColor,
    this.checkColor,
    this.hoverColor,
    this.overlayColor,
    this.splashRadius,
    this.materialTapTargetSize,
    this.visualDensity,
    this.focusNode,
    this.statesController,
    this.autofocus = false,
    this.shape,
    this.side,
    this.isError = false,
    this.enabled,
    this.tileColor,
    this.title,
    this.subtitle,
    this.isThreeLine,
    this.dense,
    this.secondary,
    this.selected = false,
    this.controlAffinity,
    this.contentPadding,
    this.tristate = false,
    this.checkboxShape,
    this.selectedTileColor,
    this.onFocusChange,
    this.enableFeedback,
    this.horizontalTitleGap,
    this.minVerticalPadding,
    this.minLeadingWidth,
    this.minTileHeight,
    this.checkboxSemanticLabel,
    this.checkboxScaleFactor = 1.0,
    this.titleAlignment,
    this.internalAddSemanticForOnTap = false,
  });

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final MouseCursor? mouseCursor;
  final Color? activeColor;
  final WidgetStateProperty<Color?>? fillColor;
  final Color? checkColor;
  final Color? hoverColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double? splashRadius;
  final MaterialTapTargetSize? materialTapTargetSize;
  final VisualDensity? visualDensity;
  final FocusNode? focusNode;
  final WidgetStatesController? statesController;
  final bool autofocus;
  final ShapeBorder? shape;
  final BorderSide? side;
  final bool isError;
  final bool? enabled;
  final Color? tileColor;
  final Widget? title;
  final Widget? subtitle;
  final bool? isThreeLine;
  final bool? dense;
  final Widget? secondary;
  final bool selected;
  final ListTileControlAffinity? controlAffinity;
  final EdgeInsetsGeometry? contentPadding;
  final bool tristate;
  final OutlinedBorder? checkboxShape;
  final Color? selectedTileColor;
  final ValueChanged<bool>? onFocusChange;
  final bool? enableFeedback;
  final double? horizontalTitleGap;
  final double? minVerticalPadding;
  final double? minLeadingWidth;
  final double? minTileHeight;
  final String? checkboxSemanticLabel;
  final double checkboxScaleFactor;
  final ListTileTitleAlignment? titleAlignment;
  final bool internalAddSemanticForOnTap;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) return _buildGlass(context);
    return CheckboxListTile(
      value: value,
      onChanged: onChanged,
      mouseCursor: mouseCursor,
      activeColor: activeColor,
      fillColor: fillColor,
      checkColor: checkColor,
      hoverColor: hoverColor,
      overlayColor: overlayColor,
      splashRadius: splashRadius,
      materialTapTargetSize: materialTapTargetSize,
      visualDensity: visualDensity,
      focusNode: focusNode,
      statesController: statesController,
      autofocus: autofocus,
      shape: shape,
      side: side,
      isError: isError,
      enabled: enabled,
      tileColor: tileColor,
      title: title,
      subtitle: subtitle,
      isThreeLine: isThreeLine,
      dense: dense,
      secondary: secondary,
      selected: selected,
      controlAffinity: controlAffinity,
      contentPadding: contentPadding,
      tristate: tristate,
      checkboxShape: checkboxShape,
      selectedTileColor: selectedTileColor,
      onFocusChange: onFocusChange,
      enableFeedback: enableFeedback,
      horizontalTitleGap: horizontalTitleGap,
      minVerticalPadding: minVerticalPadding,
      minLeadingWidth: minLeadingWidth,
      minTileHeight: minTileHeight,
      checkboxSemanticLabel: checkboxSemanticLabel,
      checkboxScaleFactor: checkboxScaleFactor,
      titleAlignment: titleAlignment,
      internalAddSemanticForOnTap: internalAddSemanticForOnTap,
    );
  }

  Widget _buildGlass(BuildContext context) {
    final ValueChanged<bool?>? changed = onChanged;
    final bool isEnabled = (enabled ?? true) && changed != null;
    final ListTileControlAffinity affinity =
        controlAffinity ??
        ListTileTheme.of(context).controlAffinity ??
        ListTileControlAffinity.platform;
    return _GlassToggleTile(
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: isEnabled,
      onTap: changed == null
          ? null
          : () => changed(_nextCheckboxValue(value, tristate)),
      onFocusChange: onFocusChange,
      title: title,
      subtitle: subtitle,
      secondary: secondary,
      control: _appleToggleDisplay(
        _appleCheckbox(
          context,
          value: value,
          onChanged: isEnabled ? (bool? _) {} : null,
          activeColor: activeColor,
          fillColor: fillColor,
          checkColor: checkColor,
          isError: isError,
          scale: checkboxScaleFactor,
        ),
      ),
      // macOS 复选框在文字前（调用方显式要求行尾时才放行尾）；iOS 按调用方
      // 显式要求，默认行尾。
      controlLeading: _appleDesktopMetrics(context)
          ? affinity != ListTileControlAffinity.trailing
          : affinity == ListTileControlAffinity.leading,
      selected: selected,
      tileColor: tileColor,
      selectedTileColor: selectedTileColor,
      hoverColor: hoverColor,
      contentPadding: contentPadding,
      dense: dense,
      isThreeLine: isThreeLine,
      shape: shape,
      mouseCursor: mouseCursor,
      enableFeedback: enableFeedback,
      horizontalTitleGap: horizontalTitleGap,
      minTileHeight: minTileHeight,
      checked: value ?? false,
      mixed: value == null,
    );
  }
}

// ---------------------------------------------------------------------------
// RadioListTile
// ---------------------------------------------------------------------------

/// [RadioListTile] 的设计系统分派版。
class FushiRadioListTile<T> extends StatefulWidget {
  const FushiRadioListTile({
    super.key,
    required this.value,
    this.groupValue,
    this.onChanged,
    this.mouseCursor,
    this.toggleable = false,
    this.activeColor,
    this.fillColor,
    this.hoverColor,
    this.overlayColor,
    this.splashRadius,
    this.materialTapTargetSize,
    this.title,
    this.subtitle,
    this.isThreeLine,
    this.dense,
    this.secondary,
    this.selected = false,
    this.controlAffinity,
    this.autofocus = false,
    this.contentPadding,
    this.shape,
    this.tileColor,
    this.selectedTileColor,
    this.visualDensity,
    this.focusNode,
    this.statesController,
    this.onFocusChange,
    this.enableFeedback,
    this.horizontalTitleGap,
    this.minVerticalPadding,
    this.minLeadingWidth,
    this.minTileHeight,
    this.radioScaleFactor = 1.0,
    this.titleAlignment,
    this.enabled,
    this.internalAddSemanticForOnTap = false,
    this.radioBackgroundColor,
    this.radioSide,
    this.radioInnerRadius,
  });

  final T value;
  final T? groupValue;
  final ValueChanged<T?>? onChanged;
  final MouseCursor? mouseCursor;
  final bool toggleable;
  final Color? activeColor;
  final WidgetStateProperty<Color?>? fillColor;
  final Color? hoverColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double? splashRadius;
  final MaterialTapTargetSize? materialTapTargetSize;
  final Widget? title;
  final Widget? subtitle;
  final bool? isThreeLine;
  final bool? dense;
  final Widget? secondary;
  final bool selected;
  final ListTileControlAffinity? controlAffinity;
  final bool autofocus;
  final EdgeInsetsGeometry? contentPadding;
  final ShapeBorder? shape;
  final Color? tileColor;
  final Color? selectedTileColor;
  final VisualDensity? visualDensity;
  final FocusNode? focusNode;
  final WidgetStatesController? statesController;
  final ValueChanged<bool>? onFocusChange;
  final bool? enableFeedback;
  final double? horizontalTitleGap;
  final double? minVerticalPadding;
  final double? minLeadingWidth;
  final double? minTileHeight;
  final double radioScaleFactor;
  final ListTileTitleAlignment? titleAlignment;
  final bool? enabled;
  final bool internalAddSemanticForOnTap;
  final WidgetStateProperty<Color?>? radioBackgroundColor;
  final BorderSide? radioSide;
  final WidgetStateProperty<double?>? radioInnerRadius;

  @override
  State<FushiRadioListTile<T>> createState() => _FushiRadioListTileState<T>();
}

class _FushiRadioListTileState<T> extends State<FushiRadioListTile<T>>
    with RadioClient<T> {
  FocusNode? _internalFocusNode;

  @override
  FocusNode get focusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  @override
  T get radioValue => widget.value;

  @override
  bool get tristate => widget.toggleable;

  // 在 didChangeDependencies 里缓存：RadioGroup 会在按键处理（build 之外）里
  // 读 [enabled]，那里不能再做继承查找。
  RadioGroupRegistry<T>? _group;

  @override
  bool get enabled =>
      widget.enabled ?? (widget.onChanged != null || _group != null);

  T? get _groupValue => _group?.groupValue ?? widget.groupValue;

  bool get _checked => widget.value == _groupValue;

  // 只在玻璃下登记：MD3 下由 RadioListTile 自己登记，重复登记会让 RadioGroup 的
  // 「组内只有一个选中项」调试断言误报。
  void _syncRegistry() {
    registry = usesAppleControls(context) ? _group : null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _group = RadioGroup.maybeOf<T>(context);
    _syncRegistry();
  }

  @override
  void didUpdateWidget(FushiRadioListTile<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncRegistry();
  }

  @override
  void dispose() {
    registry = null;
    _internalFocusNode?.dispose();
    super.dispose();
  }

  // 与 RadioListTile._handleListTileTap 同语义：已选且不可取消则不动；
  // 组与 onChanged 都在时两边都通知。
  void _handleTap() {
    if (!widget.toggleable && _checked) return;
    final T? next = _checked ? null : widget.value;
    _group?.onChanged(next);
    widget.onChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) return _buildGlass(context);
    return RadioListTile<T>(
      value: widget.value,
      groupValue: widget.groupValue,
      onChanged: widget.onChanged,
      mouseCursor: widget.mouseCursor,
      toggleable: widget.toggleable,
      activeColor: widget.activeColor,
      fillColor: widget.fillColor,
      hoverColor: widget.hoverColor,
      overlayColor: widget.overlayColor,
      splashRadius: widget.splashRadius,
      materialTapTargetSize: widget.materialTapTargetSize,
      title: widget.title,
      subtitle: widget.subtitle,
      isThreeLine: widget.isThreeLine,
      dense: widget.dense,
      secondary: widget.secondary,
      selected: widget.selected,
      controlAffinity: widget.controlAffinity,
      autofocus: widget.autofocus,
      contentPadding: widget.contentPadding,
      shape: widget.shape,
      tileColor: widget.tileColor,
      selectedTileColor: widget.selectedTileColor,
      visualDensity: widget.visualDensity,
      focusNode: widget.focusNode,
      statesController: widget.statesController,
      onFocusChange: widget.onFocusChange,
      enableFeedback: widget.enableFeedback,
      horizontalTitleGap: widget.horizontalTitleGap,
      minVerticalPadding: widget.minVerticalPadding,
      minLeadingWidth: widget.minLeadingWidth,
      minTileHeight: widget.minTileHeight,
      radioScaleFactor: widget.radioScaleFactor,
      titleAlignment: widget.titleAlignment,
      enabled: widget.enabled,
      internalAddSemanticForOnTap: widget.internalAddSemanticForOnTap,
      radioBackgroundColor: widget.radioBackgroundColor,
      radioSide: widget.radioSide,
      radioInnerRadius: widget.radioInnerRadius,
    );
  }

  Widget _buildGlass(BuildContext context) {
    final bool isEnabled = enabled;
    final bool checked = _checked;
    final bool desktop = _appleDesktopMetrics(context);
    final ListTileControlAffinity affinity =
        widget.controlAffinity ??
        ListTileTheme.of(context).controlAffinity ??
        ListTileControlAffinity.platform;
    return _GlassToggleTile(
      focusNode: focusNode,
      autofocus: widget.autofocus,
      enabled: isEnabled,
      onTap: _handleTap,
      onFocusChange: widget.onFocusChange,
      title: widget.title,
      subtitle: widget.subtitle,
      secondary: widget.secondary,
      control: _appleRadioDisplay(
        context,
        checked: checked,
        enabled: isEnabled,
        color:
            widget.fillColor?.resolve(
              checked ? _kSelectedStates : _kNoStates,
            ) ??
            widget.activeColor,
        scale: widget.radioScaleFactor,
      ),
      // macOS 单选组的圆钮在行首（调用方显式要求行尾时才放行尾）；iOS 单选
      // 列表行首不放控件，选中行行尾一个强调色对勾。
      controlLeading: desktop && affinity != ListTileControlAffinity.trailing,
      selected: widget.selected,
      tileColor: widget.tileColor,
      selectedTileColor: widget.selectedTileColor,
      hoverColor: widget.hoverColor,
      contentPadding: widget.contentPadding,
      dense: widget.dense,
      isThreeLine: widget.isThreeLine,
      shape: widget.shape,
      mouseCursor: widget.mouseCursor,
      enableFeedback: widget.enableFeedback,
      horizontalTitleGap: widget.horizontalTitleGap,
      minTileHeight: widget.minTileHeight,
      checked: checked,
      inMutuallyExclusiveGroup: true,
    );
  }
}

// ---------------------------------------------------------------------------
// SwitchListTile
// ---------------------------------------------------------------------------

/// [SwitchListTile] 的设计系统分派版。
class FushiSwitchListTile extends StatelessWidget {
  const FushiSwitchListTile({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeColor,
    this.activeThumbColor,
    this.activeTrackColor,
    this.inactiveThumbColor,
    this.inactiveTrackColor,
    this.activeThumbImage,
    this.onActiveThumbImageError,
    this.inactiveThumbImage,
    this.onInactiveThumbImageError,
    this.thumbColor,
    this.trackColor,
    this.trackOutlineColor,
    this.thumbIcon,
    this.materialTapTargetSize,
    this.dragStartBehavior = DragStartBehavior.start,
    this.mouseCursor,
    this.overlayColor,
    this.splashRadius,
    this.focusNode,
    this.statesController,
    this.onFocusChange,
    this.autofocus = false,
    this.tileColor,
    this.title,
    this.subtitle,
    this.isThreeLine,
    this.dense,
    this.contentPadding,
    this.secondary,
    this.selected = false,
    this.controlAffinity,
    this.shape,
    this.selectedTileColor,
    this.visualDensity,
    this.enableFeedback,
    this.horizontalTitleGap,
    this.minVerticalPadding,
    this.minLeadingWidth,
    this.minTileHeight,
    this.hoverColor,
    this.internalAddSemanticForOnTap = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeColor;
  final Color? activeThumbColor;
  final Color? activeTrackColor;
  final Color? inactiveThumbColor;
  final Color? inactiveTrackColor;
  final ImageProvider? activeThumbImage;
  final ImageErrorListener? onActiveThumbImageError;
  final ImageProvider? inactiveThumbImage;
  final ImageErrorListener? onInactiveThumbImageError;
  final WidgetStateProperty<Color?>? thumbColor;
  final WidgetStateProperty<Color?>? trackColor;
  final WidgetStateProperty<Color?>? trackOutlineColor;
  final WidgetStateProperty<Icon?>? thumbIcon;
  final MaterialTapTargetSize? materialTapTargetSize;
  final DragStartBehavior dragStartBehavior;
  final MouseCursor? mouseCursor;
  final WidgetStateProperty<Color?>? overlayColor;
  final double? splashRadius;
  final FocusNode? focusNode;
  final WidgetStatesController? statesController;
  final ValueChanged<bool>? onFocusChange;
  final bool autofocus;
  final Color? tileColor;
  final Widget? title;
  final Widget? subtitle;
  final bool? isThreeLine;
  final bool? dense;
  final EdgeInsetsGeometry? contentPadding;
  final Widget? secondary;
  final bool selected;
  final ListTileControlAffinity? controlAffinity;
  final ShapeBorder? shape;
  final Color? selectedTileColor;
  final VisualDensity? visualDensity;
  final bool? enableFeedback;
  final double? horizontalTitleGap;
  final double? minVerticalPadding;
  final double? minLeadingWidth;
  final double? minTileHeight;
  final Color? hoverColor;
  final bool internalAddSemanticForOnTap;

  @override
  Widget build(BuildContext context) {
    if (usesAppleControls(context)) return _buildGlass(context);
    return SwitchListTile(
      value: value,
      onChanged: onChanged,
      activeColor: activeColor,
      activeThumbColor: activeThumbColor,
      activeTrackColor: activeTrackColor,
      inactiveThumbColor: inactiveThumbColor,
      inactiveTrackColor: inactiveTrackColor,
      activeThumbImage: activeThumbImage,
      onActiveThumbImageError: onActiveThumbImageError,
      inactiveThumbImage: inactiveThumbImage,
      onInactiveThumbImageError: onInactiveThumbImageError,
      thumbColor: thumbColor,
      trackColor: trackColor,
      trackOutlineColor: trackOutlineColor,
      thumbIcon: thumbIcon ?? _md3SwitchThumbIcon(context),
      materialTapTargetSize: materialTapTargetSize,
      dragStartBehavior: dragStartBehavior,
      mouseCursor: mouseCursor,
      overlayColor: overlayColor,
      splashRadius: splashRadius,
      focusNode: focusNode,
      statesController: statesController,
      onFocusChange: onFocusChange,
      autofocus: autofocus,
      tileColor: tileColor,
      title: title,
      subtitle: subtitle,
      isThreeLine: isThreeLine,
      dense: dense,
      contentPadding: contentPadding,
      secondary: secondary,
      selected: selected,
      controlAffinity: controlAffinity,
      shape: shape,
      selectedTileColor: selectedTileColor,
      visualDensity: visualDensity,
      enableFeedback: enableFeedback,
      horizontalTitleGap: horizontalTitleGap,
      minVerticalPadding: minVerticalPadding,
      minLeadingWidth: minLeadingWidth,
      minTileHeight: minTileHeight,
      hoverColor: hoverColor,
      internalAddSemanticForOnTap: internalAddSemanticForOnTap,
    );
  }

  Widget _buildGlass(BuildContext context) {
    final ValueChanged<bool>? changed = onChanged;
    final bool isEnabled = changed != null;
    final ListTileControlAffinity affinity =
        controlAffinity ??
        ListTileTheme.of(context).controlAffinity ??
        ListTileControlAffinity.platform;
    // 行内开关纯展示：焦点、手势、语义（toggled）都由整行承担，开关自己的
    // 语义节点排除掉，免得与行的 MergeSemantics 合出矛盾的 enabled 标志。
    Widget control = ExcludeFocus(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _glassSwitchVisual(
            context,
            value: value,
            onChanged: null,
            activeThumbColor: activeThumbColor,
            activeTrackColor: activeTrackColor,
            inactiveThumbColor: inactiveThumbColor,
            inactiveTrackColor: inactiveTrackColor,
            thumbColor: thumbColor,
            trackColor: trackColor,
          ),
        ),
      ),
    );
    if (!isEnabled) control = Opacity(opacity: 0.38, child: control);
    return _GlassToggleTile(
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: isEnabled,
      onTap: changed == null ? null : () => changed(!value),
      onFocusChange: onFocusChange,
      title: title,
      subtitle: subtitle,
      secondary: secondary,
      control: control,
      controlLeading: affinity == ListTileControlAffinity.leading,
      selected: selected,
      tileColor: tileColor,
      selectedTileColor: selectedTileColor,
      hoverColor: hoverColor,
      contentPadding: contentPadding,
      dense: dense,
      isThreeLine: isThreeLine,
      shape: shape,
      mouseCursor: mouseCursor,
      enableFeedback: enableFeedback,
      horizontalTitleGap: horizontalTitleGap,
      minTileHeight: minTileHeight,
      toggled: value,
    );
  }
}

// ---------------------------------------------------------------------------
// SegmentedButton
// ---------------------------------------------------------------------------

/// [SegmentedButton] 的设计系统分派版。
///
/// 玻璃下：单选且每段 label 为 null 或纯文本 [Text] 时用
/// [FushiAppleSegmentedControl]（库 [GlassSegmentedControl]，横竖排都行）；其余
/// 情形（多选、允许空选、富文本 label）是一排库 [GlassToggle.button]。
class FushiSegmentedButton<T> extends StatefulWidget {
  const FushiSegmentedButton({
    super.key,
    required this.segments,
    required this.selected,
    this.onSelectionChanged,
    this.multiSelectionEnabled = false,
    this.emptySelectionAllowed = false,
    this.expandedInsets,
    this.style,
    this.showSelectedIcon = true,
    this.selectedIcon,
    this.direction = Axis.horizontal,
    this.notifyReselect = false,
  });

  final List<ButtonSegment<T>> segments;
  final Set<T> selected;
  final void Function(Set<T>)? onSelectionChanged;
  final bool multiSelectionEnabled;
  final bool emptySelectionAllowed;

  /// true = 单选下点已选中的那一段也照常回调 [onSelectionChanged]（集合不变，
  /// 仍是那一段）：宿主的选中值只是视觉锚点、不是当前所在视图时用（库页壳停在
  /// 导入页时高亮「我的」组，BUG-4706）。默认 false，与 [SegmentedButton] 同语义：
  /// 点已选段不回调。多选 / 允许空选下不生效（点已选段有自己的切换语义）。
  final bool notifyReselect;
  final EdgeInsets? expandedInsets;
  final ButtonStyle? style;
  final bool showSelectedIcon;
  final Widget? selectedIcon;
  final Axis direction;

  /// 转发 [SegmentedButton.styleFrom]（调用点改类名后仍能编译）。
  static ButtonStyle styleFrom({
    Color? foregroundColor,
    Color? backgroundColor,
    Color? selectedForegroundColor,
    Color? selectedBackgroundColor,
    Color? disabledForegroundColor,
    Color? disabledBackgroundColor,
    Color? shadowColor,
    Color? surfaceTintColor,
    Color? iconColor,
    double? iconSize,
    Color? disabledIconColor,
    Color? overlayColor,
    double? elevation,
    TextStyle? textStyle,
    EdgeInsetsGeometry? padding,
    Size? minimumSize,
    Size? fixedSize,
    Size? maximumSize,
    BorderSide? side,
    OutlinedBorder? shape,
    MouseCursor? enabledMouseCursor,
    MouseCursor? disabledMouseCursor,
    VisualDensity? visualDensity,
    MaterialTapTargetSize? tapTargetSize,
    Duration? animationDuration,
    bool? enableFeedback,
    AlignmentGeometry? alignment,
    InteractiveInkFeatureFactory? splashFactory,
  }) {
    return SegmentedButton.styleFrom(
      foregroundColor: foregroundColor,
      backgroundColor: backgroundColor,
      selectedForegroundColor: selectedForegroundColor,
      selectedBackgroundColor: selectedBackgroundColor,
      disabledForegroundColor: disabledForegroundColor,
      disabledBackgroundColor: disabledBackgroundColor,
      shadowColor: shadowColor,
      surfaceTintColor: surfaceTintColor,
      iconColor: iconColor,
      iconSize: iconSize,
      disabledIconColor: disabledIconColor,
      overlayColor: overlayColor,
      elevation: elevation,
      textStyle: textStyle,
      padding: padding,
      minimumSize: minimumSize,
      fixedSize: fixedSize,
      maximumSize: maximumSize,
      side: side,
      shape: shape,
      enabledMouseCursor: enabledMouseCursor,
      disabledMouseCursor: disabledMouseCursor,
      visualDensity: visualDensity,
      tapTargetSize: tapTargetSize,
      animationDuration: animationDuration,
      enableFeedback: enableFeedback,
      alignment: alignment,
      splashFactory: splashFactory,
    );
  }

  @override
  State<FushiSegmentedButton<T>> createState() =>
      _FushiSegmentedButtonState<T>();
}

class _FushiSegmentedButtonState<T> extends State<FushiSegmentedButton<T>> {
  // 父级异步重建（例如先写偏好再 setState）之前同一次点击可能再通知一次
  // （分段的 tap 与拖动结束都会选），这里吞掉重复通知。
  Set<T>? _pendingSelection;

  @override
  void didUpdateWidget(FushiSegmentedButton<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pendingSelection = null;
  }

  bool get _enabled => widget.onSelectionChanged != null;

  /// 与 [SegmentedButtonState] 的按下逻辑同语义。
  void _handlePressed(T segmentValue) {
    final void Function(Set<T>)? notify = widget.onSelectionChanged;
    if (notify == null) return;
    final Set<T> current = _pendingSelection ?? widget.selected;
    final bool onlySelectedSegment =
        current.length == 1 && current.contains(segmentValue);
    if (widget.notifyReselect &&
        onlySelectedSegment &&
        !widget.multiSelectionEnabled &&
        !widget.emptySelectionAllowed) {
      notify(<T>{segmentValue});
      return;
    }
    final bool validChange =
        widget.emptySelectionAllowed || !onlySelectedSegment;
    if (!validChange) return;
    final bool toggle =
        widget.multiSelectionEnabled ||
        (widget.emptySelectionAllowed && onlySelectedSegment);
    final Set<T> pressed = <T>{segmentValue};
    final Set<T> updated = toggle
        ? (current.contains(segmentValue)
              ? current.difference(pressed)
              : current.union(pressed))
        : pressed;
    if (setEquals(updated, current)) return;
    _pendingSelection = updated;
    notify(updated);
  }

  /// 能否用 [FushiAppleSegmentedControl] 表达（否则退回一排
  /// [GlassToggle.button]）：库分段必须恰好选中一段，段内容只收纯文字 / 图标。
  bool get _fitsSegmentedControl {
    if (widget.multiSelectionEnabled || widget.emptySelectionAllowed) {
      return false;
    }
    // 库的竖排只有等分形态，段数 2–6（横排放不下时能滚，不限段数）。
    if (widget.direction == Axis.vertical &&
        (widget.segments.length < 2 || widget.segments.length > 6)) {
      return false;
    }
    if (widget.selected.length != 1) return false;
    if (!widget.segments.any(
      (ButtonSegment<T> s) => widget.selected.contains(s.value),
    )) {
      return false;
    }
    for (final ButtonSegment<T> s in widget.segments) {
      final Widget? label = s.label;
      if (label != null && (label is! Text || label.data == null)) {
        return false;
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    if (!usesAppleControls(context)) {
      // MD3 与墨水屏都是 M3 Expressive 连接式按钮组：段宽走共用的
      // [fushiSegmentWidths]（BUG-4205：墨水屏以前退回原生 SegmentedButton，
      // 各段等宽、放不下整体缩窄，最长段先被截断）。主题 segmentedButtonTheme
      // 里为墨水屏调的反色填充由连接式组照用，段边界由组补 outline 描边。
      return FushiConnectedButtonGroup<T>(
        segments: widget.segments,
        selected: widget.selected,
        onSelectionChanged: widget.onSelectionChanged,
        multiSelectionEnabled: widget.multiSelectionEnabled,
        emptySelectionAllowed: widget.emptySelectionAllowed,
        expandedInsets: widget.expandedInsets,
        style: widget.style,
        showSelectedIcon: widget.showSelectedIcon,
        selectedIcon: widget.selectedIcon,
        direction: widget.direction,
        notifyReselect: widget.notifyReselect,
      );
    }
    // 禁用态（不可聚焦、不响应、变淡）由库控件自己做。
    return _fitsSegmentedControl
        ? _buildSegmentedControl(context)
        : _buildToggleRow(context);
  }

  /// 外层横向滚动区的视口宽；null = 不在横向滚动区里，或视口还没布局过（首帧，
  /// 布局完补一次重建）。
  double? _hostViewportWidth(BuildContext context) {
    final ScrollableState? host = Scrollable.maybeOf(
      context,
      axis: Axis.horizontal,
    );
    if (host == null) return null;
    final ScrollPosition position = host.position;
    if (position.hasViewportDimension) return position.viewportDimension;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    return null;
  }

  Widget _buildSegmentedControl(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    // 判据与 [FushiAppleMetrics] 同一个：桌面宽窗 macOS 27（高 24、13 号），
    // 触屏与桌面窄窗 iOS 27（高 36、15 号）。
    final bool compact = fushiControlsUseMacMetrics(context);
    final double macScale = fushiAppleMacScale(context);
    final TextStyle base = (theme.textTheme.labelLarge ?? const TextStyle())
        .copyWith(fontSize: compact ? 13 * macScale : 15, letterSpacing: -0.1);
    // iOS 27 `UISegmentedControl`：选中段 semibold、未选段 regular，都是 label
    // 色（不着强调色）。
    // Fushi 设计同样不着强调色（滑块见 [fushiSolidSegmentThumbColor]）。
    final TextStyle selectedStyle = base.copyWith(
      color: isGlassDesign(context) ? apple.label : theme.colorScheme.onSurface,
      fontWeight: FontWeight.w600,
    );
    final TextStyle unselectedStyle = base.copyWith(
      color: apple.label,
      fontWeight: FontWeight.w400,
    );
    final List<ButtonSegment<T>> segments = widget.segments;
    final int selectedIndex = segments.indexWhere(
      (ButtonSegment<T> s) => widget.selected.contains(s.value),
    );
    double widest = 0;
    double tallest = 0;
    double sum = 0;
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextDirection textDirection = Directionality.of(context);
    final List<FushiAppleSegmentData> appleSegments = <FushiAppleSegmentData>[];
    for (final ButtonSegment<T> s in segments) {
      final String? text = (s.label as Text?)?.data;
      double w = 0;
      if (text != null) {
        final TextPainter painter = TextPainter(
          text: TextSpan(text: text, style: selectedStyle),
          textDirection: textDirection,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        w = painter.width;
        if (painter.height > tallest) tallest = painter.height;
        painter.dispose();
      }
      // HIG：分段只放文字或只放图标，不混放。有文字就不画图标——图标叠在文字上
      // 是两行，按住时会被库的玻璃透镜折碎。
      final Widget? icon = text == null ? s.icon : null;
      if (icon != null) w = math.max(w, 20);
      widest = math.max(widest, w);
      sum += w;
      appleSegments.add(
        FushiAppleSegmentData(
          icon: icon,
          label: text,
          labelKey: s.label?.key,
          tooltip: s.tooltip,
          enabled: s.enabled,
          contentWidth: w,
        ),
      );
    }
    final int count = segments.length;
    final bool vertical = widget.direction == Axis.vertical;
    // 按内容取宽（等宽段；段数超过库等宽形态的上限时各段取自己的宽）；有
    // expandedInsets 时撑满。
    final double intrinsic = vertical
        ? widest + 28 + 4
        : (FushiAppleSegmentedControl.supportsEqualWidths(count)
                  ? count * (widest + 28)
                  : sum + count * 28) +
              4;
    // 单行高：iOS 36、macOS 24；大字号按行高长高。要折两行时控件自己再长高。
    final double segmentHeight = math.max(
      compact ? 24 * macScale : 36.0,
      tallest + 4,
    );
    final double height = vertical ? segmentHeight * count : segmentHeight;
    final Widget control = FushiAppleSegmentedControl(
      segments: appleSegments,
      selectedIndex: selectedIndex,
      onSelected: _enabled
          ? (int index) => _handlePressed(segments[index].value)
          : null,
      notifyReselect: widget.notifyReselect,
      direction: widget.direction,
      height: segmentHeight,
      iconSize: compact ? 13 * macScale : 17,
      selectedStyle: selectedStyle,
      unselectedStyle: unselectedStyle,
    );
    final EdgeInsets? insets = widget.expandedInsets;
    // The width is decided from the constraints (fill when bounded and
    // expanded, else the content width), but the control also answers
    // intrinsic size queries itself: inside a dialog that sizes its content
    // with IntrinsicWidth a bare LayoutBuilder throws (BUG-4642).
    return FushiIntrinsicSize(
      width: intrinsic + (insets?.horizontal ?? 0),
      height: height + (insets?.vertical ?? 0),
      fillsBoundedWidth: insets != null,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool bounded = constraints.maxWidth.isFinite;
          if (insets != null && bounded) {
            return Padding(padding: insets, child: control);
          }
          // 外层横向滚动区给的是无界宽：控件比视口还宽时收到视口宽，由库分段
          // 自己滚（BUG-3631：两层都能横拖时内层必胜，外层滚不动，视口外的段
          // 点不到）。
          final double limit = bounded
              ? constraints.maxWidth
              : (_hostViewportWidth(context) ?? double.infinity);
          return SizedBox(width: math.min(intrinsic, limit), child: control);
        },
      ),
    );
  }

  /// 库分段表达不了的形态（多选 / 允许空选 / 富文本段）：每段一枚
  /// [GlassToggle.button]（SwiftUI `Toggle(.button)`），选中是强调色胶囊。内容层
  /// 控件，取库的实色面。
  ///
  /// 横排段宽走 [FushiSegmentRow]（[fushiSegmentWidths]：等宽 → 按内容分宽 →
  /// 收内边距 → 只压最宽段），不 `Expanded` 等分或按自然宽溢出（BUG-4205）。
  Widget _buildToggleRow(BuildContext context) {
    final bool expanded = widget.expandedInsets != null;
    final bool horizontal = widget.direction == Axis.horizontal;
    final List<Widget> children = <Widget>[
      for (final ButtonSegment<T> s in widget.segments)
        _toggleButton(
          context,
          s,
          padding: horizontal ? _rowMinPadding : _rowPadding,
        ),
    ];
    Widget row = horizontal
        ? FushiSegmentRow(
            extras: List<double>.filled(
              children.length,
              2 * (_rowPadding - _rowMinPadding),
            ),
            gap: _rowGap,
            fill: expanded,
            children: children,
          )
        : Flex(
            direction: widget.direction,
            mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
            spacing: _rowGap,
            children: expanded
                ? <Widget>[for (final Widget c in children) Expanded(child: c)]
                : children,
          );
    if (expanded) row = Padding(padding: widget.expandedInsets!, child: row);
    return row;
  }

  /// 退回形态段的首选 / 最小左右内边距（放不下时先收到最小，见
  /// [_buildToggleRow]）与段间距。
  static const double _rowPadding = 12;
  static const double _rowMinPadding = 6;
  static const double _rowGap = 6;

  Widget _toggleButton(
    BuildContext context,
    ButtonSegment<T> s, {
    required double padding,
  }) {
    final Color accent = appleColorsOf(context).accent;
    final bool compact = fushiControlsUseMacMetrics(context);
    final double k = fushiAppleMacScale(context);
    // iOS 分段不画 M3 的选中对勾（showSelectedIcon 只影响 MD3）。
    final Widget? icon = s.label != null ? s.icon : null;
    final Widget label = s.label ?? s.icon ?? const SizedBox.shrink();
    Widget button = GlassToggle.button(
      value: widget.selected.contains(s.value),
      onChanged: _enabled && s.enabled
          ? (bool _) => _handlePressed(s.value)
          : null,
      surfaceStyle: GlassSurfaceStyle.solid,
      activeColor: accent,
      activeForegroundColor: appleOnAccent(accent),
      minHeight: compact ? 24 * k : 36,
      padding: EdgeInsets.symmetric(horizontal: padding),
      iconSize: compact ? 13 * k : 15,
      // 横滑条里拖动时不跟手拉伸。
      stretch: 0,
      interactionScale: fushiMotionEnabled(context) ? null : 1,
      semanticsInMutuallyExclusiveGroup: !widget.multiSelectionEnabled,
      // 段内有文字时读屏直接读文字；纯图标段用悬停提示。
      semanticLabel: s.label == null ? s.tooltip : null,
      child: DefaultTextStyle.merge(
        style: TextStyle(fontSize: compact ? 13 * k : 15, letterSpacing: -0.1),
        maxLines: 2,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            if (icon != null) ...<Widget>[icon, const SizedBox(width: 4)],
            Flexible(child: label),
          ],
        ),
      ),
    );
    if (s.tooltip != null) {
      button = FushiTooltip(message: s.tooltip, child: button);
    }
    return button;
  }
}

/// [FushiAppleSegmentedControl] 的一段：文字 / 图标（可同时给，图标在上）。
class FushiAppleSegmentData {
  const FushiAppleSegmentData({
    this.label,
    this.labelKey,
    this.icon,
    this.tooltip,
    this.enabled = true,
    this.contentWidth,
  });

  final String? label;

  /// 标签 [Text] 自带的 key；库的分段只收字符串，Apple 形态用不上。
  final Key? labelKey;
  final Widget? icon;
  final String? tooltip;
  final bool enabled;

  /// 这段内容（文字 / 图标）的自然宽，用来判断等宽放不放得下；有任一段缺省则
  /// 一律按等宽排。
  final double? contentWidth;
}

/// Apple 设计系统的分段控件：库的 [GlassSegmentedControl]（iOS 27
/// `UISegmentedControl`：tertiarySystemFill 灰胶囊轨 + 白 / 亮灰滑块，按住、拖动
/// 时滑块浮起成玻璃透镜，档位跟库主题）。
///
/// 摆放：每段等宽放得下最长的那段时用库的等宽形态；放不下时用
/// [GlassSegmentedControl.scrollable]——各段取自己的文字宽，内边距收到正好铺满；
/// 单行放不下、折成两行（不从词中间断）放得下时各段等宽折两行，控件随之长高；
/// 再放不下就在控件里横向滚动，选中段自动滚进可视区，不截断文字。
///
/// 库没有而在这里补的行为：悬停提示（库的 [GlassSegment.tooltip] 只是字段，没有
/// 实现）、[notifyReselect]（库点 / 激活已选段不回调）、滚动形态的键盘焦点（库的
/// 滚动形态没有焦点停靠点：整条一个，←/→ 换段）与溢出侧的渐隐。[onSelected] 为 null 时禁用。
class FushiAppleSegmentedControl extends StatefulWidget {
  const FushiAppleSegmentedControl({
    super.key,
    required this.segments,
    required this.selectedIndex,
    required this.onSelected,
    required this.height,
    required this.selectedStyle,
    required this.unselectedStyle,
    this.iconSize = 17,
    this.notifyReselect = false,
    this.direction = Axis.horizontal,
  });

  final List<FushiAppleSegmentData> segments;
  final int selectedIndex;
  final ValueChanged<int>? onSelected;

  /// true = 点已选段也回调 [onSelected]（见 [FushiSegmentedButton.notifyReselect]）。
  final bool notifyReselect;

  /// 一段单行文字时的高度（横排即控件高）；折两行时按实际行高长高。
  final double height;
  final TextStyle selectedStyle;
  final TextStyle unselectedStyle;
  final double iconSize;
  final Axis direction;

  /// 库的等宽形态只收 2–6 段（[GlassSegmentedControl] 构造断言）。
  static bool supportsEqualWidths(int count) => count >= 2 && count <= 6;

  @override
  State<FushiAppleSegmentedControl> createState() =>
      _FushiAppleSegmentedControlState();
}

class _FushiAppleSegmentedControlState
    extends State<FushiAppleSegmentedControl> {
  /// 轨道内边距（Apple = 库默认的 padding）。
  double get _inset => _solid ? FushiSolidSegments.inset : 2;

  /// Fushi 设计：实色分段条，不用库的玻璃滑块。
  bool get _solid => !isGlassDesign(context);

  /// 段内文字两侧的最小内边距；滚动时用宽一档的（与「内容 + 28」估宽一致）。
  static const double _cellPadding = 6;
  static const double _scrollPadding = 14;

  final ScrollController _scroll = ScrollController();

  /// 拖到禁用段松手时库的滑块会停在那一段：换 key 重建，回到选中段。
  int _revision = 0;

  /// 按在已选段上的指针位置（[FushiAppleSegmentedControl.notifyReselect]）。
  Offset? _reselectDown;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool get _enabled => widget.onSelected != null;

  void _select(int index) {
    if (!widget.segments[index].enabled) {
      setState(() => _revision++);
      return;
    }
    widget.onSelected?.call(index);
  }

  /// 键盘 / 手柄 / 读屏激活一段，与点按同一结果：已选段只在 [notifyReselect] 时
  /// 回调。
  void _activate(int index) {
    if (index == widget.selectedIndex && !widget.notifyReselect) return;
    _select(index);
  }

  /// 滚动形态整条一个停靠点：←/→ 换段。
  KeyEventResult _onScrollKey(FocusNode node, KeyEvent event) {
    if (!_enabled || event is KeyUpEvent) return KeyEventResult.ignored;
    final LogicalKeyboardKey key = event.logicalKey;
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final int step;
    if (key == LogicalKeyboardKey.arrowRight) {
      step = rtl ? -1 : 1;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      step = rtl ? 1 : -1;
    } else {
      return KeyEventResult.ignored;
    }
    // 跳过禁用段；到头就不处理，让焦点移出去。
    for (
      int i = widget.selectedIndex + step;
      i >= 0 && i < widget.segments.length;
      i += step
    ) {
      if (!widget.segments[i].enabled) continue;
      widget.onSelected?.call(i);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  GlassSegment _segment(FushiAppleSegmentData data) {
    final String? label = (data.label ?? '').isEmpty ? null : data.label;
    final Widget? icon = data.icon;
    return GlassSegment(
      label: label ?? (icon == null ? '' : null),
      // 库的等宽形态把图标钉死在 16 / 20，按档位的字号由里层图标主题给。
      icon: icon == null
          ? null
          : IconTheme.merge(
              data: IconThemeData(
                size: label == null ? widget.iconSize + 3 : widget.iconSize,
              ),
              child: icon,
            ),
      semanticLabel: label ?? data.tooltip,
      enabled: data.enabled,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.direction == Axis.vertical) {
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double cell =
              constraints.maxWidth - (_inset + _cellPadding) * 2;
          final bool wraps = widget.segments.any(
            (FushiAppleSegmentData s) => (s.contentWidth ?? 0) > cell + 0.5,
          );
          final double extent = wraps
              ? (_wrappedHeight(cell, force: true) ?? widget.height)
              : widget.height;
          return _buildEqual(
            extents: List<double>.filled(
              widget.segments.length,
              extent - _inset * 2 / widget.segments.length,
            ),
            crossExtent: constraints.maxWidth,
            rowHeight: extent,
            lines: wraps ? 2 : 1,
          );
        },
      );
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final List<FushiAppleSegmentData> segments = widget.segments;
        final int count = segments.length;
        final double inner = math.max(0, constraints.maxWidth - _inset * 2);
        final List<double> content = <double>[
          for (final FushiAppleSegmentData s in segments) s.contentWidth ?? 0,
        ];
        final List<double> widths = fushiSegmentWidths(
          content: <double>[
            for (final double c in content) c + _cellPadding * 2,
          ],
          extra: List<double>.filled(count, 0),
          available: inner,
          fill: true,
        );
        final double widest =
            content.fold<double>(0, (double a, double b) => math.max(a, b)) +
            _cellPadding * 2;
        if (FushiAppleSegmentedControl.supportsEqualWidths(count) &&
            widths.every((double w) => w >= widest - 0.01)) {
          return _buildEqual(extents: widths, crossExtent: null);
        }
        final double sum = content.fold(0, (double a, double b) => a + b);
        // 留半像素：正好铺满时取整误差不该让它变成可滚动。
        final double fitted = (inner - 0.5 - sum) / (2 * count);
        final double padding = fitted >= _cellPadding ? fitted : _scrollPadding;
        if (fitted < _cellPadding &&
            FushiAppleSegmentedControl.supportsEqualWidths(count)) {
          final double cell = inner / count;
          final double? wrapped = _wrappedHeight(cell - _cellPadding * 2);
          if (wrapped != null) {
            return _buildEqual(
              extents: List<double>.filled(count, cell),
              crossExtent: null,
              rowHeight: wrapped,
              lines: 2,
            );
          }
        }
        return _buildScrollable(content: content, padding: padding);
      },
    );
  }

  /// 各段文字宽 [cellWidth] 时折成至多两行所需的段高；有一段两行也放不下、或要从
  /// 词中间断开时返回 null（[force] = true 时照给两行高，用于不能滚动的竖排）。
  double? _wrappedHeight(double cellWidth, {bool force = false}) {
    if (cellWidth <= 0) return null;
    double tallest = 0;
    for (final FushiAppleSegmentData s in widget.segments) {
      final String label = s.label ?? '';
      if (label.isEmpty) continue;
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: label,
          style: DefaultTextStyle.of(context).style.merge(widget.selectedStyle),
        ),
        textAlign: TextAlign.center,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 2,
      )..layout(maxWidth: cellWidth);
      final bool fits =
          !painter.didExceedMaxLines && painter.minIntrinsicWidth <= cellWidth;
      tallest = math.max(tallest, painter.height);
      painter.dispose();
      if (!fits && !force) return null;
    }
    return math.max(widget.height, tallest + 2 * _inset + 4);
  }

  Widget _buildEqual({
    required List<double> extents,
    required double? crossExtent,
    double? rowHeight,
    int lines = 1,
  }) {
    final double segmentHeight = rowHeight ?? widget.height;
    final bool vertical = widget.direction == Axis.vertical;
    // 库的段在内部比较「已选就不回调」，它自己的焦点动作外面拦不到：要通知
    // reselect 时，焦点与读屏由 [_hoverLayer] 里逐段的 [GlassFocusRegion] 接。
    final bool ownFocus = _ownsSegmentFocus;
    return _layered(
      extents: extents,
      scrolling: false,
      control: ExcludeFocus(
        excluding: ownFocus,
        child: ExcludeSemantics(
          excluding: ownFocus,
          child: _solid
              ? _solidSegments(
                  extents,
                  crossExtent: crossExtent ?? segmentHeight,
                  lines: lines,
                )
              : GlassSegmentedControl(
                  key: ValueKey<(bool, int)>((false, _revision)),
                  segments: <GlassSegment>[
                    for (int i = 0; i < widget.segments.length; i++)
                      lines == 1
                          ? _segment(widget.segments[i])
                          : _wrappedSegment(i),
                  ],
                  selectedIndex: widget.selectedIndex,
                  onSegmentSelected: _select,
                  direction: widget.direction,
                  height: vertical ? crossExtent! : segmentHeight,
                  segmentExtent: vertical ? segmentHeight : null,
                  borderRadius: vertical ? 12 : widget.height / 2,
                  selectedTextStyle: widget.selectedStyle,
                  unselectedTextStyle: widget.unselectedStyle,
                  enabled: _enabled,
                ),
        ),
      ),
    );
  }

  /// 折两行的段：库的文字写死单行，两行文字当段内容递进去，读屏名照给。
  GlassSegment _wrappedSegment(int index) {
    final FushiAppleSegmentData data = widget.segments[index];
    final String? label = (data.label ?? '').isEmpty ? null : data.label;
    if (label == null) return _segment(data);
    final TextStyle style = index == widget.selectedIndex
        ? widget.selectedStyle
        : widget.unselectedStyle;
    return GlassSegment(
      icon: Padding(
        padding: const EdgeInsets.symmetric(horizontal: _cellPadding),
        child: Builder(
          // 滑块浮起时库在两种字色之间过渡，经图标主题递进来。
          builder: (BuildContext context) => Text(
            label,
            key: data.labelKey,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: style.copyWith(color: IconTheme.of(context).color),
          ),
        ),
      ),
      semanticLabel: label,
      enabled: data.enabled,
    );
  }

  Widget _solidSegments(
    List<double> extents, {
    double? crossExtent,
    bool scrolling = false,
    int lines = 1,
  }) => FushiSolidSegments(
    key: ValueKey<(bool, int)>((scrolling, _revision)),
    segments: <FushiSolidSegment>[
      for (int i = 0; i < extents.length; i++)
        _solidSegment(widget.segments[i], extents[i]),
    ],
    selectedIndex: widget.selectedIndex,
    onSelected: _select,
    direction: widget.direction,
    crossExtent: crossExtent ?? widget.height,
    labelLines: lines,
    rowHeight: widget.height,
    selectedStyle: widget.selectedStyle,
    unselectedStyle: widget.unselectedStyle,
    enabled: _enabled,
    // 滚动形态横拖归滚动，视口又会裁掉高出轨道的部分。
    draggable: !scrolling,
    overhang: !scrolling,
  );

  FushiSolidSegment _solidSegment(FushiAppleSegmentData data, double extent) {
    final String? label = (data.label ?? '').isEmpty ? null : data.label;
    final Widget? icon = data.icon;
    return FushiSolidSegment(
      extent: extent,
      label: label,
      labelKey: data.labelKey,
      icon: icon == null
          ? null
          : IconTheme.merge(
              data: IconThemeData(size: widget.iconSize + 3),
              child: icon,
            ),
      semanticLabel: label ?? data.tooltip,
      enabled: data.enabled,
    );
  }

  Widget _solidScroller(List<double> extents) => _SegmentRevealer(
    controller: _scroll,
    selectedIndex: widget.selectedIndex,
    extents: extents,
    child: SingleChildScrollView(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      child: _solidSegments(extents, scrolling: true),
    ),
  );

  Widget _buildScrollable({
    required List<double> content,
    required double padding,
  }) {
    // Fushi 的实色段各自是焦点停靠点，聚焦时自动滚进可视区。
    if (_solid) return _scrollingControl(content, padding);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onScrollKey,
      child: GlassFocusRegion(
        enabled: _enabled,
        shape: LiquidRoundedSuperellipse(borderRadius: widget.height / 2),
        onKeyboardActivate: () => _activate(widget.selectedIndex),
        child: _scrollingControl(content, padding),
      ),
    );
  }

  Widget _scrollingControl(List<double> content, double padding) => _layered(
    extents: <double>[for (final double c in content) c + padding * 2],
    scrolling: true,
    // 滚动件住在控件里：鼠标按住横拖也要能滚到放不下的段，还有内容的
    // 那一侧淡出。
    control: FushiHorizontalEdgeFade(
      child: HorizontalDragScrollable(
        child: _solid
            ? _solidScroller(<double>[
                for (final double c in content) c + padding * 2,
              ])
            : GlassSegmentedControl.scrollable(
                key: ValueKey<(bool, int)>((true, _revision)),
                segments: widget.segments.map(_segment).toList(),
                selectedIndex: widget.selectedIndex,
                onSegmentSelected: _select,
                height: widget.height,
                borderRadius: widget.height / 2,
                labelPadding: EdgeInsets.symmetric(horizontal: padding),
                scrollController: _scroll,
                selectedTextStyle: widget.selectedStyle,
                unselectedTextStyle: widget.unselectedStyle,
                enabled: _enabled,
              ),
      ),
    ),
  );

  /// 等宽形态里焦点停靠点与读屏节点是否由 [_hoverLayer] 给。
  bool get _ownsSegmentFocus => _enabled && widget.notifyReselect;

  Widget _layered({
    required List<double> extents,
    required bool scrolling,
    required Widget control,
  }) => Stack(
    fit: StackFit.passthrough,
    clipBehavior: Clip.none,
    children: <Widget>[
      control,
      ?_hoverLayer(extents, scrolling: scrolling),
    ],
  );

  /// 盖在库控件上、指针照样穿到下面的一层：每段一格，挂悬停提示与「点 / 激活
  /// 已选段」。null = 两样都用不上。
  Widget? _hoverLayer(List<double> extents, {required bool scrolling}) {
    bool hasTooltip(FushiAppleSegmentData s) =>
        s.tooltip != null && s.tooltip != s.label;
    if (!_enabled) return null;
    if (!widget.notifyReselect && !widget.segments.any(hasTooltip)) return null;
    final bool vertical = widget.direction == Axis.vertical;
    final Widget cells = Flex(
      direction: widget.direction,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < extents.length; i++)
          SizedBox(
            width: vertical ? null : extents[i],
            height: vertical ? extents[i] : null,
            child: _hoverCell(
              i,
              tooltip: hasTooltip(widget.segments[i]),
              focusable: !scrolling && _ownsSegmentFocus,
            ),
          ),
      ],
    );
    return Positioned.fill(
      child: ExcludeSemantics(
        excluding: scrolling || !_ownsSegmentFocus,
        child: _HitPassThrough(
          child: Padding(
            padding: vertical
                ? EdgeInsets.symmetric(vertical: _inset)
                : EdgeInsets.symmetric(horizontal: _inset),
            child: !scrolling
                ? cells
                : OverflowBox(
                    alignment: AlignmentDirectional.centerStart,
                    minWidth: 0,
                    maxWidth: double.infinity,
                    child: ListenableBuilder(
                      listenable: _scroll,
                      builder: (BuildContext context, Widget? child) {
                        // 库换透镜层时新旧两个滚动件会同时挂在这个控制器上。
                        final double offset =
                            _scroll.positions
                                .where((ScrollPosition p) => p.hasPixels)
                                .lastOrNull
                                ?.pixels ??
                            0;
                        final bool rtl =
                            Directionality.of(context) == TextDirection.rtl;
                        return Transform.translate(
                          offset: Offset(rtl ? offset : -offset, 0),
                          child: child,
                        );
                      },
                      child: cells,
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _hoverCell(
    int index, {
    required bool tooltip,
    required bool focusable,
  }) {
    final FushiAppleSegmentData data = widget.segments[index];
    Widget cell = const SizedBox.expand();
    if (focusable) {
      cell = GlassFocusRegion(
        enabled: data.enabled,
        isButton: true,
        tracksSelection: true,
        isSelected: index == widget.selectedIndex,
        semanticLabel: (data.label ?? '').isEmpty ? data.tooltip : data.label,
        onKeyboardActivate: () => _activate(index),
        semanticOnTap: data.enabled ? () => _activate(index) : null,
        // 与库的段同一枚焦点环形状。
        shape: const LiquidRoundedRectangle(borderRadius: 8),
        child: cell,
      );
    }
    if (widget.notifyReselect) {
      cell = Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (PointerDownEvent e) {
          _reselectDown =
              index == widget.selectedIndex && e.buttons == kPrimaryButton
              ? e.position
              : null;
        },
        onPointerCancel: (PointerCancelEvent _) => _reselectDown = null,
        onPointerUp: (PointerUpEvent e) {
          final Offset? down = _reselectDown;
          _reselectDown = null;
          if (down != null &&
              index == widget.selectedIndex &&
              (e.position - down).distance < kTouchSlop) {
            widget.onSelected?.call(index);
          }
        },
        child: cell,
      );
    }
    if (!tooltip) return cell;
    return FushiTooltip(message: data.tooltip, child: cell);
  }
}

/// 选中段变化（及首次出现）时把它滚进可视区。
class _SegmentRevealer extends StatefulWidget {
  const _SegmentRevealer({
    required this.controller,
    required this.selectedIndex,
    required this.extents,
    required this.child,
  });

  final ScrollController controller;
  final int selectedIndex;
  final List<double> extents;
  final Widget child;

  @override
  State<_SegmentRevealer> createState() => _SegmentRevealerState();
}

class _SegmentRevealerState extends State<_SegmentRevealer>
    with StateResourceScope<_SegmentRevealer> {
  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(_SegmentRevealer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) _reveal(animate: true);
  }

  void _reveal({required bool animate}) {
    schedulePostFrame((_) {
      if (!mounted || !widget.controller.hasClients) return;
      final ScrollPosition position = widget.controller.position;
      double start = FushiSolidSegments.inset;
      for (int i = 0; i < widget.selectedIndex; i++) {
        start += widget.extents[i];
      }
      final double center = start + widget.extents[widget.selectedIndex] / 2;
      final double target = (center - position.viewportDimension / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (animate && fushiMotionEnabled(context)) {
        unawaited(
          position.animateTo(
            target,
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
          ),
        );
      } else {
        position.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 子树照常收到指针 / 悬停事件，但不挡住 [Stack] 里它下面的控件。
class _HitPassThrough extends SingleChildRenderObjectWidget {
  const _HitPassThrough({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHitPassThrough();
}

class _RenderHitPassThrough extends RenderProxyBox {
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    super.hitTest(result, position: position);
    return false;
  }
}
