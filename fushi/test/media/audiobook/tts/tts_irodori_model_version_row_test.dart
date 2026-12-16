import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/local/irodori_local_engine.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';

/// Irodori 声音的「模型版本」（PR #5077 审查意见 3、4）：指向本机托管服务时版本由那里
/// 所选的模型决定，这一行显示实际生效的版本、不能点，并说明原因；指向别的服务照常可改。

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

TtsVoicePreset _voice(String id, String endpoint) => TtsVoicePreset(
  id: id,
  providerId: IrodoriServerTtsDescriptor.providerId,
  name: id,
  params: <String, String>{
    IrodoriServerTtsDescriptor.endpointKey: endpoint,
    IrodoriServerTtsDescriptor.modelVersionKey: 'v4',
    IrodoriServerTtsDescriptor.voiceKey: 'alice',
  },
);

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('本机托管：显示实际版本、不可点、说明原因；远端：可改', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final _MemoryPrefs prefs = _MemoryPrefs()
      ..values[kIrodoriLocalPrefKey] = jsonEncode(<String, Object?>{
        'dir': 'irodori-test-install',
        'model': 'v5Small',
      });
    // 单例，一个测试文件只有一份。
    final TtsServices services = TtsServices.of(prefs);
    await services.store.savePresets(<TtsVoicePreset>[
      _voice('local', 'http://127.0.0.1:8088'),
      _voice('remote', 'http://192.168.1.2:8088'),
    ]);

    Future<AdaptiveSettingsRow> row(String id) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: TtsVoiceSettingsPage(
              key: ValueKey<String>(id),
              services: services,
              openPresetId: id,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      return tester.widget<AdaptiveSettingsRow>(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('tts-voice-param-model_version'),
          ),
          matching: find.byType(AdaptiveSettingsRow),
        ),
      );
    }

    final AdaptiveSettingsRow local = await row('local');
    expect(local.onTap, isNull);
    expect(local.subtitle, t.audiobook_tts_param_irodori_model_version_managed);
    expect((local.trailing! as Text).data, t.audiobook_tts_irodori_model_v5);

    final AdaptiveSettingsRow remote = await row('remote');
    expect(remote.onTap, isNotNull);
    expect(remote.subtitle, t.audiobook_tts_param_irodori_model_version_hint);
    expect((remote.trailing! as Text).data, t.audiobook_tts_irodori_model_v4);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, skip: !IrodoriLocalEngine.platformSupported);

  test('v4 声音连到 v5 服务端：试听与制作任务都提示把模型版本改成 v5', () {
    final String text = t.audiobook_tts_failure_irodori_server_needs_v5;
    expect(
      ttsFailureText(const TtsFailure(TtsFailureCode.irodoriServerNeedsV5)),
      text,
    );
    expect(ttsRenderFailureText('tts_irodoriServerNeedsV5', 'HTTP 400'), text);
  });
}
