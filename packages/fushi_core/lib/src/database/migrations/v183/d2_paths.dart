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
/// - 空串按列声明（[EmptyStoredPath]）：可空列改 NULL、哨兵列保留、缓存 / 索引行与指不到文件
///   的曲目行删除。没有「出现空串就拒绝升级」的处置：库里合法的空串（仅元数据游戏、播放列表
///   书）一旦被拒，升级永远失败、用户没有恢复入口。
/// - JSON 形态里坏掉的值原样保留并计数（`detail_json`），不抛：一行坏 JSON 不该让整库升级
///   失败，它在改写前后都一样读不出来。
/// - 本地来源根不是绝对路径的来源不当根用（计入 `detail_json` 的 `rejectedSources`）：一条
///   坏来源不能让整次升级失败，它下面的文件落 `fushi-ext:`（无损）。
library;

import 'package:drift/drift.dart';

import '../../../storage/stored_path.dart';
import '../../../storage/stored_path_mapper.dart';
import '../../../storage/stored_path_shape.dart';
import '../../database.dart';
import '../../database_host_context.dart';
import '../../stored_path_inventory.dart';
import '../../stored_path_rewrite.dart';
import '../../stored_path_roots.dart';
import 'retired_pref_families.dart' show kV182SandboxLedgerPrefKeys;
import 'segment.dart';

/// 每批写进映射表的值个数（设计 §2.6）。
const int kD2BatchSize = kStoredPathRewriteBatchSize;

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
          rewriteD2Preferences(segment, PathPrefTable.preferences),
      owner: 'D2-core',
    ),
    DbSegment(
      kD2ProfileSettingsSegmentId,
      (V183SegmentContext segment) =>
          rewriteD2Preferences(segment, PathPrefTable.profileSettings),
      owner: 'D2-core',
    ),
    // 最后一段：前面各段都靠台账认旧根（[v183PathMappers]），它们全部提交后台账才能删。
    const DbSegment(
      kD2LegacyRootLedgerSegmentId,
      dropV182SandboxLedger,
      owner: 'D2-app',
    ),
  ];
}

/// `d2/legacy_root_ledger` 段 id。
const String kD2LegacyRootLedgerSegmentId = 'd2/legacy_root_ledger';

/// 删掉 v182 的沙盒重定位台账（[kV182SandboxLedgerPrefKeys]）。
///
/// 台账记的是上次启动时的 documents / support 根，v182 每次启动按它把全库绝对路径重基
/// 到当前根。库里存逻辑路径之后根换位置只需重新登记根，不再有重基，台账唯一的用处是
/// 本次升级认旧根（`d2/*` 各段经 [LegacyRootHints.withDatabaseLedger] 现读），所以放在
/// `d2/paths` 组的最后一段删：前面的段都已提交。两张偏好表都删（`profile_settings` 里不
/// 该有，有也是旧版误收的设备本地值）。
Future<void> dropV182SandboxLedger(V183SegmentContext ctx) async {
  final String keys = kV182SandboxLedgerPrefKeys
      .map((String k) => "'$k'")
      .join(', ');
  int dropped = 0;
  for (final PathPrefTable table in PathPrefTable.values) {
    dropped += await ctx.db.customUpdate(
      'DELETE FROM ${table.sqlName} WHERE key IN ($keys)',
      updates: <TableInfo<Table, Object?>>{},
    );
  }
  ctx.detail['dropped'] = dropped;
}

/// 本次开库的两个换算器：路径值用的（[paths]）与根定义值用的（[rootDefinitions]，不含
/// `downloads` 根）。
final class V183PathMappers {
  V183PathMappers._(
    this.paths,
    this.rootDefinitions,
    this.databaseRoots,
    this.relocations,
  );

  /// 路径值的换算器。
  final StoredPathMapper paths;

  /// 根定义值（下载根偏好与历史）的换算器。
  final StoredPathMapper rootDefinitions;

  /// 库里定义的根（含被拒的来源根，写诊断）。
  final DatabaseDefinedRoots databaseRoots;

  /// 段内就指到新落点的 v182 顶层文件（开库上下文的 [DatabaseHostContext.v182Relocations]：
  /// 只有备份包内库带，本机库为空、由宿主步骤改值）。
  final List<V182TopLevelRelocation> relocations;

  /// [shape] 对应的换算器。
  StoredPathMapper forShape(PathValueShape shape) =>
      shape is RootDefinitionShape ? rootDefinitions : paths;

  /// 迁移方向的元素换算：[shape] 对应的换算器判根，再按 [relocations] 指到 v183 布局里的
  /// 新落点（根定义值不是文件，不搬）。
  PathElementMapper storing(PathValueShape shape) {
    final StoredPathMapper mapper = forShape(shape);
    if (shape is RootDefinitionShape || relocations.isEmpty) {
      return StoringPathElements(mapper.classify);
    }
    return StoringPathElements(
      (String value) => V182TopLevelRelocation.relocateAll(
        relocations,
        mapper.classify(value),
      ),
    );
  }
}

/// 本次开库的换算器：根表（开库上下文惰性解析）+ 库里定义的根（来源表、下载根偏好）+
/// 旧根提示。
Future<V183PathMappers> v183PathMappers(V183SegmentContext ctx) async {
  final StorageRootTable roots = await ctx.host.resolveRoots();
  final DatabaseDefinedRoots databaseRoots = await readDatabaseDefinedRoots(
    ctx.db,
  );
  final LegacyRootHints legacyHints = await _legacyHintsOf(ctx, roots);
  return V183PathMappers._(
    buildStoredPathMapper(roots, databaseRoots, legacyHints: legacyHints),
    rootDefinitionMapper(roots, databaseRoots, legacyHints: legacyHints),
    databaseRoots,
    ctx.host.v182Relocations,
  );
}

/// 开库上下文的旧根提示，加上被迁移的库自己记的旧根（沙盒重定位台账，设计 §3.1 改写规则
/// 第 4 步）：开库时根已漂移的安装（v183 先于启动期对账跑），台账里的旧根下的值照样落到
/// 对应的根，不落成 `fushi-ext:`。
Future<LegacyRootHints> _legacyHintsOf(
  V183SegmentContext ctx,
  StorageRootTable roots,
) async {
  final LegacyRootHints hints = ctx.host.legacyHints;
  if (hints.ledgerPrefKeys.isEmpty) return hints;
  return hints.withDatabaseLedger(<String, String?>{
    for (final String key in hints.ledgerPrefKeys.keys)
      key: await ctx.db.getPref(key),
  }, roots);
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
    final StoredPathColumnCounts counts = await _rewriteColumn(
      ctx,
      column,
      spec,
      mappers.storing(spec.shape),
    );
    ctx.detail[column.name] = counts.toJson();
  }
  // 派生列：`music_tracks.path_key` 从 v182 的「本机绝对路径规范形」换成逻辑路径的比较键
  // （BUG-5806，与根表无关），同一段里按改写后的 `path` 重算整表。
  if (columns.any(
    (StoredPathColumn spec) =>
        identical(spec.of(ctx.db), ctx.db.musicTracks.path),
  )) {
    ctx.detail['pathKeysRecomputed'] = await refreshMusicTrackPathKeys(ctx.db);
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

/// SQL：值不是三种逻辑路径形态之一（已改写的值不再读，重入）。
String _notStoredForm(String col) => <String>[
  for (final String prefix in StoredPath.fushiPrefixes)
    "substr($col, 1, ${prefix.length}) <> '$prefix'",
].join(' AND ');

Future<StoredPathColumnCounts> _rewriteColumn(
  V183SegmentContext ctx,
  GeneratedColumn<Object> column,
  StoredPathColumn spec,
  PathElementMapper elements,
) async {
  final FushiDatabase db = ctx.db;
  final (:String table, :String col, :String andFilter) = storedPathColumnSql(
    db,
    spec,
  );
  final StoredPathColumnCounts counts = StoredPathColumnCounts();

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
    case EmptyStoredPath.sentinel || EmptyStoredPath.keep:
      break;
  }

  await rewriteStoredPathColumn(
    db,
    spec,
    where: _notStoredForm(col),
    elements: elements,
    counts: counts,
    checkpoint: ctx.checkpoint,
  );
  return counts;
}

/// 改写一张偏好表里路径类键（开库上下文偏好登记表里声明了 `pathShape` 的固定键）的值。
/// 偏好值带 `PrefCodec` 标签，只改标签后的正文（[rewritePrefPathValue]）。
Future<void> rewriteD2Preferences(
  V183SegmentContext ctx,
  PathPrefTable target,
) async {
  final Map<String, PathValueShape> shapes = pathPrefShapesOf(
    ctx.host.prefRegistry,
  );
  if (shapes.isEmpty) return;
  final V183PathMappers mappers = await v183PathMappers(ctx);
  _recordRejectedSources(ctx, mappers);
  final ({int rewritten, int undecodable}) result = await rewritePathPrefRows(
    ctx.db,
    target,
    shapes,
    elementsFor: mappers.storing,
    live: false,
  );
  ctx.detail['rewritten'] = result.rewritten;
  ctx.detail['undecodable'] = result.undecodable;
}
