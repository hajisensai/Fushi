/// `fushi_cli` 驱动本机桌面 app。启动与发现只在本入口处理，域命令共享传输和分发。
library;

import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';

import 'package:fushi_cli/src/cli_output.dart';
import 'package:fushi_cli/src/ctl_client.dart';
import 'package:fushi_cli/src/ctl_command_registry.dart';
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ctl_dispatch.dart';
import 'package:fushi_cli/src/ctl_endpoint.dart';
import 'package:fushi_cli/src/ctl_launcher.dart';
import 'package:fushi_cli/src/ctl_paths.dart';
import 'package:fushi_cli/src/ctl_protocol.dart';
import 'package:fushi_cli/src/guide/ai_guide.dart';
import 'package:fushi_cli/src/mcp/mcp_stdio_bridge.dart';

const Duration _defaultTimeout = Duration(seconds: 90);

/// 需要直接控制桌面进程生命周期或 stdio 的入口。解析、帮助和分发使用同一组名字。
enum _AppCommand {
  status('app 是否在运行（不拉起 app；未运行退出码 $kExitUnavailable）'),
  start('确保 app 在运行并就绪'),
  open('打开视频文件 / fushi:// 深链 / 卡片来源 URL', '<路径|URL>'),
  lookup('弹出查词', '<词>'),
  quit('落库后退出 app'),
  mcp('MCP server（stdio）：让外部 AI 客户端调用 Fushi 的操作目录'),
  guide(
    '给 AI 照着执行的操作流程：有声书 / 有声漫画 / 字幕 / 下载 / 整理库 / 制卡 / galgame / 备份（不需要 app）',
    '[<主题>]',
  );

  const _AppCommand(this.summary, [this.usage = '']);
  final String summary;
  final String usage;

  String get synopsis => '$name $usage'.trimRight();

  static final Map<String, _AppCommand> byName = values.asNameMap();
}

/// `fushi_cli` 的参数表（全局选项 + 内置命令 + [groups] 里登记的命令组）。
ArgParser buildCtlCliParser([
  List<CtlCommandGroup> groups = kCtlCommandGroups,
]) {
  final ArgParser parser = addJsonFlag(ArgParser())
    ..addOption(
      'app',
      help: 'Fushi app 可执行文件路径（缺省查 FUSHI_APP / CLI 同级目录 / 默认安装位置）',
    )
    ..addOption(
      'timeout',
      help: '等待 app 就绪的秒数',
      defaultsTo: '${_defaultTimeout.inSeconds}',
    )
    ..addFlag('launch', defaultsTo: true, help: 'app 没在运行时自动拉起（--no-launch 关闭）')
    ..addFlag('help', abbr: 'h', negatable: false, help: '显示帮助');
  for (final _AppCommand command in _AppCommand.values) {
    final ArgParser appParser = parser.addCommand(command.name);
    if (command == _AppCommand.mcp) {
      appParser
        ..addOption(
          'token',
          help: '配对令牌（缺省读环境变量 $kMcpTokenEnv；放命令行会出现在进程列表里，优先用环境变量）',
        )
        ..addFlag('help', abbr: 'h', negatable: false, help: '显示帮助');
    } else if (command == _AppCommand.guide) {
      appParser.addFlag('help', abbr: 'h', negatable: false, help: '显示帮助');
    }
  }
  for (final CtlCommandGroup group in groups) {
    final ArgParser groupParser = parser.addCommand(group.name)
      ..addFlag('help', abbr: 'h', negatable: false, help: '显示帮助');
    for (final String alias in group.aliases) {
      parser.addCommand(alias, groupParser);
    }
    for (final CtlCommandSpec spec in group.commands) {
      final ArgParser commandParser = groupParser.addCommand(spec.name)
        ..addFlag('help', abbr: 'h', negatable: false, help: '显示帮助');
      for (final String alias in spec.aliases) {
        groupParser.addCommand(alias, commandParser);
      }
      spec.configureParser(commandParser);
    }
  }
  return parser;
}

void _groupUsage(CtlCommandGroup group, StringSink sink) {
  sink
    ..writeln(
      'fushi_cli ${group.name} <command> [options]  —— ${group.summary}',
    )
    ..writeln()
    ..writeln('commands:');
  sink.writeln(ctlCommandList(<CtlCommandGroup>[group], server: false));
}

void _commandUsage(
  CtlCommandGroup group,
  CtlCommandSpec spec,
  ArgParser parser,
  StringSink sink,
) {
  sink
    ..writeln('fushi_cli ${group.name} ${spec.name} ${spec.usage}'.trimRight())
    ..writeln('  ${spec.summary}')
    ..writeln()
    ..writeln(parser.usage);
}

/// 把一段写到 sink 的帮助渲染成字符串：用法错误把它并进 [CommandIo.fail] 的原因里，
/// 和别的失败走同一个出口（`--json` 时 stdout 也有 `{"ok":false,…}`）。
String _rendered(void Function(StringSink sink) write) {
  final StringBuffer buffer = StringBuffer();
  write(buffer);
  return '$buffer'.trimRight();
}

void _usage(ArgParser parser, List<CtlCommandGroup> groups, StringSink sink) {
  sink
    ..writeln('fushi_cli <command> [options]')
    ..writeln()
    ..writeln('commands:');
  for (final _AppCommand command in _AppCommand.values) {
    sink.writeln(ctlHelpLine(command.synopsis, command.summary, 19));
  }
  if (groups.isNotEmpty) {
    sink
      ..writeln()
      ..writeln('domains（fushi_cli <domain> --help 看子命令）:');
    for (final CtlCommandGroup group in groups) {
      sink.writeln(ctlHelpLine(group.name, group.summary, 18));
    }
  }
  sink
    ..writeln()
    ..writeln(parser.usage);
}

/// CLI 入口。所有外部依赖都可注入，便于测试。[appInstallRoots] 是找已安装 app 的目录，
/// 缺省为本机真实安装位置（[defaultFushiAppInstallRoots]），测试必须给出。
Future<ExitCode> runFushiCli(
  List<String> args, {
  Map<String, String>? environment,
  String? operatingSystem,
  String? cliExecutable,
  List<String>? appInstallRoots,
  StringSink? out,
  StringSink? err,
  CtlProcessStarter starter = startDetachedProcess,
  Duration pollInterval = const Duration(milliseconds: 250),
  List<CtlCommandGroup> groups = kCtlCommandGroups,
  Future<String?> Function()? readLine,
  Stream<List<int>>? input,
  bool? interactive,
}) async {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final ArgParser parser = buildCtlCliParser(groups);
  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    // 参数没解析出来：`--json` 位看原始参数，失败照样经 fail（--json 时 stdout 有 JSON）。
    return CommandIo.forUnparsedArgs(
      args,
      out: stdoutSink,
      err: stderrSink,
    ).fail(
      kExitUsage,
      '${e.message}\n'
      '${_rendered((StringSink sink) => _usage(parser, groups, sink))}',
    );
  }
  final CommandIo io = CommandIo.forCommand(
    results,
    out: stdoutSink,
    err: stderrSink,
  );
  final ArgResults? command = results.command;
  if (results['help'] as bool) {
    _usage(parser, groups, io.out);
    return kExitOk;
  }
  if (command == null) {
    return io.fail(
      kExitUsage,
      _rendered((StringSink sink) => _usage(parser, groups, sink)),
    );
  }
  final int? timeoutSeconds = int.tryParse(results['timeout'] as String);
  if (timeoutSeconds == null || timeoutSeconds <= 0) {
    return io.fail(kExitUsage, '--timeout 必须是正整数秒');
  }

  final Map<String, String> env = environment ?? Platform.environment;
  final String os = operatingSystem ?? Platform.operatingSystem;
  final _Cli cli = _Cli(
    io: io,
    environment: env,
    operatingSystem: os,
    cliExecutable: cliExecutable ?? Platform.resolvedExecutable,
    appInstallRoots: appInstallRoots,
    explicitApp: results['app'] as String?,
    allowLaunch: results['launch'] as bool,
    timeout: Duration(seconds: timeoutSeconds),
    starter: starter,
    pollInterval: pollInterval,
    // BUG-4862：与 app 侧（desktop_ctl_host.dart）同一套解析——FUSHI_CTL_DIR >
    // <FUSHI_TEST_ROOT>/ctl > 平台默认。漏传 testRoot 时设了测试根的调用也会
    // 打到用户的安装版（生产数据根）。
    stateDir: resolveCtlStateDir(
      environment: env,
      operatingSystem: os,
      testRoot: env['FUSHI_TEST_ROOT'],
    ),
    groups: groups,
    parser: parser,
    readLine: readLine ?? _readStdinLine,
    input: input ?? stdin,
    interactive: interactive ?? (stdin.hasTerminal && stdout.hasTerminal),
  );
  try {
    return await cli.run(command);
  } finally {
    cli.close();
  }
}

Future<String?> _readStdinLine() async => stdin.readLineSync();

class _CliFailure implements Exception {
  const _CliFailure(this.exitCode, this.message);
  final ExitCode exitCode;
  final String message;
}

class _Cli {
  _Cli({
    required this.io,
    required this.environment,
    required this.operatingSystem,
    required this.cliExecutable,
    required this.appInstallRoots,
    required this.explicitApp,
    required this.allowLaunch,
    required this.timeout,
    required this.starter,
    required this.pollInterval,
    required this.stateDir,
    required this.groups,
    required this.parser,
    required this.readLine,
    required this.input,
    required this.interactive,
  });

  /// 标准输入输出都接着终端：有人在，可以当场问。
  final bool interactive;

  /// `fushi_cli mcp` 读 JSON-RPC 的输入流（默认 stdin）。
  final Stream<List<int>> input;

  final List<CtlCommandGroup> groups;
  final Future<String?> Function() readLine;
  final ArgParser parser;

  /// 输出端（全仓 CLI 共用的约定，见 cli_output.dart）。
  final CommandIo io;
  bool get json => io.json;
  StringSink get out => io.out;
  StringSink get err => io.err;
  final Map<String, String> environment;
  final String operatingSystem;
  final String cliExecutable;
  final List<String>? appInstallRoots;
  final String? explicitApp;
  final bool allowLaunch;
  final Duration timeout;
  final CtlProcessStarter starter;
  final Duration pollInterval;
  final String? stateDir;

  CtlClient? _client;

  void close() => _client?.close();

  Future<ExitCode> run(ArgResults command) async {
    try {
      switch (_AppCommand.byName[command.name]) {
        case _AppCommand.status:
          return await _status();
        case _AppCommand.start:
          final CtlAppStatus status = await _ensureReady();
          _emit(
            status.toJson(),
            '就绪：Fushi ${status.version ?? ''}（pid ${status.pid}）',
          );
          return kExitOk;
        case _AppCommand.open:
          return await _open(command.rest);
        case _AppCommand.lookup:
          return await _lookup(command.rest);
        case _AppCommand.quit:
          return await _quit();
        case _AppCommand.mcp:
          return await _mcp(command);
        case _AppCommand.guide:
          return _guide(command);
        case null:
          final CtlCommandGroup? group = findCtlGroup(groups, command.name!);
          if (group != null) return await _runGroup(group, command);
          throw _CliFailure(kExitUsage, '未知命令：${command.name}');
      }
    } on _CliFailure catch (failure) {
      return io.fail(failure.exitCode, failure.message);
    } on CtlException catch (error) {
      return CliOutcome.failure(io, error);
    }
  }

  Future<ExitCode> _runGroup(
    CtlCommandGroup group,
    ArgResults groupArgs,
  ) async {
    final ArgResults? sub = groupArgs.command;
    if (sub == null) {
      if (groupArgs['help'] as bool) {
        _groupUsage(group, out);
        return kExitOk;
      }
      return io.fail(
        kExitUsage,
        _rendered((StringSink sink) => _groupUsage(group, sink)),
      );
    }
    final CtlCommandSpec spec = group.find(sub.name!)!;
    final ArgParser commandParser =
        parser.commands[group.name]!.commands[spec.name]!;
    if (sub['help'] as bool) {
      _commandUsage(group, spec, commandParser, out);
      return kExitOk;
    }
    return runCtlCommand(
      spec: spec,
      context: CtlCommandContext(sub, err: err),
      io: io,
      connect: () async {
        await _ensureReady();
        return _client!;
      },
      errorHints: group.errorHints,
      usage: _rendered(
        (StringSink sink) => _commandUsage(group, spec, commandParser, sink),
      ),
      readLine: readLine,
      interactive: interactive,
      delay: () => Future<void>.delayed(pollInterval),
    );
  }

  Future<ExitCode> _status() async {
    final CtlAppStatus? status = await _probe();
    if (status == null) {
      _emit(const <String, Object?>{'running': false}, 'Fushi 没有在运行');
      return kExitUnavailable;
    }
    _emit(<String, Object?>{
      'running': true,
      ...status.toJson(),
    }, 'Fushi 正在运行（pid ${status.pid}，${status.initialised ? '已就绪' : '初始化中'}）');
    return kExitOk;
  }

  Future<ExitCode> _open(List<String> rest) async {
    if (rest.length != 1) {
      throw _CliFailure(
        kExitUsage,
        '用法：fushi_cli ${_AppCommand.open.synopsis}',
      );
    }
    final String target = ctlAbsolutePath(rest.single);
    await _ensureReady();
    final CtlOpenKind? kind = await _client!.open(target);
    _emit(<String, Object?>{
      'ok': true,
      'target': target,
      'kind': kind?.wireName,
    }, '已交给 Fushi 打开：$target');
    return kExitOk;
  }

  Future<ExitCode> _lookup(List<String> rest) async {
    final String word = rest.join(' ').trim();
    if (word.isEmpty) {
      throw _CliFailure(
        kExitUsage,
        '用法：fushi_cli ${_AppCommand.lookup.synopsis}',
      );
    }
    await _ensureReady();
    await _client!.lookup(word);
    _emit(<String, Object?>{'ok': true, 'word': word}, '已弹出查词：$word');
    return kExitOk;
  }

  Future<ExitCode> _quit() async {
    final CtlAppStatus? status = await _probe();
    if (status == null) {
      _emit(const <String, Object?>{
        'ok': true,
        'running': false,
      }, 'Fushi 没有在运行');
      return kExitOk;
    }
    await _client!.quit();
    _emit(<String, Object?>{'ok': true, 'pid': status.pid}, '已请求 Fushi 退出');
    return kExitOk;
  }

  /// 读内置的操作流程。文字编在程序里，不连 app。
  ExitCode _guide(ArgResults command) {
    final String topics = aiGuideTopics.join(' | ');
    if (command['help'] as bool) {
      out
        ..writeln('fushi_cli guide [<主题>]')
        ..writeln('  给 AI 照着执行的操作流程；不给主题 = 总入口。')
        ..writeln('  主题：$topics');
      return kExitOk;
    }
    if (command.rest.length > 1) {
      throw const _CliFailure(kExitUsage, '一次只读一个主题');
    }
    final AiGuidePage? page = aiGuidePage(command.rest.firstOrNull);
    if (page == null) {
      throw _CliFailure(kExitUsage, '没有主题「${command.rest.first}」；可选：$topics');
    }
    _emit(page.toJson(), page.text);
    return kExitOk;
  }

  /// `fushi_cli mcp`：stdio ↔ app 控制通道 `/mcp` 的桥（[McpStdioBridge]）。
  ///
  /// 每条消息现读发现文件；app 没在运行时按全局 `--launch` 拉起（并发的消息共用
  /// 同一次拉起），`--no-launch` 时直接回「Fushi 没有在运行」。
  Future<ExitCode> _mcp(ArgResults command) async {
    if (command['help'] as bool) {
      out
        ..writeln('fushi_cli mcp [--token <令牌>]')
        ..writeln('  MCP server（stdio）。在 MCP 客户端配置里把它当本地服务器启动，')
        ..writeln(
          '  配对令牌放环境变量 $kMcpTokenEnv（Fushi › 设置 › 模型 › LLM › AI 助手里生成）。',
        )
        ..writeln()
        ..writeln(parser.commands['mcp']!.usage);
      return kExitOk;
    }
    final String token =
        ((command['token'] as String?) ?? environment[kMcpTokenEnv] ?? '')
            .trim();
    if (token.isEmpty) {
      throw const _CliFailure(
        kExitUsage,
        '缺少配对令牌：在 Fushi › 设置 › 模型 › LLM › AI 助手里生成，'
        '放进 MCP 客户端配置的环境变量 $kMcpTokenEnv',
      );
    }
    final String dir = _requireStateDir();
    Future<CtlEndpoint?>? launching;
    Future<CtlEndpoint?> locate() async {
      final CtlEndpoint? current = await _probe() == null
          ? null
          : await readCtlEndpoint(dir);
      if (current != null || !allowLaunch) return current;
      final Future<CtlEndpoint?> pending = launching ??= () async {
        try {
          await _ensureReady();
          return await readCtlEndpoint(dir);
        } on _CliFailure catch (failure) {
          err.writeln('[fushi_cli mcp] ${failure.message}');
          return null;
        } finally {
          launching = null;
        }
      }();
      return pending;
    }

    final McpStdioBridge bridge = McpStdioBridge(
      token: token,
      endpoint: locate,
      output: out,
      log: err,
    );
    return bridge.run(input);
  }

  String _requireStateDir() {
    final String? dir = stateDir;
    if (dir == null) {
      throw const _CliFailure(
        kExitConfig,
        '无法确定控制通道目录（缺 HOME / LOCALAPPDATA），可用 $kCtlDirEnv 指定',
      );
    }
    return dir;
  }

  /// 连上正在运行的 app 并取状态；没在运行（无发现文件 / 端口没人听 / token 不对）返回 null。
  Future<CtlAppStatus?> _probe() async {
    final CtlEndpoint? endpoint = await readCtlEndpoint(_requireStateDir());
    if (endpoint == null) return null;
    final CtlClient client = _replaceClient(endpoint);
    try {
      return await client.status();
    } on CtlException catch (error) {
      // 残留的发现文件：端口已没人听，或被别的进程复用。本 app 对带对 token、不带
      // Origin 的 status 只会回 200；任何 4xx（token 对不上、别的服务的 404/403、
      // 同机 fushi_server 管理接口的鉴权失败……）都说明对面不是这次的 app。
      // 5xx 仍上抛：那更像是本 app 自己出错，不该再拉起第二个实例掩盖它。
      if (error.isUnreachable || error.code == 'protocol') return null;
      final int? status = error.statusCode;
      if (status != null && status >= 400 && status < 500) return null;
      rethrow;
    }
  }

  CtlClient _replaceClient(CtlEndpoint endpoint) {
    final CtlClient? current = _client;
    if (current != null &&
        current.endpoint.port == endpoint.port &&
        current.endpoint.token == endpoint.token) {
      return current;
    }
    current?.close();
    return _client = CtlClient(
      endpoint,
      // 宿主经 HTTP 收下请求、忽略了它没声明的参数（多半是拼错的 flag 或给更新版本写
      // 的脚本）：照常执行，在这里告警一次。
      onIgnoredParams: (String method, String path, List<String> names) =>
          err.writeln('警告：$method $path 忽略了未声明的参数：${names.join(', ')}'),
    );
  }

  /// 确保 app 在运行且初始化完成；没在运行就拉起。
  Future<CtlAppStatus> _ensureReady() async {
    final DateTime deadline = DateTime.now().add(timeout);
    CtlAppStatus? status = await _probe();
    if (status == null) {
      if (!allowLaunch) {
        throw const _CliFailure(
          kExitUnavailable,
          'Fushi 没有在运行（已指定 --no-launch）',
        );
      }
      final String? app = await locateFushiApp(
        environment: environment,
        operatingSystem: operatingSystem,
        cliExecutable: cliExecutable,
        explicitPath: explicitApp,
        installRoots: appInstallRoots,
      );
      if (app == null) {
        throw const _CliFailure(
          kExitUnavailable,
          '找不到 Fushi app，请用 --app <路径> 或环境变量 $kFushiAppEnv 指定',
        );
      }
      if (!json) err.writeln('正在启动 Fushi：$app');
      try {
        await launchFushiApp(
          app,
          operatingSystem: operatingSystem,
          starter: starter,
        );
      } on ProcessException catch (error) {
        throw _CliFailure(kExitUnavailable, '启动 Fushi 失败：${error.message}');
      }
    }
    while (status == null || !status.initialised) {
      if (DateTime.now().isAfter(deadline)) {
        throw _CliFailure(
          kExitTempFail,
          status == null
              ? '等待 Fushi 控制通道超时（${timeout.inSeconds}s）。若 app 已打开，可能是不带控制通道的旧版本'
              : '等待 Fushi 初始化完成超时（${timeout.inSeconds}s）',
        );
      }
      await Future<void>.delayed(pollInterval);
      status = await _probe();
    }
    return status;
  }

  void _emit(Map<String, Object?> payload, String human) =>
      io.emit(payload, human);
}
