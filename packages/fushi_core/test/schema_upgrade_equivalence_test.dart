import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show GeneratedColumn, Index, QueryRow, Table, TableInfo, Variable;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:test/test.dart';

import 'support/real_schema_seed.dart';

// 整条升级链（v75 / 各快照 → 当前版本）在调度器满载的节点上会超过默认 30 秒
// （self-linux 上多个集成分支的 local_gate 都撞过，单独重跑即绿）；按
// concurrent_upgrade_test 的先例给足时间。
const Timeout _kUpgradeChainTimeout = Timeout(Duration(minutes: 3));

/// F8 守卫：每一份「老库起点」按生产开库路径升到当前版本后，库的形状必须与新装库
/// **完全等价**——表、列（类型 / NOT NULL / 默认值 / 主键位 / CHECK / COLLATE）、表选项
/// （WITHOUT ROWID / STRICT）、外键、索引（含唯一约束生成的自动索引）逐项相等，且开库
/// 形状对账（`_reconcileSchemaShape`）**一项都没补**——漂移必须由阶梯本身修对，不靠兜底。
///
/// 起点有两类：
/// - `fixtures/fushi_db_v75_schema.sql`：v75（[kMinSupportedSchemaVersion]，最老能升的
///   库）那一版代码新装出来的真实 schema（来源写在文件头），不是手搭的局部表；
/// - `drift_schemas/drift_schema_vN.json`（N 小于当前版本）：每发一版追加一份的
///   drift_dev 快照，按快照里 `fixed_sql` 的原始 DDL 建库。v76 之后新建的表在 v75
///   起点上由 createTable 按当前形状建出，它们后续的加列 / 加索引台阶只有从更新的快照
///   起升才走得到——每追加一份快照，之后的台阶就自动进覆盖面。
///
/// 当前版本自己的快照也按同一个加载器建库、开库（零台阶），验证快照加载器本身与新装
/// 等价，免得「快照循环暂时为空」时机制坏了也没人知道。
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
    await _expectUpgradeEquivalent(
      tmp,
      seed: seedRealV75Schema,
      fromVersion: kMinSupportedSchemaVersion,
    );
  }, timeout: _kUpgradeChainTimeout);

  final List<({int version, File file})> snapshots = _schemaSnapshots();
  for (final ({int version, File file}) snapshot in snapshots) {
    if (snapshot.version < kMinSupportedSchemaVersion ||
        snapshot.version > kFushiDbSchemaVersion) {
      continue;
    }
    final String what = snapshot.version == kFushiDbSchemaVersion
        ? '当前版本快照按 fixed_sql 建库后与新装库等价（快照加载器自检）'
        : 'v${snapshot.version} 快照升到当前版本后与新装库等价，且开库对账无需补任何东西';
    test(what, () async {
      final List<String> ddl = _fixedSqlOf(snapshot.file);
      await _expectUpgradeEquivalent(
        tmp,
        seed: (sqlite3.Database db) {
          for (final String statement in ddl) {
            db.execute(statement);
          }
        },
        fromVersion: snapshot.version,
      );
    }, timeout: _kUpgradeChainTimeout);
  }

  group('开库对账的测试态严格模式', () {
    Future<String> currentDbWith(String damage) async {
      final Directory dir = Directory(p.join(tmp.path, 'drifted'))
        ..createSync();
      final FushiDatabase seed = FushiDatabase(dir.path);
      await seed.customSelect('SELECT 1').get();
      await seed.close();
      final sqlite3.Database raw = sqlite3.sqlite3.open(
        p.join(dir.path, fushiDatabaseFileName),
      );
      try {
        raw.execute(damage);
      } finally {
        raw.close();
      }
      return dir.path;
    }

    test('测试里默认严格', () {
      expect(debugSchemaDriftPolicyOverride, isNull);
      expect(schemaDriftPolicy, SchemaDriftPolicy.failOnExistingTableDrift);
    });

    test('已存在的表缺列：开库抛 SchemaShapeDriftError 并列出补项', () async {
      final String dir = await currentDbWith(
        'ALTER TABLE dictionary_metadata DROP COLUMN expanded_languages_json',
      );
      final FushiDatabase db = FushiDatabase(dir);
      addTearDown(db.close);
      // 对账跑在客户端的迁移回调里，错误经开库 isolate 的 drift 服务端转一圈回来，
      // 包成 drift 的远端异常（跨 isolate 只保得住错误文本；该类型在 drift 里仍是
      // experimental API，这里只按文本判）。
      await expectLater(
        db.customSelect('SELECT 1').get(),
        throwsA(
          isA<Object>().having(
            (Object e) => '$e',
            'error text',
            allOf(
              contains('SchemaShapeDriftError'),
              endsWith('：column dictionary_metadata.expanded_languages_json'),
            ),
          ),
        ),
      );
    });

    test('整表缺失暂不算漂移（BUG-5688 的局部夹具收掉前）', () async {
      final String dir = await currentDbWith('DROP TABLE clipboard_history');
      final FushiDatabase db = FushiDatabase(dir);
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();
      expect(db.schemaShapeRepairs, contains('table clipboard_history'));
    });

    test('切到生产处置时补齐并记下补项', () async {
      debugSchemaDriftPolicyOverride = SchemaDriftPolicy.repairAndLog;
      addTearDown(() => debugSchemaDriftPolicyOverride = null);
      final String dir = await currentDbWith(
        'ALTER TABLE dictionary_metadata DROP COLUMN expanded_languages_json',
      );
      final FushiDatabase db = FushiDatabase(dir);
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();
      expect(db.schemaShapeRepairs, <String>[
        'column dictionary_metadata.expanded_languages_json',
      ]);
    });
  });

  test('表定义片段解析：CHECK / COLLATE / 表选项都进形状', () {
    expect(
      _tableDefinitionShape(
        't',
        'CREATE TABLE "t" ("a" INTEGER NOT NULL CHECK ("a" IN (0, 1)), '
            '"b" TEXT COLLATE NOCASE, "c" TEXT DEFAULT \'x,(y\', '
            'CHECK (a > 0), UNIQUE ("b")) WITHOUT ROWID, STRICT',
      ),
      unorderedEquals(<String>[
        'check t.a (a in (0,1))',
        'collate t.b nocase',
        'check t (a > 0)',
        'table-option t without rowid,strict',
      ]),
    );
    expect(_tableDefinitionShape('t', 'CREATE TABLE t (a INTEGER)'), isEmpty);
  });

  // 当前版本的 schema 快照（drift_dev 2.34.5 `schema dump` 生成）必须在库、且与生成的
  // schema 同形：改了表 / 列 / 索引却没重新 dump，或升了 kFushiDbSchemaVersion 却没追加
  // 新版本的快照，这里就红。以后每发一版追加一份，上面的升级等价循环就逐份从它起升。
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
    final QueryRow createSql = await db
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
          variables: <Variable<Object>>[Variable<String>(t)],
        )
        .getSingle();
    out.addAll(_tableDefinitionShape(t, createSql.read<String>('sql')));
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

/// 在 [tmp] 下建两份库：一份由 [seed] 铺出老库形状并置 `user_version = fromVersion`，
/// 按生产开库路径（`FushiDatabase(目录)`）升级；另一份新装。断言两边形状逐项相等、
/// 开库对账两边都一项没补。
Future<void> _expectUpgradeEquivalent(
  Directory tmp, {
  required void Function(sqlite3.Database db) seed,
  required int fromVersion,
}) async {
  final Directory upgradedDir = Directory(p.join(tmp.path, 'upgraded'))
    ..createSync();
  final Directory freshDir = Directory(p.join(tmp.path, 'fresh'))..createSync();

  final sqlite3.Database raw = sqlite3.sqlite3.open(
    p.join(upgradedDir.path, fushiDatabaseFileName),
  );
  try {
    seed(raw);
    raw.execute('PRAGMA user_version = $fromVersion');
  } finally {
    raw.close();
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
    reason: '迁移阶梯从 v$fromVersion 升上来就该与新装同形；开库对账补的每一项都是阶梯缺陷',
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
}

final RegExp _snapshotNameRe = RegExp(r'^drift_schema_v(\d+)\.json$');

/// `drift_schemas/` 下全部版本快照，按版本升序。
List<({int version, File file})> _schemaSnapshots() {
  final Directory dir = Directory('drift_schemas');
  if (!dir.existsSync()) return const <({int version, File file})>[];
  final List<({int version, File file})> out = <({int version, File file})>[
    for (final FileSystemEntity e in dir.listSync())
      if (e is File)
        if (_snapshotNameRe.firstMatch(p.basename(e.path))
            case final RegExpMatch m)
          (version: int.parse(m.group(1)!), file: e),
  ];
  out.sort(
    (({int version, File file}) a, ({int version, File file}) b) =>
        a.version.compareTo(b.version),
  );
  return out;
}

/// 快照里 `fixed_sql` 记下的原始 sqlite DDL（建表在前、索引在后，与 drift 新装顺序一致）。
List<String> _fixedSqlOf(File snapshot) {
  final Map<String, Object?> json =
      jsonDecode(snapshot.readAsStringSync()) as Map<String, Object?>;
  final List<String> tables = <String>[];
  final List<String> others = <String>[];
  for (final Object? entry in json['fixed_sql']! as List<Object?>) {
    for (final Object? s
        in (entry! as Map<String, Object?>)['sql']! as List<Object?>) {
      final Map<String, Object?> statement = s! as Map<String, Object?>;
      if (statement['dialect'] != 'sqlite') continue;
      final String sql = statement['sql']! as String;
      (sql.startsWith('CREATE TABLE') ? tables : others).add(sql);
    }
  }
  expect(tables, isNotEmpty, reason: '${snapshot.path} 没有 fixed_sql 建表语句');
  return <String>[...tables, ...others];
}

final RegExp _tableConstraintStartRe = RegExp(
  r'^(CONSTRAINT|PRIMARY|UNIQUE|CHECK|FOREIGN)\b',
  caseSensitive: false,
);
final RegExp _checkRe = RegExp(r'\bCHECK\s*\(', caseSensitive: false);
final RegExp _collateRe = RegExp(
  r'\bCOLLATE\s+"?(\w+)"?',
  caseSensitive: false,
);

/// 建表 SQL 里 `pragma_table_info` 看不到的那部分定义：列上的 CHECK / COLLATE、表级
/// CHECK、表选项（WITHOUT ROWID / STRICT）。ALTER TABLE ADD COLUMN 会把新列定义原样
/// 接进 sqlite_master.sql，所以手写加列漏掉 bool 列的 CHECK 这里能看出来。
List<String> _tableDefinitionShape(String table, String createSql) {
  final int open = createSql.indexOf('(');
  final int close = open < 0 ? -1 : _matchingParen(createSql, open);
  if (close < 0) return <String>['unparsed $table'];
  final List<String> out = <String>[];
  final String options = _normalizeSqlFragment(createSql.substring(close + 1));
  if (options.isNotEmpty) out.add('table-option $table $options');
  for (final String part in _splitTopLevel(
    createSql.substring(open + 1, close),
  )) {
    final String def = part.trim();
    final bool tableConstraint = _tableConstraintStartRe.hasMatch(def);
    final String owner = tableConstraint
        ? table
        : '$table.${RegExp(r'^["`\[]?(\w+)').firstMatch(def)?.group(1)}';
    for (final RegExpMatch m in _checkRe.allMatches(def)) {
      final int paren = m.end - 1;
      final int end = _matchingParen(def, paren);
      if (end < 0) continue;
      out.add(
        'check $owner ${_normalizeSqlFragment(def.substring(paren, end + 1))}',
      );
    }
    if (!tableConstraint) {
      for (final RegExpMatch m in _collateRe.allMatches(def)) {
        out.add('collate $owner ${m.group(1)!.toLowerCase()}');
      }
    }
  }
  return out;
}

/// [open] 处左括号对应的右括号位置（跳过字符串字面量与带引号的标识符）；不配对时 -1。
int _matchingParen(String sql, int open) {
  int depth = 0;
  String? quote;
  for (int i = open; i < sql.length; i++) {
    final String ch = sql[i];
    if (quote != null) {
      if (ch == quote) quote = null;
      continue;
    }
    if (ch == "'" || ch == '"' || ch == '`') {
      quote = ch;
    } else if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 按顶层逗号切（括号内与字符串里的逗号不算）。
List<String> _splitTopLevel(String body) {
  final List<String> parts = <String>[];
  final StringBuffer current = StringBuffer();
  int depth = 0;
  String? quote;
  for (int i = 0; i < body.length; i++) {
    final String ch = body[i];
    if (quote != null) {
      if (ch == quote) quote = null;
      current.write(ch);
      continue;
    }
    if (ch == "'" || ch == '"' || ch == '`') {
      quote = ch;
    } else if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
    } else if (ch == ',' && depth == 0) {
      parts.add(current.toString());
      current.clear();
      continue;
    }
    current.write(ch);
  }
  if (current.toString().trim().isNotEmpty) parts.add(current.toString());
  return parts;
}

/// 去标识符引号、折叠空白、括号内侧与逗号后不留空白、小写——只比语义，不比排版。
String _normalizeSqlFragment(String sql) => sql
    .replaceAll(RegExp('["`]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'\(\s+'), '(')
    .replaceAll(RegExp(r'\s+\)'), ')')
    .replaceAll(RegExp(r'\s*,\s*'), ',')
    .replaceAll(RegExp(r';\s*$'), '')
    .trim()
    .toLowerCase();
