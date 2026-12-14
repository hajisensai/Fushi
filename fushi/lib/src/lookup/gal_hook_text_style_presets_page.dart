/// Galgame Hook 台词窗「样式方案」页（拍板台 OX0GaMWn7M，模型见
/// `gal_hook_text_style_presets.dart`）：列出方案，点一套就改用它；把当前样式存成新
/// 方案、改名、删除、不使用方案。有游戏在跑时，启用 / 新建的方案会记到这个游戏上。
///
/// 页面只排设置行，控件外观全部走公共组件（[AdaptiveSettingsSection] /
/// [AdaptiveSettingsRow] / [SettingsKitScaffold] 等，M3E 与 Apple 两套由它们分）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiIconButtonControl;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 设置项副标题：在用哪套方案；没在用时说明这页做什么。
String galHookStylePresetsSummary(GalHookTextStylePresetBook book) {
  final GalHookTextStylePreset? active = book.active;
  return active == null
      ? t.gal_hook_style_presets_hint
      : t.gal_hook_style_presets_in_use(name: active.name);
}

/// 方案行的副标题：「30 px · 行高 1.00× · 2 个游戏」。
String galHookStylePresetLine(GalHookTextStyle style, int gameCount) =>
    t.gal_hook_style_presets_summary(
      size: style.fontSize.round(),
      line: style.lineHeight.toStringAsFixed(2),
      n: gameCount,
    );

class GalHookTextStylePresetsPage extends StatefulWidget {
  const GalHookTextStylePresetsPage({
    super.key,
    required this.controller,
    required this.liveStyle,
  });

  final GalHookTextOverlayController controller;

  /// 当前样式的现值（使用中的方案的内容就是它，行上的摘要按它显示）。
  final GalHookTextStyle Function() liveStyle;

  @override
  State<GalHookTextStylePresetsPage> createState() =>
      _GalHookTextStylePresetsPageState();
}

class _GalHookTextStylePresetsPageState
    extends State<GalHookTextStylePresetsPage> {
  GalHookTextOverlayController get _controller => widget.controller;

  Future<void> _saveCurrent(GalHookTextStylePresetBook book) async {
    final String? name = await showFushiTextInputDialog(
      context: context,
      title: t.gal_hook_style_presets_save_current,
      labelText: t.gal_hook_style_presets_name_label,
      initialValue: t.gal_hook_style_presets_default_name(n: book.nextOrdinal),
      confirmLabel: t.dialog_save,
      icon: FushiIcons.add,
    );
    if (name == null) return;
    await _controller.saveStylePreset(name);
  }

  Future<void> _rename(GalHookTextStylePreset preset) async {
    final String? name = await showFushiTextInputDialog(
      context: context,
      title: t.gal_hook_style_presets_rename,
      labelText: t.gal_hook_style_presets_name_label,
      initialValue: preset.name,
      confirmLabel: t.dialog_save,
      icon: FushiIcons.edit,
    );
    if (name == null || name == preset.name) return;
    await _controller.renameStylePreset(preset.id, name);
  }

  Future<void> _delete(GalHookTextStylePreset preset) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.gal_hook_style_presets_delete_title(name: preset.name),
      message: t.gal_hook_style_presets_delete_message,
      confirmLabel: t.dialog_delete,
      icon: FushiIcons.delete,
      destructive: true,
    );
    if (!confirmed) return;
    await _controller.deleteStylePreset(preset.id);
  }

  Widget _presetRow(
    GalHookTextStylePresetBook book,
    GalHookTextStylePreset preset,
  ) {
    final bool active = preset.id == book.activeId;
    return AdaptiveSettingsRow(
      key: ValueKey<String>('gal-style-preset-${preset.id}'),
      icon: active ? FushiIcons.check : FushiIcons.appearance,
      showIcon: true,
      title: preset.name,
      subtitle: galHookStylePresetLine(
        active ? widget.liveStyle() : preset.style,
        book.gameCountOf(preset.id),
      ),
      onTap: () => unawaited(_controller.activateStylePreset(preset.id)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiPressScale(
            child: FushiIconButtonControl(
              key: ValueKey<String>('gal-style-preset-rename-${preset.id}'),
              tooltip: t.gal_hook_style_presets_rename,
              onPressed: () => unawaited(_rename(preset)),
              icon: const FushiIcon(FushiIcons.edit),
            ),
          ),
          FushiPressScale(
            child: FushiIconButtonControl(
              key: ValueKey<String>('gal-style-preset-delete-${preset.id}'),
              tooltip: t.dialog_delete,
              onPressed: () => unawaited(_delete(preset)),
              icon: const FushiIcon(FushiIcons.delete),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _sections(GalHookTextStylePresetBook book) {
    final String? game = _controller.stylePresetGameLabel;
    return <Widget>[
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: FushiInlineNotice(
          severity: FushiNoticeSeverity.info,
          message:
              '${t.gal_hook_style_presets_intro}\n'
              '${game == null ? t.gal_hook_style_presets_game_idle : t.gal_hook_style_presets_game_running(game: game)}',
        ),
      ),
      AdaptiveSettingsSection(
        title: t.gal_hook_style_presets_title,
        children: <Widget>[
          for (final GalHookTextStylePreset preset in book.presets)
            _presetRow(book, preset),
          AdaptiveSettingsRow(
            key: const ValueKey<String>('gal-style-preset-save-current'),
            icon: FushiIcons.add,
            showIcon: true,
            title: t.gal_hook_style_presets_save_current,
            onTap: () => unawaited(_saveCurrent(book)),
          ),
          if (book.activeId != null)
            AdaptiveSettingsRow(
              key: const ValueKey<String>('gal-style-preset-release'),
              icon: FushiIcons.block,
              showIcon: true,
              title: t.gal_hook_style_presets_release,
              subtitle: t.gal_hook_style_presets_release_hint,
              onTap: () => unawaited(_controller.releaseStylePreset()),
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double inset = settingsDetailHorizontalInset(context);
    return SettingsKitScaffold(
      title: t.gal_hook_style_presets_title,
      leadingIcon: FushiIcons.appearance,
      leadingTone: SettingsIconTone.purple,
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => ListenableBuilder(
            listenable: _controller,
            builder: (BuildContext context, Widget? _) {
              final List<Widget> sections = _sections(
                _controller.stylePresetBook,
              );
              return FushiEntranceScope(
                child: ListView(
                  controller: controller,
                  padding: EdgeInsets.fromLTRB(
                    inset,
                    tokens.spacing.gap + MediaQuery.paddingOf(context).top,
                    inset,
                    tokens.spacing.page + bottomSafeInsetOf(context),
                  ),
                  children: <Widget>[
                    for (int i = 0; i < sections.length; i++)
                      FushiStaggeredEntrance(
                        key: ValueKey<String>('gal-style-presets-entrance-$i'),
                        index: i,
                        child: sections[i],
                      ),
                  ],
                ),
              );
            },
          ),
    );
  }
}
