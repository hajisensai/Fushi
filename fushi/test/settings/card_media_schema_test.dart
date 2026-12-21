import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/untimed_sentence_audio.dart';
import 'package:fushi/src/mining/video_online_mining_mode.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

/// 拍板项 design-card-media-panel-to-schema（BUG-5915 先迁了句子音频三行）：「卡片
/// 媒体」子页整页只在 schema 里声明一次——渲染、搜索、ctl、伴屏都从 schema 行派生，
/// 没有手写正文、没有手工搜索登记、ctl 正文页里没有第二份；原 ctl 键经别名解析到
/// schema 行。
void main() {
  // 新增的行不曾有旧 ctl 键。
  const String subtitleId =
      'card_creation.anki.video_mining_screenshot_subtitles';
  const String original = 'card_creation.anki.gal_mining_animated_original';
  const String loudness = 'card_creation.anki.mining_target_lufs';
  const Set<String> withoutLegacyAlias = <String>{
    subtitleId,
    original,
    loudness,
  };

  /// 子页的全部行（手写面板的原始行序）。
  const List<String> ids = <String>[
    'card_creation.anki.mining_image_quality',
    'card_creation.anki.mining_audio_quality',
    'card_creation.anki.mining_audio_format',
    'card_creation.anki.mining_audio_head_pad',
    'card_creation.anki.mining_audio_tail_pad',
    'card_creation.anki.mining_untimed_audio',
    'card_creation.anki.mining_untimed_audio_window',
    'card_creation.anki.mining_audio_follow_playback_speed',
    loudness,
    'card_creation.anki.mining_audio_follow_playback_volume',
    'card_creation.anki.video_mining_audio_source',
    'card_creation.anki.video_mining_image_mode',
    'card_creation.anki.video_mining_clip_format',
    'card_creation.anki.video_mining_animated_format',
    'card_creation.anki.mining_animated_play_once',
    'card_creation.anki.video_mining_still_format',
    subtitleId,
    'card_creation.anki.video_online_mining_mode',
    'card_creation.anki.gal_mining_image_mode',
    'card_creation.anki.gal_mining_clip_format',
    'card_creation.anki.gal_mining_animated_format',
    original,
    'card_creation.anki.gal_mining_still_format',
    'card_creation.anki.gal_mining_audio_mode',
    'card_creation.anki.gal_mining_audio_seconds',
  ];

  late SettingsContext settings;

  tearDown(() => debugHostPlatformOverride = null);

  Future<void> captureContext(
    WidgetTester tester, {
    PreferencesRepository? prefs,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith(
            (Ref ref) => AppModel(testPlatformServices()),
          ),
          if (prefs != null)
            preferencesRepositoryProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              settings = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
  }

  SettingsDestination mediaPage() {
    final SettingsDestination cardCreation = buildSettingsSchema(settings)
        .firstWhere(
          (SettingsDestination d) => d.id == SettingsDestinationId.cardCreation,
        );
    final SettingsItem open = cardCreation.sections
        .expand((SettingsSection s) => s.items)
        .firstWhere((SettingsItem i) => i.id == 'card_creation.media.open');
    return open.subPage!();
  }

  Iterable<SettingsItem> rows(SettingsDestination page) =>
      page.sections.expand((SettingsSection s) => s.items);

  Future<PreferencesRepository> memoryPrefs(WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await tester.runAsync(prefs.loadFromDb);
    return prefs;
  }

  testWidgets('整页是 schema 行：没有手写正文，也没有手工搜索登记', (WidgetTester tester) async {
    await captureContext(tester);
    final SettingsDestination page = mediaPage();
    expect(page.body, isNull);
    expect(page.bodySearchEntries, isEmpty);
    expect(<String>[for (final SettingsItem i in rows(page)) i.id], ids);
  });

  test('ctl 正文页不再有卡片媒体条目；旧 ctl 键经别名解析到 schema 行', () {
    final Set<String> ctlIds = <String>{
      for (final CtlBodyPage page in buildCtlBodyPages())
        for (final SettingsItem item in page.items) item.id,
    };
    for (final String id in ids.where(
      (String id) => !withoutLegacyAlias.contains(id),
    )) {
      final String legacy = id.replaceFirst(
        'card_creation.anki.',
        'card_creation.anki.cli.',
      );
      expect(ctlIds, isNot(contains(legacy)), reason: legacy);
      expect(kSettingsIndexKeyAliases[legacy], id, reason: legacy);
    }
  });

  testWidgets('旧 ctl 键与新键在设置索引里落到同一行', (WidgetTester tester) async {
    await captureContext(tester);
    final Map<String, SettingsIndexEntry> index = buildSettingsIndex(settings);
    for (final String id in ids.where(
      (String id) => !withoutLegacyAlias.contains(id),
    )) {
      final SettingsIndexEntry entry = requireSettingsIndexEntry(index, id);
      expect(
        requireSettingsIndexEntry(
          index,
          id.replaceFirst('card_creation.anki.', 'card_creation.anki.cli.'),
        ),
        same(entry),
        reason: id,
      );
    }
  });

  testWidgets('视频制卡截图字幕默认关闭，设置经 schema 开启并持久化', (WidgetTester tester) async {
    final PreferencesRepository prefs = await memoryPrefs(tester);
    await captureContext(tester, prefs: prefs);
    final SettingsSwitchItem item = rows(mediaPage())
        .whereType<SettingsSwitchItem>()
        .singleWhere((SettingsSwitchItem row) => row.id == subtitleId);
    expect(
      requireSettingsIndexEntry(buildSettingsIndex(settings), subtitleId),
      isNotNull,
    );
    expect(item.value(settings), isFalse);
    for (final bool enabled in <bool>[true, false]) {
      await tester.runAsync(() async {
        await item.onChanged(settings, enabled);
        await prefs.loadFromDb();
      });
      expect(prefs.videoMiningScreenshotSubtitles, enabled);
      expect(item.value(settings), enabled);
    }
  });

  testWidgets('游戏动图原画默认关闭，设置写回后独立于清晰度档', (WidgetTester tester) async {
    final PreferencesRepository prefs = await memoryPrefs(tester);
    await captureContext(tester, prefs: prefs);
    final SettingsSwitchItem item =
        rows(mediaPage()).singleWhere((SettingsItem i) => i.id == original)
            as SettingsSwitchItem;
    expect(item.value(settings), isFalse);
    final int tier = prefs.miningImageQuality;
    await tester.runAsync(() async {
      await item.onChanged(settings, true);
    });
    expect(item.value(settings), isTrue);
    expect(prefs.miningImageQuality, tier);
  });

  testWidgets('galgame 七行只在 Windows 可见', (WidgetTester tester) async {
    await captureContext(tester);
    final List<SettingsItem> gal = <SettingsItem>[
      for (final SettingsItem i in rows(mediaPage()))
        if (i.id.startsWith('card_creation.anki.gal_')) i,
    ];
    expect(gal, hasLength(7));
    for (final HostPlatform platform in HostPlatform.values) {
      debugHostPlatformOverride = platform;
      for (final SettingsItem item in gal) {
        expect(
          item.isVisible(settings),
          platform == HostPlatform.windows,
          reason: '${item.id} @ ${platform.name}',
        );
      }
    }
  });

  testWidgets('窗口滑条：不截取时隐藏；人声检测时标题 / 说明换成「最长」', (WidgetTester tester) async {
    final PreferencesRepository prefs = await memoryPrefs(tester);
    await captureContext(tester, prefs: prefs);
    Future<void> setMode(UntimedSentenceAudioMode mode) async {
      await tester.runAsync(() => prefs.setMiningUntimedAudioMode(mode));
    }

    final SettingsSliderItem window = rows(mediaPage())
        .whereType<SettingsSliderItem>()
        .singleWhere(
          (SettingsSliderItem i) =>
              i.id == 'card_creation.anki.mining_untimed_audio_window',
        );

    await setMode(UntimedSentenceAudioMode.off);
    expect(window.isVisible(settings), isFalse);

    await setMode(UntimedSentenceAudioMode.fixedWindow);
    expect(window.isVisible(settings), isTrue);
    expect(window.resolveTitle(settings), t.mining_untimed_audio_window);
    expect(
      window.resolveSubtitle(settings),
      t.mining_untimed_audio_window_hint,
    );

    await setMode(UntimedSentenceAudioMode.voiceDetection);
    expect(window.resolveTitle(settings), t.mining_untimed_audio_max);
    expect(window.resolveSubtitle(settings), t.mining_untimed_audio_voice_hint);
  });

  testWidgets('随状态变的副标题：档位参数、片段说明、在线制卡取舍', (WidgetTester tester) async {
    final PreferencesRepository prefs = await memoryPrefs(tester);
    await captureContext(tester, prefs: prefs);
    final Map<String, SettingsItem> byId = <String, SettingsItem>{
      for (final SettingsItem i in rows(mediaPage())) i.id: i,
    };

    // 这几个 setter 是 `void async`（先落库再通知），等它们写完。
    Future<void> settle() => tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    // 清晰度：副标题首行是当前档的具体参数，随档位变。
    final SettingsItem image = byId['card_creation.anki.mining_image_quality']!;
    prefs.setMiningImageQuality(0);
    await settle();
    final String? tier0 = image.resolveSubtitle(settings);
    prefs.setMiningImageQuality(3);
    await settle();
    final String? tier3 = image.resolveSubtitle(settings);
    expect(tier0, endsWith('\n${t.mining_image_quality_hint}'));
    expect(tier3, endsWith('\n${t.mining_image_quality_hint}'));
    expect(tier0, isNot(tier3));

    // 封面模式：只有选片段时补一句片段说明。
    final SettingsItem mode =
        byId['card_creation.anki.video_mining_image_mode']!;
    prefs.setVideoMiningImageMode(VideoMiningImageMode.videoClip);
    await settle();
    expect(
      mode.resolveSubtitle(settings),
      t.video_mining_image_mode_video_clip_inline_hint,
    );
    prefs.setVideoMiningImageMode(VideoMiningImageMode.gif);
    await settle();
    expect(mode.resolveSubtitle(settings), isNull);

    // 在线视频制卡：说明随所选去向。
    final SettingsItem online =
        byId['card_creation.anki.video_online_mining_mode']!;
    await tester.runAsync(
      () => prefs.setVideoOnlineMiningMode(VideoOnlineMiningMode.deferred),
    );
    expect(
      online.resolveSubtitle(settings),
      t.video_online_mining_mode_deferred_hint,
    );
    await tester.runAsync(
      () => prefs.setVideoOnlineMiningMode(VideoOnlineMiningMode.background),
    );
    expect(
      online.resolveSubtitle(settings),
      t.video_online_mining_mode_background_hint,
    );
  });
}
