import 'dart:convert';

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/sync/backup_service.dart';

void main() {
  group('ProfileKeys.isExcludedPref', () {
    test('excludes known hardcoded keys', () {
      expect(ProfileKeys.isExcludedPref('active_profile_id'), isTrue);
      expect(ProfileKeys.isExcludedPref('first_time_setup'), isTrue);
      expect(ProfileKeys.isExcludedPref('current_home_tab_index'), isTrue);
      expect(ProfileKeys.isExcludedPref('app_locale'), isTrue);
      expect(ProfileKeys.isExcludedPref('airing_calendar_cache'), isTrue);
      expect(ProfileKeys.isExcludedPref('last_selected_deck'), isTrue);
      expect(
        ProfileKeys.isExcludedPref('last_selected_dictionary_format'),
        isTrue,
      );
      expect(ProfileKeys.isExcludedPref('last_selected_model'), isTrue);
      expect(ProfileKeys.isExcludedPref('update_never_remind'), isTrue);
      expect(ProfileKeys.isExcludedPref('update_auto_install'), isTrue);
      expect(ProfileKeys.isExcludedPref('update_beta_channel'), isTrue);
      expect(
        ProfileKeys.isExcludedPref('startup_default_dictionary_tab'),
        isTrue,
      );
      // 启动页与 module_nav_order 同族：设备本地，不随 Profile 走。
      expect(ProfileKeys.isExcludedPref('startup_module'), isTrue);
      expect(ProfileKeys.isExcludedPref('app_ui_scale'), isTrue);
      expect(ProfileKeys.isExcludedPref('app_ui_scale_mode'), isTrue);
      // TODO-1961: download folder + legacy-folder history are device-local.
      expect(ProfileKeys.isExcludedPref('download_save_root'), isTrue);
      expect(ProfileKeys.isExcludedPref('download_save_root_history'), isTrue);
      expect(
        ProfileKeys.isExcludedPref(
          ProfileKeys.obsoleteGalgameUpscalingModePrefKey,
        ),
        isTrue,
        reason: 'v63 删除的旧全局超分键不得再进入 Profile 快照',
      );
    });

    test('excludes keys with current_source/ prefix', () {
      expect(ProfileKeys.isExcludedPref('current_source/reader'), isTrue);
      expect(ProfileKeys.isExcludedPref('current_source/dictionary'), isTrue);
    });

    test('excludes keys ending with /last_picked_file', () {
      expect(ProfileKeys.isExcludedPref('epub/last_picked_file'), isTrue);
      expect(ProfileKeys.isExcludedPref('srt/last_picked_file'), isTrue);
    });

    test('does not exclude regular preference keys', () {
      expect(ProfileKeys.isExcludedPref('font_size'), isFalse);
      expect(ProfileKeys.isExcludedPref('theme_color'), isFalse);
      expect(ProfileKeys.isExcludedPref('reader_vertical'), isFalse);
    });

    test('BUG-1019: retired per-book audiobook state families (v183 moved '
        'them to audiobook tables) stay excluded from profile snapshots', () {
      // v183 把这些键族搬出偏好表（kV183RetiredPrefKeyFamilies），app 登记表把退役族
      // 展开成 PrefPolicy.local；旧版 Profile / 备份里残留的键仍不得进快照。
      expect(ProfileKeys.isExcludedPref('audiobook_pos_bookA'), isTrue);
      expect(ProfileKeys.isExcludedPref('audiobook_pos_at_bookA'), isTrue);
      expect(ProfileKeys.isExcludedPref('audiobook_speed_bookA'), isTrue);
      expect(ProfileKeys.isExcludedPref('audiobook_follow_bookA'), isTrue);
      expect(ProfileKeys.isExcludedPref('audiobook_delay_bookA'), isTrue);
      expect(ProfileKeys.isExcludedPref('audiobook_volume_bookA'), isTrue);
      expect(ProfileKeys.isExcludedPref('audiobook_image_pause_bookA'), isTrue);
      expect(
        ProfileKeys.isExcludedPref('audiobook_health_overlay_bookA'),
        isTrue,
      );
    });

    test(
      'BUG-1018 (A4): override_title prefs are content, never snapshotted',
      () {
        // Persisted form: src:<sourceId>:override_title://<sourceId>/<uniqueKey>
        expect(
          ProfileKeys.isExcludedPref(
            'src:reader_fushi:override_title://reader_fushi/'
            'reader_fushi/fushi://book/我的书',
          ),
          isTrue,
        );
        expect(
          ProfileKeys.isExcludedPref(
            'src:reader_fushi:override_title://reader_fushi/'
            'reader_fushi/fushi://srtbook/srtbook_123',
          ),
          isTrue,
        );
      },
    );

    test('reading goal is per-Profile (not excluded, TODO-1046)', () {
      // 0=off, but the goal target itself is a per-Profile pref: it must NOT be
      // in the exclusion set so each profile keeps its own daily target.
      expect(ProfileKeys.isExcludedPref('reading_goal_daily_chars'), isFalse);
    });
  });

  group('ProfileKeys.ankiSettingsToMap', () {
    test('serializes all fields to string map', () {
      final settings = AnkiSettings(
        selectedDeckId: 1,
        selectedDeckName: 'Japanese',
        selectedNoteTypeId: 2,
        selectedNoteTypeName: 'Basic',
        fieldMappings: {'Front': 'term', 'Back': 'meaning'},
        tags: 'japanese vocab',
        allowDupes: true,
        compactGlossaries: false,
        embedMedia: true,
      );

      final map = ProfileKeys.ankiSettingsToMap(settings);

      expect(map['selectedDeckId'], '1');
      expect(map['selectedDeckName'], 'Japanese');
      expect(map['selectedNoteTypeId'], '2');
      expect(map['selectedNoteTypeName'], 'Basic');
      expect(map['tags'], 'japanese vocab');
      expect(map['allowDupes'], 'true');
      expect(map['compactGlossaries'], 'false');
      expect(map['embedMedia'], 'true');
      expect(jsonDecode(map['fieldMappings']!), {
        'Front': 'term',
        'Back': 'meaning',
      });
    });

    test('null ids serialize as empty strings', () {
      const settings = AnkiSettings();

      final map = ProfileKeys.ankiSettingsToMap(settings);

      expect(map['selectedDeckId'], '');
      expect(map['selectedDeckName'], '');
    });
  });

  group('ProfileKeys.mapToAnkiSettings', () {
    test('deserializes a complete map back to AnkiSettings', () {
      final map = {
        'selectedDeckId': '42',
        'selectedDeckName': 'Deck',
        'selectedNoteTypeId': '7',
        'selectedNoteTypeName': 'Note',
        'fieldMappings': '{"Front":"term"}',
        'tags': 'tag1 tag2',
        'allowDupes': 'true',
        'compactGlossaries': 'true',
        'embedMedia': 'false',
      };
      const current = AnkiSettings(
        availableDecks: [AnkiDeck(id: 1, name: 'D')],
      );

      final result = ProfileKeys.mapToAnkiSettings(map, current);

      expect(result.selectedDeckId, 42);
      expect(result.selectedDeckName, 'Deck');
      expect(result.selectedNoteTypeId, 7);
      expect(result.selectedNoteTypeName, 'Note');
      expect(result.fieldMappings, {'Front': 'term'});
      expect(result.tags, 'tag1 tag2');
      expect(result.allowDupes, isTrue);
      expect(result.compactGlossaries, isTrue);
      expect(result.embedMedia, isFalse);
      expect(result.availableDecks, hasLength(1));
    });

    test('BUG-6819：快照里是旧下标、清单已换成真实 id，按名字对回', () {
      const current = AnkiSettings(
        availableDecks: [
          AnkiDeck(id: 1, name: 'Default'),
          AnkiDeck(id: 1700000000001, name: 'Japanese'),
        ],
        availableNoteTypes: [
          AnkiNoteType(id: 1600000000001, name: 'Basic', fields: ['Front']),
          AnkiNoteType(id: 1600000000002, name: 'Vocab', fields: ['Word']),
        ],
      );

      final result = ProfileKeys.mapToAnkiSettings(const {
        'selectedDeckId': '1',
        'selectedDeckName': 'Japanese',
        'selectedNoteTypeId': '1',
        'selectedNoteTypeName': 'Vocab',
        'fieldMappings': '{"Word":"{expression}"}',
      }, current);

      expect(result.selectedDeckId, 1700000000001);
      expect(result.selectedNoteTypeId, 1600000000002);
      expect(result.fieldMappings, {'Word': '{expression}'});
    });

    test('empty strings yield null for optional fields', () {
      final map = {
        'selectedDeckId': '',
        'selectedDeckName': '',
        'selectedNoteTypeId': '',
        'selectedNoteTypeName': '',
        'fieldMappings': '{}',
        'tags': '',
        'allowDupes': 'false',
        'compactGlossaries': 'false',
      };
      const current = AnkiSettings();

      final result = ProfileKeys.mapToAnkiSettings(map, current);

      expect(result.selectedDeckId, isNull);
      expect(result.selectedDeckName, isNull);
      expect(result.selectedNoteTypeId, isNull);
      expect(result.selectedNoteTypeName, isNull);
    });

    test('missing embedMedia key defaults to true', () {
      final map = <String, String>{
        'selectedDeckId': '',
        'selectedDeckName': '',
        'selectedNoteTypeId': '',
        'selectedNoteTypeName': '',
        'fieldMappings': '{}',
        'tags': '',
        'allowDupes': 'false',
        'compactGlossaries': 'false',
      };
      const current = AnkiSettings();

      final result = ProfileKeys.mapToAnkiSettings(map, current);

      expect(result.embedMedia, isTrue);
    });

    test(
      'profile apply preserves device-local AnkiConnect routing and secret',
      () {
        const AnkiSettings current = AnkiSettings(
          ankiConnectHost: '192.168.1.20',
          ankiConnectPort: 9876,
          ankiConnectApiKey: 'device-secret',
          ankiConnectUseHttps: true,
          useAnkiConnectOnMobile: true,
        );

        final AnkiSettings result =
            ProfileKeys.mapToAnkiSettings(<String, String>{
              'selectedDeckId': '',
              'selectedDeckName': '',
              'selectedNoteTypeId': '',
              'selectedNoteTypeName': '',
              'fieldMappings': '{}',
            }, current);

        expect(result.ankiConnectHost, '192.168.1.20');
        expect(result.ankiConnectPort, 9876);
        expect(result.ankiConnectApiKey, 'device-secret');
        expect(result.ankiConnectUseHttps, isTrue);
        expect(result.useAnkiConnectOnMobile, isTrue);
      },
    );

    // 快照之外的字段一律保留当前值：此前从头构造 AnkiSettings，切一次 Profile
    // 就把 Lapis 自定义 CSS、自动重排、批量制卡、后端选择全部打回默认。
    test('profile apply keeps every field the snapshot does not own', () {
      const AnkiSettings current = AnkiSettings(
        lapisCustomCss: '.card { color: red }',
        lapisFontScalePercent: 120,
        autoRepositionEnabled: true,
        mediaDedupAutoEnabled: true,
        batchMiningEnabled: true,
        useAnkiSyncClient: true,
        repositionRareFirst: true,
      );

      final AnkiSettings result = ProfileKeys.mapToAnkiSettings(
        ProfileKeys.ankiSettingsToMap(const AnkiSettings(tags: 'x')),
        current,
      );

      expect(result.tags, 'x', reason: '快照字段照常覆盖');
      expect(result.lapisCustomCss, '.card { color: red }');
      expect(result.lapisFontScalePercent, 120);
      expect(result.autoRepositionEnabled, isTrue);
      expect(result.mediaDedupAutoEnabled, isTrue);
      expect(result.batchMiningEnabled, isTrue);
      expect(result.useAnkiSyncClient, isTrue);
      expect(result.repositionRareFirst, isTrue);
    });

    // 反馈 ORHr4_WDOy：全局标签所有 Profile 共用，Profile 标签各配各的。
    test('global tags survive a profile switch; profile tags are swapped', () {
      const AnkiSettings current = AnkiSettings(
        tags: 'profile_a',
        globalTags: 'everywhere',
      );
      final Map<String, String> snapshotB = ProfileKeys.ankiSettingsToMap(
        const AnkiSettings(tags: 'profile_b', globalTags: 'stale'),
      );
      expect(
        snapshotB.containsKey('globalTags'),
        isFalse,
        reason: '全局标签进了 Profile 快照就不再全局',
      );
      final AnkiSettings result = ProfileKeys.mapToAnkiSettings(
        snapshotB,
        current,
      );
      expect(result.tags, 'profile_b');
      expect(result.globalTags, 'everywhere');
      expect(result.noteTags, 'everywhere profile_b');
    });
  });

  group('ProfileKeys.isExcludedPref — credentials never enter a snapshot', () {
    // 快照的写（snapshotCurrentSettings）、读（applyProfile 的 restore map）和
    // 剪枝（applyProfile 的 prune loop）三处都走这个谓词，所以在这里排除凭据
    // 一次生效三处：不再产生新的凭据快照行、存量凭据行不会被回写、切 Profile
    // 也不会把本机凭据剪掉。
    test('excludes device-local + credential prefs', () {
      const List<String> credentials = <String>[
        'sync_webdav_password',
        'sync_sftp_private_key',
        'sync_desktop_credentials',
        'sync_hibiki_client_token',
        'media_source_secret_1',
        'qb_connection_config',
        'yomitan_api_key',
        'jimaku_api_key',
        'manga_cloud_ocr_api_key',
        'video_scraper_tmdb_api_key',
      ];
      for (final String key in credentials) {
        expect(
          ProfileKeys.isExcludedPref(key),
          isTrue,
          reason: '$key 会随 Profile 快照进备份 / 分享 JSON',
        );
      }
    });

    test('delegates to the shared policy rather than re-implementing it', () {
      // 防漂移：任何只改 PrefRedactionPolicy 而漏改这里的做法都会被这条抓住。
      for (final String key
          in kFushiPrefRegistry.select(PrefTrait.credential).keys) {
        expect(ProfileKeys.isExcludedPref(key), isTrue);
      }
      for (final String substring in PrefKeyRegistry.defaultCredentialShapes) {
        expect(ProfileKeys.isExcludedPref('any_subsystem_$substring'), isTrue);
      }
    });

    test('still lets genuine per-profile preferences through', () {
      for (final String key in <String>[
        'reader_font_size',
        'reader_theme',
        'favorite_sentences',
        // 名字带外部工具 / 窗口切词的设置只收紧跨设备同步，仍随 Profile（BUG-5990 只把
        // 设备通道前缀挪出 Profile）。
        'anki_deck_name',
        'reader_window_width',
      ]) {
        expect(
          ProfileKeys.isExcludedPref(key),
          isFalse,
          reason: '$key 是真正的 per-profile 偏好，排除会让切 Profile 失效',
        );
      }
    });

    test('backup_service pins the same profile_settings category constant', () {
      // backup_service 为避免回边而复制了 'pref' 字面量；两者漂开会让导出侧
      // 的 profile_settings 剔除静默失配（删不到任何行）。
      expect(BackupService.profilePrefCategory, ProfileKeys.categoryPref);
    });
  });
}
