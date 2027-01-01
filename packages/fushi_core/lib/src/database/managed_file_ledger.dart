/// 受管文件账本（第 3 批 D3，设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.2）
/// 的库侧唯一实现：`managed_files` / `managed_file_refs` 两张表的全部读写都在这里。
///
/// ## 事实来源
///
/// 引用的事实来源是属主行上的路径列（路径清单 `storedPathColumnsAt` 里带
/// [ManagedLedgerSpec] 的列）：`managed_file_refs` 是从它们派生的索引。三条路维持派生关系：
///
/// | 事件 | 谁做 |
/// |---|---|
/// | 属主删除（含外键级联） | 库触发器删引用（`managed_file_triggers.dart`） |
/// | 属主改值（换封面 / 换字幕 / 清空） | 库触发器释放新值里已不出现的引用 |
/// | 属主新值登记 | 库触发器在写属主行的**同一个事务**里把新值记进待分类队列 `managed_file_intake`；引擎账本跟随者 [drainIntake] 按宿主区域表分类、登记文件与引用 |
/// | 兜底 | 低频对账 [syncAll]：按全部属主行重建引用（恢复备份后首轮对账就是它） |
///
/// 队列是属主写入事务的一部分，所以属主行写下后哪怕在分类前就被删掉（导入失败后补偿删行、导入后
/// 立刻删除、别的进程写库），它指过的文件也会在分类时进账本——此时已无引用，直接以
/// `pending_delete` 入账交给回收器，不会漏成磁盘上没人管的文件。
///
/// 引用数归零的文件由触发器置 `pending_delete`，**只有**引擎的 `ManagedFileKeeper`
/// 删文件；它在删除事务里（先拿写锁 [FushiDatabase.writeLockedTransaction]）用 [referencedAnywhere] 对全部路径列
/// 做一次权威核对（任何一列还指着就复活，不删），核对与删账本行 / 改名墓碑处在同一把写锁
/// 下，所以索引短暂落后（队列还没排空）只会让文件多留一会儿，不会误删。
///
/// ## 登记口径
///
/// 一条值进账本，当且仅当：列有账本声明；值是 `fushi-root://`、根在 [kManagedFileRoots]；
/// 落在宿主区域表（[ManagedAreaTable]，`StorageRootTable.managedAreas`）的某个区域里、且该
/// 区域在本列声明的 [ManagedLedgerSpec.areas] 之内。其余（来源里的文件、外部路径、URL、
/// 根下别处的文件）不登记、永远不由账本删除。
///
/// 有声书区域（[kAudiobookPersistArea]）里「落在区域里」不等于「是 Fushi 放的」：老安装的
/// documents 根就是用户的「文档」，桌面能「引用原文件」导入，用户还能把这个文件夹登记成来源。
/// 那里只认能证明是 Fushi 建的（[provenAudiobookUnit]），任何布局都一样；证明不了的不登记、
/// 不删，宁可漏收（BUG-6440）。
///
/// 另一种登记来源是属主按键派生的目录（[ManagedDerivedDir]：有声书 / 字幕书持久目录，
/// BUG-5825）：属主行在、键非空，它就登记成该属主的目录型受管文件；入队、释放、权威核对
/// 都按键列判，与路径列同一套流程。
///
/// ## 事务
///
/// 这里的事务一律用 [FushiDatabase.writeLockedTransaction]：延迟事务先读后写，升级写锁时
/// SQLite 不走 busy handler，别的连接（弹窗进程、命令行、服务端）正持锁就立刻抛
/// `database is locked`，不等锁（BUG-6972）。守卫 `write_lock_single_impl_guard_test.dart`。
library;

import 'dart:convert';
import 'dart:io' show Platform;

import 'package:drift/drift.dart';

import '../storage/managed_area.dart';
import '../storage/root_registry.dart';
import '../storage/storage_root_id.dart';
import '../storage/stored_path.dart';
import '../storage/stored_path_mapper.dart' show foreignPathContext;
import '../storage/stored_path_shape.dart';
import 'database.dart';
import 'database_sql_keys.dart' show sqlKeyRows, sqlKeyParameter;
import 'db_schema_version.dart';
import 'migrations/v183/ledger.dart';
import 'migrations/v183/managed_file_triggers.dart';
import 'stored_path_inventory.dart';
import 'stored_path_roots.dart';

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

/// 引用受管文件的一个属主：种类 + 属主主键的文本形态（`managed_file_refs.owner_id`，公式见
/// [ManagedFileOwnerKind.ownerIdSql]）。
typedef ManagedFileOwner = ({ManagedFileOwnerKind kind, String id});

/// 账本里一条最外层的在盘条目（[ManagedFileLedger.usageEntries]，存储页的明细与总量，
/// BUG-5818）。
final class ManagedUsageEntry {
  /// 见字段。
  const ManagedUsageEntry({
    required this.key,
    required this.areaId,
    required this.isDir,
    required this.bytes,
    required this.owners,
  });

  /// 条目的键。
  final ManagedFileKey key;

  /// 所在区域（`StorageArea.id`）。
  final String areaId;

  /// 目录型条目。
  final bool isDir;

  /// 整棵树的字节数；null = 还没对账测过（存储页显示「测量中」并唤醒对账）。
  final int? bytes;

  /// 引用它、或引用它里面登记过的文件的属主（目录的字节已含里面的文件，属主按目录聚合）。
  final Set<ManagedFileOwner> owners;
}

/// 一条要核对 / 测量的在册条目（[ManagedFileLedger.checkoutForMeasure]）。
///
/// [token] 是**测量令牌**：取条目时 `managed_files.last_verified_at` 的值（从没核对过的
/// 先盖上本轮的取号时刻）。内容一变，字节就连同 `last_verified_at` 一起清空：属主行写入时
/// 由库触发器（`managed_file_triggers.dart`「字节失效」），写入原语落盘结束时经
/// [ManagedContentSink]，回收器删掉目录里的东西时经 [ManagedFileLedger.forgetReclaimed] /
/// [ManagedFileLedger.recordReclaimFailure]。所以量完写回时令牌对不上 = 量的过程中内容又
/// 变了，这次结果作废、条目留在待测里（[ManagedFileLedger.recordMeasured]）。
final class ManagedMeasureTicket {
  /// 见字段。
  const ManagedMeasureTicket({
    required this.key,
    required this.isDir,
    required this.live,
    required this.bytes,
    required this.token,
  });

  /// 条目的键。
  final ManagedFileKey key;

  /// 目录型条目。
  final bool isDir;

  /// 取条目时的状态是 `live`（否则是 `missing`）。
  final bool live;

  /// 取条目时账本记的字节；null = 待测。
  final int? bytes;

  /// 测量令牌（见类文档）。
  final int token;
}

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

/// 一个文件在库里的一种写法，与它（是目录时）里面的值接在后面的分隔符。
typedef _Spelling = ({String text, String separator});

/// 一条在册（不是待删）的账本行，[ManagedFileLedger._inRegister] 读出来的形态。
final class _RegisterRow {
  const _RegisterRow(
    this.key,
    this.areaId,
    this.isDir,
    this.state,
    this.bytes,
    this.lastVerifiedAt,
  );

  final ManagedFileKey key;
  final String areaId;
  final bool isDir;
  final String state;
  final int? bytes;
  final int? lastVerifiedAt;

  bool get live => state == ManagedFileState.live.sqlValue;
}

/// 在册的行与它们之间的「目录罩着」关系（[ManagedFileLedger.usageEntries] 的「最外层」
/// 口径）。
///
/// 「最外层」= 不落在另一条在册的目录型条目里面（目录的字节已含它，不重复计）。判定按每行
/// 的祖先前缀在目录键集合里等值查：O(行数 × 路径深度)，不在 SQL 里做前缀自连接（那用不上
/// 索引，是 O(n²)）。
final class _Register {
  _Register(this.rows)
    : _dirs = <ManagedFileKey>{
        for (final _RegisterRow r in rows)
          if (r.isDir) r.key,
      };

  final List<_RegisterRow> rows;
  final Set<ManagedFileKey> _dirs;

  /// 罩着 [key] 的最外层在册目录（不含 [key] 自己）；没有返回 null。从最短的前缀查起，
  /// 第一个命中的就是最外层。
  ManagedFileKey? outermostDirAbove(ManagedFileKey key) {
    final String rel = key.rel;
    for (int i = rel.indexOf('/'); i >= 0; i = rel.indexOf('/', i + 1)) {
      final ManagedFileKey candidate = ManagedFileKey(
        key.root,
        rel.substring(0, i),
      );
      if (_dirs.contains(candidate)) return candidate;
    }
    return null;
  }

  /// 最外层的在册行。
  Iterable<_RegisterRow> get topLevel =>
      rows.where((_RegisterRow r) => outermostDirAbove(r.key) == null);

  /// 里面有登记过、在盘上却待测的条目的最外层目录：里面的文件变了（属主行写入时触发器
  /// 清了那个文件的字节），目录的整树字节也跟着待测。触发器只清直接引用的条目（按前缀
  /// 找祖先目录在 SQL 里只能扫全表），罩着它的目录在这里派生。
  late final Set<ManagedFileKey> staleDirs = <ManagedFileKey>{
    for (final _RegisterRow r in rows)
      if (r.live && r.bytes == null)
        if (outermostDirAbove(r.key) case final ManagedFileKey dir) dir,
  };

  /// [row] 当前可信的字节：自己待测或在 [staleDirs] 里为 null。
  int? bytesOf(_RegisterRow row) =>
      staleDirs.contains(row.key) ? null : row.bytes;
}

/// 账本会登记的全部区域（`StorageArea.id`）：路径清单上账本列声明的区域，加上属主派生
/// 目录（[ManagedDerivedDir]）落在的区域。宿主据此知道哪些区域的占用由账本给出（存储页，
/// BUG-5818），守卫据此核对这些区域都在宿主的受管区域表里。
Set<String> managedLedgerAreaIds() => <String>{
  for (final StoredPathColumn column in storedPathColumnsAt(
    kFushiDbSchemaVersion,
  ))
    ...?column.ledger?.areas,
  for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
    if (kind.derivedDir case final ManagedDerivedDir derived) derived.areaId,
};

/// 墓碑名的标记（目录回收：先改名成 `<原名><标记><毫秒>`、后递归删）。
const String kManagedReclaimTombstoneMarker = '.fushi-reclaim-';

final String _kTombstoneTail =
    '${RegExp.escape(kManagedReclaimTombstoneMarker)}[0-9]+';

/// 能证明是 Fushi 建的有声书直接子目录：按书键派生的持久目录（[audiobookPersistDirName]，
/// 8 位十六进制）或任何回收墓碑。纯数字的 8 位名不算：用户按日期命名的目录（`20240315`）长得
/// 一样。真的派生成纯数字的那约 2.3% 仍由属主键认领（见 [ManagedFileLedger.mayReclaim]），
/// 只是没登记时不当孤儿收。
final RegExp _kProvenAudiobookDir = RegExp(
  '^(?:(?=[0-9]*[a-f])[0-9a-f]{8}|.+$_kTombstoneTail)\$',
);

/// 书目录里能证明是 Fushi 建的子目录：同步安装的版本目录（引擎 `_StagedAudiobook`，
/// `rev-<微秒的 36 进制>-<序号的 36 进制>`）或它的墓碑。
final RegExp _kAudiobookRevisionDir = RegExp(
  '^rev-[0-9a-z]{10}-[0-9a-z]+(?:$_kTombstoneTail)?\$',
);

/// 派生持久目录的名字形状（含纯数字的）。只有名字时不足以当证明，见 [_kProvenAudiobookDir]。
final RegExp _kPersistDirShape = RegExp(r'^[0-9a-f]{8}$');

/// 有声书区域 [area] 里的 [key]，按名字能证明归 Fushi 时该登记的键：在派生持久目录 / 墓碑里
/// （或就是它）的是 [key] 自己；在同步安装的版本目录里的是那个版本目录（一版一个目录，没登记
/// 的附带文件跟着目录走）。证明不了为 null：可能是用户自己的文件。
///
/// 登记、登记来源时改判根、扫孤儿、回收前复核都用这一个判据。
ManagedFileKey? provenAudiobookUnit(ManagedArea area, ManagedFileKey key) {
  if (!area.contains(key.rel)) return null;
  final List<String> parts = key.rel
      .substring(area.relativePath.length + 1)
      .split('/');
  if (_kProvenAudiobookDir.hasMatch(parts.first)) return key;
  if (parts.length < 2 || !_kAudiobookRevisionDir.hasMatch(parts[1])) {
    return null;
  }
  return ManagedFileKey(
    key.root,
    '${area.relativePath}/${parts.first}/${parts[1]}',
  );
}

/// [key] 是不是同步安装的一个版本目录（[provenAudiobookUnit] 给出的第二种）。
bool isAudiobookRevisionDir(ManagedArea area, ManagedFileKey key) =>
    area.id == kAudiobookPersistArea &&
    key.rel.substring(area.relativePath.length + 1).contains('/') &&
    provenAudiobookUnit(area, key) == key &&
    _kAudiobookRevisionDir.hasMatch(key.rel.split('/').last);

/// 「存量账本的有声书归属已核对过」在段完成账本里的步骤 id（见
/// [ManagedFileLedger._dropUnprovenAudiobooks]）。
const String kManagedAudiobookOwnershipStepId = 'd3/audiobook_ownership';

/// 视频收件箱扫描成功才有这个标记。没有标记的批次仍要续导，不能回收。
const String kInboxBatchImportedMarker = '.fushi_inbox_imported';

/// 只有视频批次内的文件才提升到目录键，不能把域目录或区域本身误登记成批次。
ManagedFileKey? _inboxBatch(ManagedArea area, ManagedFileKey file) {
  if (area.id != kInboxImportsArea || !area.contains(file.rel)) return null;
  final List<String> parts = file.rel
      .substring(area.relativePath.length + 1)
      .split('/');
  if (parts.length < 3 ||
      parts.first != 'video' ||
      parts.any((String part) => part.isEmpty || part == '.' || part == '..')) {
    return null;
  }
  return ManagedFileKey(file.root, '${area.relativePath}/video/${parts[1]}');
}

/// 库侧账本（见库文档）。
final class ManagedFileLedger {
  /// [areas] 是宿主的受管区域表；[now] 只给测试。[schemaVersion] 是库此刻的结构版本：迁移台阶
  /// 传自己的版本号，开好的库传 [kFushiDbSchemaVersion]（见 [storedPathColumnsAt]）。
  ManagedFileLedger(
    this._db,
    this.areas, {
    required this.schemaVersion,
    int Function()? now,
  }) : _now = now ?? _wallClockMs;

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _db;

  /// 宿主的受管区域表。
  final ManagedAreaTable areas;

  /// 库的结构版本。
  final int schemaVersion;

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
    return _db.writeLockedTransaction(() => _syncOwners(kind, ids));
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
        // 先保证文件行在、且不是待删（被重新引用的待删文件复活），再登记引用。复活的行
        // 清掉字节与核对时刻：释放之后盘上可能已是别的内容，由下一轮测量补（存储页这时
        // 显示「测量中」）。
        b.customStatement(
          'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, state, '
          "state_since, attempts, created_at) VALUES (?, ?, ?, ?, 'live', ?, 0, ?) "
          'ON CONFLICT (root_id, rel_path) DO UPDATE SET '
          "state = 'live', state_since = excluded.state_since, attempts = 0, "
          'last_error = NULL, bytes = NULL, last_verified_at = NULL '
          "WHERE managed_files.state = 'pending_delete'",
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
    final List<StoredPathColumn> columns = kind.ledgerColumnsAt(schemaVersion);
    final ManagedDerivedDir? derived = kind.derivedDir;
    final TableInfo<Table, Object?> table = kind.ownerTable(_db);
    final String idSql = kind.ownerIdSql(_db, row: 't');
    final String select =
        'SELECT ${<String>['$idSql AS owner_id', for (int i = 0; i < columns.length; i++) 't."${columns[i].of(_db).name}" AS c$i', if (derived != null) 't."${derived.keyColumn(_db).name}" AS k'].join(', ')} '
        'FROM "${table.actualTableName}" t';
    final Map<String, Map<ManagedFileKey, _Wanted>> out =
        <String, Map<ManagedFileKey, _Wanted>>{};
    final bool Function(ManagedFileKey) plain = await _plainAudiobookPolicy();
    void take(QueryRow row) {
      final String ownerId = row.read<String>('owner_id');
      final Map<ManagedFileKey, _Wanted> mine = out[ownerId] ??=
          <ManagedFileKey, _Wanted>{};
      for (int i = 0; i < columns.length; i++) {
        final String? value = row.readNullable<String>('c$i');
        if (value == null || value.isEmpty) continue;
        for (final _Wanted w in _classify(columns[i], value, report, plain)) {
          mine.putIfAbsent(w.key, () => w);
        }
      }
      if (derived != null) {
        final _Wanted? w = _derive(
          derived,
          row.readNullable<String>('k'),
          report,
        );
        if (w != null) mine.putIfAbsent(w.key, () => w);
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
    bool Function(ManagedFileKey) plain,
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
      }
      if (stored is! RootedPath || !kManagedFileRoots.contains(stored.root)) {
        continue;
      }
      final ManagedArea? area = areas.areaOf(stored.root, stored.rel);
      if (area == null || !spec.areas.contains(area.id)) {
        report.outsideArea++;
        continue;
      }
      final ManagedFileKey key = ManagedFileKey(stored.root, stored.rel);
      if (area.id == kInboxImportsArea) {
        final ManagedFileKey? batch = _inboxBatch(area, key);
        if (batch == null) {
          report.outsideArea++;
          continue;
        }
        out.add(_Wanted(batch, area.id, true));
      } else if (area.id == kAudiobookPersistArea) {
        final ManagedFileKey? unit = provenAudiobookUnit(area, key);
        if (unit != null) {
          out.add(_Wanted(unit, area.id, spec.isDir || unit != key));
        } else if (spec.isDir && plain(key)) {
          out.add(_Wanted(key, area.id, true));
        } else {
          report.outsideArea++;
        }
      } else {
        out.add(_Wanted(key, area.id, spec.isDir));
      }
    }
    return out;
  }

  /// 本宿主上明文名（证明不了归属）的有声书书目录能不能当 Fushi 的，按键判。
  ///
  /// 早期同步安装把文件平铺在 `audiobooks/<书名>/` 里、`audio_root` 记这个目录。桌面 app 上
  /// 它与旧「目录模式」导入记下的用户文件夹分不开（那时音频与字幕都是原路径），一律不认；手机
  /// app 的 documents 根是私有目录、无头服务端没有过目录模式，那里只有同步安装会写
  /// `audio_root`，照认，否则删书后整本音频留在盘上。与某个本地来源重叠的位置哪里都不认。
  /// 根表没登记时（迁移回填）按不认算，由运行期对账补。
  Future<bool Function(ManagedFileKey key)> _plainAudiobookPolicy() async {
    if (!rootRegistry.isRegistered ||
        !(Platform.isAndroid ||
            Platform.isIOS ||
            // hostData 根只有无头服务端登记。
            rootRegistry.hostRoots.pathOf(StorageRootId.hostData) != null)) {
      return (ManagedFileKey _) => false;
    }
    final List<String> sources = <String>[
      for (final String path in (await readDatabaseDefinedRoots(
        _db,
      )).sources.values)
        _comparablePath(path),
    ];
    return (ManagedFileKey key) {
      final String? local = rootRegistry.tryResolve(key.stored);
      if (local == null) return false;
      final String path = _comparablePath(local);
      return !sources.any(
        (String source) =>
            source == path ||
            source.startsWith('$path/') ||
            path.startsWith('$source/'),
      );
    };
  }

  /// 待删的条目里回收器可以动磁盘的（[keys]：键、是不是目录）；其余只删账本行、不碰文件。
  ///
  /// 只管有声书区域，三种：
  /// - 名字能证明是 Fushi 建的（[provenAudiobookUnit]）；
  /// - 名字是派生持久目录形状的目录，纯数字的也算。单看名字它与用户按日期命名的目录分不开，
  ///   靠的是它怎么进的账本：核对过存量的库（[_dropUnprovenAudiobooks]）里，这种键只来自按
  ///   属主键派生的登记、调用方交来的持久目录（[discard]），以及下面第三种宿主上属主行
  ///   `audio_root` 指着的书目录；
  /// - [_plainAudiobookPolicy] 认的明文书目录（手机与无头服务端上早期同步平铺的书）。
  Future<Set<ManagedFileKey>> mayReclaim(
    Iterable<(ManagedFileKey, bool)> keys,
  ) async {
    final bool Function(ManagedFileKey) plain = await _plainAudiobookPolicy();
    return <ManagedFileKey>{
      for (final (ManagedFileKey key, bool isDir) in keys)
        if (_mayReclaim(key, isDir, plain)) key,
    };
  }

  bool _mayReclaim(
    ManagedFileKey key,
    bool isDir,
    bool Function(ManagedFileKey) plain,
  ) {
    final ManagedArea? area = areas.areaOf(key.root, key.rel);
    if (area == null || area.id != kAudiobookPersistArea) return true;
    return provenAudiobookUnit(area, key) != null ||
        (isDir && _isPersistDirShape(area, key)) ||
        plain(key);
  }

  static bool _isPersistDirShape(ManagedArea area, ManagedFileKey key) =>
      _kPersistDirShape.hasMatch(
        key.rel.substring(area.relativePath.length + 1),
      );

  /// 派生目录声明 [derived] 上键为 [key] 的目录（空键不派生；区域不在宿主表里只计数）。
  _Wanted? _derive(
    ManagedDerivedDir derived,
    String? key,
    ManagedLedgerSyncReport report,
  ) {
    final String? leaf = key == null ? null : derived.leafOf(key);
    if (leaf == null) return null;
    final ManagedArea? area = areas.byId[derived.areaId];
    if (area == null) {
      report.outsideArea++;
      return null;
    }
    return _Wanted(
      ManagedFileKey(area.root, '${area.relativePath}/$leaf'),
      area.id,
      true,
    );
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
  Set<String> _stickyAreas(ManagedFileOwnerKind kind) => <String>{
    for (final StoredPathColumn column in kind.ledgerColumnsAt(schemaVersion))
      if (!column.ledger!.releaseOnChange) ...column.ledger!.areas,
  };

  bool _normalizedStock = false;

  /// BUG-6440：旧版把落在有声书区域里的路径一律登记成受管文件，用户按引用导入的原件也在内。
  /// 第一次回收前把证明不了归属的条目从账本里删掉（引用随外键级联），不碰磁盘；同步安装的
  /// 版本目录里逐个登记的文件换成目录键，待删状态不变。再按当前属主行重建引用。
  ///
  /// 纯数字名的派生持久目录释放之后（引用已删）与旧版登记的用户同形目录（`20240315`）在
  /// 账本里分不开。分得开的是时间：这个库第一次核对之前就在账本里的才可能是旧版登记的，
  /// 之后进账本的只有按属主键派生的与 [discard] 交来的。所以「核对过一次」记在库里
  /// （[kManagedAudiobookOwnershipStepId]，不是每个进程各算一次），[discard] 也先核对再入账；
  /// 核对过的库里，待删的派生形状目录就是 Fushi 的，留给回收器（BUG-6970）。
  Future<void> _dropUnprovenAudiobooks() async {
    final ManagedArea? area = areas.byId[kAudiobookPersistArea];
    if (area == null) return;
    final bool firstEver = await MigrationSegmentLedger.claim(
      _db,
      kManagedAudiobookOwnershipStepId,
      MigrationSegmentKind.host,
    );
    final bool Function(ManagedFileKey) plain = await _plainAudiobookPolicy();
    final String derivedKinds = <String>[
      for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
        if (kind.derivedDir != null) "'${kind.sqlValue}'",
    ].join(', ');
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT root_id, rel_path, is_dir, state, EXISTS (SELECT 1 FROM '
          'managed_file_refs r WHERE r.root_id = f.root_id AND r.rel_path = '
          'f.rel_path AND r.owner_kind IN ($derivedKinds)) AS derived '
          'FROM managed_files f WHERE area_id = ?',
          variables: <Variable<Object>>[Variable<String>(area.id)],
        )
        .get();
    final List<ManagedFileKey> drop = <ManagedFileKey>[];
    final Set<ManagedFileKey> units = <ManagedFileKey>{};
    for (final QueryRow row in rows) {
      final StorageRootId? root = _rootOf(row.read<String>('root_id'));
      if (root == null) continue;
      final ManagedFileKey key = ManagedFileKey(
        root,
        row.read<String>('rel_path'),
      );
      if (!area.contains(key.rel)) continue;
      final ManagedFileKey? unit = provenAudiobookUnit(area, key);
      if (unit == key) continue;
      final bool isDir = row.read<int>('is_dir') != 0;
      if (unit == null &&
          isDir &&
          (row.read<int>('derived') != 0 ||
              plain(key) ||
              (!firstEver &&
                  row.read<String>('state') ==
                      ManagedFileState.pendingDelete.sqlValue &&
                  _isPersistDirShape(area, key)))) {
        continue;
      }
      drop.add(key);
      if (unit != null) units.add(unit);
    }
    if (drop.isEmpty) return;
    if (units.isNotEmpty) {
      await adoptOrphans(
        units.map((ManagedFileKey key) => (key, area.id)),
        isDir: true,
        unchanged: _rekeyed,
      );
    }
    await _db.batch((Batch b) {
      for (final ManagedFileKey key in drop) {
        b.customStatement(
          'DELETE FROM managed_files WHERE root_id = ? AND rel_path = ?',
          <Object>[key.root.name, key.rel],
        );
      }
    });
    await _syncOwners(ManagedFileOwnerKind.audiobook, null);
    await _syncOwners(ManagedFileOwnerKind.srtBook, null);
  }

  /// BUG-5882：旧版只登记了视频文件。在第一次回收前把既有成员（包括已经
  /// 待删的）整体换成目录键，用当前视频行重建引用。只读账本，不从目录猜属主。
  /// 删除旧行时其文件引用随外键级联，不触碰磁盘。
  Future<void> _promoteInboxMembers() async {
    final ManagedArea? area = areas.byId[kInboxImportsArea];
    if (area == null) return;
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT root_id, rel_path FROM managed_files WHERE area_id = ? AND is_dir = 0',
          variables: <Variable<Object>>[Variable<String>(area.id)],
        )
        .get();
    final Map<ManagedFileKey, ManagedFileKey> migrated =
        <ManagedFileKey, ManagedFileKey>{};
    for (final QueryRow row in rows) {
      final StorageRootId? root = _rootOf(row.read<String>('root_id'));
      if (root == null) continue;
      final ManagedFileKey file = ManagedFileKey(
        root,
        row.read<String>('rel_path'),
      );
      final ManagedFileKey? batch = _inboxBatch(area, file);
      if (batch != null) migrated[file] = batch;
    }
    if (migrated.isEmpty) return;
    await adoptOrphans(
      migrated.values.toSet().map((ManagedFileKey key) => (key, area.id)),
      isDir: true,
      unchanged: _rekeyed,
    );
    await _db.batch((Batch b) {
      for (final ManagedFileKey file in migrated.keys) {
        b.customStatement(
          'DELETE FROM managed_files WHERE root_id = ? AND rel_path = ? AND is_dir = 0',
          <Object>[file.root.name, file.rel],
        );
      }
    });
    await _syncOwners(ManagedFileOwnerKind.videoBook, null);
  }

  /// 排空待分类队列 `managed_file_intake`（属主表触发器在写属主行的同一个事务里入队，见
  /// `managed_file_triggers.dart`）：每批 [batch] 条一个事务——
  ///
  /// 1. 队列值按本列声明的区域分类，落在区域里的文件 `INSERT OR IGNORE` 进账本（新行先记
  ///    `pending_delete`）；
  /// 2. 队列里出现的属主按当前行重建引用（[syncOwners] 同一实现）：还指着的文件登记引用、
  ///    复活为 `live`；属主已删 / 已改指别处的，文件留在 `pending_delete`，交给回收器；
  /// 3. 删掉这批队列行。
  ///
  /// 返回处理的队列行数。
  Future<int> drainIntake({int batch = 500}) async {
    if (!_normalizedStock) {
      await _db.writeLockedTransaction(() async {
        await _dropUnprovenAudiobooks();
        await _promoteInboxMembers();
      });
      _normalizedStock = true;
    }
    int total = 0;
    while (true) {
      // 先定这一批收到哪条、再取释放时刻、最后等锁：收进来的行都早于释放时刻，等锁期间写到
      // 同一路径的新内容都晚于它，回收时判得出来。等锁期间别的进程才入队的行（它的目录可能
      // 刚写下，早于它的释放时刻就会被当成「释放后又写过」作废）留给下一批，那一批重新取
      // 时刻。队列空了才停：别的进程写的行没有表更新通知，不在这里收完就要等下一次唤醒。
      final int? upTo = await _lastIntakeSeq();
      if (upTo == null) return total;
      final int now = _now();
      total += await _db.writeLockedTransaction(
        () => _drainIntakeBatch(batch, upTo, now),
      );
    }
  }

  /// 待分类队列最后一条的序号；队列空（平时都是）为 null，不必拿写锁。
  Future<int?> _lastIntakeSeq() async =>
      (await _db
              .customSelect('SELECT MAX(seq) AS s FROM managed_file_intake')
              .getSingle())
          .readNullable<int>('s');

  Future<int> _drainIntakeBatch(int batch, int upTo, int now) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT seq, owner_kind, owner_id, column_name, value FROM '
          'managed_file_intake WHERE seq <= ? ORDER BY seq LIMIT ?',
          variables: <Variable<Object>>[
            Variable<int>(upTo),
            Variable<int>(batch),
          ],
        )
        .get();
    if (rows.isEmpty) return 0;
    final ManagedLedgerSyncReport report = ManagedLedgerSyncReport();
    final Map<ManagedFileOwnerKind, Set<String>> owners =
        <ManagedFileOwnerKind, Set<String>>{};
    final Map<ManagedFileKey, _Wanted> named = <ManagedFileKey, _Wanted>{};
    final bool Function(ManagedFileKey) plain = await _plainAudiobookPolicy();
    for (final QueryRow row in rows) {
      final ManagedFileOwnerKind? kind = ManagedFileOwnerKind.fromSql(
        row.read<String>('owner_kind'),
      );
      if (kind == null) continue;
      (owners[kind] ??= <String>{}).add(row.read<String>('owner_id'));
      final String columnName = row.read<String>('column_name');
      final ManagedDerivedDir? derived = kind.derivedDir;
      if (derived != null) {
        if (derived.keyColumn(_db).name != columnName) continue;
        final _Wanted? w = _derive(derived, row.read<String>('value'), report);
        if (w != null) named.putIfAbsent(w.key, () => w);
        continue;
      }
      final StoredPathColumn? column = _ledgerColumn(kind, columnName);
      if (column == null) continue;
      for (final _Wanted w in _classify(
        column,
        row.read<String>('value'),
        report,
        plain,
      )) {
        named.putIfAbsent(w.key, () => w);
      }
    }
    if (named.isNotEmpty) {
      await _db.batch((Batch b) {
        for (final _Wanted w in named.values) {
          b.customStatement(
            'INSERT OR IGNORE INTO managed_files (root_id, rel_path, area_id, '
            "is_dir, state, state_since, attempts, created_at) VALUES (?, ?, ?, "
            "?, 'pending_delete', ?, 0, ?)",
            <Object>[
              w.key.root.name,
              w.key.rel,
              w.areaId,
              if (w.isDir) 1 else 0,
              now,
              now,
            ],
          );
        }
      });
    }
    for (final MapEntry<ManagedFileOwnerKind, Set<String>> e
        in owners.entries) {
      await _syncOwners(e.key, e.value.toList(growable: false));
    }
    await _db.customStatement(
      'DELETE FROM managed_file_intake WHERE seq <= ?',
      <Object>[rows.last.read<int>('seq')],
    );
    _notifyLedgerChanged();
    return rows.length;
  }

  /// [kind] 上 SQL 名为 [name] 的账本列（列已不再是账本列时为 null，队列值丢弃）。
  StoredPathColumn? _ledgerColumn(ManagedFileOwnerKind kind, String name) {
    for (final StoredPathColumn column in kind.ledgerColumnsAt(schemaVersion)) {
      if (column.of(_db).name == name) return column;
    }
    return null;
  }

  // ── 回收器的库侧操作 ─────────────────────────────────────────────────

  /// 等回收的文件的一页：释放时刻不晚于 [releasedBy] 的，按 `(state_since, root_id,
  /// rel_path)` 排序、从 [after] 之后（键集分页游标）取 [limit] 条。
  ///
  /// 回收器一轮从头走到尾，每条待删都会被看到一次：删不掉的行停在原位不挡后面的
  /// （不是只看头部一页）。
  ///
  /// [isDir] 只取目录型 / 只取文件型的条目。
  Future<List<ManagedFileRow>> pendingDeletions({
    required int releasedBy,
    required bool isDir,
    ManagedFileRow? after,
    int limit = 50,
  }) =>
      (_db.select(_db.managedFiles)
            ..where(($ManagedFilesTable t) {
              Expression<bool> where =
                  t.state.equals(ManagedFileState.pendingDelete.sqlValue) &
                  t.isDir.equals(isDir) &
                  t.stateSince.isSmallerOrEqualValue(releasedBy);
              if (after != null) {
                where =
                    where &
                    (t.stateSince.isBiggerThanValue(after.stateSince) |
                        (t.stateSince.equals(after.stateSince) &
                            (t.rootId.isBiggerThanValue(after.rootId) |
                                (t.rootId.equals(after.rootId) &
                                    t.relPath.isBiggerThanValue(
                                      after.relPath,
                                    )))));
              }
              return where;
            })
            ..orderBy(<OrderClauseGenerator<$ManagedFilesTable>>[
              ($ManagedFilesTable t) => OrderingTerm.asc(t.stateSince),
              ($ManagedFilesTable t) => OrderingTerm.asc(t.rootId),
              ($ManagedFilesTable t) => OrderingTerm.asc(t.relPath),
            ])
            ..limit(limit))
          .get();

  /// [keys] 里落在某个待删目录里面的（不含目录自己）。
  ///
  /// 它们不单独回收：删掉目录里的一项会刷新目录的修改时刻，之后轮到这个目录时，与「释放后
  /// 有新内容写进来」就分不开了，目录作废、里面没登记的东西再没人删（BUG-6972）。等目录有了
  /// 结果再处理：整个收走时它们跟着走，目录作废 / 复活后它们照常单独回收。
  Future<Set<ManagedFileKey>> insidePendingDir(
    Iterable<ManagedFileKey> keys,
  ) async {
    final Map<StorageRootId, Map<String, List<ManagedFileKey>>> byAncestor =
        <StorageRootId, Map<String, List<ManagedFileKey>>>{};
    for (final ManagedFileKey key in keys) {
      final String rel = key.rel;
      for (int i = rel.indexOf('/'); i >= 0; i = rel.indexOf('/', i + 1)) {
        ((byAncestor[key.root] ??= <String, List<ManagedFileKey>>{})[rel
                    .substring(0, i)] ??=
                <ManagedFileKey>[])
            .add(key);
      }
    }
    final Set<ManagedFileKey> out = <ManagedFileKey>{};
    for (final MapEntry<StorageRootId, Map<String, List<ManagedFileKey>>> e
        in byAncestor.entries) {
      final List<QueryRow> dirs = await _db
          .customSelect(
            'SELECT rel_path FROM managed_files WHERE root_id = ? AND '
            "is_dir = 1 AND state = 'pending_delete' AND "
            'rel_path IN ($sqlKeyRows)',
            variables: <Variable<Object>>[
              Variable<String>(e.key.name),
              sqlKeyParameter(e.value.keys.toList(growable: false)),
            ],
          )
          .get();
      for (final QueryRow dir in dirs) {
        out.addAll(e.value[dir.read<String>('rel_path')]!);
      }
    }
    return out;
  }

  /// [keys] 里仍被库里**任何**路径列（不只账本列：最近打开的快照、音乐播放记录……都算）
  /// 指着的文件——回收前的权威核对。目录键还认「有值落在目录里面」；派生目录
  /// （[ManagedDerivedDir]）还认「有属主行的键派生出它」。
  ///
  /// 同一个文件在库里不只有 `fushi-root:` 一种写法（登记成来源后是 `fushi-src:`，作用域外是
  /// `fushi-ext:`，大小写不敏感的盘上大小写也可能不同），所以按文本没找到的再按本机位置
  /// 核对一遍（[_physicallyReferenced]）。
  Future<Set<ManagedFileKey>> referencedAnywhere(
    Iterable<(ManagedFileKey, bool)> keys,
  ) async {
    final List<(ManagedFileKey, bool)> all = keys.toList(growable: false);
    final Set<ManagedFileKey> out = await _derivedReferenced(all);
    for (int i = 0; i < all.length; i += 50) {
      final List<(ManagedFileKey, bool)> chunk = all.sublist(
        i,
        i + 50 > all.length ? all.length : i + 50,
      );
      for (final StoredPathColumn column in storedPathColumnsAt(
        schemaVersion,
      )) {
        if (out.length == all.length) return out;
        await _referencedIn(column, chunk, out);
      }
    }
    await _physicallyReferenced(all, out);
    return out;
  }

  /// [keys] 里还不在 [out] 中、但库里有别的写法指着同一个本机位置的，补进 [out]。里面有（或
  /// 本身就是）某个本地来源根的目录一律算被引用：来源文件夹是用户的，不能整目录删。
  Future<void> _physicallyReferenced(
    List<(ManagedFileKey, bool)> keys,
    Set<ManagedFileKey> out,
  ) async {
    final List<(ManagedFileKey, bool)> rest = <(ManagedFileKey, bool)>[
      for (final (ManagedFileKey key, bool isDir) in keys)
        if (!out.contains(key)) (key, isDir),
    ];
    if (rest.isEmpty) return;
    final Map<int, String> sources = <int, String>{
      for (final MapEntry<int, String> e in (await readDatabaseDefinedRoots(
        _db,
      )).sources.entries)
        e.key: _comparablePath(e.value),
    };
    final Map<ManagedFileKey, List<_Spelling>> spellings =
        <ManagedFileKey, List<_Spelling>>{};
    for (final (ManagedFileKey key, bool isDir) in rest) {
      final String? local = rootRegistry.tryResolve(key.stored);
      if (local == null) continue;
      final String path = _comparablePath(local);
      final ExternalPath external = ExternalPath(local);
      final List<_Spelling> texts = <_Spelling>[
        (text: key.encoded, separator: '/'),
        // 根外路径存本机规范形：Windows 形的一律反斜杠，目录里面的值也是。
        (
          text: external.encode(),
          separator: foreignPathContext(external.absolute).separator,
        ),
      ];
      for (final MapEntry<int, String> source in sources.entries) {
        if (path.startsWith('${source.value}/')) {
          // 相对段从原文切：比较形只归一了分隔符与 ASCII 大小写，长度不变。
          final String rel = local
              .replaceAll(r'\', '/')
              .substring(source.value.length + 1);
          texts.add((
            text: SourcePath(source.key, rel).encode(),
            separator: '/',
          ));
        } else if (isDir &&
            (source.value == path || source.value.startsWith('$path/'))) {
          out.add(key);
        }
      }
      spellings[key] = texts;
    }
    final List<(ManagedFileKey, bool)> pending = <(ManagedFileKey, bool)>[
      for (final (ManagedFileKey key, bool isDir) in rest)
        if (!out.contains(key) && spellings.containsKey(key)) (key, isDir),
    ];
    for (int i = 0; i < pending.length; i += 50) {
      final List<(ManagedFileKey, bool)> chunk = pending.sublist(
        i,
        i + 50 > pending.length ? pending.length : i + 50,
      );
      for (final StoredPathColumn column in storedPathColumnsAt(
        schemaVersion,
      )) {
        await _referencedIn(
          column,
          chunk,
          out,
          spellings: spellings,
          ignoreCase: _kIgnoreCase,
        );
      }
    }
  }

  /// 本机文件系统默认不分大小写（Windows / macOS）。
  static final bool _kIgnoreCase = Platform.isWindows || Platform.isMacOS;

  /// ASCII 小写：与 SQLite 内建 `lower()` 同一口径（它只折叠 ASCII）。
  static String _asciiLower(String text) =>
      text.replaceAllMapped(_upperAscii, (Match m) => m[0]!.toLowerCase());
  static final RegExp _upperAscii = RegExp('[A-Z]+');

  static String _comparablePath(String path) {
    String out = path.replaceAll(r'\', '/');
    while (out.length > 1 && out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return _kIgnoreCase ? _asciiLower(out) : out;
  }

  /// [keys] 里是某个属主行按键派生出的目录的那些（派生目录只按目录键核对）。
  Future<Set<ManagedFileKey>> _derivedReferenced(
    List<(ManagedFileKey, bool)> keys,
  ) async {
    final Set<ManagedFileKey> out = <ManagedFileKey>{};
    for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) {
      final ManagedDerivedDir? derived = kind.derivedDir;
      if (derived == null) continue;
      final ManagedArea? area = areas.byId[derived.areaId];
      if (area == null) continue;
      final String prefix = '${area.relativePath}/';
      final Set<ManagedFileKey> candidates = <ManagedFileKey>{
        for (final (ManagedFileKey key, bool isDir) in keys)
          if (isDir &&
              !out.contains(key) &&
              areas.areaOf(key.root, key.rel) == area &&
              key.rel.startsWith(prefix) &&
              !key.rel.substring(prefix.length).contains('/'))
            key,
      };
      if (candidates.isEmpty) continue;
      // 派生不可逆（哈希），按属主表的键整列算一遍：属主表是书级的小表。
      final String keyColumn = derived.keyColumn(_db).name;
      final List<QueryRow> rows = await _db
          .customSelect(
            'SELECT "$keyColumn" AS k FROM '
            '"${kind.ownerTable(_db).actualTableName}" WHERE "$keyColumn" != \'\'',
          )
          .get();
      final Set<String> leaves = <String>{
        for (final QueryRow row in rows)
          if (derived.leafOf(row.read<String>('k')) case final String leaf)
            leaf,
      };
      for (final ManagedFileKey key in candidates) {
        if (leaves.contains(key.rel.substring(prefix.length))) out.add(key);
      }
    }
    return out;
  }

  /// [keys] 里被 [column] 指着的，补进 [out]。[spellings] 给出每个键在库里的全部写法，缺省只认
  /// 键自己的 `fushi-root:` 文本；[ignoreCase] 按 ASCII 大小写不敏感比。
  Future<void> _referencedIn(
    StoredPathColumn column,
    List<(ManagedFileKey, bool)> keys,
    Set<ManagedFileKey> out, {
    Map<ManagedFileKey, List<_Spelling>>? spellings,
    bool ignoreCase = false,
  }) async {
    final GeneratedColumn<Object> generated = column.of(_db);
    final String table = generated.tableName;
    final String col = '"${generated.name}"';
    final String compared = ignoreCase ? 'lower($col)' : col;
    String fold(String text) => ignoreCase ? _asciiLower(text) : text;
    final bool bare = switch (column.shape) {
      BarePathShape() || SubtitleSourceShape() => true,
      _ => false,
    };
    // 每个键的每种写法：整值 / JSON 字符串，与目录键「落在里面」的前缀。
    final List<({ManagedFileKey key, String whole, String? inside})> wanted =
        <({ManagedFileKey key, String whole, String? inside})>[
          for (final (ManagedFileKey key, bool isDir) in keys)
            if (!out.contains(key))
              for (final (:String text, :String separator)
                  in spellings?[key] ??
                      <_Spelling>[(text: key.encoded, separator: '/')])
                if (bare)
                  (
                    key: key,
                    whole: fold(text),
                    inside: isDir ? fold('$text$separator') : null,
                  )
                else
                  // JSON / 编码值：按 JSON 字符串出现判（目录按「"<目录><分隔符>」出现判，分隔符
                  // 一起编码：反斜杠在 JSON 里是两个字符）。
                  (
                    key: key,
                    whole: fold(jsonEncode(text)),
                    inside: isDir
                        ? fold(_openJsonString('$text$separator'))
                        : null,
                  ),
        ];
    if (wanted.isEmpty) return;
    final List<String> conditions = <String>[];
    final List<Variable<Object>> variables = <Variable<Object>>[];
    for (final (key: _, :String whole, :String? inside) in wanted) {
      conditions.add(bare ? '$compared = ?' : 'instr($compared, ?) > 0');
      variables.add(Variable<String>(whole));
      if (inside == null) continue;
      conditions.add(
        bare
            // 不用 substr 按长度截：Dart 按 UTF-16 计长、SQLite 按码点，路径里有 emoji 就对不上。
            ? 'instr($compared, ?) = 1'
            : 'instr($compared, ?) > 0',
      );
      variables.add(Variable<String>(inside));
    }
    final String filter = column.rowFilter == null
        ? ''
        : ' AND (${column.rowFilter})';
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT DISTINCT $compared AS v FROM "$table" WHERE ($col IS NOT NULL) '
          'AND (${conditions.join(' OR ')})$filter',
          variables: variables,
        )
        .get();
    for (final QueryRow row in rows) {
      final String value = row.read<String>('v');
      for (final (:ManagedFileKey key, :String whole, :String? inside)
          in wanted) {
        final bool hit = bare
            ? value == whole || (inside != null && value.startsWith(inside))
            : value.contains(whole) ||
                  (inside != null && value.contains(inside));
        if (hit) out.add(key);
      }
    }
  }

  /// [text] 的 JSON 字符串去掉末尾的引号（判「以它开头的 JSON 字符串」用）。
  static String _openJsonString(String text) {
    final String quoted = jsonEncode(text);
    return quoted.substring(0, quoted.length - 1);
  }

  /// [keys] 复活为 `live`（回收前核对发现仍被引用）。引用由队列排空 / 对账补登记；字节与
  /// 核对时刻清掉，由下一轮测量补（释放之后盘上可能已是别的内容）。
  Future<void> revive(Iterable<ManagedFileKey> keys) async {
    // 存量触发器按列值全等释放。只改封面也可能释放路径列里并未逐字出现的
    // 批次目录键，目录经权威核对仍被引用时要一起接回属主，避免下次删除漏收。同步安装的
    // 版本目录也是由里面的文件换成的目录键，同样接回。
    final ManagedArea? audiobooks = areas.byId[kAudiobookPersistArea];
    if (audiobooks != null &&
        keys.any(
          (ManagedFileKey key) =>
              audiobooks.contains(key.rel) &&
              isAudiobookRevisionDir(audiobooks, key),
        )) {
      await _syncOwners(ManagedFileOwnerKind.audiobook, null);
      await _syncOwners(ManagedFileOwnerKind.srtBook, null);
    }
    final ManagedArea? inbox = areas.byId[kInboxImportsArea];
    if (inbox != null &&
        keys.any(
          (ManagedFileKey key) => areas.areaOf(key.root, key.rel) == inbox,
        )) {
      final List<QueryRow> rows = await _db
          .customSelect(
            'SELECT book_uid FROM video_books WHERE instr(video_path, ?) > 0 '
            'OR instr(playlist_json, ?) > 0',
            variables: <Variable<Object>>[
              Variable<String>('/${inbox.relativePath}/video/'),
              Variable<String>('/${inbox.relativePath}/video/'),
            ],
          )
          .get();
      if (rows.isNotEmpty) {
        await _syncOwners(
          ManagedFileOwnerKind.videoBook,
          rows.map((QueryRow row) => row.read<String>('book_uid')).toList(),
        );
      }
    }
    final int now = _now();
    await _db.batch((Batch b) {
      for (final ManagedFileKey key in keys) {
        b.customStatement(
          "UPDATE managed_files SET state = 'live', state_since = ?, "
          'attempts = 0, last_error = NULL, bytes = NULL, last_verified_at = NULL '
          'WHERE root_id = ? AND rel_path = ? '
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

  /// 回收完成：删掉 [key] 的账本行（仍是待删、仍无引用才删），并在同一个事务里让罩着它的
  /// 在册目录型条目的字节失效（[_invalidateBytes]）：回收器删的是目录里面的东西（交回的
  /// 换下字幕副本、目录里的墓碑）时，目录的整树字节就变了，之后不会再有属主写入替它失效。
  Future<void> forgetReclaimed(ManagedFileKey key) =>
      _db.writeLockedTransaction(() async {
        await _forgetPending(key);
        await _invalidateBytes(key, self: false);
      });

  Future<void> _forgetPending(ManagedFileKey key) => _db.customUpdate(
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

  /// 回收失败（被占用 / 权限）：保持待删，`attempts + 1`、记原因，不原地重试。递归删可能
  /// 删到一半才失败，罩着它的目录型条目的字节同样失效（见 [forgetReclaimed]）。
  Future<void> recordReclaimFailure(ManagedFileKey key, String error) =>
      _db.writeLockedTransaction(() async {
        await _db.customUpdate(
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
        await _invalidateBytes(key, self: false);
      });

  /// 受管区域里 [path] 的内容刚变过（写入原语落盘 / 删除收尾，经 [ManagedContentSink]）：
  /// 让它自己、罩着它的在册目录型条目、它里面的在册条目的字节失效——字节与测量令牌一起
  /// 清空，同属主行写入时的库触发器。量到一半的结果按令牌作废，存储页把它们算作待测、
  /// 唤醒补量。不是 `fushi-root://` 的路径（不归账本）什么都不做。
  Future<void> invalidateBytesAt(StoredPath path) async {
    if (path is! RootedPath) return;
    await _invalidateBytes(
      ManagedFileKey(path.root, path.rel),
      self: true,
      descendants: true,
    );
  }

  /// 清掉 [key] 的祖先目录型在册条目（[self] 时连同 [key] 自己，[descendants] 时连同它
  /// 里面的在册条目）的字节与测量令牌。已经待测的不改；改了才通知存储页重读。
  Future<void> _invalidateBytes(
    ManagedFileKey key, {
    required bool self,
    bool descendants = false,
  }) async {
    final String rel = key.rel;
    final List<String> ancestors = <String>[
      for (int i = rel.indexOf('/'); i >= 0; i = rel.indexOf('/', i + 1))
        rel.substring(0, i),
    ];
    final List<String> conditions = <String>[
      if (ancestors.isNotEmpty) '(is_dir = 1 AND rel_path IN ($sqlKeyRows))',
      if (self) 'rel_path = ?',
      if (descendants) 'instr(rel_path, ?) = 1',
    ];
    if (conditions.isEmpty) return;
    final int n = await _db.customUpdate(
      'UPDATE managed_files SET bytes = NULL, last_verified_at = NULL '
      "WHERE root_id = ? AND state != 'pending_delete' AND "
      '(bytes IS NOT NULL OR last_verified_at IS NOT NULL) AND '
      '(${conditions.join(' OR ')})',
      variables: <Variable<Object>>[
        Variable<String>(key.root.name),
        if (ancestors.isNotEmpty) sqlKeyParameter(ancestors),
        if (self) Variable<String>(rel),
        if (descendants) Variable<String>('$rel/'),
      ],
    );
    if (n > 0) _notifyLedgerChanged();
  }

  /// 待删文件在释放之后又被写过（同名覆盖、重新导入到同一目录）：盘上已不是被释放的那份
  /// 内容，这条待删作废——删掉账本行（仍是待删、仍无引用才删），**不删文件**。
  ///
  /// 不用「把释放时刻推到现在」表达新内容：那样下一轮回收时 mtime 已早于新时刻，保护
  /// 只管得住一轮。新内容的属主行落库时经待分类队列重新登记；始终没人认领的按未登记
  /// 文件处理：图片区域与有声书区域由对账扫描（过了孤儿最小年龄）收回、交回收器删，书的
  /// 解压目录交孤儿书找回。回收器自己改名出来的墓碑不走这里（按构造就是被
  /// 释放的内容，删失败照 [recordReclaimFailure] 留待下一轮）。
  Future<void> abandonSuperseded(ManagedFileKey key) => _forgetPending(key);

  // ── 对账 ─────────────────────────────────────────────────────────────

  /// 没有引用却还是 `live` / `missing` 的行置待删（复活后再没人登记引用的、恢复备份后
  /// 引用整表重建剩下的）。返回改了几行。
  ///
  /// 释放时刻取在等锁之前：等锁期间写进来的新内容晚于它，回收时判得出来。对账与回收由
  /// 同一个 `ManagedFileKeeper` 串行跑，等锁期间没有本进程的回收器在删目录里的东西；别的
  /// 进程的回收器刚好在删，至多把这条误判成写过、不删，不会误删。
  Future<int> releaseUnreferenced() => _db.customUpdate(
    "UPDATE managed_files SET state = 'pending_delete', state_since = ? "
    "WHERE state != 'pending_delete' AND NOT EXISTS (SELECT 1 FROM "
    'managed_file_refs r WHERE r.root_id = managed_files.root_id AND '
    'r.rel_path = managed_files.rel_path)',
    variables: <Variable<Object>>[Variable<int>(_now())],
    updates: <TableInfo<Table, Object?>>{_db.managedFiles},
    updateKind: UpdateKind.update,
  );

  /// 取一批要核对 / 测量的在册条目（`live` / `missing`），带测量令牌（[ManagedMeasureTicket]）。
  ///
  /// [unmeasuredOnly] 为 true 时只取待测的（`bytes` 为 NULL：新登记、复活、属主行写过之后
  /// 被触发器清空的、`missing` 的；加上里面有待测条目的最外层目录 [_Register.staleDirs]）
  /// ——存储页每次打开唤醒的就是这一种，平时只有刚变过的几条，不把整个账本重新走盘
  /// （BUG-5818 复审）。为 false 时取全部（低频对账：核对每条
  /// 在不在盘上，并兜底重量 Fushi 之外改动过的内容）。
  ///
  /// 从没核对过的（`last_verified_at` 为 NULL）先在同一个事务里盖上本轮取号时刻当令牌。
  Future<List<ManagedMeasureTicket>> checkoutForMeasure({
    required bool unmeasuredOnly,
  }) {
    return _db.writeLockedTransaction(() async {
      await _db.customStatement(
        'UPDATE managed_files SET last_verified_at = ? WHERE '
        "state != 'pending_delete' AND last_verified_at IS NULL",
        <Object>[_now()],
      );
      final _Register register = await _inRegister();
      return <ManagedMeasureTicket>[
        for (final _RegisterRow row in register.rows)
          // 令牌在同一个事务里刚盖过，在册行都有。
          if ((!unmeasuredOnly || register.bytesOf(row) == null) &&
              row.lastVerifiedAt != null)
            ManagedMeasureTicket(
              key: row.key,
              isDir: row.isDir,
              live: row.live,
              bytes: row.bytes,
              token: row.lastVerifiedAt!,
            ),
      ];
    });
  }

  /// 写回一条的核对 / 测量结果：[present] 时置 `live`、写测到的 [bytes]（null = 这次没量出来
  /// （被占用 / 权限），保留原值）；不在盘上置 `missing` 并清掉字节（不占空间，重新出现时
  /// 重测）。核对时刻记成现在。
  ///
  /// 只在令牌还对得上时写（[ManagedMeasureTicket]）：量的过程中属主行被写过（触发器清了
  /// 字节与令牌）、条目被释放 / 改名墓碑，这次结果都作废。结果和账本原样相同时不写（不
  /// 触发表更新，存储页不会因此重读）。返回是否写了库。
  Future<bool> recordMeasured(
    ManagedMeasureTicket ticket, {
    required bool present,
    required int? bytes,
  }) async {
    final bool changed = present
        ? !ticket.live || (bytes != null && bytes != ticket.bytes)
        : ticket.live || ticket.bytes != null;
    if (!changed) return false;
    final int now = _now();
    final ManagedFileState state = present
        ? ManagedFileState.live
        : ManagedFileState.missing;
    final int n = await _db.customUpdate(
      'UPDATE managed_files SET state = ?, '
      'state_since = CASE WHEN state = ? THEN state_since ELSE ? END, '
      'bytes = CASE WHEN ? THEN COALESCE(?, bytes) ELSE NULL END, '
      'last_verified_at = ? '
      'WHERE root_id = ? AND rel_path = ? '
      "AND state != 'pending_delete' AND last_verified_at IS ?",
      variables: <Variable<Object>>[
        Variable<String>(state.sqlValue),
        Variable<String>(state.sqlValue),
        Variable<int>(now),
        Variable<bool>(present),
        Variable<int>(bytes),
        Variable<int>(now),
        Variable<String>(ticket.key.root.name),
        Variable<String>(ticket.key.rel),
        Variable<int>(ticket.token),
      ],
      updates: <TableInfo<Table, Object?>>{_db.managedFiles},
      updateKind: UpdateKind.update,
    );
    return n > 0;
  }

  /// 磁盘上有、账本里没有的孤儿文件登记为待删（对账扫区域发现的）：回收器删之前照样做
  /// [referencedAnywhere] 核对，所以被别处指着的不会删。已在账本里的键不动。返回登记了几条
  /// （含已在账本里的）。
  ///
  /// 释放时刻在拿到写锁之后取：回收器动磁盘都在写锁里，先读钟再等锁的话，等锁期间它删掉
  /// 目录里的一项就会被当成「释放后又被写过」。代价是「判定要删」到「拿到锁」之间写进来的
  /// 新内容也早于释放时刻，回收时认不出来，所以由 [unchanged] 在锁里再核对一次：调用方拿
  /// 判定时量到的与此刻的盘面比，多了新内容就返回 false，不登记。它在取完时刻之后才跑，之后
  /// 再写的又晚于释放时刻，中间不留空档。
  Future<int> adoptOrphans(
    Iterable<(ManagedFileKey, String)> orphans, {
    required Future<bool> Function(ManagedFileKey key) unchanged,
    bool isDir = false,
  }) => _db.writeLockedTransaction(() async {
    final int now = _now();
    final List<(ManagedFileKey, String)> adopted = <(ManagedFileKey, String)>[
      for (final (ManagedFileKey, String) orphan in orphans)
        if (await unchanged(orphan.$1)) orphan,
    ];
    if (adopted.isEmpty) return 0;
    await _db.batch((Batch b) {
      for (final (ManagedFileKey key, String areaId) in adopted) {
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
    return adopted.length;
  });

  /// 账本自己换键（文件键换成目录键）时的 [adoptOrphans]：没有对盘面下过判定，没有可比的。
  static Future<bool> _rekeyed(ManagedFileKey _) async => true;

  /// 把账本会登记的区域里一个**没登记**的路径交给回收器删（导入失败留下的持久目录、用户
  /// 丢弃的孤儿书目录）：以待删入账，回收器删之前照样做 [referencedAnywhere] 核对。受管
  /// 区域里的删除只有回收器一家（BUG-5825），别处不直接递归删。已在账本里的键不动（它有
  /// 自己的引用 / 待删状态）。[path] 不在账本会登记的区域里返回 false：不归账本，调用方
  /// 自行处置。
  ///
  /// 有声书区域里证明不了归 Fushi 的（[mayReclaim]）留在原处、照样返回 true：它可能是用户的
  /// 原件，调用方不能因为账本不收就自己动手删。
  ///
  /// [unchanged] 见 [adoptOrphans]：返回 false 时不登记、照样返回 true（那是新写进来的内容，
  /// 调用方也不能自己删）。
  Future<bool> discard(
    StoredPath path, {
    required bool isDir,
    required Future<bool> Function() unchanged,
  }) async {
    if (path is! RootedPath) return false;
    final ManagedArea? area = areas.areaOf(path.root, path.rel);
    if (area == null || !managedLedgerAreaIds().contains(area.id)) return false;
    final ManagedFileKey key = ManagedFileKey(path.root, path.rel);
    if ((await mayReclaim(<(ManagedFileKey, bool)>[(key, isDir)])).isEmpty) {
      return true;
    }
    // 存量还没核对过就先核对：入账之后它与旧版登记的同形目录就分不开了（见
    // [_dropUnprovenAudiobooks]）。
    await _db.writeLockedTransaction(() async {
      if (area.id == kAudiobookPersistArea &&
          !await MigrationSegmentLedger.isRecorded(
            _db,
            kManagedAudiobookOwnershipStepId,
          )) {
        await _dropUnprovenAudiobooks();
      }
      await adoptOrphans(
        <(ManagedFileKey, String)>[(key, area.id)],
        isDir: isDir,
        unchanged: (ManagedFileKey _) => unchanged(),
      );
    });
    return true;
  }

  /// 账本里已知的 [root] 下、以 [relPrefix] 开头的键（对账扫区域时比对用）。
  Future<Set<String>> knownRels(StorageRootId root, String relPrefix) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT rel_path FROM managed_files WHERE root_id = ? '
          'AND instr(rel_path, ?) = 1',
          variables: <Variable<Object>>[
            Variable<String>(root.name),
            Variable<String>(relPrefix),
          ],
        )
        .get();
    return <String>{
      for (final QueryRow row in rows) row.read<String>('rel_path'),
    };
  }

  /// 最外层的在盘条目与它们的属主（存储页受管区域的明细与总量，BUG-5818）。「最外层」=
  /// 不落在另一条在册目录型条目里面（目录的字节已含它，不重复计）；只取 `live`（`missing`
  /// 不在盘上，不占空间）；落在目录型条目里的文件的引用并到罩着它的最外层目录上。
  ///
  /// 两张表各顺序读一遍，归并在内存里做（见 [_Register]）：存储页每次扫描都读它，对账
  /// 也在同一条连接上，查询不能随条目数平方增长。
  Future<List<ManagedUsageEntry>> usageEntries() async {
    final _Register register = await _inRegister();
    final Map<ManagedFileKey, ManagedUsageEntry> out =
        <ManagedFileKey, ManagedUsageEntry>{
          for (final _RegisterRow row in register.topLevel)
            if (row.live)
              row.key: ManagedUsageEntry(
                key: row.key,
                areaId: row.areaId,
                isDir: row.isDir,
                bytes: register.bytesOf(row),
                owners: <ManagedFileOwner>{},
              ),
        };
    if (out.isEmpty) return const <ManagedUsageEntry>[];
    final List<QueryRow> refs = await _db
        .customSelect(
          'SELECT root_id, rel_path, owner_kind, owner_id FROM managed_file_refs',
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            _db.managedFileRefs,
          },
        )
        .get();
    for (final QueryRow ref in refs) {
      final StorageRootId? root = _rootOf(ref.read<String>('root_id'));
      final ManagedFileOwnerKind? kind = ManagedFileOwnerKind.fromSql(
        ref.read<String>('owner_kind'),
      );
      if (root == null || kind == null) continue;
      final ManagedFileKey key = ManagedFileKey(
        root,
        ref.read<String>('rel_path'),
      );
      final ManagedUsageEntry? entry =
          out[register.outermostDirAbove(key) ?? key];
      entry?.owners.add((kind: kind, id: ref.read<String>('owner_id')));
    }
    return out.values.toList(growable: false);
  }

  /// 在册（不是待删）的全部行，按键排好（输出顺序稳定）。
  Future<_Register> _inRegister() async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT root_id, rel_path, area_id, is_dir, state, bytes, '
          'last_verified_at FROM '
          "managed_files WHERE state != 'pending_delete' "
          'ORDER BY root_id, rel_path',
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            _db.managedFiles,
          },
        )
        .get();
    return _Register(<_RegisterRow>[
      for (final QueryRow row in rows)
        if (_rootOf(row.read<String>('root_id')) case final StorageRootId root)
          _RegisterRow(
            ManagedFileKey(root, row.read<String>('rel_path')),
            row.read<String>('area_id'),
            row.read<int>('is_dir') == 1,
            row.read<String>('state'),
            row.readNullable<int>('bytes'),
            row.readNullable<int>('last_verified_at'),
          ),
    ]);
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

/// 账本管着、可能正等回收的全部键：`pending_delete` 的行（属主删掉之后、回收器删掉之前），
/// 加上待分类队列里还没分类的值（属主写下后又在分类前被删掉的，分类后就是待删）。它们
/// 有主（主是账本），「孤儿」扫描（找回孤儿书等）据此排除，免得把刚删的书当成可找回的
/// 孤儿列出来。队列值不按区域筛（这里没有宿主区域表）：多算的键都是库里刚指过的路径，
/// 排除它们不会漏掉真正的孤儿。
Future<Set<ManagedFileKey>> managedKeysAwaitingReclaim(FushiDatabase db) async {
  final List<ManagedFileRow> rows =
      await (db.select(db.managedFiles)..where(
            ($ManagedFilesTable t) =>
                t.state.equals(ManagedFileState.pendingDelete.sqlValue),
          ))
          .get();
  final Set<ManagedFileKey> out = <ManagedFileKey>{
    for (final ManagedFileRow row in rows)
      if (ManagedFileLedger._rootOf(row.rootId) case final StorageRootId root)
        ManagedFileKey(root, row.relPath),
  };
  final List<QueryRow> queued = await db
      .customSelect(
        'SELECT owner_kind, column_name, value FROM managed_file_intake',
        readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
          db.managedFileIntake,
        },
      )
      .get();
  for (final QueryRow row in queued) {
    final ManagedFileOwnerKind? kind = ManagedFileOwnerKind.fromSql(
      row.read<String>('owner_kind'),
    );
    if (kind == null) continue;
    final String name = row.read<String>('column_name');
    for (final StoredPathColumn column in kind.ledgerColumnsAt(
      kFushiDbSchemaVersion,
    )) {
      if (column.of(db).name != name) continue;
      final _CollectPathElements elements = _CollectPathElements();
      try {
        column.shape.rewrite(row.read<String>('value'), elements);
      } on FormatException {
        continue;
      }
      for (final String element in elements.paths) {
        if (!element.startsWith(StoredPath.rootPrefix)) continue;
        try {
          if (StoredPath.parse(element) case final RootedPath stored
              when kManagedFileRoots.contains(stored.root)) {
            out.add(ManagedFileKey(stored.root, stored.rel));
          }
        } on FormatException {
          continue;
        }
      }
    }
  }
  return out;
}

/// 账本里 `pending_delete` 的行数（ctl 删除口在同一个事务里取删除前后的差，就是这次删除
/// 交给回收器的文件数）。
Future<int> managedFilesPendingDeleteCount(FushiDatabase db) async =>
    (await db
            .customSelect(
              "SELECT COUNT(*) AS n FROM managed_files WHERE state = "
              "'pending_delete'",
              readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
                db.managedFiles,
              },
            )
            .getSingle())
        .read<int>('n');

/// 受管区域里内容变动的上报口：往账本覆盖的目录里写 / 删东西的原语（有声书持久目录的
/// `AudiobookStorage.syncAudioFiles` / `persistFileWithProgress` / `adoptFile`）落盘结束时
/// （成功或撤回）按落点上报一次，账本让罩着它的条目字节失效
/// （[ManagedFileLedger.invalidateBytesAt]）。
///
/// 起因（BUG-5818 第三轮复审）：账本字节原先只靠属主行写入的库触发器失效，前提是调用方
/// 「先落盘、再写属主行」。换音频的被换下旧音频、换字幕的旧副本都是写库**之后**才删的，
/// 撤回也不会再写属主行：这期间量出的整树字节按令牌照样写得回去，之后再没人让它失效。
/// 失效改由写入原语自己按落点做，不依赖调用方的写入顺序；原语的签名要求这个口子（守卫
/// `fushi/test/storage/managed_area_single_deleter_guard_test.dart`），回收器删目录里的
/// 东西时由 [ManagedFileLedger.forgetReclaimed] / [ManagedFileLedger.recordReclaimFailure]
/// 在同一个事务里失效。
abstract interface class ManagedContentSink {
  /// [path]（本机绝对路径）的内容刚变过。
  Future<void> contentChanged(String path);

  /// 写入原语要删掉被换下的旧文件之前调：属主行指向新文件的那次提交先落盘
  /// （[FushiDatabase.flushCommitsToDisk]），断电后不会剩下「库指着旧文件、旧文件已删」。
  Future<void> flushCommitsToDisk();
}

/// 宿主的 [ManagedContentSink]：按本 isolate 的根注册表把路径换成逻辑路径，交账本失效。
final class ManagedLedgerContentSink implements ManagedContentSink {
  /// [db] 是宿主当前这一代库。
  const ManagedLedgerContentSink(this._db);

  final FushiDatabase _db;

  @override
  Future<void> contentChanged(String path) => ManagedFileLedger(
    _db,
    rootRegistry.hostRoots.managedAreas,
    schemaVersion: kFushiDbSchemaVersion,
  ).invalidateBytesAt(rootRegistry.toStored(path));

  @override
  Future<void> flushCommitsToDisk() => _db.flushCommitsToDisk();
}
