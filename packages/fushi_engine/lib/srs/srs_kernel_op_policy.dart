/// 内核命令的**宿主策略**：进不进本副本的写锁、走哪条 worker 道、主机能不能替远程客户端发。
///
/// 命令本身与它在内核里的事实（改不改投影、分派到哪个常驻会话、是不是读绑定）在 Rust 的
/// `native/fushi_fsrs/src/store/gen4/op_catalog.rs` 登记，Dart 的 [SrsKernelOp] 由它生成（fushi_srs
/// `srs_kernel_ops.g.dart`）。这里只写内核管不着的那一半：Dart 的写锁与 worker 池怎么调度它、远程复习的
/// 安全边界放不放它。
///
/// [SrsKernelOpPolicyOf.policy] 是对 [SrsKernelOp] 的穷举 switch：内核目录加一条命令、重新生成枚举之后，这里
/// 不表态就编译不过。命令名与分类不再散落成字符串集合（以前是 `SrsDbStore` 里的 `kSrsSync2LockFreeOps` /
/// `srsCoreLaneOf` 与 `kSrsRemoteKernelOps`）。缓存配置不是逐命令策略：只有 `cache_config_set` / 迁移 / 旧备份
/// 导入三条命令读它，由调用处显式带 `srsCacheConfig()`。
library;

import 'package:fushi_engine/srs/srs_core_workers.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsKernelOp;

/// 一条内核命令的宿主策略。
final class SrsKernelOpPolicy {
  const SrsKernelOpPolicy({
    this.lane = SrsCoreLane.bulk,
    this.lockFree = false,
    this.remote = false,
  });

  /// 走哪条 worker 道（srs_core_workers.dart [SrsCoreLane]，集成审查【中】）：复习页的作答 / 排队 / 预览走交互道，
  /// 不排在同步的成批命令与媒体文件加解密后面；本机手动排程（`sched`：复习页撤销、浏览页重置 / 改期、立即重排）
  /// 是从 `apply` 拆出来的同一类本机写入，同走交互道；编辑类撤销（`revert_edits`）与只读裁决（`undo_check`）同走
  /// 交互道；媒体文件的流式加解密 / 哈希走专用的文件道（同步时按 `kSrsSync2Concurrency` 并发，以前一来就占满整个
  /// 池）；只读查询（`read` / `read_lib` / `lookup_read`）走查询道；其余走默认道。
  final SrsCoreLane lane;

  /// 经 `SrsDbStore.sync2Command` 发时不进写锁。判据：结果不依赖写连接上还没提交的行，也不在别的写入的中途改
  /// 本机状态。
  /// - 纯计算（`derive_key` / `seal` / `open`）：不碰库；Argon2 派生要上百毫秒。`seal_file` / `open_file` 同理
  ///   （媒体文件到文件的流式封 / 解，只读写调用方给的路径）。
  /// - 只走读连接（WAL 快照，只见已提交的行）：`status` / `media_known` / `conflicts` / `checkpoints` / `history`；
  ///   `media_hash`（本机媒体文件的 sha256，首次对账要把几万个文件各读一遍；结论交给进写锁的 `media_scan`）。
  /// - `lookup_read`：查词事件按页读快照（`gen4/cmd/lookups.rs`），捐赠导出要读完整个 profile。
  /// - `media_mentions`：媒体盘点问一批内容哈希在日志 / 还原点文件里提没提到过，只读快照。
  /// - `digest`：新代读快照上算语义摘要（内核 `Index::digest`，派生层 `dg_ix` 增量维护），不写库。
  /// - 复习库重建的比较与分段写（`collection_rebuild_begin` / `_check` / `collection_content`，内核
  ///   `gen4/cmd/collection_rebuild.rs`「不挡作答」）：只动本副本不读的暂存集合。
  /// - 同步一轮里只读快照的几步（内核 `gen4/cmd/sync_oldroot.rs` / `media_sync.rs`）：`oldroot_scan`、
  ///   `heritage_plan` / `heritage_outbox`、`media_manifests`、`relay_outbox`。
  ///
  /// 改投影的命令不可能免锁（回包要按顺序接进副本的内存）：`srs_kernel_op_policy_test.dart` 核对。
  final bool lockFree;

  /// 主机可以替远程复习客户端发（`srsRemoteKernelCommand`）：只读的实体视图 / 归一 / 修改历史，加浏览会话命令。
  /// 身份（`identity` / `collection_*` / `binding_set`）、导入导出、清除（`purge` / `profile_purge`）、同步一轮、
  /// 加解密（`seal_file` / `open_file` 按请求给的路径读写主机文件）一律不放。远程永久删除「已删除的笔记」不经这里：另有
  /// 逐台授权的端点（`SrsRemoteStoreService.purge`），没授权照样到不了。这是安全边界：每条都要逐个表态，
  /// 不从内核的会话归属推导。
  final bool remote;
}

extension SrsKernelOpPolicyOf on SrsKernelOp {
  /// 这条命令的宿主策略（穷举：新命令不表态编译不过）。
  SrsKernelOpPolicy get policy => switch (this) {
    SrsKernelOp.readLib => const SrsKernelOpPolicy(lane: SrsCoreLane.query),
    SrsKernelOp.walCheckpoint => const SrsKernelOpPolicy(),
    SrsKernelOp.bulkCache => const SrsKernelOpPolicy(),
    SrsKernelOp.read => const SrsKernelOpPolicy(lane: SrsCoreLane.query),
    SrsKernelOp.cardColumns => const SrsKernelOpPolicy(),
    SrsKernelOp.ankiResolve => const SrsKernelOpPolicy(),
    SrsKernelOp.ankiNotesInfo => const SrsKernelOpPolicy(),
    SrsKernelOp.lineages => const SrsKernelOpPolicy(),
    SrsKernelOp.history => const SrsKernelOpPolicy(
      lockFree: true,
      remote: true,
    ),
    SrsKernelOp.conflicts => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.checkpoints => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.undoCheck => const SrsKernelOpPolicy(
      lane: SrsCoreLane.interactive,
    ),
    SrsKernelOp.planRestore => const SrsKernelOpPolicy(),
    SrsKernelOp.bindingGet => const SrsKernelOpPolicy(),
    SrsKernelOp.profileFootprint => const SrsKernelOpPolicy(),
    SrsKernelOp.status => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.study => const SrsKernelOpPolicy(lane: SrsCoreLane.interactive),
    SrsKernelOp.localState => const SrsKernelOpPolicy(),
    SrsKernelOp.preview => const SrsKernelOpPolicy(
      lane: SrsCoreLane.interactive,
    ),
    SrsKernelOp.statsReport => const SrsKernelOpPolicy(),
    SrsKernelOp.statsRecall => const SrsKernelOpPolicy(),
    SrsKernelOp.statsRows => const SrsKernelOpPolicy(),
    SrsKernelOp.statsRelease => const SrsKernelOpPolicy(),
    SrsKernelOp.entityViews => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.refreshKeys => const SrsKernelOpPolicy(),
    SrsKernelOp.browseQuery => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseRows => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseIds => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseTargets => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseClose => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseStats => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseCounts => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.browseSources => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.ankiFind => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.ankiDupes => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.ankiTags => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.apply => const SrsKernelOpPolicy(lane: SrsCoreLane.interactive),
    SrsKernelOp.importDrafts => const SrsKernelOpPolicy(),
    SrsKernelOp.change => const SrsKernelOpPolicy(),
    SrsKernelOp.noteFieldsIf => const SrsKernelOpPolicy(),
    SrsKernelOp.revertEdits => const SrsKernelOpPolicy(
      lane: SrsCoreLane.interactive,
    ),
    SrsKernelOp.mergeNotes => const SrsKernelOpPolicy(),
    SrsKernelOp.sched => const SrsKernelOpPolicy(lane: SrsCoreLane.interactive),
    SrsKernelOp.deckDelete => const SrsKernelOpPolicy(),
    SrsKernelOp.resolve => const SrsKernelOpPolicy(),
    SrsKernelOp.purge => const SrsKernelOpPolicy(),
    SrsKernelOp.checkpoint => const SrsKernelOpPolicy(),
    SrsKernelOp.restore => const SrsKernelOpPolicy(),
    SrsKernelOp.trust => const SrsKernelOpPolicy(),
    SrsKernelOp.dedup => const SrsKernelOpPolicy(),
    SrsKernelOp.digestHeal => const SrsKernelOpPolicy(),
    SrsKernelOp.deviceInfo => const SrsKernelOpPolicy(),
    SrsKernelOp.deviceHint => const SrsKernelOpPolicy(),
    SrsKernelOp.localStateEnsure => const SrsKernelOpPolicy(),
    SrsKernelOp.localAnchor => const SrsKernelOpPolicy(),
    SrsKernelOp.cacheConfigSet => const SrsKernelOpPolicy(),
    SrsKernelOp.refreshCaches => const SrsKernelOpPolicy(),
    SrsKernelOp.rebuildCaches => const SrsKernelOpPolicy(),
    SrsKernelOp.rwkvLastFill => const SrsKernelOpPolicy(),
    // 查词事件（`gen4/cmd/lookups.rs`）：记一条是本机写；读走读快照（只见已提交的行），不进写锁、走查询道。
    SrsKernelOp.lookupRecord => const SrsKernelOpPolicy(),
    SrsKernelOp.lookupRead => const SrsKernelOpPolicy(
      lane: SrsCoreLane.query,
      lockFree: true,
    ),
    SrsKernelOp.seal => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.open => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.sealFile => const SrsKernelOpPolicy(
      lane: SrsCoreLane.file,
      lockFree: true,
    ),
    SrsKernelOp.openFile => const SrsKernelOpPolicy(
      lane: SrsCoreLane.file,
      lockFree: true,
    ),
    SrsKernelOp.deriveKey => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.mediaGcQueue => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaGcCollect => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaLiveRefs => const SrsKernelOpPolicy(),
    // 媒体盘点：在读快照上扫整条日志 / 一份还原点文件，可能要几秒，走文件道、不进写锁。按请求给的路径读本机文件，
    // 不放给远程。
    SrsKernelOp.mediaMentions => const SrsKernelOpPolicy(
      lane: SrsCoreLane.file,
      lockFree: true,
    ),
    SrsKernelOp.identity => const SrsKernelOpPolicy(),
    SrsKernelOp.bindingSet => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionInfo => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionJoin => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionSaltsAdd => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionAdopt => const SrsKernelOpPolicy(),
    SrsKernelOp.canonicalIds => const SrsKernelOpPolicy(remote: true),
    SrsKernelOp.keyEvidence => const SrsKernelOpPolicy(),
    SrsKernelOp.divergence => const SrsKernelOpPolicy(),
    SrsKernelOp.scrubState => const SrsKernelOpPolicy(),
    SrsKernelOp.profileOfDir => const SrsKernelOpPolicy(),
    SrsKernelOp.profileUids => const SrsKernelOpPolicy(),
    SrsKernelOp.orphanSweepDone => const SrsKernelOpPolicy(),
    SrsKernelOp.metaSetEdit => const SrsKernelOpPolicy(),
    SrsKernelOp.profilePurge => const SrsKernelOpPolicy(),
    SrsKernelOp.profileMergeCommit => const SrsKernelOpPolicy(),
    // 独立复习库并进共享复习库（组合阶段 5）：改两份集合、写墓碑，只由本机配置管理页发，不放给远程客户端。
    SrsKernelOp.collectionMergePreview => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionMerge => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionMerges => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionMergeDone => const SrsKernelOpPolicy(),
    // 复习库安全重建（拍板 pr5320-ask2）：建 / 切换 / 换回本机的集合，只由本机发，不放给远程客户端。
    // 建与核对免锁：大库要几十秒，比较在读快照上做、写入是一个个小事务，只落在还没人用的暂存集合里，作答从中间插进去。
    SrsKernelOp.collectionRebuildBegin => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildSign => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildOffer => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildReceive => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildProbe => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionRebuildState => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildCheck => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionContent => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.collectionRebuildSwitch => const SrsKernelOpPolicy(),
    // 丢掉一份集合：摘走是一瞬间，删是许多个小事务，大库要几秒。
    SrsKernelOp.collectionRebuildAbort => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildRevert => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionRebuildClear => const SrsKernelOpPolicy(),
    SrsKernelOp.collectionRebuildDiscard => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.collectionRebuildSweep => const SrsKernelOpPolicy(
      lockFree: true,
    ),
    SrsKernelOp.locationRoot => const SrsKernelOpPolicy(),
    SrsKernelOp.plan => const SrsKernelOpPolicy(),
    SrsKernelOp.ingest => const SrsKernelOpPolicy(),
    SrsKernelOp.ingestFinish => const SrsKernelOpPolicy(),
    SrsKernelOp.outbox => const SrsKernelOpPolicy(),
    SrsKernelOp.outboxAck => const SrsKernelOpPolicy(),
    SrsKernelOp.head => const SrsKernelOpPolicy(),
    SrsKernelOp.obsolete => const SrsKernelOpPolicy(),
    SrsKernelOp.retire => const SrsKernelOpPolicy(),
    SrsKernelOp.rotate => const SrsKernelOpPolicy(),
    SrsKernelOp.locationSealed => const SrsKernelOpPolicy(),
    SrsKernelOp.locationSeal => const SrsKernelOpPolicy(),
    SrsKernelOp.locationRename => const SrsKernelOpPolicy(),
    SrsKernelOp.digest => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.locationForget => const SrsKernelOpPolicy(),
    SrsKernelOp.ingestBegin => const SrsKernelOpPolicy(),
    SrsKernelOp.ingestEnd => const SrsKernelOpPolicy(),
    SrsKernelOp.obsoleteFormer => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaKnown => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.mediaRecord => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaHash => const SrsKernelOpPolicy(
      lane: SrsCoreLane.file,
      lockFree: true,
    ),
    SrsKernelOp.mediaScan => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaLanded => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaDoomed => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaManifests => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.mediaManifestIngest => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaManifestBuild => const SrsKernelOpPolicy(),
    SrsKernelOp.mediaManifestPublished => const SrsKernelOpPolicy(),
    SrsKernelOp.oldrootScan => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.oldrootIngest => const SrsKernelOpPolicy(),
    SrsKernelOp.heritagePlan => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.heritageOutbox => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.heritageAck => const SrsKernelOpPolicy(),
    SrsKernelOp.relayOutbox => const SrsKernelOpPolicy(lockFree: true),
    SrsKernelOp.relayAck => const SrsKernelOpPolicy(),
    SrsKernelOp.importOp => const SrsKernelOpPolicy(),
    SrsKernelOp.exportOp => const SrsKernelOpPolicy(),
    SrsKernelOp.legacyBackupImport => const SrsKernelOpPolicy(),
  };
}
