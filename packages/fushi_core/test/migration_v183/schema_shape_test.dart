import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'support/schema_shape.dart';

/// 结构等价守卫的比较器自身：该判等的（列序、引号风格、ADD COLUMN 追加的建表文本、自动
/// 索引编号）判等，该判不等的（类型、非空、默认值、CHECK、索引键 / 唯一 / 部分条件、外键
/// 动作、触发器、缺表多表）逐条报出来。比较器漏报一类差异，守卫就对这一类形同虚设。
void main() {
  List<String> diffOf(String expectedDdl, String actualDdl) {
    final Database e = sqlite3.openInMemory();
    final Database a = sqlite3.openInMemory();
    try {
      e.execute(expectedDdl);
      a.execute(actualDdl);
      return SchemaShape.read(e).diff(SchemaShape.read(a));
    } finally {
      e.close();
      a.close();
    }
  }

  const String base = '''
CREATE TABLE "parent" ("id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, "name" TEXT NOT NULL UNIQUE, checked_at INTEGER NULL CHECK (checked_at > 0));
CREATE INDEX idx_parent_name_lower ON parent (lower(name) DESC, id);
CREATE TABLE "child" (
  "id" INTEGER NOT NULL PRIMARY KEY,
  "parent_id" INTEGER NOT NULL REFERENCES parent (id) ON DELETE CASCADE,
  "state" TEXT NOT NULL DEFAULT 'live' CHECK ("state" IN ('live', 'gone')),
  "flag" INTEGER NOT NULL DEFAULT 0 CHECK ("flag" IN (0, 1)),
  "note" TEXT NULL COLLATE NOCASE
);
CREATE INDEX idx_child_parent ON child (parent_id, state DESC);
CREATE UNIQUE INDEX idx_child_note ON child (note) WHERE note != '';
CREATE TRIGGER trg_child_gone AFTER DELETE ON parent BEGIN DELETE FROM child WHERE parent_id = OLD.id; END;
''';

  test('同一份 DDL：无差异', () {
    expect(diffOf(base, base), isEmpty);
  });

  test('列序不同、引号风格不同、列由 ADD COLUMN 追加：判等', () {
    const String upgraded = '''
CREATE TABLE parent (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, checked_at INTEGER CHECK ("checked_at" > 0));
CREATE INDEX idx_parent_name_lower ON parent (lower( name ) DESC, id);
CREATE TABLE child (
  id INTEGER NOT NULL PRIMARY KEY,
  "flag" INTEGER NOT NULL DEFAULT 0 CHECK ("flag" IN (0, 1)),
  parent_id INTEGER NOT NULL REFERENCES parent (id) ON DELETE CASCADE,
  state TEXT NOT NULL DEFAULT 'live' CHECK (state IN ('live', 'gone'))
);
ALTER TABLE child ADD COLUMN note TEXT COLLATE NOCASE;
CREATE INDEX IF NOT EXISTS idx_child_parent ON child (parent_id, state DESC);
CREATE UNIQUE INDEX idx_child_note ON child (note) WHERE note != '';
CREATE TRIGGER trg_child_gone AFTER DELETE ON parent BEGIN DELETE FROM child WHERE parent_id = OLD.id; END;
''';
    expect(diffOf(base, upgraded), isEmpty);
  });

  test('DROP COLUMN 后的表与从未有过该列的表：判等', () {
    const String withExtra = '''
CREATE TABLE t ("a" INTEGER NOT NULL, "b" TEXT NULL, "c" INTEGER NULL);
ALTER TABLE t DROP COLUMN c;
''';
    expect(
      diffOf(
        'CREATE TABLE t ("a" INTEGER NOT NULL, "b" TEXT NULL);',
        withExtra,
      ),
      isEmpty,
    );
  });

  final Map<String, (String, Pattern)> mutations = <String, (String, Pattern)>{
    '列类型': (
      base.replaceFirst('"note" TEXT NULL', '"note" BLOB NULL'),
      'table child.note: 类型',
    ),
    '非空': (
      base.replaceFirst(
        '"flag" INTEGER NOT NULL DEFAULT 0',
        '"flag" INTEGER NULL DEFAULT 0',
      ),
      'table child.flag: NOT NULL',
    ),
    '默认值': (
      base.replaceFirst("DEFAULT 'live'", "DEFAULT 'gone'"),
      'table child.state: DEFAULT',
    ),
    '列 CHECK': (
      base.replaceFirst(
        "CHECK (\"state\" IN ('live', 'gone'))",
        "CHECK (\"state\" IN ('live'))",
      ),
      'table child.state: CHECK',
    ),
    // 不带引号、以 CHECK 开头的列名不能被当成表级约束（否则这列的 CHECK 不进列比较）。
    '列名以 check 开头的列 CHECK': (
      base.replaceFirst('CHECK (checked_at > 0)', 'CHECK (checked_at >= 0)'),
      'table parent.checked_at: CHECK',
    ),
    '表达式索引的表达式': (
      base.replaceFirst('(lower(name) DESC', '(upper(name) DESC'),
      'table parent index idx_parent_name_lower',
    ),
    'COLLATE': (
      base.replaceFirst('COLLATE NOCASE', ''),
      'table child.note: COLLATE',
    ),
    '缺列': (
      base
          .replaceFirst(',\n  "note" TEXT NULL COLLATE NOCASE', '')
          .replaceFirst(
            "CREATE UNIQUE INDEX idx_child_note ON child (note) WHERE note != '';\n",
            '',
          ),
      'table child column note: 新装库有，升级库缺',
    ),
    '索引键序': (
      base.replaceFirst('(parent_id, state DESC)', '(parent_id, state)'),
      'table child index idx_child_parent',
    ),
    '部分索引条件': (
      base.replaceFirst("WHERE note != ''", 'WHERE note IS NOT NULL'),
      'table child index idx_child_note',
    ),
    '唯一性': (
      base.replaceFirst('CREATE UNIQUE INDEX', 'CREATE INDEX'),
      'table child index idx_child_note',
    ),
    '缺索引': (
      base.replaceFirst(
        'CREATE INDEX idx_child_parent ON child (parent_id, state DESC);\n',
        '',
      ),
      'table child index idx_child_parent: 新装库有，升级库缺',
    ),
    '外键动作': (
      base.replaceFirst('ON DELETE CASCADE', 'ON DELETE SET NULL'),
      'table child: 外键',
    ),
    '主键': (
      base.replaceFirst(
        '"id" INTEGER NOT NULL PRIMARY KEY,\n  "parent_id"',
        '"id" INTEGER NOT NULL,\n  "parent_id"',
      ),
      'table child.id: 主键位',
    ),
    '唯一约束': (
      base.replaceFirst('"name" TEXT NOT NULL UNIQUE', '"name" TEXT NOT NULL'),
      'table parent index <auto u>(name',
    ),
    '触发器': (
      base.replaceFirst('WHERE parent_id = OLD.id', 'WHERE 0'),
      'trigger trg_child_gone',
    ),
    '多表': (
      '${base}CREATE TABLE extra ("x" INTEGER NULL);',
      'table extra: 新装库没有，升级库多出来',
    ),
  };
  for (final MapEntry<String, (String, Pattern)> m in mutations.entries) {
    test('报出差异：${m.key}', () {
      final List<String> d = diffOf(base, m.value.$1);
      expect(d, isNotEmpty, reason: '${m.key} 的差异被漏报');
      expect(d.join('\n'), contains(m.value.$2));
    });
  }
}
