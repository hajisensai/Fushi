// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/source_guard.dart';

/// 来源种类只有一份登记（[SourceLibraryKind]，架构重构 E2）：代码里判「这个来源是什么种类
/// / 能做什么」走登记（`SourceLibraryKind.tryParse` / `.dbValue`）或 app 能力表
/// （`sourceKindUiOfDbValue(...)?.videoScrape` 等），不拿落库串和字面量比。
///
/// 落库串只剩 DB 行的 `mediaKind`（持久化名冻结）；内存里的种类一律带类型
/// （服务端 `LibraryRootConfig.kind`、`addLocalFolderAsSource` / `importLocalFolderOnceAt`
/// / `claimLocalSourceRootAsManual` 的 `kind` 都是 [SourceLibraryKind]），拿串比较在那里
/// 是类型错误（`unrelated_type_equality_checks`），由 analyze 拦。
///
/// 边界：本守卫是源码文本守卫，只认 DB 行 `mediaKind ==/!= '<种类串>'`（含左右颠倒）
/// 这一种写法；经中间变量转手的比较认不出——能力判断的行为由各能力面的测试兜底
/// （`source_kind_registry_alignment_test.dart`）。
RegExp _forward(String kinds) =>
    RegExp(r"\bmediaKind\s*(==|!=)\s*'(" + kinds + r")'");

RegExp _backward(String kinds) =>
    RegExp(r"'(" + kinds + r")'\s*(==|!=)\s*[\w.?!]*\bmediaKind\b");

void main() {
  test('lib 里不按落库串字面量比较来源种类', () {
    final String kinds = <String>[
      for (final SourceLibraryKind k in SourceLibraryKind.values) k.dbValue,
    ].join('|');
    final RegExp forward = _forward(kinds);
    final RegExp backward = _backward(kinds);
    final List<String> roots = <String>[
      'lib',
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
          p.join(e.path, 'lib'),
    ];
    final List<String> hits = <String>[];
    for (final String root in roots) {
      for (final FileSystemEntity f in Directory(
        root,
      ).listSync(recursive: true, followLinks: false)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        if (f.path.endsWith('.g.dart')) continue;
        final List<String> lines = f.readAsLinesSync();
        // 注释掩成等长空白（字符串里的 `//` 不当注释），按行与原文对齐。
        final List<String> code = maskComments(lines.join('\n')).split('\n');
        for (int i = 0; i < lines.length; i++) {
          if (forward.hasMatch(code[i]) || backward.hasMatch(code[i])) {
            hits.add('${f.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
    }
    expect(hits, isEmpty, reason: '按种类登记 / 能力表判断，不比落库串：\n${hits.join('\n')}');
  });

  test('守卫抓得到两种写法（自检）', () {
    final RegExp forward = _forward('video|book');
    final RegExp backward = _backward('video|book');
    expect(forward.hasMatch("if (source.mediaKind != 'video') {"), isTrue);
    expect(backward.hasMatch("'book' == row.mediaKind"), isTrue);
    expect(
      forward.hasMatch('source.mediaKind != SourceLibraryKind.video.dbValue'),
      isFalse,
    );
  });
}
