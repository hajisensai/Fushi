/// 「AI › 卡片字段 AI」里用户复制出来的提示词变体（`ai.field_prompt.variants`）在控制通道
/// 上的等价操作：`fushi_cli config items ai.field_prompt.variants ls|add|set|rm`。
///
/// 这一行是 `userOnly`（用户亲手写的提示词）：AI 助手经控制通道只能 `ls`，增删改由
/// `ctl_settings_routes.dart` 按 `isModelWritableSetting` 拒（与 `settings.set` 同一判据）。
///
/// 增删改走提示词编辑页同一组纯函数（[AiSrsFieldActions.addVariant] /
/// [AiSrsFieldActions.updateVariant] / [AiSrsFieldActions.removeVariant]）与同一个落盘口
/// `PreferencesRepository.setAiFieldActions`；新建不给名字时用编辑页「复制」同一个默认名
/// [srsFieldAiCopyVariantName]，不给正文时复制该任务当前生效的三部分（同「复制」）。
library;

import 'package:fushi/src/ai/ai_srs_field_actions.dart';
import 'package:fushi/src/ai/ai_srs_field_assistant.dart';
import 'package:fushi/src/ai/ai_srs_field_reply.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_sheet.dart'
    show srsFieldAiCopyVariantName, srsFieldAiTaskLabel;

Map<String, Object?> _record(AiSrsFieldVariant v) => <String, Object?>{
  'id': v.id,
  'task': v.taskWire,
  'name': v.name,
  'template': v.prompt.template,
  'guidance': v.prompt.guidance,
  'mode': aiSrsFieldResponseModeWire(v.prompt.mode),
};

/// 全部认得的变体（记录形式，保存顺序）。
List<Map<String, Object?>> listAiFieldPromptVariantsForCli(
  PreferencesRepository prefs,
) => <Map<String, Object?>>[
  for (final AiSrsFieldVariant v in prefs.aiFieldActions.knownVariants)
    _record(v),
];

AiSrsFieldTask _parseTask(String raw) =>
    aiSrsFieldTaskFromWire(raw.trim()) ??
    (throw ArgumentError(
      'task 取 ${AiSrsFieldTask.values.map(aiSrsFieldTaskWire).join(' / ')}',
    ));

AiSrsFieldResponseMode _parseMode(String raw) =>
    aiSrsFieldResponseModeFromWire(raw.trim()) ??
    (throw ArgumentError('mode 取 structured / plain'));

/// 按字段改三部分（只改给出的）；校验同编辑页的「保存」门：模板不能空、两段都不能超长。
AiSrsFieldActionPrompt _applyPrompt(
  AiSrsFieldActionPrompt base,
  Map<String, String> fields,
) {
  final AiSrsFieldActionPrompt next = base.copyWith(
    template: fields['template'],
    guidance: fields['guidance'],
    mode: fields['mode'] == null ? null : _parseMode(fields['mode']!),
  );
  if (next.template.trim().isEmpty) throw ArgumentError('template 不能为空');
  if (next.template.length > kAiSrsFieldPromptMax ||
      next.guidance.length > kAiSrsFieldPromptMax) {
    throw ArgumentError('template / guidance 每段最多 $kAiSrsFieldPromptMax 字');
  }
  return next;
}

/// 改名校验：不能空、同一任务下不能撞名（下拉里就分不出来了）。
String _checkName(
  AiSrsFieldActions actions,
  AiSrsFieldTask task,
  String name, {
  String? exceptId,
}) {
  final String trimmed = name.trim();
  if (trimmed.isEmpty) throw ArgumentError('name 不能为空');
  if (actions.variantNameTaken(task, trimmed, exceptId: exceptId)) {
    throw ArgumentError('「${aiSrsFieldTaskWire(task)}」下已有叫「$trimmed」的变体');
  }
  return trimmed;
}

AiSrsFieldVariant _require(AiSrsFieldActions actions, String id) {
  final AiSrsFieldVariant? v = actions.variant(id);
  if (v == null || v.task == null) {
    throw ArgumentError(
      '没有提示词变体「$id」（config items ai.field_prompt.variants ls）',
    );
  }
  return v;
}

Future<Map<String, Object?>> addAiFieldPromptVariantForCli(
  PreferencesRepository prefs,
  Map<String, String> fields,
) async {
  final String? taskRaw = fields['task'];
  if (taskRaw == null) throw ArgumentError('新增变体需要 task');
  final AiSrsFieldTask task = _parseTask(taskRaw);
  final AiSrsFieldActions actions = prefs.aiFieldActions;
  final String? nameRaw = fields['name'];
  final String name = nameRaw == null
      ? srsFieldAiCopyVariantName(actions, task, srsFieldAiTaskLabel(task))
      : _checkName(actions, task, nameRaw);
  final (AiSrsFieldActions next, AiSrsFieldVariant created) = actions
      .addVariant(
        task: task,
        name: name,
        prompt: _applyPrompt(actions.promptFor(AiSrsFieldAction(task)), fields),
      );
  await prefs.setAiFieldActions(next);
  return _record(created);
}

Future<Map<String, Object?>> updateAiFieldPromptVariantForCli(
  PreferencesRepository prefs,
  String id,
  Map<String, String> fields,
) async {
  if (fields.containsKey('task')) {
    throw ArgumentError('变体的任务不能改（新建一个该任务的变体）');
  }
  final AiSrsFieldActions actions = prefs.aiFieldActions;
  final AiSrsFieldVariant v = _require(actions, id);
  final String? nameRaw = fields['name'];
  final AiSrsFieldActions next = actions.updateVariant(
    id,
    name: nameRaw == null
        ? null
        : _checkName(actions, v.task!, nameRaw, exceptId: id),
    prompt: _applyPrompt(v.prompt, fields),
  );
  await prefs.setAiFieldActions(next);
  return _record(next.variant(id)!);
}

Future<void> removeAiFieldPromptVariantForCli(
  PreferencesRepository prefs,
  String id,
) async {
  final AiSrsFieldActions actions = prefs.aiFieldActions;
  _require(actions, id);
  await prefs.setAiFieldActions(actions.removeVariant(id));
}
