/// D3 受管文件账本的触发器（设计 §3.2）：由属主登记表 [ManagedFileOwnerKind] 生成，
/// 不手写 SQL。新装库（`onCreate`）与升级库（`s01/ddl`）建同一组。
///
/// - 每张属主表一个 `AFTER DELETE`：删掉 `owner_kind = <该属主> AND owner_id =
///   <OLD 主键文本>` 的引用。属主删除走哪条代码路径（含外键级联）都不会漏。
/// - `managed_file_refs` 的 `AFTER DELETE`：该文件已无引用时把 `managed_files.state`
///   从 `live` 置 `pending_delete`，交给引擎回收器。
///
/// 触发器只兜删除，不兜改值：换封面 / 换字幕这类「改值」走 `ManagedStore.adopt`（D3）。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 受管文件的属主种类（封闭集合；`sqlValue` 是 `managed_file_refs.owner_kind` 的落库值，
/// 冻结）。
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

  /// `video_download_jobs`。
  videoDownloadJob('video_download_job');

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
    ManagedFileOwnerKind.videoDownloadJob => db.videoDownloadJobs,
  };

  /// 属主主键在触发器里的文本形态：单列主键 `CAST(<row>."col" AS TEXT)`，复合主键
  /// `json_array(<row>."a", <row>."b", …)`（按主键声明顺序）。运行期登记引用的
  /// `ManagedStore` 必须用同一公式，见 [ownerIdSql]。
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

  /// 本属主表的删除触发器名。
  String get triggerName => 'managed_file_refs_owner_${sqlValue}_ad';
}

/// 无引用即置 `pending_delete` 的触发器名。
const String kManagedFileReleaseTriggerName = 'managed_file_refs_release';

/// 全部受管文件触发器（每张属主表一个 + 释放触发器）。
List<Trigger> managedFileTriggers(FushiDatabase db) => <Trigger>[
  for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
    Trigger(
      'CREATE TRIGGER ${kind.triggerName} AFTER DELETE ON '
      '"${kind.ownerTable(db).actualTableName}" BEGIN '
      'DELETE FROM managed_file_refs WHERE owner_kind = '
      "'${kind.sqlValue}' AND owner_id = ${kind.ownerIdSql(db)}; END",
      kind.triggerName,
    ),
  Trigger(
    'CREATE TRIGGER $kManagedFileReleaseTriggerName AFTER DELETE ON '
    'managed_file_refs WHEN NOT EXISTS (SELECT 1 FROM managed_file_refs r '
    'WHERE r.root_id = OLD.root_id AND r.rel_path = OLD.rel_path) BEGIN '
    "UPDATE managed_files SET state = 'pending_delete', state_since = "
    "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER) "
    "WHERE root_id = OLD.root_id AND rel_path = OLD.rel_path AND state = 'live'; "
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
