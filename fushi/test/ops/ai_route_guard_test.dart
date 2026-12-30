// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';

import '../helpers/ai_route_test_kit.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 守卫：外部 AI 操作 Fushi 时，用到 AI 的部分一律先问用户「用 API，还是外部 AI 自己做」
/// （`docs/specs/2026-12-30-ai-agent-route-choice-design.md`）。
///
/// 运行时的兜底在 `AiChatClient`（没声明就走到发请求的抛错，
/// `packages/fushi_engine/test/ai/ai_agent_route_test.dart`）；这里守声明本身。
void main() {
  final List<CtlRoute> routes = buildAppOpDeclarations().routes;
  final List<FushiOp> ops = buildAppOpDeclarations().ops;
  final Set<String> ids = <String>{for (final FushiOp op in ops) op.id};
  final List<FushiOp> aiOps = <FushiOp>[
    for (final FushiOp op in ops)
      if (op.decl.aiUses.isNotEmpty) op,
  ];

  test('外部 AI 路径里的操作都真实存在；待合流的一旦进了目录就要从清单删掉', () {
    final Set<String> missing = <String>{
      for (final AiFeature feature in AiFeature.values)
        for (final String op in aiFeatureAgentPathOf(feature).ops)
          if (!ids.contains(op)) op,
    };
    expect(missing, kAiAgentPathPendingMergeOps.difference(ids));
    expect(
      kAiAgentPathPendingMergeOps.intersection(ids),
      isEmpty,
      reason: '已经合流：从 kAiAgentPathPendingMergeOps 删掉',
    );
  });

  test('用到 AI 的操作逐条登记，功能键真实存在', () {
    expect(
      <String, List<String>>{
        for (final FushiOp op in aiOps)
          op.id: <String>[
            for (final OpAiUse use in op.decl.aiUses)
              '${use.role.name}:${use.feature}',
          ],
      },
      <String, List<String>>{
        'downloads.ai-session.start': <String>['primary:videoAcquire'],
        'library.collection.sort': <String>['primary:collectionOrder'],
        'library.curate.links.infer': <String>['assist:mediaLinks'],
        'library.curate.links.music': <String>['assist:mediaLinks'],
        'library.curate.run': <String>[
          'assist:libraryOrganize',
          'assist:videoIdentify',
          'assist:mediaLinks',
        ],
        'library.curate.scrape.retry': <String>['assist:videoIdentify'],
        'library.ocr.start': <String>['assist:mangaOcr'],
        'library.organize.run': <String>['assist:libraryOrganize'],
        'links.infer': <String>['assist:mediaLinks'],
        'tts.manga.annotate': <String>['primary:mangaAudio'],
        'video.player.subtitle.ocr': <String>['assist:mangaOcr'],
        'video.scrape.start': <String>['assist:videoIdentify'],
        'video.subtitle.fetch': <String>['assist:videoSearch'],
        'video.subtitle.generate': <String>['assist:subtitleProofread'],
      },
    );
    for (final FushiOp op in aiOps) {
      for (final OpAiUse use in op.decl.aiUses) {
        expect(
          AiFeature.fromStorageKey(use.feature),
          isNotNull,
          reason: '${op.id}: ${use.feature}',
        );
      }
      expect(
        <String>[for (final OpParam p in op.params) p.name],
        containsAll(<String>['aiRoute', 'aiRouteScope']),
        reason: op.id,
      );
    }
  });

  // 能让各条声明判为「这次会用到 AI」的参数。
  const Map<String, Map<String, Object?>> bodies =
      <String, Map<String, Object?>>{
        'library.collection.sort': <String, Object?>{'by': 'ai'},
      };
  const Map<String, List<Map<String, Object?>>> notNeeded =
      <String, List<Map<String, Object?>>>{
        'library.collection.sort': <Map<String, Object?>>[
          <String, Object?>{'by': 'name'},
        ],
        'library.organize.run': <Map<String, Object?>>[
          <String, Object?>{'rulesOnly': true},
        ],
        'library.curate.links.music': <Map<String, Object?>>[
          <String, Object?>{'useAi': false},
        ],
        'video.subtitle.generate': <Map<String, Object?>>[
          <String, Object?>{'proofread': false},
        ],
      };

  for (final FushiOp op in aiOps) {
    test('${op.id}：没决定不放行；三种范围各自记忆；用不到 AI 时不问', () async {
      final MemoryAiRoutes memory = MemoryAiRoutes();
      // 看 app 状态的那部分（OCR 档位、是否已识别）各由自己的测试管，这里只看声明。
      final OpAiGate gate = OpAiGate(op: op.id, uses: op.decl.aiUses);
      Future<Map<String, AiRoute>> resolve(Map<String, Object?> body) =>
          gate.resolve(
            CtlCall(
              method: op.decl.method,
              path: op.decl.pattern,
              body: body,
              origin: CtlCallOrigin.mcp,
            ),
            origin: CtlCallOrigin.mcp,
            host: memory.host,
          );
      final Map<String, Object?> body =
          bodies[op.id] ?? const <String, Object?>{};
      Matcher fails(String code) => throwsA(
        isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code),
      );
      Map<String, Object?> choose(String route, String scope) =>
          <String, Object?>{...body, 'aiRoute': route, 'aiRouteScope': scope};
      final Iterable<String> features = op.decl.aiUses.map(
        (OpAiUse u) => u.feature,
      );

      await expectLater(resolve(body), fails(kAiRouteRequiredCode));
      // 只这一次。
      expect((await resolve(choose('api', 'once'))).keys, features);
      await expectLater(resolve(body), fails(kAiRouteRequiredCode));
      // 这个功能。
      await resolve(choose('api', 'feature'));
      expect((await resolve(body)).values.toSet(), <AiRoute>{AiRoute.api});
      expect(
        memory.routes.byFeature.keys.map((AiFeature f) => f.storageKey).toSet(),
        features.toSet(),
      );
      expect(memory.routes.fallback, isNull);
      // 全部。
      memory.routes = const AiAgentRoutes();
      final bool primary = op.decl.aiUses.first.role == OpAiRole.primary;
      final Future<Map<String, AiRoute>> agent = resolve(
        choose('agent', 'all'),
      );
      if (primary) {
        await expectLater(agent, fails(kAiRouteAgentCode));
        await expectLater(resolve(body), fails(kAiRouteAgentCode));
      } else {
        await agent;
        expect((await resolve(body)).values.toSet(), <AiRoute>{AiRoute.agent});
      }
      expect(memory.routes.fallback, AiRoute.agent);
      expect(memory.choices, hasLength(3));

      memory.routes = const AiAgentRoutes();
      for (final Map<String, Object?> b
          in notNeeded[op.id] ?? const <Map<String, Object?>>[]) {
        expect(await resolve(b), isEmpty, reason: '$b');
      }
    });
  }

  test('命令行：打到这些端点的命令都声明了，声明的也都真有', () {
    final Set<String> declared = <String>{
      for (final CtlRoute route in routes)
        if (route.aiGate != null) '${route.method} ${route.pattern}',
    };
    final Set<String> fromCli = <String>{
      for (final CtlCommandGroup group in kCtlCommandGroups)
        for (final CtlCommandSpec spec in group.commands) ...<String>[
          ...spec.aiEndpoints,
          if (spec.op case final OpSpec op? when op.aiUses.isNotEmpty)
            '${op.method} ${op.pattern}',
        ],
    };
    expect(fromCli, declared);
  });

  test('绕过选择的两个口只在登记过的地方用', () {
    Map<String, int> count(RegExp pattern) => <String, int>{
      for (final SourceFile f in productDartSources())
        if (!f.path.endsWith('ai/ai_provider_config.dart') &&
            !f.path.endsWith('ai/ai_feature.dart') &&
            !f.path.endsWith('ai/ai_chat_client.dart') &&
            pattern.hasMatch(f.text))
          f.path.replaceFirst('../', ''): pattern.allMatches(f.text).length,
    };
    // 真实指派（不看当前调用的选择）：只给人看「现在用哪家」。
    expect(count(RegExp(r'FeatureAssignments\s*\.configured\(')).keys, <String>[
      'lib/src/ops/ctl_ai_route_routes.dart',
    ]);
    // 不绑功能的客户端：测试连接、互联主机替配对设备代发。
    expect(count(RegExp(r'\bAiChatClient\.unbound\b')).keys.toSet(), <String>{
      'lib/src/ops/ctl_settings_ai_routes.dart',
      'lib/src/pages/implementations/ai_provider_settings_section.dart',
      'packages/fushi_engine/lib/ai/ai_relay.dart',
    });
  });
}
