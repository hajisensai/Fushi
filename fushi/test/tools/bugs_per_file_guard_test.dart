// tests-for-changes: docs/bugs/**
// 守卫：bug 跟踪「一 bug 一文件 + 生成式索引」不变式。
//
// 背景见 docs/BUGS.md 头部与 tool/bug.dart。旧的单文件 + 全局序号对并发 agent 有敌意
// （撞号 + 顶部插入 git 冲突），改成 per-file 后这两类冲突从工作流里消失。本测试守住
// 该数据结构不变式，防有人把正文又塞回 docs/BUGS.md（退回老结构）。
//
// 索引与 docs/bugs/ 是否同步**不在这里查**（2026-12-08）：索引是派生物，只由 develop 上的
// `bug-number-settle.yml` 重建，那边收口完跑 `bug.dart check --index`（逐字同步）。PR 分支上的
// 索引区按设计停在分叉点，与分支上新增 / 改名的 bug 文件本来就对不上，在这里查只会逼每条 PR
// 都去改索引——那正是 GitHub 上 BUGS.md 冲突的来源。PR 有没有改索引区由 `bug.dart check`
// 对照分叉点查；索引的生成与同步判据由 bug_tool_* / bug_index_merge_test 在临时仓库里守。
//
// 纯 dart:io，不依赖 Flutter 运行时；从 fushi/ 向上找仓库根。
//
// ignore_for_file: always_use_package_imports

import 'dart:io';

import 'package:test/test.dart';

/// 从当前 cwd 向上找含 docs/BUGS.md 的仓库根。
Directory _repoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    if (File('${dir.path}/docs/BUGS.md').existsSync()) return dir;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail('找不到含 docs/BUGS.md 的仓库根（从 ${Directory.current.path} 向上）');
}

final RegExp _headingRe = RegExp(r'^##\s+BUG-(\d+)\s*·', multiLine: true);

void main() {
  final root = _repoRoot();
  final indexFile = File('${root.path}/docs/BUGS.md');
  final bugsDir = Directory('${root.path}/docs/bugs');

  group('bug 跟踪 per-file 不变式', () {
    test('docs/BUGS.md 不再含任何 `## BUG-NNN` 正文标题（只放索引表）', () {
      final content = indexFile.readAsStringSync();
      final stray = _headingRe
          .allMatches(content)
          .map((m) => 'BUG-${m.group(1)}')
          .toList();
      expect(
        stray,
        isEmpty,
        reason:
            'docs/BUGS.md 仍含正文标题 $stray —— 正文必须在 docs/bugs/，'
            '本文件只保留头部约定 + marker 间的自动索引（退回单文件=并发冲突复发）',
      );
    });

    // 不查号唯一（2026-12-17）：本测试也跑在 PR 与 develop 的合并树上，那里的撞号是设计内的
    // 常态，合进 develop 后由 bug-number-settle.yml 自动改号，号唯一由那边的 `check --index`
    // 在 develop 尖端要求。在这里判红只会逼 agent 在分支上手工改号（#5358 改出过文件名
    // BUG-6235、正文 H2 仍是 BUG-6211 的半截改号）。这里查的是真坏态：文件名号与 H2 号不一致。
    test('docs/bugs/ 每个文件可解析 BUG-NNN，且文件名号与正文 H2 号一致', () {
      expect(bugsDir.existsSync(), isTrue, reason: '缺 docs/bugs/ 目录');
      final files = bugsDir.listSync().whereType<File>().where((f) {
        final n = f.uri.pathSegments.last;
        return n.endsWith('.md') && !n.startsWith('_');
      }).toList();
      expect(
        files.length,
        greaterThanOrEqualTo(100),
        reason: '已迁移过 117 条，文件数异常少说明迁移丢失',
      );
      final RegExp nameRe = RegExp(r'^BUG-0*(\d+)');
      for (final f in files) {
        final String name = f.uri.pathSegments.last;
        final RegExpMatch? m = _headingRe.firstMatch(f.readAsStringSync());
        expect(m, isNotNull, reason: '$name 首个 `## BUG-NNN · 标题` 标题缺失/格式错');
        final int num = int.parse(m!.group(1)!);
        final RegExpMatch? n = nameRe.firstMatch(name);
        expect(n, isNotNull, reason: '$name 文件名不是 BUG-NNN 开头');
        expect(
          int.parse(n!.group(1)!),
          num,
          reason:
              '$name 文件名号与正文 H2（BUG-$num）不一致——改号只用 '
              '`dart run tool/bug.dart renumber`，撞号不用在分支上改（develop 上自动改）',
        );
      }
    });
  });
}
