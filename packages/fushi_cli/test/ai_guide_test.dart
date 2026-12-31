import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

import '../tool/gen_ai_guide.dart';

/// 内置的操作流程：与 `docs/ai/` 一致，命令行和 MCP 都读得到。
void main() {
  Future<(int, String, String)> run(List<String> args) async {
    final StringBuffer out = StringBuffer();
    final StringBuffer err = StringBuffer();
    final int code = await runFushiCli(
      args,
      environment: const <String, String>{},
      appInstallRoots: const <String>[],
      out: out,
      err: err,
      starter: (String exe, List<String> _) async => fail('不应拉起 app：$exe'),
    );
    return (code, '$out', '$err');
  }

  test('生成文件与 docs/ai 一致', () {
    final Directory root = findRepoRoot();
    expect(
      File('${root.path}/$kAiGuideDataPath').readAsStringSync(),
      buildAiGuideData(root),
      reason:
          '改了 docs/ai 之后要重新生成：dart packages/fushi_cli/tool/gen_ai_guide.dart',
    );
  });

  test('相对链接改写：同目录 → guide:，其他 → GitHub，锚点与网址原样', () {
    const Set<String> files = <String>{'README.md', 'audiobook.md'};
    expect(
      rewriteGuideLinks('[a](audiobook.md)', files),
      '[a](guide:audiobook)',
    );
    expect(
      rewriteGuideLinks('[a](audiobook.md#x)', files),
      '[a](guide:audiobook)',
    );
    expect(rewriteGuideLinks('[a](README.md)', files), '[a](guide:index)');
    expect(
      rewriteGuideLinks('[a](../mcp-external-ai.md)', files),
      '[a](https://github.com/hajisensai/Fushi/blob/develop/docs/mcp-external-ai.md)',
    );
    expect(rewriteGuideLinks('[a](#b)', files), '[a](#b)');
    expect(
      rewriteGuideLinks('[a](https://x.y/z)', files),
      '[a](https://x.y/z)',
    );
  });

  test('正文里的 guide: 链接都指向存在的主题', () {
    for (final String topic in aiGuideTopics) {
      for (final RegExpMatch m in RegExp(
        r'\]\(guide:([^)]+)\)',
      ).allMatches(aiGuidePage(topic)!.text)) {
        expect(aiGuideTopics, contains(m[1]), reason: topic);
      }
    }
  });

  test('guide：不连 app 就能读总入口与各主题', () async {
    final (int code, String out, _) = await run(<String>['guide']);
    expect(code, kExitOk);
    expect(out, startsWith('# 用 AI 操作 Fushi'));
    for (final String topic in aiGuideTopics) {
      expect(out, contains('- `$topic`：'));
      final (int topicCode, String text, _) = await run(<String>[
        'guide',
        topic,
      ]);
      expect(topicCode, kExitOk);
      expect(text, startsWith('# '));
    }
  });

  test('guide --json：带主题名、标题与正文', () async {
    final (int code, String out, _) = await run(<String>[
      '--json',
      'guide',
      'subtitles',
    ]);
    expect(code, kExitOk);
    final Map<String, Object?> json = jsonDecode(out) as Map<String, Object?>;
    expect(json['topic'], 'subtitles');
    expect(json['topics'], aiGuideTopics);
    expect(json['text'], contains('video sub-fill'));
  });

  test('guide：主题不存在 / 多给参数 → 64，并列出可用主题', () async {
    final (int code, _, String err) = await run(<String>['guide', 'nope']);
    expect(code, kExitUsage);
    expect(err, contains('audiobook'));
    expect((await run(<String>['guide', 'index', 'x'])).$1, kExitUsage);
  });

  test('MCP guide：默认总入口，指定主题，主题不对报错', () {
    Map<String, Object?> data(McpToolResult r) =>
        r.data! as Map<String, Object?>;
    expect(data(callMcpGuide(const <String, Object?>{}))['topic'], 'index');
    expect(
      data(
        callMcpGuide(const <String, Object?>{'topic': 'manga-audio'}),
      )['text'],
      contains('tts.manga.render'),
    );
    expect(
      callMcpGuide(const <String, Object?>{'topic': 'nope'}).errorCode,
      'bad_request',
    );
    expect(callMcpGuide(const <String, Object?>{'topic': 3}).isError, isTrue);
    expect(mcpGuideTool.readOnly, isTrue);
  });
}
