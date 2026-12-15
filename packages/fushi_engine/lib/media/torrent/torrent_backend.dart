/// 种子下载后端抽象：把「外接 qBittorrent WebUI」与将来「内置 libtorrent
/// 引擎」统一到同一组接口与中性数据类后面，上层（轮询服务 / 推送对话框）
/// 只依赖本文件，不关心后端实现。
library;

import 'dart:typed_data';

/// A fully resolved input for [TorrentBackend]. Providers must resolve remote
/// `.torrent` URLs before handing work to a backend so every backend sees the
/// same validated bytes and no temporary provider credential is persisted.
sealed class TorrentAddPayload {
  const TorrentAddPayload({required this.torrentId});

  /// The backend-visible 40-character torrent id when known.
  final String? torrentId;
}

class TorrentMagnetPayload extends TorrentAddPayload {
  const TorrentMagnetPayload({
    required this.magnetUri,
    required super.torrentId,
  });

  final String magnetUri;
}

class TorrentMetainfoPayload extends TorrentAddPayload {
  TorrentMetainfoPayload({
    required Uint8List bytes,
    required this.fileName,
    required super.torrentId,
    this.v1InfoHash,
    this.v2InfoHash,
  }) : bytes = Uint8List.fromList(bytes);

  final Uint8List bytes;
  final String fileName;
  final String? v1InfoHash;
  final String? v2InfoHash;
}

/// [TorrentBackend.addTrackers] 的结果。只有 [added] 是成功。
enum TorrentTrackerAddResult {
  /// 已追加（含「全都已存在，新增 0 条」）。
  added,

  /// 私有种子：拒绝，未加。
  privateTorrent,

  /// 元数据未到、尚不知是否私有：本次未加；引擎已挂起，元数据到达后私有则
  /// 丢弃、公开则追加（内置引擎）。
  pendingMetadata,

  /// 无法确认非私有（元数据未到且引擎不能代为挂起，或 qBittorrent 版本太旧
  /// 不报 is_private）：按私有处理，未加。
  unverifiable,

  /// 种子不存在 / 参数为空 / 引擎不可达等。
  failed;

  /// 互联线上的取值（枚举名）。
  String toWire() => name;

  /// 解析互联线上的取值；旧 host 只回 `ok` 时按 [legacyOk] 兜底。
  static TorrentTrackerAddResult fromWire(Object? wire, {bool? legacyOk}) {
    for (final TorrentTrackerAddResult r in values) {
      if (r.name == wire) return r;
    }
    return legacyOk == true ? added : failed;
  }
}

/// 某一时刻单个种子任务的快照（后端无关）。
class TorrentSnapshot {
  const TorrentSnapshot({
    required this.hash,
    required this.name,
    required this.progress,
    required this.phase,
    this.downloadDone = false,
    this.rawState = '',
    required this.savePath,
    required this.contentPath,
    required this.amountLeft,
    this.totalSizeBytes = -1,
    this.downRateBps = 0,
    this.upRateBps = 0,
    this.downloadedBytes = 0,
    this.uploadedBytes = 0,
    this.numPeers = 0,
    this.numSeeds = -1,
    this.numLeechs = -1,
    this.swarmSeeds = -1,
    this.swarmLeechs = -1,
    this.numConnections = -1,
    this.activeDurationSeconds = -1,
    this.seedingDurationSeconds = -1,
  });

  /// 种子 infohash（小写十六进制），后续查文件列表用。
  final String hash;

  /// 种子显示名。
  final String name;

  /// 下载进度 0.0 ~ 1.0。
  final double progress;

  /// 规范化后的任务阶段：各后端适配器在边界处唯一转换一次（qB 词汇、内置引擎
  /// state_label + 暂停位、远程 wire 的 `phase` 键），上层一律对它穷尽 switch。
  final TorrentPhase phase;

  /// 后端声明下载侧已完成（qB 的 `*UP` 词、内置引擎的 `finished` /
  /// `seeding`）。与 [phase] 正交：暂停 / 排队中的已完成种子 phase 是
  /// paused / queued，本字段仍为 true。
  final bool downloadDone;

  /// 后端原始状态词（qBittorrent `stalledUP`、内置引擎 `seeding` 等），**只作
  /// 诊断**（日志、未知阶段时的原文展示）；判定一律看 [phase]。
  final String rawState;

  /// 保存目录。
  final String savePath;

  /// 内容根路径：单文件为文件路径，多文件为目录。
  final String contentPath;

  /// 剩余待下载字节数；解析不出为 -1（= 未知，不当作完成）。
  final int amountLeft;

  /// 用户实际选中下载的文件总大小；后端未提供时为 -1。
  /// qBittorrent 对应 `total_size`，内置引擎对应 libtorrent `total_wanted`。
  final int totalSizeBytes;

  /// 实时下载速率（字节/秒）。BUG-1294：native/qb 一直导出这些字段，此前在
  /// 本抽象层被整体丢弃，UI 无从显示速度/流量。
  final int downRateBps;

  /// 实时上传速率（字节/秒）。
  final int upRateBps;

  /// 累计下载字节（流量显示用）。
  final int downloadedBytes;

  /// 累计上传字节。
  final int uploadedBytes;

  /// 当前连接的 peer 数。
  final int numPeers;

  /// TODO-2482：以下为详情页拆分字段，`-1` = 后端未提供（旧 DLL / 旧 qb /
  /// 解析缺字段）。[numPeers] 保持「已连接 peer 总数（含 seed）」的旧语义
  /// 不变，既有消费方不迁移。
  ///
  /// 已连接的 seed 数（qb `num_seeds` / native `num_seeds`）。
  final int numSeeds;

  /// 已连接的 leecher 数（qb `num_leechs`；native 侧 = peers - seeds）。
  final int numLeechs;

  /// swarm 总 seed 数（tracker scrape；qb `num_complete`）。
  final int swarmSeeds;

  /// swarm 总 leecher 数（tracker scrape；qb `num_incomplete`）。
  final int swarmLeechs;

  /// 连接数（含握手中的连接，>= [numPeers]；qb 无对应字段时 -1）。
  final int numConnections;

  /// 任务活跃总时长（秒；qb `time_active` / native `active_duration`）。
  final int activeDurationSeconds;

  /// 做种总时长（秒；qb `seeding_time` / native `seeding_duration`）。
  final int seedingDurationSeconds;

  /// 是否已下载完成：做种 / 已完成阶段直接算完成；错误阶段永不算；其余阶段
  /// （含暂停、排队、校验）看后端是否声明下载侧已完成（[downloadDone]），再看
  /// 进度是否打满（`progress >= 1.0` 或 `amountLeft == 0`）。
  bool get isComplete => switch (phase) {
    TorrentPhase.seeding || TorrentPhase.finished => true,
    TorrentPhase.error => false,
    TorrentPhase.metadata ||
    TorrentPhase.checking ||
    TorrentPhase.queued ||
    TorrentPhase.downloading ||
    TorrentPhase.stalled ||
    TorrentPhase.paused ||
    TorrentPhase.moving ||
    TorrentPhase.unknown => downloadDone || progress >= 1.0 || amountLeft == 0,
  };

  /// 后端已明确进入不可继续的错误态。暂停态不是失败：暂停/恢复后计划仍继续
  /// downloading，并保留实时进度。
  bool get isFailure => phase == TorrentPhase.error;
}

/// 种子任务阶段的后端无关值域。后端词汇（qB 的 `stalledUP` / `pausedDL`、内置
/// 引擎的 `seeding` / `finished`）只在适配器边界经 [torrentPhaseFromStateWord]
/// 或各自的映射转换一次，消费方对本 enum 穷尽 switch，编译器保证覆盖完整。
enum TorrentPhase {
  /// 拉取元数据（磁力链接起步阶段；qB `metaDL` / 内置 `metadata`）。
  metadata,

  /// 校验文件 / 分配磁盘（qB `checking*` / `allocating`；内置 `checking`）。
  checking,

  /// 排队等待（下载或做种队列）。
  queued,

  /// 正在下载（含强制下载）。
  downloading,

  /// 等待资源（连不上可用 peer，qB `stalledDL`）。
  stalled,

  /// 已暂停 / 停止（qB 4.x `paused*` / 5.x `stopped*` / 内置引擎暂停位）。
  paused,

  /// 做种 / 上传中（数据已完整）。
  seeding,

  /// 已完成（下载完但未在做种；内置引擎 `finished`）。
  finished,

  /// 移动存储中（qB `moving`）。
  moving,

  /// 出错（含文件丢失）。
  error,

  /// 后端报了本版本不认识的词（新版本后端）——UI 不显示状态段。
  unknown,
}

/// 后端状态词 → [TorrentPhase]：全局唯一的词汇映射，覆盖 qBittorrent WebUI 词汇
/// 与内置引擎 `state_label`（`metadata` / `checking` / `downloading` /
/// `finished` / `seeding` / `error`）。qB 适配器、内置引擎适配器（未暂停时）与
/// 远程 wire 对旧对端（缺 `phase` 键）的兜底都走这里，别处不得再写词表。
///
/// 一个词同时说了两件事：此刻在干什么（[TorrentPhase]）与下载侧是否已完成
/// （qB 的 `*UP` 词、内置引擎的 `finished` / `seeding`）。两者分开成两个类型化
/// 字段，暂停 / 排队 / 校验中的已完成种子不会被当成未完成。
TorrentStateWord torrentStateFromWord(String state) => switch (state) {
  'downloading' ||
  'forcedDL' => (phase: TorrentPhase.downloading, downloadDone: false),
  'uploading' ||
  'forcedUP' ||
  'stalledUP' ||
  'seeding' => (phase: TorrentPhase.seeding, downloadDone: true),
  'finished' => (phase: TorrentPhase.finished, downloadDone: true),
  'pausedDL' ||
  'stoppedDL' => (phase: TorrentPhase.paused, downloadDone: false),
  'pausedUP' || 'stoppedUP' => (phase: TorrentPhase.paused, downloadDone: true),
  'queuedDL' => (phase: TorrentPhase.queued, downloadDone: false),
  'queuedUP' => (phase: TorrentPhase.queued, downloadDone: true),
  'stalledDL' => (phase: TorrentPhase.stalled, downloadDone: false),
  'checkingUP' => (phase: TorrentPhase.checking, downloadDone: true),
  'checkingDL' ||
  'checkingResumeData' ||
  'allocating' ||
  'checking' => (phase: TorrentPhase.checking, downloadDone: false),
  'metaDL' ||
  'forcedMetaDL' ||
  'metadata' => (phase: TorrentPhase.metadata, downloadDone: false),
  'moving' => (phase: TorrentPhase.moving, downloadDone: false),
  'error' || 'missingFiles' => (phase: TorrentPhase.error, downloadDone: false),
  _ => (phase: TorrentPhase.unknown, downloadDone: false),
};

/// [torrentStateFromWord] 的结果。
typedef TorrentStateWord = ({TorrentPhase phase, bool downloadDone});

/// [torrentStateFromWord] 的阶段部分。
TorrentPhase torrentPhaseFromStateWord(String state) =>
    torrentStateFromWord(state).phase;

/// 对外 wire 上的旧 `state` 词（远程引擎、ctl 输出等只认词表的旧消费方），全局
/// 只在这里合成，保证旧键永远有值且经 [torrentStateFromWord] 读回同一阶段：
/// - 暂停阶段换成 qB 的 `pausedDL` / `pausedUP`（旧版内置引擎本来就这样合成）；
/// - 后端给了原词就原样发；
/// - 没有原词（持久化详情、由阶段构造的快照）时由 [TorrentSnapshot.phase] 与
///   下载侧是否完成合成一个词表里的词。
///
/// 新消费方读 [TorrentSnapshot.phase]（wire 键 `phase`）。
String torrentLegacyStateWord(TorrentSnapshot s) {
  final bool done = s.downloadDone || s.isComplete;
  if (s.phase == TorrentPhase.paused) return done ? 'pausedUP' : 'pausedDL';
  if (s.rawState.isNotEmpty) return s.rawState;
  return switch (s.phase) {
    TorrentPhase.metadata => 'metaDL',
    TorrentPhase.checking => done ? 'checkingUP' : 'checkingDL',
    TorrentPhase.queued => done ? 'queuedUP' : 'queuedDL',
    TorrentPhase.downloading => 'downloading',
    TorrentPhase.stalled => 'stalledDL',
    TorrentPhase.paused => done ? 'pausedUP' : 'pausedDL',
    TorrentPhase.seeding => 'uploading',
    TorrentPhase.finished => 'finished',
    TorrentPhase.moving => 'moving',
    TorrentPhase.error => 'error',
    TorrentPhase.unknown => 'unknown',
  };
}

/// 后端可选能力的值域。能力是运行期事实（随包 DLL 的符号组、qB 版本、远端
/// 宣告），所以不用静态类型表达，只由 [TorrentBackend.capabilities] 回答。
///
/// 枚举名就是远程引擎 wire（`capabilities.torrentEngine.features`）上的字面量，
/// 改名即改 wire —— 只许加值，不许改名。[onWire] 为 false 的值是**本机**事实，
/// 编码时不上 wire、解码时不认（远端借来的引擎不可能是本机会话）。
enum TorrentEngineFeature {
  /// 真实取消 / 删除种子（[TorrentBackend.removeTorrent]）。
  removal(TorrentFeatureScope.holder),

  /// 暂停 / 恢复单个种子（[TorrentBackend.pauseTorrent] /
  /// [TorrentBackend.resumeTorrent]）。
  pause(TorrentFeatureScope.holder),

  /// 详情数据面（peers / trackers / 文件优先级 / 会话状态 / piece 位图）。
  detail(TorrentFeatureScope.holder),

  /// 直接摄入已校验的 metainfo 字节（[TorrentBackend.addTorrentMetainfo]）。
  metainfo(TorrentFeatureScope.enqueue),

  /// metainfo 以暂停态添加（[TorrentBackend.addTorrentMetainfoPaused]）：选合集
  /// 内单个文件时先暂停添加、再写优先级，避免 add→pause 窗口拉下整颗合集。
  pausedMetainfo(TorrentFeatureScope.enqueue),

  /// 给已有种子追加 tracker（[TorrentBackend.addTrackers]）。
  trackers(TorrentFeatureScope.holder),

  /// 一次写多个文件优先级（[TorrentBackend.setFilePriorities]）。
  bulkPriority(TorrentFeatureScope.holder),

  /// 这个后端就是**本机**内置引擎会话：会话级网络诊断（BUG-2950，
  /// `AppModel.torrentNetworkIssue`）适用于它。本机事实，不上 wire。
  localSessionDiagnostics(TorrentFeatureScope.holder, onWire: false);

  const TorrentEngineFeature(this.scope, {this.onWire = true});

  /// 这一位由哪台后端回答（见 [TorrentFeatureScope]）。构造参数必填：新加的能力位
  /// 必须先说清它属于投递还是属于某一颗已有种子。
  final TorrentFeatureScope scope;

  /// 是否出现在远程引擎 wire 的 `features` 里。
  final bool onWire;
}

/// 一个能力位由哪台后端回答。只对「把几台后端合成一个视图」的
/// `RoutedTorrentBackend` 有区别：单台后端两类都自己答。
enum TorrentFeatureScope {
  /// 投递新任务：问新任务落点那一台。合成视图的顶层能力位只含这一类。
  enqueue,

  /// 对某一颗已有种子的操作或读数：问种子所在那一台。合成视图的顶层能力位不含
  /// 这一类，只能经 `RoutedTorrentBackend.capabilitiesOf` 按种子取——写错了读顶层
  /// 最多表现为「不支持」，不会套用另一台后端的能力。
  holder,
}

/// 某个后端此刻具备的可选能力（不可变值对象）。调用方只问
/// `backend.capabilities.has(feature)`，不对后端做类型探测。
class TorrentBackendCapabilities {
  const TorrentBackendCapabilities(this.features);

  /// 没有任何可选能力（只读 / 测试后端）。
  static const TorrentBackendCapabilities none = TorrentBackendCapabilities(
    <TorrentEngineFeature>{},
  );

  /// 全部可宣告（[TorrentEngineFeature.onWire]）的可选能力：外接 qB 与对端能力
  /// 未知时的乐观值。本机会话类事实不在其中，只由本机内置引擎代理自己加。
  static const TorrentBackendCapabilities all =
      TorrentBackendCapabilities(<TorrentEngineFeature>{
        TorrentEngineFeature.removal,
        TorrentEngineFeature.pause,
        TorrentEngineFeature.detail,
        TorrentEngineFeature.metainfo,
        TorrentEngineFeature.pausedMetainfo,
        TorrentEngineFeature.trackers,
        TorrentEngineFeature.bulkPriority,
      });

  /// 能力全齐、只有「暂停原语」与「详情原语」两组随运行期探测结果变化的后端
  /// （内置引擎：随包 DLL 缺符号组时对应能力缺席）。暂停态添加依赖暂停原语；
  /// 批量写优先级与详情同一组原语。
  factory TorrentBackendCapabilities.probed({
    required bool pauseControl,
    required bool detail,
  }) => TorrentBackendCapabilities(<TorrentEngineFeature>{
    TorrentEngineFeature.removal,
    TorrentEngineFeature.metainfo,
    TorrentEngineFeature.trackers,
    if (pauseControl) ...<TorrentEngineFeature>{
      TorrentEngineFeature.pause,
      TorrentEngineFeature.pausedMetainfo,
    },
    if (detail) ...<TorrentEngineFeature>{
      TorrentEngineFeature.detail,
      TorrentEngineFeature.bulkPriority,
    },
  });

  final Set<TorrentEngineFeature> features;

  bool has(TorrentEngineFeature feature) => features.contains(feature);

  /// 再加上 [feature]。
  TorrentBackendCapabilities including(TorrentEngineFeature feature) =>
      TorrentBackendCapabilities(<TorrentEngineFeature>{...features, feature});

  /// 只留能上 wire 的能力（远程引擎宣告 / 解析用）。
  TorrentBackendCapabilities get onWire =>
      TorrentBackendCapabilities(<TorrentEngineFeature>{
        for (final TorrentEngineFeature f in features)
          if (f.onWire) f,
      });

  /// 只留 [scope] 这一类的能力位。
  TorrentBackendCapabilities scoped(TorrentFeatureScope scope) =>
      TorrentBackendCapabilities(<TorrentEngineFeature>{
        for (final TorrentEngineFeature f in features)
          if (f.scope == scope) f,
      });

  /// [required] 全部具备。
  bool hasAll(Iterable<TorrentEngineFeature> required) =>
      required.every(features.contains);

  @override
  bool operator ==(Object other) =>
      other is TorrentBackendCapabilities &&
      other.features.length == features.length &&
      other.features.containsAll(features);

  @override
  int get hashCode => Object.hashAllUnordered(features);
}

/// [TorrentBackend.probeConnection] 的结果：成功 = [version] 非空；失败时
/// [failure] 是后端给得出的可读原因（给不出 = null）。
final class TorrentProbeOutcome {
  const TorrentProbeOutcome.ok(String this.version) : failure = null;

  const TorrentProbeOutcome.failed([this.failure]) : version = null;

  /// 成功时的版本 / 标识串。
  final String? version;

  /// 失败原因；成功或原因不明时为 null。
  final String? failure;

  bool get ok => version != null;
}

/// 种子内的单个文件（后端无关）。
class TorrentFileEntry {
  const TorrentFileEntry({
    required this.name,
    required this.size,
    required this.progress,
    required this.index,
  });

  /// 种子内相对路径（如 `Season 01/EP01.mkv`）。
  final String name;

  /// 文件大小（字节）。
  final int size;

  /// 该文件的下载进度 0.0 ~ 1.0。
  final double progress;

  /// 文件在种子内的序号；缺省 -1。
  final int index;
}

/// 后端此刻列不出来（连不上、认证失败、对端报错）：[TorrentBackend.listTorrents] 与
/// [TorrentBackend.listFiles] 的类型化失败。[reason] 是可读原因（后端 / 客户端原文）。
///
/// 两个「列」都要它：「后端里有没有这颗种子」是认领、核对、释放的判据，「种子里有哪些
/// 文件」是整理、补搬、选文件的判据，空列表必须只代表「连上了，确实没有」，连不上不能
/// 折叠成空——否则调用方会把离线判成丢失 / 把答不上来判成「种子里没文件」（BUG-5589：
/// 互联后端把 404 折成空列表，外挂件补搬对 810 个文件逐个报 `<missing>`、一个没搬）。
final class TorrentBackendUnreachable implements Exception {
  const TorrentBackendUnreachable(this.reason);

  final String reason;

  @override
  String toString() => 'TorrentBackendUnreachable: $reason';
}

/// 种子下载后端接口：唯一的一层。所有方法都在这里，后端是否真的具备某项
/// 可选能力只由 [capabilities] 回答（运行期事实：DLL 符号组、qB 版本、远端
/// 宣告），调用方不对后端做类型探测。
///
/// 除 [listTorrents] / [listFiles] 外所有方法容错：异常 / 失败 / 能力缺席一律返回
/// null / false，绝不抛（与现有 qb 客户端契约一致）。两个「列」列不出来时抛
/// [TorrentBackendUnreachable]，空列表只代表「连上了，确实没有」。
abstract interface class TorrentBackend {
  /// 此刻具备的可选能力。
  TorrentBackendCapabilities get capabilities;

  /// 连接/就绪测试。成功带可读的版本/标识字符串（qb = WebUI 版本号），失败带
  /// 后端给得出的原因（可能为空）。原因随结果一起交出，调用方不必认后端类型去读
  /// 某个实现专有的「上次失败原因」字段。
  Future<TorrentProbeOutcome> probeConnection();

  /// 确保分类/标签可用（qb = createCategory；内置引擎将来 no-op 返 true）。
  Future<bool> prepareCategory(String category);

  /// 添加下载：[magnetOrUrl] 是 magnet 链接或 .torrent URL。
  ///
  /// [sequential] 开顺序下载、[firstLastPiecePrio] 开首尾块优先：两者齐开时
  /// 视频文件从下载初期就可顺序播放（边下边播的前置条件）。
  ///
  /// [savePath] 是**后端视角**的保存目录（远程下载器已经过路径映射换算）。
  /// 非 null 时优先于分类默认目录：受管视频任务直接落进目标来源下的隐藏暂存
  /// 目录（BUG-2755），不再先落全局下载根再跨盘搬。null = 沿用分类默认目录。
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  });

  /// 列种子；[category] 非空时只列该分类；[hashes] 非 null 时只列这些 info hash
  /// （小写；空集合 = 一个都不列）。按 hash 观察的调用方必须带 [hashes]：后端在
  /// 自己那一侧过滤（qB `?hashes=`、内置引擎在 worker 内），不把全量列表搬过来
  /// 再挑一颗。
  ///
  /// 空列表 = 连上了、确实没有；列不出来（连不上 / 认证失败 / 对端报错）抛
  /// [TorrentBackendUnreachable]，不折叠成空列表。
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  });

  /// 列某个种子内的文件；[torrentId] 是 infohash。
  ///
  /// 空列表 = 连上了、这颗种子此刻没有文件可列（后端里没有这颗，或磁力的元数据还没
  /// 解析出来；要分清这两种先问 [findTorrentByHash]）。列不出来（连不上 / 认证失败 /
  /// 对端报错）抛 [TorrentBackendUnreachable]，不折叠成空列表。
  Future<List<TorrentFileEntry>> listFiles(String torrentId);

  /// [torrentId] 这颗种子此刻在不在这台后端的引擎里（见 [TorrentPresence]）。
  ///
  /// 「不在」要能当确证用：调用方据此绕过引擎直接动磁盘上的文件、或把摘除失败当成
  /// 已摘。所以只有后端自己的「没有」就是事实时才答 [TorrentPresence.absent]（qB /
  /// 内置引擎：列的就是引擎本身，[torrentPresenceFromList]）；对外只露出部分种子的后端
  /// （远程 Fushi 引擎只列这台设备的租约）要分清「引擎里没有」与「有、但不归你」，分不
  /// 清时答 [TorrentPresence.unconfirmed]。答不上来抛 [TorrentBackendUnreachable]。
  Future<TorrentPresence> torrentPresence(String torrentId);

  /// TODO-1961-c：给种子内的一个文件改名（[newPath] 是种子内相对路径，可含
  /// 子目录，分隔符 `/`）。**必须走后端**而不是 `File.rename` —— 引擎按自己
  /// 记的路径读盘上传，绕过它改名 = 当场掐断做种。
  ///
  /// 与本接口其它方法不同，这里返回 [TorrentStorageResult] 而不是 bool：
  /// 失败原因（目标已存在 / 权限不足）必须能原样呈现给用户。
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  );

  /// TODO-1961-c：把种子内容整体移动到 [newSavePath]。同样必须走后端。
  /// 目标已存在同名文件时应当失败而不是覆盖用户数据。
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  );

  // ── 可选能力（[capabilities] 不含对应 [TorrentEngineFeature] 时返回失败值）──

  /// [TorrentEngineFeature.metainfo]：摄入已校验的 metainfo 字节。
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  });

  /// [TorrentEngineFeature.pausedMetainfo]：metainfo 以暂停态添加。
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  });

  /// [TorrentEngineFeature.trackers]：给已有种子追加 tracker。
  ///
  /// **私有种子（BEP 27 info.private=1）一律拒绝**：私有种子只许用自带
  /// tracker，追加任何外部 tracker 都等于把 PT 种子 / passkey 泄露到公网
  /// （PT 站规直接封号）。判据在各引擎里只写一次：内置引擎在原生
  /// `ht_add_trackers`（互联 host 路由、宿主附加 tracker 都经它），qBittorrent
  /// 在 `QBittorrentClient.addTrackers`。调用方（订阅自动追加、将来的手动入口）
  /// 只看返回的 [TorrentTrackerAddResult]，不自己判断私有与否。
  Future<TorrentTrackerAddResult> addTrackers(
    String torrentId,
    Iterable<String> trackerUrls,
  );

  /// [TorrentEngineFeature.removal]：真实取消 / 删除种子。
  Future<bool> removeTorrent(String torrentId, {bool deleteFiles = false});

  /// [TorrentEngineFeature.pause]：暂停种子（qb：stop/pause；内置：清
  /// auto_managed 再 pause）。失败（种子不存在 / 后端不支持）返回 false。
  Future<bool> pauseTorrent(String torrentId);

  /// [TorrentEngineFeature.pause]：恢复种子（qb：start/resume；内置：恢复
  /// auto_managed 并 resume）。
  Future<bool> resumeTorrent(String torrentId);

  /// [TorrentEngineFeature.detail]：某种子当前连接的 peer 列表。
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId);

  /// [TorrentEngineFeature.detail]：某种子的 tracker 列表（含 scrape 数与错误）。
  Future<List<TorrentTrackerDetail>?> listTrackers(String torrentId);

  /// [TorrentEngineFeature.detail]：每个文件的下载优先级，按文件 index 对位
  /// （与 [listFiles] 的 `index` 同一值域）。
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId);

  /// [TorrentEngineFeature.detail]：设置单个文件的优先级
  /// （[TorrentFilePriority.skip] = 不下载）。
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  );

  /// [TorrentEngineFeature.bulkPriority]：一次写多个文件优先级（qB WebUI 原生
  /// 接受 `index|index|...`，大合集走单文件接口会产生数百次往返）。
  Future<bool> setFilePriorities(
    String torrentId,
    Iterable<int> fileIndexes,
    TorrentFilePriority priority,
  );

  /// [TorrentEngineFeature.detail]：会话级协议状态（DHT/LSD/PEX/端口映射/监听
  /// 端口/全局速率）。
  Future<TorrentSessionStatusInfo?> sessionStatus();

  /// [TorrentEngineFeature.detail]：某种子的 piece 位图（0 = 缺、1 = 下载中、
  /// 2 = 已持有）。
  Future<TorrentPieceStates?> pieceStates(String torrentId);

  /// 释放底层连接资源。
  void close();
}

/// [TorrentBackend.listTorrents] 的 hash 过滤：[hashes] 为 null 不过滤。后端
/// 实现与不认 `hashes` 参数的旧对端兜底共用这一个判定。
bool torrentHashSelected(Set<String>? hashes, String hash) =>
    hashes == null || hashes.contains(hash.toLowerCase());

/// 在 [backend] 里按 info hash 找一颗种子（只向后端要这一颗）；不在返回 null。
/// 认领、在场校验、详情刷新共用这一个入口，不各自列全量再挑。[category] 非空
/// 时只认该分类下的（空串 = 不限分类）。
Future<TorrentSnapshot?> findTorrentByHash(
  TorrentBackend backend,
  String torrentId, {
  String? category,
}) async {
  final String id = torrentId.trim().toLowerCase();
  if (id.isEmpty) return null;
  for (final TorrentSnapshot snapshot in await backend.listTorrents(
    category: category == null || category.isEmpty ? null : category,
    hashes: <String>{id},
  )) {
    if (snapshot.hash.toLowerCase() == id) return snapshot;
  }
  return null;
}

/// [TorrentBackend.torrentPresence] 的回答。
enum TorrentPresence {
  /// 在本后端的引擎里，归调用方（可以经后端操作它）。
  present,

  /// 确证不在：本后端的引擎里没有这颗，没有引擎在读它的文件。
  absent,

  /// 在本后端的引擎里，但不归调用方（远程引擎上属于别的已配对设备的租约，或 host
  /// 自己的种子）：有引擎在读它的文件，调用方也不能经后端操作它。
  heldElsewhere,

  /// 列表里没有，但后端的「没有」不能当确证（不宣告确证语义的旧 host：只露出它
  /// 认得的租约，别的一概不列）。
  unconfirmed;

  /// 种子确已不在任何引擎里：只有这一种回答允许绕过引擎直接动磁盘上的文件、或把
  /// 摘除失败当成已摘。
  bool get confirmedAbsent => this == TorrentPresence.absent;
}

/// 列的就是引擎本身的后端（qB / 内置引擎）的 [TorrentBackend.torrentPresence]：只问
/// 这一颗，列表里有 = [TorrentPresence.present]，没有 = [TorrentPresence.absent]。
Future<TorrentPresence> torrentPresenceFromList(
  TorrentBackend backend,
  String torrentId,
) async => await findTorrentByHash(backend, torrentId) == null
    ? TorrentPresence.absent
    : TorrentPresence.present;

/// 不具备任何可选能力的后端（只读 / 测试 fake）：[TorrentBackend.capabilities]
/// 为 [TorrentBackendCapabilities.none]，各可选方法按契约返回失败值。真实后端
/// 不混入它——编译器逼它们逐个实现。
mixin TorrentBackendWithoutOptionalOps implements TorrentBackend {
  @override
  TorrentBackendCapabilities get capabilities =>
      TorrentBackendCapabilities.none;

  /// fake 的列表就是它的全部种子：列表里没有即确证不在。
  @override
  Future<TorrentPresence> torrentPresence(String torrentId) =>
      torrentPresenceFromList(this, torrentId);

  @override
  Future<bool> addTorrentMetainfo(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async => false;

  @override
  Future<bool> addTorrentMetainfoPaused(
    TorrentMetainfoPayload payload, {
    required String category,
    String? savePath,
  }) async => false;

  @override
  Future<TorrentTrackerAddResult> addTrackers(
    String torrentId,
    Iterable<String> trackerUrls,
  ) async => TorrentTrackerAddResult.failed;

  @override
  Future<bool> removeTorrent(
    String torrentId, {
    bool deleteFiles = false,
  }) async => false;

  @override
  Future<bool> pauseTorrent(String torrentId) async => false;

  @override
  Future<bool> resumeTorrent(String torrentId) async => false;

  @override
  Future<List<TorrentPeerDetail>?> listPeers(String torrentId) async => null;

  @override
  Future<List<TorrentTrackerDetail>?> listTrackers(String torrentId) async =>
      null;

  @override
  Future<List<TorrentFilePriority>?> filePriorities(String torrentId) async =>
      null;

  @override
  Future<bool> setFilePriority(
    String torrentId,
    int fileIndex,
    TorrentFilePriority priority,
  ) async => false;

  @override
  Future<bool> setFilePriorities(
    String torrentId,
    Iterable<int> fileIndexes,
    TorrentFilePriority priority,
  ) async => false;

  @override
  Future<TorrentSessionStatusInfo?> sessionStatus() async => null;

  @override
  Future<TorrentPieceStates?> pieceStates(String torrentId) async => null;
}

/// 改名 / 移动的结果。失败时 [error] 必须带上可读原因（后端原文优先）。
class TorrentStorageResult {
  const TorrentStorageResult({required this.ok, this.path, this.error});

  const TorrentStorageResult.failure(String reason)
    : ok = false,
      path = null,
      error = reason;

  /// 是否成功落地。
  final bool ok;

  /// 成功时的新路径（改名 = 种子内相对路径；移动 = 新的 save_path）。
  final String? path;

  /// 失败原因。调用方**必须**反馈给用户，不得静默吞掉。
  final String? error;
}

/// 文件下载优先级的后端无关值域。
///
/// 映射：内置引擎（libtorrent download_priority）skip=0 / normal=4 / high=7；
/// qb（filePrio）skip=0 / normal=1 / high=6。
enum TorrentFilePriority { skip, normal, high }

/// 详情页 Peers tab 的单行（后端无关）。
class TorrentPeerDetail {
  const TorrentPeerDetail({
    required this.address,
    required this.port,
    this.client = '',
    this.progress = 0.0,
    this.downSpeedBps = 0,
    this.upSpeedBps = 0,
    this.downloadedBytes = 0,
    this.uploadedBytes = 0,
    this.flags = '',
  });

  /// peer IP（qb 侧可能是域名形式的 ip 字段原文）。
  final String address;
  final int port;

  /// 客户端标识（如 `qBittorrent/4.6.5`）。
  final String client;

  /// peer 自报进度 0~1（可伪造）。
  final double progress;
  final int downSpeedBps;
  final int upSpeedBps;

  /// 累计从该 peer 下到的字节。
  final int downloadedBytes;

  /// 累计喂给该 peer 的字节。
  final int uploadedBytes;

  /// qb 风格 flag 字母串（如 `D U K`；内置引擎经
  /// `formatTorrentPeerFlags` 从原始位掩码格式化）。
  final String flags;
}

/// tracker 工作状态的后端无关值域（qb trackers `status` 同值域）。
enum TorrentTrackerStatus {
  /// 已禁用（qb 0；DHT/PEX/LSD 伪条目也归此类）。
  disabled,

  /// 尚未联系过（qb 1）。
  notContacted,

  /// 工作中（qb 2）。
  working,

  /// 正在更新（qb 3）。
  updating,

  /// 不工作（qb 4；含连续失败）。
  notWorking,
}

/// 详情页 Trackers tab 的单行（后端无关）。`-1` = scrape 未提供。
class TorrentTrackerDetail {
  const TorrentTrackerDetail({
    required this.url,
    this.tier = 0,
    this.status = TorrentTrackerStatus.notContacted,
    this.seeds = -1,
    this.leeches = -1,
    this.downloaded = -1,
    this.message = '',
  });

  final String url;
  final int tier;
  final TorrentTrackerStatus status;

  /// scrape 的 seed 数（qb `num_seeds` / native `scrape_complete`）。
  final int seeds;

  /// scrape 的 leecher 数（qb `num_leeches` / native `scrape_incomplete`）。
  final int leeches;

  /// scrape 的累计完成下载数（qb `num_downloaded` / `scrape_downloaded`）。
  final int downloaded;

  /// 最近一次 announce 的错误/提示信息（tracker 原文，空串 = 无）。
  final String message;
}

/// 一条端口映射结果（UPnP / NAT-PMP）。
class TorrentPortMappingInfo {
  const TorrentPortMappingInfo({
    required this.transport,
    required this.protocol,
    this.externalPort = 0,
    this.ok = false,
    this.error = '',
  });

  /// `upnp` | `natpmp`。
  final String transport;

  /// `tcp` | `udp`。
  final String protocol;

  /// 映射成功时的外部端口（失败为 0）。
  final int externalPort;
  final bool ok;

  /// 失败原因（路由器/协议原文，空串 = 无）。
  final String error;
}

/// 会话级协议状态。`null` 字段 = 该后端不知道（UI 整行不渲染）；
/// 速率 `-1` = 未知。
class TorrentSessionStatusInfo {
  const TorrentSessionStatusInfo({
    this.dhtEnabled,
    this.dhtNodes = -1,
    this.lsdEnabled,
    this.pexEnabled,
    this.listenPort = 0,
    this.downRateBps = -1,
    this.upRateBps = -1,
    this.portMappings = const <TorrentPortMappingInfo>[],
  });

  /// DHT 是否开启（qb 走 preferences，native 走 is_dht_running）。
  final bool? dhtEnabled;

  /// DHT 路由表节点数（-1 = 未知/尚未统计到）。
  final int dhtNodes;
  final bool? lsdEnabled;
  final bool? pexEnabled;

  /// 实际监听端口（0 = 未知/未监听）。
  final int listenPort;

  /// 会话级全局下行速率（字节/秒；-1 = 未知）。
  final int downRateBps;
  final int upRateBps;
  final List<TorrentPortMappingInfo> portMappings;
}

/// 某种子的 piece 位图（详情页 Overview 的 piece bar）。
class TorrentPieceStates {
  const TorrentPieceStates({required this.states});

  /// 每 piece 一项：0 = 缺、1 = 下载中、2 = 已持有（qb pieceStates 值域；
  /// 内置引擎位图只有 0/2 两态）。
  final List<int> states;

  int get numPieces => states.length;

  int get haveCount {
    int n = 0;
    for (final int s in states) {
      if (s == 2) n++;
    }
    return n;
  }
}
