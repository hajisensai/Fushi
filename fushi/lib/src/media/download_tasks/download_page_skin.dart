import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/download_tasks/download_task_browser.dart'
    show DownloadTaskGrouping;
import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskTone;
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart'
    show FushiStatusTone, fushiStatusColor;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 下载中心按设计系统分的页面契约（O2：页面不读皮肤，两套实现经
/// [fushiStyleBySkin] 选一套）。
///
/// - M3E：默认按合集分组，状态色取 ColorScheme；
/// - Apple：默认按状态分组（方案 A 的「需要处理 / 进行中 / 已完成」），状态色取
///   系统色板。
///
/// 只放两套页面**共用**的部件要的差异（任务行 / 海报状态点 / 默认分组）。只在
/// 一套页面里出现的东西（M3E 的「添加」FAB、工具胶囊、汇总色块；Apple 栏内
/// 「+」）各自写在自己那套实现里（[FushiSkinSwitch] 已分派），不进契约。
sealed class DownloadPageSkin implements FushiSkinStyle {
  const DownloadPageSkin();

  /// 当前设计系统的下载中心契约。
  static DownloadPageSkin of(BuildContext context) =>
      fushiStyleBySkin<DownloadPageSkin>(
        context,
        material: () => const _MaterialDownloadPageSkin(),
        apple: () => const _AppleDownloadPageSkin(),
      );

  /// 用户没选过分组时的默认分组。
  DownloadTaskGrouping get defaultGrouping;

  /// 状态色调 → 强调色（进度条 / 状态字 / 海报角上的状态点）。
  Color toneColor(BuildContext context, DownloadTaskTone tone);

  /// 海报右下角状态点的描边（与行底同色，把点从海报上抠出来）。
  Color coverDotRing(BuildContext context);
}

final class _MaterialDownloadPageSkin extends DownloadPageSkin {
  const _MaterialDownloadPageSkin();

  @override
  DownloadTaskGrouping get defaultGrouping => DownloadTaskGrouping.collection;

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
  Color coverDotRing(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerLow;
}

final class _AppleDownloadPageSkin extends DownloadPageSkin {
  const _AppleDownloadPageSkin();

  @override
  DownloadTaskGrouping get defaultGrouping => DownloadTaskGrouping.status;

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
  Color coverDotRing(BuildContext context) =>
      appleColorsOf(context).secondaryGroupedBackground;
}
