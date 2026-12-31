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

/// 事务里一律要先拿写锁的文件：受管文件账本与回收器。它们的事务几乎都是「读账本 → 按读到的
/// 写」，延迟事务升级写锁时撞上别的连接持锁会立刻抛 `database is locked`、不等锁，交回的
/// 待删就丢了（BUG-6971）。哪条恰好第一句是写也不例外，免得以后在前面加一句读。
const List<String> _writeLockedOnly = <String>[
  'packages/fushi_core/lib/src/database/managed_file_ledger.dart',
  'packages/fushi_engine/lib/foundation/managed_file_keeper.dart',
];

/// 延迟事务的开法（`writeLockedTransaction` 不匹配：它的 `Transaction` 前面没有点）。
final RegExp _deferredTransaction = RegExp(
  r'\.\s*(?:transaction|exclusively)\s*(?:<[^()]*>)?\s*\(',
);

/// 在已经开着的事务中途取锁：前面多半已经读过，取锁就是「先读后升级」。
final RegExp _lateLock = RegExp(r'\bacquireWriteLock\s*\(');

const String _lockHome =
    'packages/fushi_core/lib/src/database/database_infra.part.dart';

List<String> _codeHits(SourceFile f, RegExp pattern) {
  final String code = maskComments(f.text);
  return <String>[
    for (final RegExpMatch m in pattern.allMatches(code))
      '${f.path}:${'\n'.allMatches(code.substring(0, m.start)).length + 1}',
  ];
}

void main() {
  test('受管文件账本与回收器的事务都先拿写锁（writeLockedTransaction）', () {
    final Set<String> seen = <String>{};
    final List<String> hits = <String>[];
    for (final SourceFile f in productDartSources()) {
      final String path = f.path.replaceAll(r'\', '/');
      final Iterable<String> home = _writeLockedOnly.where(path.endsWith);
      if (home.isEmpty) continue;
      seen.addAll(home);
      hits.addAll(_codeHits(f, _deferredTransaction));
    }
    expect(seen, _writeLockedOnly.toSet(), reason: '文件挪走了就改这里的路径');
    expect(
      hits,
      isEmpty,
      reason: '改用 FushiDatabase.writeLockedTransaction：\n${hits.join('\n')}',
    );
  });

  test('取写锁只能在事务开头：产品代码不在事务中途调 acquireWriteLock', () {
    final List<String> hits = <String>[
      for (final SourceFile f in productDartSources())
        if (!f.path.replaceAll(r'\', '/').endsWith(_lockHome))
          ..._codeHits(f, _lateLock),
    ];
    expect(
      hits,
      isEmpty,
      reason: '改用 FushiDatabase.writeLockedTransaction：\n${hits.join('\n')}',
    );
  });

  test('判据认得延迟事务与中途取锁（自检）', () {
    for (final String bad in <String>[
      '_db.transaction(() async {',
      'db\n    .transaction<void>(() async {',
      '_db.transaction<Map<String, int>>(() async {',
    ]) {
      expect(_deferredTransaction.hasMatch(bad), isTrue, reason: bad);
    }
    expect(
      _deferredTransaction.hasMatch('_db.writeLockedTransaction(() async {'),
      isFalse,
    );
    expect(_lateLock.hasMatch('await _db.acquireWriteLock();'), isTrue);
  });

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
