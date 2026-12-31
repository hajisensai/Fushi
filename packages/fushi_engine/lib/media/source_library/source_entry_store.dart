/// 来源成员表 `source_entries` 的唯一读写口（架构重构第 3 批 E3，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.3）。
///
/// 一行 = 来源根下一个文件 / 归组单元的成员事实：`primary`（认领了一个库条目，
/// `media_uid` 是它的库身份）/ `sidecar`（归组单元的附属）/ `rejected`（开包判定不是本类
/// 媒体，`content_fp` 是当时的内容指纹，指纹没变就不再重判）/ `duplicate`（这个文件就是库里的
/// 某一条，但本来源没有认领权，只记事实）/ `dismissed`（用户从库里移除了，扫描跳过；写入与恢复在 core `database_source_dismissals.part.dart`，扫描侧的唯一入口是
/// `source_dismissals.dart`）。工作集不装 `dismissed` 行，写回时也不覆盖它们。来源删除时外键级联清掉。
/// 设备本地：不进 Profile、同步、备份。
///
/// 扫描轮次：每轮扫描收尾调 [SourceEntryStore.completeRound]——`media_sources.last_scan_id`
/// +1，本轮见到的行记下这个轮次并回到 `present`（见到了、但内容指纹与入库时记下的不同
/// 的认领行记 `changed`），其余没缺失的行一句 UPDATE 标成 `missing`（记下首次缺失时刻）。缺失策略（回收 / 保留 / 软删）由各宿主按种类登记取，
/// 对账只查 `state = missing`，不再各自枚举。
///
/// 两种用法：
/// - 书 / 漫画 / 有声书 / 游戏扫描要在内存里边扫边改认领（重复判据、负向表、签名），用
///   工作集 [SourceEntryIndex]：[SourceEntryIndex.load] 读出，改过的 rel 经
///   [SourceEntryIndex.persist]（逐条，丢不起的改动）/ [SourceEntryIndex.save]（收尾）写回。
/// - 视频 / 音乐的成员关系由库行派生（`video_books` / `music_tracks` 本身记着来源），扫描收尾
///   用 [SourceEntryStore.syncMembers] 整份对齐。
library;

import 'package:drift/drift.dart';

import 'package:fushi_core/fushi_core.dart';

/// `source_entries.entry_role`。落库串冻结。
enum SourceEntryRole {
  /// 认领了一个库条目。
  primary('primary'),

  /// 归组单元的附属（字幕、cue、封面）。
  sidecar('sidecar'),

  /// 开包判定不是本类媒体。
  rejected('rejected'),

  /// 就是库里的某一条，但本来源没有认领权（手动导入的、同来源的另一份、别的来源的那本）：
  /// 不参与对账、重建、计数，只供删除时认出这个文件也算被移除。
  duplicate(kSourceEntryDuplicateRole),

  /// 用户从库里移除了它的条目：扫描不再自动加回来。
  dismissed(kSourceEntryDismissedRole);

  const SourceEntryRole(this.dbValue);

  /// 落库串。
  final String dbValue;
}

/// `source_entries.state`。落库串冻结。
enum SourceEntryState {
  /// 最近一轮扫描见到了（内容指纹与入库时记下的一致，或没有可比的指纹）。
  present('present'),

  /// 最近一轮扫描见到了，但内容指纹与入库时记下的（`unit_signature`）不同：原件在入库
  /// 之后被换过，库里的内容还是旧的那份。只标记、不自动刷新（拍板台 1DaVBFXQEIb）；
  /// 用户手动刷新后签名换成当前指纹，下一轮回到 `present`。
  changed('changed'),

  /// 最近一轮扫描没见到。
  missing('missing');

  const SourceEntryState(this.dbValue);

  /// 落库串。
  final String dbValue;
}

/// 视频 / 音乐的一条成员（[SourceEntryStore.syncMembers]）。
///
/// [signature] 是远端来源列目录顺带给出的内容指纹（ETag / 大小 + 时间）：用户移除后按它认挪了
/// 位置的同一个文件；本地来源为 null（移除时现场 stat）。
typedef SourceMember = ({
  String uid,
  int? sizeBytes,
  int? mtimeMs,
  String? signature,
});

/// `source_entries` 的唯一读写口（见库文档）。无状态，按需构造。
final class SourceEntryStore {
  /// 见类文档。
  const SourceEntryStore(this._db);

  final FushiDatabase _db;

  /// IN 子句一批的成员数（SQLite 变量上限之内）。
  static const int _chunk = 500;

  /// 来源 [sourceId] 的全部成员行。
  Future<List<SourceEntryRow>> entriesOf(int sourceId) => (_db.select(
    _db.sourceEntries,
  )..where(($SourceEntriesTable t) => t.sourceId.equals(sourceId))).get();

  /// 来源 [sourceId] 里认领了条目、最近一轮没见到的行。
  Future<List<SourceEntryRow>> missingOf(int sourceId) =>
      (_db.select(_db.sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(sourceId) &
                t.state.equals(SourceEntryState.missing.dbValue),
          ))
          .get();

  /// 来源 [sourceId] 里认领了条目 [mediaUid] 的那一行；没有时 null。一个条目在同一来源里
  /// 有多行认领（换位置后旧行还没回收）时取还见得到的那一行。
  Future<SourceEntryRow?> primaryOf(int sourceId, String mediaUid) async {
    final List<SourceEntryRow> rows =
        await (_db.select(_db.sourceEntries)..where(
              ($SourceEntriesTable t) =>
                  t.sourceId.equals(sourceId) &
                  t.mediaUid.equals(mediaUid) &
                  t.entryRole.equals(SourceEntryRole.primary.dbValue),
            ))
            .get();
    for (final SourceEntryRow row in rows) {
      if (row.state != SourceEntryState.missing.dbValue) return row;
    }
    return rows.firstOrNull;
  }

  /// 来源 [sourceId] 里 rel 为 [relPath] 的那一行（主键查）；没有时 null。
  Future<SourceEntryRow?> entryAt(int sourceId, String relPath) =>
      (_db.select(_db.sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(sourceId) & t.relPath.equals(relPath),
          ))
          .getSingleOrNull();

  /// 来源 [sourceId] 里 rel 在 [relPaths] 中的成员行（同 [entryAt]，一批一次查）。
  Future<List<SourceEntryRow>> entriesAt(
    int sourceId,
    Iterable<String> relPaths,
  ) async => <SourceEntryRow>[
    for (final List<String> part in _chunks(relPaths.toList()))
      ...await (_db.select(_db.sourceEntries)..where(
            ($SourceEntriesTable t) =>
                t.sourceId.equals(sourceId) & t.relPath.isIn(part),
          ))
          .get(),
  ];

  /// 在一个事务里写入 [upserts]（按主键覆盖）并删掉 [deletes] 里的 rel。
  Future<void> write(
    int sourceId, {
    Iterable<SourceEntriesCompanion> upserts = const <SourceEntriesCompanion>[],
    Iterable<String> deletes = const <String>[],
  }) {
    final List<SourceEntriesCompanion> rows = upserts.toList();
    final List<String> gone = deletes.toList();
    if (rows.isEmpty && gone.isEmpty) return Future<void>.value();
    return _db.transaction(() async {
      for (final List<String> part in _chunks(gone)) {
        await (_db.delete(_db.sourceEntries)..where(
              ($SourceEntriesTable t) =>
                  t.sourceId.equals(sourceId) & t.relPath.isIn(part),
            ))
            .go();
      }
      if (rows.isNotEmpty) {
        await _db.batch((Batch b) {
          b.insertAllOnConflictUpdate(_db.sourceEntries, rows);
        });
      }
    });
  }

  /// 收尾一轮扫描：`last_scan_id` +1，[seenRels] 里已有的行记下本轮、回到 `present`
  /// （其中在 [changedRels] 里的记 `changed`），其余没缺失的行标成 `missing`
  /// （`first_missing_at` = [nowMs]，已缺失的保留首次时刻）。返回本轮的扫描轮次。一个事务。
  /// `dismissed` 行不归它管（在不在场由 `source_dismissals.dart` 在扫描开头记）。
  Future<int> completeRound(
    int sourceId,
    Iterable<String> seenRels, {
    Set<String> changedRels = const <String>{},
    required int nowMs,
  }) => _db.transaction(() async {
    await _db.customUpdate(
      'UPDATE media_sources SET last_scan_id = last_scan_id + 1 WHERE id = ?',
      variables: <Variable<Object>>[Variable<int>(sourceId)],
      updates: <TableInfo<Table, Object?>>{_db.mediaSources},
      updateKind: UpdateKind.update,
    );
    final QueryRow row = await _db
        .customSelect(
          'SELECT last_scan_id FROM media_sources WHERE id = ?',
          variables: <Variable<Object>>[Variable<int>(sourceId)],
          readsFrom: <ResultSetImplementation<HasResultSet, Object?>>{
            _db.mediaSources,
          },
        )
        .getSingle();
    final int scanId = row.read<int>('last_scan_id');
    final Set<String> seen = seenRels.toSet();
    Future<void> markSeen(Iterable<String> rels, SourceEntryState state) async {
      for (final List<String> part in _chunks(rels.toList())) {
        await (_db.update(_db.sourceEntries)..where(
              ($SourceEntriesTable t) =>
                  t.sourceId.equals(sourceId) &
                  t.relPath.isIn(part) &
                  t.entryRole.equals(SourceEntryRole.dismissed.dbValue).not(),
            ))
            .write(
              SourceEntriesCompanion(
                state: Value<String>(state.dbValue),
                firstMissingAt: const Value<int?>(null),
                lastSeenScanId: Value<int?>(scanId),
              ),
            );
      }
    }

    await markSeen(seen.difference(changedRels), SourceEntryState.present);
    await markSeen(seen.intersection(changedRels), SourceEntryState.changed);
    await _db.customUpdate(
      'UPDATE source_entries SET state = ?, '
      'first_missing_at = coalesce(first_missing_at, ?) '
      'WHERE source_id = ? AND state <> ? AND entry_role <> ? '
      'AND (last_seen_scan_id IS NULL OR last_seen_scan_id < ?)',
      variables: <Variable<Object>>[
        Variable<String>(SourceEntryState.missing.dbValue),
        Variable<int>(nowMs),
        Variable<int>(sourceId),
        Variable<String>(SourceEntryState.missing.dbValue),
        Variable<String>(SourceEntryRole.dismissed.dbValue),
        Variable<int>(scanId),
      ],
      updates: <TableInfo<Table, Object?>>{_db.sourceEntries},
      updateKind: UpdateKind.update,
    );
    return scanId;
  });

  /// 视频 / 音乐：把来源 [sourceId] 的 [mediaType] 成员整份对齐成 [members]（rel → 库身份）。
  /// 已有行的状态与轮次保留；不在 [members] 里的本类型 `primary` 行删掉（库行没了，成员
  /// 关系随之消失）。用户移除过、又自己加回库里的文件（`dismissed` 行上的 rel 重新有了
  /// 库行）改回认领。[seenRels] 非 null 时在同一个事务里收尾一轮扫描（[completeRound]）。
  Future<void> syncMembers(
    int sourceId, {
    required String mediaType,
    required Map<String, SourceMember> members,
    Set<String>? seenRels,
    required int nowMs,
  }) => _db.transaction(() async {
    final List<SourceEntryRow> existing = await entriesOf(sourceId);
    final Map<String, SourceEntryRow> byRel = <String, SourceEntryRow>{
      for (final SourceEntryRow row in existing) row.relPath: row,
    };
    final List<String> stale = <String>[
      for (final SourceEntryRow row in existing)
        if (row.mediaType == mediaType &&
            row.entryRole == SourceEntryRole.primary.dbValue &&
            !members.containsKey(row.relPath))
          row.relPath,
    ];
    final List<SourceEntriesCompanion> upserts = <SourceEntriesCompanion>[];
    members.forEach((String rel, SourceMember member) {
      final SourceEntryRow? old = byRel[rel];
      final bool dismissed =
          old?.entryRole == SourceEntryRole.dismissed.dbValue;
      if (old != null &&
          old.entryRole == SourceEntryRole.primary.dbValue &&
          old.mediaType == mediaType &&
          old.mediaUid == member.uid &&
          old.unitSignature == member.signature &&
          old.sizeBytes == member.sizeBytes &&
          old.mtimeMs == member.mtimeMs) {
        return;
      }
      upserts.add(
        SourceEntriesCompanion(
          sourceId: Value<int>(sourceId),
          relPath: Value<String>(rel),
          entryRole: Value<String>(SourceEntryRole.primary.dbValue),
          mediaType: Value<String>(mediaType),
          mediaUid: Value<String?>(member.uid),
          sizeBytes: Value<int?>(member.sizeBytes),
          mtimeMs: Value<int?>(member.mtimeMs),
          unitSignature: Value<String?>(member.signature),
          contentFp: const Value<String?>(null),
          state: Value<String>(
            dismissed || old == null
                ? SourceEntryState.present.dbValue
                : old.state,
          ),
          firstMissingAt: Value<int?>(dismissed ? null : old?.firstMissingAt),
          lastSeenScanId: Value<int?>(old?.lastSeenScanId),
        ),
      );
    });
    await write(sourceId, upserts: upserts, deletes: stale);
    if (seenRels != null) {
      await completeRound(sourceId, seenRels, nowMs: nowMs);
    }
  });

  static Iterable<List<String>> _chunks(List<String> values) sync* {
    for (int i = 0; i < values.length; i += _chunk) {
      yield values.sublist(
        i,
        i + _chunk > values.length ? values.length : i + _chunk,
      );
    }
  }
}

/// 一个来源的成员工作集（书 / 漫画 / 有声书 / 游戏扫描用）：源相对路径 → 认领的库身份
/// （`primary`）/ 没有认领权的同一条（`duplicate`，[link]）/ 「不是本类媒体」时的内容指纹
/// （`rejected`），外加认领行上的单元签名与
/// 最近一轮的在场状态。从 [SourceEntryStore] 读出，扫描中在内存里改；改过的 rel 记为脏，
/// [persist] 逐条写回（扫描途中丢不起的改动：新导入的卷、负向结论），[save] 收尾时写回
/// 全部脏行，给了本轮见到的源（`seen`）就同时收尾一轮扫描（[SourceEntryStore.completeRound]）。
///
/// 同一来源下**仍然在场**的两个不同文件不会共用一个条目——第二个是另一卷，换名另导
/// （见 `isDuplicateSourceBook`）；多个 rel 指向同一条目只发生在源文件挪了位置、旧 rel
/// 还没被对账清掉时：只要还有一个 rel 在场，条目就不算失效。
final class SourceEntryIndex {
  SourceEntryIndex._(this.sourceId, this.mediaType, this._entries) {
    _entries.forEach((String rel, _Entry e) {
      if (e.uid case final String uid) _indexRel(uid, rel);
    });
  }

  /// 空工作集（来源还没扫过 / 测试）。
  factory SourceEntryIndex.empty(int sourceId, SourceLibraryKind kind) =>
      SourceEntryIndex._(sourceId, kind.dbValue, <String, _Entry>{});

  /// 读来源 [sourceId]（种类 [kind]）的成员行。
  static Future<SourceEntryIndex> load(
    FushiDatabase db,
    int sourceId,
    SourceLibraryKind kind,
  ) async {
    final List<SourceEntryRow> rows = await SourceEntryStore(
      db,
    ).entriesOf(sourceId);
    final SourceEntryIndex index =
        SourceEntryIndex._(sourceId, kind.dbValue, <String, _Entry>{
          for (final SourceEntryRow row in rows)
            if (row.entryRole != SourceEntryRole.dismissed.dbValue)
              row.relPath: _Entry.fromRow(row),
        });
    index._dismissedInPlace = rows.any(
      (SourceEntryRow row) =>
          row.entryRole == SourceEntryRole.dismissed.dbValue &&
          row.state != SourceEntryState.missing.dbValue,
    );
    return index;
  }

  /// `media_sources.id`。
  final int sourceId;

  /// 本来源行的 `media_type`（= 种类的落库串）。
  final String mediaType;

  final Map<String, _Entry> _entries;
  final Set<String> _dirty = <String>{};

  /// 库身份 → 认领它的 rel（[relsOf]）：对账逐本书问一次，每次扫全部条目就是
  /// 「书数 × 条目数」。认领只经 [_claim] 改，与 [_entries] 同步。
  final Map<String, Set<String>> _relsByUid = <String, Set<String>>{};

  void _indexRel(String uid, String rel) =>
      (_relsByUid[uid] ??= <String>{}).add(rel);

  void _claim(String rel, _Entry e, String? uid) {
    final String? old = e.uid;
    if (old == uid) return;
    if (old != null) {
      final Set<String>? rels = _relsByUid[old]?..remove(rel);
      if (rels != null && rels.isEmpty) _relsByUid.remove(old);
    }
    if (uid != null) _indexRel(uid, rel);
    e.uid = uid;
  }

  /// 最近一次 [save] 收尾的那一轮里，扫描计划是否见到了任何源（空挂载点护栏用）。
  bool? _roundFoundAny;

  /// 本轮见到了用户移除过的文件：来源根显然是挂着的，即使计划里一个源都没剩下。
  bool _dismissedInPlace = false;

  _Entry _touch(String rel) {
    _dirty.add(rel);
    return _entries.putIfAbsent(rel, _Entry.new);
  }

  void _dropIfEmpty(String rel) {
    final _Entry? e = _entries[rel];
    if (e != null &&
        e.uid == null &&
        e.linkedUid == null &&
        e.rejectedFp == null) {
      _entries.remove(rel);
    }
  }

  /// 认领表快照：rel → 库身份。
  Map<String, String> get entries =>
      Map<String, String>.unmodifiable(<String, String>{
        for (final MapEntry<String, _Entry> e in _entries.entries)
          if (e.value.uid case final String uid) e.key: uid,
      });

  /// 被认领的库身份集合。
  Set<String> get uids => <String>{
    for (final _Entry e in _entries.values)
      if (e.uid case final String uid) uid,
  };

  /// 一条认领都没有。
  bool get isEmpty => !_entries.values.any((_Entry e) => e.uid != null);

  /// [rel] 认领的库身份。
  String? uidOf(String rel) => _entries[rel]?.uid;

  /// [rel] 认领 [uid]（取代它上面的负向结论）。
  void put(String rel, String uid) {
    final _Entry e = _touch(rel);
    if (e.uid != uid) {
      e
        ..signature = null
        ..changed = false;
    }
    _claim(rel, e, uid);
    e
      ..linkedUid = null
      ..rejectedFp = null;
  }

  /// 记下 [rel] 就是库里的 [uid]，但本来源没有认领权（扫描按重名跳过它时）。不算认领：
  /// [uidOf] / [uids] / [relsOf] 都看不到它。已经认领着别的条目的 rel 不改。[signature] 是
  /// 远端来源列目录顺带的内容指纹。
  void link(String rel, String uid, {String? signature}) {
    final _Entry? old = _entries[rel];
    if (uid.isEmpty ||
        old?.uid != null ||
        (old != null && old.linkedUid == uid && old.signature == signature)) {
      return;
    }
    _touch(rel)
      ..linkedUid = uid
      ..signature = signature
      ..rejectedFp = null;
  }

  /// 撤掉 [rel] 的认领（连同签名）。
  void remove(String rel) {
    if (!_entries.containsKey(rel)) return;
    final _Entry e = _touch(rel);
    _claim(rel, e, null);
    e
      ..linkedUid = null
      ..signature = null
      ..changed = false;
    _dropIfEmpty(rel);
  }

  /// [rel] 上次记下的单元签名；没记过为 null。
  String? signatureOf(String rel) {
    final _Entry? e = _entries[rel];
    return e?.uid == null ? null : e!.signature;
  }

  /// 记下已认领的 [rel] 当前的单元签名（没认领的 rel 不记：签名只在 `primary` 上）。
  void putSignature(String rel, String signature) {
    if (_entries[rel]?.uid == null) return;
    _touch(rel).signature = signature;
  }

  /// 认领 [uid] 的 rel。
  List<String> relsOf(String uid) =>
      _relsByUid[uid]?.toList(growable: false) ?? const <String>[];

  /// 丢掉指向已不在库的条目的认领与 [link]（对账回收、导入回滚等），返回丢掉的条数。
  int retainUids(Set<String> liveUids) {
    final List<String> dead = <String>[
      for (final MapEntry<String, _Entry> e in _entries.entries)
        if (e.value.uid ?? e.value.linkedUid case final String uid
            when !liveUids.contains(uid))
          e.key,
    ];
    dead.forEach(remove);
    return dead.length;
  }

  /// [rel] 上次被判「不是本类媒体」、且内容指纹仍是 [fingerprint]。指纹为 null 一律不算
  /// 命中——宁可重判，不凭空跳过。
  bool isRejected(String rel, String? fingerprint) =>
      fingerprint != null && _entries[rel]?.rejectedFp == fingerprint;

  /// 记下 [rel] 在内容指纹 [fingerprint] 下不是本类媒体；指纹为 null 不记。
  void reject(String rel, String? fingerprint) {
    if (fingerprint == null) return;
    final _Entry e = _touch(rel);
    _claim(rel, e, null);
    e
      ..linkedUid = null
      ..signature = null
      ..changed = false
      ..rejectedFp = fingerprint;
  }

  /// 负向表快照：rel → 内容指纹。
  Map<String, String> get rejected =>
      Map<String, String>.unmodifiable(<String, String>{
        for (final MapEntry<String, _Entry> e in _entries.entries)
          if (e.value.rejectedFp case final String fp) e.key: fp,
      });

  /// 只留下本轮仍在场的源的负向结论（文件删了 / 改名了，旧判定随之作废）。
  void retainRejected(Set<String> presentRels) {
    final List<String> gone = <String>[
      for (final MapEntry<String, _Entry> e in _entries.entries)
        if (e.value.rejectedFp != null && !presentRels.contains(e.key)) e.key,
    ];
    for (final String rel in gone) {
      _touch(rel).rejectedFp = null;
      _dropIfEmpty(rel);
    }
  }

  /// [rel] 在最近一轮扫描里没被见到（`state = missing`）。
  bool isMissing(String rel) => _entries[rel]?.missing ?? false;

  /// [rel] 的原件在入库之后被换过、库里的内容还没刷新（`state = changed`，或本轮扫描
  /// 刚经 [setChanged] 标上、还没收尾）。
  bool isChanged(String rel) => _entries[rel]?.changed ?? false;

  /// 记下已认领的 [rel] 的原件与入库时那份是否不同（没认领的 rel 不记）。收尾
  /// （[save] 带 `seen`）时落成 `changed` / `present`；本轮没见到的行照旧标缺失。
  void setChanged(String rel, {required bool changed}) {
    final _Entry? e = _entries[rel];
    if (e == null || e.uid == null || e.changed == changed) return;
    _touch(rel).changed = changed;
  }

  /// 最近一次收尾的那一轮扫描计划见到了任何源（没收尾过时 null）。
  bool? get roundFoundAny => _roundFoundAny;

  /// 把 [rels] 当前的内存状态逐条写回（一个事务；与工作集大小无关）。给扫描途中「丢了就
  /// 找不回来」的改动用；整轮收尾仍 [save] 一次。
  Future<void> persist(FushiDatabase db, Iterable<String> rels) async {
    final Set<String> target = <String>{
      for (final String rel in rels)
        if (_dirty.contains(rel)) rel,
    };
    if (target.isEmpty) return;
    await _flush(SourceEntryStore(db), target);
  }

  /// 写回全部脏行；[seen] 非 null 时同一个事务里收尾一轮扫描：[seen] 是本轮扫描计划见到
  /// 的源（rel），工作集里其余行标成缺失（见 [SourceEntryStore.completeRound]）。
  Future<void> save(
    FushiDatabase db, {
    Set<String>? seen,
    DateTime? now,
  }) async {
    final SourceEntryStore store = SourceEntryStore(db);
    if (seen == null) {
      if (_dirty.isNotEmpty) await _flush(store, Set<String>.of(_dirty));
      return;
    }
    final int nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    await db.transaction(() async {
      await _flush(store, Set<String>.of(_dirty));
      final int scanId = await store.completeRound(
        sourceId,
        seen,
        changedRels: <String>{
          for (final MapEntry<String, _Entry> e in _entries.entries)
            if (e.value.changed) e.key,
        },
        nowMs: nowMs,
      );
      for (final MapEntry<String, _Entry> e in _entries.entries) {
        if (seen.contains(e.key)) {
          e.value
            ..missing = false
            ..firstMissingAt = null
            ..lastSeenScanId = scanId;
        } else if (!e.value.missing) {
          e.value
            ..missing = true
            ..changed = false
            ..firstMissingAt ??= nowMs;
        }
      }
    });
    _roundFoundAny = seen.isNotEmpty || _dismissedInPlace;
  }

  Future<void> _flush(SourceEntryStore store, Set<String> rels) =>
      store._db.transaction(() => _flushInTransaction(store, rels));

  Future<void> _flushInTransaction(
    SourceEntryStore store,
    Set<String> rels,
  ) async {
    final List<SourceEntriesCompanion> upserts = <SourceEntriesCompanion>[];
    final List<String> deletes = <String>[];
    // 扫描途中用户把刚导入的条目删了：库里那一行已是「已移除」，工作集里的旧认领不盖回去。
    final Set<String> dismissed = <String>{
      for (final SourceEntryRow row in await store.entriesAt(sourceId, rels))
        if (row.entryRole == SourceEntryRole.dismissed.dbValue) row.relPath,
    };
    for (final String rel in rels) {
      if (dismissed.contains(rel)) continue;
      final _Entry? e = _entries[rel];
      if (e == null) {
        deletes.add(rel);
        continue;
      }
      upserts.add(e.toCompanion(sourceId, rel, mediaType));
    }
    await store.write(sourceId, upserts: upserts, deletes: deletes);
    _dirty.removeAll(rels);
  }
}

/// 工作集里一个 rel 的状态（一行 `source_entries`）。
final class _Entry {
  _Entry();

  _Entry.fromRow(SourceEntryRow row)
    : uid = row.entryRole == SourceEntryRole.primary.dbValue
          ? row.mediaUid
          : null,
      linkedUid = row.entryRole == SourceEntryRole.duplicate.dbValue
          ? row.mediaUid
          : null,
      rejectedFp = row.entryRole == SourceEntryRole.rejected.dbValue
          ? row.contentFp
          : null,
      signature = row.unitSignature,
      sizeBytes = row.sizeBytes,
      mtimeMs = row.mtimeMs,
      missing = row.state == SourceEntryState.missing.dbValue,
      changed = row.state == SourceEntryState.changed.dbValue,
      firstMissingAt = row.firstMissingAt,
      lastSeenScanId = row.lastSeenScanId;

  String? uid;

  /// 没有认领权的同一条（[SourceEntryIndex.link]）；[uid] 有值时为 null。
  String? linkedUid;
  String? rejectedFp;
  String? signature;
  int? sizeBytes;
  int? mtimeMs;

  /// 最近一轮扫描没见到（`state = missing`）。
  bool missing = false;

  /// 见到了、但原件与入库时那份不同（`state = changed`）；只在认领行上有意义。
  bool changed = false;
  int? firstMissingAt;
  int? lastSeenScanId;

  SourceEntriesCompanion toCompanion(int sourceId, String rel, String type) {
    final bool claimed = uid != null;
    final String? entry = uid ?? linkedUid;
    return SourceEntriesCompanion(
      sourceId: Value<int>(sourceId),
      relPath: Value<String>(rel),
      entryRole: Value<String>(
        (claimed
                ? SourceEntryRole.primary
                : entry != null
                ? SourceEntryRole.duplicate
                : SourceEntryRole.rejected)
            .dbValue,
      ),
      mediaType: Value<String>(type),
      mediaUid: Value<String?>(entry),
      unitSignature: Value<String?>(entry == null ? null : signature),
      sizeBytes: Value<int?>(sizeBytes),
      mtimeMs: Value<int?>(mtimeMs),
      contentFp: Value<String?>(entry == null ? rejectedFp : null),
      state: Value<String>(
        (missing
                ? SourceEntryState.missing
                : claimed && changed
                ? SourceEntryState.changed
                : SourceEntryState.present)
            .dbValue,
      ),
      firstMissingAt: Value<int?>(firstMissingAt),
      lastSeenScanId: Value<int?>(lastSeenScanId),
    );
  }
}
