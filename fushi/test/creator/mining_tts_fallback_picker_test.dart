import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/creator/mining_tts_fallback_picker.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi/src/settings/settings_schema_models.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';

/// 「制卡发音兜底」设置：只读的「引擎」行换成了可选声音的选择器——列出系统语音、
/// 不使用、全部朗读声音预设（在线的带「词条会发给该服务」提示，配置不完整的灰掉），
/// 选中即写偏好。

class _MemoryPrefs implements PrefStore {
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values[key] ?? defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async {
    values[key] = value;
  }
}

void main() {
  test('制卡页的「制卡发音兜底」分区：声音选择器 + 倍速，脚注是用途说明', () {
    // 用途只有制卡，所以分区挂在制卡页（不在本机模型的语音合成子页）。
    final SettingsDestination cardCreation = buildCardCreationDestination();
    final SettingsSection fallback = cardCreation.sections.firstWhere(
      (SettingsSection s) => s.id == 'models.section.tts',
    );
    expect(fallback.items.map((SettingsItem i) => i.id).toList(), <String>[
      'models.tts_fallback_voice',
      'models.tts_fallback_languages',
      'models.tts_fallback_speed',
    ]);
    expect(fallback.footer, t.models_tts_usage);
    final SettingsDestination models = buildModelsDestination();
    final SettingsNavigationItem tts = models.sections
        .expand((SettingsSection s) => s.items)
        .whereType<SettingsNavigationItem>()
        .firstWhere((SettingsNavigationItem i) => i.id == 'models.tts');
    expect(
      tts.child!().sections.map((SettingsSection s) => s.id),
      isNot(contains('models.section.tts')),
      reason: '兜底分区只出现在制卡页一处',
    );
    expect(fallback.items.first, isA<SettingsActionItem>());
    expect(
      (fallback.items.first as SettingsActionItem).cli,
      isNotNull,
      reason: '控制通道要能读写这个偏好',
    );
  });

  testWidgets('选择器列出系统 / 不使用 / 全部声音；选在线声音写入偏好', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(480, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final _MemoryPrefs prefs = _MemoryPrefs();
    final TtsServices services = TtsServices.of(prefs);
    await services.store.savePresets(const <TtsVoicePreset>[
      TtsVoicePreset(
        id: 'edge1',
        providerId: EdgeTtsDescriptor.providerId,
        name: 'Cloud Nanami',
        params: <String, String>{
          EdgeTtsDescriptor.voiceKey: EdgeTtsDescriptor.defaultVoice,
        },
      ),
      // GPT-SoVITS 缺参考音频等必填项：列出但不可选。
      TtsVoicePreset(
        id: 'sovits1',
        providerId: GptSovitsTtsDescriptor.providerId,
        name: 'Home Voice',
      ),
    ]);

    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              host = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );

    final Future<MiningTtsFallbackVoice?> result =
        showMiningTtsFallbackVoicePicker(
          host,
          services,
          current: miningTtsFallbackVoiceOf(prefs, contentLanguage: null),
        );
    await tester.pumpAndSettle();

    expect(find.text(t.audiobook_tts_provider_system), findsOneWidget);
    expect(find.text(t.models_tts_fallback_off), findsOneWidget);
    expect(find.text('Cloud Nanami'), findsOneWidget);
    expect(find.text('Home Voice'), findsOneWidget);
    expect(find.text(t.audiobook_tts_voice_settings), findsOneWidget);
    expect(
      find.textContaining(t.models_tts_fallback_online_notice),
      findsOneWidget,
      reason: '只有在线声音那一行带提示',
    );
    expect(find.text(t.audiobook_tts_voice_incomplete_status), findsOneWidget);

    await tester.tap(find.text('Cloud Nanami'));
    await tester.pumpAndSettle();
    final MiningTtsFallbackVoice? picked = await result;
    expect(picked, const MiningTtsFallbackVoice.preset('edge1'));

    await setMiningTtsFallbackVoice(prefs, picked!);
    expect(prefs.values[kMiningTtsFallbackVoicePref], 'preset:edge1');
    expect(
      miningTtsFallbackSummary(
        choice: miningTtsFallbackVoiceOf(prefs, contentLanguage: null),
        presets: services.store.loadPresets(),
        descriptorOf: (String id) => services.registry[id],
        systemEngineName: systemTtsEngineName(),
      ),
      contains(t.models_tts_fallback_online_notice),
    );
  });

  testWidgets('按语言选例句声音：声音能搜、按组折叠，「使用通用设置」不进分组', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(480, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final TtsServices services = TtsServices.of(_MemoryPrefs());
    await services.store.savePresets(<TtsVoicePreset>[
      for (int i = 0; i < 9; i++)
        TtsVoicePreset(
          id: 'v$i',
          providerId: EdgeTtsDescriptor.providerId,
          name: 'Voice $i',
          group: i == 8 ? 'Horimiya' : '',
          params: const <String, String>{
            EdgeTtsDescriptor.voiceKey: EdgeTtsDescriptor.defaultVoice,
          },
        ),
    ]);
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              host = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    final Future<MiningTtsFallbackVoice?> result =
        showMiningTtsFallbackVoicePicker(
          host,
          services,
          use: TtsVoiceUse.sentence,
          languageLabel: 'Japanese',
          current: const MiningTtsFallbackVoice.preset('v8'),
          onInherit: () async {},
        );
    await tester.pumpAndSettle();
    expect(find.text('Japanese'), findsOneWidget);
    // 当前声音所在的组展开，另一组折叠；固定项始终在。
    expect(find.text('Voice 8'), findsOneWidget);
    expect(find.text('Voice 0'), findsNothing);
    expect(find.text(t.models_tts_fallback_inherit), findsOneWidget);
    expect(find.text(t.models_tts_sentence_off), findsOneWidget);

    await tester.enterText(find.byType(EditableText), 'voice 3');
    await tester.pumpAndSettle();
    expect(find.text('Voice 8'), findsNothing);
    await tester.tap(find.text('Voice 3'));
    await tester.pumpAndSettle();
    expect(await result, const MiningTtsFallbackVoice.preset('v3'));
  });

  test('设置页副标题显示生效值：没设过时英语只显示系统语音，其它语言补一行查词不兜底', () {
    final _MemoryPrefs prefs = _MemoryPrefs();
    String summary(String? lookupLanguage) => ttsFallbackVoiceSettingSummary(
      prefs: prefs,
      lookupLanguage: lookupLanguage,
      presets: const <TtsVoicePreset>[],
      descriptorOf: (_) => null,
      systemEngineName: 'Engine',
    );
    final String system = '${t.audiobook_tts_provider_system} · Engine';

    expect(summary('en'), system);
    expect(
      summary('ja'),
      '$system\n${t.models_tts_fallback_lookup_default_off}',
    );
    expect(
      summary(null),
      '$system\n${t.models_tts_fallback_lookup_default_off}',
    );

    // 手动选过：两条链同一个值，不再补说明。
    prefs.values[kMiningTtsFallbackVoicePref] = 'system';
    expect(summary('ja'), system);
    prefs.values[kMiningTtsFallbackVoicePref] = 'none';
    expect(summary('en'), t.models_tts_fallback_off);
  });

  test('通用兜底声音一行只显示通用值，不显示当前查词语言的专用声音', () async {
    final _MemoryPrefs prefs = _MemoryPrefs();
    String summary() => ttsFallbackVoiceSettingSummary(
      prefs: prefs,
      lookupLanguage: 'ja',
      presets: const <TtsVoicePreset>[],
      descriptorOf: (_) => null,
      systemEngineName: 'Engine',
    );
    final String system = '${t.audiobook_tts_provider_system} · Engine';

    // 通用没设过、日语有专用声音：查词会出声，不再说「查词默认不兜底」。
    await setTtsLanguageVoice(prefs, 'ja', const MiningTtsFallbackVoice.none());
    expect(summary(), system);

    // 改通用值，副标题跟着变。
    await setMiningTtsFallbackVoice(prefs, const MiningTtsFallbackVoice.none());
    await setTtsLanguageVoice(
      prefs,
      'ja',
      const MiningTtsFallbackVoice.system(),
    );
    expect(summary(), t.models_tts_fallback_off);
  });
}
