import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/schema_snapshot.dart';

/// 各编码 / JSON 形态的库内文本样本（元素含本机多半解析不了的来源形态与读不出的坏元素）。
final Map<PathValueShape, String> _canonicalSamples = <PathValueShape, String>{
  kPathListJsonShape:
      '["fushi-src://999/a.mp3","",7,"fushi-root://documents/b.mp3"]',
  kSubtitleSourceShape: 'fushi-src://999/a.ass',
  kPlaylistJsonShape:
      '[{"title":"E1","path":"fushi-src://999/e1.mkv","positionMs":42},'
      '{"title":"E2","path":""},"junk"]',
  kMediaSnapshotJsonShape:
      '{"title":"t","imageUrl":"fushi-root://documents/c.jpg"}',
};

/// 第 3 批 D2-core：路径列清单的结构守卫（设计 §3.1「清单」）。遍历 `allTables` 的**每个**
/// 文本列（不按列名筛），每列必须恰好在 [storedPathColumnsAt]（文件引用）或
/// [kNotStoredPathTextColumns]（写明理由的豁免）里有一条声明——新增一列文本而忘了判断它是不
/// 是文件引用就红，不再扫源码。
void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  String key(GeneratedColumn<Object> c) => '${c.tableName}.${c.name}';

  Map<String, GeneratedColumn<Object>> allTextColumns() =>
      <String, GeneratedColumn<Object>>{
        for (final TableInfo<Table, dynamic> table in db.allTables)
          for (final GeneratedColumn<Object> column in table.$columns)
            if (column.type == DriftSqlType.string) key(column): column,
      };

  List<String> declarations() => <String>[
    for (final StoredPathColumn c in storedPathColumnsAt(kFushiDbSchemaVersion))
      key(c.of(db)),
    for (final NotStoredPathText entry in kNotStoredPathTextColumns)
      for (final String column in entry.columns) '${entry.table}.$column',
  ];

  test('每个文本列恰好一条声明（路径清单或写明理由的豁免）', () {
    final Map<String, GeneratedColumn<Object>> columns = allTextColumns();
    final List<String> declared = declarations();
    final Map<String, int> counts = <String, int>{};
    for (final String d in declared) {
      counts[d] = (counts[d] ?? 0) + 1;
    }
    expect(
      <String>[
        for (final MapEntry<String, int> e in counts.entries)
          if (e.value > 1) e.key,
      ],
      isEmpty,
      reason: '同一列声明了不止一次',
    );
    expect(
      columns.keys.where((String c) => !counts.containsKey(c)).toList()..sort(),
      isEmpty,
      reason:
          '这些文本列没有声明：承载文件引用的加进 storedPathColumnsAt（给形态与空串处置），'
          '不是的加进 kNotStoredPathTextColumns 并写明理由',
    );
    expect(
      counts.keys.where((String c) => !columns.containsKey(c)).toList()..sort(),
      isEmpty,
      reason: '这些声明指向不存在的文本列（删列 / 改名后没清理）',
    );
  });

  test('升级走到哪一版，清单给那一版的列就都在（新表 / 新列必须标 sinceSchema）', () async {
    // 清单从 v183 启用。从真实的 v182 结构逐版往上走，每停一版核对一次：漏标的列会让更早的台阶
    // 去访问还没建的表，旧库升级中断、再也打不开。
    final Directory tmp = Directory.systemTemp.createTempSync('fushi_paths_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    createSchemaSnapshotDatabase(p.join(tmp.path, fushiDatabaseFileName), 182);
    for (int version = 183; version <= kFushiDbSchemaVersion; version++) {
      final FushiDatabase upgraded = FushiDatabase(
        tmp.path,
        hostContext: DatabaseHostContext.forTests(migrateToVersion: version),
      );
      try {
        final List<String> missing = <String>[];
        for (final StoredPathColumn spec in storedPathColumnsAt(version)) {
          final GeneratedColumn<Object> column = spec.of(upgraded);
          final List<QueryRow> found = await upgraded
              .customSelect(
                'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
                variables: <Variable<Object>>[
                  Variable<String>(column.tableName),
                  Variable<String>(column.name),
                ],
              )
              .get();
          if (found.isEmpty) missing.add(key(column));
        }
        expect(
          missing,
          isEmpty,
          reason: '升到 v$version 时库里还没有这些列：给它们标上首次可用的 sinceSchema',
        );
      } finally {
        await upgraded.close();
      }
    }
  });

  test('豁免必须写明理由', () {
    for (final NotStoredPathText entry in kNotStoredPathTextColumns) {
      expect(entry.reason.trim(), isNotEmpty, reason: entry.table);
      expect(entry.columns, isNotEmpty, reason: entry.table);
    }
  });

  test('整值路径列的 Dart 类型是 StoredPath，空串处置与可空性一致', () {
    for (final StoredPathColumn spec in storedPathColumnsAt(
      kFushiDbSchemaVersion,
    )) {
      final GeneratedColumn<Object> column = spec.of(db);
      final String name = key(column);
      final Object? converter = column is GeneratedColumnWithTypeConverter
          ? (column as GeneratedColumnWithTypeConverter<Object?, Object>)
                .converter
          : null;
      if (spec.typed) {
        // 可空列上 drift 把转换器包一层 null 透传（`NullAwareTypeConverter.wrap`），按行为
        // 判：读出 StoredPath，哨兵列把空串读成 null。
        expect(
          converter,
          isA<TypeConverter<Object?, Object?>>(),
          reason: '$name：整值路径列必须用 StoredPath 转换器',
        );
        final TypeConverter<Object?, Object?> c =
            converter! as TypeConverter<Object?, Object?>;
        expect(
          c.fromSql('fushi-ext:/x'),
          StoredPath.external('/x'),
          reason: '$name：整值路径列必须用 StoredPath 转换器',
        );
        if (spec.empty == EmptyStoredPath.sentinel) {
          expect(
            converter,
            isA<OptionalStoredPathConverter>(),
            reason: '$name：空串哨兵列用 OptionalStoredPathConverter',
          );
        } else {
          expect(
            () => c.fromSql(''),
            throwsFormatException,
            reason: '$name：非哨兵列不把空串当「没有」',
          );
        }
      } else if (spec.rowFilter != null) {
        expect(converter, isNull, reason: '$name：条件路径列在仓库按行条件换算');
      } else {
        // 编码 / JSON 路径列：Dart 侧是元素为 StoredPath 的类型化模型，转换器带的形态就是
        // 清单里的形态（v183、裸 SQL 写口、换根改写都按清单形态改库内文本，两边必须是同一份
        // 格式）；库内文本读进模型再写回逐字不变。
        expect(
          converter,
          isA<PathValueColumnConverter>(),
          reason: '$name：编码 / JSON 路径列必须用类型化的 PathValueColumnConverter',
        );
        expect(
          identical((converter! as PathValueColumnConverter).shape, spec.shape),
          isTrue,
          reason: '$name：转换器形态必须是清单里的形态',
        );
        final TypeConverter<Object?, Object?> c =
            converter as TypeConverter<Object?, Object?>;
        final String? sample = _canonicalSamples[spec.shape];
        expect(sample, isNotNull, reason: '$name：形态缺往返样本');
        expect(
          c.toSql(c.fromSql(sample)),
          sample,
          reason: '$name：库内文本经模型往返逐字不变（样本 $sample）',
        );
      }
      switch (spec.empty) {
        case EmptyStoredPath.toNull:
          expect(column.$nullable, isTrue, reason: '$name：toNull 只给可空列');
        case EmptyStoredPath.sentinel || EmptyStoredPath.deleteRow:
          expect(column.$nullable, isFalse, reason: '$name：只给 NOT NULL 列');
        case EmptyStoredPath.keep:
          expect(spec.typed, isFalse, reason: '$name：keep 只给编码 / 条件列');
      }
    }
  });

  test('唯一约束 / 主键里的路径列都声明了撞键怎么合并（UniquePathKey），且与约束一致', () async {
    // 按 SQLite 实际建出的唯一索引判（含主键与列级 UNIQUE 的自动索引），不按 drift 声明猜。
    Future<List<Set<String>>> uniqueKeysOf(String table) async {
      final List<Set<String>> out = <Set<String>>[];
      for (final QueryRow index
          in await db.customSelect('PRAGMA index_list("$table")').get()) {
        if (index.read<int>('unique') != 1) continue;
        final String name = index.read<String>('name');
        out.add(<String>{
          for (final QueryRow c
              in await db.customSelect('PRAGMA index_info("$name")').get())
            c.read<String>('name'),
        });
      }
      return out;
    }

    for (final StoredPathColumn spec in storedPathColumnsAt(
      kFushiDbSchemaVersion,
    )) {
      final GeneratedColumn<Object> column = spec.of(db);
      final String name = key(column);
      final List<Set<String>> containing = <Set<String>>[
        for (final Set<String> k in await uniqueKeysOf(column.tableName))
          if (k.contains(column.name)) k,
      ];
      final UniquePathKey? unique = spec.unique;
      if (containing.isEmpty) {
        expect(unique, isNull, reason: '$name：不在唯一约束里，不该声明撞键合并');
        continue;
      }
      expect(unique, isNotNull, reason: '$name：在唯一约束里，必须声明撞键合并（UniquePathKey）');
      expect(
        <Set<String>>[
          for (final Set<String> k in containing)
            k.difference(<String>{column.name}),
        ],
        anyElement(equals(unique!.otherColumns.toSet())),
        reason: '$name：otherColumns 必须与某个含它的唯一约束的其余列一致',
      );
      expect(unique.reason.trim(), isNotEmpty, reason: name);
    }
  });

  test(
    '每条撞键合并与行条件的 SQL 都真跑一遍（keepOrder / otherColumns / rowFilter 写错列名即红）',
    () async {
      // SQLite 在准备语句时就核对列名，空表上执行即可；撞键合并要的映射表按运行期同一个
      // 名字建好（空表）。
      await db.customStatement(
        'CREATE TEMP TABLE stored_path_map '
        '(old TEXT NOT NULL PRIMARY KEY, new TEXT NOT NULL) WITHOUT ROWID',
      );
      for (final StoredPathColumn spec in storedPathColumnsAt(
        kFushiDbSchemaVersion,
      )) {
        if (spec.unique case final UniquePathKey unique) {
          await expectLater(
            mergeStoredPathCollisions(db, spec, unique),
            completion(0),
            reason: key(spec.of(db)),
          );
        }
      }
      await db.customStatement('DROP TABLE temp.stored_path_map');
      for (final StoredPathColumn spec in storedPathColumnsAt(
        kFushiDbSchemaVersion,
      )) {
        final StoredPathColumnCounts counts = StoredPathColumnCounts();
        await rewriteStoredPathColumn(
          db,
          spec,
          where: '1',
          elements: const StoringPathElements(StoredPath.external),
          counts: counts,
        );
        expect(counts.distinctRewritten, 0, reason: key(spec.of(db)));
      }
    },
  );
}
