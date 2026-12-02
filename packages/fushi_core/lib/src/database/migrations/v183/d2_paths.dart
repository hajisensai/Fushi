/// v183 `d2/*` 段：库里的路径值改写成逻辑路径（第 3 批 D2-core，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「v183 改写规则」、§2.5 序 4）。
///
/// 段组 `d2/paths` 按 [kStoredPathColumns] 展开成每张表一段 `d2/<表>`，各自一个事务。
/// 换算只有一份（`StoredPathMapper`：本次开库的根表 + 本地来源根 + 旧根提示），与运行期
/// 引擎根注册表同口径。
///
/// - 按**不同值**分批（500 个一批、按值做键集分页）读、换算、按旧值写回：同一个旧值必然
///   得到同一个新值，所以「按旧值 UPDATE」对重复值、对没有 rowid 的表都对。
/// - 已是 `fushi-` 前缀的值换算结果不变（重入）；URI 原样（不写）；落不进任何根的进
///   `fushi-ext:`（无损）。
/// - 整值是路径的可空列（`bare`）上的空串改成 NULL（两者在这些列上都是「没有」，逻辑路径
///   没有空串形态）；`bareOrEmpty` 列保留空串哨兵；编码 / JSON 列的空串不动。
/// - `bare` 的 NOT NULL 列上遗留的空串原样保留并计数（`emptyOnNotNull`）：读出时转换器会
///   报 [FormatException]，由收尾守卫与 detail 暴露，不在迁移里猜一个值。
/// - JSON 形态里坏掉的值原样保留并计数（`detail_json`），不抛：一行坏 JSON 不该让整库升级
///   失败，它在改写前后都一样读不出来。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../storage/stored_path.dart';
import '../../../storage/stored_path_mapper.dart';
import '../../database.dart';
import '../../stored_path_inventory.dart';
import 'segment.dart';

/// 每批处理的不同值个数（设计 §2.6）。
const int kD2BatchSize = 500;

/// `d2/paths` 段组的展开：每张有路径列的表一段 `d2/<表>`。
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
  ];
}

/// 本次开库的换算器：根表（开库上下文惰性解析）+ 本地来源根（库里的 `media_sources`）+
/// 旧根提示。
Future<StoredPathMapper> v183PathMapper(V183SegmentContext ctx) async {
  final List<MediaSourceRow> sources = await ctx.db
      .select(ctx.db.mediaSources)
      .get();
  return StoredPathMapper(
    roots: await ctx.host.resolveRoots(),
    sources: localMediaSourceRoots(sources),
    legacyHints: ctx.host.legacyHints,
  );
}

/// 改写一张表上的 [columns]（都属于同一张表）。
Future<void> rewriteD2Table(
  V183SegmentContext ctx,
  List<StoredPathColumn> columns,
) async {
  final StoredPathMapper mapper = await v183PathMapper(ctx);
  for (final StoredPathColumn spec in columns) {
    final GeneratedColumn<Object> column = spec.of(ctx.db);
    final _ColumnCounts counts = await _rewriteColumn(
      ctx,
      column,
      spec,
      (String value) => d2RewriteValue(spec.shape, value, mapper),
    );
    ctx.detail[column.name] = counts.toJson();
  }
}

/// 一个值按形态 [shape] 改写后的文本；不需要改时返回原值（调用方按「是否相同」决定写不写）。
/// JSON 解不开时抛 [FormatException]（调用方计数、原样保留）。
String d2RewriteValue(
  StoredPathShape shape,
  String value,
  StoredPathMapper mapper,
) {
  String path(String raw) => raw.isEmpty ? raw : mapper.classify(raw).encode();
  switch (shape) {
    case StoredPathShape.bare:
    case StoredPathShape.bareOrEmpty:
      return path(value);
    case StoredPathShape.subtitleSource:
      if (value == _kSubtitleOff || value.startsWith(_kSubtitleEmbedded)) {
        return value;
      }
      return path(value);
    case StoredPathShape.jsonStringList:
      final Object? decoded = jsonDecode(value);
      if (decoded is! List) {
        throw FormatException('not a JSON array', value);
      }
      return jsonEncode(<Object?>[
        for (final Object? e in decoded) e is String ? path(e) : e,
      ]);
    case StoredPathShape.playlistJson:
      final Object? decoded = jsonDecode(value);
      if (decoded is! List) {
        throw FormatException('not a JSON array', value);
      }
      return jsonEncode(<Object?>[
        for (final Object? e in decoded)
          if (e is Map && e['path'] is String)
            <String, Object?>{
              ...e.cast<String, Object?>(),
              'path': path(e['path'] as String),
            }
          else
            e,
      ]);
  }
}

/// `video_books.subtitle_source` 四态编码的两个哨兵（与 fushi_engine
/// `SubtitleSource.offSentinel` / `embeddedPrefix` 同值，冻结的持久化格式）。
const String _kSubtitleOff = 'off:';
const String _kSubtitleEmbedded = 'embedded:';

final class _ColumnCounts {
  int rewritten = 0;
  int external = 0;
  int emptiedToNull = 0;
  int undecodable = 0;
  int emptyOnNotNull = 0;

  Map<String, int> toJson() => <String, int>{
    'rewritten': rewritten,
    'external': external,
    'emptiedToNull': emptiedToNull,
    'undecodable': undecodable,
    'emptyOnNotNull': emptyOnNotNull,
  };
}

Future<_ColumnCounts> _rewriteColumn(
  V183SegmentContext ctx,
  GeneratedColumn<Object> column,
  StoredPathColumn spec,
  String Function(String value) rewrite,
) async {
  final FushiDatabase db = ctx.db;
  final String table = '"${column.tableName}"';
  final String col = '"${column.name}"';
  final _ColumnCounts counts = _ColumnCounts();

  // 只对整值是路径的可空列：编码 / JSON 列上空串与 NULL 的区别归各自的读者，不动。
  if (column.$nullable && spec.shape == StoredPathShape.bare) {
    counts.emptiedToNull = await db.customUpdate(
      'UPDATE $table SET $col = NULL WHERE $col = \'\'',
      updateKind: UpdateKind.update,
    );
  }

  if (!column.$nullable && spec.shape == StoredPathShape.bare) {
    final QueryRow empties = await db
        .customSelect("SELECT count(*) AS n FROM $table WHERE $col = ''")
        .getSingle();
    counts.emptyOnNotNull = empties.read<int>('n');
  }

  final String verb = spec.uniqueKey ? 'UPDATE OR REPLACE' : 'UPDATE';
  String? after;
  while (true) {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT DISTINCT $col AS v FROM $table '
          "WHERE $col IS NOT NULL AND $col <> '' "
          "AND substr($col, 1, 6) <> 'fushi-' "
          '${after == null ? '' : 'AND $col > ?1 '}'
          'ORDER BY $col LIMIT $kD2BatchSize',
          variables: <Variable<Object>>[
            if (after != null) Variable<String>(after),
          ],
        )
        .get();
    if (rows.isEmpty) break;
    for (final QueryRow row in rows) {
      final String value = row.read<String>('v');
      final String next;
      try {
        next = rewrite(value);
      } on FormatException {
        counts.undecodable++;
        continue;
      }
      if (next == value) continue;
      await db.customUpdate(
        '$verb $table SET $col = ?1 WHERE $col = ?2',
        variables: <Variable<Object>>[
          Variable<String>(next),
          Variable<String>(value),
        ],
        updateKind: UpdateKind.update,
      );
      counts.rewritten++;
      if (next.startsWith(StoredPath.externalPrefix)) counts.external++;
    }
    after = rows.last.read<String>('v');
    ctx.checkpoint('${column.tableName}.${column.name}@$after');
    if (rows.length < kD2BatchSize) break;
  }
  return counts;
}
