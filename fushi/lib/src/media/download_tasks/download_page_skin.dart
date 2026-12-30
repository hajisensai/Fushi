import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/download_tasks/apple/apple_download_task_slice.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskTone, kDownloadTaskRowInset;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiDividerControl;
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart'
    show FushiStatusTone, fushiStatusColor;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;

/// 下载中心按设计系统分的页面契约（O2：页面不读皮肤，两套实现经
/// [fushiStyleBySkin] 选一套）：状态色取自不同色板；M3E（含墨水屏）是平铺行加分隔线，
/// Apple 是 inset 分组卡、行可滑动、整行一个键盘停靠点，添加与设置在外壳导航栏。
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

  /// 「已入库」那一格的底色与字色（墨水屏另有黑白画法，不经这里）。
  ({Color fill, Color foreground}) libraryEpisodeColors(BuildContext context);

  /// 任务行与组标题的左右内缩。
  double rowInset(BuildContext context);

  /// 页边为 [page] 时列表自己留的页边：行内缩 + 页边让文字与搜索框左缘对齐。
  double listMargin(double page);

  /// 任务行的圆角与选中底色（null = 组件默认）。
  BorderRadius get rowRadius;
  Color? selectedRowColor(BuildContext context);

  EdgeInsets get groupHeaderPadding;

  /// 组标题下面的分隔线；没有时为 null。
  Widget? groupHeaderRule();

  /// 搜索行下面的分隔线；没有时为 null。
  Widget? toolbarRule();

  /// 组里的第 [index] 行。[leading] / [trailing] 是滑动动作，只有能滑的外观用。
  Widget taskRow(
    BuildContext context, {
    required Key key,
    required int index,
    required int count,
    required AppleDownloadSwipeAction? leading,
    required AppleDownloadSwipeAction? trailing,
    required Widget child,
  });

  /// 订阅列表的第 [index] 行；参数同 [taskRow]。
  Widget subscriptionRow(
    BuildContext context, {
    required int index,
    required int count,
    required AppleDownloadSwipeAction? leading,
    required AppleDownloadSwipeAction? trailing,
    required Widget child,
  });

  /// 行尾按钮：整行只有一个键盘停靠点的外观里它们不收焦点。
  Widget rowControl(Widget child);

  /// 行得焦时按确认键做什么：[open] 打开详情，[primary] 是行尾的主动作。
  VoidCallback? rowActivation({VoidCallback? open, VoidCallback? primary});

  /// 行自己的附加快捷键。行尾按钮可聚焦的外观里 Space 是按钮的激活键，不在行上截。
  Map<ShortcutActivator, Intent> rowShortcuts(Intent openDetail);

  /// 详情面板开着时左栏还显示的分节。
  List<T> railBesidePanel<T>(List<T> sections);

  /// 页内工具行里的「添加任务」「下载设置」：外壳导航栏已经有时不重复。
  List<Widget> pageTools(BuildContext context, List<Widget> tools);

  /// 浏览页外壳在「下载」页签给的动作；[narrow] = 窄屏，页内工具行没有设置按钮。
  List<Widget> shellActions({
    required Widget add,
    required Widget settings,
    required bool narrow,
  });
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

  @override
  ({Color fill, Color foreground}) libraryEpisodeColors(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return (fill: cs.primaryContainer, foreground: cs.onPrimaryContainer);
  }

  @override
  double rowInset(BuildContext context) => kDownloadTaskRowInset;

  // 平铺行自带内缩（悬停 / 选中底比文字宽出一截），页边相应少给。
  @override
  double listMargin(double page) => math.max(0, page - kDownloadTaskRowInset);

  @override
  BorderRadius get rowRadius => const BorderRadius.all(Radius.circular(16));

  @override
  Color? selectedRowColor(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerHigh;

  @override
  EdgeInsets get groupHeaderPadding => const EdgeInsets.only(top: 20);

  @override
  Widget? groupHeaderRule() => _rule;

  @override
  Widget? toolbarRule() => const FushiDividerControl(height: 1);

  static const Widget _rule = FushiDividerControl(
    height: 1,
    indent: kDownloadTaskRowInset,
    endIndent: kDownloadTaskRowInset,
  );

  @override
  Widget taskRow(
    BuildContext context, {
    required Key key,
    required int index,
    required int count,
    required AppleDownloadSwipeAction? leading,
    required AppleDownloadSwipeAction? trailing,
    required Widget child,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[if (index > 0) _rule, child],
  );

  @override
  Widget subscriptionRow(
    BuildContext context, {
    required int index,
    required int count,
    required AppleDownloadSwipeAction? leading,
    required AppleDownloadSwipeAction? trailing,
    required Widget child,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      child,
      if (index < count - 1) const FushiDividerControl(height: 1),
    ],
  );

  @override
  Widget rowControl(Widget child) => child;

  @override
  VoidCallback? rowActivation({VoidCallback? open, VoidCallback? primary}) =>
      open;

  @override
  Map<ShortcutActivator, Intent> rowShortcuts(Intent openDetail) =>
      const <ShortcutActivator, Intent>{};

  // 左栏收起，地方让给列表与详情。
  @override
  List<T> railBesidePanel<T>(List<T> sections) => <T>[];

  @override
  List<Widget> pageTools(BuildContext context, List<Widget> tools) => tools;

  @override
  List<Widget> shellActions({
    required Widget add,
    required Widget settings,
    required bool narrow,
  }) => <Widget>[if (narrow) settings];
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

  @override
  ({Color fill, Color foreground}) libraryEpisodeColors(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    return (
      fill: roles.accent.withValues(alpha: 0.18),
      foreground: roles.label,
    );
  }

  @override
  double rowInset(BuildContext context) =>
      FushiAppleMetrics.of(context).rowHorizontal;

  @override
  double listMargin(double page) => page;

  // 圆角由分组卡裁，行自己是方的。
  @override
  BorderRadius get rowRadius => BorderRadius.zero;

  @override
  Color? selectedRowColor(BuildContext context) => null;

  @override
  EdgeInsets get groupHeaderPadding =>
      const EdgeInsets.only(top: 22, bottom: 6);

  @override
  Widget? groupHeaderRule() => null;

  @override
  Widget? toolbarRule() => null;

  @override
  Widget taskRow(
    BuildContext context, {
    required Key key,
    required int index,
    required int count,
    required AppleDownloadSwipeAction? leading,
    required AppleDownloadSwipeAction? trailing,
    required Widget child,
  }) => AppleDownloadTaskSlice(
    key: key,
    index: index,
    count: count,
    leading: leading,
    trailing: trailing,
    separatorIndent: rowInset(context) + 42 + 14,
    child: child,
  );

  @override
  Widget subscriptionRow(
    BuildContext context, {
    required int index,
    required int count,
    required AppleDownloadSwipeAction? leading,
    required AppleDownloadSwipeAction? trailing,
    required Widget child,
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
  Widget rowControl(Widget child) => ExcludeFocus(child: child);

  @override
  VoidCallback? rowActivation({VoidCallback? open, VoidCallback? primary}) =>
      primary ?? open;

  @override
  Map<ShortcutActivator, Intent> rowShortcuts(Intent openDetail) =>
      <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.space): openDetail,
      };

  // 分段在列表上方，不和详情抢宽度。
  @override
  List<T> railBesidePanel<T>(List<T> sections) => sections;

  @override
  List<Widget> pageTools(BuildContext context, List<Widget> tools) =>
      FushiShellTitleScope.maybeActionsSlotOf(context) == null
      ? tools
      : const <Widget>[];

  @override
  List<Widget> shellActions({
    required Widget add,
    required Widget settings,
    required bool narrow,
  }) => <Widget>[add, settings];
}
