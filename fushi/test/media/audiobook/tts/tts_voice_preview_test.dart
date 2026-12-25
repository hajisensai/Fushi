import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_preview.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

/// BUG-6831：试听时播放器打不开文件，界面却说「语音服务返回的音频无效」，日志里也
/// 什么都没有，把排查引向了合成引擎。

class _MemoryPrefs implements PrefStore {
  @override
  dynamic getPref(String key, {dynamic defaultValue}) => defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async {}
}

/// 声音可用，但本机这一侧（缓存 / 播放器）出错。
class _BrokenLocalServices extends Fake implements TtsServices {
  final TtsServices _real = TtsServices.of(_MemoryPrefs());

  @override
  TtsProviderDescriptor? productionDescriptor(String providerId) =>
      _real.productionDescriptor(providerId);

  @override
  Future<TtsAudioCache> cache() async =>
      throw const FormatException('player cannot open this file');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  test('本机打不开音频：不怪语音服务，真实原因进日志', () async {
    final TtsVoicePreview preview = TtsVoicePreview();
    addTearDown(preview.dispose);
    final List<String> errors = <String>[];
    await preview.play(
      id: 'v',
      preset: const TtsVoicePreset(
        id: 'v',
        providerId: EdgeTtsDescriptor.providerId,
        name: 'V',
        params: <String, String>{
          EdgeTtsDescriptor.voiceKey: EdgeTtsDescriptor.defaultVoice,
        },
      ),
      services: _BrokenLocalServices(),
      text: 'テスト',
      onError: errors.add,
    );
    expect(errors, <String>[t.audiobook_studio_failure_internal]);
    expect(errors.single, isNot(t.audiobook_tts_failure_bad_response));
    final ErrorLogEntry logged = ErrorLogService.instance.entries.lastWhere(
      (ErrorLogEntry e) => e.source == 'TtsVoicePreview.play',
    );
    expect(logged.error, contains('player cannot open this file'));
  });
}
