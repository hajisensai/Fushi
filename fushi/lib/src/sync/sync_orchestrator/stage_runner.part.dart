part of '../sync_orchestrator.dart';

/// 阶段执行器（架构重构 B6）：一轮同步「跑哪些阶段、按什么顺序」由 [SyncPlan] 给出，
/// 这里只负责**怎么跑一个阶段**——检查点、错误边界、计时、阶段产物的传递。
///
/// 全量 sweep、合集轻量同步、单类资产的显式上传 / 下载是同一个执行器跑三份不同的计划，
/// 不再各写一段「先解析根、再按通道分叉」的顺序代码。

/// 一个阶段抛错之后整份计划怎么办。
enum SyncStageFailurePolicy {
  /// 记进报告、接着跑后面的阶段（全量 sweep、合集轻量同步）：各维度互相独立，一个维度
  /// 失败不该让其余维度整轮到不了。会让整轮都跑不下去的错误（取消、通道级鉴权失败，
  /// 判据 [syncErrorAbortsRound]）与基础设施阶段的失败照样抛出。
  recordAndContinue,

  /// 原样抛给调用方（显式的单项动作：失败就是这次动作的结果）。
  propagate,
}

/// 一个阶段这一轮的结局。执行器在阶段结束时算出来、记进 [SyncStageRunner.outcomes]，
/// 不靠「错误是在哪一层被接住的」去猜。
enum SyncStageOutcome {
  /// 跑到了自己的结尾，没有任何条目失败。
  completed,

  /// 跑到了自己的结尾，但途中有条目 / 子维度失败（已逐条记进报告）。
  partial,

  /// 没跑到结尾：阶段体抛了异常（已记进报告，后面的阶段照跑）。
  aborted,
}

/// 阶段产物的类型化键：把登记表里的 [SyncProduct] 绑定到它在 app 侧的值类型。
final class SyncProductKey<T extends Object> {
  const SyncProductKey._(this.product);

  final SyncProduct product;
}

const SyncProductKey<String> _kSyncRootProduct = SyncProductKey<String>._(
  SyncProduct.syncRoot,
);
const SyncProductKey<RemoteListingSnapshot> _kRemoteListingProduct =
    SyncProductKey<RemoteListingSnapshot>._(SyncProduct.remoteListing);
const SyncProductKey<_CloudTombstoneFindings> _kCloudTombstoneProduct =
    SyncProductKey<_CloudTombstoneFindings>._(SyncProduct.cloudTombstoneScan);
const SyncProductKey<BookFolderListingObservations>
_kBookFolderListingsProduct = SyncProductKey<BookFolderListingObservations>._(
  SyncProduct.bookFolderListings,
);
const SyncProductKey<_HostVideoListSnapshot> _kHostVideoListProduct =
    SyncProductKey<_HostVideoListSnapshot>._(SyncProduct.hostVideoList);

/// 每个 [SyncProduct] 恰好一个键（穷尽 `switch`：登记表加一种产物，这里不表态就编不过）。
SyncProductKey<Object> _productKeyOf(SyncProduct product) => switch (product) {
  SyncProduct.syncRoot => _kSyncRootProduct,
  SyncProduct.remoteListing => _kRemoteListingProduct,
  SyncProduct.cloudTombstoneScan => _kCloudTombstoneProduct,
  SyncProduct.bookFolderListings => _kBookFolderListingsProduct,
  SyncProduct.hostVideoList => _kHostVideoListProduct,
};

/// 书阶段之前读到的云端删除墓碑，以及据此否决推送的书键。
final class _CloudTombstoneFindings {
  const _CloudTombstoneFindings(this.scan, this.vetoedBookKeys);

  final CloudDeletionTombstoneScan scan;
  final Set<String> vetoedBookKeys;
}

/// 一个阶段的实现：出错时记进报告用的标签、计时归到哪个键、开工时公布的阶段名，以及函数体。
final class _SyncStageSpec {
  const _SyncStageSpec({
    required this.label,
    required this.timing,
    required this.body,
    this.phase,
    this.abortBlocksCooldown = true,
  });

  /// 阶段自己没接住的错误记进 [SyncRunReport] 时用的维度标签。
  final String label;

  /// [SyncRunReport.phaseMs] 的键（相邻的几个阶段可以共用一个键，耗时累加）。
  final String timing;

  /// 全量 sweep 里开工前公布的阶段名。null = 不由执行器公布（阶段自己在真要碰远端时
  /// 公布，或沿用上一个阶段的名字）。
  final SyncPhase? phase;

  /// 这个阶段没跑完（[SyncStageOutcome.aborted]）时，全量 sweep 是否不写冷却戳、让下次
  /// 打开 app 整轮重试。默认是：没跑完的数据维度要尽快补上。尽力而为的中转 / 清理阶段
  /// （它的失败不代表用户数据没同步，且自己另有重试时机）标 false。
  final bool abortBlocksCooldown;

  final Future<void> Function(_StageRun stage) body;
}

/// 一个阶段运行时能碰到的东西：报告、方向、计时，以及**它在登记表里声明过的**产物。
final class _StageRun {
  _StageRun._(this._runner, this._id);

  final SyncStageRunner _runner;
  final SyncStageId _id;

  SyncRunReport get report => _runner.report;

  SyncAssetDirection get direction => _runner.direction;

  /// 本次执行开始以来的毫秒数。
  int get elapsedMs => _runner._clock.elapsedMilliseconds;

  /// 把「上一个计时点到此刻」记到 [key] 名下（阶段内部要再分段时用）。
  void mark(String key) => _runner._mark(key);

  /// 读一个产物；产出它的阶段没进计划（或这一轮没产出）时为 null。只能读本阶段在
  /// [SyncStageId.requires] / [SyncStageId.uses] 里声明过的。
  T? get<T extends Object>(SyncProductKey<T> key) {
    if (!_id.requires.contains(key.product) &&
        !_id.uses.contains(key.product)) {
      throw StateError(
        'stage ${_id.name} reads ${key.product.name} without declaring it',
      );
    }
    return _runner._products[key.product] as T?;
  }

  /// 读一个必有的产物（[SyncStageId.requires]）。
  T require<T extends Object>(SyncProductKey<T> key) {
    final T? value = get(key);
    if (value == null) {
      throw StateError(
        'stage ${_id.name} requires ${key.product.name}, which no earlier '
        'stage produced',
      );
    }
    return value;
  }

  /// 交出一个产物。只能交本阶段在 [SyncStageId.produces] 里声明过的。
  void put<T extends Object>(SyncProductKey<T> key, T value) {
    if (!_id.produces.contains(key.product) ||
        !identical(_productKeyOf(key.product), key)) {
      throw StateError(
        'stage ${_id.name} produces ${key.product.name} without declaring it',
      );
    }
    _runner._products[key.product] = value;
  }
}

/// 按 [SyncPlan] 的顺序跑阶段。
final class SyncStageRunner {
  SyncStageRunner._(
    this._orchestrator, {
    required this.report,
    required this.failurePolicy,
    this.direction = SyncAssetDirection.both,
    this.announcePhases = false,
  });

  final SyncOrchestrator _orchestrator;

  final SyncRunReport report;

  /// 资产类阶段的方向（全量 sweep 恒为双向）。
  final SyncAssetDirection direction;

  final SyncStageFailurePolicy failurePolicy;

  /// 是否在阶段开工前公布 [_SyncStageSpec.phase]（只有全量 sweep 公布：轻量路径没有
  /// 进度界面，显式动作的阶段自己报条目进度）。
  final bool announcePhases;

  final Stopwatch _clock = Stopwatch()..start();
  final Map<SyncProduct, Object> _products = <SyncProduct, Object>{};
  int _lastMarkMs = 0;

  int get elapsedMs => _clock.elapsedMilliseconds;

  /// 每个已执行阶段的结局（按执行顺序）。
  Map<SyncStageId, SyncStageOutcome> get outcomes =>
      Map<SyncStageId, SyncStageOutcome>.unmodifiable(_outcomes);
  final Map<SyncStageId, SyncStageOutcome> _outcomes =
      <SyncStageId, SyncStageOutcome>{};

  /// 全量 sweep 这一轮该不该压住冷却戳：有声明了 [_SyncStageSpec.abortBlocksCooldown] 的
  /// 阶段没跑完。条目级失败（[SyncStageOutcome.partial]）不压——一本坏书不该让每次打开
  /// app 都整轮重跑；它已在报告里，下一轮 sweep 照常重试那一条。
  bool get cooldownBlocked => _cooldownBlocked;
  bool _cooldownBlocked = false;

  // XVEF3huDTF：分阶段计时。每次把「上一个计时点到此刻」记到 [key] 名下。
  void _mark(String key) {
    final int now = _clock.elapsedMilliseconds;
    report.phaseMs[key] = (report.phaseMs[key] ?? 0) + now - _lastMarkMs;
    _lastMarkMs = now;
  }

  /// 依次执行 [plan] 的阶段。
  ///
  /// 每个阶段开工前过一次检查点（上一阶段已完整落地、下一阶段还没开始，是安全的取消点）。
  ///
  /// **错误边界只有这一层**。阶段体里的 `catch` 只做一件事：把一个条目（或一个明说
  /// 尽力而为的子步骤）的失败经 [_noteDimensionError] 记进报告、接着处理下一个；整个
  /// 阶段做不下去（绑定不上 host、整批读不到、清单读不出来…）时阶段体**直接抛**，不自己
  /// 接住再 `return`——「这个维度这一轮没同步」是 [SyncStageOutcome.aborted] 还是
  /// [SyncStageOutcome.partial]，不能由某个 `try` 恰好包到哪一行决定
  /// （fushi_lints 规则 `fushi_sync_stage_error_boundary` 钉住：被接住的失败从位点正常
  /// 离开的每条控制流路径，要么在逐条目迭代里且先经 [_noteDimensionError]，要么不存在。
  /// 位点 = `catch` 子句与 `dart:async` 的失败出口回调（按形参元素认）；锁闭包 / 局部
  /// 函数不改变层级；违反的位点只能登记进它的账本）。
  /// 整轮怎么办在这里裁决：
  /// - [Error]（断言 / 状态 / 类型错误 = 程序写错了）一律原样抛出，不进报告；
  /// - 会中止整轮的异常（取消、通道级鉴权失败、对端离线，判据 [syncErrorAbortsRound]）
  ///   由 [_noteDimensionError] 抛出；
  /// - 产物被计划里别的阶段**必须拿到**（[SyncStageFlow.requires]）的阶段失败 = 后面的
  ///   阶段没法跑，直接抛出（同步根）；产物只是「拿得到就用」（[SyncStageFlow.uses]：整树
  ///   列举、书阶段之前的墓碑预读）的阶段失败只是这一轮没有那份产物，消费方照各自的退路
  ///   跑——这条区别从阶段声明的数据流里读，不由阶段体自己接异常来表达；
  /// - 其余按 [failurePolicy]，并把阶段结局记成 [SyncStageOutcome.aborted]。
  Future<void> execute(SyncPlan plan) async {
    for (final SyncPlannedStage planned in plan.stages) {
      final SyncStageId id = planned.stage;
      final _SyncStageSpec spec = _orchestrator._stageSpec(id);
      _orchestrator._checkpoint();
      final SyncPhase? phase = spec.phase;
      if (announcePhases && phase != null) {
        _orchestrator._emitPhaseStart(phase);
      }
      final int failuresBefore = report.errors.length;
      SyncStageOutcome outcome;
      try {
        await spec.body(_StageRun._(this, id));
        outcome = report.errors.length > failuresBefore
            ? SyncStageOutcome.partial
            : SyncStageOutcome.completed;
      } on Exception catch (e) {
        final bool downstreamRequiresIt = plan.stages.any(
          (SyncPlannedStage other) =>
              other.stage.requires.any(id.produces.contains),
        );
        if (downstreamRequiresIt ||
            failurePolicy == SyncStageFailurePolicy.propagate) {
          rethrow;
        }
        _noteDimensionError(report, spec.label, e);
        outcome = SyncStageOutcome.aborted;
        if (spec.abortBlocksCooldown) _cooldownBlocked = true;
      }
      _outcomes[id] = outcome;
      _mark(spec.timing);
    }
  }
}

extension _SyncOrchestratorStages on SyncOrchestrator {
  /// 这条通道的互联 host。只有 [SyncChannelSemantics.liveHost] 的计划里才有 live 阶段，
  /// 文件箱通道走到这里是登记表写错了。
  InterconnectSyncBackend get _liveHost => switch (_channel) {
    LiveHostChannel(:final InterconnectSyncBackend host) => host,
    FileStoreChannel() => throw StateError(
      'a live-host stage was planned on a file-store channel',
    ),
  };

  /// 这条通道的文件箱后端。只有 [SyncChannelSemantics.fileStore] 的计划里才有文件箱阶段
  /// （书文件夹 / 三件套 / 书内容补传），互联通道走到这里是登记表写错了。
  SyncBackend get _fileStore => switch (_channel) {
    FileStoreChannel(:final SyncBackend store) => store,
    LiveHostChannel() => throw StateError(
      'a file-store stage was planned on a live-host channel',
    ),
  };

  /// 每个 [SyncStageId] 的实现（穷尽 `switch`：登记表加一个阶段，这里不给实现就编不过）。
  _SyncStageSpec _stageSpec(SyncStageId id) => switch (id) {
    SyncStageId.remoteRoot => _SyncStageSpec(
      label: 'resolve sync root',
      timing: 'resolve+listing',
      phase: SyncPhase.remoteListing,
      body: (_StageRun s) async =>
          s.put(_kSyncRootProduct, await switch (_channel) {
            FileStoreChannel(:final SyncBackend store) => refreshSyncRoot(
              store,
              SyncRepository(_db),
            ),
            LiveHostChannel() => _backend.findOrCreateRootFolder(),
          }),
    ),
    // ── 增量同步（TODO-2656）：把 O(书数) 次列举压成一次 ──────────────────
    //
    // 唯一的改动是「远端那批文件名怎么拿到」：能一次拿全就一次拿全，拿不到就照旧
    // 逐本问。每本书之后走的判定逻辑一字未改，也没有任何「快照说没变所以跳过」的
    // 中间结论——跳过是单边不安全的操作，一旦所依赖的结论与远端实情不符，漏掉的
    // 那次对端更新会被本地 LWW 覆盖掉，那是丢数据而不是慢。
    SyncStageId.remoteListing => _SyncStageSpec(
      label: 'list sync root',
      timing: 'resolve+listing',
      body: (_StageRun s) async {
        final SyncRemote backend = _backend;
        if (backend is! RemoteListingCapable) return;
        final RemoteListingSnapshot? listing =
            await (backend as RemoteListingCapable).snapshotListing(
              s.require(_kSyncRootProduct),
            );
        if (listing != null) s.put(_kRemoteListingProduct, listing);
      },
    ),
    // BUG-619 re-report / TODO-1340: sweep any per-book metadata/cover files
    // that spilled directly into the sync root (from the old empty-title
    // `ensureBookFolder('')` collapse, before TODO-1329 blocked it at the
    // source). Runs before the per-book sweep so a spilled `progress_*` in the
    // root can't be mistaken for a book's remote state.
    SyncStageId.rootSpillPrune => _SyncStageSpec(
      label: 'prune root spill',
      timing: 'pruneRootSpill',
      body: (_StageRun s) =>
          pruneRootSpill(s.require(_kSyncRootProduct), s.report),
    ),
    // 云通道：书阶段之前先读一遍远端删除墓碑（反馈 R8duEiqRuy）。书阶段对每本本地书
    // 都 `ensureBookFolder` + 补传内容，云盘上被「从远端删除」/「从所有设备删除」删掉
    // 的书文件夹会被持有旧副本的设备原样建回去——删除意图在下一轮同步就蒸发。读到的
    // 结果在墓碑阶段直接复用做消费，不重复读。读失败时本阶段没跑完（执行器记进报告、
    // 压住冷却戳），产物是「拿得到就用」的：本轮不做否决，墓碑阶段再完整跑一遍。互联
    // 通道的等价把关在 [_syncBooksContentLive]。
    SyncStageId.cloudTombstoneScan => _SyncStageSpec(
      label: 'deletion tombstones sync',
      timing: 'cloudTombstoneScan',
      body: (_StageRun s) async {
        final CloudDeletionTombstoneScan scan =
            await _scanCloudDeletionTombstones(s.report);
        s.put(
          _kCloudTombstoneProduct,
          _CloudTombstoneFindings(
            scan,
            await _cloudPushVetoedBookKeys(scan.remote),
          ),
        );
      },
    ),
    SyncStageId.serviceConfigLive => _SyncStageSpec(
      label: 'service config live sync',
      timing: 'serviceConfig+booksContentLive',
      body: (_StageRun s) => _syncServiceConfigLive(s.report, _liveHost),
    ),
    SyncStageId.sourceShareLive => _SyncStageSpec(
      label: 'source share live sync',
      timing: 'serviceConfig+booksContentLive',
      body: (_StageRun s) => _syncSourceShareLive(s.report, _liveHost),
    ),
    SyncStageId.bookRecoveryLive => _SyncStageSpec(
      label: 'recover books from peer',
      timing: 'serviceConfig+booksContentLive',
      body: (_StageRun s) => _recoverMissingLiveBooks(s.report, _liveHost),
    ),
    // 墓碑没读全（或没读出来）时不补书：分不清「云端这本是别的设备删掉的」还是「本机丢了」。
    SyncStageId.bookRecoveryCloud => _SyncStageSpec(
      label: 'recover books from cloud',
      timing: 'cloudTombstoneScan',
      body: (_StageRun s) async {
        final _CloudTombstoneFindings? tombstones = s.get(
          _kCloudTombstoneProduct,
        );
        if (tombstones == null || !tombstones.scan.complete) return;
        await _recoverMissingCloudBooks(
          s.report,
          root: s.require(_kSyncRootProduct),
          listing: s.get(_kRemoteListingProduct),
          vetoedBookKeys: tombstones.vetoedBookKeys,
        );
      },
    ),
    // 互联内容（EPUB / 漫画包）走 live 端点，书籍或漫画任一开关开时执行，进去后按格式
    // 各看各的开关。
    SyncStageId.bookContentLive => _SyncStageSpec(
      label: 'live push books',
      timing: 'serviceConfig+booksContentLive',
      body: (_StageRun s) => _syncBooksContentLive(s.report, _liveHost),
    ),
    SyncStageId.bookProgressLive => _SyncStageSpec(
      label: 'live book progress',
      timing: 'bookProgressLive',
      phase: SyncPhase.readingData,
      body: (_StageRun s) => _syncBookProgressLive(s.report, _liveHost),
    ),
    // 章节式互联漫画的章级进度（书级位置对它们不带章身份，书进度阶段已排除）。
    SyncStageId.mangaChapterProgressLive => _SyncStageSpec(
      label: 'live manga chapter progress',
      timing: 'bookProgressLive',
      body: (_StageRun s) => _syncMangaChapterProgressLive(s.report, _liveHost),
    ),
    SyncStageId.fileBoxBooks => _SyncStageSpec(
      label: 'books',
      timing: 'readingData',
      body: _runFileBoxBooks,
    ),
    SyncStageId.dictionariesLive => _SyncStageSpec(
      label: 'dictionaries',
      timing: 'dictionaries',
      body: (_StageRun s) =>
          _syncDictionariesLive(s.report, _liveHost, s.direction),
    ),
    SyncStageId.dictionariesCloud => _SyncStageSpec(
      label: 'dictionaries',
      timing: 'dictionaries',
      body: (_StageRun s) => _syncDictionariesStaged(s.report, s.direction),
    ),
    SyncStageId.localAudioLive => _SyncStageSpec(
      label: 'local audio',
      timing: 'localAudio',
      body: (_StageRun s) =>
          _syncLocalAudioLive(s.report, _liveHost, s.direction),
    ),
    SyncStageId.localAudioCloud => _SyncStageSpec(
      label: 'local audio',
      timing: 'localAudio',
      body: (_StageRun s) =>
          syncLocalAudioPackages(s.report, direction: s.direction),
    ),
    SyncStageId.fonts => _SyncStageSpec(
      label: 'fonts',
      timing: 'fonts',
      body: (_StageRun s) => syncFonts(s.report, direction: s.direction),
    ),
    SyncStageId.audiobookFilesLive => _SyncStageSpec(
      label: 'audiobooks',
      timing: 'audiobook+videoFiles',
      body: (_StageRun s) => _syncAudiobooksLive(s.report, _liveHost),
    ),
    // 书阶段对每个书文件夹的列举所见在这里复用（jHQpTfjrNB）；书阶段没进计划就逐本列。
    SyncStageId.audiobookPackagesCloud => _SyncStageSpec(
      label: 'audiobooks',
      timing: 'audiobook+videoFiles',
      body: (_StageRun s) => syncAudiobookPackages(
        s.require(_kSyncRootProduct),
        s.report,
        bookFolderNames:
            s.get(_kBookFolderListingsProduct) ??
            BookFolderListingObservations(),
      ),
    ),
    // 互联视频文件 live push（client→host）：单文件本地视频经 host 上传端点注册进 host
    // 视频库，upload-only（host→client 仍走按需流式 / 下载）。取到的 host 清单交给视频
    // 进度阶段：文件阶段没向 host 推任何东西、且清单还新时不再取第二遍（见
    // [_syncVideosLive] 的返回值约定）。
    SyncStageId.videoFilesLive => _SyncStageSpec(
      label: 'videos',
      timing: 'audiobook+videoFiles',
      body: (_StageRun s) async {
        final _HostVideoListSnapshot? hostVideos = await _syncVideosLive(
          s.report,
          _liveHost,
        );
        if (hostVideos != null) s.put(_kHostVideoListProduct, hostVideos);
      },
    ),
    // 云视频资产上传（多端库联合视图 §2.6）：云后端走 `__videos__` 伪装资产。
    SyncStageId.videoAssetsCloud => _SyncStageSpec(
      label: 'video assets sync',
      timing: 'audiobook+videoFiles',
      body: (_StageRun s) => syncVideoAssets(s.report),
    ),
    // 互联视频 + 有声书进度走 live 端点双向同步（TODO-767）。只对 host 也有的条目同步，
    // 留在各自文件上传之后：本轮刚推上去的那一项这一轮就能对上。
    SyncStageId.videoProgressLive => _SyncStageSpec(
      label: 'live video progress',
      timing: 'videoProgressLive',
      phase: SyncPhase.readingData,
      body: (_StageRun s) => _syncVideoProgressLive(
        s.report,
        _liveHost,
        hostVideos: s.get(_kHostVideoListProduct),
      ),
    ),
    SyncStageId.audiobookProgressLive => _SyncStageSpec(
      label: 'live audiobook progress',
      timing: 'audiobookProgressLive',
      body: (_StageRun s) => _syncAudiobookProgressLive(s.report, _liveHost),
    ),
    // 互联聚合（统计 + 收藏 + 浏览历史）live 双向合并（TODO-1056 phase C）。各族由各自的
    // 开关控制，裁剪在 [AggregateSyncService.syncOverClient] 内按族做。互联无 per-device
    // 快照文件、不依赖 deviceId：host 单份权威快照，client GET → 并集折叠 → 写回本地 →
    // PUT 回 host。
    SyncStageId.aggregateLive => _SyncStageSpec(
      label: 'aggregate live sync',
      timing: 'aggregate',
      phase: SyncPhase.statistics,
      body: (_StageRun s) => _syncAggregateLive(s.report, _liveHost),
    ),
    // 云后端聚合同步（TODO-1056 phase B）。deviceId 为空（测试构造 / 未配置）时跳过：
    // 聚合快照按 deviceId 命名，无 id 无法安全落每设备快照。
    SyncStageId.aggregateCloud => _SyncStageSpec(
      label: 'aggregate sync',
      timing: 'aggregate',
      body: (_StageRun s) async {
        if (deviceId.isEmpty) return;
        _emitPhaseStart(SyncPhase.statistics);
        await _syncAggregate(s.report);
      },
    ),
    // 可移植设置（反馈 AWp-0BtDDv）：云与互联同走资产层 `__settings__/` 按设备分文件。
    SyncStageId.settings => _SyncStageSpec(
      label: 'settings sync',
      timing: 'settings',
      body: (_StageRun s) async {
        if (deviceId.isEmpty) return;
        _emitPhaseStart(SyncPhase.settings);
        await _syncPortableSettings(s.report);
      },
    ),
    // 清单类种类（在线源条目 / 合集 / 标签 / 作品图谱）：两条通道同一个清单内核
    // （manifest_sync.part.dart）。在线源条目先于合集，合集先于标签 / 作品图谱（登记表的
    // dependsOn）；这一组最先跑的在线源条目公布「合集」阶段名。
    SyncStageId.onlineLibraryLive => _manifestStageSpec(
      SyncKindId.onlineLibrary,
      live: true,
      phase: SyncPhase.collections,
    ),
    SyncStageId.onlineLibraryCloud => _manifestStageSpec(
      SyncKindId.onlineLibrary,
      live: false,
      phase: SyncPhase.collections,
    ),
    SyncStageId.collectionsLive => _manifestStageSpec(
      SyncKindId.collections,
      live: true,
    ),
    SyncStageId.collectionsCloud => _manifestStageSpec(
      SyncKindId.collections,
      live: false,
    ),
    SyncStageId.tagsLive => _manifestStageSpec(SyncKindId.tags, live: true),
    SyncStageId.tagsCloud => _manifestStageSpec(SyncKindId.tags, live: false),
    SyncStageId.mediaLinksLive => _manifestStageSpec(
      SyncKindId.mediaLinks,
      live: true,
    ),
    SyncStageId.mediaLinksCloud => _manifestStageSpec(
      SyncKindId.mediaLinks,
      live: false,
    ),
    SyncStageId.bookFinishMarksLive => _manifestStageSpec(
      SyncKindId.bookFinishMarks,
      live: true,
    ),
    SyncStageId.bookFinishMarksCloud => _manifestStageSpec(
      SyncKindId.bookFinishMarks,
      live: false,
    ),
    SyncStageId.noticeStatesLive => _manifestStageSpec(
      SyncKindId.noticeStates,
      live: true,
    ),
    SyncStageId.noticeStatesCloud => _manifestStageSpec(
      SyncKindId.noticeStates,
      live: false,
    ),
    SyncStageId.videoArchiveMarksLive => _manifestStageSpec(
      SyncKindId.videoArchiveMarks,
      live: true,
    ),
    SyncStageId.videoArchiveMarksCloud => _manifestStageSpec(
      SyncKindId.videoArchiveMarks,
      live: false,
    ),
    SyncStageId.videoMetadataLive => _SyncStageSpec(
      label: 'video metadata live sync',
      timing: 'collections+tags+metadata',
      body: (_StageRun s) => _syncVideoMetadataLive(s.report, _liveHost),
    ),
    // 删除传播墓碑（显式确认式）：发布本机未发布删除标记 + 消费远端标记算 deleteLocal
    // 候选（塞 report，UI 弹逐条确认）。基线不在此推进（见 syncDeletionTombstones 文档）。
    SyncStageId.deletionTombstonesLive => _SyncStageSpec(
      label: 'deletion tombstones live sync',
      timing: 'deletionTombstones',
      phase: SyncPhase.deletions,
      body: (_StageRun s) => _syncDeletionTombstonesLive(s.report, _liveHost),
    ),
    SyncStageId.deletionTombstonesCloud => _SyncStageSpec(
      label: 'deletion tombstones sync',
      timing: 'deletionTombstones',
      phase: SyncPhase.deletions,
      body: (_StageRun s) async {
        final _CloudTombstoneFindings? tombstones = s.get(
          _kCloudTombstoneProduct,
        );
        if (tombstones != null) {
          // 书阶段前已读过（推送否决用），直接消费，不再读一遍。
          await _consumeCloudDeletionTombstones(s.report, tombstones.scan);
        } else {
          await syncDeletionTombstones(s.report);
        }
      },
    ),
    // 待发制卡跨设备中转：云与互联同走资产层（`__pending_mines__` 命名空间）。失败只记
    // 错误，不打断本轮——卡都还在各自设备的本地队列里，下一轮再传。阶段名只在中转真要
    // 碰远端时才公布：本机没认领落地、也没有要中转的卡时它一个请求都不发，挂出「同步
    // 待发制卡」只会让用户以为每轮都在传卡。
    SyncStageId.pendingMines => _SyncStageSpec(
      // 待发制卡中转是尽力而为：发不出去的卡留在待发队列，由制卡队列自己的重试时机
      // 再发，不代表这一轮的用户数据没同步完。
      abortBlocksCooldown: false,
      label: 'pending mines',
      timing: 'pendingMines',
      body: (_StageRun s) async {
        final PendingMineRelay? relay = pendingMineRelay;
        if (relay == null) return;
        final PendingMineRelayReport r = await relay.run(
          _channel.assets,
          onRemoteWork: () => _emitPhaseStart(SyncPhase.pendingMines),
        );
        s.report.pendingMinesReceived += r.received;
      },
    ),
  };

  /// 文件箱书阶段：每本本地书的进度 / 统计 / 内容 / 有声书断点经 [SyncManager] 走书文件夹。
  Future<void> _runFileBoxBooks(_StageRun s) async {
    final SyncRunReport report = s.report;
    final RemoteListingSnapshot? listing = s.get(_kRemoteListingProduct);
    final Set<String> cloudVetoedBookKeys =
        s.get(_kCloudTombstoneProduct)?.vetoedBookKeys ?? const <String>{};
    int readingDone = 0;
    int readingTotal = 0;
    String? readingTitle;
    // 当前这本书开始的时刻；下一本开始（或阶段结束）时结算上一本的耗时。
    int? readingBookStartMs;
    void settleReadingBook() {
      final int? start = readingBookStartMs;
      final String? title = readingTitle;
      if (start == null || title == null) return;
      report.noteBookDuration(title, s.elapsedMs - start);
      readingBookStartMs = null;
    }

    // 书阶段整体失败（列不出同步根、后端报错…）由阶段执行器接住：记进 report.errors、
    // 阶段记成 aborted，后续阶段（词典 / 音频 / 合集 / 墓碑）照跑。
    //
    // 凭据类 SyncAuthError / 取消例外放行（统一由 [_noteDimensionError] →
    // [syncErrorAbortsRound] 判）：它冲出 run() 是承重契约——manual_sync_ui 靠捕获它
    // 登出并引导重新登录（TODO-836 / BUG-1323），吞成 report.errors 会把「凭据已
    // 失效」降级成一条无操作性的杂项错误；且鉴权死了后续阶段本来也无法工作。
    //
    // 反馈 kM-Gb_Xnu-：这一段只在文件箱通道的计划里。互联后端在类型上不是文件箱
    // （它只是 [SyncRemote]，没有每本书 `progress_*` / `statistics_*` / `audioBook_*`
    // 那套书文件夹操作）；互联的三样真相各有 live 通道：书进度 →
    // [_syncBookProgressLive]（host `reader_positions`），统计 → [_syncAggregateLive]
    // （全部统计表的并集折叠），有声书断点 → [_syncAudiobookProgressLive]。
    List<SyncBookResult> bookResults = const <SyncBookResult>[];
    // 书阶段对每个书文件夹的列举所见，同轮有声书包阶段复用（jHQpTfjrNB）。
    final BookFolderListingObservations bookFolderNames =
        BookFolderListingObservations();
    // wiO0nN8aiG：哪些书需要进逐本阶段（设计见
    // docs/specs/2026-11-24-sync-book-change-manifest.md）。准备失败只是这一轮不筛。
    _checkpoint();
    final int bookStageStartMs = DateTime.now().millisecondsSinceEpoch;
    final BookChangeGate? changeGate = await _prepareBookChangeGate(
      report,
      listing,
    );
    s.mark('bookChangeGate');
    _emitPhaseStart(SyncPhase.readingData);
    bool bookStageComplete = false;
    try {
      bookResults =
          await SyncManager(
            db: _db,
            backend: _fileStore,
            onContentProgress: (double f, [int? b]) => _emit(
              SyncPhase.readingData,
              itemIndex: readingDone,
              itemTotal: readingTotal,
              title: readingTitle,
              itemKind: SyncItemKind.book,
              fileFraction: f,
              fileBytes: b,
            ),
          ).syncAllBooks(
            syncStats: syncStats,
            statsSyncMode: statsSyncMode,
            syncAudioBook: syncAudioBookPosition,
            syncContent: syncContent,
            syncMangaContent: syncMangaContent,
            listing: listing,
            observations: bookFolderNames,
            skipBookKeys: cloudVetoedBookKeys,
            changeGate: changeGate,
            onBookProgress: (int done, int itemTotal, String title) {
              // 安全检查点：在 [SyncManager.syncAllBooks] 的循环头、拿这本书的
              // 锁之前回调，上一本已整本落地。
              _checkpoint();
              settleReadingBook();
              readingBookStartMs = s.elapsedMs;
              readingDone = done;
              readingTotal = itemTotal;
              readingTitle = title;
              _emit(
                SyncPhase.readingData,
                itemIndex: done,
                itemTotal: itemTotal,
                title: title,
                itemKind: SyncItemKind.book,
              );
            },
          );
      bookStageComplete = true;
    } on SyncBooksIncompleteError catch (e) {
      // 云后端这一轮认不出账号：书阶段已照常跑完能判的书，结果照收，只记一条错。
      bookResults = e.results;
      report.errors.add('books: ${e.cause}');
    } finally {
      settleReadingBook();
      s.mark('readingData');
    }
    if (changeGate != null) {
      await _finishBookChangeGate(
        report,
        changeGate,
        bookStageComplete: bookStageComplete,
        bookStageStartMs: bookStageStartMs,
      );
      s.mark('bookManifestPublish');
    }
    _collectConflicts(bookResults, report);
    // 进度已落地、补传书文件 / 元数据失败的书：单独进报告（进度结果照实，不改判失败）。
    for (final SyncBookResult result in bookResults) {
      final String? contentError = result.contentError;
      if (contentError != null) {
        report.errors.add('books: ${result.title}: $contentError');
      }
    }
    s.put(_kBookFolderListingsProduct, bookFolderNames);
  }
}
