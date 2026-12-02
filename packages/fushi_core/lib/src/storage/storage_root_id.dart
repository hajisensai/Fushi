/// 存储根的封闭枚举（架构重构 D1 落地于 fushi_engine `storage_area.dart`，第 3 批 P0
/// 下沉到本包：逻辑路径值类型 `StoredPath` 与 v183 迁移都在 fushi_core，必须能直接
/// 引用根 id）。`StorageRootId.name` 是逻辑路径文本形态 `fushi-root://<name>/<rel>`
/// 里的根 id，**冻结**：改名等于改持久化格式。
///
/// 只放根本身的事实；区域登记、可删性派生等仍在 fushi_engine（`storage_area.dart`
/// 原样 re-export 本枚举，并以扩展补上 `unregisteredEntryDeletability`）。
library;

/// 区域挂在哪个根下。根的绝对路径由宿主解析（app：`AppPaths`；服务端：`ServerPaths`）。
enum StorageRootId {
  /// 内容 / 书库根（数据根的 documents 半边；老安装扁平布局下 = 共享的用户 Documents）。
  documents(migratesWithDataRoot: true, wholeRootIsCache: false),

  /// 数据库 / 模型根（数据根的 support 半边）。它搬不搬由迁移请求整体决定
  /// （BUG-1188：默认根迁移时数据库留在原地），区域自己不单独决定。
  support(migratesWithDataRoot: true, wholeRootIsCache: false),

  /// 平台的 Application Support 目录本身（`getApplicationSupportDirectory()`）。默认
  /// 数据根下它与 [StorageRootId.support] 是同一个目录；用户把数据根搬到别处后 [StorageRootId.support] 跟着走，
  /// 这里的东西（诊断日志、制卡暂存、桌面小组件封面…）**留在原地**——它们从来不经
  /// 数据根解析，也不参与数据根迁移。无头服务端没有这个根。
  platformSupport(migratesWithDataRoot: false, wholeRootIsCache: false),

  /// 临时根。app：移动端是 `getTemporaryDirectory()`（沙盒里的缓存目录，系统托管），
  /// 桌面端就是 [StorageRootId.scratch]（系统临时目录全系统共享，Fushi 只用自己的独占子目录）；
  /// 无头服务端：`<data_dir>/tmp`。
  temp(migratesWithDataRoot: false, wholeRootIsCache: true),

  /// Fushi 专属的工作临时根（fushi_core `scratchRootDirectory()`，D5）：桌面 = 系统
  /// 临时目录下的独占子目录 `fushi_scratch`；移动端 = 系统临时目录本身（已在沙盒里，
  /// 系统托管）。只靠 `dart:io` 同步求出、任何 isolate 一致，所以两个宿主同一个落点，
  /// 不经宿主解析。名字固定的临时目录登记成它下面的区域（`appScratchDirectory`）；
  /// 一次性工作目录（`createScratchTemp`）直接建在根下，不登记，按纯缓存算。
  ///
  /// 桌面 app 上它与 [StorageRootId.temp] 是同一个目录，所以两个根下的顶层名共用一个名字空间
  /// （fushi_engine `StorageAreaRegistry` 构造期校验）。
  scratch(migratesWithDataRoot: false, wholeRootIsCache: true),

  /// 本 app 专属缓存根（`getApplicationCacheDirectory()`）。
  appCache(migratesWithDataRoot: false, wholeRootIsCache: true),

  /// 用户可见的导出基目录（Android 外部 app 专属目录 / iOS「文件」App 可见的
  /// Documents / 桌面平台 Documents）。直连平台目录，刻意**不**随数据根走：
  /// 那里放的是交给用户的导出物，搬走反而与读写方脱节。
  userExports(migratesWithDataRoot: false, wholeRootIsCache: false),

  /// 无头服务端的 `data_dir` 本身（`interconnect/`、`logs/` 挂在这里）。app 没有这个根。
  hostData(migratesWithDataRoot: false, wholeRootIsCache: false),

  /// Android 上未被选为锚点的那个书库候选根（`AppPaths.androidStrayLibraryRoot`，第 3 批
  /// D2，设计 §3.1）：落在落选根里的散书在逻辑路径里有可表达的形态
  /// （`fushi-root://androidAltDocuments/<rel>`），散书合并 = 搬文件 + 只把这批行的根改成
  /// [StorageRootId.documents]。只有 Android app、且确有落选根时才登记；不挂任何区域。
  androidAltDocuments(migratesWithDataRoot: false, wholeRootIsCache: false),

  /// 下载根（第 3 批 D2，设计 §3.1）：用户在设置里选的下载目录（偏好
  /// `download_save_root`，它自己存成逻辑路径），没选时是宿主给的默认下载目录（app：
  /// `<documents>/anime_downloads/content`）。随根搬的下载域
  /// （[kDownloadsRootTopLevelEntries]）存 `fushi-root://downloads/<rel>`，换下载根 = 搬这些域、
  /// 库不动；不随根搬的（torrent、发现页暂存）不归这个根。它的定义在库里，所以不经 `AppPaths.rootDirectory` /
  /// `EnginePaths.rootDirectory` 解析，只经根注册表（fushi_core `buildStoredPathMapper`）；
  /// 不挂任何区域。
  downloads(migratesWithDataRoot: false, wholeRootIsCache: false);

  const StorageRootId({
    required this.migratesWithDataRoot,
    required this.wholeRootIsCache,
  });

  /// 挂在这个根下的区域是否随数据根迁移。
  final bool migratesWithDataRoot;

  /// 整个根都是缓存 / 暂存（系统随时可能清掉它，里面没有任何库行 / 配置 / 用户产物
  /// 指着的东西）。只有这种根下**没登记成区域**的东西可以进「一键清除全部缓存」
  /// （fushi_engine `StorageRootDeletability.unregisteredEntryDeletability`）；挂在它下面的区域也只能是
  /// fushi_engine `StorageLifecycle.cache`（fushi_engine `StorageAreaRegistry` 构造期校验）。
  final bool wholeRootIsCache;
}

/// [StorageRootId.downloads] 覆盖的顶层域（小写目录名，磁盘持久化名，冻结）：在线漫画
/// `manga` 与在线音源插件曲目 `music`。换下载根时只有它们随根搬（app `DownloadLayout`
/// 的可搬域从这里派生）；torrent（做种中的任务由引擎持有句柄）与发现页下载（导入前暂存）
/// 留在原处，所以它们的路径不归下载根（`StorageRootTable.scopeOf`）。
const Set<String> kDownloadsRootTopLevelEntries = <String>{'manga', 'music'};
