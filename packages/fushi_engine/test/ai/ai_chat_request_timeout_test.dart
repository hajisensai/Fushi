// BUG-5467 的同类：一次 chat 请求等多久，全仓只有一条规则——按这次请求的输出上限
// 推（`aiChatRequestDeadline`）。以前所有请求共用 90 秒，输出上限 8192 的有声书选角
// 在本地模型上必然超时，超时又被报成 network_error 整块重生成三次；在调用点单独
// 放宽则漏掉互联主机那一侧，取消还得等这一次请求自己结束。
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/ai/ai_relay.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final AiProviderConfig _provider = AiProviderConfig(
  id: 'p',
  presetId: 'lmstudio',
  name: 'p',
  baseUrl: Uri.parse('http://127.0.0.1:8888/v1'),
  model: 'm',
  protocol: AiWireProtocol.openAiCompatible,
);

final AiProviderConfig _relayProvider = AiProviderConfig.interconnectHost(
  id: 'r',
  name: 'r',
  relay: const AiRelayTarget(hostId: 'host-1'),
);

http.Response _ok() => http.Response(
  jsonEncode(<String, Object?>{
    'choices': <Object?>[
      <String, Object?>{
        'message': <String, Object?>{'content': '[]'},
        'finish_reason': 'stop',
      },
    ],
  }),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

/// 过了 [after] 才回一条正常应答的「慢模型」；[sent] 记发出的请求数。
AiChatClient _slowClient(Duration after, List<http.Request> sent) =>
    AiChatClient(
      client: MockClient((http.Request request) async {
        sent.add(request);
        await Future<void>.delayed(after);
        return _ok();
      }),
      rateLimiter: AiRateLimiter(),
    );

const List<AiChatMessage> _messages = <AiChatMessage>[AiChatMessage.user('hi')];

/// 互联通道的假出口：记下每次调用给的时限，应答由测试决定何时给。
class _RecordingRelay implements AiRelayTransport {
  final List<Duration> timeouts = <Duration>[];
  final List<Future<void>?> cancels = <Future<void>?>[];
  final Completer<Map<String, Object?>> reply =
      Completer<Map<String, Object?>>();

  @override
  Future<Map<String, Object?>> post(
    String hostId,
    String path,
    Map<String, Object?> body, {
    required Duration timeout,
    Future<void>? cancelled,
  }) {
    timeouts.add(timeout);
    cancels.add(cancelled);
    return reply.future;
  }
}

/// 在虚拟时间里跑 [body]，返回它的结果或抛出的错误。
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

void main() {
  test('时限 = 起步宽限 + 按最低生成速度写满输出上限的时间', () {
    expect(aiChatRequestDeadline(0), kAiChatStartAllowance);
    expect(
      aiChatRequestDeadline(2048),
      kAiChatStartAllowance +
          const Duration(
            milliseconds: 2048 * 1000 ~/ kAiChatMinTokensPerSecond,
          ),
    );
    // 有声书选角一块的上限 8192：本地 14B（约 15 token/s）九分钟出头写完，装得下。
    expect(
      aiChatRequestDeadline(8192),
      greaterThan(const Duration(seconds: 8192 ~/ 15)),
    );
    expect(
      aiChatRequestDeadline(8192),
      greaterThan(aiChatRequestDeadline(2048)),
    );
  });

  test('模型慢但在时限内：正常拿到，不被 90 秒掐断', () {
    fakeAsync((FakeAsync async) {
      final List<http.Request> sent = <http.Request>[];
      final AiChatClient client = _slowClient(const Duration(minutes: 9), sent);
      final Object? outcome = _settle(
        async,
        client.complete(
          provider: _provider,
          messages: _messages,
          maxTokens: 8192,
        ),
        const Duration(minutes: 10),
      );
      expect(outcome, '[]');
      expect(sent, hasLength(1));
      client.close();
    });
  });

  test('超过时限：报 timeout，不当成网络抖动重发', () {
    fakeAsync((FakeAsync async) {
      final List<http.Request> sent = <http.Request>[];
      final AiChatClient client = _slowClient(const Duration(hours: 5), sent);
      final Object? outcome = _settle(
        async,
        client.complete(
          provider: _provider,
          messages: _messages,
          maxTokens: 512,
        ),
        aiChatRequestDeadline(512) + const Duration(minutes: 30),
      );
      expect(outcome, isA<AiChatFailure>());
      final AiChatFailure failure = outcome! as AiChatFailure;
      expect(failure.message, kAiTimeoutCode);
      expect(failure.isTransient, isFalse);
      expect(sent, hasLength(1), reason: '超时不重发：重发只会把同一份回复从头再生成');
      client.close();
    });
  });

  test('close()：在途请求立刻以 cancelled 收场，不等模型写完', () {
    fakeAsync((FakeAsync async) {
      final List<http.Request> sent = <http.Request>[];
      final AiChatClient client = _slowClient(const Duration(minutes: 9), sent);
      Object? outcome;
      client
          .complete(provider: _provider, messages: _messages, maxTokens: 8192)
          .then<void>(
            (String value) {
              outcome = value;
            },
            onError: (Object error) {
              outcome = error;
            },
          );
      async.elapse(const Duration(seconds: 5));
      expect(outcome, isNull);
      client.close();
      async.flushMicrotasks();
      expect(
        outcome,
        isA<AiChatFailure>().having(
          (AiChatFailure f) => f.message,
          'message',
          kAiCancelledCode,
        ),
      );
      // 之后那次请求自己结束也不再有人看，更不会重发。
      async.elapse(const Duration(minutes: 20));
      expect(sent, hasLength(1));
    });
  });

  test('构造时给的取消信号一完成：在途请求立刻 cancelled，之后的请求也不再发出', () {
    fakeAsync((FakeAsync async) {
      final List<http.Request> sent = <http.Request>[];
      final Completer<void> cancel = Completer<void>();
      final AiChatClient client = AiChatClient(
        client: MockClient((http.Request request) async {
          sent.add(request);
          await Future<void>.delayed(const Duration(minutes: 9));
          return _ok();
        }),
        rateLimiter: AiRateLimiter(),
        cancelled: cancel.future,
      );
      Object? outcome;
      client
          .complete(provider: _provider, messages: _messages, maxTokens: 8192)
          .then<void>(
            (String value) {
              outcome = value;
            },
            onError: (Object error) {
              outcome = error;
            },
          );
      async.elapse(const Duration(seconds: 5));
      expect(outcome, isNull);
      cancel.complete();
      async.flushMicrotasks();
      expect(
        outcome,
        isA<AiChatFailure>().having(
          (AiChatFailure f) => f.message,
          'message',
          kAiCancelledCode,
        ),
      );
      Object? later;
      client
          .complete(provider: _provider, messages: _messages)
          .then<void>(
            (String value) {
              later = value;
            },
            onError: (Object error) {
              later = error;
            },
          );
      async.flushMicrotasks();
      expect(
        later,
        isA<AiChatFailure>().having(
          (AiChatFailure f) => f.message,
          'message',
          kAiCancelledCode,
        ),
      );
      async.elapse(const Duration(minutes: 20));
      expect(sent, hasLength(1));
    });
  });

  test('互联主机提供商：通道时限跟着输出上限走，close() 把取消传给通道', () {
    fakeAsync((FakeAsync async) {
      final _RecordingRelay relay = _RecordingRelay();
      final AiChatClient client = AiChatClient(
        client: MockClient((http.Request request) async => _ok()),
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
      expect(relay.timeouts, <Duration>[aiRelayRequestDeadline(8192)]);
      // 主机最多跑满每一轮的时限：本机不能比它先放弃。
      expect(
        aiRelayRequestDeadline(8192),
        greaterThanOrEqualTo(aiChatRequestDeadline(8192) * kAiChatMaxAttempts),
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
      expect(
        outcome,
        isA<AiChatFailure>().having(
          (AiChatFailure f) => f.message,
          'message',
          kAiCancelledCode,
        ),
      );
    });
  });
}
