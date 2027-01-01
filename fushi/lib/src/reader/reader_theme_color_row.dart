import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/settings/settings_actions.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_color_swatches.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:material_ui/material_ui.dart' show Theme;

/// 阅读设置「颜色」里的「主题色」：平时只占一行（当前色点 + 名字），点开才展开整组
/// 色卡。展开后就是全局外观页的同一个 [buildThemeSelector]，选色、编辑自定义主题与
/// 取色来源提示都不另写。外观由设置行与色卡公共件按设计系统给出。
class ReaderThemeColorRow extends StatefulWidget {
  const ReaderThemeColorRow({required this.settingsContext, super.key});

  final SettingsContext settingsContext;

  @override
  State<ReaderThemeColorRow> createState() => _ReaderThemeColorRowState();
}

class _ReaderThemeColorRowState extends State<ReaderThemeColorRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeNotifier theme = widget.settingsContext.theme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Semantics(
          expanded: _expanded,
          // 色点与名字随主题服务变：背景图取色是异步取完才生效的。
          child: ListenableBuilder(
            listenable: widget.settingsContext.appModel,
            builder: (BuildContext context, Widget? _) => AdaptiveSettingsRow(
              key: const ValueKey<String>('reader_theme_color_row'),
              title: t.reader_panel_theme_color,
              onTap: () => setState(() => _expanded = !_expanded),
              trailingFlexible: true,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  FushiColorSwatch(
                    color: Theme.of(context).colorScheme.primary,
                    size: 20,
                    shape: FushiColorSwatchShape.dot,
                    borderColor: Theme.of(context).dividerColor,
                  ),
                  SizedBox(width: tokens.spacing.gap),
                  Flexible(
                    child: Text(
                      theme.activeCustomThemeEntry != null
                          ? t.custom_theme
                          : ThemeNotifier.themeLabel(theme.appThemeKey),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.type.metadata,
                    ),
                  ),
                  SizedBox(width: tokens.spacing.gap),
                  FushiDisclosureChevron(
                    expanded: _expanded,
                    duration: FushiMotion.short,
                  ),
                ],
              ),
            ),
          ),
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.enter,
          alignment: Alignment.topCenter,
          child: _expanded
              ? buildThemeSelector(widget.settingsContext)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
