import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:fushi/src/sync/pkce_oauth.dart';
import 'package:fushi/src/sync/pkce_oauth_backend_mixin.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_http.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/sync_backend_file_trio_mixin.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_root_migration.dart';
import 'package:fushi/src/sync/sync_transient_error.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// Dropbox `list_folder` 条目（FileMetadata / FolderMetadata）→ [AssetEntry]。
///
/// 修改时间取 `server_modified`（Dropbox 服务端时刻，`Z` 结尾的 ISO 8601），不取
/// `client_modified`（上传方自报）。文件夹条目没有修改时间，为 null。
AssetEntry dropboxEntryToAssetEntry(Map<String, dynamic> e) {
  final bool isFolder = e['.tag'] == 'folder';
  return AssetEntry(
    id: e['path_lower'] as String? ?? e['path_display'] as String,
    name: e['name'] as String,
    isFolder: isFolder,
    sizeBytes: isFolder ? null : (e['size'] as num?)?.toInt(),
    modifiedAt: isFolder ? null : syncIsoTimestampMs(e['server_modified']),
    revision: DropboxSyncBackend._contentRevisionOf(e),
  );
}

/// `files/create_folder_v2` 撞上同名文件夹（409 `path/conflict/folder`）：目标已经在。
class _DropboxFolderExistsError extends SyncBackendError {
  _DropboxFolderExistsError(super.message);
}

/// Dropbox sync backend via Dropbox API v2.
///
/// Auth: OAuth 2.0 PKCE flow（外壳在 [PkceOAuthBackendMixin]）.
/// Folder IDs are path strings like `/fushi-data/BookTitle`.
class DropboxSyncBackend extends SyncBackend
    with
        SyncFolderCache,
        SyncBackendFileTrioMixin,
        SyncAssetStoreDefaults,
        PkceOAuthBackendMixin
    implements RemoteListingCapable, SyncAssetRangeReader {
  DropboxSyncBackend._();
  static final DropboxSyncBackend instance = DropboxSyncBackend._();

  static const _clientId = 'dv2sk1o33j6pfi8';

  /// Whether a real OAuth app key has been configured. Until it is, the
  /// backend cannot authenticate, so the UI hides it from the picker.
  static bool get isConfigured => !_clientId.startsWith('YOUR_');

  static const _redirectUri = 'fushi://auth/dropbox';
  static const _authorizeEndpoint = 'https://www.dropbox.com/oauth2/authorize';
  static const _tokenEndpoint = 'https://api.dropboxapi.com/oauth2/token';
  static const _apiBase = 'https://api.dropboxapi.com/2';
  static const _contentBase = 'https://content.dropboxapi.com/2';
  static const _rootFolderPath = '/$kSyncRootFolderName';

  /// Shared OAuth 2.0 PKCE token exchange (verifier/challenge + code/refresh).
  static final PkceOAuthFlow _oauth = PkceOAuthFlow(
    clientId: _clientId,
    tokenEndpoint: _tokenEndpoint,
  );

  // ── Auth ──────────────────────────────────────────────────────────

  @override
  PkceOAuthFlow get oauth => _oauth;

  @override
  String get providerName => 'Dropbox';

  @override
  String get mobileRedirectUri => _redirectUri;

  /// Fixed loopback port for desktop OAuth. Dropbox requires an exact
  /// redirect-URI match, so this must be registered verbatim in the Dropbox
  /// app console as `http://localhost:9004`.
  @override
  int get desktopLoopbackPort => 9004;

  @override
  Uri buildAuthUrl(String challenge, String redirectUri) =>
      Uri.parse(_authorizeEndpoint).replace(
        queryParameters: {
          'client_id': _clientId,
          'response_type': 'code',
          'redirect_uri': redirectUri,
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'token_access_type': 'offline',
        },
      );

  @override
  Future<String?> readStoredToken(SyncRepository repo) =>
      repo.getDropboxToken();

  @override
  Future<void> writeStoredToken(SyncRepository repo, String? token) =>
      repo.setDropboxToken(token);

  @override
  Future<void> signOut({required SyncRepository repo}) async {
    // Revoke the token.
    if (accessToken != null) {
      try {
        await (await obtainSyncHttpClient()).post(
          Uri.parse('$_apiBase/auth/token/revoke'),
          headers: {'Authorization': 'Bearer $accessToken'},
        );
      } catch (_) {
        /* best-effort: failure is non-critical here */
      }
    }
    await super.signOut(repo: repo);
  }

  @override
  Future<void> fetchUserEmail() async {
    try {
      final resp = await _apiPost('/users/get_current_account', null);
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      email = json['email'] as String?;
    } catch (_) {
      // Non-fatal.
    }
  }

  // ── HTTP helpers ──────────────────────────────────────────────────

  /// 测试注入：替换普通出站请求瞬时重试的等待与时钟，测试零真实等待（BUG-2169）。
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

  Future<http.Response> _apiPost(String endpoint, Map<String, dynamic>? body) =>
      _runOutbound('POST $endpoint', () async {
        final resp = await (await obtainSyncHttpClient()).post(
          Uri.parse('$_apiBase$endpoint'),
          headers: bearerJsonHeaders,
          body: body != null ? jsonEncode(body) : null,
        );
        _checkResponse(resp, 'POST $endpoint');
        return resp;
      });

  void _checkResponse(http.Response resp, String context) {
    if (resp.statusCode == 401) {
      throw SyncAuthError('Authentication expired: $context');
    }
    if (resp.statusCode == 404) {
      throw SyncNotFoundError('Not found: $context');
    }
    if (resp.statusCode == 409) {
      // 409 是所有端点级错误的共用状态码，外层 tag（`path` / `path_lookup`）只说
      // 「路径有问题」，是不存在还是已存在要看内层。
      final error = _dropboxErrorOf(resp);
      final Object? inner = error?[error['.tag']];
      if (inner is Map<String, dynamic>) {
        if (inner['.tag'] == 'not_found') {
          throw SyncNotFoundError('Not found: $context', statusCode: 409);
        }
        final Object? conflict = inner['conflict'];
        if (inner['.tag'] == 'conflict' &&
            conflict is Map<String, dynamic> &&
            conflict['.tag'] == 'folder') {
          throw _DropboxFolderExistsError('Folder already exists: $context');
        }
      }
      if (_isTooManyWriteOperations(resp)) {
        throw SyncTransientHttpError(
          '$context failed: HTTP ${resp.statusCode} ${resp.body}',
          statusCode: resp.statusCode,
          retryAfter: parseSyncRetryAfter(
            resp.headers['retry-after'],
            clock: debugClock,
          ),
        );
      }
      throw SyncBackendError(
        '$context failed: HTTP ${resp.statusCode} ${resp.body}',
      );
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

  /// `Dropbox-API-Arg` 头的值：HTTP 头只能放 ASCII，非 ASCII 与 DEL 按 Dropbox 文档
  /// 转成 `\uXXXX`（逐 UTF-16 码元，增补平面字符即一对代理）。
  static String _apiArg(Map<String, Object?> arg) =>
      jsonEncode(arg).replaceAllMapped(
        RegExp(r'[\x7f-\uffff]'),
        (Match m) =>
            '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
      );

  // ── Folder operations ─────────────────────────────────────────────

  /// 建文件夹；同名文件夹已存在算成功（同名的是文件则照常抛）。
  Future<void> _createFolder(String path) async {
    try {
      await _apiPost('/files/create_folder_v2', {
        'path': path,
        'autorename': false,
      });
    } on _DropboxFolderExistsError {
      // 已经在了，正是想要的结果。
    }
  }

  @override
  Future<String> findOrCreateRootFolder() async {
    if (rootFolderIdCache != null) return rootFolderIdCache!;

    // Fushi 改名迁移三段（找新根 → 旧根远端 move_v2 改名 → 新建）。结果经
    // rootFolderIdCache 记忆化：每会话只真正探测一次，旧根探测仅在新根缺席时
    // 发生（迁移完成后的稳态零额外 API 往返）。
    final String? existing = await migrateLegacySyncRoot<String>(
      find: (String name) async {
        try {
          await _apiPost('/files/get_metadata', {'path': '/$name'});
          return '/$name';
        } on SyncNotFoundError {
          return null;
        }
      },
      renameLegacy: (String legacyPath) async {
        // files/move_v2 = 远端整树改名（数据原地不动）；autorename=false 保证
        // 绝不产生 `fushi-data (1)` 这种分叉根。
        await _apiPost('/files/move_v2', {
          'from_path': legacyPath,
          'to_path': _rootFolderPath,
          'autorename': false,
        });
        return _rootFolderPath;
      },
      onRenameError: (Object e, StackTrace st) => ErrorLogService.instance.log(
        'DropboxSyncBackend.migrateLegacyRoot',
        e,
        st,
      ),
    );
    if (existing != null) {
      rootFolderIdCache = existing;
      return existing;
    }

    await _createFolder(_rootFolderPath);

    rootFolderIdCache = _rootFolderPath;
    return rootFolderIdCache!;
  }

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) async {
    final entries = await _listFolder(rootFolderId);
    return entries
        .where((e) => e['.tag'] == 'folder')
        .map(
          (e) => SyncFileRef(
            id: e['path_lower'] as String? ?? e['path_display'] as String,
            name: e['name'] as String,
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

    final folderPath = '$rootFolderId/$sanitized';

    await _createFolder(folderPath);

    folderIdCache[sanitized] = folderPath;

    final Uint8List? coverData = await readCoverData?.call();
    if (coverData != null) {
      try {
        final format = detectCoverFormat(coverData);
        final coverName = 'cover_1_6.${format.extension}';
        final existing = await findContentFile(folderPath, coverName);
        if (existing == null) {
          await _uploadBytes('$folderPath/$coverName', coverData, mode: 'add');
        }
      } catch (_) {
        /* best-effort: failure is non-critical here */
      }
    }

    return folderPath;
  }

  // ── Metadata sync ─────────────────────────────────────────────────

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) async {
    final entries = await _listFolder(folderId);
    final files = entries
        .where((e) => e['.tag'] == 'file')
        .map(
          (e) => SyncFileRef(
            id: e['path_lower'] as String? ?? e['path_display'] as String,
            name: e['name'] as String,
          ),
        )
        .toList();

    return syncFileTrioFromFiles(files);
  }

  // get{Progress,Stats,AudioBook}File 三件套由 SyncBackendFileTrioMixin 提供；
  // 这里只给出 Dropbox 的下载原语（files/download API + jsonDecode）。
  @override
  Future<Object?> readJsonById(String fileId) => _downloadFileJson(fileId);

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
    await _uploadJsonFile(folderId, fileName, progress.toJson());
    // Upload-then-delete: keep the old file until the new one is uploaded so a
    // failed upload never destroys the only copy (HBK-AUDIT-048).
    if (fileId != null) await _deleteFile(fileId);
  }

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) async {
    final fileName = statisticsFileName(stats);
    await _uploadJsonFile(
      folderId,
      fileName,
      stats.map((s) => s.toJson()).toList(),
    );
    // Upload-then-delete (HBK-AUDIT-048).
    if (fileId != null) await _deleteFile(fileId);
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
    await _uploadJsonFile(folderId, fileName, audioBook.toJson());
    // Upload-then-delete (HBK-AUDIT-048).
    if (fileId != null) await _deleteFile(fileId);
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
    final Map<String, Object> commit = _overwriteCommit('$folderId/$fileName');
    if (fileLength > _uploadSessionThresholdBytes) {
      await _uploadViaSession(file, fileLength, commit, onProgress);
      return;
    }
    final apiArg = _apiArg(commit);
    await _runOutbound('POST /files/upload $fileName', () async {
      final request = http.StreamedRequest(
        'POST',
        Uri.parse('$_contentBase/files/upload'),
      );
      request.headers['Authorization'] = 'Bearer $accessToken';
      request.headers['Content-Type'] = 'application/octet-stream';
      request.headers['Dropbox-API-Arg'] = apiArg;
      request.contentLength = fileLength;

      final response = await streamUpload(
        request,
        file,
        fileLength,
        onProgress,
      );
      if (response.statusCode != 200) {
        _checkResponse(response, 'Dropbox upload');
        throw SyncBackendError(
          'Dropbox upload failed: ${response.statusCode} ${response.body}',
        );
      }
    });
  }

  // ── Upload sessions（大文件分块上传） ─────────────────────────────

  /// 单次 `files/upload` 请求 Dropbox 上限 150 MB（超了要走 upload session）。留出
  /// 余量：严格大于 128 MiB 的文件走 session，其余仍是一次请求（行为不变）。
  static const int _uploadSessionThresholdDefault = 128 * 1024 * 1024;

  /// 每次 `upload_session/append_v2` 上传的块大小。文档要求（并发 session 时）除最后
  /// 一块外须是 4 MiB（4194304）的整数倍，顺序 session 也照此取 8 MiB。
  static const int _uploadSessionChunkDefault = 8 * 1024 * 1024;

  /// 单个 session 请求遇到瞬时失败（429 / 5xx / 网络断开）的最多尝试次数。
  static const int _uploadSessionMaxAttempts = 5;

  /// 按服务端 `correct_offset` 重新对齐偏移的最多连续次数（防服务端与本端互相纠正成
  /// 死循环）。按块算：一块被收下就清零，几 GB 的文件在不稳的网络上偶尔对齐几次不会
  /// 累计到上限；finish 另有一份同样的上限（它把偏移往回拨后，补传成功也不清零）。
  static const int _uploadSessionMaxOffsetResyncs = 8;

  /// 无 `Retry-After` 时的退避基数（第 n 次重试等 base * 2^(n-1)），以及服务端给的
  /// `Retry-After` 被采信的上限。
  static const Duration _uploadRetryBaseDelay = Duration(seconds: 1);
  static const Duration _uploadRetryMaxDelay = Duration(minutes: 5);

  /// 测试注入：把 session 门槛 / 块大小调小，测试文件就不用真有上百 MB。
  @visibleForTesting
  static int? debugUploadSessionThresholdBytes;
  @visibleForTesting
  static int? debugUploadSessionChunkBytes;

  /// 测试注入：替换重试前的等待（记录时长、不真睡）。
  @visibleForTesting
  static Future<void> Function(Duration delay) debugUploadRetrySleep =
      _defaultUploadRetrySleep;

  static Future<void> _defaultUploadRetrySleep(Duration delay) =>
      Future<void>.delayed(delay);

  static int get _uploadSessionThresholdBytes =>
      debugUploadSessionThresholdBytes ?? _uploadSessionThresholdDefault;
  static int get _uploadSessionChunkBytes =>
      debugUploadSessionChunkBytes ?? _uploadSessionChunkDefault;

  /// 单次上传与 session finish 共用的 `commit`（字段必须与单次上传完全一致）。
  static Map<String, Object> _overwriteCommit(String path) => <String, Object>{
    'path': path,
    'mode': 'overwrite',
    'autorename': false,
    'mute': true,
  };

  /// `upload_session/start`（空体）→ 逐块 `append_v2`（按块从文件流式读，不整份进
  /// 内存）→ `finish`（空体 + commit）。偏移不一致（`incorrect_offset`，含瞬时失败后
  /// 服务端其实已收下那块的情况）按服务端给的 `correct_offset` 续传。
  Future<void> _uploadViaSession(
    File file,
    int total,
    Map<String, Object> commit,
    SyncTransferProgress? onProgress,
  ) async {
    void report(int done) =>
        onProgress?.call(total > 0 ? done / total : 0, done);

    final http.Response startResp = await _uploadSessionCall(
      step: 'start',
      arg: <String, Object>{'close': false},
      file: file,
      start: 0,
      length: 0,
    );
    if (startResp.statusCode != 200) {
      throw _uploadSessionError('start', startResp);
    }
    final Object? startJson = jsonDecode(startResp.body);
    final String? sessionId = startJson is Map<String, dynamic>
        ? startJson['session_id'] as String?
        : null;
    if (sessionId == null || sessionId.isEmpty) {
      throw SyncBackendError(
        'Dropbox upload session start returned no session_id',
      );
    }

    final int chunkBytes = _uploadSessionChunkBytes;
    int offset = 0;
    // 当前这块（从上一次被收下之后）连续对齐了几次；finish 往回拨偏移了几次。
    int chunkResyncs = 0;
    int finishResyncs = 0;
    int resync(http.Response resp, String step, int done) {
      final int? correct = _incorrectOffsetOf(resp);
      if (correct == null ||
          correct < 0 ||
          correct > total ||
          done >= _uploadSessionMaxOffsetResyncs) {
        throw _uploadSessionError(step, resp);
      }
      return correct;
    }

    while (true) {
      while (offset < total) {
        final int length = math.min(chunkBytes, total - offset);
        final int base = offset;
        final http.Response resp = await _uploadSessionCall(
          step: 'append_v2',
          arg: <String, Object>{
            'cursor': <String, Object>{
              'session_id': sessionId,
              'offset': offset,
            },
            'close': false,
          },
          file: file,
          start: offset,
          length: length,
          onSent: (int sent) => report(base + sent),
        );
        if (resp.statusCode == 200) {
          offset += length;
          chunkResyncs = 0;
        } else {
          offset = resync(resp, 'append_v2', chunkResyncs++);
        }
        report(offset);
      }
      final http.Response finishResp = await _uploadSessionCall(
        step: 'finish',
        arg: <String, Object>{
          'cursor': <String, Object>{'session_id': sessionId, 'offset': offset},
          'commit': commit,
        },
        file: file,
        start: offset,
        length: 0,
      );
      if (finishResp.statusCode == 200) return;
      final int correct = resync(finishResp, 'finish', finishResyncs++);
      if (correct == offset) throw _uploadSessionError('finish', finishResp);
      offset = correct;
    }
  }

  /// 发一次 session 请求，体是 [file] 的 `[start, start + length)` 区间。瞬时失败
  /// （429 / 5xx / `too_many_write_operations` / 网络异常）有界重试并采信
  /// `Retry-After`；401 先刷新 token 再重试一次（大文件可能传过 token 有效期）。
  /// 返回 200 或其它 409（由调用方解析 `incorrect_offset`）；别的错误直接抛。
  Future<http.Response> _uploadSessionCall({
    required String step,
    required Map<String, Object> arg,
    required File file,
    required int start,
    required int length,
    void Function(int sent)? onSent,
  }) async {
    final String apiArg = _apiArg(arg);
    bool refreshedAuth = false;
    int attempt = 0;
    while (true) {
      attempt++;
      final http.Response resp;
      try {
        resp = await _sendFileRange(
          Uri.parse('$_contentBase/files/upload_session/$step'),
          apiArg,
          file,
          start,
          length,
          onSent,
        );
      } on Object catch (e) {
        final bool transient = _isTransientUploadException(e);
        if (!transient || attempt >= _uploadSessionMaxAttempts) {
          if (e is SyncBackendError) rethrow;
          throw SyncBackendError(
            'Dropbox upload session $step failed: $e',
            isRetryable: transient,
          );
        }
        await debugUploadRetrySleep(_uploadRetryDelay(attempt, null));
        continue;
      }
      if (resp.statusCode == 401) {
        if (refreshedAuth) {
          throw SyncAuthError(
            'Authentication expired: Dropbox upload session $step',
          );
        }
        refreshedAuth = true;
        attempt--; // 刷新 token 不占瞬时重试的次数。
        await refreshAuth();
        continue;
      }
      if (_isTransientUploadResponse(resp)) {
        if (attempt >= _uploadSessionMaxAttempts) {
          throw _uploadSessionError(step, resp, isRetryable: true);
        }
        await debugUploadRetrySleep(_uploadRetryDelay(attempt, resp));
        continue;
      }
      if (resp.statusCode == 200 || resp.statusCode == 409) return resp;
      throw _uploadSessionError(step, resp);
    }
  }

  /// 把 [file] 的 `[start, start + length)` 流式写进请求体（每次现开一个只读区间，
  /// 不把整块读进内存），已发字节数经 [onSent] 回报。读文件出错抛
  /// [SyncBackendError]（不可重试）；网络异常原样抛给重试层。
  Future<http.Response> _sendFileRange(
    Uri url,
    String apiArg,
    File file,
    int start,
    int length,
    void Function(int sent)? onSent,
  ) async {
    final http.StreamedRequest request = http.StreamedRequest('POST', url)
      ..headers['Authorization'] = 'Bearer $accessToken'
      ..headers['Content-Type'] = 'application/octet-stream'
      ..headers['Dropbox-API-Arg'] = apiArg
      ..contentLength = length;
    final Future<http.StreamedResponse> responseFuture =
        (await obtainSyncHttpClient()).send(request);
    Object? pumpError;
    try {
      if (length > 0) {
        int sent = 0;
        await request.sink.addStream(
          file.openRead(start, start + length).map((List<int> chunk) {
            sent += chunk.length;
            onSent?.call(sent);
            return chunk;
          }),
        );
      }
    } catch (e) {
      pumpError = e;
    } finally {
      await request.sink.close();
    }
    final http.StreamedResponse streamed;
    try {
      streamed = await responseFuture;
    } catch (_) {
      if (pumpError != null) {
        throw SyncBackendError('Upload failed reading file: $pumpError');
      }
      rethrow;
    }
    if (pumpError != null) {
      // 先把响应体读完（不留悬空连接），再报本地读文件错误。
      await streamed.stream.drain<void>();
      throw SyncBackendError('Upload failed reading file: $pumpError');
    }
    return http.Response.fromStream(streamed);
  }

  static bool _isTransientUploadException(Object e) =>
      e is SocketException ||
      e is HttpException ||
      e is http.ClientException ||
      e is TimeoutException;

  static bool _isTransientUploadResponse(http.Response resp) {
    if (resp.statusCode == 429 || resp.statusCode >= 500) return true;
    // `too_many_write_operations`（同命名空间并发写冲突）文档建议重试：finish 的
    // UploadSessionFinishError 里可能直接是这个 tag，也可能包在 `path`（WriteError）里。
    return resp.statusCode == 409 && _isTooManyWriteOperations(resp);
  }

  static bool _isTooManyWriteOperations(http.Response resp) {
    final Map<String, dynamic>? error = _dropboxErrorOf(resp);
    if (error == null) return false;
    const String tag = 'too_many_write_operations';
    if (error['.tag'] == tag) return true;
    final Object? path = error['path'];
    return error['.tag'] == 'path' &&
        path is Map<String, dynamic> &&
        path['.tag'] == tag;
  }

  /// 服务端给了 `Retry-After`（秒数或 HTTP 日期）就照办（封顶
  /// [_uploadRetryMaxDelay]），否则指数退避。
  static Duration _uploadRetryDelay(int attempt, http.Response? resp) {
    final Duration? hinted = parseSyncRetryAfter(
      resp?.headers['retry-after'],
      maxDelay: _uploadRetryMaxDelay,
      clock: debugClock,
    );
    if (hinted != null) return hinted;
    return _uploadRetryBaseDelay * (1 << (attempt - 1).clamp(0, 8));
  }

  static Map<String, dynamic>? _dropboxErrorOf(http.Response resp) {
    try {
      final Object? body = jsonDecode(resp.body);
      if (body is! Map<String, dynamic>) return null;
      final Object? error = body['error'];
      return error is Map<String, dynamic> ? error : null;
    } on FormatException {
      return null;
    }
  }

  /// 409 `incorrect_offset` 里的 `correct_offset`：append_v2 直接是
  /// `{".tag": "incorrect_offset", "correct_offset": N}`，finish 包在
  /// `lookup_failed` 里。不是这类错误返回 null。
  static int? _incorrectOffsetOf(http.Response resp) {
    if (resp.statusCode != 409) return null;
    Map<String, dynamic>? error = _dropboxErrorOf(resp);
    if (error?['.tag'] == 'lookup_failed') {
      final Object? lookup = error?['lookup_failed'];
      error = lookup is Map<String, dynamic> ? lookup : null;
    }
    if (error?['.tag'] != 'incorrect_offset') return null;
    return (error?['correct_offset'] as num?)?.toInt();
  }

  static SyncBackendError _uploadSessionError(
    String step,
    http.Response resp, {
    bool isRetryable = false,
  }) => SyncBackendError(
    'Dropbox upload session $step failed: ${resp.statusCode} ${resp.body}',
    isRetryable: isRetryable,
  );

  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
  }) async {
    final apiArg = _apiArg({'path': fileId});
    await _runOutbound('POST /files/download $fileId', () async {
      final request = http.Request(
        'POST',
        Uri.parse('$_contentBase/files/download'),
      );
      request.headers['Authorization'] = 'Bearer $accessToken';
      request.headers['Dropbox-API-Arg'] = apiArg;

      final streamedResp = await (await obtainSyncHttpClient()).send(request);
      if (streamedResp.statusCode >= 400) {
        final http.Response errResp = await http.Response.fromStream(
          streamedResp,
        );
        _checkResponse(errResp, 'Download $fileId');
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
    final path = '$folderId/$fileName';
    try {
      final resp = await _apiPost('/files/get_metadata', {'path': path});
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      return SyncFileRef(
        id: json['path_lower'] as String? ?? json['path_display'] as String,
        name: json['name'] as String,
      );
    } on SyncNotFoundError {
      return null;
    }
  }

  // ── SyncAssetRangeReader（云盘视频流播） ──────────────────────────

  /// `files/get_temporary_link` 的直链有效期 4 小时、免鉴权、支持 Range。本地只信
  /// 3 小时，过期或被拒即现取；绝不落库。
  final PresignedLinkCache _temporaryLinks = PresignedLinkCache(
    ttl: const Duration(hours: 3),
  );

  /// 退出登录 / 换账号走这里（`signOut` 与设置页都会调）：直链属于签发它的账号——
  /// 资产 id 就是路径，换了账号同一路径是另一个文件——与文件夹缓存一起作废。
  @override
  void clearCache() {
    super.clearCache();
    _temporaryLinks.clear();
  }

  @override
  Future<SyncAssetRange> openAssetRange(
    String assetId, {
    required int start,
    int? end,
  }) async => openPresignedAssetRange(
    client: await obtainSyncHttpClient(),
    cache: _temporaryLinks,
    assetId: assetId,
    fetchLink: () => _fetchTemporaryLink(assetId),
    start: start,
    end: end,
  );

  /// [path] 是 [AssetEntry.id]（Dropbox 上即小写路径）。
  Future<Uri> _fetchTemporaryLink(String path) => retryAfterAuthRefresh(
    refreshAuth,
    () async {
      final resp = await _apiPost('/files/get_temporary_link', {'path': path});
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final link = json['link'] as String?;
      if (link == null || link.isEmpty) {
        throw SyncBackendError('No temporary link for $path');
      }
      return Uri.parse(link);
    },
  );

  // ── Cache ─────────────────────────────────────────────────────────
  //
  // 缓存字段 + 六个 cache 方法收敛进 [SyncFolderCache] mixin（恒等 folderId，无尾
  // 斜杠规范化）。

  // ── SyncAssetStore ────────────────────────────────────────────────

  @override
  Future<String> ensureNamespace(String name) async {
    // Top-level namespace == a folder directly under the root path.
    return ensureFolder(_rootFolderPath, name);
  }

  @override
  Future<String> ensureFolder(String parentId, String name) async {
    final folderPath = '$parentId/$name';
    await _createFolder(folderPath);
    return folderPath;
  }

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) async {
    final entries = await _listFolder(namespaceId);
    return entries.map(dropboxEntryToAssetEntry).toList();
  }

  /// 文件条目的内容版本标记：`content_hash`（内容哈希）优先，没有时退到 `rev`
  /// （每次写入都换新）。文件夹两者都没有，返回 null。
  static String? _contentRevisionOf(Map<String, dynamic> entry) {
    final Object? hash = entry['content_hash'];
    if (hash is String && hash.isNotEmpty) return 'content_hash:$hash';
    final Object? rev = entry['rev'];
    return rev is String && rev.isNotEmpty ? 'rev:$rev' : null;
  }

  @override
  Future<Object?> getJsonAsset(String assetId) async {
    return _downloadFileJson(assetId);
  }

  @override
  Future<void> putJsonAsset(
    String namespaceId,
    String name,
    Object? json,
  ) async {
    await _uploadJsonFile(namespaceId, name, json);
  }

  @override
  Future<Uint8List?> getBytesAsset(String assetId) => _runOutbound(
    'POST /files/download $assetId',
    () => downloadSyncAssetBytesCapped(
      http.Request('POST', Uri.parse('$_contentBase/files/download'))
        ..headers.addAll(_downloadHeaders(assetId)),
      assetId: assetId,
      onError: (http.Response resp) {
        _checkResponse(resp, 'Download $assetId');
        throw SyncBackendError(
          'Download failed: HTTP ${resp.statusCode} ${resp.body}',
        );
      },
    ),
  );

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _uploadBytes('$namespaceId/$name', bytes, mode: 'overwrite');

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) async {
    // AssetEntry.id 对 Dropbox 是路径串；delete_v2 对文件夹递归删，
    // _deleteFile 已吞 not-found，天然幂等，isFolder 无需分支。其它错误
    // （网络/权限/协议）必须自然抛出，否则 UI 会把真实失败误报为「已删除」。
    await _deleteFile(id);
  }

  // ── Private helpers ───────────────────────────────────────────────

  /// 一次递归列出整个同步根：Dropbox 的 `list_folder` 原生支持 `recursive`，返回的
  /// 每个条目都带完整路径，本地按「同步根的直接子文件夹」归位即可。
  ///
  /// 与逐本列举拿到的是同一批文件名，只是一次拿完（分页仍走同一个 cursor 循环）。
  @override
  Future<RemoteListingSnapshot?> snapshotListing(String rootFolderId) async {
    try {
      final List<Map<String, dynamic>> entries = await _listFolder(
        rootFolderId,
        recursive: true,
      );
      final String prefix = rootFolderId.endsWith('/')
          ? rootFolderId
          : '$rootFolderId/';
      final String prefixLower = prefix.toLowerCase();

      final RemoteListingBuilder builder = RemoteListingBuilder();
      for (final Map<String, dynamic> e in entries) {
        final String? display =
            e['path_display'] as String? ?? e['path_lower'] as String?;
        final String? name = e['name'] as String?;
        if (display == null || name == null) continue;
        if (!display.toLowerCase().startsWith(prefixLower)) continue;

        final List<String> rel = display
            .substring(prefix.length)
            .split('/')
            .where((String p) => p.isNotEmpty)
            .toList();
        final bool isFolder = e['.tag'] == 'folder';
        final String id =
            e['path_lower'] as String? ?? e['path_display'] as String;

        // 深度 1 = 同步根的直接子项；深度 2 = 某个书文件夹 / 命名空间下的条目。
        // 更深的层级当前布局里不存在，忽略而不是硬塞进某个文件夹。
        if (rel.length == 1) {
          if (isFolder) builder.addFolder(rel.first);
        } else if (rel.length == 2) {
          builder.addEntry(
            parentName: rel.first,
            name: name,
            id: id,
            isFolder: isFolder,
          );
        }
      }
      return builder.build();
    } catch (e) {
      debugPrint('[dropbox] snapshotListing failed, falling back: $e');
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _listFolder(
    String path, {
    bool recursive = false,
  }) async {
    final resp = await _apiPost('/files/list_folder', {
      'path': path,
      'include_deleted': false,
      if (recursive) 'recursive': true,
    });
    var json = jsonDecode(resp.body) as Map<String, dynamic>;
    final entries = (json['entries'] as List).cast<Map<String, dynamic>>();

    while (json['has_more'] == true) {
      final contResp = await _apiPost('/files/list_folder/continue', {
        'cursor': json['cursor'] as String,
      });
      json = jsonDecode(contResp.body) as Map<String, dynamic>;
      entries.addAll((json['entries'] as List).cast<Map<String, dynamic>>());
    }

    return entries;
  }

  Future<dynamic> _downloadFileJson(String fileId) async =>
      decodeSyncJsonFileBody(await _downloadFile(fileId));

  /// `/files/download` 的请求头（[_downloadFile] 与 [getBytesAsset] 共用）。
  Map<String, String> _downloadHeaders(String fileId) => <String, String>{
    'Authorization': 'Bearer $accessToken',
    'Dropbox-API-Arg': _apiArg({'path': fileId}),
  };

  Future<http.Response> _downloadFile(String fileId) =>
      _runOutbound('POST /files/download $fileId', () async {
        final resp = await (await obtainSyncHttpClient()).post(
          Uri.parse('$_contentBase/files/download'),
          headers: _downloadHeaders(fileId),
        );
        if (resp.statusCode >= 400) {
          _checkResponse(resp, 'Download $fileId');
        }
        return resp;
      });

  Future<void> _uploadJsonFile(
    String folderId,
    String fileName,
    dynamic data,
  ) async {
    final bytes = utf8.encode(jsonEncode(data));
    await _uploadBytes('$folderId/$fileName', bytes, mode: 'overwrite');
  }

  Future<void> _uploadBytes(
    String path,
    List<int> bytes, {
    String mode = 'add',
  }) async {
    final apiArg = _apiArg({
      'path': path,
      'mode': mode,
      'autorename': false,
      'mute': true,
    });

    await _runOutbound('POST /files/upload $path', () async {
      final resp = await (await obtainSyncHttpClient()).post(
        Uri.parse('$_contentBase/files/upload'),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Dropbox-API-Arg': apiArg,
          'Content-Type': 'application/octet-stream',
        },
        body: bytes,
      );

      if (resp.statusCode >= 400) {
        _checkResponse(resp, 'Upload $path');
      }
    });
  }

  Future<void> _deleteFile(String path) async {
    try {
      await _apiPost('/files/delete_v2', {'path': path});
    } on SyncNotFoundError {
      // 已经没有了，删除即达成。
    }
  }
}
