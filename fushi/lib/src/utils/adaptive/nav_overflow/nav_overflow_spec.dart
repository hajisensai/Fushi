import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart'
    show AdaptiveNavItem;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 悬浮胶囊**内部**交给相机模式条（`NavModeStripBar`）画的那一块（2026-10-23；
/// 2026-10-30 起 MD3 与 Apple 两套胶囊都接，见 [NavOverflowPalette]）。
///
/// 胶囊底色、圆角、投影、随滚动收起、右侧 FAB / 查词圆钮都仍由宿主
/// （MD3 `_MaterialFloatingBar` / Apple `_GlassTabCapsule`）画；模式条只负责
/// 胶囊里的这一排（[width] × [height]）。
class NavOverflowSpec {
  const NavOverflowSpec({
    required this.items,
    required this.indices,
    required this.currentIndex,
    required this.onSelect,
    required this.width,
    required this.height,
    this.focusIdPrefix,
  });

  /// 每一项登记进 FushiFocus 的焦点 id 前缀（宿主传 `nav-bar`，每一项是
  /// `<前缀>-<序号>`）。null = 不登记（只走 Flutter 自己的 Tab 遍历）。
  final String? focusIdPrefix;

  /// 第 [index] 个目的地的焦点 id；[focusIdPrefix] 为 null 时为 null。
  FushiFocusId? focusIdOf(int index) {
    final String? prefix = focusIdPrefix;
    return prefix == null ? null : FushiFocusId('$prefix-$index');
  }

  /// 底栏全部目的地（含已拆成 FAB 的查词，序号与 [currentIndex] 同一套）。
  final List<AdaptiveNavItem> items;

  /// 进胶囊的目的地序号，按视觉顺序（不含 FAB 那一项）。
  final List<int> indices;

  /// 当前选中的目的地序号；可能不在 [indices] 里（当前是 FAB 那一项）。
  final int currentIndex;

  /// 跳到某个目的地（参数是 [items] 的序号）。已带选中触觉与模块切换转场，
  /// 模式条直接调，不要再自己发触觉。
  final ValueChanged<int> onSelect;

  /// 胶囊内可用的宽与高（已扣掉胶囊左右内边距）。
  final double width;
  final double height;

  AdaptiveNavItem item(int index) => items[index];
}

/// 模式条的配色与形状语汇，按设计系统取（同一套交互，视觉随设计系统）。
///
/// - MD3：tertiary 一族；选中高亮是目的地的 M3E 专属多边形（[polygons]）。
/// - Apple：强调色 / label 一族；选中高亮是与 Apple 标签栏同款的中性 lens
///   （实色档高一阶底 / 玻璃档 label 透明 + 细高光边 + 柔和投影），选中图标着
///   强调色。M3E 多边形是 Material 3 Expressive 的形状语汇，Apple 不画。
@immutable
class NavOverflowPalette {
  const NavOverflowPalette({
    required this.apple,
    required this.content,
    required this.highlight,
    required this.onHighlight,
    this.highlightRim,
    this.highlightShadows,
  });

  /// 按 [context] 的设计系统取（墨水屏下 [isGlassDesign] 恒 false，走 MD3）。
  factory NavOverflowPalette.of(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (!isGlassDesign(context)) {
      return NavOverflowPalette(
        apple: false,
        content: scheme.onTertiaryContainer,
        highlight: scheme.tertiary,
        onHighlight: scheme.onTertiary,
      );
    }
    final FushiAppleColors apple = appleColorsOf(context);
    final bool dark = scheme.brightness == Brightness.dark;
    final bool solid = glassMaterialOf(context) == FushiGlassMaterial.off;
    return NavOverflowPalette(
      apple: true,
      content: apple.label,
      highlight: solid
          ? apple.tertiaryGroupedBackground
          : apple.label.withValues(alpha: dark ? 0.16 : 0.1),
      onHighlight: apple.accent,
      highlightRim: solid
          ? null
          : Border.all(
              color: Colors.white.withValues(alpha: dark ? 0.22 : 0.5),
              width: 0.8,
            ),
      highlightShadows: solid
          ? null
          : <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.35 : 0.12),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
    );
  }

  /// Apple 设计系统：高亮画圆 / 胶囊 lens，不画 M3E 多边形。
  final bool apple;

  /// MD3 画专属多边形（[navShapeOf]）；Apple 画圆。
  bool get polygons => !apple;

  /// 未选中图标的前景。
  final Color content;

  /// 选中高亮底与其上的选中图标色。
  final Color highlight;
  final Color onHighlight;

  /// Apple 玻璃档 lens 的细高光边与投影（实色档 / MD3 为 null）。
  final Border? highlightRim;
  final List<BoxShadow>? highlightShadows;
}
