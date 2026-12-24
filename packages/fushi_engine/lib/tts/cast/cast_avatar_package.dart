/// 「选角 + 角色头像」进出导出包的纯逻辑：漫画包与有声书包共用（图片的读写在 app 侧）。
///
/// 包里图片在 [kCastAvatarPackageDir] 下，名字由导出方重编（`a1.png`…）。记录的格式与本机
/// 相同（[CastAvatar]），只有两处换过：
///
/// - `file` = 包内图片名；
/// - `book` = 包内卷标；从没一起导出的卷起用的记成 [CastAvatar.pending]（书名 + 内容标识）。
///
/// 包是不可信输入：导入时图片名只认 [isCastAvatarPackageName]，没有图片、卷标不认识的记录
/// 一律丢掉。旧包写的是源设备的文件名与 bookKey、又没有图片，按同一条规则全部丢掉。
library;

import 'package:fushi_engine/tts/cast/cast_avatar.dart';

export 'package:fushi_engine/tts/cast/cast_avatar.dart';

/// 包里放头像图片的目录。
const String kCastAvatarPackageDir = 'cast/avatars';

/// 一个包最多几张头像、单张与合计的字节上限、像素边长上限；超出的不导出也不导入。
const int kCastAvatarPackageMaxImages = 4096;
const int kCastAvatarPackageMaxImageBytes = 8 * 1024 * 1024;
const int kCastAvatarPackageMaxTotalBytes = 512 * 1024 * 1024;
const int kCastAvatarPackageMaxSide = 4096;

/// 第 [ordinal] 张（从 1 起）头像在包里的名字；[extension] 带点。
String castAvatarPackageName(int ordinal, String extension) =>
    'a$ordinal${extension.toLowerCase()}';

/// [name] 是不是合法的包内图片名。只认 [castAvatarPackageName] 编得出来的，所以路径分隔、
/// `..`、系统保留名、只差大小写的重名都不可能出现。
bool isCastAvatarPackageName(String name) =>
    RegExp(r'^a[1-9][0-9]{0,5}\.(png|jpg|jpeg|webp)$').hasMatch(name);

/// 数量与字节的配额：[take] 放得下才记账并返回 true。导出与导入用同一份上限。
class CastAvatarPackageQuota {
  int _images = 0;
  int _bytes = 0;

  bool take(int bytes) {
    if (bytes <= 0 ||
        bytes > kCastAvatarPackageMaxImageBytes ||
        _images >= kCastAvatarPackageMaxImages ||
        _bytes + bytes > kCastAvatarPackageMaxTotalBytes) {
      return false;
    }
    _images++;
    _bytes += bytes;
    return true;
  }
}

/// 几层头像（本书 / 各系列）用到的全部图片名，按出现顺序去重。
Set<String> castAvatarFiles(Iterable<CastAvatars> layers) => <String>{
  for (final CastAvatars avatars in layers)
    for (final List<CastAvatar> list in avatars.values)
      for (final CastAvatar a in list) a.file,
};

/// 几层头像起用到的本机书（bookKey），按出现顺序去重。
Set<String> castAvatarBooks(Iterable<CastAvatars> layers) => <String>{
  for (final CastAvatars avatars in layers)
    for (final List<CastAvatar> list in avatars.values)
      for (final CastAvatar a in list)
        if (!a.isPending) a.book,
};

CastAvatars _mapped(
  CastAvatars avatars,
  CastAvatar? Function(CastAvatar avatar) convert,
) {
  final CastAvatars out = <String, List<CastAvatar>>{};
  avatars.forEach((String speaker, List<CastAvatar> list) {
    final List<CastAvatar> kept = <CastAvatar>[
      for (final CastAvatar a in list) ?convert(a),
    ];
    if (kept.isNotEmpty) out[speaker] = kept;
  });
  return out;
}

/// 导出：把本机记录换成包内写法。[names] 是本机图片名 → 包内图片名（没进包的图片不在里面，
/// 对应的记录不写）；[volumeIds] 是一起导出的书（bookKey）→ 包内卷标；其余的书按 [origins]
/// 记书名与内容标识，查不到的（书已删掉）记成空书名，导入后只能由用户手动改起点。
CastAvatars packCastAvatars(
  CastAvatars avatars, {
  required Map<String, String> names,
  required Map<String, String> volumeIds,
  required Map<String, CastAvatarOrigin> origins,
}) => _mapped(avatars, (CastAvatar a) {
  final String? file = names[a.file];
  if (file == null) return null;
  final CastAvatarOrigin? pending = a.origin;
  if (pending != null) {
    return CastAvatar.pending(file: file, origin: pending, section: a.section);
  }
  final String? volume = volumeIds[a.book];
  return volume != null
      ? CastAvatar(file: file, book: volume, section: a.section)
      : CastAvatar.pending(
          file: file,
          origin: origins[a.book] ?? const CastAvatarOrigin(title: ''),
          section: a.section,
        );
});

/// 包里的一卷导入后的去向：[bookKey] 为 null 表示这一卷没导入（跳过 / 失败），从它起用的头像
/// 按 [origin] 等着。
typedef CastAvatarPackageVolume = ({String? bookKey, CastAvatarOrigin origin});

/// 导入：把包内记录换成本机写法。[names] 是包内图片名 → 本机新文件名（只含核对过、真的在
/// 包里的图片），[volumes] 是包内卷标 → 去向。没有图片或卷标不认识的记录丢掉。
CastAvatars unpackCastAvatars(
  CastAvatars packed, {
  required Map<String, String> names,
  required Map<String, CastAvatarPackageVolume> volumes,
}) => _mapped(packed, (CastAvatar a) {
  final String? file = names[a.file];
  if (file == null) return null;
  final CastAvatarOrigin? pending = a.origin;
  if (pending != null) {
    return CastAvatar.pending(file: file, origin: pending, section: a.section);
  }
  final CastAvatarPackageVolume? volume = volumes[a.book];
  if (volume == null) return null;
  final String? book = volume.bookKey;
  return book != null
      ? CastAvatar(file: file, book: book, section: a.section)
      : CastAvatar.pending(
          file: file,
          origin: volume.origin,
          section: a.section,
        );
});

/// 把 [incoming]（[unpackCastAvatars] 的结果）并进本机的 [local]：同一角色同一起点本机已有的
/// 优先，只补本机没有的起点。[canonical] 把角色名换成本机的规范名。
void mergeCastAvatars(
  CastAvatars local,
  CastAvatars incoming, {
  String Function(String name)? canonical,
}) {
  incoming.forEach((String name, List<CastAvatar> list) {
    final String speaker = canonical?.call(name) ?? name;
    final List<CastAvatar> mine = local[speaker] ?? <CastAvatar>[];
    for (final CastAvatar a in list) {
      if (!mine.any(a.startsWith)) mine.add(a);
    }
    if (mine.isNotEmpty) local[speaker] = mine;
  });
}
