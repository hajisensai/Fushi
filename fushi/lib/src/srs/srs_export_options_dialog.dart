/// 「导出」的选项对话框（与导入选项对话框对称；所有者 2026-10-20：「导出同理，
/// 支持是否兼容 anki 等开关，这些开关都会记忆」）。
///
/// 先选格式：.apkg（Anki 包）或表格文本 .csv / .tsv / .xlsx（反馈 xssMgRuBtZ），下面只列这种格式自己的开关：
/// - .apkg：学习进度（with_scheduling）/ 牌组预设与 FSRS 参数（with_deck_configs）/ 兼容 Anki（不附带
///   fushi-ext）。范围里有 FSRS-7 牌组且带预设时，内联提示「Anki 里会改用 FSRS-6」。
/// - .csv / .tsv：是否保留排版代码（改完要再导入时打开）。
///
/// 上次的选择记在偏好 [kSrsExportOptionsPrefKey] 里（见 [readSrsExportSettings]）。
library;

import 'dart:convert';

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/srs/apkg/srs_export_options.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 偏好键：上次导出时的选择（String，[SrsExportSettings.toJson] 的 JSON；键名是只有 .apkg 时定的，冻结）。
/// 与导入选项同理是普通偏好（随 Profile 快照 / 备份走），不进复习的事件存储。
const String kSrsExportOptionsPrefKey = 'srs_export_anki_options';

/// 读上次的选择；没有 / 坏值回落到默认值（= 此前唯一的导出行为）。
SrsExportSettings readSrsExportSettings(PrefStore prefs) {
  final Object? raw = prefs.getPref(kSrsExportOptionsPrefKey, defaultValue: '');
  if (raw is! String || raw.isEmpty) return const SrsExportSettings();
  try {
    final Object? json = jsonDecode(raw);
    if (json is Map) {
      return SrsExportSettings.fromJson(json.cast<String, Object?>());
    }
  } on FormatException {
    // 坏值：按默认值处理，下次确认时覆盖。
  }
  return const SrsExportSettings();
}

Future<void> writeSrsExportSettings(
  PrefStore prefs,
  SrsExportSettings settings,
) => prefs.setPref(kSrsExportOptionsPrefKey, jsonEncode(settings.toJson()));

/// 弹出选项对话框；取消返回 null。[usesFsrs7] = 导出范围里有 FSRS-7 牌组；[deckName] = 只导出
/// 这个牌组（全名，标题里写明范围），null = 全部牌组。
Future<SrsExportSettings?> showSrsExportOptionsDialog({
  required BuildContext context,
  required SrsExportSettings initial,
  required bool usesFsrs7,
  String? deckName,
}) => showAppDialog<SrsExportSettings>(
  context: context,
  builder: (BuildContext dialogContext) => SrsExportOptionsDialog(
    initial: initial,
    usesFsrs7: usesFsrs7,
    deckName: deckName,
  ),
);

class SrsExportOptionsDialog extends StatefulWidget {
  const SrsExportOptionsDialog({
    required this.initial,
    required this.usesFsrs7,
    this.deckName,
    super.key,
  });

  final SrsExportSettings initial;
  final bool usesFsrs7;

  /// 只导出的牌组全名；null = 全部牌组。
  final String? deckName;

  /// 对话框正文宽度（与导入选项对话框同档）。
  static const double contentWidth = 520;

  @override
  State<SrsExportOptionsDialog> createState() => _SrsExportOptionsDialogState();
}

class _SrsExportOptionsDialogState extends State<SrsExportOptionsDialog> {
  late SrsExportSettings _settings = widget.initial;

  void _set(SrsAnkiExportOptions next) =>
      setState(() => _settings = _settings.copyWith(anki: next));

  String _formatDescription(SrsExportFormat format) => switch (format) {
    SrsExportFormat.apkg => t.srs_export_format_apkg_desc,
    SrsExportFormat.csv || SrsExportFormat.tsv => t.srs_export_format_text_desc,
    SrsExportFormat.xlsx => t.srs_export_format_xlsx_desc,
  };

  /// 选中格式自己的开关；没有就是空。
  List<Widget> _formatRows() {
    final SrsAnkiExportOptions o = _settings.anki;
    return switch (_settings.format) {
      SrsExportFormat.apkg => <Widget>[
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('srs-export-with-scheduling'),
          title: t.srs_export_with_scheduling,
          subtitle: t.srs_export_with_scheduling_desc,
          subtitleMaxLines: 3,
          value: o.withScheduling,
          onChanged: (bool v) => _set(o.copyWith(withScheduling: v)),
        ),
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('srs-export-with-deck-configs'),
          title: t.srs_export_with_deck_configs,
          subtitle: t.srs_export_with_deck_configs_desc,
          subtitleMaxLines: 3,
          value: o.withDeckConfigs,
          onChanged: (bool v) => _set(o.copyWith(withDeckConfigs: v)),
        ),
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('srs-export-anki-compatible'),
          title: t.srs_export_anki_compatible,
          subtitle: t.srs_export_anki_compatible_desc,
          subtitleMaxLines: 4,
          value: o.ankiCompatible,
          onChanged: (bool v) => _set(o.copyWith(ankiCompatible: v)),
        ),
      ],
      SrsExportFormat.csv || SrsExportFormat.tsv => <Widget>[
        AdaptiveSettingsSwitchRow(
          key: const ValueKey<String>('srs-export-keep-html'),
          title: t.srs_export_keep_html,
          subtitle: t.srs_export_keep_html_desc,
          subtitleMaxLines: 5,
          value: _settings.keepHtml,
          onChanged: (bool v) =>
              setState(() => _settings = _settings.copyWith(keepHtml: v)),
        ),
      ],
      SrsExportFormat.xlsx => const <Widget>[],
    };
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Size screen = MediaQuery.sizeOf(context);
    final double insetX = (screen.width * 0.05).clamp(16.0, 40.0);
    int step = 0;
    Widget stagger(Widget child) =>
        FushiStaggeredEntrance(index: step++, child: child);
    return FushiAlertDialog(
      insetPadding: EdgeInsets.symmetric(horizontal: insetX, vertical: 24),
      title: Text(
        widget.deckName == null
            ? t.srs_export_options_title
            : t.srs_export_deck_title(deck: widget.deckName!),
        key: const ValueKey<String>('srs-export-options-title'),
      ),
      content: SizedBox(
        width: SrsExportOptionsDialog.contentWidth,
        child: FushiEntranceScope(
          child: Column(
            key: const ValueKey<String>('srs-export-options'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              stagger(
                AdaptiveSettingsSection(
                  children: <Widget>[
                    AdaptiveSettingsSegmentedRow<SrsExportFormat>(
                      key: const ValueKey<String>('srs-export-format'),
                      title: t.srs_export_format,
                      subtitle: _formatDescription(_settings.format),
                      segments: <ButtonSegment<SrsExportFormat>>[
                        for (final SrsExportFormat f in SrsExportFormat.values)
                          ButtonSegment<SrsExportFormat>(
                            value: f,
                            label: Text('.${f.name}'),
                          ),
                      ],
                      selected: _settings.format,
                      onChanged: (SrsExportFormat f) => setState(
                        () => _settings = _settings.copyWith(format: f),
                      ),
                    ),
                    ..._formatRows(),
                  ],
                ),
              ),
              if (widget.usesFsrs7 &&
                  _settings.format == SrsExportFormat.apkg &&
                  _settings.anki.withDeckConfigs) ...<Widget>[
                SizedBox(height: tokens.spacing.gap),
                stagger(
                  FushiInlineNotice(
                    key: const ValueKey<String>('srs-export-fsrs7-note'),
                    message: t.srs_export_fsrs7_note,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: t.cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          key: const ValueKey<String>('srs-export-confirm'),
          label: t.srs_export_action,
          kind: FushiDialogActionKind.primary,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(_settings),
        ),
      ],
    );
  }
}
