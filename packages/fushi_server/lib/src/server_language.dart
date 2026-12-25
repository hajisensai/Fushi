/// 定服务端进程的人读输出语言（CLI 帮助 / 提示 / 错误、日志、admin API 错误文案）。
///
/// 语言状态与 `tr('中文', 'English')` 本身是全仓 CLI 共用的一份（`package:fushi_cli/cli_output.dart`
/// 的 [outputLanguage]）；这里只管服务端特有的「从环境变量 / 配置文件定语言」：CLI 入口在建
/// 参数解析器之前按 [resolveServerLanguage] 定下来（帮助文案建 parser 时就要用），WebUI 改了
/// 配置里的 `language` 时 [AdminContext.updateConfig] 再设一次。
library;

import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/config/server_config.dart';

final RegExp _languageLine = RegExp(
  r'''^language:\s*["']?([A-Za-z]+)["']?\s*(?:#.*)?$''',
  multiLine: true,
);

/// 定 CLI 的输出语言：`FUSHI_LANGUAGE` > 配置文件里的 `language`（文件在但没写这一行
/// = 旧配置，按 [ServerConfig.legacyLanguage]）> 默认英文（还没有配置文件，如 `init`）。
///
/// 在参数解析之前调用，所以自己从 [args] 里找 `--config` / `-c`（重复给时与参数解析一样取最后一个：容器里的包装
/// 脚本总在最前面垫一个默认路径；缺省 [defaultConfigFileName]），只读 `language:` 一行：配置文件不存在、读不了或写坏了
/// 都不影响这里，后面真正加载配置时再报错（那条报错也就按这里定的语言出）。
String resolveServerLanguage(
  List<String> args, {
  required String defaultConfigFileName,
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String fromEnv = (env[kOutputLanguageEnv] ?? '').trim().toLowerCase();
  if (ServerConfig.supportedLanguages.contains(fromEnv)) return fromEnv;
  final String path = _configPathFromArgs(args) ?? defaultConfigFileName;
  try {
    final File file = File(path);
    if (file.existsSync()) {
      final Match? m = _languageLine.firstMatch(file.readAsStringSync());
      if (m == null) return ServerConfig.legacyLanguage; // 加这个键之前的旧配置
      final String v = m.group(1)!.toLowerCase();
      if (ServerConfig.supportedLanguages.contains(v)) return v;
    }
  } on FileSystemException {
    // 读不了就用默认；真正的加载会报错。
  }
  return ServerConfig.defaultLanguage;
}

String? _configPathFromArgs(List<String> args) {
  String? path;
  for (int i = 0; i < args.length; i++) {
    final String a = args[i];
    if (a == '--') break;
    if (a == '--config' || a == '-c') {
      if (++i < args.length) path = args[i];
    } else if (a.startsWith('--config=')) {
      path = a.substring('--config='.length);
    } else if (a.startsWith('-c') && a.length > 2) {
      path = a.substring(2);
    }
  }
  return path;
}
