import 'dart:io';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart' show scratchRootDirectory;
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_scanner.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

export 'package:fushi_engine/storage/storage_tree_walk.dart'
    show StorageChild, treeBytesSync;
export 'package:fushi_engine/storage/storage_usage.dart';
export 'package:fushi_engine/storage/storage_usage_snapshot_service.dart'
    show kStorageUsageSnapshotMaxAge;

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
    DateTime Function()? clock,
  }) : _run = isolateRunner ?? Isolate.run {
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
      ),
      clock: clock,
    );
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
            : Platform.isMacOS
            ? StorageCacheRootPlatform.macOS
            : StorageCacheRootPlatform.windowsOrLinux,
        tempRoot: AppPaths.tempRootDirectory,
        scratchRoot: scratchRootDirectory,
        appCacheRoot: AppPaths.appCacheRootDirectory,
      );

  /// 最近一次产出的报告；还没扫过为 null。
  StorageUsageReport? get latest => _snapshots.latest;

  /// 当前的占用报告（全部类目）。[maxAge] 见 [StorageUsageSnapshotService.report]：
  /// 页面打开 / 手动刷新传 [Duration.zero]（一定重扫），列表型出口用默认值，删除之后
  /// 紧接着的重读传 null（只补被失效的区域）。
  ///
  /// 条目由 [owners] 里的所有者枚举。[onEnumerateError] 非 null 时，某个所有者枚举失败
  /// 只上报、该所有者这一轮没有条目；null = 原样抛出。
  Future<StorageUsageReport> report({
    required final StorageOwners owners,
    final Duration? maxAge = kStorageUsageSnapshotMaxAge,
    final void Function(Object error)? onEnumerateError,
  }) => _snapshots.report(
    owners: owners,
    maxAge: maxAge,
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

/// [resolveStorageCacheRoots] 按平台分的三种情况。
enum StorageCacheRootPlatform {
  /// iOS / Android：临时与缓存目录都在 app 沙盒内。
  sandboxedMobile,

  /// macOS（未沙盒）。
  macOS,

  /// Windows / Linux。
  windowsOrLinux,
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
///   `TMPDIR`），两个不同、都要算；Android 上两者是同一个目录，去重。
/// * **macOS**：发布版已去沙盒，`path_provider` 的临时目录是**全用户共享**的
///   `~/Library/Caches`（反馈 UjgERnk4jd：别的 app 的缓存被算进 Fushi 且可删），不能算；
///   [appCacheRoot]（`~/Library/Caches/<bundle id>`）只属于本 app，算。
/// * **Windows / Linux**：应用缓存目录（`%LOCALAPPDATA%\Fushi`）里还有崩溃转储、更新
///   安装包这些不是纯缓存的东西，不整根统计，只算专属临时根。
///
/// 回调只解析当前平台要用的那几个（`getApplicationCacheDirectory()` 会顺手建目录，不该
/// 在用不到它的平台上被调用）。结果已去重。
Future<List<Directory>> resolveStorageCacheRoots({
  required StorageCacheRootPlatform platform,
  required Future<Directory> Function() tempRoot,
  required Directory Function() scratchRoot,
  required Future<Directory> Function() appCacheRoot,
}) async {
  final List<Directory> roots = switch (platform) {
    StorageCacheRootPlatform.windowsOrLinux => <Directory>[scratchRoot()],
    StorageCacheRootPlatform.macOS => <Directory>[
      await appCacheRoot(),
      scratchRoot(),
    ],
    StorageCacheRootPlatform.sandboxedMobile => <Directory>[
      await tempRoot(),
      scratchRoot(),
    ],
  };
  final Set<String> seen = <String>{};
  return <Directory>[
    for (final Directory root in roots)
      if (seen.add(p.canonicalize(root.path))) root,
  ];
}
