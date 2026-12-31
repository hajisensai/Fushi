/// 复习卡片字段的「AI 改写 / 补全」入口，笔记编辑页、浏览页检查器、复习页编辑底栏共用这一份
/// （BUG-5470：以前只有编辑页自己写了一份，检查器里同一个字段编辑器没有 AI 键）。
///
/// - 入口判据：AI 模块开着（[isAiModuleEnabled]，唯一 UI 判据）且字段装的是文字（[srsFieldAiEligible]）。
/// - 没有指派「复习卡片字段」的提供商就只提示、一个请求都不发（[srsFieldAiProvider]）。
/// - 提示词：内置动作 + 用户改动 / 变体（`ai_srs_field_actions.dart`），三个入口都经这里的
///   [showSrsFieldAiFor]：抽屉按选中的动作拼请求（与编辑页预览同一份），这里只负责把消息原样发出去；
///   输出语言按「设置 › AI › AI 输出语言」（空 = 界面语言）。
/// - 结果只交回调用方：编辑页 / 检查器写进字段编辑器的模型（[SrsFieldModel.reset]），编辑页点保存才落库、
///   检查器按自动保存走浏览页的写入（压进浏览页撤销栈）；复习页走它自己的可撤销写入。
/// - 依赖由调用方注入：偏好仓库（[PreferencesRepository]，调用方经 `preferencesRepositoryProvider` 取，
///   不经 AppModel 直取，F7）与模块可见性。本文件不 import AppModel / Riverpod 装配 / 整套字段编辑器，
///   不随调用方进大 import 环（`import_cycle_guard_test.dart` 钉住）。
library;

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsFieldDef, SrsNoteTypeView;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/ai_srs_field_actions.dart' show AiSrsFieldAction;
import 'package:fushi/src/ai/ai_srs_field_assistant.dart';
import 'package:fushi/src/models/module_id.dart' show ModuleVisibility;
import 'package:fushi/src/models/module_registry.dart' show isAiModuleEnabled;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_prompt_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_ai_sheet.dart';
import 'package:fushi/src/pages/implementations/srs/srs_field_model.dart';
import 'package:fushi/src/srs/srs_field_catalog.dart' as catalog;
import 'package:fushi/src/srs/srs_run_logged.dart';
import 'package:fushi/src/stats/study_goals.dart' show studyGoalLanguageName;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 字段能不能 AI 改写：装文字的字段（文字 / 富文本），不是图片 / 音频 / 开关 / 数据。
bool srsFieldAiEligible(SrsFieldDef field) =>
    switch (catalog.srsFieldKind(field)) {
      catalog.SrsFieldKind.text || catalog.SrsFieldKind.rich => true,
      _ => false,
    };

/// 指派给「复习卡片字段」的 AI 提供商；没有指派就提示并返回 null（调用方据此一个请求都不发）。
AiProviderConfig? srsFieldAiProvider(PreferencesRepository prefs) {
  final AiProviderConfig? provider = prefs.resolveAiFeatureProvider(
    AiFeature.srsNoteField,
  );
  if (provider == null) FushiToast.show(msg: t.ai_assist_no_provider);
  return provider;
}

/// 语言标签 → 交给 AI 的语言名（各语言自称，[studyGoalLanguageName]）：`ja` → 日本語。
String srsFieldAiOutputLanguageName(String tag) => studyGoalLanguageName(tag);

/// 界面语言的标签。中文两份译文的文字体系是确定的（简体 / 繁體），按文字子标签给，
/// 免得语言名退化成笼统的「中文」。
String srsFieldAiAppLanguageTag(AppLocale locale) => switch (locale) {
  AppLocale.zhCn => 'zh-Hans',
  AppLocale.zhHk => 'zh-Hant',
  _ => locale.languageTag,
};

/// 「AI 输出语言」可选的语言标签（= App 的界面语言）。
List<String> srsFieldAiOutputLanguageTags() => <String>[
  for (final AppLocale locale in AppLocale.values)
    srsFieldAiAppLanguageTag(locale),
];

/// 实际生效的输出语言名：设置为空 = 跟随界面语言。
String srsFieldAiOutputLanguage(PreferencesRepository prefs) {
  final String tag = prefs.aiOutputLanguage;
  return srsFieldAiOutputLanguageName(
    tag.isNotEmpty
        ? tag
        : srsFieldAiAppLanguageTag(LocaleSettings.currentLocale),
  );
}

/// [noteType] 的这条笔记交给字段 AI 的上下文（[valuesById] 现取）。
AiSrsFieldNoteContext srsFieldAiNoteContext(
  PreferencesRepository prefs, {
  required SrsNoteTypeView noteType,
  required SrsFieldDef field,
  required Map<String, String> valuesById,
}) => AiSrsFieldNoteContext(
  noteTypeName: noteType.name,
  fields: noteType.fields,
  valuesById: valuesById,
  targetFieldId: field.id,
  outputLanguage: srsFieldAiOutputLanguage(prefs),
);

/// 给 [field] 打开字段 AI 抽屉，返回字段的新值（null = 没采用）。
///
/// [valuesById] 每次生成时现取整条笔记各字段的值（编辑页 / 检查器里别的字段可能刚改过）。
Future<String?> showSrsFieldAiFor(
  BuildContext context, {
  required PreferencesRepository prefs,
  required AiProviderConfig provider,
  required SrsNoteTypeView noteType,
  required SrsFieldDef field,
  required String current,
  required Map<String, String> Function() valuesById,
}) {
  AiSrsFieldNoteContext note() => srsFieldAiNoteContext(
    prefs,
    noteType: noteType,
    field: field,
    valuesById: valuesById(),
  );
  return showSrsFieldAiSheet(
    context,
    fieldLabel: catalog.srsFieldDisplayName(field),
    fieldName: field.name,
    current: current,
    note: note,
    promptStore: prefs,
    actionStore: prefs,
    editPrompt: (BuildContext context, AiSrsFieldAction action) =>
        openSrsFieldAiPromptEditor(
          context,
          store: prefs,
          target: SrsFieldAiPromptRef.forAction(action),
          preview: SrsFieldAiPromptPreview(note: note(), task: action.task),
        ),
    send: (AiSrsFieldPrompt prompt) async {
      final AiChatClient client = AiChatClient(feature: AiFeature.srsNoteField);
      try {
        return await sendAiSrsFieldPrompt(
          client: client,
          provider: provider,
          prompt: prompt,
        );
      } finally {
        client.close();
      }
    },
  );
}

/// 对一个字段编辑器跑字段 AI：确认提供商 → 抽屉 → 采用的结果整体换进模型（[SrsFieldModel.reset]，编辑器按
/// 新内容重新判类型；AI 可能写出列表等结构化内容）。
///
/// [model] 在抽屉关掉后现取：等待期间字段模型可能被换掉（编辑页换了笔记类型），取不到就不写。
Future<void> runSrsFieldAiOnModel(
  BuildContext context, {
  required PreferencesRepository prefs,
  required SrsNoteTypeView noteType,
  required SrsFieldDef field,
  required SrsFieldModel? Function() model,
  required Map<String, String> Function() valuesById,
}) async {
  final SrsFieldModel? before = model();
  if (before == null) return;
  final AiProviderConfig? provider = srsFieldAiProvider(prefs);
  if (provider == null) return;
  final String? value = await showSrsFieldAiFor(
    context,
    prefs: prefs,
    provider: provider,
    noteType: noteType,
    field: field,
    current: before.value,
    valuesById: valuesById,
  );
  if (value == null || !context.mounted) return;
  model()?.reset(value);
}

/// 字段标题行的「AI」键（`srs-field-ai-<字段名>`）：AI 模块开着、且字段装的是文字时才有，否则空表。
///
/// [context] 传页面 State 自己的 context（抽屉关掉后据它判断页面还在不在），[logTag] 进错误日志。
/// [moduleVisibility] 由调用方在 build 里 watch（AI 模块开关一变就重建），[prefs] 经
/// `preferencesRepositoryProvider` 取。
List<Widget> srsFieldAiHeaderActions(
  BuildContext context, {
  required ModuleVisibility moduleVisibility,
  required PreferencesRepository prefs,
  required String logTag,
  required SrsNoteTypeView noteType,
  required SrsFieldDef field,
  required SrsFieldModel? Function() model,
  required Map<String, String> Function() valuesById,
}) {
  if (!isAiModuleEnabled(moduleVisibility) || !srsFieldAiEligible(field)) {
    return const <Widget>[];
  }
  return <Widget>[
    FushiIconButton(
      key: ValueKey<String>('srs-field-ai-${field.name}'),
      icon: FushiIcons.aiAssistant,
      size: 20,
      tooltip: t.srs_note_field_ai,
      onTap: () => srsRunLogged(
        logTag,
        () => runSrsFieldAiOnModel(
          context,
          prefs: prefs,
          noteType: noteType,
          field: field,
          model: model,
          valuesById: valuesById,
        ),
      ),
    ),
  ];
}
