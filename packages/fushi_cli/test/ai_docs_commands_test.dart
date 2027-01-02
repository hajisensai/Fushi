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

/// 代码块之外的行。
List<String> _proseLines(File file) {
  final List<String> out = <String>[];
  bool fenced = false;
  for (final String line in file.readAsLinesSync()) {
    if (line.trim().startsWith('```')) {
      fenced = !fenced;
    } else if (!fenced) {
      out.add(line);
    }
  }
  return out;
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

  /// 公共说明，不是流程页。
  const Set<String> notWorkflows = <String>{
    'README.md',
    'ai-route.md',
    'reference.md',
  };
  List<String> headingsOf(File f) => <String>[
    for (final String line in _proseLines(f))
      if (line.startsWith('## ')) line.substring(3).trim(),
  ];

  test('流程页的固定小节齐全、顺序一致', () {
    final List<String> problems = <String>[];
    for (final File doc in docs) {
      final String name = doc.uri.pathSegments.last;
      if (notWorkflows.contains(name)) continue;
      final List<String> headings = headingsOf(doc);
      if (headings.length < 5 ||
          headings[0] != '必须遵守' ||
          headings[1] != '停下来问用户' ||
          headings[headings.length - 2] != '验收' ||
          headings.last != 'MCP 对照') {
        problems.add('$name: $headings');
      }
    }
    expect(
      problems,
      isEmpty,
      reason:
          '流程页要以「必须遵守」「停下来问用户」开头，以「验收」「MCP 对照」结尾\n'
          '${problems.join('\n')}',
    );
  });

  test('流程页都在总入口的任务表里', () {
    final String index = File(
      '${root.path}/docs/ai/README.md',
    ).readAsStringSync();
    for (final File doc in docs) {
      final String name = doc.uri.pathSegments.last;
      if (name != 'README.md') expect(index, contains(']($name'), reason: name);
    }
  });

  test('标题不带标点，页内和跨页链接都指向存在的小节', () {
    // 标点在 GitHub 上被删掉、在官网上变成连字符：不带标点两边的锚点才相同。
    final Map<String, Set<String>> anchors = <String, Set<String>>{};
    final List<String> problems = <String>[];
    for (final File doc in docs) {
      final String name = doc.uri.pathSegments.last;
      final List<String> headings = headingsOf(doc);
      for (final String h in headings) {
        if (!RegExp(
          r'^[\p{L}\p{N}]+( [\p{L}\p{N}]+)*$',
          unicode: true,
        ).hasMatch(h)) {
          problems.add('$name: 标题带标点「$h」');
        }
      }
      anchors[name] = <String>{
        for (final String h in headings) h.toLowerCase().replaceAll(' ', '-'),
      };
    }
    int checked = 0;
    for (final File doc in docs) {
      final String name = doc.uri.pathSegments.last;
      for (final RegExpMatch m in RegExp(
        r'\]\(([^)\s#]*)#([^)\s]+)\)',
      ).allMatches(doc.readAsStringSync())) {
        if (m[1]!.contains('/')) continue;
        checked++;
        final String target = m[1]!.isEmpty ? name : m[1]!;
        if (!(anchors[target]?.contains(m[2]) ?? false)) {
          problems.add('$name: ${m[0]}');
        }
      }
    }
    expect(checked, greaterThan(20), reason: '没扫到链接');
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('配字幕：自动下载的每条 sub-fill 都关掉识别，识别排在下载之后', () {
    final File doc = File('${root.path}/docs/ai/subtitles.md');
    final List<String> headings = headingsOf(doc);
    expect(headings.indexOf('手动搜索'), greaterThan(headings.indexOf('自动下载')));
    for (final String later in <String>['下载不到怎么办', '语音识别']) {
      expect(
        headings.indexOf(later),
        greaterThan(headings.indexOf('手动搜索')),
        reason: later,
      );
    }
    final String section = doc
        .readAsStringSync()
        .split('\n## 自动下载\n')[1]
        .split('\n## ')
        .first;
    final Iterable<String> fills = section
        .split('\n')
        .where((String l) => l.startsWith('fushi_cli video sub-fill --lang'));
    expect(fills, isNotEmpty);
    for (final String line in fills) {
      expect(line, allOf(contains('--no-ocr'), contains('--no-generate')));
    }
  });
}
