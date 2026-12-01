import 'anki_models.dart';
import 'fushi_field_role.dart';

/// Lapis / Kiku 笔记类型预设（Kiku 字段名与 Lapis 相同）。
///
/// 只负责「认出它」与「它的默认映射」；分派（选卡优先级、补默认映射）统一走
/// `NoteTypePresets`（`note_type_preset.dart`）。
abstract final class LapisPreset {
  static bool matches(AnkiNoteType noteType) =>
      isLapisNamed(noteType.name) || hasLapisFieldFingerprint(noteType.fields);

  /// [noteType] 里能认出的 Lapis 字段（按字段名归一后对上 Lapis 名）的默认映射——与 [matches]
  /// 同一套归一，认领了的字段变体（`expression` / `Main Definition`）同样拿到默认映射。
  static Map<String, String> defaultMappings(AnkiNoteType noteType) =>
      <String, String>{
        for (final String f in noteType.fields)
          if (lapisRoleOfFieldName(f)?.defaultMapping case final String m) f: m,
      };
}

/// 「这是不是 Lapis」的名字判据：笔记类型名含「lapis」（不分大小写）。Anki 侧预设认领
/// （[LapisPreset.matches]）与复习侧旧 Lapis 变体识别（`srsDetectLapisVariant`）共用。
bool isLapisNamed(String noteTypeName) =>
    noteTypeName.toLowerCase().contains('lapis');

/// Lapis 字段指纹的角色：Expression + MainDefinition + Sentence。
const List<FushiFieldRole> _kLapisFingerprint = <FushiFieldRole>[
  FushiFieldRole.term,
  FushiFieldRole.mainDefinition,
  FushiFieldRole.sentence,
];

/// 「这是不是 Lapis」的字段判据：字段（归一后，[normalizeFieldRoleName]）含 Lapis 指纹三字段。
/// 与 [isLapisNamed] 一样是 Anki 侧与复习侧的唯一判据。
bool hasLapisFieldFingerprint(Iterable<String> fieldNames) {
  final Set<String> names = <String>{
    for (final String f in fieldNames) normalizeFieldRoleName(f),
  };
  return _kLapisFingerprint.every(
    (FushiFieldRole r) => names.contains(normalizeFieldRoleName(r.lapisName!)),
  );
}

/// 字段名（归一后）是哪个角色的 Lapis 名；不是返回 null。
FushiFieldRole? lapisRoleOfFieldName(String fieldName) =>
    _lapisRoleByNormalizedName[normalizeFieldRoleName(fieldName)];

final Map<String, FushiFieldRole> _lapisRoleByNormalizedName =
    <String, FushiFieldRole>{
      for (final FushiFieldRole r in FushiFieldRole.values)
        if (r.lapisName != null) normalizeFieldRoleName(r.lapisName!): r,
    };
