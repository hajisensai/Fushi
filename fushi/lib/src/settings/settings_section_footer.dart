/// 设置分组脚注文字件（默认文字样式在组件层 `settings_text_roles.dart`）。叶子文件：
/// 不碰 `SettingsContext` / `AppModel`，单独的设置子页面用它不会被拖进 lib/ 的大
/// import 环（守卫 `test/build/import_cycle_guard_test.dart`）。
/// `settings_schema_widgets.dart` 转出本文件。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/settings_text_roles.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleMetrics, settingsAppleRowInset;

/// section footer 文字样式解析器（默认组件层的 [settingsFootnoteStyle]），渲染器要别的
/// 口径时作参数注入。
typedef SettingsFooterStyle = TextStyle? Function(BuildContext context);

/// section 底部说明文字。padding 两渲染器一致；文字样式默认按设计系统取
/// [settingsFootnoteStyle]，渲染器要别的口径时经 [style] 注入。
class SettingsSectionFooter extends StatelessWidget {
  const SettingsSectionFooter(
    this.text, {
    super.key,
    this.style,
    this.attached = false,
  });

  final String text;
  final SettingsFooterStyle? style;

  /// 贴在分组卡下方、由分组负责上下间距（macOS 27 grouped form，见
  /// [AdaptiveSettingsSection.footer]）：只留与卡内行文字对齐的水平内边距。
  final bool attached;

  @override
  Widget build(BuildContext context) {
    if (attached) {
      final double inset = FushiAppleMetrics.of(context).rowHorizontal;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: inset),
        child: Text(text, style: (style ?? settingsFootnoteStyle)(context)),
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // Apple：与卡内行文字、分组标题同一起点；下方留一个分组间距，不贴着下一组标题。
    if (settingsAppleRowInset(context) case final double inset) {
      return Padding(
        padding: EdgeInsets.fromLTRB(inset, 0, inset, tokens.spacing.card),
        child: Text(text, style: (style ?? settingsFootnoteStyle)(context)),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.gap + tokens.spacing.gap / 2,
        0,
        tokens.spacing.gap + tokens.spacing.gap / 2,
        tokens.spacing.gap + tokens.spacing.gap / 2,
      ),
      child: Text(text, style: (style ?? settingsFootnoteStyle)(context)),
    );
  }
}
