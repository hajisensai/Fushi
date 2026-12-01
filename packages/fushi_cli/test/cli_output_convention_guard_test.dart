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
///    `lib/` 与 `bin/`：除 cli_output.dart 外不许另立退出码常量 / 输出通道类 / `--json`
///    登记或读取函数，不许内联 `addFlag('json'` / `['json']`，不许用 sysexits 数字字面量
///    当退出码，不许把原始编码器的结果直接写到输出流；命令层文件（import 了
///    `package:args` 的）里的 `jsonEncode` / `JsonEncoder` 只允许 [_kEncoderLedger] 登记的
///    落盘 / 线上格式用途，计数必须与现状相等（新增一处或删掉一处都要改账本）。
///
/// 边界：源码层是文本扫描，看不到「先把 jsonEncode 的结果存进变量再写到 stdout」这种
/// 间接写法——命令层文件里任何新的 jsonEncode 都会先撞上账本计数，所以绕不过去；
/// 命令层以外（HTTP 客户端、MCP 协议、落盘）的 jsonEncode 是线上 / 持久化格式，不归本守卫管。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 源码层的违例判据：每条是「名字 → 正则」。
final Map<String, RegExp> _kSourceRules = <String, RegExp>{
  '内联登记 --json': RegExp(r'''addFlag\(\s*['"]json['"]'''),
  '内联读取 --json': RegExp(r'''\[\s*['"]json['"]\s*\]'''),
  '另立 --json 登记函数': RegExp(r'\bArgParser\s+\w*[Jj]son\w*\s*\(\s*ArgParser\b'),
  '另立 --json 读取函数': RegExp(r'\bbool\s+\w*[Jj]son\w*\s*\(\s*ArgResults\b'),
  '另立输出通道类': RegExp(r'\bclass\s+\w*Io\b'),
  '另立退出码常量': RegExp(r'\bconst\s+int\s+\w*[Ee]xit\w*\s*=\s*\d'),
  '退出码数字字面量': RegExp(r'\breturn\s+(64|65|66|69|75|77|78)\s*;|\bfail\(\s*\d'),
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

/// 一段源码命中了哪些源码层判据。
List<String> _sourceViolations(String source) => <String>[
  for (final MapEntry<String, RegExp> rule in _kSourceRules.entries)
    if (rule.value.hasMatch(source)) rule.key,
];

/// `packages/` 目录：按包解析，不依赖测试从哪个目录起跑。
Future<Directory> _packagesDir() async {
  final Uri lib = (await Isolate.resolvePackageUri(
    Uri.parse('package:fushi_cli/'),
  ))!;
  return Directory.fromUri(lib).parent.parent;
}

void main() {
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

  test('每个 CLI 包的 lib/ 与 bin/ 只经 cli_output.dart 用输出约定', () async {
    final Directory packages = await _packagesDir();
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
    final Map<String, int> encoders = <String, int>{};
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
            violations.add('$rel: $rule');
          }
          if (source.contains('package:args/args.dart')) {
            final int n = _kEncoder.allMatches(source).length;
            if (n > 0) encoders[rel] = n;
          }
        }
      }
    }
    expect(scanned, greaterThanOrEqualTo(150), reason: '实测两包合计 200 左右');
    expect(violations, isEmpty);
    expect(
      encoders,
      equals(_kEncoderLedger),
      reason:
          '命令层的原始 JSON 编码与账本不符：命令输出改走 CommandIo.writeJson / '
          'formatJson / jsonLine；确属落盘 / 线上格式的新用途才进账本',
    );

    // 唯一的一份确实在 home 里（防止判据因改名整体失效而空过）。
    final String text = File(home).readAsStringSync();
    expect(text, contains('class CommandIo'));
    expect(text, contains('ArgParser addJsonFlag(ArgParser parser)'));
    expect(text, contains('bool wantsJson(ArgResults results)'));
    expect(text, contains('const int kExitUsage = 64;'));
    expect(text, contains('String formatJson(Object? value)'));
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
    final CommandIo json = human.withJson(true);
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
      'return 64;': '退出码数字字面量',
      '  return 75 ;': '退出码数字字面量',
      'return io.fail(66, msg);': '退出码数字字面量',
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
          'io.out.writeln(jsonLine(event));\n'
          'request.write(jsonEncode(body));\n'
          'const int kAiAskExitNotDelivered = kExitTempFail;',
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
