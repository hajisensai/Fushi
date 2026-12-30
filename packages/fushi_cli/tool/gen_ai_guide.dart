/// 由 `docs/ai/*.md` 生成 `lib/src/guide/ai_guide_data.dart`（`fushi_cli guide` 与 MCP
/// `guide` 工具的内容）。`fushi_cli` 是单个可执行文件、带不了资源文件，所以把文字编进去。
///
/// 改完 `docs/ai/` 后在仓库根跑：
///
/// ```
/// dart packages/fushi_cli/tool/gen_ai_guide.dart
/// ```
///
/// 忘了跑时 `packages/fushi_cli/test/ai_guide_test.dart` 会红。
library;

import 'dart:io';

/// 生成文件相对仓库根的路径。
const String kAiGuideDataPath =
    'packages/fushi_cli/lib/src/guide/ai_guide_data.dart';

/// 总入口（`docs/ai/README.md`）的主题名。
const String kIndexTopic = 'index';

const String _repoBlobUrl = 'https://github.com/hajisensai/Fushi/blob/develop/';

/// 从当前目录往上找含 `docs/ai` 的仓库根。
Directory findRepoRoot() {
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

String _topicOf(String fileName) => fileName == 'README.md'
    ? kIndexTopic
    : fileName.substring(0, fileName.length - '.md'.length);

/// 脱离仓库后相对链接打不开：同目录的流程改成 `guide:<主题>`，其他文件改成 GitHub 地址，
/// 页内锚点与完整网址原样。
String rewriteGuideLinks(String markdown, Set<String> fileNames) =>
    markdown.replaceAllMapped(RegExp(r'\]\(([^)\s]+)\)'), (Match m) {
      final String target = m[1]!;
      if (target.startsWith('#') || target.contains('://')) return m[0]!;
      final String path = target.split('#').first;
      if (fileNames.contains(path)) return '](guide:${_topicOf(path)})';
      final String resolved = Uri.parse('docs/ai/').resolve(target).toString();
      return ']($_repoBlobUrl$resolved)';
    });

/// 生成文件的全文。总入口在最前，其余按文件名排序。
String buildAiGuideData(Directory repoRoot) {
  final Map<String, String> files = <String, String>{
    for (final File f in Directory(
      '${repoRoot.path}/docs/ai',
    ).listSync().whereType<File>())
      if (f.path.endsWith('.md'))
        f.uri.pathSegments.last: f.readAsStringSync().replaceAll('\r\n', '\n'),
  };
  final List<String> names = files.keys.toList()
    ..sort((String a, String b) {
      if (a == b) return 0;
      if (a == 'README.md') return -1;
      if (b == 'README.md') return 1;
      return a.compareTo(b);
    });
  final StringBuffer out = StringBuffer()
    ..writeln('// 由 tool/gen_ai_guide.dart 从 docs/ai/ 生成，不要手改。')
    ..writeln()
    ..writeln('/// 主题名 → Markdown 全文，总入口在最前。')
    ..writeln('const Map<String, String> kAiGuideMarkdown = <String, String>{');
  for (final String name in names) {
    final String text = rewriteGuideLinks(files[name]!, files.keys.toSet());
    if (text.contains("'''")) {
      throw FormatException("docs/ai/$name 里不能出现 '''（会截断生成的字符串）");
    }
    if (!text.startsWith('# ')) {
      throw FormatException('docs/ai/$name 第一行要是一级标题（用作主题说明）');
    }
    out
      ..writeln("  '${_topicOf(name)}': r'''")
      ..write(text)
      ..writeln("''',");
  }
  out.writeln('};');
  return '$out';
}

void main() {
  final Directory root = findRepoRoot();
  File('${root.path}/$kAiGuideDataPath')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(buildAiGuideData(root));
  stdout.writeln('已生成 $kAiGuideDataPath');
}
