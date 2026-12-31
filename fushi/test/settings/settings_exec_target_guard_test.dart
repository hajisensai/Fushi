import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show kKnownPreferenceKeys;
import 'package:fushi/src/ops/ctl_settings_credential_endpoints.dart'
    show CtlSettingRow, ctlSettingRows;
import 'package:fushi/src/ops/settings_index.dart' show isModelWritableSetting;
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi_core/fushi_core.dart' show PrefTrait;
import 'package:fushi_engine/tts/tts_builtin_providers.dart';
import 'package:fushi_engine/tts/tts_provider.dart';

/// BUG-6457：值会变成 app 之后执行的东西（程序位置、启动参数、脚本、原始播放器配置）的设置，
/// AI 助手写不进。
///
/// 默认拒绝：AI 能写、又没有固定取值集的设置（自由文本、可增改的列表）必须在下面的名单里，
/// 表示有人看过「这个值不会被执行」。新增这类设置时先想一遍它的值会流到哪：会被当成程序 /
/// 参数 / 脚本 / 播放器原始配置用的，在声明上写 `execTarget: true`；不会的才加进名单。

/// 已核对：AI 能写、值只当数据用的自由文本设置。
const Set<String> _dataOnlyText = <String>{
  'appearance.font_catalog.cli.target.appUi',
  'appearance.font_catalog.cli.target.body',
  'appearance.font_catalog.cli.target.dictionary',
  'appearance.font_catalog.cli.target.floatingLyric',
  'appearance.font_catalog.cli.target.gameLookup',
  'appearance.font_catalog.cli.target.srsCard',
  'appearance.font_catalog.cli.target.videoSubtitle',
  'card_creation.anki.cli.global_tags',
  'card_creation.anki.cli.lapis_custom_blocks',
  'card_creation.anki.cli.lapis_custom_css',
  'card_creation.anki.cli.speech_subtitle_tag',
  'card_creation.anki.cli.tags',
  'downloads.cli.category',
  'downloads.cli.engine_host',
  'downloads.cli.execution_host',
  'downloads.cli.ip_blocklist_url',
  'downloads.cli.qb_username',
  'downloads.cli.save_root',
  'downloads.cli.tracker_url',
  'downloads.routing.cli.target_source',
  'game.gal_hook_text_background_color',
  'game.gal_hook_text_color',
  'game.gal_hook_text_outline_color',
  'listening.floating_lyric_color_background',
  'listening.floating_lyric_color_current',
  'listening.floating_lyric_color_outline',
  'listening.floating_lyric_color_text',
  'listening.lyrics.control_layout_editor',
  'lookup.texthooker_urls',
  'manga.controls_editor',
  'manga.online_catalog_base_url',
  'reading_controls.controls_editor',
  'reading_controls.status_bar_editor',
  'services.danmaku.server_url',
  'services.metadata.anidb_client',
  'services.metadata.anidb_client_version',
  'services.metadata.anidb_username',
  'services.opensubtitles.cli.user_agent',
  'services.opensubtitles.cli.username',
  'sync.auto_backup.folder',
  'sync.auto_backup.time',
  'system.web_adblock_allowlist',
  'video.controls.immersive_layout_editor',
  'video.controls.layout_editor',
  'video.library.metadata_locale',
  'video.player.controls_editor',
  'video.player.danmaku_block_rules',
  'video.player.immersive_controls_editor',
  'video.player.mpv_shader_dir',
  'video.player.subtitle_bg_color',
  'video.player.subtitle_outline_color',
  'video.player.subtitle_shadow_color',
  'video.player.subtitle_sync',
  'video.player.subtitle_text_color',
  'video.remote.control_layout_editor',
  'video.subtitle.preferred_languages',
  'video.subtitle.secondary_preferred_languages',
};

/// 已核对：AI 能增改、记录里没有会被执行的值的列表设置。
const Set<String> _dataOnlyLists = <String>{
  'ai.web_knowledge.custom',
  'appearance.custom_themes.cli.themes',
  'appearance.font_catalog.cli.fonts',
  'card_creation.anki.cli.field_mappings',
  'card_creation.popup_buttons.list',
  'downloads.routing.cli.path_mappings',
  'interconnect.source_share_items.list',
  'lookup.audio_sources.items',
  'lookup.custom_css.cli.visual_rules',
  'media_tracking.cli.mappings',
  'services.alist_sites.cli.sites',
  'services.audiobookshelf_servers.cli.servers',
  'services.bt_sites.cli.sites',
  'services.media_server.jellyfin',
  'services.media_server.plex',
  'services.opds_servers.cli.servers',
  'services.torznab.cli.indexers',
  'study_goals.list',
  'video.player.shaders',
};

/// 已核对：值只当数据用的朗读引擎自由文本参数。
const Set<String> _dataOnlyTtsParams = <String>{
  'azure.region',
  'custom_http.query_template',
  'custom_http.body_template',
  'custom_http.headers',
  'custom_http.lang',
  'custom_http.speed',
  'custom_http.response_path',
  'fish_audio.fish_volume',
  'irodori_server.caption',
  'irodori_server.style_caption',
  'voicevox.speed_scale',
  'voicevox.pitch_scale',
  'voicevox.intonation_scale',
  'voicevox.volume_scale',
  'aivis_speech.speed_scale',
  'aivis_speech.pitch_scale',
  'aivis_speech.intonation_scale',
  'aivis_speech.volume_scale',
  'sharevox.speed_scale',
  'sharevox.pitch_scale',
  'sharevox.intonation_scale',
  'sharevox.volume_scale',
  'fish_audio.fish_voice_ids',
  'fish_audio.fish_speed',
  'gpt_sovits.ref_audio_path',
  'gpt_sovits.prompt_text',
  'openai_compatible.model',
  'voicepeak.emotion',
  'voicepeak.speed',
  'voicepeak.pitch',
};

/// 已核对：随 Profile 走、名字像程序 / 路径的偏好键。
const Set<String> _dataOnlyProfilePrefs = <String>{
  'lookup_chinese_script_variants',
  'video_asbplayer_config',
  'video_danmaku_config',
  // 值会被 mpv 执行，但它是用户要随 Profile 切换的设置：外来内容只能经 `settings.profile.import`
  // 进来，那一步已按 execTarget 先确认。
  'video_mpv_config',
};

const Set<String> _execTargetRows = <String>{
  'video.player.mpv_raw',
  'video.player.mpv_lua_scripts_list',
  'card_creation.anki.cli.desktop_executable',
};

bool _execTarget(SettingsItem item) => switch (item) {
  SettingsTextItem() => item.execTarget,
  SettingsCustomItem() => item.execTarget,
  _ => false,
};

String _hint(String what) =>
    '$what：值会被 app 执行（程序 / 参数 / 脚本 / 播放器原始配置）就声明 execTarget: true；'
    '核对过不会的加进本文件的名单';

void main() {
  final Map<String, SettingsItem> rows = <String, SettingsItem>{
    for (final CtlSettingRow row in ctlSettingRows()) row.item.id: row.item,
  };

  test('已知会被执行的设置：都标了 execTarget，AI 写不进', () {
    for (final String id in _execTargetRows) {
      final SettingsItem item = rows[id]!;
      expect(_execTarget(item), isTrue, reason: id);
      expect(isModelWritableSetting(id, item), isFalse, reason: id);
    }
  });

  test('AI 能写的自由文本 / 可增改列表：每一项都核对过不会被执行', () {
    final Set<String> text = <String>{};
    final Set<String> lists = <String>{};
    for (final MapEntry<String, SettingsItem> row in rows.entries) {
      final SettingsItem item = row.value;
      if (!isModelWritableSetting(row.key, item)) continue;
      final SettingsCliValue? value = item.cliValue;
      if (item is SettingsTextItem ||
          (value != null && value.options == null)) {
        text.add(row.key);
      }
      if (item is SettingsCustomItem &&
          (item.cliList?.add != null || item.cliList?.update != null)) {
        lists.add(row.key);
      }
    }
    expect(text.difference(_dataOnlyText), isEmpty, reason: _hint('新的文本设置'));
    expect(lists.difference(_dataOnlyLists), isEmpty, reason: _hint('新的列表设置'));
    expect(_dataOnlyText.difference(text), isEmpty, reason: '名单里的项已经不在了');
    expect(_dataOnlyLists.difference(lists), isEmpty, reason: '名单里的项已经不在了');
  });

  test('朗读引擎的自由文本参数：会启动程序的标了 execTarget，其余核对过', () {
    final Set<String> free = <String>{};
    final Set<String> exec = <String>{};
    for (final TtsProviderDescriptor engine in kBuiltinTtsProviders) {
      for (final TtsParamSpec spec in engine.params) {
        final String key = '${engine.id}.${spec.key}';
        if (spec.execTarget) {
          exec.add(key);
        } else if (spec.kind == TtsParamKind.text ||
            spec.kind == TtsParamKind.multiline) {
          free.add(key);
        }
      }
    }
    expect(exec, <String>{'voicepeak.executable'});
    expect(
      free.difference(_dataOnlyTtsParams),
      isEmpty,
      reason: _hint('新的朗读引擎参数'),
    );
    expect(_dataOnlyTtsParams.difference(free), isEmpty, reason: '名单里的项已经不在了');
  });

  test('本机程序位置不随 Profile 走：外来的 Profile 文件换不掉要启动的程序', () {
    for (final String key in <String>[
      'manga_external_mokuro_path',
      'tts_gpt_sovits_local',
      'tts_voice_presets',
      'ai_mcp_client_servers',
    ]) {
      expect(
        kFushiPrefRegistry.has(key, PrefTrait.outsideProfile),
        isTrue,
        reason: key,
      );
    }
  });

  test('名字像程序 / 路径的偏好键：不随 Profile 走，或核对过不会被执行', () {
    final RegExp shape = RegExp(
      r'(^|_)(exe|executable|binary|program|command|cmd|args|script|path|config)s?(_|$)',
    );
    final Set<String> inProfile = <String>{
      for (final String key in kKnownPreferenceKeys)
        if (shape.hasMatch(key) &&
            !kFushiPrefRegistry.has(key, PrefTrait.outsideProfile))
          key,
    };
    expect(
      inProfile.difference(_dataOnlyProfilePrefs),
      isEmpty,
      reason:
          '值是本机程序位置的键声明成 PrefPolicy.unscoped（见 app_pref_keys.dart 的 '
          '_pathPrefKeyDefs）；核对过不会被执行的加进本文件的名单',
    );
    expect(
      _dataOnlyProfilePrefs.difference(inProfile),
      isEmpty,
      reason: '名单里的项已经不在了',
    );
  });
}
