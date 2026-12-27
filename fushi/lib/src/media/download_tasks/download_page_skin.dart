import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/download_tasks/apple/apple_download_task_slice.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskTone, kDownloadTaskRowInset;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart'
    show FushiStatusTone, fushiStatusColor;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics, FushiDividerControl;

/// 下载中心（任务列表与订阅列表）按设计系统分的页面契约（O2：页面不读皮肤，两套
/// 实现经 [fushiStyleBySkin] 选一套）。版式两套共用一份，这里只收两套画法 / 操作
/// 习惯不同的那几处：
///
/// - Fushi / 墨水屏：平铺行，行间与标题下画分隔线，行尾按钮各自可聚焦；
/// - Apple：每组一张 inset 分组卡，行可左右滑，整行一个焦点停靠点。
sealed class DownloadPageSkin implements FushiSkinStyle {
  const DownloadPageSkin();

  /// 当前设计系统的下载中心契约。
  static DownloadPageSkin of(BuildContext context) =>
      fushiStyleBySkin<DownloadPageSkin>(
        context,
        material: () => const _MaterialDownloadPageSkin(),
        apple: () => const _AppleDownloadPageSkin(),
      );

  /// 状态色调 → 强调色（进度条 / 状态字）。
  Color toneColor(BuildContext context, DownloadTaskTone tone);

  /// 任务行与组标题的左右内缩。
  double rowInset(BuildContext context);

  /// 任务列表的左右页边；[page] = 页边令牌。平铺行自带内缩（悬停 / 选中底比文字宽
  /// 出一截），页边相应少给，文字仍与搜索框左缘对齐。
  double listMargin(double page);

  /// 任务行悬停 / 选中 / 焦点框的圆角。
  BorderRadius get rowRadius;

  /// 详情面板正开着的那一行的底色；null = 列表行自己的选中底。
  Color? selectedRowColor(BuildContext context);

  /// 没有封面的任务占位方块的底：比 [selectedRowColor] 高一阶，选中行上也看得见
  /// （墨水屏由方块自己描边，不取这里）。
  Color emptyCoverFill(BuildContext context);

  /// 组标题上下的空。
  EdgeInsets get groupHeaderPadding;

  /// 组标题下的分隔线；null = 不画。
  Widget? groupHeaderRule();

  /// 订阅页工具区与列表之间的分隔线；null = 不画。
  Widget? toolbarRule();

  /// 行尾的一个按钮：整行只有一个停靠点时按钮自己不收焦点。
  Widget rowAction(Widget button);

  /// 行上除菜单键外的按键。
  Map<ShortcutActivator, Intent> rowShortcuts(Intent openDetail);

  /// 行上按 Enter / 手柄确认做什么：[primary] = 行尾主按钮此刻的动作，[open] = 打开
  /// 详情。
  VoidCallback? rowActivation({VoidCallback? primary, VoidCallback? open});

  /// 页内工具行里外壳也会给的那几个按钮（添加任务、下载设置）：外壳的导航栏已经有
  /// 它们时页内不重复画。
  List<Widget> pageTools(BuildContext context, List<Widget> tools);

  /// 任务列表里组内的第 [index] 行（共 [count] 行）。[child] 自带 [rowInset]。
  Widget taskSlice(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    AppleDownloadSwipeAction? leading,
    AppleDownloadSwipeAction? trailing,
    Key? key,
  });

  /// 订阅列表里的第 [index] 行（共 [count] 行）。[child] 不带内缩。
  Widget subscriptionSlice(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    AppleDownloadSwipeAction? leading,
    AppleDownloadSwipeAction? trailing,
  });

  /// 「已入库」那一格的底与字（墨水屏由格子自己反白，不取这里）。
  ({Color fill, Color ink}) libraryEpisodeColors(BuildContext context);
}

final class _MaterialDownloadPageSkin extends DownloadPageSkin {
  const _MaterialDownloadPageSkin();

  @override
  Color toneColor(BuildContext context, DownloadTaskTone tone) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return switch (tone) {
      DownloadTaskTone.active => cs.primary,
      DownloadTaskTone.paused => cs.outline,
      DownloadTaskTone.completed => cs.tertiary,
      DownloadTaskTone.warning => fushiStatusColor(
        context,
        FushiStatusTone.warning,
      ),
      DownloadTaskTone.error => cs.error,
      DownloadTaskTone.neutral => cs.primary,
    };
  }

  static const Widget _rowRule = FushiDividerControl(
    height: 1,
    indent: kDownloadTaskRowInset,
    endIndent: kDownloadTaskRowInset,
  );
  static const Widget _fullRule = FushiDividerControl(height: 1);

  @override
  double rowInset(BuildContext context) => kDownloadTaskRowInset;

  @override
  double listMargin(double page) => math.max(0, page - kDownloadTaskRowInset);

  @override
  BorderRadius get rowRadius => const BorderRadius.all(Radius.circular(16));

  @override
  Color? selectedRowColor(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerHigh;

  @override
  Color emptyCoverFill(BuildContext context) =>
      FushiDesignTokens.of(context).surfaces.overlay;

  @override
  EdgeInsets get groupHeaderPadding => const EdgeInsets.only(top: 20);

  @override
  Widget? groupHeaderRule() => _rowRule;

  @override
  Widget? toolbarRule() => _fullRule;

  @override
  Widget rowAction(Widget button) => button;

  /// 行尾按钮自己可聚焦，Space 是它们的激活键，不在行上截。
  @override
  Map<ShortcutActivator, Intent> rowShortcuts(Intent openDetail) =>
      const <ShortcutActivator, Intent>{};

  @override
  VoidCallback? rowActivation({VoidCallback? primary, VoidCallback? open}) =>
      open;

  @override
  List<Widget> pageTools(BuildContext context, List<Widget> tools) => tools;

  Widget _ruled(int index, Widget rule, Widget child, {Key? key}) => Column(
    key: key,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[if (index > 0) rule, child],
  );

  @override
  Widget taskSlice(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    AppleDownloadSwipeAction? leading,
    AppleDownloadSwipeAction? trailing,
    Key? key,
  }) => _ruled(index, _rowRule, child, key: key);

  @override
  Widget subscriptionSlice(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    AppleDownloadSwipeAction? leading,
    AppleDownloadSwipeAction? trailing,
  }) => _ruled(index, _fullRule, child);

  @override
  ({Color fill, Color ink}) libraryEpisodeColors(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return (fill: cs.primaryContainer, ink: cs.onPrimaryContainer);
  }
}

final class _AppleDownloadPageSkin extends DownloadPageSkin {
  const _AppleDownloadPageSkin();

  @override
  Color toneColor(BuildContext context, DownloadTaskTone tone) {
    final FushiAppleColors apple = appleColorsOf(context);
    return switch (tone) {
      DownloadTaskTone.active => apple.accent,
      DownloadTaskTone.paused => apple.secondaryLabel,
      DownloadTaskTone.completed => apple.success,
      DownloadTaskTone.warning => apple.warning,
      DownloadTaskTone.error => apple.destructive,
      DownloadTaskTone.neutral => apple.accent,
    };
  }

  /// 任务行封面的宽加上它与标题之间的空：分隔线从标题左缘起。
  static const double _coverExtent = 42 + 14;

  @override
  double rowInset(BuildContext context) =>
      FushiAppleMetrics.of(context).rowHorizontal;

  @override
  double listMargin(double page) => page;

  @override
  BorderRadius get rowRadius => BorderRadius.zero;

  @override
  Color? selectedRowColor(BuildContext context) => null;

  @override
  Color emptyCoverFill(BuildContext context) =>
      FushiDesignTokens.of(context).surfaces.search;

  @override
  EdgeInsets get groupHeaderPadding =>
      const EdgeInsets.only(top: 22, bottom: 6);

  @override
  Widget? groupHeaderRule() => null;

  @override
  Widget? toolbarRule() => null;

  @override
  Widget rowAction(Widget button) => ExcludeFocus(child: button);

  /// 行尾按钮不收焦点，Enter 给了主动作，Space 留给详情。
  @override
  Map<ShortcutActivator, Intent> rowShortcuts(Intent openDetail) =>
      <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.space): openDetail,
      };

  @override
  VoidCallback? rowActivation({VoidCallback? primary, VoidCallback? open}) =>
      primary ?? open;

  @override
  List<Widget> pageTools(BuildContext context, List<Widget> tools) =>
      FushiShellTitleScope.maybeActionsSlotOf(context) == null
      ? tools
      : const <Widget>[];

  @override
  Widget taskSlice(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    AppleDownloadSwipeAction? leading,
    AppleDownloadSwipeAction? trailing,
    Key? key,
  }) => AppleDownloadTaskSlice(
    key: key,
    index: index,
    count: count,
    leading: leading,
    trailing: trailing,
    separatorIndent: rowInset(context) + _coverExtent,
    child: child,
  );

  @override
  Widget subscriptionSlice(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    AppleDownloadSwipeAction? leading,
    AppleDownloadSwipeAction? trailing,
  }) => AppleDownloadTaskSlice(
    index: index,
    count: count,
    leading: leading,
    trailing: trailing,
    separatorIndent: rowInset(context),
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: rowInset(context)),
      child: child,
    ),
  );

  @override
  ({Color fill, Color ink}) libraryEpisodeColors(BuildContext context) {
    final FushiAppleColors apple = appleColorsOf(context);
    return (fill: apple.accent.withValues(alpha: 0.18), ink: apple.label);
  }
}
