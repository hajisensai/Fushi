/// 原盘成员（蓝光 `BDMV/PLAYLIST/*.mpls`、DVD 虚拟 `VIDEO_TS/TITLE_nn.dvdtitle`）的
/// 身份派生：盘名的单一实现，供视频 bookUid 派生（[coreDiscMemberVideoBookUid]）与
/// app 原盘会话的盘名展示（`disc_session_entry.dart`）共用。
///
/// 为什么原盘不能只按文件名派生 uid：每张盘的播放列表都叫 `00001.mpls` / `TITLE_01`，
/// 文件名不带任何作品信息。只按文件名派生时，所有盘的标题共用 `video/00001` 一个基身份，
/// 靠 `(2)` `(3)` 后缀区分；删掉一张盘后它的后缀身份空出来，下一张别的作品的盘导入时
/// 拿到同一个 uid，**旧盘留下的合集成员、关系、标签就串到了新盘上**（实例：辉夜姬的碟
/// 出现在《吹响！上低音号》合集里）。盘名就是原盘的「文件名」：身份取盘名 + 标题号，
/// 与普通视频「只取文件名、不含绝对路径」的跨设备稳定口径一致。
///
/// 纯字符串，两种分隔符都认，不碰文件系统，与宿主平台无关。
library;

/// 只包装一张盘、说不出是哪张盘的目录名（`…/vol.3/BD/BDMV`）。不区分大小写。
const Set<String> kGenericDiscFolderNames = <String>{
  'bd',
  'bd-rom',
  'bd_rom',
  'bdrom',
  'bdmv',
  'bluray',
  'blu-ray',
  'disc',
  'disk',
  'dvd',
  'dvd-rom',
  'dvdrom',
  'uhd',
  'video_ts',
};

/// [name] 是不是 [kGenericDiscFolderNames] 里的包装目录名。
bool isGenericDiscFolderName(String name) =>
    kGenericDiscFolderNames.contains(name.trim().toLowerCase());

/// 按 `/` 与 `\` 切路径段，去掉空段。
List<String> discPathSegments(String path) => path
    .split(RegExp(r'[\\/]+'))
    .where((String s) => s.isNotEmpty)
    .toList(growable: false);

/// [segments] 里最深的非包装目录的下标；全是包装目录时取最后一段。
int discOwnNameIndex(List<String> segments) {
  for (int i = segments.length - 1; i >= 0; i--) {
    if (!isGenericDiscFolderName(segments[i])) return i;
  }
  return segments.length - 1;
}

/// 只是盘序号、不含作品名的盘目录名：`Disc 1`、`DISC2`、`Vol.3`、`D1`、`2`。
final RegExp _bareDiscOrdinal = RegExp(
  r'^(?:disc|disk|dvd|bd|cd|vol|volume|d)?[\s._\-]*\d+$',
  caseSensitive: false,
);

/// 盘符 / UNC 根这类不是作品名的段（`D:`）。
bool _isDriveSegment(String segment) =>
    RegExp(r'^[A-Za-z]:$').hasMatch(segment);

/// 盘根 [discRoot]（含 `BDMV` / `VIDEO_TS` 的那一层目录，或 DVD 镜像 `.iso` 本身）的
/// 身份名：最深的非包装目录名（镜像去 `.iso`）；它只是盘序号（`Disc 1`）时，前面再接上
/// 一层非包装、非盘符的目录名（`Cosmic Princess Kaguya Disc 1`）。取不出时返回 null。
String? discIdentityName(String discRoot) {
  final List<String> segments = discPathSegments(discRoot);
  if (segments.isEmpty) return null;
  final int own = discOwnNameIndex(segments);
  String name = segments[own];
  if (name.toLowerCase().endsWith('.iso')) {
    name = name.substring(0, name.length - 4);
  }
  if (_isDriveSegment(name) || name.trim().isEmpty) return null;
  if (_bareDiscOrdinal.hasMatch(name.trim())) {
    for (int i = own - 1; i >= 0; i--) {
      final String parent = segments[i];
      if (_isDriveSegment(parent)) break;
      if (isGenericDiscFolderName(parent)) continue;
      name = '$parent $name';
      break;
    }
  }
  return name;
}

/// [memberPath] 是原盘成员时返回 `(盘根各段, 标题文件名去扩展名)`，否则 null。
///
/// 蓝光：`<盘根>/BDMV/PLAYLIST/<nnnnn>.mpls`；DVD：`<盘根>/VIDEO_TS/TITLE_nn.dvdtitle`
/// （盘根可以是 `.iso` 镜像本身）。判据与 engine 的 `discRootForMemberPath` 一致。
({List<String> root, String stem})? _discMember(String memberPath) {
  final List<String> parts = discPathSegments(memberPath);
  if (parts.isEmpty) return null;
  final String file = parts.last;
  final int dot = file.lastIndexOf('.');
  if (dot <= 0) return null;
  final String ext = file.substring(dot).toLowerCase();
  final String stem = file.substring(0, dot);
  if (ext == '.mpls') {
    if (parts.length < 4) return null;
    if (parts[parts.length - 2].toUpperCase() != 'PLAYLIST') return null;
    if (parts[parts.length - 3].toUpperCase() != 'BDMV') return null;
    return (root: parts.sublist(0, parts.length - 3), stem: stem);
  }
  if (ext == '.dvdtitle') {
    if (parts.length < 3) return null;
    if (parts[parts.length - 2].toUpperCase() != 'VIDEO_TS') return null;
    return (root: parts.sublist(0, parts.length - 2), stem: stem);
  }
  return null;
}

/// 原盘成员的身份名 `<盘名> - <标题号>`（如 `Cosmic Princess Kaguya Disc 1 - 00001`），
/// 未经 sanitize；不是原盘成员、或盘名取不出时返回 null。
String? discMemberIdentityName(String memberPath) {
  final ({List<String> root, String stem})? member = _discMember(memberPath);
  if (member == null) return null;
  final String? disc = discIdentityName(member.root.join('/'));
  if (disc == null) return null;
  return '$disc - ${member.stem}';
}
