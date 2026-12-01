/// 本地视频文件的「搬家」身份判据（BUG-2979 / BUG-4820 / BUG-5530）。
///
/// 只服务视频入库单一入口 `VideoLibraryIntake`（`video_library_intake.dart`）的本地
/// 文件准入：旧行是不是「被搬到新路径的那个文件」、跟着视频一起搬走的旁挂文件有哪些、
/// 路径落不落在来源根下。此前它们写在 app 的来源扫描器里，只有那一个入口认得搬家，
/// 服务端扫描、下载、外部打开等入口照样另建 `X (2)`。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show VideoBookRow, VideoContentFingerprintRow;
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoMemberExists;
import 'package:fushi_engine/media/video/video_path_migration.dart'
    show MovedMediaFiles;
import 'package:path/path.dart' as p;

/// 「[VideoBookRow] 的文件被搬到了新路径」的正证据。
///
/// 改指（旧行指向新文件）与合并（旧行并进新行再删）用同一道门槛：改指错了同样是把
/// A 剧的进度 / 字幕 cue / 标签绑到 B 剧的文件上，不比删行轻。
enum VideoMoveEvidence {
  /// 没有证据：不是搬家（或判不出来），新文件按新文件入库、旧行不动。
  none,

  /// 旧行在文件还在原处时记过整文件 SHA-256（`video_content_fingerprints`），新文件
  /// 算出来一模一样。最强的证据，不看目录名；采样指纹（`osh:`）相同不算。
  sameContent,

  /// 新旧路径的目录尾段连着对得上，而且对上的名字里至少有一个不是通用目录名
  /// （[isGenericVideoDirectoryName]）：`剧/Season 03/x.mkv` 整棵挪了位置。只对上
  /// `Season 01` 这种名字不算——`剧A/Season 01/01.mkv` 与 `剧B/Season 01/01.mkv`
  /// 也长这样。
  directoryChain,

  /// 旧路径在规格缓存里记过字节数，新文件大小与它相等。
  sameSize,
}

/// [name]（一层目录名）是不是哪部剧里都会出现的通用名：季目录（`Season 01` / `S1` /
/// `第2季` / 纯数字）、分盘分卷（`Disc 1` / `CD2` / `Vol.3`）、特典与原盘结构目录。
/// 这种名字对得上不说明是同一部作品。
bool isGenericVideoDirectoryName(String name) {
  final String n = name.trim().toLowerCase();
  return _genericVideoDirectoryNames.contains(n) ||
      _numberedVideoDirectoryName.hasMatch(n);
}

const Set<String> _genericVideoDirectoryNames = <String>{
  'specials',
  'special',
  'sp',
  'sps',
  'extras',
  'extra',
  'bonus',
  'featurettes',
  'ova',
  'ovas',
  'oad',
  'movie',
  'movies',
  'nc',
  'ncop',
  'nced',
  'op',
  'ed',
  'pv',
  'cm',
  'menu',
  'trailers',
  'sample',
  'samples',
  'subs',
  'subtitles',
  'video',
  'videos',
  'bdmv',
  'stream',
  'video_ts',
  '特典',
  '映像特典',
  '番外',
  '正片',
};

/// `Season 01` / `S1` / `第2季` / `Disc 1` / `Vol.3` / `01` 一类「词 + 序号」目录名。
final RegExp _numberedVideoDirectoryName = RegExp(
  r'^(?:season|series|s|disc|disk|cd|dvd|bd|vol|volume|part|第)?'
  r'[\s._-]*[0-9一二三四五六七八九十]+[\s._-]*(?:季|期|部|卷|巻)?$',
);

/// BUG-2979 / BUG-4820：[row] 是不是「被搬到 [newPath] 的那个文件」的旧行，证据有多强。
///
/// 前提（缺一个就是 [VideoMoveEvidence.none]）：同文件名（bookUid 同源派生，调用方已
/// 按它取出 [row]）、路径不同、旧行是普通本地文件（不是流媒体 / 播放列表 / URL）、
/// 旧文件已不存在，而且**旧路径所在的盘还在线**——网络盘 / 移动硬盘没挂上时旧文件
/// 当然「不存在」，那不是搬家，绝不能把仍然有效的旧行并掉。
///
/// 前提全是**反证**：通用文件名（`01.mkv`、`NCOP.mkv`）加上「旧文件没了」在这个 app
/// 里是常态——扫描有意不回收已删文件的行（BUG-4055）。所以还要一条正证据：
///
/// - [knownContent] 有（旧行记过内容指纹）→ 先看内容（[matchVideoContent]）：整文件
///   哈希相同 = [VideoMoveEvidence.sameContent]，字节数或指纹不同 = 不是同一个文件
///   （目录名怎么对得上都不算）。拍板台 design-nmv-video-move-fingerprint：目录名判据会
///   漏判（目录改了名）也会误判（名单外的通用名连着两层撞上），内容指纹两头都堵住。
///   拍板台 hbk-audit-004-video-move-full-hash：只有**整文件** SHA-256 能认定——采样
///   指纹（`osh:`，首尾各 64 KiB）相同而中间不同的文件会被当成同一个，把旧片的进度
///   绑过去、甚至并掉删旧行。旧行只有采样指纹（后台整文件哈希还没算到）且采样相同时
///   不下结论，按没有指纹的行处理（下两条）：有采样指纹的行不比没指纹的行判得更松；
/// - 没有指纹、采样待确认、或新文件读不了时退回下面两条：
/// - [knownSizeOf] 给得出旧路径的字节数（规格缓存里探过）→ 只看大小：相等 =
///   [VideoMoveEvidence.sameSize]，不等 = 不是同一个文件；
/// - 给不出（没探过）→ 比目录尾段（[_matchedTrailingDirectories]）：连着对上至少两层
///   （或两边的目录整条都对上），且对上的名字不全是通用目录名 =
///   [VideoMoveEvidence.directoryChain]。只对上一层不算：`剧A/Season 01/01.mkv` 删掉
///   后放进 `剧B/Season 01/01.mkv` 也是这个形状（BUG-4820）。没探过规格、目录名又
///   改了的真搬家因此认不出，回到另建 `X (2)`——宁可漏判，不把进度绑到别的剧上。
///
/// 文件判据 async：扫描跑在 UI isolate，源库常是网络盘（rclone / SMB），同步 stat
/// 冷目录要数秒、冻结界面与同 isolate 的互联 host（BUG-3756）。
Future<VideoMoveEvidence> videoRowMoveEvidence(
  VideoBookRow row,
  String newPath, {
  required Future<int?> Function(String oldPath) knownSizeOf,
  VideoContentFingerprintRow? knownContent,
  Future<VideoContentFingerprint?> Function(String newPath) contentOf =
      computeVideoContentFingerprint,
  Future<VideoContentFingerprint?> Function(String newPath) fullContentOf =
      computeVideoContentFullHash,
}) async {
  final String oldPath = row.videoPath;
  if (row.playlistJson != null || row.streamSpecJson != null) {
    return VideoMoveEvidence.none;
  }
  if (oldPath.contains('://')) return VideoMoveEvidence.none;
  if (normalizeVideoPath(oldPath) == normalizeVideoPath(newPath)) {
    return VideoMoveEvidence.none;
  }
  if (_crossPlatformBasename(oldPath).toLowerCase() !=
      _crossPlatformBasename(newPath).toLowerCase()) {
    return VideoMoveEvidence.none;
  }
  if (!p.isAbsolute(oldPath)) return VideoMoveEvidence.none;
  final String root = p.rootPrefix(oldPath);
  if (root.isEmpty || !await Directory(root).exists()) {
    return VideoMoveEvidence.none;
  }
  // 原盘成员按它背后的真实文件判（DVD title 是虚拟路径，裸 File 恒「不存在」）；
  // async：库根常在网络盘上（BUG-3756）。
  if (await videoMemberExists(oldPath)) return VideoMoveEvidence.none;

  if (knownContent != null) {
    switch (await matchVideoContent(
      knownContent,
      newPath,
      sampledOf: contentOf,
      fullHashOf: fullContentOf,
    )) {
      case VideoContentMatch.same:
        return VideoMoveEvidence.sameContent;
      case VideoContentMatch.different:
        return VideoMoveEvidence.none;
      case VideoContentMatch.unconfirmed:
      case VideoContentMatch.unknown:
        break;
    }
  }
  final int? oldSize = await knownSizeOf(oldPath);
  if (oldSize != null) {
    final int? newSize = await _fileSizeOrNull(newPath);
    return newSize == oldSize
        ? VideoMoveEvidence.sameSize
        : VideoMoveEvidence.none;
  }
  final List<String> oldDirs = _directoryNames(oldPath);
  final List<String> newDirs = _directoryNames(newPath);
  final List<String> matched = _matchedTrailingDirectories(oldDirs, newDirs);
  final bool wholeChain =
      matched.isNotEmpty &&
      matched.length == oldDirs.length &&
      matched.length == newDirs.length;
  if (matched.length < 2 && !wholeChain) return VideoMoveEvidence.none;
  return matched.every(isGenericVideoDirectoryName)
      ? VideoMoveEvidence.none
      : VideoMoveEvidence.directoryChain;
}

/// [a] 与 [b]（[_directoryNames]，由近到远）从最近一层起连着相同的那一段。
List<String> _matchedTrailingDirectories(List<String> a, List<String> b) {
  final List<String> matched = <String>[];
  for (int i = 0; i < a.length && i < b.length && a[i] == b[i]; i++) {
    matched.add(a[i]);
  }
  return matched;
}

/// [path] 的字节数；读不到（刚被挪走、没权限）为 null。
Future<int?> _fileSizeOrNull(String path) async {
  try {
    return await File(path).length();
  } on FileSystemException {
    return null;
  }
}

/// [path] 所在的各层目录名，由近到远（小写；Windows 路径不分大小写）。盘符不算
/// 目录名：`D:\01.mkv` 没有可比的父目录。
List<String> _directoryNames(String path) {
  final List<String> segments = path
      .split(RegExp(r'[\\/]'))
      .where((String s) => s.isNotEmpty)
      .toList();
  if (segments.isEmpty) return const <String>[];
  segments.removeLast();
  if (segments.isNotEmpty && segments.first.endsWith(':')) segments.removeAt(0);
  return <String>[
    for (final String name in segments.reversed) name.toLowerCase(),
  ];
}

String _crossPlatformBasename(String path) {
  final int cut = path.lastIndexOf(RegExp(r'[\\/]'));
  return cut < 0 ? path : path.substring(cut + 1);
}

/// [path] 是否落在来源根 [root] 下（含等于根）；比较走 `p.canonicalize`
/// （Windows 大小写不敏感、`/` `\` 混用）。
bool videoPathWithinRoot(String path, String root) {
  final String c = p.canonicalize(path);
  final String r = p.canonicalize(root);
  return c == r || p.isWithin(r, c);
}

/// BUG-5530：扫描认出视频从 [oldVideoPath] 搬到 [newVideoPath] 时，[candidates]
/// （库里按路径记着的旁挂文件：封面、副字幕、刮削写出的 nfo / 图）里哪些是跟着
/// 视频一起搬走的，返回 `旧 → 新`。
///
/// 判据要正证据，不按目录前缀整体平移（BUG-3538）：旧文件与旧视频同目录且已经不在，
/// 新视频目录下有同名文件。不同目录的（app 缓存里的封面等）、原地还在的一律不动。
Future<Map<String, String>> movedVideoCompanionFiles({
  required String oldVideoPath,
  required String newVideoPath,
  required Iterable<String?> candidates,
}) async {
  final Map<String, String> moves = <String, String>{};
  final String newDir = p.dirname(newVideoPath);
  for (final String? candidate in candidates) {
    if (candidate == null || candidate == oldVideoPath) continue;
    if (!MovedMediaFiles.sameDirectory(candidate, oldVideoPath)) continue;
    if (!await isDeadLocalVideoCompanion(candidate)) continue;
    final String target = p.join(newDir, p.basename(candidate));
    if (await File(target).exists()) moves[candidate] = target;
  }
  return moves;
}

/// 本地路径已失效（null / URL / 哨兵值都不算失效，不去动它）。
Future<bool> isDeadLocalVideoCompanion(String? path) async {
  if (path == null || path.isEmpty || path.contains('://')) return false;
  if (!p.isAbsolute(path)) return false;
  return !await File(path).exists();
}
