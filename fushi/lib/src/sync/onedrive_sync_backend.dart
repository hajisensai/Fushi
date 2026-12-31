import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:fushi/src/sync/onedrive_upload_session.dart';
import 'package:fushi/src/sync/pkce_oauth.dart';
import 'package:fushi/src/sync/pkce_oauth_backend_mixin.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_http.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_backend_file_trio_mixin.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_root_migration.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';

/// Graph `driveItem` → [AssetEntry]。
///
/// 修改时间取**顶层** `lastModifiedDateTime`（服务端写入时刻，UTC `Z`），不取
/// `fileSystemInfo.lastModifiedDateTime`——后者是客户端可自报的文件系统时间，不是服务器时间。
AssetEntry oneDriveItemToAssetEntry(Map<String, dynamic> item) => AssetEntry(
  id: item['id'] as String,
  name: item['name'] as String,
  isFolder: item.containsKey('folder'),
  sizeBytes: (item['size'] as num?)?.toInt(),
  modifiedAt: syncIsoTimestampMs(item['lastModifiedDateTime']),
  revision: OneDriveSyncBackend._contentRevisionOf(item),
);

/// OneDrive sync backend via Microsoft Graph API.
///
/// Auth: OAuth 2.0 PKCE flow（外壳在 [PkceOAuthBackendMixin]）.
/// Redirect URI: `fushi://auth/onedrive`
class OneDriveSyncBackend extends SyncBackend
    with
        SyncFolderCache,
        SyncBackendFileTrioMixin,
        SyncAssetStoreDefaults,
        PkceOAuthBackendMixin
    implements SyncAssetRangeReader {
  OneDriveSyncBackend._();
  static final OneDriveSyncBackend instance = OneDriveSyncBackend._();

  static const _clientId = '49f7e6d1-fab5-48ef-90ab-13ce04986b46';

  /// Whether a real OAuth client ID has been configured. Until it is, the
  /// backend cannot authenticate, so the UI hides it from the picker.
  static bool get isConfigured => !_clientId.startsWith('YOUR_');

  static const _redirectUri = 'fushi://auth/onedrive';
  static const _tokenEndpoint =
      'https://login.microsoftonline.com/common/oauth2/v2.0/token';
  static const _authorizeEndpoint =
      'https://login.microsoftonline.com/common/oauth2/v2.0/authorize';
  static const _apiBase = 'https://graph.microsoft.com/v1.0';
  static const _scopes = 'Files.ReadWrite.All User.Read offline_access';
  static const _rootFolderName = kSyncRootFolderName;

  /// Shared OAuth 2.0 PKCE token exchange (verifier/challenge + code/refresh).
  /// OneDrive requires the `scope` param echoed on token refresh.
  static final PkceOAuthFlow _oauth = PkceOAuthFlow(
    clientId: _clientId,
    tokenEndpoint: _tokenEndpoint,
    extraRefreshBody: const <String, String>{'scope': _scopes},
  );

  // ── Auth ──────────────────────────────────────────────────────────

  @override
  PkceOAuthFlow get oauth => _oauth;

  @override
  String get providerName => 'OneDrive';

  @override
  String get mobileRedirectUri => _redirectUri;

  @override
  Uri buildAuthUrl(String challenge, String redirectUri) =>
      Uri.parse(_authorizeEndpoint).replace(
        queryParameters: {
          'client_id': _clientId,
          'response_type': 'code',
          'redirect_uri': redirectUri,
          'scope': _scopes,
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
        },
      );

  @override
  Future<String?> readStoredToken(SyncRepository repo) =>
      repo.getOneDriveToken();

  @override
  Future<void> writeStoredToken(SyncRepository repo, String? token) =>
      repo.setOneDriveToken(token);

  @override
  Future<void> fetchUserEmail() async {
    try {
      final resp = await _graphGet('/me');
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      email = json['mail'] as String? ?? json['userPrincipalName'] as String?;
    } catch (_) {
      // Non-fatal: email is optional for display.
    }
  }

  // ── HTTP helpers ──────────────────────────────────────────────────

  /// 测试注入：替换出站瞬时重试的等待与时钟，测试零真实等待（BUG-2169）。
  @visibleForTesting
  static SyncRetrySleep? debugRetrySleep;

  @visibleForTesting
  static DateTime Function()? debugClock;

  @visibleForTesting
  static int? debugMaxRetryAttempts;

  Future<T> _runOutbound<T>(String context, Future<T> Function() op) =>
      runSyncOutboundWithRetry<T>(
        context,
        op,
        maxAttempts: debugMaxRetryAttempts ?? kSyncTransientMaxAttempts,
        sleep: debugRetrySleep,
      );

  Future<http.Response> _graphGet(String path) =>
      _runOutbound('GET $path', () async {
        final resp = await (await obtainSyncHttpClient()).get(
          Uri.parse('$_apiBase$path'),
          headers: bearerJsonHeaders,
        );
        _checkResponse(resp, 'GET $path');
        return resp;
      });

  Future<http.Response> _graphPost(String path, Map<String, dynamic> body) =>
      _runOutbound('POST $path', () async {
        final resp = await (await obtainSyncHttpClient()).post(
          Uri.parse('$_apiBase$path'),
          headers: bearerJsonHeaders,
          body: jsonEncode(body),
        );
        _checkResponse(resp, 'POST $path');
        return resp;
      });

  Future<http.Response> _graphPatch(String path, Map<String, dynamic> body) =>
      _runOutbound('PATCH $path', () async {
        final resp = await (await obtainSyncHttpClient()).patch(
          Uri.parse('$_apiBase$path'),
          headers: bearerJsonHeaders,
          body: jsonEncode(body),
        );
        _checkResponse(resp, 'PATCH $path');
        return resp;
      });

  Future<http.Response> _graphPut(
    String path,
    List<int> bytes, {
    String contentType = 'application/octet-stream',
  }) => _runOutbound('PUT $path', () async {
    final resp = await (await obtainSyncHttpClient()).put(
      Uri.parse('$_apiBase$path'),
      headers: {
        'Authorization': 'Bearer $accessToken',
        'Content-Type': contentType,
      },
      body: bytes,
    );
    _checkResponse(resp, 'PUT $path');
    return resp;
  });

  Future<http.Response> _graphDelete(String path) =>
      _runOutbound('DELETE $path', () async {
        final resp = await (await obtainSyncHttpClient()).delete(
          Uri.parse('$_apiBase$path'),
          headers: {'Authorization': 'Bearer $accessToken'},
        );
        // 204 No Content is success for DELETE; 404 is idempotent success.
        if (resp.statusCode != 204 && resp.statusCode != 404) {
          _checkResponse(resp, 'DELETE $path');
        }
        return resp;
      });

  void _checkResponse(http.Response resp, String context) {
    if (resp.statusCode == 401) {
      throw SyncAuthError('Authentication expired: $context');
    }
    if (resp.statusCode == 404) {
      throw SyncNotFoundError('Not found: $context');
    }
    if (isTransientSyncHttpStatus(resp.statusCode)) {
      throw SyncTransientHttpError(
        '$context failed: HTTP ${resp.statusCode} ${resp.body}',
        statusCode: resp.statusCode,
        retryAfter: parseSyncRetryAfter(
          resp.headers['retry-after'],
          clock: debugClock,
        ),
      );
    }
    if (resp.statusCode >= 400) {
      throw SyncBackendError(
        '$context failed: HTTP ${resp.statusCode} ${resp.body}',
      );
    }
  }

  Never _throwDownloadError(
    int statusCode,
    String context, {
    String? retryAfter,
  }) {
    if (statusCode == 404) {
      throw SyncNotFoundError('Not found: $context');
    }
    if (isTransientSyncHttpStatus(statusCode)) {
      throw SyncTransientHttpError(
        'Download failed: HTTP $statusCode',
        statusCode: statusCode,
        retryAfter: parseSyncRetryAfter(retryAfter, clock: debugClock),
      );
    }
    throw SyncBackendError('Download failed: HTTP $statusCode');
  }

  // ── Folder operations ─────────────────────────────────────────────

  @override
  Future<String> findOrCreateRootFolder() async {
    if (rootFolderIdCache != null) return rootFolderIdCache!;

    // Fushi 改名迁移三段（找新根 → 旧根 Graph PATCH 改名 → 新建）。根在普通
    // My Drive 根路径（`/me/drive/root:/<name>`，非 approot）；item id 不随改名
    // 变化，云端数据原地不动。结果经 rootFolderIdCache 记忆化，旧根探测仅在
    // 新根缺席时发生。
    final String? existing = await migrateLegacySyncRoot<String>(
      find: (String name) async {
        try {
          final resp = await _graphGet('/me/drive/root:/$name');
          final json = jsonDecode(resp.body) as Map<String, dynamic>;
          return json['id'] as String;
        } on SyncNotFoundError {
          return null;
        }
      },
      renameLegacy: (String legacyId) async {
        await _graphPatch('/me/drive/items/$legacyId', {
          'name': _rootFolderName,
        });
        return legacyId;
      },
      onRenameError: (Object e, StackTrace st) => ErrorLogService.instance.log(
        'OneDriveSyncBackend.migrateLegacyRoot',
        e,
        st,
      ),
    );
    if (existing != null) {
      rootFolderIdCache = existing;
      return existing;
    }

    // Create the folder. (GET above already handled the existing case;
    // 'fail' is the only valid conflictBehavior here — 'useExisting' is not
    // a valid Graph value and returns HTTP 400.)
    final resp = await _graphPost('/me/drive/root/children', {
      'name': _rootFolderName,
      'folder': <String, dynamic>{},
      '@microsoft.graph.conflictBehavior': 'fail',
    });
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    rootFolderIdCache = json['id'] as String;
    return rootFolderIdCache!;
  }

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async {
    final items = await _listChildren('/me/drive/items/$rootFolderId/children');
    return items
        .where((item) => item.containsKey('folder'))
        .map(
          (item) => SyncFileRef(
            id: item['id'] as String,
            name: item['name'] as String,
          ),
        )
        .toList();
  }

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) async {
    final sanitized = requireBookFolderName(bookTitle);

    if (folderIdCache.containsKey(sanitized)) {
      return folderIdCache[sanitized]!;
    }

    // Find the existing book folder first (idempotent); only create on 404.
    // 'useExisting' is not a valid conflictBehavior (HTTP 400), so we cannot
    // rely on a single create-or-reuse POST.
    String? folderId;
    try {
      final resp = await _graphGet(
        '/me/drive/items/$rootFolderId:/${Uri.encodeComponent(sanitized)}',
      );
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      folderId = json['id'] as String;
    } on SyncNotFoundError {
      // 不存在，下方新建。
    }

    if (folderId == null) {
      final resp = await _graphPost('/me/drive/items/$rootFolderId/children', {
        'name': sanitized,
        'folder': <String, dynamic>{},
        '@microsoft.graph.conflictBehavior': 'fail',
      });
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      folderId = json['id'] as String;
    }
    folderIdCache[sanitized] = folderId;

    final Uint8List? coverData = await readCoverData?.call();
    if (coverData != null) {
      try {
        final format = detectCoverFormat(coverData);
        final coverName = 'cover_1_6.${format.extension}';
        final existing = await findContentFile(folderId, coverName);
        if (existing == null) {
          await _graphPut(
            '/me/drive/items/$folderId:/${Uri.encodeComponent(coverName)}:/content',
            coverData,
            contentType: format.mimeType,
          );
        }
      } catch (_) {
        /* best-effort: failure is non-critical here */
      }
    }

    return folderId;
  }

  // ── Metadata sync ─────────────────────────────────────────────────

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async {
    final items = await _listChildren('/me/drive/items/$folderId/children');
    final files = items
        .where((item) => !item.containsKey('folder'))
        .map(
          (item) => SyncFileRef(
            id: item['id'] as String,
            name: item['name'] as String,
          ),
        )
        .toList();

    return syncFileTrioFromFiles(files);
  }

  // get{Progress,Stats,AudioBook}File 三件套由 SyncBackendFileTrioMixin 提供；
  // 这里只给出 OneDrive 的下载原语（Graph item content GET + jsonDecode）。
  @override
  Future<Object?> readJsonById(String fileId) => _downloadItemJson(fileId);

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
    await _uploadJson(folderId, fileName, progress.toJson());
    // Upload-then-delete: keep the old file until the new one is uploaded so a
    // failed upload never destroys the only copy (HBK-AUDIT-048).
    if (fileId != null) await _deleteItem(fileId);
  }

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async {
    final fileName = statisticsFileName(stats);
    await _uploadJson(
      folderId,
      fileName,
      stats.map((s) => s.toJson()).toList(),
    );
    // Upload-then-delete (HBK-AUDIT-048).
    if (fileId != null) await _deleteItem(fileId);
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
    await _uploadJson(folderId, fileName, audioBook.toJson());
    // Upload-then-delete (HBK-AUDIT-048).
    if (fileId != null) await _deleteItem(fileId);
  }

  // ── Content file sync ─────────────────────────────────────────────

  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    SyncTransferProgress? onProgress,
  }) async {
    final fileLength = await file.length();
    if (fileLength > kOneDriveSimpleUploadMaxBytes) {
      // 大文件（有声书包 / 视频 / 词典包）走可续传上传会话：单次长 PUT 一断就整份
      // 作废、下轮同步从头重传（BUG-3690）。
      final String uploadUrl = await _createUploadSession(folderId, fileName);
      await uploadFileToOneDriveSession(
        client: await obtainSyncHttpClient(),
        uploadUrl: Uri.parse(uploadUrl),
        file: file,
        onProgress: onProgress,
      );
      return;
    }
    await _runOutbound('PUT upload $fileName', () async {
      final request = http.StreamedRequest(
        'PUT',
        Uri.parse(
          '$_apiBase/me/drive/items/$folderId:/${Uri.encodeComponent(fileName)}:/content',
        ),
      );
      request.headers['Authorization'] = 'Bearer $accessToken';
      request.headers['Content-Type'] = _guessContentType(fileName);
      request.contentLength = fileLength;

      final response = await streamUpload(
        request,
        file,
        fileLength,
        onProgress,
      );
      _checkResponse(response, 'PUT upload $fileName');
    });
  }

  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
  }) async {
    // Get the download URL from item metadata.
    final metaResp = await _graphGet('/me/drive/items/$fileId');
    final meta = jsonDecode(metaResp.body) as Map<String, dynamic>;
    final downloadUrl = meta['@microsoft.graph.downloadUrl'] as String?;
    if (downloadUrl == null) {
      throw SyncBackendError('No download URL for item $fileId');
    }

    final Uri uri = Uri.parse(downloadUrl);
    await _runOutbound('GET download $fileId', () async {
      final request = http.Request('GET', uri);
      final streamedResp = await (await obtainSyncHttpClient()).send(request);
      if (streamedResp.statusCode >= 400) {
        await streamedResp.stream.drain<void>();
        _throwDownloadError(
          streamedResp.statusCode,
          'GET download $fileId',
          retryAfter: streamedResp.headers['retry-after'],
        );
      }

      await writeSyncStreamToFile(
        source: streamedResp.stream,
        destination: destination,
        totalBytes: streamedResp.contentLength,
        onProgress: onProgress,
      );
    });
  }

  @override
  Future<SyncFileRef?> findContentFile(String folderId, String fileName) async {
    final items = await _listChildren('/me/drive/items/$folderId/children');
    for (final item in items) {
      if (item['name'] == fileName) {
        return SyncFileRef(
          id: item['id'] as String,
          name: item['name'] as String,
        );
      }
    }
    return null;
  }

  // ── SyncAssetStore implementation ─────────────────────────────────

  @override
  Future<String> ensureNamespace(String name) async {
    final rootId = await findOrCreateRootFolder();
    return _ensureChildFolder(rootId, name);
  }

  @override
  Future<String> ensureFolder(String parentId, String name) =>
      _ensureChildFolder(parentId, name);

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    final items = await _listChildren('/me/drive/items/$namespaceId/children');
    return items.map(oneDriveItemToAssetEntry).toList();
  }

  /// driveItem 的内容版本标记：优先内容哈希（个人版给 quickXorHash / sha1Hash，
  /// 商业版给 quickXorHash），都没有时退到 `cTag`——Graph 规定内容一变 cTag 就变
  /// （元数据改动只动 eTag）。文件夹没有内容，返回 null。
  static String? _contentRevisionOf(Map<String, dynamic> item) {
    final Object? file = item['file'];
    if (file is! Map<String, dynamic>) return null;
    final Object? hashes = file['hashes'];
    if (hashes is Map<String, dynamic>) {
      for (final String key in const <String>[
        'quickXorHash',
        'sha256Hash',
        'sha1Hash',
      ]) {
        final Object? value = hashes[key];
        if (value is String && value.isNotEmpty) return '$key:$value';
      }
    }
    final Object? cTag = item['cTag'];
    return cTag is String && cTag.isNotEmpty ? 'cTag:$cTag' : null;
  }

  @override
  Future<Object?> getJsonAsset(String assetId) => _downloadItemJson(assetId);

  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      _uploadJson(namespaceId, name, json);

  @override
  Future<Uint8List?> getBytesAsset(String assetId) async {
    final Uri url = await _itemDownloadUrl(assetId);
    return _runOutbound(
      'GET bytes $assetId',
      () => downloadSyncAssetBytesCapped(
        http.Request('GET', url),
        assetId: assetId,
        onError: (http.Response resp) => _throwDownloadError(
          resp.statusCode,
          'GET bytes $assetId',
          retryAfter: resp.headers['retry-after'],
        ),
      ),
    );
  }

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _uploadSmallFile(namespaceId, name, bytes, 'application/octet-stream');

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) async {
    // AssetEntry.id 对 OneDrive 是不透明 item id；Graph DELETE 对文件夹递归删，
    // _graphDelete 已把 404 当作成功，天然幂等，isFolder 无需分支。其它错误
    // （网络/权限/协议）必须自然抛出，否则 UI 会把真实失败误报为「已删除」。
    await _deleteItem(id);
  }

  // ── SyncAssetRangeReader（云盘视频流播） ──────────────────────────

  /// Graph 的 `@microsoft.graph.downloadUrl` 是免鉴权的预签名直链，官方只说「短时
  /// 有效」（通常约 1 小时）。本地只信 15 分钟，过期或被拒即现取；绝不落库。
  final PresignedLinkCache _downloadLinks = PresignedLinkCache(
    ttl: const Duration(minutes: 15),
  );

  /// 退出登录 / 换账号走这里（`signOut` 与设置页都会调）：直链属于签发它的账号，
  /// 与文件夹缓存一起作废。
  @override
  void clearCache() {
    super.clearCache();
    _downloadLinks.clear();
  }

  @override
  Future<SyncAssetRange> openAssetRange(
    String assetId, {
    required int start,
    int? end,
  }) async => openPresignedAssetRange(
    client: await obtainSyncHttpClient(),
    cache: _downloadLinks,
    assetId: assetId,
    fetchLink: () => _fetchDownloadLink(assetId),
    start: start,
    end: end,
  );

  Future<Uri> _fetchDownloadLink(String itemId) =>
      retryAfterAuthRefresh(refreshAuth, () async {
        // 与 [downloadContentFile] 同一取法：item 元数据默认就带 downloadUrl。
        final resp = await _graphGet('/me/drive/items/$itemId');
        final meta = jsonDecode(resp.body) as Map<String, dynamic>;
        final downloadUrl = meta['@microsoft.graph.downloadUrl'] as String?;
        if (downloadUrl == null) {
          throw SyncBackendError('No download URL for item $itemId');
        }
        return Uri.parse(downloadUrl);
      });

  // ── Cache ─────────────────────────────────────────────────────────
  //
  // 缓存字段 + 六个 cache 方法收敛进 [SyncFolderCache] mixin（恒等 folderId，无尾
  // 斜杠规范化）。

  // ── Private helpers ───────────────────────────────────────────────

  /// Ensure a child folder named [name] exists directly under [parentId],
  /// returning its Graph item id. Find-then-create-on-404 (idempotent):
  /// 'useExisting' is not a valid conflictBehavior (HTTP 400), so a single
  /// create-or-reuse POST is not possible — same pattern as [ensureBookFolder].
  Future<String> _ensureChildFolder(String parentId, String name) async {
    try {
      final resp = await _graphGet(
        '/me/drive/items/$parentId:/${Uri.encodeComponent(name)}',
      );
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      return json['id'] as String;
    } on SyncNotFoundError {
      // 不存在，下方新建。
    }

    final resp = await _graphPost('/me/drive/items/$parentId/children', {
      'name': name,
      'folder': <String, dynamic>{},
      '@microsoft.graph.conflictBehavior': 'fail',
    });
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    return json['id'] as String;
  }

  Future<List<Map<String, dynamic>>> _listChildren(String firstPath) async {
    final items = <Map<String, dynamic>>[];
    String? url = '$_apiBase$firstPath';

    while (url != null) {
      final String pageUrl = url;
      final resp = await _runOutbound('GET $firstPath', () async {
        final r = await (await obtainSyncHttpClient()).get(
          Uri.parse(pageUrl),
          headers: bearerJsonHeaders,
        );
        _checkResponse(r, 'GET $firstPath');
        return r;
      });
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      items.addAll((json['value'] as List).cast<Map<String, dynamic>>());
      url = json['@odata.nextLink'] as String?;
    }

    return items;
  }

  Future<dynamic> _downloadItemJson(String fileId) async =>
      decodeSyncJsonFileBody(await _downloadItem(fileId));

  /// [fileId] 的预签名下载地址（Graph item 元数据里的 `downloadUrl`）。
  Future<Uri> _itemDownloadUrl(String fileId) async {
    final metaResp = await _graphGet('/me/drive/items/$fileId');
    final meta = jsonDecode(metaResp.body) as Map<String, dynamic>;
    final downloadUrl = meta['@microsoft.graph.downloadUrl'] as String?;
    if (downloadUrl == null) {
      throw SyncBackendError('No download URL for item $fileId');
    }
    return Uri.parse(downloadUrl);
  }

  Future<http.Response> _downloadItem(String fileId) async {
    final Uri url = await _itemDownloadUrl(fileId);
    return _runOutbound('GET download $fileId', () async {
      final resp = await (await obtainSyncHttpClient()).get(url);
      if (resp.statusCode >= 400) {
        _throwDownloadError(
          resp.statusCode,
          'GET download $fileId',
          retryAfter: resp.headers['retry-after'],
        );
      }
      return resp;
    });
  }

  Future<void> _uploadJson(String folderId, String fileName, dynamic data) =>
      _uploadSmallFile(
        folderId,
        fileName,
        utf8.encode(jsonEncode(data)),
        'application/json',
      );

  /// 内存里的一整份字节写成 [folderId] 下的 [fileName]（覆盖）：小的走单请求
  /// `PUT :/content`，超过门槛的走上传会话分片。
  Future<void> _uploadSmallFile(
    String folderId,
    String fileName,
    Uint8List bytes,
    String contentType,
  ) async {
    if (bytes.length > kOneDriveSimpleUploadMaxBytes) {
      // 单请求 `PUT :/content` 对大 JSON（聚合快照）会被 Graph 以
      // 「IO error during request payload read」拒掉，与内容文件同一个 10 MiB
      // 门槛走上传会话（反馈 UHkG_OhDxQ）。
      final String uploadUrl = await _createUploadSession(folderId, fileName);
      await uploadBytesToOneDriveSession(
        client: await obtainSyncHttpClient(),
        uploadUrl: Uri.parse(uploadUrl),
        bytes: bytes,
      );
      return;
    }
    await _graphPut(
      '/me/drive/items/$folderId:/${Uri.encodeComponent(fileName)}:/content',
      bytes,
      contentType: contentType,
    );
  }

  /// `createUploadSession`：覆盖同名文件（与简单上传 `PUT :/content` 同语义）。
  Future<String> _createUploadSession(String folderId, String fileName) async {
    final resp = await _graphPost(
      '/me/drive/items/$folderId:/${Uri.encodeComponent(fileName)}:/createUploadSession',
      <String, dynamic>{
        'item': <String, dynamic>{
          '@microsoft.graph.conflictBehavior': 'replace',
        },
      },
    );
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final String? uploadUrl = json['uploadUrl'] as String?;
    if (uploadUrl == null || uploadUrl.isEmpty) {
      throw SyncBackendError('createUploadSession returned no uploadUrl');
    }
    return uploadUrl;
  }

  Future<void> _deleteItem(String fileId) async {
    await _graphDelete('/me/drive/items/$fileId');
  }

  static String _guessContentType(String fileName) =>
      guessSyncContentType(fileName);
}
