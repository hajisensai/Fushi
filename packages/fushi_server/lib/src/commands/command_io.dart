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

/// 一个命令模块的输出端。
class CommandIo {
  const CommandIo({StringSink? out, StringSink? err}) : _out = out, _err = err;

  final StringSink? _out;
  final StringSink? _err;

  StringSink get out => _out ?? stdout;
  StringSink get err => _err ?? stderr;

  /// `--json` 结果（缩进两格，便于人眼复查；脚本照样能 `jq`）。
  void json(Object? value) =>
      out.writeln(const JsonEncoder.withIndent('  ').convert(value));

  /// 用法错误：消息 + 用法行打到 stderr，返回 64。
  int usage(String message, String usageLine) {
    err.writeln(message);
    err.writeln(tr('用法: $usageLine', 'Usage: $usageLine'));
    return kExitUsage;
  }
}

/// 子命令（`import epub` 里的 `epub`）的叶子参数表上都挂同一个 `--json`。
ArgParser addJsonFlag(ArgParser parser) => parser
  ..addFlag(
    'json',
    negatable: false,
    help: tr('输出机器可读 JSON（stdout）', 'Output machine-readable JSON (stdout)'),
  );

/// 叶子命令有没有要 `--json`。
bool wantsJson(ArgResults leaf) =>
    leaf.options.contains('json') && leaf['json'] as bool;
