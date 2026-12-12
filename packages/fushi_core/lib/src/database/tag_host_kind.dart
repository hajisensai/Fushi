import 'sync_stamp.dart';

/// 标签宿主种类值域（v77 五张标签映射表合一后 [TagAssignments].mediaKind 的
/// 唯一真相源）。与合集/书架域的 `MediaKind` 刻意分开：那个域没有
/// `collection`（合集是容器不是媒体），跨域换算走显式映射（media_kind_mappings
/// 范式），禁 UI 层裸字符串比较。
enum TagHostKind {
  epub('epub'),
  srt('srt'),
  video('video'),
  collection('collection'),
  game('game'),

  /// 本地音乐专辑（`music_albums.album_uid`）。挂 NSFW（拍板台 NCzkl6oLnf-adult-cover：
  /// DLsite 资料补的 R-18 主图要能被「模糊 NSFW 封面」管到）、私密与上锁（拍板 pr4659：
  /// 私密是所有种类都有的），不挂标签。
  musicAlbum('music_album');

  const TagHostKind(this.dbValue);

  /// 落库值（冻结；与 [MediaKind] 重叠的三个值同串同义）。
  final String dbValue;
}

/// 合集在 [TagAssignments].entryKey 里的编码（int id 字符串化）。编解码只许
/// 走这两个函数——散写 toString/int.tryParse 会让任何一处格式漂移把映射变成
/// 全体解码点静默丢弃的孤儿。
String collectionTagEntryKey(int collectionId) => collectionId.toString();

int? collectionIdOfTagEntryKey(String entryKey) => int.tryParse(entryKey);

/// 一个标签宿主的同步时钟：当前标签「名 → 加入毫秒戳」与移除墓碑「名 → 移除
/// 毫秒戳」（LWW-element-set 的两半，互联标签同步清单的载荷单位）。
typedef TagClockSet = ({Map<String, int> addedAt, Map<String, int> tombstones});

/// 一个宿主的「私密」标记时钟（[MediaPrivacyFlags] 一行；互联标签同步清单条目上的
/// `privacy` 载荷）。两只戳都为 null = 从没标过。
typedef MediaPrivacyClock = ({int? privateAt, int? clearedAt});

/// 私密 ⇔ 设为私密的戳比取消的戳新（相等取消胜，与标签墓碑同口径）。「新」按
/// [compareSyncStamps]（毒戳按 0，BUG-3367）：本机已存的超限毒戳不会压住之后真实的
/// 反向操作；[nowMs] 是判毒戳用的当前时刻。
bool isPrivateByClock(MediaPrivacyClock clock, {required int nowMs}) {
  final int? set = clock.privateAt;
  if (set == null) return false;
  final int? cleared = clock.clearedAt;
  return cleared == null || compareSyncStamps(set, cleared, nowMs: nowMs) > 0;
}

/// 一个宿主的「NSFW」标记时钟（[MediaNsfwFlags] 一行；互联标签同步清单条目上的
/// `nsfw` 载荷）。两只戳都为 null = 从没标过。语义与 [MediaPrivacyClock] 相同。
typedef MediaNsfwClock = ({int? nsfwAt, int? clearedAt});

/// NSFW ⇔ 标 NSFW 的戳比取消的戳新（相等取消胜；「新」与毒戳纪律同 [isPrivateByClock]）。
bool isNsfwByClock(MediaNsfwClock clock, {required int nowMs}) {
  final int? set = clock.nsfwAt;
  if (set == null) return false;
  final int? cleared = clock.clearedAt;
  return cleared == null || compareSyncStamps(set, cleared, nowMs: nowMs) > 0;
}

/// 本机已存的 NSFW 时钟 [stored] 并入对端的 [incoming]：逐戳取新（LWW 合并；重放幂等、
/// 与顺序无关）。「新」与落地值按 [mergeSyncClockStamps]：毒戳按 0 比、落成 0
/// （BUG-3367）——时钟走快的设备写下的设 / 取消不会压住别的设备真实的反向操作。
MediaNsfwClock mergeNsfwClocks(
  MediaNsfwClock stored,
  MediaNsfwClock incoming, {
  required int nowMs,
}) => (
  nsfwAt: mergeSyncClockStamps(stored.nsfwAt, incoming.nsfwAt, nowMs: nowMs),
  clearedAt: mergeSyncClockStamps(
    stored.clearedAt,
    incoming.clearedAt,
    nowMs: nowMs,
  ),
);

/// 本机已存的私密时钟 [stored] 并入对端的 [incoming]：逐戳取新（毒戳纪律同
/// [mergeNsfwClocks]）。
MediaPrivacyClock mergePrivacyClocks(
  MediaPrivacyClock stored,
  MediaPrivacyClock incoming, {
  required int nowMs,
}) => (
  privateAt: mergeSyncClockStamps(
    stored.privateAt,
    incoming.privateAt,
    nowMs: nowMs,
  ),
  clearedAt: mergeSyncClockStamps(
    stored.clearedAt,
    incoming.clearedAt,
    nowMs: nowMs,
  ),
);

/// 一个宿主的「上锁」标记时钟（[MediaLockedFlags] 一行；互联标签同步清单条目上的
/// `locked` 载荷）。两只戳都为 null = 从没上过锁。语义与 [MediaPrivacyClock] 相同。
typedef MediaLockClock = ({int? lockedAt, int? clearedAt});

/// 上锁 ⇔ 上锁的戳比解除的戳新（相等解除胜；「新」与毒戳纪律同 [isPrivateByClock]）。
bool isLockedByClock(MediaLockClock clock, {required int nowMs}) {
  final int? set = clock.lockedAt;
  if (set == null) return false;
  final int? cleared = clock.clearedAt;
  return cleared == null || compareSyncStamps(set, cleared, nowMs: nowMs) > 0;
}

/// 解锁口令摘要的一份记录（[MediaLockCredentials] 那一行；互联标签清单顶层的
/// `lockCredential`）。[verifier] 为 null = 口令已删除。
typedef MediaLockCredential = ({String? verifier, int updatedAt});

/// 两份口令记录的 LWW 全序（正 = [a] 胜）：[MediaLockCredential.updatedAt] 按
/// [compareSyncStamps] 比（毒戳按 0，BUG-3367），相等时按 verifier 文本取大（null 视为
/// 空串）。
int compareLockCredentials(
  MediaLockCredential a,
  MediaLockCredential b, {
  required int nowMs,
}) {
  final int byStamp = compareSyncStamps(a.updatedAt, b.updatedAt, nowMs: nowMs);
  if (byStamp != 0) return byStamp;
  return (a.verifier ?? '').compareTo(b.verifier ?? '');
}

/// 本机已存的口令记录 [stored] 并入对端的 [incoming]（单值 LWW）：按
/// [compareLockCredentials] 取胜者（胜负与顺序无关、重放幂等），落地戳截到
/// [capFutureSyncStamp]——时钟走快的设备设下的口令不会永远替换别的设备之后改的口令，
/// 本机已存的毒戳口令也会被下一次正常的修改盖掉（BUG-3367）。
MediaLockCredential mergeLockCredentials(
  MediaLockCredential stored,
  MediaLockCredential incoming, {
  required int nowMs,
}) {
  final MediaLockCredential w =
      compareLockCredentials(incoming, stored, nowMs: nowMs) > 0
      ? incoming
      : stored;
  return (
    verifier: w.verifier,
    updatedAt: capFutureSyncStamp(w.updatedAt, nowMs: nowMs),
  );
}

/// 本机已存的上锁时钟 [stored] 并入对端的 [incoming]：逐戳取新（毒戳纪律同
/// [mergeNsfwClocks]）。
MediaLockClock mergeLockClocks(
  MediaLockClock stored,
  MediaLockClock incoming, {
  required int nowMs,
}) => (
  lockedAt: mergeSyncClockStamps(
    stored.lockedAt,
    incoming.lockedAt,
    nowMs: nowMs,
  ),
  clearedAt: mergeSyncClockStamps(
    stored.clearedAt,
    incoming.clearedAt,
    nowMs: nowMs,
  ),
);
