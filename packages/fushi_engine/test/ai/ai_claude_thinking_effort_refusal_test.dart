// harness-audit（2026-12-10，目标模型 Claude Opus 5.5）对 Anthropic 路径的三处修正：
// ① 思考块（thinking / redacted_thinking）原样回放，压缩历史时整段去掉；
// ② 用户选的推理档位发成 `output_config.effort`（以前 Anthropic 路径一律不发，
//    Opus 5.5 只能按默认 medium 跑）；
// ③ 安全机制拒答（`refusal` / `content_filter` / `SAFETY`）报 [kAiRefusalCode]，
//    不再混进 empty_response 或把半截正文当回复。
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

AiProviderConfig _provider({
  AiWireProtocol protocol = AiWireProtocol.anthropicMessages,
  String baseUrl = 'https://api.anthropic.com',
  String model = 'claude-opus-5-5',
  AiReasoningEffort effort = AiReasoningEffort.none,
}) => AiProviderConfig(
  id: 'p',
  presetId: kAiCustomPresetId,
  name: 'p',
  baseUrl: Uri.parse(baseUrl),
  apiKey: 'k',
  model: model,
  protocol: protocol,
  reasoningEffort: effort,
);

({AiChatClient client, List<Map<String, Object?>> sent}) _fixture(
  Object? reply,
) {
  final List<Map<String, Object?>> sent = <Map<String, Object?>>[];
  final AiChatClient client = AiChatClient(
    feature: AiFeature.agent,
    rateLimiter: AiRateLimiter(),
    client: MockClient((http.Request request) async {
      sent.add((jsonDecode(request.body) as Map).cast<String, Object?>());
      return http.Response(
        jsonEncode(reply),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }),
  );
  addTearDown(client.close);
  return (client: client, sent: sent);
}

const AiChatToolSpec _tool = AiChatToolSpec(
  name: 'library_search',
  description: 'Search the library.',
  parameters: <String, Object?>{'type': 'object'},
);

final List<Object?> _thinkingContent = <Object?>[
  <String, Object?>{
    'type': 'thinking',
    'thinking': 'The user wants Dune; search first.',
    'signature': 'sig-abc',
  },
  <String, Object?>{'type': 'redacted_thinking', 'data': 'opaque=='},
  <String, Object?>{'type': 'text', 'text': 'Searching.'},
  <String, Object?>{
    'type': 'tool_use',
    'id': 'toolu_01',
    'name': 'library_search',
    'input': <String, Object?>{'query': 'dune'},
  },
];

AiProviderContent _replay() => AiProviderContent(
  protocol: AiWireProtocol.anthropicMessages,
  blocks: aiJsonBlocks(_thinkingContent),
);

void main() {
  group('思考块回放', () {
    test('应答带思考块 → providerContent 是整份 content 的副本', () async {
      final f = _fixture(<String, Object?>{
        'stop_reason': 'tool_use',
        'content': _thinkingContent,
      });
      final AiChatTurn turn = await f.client.chat(
        provider: _provider(),
        messages: const <AiChatMessage>[AiChatMessage.user('find dune')],
        tools: const <AiChatToolSpec>[_tool],
      );
      expect(turn.providerContent?.protocol, AiWireProtocol.anthropicMessages);
      expect(turn.providerContent?.blocks, _thinkingContent);
      expect(turn.text, 'Searching.');
      expect(turn.toolCalls.single.id, 'toolu_01');
    });

    test('应答没有思考块 → null（历史按正文 / 工具调用重建，与以往逐字相同）', () async {
      final f = _fixture(<String, Object?>{
        'stop_reason': 'end_turn',
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'Hi.'},
        ],
      });
      final AiChatTurn turn = await f.client.chat(
        provider: _provider(),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      expect(turn.providerContent, isNull);
    });

    test('下一步请求逐字回放（含签名与 redacted 块），挂尾部断点不改存着的那份', () async {
      final f = _fixture(<String, Object?>{
        'stop_reason': 'end_turn',
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'Done.'},
        ],
      });
      final AiProviderContent replay = _replay();
      final List<AiChatMessage> history = <AiChatMessage>[
        const AiChatMessage.user('find dune'),
        AiChatMessage.assistantToolCalls('Searching.', const <AiChatToolCall>[
          AiChatToolCall(
            id: 'toolu_01',
            name: 'library_search',
            arguments: <String, Object?>{'query': 'dune'},
          ),
        ], providerContent: replay),
        const AiChatMessage.toolResult(
          toolCallId: 'toolu_01',
          toolName: 'library_search',
          content: '[]',
        ),
      ];
      await f.client.chat(
        provider: _provider(),
        messages: history,
        tools: const <AiChatToolSpec>[_tool],
      );
      final List<Object?> sent = f.sent.single['messages']! as List<Object?>;
      expect(sent[1], <String, Object?>{
        'role': 'assistant',
        'content': _thinkingContent,
      });
      expect(replay.blocks, _thinkingContent);
    });

    test('Agent 存档与互联转发都带着回放块往返', () {
      final AiChatMessage message = AiChatMessage.assistantToolCalls(
        'Searching.',
        const <AiChatToolCall>[
          AiChatToolCall(id: 'toolu_01', name: 'library_search', arguments: {}),
        ],
        providerContent: _replay(),
      );
      final AiChatMessage? archived = agentMessageFromJson(
        (jsonDecode(jsonEncode(agentMessageToJson(message))) as Map)
            .cast<String, Object?>(),
      );
      expect(archived?.providerContent?.blocks, _thinkingContent);

      final AiChatMessage relayed = decodeAiRelayMessages(
        jsonDecode(jsonEncode(encodeAiRelayMessages(<AiChatMessage>[message]))),
      ).single;
      expect(relayed.providerContent?.blocks, _thinkingContent);

      final AiChatTurn turn = decodeAiRelayTurn(
        (jsonDecode(
                  jsonEncode(
                    encodeAiRelayTurn(
                      AiChatTurn(
                        text: 'Searching.',
                        toolCalls: message.toolCalls,
                        providerContent: _replay(),
                      ),
                    ),
                  ),
                )
                as Map)
            .cast<String, Object?>(),
      );
      expect(turn.providerContent?.blocks, _thinkingContent);
    });

    test('旧存档没有 providerContent / 未知协议 → 照常读回，只是不回放', () {
      expect(
        agentMessageFromJson(<String, Object?>{
          'role': 'assistant',
          'content': 'hi',
        })?.providerContent,
        isNull,
      );
      expect(
        AiProviderContent.fromJson(<String, Object?>{
          'protocol': 'nope',
          'blocks': <Object?>[],
        }),
        isNull,
      );
    });

    test('超预算压缩：先整段去掉回放块，思考计入预算', () {
      List<AiChatMessage> build() => <AiChatMessage>[
        const AiChatMessage.user('go'),
        AiChatMessage.assistantToolCalls(
          '',
          const <AiChatToolCall>[
            AiChatToolCall(id: 'c1', name: 'library__map', arguments: {}),
          ],
          providerContent: AiProviderContent(
            protocol: AiWireProtocol.anthropicMessages,
            blocks: <Map<String, Object?>>[
              <String, Object?>{
                'type': 'thinking',
                'thinking': 'x' * 5000,
                'signature': 's',
              },
            ],
          ),
        ),
        const AiChatMessage.toolResult(
          toolCallId: 'c1',
          toolName: 'library__map',
          content: 'ok',
        ),
      ];
      final List<AiChatMessage> under = build();
      expect(agentHistoryChars(under), greaterThan(5000));
      expect(compactAgentHistory(under, charBudget: 100000, keepRecent: 0), 0);
      expect(under[1].providerContent, isNotNull);

      final List<AiChatMessage> over = build();
      // 去掉思考就回到目标以下：一条工具结果都不用压。
      expect(compactAgentHistory(over, charBudget: 4000, keepRecent: 0), 0);
      expect(over[1].providerContent, isNull);
      expect(over[1].toolCalls.single.id, 'c1');
      expect(over[2].content, 'ok');
    });
  });

  group('推理档位 → output_config.effort', () {
    Future<Map<String, Object?>> payload(AiProviderConfig provider) async {
      final f = _fixture(<String, Object?>{
        'stop_reason': 'end_turn',
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'ok'},
        ],
      });
      await f.client.complete(
        provider: provider,
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      );
      return f.sent.single;
    }

    test('用户选了档位 → 发；没选 → 不发', () async {
      expect(
        (await payload(
          _provider(effort: AiReasoningEffort.high),
        ))['output_config'],
        <String, Object?>{'effort': 'high'},
      );
      expect(
        (await payload(_provider())).containsKey('output_config'),
        isFalse,
      );
    });

    test('官方端点按模型名判收不收', () {
      bool accepts(String model) => aiModelAcceptsReasoningEffort(
        protocol: AiWireProtocol.anthropicMessages,
        baseUrl: Uri.parse('https://api.anthropic.com'),
        model: model,
      );
      for (final String model in <String>[
        'claude-opus-5-6',
        'claude-sonnet-5-6',
        'claude-opus-5-5',
        'claude-sonnet-5-5',
        'claude-haiku-5-5',
        'claude-fable-5-2',
        'claude-opus-4-5-20251101',
        'claude-sonnet-4-6',
      ]) {
        expect(accepts(model), isTrue, reason: model);
      }
      for (final String model in <String>[
        'claude-3-5-sonnet-20241022',
        'claude-opus-4-1-20250805',
        'claude-sonnet-4-5-20250929',
        'claude-sonnet-4-20250514',
        'claude-haiku-4-5',
      ]) {
        expect(accepts(model), isFalse, reason: model);
      }
    });

    test('官方旧模型存着档位也不发（换模型不 400）', () async {
      expect(
        (await payload(
          _provider(
            model: 'claude-sonnet-4-5-20250929',
            effort: AiReasoningEffort.high,
          ),
        )).containsKey('output_config'),
        isFalse,
      );
    });

    test('兼容端点信用户的选择', () async {
      expect(
        (await payload(
          _provider(
            baseUrl: 'https://relay.example.com',
            model: 'whatever',
            effort: AiReasoningEffort.low,
          ),
        ))['output_config'],
        <String, Object?>{'effort': 'low'},
      );
    });

    test('端点不收 output_config 的 400 归成 reasoning_unsupported', () {
      expect(
        classifyAiHttpFailure(
          statusCode: 400,
          bodyBytes: utf8.encode(
            '{"type":"error","error":{"message":"output_config: Extra inputs are not permitted"}}',
          ),
          sentReasoning: true,
          retryAfterHeader: null,
          now: DateTime(2026),
        ).message,
        kAiReasoningUnsupportedCode,
      );
    });
  });

  group('拒答 → refused', () {
    for (final (AiWireProtocol protocol, Object? body)
        in <(AiWireProtocol, Object?)>[
          (
            AiWireProtocol.anthropicMessages,
            <String, Object?>{
              'stop_reason': 'refusal',
              // 拒答前可能已写了半截正文：不能当成可用回复。
              'content': <Object?>[
                <String, Object?>{'type': 'text', 'text': 'Sure, here'},
              ],
            },
          ),
          (
            AiWireProtocol.openAiCompatible,
            <String, Object?>{
              'choices': <Object?>[
                <String, Object?>{
                  'finish_reason': 'content_filter',
                  'message': <String, Object?>{'content': ''},
                },
              ],
            },
          ),
          (
            AiWireProtocol.geminiGenerateContent,
            <String, Object?>{
              'candidates': <Object?>[
                <String, Object?>{'finishReason': 'SAFETY'},
              ],
            },
          ),
        ]) {
      test('${protocol.name}：chat 与 complete 都抛 refused', () async {
        final AiProviderConfig provider = _provider(
          protocol: protocol,
          baseUrl: 'https://example.com/v1',
          model: 'm',
        );
        final f = _fixture(body);
        final Matcher refused = throwsA(
          isA<AiChatFailure>().having(
            (AiChatFailure e) => e.message,
            'message',
            kAiRefusalCode,
          ),
        );
        await expectLater(
          f.client.chat(
            provider: provider,
            messages: const <AiChatMessage>[AiChatMessage.user('hi')],
            tools: const <AiChatToolSpec>[_tool],
          ),
          refused,
        );
        await expectLater(
          f.client.complete(
            provider: provider,
            messages: const <AiChatMessage>[AiChatMessage.user('hi')],
          ),
          refused,
        );
      });
    }
  });
}
