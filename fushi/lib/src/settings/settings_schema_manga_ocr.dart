import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart'
    show createInterconnectMangaOcrRunner, mangaAiOcrProviderReady;
import 'package:fushi/src/media/manga/manga_ocr_settings_section.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cover_cache.dart';
import 'package:fushi/src/media/manga/online/mokuro_moe_client.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_page_reset.dart'
    show settingsSectionModifiedSummary;
import 'package:fushi/i18n/strings.g.dart';

/// 「漫画 OCR」设置组（隶属**漫画**设置分类，入口始终可见）。
///
/// 全平台显示（P4）：模型下载/状态行移动端也需要（单框补扫用识别三件套）；
/// 整卷 OCR 向导仍桌面/远程，外部 mokuro CLI 块在 section 正文内自行按桌面
/// gating。模型管理子页复用 [MangaOcrSettingsSection]，
/// 服务从 [mangaOcrServiceProvider] 取（本文件是 UI 侧少数几个直接经 provider
/// 触达 `MangaOcrServiceImpl` 的接线点之一——见 provider 注释）。
SettingsSection buildMangaOcrSection() {
  return SettingsSection(
    id: 'manga.section.ocr',
    presentation: SettingsSectionPresentation.alwaysExpanded,
    title: t.settings_manga_ocr_section_title,
    items: <SettingsItem>[
      SettingsNavigationItem(
        id: 'manga.ocr',
        title: t.manga_ocr_section,
        subtitle: t.manga_ocr_section_summary,
        icon: FushiIcons.ocr,
        // 主家在「设置 › 模型 › OCR」；漫画分类留同一页的快捷入口。
        child: () => buildOcrSettingsPage(SettingsDestinationId.manga),
      ),
    ],
  );
}

/// OCR 设置子页（引擎 / 本机模型 / Lens 语言 / LLM 纠错 / 并发），漫画与视频图形
/// 字幕共用。[owner] 是挂它的父分类（子页共用父分类 id，见
/// [SettingsNavigationItem.child]）。
SettingsDestination buildOcrSettingsPage(SettingsDestinationId owner) {
  return SettingsDestination(
    id: owner,
    title: 'OCR',
    icon: FushiIcons.ocr,
    sections: const <SettingsSection>[],
    body: (SettingsContext c) => MangaOcrSettingsSection(
      service: c.ref.watch(mangaOcrServiceProvider),
      enginePreferenceGetter: () =>
          c.appModel.prefsRepo.mangaOcrEnginePreference,
      enginePreferenceSetter: c.appModel.prefsRepo.setMangaOcrEnginePreference,
      parallelTasksGetter: () => c.appModel.prefsRepo.mangaOcrParallelTasks,
      parallelTasksSetter: c.appModel.prefsRepo.setMangaOcrParallelTasks,
      ignoreFuriganaGetter: () => c.appModel.prefsRepo.mangaOcrIgnoreFurigana,
      ignoreFuriganaSetter: c.appModel.prefsRepo.setMangaOcrIgnoreFurigana,
      localModelGetter: () => c.appModel.prefsRepo.mangaOcrLocalModel,
      localModelSetter: c.appModel.prefsRepo.setMangaOcrLocalModel,
      lensLanguageGetter: () => c.appModel.prefsRepo.mangaOcrLensLanguage,
      lensLanguageSetter: c.appModel.prefsRepo.setMangaOcrLensLanguage,
      pairedHostModelGetter: () => c.appModel.prefsRepo.mangaOcrPairedHostModel,
      pairedHostModelSetter: c.appModel.prefsRepo.setMangaOcrPairedHostModel,
      // AI 档位面板按 aiModeGetter 是否为 null 自我门控：AI 模块关掉时不传。
      aiModeGetter: isAiModuleEnabled(c.appModel.moduleVisibility)
          ? () => c.appModel.prefsRepo.mangaOcrAiMode
          : null,
      aiModeSetter: c.appModel.prefsRepo.setMangaOcrAiMode,
      aiProviderReady: () => mangaAiOcrProviderReady(c.appModel),
      openAiSettings: pushAiSettingsPage,
      remoteRunner: createInterconnectMangaOcrRunner(
        c.appModel,
        c.appModel.database,
      ),
    ),
  );
}

/// Online catalog connectivity is separate from local OCR configuration.
SettingsSection buildMangaCatalogSection() {
  return SettingsSection(
    id: 'manga.section.catalog',
    presentation: SettingsSectionPresentation.collapsed,
    title: t.manga_online_catalog_title,
    // 收起时报「N 项已修改」，与同页其它折叠分组同口径（#2042 形态）。
    summaryBuilder: (SettingsContext c) =>
        settingsSectionModifiedSummary(buildMangaCatalogSection(), c),
    items: <SettingsItem>[
      // 漫画「在线目录」站点根 URL（O1 mokuro.moe 目录源）。空串/尾斜杠由
      // MokuroMoeClient 的 normalizeMokuroMoeBaseUrl 归一回默认站点，故这里
      // 只 trim 存原值、不做格式校验。
      SettingsTextItem(
        id: 'manga.online_catalog_base_url',
        title: t.manga_online_base_url_label,
        subtitle: t.settings_manga_online_base_url_subtitle,
        icon: FushiIcons.cloud,
        keyboardType: TextInputType.url,
        placeholder: kMokuroMoeDefaultBaseUrl,
        value: (SettingsContext settingsContext) =>
            settingsContext.appModel.prefsRepo.mangaOnlineCatalogBaseUrl,
        onChanged: (SettingsContext settingsContext, String value) =>
            settingsContext.appModel.prefsRepo.setMangaOnlineCatalogBaseUrl(
              value.trim(),
            ),
      ),
      // 在线源封面磁盘缓存的保留天数（BUG-2450 用户诉求「缓存失效时间拉长」）。
      // 生效点是 MihonCoverCache.maxAge：过期条目下次读取时删掉重取。
      SettingsSliderItem(
        id: 'manga.cover_cache_max_age',
        title: t.manga_cover_cache_max_age,
        subtitle: t.manga_cover_cache_max_age_subtitle,
        icon: FushiIcons.image,
        min: kMangaCoverCacheMinDays.toDouble(),
        max: kMangaCoverCacheMaxDays.toDouble(),
        divisions: (kMangaCoverCacheMaxDays - kMangaCoverCacheMinDays) ~/ 30,
        step: 30,
        titleReadout: true,
        commitOnRelease: true,
        label: (double v) => t.stat_format_days(n: v.round()),
        value: (SettingsContext c) =>
            c.appModel.prefsRepo.mangaCoverCacheMaxAgeDays.toDouble(),
        onChanged: (SettingsContext c, double value) => c
            .appModel
            .onlineSourcesHost
            .setMangaCoverCacheMaxAgeDays(value.round()),
        defaultValue: kMangaCoverCacheDefaultMaxAgeDays.toDouble(),
      ),
    ],
  );
}
