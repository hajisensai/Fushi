import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/providers/custom_http_tts_provider.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';

/// 自定义 HTTP 的「服务模板」（反馈 HDSAffGm3O）：选一家服务后编辑页只剩 key 与声音；
/// 改回自己填写时把模板内容抄进输入框。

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

Finder _param(String key) =>
    find.byKey(ValueKey<String>('tts-voice-param-$key'));

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('选模板只剩 key 与声音；改回自己填写把内容抄进输入框', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(700, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final TtsServices services = TtsServices.of(_MemoryPrefs());
    await services.store.savePresets(<TtsVoicePreset>[
      const TtsVoicePreset(
        id: 'v',
        providerId: CustomHttpTtsDescriptor.providerId,
        name: 'v',
      ),
    ]);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: TtsVoiceSettingsPage(services: services, openPresetId: 'v'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    const List<String> manual = <String>[
      CustomHttpTtsDescriptor.endpointKey,
      CustomHttpTtsDescriptor.methodKey,
      CustomHttpTtsDescriptor.bodyKey,
      CustomHttpTtsDescriptor.headersKey,
      CustomHttpTtsDescriptor.responseKey,
      CustomHttpTtsDescriptor.responsePathKey,
    ];
    for (final String key in manual) {
      expect(_param(key), findsOneWidget, reason: key);
    }
    expect(_param(CustomHttpTtsDescriptor.voiceKey), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('tts-voice-online-notice')),
      findsNothing,
    );

    Future<void> pick(String label) async {
      await tester.tap(_param(CustomHttpTtsDescriptor.templateKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      // 有的外观要再点一次确定。
      final Finder ok = find.text(t.dialog_ok);
      if (ok.evaluate().isNotEmpty) {
        await tester.tap(ok.last);
        await tester.pumpAndSettle();
      }
    }

    await pick(kXiaomiMimoTtsTemplate.name);
    for (final String key in manual) {
      expect(_param(key), findsNothing, reason: key);
    }
    expect(_param(CustomHttpTtsDescriptor.apiKeyKey), findsOneWidget);
    expect(_param(CustomHttpTtsDescriptor.voiceKey), findsOneWidget);
    // 文字会发给在线服务：和在线引擎一样提示、一样归类。
    expect(find.text(t.audiobook_tts_category_online), findsWidgets);
    expect(find.text(t.audiobook_tts_category_external), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('tts-voice-online-notice')),
      findsOneWidget,
    );

    await pick(t.audiobook_tts_template_none);
    for (final String key in manual) {
      expect(_param(key), findsOneWidget, reason: key);
    }
    expect(
      find.descendant(
        of: _param(CustomHttpTtsDescriptor.endpointKey),
        matching: find.text(
          kXiaomiMimoTtsTemplate.params[CustomHttpTtsDescriptor.endpointKey]!,
        ),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  test('密钥被拒：有密钥可填的服务提示查密钥，没有密钥的免费接口不提', () {
    const TtsFailure denied = TtsFailure(TtsFailureCode.unauthorized);
    expect(
      ttsFailureText(denied, descriptor: const CustomHttpTtsDescriptor()),
      t.audiobook_tts_failure_unauthorized,
    );
    expect(
      ttsFailureText(denied, descriptor: const EdgeTtsDescriptor()),
      t.audiobook_tts_failure_server,
    );
  });
}
