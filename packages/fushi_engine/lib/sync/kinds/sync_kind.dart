/// 同步种类登记表（架构重构 B1）：「有哪些数据种类、各走哪条通道、依赖谁、开关是什么、
/// host 端点与能力位是什么」**只在这里写一遍**。
///
/// - client 的编排（[SyncPlan]，`sync_plan.dart`）按这张表对某条通道排出阶段序列；
/// - host 的同步路由分派（`fushi_sync_server/host_routes.part.dart`）从 [SyncLiveEndpoint]
///   取路径与能力位；后台现算的清单端点（`host_manifest_bodies.dart`）按 [SyncKindId] 认种类。
///
/// 新增一个种类：在 [SyncKindId] 加一项、在 [kSyncKinds] 写它的描述。两条通道都必须表态——
/// 要么 [SyncBound]，要么 [SyncUnsupported]（带原因），没有「默认缺失」这种写法
/// （`SyncKind` 的两个绑定都是必填；`sync_kind_registry_test.dart` 再钉一遍）。
library;

import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show kBookProgressBatchPath;
import 'package:fushi_engine/sync/interconnect_source_share.dart'
    show kInterconnectSourceSharePath;
import 'package:fushi_engine/sync/kinds/host_capability.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart'
    show kMangaChapterProgressPath;
import 'package:fushi_engine/sync/online_library_sync.dart'
    show kOnlineLibraryItemsPath;

/// 一条通道的**同步语义**。资产层（按命名空间存取字节 / JSON 的 `SyncAssetStore`）两种
/// 通道都有，不在这里区分。
enum SyncChannelSemantics {
  /// 互联 host：host 数据库是单份权威，client 经 live 端点读-合并-写。
  liveHost,

  /// 云盘 / WebDAV / FTP 文件箱：没有权威方，每台设备各写各的文件，读时折叠。
  fileStore,
}

/// 用户（或宿主）能单独开关的同步项。一个种类在某条通道上由哪些开关放行，写在它的
/// [SyncBound.enabledBy] 里；阶段内部再按具体开关裁剪（例如聚合里统计 / 收藏 / 浏览历史
/// 各看各的）。
enum SyncToggle {
  /// 阅读统计（云通道同时代管收藏，见 `ChannelSyncFlags`）。
  statistics,

  /// 收藏词 / 收藏句（互联「共享收藏夹」）。
  favorites,

  /// 浏览器历史（设备级，两条通道共用）。
  webHistory,

  /// 可移植偏好设置（设备级，两条通道共用）。
  settings,

  /// 有声书断点。
  audiobookPosition,

  /// 书文件（EPUB 等非漫画格式）。
  bookFiles,

  /// 漫画文件。
  mangaFiles,

  /// 有声书文件。
  audiobookFiles,

  /// 视频文件。
  videoFiles,

  /// 词典（自动 sweep 恒不带它；只给编排器自身能力与测试用）。
  dictionaries,
}

/// 种类的结构族（决定它将来落在哪个内核上：清单 / 寄存器 / 聚合 / 大文件 / 配置）。
enum SyncKindFamily {
  /// 整份清单读-合并-写（合集、标签、作品图谱、在线条目、刮削元数据、删除墓碑、可移植设置）。
  manifest,

  /// 单值寄存器的三方同步（书进度、章级进度、播放断点）。
  register,

  /// 并集折叠的聚合快照（统计 + 收藏 + 浏览历史）。
  aggregate,

  /// 大文件 / 资产包（书、有声书、视频、词典、本地音频、字体）。
  blob,

  /// host → client 的配置下发（服务配置、来源共享）。
  config,

  /// 不是用户数据：清理与中转。
  maintenance,
}

/// 数据种类。
enum SyncKindId {
  rootSpillPrune,
  serviceConfig,
  sourceShare,
  bookRecovery,
  bookContent,
  bookProgress,
  mangaChapterProgress,
  dictionaries,
  localAudio,
  fonts,
  audiobookFiles,
  videoFiles,
  videoProgress,
  audiobookProgress,
  aggregate,
  settings,
  onlineLibrary,
  collections,
  tags,
  mediaLinks,
  videoMetadata,
  deletionTombstones,
  pendingMines,
}

/// 阶段之间传递的类型化产物的名字（值的类型由 app 侧的 `SyncProductKey<T>` 绑定）。
enum SyncProduct {
  /// 同步根的定位符。
  syncRoot,

  /// 一次拿全的同步根整树列举（拿不到为空，逐本列举）。
  remoteListing,

  /// 云端删除墓碑的一次扫描结果（含据此否决推送的书键）。
  cloudTombstoneScan,

  /// 书阶段对每个书文件夹的列举所见。
  bookFolderListings,

  /// 视频文件阶段取到的 host 视频清单。
  hostVideoList,
}

/// 编排里的一个阶段。**声明顺序是拓扑序里的并列次序**：没有依赖关系的两个阶段按这里的
/// 先后跑。[requires] / [uses] / [produces] 是阶段产物的数据流，[SyncPlan] 据此排序并把
/// 基础设施阶段（[infrastructure]）按需拉进计划。
enum SyncStageId {
  /// 解析同步根。失败即整轮失败（对端离线 / 凭据失效都在这里暴露）。
  remoteRoot(
    infrastructure: true,
    produces: <SyncProduct>{SyncProduct.syncRoot},
  ),

  /// 整树列举（文件箱书阶段把 O(书数) 次列举压成一次）。
  remoteListing(
    infrastructure: true,
    requires: <SyncProduct>{SyncProduct.syncRoot},
    produces: <SyncProduct>{SyncProduct.remoteListing},
  ),
  rootSpillPrune(requires: <SyncProduct>{SyncProduct.syncRoot}),

  /// 书阶段之前先读一遍云端删除墓碑：被删的书不被持有旧副本的设备原样建回去。
  cloudTombstoneScan(
    infrastructure: true,
    requires: <SyncProduct>{SyncProduct.syncRoot},
    produces: <SyncProduct>{SyncProduct.cloudTombstoneScan},
  ),
  serviceConfigLive(),
  sourceShareLive(),
  bookRecoveryLive(),
  bookRecoveryCloud(
    requires: <SyncProduct>{SyncProduct.syncRoot},
    uses: <SyncProduct>{
      SyncProduct.remoteListing,
      SyncProduct.cloudTombstoneScan,
    },
  ),
  bookContentLive(),
  bookProgressLive(),
  mangaChapterProgressLive(),

  /// 文件箱书阶段：每本书的进度 / 统计 / 有声书断点 / 内容在同一趟里判定与传输。
  fileBoxBooks(
    requires: <SyncProduct>{SyncProduct.syncRoot},
    uses: <SyncProduct>{
      SyncProduct.remoteListing,
      SyncProduct.cloudTombstoneScan,
    },
    produces: <SyncProduct>{SyncProduct.bookFolderListings},
  ),
  dictionariesLive(),
  dictionariesCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  localAudioLive(),
  localAudioCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  fonts(requires: <SyncProduct>{SyncProduct.syncRoot}),
  audiobookFilesLive(),
  audiobookPackagesCloud(
    requires: <SyncProduct>{SyncProduct.syncRoot},
    uses: <SyncProduct>{SyncProduct.bookFolderListings},
  ),
  videoFilesLive(produces: <SyncProduct>{SyncProduct.hostVideoList}),
  videoAssetsCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  videoProgressLive(uses: <SyncProduct>{SyncProduct.hostVideoList}),
  audiobookProgressLive(),
  aggregateLive(),
  aggregateCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  settings(requires: <SyncProduct>{SyncProduct.syncRoot}),
  onlineLibraryLive(),
  onlineLibraryCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  collectionsLive(),
  collectionsCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  tagsLive(),
  mediaLinksLive(),
  mediaLinksCloud(requires: <SyncProduct>{SyncProduct.syncRoot}),
  videoMetadataLive(),
  deletionTombstonesLive(),
  deletionTombstonesCloud(
    requires: <SyncProduct>{SyncProduct.syncRoot},
    uses: <SyncProduct>{SyncProduct.cloudTombstoneScan},
  ),
  pendingMines(requires: <SyncProduct>{SyncProduct.syncRoot});

  const SyncStageId({
    this.infrastructure = false,
    this.requires = const <SyncProduct>{},
    this.uses = const <SyncProduct>{},
    this.produces = const <SyncProduct>{},
  });

  /// 基础设施阶段：不属于任何种类，只在计划里有阶段要它的产物时才进计划。
  final bool infrastructure;

  /// 必须拿到的产物：计划里没有产出它的阶段 = 计划构建失败。
  final Set<SyncProduct> requires;

  /// 拿得到就用的产物：产出它的阶段若在计划里就排在前面，不在也照跑。
  final Set<SyncProduct> uses;

  final Set<SyncProduct> produces;
}

/// 一个种类在一条通道上的落点。
sealed class SyncBinding {
  const SyncBinding();
}

/// 这条通道同步这个种类，由 [stage] 执行。
final class SyncBound extends SyncBinding {
  const SyncBound(
    this.stage, {
    this.enabledBy = const <SyncToggle>{},
    this.after = const <SyncKindId>{},
    this.endpoint,
  });

  final SyncStageId stage;

  /// 任一开关打开即放行；空 = 没有开关（恒跑）。显式动作（设置页的上传 / 下载）不看它。
  final Set<SyncToggle> enabledBy;

  /// 只在这条通道上成立的先后依赖（两条通道都成立的写在 [SyncKind.dependsOn]）。
  final Set<SyncKindId> after;

  /// [SyncChannelSemantics.liveHost] 上这个种类自己的 host 端点（没有专属端点 = null：
  /// 走库的通用端点或资产层）。
  final SyncLiveEndpoint? endpoint;
}

/// 这条通道不同步这个种类。[reason] 写给读表的人看，也进计划的跳过说明。
final class SyncUnsupported extends SyncBinding {
  const SyncUnsupported(this.reason);

  final String reason;
}

/// 一个种类在 host 上的 live 端点：路径 + 声明它的能力位（没有能力位 = null，老 host 只能
/// 靠端点 404 判断）。
final class SyncLiveEndpoint {
  const SyncLiveEndpoint(this.path, {this.capability});

  final String path;
  final HostCapability? capability;
}

/// 一个数据种类的描述。
final class SyncKind {
  const SyncKind(
    this.id, {
    required this.family,
    required this.liveHost,
    required this.fileStore,
    this.dependsOn = const <SyncKindId>{},
    this.inSweep = true,
  });

  final SyncKindId id;
  final SyncKindFamily family;
  final SyncBinding liveHost;
  final SyncBinding fileStore;

  /// 两条通道上都成立的先后依赖：这些种类（若也在计划里）先跑。
  final Set<SyncKindId> dependsOn;

  /// 是否随全量 sweep 跑。false = 只由显式动作驱动（本地音频库、字体）。
  final bool inSweep;

  SyncBinding bindingOn(SyncChannelSemantics channel) => switch (channel) {
    SyncChannelSemantics.liveHost => liveHost,
    SyncChannelSemantics.fileStore => fileStore,
  };

  /// host 上的专属端点（没有 = null）。
  SyncLiveEndpoint? get liveEndpoint => switch (liveHost) {
    SyncBound(:final SyncLiveEndpoint? endpoint) => endpoint,
    SyncUnsupported() => null,
  };
}

/// 登记表。顺序与 [SyncKindId] 一致（`sync_kind_registry_test.dart` 钉住一一对应）。
const List<SyncKind> kSyncKinds = <SyncKind>[
  // BUG-619 / TODO-1340：清掉早年散落在同步根下的逐书文件，免得被误认成某本书的远端状态。
  SyncKind(
    SyncKindId.rootSpillPrune,
    family: SyncKindFamily.maintenance,
    liveHost: SyncBound(SyncStageId.rootSpillPrune),
    fileStore: SyncBound(SyncStageId.rootSpillPrune),
  ),
  SyncKind(
    SyncKindId.serviceConfig,
    family: SyncKindFamily.config,
    liveHost: SyncBound(
      SyncStageId.serviceConfigLive,
      endpoint: SyncLiveEndpoint(
        '/api/interconnect/service-config',
        capability: HostCapability.serviceConfig,
      ),
    ),
    fileStore: SyncUnsupported(
      'service config is handed down by an interconnect host; a file store '
      'has no authority to hand it down',
    ),
  ),
  SyncKind(
    SyncKindId.sourceShare,
    family: SyncKindFamily.config,
    liveHost: SyncBound(
      SyncStageId.sourceShareLive,
      endpoint: SyncLiveEndpoint(
        kInterconnectSourceSharePath,
        capability: HostCapability.sourceShare,
      ),
    ),
    fileStore: SyncUnsupported(
      'shared sources are served by an interconnect host; file stores carry '
      'no source catalog',
    ),
  ),
  SyncKind(
    SyncKindId.bookRecovery,
    family: SyncKindFamily.blob,
    liveHost: SyncBound(SyncStageId.bookRecoveryLive),
    fileStore: SyncBound(SyncStageId.bookRecoveryCloud),
  ),
  // 先补回本机丢失的书，再推本机独有的书。
  SyncKind(
    SyncKindId.bookContent,
    family: SyncKindFamily.blob,
    dependsOn: <SyncKindId>{SyncKindId.bookRecovery},
    liveHost: SyncBound(
      SyncStageId.bookContentLive,
      enabledBy: <SyncToggle>{SyncToggle.bookFiles, SyncToggle.mangaFiles},
    ),
    // 文件箱：内容随每本书那一趟走，书文件开关在阶段里逐本看。
    fileStore: SyncBound(SyncStageId.fileBoxBooks),
  ),
  // 书进度紧跟书内容之后（反馈 kM-Gb_Xnu-）：它只依赖上一步把本机独有书推成 host 书，
  // 不等有声书 / 视频文件上传。
  SyncKind(
    SyncKindId.bookProgress,
    family: SyncKindFamily.register,
    dependsOn: <SyncKindId>{SyncKindId.bookContent},
    liveHost: SyncBound(
      SyncStageId.bookProgressLive,
      endpoint: SyncLiveEndpoint(kBookProgressBatchPath),
    ),
    fileStore: SyncBound(SyncStageId.fileBoxBooks),
  ),
  SyncKind(
    SyncKindId.mangaChapterProgress,
    family: SyncKindFamily.register,
    dependsOn: <SyncKindId>{SyncKindId.bookContent},
    liveHost: SyncBound(
      SyncStageId.mangaChapterProgressLive,
      endpoint: SyncLiveEndpoint(kMangaChapterProgressPath),
    ),
    fileStore: SyncUnsupported(
      'the file box carries one book-level progress file per book; chapter '
      'states of chapter-based manga have no file there',
    ),
  ),
  SyncKind(
    SyncKindId.dictionaries,
    family: SyncKindFamily.blob,
    liveHost: SyncBound(
      SyncStageId.dictionariesLive,
      enabledBy: <SyncToggle>{SyncToggle.dictionaries},
    ),
    fileStore: SyncBound(
      SyncStageId.dictionariesCloud,
      enabledBy: <SyncToggle>{SyncToggle.dictionaries},
    ),
  ),
  SyncKind(
    SyncKindId.localAudio,
    family: SyncKindFamily.blob,
    inSweep: false,
    liveHost: SyncBound(SyncStageId.localAudioLive),
    fileStore: SyncBound(SyncStageId.localAudioCloud),
  ),
  SyncKind(
    SyncKindId.fonts,
    family: SyncKindFamily.blob,
    inSweep: false,
    liveHost: SyncBound(SyncStageId.fonts),
    fileStore: SyncBound(SyncStageId.fonts),
  ),
  SyncKind(
    SyncKindId.audiobookFiles,
    family: SyncKindFamily.blob,
    liveHost: SyncBound(
      SyncStageId.audiobookFilesLive,
      enabledBy: <SyncToggle>{SyncToggle.audiobookFiles},
    ),
    fileStore: SyncBound(
      SyncStageId.audiobookPackagesCloud,
      enabledBy: <SyncToggle>{SyncToggle.audiobookFiles},
    ),
  ),
  SyncKind(
    SyncKindId.videoFiles,
    family: SyncKindFamily.blob,
    liveHost: SyncBound(
      SyncStageId.videoFilesLive,
      enabledBy: <SyncToggle>{SyncToggle.videoFiles},
    ),
    fileStore: SyncBound(
      SyncStageId.videoAssetsCloud,
      enabledBy: <SyncToggle>{SyncToggle.videoFiles},
    ),
  ),
  // 视频 / 有声书断点只对 host 也有的条目同步，留在各自文件上传之后：本轮刚推上去的那一项
  // 这一轮就能对上。
  SyncKind(
    SyncKindId.videoProgress,
    family: SyncKindFamily.register,
    liveHost: SyncBound(
      SyncStageId.videoProgressLive,
      after: <SyncKindId>{SyncKindId.videoFiles},
    ),
    fileStore: SyncUnsupported(
      'file stores keep no per-video playback position; positions travel '
      'with the interconnect host only',
    ),
  ),
  SyncKind(
    SyncKindId.audiobookProgress,
    family: SyncKindFamily.register,
    liveHost: SyncBound(
      SyncStageId.audiobookProgressLive,
      after: <SyncKindId>{SyncKindId.audiobookFiles},
    ),
    // 文件箱：有声书断点是每本书文件夹里的 `audioBook_*` 文件，随书那一趟走。
    fileStore: SyncBound(SyncStageId.fileBoxBooks),
  ),
  SyncKind(
    SyncKindId.aggregate,
    family: SyncKindFamily.aggregate,
    liveHost: SyncBound(
      SyncStageId.aggregateLive,
      enabledBy: <SyncToggle>{
        SyncToggle.statistics,
        SyncToggle.favorites,
        SyncToggle.webHistory,
      },
      endpoint: SyncLiveEndpoint('/api/library/aggregate'),
    ),
    // 云通道统计与收藏同源（一个开关代管两族），浏览历史有自己的设备级开关。
    fileStore: SyncBound(
      SyncStageId.aggregateCloud,
      enabledBy: <SyncToggle>{SyncToggle.statistics, SyncToggle.webHistory},
    ),
  ),
  SyncKind(
    SyncKindId.settings,
    family: SyncKindFamily.manifest,
    liveHost: SyncBound(
      SyncStageId.settings,
      enabledBy: <SyncToggle>{SyncToggle.settings},
    ),
    fileStore: SyncBound(
      SyncStageId.settings,
      enabledBy: <SyncToggle>{SyncToggle.settings},
    ),
  ),
  SyncKind(
    SyncKindId.onlineLibrary,
    family: SyncKindFamily.manifest,
    liveHost: SyncBound(
      SyncStageId.onlineLibraryLive,
      endpoint: SyncLiveEndpoint(
        kOnlineLibraryItemsPath,
        capability: HostCapability.onlineItems,
      ),
    ),
    fileStore: SyncBound(SyncStageId.onlineLibraryCloud),
  ),
  // 在线源条目放在合集之前：对端在线条目的行先落到本机，同一轮的合集 / 标签 / 作品图谱
  // 就能把它们认领进去。
  SyncKind(
    SyncKindId.collections,
    family: SyncKindFamily.manifest,
    dependsOn: <SyncKindId>{SyncKindId.onlineLibrary},
    liveHost: SyncBound(
      SyncStageId.collectionsLive,
      endpoint: SyncLiveEndpoint('/api/library/collections'),
    ),
    fileStore: SyncBound(SyncStageId.collectionsCloud),
  ),
  // 标签紧跟合集之后：合集标签按合集自然键解析，要先让合集行落地。
  SyncKind(
    SyncKindId.tags,
    family: SyncKindFamily.manifest,
    dependsOn: <SyncKindId>{SyncKindId.collections},
    liveHost: SyncBound(
      SyncStageId.tagsLive,
      endpoint: SyncLiveEndpoint(
        '/api/library/tags',
        capability: HostCapability.tags,
      ),
    ),
    // 合集清单自带 additive 的 tagNames，缺的是书 / 视频 / 游戏等宿主的标签；云端标签清单
    // 是新的云端文件格式（拍板 design-arch-cloud-tags，归 B2 清单内核一起落）。
    fileStore: SyncUnsupported(
      'file stores carry no tag manifest yet (collection manifests carry '
      'collection tags only); the cloud tag manifest lands with the manifest '
      'kernel',
    ),
  ),
  // 作品图谱按合集自然键 / 书 / 游戏身份解析端点，同样要在合集落地之后。
  SyncKind(
    SyncKindId.mediaLinks,
    family: SyncKindFamily.manifest,
    dependsOn: <SyncKindId>{SyncKindId.collections},
    liveHost: SyncBound(
      SyncStageId.mediaLinksLive,
      endpoint: SyncLiveEndpoint(
        '/api/library/media-links',
        capability: HostCapability.mediaLinks,
      ),
    ),
    fileStore: SyncBound(SyncStageId.mediaLinksCloud),
  ),
  // 刮削元数据紧跟合集之后（合集级作品按自然键解析刚同步出来的合集行）。
  SyncKind(
    SyncKindId.videoMetadata,
    family: SyncKindFamily.manifest,
    dependsOn: <SyncKindId>{SyncKindId.collections},
    liveHost: SyncBound(
      SyncStageId.videoMetadataLive,
      endpoint: SyncLiveEndpoint(
        '/api/library/metadata',
        capability: HostCapability.videoMetadata,
      ),
    ),
    fileStore: SyncUnsupported(
      'scraped video metadata is exchanged with an interconnect host only; '
      'file stores carry no metadata manifest',
    ),
  ),
  // 删除传播放合集之后：本地在库键此刻最稳定，且中断则下轮重跑。
  SyncKind(
    SyncKindId.deletionTombstones,
    family: SyncKindFamily.manifest,
    dependsOn: <SyncKindId>{SyncKindId.collections},
    liveHost: SyncBound(
      SyncStageId.deletionTombstonesLive,
      endpoint: SyncLiveEndpoint(
        '/api/tombstones',
        capability: HostCapability.deletionTombstones,
      ),
    ),
    fileStore: SyncBound(SyncStageId.deletionTombstonesCloud),
  ),
  // 待发制卡跨设备中转：云与互联同走资产层（`__pending_mines__` 命名空间）。
  SyncKind(
    SyncKindId.pendingMines,
    family: SyncKindFamily.maintenance,
    liveHost: SyncBound(SyncStageId.pendingMines),
    fileStore: SyncBound(SyncStageId.pendingMines),
  ),
];

/// 按 id 取描述。
SyncKind syncKindOf(SyncKindId id) => kSyncKinds[id.index];

/// 随全量 sweep 跑的种类（[SyncKind.inSweep]）。
Set<SyncKindId> get kSweepSyncKinds => <SyncKindId>{
  for (final SyncKind kind in kSyncKinds)
    if (kind.inSweep) kind.id,
};

/// host 上有专属端点的种类及其端点（host 的同步路由分派从这里取路径与能力位）。
Map<SyncKindId, SyncLiveEndpoint> get kSyncLiveEndpoints =>
    <SyncKindId, SyncLiveEndpoint>{
      for (final SyncKind kind in kSyncKinds)
        if (kind.liveEndpoint case final SyncLiveEndpoint endpoint)
          kind.id: endpoint,
    };
