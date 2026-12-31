/// D3 受管文件账本的触发器（设计 §3.2）：由属主登记表 [ManagedFileOwnerKind] 与路径清单
/// 上的账本声明（`StoredPathColumn.ledger`）生成，不手写 SQL。新装库（`onCreate`）与升级库
/// （`s01/ddl`）建同一组。
///
/// - 每张属主表一个 `AFTER INSERT`、一个 `AFTER UPDATE OF <账本列, 主键列>` 的**入队**
///   触发器：账本列上指向受管根（[kManagedFileRoots]）的新值，在写属主行的**同一个事务**里
///   记进待分类队列 `managed_file_intake`。登记因此是属主写入事务的一部分：属主行写下之后
///   不论走哪条代码路径（仓库方法、裸 SQL、别的进程）、不论随后多快被删掉（导入失败后补偿删行），
///   它指过的文件都会进账本，不会因为「还没来得及登记属主就没了」而漏掉。
/// - 每张属主表一个 `AFTER DELETE`：删掉 `owner_kind = <该属主> AND owner_id =
///   <OLD 主键文本>` 的引用。属主删除走哪条代码路径（含外键级联）都不会漏。
/// - 每张属主表一个 `AFTER UPDATE OF <账本列, 主键列>` 的释放触发器：新值里已不再出现的
///   文件的引用删掉（「改值」释放：换封面 / 清空封面）。粘性列（`ManagedLedgerSpec
///   .releaseOnChange` 为 false，外挂字幕副本）不参与：它们区域里的引用只随属主删除（或
///   主键改变）释放。判「还在不在」按新值文本里是否出现该文件的逻辑路径（JSON 列按 JSON
///   字符串出现），是**保守**判据：漏判只会让引用多留一会儿，由运行期对账
///   （`ManagedFileLedger.syncAll`）收掉，不会误释放。
/// - `managed_file_refs` 的 `AFTER DELETE`：该文件已无引用时把 `managed_files.state`
///   （`live` / `missing`）置 `pending_delete`，交给引擎回收器。
/// - 每张属主表一个 `AFTER INSERT`、一个 `AFTER UPDATE`（不限列）的**字节失效**触发器
///   （[managedFileBytesTriggerNames]，BUG-5818 复审）：属主行一写，它引用的条目的 `bytes`
///   与 `last_verified_at` 清空（罩着它们的目录随之算待测，见 [_bytesTrigger]）。内容变动（重新制作 TTS、
///   换音频 / 字幕、同名覆盖封面）都以写属主行收尾，所以账本字节「沿用到属主行变动为止」，
///   存储页只补量清空了的条目，不在每次打开时整账本重新走盘；`last_verified_at` 一并清掉
///   是作废正在进行的那次测量（测量令牌，`ManagedMeasureTicket`）。
///
/// 队列里的值由引擎分类（`ManagedFileLedger.drainIntake`）：判「落在哪个区域」要宿主的区域
/// 登记表（`StorageRootTable.managedAreas`），那是宿主的事实、不该冻进库结构，所以触发器
/// 只按根前缀做粗筛、把值原样入队；分类时属主已不在或已不指着它的文件以待删入账，由
/// 回收器删。**释放**只看文本、与宿主无关，所以直接在触发器里做。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../storage/managed_area.dart';
import '../../../storage/storage_root_id.dart';
import '../../../storage/stored_path.dart';
import '../../../storage/stored_path_shape.dart';
import '../../../utils/stable_hash.dart';
import '../../database.dart';
import '../../stored_path_inventory.dart';

/// 有声书 / 字幕书持久目录所在的区域（`StorageArea.id`，冻结的落库值）。
const String kAudiobookPersistArea = 'audiobooks';

/// 选择器副本的受管区域（`StorageArea.id`，冻结的落库值）：`<support>/imported_videos`。
/// 视频行的 `video_path` 与 `playlist_json` 成员落在这里的是 app 从选择器临时副本收进来的
/// 副本（不是用户原件），归属主视频行（v185，拍板台 `design-b3-d3-playlist-ledger`）。
const String kPickedVideoCopiesArea = 'imported_videos';

/// iOS「文件」App 收件箱的视频批次落点（`StorageArea.id`，冻结的落库值）：
/// `<documents>/inbox_imports/video/<批次>/`。用户把文件交给 Fushi 后收件箱随之清空，
/// 收进来的视频与选择器副本同属 app 自有副本，视频行 `video_path` / `playlist_json`
/// 成员落在这里的同样归属主视频行、只由账本回收（拍板台 `design-b3-d3-playlist-ledger`）。
/// 区域只在 app 登记（服务端没有收件箱）。
const String kInboxImportsArea = 'inbox_imports';

/// 有声书 / 字幕书持久目录在 `audiobooks` 区域下的目录名：书键（`audiobooks.book_key` /
/// `srt_books.uid`）的 FNV-1a 32 位（UTF-8）十六进制。导入落盘（fushi_audio
/// `AudiobookStorage.persistDirPathUnder`）与账本登记（[ManagedDerivedDir]）共用这一个
/// 函数——名字已固化在用户磁盘上，不得漂移（金标在 fushi_core `stable_hash_test.dart`）。
String audiobookPersistDirName(String bookKey) =>
    fnv1a32Hex(utf8.encode(bookKey));

/// 属主按自己的键**派生**出、不写在任何路径列上的受管目录（BUG-5825）：有声书 / 字幕书的
/// 持久目录 `audiobooks/<audiobookPersistDirName(键)>`。导入、对齐、朗读入库都往里写，删书
/// 时整目录归回收器删，所以它和路径列上的值一样要进账本——登记成目录型受管文件，引用挂在
/// 一个**只认这一个目录**的属主种类上（[ManagedFileOwnerKind.audiobookPersistDir] /
/// [ManagedFileOwnerKind.srtBookPersistDir]），触发器据此判「键没变 = 目录还归它」，不必在
/// SQL 里算哈希。
final class ManagedDerivedDir {
  /// 见字段。
  const ManagedDerivedDir({required this.keyColumn, required this.areaId});

  /// 派生用的键列（属主表上唯一、非路径的文本列）。
  final GeneratedColumn<String> Function(FushiDatabase db) keyColumn;

  /// 目录落在的区域（`StorageArea.id`），目录是它的直接子项。
  final String areaId;

  /// [key] 派生的目录在区域下的名字；空键不派生（null）。
  String? leafOf(String key) =>
      key.isEmpty ? null : audiobookPersistDirName(key);
}

/// 受管文件的属主种类（封闭集合；`sqlValue` 是 `managed_file_refs.owner_kind` 的落库值，
/// 冻结）。每一种恰有一种登记来源：账本列（[ledgerColumnsAt]，路径清单上的声明）或派生目录
/// （[derivedDir]），二者有且只有一个（守卫 `test/migration_v183/d3_managed_files_test.dart`）；
/// 它们所在的表就是 [ownerTable]。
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

  /// `video_playback_settings`（副字幕源：app 拷进 `video_subtitles` 的副本）。第 3 批
  /// F5b（§10.1 拍板）新建的表，设计 §3.2 列属主集合时还没有它。
  videoPlaybackSetting('video_playback_setting'),

  /// `video_download_job_subtitles`（下载任务的字幕暂存 / 落位副本，在
  /// `video_subtitles` 里）。落库值沿用设计 §3.2 的 `video_download_job`：下载任务的几张
  /// 表里只有这一张的路径列落在受管区域（`observed_save_path` / `final_absolute_path`
  /// 在用户的下载根里，不归账本）。
  videoDownloadJob('video_download_job'),

  /// `audiobooks` 行的持久目录（按 `book_key` 派生，[ManagedDerivedDir]，BUG-5825）。与
  /// [audiobook] 分开成一种：同一行的路径列改值时只按路径列判释放，不会误放持久目录。
  audiobookPersistDir('audiobook_persist_dir'),

  /// `srt_books` 行的持久目录（按 `uid` 派生，同 [audiobookPersistDir]）。
  srtBookPersistDir('srt_book_persist_dir');

  const ManagedFileOwnerKind(this.sqlValue);

  /// 落库值（冻结）。
  final String sqlValue;

  /// 本种类的派生目录声明；按路径列登记的种类为 null。
  ManagedDerivedDir? get derivedDir => switch (this) {
    ManagedFileOwnerKind.audiobookPersistDir => ManagedDerivedDir(
      keyColumn: (FushiDatabase db) => db.audiobooks.bookKey,
      areaId: kAudiobookPersistArea,
    ),
    ManagedFileOwnerKind.srtBookPersistDir => ManagedDerivedDir(
      keyColumn: (FushiDatabase db) => db.srtBooks.uid,
      areaId: kAudiobookPersistArea,
    ),
    _ => null,
  };

  /// 回填段名（`d3/<属主表>`；派生目录种类与同表的路径列种类分段：`d3/<属主表>/persist_dir`）。
  String segmentId(FushiDatabase db) {
    final String table = ownerTable(db).actualTableName;
    return derivedDir == null ? 'd3/$table' : 'd3/$table/persist_dir';
  }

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
    ManagedFileOwnerKind.videoDownloadJob => db.videoDownloadJobSubtitles,
    ManagedFileOwnerKind.audiobookPersistDir => db.audiobooks,
    ManagedFileOwnerKind.srtBookPersistDir => db.srtBooks,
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

  /// 本属主在 [schemaVersion] 的库里的账本列（路径清单里 `ledger.owner` 是本种类的列）。
  List<StoredPathColumn> ledgerColumnsAt(
    int schemaVersion,
  ) => <StoredPathColumn>[
    for (final StoredPathColumn column in storedPathColumnsAt(schemaVersion))
      if (column.ledger?.owner == this) column,
  ];

  /// 本属主表的删除触发器名。
  String get triggerName => 'managed_file_refs_owner_${sqlValue}_ad';

  /// 本属主表的改值释放触发器名。
  String get updateTriggerName => 'managed_file_refs_owner_${sqlValue}_au';

  /// 本属主表的插入入队触发器名。
  String get intakeInsertTriggerName => 'managed_file_intake_${sqlValue}_ai';

  /// 本属主表的改值入队触发器名。
  String get intakeUpdateTriggerName => 'managed_file_intake_${sqlValue}_au';
}

/// 无引用即置 `pending_delete` 的触发器名。
const String kManagedFileReleaseTriggerName = 'managed_file_refs_release';

/// 引用行对应文件的逻辑路径文本（`fushi-root://<root>/<rel>`）的 SQL 表达式。
const String _kRefPathSql =
    "'${StoredPath.rootPrefix}' || managed_file_refs.root_id || '/' || "
    'managed_file_refs.rel_path';

/// [column] 的新值里还出现引用行那个文件的条件（见库文档：保守判据）。
///
/// 结果恒为 0 / 1、不为 NULL：几列的条件按 `OR` 拼起来再取 `NOT`，任何一列给出 NULL
/// （JSON 列为 NULL 时 `instr` 是 NULL）都会让整个判据变成 NULL、该释放的引用不释放——
/// 同一张表上有可空 JSON 账本列（`video_books.playlist_json`，v185）时就会发生。
String _stillNamedSql(StoredPathColumn column, FushiDatabase db) {
  final String value = 'NEW."${column.of(db).name}"';
  return switch (column.shape) {
    BarePathShape() || SubtitleSourceShape() => '$value IS $_kRefPathSql',
    _ => '(coalesce(instr($value, json_quote($_kRefPathSql)), 0) > 0)',
  };
}

/// [kind] 的改值释放触发器。
///
/// 派生目录种类（[ManagedFileOwnerKind.derivedDir]）的引用只有那一个目录：键列没变就还归
/// 它，键列或主键变了就释放（新键的目录由入队值登记）。
Trigger _updateTrigger(
  ManagedFileOwnerKind kind,
  FushiDatabase db, {
  required int schemaVersion,
}) {
  final TableInfo<Table, Object?> table = kind.ownerTable(db);
  final ManagedDerivedDir? derived = kind.derivedDir;
  // 粘性列（`releaseOnChange: false`）改值不释放：不看它们，它们区域里的引用也不删。
  final List<StoredPathColumn> columns = <StoredPathColumn>[
    for (final StoredPathColumn column in kind.ledgerColumnsAt(schemaVersion))
      if (column.ledger!.releaseOnChange) column,
  ];
  final List<String> stickyAreas = <String>[
    for (final StoredPathColumn column in kind.ledgerColumnsAt(schemaVersion))
      if (!column.ledger!.releaseOnChange) ...column.ledger!.areas,
  ]..sort();
  final List<String> named = <String>[
    for (final StoredPathColumn column in columns) column.of(db).name,
    if (derived != null) derived.keyColumn(db).name,
  ];
  final List<String> watched = <String>[
    for (final String name in named) '"$name"',
    for (final GeneratedColumn<Object> pk in table.$primaryKey)
      if (!named.contains(pk.name)) '"${pk.name}"',
  ];
  final String oldId = kind.ownerIdSql(db);
  final String newId = kind.ownerIdSql(db, row: 'NEW');
  final String stillNamed;
  if (derived != null) {
    final String key = derived.keyColumn(db).name;
    stillNamed = 'NEW."$key" IS OLD."$key"';
  } else if (columns.isEmpty) {
    stillNamed = '0';
  } else {
    stillNamed = <String>[
      for (final StoredPathColumn column in columns) _stillNamedSql(column, db),
    ].join(' OR ');
  }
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

/// [value] 是否可能含受管根下的逻辑路径（入队粗筛：只看根前缀，区域由引擎分类）。
String _mayNameManagedRootSql(String value) {
  final List<String> roots = <String>[
    for (final StorageRootId root in kManagedFileRoots)
      "instr($value, '${StoredPath.rootPrefix}${root.name}/') > 0",
  ]..sort();
  return '$value IS NOT NULL AND (${roots.join(' OR ')})';
}

/// [kind] 的入队触发器：[update] 为 false 是 `AFTER INSERT`，否则是 `AFTER UPDATE OF`
/// 账本列与主键列（只入队值变了、或主键变了的列）。
///
/// 派生目录种类入队的是**键**（列名记键列名），由引擎分类时派生出目录（SQL 里不算哈希）；
/// 空键不入队（不派生目录）。
Trigger _intakeTrigger(
  ManagedFileOwnerKind kind,
  FushiDatabase db, {
  required bool update,
  required int schemaVersion,
}) {
  final TableInfo<Table, Object?> table = kind.ownerTable(db);
  final ManagedDerivedDir? derived = kind.derivedDir;
  final String newId = kind.ownerIdSql(db, row: 'NEW');
  final String oldId = kind.ownerIdSql(db);
  // （列名, 入队条件）：路径列按受管根前缀粗筛，派生目录的键列只要非空。
  final List<(String, String)> sources = <(String, String)>[
    for (final StoredPathColumn column in kind.ledgerColumnsAt(schemaVersion))
      (
        column.of(db).name,
        _mayNameManagedRootSql('NEW."${column.of(db).name}"'),
      ),
    if (derived != null)
      (
        derived.keyColumn(db).name,
        'NEW."${derived.keyColumn(db).name}" IS NOT NULL AND '
            'NEW."${derived.keyColumn(db).name}" != \'\'',
      ),
  ];
  final List<String> inserts = <String>[];
  for (final (String name, String filter) in sources) {
    final String value = 'NEW."$name"';
    final String changed = update
        ? ' AND ($value IS NOT OLD."$name" OR $newId IS NOT $oldId)'
        : '';
    inserts.add(
      'INSERT INTO managed_file_intake (owner_kind, owner_id, column_name, '
      "value) SELECT '${kind.sqlValue}', $newId, '$name', $value "
      'WHERE $filter$changed;',
    );
  }
  if (!update) {
    return Trigger(
      'CREATE TRIGGER ${kind.intakeInsertTriggerName} AFTER INSERT ON '
      '"${table.actualTableName}" BEGIN ${inserts.join(' ')} END',
      kind.intakeInsertTriggerName,
    );
  }
  final Set<String> sourceNames = <String>{
    for (final (String name, String _) in sources) name,
  };
  final List<String> watched = <String>[
    for (final String name in sourceNames) '"$name"',
    for (final GeneratedColumn<Object> pk in table.$primaryKey)
      if (!sourceNames.contains(pk.name)) '"${pk.name}"',
  ];
  return Trigger(
    'CREATE TRIGGER ${kind.intakeUpdateTriggerName} AFTER UPDATE OF '
    '${watched.join(', ')} ON "${table.actualTableName}" BEGIN '
    '${inserts.join(' ')} END',
    kind.intakeUpdateTriggerName,
  );
}

/// 属主表 → 落在它上面的属主种类（同一张表的种类共用一个主键公式）。
Map<TableInfo<Table, Object?>, List<ManagedFileOwnerKind>> _kindsByOwnerTable(
  FushiDatabase db,
) {
  final Map<TableInfo<Table, Object?>, List<ManagedFileOwnerKind>> out =
      <TableInfo<Table, Object?>, List<ManagedFileOwnerKind>>{};
  for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) {
    (out[kind.ownerTable(db)] ??= <ManagedFileOwnerKind>[]).add(kind);
  }
  return out;
}

/// 属主表 [table] 的字节失效触发器名（[insert] 为 true 是 `AFTER INSERT` 那个）。
String _bytesTriggerName(
  TableInfo<Table, Object?> table, {
  required bool insert,
}) => 'managed_files_bytes_${table.actualTableName}_${insert ? 'ai' : 'au'}';

/// 全部字节失效触发器的名字（见库文档）。
List<String> managedFileBytesTriggerNames(FushiDatabase db) => <String>[
  for (final TableInfo<Table, Object?> table in _kindsByOwnerTable(db).keys)
    for (final bool insert in const <bool>[true, false])
      _bytesTriggerName(table, insert: insert),
];

/// 属主表 [table]（上面的种类是 [kinds]）的字节失效触发器（见库文档）。
///
/// 只在新行确实引用着账本条目时动（`WHEN EXISTS`，按 `idx_managed_file_refs_owner` 查），
/// 没有引用的属主写入不碰账本；清的是它直接引用的条目（按主键）。罩着这些条目的目录型
/// 条目不在触发器里找（SQL 里按前缀找祖先只能扫全表，触发器里又不能用 `WITH`）：目录里
/// 有登记过的文件待测时，目录的字节也算待测，由账本读取时按「最外层」关系派生
/// （`ManagedFileLedger.usageEntries` / `checkoutForMeasure`）。`INSERT` 也要：`INSERT OR
/// REPLACE` / 同主键重插不走 `UPDATE`，但旧引用还挂在同一个主键上。
Trigger _bytesTrigger(
  TableInfo<Table, Object?> table,
  List<ManagedFileOwnerKind> kinds,
  FushiDatabase db, {
  required bool insert,
}) {
  final String newId = kinds.first.ownerIdSql(db, row: 'NEW');
  final String kindList = <String>[
    for (final ManagedFileOwnerKind kind in kinds) "'${kind.sqlValue}'",
  ].join(', ');
  final String owned = 'owner_kind IN ($kindList) AND owner_id = $newId';
  final String name = _bytesTriggerName(table, insert: insert);
  return Trigger(
    'CREATE TRIGGER $name AFTER ${insert ? 'INSERT' : 'UPDATE'} ON '
    '"${table.actualTableName}" WHEN EXISTS (SELECT 1 FROM managed_file_refs '
    'WHERE $owned) BEGIN '
    'UPDATE managed_files SET bytes = NULL, last_verified_at = NULL WHERE '
    '(bytes IS NOT NULL OR last_verified_at IS NOT NULL) AND '
    '(root_id, rel_path) IN (SELECT root_id, rel_path FROM managed_file_refs '
    'WHERE $owned); '
    'END',
    name,
  );
}

/// 全部受管文件触发器（每张属主表一个删除、一个改值释放、两个入队；每张属主表两个字节
/// 失效；一个释放触发器）。[schemaVersion] 是库此刻的结构版本，见 [storedPathColumnsAt]。
List<Trigger> managedFileTriggers(
  FushiDatabase db, {
  required int schemaVersion,
}) => <Trigger>[
  for (final MapEntry<TableInfo<Table, Object?>, List<ManagedFileOwnerKind>> e
      in _kindsByOwnerTable(db).entries)
    for (final bool insert in const <bool>[true, false])
      _bytesTrigger(e.key, e.value, db, insert: insert),
  for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) ...[
    Trigger(
      'CREATE TRIGGER ${kind.triggerName} AFTER DELETE ON '
      '"${kind.ownerTable(db).actualTableName}" BEGIN '
      'DELETE FROM managed_file_refs WHERE owner_kind = '
      "'${kind.sqlValue}' AND owner_id = ${kind.ownerIdSql(db)}; END",
      kind.triggerName,
    ),
    _updateTrigger(kind, db, schemaVersion: schemaVersion),
    _intakeTrigger(kind, db, update: false, schemaVersion: schemaVersion),
    _intakeTrigger(kind, db, update: true, schemaVersion: schemaVersion),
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
Future<void> createManagedFileTriggers(
  FushiDatabase db,
  Migrator m, {
  required int schemaVersion,
}) async {
  for (final Trigger trigger in managedFileTriggers(
    db,
    schemaVersion: schemaVersion,
  )) {
    await m.createTrigger(trigger);
  }
}

/// 按当前账本声明重建全部受管文件触发器（同名先删再建）。账本声明变了的台阶调它
/// （v185：`video_books.video_path` / `playlist_json` 加了账本声明），升级库与新装库因此
/// 是同一组触发器。幂等。
Future<void> recreateManagedFileTriggers(
  FushiDatabase db,
  Migrator m, {
  required int schemaVersion,
}) async {
  for (final Trigger trigger in managedFileTriggers(
    db,
    schemaVersion: schemaVersion,
  )) {
    await db.customStatement('DROP TRIGGER IF EXISTS "${trigger.entityName}"');
    await m.createTrigger(trigger);
  }
}
