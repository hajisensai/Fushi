// tests-for-changes: docs/agent/**
// tests-for-changes: CLAUDE.md
// tests-for-changes: AGENTS.md

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/scan_scale.dart';

/// 守卫：agent 规则文档里的命令不把 `tests_for_changes.dart` 的清单用 `$(…)` 展开到
/// 命令行，清单走 `dist_test.dart --files-from=`（文件或 `-` 管道）。
///
/// 洞的形状（拍板台 infra-dist-test-files-from，2026-12-06）：`fast-workflow.md`
/// 「合并后必跑的整批」写的是 `dart tool/dist_test.dart $(dart run
/// tool/tests_for_changes.dart --scope-guards)`，派生出约 580 条、3 万字符。Windows 上
/// Git Bash / PowerShell 的 `dart` 是 SDK 的 `dart.bat`，cmd.exe 一条命令 8191 字符封顶，
/// 在 `dart.bat` 那一层就报「命令行太长」，一个测试都没跑；`$(…)` 展开为空时还会退化成
/// 跑整个 `test/`。清单交给 `--files-from=`（tool/test_flow/path_list_file.dart）既没有
/// 长度上限，空清单也直接退 64。
///
/// 判据：只看围栏代码块（命令写在那里；正文里提到这种写法不算），出现
/// `$(dart [run] tool/tests_for_changes.dart` 就红；另钉「合并后必跑」那条命令本身走
/// `--files-from=`。
final RegExp _expandedList = RegExp(
  r'\$\(\s*dart\s+(?:run\s+)?tool/tests_for_changes\.dart',
);

/// [text] 里围栏代码块的行（不含围栏行本身）。
List<String> _fencedLines(String text) {
  final List<String> out = <String>[];
  bool inFence = false;
  for (final String line in text.split('\n')) {
    if (line.trimLeft().startsWith('```')) {
      inFence = !inFence;
      continue;
    }
    if (inFence) out.add(line);
  }
  return out;
}

void main() {
  // 测试 cwd 是 `fushi/`。
  final String repoRoot = p.normalize(p.absolute('..'));

  List<File> agentDocs() {
    final List<File> files = <File>[
      File(p.join(repoRoot, 'CLAUDE.md')),
      File(p.join(repoRoot, 'AGENTS.md')),
    ];
    files.addAll(
      Directory(p.join(repoRoot, 'docs', 'agent'))
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.md')),
    );
    return files.where((File f) => f.existsSync()).toList();
  }

  test('判据自校验：代码块里的 \$(…) 展开会被抓到，正文提及不算', () {
    const String doc =
        '正文提到 `\$(dart run tool/tests_for_changes.dart …)` 不算。\n'
        '```bash\n'
        'cd fushi && dart tool/dist_test.dart \$(dart run tool/tests_for_changes.dart --scope-guards)\n'
        'x \$( dart tool/tests_for_changes.dart --base=origin/develop)\n'
        'dart run tool/tests_for_changes.dart --scope-guards | dart tool/dist_test.dart --files-from=-\n'
        '```\n';
    expect(_fencedLines(doc).where(_expandedList.hasMatch).length, 2);
  });

  test('agent 规则文档的命令不把测试清单 \$(…) 展开到命令行', () {
    final List<File> files = agentDocs();
    expectScanScale(
      files.length,
      what: 'agent 规则文档（CLAUDE.md / AGENTS.md / docs/agent/*.md）',
      atLeast: 27,
      measured: 34,
    );
    final List<String> bad = <String>[];
    for (final File f in files) {
      final String text = f.readAsStringSync().replaceAll('\r\n', '\n');
      for (final String line in _fencedLines(text)) {
        if (_expandedList.hasMatch(line)) {
          bad.add('${p.relative(f.path, from: repoRoot)}: ${line.trim()}');
        }
      }
    }
    expect(
      bad,
      isEmpty,
      reason:
          '测试清单用 `| dart tool/dist_test.dart --files-from=-`（或先写进文件再 '
          '`--files-from=<文件>`）交出去；`\$(…)` 展开在 Windows 的 dart.bat 那层'
          '超过 cmd.exe 的 8191 字符就跑不起来，展开为空还会退化成跑全量',
    );
  });

  test('「合并后必跑的整批」命令走 --files-from', () {
    final String text = File(
      p.join(repoRoot, 'docs', 'agent', 'fast-workflow.md'),
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final List<String> batch = _fencedLines(text)
        .where(
          (String l) => l.contains('tests_for_changes.dart --scope-guards'),
        )
        .toList();
    expect(batch, isNotEmpty, reason: '合并后必跑的整批命令不见了');
    for (final String line in batch) {
      expect(line, contains('dart tool/dist_test.dart --files-from='));
    }
  });
}
