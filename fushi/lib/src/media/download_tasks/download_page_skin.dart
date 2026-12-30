import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/download_tasks/download_task_card.dart'
    show DownloadTaskTone;
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart'
    show FushiStatusTone, fushiStatusColor;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 下载中心按设计系统分的页面契约（O2：页面不读皮肤，两套实现经
/// [fushiStyleBySkin] 选一套）：只有状态色取自不同色板，版式两套共用一份。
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
}
