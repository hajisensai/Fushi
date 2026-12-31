/// 受管存储区域登记表（架构重构 D1）。
///
/// 「磁盘上哪个目录归 Fushi 管、在哪个根下、叫什么、旧名是什么、归哪个存储类目、
/// 什么性质、随不随数据根搬」是**一个事实**，以前却在 `EnginePaths` / `AppPaths`
/// 白名单 / 存储页类目表 / 书库证据豁免 / `ServerPaths` 五处手写，再靠扫源码的守卫
/// 对齐。现在它只写在这里定义的 [StorageArea] 值上：
///
/// - 引擎定义值类型与 [StorageAreaRegistry]，并持有**两个宿主都有**的区域
///   [EngineStorageArea]（app 与服务端落点逐字节同形：第 3 批 D2-server 把服务端的目录
///   布局收拢到 app 的布局之后，「同一个子系统两个宿主落点不同」这一类不再存在）。只有
///   一个宿主才有的区域由那个宿主用自己的增强枚举实现 [StorageArea]。装配期把它们交给
///   [StorageAreaRegistry]——枚举值就是登记项，新加一个区域只加一个枚举值，不存在
///   「声明了却忘了登记」。
/// - 所有者从自己登记的区域取目录（`EnginePaths.areaDirectory` /
///   `AppPaths.areaDirectory` / [StorageAreaPath.pathUnder]），不再手写
///   `p.join(<根>, '<字面量>')`。
/// - 迁移白名单、存储类目、证据豁免都从登记表派生，不再另写一份。
///
/// 引擎只带 id：类目的标题与图标、确认文案留在 app 层。
library;

export 'package:fushi_core/fushi_core.dart' show StorageRootId;

import 'package:fushi_anki/fushi_anki_core.dart' show kAnkiMediaStagingDirName;
import 'package:fushi_core/fushi_core.dart'
    show ManagedArea, ManagedAreaTable, StorageRootId, kManagedFileRoots;
import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show kInterconnectSyncDataDirName, kInterconnectVideoFingerprintsFileName;
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart'
    show kInterconnectTlsDirName;
import 'package:path/path.dart' as p;

/// 书库正文目录 `fushi_books` 的存量旧名（W2-7：启动就地改名，改名失败时仍可能留在
/// 磁盘上；数据根搬迁、存储页、证据探测都必须继续认它）。
const String kLegacyBooksDirectoryName = 'hoshi_books';

/// resume 目录名（`<documents>/anime_downloads/<这个>`），app 侧派生内置引擎
/// resume 目录与数据根迁移改写 resume 时共用。
const String kEmbeddedTorrentFastResumeDirName = 'resume';

/// 数据目录搬走后，对一批「记着绝对路径的控制文件」做的一次改写；后续步骤失败时整批写回原字节。
abstract interface class DataRootPathRebase {
  Future<void> revert();
}

/// 协议 3 复习库的文件名（与主库 `fushi.db` 同目录；冻结名）。新代迁移后它原位封存、不删。
const String kSrsDatabaseFileName = 'srs.db';

/// 新代复习库的文件名（native/fushi_fsrs/src/store/gen4/files.rs `GEN4_FILE`）。
const String kSrsGen4DatabaseFileName = 'srs4.db';

/// 覆盖还原换下来的本机复习库回退副本的名字前缀（与活库同目录，后接 `<时间>[-序号]`）。
const String kSrsGen4RollbackCopyPrefix =
    '$kSrsGen4DatabaseFileName.pre-restore-';

/// [StorageRootId] 下没登记成区域的直接子项的可删性（枚举本身在 fushi_core，可删性是
/// 存储页的概念，留在引擎）。
extension StorageRootDeletability on StorageRootId {
  /// 这个根下没登记成区域的直接子项的可删性：缓存根 = 纯缓存，其余根 = 不可删
  /// （不知道是谁的东西，只读展示）。通用文件明细的可删性只有两个出处——区域
  /// （[StorageAreaPath.entryDeletability]）和这里，扫描器不自己写。
  StorageEntryDeletability get unregisteredEntryDeletability => wholeRootIsCache
      ? StorageEntryDeletability.cacheBulk
      : StorageEntryDeletability.no;
}

/// 区域里装的东西是什么性质。它决定区域的默认条目可删性
/// （[StorageLifecycleDefaults.defaultDeletability]），所有者可以按条目收紧。
enum StorageLifecycle {
  /// 用户数据：手动封面、导入的着色器 / 字体、登录态、导出物、备份。丢了找不回。
  userData,

  /// 书库内容：书、词典、视频、字幕。每条都有库行，删除只能走拥有者的删除链。
  libraryContent,

  /// 可重新算出来的派生物（任务缓存、识别稿）。
  derived,

  /// 纯缓存 / 暂存：没有任何库行 / 配置 / 用户产物指着，系统随时可能清掉。
  cache,

  /// 能重新下载的资源（模型、运行时）。
  redownloadable,

  /// app 自己的控制状态（引导进度、配对身份、续传元数据）。
  control,
}

/// 一个存储条目（区域下的一个子项 / 一本书 / 一部词典）能不能删、怎么删。
enum StorageEntryDeletability {
  /// 不能从存储页删（只读展示）：用户数据、或只能走拥有者删除链之外的东西。
  no,

  /// 可以删，但必须逐条确认。
  confirm,

  /// 纯缓存：可以逐条删，也进「一键清除全部缓存」。
  cacheBulk,
}

extension StorageLifecycleDefaults on StorageLifecycle {
  /// 区域级默认可删性。只是默认值：条目级判定属于所有者。
  StorageEntryDeletability get defaultDeletability => switch (this) {
    StorageLifecycle.userData => StorageEntryDeletability.no,
    StorageLifecycle.libraryContent => StorageEntryDeletability.no,
    StorageLifecycle.control => StorageEntryDeletability.no,
    StorageLifecycle.derived => StorageEntryDeletability.confirm,
    StorageLifecycle.redownloadable => StorageEntryDeletability.confirm,
    StorageLifecycle.cache => StorageEntryDeletability.cacheBulk,
  };
}

/// 存储类目 id（存储页的分组）。只是 id：标题、图标、说明文案在 app 层。
enum StorageCategoryId {
  /// 书籍与有声书。
  books,

  /// 词典数据（含导入工作目录、推荐包暂存）。
  dictionaries,

  /// 下载 / 抓轨 / 收件箱进来的媒体文件。
  videoDownloads,

  /// 封面与缩略图。
  covers,

  /// 字幕副本。
  subtitles,

  /// 字幕生成任务（ASR 任务缓存与登记产物）。
  subtitleJobs,

  /// 视频着色器与 mpv 脚本。
  shaders,

  /// 自定义字体。
  customFonts,

  /// 网页存档与浏览器数据。
  web,

  /// 导出文件。
  exports,

  /// 本地备份归档。
  backups,

  /// 数据库与内部数据。
  database,

  /// 漫画 OCR 模型。
  ocrModels,

  /// 语音识别 / 语音合成 / 图像等模型与它们的运行时（能重新下载的大件）。
  models,

  /// 缓存与临时文件。
  cache,

  /// 未登记的东西（结构上让漏算无法隐藏）。
  other,
}

/// 一个受管存储区域。宿主用增强枚举实现它（见 [EngineStorageArea]），枚举值即登记项。
abstract interface class StorageArea {
  /// 登记表内唯一的稳定 id（诊断 / 日志用；不是磁盘名）。
  String get id;

  /// 挂在哪个根下。
  StorageRootId get root;

  /// 相对 [root] 的路径，用 `/` 分隔（可多段，如 `torrent/resume`）。通常是目录；
  /// 所有者直接放在根下的单个状态文件（`tts_render_jobs.json` 这类）也登记成区域，
  /// 这时它就是那个文件的名字。
  String get relativePath;

  /// 第一段的存量旧名（只认不写：迁移 / 统计 / 证据探测仍要认它）。只对单段区域有意义。
  List<String> get legacyNames;

  /// 归哪个存储类目。
  StorageCategoryId get category;

  /// 内容性质（决定默认可删性）。
  StorageLifecycle get lifecycle;

  /// 区域级可删性覆盖；null = 用 [lifecycle] 的默认值。只能**收紧**到所有者认可的
  /// 粒度：[StorageEntryDeletability.cacheBulk] 只允许 [StorageLifecycle.cache]
  /// （由 [StorageAreaRegistry] 构造期校验）。
  StorageEntryDeletability? get deletabilityOverride;

  /// 这个区域里有没有东西就算「书库在这个根」的证据。导出目录（冷启动会放
  /// `.nomedia`）、导入工作目录、推荐包暂存这类过程物不算（#4366）。
  bool get countsAsLibraryEvidence;

  /// 数据根迁移把它留在旧根，不带走。
  ///
  /// 只对**共享** documents 根（老扁平布局：documents 根 = 用户自己的 `Documents`）
  /// 起作用：那里的迁移只搬白名单（[StorageAreaRegistry.dataRootDocumentsEntries]）里的
  /// 顶层项，设了它的区域不进白名单。专属根整根搬，根下所有东西都跟着走，与它无关。
  ///
  /// 用在 app 放在书库根的记账物上：书库消失哨兵（它描述的是**这个根**，带到新根就成了
  /// 新根「从来有书」的假证据）、整树覆盖导入留在目标旁边的暂存目录（崩溃残留，下次
  /// 导入开头就清）。只有直接挂在 documents 根下的区域可以设
  /// （[StorageAreaRegistry] 构造期校验）。
  bool get staysBehindOnDataRootMove;
}

/// [StorageArea] 的派生量（全部由字段算出，不另存）。
extension StorageAreaPath on StorageArea {
  /// 随数据根迁移与否：所在的根随数据根走、且区域自己没声明留在旧根
  /// （[StorageArea.staysBehindOnDataRootMove]）。迁移白名单只看这一个量，没有
  /// 「在 documents 根下就都搬」的隐含约定。
  bool get migratesWithDataRoot =>
      root.migratesWithDataRoot && !staysBehindOnDataRootMove;

  /// 区域的默认条目可删性。
  StorageEntryDeletability get entryDeletability =>
      deletabilityOverride ?? lifecycle.defaultDeletability;

  /// [relativePath] 的各段。
  List<String> get segments => relativePath.split('/');

  /// 根下第一段（顶层目录名）。
  String get topLevelName => segments.first;

  /// 根下第一段的全部名字（现名 + 存量旧名）。
  List<String> get topLevelNames => <String>[topLevelName, ...legacyNames];

  /// 是不是直接挂在根下（单段）。多段区域嵌在根下某个目录里面：那个目录要么是另一个
  /// 区域（它才是根下那一项的所有者），要么只是路径上的中间目录。
  bool get isTopLevel => segments.length == 1;

  /// 根下第一段的全部名字在 [rootPath] 下的绝对路径（现名 + 存量旧名）。按根下子项
  /// 认区域的地方（存储页、迁移）用它，不自己拿根拼名字。
  List<String> topLevelPathsUnder(String rootPath) => <String>[
    for (final String name in topLevelNames) p.join(rootPath, name),
  ];

  /// 区域在 [rootPath]（[root] 的绝对路径）下的绝对路径。
  String pathUnder(String rootPath) =>
      p.joinAll(<String>[rootPath, ...segments]);

  /// 存量旧名在 [rootPath] 下的绝对路径（只认不写的那几个：迁移 / 覆盖写旧副本）。
  List<String> legacyPathsUnder(String rootPath) => <String>[
    for (final String name in legacyNames) p.join(rootPath, name),
  ];

  /// 存量调用点的历史字符串形态 `<根>/<相对路径>`：恒用 `/` 拼，不随平台换分隔符。
  ///
  /// 只留给登记表落地前就这样手拼的那几个调用点（上传视频根、有声书音频根、卡片
  /// 来源草稿根）：它们拼出的字符串会原样进持久化（`video_books.video_path` 等），
  /// 在 Windows 上换成 [pathUnder] 的 `\` 就是改了存量路径的存储形态——那属于路径
  /// 存储格式统一（D2），不是登记表这一批能顺手改的。新代码一律用 [pathUnder]；
  /// 调用点数量由 `storage_area_derivation_guard_test.dart` 只减不增地卡住。
  String slashJoinedPathUnder(String rootPath) => '$rootPath/$relativePath';
}

/// 一个宿主的区域登记表。构造期校验，违反约束直接抛 [ArgumentError]
/// （是编程错误，不做静默兜底）。
class StorageAreaRegistry {
  StorageAreaRegistry(Iterable<StorageArea> areas)
    : areas = List<StorageArea>.unmodifiable(areas) {
    _validate(this.areas);
  }

  final List<StorageArea> areas;

  /// 受管文件账本（第 3 批 D3）认的区域表：落在受管根（[kManagedFileRoots]）上的全部区域。
  /// 宿主登记根表时一并交给 fushi_core（`StorageRootTable.managedAreas`），迁移回填与运行期
  /// 账本按它判「这个文件落在哪个区域」；哪一列认哪些区域由路径清单上的账本声明决定。
  late final ManagedAreaTable managedAreas = ManagedAreaTable(<ManagedArea>[
    for (final StorageArea a in areas)
      if (kManagedFileRoots.contains(a.root))
        ManagedArea(a.id, a.root, a.relativePath),
  ]);

  late final Map<String, StorageArea> _byId = <String, StorageArea>{
    for (final StorageArea a in areas) a.id: a,
  };

  /// id 为 [id] 的区域；不在本宿主登记表里为 null。
  StorageArea? byId(String id) => _byId[id];

  /// [root] 下的全部区域。
  Iterable<StorageArea> under(StorageRootId root) =>
      areas.where((StorageArea a) => a.root == root);

  /// [root] 下全部顶层名（现名 + 旧名）。
  Set<String> topLevelNamesUnder(StorageRootId root) => <String>{
    for (final StorageArea a in under(root)) ...a.topLevelNames,
  };

  /// documents 根下随数据根迁移的顶层名全集（数据根迁移白名单 / 迷途库合并 /
  /// 沙盒重定位 / 书库探测的判据）。
  Set<String> get dataRootDocumentsEntries => <String>{
    for (final StorageArea a in under(StorageRootId.documents))
      if (a.migratesWithDataRoot) ...a.topLevelNames,
  };

  /// 迁移白名单（[dataRootDocumentsEntries]）里不算书库证据的顶层名。书库探测只在白名单
  /// 里的顶层项下面找书，所以豁免只对白名单成员有意义（它恒是白名单的子集）；留在旧根的
  /// 记账物不在探测范围里，另见 [libraryRootBookkeepingNames]。
  Set<String> get libraryEvidenceIgnoredDocumentsEntries => <String>{
    for (final StorageArea a in under(StorageRootId.documents))
      if (a.migratesWithDataRoot && !a.countsAsLibraryEvidence)
        ...a.topLevelNames,
  };

  /// app 自己放在书库根的记账物的名字：documents 根下既不算书库证据、也不随数据根
  /// 迁移的顶层项（书库消失哨兵与它写到一半的临时文件、覆盖导入的同级暂存目录）。
  /// 核对「目标里有没有源里没有的书」这类按文件名认书库内容的地方，用它排除这些名字。
  Set<String> get libraryRootBookkeepingNames => <String>{
    for (final StorageArea a in under(StorageRootId.documents))
      if (a.isTopLevel && !a.countsAsLibraryEvidence && !a.migratesWithDataRoot)
        ...a.topLevelNames,
  };

  /// [root] 下归 [category] 的区域，按登记顺序。
  List<StorageArea> inCategory(
    StorageCategoryId category,
    StorageRootId root,
  ) => <StorageArea>[
    for (final StorageArea a in under(root))
      if (a.category == category) a,
  ];

  /// 顶层名的名字空间：桌面 app 上临时根与专属临时根是同一个目录，默认数据根下 support
  /// 根与平台 support 根也是同一个目录，这样的两个根下的顶层项不能重名。
  static StorageRootId _nameSpaceOf(StorageRootId root) => switch (root) {
    StorageRootId.scratch => StorageRootId.temp,
    StorageRootId.platformSupport => StorageRootId.support,
    _ => root,
  };

  static void _validate(List<StorageArea> areas) {
    final Set<String> ids = <String>{};
    final Map<String, StorageArea> paths = <String, StorageArea>{};
    final Map<String, StorageArea> topLevelOwners = <String, StorageArea>{};
    for (final StorageArea a in areas) {
      if (!ids.add(a.id)) {
        throw ArgumentError('duplicate storage area id: ${a.id}');
      }
      final List<String> segments = a.segments;
      for (final String s in segments) {
        if (s.isEmpty || s == '.' || s == '..' || s.contains(r'\')) {
          throw ArgumentError(
            'storage area ${a.id}: bad relativePath "${a.relativePath}"',
          );
        }
      }
      if (a.legacyNames.isNotEmpty && segments.length != 1) {
        throw ArgumentError(
          'storage area ${a.id}: legacyNames only apply to top-level areas',
        );
      }
      for (final String legacy in a.legacyNames) {
        if (legacy.isEmpty || legacy.contains('/') || legacy.contains(r'\')) {
          throw ArgumentError(
            'storage area ${a.id}: bad legacy name "$legacy"',
          );
        }
      }
      final String key = '${a.root.name}:${a.relativePath}';
      final StorageArea? clash = paths[key];
      if (clash != null) {
        throw ArgumentError(
          'storage areas ${clash.id} and ${a.id} both claim $key',
        );
      }
      paths[key] = a;
      if (segments.length == 1) {
        for (final String name in a.topLevelNames) {
          final String nameKey =
              '${_nameSpaceOf(a.root).name}:${name.toLowerCase()}';
          final StorageArea? owner = topLevelOwners[nameKey];
          if (owner != null) {
            throw ArgumentError(
              'storage areas ${owner.id} and ${a.id} both claim top-level '
              '"$name" under ${a.root.name}',
            );
          }
          topLevelOwners[nameKey] = a;
        }
      }
      if (a.staysBehindOnDataRootMove &&
          (a.root != StorageRootId.documents || segments.length != 1)) {
        throw ArgumentError(
          'storage area ${a.id}: only top-level documents areas may stay '
          'behind on a data root move (the whitelist is per top-level entry)',
        );
      }
      if (a.root.wholeRootIsCache && a.lifecycle != StorageLifecycle.cache) {
        throw ArgumentError(
          'storage area ${a.id}: ${a.root.name} is a cache root, only cache '
          'areas may live under it',
        );
      }
      if (a.deletabilityOverride == StorageEntryDeletability.cacheBulk &&
          a.lifecycle != StorageLifecycle.cache) {
        throw ArgumentError(
          'storage area ${a.id}: only cache areas may join bulk cache clearing',
        );
      }
    }
  }
}

/// 两个宿主都有的区域（app 与服务端落点逐字节同形）。服务端存量的旧落点由 v183 宿主
/// 步骤 `d2/layout_server` 一次搬过来（fushi_server `server_layout_step.dart`），之后不再
/// 存在「同一个子系统两个宿主落点不同」的区域。
enum EngineStorageArea implements StorageArea {
  /// EPUB / 漫画解压正文根 `<documents>/fushi_books`。
  epubBooks(
    id: 'epub_books',
    root: StorageRootId.documents,
    relativePath: 'fushi_books',
    legacyNames: <String>[kLegacyBooksDirectoryName],
    category: StorageCategoryId.books,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 有声书音频持久根 `<documents>/audiobooks`。
  audiobooks(
    id: 'audiobooks',
    root: StorageRootId.documents,
    relativePath: 'audiobooks',
    category: StorageCategoryId.books,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 视频封面 `<documents>/video_covers`（`video_books.cover_path` 指着，来源账本
  /// `cover_meta.json` 记着手动封面，BUG-5613：不可逐条裸删；来源是自动截帧的由 app 的
  /// 封面岛 `VideoCoverStorageOwner` 按条目放开，删除走 `releaseAutoFrameVideoCover`）。
  videoCovers(
    id: 'video_covers',
    root: StorageRootId.documents,
    relativePath: 'video_covers',
    category: StorageCategoryId.covers,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 视频外挂字幕副本 `<documents>/video_subtitles`。
  videoSubtitles(
    id: 'video_subtitles',
    root: StorageRootId.documents,
    relativePath: 'video_subtitles',
    category: StorageCategoryId.subtitles,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 云端 / 互联上传的视频 `<documents>/remote_videos`（app 与服务端的上传视频根）。
  remoteVideos(
    id: 'remote_videos',
    root: StorageRootId.documents,
    relativePath: 'remote_videos',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 选择器临时副本的持久落点 `<support>/imported_videos`（BUG-2863）。
  pickedVideoCopies(
    id: 'imported_videos',
    root: StorageRootId.support,
    relativePath: 'imported_videos',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 字幕生成任务根 `<support>/asr_jobs`（视频 / 音乐字幕管线、上游转录任务）。
  asrJobs(
    id: 'asr_jobs',
    root: StorageRootId.support,
    relativePath: 'asr_jobs',
    category: StorageCategoryId.subtitleJobs,
    lifecycle: StorageLifecycle.derived,
  ),

  /// 语音识别模型 `<support>/asr_models/<模型包 id>`。目录由上游 `fushi_subtitles` 的
  /// `AsrModelStore` / `MossModelStore` 派生（本仓只登记名字）；转写进行中模型被进程占着，
  /// 删除走模型管理自己的入口，存储页不放开。
  asrModels(
    id: 'asr_models',
    root: StorageRootId.support,
    relativePath: 'asr_models',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 语音识别运行时 `<support>/asr_runtimes/<版本>`（同 [asrModels]：上游派生，只登记名字）。
  asrRuntimes(
    id: 'asr_runtimes',
    root: StorageRootId.support,
    relativePath: 'asr_runtimes',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 本机 OCR 模型根 `<support>/ocr_models`（各模型落在它下面的兄弟目录）。
  ocrModels(
    id: 'ocr_models',
    root: StorageRootId.support,
    relativePath: 'ocr_models',
    category: StorageCategoryId.ocrModels,
    lifecycle: StorageLifecycle.redownloadable,
  ),

  /// 蓝光 AACS 密钥库的本机副本 `<support>/aacs/keydb.cfg`（用户提供的密钥库拷进来）。
  aacs(
    id: 'aacs',
    root: StorageRootId.support,
    relativePath: 'aacs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 动画刮削的离线目录 `<support>/video_metadata`（AniDB 标题库、Fribb 对照表）。
  /// 能重新下载，但 AniDB 一天只许拉一次标题库——删了会撞限流，不放开删除。
  videoMetadata(
    id: 'video_metadata',
    root: StorageRootId.support,
    relativePath: 'video_metadata',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// AniDB 单部作品的应答缓存 `<support>/anidb_anime`（限流下不能随便重取，同上）。
  anidbAnime(
    id: 'anidb_anime',
    root: StorageRootId.support,
    relativePath: 'anidb_anime',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 刮削补扫账本 `<support>/video_scrape_sweep_ledger.json`（单个状态文件）。
  videoScrapeSweepLedger(
    id: 'video_scrape_sweep_ledger',
    root: StorageRootId.support,
    relativePath: 'video_scrape_sweep_ledger.json',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 复习库 `<support>/srs4.db`（`SrsStorage`，Rust 内核持有连接；`-wal` / `-shm` 等
  /// 伴生文件由 SQLite 自己放在旁边）。
  srsDatabase(
    id: 'srs_database',
    root: StorageRootId.support,
    relativePath: kSrsGen4DatabaseFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 封存的协议 3 复习库 `<support>/srs.db`（迁移来源，只读不写）。
  srsLegacyDatabase(
    id: 'srs_legacy_database',
    root: StorageRootId.support,
    relativePath: kSrsDatabaseFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 复习调度 RWKV `<support>/srs_rwkv`：`models/`（可重新下载）与各 Profile 的
  /// `state*/`、`model_size`（算出来的状态与用户选择）混放，区域级不放开删除。
  srsRwkv(
    id: 'srs_rwkv',
    root: StorageRootId.support,
    relativePath: 'srs_rwkv',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// GPT-SoVITS 本地引擎的默认安装目录 `<support>/gpt_sovits`。安装物能重新下载，
  /// 但目录里还有用户训练 / 放进去的模型，由引擎自己的卸载入口管，存储页不放开删除。
  gptSovits(
    id: 'gpt_sovits',
    root: StorageRootId.support,
    relativePath: 'gpt_sovits',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// Irodori-TTS 本地引擎的默认安装目录 `<support>/irodori_tts`（同 [gptSovits]）。
  irodoriTts(
    id: 'irodori_tts',
    root: StorageRootId.support,
    relativePath: 'irodori_tts',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// VOICEVOX 系本地引擎（VOICEVOX / AivisSpeech）的默认安装根 `<support>/tts_engines`
  /// （同 [gptSovits]）。
  ttsEngines(
    id: 'tts_engines',
    root: StorageRootId.support,
    relativePath: 'tts_engines',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 复习卡片的媒体与卡片样式 `<support>/srs_media/<profile>`（卡片指着，用户数据）。
  srsMedia(
    id: 'srs_media',
    root: StorageRootId.support,
    relativePath: 'srs_media',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 还没送达 Anki 的待发制卡队列 `<support>/pending_mine_queue`（丢了就丢卡）。
  pendingMineQueue(
    id: 'pending_mine_queue',
    root: StorageRootId.support,
    relativePath: 'pending_mine_queue',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 互联 host 代跑任务（ASR 等）的输入 / 产物 `<support>/host_jobs`（任务在跑时占着，
  /// 不放开删除）。
  hostJobs(
    id: 'host_jobs',
    root: StorageRootId.support,
    relativePath: 'host_jobs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 内置 Anki 同步客户端的集合与媒体 `<support>/anki_sync`。
  ankiSync(
    id: 'anki_sync',
    root: StorageRootId.support,
    relativePath: 'anki_sync',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 有声书 / 漫画有声的选角与台本 `<support>/tts_cast`（用户做的）。
  ttsCast(
    id: 'tts_cast',
    root: StorageRootId.support,
    relativePath: 'tts_cast',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 漫画有声成品 `<support>/manga_audio/<书>`。
  mangaAudio(
    id: 'manga_audio',
    root: StorageRootId.support,
    relativePath: 'manga_audio',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 漫画广播剧轨 `<support>/manga_drama/<书>`。
  mangaDrama(
    id: 'manga_drama',
    root: StorageRootId.support,
    relativePath: 'manga_drama',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 排行榜的本机状态 `<support>/leaderboard/profile_<id>.*`（身份 / 上传标记）。
  leaderboard(
    id: 'leaderboard',
    root: StorageRootId.support,
    relativePath: 'leaderboard',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 漫画分格检测模型 `<support>/manga_panel_detector`（开着的书持有检测器，不放开删除）。
  mangaPanelDetector(
    id: 'manga_panel_detector',
    root: StorageRootId.support,
    relativePath: 'manga_panel_detector',
    category: StorageCategoryId.models,
    lifecycle: StorageLifecycle.redownloadable,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 远端 / 流式曲目落成本地文件的缓存 `<专属临时根>/fushi_music_streams`
  /// （`MusicStreamMaterializer`，按内容键命名，缺了重取）。
  musicStreamsTemp(
    id: 'music_streams_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_music_streams',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 音乐专辑封面 `<documents>/music_covers/<发行 MBID>.jpg`（`music_albums.cover_path` 指着）。
  /// 扫描远程封面缓存与刮削封面共用同一落点（app 与无头服务端相同）。
  musicCovers(
    id: 'music_covers',
    root: StorageRootId.documents,
    relativePath: 'music_covers',
    category: StorageCategoryId.covers,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 主题曲与 MV 声纹识别抽出来的音频片段 `<专属临时根>/fushi_theme_song`。
  themeSongTemp(
    id: 'theme_song_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_theme_song',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 音乐声纹识别解码出来的 PCM 中间文件 `<专属临时根>/fushi_music_acoustid`。
  musicAcoustidTemp(
    id: 'music_acoustid_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_music_acoustid',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 视频内封字幕抽出来的文件缓存 `<专属临时根>/fushi_vsub_cache/<视频键>`
  /// （`video_subtitle_source.dart`，缺了重抽）。
  videoSubtitleExtractTemp(
    id: 'video_subtitle_extract_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_vsub_cache',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 互联 host 替对端取在线漫画页图的缓存 `<专属临时根>/fushi_interconnect_manga`
  /// （`OnlineMangaHostReader`）。
  interconnectMangaTemp(
    id: 'interconnect_manga_temp',
    root: StorageRootId.scratch,
    relativePath: 'fushi_interconnect_manga',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 制卡时交给 Anki 的媒体暂存 `<专属临时根>/anki-media`（词典外字图、单词发音；
  /// Android 上它必须在 FileProvider 声明过的根里，见 `provider_paths.xml`）。目录名在
  /// fushi_anki（它在登记表之下，引用不到区域）。
  ankiMediaStaging(
    id: 'anki_media_staging',
    root: StorageRootId.scratch,
    relativePath: kAnkiMediaStagingDirName,
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 互联 host 的 WebDAV 根与配对身份 `<support>/sync-data`（`FushiSyncServer` 的基目录
  /// 是 support 根本身，它在里面拼 `sync-data`）。
  interconnectSyncData(
    id: 'interconnect_sync_data',
    root: StorageRootId.support,
    relativePath: kInterconnectSyncDataDirName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 互联 host 的远程漫画 OCR 任务 `<support>/manga_ocr_jobs`（上传的页图，按 TTL 自己
  /// 回收；任务在跑时占着，不放开删除）。
  mangaOcrJobs(
    id: 'manga_ocr_jobs',
    root: StorageRootId.support,
    relativePath: 'manga_ocr_jobs',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 互联 host 的 TLS 自签身份 `<support>/sync-tls`（证书 + 私钥，`FushiTlsIdentityStore`；
  /// 丢了已配对设备钉扎的指纹就对不上）。
  interconnectTlsIdentity(
    id: 'interconnect_tls_identity',
    root: StorageRootId.support,
    relativePath: kInterconnectTlsDirName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 互联 host 给库里视频算的来源指纹表 `<support>/video_fingerprints.json`
  /// （`VideoFingerprintStore`，单个状态文件；缺了重算，但重算要把视频读一遍，不放开删除）。
  videoFingerprints(
    id: 'video_fingerprints',
    root: StorageRootId.support,
    relativePath: kInterconnectVideoFingerprintsFileName,
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.derived,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 互联 host 截屏识字的工作目录 `<support>/screen_ocr`（`ScreenOcrHost`：收到的截图与
  /// 识别中间物，请求在跑时占着，不放开删除）。
  screenOcr(
    id: 'screen_ocr',
    root: StorageRootId.support,
    relativePath: 'screen_ocr',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  ),

  /// 互联 host 图形字幕（PGS / VobSub / DVB）整轨导出的缓存
  /// `<temp>/fushi_graphic_sub_tracks`（`InterconnectGraphicSubtitleExporter`，缺了重抽）。
  graphicSubTracks(
    id: 'graphic_sub_tracks',
    root: StorageRootId.temp,
    relativePath: 'fushi_graphic_sub_tracks',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 文件内容哈希（SHA-256）缓存 `<appCache>/content_hash_cache.json`
  /// （`FileContentHashCache`，单个文件；按绝对路径记，缺了重算）。
  contentHashCache(
    id: 'content_hash_cache',
    root: StorageRootId.appCache,
    relativePath: 'content_hash_cache.json',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 本地 AI 文本占位表，用户手工维护。
  settingMap(
    id: 'setting_map',
    root: StorageRootId.support,
    relativePath: 'setting-map.tsv',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.userData,
  ),

  /// 内容指纹的本机密钥 `<support>/private-fingerprint.key`（`PrivateFingerprint`）。不进备份
  /// 与同步；丢了重新生成，以前给出去的指纹作废。
  privateFingerprintKey(
    id: 'private_fingerprint_key',
    root: StorageRootId.support,
    relativePath: 'private-fingerprint.key',
    category: StorageCategoryId.database,
    lifecycle: StorageLifecycle.control,
  ),

  /// 词典资源根 `<documents>/dictionaryResources`（每部词典一个子目录，有库行）。
  dictionaryResources(
    id: 'dictionary_resources',
    root: StorageRootId.documents,
    relativePath: 'dictionaryResources',
    category: StorageCategoryId.dictionaries,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 词典过滤器 / 索引缓存 `<appCache>/fushidicts`（缺了重建）。
  dictionaryFilterCache(
    id: 'fushidicts_cache',
    root: StorageRootId.appCache,
    relativePath: 'fushidicts',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
  ),

  /// 下载页「手动添加任务」的 .torrent 元数据 `<documents>/manual_torrents`（随任务长期
  /// 持久化）。
  manualTorrents(
    id: 'manual_torrents',
    root: StorageRootId.documents,
    relativePath: 'manual_torrents',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.control,
  ),

  /// 内置下载引擎的**默认**落盘根 `<documents>/anime_downloads/content`（下载下来的视频，
  /// 有库行 / 任务指着；库里存成 `fushi-root://downloads/…`，`downloads` 根默认指这里）。
  /// app 上它嵌在下载数据根 `anime_downloads` 里（根下那一项归 app 的 `animeDownloads`）。
  downloadSaveRoot(
    id: 'download_save_root',
    root: StorageRootId.documents,
    relativePath: 'anime_downloads/content',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// 内置 torrent 引擎的 fastResume 目录 `<documents>/anime_downloads/resume`（续传元数据；
  /// 借本机引擎的远程任务租约 `peer_leases.json` 落在它的上一级）。
  torrentFastResume(
    id: 'torrent_fast_resume',
    root: StorageRootId.documents,
    relativePath: 'anime_downloads/$kEmbeddedTorrentFastResumeDirName',
    category: StorageCategoryId.videoDownloads,
    lifecycle: StorageLifecycle.control,
  ),

  /// 本地音频库（查词发音）的库副本目录 `<support>/local_audio`（`local_audio_<时间戳>.db`，
  /// 登记在偏好 `local_audio_dbs`；服务端只做存储中转，见 `LocalAudioLibraryStore`）。
  localAudioLibraries(
    id: 'local_audio_libraries',
    root: StorageRootId.support,
    relativePath: 'local_audio',
    category: StorageCategoryId.dictionaries,
    lifecycle: StorageLifecycle.libraryContent,
  ),

  /// EPUB 插图索引缓存 `<support>/epub_image_index/<sha1>.json`：按解压目录内容算出来的
  /// 派生物，缺了现算。读 / 替换 / 删除走目录里的锁文件互斥（BUG-3519），所以**不是**
  /// 「删路径」就能删的东西——区域级只读，条目枚举与清空原语由所有者给
  /// （`measureEpubImageIndexCache` / `clearEpubImageIndexCache`：锁文件不是条目，清空
  /// 在排他锁里做），存储页经所有者逐条确认删除、不进一键清缓存。
  epubImageIndex(
    id: 'epub_image_index',
    root: StorageRootId.support,
    relativePath: 'epub_image_index',
    category: StorageCategoryId.cache,
    lifecycle: StorageLifecycle.cache,
    deletabilityOverride: StorageEntryDeletability.no,
  );

  const EngineStorageArea({
    required this.id,
    required this.root,
    required this.relativePath,
    required this.category,
    required this.lifecycle,
    this.legacyNames = const <String>[],
    this.deletabilityOverride,
  });

  @override
  final String id;
  @override
  final StorageRootId root;
  @override
  final String relativePath;
  @override
  final List<String> legacyNames;
  @override
  final StorageCategoryId category;
  @override
  final StorageLifecycle lifecycle;
  @override
  final StorageEntryDeletability? deletabilityOverride;

  /// 引擎区域装的都是书库内容 / 派生物，全部算书库证据。
  @override
  bool get countsAsLibraryEvidence => true;

  /// 引擎区域都随所在的根走。
  @override
  bool get staysBehindOnDataRootMove => false;
}

/// 整树覆盖导入（备份恢复把归档里的一棵目录树换进某个区域）放在**目标区域旁边**的
/// 同级暂存目录。目标与暂存同目录，换入是同盘改名。
///
/// 后缀只写在这里：导入方用 [siblingOf] 拼暂存路径，登记表用 [TreeImportStagingArea]
/// 把同一个名字登记成区域，两边不会各写一份。
enum TreeImportStaging {
  /// 解出来、还没换入的新树 `<目标>.import-tmp`。
  staged(suffix: '.import-tmp', idSuffix: 'import_tmp'),

  /// 换入时挪到一边的旧树 `<目标>.import-old`（新树没落位就挪回去）。
  aside(suffix: '.import-old', idSuffix: 'import_old');

  const TreeImportStaging({required this.suffix, required this.idSuffix});

  /// 接在目标目录名后面的后缀（冻结名：升级前崩溃留下的残留仍要认得、清得掉）。
  final String suffix;

  /// 登记 id 里的后缀。
  final String idSuffix;

  /// [targetPath]（目标目录的路径，绝对或相对都行）对应的暂存目录路径。
  String siblingOf(String targetPath) => '$targetPath$suffix';
}

/// [target] 区域的一个覆盖导入暂存目录（[TreeImportStaging]）登记成的区域：与目标同根、
/// 同类目，名字是目标的路径加后缀。里面是导入中途的半成品 / 被换下的旧树，正常流程自己
/// 清掉，崩溃留下的由下一次导入开头清——存储页只读展示，不算书库证据，也不随数据根迁移
/// （目标在 documents 根顶层时；别的落点整体跟着所在的根 / 外层目录走）。
class TreeImportStagingArea implements StorageArea {
  const TreeImportStagingArea(this.target, this.staging);

  /// [target] 的全部暂存目录。
  static List<TreeImportStagingArea> allOf(StorageArea target) =>
      <TreeImportStagingArea>[
        for (final TreeImportStaging s in TreeImportStaging.values)
          TreeImportStagingArea(target, s),
      ];

  final StorageArea target;
  final TreeImportStaging staging;

  @override
  String get id => '${target.id}.${staging.idSuffix}';
  @override
  StorageRootId get root => target.root;
  @override
  String get relativePath => staging.siblingOf(target.relativePath);
  @override
  List<String> get legacyNames => const <String>[];
  @override
  StorageCategoryId get category => target.category;
  @override
  StorageLifecycle get lifecycle => StorageLifecycle.control;
  @override
  StorageEntryDeletability? get deletabilityOverride => null;
  @override
  bool get countsAsLibraryEvidence => false;
  @override
  bool get staysBehindOnDataRootMove =>
      target.root == StorageRootId.documents && target.isTopLevel;

  // 值相等：同一个目标的同一个暂存目录就是同一个登记项（可以当 Set / Map 的键）。
  @override
  bool operator ==(Object other) =>
      other is TreeImportStagingArea &&
      other.target == target &&
      other.staging == staging;

  @override
  int get hashCode => Object.hash(target, staging);
}
