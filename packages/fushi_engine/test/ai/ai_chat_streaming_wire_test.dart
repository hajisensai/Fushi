// 拍板 pr4327-ask1（选 a）：chat 请求一律流式。三家协议的流式事件拼回非流式的应答体，
// 正文、工具调用、停止原因、用量、思考块回放与非流式逐项等价；流内错误与 ≥400 同一
// 套归类；拒收 `stream_options` 的端点自动改成不要用量块；没理会流式的端点照旧按
// 整份 JSON 读。字节故意切成很小的块喂，覆盖跨块的事件、CRLF 与多字节字符。
import 'dart:async';
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/ai/wire/ai_wire_stream.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

String _sse(List<(String?, Object)> events, {String newline = '\n'}) {
  final StringBuffer out = StringBuffer();
  for (final (String? name, Object data) in events) {
    if (name != null) out.write('event: $name$newline');
    out.write('data: ${data is String ? data : jsonEncode(data)}$newline');
    out.write(newline);
  }
  return out.toString();
}

/// 把 [body] 切成 [chunk] 字节一块地吐出去的 SSE 上游；记下请求。
http.Client _sseUpstream(
  List<http.Request> sent,
  String Function(http.Request request) body, {
  int chunk = 7,
}) => MockClient.streaming((http.BaseRequest request, http.ByteStream _) async {
  final http.Request r = request as http.Request;
  sent.add(r);
  final List<int> bytes = utf8.encode(body(r));
  return http.StreamedResponse(
    Stream<List<int>>.fromIterable(<List<int>>[
      for (int i = 0; i < bytes.length; i += chunk)
        bytes.sublist(i, i + chunk > bytes.length ? bytes.length : i + chunk),
    ]),
    200,
    headers: const <String, String>{'content-type': 'text/event-stream'},
  );
});

AiProviderConfig _provider(AiWireProtocol protocol, {String? baseUrl}) =>
    AiProviderConfig(
      id: 'p-${protocol.name}',
      presetId: 'custom',
      name: 'p',
      baseUrl: Uri.parse(
        baseUrl ??
            switch (protocol) {
              AiWireProtocol.openAiCompatible => 'https://compat.example/v1',
              AiWireProtocol.anthropicMessages => 'https://claude.example',
              AiWireProtocol.geminiGenerateContent =>
                'https://gemini.example/v1beta',
            },
      ),
      apiKey: 'k-test',
      model: 'm-1',
      protocol: protocol,
    );

const List<AiChatToolSpec> _tools = <AiChatToolSpec>[
  AiChatToolSpec(
    name: 'lookup',
    description: 'Look up.',
    parameters: <String, Object?>{'type': 'object'},
  ),
];

Matcher _failure(String code) => isA<AiChatFailure>().having(
  (AiChatFailure f) => f.message,
  'message',
  code,
);

AiChatClient _client(http.Client upstream) {
  final AiChatClient c = AiChatClient(
    feature: AiFeature.agent,
    client: upstream,
    rateLimiter: AiRateLimiter(),
  );
  addTearDown(c.close);
  return c;
}

void main() {
  group('SSE 解码', () {
    test('事件跨块、CRLF 跨块、多字节字符跨块、注释行与无结尾空行', () {
      final List<int> bytes = utf8.encode(
        ': hello\r\nevent: a\r\ndata: 日本\r\ndata: 語\r\n\r\ndata: {"x":1}',
      );
      final AiSseDecoder decoder = AiSseDecoder();
      final List<AiSseEvent> events = <AiSseEvent>[
        for (int i = 0; i < bytes.length; i++) ...decoder.add(<int>[bytes[i]]),
        ...decoder.close(),
      ];
      expect(events, <AiSseEvent>[
        (event: 'a', data: '日本\n語'),
        (event: null, data: '{"x":1}'),
      ]);
    });
  });

  test('OpenAI 兼容：正文、按 index 拼的工具调用、停止原因、流末用量；请求带 stream 与用量块', () async {
    final List<http.Request> sent = <http.Request>[];
    final AiChatTurn turn =
        await _client(
          _sseUpstream(
            sent,
            (_) => _sse(<(String?, Object)>[
              (
                null,
                <String, Object?>{
                  'choices': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'delta': <String, Object?>{
                        'role': 'assistant',
                        'content': '',
                      },
                    },
                  ],
                },
              ),
              (
                null,
                <String, Object?>{
                  'choices': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'delta': <String, Object?>{
                        'reasoning_content': 'thinking…',
                      },
                    },
                  ],
                },
              ),
              for (final String piece in <String>['He', 'llo，', '世界'])
                (
                  null,
                  <String, Object?>{
                    'choices': <Object?>[
                      <String, Object?>{
                        'index': 0,
                        'delta': <String, Object?>{'content': piece},
                      },
                    ],
                  },
                ),
              (
                null,
                <String, Object?>{
                  'choices': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'delta': <String, Object?>{
                        'tool_calls': <Object?>[
                          <String, Object?>{
                            'index': 0,
                            'id': 'call_a',
                            'type': 'function',
                            'function': <String, Object?>{
                              'name': 'lookup',
                              'arguments': '{"q":',
                            },
                          },
                          <String, Object?>{
                            'index': 1,
                            'id': 'call_b',
                            'type': 'function',
                            'function': <String, Object?>{
                              'name': 'lookup',
                              'arguments': '',
                            },
                          },
                        ],
                      },
                    },
                  ],
                },
              ),
              (
                null,
                <String, Object?>{
                  'choices': <Object?>[
                    <String, Object?>{
                      'index': 0,
                      'delta': <String, Object?>{
                        'tool_calls': <Object?>[
                          <String, Object?>{
                            'index': 0,
                            'function': <String, Object?>{'arguments': '"x"}'},
                          },
                        ],
                      },
                      'finish_reason': 'tool_calls',
                    },
                  ],
                },
              ),
              (
                null,
                <String, Object?>{
                  'choices': <Object?>[],
                  'usage': <String, Object?>{
                    'prompt_tokens': 10,
                    'completion_tokens': 5,
                    'prompt_tokens_details': <String, Object?>{
                      'cached_tokens': 4,
                    },
                  },
                },
              ),
              (null, '[DONE]'),
            ]),
          ),
        ).chat(
          provider: _provider(AiWireProtocol.openAiCompatible),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
          tools: _tools,
        );
    expect(turn.text, 'Hello，世界');
    expect(turn.toolCalls.map((AiChatToolCall c) => c.id), <String>[
      'call_a',
      'call_b',
    ]);
    expect(turn.toolCalls.first.arguments, <String, Object?>{'q': 'x'});
    expect(turn.toolCalls.last.arguments, <String, Object?>{});
    expect(turn.stopReason, 'tool_calls');
    expect(turn.usage?.inputTokens, 6);
    expect(turn.usage?.cacheReadTokens, 4);
    expect(turn.usage?.outputTokens, 5);
    final Map<String, Object?> payload = (jsonDecode(sent.single.body) as Map)
        .cast<String, Object?>();
    expect(payload['stream'], isTrue);
    expect(payload['stream_options'], <String, Object?>{'include_usage': true});
  });

  test('Anthropic：思考块（含签名）逐字可回放、工具参数分片拼回、message_delta 的停止原因与用量', () async {
    final List<http.Request> sent = <http.Request>[];
    final AiChatTurn turn =
        await _client(
          _sseUpstream(
            sent,
            (_) => _sse(newline: '\r\n', <(String?, Object)>[
              (
                'message_start',
                <String, Object?>{
                  'type': 'message_start',
                  'message': <String, Object?>{
                    'id': 'msg_1',
                    'type': 'message',
                    'role': 'assistant',
                    'content': <Object?>[],
                    'model': 'm-1',
                    'stop_reason': null,
                    'usage': <String, Object?>{
                      'input_tokens': 20,
                      'cache_read_input_tokens': 5,
                      'output_tokens': 1,
                    },
                  },
                },
              ),
              ('ping', <String, Object?>{'type': 'ping'}),
              (
                'content_block_start',
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 0,
                  'content_block': <String, Object?>{
                    'type': 'thinking',
                    'thinking': '',
                    'signature': '',
                  },
                },
              ),
              for (final String piece in <String>['Let me ', 'think.'])
                (
                  'content_block_delta',
                  <String, Object?>{
                    'type': 'content_block_delta',
                    'index': 0,
                    'delta': <String, Object?>{
                      'type': 'thinking_delta',
                      'thinking': piece,
                    },
                  },
                ),
              (
                'content_block_delta',
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'signature_delta',
                    'signature': 'sig==',
                  },
                },
              ),
              (
                'content_block_stop',
                <String, Object?>{'type': 'content_block_stop', 'index': 0},
              ),
              (
                'content_block_start',
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 1,
                  'content_block': <String, Object?>{
                    'type': 'text',
                    'text': '',
                  },
                },
              ),
              (
                'content_block_delta',
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 1,
                  'delta': <String, Object?>{
                    'type': 'text_delta',
                    'text': '查一下。',
                  },
                },
              ),
              (
                'content_block_stop',
                <String, Object?>{'type': 'content_block_stop', 'index': 1},
              ),
              (
                'content_block_start',
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 2,
                  'content_block': <String, Object?>{
                    'type': 'tool_use',
                    'id': 'toolu_1',
                    'name': 'lookup',
                    'input': <String, Object?>{},
                  },
                },
              ),
              for (final String piece in <String>['{"q": "', 'ruri"}'])
                (
                  'content_block_delta',
                  <String, Object?>{
                    'type': 'content_block_delta',
                    'index': 2,
                    'delta': <String, Object?>{
                      'type': 'input_json_delta',
                      'partial_json': piece,
                    },
                  },
                ),
              (
                'content_block_stop',
                <String, Object?>{'type': 'content_block_stop', 'index': 2},
              ),
              (
                'message_delta',
                <String, Object?>{
                  'type': 'message_delta',
                  'delta': <String, Object?>{
                    'stop_reason': 'tool_use',
                    'stop_sequence': null,
                  },
                  'usage': <String, Object?>{'output_tokens': 42},
                },
              ),
              ('message_stop', <String, Object?>{'type': 'message_stop'}),
            ]),
          ),
        ).chat(
          provider: _provider(AiWireProtocol.anthropicMessages),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
          tools: _tools,
        );
    expect(turn.text, '查一下。');
    expect(turn.toolCalls.single.id, 'toolu_1');
    expect(turn.toolCalls.single.arguments, <String, Object?>{'q': 'ruri'});
    expect(turn.stopReason, 'tool_use');
    expect(turn.usage?.inputTokens, 20);
    expect(turn.usage?.cacheReadTokens, 5);
    expect(turn.usage?.outputTokens, 42);
    final List<Map<String, Object?>> blocks = turn.providerContent!.blocks;
    expect(blocks.first, <String, Object?>{
      'type': 'thinking',
      'thinking': 'Let me think.',
      'signature': 'sig==',
    });
    expect(blocks.last['input'], <String, Object?>{'q': 'ruri'});
    final Map<String, Object?> payload = (jsonDecode(sent.single.body) as Map)
        .cast<String, Object?>();
    expect(payload['stream'], isTrue);
    expect(payload.containsKey('stream_options'), isFalse);
  });

  test(
    'Gemini：走 streamGenerateContent?alt=sse，文本片段相接、函数调用带思考签名、取最后的用量',
    () async {
      final List<http.Request> sent = <http.Request>[];
      final AiChatTurn turn =
          await _client(
            _sseUpstream(
              sent,
              (_) => _sse(<(String?, Object)>[
                (
                  null,
                  <String, Object?>{
                    'candidates': <Object?>[
                      <String, Object?>{
                        'content': <String, Object?>{
                          'role': 'model',
                          'parts': <Object?>[
                            <String, Object?>{'text': 'Hel'},
                          ],
                        },
                      },
                    ],
                    'usageMetadata': <String, Object?>{'promptTokenCount': 9},
                  },
                ),
                (
                  null,
                  <String, Object?>{
                    'candidates': <Object?>[
                      <String, Object?>{
                        'content': <String, Object?>{
                          'role': 'model',
                          'parts': <Object?>[
                            <String, Object?>{'text': 'lo'},
                            <String, Object?>{
                              'functionCall': <String, Object?>{
                                'name': 'lookup',
                                'args': <String, Object?>{'q': 'x'},
                              },
                              'thoughtSignature': 'tsig',
                            },
                          ],
                        },
                        'finishReason': 'STOP',
                      },
                    ],
                    'usageMetadata': <String, Object?>{
                      'promptTokenCount': 9,
                      'candidatesTokenCount': 3,
                      'thoughtsTokenCount': 4,
                    },
                  },
                ),
              ]),
            ),
          ).chat(
            provider: _provider(AiWireProtocol.geminiGenerateContent),
            messages: const <AiChatMessage>[AiChatMessage.user('hi')],
            tools: _tools,
          );
      expect(turn.text, 'Hello');
      expect(turn.toolCalls.single.name, 'lookup');
      expect(turn.toolCalls.single.providerMeta, <String, Object?>{
        'thoughtSignature': 'tsig',
      });
      expect(turn.stopReason, 'STOP');
      expect(turn.usage?.inputTokens, 9);
      expect(turn.usage?.outputTokens, 7);
      final Uri url = sent.single.url;
      expect(url.path, '/v1beta/models/m-1:streamGenerateContent');
      expect(url.queryParameters, <String, String>{
        'alt': 'sse',
        'key': 'k-test',
      });
    },
  );

  test('截断照常识别：流末停止原因是 length 且正文为空 → output_limit', () async {
    await expectLater(
      _client(
        _sseUpstream(
          <http.Request>[],
          (_) => _sse(<(String?, Object)>[
            (
              null,
              <String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{
                    'index': 0,
                    'delta': <String, Object?>{},
                    'finish_reason': 'length',
                  },
                ],
              },
            ),
          ]),
        ),
      ).complete(
        provider: _provider(AiWireProtocol.openAiCompatible),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      ),
      throwsA(_failure(kAiOutputLimitCode)),
    );
  });

  test('流里报错与 ≥400 同一套归类（上下文超长不重试）', () async {
    final List<http.Request> sent = <http.Request>[];
    await expectLater(
      _client(
        _sseUpstream(
          sent,
          (_) => _sse(<(String?, Object)>[
            (
              'error',
              <String, Object?>{
                'type': 'error',
                'error': <String, Object?>{
                  'type': 'invalid_request_error',
                  'message': 'prompt is too long: 300000 tokens',
                },
              },
            ),
          ]),
        ),
      ).complete(
        provider: _provider(AiWireProtocol.anthropicMessages),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      ),
      throwsA(_failure(kAiContextOverflowCode)),
    );
    expect(sent, hasLength(1));
    await expectLater(
      _client(
        _sseUpstream(
          <http.Request>[],
          (_) => _sse(<(String?, Object)>[
            (
              null,
              <String, Object?>{
                'error': <String, Object?>{
                  'message': "This model's maximum context length is 8192",
                },
              },
            ),
          ]),
        ),
      ).complete(
        provider: _provider(AiWireProtocol.openAiCompatible),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      ),
      throwsA(_failure(kAiContextOverflowCode)),
    );
  });

  test('拒收 stream_options 的端点：改成不要用量块重发一次，之后对它都不再要', () async {
    final List<http.Request> sent = <http.Request>[];
    final AiProviderConfig strict = _provider(
      AiWireProtocol.openAiCompatible,
      baseUrl: 'https://strict.example/v1',
    );
    final http.Client upstream = MockClient((http.Request request) async {
      sent.add(request);
      final Map<Object?, Object?> payload = jsonDecode(request.body) as Map;
      if (payload.containsKey('stream_options')) {
        return http.Response(
          '{"error":{"message":"Unrecognized request argument supplied: '
          'stream_options"}}',
          400,
        );
      }
      return http.Response(
        _sse(<(String?, Object)>[
          (
            null,
            <String, Object?>{
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'delta': <String, Object?>{'content': 'fine'},
                  'finish_reason': 'stop',
                },
              ],
            },
          ),
        ]),
        200,
        headers: const <String, String>{'content-type': 'text/event-stream'},
      );
    });
    final AiChatCompletion done = await _client(upstream).completeWithUsage(
      provider: strict,
      messages: const <AiChatMessage>[AiChatMessage.user('hi')],
    );
    expect(done.text, 'fine');
    expect(done.usage, isNull, reason: '拿不到用量记「未知」，不是 0');
    expect(sent, hasLength(2));
    await _client(upstream).complete(
      provider: strict,
      messages: const <AiChatMessage>[AiChatMessage.user('again')],
    );
    expect(sent, hasLength(3), reason: '记住了，不再先撞一次 400');
  });

  test('服务端没理会流式：整份 JSON 对象照旧解析；Gemini 的 JSON 数组逐项拼', () async {
    final String text =
        await _client(
          MockClient(
            (http.Request _) async => http.Response(
              jsonEncode(<String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{
                    'message': <String, Object?>{'content': 'plain'},
                    'finish_reason': 'stop',
                  },
                ],
              }),
              200,
              headers: const <String, String>{
                'content-type': 'application/json',
              },
            ),
          ),
        ).complete(
          provider: _provider(AiWireProtocol.openAiCompatible),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
        );
    expect(text, 'plain');
    final String gemini =
        await _client(
          MockClient(
            (http.Request _) async => http.Response(
              jsonEncode(<Object?>[
                for (final String piece in <String>['a', 'b'])
                  <String, Object?>{
                    'candidates': <Object?>[
                      <String, Object?>{
                        'content': <String, Object?>{
                          'parts': <Object?>[
                            <String, Object?>{'text': piece},
                          ],
                        },
                      },
                    ],
                  },
              ]),
              200,
              headers: const <String, String>{
                'content-type': 'application/json',
              },
            ),
          ),
        ).complete(
          provider: _provider(AiWireProtocol.geminiGenerateContent),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
        );
    expect(gemini, 'ab');
  });

  test('流里的数据不是 JSON：报 bad_response，不静默丢掉一段', () async {
    await expectLater(
      _client(
        _sseUpstream(<http.Request>[], (_) => 'data: {not json\n\n'),
      ).complete(
        provider: _provider(AiWireProtocol.openAiCompatible),
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
      ),
      throwsA(_failure('bad_response')),
    );
  });

  group('BUG-6318：流没写完就干净地结束', () {
    AiChatClient retryClient(http.Client upstream) {
      DateTime now = DateTime.utc(2026, 12, 20);
      final AiChatClient c = AiChatClient(
        feature: AiFeature.agent,
        client: upstream,
        clock: () => now,
        rateLimiter: AiRateLimiter(
          now: () => now,
          sleep: (Duration d) async {
            now = now.add(d);
          },
        ),
      );
      addTearDown(c.close);
      return c;
    }

    Matcher cut() => isA<AiChatFailure>()
        .having((AiChatFailure f) => f.message, 'message', 'network_error')
        .having((AiChatFailure f) => f.isTransient, 'isTransient', isTrue);

    (String?, Object) choice(Map<String, Object?> delta, {String? finish}) => (
      null,
      <String, Object?>{
        'choices': <Object?>[
          <String, Object?>{
            'index': 0,
            'delta': delta,
            'finish_reason': finish,
          },
        ],
      },
    );
    (String?, Object) openAiCall(String arguments) => choice(<String, Object?>{
      'tool_calls': <Object?>[
        <String, Object?>{
          'index': 0,
          'id': 'call_1',
          'type': 'function',
          'function': <String, Object?>{
            'name': 'lookup',
            'arguments': arguments,
          },
        },
      ],
    });
    (String?, Object) event(String type, [Map<String, Object?>? data]) =>
        (type, <String, Object?>{'type': type, ...?data});
    final (String?, Object) messageStart = event(
      'message_start',
      <String, Object?>{
        'message': <String, Object?>{
          'role': 'assistant',
          'content': <Object?>[],
          'stop_reason': null,
        },
      },
    );
    final (String?, Object) toolStart = event(
      'content_block_start',
      <String, Object?>{
        'index': 0,
        'content_block': <String, Object?>{
          'type': 'tool_use',
          'id': 'toolu_1',
          'name': 'lookup',
          'input': <String, Object?>{},
        },
      },
    );
    (String?, Object) toolJson(String piece) =>
        event('content_block_delta', <String, Object?>{
          'index': 0,
          'delta': <String, Object?>{
            'type': 'input_json_delta',
            'partial_json': piece,
          },
        });
    final (String?, Object) toolUseStop = event(
      'message_delta',
      <String, Object?>{
        'delta': <String, Object?>{'stop_reason': 'tool_use'},
      },
    );

    Future<AiChatTurn> chat(
      AiProviderConfig provider,
      List<List<(String?, Object)>> replies, {
      List<http.Request>? sent,
    }) {
      final List<http.Request> requests = sent ?? <http.Request>[];
      return retryClient(
        _sseUpstream(
          requests,
          (_) => _sse(
            replies[requests.length > replies.length
                ? replies.length - 1
                : requests.length - 1],
          ),
        ),
      ).chat(
        provider: provider,
        messages: const <AiChatMessage>[AiChatMessage.user('hi')],
        tools: _tools,
      );
    }

    test('从不发结束标记的兼容端点：每次都照常返回，不报错也不重试', () async {
      final AiProviderConfig silent = _provider(
        AiWireProtocol.openAiCompatible,
        baseUrl: 'https://never-marks.example/v1',
      );
      final List<http.Request> sent = <http.Request>[];
      for (int i = 1; i <= 2; i++) {
        final AiChatTurn turn = await chat(silent, <List<(String?, Object)>>[
          <(String?, Object)>[
            choice(<String, Object?>{'content': 'whole answer'}),
          ],
        ], sent: sent);
        expect(turn.text, 'whole answer');
        expect(turn.stopReason, isNull);
        expect(sent, hasLength(i));
      }
      final AiChatTurn called = await chat(silent, <List<(String?, Object)>>[
        <(String?, Object)>[openAiCall('{"q":"x"}')],
      ]);
      expect(called.toolCalls.single.arguments, <String, Object?>{'q': 'x'});
    });

    test('发过结束标记的端点缺了标记就是断流：重试，再写完整时成功', () async {
      final AiProviderConfig marks = _provider(
        AiWireProtocol.openAiCompatible,
        baseUrl: 'https://marks.example/v1',
      );
      final List<(String?, Object)> whole = <(String?, Object)>[
        choice(<String, Object?>{'content': 'full'}, finish: 'stop'),
        (null, '[DONE]'),
      ];
      final List<(String?, Object)> half = <(String?, Object)>[
        choice(<String, Object?>{'content': 'ha'}),
      ];
      await chat(marks, <List<(String?, Object)>>[whole]);
      final List<http.Request> sent = <http.Request>[];
      final AiChatTurn turn = await chat(marks, <List<(String?, Object)>>[
        half,
        whole,
      ], sent: sent);
      expect(turn.text, 'full');
      expect(sent, hasLength(2));
      await expectLater(
        chat(marks, <List<(String?, Object)>>[half]),
        throwsA(cut()),
      );
      // 同一端点后面的另一个模型没发过标记：不受牵连。
      final AiChatTurn other = await chat(
        marks.copyWith(model: 'm-2'),
        <List<(String?, Object)>>[half],
      );
      expect(other.text, 'ha');
    });

    test('OpenAI：工具参数停在半截 JSON，第一次就判断流', () async {
      final List<http.Request> sent = <http.Request>[];
      await expectLater(
        chat(
          _provider(
            AiWireProtocol.openAiCompatible,
            baseUrl: 'https://cut-tool.example/v1',
          ),
          <List<(String?, Object)>>[
            <(String?, Object)>[openAiCall('{"q": "trun')],
          ],
          sent: sent,
        ),
        throwsA(cut()),
      );
      expect(sent, hasLength(kAiChatMaxAttempts));
    });

    test('Anthropic：tool_use 没关上就结束，绝不拿空的 {} 当参数', () async {
      final AiProviderConfig claude = _provider(
        AiWireProtocol.anthropicMessages,
        baseUrl: 'https://cut-claude.example',
      );
      for (final List<(String?, Object)> reply in <List<(String?, Object)>>[
        <(String?, Object)>[messageStart, toolStart],
        <(String?, Object)>[messageStart, toolStart, toolJson('{"q":"in')],
        <(String?, Object)>[
          messageStart,
          toolStart,
          toolUseStop,
          event('message_stop'),
        ],
      ]) {
        await expectLater(
          chat(claude, <List<(String?, Object)>>[reply]),
          throwsA(cut()),
        );
      }
    });

    test('Anthropic：漏发 content_block_stop 但参数是整的，照常解出参数', () async {
      final AiChatTurn turn = await chat(
        _provider(
          AiWireProtocol.anthropicMessages,
          baseUrl: 'https://no-block-stop.example',
        ),
        <List<(String?, Object)>>[
          <(String?, Object)>[
            messageStart,
            toolStart,
            toolJson('{"q":"x"}'),
            toolUseStop,
          ],
        ],
      );
      expect(turn.toolCalls.single.arguments, <String, Object?>{'q': 'x'});
    });

    test('Gemini：发过 finishReason 之后缺了它就是断流；提示词被拦算正常收尾', () async {
      final AiProviderConfig gemini = _provider(
        AiWireProtocol.geminiGenerateContent,
        baseUrl: 'https://cut-gemini.example/v1beta',
      );
      (String?, Object) text(String value, {String? finish}) => (
        null,
        <String, Object?>{
          'candidates': <Object?>[
            <String, Object?>{
              'content': <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': value},
                ],
              },
              'finishReason': ?finish,
            },
          ],
        },
      );
      await chat(gemini, <List<(String?, Object)>>[
        <(String?, Object)>[text('ok', finish: 'STOP')],
      ]);
      await expectLater(
        chat(gemini, <List<(String?, Object)>>[
          <(String?, Object)>[text('cut')],
        ]),
        throwsA(cut()),
      );
      await expectLater(
        chat(gemini, <List<(String?, Object)>>[
          <(String?, Object)>[
            (
              null,
              <String, Object?>{
                'promptFeedback': <String, Object?>{'blockReason': 'SAFETY'},
              },
            ),
          ],
        ]),
        throwsA(_failure('empty_response')),
      );
    });

    test('断在一个事件中间（没有收尾空行、数据解不开）按断流重试', () async {
      await expectLater(
        retryClient(
          _sseUpstream(<http.Request>[], (_) => 'data: {"choices":[{"del'),
        ).complete(
          provider: _provider(
            AiWireProtocol.openAiCompatible,
            baseUrl: 'https://cut-event.example/v1',
          ),
          messages: const <AiChatMessage>[AiChatMessage.user('hi')],
        ),
        throwsA(cut()),
      );
    });
  });
}
