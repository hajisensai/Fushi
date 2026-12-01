/// `z99/verify`：v183 的收尾断言（设计 §2.5 第 10 序），任何一条不成立就抛
/// [V183VerificationError]，`user_version` 不前移。
///
/// 1. 本批建的、带外键的表 `PRAGMA foreign_key_check` 无违例。只查本批的表：存量表里
///    早于本批的违例不是 v183 造成的，拿它拒绝升级只会把用户卡在旧版本上。
/// 2. 已退役的偏好键族（`kV183RetiredPrefKeyFamilies`，唯一来源，不经开库上下文的登记表）在 `preferences`
///    与 `profile_settings` 里零行——搬键族的段必须同事务删掉旧键。
library;

import 'package:drift/drift.dart';

import '../../../prefs/pref_key.dart';
import '../../database.dart';
import 'retired_pref_families.dart';
import 's01_ddl.dart';
import 'segment.dart';

/// 最多在错误信息里列出的违例条数。
const int _kMaxReported = 20;

/// `z99/verify` 的段体。
Future<void> runZ99Verify(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final List<String> violations = <String>[];
  for (final TableInfo<Table, Object?> table in <TableInfo<Table, Object?>>[
    db.schemaMigrationSegments,
    ...batch3NewTables(db),
  ]) {
    final List<QueryRow> rows = await db
        .customSelect('PRAGMA foreign_key_check("${table.actualTableName}")')
        .get();
    for (final QueryRow row in rows) {
      violations.add(
        '${row.data['table']} rowid=${row.data['rowid']} -> '
        '${row.data['parent']}',
      );
    }
  }
  if (violations.isNotEmpty) {
    throw V183VerificationError(
      'foreign_key_check failed (${violations.length}): '
      '${violations.take(_kMaxReported).join('; ')}',
    );
  }

  await verifyV183RetiredPrefsGone(db);
}

/// z99 第 2 条：退役键族在 `preferences` 与 `profile_settings` 里零行，否则抛
/// [V183VerificationError]。
///
/// 族直接取唯一来源 [kV183RetiredPrefKeyFamilies]，不经宿主登记表：哪个开库上下文的登记表
/// 没展开它（测试库默认空登记表），这条断言也不会无声变空。[families] 只给测试注入。
Future<void> verifyV183RetiredPrefsGone(
  FushiDatabase db, {
  List<PrefKeyFamily<Object?>>? families,
}) async {
  final List<PrefKeyFamily<Object?>> retired =
      families ?? kV183RetiredPrefKeyFamilies;
  if (retired.isEmpty) return;
  final List<String> leftovers = <String>[];
  for (final (String table, String column) in <(String, String)>[
    ('preferences', 'key'),
    ('profile_settings', 'key'),
  ]) {
    for (final PrefKeyFamily<Object?> family in retired) {
      final List<QueryRow> rows = await db
          .customSelect(
            'SELECT "$column" AS k FROM $table '
            'WHERE substr("$column", 1, length(?1)) = ?1',
            variables: <Variable<Object>>[Variable<String>(family.prefix)],
          )
          .get();
      for (final QueryRow row in rows) {
        final String key = row.read<String>('k');
        if (family.matches(key)) leftovers.add('$table:$key');
      }
    }
  }
  if (leftovers.isNotEmpty) {
    throw V183VerificationError(
      'retired preference keys still present (${leftovers.length}): '
      '${leftovers.take(_kMaxReported).join(', ')}',
    );
  }
}
