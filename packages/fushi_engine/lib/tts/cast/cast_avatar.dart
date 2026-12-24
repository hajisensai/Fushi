/// 角色头像的记录：一个角色可以有多张，每张从某一卷的某一章起用。图片本身由宿主存放。
library;

/// 一张头像：图片文件名 + 从哪一卷（bookKey）哪一章（EPUB spine 下标）起用。
class CastAvatar {
  const CastAvatar({
    required this.file,
    required this.book,
    required this.section,
  });

  final String file;
  final String book;
  final int section;

  bool startsWith(CastAvatar other) =>
      book == other.book && section == other.section;

  Map<String, Object?> toJson() => <String, Object?>{
    'file': file,
    'book': book,
    'section': section,
  };

  static CastAvatar? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? file = raw['file'];
    final Object? book = raw['book'];
    final Object? section = raw['section'];
    if (file is! String || file.isEmpty || book is! String) return null;
    return CastAvatar(
      file: file,
      book: book,
      section: section is int && section > 0 ? section : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CastAvatar && other.file == file && startsWith(other);

  @override
  int get hashCode => Object.hash(file, book, section);
}

/// 角色 → 头像（不要求排好序，取用时按起点比）。
typedef CastAvatars = Map<String, List<CastAvatar>>;

CastAvatars castAvatarsFromJson(Object? raw) => <String, List<CastAvatar>>{
  if (raw is Map)
    for (final MapEntry<Object?, Object?> e in raw.entries)
      if (e.key is String && e.value is List)
        if (<CastAvatar>[
              for (final Object? v in e.value! as List<Object?>)
                if (CastAvatar.fromJson(v) case final CastAvatar a) a,
            ]
            case final List<CastAvatar> list when list.isNotEmpty)
          e.key! as String: list,
};

Map<String, Object?> castAvatarsToJson(CastAvatars avatars) =>
    <String, Object?>{
      for (final MapEntry<String, List<CastAvatar>> e in avatars.entries)
        if (e.value.isNotEmpty)
          e.key: <Object?>[for (final CastAvatar a in e.value) a.toJson()],
    };

/// 加一张；同一起点只留新的这张。
void addCastAvatar(CastAvatars avatars, String speaker, CastAvatar avatar) {
  (avatars[speaker] ??= <CastAvatar>[])
    ..removeWhere(avatar.startsWith)
    ..add(avatar);
}

void removeCastAvatar(CastAvatars avatars, String speaker, CastAvatar avatar) {
  final List<CastAvatar>? list = avatars[speaker];
  if (list == null) return;
  list.remove(avatar);
  if (list.isEmpty) avatars.remove(speaker);
}

/// 角色改名 / 合并：两边的头像都留下（同一起点时目标自己的优先）。
void renameCastAvatars(CastAvatars avatars, String from, String to) {
  final List<CastAvatar>? moved = avatars.remove(from);
  if (moved == null) return;
  avatars[to] = <CastAvatar>[...moved, ...?avatars[to]];
}

/// 播到 [book] 的 [section] 时用哪张：起点已经到了的里面最靠后的；都没到就用最早的那张（只有
/// 一张时全系列都是它）。[volumes] 是系列各卷的先后；不在里面的卷排在最前。起点相同取
/// [avatars] 里靠后的。
CastAvatar? castAvatarAt(
  Iterable<CastAvatar> avatars, {
  required String book,
  required int section,
  required List<String> volumes,
}) {
  int compare(CastAvatar a, ({int volume, int section}) at) {
    final int byVolume = volumes.indexOf(a.book).compareTo(at.volume);
    return byVolume != 0 ? byVolume : a.section.compareTo(at.section);
  }

  final ({int volume, int section}) now = (
    volume: volumes.indexOf(book),
    section: section,
  );
  CastAvatar? reached;
  CastAvatar? first;
  for (final CastAvatar a in avatars) {
    final ({int volume, int section}) own = (
      volume: volumes.indexOf(a.book),
      section: a.section,
    );
    if (compare(a, now) <= 0 &&
        (reached == null || compare(reached, own) <= 0)) {
      reached = a;
    }
    if (first == null || compare(first, own) >= 0) first = a;
  }
  return reached ?? first;
}
