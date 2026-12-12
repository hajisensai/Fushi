// 设置 › 制卡 ›「卡片内容」的「卡型」行（[AnkiSettings.cardType]）。两种制卡目标都生效
// （Anki 与 Fushi 复习同一实现 `MiningRequestOverrides.effectiveMapping`），所以选项要跟着
// 「卡此刻落进的那个笔记类型」走：[cardTypeNoteTypeFor] 定笔记类型，[AnkiCardTypeRow] 画行。
library;

import 'package:fushi_anki/fushi_anki.dart'
    show AnkiNoteType, AnkiSettings, CardType;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/srs/srs_mining_choices.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// 卡型行看的笔记类型：[name] 是界面名（提示里用），[fields] 是认卡型开关用的字段名；
/// [fields] 为 null = 还不知道（复习选项没读到），只列「照笔记类型」与已存的卡型、不提示。
typedef CardTypeNoteType = ({String? name, List<String>? fields});

/// 制卡此刻落进的笔记类型。[toLocalReview]（`MiningDestination.landsInLocalReview`，与制卡
/// 方案编辑器的落点同一判据）时是解析后的复习笔记类型（null = 内置 Lapis），字段与制卡同一
/// 口径（[SrsMiningChoices.resolvedSchemeFields]）；否则是 Anki 设置里选的笔记类型，字段与
/// `AnkiSettings.forRequest` 同一口径（选中的类型没拉到时用字段映射的键）。
CardTypeNoteType cardTypeNoteTypeFor({
  required bool toLocalReview,
  required SrsMiningChoices? srsChoices,
  required AnkiSettings settings,
}) {
  if (toLocalReview) {
    final SrsMiningChoices? choices = srsChoices;
    if (choices == null) return (name: null, fields: null);
    return (
      name: choices.resolvedNoteTypeName ?? 'Lapis',
      fields: <String>[
        for (final SrsSchemeField f in choices.resolvedSchemeFields) f.name,
      ],
    );
  }
  final AnkiNoteType? type = settings.selectedNoteType;
  return (
    name: type?.name ?? settings.selectedNoteTypeName,
    fields: type?.fields ?? settings.fieldMappings.keys.toList(),
  );
}

/// 「卡型」行：「照笔记类型」+ [noteType] 支持的卡型（[cardTypeChoices]）。已存的 [selected]
/// 这个笔记类型做不出来时照样列出（不静默丢），下方提示它不生效、卡保持原本的卡型。
///
/// 选择控件是 [AdaptiveSettingsPickerRow]（M3E 下拉 / Apple 分段或弹出按钮，跟随设计系统），
/// 提示是 [FushiInlineNotice]；本类只做组合，与设计系统无关。
class AnkiCardTypeRow extends StatelessWidget {
  const AnkiCardTypeRow({
    required this.selected,
    required this.noteType,
    required this.onChanged,
    super.key,
  });

  final CardType? selected;
  final CardTypeNoteType noteType;
  final ValueChanged<CardType?> onChanged;

  /// 要提示「做不出来」时的笔记类型名；不用提示为 null。
  String? get _unsupportedIn {
    final List<String>? fields = noteType.fields;
    final String? name = noteType.name;
    if (fields == null || name == null) return null;
    return cardTypeUnsupported(fields, selected) ? name : null;
  }

  @override
  Widget build(BuildContext context) {
    final Widget picker = AdaptiveSettingsPickerRow<CardType?>(
      key: const ValueKey<String>('anki-card-type'),
      title: t.anki_card_type,
      subtitle: t.anki_card_type_hint,
      controlBelow: true,
      selected: selected,
      options: <AdaptiveSettingsPickerOption<CardType?>>[
        for (final CardType? type in cardTypeChoices(
          noteType.fields ?? const <String>[],
          current: selected,
        ))
          AdaptiveSettingsPickerOption<CardType?>(
            value: type,
            label: type == null
                ? t.anki_card_type_note_type_default
                : cardTypeLabel(type),
          ),
      ],
      onChanged: onChanged,
    );
    final String? unsupportedIn = _unsupportedIn;
    if (unsupportedIn == null) return picker;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        picker,
        Padding(
          key: const ValueKey<String>('anki-card-type-unsupported'),
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacing.rowHorizontal,
            vertical: tokens.spacing.gap,
          ),
          child: FushiInlineNotice(
            severity: FushiNoticeSeverity.warning,
            message: t.anki_card_type_unsupported(noteType: unsupportedIn),
          ),
        ),
      ],
    );
  }
}
