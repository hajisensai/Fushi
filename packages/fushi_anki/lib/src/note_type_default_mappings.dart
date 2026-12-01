import 'anki_models.dart';
import 'fushi_field_role.dart';

/// 任意笔记类型（非 Lapis）的默认字段映射：按字段名认出常见用途，认不出的首字段兜底。
///
/// 此前选了非 Lapis 笔记类型后映射一律被置成 `{}`，用户不手动配就每张卡都是空卡、被
/// 「All fields are empty」拒收（反馈 AGLC0BuaKB，iOS 韩语用户批量制卡 2/2 失败）。
/// 判据与学习语言无关：只看字段名，别名表覆盖英文 / 中文 / 日文 / 韩文常见写法。
///
/// 规则：
/// 1. 字段名经唯一的字段角色启发表（[fieldRoleOfName]）认出角色 → 该角色的默认占位符；同一标记只给第一个
///    命中的字段，避免两个字段灌进同一份内容。
/// 2. 首字段仍未映射 → `{expression}`（Anki 只看首字段判空，首字段必须有内容）。
/// 3. 全表还没有释义，且第二个字段未映射 → `{glossary}`（Basic 的 Front/Back 形态）。
Map<String, String> noteTypeDefaultMappings(AnkiNoteType noteType) {
  final Map<String, String> out = <String, String>{};
  final Set<String> used = <String>{};
  for (final String field in noteType.fields) {
    final String? marker = fieldRoleOfName(
      field,
    )?.pick(kMappingRolePreference)?.defaultHandlebar;
    if (marker == null || used.contains(marker)) continue;
    out[field] = marker;
    used.add(marker);
  }
  if (noteType.fields.isNotEmpty && !out.containsKey(noteType.fields.first)) {
    out[noteType.fields.first] = '{expression}';
    used.add('{expression}');
  }
  if (!used.contains('{glossary}') &&
      noteType.fields.length >= 2 &&
      !out.containsKey(noteType.fields[1])) {
    out[noteType.fields[1]] = '{glossary}';
  }
  return out;
}

/// [mappings] 里有没有任何一个键是 [noteType] 的字段。都不是 = 映射属于别的笔记类型
/// 或根本是空的，渲染出来必然整张空卡。
bool mappingsCoverNoteType(
  Map<String, String> mappings,
  AnkiNoteType noteType,
) => noteType.fields.any((String f) => (mappings[f] ?? '').trim().isNotEmpty);

/// 给任意笔记类型猜映射时，歧义名字（[FieldRoleMatch.ambiguous]）的取向：`pronunciation`
/// 当读音、裸「意思 / 释义 / translation」当全部释义（`{glossary}`，Basic 类型的背面）。
const FieldRolePreference kMappingRolePreference = FieldRolePreference(
  <FushiFieldRole>[FushiFieldRole.termReading, FushiFieldRole.glossary],
);
