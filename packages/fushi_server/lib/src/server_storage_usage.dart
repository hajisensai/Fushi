/// 无头服务端的存储占用（架构重构 D4）：`GET /api/admin/storage/usage`。
///
/// 扫描器、占用快照、报告的线上形状都是 fushi_engine `storage/` 里与 app 共用的那一套；
/// 这里只做服务端的装配——登记表（[kServerStorageAreas]）与各个根在哪（[ServerPaths]）。
///
/// 服务端只出**只读**的类目合计：没有按条目删除的出口，所以也没有任何带删除链的
/// 所有者，磁盘上的东西全部按「登记区域下的子项」计入所属类目。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show scratchSessionDirectory, runIsolateWithRoots;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/storage/storage_ledger_view.dart';
import 'package:fushi_engine/storage/storage_usage.dart';
import 'package:fushi_engine/storage/storage_usage_scanner.dart';
import 'package:fushi_engine/storage/storage_usage_snapshot_service.dart';
import 'package:fushi_server/src/server_paths.dart';

/// 服务端的存储布局。
///
/// - documents / support 两个根与 app 同构；
/// - 数据目录顶层（[StorageRootId.hostData]）不整个归存储统计——里面是配置、日志与上面
///   两个根——只算登记过的区域；
/// - 缓存根：数据目录下的 `tmp`，加上专属临时根里**本进程自己的会话目录**。专属临时根
///   本身按操作系统用户唯一，同机的桌面 app 与别的服务端实例也在用它——那些不是这个
///   服务端的占用，不报。
///
/// [ledger]：本进程回收器的账本快照（`ManagedFileKeeper.storageView`）；账本登记的区域按它
/// 出占用（BUG-5818），null = 整树测量。
StorageUsageHost serverStorageUsageHost(
  ServerPaths paths, {
  StorageIsolateRunner? run,
  Future<StorageLedgerView> Function()? ledger,
}) => StorageUsageHost(
  areas: kServerStorageAreas,
  documentsRoot: () async => paths.documents,
  supportRoot: () async => paths.support,
  platformSupportRoot: () async => paths.support,
  cacheRoots: () async => <Directory>[paths.temp, scratchSessionDirectory()],
  documentsRootIsOwned: () async => true,
  sharedDocumentsRoots: () async => const <Directory>[],
  areaOnlyRoots: <StorageRootId, String>{StorageRootId.hostData: paths.dataDir},
  run: run ?? runIsolateWithRoots,
  ledger: ledger,
);

/// 服务端一个进程一份的占用快照服务。
StorageUsageSnapshotService serverStorageUsageService(
  ServerPaths paths, {
  StorageIsolateRunner? run,
  Future<StorageLedgerView> Function()? ledger,
}) => StorageUsageSnapshotService(
  serverStorageUsageHost(paths, run: run, ledger: ledger),
);

/// 服务端的所有者：没有带删除链的所有者，磁盘子项全归只读的文件所有者。
const StorageOwners kServerStorageOwners = StorageOwners(
  areaOwners: <StorageAreaOwner>[],
  files: _ServerFilesOwner(),
);

class _ServerFilesOwner extends StorageEntryOwner {
  const _ServerFilesOwner();

  @override
  String wireKindOf(StorageEntryUsage entry) => 'file';

  // 缓存根下的子项登记为「可随一键清缓存删」，那一档只许「删除 = 删路径」的所有者持有。
  @override
  bool get deletesPlainFiles => true;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      throw UnsupportedError('fushi_server reports storage usage read-only');

  @override
  StorageEntryBlock get deleteBlock => StorageEntryBlock(
    reasonOf: (StorageEntryUsage _) =>
        'fushi_server reports storage usage read-only',
    // 原因是常量，永远不变。
    changes: null,
  );

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) =>
      throw UnsupportedError('fushi_server reports storage usage read-only');
}
