import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// `docs/ai/` 是给 AI 照着执行的操作流程：里面的命令写错或过期，AI 就会照着错的跑。
/// 这里把文档里每条 `fushi_cli …` 按真实命令表解析一遍，每个操作 id 在声明里找一遍。
///
/// 只在 `docs/ai/` 里认两种写法：代码块里以 `fushi_cli ` 开头的行、行内反引号里以
/// `fushi_cli ` 开头的片段。

/// 直接控制 app 进程的内置命令，不在 [kCtlCommandGroups] 里（见 `ctl_cli.dart`）。
const Set<String> _builtins = <String>{
  'status',
  'start',
  'open',
  'lookup',
  'quit',
  'mcp',
  'guide',
};

Directory _repoRoot() {
  Directory dir = Directory.current.absolute;
  while (!Directory('${dir.path}/docs/ai').existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('找不到 docs/ai（从 ${Directory.current.path} 往上找）');
    }
    dir = parent;
  }
  return dir;
}

/// 按空白切词；双引号内的空白保留，引号本身去掉。
List<String> _tokenize(String line) => <String>[
  for (final RegExpMatch m in RegExp(r'(?:"[^"]*"|\S)+').allMatches(line))
    m[0]!.replaceAll('"', ''),
];

/// 文档里的全部命令：（`文件:行号`，命令原文）。
List<(String, String)> _commandsIn(File file) {
  final List<(String, String)> found = <(String, String)>[];
  final String name = file.uri.pathSegments.last;
  final List<String> lines = file.readAsLinesSync();
  bool fenced = false;
  for (int i = 0; i < lines.length; i++) {
    // 列表项里的代码块带缩进。
    final String line = lines[i].trim();
    if (line.startsWith('```')) {
      fenced = !fenced;
      continue;
    }
    if (fenced) {
      if (line.startsWith('fushi_cli ')) found.add(('$name:${i + 1}', line));
      continue;
    }
    for (final RegExpMatch m in RegExp(
      r'`(fushi_cli [^`]+)`',
    ).allMatches(line)) {
      found.add(('$name:${i + 1}', m[1]!));
    }
  }
  return found;
}

/// 命令写得对返回 null，否则返回哪里不对。
String? _problemOf(String command) {
  final List<String> words = _tokenize(command).skip(1).toList();
  if (_builtins.contains(words.first)) return null;
  CtlCommandGroup? group;
  for (final CtlCommandGroup g in kCtlCommandGroups) {
    if (g.name == words.first || g.aliases.contains(words.first)) group = g;
  }
  if (group == null) return '没有命令组 ${words.first}';
  final CtlCommandSpec? spec = words.length < 2 ? null : group.find(words[1]);
  if (spec == null) return '${group.name} 没有子命令 ${words.skip(1).join(' ')}';
  final ArgParser parser = ArgParser()..addFlag('json', negatable: false);
  spec.configureParser(parser);
  try {
    final ArgResults args = parser.parse(words.skip(2));
    // `run` 命令自己分几次发请求，没有单条请求可拼：只验选项。
    if (spec.run != null && spec.runWhen == null) return null;
    spec.request(CtlCommandContext(args, err: StringBuffer()));
  } on FormatException catch (e) {
    return e.message;
  } on CtlUsageError catch (e) {
    // 选项与位置参数都对，只是示例里的文件本机没有。
    return e.message.startsWith('文件不存在：') ||
            e.message.contains('Cannot open file')
        ? null
        : e.message;
  }
  return null;
}

void main() {
  final Directory root = _repoRoot();
  final List<File> docs =
      Directory('${root.path}/docs/ai')
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.md'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  test('检查器认得出错误的命令', () {
    expect(_problemOf('fushi_cli tts-studio status book:KEY --json'), isNull);
    expect(_problemOf('fushi_cli nope ls'), isNotNull);
    expect(_problemOf('fushi_cli tts nope book:KEY'), isNotNull);
    expect(_problemOf('fushi_cli tts render book:KEY --nope'), isNotNull);
    expect(_problemOf('fushi_cli tts render'), isNotNull);
    expect(_problemOf('fushi_cli tts render book:KEY extra'), isNotNull);
    // 会用到 AI 的命令才有选择谁来做的选项。
    expect(
      _problemOf('fushi_cli library organize --domain video --ai-route agent'),
      isNull,
    );
    expect(_problemOf('fushi_cli library ls --ai-route agent'), isNotNull);
  });

  test('docs/ai 里的命令都能被真实命令表解析', () {
    final List<String> problems = <String>[];
    int checked = 0;
    for (final File doc in docs) {
      for (final (String at, String command) in _commandsIn(doc)) {
        checked++;
        final String? problem = _problemOf(command);
        if (problem != null) problems.add('$at  $command\n    $problem');
      }
    }
    expect(checked, greaterThan(50), reason: '没扫到命令，文档位置或写法变了');
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('docs/ai「MCP 对照」表里的操作 id 都有声明', () {
    // 操作目录快照是全量 id（按源码找 `id: '…'` 会漏掉拼出来的）。
    final Map<String, Object?> catalog =
        jsonDecode(
              File(
                '${root.path}/fushi/test/ops/goldens/op_catalog_wire.json',
              ).readAsStringSync(),
            )
            as Map<String, Object?>;
    final Set<String> declared = (catalog['ops']! as Map<String, Object?>).keys
        .toSet();
    final List<String> missing = <String>[];
    int checked = 0;
    for (final File doc in docs) {
      final List<String> parts = doc.readAsStringSync().split('## MCP 对照');
      if (parts.length < 2) continue;
      for (final String row in parts.last.split('\n')) {
        if (!row.startsWith('| `')) continue;
        for (final RegExpMatch m in RegExp(
          r'`([^`]+)`',
        ).allMatches(row.split('|')[2])) {
          checked++;
          if (!declared.contains(m[1])) {
            missing.add('${doc.uri.pathSegments.last}: ${m[1]}');
          }
        }
      }
    }
    expect(checked, greaterThan(20), reason: '没扫到对照表');
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}
