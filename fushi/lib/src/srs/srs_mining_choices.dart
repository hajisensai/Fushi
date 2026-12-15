// 制卡设置 / 制卡方案编辑器读的复习制卡选项值类型。放在叶子文件（不 import AppModel /
// Riverpod）：只用值类型的设置件（`popup_header_buttons_list.dart`）不必为它 import
// `srs_providers.dart` 而被拖进 AppModel 的 import 环（import_cycle_guard_test）。
// `srs_providers.dart` 原样转出。

import 'package:fushi_engine/srs/srs_miner.dart'
    show SrsResolvedMiningDestination;
import 'package:fushi_srs/fushi_srs.dart' show SrsNoteTypeView;

/// 制卡设置里「Fushi 复习」分组的数据：可选牌组 / 笔记类型 + 当前偏好解析后的落地
/// 位置（含被删回落）。
class SrsMiningChoices {
  const SrsMiningChoices({
    required this.decks,
    required this.noteTypes,
    required this.resolved,
    required this.lapisNoteTypeId,
    this.schemeFieldsByType = const <String, List<SrsSchemeField>>{},
  });

  /// (牌组 id, 「父::子」全名)，按全名排。
  final List<(String, String)> decks;
  final List<SrsNoteTypeView> noteTypes;
  final SrsResolvedMiningDestination resolved;
  final String lapisNoteTypeId;

  /// 笔记类型 id → 制卡方案编辑器（拍板台 b1JDe8McbS）给这个类型列的字段：方案里记模板用的
  /// 名字 + 不覆盖时继承的模板（`srsMiningSchemeFieldsFor`，与制卡同一口径）。
  final Map<String, List<SrsSchemeField>> schemeFieldsByType;

  /// 制卡此刻落进的笔记类型（[resolved]，null = 内置 Lapis）的字段，与 [schemeFieldsByType]
  /// 同一口径（制卡方案按这些名字记模板，卡型开关也按这些名字认）。
  List<SrsSchemeField> get resolvedSchemeFields =>
      schemeFieldsByType[resolved.noteType?.id ?? lapisNoteTypeId] ??
      const <SrsSchemeField>[];

  /// 制卡此刻落进的笔记类型的名字；内置 Lapis 没有类型记录时为 null。
  String? get resolvedNoteTypeName {
    final SrsNoteTypeView? type = resolved.noteType;
    if (type != null) return type.name;
    for (final SrsNoteTypeView v in noteTypes) {
      if (v.id == lapisNoteTypeId) return v.name;
    }
    return null;
  }
}

/// 制卡方案编辑器里的一个复习字段：方案按 [name] 记模板，[template] 是继承来的模板。
typedef SrsSchemeField = ({String name, String template});
