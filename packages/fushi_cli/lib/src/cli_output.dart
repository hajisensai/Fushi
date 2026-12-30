/// 全仓命令行的输出约定——**只此一份**：`fushi_cli`（驱动桌面 app）与 `fushi_server`
/// （服务端离线命令 / `ctl`）都从这里取。守卫有两层：`fushi_cli` 的
/// `test/cli_output_convention_guard_test.dart` 扫 `packages/` 下**每个带 `bin/` 的包**的
/// lib/ 与 bin/（源码层：不另立、失败不绕过 [CommandIo.fail]、输出端只在分发处建）；
/// `fushi_server` 那份只走服务端真参数表的行为层（`--json` 都出自 [addJsonFlag]）。退出码只取
/// 本表由类型（[ExitCode]）+ strict-casts + analyzer 插件规则 `fushi_exit_code_from_table` 保证。
///
/// - 退出码（sysexits）：0 成功、1 业务失败、64 用法错误、65 数据格式不对、66 找不到输入、
///   69 依赖不可用（app 没在运行 / 缺原生库 / 模型 / 凭据）、75 暂时失败（数据目录被 serve
///   或另一条离线命令占着、app 还在初始化、外部服务暂时不可用，稍后重试）、76 对端回的东西
///   不合约定（app 的回复缺字段 / 形状不对）、77 鉴权失败、78 配置错误（解析不出控制通道
///   目录之类）。fushi_server 远程更新装完要求重启用的是另一个专用码
///   [kExitSelfUpdated]（10）：服务单元据此「75 不重启、10 重启」。批量写操作有成有败是
///   [kExitPartial]（11）；要用户先选「用 API 还是外部 AI 自己做」是 [kExitChoiceRequired]
///   （12）。**退出码只取本表的常量**：
///   类型 [ExitCode] 的构造函数私有，表外的数字编译不过。
/// - 输出端：一次调用一个 [CommandIo]，只由 CLI 的分发处按 [CommandIo.forCommand] 从解析
///   结果建一次（`--json` 位随之定死），再传给各命令；命令自己不建、不换 json 位。
/// - `--json`：只由 [addJsonFlag] 挂、只由 [wantsJson] / [commandChainWantsJson] 读。
///   机器可读结果整段打到 stdout，一律经 [CommandIo.writeJson] / [CommandIo.emit]
///   （[formatJson] 的缩进两格）；失败一律 `return io.fail(…)` / `io.usage(…)`（stderr 给人读的
///   原因，`--json` 时 stdout 再给一个 `{"ok":false,"exitCode":…,"error":…}`），不写成
///   「`err.writeln` 再 `return` 退出码」；进度与诊断走 stderr，不混进 JSON。
///   流式事件（一事件一行）用 [jsonLine]。
/// - 人读文案语言：进程级一份 [outputLanguage]，文案就地写成 `tr('中文', 'English')`。
///
/// 输出流可注入（测试捕获 stdout 而不必起子进程）；缺省就是进程的 stdout / stderr。
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

// ── 退出码 ──────────────────────────────────────────────────────────────

/// 进程退出码：值只能是下面这张表里的常量。
///
/// 构造函数私有，本文件以外拿不到「把任意 int 变成退出码」的口子：命令函数、[CommandIo.fail] /
/// [CommandIo.usage]、`fushi_cli` 的 `_CliFailure`、`fushi_server` 的 `CliModule.run`（以及一路
/// 往上到两个 `bin/` 入口的 `runFushiCli` / `runFushiServerCli`）都以 [ExitCode] 为类型，表外的
/// 数字（`return 70;`、switch 分支 `=> 71`、`throw _CliFailure(70, …)`、局部变量）编译不过。
/// `implements int`：进程入口 `exitCode = …`、`--json` 失败文档里的 `exitCode` 字段、测试里
/// `expect(code, 64)` 都直接当 int 用；反方向（int → [ExitCode]）只有本文件能做。运行期按类型认值
/// （`as ExitCode`、`is` / 模式、`List<ExitCode>.from`、`cast` / `whereType<ExitCode>` 这类泛型）与
/// `exit(…)` / `exitCode = …` 收裸 int，由 analyzer 插件规则 `fushi_exit_code_from_table`
/// （`packages/fushi_lints`）在全部 CLI 包里判红。
extension type const ExitCode._(int value) implements int {}

const ExitCode kExitOk = ExitCode._(0);
const ExitCode kExitFailure = ExitCode._(1);

/// 用法错误（EX_USAGE）。
const ExitCode kExitUsage = ExitCode._(64);

/// 输入数据格式不对（EX_DATAERR）。
const ExitCode kExitDataError = ExitCode._(65);

/// 找不到输入（EX_NOINPUT）。
const ExitCode kExitNoInput = ExitCode._(66);

/// 依赖不可用（EX_UNAVAILABLE）。
const ExitCode kExitUnavailable = ExitCode._(69);

/// 暂时失败，稍后重试（EX_TEMPFAIL）。
const ExitCode kExitTempFail = ExitCode._(75);

/// 冲突（数据目录被占着）：属于「暂时失败」，与 [kExitTempFail] 同一个码。
const ExitCode kExitConflict = kExitTempFail;

/// 对端（app / 服务端）回的东西不合约定：缺该有的字段、形状不对（EX_PROTOCOL）。
const ExitCode kExitProtocol = ExitCode._(76);

/// 鉴权失败（EX_NOPERM）。
const ExitCode kExitNoPerm = ExitCode._(77);

/// 配置错误（EX_CONFIG）。
const ExitCode kExitConfig = ExitCode._(78);

/// 服务端退出码：装好了新版（或启动收尾把中断的换包还原了），等服务管理器重启。
///
/// 专用码，不与任何别的退出码共用：75（EX_TEMPFAIL）是冲突（数据目录被占、端口被占、
/// ctl 409……，即 [kExitConflict]），服务单元要能「75 不重启、
/// 这个码重启」——两者共用一个码时，数据目录被另一个实例占着的服务端会被服务管理器
/// 无限重启。选 10：非零（systemd `Restart=on-failure`、NSSM 默认都会拉起），不在
/// LSB（1–7）、sysexits（64–78）、shell（≥126）与 systemd 自用（200+）的有含义区间里。
/// 契约钉在 fushi_server 的 `cli_exit_code_test.dart`。
const ExitCode kExitSelfUpdated = ExitCode._(10);

/// 批量写操作只做成了一部分：做成的已经落地，失败明细在输出里。脚本只看退出码也能发现，
/// 又和「什么都没做成」（[kExitFailure]）分得开。取值理由同 [kExitSelfUpdated]。
/// 判定只有一处：`ctl_write_outcome.dart` 的 `writeOutcomeExitCode`。
const ExitCode kExitPartial = ExitCode._(11);

/// 什么都没做，等用户先做一个选择：这个操作会用到 AI，还没决定用 API 还是由外部 AI 自己做。
/// `--json` 的 `details` 里有要问的内容和重发时要带的参数。单列一个码，外部 AI 只看退出码
/// 就知道该去问人，而不是当失败重试。取值理由同 [kExitSelfUpdated]。
const ExitCode kExitChoiceRequired = ExitCode._(12);

// ── 人读文案语言 ────────────────────────────────────────────────────────

/// 环境变量覆盖：`FUSHI_LANGUAGE=zh|en`。
const String kOutputLanguageEnv = 'FUSHI_LANGUAGE';
const String kOutputLanguageEnglish = 'en';
const String kOutputLanguageChinese = 'zh';
const List<String> kOutputLanguages = <String>[
  kOutputLanguageEnglish,
  kOutputLanguageChinese,
];
const String kDefaultOutputLanguage = kOutputLanguageEnglish;

String _outputLanguage = kDefaultOutputLanguage;

/// 当前人读输出语言（`en` / `zh`）：CLI 帮助 / 提示 / 错误、服务端日志与 admin API 错误文案。
String get outputLanguage => _outputLanguage;

/// 设输出语言；不认识的值回落默认（英文），不抛——这里只管显示。
set outputLanguage(String value) {
  final String v = value.trim().toLowerCase();
  _outputLanguage = kOutputLanguages.contains(v) ? v : kDefaultOutputLanguage;
}

/// 按当前语言二选一。
String tr(String zh, String en) =>
    _outputLanguage == kOutputLanguageChinese ? zh : en;

// ── JSON 渲染 ──────────────────────────────────────────────────────────

/// 机器可读结果的唯一渲染：缩进两格（便于人眼复查；脚本照样能 `jq`）。
String formatJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

/// 单行紧凑 JSON：流式事件（一事件一行，NDJSON），以及人读表格 / 提示里内嵌的一个值。
String jsonLine(Object? value) => jsonEncode(value);

// ── 终端控制字符 ────────────────────────────────────────────────────────

/// 会被终端当指令执行的字符：C0（除换行、制表）/ DEL / C1，以及不跟换行的回车。
final RegExp _terminalControls = RegExp(
  r'[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]|\r(?!\n)',
);

/// 同上，但留着回车：stderr 的进度行靠它原地刷新。
final RegExp _progressControls = RegExp(
  r'[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]',
);

final RegExp _cellControls = RegExp(
  r'[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]',
);

/// 对端报上来的文本（设备名、应用版本、标题……）放进人读列表的一格：控制字符、双向控制符连同
/// 换行 / 制表都换成空格，一条不能改写终端、也不能冒充成几行。null 是空串。
String terminalCell(Object? value) =>
    '${value ?? ''}'.replaceAll(_cellControls, ' ');

/// 人读输出端：写出去之前剥掉终端控制字符。打印的内容里有对端自报的名字、下载站的标题，
/// 不逐处过滤，统一在这里拦。
final class _TerminalSafeSink implements StringSink {
  const _TerminalSafeSink(this._inner, this._strip);

  final StringSink _inner;
  final RegExp _strip;

  @override
  void write(Object? object) => _inner.write('$object'.replaceAll(_strip, ''));

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) =>
      _inner.writeln('$object'.replaceAll(_strip, ''));
}

// ── 输出端 ─────────────────────────────────────────────────────────────

/// 一个命令的输出端：全部 CLI 命令共用这一份。
///
/// [json] 是这次调用要不要机器可读输出；[fail] 在 `--json` 时额外给 stdout 一份
/// `{"ok":false,...}`。CLI 的 lib/ 与 bin/ 里只有分发处建它（[CommandIo.forCommand]，
/// 外加参数还没解析出来的出口 [CommandIo.forUnparsedArgs]），命令拿传进来的那一个，不自己建、
/// 不换 json 位——守卫按构造点账本钉住。直接给 [json] 的构造留给测试注入。
class CommandIo {
  const CommandIo({
    StringSink? out,
    StringSink? err,
    this.json = false,
    this.streaming = false,
  }) : _out = out,
       _err = err;

  /// 一次调用的输出端：`--json` 位取自 [results] 的整条命令链（[commandChainWantsJson]）。
  /// CLI 的分发处建一次，传给命令；命令层不自己建。
  CommandIo.forCommand(ArgResults results, {StringSink? out, StringSink? err})
    : _out = out,
      _err = err,
      json = commandChainWantsJson(results),
      streaming = _commandChainFollows(results);

  /// 参数表解析失败（[FormatException]）时的输出端：没有解析结果可走命令链，`--json`
  /// 位（[streaming] 同理）就看原始参数里（`--` 之前）有没有 `--json`，失败照样经
  /// [fail] 给 stdout 一份 `{"ok":false,…}`。只给分发处的解析失败出口用。
  CommandIo.forUnparsedArgs(
    List<String> args, {
    StringSink? out,
    StringSink? err,
  }) : _out = out,
       _err = err,
       json = args.takeWhile((String a) => a != '--').contains('--json'),
       streaming = args
           .takeWhile((String a) => a != '--')
           .any((String a) => a == '--follow' || a == '-f');

  final StringSink? _out;
  final StringSink? _err;

  /// 是否以 JSON 输出结果。
  final bool json;

  /// 持续输出（`--follow`）：读的一方按行解析，所以失败文档也只占一行。跟着这次调用走，
  /// 不由命令逐处传——连上之前（读配置、证书）的失败不经过命令。
  final bool streaming;

  /// 结果（人读文本或 `--json` 的 JSON）。缺省取进程的 stdout，取用时才解析，
  /// 以便 CLI 入口的 stdout 隔离先接管。人读文本剥掉终端控制字符；JSON 是
  /// 给程序读的，原样（ESC 这类 C0 在 JSON 字符串里本来就转义了）。
  StringSink get out => json
      ? _out ?? stdout
      : _TerminalSafeSink(_out ?? stdout, _terminalControls);

  /// 进度与诊断。
  StringSink get err => _TerminalSafeSink(_err ?? stderr, _progressControls);

  /// `--json` 结果。
  void writeJson(Object? value) => out.writeln(formatJson(value));

  /// 同一个结果的两种呈现：`--json` 时 [value]，否则人读的 [human]。
  void emit(Object? value, String human) {
    if (json) {
      writeJson(value);
    } else {
      out.writeln(human);
    }
  }

  /// 用法错误：消息 + 用法行，经 [fail] 以 64 结束。
  ExitCode usage(String message, String usageLine) => fail(
    kExitUsage,
    '$message\n${tr('用法: $usageLine', 'Usage: $usageLine')}',
  );

  /// 统一的错误出口：原因打到 stderr；`--json` 时同时在 stdout 给一个
  /// `{"ok":false,...}`，脚本不用解析 stderr 也能拿到原因；返回 [code] 便于
  /// `return io.fail(...)`。[streaming] 时失败文档只占一行。
  ExitCode fail(
    ExitCode code,
    String message, {
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    err.writeln(message);
    if (json) {
      final Map<String, Object?> document = <String, Object?>{
        'ok': false,
        'exitCode': code,
        'error': message,
        ...extra,
      };
      out.writeln(streaming ? jsonLine(document) : formatJson(document));
    }
    return code;
  }
}

// ── --json 的登记与读取 ────────────────────────────────────────────────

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

bool _commandChainFollows(ArgResults results) {
  for (ArgResults? level = results; level != null; level = level.command) {
    if (level.options.contains('follow') && level['follow'] == true) {
      return true;
    }
  }
  return false;
}

/// 自检：递归走遍 [root] 的每一层命令，返回登记了 `json` 却与 [addJsonFlag] 挂出的那一个
/// 不一致（不是 flag / 可取反 / help 或缩写不同）的命令路径；登记了 `json` 的层同时记进
/// [registered]。给各 CLI 包的输出约定守卫用，证明每个 `--json` 都出自 [addJsonFlag]。
List<String> jsonFlagDrift(ArgParser root, {List<String>? registered}) {
  final Option canonical = addJsonFlag(ArgParser()).options['json']!;
  final List<String> drift = <String>[];
  void walk(ArgParser parser, String path) {
    final Option? own = parser.options['json'];
    if (own != null) {
      registered?.add(path);
      if (!own.isFlag ||
          own.negatable != canonical.negatable ||
          own.help != canonical.help ||
          own.abbr != canonical.abbr) {
        drift.add('$path: help=${own.help} negatable=${own.negatable}');
      }
    }
    parser.commands.forEach(
      (String name, ArgParser sub) =>
          walk(sub, path == '<root>' ? name : '$path $name'),
    );
  }

  walk(root, '<root>');
  return drift;
}

/// 不可恢复的删除没给 `--yes` 时的用法错误（退出码 64）。两个 CLI、在线与离线命令共用
/// 这一句；哪些命令要，在线命令由操作声明派生（`OpSpec.irreversibleDelete`）。
String irreversibleDeleteRefusal(
  String Function(String zh, String en) translate,
) => translate(
  '删除后不能恢复，确认请加 --yes',
  'This cannot be undone; add --yes to confirm the deletion',
);
