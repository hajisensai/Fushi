/// 「查词弹窗按钮」列表（`card_creation.popup_buttons.list`）在控制通道上的等价操作：
/// `fushi_cli config items card_creation.popup_buttons.list ls|add|set|rm`。
///
/// 记录 = 词条头上的一个槽位（内置按钮的 wire 名，或额外制卡按钮 `scheme:<id>`），
/// 顺序即显示顺序。改动全走设置页列表同一组纯函数（[PopupHeaderButtonsConfig.moved]
/// / [PopupHeaderButtonsConfig.withTier] / [PopupHeaderButtonsConfig.withScheme] /
/// [PopupHeaderButtonsConfig.withoutScheme]）与同一个落盘口
/// `PreferencesRepository.setPopupHeaderButtons`。
///
/// - add：新建一颗额外制卡按钮（同「添加制卡按钮」编辑器）；
/// - set：任意槽位可改 `position` / `tier`；制卡按钮另可改方案字段；
/// - rm：只删制卡按钮（内置按钮用 `tier=hidden` 隐藏）。
library;

import 'dart:convert';

import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/popup_header_buttons_list.dart'
    show popupHeaderButtonIdentity;

bool _parseBool(String raw, String name) {
  switch (raw.trim().toLowerCase()) {
    case 'true' || '1' || 'yes' || 'on':
      return true;
    case 'false' || '0' || 'no' || 'off':
      return false;
  }
  throw ArgumentError('$name 必须是 true / false');
}

/// 档位：`tier`（pinned = 常驻 / more = 收进「⋯」/ hidden），旧参数 `hidden=true|false`
/// 照样认（false = 放回「⋯」）。两个都没给返回 null。
PopupHeaderButtonTier? _parseTier(String slot, Map<String, String> fields) {
  final String? raw = fields['tier'];
  final PopupHeaderButtonTier tier;
  if (raw != null) {
    tier = PopupHeaderButtonTier.values.firstWhere(
      (PopupHeaderButtonTier t) => t.name == raw.trim().toLowerCase(),
      orElse: () => throw ArgumentError('tier 必须是 pinned / more / hidden'),
    );
  } else if (fields['hidden'] case final String hidden) {
    final bool canMore = PopupHeaderButtonsConfig.tiersFor(
      slot,
    ).contains(PopupHeaderButtonTier.more);
    tier = _parseBool(hidden, 'hidden')
        ? PopupHeaderButtonTier.hidden
        : (canMore ? PopupHeaderButtonTier.more : PopupHeaderButtonTier.pinned);
  } else {
    return null;
  }
  if (!PopupHeaderButtonsConfig.tiersFor(slot).contains(tier)) {
    throw ArgumentError('按钮「$slot」不能放进 ${tier.name}');
  }
  return tier;
}

/// 字段模板：JSON 对象 `{"字段名": "模板"}`；值为空串 = 这颗按钮让该字段留空。
Map<String, String> _parseTemplates(String raw) {
  if (raw.trim().isEmpty) return const <String, String>{};
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException catch (e) {
    throw FormatException('field_templates 不是 JSON：${e.message}');
  }
  if (decoded is! Map) {
    throw const FormatException('field_templates 必须是 {"字段名": "模板"} 对象');
  }
  final Map<String, String> out = <String, String>{};
  decoded.forEach((Object? k, Object? v) {
    if (v is! String) {
      throw FormatException('field_templates 里「$k」的值必须是字符串');
    }
    out['$k'] = v;
  });
  return out;
}

/// 空串 = 跟随设置（null），其余去首尾空白原样。
String? _optionalName(String raw) => raw.trim().isEmpty ? null : raw.trim();

Map<String, Object?> _record(PopupHeaderButtonsConfig config, int index) {
  final String slot = config.order[index];
  final PopupMiningScheme? scheme =
      slot.startsWith(kPopupMiningSchemeSlotPrefix)
      ? config.schemeById(slot.substring(kPopupMiningSchemeSlotPrefix.length))
      : null;
  final PopupHeaderButton? builtin = PopupHeaderButton.fromWire(slot);
  return <String, Object?>{
    'id': slot,
    'position': index,
    'kind': scheme != null ? 'scheme' : 'builtin',
    'label': scheme != null
        ? scheme.label
        : (builtin == null ? slot : popupHeaderButtonIdentity(builtin).label),
    'tier': config.tierOf(slot).name,
    'hidden': config.isHidden(slot),
    if (scheme != null) ...<String, Object?>{
      'deck': scheme.deckName,
      'note_type': scheme.noteTypeName,
      'field_templates': scheme.fieldTemplates,
      'omit_audio': scheme.omitAudio,
      'omit_image': scheme.omitImage,
      'open_advanced': scheme.openAdvanced,
    },
  };
}

/// 当前全部槽位（记录形式，顺序即显示顺序）。
List<Map<String, Object?>> listPopupHeaderButtonsForCli(
  PreferencesRepository prefs,
) {
  final PopupHeaderButtonsConfig config = prefs.popupHeaderButtons;
  return <Map<String, Object?>>[
    for (int i = 0; i < config.order.length; i++) _record(config, i),
  ];
}

int _indexOf(PopupHeaderButtonsConfig config, String id) {
  final int index = config.order.indexOf(id);
  if (index < 0) {
    throw ArgumentError(
      '没有按钮槽位「$id」（config items card_creation.popup_buttons.list ls）',
    );
  }
  return index;
}

/// 按字段改一套方案（只改给出的）。
PopupMiningScheme _applySchemeFields(
  PopupMiningScheme scheme,
  Map<String, String> fields,
) {
  final String? label = fields['label'];
  if (label != null && label.trim().isEmpty) {
    throw ArgumentError('label 不能为空');
  }
  final String? deck = fields['deck'];
  final String? noteType = fields['note_type'];
  final String? templates = fields['field_templates'];
  final String? omitAudio = fields['omit_audio'];
  final String? omitImage = fields['omit_image'];
  final String? openAdvanced = fields['open_advanced'];
  return scheme.copyWith(
    label: label?.trim(),
    deckName: deck == null ? null : _optionalName(deck),
    clearDeckName: deck != null && _optionalName(deck) == null,
    noteTypeName: noteType == null ? null : _optionalName(noteType),
    clearNoteTypeName: noteType != null && _optionalName(noteType) == null,
    fieldTemplates: templates == null ? null : _parseTemplates(templates),
    omitAudio: omitAudio == null ? null : _parseBool(omitAudio, 'omit_audio'),
    omitImage: omitImage == null ? null : _parseBool(omitImage, 'omit_image'),
    openAdvanced: openAdvanced == null
        ? null
        : _parseBool(openAdvanced, 'open_advanced'),
  );
}

/// 新建一颗额外制卡按钮（插在最后一颗制卡按钮之后，同编辑器「添加」）。
Future<Map<String, Object?>> addPopupMiningSchemeForCli(
  PreferencesRepository prefs,
  Map<String, String> fields,
) async {
  final String label = (fields['label'] ?? '').trim();
  if (label.isEmpty) throw ArgumentError('label 不能为空');
  final PopupMiningScheme scheme = _applySchemeFields(
    PopupMiningScheme(id: newPopupMiningSchemeId(), label: label),
    fields,
  );
  PopupHeaderButtonsConfig next = prefs.popupHeaderButtons.withScheme(scheme);
  final PopupHeaderButtonTier? tier = _parseTier(scheme.slot, fields);
  if (tier != null) next = next.withTier(scheme.slot, tier);
  await prefs.setPopupHeaderButtons(next);
  return _record(next, next.order.indexOf(scheme.slot));
}

/// 改一个槽位：`position`（0 = 最前）/ `tier`，制卡按钮另可改方案字段。
Future<Map<String, Object?>> updatePopupHeaderButtonForCli(
  PreferencesRepository prefs,
  String id,
  Map<String, String> fields,
) async {
  PopupHeaderButtonsConfig next = prefs.popupHeaderButtons;
  _indexOf(next, id);
  final bool isScheme = id.startsWith(kPopupMiningSchemeSlotPrefix);
  const Set<String> schemeFields = <String>{
    'label',
    'deck',
    'note_type',
    'field_templates',
    'omit_audio',
    'omit_image',
    'open_advanced',
  };
  final Iterable<String> schemeGiven = fields.keys.where(schemeFields.contains);
  if (schemeGiven.isNotEmpty) {
    if (!isScheme) {
      throw ArgumentError(
        '内置按钮只能改 position / tier（${schemeGiven.join(' / ')} 只属于制卡按钮）',
      );
    }
    final PopupMiningScheme scheme = next.schemeById(
      id.substring(kPopupMiningSchemeSlotPrefix.length),
    )!;
    next = next.withScheme(_applySchemeFields(scheme, fields));
  }
  final PopupHeaderButtonTier? tier = _parseTier(id, fields);
  if (tier != null) next = next.withTier(id, tier);
  final String? position = fields['position'];
  if (position != null) {
    final int? to = int.tryParse(position.trim());
    if (to == null || to < 0) {
      throw ArgumentError('position 必须是 ≥0 的整数（0 = 最前）');
    }
    next = next.moved(_indexOf(next, id), to.clamp(0, next.order.length - 1));
  }
  await prefs.setPopupHeaderButtons(next);
  return _record(next, _indexOf(next, id));
}

/// 删一颗额外制卡按钮；内置按钮不能删。
Future<void> removePopupMiningSchemeForCli(
  PreferencesRepository prefs,
  String id,
) async {
  final PopupHeaderButtonsConfig config = prefs.popupHeaderButtons;
  _indexOf(config, id);
  if (!id.startsWith(kPopupMiningSchemeSlotPrefix)) {
    throw ArgumentError('内置按钮不能删除，用 set $id --arg tier=hidden 隐藏');
  }
  await prefs.setPopupHeaderButtons(
    config.withoutScheme(id.substring(kPopupMiningSchemeSlotPrefix.length)),
  );
}
