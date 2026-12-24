// 额外制卡按钮（拍板台 b1JDe8McbS，[PopupMiningScheme]）「这颗按钮做什么」的文字：设置 ›
// 查词弹窗按钮的列表行说明、查词弹窗里按钮的提示都从这里取，两处不会各写一份而漂移
// （分行样式见拍板台 pr5389b 设计图）。与设计系统无关（只出文字）。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/mining/card_type_label.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi_anki/fushi_anki.dart' show BaseAnkiRepository;

/// 提示里最多列出几个改写字段的名字，其余只写总数。
const int kPopupMiningSchemeListedFields = 3;

/// 一颗制卡按钮的卡实际写进的牌组。
@immutable
class PopupMiningSchemeDeck {
  const PopupMiningSchemeDeck({
    required this.name,
    required this.inherited,
    this.pairedHost = false,
  });

  /// 还没问过制卡落点时：只知道按钮自己写的那个牌组。
  PopupMiningSchemeDeck.unresolved(PopupMiningScheme scheme)
    : name = scheme.deckName,
      inherited = scheme.deckName == null,
      pairedHost = false;

  /// 牌组全名（`父::子`）；null = 不知道（没选过牌组，或由已配对设备决定）。
  final String? name;

  /// 这颗按钮没单独设牌组，用的是设置里的那个。
  final bool inherited;

  /// 卡转发给已配对设备、牌组由那台设备决定。
  final bool pairedHost;

  /// 提示里牌组一行的正文。
  String get value => switch (name) {
    final String deck => miningDeckPath(deck),
    null => pairedHost ? t.popup_mining_scheme_deck_paired : '',
  };

  /// 正文后面的淡色附注（「跟随设置」）；没有时为空串。
  String get note =>
      inherited && !pairedHost ? t.popup_mining_scheme_inherit : '';

  /// 注入 / 回给 popup.js 的形态。
  Map<String, Object?> toJson() => <String, Object?>{
    'value': value,
    'note': note,
  };

  @override
  bool operator ==(Object other) =>
      other is PopupMiningSchemeDeck &&
      other.name == name &&
      other.inherited == inherited &&
      other.pairedHost == pairedHost;

  @override
  int get hashCode => Object.hash(name, inherited, pairedHost);
}

/// 牌组层级写成 `父 › 子`（Anki 的全名用 `::` 分层）。
String miningDeckPath(String deckName) => deckName.split('::').join(' › ');

/// 提示里牌组之外的各行（标签 + 内容），只有这颗按钮单独设了的才有。
List<({String label, String value})> popupMiningSchemeRows(
  PopupMiningScheme scheme,
) => <({String label, String value})>[
  if (scheme.noteTypeName case final String type)
    (label: t.anki_note_type, value: type),
  if (scheme.cardType case final cardType?)
    (label: t.popup_mining_scheme_card_type, value: cardTypeLabel(cardType)),
  if (scheme.fieldTemplates.isNotEmpty)
    (
      label: t.popup_mining_scheme_fields_changed,
      value: _changedFields(scheme),
    ),
  if (_media(scheme) case final String media when media.isNotEmpty)
    (label: t.popup_mining_scheme_media, value: media),
  if (scheme.openAdvanced)
    (
      label: t.popup_mining_scheme_before_mining,
      value: t.popup_mining_scheme_open_advanced,
    ),
];

/// 注入 popup.js 的提示内容（`window.__fushiHeaderButtons.schemes[槽位].details`）。
/// 牌组先写按钮自己设的那个；实际落点由 `miningSchemeDecks` 桥现问（[resolvePopupMiningSchemeDecks]），
/// 顶栏切了牌组也不会留旧值。
Map<String, Object?> popupMiningSchemeTipJson(PopupMiningScheme scheme) =>
    <String, Object?>{
      'deckLabel': t.anki_deck,
      'deck': PopupMiningSchemeDeck.unresolved(scheme).toJson(),
      'separator': t.popup_mining_scheme_list_separator,
      'rows': <Map<String, Object?>>[
        for (final ({String label, String value}) row in popupMiningSchemeRows(
          scheme,
        ))
          <String, Object?>{'label': row.label, 'value': row.value},
      ],
    };

/// 设置列表行：同一份数据写成一行。
String popupMiningSchemeLine(
  PopupMiningScheme scheme,
  PopupMiningSchemeDeck deck,
) => <String>[
  switch ((deck.value, deck.note)) {
    ('', final String note) => note,
    (final String value, '') => value,
    (final String value, _) => t.popup_mining_scheme_deck_inherited(
      deck: value,
    ),
  },
  if (scheme.noteTypeName case final String type) type,
  if (scheme.cardType case final cardType?) cardTypeLabel(cardType),
  if (scheme.fieldTemplates.isNotEmpty)
    t.popup_mining_scheme_summary_overrides(fields: _changedFields(scheme)),
  if (_media(scheme) case final String media when media.isNotEmpty) media,
  if (scheme.openAdvanced) t.popup_mining_scheme_open_advanced,
].where((String part) => part.isNotEmpty).join(' · ');

/// 问当前制卡落点：[config] 里每颗按钮（槽位）的卡此刻会写进哪个牌组。问一次仓库读一次设置，
/// 没有按钮就不问。
Future<Map<String, PopupMiningSchemeDeck>> resolvePopupMiningSchemeDecks({
  required PopupHeaderButtonsConfig config,
  required BaseAnkiRepository repository,
  required bool pairedHost,
}) async => <String, PopupMiningSchemeDeck>{
  for (final PopupMiningScheme scheme in config.schemes)
    scheme.slot: PopupMiningSchemeDeck(
      name: await repository.miningTargetDeckName(scheme.overrides),
      inherited: scheme.deckName == null,
      pairedHost: pairedHost && scheme.deckName == null,
    ),
};

/// `miningSchemeDecks` 桥的回包（槽位 → 牌组一行），应用内弹窗与 app 外覆盖窗共用。
Future<Map<String, Object?>> popupMiningSchemeDecksBridgeReply({
  required PopupHeaderButtonsConfig config,
  required BaseAnkiRepository repository,
  required bool pairedHost,
}) async => <String, Object?>{
  for (final MapEntry<String, PopupMiningSchemeDeck> e
      in (await resolvePopupMiningSchemeDecks(
        config: config,
        repository: repository,
        pairedHost: pairedHost,
      )).entries)
    e.key: e.value.toJson(),
};

String _changedFields(PopupMiningScheme scheme) {
  final List<String> names = scheme.fieldTemplates.keys.toList();
  final String listed = names
      .take(kPopupMiningSchemeListedFields)
      .join(t.popup_mining_scheme_list_separator);
  return names.length <= kPopupMiningSchemeListedFields
      ? listed
      : t.popup_mining_scheme_fields_more(fields: listed, count: names.length);
}

String _media(PopupMiningScheme scheme) => <String>[
  if (scheme.omitAudio) t.popup_mining_scheme_omit_audio,
  if (scheme.omitImage) t.popup_mining_scheme_omit_image,
].join(t.popup_mining_scheme_list_separator);
