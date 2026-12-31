import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_section.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines_assembly.dart'
    show createInterconnectMangaOcrRunner, mangaAiOcrProviderReady;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';

/// 「OCR 设置」正文（[MangaOcrSettingsSection]）接到真实偏好与服务的**唯一**装配点。
///
/// 设置分类子页（`settings_schema_manga_ocr.dart`）、可 push 的独立页
/// （`manga_ocr_settings_page.dart`）与漫画阅读器设置面板三处原先各抄一份十几个
/// getter / setter 的接线，新加一项偏好就要记得改三处、漏一处就是那一处读不到。
/// 现在三处都只调这里。
///
/// [presentation] 是版式；[onEngineChanged] 在默认引擎写入偏好之后调（阅读器据此
/// 按新引擎重新判断要不要起整卷识别）。
MangaOcrSettingsSection wiredMangaOcrSettingsSection(
  WidgetRef ref, {
  MangaOcrSettingsPresentation presentation =
      MangaOcrSettingsPresentation.settingsPage,
  void Function()? onEngineChanged,
}) {
  final AppModel appModel = ref.read(appProvider);
  // 订阅 AI 模块开关：只在它翻转时重建（不跟整个 AppModel 的每次通知）。
  ref.watch(
    appProvider.select((AppModel m) => isAiModuleEnabled(m.moduleVisibility)),
  );
  final PreferencesRepository prefs = ref.watch(preferencesRepositoryProvider);
  return MangaOcrSettingsSection(
    presentation: presentation,
    service: ref.watch(mangaOcrServiceProvider),
    enginePreferenceGetter: () => prefs.mangaOcrEnginePreference,
    enginePreferenceSetter: (String value) async {
      await prefs.setMangaOcrEnginePreference(value);
      onEngineChanged?.call();
    },
    parallelTasksGetter: () => prefs.mangaOcrParallelTasks,
    parallelTasksSetter: prefs.setMangaOcrParallelTasks,
    ignoreFuriganaGetter: () => prefs.mangaOcrIgnoreFurigana,
    ignoreFuriganaSetter: prefs.setMangaOcrIgnoreFurigana,
    localModelGetter: () => prefs.mangaOcrLocalModel,
    localModelSetter: prefs.setMangaOcrLocalModel,
    lensLanguageGetter: () => prefs.explicitMangaOcrLensLanguage,
    effectiveLensLanguageGetter: () => prefs.mangaOcrLensLanguage,
    lensLanguageSetter: prefs.setMangaOcrLensLanguage,
    pairedHostModelGetter: () => prefs.mangaOcrPairedHostModel,
    pairedHostModelSetter: prefs.setMangaOcrPairedHostModel,
    // AI 档位面板按 aiModeGetter 是否为 null 自我门控：AI 模块关掉时不传。
    aiModeGetter: isAiModuleEnabled(appModel.moduleVisibility)
        ? () => prefs.mangaOcrAiMode
        : null,
    aiModeSetter: prefs.setMangaOcrAiMode,
    aiProviderReady: () => mangaAiOcrProviderReady(appModel),
    openAiSettings: pushAiSettingsPage,
    remoteRunner: createInterconnectMangaOcrRunner(appModel, appModel.database),
  );
}
