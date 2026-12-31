// 拍板 pr4327-ask1（选 a）：AI chat 请求一律流式，判活只看「多久没收到字节」，替掉
// 按「最低生成速度 × 输出上限」推算的整体时限（BUG-5467 / #5263 的后续）。
//
// 断言的是判活规则本身：慢但一直在吐字的模型不会被掐断（不论写多久）；第一口输出
// 之前沉默超过起步宽限、输出之间停顿超过空闲上限才报 timeout，且不重发；心跳注释
// 也算活着；一声不吭思考的模型第一口输出前按输出上限放宽；取消即时。
import 'dart:async';
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final AiProviderConfig _local = AiProviderConfig(
  id: 'p',
  presetId: 'lmstudio',
  name: 'p',
  baseUrl: Uri.parse('http://127.0.0.1:8888/v1'),
  model: 'm',
  protocol: AiWireProtocol.openAiCompatible,
);

/// OpenAI 官方推理模型：思考在服务端、流里什么也不吐。
final AiProviderConfig _silentThinker = AiProviderConfig(
  id: 'o',
  presetId: 'openai',
  name: 'o',
  baseUrl: Uri.parse('https://api.openai.com/v1'),
  apiKey: 'sk-test',
  model: 'gpt-5',
  protocol: AiWireProtocol.openAiCompatible,
);

/// Anthropic 官方（Claude 5 / Opus 4.7 起思考显示默认 `omitted`）。
final AiProviderConfig _claude = AiProviderConfig(
  id: 'c',
  presetId: 'anthropic',
  name: 'c',
  baseUrl: Uri.parse('https://api.anthropic.com'),
  apiKey: 'sk-ant-test',
  model: 'claude-opus-5-5',
  protocol: AiWireProtocol.anthropicMessages,
);

String _anthropicEvent(String type, Map<String, Object?> data) =>
    'event: $type\ndata: ${jsonEncode(<String, Object?>{'type': type, ...data})}\n\n';

/// 应答头永远不来的上游：请求带中止触发器（[http.Abortable]）时等它触发，记下
/// [aborted] 并以 [http.RequestAbortedException] 收场——与 `IOClient` 对中止的
/// 处理一致；不带触发器的请求就一直挂着（连接断不掉）。
class _NeverAnswers {
  final List<http.BaseRequest> sent = <http.BaseRequest>[];
  bool aborted = false;

  http.Client get client => MockClient.streaming((
    http.BaseRequest request,
    http.ByteStream body,
  ) async {
    sent.add(request);
    if (request case http.Abortable(:final Future<void> abortTrigger?)) {
      await abortTrigger;
      aborted = true;
      throw http.RequestAbortedException(request.url);
    }
    return Completer<http.StreamedResponse>().future;
  });
}

final AiProviderConfig _relayProvider = AiProviderConfig.interconnectHost(
  id: 'r',
  name: 'r',
  relay: const AiRelayTarget(hostId: 'host-1'),
);

const List<AiChatMessage> _messages = <AiChatMessage>[AiChatMessage.user('hi')];

String _delta(String text) =>
    'data: ${jsonEncode(<String, Object?>{
      'choices': <Object?>[
        <String, Object?>{
          'index': 0,
          'delta': <String, Object?>{'content': text},
        },
      ],
    })}\n\n';

final String _finish =
    'data: ${jsonEncode(<String, Object?>{
      'choices': <Object?>[
        <String, Object?>{'index': 0, 'delta': <String, Object?>{}, 'finish_reason': 'stop'},
      ],
    })}\n\ndata: [DONE]\n\n';

/// 一段按 [script] 吐 SSE 的假上游：每项是「等多久 → 写什么」，[sent] 记请求数，
/// [cancelled] 在应答流被取消（客户端断开）时置位。
class _Upstream {
  _Upstream(this.script);

  final List<(Duration, String)> script;
  final List<http.BaseRequest> sent = <http.BaseRequest>[];
  bool cancelled = false;

  http.Client get client => MockClient.streaming((
    http.BaseRequest request,
    http.ByteStream body,
  ) async {
    sent.add(request);
    late final StreamController<List<int>> out;
    Timer? pending;
    int next = 0;
    void step() {
      if (next >= script.length) {
        out.close();
        return;
      }
      final (Duration wait, String text) = script[next++];
      pending = Timer(wait, () {
        out.add(utf8.encode(text));
        step();
      });
    }

    out = StreamController<List<int>>(
      onListen: step,
      onCancel: () {
        cancelled = true;
        pending?.cancel();
      },
    );
    return http.StreamedResponse(
      out.stream,
      200,
      headers: const <String, String>{'content-type': 'text/event-stream'},
    );
  });
}

/// 在虚拟时间里推进 [elapse]，返回 [future] 的结果或抛出的错误（没完成为 null）。
Object? _settle(FakeAsync async, Future<Object?> future, Duration elapse) {
  Object? outcome;
  future.then<void>(
    (Object? value) {
      outcome = value;
    },
    onError: (Object error) {
      outcome = error;
    },
  );
  async.elapse(elapse);
  return outcome;
}

Matcher _failure(String code) => isA<AiChatFailure>().having(
  (AiChatFailure f) => f.message,
  'message',
  code,
);

/// 互联通道的假出口：记下每次调用给的时限，应答由测试决定何时给。
class _RecordingRelay implements AiRelayTransport {
  final List<(Duration, Duration)> timeouts = <(Duration, Duration)>[];
  final List<Future<void>?> cancels = <Future<void>?>[];
  final Completer<Map<String, Object?>> reply =
      Completer<Map<String, Object?>>();

  @override
  Future<Map<String, Object?>> post(
    String hostId,
    String path,
    Map<String, Object?> body, {
    required Duration timeout,
    required Duration idleTimeout,
    Future<void>? cancelled,
  }) {
    timeouts.add((timeout, idleTimeout));
    cancels.add(cancelled);
    return reply.future;
  }
}

void main() {
  test('一声不吭思考的宽限 = 起步宽限 + 按最低速度想满输出上限的时间', () {
    expect(aiChatSilentThinkingAllowance(0), kAiChatStartAllowance);
    expect(
      aiChatSilentThinkingAllowance(2048),
      kAiChatStartAllowance +
          const Duration(
            milliseconds: 2048 * 1000 ~/ kAiChatMinTokensPerSecond,
          ),
    );
  });

  test('慢模型一直在吐字：写半小时也照常拿到，没有整体时限', () {
    fakeAsync((FakeAsync async) {
      // 每 40 秒一个字、共 45 个字 = 30 分钟，远超旧规则下 512 上限的整体时限。
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        for (int i = 0; i < 45; i++) (const Duration(seconds: 40), _delta('字')),
        (const Duration(seconds: 1), _finish),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      final Object? outcome = _settle(
        async,
        client.complete(provider: _local, messages: _messages, maxTokens: 512),
        const Duration(minutes: 31),
      );
      expect(outcome, '字' * 45);
      expect(upstream.sent, hasLength(1));
      client.close();
    });
  });

  test('第一口输出前沉默超过起步宽限：报 timeout，不重发，断开连接', () {
    fakeAsync((FakeAsync async) {
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        (kAiChatStartAllowance + const Duration(seconds: 1), _delta('late')),
        (Duration.zero, _finish),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      final Object? outcome = _settle(
        async,
        client.complete(provider: _local, messages: _messages, maxTokens: 8192),
        kAiChatStartAllowance + const Duration(minutes: 10),
      );
      expect(outcome, _failure(kAiTimeoutCode));
      expect((outcome! as AiChatFailure).isTransient, isFalse);
      expect(upstream.sent, hasLength(1), reason: '超时不重发：重发只会从头再生成');
      expect(upstream.cancelled, isTrue, reason: '放弃的请求要断开连接');
      client.close();
    });
  });

  test('开始输出之后停顿超过空闲上限：报 timeout', () {
    fakeAsync((FakeAsync async) {
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        (const Duration(seconds: 1), _delta('half')),
        (kAiChatStreamIdleTimeout + const Duration(seconds: 1), _delta('x')),
        (Duration.zero, _finish),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      final Object? outcome = _settle(
        async,
        client.complete(provider: _local, messages: _messages),
        const Duration(minutes: 10),
      );
      expect(outcome, _failure(kAiTimeoutCode));
      expect(upstream.sent, hasLength(1));
      client.close();
    });
  });

  test('第一口输出前服务端发 SSE 注释心跳：一直算活着', () {
    fakeAsync((FakeAsync async) {
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        // 读入超长提示词 10 分钟，期间每 30 秒一个心跳注释。
        for (int i = 0; i < 20; i++)
          (const Duration(seconds: 30), ': keep-alive\n\n'),
        (const Duration(seconds: 30), _delta('ok')),
        (Duration.zero, _finish),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      final Object? outcome = _settle(
        async,
        client.complete(provider: _local, messages: _messages),
        const Duration(minutes: 12),
      );
      expect(outcome, 'ok');
    });
  });

  test('一声不吭思考的模型：第一口输出前按输出上限放宽，之后照常按空闲上限', () {
    fakeAsync((FakeAsync async) {
      const Duration thinking = Duration(minutes: 5);
      expect(thinking, greaterThan(kAiChatStartAllowance));
      expect(thinking, lessThan(aiChatSilentThinkingAllowance(8192)));
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        (thinking, _delta('answer')),
        (Duration.zero, _finish),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      final Object? outcome = _settle(
        async,
        client.complete(
          provider: _silentThinker,
          messages: _messages,
          maxTokens: 8192,
        ),
        const Duration(minutes: 6),
      );
      expect(outcome, 'answer');

      // 同一个模型思考超过输出上限能撑的时长：报 timeout。
      final _Upstream stuck = _Upstream(<(Duration, String)>[
        (
          aiChatSilentThinkingAllowance(512) + const Duration(seconds: 1),
          _delta('late'),
        ),
      ]);
      final AiChatClient stuckClient = AiChatClient(
        feature: AiFeature.agent,
        client: stuck.client,
        rateLimiter: AiRateLimiter(),
      );
      expect(
        _settle(
          async,
          stuckClient.complete(
            provider: _silentThinker,
            messages: _messages,
            maxTokens: 512,
          ),
          aiChatSilentThinkingAllowance(512) + const Duration(minutes: 1),
        ),
        _failure(kAiTimeoutCode),
      );
      client.close();
      stuckClient.close();
    });
  });

  test('应答头还没到就超时 / 被 close()：经中止触发器真正断开连接，不只是不再等', () {
    fakeAsync((FakeAsync async) {
      final _NeverAnswers hung = _NeverAnswers();
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: hung.client,
        rateLimiter: AiRateLimiter(),
      );
      expect(
        _settle(
          async,
          client.complete(provider: _local, messages: _messages),
          kAiChatStartAllowance + const Duration(seconds: 1),
        ),
        _failure(kAiTimeoutCode),
      );
      expect(hung.aborted, isTrue, reason: '挂着不回的连接要断开，不能一直占着');

      final _NeverAnswers hungList = _NeverAnswers();
      final AiChatClient lister = AiChatClient(
        feature: AiFeature.agent,
        client: hungList.client,
        rateLimiter: AiRateLimiter(),
      );
      expect(
        _settle(
          async,
          lister.listModels(_local),
          kAiChatStartAllowance * kAiChatMaxAttempts +
              const Duration(minutes: 5),
        ),
        _failure(kAiTimeoutCode),
      );
      expect(hungList.sent, isNotEmpty);
      expect(hungList.aborted, isTrue, reason: '非流式的小请求超时同样要断开');

      final _NeverAnswers cancelled = _NeverAnswers();
      final AiChatClient closing = AiChatClient(
        feature: AiFeature.agent,
        client: cancelled.client,
        rateLimiter: AiRateLimiter(),
      );
      Object? outcome;
      closing
          .complete(provider: _local, messages: _messages)
          .then<void>(
            (String _) {},
            onError: (Object error) {
              outcome = error;
            },
          );
      async.elapse(const Duration(seconds: 5));
      closing.close();
      async.flushMicrotasks();
      expect(outcome, _failure(kAiCancelledCode));
      expect(cancelled.aborted, isTrue, reason: '注入的 client 不归它关，在途请求也要断开');
      client.close();
      lister.close();
    });
  });

  test('Claude 的 omitted 思考：开头一个空 thinking_delta 后长时间沉默，不算超时', () {
    fakeAsync((FakeAsync async) {
      const Duration thinking = Duration(minutes: 5);
      expect(thinking, greaterThan(kAiChatStartAllowance));
      expect(thinking, lessThan(aiChatSilentThinkingAllowance(8192)));
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        (
          Duration.zero,
          _anthropicEvent('message_start', <String, Object?>{
            'message': <String, Object?>{
              'id': 'msg_1',
              'type': 'message',
              'role': 'assistant',
              'content': <Object?>[],
              'model': 'claude-opus-5-5',
              'stop_reason': null,
              'usage': <String, Object?>{
                'input_tokens': 10,
                'output_tokens': 1,
              },
            },
          }),
        ),
        (
          Duration.zero,
          _anthropicEvent('content_block_start', <String, Object?>{
            'index': 0,
            'content_block': <String, Object?>{
              'type': 'thinking',
              'thinking': '',
              'signature': '',
            },
          }),
        ),
        (
          Duration.zero,
          _anthropicEvent('content_block_delta', <String, Object?>{
            'index': 0,
            'delta': <String, Object?>{
              'type': 'thinking_delta',
              'thinking': '',
            },
          }),
        ),
        (
          thinking,
          _anthropicEvent('content_block_delta', <String, Object?>{
            'index': 0,
            'delta': <String, Object?>{
              'type': 'signature_delta',
              'signature': 'sig',
            },
          }),
        ),
        (
          Duration.zero,
          _anthropicEvent('content_block_stop', <String, Object?>{'index': 0}),
        ),
        (
          Duration.zero,
          _anthropicEvent('content_block_start', <String, Object?>{
            'index': 1,
            'content_block': <String, Object?>{'type': 'text', 'text': ''},
          }),
        ),
        (
          Duration.zero,
          _anthropicEvent('content_block_delta', <String, Object?>{
            'index': 1,
            'delta': <String, Object?>{'type': 'text_delta', 'text': 'answer'},
          }),
        ),
        (
          Duration.zero,
          _anthropicEvent('content_block_stop', <String, Object?>{'index': 1}),
        ),
        (
          Duration.zero,
          _anthropicEvent('message_delta', <String, Object?>{
            'delta': <String, Object?>{'stop_reason': 'end_turn'},
            'usage': <String, Object?>{'output_tokens': 40},
          }),
        ),
        (Duration.zero, _anthropicEvent('message_stop', <String, Object?>{})),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      expect(
        _settle(
          async,
          client.complete(
            provider: _claude,
            messages: _messages,
            maxTokens: 8192,
          ),
          const Duration(minutes: 6),
        ),
        'answer',
      );
      expect(upstream.sent, hasLength(1));
      client.close();
    });
  });

  test('close()：在途的流立刻以 cancelled 收场并断开，不等模型写完', () {
    fakeAsync((FakeAsync async) {
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        for (int i = 0; i < 100; i++) (const Duration(seconds: 5), _delta('x')),
      ]);
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
      );
      Object? outcome;
      client
          .complete(provider: _local, messages: _messages, maxTokens: 8192)
          .then<void>(
            (String value) {
              outcome = value;
            },
            onError: (Object error) {
              outcome = error;
            },
          );
      async.elapse(const Duration(seconds: 12));
      expect(outcome, isNull);
      client.close();
      async.flushMicrotasks();
      expect(outcome, _failure(kAiCancelledCode));
      expect(upstream.cancelled, isTrue);
      async.elapse(const Duration(minutes: 20));
      expect(upstream.sent, hasLength(1));
    });
  });

  test('构造时给的取消信号一完成：在途请求立刻 cancelled，之后的请求也不再发出', () {
    fakeAsync((FakeAsync async) {
      final _Upstream upstream = _Upstream(<(Duration, String)>[
        for (int i = 0; i < 100; i++) (const Duration(seconds: 5), _delta('x')),
      ]);
      final Completer<void> cancel = Completer<void>();
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: upstream.client,
        rateLimiter: AiRateLimiter(),
        cancelled: cancel.future,
      );
      final Future<String> first = client.complete(
        provider: _local,
        messages: _messages,
      );
      Object? outcome;
      first.then<void>(
        (String value) {
          outcome = value;
        },
        onError: (Object error) {
          outcome = error;
        },
      );
      async.elapse(const Duration(seconds: 12));
      expect(outcome, isNull);
      cancel.complete();
      async.flushMicrotasks();
      expect(outcome, _failure(kAiCancelledCode));
      expect(
        _settle(
          async,
          client.complete(provider: _local, messages: _messages),
          Duration.zero,
        ),
        _failure(kAiCancelledCode),
      );
      async.elapse(const Duration(minutes: 20));
      expect(upstream.sent, hasLength(1));
    });
  });

  test('互联主机提供商：应答头按老主机的整体时限等、应答体按空闲上限判活，close() 传给通道', () {
    fakeAsync((FakeAsync async) {
      final _RecordingRelay relay = _RecordingRelay();
      final AiChatClient client = AiChatClient(
        feature: AiFeature.agent,
        client: MockClient((http.Request request) async {
          fail('relay provider must not call an upstream directly');
        }),
        rateLimiter: AiRateLimiter(),
        relayTransport: relay,
      );
      Object? outcome;
      client
          .complete(
            provider: _relayProvider,
            messages: _messages,
            maxTokens: 8192,
          )
          .then<void>(
            (String value) {
              outcome = value;
            },
            onError: (Object error) {
              outcome = error;
            },
          );
      async.flushMicrotasks();
      expect(relay.timeouts, <(Duration, Duration)>[
        (aiRelayRequestDeadline(8192), kAiRelayIdleTimeout),
      ]);
      // 心跳间隔要比判活上限短得多，一两次抖动不至于误判。
      expect(
        kAiRelayHeartbeatInterval * 3,
        lessThanOrEqualTo(kAiRelayIdleTimeout),
      );
      // 主机只按封顶值发，时限也只按封顶值算。
      expect(
        aiRelayRequestDeadline(kAiRelayMaxTokensCap * 4),
        aiRelayRequestDeadline(kAiRelayMaxTokensCap),
      );

      bool cancelSeen = false;
      relay.cancels.single!.then((_) => cancelSeen = true);
      client.close();
      async.flushMicrotasks();
      expect(cancelSeen, isTrue);
      expect(outcome, _failure(kAiCancelledCode));
    });
  });
}
