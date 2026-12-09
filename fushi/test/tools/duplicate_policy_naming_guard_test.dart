// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

/// 守卫：重复条目处置的命名统一（docs/agent/naming.md 命名术语表新增三行）。
///
/// ## 守什么
///
/// 1. **淘汰词不得复活**。`skipIfExists` / `onDuplicateTitle` / `DuplicateTitleCallback`
///    / `DuplicateTitleResolution` / `resolveBookTitleConflict` / `isVideoPathReferenced`
///    / `filterDroppedGameExes` 已全部换名，`lib/` 与 `test/` 里不得再出现（注释除外
///    ——讲历史的注释是有价值的，扫描跳过注释行）。
///
/// 2. **三态不得退回两参编码**。这是本次改名的实质：此前
///    `(bool skipIfExists, AskOnDuplicate? onDuplicateTitle)` 两个参数有四种组合、
///    只有三种合法，第四种的行为从没被写下来过。收敛成 sealed `DuplicatePolicy`
///    后非法组合不可表达。守卫钉住 sealed 声明与三个 factory 都在。
///
/// 3. **分派必须穷尽**。`resolveDuplicateTitle` 里的 switch 不许写 `default`——
///    将来加第四种策略要在这里编译报错，而不是悄悄落进某个兜底分支。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

const String kPolicyFile =
    '../packages/fushi_engine/lib/epub/book_title_conflict.dart';

/// 已淘汰的名字 → 换成什么。
const Map<String, String> kRetiredNames = <String, String>{
  'skipIfExists': 'DuplicatePolicy.skip()',
  'onDuplicateTitle': 'policy: DuplicatePolicy.ask(...)',
  'DuplicateTitleCallback': 'AskOnDuplicate',
  'DuplicateTitleResolution': 'DuplicateChoice',
  'resolveBookTitleConflict': 'resolveDuplicateTitle',
  'isVideoPathReferenced': 'isDuplicateVideoPath',
  'filterDroppedGameExes': 'filterOutDuplicateGameExes',
};

/// 本守卫自身的路径。它的 [kRetiredNames] 清单里当然写满了淘汰词——不排除自己就
/// 会永远红（自指）。
const String kSelfPath = 'test/tools/duplicate_policy_naming_guard_test.dart';

/// 读取 [path] 并把注释换成**等长空白**后的代码文本（共享 `maskComments`）。
///
/// 结构断言一律走它，绝不用含注释的原文：本守卫早先版本直接 `src.contains(...)`，
/// 把 `sealed class DuplicatePolicy` 的真声明删掉、只在注释里留下同一串字面量，
/// 守卫照样全绿（实测）。注释是资产，但**不能替代声明**。
///
/// 旧写法「丢掉整行 `//`」只堵住了行注释这一半：把真声明改写成
/// `/* sealed class DuplicatePolicy */` 照样能骗绿。掩码等长，故下面
/// `indexOf('switch (policy)')` + `substring` 的窗口语义不变。
String _codeOf(String path) => maskComments(File(path).readAsStringSync());

/// 扫 [roots] 下所有 .dart 的**非注释**行，返回 `文件:行号` 命中列表。
///
/// 讲「此前叫什么、为什么改」的注释是资产，不是债：注释统一由
/// `maskCommentsAndScriptLines` 换成等长空白——它是旧行式剥离（整行 `//`，含三引号
/// JS/CSS 语料里的）与 Dart 词法掩码的并集，顺带补上块注释与**行尾注释**两个洞
/// （`updateBinding(...); // 旧叫 onDuplicateTitle` 以前会被判成违规行）。
/// 掩码不改行数，`i + 1` 仍是原文真实行号。
/// [_codeHits] 的枚举面，单独抽出来只为了让「扫描规模哨兵」能断言**同一条**扫描路径。
/// 哨兵另写一份枚举只能证明「磁盘上有文件」，证明不了守卫真的读到了它们。
List<File> _scannedDartFiles(List<String> roots) {
  final List<File> files = <File>[];
  for (final String root in roots) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) continue;
    for (final FileSystemEntity e in dir.listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      if (e.path.replaceAll(r'\', '/').endsWith(kSelfPath)) continue;
      files.add(e);
    }
  }
  return files;
}

List<String> _codeHits(List<String> roots, String needle) {
  final List<String> hits = <String>[];
  for (final File e in _scannedDartFiles(roots)) {
    final String rel = e.path.replaceAll(r'\', '/');
    // 掩码后的全文先整篇找一次：绝大多数文件根本不含这个词，不必逐行切。语料走共享缓存
    // （source_corpus.dart），七个淘汰词各一条测试只读、只掩一遍。
    final String code = sourceOf(e.path, SourceView.commentsAndScriptLines);
    if (!code.contains(needle)) continue;
    final List<String> lines = code.split('\n');
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].contains(needle)) {
        hits.add('$rel:${i + 1}');
      }
    }
  }
  return hits;
}

void main() {
  // 被测真相源 kPolicyFile 已经在引擎里（book_title_conflict.dart），淘汰词的
  // 扫描面却还只有 fushi/lib + fushi/test —— 引擎里复活淘汰词不会红。
  const List<String> roots = <String>[
    'lib',
    'test',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
  ];

  test('扫描规模哨兵：淘汰词扫描确实扫到了 lib/ + test/', () {
    expectScanScale(
      _scannedDartFiles(roots).length,
      what: 'lib/ + test/ 下的 .dart（已排除本守卫自身）',
      atLeast: 3570,
      measured: 4463,
    );
  });

  group('淘汰词不得复活', () {
    kRetiredNames.forEach((String retired, String replacement) {
      test('$retired 已退休（应使用 $replacement）', () {
        expect(
          _codeHits(roots, retired),
          isEmpty,
          reason:
              '`$retired` 是淘汰词，新代码请用 `$replacement`'
              '（见 docs/agent/naming.md 命名术语表）。讲历史的注释不受限——把它写进注释即可。',
        );
      });
    });
  });

  group('三态不得退回两参编码', () {
    late final String src = _codeOf(kPolicyFile);

    test('DuplicatePolicy 是 sealed 的（非法组合不可表达）', () {
      expect(
        src.contains('sealed class DuplicatePolicy'),
        isTrue,
        reason: '必须 sealed：否则外部可以再造第四种状态，穷尽 switch 失效',
      );
    });

    test('三个策略 factory 都在', () {
      for (final String f in <String>[
        'factory DuplicatePolicy.ask(',
        'factory DuplicatePolicy.skip(',
        'factory DuplicatePolicy.suffix(',
      ]) {
        expect(src.contains(f), isTrue, reason: '缺少 $f');
      }
    });

    test('resolveDuplicateTitle 只收一个策略参数', () {
      expect(src.contains('DuplicatePolicy policy'), isTrue);
      expect(
        src.contains('bool skipIfExists'),
        isFalse,
        reason: '不得退回 (bool, callback?) 两参编码三态',
      );
    });
  });

  test('策略分派必须穷尽（switch 不许有 default）', () {
    // 剥注释后再找 switch：注释里的 `default:` 不该算数。
    final String src = _codeOf(kPolicyFile);
    final int switchAt = src.indexOf('switch (policy)');
    expect(switchAt, isNonNegative, reason: '分派应是对 policy 的 switch');
    final String body = src.substring(switchAt);
    expect(
      // Dart 3 里 `case _:` / `case _ when ...` 与 `default:` 等效，一样让穷尽性
      // 失效。只堵 `default:` 是假绿——实测 `case _:` 能整个穿过去。
      RegExp(
        r'^\s*(default\s*:|case\s+_\s*(:|when))',
        multiLine: true,
      ).allMatches(body).map((RegExpMatch m) => m.group(0)!.trim()).toList(),
      isEmpty,
      reason:
          '写兜底分支就等于放弃穷尽检查——加第四种策略时这里必须编译报错，'
          '而不是悄悄走进 default / case _',
    );
  });
}
