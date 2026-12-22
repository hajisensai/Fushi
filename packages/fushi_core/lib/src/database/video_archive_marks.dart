/// 视频「已归档」标记的跨设备同步账本（拍板台 design-video-archive-sync-ask1，选 a）。
///
/// `video_books.archived_at` 是**本机事实**（这台设备上的条目此刻画不画「已归档」），默认只在
/// 本机。用户在归档 / 取消归档时可以选「同步到其他设备」，那一次选择记在这里，与本机事实是
/// 两个独立的字段：
/// - [VideoArchiveMark.sharedArchivedAt] + [VideoArchiveMark.sharedAt]：要同步的标记与它的戳，
///   随清单（引擎 `video_archive_sync.dart`）在设备之间按「严格较新的戳胜」合并。对端库里没有
///   的视频也照存：host / 文件箱要把它转给第三台设备。
/// - [VideoArchiveMark.localAt]：本机最近一次归档 / 取消归档 / 文件认回的时刻。只用来跟同步
///   标记比新旧（本机后做的决定不被更早的同步标记盖掉），**绝不出境**。
/// - [VideoArchiveMark.recallPending]：归档并同步过标记的这台设备重新导入了文件，本机标记已清、
///   其他设备上还标着「已归档」，等着问用户要不要一起取消（拍板台
///   design-video-archive-reimport，选 a）。只在本机，**绝不出境**；之后任何一次新决定（本机
///   归档 / 取消、收下别的设备更新的标记）都作废它。
///
/// 同步标记落不落到 `archived_at` 由引擎按「本机还有没有原件」决定；这里只存账、比戳。
///
/// 载体是一条设备本地偏好（一行 JSON），不加表 / 列：条目只在用户亲手归档 / 取消归档时增加。
library;

import 'dart:convert';

import 'package:meta/meta.dart';

import '../prefs/pref_key.dart';

/// 账本所在偏好行的键名（数据库层按它读写）。
const String kVideoArchiveMarksPrefName = 'video_archive_marks';

/// 账本所在的偏好键。设备本地：不随 Profile、不作为设置同步、不进备份（同步只走清单）。
const PrefKey<String?> kVideoArchiveMarksPrefKey = PrefKey<String?>(
  kVideoArchiveMarksPrefName,
  defaultValue: null,
  codec: PrefRawStringCodec(),
  policy: PrefPolicy.local,
  kind: PrefKind.state,
);

/// 一条视频的归档标记账（见库文档）。
@immutable
final class VideoArchiveMark {
  const VideoArchiveMark({
    this.localAt = 0,
    this.sharedArchivedAt,
    this.sharedAt = 0,
    this.recallPending = false,
  });

  /// 本机最近一次决定的时刻（毫秒；0 = 没有）。
  final int localAt;

  /// 同步标记的归档时刻；null = 同步的是「取消归档」（[sharedAt] > 0 时才有意义）。
  final int? sharedArchivedAt;

  /// 同步标记的戳（毫秒；0 = 从没选过同步）。
  final int sharedAt;

  /// 重新导入后还没问过「同时取消其他设备上的归档标记？」（见库文档）。
  final bool recallPending;

  /// 有没有要同步的标记。
  bool get isShared => sharedAt > 0;

  /// 同步标记说的是「已归档」。
  bool get isSharedArchived => isShared && sharedArchivedAt != null;

  @override
  bool operator ==(Object other) =>
      other is VideoArchiveMark &&
      other.localAt == localAt &&
      other.sharedArchivedAt == sharedArchivedAt &&
      other.sharedAt == sharedAt &&
      other.recallPending == recallPending;

  @override
  int get hashCode =>
      Object.hash(localAt, sharedArchivedAt, sharedAt, recallPending);

  @override
  String toString() =>
      'VideoArchiveMark(localAt=$localAt, sharedArchivedAt=$sharedArchivedAt, '
      'sharedAt=$sharedAt, recallPending=$recallPending)';
}

/// 账本的编码（键排序，内容相同 ⇒ 字节相同）。
String encodeVideoArchiveMarks(Map<String, VideoArchiveMark> marks) =>
    jsonEncode(<String, Object?>{
      for (final String uid in marks.keys.toList()..sort())
        uid: <String, Object?>{
          if (marks[uid]!.localAt > 0) 'local': marks[uid]!.localAt,
          if (marks[uid]!.isShared) 'shared': marks[uid]!.sharedAt,
          if (marks[uid]!.isSharedArchived)
            'archived': marks[uid]!.sharedArchivedAt,
          if (marks[uid]!.recallPending) 'recall': true,
        },
    });

/// 账本的解码；整份读不出当空账本，单条形状不对丢那一条。
Map<String, VideoArchiveMark> decodeVideoArchiveMarks(String? raw) {
  if (raw == null || raw.isEmpty) return <String, VideoArchiveMark>{};
  final Object? json;
  try {
    json = jsonDecode(raw);
  } on FormatException {
    return <String, VideoArchiveMark>{};
  }
  if (json is! Map) return <String, VideoArchiveMark>{};
  int stamp(Object? v) => v is int && v > 0 ? v : 0;
  final Map<String, VideoArchiveMark> out = <String, VideoArchiveMark>{};
  json.forEach((Object? uid, Object? entry) {
    if (uid is! String || uid.isEmpty || entry is! Map) return;
    final int archived = stamp(entry['archived']);
    final VideoArchiveMark mark = VideoArchiveMark(
      localAt: stamp(entry['local']),
      sharedAt: stamp(entry['shared']),
      sharedArchivedAt: archived > 0 ? archived : null,
      recallPending: entry['recall'] == true,
    );
    if (mark.localAt > 0 || mark.isShared) out[uid] = mark;
  });
  return out;
}
