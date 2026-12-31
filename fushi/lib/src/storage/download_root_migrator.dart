import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_storage_areas.dart'
    show kAtomicWritePendingSuffix;
import 'package:fushi/src/storage/directory_move.dart';
import 'package:fushi/src/storage/download_layout.dart';

/// 搬已下载内容失败的类别（UI 据此选文案；细节在 [DownloadRootMoveReport.detail]）。
enum DownloadRootMoveFailure {
  /// 还有下载任务在往旧目录里写，先等它们结束 / 取消。
  busy,

  /// 新旧目录互相嵌套（搬着搬着把目标搬进自己）。
  nested,

  /// 某个域落到新目录失败（空间不足 / 权限 / 文件被占用）。**所有**域都已撤回：
  /// 旧目录、书库、下载根偏好都没动。
  copyFailed,

  /// 全部域已落到新目录，但提交新下载根（库里的偏好）失败。已落的域全部撤回，旧根原样
  /// 生效。
  commitFailed,
}

/// 一次搬移的结果。
class DownloadRootMoveReport {
  const DownloadRootMoveReport._({
    required this.movedDomains,
    required this.leftoverDirectories,
    this.failure,
    this.detail,
  });

  /// 成功（[leftoverDirectories] 可能非空：数据已在新目录，旧目录删不干净）。
  const DownloadRootMoveReport.success({
    required List<String> movedDomains,
    List<String> leftoverDirectories = const <String>[],
  }) : this._(
         movedDomains: movedDomains,
         leftoverDirectories: leftoverDirectories,
       );

  /// 失败：[failure] 非空，[detail] 是给人看的原因（路径 + 系统报错）。
  ///
  /// 搬移是全有或全无的，失败时没有任何域留在新目录，[movedDomains] 恒为空。
  const DownloadRootMoveReport.failed(
    DownloadRootMoveFailure failure, {
    String? detail,
  }) : this._(
         movedDomains: const <String>[],
         leftoverDirectories: const <String>[],
         failure: failure,
         detail: detail,
       );

  /// 已搬到新根的域（只在成功时非空）。
  final List<String> movedDomains;

  /// 搬完后没删掉的旧目录（文件被占用等）。数据已经在新目录、书库随下载根解析过去，
  /// 这些只是多占的空间，用户可以手动删。
  final List<String> leftoverDirectories;
  final DownloadRootMoveFailure? failure;
  final String? detail;

  bool get succeeded => failure == null;
}

/// 改下载根时可搬的下载域（[kMigratableDownloadDomains]：在线漫画、音乐插件）怎么处置。
///
/// 库里存逻辑路径（第 3 批 D2）：这两个域下的文件存 `fushi-root://downloads/<rel>`
/// （下载根只覆盖这两个域，fushi_core `kDownloadsRootTopLevelEntries`；torrent 与发现页下载
/// 不归下载根，换根时本来就留在原处）。所以换下载根只有两种处置，都不倒推路径：
///  - **搬**（[move]）：文件搬到新根，库里的行不动，提交新下载根后按新根解析；
///  - **不搬**（[detach]）：文件留在旧根，归下载根的行按旧位置的绝对路径重新判根
///    （落在 documents 等受管根里的归那个根，真正在库外的才是 `fushi-ext:`），之后不再随
///    下载根走。
///
/// 新下载根的值（偏好 `download_save_root`）就在库里，[move] 照设计 §2.5 的文件步骤纪律
/// （先落 → 提交值 → 再删源），并在动任何文件之前写下进行中记录 [journal]
/// （`AppStorageArea.downloadRootMoveJournal`：新旧根、要搬的域、各域的目标目录是不是本次
/// 新建的）：
///  0. **写记录**。写不下 → [DownloadRootMoveFailure.copyFailed]，什么都没动。
///  1. **全部域落文件**：目标不存在时先试 `rename`（同卷 O(1)，几 GB 的漫画不复制）；跨卷或
///     目标已有内容时 [copyTreeMerging]（源不删）。任何一个域失败 → 撤回本次所有已落的域
///     （rename 的改名回去、本次新建的目标目录删掉；目标原本就有的内容不碰）→
///     [DownloadRootMoveFailure.copyFailed]。
///  2. **提交新下载根**（调用方给的 `commitRoot`，一个库事务）：失败 → 同样撤回已落的域
///     → [DownloadRootMoveFailure.commitFailed]。
///  3. **删旧目录**（只有复制落地的域需要）：删不掉记进
///     [DownloadRootMoveReport.leftoverDirectories]（数据已在新根、库已指新根）。最后删记录。
///
/// 进程在 1～3 之间任何一处崩溃，记录都还在：下次启动 [recoverInterruptedMove] 看库里的下载根
/// 是否已经是新根——还没提交就把已落的域撤回到旧根（rename 的改名回去、本次新建的目标删掉），
/// 库与文件回到搬之前；已提交就补完第 3 步。rename 落地的域在提交前离开旧根不再是悬空窗口：
/// 记录先于改名落盘，启动恢复在任何媒体服务之前把它放回去。
///
/// 撤回本身失败（改名回不去 / 删不掉）时把原因拼进 [DownloadRootMoveReport.detail]，
/// 不静默，记录留着由下次启动再撤回一次。调用方负责搬之前确认没有在写这些目录的下载任务
/// （[busyReason]）。
class DownloadRootMigrator {
  DownloadRootMigrator({
    required this.database,
    required this.journal,
    List<String>? domains,
  }) : domains = domains ?? kMigratableDownloadDomains;

  final FushiDatabase database;

  /// 进行中记录（`AppStorageArea.downloadRootMoveJournal`）。
  final File journal;

  final List<String> domains;

  /// 旧根下有没有任何一个可搬的域有文件（决定要不要问用户「搬不搬」）。
  Future<bool> hasMovableContent(String oldRoot) async {
    for (final String domain in domains) {
      if (await directoryHasFiles(
        Directory(DownloadLayout.domainPath(oldRoot, domain)),
      )) {
        return true;
      }
    }
    return false;
  }

  /// 把 [oldRoot] 下的各个域搬到 [newRoot]，落好后调 [commitRoot] 提交新下载根，再删旧
  /// 目录。[busyReason] 非空就拒绝（不动任何东西，也不提交）。
  Future<DownloadRootMoveReport> move({
    required String oldRoot,
    required String newRoot,
    required Future<void> Function() commitRoot,
    String? busyReason,
  }) async {
    if (busyReason != null) {
      return DownloadRootMoveReport.failed(
        DownloadRootMoveFailure.busy,
        detail: busyReason,
      );
    }
    final String from = p.normalize(oldRoot);
    final String to = p.normalize(newRoot);
    if (p.equals(from, to)) {
      // 没有要落的域：撤回是空操作，提交失败照样按契约报告。
      return await _commit(commitRoot, const <_PlacedDomain>[]) ??
          const DownloadRootMoveReport.success(movedDomains: <String>[]);
    }
    for (final String domain in domains) {
      final String source = DownloadLayout.domainPath(from, domain);
      final String target = DownloadLayout.domainPath(to, domain);
      if (p.isWithin(source, to) ||
          p.equals(source, to) ||
          p.isWithin(target, from) ||
          p.equals(target, from)) {
        return DownloadRootMoveReport.failed(
          DownloadRootMoveFailure.nested,
          detail: '$from → $to',
        );
      }
    }
    // 0. 要搬的域与各域目标是否本次新建，先记下来（动任何文件之前）。
    final List<_PlannedDomain> plan = <_PlannedDomain>[
      for (final String domain in domains)
        if (await directoryHasFiles(
          Directory(DownloadLayout.domainPath(from, domain)),
        ))
          _PlannedDomain(
            domain: domain,
            source: Directory(DownloadLayout.domainPath(from, domain)),
            target: Directory(DownloadLayout.domainPath(to, domain)),
            createdTarget: !await Directory(
              DownloadLayout.domainPath(to, domain),
            ).exists(),
          ),
    ];
    if (plan.isEmpty) {
      return await _commit(commitRoot, const <_PlacedDomain>[]) ??
          const DownloadRootMoveReport.success(movedDomains: <String>[]);
    }
    try {
      await _writeJournal(_MoveJournal(from: from, to: to, plan: plan));
    } on FileSystemException catch (error) {
      return DownloadRootMoveReport.failed(
        DownloadRootMoveFailure.copyFailed,
        detail: _describe(error),
      );
    }
    // 1. 全部域落文件（不删源）。
    final List<_PlacedDomain> placed = <_PlacedDomain>[];
    for (final _PlannedDomain item in plan) {
      bool renamed = false;
      try {
        await item.target.parent.create(recursive: true);
        if (item.createdTarget) {
          try {
            await item.source.rename(item.target.path);
            renamed = true;
          } on FileSystemException {
            // 跨卷：走复制。
          }
        }
        if (!renamed) await copyTreeMerging(item.source, item.target);
      } on FileSystemException catch (error) {
        final List<String> rollback = await _rollbackAndForget(<_PlacedDomain>[
          ...placed,
          _PlacedDomain(item, renamed: renamed),
        ]);
        return DownloadRootMoveReport.failed(
          DownloadRootMoveFailure.copyFailed,
          detail: <String>[_describe(error), ...rollback].join('; '),
        );
      }
      placed.add(_PlacedDomain(item, renamed: renamed));
    }
    // 2. 提交新下载根。失败：撤回已落的域，库与旧根原样。
    final DownloadRootMoveReport? commitFailure = await _commit(
      commitRoot,
      placed,
    );
    if (commitFailure != null) return commitFailure;

    // 3. 删旧目录（复制落地的域），最后删记录。新下载根先落盘：断电后库不会退回旧根。
    await database.flushCommitsToDisk();
    final List<String> leftovers = <String>[
      for (final _PlacedDomain item in placed)
        if (!item.renamed && !await _deleteSource(item.plan.source))
          item.plan.source.path,
    ];
    await _forgetJournal();
    return DownloadRootMoveReport.success(
      movedDomains: <String>[
        for (final _PlacedDomain item in placed) item.plan.domain,
      ],
      leftoverDirectories: leftovers,
    );
  }

  /// 调 [commitRoot]；失败时撤回 [placed] 并返回 [DownloadRootMoveFailure.commitFailed]
  /// 的报告，成功返回 null。
  Future<DownloadRootMoveReport?> _commit(
    Future<void> Function() commitRoot,
    List<_PlacedDomain> placed,
  ) async {
    try {
      await commitRoot();
      return null;
    } on Exception catch (error) {
      final List<String> rollback = placed.isEmpty
          ? const <String>[]
          : await _rollbackAndForget(placed);
      return DownloadRootMoveReport.failed(
        DownloadRootMoveFailure.commitFailed,
        detail: <String>[error.toString(), ...rollback].join('; '),
      );
    }
  }

  /// 启动时（任何媒体服务读写下载目录之前）处理上次没走完的 [move]：没有记录时什么都不做、
  /// 返回 null。
  ///
  /// 库里的下载根（「宿主根表 + 库里定义的根」解析出的 `downloads` 根）就是有没有提交的唯一
  /// 判据：
  ///  - 还是旧根（崩在提交之前）：已落的域撤回——目标在、源不在的是改名落地的，改名回去；
  ///    目标是本次新建、源还在的是复制到一半，删掉目标；目标原本就有内容的不碰。
  ///  - 已是新根（崩在提交之后）：补完删源（源与目标都在的是复制落地的域）。
  ///  - 两个都不是（记录与库对不上，不该发生）：不动任何文件，只删记录并如实报告。
  ///
  /// 撤回失败时记录留着（下次启动再来），原因进返回值的 [DownloadRootMoveRecovery.problems]。
  Future<DownloadRootMoveRecovery?> recoverInterruptedMove() async {
    final _MoveJournal? pending = await _readJournal();
    if (pending == null) return null;
    final String? current = buildStoredPathMapper(
      rootRegistry.hostRoots,
      await readDatabaseDefinedRoots(database),
    ).tryResolve(RootedPath(StorageRootId.downloads, ''));
    final List<String> problems = <String>[];
    final DownloadRootMoveRecoveryOutcome outcome;
    if (current != null && p.equals(p.normalize(current), pending.to)) {
      outcome = DownloadRootMoveRecoveryOutcome.completed;
      await database.flushCommitsToDisk();
      for (final _PlannedDomain item in pending.plan) {
        if (await item.source.exists() &&
            await item.target.exists() &&
            !await _deleteSource(item.source)) {
          problems.add(item.source.path);
        }
      }
      await _forgetJournal();
    } else if (current != null &&
        p.equals(p.normalize(current), pending.from)) {
      outcome = DownloadRootMoveRecoveryOutcome.rolledBack;
      problems.addAll(
        await _rollbackAndForget(<_PlacedDomain>[
          for (final _PlannedDomain item in pending.plan)
            if (item.createdTarget && await item.target.exists())
              _PlacedDomain(item, renamed: !await item.source.exists()),
        ]),
      );
    } else {
      outcome = DownloadRootMoveRecoveryOutcome.unrecognized;
      problems.add('download root is ${current ?? '(unresolvable)'}');
      await _forgetJournal();
    }
    return DownloadRootMoveRecovery(
      outcome: outcome,
      from: pending.from,
      to: pending.to,
      problems: problems,
    );
  }

  /// 删一个复制落地的域的旧目录；删不掉返回 false（数据已在新根，只是多占空间）。
  static Future<bool> _deleteSource(Directory source) async {
    try {
      await source.delete(recursive: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// 撤回 [placed]；全部撤回了就删记录，撤回不全留着记录（下次启动再撤回）。返回撤回失败的
  /// 原因（空 = 全部撤回）。
  Future<List<String>> _rollbackAndForget(List<_PlacedDomain> placed) async {
    final List<String> problems = await _rollback(placed);
    if (problems.isEmpty) await _forgetJournal();
    return problems;
  }

  /// 原子写记录（临时文件 + 改名，`flush` 到盘）。
  Future<void> _writeJournal(_MoveJournal record) async {
    await journal.parent.create(recursive: true);
    final File temp = File('${journal.path}$kAtomicWritePendingSuffix');
    await temp.writeAsString(jsonEncode(record.toJson()), flush: true);
    await temp.rename(journal.path);
  }

  /// 读记录；没有或坏了（写到一半的只会是临时文件，正式名不会坏；坏了按没有处理并删掉）返回
  /// null。
  Future<_MoveJournal?> _readJournal() async {
    if (!await journal.exists()) return null;
    try {
      return _MoveJournal.fromJson(jsonDecode(await journal.readAsString()));
    } on FormatException {
      await _forgetJournal();
      return null;
    }
  }

  /// 删记录（及没改名成功的临时文件）。删不掉不报错：留下的记录下次启动由
  /// [recoverInterruptedMove] 按库里的下载根再判一次——已提交的补删源（源已不在就什么都不
  /// 做）、没提交的撤回（已撤回的什么都不做），结果相同。
  Future<void> _forgetJournal() async {
    for (final File f in <File>[
      journal,
      File('${journal.path}$kAtomicWritePendingSuffix'),
    ]) {
      try {
        if (await f.exists()) await f.delete();
      } on FileSystemException {
        // 见方法文档：留给下次启动的恢复，结果与删掉相同。
      }
    }
  }

  /// 不搬：当前下载根里的产物留在原处。库里归下载根的行（只可能在可搬域下）先按当前根
  /// 解析成旧位置的绝对路径，再用「宿主根表 + 新下载根 [newRootPref]（空串 = 宿主默认下载
  /// 根）」拼出的换算器重新判根——和之后 [RootRegistry.toStored] 对同一个文件的判法是同一
  /// 份：默认下载根就在 documents 根里，旧位置在那里的行落回 `fushi-root://documents/…`
  /// （随数据根迁移整体搬走），真正在库外的才落 `fushi-ext:`。
  ///
  /// 必须在调用方提交新下载根的**同一个**库事务里调（先改行、再写偏好，一起提交）：两者
  /// 分开提交时，中间崩溃会让行与根对不上。新旧下载根解析到同一处时什么都不改。
  Future<void> detach({required String newRootPref}) async {
    final StorageRootTable hostRoots = rootRegistry.hostRoots;
    final DatabaseDefinedRoots current = await readDatabaseDefinedRoots(
      database,
    );
    final String trimmed = newRootPref.trim();
    final StoredPathMapper before = buildStoredPathMapper(hostRoots, current);
    final StoredPathMapper after = buildStoredPathMapper(
      hostRoots,
      DatabaseDefinedRoots(
        sources: current.sources,
        rejectedSources: current.rejectedSources,
        downloadSaveRoot: trimmed.isEmpty ? null : trimmed,
      ),
    );
    final StoredPath downloadsBase = RootedPath(StorageRootId.downloads, '');
    final String? oldBase = before.tryResolve(downloadsBase);
    final String? newBase = after.tryResolve(downloadsBase);
    if (oldBase == null || (newBase != null && p.equals(oldBase, newBase))) {
      return;
    }
    await rewriteAllStoredPaths(
      database,
      (StoredPath stored) => switch (stored) {
        RootedPath(root: StorageRootId.downloads) => after.classify(
          before.resolve(stored),
        ),
        _ => stored,
      },
      schemaVersion: kFushiDbSchemaVersion,
    );
  }

  /// 撤回本次已落到新根的域（倒序）：rename 的改名回去，本次新建的目标目录删掉
  /// （目标原本就有的内容不碰）。返回撤回失败的原因（空 = 全部撤回）。
  static Future<List<String>> _rollback(List<_PlacedDomain> placed) async {
    final List<String> problems = <String>[];
    for (final _PlacedDomain item in placed.reversed) {
      try {
        final _PlannedDomain plan = item.plan;
        if (item.renamed) {
          await plan.target.rename(plan.source.path);
        } else if (plan.createdTarget && await plan.target.exists()) {
          await plan.target.delete(recursive: true);
        }
      } on FileSystemException catch (error) {
        problems.add(_describe(error));
      }
    }
    return problems;
  }

  static String _describe(FileSystemException error) {
    final String path = error.path ?? '';
    final String os = error.osError?.message ?? '';
    return <String>[
      error.message,
      if (path.isNotEmpty) path,
      if (os.isNotEmpty) os,
    ].join(' — ');
  }
}

/// 一个要搬的域（第 0 阶段定下、写进记录）。
class _PlannedDomain {
  const _PlannedDomain({
    required this.domain,
    required this.source,
    required this.target,
    required this.createdTarget,
  });

  final String domain;
  final Directory source;
  final Directory target;

  /// 目标目录是本次新建的（撤回时整个删掉；只有这时才试 `rename`）；false = 目标原本就有
  /// 内容，合并复制、撤回时不碰。
  final bool createdTarget;
}

/// 第 1 阶段已落到新根的一个域（撤回与删源用）。
class _PlacedDomain {
  const _PlacedDomain(this.plan, {required this.renamed});

  final _PlannedDomain plan;

  /// 经 `rename` 落地（源已不在原处，撤回要改名回去）；false = 复制落地（源还在）。
  final bool renamed;
}

/// 进行中记录的内容（[DownloadRootMigrator.journal]）。
class _MoveJournal {
  const _MoveJournal({
    required this.from,
    required this.to,
    required this.plan,
  });

  /// 从磁盘读回；形状不对抛 [FormatException]。
  factory _MoveJournal.fromJson(Object? json) {
    if (json is! Map<String, Object?> ||
        json['from'] is! String ||
        json['to'] is! String ||
        json['domains'] is! List<Object?>) {
      throw const FormatException('download root move journal');
    }
    final String from = json['from']! as String;
    final String to = json['to']! as String;
    return _MoveJournal(
      from: from,
      to: to,
      plan: <_PlannedDomain>[
        for (final Object? e in json['domains']! as List<Object?>)
          if (e case {
            'domain': final String domain,
            'createdTarget': final bool createdTarget,
          })
            _PlannedDomain(
              domain: domain,
              source: Directory(DownloadLayout.domainPath(from, domain)),
              target: Directory(DownloadLayout.domainPath(to, domain)),
              createdTarget: createdTarget,
            )
          else
            throw const FormatException('download root move journal entry'),
      ],
    );
  }

  final String from;
  final String to;
  final List<_PlannedDomain> plan;

  Map<String, Object?> toJson() => <String, Object?>{
    'from': from,
    'to': to,
    'domains': <Map<String, Object?>>[
      for (final _PlannedDomain item in plan)
        <String, Object?>{
          'domain': item.domain,
          'createdTarget': item.createdTarget,
        },
    ],
  };
}

/// 启动恢复怎么处理了上次没走完的搬移。
enum DownloadRootMoveRecoveryOutcome {
  /// 新下载根已提交：补完了删源。
  completed,

  /// 新下载根没提交：已落的域撤回到旧根。
  rolledBack,

  /// 库里的下载根既不是记录里的旧根也不是新根：没动任何文件。
  unrecognized,
}

/// [DownloadRootMigrator.recoverInterruptedMove] 的结果（宿主记日志）。
class DownloadRootMoveRecovery {
  const DownloadRootMoveRecovery({
    required this.outcome,
    required this.from,
    required this.to,
    required this.problems,
  });

  final DownloadRootMoveRecoveryOutcome outcome;
  final String from;
  final String to;

  /// 删不掉的旧目录 / 撤回失败的原因（空 = 干净）。
  final List<String> problems;

  @override
  String toString() =>
      'DownloadRootMoveRecovery(${outcome.name}: $from → $to'
      '${problems.isEmpty ? '' : '; ${problems.join('; ')}'})';
}
