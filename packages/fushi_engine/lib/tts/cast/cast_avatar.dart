/// 角色头像的记录：一个角色可以有多张，每张从某一卷的某一章起用。图片本身由宿主存放。
library;

/// 本机还没有的一卷：从导出包带来的头像从它起用时，靠书名与内容标识等它导入后对上。
class CastAvatarOrigin {
  const CastAvatarOrigin({required this.title, this.content});

  /// 书行的标题（由文件内容定，用户改显示名不影响它）；空 = 源设备上那本书已经删掉。
  final String title;

  /// 内容标识（漫画的 OCR 内容签名、EPUB 的正文摘要），只当不透明字符串比；null = 没有
  /// 可用的，只看书名。
  final String? content;

  /// [local]（本机的一本书）是不是这一卷：书名一致，两边都有内容标识时标识也要一致。
  bool matches(CastAvatarOrigin local) {
    final String name = title.trim();
    return name.isNotEmpty &&
        name == local.title.trim() &&
        (content == null || local.content == null || content == local.content);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    if (content != null) 'content': content,
  };

  static CastAvatarOrigin? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? title = raw['title'];
    final Object? content = raw['content'];
    if (title is! String) return null;
    return CastAvatarOrigin(
      title: title,
      content: content is String && content.isNotEmpty ? content : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CastAvatarOrigin &&
      other.title == title &&
      other.content == content;

  @override
  int get hashCode => Object.hash(title, content);
}

/// 一张头像：图片文件名 + 从哪一卷（bookKey）哪一章（EPUB spine 下标）起用。
class CastAvatar {
  const CastAvatar({
    required this.file,
    required this.book,
    required this.section,
  }) : origin = null;

  /// 从本机还没有的一卷起用：记录留着，等 [resolvePendingCastAvatars]
  /// 对上本机的书。
  const CastAvatar.pending({
    required this.file,
    required CastAvatarOrigin this.origin,
    required this.section,
  }) : book = '';

  final String file;

  /// 起用的那一卷；[isPending] 时为空。
  final String book;
  final int section;

  /// 起用的那一卷不在本机时，它是哪一卷；在本机时为 null。
  final CastAvatarOrigin? origin;

  bool get isPending => origin != null;

  bool startsWith(CastAvatar other) =>
      book == other.book && section == other.section && origin == other.origin;

  Map<String, Object?> toJson() => <String, Object?>{
    'file': file,
    'book': book,
    'section': section,
    if (origin != null) 'origin': origin!.toJson(),
  };

  static CastAvatar? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? file = raw['file'];
    final Object? book = raw['book'];
    final Object? section = raw['section'];
    if (file is! String || file.isEmpty || book is! String) return null;
    final int start = section is int && section > 0 ? section : 0;
    final CastAvatarOrigin? origin = CastAvatarOrigin.fromJson(raw['origin']);
    return origin == null
        ? CastAvatar(file: file, book: book, section: start)
        : CastAvatar.pending(file: file, origin: origin, section: start);
  }

  @override
  bool operator ==(Object other) =>
      other is CastAvatar && other.file == file && startsWith(other);

  @override
  int get hashCode => Object.hash(file, book, section, origin);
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

/// 等着导入的卷（[CastAvatar.isPending]），按出现顺序去重。
Set<CastAvatarOrigin> pendingCastAvatarOrigins(CastAvatars avatars) =>
    <CastAvatarOrigin>{
      for (final List<CastAvatar> list in avatars.values)
        for (final CastAvatar a in list) ?a.origin,
    };

/// 把等着的头像对到本机的书上：[books] 是本机书（bookKey）→ 它的书名与内容标识。同一角色同一
/// 起点本机已经有一张时，等着的那张作废。返回有没有改动。
bool resolvePendingCastAvatars(
  CastAvatars avatars,
  Map<String, CastAvatarOrigin> books,
) {
  bool changed = false;
  for (final List<CastAvatar> list in avatars.values) {
    for (int i = 0; i < list.length; i++) {
      final CastAvatar waiting = list[i];
      final CastAvatarOrigin? origin = waiting.origin;
      if (origin == null) continue;
      final String? book = books.entries
          .where(
            (MapEntry<String, CastAvatarOrigin> e) => origin.matches(e.value),
          )
          .firstOrNull
          ?.key;
      if (book == null) continue;
      final CastAvatar resolved = CastAvatar(
        file: waiting.file,
        book: book,
        section: waiting.section,
      );
      changed = true;
      if (list.any(resolved.startsWith)) {
        list.removeAt(i--);
      } else {
        list[i] = resolved;
      }
    }
  }
  return changed;
}

/// 播到 [book] 的 [section] 时用哪张：起点已经到了的里面最靠后的；都没到就用最早的那张（只有
/// 一张时全系列都是它）。[volumes] 是系列各卷的先后；不在里面的卷排在最前。起点相同取
/// [avatars] 里靠后的。还等着那一卷导入的（[CastAvatar.isPending]）排不了先后，只在一张能排的
/// 都没有时用第一张（只导入了第 2 卷、头像从第 1 卷起用时，角色仍有头像）。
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
  CastAvatar? waiting;
  for (final CastAvatar a in avatars) {
    if (a.isPending) {
      waiting ??= a;
      continue;
    }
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
  return reached ?? first ?? waiting;
}
