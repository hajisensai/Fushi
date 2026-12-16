// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 「WAL 下先拿写锁再读」只有一个实现：`FushiDatabase.acquireWriteLock`
/// （`writeLockedTransaction` 在它上面开事务）。条件还原、回收核对等 CAS 入口一律调它，
/// 不各写一条「不改任何行的空 UPDATE」——各写各的会借用无关的表，新入口也容易漏掉这一步，
/// 重新出现「读快照之后才升级写锁」的窗口。
///
/// 判据：产品代码里 `SET <列> = <同一列> WHERE 0`（自赋值 + 恒假条件）这种空写语句，
/// 只许出现在偏好表入口里的取锁实现处。
const String _home =
    'packages/fushi_core/lib/src/database/database_prefs_media.part.dart';

final RegExp _noOpWrite = RegExp(
  r'SET\s+(\w+)\s*=\s*\1\s+WHERE\s+0\b',
  caseSensitive: false,
);

void main() {
  test('空写取锁只在 acquireWriteLock 一处', () {
    final List<String> hits = <String>[];
    int homeHits = 0;
    for (final SourceFile f in productDartSources()) {
      final List<String> lines = const LineSplitter().convert(f.text);
      final List<String> code = maskComments(lines.join('\n')).split('\n');
      for (int i = 0; i < lines.length; i++) {
        if (!_noOpWrite.hasMatch(code[i])) continue;
        if (f.path.replaceAll(r'\', '/').endsWith(_home)) {
          homeHits++;
        } else {
          hits.add('${f.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '先拿写锁用 FushiDatabase.acquireWriteLock / writeLockedTransaction：\n'
          '${hits.join('\n')}',
    );
    expect(homeHits, 1, reason: '唯一实现应在 $_home');
  });

  test('判据抓得到空写取锁（自检）', () {
    expect(
      _noOpWrite.hasMatch(
        "'UPDATE item_images SET position = position WHERE 0'",
      ),
      isTrue,
    );
    expect(
      _noOpWrite.hasMatch(
        "'UPDATE t SET attempts = attempts + 1 WHERE id = ?'",
      ),
      isFalse,
    );
  });
}
