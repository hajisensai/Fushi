// BUG-6179：设置 › 制卡 ›「兜底声音」副标题显示生效值，不依赖 TtsServices 已经建好。
//
// 全新安装里查词 ♪ 走系统语音兜底并不会建 TtsServices（系统语音不读预设库），旧副标题
// 只读 `TtsServices.existing`，于是英语用户打开设置只看到静态说明，看不到「系统语音」。
// 这里在 TtsServices 从未创建的进程里直接求值生产的设置项副标题。
import 'package:flutter/widgets.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/platform/platform_providers.dart'
    show platformServicesProvider;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_models.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _HostedAppModel extends AppModel {
  _HostedAppModel(MemoryHost host) : super(testPlatformServices()) {
    wireMemoryHost(this, host);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(SettingsContext, AppModel)> pumpContext(WidgetTester tester) async {
    final MemoryHost host = await openMemoryHost(tester: tester);
    final AppModel app = _HostedAppModel(host);
    late SettingsContext ctx;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appProvider.overrideWith((Ref ref) => app),
          platformServicesProvider.overrideWithValue(testPlatformServices()),
        ],
        child: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) {
            ctx = SettingsContext(
              context: context,
              ref: ref,
              readerSource: ReaderFushiSource.instance,
              refresh: () {},
            );
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    return (ctx, app);
  }

  String? subtitleOf(SettingsContext ctx) {
    final SettingsActionItem item = buildMiningTtsFallbackSection().items
        .whereType<SettingsActionItem>()
        .singleWhere(
          (SettingsActionItem i) => i.id == 'models.tts_fallback_voice',
        );
    return item.subtitleBuilder!(ctx);
  }

  testWidgets('English lookup language, never set: shows system voice without '
      'TtsServices', (WidgetTester tester) async {
    expect(TtsServices.existing, isNull, reason: '前提：TTS 服务从未创建');
    final (SettingsContext ctx, _) = await pumpContext(tester);
    await tester.runAsync(() => ctx.prefs.setDefaultContentLanguage('en'));
    final String? subtitle = subtitleOf(ctx);
    expect(subtitle, isNotNull);
    expect(subtitle, contains(t.audiobook_tts_provider_system));
    expect(subtitle, isNot(contains(t.models_tts_fallback_lookup_default_off)));
  });

  testWidgets('Japanese lookup language, never set: system voice for mining '
      'plus the lookup-off note', (WidgetTester tester) async {
    final (SettingsContext ctx, _) = await pumpContext(tester);
    await tester.runAsync(() => ctx.prefs.setDefaultContentLanguage('ja'));
    final String? subtitle = subtitleOf(ctx);
    expect(subtitle, contains(t.audiobook_tts_provider_system));
    expect(subtitle, contains(t.models_tts_fallback_lookup_default_off));
  });

  testWidgets('manually set to none: shows off', (WidgetTester tester) async {
    final (SettingsContext ctx, _) = await pumpContext(tester);
    await tester.runAsync(() async {
      await ctx.prefs.setDefaultContentLanguage('en');
      await setMiningTtsFallbackVoice(
        ctx.prefs,
        const MiningTtsFallbackVoice.none(),
      );
    });
    expect(subtitleOf(ctx), t.models_tts_fallback_off);
    expect(TtsServices.existing, isNull, reason: '求值副标题不应顺手建出 TTS 服务');
  });

  testWidgets('当前查词语言有专用声音时，通用一行仍显示通用值', (WidgetTester tester) async {
    final (SettingsContext ctx, _) = await pumpContext(tester);
    await tester.runAsync(() async {
      await ctx.prefs.setDefaultContentLanguage('ja');
      await setTtsLanguageVoice(
        ctx.prefs,
        'ja',
        const MiningTtsFallbackVoice.preset('only-for-ja'),
      );
      await setMiningTtsFallbackVoice(
        ctx.prefs,
        const MiningTtsFallbackVoice.none(),
      );
    });
    // 专用声音是预设也不该让通用一行回落静态说明（TtsServices 没建）。
    expect(TtsServices.existing, isNull);
    expect(subtitleOf(ctx), t.models_tts_fallback_off);
  });

  testWidgets('例句声音单独一项：默认不生成，CLI 改它不动词语声音', (WidgetTester tester) async {
    final (SettingsContext ctx, _) = await pumpContext(tester);
    SettingsActionItem row(String id) => buildSentenceTtsSection().items
        .whereType<SettingsActionItem>()
        .singleWhere((SettingsActionItem i) => i.id == id);
    final SettingsActionItem voice = row('models.tts_sentence_voice');
    expect(voice.subtitleBuilder!(ctx), t.models_tts_sentence_off);
    await tester.runAsync(() async {
      expect(await voice.cli!.run!(ctx, <String, String>{'value': 'system'}), {
        'value': 'system',
      });
      expect(
        await row('models.tts_sentence_languages').cli!.run!(
          ctx,
          <String, String>{'language': 'ja', 'value': 'none'},
        ),
        <String, Object?>{'language': 'ja', 'value': 'none', 'mining': 'none'},
      );
    });
    expect(
      voice.subtitleBuilder!(ctx),
      contains(t.audiobook_tts_provider_system),
    );
    expect(
      ttsFallbackVoiceOverrideOf(ctx.prefs, contentLanguage: null),
      isNull,
    );
    expect(ttsLanguageVoices(ctx.prefs), isEmpty);
  });

  testWidgets('CLI 按语言读取、覆盖及清除，只返回声音标识，拒绝未知预设', (WidgetTester tester) async {
    final (SettingsContext ctx, _) = await pumpContext(tester);
    final SettingsCliAction action = buildMiningTtsFallbackSection().items
        .whereType<SettingsActionItem>()
        .singleWhere(
          (SettingsActionItem row) => row.id == 'models.tts_fallback_languages',
        )
        .cli!;
    expect(action.params.map((SettingsCliParam p) => p.name), <String>[
      'language',
      'value',
    ]);
    Future<Object?> run(String tag, [String? value]) =>
        action.run!(ctx, <String, String>{'language': tag, 'value': ?value});
    await tester.runAsync(() async {
      await TtsPresetStore(ctx.prefs).savePresets(const <TtsVoicePreset>[
        TtsVoicePreset(
          id: 'local',
          providerId: 'test',
          name: 'Hidden',
          secrets: <String, String>{'key': 'private'},
        ),
      ]);
      expect(await run('ja'), <String, Object?>{
        'language': 'ja',
        'value': 'inherit',
        'lookup': 'none',
        'mining': 'system',
      });
      expect(await run('ja-JP', 'local'), <String, Object?>{
        'language': 'ja',
        'value': 'preset:local',
        'lookup': 'preset:local',
        'mining': 'preset:local',
      });
      expect(await run('ja', 'preset:local'), await run('ja_JP'));
      await expectLater(run('ja', 'missing'), throwsArgumentError);
      await expectLater(run('und', 'system'), throwsArgumentError);
      expect(ttsLanguageVoices(ctx.prefs)['ja']?.presetId, 'local');
      await run('en', 'none');
      await run('ja', 'system');
      expect(
        ttsLanguageVoices(ctx.prefs)['ja'],
        const MiningTtsFallbackVoice.system(),
      );
      await run('ja', 'inherit');
      expect(ttsLanguageVoices(ctx.prefs), <String, MiningTtsFallbackVoice>{
        'en': const MiningTtsFallbackVoice.none(),
      });
      expect(
        ttsFallbackVoiceOverrideOf(ctx.prefs, contentLanguage: null),
        isNull,
      );
    });
  });
}
