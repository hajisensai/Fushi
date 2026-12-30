/// 「外部 AI 操作时由谁做」的测试夹具：真实的操作声明 + 内存里的决定 + 数请求的假客户端。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_agent_route.dart';
import 'package:fushi_engine/ai/ai_feature.dart';

class UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造操作目录时不应访问 ref');
}

/// app 的全部路由与操作目录（只取声明，不执行）。
({List<CtlRoute> routes, List<FushiOp> ops}) buildAppOpDeclarations() {
  final OpContext context = OpContext(
    ref: UnusedRef(),
    focusMainWindow: () async {},
  );
  final List<CtlRoute> routes = buildDomainOpRoutes(context);
  return (routes: routes, ops: buildAppOpCatalog(context, routes).ops.toList());
}

/// 决定存在内存里的宿主。
class MemoryAiRoutes {
  AiAgentRoutes routes = const AiAgentRoutes();
  final List<AiRouteChoice> choices = <AiRouteChoice>[];

  late final AiAgentRouteHost host = AiAgentRouteHost(
    read: () => routes,
    write: (AiAgentRoutes next) async => routes = next,
    providerOf: (AiFeature _) => null,
    isAiEnabled: () => true,
    onChoice: (AiRouteChoice choice, AiAgentRoutes _, AiAgentRoutes _) async =>
        choices.add(choice),
  );
}

/// 把 [declared] 里同一条路由的 AI 声明接到测试建的 [routes] 上（生产里由目录装配接）。
void attachAiUses(
  Iterable<CtlRoute> routes,
  Iterable<FushiOp> declared,
  OpAiRouteHost host,
) {
  for (final CtlRoute route in routes) {
    for (final FushiOp op in declared) {
      if (op.decl.aiUses.isEmpty ||
          op.decl.method != route.method ||
          op.decl.pattern != route.pattern) {
        continue;
      }
      route.bindAiUses(OpAiGate(op: op.id, uses: op.decl.aiUses));
    }
    route.bindAiRouteHost(host);
  }
}
