import 'package:flutter/foundation.dart' show Listenable;
import 'package:fushi_core/fushi_core.dart' show DatabaseSnapshotDeletionResult;
import 'package:fushi_engine/sync/interconnect_file_box_prune.dart'
    show InterconnectSyncDataUsage;

import 'package:fushi/src/settings/storage_usage_actions.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';

/// 存储页测试用的原语接线：没给的原语一律是「成功、什么也不做」的假实现。
///
/// 页面与控制通道的测试都从这一份装配所有者（`StorageUsageActions.owners`），
/// 与真实接线走同一条路——测试不另拼一套所有者。
StorageUsageActions fakeStorageActions({
  List<StorageBookRef> books = const <StorageBookRef>[],
  Future<List<StorageBookRef>> Function()? booksProvider,
  List<String> dictionaryNames = const <String>[],
  Map<String, String> dictionaryDisplayNames = const <String, String>{},
  List<StorageVideoRef>? videos,
  Future<List<StorageVideoRef>> Function()? videosProvider,
  Future<String?> Function(String bookKey)? deleteBook,
  Future<String?> Function(String uid)? deleteSrtBook,
  Future<String?> Function(String name)? deleteDictionary,
  Future<String?> Function(String bookUid)? deleteVideo,
  Future<DatabaseSnapshotDeletionResult> Function()? deleteDatabaseSnapshots,
  Future<String?> Function(List<String> paths)? deleteFiles,
  Future<int> Function()? anime4kBytes,
  Future<List<String>> Function()? anime4kDelete,
  Future<List<String>> Function(String syncDataDir)? pruneInterconnectFileBox,
  Future<InterconnectSyncDataUsage> Function(String syncDataDir)?
  measureInterconnectSyncData,
  Listenable? interconnectHostStatus,
  bool Function()? isInterconnectHostRunning,
  List<StorageAreaOwner> subsystemOwners = const <StorageAreaOwner>[],
}) {
  final Future<List<StorageVideoRef>> Function()? videoRows =
      videosProvider ?? (videos == null ? null : () async => videos);
  return StorageUsageActions(
    booksProvider: booksProvider ?? () async => books,
    dictionaryNamesProvider: () async => dictionaryNames,
    dictionaryDisplayNamesProvider: () async => dictionaryDisplayNames,
    videosProvider: videoRows,
    deleteVideo: deleteVideo,
    deleteBook: deleteBook ?? (String _) async => null,
    deleteSrtBook: deleteSrtBook ?? (String _) async => null,
    deleteDictionary: deleteDictionary ?? (String _) async => null,
    deleteDatabaseSnapshots:
        deleteDatabaseSnapshots ??
        () async => const DatabaseSnapshotDeletionResult(
          deleted: <String>[],
          failures: <String, String>{},
        ),
    deleteFiles: deleteFiles ?? (List<String> _) async => null,
    anime4kBytesProvider: anime4kBytes ?? () async => 0,
    anime4kDelete: anime4kDelete ?? () async => const <String>[],
    pruneInterconnectFileBox:
        pruneInterconnectFileBox ?? (String _) async => const <String>[],
    measureInterconnectSyncData: measureInterconnectSyncData,
    interconnectHostStatus: interconnectHostStatus,
    isInterconnectHostRunning: isInterconnectHostRunning,
    subsystemOwners: subsystemOwners,
  );
}

extension StorageScanForTest on StorageUsageService {
  /// 用 [fakeStorageActions] 装配的所有者扫一遍（库内容由参数给）。
  Stream<StorageCategoryUsage> scanWith({
    List<StorageBookRef> books = const <StorageBookRef>[],
    List<String> dictionaryNames = const <String>[],
    Map<String, String> dictionaryDisplayNames = const <String, String>{},
    List<StorageVideoRef>? videos,
    Future<InterconnectSyncDataUsage> Function(String syncDataDir)?
    measureInterconnectSyncData,
  }) => scanCategories(
    owners: fakeStorageActions(
      books: books,
      dictionaryNames: dictionaryNames,
      dictionaryDisplayNames: dictionaryDisplayNames,
      videos: videos,
      // 给了视频行就接上删除链（没接删除链的视频明细是只读的）。
      deleteVideo: videos == null ? null : (String _) async => null,
      measureInterconnectSyncData: measureInterconnectSyncData,
    ).owners,
  );

  /// 全量重扫一遍（`StorageUsageFreshness.rescan`），按类目声明顺序逐个给出——测试改完盘
  /// 再扫要看到新结果，不吃占用快照。
  Stream<StorageCategoryUsage> scanCategories({
    required StorageOwners owners,
    void Function(Object error)? onEnumerateError,
  }) async* {
    final StorageUsageReport report = await this.report(
      owners: owners,
      freshness: StorageUsageFreshness.rescan,
      onEnumerateError: onEnumerateError,
    );
    yield* Stream<StorageCategoryUsage>.fromIterable(report.categories);
  }
}

/// 后台执行环境换成同步执行的服务（不注入根目录）：只用它的删除 / 失效，不扫描。
StorageUsageService inlineStorageService() => StorageUsageService(
  isolateRunner: <R>(R Function() computation) async => computation(),
);
