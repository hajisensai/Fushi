// BUG-6365：思考把输出额度用光（output_limit）原先一律当「回复不合格」交给重试循环，
// 转录校对还会跳过这批接着发下一批——推理设置有问题时每次请求都按输出上限计费、
// 一直发到整份稿子发完。连续两次就整次停下。
import 'dart:convert';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/ai_rate_limiter.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final AiProviderConfig _provider = AiProviderConfig(
  id: 'p',
  presetId: 'custom',
  name: 'P',
  baseUrl: Uri.parse('https://api.example.com/v1'),
  apiKey: 'k',
  model: 'm',
  protocol: AiWireProtocol.openAiCompatible,
);

Map<String, Object?> _body(String content, String stop) => <String, Object?>{
  'choices': <Object?>[
    <String, Object?>{
      'message': <String, Object?>{'role': 'assistant', 'content': content},
      'finish_reason': stop,
    },
  ],
};

/// 按顺序回 [replies]（`null` = 空正文 + `length` 截断）。
({AiChatTextCompleter completer, List<int> sent}) _completer(
  List<String?> replies,
) {
  final List<int> sent = <int>[];
  final AiChatClient client = AiChatClient(
    feature: AiFeature.subtitleProofread,
    rateLimiter: AiRateLimiter(),
    client: MockClient((http.Request request) async {
      final String? reply = replies[sent.length];
      sent.add(sent.length);
      return http.Response(
        jsonEncode(reply == null ? _body('', 'length') : _body(reply, 'stop')),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }),
  );
  addTearDown(client.close);
  return (
    completer: AiChatTextCompleter(client: client, provider: _provider),
    sent: sent,
  );
}

void main() {
  test('单独一次 output_limit 仍是空回复，交给重试循环', () async {
    final ({AiChatTextCompleter completer, List<int> sent}) c = _completer(
      <String?>[null, 'ok', null],
    );
    expect((await c.completer.complete('a')).text, isEmpty);
    expect((await c.completer.complete('b')).text, 'ok');
    // 中间拿到过正文：计数清零，这次仍只是空回复。
    expect((await c.completer.complete('c')).text, isEmpty);
    expect(c.sent, hasLength(3));
  });

  test('连续两次 output_limit → 抛 output_limit，整次停下', () async {
    final ({AiChatTextCompleter completer, List<int> sent}) c = _completer(
      <String?>[null, null, 'never sent'],
    );
    expect((await c.completer.complete('a')).text, isEmpty);
    await expectLater(
      c.completer.complete('b'),
      throwsA(
        isA<SubtitleAiRequestFailure>().having(
          (SubtitleAiRequestFailure f) => f.reason,
          'reason',
          kAiOutputLimitCode,
        ),
      ),
    );
    expect(c.sent, hasLength(2));
  });
}
