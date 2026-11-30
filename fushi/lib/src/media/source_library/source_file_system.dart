// TODO-817 M1a / TODO-1274 来源库文件系统抽象。
//
// 网络/本地来源库（local / sftp / ftp / webdav / alist transport，见 fushi_core
// MediaSources.transport）共用一套扫描契约：列目录、找同名 sidecar、读文本、
// 把网络文件落到本地临时盘。M1b 扫描器据此实现 local，TODO-1274 接入 SFTP/FTP/WebDAV。
//
// 🔴 命名红线（守卫测试钉死：test/media/source_library/source_file_system_test.dart）：
// 「来源库」域（本目录 media/source_library/）与 jidoujisho 血统的 UI 媒体源
// `abstract class MediaSource`（媒体源/标签页概念，fushi/lib/src/media/media_source.dart，
// 实现在 media/sources/）是两个语义无关的体系。本域类型一律用 SourceLibrary* /
// Source* 前缀（SourceLibraryScanner / SourceLibraryCredentialStore /
// [SourceFileSystem]），**绝不能再声明 MediaSource* 前缀的新类型**，重名会撞符号。
// 唯一例外是 drift 生成行类 MediaSourceRow（DB 层 @DataClassName，表名/列名/落库值
// 不动），消费侧统一用别名 SourceLibraryRow（source_library_row.dart）。
//
// [NetworkSourceFileSystem] 复用 sync 子系统同款传输栈（dartssh2 for SFTP,
// ftpconnect for FTP, WebDavOps for WebDAV，AListApiClient for AList/OpenList）；
// 凭据不落 configJson，由 SourceLibraryCredentialStore 解析后经
// [NetworkSourceConfig] 注入（凭据红线）。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:fushi_core/fushi_core.dart' show createScratchTempSync;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/source_library/book_library_prune.dart'
    show sourceContentFingerprint;
import 'package:fushi_engine/media/video/external_video.dart'
    show sourceEntryBasename;
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi/src/media/alist/alist_api_client.dart';
import 'package:fushi/src/media/alist/alist_source_url.dart';
import 'package:fushi/src/sync/sftp_range_read.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/webdav_ops.dart';

/// 来源文件系统列目录返回的单个条目（文件或子目录）。
///
/// 纯数据类。[path] 是该来源命名空间下的完整路径（本地=绝对磁盘路径；网络=
/// 远端路径），[name] 是 basename，[isDirectory] 区分文件/目录，[sizeBytes]
/// 仅文件可用（目录或无法获取时为 null）。
class SourceFileEntry {
  const SourceFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.sizeBytes,
    this.modifiedAt,
    this.etag,
  });

  /// 条目 basename（不含父目录）。
  final String name;

  /// 该来源命名空间下的完整路径（本地绝对路径 / 网络远端路径）。
  final String path;

  /// 是否为目录。
  final bool isDirectory;

  /// 文件字节大小；目录或不可知时为 null。本地传输恒为 null（列目录不逐文件
  /// stat，见 [LocalSourceFileSystem.listFiles]）；远端传输由列目录响应顺带给出。
  final int? sizeBytes;

  /// 修改时刻（UTC 毫秒），远端列目录响应顺带给出时才有（SFTP mtime / FTP MLSD·LIST
  /// 时间 / WebDAV `getlastmodified` / AList `modified`）；本地传输恒为 null。
  final int? modifiedAt;

  /// WebDAV `getetag`（内容一变就必须变，RFC 4918 §15.6）；其它传输为 null。
  final String? etag;

  /// 远端条目的内容指纹（[sourceContentFingerprint]：ETag 优先，否则大小 + 修改时刻）；
  /// 一样元数据都没有时为 null。本地条目不靠它，按需 stat（[localSourceContentFingerprint]）。
  String? get contentFingerprint => sourceContentFingerprint(
    sizeBytes: sizeBytes,
    modifiedAt: modifiedAt,
    etag: etag,
  );
}

/// 列目录进度回调：开始列 [dirPath] 时调用，[filesSoFar] 为此前累计找到的文件数。
typedef SourceListingProgressCallback =
    void Function(String dirPath, int filesSoFar);

/// 来源库文件系统抽象：把「列目录 / 找 sidecar / 读文本 / 拉到本地」统一成
/// 一套契约，使扫描器与具体传输（本地磁盘 vs 网络盘）解耦。
///
/// 实现见 [LocalSourceFileSystem]（M1a 落地）与 [NetworkSourceFileSystem]
/// （TODO-1274 SFTP/FTP 实连）。
abstract class SourceFileSystem {
  /// 是否为本地传输（true=磁盘直读，无需 [copyToLocal] 下载）。
  bool get isLocal;

  /// 列出 [dirPath] 下的条目。[recursive] 为 true 时深度遍历返回所有后代文件
  /// （递归模式下目录条目不单列，只返回文件，便于扫描器直接消费）。
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  });

  /// 列出 [filePath] 同目录下所有**文件**的 basename（含 [filePath] 自身）。
  ///
  /// 供 sidecar 自动挂载用（同目录同名字幕/音频），喂给 sidecar_finder 的
  /// `selectSidecarNames`。失败（目录不可读 / IO 异常）返回空列表，绝不抛。
  Future<List<String>> listSiblingNames(String filePath);

  /// 读取 [filePath] 的全文文本（UTF-8）。字幕/元数据解析用。
  Future<String> readText(String filePath);

  /// 把 [filePath] 复制/下载到本地目录 [destDir]，返回落地后的本地绝对路径。
  ///
  /// 本地传输（[isLocal]==true）原样返回 [filePath]（已在本地，无需复制）。
  /// 网络传输负责下载到 [destDir]。扫描需要把远端文件喂给只吃本地路径的
  /// 导入器（epub/视频）时调用。
  Future<String> copyToLocal(String filePath, String destDir);
}

/// 能按字节读远端文件的来源文件系统（远程曲库扫描读标签 / CUE 原始字节，反馈
/// QAondMh4M5）。只有 SFTP / WebDAV / AList 实现——FTP 读不了区间。
abstract interface class SourceByteReader {
  /// [filePath] 从 [offset] 起至多 [length] 字节；越过文件尾时交回的更短（[offset] 已在
  /// 文件尾之后交回空）。连接 / 认证 / HTTP 失败照常抛。
  Future<Uint8List> readRange(String filePath, int offset, int length);

  /// [filePath] 的全部原始字节（不做任何文本解码：CUE 的编码由音乐核心判）。
  Future<Uint8List> readBytes(String filePath);
}

/// 来源 [fs] 能否按字节读（[SourceByteReader] 且传输支持区间读）。
bool sourceSupportsByteReads(SourceFileSystem fs) => switch (fs) {
  NetworkSourceFileSystem(:final NetworkSourceConfig config) =>
    config.isSftp || config.isWebDav || config.isAList,
  SourceByteReader() => true,
  _ => false,
};

/// 从字节流里截出 [skip] 之后的 [take] 字节（服务器无视 `Range` 回 200 整文件时也对）。
/// 截够就取消订阅，不把整个文件读完。
Future<Uint8List> takeSourceByteSpan(
  Stream<List<int>> bytes, {
  required int skip,
  required int take,
}) async {
  final BytesBuilder out = BytesBuilder(copy: false);
  int toSkip = skip;
  int left = take;
  if (left <= 0) return Uint8List(0);
  await for (final List<int> chunk in bytes) {
    int start = 0;
    if (toSkip > 0) {
      if (chunk.length <= toSkip) {
        toSkip -= chunk.length;
        continue;
      }
      start = toSkip;
      toSkip = 0;
    }
    final int n = (chunk.length - start) < left ? chunk.length - start : left;
    out.add(chunk.sublist(start, start + n));
    left -= n;
    if (left == 0) break;
  }
  return out.takeBytes();
}

/// 本地磁盘实现：用 `dart:io` 直读，[isLocal] 恒 true。
///
/// 复用 sidecar_finder 的扫描语义（[listSiblingNames] 返回同目录所有文件
/// basename，由调用方喂 `selectSidecarNames`），不重复造 sidecar 匹配规则。
class LocalSourceFileSystem implements SourceFileSystem {
  const LocalSourceFileSystem({
    this.onUnreadableDirectory,
    this.onDirectoryListed,
  });

  /// 递归列目录时某个**子目录**读不了（没权限的系统目录、正被卸载的挂载点）就回调
  /// 一次并跳过它，其余目录照常列完。扫描器用它把跳过的目录记进部分失败汇总。
  /// 根目录读不了不走这里——那是整次扫描读不了，照常抛。
  final void Function(String dirPath, FileSystemException error)?
  onUnreadableDirectory;

  /// 递归列目录时每开始列一个目录回调一次（[filesSoFar] = 此前累计找到的文件数），
  /// 扫描器用它在来源页显示列目录进度（拍板台 design-nmv-scan-progress）。
  final SourceListingProgressCallback? onDirectoryListed;

  @override
  bool get isLocal => true;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async {
    final Directory dir = Directory(dirPath);
    if (!await dir.exists()) {
      // 不存在 / 读不到（盘没挂上、iOS 沙盒外未授权的安全作用域路径）必须抛：以前
      // 回空列表，扫描记成「0 个媒体、无错误」，来源页看起来扫过了却什么都没有，
      // 用户只能猜是不是子文件夹没扫（Tz04dfBf2f）。抛出后扫描器把原因落进
      // lastScanError，来源行照实显示。
      throw FileSystemException(
        'Source folder does not exist or is not accessible',
        dirPath,
      );
    }
    final List<SourceFileEntry> entries = <SourceFileEntry>[];
    // 按层列，不用 `dir.list(recursive: true)`：递归流里任何一个子目录出错（Windows
    // 盘根下的 `System Volume Information` 拒绝访问）都是一个 error 事件，`await for`
    // 收到就整条取消并抛出，整次扫描 0 入库。按层列才能做到「子目录读不了跳过它、
    // 根读不了才算扫描失败」，与游戏来源扫描器同一口径。
    List<String> level = <String>[dirPath];
    bool isRoot = true;
    while (level.isNotEmpty) {
      final List<String> next = <String>[];
      for (final String current in level) {
        onDirectoryListed?.call(current, entries.length);
        try {
          await for (final FileSystemEntity e in Directory(
            current,
          ).list(followLinks: false)) {
            if (e is File) {
              // 本地传输不 stat 每个文件取大小：扫描链路（扫描器 / 规划器）不读
              // sizeBytes，远端传输由列目录响应顺带给出零成本；而递归枚举一棵几万
              // 文件的漫画/视频树时每文件一次 `length()` 是几万次额外系统调用。唯一
              // 要大小的消费方是低频的刮削诊断导出器，它自己按需 stat。
              entries.add(
                SourceFileEntry(
                  name: p.basename(e.path),
                  path: e.path,
                  isDirectory: false,
                ),
              );
            } else if (e is Directory) {
              if (recursive) {
                next.add(e.path);
              } else {
                // 递归模式只回文件（供扫描器直接消费），非递归才单列子目录。
                entries.add(
                  SourceFileEntry(
                    name: p.basename(e.path),
                    path: e.path,
                    isDirectory: true,
                  ),
                );
              }
            }
          }
        } on FileSystemException catch (error) {
          if (isRoot) rethrow;
          onUnreadableDirectory?.call(current, error);
        }
      }
      isRoot = false;
      level = next;
    }
    // 文件系统枚举顺序不是稳定输入（NTFS 按名字、ext4 是目录哈希序），
    // 而这份清单一路流到 planScanFromFileList 的 books/videos/mangas 分类列表，
    // 再决定扫描导入的落库次序（用户可见）。在 IO 边界就定下来。
    entries.sort(
      (SourceFileEntry a, SourceFileEntry b) => a.path.compareTo(b.path),
    );
    return entries;
  }

  @override
  Future<List<String>> listSiblingNames(String filePath) async {
    try {
      final Directory dir = File(filePath).parent;
      if (!await dir.exists()) {
        return const <String>[];
      }
      final List<String> names = <String>[];
      await for (final FileSystemEntity e in dir.list(followLinks: false)) {
        if (e is File) {
          names.add(p.basename(e.path));
        }
      }
      return names;
    } catch (_) {
      return const <String>[];
    }
  }

  @override
  Future<String> readText(String filePath) => File(filePath).readAsString();

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    // 已在本地，无需复制：原样返回。
    return filePath;
  }
}

/// 网络来源连接配置（运行时值对象）。密码/私钥由 SourceLibraryCredentialStore 解析后
/// 注入，绝不落 configJson（凭据红线）。
@immutable
class NetworkSourceConfig {
  const NetworkSourceConfig({
    required this.transport,
    required this.host,
    required this.port,
    required this.username,
    this.password,
    this.privateKey,
    this.useTls = false,
    this.baseUrl,
  });

  /// 'sftp' | 'ftp' | 'webdav' | 'alist'。
  final String transport;

  /// 远端主机名/IP。
  final String host;

  /// 端口（SFTP 默认 22，FTP 默认 21）。
  final int port;

  /// 登录用户名。
  final String username;

  /// 登录密码；SFTP 可用私钥替代。
  final String? password;

  /// SFTP 私钥 PEM；无则用密码。
  final String? privateKey;

  /// FTP 是否走 FTPS（TLS）。SFTP 忽略此项。
  final bool useTls;

  /// AList / OpenList 站点根（`https://od.example.com`，可带子路径）；仅
  /// `alist` 用。条目地址 = `<baseUrl>/d/<AList 路径>`（alist_source_url.dart）。
  final String? baseUrl;

  bool get isSftp => transport == 'sftp';

  bool get isWebDav => transport == 'webdav';

  bool get isAList => transport == 'alist';
}

/// 网络传输实现（SFTP via dartssh2 / FTP via ftpconnect / WebDAV via [WebDavOps]）。
///
/// 连接惰性建立（首个列目录/下载时才连），跨调用复用同一连接，扫描结束由调用方
/// [close]。SFTP/FTP 远端路径统一用正斜杠拼接（[_joinRemote]），WebDAV 直接以完整
/// URL（PROPFIND 返回的 href）作路径，二者都与本地平台分隔符无关。
class NetworkSourceFileSystem implements SourceFileSystem, SourceByteReader {
  NetworkSourceFileSystem(this.config, {this.onDirectoryListed});

  final NetworkSourceConfig config;

  /// 同 [LocalSourceFileSystem.onDirectoryListed]：每开始列一个远端目录回调一次。
  final SourceListingProgressCallback? onDirectoryListed;

  // SFTP 连接状态。
  SSHClient? _ssh;
  SftpClient? _sftp;

  // FTP 连接状态。
  FTPConnect? _ftp;
  bool _ftpConnected = false;
  String _ftpHome = '/';

  // WebDAV 连接状态（惰性建立，按首个访问路径的 origin 派生 baseUrl）。
  WebDavOps? _dav;

  // AList / OpenList：JSON API 客户端（token 缓存在里面）+ 拉直链用的 HTTP 客户端。
  AListApiClient? _alist;
  http.Client? _alistHttp;

  @override
  bool get isLocal => false;

  // ── 远端路径工具（恒正斜杠，与宿主平台无关） ─────────────────────────

  /// 用正斜杠把目录与子项拼成远端路径（避免 Windows 宿主下 p.join 混入反斜杠）。
  static String _joinRemote(String dir, String name) {
    if (dir.isEmpty) {
      return name;
    }
    return dir.endsWith('/') ? '$dir$name' : '$dir/$name';
  }

  /// 远端路径的父目录（正斜杠语义）。
  static String _remoteDirname(String path) {
    final int slash = path.lastIndexOf('/');
    if (slash < 0) {
      return '';
    }
    if (slash == 0) {
      return '/';
    }
    return path.substring(0, slash);
  }

  /// 远端路径的 basename（正斜杠语义）。
  static String _remoteBasename(String path) {
    final int slash = path.lastIndexOf('/');
    return slash < 0 ? path : path.substring(slash + 1);
  }

  // ── SFTP ─────────────────────────────────────────────────────────

  /// 在建的 SFTP 连接。流播时播放内核会同时发好几个 `Range` 请求，各自走到这里；
  /// 不收口的话每个请求都会另起一条 SSH 连接、互相覆盖 [_ssh] / [_sftp]，被覆盖的
  /// 那几条再也没人关。
  Future<SftpClient>? _sftpConnecting;

  Future<SftpClient> _ensureSftp() {
    if (_sftp != null && _ssh != null && !_ssh!.isClosed) {
      return Future<SftpClient>.value(_sftp!);
    }
    return _sftpConnecting ??= _connectSftp().whenComplete(() {
      _sftpConnecting = null;
    });
  }

  Future<SftpClient> _connectSftp() async {
    _sftp = null;
    _ssh = null;
    final String? key = config.privateKey;
    final String? pass = config.password;
    _ssh = SSHClient(
      await SSHSocket.connect(config.host, config.port),
      username: config.username,
      onPasswordRequest: (pass != null && pass.isNotEmpty) ? () => pass : null,
      identities: (key != null && key.isNotEmpty)
          ? SSHKeyPair.fromPem(key)
          : null,
    );
    _sftp = await _ssh!.sftp();
    return _sftp!;
  }

  /// SFTP 区间读（流播用）：`[start, end]` 闭区间，[end] 为 null 或越过文件尾时截到
  /// 文件尾。返回文件总长与区间字节流；流读完或被取消时关闭远端句柄，所以调用方
  /// 不再需要时**必须**取消订阅。[start] 越过文件尾抛 [RangeError]（流播中继映射成
  /// 416）。连接断了（移动端挂起后被系统掐掉）下一次调用自动重连。
  Future<({int totalBytes, int start, int end, Stream<List<int>> bytes})>
  openSftpRange(String filePath, {required int start, int? end}) async {
    if (!config.isSftp) {
      throw UnsupportedError('Range reads are only implemented for SFTP');
    }
    final SftpClient sftp = await _ensureSftp();
    final SyncAssetRange range;
    try {
      range = await openSftpFileRange(sftp, filePath, start: start, end: end);
    } on SyncAssetRangeNotSatisfiable catch (e) {
      throw RangeError.range(start, 0, (e.totalBytes ?? 0) - 1, 'start');
    }
    return (
      totalBytes: range.totalBytes,
      start: range.start,
      end: range.end,
      bytes: range.bytes,
    );
  }

  Future<List<SourceFileEntry>> _listSftp(
    String dirPath,
    bool recursive,
  ) async {
    final SftpClient sftp = await _ensureSftp();
    final List<SourceFileEntry> result = <SourceFileEntry>[];

    Future<void> walk(String dir) async {
      onDirectoryListed?.call(dir, result.length);
      final List<SftpName> entries = await sftp.listdir(dir);
      for (final SftpName e in entries) {
        if (e.filename == '.' || e.filename == '..') {
          continue;
        }
        final String childPath = _joinRemote(dir, e.filename);
        final bool isDir = e.attr.isDirectory;
        if (isDir) {
          if (recursive) {
            await walk(childPath);
          } else {
            result.add(
              SourceFileEntry(
                name: e.filename,
                path: childPath,
                isDirectory: true,
              ),
            );
          }
        } else {
          result.add(
            SourceFileEntry(
              name: e.filename,
              path: childPath,
              isDirectory: false,
              sizeBytes: e.attr.size,
              // SFTP mtime 是秒。
              modifiedAt: e.attr.modifyTime == null
                  ? null
                  : e.attr.modifyTime! * 1000,
            ),
          );
        }
      }
    }

    await walk(dirPath);
    return result;
  }

  Future<String> _copySftp(String filePath, String destDir) async {
    final SftpClient sftp = await _ensureSftp();
    final String local = p.join(destDir, _remoteBasename(filePath));
    final SftpFile handle = await sftp.open(
      filePath,
      mode: SftpFileOpenMode.read,
    );
    final IOSink sink = File(local).openWrite();
    try {
      await for (final Uint8List chunk in handle.read()) {
        sink.add(chunk);
      }
    } finally {
      await handle.close();
      await sink.close();
    }
    return local;
  }

  Future<String> _readTextSftp(String filePath) async =>
      utf8.decode(await _readBytesSftp(filePath), allowMalformed: true);

  Future<Uint8List> _readBytesSftp(String filePath) async {
    final SftpClient sftp = await _ensureSftp();
    final SftpFile handle = await sftp.open(
      filePath,
      mode: SftpFileOpenMode.read,
    );
    try {
      return await handle.readBytes();
    } finally {
      await handle.close();
    }
  }

  Future<Uint8List> _readRangeSftp(
    String filePath,
    int offset,
    int length,
  ) async {
    final SftpClient sftp = await _ensureSftp();
    final SftpFile handle = await sftp.open(
      filePath,
      mode: SftpFileOpenMode.read,
    );
    try {
      return await takeSourceByteSpan(
        handle.read(offset: offset, length: length),
        skip: 0,
        take: length,
      );
    } finally {
      await handle.close();
    }
  }

  // ── FTP ──────────────────────────────────────────────────────────

  Future<FTPConnect> _ensureFtp() async {
    if (_ftp != null && _ftpConnected) {
      return _ftp!;
    }
    _ftp = FTPConnect(
      config.host,
      port: config.port,
      user: config.username,
      pass: config.password ?? '',
      securityType: config.useTls ? SecurityType.ftps : SecurityType.ftp,
      timeout: 30,
    );
    final bool ok = await _ftp!.connect();
    if (!ok) {
      _ftp = null;
      throw const FileSystemException('FTP authentication failed');
    }
    _ftpConnected = true;
    try {
      _ftpHome = _normalizeFtpDir(await _ftp!.currentDirectory());
    } catch (_) {
      _ftpHome = '/';
    }
    return _ftp!;
  }

  static String _normalizeFtpDir(String raw) {
    String dir = raw.trim();
    if (dir.length >= 2 && dir.startsWith('"') && dir.endsWith('"')) {
      dir = dir.substring(1, dir.length - 1);
    }
    dir = dir.replaceAll(RegExp(r'/+$'), '');
    return dir.isEmpty ? '/' : dir;
  }

  /// 把可能相对的远端路径锚定为绝对路径（FTP 递归需绝对路径，避免 cwd 漂移）。
  String _absFtp(String path) {
    if (path.startsWith('/')) {
      return path;
    }
    final String home = _ftpHome == '/' ? '' : _ftpHome;
    return _joinRemote(home.isEmpty ? '/' : home, path);
  }

  Future<List<SourceFileEntry>> _listFtp(String dirPath, bool recursive) async {
    final FTPConnect ftp = await _ensureFtp();
    final List<SourceFileEntry> result = <SourceFileEntry>[];

    Future<void> walk(String dir) async {
      onDirectoryListed?.call(dir, result.length);
      // dir 恒绝对路径：changeDirectory 用绝对路径消除 cwd 漂移。
      await ftp.changeDirectory(dir);
      final List<FTPEntry> entries = await ftp.listDirectoryContent();
      for (final FTPEntry e in entries) {
        final String name = e.name;
        if (name == '.' || name == '..' || name.isEmpty) {
          continue;
        }
        final String childPath = _joinRemote(dir, name);
        final bool isDir = e.type == FTPEntryType.dir;
        if (isDir) {
          if (recursive) {
            await walk(childPath);
          } else {
            result.add(
              SourceFileEntry(name: name, path: childPath, isDirectory: true),
            );
          }
        } else {
          result.add(
            SourceFileEntry(
              name: name,
              path: childPath,
              isDirectory: false,
              sizeBytes: e.size,
              modifiedAt: e.modifyTime?.toUtc().millisecondsSinceEpoch,
            ),
          );
        }
      }
    }

    await walk(_absFtp(dirPath));
    return result;
  }

  Future<String> _copyFtp(String filePath, String destDir) async {
    final FTPConnect ftp = await _ensureFtp();
    final String abs = _absFtp(filePath);
    final String dir = _remoteDirname(abs);
    final String name = _remoteBasename(abs);
    if (dir.isNotEmpty) {
      await ftp.changeDirectory(dir);
    }
    final String local = p.join(destDir, name);
    final bool ok = await ftp.downloadFile(name, File(local));
    if (!ok) {
      throw FileSystemException('FTP download failed', filePath);
    }
    return local;
  }

  // ── WebDAV ───────────────────────────────────────────────────────

  /// 惰性建 [WebDavOps]：baseUrl 取首个访问路径的 origin（scheme://host[:port]），
  /// 用户名/密码来自注入的 [config]。WebDAV 走 Basic 认证，认证头与具体 URL 无关，
  /// 故整个来源复用同一 ops（连接池），扫描结束由 [close] 释放。
  WebDavOps _ensureDav(String anyUrl) {
    final WebDavOps? existing = _dav;
    if (existing != null) {
      return existing;
    }
    // Uri.origin 保留 IPv6 字面量的方括号、省略默认端口；手拼 `u.host` 会丢方括号，
    // IPv6 NAS 地址拼出的 baseUrl 再被解析时端口位错乱。
    return _dav = WebDavOps(
      baseUrl: Uri.parse(anyUrl).origin,
      username: config.username,
      password: config.password ?? '',
    );
  }

  /// 确保 WebDAV 集合路径以正斜杠结尾（PROPFIND 集合多需尾斜杠，否则部分服务器
  /// 301 重定向；[WebDavOps] 关掉了 followRedirects）。
  static String _ensureTrailingSlash(String url) =>
      url.endsWith('/') ? url : '$url/';

  static String _stripTrailingSlash(String url) =>
      (url.length > 1 && url.endsWith('/'))
      ? url.substring(0, url.length - 1)
      : url;

  /// 从远端路径取末段文件名，**不做解码**。
  ///
  /// 这里的入参是 [SourceFileEntry.path]，它已经是解码态了：WebDAV 的 PROPFIND
  /// href 在 `webdav_ops.dart` 里就 `Uri.decodeFull` 过，SFTP/FTP 路径本就不是
  /// 百分号编码。原实现走 `Uri.parse(url).pathSegments`，而 `pathSegments` 会对
  /// 每段再做一次百分号解码 —— 于是页图真名含 `%`（`50% off.jpg`）时，这里在
  /// `copyToLocal` 派生本地文件名的当口直接抛 `ArgumentError: Invalid URL
  /// encoding`，整卷镜像失败；真名是 `p%20a.jpg` 时则被解成 `p a.jpg`，落地文件名
  /// 与 mokuro 的 img_path 对不上。与 `sourceEntryBasename` 同口径。
  static String _urlBasename(String url) {
    // 与来源库其它取名点共用同一个实现（`sourceEntryBasename`），不再各写一份
    // ——「远端路径末段」只该有一个答案。
    final String last = sourceEntryBasename(_stripTrailingSlash(url));
    return last.isEmpty ? _remoteBasename(url) : last;
  }

  Future<List<SourceFileEntry>> _listDav(String dirPath, bool recursive) async {
    final WebDavOps dav = _ensureDav(dirPath);
    final List<SourceFileEntry> result = <SourceFileEntry>[];

    Future<void> walk(String dirUrl) async {
      onDirectoryListed?.call(dirUrl, result.length);
      final String dir = _ensureTrailingSlash(dirUrl);
      final List<DavEntry> children = await dav.propfindChildren(dir);
      final String dirKey = _stripTrailingSlash(dir);
      for (final DavEntry e in children) {
        // Depth:1 的 PROPFIND 会把集合自身也列出来，跳过（尾斜杠归一后相等）。
        if (_stripTrailingSlash(e.href) == dirKey) {
          continue;
        }
        if (e.isCollection) {
          if (recursive) {
            await walk(e.href);
          } else {
            result.add(
              SourceFileEntry(
                name: e.displayName,
                path: _stripTrailingSlash(e.href),
                isDirectory: true,
              ),
            );
          }
        } else {
          result.add(
            SourceFileEntry(
              name: e.displayName,
              path: e.href,
              isDirectory: false,
              sizeBytes: e.contentLength,
              modifiedAt: e.modifiedAt,
              etag: e.etag,
            ),
          );
        }
      }
    }

    await walk(dirPath);
    return result;
  }

  Future<String> _copyDav(String filePath, String destDir) async {
    final WebDavOps dav = _ensureDav(filePath);
    final String local = p.join(destDir, _urlBasename(filePath));
    final HttpClientRequest req = await dav.buildRequest('GET', filePath);
    final HttpClientResponse resp = await req.close();
    dav.checkStatus(resp.statusCode, 'GET $filePath');
    final IOSink sink = File(local).openWrite();
    bool ok = false;
    try {
      await for (final List<int> chunk in resp) {
        sink.add(chunk);
      }
      ok = true;
    } finally {
      await sink.close();
      if (!ok) {
        try {
          File(local).deleteSync();
        } catch (_) {}
      }
    }
    return local;
  }

  Future<String> _readTextDav(String filePath) async =>
      utf8.decode(await _readBytesDav(filePath), allowMalformed: true);

  Future<Uint8List> _readBytesDav(String filePath) async {
    final WebDavOps dav = _ensureDav(filePath);
    final HttpClientRequest req = await dav.buildRequest('GET', filePath);
    final HttpClientResponse resp = await req.close();
    dav.checkStatus(resp.statusCode, 'GET $filePath');
    final BytesBuilder out = BytesBuilder(copy: false);
    await for (final List<int> chunk in resp) {
      out.add(chunk);
    }
    return out.takeBytes();
  }

  Future<Uint8List> _readRangeDav(
    String filePath,
    int offset,
    int length,
  ) async {
    final WebDavOps dav = _ensureDav(filePath);
    final HttpClientRequest req = await dav.buildRequest('GET', filePath);
    req.headers.set(
      HttpHeaders.rangeHeader,
      'bytes=$offset-${offset + length - 1}',
    );
    final HttpClientResponse resp = await req.close();
    if (resp.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
      await resp.drain<void>();
      return Uint8List(0);
    }
    dav.checkStatus(resp.statusCode, 'GET $filePath');
    return takeSourceByteSpan(
      resp,
      skip: resp.statusCode == HttpStatus.partialContent ? 0 : offset,
      take: length,
    );
  }

  // ── AList / OpenList ─────────────────────────────────────────────

  /// 站点根：配置缺失时抛，而不是拿空串去拼地址——那会把所有条目都算到
  /// `/d/...` 相对路径下，扫描「成功」但一条都播不了。
  String get _alistBaseUrl {
    final String? base = config.baseUrl;
    if (base == null || base.trim().isEmpty) {
      throw StateError('alist source has no baseUrl');
    }
    return base;
  }

  AListApiClient _ensureAList() => _alist ??= AListApiClient(
    baseUrl: _alistBaseUrl,
    providerId: 'alist-source',
    username: config.username,
    password: config.password,
  );

  http.Client _ensureAListHttp() => _alistHttp ??= createAppHttpIoClient();

  /// 条目地址 → AList 路径；地址不在本站点 `/d/` 命名空间下按参数错误抛。
  String _alistPathOf(String url) {
    final String? path = alistPathFromSourceUrl(
      baseUrl: _alistBaseUrl,
      url: url,
    );
    if (path == null) {
      throw ArgumentError.value(url, 'url', 'not under this AList source');
    }
    return path;
  }

  Future<List<SourceFileEntry>> _listAList(
    String dirPath,
    bool recursive,
  ) async {
    final AListApiClient api = _ensureAList();
    final String base = _alistBaseUrl;
    final List<SourceFileEntry> result = <SourceFileEntry>[];

    Future<void> walk(String path) async {
      onDirectoryListed?.call(path, result.length);
      final List<AListEntry> children = await api.listAll(path);
      for (final AListEntry e in children) {
        if (e.name.isEmpty) continue;
        final String childPath = path == '/' ? '/${e.name}' : '$path/${e.name}';
        final String url = alistSourceUrlFor(baseUrl: base, path: childPath);
        if (e.isDir) {
          if (recursive) {
            await walk(childPath);
          } else {
            result.add(
              SourceFileEntry(name: e.name, path: url, isDirectory: true),
            );
          }
        } else {
          result.add(
            SourceFileEntry(
              name: e.name,
              path: url,
              isDirectory: false,
              sizeBytes: e.sizeBytes,
              modifiedAt: DateTime.tryParse(
                e.modified ?? '',
              )?.toUtc().millisecondsSinceEpoch,
            ),
          );
        }
      }
    }

    await walk(_alistPathOf(dirPath));
    return result;
  }

  /// 最近一次换到的签名直链（远程曲库扫描对同一个文件连着要几段字节，不为每段都调一次
  /// `fs/get`）。只留一条：扫描逐文件推进，换了文件就作废。
  ({String path, String rawUrl})? _alistLastLink;

  Future<String> _alistRawUrl(String filePath) async {
    final ({String path, String rawUrl})? last = _alistLastLink;
    if (last != null && last.path == filePath) return last.rawUrl;
    final AListFileLink link = await _ensureAList().getFile(
      _alistPathOf(filePath),
    );
    _alistLastLink = (path: filePath, rawUrl: link.rawUrl);
    return link.rawUrl;
  }

  /// 经 `fs/get` 换签名直链再 GET。直链多指向存储后端或站点 `/p/` 代理，
  /// 与 API 不同源，**不带** token。[range] 给出时带 `Range` 头。
  Future<http.StreamedResponse> _openAListRaw(
    String filePath, {
    ({int offset, int length})? range,
  }) async {
    final String rawUrl = await _alistRawUrl(filePath);
    final http.Request request = http.Request('GET', Uri.parse(rawUrl));
    if (range != null) {
      request.headers[HttpHeaders.rangeHeader] =
          'bytes=${range.offset}-${range.offset + range.length - 1}';
    }
    final http.StreamedResponse resp = await _ensureAListHttp().send(request);
    if (range != null &&
        resp.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
      return resp;
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      // 签名过期等：作废缓存的直链，下次重新换。
      _alistLastLink = null;
      throw HttpException(
        'GET raw_url failed: HTTP ${resp.statusCode}',
        uri: Uri.parse(rawUrl),
      );
    }
    return resp;
  }

  Future<String> _copyAList(String filePath, String destDir) async {
    final String local = p.join(destDir, _urlBasename(filePath));
    final http.StreamedResponse resp = await _openAListRaw(filePath);
    final IOSink sink = File(local).openWrite();
    bool ok = false;
    try {
      await for (final List<int> chunk in resp.stream) {
        sink.add(chunk);
      }
      ok = true;
    } finally {
      await sink.close();
      if (!ok) {
        try {
          File(local).deleteSync();
        } catch (_) {}
      }
    }
    return local;
  }

  Future<String> _readTextAList(String filePath) async =>
      utf8.decode(await _readBytesAList(filePath), allowMalformed: true);

  Future<Uint8List> _readBytesAList(String filePath) async {
    final http.StreamedResponse resp = await _openAListRaw(filePath);
    return resp.stream.toBytes();
  }

  Future<Uint8List> _readRangeAList(
    String filePath,
    int offset,
    int length,
  ) async {
    final http.StreamedResponse resp = await _openAListRaw(
      filePath,
      range: (offset: offset, length: length),
    );
    if (resp.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
      await resp.stream.drain<void>();
      return Uint8List(0);
    }
    return takeSourceByteSpan(
      resp.stream,
      skip: resp.statusCode == HttpStatus.partialContent ? 0 : offset,
      take: length,
    );
  }

  // ── SourceFileSystem 契约 ────────────────────────────────────────

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) {
    if (config.isSftp) {
      return _listSftp(dirPath, recursive);
    }
    if (config.isWebDav) {
      return _listDav(dirPath, recursive);
    }
    if (config.isAList) {
      return _listAList(dirPath, recursive);
    }
    return _listFtp(dirPath, recursive);
  }

  @override
  Future<List<String>> listSiblingNames(String filePath) async {
    try {
      final String dir = _remoteDirname(filePath);
      final List<SourceFileEntry> entries = await listFiles(dir);
      return entries
          .where((SourceFileEntry e) => !e.isDirectory)
          .map((SourceFileEntry e) => e.name)
          .toList();
    } catch (_) {
      return const <String>[];
    }
  }

  @override
  Future<String> readText(String filePath) async {
    if (config.isSftp) {
      return _readTextSftp(filePath);
    }
    if (config.isWebDav) {
      return _readTextDav(filePath);
    }
    if (config.isAList) {
      return _readTextAList(filePath);
    }
    // FTP 无随机读文本原语：下载到临时盘再读。
    final Directory tmp = createScratchTempSync('net_src_ftp_read_');
    try {
      final String local = await _copyFtp(filePath, tmp.path);
      return utf8.decode(await File(local).readAsBytes(), allowMalformed: true);
    } finally {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  @override
  Future<Uint8List> readRange(String filePath, int offset, int length) {
    if (length <= 0) return Future<Uint8List>.value(Uint8List(0));
    if (config.isSftp) return _readRangeSftp(filePath, offset, length);
    if (config.isWebDav) return _readRangeDav(filePath, offset, length);
    if (config.isAList) return _readRangeAList(filePath, offset, length);
    throw UnsupportedError('FTP sources cannot read byte ranges');
  }

  @override
  Future<Uint8List> readBytes(String filePath) {
    if (config.isSftp) return _readBytesSftp(filePath);
    if (config.isWebDav) return _readBytesDav(filePath);
    if (config.isAList) return _readBytesAList(filePath);
    throw UnsupportedError('FTP sources cannot read raw bytes');
  }

  @override
  Future<String> copyToLocal(String filePath, String destDir) {
    if (config.isSftp) {
      return _copySftp(filePath, destDir);
    }
    if (config.isWebDav) {
      return _copyDav(filePath, destDir);
    }
    if (config.isAList) {
      return _copyAList(filePath, destDir);
    }
    return _copyFtp(filePath, destDir);
  }

  /// 关闭底层连接（扫描结束调用，幂等）。
  Future<void> close() async {
    try {
      _dav?.close();
    } catch (_) {}
    _dav = null;
    try {
      _alist?.close();
    } catch (_) {}
    _alist = null;
    try {
      _alistHttp?.close();
    } catch (_) {}
    _alistHttp = null;
    try {
      _sftp?.close();
    } catch (_) {}
    try {
      _ssh?.close();
    } catch (_) {}
    _sftp = null;
    _ssh = null;
    if (_ftp != null && _ftpConnected) {
      try {
        await _ftp!.disconnect();
      } catch (_) {}
    }
    _ftp = null;
    _ftpConnected = false;
  }
}
