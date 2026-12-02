import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 第 3 批 D2-core：路径列清单的结构守卫（设计 §3.1「清单」）。遍历 `allTables` 的**每个**
/// 文本列（不按列名筛），每列必须恰好在 [kStoredPathColumns]（文件引用）或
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
    for (final StoredPathColumn c in kStoredPathColumns) key(c.of(db)),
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
          '这些文本列没有声明：承载文件引用的加进 kStoredPathColumns（给形态与空串处置），'
          '不是的加进 kNotStoredPathTextColumns 并写明理由',
    );
    expect(
      counts.keys.where((String c) => !columns.containsKey(c)).toList()..sort(),
      isEmpty,
      reason: '这些声明指向不存在的文本列（删列 / 改名后没清理）',
    );
  });

  test('豁免必须写明理由', () {
    for (final NotStoredPathText entry in kNotStoredPathTextColumns) {
      expect(entry.reason.trim(), isNotEmpty, reason: entry.table);
      expect(entry.columns, isNotEmpty, reason: entry.table);
    }
  });

  test('整值路径列的 Dart 类型是 StoredPath，空串处置与可空性一致', () {
    for (final StoredPathColumn spec in kStoredPathColumns) {
      final GeneratedColumn<Object> column = spec.of(db);
      final String name = key(column);
      final Object? converter = column is GeneratedColumnWithTypeConverter
          ? (column as GeneratedColumnWithTypeConverter<Object?, Object>)
                .converter
          : null;
      if (spec.typed) {
        expect(
          converter,
          spec.empty == EmptyStoredPath.sentinel
              ? isA<OptionalStoredPathConverter>()
              : isA<StoredPathConverter>(),
          reason: '$name：整值路径列必须用 StoredPath 转换器',
        );
      } else {
        expect(converter, isNull, reason: '$name：编码 / 条件路径列保持文本');
      }
      switch (spec.empty) {
        case EmptyStoredPath.toNull:
          expect(column.$nullable, isTrue, reason: '$name：toNull 只给可空列');
        case EmptyStoredPath.sentinel ||
            EmptyStoredPath.deleteRow ||
            EmptyStoredPath.reject:
          expect(column.$nullable, isFalse, reason: '$name：只给 NOT NULL 列');
        case EmptyStoredPath.keep:
          expect(spec.typed, isFalse, reason: '$name：keep 只给编码 / 条件列');
      }
    }
  });
}
