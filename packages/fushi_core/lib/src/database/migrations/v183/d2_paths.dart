/// v183 `d2/*` 段：库里的路径值改写成逻辑路径（第 3 批 D2-core，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「v183 改写规则」、§2.5 序 4）。
///
/// 段组 `d2/paths` 按 [kStoredPathColumns] 展开成每张表一段 `d2/<表>`，再加
/// `d2/preferences` 与 `d2/profile_settings` 两段（路径类偏好键，`PrefKey.pathShape`），
/// 各自一个事务。换算只有一份（[buildStoredPathMapper]：本次开库的根表 + 库里定义的根
/// + 旧根提示），与运行期引擎根注册表同口径。
///
/// 列改写（设计 §2.6「集合 SQL」）：
///
/// 1. 一次读出这一列全部**不同**的旧值（已是逻辑路径的不读），在 Dart 里按同一个换算器
///    算新值——判根的规则（规范化、最长前缀、iOS 旧容器、来源根）只有 `StoredPathMapper`
///    一份，不在 SQL 里抄第二份；
/// 2. 有变化的 `旧值 → 新值` 按批（[kD2BatchSize]）写进带主键的临时映射表，每批一个检查点
///    （故障注入用）；
/// 3. 一条 `UPDATE t SET c = (SELECT new FROM map WHERE old = c) WHERE c IN (SELECT old
///    FROM map)` 改完整列。映射表有主键，整列改写是 O(N log N)，不随不同值个数退化成平方。
///
/// 规则：
///
/// - 已是逻辑路径的值不动（重入）；URI 原样（不写）；落不进任何根的进 `fushi-ext:`（无损）。
/// - 唯一约束里的路径列（[StoredPathColumn.unique]）改写后撞键：同一事务里先按新值分组、按
///   清单声明的留行顺序留一行，并掉的行数记进 `detail_json`（`collisionRowsMerged`）。
/// - 空串按列声明（[EmptyStoredPath]）：可空列改 NULL、哨兵列保留、缓存 / 索引行删除、内容
///   行的主路径出现空串则拒绝升级（[V183VerificationError]）。
/// - JSON 形态里坏掉的值原样保留并计数（`detail_json`），不抛：一行坏 JSON 不该让整库升级
///   失败，它在改写前后都一样读不出来。
/// - 本地来源根不是绝对路径的来源不当根用（计入 `detail_json` 的 `rejectedSources`）：一条
///   坏来源不能让整次升级失败，它下面的文件落 `fushi-ext:`（无损）。
library;

import 'package:drift/drift.dart';

import '../../../prefs/pref_key.dart';
import '../../../storage/stored_path.dart';
import '../../../storage/stored_path_mapper.dart';
import '../../../storage/stored_path_shape.dart';
import '../../database.dart';
import '../../database_host_context.dart';
import '../../stored_path_inventory.dart';
import '../../stored_path_roots.dart';
import 'segment.dart';

/// 每批写进映射表的值个数（设计 §2.6）。
const int kD2BatchSize = 500;

/// `d2/preferences` 段 id。
const String kD2PreferencesSegmentId = 'd2/preferences';

/// `d2/profile_settings` 段 id。
const String kD2ProfileSettingsSegmentId = 'd2/profile_settings';

/// `d2/paths` 段组的展开：每张有路径列的表一段 `d2/<表>`，加两段偏好。
Future<List<DbSegment>> expandD2Paths(V183SegmentContext ctx) async {
  final Map<String, List<StoredPathColumn>> byTable =
      <String, List<StoredPathColumn>>{};
  for (final StoredPathColumn column in kStoredPathColumns) {
    final GeneratedColumn<Object> generated = column.of(ctx.db);
    byTable
        .putIfAbsent(generated.tableName, () => <StoredPathColumn>[])
        .add(column);
  }
  return <DbSegment>[
    for (final MapEntry<String, List<StoredPathColumn>> e in byTable.entries)
      DbSegment(
        'd2/${e.key}',
        (V183SegmentContext segment) => rewriteD2Table(segment, e.value),
        owner: 'D2-core',
      ),
    DbSegment(
      kD2PreferencesSegmentId,
      (V183SegmentContext segment) =>
          rewriteD2Preferences(segment, D2PrefTable.preferences),
      owner: 'D2-core',
    ),
    DbSegment(
      kD2ProfileSettingsSegmentId,
      (V183SegmentContext segment) =>
          rewriteD2Preferences(segment, D2PrefTable.profileSettings),
      owner: 'D2-core',
    ),
  ];
}

/// 本次开库的两个换算器：路径值用的（[paths]）与根定义值用的（[rootDefinitions]，不含
/// `downloads` 根）。
final class V183PathMappers {
  V183PathMappers._(this.paths, this.rootDefinitions, this.databaseRoots);

  /// 路径值的换算器。
  final StoredPathMapper paths;

  /// 根定义值（下载根偏好与历史）的换算器。
  final StoredPathMapper rootDefinitions;

  /// 库里定义的根（含被拒的来源根，写诊断）。
  final DatabaseDefinedRoots databaseRoots;

  /// [shape] 对应的换算器。
  StoredPathMapper forShape(PathValueShape shape) =>
      shape is RootDefinitionShape ? rootDefinitions : paths;
}

/// 本次开库的换算器：根表（开库上下文惰性解析）+ 库里定义的根（来源表、下载根偏好）+
/// 旧根提示。
Future<V183PathMappers> v183PathMappers(V183SegmentContext ctx) async {
  final StorageRootTable roots = await ctx.host.resolveRoots();
  final DatabaseDefinedRoots databaseRoots = await readDatabaseDefinedRoots(
    ctx.db,
  );
  return V183PathMappers._(
    buildStoredPathMapper(
      roots,
      databaseRoots,
      legacyHints: ctx.host.legacyHints,
    ),
    rootDefinitionMapper(
      roots,
      databaseRoots,
      legacyHints: ctx.host.legacyHints,
    ),
    databaseRoots,
  );
}

/// 改写一张表上的 [columns]（都属于同一张表）。
Future<void> rewriteD2Table(
  V183SegmentContext ctx,
  List<StoredPathColumn> columns,
) async {
  final V183PathMappers mappers = await v183PathMappers(ctx);
  _recordRejectedSources(ctx, mappers);
  for (final StoredPathColumn spec in columns) {
    final GeneratedColumn<Object> column = spec.of(ctx.db);
    final _ColumnCounts counts = await _rewriteColumn(
      ctx,
      column,
      spec,
      StoringPathElements(mappers.forShape(spec.shape).classify),
    );
    ctx.detail[column.name] = counts.toJson();
  }
}

void _recordRejectedSources(V183SegmentContext ctx, V183PathMappers mappers) {
  final Map<int, String> rejected = mappers.databaseRoots.rejectedSources;
  if (rejected.isEmpty) return;
  ctx.detail['rejectedSources'] = <String, String>{
    for (final MapEntry<int, String> e in rejected.entries) '${e.key}': e.value,
  };
}

/// 一个值按形态 [shape] 改写后的文本（迁移方向）。JSON 解不开时抛 [FormatException]。
String d2RewriteValue(
  PathValueShape shape,
  String value,
  StoredPathMapper mapper,
) => shape.rewrite(value, StoringPathElements(mapper.classify));

final class _ColumnCounts {
  int distinctRewritten = 0;
  int rowsRewritten = 0;
  int external = 0;
  int emptiedToNull = 0;
  int emptyRowsDeleted = 0;
  int undecodable = 0;
  int collisionRowsMerged = 0;

  Map<String, int> toJson() => <String, int>{
    'distinctRewritten': distinctRewritten,
    'rowsRewritten': rowsRewritten,
    'external': external,
    'emptiedToNull': emptiedToNull,
    'emptyRowsDeleted': emptyRowsDeleted,
    'undecodable': undecodable,
    'collisionRowsMerged': collisionRowsMerged,
  };
}

/// SQL：值不是三种逻辑路径形态之一（已改写的值不再读，重入）。
String _notStoredForm(String col) => <String>[
  for (final String prefix in StoredPath.fushiPrefixes)
    "substr($col, 1, ${prefix.length}) <> '$prefix'",
].join(' AND ');

Future<_ColumnCounts> _rewriteColumn(
  V183SegmentContext ctx,
  GeneratedColumn<Object> column,
  StoredPathColumn spec,
  PathElementMapper elements,
) async {
  final FushiDatabase db = ctx.db;
  final String table = '"${column.tableName}"';
  final String col = '"${column.name}"';
  final String? filter = spec.rowFilter;
  final String andFilter = filter == null ? '' : ' AND ($filter)';
  final _ColumnCounts counts = _ColumnCounts();

  switch (spec.empty) {
    case EmptyStoredPath.toNull:
      counts.emptiedToNull = await db.customUpdate(
        "UPDATE $table SET $col = NULL WHERE $col = ''$andFilter",
        updateKind: UpdateKind.update,
      );
    case EmptyStoredPath.deleteRow:
      counts.emptyRowsDeleted = await db.customUpdate(
        "DELETE FROM $table WHERE $col = ''$andFilter",
        updateKind: UpdateKind.delete,
      );
    case EmptyStoredPath.reject:
      final QueryRow empties = await db
          .customSelect(
            "SELECT count(*) AS n FROM $table WHERE $col = ''$andFilter",
          )
          .getSingle();
      final int n = empties.read<int>('n');
      if (n > 0) {
        throw V183VerificationError(
          '$n row(s) in ${column.tableName}.${column.name} hold an empty path; '
          'the column must reference a file',
        );
      }
    case EmptyStoredPath.sentinel || EmptyStoredPath.keep:
      break;
  }

  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT DISTINCT $col AS v FROM $table '
        "WHERE $col IS NOT NULL AND $col <> '' AND ${_notStoredForm(col)}"
        '$andFilter',
      )
      .get();
  if (rows.isEmpty) return counts;

  await db.customStatement(
    'CREATE TEMP TABLE IF NOT EXISTS d2_path_map '
    '(old TEXT NOT NULL PRIMARY KEY, new TEXT NOT NULL) WITHOUT ROWID',
  );
  await db.customStatement('DELETE FROM temp.d2_path_map');
  try {
    final List<(String, String)> pending = <(String, String)>[];
    Future<void> flush() async {
      if (pending.isEmpty) return;
      await db.customStatement(
        'INSERT INTO temp.d2_path_map (old, new) VALUES '
        '${List<String>.filled(pending.length, '(?, ?)').join(', ')}',
        <Object?>[
          for (final (String old, String next) in pending) ...<Object?>[
            old,
            next,
          ],
        ],
      );
      ctx.checkpoint(
        '${column.tableName}.${column.name}@${counts.distinctRewritten}',
      );
      pending.clear();
    }

    for (final QueryRow row in rows) {
      final String value = row.read<String>('v');
      final String next;
      try {
        next = spec.shape.rewrite(value, elements);
      } on FormatException {
        counts.undecodable++;
        continue;
      }
      if (next == value) continue;
      pending.add((value, next));
      counts.distinctRewritten++;
      if (next.startsWith(StoredPath.externalPrefix)) counts.external++;
      if (pending.length >= kD2BatchSize) await flush();
    }
    await flush();
    if (counts.distinctRewritten == 0) return counts;

    if (spec.unique case final UniquePathKey unique) {
      counts.collisionRowsMerged = await _mergeCollisions(
        db,
        table: table,
        col: col,
        unique: unique,
        andFilter: andFilter,
      );
    }
    counts.rowsRewritten = await db.customUpdate(
      'UPDATE $table SET $col = '
      '(SELECT m.new FROM temp.d2_path_map AS m WHERE m.old = $table.$col) '
      'WHERE $col IN (SELECT old FROM temp.d2_path_map)$andFilter',
      updateKind: UpdateKind.update,
    );
  } finally {
    await db.customStatement('DROP TABLE IF EXISTS temp.d2_path_map');
  }
  return counts;
}

/// 改写前删掉撞键的行（[UniquePathKey]）：按「路径列以外的唯一键列 + 改写后的值」分组，
/// 每组按 [UniquePathKey.keepOrder] 留第一行。返回删掉的行数。映射表 `temp.d2_path_map`
/// 已写好。
Future<int> _mergeCollisions(
  FushiDatabase db, {
  required String table,
  required String col,
  required UniquePathKey unique,
  required String andFilter,
}) async {
  final String partition = <String>[
    for (final String other in unique.otherColumns) '"$other"',
    'coalesce((SELECT m.new FROM temp.d2_path_map AS m '
        'WHERE m.old = $table.$col), $col)',
  ].join(', ');
  return db.customUpdate(
    'DELETE FROM $table WHERE rowid IN ('
    'SELECT rid FROM (SELECT rowid AS rid, row_number() OVER ('
    'PARTITION BY $partition ORDER BY ${unique.keepOrder}) AS rn '
    'FROM $table WHERE $col IS NOT NULL$andFilter) WHERE rn > 1)',
    updateKind: UpdateKind.delete,
  );
}

/// 有路径类键的两张偏好表。
enum D2PrefTable {
  /// `preferences`（按 `key` 定位一行）。
  preferences('preferences', 'key'),

  /// `profile_settings`（按 `id` 定位一行；同一键在多个 Profile 里各一行）。
  profileSettings('profile_settings', 'id');

  const D2PrefTable(this.sqlName, this.rowKey);

  /// 表名（SQL）。
  final String sqlName;

  /// 定位一行用的列。
  final String rowKey;
}

/// 改写一张偏好表里路径类键（开库上下文偏好登记表里声明了 `pathShape` 的固定键）的值。
/// 偏好值带 `PrefCodec` 标签，只改标签后的正文（[rewritePrefPathValue]）。
Future<void> rewriteD2Preferences(
  V183SegmentContext ctx,
  D2PrefTable target,
) async {
  final Map<String, PathValueShape> shapes = <String, PathValueShape>{
    for (final PrefKey<Object?> key in ctx.host.prefRegistry.pathKeys)
      key.name: key.pathShape!,
  };
  if (shapes.isEmpty) return;
  final V183PathMappers mappers = await v183PathMappers(ctx);
  _recordRejectedSources(ctx, mappers);
  final List<String> keys = shapes.keys.toList()..sort();
  final List<QueryRow> rows = await ctx.db
      .customSelect(
        'SELECT ${target.rowKey} AS k, key, value FROM ${target.sqlName} '
        'WHERE key IN (${List<String>.filled(keys.length, '?').join(', ')})',
        variables: <Variable<Object>>[
          for (final String key in keys) Variable<String>(key),
        ],
      )
      .get();
  int rewritten = 0;
  int undecodable = 0;
  for (final QueryRow row in rows) {
    final String key = row.read<String>('key');
    final String value = row.read<String>('value');
    final PathValueShape shape = shapes[key]!;
    final String next;
    try {
      next = rewritePrefPathValue(
        value,
        shape,
        StoringPathElements(mappers.forShape(shape).classify),
      );
    } on FormatException {
      undecodable++;
      continue;
    }
    if (next == value) continue;
    await ctx.db.customUpdate(
      'UPDATE ${target.sqlName} SET value = ?1 WHERE ${target.rowKey} = ?2',
      variables: <Variable<Object>>[
        Variable<String>(next),
        target == D2PrefTable.preferences
            ? Variable<String>(row.read<String>('k'))
            : Variable<int>(row.read<int>('k')),
      ],
      updateKind: UpdateKind.update,
    );
    rewritten++;
  }
  ctx.detail['rewritten'] = rewritten;
  ctx.detail['undecodable'] = undecodable;
}
