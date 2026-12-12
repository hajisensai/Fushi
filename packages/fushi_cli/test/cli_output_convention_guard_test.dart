/// 守卫：全仓命令行的输出约定（退出码表、`--json` 的登记与读取、JSON 渲染、输出通道）
/// 只定义一次——在 `fushi_cli` 的 `lib/src/cli_output.dart`。
///
/// 起因：`fushi_cli`（`kCliExit*`、内联 `JsonEncoder`）与 `fushi_server`（`command_io.dart`、
/// `CliIo`、各模块本地 `_exit*` 常量与 `return 64;` 字面量、`_pretty`）各有一份，help 文案与
/// JSON 形态已经各自漂移（BUG-5646）。现在两个包都从 cli_output.dart 取。
///
/// 判据分两层：
/// 1. 行为层（主判据）：从 CLI 真正用的参数表递归走遍每一层命令，凡登记了 `json` 的，
///    必须与 [addJsonFlag] 挂出来的那一个完全一致。本包走 [buildCtlCliParser]；
///    `fushi_server` 的参数表由它自己的 `cli_output_convention_guard_test.dart` 走
///    （本包不能反向依赖服务端）。
/// 2. 源码层（补判据）：扫 `packages/` 下**每一个带 `bin/` 的包**（即每个 CLI 包）的
///    `lib/` 与 `bin/`：除 cli_output.dart 外不许另立退出码常量（含取表里值的别名）/ 输出
///    通道类 / `--json` 登记或读取函数，不许内联 `addFlag('json'` / `['json']`，失败不许
///    写成「`…err.writeln(…)` 再 `return` 退出码」（含级联 `io.err..writeln(…)`）——写 stderr 后第一条 return 只能是
///    `io.fail(…)` / `io.usage(…)` / `kExitOk` / `0` / `null`（`--json` 时 stdout 才有
///    `{"ok":false,…}`；已写出整份 JSON 结果文档再按成败返回码的，点名进
///    [_kResultDocReturnLedger]），不许把原始编码器的结果直接写到输出流；命令层文件（import 了
///    `package:args` 的）里的 `jsonEncode` / `JsonEncoder` 只允许 [_kEncoderLedger] 登记的
///    落盘 / 线上格式用途，计数必须与现状相等（新增一处或删掉一处都要改账本）。失败出口一条是
///    结构判据：在去掉注释与字符串内容的代码上判，括号配平，字符串里的 `;` 不截断。
///
/// 「退出码只取表里的值」不靠正则追写法，靠类型：表里的常量是 [ExitCode]（构造函数私有的
/// extension type），[CommandIo.fail] / `usage`、各命令函数、`CliModule.run` 一路到两个 `bin/`
/// 入口都以它为类型，`return 70;`、switch 分支 `=> 71`、`throw _CliFailure(70, …)` 直接编译不过；
/// 每个带 `bin/` 的包的 analysis_options.yaml 开着 `strict-casts`，`dynamic` 值（`70 as dynamic`、
/// 从 jsonDecode / `Map<String, dynamic>` 取出来的）也不能隐式向下转换成 [ExitCode]——边界处
/// 必须按类型解析。剩下的路是「运行期按类型认值」（`as` / `is` / 模式 / `on` catch、`List.from` /
/// `cast` / `whereType` 这类不收 ExitCode 值却交出 ExitCode 的泛型实例化、对类型形参做运行期检查）
/// 与 `exit(…)` / `exitCode = …` 收裸 int：这些由 analyzer 插件规则 `fushi_exit_code_from_table`
/// （`packages/fushi_lints/lib/src/rules/exit_code_from_table.dart`）按解析出的类型判，显式写出与推断
/// 得出的类型实参一样算，不看文本写法。本文件钉三件事：入口的类型确实是 [ExitCode]（下面的编译期
/// 断言）、每个带 `bin/` 的包都开着 strict-casts（结构断言）、每个用到 cli_output.dart 的 CLI 包的
/// lib/ 与 bin/ 都在那条规则的作用域里（结构断言）。
/// 3. 输出端构造点（[_kIoLedger]）：`CommandIo(` / `CommandIo.forCommand(` /
///    `CommandIo.forUnparsedArgs(` 只出现在 CLI 的
///    分发处，计数与账本相等。命令模块拿分发处传进来的那一个（BUG-5646：json 位要每个模块
///    自己接，漏一个就有一个模块 `--json` 失败时 stdout 是空的）。
///
/// 边界：源码层是文本扫描，看不到「先把 jsonEncode 的结果存进变量再写到 stdout」这种
/// 间接写法——命令层文件里任何新的 jsonEncode 都会先撞上账本计数，所以绕不过去；
/// 命令层以外（HTTP 客户端、MCP 协议、落盘）的 jsonEncode 是线上 / 持久化格式，不归本守卫管。
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// 源码层的违例判据：每条是「名字 → 正则」。
final Map<String, RegExp> _kSourceRules = <String, RegExp>{
  '内联登记 --json': RegExp(r'''addFlag\(\s*['"]json['"]'''),
  '内联读取 --json': RegExp(r'''\[\s*['"]json['"]\s*\]'''),
  '另立 --json 登记函数': RegExp(r'\bArgParser\s+\w*[Jj]son\w*\s*\(\s*ArgParser\b'),
  '另立 --json 读取函数': RegExp(r'\bbool\s+\w*[Jj]son\w*\s*\(\s*ArgResults\b'),
  '另立输出通道类': RegExp(r'\bclass\s+\w*Io\b'),
  // 表外任何退出码名都算另立，值取自表里的别名也不行（`const ExitCode kFoo = kExitTempFail;`、
  // `const int kFooExit = kExitTempFail;`）。
  '另立退出码常量': RegExp(r'\bconst\s+(?:int\s+\w*[Ee]xit\w*|ExitCode\s+\w+)\s*='),
  '原始编码器直接写输出流': RegExp(
    r'\b(?:stdout|stderr|out|err|o|e|sink|io\.out|io\.err)\s*\.\s*write(?:ln)?\(\s*'
    r'(?:jsonEncode\b|(?:const\s+)?JsonEncoder\b)',
  ),
};

/// 命令层文件里允许的原始 JSON 编码（全是落盘 / 线上格式，不是命令输出），
/// 键是相对 `packages/` 的路径（`/` 分隔），值是 `jsonEncode(` 与 `JsonEncoder` 的出现次数。
const Map<String, int> _kEncoderLedger = <String, int>{
  // 设置操作的参数值本身是一段 JSON 文本（线上格式）。
  'fushi_cli/lib/src/commands/settings_ops_commands.dart': 1,
  // 词典导入写进库的 metadataJson（持久化格式）。
  'fushi_server/lib/src/commands/dict_commands.dart': 1,
  // Plex 凭据文件（缩进两格的既有落盘格式）。
  'fushi_server/lib/src/commands/media_server_commands.dart': 1,
  // 漫画 OCR 结果的旁路 JSON 文件。
  'fushi_server/lib/src/commands/ocr_commands.dart': 1,
  // AI 字幕失败时落盘的专名表候选（缩进一格的既有格式）。
  'fushi_server/lib/src/commands/subgen_commands.dart': 1,
  // `subs search` 的结果缓存文件。
  'fushi_server/lib/src/commands/subs_commands.dart': 1,
  // 同步对端凭据文件（缩进两格的既有落盘格式）。
  'fushi_server/lib/src/commands/sync_commands.dart': 1,
};

final RegExp _kEncoder = RegExp(r'\bjsonEncode\(|\bJsonEncoder\b');

/// CLI 的 lib/ 与 bin/ 里建输出端的地方（相对 `packages/`，值是 `CommandIo(` /
/// `CommandIo.forCommand(` / `CommandIo.forUnparsedArgs(` 的出现次数）。全是分发处：命令
/// 模块与 ctl 动作都拿传进来的。
const Map<String, int> _kIoLedger = <String, int>{
  // fushi_cli 入口：参数解析失败（forUnparsedArgs）一处 + 解析后按命令链建一处。
  'fushi_cli/lib/src/ctl_cli.dart': 2,
  // fushi_server 入口：解析失败（forUnparsedArgs）、没给命令各一处。
  'fushi_server/lib/src/cli.dart': 2,
  // fushi_server 分发处与测试夹具共用的 CliContext.forCommand（按命令链建一处）。
  'fushi_server/lib/src/commands/cli_module.dart': 1,
  // `ctl` 动作自己的入口 runCtlAction（测试与 runCtl 都从这里进），同样按命令建。
  'fushi_server/lib/src/ctl/ctl_commands.dart': 1,
};

final RegExp _kIoConstruction = RegExp(
  r'\bCommandIo(?:\.forCommand|\.forUnparsedArgs)?\(',
);

/// 「写 stderr 再 return 退出码」但**不是**失败出口绕过 fail 的位置：命令已经把整份
/// JSON 结果文档（含逐项成败）写进 stdout，再按整体成败返回码。键是相对 `packages/`
/// 的路径，值是 [_failureBypassCount] 的命中次数，与现状相等（新增一处或删掉一处都要改）。
const Map<String, int> _kResultDocReturnLedger = <String, int>{
  // subsSearch：结果（含 failures）已整份写出，再逐个 provider 的失败写 stderr、按整体返回码；
  // subsSync：--json 时 {ok,exitCode,…,message} 已写出，人读模式按成败选 stdout / stderr；
  // subsCheck：自检报告（含 exitCode）已写出，补一句探测不到时长的诊断。
  'fushi_server/lib/src/commands/subs_commands.dart': 3,
  // videoIdentify：逐文件报告（含 exitCode）已写出，人读模式补每个失败的原因。
  'fushi_server/lib/src/commands/video_commands.dart': 1,
};

const String _kBypassRule = '失败绕过 CommandIo.fail';

/// 一段源码命中了哪些源码层判据。正则判据看原文；失败出口一条是结构判据，看去掉注释与字符串
/// 内容后的代码（[_codeOnly]）。
List<String> _sourceViolations(String source) {
  final String code = _codeOnly(source);
  return <String>[
    for (final MapEntry<String, RegExp> rule in _kSourceRules.entries)
      if (rule.value.hasMatch(source)) rule.key,
    if (_failureBypassCount(code) > 0) _kBypassRule,
  ];
}

final RegExp _kInnermostGroup = RegExp(
  r'\([^()\[\]{}]+\)|\[[^()\[\]{}]+\]|\{[^()\[\]{}]+\}',
);

/// 表达式的顶层：括号 / 方括号 / 花括号里的内容全部折掉（`_err(a ? 404 : 409)` →
/// `_err()`），三元与「名字带 exit / code 的调用」只在顶层判，调用参数里的三元不算。
String _topLevel(String expression) {
  String e = expression;
  for (;;) {
    final String next = e.replaceAllMapped(_kInnermostGroup, (Match m) {
      final String g = m[0]!;
      return '${g[0]}${g[g.length - 1]}';
    });
    if (next == e) return e;
    e = next;
  }
}

/// 写 stderr 的调用：`io.err.writeln(`、`c.err.write(`、`stderr.writeln(`、`stderrSink.writeln(`，
/// 以及级联的第一段（`io.err\n  ..writeln(…)\n  ..writeln(…);`，从第一段的括号配平往下找 return）。
final RegExp _kErrWrite = RegExp(
  r'\b\w*[eE]rr\w*\s*\)?\s*\.\.?\s*write(?:ln|All)?\s*\(',
);

/// 写完 stderr 之后可以直接 return 的东西：经 fail / usage 的出口、成功、空 / null / 布尔
/// （void 函数、用法打印器、判定函数）。
final RegExp _kAllowedReturnAfterErr = RegExp(
  r'^(?:|null|0|true|false|kExitOk|(?:await\s+)?(?:[\w.]+\.)?(?:fail|usage)\([\s\S]*)$',
);

/// 写完 stderr 之后 return 的是不是一个退出码值：数字、裸标识符 / 常量（`kExitUsage`、
/// `code`）、三元表达式、或名字里带 exit / code 的调用（`exitCodeFor(ex)`）。转交给另一个
/// 命令函数（`return _writeResult(…)`，stderr 那行是进度）与返回别的值（记录、集合、
/// 构造）不是失败出口，不算——那个被转交的函数自己的出口照样受本判据管。
final RegExp _kExitCodeReturn = RegExp(
  r'^(?:-?\d+|[\w.$]+|[\s\S]*\?\s[\s\S]*:[\s\S]*'
  r'|(?:await\s+)?[\w.]*(?:[Ee]xit|[Cc]ode)\w*\s*\([\s\S]*)$',
);

/// 「失败绕过 CommandIo.fail」的命中次数：写 stderr（参数按括号配平；[code] 已去掉字符串
/// 内容，字符串里的 `;` / 括号不算）之后，往下 12 行内第一条 return 返回的是退出码值
/// （[_kExitCodeReturn]）而不是 [_kAllowedReturnAfterErr] 里的东西。中间可以隔着别的语句、可以先退出外层块
/// （`for (…) { err.writeln(…); } return code;`）；退出块后又进了别的块（`} else {`、
/// `} catch (e) {`、下一个函数）就不再是同一个出口。
int _failureBypassCount(String code) {
  int hits = 0;
  for (final RegExpMatch m in _kErrWrite.allMatches(code)) {
    int k = _closingParen(code, m.end - 1);
    if (k < 0) continue;
    int depth = 0;
    int lines = 0;
    for (; k < code.length; k++) {
      final String c = code[k];
      if (c == '\n' && ++lines > 12) break;
      if (c == '{') {
        if (depth < 0) break;
        depth++;
      } else if (c == '}') {
        depth--;
      } else if (_isWordAt(code, k, 'return')) {
        final int end = code.indexOf(';', k);
        final String value = code
            .substring(k + 'return'.length, end < 0 ? code.length : end)
            .trim();
        if (!_kAllowedReturnAfterErr.hasMatch(value) &&
            _kExitCodeReturn.hasMatch(_topLevel(value))) {
          hits++;
        }
        break;
      }
    }
  }
  return hits;
}

final RegExp _kIdentChar = RegExp(r'[\w$]');

bool _isIdent(String c) => _kIdentChar.hasMatch(c);

/// [code] 的 [k] 处是不是独立的单词 [word]（前后都不是标识符字符）。
bool _isWordAt(String code, int k, String word) {
  if (!code.startsWith(word, k)) return false;
  final int after = k + word.length;
  return (k == 0 || !_isIdent(code[k - 1])) &&
      (after >= code.length || !_isIdent(code[after]));
}

/// [open] 处的 `(` 配平后的 `)` 之后的位置；配不平返回 -1。
int _closingParen(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    if (code[i] == '(') depth++;
    if (code[i] == ')' && --depth == 0) return i + 1;
  }
  return -1;
}

/// 去掉注释、把字符串字面量（含插值）整个换成 `''`、保留换行：结构判据只看代码。
String _codeOnly(String s) {
  final StringBuffer b = StringBuffer();
  int i = 0;
  while (i < s.length) {
    if (s.startsWith('//', i)) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    if (s.startsWith('/*', i)) {
      final int close = s.indexOf('*/', i + 2);
      final int stop = close < 0 ? s.length : close + 2;
      b.write(_newlinesIn(s, i, stop));
      i = stop;
      continue;
    }
    final int? end = _stringEnd(s, i);
    if (end != null) {
      b
        ..write("'")
        ..write(_newlinesIn(s, i, end))
        ..write("'");
      i = end;
      continue;
    }
    b.write(s[i]);
    i++;
  }
  return '$b';
}

String _newlinesIn(String s, int start, int end) =>
    '\n' * '\n'.allMatches(s.substring(start, end)).length;

/// [i] 处若是字符串字面量的开头（含 `r` 前缀与三引号），返回它结束后的位置，否则 null。
int? _stringEnd(String s, int i) {
  if (i > 0 && _isIdent(s[i - 1])) return null;
  int j = i;
  final bool raw = s[j] == 'r' && j + 1 < s.length;
  if (raw) j++;
  if (s[j] != "'" && s[j] != '"') return null;
  final String q = s[j];
  final String delim = s.startsWith('$q$q$q', j) ? '$q$q$q' : q;
  j += delim.length;
  while (j < s.length) {
    if (s.startsWith(delim, j)) return j + delim.length;
    if (!raw && s[j] == r'\') {
      j += 2;
    } else if (!raw && s.startsWith(r'${', j)) {
      j = _interpolationEnd(s, j + 2);
    } else {
      j++;
    }
  }
  return s.length;
}

/// `${` 之后（[j]）的插值表达式结束位置：配平花括号，跳过其中的字符串。
int _interpolationEnd(String s, int j) {
  int depth = 1;
  while (j < s.length) {
    final int? end = _stringEnd(s, j);
    if (end != null) {
      j = end;
      continue;
    }
    if (s[j] == '{') depth++;
    if (s[j] == '}' && --depth == 0) return j + 1;
    j++;
  }
  return j;
}

/// 这份 analysis_options.yaml 是否开着 `analyzer: language: strict-casts: true`（按 YAML 解析，
/// 注释、别的层级、`false` 都不算）。
bool _strictCastsOn(File options) {
  if (!options.existsSync()) return false;
  final Object? doc = loadYaml(options.readAsStringSync());
  if (doc is! YamlMap) return false;
  final Object? analyzer = doc['analyzer'];
  if (analyzer is! YamlMap) return false;
  final Object? language = analyzer['language'];
  if (language is! YamlMap) return false;
  return language['strict-casts'] == true;
}

/// 仓库根下的 `packages/` 目录：从当前目录往上找 pub workspace 根（`pubspec.yaml` 里有顶层
/// `workspace:` 的那一层）。`dart test` 与 `flutter test` 都在包目录起跑，从仓库根起跑也找得到；
/// 不经 `Isolate.resolvePackageUri`——`flutter test` 的测试 isolate 不支持它。
Directory _packagesDir() {
  for (Directory dir = Directory.current.absolute; ; dir = dir.parent) {
    final File pubspec = File(p.join(dir.path, 'pubspec.yaml'));
    if (pubspec.existsSync()) {
      final Object? doc = loadYaml(pubspec.readAsStringSync());
      if (doc is YamlMap && doc.containsKey('workspace')) {
        return Directory(p.join(dir.path, 'packages'));
      }
    }
    if (dir.parent.path == dir.path) {
      fail('no pub workspace root above ${Directory.current.path}');
    }
  }
}

/// `fushi_exit_code_from_table` 账本里登记的作用域（相对仓库根，`/` 结尾的目录）。按文本取
/// `scope:` 列表里的字符串字面量：那份账本按约定只 import `dart:` 与同目录文件（门要不装依赖地
/// 原样求值它），`fushi_lints` 又是独立包，这里不引它。
List<String> _exitCodeRuleScope(Directory root) {
  final String ledger = File(
    p.join(
      root.path,
      'packages',
      'fushi_lints',
      'lib',
      'src',
      'ledger',
      'exit_code_from_table.dart',
    ),
  ).readAsStringSync();
  final RegExpMatch? scope = RegExp(
    r'scope:\s*<String>\[([^\]]*)\]',
  ).firstMatch(ledger);
  if (scope == null) return const <String>[];
  return <String>[
    for (final RegExpMatch m in RegExp(r"'([^']*)'").allMatches(scope[1]!))
      m[1]!,
  ];
}

void main() {
  test('进程入口的退出码类型是 ExitCode（编译期断言：表外的值传不上来）', () {
    // 入口若退回 Future<int>，这一行编译不过；只要入口是 ExitCode，往下每一层命令函数的返回
    // 都必须是 ExitCode，表外数字（含 switch 分支、异常构造、局部变量）在编译期就被拦住。
    final Future<ExitCode> Function(List<String> args) entry = runFushiCli;
    expect(entry, isNotNull);
    expect(kExitUsage, 64);
    expect(kExitSelfUpdated, 10);
  });

  test('fushi_cli 的 --json 由 addJsonFlag 挂出（形态与文案同一份）', () {
    final List<String> registered = <String>[];
    expect(
      jsonFlagDrift(buildCtlCliParser(), registered: registered),
      isEmpty,
      reason: '这些命令没走 addJsonFlag',
    );
    expect(registered, contains('<root>'));
  });

  test('jsonFlagDrift 认出自立的 --json', () {
    final ArgParser parser = addJsonFlag(ArgParser());
    addJsonFlag(parser.addCommand('ok'));
    parser.addCommand('bad').addFlag('json', help: 'other');
    expect(jsonFlagDrift(parser), <String>['bad: help=other negatable=true']);
  });

  test('每个 CLI 包的 lib/ 与 bin/ 只经 cli_output.dart 用输出约定', () {
    final Directory packages = _packagesDir();
    final String home = p.join(
      packages.path,
      'fushi_cli',
      'lib',
      'src',
      'cli_output.dart',
    );
    final List<Directory> cliPackages =
        packages
            .listSync()
            .whereType<Directory>()
            .where(
              (Directory d) => Directory(p.join(d.path, 'bin')).existsSync(),
            )
            .toList()
          ..sort((Directory a, Directory b) => a.path.compareTo(b.path));
    final List<String> names = <String>[
      for (final Directory d in cliPackages) p.basename(d.path),
    ];
    // 防止解析失败整体空过：两个已知 CLI 包必须在扫描范围里。
    expect(names, containsAll(<String>['fushi_cli', 'fushi_server']));

    final List<String> violations = <String>[];
    final Map<String, int> bypasses = <String, int>{};
    final Map<String, int> encoders = <String, int>{};
    final Map<String, int> ioSites = <String, int>{};
    int scanned = 0;
    for (final Directory pkg in cliPackages) {
      for (final String sub in <String>['lib', 'bin']) {
        final Directory dir = Directory(p.join(pkg.path, sub));
        if (!dir.existsSync()) continue;
        for (final File f in dir.listSync(recursive: true).whereType<File>()) {
          if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
          if (p.equals(f.path, home)) continue;
          scanned++;
          final String source = f.readAsStringSync();
          final String rel = p
              .relative(f.path, from: packages.path)
              .replaceAll(r'\', '/');
          for (final String rule in _sourceViolations(source)) {
            if (rule != _kBypassRule) violations.add('$rel: $rule');
          }
          final int bypass = _failureBypassCount(_codeOnly(source));
          if (bypass > 0) bypasses[rel] = bypass;
          if (source.contains('package:args/args.dart')) {
            final int n = _kEncoder.allMatches(source).length;
            if (n > 0) encoders[rel] = n;
          }
          final int io = _kIoConstruction.allMatches(source).length;
          if (io > 0) ioSites[rel] = io;
        }
      }
    }
    expect(scanned, greaterThanOrEqualTo(150), reason: '实测两包合计 200 左右');
    expect(violations, isEmpty);
    expect(
      bypasses,
      equals(_kResultDocReturnLedger),
      reason:
          '写 stderr 后返回了退出码却没经 io.fail / io.usage：失败改成 '
          '`return io.fail(码, 原因)`（--json 时 stdout 才有 {"ok":false,…}）；确属已写出'
          '整份 JSON 结果文档再按成败返回码的，才进 _kResultDocReturnLedger',
    );
    expect(
      encoders,
      equals(_kEncoderLedger),
      reason:
          '命令层的原始 JSON 编码与账本不符：命令输出改走 CommandIo.writeJson / '
          'formatJson / jsonLine；确属落盘 / 线上格式的新用途才进账本',
    );
    expect(
      ioSites,
      equals(_kIoLedger),
      reason:
          '输出端构造点与账本不符：命令模块用分发处传进来的 io（CliContext.io / '
          'CtlFollowContext.io），不自己建 CommandIo',
    );

    // 唯一的一份确实在 home 里（防止判据因改名整体失效而空过）。
    final String text = File(home).readAsStringSync();
    expect(text, contains('class CommandIo'));
    expect(text, contains('ArgParser addJsonFlag(ArgParser parser)'));
    expect(text, contains('bool wantsJson(ArgResults results)'));
    expect(text, contains('extension type const ExitCode._(int value)'));
    expect(text, contains('const ExitCode kExitUsage = ExitCode._(64);'));
    expect(text, contains('String formatJson(Object? value)'));
  });

  test('每个带 bin/ 的 Dart 包都开着 strict-casts（dynamic 不能隐式变成 ExitCode）', () {
    final Directory packages = _packagesDir();
    final Directory root = packages.parent;
    // packages/ 下的 CLI 包与根 tool/ 下自带 pubspec 的命令行工具。
    final List<Directory> cliPackages = <Directory>[
      for (final Directory parent in <Directory>[
        packages,
        Directory(p.join(root.path, 'tool')),
      ])
        ...parent.listSync().whereType<Directory>().where(
          (Directory d) =>
              Directory(p.join(d.path, 'bin')).existsSync() &&
              File(p.join(d.path, 'pubspec.yaml')).existsSync(),
        ),
    ];
    final List<String> names = <String>[
      for (final Directory d in cliPackages)
        p.relative(d.path, from: root.path).replaceAll(r'\', '/'),
    ];
    expect(
      names,
      containsAll(<String>['packages/fushi_cli', 'packages/fushi_server']),
    );
    final List<String> missing = <String>[
      for (final Directory d in cliPackages)
        if (!_strictCastsOn(File(p.join(d.path, 'analysis_options.yaml'))))
          p.relative(d.path, from: root.path).replaceAll(r'\', '/'),
    ];
    expect(
      missing,
      isEmpty,
      reason:
          '这些包的 analysis_options.yaml 没有 analyzer.language.strict-casts: true：'
          'dynamic 值会隐式向下转换成 ExitCode 等具体类型，边界处要按类型解析',
    );
  });

  test(
    '每个用到 cli_output.dart 的 CLI 包，lib/ 与 bin/ 都在 fushi_exit_code_from_table 的作用域里',
    () {
      final Directory root = _packagesDir().parent;
      final Set<String> scope = _exitCodeRuleScope(root).toSet();
      // 防止解析失败整体空过。
      expect(scope, contains('packages/fushi_cli/lib/'));
      final List<String> missing = <String>[];
      int cliPackages = 0;
      for (final Directory parent in <Directory>[
        Directory(p.join(root.path, 'packages')),
        Directory(p.join(root.path, 'tool')),
      ]) {
        for (final Directory pkg in parent.listSync().whereType<Directory>()) {
          if (!Directory(p.join(pkg.path, 'bin')).existsSync() ||
              !File(p.join(pkg.path, 'pubspec.yaml')).existsSync()) {
            continue;
          }
          final List<Directory> code = <Directory>[
            for (final String sub in <String>['lib', 'bin'])
              if (Directory(p.join(pkg.path, sub)).existsSync())
                Directory(p.join(pkg.path, sub)),
          ];
          final bool usesExitCode =
              p.basename(pkg.path) == 'fushi_cli' ||
              code.any(
                (Directory d) => d
                    .listSync(recursive: true)
                    .whereType<File>()
                    .where((File f) => f.path.endsWith('.dart'))
                    .any(
                      (File f) =>
                          f.readAsStringSync().contains('package:fushi_cli/'),
                    ),
              );
          if (!usesExitCode) continue;
          cliPackages++;
          for (final Directory d in code) {
            final String rel =
                '${p.relative(d.path, from: root.path).replaceAll(r'\', '/')}/';
            if (!scope.contains(rel)) missing.add(rel);
          }
        }
      }
      expect(cliPackages, greaterThanOrEqualTo(2));
      expect(
        missing,
        isEmpty,
        reason:
            '这些 CLI 代码目录不在 packages/fushi_lints/lib/src/ledger/'
            'exit_code_from_table.dart 的 scope 里：表外的值在那里伪造成 ExitCode 不会被拦'
            '（作用域扩到新包时，那个包的 analysis_options.yaml 要挂上 fushi_lints 插件）',
      );
    },
  );

  test('strict-casts 判据认得出关掉 / 缺失 / 写错层级', () {
    final Directory tmp = Directory.systemTemp.createTempSync('strict_casts_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    bool check(String yaml) {
      final File f = File(p.join(tmp.path, 'analysis_options.yaml'))
        ..writeAsStringSync(yaml);
      return _strictCastsOn(f);
    }

    expect(check('analyzer:\n  language:\n    strict-casts: true\n'), isTrue);
    expect(check('analyzer:\n  language:\n    strict-casts: false\n'), isFalse);
    expect(
      check('analyzer:\n  errors:\n    unused_element: warning\n'),
      isFalse,
    );
    expect(check('language:\n  strict-casts: true\n'), isFalse);
    expect(check('analyzer:\n  strict-casts: true\n'), isFalse);
    expect(
      check('# analyzer:\n#   language:\n#     strict-casts: true\n'),
      isFalse,
    );
    expect(_strictCastsOn(File(p.join(tmp.path, 'absent.yaml'))), isFalse);
  });

  test('CommandIo.fail：stderr 给原因，--json 时 stdout 另给 {"ok":false,...}', () {
    final StringBuffer out = StringBuffer();
    final StringBuffer err = StringBuffer();
    final CommandIo human = CommandIo(out: out, err: err);
    expect(human.fail(kExitNoInput, 'missing'), kExitNoInput);
    expect('$out', isEmpty);
    expect('$err', 'missing\n');

    out.clear();
    err.clear();
    final CommandIo json = CommandIo(out: out, err: err, json: true);
    expect(
      json.fail(kExitUnavailable, 'down', extra: <String, Object?>{'k': 1}),
      kExitUnavailable,
    );
    expect('$err', 'down\n');
    expect(
      '$out',
      '${formatJson(<String, Object?>{'ok': false, 'exitCode': kExitUnavailable, 'error': 'down', 'k': 1})}\n',
    );
  });

  test('CommandIo.forCommand：json 位取自整条命令链', () {
    final ArgParser parser = ArgParser();
    addJsonFlag(parser.addCommand('leaf'));
    parser.addCommand('plain');
    expect(
      CommandIo.forCommand(parser.parse(<String>['leaf', '--json'])).json,
      isTrue,
    );
    expect(CommandIo.forCommand(parser.parse(<String>['leaf'])).json, isFalse);
    expect(CommandIo.forCommand(parser.parse(<String>['plain'])).json, isFalse);
  });

  test('CommandIo.forUnparsedArgs：json 位看原始参数（`--` 之后的不算）', () {
    expect(CommandIo.forUnparsedArgs(<String>['x', '--json']).json, isTrue);
    expect(CommandIo.forUnparsedArgs(<String>['x']).json, isFalse);
    expect(
      CommandIo.forUnparsedArgs(<String>['x', '--', '--json']).json,
      isFalse,
    );
  });

  test('wantsJson / commandChainWantsJson 只认登记过的 --json', () {
    final ArgParser parser = addJsonFlag(ArgParser())..addFlag('other');
    addJsonFlag(parser.addCommand('leaf'));
    expect(wantsJson(parser.parse(<String>['--json'])), isTrue);
    expect(wantsJson(parser.parse(<String>[])), isFalse);
    expect(wantsJson(ArgParser().parse(<String>[])), isFalse);
    expect(
      commandChainWantsJson(parser.parse(<String>['leaf', '--json'])),
      isTrue,
    );
    expect(commandChainWantsJson(parser.parse(<String>['leaf'])), isFalse);
  });

  group('源码层判据自检（复审列出的变异写法都要红）', () {
    const Map<String, String> mutants = <String, String>{
      "..addFlag('json', negatable: false, help: tr('输出 JSON', 'Output JSON'))":
          '内联登记 --json',
      ".addFlag(\n  'json',\n  negatable: false,\n)": '内联登记 --json',
      '..addFlag("json")': '内联登记 --json',
      "if (command['json'] as bool) {}": '内联读取 --json',
      "level['json'] == true": '内联读取 --json',
      'sub![ "json" ]': '内联读取 --json',
      'ArgParser addJsonFlag(ArgParser parser) => parser;': '另立 --json 登记函数',
      'bool jsonFlag(ArgResults results) => false;': '另立 --json 读取函数',
      'bool wantsJson(ArgResults leaf) => false;': '另立 --json 读取函数',
      'class CliIo {}': '另立输出通道类',
      'class VideoIo {}': '另立输出通道类',
      'const int _exitUsage = 64;': '另立退出码常量',
      'const int kCliExitUnavailable = 69;': '另立退出码常量',
      'const int kExitSelfUpdated = 10;': '另立退出码常量',
      'const ExitCode kAiAskNotDelivered = kExitTempFail;': '另立退出码常量',
      // 第十二轮复审实测漏网的级联写法。
      "io.err\n  ..writeln('a')\n  ..writeln('b');\nreturn kExitUsage;":
          '失败绕过 CommandIo.fail',
      "c.err..writeln('bad');\nreturn kExitUsage;": '失败绕过 CommandIo.fail',
      "c.err.writeln('app 没返回会话 id');\n    return kExitProtocol;":
          '失败绕过 CommandIo.fail',
      "_io.err.writeln(\n  tr('找不到: \$p', 'Not found: \$p'),\n);\nreturn kExitNoInput;":
          '失败绕过 CommandIo.fail',
      'for (final String p in missing) {\n  io.err.writeln(p);\n}\nreturn kExitNoInput;':
          '失败绕过 CommandIo.fail',
      "stderrSink.writeln('--timeout 必须是正整数秒');\n    return kExitUsage;":
          '失败绕过 CommandIo.fail',
      'stderr.writeln(e);\n    return kExitUnavailable;': '失败绕过 CommandIo.fail',
      // 第十轮复审实测漏网的五种写法 + 表外别名。
      "c.err.writeln('x'); return 1;": '失败绕过 CommandIo.fail',
      "io.err.writeln('x');\nreturn exitCodeFor(ex);": '失败绕过 CommandIo.fail',
      "io.err.writeln(tr('a; b', 'see; also (x'));\nreturn kExitUsage;":
          '失败绕过 CommandIo.fail',
      "io.err.writeln('x');\nawait c.close();\nreturn kExitUnavailable;":
          '失败绕过 CommandIo.fail',
      "io.err.writeln('! \$provider');\n}\nreturn code;": '失败绕过 CommandIo.fail',
      'const int kAiAskExitNotDelivered = kExitTempFail;': '另立退出码常量',
      'out.writeln(jsonEncode(value));': '原始编码器直接写输出流',
      'stdout.writeln(\n  const JsonEncoder.withIndent("  ").convert(v),\n);':
          '原始编码器直接写输出流',
      'io.out.write(JsonEncoder.withIndent(" ").convert(v));': '原始编码器直接写输出流',
    };
    mutants.forEach((String source, String rule) {
      test('$rule：$source', () {
        expect(_sourceViolations(source), contains(rule));
      });
    });

    test('正常调用不误报', () {
      expect(
        _sourceViolations(
          "addJsonFlag(parser.addCommand('x'));\n"
          'if (wantsJson(sub)) io.writeJson(value);\n'
          'final CommandIo io = CommandIo(json: true);\n'
          'return io.fail(kExitUsage, msg);\n'
          'return kExitOk;\n'
          'return 0;\n'
          'return 1;\n'
          'return failed ? kExitFailure : kExitOk;\n'
          'return a.dir ? -1 : 1;\n'
          'io.err.writeln(progress);\nreturn kExitOk;\n'
          'err.writeln(kCtlUsage);\n  return null;\n'
          "io.err.writeln('x; return 3;');\nreturn c.io.fail(kExitUsage, m);\n"
          "stderr.writeln('warn');\nreturn;\n"
          "if (a) {\n  io.err.writeln('w');\n} else {\n  return code;\n}\n"
          "// io.err.writeln('x'); return code;\n"
          "io.out.writeln('return 3;');\n"
          'io.out.writeln(jsonLine(event));\n'
          'request.write(jsonEncode(body));\n'
          'final int exitCode = kExitTempFail;\n'
          'final ExitCode code = failed ? kExitFailure : kExitOk;\n'
          'exitCode = await runFushiCli(args);\n'
          'typedef CliEntry = Future<ExitCode> Function(List<String> args);\n'
          'final Map<String, dynamic> m = jsonDecode(s) as Map<String, dynamic>;\n'
          'final List<int> codes = raw.cast<int>();\n'
          "io.err\n  ..writeln('progress')\n  ..writeln('more');\nreturn kExitOk;",
        ),
        isEmpty,
      );
    });

    test('账本计数器只数原始编码器', () {
      expect(
        _kEncoder
            .allMatches(
              'jsonEncode(a); const JsonEncoder.withIndent(" "); '
              'jsonLine(b); formatJson(c); myjsonEncode(d);',
            )
            .length,
        2,
      );
    });
  });
}
