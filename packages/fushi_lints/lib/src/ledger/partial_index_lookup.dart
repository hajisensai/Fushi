import 'ledger.dart';

/// 一条 `CREATE INDEX … WHERE <列> != ''` 部分索引的键列。
final class PartialIndexKey {
  const PartialIndexKey({
    required this.tableClass,
    required this.getter,
    required this.table,
    required this.column,
  });

  /// drift 表类（`EpubBooks`）；生成的表类是 `$` + 它 + `Table`。
  final String tableClass;

  /// 列在表类上的 getter 名（`uid`）。
  final String getter;

  /// SQL 表名 / 列名。
  final String table;
  final String column;

  /// 规则的 kind：`epub_books.uid`。
  String get kind => '$table.$column';
}

/// `fushi_partial_index_lookup` 的账。规则说明见
/// `lib/src/rules/partial_index_lookup.dart`。
abstract final class PartialIndexLookups {
  static const String ruleName = 'fushi_partial_index_lookup';

  /// 数据库目录（表声明所在）。
  static const String databaseDir = 'packages/fushi_core/lib/src/database/';

  /// 全部部分索引键列。与表声明上的 `@TableIndex.sql` 一一对应，由
  /// `test/partial_index_lookup_alignment_test.dart` 钉住：新声明一条、改名或删掉都会红。
  static const List<PartialIndexKey> keys = <PartialIndexKey>[
    PartialIndexKey(
      tableClass: 'Audiobooks',
      getter: 'audiobookId',
      table: 'audiobooks',
      column: 'audiobook_id',
    ),
    PartialIndexKey(
      tableClass: 'EpubBooks',
      getter: 'uid',
      table: 'epub_books',
      column: 'uid',
    ),
    PartialIndexKey(
      tableClass: 'Profiles',
      getter: 'uid',
      table: 'profiles',
      column: 'uid',
    ),
  ];

  /// 迁移步骤是按当时的 schema 写死的一次性 SQL，不走运行期索引。
  static const List<String> frozenMigrations = <String>[
    '${databaseDir}migrations/',
    '${databaseDir}database.dart',
  ];

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: const <String>[
      'fushi/lib/',
      'packages/fushi_anki/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_cli/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_corpus/lib/',
      'packages/fushi_dictionary/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_music/lib/',
      'packages/fushi_rwkv/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_srs/lib/',
    ],
    kinds: <String>{for (final PartialIndexKey k in keys) k.kind},
    allowances: const <Allowance>[],
    uncounted: <String, List<String>>{
      for (final PartialIndexKey k in keys) k.kind: frozenMigrations,
    },
  );
}
