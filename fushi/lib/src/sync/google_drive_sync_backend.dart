import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:fushi/src/sync/google_drive_auth.dart';
import 'package:fushi/src/sync/google_drive_handler.dart';
import 'package:fushi/src/sync/google_drive_sync_space.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';

class GoogleDriveSyncBackend extends SyncBackend
    implements
        RemoteListingCapable,
        SyncAssetRangeReader,
        SyncAssetCreateStore {
  GoogleDriveSyncBackend._();
  static final GoogleDriveSyncBackend instance = GoogleDriveSyncBackend._();

  final GoogleDriveHandler _drive = GoogleDriveHandler.instance;
  final GoogleDriveAuth _auth = GoogleDriveAuth.instance;

  /// Maps a [GoogleDriveError] to the sync-layer exception type. A 403
  /// insufficient_scope is NOT a retryable backend failure (TODO-836): the old
  /// drive.file grant no longer covers drive.appdata, so the session must be
  /// re-consented — it becomes a [SyncAuthError] that the manual-sync catch turns
  /// into a sign-out + re-login prompt, instead of a [SyncBackendError] that
  /// dead-ends at a generic toast. Extracted as a single source of truth so
  /// both wraps stay symmetric and the classification is unit-testable.
  @visibleForTesting
  static Exception mapDriveError(GoogleDriveError e) {
    if (e.statusCode == 403 &&
        e.message.toLowerCase().contains('insufficient_scope')) {
      return SyncAuthError(e.message);
    }
    // 404 = 不存在：与其余后端同一类型，调用方据此作废陈旧的文件夹定位符（BUG-2169）。
    // Drive 的 ID 不可变，重新列举就能拿到新 ID，所以它同时可重试。
    if (e.isStaleCacheError) {
      return SyncNotFoundError(e.message, isRetryable: true);
    }
    // 瞬时故障（408/429/5xx）轮内重试一次，避免一次超时把整本书 skip 到下一轮
    // （BUG-1023）。507 配额不在瞬时集内，仍 skip。
    return SyncBackendError(e.message, isRetryable: e.isTransientError);
  }

  Future<T> _wrapErrors<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on GoogleDriveError catch (e) {
      throw mapDriveError(e);
    } on GoogleDriveAuthError catch (e) {
      // 移动端用户自己取消账号选择：与桌面 loopback 的取消同一语义，UI 静默（BUG-2120）。
      throw SyncAuthError(
        e.message,
        kind: e.cancelled
            ? SyncAuthFailureKind.cancelled
            : SyncAuthFailureKind.credentials,
      );
    }
  }

  Future<void> _wrapVoidErrors(Future<void> Function() fn) async {
    try {
      await fn();
    } on GoogleDriveError catch (e) {
      throw mapDriveError(e);
    } on GoogleDriveAuthError catch (e) {
      // 移动端用户自己取消账号选择：与桌面 loopback 的取消同一语义，UI 静默（BUG-2120）。
      throw SyncAuthError(
        e.message,
        kind: e.cancelled
            ? SyncAuthFailureKind.cancelled
            : SyncAuthFailureKind.credentials,
      );
    }
  }

  // ── Auth ──────────────────────────────────────────────────────────

  /// 依「Hoshi 兼容模式」偏好把 Drive 存储空间 + scope 推给 auth/handler 两个
  /// singleton。在每个拿得到 [repo] 的入口（authenticate / restoreAuth）先调用，
  /// 确保任何 auth 或 Drive API 调用前 space 已正确——scope（google_sign_in 客户端
  /// 构造时固定）与 spaces/根目录名都随之切换。[GoogleDriveSyncSpace.setSyncSpace]
  /// 变更时会各自清缓存/丢弃旧客户端。
  Future<void> _applySyncSpace(SyncRepository repo) async {
    // Hoshi/ッツ 共享空间功能已按用户决策移除（2026-08-07）：恒用隐藏 appData 空间。
    const GoogleDriveSyncSpace space = GoogleDriveSyncSpace.appData;
    _auth.setSyncSpace(space);
    _drive.setSyncSpace(space);
  }

  @override
  Future<bool> get isAuthenticated => _auth.isAuthenticated;

  @override
  Future<String?> get currentEmail => _auth.currentEmail;

  @override
  Future<void> authenticate({required SyncRepository repo}) =>
      _wrapVoidErrors(() async {
        await _applySyncSpace(repo);
        await _auth.authenticate(repo: repo);
      });

  @override
  Future<void> signOut({required SyncRepository repo}) =>
      _wrapVoidErrors(() => _auth.signOut(repo: repo));

  @override
  Future<bool> restoreAuth(SyncRepository repo) async {
    // 恢复会话前先对齐存储空间/scope，否则移动端会用旧 space 的 scope 重建
    // google_sign_in 客户端（BUG-047 修复路径依赖正确 scope）。
    await _applySyncSpace(repo);
    // Mobile: rehydrate the google_sign_in session via signInSilently() instead
    // of the old no-op `return false`, which left the account row showing
    // "未登录"/no email and blocked auto-sync's isAuthenticated gate after a
    // restart (BUG-047).
    if (GoogleDriveAuth.useMobileAuth) return _auth.restoreMobileAuth();
    if (await _auth.isAuthenticated) return true;
    return _auth.restoreDesktopAuth(repo);
  }

  @override
  Future<void> refreshAuth() => _auth.refreshAuth();

  // ── Folder operations ─────────────────────────────────────────────

  @override
  Future<String> findOrCreateRootFolder() =>
      _wrapErrors(() => _drive.findOrCreateRootFolder());

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) =>
      _wrapErrors(() => _drive.listBooks(rootFolderId));

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) => _wrapErrors(
    () => _drive.ensureBookFolder(
      bookTitle: bookTitle,
      rootFolder: rootFolderId,
      readCoverData: readCoverData,
    ),
  );

  // ── Metadata sync ─────────────────────────────────────────────────

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) =>
      _wrapErrors(() => _drive.listSyncFiles(folderId));

  @override
  Future<RemoteListingSnapshot?> snapshotListing(String rootFolderId) =>
      _drive.snapshotListing(rootFolderId);

  @override
  Future<TtuProgress> getProgressFile(String fileId) =>
      _wrapErrors(() => _drive.getProgressFile(fileId));

  @override
  Future<List<TtuStatistics>> getStatsFile(String fileId) =>
      _wrapErrors(() => _drive.getStatsFile(fileId));

  @override
  Future<TtuAudioBook> getAudioBookFile(String fileId) =>
      _wrapErrors(() => _drive.getAudioBookFile(fileId));

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) => _wrapVoidErrors(
    () => _drive.updateProgressFile(
      folderId: folderId,
      fileId: fileId,
      progress: progress,
    ),
  );

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) => _wrapVoidErrors(
    () => _drive.updateStatsFile(
      folderId: folderId,
      fileId: fileId,
      stats: stats,
    ),
  );

  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) => _wrapVoidErrors(
    () => _drive.updateAudioBookFile(
      folderId: folderId,
      fileId: fileId,
      audioBook: audioBook,
    ),
  );

  // ── Content file sync ──────────────────────────────────────────────

  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    SyncTransferProgress? onProgress,
  }) => _wrapVoidErrors(
    () => _drive.uploadContentFile(
      folderId: folderId,
      fileName: fileName,
      file: file,
      onProgress: onProgress,
    ),
  );

  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
  }) => _wrapVoidErrors(
    () => _drive.downloadContentFile(
      fileId: fileId,
      destination: destination,
      onProgress: onProgress,
    ),
  );

  @override
  Future<SyncFileRef?> findContentFile(String folderId, String fileName) =>
      _wrapErrors(() => _drive.findContentFile(folderId, fileName));

  // ── Cache ─────────────────────────────────────────────────────────

  @override
  void clearCache() => _drive.clearCache();

  @override
  void restoreCache({
    String? rootFolderId,
    Map<String, String>? titleToFolderId,
  }) => _drive.restoreCache(
    rootFolderId: rootFolderId,
    titleToFolderId: titleToFolderId,
  );

  @override
  String? get cachedRootFolderId => _drive.cachedRootFolderId;

  @override
  Map<String, String> get cachedFolderIds => _drive.cachedFolderIds;

  @override
  void cacheBookFolderIds(List<SyncFileRef> folders) =>
      _drive.cacheBookFolderIds(folders);

  @override
  void evictFolderId(String folderId) => _drive.evictFolderId(folderId);

  // ── SyncAssetStore ─────────────────────────────────────────────────

  @override
  Future<String> ensureNamespace(String name) => _wrapErrors(() async {
    final root = await _drive.findOrCreateRootFolder();
    return _drive.ensureChildFolder(root, name);
  });

  @override
  Future<String> ensureFolder(String parentId, String name) =>
      _wrapErrors(() => _drive.ensureChildFolder(parentId, name));

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) =>
      _wrapErrors(() => _drive.listChildrenRaw(namespaceId));

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) =>
      _wrapErrors(() async {
        final f = await _drive.findContentFile(namespaceId, name);
        if (f == null) return null;
        return AssetEntry(id: f.id, name: f.name);
      });

  @override
  Future<void> putAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) => _wrapVoidErrors(
    () => _drive.uploadContentFile(
      folderId: namespaceId,
      fileName: name,
      file: file,
      onProgress: onProgress,
    ),
  );

  @override
  Future<List<AssetEntry>> findAssets(String namespaceId, String name) =>
      _wrapErrors(
        () async => <AssetEntry>[
          for (final SyncFileRef f in await _drive.findContentFiles(
            namespaceId,
            name,
          ))
            AssetEntry(id: f.id, name: f.name),
        ],
      );

  @override
  Future<void> createAsset(
    String namespaceId,
    String name,
    File file, {
    SyncTransferProgress? onProgress,
  }) => _wrapVoidErrors(
    () => _drive.uploadContentFile(
      folderId: namespaceId,
      fileName: name,
      file: file,
      onProgress: onProgress,
      assumeNew: true,
    ),
  );

  @override
  Future<void> getAsset(
    String assetId,
    File destination, {
    SyncTransferProgress? onProgress,
  }) => _wrapVoidErrors(
    () => _drive.downloadContentFile(
      fileId: assetId,
      destination: destination,
      onProgress: onProgress,
    ),
  );

  // 云盘视频流播：区间读（appDataFolder 内资产，drive.appdata 授权即可读）。
  @override
  Future<SyncAssetRange> openAssetRange(
    String assetId, {
    required int start,
    int? end,
  }) =>
      _wrapErrors(() => _drive.openFileRange(assetId, start: start, end: end));

  @override
  Future<Object?> getJsonAsset(String assetId) =>
      _wrapErrors(() => _drive.downloadJsonById(assetId));

  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      _wrapVoidErrors(() => _drive.uploadJsonInFolder(namespaceId, name, json));

  @override
  Future<Uint8List?> getBytesAsset(String assetId) => _wrapErrors(
    () => _drive.downloadBytesById(assetId, maxBytes: kSyncBytesAssetMaxBytes),
  );

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _wrapVoidErrors(
    () => _drive.uploadBytesInFolder(namespaceId, name, bytes),
  );

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) =>
      _wrapVoidErrors(() async {
        // Drive 删文件夹即递归删内容，文件/文件夹同一 API；isFolder 无需分支。
        try {
          await _drive.deleteFile(id);
        } on GoogleDriveError catch (e) {
          if (e.isStaleCacheError) return; // 幂等：404 已不存在视为成功。
          rethrow;
        }
      });
}
