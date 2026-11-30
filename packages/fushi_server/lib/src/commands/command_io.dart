/// 离线命令模块共用的输出与退出码约定（缺口盘点第 7 节）。
///
/// - 退出码：0 成功、1 业务失败、64 用法错误、65 数据格式不对、66 找不到输入 / 配置、
///   69 依赖不可用（缺原生库 / 模型 / 凭据）、75 暂时失败（冲突：数据目录被 serve 或另一条
///   离线命令占着，与 `ctl` 的 409 → 75 同义；或外部服务暂时不可用，稍后重试）、77 鉴权失败。
///   全部 CLI 命令模块的退出码只在这里定义一次，别的文件 import 这里的常量。远程更新装完 / 还原后要求重启用的是另一个专用码
///   `kExitSelfUpdated`（10，server_self_updater.dart）：服务单元据此「75 不重启、
///   10 重启」，冲突不会被服务管理器无限重启。
/// - `--json` 的 stdout 隔离在 CLI 入口整体做（json_stdout_isolation.dart）：后台
///   isolate 的 `print`、原生库的 `printf` 一律改道 stderr，命令只管把结果写 stdout。
/// - `--json`：机器可读结果整段打到 stdout；进度与诊断一律走 stderr，不混进 JSON。
///
/// 输出流可注入（测试捕获 stdout 而不必起子进程）；缺省就是进程的 stdout / stderr。
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_server/src/server_language.dart';

const int kExitOk = 0;
const int kExitFailure = 1;
const int kExitUsage = 64;

/// 输入数据格式不对（EX_DATAERR）。
const int kExitDataError = 65;
const int kExitNoInput = 66;
const int kExitUnavailable = 69;

/// 暂时失败，稍后重试（EX_TEMPFAIL）。
const int kExitTempFail = 75;

/// 冲突（数据目录被占着）：属于「暂时失败」，与 [kExitTempFail] 同一个码。
const int kExitConflict = kExitTempFail;

/// 鉴权失败（EX_NOPERM）。
const int kExitNoPerm = 77;

/// 一个命令模块的输出端：全部 CLI 命令模块共用这一份（`subs` / `video` / `leaderboard`
/// 原先另有一份 `CliIo`，已收进这里；守卫 `cli_output_convention_guard_test.dart` 钉住
/// 「CLI 输出约定只定义一次」）。
///
/// [json] 是这次调用要不要机器可读输出；命令按需用 [withJson] 换开关，[fail] 在
/// `--json` 时额外给 stdout 一份 `{"ok":false,...}`。
class CommandIo {
  const CommandIo({StringSink? out, StringSink? err, this.json = false})
    : _out = out,
      _err = err;

  final StringSink? _out;
  final StringSink? _err;

  /// 是否以 JSON 输出结果。
  final bool json;

  /// 结果（人读文本或 `--json` 的 JSON）。缺省取进程的 stdout，取用时才解析，
  /// 以便 CLI 入口的 stdout 隔离（json_stdout_isolation.dart）先接管。
  StringSink get out => _out ?? stdout;

  /// 进度与诊断。
  StringSink get err => _err ?? stderr;

  /// 换一个 json 开关的同通道副本。
  CommandIo withJson(bool value) =>
      CommandIo(out: _out, err: _err, json: value);

  /// `--json` 结果（缩进两格，便于人眼复查；脚本照样能 `jq`）。
  void writeJson(Object? value) =>
      out.writeln(const JsonEncoder.withIndent('  ').convert(value));

  /// 用法错误：消息 + 用法行打到 stderr，返回 64。
  int usage(String message, String usageLine) {
    err.writeln(message);
    err.writeln(tr('用法: $usageLine', 'Usage: $usageLine'));
    return kExitUsage;
  }

  /// 统一的错误出口：`--json` 时同时在 stdout 给一个 `{"ok":false,...}`，脚本不用
  /// 解析 stderr 也能拿到原因；返回 [code] 便于 `return io.fail(...)`。
  int fail(
    int code,
    String message, {
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    err.writeln(message);
    if (json) {
      writeJson(<String, Object?>{
        'ok': false,
        'exitCode': code,
        'error': message,
        ...extra,
      });
    }
    return code;
  }
}

/// 全部 CLI 命令的 `--json` 都由这里挂上（叶子参数表或命令层），help 文案只有这一份。
ArgParser addJsonFlag(ArgParser parser) => parser
  ..addFlag(
    'json',
    negatable: false,
    help: tr('输出机器可读 JSON（stdout）', 'Output machine-readable JSON (stdout)'),
  );

/// 这一层参数表有没有要 `--json`（未登记 `--json` 时按 false）。
bool wantsJson(ArgResults results) =>
    results.options.contains('json') && results['json'] as bool;

/// 这次调用的命令链（`audiobook` → `align` …）里有没有哪一层要了 `--json`。
bool commandChainWantsJson(ArgResults results) {
  ArgResults? level = results;
  while (level != null) {
    if (wantsJson(level)) return true;
    level = level.command;
  }
  return false;
}
