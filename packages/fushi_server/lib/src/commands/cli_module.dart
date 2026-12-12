/// 顶层子命令模块的契约：`cli.dart` 只做分发，各功能域的命令各住一个文件。
///
/// 新增一组命令 = 新建一个 [CliModule] 实现并加进 `kCliModules`（cli_modules.dart），
/// 不要再往 `cli.dart` 里堆 switch 分支。
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/server_runtime.dart';

/// 一次命令调用的上下文。
class CliContext {
  const CliContext({
    required this.configFile,
    required this.verbose,
    required this.io,
    this.commandLabel,
  });

  /// 分发处与测试夹具共用的唯一建法：输出端按 [CommandIo.forCommand] 从命令链定 `--json`
  /// 位，[commandLabel] 取命令链摘要。[out] / [err] 只给测试注入（缺省进程的 stdout / stderr）。
  factory CliContext.forCommand(
    ArgResults command, {
    required File configFile,
    required bool verbose,
    StringSink? out,
    StringSink? err,
  }) => CliContext(
    configFile: configFile,
    verbose: verbose,
    io: CommandIo.forCommand(command, out: out, err: err),
    commandLabel: commandChainLabel(command),
  );

  final File configFile;
  final bool verbose;

  /// 这次调用的输出端：`cli.dart` 分发处按 [CommandIo.forCommand] 从命令链建一次
  /// （`--json` 位随之定死）。模块不自己建、不换 json 位：结果 `io.emit` / `io.writeJson`，
  /// 失败 `return io.fail(…)` / `io.usage(…)`（BUG-5646）。
  final CommandIo io;

  /// 命令链摘要（`audiobook align`），写进数据目录锁文件给被拒的进程看。
  final String? commandLabel;

  /// 离线命令的标准前置（打开配置 / 数据库 / 宿主装配；数据目录被占 → 75），见 [withServerRuntime]。
  Future<ExitCode> withRuntime(
    Future<ExitCode> Function(ServerRuntime rt) body, {
    bool serve = false,
  }) => withServerRuntime(
    configFile,
    verbose,
    body,
    io: io,
    serve: serve,
    command: commandLabel,
  );
}

/// 一组顶层子命令。
abstract class CliModule {
  const CliModule();

  /// 本模块拥有的顶层命令名（如 `import`、`subs`）。
  List<String> get commands;

  /// 给每个顶层命令登记参数表（`parser.addCommand(name, …)`）。
  void register(ArgParser parser);

  /// 用法说明（并入 `fushi_server --help`）。
  String get usage;

  /// 执行 [name] 命令。返回进程退出码。
  Future<ExitCode> run(String name, ArgResults command, CliContext ctx);
}

/// 命令链摘要（`audiobook align`），写进数据目录锁文件。
String commandChainLabel(ArgResults command) {
  final List<String> names = <String>[];
  ArgResults? level = command;
  while (level != null) {
    final String? name = level.name;
    if (name != null) names.add(name);
    level = level.command;
  }
  return names.join(' ');
}
