import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_backend_file_trio_mixin.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_root_migration.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi/src/sync/webdav_path_backend_mixin.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

class WebDavSyncBackend extends SyncBackend
    with
        SyncFolderCache,
        SyncBackendFileTrioMixin,
        SyncAssetStoreDefaults,
        WebDavPathBackendMixin
    implements SyncAssetRangeReader {
  WebDavSyncBackend._();
  static final WebDavSyncBackend instance = WebDavSyncBackend._();

  WebDavOps? _ops;
  String? _username;

  /// 测试注入：替换出站瞬时重试的等待、时钟与重试次数，测试零真实等待（BUG-2169）。
  @visibleForTesting
  static SyncRetrySleep? debugRetrySleep;

  @visibleForTesting
  static DateTime Function()? debugClock;

  @visibleForTesting
  static int? debugMaxRetryAttempts;

  /// 测试注入：直接装上自定义 [WebDavOps]（传 null 清除）。
  @visibleForTesting
  void debugSetOps(WebDavOps? ops) => _ops = ops;

  WebDavOps _createOps({
    required String baseUrl,
    required String username,
    required String password,
  }) => WebDavOps(
    baseUrl: baseUrl,
    username: username,
    password: password,
    transientRetryMaxAttempts:
        debugMaxRetryAttempts ?? kSyncTransientMaxAttempts,
    retrySleep: debugRetrySleep,
    clock: debugClock,
  );

  // 路径式后端：folderId 是裸路径前缀，必须以 `/` 结尾（BUG-845）。
  @override
  String normalizeFolderId(String id) => ensureFolderIdTrailingSlash(id);

  // ── Auth ──────────────────────────────────────────────────────────

  @override
  Future<bool> get isAuthenticated async => _ops != null;

  @override
  Future<String?> get currentEmail async => _username;

  @override
  Future<void> authenticate({required SyncRepository repo}) async {
    final url = await repo.getWebDavUrl();
    final user = await repo.getWebDavUsername();
    final pass = await repo.getWebDavPassword();

    if (url == null || user == null || pass == null) {
      throw SyncAuthError('WebDAV credentials not configured');
    }

    final normalized = WebDavOps.normalizeUrl(url);
    _ops = _createOps(baseUrl: normalized, username: user, password: pass);
    _username = user;
    // The URL may have changed; drop folder ids cached against the old base
    // URL so we never target the previous server (HBK-AUDIT-158).
    clearCache();

    await _ops!.testConnection();
  }

  @override
  Future<void> signOut({required SyncRepository repo}) async {
    _ops?.close();
    _ops = null;
    _username = null;
    await repo.setWebDavUrl(null);
    await repo.setWebDavUsername(null);
    await repo.setWebDavPassword(null);
  }

  @override
  Future<bool> restoreAuth(SyncRepository repo) async {
    final url = await repo.getWebDavUrl();
    final user = await repo.getWebDavUsername();
    final pass = await repo.getWebDavPassword();

    if (url == null || user == null || pass == null) return false;

    final normalized = WebDavOps.normalizeUrl(url);
    _ops = _createOps(baseUrl: normalized, username: user, password: pass);
    _username = user;
    return true;
  }

  @override
  Future<void> refreshAuth() async {}

  // ── Folder operations ─────────────────────────────────────────────

  @override
  Future<String> findOrCreateRootFolder() async {
    if (rootFolderIdCache != null) return rootFolderIdCache!;

    final path = '${_ops!.baseUrl}/$kSyncRootFolderName/';
    // Fushi 改名迁移三段（找新根 → 旧根 MOVE 改名 → 新建）。稳态（新根已在）
    // 仍是一次 PROPFIND，与旧实现的 ensureCollection 探测同价；旧根探测仅在
    // 新根缺席时发生。结果经 rootFolderIdCache 记忆化。
    final String? existing = await migrateLegacySyncRoot<String>(
      find: (String name) async {
        final String candidate = '${_ops!.baseUrl}/$name/';
        return await _ops!.collectionExists(candidate) ? candidate : null;
      },
      renameLegacy: (String legacyPath) async {
        await _ops!.movePath(legacyPath, path);
        return path;
      },
      onRenameError: (Object e, StackTrace st) => ErrorLogService.instance.log(
        'WebDavSyncBackend.migrateLegacyRoot',
        e,
        st,
      ),
    );
    if (existing != null) {
      rootFolderIdCache = existing;
      return existing;
    }

    await _ops!.ensureCollection(path);
    rootFolderIdCache = path;
    return path;
  }

  // listBooks / ensureBookFolder / listSyncFiles 三件套由 WebDavPathBackendMixin
  // 提供（与互联 client 逐字共享）；这里只交出会话原语与日志标签。
  @override
  WebDavOps get davOps => _ops!;

  @override
  String get davLogTag => '[webdav]';

  // ── Metadata sync ─────────────────────────────────────────────────

  // get{Progress,Stats,AudioBook}File 三件套由 SyncBackendFileTrioMixin 提供；
  // 这里只给出 WebDAV 的下载原语（size-capped GET + jsonDecode，见 WebDavOps）。
  @override
  Future<Object?> readJsonById(String fileId) => _ops!.downloadJson(fileId);

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) async {
    final fileName = progressFileName(
      progress.lastBookmarkModified,
      progress.progress,
    );
    await _ops!.uploadJson(folderId, fileName, progress.toJson());
    // Upload-then-delete: remove the old file only after the new one is safely
    // uploaded, so a failed upload never destroys the only copy (HBK-AUDIT-048).
    if (fileId != null) await _ops!.deleteFile(fileId);
  }

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async {
    final fileName = statisticsFileName(stats);
    await _ops!.uploadJson(
      folderId,
      fileName,
      stats.map((s) => s.toJson()).toList(),
    );
    // Upload-then-delete (HBK-AUDIT-048).
    if (fileId != null) await _ops!.deleteFile(fileId);
  }

  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) async {
    final fileName = audioBookFileName(
      audioBook.lastAudioBookModified,
      audioBook.playbackPositionSec,
    );
    await _ops!.uploadJson(folderId, fileName, audioBook.toJson());
    // Upload-then-delete (HBK-AUDIT-048).
    if (fileId != null) await _ops!.deleteFile(fileId);
  }

  // ── Content file sync ─────────────────────────────────────────────

  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    SyncTransferProgress? onProgress,
  }) async {
    final path = '$folderId${Uri.encodeComponent(fileName)}';
    final length = await file.length();
    final WebDavOps ops = _ops!;
    await ops.runWithTransientRetry('PUT $path', () async {
      final request = await ops.buildRequest('PUT', path);
      request.headers.set('Content-Type', WebDavOps.guessContentType(fileName));
      request.headers.set('Content-Length', '$length');
      int bytesUploaded = 0;
      await request.addStream(
        file.openRead().map((chunk) {
          bytesUploaded += chunk.length;
          onProgress?.call(
            length > 0 ? bytesUploaded / length : 0,
            bytesUploaded,
          );
          return chunk;
        }),
      );
      final response = await ops.closeRequest(request);
      await response.drain<void>();
      ops.throwIfTransientStatus(response, 'PUT $path');
      ops.throwIfParentMissing(response.statusCode, 'PUT $path');
      ops.checkStatus(response.statusCode, 'PUT $path');
    });
  }

  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
  }) async {
    final WebDavOps ops = _ops!;
    await ops.runWithTransientRetry('GET $fileId', () async {
      final request = await ops.buildRequest('GET', fileId);
      final response = await ops.closeRequest(request);
      if (response.statusCode >= 400) {
        await response.drain<void>();
        ops.throwIfTransientStatus(response, 'GET $fileId');
        ops.checkStatus(response.statusCode, 'GET $fileId');
      }

      await writeSyncStreamToFile(
        source: response,
        destination: destination,
        totalBytes: response.contentLength,
        onProgress: onProgress,
      );
    });
  }

  @override
  Future<SyncFileRef?> findContentFile(String folderId, String fileName) async {
    final path = '$folderId${Uri.encodeComponent(fileName)}';
    final exists = await _ops!.headFile(path);
    if (!exists) return null;
    return SyncFileRef(id: path, name: fileName);
  }

  // ── Cache ─────────────────────────────────────────────────────────
  //
  // 缓存字段 + clearCache / restoreCache / cachedRootFolderId / cachedFolderIds
  // / cacheBookFolderIds / evictFolderId 六方法收敛进 [SyncFolderCache] mixin；
  // 本后端仅覆写 [normalizeFolderId] 保持尾斜杠规范化（BUG-845，见类顶部）。

  // ── SyncAssetStore ────────────────────────────────────────────────

  @override
  Future<String> ensureNamespace(String name) async {
    final root = '${_ops!.baseUrl}/$kSyncRootFolderName/';
    final path = '$root${Uri.encodeComponent(name)}/';
    await _ops!.ensureCollection(path);
    return path;
  }

  @override
  Future<String> ensureFolder(String parentId, String name) async {
    final path = '$parentId${Uri.encodeComponent(name)}/';
    await _ops!.ensureCollection(path);
    return path;
  }

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    final entries = await _ops!.propfindChildren(namespaceId);
    return entries
        .where((e) => e.href != namespaceId)
        .map(
          (e) => AssetEntry(
            id: e.href,
            name: _stripTrailingSlash(e.displayName),
            isFolder: e.isCollection,
            revision: e.isCollection ? null : e.etag,
            sizeBytes: e.contentLength,
            modifiedAt: e.modifiedAt,
          ),
        )
        .toList();
  }

  @override
  Future<AssetEntry?> findAsset(String namespaceId, String name) async {
    final path = '$namespaceId${Uri.encodeComponent(name)}';
    if (!await _ops!.headFile(path)) return null;
    return AssetEntry(id: path, name: name);
  }

  @override
  Future<Object?> getJsonAsset(String assetId) => _ops!.downloadJson(assetId);

  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      _ops!.uploadJson(namespaceId, name, json);

  @override
  Future<Uint8List?> getBytesAsset(String assetId) =>
      _ops!.downloadBytes(assetId, maxBytes: kSyncBytesAssetMaxBytes);

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _ops!.uploadBytes(namespaceId, name, bytes, 'application/octet-stream');

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) async {
    // WebDAV DELETE 对 collection（文件夹）递归删除，对文件单删；同一原语。
    // WebDavOps.deleteFile 已把 404/已删除当作成功（幂等）；其它错误（网络/权限/
    // 协议）必须自然抛出，否则 UI 会把真实失败误报为「已删除」。
    await _ops!.deleteFile(id);
  }

  // ── SyncAssetRangeReader ─────────────────────────────────────────

  /// `GET` + `Range` 读资产区间（云端旧名漫画包判型、云盘视频流播）。凭据只在
  /// [WebDavOps] 的请求头里，不随区间流交出去。服务器不支持 `Range` 时抛
  /// [SyncAssetRangeUnsupported]，不退化成整包下载（见 [WebDavOps.openRange]）。
  @override
  Future<SyncAssetRange> openAssetRange(
    String assetId, {
    required int start,
    int? end,
  }) {
    final WebDavOps? ops = _ops;
    if (ops == null) {
      throw SyncAuthError('WebDAV credentials not configured');
    }
    return ops.openRange(assetId, start: start, end: end);
  }

  static String _stripTrailingSlash(String value) =>
      value.endsWith('/') ? value.substring(0, value.length - 1) : value;

  // ── Test connection ───────────────────────────────────────────────

  Future<void> testConnection({
    required String url,
    required String username,
    required String password,
  }) async {
    final ops = WebDavOps(
      baseUrl: WebDavOps.normalizeUrl(url),
      username: username,
      password: password,
    );
    try {
      await ops.testConnection();
    } finally {
      ops.close();
    }
  }
}
