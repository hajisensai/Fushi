/// 受管文件账本的引擎侧（第 3 批 D3，设计 §3.2「回收」）：每个宿主一个，开库后由宿主起。
///
/// 三件事，都在这一个对象里，都只经 fushi_core 的 [ManagedFileLedger] 读写账本：
///
/// - **跟随者**：排空待分类队列（[ManagedFileLedger.drainIntake]）。登记本身已在写属主行的
///   事务里由库触发器入队（`managed_file_triggers.dart`），跟随者只做「按宿主区域表分类、
///   写账本」这一步，晚一点做不会漏：队列是持久的，属主行在分类前被删掉时文件照样以
///   待删入账。表更新通知、启动、对账都会唤醒它（裸 SQL / 别的进程写的队列行下一次唤醒
///   时排空）。释放由库触发器做（属主删除 / 改值），这里不管。
/// - **回收器**：Fushi 里**唯一**删受管文件的地方。账本行进 `pending_delete` 后被唤醒，
///   按键集分页把待删从头走到尾（删不掉的行不挡后面的）。每页一个事务、先拿写锁
///   （[FushiDatabase.writeLockedTransaction]），在锁内对全部路径列做权威核对（仍被指着就
///   复活、不删）、再删文件 / 改名墓碑、删账本行，核对与删除之间别处写不进新引用；
///   文件在释放之后又被写过（同名覆盖、重新导入到同一目录）就作废这条待删（删账本行、
///   不删文件：盘上已不是被释放的那份）；删不掉（被占用 / 权限）保持待删、
///   `attempts + 1`、记原因，**不原地重试**——等下一次有新回收工作的唤醒或下次启动。
/// - **对账**（低频）：先排空队列，再按全部属主行重建引用（恢复备份后的首轮对账就是它）、
///   没引用的行置待删、核对磁盘（置 `missing` / 全部重新量 `bytes`，兜底 Fushi 之外的改动）、
///   扫「只放账本文件」的目录（[ManagedSweep]）把没登记的孤儿 / 残留墓碑交给回收器（取代
///   旧的 `gcOrphanCovers` / 附加图目录扫描）。
/// - **测量**：账本字节由改动方失效，三条路：属主行一写，库触发器清掉它引用的条目的字节
///   （`managed_file_triggers.dart`）；往受管目录里写 / 删的原语落盘结束时经
///   [ManagedContentSink] 按落点失效（不靠调用方「先落盘、再写属主行」的顺序）；回收器删掉
///   目录里的东西时在同一个事务里让罩着它的目录失效（[ManagedFileLedger.forgetReclaimed]）。
///   存储页打开时 [requestMeasure] 只补量待测的条目（BUG-5818 复审）。量不出来（判类型之后
///   被删、读不了）给 null、保留原值，不记成 0。测量不占回收 / 排空的串行锁：结果按测量令牌写回
///   （[ManagedMeasureTicket]），量的过程中内容又变了、条目被释放 / 改名，写回自动作废。
///   一批条目在同一个后台 isolate 里量（分块，停机时最多等一块）。
///
/// 目录回收先在库事务里把目录改名成墓碑（`<rel>.fushi-reclaim-<ms>`）并把账本行改记成
/// 墓碑名，事务外再递归删：大目录不在事务里删，中途崩溃账本也记着墓碑、下次接着删。
library;

import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_platform_hooks.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/storage/storage_ledger_view.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';

/// 对账扫描收什么。
enum ManagedSweepKind {
  /// 目录只放账本文件：没登记的图片文件（非递归、只认图片扩展名）是孤儿。
  images,

  /// 目录里放着账本管的目录（书的解压目录），没登记的目录**不**一定是孤儿
  /// （见 [kEngineManagedSweeps]），只收回收器自己留下的墓碑（`*.fushi-reclaim-*`：
  /// 改名后、递归删完前进程被杀，账本行又随库事务回滚丢了的那种）。
  reclaimTombstones,

  /// 有声书区域（BUG-5825 / BUG-6440）：按名字能证明是 Fushi 建的目录
  /// （[provenAudiobookUnit]：派生持久目录、书目录里同步安装的版本目录、回收墓碑），既不是
  /// 账本键、里面也没有账本键的是孤儿——导入失败没落库的、被同名覆盖作废
  /// （`abandonSuperseded`）后再没人认领的。其余的文件和目录可能是用户自己的，不收。
  /// 目录按整棵树里最新的修改时间判年龄（往子目录里慢慢写时不会被当成旧孤儿）。
  unregisteredEntries,
}

/// 对账时扫描的目录：区域 [areaId] 下的 [subdir]（空串 = 区域本身），按 [kind] 收孤儿。
final class ManagedSweep {
  /// 见字段。
  const ManagedSweep(
    this.areaId, {
    this.subdir = '',
    this.kind = ManagedSweepKind.images,
  });

  /// 区域 id（`StorageArea.id`）。
  final String areaId;

  /// 区域下的子目录（`/` 分隔）。
  final String subdir;

  /// 收什么。
  final ManagedSweepKind kind;
}

/// 引擎的对账扫描表：
///
/// - 视频封面目录顶层（各书封面）与合集封面、附加图、条目附加图三个子目录只放账本文件，
///   没登记的图片是孤儿。
/// - 书的解压目录区域只收回收墓碑，**不**把没登记的目录当孤儿：`fushi_books/` 里没人
///   引用的书目录是「孤儿书找回」（app `orphan_book_recovery.dart`）列给用户找回的数据，
///   自动删掉就毁了这项功能；它的「属主写下又删掉」靠待分类队列入账，不靠扫盘。
/// - 有声书区域只收没登记、且按名字能证明是 Fushi 建的目录（[provenAudiobookUnit]：派生持久
///   目录、同步安装的版本目录、回收墓碑；[ManagedSweepKind.unregisteredEntries]，BUG-5825）。
///   其余可能是用户自己的（老安装的 documents 根就是用户的「文档」；这个文件夹也能登记成来源），
///   任何布局都不碰（BUG-6440）。整库替换前就在的先留着（[ManagedFileKeeper.replacedLibraryAt]）。
/// - 字幕目录不扫：外挂字幕副本池里不是每一份都由路径列引用（见 `VideoStorage` 类文档）。
/// - 游戏封面目录（app 区域 `game_covers`，宿主没登记就跳过）顶层只放 `galgames.cover_path`
///   指着的 `<id>.<ext>`：换封面的写口只落新图、不删旧图（受管文件只由回收器删），落盘后
///   指针没写成的那份与存量残留由这里收。
const List<ManagedSweep> kEngineManagedSweeps = <ManagedSweep>[
  ManagedSweep('video_covers'),
  ManagedSweep('game_covers'),
  ManagedSweep('video_covers', subdir: 'collections'),
  ManagedSweep('video_covers', subdir: 'images'),
  ManagedSweep('video_covers', subdir: 'items'),
  ManagedSweep('epub_books', kind: ManagedSweepKind.reclaimTombstones),
  ManagedSweep(
    kAudiobookPersistArea,
    kind: ManagedSweepKind.unregisteredEntries,
  ),
];

/// 回收器一页的条数。
const int _kReclaimPage = 50;

/// 对账一次拿锁登记的孤儿文件数。目录要在锁里走整棵树，一次只登记一个。
const int _kSweepFilesPerLock = 50;

/// 测量一块的条数：一块在一个后台 isolate 里量完；停机（[ManagedFileKeeper.stop]）最多
/// 等一块。
const int _kMeasureChunk = 64;

/// 孤儿扫描只认的扩展名（封面 / 附加图）。
const Set<String> _kSweepExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
};

/// 游戏封面的文件主名：游戏 id（添加时刻的微秒数，16 位）。根与用户共享时只有它能证明图片
/// 是 Fushi 落的。
final RegExp _kGameCoverStem = RegExp(r'^[0-9]{16}$');

/// 一轮回收的结果。
final class ManagedReclaimReport {
  /// 删掉的（含磁盘上本来就不在的）。
  int reclaimed = 0;

  /// 核对发现仍被引用、复活的。
  int revived = 0;

  /// 删失败的。
  int failed = 0;

  /// 释放后又被写过、作废待删（不删文件）的。
  int superseded = 0;

  /// 证明不了归 Fushi、只删账本行的（不删文件，[ManagedFileLedger.mayReclaim]）。
  int disowned = 0;
}

/// 一次对账的结果。
final class ManagedReconcileReport {
  /// 引用重建。
  ManagedLedgerSyncReport sync = ManagedLedgerSyncReport();

  /// 无引用置待删的行数。
  int released = 0;

  /// 磁盘上不在的（`missing`）。
  int missing = 0;

  /// 扫目录登记的孤儿。
  int orphans = 0;

  /// 随后那一轮回收。
  ManagedReclaimReport reclaim = ManagedReclaimReport();
}

/// 对账扫描判成孤儿的一项：判定时量到的修改时刻，与照同一口径再量一次的办法。
typedef _Orphan = ({
  ManagedFileKey key,
  int modified,
  Future<int> Function() measure,
});

/// 受管文件账本的引擎侧（见库文档）。
final class ManagedFileKeeper {
  /// [areas] 缺省取本 isolate 根注册表登记的区域表；[now] 只给测试。
  ManagedFileKeeper(
    this._db, {
    ManagedAreaTable? areas,
    this.sweeps = kEngineManagedSweeps,
    this.debounce = const Duration(milliseconds: 800),
    this.reconcileEvery = const Duration(hours: 12),
    this.firstReconcileAfter = const Duration(seconds: 30),
    this.orphanMinAge = const Duration(hours: 1),
    this.lockBudget = const Duration(milliseconds: 500),
    this.replacedLibraryAt,
    int Function()? now,
  }) : _now = now ?? _wallClockMs,
       _ledger = ManagedFileLedger(
         _db,
         areas ?? rootRegistry.hostRoots.managedAreas,
         schemaVersion: kFushiDbSchemaVersion,
         now: now,
       );

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _db;
  final ManagedFileLedger _ledger;
  final int Function() _now;

  /// 对账扫描的目录。
  final List<ManagedSweep> sweeps;

  /// 表更新通知合并窗口。
  final Duration debounce;

  /// 对账间隔。
  final Duration reconcileEvery;

  /// 启动后第一次对账的延迟（不和启动抢 IO）。
  final Duration firstReconcileAfter;

  /// 回收一次持写锁的时长：超过就放锁，剩下的下一把锁接着做（至少做完一条）。目录要在锁里
  /// 走整棵树核对，一页几十个大目录不分开的话，别的进程写库会等到报 locked。
  final Duration lockBudget;

  /// 孤儿扫描只收比这更旧的文件：刚写下、库里还没指过去的新封面不算孤儿。
  final Duration orphanMinAge;

  /// 最近一次整库替换（覆盖恢复 / 回滚还原点）的时刻，替换前的那份库已不再保留时为 null。
  ///
  /// 换库只换数据库文件：替换前才入库的内容在新库里没有登记，但仍被那份保留着的旧库指着。
  /// 孤儿扫描不收这一刻之前就在盘上的条目，否则「撤销替换」「补回缺少的内容」只剩库行、
  /// 没有文件。
  final Future<DateTime?> Function()? replacedLibraryAt;

  /// 本库的账本读写口。
  ManagedFileLedger get ledger => _ledger;

  StreamSubscription<Set<TableUpdate>>? _updates;
  Timer? _debounceTimer;
  Timer? _reconcileTimer;
  bool _dirty = false;
  Future<void>? _running;
  bool _again = false;
  bool _stopped = false;

  /// 本进程里删失败过的键：只有这些待删时不唤醒回收（自己记失败的那次写会再通知一次），
  /// 有新的待删工作时连同它们一起重试；下次启动清空（设计：等下一次唤醒或下次启动）。
  final Set<ManagedFileKey> _failedThisSession = <ManagedFileKey>{};

  /// 起跟随者 / 回收器、排对账。启动时先跑一轮：上次进程退出前没排空的队列这一轮排空，
  /// 遗留的待删接着回收。
  void start() {
    if (_updates != null || _stopped) return;
    if (_ledger.areas.areas.isEmpty) {
      // 宿主没给区域表：账本什么都登记不了，对账会把全部引用当过时释放。是装配错误。
      throw StateError(
        'ManagedFileKeeper: the host registered no managed storage areas',
      );
    }
    _updates = _db
        .tableUpdates(
          TableUpdateQuery.onAllTables(<
            ResultSetImplementation<dynamic, dynamic>
          >[
            for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
              kind.ownerTable(_db),
            _db.managedFiles,
            _db.managedFileRefs,
          ]),
        )
        .listen((Set<TableUpdate> _) {
          _dirty = true;
          _schedule();
        });
    _dirty = true;
    _schedule();
    _reconcileTimer = Timer(firstReconcileAfter, _reconcileTick);
  }

  /// 停止（宿主关库前）。进行中的一轮（含测量的当前一块）跑完才返回。
  Future<void> stop() async {
    _stopped = true;
    _debounceTimer?.cancel();
    _reconcileTimer?.cancel();
    await _updates?.cancel();
    _updates = null;
    while (_running != null || _measures.isNotEmpty) {
      await Future.wait(<Future<void>>[
        if (_running case final Future<void> running) running,
        ..._measures,
      ]);
    }
  }

  void _reconcileTick() {
    if (_stopped) return;
    unawaited(
      _reconcile().whenComplete(() {
        if (!_stopped) _reconcileTimer = Timer(reconcileEvery, _reconcileTick);
      }),
    );
  }

  void _schedule() {
    if (_stopped) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(
      debounce,
      () => unawaited(_serialized(_passUnlocked)),
    );
  }

  /// 立刻跑一整轮：排空待分类队列、回收待删。宿主「立刻收拾」（一次性命令退出前）与
  /// 测试用；平时由表更新唤醒。不依赖表更新通知，所以裸 SQL 写库（drift 不通知）之后也
  /// 能补上。
  Future<void> runPass() => _serialized(_passUnlocked);

  Future<bool>? _measuring;

  /// 进行中的测量（[stop] 等它们的当前一块跑完）。
  final Set<Future<void>> _measures = <Future<void>>{};

  /// 存储页要账本字节时唤醒一轮测量：只补量待测的条目（字节为空：新登记、复活、属主行
  /// 写过之后被触发器清空的，加上里面有待测条目的目录），不把整个账本重新走盘
  /// （BUG-5818 复审）。账本字节「沿用到属主行变动为止」。
  ///
  /// 返回这一轮是否改了账本。已有一轮在跑就共用它的结果；没起（未 [start]）或已停返回
  /// false。不占回收 / 排空的串行锁（见库文档「测量」）。
  Future<bool> requestMeasure() {
    if (_updates == null || _stopped) return Future<bool>.value(false);
    return _measuring ??= () async {
      try {
        return (await _measure(unmeasuredOnly: true)).wrote;
      } finally {
        _measuring = null;
      }
    }();
  }

  /// 存储页的账本快照（[readStorageLedgerView]），测量口是本回收器的 [requestMeasure]。
  Future<StorageLedgerView> storageView() =>
      readStorageLedgerView(_ledger, requestMeasure: requestMeasure);

  /// 立刻对账一次（含随后的回收）。
  Future<ManagedReconcileReport> reconcile() => _reconcile();

  /// 同一时刻只跑一轮；跑的时候来的唤醒合并成跑完后的再一轮。
  Future<void> _serialized(Future<void> Function() body) async {
    while (_running != null) {
      _again = true;
      await _running;
    }
    final Completer<void> done = Completer<void>();
    _running = done.future;
    try {
      await body();
    } catch (e, stack) {
      engineLog.log('managedFiles.pass', e, stack);
    } finally {
      _running = null;
      done.complete();
    }
    if (_again && !_stopped) {
      _again = false;
      if (_dirty) _schedule();
    }
  }

  Future<void> _passUnlocked() async {
    _dirty = false;
    await _ledger.drainIntake();
    await _reclaimUnlocked();
  }

  /// 回收待删（见库文档）：键集分页走一遍释放时刻不晚于本轮开始的全部待删，每个键一轮只
  /// 看一次（改名的墓碑换了键，可能在游标后面再出现，用 `seen` 挡掉）。本会话删失败过的键先跳过；这一轮有新的回收工作时再连同它们一起重试一次（只剩它们时不重试：那是
  /// 自己记失败的写唤醒的，原地重试就成了忙等）。
  ///
  /// 落在另一个待删目录里面的条目不单独动（[ManagedFileLedger.insidePendingDir]），也不算新
  /// 工作（目录失败着、里面有待删时，算进去会被自己记失败的写反复唤醒）。目录先于文件只是
  /// 让里面的文件在目录有结果之后同一轮就能处理，正确性不靠这个先后。
  Future<ManagedReclaimReport> _reclaimUnlocked() async {
    final ManagedReclaimReport report = ManagedReclaimReport();
    final int horizon = _now();
    final List<ManagedFileRow> retry = <ManagedFileRow>[];
    final Set<ManagedFileKey> seen = <ManagedFileKey>{};
    bool newWork = false;
    for (final bool isDir in const <bool>[true, false]) {
      ManagedFileRow? cursor;
      while (!_stopped) {
        final List<ManagedFileRow> rows = await _ledger.pendingDeletions(
          releasedBy: horizon,
          isDir: isDir,
          after: cursor,
          limit: _kReclaimPage,
        );
        if (rows.isEmpty) break;
        cursor = rows.last;
        final Set<ManagedFileKey> inside = await _ledger.insidePendingDir(
          rows.map(_keyOf).nonNulls,
        );
        final List<ManagedFileRow> fresh = <ManagedFileRow>[];
        for (final ManagedFileRow row in rows) {
          final ManagedFileKey? key = _keyOf(row);
          if (key == null || inside.contains(key) || !seen.add(key)) continue;
          (_failedThisSession.contains(key) ? retry : fresh).add(row);
        }
        if (fresh.isEmpty) continue;
        newWork = true;
        await _reclaimPage(fresh, report, seen);
      }
    }
    if (!newWork) return report;
    for (int i = 0; i < retry.length && !_stopped; i += _kReclaimPage) {
      await _reclaimPage(
        retry.sublist(
          i,
          i + _kReclaimPage > retry.length ? retry.length : i + _kReclaimPage,
        ),
        report,
        seen,
      );
    }
    return report;
  }

  /// 一页待删，按 [lockBudget] 分成几把锁做完。
  Future<void> _reclaimPage(
    List<ManagedFileRow> rows,
    ManagedReclaimReport report,
    Set<ManagedFileKey> seen,
  ) async {
    List<ManagedFileRow> rest = rows;
    while (rest.isNotEmpty && !_stopped) {
      rest = rest.sublist(await _reclaimBatch(rest, report, seen));
    }
  }

  /// [rows] 开头的若干条待删（返回做了几条）：一个先拿写锁的事务里做权威核对、删文件 / 改名
  /// 墓碑、删账本行；墓碑里的内容在事务外递归删。新墓碑的键记进 [seen]（本轮不再看它）。
  ///
  /// 会刷新别的受管目录修改时刻的动作（删文件、改名、删掉墓碑本身）全在写锁里、核对过没有
  /// 待删目录罩着之后才做：释放时刻也在写锁里取，所以回收器自己的动作一定早于罩着它的目录
  /// 的释放，「修改时刻晚于释放时刻」只可能是别人写的。
  Future<int> _reclaimBatch(
    List<ManagedFileRow> rows,
    ManagedReclaimReport report,
    Set<ManagedFileKey> seen,
  ) async {
    int handled = 0;
    final List<({String path, ManagedFileKey tomb, ManagedFileKey key})>
    tombstones = <({String path, ManagedFileKey tomb, ManagedFileKey key})>[];
    final Set<ManagedFileKey> done = <ManagedFileKey>{};
    await _db.writeLockedTransaction(() async {
      final Stopwatch held = Stopwatch()..start();
      final Set<ManagedFileKey> referenced = await _ledger
          .referencedAnywhere(<(ManagedFileKey, bool)>[
            for (final ManagedFileRow row in rows)
              if (_keyOf(row) case final ManagedFileKey key) (key, row.isDir),
          ]);
      if (referenced.isNotEmpty) {
        await _ledger.revive(referenced);
        report.revived += referenced.length;
      }
      // 释放这些文件的提交先落盘再动文件：断电后库不会退回到还引用它们的状态。写锁已
      // 拿到，之后不会再有新的引用提交进来。
      if (rows.any((ManagedFileRow row) {
        final ManagedFileKey? key = _keyOf(row);
        return key != null && !referenced.contains(key);
      })) {
        await _db.flushCommitsToDisk();
      }
      final Set<ManagedFileKey> ours = await _ledger
          .mayReclaim(<(ManagedFileKey, bool)>[
            for (final ManagedFileRow row in rows)
              if (_keyOf(row) case final ManagedFileKey key) (key, row.isDir),
          ]);
      // 选出这一页之后、拿到写锁之前，罩着它的目录可能刚被释放。
      final Set<ManagedFileKey> inside = await _ledger.insidePendingDir(
        rows.map(_keyOf).nonNulls,
      );
      for (final ManagedFileRow row in rows) {
        if (handled > 0 && held.elapsed >= lockBudget) break;
        handled++;
        final ManagedFileKey? key = _keyOf(row);
        if (key == null || referenced.contains(key) || inside.contains(key)) {
          continue;
        }
        if (!ours.contains(key)) {
          await _ledger.abandonSuperseded(key);
          report.disowned++;
          continue;
        }
        await _reclaimOneLocked(row, key, report, tombstones, done);
      }
    });
    // 墓碑的账本键也先落盘：递归删到一半断电，下一轮仍按墓碑键接着删。
    if (tombstones.isNotEmpty) await _db.flushCommitsToDisk();
    for (final ({String path, ManagedFileKey tomb, ManagedFileKey key}) t
        in tombstones) {
      seen.add(t.tomb);
      try {
        for (final FileSystemEntity e in await Directory(
          t.path,
        ).list(followLinks: false).toList()) {
          await e.delete(recursive: true);
        }
        await _db.writeLockedTransaction(() async {
          // 罩着它的目录在改名之后被释放：墓碑留在原处，跟着目录走。
          if ((await _ledger.insidePendingDir(<ManagedFileKey>[
            t.tomb,
          ])).isNotEmpty) {
            return;
          }
          await Directory(t.path).delete(recursive: true);
          await _ledger.forgetReclaimed(t.tomb);
          await _removeEmptiedBookDir(t.tomb, t.path);
          done.add(t.key);
        });
      } on FileSystemException catch (e) {
        await _fail(t.tomb, e.toString(), report);
      }
    }
    for (final ManagedFileKey key in done) {
      _failedThisSession.remove(key);
      report.reclaimed++;
    }
    return handled;
  }

  /// 同步安装的版本目录（墓碑 [tomb]，本机 [path]）删掉后，书目录空了就收掉。不递归：里面
  /// 还有别的（别的版本、用户自己的文件）就删不掉、留着；是链接的不碰。
  Future<void> _removeEmptiedBookDir(ManagedFileKey tomb, String path) async {
    final ManagedArea? area = _ledger.areas.areaOf(tomb.root, tomb.rel);
    if (area == null || !isAudiobookRevisionDir(area, tomb)) return;
    final String parent = p.dirname(path);
    try {
      if (await FileSystemEntity.type(parent, followLinks: false) ==
          FileSystemEntityType.directory) {
        await Directory(parent).delete();
      }
    } on FileSystemException {
      // 不空：正常情况。
    }
  }

  /// 在 [_reclaimPage] 的写锁事务里处理一条（已过权威核对）。
  Future<void> _reclaimOneLocked(
    ManagedFileRow row,
    ManagedFileKey key,
    ManagedReclaimReport report,
    List<({String path, ManagedFileKey tomb, ManagedFileKey key})> tombstones,
    Set<ManagedFileKey> done,
  ) async {
    if (!await _ledger.stillReclaimable(key, row.stateSince)) return;
    final String? path = rootRegistry.tryResolve(key.stored);
    if (path == null) {
      await _fail(
        key,
        'storage root ${key.root.name} is not available',
        report,
      );
      return;
    }
    try {
      final FileSystemEntityType type = await FileSystemEntity.type(
        path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) {
        await _ledger.forgetReclaimed(key);
        done.add(key);
        return;
      }
      if (type == FileSystemEntityType.directory &&
          key.rel.contains(kManagedReclaimTombstoneMarker)) {
        // 墓碑是回收器自己改名出来的，按构造就是被释放的那份内容，不做同名覆盖判断：
        // 上一轮递归删到一半失败（目录里有文件被占用）或中途崩溃时，删掉的子项会把墓碑
        // 目录的 mtime 刷成删的那一刻，晚于 [ManagedFileLedger.retarget] 保留的释放时刻；
        // 先比 mtime 就会把它当成新内容作废，账本行连同失败记录一起丢掉、残留没人删。
        tombstones.add((path: path, tomb: key, key: key));
        return;
      }
      // 收件箱里的文件已经从用户可见位置移走。扫描中断时部分视频可能已
      // 写入又被撤销；没有成功标记的整批仍由续导流程接手，不递归删除。
      if (row.areaId == kInboxImportsArea &&
          row.isDir &&
          type == FileSystemEntityType.directory &&
          !await File(p.join(path, kInboxBatchImportedMarker)).exists()) {
        return;
      }
      // 目录看整棵树：写进更深的子目录、对已有文件原地续写都不刷新顶层目录的修改时刻。
      final int modified = type == FileSystemEntityType.directory
          ? await _newestInTree(path)
          : (await FileStat.stat(path)).modified.millisecondsSinceEpoch;
      if (modified > row.stateSince) {
        // 释放之后又被写过（同名覆盖、重新导入到同一目录）：盘上已不是被释放的那份内容，
        // 这条待删作废——删账本行、不删文件。释放时刻不改写（改写成「现在」只挡得住一轮：
        // 下一轮 mtime 就早于新时刻、照删不误）。新内容的属主行落库时经待分类队列重新
        // 登记；始终没人认领的就是未登记文件：图片区域与有声书区域由对账扫描（过了
        // [orphanMinAge]）兜底收回，书的解压目录交给孤儿书找回（见 [kEngineManagedSweeps]）。
        await _ledger.abandonSuperseded(key);
        report.superseded++;
        return;
      }
      if (type == FileSystemEntityType.directory) {
        final String tombRel =
            '${key.rel}$kManagedReclaimTombstoneMarker${_now()}';
        final String tombPath = rootRegistry.resolve(
          RootedPath(key.root, tombRel),
        );
        await Directory(path).rename(tombPath);
        await _ledger.retarget(key, tombRel);
        tombstones.add((
          path: tombPath,
          tomb: ManagedFileKey(key.root, tombRel),
          key: key,
        ));
        return;
      }
      await _releaseImageCache(File(path));
      await File(path).delete();
      await _ledger.forgetReclaimed(key);
      done.add(key);
    } on FileSystemException catch (e) {
      await _fail(key, e.toString(), report);
    }
  }

  Future<void> _fail(
    ManagedFileKey key,
    String error,
    ManagedReclaimReport report,
  ) async {
    _failedThisSession.add(key);
    report.failed++;
    await _ledger.recordReclaimFailure(key, error);
    engineLog.log('managedFiles.reclaim', '$key: $error');
  }

  static Future<void> _releaseImageCache(File file) async {
    try {
      await releaseImageCacheBeforeDelete(file);
    } catch (_) {
      // 只是释放句柄的提示：纯存储测试 / 无图片缓存的宿主没有它，不挡删除。
    }
  }

  /// 对账：登记与释放、全量核对测量、孤儿扫描与回收。前后两段在串行锁里，中间的测量
  /// 不占锁（见库文档「测量」）。
  Future<ManagedReconcileReport> _reconcile() async {
    final ManagedReconcileReport report = ManagedReconcileReport();
    await _serialized(() async {
      await _ledger.drainIntake();
      report.sync = await _ledger.syncAll();
      report.released = await _ledger.releaseUnreferenced();
    });
    if (_stopped) return report;
    final ({bool wrote, int missing, bool stopped}) verified = await _measure(
      unmeasuredOnly: false,
    );
    report.missing = verified.missing;
    if (verified.stopped || _stopped) return report;
    await _serialized(() async {
      report.orphans = await _sweepOrphans();
      report.reclaim = await _reclaimUnlocked();
    });
    return report;
  }

  /// 一轮核对测量（[unmeasuredOnly] 见 [ManagedFileLedger.checkoutForMeasure]）：在不在
  /// 盘上（置 `live` / `missing`），在盘上的量整树字节（文件取长度，目录走一遍树），一块
  /// 条目在一个后台 isolate 里量完。按测量令牌写回，结果和账本相同的不写、不触发表更新。
  Future<({bool wrote, int missing, bool stopped})> _measure({
    required bool unmeasuredOnly,
  }) {
    final Future<({bool wrote, int missing, bool stopped})> run =
        _measureUntracked(unmeasuredOnly: unmeasuredOnly);
    final Future<void> tracked = run.then<void>((_) {});
    _measures.add(tracked);
    return run.whenComplete(() => _measures.remove(tracked));
  }

  Future<({bool wrote, int missing, bool stopped})> _measureUntracked({
    required bool unmeasuredOnly,
  }) async {
    bool wrote = false;
    int missing = 0;
    try {
      final List<ManagedMeasureTicket> tickets = await _ledger
          .checkoutForMeasure(unmeasuredOnly: unmeasuredOnly);
      for (int i = 0; i < tickets.length; i += _kMeasureChunk) {
        if (_stopped) return (wrote: wrote, missing: missing, stopped: true);
        final List<ManagedMeasureTicket> chunk = tickets.sublist(
          i,
          i + _kMeasureChunk > tickets.length
              ? tickets.length
              : i + _kMeasureChunk,
        );
        final List<ManagedMeasureTicket> absent = <ManagedMeasureTicket>[];
        final List<(ManagedMeasureTicket, String)> sized =
            <(ManagedMeasureTicket, String)>[];
        final List<ManagedMeasureTicket> unsized = <ManagedMeasureTicket>[];
        for (final ManagedMeasureTicket ticket in chunk) {
          final String? path = rootRegistry.tryResolve(ticket.key.stored);
          if (path == null) continue;
          switch (await FileSystemEntity.type(path, followLinks: false)) {
            case FileSystemEntityType.notFound:
              absent.add(ticket);
            case FileSystemEntityType.file || FileSystemEntityType.directory:
              sized.add((ticket, path));
            default:
              // 符号链接等：在盘上，但不量（不跟随链接）。
              unsized.add(ticket);
          }
        }
        // null = 这次没量出来（判类型之后被删 / 挪走、树里有读不了的项）：原样交给
        // recordMeasured，保留原值，不记成 0 字节。
        final List<int?> bytes = await measureTreesBytes(<String>[
          for (final (ManagedMeasureTicket _, String path) in sized) path,
        ]);
        if (_stopped) return (wrote: wrote, missing: missing, stopped: true);
        missing += absent.length;
        for (final ManagedMeasureTicket ticket in absent) {
          wrote |= await _ledger.recordMeasured(
            ticket,
            present: false,
            bytes: null,
          );
        }
        for (final ManagedMeasureTicket ticket in unsized) {
          wrote |= await _ledger.recordMeasured(
            ticket,
            present: true,
            bytes: null,
          );
        }
        for (int j = 0; j < sized.length; j++) {
          wrote |= await _ledger.recordMeasured(
            sized[j].$1,
            present: true,
            bytes: bytes[j],
          );
        }
      }
    } catch (e, stack) {
      engineLog.log('managedFiles.measure', e, stack);
    }
    return (wrote: wrote, missing: missing, stopped: false);
  }

  Future<int> _sweepOrphans() async {
    int adopted = 0;
    final int cutoff = _now() - orphanMinAge.inMilliseconds;
    final int heldUntil =
        (await replacedLibraryAt?.call())?.millisecondsSinceEpoch ?? -1;
    // 不收的：比孤儿最小年龄新的，与整库替换之前就在盘上的（见 [replacedLibraryAt]）。
    bool keeps(int modifiedMs) =>
        modifiedMs > cutoff || modifiedMs <= heldUntil;
    for (final ManagedSweep sweep in sweeps) {
      final ManagedArea? area = _ledger.areas.byId[sweep.areaId];
      if (area == null) continue;
      final String baseRel = sweep.subdir.isEmpty
          ? area.relativePath
          : '${area.relativePath}/${sweep.subdir}';
      final String? dirPath = rootRegistry.tryResolve(
        RootedPath(area.root, baseRel),
      );
      if (dirPath == null) continue;
      final Directory dir = Directory(dirPath);
      if (!await dir.exists()) continue;
      // 根有作用域 = 与用户共享的目录（桌面老安装的 documents 根就是用户自己的「文档」）：
      // 区域目录可能是用户自己的同名文件夹，图片只收名字能证明是 Fushi 落的。
      final bool shared = rootRegistry.hostRoots.scopeOf(area.root) != null;
      final Set<String> known = await _ledger.knownRels(area.root, '$baseRel/');
      // 账本键本身与罩着它的各级目录：里面有在册文件的目录不是孤儿。
      final Set<String> claimed = <String>{
        for (final String rel in known) ...<String>[
          rel,
          for (
            int i = rel.indexOf('/', baseRel.length + 1);
            i >= 0;
            i = rel.indexOf('/', i + 1)
          )
            rel.substring(0, i),
        ],
      };
      final List<_Orphan> orphanFiles = <_Orphan>[];
      final List<_Orphan> orphanDirs = <_Orphan>[];
      // 判孤儿用的修改时刻一起带走：登记时在写锁里照同一个量法再量一次，变了就不收。
      Future<void> judge(
        List<_Orphan> into,
        String rel,
        Future<int> Function() measure,
        bool Function(int modifiedMs) keep,
      ) async {
        final int modified = await measure();
        if (keep(modified)) return;
        into.add((
          key: ManagedFileKey(area.root, rel),
          modified: modified,
          measure: measure,
        ));
      }

      try {
        await for (final FileSystemEntity e in dir.list(followLinks: false)) {
          final String name = p.basename(e.path);
          final String rel = '$baseRel/$name';
          switch (sweep.kind) {
            case ManagedSweepKind.images:
              if (e is! File) continue;
              final String lower = name.toLowerCase();
              if (!_kSweepExtensions.contains(p.extension(lower)) ||
                  lower.contains('.tmp.') ||
                  lower.contains('.fushi-scrape-cleanup') ||
                  (shared &&
                      !_kGameCoverStem.hasMatch(
                        p.basenameWithoutExtension(name),
                      )) ||
                  known.contains(rel)) {
                continue;
              }
              await judge(orphanFiles, rel, () => _modifiedMs(e), keeps);
            case ManagedSweepKind.reclaimTombstones:
              if (e is! Directory ||
                  !name.contains(kManagedReclaimTombstoneMarker) ||
                  known.contains(rel)) {
                continue;
              }
              await judge(
                orphanDirs,
                rel,
                () => _modifiedMs(e),
                (int modifiedMs) => modifiedMs > cutoff,
              );
            case ManagedSweepKind.unregisteredEntries:
              if (e is! Directory || known.contains(rel)) continue;
              // 自己能证明的收自己；不能的只往里看一层版本目录。
              final List<(Directory, String)> candidates =
                  provenAudiobookUnit(area, ManagedFileKey(area.root, rel)) !=
                      null
                  ? <(Directory, String)>[(e, rel)]
                  : await _revisionDirsIn(area, e, rel);
              for (final (Directory dir, String dirRel) in candidates) {
                if (claimed.contains(dirRel)) continue;
                await judge(
                  orphanDirs,
                  dirRel,
                  () => _newestModifiedMs(dir),
                  keeps,
                );
              }
          }
        }
      } on FileSystemException catch (e) {
        engineLog.log('managedFiles.sweep', e);
        continue;
      }
      for (final (List<_Orphan> orphans, bool isDir) in <(List<_Orphan>, bool)>[
        (orphanFiles, false),
        (orphanDirs, true),
      ]) {
        if (orphans.isEmpty) continue;
        final Map<ManagedFileKey, _Orphan> judged = <ManagedFileKey, _Orphan>{
          for (final _Orphan orphan in orphans) orphan.key: orphan,
        };
        // 登记时在写锁里重新量盘面：分开拿锁，别的进程写库不用等整个区域量完。
        for (final List<ManagedFileKey> chunk in judged.keys.slices(
          isDir ? 1 : _kSweepFilesPerLock,
        )) {
          if (_stopped) return adopted;
          adopted += await _ledger.adoptOrphans(
            chunk.map((ManagedFileKey key) => (key, area.id)),
            isDir: isDir,
            unchanged: (ManagedFileKey key) async {
              final _Orphan orphan = judged[key]!;
              return await orphan.measure() == orphan.modified;
            },
          );
        }
      }
    }
    return adopted;
  }

  static Future<int> _modifiedMs(FileSystemEntity e) async =>
      (await e.stat()).modified.millisecondsSinceEpoch;

  /// 书目录 [bookDir]（区域根下的 [bookRel]）里同步安装的版本目录。列不了的目录（用户自己的、
  /// 没权限的）当没有，不连累别的目录。
  static Future<List<(Directory, String)>> _revisionDirsIn(
    ManagedArea area,
    Directory bookDir,
    String bookRel,
  ) async {
    final List<(Directory, String)> out = <(Directory, String)>[];
    try {
      await for (final FileSystemEntity e in bookDir.list(followLinks: false)) {
        final String rel = '$bookRel/${p.basename(e.path)}';
        if (e is Directory &&
            isAudiobookRevisionDir(area, ManagedFileKey(area.root, rel))) {
          out.add((e, rel));
        }
      }
    } on FileSystemException catch (e) {
      engineLog.log('managedFiles.sweep', e);
    }
    return out;
  }

  /// [dir] 整棵树里最新的修改时间（[newestModifiedInTreeSync]）。有子项读不到就返回「现在」：
  /// 看不到的子项可能正是刚写的，按已看到的算会把目录判得比实际更旧、当成孤儿收走；当作
  /// 刚写过，这一轮不收、下一轮再看。
  Future<int> _newestModifiedMs(Directory dir) async {
    try {
      return await _newestInTree(dir.path);
    } on FileSystemException {
      return _now();
    }
  }

  static Future<int> _newestInTree(String path) => runIsolateWithRoots(
    () => newestModifiedInTreeSync(path),
    debugName: 'newest-in-tree',
  );

  static ManagedFileKey? _keyOf(ManagedFileRow row) {
    for (final StorageRootId root in StorageRootId.values) {
      if (root.name == row.rootId) return ManagedFileKey(root, row.relPath);
    }
    return null;
  }
}

/// [root] 这棵树（目录自身与全部子项，毫秒）里最新的修改时刻；有子项读不到就抛
/// [FileSystemException]，由调用方决定怎么算。同步 IO，放后台 isolate 跑。
///
/// 回收器改名出来的墓碑不算：里面在事务外递归删，修改时刻会被删除动作刷新，那不是新内容
/// （[root] 自己是墓碑时照量）。符号链接不跟、本身也不量：新建链接会刷新所在目录。
int newestModifiedInTreeSync(String root) {
  int modifiedOf(String path) {
    final FileStat stat = FileStat.statSync(path);
    if (stat.type == FileSystemEntityType.notFound) {
      throw FileSystemException('cannot stat while checking the tree', path);
    }
    return stat.modified.millisecondsSinceEpoch;
  }

  int newest = modifiedOf(root);
  for (final FileSystemEntity e in listTreeSync(root)) {
    if (e is Link ||
        p
            .relative(e.path, from: root)
            .contains(kManagedReclaimTombstoneMarker)) {
      continue;
    }
    final int at = modifiedOf(e.path);
    if (at > newest) newest = at;
  }
  return newest;
}

/// 把受管区域里一个**没登记**的本机路径交给回收器删（[ManagedFileLedger.discard]）：导入
/// 失败留下的持久目录、用户丢弃的孤儿书目录。受管区域里的删除只有 [ManagedFileKeeper] 一家
/// （BUG-5825），调用方不直接递归删。按本 isolate 的根注册表换成逻辑路径、按宿主的受管区域
/// 表判区域；返回 false = [path] 不在账本会登记的区域里（不归账本，调用方自行处置）。
/// 只按宿主根换算、不看来源：受管区域的文件夹登记成来源后，同一个文件的写法变成
/// `fushi-src:`，但它仍在受管区域里，不能落到「调用方自行删」。
///
/// 交回的是调用这一刻盘上的内容：等库的写锁期间又写进来的（同一路径重新导入、库行还没
/// 提交）不在内，拿到锁后逐个文件比对，多了或变了就不登记。只是少了东西不算：那是回收器在
/// 锁里收走了里面先释放的条目。调用方已经拿着写锁时（换版的写库事务）没有这段等待，不走树：
/// 走两遍大目录会让锁多占几秒。
Future<bool> discardIntoManagedReclaim(
  FushiDatabase db,
  String path, {
  required bool isDir,
}) async {
  final Map<String, (int, int)>? before = db.holdsWriteLock
      ? null
      : await _contentOf(path, isDir: isDir);
  return ManagedFileLedger(
    db,
    rootRegistry.hostRoots.managedAreas,
    schemaVersion: kFushiDbSchemaVersion,
  ).discard(
    buildStoredPathMapper(
      rootRegistry.hostRoots,
      DatabaseDefinedRoots.none,
    ).classify(path),
    isDir: isDir,
    unchanged: () async {
      if (before == null) return true;
      final Map<String, (int, int)> now = await _contentOf(path, isDir: isDir);
      return now.entries.every(
        (MapEntry<String, (int, int)> e) => before[e.key] == e.value,
      );
    },
  );
}

/// [path] 里的全部文件：路径 → 修改时刻（微秒）与大小。回收器改名出来的墓碑里的不算（同一份
/// 内容换了路径，不是新写的）。
Future<Map<String, (int, int)>> _contentOf(
  String path, {
  required bool isDir,
}) async {
  if (!isDir) {
    final FileStat stat = await FileStat.stat(path);
    return <String, (int, int)>{
      if (stat.type != FileSystemEntityType.notFound)
        path: (stat.modified.microsecondsSinceEpoch, stat.size),
    };
  }
  return <String, (int, int)>{
    for (final StorageFileEntry file in await measureTreeFiles(path))
      if (!p
          .relative(file.path, from: path)
          .contains(kManagedReclaimTombstoneMarker))
        file.path: (file.modified.microsecondsSinceEpoch, file.bytes),
  };
}
