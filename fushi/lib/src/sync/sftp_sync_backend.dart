import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi/src/sync/sftp_range_read.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_backend_file_trio_mixin.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_root_migration.dart';
import 'package:fushi/src/sync/sync_staged_upload.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

/// SFTP v3 `ATTRS.mtime`（uint32，Unix 纪元**秒**，与时区无关）→ UTC 毫秒。
/// 服务器没带 ACMODTIME 标志时为 null。上传不 setstat，mtime 就是服务器写入时刻。
int? sftpMtimeToMs(int? mtimeSeconds) =>
    mtimeSeconds == null ? null : mtimeSeconds * 1000;

class SftpSyncBackend extends SyncBackend
    with SyncFolderCache, SyncBackendFileTrioMixin, SyncAssetStoreDefaults
    implements SyncAssetRangeReader, StagedUploadStore {
  SftpSyncBackend._() : _connectOverride = null;
  static final SftpSyncBackend instance = SftpSyncBackend._();

  /// 测试用：连接一律取自 [connect]，不碰真 SSH。
  @visibleForTesting
  SftpSyncBackend.withConnection(Future<SftpClient> Function() connect)
    : _connectOverride = connect;

  final Future<SftpClient> Function()? _connectOverride;

  /// Sync root folder, RELATIVE to the SFTP login directory (the user's home),
  /// never the server filesystem root. An absolute '/fushi-data' fails on
  /// a normal non-chrooted sshd (permission denied at '/'). The name is shared
  /// via [kSyncRootFolderName] so one library syncs across every backend.
  @visibleForTesting
  static const String rootFolderName = kSyncRootFolderName;

  final _opLock = AsyncMutex();
  SSHClient? _sshClient;
  SftpClient? _sftpClient;
  String? _host;
  int? _port;
  String? _username;
  String? _password;
  String? _privateKey;

  /// 上传临时名里的设备标识（[stagedUploadName]）。
  String _deviceId = '';

  /// 主机密钥的信任记录所在的库，与凭据同时取得。
  FushiDatabase? _db;

  // ── Auth ──────────────────────────────────────────────────────────

  @override
  Future<bool> get isAuthenticated async =>
      _host != null &&
      _username != null &&
      (_password != null || _privateKey != null);

  @override
  Future<String?> get currentEmail async =>
      _username != null && _host != null ? '$_username@$_host' : null;

  @override
  Future<void> authenticate({required SyncRepository repo}) async {
    final host = await repo.getSftpHost();
    final port = await repo.getSftpPort();
    final user = await repo.getSftpUsername();
    final pass = await repo.getSftpPassword();
    final key = await repo.getSftpPrivateKey();

    if (host == null || user == null) {
      throw SyncAuthError('SFTP credentials not configured');
    }
    if (pass == null && key == null) {
      throw SyncAuthError('SFTP requires either a password or private key');
    }

    _host = host;
    _port = port;
    _username = user;
    _password = pass;
    _privateKey = key;
    _deviceId = await repo.getOrCreateDeviceId();
    _db = repo.database;

    await _ensureConnected();
  }

  @override
  Future<void> signOut({required SyncRepository repo}) async {
    _disconnect();
    _host = null;
    _port = null;
    _username = null;
    _password = null;
    _privateKey = null;
    await repo.setSftpHost(null);
    await repo.setSftpUsername(null);
    await repo.setSftpPassword(null);
    await repo.setSftpPrivateKey(null);
  }

  @override
  Future<bool> restoreAuth(SyncRepository repo) async {
    final host = await repo.getSftpHost();
    final user = await repo.getSftpUsername();
    final pass = await repo.getSftpPassword();
    final key = await repo.getSftpPrivateKey();

    if (host == null || user == null) return false;
    if (pass == null && key == null) return false;

    _host = host;
    _port = await repo.getSftpPort();
    _username = user;
    _password = pass;
    _privateKey = key;
    _deviceId = await repo.getOrCreateDeviceId();
    _db = repo.database;
    return true;
  }

  @override
  Future<void> refreshAuth() async {
    // SSH connections don't have token refresh; reconnect if stale.
    if (_sshClient != null && _sshClient!.isClosed) {
      _sftpClient = null;
      _sshClient = null;
    }
  }

  // ── Folder operations ─────────────────────────────────────────────

  @override
  Future<String> findOrCreateRootFolder() => _guarded(() async {
    if (rootFolderIdCache != null) return rootFolderIdCache!;

    final sftp = await _ensureConnected();
    // Fushi 改名迁移三段（找新根 → 旧根 sftp.rename 改名 → 新建）。稳态仍
    // 是一次 stat，与旧实现的 _mkdirIfAbsent 探测同价；旧根探测仅在新根缺
    // 席时发生。结果经 rootFolderIdCache 记忆化。路径都相对登录 home。
    final String? existing = await migrateLegacySyncRoot<String>(
      find: (String name) async =>
          await _directoryExists(sftp, name) ? name : null,
      renameLegacy: (String legacyPath) async {
        await sftp.rename(legacyPath, rootFolderName);
        return rootFolderName;
      },
      onRenameError: (Object e, StackTrace st) => ErrorLogService.instance.log(
        'SftpSyncBackend.migrateLegacyRoot',
        e,
        st,
      ),
    );
    if (existing == null) {
      await _mkdirIfAbsent(sftp, rootFolderName);
    }
    rootFolderIdCache = rootFolderName;
    return rootFolderName;
  });

  @override
  Future<List<SyncFileRef>> listBooks(String rootFolderId) =>
      _guarded(() async {
        final sftp = await _ensureConnected();
        final entries = await sftp.listdir(rootFolderId);
        return entries
            .where(
              (e) =>
                  e.attr.isDirectory && e.filename != '.' && e.filename != '..',
            )
            .map(
              (e) => SyncFileRef(
                id: '$rootFolderId/${e.filename}',
                name: e.filename,
              ),
            )
            .toList();
      });

  @override
  Future<String> ensureBookFolder({
    required String bookTitle,
    required String rootFolderId,
    SyncCoverDataProvider? readCoverData,
  }) => _guarded(() async {
    final sanitized = requireBookFolderName(bookTitle);

    if (folderIdCache.containsKey(sanitized)) {
      return folderIdCache[sanitized]!;
    }

    final sftp = await _ensureConnected();
    final path = '$rootFolderId/$sanitized';
    await _mkdirIfAbsent(sftp, path);
    folderIdCache[sanitized] = path;

    final Uint8List? coverData = await readCoverData?.call();
    if (coverData != null) {
      try {
        final format = detectCoverFormat(coverData);
        final coverPath = '$path/cover_1_6.${format.extension}';
        if (!await _fileExists(sftp, coverPath)) {
          await _writeBytes(sftp, coverPath, coverData);
        }
      } catch (_) {
        /* best-effort: failure is non-critical here */
      }
    }

    return path;
  });

  // ── Metadata sync ─────────────────────────────────────────────────

  @override
  Future<SyncFileTrio> listSyncFiles(String folderId) => _guarded(() async {
    final sftp = await _ensureConnected();
    final entries = await sftp.listdir(folderId);
    final files = entries
        .where(
          (e) =>
              !e.attr.isDirectory &&
              e.filename != '.' &&
              e.filename != '..' &&
              !isStagedUploadName(e.filename),
        )
        .map(
          (e) => SyncFileRef(
            id: '$folderId/${e.filename}',
            name: e.filename,
            sizeBytes: e.attr.size,
          ),
        )
        .toList();

    return syncFileTrioFromFiles(files);
  });

  // get{Progress,Stats,AudioBook}File 三件套由 SyncBackendFileTrioMixin 提供；
  // 这里只给出 SFTP 的下载原语（已 `_guarded` 的 temp-file → utf8 → jsonDecode）。
  @override
  Future<Object?> readJsonById(String fileId) => _downloadJson(fileId);

  @override
  Future<void> updateProgressFile({
    required String folderId,
    required String? fileId,
    required TtuProgress progress,
  }) => _guarded(() async {
    final sftp = await _ensureConnected();
    final fileName = progressFileName(
      progress.lastBookmarkModified,
      progress.progress,
    );
    await _uploadJson(sftp, folderId, fileName, progress.toJson());
    await _deleteReplaced(sftp, fileId, by: '$folderId/$fileName');
  });

  @override
  Future<void> updateStatsFile({
    required String folderId,
    required String? fileId,
    required List<TtuStatistics> stats,
  }) => _guarded(() async {
    final sftp = await _ensureConnected();
    final fileName = statisticsFileName(stats);
    await _uploadJson(
      sftp,
      folderId,
      fileName,
      stats.map((s) => s.toJson()).toList(),
    );
    await _deleteReplaced(sftp, fileId, by: '$folderId/$fileName');
  });

  @override
  Future<void> updateAudioBookFile({
    required String folderId,
    required String? fileId,
    required TtuAudioBook audioBook,
  }) => _guarded(() async {
    final sftp = await _ensureConnected();
    final fileName = audioBookFileName(
      audioBook.lastAudioBookModified,
      audioBook.playbackPositionSec,
    );
    await _uploadJson(sftp, folderId, fileName, audioBook.toJson());
    await _deleteReplaced(sftp, fileId, by: '$folderId/$fileName');
  });

  // ── Content file sync ─────────────────────────────────────────────

  @override
  Future<void> uploadContentFile({
    required String folderId,
    required String fileName,
    required File file,
    SyncTransferProgress? onProgress,
  }) => _guarded(() async {
    final sftp = await _ensureConnected();
    final length = await file.length();
    await _writeStaged(
      sftp,
      '$folderId/$fileName',
      file.openRead(),
      length: length,
      onProgress: onProgress,
    );
  });

  @override
  Future<void> downloadContentFile({
    required String fileId,
    required File destination,
    SyncTransferProgress? onProgress,
  }) => _guarded(() async {
    final sftp = await _ensureConnected();
    final stat = await sftp.stat(fileId);
    final totalSize = stat.size ?? 0;

    final handle = await sftp.open(fileId, mode: SftpFileOpenMode.read);
    try {
      await writeSyncStreamToFile(
        source: handle.read(),
        destination: destination,
        totalBytes: totalSize,
        onProgress: onProgress,
      );
    } finally {
      await handle.close();
    }
  });

  @override
  Future<SyncFileRef?> findContentFile(String folderId, String fileName) =>
      _guarded(() async {
        final sftp = await _ensureConnected();
        final path = '$folderId/$fileName';
        if (!await _fileExists(sftp, path)) return null;
        return SyncFileRef(id: path, name: fileName);
      });

  // ── SyncAssetStore ────────────────────────────────────────────────
  //
  // The asset-store contract is layered on top of the same SFTP primitives the
  // legacy SyncFileRef API uses; ids are paths RELATIVE to the login home, with
  // the root namespace at [rootFolderName] and children at `'$parentId/$name'`.
  //
  // Methods that delegate to an existing API (uploadContentFile /
  // downloadContentFile / findContentFile / _downloadJson) deliberately do NOT
  // re-wrap in `_guarded`: those callees already hold the op lock + perform the
  // SyncBackend error translation, and `AsyncMutex` is NOT reentrant, so a
  // second `_guarded` here would deadlock on its own lock. The rest take their
  // own `_guarded`, mirroring findOrCreateRootFolder / listBooks / _uploadJson.

  @override
  Future<String> ensureNamespace(String name) => _guarded(() async {
    final sftp = await _ensureConnected();
    final path = '$rootFolderName/$name';
    await _mkdirIfAbsent(sftp, path);
    return path;
  });

  @override
  Future<String> ensureFolder(String parentId, String name) =>
      _guarded(() async {
        final sftp = await _ensureConnected();
        final path = '$parentId/$name';
        await _mkdirIfAbsent(sftp, path);
        return path;
      });

  @override
  Future<List<AssetEntry>> listChildren(String namespaceId) =>
      _guarded(() async {
        final sftp = await _ensureConnected();
        final entries = await sftp.listdir(namespaceId);
        return entries
            .where(
              (e) =>
                  e.filename != '.' &&
                  e.filename != '..' &&
                  !isStagedUploadName(e.filename),
            )
            .map(
              (e) => AssetEntry(
                id: '$namespaceId/${e.filename}',
                name: e.filename,
                isFolder: e.attr.isDirectory,
                sizeBytes: e.attr.size,
                modifiedAt: sftpMtimeToMs(e.attr.modifyTime),
              ),
            )
            .toList();
      });

  // ── SyncAssetRangeReader ─────────────────────────────────────────

  /// 按偏移读资产区间（云端旧名漫画包判型、云盘视频流播），与来源库 SFTP 流播同一份
  /// 实现（[openSftpFileRange]）。
  ///
  /// 只有 `stat`（拿总长、校验区间）在 op 锁里：字节流按需开句柄、可能持续整场播放，
  /// 若持锁就会把同步的其它操作堵到播放结束。SFTP 在同一条通道上多路复用请求，
  /// 句柄读与其它操作并发是协议本身支持的。读到一半连接断了，流以原始错误结束；
  /// 下一次 [_guarded] 操作发现连接已关会重连。
  @override
  Future<SyncAssetRange> openAssetRange(
    String assetId, {
    required int start,
    int? end,
  }) => _guarded(() async {
    final SftpClient sftp = await _ensureConnected();
    return openSftpFileRange(sftp, assetId, start: start, end: end);
  });

  @override
  Future<Object?> getJsonAsset(String assetId) async {
    // Delegates to the already-`_guarded` _downloadJson (no re-wrap). A missing
    // or non-JSON asset yields null per the contract; a missing file surfaces
    // as SyncNotFoundError from `_guarded`. A dropped connection is not a
    // missing file and must reach the caller.
    try {
      return await _downloadJson(assetId);
    } on SyncNotFoundError {
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> putJsonAsset(String namespaceId, String name, Object? json) =>
      _guarded(() async {
        final sftp = await _ensureConnected();
        await _uploadJson(sftp, namespaceId, name, json);
      });

  @override
  Future<Uint8List?> getBytesAsset(String assetId) async {
    // 与 getJsonAsset 同律：只有缺失的文件映射成 null，断线照常抛出。
    try {
      return await _downloadBytes(assetId);
    } on SyncNotFoundError {
      return null;
    }
  }

  @override
  Future<void> putBytesAsset(
    String namespaceId,
    String name,
    Uint8List bytes,
  ) => _guarded(() async {
    final SftpClient sftp = await _ensureConnected();
    await _writeBytes(sftp, '$namespaceId/$name', bytes);
  });

  @override
  Future<void> deleteAsset(String id, {bool isFolder = false}) =>
      _guarded(() async {
        final SftpClient sftp = await _ensureConnected();
        try {
          if (isFolder) {
            await _deleteDirRecursive(sftp, id);
          } else {
            await _deleteIfExists(sftp, id);
          }
        } on SftpStatusError catch (e) {
          // 幂等：目标（含递归过程中已不存在的目录）不存在视为成功。其它
          // SftpStatusError 透传给 _guarded 转成可重试错误。
          if (e.code == SftpStatusCode.noSuchFile) return;
          rethrow;
        }
      });

  /// 递归删除 SFTP 目录 [path]：删子文件 + 递归子目录，最后 rmdir 空目录。
  Future<void> _deleteDirRecursive(SftpClient sftp, String path) async {
    final List<SftpName> entries = await sftp.listdir(path);
    for (final SftpName e in entries) {
      if (e.filename == '.' || e.filename == '..') continue;
      final String childId = '$path/${e.filename}';
      if (e.attr.isDirectory) {
        await _deleteDirRecursive(sftp, childId);
      } else {
        await _deleteIfExists(sftp, childId);
      }
    }
    await sftp.rmdir(path);
  }

  // ── Cache ─────────────────────────────────────────────────────────
  //
  // 缓存字段 + 六个 cache 方法收敛进 [SyncFolderCache] mixin（恒等 folderId，无尾
  // 斜杠规范化）。

  // ── Test connection ───────────────────────────────────────────────

  /// 用给定凭据连一次；成功返回服务器主机密钥的指纹（界面上给用户核对）。密钥与记下的
  /// 不一致时抛 [SshHostKeyChangedException]，由界面问用户要不要改信。
  Future<String> testConnection({
    required FushiDatabase db,
    required String host,
    required int port,
    required String username,
    String? password,
    String? privateKey,
  }) async {
    if (password == null && privateKey == null) {
      throw SyncAuthError('Either password or private key is required');
    }

    try {
      final ({SSHClient ssh, SftpClient sftp}) connection = await connectSftp(
        db: db,
        host: host,
        port: port,
        username: username,
        password: password,
        identities: privateKey != null ? _parseIdentities(privateKey) : null,
      );
      unawaited(connection.ssh.close());
      return (await trustedSshHostKey(db, host, port))!;
    } on SshHostKeyChangedException {
      rethrow;
    } on SSHAuthFailError {
      throw SyncAuthError('Authentication failed');
    } on SocketException catch (e) {
      throw SyncBackendError('Connection failed: ${e.message}');
    } catch (e) {
      if (e is SyncAuthError || e is SyncBackendError) rethrow;
      throw SyncBackendError('Connection failed: $e');
    }
  }

  /// Wipe stored credentials from the repository without clearing
  /// in-memory connection state. Call [signOut] for full cleanup.
  Future<void> clearCredentials(SyncRepository repo) async {
    await repo.setSftpHost(null);
    await repo.setSftpUsername(null);
    await repo.setSftpPassword(null);
    await repo.setSftpPrivateKey(null);
  }

  // ── Private: connection management ────────────────────────────────

  Future<SftpClient> _ensureConnected() async {
    final Future<SftpClient> Function()? connectOverride = _connectOverride;
    if (connectOverride != null) return connectOverride();
    if (_sftpClient != null && _sshClient != null && !_sshClient!.isClosed) {
      return _sftpClient!;
    }

    // Tear down stale references.
    _sftpClient = null;
    _sshClient = null;

    if (_host == null || _username == null) {
      throw SyncAuthError('SFTP credentials not configured');
    }
    if (_password == null && _privateKey == null) {
      throw SyncAuthError('SFTP requires either a password or private key');
    }

    try {
      final ({SSHClient ssh, SftpClient sftp}) connection = await connectSftp(
        db: _db!,
        host: _host!,
        port: _port ?? 22,
        username: _username!,
        password: _password,
        identities: _privateKey != null ? _parseIdentities(_privateKey!) : null,
      );
      _sshClient = connection.ssh;
      return _sftpClient = connection.sftp;
    } on SshHostKeyChangedException catch (e) {
      throw SyncAuthError('$e', kind: SyncAuthFailureKind.hostKeyChanged);
    } on SSHAuthFailError {
      _disconnect();
      throw SyncAuthError('Authentication failed');
    } on SocketException catch (e) {
      _disconnect();
      throw SyncBackendError(
        'Connection failed: ${e.message}',
        isRetryable: true,
      );
    } catch (e) {
      _disconnect();
      if (e is SyncAuthError || e is SyncBackendError) rethrow;
      throw SyncBackendError('Connection failed: $e', isRetryable: true);
    }
  }

  void _disconnect() {
    // 连接多半已经断了：关闭失败无关紧要，也不等对端回应。
    _sftpClient?.close().ignore();
    _sshClient?.close().ignore();
    _sftpClient = null;
    _sshClient = null;
  }

  /// Runs [op] under the op lock and translates raw SFTP failures into the
  /// SyncBackend error contract. SyncAuthError/SyncBackendError pass through;
  /// `noSuchFile` becomes [SyncNotFoundError] (a cached folder is re-resolved,
  /// BUG-2169); any other [SftpStatusError] or transport failure becomes a
  /// RETRYABLE SyncBackendError so SyncManager retries — matching FTP/WebDAV —
  /// instead of escaping uncaught and the sync being silently skipped
  /// (HBK-AUDIT-161).
  Future<T> _guarded<T>(Future<T> Function() op) {
    return _opLock.withLock(() async {
      try {
        return await op();
      } on SyncAuthError {
        rethrow;
      } on SyncBackendError {
        rethrow;
      } on SyncAssetRangeNotSatisfiable {
        // 区间读的契约结论（起点越过文件尾），不是传输故障：连接照用、原样交出。
        rethrow;
      } on SyncAssetTooLarge {
        // 读取上限的契约结论（远端文件过大），同上：不是传输故障，也不能被
        // [getBytesAsset] 当成「不存在」吞成 null。
        rethrow;
      } on SftpStatusError catch (e) {
        // Per-file failure; the connection is still usable, so keep it.
        if (e.code == SftpStatusCode.noSuchFile) {
          throw SyncNotFoundError('SFTP error: $e');
        }
        throw SyncBackendError('SFTP error: $e', isRetryable: true);
      } catch (e) {
        // Everything reaching here is a transport/IO failure (SocketException,
        // etc.) — SyncAuthError/SyncBackendError were already rethrown above.
        // Drop the (likely dead) connection so the retry reconnects.
        _disconnect();
        throw SyncBackendError('SFTP operation failed: $e', isRetryable: true);
      }
    });
  }

  List<SSHKeyPair> _parseIdentities(String pem) {
    try {
      return SSHKeyPair.fromPem(pem);
    } catch (e) {
      throw SyncAuthError('Invalid private key: $e');
    }
  }

  // ── Private: SFTP helpers ─────────────────────────────────────────

  Future<void> _mkdirIfAbsent(SftpClient sftp, String path) async {
    try {
      final stat = await sftp.stat(path);
      if (stat.isDirectory) return;
      throw SyncBackendError('Path exists but is not a directory: $path');
    } on SftpStatusError catch (e) {
      if (e.code == SftpStatusCode.noSuchFile) {
        await sftp.mkdir(path);
        return;
      }
      rethrow;
    }
  }

  /// [path] 是否存在且是目录。存在但是普通文件 → false（迁移探测时把它当
  /// 「不存在」，落到 [_mkdirIfAbsent] 抛出清晰的「exists but is not a
  /// directory」错误，而不是把文件当根用）。
  Future<bool> _directoryExists(SftpClient sftp, String path) async {
    try {
      return (await sftp.stat(path)).isDirectory;
    } on SftpStatusError catch (e) {
      if (e.code == SftpStatusCode.noSuchFile) return false;
      rethrow;
    }
  }

  Future<bool> _fileExists(SftpClient sftp, String path) async {
    try {
      await sftp.stat(path);
      return true;
    } on SftpStatusError catch (e) {
      if (e.code == SftpStatusCode.noSuchFile) return false;
      rethrow;
    }
  }

  Future<void> _deleteIfExists(SftpClient sftp, String path) async {
    try {
      await sftp.remove(path);
    } on SftpStatusError catch (e) {
      if (e.code == SftpStatusCode.noSuchFile) return;
      rethrow;
    }
  }

  /// 新文件 [by] 传好之后删掉被它取代的 [fileId]——先删后传的话，上传失败会让远端一份
  /// 不剩（BUG-6811）。同名时刚传的就是它，不能删。
  Future<void> _deleteReplaced(
    SftpClient sftp,
    String? fileId, {
    required String by,
  }) async {
    if (fileId != null && fileId != by) await _deleteIfExists(sftp, fileId);
  }

  Future<dynamic> _downloadJson(String fileId) async =>
      jsonDecode(utf8.decode(await _downloadBytes(fileId)));

  /// 整份读 [fileId]，受 [kSyncBytesAssetMaxBytes] 上限约束（HBK-AUDIT-223）：
  /// `handle.readBytes()` 会按 stat 的大小整份收进内存，这里先看大小、超了就
  /// 一个字节都不读。
  Future<Uint8List> _downloadBytes(String fileId) => _guarded(() async {
    final sftp = await _ensureConnected();
    final handle = await sftp.open(fileId, mode: SftpFileOpenMode.read);
    try {
      final int? size = (await handle.stat()).size;
      return await readSyncAssetBytesCapped(
        handle.read(length: size),
        assetId: fileId,
        declaredLength: size,
      );
    } finally {
      await handle.close();
    }
  });

  Future<void> _uploadJson(
    SftpClient sftp,
    String folderId,
    String fileName,
    dynamic data,
  ) async {
    final path = '$folderId/$fileName';
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    await _writeBytes(sftp, path, bytes);
  }

  Future<void> _writeBytes(SftpClient sftp, String path, Uint8List bytes) =>
      _writeStaged(
        sftp,
        path,
        Stream<List<int>>.value(bytes),
        length: bytes.length,
      );

  /// 所有写入的唯一出口：先写临时名、核对大小，再改名成 [path]（见
  /// sync_staged_upload.dart）。
  Future<void> _writeStaged(
    SftpClient sftp,
    String path,
    Stream<List<int>> source, {
    required int length,
    SyncTransferProgress? onProgress,
  }) async {
    final int slash = path.lastIndexOf('/');
    final String staged =
        path.substring(0, slash + 1) +
        stagedUploadName(_deviceId, path.substring(slash + 1));
    final SftpFile handle = await sftp.open(
      staged,
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );
    try {
      try {
        int offset = 0;
        await for (final List<int> chunk in source) {
          final Uint8List bytes = Uint8List.fromList(chunk);
          await handle.writeBytes(bytes, offset: offset);
          offset += bytes.length;
          if (length > 0) onProgress?.call(offset / length, offset);
        }
      } finally {
        await handle.close();
      }
      final int? written = (await sftp.stat(staged)).size;
      if (written != null && written != length) {
        throw SyncBackendError(
          'SFTP upload incomplete: $path ($written / $length bytes)',
          isRetryable: true,
        );
      }
      SftpStatusError? refused;
      final bool published = await publishStagedUpload(
        staged: staged,
        target: path,
        rename: (String from, String to) async {
          try {
            await sftp.rename(from, to);
            return true;
          } on SftpStatusError catch (e) {
            refused = e;
            return false;
          }
        },
        remove: (String p) => _deleteIfExists(sftp, p),
      );
      if (!published) {
        throw SyncBackendError(
          'SFTP rename failed: $path ($refused)',
          isRetryable: true,
        );
      }
    } catch (_) {
      // 连接还活着的失败（磁盘配额满、改名被拒）不把半截文件留给用户占空间；断线时这里
      // 必然也失败，留下的由下一次重传覆盖。
      try {
        await sftp.remove(staged);
      } catch (_) {
        /* best-effort: failure is non-critical here */
      }
      rethrow;
    }
  }
}
