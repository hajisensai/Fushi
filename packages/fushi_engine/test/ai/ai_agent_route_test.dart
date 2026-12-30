import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// 外部 AI 的选择：存储与解析，以及发请求的出口（`AiChatClient`）对每个功能的核对。
final AiProviderConfig _provider = AiProviderConfig(
  id: 'p1',
  presetId: 'openai',
  name: 'Fake',
  baseUrl: Uri.parse('https://example.invalid/v1'),
  apiKey: 'k',
  model: 'm',
);

class _Counter {
  int requests = 0;

  AiChatClient client(AiFeature feature) =>
      AiChatClient(feature: feature, client: _mock());

  AiChatClient unbound() => AiChatClient.unbound(client: _mock());

  http.Client _mock() => MockClient((http.Request request) async {
    requests++;
    return http.Response(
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
  });
}

const List<AiChatMessage> _messages = <AiChatMessage>[
  AiChatMessage.system('Judge it.'),
  AiChatMessage.user('{"title":"A"}'),
];

AiCallContext _external({Map<String, AiRoute> routes = const {}}) =>
    AiCallContext(origin: CtlCallOrigin.cli, op: 'x.y', routes: routes);

List<Map<String, Object?>> _page(AiCallContext context) =>
    (context.pending.page()['aiPending']! as List<Object?>)
        .cast<Map<String, Object?>>();

void main() {
  test('解析顺序：本次 > 这个功能 > 全部 > 未决定；存储往返', () {
    const AiAgentRoutes none = AiAgentRoutes();
    expect(none.resolve(AiFeature.mangaAudio), isNull);
    expect(none.toJson(), '');
    final AiAgentRoutes routes = none
        .withFallback(AiRoute.agent)
        .withFeature(AiFeature.acquire, AiRoute.api);
    expect(routes.resolve(AiFeature.mangaAudio), AiRoute.agent);
    expect(routes.resolve(AiFeature.acquire), AiRoute.api);
    expect(jsonDecode(routes.toJson()), <String, Object?>{
      '_default': 'agent',
      'videoAcquire': 'api',
    });
    final AiAgentRoutes back = AiAgentRoutes.fromJson(routes.toJson());
    expect(back.toJson(), routes.toJson());
    expect(back.changedKeys(none), <String>['_default', 'videoAcquire']);
    expect(
      routes.withFeature(AiFeature.acquire, null).resolve(AiFeature.acquire),
      AiRoute.agent,
    );
  });

  test('坏内容当没决定，不认识的键和值丢掉', () {
    expect(AiAgentRoutes.fromJson('{oops').isEmpty, isTrue);
    expect(AiAgentRoutes.fromJson('[1]').isEmpty, isTrue);
    expect(
      AiAgentRoutes.fromJson('{"_default":"maybe","gone":"api"}').isEmpty,
      isTrue,
    );
  });

  test('每个功能都登记了路径，或写明做不了', () {
    for (final AiFeature feature in AiFeature.values) {
      final AiFeatureAgentPath path = aiFeatureAgentPathOf(feature);
      expect(
        path.isAvailable ? path.ops : <String>[path.unavailableReason!],
        isNotEmpty,
        reason: feature.storageKey,
      );
      expect(aiFeatureSends(feature), isNotEmpty);
    }
  });

  for (final AiFeature feature in AiFeature.values) {
    group('出口核对 ${feature.storageKey}', () {
      final String key = feature.storageKey;
      late _Counter counter;
      setUp(() => counter = _Counter());

      Future<Object> ask(AiCallContext? context) => AiCallContext.runIn(
        context,
        () => counter
            .client(feature)
            .complete(provider: _provider, messages: _messages),
      ).then<Object>((String s) => s, onError: (Object e) => e);

      test('没选过：不发请求，抛漏声明', () async {
        expect(await ask(_external()), isA<AiRouteUndeclaredException>());
        expect(counter.requests, 0);
      });

      test('选了外部 AI：不发请求，问题和输入留给外部 AI', () async {
        final AiCallContext context = _external(
          routes: <String, AiRoute>{key: AiRoute.agent},
        );
        final Object result = await ask(context);
        expect(result, isA<AiChatFailure>());
        expect((result as AiChatFailure).handedToAgent, isTrue);
        expect(counter.requests, 0);
        final Map<String, Object?> item = _page(context).single;
        expect(item['feature'], key);
        expect(
          (context.pending.page()['aiPendingInfo']!
              as Map<String, Object?>)['questions'],
          <String, Object?>{item['question']! as String: 'Judge it.'},
        );
        expect((item['input']! as Map<String, Object?>)['data'], <Object?>[
          <String, Object?>{'title': 'A'},
        ]);
      });

      test('选了 API、app 自己、内置助手：照常发', () async {
        expect(
          await ask(_external(routes: <String, AiRoute>{key: AiRoute.api})),
          'ok',
        );
        expect(await ask(null), 'ok');
        expect(await ask(AiCallContext(origin: CtlCallOrigin.assistant)), 'ok');
        expect(counter.requests, 3);
      });
    });
  }

  test('只许可了一个功能，另一个照样拦下', () async {
    final _Counter counter = _Counter();
    await expectLater(
      _external(routes: <String, AiRoute>{'mangaAudio': AiRoute.api}).run(
        () => counter
            .client(AiFeature.mangaOcr)
            .complete(provider: _provider, messages: _messages),
      ),
      throwsA(isA<AiRouteUndeclaredException>()),
    );
    expect(counter.requests, 0);
  });

  test('操作漏了声明：流程吞掉异常退回规则，操作照样报错、不发请求', () async {
    final _Counter counter = _Counter();
    // 与补字幕、刮削同样的写法：问不到 AI 就当没答案。
    final CtlRoute undeclared = CtlRoute.post('/x', (CtlCall call) async {
      try {
        await counter
            .client(AiFeature.videoSearch)
            .complete(provider: _provider, messages: _messages);
      } on Object {
        // 退回规则结果。
      }
      return <String, Object?>{'ok': true};
    });
    Future<Object?> call(CtlCallOrigin origin) => undeclared.invoke(
      CtlCall(
        method: 'POST',
        path: '/x',
        body: const <String, Object?>{},
        origin: origin,
      ),
    );
    await expectLater(
      call(CtlCallOrigin.cli),
      throwsA(isA<AiRouteUndeclaredException>()),
    );
    expect(counter.requests, 0);
    await call(CtlCallOrigin.app);
    expect(counter.requests, 1);
  });

  test('测试连接单独放行；没绑功能的客户端不能拿来发别的', () async {
    final _Counter counter = _Counter();
    await _external().run(() => counter.unbound().ping(_provider));
    expect(counter.requests, 1);
    await expectLater(
      _external().run(
        () => counter.unbound().complete(
          provider: _provider,
          messages: _messages,
        ),
      ),
      throwsA(isA<AiRouteUndeclaredException>()),
    );
    expect(counter.requests, 1);
  });

  test('AiAskTarget 给出这一问的目标和写回操作', () async {
    final AiCallContext context = _external(
      routes: <String, AiRoute>{'videoIdentify': AiRoute.agent},
    );
    await context.run(
      () => aiVideoIdentityAskTarget(workId: 'w1', title: 'T').run(
        () => _Counter()
            .client(AiFeature.videoIdentify)
            .complete(provider: _provider, messages: _messages)
            .then<void>((_) {}, onError: (Object _) {}),
      ),
    );
    final Map<String, Object?> item = _page(context).single;
    expect((item['input']! as Map<String, Object?>)['subject'], isNotNull);
    expect(
      <Object?>[
        for (final Object? w in item['writeBack']! as List<Object?>)
          (w! as Map<String, Object?>)['op'],
      ],
      <String>['video.work.candidates', 'video.work.identify'],
    );
  });

  test('排队的工作带着提交时的上下文；app 后台任务不继承', () async {
    final AiCallContext api = _external(
      routes: <String, AiRoute>{'mangaOcr': AiRoute.api},
    );
    late AiPermission Function() queued;
    late AiPermission background;
    api.run(() {
      queued = AiCallContext.bound(
        () => AiCallContext.permissionFor('mangaOcr'),
      );
      background = AiCallContext.detached(
        () => AiCallContext.permissionFor('mangaOcr'),
      );
    });
    expect(background, AiPermission.unrestricted);
    // 在另一次外部调用的收尾里才轮到它跑。
    expect(_external().run(queued), AiPermission.api);
  });
}
