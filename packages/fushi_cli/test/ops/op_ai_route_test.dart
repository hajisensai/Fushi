import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// 「AI 那部分由谁做」的入口：没决定时处理器一步都不跑，决定按范围记住，只有外部 AI
/// 的调用受约束。
class _Host implements OpAiRouteHost {
  @override
  bool aiEnabled = true;
  AiRoute? all;
  final Map<String, AiRoute> features = <String, AiRoute>{};
  final List<AiRouteChoice> choices = <AiRouteChoice>[];

  @override
  bool hasOp(String op) => ops.contains(op);
  Set<String> ops = <String>{'a.read', 'a.write'};

  @override
  AiRoute? resolve(String feature) => features[feature] ?? all;

  @override
  AiFeatureRouteInfo describe(String feature) => AiFeatureRouteInfo(
    sends: 'S $feature',
    provider: 'P',
    agentPath: const <String>['a.read', 'a.write'],
  );

  @override
  Future<void> remember(AiRouteChoice choice) async {
    if (refuse case final CtlFailure failure) throw failure;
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

  @override
  void settleFailed(Object error, StackTrace stack) => settleErrors.add(error);

  final List<Object> settleErrors = <Object>[];

  CtlFailure? refuse;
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
            context.handOver(
              AiPendingItem(
                feature: 'f',
                question: 'Q',
                input: const <String, Object?>{'k': 1},
                writeBack: const <Map<String, Object?>>[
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
    final Map<Object?, Object?> item =
        (result['aiPending']! as List<Object?>).single! as Map;
    expect(item['question'], 'f');
    expect((result['aiPendingInfo']! as Map)['questions'], <String, String>{
      'f': 'Q',
    });
    expect((result['aiPendingInfo']! as Map)['total'], 1);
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

  group('一个操作用到几项功能，只有一部分决定过', () {
    const List<OpAiUse> both = <OpAiUse>[
      OpAiUse.assist('f'),
      OpAiUse.assist('g'),
    ];
    for (final (AiRoute stored, AiRoute answer) in <(AiRoute, AiRoute)>[
      (AiRoute.agent, AiRoute.api),
      (AiRoute.api, AiRoute.agent),
    ]) {
      for (final AiRouteScope scope in AiRouteScope.values) {
        final bool all = scope == AiRouteScope.all;
        test('f 定过 ${stored.name}，这次答 ${answer.name}（${scope.name}）：'
            '${all ? '这次两项都按刚说的，存下的 f 不动' : '只填没决定的 g'}', () async {
          host.features['f'] = stored;
          final CtlRoute r = route(both);
          try {
            await call(r);
            fail('g 没决定过');
          } on CtlFailure catch (e) {
            expect(
              <Object?>[
                for (final Object? f in e.details!['features']! as List)
                  (f! as Map)['feature'],
              ],
              <String>['g'],
            );
          }
          await call(
            r,
            body: <String, Object?>{
              'aiRoute': answer.name,
              'aiRouteScope': scope.name,
            },
          );
          expect(seen.last, <String, AiRoute>{
            'f': all ? answer : stored,
            'g': answer,
          });
          expect(host.features['f'], stored);
          expect(host.choices.single.features, <String>[if (all) 'f', 'g']);
          // 下一次不带选择：以前单独定的照旧。
          if (scope != AiRouteScope.once) {
            await call(r);
            expect(seen.last, <String, AiRoute>{'f': stored, 'g': answer});
          }
        });
      }
    }

    test('全都单独定过用 API，这次说全部自己做：一项都不发请求', () async {
      host.features.addAll(<String, AiRoute>{
        'f': AiRoute.api,
        'g': AiRoute.api,
      });
      await call(
        route(both),
        body: const <String, Object?>{
          'aiRoute': 'agent',
          'aiRouteScope': 'all',
        },
      );
      expect(seen.last, <String, AiRoute>{
        'f': AiRoute.agent,
        'g': AiRoute.agent,
      });
      expect(host.features, <String, AiRoute>{
        'f': AiRoute.api,
        'g': AiRoute.api,
      });
    });

    test('全都决定过，显式给出的才整次覆盖，且只管这一次', () async {
      host.features.addAll(<String, AiRoute>{
        'f': AiRoute.agent,
        'g': AiRoute.api,
      });
      final CtlRoute r = route(both);
      await call(r, body: const <String, Object?>{'aiRoute': 'api'});
      expect(seen.last, <String, AiRoute>{'f': AiRoute.api, 'g': AiRoute.api});
      await call(r);
      expect(seen.last, <String, AiRoute>{
        'f': AiRoute.agent,
        'g': AiRoute.api,
      });
    });

    test('主要工作先前定了外部 AI：答 api 只管没决定的那项，不替用户改用 API', () async {
      host.features['f'] = AiRoute.agent;
      await expectLater(
        call(
          route(const <OpAiUse>[OpAiUse.primary('f'), OpAiUse.assist('g')]),
          body: const <String, Object?>{'aiRoute': 'api'},
        ),
        fails(kAiRouteAgentCode),
      );
      expect(runs, 0);
    });
  });

  test('记不下选择（用户没在 app 里同意）：操作不执行', () async {
    host.refuse = const CtlFailure(422, kAiRouteNotConfirmedCode);
    await expectLater(
      call(
        route(primary),
        body: const <String, Object?>{'aiRoute': 'api', 'aiRouteScope': 'all'},
      ),
      fails(kAiRouteNotConfirmedCode),
    );
    expect(runs, 0);
  });

  test('撤销不受 AI 选择约束，但认得出是谁要撤的；后台任务算 app 自己', () {
    expect(AiCallContext.caller, CtlCallOrigin.app);
    AiCallContext(origin: CtlCallOrigin.mcp).run(() {
      expect(AiCallContext.caller, CtlCallOrigin.mcp);
      AiCallContext.reverting(() {
        expect(AiCallContext.current, isNull);
        expect(AiCallContext.caller, CtlCallOrigin.mcp);
      });
      AiCallContext.detached(
        () => expect(AiCallContext.caller, CtlCallOrigin.app),
      );
    });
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

  test('处理器走到没声明的 AI 功能：中途被宽泛的 catch 吞掉也不算成功', () async {
    Future<Object?> swallowing(CtlCall _) async {
      try {
        AiCallContext.current!.refuseUndeclared('g');
      } on Object catch (_) {
        // 「AI 没给答案就退回规则」的写法。
      }
      return <String, Object?>{'done': true};
    }

    final Matcher undeclared = throwsA(
      isA<AiRouteUndeclaredFailure>()
          .having((AiRouteUndeclaredFailure e) => e.status, 'status', 500)
          .having(
            (AiRouteUndeclaredFailure e) => e.code,
            'code',
            kAiRouteUndeclaredCode,
          )
          .having(
            (AiRouteUndeclaredFailure e) => e.details,
            'details',
            allOf(
              containsPair('feature', 'g'),
              containsPair('mayHaveWritten', true),
              containsPair('retry', false),
            ),
          ),
    );
    await expectLater(call(CtlRoute.post('/x', swallowing)), undeclared);
    // 套在组合操作里、外层又吞一次，也一样。
    final CtlRoute inner = CtlRoute.post('/i', swallowing);
    await expectLater(
      call(
        CtlRoute.post('/o', (CtlCall _) async {
          try {
            await call(inner, origin: CtlCallOrigin.app);
          } on Object catch (_) {}
          return 1;
        }),
      ),
      undeclared,
    );
    expect(
      await call(
        CtlRoute.post('/x', (CtlCall _) async => 1),
        origin: CtlCallOrigin.app,
      ),
      1,
    );
  });

  test('一次漏声明只算在自己和外层头上：后面的兄弟写操作照常成功', () async {
    final CtlRoute bad = CtlRoute.post('/bad', (CtlCall _) async {
      try {
        AiCallContext.current!.refuseUndeclared('g');
      } on Object catch (_) {}
      return null;
    });
    final CtlRoute good = CtlRoute.post(
      '/good',
      (CtlCall _) async => <String, Object?>{'wrote': 1},
    );
    final List<Object?> inner = <Object?>[];
    final CtlRoute outer = CtlRoute.post('/o', (CtlCall _) async {
      for (final CtlRoute r in <CtlRoute>[bad, good]) {
        try {
          inner.add(await call(r, origin: CtlCallOrigin.app));
        } on CtlFailure catch (e) {
          inner.add(e.code);
        }
      }
      return <String, Object?>{'wrote': 'rules'};
    });
    await expectLater(
      call(outer),
      throwsA(
        isA<AiRouteUndeclaredFailure>().having(
          (AiRouteUndeclaredFailure e) => e.details!['result'],
          'result',
          <String, Object?>{'wrote': 'rules'},
        ),
      ),
    );
    expect(inner, <Object?>[
      kAiRouteUndeclaredCode,
      <String, Object?>{'wrote': 1},
    ]);
  });

  test('漏声明的写操作：错误里带撤销记录，经 /ops/call 换成操作记录编号', () async {
    final FushiOp op =
        const OpSpec(
          id: 'x.leak',
          method: 'POST',
          pattern: '/leak',
          summary: 's',
          risk: OpRisk.write,
          params: <OpParam>[],
        ).bind(
          handler: (OpArgs _) async {
            try {
              AiCallContext.current!.refuseUndeclared('g');
            } on Object catch (_) {}
            return <String, Object?>{'wrote': 1};
          },
          undo: opCustomUndo(
            payloadOf: (CtlCall _, Map<String, Object?> _, Object? result) =>
                <String, Object?>{'x': (result! as Map)['wrote']},
            ownedFields: const <String>{'x'},
            restore: ConditionalRestore(
              (Map<String, Object?> _, Set<String> _) async =>
                  const OpUndoOutcome.done(),
            ),
          ),
        );
    final OpInvoker invoker = OpInvoker(OpCatalog(<FushiOp>[op]));
    final List<OpUndoRecord> recorded = <OpUndoRecord>[];
    final CtlRoute opsCall = buildOpCatalogRoutes(
      () => invoker,
      recordUndo: (FushiOp _, Map<String, Object?> _, OpUndoRecord undo) async {
        recorded.add(undo);
        return 42;
      },
    ).singleWhere((CtlRoute r) => r.pattern == kCtlOpsCallPath);
    await expectLater(
      opsCall.invoke(
        CtlCall(
          method: 'POST',
          path: kCtlOpsCallPath,
          body: const <String, Object?>{'id': 'x.leak'},
          origin: CtlCallOrigin.cli,
        ),
      ),
      throwsA(
        isA<AiRouteUndeclaredFailure>().having(
          (AiRouteUndeclaredFailure e) => e.details,
          'details',
          allOf(
            containsPair('undoActionId', 42),
            containsPair('result', <String, Object?>{'wrote': 1}),
          ),
        ),
      ),
    );
    expect(recorded, hasLength(1));
  });

  test('结果里有一次性凭据的操作：漏声明的错误哪一面都不带结果', () async {
    final CtlRoute route =
        const OpSpec(
              id: 'x.pair',
              method: 'POST',
              pattern: '/pair',
              summary: 's',
              risk: OpRisk.read,
              params: <OpParam>[],
              sensitiveResult: true,
            )
            .bind(
              handler: (OpArgs _) async {
                try {
                  AiCallContext.current!.refuseUndeclared('g');
                } on Object catch (_) {}
                return <String, Object?>{'code': 'S3CRET'};
              },
            )
            .route;
    try {
      await call(route);
      fail('应当报漏声明');
    } on AiRouteUndeclaredFailure catch (e) {
      expect('${e.toJson()}', isNot(contains('S3CRET')));
      expect(e.details, containsPair('resultWithheld', true));
      expect(
        '${e.withUndo(null, actionId: 1).toJson()}',
        isNot(contains('S3CRET')),
      );
    }
  });

  group('功能级优先', () {
    CtlRoute two({required OpAiRole second}) =>
        CtlRoute.post('/two', (CtlCall _) async {
            runs++;
            seen.add(AiCallContext.current!.routes);
            return 1;
          })
          ..bindAiUses(
            OpAiGate(
              op: 'two',
              uses: <OpAiUse>[
                const OpAiUse.assist('f'),
                second == OpAiRole.primary
                    ? const OpAiUse.primary('g')
                    : const OpAiUse.assist('g'),
              ],
            ),
          )
          ..bindAiRouteHost(host);

    test('aiRouteScope=all 这一次也管单独定过的，存下的单独决定不改', () async {
      host.features['f'] = AiRoute.api;
      await call(
        two(second: OpAiRole.assist),
        body: const <String, Object?>{
          'aiRoute': 'agent',
          'aiRouteScope': 'all',
        },
      );
      expect(seen.single, <String, AiRoute>{
        'f': AiRoute.agent,
        'g': AiRoute.agent,
      });
      expect(host.features['f'], AiRoute.api);
    });

    test('主要工作已定外部 AI、另一项没定：直接说交给外部 AI，不先问', () async {
      host.features['g'] = AiRoute.agent;
      await expectLater(
        call(two(second: OpAiRole.primary)),
        fails(kAiRouteAgentCode),
      );
      expect(runs, 0);
    });
  });
}
