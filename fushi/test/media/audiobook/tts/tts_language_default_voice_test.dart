// 拍板项 hBtBBvOZrs（反馈「游戏支持微软 tts，很多英文 vn 没有语音」）：开箱声音是
// 固定的一份日语微软 Edge 声音，「跟随朗读声音」这一层又不看内容语言，英文游戏的
// 台词被交给日语声音读。咬住：默认声音是内容语言的函数（使用中的读得了就用它 >
// 清单里同语言的可用声音 > 这门语言的内置微软 Edge 声音 > 仍用使用中的）、点名的
// 声音不受影响、台词播放器把这一局的内容语言带到合成、内置声音表的形状。
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/voicevox_tts_provider.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import 'package:fushi/src/lookup/gal_line_tts.dart';
import 'package:fushi/src/lookup/gal_line_tts_player.dart';
import 'package:fushi/src/media/audiobook/tts/system_tts_provider.dart';
import 'package:fushi/src/media/audiobook/tts/tts_language_default_voice.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

import '../../../helpers/memory_pref_store.dart';

TtsVoicePreset _edge(String id, String voice) => TtsVoicePreset(
  id: id,
  providerId: EdgeTtsDescriptor.providerId,
  name: id,
  params: <String, String>{EdgeTtsDescriptor.voiceKey: voice},
);

const TtsVoicePreset _system = TtsVoicePreset(
  id: 'sys',
  providerId: SystemTtsDescriptor.providerId,
  name: 'sys',
  params: <String, String>{},
);

String? _voiceOf(TtsVoicePreset? preset) =>
    preset?.params[EdgeTtsDescriptor.voiceKey];

void main() {
  final TtsVoicePreset nanami = _edge('ja', 'ja-JP-NanamiNeural');
  final TtsVoicePreset jenny = _edge('en', 'en-US-JennyNeural');

  TtsVoicePreset? pick(
    String? language, {
    required TtsVoicePreset? active,
    List<TtsVoicePreset>? presets,
    bool Function(TtsVoicePreset preset)? usable,
  }) => ttsDefaultPresetForLanguage(
    active: active,
    presets: presets ?? <TtsVoicePreset>[if (active != null) active],
    language: language,
    usable: usable ?? (_) => true,
  );

  group('ttsDefaultPresetForLanguage', () {
    test('使用中的声音读得了这门语言就用它（含地区 / script 写法不同）', () {
      expect(pick('ja', active: nanami), same(nanami));
      expect(pick('ja-JP', active: nanami), same(nanami));
      expect(pick('en-GB', active: jenny), same(jenny));
      expect(
        pick('zh-Hant', active: _edge('zh', 'zh-CN-XiaoxiaoNeural'))?.id,
        'zh',
      );
    });

    test('内容语言认不出时不换声音', () {
      expect(pick(null, active: nanami), same(nanami));
      expect(pick('', active: nanami), same(nanami));
      expect(pick('und', active: nanami), same(nanami));
    });

    test('看不出语言的声音（系统语音按文字自动挑、日语专用引擎）一律不替用户换', () {
      expect(pick('en', active: _system), same(_system));
      const TtsVoicePreset voicevox = TtsVoicePreset(
        id: 'vv',
        providerId: VoicevoxTtsDescriptor.providerId,
        name: 'vv',
        params: <String, String>{},
      );
      expect(pick('en', active: voicevox), same(voicevox));
    });

    test('日语声音遇到英文内容：没配英文声音时用内置微软 Edge 英文声音', () {
      final TtsVoicePreset? picked = pick('en', active: nanami);
      expect(picked?.providerId, EdgeTtsDescriptor.providerId);
      expect(_voiceOf(picked), 'en-US-AriaNeural');
      expect(picked?.id, '${kTtsBuiltinEdgePresetIdPrefix}en');
      expect(picked?.name, 'Microsoft Edge · Aria');
    });

    test('清单里有同语言的可用声音时优先用它，不可用的跳过', () {
      final List<TtsVoicePreset> presets = <TtsVoicePreset>[
        nanami,
        _edge('broken', 'en-US-GuyNeural'),
        jenny,
      ];
      expect(
        pick(
          'en',
          active: nanami,
          presets: presets,
          usable: (TtsVoicePreset p) => p.id != 'broken',
        ),
        same(jenny),
      );
      expect(
        _voiceOf(
          pick('en', active: nanami, presets: presets, usable: (_) => false),
        ),
        'en-US-AriaNeural',
      );
    });

    test('这门语言没有内置声音时仍用使用中的声音', () {
      expect(pick('la', active: nanami), same(nanami));
    });

    test('用户删光了声音：不把声音塞回来', () {
      expect(pick('en', active: null, presets: <TtsVoicePreset>[]), isNull);
    });

    test('中文按 script 取内置声音，粤语单列', () {
      expect(_voiceOf(pick('zh-CN', active: nanami)), 'zh-CN-XiaoxiaoNeural');
      expect(_voiceOf(pick('zh-Hans', active: nanami)), 'zh-CN-XiaoxiaoNeural');
      expect(
        _voiceOf(pick('zh-Hant-TW', active: nanami)),
        'zh-TW-HsiaoChenNeural',
      );
      expect(_voiceOf(pick('yue', active: nanami)), 'zh-HK-HiuGaaiNeural');
    });
  });

  test('内置声音表：键是归一后的语言键，值是带地区前缀的 Edge 声音，日语 = 开箱默认', () {
    expect(
      EdgeTtsDescriptor.defaultVoicesByLanguage['ja'],
      EdgeTtsDescriptor.defaultVoice,
    );
    final RegExp voice = RegExp(r'^[a-z]{2,3}-[A-Z]{2}-[A-Za-z]+Neural$');
    for (final MapEntry<String, String> e
        in EdgeTtsDescriptor.defaultVoicesByLanguage.entries) {
      expect(voice.hasMatch(e.value), isTrue, reason: '${e.key}: ${e.value}');
      final TtsVoicePreset? builtin = ttsBuiltinEdgePresetFor(e.key);
      expect(_voiceOf(builtin), e.value, reason: e.key);
      expect(builtin?.id, '$kTtsBuiltinEdgePresetIdPrefix${e.key}');
    }
    expect(EdgeTtsDescriptor.defaultVoiceForLanguage(''), isNull);
    expect(EdgeTtsDescriptor.defaultVoiceForLanguage('la'), isNull);
  });

  group('台词朗读接线', () {
    test('没点名声音时按这一局的内容语言解析；点名的声音原样用', () async {
      final MemoryPrefStore prefs = MemoryPrefStore();
      final TtsServices services = TtsServices.of(prefs);
      await services.seedBuiltinVoiceIfUnset();
      // 开箱：清单里只有日语的微软 Edge。
      final ({TtsVoicePreset preset, TtsProviderDescriptor descriptor}) ja =
          resolveGalLineTtsVoice(services, null, 'ja');
      expect(ja.preset.id, 'builtin_edge');
      final ({TtsVoicePreset preset, TtsProviderDescriptor descriptor}) en =
          resolveGalLineTtsVoice(services, null, 'en');
      expect(en.descriptor.id, EdgeTtsDescriptor.providerId);
      expect(_voiceOf(en.preset), 'en-US-AriaNeural');
      // 两种声音的缓存身份不同（不会把日语声音合的音频当英文声音的用）。
      expect(
        en.descriptor.audioIdentity(en.preset),
        isNot(ja.descriptor.audioIdentity(ja.preset)),
      );
      expect(
        galLineTtsMaxInputLength(services, null, 'en'),
        const EdgeTtsDescriptor().capabilities.maxInputLength,
      );
      // 点名了日语声音（按游戏 / 按语言 / 规则 / 全局默认）：英文游戏也照用。
      expect(
        resolveGalLineTtsVoice(services, 'builtin_edge', 'en').preset.id,
        'builtin_edge',
      );
      expect(
        () => resolveGalLineTtsVoice(services, 'gone', 'en'),
        throwsA(isA<GalLineTtsUnavailable>()),
      );
    });

    test('播放器把内容语言带到合成；等配对时的预合成按语言复用', () async {
      final List<({String text, String? presetId, String? language})>
      synthesized = <({String text, String? presetId, String? language})>[];
      GalLineTtsVoiceContext context = const GalLineTtsVoiceContext(
        language: 'en',
      );
      final Map<String, Completer<bool>> playbacks =
          <String, Completer<bool>>{};
      final GalLineTtsPlayer player = GalLineTtsPlayer(
        settings: () => const GalLineTtsSettings(
          autoPlayEnabled: true,
          autoPlay: GalLineTtsAutoPlay.unvoicedOnly,
        ),
        voiceContext: () => context,
        synthesize:
            (
              String text, {
              required String? presetId,
              required String? language,
              required TtsCancelToken cancel,
            }) async {
              synthesized.add((
                text: text,
                presetId: presetId,
                language: language,
              ));
              return '/tts/$text';
            },
        playToEnd: (String path, double volume, double speed) =>
            (playbacks[path] = Completer<bool>()).future,
        stopPlayback: () async {},
        maxInputLength: (String? presetId, String? language) => 140,
      );
      addTearDown(player.dispose);

      TexthookerLineEntry line(TexthookerLineAudioStatus status) =>
          TexthookerLineEntry(
            id: '1',
            text: 'It was raining.',
            source: TexthookerLineSource.engineHook,
            receivedAt: DateTime(2026, 12, 14),
            audioStatus: status,
          );

      // 配对未落定：预合成，带着内容语言。
      player.onLatestLine(line(TexthookerLineAudioStatus.pending));
      await pumpEventQueue();
      expect(synthesized, <({String text, String? presetId, String? language})>[
        (text: 'It was raining.', presetId: null, language: 'en'),
      ]);
      // 落定为无配音：语言没变，复用预合成、不重合成。
      player.onLatestLine(line(TexthookerLineAudioStatus.missing));
      await pumpEventQueue();
      expect(synthesized, hasLength(1));
      expect(playbacks.keys, <String>['/tts/It was raining.']);

      // 换了一局日语游戏：下一句带新的内容语言。
      context = const GalLineTtsVoiceContext(language: 'ja');
      player.onLatestLine(
        TexthookerLineEntry(
          id: '2',
          text: '雨だった。',
          source: TexthookerLineSource.engineHook,
          receivedAt: DateTime(2026, 12, 14),
          audioStatus: TexthookerLineAudioStatus.missing,
        ),
      );
      await pumpEventQueue();
      expect(synthesized.last, (text: '雨だった。', presetId: null, language: 'ja'));
    });
  });
}
