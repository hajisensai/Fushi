/// 受管文件账本（第 3 批 D3，设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.2）
/// 的库侧唯一实现：`managed_files` / `managed_file_refs` 两张表的全部读写都在这里。
///
/// ## 事实来源
///
/// 引用的事实来源是属主行上的路径列（路径清单 `kStoredPathColumns` 里带
/// [ManagedLedgerSpec] 的列）：`managed_file_refs` 是从它们派生的索引。三条路维持派生关系：
///
/// | 事件 | 谁做 |
/// |---|---|
/// | 属主删除（含外键级联） | 库触发器删引用（`managed_file_triggers.dart`） |
/// | 属主改值（换封面 / 换字幕 / 清空） | 库触发器释放新值里已不出现的引用 |
/// | 属主新值登记 | 引擎账本跟随者：属主表一变就按 [uncoveredOwners] 找没登记的行、[syncOwners] 补 |
/// | 兜底 | 低频对账 [syncAll]：按全部属主行重建引用（恢复备份后首轮对账就是它） |
///
/// 引用数归零的文件由触发器置 `pending_delete`，**只有**引擎的 `ManagedFileReclaimer`
/// 删文件；它删之前用 [referencedAnywhere] 对全部路径列做一次权威核对（任何一列还指着就
/// 复活，不删），所以索引短暂落后（跟随者还没补登记）只会让文件多留一会儿，不会误删。
///
/// ## 登记口径
///
/// 一条值进账本，当且仅当：列有账本声明；值是 `fushi-root://`、根在 [kManagedFileRoots]；
/// 落在宿主区域表（[ManagedAreaTable]，`StorageRootTable.managedAreas`）的某个区域里、且该
/// 区域在本列声明的 [ManagedLedgerSpec.areas] 之内。其余（来源里的文件、外部路径、URL、
/// 根下别处的文件）不登记、永远不由账本删除。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../storage/managed_area.dart';
import '../storage/storage_root_id.dart';
import '../storage/stored_path.dart';
import '../storage/stored_path_shape.dart';
import 'database.dart';
import 'migrations/v183/managed_file_triggers.dart';
import 'stored_path_inventory.dart';

/// 一列路径列的账本声明（见库文档「登记口径」）。
final class ManagedLedgerSpec {
  /// 见字段。
  const ManagedLedgerSpec(
    this.owner, {
    required this.areas,
    this.isDir = false,
    this.releaseOnChange = true,
  });

  /// 属主种类；列所在的表必须是 [ManagedFileOwnerKind.ownerTable]。
  final ManagedFileOwnerKind owner;

  /// 本列的值落在这些区域（`StorageArea.id`）里才算属主自有。
  final Set<String> areas;

  /// 值是目录（书的解压目录、有声书音频目录）：按目录记一条，回收时整目录删。
  final bool isDir;

  /// 属主改值时是否释放旧值的引用。false = 「粘性」：属主活着时登记过的文件一直留着、
  /// 只在属主删除时一并释放（外挂字幕副本：库里只记最后选中的一份，换回前一集时还要用
  /// 前一份）。粘性按区域认：本属主粘性列声明的区域里的引用，改值时都不释放。
  final bool releaseOnChange;
}

/// `managed_files.state` 的取值。
enum ManagedFileState {
  /// 有引用（或刚被对账确认存在）。
  live('live'),

  /// 引用数归零，等回收器删。
  pendingDelete('pending_delete'),

  /// 有引用但磁盘上不在了（对账发现）。
  missing('missing');

  const ManagedFileState(this.sqlValue);

  /// 落库值（冻结）。
  final String sqlValue;
}

/// 账本里一个文件的键。
final class ManagedFileKey {
  /// 见字段。
  const ManagedFileKey(this.root, this.rel);

  /// 根。
  final StorageRootId root;

  /// 根下相对路径（与 `StoredPath` 的 rel 同口径）。
  final String rel;

  /// 逻辑路径。
  RootedPath get stored => RootedPath(root, rel);

  /// 逻辑路径文本（`fushi-root://<root>/<rel>`）。
  String get encoded => '${StoredPath.rootPrefix}${root.name}/$rel';

  @override
  bool operator ==(Object other) =>
      other is ManagedFileKey && other.root == root && other.rel == rel;

  @override
  int get hashCode => Object.hash(root, rel);

  @override
  String toString() => encoded;
}

/// 一次 [ManagedFileLedger.syncOwners] / [ManagedFileLedger.syncAll] 的计数（迁移段写进
/// `detail_json`，运行期只记日志）。
final class ManagedLedgerSyncReport {
  /// 新登记的引用。
  int refsAdded = 0;

  /// 删掉的过时引用（属主值已不指向它 / 属主已不在）。
  int refsReleased = 0;

  /// 账本列上是受管根的值、却不在本列声明的区域里（不登记，只计数）。
  int outsideArea = 0;

  /// 解不开的值（坏 JSON、不合法的逻辑路径），不登记，只计数。
  int unparsable = 0;

  /// 合进 [other]。
  void add(ManagedLedgerSyncReport other) {
    refsAdded += other.refsAdded;
    refsReleased += other.refsReleased;
    outsideArea += other.outsideArea;
    unparsable += other.unparsable;
  }

  /// 有没有写库。
  bool get wrote => refsAdded > 0 || refsReleased > 0;

  /// 诊断形态。
  Map<String, Object?> toDetail() => <String, Object?>{
    'refsAdded': refsAdded,
    'refsReleased': refsReleased,
    'outsideArea': outsideArea,
    'unparsable': unparsable,
  };
}

/// 某区域在账本里的用量。
typedef ManagedAreaUsage = ({int files, int measuredBytes, int unmeasured});

/// 属主想登记的一个文件。
final class _Wanted {
  const _Wanted(this.key, this.areaId, this.isDir);

  final ManagedFileKey key;
  final String areaId;
  final bool isDir;
}

/// 收集一个值里的全部路径元素（[PathValueShape.rewrite] 的只读用法）。
final class _CollectPathElements implements PathElementMapper {
  final List<String> paths = <String>[];

  @override
  String path(String value) {
    paths.add(value);
    return value;
  }

  @override
  String fileUri(String value) {
    paths.add(value);
    return value;
  }
}

/// SQLite 一条语句的变量上限之内的分批大小。
const int _kChunk = 400;

/// 库侧账本（见库文档）。
final class ManagedFileLedger {
  /// [areas] 是宿主的受管区域表；[now] 只给测试。
  ManagedFileLedger(this._db, this.areas, {int Function()? now})
    : _now = now ?? _wallClockMs;

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _db;

  /// 宿主的受管区域表。
  final ManagedAreaTable areas;

  final int Function() _now;

  // ── 登记 ─────────────────────────────────────────────────────────────

  /// 按属主行的当前值重建 [kind] 的引用：[ownerIds] 为 null 时是全表（迁移回填 / 对账），
  /// 否则只处理这些属主（跟随者补登记）。不在表里的属主（已删）的引用一并删掉。
  ///
  /// 在一个事务里做完（调用方已在事务里时并进去）。
  Future<ManagedLedgerSyncReport> syncOwners(
    ManagedFileOwnerKind kind, {
    Iterable<String>? ownerIds,
  }) {
    final List<String>? ids = ownerIds?.toSet().toList(growable: false);
    if (ids != null && ids.isEmpty) {
      return Future<ManagedLedgerSyncReport>.value(ManagedLedgerSyncReport());
    }
    return _db.transaction(() => _syncOwners(kind, ids));
  }

  /// 全部属主种类各做一次全表 [syncOwners]。
  Future<ManagedLedgerSyncReport> syncAll() async {
    final ManagedLedgerSyncReport total = ManagedLedgerSyncReport();
    for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) {
      total.add(await syncOwners(kind));
    }
    return total;
  }

  Future<ManagedLedgerSyncReport> _syncOwners(
    ManagedFileOwnerKind kind,
    List<String>? ownerIds,
  ) async {
    final ManagedLedgerSyncReport report = ManagedLedgerSyncReport();
    final Map<String, Map<ManagedFileKey, _Wanted>> wanted = await _wantedOf(
      kind,
      ownerIds,
      report,
    );
    final Map<String, Map<ManagedFileKey, String>> existing = await _refsOf(
      kind,
      ownerIds,
    );
    final Set<String> sticky = _stickyAreas(kind);
    final int now = _now();
    final List<(String, _Wanted)> add = <(String, _Wanted)>[];
    final List<(String, ManagedFileKey)> release = <(String, ManagedFileKey)>[];
    for (final MapEntry<String, Map<ManagedFileKey, _Wanted>> e
        in wanted.entries) {
      final Map<ManagedFileKey, String> have =
          existing[e.key] ?? const <ManagedFileKey, String>{};
      for (final _Wanted w in e.value.values) {
        if (!have.containsKey(w.key)) add.add((e.key, w));
      }
    }
    for (final MapEntry<String, Map<ManagedFileKey, String>> e
        in existing.entries) {
      final Map<ManagedFileKey, _Wanted>? want = wanted[e.key];
      for (final MapEntry<ManagedFileKey, String> ref in e.value.entries) {
        if (want != null && want.containsKey(ref.key)) continue;
        // 属主还在时粘性区域里的引用不释放（见 [ManagedLedgerSpec.releaseOnChange]）。
        if (want != null && sticky.contains(ref.value)) continue;
        release.add((e.key, ref.key));
      }
    }
    if (add.isEmpty && release.isEmpty) return report;
    await _db.batch((Batch b) {
      for (final (String ownerId, _Wanted w) in add) {
        // 先保证文件行在、且不是待删（被重新引用的待删文件复活），再登记引用。
        b.customStatement(
          'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, state, '
          "state_since, attempts, created_at) VALUES (?, ?, ?, ?, 'live', ?, 0, ?) "
          'ON CONFLICT (root_id, rel_path) DO UPDATE SET '
          "state = 'live', state_since = excluded.state_since, attempts = 0, "
          "last_error = NULL WHERE managed_files.state = 'pending_delete'",
          <Object>[
            w.key.root.name,
            w.key.rel,
            w.areaId,
            if (w.isDir) 1 else 0,
            now,
            now,
          ],
        );
        b.customStatement(
          'INSERT OR IGNORE INTO managed_file_refs (root_id, rel_path, '
          'owner_kind, owner_id, created_at) VALUES (?, ?, ?, ?, ?)',
          <Object>[w.key.root.name, w.key.rel, kind.sqlValue, ownerId, now],
        );
      }
      for (final (String ownerId, ManagedFileKey key) in release) {
        b.customStatement(
          'DELETE FROM managed_file_refs WHERE root_id = ? AND rel_path = ? '
          'AND owner_kind = ? AND owner_id = ?',
          <Object>[key.root.name, key.rel, kind.sqlValue, ownerId],
        );
      }
    });
    report
      ..refsAdded = add.length
      ..refsReleased = release.length;
    _notifyLedgerChanged();
    return report;
  }

  /// [kind] 的属主行（[ownerIds] 为 null = 全表）→ 每个属主想登记的文件。
  Future<Map<String, Map<ManagedFileKey, _Wanted>>> _wantedOf(
    ManagedFileOwnerKind kind,
    List<String>? ownerIds,
    ManagedLedgerSyncReport report,
  ) async {
    final List<StoredPathColumn> columns = kind.ledgerColumns();
    final TableInfo<Table, Object?> table = kind.ownerTable(_db);
    final String idSql = kind.ownerIdSql(_db, row: 't');
    final String select =
        'SELECT $idSql AS owner_id, '
        '${<String>[for (int i = 0; i < columns.length; i++) 't."${columns[i].of(_db).name}" AS c$i'].join(', ')} '
        'FROM "${table.actualTableName}" t';
    final Map<String, Map<ManagedFileKey, _Wanted>> out =
        <String, Map<ManagedFileKey, _Wanted>>{};
    void take(QueryRow row) {
      final String ownerId = row.read<String>('owner_id');
      final Map<ManagedFileKey, _Wanted> mine = out[ownerId] ??=
          <ManagedFileKey, _Wanted>{};
      for (int i = 0; i < columns.length; i++) {
        final String? value = row.readNullable<String>('c$i');
        if (value == null || value.isEmpty) continue;
        for (final _Wanted w in _classify(columns[i], value, report)) {
          mine.putIfAbsent(w.key, () => w);
        }
      }
    }

    if (ownerIds == null) {
      (await _db.customSelect(select).get()).forEach(take);
    } else {
      for (int i = 0; i < ownerIds.length; i += _kChunk) {
        final List<String> chunk = ownerIds.sublist(
          i,
          i + _kChunk > ownerIds.length ? ownerIds.length : i + _kChunk,
        );
        // 行已不在的属主不占项（[_syncOwners] 据此判「属主已删」，连粘性引用一起释放）。
        (await _db
                .customSelect(
                  '$select WHERE $idSql IN (${_marks(chunk.length)})',
                  variables: <Variable<Object>>[
                    for (final String id in chunk) Variable<String>(id),
                  ],
                )
                .get())
            .forEach(take);
      }
    }
    return out;
  }

  /// [column] 上的一个值里该登记的文件（见库文档「登记口径」）。
  List<_Wanted> _classify(
    StoredPathColumn column,
    String value,
    ManagedLedgerSyncReport report,
  ) {
    final ManagedLedgerSpec spec = column.ledger!;
    final _CollectPathElements elements = _CollectPathElements();
    try {
      column.shape.rewrite(value, elements);
    } on FormatException {
      report.unparsable++;
      return const <_Wanted>[];
    }
    final List<_Wanted> out = <_Wanted>[];
    for (final String element in elements.paths) {
      if (!element.startsWith(StoredPath.rootPrefix)) continue;
      final StoredPath stored;
      try {
        stored = StoredPath.parse(element);
      } on FormatException {
        report.unparsable++;
        continue;
      } on ArgumentError {
        report.unparsable++;
        continue;
      }
      if (stored is! RootedPath || !kManagedFileRoots.contains(stored.root)) {
        continue;
      }
      final ManagedArea? area = areas.areaOf(stored.root, stored.rel);
      if (area == null || !spec.areas.contains(area.id)) {
        report.outsideArea++;
        continue;
      }
      out.add(
        _Wanted(ManagedFileKey(stored.root, stored.rel), area.id, spec.isDir),
      );
    }
    return out;
  }

  /// [kind] 的现有引用（[ownerIds] 为 null = 全部）。
  Future<Map<String, Map<ManagedFileKey, String>>> _refsOf(
    ManagedFileOwnerKind kind,
    List<String>? ownerIds,
  ) async {
    final Map<String, Map<ManagedFileKey, String>> out =
        <String, Map<ManagedFileKey, String>>{};
    void take(QueryRow row) {
      final StorageRootId? root = _rootOf(row.read<String>('root_id'));
      if (root == null) return;
      (out[row.read<String>('owner_id')] ??=
          <ManagedFileKey, String>{})[ManagedFileKey(
        root,
        row.read<String>('rel_path'),
      )] = row.read<String>(
        'area_id',
      );
    }

    const String select =
        'SELECT r.owner_id, r.root_id, r.rel_path, f.area_id FROM '
        'managed_file_refs r JOIN managed_files f ON f.root_id = r.root_id '
        'AND f.rel_path = r.rel_path WHERE r.owner_kind = ?';
    if (ownerIds == null) {
      (await _db
              .customSelect(
                select,
                variables: <Variable<Object>>[Variable<String>(kind.sqlValue)],
              )
              .get())
          .forEach(take);
      return out;
    }
    for (int i = 0; i < ownerIds.length; i += _kChunk) {
      final List<String> chunk = ownerIds.sublist(
        i,
        i + _kChunk > ownerIds.length ? ownerIds.length : i + _kChunk,
      );
      (await _db
              .customSelect(
                '$select AND r.owner_id IN (${_marks(chunk.length)})',
                variables: <Variable<Object>>[
                  Variable<String>(kind.sqlValue),
                  for (final String id in chunk) Variable<String>(id),
                ],
              )
              .get())
          .forEach(take);
    }
    return out;
  }

  /// [kind] 的粘性区域（见 [ManagedLedgerSpec.releaseOnChange]）。
  static Set<String> _stickyAreas(ManagedFileOwnerKind kind) => <String>{
    for (final StoredPathColumn column in kind.ledgerColumns())
      if (!column.ledger!.releaseOnChange) ...column.ledger!.areas,
  };

  /// [kind] 里有「落在本列声明区域里、却还没登记引用」的值的属主（跟随者用：只把这些
  /// 交给 [syncOwners]，不读全表进 Dart）。在库里用 SQL 判，按区域前缀过滤，所以区域外的
  /// 值不会每次都被捞出来。
  Future<Set<String>> uncoveredOwners(ManagedFileOwnerKind kind) async {
    final String idSql = kind.ownerIdSql(_db, row: 't');
    final String table = kind.ownerTable(_db).actualTableName;
    final Set<String> out = <String>{};
    for (final StoredPathColumn column in kind.ledgerColumns()) {
      final List<String> prefixes = _areaPrefixes(column.ledger!);
      if (prefixes.isEmpty) continue;
      final String col = 't."${column.of(_db).name}"';
      final bool listShape = switch (column.shape) {
        BarePathShape() || SubtitleSourceShape() => false,
        _ => true,
      };
      final String value = listShape ? 'j.value' : col;
      final String from = listShape
          ? '"$table" t, json_each(CASE WHEN json_valid($col) THEN $col '
                "ELSE '[]' END) j"
          : '"$table" t';
      final String inArea = <String>[
        for (int i = 0; i < prefixes.length; i++)
          'substr($value, 1, ${prefixes[i].length}) = ?${i + 2}',
      ].join(' OR ');
      final List<QueryRow> rows = await _db
          .customSelect(
            'SELECT DISTINCT $idSql AS owner_id FROM $from '
            "WHERE ${listShape ? "j.type = 'text' AND " : ''}($inArea) "
            'AND NOT EXISTS (SELECT 1 FROM managed_file_refs r '
            'WHERE r.owner_kind = ?1 AND r.owner_id = $idSql AND '
            "'${StoredPath.rootPrefix}' || r.root_id || '/' || r.rel_path = $value)",
            variables: <Variable<Object>>[
              Variable<String>(kind.sqlValue),
              for (final String prefix in prefixes) Variable<String>(prefix),
            ],
          )
          .get();
      for (final QueryRow row in rows) {
        out.add(row.read<String>('owner_id'));
      }
    }
    return out;
  }

  /// [spec] 声明的区域在宿主上的逻辑路径前缀（含 `androidAltDocuments` 上的同布局区域）。
  List<String> _areaPrefixes(ManagedLedgerSpec spec) => <String>[
    for (final ManagedArea area in areas.areas)
      if (spec.areas.contains(area.id))
        for (final StorageRootId root in <StorageRootId>[
          area.root,
          if (area.root == StorageRootId.documents)
            StorageRootId.androidAltDocuments,
        ])
          '${StoredPath.rootPrefix}${root.name}/${area.relativePath}/',
  ];

  // ── 回收器的库侧操作 ─────────────────────────────────────────────────

  /// 等回收的文件（最早释放的在前）。
  Future<List<ManagedFileRow>> pendingDeletions({int limit = 200}) =>
      (_db.select(_db.managedFiles)
            ..where(
              ($ManagedFilesTable t) =>
                  t.state.equals(ManagedFileState.pendingDelete.sqlValue),
            )
            ..orderBy(<OrderClauseGenerator<$ManagedFilesTable>>[
              ($ManagedFilesTable t) => OrderingTerm.asc(t.stateSince),
            ])
            ..limit(limit))
          .get();

  /// [keys] 里仍被库里**任何**路径列（不只账本列：最近打开的快照、音乐播放记录……都算）
  /// 指着的文件——回收前的权威核对。目录键还认「有值落在目录里面」。
  Future<Set<ManagedFileKey>> referencedAnywhere(
    Iterable<(ManagedFileKey, bool)> keys,
  ) async {
    final List<(ManagedFileKey, bool)> all = keys.toList(growable: false);
    final Set<ManagedFileKey> out = <ManagedFileKey>{};
    for (int i = 0; i < all.length; i += 50) {
      final List<(ManagedFileKey, bool)> chunk = all.sublist(
        i,
        i + 50 > all.length ? all.length : i + 50,
      );
      for (final StoredPathColumn column in kStoredPathColumns) {
        if (out.length == all.length) return out;
        await _referencedIn(column, chunk, out);
      }
    }
    return out;
  }

  Future<void> _referencedIn(
    StoredPathColumn column,
    List<(ManagedFileKey, bool)> keys,
    Set<ManagedFileKey> out,
  ) async {
    final GeneratedColumn<Object> generated = column.of(_db);
    final String table = generated.tableName;
    final String col = '"${generated.name}"';
    final bool bare = switch (column.shape) {
      BarePathShape() || SubtitleSourceShape() => true,
      _ => false,
    };
    final List<String> conditions = <String>[];
    final List<Variable<Object>> variables = <Variable<Object>>[];
    for (final (ManagedFileKey key, bool isDir) in keys) {
      if (out.contains(key)) continue;
      final String text = key.encoded;
      if (bare) {
        conditions.add('$col = ?');
        variables.add(Variable<String>(text));
        if (isDir) {
          conditions.add('substr($col, 1, ${text.length + 1}) = ?');
          variables.add(Variable<String>('$text/'));
        }
      } else {
        // JSON / 编码值：按 JSON 字符串出现判（目录按「"<目录>/」出现判）。
        final String quoted = jsonEncode(text);
        conditions.add('instr($col, ?) > 0');
        variables.add(Variable<String>(quoted));
        if (isDir) {
          conditions.add('instr($col, ?) > 0');
          variables.add(
            Variable<String>('${quoted.substring(0, quoted.length - 1)}/'),
          );
        }
      }
    }
    if (conditions.isEmpty) return;
    final String filter = column.rowFilter == null
        ? ''
        : ' AND (${column.rowFilter})';
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT DISTINCT $col AS v FROM "$table" WHERE ($col IS NOT NULL) '
          'AND (${conditions.join(' OR ')})$filter',
          variables: variables,
        )
        .get();
    if (rows.isEmpty) return;
    final List<String> values = <String>[
      for (final QueryRow row in rows) row.read<String>('v'),
    ];
    for (final (ManagedFileKey key, bool isDir) in keys) {
      final String text = key.encoded;
      final String quoted = jsonEncode(text);
      final String dirQuoted = '${quoted.substring(0, quoted.length - 1)}/';
      for (final String value in values) {
        final bool hit = bare
            ? value == text || (isDir && value.startsWith('$text/'))
            : value.contains(quoted) || (isDir && value.contains(dirQuoted));
        if (hit) {
          out.add(key);
          break;
        }
      }
    }
  }

  /// [keys] 复活为 `live`（回收前核对发现仍被引用）。引用由跟随者 / 对账补登记。
  Future<void> revive(Iterable<ManagedFileKey> keys) async {
    final int now = _now();
    await _db.batch((Batch b) {
      for (final ManagedFileKey key in keys) {
        b.customStatement(
          "UPDATE managed_files SET state = 'live', state_since = ?, "
          'attempts = 0, last_error = NULL WHERE root_id = ? AND rel_path = ? '
          "AND state = 'pending_delete'",
          <Object>[now, key.root.name, key.rel],
        );
      }
    });
    _notifyLedgerChanged();
  }

  /// 回收器认领 [key]：在调用方的事务里核对它仍是同一次释放（[stateSince] 未变）、仍无
  /// 引用。返回 false = 不该删了（被重新引用 / 已被别的回收处理）。
  Future<bool> stillReclaimable(ManagedFileKey key, int stateSince) async {
    final QueryRow? row = await _db
        .customSelect(
          'SELECT 1 FROM managed_files f WHERE f.root_id = ? AND f.rel_path = ? '
          "AND f.state = 'pending_delete' AND f.state_since = ? AND NOT EXISTS "
          '(SELECT 1 FROM managed_file_refs r WHERE r.root_id = f.root_id AND '
          'r.rel_path = f.rel_path)',
          variables: <Variable<Object>>[
            Variable<String>(key.root.name),
            Variable<String>(key.rel),
            Variable<int>(stateSince),
          ],
        )
        .getSingleOrNull();
    return row != null;
  }

  /// 把待删目录 [key] 改记成它在磁盘上的墓碑名 [tombstoneRel]（目录先改名、事务外再递归删；
  /// 中途崩溃时账本记着墓碑，下次回收接着删）。
  Future<void> retarget(
    ManagedFileKey key,
    String tombstoneRel,
  ) => _db.customUpdate(
    'UPDATE managed_files SET rel_path = ? WHERE root_id = ? AND rel_path = ?',
    variables: <Variable<Object>>[
      Variable<String>(tombstoneRel),
      Variable<String>(key.root.name),
      Variable<String>(key.rel),
    ],
    updates: <TableInfo<Table, Object?>>{_db.managedFiles},
    updateKind: UpdateKind.update,
  );

  /// 回收完成：删掉 [key] 的账本行（仍是待删、仍无引用才删）。
  Future<void> forgetReclaimed(ManagedFileKey key) => _db.customUpdate(
    'DELETE FROM managed_files WHERE root_id = ? AND rel_path = ? '
    "AND state = 'pending_delete' AND NOT EXISTS (SELECT 1 FROM managed_file_refs r "
    'WHERE r.root_id = managed_files.root_id AND r.rel_path = managed_files.rel_path)',
    variables: <Variable<Object>>[
      Variable<String>(key.root.name),
      Variable<String>(key.rel),
    ],
    updates: <TableInfo<Table, Object?>>{_db.managedFiles},
    updateKind: UpdateKind.delete,
  );

  /// 回收失败（被占用 / 权限）：保持待删，`attempts + 1`、记原因，不原地重试。
  Future<void> recordReclaimFailure(ManagedFileKey key, String error) =>
      _db.customUpdate(
        'UPDATE managed_files SET attempts = attempts + 1, last_error = ? '
        'WHERE root_id = ? AND rel_path = ?',
        variables: <Variable<Object>>[
          Variable<String>(error),
          Variable<String>(key.root.name),
          Variable<String>(key.rel),
        ],
        updates: <TableInfo<Table, Object?>>{_db.managedFiles},
        updateKind: UpdateKind.update,
      );

  /// 待删文件在释放之后又被写过（同名覆盖）：不删，把释放时刻推到 [now]，等下一轮核对。
  Future<void> postpone(ManagedFileKey key) => _db.customUpdate(
    'UPDATE managed_files SET state_since = ? WHERE root_id = ? AND rel_path = ? '
    "AND state = 'pending_delete'",
    variables: <Variable<Object>>[
      Variable<int>(_now()),
      Variable<String>(key.root.name),
      Variable<String>(key.rel),
    ],
    updates: <TableInfo<Table, Object?>>{_db.managedFiles},
    updateKind: UpdateKind.update,
  );

  // ── 对账 ─────────────────────────────────────────────────────────────

  /// 没有引用却还是 `live` / `missing` 的行置待删（复活后再没人登记引用的、恢复备份后
  /// 引用整表重建剩下的）。返回改了几行。
  Future<int> releaseUnreferenced() async {
    final int changed = await _db.customUpdate(
      "UPDATE managed_files SET state = 'pending_delete', state_since = ? "
      "WHERE state != 'pending_delete' AND NOT EXISTS (SELECT 1 FROM "
      'managed_file_refs r WHERE r.root_id = managed_files.root_id AND '
      'r.rel_path = managed_files.rel_path)',
      variables: <Variable<Object>>[Variable<int>(_now())],
      updates: <TableInfo<Table, Object?>>{_db.managedFiles},
      updateKind: UpdateKind.update,
    );
    return changed;
  }

  /// 有引用的文件（`live` / `missing`），给对账核对磁盘。
  Future<List<ManagedFileRow>> referencedFiles() =>
      (_db.select(_db.managedFiles)..where(
            ($ManagedFilesTable t) =>
                t.state.isNotValue(ManagedFileState.pendingDelete.sqlValue),
          ))
          .get();

  /// 对账结果：[present] 时置 `live`、写 [bytes]（null = 不改）与核对时刻；否则置 `missing`。
  Future<void> recordVerified(
    ManagedFileKey key, {
    required bool present,
    int? bytes,
  }) {
    final int now = _now();
    final ManagedFileState state = present
        ? ManagedFileState.live
        : ManagedFileState.missing;
    return _db.customUpdate(
      'UPDATE managed_files SET state = ?, '
      'state_since = CASE WHEN state = ? THEN state_since ELSE ? END, '
      'bytes = COALESCE(?, bytes), last_verified_at = ? '
      "WHERE root_id = ? AND rel_path = ? AND state != 'pending_delete'",
      variables: <Variable<Object>>[
        Variable<String>(state.sqlValue),
        Variable<String>(state.sqlValue),
        Variable<int>(now),
        Variable<int>(bytes),
        Variable<int>(now),
        Variable<String>(key.root.name),
        Variable<String>(key.rel),
      ],
      updates: <TableInfo<Table, Object?>>{_db.managedFiles},
      updateKind: UpdateKind.update,
    );
  }

  /// 磁盘上有、账本里没有的孤儿文件登记为待删（对账扫区域发现的）：回收器删之前照样做
  /// [referencedAnywhere] 核对，所以被别处指着的不会删。已在账本里的键不动。
  Future<void> adoptOrphans(
    Iterable<(ManagedFileKey, String)> orphans, {
    bool isDir = false,
  }) async {
    final int now = _now();
    await _db.batch((Batch b) {
      for (final (ManagedFileKey key, String areaId) in orphans) {
        b.customStatement(
          'INSERT OR IGNORE INTO managed_files (root_id, rel_path, area_id, '
          "is_dir, state, state_since, attempts, created_at) VALUES (?, ?, ?, ?, "
          "'pending_delete', ?, 0, ?)",
          <Object>[
            key.root.name,
            key.rel,
            areaId,
            if (isDir) 1 else 0,
            now,
            now,
          ],
        );
      }
    });
    _notifyLedgerChanged();
  }

  /// 账本里已知的 [root] 下、以 [relPrefix] 开头的键（对账扫区域时比对用）。
  Future<Set<String>> knownRels(StorageRootId root, String relPrefix) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT rel_path FROM managed_files WHERE root_id = ? '
          'AND substr(rel_path, 1, ?) = ?',
          variables: <Variable<Object>>[
            Variable<String>(root.name),
            Variable<int>(relPrefix.length),
            Variable<String>(relPrefix),
          ],
        )
        .get();
    return <String>{
      for (final QueryRow row in rows) row.read<String>('rel_path'),
    };
  }

  /// 各区域在账本里的用量（存储页的快速总量；`unmeasured` = 还没对账测过大小的条数）。
  Future<Map<String, ManagedAreaUsage>> usageByArea() async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT area_id, COUNT(*) AS n, COALESCE(SUM(bytes), 0) AS b, '
          'SUM(CASE WHEN bytes IS NULL THEN 1 ELSE 0 END) AS u '
          "FROM managed_files WHERE state != 'pending_delete' GROUP BY area_id",
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            _db.managedFiles,
          },
        )
        .get();
    return <String, ManagedAreaUsage>{
      for (final QueryRow row in rows)
        row.read<String>('area_id'): (
          files: row.read<int>('n'),
          measuredBytes: row.read<int>('b'),
          unmeasured: row.read<int>('u'),
        ),
    };
  }

  void _notifyLedgerChanged() => _db.notifyUpdates(<TableUpdate>{
    TableUpdate.onTable(_db.managedFiles, kind: UpdateKind.update),
    TableUpdate.onTable(_db.managedFileRefs, kind: UpdateKind.update),
  });

  static StorageRootId? _rootOf(String name) {
    for (final StorageRootId root in StorageRootId.values) {
      if (root.name == name) return root;
    }
    return null;
  }

  static String _marks(int n) => List<String>.filled(n, '?').join(', ');
}

/// 账本里正在等回收（`pending_delete`）的全部键：属主删掉之后、回收器删掉之前的文件 /
/// 目录。它们有主（主是回收器），「孤儿」扫描（找回孤儿书等）据此排除，免得把刚删的书
/// 当成可找回的孤儿列出来。
Future<Set<ManagedFileKey>> managedKeysAwaitingReclaim(FushiDatabase db) async {
  final List<ManagedFileRow> rows =
      await (db.select(db.managedFiles)..where(
            ($ManagedFilesTable t) =>
                t.state.equals(ManagedFileState.pendingDelete.sqlValue),
          ))
          .get();
  return <ManagedFileKey>{
    for (final ManagedFileRow row in rows)
      for (final StorageRootId root in StorageRootId.values)
        if (root.name == row.rootId) ManagedFileKey(root, row.relPath),
  };
}
