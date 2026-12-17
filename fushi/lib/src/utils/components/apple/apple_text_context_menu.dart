import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassEditMenu;

/// Apple 设计系统的文本选区菜单（长按 / 右键）。只在 `isGlassDesign` 为真时由
/// `FushiTextContextMenu` 调进来；平台只决定同一套皮肤的形态：
///
/// - 触屏形态（[desktopForm] 为假）：`liquid_glass_widgets` 1.30 的 iOS 27 液态
///   玻璃编辑胶囊 [GlassEditMenu]（放不下的项收进纵向溢出菜单；用户 2026-12-16
///   「液态玻璃新组件都用」）。画质跟 `FushiGlassScope` 给的 GlassTheme（唯一判据
///   `glassMaterialOf`），减弱动效跟它挂的 GlassAccessibilityScope。默认项的名字由
///   库经 SDK 的 CupertinoLocalizations 取——app 各窗口入口挂的
///   `LegacyDesignCompatibility` 把 cupertino_ui 的本地化桥给它。
/// - 桌面形态：macOS 纵向上下文菜单（cupertino_ui 自适应工具条在桌面平台给的
///   就是它）。库没有对应件：[GlassEditMenu] 是 iOS 的横向编辑胶囊。
///
/// [anchors] 已换算到菜单所在 Overlay 的本地坐标（`textContextMenuAnchorsInOverlay`）。
class AppleTextContextMenu extends StatelessWidget {
  /// 用已换算好的锚点与菜单项建菜单。
  const AppleTextContextMenu({
    super.key,
    required this.anchors,
    required this.buttonItems,
    required this.desktopForm,
  });

  /// Overlay 本地坐标的锚点。
  final TextSelectionToolbarAnchors anchors;

  /// 菜单项（非空）。
  final List<ContextMenuButtonItem> buttonItems;

  /// 是否桌面形态（macOS / Windows / Linux）。
  final bool desktopForm;

  @override
  Widget build(BuildContext context) {
    if (desktopForm) {
      return CupertinoAdaptiveTextSelectionToolbar.buttonItems(
        anchors: anchors,
        buttonItems: buttonItems,
      );
    }
    return GlassEditMenu.buttonItems(
      anchors: anchors,
      buttonItems: buttonItems,
    );
  }
}
