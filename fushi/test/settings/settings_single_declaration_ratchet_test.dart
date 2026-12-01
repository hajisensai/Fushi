import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// 架构重构 O3「设置项只声明一次」的棘轮（审计发现
/// settings-body-escape-hatch-dual-declaration）。
///
/// 设置项的唯一声明形式是 schema item（`settings_schema_<域>.dart`）：设置页、
/// 设置搜索、`fushi_cli config`、伴屏都从同一棵树派生。还没迁完的三类旧形态只减
/// 不增——每迁完一页就把它从下面对应的清单里删掉（清单与现状必须**相等**：多了
/// 是新增旁路，少了是迁完没收紧棘轮）。
///
/// - `ops/ctl_settings_body_*.dart`：给自绘正文页另写一份控制通道条目
///   （`CtlBodyPage`）。迁移目标：正文里的行写成 schema 行；对话框 / 独立编辑页
///   / 数据视图里的操作登记成拥有者行 / 分类的流程入口
///   （`ops/settings_flow_ops.dart`）。
/// - `SettingsDestination.body` / `bodySearchEntries`：整页自绘正文与它的手工
///   搜索登记。
/// - settings/ 之外手搭 `AdaptiveSettingsSection` 的文件：这些页的行对 schema、
///   搜索、伴屏都不可见。新页面一律写成 schema 子页，不再新建这类文件。
///
/// 剩余迁移登记在 BUG-5664。
void main() {
  String rel(File f) => f.path.replaceAll('\\', '/');

  List<File> dartFiles(String dir) => Directory(dir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => f.path.endsWith('.dart'))
      .toList();

  test('ops/ctl_settings_body_*.dart 只减不增', () {
    final Set<String> actual = <String>{
      for (final File f in Directory(
        'lib/src/ops',
      ).listSync().whereType<File>())
        if (f.uri.pathSegments.last.startsWith('ctl_settings_body_'))
          f.uri.pathSegments.last,
    };
    expect(actual, _ctlBodyFiles, reason: _shrinkHint);
  });

  test('SettingsDestination.body 逃生口只减不增', () {
    final RegExp body = RegExp(r'\bbody: \((SettingsContext[^)]*|_)\)');
    final Map<String, int> actual = <String, int>{};
    for (final File f in dartFiles('lib/src')) {
      final int n = body.allMatches(maskComments(f.readAsStringSync())).length;
      if (n > 0) actual[rel(f).replaceFirst('lib/src/', '')] = n;
    }
    expect(actual, _bodyEscapeHatches, reason: _shrinkHint);
  });

  test('bodySearchEntries 手工搜索登记只减不增', () {
    final Map<String, int> actual = <String, int>{};
    for (final File f in dartFiles('lib/src')) {
      if (rel(f).endsWith('settings/settings_destination.dart')) continue;
      final int n = RegExp(
        r'\bbodySearchEntries:',
      ).allMatches(maskComments(f.readAsStringSync())).length;
      if (n > 0) actual[rel(f).replaceFirst('lib/src/', '')] = n;
    }
    expect(actual, _bodySearchEntries, reason: _shrinkHint);
  });

  test('settings/ 之外手搭 AdaptiveSettingsSection 的文件只减不增', () {
    final Set<String> actual = <String>{
      for (final File f in dartFiles('lib/src'))
        if (!rel(f).startsWith('lib/src/settings/') &&
            !rel(f).endsWith('utils/components/settings_shared.dart') &&
            containsIdentifierCall(
              maskComments(f.readAsStringSync()),
              'AdaptiveSettingsSection',
            ))
          rel(f).replaceFirst('lib/src/', ''),
    };
    expect(actual, _handBuiltSettingsSections, reason: _shrinkHint);
  });
}

const String _shrinkHint =
    '设置项只在 schema 里声明一次（架构重构 O3）：不要新增逃生口；迁完一页就从本'
    '守卫的清单里删掉它。';

const Set<String> _ctlBodyFiles = <String>{
  'ctl_settings_body_anki.dart',
  'ctl_settings_body_anki_sync.dart',
  'ctl_settings_body_downloads.dart',
  'ctl_settings_body_items.dart',
  'ctl_settings_body_music_effects.dart',
  'ctl_settings_body_video_providers.dart',
};

const Map<String, int> _bodyEscapeHatches = <String, int>{
  'pages/implementations/bt_site_settings_route.dart': 1,
  'pages/implementations/shortcut_settings_page.dart': 1,
  'pages/implementations/web_browser/web_browser_settings_page.dart': 1,
  'settings/settings_schema_ai.dart': 1,
  'settings/settings_schema_card_creation.dart': 2,
  'settings/settings_schema_downloads.dart': 3,
  'settings/settings_schema_manga.dart': 1,
  'settings/settings_schema_manga_ocr.dart': 1,
  'settings/settings_schema_models.dart': 2,
  'settings/settings_schema_music.dart': 2,
  'settings/settings_schema_profiles.dart': 1,
  'settings/settings_schema_services.dart': 10,
  'settings/settings_schema_storage.dart': 1,
  'settings/settings_schema_tracking.dart': 1,
};

const Map<String, int> _bodySearchEntries = <String, int>{
  'settings/settings_schema_ai.dart': 1,
  'settings/settings_schema_card_creation.dart': 2,
  'settings/settings_schema_downloads.dart': 3,
  'settings/settings_schema_music.dart': 1,
  'settings/settings_schema_services.dart': 2,
  'settings/settings_schema_storage.dart': 1,
  'settings/settings_schema_tracking.dart': 1,
};

const Set<String> _handBuiltSettingsSections = <String>{
  'anki/sync_client/anki_sync_client_section.dart',
  'lookup/gal_line_tts_settings_page.dart',
  'lookup/gal_line_tts_voice_overrides_page.dart',
  'media/audiobook/asr_transcribe_sheet.dart',
  'media/audiobook/audiobook_import_dialog.dart',
  'media/audiobook/book_import_dialog.dart',
  'media/audiobook/reader_quick_settings_sheet.dart',
  'media/audiobook/tts/cast/cast_substitutions_page.dart',
  'media/audiobook/tts/gpt_sovits_local_page.dart',
  'media/audiobook/tts/irodori_local_page.dart',
  'media/audiobook/tts/irodori_voice_pack_page.dart',
  'media/audiobook/tts/studio/tts_cast_lines_page.dart',
  'media/audiobook/tts/studio/tts_studio_page.dart',
  'media/audiobook/tts/studio/tts_studio_rate_limit_panel.dart',
  'media/audiobook/tts/studio/tts_unvoiced_page.dart',
  'media/audiobook/tts/tts_text_rules_page.dart',
  'media/audiobook/tts/tts_voice_list_layout.dart',
  'media/audiobook/tts/tts_voice_settings_page.dart',
  'media/audiobook/tts/voicevox_local_page.dart',
  'media/import/apple/apple_import_layout.dart',
  'media/import/apple/apple_import_sources.dart',
  'media/import/import_dialog_blocks.dart',
  'media/manga/audio/manga_audio_package_page.dart',
  'media/manga/audio/manga_audio_script_page.dart',
  'media/manga/audio/manga_audio_studio_page.dart',
  'media/manga/audio/manga_audio_workbench_page.dart',
  'media/manga/discovery/apple/apple_manga_discovery.part.dart',
  'media/manga/reader/manga_reader_settings_panel_kit.dart',
  'media/tracking/media_tracking_settings_body.dart',
  'media/tracking/plugin/tracking_plugins_section.dart',
  'media/tracking/tracking_sites_section.dart',
  'media/video/metadata/video_metadata_lock_dialog.dart',
  'media/video/video_web_playback_mode_panel.dart',
  'pages/implementations/ai_provider_settings_section.dart',
  'pages/implementations/ai_web_knowledge_sites_section.dart',
  'pages/implementations/anki_settings_page.dart',
  'pages/implementations/browse_page.dart',
  'pages/implementations/custom_fonts_page.dart',
  'pages/implementations/custom_theme_page.dart',
  'pages/implementations/dictionary_dialog_page.dart',
  'pages/implementations/dictionary_manager_panels.dart',
  'pages/implementations/discovery/apple/apple_media_discovery.part.dart',
  'pages/implementations/discovery/apple/apple_video_discovery.part.dart',
  'pages/implementations/download_location_section.dart',
  'pages/implementations/free_software_statement_page.dart',
  'pages/implementations/galgame_mining_overrides_section.dart',
  'pages/implementations/highlight_style_page.dart',
  'pages/implementations/library_filter_panel.dart',
  'pages/implementations/manual_download_task_dialog.dart',
  'pages/implementations/media_sources_view.dart',
  'pages/implementations/music/music_audio_effects_page.dart',
  'pages/implementations/music/music_lyrics_providers.dart',
  'pages/implementations/profile_management_page.dart',
  'pages/implementations/reader_history/dialogs.part.dart',
  'pages/implementations/shortcut_settings/shortcut_browser.part.dart',
  'pages/implementations/srs/srs_anki_migration_page.dart',
  'pages/implementations/srs/srs_anki_migration_setup_page.dart',
  'pages/implementations/srs/srs_card_appearance_page.dart',
  'pages/implementations/srs/srs_history_page.dart',
  'pages/implementations/srs/srs_review_gestures_page.dart',
  'pages/implementations/srs/srs_sync_devices_section.dart',
  'pages/implementations/status_monitor_page.dart',
  'pages/implementations/storage_usage_view.dart',
  'pages/implementations/torrent_settings_section.dart',
  'pages/implementations/video_external_provider_settings_section.dart',
  'pages/implementations/video_shader_dialog.dart',
  'srs/srs_custom_study_dialog.dart',
  'srs/srs_export_options_dialog.dart',
  'srs/srs_import_options_dialog.dart',
  'srs/srs_text_import_dialog.dart',
  'sync/interconnect_dictionary_lookup_section.dart',
  'utils/components/fushi_option_selection_page.dart',
};
