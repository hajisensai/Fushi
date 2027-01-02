/// 两个 CLI 共用的命令执行、帮助和退出码约定。这里不查配置、不拉起进程。
library;

import 'dart:io';

import 'package:fushi_cli/src/ops/specs/video_subtitle_choice_ops.dart';
import 'package:fushi_cli/src/cli_output.dart';
import 'package:fushi_cli/src/ctl_ai_route.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ctl_protocol.dart';
import 'package:fushi_cli/src/ctl_transport.dart';
import 'package:fushi_cli/src/ctl_write_outcome.dart';
import 'package:fushi_cli/src/ops/op_ai_route.dart';

/// 帮助由参与分发的同一份命令表生成。桌面端按域展示，服务端平铺展示。
String ctlCommandList(Iterable<CtlCommandGroup> groups, {bool server = true}) {
  final List<String> lines = <String>[];
  final List<String> aliases = <String>[];
  for (final CtlCommandGroup group in groups) {
    for (final String alias in group.aliases) {
      aliases.add('$alias=${group.name}');
    }
    for (final CtlCommandSpec spec in group.commands) {
      final String usage = server ? spec.localizedUsage : spec.usage;
      final String summary = server ? spec.localizedSummary : spec.summary;
      final String head = <String>[
        if (server) group.name,
        if (spec.name.isNotEmpty)
          if (spec.name == group.defaultCommand)
            '[${spec.name}]'
          else
            spec.name,
        if (usage.isNotEmpty) usage,
      ].join(' ');
      lines.add(ctlHelpLine(head, summary, server ? 40 : 28));
      for (final String alias in spec.aliases) {
        aliases.add('${group.name} $alias=${group.name} ${spec.name}');
      }
    }
  }
  if (aliases.isNotEmpty) {
    final String title = server ? tr('别名', 'Aliases') : '别名';
    lines.add('\n  $title: ${aliases.join(' ')}');
  }
  return lines.join('\n');
}

/// 退出码只看传输层归一化后的错误码。HTTP 状态码只用作诊断信息。
abstract final class CliOutcome {
  static ExitCode exitCodeFor(CtlException error) => switch (error.code) {
    'usage' => kExitUsage,
    kCtlErrorUnauthorized => kExitNoPerm,
    kCtlErrorNotReady || 'conflict' => kExitTempFail,
    kCtlErrorUnreachable => kExitUnavailable,
    kAiRouteRequiredCode => kExitChoiceRequired,
    _ => kExitFailure,
  };

  static ExitCode failure(
    CommandIo io,
    CtlException error, {
    bool server = false,
    CtlRequestSpec? request,
    String? hint,
  }) {
    final String reason;
    if (hint != null) {
      // 一个短码可能有多种原因，提示不能盖住原始消息。
      final String? detail = error.message;
      reason = detail == null || detail.isEmpty || detail == hint
          ? hint
          : '$hint\n$detail';
    } else if (describeAiRouteRefusal(error) case final String refusal) {
      reason = refusal;
    } else if (server) {
      reason = request == null
          ? '$error'
          : '${request.method} ${request.path} ${tr('失败', 'failed')}: $error';
    } else {
      reason = _describe(error);
    }
    return io.fail(
      exitCodeFor(error),
      reason,
      extra: <String, Object?>{
        if (server && error.body != null) 'response': error.body,
        if (ctlFailureDetails(error)
            case final Map<String, Object?> details) ...<String, Object?>{
          'code': error.code,
          'details': details,
        },
      },
    );
  }

  static ExitCode result(
    CommandIo io,
    Object? response, {
    Object? Function(Object?)? filter,
    CtlRenderer? render,
    CtlWriter? write,
    CtlWriter? defaultWrite,
  }) {
    final Object? shown = filter == null ? response : filter(response);
    if (io.json) {
      io.writeJson(shown);
    } else if (write != null) {
      write(shown, io.out);
    } else if (render != null) {
      io.out.writeln(render(shown));
    } else if (defaultWrite != null) {
      defaultWrite(shown, io.out);
    } else {
      io.out.writeln(renderCtlJson(shown));
    }
    return writeOutcomeExitCode(response);
  }

  static String _describe(CtlException error) => switch (error.code) {
    'not_found' ||
    'bad_request' ||
    'conflict' ||
    'unsupported' ||
    kSubtitleSearchRequiredCode ||
    kSubtitleChoiceRequiredCode ||
    kSubtitleChoiceNotAnsweredCode ||
    kAiRouteNotConfirmedCode => error.message ?? error.code,
    kAiRouteRequiredCode || kAiRouteAgentCode => describeAiRouteRefusal(error)!,
    kCtlErrorRejected => 'Fushi 拒绝：${error.message ?? '不支持的目标'}',
    kCtlErrorUnauthorized => '控制通道鉴权失败（token 不匹配）',
    kCtlErrorUnreachable => 'Fushi 已断开连接',
    _ => '请求失败：$error',
  };
}

/// 先解析参数、再建立连接：普通请求先拼好请求再连；多请求动作拿到惰性的 [connect]，
/// 自己校验完参数再连。调用方负责关闭 [connect] 返回的传输。
/// 桌面启动流程、服务端配置与多请求命令的依赖都由入口注入。
Future<ExitCode> runCtlCommand({
  required CtlCommandSpec spec,
  required CtlCommandContext context,
  required CommandIo io,
  required CtlConnect connect,
  String? usage,
  Map<String, String> errorHints = const <String, String>{},
  Object? Function(Object?)? filter,
  CtlWriter? defaultWrite,
  Future<String?> Function()? readLine,
  Future<void> Function()? delay,
  bool interactive = false,
}) async {
  final Future<String?> Function() readTerminal =
      readLine ?? () async => stdin.readLineSync();
  Future<CtlTransport> connectRouted() async {
    final CtlTransport transport = await connect();
    // 不用 AI 的命令拿到宿主自己的连接（服务端的上传 / 任务命令要用它的专有接口）。
    if (!spec.usesAi) return transport;
    return AiRouteTransport(
      transport,
      spec: spec,
      context: context,
      io: io,
      interactive: interactive && !io.json,
      readLine: readTerminal,
    );
  }

  CtlRequestSpec? request;
  try {
    final CtlAction? action = spec.run;
    if (action != null && (spec.runWhen?.call(context) ?? true)) {
      return await action(context, () {
        context.rejectUnread();
        return connectRouted();
      }, io);
    }
    request = spec.request(context);
    final CtlTransport transport = await connectRouted();
    final Object? response = await transport.call(
      request.method,
      request.path,
      query: request.query,
      body: request.body,
    );
    final Future<ExitCode> Function(CtlFollowContext, Object?)? follow =
        spec.follow;
    if (follow != null) {
      return await follow(
        CtlFollowContext(
          command: context,
          call: transport.call,
          io: io,
          readLine: readTerminal,
          delay:
              delay ??
              () => Future<void>.delayed(const Duration(milliseconds: 250)),
        ),
        response,
      );
    }
    return CliOutcome.result(
      io,
      response,
      filter: filter,
      render: context.server ? spec.serverRender : spec.render,
      write: spec.write,
      defaultWrite: defaultWrite,
    );
  } on CtlUsageError catch (error) {
    return io.fail(
      kExitUsage,
      usage == null || usage.isEmpty
          ? error.message
          : '${error.message}\n$usage',
    );
  } on CtlException catch (error) {
    return CliOutcome.failure(
      io,
      error,
      server: context.server,
      request: request,
      hint: errorHints[error.code],
    );
  }
}
