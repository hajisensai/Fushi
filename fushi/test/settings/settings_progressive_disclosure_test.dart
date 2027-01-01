import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/video/video_subtitle_mask_config.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_transition.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart' show CtlBodyPage;
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_kit.dart' show settingsResetSpecFor;
import 'package:fushi/src/settings/settings_schema_appearance.dart';
import 'package:fushi/src/settings/settings_schema_game.dart';
import 'package:fushi/src/settings/settings_schema_general.dart';
import 'package:fushi/src/settings/settings_schema_listening.dart';
import 'package:fushi/src/settings/settings_schema_lookup.dart';
import 'package:fushi/src/settings/settings_schema_music.dart';
import 'package:fushi/src/settings/settings_schema_music_lyrics.dart';
import 'package:fushi/src/settings/settings_schema_reading.dart';
import 'package:fushi/src/settings/settings_schema_system.dart';
import 'package:fushi/src/settings/settings_schema_video.dart';
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi/src/settings/settings_search_sheet.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/real_until.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 渐进式披露（PR 1）回归守卫：
/// 1. 各设置页高频分组保持默认展开，低频 / 进阶分组默认折叠且带摘要 builder；
/// 2. 全新数据库下所有折叠分组的摘要均为 `null`（确保新增 `defaultValue` 无误报），
///    改动组内任一设置后正确显示「N 项已修改」；
/// 3. 父开关 / 模式关闭时，运行时无效果的子设置项通过 `visible:` 隐藏，打开后立刻露出；
/// 4. 设置搜索命中新折叠分组内的条目时，自动展开并定位到目标行。
void main() {
  SettingsSection section(SettingsDestination d, String id) =>
      d.sections.firstWhere((SettingsSection s) => s.id == id);

  SettingsItem item(SettingsDestination d, String id) => d.sections
      .expand((SettingsSection s) => s.items)
      .firstWhere((SettingsItem i) => i.id == id);

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    SettingsSearchReveal.pendingItemId = null;
  });
  tearDown(() => SettingsSearchReveal.pendingItemId = null);

  group('默认折叠状态与摘要 builder', () {
    final List<
      ({
        String name,
        SettingsDestination Function() build,
        Set<String> collapsed,
      })
    >
    cases =
        <
          ({
            String name,
            SettingsDestination Function() build,
            Set<String> collapsed,
          })
        >[
          (
            name: '通用',
            build: buildGeneralDestination,
            collapsed: <String>{
              'general.section.study_clock',
              'general.section.media_privacy',
            },
          ),
          (
            name: '外观',
            build: buildAppearanceDestination,
            collapsed: <String>{
              'appearance.section.eink',
              'appearance.section.navigation',
              'appearance.section.page_title',
            },
          ),
          (
            name: '阅读',
            build: buildReadingDestination,
            collapsed: <String>{
              'reading.section.pages',
              'reading.section.margins',
              'reading.section.toolbar',
              'reading.section.chrome',
              'reading.section.advanced_typography',
            },
          ),
          (
            name: '听书',
            build: buildListeningDestination,
            collapsed: <String>{
              'listening.section.materials',
              'listening.section.floating_lyric_appearance',
            },
          ),
          (
            name: '查词',
            build: buildLookupDestination,
            collapsed: <String>{
              'lookup.section.dict_browse',
              'lookup.section.lookup_page',
              'lookup.section.trigger',
              'lookup.section.outside_app',
            },
          ),
          (
            name: '视频',
            build: buildVideoDestination,
            collapsed: <String>{
              'video.section.immersive',
              'video.section.disc',
              'video.section.audio',
              'video.section.capture',
              'video.section.library',
              'video.section.advanced',
            },
          ),
          (
            name: '视频 › 画面与画质',
            build: buildVideoPictureDestination,
            collapsed: <String>{'video.section.hdr', 'video.section.color'},
          ),
          (
            name: '视频 › 字幕',
            build: buildVideoSubtitleDestination,
            collapsed: <String>{
              'video.section.subtitle_listening',
              'video.section.subtitle_hardsub',
              'video.section.subtitle_behavior',
            },
          ),
          (
            name: '音乐',
            build: buildMusicDestination,
            collapsed: <String>{
              'music.section.loudness',
              'music.section.output',
              'music.section.identify',
            },
          ),
          (
            name: '游戏',
            build: buildGameDestination,
            collapsed: <String>{
              'game.section.metadata_sources',
              'game.section.overlay_interaction',
              'game.section.overlay_text',
              'game.section.overlay_window',
              'game.section.line_tts',
            },
          ),
          (
            name: '系统',
            build: buildSystemDestination,
            collapsed: <String>{
              'system.section.update_notifications',
              'system.section.background_tasks',
              'system.section.network',
              'system.section.diagnostics',
            },
          ),
        ];

    for (final c in cases) {
      test('${c.name}：折叠分组与常显分组准确，所有折叠分组都有 summaryBuilder', () {
        final SettingsDestination dest = c.build();
        final Set<String> actualCollapsed = <String>{
          for (final SettingsSection s in dest.sections)
            if (s.presentation == SettingsSectionPresentation.collapsed) s.id!,
        };
        expect(actualCollapsed, c.collapsed, reason: c.name);
        for (final SettingsSection s in dest.sections) {
          if (s.presentation == SettingsSectionPresentation.collapsed) {
            expect(
              s.summaryBuilder,
              isNotNull,
              reason: '${c.name}/${s.id} 折叠时必须提供 summaryBuilder',
            );
          }
        }
      });
    }
  });

  group('全新默认态摘要、父子可见性与搜索自动展开', () {
    final List<FushiDatabase> openedDbs = <FushiDatabase>[];
    late bool prevDontWarnMultiDb;
    late FushiDatabase db;
    late AppModel appModel;
    late ReaderSettings? previousReaderSettings;

    setUpAll(() {
      prevDontWarnMultiDb = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    });

    setUp(() async {
      db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      openedDbs.add(db);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      previousReaderSettings = ReaderFushiSource.readerSettings;
      final ReaderSettings readerSettings = ReaderSettings(db);
      await readerSettings.refreshFromDb();
      ReaderFushiSource.readerSettings = readerSettings;
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'fushi_progressive_disclosure_',
      );
      addTearDown(() {
        ReaderFushiSource.readerSettings = previousReaderSettings;
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      appModel = _TestAppModel()
        ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tempDir)
        ..wireDatabaseForTesting(db);
      await appModel.dictRepo.loadFromDb();
    });
    tearDownAll(() async {
      for (final FushiDatabase d in openedDbs) {
        await d.close();
      }
      openedDbs.clear();
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = prevDontWarnMultiDb;
    });

    testWidgets('全新数据库下所有折叠分组摘要均为 null（无默认误报），修改后正确计数', (
      WidgetTester tester,
    ) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);

      final List<SettingsDestination> allDestinations = <SettingsDestination>[
        buildGeneralDestination(),
        buildAppearanceDestination(),
        buildReadingDestination(),
        buildListeningDestination(),
        buildLookupDestination(),
        buildVideoDestination(),
        buildVideoPictureDestination(),
        buildVideoSubtitleDestination(),
        buildMusicDestination(),
        buildGameDestination(),
        buildSystemDestination(),
      ];

      for (final SettingsDestination d in allDestinations) {
        for (final SettingsSection s in d.sections) {
          if (s.presentation != SettingsSectionPresentation.collapsed) continue;
          expect(
            s.summaryBuilder!(c),
            isNull,
            reason: '全新默认态下 ${d.id.name}/${s.id} 不应误报已修改',
          );
        }
      }

      // 逐页修改一项折叠组内设置，验证摘要立即报「1 项已修改」。
      await tester.runAsync(() async {
        await appModel.prefsRepo.setReadingIdleTimeoutMinutes(15);
        await ReaderFushiSource.instance.setReaderMarginTop(8);
        await appModel.prefsRepo.setShowFloatingLyric(true);
        await appModel.prefsRepo.setFloatingLyricBgOpacity(50);
        await appModel.prefsRepo.setNetworkProxyMode('direct');
        await MusicPreferences(appModel.prefsRepo).setMusicReplayGain(false);
        await appModel.prefsRepo.setVideoSubtitleObscureMode(
          VideoSubtitleObscureMode.blur,
        );
      });

      expect(
        section(
          buildGeneralDestination(),
          'general.section.study_clock',
        ).summaryBuilder!(c),
        t.settings_section_modified_count(n: 1),
      );
      expect(
        section(
          buildReadingDestination(),
          'reading.section.margins',
        ).summaryBuilder!(c),
        t.settings_section_modified_count(n: 1),
      );
      expect(
        section(
          buildListeningDestination(),
          'listening.section.floating_lyric_appearance',
        ).summaryBuilder!(c),
        t.settings_section_modified_count(n: 1),
      );
      expect(
        section(
          buildSystemDestination(),
          'system.section.network',
        ).summaryBuilder!(c),
        t.settings_section_modified_count(n: 1),
      );
      expect(
        section(
          buildMusicDestination(),
          'music.section.loudness',
        ).summaryBuilder!(c),
        t.settings_section_modified_count(n: 1),
      );
      expect(
        section(
          buildVideoSubtitleDestination(),
          'video.section.subtitle_listening',
        ).summaryBuilder!(c),
        t.settings_section_modified_count(n: 1),
      );
    });

    testWidgets('Discord 状态子项随总开关显隐', (WidgetTester tester) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsDestination general = buildGeneralDestination();
      final SettingsSection discord = section(
        general,
        'general.section.discord_presence',
      );
      final List<SettingsItem> children = discord.items
          .where((SettingsItem i) => i.id != 'general.discord_presence_enabled')
          .toList();
      expect(children, isNotEmpty);

      for (final SettingsItem child in children) {
        expect(child.isVisible(c), isFalse, reason: '默认关时 ${child.id} 应隐藏');
      }

      await tester.runAsync(
        () => appModel.prefsRepo.setDiscordPresenceEnabled(true),
      );
      for (final SettingsItem child in children) {
        expect(child.isVisible(c), isTrue, reason: '打开后 ${child.id} 应显示');
      }
    });

    testWidgets('听书提醒时长与有声书自动转写子项随父开关显隐', (WidgetTester tester) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsDestination general = buildGeneralDestination();
      final SettingsDestination listening = buildListeningDestination();

      final SettingsItem reminderMinutes = item(
        general,
        'general.listening_reminder_minutes',
      );
      expect(reminderMinutes.isVisible(c), isFalse);
      await tester.runAsync(
        () => appModel.prefsRepo.setListeningReminderEnabled(value: true),
      );
      expect(reminderMinutes.isVisible(c), isTrue);

      final SettingsItem withoutText = item(
        listening,
        'listening.audiobook_auto_transcribe_without_text',
      );
      final SettingsItem folderImport = item(
        listening,
        'listening.audiobook_folder_import_transcribe',
      );
      // 自动转写默认开启，关掉后两个子项隐藏，重新开启后恢复。
      expect(appModel.prefsRepo.audiobookAutoTranscribe, isTrue);
      expect(withoutText.isVisible(c), isAsrSupported);
      expect(folderImport.isVisible(c), isAsrSupported);
      await tester.runAsync(
        () => appModel.prefsRepo.setAudiobookAutoTranscribe(value: false),
      );
      expect(withoutText.isVisible(c), isFalse);
      expect(folderImport.isVisible(c), isFalse);
      await tester.runAsync(
        () => appModel.prefsRepo.setAudiobookAutoTranscribe(value: true),
      );
      expect(withoutText.isVisible(c), isAsrSupported);
      expect(folderImport.isVisible(c), isAsrSupported);
    });

    testWidgets('查词子项（防抖延迟 / Texthooker 地址 / 下滑灵敏度）随父开关显隐', (
      WidgetTester tester,
    ) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsDestination lookup = buildLookupDestination();

      final SettingsItem debounce = item(
        lookup,
        'lookup.auto_search_debounce_delay',
      );
      expect(appModel.prefsRepo.autoSearchEnabled, isTrue);
      expect(debounce.isVisible(c), isTrue);
      await tester.runAsync(() async {
        appModel.prefsRepo.setAutoSearchEnabled(
          !appModel.prefsRepo.autoSearchEnabled,
        );
        await untilReal(
          () => !appModel.prefsRepo.autoSearchEnabled,
          what: '自动搜索没关掉',
        );
      });
      expect(debounce.isVisible(c), isFalse);

      final SettingsItem texthookerUrls = item(
        lookup,
        'lookup.texthooker_urls',
      );
      expect(texthookerUrls.isVisible(c), isFalse);
      await tester.runAsync(
        () => appModel.prefsRepo.setTexthookerEnabled(true),
      );
      expect(texthookerUrls.isVisible(c), isTrue);

      final SettingsDestination popup =
          (item(lookup, 'lookup.popup.open') as SettingsNavigationItem)
              .child!();
      final SettingsItem swipeSens = item(
        popup,
        'reading_controls.dismiss_swipe_sensitivity',
      );
      await tester.runAsync(
        () => ReaderFushiSource.instance.setEnableSwipeToClose(false),
      );
      expect(swipeSens.isVisible(c), isFalse);
      await tester.runAsync(
        () => ReaderFushiSource.instance.setEnableSwipeToClose(true),
      );
      expect(swipeSens.isVisible(c), isTrue);
    });

    testWidgets('桌面默认态：鼠标滑动关、触摸滑动开，灵敏度仍可见（BUG-2770）', (
      WidgetTester tester,
    ) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsItem swipeSens = item(
        (item(buildLookupDestination(), 'lookup.popup.open')
                as SettingsNavigationItem)
            .child!(),
        'reading_controls.dismiss_swipe_sensitivity',
      );
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          expect(ReaderFushiSource.instance.enableSwipeToClose, isFalse);
          expect(ReaderFushiSource.instance.enableTouchSwipeToClose, isTrue);
          expect(swipeSens.isVisible(c), isTrue, reason: platform.name);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }
    });

    testWidgets('安装统计开关不进「恢复本页默认」：关掉的不会被批量恢复打开', (WidgetTester tester) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      await tester.runAsync(
        () => appModel.prefsRepo.setUsageStatsEnabled(false),
      );
      expect(
        settingsResetSpecFor(
          item(buildSystemDestination(), 'system.usage_stats_enabled'),
          c,
        ),
        isNull,
      );
    });

    testWidgets('写隐藏的子项：拒绝里点名要先改哪个父项；父项 id 都指向存在的行', (
      WidgetTester tester,
    ) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final Map<String, SettingsIndexEntry> index = buildSettingsIndex(
        c,
        destinations: <SettingsDestination>[
          buildGeneralDestination(),
          buildAppearanceDestination(),
          buildReadingDestination(),
          buildListeningDestination(),
          buildLookupDestination(),
          buildVideoDestination(),
          buildVideoPictureDestination(),
          buildVideoSubtitleDestination(),
          buildMusicDestination(),
          buildMusicLyricsDestination(),
          buildGameDestination(),
          buildSystemDestination(),
        ],
        bodyPages: const <CtlBodyPage>[],
      );
      for (final SettingsIndexEntry entry in index.values) {
        final String? parentId = entry.item?.visibleParentId;
        if (parentId == null) continue;
        expect(index, contains(parentId), reason: entry.key);
      }

      // 提醒默认关：时长行隐藏，父开关本身在哪个平台都看得见。
      final SettingsIndexEntry child =
          index['general.listening_reminder_minutes']!;
      expect(child.visible, isFalse);
      expect(index['general.listening_reminder']!.visible, isTrue);
      expect(
        settingsHiddenRejection(child, index).message,
        contains('（general.listening_reminder）'),
      );
    });

    testWidgets('阅读音量键反转仅在 Android 且开启音量键翻页时可见', (WidgetTester tester) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsItem invertVol = item(
        buildReadingDestination(),
        'reading_controls.invert_volume_buttons',
      );

      addTearDown(() => debugHostPlatformOverride = null);
      debugHostPlatformOverride = HostPlatform.windows;
      expect(invertVol.isVisible(c), isFalse);

      debugHostPlatformOverride = HostPlatform.android;
      expect(ReaderFushiSource.instance.volumePageTurningEnabled, isTrue);
      expect(invertVol.isVisible(c), isTrue);

      await tester.runAsync(() async {
        ReaderFushiSource.instance.toggleVolumePageTurningEnabled();
        await untilReal(
          () => !ReaderFushiSource.instance.volumePageTurningEnabled,
          what: '音量键翻页没关掉',
        );
      });
      expect(invertVol.isVisible(c), isFalse);
    });

    testWidgets('视频字幕遮蔽显形与字幕遮布子项随父开关显隐', (WidgetTester tester) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsDestination sub = buildVideoSubtitleDestination();

      final SettingsItem mainReveal = item(
        sub,
        'video.subtitle.obscure_reveal',
      );
      final SettingsItem secReveal = item(
        sub,
        'video.secondary_subtitle.obscure_reveal',
      );
      expect(mainReveal.isVisible(c), isFalse);
      expect(secReveal.isVisible(c), isFalse);

      await tester.runAsync(() async {
        await appModel.prefsRepo.setVideoSubtitleObscureMode(
          VideoSubtitleObscureMode.blur,
        );
        await appModel.prefsRepo.setVideoSecondarySubtitleObscureMode(
          VideoSubtitleObscureMode.hide,
        );
      });
      expect(mainReveal.isVisible(c), isTrue);
      expect(secReveal.isVisible(c), isTrue);

      final List<SettingsItem> maskChildren = <SettingsItem>[
        item(sub, 'video.subtitle.mask_mode'),
        item(sub, 'video.subtitle.mask_style'),
        item(sub, 'video.subtitle.mask_strength'),
      ];
      for (final SettingsItem child in maskChildren) {
        expect(child.isVisible(c), isFalse);
      }
      await tester.runAsync(
        () => appModel.prefsRepo.setVideoSubtitleMask(
          const VideoSubtitleMaskConfig(enabled: true),
        ),
      );
      for (final SettingsItem child in maskChildren) {
        expect(child.isVisible(c), isTrue);
      }
    });

    testWidgets('音乐交叉淡入 / ReplayGain 与歌词动画字幕子项随父开关显隐', (
      WidgetTester tester,
    ) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsDestination music = buildMusicDestination();
      final SettingsDestination lyrics = buildMusicLyricsDestination();

      final SettingsItem crossfadeContinuous = item(
        music,
        'music.crossfade_continuous',
      );
      final SettingsItem replayGainPreamp = item(
        music,
        'music.replaygain_preamp',
      );
      final SettingsItem crossfadeLength = item(
        music,
        'music.crossfade_length',
      );
      expect(crossfadeContinuous.isVisible(c), isFalse);
      expect(crossfadeLength.isVisible(c), isFalse);
      expect(replayGainPreamp.isVisible(c), isTrue);

      await tester.runAsync(() async {
        final MusicPreferences musicPrefs = MusicPreferences(
          appModel.prefsRepo,
        );
        await musicPrefs.setMusicTransitionMode(MusicTransitionMode.crossfade);
        await musicPrefs.setMusicReplayGain(false);
      });
      expect(crossfadeContinuous.isVisible(c), isTrue);
      expect(crossfadeLength.isVisible(c), isTrue);
      expect(replayGainPreamp.isVisible(c), isFalse);

      // 智能衔接：专辑相邻曲目一律保持原样，两个子项都不适用。
      await tester.runAsync(
        () => MusicPreferences(
          appModel.prefsRepo,
        ).setMusicTransitionMode(MusicTransitionMode.smart),
      );
      expect(crossfadeContinuous.isVisible(c), isFalse);
      expect(crossfadeLength.isVisible(c), isFalse);

      await tester.runAsync(
        () => MusicPreferences(appModel.prefsRepo).setMusicReplayGain(true),
      );
      expect(replayGainPreamp.isVisible(c), isTrue);

      final List<SettingsItem> visSubtitleChildren = <SettingsItem>[
        item(lyrics, 'music.visualizer_subtitle_content'),
        item(lyrics, 'music.visualizer_subtitle_font_scale'),
        item(lyrics, 'music.visualizer_subtitle_font'),
      ];
      for (final SettingsItem child in visSubtitleChildren) {
        expect(child.isVisible(c), isTrue);
      }
      await tester.runAsync(
        () => MusicPreferences(
          appModel.prefsRepo,
        ).setMusicVisualizerSubtitleHide(true),
      );
      for (final SettingsItem child in visSubtitleChildren) {
        expect(child.isVisible(c), isFalse);
      }
    });

    testWidgets('游戏凭据输入框与台词朗读范围随父开关显隐', (WidgetTester tester) async {
      final SettingsContext c = await _pumpContext(tester, db, appModel);
      final SettingsDestination game = buildGameDestination();

      final SettingsItem igdbId = item(game, 'game.galgame_igdb_client_id');
      final SettingsItem igdbSecret = item(
        game,
        'game.galgame_igdb_client_secret',
      );
      final SettingsItem sgdbKey = item(
        game,
        'game.galgame_steamgriddb_api_key',
      );
      expect(igdbId.isVisible(c), isFalse);
      expect(igdbSecret.isVisible(c), isFalse);
      expect(sgdbKey.isVisible(c), isFalse);

      await tester.runAsync(() async {
        await appModel.prefsRepo.setGalgameIgdbEnabled(true);
        await appModel.prefsRepo.setGalgameSteamGridDbEnabled(true);
      });
      expect(igdbId.isVisible(c), isTrue);
      expect(igdbSecret.isVisible(c), isTrue);
      expect(sgdbKey.isVisible(c), isTrue);

      addTearDown(() => debugHostPlatformOverride = null);
      debugHostPlatformOverride = HostPlatform.windows;
      final GalHookTextOverlayController ttsCtrl =
          GalHookTextOverlayController.instance
            ..attachLineTtsPreferences(appModel.prefsRepo);
      final prevLineTts = ttsCtrl.lineTtsSettings;
      addTearDown(() => ttsCtrl.setLineTtsSettings(prevLineTts));

      final SettingsItem ttsScope = item(game, 'game.gal_line_tts_scope');
      await tester.runAsync(
        () => ttsCtrl.setLineTtsSettings(
          prevLineTts.copyWith(autoPlayEnabled: false),
        ),
      );
      expect(ttsScope.isVisible(c), isFalse);

      await tester.runAsync(
        () => ttsCtrl.setLineTtsSettings(
          prevLineTts.copyWith(autoPlayEnabled: true),
        ),
      );
      expect(ttsScope.isVisible(c), isTrue);
    });

    for (final (SettingsDestination Function(), String, String Function())
        target
        in <(SettingsDestination Function(), String, String Function())>[
          (
            buildReadingDestination,
            'reading_display.margin_top',
            () => t.margin_top,
          ),
          (buildLookupDestination, 'lookup.auto_search', () => t.auto_search),
          (
            buildMusicDestination,
            'music.replaygain',
            () => t.music_replaygain_title,
          ),
        ]) {
      testWidgets('设置搜索命中新折叠分组内的 ${target.$2}：自动展开并定位', (
        WidgetTester tester,
      ) async {
        final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
        late SettingsContext settingsContext;
        await tester.pumpWidget(
          _harness(
            db: db,
            appModel: appModel,
            navigatorKey: navigator,
            child: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) {
                settingsContext = SettingsContext(
                  context: context,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        final SettingsSearchEntry entry = flattenVisibleSettings(
          <SettingsDestination>[target.$1()],
          settingsContext,
        ).firstWhere((SettingsSearchEntry e) => e.item.id == target.$2);
        expect(entry.hasRevealTarget, isTrue);
        expect(entry.subPagePath, isEmpty);

        openSettingsSearchEntry(navigator.currentState!, entry);
        await pumpRealUntil(
          tester,
          () =>
              SettingsSearchReveal.pendingItemId == null &&
              find.text(target.$3()).evaluate().isNotEmpty,
          what: '搜索结果没展开定位到 ${target.$2}',
          pumpStep: const Duration(milliseconds: 200),
        );
        await tester.pumpAndSettle();

        expect(SettingsSearchReveal.pendingItemId, isNull);
        expect(find.text(target.$3()), findsOneWidget);
        expect(find.byType(SettingsRevealTarget), findsOneWidget);
      });
    }
  });
}

Future<SettingsContext> _pumpContext(
  WidgetTester tester,
  FushiDatabase db,
  AppModel appModel,
) async {
  late SettingsContext settingsContext;
  await tester.pumpWidget(
    _harness(
      db: db,
      appModel: appModel,
      child: Consumer(
        builder: (BuildContext context, WidgetRef ref, _) {
          settingsContext = SettingsContext(
            context: context,
            ref: ref,
            readerSource: ReaderFushiSource.instance,
            refresh: () {},
          );
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return settingsContext;
}

Widget _harness({
  required FushiDatabase db,
  required AppModel appModel,
  required Widget child,
  GlobalKey<NavigatorState>? navigatorKey,
}) {
  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('auto'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('system'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  appModel.themeNotifier = themeNotifier;
  addTearDown(themeNotifier.dispose);
  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: navigatorKey,
        theme: ThemeData(useMaterial3: true, platform: TargetPlatform.android),
        home: child,
      ),
    ),
  );
}

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices());
}
