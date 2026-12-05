import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';

/// 功能页按设计系统（M3E / Apple）区分的唯一入口（O2 skin-branch-leaks-into-features）。
///
/// 皮肤判据只有 [isGlassDesign]（墨水屏强制 M3E、读不到扩展按 M3E），它只许在
/// `utils/components/**`、`utils/adaptive/**` 里读；功能页需要两套设计系统时只有
/// 三种写法，棘轮 `test/widgets/glass/skin_branch_leak_ratchet_test.dart` 把组件层
/// 之外的判据读取（含转手的 bool 判据）按文件锁死、只减不增：
///
/// - 颜色：读 [FushiRoleColors] 的语义角色，不手写「Apple 取系统色 / MD3 取
///   ColorScheme」三元。
/// - 整块结构：页面级契约 + 两个实现，由 [FushiSkinSwitch]（widget）或
///   [fushiPresentBySkin]（弹出 sheet / 对话框这类命令式呈现）分派。两个实现各是
///   完整的一套，不在一个 build 里交错写 `if (apple)`。
/// - 其余差异（圆角、间距、控件形态）进公共组件本身——组件自带 M3E 与 Apple 两套。

/// 页面级契约的分派点：[material] 与 [apple] 是同一块 UI 的两套完整实现，按当前
/// 设计系统只建其中一个。功能页的「Apple 走 A、MD3 走 B」一律收成它，不读皮肤。
///
/// 本身与设计系统无关的纯分派层（不渲染任何控件外观）。
class FushiSkinSwitch extends StatelessWidget {
  const FushiSkinSwitch({
    super.key,
    required this.material,
    required this.apple,
  });

  /// 只在 Apple 下存在的一块（说明文字、导航栏按钮……），M3E 下不占位。
  const FushiSkinSwitch.appleOnly({super.key, required this.apple})
    : material = _absent;

  /// 只在 M3E（含墨水屏）下存在的一块，Apple 下不占位。
  const FushiSkinSwitch.materialOnly({super.key, required this.material})
    : apple = _absent;

  static Widget _absent(BuildContext _) => const SizedBox.shrink();

  /// M3E（含墨水屏）实现。
  final WidgetBuilder material;

  /// Apple（Cupertino / liquid glass）实现。
  final WidgetBuilder apple;

  @override
  Widget build(BuildContext context) =>
      isGlassDesign(context) ? apple(context) : material(context);
}

/// [FushiSkinSwitch] 的命令式版本：弹 sheet / 对话框 / 菜单这类「呈现」动作按设计
/// 系统选一套呈现器。只收返回 [Future] 的呈现动作，不当取值三元用。
Future<T> fushiPresentBySkin<T>(
  BuildContext context, {
  required Future<T> Function() material,
  required Future<T> Function() apple,
}) => isGlassDesign(context) ? apple() : material();

/// 页面级皮肤契约的标记接口：一块 UI 在 M3E 与 Apple 下的**全部**差异（版式取舍、
/// 圆角、间距、图标、哪套呈现器……）收成一个契约类型的两个实现，功能页经
/// [fushiSkinContractOf] 拿到当前设计系统那一份，只读契约成员，不读皮肤。
///
/// 契约成员按**设计决策**命名（`titleOverlaysChrome`、`resultCardRadius`、
/// `resumeFabEnabled`……），不暴露 `apple` / `glass` / `isMaterial` 这类皮肤布尔——
/// 那等于把 [isGlassDesign] 换个名字带出去（棘轮 `skin_branch_leak_ratchet_test`
/// 的「契约不转手皮肤布尔」一条守着）。
///
/// 本身与设计系统无关的纯类型标记（不渲染任何控件外观）。
abstract interface class FushiSkinContract {}

/// 按当前设计系统取页面级契约 [T] 的实现：[material]（M3E，含墨水屏）或 [apple]
/// （Cupertino / liquid glass）。与 [FushiSkinSwitch] 同一判据，区别只在交出的是
/// 契约对象而不是 widget——同一页里多处差异由一份契约统一回答。
T fushiSkinContractOf<T extends FushiSkinContract>(
  BuildContext context, {
  required T material,
  required T apple,
}) => isGlassDesign(context) ? apple : material;

/// 随设计系统解析的语义内容色：Apple 取系统色板（[appleColorsOf]），M3E（含墨水屏）
/// 取 [ColorScheme] 的对应角色。功能页要「次要文字色 / 强调色 / 危险色」时读这里，
/// 不再各自写 `isGlassDesign ? appleColorsOf(..).x : colorScheme.y`。
@immutable
class FushiRoleColors {
  const FushiRoleColors({
    required this.label,
    required this.secondaryLabel,
    required this.accent,
    required this.destructive,
    required this.warning,
    required this.success,
    required this.inlineAction,
    required this.pageBackground,
    required this.tertiaryLabel,
    required this.onAccent,
    required this.separator,
    required this.groupedSurface,
  });

  /// 主文字：Apple label / MD3 onSurface。
  final Color label;

  /// 次要文字、说明、图标：Apple secondaryLabel / MD3 onSurfaceVariant。
  final Color secondaryLabel;

  /// 强调色：Apple accent / MD3 primary。
  final Color accent;

  /// 危险 / 错误：Apple destructive / MD3 error。
  final Color destructive;

  /// 警示：Apple warning / MD3 tertiary。
  final Color warning;

  /// 成功 / 完成：Apple success / MD3 tertiary。
  final Color success;

  /// 列表行内可点的操作字形：Apple accent（iOS 列表行里的可点图标口径）/ MD3
  /// onSurfaceVariant（中性）。
  final Color inlineAction;

  /// 页面底：Apple groupedBackground / MD3 surface。
  final Color pageBackground;

  /// 第三级文字（行尾箭头、占位）：Apple tertiaryLabel / MD3 onSurfaceVariant。
  final Color tertiaryLabel;

  /// 强调色上的前景：Apple onAccent / MD3 onPrimary。
  final Color onAccent;

  /// 分隔线：Apple separator / MD3 outlineVariant。
  final Color separator;

  /// 页面底之上的成组面（工具栏、浮层、卡片底）：Apple secondaryGroupedBackground
  /// / MD3 surfaceContainer。
  final Color groupedSurface;

  static FushiRoleColors of(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (isGlassDesign(context)) {
      final FushiAppleColors apple = appleColorsOf(context);
      return FushiRoleColors(
        label: apple.label,
        secondaryLabel: apple.secondaryLabel,
        accent: apple.accent,
        destructive: apple.destructive,
        warning: apple.warning,
        success: apple.success,
        inlineAction: apple.accent,
        pageBackground: apple.groupedBackground,
        tertiaryLabel: apple.tertiaryLabel,
        onAccent: apple.onAccent,
        separator: apple.separator,
        groupedSurface: apple.secondaryGroupedBackground,
      );
    }
    return FushiRoleColors(
      label: scheme.onSurface,
      secondaryLabel: scheme.onSurfaceVariant,
      accent: scheme.primary,
      destructive: scheme.error,
      warning: scheme.tertiary,
      success: scheme.tertiary,
      inlineAction: scheme.onSurfaceVariant,
      pageBackground: scheme.surface,
      tertiaryLabel: scheme.onSurfaceVariant,
      onAccent: scheme.onPrimary,
      separator: scheme.outlineVariant,
      groupedSurface: scheme.surfaceContainer,
    );
  }
}

/// 语义色调 [tone] 的「着色底 + 前景」一对：M3E 是色调容器
/// （[FushiColorRoles.containerOf] / [FushiColorRoles.onContainerOf]），Apple 是 iOS
/// `.bordered` 着色（[FushiColorRoles.accentOf] 16% 底 + 同色字）。
({Color background, Color foreground}) fushiTintedColors(
  BuildContext context,
  FushiTone tone,
) {
  final ColorScheme cs = Theme.of(context).colorScheme;
  if (isGlassDesign(context)) {
    final Color accent = cs.accentOf(tone);
    return (background: accent.withValues(alpha: 0.16), foreground: accent);
  }
  return (background: cs.containerOf(tone), foreground: cs.onContainerOf(tone));
}
