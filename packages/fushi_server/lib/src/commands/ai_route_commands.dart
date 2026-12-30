/// 离线的 `ai route-ls` / `route-set` / `route-clear`，以及离线命令（`subgen`、
/// `ocr manga --ai-refine`）用 AI 之前的核对。
///
/// `serve` 在跑时数据目录被它占着：改用 `ctl ai route-set`，读写的是同一份决定。
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_server/src/server_ai_route.dart';
import 'package:fushi_server/src/server_runtime.dart';

String get _usage => tr(
  '''
ai route-ls                               外部 AI 操作时用到 AI 的部分由谁做：记住的决定
ai route-set <api|agent> [--feature f]    记住由谁做：api = 用配置 ai: 段的 API，agent = 外部 AI 自己做
ai route-clear [--feature f]              忘掉记住的决定，回到每次询问
  命令行里会用到 AI 的命令（subgen、ocr manga --ai-refine、ctl 的部分命令）没决定时退出码 12。
  脚本先跑一次 ai route-set api 就不再问；serve 在跑时用 ctl ai route-set api。
  只管一次用命令自己的 --ai-route api|agent。''',
  '''
ai route-ls                               who does the AI part when an external AI operates: remembered choices
ai route-set <api|agent> [--feature f]    remember it: api = the API in the ai: section of the config, agent = the external AI does it itself
ai route-clear [--feature f]              forget the remembered choice and ask each time again
  Commands that use AI (subgen, ocr manga --ai-refine, some ctl commands) exit with 12 until this is decided.
  In scripts run ai route-set api once; while serve is running use ctl ai route-set api.
  For a single run pass --ai-route api|agent to the command itself.''',
);

/// `ai` 模块。
class AiRouteModule extends CliModule {
  const AiRouteModule();

  @override
  List<String> get commands => const <String>['ai'];

  @override
  String get usage => _usage;

  @override
  void register(ArgParser parser) {
    final ArgParser ai = parser.addCommand('ai');
    addJsonFlag(ai.addCommand('route-ls'));
    configureAiRouteFeature(addJsonFlag(ai.addCommand('route-set')));
    configureAiRouteFeature(addJsonFlag(ai.addCommand('route-clear')));
  }

  @override
  Future<ExitCode> run(String name, ArgResults command, CliContext ctx) async {
    final CommandIo io = ctx.io;
    final ArgResults? leaf = command.command;
    final int wanted = leaf?.name == 'route-set' ? 1 : 0;
    if (leaf == null || leaf.rest.length != wanted) {
      return io.usage(tr('参数不对', 'Wrong arguments'), _usage);
    }
    return ctx.withRuntime((ServerRuntime rt) async {
      final FushiOp op = switch (leaf.name) {
        'route-set' => _op(rt, ServerAiRouteOps.set),
        'route-clear' => _op(rt, ServerAiRouteOps.clear),
        _ => _op(rt, ServerAiRouteOps.list),
      };
      final Object? result;
      try {
        // 与 admin 端点同一份操作：参数校验、写入都走它。
        result = await op.route.invoke(
          CtlCall(
            method: op.decl.method,
            path: op.decl.pattern,
            params: const <String, String>{},
            query: const <String, String>{},
            body: <String, Object?>{
              if (wanted == 1) AiRouteOps.route.name: leaf.rest.single,
              if (leaf.name != 'route-ls')
                AiRouteOps.feature.name: ?leaf['feature'],
            },
          ),
        );
      } on CtlFailure catch (failure) {
        return io.usage(failure.message ?? failure.code, _usage);
      }
      if (io.json) {
        io.writeJson(result);
      } else {
        io.out.writeln(renderAiRoutes(result));
      }
      return kExitOk;
    });
  }

  static FushiOp _op(ServerRuntime rt, OpSpec spec) =>
      serverAiRouteOf(rt).ops().singleWhere((FushiOp op) => op.id == spec.id);
}

ServerAiRoute serverAiRouteOf(ServerRuntime rt) => ServerAiRoute(
  prefs: rt.prefs,
  db: rt.db,
  provider: () => rt.config.ai?.provider(),
);

/// 离线命令的一次核对：[context] 是执行 AI 那部分用的上下文；没通过时 [refused] 是该返回的
/// 退出码（12 = 还没决定），说明与 `--json` 的 `code` / `details` 已经写出。
typedef CommandAiAdmission = ({AiCallContext? context, ExitCode? refused});

/// 离线命令用到 [feature] 之前调一次。放在任何重活（识别、下载）之前：没决定就不该先跑半天。
Future<CommandAiAdmission> admitCommandAi(
  ServerRuntime rt,
  CommandIo io, {
  required String command,
  required AiFeature feature,
  required AiRouteAnswer? given,
  bool? interactive,
  Future<String?> Function()? readLine,
}) async {
  final ServerAiRoute route = serverAiRouteOf(rt);
  AiRouteAnswer? answer = given;
  while (true) {
    try {
      final AiCallContext context = await route.admit(
        CtlCall(
          method: 'POST',
          path: command,
          params: const <String, String>{},
          query: const <String, String>{},
          body: <String, Object?>{
            if (answer != null) kAiRouteParam.name: answer.route.name,
            if (answer?.scope case final AiRouteScope scope)
              kAiRouteScopeParam.name: scope.name,
          },
          origin: CtlCallOrigin.cli,
        ),
        op: command,
        uses: <OpAiUse>[OpAiUse.assist(feature.storageKey)],
      );
      return (context: context, refused: null);
    } on CtlFailure catch (failure) {
      final CtlException error = CtlException(
        failure.code,
        statusCode: failure.status,
        message: failure.message,
        body: <String, Object?>{'details': failure.details},
      );
      if (answer == null &&
          failure.code == kAiRouteRequiredCode &&
          !io.json &&
          (interactive ?? (stdin.hasTerminal && stdout.hasTerminal))) {
        answer = await askAiRoute(
          error,
          err: io.err,
          readLine: readLine ?? () async => stdin.readLineSync(),
        );
        if (answer != null) continue;
      }
      return (context: null, refused: CliOutcome.failure(io, error));
    }
  }
}

/// [admission] 里 [feature] 交给了外部 AI。
bool commandAiHandedOver(CommandAiAdmission admission, AiFeature feature) =>
    admission.context?.permissionOf(feature.storageKey) == AiPermission.agent;
