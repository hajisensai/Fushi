import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// 「AI 那部分由谁做」的入口：没决定时处理器一步都不跑，决定按范围记住，只有外部 AI
/// 的调用受约束。
class _Host implements OpAiRouteHost {
  _Host({this.aiEnabled = true});

  @override
  bool aiEnabled;
  AiRoute? all;
  final Map<String, AiRoute> features = <String, AiRoute>{};
  final List<AiRouteChoice> choices = <AiRouteChoice>[];

  @override
  AiRoute? resolve(String feature, {AiRoute? once}) =>
      once ?? features[feature] ?? all;

  @override
  AiFeatureRouteInfo describe(String feature) => AiFeatureRouteInfo(
    sends: 'S $feature',
    provider: 'P',
    agentPath: const <String>['a.read', 'a.write'],
  );

  @override
  Future<void> remember(AiRouteChoice choice) async {
    choices.add(choice);
    switch (choice.scope) {
      case AiRouteScope.once:
        break;
      case AiRouteScope.feature:
        for (final String f in choice.features) {
          features[f] = choice.route;
        }
      case AiRouteScope.all:
        all = choice.route;
    }
  }
}

void main() {
  late _Host host;
  late int runs;
  late List<Map<String, AiRoute>> seen;

  setUp(() {
    host = _Host();
    runs = 0;
    seen = <Map<String, AiRoute>>[];
  });

  CtlRoute route(List<OpAiUse> uses, {OpAiRuntime? runtime}) =>
      CtlRoute.post('/x', (CtlCall call) async {
          runs++;
          final AiCallContext context = AiCallContext.current!;
          seen.add(context.routes);
          if (context.permissionOf('f') == AiPermission.agent) {
            context.pending.add(
              const AiPendingItem(
                feature: 'f',
                question: 'Q',
                input: <String, Object?>{'k': 1},
                writeBack: <Map<String, Object?>>[
                  <String, Object?>{'op': 'a.write'},
                ],
              ),
            );
          }
          return <String, Object?>{'done': true};
        })
        ..bindAiUses(OpAiGate(op: 'x.run', uses: uses, runtime: runtime))
        ..bindAiRouteHost(host);

  Future<Object?> call(
    CtlRoute route, {
    CtlCallOrigin origin = CtlCallOrigin.cli,
    Map<String, Object?> body = const <String, Object?>{},
  }) => route.invoke(
    CtlCall(method: 'POST', path: '/x', body: body, origin: origin),
  );

  Matcher fails(String code) =>
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code));

  const List<OpAiUse> primary = <OpAiUse>[OpAiUse.primary('f')];
  const List<OpAiUse> assist = <OpAiUse>[OpAiUse.assist('f')];

  for (final CtlCallOrigin origin in <CtlCallOrigin>[
    CtlCallOrigin.cli,
    CtlCallOrigin.mcp,
  ]) {
    test('${origin.name}：没决定时不执行，失败里带要问用户的内容', () async {
      final CtlRoute r = route(
        primary,
        runtime: OpAiRuntime(estimate: (CtlCall _, String _) => 7),
      );
      try {
        await call(r, origin: origin);
        fail('应当被拦下');
      } on CtlFailure catch (e) {
        expect(e.status, 422);
        expect(e.code, kAiRouteRequiredCode);
        final Map<String, Object?> d = e.details!;
        expect(d['op'], 'x.run');
        final Map<String, Object?> f =
            (d['features']! as List<Object?>).single! as Map<String, Object?>;
        expect(f['feature'], 'f');
        expect(f['role'], 'primary');
        expect(f['provider'], 'P');
        expect(f['estimatedRequests'], 7);
        expect(f['agentPath'], <String>['a.read', 'a.write']);
        expect(d['routes'], <String>['api', 'agent']);
        expect(d['scopes'], <String>['once', 'feature', 'all']);
      }
      expect(runs, 0);
      expect(host.choices, isEmpty);
    });
  }

  for (final CtlCallOrigin origin in <CtlCallOrigin>[
    CtlCallOrigin.app,
    CtlCallOrigin.assistant,
  ]) {
    test('${origin.name} 不受约束', () async {
      expect(await call(route(primary), origin: origin), <String, Object?>{
        'done': true,
      });
    });
  }

  test('选外部 AI：主要工作是 AI 的不执行，顺带用的照跑并交出待判断项', () async {
    const Map<String, Object?> agent = <String, Object?>{'aiRoute': 'agent'};
    await expectLater(
      call(route(primary), body: agent),
      fails('ai_route_agent'),
    );
    expect(runs, 0);
    final Map<String, Object?> result =
        (await call(route(assist), body: agent))! as Map<String, Object?>;
    expect(runs, 1);
    expect(result['done'], isTrue);
    expect(
      ((result['aiPending']! as List<Object?>).single! as Map)['question'],
      'Q',
    );
  });

  test('三种范围：只这一次不记，功能级只管这个功能，全部管所有功能', () async {
    Map<String, Object?> choose(String route, String scope) =>
        <String, Object?>{'aiRoute': route, 'aiRouteScope': scope};
    final CtlRoute f = route(primary);
    await call(f, body: choose('api', 'once'));
    await expectLater(call(f), fails(kAiRouteRequiredCode));

    await call(f, body: choose('api', 'feature'));
    await call(f);
    expect(seen.last, <String, AiRoute>{'f': AiRoute.api});
    final CtlRoute g = route(const <OpAiUse>[OpAiUse.primary('g')]);
    await expectLater(call(g), fails(kAiRouteRequiredCode));

    await expectLater(
      call(g, body: choose('agent', 'all')),
      fails(kAiRouteAgentCode),
    );
    await expectLater(call(g), fails(kAiRouteAgentCode));
    // 功能级优先于全部。
    await call(f);
    expect(seen.last, <String, AiRoute>{'f': AiRoute.api});
    expect(
      host.choices.map((AiRouteChoice c) => c.scope),
      AiRouteScope.values,
      reason: '每次选择都交给宿主记录',
    );
  });

  test('按参数、按宿主状态判：这次用不到 AI 就不问', () async {
    final CtlRoute r = route(<OpAiUse>[
      OpAiUse.primary('f', when: (CtlCall c) => c.body['by'] == 'ai'),
    ]);
    await call(r, body: const <String, Object?>{'by': 'name'});
    await expectLater(
      call(r, body: const <String, Object?>{'by': 'ai'}),
      fails(kAiRouteRequiredCode),
    );
    await call(
      route(
        primary,
        runtime: OpAiRuntime(needed: (CtlCall _, String _) => false),
      ),
    );
    host.aiEnabled = false;
    await call(route(assist));
    await expectLater(call(route(primary)), fails(kAiRouteRequiredCode));
    expect(runs, 3);
  });

  test('没接宿主也不漏放；只给范围不给选择是参数错误', () async {
    final CtlRoute bare = CtlRoute.post('/x', (CtlCall _) async => runs++)
      ..bindAiUses(OpAiGate(op: 'x', uses: primary));
    await expectLater(call(bare), fails(kAiRouteRequiredCode));
    await expectLater(
      call(
        route(primary),
        body: const <String, Object?>{'aiRouteScope': 'all'},
      ),
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 400)),
    );
    await expectLater(
      call(route(primary), body: const <String, Object?>{'aiRoute': 'x'}),
      throwsA(isA<CtlFailure>().having((CtlFailure f) => f.status, 's', 400)),
    );
    expect(runs, 0);
  });

  test('组合操作的内层调用沿用外层的来源和选择，待判断项并到外层', () async {
    final CtlRoute inner = route(assist);
    final CtlRoute outer =
        CtlRoute.post(
            '/o',
            (CtlCall _) => call(inner, origin: CtlCallOrigin.app),
          )
          ..bindAiUses(OpAiGate(op: 'o', uses: assist))
          ..bindAiRouteHost(host);
    final Map<String, Object?> result =
        (await call(outer, body: const <String, Object?>{'aiRoute': 'agent'}))!
            as Map<String, Object?>;
    expect(result['aiPending'], hasLength(1));

    // 外层没声明的，内层照样要问，不因为套了一层就放行。
    final CtlRoute undeclared = CtlRoute.post(
      '/u',
      (CtlCall _) => call(inner, origin: CtlCallOrigin.app),
    );
    await expectLater(call(undeclared), fails(kAiRouteRequiredCode));
  });
}
