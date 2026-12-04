// tests-for-changes: docs/bugs/**
// 守卫：bug 跟踪「一 bug 一文件 + 生成式索引」不变式。
//
// 背景见 docs/BUGS.md 头部与 tool/bug.dart。旧的单文件 + 全局序号对并发 agent 有敌意
// （撞号 + 顶部插入 git 冲突），改成 per-file 后这两类冲突从工作流里消失。本测试守住
// 该数据结构不变式，防有人把正文又塞回 docs/BUGS.md（退回老结构）。
//
// 纯 dart:io，不依赖 Flutter 运行时；从 fushi/ 向上找仓库根。
//
// ignore_for_file: always_use_package_imports

import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/bug.dart' as bug;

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

    test('docs/bugs/ 每个文件可解析 BUG-NNN 且号唯一', () {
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
      final byNum = <int, String>{};
      for (final f in files) {
        final name = f.uri.pathSegments.last;
        final m = _headingRe.firstMatch(f.readAsStringSync());
        expect(m, isNotNull, reason: '$name 首个 `## BUG-NNN · 标题` 标题缺失/格式错');
        final num = int.parse(m!.group(1)!);
        final prev = byNum[num];
        expect(
          prev,
          isNull,
          reason:
              '号撞了：BUG-$num 同时在 $prev 与 $name —— 跑 dart run tool/bug.dart settle 自动改号',
        );
        byNum[num] = name;
      }
    });

    test('索引区只有表头与每条 bug 一行（并集合并不留重复 / 过期行）', () {
      // docs/BUGS.md 按行并集合并（.gitattributes merge=union）：随增删变化的汇总行（旧版的
      // 「共 N 条」）在两边各变一次就会被并集留下两个版本，同一条 bug 两边都加也会留两行。
      // 合并后跑 `dart run tool/bug.dart reindex` 即恢复。
      final content = indexFile.readAsStringSync();
      final begin = content.indexOf('BUGS-INDEX:BEGIN');
      final end = content.indexOf('BUGS-INDEX:END');
      expect(begin, greaterThanOrEqualTo(0), reason: '缺索引 begin marker');
      expect(end, greaterThan(begin), reason: '缺索引 end marker');
      final lines = content
          .substring(
            content.indexOf('\n', begin) + 1,
            content.lastIndexOf('\n', end),
          )
          .split('\n')
          .map((l) => l.trimRight())
          .where((l) => l.isNotEmpty)
          .toList();
      const header = <String>[
        '> 点号进各自文件。',
        '| BUG | 修复 | 测试 | 标题 |',
        '|---|:--:|:--:|---|',
      ];
      final rowRe = RegExp(r'^\| \[BUG-(\d+)\]\(bugs/');
      final stray = <String>[];
      final seen = <String>{};
      final dup = <String>[];
      for (final line in lines) {
        if (header.contains(line)) {
          if (!seen.add(line)) dup.add(line);
          continue;
        }
        final m = rowRe.firstMatch(line);
        if (m == null) {
          stray.add(line);
        } else if (!seen.add('BUG-${m.group(1)}')) {
          dup.add('BUG-${m.group(1)}');
        }
      }
      expect(
        stray,
        isEmpty,
        reason: '索引区有不是表头也不是 bug 行的行（跑 dart run tool/bug.dart reindex）',
      );
      expect(
        dup,
        isEmpty,
        reason: '索引区有重复行（并集合并产物，跑 dart run tool/bug.dart reindex）',
      );
    });

    test('索引表每个链接都指向真实存在的 bug 文件', () {
      final content = indexFile.readAsStringSync();
      final linkRe = RegExp(r'\]\(bugs/([^)]+\.md)\)');
      final links = linkRe.allMatches(content).map((m) => m.group(1)!).toList();
      expect(links, isNotEmpty, reason: '索引表里没有任何 bug 链接，reindex 可能没跑');
      for (final rel in links) {
        expect(
          File('${bugsDir.path}/$rel').existsSync(),
          isTrue,
          reason: '索引指向不存在的文件 docs/bugs/$rel（跑 dart run tool/bug.dart reindex）',
        );
      }
    });

    // 按行合并（以前的 merge=union）写坏索引的几种形状：多出来的计数行、重复行、计数
    // 与行数不符、缺行 / 多行。reindex 与合并驱动（`tool/bug.dart merge-index`）都不会
    // 写出这些。
    test('索引结构：一行计数且等于行数，行不重复、按号降序，与 docs/bugs/ 一一对应', () {
      final content = indexFile.readAsStringSync().replaceAll('\r\n', '\n');
      final begin = content.indexOf('BUGS-INDEX:BEGIN');
      final end = content.indexOf('BUGS-INDEX:END');
      expect(begin, greaterThanOrEqualTo(0));
      expect(end, greaterThan(begin));
      final lines = content.substring(begin, end).split('\n');
      final counts = lines.where((l) => l.startsWith('> 共 ')).toList();
      final rowRe = RegExp(r'^\| \[BUG-(\d+)\]\(bugs/([^)]+\.md)\) \|');
      final rows = <(int, String)>[
        for (final l in lines)
          if (rowRe.firstMatch(l) case final m?)
            (int.parse(m.group(1)!), m.group(2)!),
      ];
      const hint = '跑 dart run tool/bug.dart reindex 重建（勿手改）';
      expect(counts, <String>['> 共 ${rows.length} 条。点号进各自文件。'], reason: hint);
      final names = rows.map((r) => r.$2).toList();
      expect(names.toSet().length, names.length, reason: '有重复行；$hint');
      for (var i = 1; i < rows.length; i++) {
        final prev = rows[i - 1];
        final cur = rows[i];
        expect(
          prev.$1 > cur.$1 ||
              (prev.$1 == cur.$1 && prev.$2.compareTo(cur.$2) < 0),
          isTrue,
          reason: '行序乱了：${prev.$2} 在 ${cur.$2} 前；$hint',
        );
      }
      final files = bugsDir
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.md') && !n.startsWith('_'))
          .toSet();
      expect(names.toSet(), files, reason: '索引与 docs/bugs/ 不一一对应；$hint');
    });

    // 上一条只认得出几种已知的坏形状；按行合并漏跑 reindex 还会留下重复表头、过期的
    // 状态图标 / 标题等。索引是生成物，判据只有一条：marker 之间与 `bug.dart` 在当前
    // docs/bugs/ 上重新生成的结果逐字一致（与 `bug.dart check` 第 3 步同一判据）。
    test('索引区与 bug.dart 重新生成的结果逐字一致', () {
      final content = indexFile.readAsStringSync().replaceAll('\r\n', '\n');
      final begin = content.indexOf('BUGS-INDEX:BEGIN');
      final end = content.indexOf('BUGS-INDEX:END');
      expect(begin, greaterThanOrEqualTo(0));
      expect(end, greaterThan(begin));
      final current = content
          .substring(
            content.indexOf('\n', begin) + 1,
            content.lastIndexOf('\n', end) + 1,
          )
          .trim();
      final warnings = <String>[];
      final expected = bug.runInBugRepoScope<String>(
        () {
          bug.bugRepoRoot = root.path;
          return bug.buildIndexTable(bug.scanBugs()).trim();
        },
        logOut: (_) {},
        logWarn: warnings.add,
      );
      expect(warnings, isEmpty, reason: 'docs/bugs/ 里有解析不了的文件');
      expect(
        current == expected,
        isTrue,
        reason:
            '索引区与 docs/bugs/ 不同步（重复计数行 / 表头 / 行、过期图标或标题）；'
            '跑 dart run tool/bug.dart reindex 重建（勿手改）',
      );
    });
  });
}
