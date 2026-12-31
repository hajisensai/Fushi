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
  /// [ops]：宿主操作目录里有哪些操作（交给外部 AI 的写回按它过滤）。
  MemoryAiRoutes({Iterable<FushiOp> ops = const <FushiOp>[]})
    : _ops = <String>{for (final FushiOp op in ops) op.id};

  final Set<String> _ops;
  AiAgentRoutes routes = const AiAgentRoutes();
  final List<AiRouteChoice> choices = <AiRouteChoice>[];

  /// 弹确认时用户怎么答，以及被问过的。
  AiRouteApiAnswer apiAnswer = AiRouteApiAnswer.approved;
  final List<AiRouteApiRequest> apiAsks = <AiRouteApiRequest>[];

  late final AiAgentRouteHost host = AiAgentRouteHost(
    read: () => routes,
    write: (AiAgentRoutes next) async => routes = next,
    confirmApi: (AiRouteApiRequest request) async {
      apiAsks.add(request);
      return apiAnswer;
    },
    providerOf: (AiFeature _) => null,
    isAiEnabled: () => true,
    ops: () => _ops,
    onChoice: (AiRouteChoice choice, AiRouteSaved _) async =>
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

/// 按真实的操作声明核对 `aiPending` 的写回：操作存在、参数名是它声明的、必填给齐、已填好
/// 的值合类型。`<...>` 是留给外部 AI 判断的，只核对参数名。
class AiWriteBackContract {
  AiWriteBackContract(Iterable<FushiOp> ops)
    : _ops = <String, FushiOp>{for (final FushiOp op in ops) op.id: op};

  final Map<String, FushiOp> _ops;

  static bool _isPlaceholder(Object? value) => switch (value) {
    final String text => text.contains('<') && text.contains('>'),
    final List<Object?> list => list.any(_isPlaceholder),
    _ => false,
  };

  List<String> problems(List<Map<String, Object?>> writeBack) {
    final List<String> out = <String>[];
    for (final Map<String, Object?> step in writeBack) {
      final FushiOp? op = _ops[step['op']];
      if (op == null) {
        out.add('没有操作 ${step['op']}');
        continue;
      }
      final Map<String, OpParam> params = <String, OpParam>{
        for (final OpParam param in op.params) param.name: param,
      };
      final Map<String, Object?> args =
          (step['args'] as Map<String, Object?>?) ?? const <String, Object?>{};
      for (final MapEntry<String, Object?> arg in args.entries) {
        final OpParam? param = params[arg.key];
        if (param == null) {
          out.add('${op.id} 没有参数 ${arg.key}');
        } else if (arg.value == null) {
          out.add('${op.id} 的 ${arg.key} 是空的');
        } else if (!_isPlaceholder(arg.value)) {
          try {
            coerceOpParam(param, arg.value!);
          } on CtlFailure catch (e) {
            out.add('${op.id} 的 ${arg.key}：${e.message}');
          }
        }
      }
      for (final OpParam param in op.params) {
        // 用户同意类的必填由用户当场给，不写进写回。
        if (param.required &&
            !param.userGate &&
            !args.containsKey(param.name)) {
          out.add('${op.id} 缺必填参数 ${param.name}');
        }
      }
    }
    return out;
  }
}
