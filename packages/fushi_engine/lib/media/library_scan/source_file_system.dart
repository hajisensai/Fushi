/// 来源库文件系统契约（架构重构 E1：扫描引擎进 fushi_engine）。
///
/// 网络 / 本地来源库（local / sftp / ftp / webdav / alist transport，见 fushi_core
/// MediaSources.transport）共用一套扫描契约：列目录、找同名 sidecar、读文本、把网络文件
/// 落到本地临时盘。引擎只带本地实现 [LocalSourceFileSystem]；SFTP / FTP / WebDAV / AList
/// 的实现带平台与网络栈依赖，由宿主（app 的 `NetworkSourceFileSystem`）实现本契约后注入
/// 扫描器（`library_scan_host.dart` 的 `SourceTransportPort`）。
///
/// 命名红线：本域类型一律用 `SourceLibrary*` / `Source*` 前缀，**绝不**声明 `MediaSource*`
/// 前缀的新类型（与 app 的 UI 媒体源 `abstract class MediaSource` 撞符号）；唯一例外是
/// drift 生成行类 `MediaSourceRow`，消费侧用别名 `SourceLibraryRow`。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show sourceContentFingerprint;
import 'package:path/path.dart' as p;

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

/// 网络盘递归列目录的默认最大同时在飞目录数。
///
/// 6 路在局域网 / 广域网 NAS（WebDAV / SFTP / AList）上能把逐目录往返耗时压低数倍，
/// 同时不超出 `dart:io` 每主机默认 6 条持久连接，也避免对低配 NAS 或 OpenList 造成
/// 请求风暴与限流。
const int kDefaultNetworkListingConcurrency = 6;

/// 列出单个目录返回的直接条目与待继续下钻的子目录路径。
typedef SourceDirectoryPage = ({
  List<SourceFileEntry> entries,
  List<String> subdirs,
});

/// 以受控并发度遍历目录树（所有支持并发的网络传输共用同一实现）。
///
/// - [recursive] 为 false 时仅列出 [rootDir] 一层，直接返回排序后的条目；
/// - [recursive] 为 true 时用有界动态工作池从 [rootDir] 广度下钻，任意时刻最多
///   [maxConcurrency] 个 [listDirectory] 在飞（[maxConcurrency] 为 1 时退化为串行）；
/// - 经 [normalizeKey] 去重已入队目录，避免符号链接 / 重定向环导致死循环；
/// - 任一目录抛错时立即停止派发尚未开始的目录，等已在飞的少量请求自然收尾后再
///   以原栈帧重抛首个异常（避免未捕获异步异常泄漏）；
/// - 末尾统一按 [SourceFileEntry.path] 排序，保证无论并发度与响应快慢，输出顺序
///   与归组结果 100% 确定性一致。
Future<List<SourceFileEntry>> walkSourceDirectoriesConcurrently({
  required String rootDir,
  required bool recursive,
  required Future<SourceDirectoryPage> Function(String dir) listDirectory,
  int maxConcurrency = kDefaultNetworkListingConcurrency,
  String Function(String dir)? normalizeKey,
  SourceListingProgressCallback? onDirectoryListed,
}) async {
  if (maxConcurrency < 1) {
    throw ArgumentError.value(maxConcurrency, 'maxConcurrency', 'must be >= 1');
  }
  final List<SourceFileEntry> result = <SourceFileEntry>[];
  if (!recursive) {
    onDirectoryListed?.call(rootDir, 0);
    final SourceDirectoryPage page = await listDirectory(rootDir);
    result.addAll(page.entries);
    result.sort(
      (SourceFileEntry a, SourceFileEntry b) => a.path.compareTo(b.path),
    );
    return result;
  }

  String keyOf(String dir) => normalizeKey == null ? dir : normalizeKey(dir);

  final Queue<String> pending = Queue<String>()..add(rootDir);
  final Set<String> seen = <String>{keyOf(rootDir)};
  final Completer<void> done = Completer<void>();
  int inFlight = 0;
  Object? firstError;
  StackTrace? firstStack;

  late void Function() schedule;

  Future<void> runOne(String dir) async {
    try {
      onDirectoryListed?.call(dir, result.length);
      final SourceDirectoryPage page = await listDirectory(dir);
      if (firstError == null) {
        result.addAll(page.entries);
        for (final String sub in page.subdirs) {
          if (seen.add(keyOf(sub))) {
            pending.add(sub);
          }
        }
      }
    } catch (error, stackTrace) {
      if (firstError == null) {
        firstError = error;
        firstStack = stackTrace;
        pending.clear();
      }
    } finally {
      inFlight--;
      if (firstError == null) {
        schedule();
      }
      if (inFlight == 0 && (pending.isEmpty || firstError != null)) {
        if (!done.isCompleted) {
          done.complete();
        }
      }
    }
  }

  schedule = () {
    while (firstError == null &&
        inFlight < maxConcurrency &&
        pending.isNotEmpty) {
      final String dir = pending.removeFirst();
      inFlight++;
      unawaited(runOne(dir));
    }
  };

  schedule();
  await done.future;

  if (firstError != null) {
    Error.throwWithStackTrace(firstError!, firstStack!);
  }
  result.sort(
    (SourceFileEntry a, SourceFileEntry b) => a.path.compareTo(b.path),
  );
  return result;
}

/// 来源库文件系统抽象：把「列目录 / 找 sidecar / 读文本 / 拉到本地」统一成
/// 一套契约，使扫描器与具体传输（本地磁盘 vs 网络盘）解耦。
///
/// 实现见 [LocalSourceFileSystem]；网络传输由宿主实现（app 的
/// `NetworkSourceFileSystem`）。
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

/// [filePath] 开头至多 [maxBytes] 字节，经 [SourceByteReader.readRange] 只读这一段、
/// 不整份下载（流播来源判字幕繁简用，保住原地流播零下载）。[fs] 不能按区间读时抛
/// [FileSystemException]；连接 / 认证 / HTTP 失败照常抛，由调用方按自己的契约处理。
Future<Uint8List> readSourceFileHead(
  SourceFileSystem fs,
  String filePath,
  int maxBytes,
) async {
  if (fs case final SourceByteReader reader) {
    return reader.readRange(filePath, 0, maxBytes);
  }
  throw FileSystemException(
    '${fs.runtimeType} cannot read byte ranges',
    filePath,
  );
}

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
