// 自定义 HTTP 朗读的内置服务模板（反馈 HDSAffGm3O）：
//
// - 每条模板只填 key 就能用；请求形状与解码在本地假服务器上走一遍；
// - 切换模板不把上一家的密钥带给新地址，不丢用户自己填过的内容；
// - 加了 `template` / `voice` 两个参数后，以前的声音缓存身份不变；
// - 文档里的示例与模板表一致。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/tts/providers/custom_http_tts_provider.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'tts_test_helpers.dart';

const CustomHttpTtsDescriptor _descriptor = CustomHttpTtsDescriptor();

TtsVoicePreset _preset({
  Map<String, String> params = const <String, String>{},
  String apiKey = '',
}) => TtsVoicePreset(
  id: 'p',
  providerId: CustomHttpTtsDescriptor.providerId,
  name: 'n',
  params: params,
  secrets: <String, String>{
    if (apiKey.isNotEmpty) CustomHttpTtsDescriptor.apiKeyKey: apiKey,
  },
);

TtsVoicePreset _pick(TtsVoicePreset preset, String template) =>
    _descriptor.presetForPickedChoice(
      preset,
      CustomHttpTtsDescriptor.templateKey,
      template,
    );

TtsVoicePreset _withKey(TtsVoicePreset preset, String key) => preset.copyWith(
  secrets: <String, String>{CustomHttpTtsDescriptor.apiKeyKey: key},
);

void main() {
  for (final CustomHttpTtsTemplate template in kCustomHttpTtsTemplates) {
    group(template.id, () {
      test('只缺 key；填上就能用，设置页只剩 key 与声音', () {
        final TtsVoicePreset picked = _pick(_preset(), template.id);
        expect(_descriptor.validate(picked), <String>[
          CustomHttpTtsDescriptor.apiKeyKey,
        ]);
        expect(_descriptor.validate(_withKey(picked, 'k')), isEmpty);
        expect(
          <String>[
            for (final TtsParamSpec s in _descriptor.params)
              if (_descriptor.paramApplies(picked, s.key)) s.key,
          ],
          unorderedEquals(<String>[
            CustomHttpTtsDescriptor.templateKey,
            CustomHttpTtsDescriptor.apiKeyKey,
            CustomHttpTtsDescriptor.voiceKey,
          ]),
        );
        expect(template.voices, contains(template.defaultVoice));
        expect(template.docsUrl, startsWith('https://'));
        expect(
          Uri.parse(
            template.params[CustomHttpTtsDescriptor.endpointKey]!,
          ).scheme,
          'https',
          reason: '密钥只走加密连接',
        );
      });

      test('改回自己填写：内容抄下来、key 与声音留着，缓存身份不变', () {
        final TtsVoicePreset picked = _withKey(
          _pick(_preset(), template.id),
          'k',
        );
        final TtsVoicePreset own = _pick(picked, '');
        expect(own.param(CustomHttpTtsDescriptor.templateKey), isEmpty);
        for (final MapEntry<String, String> e in template.params.entries) {
          expect(own.param(e.key), e.value, reason: e.key);
        }
        expect(own.param(CustomHttpTtsDescriptor.apiKeyKey), 'k');
        expect(_descriptor.validate(own), isEmpty);
        expect(
          _descriptor.audioIdentity(own),
          _descriptor.audioIdentity(picked),
        );
        expect(
          _descriptor.paramApplies(own, CustomHttpTtsDescriptor.voiceKey),
          isTrue,
        );
      });
    });
  }

  test('选模板不带走自己那套的密钥，切回来自己填的内容还在', () {
    final TtsVoicePreset own = _preset(
      params: const <String, String>{
        CustomHttpTtsDescriptor.endpointKey: 'http://127.0.0.1:8001/tts',
        CustomHttpTtsDescriptor.bodyKey: '{"text":"{text}"}',
      },
      apiKey: 'mine',
    );
    final TtsVoicePreset picked = _pick(own, kXiaomiMimoTtsTemplate.id);
    expect(picked.param(CustomHttpTtsDescriptor.apiKeyKey), isEmpty);
    // 合成用的是模板的整套字段，自己那份不掺进来。
    final CustomHttpTtsConfig config = CustomHttpTtsConfig.fromPreset(picked);
    expect(
      config.endpoint,
      kXiaomiMimoTtsTemplate.params[CustomHttpTtsDescriptor.endpointKey],
    );

    final TtsVoicePreset back = _pick(_withKey(picked, 'theirs'), '');
    expect(
      back.param(CustomHttpTtsDescriptor.endpointKey),
      'http://127.0.0.1:8001/tts',
    );
    expect(back.param(CustomHttpTtsDescriptor.bodyKey), '{"text":"{text}"}');
    expect(back.param(CustomHttpTtsDescriptor.apiKeyKey), isEmpty);
    expect(back.param(CustomHttpTtsDescriptor.voiceKey), isEmpty);
  });

  test('不认识的模板（更新的版本写的）判为没配好，不退回去用别的字段', () {
    expect(
      _descriptor.validate(
        _preset(
          params: const <String, String>{
            CustomHttpTtsDescriptor.templateKey: 'from_the_future',
            CustomHttpTtsDescriptor.endpointKey: 'http://127.0.0.1:1/tts',
          },
        ),
      ),
      <String>[CustomHttpTtsDescriptor.templateKey],
    );
  });

  test('没用到模板与声音的旧预设：缓存身份不多出键；字面 {voice} 原样保留', () {
    final TtsVoicePreset old = _preset(
      params: const <String, String>{
        CustomHttpTtsDescriptor.endpointKey: 'http://127.0.0.1:8001/tts',
        CustomHttpTtsDescriptor.bodyKey: '{"t":"{text}","v":"{voice}"}',
      },
    );
    final Map<String, Object?> identity = _descriptor.audioIdentity(old);
    expect(identity.keys, isNot(contains(CustomHttpTtsDescriptor.voiceKey)));
    expect(identity.keys, isNot(contains(CustomHttpTtsDescriptor.templateKey)));
    final CustomHttpTtsRequest r = buildCustomHttpTtsRequest(
      CustomHttpTtsConfig.fromPreset(old),
      'x',
    );
    expect(jsonDecode(utf8.decode(r.body!)), <String, Object?>{
      't': 'x',
      'v': '{voice}',
    });
  });

  test('小米 MiMo：请求形状与解码（本地假服务器，未用真实服务验证）', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final Directory tmp = await Directory.systemTemp.createTemp('mimo_tts_');
    addTearDown(() async {
      await server.close(force: true);
      await tmp.delete(recursive: true);
    });
    late HttpHeaders headers;
    late String path;
    late Object? body;
    server.listen((HttpRequest req) async {
      headers = req.headers;
      path = req.uri.path;
      body = jsonDecode(await utf8.decoder.bind(req).join());
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode(<String, Object?>{
          'object': 'chat.completion',
          'choices': <Object?>[
            <String, Object?>{
              'index': 0,
              'message': <String, Object?>{
                'role': 'assistant',
                'content': '',
                'audio': <String, Object?>{
                  'id': 'a',
                  'data': base64Encode(buildWav()),
                  'expires_at': null,
                  'transcript': null,
                },
              },
            },
          ],
        }),
      );
      await req.response.close();
    });

    final TtsVoicePreset preset = _withKey(
      _pick(_preset(), kXiaomiMimoTtsTemplate.id),
      'sk-1',
    );
    final CustomHttpTtsConfig real = CustomHttpTtsConfig.fromPreset(preset);
    final Uri endpoint = Uri.parse(real.endpoint);
    // 只把主机换成本地假服务器，其余照模板。
    final TtsProvider provider = CustomHttpTtsProvider(
      config: CustomHttpTtsConfig(
        endpoint: 'http://127.0.0.1:${server.port}${endpoint.path}',
        method: real.method,
        headersTemplate: real.headersTemplate,
        bodyTemplate: real.bodyTemplate,
        apiKey: real.apiKey,
        voice: real.voice,
        response: real.response,
        responsePath: real.responsePath,
      ),
      host: TtsHost(httpClientFactory: () => HttpClient()),
    );
    addTearDown(provider.dispose);
    const String text = '「こんにちは」\n"quoted"';
    final String out = p.join(tmp.path, 'out.wav');
    final TtsResult result = await provider.synthesize(
      text,
      outputPath: out,
      cancel: TtsCancelToken(),
    );
    expect(result.format, TtsAudioFormat.wav);
    expect(await File(out).readAsBytes(), buildWav());
    expect(path, '/v1/chat/completions');
    expect(headers.value('api-key'), 'sk-1');
    expect(body, <String, Object?>{
      'model': 'mimo-v2.5-tts',
      'messages': <Object?>[
        <String, Object?>{'role': 'assistant', 'content': text},
      ],
      'audio': <String, Object?>{'format': 'wav', 'voice': 'mimo_default'},
    });
  });

  test('选了模板 = 在线声音；自己填写 = 自建；引擎本身的分类不变', () {
    for (final CustomHttpTtsTemplate t in kCustomHttpTtsTemplates) {
      final TtsVoicePreset picked = _pick(_preset(), t.id);
      expect(_descriptor.isOnline(picked), isTrue, reason: t.id);
      expect(_descriptor.categoryOf(picked), TtsProviderCategory.online);
      final TtsVoicePreset manual = _pick(picked, '');
      expect(_descriptor.isOnline(manual), isFalse, reason: t.id);
      expect(_descriptor.categoryOf(manual), TtsProviderCategory.external);
    }
    expect(_descriptor.category, TtsProviderCategory.external);
  });

  test('声音列表来自模板；自己填写时没有列表', () async {
    Future<List<String>> voices(TtsVoicePreset preset) async {
      final TtsProvider provider = _descriptor.create(preset, const TtsHost());
      try {
        return <String>[
          for (final TtsVoice v in await provider.listVoices()) v.id,
        ];
      } finally {
        await provider.dispose();
      }
    }

    expect(
      await voices(_pick(_preset(), kXiaomiMimoTtsTemplate.id)),
      kXiaomiMimoTtsTemplate.voices,
    );
    expect(await voices(_preset()), isEmpty);
  });

  test('文档示例与模板表一致', () {
    final String doc = File(
      p.join('..', '..', 'docs', 'tts-custom-http.md'),
    ).readAsStringSync();
    for (final CustomHttpTtsTemplate t in kCustomHttpTtsTemplates) {
      expect(doc, contains(t.docsUrl));
      for (final String key in <String>[
        CustomHttpTtsDescriptor.endpointKey,
        CustomHttpTtsDescriptor.headersKey,
        CustomHttpTtsDescriptor.responsePathKey,
      ]) {
        expect(doc, contains('`${t.params[key]}`'), reason: '${t.id}.$key');
      }
      expect(
        doc,
        contains('```json\n${t.params[CustomHttpTtsDescriptor.bodyKey]}\n```'),
      );
      for (final String voice in t.voices) {
        expect(doc, contains('`$voice`'), reason: '${t.id} $voice');
      }
    }
  });
}
