import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/providers/azure_tts_provider.dart';
import 'package:fushi_engine/tts/providers/edge_tts_provider.dart';
import 'package:fushi_engine/tts/providers/google_cloud_tts_provider.dart';
import 'package:fushi_engine/tts/providers/openai_compatible_tts_provider.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:test/test.dart';

import 'tts_test_helpers.dart';

/// 逐句语气进入四个在线 / 兼容引擎：OpenAI 兼容（instructions + speed）、Azure
/// （express-as + prosody）、Edge（prosody）、Google Cloud（audioConfig）。
void main() {
  const TtsDirection sadStrong = TtsDirection(
    emotion: CastEmotion.sadness,
    intensity: 80,
    tone: 'おずおずと',
  );

  group('Edge', () {
    test('empty direction: SSML unchanged', () {
      expect(
        edgeTtsSsml(
          voice: 'ja-JP-NanamiNeural',
          text: 'a&b',
          direction: TtsDirection.none,
        ),
        "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' "
        "xml:lang='en-US'><voice name='ja-JP-NanamiNeural'>"
        "<prosody pitch='+0Hz' rate='+0%' volume='+0%'>"
        'a&amp;b</prosody></voice></speak>',
      );
    });

    test('declares only rate / pitch / volume; emotion folds', () {
      final EdgeTtsProvider p = EdgeTtsProvider(
        voice: 'ja-JP-NanamiNeural',
        host: const TtsHost(),
      );
      final TtsDirectionSupport s = p.directionSupport;
      expect(
        (s.emotion, s.tone, s.rate, s.pitch, s.volume),
        (false, false, true, true, true),
      );
      final TtsDirection d = effectiveTtsDirection(s, sadStrong);
      expect(d.emotion, isNull);
      expect(d.tone, isNull);
      // 悲伤强度 80：-0.096 语速、-1.2 半音、-1.6 dB。
      expect(microsoftProsodyOf(d), (
        rate: '-10%',
        pitch: '-7%',
        volume: '-17%',
      ));
    });

    test('prosody mapping: percent conversions and clamps', () {
      expect(
        microsoftProsodyOf(
          const TtsDirection(
            rateOffset: 0.12,
            pitchOffset: 2,
            volumeOffset: -6,
          ),
        ),
        (rate: '+12%', pitch: '+12%', volume: '-50%'),
      );
      // 只有语速：音高沿用 +0Hz，音量 +0%。
      expect(microsoftProsodyOf(const TtsDirection(rateOffset: -0.5)), (
        rate: '-50%',
        pitch: '+0Hz',
        volume: '+0%',
      ));
      // 音高夹到 0.5..1.5 倍。
      expect(
        microsoftProsodyOf(const TtsDirection(pitchOffset: 12))!.pitch,
        '+50%',
      );
      expect(
        microsoftProsodyOf(const TtsDirection(pitchOffset: -12))!.pitch,
        '-50%',
      );
      expect(microsoftProsodyOf(TtsDirection.none), isNull);
      expect(
        edgeTtsSsml(
          voice: 'v',
          text: 't',
          direction: const TtsDirection(rateOffset: 0.2),
        ),
        contains("<prosody pitch='+0Hz' rate='+20%' volume='+0%'>t</prosody>"),
      );
    });
  });

  group('Azure', () {
    test('empty direction: SSML unchanged', () {
      expect(
        azureTtsSsml(
          voice: 'ja-JP-NanamiNeural',
          text: '<x>',
          direction: TtsDirection.none,
          voiceStyles: const <String>{'cheerful'},
        ),
        "<speak version='1.0' xml:lang='ja-JP'>"
        "<voice name='ja-JP-NanamiNeural'>&lt;x&gt;</voice></speak>",
      );
    });

    test('emotion with a matching style: express-as + styledegree', () {
      final String ssml = azureTtsSsml(
        voice: 'ja-JP-NanamiNeural',
        text: 'やった',
        direction: const TtsDirection(
          emotion: CastEmotion.joy,
          intensity: 75,
          rateOffset: 0.1,
        ),
        voiceStyles: const <String>{'chat', 'cheerful', 'customerservice'},
      );
      expect(
        ssml,
        "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' "
        "xmlns:mstts='https://www.w3.org/2001/mstts' xml:lang='ja-JP'>"
        "<voice name='ja-JP-NanamiNeural'>"
        "<mstts:express-as style='cheerful' styledegree='1.5'>"
        "<prosody rate='+10%' pitch='+0Hz' volume='+0%'>やった</prosody>"
        '</mstts:express-as></voice></speak>',
      );
    });

    test('medium intensity omits styledegree; degree clamps', () {
      expect(
        azureTtsSsml(
          voice: 'zh-CN-XiaoxiaoNeural',
          text: 't',
          direction: const TtsDirection(emotion: CastEmotion.sadness),
          voiceStyles: const <String>{'sad'},
        ),
        contains("<mstts:express-as style='sad'>t</mstts:express-as>"),
      );
      expect(azureStyleDegree(0), 0.01);
      expect(azureStyleDegree(100), 2.0);
      expect(azureStyleDegree(25), 0.5);
    });

    test('voice without a matching style: never sends it, folds instead', () {
      final String ssml = azureTtsSsml(
        voice: 'ja-JP-KeitaNeural',
        text: 't',
        direction: const TtsDirection(
          emotion: CastEmotion.sadness,
          intensity: 100,
        ),
        voiceStyles: const <String>{'cheerful'},
      );
      expect(ssml, isNot(contains('express-as')));
      // 悲伤强度 100：-12% 语速、-1.5 半音（≈ -8%）、-2 dB（≈ -21%）。
      expect(
        ssml,
        contains("<prosody rate='-12%' pitch='-8%' volume='-21%'>t</prosody>"),
      );
      // 惊讶 / 紧张没有对应风格，一律折算。
      expect(
        azureStyleFor(CastEmotion.surprise, const <String>{'excited'}),
        isNull,
      );
      expect(
        azureStyleFor(CastEmotion.tenderness, const <String>{'gentle'}),
        'gentle',
      );
    });

    test('StyleList is read for the configured voice only', () {
      final Object raw = <Object?>[
        <String, Object?>{
          'ShortName': 'ja-JP-NanamiNeural',
          'Locale': 'ja-JP',
          'StyleList': <Object?>['chat', 'cheerful', 'customerservice'],
        },
        <String, Object?>{'ShortName': 'ja-JP-KeitaNeural', 'Locale': 'ja-JP'},
      ];
      expect(parseMicrosoftVoiceStyles(raw, 'ja-JP-NanamiNeural'), <String>{
        'chat',
        'cheerful',
        'customerservice',
      });
      expect(parseMicrosoftVoiceStyles(raw, 'ja-JP-KeitaNeural'), isEmpty);
      expect(parseMicrosoftVoiceStyles(null, 'x'), isEmpty);
    });

    test('declares native emotion and prosody, no tone', () {
      final AzureTtsProvider p = AzureTtsProvider(
        region: 'japaneast',
        apiKey: 'k',
        voice: 'ja-JP-NanamiNeural',
        host: const TtsHost(),
      );
      final TtsDirectionSupport s = p.directionSupport;
      expect(
        (s.emotion, s.tone, s.rate, s.pitch, s.volume),
        (true, false, true, true, true),
      );
      final TtsDirection d = effectiveTtsDirection(s, sadStrong);
      expect(d.emotion, CastEmotion.sadness);
      expect(d.intensity, 80);
      expect(d.tone, isNull);
      expect(d.rateOffset, isNull);
    });
  });

  group('Google Cloud', () {
    test('empty direction: request body unchanged', () {
      expect(
        googleCloudSynthesizeRequest(
          text: 't',
          voice: 'ja-JP-Neural2-B',
          direction: TtsDirection.none,
        ),
        <String, Object?>{
          'input': <String, Object?>{'text': 't'},
          'voice': <String, Object?>{
            'languageCode': 'ja-JP',
            'name': 'ja-JP-Neural2-B',
          },
          'audioConfig': <String, Object?>{
            'audioEncoding': 'LINEAR16',
            'sampleRateHertz': 24000,
          },
        },
      );
    });

    test('prosody mapping and legal-range clamps', () {
      final Map<String, Object?> body = googleCloudSynthesizeRequest(
        text: 't',
        voice: 'ja-JP-Neural2-B',
        direction: const TtsDirection(
          rateOffset: -0.12,
          pitchOffset: -1.5,
          volumeOffset: 12,
        ),
      );
      expect(body['audioConfig'], <String, Object?>{
        'audioEncoding': 'LINEAR16',
        'sampleRateHertz': 24000,
        'speakingRate': 0.88,
        'pitch': -1.5,
        'volumeGainDb': 10.0,
      });
      final Map<String, Object?> fast = googleCloudSynthesizeRequest(
        text: 't',
        voice: 'v',
        direction: const TtsDirection(rateOffset: 1.0),
      );
      expect(
        (fast['audioConfig']! as Map<String, Object?>)['speakingRate'],
        2.0,
      );
    });

    test('support depends on voice family; emotion folds', () {
      final TtsDirectionSupport classic = googleCloudDirectionSupport(
        'ja-JP-Wavenet-A',
      );
      expect(
        (classic.emotion, classic.rate, classic.pitch, classic.volume),
        (false, true, true, true),
      );
      final TtsDirectionSupport chirp = googleCloudDirectionSupport(
        'ja-JP-Chirp3-HD-Aoede',
      );
      expect((chirp.rate, chirp.pitch, chirp.volume), (true, false, false));
      final TtsDirection folded = effectiveTtsDirection(chirp, sadStrong);
      expect(folded.emotion, isNull);
      expect(folded.pitchOffset, isNull);
      expect(folded.rateOffset, closeTo(-0.096, 1e-9));
      final GoogleCloudTtsProvider p = GoogleCloudTtsProvider(
        apiKey: 'k',
        voice: 'ja-JP-Neural2-B',
        host: const TtsHost(),
      );
      expect(p.directionSupport.pitch, isTrue);
    });
  });

  group('OpenAI compatible', () {
    test('empty direction: request body unchanged', () {
      expect(
        openAiCompatibleSpeechRequest(text: 't', voice: ' v ', model: 'm'),
        <String, Object?>{
          'model': 'm',
          'input': 't',
          'voice': 'v',
          'response_format': 'wav',
        },
      );
    });

    test('instructions from emotion + tone, speed from rate', () {
      expect(
        openAiCompatibleSpeechRequest(
          text: 't',
          voice: 'v',
          model: 'gpt-4o-mini-tts',
          direction: const TtsDirection(
            emotion: CastEmotion.sadness,
            intensity: 80,
            tone: 'おずおずと',
            rateOffset: -0.1,
          ),
        ),
        <String, Object?>{
          'model': 'gpt-4o-mini-tts',
          'input': 't',
          'voice': 'v',
          'response_format': 'wav',
          'instructions': '感情：悲しげ（強く）。話し方：おずおずと。',
          'speed': 0.9,
        },
      );
    });

    late HttpServer server;
    late Directory tmp;
    late List<Map<String, Object?>> bodies;
    late bool rejectInstructions;
    late int probeDelayMs;
    setUp(() async {
      OpenAiCompatibleTtsProvider.resetInstructionsSupportCache();
      bodies = <Map<String, Object?>>[];
      rejectInstructions = false;
      probeDelayMs = 0;
      tmp = await Directory.systemTemp.createTemp('openai_tone_test');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        final String text = await utf8.decodeStream(req);
        Map<String, Object?>? json;
        if (text.isNotEmpty) {
          json = jsonDecode(text) as Map<String, Object?>;
          bodies.add(json);
        }
        if (probeDelayMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: probeDelayMs));
        }
        if (rejectInstructions &&
            json != null &&
            json.containsKey('instructions')) {
          req.response.statusCode = 400;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            '{"error":{"message":"instructions are not supported",'
            '"type":"invalid_request_error","param":"instructions",'
            '"code":"unsupported_parameter"}}',
          );
        } else {
          req.response.add(buildWav(dataBytes: 320));
        }
        await req.response.close();
      });
    });
    tearDown(() async {
      OpenAiCompatibleTtsProvider.resetInstructionsSupportCache();
      await server.close(force: true);
      await tmp.delete(recursive: true);
    });

    TtsProvider make({
      String? delivery,
      String voice = 'coral',
      String model = 'gpt-4o-mini-tts',
    }) => const OpenAiCompatibleTtsDescriptor().create(
      TtsVoicePreset(
        id: 'p-$voice',
        providerId: OpenAiCompatibleTtsDescriptor.providerId,
        name: 'p-$voice',
        params: <String, String>{
          OpenAiCompatibleTtsDescriptor.endpointKey:
              'http://127.0.0.1:${server.port}',
          OpenAiCompatibleTtsDescriptor.modelKey: model,
          OpenAiCompatibleTtsDescriptor.voiceKey: voice,
          if (delivery != null)
            OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey: delivery,
        },
      ),
      const TtsHost(),
    );

    Future<void> speak(
      TtsProvider p,
      TtsDirection wanted, {
      String file = 'a.wav',
    }) => synthesizeWithDirection(
      p,
      't',
      outputPath: '${tmp.path}${Platform.pathSeparator}$file',
      cancel: TtsCancelToken(),
      direction: effectiveTtsDirection(ttsDirectionSupportOf(p), wanted),
    );

    test('default (auto): instructions sent when server accepts it', () async {
      final TtsProvider p = make();
      final TtsDirectionSupport s = ttsDirectionSupportOf(p);
      expect(
        (s.emotion, s.tone, s.rate, s.pitch, s.volume),
        (true, true, true, false, false),
      );
      await speak(p, sadStrong);
      await speak(p, TtsDirection.none);
      await p.dispose();
      expect(bodies.first['instructions'], '感情：悲しげ（強く）。話し方：おずおずと。');
      expect(bodies.first.containsKey('speed'), isFalse);
      expect(bodies.last.keys, <String>[
        'model',
        'input',
        'voice',
        'response_format',
      ]);
    });

    test('switched off: no instructions, emotion folds into speed', () async {
      final TtsProvider p = make(
        delivery: OpenAiCompatibleTtsDescriptor.deliveryOff,
      );
      final TtsDirectionSupport s = ttsDirectionSupportOf(p);
      expect((s.emotion, s.tone, s.rate), (false, false, true));
      await speak(p, sadStrong);
      await p.dispose();
      expect(bodies.single.containsKey('instructions'), isFalse);
      // 悲伤强度 80 → 语速 -0.096 → speed 0.9。
      expect(bodies.single['speed'], 0.9);
    });

    test('switch does not enter the audio identity', () {
      TtsVoicePreset preset(String v) => TtsVoicePreset(
        id: 'p',
        providerId: OpenAiCompatibleTtsDescriptor.providerId,
        name: 'p',
        params: <String, String>{
          OpenAiCompatibleTtsDescriptor.voiceKey: 'coral',
          OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey: v,
        },
      );
      const OpenAiCompatibleTtsDescriptor d = OpenAiCompatibleTtsDescriptor();
      expect(
        d.audioIdentity(preset(OpenAiCompatibleTtsDescriptor.deliveryAuto)),
        d.audioIdentity(preset(OpenAiCompatibleTtsDescriptor.deliveryOn)),
      );
      expect(
        d.audioIdentity(preset(OpenAiCompatibleTtsDescriptor.deliveryOn)),
        d.audioIdentity(preset(OpenAiCompatibleTtsDescriptor.deliveryOff)),
      );
    });

    test(
      'auto + probeTtsDirectionSupport: probes once, folds speed, shares capability',
      () async {
        rejectInstructions = true;
        final TtsProvider p1 = make(voice: 'coral');
        final TtsProvider p2 = make(voice: 'nova');

        final bool changed = await probeTtsDirectionSupport(
          p1,
          cancel: TtsCancelToken(),
        );
        expect(changed, isTrue);
        expect(bodies, hasLength(1));
        expect(bodies.single.containsKey('instructions'), isTrue);

        final TtsDirectionSupport s1 = ttsDirectionSupportOf(p1);
        final TtsDirectionSupport s2 = ttsDirectionSupportOf(p2);
        expect((s1.emotion, s1.tone, s1.rate), (false, false, true));
        expect((s2.emotion, s2.tone, s2.rate), (false, false, true));

        // 第二个实例共享端点能力：探测不再发 HTTP 请求，且生效参数与缓存键一致。
        final bool changed2 = await probeTtsDirectionSupport(
          p2,
          cancel: TtsCancelToken(),
        );
        expect(changed2, isFalse);
        expect(bodies, hasLength(1));
        expect(
          effectiveTtsDirection(s1, sadStrong).cacheIdentity,
          effectiveTtsDirection(s2, sadStrong).cacheIdentity,
        );

        await speak(p1, sadStrong, file: 's1.wav');
        await speak(p2, sadStrong, file: 's2.wav');
        await p1.dispose();
        await p2.dispose();
        expect(bodies, hasLength(3));
        for (final Map<String, Object?> body in bodies.skip(1)) {
          expect(body.containsKey('instructions'), isFalse);
          expect(body['speed'], 0.9);
        }
      },
    );

    test(
      'concurrent probeDirectionSupport calls deduplicate to one probe',
      () async {
        rejectInstructions = true;
        probeDelayMs = 40;
        final TtsProvider p1 = make(voice: 'coral');
        final TtsProvider p2 = make(voice: 'nova');

        await Future.wait(<Future<bool>>[
          probeTtsDirectionSupport(p1, cancel: TtsCancelToken()),
          probeTtsDirectionSupport(p2, cancel: TtsCancelToken()),
        ]);
        expect(bodies, hasLength(1));
        expect(ttsDirectionSupportOf(p1).emotion, isFalse);
        expect(ttsDirectionSupportOf(p2).emotion, isFalse);
        await p1.dispose();
        await p2.dispose();
      },
    );

    test(
      'auto without pre-probe: runtime fallback catches 400 and remembers',
      () async {
        rejectInstructions = true;
        final TtsProvider p = make();

        await speak(p, sadStrong, file: 'r1.wav');
        expect(bodies, hasLength(2));
        expect(bodies[0].containsKey('instructions'), isTrue);
        expect(bodies[1].containsKey('instructions'), isFalse);
        expect(bodies[1]['speed'], 0.9);
        expect(ttsDirectionSupportOf(p).emotion, isFalse);

        await speak(p, sadStrong, file: 'r2.wav');
        await p.dispose();
        expect(bodies, hasLength(3));
        expect(bodies[2].containsKey('instructions'), isFalse);
        expect(bodies[2]['speed'], 0.9);
      },
    );

    test(
      'explicit on: throws unsupportedParameter without falling back',
      () async {
        rejectInstructions = true;
        final TtsProvider p = make(
          delivery: OpenAiCompatibleTtsDescriptor.deliveryOn,
        );
        await expectLater(
          speak(p, sadStrong),
          throwsA(
            isA<TtsFailure>()
                .having(
                  (TtsFailure f) => f.code,
                  'code',
                  TtsFailureCode.unsupportedParameter,
                )
                .having((TtsFailure f) => f.param, 'param', 'instructions'),
          ),
        );
        await p.dispose();
        expect(bodies, hasLength(1));
      },
    );

    test(
      '5-concurrency pool synthesis against VPTTS 400 succeeds with 0 failures',
      () async {
        rejectInstructions = true;
        final TtsProvider probed = make();
        await probeTtsDirectionSupport(probed, cancel: TtsCancelToken());
        Future<void> runPool(TtsProvider p, String prefix) async {
          int next = 0;
          Future<void> worker() async {
            while (next < 10) {
              final int id = next++;
              await speak(p, sadStrong, file: '$prefix-$id.wav');
            }
          }

          await Future.wait(<Future<void>>[
            for (int w = 0; w < 5; w++) worker(),
          ]);
        }

        await runPool(probed, 'probed');
        await probed.dispose();
        // 1 次探测 + 10 句合成，探测后不再发 instructions。
        expect(bodies, hasLength(11));
        expect(
          bodies
              .skip(1)
              .where((Map<String, Object?> b) => b.containsKey('instructions')),
          isEmpty,
        );

        // 不经预探测直接 5 并发运行，也能靠运行时 1 次降级 + 能力记忆全部成功。
        OpenAiCompatibleTtsProvider.resetInstructionsSupportCache();
        bodies.clear();
        final TtsProvider unprobed = make();
        await runPool(unprobed, 'unprobed');
        await unprobed.dispose();
        for (int i = 0; i < 10; i++) {
          expect(
            File(
              '${tmp.path}${Platform.pathSeparator}unprobed-$i.wav',
            ).existsSync(),
            isTrue,
          );
        }
      },
    );
  });
}
