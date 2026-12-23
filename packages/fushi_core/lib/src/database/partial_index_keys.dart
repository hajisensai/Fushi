import 'package:drift/drift.dart';

import 'database_sql_keys.dart';

/// 建有 `WHERE <列> != ''` 部分索引的键列（`epub_books.uid`、`audiobooks.audiobook_id`、
/// `profiles.uid`）的等值 / 集合查询。
///
/// SQLite 只在查询条件能推出索引条件时才用部分索引，而 `uid = ?` 的参数在编译期是未知的，
/// 推不出 `uid != ''`，于是整表扫（`epub_books` 每行还要跨过章节 JSON）。这里把索引条件
/// 一起写出来（字面量 `''`，`NOT uid = ?` 这种绑定参数的写法同样推不出）。
///
/// 空串是「没有身份」的占位值，不是键：拿空串来查恒为没有。
///
/// 这些列不直接写 `equals` / `isInKeys`；手写 SQL 的 `=` / `JOIN` 也要带
/// `<列> != ''`。由 analyzer 规则 `fushi_partial_index_lookup`（packages/fushi_lints）报。
extension PartialIndexKey on Expression<String> {
  /// `<列> != ''`：部分索引的条件本身。
  Expression<bool> get isNonEmptyKey => _NonEmptyKey(this);

  /// `<列> = [key]`，走部分索引。
  Expression<bool> equalsIndexedKey(String key) => equals(key) & isNonEmptyKey;

  /// `<列> IN ([keys])`，走部分索引。
  Expression<bool> isInIndexedKeys(Iterable<String> keys) =>
      isInKeys(keys) & isNonEmptyKey;
}

final class _NonEmptyKey extends Expression<bool> {
  const _NonEmptyKey(this.column);

  final Expression<String> column;

  @override
  Precedence get precedence => Precedence.comparisonEq;

  @override
  void writeInto(GenerationContext context) {
    writeInner(context, column);
    context.buffer.write(" != ''");
  }
}
