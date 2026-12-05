import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/downloads/download_task_browser.dart'
    show DownloadTaskGrouping;
import 'package:fushi/src/media/downloads/download_task_card.dart'
    show DownloadTaskTone;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 下载中心按设计系统分的页面契约（O2：页面不读皮肤，两套实现经
/// [fushiContractBySkin] 选一套）。
///
/// - M3E：默认按合集分组，「添加」是扩展 FAB，状态色取 ColorScheme；
/// - Apple：默认按状态分组（方案 A 的「需要处理 / 进行中 / 已完成」），FAB 在
///   Apple 下不存在、改成工具栏里一颗「+」，状态色取系统色板。
sealed class DownloadPageSkin implements FushiSkinContract {
  const DownloadPageSkin();

  /// 当前设计系统的下载中心契约。
  static DownloadPageSkin of(BuildContext context) =>
      fushiContractBySkin<DownloadPageSkin>(
        context,
        material: () => const _MaterialDownloadPageSkin(),
        apple: () => const _AppleDownloadPageSkin(),
      );

  /// 用户没选过分组时的默认分组。
  DownloadTaskGrouping get defaultGrouping;

  /// 「添加任务」是否放进工具栏（Apple 的栏内「+」）；false 时由页面的扩展 FAB 承担。
  bool get addInToolbar;

  /// 状态色调 → 强调色（进度条 / 状态字 / 海报角上的状态点）。
  Color toneColor(BuildContext context, DownloadTaskTone tone);

  /// 海报右下角状态点的描边（与行底同色，把点从海报上抠出来）。
  Color coverDotRing(BuildContext context);

  /// 工具胶囊（菜单触发器）的底。
  Color toolPillFill(BuildContext context);

  /// 汇总色块里执行设备 chip 的底。
  Color summaryChipFill(BuildContext context);
}

final class _MaterialDownloadPageSkin extends DownloadPageSkin {
  const _MaterialDownloadPageSkin();

  @override
  DownloadTaskGrouping get defaultGrouping => DownloadTaskGrouping.collection;

  @override
  bool get addInToolbar => false;

  @override
  Color toneColor(BuildContext context, DownloadTaskTone tone) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return switch (tone) {
      DownloadTaskTone.active => cs.primary,
      DownloadTaskTone.paused => cs.outline,
      DownloadTaskTone.completed => cs.tertiary,
      DownloadTaskTone.error => cs.error,
      DownloadTaskTone.neutral => cs.primary,
    };
  }

  @override
  Color coverDotRing(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerLow;

  @override
  Color toolPillFill(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerHigh;

  @override
  Color summaryChipFill(BuildContext context) =>
      Theme.of(context).colorScheme.surface;
}

final class _AppleDownloadPageSkin extends DownloadPageSkin {
  const _AppleDownloadPageSkin();

  @override
  DownloadTaskGrouping get defaultGrouping => DownloadTaskGrouping.status;

  @override
  bool get addInToolbar => true;

  @override
  Color toneColor(BuildContext context, DownloadTaskTone tone) {
    final FushiAppleColors apple = appleColorsOf(context);
    return switch (tone) {
      DownloadTaskTone.active => apple.accent,
      DownloadTaskTone.paused => apple.secondaryLabel,
      DownloadTaskTone.completed => apple.success,
      DownloadTaskTone.error => apple.destructive,
      DownloadTaskTone.neutral => apple.accent,
    };
  }

  @override
  Color coverDotRing(BuildContext context) =>
      appleColorsOf(context).secondaryGroupedBackground;

  @override
  Color toolPillFill(BuildContext context) => appleColorsOf(context).fill;

  @override
  Color summaryChipFill(BuildContext context) => appleColorsOf(context).fill;
}
