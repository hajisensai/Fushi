import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_removal.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/providers/unsloth_studio_tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;

void main() {
  test('试听候选声音使用与选中相同的快照，不动当前预设与凭据', () {
    const UnslothStudioTtsDescriptor descriptor = UnslothStudioTtsDescriptor();
    const TtsVoicePreset original = TtsVoicePreset(
      id: 'draft',
      providerId: 'unsloth',
      name: 'Original',
      params: <String, String>{UnslothStudioTtsDescriptor.voiceKey: 'old'},
      secrets: <String, String>{'token': 'unchanged'},
    );
    final TtsVoicePreset sample = ttsPickedVoicePreset(
      preset: original,
      descriptor: descriptor,
      key: UnslothStudioTtsDescriptor.voiceKey,
      current: 'old',
      option: const TtsVoice(
        id: 'new',
        displayName: 'New',
        locale: 'ja',
        attributes: <String, String>{
          UnslothStudioTtsDescriptor.transcriptAttribute: '今日はいい天気。',
        },
      ),
    );
    expect(sample.param(UnslothStudioTtsDescriptor.voiceKey), 'new');
    expect(
      sample.param(UnslothStudioTtsDescriptor.voiceTranscriptKey),
      '今日はいい天気。',
    );
    expect(sample.param(UnslothStudioTtsDescriptor.voiceLanguageKey), 'ja');
    expect(sample.secrets, original.secrets);
    expect(original.params, <String, String>{
      UnslothStudioTtsDescriptor.voiceKey: 'old',
    });
  });

  group('ttsVoiceForPickedId', () {
    const List<TtsVoice> listed = <TtsVoice>[
      TtsVoice(id: 'roger', displayName: 'Roger', locale: 'en'),
    ];

    test('列表里有的 id 用列表那项（带显示名 / 语言）', () {
      final TtsVoice v = ttsVoiceForPickedId(listed, 'roger');
      expect(v.displayName, 'Roger');
      expect(v.locale, 'en');
    });

    test('手填、列表里没有的 id（Fish Audio 公共库声音）只有 id 本身', () {
      final TtsVoice v = ttsVoiceForPickedId(
        listed,
        '2e65f0bfcdb04895a97a825fdc8546f6',
      );
      expect(v.id, '2e65f0bfcdb04895a97a825fdc8546f6');
      expect(v.displayName, v.id);
      expect(v.locale, isEmpty);
    });

    test('列表为空也能用手填的 id', () {
      expect(ttsVoiceForPickedId(const <TtsVoice>[], 'x').id, 'x');
    });
  });

  group('ttsApplyPickedOptionParams', () {
    test('选 Unsloth Studio 声音时把文字稿 / 参考语言快照进预设，清空时一起删', () {
      const UnslothStudioTtsDescriptor d = UnslothStudioTtsDescriptor();
      const TtsVoice option = TtsVoice(
        id: 'v1',
        displayName: 'narrator',
        locale: 'ja',
        attributes: <String, String>{
          UnslothStudioTtsDescriptor.transcriptAttribute: '今日はいい天気。',
        },
      );
      final Map<String, String> params = <String, String>{'model': 'cosy'};
      ttsApplyPickedOptionParams(
        params,
        d.paramsForPickedOption(UnslothStudioTtsDescriptor.voiceKey, option),
      );
      expect(params, <String, String>{
        'model': 'cosy',
        UnslothStudioTtsDescriptor.voiceTranscriptKey: '今日はいい天気。',
        UnslothStudioTtsDescriptor.voiceLanguageKey: 'ja',
      });
      ttsApplyPickedOptionParams(
        params,
        d.paramsForPickedOption(UnslothStudioTtsDescriptor.voiceKey, null),
      );
      expect(params, <String, String>{'model': 'cosy'});
    });

    test('默认引擎不写额外参数', () {
      final Map<String, String> params = <String, String>{'voice': 'a'};
      ttsApplyPickedOptionParams(
        params,
        const GptSovitsTtsDescriptor().paramsForPickedOption(
          'voice',
          const TtsVoice(id: 'b', displayName: 'b', locale: ''),
        ),
      );
      expect(params, <String, String>{'voice': 'a'});
    });
  });

  group('ttsEndpointIsLoopback', () {
    test('本机地址可以在本机选参考音频', () {
      expect(ttsEndpointIsLoopback('http://127.0.0.1:9880'), isTrue);
      expect(ttsEndpointIsLoopback('http://localhost:9880/tts'), isTrue);
      expect(ttsEndpointIsLoopback('http://[::1]:9880'), isTrue);
      expect(ttsEndpointIsLoopback(' http://127.0.0.2:1 '), isTrue);
    });

    test('局域网 / 远端服务看不到本机文件', () {
      expect(ttsEndpointIsLoopback('http://192.168.1.10:9880'), isFalse);
      expect(ttsEndpointIsLoopback('https://tts.example.com'), isFalse);
      expect(ttsEndpointIsLoopback(''), isFalse);
    });
  });

  group('ttsPromptTextFromFileName', () {
    test('文件名是台词时拿来预填', () {
      expect(
        ttsPromptTextFromFileName(r'C:\voices\こんにちは、今日もいい天気.wav'),
        'こんにちは、今日もいい天気',
      );
      expect(ttsPromptTextFromFileName('/v/【開心】ありがとうございます.mp3'), 'ありがとうございます');
      expect(ttsPromptTextFromFileName('/v/001_おはよう.wav'), 'おはよう');
      expect(ttsPromptTextFromFileName('/v/[happy]大丈夫.flac'), '大丈夫');
    });

    test('无意义的文件名不预填', () {
      expect(ttsPromptTextFromFileName('/v/ref.wav'), isNull);
      expect(ttsPromptTextFromFileName('/v/001_.wav'), isNull);
      expect(ttsPromptTextFromFileName('/v/sample_02.wav'), isNull);
    });
  });

  group('ttsOrphanedReferenceAudio', () {
    final String refDir = p.join('data', kTtsReferenceAudioDirName);
    TtsVoicePreset voice(String id, String refAudio) => TtsVoicePreset(
      id: id,
      providerId: GptSovitsTtsDescriptor.providerId,
      name: id,
      params: <String, String>{GptSovitsTtsDescriptor.refAudioKey: refAudio},
    );

    test('app 复制进来的、没人再用的副本随声音删除', () {
      final String copied = p.join(refDir, '1_ref.wav');
      expect(
        ttsOrphanedReferenceAudio(
          removed: voice('a', copied),
          remaining: <TtsVoicePreset>[voice('b', p.join(refDir, '2_x.wav'))],
          referenceDir: refDir,
        ),
        copied,
      );
    });

    test('别的声音还在用、或是用户手填的外部路径：不删', () {
      final String copied = p.join(refDir, '1_ref.wav');
      expect(
        ttsOrphanedReferenceAudio(
          removed: voice('a', copied),
          remaining: <TtsVoicePreset>[voice('b', copied)],
          referenceDir: refDir,
        ),
        isNull,
      );
      expect(
        ttsOrphanedReferenceAudio(
          removed: voice('a', p.join('voices', 'mine.wav')),
          remaining: const <TtsVoicePreset>[],
          referenceDir: refDir,
        ),
        isNull,
      );
      expect(
        ttsOrphanedReferenceAudio(
          removed: voice('a', ''),
          remaining: const <TtsVoicePreset>[],
          referenceDir: refDir,
        ),
        isNull,
      );
    });
  });
}
