/// 库里一行本地视频的文件「还在不在」：在 / 不在而存储在线 / 存储不在线（BUG-5530 一类）。
///
/// 「路径所在的存储卷是哪块、在不在线」的唯一判据，挂载点粒度只在这里写一次：
/// - 视频入库单一入口 `VideoLibraryIntake` 的两条身份判据：搬家判据
///   （`videoRowMoveEvidence`）与按内容认身份。同一条规则——旧文件「不在」只有在它所在
///   的存储在线时才说明文件真的没了；移动硬盘没插、网络盘没挂、SD 卡没装上时文件当然
///   「不在」，那不是搬家，也不能把旧行改指到别处。
/// - 内容指纹回填与整文件哈希升级：卷不在线的行整卷跳过（[videoStorageVolumeOnline]）。
/// - 媒体探测的卡死熔断（`mediaVolumeKeyOf`）：可插拔存储容器下的卷按这里的卷根分。
library;

import 'dart:io';

import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoMemberExists;
import 'package:path/path.dart' as p;

/// [videoRowFilePresence] 的三态。
enum VideoRowFilePresence {
  /// 文件还在（原盘成员按它背后的真实文件判）。
  present,

  /// 文件不在，而且它所在的存储在线：文件确实没了（删了 / 搬走了）。
  missing,

  /// 文件所在的存储不在线（或判不出是哪块存储）：「不在」不说明什么。
  storageOffline,
}

/// 库里一行视频存的路径 [videoPath] 现在是什么状态。async：库根常在网络盘上（BUG-3756）。
Future<VideoRowFilePresence> videoRowFilePresence(String videoPath) async {
  if (await videoMemberExists(videoPath)) return VideoRowFilePresence.present;
  final String? volume = videoStorageVolumeRoot(videoPath);
  if (volume == null) return VideoRowFilePresence.storageOffline;
  return await videoStorageVolumeOnline(volume)
      ? VideoRowFilePresence.missing
      : VideoRowFilePresence.storageOffline;
}

/// [videoStorageVolumeRoot] 给出的卷根 [volumeRoot] 现在是否在线（挂载目录在）。
/// 读不了按不在线处理。
Future<bool> videoStorageVolumeOnline(String volumeRoot) async {
  if (volumeRoot.isEmpty) return false;
  try {
    return await Directory(volumeRoot).exists();
  } on FileSystemException {
    return false;
  }
}

/// [path] 所在存储卷的挂载目录；不是绝对路径为 null（判不出，按不在线处理）。
///
/// - Windows：盘符根（`D:\`）或 UNC 共享根（`\\nas\share`）；扩展长度路径取它自己写法的根
///   （`\\?\D:\`、`\\?\UNC\nas\share\`）。
/// - POSIX：可插拔存储挂在固定的挂载容器下，卷根是容器下的那一层（安卓 SD 卡
///   `/storage/<卷号>`、主存储 `/storage/emulated/<用户>`、`/mnt/media_rw/<卷号>`；
///   macOS `/Volumes/<卷名>`；Linux `/media/<用户>/<卷名>`、`/run/media/<用户>/<卷名>`、
///   `/mnt/<卷名>`）。只看文件系统根 `/` 的话，SD 卡没装上时 `/` 照样在，旧行会被当成
///   「文件不在、存储在线」改指走。容器下层数不够（如 `/media/<卷名>/x.mkv` 这种老布局，
///   取到的是卷里的一层目录）只会偏向「不在线」，即宁可漏认搬家，不误改指。
///   不在这些容器下的路径卷根就是 `/`。
///
/// 卷根一定是 [path] 的真祖先（`/mnt/x.mkv`、`/media/<卷标>/x.mkv` 这种文件直接放在
/// 容器那一层的，退到文件所在的目录 `/mnt`、`/media/<卷标>`）：卷根若取到文件自身，
/// 「卷在不在线」就成了「文件是不是目录」，永远判不在线，指纹回填与整文件哈希升级会
/// 永久跳过这些行，熔断也会按单个文件分卷。
String? videoStorageVolumeRoot(String path) {
  if (path.startsWith(_windowsExtendedPrefix)) {
    return _windowsExtendedRoot.stringMatch(path);
  }
  if (_windowsAbsolute.hasMatch(path)) {
    final String root = p.windows.rootPrefix(path);
    return root.isEmpty ? null : root;
  }
  if (!path.startsWith('/')) return null;
  final String normalized = p.posix.normalize(path);
  final List<String> parts = p.posix.split(normalized);
  // parts[0] == '/'，其后 segments 段。
  final int segments = parts.length - 1;
  for (final List<String> container in _posixMountContainers) {
    // 路径就是容器自身（或更短）：不在这个容器下。
    if (segments <= container.length) continue;
    bool under = true;
    final Iterator<String> pathSegments = parts.skip(1).iterator;
    for (final String expected in container) {
      if (!pathSegments.moveNext() ||
          (expected != _anySegment && pathSegments.current != expected)) {
        under = false;
        break;
      }
    }
    if (!under) continue;
    // 容器下那一层就是路径的最后一段：卷根退到它所在的目录。
    if (segments == container.length + 1) return p.posix.dirname(normalized);
    return p.posix.joinAll(parts.sublist(0, container.length + 2));
  }
  return '/';
}

/// Windows 扩展长度路径（`\\?\D:\…`、`\\?\UNC\server\share\…`）的前缀。
const String _windowsExtendedPrefix = r'\\?\';

/// 扩展长度路径的卷根，连同结尾的分隔符（`\\?\D:` 不带分隔符时不是目录，系统报参数错误）。
/// `package:path` 不认这种写法，会把 `?` 当成服务器名，取出 `\\?\D:`、`\\?\UNC`。
final RegExp _windowsExtendedRoot = RegExp(
  r'^\\\\\?\\(?:UNC\\[^\\]+\\[^\\]+|(?!UNC\\)[^\\]+)(?:\\|$)',
  caseSensitive: false,
);

/// Windows 路径去掉扩展长度前缀的普通写法（`D:\…`、`\\server\share\…`）；没有前缀的原样
/// 返回。两种写法指的是同一个文件，按路径比较 / 分组前先统一。
String windowsPathWithoutExtendedPrefix(String path) {
  if (!path.startsWith(_windowsExtendedPrefix)) return path;
  final String rest = path.substring(_windowsExtendedPrefix.length);
  return rest.toUpperCase().startsWith(r'UNC\')
      ? '\\\\${rest.substring(4)}'
      : rest;
}

/// 盘符（`C:\` / `C:/`）或 UNC（`\\server\share`）开头的 Windows 绝对路径。
final RegExp _windowsAbsolute = RegExp(r'^(?:[A-Za-z]:[\\/]|\\\\)');

/// 可插拔存储的挂载容器（从根起的目录段）。更具体的写在前面：`/storage/emulated`
/// 先于 `/storage`，`/mnt/media_rw` 先于 `/mnt`，`/media/<用户>` 两层先于一层。
const List<List<String>> _posixMountContainers = <List<String>>[
  <String>['storage', 'emulated'],
  <String>['storage'],
  <String>['mnt', 'media_rw'],
  <String>['mnt'],
  <String>['Volumes'],
  <String>['run', 'media', _anySegment],
  <String>['media', _anySegment],
];

/// 容器路径里的「任意一段」（如 `/media/<用户>` 的用户名）。
const String _anySegment = '*';
