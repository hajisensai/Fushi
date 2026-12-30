/// 给 AI 照着执行的操作流程（`docs/ai/`），编进程序里随 Fushi 一起发布：
/// `fushi_cli guide` 与 MCP 的 [kMcpGuideTool] 读的是同一份。
library;

import 'package:fushi_cli/src/guide/ai_guide_data.dart';
import 'package:fushi_cli/src/mcp/mcp_server.dart';

/// 不给主题时读的总入口。
const String kAiGuideIndexTopic = 'index';

/// MCP 工具名。目录工具名来自点分 id（点换成 `__`），不含 `__` 的名字撞不上。
const String kMcpGuideTool = 'guide';

/// 一篇流程。
class AiGuidePage {
  const AiGuidePage({
    required this.topic,
    required this.title,
    required this.text,
  });

  final String topic;

  /// 文档的一级标题。
  final String title;

  /// Markdown 正文，末尾附主题清单。
  final String text;

  Map<String, Object?> toJson() => <String, Object?>{
    'topic': topic,
    'title': title,
    'topics': aiGuideTopics,
    'text': text,
  };
}

/// 全部主题名，总入口在最前。
List<String> get aiGuideTopics => kAiGuideMarkdown.keys.toList();

String _titleOf(String markdown) =>
    markdown.split('\n').first.replaceFirst('# ', '').trim();

/// 读一篇；[topic] 为空 = 总入口，没有这个主题返回 null。
AiGuidePage? aiGuidePage([String? topic]) {
  final String wanted = (topic ?? '').trim();
  final String key = wanted.isEmpty ? kAiGuideIndexTopic : wanted;
  final String? markdown = kAiGuideMarkdown[key];
  if (markdown == null) return null;
  final StringBuffer text = StringBuffer(markdown.trimRight())
    ..writeln()
    ..writeln()
    ..writeln('---')
    ..writeln()
    ..writeln(
      '链接 `guide:<主题>` 的读法：命令行 `fushi_cli guide <主题>`，'
      'MCP 工具 `$kMcpGuideTool` 的参数 `topic`。全部主题：',
    )
    ..writeln();
  for (final MapEntry<String, String> e in kAiGuideMarkdown.entries) {
    text.writeln('- `${e.key}`：${_titleOf(e.value)}');
  }
  return AiGuidePage(
    topic: key,
    title: _titleOf(markdown),
    text: '$text'.trimRight(),
  );
}

/// MCP 工具声明。
McpTool get mcpGuideTool => McpTool(
  name: kMcpGuideTool,
  title: kMcpGuideTool,
  description:
      'Read the step-by-step workflows for using Fushi (in Chinese): making '
      'audiobooks, voiced manga and subtitles, finding and downloading, '
      'organizing the library, dictionaries and flashcards, visual novels, '
      'backup and sync, plus the rules on what needs the user\'s consent, how to wait for background jobs and how to verify '
      'results. Read it before starting any multi-step task. Omit topic for '
      'the index.\n\nRead-only.',
  inputSchema: <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'topic': <String, Object?>{
        'type': 'string',
        'enum': aiGuideTopics,
        'description': 'Workflow to read. Default: $kAiGuideIndexTopic.',
      },
    },
  },
  readOnly: true,
);

/// 执行 MCP 的 [kMcpGuideTool]。
McpToolResult callMcpGuide(Map<String, Object?> arguments) {
  final Object? topic = arguments['topic'];
  final AiGuidePage? page = topic == null || topic is String
      ? aiGuidePage(topic as String?)
      : null;
  if (page == null) {
    return McpToolResult.error(
      'bad_request',
      'Unknown topic "$topic". Available: ${aiGuideTopics.join(', ')}',
    );
  }
  return McpToolResult.ok(page.toJson());
}
