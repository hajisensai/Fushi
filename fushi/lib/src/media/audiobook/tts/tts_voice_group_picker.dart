/// 给声音定分组的两个弹窗：选 / 新建一个组，以及按名字末尾的「(作品名)」一次分好。
/// 都走公共选择对话框（两套设计系统由它分派），只返回结果，不落盘。
library;

import 'package:fushi_engine/tts/tts_voice_groups.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

const String _kNoGroup = '';

/// 「新建分组」的值；组名都去过首尾空白，不会以换行开头。
const String _kNewGroup = '\nnew';

/// 选一个组：现有的 [groups] 或新建一个。返回组名（空串 = 不分组），null = 取消。
/// 新建的名字与现有组只差大小写 / 全半角时返回现有的那个。
Future<String?> showTtsVoiceGroupPicker(
  BuildContext context, {
  required List<String> groups,
  String? current,
}) async {
  final String? picked = await showFushiChoiceDialog<String>(
    context: context,
    title: t.audiobook_tts_voice_group,
    icon: FushiIcons.folder,
    selected: current,
    options: <FushiChoiceOption<String>>[
      FushiChoiceOption<String>(
        value: _kNoGroup,
        label: t.audiobook_tts_voice_group_none,
      ),
      for (final String group in groups)
        FushiChoiceOption<String>(value: group, label: group),
      FushiChoiceOption<String>(
        value: _kNewGroup,
        label: t.audiobook_tts_voice_group_new,
        icon: FushiIcons.add,
      ),
    ],
  );
  if (picked != _kNewGroup) return picked;
  if (!context.mounted) return null;
  final String? typed = await showFushiTextInputDialog(
    context: context,
    title: t.audiobook_tts_voice_group_new,
    labelText: t.audiobook_tts_voice_group,
    icon: FushiIcons.folder,
  );
  if (typed == null || typed.trim().isEmpty) return null;
  return canonicalTtsVoiceGroup(typed, groups);
}

/// 「按名字分组」：列出建议的组（默认全勾），返回分好组的清单；null = 取消或没有建议。
Future<List<TtsVoicePreset>?> showTtsVoiceGroupByNameDialog(
  BuildContext context,
  List<TtsVoicePreset> presets,
) async {
  final Map<String, List<String>> suggested = suggestTtsVoiceGroups(presets);
  if (suggested.isEmpty) return null;
  final Map<String, String> names = <String, String>{
    for (final TtsVoicePreset p in presets) p.id: p.name,
  };
  final Set<String>? picked = await showFushiMultiChoiceDialog<String>(
    context: context,
    title: t.audiobook_tts_voice_group_by_name,
    message: t.audiobook_tts_voice_group_by_name_hint,
    initial: suggested.keys.toSet(),
    minSelected: 1,
    options: <FushiChoiceOption<String>>[
      for (final MapEntry<String, List<String>> e in suggested.entries)
        FushiChoiceOption<String>(
          value: e.key,
          label: '${e.key} (${e.value.length})',
          subtitle: e.value.map((String id) => names[id]).join(', '),
        ),
    ],
  );
  if (picked == null) return null;
  List<TtsVoicePreset> next = presets;
  for (final String group in picked) {
    next = assignTtsVoiceGroup(next, suggested[group]!.toSet(), group);
  }
  return next;
}
