import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart'
    show createInterconnectMangaOcrRunner, mangaAiOcrProviderReady;
import 'package:fushi/src/media/manga/manga_ocr_settings_section.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';

/// 「漫画 OCR」设置的独立页（settings kit 页壳：浮动页头 + 分组跳转条）：引擎偏好 /
/// 内置模型下载 / Lens 语言 / 外部 mokuro。
///
/// 正文与设置分类里的同名子页是**同一个** [MangaOcrSettingsSection]，只是外壳换成
/// 可 push 的整页。作品页「识别本章 / 识别全部」与 OCR 向导都是在阅读器外触发 OCR
/// 的入口（BUG-2461），它们此前解析不到引擎时只给一行红字，用户得自己去设置里翻
/// 「漫画 → 漫画 OCR」；现在一颗按钮直达，返回后调用方按需重探引擎。
class MangaOcrSettingsPage extends ConsumerWidget {
  const MangaOcrSettingsPage({super.key});

  /// push 本页并等待返回。返回后调用方通常要重探引擎可用性（模型可能刚下完）。
  static Future<void> push(BuildContext context) {
    return Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) => const MangaOcrSettingsPage(),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppModel appModel = ref.watch(appProvider);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return SettingsKitScaffold(
      title: t.manga_ocr_section,
      leadingIcon: FushiIcons.ocr,
      leadingTone: SettingsIconTone.purple,
      // 正文滚到叠放的页头底下：顶部内边距加上壳的页头让位。
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => SingleChildScrollView(
            key: const ValueKey<String>('manga_ocr_settings_page'),
            controller: controller,
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.gap + MediaQuery.paddingOf(context).top,
              tokens.spacing.page,
              tokens.spacing.page + MediaQuery.paddingOf(context).bottom,
            ),
            child: MangaOcrSettingsSection(
              service: ref.watch(mangaOcrServiceProvider),
              enginePreferenceGetter: () =>
                  appModel.prefsRepo.mangaOcrEnginePreference,
              enginePreferenceSetter:
                  appModel.prefsRepo.setMangaOcrEnginePreference,
              parallelTasksGetter: () =>
                  appModel.prefsRepo.mangaOcrParallelTasks,
              parallelTasksSetter: appModel.prefsRepo.setMangaOcrParallelTasks,
              ignoreFuriganaGetter: () =>
                  appModel.prefsRepo.mangaOcrIgnoreFurigana,
              ignoreFuriganaSetter:
                  appModel.prefsRepo.setMangaOcrIgnoreFurigana,
              localModelGetter: () => appModel.prefsRepo.mangaOcrLocalModel,
              localModelSetter: appModel.prefsRepo.setMangaOcrLocalModel,
              lensLanguageGetter: () => appModel.prefsRepo.mangaOcrLensLanguage,
              lensLanguageSetter: appModel.prefsRepo.setMangaOcrLensLanguage,
              pairedHostModelGetter: () =>
                  appModel.prefsRepo.mangaOcrPairedHostModel,
              pairedHostModelSetter:
                  appModel.prefsRepo.setMangaOcrPairedHostModel,
              // AI 档位面板按 aiModeGetter 是否为 null 自我门控：AI 模块关掉时不传。
              aiModeGetter: isAiModuleEnabled(appModel.moduleVisibility)
                  ? () => appModel.prefsRepo.mangaOcrAiMode
                  : null,
              aiModeSetter: appModel.prefsRepo.setMangaOcrAiMode,
              aiProviderReady: () => mangaAiOcrProviderReady(appModel),
              openAiSettings: pushAiSettingsPage,
              remoteRunner: createInterconnectMangaOcrRunner(
                appModel,
                appModel.database,
              ),
            ),
          ),
    );
  }
}
