import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 第 3 批 D2-core：路径列清单的结构守卫（设计 §3.1「清单」）。遍历 `allTables` 的每个
/// 文本列，路径形的列必须在 [kStoredPathColumns]（文件引用）或 [kNotStoredPathColumns]
/// （写明理由的豁免）里——新增一列存路径而忘了登记就红，不再扫源码。
void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  String key(GeneratedColumn<Object> c) => '${c.tableName}.${c.name}';

  test('路径形文本列全部登记（清单或写明理由的豁免）', () {
    final Set<String> declared = <String>{
      for (final StoredPathColumn c in kStoredPathColumns) key(c.of(db)),
      for (final NotStoredPathColumn c in kNotStoredPathColumns) key(c.of(db)),
    };
    final List<String> undeclared = <String>[
      for (final TableInfo<Table, Object?> table in db.allTables)
        for (final GeneratedColumn<Object> column in table.$columns)
          if (column.type == DriftSqlType.string &&
              kPathShapedColumnName.hasMatch(column.name) &&
              !declared.contains(key(column)))
            key(column),
    ];
    expect(
      undeclared,
      isEmpty,
      reason:
          '这些列名字像路径却没登记：存文件引用的加进 kStoredPathColumns，'
          '不是的加进 kNotStoredPathColumns 并写明理由',
    );
  });

  test('同一列不能既是路径列又被豁免；清单不重复；豁免理由非空', () {
    final List<String> stored = <String>[
      for (final StoredPathColumn c in kStoredPathColumns) key(c.of(db)),
    ];
    final List<String> exempt = <String>[
      for (final NotStoredPathColumn c in kNotStoredPathColumns) key(c.of(db)),
    ];
    expect(stored.toSet().length, stored.length);
    expect(exempt.toSet().length, exempt.length);
    expect(stored.toSet().intersection(exempt.toSet()), isEmpty);
    for (final NotStoredPathColumn c in kNotStoredPathColumns) {
      expect(c.reason.trim(), isNotEmpty, reason: key(c.of(db)));
    }
  });

  test('清单里的列都是文本列', () {
    for (final StoredPathColumn c in kStoredPathColumns) {
      expect(c.of(db).type, DriftSqlType.string, reason: key(c.of(db)));
    }
  });
}
