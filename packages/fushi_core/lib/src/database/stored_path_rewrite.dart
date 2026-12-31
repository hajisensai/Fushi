/// 按路径列清单（[storedPathColumnsAt]）与路径类偏好键改写库里路径值的**唯一实现**（第 3 批
/// D2-core）。两个调用方共用它：
///
/// - v183 `d2/*` 段：裸绝对路径 → 逻辑路径（`migrations/v183/d2_paths.dart`）；
/// - 运行期删来源：`fushi-src://<被删来源>/…` → 按去掉这条来源后的根重新判根
///   （[rehomeStoredPathsOfSource]，`FushiDatabase.deleteMediaSource` 的同一事务里）；
/// - 运行期换根（数据根迁移、换下载根、散书合并）：调用方给一个 `StoredPath → StoredPath`
///   的换算（[rewriteAllStoredPaths]）。
///
/// 列改写是集合 SQL（设计 §2.6）：一次读出这一列满足条件的**不同**值，在 Dart 里按形态换算，
/// 有变化的「旧值 → 新值」按批写进带主键的临时映射表，唯一约束里的列先按清单声明的留行顺序
/// 并掉撞键的行，最后一条 `UPDATE` 改完整列。
library;

import 'package:drift/drift.dart';

import '../prefs/pref_key.dart';
import '../storage/managed_area.dart';
import '../storage/root_registry.dart';
import '../storage/stored_path.dart';
import '../storage/stored_path_mapper.dart';
import '../storage/stored_path_shape.dart';
import 'database.dart';
import 'database_sql_keys.dart' show sqlKeyRows, sqlKeyParameter;
import 'database_host_context.dart';
import 'db_schema_version.dart';
import 'managed_file_ledger.dart' show ManagedFileKey, provenAudiobookUnit;
import 'migrations/v183/managed_file_triggers.dart' show kAudiobookPersistArea;
import 'stored_path_inventory.dart';
import 'stored_path_roots.dart';

/// 每批写进映射表的值个数（设计 §2.6）。
const int kStoredPathRewriteBatchSize = 500;

/// 一列改写的计数（v183 写进段账本 `detail_json`）。
final class StoredPathColumnCounts {
  /// 改了的不同值个数。
  int distinctRewritten = 0;

  /// 改了的行数。
  int rowsRewritten = 0;

  /// 新值是 `fushi-ext:` 的不同值个数。
  int external = 0;

  /// 空串改成 NULL 的行数（v183）。
  int emptiedToNull = 0;

  /// 空串行删掉的行数（v183）。
  int emptyRowsDeleted = 0;

  /// 按形态解不开、原样保留的不同值个数。
  int undecodable = 0;

  /// 撞键并掉的行数（[UniquePathKey]）。
  int collisionRowsMerged = 0;

  /// 账本形态。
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

/// [spec] 这一列的 SQL 表名 / 列名（带引号）与行条件（`AND (...)`，没有时空串）。
({String table, String col, String andFilter}) storedPathColumnSql(
  FushiDatabase db,
  StoredPathColumn spec,
) {
  final GeneratedColumn<Object> column = spec.of(db);
  final String? filter = spec.rowFilter;
  return (
    table: '"${column.tableName}"',
    col: '"${column.name}"',
    andFilter: filter == null ? '' : ' AND ($filter)',
  );
}

/// 改写 [spec] 这一列里满足 [where]（SQL 条件，引用列名用 `storedPathColumnSql` 的 `col`）的
/// 非空值：每个值按列的形态经 [elements] 换算。[counts] 累计计数（不处理空串，那是 v183 的
/// 事）；[checkpoint] 每写完一批映射调一次（故障注入用）。
Future<void> rewriteStoredPathColumn(
  FushiDatabase db,
  StoredPathColumn spec, {
  required String where,
  required PathElementMapper elements,
  required StoredPathColumnCounts counts,
  void Function(String label)? checkpoint,
}) async {
  final GeneratedColumn<Object> column = spec.of(db);
  final (:String table, :String col, :String andFilter) = storedPathColumnSql(
    db,
    spec,
  );
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT DISTINCT $col AS v FROM $table '
        "WHERE $col IS NOT NULL AND $col <> '' AND ($where)$andFilter",
      )
      .get();
  if (rows.isEmpty) return;

  await db.customStatement(
    'CREATE TEMP TABLE IF NOT EXISTS stored_path_map '
    '(old TEXT NOT NULL PRIMARY KEY, new TEXT NOT NULL) WITHOUT ROWID',
  );
  await db.customStatement('DELETE FROM temp.stored_path_map');
  try {
    final List<(String, String)> pending = <(String, String)>[];
    int written = 0;
    Future<void> flush() async {
      if (pending.isEmpty) return;
      await db.customStatement(
        'INSERT INTO temp.stored_path_map (old, new) VALUES '
        '${List<String>.filled(pending.length, '(?, ?)').join(', ')}',
        <Object?>[
          for (final (String old, String next) in pending) ...<Object?>[
            old,
            next,
          ],
        ],
      );
      written += pending.length;
      checkpoint?.call('${column.tableName}.${column.name}@$written');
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
      if (pending.length >= kStoredPathRewriteBatchSize) await flush();
    }
    await flush();
    if (written == 0) return;

    if (spec.unique case final UniquePathKey unique) {
      counts.collisionRowsMerged += await mergeStoredPathCollisions(
        db,
        spec,
        unique,
      );
    }
    counts.rowsRewritten += await db.customUpdate(
      'UPDATE $table SET $col = '
      '(SELECT m.new FROM temp.stored_path_map AS m WHERE m.old = $table.$col) '
      'WHERE $col IN (SELECT old FROM temp.stored_path_map)$andFilter',
      updateKind: UpdateKind.update,
    );
    // 运行期改写（删来源）要让这张表上的 stream 查询重读；事务里的通知随提交发出。
    db.notifyUpdates(<TableUpdate>{
      TableUpdate(column.tableName, kind: UpdateKind.update),
    });
  } finally {
    await db.customStatement('DROP TABLE IF EXISTS temp.stored_path_map');
  }
}

/// 改写前删掉撞键的行（[unique]）：按「路径列以外的唯一键列 + 改写后的值」分组，每组按
/// [UniquePathKey.keepOrder] 留第一行。返回删掉的行数。映射表 `temp.stored_path_map` 须已
/// 建好（空表也行：结构守卫就在空映射上跑这条 SQL，列名写错即红）。
Future<int> mergeStoredPathCollisions(
  FushiDatabase db,
  StoredPathColumn spec,
  UniquePathKey unique,
) {
  final (:String table, :String col, :String andFilter) = storedPathColumnSql(
    db,
    spec,
  );
  final String partition = <String>[
    for (final String other in unique.otherColumns) '"$other"',
    'coalesce((SELECT m.new FROM temp.stored_path_map AS m '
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
enum PathPrefTable {
  /// `preferences`（按 `key` 定位一行）。
  preferences('preferences', 'key'),

  /// `profile_settings`（按 `id` 定位一行；同一键在多个 Profile 里各一行）。
  profileSettings('profile_settings', 'id');

  const PathPrefTable(this.sqlName, this.rowKey);

  /// 表名（SQL）。
  final String sqlName;

  /// 定位一行用的列。
  final String rowKey;
}

/// [registry] 里声明了 `pathShape` 的键 → 形态。
Map<String, PathValueShape> pathPrefShapesOf(PrefKeyRegistry registry) =>
    <String, PathValueShape>{
      for (final PrefKey<Object?> key in registry.pathKeys)
        key.name: key.pathShape!,
    };

/// 改写 [target] 里路径类键（[shapes]）的值：偏好值带 `PrefCodec` 标签，只改标签后的正文
/// （[rewritePrefPathValue]），按形态取 [elementsFor] 的换算。[valueContains] 非 null 时只
/// 读值里含这段文本的行。[live] 为 true（运行期）时 `preferences` 的改动经
/// [FushiDatabase.putPrefRowUnstamped] 落库（进本连接偏好缓存的提交报告、按键类别抬水位、
/// 不动 LWW 戳）；v183 段在开库前跑，没有缓存可报告，直接改行。返回（改了的行数, 解不开的行数）。
Future<({int rewritten, int undecodable})> rewritePathPrefRows(
  FushiDatabase db,
  PathPrefTable target,
  Map<String, PathValueShape> shapes, {
  required PathElementMapper Function(PathValueShape shape) elementsFor,
  required bool live,
  String? valueContains,
}) async {
  if (shapes.isEmpty) return (rewritten: 0, undecodable: 0);
  final List<String> keys = shapes.keys.toList()..sort();
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT ${target.rowKey} AS k, key, value FROM ${target.sqlName} '
        'WHERE key IN ($sqlKeyRows)'
        '${valueContains == null ? '' : ' AND instr(value, ?) > 0'}',
        variables: <Variable<Object>>[
          sqlKeyParameter(keys),
          if (valueContains != null) Variable<String>(valueContains),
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
      next = rewritePrefPathValue(value, shape, elementsFor(shape));
    } on FormatException {
      undecodable++;
      continue;
    }
    if (next == value) continue;
    if (live && target == PathPrefTable.preferences) {
      // 只换了路径的写法、不是用户的写入：不动 LWW 戳；进本连接偏好缓存的提交报告。
      await db.putPrefRowUnstamped(key, next);
    } else {
      await db.customUpdate(
        'UPDATE ${target.sqlName} SET value = ?1 WHERE ${target.rowKey} = ?2',
        variables: <Variable<Object>>[
          Variable<String>(next),
          target == PathPrefTable.preferences
              ? Variable<String>(row.read<String>('k'))
              : Variable<int>(row.read<int>('k')),
        ],
        updateKind: UpdateKind.update,
      );
      if (live) {
        db.notifyUpdates(<TableUpdate>{
          TableUpdate(target.sqlName, kind: UpdateKind.update),
        });
      }
    }
    rewritten++;
  }
  return (rewritten: rewritten, undecodable: undecodable);
}

/// [rewritePathPrefRows] 依次套到两张偏好表（[PathPrefTable.values]），两项计数各自相加。
/// 宿主步骤把两项都记进账本的 `detail_json`（设计 §2.2）：解不开的行不改、不报错，只有计数
/// 留下诊断。
Future<({int rewritten, int undecodable})> rewritePathPrefTables(
  FushiDatabase db,
  Map<String, PathValueShape> shapes, {
  required PathElementMapper Function(PathValueShape shape) elementsFor,
  required bool live,
  String? valueContains,
}) async {
  int rewritten = 0;
  int undecodable = 0;
  for (final PathPrefTable table in PathPrefTable.values) {
    final ({int rewritten, int undecodable}) result = await rewritePathPrefRows(
      db,
      table,
      shapes,
      elementsFor: elementsFor,
      live: live,
      valueContains: valueContains,
    );
    rewritten += result.rewritten;
    undecodable += result.undecodable;
  }
  return (rewritten: rewritten, undecodable: undecodable);
}

/// 把一行**裸 SQL 形态**的表行（列名 → 值，例如撤销快照整行抓下、之后整行插回的行）里
/// 清单登记的路径列换成库内形态，供裸 SQL 写回前调用。
///
/// 裸 SQL 写口不经列转换器：快照若抓于 v183 之前（值是本机绝对路径），原样写回就把绝对路径
/// 写进了路径列。这里按清单的形态换算——已是库内形态的值不变（换算幂等），绝对路径换成逻辑
/// 路径；[EmptyStoredPath.toNull] 列的空串写成 NULL（与 v183 同口径）。带行条件
/// （[StoredPathColumn.rowFilter]）的列在 SQL 外判不了，遇到直接抛 [ArgumentError]。
Map<String, Object?> storeRawPathColumns(
  FushiDatabase db,
  String table,
  Map<String, Object?> row,
) {
  final Map<String, Object?> out = <String, Object?>{...row};
  for (final StoredPathColumn spec in storedPathColumnsAt(
    kFushiDbSchemaVersion,
  )) {
    final GeneratedColumn<Object> column = spec.of(db);
    if (column.tableName != table || !out.containsKey(column.name)) continue;
    final Object? value = out[column.name];
    if (value is! String) continue;
    if (spec.rowFilter != null) {
      throw ArgumentError.value(
        table,
        'table',
        '${column.name} is a path only under a row filter; a raw row cannot '
            'be classified outside SQL',
      );
    }
    if (value.isEmpty) {
      if (spec.empty == EmptyStoredPath.toNull) out[column.name] = null;
      continue;
    }
    out[column.name] = storePathValue(spec.shape, value);
  }
  return out;
}

/// 删来源 [source] 前，把库里每一处 `fushi-src://<source.id>/…`（路径列清单的整值列与
/// JSON 形态列、两张偏好表里的路径类键）先解析成本机绝对路径，再按**去掉这条来源后**的根
/// 重新判根：交给仍覆盖它的来源、受管根，或落 `fushi-ext:`（无损）。必须在删来源的同一
/// 事务里、来源行还在时调。
///
/// 为什么要做：来源删掉后条目按设计保留（FK `onDelete: setNull`），文件也还在原处；而同一
/// 文件夹登记成多条来源时换算器取 id 小的那条，所以引用这条来源的不只是它自己名下的行。
/// 不改写，这些行（视频 / 书 / 曲目、sidecar、合集封面、字幕、播放列表、偏好……）就解析
/// 不了——v182 存绝对路径时删来源照常能用，这是回归。返回改了的值个数（诊断）。
///
/// [hostRoots] 是 [db] 所在宿主的受管根，缺省取本进程登记的（[RootRegistry.hostRoots]）；
/// 在库副本上删来源（备份导出裁剪）时传那次操作的根表。
Future<int> rehomeStoredPathsOfSource(
  FushiDatabase db,
  MediaSourceRow source, {
  StorageRootTable? hostRoots,
}) async {
  final String prefix = '${StoredPath.sourcePrefix}${source.id}/';
  final DatabaseDefinedRoots defined = await readDatabaseDefinedRoots(db);
  if (!defined.sources.containsKey(source.id)) return 0;
  final _RehomeMappers mappers = _RehomeMappers(
    defined,
    source.id,
    hostRoots ?? rootRegistry.hostRoots,
  );
  final _RehomingElements paths = _RehomingElements(
    prefix,
    mappers.withSource,
    () => mappers.withoutSource,
  );
  final _RehomingElements rootDefinitions = _RehomingElements(
    prefix,
    mappers.withSource,
    () => mappers.rootDefinitionsWithoutSource,
  );
  PathElementMapper elementsFor(PathValueShape shape) =>
      shape is RootDefinitionShape ? rootDefinitions : paths;

  final StoredPathColumnCounts counts = StoredPathColumnCounts();
  for (final StoredPathColumn spec in storedPathColumnsAt(
    kFushiDbSchemaVersion,
  )) {
    final String col = storedPathColumnSql(db, spec).col;
    await rewriteStoredPathColumn(
      db,
      spec,
      where: "instr($col, '$prefix') > 0",
      elements: elementsFor(spec.shape),
      counts: counts,
    );
  }
  int total = counts.distinctRewritten;
  final Map<String, PathValueShape> shapes = pathPrefShapesOf(db.prefRegistry);
  total += (await rewritePathPrefTables(
    db,
    shapes,
    elementsFor: elementsFor,
    live: true,
    valueContains: prefix,
  )).rewritten;
  await refreshMusicTrackPathKeys(db);
  return total;
}

/// 登记来源 [sourceId] 后（同一事务里、来源行已插入），把库里本机上落在它根下、此前判给
/// 别处的值（`fushi-ext:`、包住它的受管根或更短的来源根）改判成 `fushi-src://<sourceId>/…`，
/// 与换算器给新写入的判法一致。[rehomeStoredPathsOfSource] 的对称。
///
/// 为什么要做：库里的身份比较按逻辑路径（曲目 `path_key`、视频 / 书按路径认旧行）。来源删掉
/// 时它名下的值落到 `fushi-ext:`；同一文件夹再登记成来源后，扫描器按新来源写
/// `fushi-src://<新 id>/…`，不收编旧值就认不回旧行、发新身份（歌单 / 进度 / 绑定全部脱钩）。
/// 解析不了的值（来源已删、宿主没有该根）与 URI 不动；受管区域里的文件（书目录、复制进库的
/// 有声书……）是 Fushi 自己的，也不动。有声书区域里只有能证明是 Fushi 放的不动
/// （[provenAudiobookUnit]），用户自己放在那里的照常归来源。返回改了的值个数（诊断）。
Future<int> adoptStoredPathsIntoSource(FushiDatabase db, int sourceId) async {
  final DatabaseDefinedRoots defined = await readDatabaseDefinedRoots(db);
  if (!defined.sources.containsKey(sourceId)) return 0;
  final _RehomeMappers mappers = _RehomeMappers(
    defined,
    sourceId,
    rootRegistry.hostRoots,
  );
  final ManagedAreaTable managedAreas = rootRegistry.hostRoots.managedAreas;
  final _AdoptingElements paths = _AdoptingElements(
    sourceId,
    managedAreas,
    () => mappers.withoutSource,
    () => mappers.withSource,
  );
  final _AdoptingElements rootDefinitions = _AdoptingElements(
    sourceId,
    managedAreas,
    () => mappers.rootDefinitionsWithoutSource,
    () => mappers.rootDefinitionsWithSource,
  );
  PathElementMapper elementsFor(PathValueShape shape) =>
      shape is RootDefinitionShape ? rootDefinitions : paths;

  final StoredPathColumnCounts counts = StoredPathColumnCounts();
  for (final StoredPathColumn spec in storedPathColumnsAt(
    kFushiDbSchemaVersion,
  )) {
    final String col = storedPathColumnSql(db, spec).col;
    await rewriteStoredPathColumn(
      db,
      spec,
      where:
          "instr($col, '${StoredPath.externalPrefix}') > 0 OR "
          "instr($col, '${StoredPath.rootPrefix}') > 0 OR "
          "instr($col, '${StoredPath.sourcePrefix}') > 0",
      elements: elementsFor(spec.shape),
      counts: counts,
    );
  }
  int total = counts.distinctRewritten;
  final Map<String, PathValueShape> shapes = pathPrefShapesOf(db.prefRegistry);
  total += (await rewritePathPrefTables(
    db,
    shapes,
    elementsFor: elementsFor,
    live: true,
  )).rewritten;
  await refreshMusicTrackPathKeys(db);
  return total;
}

/// 把库里每一处根外路径（`fushi-ext:`）收成规范形（[canonicalExternalPath]，v187 段 3，
/// BUG-5878）：路径列清单的每一列（整值与编码 / JSON 形态列）与两张偏好表里的路径类键。
///
/// 规范形就是 [ExternalPath] 的构造不变式，[StoredPath.parse] 读旧写法时已经收好，所以元素
/// 换算是恒等（[MappingStoredPathElements] 先 parse 再 encode）；只读含 `fushi-ext:` 的值。
/// 幂等：规范形再收一次不变，已改写的值不进映射表。
///
/// 撞键：两种写法收成同一个值时——
/// - 唯一约束里的列（[UniquePathKey]，都是按路径键控的缓存 / 所有权记录，外加 `music_videos`
///   的 MV 绑定）按清单声明的留行顺序每组留一行（与 v183 同一套规则，`collisionRowsMerged`
///   计数），被并掉的是同一个文件的重复缓存 / 记录；
/// - 其余列（`video_books.video_path` 等）没有唯一约束，两行都留、什么都不删：它们是两条各自
///   带进度 / 字幕 / 卡片的条目，按路径认身份时取表序第一条（与 v187 前整表读 + 归一比对
///   「表序第一条」同一口径），用户数据一条不丢。
///
/// 须在调用方的事务里调（迁移台阶里）。返回列改写计数与偏好改了的行数。
Future<({StoredPathColumnCounts columns, int preferences})>
canonicalizeExternalStoredPaths(
  FushiDatabase db, {
  required int schemaVersion,
}) async {
  const PathElementMapper elements = MappingStoredPathElements(_identity);
  final StoredPathColumnCounts counts = StoredPathColumnCounts();
  for (final StoredPathColumn spec in storedPathColumnsAt(schemaVersion)) {
    final String col = storedPathColumnSql(db, spec).col;
    await rewriteStoredPathColumn(
      db,
      spec,
      where: "instr($col, '${StoredPath.externalPrefix}') > 0",
      elements: elements,
      counts: counts,
    );
  }
  await refreshMusicTrackPathKeys(db);
  final Map<String, PathValueShape> shapes = pathPrefShapesOf(db.prefRegistry);
  final int preferences = (await rewritePathPrefTables(
    db,
    shapes,
    elementsFor: (PathValueShape _) => elements,
    live: true,
    valueContains: StoredPath.externalPrefix,
  )).rewritten;
  return (columns: counts, preferences: preferences);
}

StoredPath _identity(StoredPath path) => path;

/// 按 [map] 改写全库的库内路径值：路径列清单（[storedPathColumnsAt]）的每一列（整值与编码 /
/// JSON 形态列，唯一键撞键按清单的留行顺序并掉）、[includePreferences] 时再加两张偏好表里的
/// 路径类键。每个元素先解析成 [StoredPath] 再交给 [map]（[MappingStoredPathElements]），
/// **不经根注册表**：调用方在根表即将改变时调（数据根迁移、换下载根、散书合并），此刻登记的
/// 还是旧根，按本机路径绕一圈会把受管根值改坏。
///
/// 覆盖面由清单保证（结构守卫断言每个文本列都在清单里），不另列表。[afterColumns] 在列改写
/// 完、偏好改写前调一次（故障注入用）。须在调用方的事务里调。返回改了的不同值 + 偏好行数。
///
/// [schemaVersion] 是库此刻的结构版本：迁移台阶传自己的版本号，开好的库传
/// [kFushiDbSchemaVersion]。
///
/// 派生列跟着重算：`music_tracks.path_key` 是逻辑路径的比较键（[musicTrackStoredPathKey]，
/// 不经根注册表），列改写后同一事务里按改写后的值重算、只写有变化的行。
Future<int> rewriteAllStoredPaths(
  FushiDatabase db,
  StoredPath Function(StoredPath path) map, {
  required int schemaVersion,
  bool includePreferences = true,
  void Function()? afterColumns,
}) async {
  final PathElementMapper elements = MappingStoredPathElements(map);
  final StoredPathColumnCounts counts = StoredPathColumnCounts();
  for (final StoredPathColumn spec in storedPathColumnsAt(schemaVersion)) {
    final String col = storedPathColumnSql(db, spec).col;
    await rewriteStoredPathColumn(
      db,
      spec,
      where: "instr($col, 'fushi-') > 0",
      elements: elements,
      counts: counts,
    );
  }
  await refreshMusicTrackPathKeys(db);
  afterColumns?.call();
  int total = counts.distinctRewritten;
  if (!includePreferences) return total;
  final Map<String, PathValueShape> shapes = pathPrefShapesOf(db.prefRegistry);
  total += (await rewritePathPrefTables(
    db,
    shapes,
    elementsFor: (PathValueShape _) => elements,
    live: true,
  )).rewritten;
  return total;
}

/// 按当前 `path` 重算 `music_tracks.path_key`（[musicTrackStoredPathKey]：只看库内的逻辑
/// 路径，不经根注册表），只写有变化的行。凡改写了 `music_tracks.path` 的地方（v183
/// `d2/music_tracks` 段、换根改写、来源登记 / 删除时的改判根）都在同一事务里调它。
Future<int> refreshMusicTrackPathKeys(FushiDatabase db) async {
  final List<TypedResult> rows =
      await (db.selectOnly(db.musicTracks)..addColumns(<Expression<Object>>[
            db.musicTracks.trackUid,
            db.musicTracks.path,
            db.musicTracks.pathKey,
          ]))
          .get();
  final List<(String, String)> changed = <(String, String)>[
    for (final TypedResult row in rows)
      if (musicTrackStoredPathKey(row.readWithConverter(db.musicTracks.path)!)
          case final String key when row.read(db.musicTracks.pathKey) != key)
        (row.read(db.musicTracks.trackUid)!, key),
  ];
  for (int i = 0; i < changed.length; i += kStoredPathRewriteBatchSize) {
    final int end = (i + kStoredPathRewriteBatchSize).clamp(0, changed.length);
    await db.batch((Batch batch) {
      for (final (String uid, String key) in changed.sublist(i, end)) {
        batch.customStatement(
          'UPDATE music_tracks SET path_key = ? WHERE track_uid = ?',
          <Object?>[key, uid],
        );
      }
    });
  }
  if (changed.isNotEmpty) {
    db.notifyUpdates(<TableUpdate>{
      TableUpdate.onTable(db.musicTracks, kind: UpdateKind.update),
    });
  }
  return changed.length;
}

/// 删来源时用的两组换算器（惰性：没有值要改时不建）。
final class _RehomeMappers {
  _RehomeMappers(this._defined, this._sourceId, this._hostRoots);

  final DatabaseDefinedRoots _defined;
  final int _sourceId;
  final StorageRootTable _hostRoots;

  late final DatabaseDefinedRoots _without = DatabaseDefinedRoots(
    sources: <int, String>{
      for (final MapEntry<int, String> e in _defined.sources.entries)
        if (e.key != _sourceId) e.key: e.value,
    },
    rejectedSources: _defined.rejectedSources,
    downloadSaveRoot: _defined.downloadSaveRoot,
  );

  late final StoredPathMapper withSource = buildStoredPathMapper(
    _hostRoots,
    _defined,
  );

  late final StoredPathMapper withoutSource = buildStoredPathMapper(
    _hostRoots,
    _without,
  );

  late final StoredPathMapper rootDefinitionsWithoutSource =
      rootDefinitionMapper(_hostRoots, _without);

  late final StoredPathMapper rootDefinitionsWithSource = rootDefinitionMapper(
    _hostRoots,
    _defined,
  );
}

/// 来源 [_sourceId] 刚登记：逻辑路径值先用不含它的换算器解析成本机路径，再用含它的换算器
/// 判根；判到这条来源名下才改，其余（解析不了、URI、仍归别处）原样。
final class _AdoptingElements implements PathElementMapper {
  _AdoptingElements(
    this._sourceId,
    this._managedAreas,
    this._without,
    this._with,
  );

  final int _sourceId;
  final ManagedAreaTable _managedAreas;
  final StoredPathMapper Function() _without;
  final StoredPathMapper Function() _with;

  String _adopt(String value) {
    if (!StoredPath.isFushiForm(value)) return value;
    final StoredPath stored = StoredPath.parse(value);
    if (stored is SourcePath && stored.sourceId == _sourceId) return value;
    // Fushi 自己放进受管区域的文件不归来源：改判会释放账本引用，回收器随即把它删掉。
    if (stored is RootedPath && _isFushis(stored)) return value;
    final String? absolute = _without().tryResolve(stored);
    if (absolute == null) return value;
    final StoredPath adopted = _with().classify(absolute);
    return adopted is SourcePath && adopted.sourceId == _sourceId
        ? adopted.encode()
        : value;
  }

  bool _isFushis(RootedPath stored) {
    final ManagedArea? area = _managedAreas.areaOf(stored.root, stored.rel);
    if (area == null) return false;
    return area.id != kAudiobookPersistArea ||
        provenAudiobookUnit(area, ManagedFileKey(stored.root, stored.rel)) !=
            null;
  }

  @override
  String path(String value) => _adopt(value);

  @override
  String fileUri(String value) => _adopt(value);
}

/// 只动以 [_prefix]（`fushi-src://<被删来源>/`）开头的元素：先用含这条来源的换算器解析成
/// 绝对路径，再用不含它的换算器判根。
final class _RehomingElements implements PathElementMapper {
  _RehomingElements(this._prefix, this._with, this._without);

  final String _prefix;
  final StoredPathMapper _with;
  final StoredPathMapper Function() _without;

  String _rehome(String value) {
    if (!value.startsWith(_prefix)) return value;
    final StoredPath stored = StoredPath.parse(value);
    return _without().classify(_with.resolve(stored)).encode();
  }

  @override
  String path(String value) => _rehome(value);

  @override
  String fileUri(String value) => _rehome(value);
}
