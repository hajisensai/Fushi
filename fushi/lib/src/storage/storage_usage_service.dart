import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, scratchRootDirectory, runIsolateWithRoots;
import 'package:fushi_engine/storage/storage_ledger_view.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_scanner.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

export 'package:fushi_engine/storage/storage_tree_walk.dart'
    show StorageChild, treeBytesSync;
export 'package:fushi_engine/storage/storage_ledger_view.dart'
    show StorageLedgerEntry, StorageLedgerView;
export 'package:fushi_engine/storage/storage_usage.dart';
export 'package:fushi_engine/storage/storage_usage_snapshot_service.dart'
    show StorageUsageFreshness;

/// app 的存储占用服务（设置 → 存储、控制通道 `storage.cli.*`、管理接口
/// `/api/admin/storage/usage`）。
///
/// 模型、扫描算法、占用快照都在 fushi_engine `storage/`（无头服务端用的是同一套）；这里
/// 只做 app 的装配：登记表（`kAppStorageAreas`）、各个根在哪（[AppPaths]）、哪些缓存根
/// 整个属于 Fushi（[resolveStorageCacheRoots]）。
///
/// **三个出口共用 [shared] 这一个实例**——也就是同一份占用快照：设置页扫过之后控制通道
/// 立刻 `ls` 不会再走一遍盘，在页面里删掉一条之后别的出口看到的也是删过的结果。测试自己
/// 构造实例并注入根目录。
class StorageUsageService {
  StorageUsageService({
    Future<Directory> Function()? documentsRoot,
    Future<Directory> Function()? supportRoot,
    Future<Directory> Function()? platformSupportRoot,
    Future<List<Directory>> Function()? cacheRoots,
    Future<bool> Function()? documentsRootIsFushiOwned,
    Future<List<Directory>> Function()? sharedDocumentsRoots,
    StorageIsolateRunner? isolateRunner,
  }) : _run = isolateRunner ?? runIsolateWithRoots {
    _snapshots = StorageUsageSnapshotService(
      StorageUsageHost(
        areas: kAppStorageAreas,
        documentsRoot: documentsRoot ?? AppPaths.documentsRootDirectory,
        supportRoot: supportRoot ?? AppPaths.supportRootDirectory,
        // 注入了 support 根（测试 / 无平台通道的调用方）却没给平台目录时，两者按同一个
        // 目录处理——默认数据根下本来就是。
        platformSupportRoot:
            platformSupportRoot ??
            supportRoot ??
            (() => AppPaths.rootDirectory(StorageRootId.platformSupport)),
        cacheRoots: cacheRoots ?? _defaultCacheRoots,
        documentsRootIsOwned:
            documentsRootIsFushiOwned ?? AppPaths.documentsRootIsFushiOwned,
        sharedDocumentsRoots:
            sharedDocumentsRoots ?? _defaultSharedDocumentsRoots,
        run: _run,
        ledger: () async => _ledgerSource?.call(),
      ),
    );
  }

  /// 这一代库的受管文件账本快照（[attachManagedLedger]）；没接时账本区域也整树测量。
  Future<StorageLedgerView> Function()? _ledgerSource;

  /// 受管文件账本登记的区域（书、有声书持久目录、视频封面 / 字幕副本、游戏封面）的占用
  /// 改读这一代库的账本（BUG-5818）：明细按属主取账本条目、字节取账本记的，还没测过的
  /// 由快照里的 `requestMeasure` 唤醒回收器对账去补。app 传这一代回收器的
  /// `ManagedFileKeeper.storageView`；本代关闭时 [detachManagedLedger]。
  void attachManagedLedger(final Future<StorageLedgerView> Function() source) {
    _ledgerSource = source;
  }

  /// 撤掉 [attachManagedLedger] 接上的 [source]（那一代库连接要关了）。之后账本区域整树
  /// 走盘：账本给的字节从不写进占用快照（`storage_usage_scanner.dart`），不会被沿用。
  ///
  /// 只在当前接着的还是 [source] 时才撤：库会话切换时新一代可能先接上、旧一代后撤，
  /// 不能把新一代的账本撤掉（同一实例同一方法的 tear-off 相等，app 传回 attach 时那个）。
  void detachManagedLedger(final Future<StorageLedgerView> Function() source) {
    if (_ledgerSource == source) _ledgerSource = null;
  }

  /// 让这一代回收器补量账本里待测的条目（`ManagedFileKeeper.requestMeasure`）：账本字节
  /// 沿用到属主行变动为止，属主行一写库触发器就把它清成待测。返回是否改了账本——改了就
  /// 再取一次 [report]（存储页据此在测量写回后自动重读）。没接账本返回 false。
  Future<bool> measureManagedLedger() async {
    final StorageLedgerView? view = await _ledgerSource?.call();
    return view == null ? false : view.requestMeasure();
  }

  /// 生产代码共用的实例（见类注释）。
  static final StorageUsageService shared = StorageUsageService();

  late final StorageUsageSnapshotService _snapshots;
  final StorageIsolateRunner _run;

  /// documents 根**之外**、但整个归 app 的根（拍板台 nLXhu0d7gV）：iOS 书库搬出平台
  /// Documents 后，Documents 本身（导入收件箱、剪辑导出 `video_clips`、Hibiki 导出）
  /// 不再落在任何类目里。它的直接子项全部进「其他未归类」（BUG-1905 的兜底口径）。
  static Future<List<Directory>> _defaultSharedDocumentsRoots() async =>
      Platform.isIOS
      ? <Directory>[await AppPaths.importInboxDirectory()]
      : const <Directory>[];

  /// BUG-1905：要统计的缓存/临时根。判据与理由见 [resolveStorageCacheRoots]。
  static Future<List<Directory>> _defaultCacheRoots() =>
      resolveStorageCacheRoots(
        platform: Platform.isIOS || Platform.isAndroid
            ? StorageCacheRootPlatform.sandboxedMobile
            : StorageCacheRootPlatform.desktop,
        tempRoot: AppPaths.tempRootDirectory,
        scratchRoot: scratchRootDirectory,
        appCacheRoot: AppPaths.appCacheRootDirectory,
      );

  /// 最近一次产出的报告；还没扫过为 null。
  StorageUsageReport? get latest => _snapshots.latest;

  /// 书库的磁盘测量交给主库的更新流失效（[StorageUsageSnapshotService.track]）。
  ///
  /// 解压正文 / 漫画页图、有声书音频、词典资源是文件数最多的三个区域，也是每次打开
  /// 存储页最不该重走的；往这三个区域里添 / 删东西的每条路径（导入、下载、删除、同步
  /// 落盘）都要写主库，所以取最宽的口径：**主库任何一张表有写入**就当它们可能变了
  /// （不点名哪几张表——点名就得跟着每个新写入方补）。别的区域（缓存、临时、下载中的
  /// 视频、导入工作目录）没有这样一条能兜住全部写入方的通知，一律每次重量。
  /// 订阅跟着这一代库连接走：开库时接上，关库开始时 [untrackLibraryChanges]（之后回到
  /// 「全部每次重量」，直到下一代接上）。
  void trackLibraryChanges(final FushiDatabase db) {
    _snapshots.track(<StorageArea>{
      EngineStorageArea.epubBooks,
      EngineStorageArea.audiobooks,
      EngineStorageArea.dictionaryResources,
    }, db.tableUpdates());
  }

  /// 撤掉 [trackLibraryChanges] 的订阅（这一代库连接要关了）。
  Future<void> untrackLibraryChanges() => _snapshots.untrackAll();

  /// 当前的占用报告（全部类目）。[freshness] 见 [StorageUsageFreshness]：默认沿用有
  /// 所有者负责失效的类目（[trackLibraryChanges]）、其余重新量；手动刷新传
  /// [StorageUsageFreshness.rescan]；经本服务删除之后紧接着的重读传
  /// [StorageUsageFreshness.reuse]（只补被失效的区域）。
  ///
  /// 条目由 [owners] 里的所有者枚举。[onCategory]：量完一个类目交出一个。
  /// [onEnumerateError] 非 null 时，某个所有者枚举失败只上报、该所有者这一轮没有条目；
  /// null = 原样抛出。
  Future<StorageUsageReport> report({
    required final StorageOwners owners,
    final StorageUsageFreshness freshness =
        StorageUsageFreshness.remeasureUntracked,
    final void Function(StorageCategoryUsage category)? onCategory,
    final void Function(Object error)? onEnumerateError,
  }) => _snapshots.report(
    owners: owners,
    freshness: freshness,
    onCategory: onCategory,
    onEnumerateError: onEnumerateError,
  );

  /// 删一条明细：删之前只对这一条的路径再 stat 一次，删完只失效受影响的区域
  /// （[StorageUsageSnapshotService.deleteEntry]）。
  Future<StorageEntryDeleteOutcome> deleteEntry(
    final StorageEntryUsage entry,
  ) => _snapshots.deleteEntry(entry);

  /// [paths] 在盘上变了（存储页之外的删除 / 写入）：失效受影响的区域。
  void invalidate(final Iterable<String> paths) => _snapshots.invalidate(paths);

  /// 整份快照作废（一键清缓存、专用按钮删着色器这类不经明细的改动之后）。
  void invalidateAll() => _snapshots.invalidateAll();

  /// 随包组件占用（桌面端安装目录内、随安装包携带；**只展示不可删**——
  /// 更新 = 安装器整体重写安装目录，删掉的必然回来）。移动端返回空。
  Future<List<BundledComponentUsage>> scanBundledComponents() async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return const <BundledComponentUsage>[];
    }
    final String exeDir = File(Platform.resolvedExecutable).parent.path;
    // 已知的可选大件；不存在的项直接不出现（不显示 0 字节噪音行）。
    // voice_hook / galgame_helper / magpie* 见 galgame_helper_installer.dart
    // 与 magpie_installer.dart 的目录名常量；mihon_bridge 见
    // desktop_mihon_runtime.dart。
    const List<String> candidates = <String>[
      'voice_hook',
      'galgame_helper',
      'magpie',
      'magpie_bundle',
      'mihon_bridge',
      'ffmpeg.exe',
    ];
    final List<String> paths = <String>[
      for (final String name in candidates) p.join(exeDir, name),
    ];
    final List<int> sizes = await _run(
      () => <int>[for (final String path in paths) treeBytesSync(path)],
    );
    return <BundledComponentUsage>[
      for (int i = 0; i < candidates.length; i++)
        if (sizes[i] > 0)
          BundledComponentUsage(
            name: candidates[i],
            bytes: sizes[i],
            path: paths[i],
          ),
    ];
  }
}

/// 随包组件（安装目录内、随安装包携带）的一条展示项。
class BundledComponentUsage {
  const BundledComponentUsage({
    required this.name,
    required this.bytes,
    required this.path,
  });

  /// 目录/文件名（不翻译——它就是磁盘上的名字）。
  final String name;
  final int bytes;
  final String path;
}

/// [resolveStorageCacheRoots] 按平台分的两种情况。
enum StorageCacheRootPlatform {
  /// iOS / Android：临时与缓存目录都在 app 沙盒内。
  sandboxedMobile,

  /// Windows / macOS（未沙盒）/ Linux：系统临时目录全用户或全系统共享。
  desktop,
}

/// BUG-1905：存储页「缓存与临时文件」要整根统计的根。
///
/// **只放确实整个属于本 app 的目录** —— 这是本类目唯一的正确性红线：根下的每个直接
/// 子项都会被列成可删除的缓存明细，根选错了不只是数字偏高，用户点「删除」删的是别的
/// 程序的数据。
///
/// 专属临时根（D5，fushi_core `scratchRootDirectory()`）每个平台都算：Fushi 的临时文件
/// 全部落在它下面，里面没有别人的东西。除此之外：
///
/// * **iOS / Android**：`path_provider` 的临时目录（[tempRoot]）也在 app 沙盒内。Apple
///   平台上它是 `Library/Caches`（`PathProviderPlugin.swift` 的
///   `case .temp: return .cachesDirectory`），专属临时根是 `<沙盒>/tmp`（Dart 的
///   `TMPDIR`），两个不同、都要算；Android 上也是两个目录（`path_provider` 给 `cache`，
///   Dart 的系统临时目录是 `code_cache`，BUG-827），同样都算。
/// * **桌面（Windows / macOS / Linux）**：系统临时目录是共享的（macOS 发布版已去沙盒，
///   `path_provider` 的临时目录是**全用户共享**的 `~/Library/Caches`，反馈 UjgERnk4jd：
///   别的 app 的缓存被算进 Fushi 且可删），不能算；[appCacheRoot]
///   （`getApplicationCacheDirectory()`：`~/Library/Caches/<bundle id>`、
///   `%LOCALAPPDATA%\<公司>\<产品>`、`$XDG_CACHE_HOME/<application id>`）只属于本
///   app，算。它就是登记表里的 `StorageRootId.appCache`（`wholeRootIsCache`：根下登记
///   的区域只能是缓存），统计口径与登记表同一个判据，不按平台另立例外。Windows 的崩溃
///   转储（`%LOCALAPPDATA%\Fushi\crashdumps`）与 WebView2 配置目录是它的兄弟目录、不在
///   根下；Windows 的更新包在平台 support 根下（`AppStorageArea.updateDownloads`）。
///
/// 回调只解析当前平台要用的那几个（`getApplicationCacheDirectory()` 会顺手建目录，不该
/// 在用不到它的平台上被调用）。结果已去重；两个根互相嵌套直接抛：外层根会把内层根当成
/// 一个可随「清除全部缓存」删掉的散件，连同里面在用的进程会话。
Future<List<Directory>> resolveStorageCacheRoots({
  required StorageCacheRootPlatform platform,
  required Future<Directory> Function() tempRoot,
  required Directory Function() scratchRoot,
  required Future<Directory> Function() appCacheRoot,
}) async {
  final List<Directory> roots = switch (platform) {
    StorageCacheRootPlatform.desktop => <Directory>[
      await appCacheRoot(),
      scratchRoot(),
    ],
    StorageCacheRootPlatform.sandboxedMobile => <Directory>[
      await tempRoot(),
      scratchRoot(),
    ],
  };
  final Set<String> seen = <String>{};
  final List<Directory> distinct = <Directory>[
    for (final Directory root in roots)
      if (seen.add(p.canonicalize(root.path))) root,
  ];
  for (final Directory outer in distinct) {
    for (final Directory inner in distinct) {
      if (p.isWithin(p.canonicalize(outer.path), p.canonicalize(inner.path))) {
        throw StateError(
          'storage cache roots overlap: ${inner.path} is inside ${outer.path}',
        );
      }
    }
  }
  return distinct;
}
