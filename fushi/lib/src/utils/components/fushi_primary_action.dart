import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

/// M3E 常规 FAB 占的竖向空间：56dp + 上下 FAB 外边距。FAB 几何是组件尺寸而非
/// 间距令牌，集中在这一处。
const double kFushiFabClearance = 56 + kFloatingActionButtonMargin * 2;

/// 页面的「主操作」（新建 / 添加 / 全部发送这类一页一个的首要动作），按设计系统各
/// 取原生位置：
///
/// - M3E：右下扩展 FAB（图标 + 文字，[fab]）；
/// - Apple：iOS / macOS 没有 FAB，主操作是导航栏右上角的图标钮（[navBarActions]）。
///   [inNavBar] 为 false 时表示页头已有入口承载它（如「+」菜单首项），Apple 下不另挂。
///
/// 页面把 [navBarActions] 拼进页头 `actions`、[fab] 交给 `floatingActionButton`，
/// 自己不判皮肤。
@immutable
class FushiPrimaryAction {
  const FushiPrimaryAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.tooltip,
    this.fabIcon,
    this.navBarKey,
    this.fabKey,
    this.inNavBar = true,
  });

  /// 两处共用的图标。
  final IconData icon;

  /// FAB 上的文字；导航栏图标钮的默认 tooltip。
  final String label;

  /// null = 不可用（FAB 置灰、导航栏钮禁用）。
  final VoidCallback? onPressed;

  /// FAB 的 tooltip（不给就没有）；导航栏图标钮不给时用 [label]。
  final String? tooltip;

  /// 覆盖 FAB 上的图标（如进行中的进度圈）；不给就是 [icon]。
  final Widget? fabIcon;

  /// 导航栏图标钮的 key。
  final Key? navBarKey;

  /// FAB 的 key。
  final Key? fabKey;

  /// Apple 下是否在导航栏挂图标钮。
  final bool inNavBar;

  /// 拼进页头 actions 的部分：Apple 下是一个图标钮（[inNavBar] 为 false 时为空），
  /// M3E 下为空。
  List<Widget> navBarActions(BuildContext context) {
    if (!isGlassDesign(context) || !inNavBar) return const <Widget>[];
    return <Widget>[
      FushiIconButton(
        key: navBarKey,
        icon: icon,
        tooltip: tooltip ?? label,
        enabled: onPressed != null,
        onTap: onPressed,
      ),
    ];
  }

  /// 可滚动正文底部要给 FAB 让出的高度：M3E 为常规 FAB 56dp + Scaffold 的 FAB 外边距
  /// （上下各一份 [kFloatingActionButtonMargin]），末行才不被悬浮按钮压住；Apple
  /// 没有 FAB，为 0。
  double bottomClearance(BuildContext context) =>
      isGlassDesign(context) ? 0 : kFushiFabClearance;

  /// 交给 `floatingActionButton` 的部分：M3E 下是扩展 FAB，Apple 下为 null。
  Widget? fab(BuildContext context) {
    if (isGlassDesign(context)) return null;
    return FushiFab(
      key: fabKey,
      onPressed: onPressed,
      tooltip: tooltip,
      icon: fabIcon ?? FushiIcon(icon),
      label: Text(label),
    );
  }
}
