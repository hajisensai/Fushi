import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics;

// 设置页（schema 行与手写自绘块）里的文字角色，按设计系统分派。叶子文件（只依赖
// 设计 token），设置子页单独用它不会被拖进 lib/ 的大 import 环（守卫
// `test/build/import_cycle_guard_test.dart`）。

/// 设置分组脚注的默认文字样式：Apple = iOS footnote（13 号 secondaryLabel）；
/// MD3 = bodySmall + surfaces.onVariant。分组内外的说明文字都走这一处。
TextStyle? settingsFootnoteStyle(BuildContext context) {
  if (isGlassDesign(context)) {
    return FushiAppleMetrics.of(context).footnoteStyle(context);
  }
  return Theme.of(context).textTheme.bodySmall?.copyWith(
    color: FushiDesignTokens.of(context).surfaces.onVariant,
  );
}

/// 分组卡里自绘块的小节标题（如互联的「已保存的连接」「局域网设备」）：MD3 =
/// titleSmall；Apple = 13 号 semibold secondaryLabel（与玻璃设置渲染器的分组标题
/// 同一口径），不在 Apple 实色分组卡里冒出一行 MD3 标题字。
TextStyle? settingsInlineSubheadStyle(BuildContext context) =>
    isGlassDesign(context)
    ? FushiAppleMetrics.of(
        context,
      ).footnoteStyle(context).copyWith(fontWeight: FontWeight.w600)
    : Theme.of(context).textTheme.titleSmall;

/// 分组卡里字段上方的小标签（如互联的「令牌」「已配对设备」）：MD3 =
/// labelSmall；Apple = footnote secondaryLabel。
TextStyle? settingsFieldLabelStyle(BuildContext context) =>
    isGlassDesign(context)
    ? FushiAppleMetrics.of(context).footnoteStyle(context)
    : Theme.of(context).textTheme.labelSmall;
