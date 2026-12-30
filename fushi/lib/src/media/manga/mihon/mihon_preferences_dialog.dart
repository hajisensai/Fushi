import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_error_text.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';

/// 打开 [source] 的来源设置（漫画 / 视频扩展源）。
Future<void> showMihonSourcePreferences(
  BuildContext context, {
  required MihonManager manager,
  required MangaOnlineSourceRow source,
}) => showAppDialog<void>(
  context: context,
  builder: (BuildContext context) =>
      MihonPreferencesDialog(manager: manager, source: source),
);

/// 来源设置弹窗（2026-12-25 重设计，板 e5）：每一项一行，改完马上生效，没有整窗的
/// 「保存」。
///
/// 文字项例外：打到一半的地址不能拿去给扩展用，所以保留为草稿，按行尾的「保存」或回车
/// 才写。此 widget 公开是为了用真实 manager/runtime 做交互回归测试。
///
/// 与设计系统无关：对话框、开关、下拉、输入框各自分外观，这里只排版。
class MihonPreferencesDialog extends StatefulWidget {
  const MihonPreferencesDialog({
    super.key,
    required this.manager,
    required this.source,
  });

  final MihonManager manager;
  final MangaOnlineSourceRow source;

  @override
  State<MihonPreferencesDialog> createState() => _MihonPreferencesDialogState();
}

class _MihonPreferencesDialogState extends State<MihonPreferencesDialog> {
  List<MihonPreference>? _preferences;

  /// 读不出设置：整窗说明 + 重试。
  Object? _loadError;

  /// 某一项没存上：内容照旧留着，错误写在标题下。
  Object? _saveError;
  String? _savingKey;
  final Map<String, TextEditingController> _texts =
      <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final TextEditingController controller in _texts.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _preferences = null;
      _loadError = null;
    });
    try {
      final List<MihonPreference> preferences = await widget.manager
          .getPreferences(widget.source);
      if (mounted) setState(() => _preferences = preferences);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MihonPreferencesDialog', error, stack);
      if (mounted) setState(() => _loadError = error);
    }
  }

  Future<void> _persistPreference(
    MihonPreference original,
    Object? value,
  ) async {
    if (_savingKey != null) return;
    setState(() {
      _savingKey = original.key;
      _saveError = null;
    });
    try {
      final List<MihonPreference> preferences = await widget.manager
          .setPreference(
            widget.source,
            MihonPreference(
              key: original.key,
              kind: original.kind,
              title: original.title,
              summary: original.summary,
              value: value,
              entries: original.entries,
              entryValues: original.entryValues,
            ),
          );
      if (mounted) setState(() => _preferences = preferences);
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('MihonPreferencesDialog', error, stack);
      if (mounted) setState(() => _saveError = error);
    } finally {
      if (mounted) setState(() => _savingKey = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Object? saveError = _saveError;
    return FushiDialog(
      insetPadding: const EdgeInsets.all(20),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(30)),
      ),
      constraints: const BoxConstraints(maxWidth: 560),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(28, 24, 20, 8),
            child: Row(
              children: <Widget>[
                FushiPolygonMark(name: widget.source.name, size: 44),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        t.online_source_settings_title(
                          name: widget.source.name,
                        ),
                        style: context.fushiType.titleLarge.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        t.online_source_settings_hint,
                        style: context.fushiType.bodyMedium.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                FushiIconButton(
                  key: const ValueKey<String>('mihon_preferences_close'),
                  icon: FushiIcons.close,
                  size: 22,
                  tooltip: t.dialog_close,
                  onTap: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          if (saveError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 4, 28, 4),
              child: Text(
                describeOnlineSourceError(saveError),
                style: context.fushiType.bodyMedium.copyWith(
                  color: scheme.error,
                ),
              ),
            ),
          Flexible(child: _buildContent(context)),
        ],
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final List<MihonPreference>? preferences = _preferences;
    final Object? error = _loadError;
    const EdgeInsets padding = EdgeInsets.fromLTRB(28, 16, 28, 32);
    if (error != null) {
      return Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: <Widget>[
            Text(describeOnlineSourceError(error)),
            FushiFilledButton.tonal(
              onPressed: () => unawaited(_load()),
              child: Text(t.retry),
            ),
          ],
        ),
      );
    }
    if (preferences == null) {
      return Padding(
        padding: padding,
        child: Center(
          heightFactor: 1,
          child: adaptiveIndicator(context: context),
        ),
      );
    }
    if (preferences.isEmpty) {
      return Padding(
        padding: padding,
        child: Text(t.online_source_settings_empty),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < preferences.length; i++)
            FushiFlatRow(
              key: ValueKey<String>('mihon_preference_${preferences[i].key}'),
              index: i,
              count: preferences.length,
              separatorIndent: 16,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: _buildPreference(preferences[i]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _labelled(MihonPreference preference, Widget control) => Row(
    spacing: 12,
    children: <Widget>[
      Expanded(
        child: FushiFlatRowText(
          title: preference.title,
          subtitle: preference.summary,
          subtitleMaxLines: 4,
        ),
      ),
      control,
    ],
  );

  Widget _buildPreference(MihonPreference preference) {
    final bool busy = _savingKey != null;
    return switch (preference.kind) {
      MihonPreferenceKind.checkBox ||
      MihonPreferenceKind.switchControl => _labelled(
        preference,
        FushiSwitch(
          value: preference.value == true,
          onChanged: busy
              ? null
              : (bool value) =>
                    unawaited(_persistPreference(preference, value)),
        ),
      ),
      MihonPreferenceKind.text => _buildText(preference, busy: busy),
      MihonPreferenceKind.list => _labelled(
        preference,
        FushiInlineFilterButton(
          enabled: !busy && preference.entries.isNotEmpty,
          filter: FushiInlineFilter(
            title: preference.title,
            options: <FushiInlineFilterOption>[
              for (int i = 0; i < preference.entries.length; i++)
                FushiInlineFilterOption(
                  value: '$i',
                  label: preference.entries[i],
                ),
            ],
            value: preference.entries.isEmpty
                ? null
                : '${(preference.value as int? ?? 0).clamp(0, preference.entries.length - 1)}',
            onChanged: (String? value) {
              if (value != null) {
                unawaited(_persistPreference(preference, int.parse(value)));
              }
            },
          ),
        ),
      ),
      MihonPreferenceKind.multiSelect => _buildMultiSelect(
        preference,
        busy: busy,
      ),
      MihonPreferenceKind.unsupported => FushiFlatRowText(
        title: preference.title,
        subtitle: t.mihon_extension_incompatible,
      ),
    };
  }

  Widget _buildMultiSelect(MihonPreference preference, {required bool busy}) {
    final Set<String> selected = <String>{
      for (final Object? value
          in preference.value as List<Object?>? ?? const <Object?>[])
        '$value',
    };
    final String summary = <String>[
      for (int i = 0; i < preference.entries.length; i++)
        if (selected.contains(preference.entryValues[i])) preference.entries[i],
    ].join(', ');
    return _labelled(
      preference,
      FushiFlatPickerButton(
        label: summary.isEmpty ? t.online_source_settings_none : summary,
        onTap: busy ? null : () => unawaited(_pickMulti(preference, selected)),
      ),
    );
  }

  Future<void> _pickMulti(
    MihonPreference preference,
    Set<String> selected,
  ) async {
    final Set<String>? chosen = await showFushiMultiChoiceDialog<String>(
      context: context,
      title: preference.title,
      message: preference.summary.isEmpty ? null : preference.summary,
      initial: <String>{
        for (final String value in preference.entryValues)
          if (selected.contains(value)) value,
      },
      options: <FushiChoiceOption<String>>[
        for (int i = 0; i < preference.entries.length; i++)
          FushiChoiceOption<String>(
            value: preference.entryValues[i],
            label: preference.entries[i],
          ),
      ],
    );
    if (chosen == null || !mounted) return;
    await _persistPreference(preference, <String>[
      for (final String value in preference.entryValues)
        if (chosen.contains(value)) value,
    ]);
  }

  Widget _buildText(MihonPreference preference, {required bool busy}) {
    final String current = preference.value?.toString() ?? '';
    final TextEditingController controller = _texts.putIfAbsent(
      preference.key,
      () => TextEditingController(text: current),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: <Widget>[
        FushiFlatRowText(
          title: preference.title,
          subtitle: preference.summary,
          subtitleMaxLines: 4,
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder:
              (BuildContext context, TextEditingValue value, Widget? field) =>
                  Row(
                    spacing: 8,
                    children: <Widget>[
                      Expanded(child: field!),
                      FushiFilledButton.tonal(
                        key: ValueKey<String>(
                          'mihon_preference_save_${preference.key}',
                        ),
                        onPressed: busy || value.text == current
                            ? null
                            : () => unawaited(
                                _persistPreference(preference, value.text),
                              ),
                        child: Text(t.dialog_save),
                      ),
                    ],
                  ),
          child: FushiTextFormFieldControl(
            key: ValueKey<String>('mihon_preference_field_${preference.key}'),
            controller: controller,
            enabled: !busy,
            decoration: InputDecoration(hintText: preference.title),
            onFieldSubmitted: (String value) {
              if (value != current) {
                unawaited(_persistPreference(preference, value));
              }
            },
          ),
        ),
      ],
    );
  }
}
