// BUG-5468：OpenAI 提供商从 gpt-5-mini（推理档位「低」）换成 gpt-4o-mini 后，存着的
// `reasoningEffort` 照发 `reasoning_effort`，官方对非推理模型回 400
// `unsupported_parameter`，此后每个请求都失败，界面只报「服务返回错误（400）」。
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/ai/ai_video_identity_assistant.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final Uri _official = Uri.parse('https://api.openai.com/v1');

AiProviderConfig _provider({
  required String model,
  AiReasoningEffort effort = AiReasoningEffort.low,
  String baseUrl = 'https://api.openai.com/v1',
}) => AiProviderConfig(
  id: 'p',
  presetId: 'openai',
  name: 'OpenAI',
  baseUrl: Uri.parse(baseUrl),
  apiKey: 'sk-test',
  model: model,
  protocol: AiWireProtocol.openAiCompatible,
  reasoningEffort: effort,
);

bool _accepts(String model, {Uri? baseUrl}) => aiModelAcceptsReasoningEffort(
  protocol: AiWireProtocol.openAiCompatible,
  baseUrl: baseUrl ?? _official,
  model: model,
);

AiChatFailure _classify(int status, String body, {bool sentReasoning = true}) =>
    classifyAiHttpFailure(
      statusCode: status,
      bodyBytes: utf8.encode(body),
      sentReasoning: sentReasoning,
      retryAfterHeader: null,
      now: DateTime(2026, 11, 23),
    );

void main() {
  group('aiModelAcceptsReasoningEffort', () {
    test('OpenAI 官方：旧族非推理模型不收', () {
      for (final String model in <String>[
        'gpt-4o-mini',
        'gpt-4o',
        'GPT-4o-2024-08-06',
        'gpt-4.1',
        'gpt-4.1-nano',
        'gpt-4-turbo',
        'gpt-3.5-turbo',
        'chatgpt-4o-latest',
        'gpt-5-chat-latest',
        'gpt-5.1-chat-latest',
        'gpt-5-search-api',
        'ft:gpt-4o-mini-2024-07-18:org::abc123',
      ]) {
        expect(_accepts(model), isFalse, reason: model);
      }
    });

    test('OpenAI 官方：推理模型（含 Fushi 还不认识的新模型）收', () {
      for (final String model in <String>[
        'gpt-5-mini',
        'gpt-5',
        'gpt-5.1',
        'o3-mini',
        'o4-mini',
        'o1',
        'gpt-6',
        'ft:o4-mini-2025-04-16:org::abc',
      ]) {
        expect(_accepts(model), isTrue, reason: model);
      }
    });

    test('其余兼容端点信用户的显式选择（Fushi 无从得知它收不收）', () {
      expect(
        _accepts(
          'gpt-4o-mini',
          baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
        ),
        isTrue,
      );
      expect(
        _accepts(
          'deepseek-chat',
          baseUrl: Uri.parse('https://api.deepseek.com'),
        ),
        isTrue,
      );
    });

    test('Gemini 载荷从不带这个字段 → 不收', () {
      expect(
        aiModelAcceptsReasoningEffort(
          protocol: AiWireProtocol.geminiGenerateContent,
          baseUrl: Uri.parse('https://generativelanguage.googleapis.com'),
          model: 'gemini-3-pro',
        ),
        isFalse,
      );
    });

    test('effectiveAiReasoningEffort：不收时归 none，收时原样', () {
      expect(
        effectiveAiReasoningEffort(_provider(model: 'gpt-4o-mini')),
        AiReasoningEffort.none,
      );
      expect(
        effectiveAiReasoningEffort(
          _provider(model: 'gpt-5-mini', effort: AiReasoningEffort.high),
        ),
        AiReasoningEffort.high,
      );
    });
  });

  group('aiReasoningChoices / effectiveAiReasoningEffort（BUG-6365）', () {
    List<AiReasoningEffort> choices(
      String baseUrl,
      String model, {
      AiWireProtocol protocol = AiWireProtocol.openAiCompatible,
    }) => aiReasoningChoices(
      protocol: protocol,
      baseUrl: Uri.parse(baseUrl),
      model: model,
    );

    test('DeepSeek：默认、关闭与三档都有', () {
      expect(
        choices('https://api.deepseek.com', 'deepseek-flash'),
        AiReasoningEffort.values,
      );
    });

    test('其余兼容端点没有「关闭」', () {
      expect(
        choices('https://api.openai.com/v1', 'gpt-5-mini'),
        <AiReasoningEffort>[
          AiReasoningEffort.none,
          AiReasoningEffort.low,
          AiReasoningEffort.medium,
          AiReasoningEffort.high,
        ],
      );
      expect(
        choices(
          'http://127.0.0.1:8888/v1',
          'local',
        ).contains(AiReasoningEffort.off),
        isFalse,
      );
    });

    test('不收档位也关不掉：只剩「默认」（界面不显示这一行）', () {
      expect(
        choices('https://api.openai.com/v1', 'gpt-4o-mini'),
        <AiReasoningEffort>[AiReasoningEffort.none],
      );
      expect(
        choices(
          'https://generativelanguage.googleapis.com',
          'gemini-3-flash',
          protocol: AiWireProtocol.geminiGenerateContent,
        ),
        <AiReasoningEffort>[AiReasoningEffort.none],
      );
    });

    test('存着「关闭」：DeepSeek 上是 off，别处归 none', () {
      expect(
        effectiveAiReasoningEffort(
          _provider(
            model: 'deepseek-flash',
            baseUrl: 'https://api.deepseek.com',
            effort: AiReasoningEffort.off,
          ),
        ),
        AiReasoningEffort.off,
      );
      expect(
        effectiveAiReasoningEffort(
          _provider(model: 'gpt-5-mini', effort: AiReasoningEffort.off),
        ),
        AiReasoningEffort.none,
      );
    });

    test('旧数据缺档位字段（界面曾标「关闭」）→ 读回 off；新数据每档都写出', () {
      final Map<String, Object?> legacy = <String, Object?>{
        'id': 'p',
        'name': 'DeepSeek',
        'baseUrl': 'https://api.deepseek.com',
        'model': 'deepseek-flash',
        'protocol': AiWireProtocol.openAiCompatible.storageKey,
      };
      final AiProviderConfig read = AiProviderConfig.fromJson(legacy);
      expect(read.reasoningEffort, AiReasoningEffort.off);
      expect(effectiveAiReasoningEffort(read), AiReasoningEffort.off);

      // 「默认」显式落盘，往返后仍是默认，不会被当成旧数据。
      final AiProviderConfig byDefault = read.copyWith(
        reasoningEffort: AiReasoningEffort.none,
      );
      expect(byDefault.toJson()['reasoningEffort'], 'none');
      expect(
        AiProviderConfig.fromJson(byDefault.toJson()).reasoningEffort,
        AiReasoningEffort.none,
      );

      // 关不掉思考的端点：旧数据读成 off 也什么都不发。
      final AiProviderConfig openAi = AiProviderConfig.fromJson(
        <String, Object?>{
          ...legacy,
          'baseUrl': 'https://api.openai.com/v1',
          'model': 'gpt-5-mini',
        },
      );
      expect(effectiveAiReasoningEffort(openAi), AiReasoningEffort.none);
    });

    test('存储名：旧值 none 原样读回，未知值归 none', () {
      expect(AiReasoningEffort.fromStorageKey('none'), AiReasoningEffort.none);
      expect(AiReasoningEffort.fromStorageKey('off'), AiReasoningEffort.off);
      expect(AiReasoningEffort.fromStorageKey('bogus'), AiReasoningEffort.none);
    });
  });

  group('请求载荷', () {
    late List<Map<String, Object?>> sent;

    AiChatClient clientReplying(http.Response Function() reply) {
      sent = <Map<String, Object?>>[];
      return AiChatClient(
        feature: AiFeature.agent,
        client: MockClient((http.Request request) async {
          sent.add(jsonDecode(request.body) as Map<String, Object?>);
          return reply();
        }),
        rateLimiter: AiRateLimiter(),
      );
    }

    http.Response ok() => http.Response(
      jsonEncode(<String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'message': <String, Object?>{'content': 'ok'},
          },
        ],
      }),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );

    test('复现路径：gpt-4o-mini + 存着的「低」→ 不发 reasoning_effort，请求成功', () async {
      final AiChatClient client = clientReplying(ok);
      addTearDown(client.close);
      final String reply = await client.complete(
        provider: _provider(model: 'gpt-4o-mini'),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      expect(reply, 'ok');
      expect(sent.single.containsKey('reasoning_effort'), isFalse);
    });

    test('gpt-5-mini + 「低」→ 照发 reasoning_effort: low', () async {
      final AiChatClient client = clientReplying(ok);
      addTearDown(client.close);
      await client.complete(
        provider: _provider(model: 'gpt-5-mini'),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      expect(sent.single['reasoning_effort'], 'low');
    });

    // BUG-6365：DeepSeek 思考默认开、默认 high；界面「关闭」曾只是「不发字段」，
    // 漫画演出标注每页把 8192 输出额度想光。
    test('DeepSeek +「关闭」→ 发 thinking: disabled，不发 reasoning_effort', () async {
      final AiChatClient client = clientReplying(ok);
      addTearDown(client.close);
      await client.complete(
        provider: _provider(
          model: 'deepseek-flash',
          baseUrl: 'https://api.deepseek.com',
          effort: AiReasoningEffort.off,
        ),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      expect(sent.single['thinking'], <String, Object?>{'type': 'disabled'});
      expect(sent.single.containsKey('reasoning_effort'), isFalse);
    });

    test('DeepSeek +「默认」→ 两个字段都不发（厂商默认）', () async {
      final AiChatClient client = clientReplying(ok);
      addTearDown(client.close);
      await client.complete(
        provider: _provider(
          model: 'deepseek-flash',
          baseUrl: 'https://api.deepseek.com',
          effort: AiReasoningEffort.none,
        ),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      expect(sent.single.containsKey('thinking'), isFalse);
      expect(sent.single.containsKey('reasoning_effort'), isFalse);
    });

    test('不认得关闭开关的端点存着「关闭」→ 按默认处理，什么都不发', () async {
      final AiChatClient client = clientReplying(ok);
      addTearDown(client.close);
      await client.complete(
        provider: _provider(model: 'gpt-5-mini', effort: AiReasoningEffort.off),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      expect(sent.single.containsKey('thinking'), isFalse);
      expect(sent.single.containsKey('reasoning_effort'), isFalse);
    });

    test('兼容端点不收：400 归成 reasoning_unsupported，只发一次、不重试', () async {
      final AiChatClient client = clientReplying(
        () => http.Response(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'message':
                  "Unsupported parameter: 'reasoning_effort' is not "
                  'supported with this model.',
              'type': 'invalid_request_error',
              'param': 'reasoning_effort',
              'code': 'unsupported_parameter',
            },
          }),
          400,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.complete(
          provider: _provider(
            model: 'some-model',
            baseUrl: 'https://relay.example.com/v1',
          ),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
        ),
        throwsA(
          isA<AiChatFailure>()
              .having(
                (AiChatFailure f) => f.message,
                'message',
                kAiReasoningUnsupportedCode,
              )
              .having((AiChatFailure f) => f.isTransient, 'isTransient', false),
        ),
      );
      expect(sent, hasLength(1));
      expect(sent.single['reasoning_effort'], 'low');
    });
  });

  group('补刮账本的 AI 能力键（升级不作废已付费的结论）', () {
    // BUG-6365 之前的版本对同一份配置算出的键：`none` 那一档不写字段。
    AiProviderConfig legacy(String baseUrl) {
      final Map<String, Object?> json = _provider(
        model: 'm',
        effort: AiReasoningEffort.none,
        baseUrl: baseUrl,
      ).toJson()..remove('reasoningEffort');
      return AiProviderConfig.fromJson(json);
    }

    test('旧配置缺字段：读回「关闭」，键与升级前逐字相同', () {
      for (final String url in <String>[
        'https://api.deepseek.com',
        'https://api.openai.com/v1',
        'https://relay.example.com/v1',
      ]) {
        final AiProviderConfig p = legacy(url);
        expect(p.reasoningEffort, AiReasoningEffort.off);
        expect(
          aiVideoIdentityCapabilityKey(p),
          'p|${AiWireProtocol.openAiCompatible.storageKey}|$url|m|none',
        );
      }
    });

    test('显式档位的键也不变', () {
      expect(
        aiVideoIdentityCapabilityKey(_provider(model: 'gpt-5-mini')),
        endsWith('|low'),
      );
    });

    test('「默认」只在关得掉思考的端点上是另一种能力', () {
      String key(String url, AiReasoningEffort effort) =>
          aiVideoIdentityCapabilityKey(
            _provider(model: 'm', baseUrl: url, effort: effort),
          );
      const String deepSeek = 'https://api.deepseek.com';
      const String relay = 'https://relay.example.com/v1';
      expect(
        key(deepSeek, AiReasoningEffort.none),
        isNot(key(deepSeek, AiReasoningEffort.off)),
      );
      expect(
        key(relay, AiReasoningEffort.none),
        key(relay, AiReasoningEffort.off),
      );
    });
  });

  test('classifyAiHttpFailure：兼容层的其他措辞也认，不提该字段的 400 照旧', () {
    expect(
      _classify(
        400,
        '{"error":{"message":"Unrecognized request argument supplied: '
        'reasoning_effort"}}',
      ).message,
      kAiReasoningUnsupportedCode,
    );
    expect(
      _classify(
        422,
        '{"detail":"reasoning_effort: extra fields not permitted"}',
      ).message,
      kAiReasoningUnsupportedCode,
    );
    expect(_classify(400, '{"error":{"message":"bad"}}').message, 'http_400');
  });

  // 反馈 znCfif_38K：推理是「默认」、请求体里没有推理字段，服务端仍点名它（模型自带
  // 的推理与工具在这个接口上不能同用）。报「把推理改为默认」用户照做也没用。
  group('没发推理字段却被点名 → reasoning_conflict', () {
    const String toolsRefused =
        "Function tools with reasoning_effort are not supported for some-model "
        "in /v1/chat/completions.";

    test('归类只看这次发没发推理设置', () {
      final String body = jsonEncode(<String, Object?>{
        'error': <String, Object?>{'message': toolsRefused},
      });
      expect(
        _classify(400, body, sentReasoning: false).message,
        kAiReasoningConflictCode,
      );
      expect(_classify(400, body).message, kAiReasoningUnsupportedCode);
    });

    // 没登记停批的话，自动整理会对每个条目再发一次注定被拒的请求。
    test('两种推理拒绝都停掉整批', () {
      expect(const AiChatFailure(kAiReasoningConflictCode).stopsBatch, isTrue);
      expect(
        const AiChatFailure(kAiReasoningUnsupportedCode).stopsBatch,
        isTrue,
      );
    });

    // 「关闭」发的是 `thinking: disabled`，不是 `reasoning_effort`，但确实发了推理
    // 设置：不能告诉用户「没有发送推理设置」。
    test('推理「关闭」且端点认得开关 → reasoning_unsupported', () async {
      final List<Map<String, Object?>> requests = <Map<String, Object?>>[];
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        rateLimiter: AiRateLimiter(),
        client: MockClient((http.Request request) async {
          requests.add(
            (jsonDecode(request.body) as Map).cast<String, Object?>(),
          );
          return http.Response(
            '{"error":{"message":"$toolsRefused"}}',
            400,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.close);
      await expectLater(
        client.complete(
          provider: _provider(
            model: 'deepseek-flash',
            baseUrl: 'https://api.deepseek.com',
            effort: AiReasoningEffort.off,
          ),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
        ),
        throwsA(
          isA<AiChatFailure>().having(
            (AiChatFailure f) => f.message,
            'message',
            kAiReasoningUnsupportedCode,
          ),
        ),
      );
      expect(requests.single['thinking'], <String, Object?>{
        'type': 'disabled',
      });
      expect(requests.single.containsKey('reasoning_effort'), isFalse);
    });

    for (final (String how, int status, String contentType, String body)
        in <(String, int, String, String)>[
          (
            'HTTP 400',
            400,
            'application/json',
            '{"error":{"message":"$toolsRefused","code":400}}',
          ),
          (
            '流内错误',
            200,
            'text/event-stream',
            'data: {"error":{"message":"$toolsRefused","code":400}}\n\n',
          ),
        ]) {
      for (final (AiReasoningEffort effort, String code)
          in <(AiReasoningEffort, String)>[
            (AiReasoningEffort.none, kAiReasoningConflictCode),
            (AiReasoningEffort.low, kAiReasoningUnsupportedCode),
          ]) {
        test('$how，推理 ${effort.name} → $code，只发一次', () async {
          final List<Map<String, Object?>> requests = <Map<String, Object?>>[];
          final AiChatClient client = AiChatClient(
            feature: AiFeature.agent,
            rateLimiter: AiRateLimiter(),
            client: MockClient((http.Request request) async {
              requests.add(
                (jsonDecode(request.body) as Map).cast<String, Object?>(),
              );
              return http.Response(
                body,
                status,
                headers: <String, String>{'content-type': contentType},
              );
            }),
          );
          addTearDown(client.close);
          await expectLater(
            client.chat(
              provider: _provider(
                model: 'some-model',
                baseUrl: 'https://relay.example.com/v1',
                effort: effort,
              ),
              messages: const <AiChatMessage>[AiChatMessage.user('hi')],
              tools: const <AiChatToolSpec>[
                AiChatToolSpec(
                  name: 'library_search',
                  description: 'Search the library.',
                  parameters: <String, Object?>{'type': 'object'},
                ),
              ],
            ),
            throwsA(
              isA<AiChatFailure>()
                  .having((AiChatFailure f) => f.message, 'message', code)
                  .having((AiChatFailure f) => f.rotatesKey, 'rotates', false)
                  .having((AiChatFailure f) => f.isTransient, 'retry', false),
            ),
          );
          expect(requests, hasLength(1));
          expect(
            requests.single.containsKey('reasoning_effort'),
            effort.isLevel,
          );
        });
      }
    }
  });
}
