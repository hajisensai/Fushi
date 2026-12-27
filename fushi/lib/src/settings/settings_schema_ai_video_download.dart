import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_ai.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show subtitleLanguageNativeName;
import 'package:material_ui/material_ui.dart';

/// 「设置 › AI › AI 下视频」段：画质 / 片源 / 码率 / 字幕语言默认值与跳过特典。
SettingsSection buildAiVideoDownloadSection() => SettingsSection(
  id: 'ai.video_download',
  title: t.ai_video_download_section,
  // 「AI 下视频」= 在线发现 + 下载中心两条能力都在才有意义：iOS 合规砍掉任一
  // 条（判据只在 store_compliance.dart 写一次）或用户关了下载模块，这一段
  // 整个不渲染、不进搜索索引。
  requiresModules: const <ModuleId>[ModuleId.browse],
  visible: (SettingsContext c) =>
      StoreRestrictedCapability.downloads.isAvailable &&
      StoreRestrictedCapability.externalDiscovery.isAvailable,
  presentation: SettingsSectionPresentation.collapsed,
  summaryBuilder: (SettingsContext c) =>
      aiSectionModifiedSummary('ai.video_download', c),
  items: <SettingsItem>[
    // 经 Fushi 互联交给已配对电脑办（PR #1749 的 `/api/assistant` 会话）：判据是
    // 「下载执行设备」偏好。控件只在下载页渲染一份（反馈 sOLqsIv6R9 拍板），这里
    // 只留一行链接：跳到下载页并定位、高亮那一行（未配对时那一行给说明 + 去配对）。
    SettingsNavigationItem(
      id: 'ai.interconnect_host',
      title: t.ai_interconnect_host_title,
      subtitle: t.ai_interconnect_host_link_hint,
      icon: FushiIcons.devices,
      requiresModules: const <ModuleId>[ModuleId.browse],
      onTap: openDownloadExecutionHostSetting,
    ),
    SettingsSegmentedItem<String>(
      id: 'ai.video_download_quality',
      dropdown: true,
      title: t.ai_video_download_quality,
      subtitle: t.ai_video_download_quality_hint,
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: '',
          label: t.ai_video_download_quality_unset,
        ),
        SettingsSegmentOption<String>(
          value: kVideoAcquisitionPrefAsk,
          label: t.ai_video_download_quality_ask,
        ),
        // 档位字面量（`2160p` …）是分辨率事实，不翻译；`best` / `any` 才有文案。
        for (final VideoAcquisitionQuality quality
            in VideoAcquisitionQuality.values)
          SettingsSegmentOption<String>(
            value: quality.storageKey,
            label: switch (quality) {
              VideoAcquisitionQuality.best => t.ai_video_download_quality_best,
              VideoAcquisitionQuality.any => t.ai_video_download_quality_any,
              _ => quality.storageKey,
            },
          ),
      ],
      selected: (SettingsContext c) => c.prefs.aiVideoDownloadQuality,
      onChanged: (SettingsContext c, String value) =>
          c.prefs.setAiVideoDownloadQuality(value),
      defaultValue: '',
    ),
    SettingsSegmentedItem<VideoAcquisitionSourcePref>(
      id: 'ai.video_download_source',
      dropdown: true,
      title: t.ai_video_download_source,
      subtitle: t.ai_video_download_source_hint,
      options: <SettingsSegmentOption<VideoAcquisitionSourcePref>>[
        for (final VideoAcquisitionSourcePref source
            in VideoAcquisitionSourcePref.values)
          SettingsSegmentOption<VideoAcquisitionSourcePref>(
            value: source,
            label: switch (source) {
              VideoAcquisitionSourcePref.any => t.ai_video_download_source_any,
              VideoAcquisitionSourcePref.best =>
                t.ai_video_download_source_best,
              VideoAcquisitionSourcePref.bluray =>
                t.ai_video_download_source_bluray,
              VideoAcquisitionSourcePref.web => t.ai_video_download_source_web,
            },
          ),
      ],
      selected: (SettingsContext c) =>
          VideoAcquisitionSourcePref.parse(c.prefs.aiVideoDownloadSource),
      onChanged: (SettingsContext c, VideoAcquisitionSourcePref value) =>
          c.prefs.setAiVideoDownloadSource(value.storageKey),
      defaultValue: VideoAcquisitionSourcePref.any,
    ),
    SettingsSegmentedItem<VideoAcquisitionBitratePref>(
      id: 'ai.video_download_bitrate',
      dropdown: true,
      title: t.ai_video_download_bitrate,
      subtitle: t.ai_video_download_bitrate_hint,
      options: <SettingsSegmentOption<VideoAcquisitionBitratePref>>[
        for (final VideoAcquisitionBitratePref bitrate
            in VideoAcquisitionBitratePref.values)
          SettingsSegmentOption<VideoAcquisitionBitratePref>(
            value: bitrate,
            label: switch (bitrate) {
              VideoAcquisitionBitratePref.any =>
                t.ai_video_download_bitrate_any,
              VideoAcquisitionBitratePref.high =>
                t.ai_video_download_bitrate_high,
              VideoAcquisitionBitratePref.low =>
                t.ai_video_download_bitrate_low,
            },
          ),
      ],
      selected: (SettingsContext c) =>
          VideoAcquisitionBitratePref.parse(c.prefs.aiVideoDownloadBitrate),
      onChanged: (SettingsContext c, VideoAcquisitionBitratePref value) =>
          c.prefs.setAiVideoDownloadBitrate(value.storageKey),
      defaultValue: VideoAcquisitionBitratePref.any,
    ),
    // 跳过特典：对所有下载进视频来源的任务生效（管线现读偏好），放在这一段是
    // 因为「带不带 PV」是用户在配 AI 下视频时提的；键是全局下载偏好。
    SettingsSwitchItem(
      id: 'ai.video_download_skip_extras',
      title: t.ai_video_download_skip_extras,
      subtitle: t.ai_video_download_skip_extras_hint,
      icon: Icons.movie_filter_outlined,
      value: (SettingsContext c) => c.prefs.videoDownloadSkipExtras,
      onChanged: (SettingsContext c, bool value) =>
          c.prefs.setVideoDownloadSkipExtras(value),
      defaultValue: false,
    ),
    SettingsSegmentedItem<String>(
      id: 'ai.video_download_subtitle_language',
      dropdown: true,
      title: t.ai_video_download_subtitle_language,
      subtitle: t.ai_video_download_subtitle_language_hint,
      options: <SettingsSegmentOption<String>>[
        SettingsSegmentOption<String>(
          value: '',
          label: t.ai_video_download_subtitle_language_unset,
        ),
        SettingsSegmentOption<String>(
          value: kVideoAcquisitionPrefAsk,
          label: t.ai_video_download_subtitle_language_ask,
        ),
        SettingsSegmentOption<String>(
          value: kVideoAcquisitionSubtitleOriginal,
          label: t.ai_video_download_subtitle_language_original,
        ),
        // 语言名用母语写法（与字幕面板同一函数），不随界面语言变。
        for (final String code in kVideoAcquisitionSubtitleLanguageCodes)
          SettingsSegmentOption<String>(
            value: code,
            label: subtitleLanguageNativeName(code),
          ),
        SettingsSegmentOption<String>(
          value: kVideoAcquisitionSubtitleNone,
          label: t.ai_video_download_subtitle_language_none,
        ),
      ],
      selected: (SettingsContext c) => c.prefs.aiVideoDownloadSubtitleLanguage,
      onChanged: (SettingsContext c, String value) =>
          c.prefs.setAiVideoDownloadSubtitleLanguage(value),
      defaultValue: '',
    ),
  ],
);
