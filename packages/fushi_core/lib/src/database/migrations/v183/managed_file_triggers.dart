/// D3 受管文件账本的触发器（设计 §3.2）：由属主登记表 [ManagedFileOwnerKind] 与路径清单
/// 上的账本声明（`StoredPathColumn.ledger`）生成，不手写 SQL。新装库（`onCreate`）与升级库
/// （`s01/ddl`）建同一组。
///
/// - 每张属主表一个 `AFTER DELETE`：删掉 `owner_kind = <该属主> AND owner_id =
///   <OLD 主键文本>` 的引用。属主删除走哪条代码路径（含外键级联）都不会漏。
/// - 每张属主表一个 `AFTER UPDATE OF <账本列, 主键列>`：新值里已不再出现的文件的引用删掉
///   （「改值」释放：换封面 / 清空封面）。粘性列（`ManagedLedgerSpec.releaseOnChange` 为
///   false，外挂字幕副本）不参与：它们区域里的引用只随属主删除（或主键改变）释放。判「还在不在」按新值文本里是否出现该
///   文件的逻辑路径（JSON 列按 JSON 字符串出现），是**保守**判据：漏判只会让引用多留一会儿，
///   由运行期对账（`ManagedFileLedger.syncAll`）收掉，不会误释放。
/// - `managed_file_refs` 的 `AFTER DELETE`：该文件已无引用时把 `managed_files.state`
///   （`live` / `missing`）置 `pending_delete`，交给引擎回收器。
///
/// 登记（新值的文件进账本）不在触发器里：判「落在哪个区域」要宿主的区域登记表
/// （`StorageRootTable.managedAreas`），那是宿主的事实、不该冻进库结构；由引擎的账本
/// 跟随者在属主表变化后按 `ManagedFileLedger.uncoveredOwners` 补登记。**释放**只看文本、
/// 与宿主无关，所以放在触发器里：属主删除 / 改值走哪条代码路径都不会漏释放。
library;

import 'package:drift/drift.dart';

import '../../../storage/stored_path.dart';
import '../../../storage/stored_path_shape.dart';
import '../../database.dart';
import '../../stored_path_inventory.dart';

/// 受管文件的属主种类（封闭集合；`sqlValue` 是 `managed_file_refs.owner_kind` 的落库值，
/// 冻结）。每一种都至少有一列账本列（守卫 `managed_file_ledger_test.dart`），账本列所在的表
/// 就是 [ownerTable]。
enum ManagedFileOwnerKind {
  /// `epub_books`。
  epubBook('epub_book'),

  /// `video_books`。
  videoBook('video_book'),

  /// `srt_books`。
  srtBook('srt_book'),

  /// `audiobooks`。
  audiobook('audiobook'),

  /// `galgames`。
  galgame('galgame'),

  /// `media_collections`。
  mediaCollection('media_collection'),

  /// `media_images`。
  mediaImage('media_image'),

  /// `item_images`。
  itemImage('item_image'),

  /// `collection_relations`。
  collectionRelation('collection_relation'),

  /// `video_metadata_extras`。
  videoMetadataExtra('video_metadata_extra'),

  /// `collection_scrape_meta`。
  collectionScrapeMeta('collection_scrape_meta'),

  /// `video_playback_settings`（副字幕源：app 拷进 `video_subtitles` 的副本）。
  videoPlaybackSetting('video_playback_setting');

  const ManagedFileOwnerKind(this.sqlValue);

  /// 落库值（冻结）。
  final String sqlValue;

  /// 属主表。
  TableInfo<Table, Object?> ownerTable(FushiDatabase db) => switch (this) {
    ManagedFileOwnerKind.epubBook => db.epubBooks,
    ManagedFileOwnerKind.videoBook => db.videoBooks,
    ManagedFileOwnerKind.srtBook => db.srtBooks,
    ManagedFileOwnerKind.audiobook => db.audiobooks,
    ManagedFileOwnerKind.galgame => db.galgames,
    ManagedFileOwnerKind.mediaCollection => db.mediaCollections,
    ManagedFileOwnerKind.mediaImage => db.mediaImages,
    ManagedFileOwnerKind.itemImage => db.itemImages,
    ManagedFileOwnerKind.collectionRelation => db.collectionRelations,
    ManagedFileOwnerKind.videoMetadataExtra => db.videoMetadataExtras,
    ManagedFileOwnerKind.collectionScrapeMeta => db.collectionScrapeMeta,
    ManagedFileOwnerKind.videoPlaybackSetting => db.videoPlaybackSettings,
  };

  /// 落库值 → 种类；不认识的值为 null（库里不该有）。
  static ManagedFileOwnerKind? fromSql(String value) {
    for (final ManagedFileOwnerKind kind in values) {
      if (kind.sqlValue == value) return kind;
    }
    return null;
  }

  /// 属主主键在触发器里的文本形态：单列主键 `CAST(<row>."col" AS TEXT)`，复合主键
  /// `json_array(<row>."a", <row>."b", …)`（按主键声明顺序）。运行期登记引用的
  /// `ManagedFileLedger` 用同一公式（`row: 't'` 是查询里的表别名）。
  String ownerIdSql(FushiDatabase db, {String row = 'OLD'}) {
    final List<String> columns = <String>[
      for (final GeneratedColumn<Object> column in ownerTable(db).$primaryKey)
        '$row."${column.name}"',
    ];
    if (columns.isEmpty) {
      throw StateError('${ownerTable(db).actualTableName} has no primary key');
    }
    return columns.length == 1
        ? 'CAST(${columns.single} AS TEXT)'
        : 'json_array(${columns.join(', ')})';
  }

  /// 本属主的账本列（路径清单里 `ledger.owner` 是本种类的列）。
  List<StoredPathColumn> ledgerColumns() => <StoredPathColumn>[
    for (final StoredPathColumn column in kStoredPathColumns)
      if (column.ledger?.owner == this) column,
  ];

  /// 本属主表的删除触发器名。
  String get triggerName => 'managed_file_refs_owner_${sqlValue}_ad';

  /// 本属主表的改值释放触发器名。
  String get updateTriggerName => 'managed_file_refs_owner_${sqlValue}_au';
}

/// 无引用即置 `pending_delete` 的触发器名。
const String kManagedFileReleaseTriggerName = 'managed_file_refs_release';

/// 引用行对应文件的逻辑路径文本（`fushi-root://<root>/<rel>`）的 SQL 表达式。
const String _kRefPathSql =
    "'${StoredPath.rootPrefix}' || managed_file_refs.root_id || '/' || "
    'managed_file_refs.rel_path';

/// [column] 的新值里还出现引用行那个文件的条件（见库文档：保守判据）。
String _stillNamedSql(StoredPathColumn column, FushiDatabase db) {
  final String value = 'NEW."${column.of(db).name}"';
  return switch (column.shape) {
    BarePathShape() || SubtitleSourceShape() => '$value IS $_kRefPathSql',
    _ => '(instr($value, json_quote($_kRefPathSql)) > 0)',
  };
}

/// [kind] 的改值释放触发器。
Trigger _updateTrigger(ManagedFileOwnerKind kind, FushiDatabase db) {
  final TableInfo<Table, Object?> table = kind.ownerTable(db);
  // 粘性列（`releaseOnChange: false`）改值不释放：不看它们，它们区域里的引用也不删。
  final List<StoredPathColumn> columns = <StoredPathColumn>[
    for (final StoredPathColumn column in kind.ledgerColumns())
      if (column.ledger!.releaseOnChange) column,
  ];
  final List<String> stickyAreas = <String>[
    for (final StoredPathColumn column in kind.ledgerColumns())
      if (!column.ledger!.releaseOnChange) ...column.ledger!.areas,
  ]..sort();
  final List<String> watched = <String>[
    for (final StoredPathColumn column in columns) '"${column.of(db).name}"',
    for (final GeneratedColumn<Object> pk in table.$primaryKey)
      if (!columns.any((StoredPathColumn c) => c.of(db).name == pk.name))
        '"${pk.name}"',
  ];
  final String oldId = kind.ownerIdSql(db);
  final String newId = kind.ownerIdSql(db, row: 'NEW');
  final String stillNamed = columns.isEmpty
      ? '0'
      : <String>[
          for (final StoredPathColumn column in columns)
            _stillNamedSql(column, db),
        ].join(' OR ');
  final String stickyList = <String>[
    for (final String area in stickyAreas.toSet()) "'$area'",
  ].join(', ');
  final String releasable = stickyAreas.isEmpty
      ? 'NOT ($stillNamed)'
      : 'NOT ($stillNamed) AND NOT EXISTS (SELECT 1 FROM managed_files f '
            'WHERE f.root_id = managed_file_refs.root_id AND f.rel_path = '
            'managed_file_refs.rel_path AND f.area_id IN ($stickyList))';
  return Trigger(
    'CREATE TRIGGER ${kind.updateTriggerName} AFTER UPDATE OF '
    '${watched.join(', ')} ON "${table.actualTableName}" BEGIN '
    "DELETE FROM managed_file_refs WHERE owner_kind = '${kind.sqlValue}' "
    'AND owner_id = $oldId AND ($newId IS NOT $oldId OR ($releasable)); '
    'END',
    kind.updateTriggerName,
  );
}

/// 全部受管文件触发器（每张属主表一个删除、一个改值释放 + 释放触发器）。
List<Trigger> managedFileTriggers(FushiDatabase db) => <Trigger>[
  for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) ...[
    Trigger(
      'CREATE TRIGGER ${kind.triggerName} AFTER DELETE ON '
      '"${kind.ownerTable(db).actualTableName}" BEGIN '
      'DELETE FROM managed_file_refs WHERE owner_kind = '
      "'${kind.sqlValue}' AND owner_id = ${kind.ownerIdSql(db)}; END",
      kind.triggerName,
    ),
    _updateTrigger(kind, db),
  ],
  Trigger(
    'CREATE TRIGGER $kManagedFileReleaseTriggerName AFTER DELETE ON '
    'managed_file_refs WHEN NOT EXISTS (SELECT 1 FROM managed_file_refs r '
    'WHERE r.root_id = OLD.root_id AND r.rel_path = OLD.rel_path) BEGIN '
    "UPDATE managed_files SET state = 'pending_delete', state_since = "
    "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER) "
    'WHERE root_id = OLD.root_id AND rel_path = OLD.rel_path '
    "AND state != 'pending_delete'; "
    'END',
    kManagedFileReleaseTriggerName,
  ),
];

/// 建全部受管文件触发器（`onCreate` 与 `s01/ddl` 共用）。
Future<void> createManagedFileTriggers(FushiDatabase db, Migrator m) async {
  for (final Trigger trigger in managedFileTriggers(db)) {
    await m.createTrigger(trigger);
  }
}
