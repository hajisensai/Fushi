// 设置 › 制卡 ›「卡片内容」的「卡型」（[AnkiSettings.cardType]）看的笔记类型。两种制卡目标都
// 生效（Anki 与 Fushi 复习同一实现 `MiningRequestOverrides.effectiveMapping`），所以选项要跟着
// 「卡此刻落进的那个笔记类型」走：[cardTypeNoteTypeFor] 定笔记类型，[cardTypeSettingChoices] /
// [cardTypeUnsupportedNoteType] 定这一行此刻能选什么、要不要提示。行本身是 schema 声明项
// （`settings_schema_card_creation.dart` 的 `cardCreationCardTypeItem`），这里只出值，不画控件。
library;

import 'package:fushi_anki/fushi_anki.dart'
    show AnkiNoteType, AnkiSettings, CardType;

import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/srs/srs_mining_choices.dart';

/// 卡型行看的笔记类型：[name] 是界面名（提示里用），[fields] 是认卡型开关用的字段名；
/// [fields] 为 null = 还不知道（复习选项没读到），这时不按笔记类型收窄选项、也不提示。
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

/// 「卡型」行此刻可选的值：null（「照笔记类型」）+ [noteType] 支持的卡型（[cardTypeChoices]）。
/// 已存的 [selected] 这个笔记类型做不出来时照样列出（不静默丢）。字段还不知道
/// （[CardTypeNoteType.fields] 为 null）时判断不了支持与否，列全部卡型——「不知道」不等于
/// 「不支持」，设置页与 `fushi_cli config` 都不该在复习选项读到之前拒收一个合法卡型。
List<CardType?> cardTypeSettingChoices(
  CardTypeNoteType noteType,
  CardType? selected,
) {
  final List<String>? fields = noteType.fields;
  if (fields == null) return <CardType?>[null, ...CardType.values];
  return cardTypeChoices(fields, current: selected);
}

/// 已存的 [selected] 在 [noteType] 上做不出来（制卡时不生效、卡保持映射里的卡型）时，为该
/// 笔记类型的界面名（提示用）；做得出来、没选卡型、或笔记类型还不知道，为 null。
String? cardTypeUnsupportedNoteType(
  CardTypeNoteType noteType,
  CardType? selected,
) {
  final List<String>? fields = noteType.fields;
  final String? name = noteType.name;
  if (fields == null || name == null) return null;
  return cardTypeUnsupported(fields, selected) ? name : null;
}
