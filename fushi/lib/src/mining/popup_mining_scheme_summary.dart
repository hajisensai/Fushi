// 额外制卡按钮（拍板台 b1JDe8McbS，[PopupMiningScheme]）「这颗按钮做什么」的文字：设置 ›
// 查词弹窗按钮的列表行说明、查词弹窗里按钮的悬停提示都从这里取，两处不会各写一份而漂移。
// 与设计系统无关（只出文字）。
library;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';

/// [scheme] 与当前制卡设置不同的各项（卡组、笔记类型、卡型、改写的字段数、不要音频 /
/// 图片），按这个顺序；全跟随设置时为空。
List<String> popupMiningSchemeDetails(PopupMiningScheme scheme) => <String>[
  if (scheme.deckName != null) scheme.deckName!,
  if (scheme.noteTypeName != null) scheme.noteTypeName!,
  if (scheme.cardType != null) cardTypeLabel(scheme.cardType!),
  if (scheme.fieldTemplates.isNotEmpty)
    t.popup_mining_scheme_summary_fields(count: scheme.fieldTemplates.length),
  if (scheme.omitAudio) t.popup_mining_scheme_omit_audio,
  if (scheme.omitImage) t.popup_mining_scheme_omit_image,
];

/// 查词弹窗里按钮悬停提示的第二行（名字之下）；全跟随设置时为空串。
String popupMiningSchemeTipDetails(PopupMiningScheme scheme) =>
    popupMiningSchemeDetails(scheme).join(' · ');
