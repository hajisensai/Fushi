// tests-for-changes: fushi/lib/** packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:test/test.dart';

/// BUG-5948：书的读完标记 `epub_books.completed_at` 与它的 LWW 戳 `completed_stamp_at`（v187 段 4）
/// 只经数据库层的写口写（`database_content_misc.part.dart`：`setEpubBookCompleted` /
/// `markEpubBookCompletedIfUnset` 盖本机写的戳，`landEpubBookCompleted` 落地对端标记，
/// `insertEpubBook` 收到带标记的行时盖戳）。
///
/// 别处直接拼 `EpubBooksCompanion(completedAt: ...)` 或写原始 SQL 改这一列，就会写出「有标记
/// 没戳」（同步时被任何设备更早的标记压掉）或「改了戳没改标记」的行——标记又变回纯本机。
/// 守卫扫 app 与各包的 `lib/`。
///
/// 例外：生成代码；v187 迁移段 4 的回填 SQL；备份合并只为本机没有的书整行拷贝（列表从表定义
/// 派生，标记与戳成对走，不出现列名字面量）。
void main() {
  test('读完标记的列只由数据库层的写口写', () {
    final List<Directory> roots = <Directory>[
      Directory('lib'),
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && Directory('${e.path}/lib').existsSync())
          Directory('${e.path}/lib'),
    ];
    expect(Directory('lib').existsSync(), isTrue, reason: '须在 fushi/ 下运行');
    const Set<String> allowed = <String>{
      '../packages/fushi_core/lib/src/database/database_content_misc.part.dart',
      '../packages/fushi_core/lib/src/database/database.g.dart',
      '../packages/fushi_core/lib/src/database/migrations/v187/runner.dart',
    };
    // 伴随对象的构造（含 .insert / .custom / copyWith）里出现这两列。
    final RegExp companion = RegExp(
      r'EpubBooksCompanion(?:\.insert|\.custom)?\s*\(',
    );
    final RegExp markField = RegExp(r'\b(completedAt|completedStampAt)\s*:');
    // 原始 SQL 写这一列。
    final RegExp rawSql = RegExp(
      r'(?:UPDATE|INSERT\s+(?:OR\s+\w+\s+)?INTO)\s+"?epub_books"?\b'
      r'[^;]{0,400}?\bcompleted_(?:at|stamp_at)\b',
      caseSensitive: false,
      dotAll: true,
    );
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final Directory root in roots) {
      for (final FileSystemEntity entity in root.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        scanned++;
        final String path = entity.path.replaceAll(r'\', '/');
        if (allowed.contains(path)) continue;
        final String code = entity.readAsStringSync();
        for (final RegExpMatch m in companion.allMatches(code)) {
          final String args = _balancedArgs(code, m.end - 1);
          if (markField.hasMatch(args)) {
            offenders.add('$path: EpubBooksCompanion(${_head(args)}…)');
          }
        }
        // `EpubBooksCompanion` 值上的 copyWith 同样算。
        for (final RegExpMatch m in RegExp(
          r'EpubBooksCompanion[^;]{0,200}?\.copyWith\s*\(',
          dotAll: true,
        ).allMatches(code)) {
          final String args = _balancedArgs(code, m.end - 1);
          if (markField.hasMatch(args)) {
            offenders.add(
              '$path: EpubBooksCompanion…copyWith(${_head(args)}…)',
            );
          }
        }
        if (rawSql.hasMatch(code)) offenders.add('$path: raw SQL');
      }
    }
    expect(scanned, greaterThan(1000), reason: '扫描面不能是空的');
    expect(
      offenders,
      isEmpty,
      reason:
          '读完标记经 FushiDatabase.setEpubBookCompleted / '
          'markEpubBookCompletedIfUnset / landEpubBookCompleted 写',
    );
  });

  test('守卫本身认得出直接写法（对照组）', () {
    final RegExp companion = RegExp(
      r'EpubBooksCompanion(?:\.insert|\.custom)?\s*\(',
    );
    final RegExp markField = RegExp(r'\b(completedAt|completedStampAt)\s*:');
    const String bad =
        'update(epubBooks).write(EpubBooksCompanion(title: Value(f(1)), '
        'completedAt: Value(null)));';
    final RegExpMatch m = companion.firstMatch(bad)!;
    expect(markField.hasMatch(_balancedArgs(bad, m.end - 1)), isTrue);
    const String fine =
        'update(epubBooks).write(EpubBooksCompanion(title: Value(f(1))));'
        ' video(completedAt: x);';
    final RegExpMatch n = companion.firstMatch(fine)!;
    expect(markField.hasMatch(_balancedArgs(fine, n.end - 1)), isFalse);
  });
}

/// [code] 里从 [open]（一个 `(`）起到与它配对的 `)` 之间的文本。
String _balancedArgs(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    final int c = code.codeUnitAt(i);
    if (c == 0x28) depth++;
    if (c == 0x29) {
      depth--;
      if (depth == 0) return code.substring(open + 1, i);
    }
  }
  return code.substring(open + 1);
}

String _head(String s) {
  final String flat = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= 60 ? flat : flat.substring(0, 60);
}
