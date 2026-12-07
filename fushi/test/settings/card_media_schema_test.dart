import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/untimed_sentence_audio.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';

/// BUG-5915：「卡片媒体」页的句子音频三行（格式 / 无字幕时间时的句子音频 / 窗口滑条）
/// 只在 schema 里声明一次——渲染、搜索、ctl 都从 schema 行派生，手写正文与 ctl 正文页
/// 里不再有第二份。
void main() {
  const List<String> ids = <String>[
    'card_creation.anki.mining_audio_format',
    'card_creation.anki.mining_untimed_audio',
    'card_creation.anki.mining_untimed_audio_window',
  ];

  late SettingsContext settings;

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

  testWidgets('三行是卡片媒体页的 schema 行，不再是手工搜索登记', (WidgetTester tester) async {
    await captureContext(tester);
    final SettingsDestination page = mediaPage();
    final List<String> schemaIds = <String>[
      for (final SettingsSection s in page.sections)
        for (final SettingsItem i in s.items) i.id,
    ];
    expect(schemaIds, ids);
    final Set<String> searchIds = <String>{
      for (final SettingsBodySearchEntry e in page.bodySearchEntries) e.id,
    };
    for (final String id in ids) {
      expect(searchIds, isNot(contains(id)), reason: id);
    }
  });

  test('ctl 正文页不再自带这三行；旧 ctl 键经别名解析到 schema 行', () {
    final Set<String> ctlIds = <String>{
      for (final CtlBodyPage page in buildCtlBodyPages())
        for (final SettingsItem item in page.items) item.id,
    };
    for (final String id in ids) {
      final String legacy = id.replaceFirst(
        'card_creation.anki.',
        'card_creation.anki.cli.',
      );
      expect(ctlIds, isNot(contains(legacy)), reason: legacy);
      expect(kSettingsIndexKeyAliases[legacy], id);
    }
  });

  testWidgets('窗口滑条：不截取时隐藏；人声检测时标题 / 说明换成「最长」', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await tester.runAsync(prefs.loadFromDb);
    await captureContext(tester, prefs: prefs);
    Future<void> setMode(UntimedSentenceAudioMode mode) async {
      await tester.runAsync(() => prefs.setMiningUntimedAudioMode(mode));
    }

    final SettingsSliderItem window = mediaPage().sections
        .expand((SettingsSection s) => s.items)
        .whereType<SettingsSliderItem>()
        .single;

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
}
