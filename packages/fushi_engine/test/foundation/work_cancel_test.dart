import 'dart:async';

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/foundation/work_cancel.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('不在可取消的工作里没有信号；没给信号就照常跑', () async {
    expect(currentWorkCancelled, isNull);
    await runCancellableWork(null, () async {
      expect(currentWorkCancelled, isNull);
    });
  });

  test('嵌套：外层或内层取消都算取消', () async {
    for (final bool cancelOuter in <bool>[true, false]) {
      final WorkCancelToken outer = WorkCancelToken();
      final WorkCancelToken inner = WorkCancelToken();
      bool seen = false;
      await runCancellableWork(
        outer.whenCancelled,
        () => runCancellableWork(inner.whenCancelled, () async {
          unawaited(currentWorkCancelled!.then((_) => seen = true));
          await pumpEventQueue();
          expect(seen, isFalse);
          (cancelOuter ? outer : inner).cancel();
          await pumpEventQueue();
        }),
      );
      expect(seen, isTrue);
    }
  });

  test('请求还没应答时取消：客户端立刻以「已取消」收场', () async {
    final WorkCancelToken token = WorkCancelToken();
    final Completer<void> sent = Completer<void>();
    final Future<String> answer = runCancellableWork(
      token.whenCancelled,
      () async {
        final AiChatClient client = AiChatClient(
          feature: AiFeature.libraryOrganize,
          cancelled: currentWorkCancelled,
          client: MockClient((http.Request request) {
            sent.complete();
            return Completer<http.Response>().future;
          }),
        );
        return client.complete(
          provider: AiProviderConfig(
            id: 'p',
            presetId: 'openai',
            name: 'p',
            baseUrl: Uri.parse('https://example.invalid/v1'),
            model: 'm',
            apiKey: 'k',
          ),
          messages: const <AiChatMessage>[AiChatMessage.user('q')],
        );
      },
    );
    final Future<void> expectation = expectLater(
      answer,
      throwsA(
        isA<AiChatFailure>().having(
          (AiChatFailure e) => e.message,
          'message',
          kAiCancelledCode,
        ),
      ),
    );
    await sent.future;
    token.cancel();
    await expectation.timeout(const Duration(seconds: 5));
  });
}
