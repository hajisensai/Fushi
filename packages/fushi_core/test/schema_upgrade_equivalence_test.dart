import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show GeneratedColumn, Index, QueryRow, Table, TableInfo, Variable;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

/// F8 守卫：从最老能升级的真实库（v75，[kMinSupportedSchemaVersion]）按生产开库路径
/// 升到当前版本后，库的形状必须与新装库**完全等价**——表、列（类型 / NOT NULL /
/// 默认值 / 主键位）、外键、索引（含唯一约束生成的自动索引）逐项相等。
///
/// 迁移阶梯只认 `user_version`，此前没有任何机制断言「升上来的库」和「新装库」同形：
/// 新装漏建索引（video-36i、更新提醒两条索引）、升级漏补列都不报错，只能等用户撞上
/// `no such column` 或变慢才发现，逐版本迁移测试各自只看自己那一档。这里把「等价」
/// 收成一条结构性断言，任何一侧漏建都当场红。
///
/// 开库形状对账（`_reconcileSchemaShape`）在生产里会补齐缺表 / 缺列 / 缺索引并记日志；
/// 本守卫同时断言升级路径上它**一项都没补**——漂移必须由阶梯本身修对，不靠兜底。
///
/// 夹具 `fixtures/fushi_db_v75_schema.sql` 是 v75 那一版代码新装出来的真实 schema
/// （来源写在文件头），不是手搭的局部表。
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_schema_equiv_');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：残留临时目录无害。
    }
  });

  test('v75 真实库升到当前版本后与新装库等价，且开库对账无需补任何东西', () async {
    final Directory upgradedDir = Directory(p.join(tmp.path, 'upgraded'))
      ..createSync();
    final Directory freshDir = Directory(p.join(tmp.path, 'fresh'))
      ..createSync();

    final String fixture = File(
      'test/fixtures/fushi_db_v75_schema.sql',
    ).readAsStringSync();
    final sqlite3.Database seed = sqlite3.sqlite3.open(
      p.join(upgradedDir.path, fushiDatabaseFileName),
    );
    try {
      seed.execute(fixture);
      seed.execute('PRAGMA user_version = $kMinSupportedSchemaVersion');
    } finally {
      seed.close();
    }

    final FushiDatabase upgraded = FushiDatabase(upgradedDir.path);
    addTearDown(upgraded.close);
    final FushiDatabase fresh = FushiDatabase(freshDir.path);
    addTearDown(fresh.close);

    final List<String> upgradedShape = await _shapeOf(upgraded);
    final List<String> freshShape = await _shapeOf(fresh);

    expect(
      upgraded.schemaShapeRepairs,
      isEmpty,
      reason: '迁移阶梯从 v75 升上来就该与新装同形；开库对账补的每一项都是阶梯缺陷',
    );
    expect(fresh.schemaShapeRepairs, isEmpty);
    final List<String> onlyUpgraded = upgradedShape
        .where((String l) => !freshShape.contains(l))
        .toList();
    final List<String> onlyFresh = freshShape
        .where((String l) => !upgradedShape.contains(l))
        .toList();
    expect(
      onlyUpgraded,
      isEmpty,
      reason: '升级库多出来（或与新装不同）的形状：\n${onlyUpgraded.join('\n')}',
    );
    expect(
      onlyFresh,
      isEmpty,
      reason: '新装库有、升级库缺（或不同）的形状：\n${onlyFresh.join('\n')}',
    );
  });

  // 当前版本的 schema 快照（drift_dev 2.34.5 `schema dump` 生成）必须在库、且与生成的
  // schema 同形：改了表 / 列 / 索引却没重新 dump，或升了 kFushiDbSchemaVersion 却没追加
  // 新版本的快照，这里就红。以后每发一版追加一份，SchemaVerifier 只覆盖快照齐全的版本。
  test('drift_schemas 有当前版本的快照，且与生成的 schema 同形', () async {
    final File snapshot = File(
      'drift_schemas/drift_schema_v$kFushiDbSchemaVersion.json',
    );
    expect(
      snapshot.existsSync(),
      isTrue,
      reason:
          '升 schema 后在 packages/fushi_core 下跑 `dart run drift_dev schema '
          'dump lib/src/database/database.dart '
          'drift_schemas/drift_schema_v$kFushiDbSchemaVersion.json`',
    );
    final Map<String, Object?> json =
        jsonDecode(snapshot.readAsStringSync()) as Map<String, Object?>;
    final List<Map<String, Object?>> entities = <Map<String, Object?>>[
      for (final Object? e in json['entities']! as List<Object?>)
        e! as Map<String, Object?>,
    ];
    final Map<int, String> tableById = <int, String>{};
    final Set<String> fromSnapshot = <String>{};
    for (final Map<String, Object?> e in entities) {
      final Map<String, Object?> data = e['data']! as Map<String, Object?>;
      if (e['type'] == 'table') {
        final String table = data['name']! as String;
        tableById[e['id']! as int] = table;
        fromSnapshot.add('table $table');
        for (final Object? c in data['columns']! as List<Object?>) {
          final Map<String, Object?> column = c! as Map<String, Object?>;
          fromSnapshot.add(
            'column $table.${column['name']} nullable=${column['nullable']}',
          );
        }
      }
    }
    for (final Map<String, Object?> e in entities) {
      if (e['type'] != 'index') continue;
      final Map<String, Object?> data = e['data']! as Map<String, Object?>;
      fromSnapshot.add('index ${data['name']} on ${tableById[data['on']]}');
    }

    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final Set<String> generated = <String>{
      for (final TableInfo<Table, Object?> t in db.allTables) ...<String>[
        'table ${t.actualTableName}',
        for (final GeneratedColumn<Object> c in t.$columns)
          'column ${t.actualTableName}.${c.name} nullable=${c.$nullable}',
      ],
      for (final Index i in db.allSchemaEntities.whereType<Index>())
        'index ${i.entityName} on '
            '${RegExp(r'\bON\s+(\w+)').firstMatch(i.createStatementsByDialect.values.first)!.group(1)}',
    };
    expect(
      fromSnapshot.difference(generated),
      isEmpty,
      reason: '快照里有、生成的 schema 没有：重新 dump 当前版本的快照',
    );
    expect(
      generated.difference(fromSnapshot),
      isEmpty,
      reason: '生成的 schema 里有、快照没有：重新 dump 当前版本的快照',
    );
  });
}

/// 老库 `srs_*` 表：v117 起建在 fushi.db 里，2026-10-23 起归 Rust 的 srs.db，已不在
/// 生成的 schema 里；阶梯照当年的形状建出来（`kLegacySrsTableDdl`），留给 SRS 的一次性
/// 搬迁原样搬走。它们是升级库刻意带着的搬迁输入，不属于两边要比的 schema。
const Set<String> _legacySrsTables = <String>{
  ...kLegacySrsV117Tables,
  'srs_sent_batches',
};

/// 库形状的逐行描述（与列序、自动索引编号、建表 SQL 的空白无关），两边逐行比。
Future<List<String>> _shapeOf(FushiDatabase db) async {
  final List<String> out = <String>[];
  final QueryRow version = await db
      .customSelect('PRAGMA user_version')
      .getSingle();
  out.add('user_version ${version.read<int>('user_version')}');
  final List<String> tables = <String>[
    for (final QueryRow r
        in await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table' "
              "AND name NOT LIKE 'sqlite_%' ORDER BY name",
            )
            .get())
      r.read<String>('name'),
  ]..removeWhere(_legacySrsTables.contains);
  for (final String t in tables) {
    out.add('table $t');
    for (final QueryRow c
        in await db
            .customSelect(
              'SELECT * FROM pragma_table_info(?)',
              variables: <Variable<Object>>[Variable<String>(t)],
            )
            .get()) {
      out.add(
        'column $t.${c.read<String>('name')} '
        'type=${c.read<String>('type').toUpperCase()} '
        'notnull=${c.read<int>('notnull')} '
        'default=${c.read<String?>('dflt_value')} '
        'pk=${c.read<int>('pk')}',
      );
    }
    for (final QueryRow f
        in await db
            .customSelect(
              'SELECT * FROM pragma_foreign_key_list(?)',
              variables: <Variable<Object>>[Variable<String>(t)],
            )
            .get()) {
      out.add(
        'fk $t.${f.read<String>('from')} -> ${f.read<String>('table')}'
        '.${f.read<String?>('to')} '
        'on_update=${f.read<String>('on_update')} '
        'on_delete=${f.read<String>('on_delete')}',
      );
    }
    for (final QueryRow i
        in await db
            .customSelect(
              'SELECT * FROM pragma_index_list(?)',
              variables: <Variable<Object>>[Variable<String>(t)],
            )
            .get()) {
      final String name = i.read<String>('name');
      final List<String> cols = <String>[
        for (final QueryRow c
            in await db
                .customSelect(
                  'SELECT * FROM pragma_index_xinfo(?) WHERE key = 1 ORDER BY seqno',
                  variables: <Variable<Object>>[Variable<String>(name)],
                )
                .get())
          '${c.read<String?>('name')}${c.read<int>('desc') == 1 ? ' DESC' : ''}',
      ];
      // 自动索引（唯一约束 / 主键生成）的名字带建表顺序编号，按内容比；具名索引连同
      // 名字一起比。
      final String label = name.startsWith('sqlite_autoindex_')
          ? 'autoindex'
          : 'index $name';
      out.add(
        '$label on $t(${cols.join(', ')}) '
        'unique=${i.read<int>('unique')} origin=${i.read<String>('origin')} '
        'partial=${i.read<int>('partial')}',
      );
    }
  }
  final List<QueryRow> partials = await db
      .customSelect(
        "SELECT name, sql FROM sqlite_master WHERE type = 'index' "
        "AND sql LIKE '% WHERE %' ORDER BY name",
      )
      .get();
  for (final QueryRow r in partials.where(
    (QueryRow r) => !r.read<String>('sql').contains(' srs_'),
  )) {
    final String sql = r.read<String>('sql');
    out.add(
      'partial ${r.read<String>('name')} '
      'where=${sql.substring(sql.toUpperCase().lastIndexOf(' WHERE ') + 7).replaceAll(RegExp(r'\s+'), ' ').trim()}',
    );
  }
  out.sort();
  return out;
}
