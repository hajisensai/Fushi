import 'package:fushi/src/utils/components/fushi_busy_swap.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart'
    show FushiActionOrigin;
import 'package:fushi/src/utils/components/fushi_elastic_press.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_fill_slot.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart'
    show FushiMotion, fushiMotionEnabled;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics, fushiAppleMacScale, fushiAppleUsesMacMetrics;
export 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show fushiAppleMacScale;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

// 按钮族的「设计系统分派」包装：构造参数与 Material 原控件逐个同名同型，
// 调用点只改类名。MD3 设计系统下原样构造原控件（像素、焦点、语义一字不差）；
// Apple 设计系统下按 iOS 26 的按钮样式渲染：主按钮是 liquid_glass_widgets 的
// [GlassButton] 强调色玻璃胶囊（自带 GlassFocusRegion：焦点环 + Enter →
// ActivateIntent，与全局焦点导航和手柄 A 键同一条激活链路）；tonal / outlined
// 是 `.bordered` 灰底胶囊，文字按钮与默认图标按钮是 `.plain` 无底按钮（都经
// [FushiPlainButton] = cupertino_ui 的 [CupertinoButton]，同样走
// ActivateIntent）。裸字形钮与 chip 是库 [GlassButton] 的实色面
// （[fushiAppleSolidButton]）。

enum _FushiButtonKind { text, filled, tonal, outlined }

/// 标记「对话框面板内部」：由对话框外壳（`FushiDialogFrame` / 玻璃对话框
/// 外壳）在面板里包一层。面板内的列表行据此改用菜单式选中（Apple：无底 +
/// 行尾强调色对勾；MD3：圆角 secondaryContainer 高亮），而不是页面列表的整行
/// 选中块——对话框里的单选列表读起来是「菜单」，不是「导航列表」。
class FushiDialogScope extends InheritedWidget {
  const FushiDialogScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FushiDialogScope>() != null;

  @override
  bool updateShouldNotify(FushiDialogScope oldWidget) => false;
}

/// 标记「macOS 26 sheet 的底部动作区」：其中的文字按钮（取消 / 关闭类）画成
/// 中性洗色底的平填充胶囊 + label 色字，而不是无底的强调色文字——
/// sheet 底部右对齐的一排按钮要有同一个高度、同一种胶囊形，主操作才是
/// 唯一的强调色块。只在 Apple 设计系统下生效；尺寸与内容区按钮相同
/// （桌面 34 / 移动 44）。
class FushiDialogActionScope extends InheritedWidget {
  const FushiDialogActionScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FushiDialogActionScope>() !=
      null;

  @override
  bool updateShouldNotify(FushiDialogActionScope oldWidget) => false;
}

/// 标记「iOS 27 sheet 导航栏」（[FushiAppleSheetHeader] 的左右两端）：其中的
/// 按钮画成导航栏玻璃胶囊——主操作（FilledButton）= `.confirmationAction`
/// 的 `.glassProminent` 强调色玻璃胶囊（semibold 字），其余（取消 / 关闭类
/// TextButton / tonal / outlined）= 无色透明玻璃胶囊 + label 色字；禁用态
/// 一律褪成无色玻璃 + tertiaryLabel 字。尺寸取 iOS 档按钮高（44）。只在 Apple
/// 设计系统下生效。
class FushiSheetHeaderActionScope extends InheritedWidget {
  const FushiSheetHeaderActionScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<FushiSheetHeaderActionScope>() !=
      null;

  @override
  bool updateShouldNotify(FushiSheetHeaderActionScope oldWidget) => false;
}

/// 无色透明液态玻璃（iOS / macOS 26 的 `.glass` 控件：Niratan 参考图里的
/// 分段控件轨、工具栏图标组、弹出按钮）：几乎无填充、无着色，只有一圈清楚的
/// 高光边与轻微折射——不是灰色玻璃块。[lighter] = 选中段 / 选中钮那枚「更亮
/// 一点的透明 pill」（仍无强调色）。系统降低透明度（材质 off）回落实色：
/// 底 = [fushiGlassSettings] 的实心填充，[lighter] 换成高一阶的分组底色。
///
/// [bar] = 浮在内容上的大块导航 / 操作条（底部标签栏胶囊与搜索圆钮、批量操作条、
/// 正在听书迷你条、底部动作条、悬浮工具栏）：同样无色，但面积大、下面常压着
/// 封面与正文，可读性靠玻璃自身——iOS 26 / 27 `glassEffect(.regular)` 的配方
/// （库 [LiquidGlassSettings.ios27Light] / [LiquidGlassSettings.ios27Dark] 实测）：
/// 一层宽 frost 云 + 透出的内容「淡影」、上沿亮边 rimLight + 外圈 rimShade、
/// paraxial 折射带；填充浅色白 ≈45%（实测 53%），深色换成黑 ≈22%——深色栏
/// 要把背后内容压暗，白色填充叠在 frost 云上就是灰白雾。frost / rim 只在
/// premium（Impeller）路径画；Skia 后端（液态被降成磨砂档）没有这些项，改用
/// 更强的普通模糊兜可读性。
LiquidGlassSettings fushiClearGlassSettings(
  BuildContext context, {
  bool lighter = false,
  bool bar = false,
}) {
  final FushiGlassMaterial material = glassMaterialOf(context);
  if (material == FushiGlassMaterial.off) {
    return fushiGlassSettings(
      context,
      tint: lighter ? appleColorsOf(context).tertiaryGroupedBackground : null,
    );
  }
  final bool dark = Theme.of(context).colorScheme.brightness == Brightness.dark;
  if (bar) return _clearBarGlassSettings(material, dark: dark);
  if (dark) {
    // 深色 `.glass`：几乎不抬亮底色——本体是极淡的黑（把背后内容压暗一点点，
    // 不是白雾），轮廓只靠一圈细而不刺眼的亮边。白色填充 / 高 lightIntensity /
    // ambientRim / 厚 bevel 在深底上都会把控件抬成一块灰白雾（用户 Mac 实机反馈
    // 「夜间泛白」）。选中 pill（[lighter]）只比轨道亮一阶：白 ≈9%。
    return LiquidGlassSettings(
      glassColor: lighter
          ? Colors.white.withValues(alpha: 0.09)
          : Colors.black.withValues(alpha: 0.14),
      blur: material == FushiGlassMaterial.minimal ? 10 : 2,
      thickness: 12,
      lightIntensity: 0.3,
      ambientStrength: 0,
      ambientRim: 0.18,
      fresnelStrength: 0.35,
      chromaticAberration: 0,
      saturation: 1.0,
      refractiveIndex: 1.12,
      shadowElevation: 0,
    );
  }
  // 浅色 `.glass`：可见的白色雾面 + 清楚的暗边与投影把控件从浅色背景上
  // 分离出来（浅色下库的 rim 几乎不画，边界全靠 edgeAbsorption 的暗边与外投影）。
  // 白 20% 的旧值压在 #F2F2F7 分组底上几乎看不见轮廓。
  return LiquidGlassSettings(
    glassColor: Colors.white.withValues(alpha: lighter ? 0.92 : 0.62),
    blur: material == FushiGlassMaterial.minimal ? 10 : 6,
    thickness: 16,
    lightIntensity: 0.5,
    ambientStrength: 0,
    ambientRim: 0.15,
    fresnelStrength: 0.8,
    chromaticAberration: 0,
    saturation: 1.2,
    refractiveIndex: 1.15,
    edgeAbsorption: 0.035,
    shadow: <BoxShadow>[
      BoxShadow(
        color: Colors.black.withValues(alpha: lighter ? 0.16 : 0.12),
        blurRadius: 3,
        offset: const Offset(0, 0.5),
      ),
      BoxShadow(
        color: Colors.black.withValues(alpha: lighter ? 0.08 : 0.06),
        blurRadius: 12,
        offset: const Offset(0, 3),
      ),
    ],
  );
}

/// 控件层 bezel：把 [child] 放进一枚无色透明液态玻璃（[fushiClearGlassSettings]）。
/// 用于内容里那些「控件」而非「内容」的底：弹出 / 下拉按钮（Niratan「Klee ⌃⌄」）、
/// 设置行尾的选择器、浮在封面上的角标、页头元信息胶囊。HIG Materials：Liquid
/// Glass 属于控件 / 导航层，内容层（分组卡、列表行、封面）才是实色——所以这些
/// 控件不再铺 systemFill 灰块。已经在另一枚玻璃面里（avoidsRefraction）时不再
/// 另起折射层，避免玻璃套玻璃；系统降低透明度时 settings 回落实色。
Widget fushiClearGlassBezel(
  BuildContext context, {
  required Widget child,
  required double radius,
  bool lighter = false,
}) {
  final bool nested =
      context
          .dependOnInheritedWidgetOfExactType<InheritedLiquidGlass>()
          ?.avoidsRefraction ??
      false;
  return GlassContainer(
    useOwnLayer: !nested,
    quality: fushiGlassQuality(context),
    settings: fushiClearGlassSettings(context, lighter: lighter),
    shape: LiquidRoundedSuperellipse(borderRadius: radius),
    child: child,
  );
}

/// 玻璃按钮的静止态：iOS 26 / 27 的 `.glass` / `.glassProminent` 按钮静止时
/// 是平滑的半透明填充，镜面高光只在按压时由 [GlassButton] 的 GlassGlow /
/// ambientBaseLight 短暂画出——不是一圈常驻的亮边。把 [settings] 里画高光边
/// 的几项（方向光 lightIntensity、环境 ambientRim、菲涅尔 fresnelStrength、
/// 内侧镜面 rimLight、外圈暗边 rimShade）按 [rim] 缩放（0 = 全去），填充、
/// 模糊、折射、frost、边缘吸收与投影不动。四个玻璃画质档位同一处理（off /
/// minimal 档的实色 / 磨砂 settings 同样带这些项）。只用于按钮，面板 / 栏 /
/// 分段轨等不经这里。
LiquidGlassSettings fushiGlassButtonRestSettings(
  LiquidGlassSettings settings, {
  double rim = 0,
}) {
  return settings.copyWith(
    lightIntensity: settings.lightIntensity * rim,
    ambientRim: settings.ambientRim * rim,
    fresnelStrength: settings.fresnelStrength * rim,
    rimLight: settings.rimLight * rim,
    rimShade: settings.rimShade * rim,
  );
}

/// 玻璃按钮静止态的 settings；有 [tint] 时填充按原色铺满（与库给着色按钮的
/// `GlassBodyMode.clear` 相同），不被折射层改色。
LiquidGlassSettings fushiButtonGlassSettings(
  BuildContext context, {
  Color? tint,
}) {
  final LiquidGlassSettings settings = fushiGlassButtonRestSettings(
    fushiGlassSettings(context, tint: tint),
  );
  return tint == null
      ? settings
      : settings.copyWith(bodyMode: GlassBodyMode.clear);
}

/// alert / sheet 动作区非主按钮的中性洗色底（UIAlertController 实测：深色
/// 白 ≈11.5%、浅色黑 ≈15%，压在对话框面板上是一枚平的灰胶囊）。
Color fushiAppleActionWash(BuildContext context) =>
    Theme.of(context).colorScheme.brightness == Brightness.dark
    ? Colors.white.withValues(alpha: 0.115)
    : Colors.black.withValues(alpha: 0.15);

/// [fushiClearGlassSettings] 的 `bar` 档（见那里的说明）。[material] 只会是
/// 着色器档（standard / premium）或 minimal（零着色器，普通模糊兜可读性）。
LiquidGlassSettings _clearBarGlassSettings(
  FushiGlassMaterial material, {
  required bool dark,
}) {
  if (!material.usesShader) {
    return LiquidGlassSettings(
      glassColor: Colors.white.withValues(alpha: dark ? 0.08 : 0.3),
      blur: dark ? 10 : 12,
      thickness: 24,
      lightIntensity: dark ? 0.6 : 0.7,
      ambientStrength: 0,
      ambientRim: dark ? 0.4 : 0.3,
      fresnelStrength: dark ? 0.6 : 1.0,
      chromaticAberration: 0,
      saturation: dark ? 1.3 : 1.6,
      refractiveIndex: 1.2,
      shadowElevation: dark ? 0 : 1.5,
    );
  }
  if (dark) {
    // 深色栏：库 ios27Dark 的 frost 云 + rim 配方，但填充换成黑 ≈22%——
    // frost 云把背后的封面 / 亮色内容平均成一层灰，再叠白色填充就成了灰白雾；
    // iOS 26 深色栏是把背后内容压暗，不是抬亮。上沿亮边 rimLight 稍收。
    return const LiquidGlassSettings(
      glassColor: Color(0x38000000),
      saturation: 1.3,
      blur: 0.6,
      blurWeight: 2.5,
      frost: 14,
      frostOpacity: 0.8,
      frostClamp: -0.45,
      frostWeight: 0.5,
      thickness: 32,
      refractiveIndex: 1.24,
      lensModel: GlassLensModel.paraxial,
      lightAngle: -1.5707963267948966,
      lightIntensity: 0,
      fresnelStrength: 0,
      chromaticAberration: 0,
      edgeAbsorption: 0.035,
      rimShade: 0.45,
      rimShadeEnds: 0,
      rimLight: 1.1,
      shadowElevation: 0,
    );
  }
  // 浅色栏：白 ≈45%（库 ios27Light 实测 53%，旧值 26% 压在封面上字发虚）+
  // frost 云 + 外圈 rimShade 暗边 + 双层投影，把栏从浅色内容上分离出来。
  return const LiquidGlassSettings(
    glassColor: Color(0x73F8F8F8),
    saturation: 2.1,
    blur: 0.6,
    blurWeight: 0.8,
    frost: 14,
    frostOpacity: 0.6,
    frostClamp: 0.4,
    frostWeight: 2.0,
    thickness: 32,
    refractiveIndex: 1.24,
    lensModel: GlassLensModel.paraxial,
    lightAngle: 1.5707963267948966,
    lightIntensity: 0,
    fresnelStrength: 0,
    chromaticAberration: 0,
    edgeAbsorption: 0.035,
    rimShade: 1,
    rimLight: 1,
    shadow: <BoxShadow>[
      BoxShadow(
        color: Color(0x0F000000),
        blurRadius: 2,
        offset: Offset(0, 0.5),
      ),
      BoxShadow(color: Color(0x1A000000), blurRadius: 20, offset: Offset(0, 6)),
    ],
  );
}

/// true = **macOS 档**（紧凑控件：行高 24 / 13 号字等），false = iOS 档
/// （44pt 触控尺寸）。名字里的 compact 指 macOS 的紧凑度量，不是「窄屏」。
/// 判据委托 [fushiAppleUsesMacMetrics]（桌面平台且窗口宽 ≥ 600）：桌面窄窗
/// 与触屏一样是 iOS 档。
bool fushiAppleCompact(BuildContext context) =>
    fushiAppleUsesMacMetrics(context);

/// Apple 按钮（iOS 27 UIButton / macOS 27 NSButton）的尺寸档。
///
/// @design dual —— 只服务 Apple 分支；MD3 的尺寸档见 [FushiButtonMetrics]。
/// 档位按 [FushiAppleMetrics.desktop]：桌面宽窗 = macOS，触屏 / 桌面窄窗 = iOS。
///
/// | 档 | iOS 高 / 字号 | macOS 高 / 字号 |
/// |---|---|---|
/// | [FushiButtonSize.xs] | 28 / 15 | 22 / 13（small） |
/// | [FushiButtonSize.s] | 34 / 15（regular） | 24 / 13（regular） |
/// | null / m / l / xl | 44 / 17（large） | 28 / 13（large） |
@immutable
class FushiAppleButtonMetrics {
  const FushiAppleButtonMetrics._({
    required this.height,
    required this.fontSize,
    required this.iconSize,
    required this.horizontalPadding,
    required this.plainHorizontalPadding,
    required this.iconGap,
  });

  /// 按当前档位与 [size] 取度量。
  factory FushiAppleButtonMetrics.of(
    BuildContext context, [
    FushiButtonSize? size,
  ]) {
    final FushiAppleMetrics apple = FushiAppleMetrics.of(context);
    if (apple.desktop) {
      // macOS 档：Windows / Linux 上整体乘 [fushiAppleMacScale]，Mac 上 1.0。
      final double k = apple.scale;
      return FushiAppleButtonMetrics._(
        height:
            switch (size) {
              FushiButtonSize.xs => 22,
              FushiButtonSize.s => 24,
              _ => 28,
            } *
            k,
        fontSize: (context.fushiType.bodySmall.fontSize ?? 13) * k,
        iconSize: 14 * k,
        horizontalPadding: (size == FushiButtonSize.xs ? 8 : 10) * k,
        plainHorizontalPadding: 6 * k,
        iconGap: 4 * k,
      );
    }
    final bool small = size == FushiButtonSize.xs || size == FushiButtonSize.s;
    return FushiAppleButtonMetrics._(
      height: switch (size) {
        FushiButtonSize.xs => 28,
        FushiButtonSize.s => 34,
        _ => 44,
      },
      fontSize: small ? 15 : 17,
      iconSize: small ? 16 : 19,
      horizontalPadding: small ? 14 : 20,
      plainHorizontalPadding: 10,
      iconGap: 6,
    );
  }

  /// 胶囊高度（`.bordered` / `.borderedProminent` / 玻璃按钮；plain 的最小高）。
  final double height;
  final double fontSize;
  final double iconSize;
  final double horizontalPadding;
  final double plainHorizontalPadding;
  final double iconGap;
}

/// Apple 按钮的共用渲染，形态对齐 iOS 27 / macOS 27 的 UIButton 配置：
/// - filled = `.glassProminent`：强调色着色的玻璃胶囊，onAccent 字 semibold；
/// - tonal / outlined = `.bordered`：tertiaryFill 灰底胶囊 + 强调色字（内容
///   层控件，不是玻璃）；
/// - text = `.plain`：无底强调色文字，按下变淡（见 [FushiPlainButton]）；
/// - sheet 动作区（[FushiDialogActionScope]）
///   = UIAlertController 的平填充胶囊：主操作强调色实底，其余中性洗色底 +
///   label 色字（破坏性 systemRed 字），调用方给了实底背景色时按该色填；
/// - 其余玻璃胶囊（内容区主按钮、调用方着色按钮）静止态经
///   [fushiGlassButtonRestSettings] 去掉高光边，高光只在按压时出现。
///
/// 高度与字号见 [FushiAppleButtonMetrics]（iOS 44 / 34、macOS 28 / 24 / 22）。
/// 圆角恒为全胶囊。
/// [style] 里能映射的字段（前景 / 背景色、内边距、最小 / 固定尺寸、字体）照用，
/// 其余忽略。
Widget _glassButton(
  BuildContext context, {
  required _FushiButtonKind kind,
  required VoidCallback? onPressed,
  required VoidCallback? onLongPress,
  required ValueChanged<bool>? onHover,
  required ValueChanged<bool>? onFocusChange,
  required ButtonStyle? style,
  required FocusNode? focusNode,
  required bool autofocus,
  required Widget? icon,
  required Widget? label,
  required IconAlignment? iconAlignment,
  FushiButtonSize? size,
  bool destructive = false,
  bool overImage = false,
}) {
  final ThemeData theme = Theme.of(context);
  final FushiAppleColors apple = appleColorsOf(context);
  final FushiAppleButtonMetrics metrics = FushiAppleButtonMetrics.of(
    context,
    size,
  );
  final bool enabled = onPressed != null || onLongPress != null;
  final Set<WidgetState> resolveStates = enabled
      ? const <WidgetState>{}
      : const <WidgetState>{WidgetState.disabled};

  final Color? styleBg = style?.backgroundColor?.resolve(resolveStates);
  final Color? styleFg = style?.foregroundColor?.resolve(resolveStates);
  final bool customBg = styleBg != null && styleBg.a > 0;
  final bool sheetAction = FushiDialogActionScope.of(context);
  final bool headerAction = FushiSheetHeaderActionScope.of(context);
  // 用户 2026-10-12：「所有组件都要遵循原有的 Cupertino」——内容区文字按钮
  // = `.plain`（无底强调色字），tonal / outlined = `.bordered`（灰底强调色
  // 字）。alert / sheet 动作区与调用方着色的按钮仍走玻璃胶囊。
  final bool contentArea = !customBg && !sheetAction && !headerAction;
  final bool plain = kind == _FushiButtonKind.text && contentArea;
  final bool bordered =
      (kind == _FushiButtonKind.tonal || kind == _FushiButtonKind.outlined) &&
      contentArea;

  Color? tint;
  Color fg;
  FontWeight weight = FontWeight.w500;
  switch (kind) {
    case _FushiButtonKind.filled:
      tint = apple.accent;
      fg = apple.onAccent;
      weight = FontWeight.w600;
    case _FushiButtonKind.tonal:
    case _FushiButtonKind.outlined:
      fg = bordered ? apple.accent : apple.label;
    case _FushiButtonKind.text:
      // plain 强调色字；动作区玻璃胶囊里 label 色字。
      fg = plain ? apple.accent : apple.label;
  }
  if (customBg) {
    tint = styleBg;
    if (kind == _FushiButtonKind.text) fg = Colors.white;
  }
  // 破坏性操作（删除 / 退出登录）：systemRed 字，底不变。
  if (destructive) fg = apple.destructive;
  // 压在图片 / hero 上的主按钮（Apple TV「播放」）：固定白底黑字的
  // prominent 玻璃——单色强调色在浅色下是黑胶囊，压在 hero 黑渐变上看不见。
  if (overImage && kind == _FushiButtonKind.filled) {
    tint = Colors.white;
    fg = Colors.black;
  }
  // alert / sheet 动作区的主操作 = UIAlertController 的 preferredAction：
  // 与其余按钮同一枚中性洗色底，只把字加粗（label 色），不着强调色
  // （库 GlassAlertPlatter 在 iOS 27 模拟器上实测；用户 2026-11-24 选定）。
  if (sheetAction &&
      kind == _FushiButtonKind.filled &&
      !customBg &&
      !overImage) {
    tint = null;
    fg = destructive ? apple.destructive : apple.label;
  }
  if (styleFg != null) fg = styleFg;
  if (!enabled) {
    // iOS 禁用态：主按钮褪成中性灰玻璃，文字一律 tertiaryLabel。
    fg = apple.tertiaryLabel;
    if (kind == _FushiButtonKind.filled) tint = null;
  }

  final double height = metrics.height;
  final EdgeInsetsGeometry padding =
      style?.padding?.resolve(resolveStates) ??
      EdgeInsets.symmetric(
        horizontal: plain
            ? metrics.plainHorizontalPadding
            : metrics.horizontalPadding,
        // 高度只是下限：大字号 / 折行时按钮长高，字与边之间留住这点距离。
        vertical: height / 12,
      );
  final Size? minimumSize = style?.minimumSize?.resolve(resolveStates);
  final Size? fixedSize = style?.fixedSize?.resolve(resolveStates);

  final TextStyle textStyle =
      fushiAppleButtonTextStyle(context, prominent: weight == FontWeight.w600)
          .copyWith(fontSize: metrics.fontSize)
          .merge(style?.textStyle?.resolve(resolveStates))
          .copyWith(color: fg);
  Widget content;
  if (icon != null && label != null) {
    final bool trailing = iconAlignment == IconAlignment.end;
    final List<Widget> parts = <Widget>[
      icon,
      SizedBox(width: metrics.iconGap),
      Flexible(child: label),
    ];
    content = Row(
      mainAxisSize: MainAxisSize.min,
      children: trailing ? parts.reversed.toList() : parts,
    );
  } else {
    content = label ?? icon ?? const SizedBox.shrink();
  }
  content = IconTheme.merge(
    data: IconThemeData(color: fg, size: metrics.iconSize),
    child: DefaultTextStyle.merge(
      style: textStyle,
      maxLines: headerAction ? 1 : 2,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      child: Padding(padding: padding, child: content),
    ),
  );
  final double minHeight =
      fixedSize?.height ??
      (minimumSize != null && minimumSize.height > 0
          ? minimumSize.height
          : (plain ? (metrics.height < 44 ? metrics.height : 44) : height));
  content = ConstrainedBox(
    constraints: BoxConstraints(
      minWidth: fixedSize?.width ?? minimumSize?.width ?? (plain ? 0 : height),
      minHeight: minHeight,
    ),
    child: Center(widthFactor: 1, heightFactor: 1, child: content),
  );

  if (plain) {
    return FushiPlainButton(
      onPressed: onPressed,
      onLongPress: onLongPress,
      onHover: onHover,
      onFocusChange: onFocusChange,
      focusNode: focusNode,
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(minHeight / 2),
      child: content,
    );
  }
  if (sheetAction || headerAction) {
    // sheet 导航栏两端（取消 / 主操作）同样是平填充胶囊：压在 sheet 面板上
    // 的玻璃胶囊会画出一圈折射 / 吸收描边，看着像包了一道边（用户
    // 2026-11-24「这包边有点怪」）。主操作强调色实底，取消中性洗色底。
    // alert / sheet 动作区 = UIAlertController 的平填充胶囊
    // （`_UIAlertControllerFilledBackgroundView`，库 GlassAlertPlatter 在
    // iOS 26 / 27 模拟器上实测）：不是玻璃，静止时没有任何高光边 / 折射。
    // 主操作强调色实底 + onAccent 字，调用方着色的按调用方底色，其余（取消 /
    // 破坏性）中性洗色底 + label / systemRed 字；禁用态底保留、字褪色。
    final Color fill = enabled && tint != null
        ? tint
        : fushiAppleActionWash(context);
    return FushiPlainButton(
      onPressed: onPressed,
      onLongPress: onLongPress,
      onHover: onHover,
      onFocusChange: onFocusChange,
      focusNode: focusNode,
      autofocus: autofocus,
      borderRadius: BorderRadius.circular((fixedSize?.height ?? minHeight) / 2),
      fill: fill,
      child: content,
    );
  }
  if (bordered || (tint == null && !customBg)) {
    // 只剩禁用的主按钮会走到这里（tint 在禁用时被清空）：iOS
    // `.borderedProminent` 禁用态是灰底 + tertiaryLabel 字，不是一枚透明玻璃。
    // `.bordered`：灰底实色胶囊（禁用态底保留、字褪成 tertiaryLabel）；
    // 悬停底色与按下变淡见 [FushiPlainButton]。
    return FushiPlainButton(
      onPressed: onPressed,
      onLongPress: onLongPress,
      onHover: onHover,
      onFocusChange: onFocusChange,
      focusNode: focusNode,
      autofocus: autofocus,
      borderRadius: BorderRadius.circular((fixedSize?.height ?? minHeight) / 2),
      fill: apple.tertiaryFill,
      child: content,
    );
  }

  // 液态玻璃胶囊：filled = `.glassProminent` 强调色着色玻璃，调用方着色按钮
  // = 着色玻璃；静止态无高光边（[fushiGlassButtonRestSettings]），按压 /
  // 拉伸 / 高光由库的 GlassButton 自己做；焦点环 + Enter →
  // ActivateIntent 由它内置的 GlassFocusRegion 接上。内容区多是平底，按钮
  // 各自 useOwnLayer 取背景折射。
  // 已经浮在另一枚玻璃面（批量操作栏、迷你条、悬浮工具条）里时不再另起
  // 一层折射：交给库的嵌套 vibrancy 路径（半透明着色 + 高光边，iOS 26 玻璃
  // 工具条里的按钮就是这样），避免玻璃套玻璃的双重模糊。
  final bool nested =
      context
          .dependOnInheritedWidgetOfExactType<InheritedLiquidGlass>()
          ?.avoidsRefraction ??
      false;
  final bool dark = theme.colorScheme.brightness == Brightness.dark;
  Widget button = GlassButton.custom(
    onTap: onPressed ?? () {},
    enabled: enabled,
    // 只有主按钮（及调用方着色）是有色玻璃；其余一律无色透明玻璃。着色走
    // [fushiButtonGlassSettings]，不用库的 `prominent`：它把 lightIntensity 抬到至少 0.3，
    // 静止态会画出一圈白边。
    settings: fushiButtonGlassSettings(context, tint: tint),
    quality: fushiGlassQuality(context),
    useOwnLayer: !nested,
    // Messages「Edit」胶囊同参：按下拖出按钮外仍保持按压态，浅色按压有
    // 均匀提亮、深色只靠高光。
    persistPressOnDrag: true,
    ambientBaseLight: dark ? 0.0 : 0.25,
    shape: LiquidRoundedSuperellipse(
      borderRadius: (fixedSize?.height ?? minHeight) / 2,
    ),
    focusNode: focusNode,
    autofocus: autofocus,
    child: content,
  );
  if (onLongPress != null) {
    button = GestureDetector(onLongPress: onLongPress, child: button);
  }
  if (onHover != null) {
    button = MouseRegion(
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: button,
    );
  }
  if (onFocusChange != null) {
    button = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: onFocusChange,
      child: button,
    );
  }
  return FushiMenuTriggerHost(child: button);
}

/// Apple 按钮文字：移动 17 / 桌面 15（iOS body / macOS 控件字号），
/// [prominent]（强调色主按钮）semibold，其余 medium。颜色由调用方补。
TextStyle fushiAppleButtonTextStyle(
  BuildContext context, {
  bool prominent = false,
}) {
  final bool compact = fushiAppleCompact(context);
  final double macScale = fushiAppleMacScale(context);
  return (Theme.of(context).textTheme.labelLarge ?? const TextStyle()).copyWith(
    fontSize: compact ? 15 * macScale : 17,
    fontWeight: prominent ? FontWeight.w600 : FontWeight.w500,
  );
}

/// iOS `.bordered` / `.borderedProminent` 胶囊按钮（内容层实色，不是玻璃）：
/// [prominent] = 强调色底 + onAccent 字 semibold，否则 tertiaryFill 灰底 +
/// 强调色字；禁用态底保留、字褪成 tertiaryLabel。高度见
/// [FushiAppleButtonMetrics]（[size] 档；iOS 44 / 34、macOS 28 / 24），
/// 本体是 [CupertinoButton]（经 [FushiPlainButton]），焦点环 + Enter →
/// ActivateIntent 同 plain 按钮。[trailing] 画在标签之后（如 pull-down 的
/// chevron）。
Widget fushiAppleBorderedButton(
  BuildContext context, {
  required bool prominent,
  required VoidCallback? onPressed,
  required Widget label,
  Widget? icon,
  Widget? trailing,
  FocusNode? focusNode,
  bool autofocus = false,
  String? semanticLabel,
  FushiButtonSize? size,
}) {
  final FushiAppleColors apple = appleColorsOf(context);
  final FushiAppleButtonMetrics metrics = FushiAppleButtonMetrics.of(
    context,
    size,
  );
  final bool enabled = onPressed != null;
  final Color fg = !enabled
      ? apple.tertiaryLabel
      : (prominent ? apple.onAccent : apple.accent);
  final double height = metrics.height;
  final double gap = metrics.iconGap;
  final TextStyle textStyle = fushiAppleButtonTextStyle(
    context,
    prominent: prominent,
  ).copyWith(fontSize: metrics.fontSize, color: fg);
  final bool compact = fushiAppleCompact(context);
  final double macScale = fushiAppleMacScale(context);
  final Widget content = IconTheme.merge(
    data: IconThemeData(color: fg, size: metrics.iconSize),
    child: DefaultTextStyle.merge(
      style: textStyle,
      maxLines: 2,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: metrics.horizontalPadding,
          vertical: compact ? 1.5 * macScale : 3,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[icon, SizedBox(width: gap)],
            Flexible(child: label),
            if (trailing != null) ...<Widget>[SizedBox(width: gap), trailing],
          ],
        ),
      ),
    ),
  );
  return FushiPlainButton(
    onPressed: onPressed,
    focusNode: focusNode,
    autofocus: autofocus,
    semanticLabel: semanticLabel,
    borderRadius: BorderRadius.circular(height / 2),
    fill: prominent && enabled ? apple.accent : apple.tertiaryFill,
    child: ConstrainedBox(
      constraints: BoxConstraints(minWidth: height, minHeight: height),
      child: Center(widthFactor: 1, heightFactor: 1, child: content),
    ),
  );
}

/// MD3 破坏性按钮：error 色前景（描边按钮连描边一起），调用方 style 里显式
/// 给了的前景 / 描边优先；禁用态交回按钮默认。
ButtonStyle _md3DestructiveStyle(
  BuildContext context,
  ButtonStyle? style, {
  required bool outlined,
}) {
  final ColorScheme cs = Theme.of(context).colorScheme;
  final ButtonStyle base = style ?? const ButtonStyle();
  return base.copyWith(
    foregroundColor:
        base.foregroundColor ??
        WidgetStateProperty.resolveWith<Color?>(
          (Set<WidgetState> states) =>
              states.contains(WidgetState.disabled) ? null : cs.error,
        ),
    side: outlined
        ? (base.side ??
              WidgetStateProperty.resolveWith<BorderSide?>(
                (Set<WidgetState> states) =>
                    states.contains(WidgetState.disabled)
                    ? null
                    : BorderSide(color: cs.error),
              ))
        : base.side,
  );
}

/// 直接用 [CupertinoButton] 的地方必须包的一层：禁用时它仍注册点按识别器，读屏
/// 树上留着一个点了没反应的 tap 动作，也不报 disabled。[AbsorbPointer] 连同动作
/// 一起去掉（层恒在，启停切换不重挂按钮、不丢焦点），[Semantics] 报启用状态。
class FushiCupertinoButtonGate extends StatelessWidget {
  const FushiCupertinoButtonGate({
    super.key,
    required this.enabled,
    this.label,
    required this.child,
  });

  final bool enabled;

  /// 按钮的读屏名称；null = 由内容自己给。
  final String? label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    enabled: enabled,
    label: label,
    child: AbsorbPointer(absorbing: !enabled, child: child),
  );
}

/// iOS 的 `.plain` / `.bordered` / `.borderedProminent` 按钮：cupertino_ui 的
/// [CupertinoButton]（按下整体变淡、键盘焦点描边、[ActivateIntent] 都由它做）。
/// [fill] = 实色底，null = 无底。这里只补它没有的几项：桌面悬停底色、enabled /
/// 名称语义、把父级的最小约束传给 [child]，以及菜单形变宿主。
class FushiPlainButton extends StatefulWidget {
  const FushiPlainButton({
    super.key,
    required this.onPressed,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.focusNode,
    this.autofocus = false,
    required this.borderRadius,
    required this.child,
    this.semanticLabel,
    this.fill,
  });

  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onHover;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  final bool autofocus;
  final BorderRadius borderRadius;
  final String? semanticLabel;
  final Widget child;

  /// 实色按钮底（iOS `.bordered` / `.borderedProminent`）；null = plain 无底。
  final Color? fill;

  @override
  State<FushiPlainButton> createState() => _FushiPlainButtonState();
}

class _FushiPlainButtonState extends State<FushiPlainButton> {
  final _MinConstraintsLink _link = _MinConstraintsLink();
  bool _hovered = false;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
    widget.onHover?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    final bool enabled = widget.onPressed != null || widget.onLongPress != null;
    final Color? fill = widget.fill;
    final Color? background = !enabled || !_hovered
        ? fill
        : (fill == null
              ? apple.tertiaryFill
              : Color.alphaBlend(
                  _appleStateOverlay(context, fill).withValues(alpha: 0.08),
                  fill,
                ));
    return FushiMenuTriggerHost(
      child: FushiCupertinoButtonGate(
        enabled: enabled,
        label: widget.semanticLabel,
        child: MouseRegion(
          onEnter: enabled ? (_) => _setHovered(true) : null,
          onExit: (_) => _setHovered(false),
          child: _MinConstraintsSource(
            link: _link,
            child: CupertinoButton(
              onPressed: widget.onPressed,
              onLongPress: widget.onLongPress,
              onFocusChange: widget.onFocusChange,
              focusNode: widget.focusNode,
              autofocus: widget.autofocus,
              mouseCursor: enabled ? SystemMouseCursors.click : null,
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              borderRadius: widget.borderRadius,
              color: background,
              // 禁用态底保留，字色由内容自己褪成 tertiaryLabel。
              disabledColor: fill ?? Colors.transparent,
              focusColor: apple.accent,
              // CupertinoButton 会把内容的默认字色 / 字号换成强调色 17pt；这里的
              // 内容自带排版，继承按钮外面的默认样式。
              child: DefaultTextStyle.of(context).wrap(
                context,
                IconTheme(
                  data: IconTheme.of(context),
                  child: _MinConstraintsChild(link: _link, child: widget.child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 悬停 / 按下叠在 [fill] 上的颜色：实底取反差色，半透明灰底（`.bordered`）取
/// label 色（浅色压暗、深色提亮）。
Color _appleStateOverlay(BuildContext context, Color fill) =>
    fill.a > 0.5 ? appleOnAccent(fill) : appleColorsOf(context).label;

/// [CupertinoButton] 用 Align 放内容，父级的最小约束（拉伸列里的整行、网格格子）
/// 到内容处就丢了，整行按钮会缩成内容宽再居中。[_MinConstraintsSource] 在按钮外
/// 记下最小约束，[_MinConstraintsChild] 在按钮里还给内容。只管布局，不画东西。
class _MinConstraintsLink {
  _RenderMinConstraintsChild? child;
}

class _MinConstraintsSource extends SingleChildRenderObjectWidget {
  const _MinConstraintsSource({
    required this.link,
    required Widget super.child,
  });

  final _MinConstraintsLink link;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMinConstraintsSource(link);
}

class _RenderMinConstraintsSource extends RenderProxyBox {
  _RenderMinConstraintsSource(this._link);

  final _MinConstraintsLink _link;

  @override
  void performLayout() {
    // 最小约束变了而最大约束没变时，中间的 Align 不会重排内容，所以要在布局
    // 回调里显式标脏。
    invokeLayoutCallback<BoxConstraints>((BoxConstraints constraints) {
      _link.child?.minimum = constraints.smallest;
    });
    super.performLayout();
  }
}

class _MinConstraintsChild extends SingleChildRenderObjectWidget {
  const _MinConstraintsChild({required this.link, required Widget super.child});

  final _MinConstraintsLink link;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMinConstraintsChild(link);
}

class _RenderMinConstraintsChild extends RenderProxyBox {
  _RenderMinConstraintsChild(this._link);

  final _MinConstraintsLink _link;
  Size _minimum = Size.zero;

  set minimum(Size value) {
    if (_minimum == value) return;
    _minimum = value;
    markNeedsLayout();
  }

  BoxConstraints _inner(BoxConstraints constraints) => constraints.copyWith(
    minWidth: constraints.constrainWidth(_minimum.width),
    minHeight: constraints.constrainHeight(_minimum.height),
  );

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _link.child = this;
  }

  @override
  void detach() {
    if (identical(_link.child, this)) _link.child = null;
    super.detach();
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      super.computeDryLayout(_inner(constraints));

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => super.computeDryBaseline(_inner(constraints), baseline);

  @override
  void performLayout() {
    final RenderBox? content = child;
    if (content == null) {
      size = constraints.smallest;
      return;
    }
    content.layout(_inner(constraints), parentUsesSize: true);
    size = content.size;
  }
}

/// 库 [GlassButton] 的实色面（`GlassSurfaceStyle.solid`，零着色器）：内容层的
/// 裸字形钮（[fill] 为 null，按下 / 悬停浮出 label 色半透明高亮）与 chip
/// （[fill] = 实色胶囊）共用。按压缩放、焦点环、Enter → ActivateIntent、语义节点
/// 都由库做；禁用态由库整体降到 50%，所以内容**不要**再自己褪色。减弱动态效果下
/// 不缩放。
///
/// [extent] = 正方形边长（null = 随内容）；[selected] 为 null 时不报选中语义；
/// [focusable] 为 false 时不自带焦点节点（外层已有焦点目标）。
Widget fushiAppleSolidButton(
  BuildContext context, {
  required VoidCallback? onPressed,
  required LiquidShape shape,
  required Widget child,
  Color? fill,
  double? extent,
  double pressScale = FushiMotion.pressScale,
  String? semanticLabel,
  bool? selected,
  FocusNode? focusNode,
  bool autofocus = false,
  bool focusable = true,
}) {
  return FushiMenuTriggerHost(
    child: GlassButton.custom(
      // 库的 GlassFocusRegion 只在 initState 取一次 focusNode；换节点时重建。
      key: ValueKey<FocusNode?>(focusNode),
      onTap: onPressed ?? () {},
      enabled: onPressed != null,
      surfaceStyle: GlassSurfaceStyle.solid,
      style: fill == null
          ? GlassButtonStyle.transparent
          : GlassButtonStyle.prominent,
      color: fill,
      pressLightColor: fill == null
          ? appleColorsOf(context).label
          : _appleStateOverlay(context, fill),
      ambientBaseLight: 0.14,
      interactionScale: fushiMotionEnabled(context) ? pressScale : 1,
      // 这些钮常在滚动列表 / 横滑条里，拖动时不跟手拉伸。
      stretch: 0,
      shape: shape,
      width: extent,
      height: extent,
      focusNode: focusNode,
      autofocus: autofocus,
      canRequestFocus: focusable,
      isSelected: selected,
      label: semanticLabel ?? '',
      child: child,
    ),
  );
}

/// MD3 按钮族的 M3 Expressive 包装：本体是官方 M3E 按钮（主题工厂给 Filled /
/// Outlined / Text / Elevated 开了 material3Expressive 变体），尺寸档 / 形状
/// 经 [ButtonStyle.sizeVariant] / [ButtonStyle.shapeVariant] 交给官方。
///
/// - 带尺寸档时在组件层叠回该档几何（[fushiButtonSizeStyle]）：主题里用户拍板
///   的默认档几何按解析顺序会盖掉官方的分档默认值。默认档（size == null）
///   用主题几何。
/// - 按压不走官方 M3E 的收圆角：[FushiButtonMorph] 固定住 shape（圆形全胶囊，
///   方形常驻 12 / 16 / 28），按下整枚鼓起再弹回。
Widget _md3MorphButton(
  BuildContext context, {
  required FushiButtonSize? size,
  required FushiButtonShape shape,
  required bool outlined,
  required bool enabled,
  required ButtonStyle? style,
  required FushiButtonMorphBuilder builder,
}) {
  final FushiButtonSize effective = size ?? FushiButtonSize.s;
  final ButtonStyle official = size != null
      ? fushiButtonSizeStyle(context, size, outlined: outlined, shape: shape)
      : ButtonStyle(
          sizeVariant: fushiButtonSizeVariant(effective),
          shapeVariant: fushiButtonShapeVariant(shape),
        );
  final ButtonStyle merged = style?.merge(official) ?? official;
  final ({bool squared, double squareRadius}) spec = fushiButtonMorphSpec(
    effective,
    shape,
  );
  // 外壳让菜单能从这枚按钮里长出、收回时并回来（流体形变）；不开菜单时原样画。
  return FushiMenuTriggerHost(
    child: FushiButtonMorph(
      enabled: enabled,
      style: merged,
      selected: spec.squared,
      selectedRadius: spec.squareRadius,
      builder: (BuildContext context, ButtonStyle? morphStyle) => builder(
        context,
        fushiStaticSquareShape(
          morphStyle,
          squared: spec.squared && !fushiMotionEnabled(context),
          radius: spec.squareRadius,
        ),
      ),
    ),
  );
}

/// 三种文字按钮共用的「进行中」（[FushiTextButton.busy]）。
Widget _withBusy({
  required bool? busy,
  required VoidCallback? onPressed,
  required Widget? icon,
  required Widget? label,
  required Widget? child,
  required Widget Function(
    BuildContext context,
    VoidCallback? onPressed,
    Widget? icon,
    Widget? label,
    Widget? child,
  )
  builder,
}) {
  Widget build(
    BuildContext context,
    VoidCallback? onPressed,
    Widget? icon,
    Widget? label,
    Widget? child,
  ) => builder(
    context,
    onPressed == null ? null : () => FushiActionOrigin.run(context, onPressed),
    icon,
    label,
    child,
  );
  if (busy == null) {
    return Builder(
      builder: (BuildContext context) =>
          build(context, onPressed, icon, label, child),
    );
  }
  return FushiBusyGate(
    busy: busy,
    builder:
        (BuildContext context, {required bool shown, required bool blocked}) {
          Widget? swap(Widget? content) => content == null
              ? null
              : FushiBusySwap(busy: shown, child: content);
          return AbsorbPointer(
            absorbing: blocked,
            child: build(
              context,
              // 不置灰、不丢焦点，只是点了没反应。
              blocked ? _ignorePress : onPressed,
              swap(icon),
              icon == null ? swap(label) : label,
              swap(child),
            ),
          );
        },
  );
}

void _ignorePress() {}

/// [TextButton] 的设计系统分派版。
class FushiTextButton extends StatelessWidget {
  const FushiTextButton({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.destructive = false,
    this.isSemanticButton = true,
    required this.child,
  }) : icon = null,
       label = null,
       iconAlignment = null,
       _withIcon = false;

  const FushiTextButton.icon({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.destructive = false,
    this.icon,
    required this.label,
    this.iconAlignment,
  }) : child = null,
       isSemanticButton = true,
       _withIcon = true;

  final VoidCallback? onPressed;

  /// 非 null = 会进入「进行中」的按钮：true 时图标位（没有图标就是整个标签）换成
  /// 转圈，宽高、配色与焦点都不变，这期间点了没有反应（见 [FushiBusyGate]）。
  final bool? busy;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onHover;
  final ValueChanged<bool>? onFocusChange;
  final ButtonStyle? style;
  final FocusNode? focusNode;
  final bool autofocus;
  final Clip? clipBehavior;
  final WidgetStatesController? statesController;

  /// M3 Expressive 尺寸档（XS 32 / S 40 / M 56 / L 96 / XL 136，只影响 MD3）。
  /// null = 主题默认（40 高胶囊，与改造前一致）。
  final FushiButtonSize? size;

  /// M3 Expressive 形状（只影响 MD3）：方形 = 按尺寸档常驻圆角矩形。
  final FushiButtonShape shape;
  final bool? isSemanticButton;
  final Widget? child;
  final Widget? icon;
  final Widget? label;
  final IconAlignment? iconAlignment;
  final bool _withIcon;

  /// 破坏性操作（删除 / 退出登录）：MD3 error 色字，Apple systemRed 字。
  final bool destructive;

  @override
  Widget build(BuildContext context) => _withBusy(
    busy: busy,
    onPressed: onPressed,
    icon: icon,
    label: label,
    child: child,
    builder: _build,
  );

  Widget _build(
    BuildContext context,
    VoidCallback? onPressed,
    Widget? icon,
    Widget? label,
    Widget? child,
  ) {
    if (isGlassDesign(context)) {
      return _glassButton(
        context,
        kind: _FushiButtonKind.text,
        size: size,
        onPressed: onPressed,
        onLongPress: onLongPress,
        onHover: onHover,
        onFocusChange: onFocusChange,
        style: style,
        focusNode: focusNode,
        autofocus: autofocus,
        icon: icon,
        label: _withIcon ? label : child,
        iconAlignment: iconAlignment,
        destructive: destructive,
      );
    }
    // MD3：官方 M3E 按钮 + 按压鼓起回弹（见 [_md3MorphButton]）。
    return _md3MorphButton(
      context,
      size: size,
      shape: shape,
      outlined: false,
      enabled: onPressed != null || onLongPress != null,
      style: destructive
          ? _md3DestructiveStyle(context, style, outlined: false)
          : style,
      builder: (BuildContext context, ButtonStyle? morphStyle) {
        if (_withIcon) {
          return TextButton.icon(
            onPressed: onPressed,
            onLongPress: onLongPress,
            onHover: onHover,
            onFocusChange: onFocusChange,
            style: morphStyle,
            focusNode: focusNode,
            autofocus: autofocus,
            clipBehavior: clipBehavior,
            statesController: statesController,
            icon: icon,
            label: label!,
            iconAlignment: iconAlignment,
          );
        }
        return TextButton(
          onPressed: onPressed,
          onLongPress: onLongPress,
          onHover: onHover,
          onFocusChange: onFocusChange,
          style: morphStyle,
          focusNode: focusNode,
          autofocus: autofocus,
          clipBehavior: clipBehavior ?? Clip.none,
          statesController: statesController,
          isSemanticButton: isSemanticButton,
          child: child!,
        );
      },
    );
  }
}

enum _FilledVariant { filled, tonal }

/// [FilledButton] 的设计系统分派版（含 `.icon` / `.tonal` / `.tonalIcon`）。
class FushiFilledButton extends StatelessWidget {
  const FushiFilledButton({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior = Clip.none,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.overImage = false,
    required this.child,
  }) : icon = null,
       label = null,
       iconAlignment = null,
       _withIcon = false,
       _variant = _FilledVariant.filled;

  const FushiFilledButton.icon({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior = Clip.none,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.overImage = false,
    this.icon,
    required this.label,
    this.iconAlignment,
  }) : child = null,
       _withIcon = true,
       _variant = _FilledVariant.filled;

  const FushiFilledButton.tonal({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior = Clip.none,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.overImage = false,
    required this.child,
  }) : icon = null,
       label = null,
       iconAlignment = null,
       _withIcon = false,
       _variant = _FilledVariant.tonal;

  const FushiFilledButton.tonalIcon({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior = Clip.none,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.overImage = false,
    required Widget this.icon,
    required this.label,
    this.iconAlignment,
  }) : child = null,
       _withIcon = true,
       _variant = _FilledVariant.tonal;

  final VoidCallback? onPressed;

  /// 非 null = 会进入「进行中」的按钮：true 时图标位（没有图标就是整个标签）换成
  /// 转圈，宽高、配色与焦点都不变，这期间点了没有反应（见 [FushiBusyGate]）。
  final bool? busy;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onHover;
  final ValueChanged<bool>? onFocusChange;
  final ButtonStyle? style;
  final FocusNode? focusNode;
  final bool autofocus;
  final Clip clipBehavior;
  final WidgetStatesController? statesController;

  /// M3 Expressive 尺寸档（XS 32 / S 40 / M 56 / L 96 / XL 136，只影响 MD3）。
  /// null = 主题默认（40 高胶囊，与改造前一致）。
  final FushiButtonSize? size;

  /// M3 Expressive 形状（只影响 MD3）：方形 = 按尺寸档常驻圆角矩形。
  final FushiButtonShape shape;
  final Widget? child;
  final Widget? icon;
  final Widget? label;
  final IconAlignment? iconAlignment;
  final bool _withIcon;

  /// 压在图片 / hero 上的主按钮（Apple TV 播放钮）：Apple 下固定白底黑字的
  /// 玻璃胶囊；MD3 不变。
  final bool overImage;
  final _FilledVariant _variant;

  @override
  Widget build(BuildContext context) => _withBusy(
    busy: busy,
    onPressed: onPressed,
    icon: icon,
    label: label,
    child: child,
    builder: _build,
  );

  Widget _build(
    BuildContext context,
    VoidCallback? onPressed,
    Widget? icon,
    Widget? label,
    Widget? child,
  ) {
    final bool tonal = _variant == _FilledVariant.tonal;
    if (isGlassDesign(context)) {
      return _glassButton(
        context,
        kind: tonal ? _FushiButtonKind.tonal : _FushiButtonKind.filled,
        size: size,
        onPressed: onPressed,
        onLongPress: onLongPress,
        onHover: onHover,
        onFocusChange: onFocusChange,
        style: style,
        focusNode: focusNode,
        autofocus: autofocus,
        icon: icon,
        label: _withIcon ? label : child,
        iconAlignment: iconAlignment,
        overImage: overImage,
      );
    }
    // MD3：官方 M3E 按钮 + 按压鼓起回弹（见 [_md3MorphButton]）。
    return _md3MorphButton(
      context,
      size: size,
      shape: shape,
      outlined: false,
      enabled: onPressed != null || onLongPress != null,
      style: style,
      builder: (BuildContext context, ButtonStyle? morphStyle) =>
          _buildMaterial(
            tonal,
            morphStyle,
            statesController,
            onPressed,
            icon,
            label,
            child,
          ),
    );
  }

  Widget _buildMaterial(
    bool tonal,
    ButtonStyle? style,
    WidgetStatesController? statesController,
    VoidCallback? onPressed,
    Widget? icon,
    Widget? label,
    Widget? child,
  ) {
    if (_withIcon) {
      return tonal
          ? FilledButton.tonalIcon(
              onPressed: onPressed,
              onLongPress: onLongPress,
              onHover: onHover,
              onFocusChange: onFocusChange,
              style: style,
              focusNode: focusNode,
              autofocus: autofocus,
              clipBehavior: clipBehavior,
              statesController: statesController,
              icon: icon!,
              label: label!,
              iconAlignment: iconAlignment,
            )
          : FilledButton.icon(
              onPressed: onPressed,
              onLongPress: onLongPress,
              onHover: onHover,
              onFocusChange: onFocusChange,
              style: style,
              focusNode: focusNode,
              autofocus: autofocus,
              clipBehavior: clipBehavior,
              statesController: statesController,
              icon: icon,
              label: label!,
              iconAlignment: iconAlignment,
            );
    }
    return tonal
        ? FilledButton.tonal(
            onPressed: onPressed,
            onLongPress: onLongPress,
            onHover: onHover,
            onFocusChange: onFocusChange,
            style: style,
            focusNode: focusNode,
            autofocus: autofocus,
            clipBehavior: clipBehavior,
            statesController: statesController,
            child: child,
          )
        : FilledButton(
            onPressed: onPressed,
            onLongPress: onLongPress,
            onHover: onHover,
            onFocusChange: onFocusChange,
            style: style,
            focusNode: focusNode,
            autofocus: autofocus,
            clipBehavior: clipBehavior,
            statesController: statesController,
            child: child,
          );
  }
}

/// 菜单触发器声明自己的可视形状（`FushiPopupMenuButton` / `FushiOverflowMenu`
/// 的 `child` 实现它）。MD3 下状态层（悬停 / 按压 / 焦点，含涟漪）按这个形状
/// 裁剪并叠在触发器之上，与可视胶囊同尺寸同圆角。实现方的布局边界必须就是
/// 可视形状本身（chip / 按钮作触发器时用 `MaterialTapTargetSize.shrinkWrap`，
/// 不留 48dp 点击区外边距）。
abstract interface class FushiShapedMenuTrigger {
  ShapeBorder menuTriggerShape(BuildContext context);
}

/// 按钮作菜单触发器（`onPressed: null`、点击交给外层菜单）时的 style：去掉
/// 48dp 点击区外边距，让布局边界 = 可视胶囊（见 [FushiShapedMenuTrigger]）。
const ButtonStyle kFushiMenuTriggerButtonStyle = ButtonStyle(
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// [OutlinedButton] 的设计系统分派版（含 `.icon`）。
class FushiOutlinedButton extends StatelessWidget
    implements FushiShapedMenuTrigger {
  const FushiOutlinedButton({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.destructive = false,
    required this.child,
  }) : icon = null,
       label = null,
       iconAlignment = null,
       _withIcon = false;

  const FushiOutlinedButton.icon({
    super.key,
    required this.onPressed,
    this.busy,
    this.onLongPress,
    this.onHover,
    this.onFocusChange,
    this.style,
    this.focusNode,
    this.autofocus = false,
    this.clipBehavior,
    this.statesController,
    this.size,
    this.shape = FushiButtonShape.round,
    this.destructive = false,
    this.icon,
    required this.label,
    this.iconAlignment,
  }) : child = null,
       _withIcon = true;

  final VoidCallback? onPressed;

  /// 非 null = 会进入「进行中」的按钮：true 时图标位（没有图标就是整个标签）换成
  /// 转圈，宽高、配色与焦点都不变，这期间点了没有反应（见 [FushiBusyGate]）。
  final bool? busy;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onHover;
  final ValueChanged<bool>? onFocusChange;
  final ButtonStyle? style;
  final FocusNode? focusNode;
  final bool autofocus;
  final Clip? clipBehavior;
  final WidgetStatesController? statesController;

  /// M3 Expressive 尺寸档（XS 32 / S 40 / M 56 / L 96 / XL 136，只影响 MD3）。
  /// null = 主题默认（40 高胶囊，与改造前一致）。
  final FushiButtonSize? size;

  /// M3 Expressive 形状（只影响 MD3）：方形 = 按尺寸档常驻圆角矩形。
  final FushiButtonShape shape;
  final Widget? child;
  final Widget? icon;
  final Widget? label;
  final IconAlignment? iconAlignment;
  final bool _withIcon;

  /// 破坏性操作（删除 / 退出登录）：MD3 error 色字与描边，Apple systemRed 字。
  final bool destructive;

  /// 作菜单触发器（onPressed 为 null、点击交给外层菜单）时的可视形状：
  /// [style] / 主题给的 shape，缺省 MD3 胶囊。
  @override
  ShapeBorder menuTriggerShape(BuildContext context) =>
      style?.shape?.resolve(const <WidgetState>{}) ??
      OutlinedButtonTheme.of(
        context,
      ).style?.shape?.resolve(const <WidgetState>{}) ??
      const StadiumBorder();

  @override
  Widget build(BuildContext context) => _withBusy(
    busy: busy,
    onPressed: onPressed,
    icon: icon,
    label: label,
    child: child,
    builder: _build,
  );

  Widget _build(
    BuildContext context,
    VoidCallback? onPressed,
    Widget? icon,
    Widget? label,
    Widget? child,
  ) {
    if (isGlassDesign(context)) {
      return _glassButton(
        context,
        kind: _FushiButtonKind.outlined,
        size: size,
        onPressed: onPressed,
        onLongPress: onLongPress,
        onHover: onHover,
        onFocusChange: onFocusChange,
        style: style,
        focusNode: focusNode,
        autofocus: autofocus,
        icon: icon,
        label: _withIcon ? label : child,
        iconAlignment: iconAlignment,
        destructive: destructive,
      );
    }
    // MD3：官方 M3E 按钮 + 按压鼓起回弹（见 [_md3MorphButton]）。
    return _md3MorphButton(
      context,
      size: size,
      shape: shape,
      outlined: true,
      enabled: onPressed != null || onLongPress != null,
      style: destructive
          ? _md3DestructiveStyle(context, style, outlined: true)
          : style,
      builder: (BuildContext context, ButtonStyle? morphStyle) {
        if (_withIcon) {
          return OutlinedButton.icon(
            onPressed: onPressed,
            onLongPress: onLongPress,
            onHover: onHover,
            onFocusChange: onFocusChange,
            style: morphStyle,
            focusNode: focusNode,
            autofocus: autofocus,
            clipBehavior: clipBehavior,
            statesController: statesController,
            icon: icon,
            label: label!,
            iconAlignment: iconAlignment,
          );
        }
        return OutlinedButton(
          onPressed: onPressed,
          onLongPress: onLongPress,
          onHover: onHover,
          onFocusChange: onFocusChange,
          style: morphStyle,
          focusNode: focusNode,
          autofocus: autofocus,
          clipBehavior: clipBehavior ?? Clip.none,
          statesController: statesController,
          child: child,
        );
      },
    );
  }
}

enum _IconButtonVariant { standard, filled, filledTonal, outlined }

/// [IconButton] 的设计系统分派版（含 `.filled` / `.filledTonal` / `.outlined`）。
class FushiIconButtonControl extends StatelessWidget {
  const FushiIconButtonControl({
    super.key,
    this.iconSize,
    this.visualDensity,
    this.padding,
    this.alignment,
    this.splashRadius,
    this.color,
    this.focusColor,
    this.hoverColor,
    this.highlightColor,
    this.splashColor,
    this.disabledColor,
    required this.onPressed,
    this.onHover,
    this.onLongPress,
    this.mouseCursor,
    this.focusNode,
    this.autofocus = false,
    this.tooltip,
    this.enableFeedback,
    this.constraints,
    this.style,
    this.paddedTapTarget = false,
    this.isSelected,
    this.selectedIcon,
    this.size,
    this.width = IconButtonWidthVariant.standard,
    this.shape = ButtonShapeVariant.round,
    required this.icon,
  }) : _variant = _IconButtonVariant.standard,
       toggleKeepsTonalFill = false;

  const FushiIconButtonControl.filled({
    super.key,
    this.iconSize,
    this.visualDensity,
    this.padding,
    this.alignment,
    this.splashRadius,
    this.color,
    this.focusColor,
    this.hoverColor,
    this.highlightColor,
    this.splashColor,
    this.disabledColor,
    required this.onPressed,
    this.onHover,
    this.onLongPress,
    this.mouseCursor,
    this.focusNode,
    this.autofocus = false,
    this.tooltip,
    this.enableFeedback,
    this.constraints,
    this.style,
    this.paddedTapTarget = false,
    this.isSelected,
    this.selectedIcon,
    this.size,
    this.width = IconButtonWidthVariant.standard,
    this.shape = ButtonShapeVariant.round,
    required this.icon,
  }) : _variant = _IconButtonVariant.filled,
       toggleKeepsTonalFill = false;

  const FushiIconButtonControl.filledTonal({
    super.key,
    this.iconSize,
    this.visualDensity,
    this.padding,
    this.alignment,
    this.splashRadius,
    this.color,
    this.focusColor,
    this.hoverColor,
    this.highlightColor,
    this.splashColor,
    this.disabledColor,
    required this.onPressed,
    this.onHover,
    this.onLongPress,
    this.mouseCursor,
    this.focusNode,
    this.autofocus = false,
    this.tooltip,
    this.enableFeedback,
    this.constraints,
    this.style,
    this.paddedTapTarget = false,
    this.isSelected,
    this.selectedIcon,
    this.size,
    this.width = IconButtonWidthVariant.standard,
    this.shape = ButtonShapeVariant.round,
    this.toggleKeepsTonalFill = false,
    required this.icon,
  }) : _variant = _IconButtonVariant.filledTonal;

  const FushiIconButtonControl.outlined({
    super.key,
    this.iconSize,
    this.visualDensity,
    this.padding,
    this.alignment,
    this.splashRadius,
    this.color,
    this.focusColor,
    this.hoverColor,
    this.highlightColor,
    this.splashColor,
    this.disabledColor,
    required this.onPressed,
    this.onHover,
    this.onLongPress,
    this.mouseCursor,
    this.focusNode,
    this.autofocus = false,
    this.tooltip,
    this.enableFeedback,
    this.constraints,
    this.style,
    this.paddedTapTarget = false,
    this.isSelected,
    this.selectedIcon,
    this.size,
    this.width = IconButtonWidthVariant.standard,
    this.shape = ButtonShapeVariant.round,
    required this.icon,
  }) : _variant = _IconButtonVariant.outlined,
       toggleKeepsTonalFill = false;

  final double? iconSize;
  final VisualDensity? visualDensity;
  final EdgeInsetsGeometry? padding;
  final AlignmentGeometry? alignment;
  final double? splashRadius;
  final Color? color;
  final Color? focusColor;
  final Color? hoverColor;
  final Color? highlightColor;
  final Color? splashColor;
  final Color? disabledColor;
  final VoidCallback? onPressed;
  final ValueChanged<bool>? onHover;
  final VoidCallback? onLongPress;
  final MouseCursor? mouseCursor;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? tooltip;
  final bool? enableFeedback;
  final BoxConstraints? constraints;
  final ButtonStyle? style;
  final bool? isSelected;
  final Widget? selectedIcon;
  final Widget icon;
  final _IconButtonVariant _variant;

  /// tonal 开关钮（[isSelected] 非 null）无论开关都铺 secondaryContainer：M3E tonal
  /// 图标按钮的 toggle 未选态默认退成 surfaceContainer，放在同为 surfaceContainer
  /// 的容器里（遥控卡主控制行）就只剩一个裸图标、和旁边的 tonal 钮不成组
  /// （BUG-3495）；开 / 关改由图标与 M3E 选中形状区分。只对 M3E 生效：Apple 的
  /// tonal 是中性灰底圆钮，未选与已选本就同色；墨水屏不套 Expressive 配色。
  final bool toggleKeepsTonalFill;

  /// 小按钮也给满 48 的命中区（列表行内、卡片角上的紧凑图标钮）：
  /// - MD3：`tapTargetSize: padded` 只扩命中区、不改视觉（不经 [constraints]——那会
  ///   让尺寸档退回主题 density、并被折成 minimumSize 把视觉也撑到 48）；
  /// - Apple 玻璃：按钮边长取 48（玻璃钮只读 `constraints.minWidth` 定边长，不认
  ///   `tapTargetSize`）。
  /// 调用方显式给了 [style] / [constraints] 时以调用方为准。
  final bool paddedTapTarget;

  /// M3 Expressive 尺寸档（只影响 MD3）。null = 按 [visualDensity] 推：
  /// compact → xSmall 32，其余 → small 40。
  final ButtonSizeVariant? size;

  /// 实际尺寸档：显式 [size]，否则 compact 密度 → xSmall，其余 → small。
  ButtonSizeVariant get _effectiveSize =>
      size ??
      (visualDensity == VisualDensity.compact
          ? ButtonSizeVariant.xSmall
          : ButtonSizeVariant.small);

  /// M3 Expressive 宽度变体（只影响 MD3）。
  final IconButtonWidthVariant width;

  /// M3 Expressive 形状变体（只影响 MD3）。
  final ButtonShapeVariant shape;

  @override
  Widget build(BuildContext context) {
    if (isGlassDesign(context)) return _buildGlass(context);
    final ButtonStyle? style =
        this.style ??
        (paddedTapTarget
            ? const ButtonStyle(tapTargetSize: MaterialTapTargetSize.padded)
            : null);
    // MD3 = 官方 M3 Expressive 图标按钮：主题工厂把
    // IconButtonThemeData.variant 设成 material3Expressive，尺寸档 / 宽度 /
    // 形状经 ButtonStyle 的变体字段交给官方默认样式，配色与各状态目标形状由
    // 官方实现；标准变体选中态补浅色底（[fushiSelectedTonalIconButtonStyle]），
    // 状态间的弹簧由 [FushiIconButtonSpring] 补齐。墨水屏主题不开 Expressive
    // 变体，保持 M3 原件。
    ButtonStyle? effective = style;
    if (!isEinkTheme(context)) {
      ButtonStyle variants = ButtonStyle(
        sizeVariant: _effectiveSize,
        iconButtonWidth: width,
        shapeVariant: shape,
        // 尺寸档已经把 compact 解释成 xSmall；不再让 VisualDensity 二次缩小。
        visualDensity: constraints != null ? null : VisualDensity.standard,
        // 减弱动态效果：形状切换瞬时完成，不跑补间。
        animationDuration: fushiMotionEnabled(context) ? null : Duration.zero,
      );
      if (_variant == _IconButtonVariant.standard) {
        variants = variants.merge(
          fushiSelectedTonalIconButtonStyle(
            Theme.of(context).colorScheme,
            foreground: color == null,
          ),
        );
      }
      if (toggleKeepsTonalFill && isSelected != null) {
        variants = variants.merge(
          _tonalToggleFillStyle(Theme.of(context).colorScheme),
        );
      }
      effective = style?.merge(variants) ?? variants;
    }
    // 装在填充槽里（返回圆胶囊 / 单按钮动作胶囊）：按钮 = 可见容器，尺寸与
    // 形状都取容器的（固定 shape 盖过官方的按压形变），state layer 与命中区
    // 撑满容器。
    final FushiFillSlot? slot = FushiFillSlot.maybeOf(context);
    if (slot != null) {
      final ButtonStyle fill = fushiFillSlotButtonStyle(
        slot.extent,
        slot.shape,
      );
      return _buildMaterial(effective == null ? fill : fill.merge(effective));
    }
    // 墨水屏 / 调用方自带固定形状：不形变。
    if (isEinkTheme(context) || style?.shape != null) {
      return _buildMaterial(effective);
    }
    // 官方 M3E 形变是定时补间、没有 M3E 弹簧：在官方按钮上补齐（见
    // [FushiIconButtonSpring]）。
    final ButtonStyle? base = effective;
    return FushiIconButtonSpring(
      size: _effectiveSize,
      shapeVariant: shape,
      selected: isSelected ?? false,
      builder: (BuildContext context, ButtonStyle? springStyle) =>
          _buildMaterial(springStyle == null ? base : springStyle.merge(base)),
    );
  }

  Widget _buildMaterial(ButtonStyle? style) => FushiElasticPress(
    enabled: onPressed != null || onLongPress != null,
    child: _buildOfficial(style),
  );

  Widget _buildOfficial(ButtonStyle? style) {
    switch (_variant) {
      case _IconButtonVariant.standard:
        return IconButton(
          iconSize: iconSize,
          visualDensity: visualDensity,
          padding: padding,
          alignment: alignment,
          splashRadius: splashRadius,
          color: color,
          focusColor: focusColor,
          hoverColor: hoverColor,
          highlightColor: highlightColor,
          splashColor: splashColor,
          disabledColor: disabledColor,
          onPressed: onPressed,
          onHover: onHover,
          onLongPress: onLongPress,
          mouseCursor: mouseCursor,
          focusNode: focusNode,
          autofocus: autofocus,
          tooltip: tooltip,
          enableFeedback: enableFeedback,
          constraints: constraints,
          style: style,
          isSelected: isSelected,
          selectedIcon: selectedIcon,
          icon: icon,
        );
      case _IconButtonVariant.filled:
        return IconButton.filled(
          iconSize: iconSize,
          visualDensity: visualDensity,
          padding: padding,
          alignment: alignment,
          splashRadius: splashRadius,
          color: color,
          focusColor: focusColor,
          hoverColor: hoverColor,
          highlightColor: highlightColor,
          splashColor: splashColor,
          disabledColor: disabledColor,
          onPressed: onPressed,
          onHover: onHover,
          onLongPress: onLongPress,
          mouseCursor: mouseCursor,
          focusNode: focusNode,
          autofocus: autofocus,
          tooltip: tooltip,
          enableFeedback: enableFeedback,
          constraints: constraints,
          style: style,
          isSelected: isSelected,
          selectedIcon: selectedIcon,
          icon: icon,
        );
      case _IconButtonVariant.filledTonal:
        return IconButton.filledTonal(
          iconSize: iconSize,
          visualDensity: visualDensity,
          padding: padding,
          alignment: alignment,
          splashRadius: splashRadius,
          color: color,
          focusColor: focusColor,
          hoverColor: hoverColor,
          highlightColor: highlightColor,
          splashColor: splashColor,
          disabledColor: disabledColor,
          onPressed: onPressed,
          onHover: onHover,
          onLongPress: onLongPress,
          mouseCursor: mouseCursor,
          focusNode: focusNode,
          autofocus: autofocus,
          tooltip: tooltip,
          enableFeedback: enableFeedback,
          constraints: constraints,
          style: style,
          isSelected: isSelected,
          selectedIcon: selectedIcon,
          icon: icon,
        );
      case _IconButtonVariant.outlined:
        return IconButton.outlined(
          iconSize: iconSize,
          visualDensity: visualDensity,
          padding: padding,
          alignment: alignment,
          splashRadius: splashRadius,
          color: color,
          focusColor: focusColor,
          hoverColor: hoverColor,
          highlightColor: highlightColor,
          splashColor: splashColor,
          disabledColor: disabledColor,
          onPressed: onPressed,
          onHover: onHover,
          onLongPress: onLongPress,
          mouseCursor: mouseCursor,
          focusNode: focusNode,
          autofocus: autofocus,
          tooltip: tooltip,
          enableFeedback: enableFeedback,
          constraints: constraints,
          style: style,
          isSelected: isSelected,
          selectedIcon: selectedIcon,
          icon: icon,
        );
    }
  }

  /// iOS 26 图标按钮：
  /// - 默认（[IconButton]）= `.plain`，无底 label 色图标，44 / 36 的触控区，
  ///   按下变淡——**不是玻璃**；选中（toggle）时是更亮的透明玻璃圆钮；
  /// - `.filled` = 强调色着色玻璃圆钮（`.glassProminent`），onAccent 图标；
  /// - `.filledTonal` / `.outlined` = `.bordered` 灰底圆钮（tertiaryFill 实色
  ///   底 + 强调色图标，内容层控件，不是玻璃）；toggle 选中时换
  ///   `.borderedProminent` 强调色底 + onAccent 图标。
  Widget _buildGlass(BuildContext context) {
    final BoxConstraints? glassConstraints =
        constraints ??
        (paddedTapTarget
            ? const BoxConstraints.tightFor(
                width: kMinInteractiveDimension,
                height: kMinInteractiveDimension,
              )
            : null);
    final FushiAppleColors apple = appleColorsOf(context);
    final bool compact = fushiAppleCompact(context);
    final double macScale = fushiAppleMacScale(context);
    final bool selected = isSelected ?? false;
    final bool enabled = onPressed != null || onLongPress != null;
    final Set<WidgetState> states = <WidgetState>{
      if (!enabled) WidgetState.disabled,
      if (selected) WidgetState.selected,
    };
    final Color? styleFg = style?.foregroundColor?.resolve(states);
    final Color? styleBg = style?.backgroundColor?.resolve(states);
    final bool customBg = styleBg != null && styleBg.a > 0;
    // `.filledTonal` / `.outlined`（调用方没给底色时）= `.bordered` 灰底圆钮。
    final bool bordered =
        !customBg &&
        (_variant == _IconButtonVariant.filledTonal ||
            _variant == _IconButtonVariant.outlined);
    // `.filled`、standard 的 toggle 选中态、调用方给了底色时画玻璃圆钮；
    // 其余无底。
    final bool raised =
        !bordered &&
        (_variant != _IconButtonVariant.standard || selected || customBg);
    // 只有 `.filled` 是强调色玻璃；toggle 选中态是「更亮一点的透明玻璃」
    // （Niratan / macOS 26 工具栏：选中不铺强调色），图标仍 label 色。
    // `.filled` 的 toggle 未选中时与 MD3 一样退成中性（这里 = 透明玻璃）。
    final bool prominent =
        _variant == _IconButtonVariant.filled && (isSelected ?? true);
    final Color fg = !enabled
        ? (disabledColor ?? apple.tertiaryLabel)
        : (styleFg ??
              color ??
              (prominent
                  ? apple.onAccent
                  : (bordered
                        ? (selected ? apple.onAccent : apple.accent)
                        : apple.label)));
    final Color? tint = (styleBg != null && styleBg.a > 0)
        ? styleBg
        : (prominent && enabled ? apple.accent : null);
    final double effectiveIconSize =
        iconSize ??
        style?.iconSize?.resolve(states) ??
        (compact ? 18 * macScale : 20);
    final double defaultExtent = compact ? 36 * macScale : 44;
    final double extent =
        glassConstraints?.minWidth != null && glassConstraints!.minWidth > 0
        ? glassConstraints.minWidth
        : (visualDensity == VisualDensity.compact
              ? defaultExtent - 8
              : defaultExtent);
    final Widget glyph = IconTheme.merge(
      data: IconThemeData(color: fg, size: effectiveIconSize),
      child: selected && selectedIcon != null ? selectedIcon! : icon,
    );

    Widget button;
    if (!raised) {
      button = FushiPlainButton(
        onPressed: onPressed,
        onLongPress: onLongPress,
        onHover: onHover,
        onFocusChange: null,
        focusNode: focusNode,
        autofocus: autofocus,
        borderRadius: BorderRadius.circular(extent / 2),
        semanticLabel: tooltip,
        fill: bordered
            ? (selected && enabled ? apple.accent : apple.tertiaryFill)
            : null,
        child: SizedBox(
          width: extent,
          height: extent,
          child: Center(child: glyph),
        ),
      );
    } else {
      button = FushiMenuTriggerHost(
        child: GlassButton.custom(
          onTap: onPressed ?? () {},
          enabled: enabled,
          // 静止态去掉 / 压低高光边：强调色圆钮全去，透明圆钮留一半作轮廓
          // （深色下它的填充几乎是透明的，全去就看不出是一枚按钮）。
          settings: tint != null
              ? fushiButtonGlassSettings(context, tint: tint)
              : fushiGlassButtonRestSettings(
                  fushiClearGlassSettings(context, lighter: selected),
                  rim: 0.5,
                ),
          quality: fushiGlassQuality(context),
          // 浮在别的玻璃面里时走库的嵌套 vibrancy（见 [_glassButton]）。
          useOwnLayer:
              !(context
                      .dependOnInheritedWidgetOfExactType<
                        InheritedLiquidGlass
                      >()
                      ?.avoidsRefraction ??
                  false),
          persistPressOnDrag: true,
          ambientBaseLight:
              Theme.of(context).colorScheme.brightness == Brightness.dark
              ? 0.0
              : 0.25,
          shape: const LiquidOval(),
          width: extent,
          height: extent,
          focusNode: focusNode,
          autofocus: autofocus,
          label: tooltip ?? '',
          child: glyph,
        ),
      );
      if (onLongPress != null) {
        button = GestureDetector(onLongPress: onLongPress, child: button);
      }
      if (onHover != null) {
        button = MouseRegion(
          onEnter: (_) => onHover!(true),
          onExit: (_) => onHover!(false),
          child: button,
        );
      }
    }
    if (tooltip != null && tooltip!.isNotEmpty) {
      button = FushiTooltip(message: tooltip, child: button);
    }
    return button;
  }
}

/// [FushiIconButtonControl.toggleKeepsTonalFill] 的 M3E 配色：secondaryContainer 底 +
/// onSecondaryContainer 前景，按压 / 聚焦 / 悬停叠同色状态层。
ButtonStyle _tonalToggleFillStyle(ColorScheme cs) {
  Color foreground(Set<WidgetState> states) =>
      states.contains(WidgetState.disabled)
      ? cs.onSurface.withValues(alpha: 0.38)
      : cs.onSecondaryContainer;
  return ButtonStyle(
    backgroundColor: WidgetStateProperty.resolveWith<Color?>(
      (Set<WidgetState> states) => states.contains(WidgetState.disabled)
          ? cs.onSurface.withValues(alpha: 0.12)
          : cs.secondaryContainer,
    ),
    foregroundColor: WidgetStateProperty.resolveWith<Color?>(foreground),
    overlayColor: WidgetStateProperty.resolveWith<Color?>((
      Set<WidgetState> states,
    ) {
      // 按下交回主题：Fushi 的按下反馈是 [FushiElasticPress] 的光。
      if (states.contains(WidgetState.pressed)) return null;
      final Color fg = foreground(states);
      if (states.contains(WidgetState.focused)) {
        return fg.withValues(alpha: 0.1);
      }
      if (states.contains(WidgetState.hovered)) {
        return fg.withValues(alpha: 0.08);
      }
      return null;
    }),
  );
}
