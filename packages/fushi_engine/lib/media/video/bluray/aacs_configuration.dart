import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

/// libaacs 约定的系统配置目录名（`%APPDATA%/aacs`、`~/.config/aacs`…）：用户自己放
/// 密钥库的地方，不归 app 管；与 app 的副本区域 [EngineStorageArea.aacs] 只是同名。
const String _kLibaacsConfigDirName = 'aacs';

/// Uses the shared app/headless proxy policy; tests may override or disable it.
Future<http.Client> Function()? aacsHttpClientFactory = () async =>
    createAppHttpIoClient();

/// Explicit local configuration is authoritative, including a missing match.
String? aacsKeyDbPathOverride;

/// 测试用：替换平台标准 KEYDB 位置（真实位置在用户目录下，测试既不能写也
/// 不该读到开发机上的真实文件）。
@visibleForTesting
List<String>? aacsStandardConfigurationsForTesting;

/// The database provider documented by LibreELEC's Blu-ray playback guide.
/// Its fv_download.php?reduced endpoint redirects to this same-host archive.
const String aacsConfigurationDownloadUrl =
    'https://fvonline-db.bplaced.net/export/keydb_red.zip';

enum AacsConfigurationError {
  missingConfiguration,
  networkFailure,
  unsupportedDisc,
  discNotMatched,
  invalidConfiguration,
}

class AacsConfigurationException implements Exception {
  const AacsConfigurationException(this.code);
  final AacsConfigurationError code;

  @override
  String toString() => 'AacsConfigurationException(${code.name})';
}

/// 只约束**下载来**的压缩包解出的大小（不可信网络输入防解压炸弹）；
/// 本地 KEYDB 走流式扫描，不设大小上限。
const int _maxConfigurationBytes = 64 * 1024 * 1024;
const int _maxDownloadBytes = 24 * 1024 * 1024;
final Map<String, Future<Uint8List>> _downloads = {};
final Map<String, DateTime> _downloadedAt = {};

/// Loads only an exact disc-ID VUK; titles never establish identity.
Future<({Uint8List unitKeyFile, Uint8List volumeUniqueKey})>
loadAacsConfiguration(String discRoot) async {
  if (await io.Directory(p.join(discRoot, 'AACS2')).exists() ||
      await io.Directory(p.join(discRoot, 'BDSVM')).exists()) {
    throw const AacsConfigurationException(
      AacsConfigurationError.unsupportedDisc,
    );
  }
  final io.File unitFile = io.File(p.join(discRoot, 'AACS', 'Unit_Key_RO.inf'));
  final Uint8List unitBytes;
  try {
    if (!await unitFile.exists() ||
        await unitFile.length() < 16 ||
        await unitFile.length() > 1024 * 1024) {
      throw const AacsConfigurationException(
        AacsConfigurationError.unsupportedDisc,
      );
    }
    unitBytes = await unitFile.readAsBytes();
  } on io.FileSystemException {
    throw const AacsConfigurationException(
      AacsConfigurationError.unsupportedDisc,
    );
  }
  return loadAacsConfigurationForUnitKeyFile(unitBytes);
}

/// [loadAacsConfiguration] 的密钥查找本体，输入是盘上 `AACS/Unit_Key_RO.inf` 的字节：
/// 盘身份 = 它的 SHA-1。远端原盘（第二期）在 client 侧用它——那张盘不在本机文件
/// 系统上，`Unit_Key_RO.inf` 是从 host 的盘目录共享取来的，KEYDB 仍是**本机**的
/// （与本地加密盘同一套查找顺序：显式指定 → 标准位置 → 应用缓存 → 下载）。
Future<({Uint8List unitKeyFile, Uint8List volumeUniqueKey})>
loadAacsConfigurationForUnitKeyFile(Uint8List unitBytes) async {
  if (unitBytes.length < 16 || unitBytes.length > 1024 * 1024) {
    throw const AacsConfigurationException(
      AacsConfigurationError.unsupportedDisc,
    );
  }
  final String discId = sha1.convert(unitBytes).toString();
  final String? override = aacsKeyDbPathOverride;
  if (override != null) {
    final io.File file = io.File(override);
    if (!await file.exists()) {
      throw const AacsConfigurationException(
        AacsConfigurationError.missingConfiguration,
      );
    }
    final Uint8List? key;
    try {
      key = await _scanKeyDb(file, discId);
    } on io.FileSystemException {
      // 显式指定的文件是唯一权威来源：读不了就是配置本身坏了。
      throw const AacsConfigurationException(
        AacsConfigurationError.invalidConfiguration,
      );
    }
    if (key == null) {
      throw const AacsConfigurationException(
        AacsConfigurationError.discNotMatched,
      );
    }
    return (unitKeyFile: unitBytes, volumeUniqueKey: key);
  }

  final io.Directory support = await enginePaths.supportRootDirectory();
  final io.File cache = io.File(
    p.join(EngineStorageArea.aacs.pathUnder(support.path), 'keydb.cfg'),
  );
  bool sawUnreadable = false;
  for (final String candidate in [..._standardConfigurations(), cache.path]) {
    final io.File file = io.File(candidate);
    try {
      if (!await file.exists()) continue;
      final Uint8List? key = await _scanKeyDb(file, discId);
      if (key != null) return (unitKeyFile: unitBytes, volumeUniqueKey: key);
    } on io.FileSystemException {
      // 回退链上的一个候选读不了（ACL 拒读、IO 错误）只说明这一处不可用，
      // 不代表配置无效：继续问下一个候选、应用缓存，最后才下载。
      sawUnreadable = true;
    }
  }
  if (aacsHttpClientFactory == null) {
    throw AacsConfigurationException(
      sawUnreadable
          ? AacsConfigurationError.invalidConfiguration
          : AacsConfigurationError.missingConfiguration,
    );
  }
  // Avoid repeatedly downloading for discs absent from a freshly fetched DB.
  final DateTime? fetchedAt = _downloadedAt[cache.path];
  if (fetchedAt != null &&
      DateTime.now().difference(fetchedAt) < const Duration(hours: 6)) {
    throw const AacsConfigurationException(
      AacsConfigurationError.discNotMatched,
    );
  }
  final Future<Uint8List> download = _downloads.putIfAbsent(
    cache.path,
    () => _downloadConfiguration(cache),
  );
  final Uint8List database;
  try {
    database = await download;
  } finally {
    if (identical(_downloads[cache.path], download)) {
      _downloads.remove(cache.path);
    }
  }
  final Uint8List? key = _findKey(database, discId);
  if (key == null) {
    throw const AacsConfigurationException(
      AacsConfigurationError.discNotMatched,
    );
  }
  return (unitKeyFile: unitBytes, volumeUniqueKey: key);
}

List<String> _standardConfigurations() {
  final List<String>? forTesting = aacsStandardConfigurationsForTesting;
  if (forTesting != null) return forTesting;
  final Map<String, String> env = io.Platform.environment;
  final List<String> roots = [];
  if (io.Platform.isWindows) {
    for (final String name in ['APPDATA', 'PROGRAMDATA']) {
      final String? root = env[name];
      if (root != null && root.isNotEmpty) {
        roots.add(p.join(root, _kLibaacsConfigDirName));
      }
    }
  } else if (!io.Platform.isAndroid && !io.Platform.isIOS) {
    final String? home = env['HOME'];
    final String? xdg = env['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      roots.add(p.join(xdg, _kLibaacsConfigDirName));
    }
    if (home != null && home.isNotEmpty) {
      roots.add(p.join(home, '.config', _kLibaacsConfigDirName));
      if (io.Platform.isMacOS) {
        roots.add(
          p.join(home, 'Library', 'Preferences', _kLibaacsConfigDirName),
        );
      }
    }
  }
  return [
    for (final String root in roots)
      for (final String name in ['KEYDB.cfg', 'keydb.cfg']) p.join(root, name),
  ];
}

/// 一行 KEYDB 条目：`<discId> = <title> | … | V | <VUK> …`。KEYDB 的条目从不跨行，
/// 所以逐行匹配与整文件多行匹配等价。
final RegExp _keyDbEntry = RegExp(
  r'^\s*(?:0x)?([0-9a-f]{40})\s*=.*?\|\s*V\s*\|\s*(?:0x)?([0-9a-f]{32})(?=\s|\||$)',
  caseSensitive: false,
);

/// 在本地 KEYDB 里逐行流式找本盘的 VUK。
///
/// 完整版 KEYDB 可达上百 MB：整读进内存再正则，既让内存随文件大小涨，又逼出
/// 「超过上限就判配置无效」这条人为边界——它会把合法的完整库当坏文件，并截断
/// 后面的缓存 / 下载回退。流式扫描的内存与文件大小无关，命中即停。
/// 读不了（权限 / IO 错误）照实抛 [io.FileSystemException]，由调用方按来源定性。
///
/// 用 [io.RandomAccessFile] 分块读而不是 `openRead()`：实测 Windows 上被别的句柄
/// 字节锁住的文件（errno 33），`openRead()` 的流既不报错也不结束、句柄一直占着，
/// 播放就挂死在这里；`read()` 则如实抛 [io.FileSystemException]。
///
/// 整段扫描跑在后台 isolate（[Isolate.run]）：逐块 Latin-1 解码 + 小写副本 + 子串
/// 搜索对上百 MB 的完整库是秒级 CPU，此前在 UI isolate 上分块跑，视频库封面回填
/// 碰到蓝光原盘时每块堵 UI 十几到几十毫秒（2026-11-22 实测滚视频库 33 ms 一段）。
/// 后台 isolate 里用同步读：没有事件循环可让，[io.FileSystemException] 照样经
/// [Isolate.run] 原样抛回调用方。
Future<Uint8List?> _scanKeyDb(io.File file, String discId) {
  final String path = file.path;
  return runIsolateWithRoots(() => _scanKeyDbSync(path, discId));
}

Uint8List? _scanKeyDbSync(String path, String discId) {
  final io.RandomAccessFile handle = io.File(path).openSync();
  try {
    // Latin-1 一字节一字符：块边界切不坏字符，只需把末尾半行留到下一块。
    String carry = '';
    while (true) {
      final Uint8List chunk = handle.readSync(_keyDbScanChunkBytes);
      if (chunk.isEmpty) return _findKeyInText(carry, discId);
      final String text = carry + latin1.decode(chunk);
      final int lastBreak = text.lastIndexOf('\n');
      final Uint8List? key = lastBreak < 0
          ? null
          : _findKeyInText(text.substring(0, lastBreak), discId);
      if (key != null) return key;
      carry = text.substring(lastBreak + 1);
      // 没有换行的超长残段不可能是一条 KEYDB 条目（例如误放的二进制文件），
      // 丢掉它，内存才真的与文件大小无关。
      if (carry.length > _keyDbScanChunkBytes) carry = '';
    }
  } finally {
    handle.closeSync();
  }
}

const int _keyDbScanChunkBytes = 1024 * 1024;

Uint8List? _findKey(Uint8List bytes, String discId) =>
    _findKeyInText(latin1.decode(bytes), discId);

// Latin-1 preserves ASCII syntax even when provider titles use legacy bytes.
//
// 先在小写副本里做原生子串搜索找盘 ID，只对命中的那一行跑正则：逐行正则在上百
// MB 的完整库上要跑几十秒到几分钟（CI 上 65 MiB 实测超过 2 分钟）。现在整段
// 扫描在后台 isolate（见 [_scanKeyDb]），这里的子串预筛仍决定扫描总耗时。Latin-1 字符的小写映射不改长度，副本下标可直接用于原文。
Uint8List? _findKeyInText(String text, String discId) {
  final String lower = text.toLowerCase();
  int from = 0;
  while (true) {
    final int hit = lower.indexOf(discId, from);
    if (hit < 0) return null;
    final int start = lower.lastIndexOf('\n', hit) + 1;
    int end = lower.indexOf('\n', hit);
    if (end < 0) end = lower.length;
    final Uint8List? key = _matchKeyDbLine(text.substring(start, end), discId);
    if (key != null) return key;
    from = end;
  }
}

Uint8List? _matchKeyDbLine(String line, String discId) {
  final RegExpMatch? match = _keyDbEntry.firstMatch(line);
  if (match == null || match.group(1)!.toLowerCase() != discId) return null;
  final String hex = match.group(2)!;
  return Uint8List.fromList([
    for (int index = 0; index < 32; index += 2)
      int.parse(hex.substring(index, index + 2), radix: 16),
  ]);
}

Future<Uint8List> _downloadConfiguration(io.File cache) async {
  http.Client? client;
  io.File? temporary;
  try {
    client = await aacsHttpClientFactory!();
    final http.Request request = http.Request(
      'GET',
      Uri.parse(aacsConfigurationDownloadUrl),
    )..followRedirects = false;
    final http.StreamedResponse response = await client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > _maxDownloadBytes) {
      throw const AacsConfigurationException(
        AacsConfigurationError.networkFailure,
      );
    }
    final Uint8List zip = await _boundedBytes(
      response.stream,
      _maxDownloadBytes,
    ).timeout(const Duration(minutes: 2));
    final Uint8List database = await _extractDatabase(zip);
    await cache.parent.create(recursive: true);
    temporary = io.File(
      '${cache.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temporary.writeAsBytes(database, flush: true);
    await temporary.rename(cache.path);
    _downloadedAt[cache.path] = DateTime.now();
    return database;
  } on AacsConfigurationException {
    rethrow;
  } on Exception {
    // 只接网络 / 文件这类业务失败（解析畸形 ZIP 已在 [_extractDatabase] 里换成
    // [AacsConfigurationException]）：原生库加载失败照原样抛出，不说成「网络失败」。
    // Never include response/configuration content or exception payloads.
    throw const AacsConfigurationException(
      AacsConfigurationError.networkFailure,
    );
  } finally {
    client?.close();
    if (temporary != null && await temporary.exists()) {
      await temporary.delete();
    }
  }
}

Future<Uint8List> _boundedBytes(Stream<List<int>> source, int limit) async {
  final BytesBuilder builder = BytesBuilder(copy: false);
  await for (final List<int> chunk in source) {
    if (builder.length + chunk.length > limit) {
      throw const AacsConfigurationException(
        AacsConfigurationError.invalidConfiguration,
      );
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}

Future<Uint8List> _extractDatabase(Uint8List bytes) async {
  // 在 try 外取库：原生库缺失是部署错误，不能被下面的 catch 改写成「配置无效」。
  final FushiCompute compute = FushiCompute.require();
  final ({Uint8List decoded, int? crc32}) unpacked;
  try {
    // Bound entry counts before archive parses/allocates central-directory
    // objects. This provider publishes a single ordinary (non-ZIP64) file.
    final ByteData zipHeader = ByteData.sublistView(bytes);
    int endRecord = -1;
    for (
      int offset = bytes.length - 22;
      offset >= 0 && offset >= bytes.length - 65557;
      offset--
    ) {
      if (zipHeader.getUint32(offset, Endian.little) == 0x06054b50 &&
          offset + 22 + zipHeader.getUint16(offset + 20, Endian.little) ==
              bytes.length) {
        endRecord = offset;
        break;
      }
    }
    if (endRecord < 0 ||
        zipHeader.getUint16(endRecord + 4, Endian.little) != 0 ||
        zipHeader.getUint16(endRecord + 6, Endian.little) != 0 ||
        zipHeader.getUint16(endRecord + 8, Endian.little) != 1 ||
        zipHeader.getUint16(endRecord + 10, Endian.little) != 1) {
      throw const FormatException();
    }
    final int cdSize = zipHeader.getUint32(endRecord + 12, Endian.little);
    final int cdOffset = zipHeader.getUint32(endRecord + 16, Endian.little);
    if (cdSize < 46 ||
        cdSize > 65536 ||
        cdOffset > endRecord ||
        cdSize > endRecord - cdOffset ||
        zipHeader.getUint32(cdOffset, Endian.little) != 0x02014b50) {
      throw const FormatException();
    }
    final int cdFlags = zipHeader.getUint16(cdOffset + 8, Endian.little);
    final int compressionMethod = zipHeader.getUint16(
      cdOffset + 10,
      Endian.little,
    );
    final int crc32 = zipHeader.getUint32(cdOffset + 16, Endian.little);
    final int compressedSize = zipHeader.getUint32(
      cdOffset + 20,
      Endian.little,
    );
    final int uncompressedSize = zipHeader.getUint32(
      cdOffset + 24,
      Endian.little,
    );
    final int cdNameLength = zipHeader.getUint16(cdOffset + 28, Endian.little);
    final int cdExtraLength = zipHeader.getUint16(cdOffset + 30, Endian.little);
    final int cdCommentLength = zipHeader.getUint16(
      cdOffset + 32,
      Endian.little,
    );
    final int externalAttributes = zipHeader.getUint32(
      cdOffset + 38,
      Endian.little,
    );
    final int localHeaderOffset = zipHeader.getUint32(
      cdOffset + 42,
      Endian.little,
    );
    if (46 + cdNameLength + cdExtraLength + cdCommentLength != cdSize ||
        localHeaderOffset > cdOffset ||
        cdOffset - localHeaderOffset < 30 ||
        zipHeader.getUint32(localHeaderOffset, Endian.little) != 0x04034b50) {
      throw const FormatException();
    }
    final int localFlags = zipHeader.getUint16(
      localHeaderOffset + 6,
      Endian.little,
    );
    final int localMethod = zipHeader.getUint16(
      localHeaderOffset + 8,
      Endian.little,
    );
    final int localNameLength = zipHeader.getUint16(
      localHeaderOffset + 26,
      Endian.little,
    );
    final int localExtraLength = zipHeader.getUint16(
      localHeaderOffset + 28,
      Endian.little,
    );
    final int dataStart =
        localHeaderOffset + 30 + localNameLength + localExtraLength;
    if (dataStart > cdOffset || compressedSize > cdOffset - dataStart) {
      throw const FormatException();
    }
    final String cdFilename = latin1.decode(
      Uint8List.sublistView(bytes, cdOffset + 46, cdOffset + 46 + cdNameLength),
    );
    final String localFilename = latin1.decode(
      Uint8List.sublistView(
        bytes,
        localHeaderOffset + 30,
        localHeaderOffset + 30 + localNameLength,
      ),
    );
    if (cdFilename.toLowerCase() != 'keydb.cfg' ||
        localFilename.toLowerCase() != 'keydb.cfg' ||
        (externalAttributes >> 16 & 0xf000) == 0xa000 ||
        (cdFlags & 1) != 0 ||
        (localFlags & 1) != 0 ||
        uncompressedSize <= 0 ||
        uncompressedSize == 0xFFFFFFFF ||
        compressedSize == 0xFFFFFFFF ||
        uncompressedSize > _maxConfigurationBytes ||
        uncompressedSize > bytes.length * 100 ||
        compressionMethod != localMethod ||
        (compressionMethod != 0 && compressionMethod != 8)) {
      throw const FormatException();
    }
    final Uint8List compressed = Uint8List.sublistView(
      bytes,
      dataStart,
      dataStart + compressedSize,
    );
    final Stream<List<int>> raw = Stream<List<int>>.value(compressed);
    final Uint8List decoded = await _boundedBytes(
      compressionMethod == 8 ? raw.transform(io.ZLibDecoder(raw: true)) : raw,
      _maxConfigurationBytes,
    );
    if (decoded.length != uncompressedSize) {
      throw const FormatException();
    }
    unpacked = (decoded: decoded, crc32: crc32);
  } catch (_) {
    // 解析不可信的下载内容：畸形 ZIP 在这里可能抛 RangeError / 空断言等 Error，一律算「配置
    // 无效」。这一段不碰原生库（开库在上面、CRC 在下面），原生库加载失败不会被改写到这里。
    throw const AacsConfigurationException(
      AacsConfigurationError.invalidConfiguration,
    );
  }
  // CRC 走原生：放在 catch 之外，原生库缺失 / 缺符号照原样抛出，不变成「配置无效」。
  if (ffcCrc32(unpacked.decoded, 0, compute) != unpacked.crc32 ||
      // Reject HTML error pages and unrelated payloads even inside a valid ZIP.
      !RegExp(
        r'^\s*(?:0x)?[0-9a-fA-F]{40}\s*=',
        multiLine: true,
      ).hasMatch(latin1.decode(unpacked.decoded))) {
    throw const AacsConfigurationException(
      AacsConfigurationError.invalidConfiguration,
    );
  }
  return unpacked.decoded;
}
