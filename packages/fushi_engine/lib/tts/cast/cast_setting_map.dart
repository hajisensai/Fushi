import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';

/// 在同一次最长匹配中处理两张表。只在当前任务合并，绝不写回系列档案。
extension CastSettingMap on SettingMap {
  List<CastTextSubstitution> maskingTable(List<CastTextSubstitution> table) =>
      _merge(table, true);

  List<CastTextSubstitution> renderingTable(List<CastTextSubstitution> table) =>
      _merge(table, false);

  List<CastTextSubstitution> _merge(
    List<CastTextSubstitution> table,
    bool masked,
  ) {
    if (isEmpty) return table;
    return <CastTextSubstitution>[
      for (final MapEntry<String, String> entry in tokens.entries)
        if (masked)
          CastTextSubstitution(source: entry.key, replacement: entry.value)
        else
          _RenderSetting(this, entry.key, entry.value),
      for (final CastTextSubstitution row in table)
        if (!tokens.containsKey(row.source))
          // 旧表的输出也可能含有受保护的词。只在 AI 副本遮盖，不递归改写成品。
          if (masked && row.enabled && !row.isName)
            row.copyWith(replacement: mask(row.replacement))
          else
            row,
    ];
  }
}

class _RenderSetting extends CastTextSubstitution {
  const _RenderSetting(this.settings, String source, String token)
    : super(source: source, replacement: token);
  final SettingMap settings;
  @override
  String get resolvedReplacement => settings.restore(replacement);
}
