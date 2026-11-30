/// 守卫：CLI 输出约定（输出通道、`--json` 的登记与读取）只定义一次——在
/// `lib/src/commands/command_io.dart`。
///
/// 起因（wave1i 复审）：`video_cli_support.dart` 的 `CliIo` / `addJsonFlag` / `jsonFlag`
/// 与 `command_io.dart` 的 `CommandIo` / `addJsonFlag` / `wantsJson` 两份并存，help 文案
/// 已经各自漂移；另有 8 个命令模块和 `ctl` 各自内联 `addFlag('json', …)`、读
/// `x['json'] as bool`。现在全部经 command_io.dart 的一份。
///
/// 判据分两层：
/// 1. 行为层（主判据）：从 CLI 真正用的参数表 [buildFushiServerCliParser] 递归走遍每一层
///    命令，凡登记了 `json` 的，必须与 [addJsonFlag] 挂出来的那一个完全一致（flag、不可取反、
///    help 同一份）。任何命令绕过 [addJsonFlag] 自己挂 `--json`，文案或形态一不同就红。
/// 2. 源码层（补判据）：`lib/` 下除 command_io.dart 外，不许再声明输出通道类 / `--json`
///    登记或读取函数，不许内联 `addFlag('json'` 或 `['json']` 读取。
///
/// 边界：源码层是文本扫描，看不到「把 'json' 先存进变量再 addFlag(name)」这种写法——这类
/// 绕过若挂出的 flag 与 [addJsonFlag] 不同，第 1 层照样红；完全一致的挂法在行为上等价，
/// 不构成漂移。读取侧用变量名拼键（`r[key]`）同理看不到，靠第 1 层保证登记只有一种形态。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:args/args.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/command_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// fushi_server 的 `lib/`：按包解析，不依赖测试从哪个目录起跑。
Future<Directory> _packageLib() async => Directory.fromUri(
  (await Isolate.resolvePackageUri(Uri.parse('package:fushi_server/')))!,
);

/// 源码层的违例判据：每条是「名字 → 正则」。
final Map<String, RegExp> _kSourceRules = <String, RegExp>{
  '内联登记 --json': RegExp(r'''addFlag\(\s*['"]json['"]'''),
  '内联读取 --json': RegExp(r'''\[\s*['"]json['"]\s*\]'''),
  '另立 --json 登记函数': RegExp(r'\bArgParser\s+\w*[Jj]son\w*\s*\(\s*ArgParser\b'),
  '另立 --json 读取函数': RegExp(r'\bbool\s+\w*[Jj]son\w*\s*\(\s*ArgResults\b'),
  '另立输出通道类': RegExp(r'\bclass\s+\w*Io\b'),
};

/// 一段源码命中了哪些源码层判据。
List<String> _sourceViolations(String source) => <String>[
  for (final MapEntry<String, RegExp> rule in _kSourceRules.entries)
    if (rule.value.hasMatch(source)) rule.key,
];

/// 递归收集参数表里每一层登记的 `json` 选项，键是命令路径（`ctl`、`subs search`…）。
Map<String, Option> _jsonOptions(ArgParser parser, [String path = '']) {
  final Map<String, Option> found = <String, Option>{};
  final Option? own = parser.options['json'];
  if (own != null) found[path.isEmpty ? '<root>' : path] = own;
  parser.commands.forEach((String name, ArgParser sub) {
    found.addAll(_jsonOptions(sub, path.isEmpty ? name : '$path $name'));
  });
  return found;
}

void main() {
  final Option canonical = addJsonFlag(ArgParser()).options['json']!;

  test('全部命令的 --json 都由 addJsonFlag 挂出（形态与文案同一份）', () {
    final Map<String, Option> options = _jsonOptions(
      buildFushiServerCliParser(),
    );
    // 规模哨兵：subs / video / leaderboard / import / ocr / ctl / sync … 都挂了 --json。
    expect(options.length, greaterThanOrEqualTo(40), reason: '实测 50 左右');
    final List<String> drift = <String>[
      for (final MapEntry<String, Option> e in options.entries)
        if (!e.value.isFlag ||
            e.value.negatable != canonical.negatable ||
            e.value.help != canonical.help ||
            e.value.abbr != canonical.abbr)
          '${e.key}: help=${e.value.help} negatable=${e.value.negatable}',
    ];
    expect(drift, isEmpty, reason: '这些命令没走 addJsonFlag');
  });

  test('wantsJson 只认登记过的 --json', () {
    final ArgParser parser = addJsonFlag(ArgParser())..addFlag('other');
    expect(wantsJson(parser.parse(<String>['--json'])), isTrue);
    expect(wantsJson(parser.parse(<String>[])), isFalse);
    expect(wantsJson(ArgParser().parse(<String>[])), isFalse);
  });

  test('lib/ 下只有 command_io.dart 定义 CLI 输出约定', () async {
    final Directory lib = await _packageLib();
    // 唯一允许定义约定的文件。
    final String homePath = p.join(
      lib.path,
      'src',
      'commands',
      'command_io.dart',
    );
    final List<File> sources = lib
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .toList();
    expect(sources.length, greaterThanOrEqualTo(80), reason: '实测 110 左右');
    final List<String> violations = <String>[
      for (final File f in sources)
        if (!p.equals(f.path, homePath))
          for (final String rule in _sourceViolations(f.readAsStringSync()))
            '${f.path}: $rule',
    ];
    expect(violations, isEmpty);
    // 唯一的一份确实在 home 里（防止判据因改名整体失效而空过）。
    final String home = File(homePath).readAsStringSync();
    expect(home, contains('class CommandIo'));
    expect(home, contains('ArgParser addJsonFlag(ArgParser parser)'));
    expect(home, contains('bool wantsJson(ArgResults results)'));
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
    };
    mutants.forEach((String source, String rule) {
      test(rule, () => expect(_sourceViolations(source), contains(rule)));
    });

    test('正常调用不误报', () {
      expect(
        _sourceViolations(
          "addJsonFlag(parser.addCommand('x'));\n"
          'if (wantsJson(sub)) io.writeJson(value);\n'
          'final CommandIo io = CommandIo(json: true);',
        ),
        isEmpty,
      );
    });
  });
}
