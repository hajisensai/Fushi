import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_section.dart';
import 'package:fushi/src/media/manga/manga_ocr_settings_wiring.dart';
import 'package:fushi/src/media/manga/manga_online_defaults.dart';
import 'package:fushi/src/restricted/mihon_feature.dart';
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
/// gating。模型管理子页复用 [MangaOcrSettingsSection]，偏好与服务的接线统一走
/// [wiredMangaOcrSettingsSection]（服务从 `mangaOcrServiceProvider` 取）。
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
      // 导入后自动识别文字（拍板 xermqKZnVP，默认关）：生效点是入库事件钩子
      // `runAutoMangaOcrForImportedBook`，所有漫画导入入口共用。
      SettingsSwitchItem(
        id: 'manga.import_auto_ocr',
        title: t.manga_import_auto_ocr,
        subtitle: t.manga_import_auto_ocr_subtitle,
        icon: FushiIcons.ocr,
        value: (SettingsContext c) => c.prefs.mangaImportAutoOcr,
        onChanged: (SettingsContext c, bool value) =>
            c.prefs.setMangaImportAutoOcr(value),
        defaultValue: false,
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
    body: (SettingsContext c) => wiredMangaOcrSettingsSection(c.ref),
  );
}

String get _defaultCatalogBaseUrl =>
    mihonFeature.orNull?.defaultMangaCatalogBaseUrl ?? '';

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
        placeholder: _defaultCatalogBaseUrl,
        value: (SettingsContext settingsContext) => switch (settingsContext
            .appModel
            .prefsRepo
            .mangaOnlineCatalogBaseUrl) {
          '' => _defaultCatalogBaseUrl,
          final String url => url,
        },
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
