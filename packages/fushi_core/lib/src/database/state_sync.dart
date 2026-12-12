/// 状态表行的跨设备同步登记与合并规则（第 3 批 F5b，BUG-5780）。
///
/// v182 里逐条视频的播放设置（调轴 / 音轨 / 副字幕 / 音量 / 倍速 / 方向 / 弹幕绑定）、
/// 学习时长覆盖、TTS 朗读断点都是 `PrefPolicy.profile` 的偏好键，随「同步设置」跨设备
/// 流动。F5b 把它们搬进专用表后，同步通道照旧是设置同步：每台设备的设置快照多带一段
/// 「状态表行」（`state`），按字段逐个 LWW。
///
/// 哪些表、哪些字段跨设备只在 [kStateSyncFields] 登记一次；读出（`readStateSyncEntries`）
/// 与落库（`applyStateSyncEntries`）都按它走，守卫核对它与 `kF5bStateFamilies` 里
/// 「经设置同步」的族所在的表一一对应——新增可同步的状态表没登记进来就红。
library;

import 'dart:convert';

import 'package:meta/meta.dart';

import 'sync_stamp.dart';

/// `video_playback_settings`：行键 = 视频 uid。
const String kStateSyncVideoPlayback = 'video_playback_settings';

/// `video_collection_playback_settings`：行键 = `jsonEncode([合集名, collection_type])`
/// （合集跨设备按自然键对齐，同 `CollectionSyncEngine`；本地自增 id 不跨设备）。
const String kStateSyncCollectionPlayback =
    'video_collection_playback_settings';

/// `media_play_coverage`：行键 = `jsonEncode([media_type, media_uid])`。
const String kStateSyncCoverage = 'media_play_coverage';

/// `tts_resume_points`：行键 = 书键。
const String kStateSyncTtsResume = 'tts_resume_points';

/// 跨设备同步的状态表 → 字段（唯一登记）。
///
/// 每个字段各带一个 LWW 戳：`video_playback_settings` / `video_collection_playback_settings`
/// 是各字段自己的 `*_at` 列；`media_play_coverage` / `tts_resume_points` 是整行一个值，
/// 戳是行的 `updated_at`。
const Map<String, List<String>> kStateSyncFields = <String, List<String>>{
  kStateSyncVideoPlayback: <String>[
    'delay',
    'audio_track',
    'secondary_subtitle',
    'secondary_delay',
    'volume',
    'speed',
    'orientation',
    'danmaku_episode',
  ],
  kStateSyncCollectionPlayback: <String>['volume', 'speed'],
  kStateSyncCoverage: <String>['coverage'],
  kStateSyncTtsResume: <String>['point'],
};

/// 状态表里一个字段的值与它的 LWW 戳。
///
/// [value] 是 JSON 可表示的值；null 且 [at] > 0 = 显式清除过（同样要收敛）。
@immutable
final class StateSyncEntry {
  const StateSyncEntry({
    required this.table,
    required this.row,
    required this.field,
    required this.value,
    required this.at,
  });

  /// 表名（[kStateSyncFields] 的键）。
  final String table;

  /// 跨设备稳定的行键（各表的口径见上面的常量）。
  final String row;

  /// 字段名（[kStateSyncFields] 里登记的）。
  final String field;

  /// JSON 可表示的值。
  final Object? value;

  /// LWW 戳（毫秒；0 = 没有可比的修改时刻）。
  final int at;

  /// 快照里的键：`jsonEncode([table, row, field])`。
  String get key => stateSyncKey(table, row, field);

  /// 值的规范编码（比较「值是否相同」与平局取舍都按它）。
  String get encodedValue => jsonEncode(value);

  @override
  bool operator ==(Object other) =>
      other is StateSyncEntry &&
      other.table == table &&
      other.row == row &&
      other.field == field &&
      other.at == at &&
      other.encodedValue == encodedValue;

  @override
  int get hashCode => Object.hash(table, row, field, at, encodedValue);
}

/// `video_collection_playback_settings` 的行键：合集自然键（名字 + 类型）。
String stateSyncCollectionRowKey(String name, String collectionType) =>
    jsonEncode(<String>[name, collectionType]);

/// `media_play_coverage` 的行键。
String stateSyncCoverageRowKey(String mediaType, String mediaUid) =>
    jsonEncode(<String>[mediaType, mediaUid]);

/// 快照里一个字段的键。
String stateSyncKey(String table, String row, String field) =>
    jsonEncode(<String>[table, row, field]);

/// 解析快照键；不是登记过的表 / 字段（对端更新或更旧的版本多带了别的）返回 null。
(String table, String row, String field)? parseStateSyncKey(String key) {
  final Object? decoded;
  try {
    decoded = jsonDecode(key);
  } on FormatException {
    return null;
  }
  if (decoded is! List || decoded.length != 3) return null;
  final Object? table = decoded[0];
  final Object? row = decoded[1];
  final Object? field = decoded[2];
  if (table is! String || row is! String || field is! String) return null;
  if (!(kStateSyncFields[table]?.contains(field) ?? false)) return null;
  return (table, row, field);
}

/// 把多台对端的状态字段折叠成「每个字段戳最新的那份」。戳按 [trustedStoredSyncStamp]
/// 看（毒戳按 0，与偏好的 `foldSettingsSnapshots` 同一纪律，BUG-3367）；可信戳相同取值
/// 编码字典序较大的，与折叠顺序无关（各设备折出同一个结果）。
Map<String, StateSyncEntry> foldStateSyncEntries(
  Iterable<Iterable<StateSyncEntry>> peers, {
  required int nowMs,
}) {
  int stamp(StateSyncEntry e) => trustedStoredSyncStamp(e.at, nowMs: nowMs);
  final Map<String, StateSyncEntry> out = <String, StateSyncEntry>{};
  for (final Iterable<StateSyncEntry> peer in peers) {
    for (final StateSyncEntry e in peer) {
      final StateSyncEntry? cur = out[e.key];
      if (cur == null ||
          stamp(e) > stamp(cur) ||
          (stamp(e) == stamp(cur) &&
              e.encodedValue.compareTo(cur.encodedValue) > 0)) {
        out[e.key] = e;
      }
    }
  }
  return out;
}

/// 对端这个字段该不该落到本机，该落时返回要写下的戳（null = 不落）：本机没有值也没有戳
/// （从没设过）时有值就收；否则对端戳**严格更新**且值不同才收，平局保留本机——与偏好
/// 设置的 `settingsToAdopt` 同一规则。「更新」与落地戳都经 [syncStampToLand]（两侧毒戳
/// 按 0、落地戳截到未来余量内）：调用方只能拿返回的戳落库，不会把对端原戳原样写下。
int? stateSyncLandingStamp({
  required Object? localValue,
  required int localAt,
  required StateSyncEntry remote,
  required int nowMs,
}) {
  if (localValue == null && localAt <= 0) {
    return remote.value == null
        ? null
        : capFutureSyncStamp(remote.at, nowMs: nowMs);
  }
  if (jsonEncode(localValue) == remote.encodedValue) return null;
  return syncStampToLand(remote.at, localAt, nowMs: nowMs);
}
