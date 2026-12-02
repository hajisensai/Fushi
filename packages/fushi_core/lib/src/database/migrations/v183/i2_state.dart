/// `i2/state`：有声书播放状态搬出偏好表（第 3 批设计 §3.8 I2、§3.5 F5 第二步）。
///
/// v182 的形态是 `audiobook_<kind>_<progressKey>` 一族偏好键（键名冻结，见
/// [kI2RetiredPrefixes]）。本段在一个事务里：
///
/// 1. 位置 `audiobook_pos_` / 戳 `audiobook_pos_at_` → `audiobook_progress`；
/// 2. 调轴与戳、倍速、音量、正文跟随、插图停留 → `audiobook_playback_settings`；正文
///    跟随以偏好值为准，偏好缺失时取 `audiobooks.follow_audio` 列；
/// 3. 健康度覆盖 `audiobook_health_overlay_`（一份对齐健康度 JSON，不是开关）并回
///    `audiobooks` 行的 health 四列——v182 读口 `resolveHealth` 本来就是「有覆盖用覆盖」，
///    并回去后用户看到的健康度一字不差；没有 `audiobooks` 行的覆盖 v182 也从不读，删掉；
/// 4. 删这些键（`preferences` 与 `profile_settings`：后者里是 BUG-1019 以前的旧 Profile
///    快照残留，v182 应用快照时就丢弃它们），删 `audiobooks.follow_audio` 列。
///
/// 解码与 v182 的读口逐一对齐：整数键按 `getPrefTyped<int>` 的口径（带 `i:` 标签或裸
/// 整数），倍速 / 音量严格按 v182 的 `double.tryParse(raw)`（v182 写的是裸 `toString()`；
/// 带 `d:` 等标签的值 v182 读不出、回落 1.0，这里同样不收），布尔按 `b:` 标签或裸
/// `true` / `false`，健康度覆盖按 `_parseHealthOverlay`（字段类型不符时 v182 的 `as` 抛异常、
/// 整份覆盖作废，这里同样整份丢弃）。v182 读不出值（回落到缺省）的行这里同样不搬、计数
/// 进 `detail_json` 的 `decodeFailed`。
///
/// 段的输出只由库内容决定（不读墙钟），重入判据「崩溃重跑与一次跑完逐字节相同」才成立。
///
/// 段与 `i1/identity` 在数据上互不依赖（两张表按 progress key 键控，不经
/// `audiobook_identities`），只差「删 `follow_audio` 列前先读它」。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../pref_codec.dart';
import 'segment.dart';

/// 本段搬走的 v182 偏好键前缀（冻结名），**长前缀在前**：`audiobook_pos_at_` 必须先于
/// `audiobook_pos_` 判定（v182 `PositionPrefKeys.idFromPositionKey` 同口径），否则戳键会
/// 被当成 id 以 `at_` 开头的位置键。
const List<String> kI2RetiredPrefixes = <String>[
  'audiobook_pos_at_',
  'audiobook_pos_',
  'audiobook_delay_at_',
  'audiobook_delay_',
  'audiobook_speed_',
  'audiobook_volume_',
  'audiobook_follow_',
  'audiobook_image_pause_',
  'audiobook_health_overlay_',
];

/// 一本书在 v182 偏好里的全部状态（解码后）。
final class _I2Bucket {
  int? positionMs;
  int? positionAt;
  int? delayMs;
  int? delayAt;
  double? speed;
  double? volume;
  bool? followAudio;
  int? imagePauseSec;
  Map<String, Object?>? healthOverlay;

  /// 构成本书设置的偏好行里最大的 `updated_at`（毫秒；0 = 时刻未知）。
  int settingsUpdatedAt = 0;

  bool get hasProgress => positionMs != null || positionAt != null;

  bool get hasSettings =>
      delayMs != null ||
      delayAt != null ||
      speed != null ||
      volume != null ||
      followAudio != null ||
      imagePauseSec != null;
}

/// `i2/state` 的段体。
Future<void> runI2State(V183SegmentContext ctx) async {
  final FushiDatabase db = ctx.db;
  final Map<String, _I2Bucket> buckets = <String, _I2Bucket>{};
  final List<String> movedKeys = <String>[];
  int decodeFailed = 0;

  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT "key" AS k, "value" AS v, "updated_at" AS u FROM preferences '
        "WHERE substr(\"key\", 1, 10) = 'audiobook_'",
      )
      .get();
  for (final QueryRow row in rows) {
    final String key = row.read<String>('k');
    final String? prefix = _retiredPrefixOf(key);
    if (prefix == null) continue;
    movedKeys.add(key);
    final String progressKey = key.substring(prefix.length);
    if (progressKey.isEmpty) {
      decodeFailed++;
      continue;
    }
    final String raw = row.read<String>('v');
    final int updatedAt = row.read<int>('u');
    final _I2Bucket b = buckets.putIfAbsent(progressKey, _I2Bucket.new);
    bool ok = true;
    switch (prefix) {
      case 'audiobook_pos_at_':
        ok = (b.positionAt = _decodeInt(raw)) != null;
      case 'audiobook_pos_':
        ok = (b.positionMs = _decodeInt(raw)) != null;
      case 'audiobook_delay_at_':
        ok = (b.delayAt = _decodeInt(raw)) != null;
      case 'audiobook_delay_':
        ok = (b.delayMs = _decodeInt(raw)) != null;
      case 'audiobook_speed_':
        ok = (b.speed = _decodeDouble(raw)) != null;
      case 'audiobook_volume_':
        ok = (b.volume = _decodeDouble(raw)) != null;
      case 'audiobook_follow_':
        ok = (b.followAudio = _decodeBool(raw)) != null;
      case 'audiobook_image_pause_':
        ok = (b.imagePauseSec = _decodeInt(raw)) != null;
      case 'audiobook_health_overlay_':
        ok = (b.healthOverlay = _decodeHealthOverlay(raw)) != null;
    }
    if (!ok) {
      decodeFailed++;
      continue;
    }
    if (prefix != 'audiobook_pos_' &&
        prefix != 'audiobook_pos_at_' &&
        prefix != 'audiobook_health_overlay_' &&
        updatedAt > b.settingsUpdatedAt) {
      b.settingsUpdatedAt = updatedAt;
    }
  }

  // 正文跟随：偏好缺失时取 `audiobooks.follow_audio` 列（列不为 NULL 的行）。
  int followFromColumn = 0;
  final List<QueryRow> followRows = await db
      .customSelect(
        'SELECT book_key AS k, follow_audio AS f FROM audiobooks '
        'WHERE follow_audio IS NOT NULL',
      )
      .get();
  for (final QueryRow row in followRows) {
    final String bookKey = row.read<String>('k');
    final _I2Bucket b = buckets.putIfAbsent(bookKey, _I2Bucket.new);
    if (b.followAudio != null) continue;
    b.followAudio = row.read<int>('f') != 0;
    followFromColumn++;
  }

  int progressRows = 0;
  int settingsRows = 0;
  int healthMerged = 0;
  int healthOrphaned = 0;
  for (final MapEntry<String, _I2Bucket> e in buckets.entries) {
    final String key = e.key;
    final _I2Bucket b = e.value;
    if (b.hasProgress) {
      await db
          .into(db.audiobookProgressRecords)
          .insert(
            AudiobookProgressRecordsCompanion.insert(
              progressKey: key,
              positionMs: Value<int>(b.positionMs ?? 0),
              positionAt: Value<int>(b.positionAt ?? 0),
            ),
            mode: InsertMode.insertOrIgnore,
          );
      progressRows++;
    }
    if (b.hasSettings) {
      await db
          .into(db.audiobookPlaybackSettings)
          .insert(
            AudiobookPlaybackSettingsCompanion.insert(
              progressKey: key,
              delayMs: Value<int?>(b.delayMs),
              delayAt: Value<int>(b.delayAt ?? 0),
              speed: Value<double?>(b.speed),
              volume: Value<double?>(b.volume),
              followAudio: Value<bool?>(b.followAudio),
              imagePauseSec: Value<int?>(b.imagePauseSec),
              updatedAt: b.settingsUpdatedAt,
            ),
            mode: InsertMode.insertOrIgnore,
          );
      settingsRows++;
    }
    final Map<String, Object?>? overlay = b.healthOverlay;
    if (overlay != null) {
      final int changed =
          await (db.update(db.audiobooks)
                ..where(($AudiobooksTable t) => t.bookKey.equals(key)))
              .write(_healthColumnsOf(overlay));
      if (changed > 0) {
        healthMerged++;
      } else {
        healthOrphaned++;
      }
    }
  }
  ctx.checkpoint('rows-written');

  // 删偏好键（按键名精确删，不用 LIKE：`_` 在 LIKE 里是通配符）。
  for (int i = 0; i < movedKeys.length; i += 500) {
    final List<String> batch = movedKeys.sublist(
      i,
      i + 500 > movedKeys.length ? movedKeys.length : i + 500,
    );
    await db.customStatement(
      'DELETE FROM preferences WHERE "key" IN '
      '(${List<String>.filled(batch.length, '?').join(', ')})',
      batch,
    );
  }
  // 旧 Profile 快照里的残留（BUG-1019 以前进过快照）：v182 应用快照时就丢弃它们。
  final List<QueryRow> profileRows = await db
      .customSelect(
        'SELECT id AS id, "key" AS k FROM profile_settings '
        "WHERE substr(\"key\", 1, 10) = 'audiobook_'",
      )
      .get();
  int profileDeleted = 0;
  for (final QueryRow row in profileRows) {
    if (_retiredPrefixOf(row.read<String>('k')) == null) continue;
    await db.customStatement(
      'DELETE FROM profile_settings WHERE id = ?',
      <Object>[row.read<int>('id')],
    );
    profileDeleted++;
  }

  await db.customStatement('ALTER TABLE audiobooks DROP COLUMN follow_audio');

  ctx.detail
    ..['prefsMoved'] = movedKeys.length
    ..['decodeFailed'] = decodeFailed
    ..['progressRows'] = progressRows
    ..['settingsRows'] = settingsRows
    ..['followFromColumn'] = followFromColumn
    ..['healthMerged'] = healthMerged
    ..['healthOrphaned'] = healthOrphaned
    ..['profileSettingsDeleted'] = profileDeleted;
}

String? _retiredPrefixOf(String key) {
  for (final String prefix in kI2RetiredPrefixes) {
    if (key.startsWith(prefix)) return prefix;
  }
  return null;
}

/// `getPrefTyped<int>` 的口径：`i:` 标签，或不带标签的裸整数。
int? _decodeInt(String raw) {
  final Object? v = PrefCodec.decodeUntyped(raw);
  return v is int ? v : null;
}

/// v182 倍速 / 音量读口 `double.tryParse(raw)`（写的是裸 `toString()`）：解析失败 v182
/// 回落 1.0，这里同样当读不出。
double? _decodeDouble(String raw) => double.tryParse(raw);

/// `getPrefTyped<bool>` 的口径：`b:` 标签，或裸 `true` / `false`。
bool? _decodeBool(String raw) {
  final Object? v = PrefCodec.decodeUntyped(raw);
  return v is bool ? v : null;
}

/// v182 `AudiobookRepository._parseHealthOverlay` 能读出的覆盖：一份 JSON 对象，且
/// `kind` / `reason` 是字符串或缺失、`pct` / `at` 是数字或缺失——否则 v182 的 `as` 抛异常、
/// 整份覆盖作废（退回行自身的健康度），这里同样返回 null。
Map<String, Object?>? _decodeHealthOverlay(String raw) {
  if (raw.isEmpty) return null;
  final Object? m;
  try {
    m = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (m is! Map<String, Object?>) return null;
  bool stringOrNull(Object? v) => v == null || v is String;
  bool numOrNull(Object? v) => v == null || v is num;
  if (!stringOrNull(m['kind']) ||
      !stringOrNull(m['reason']) ||
      !numOrNull(m['pct']) ||
      !numOrNull(m['at'])) {
    return null;
  }
  return m;
}

/// 覆盖记录 → `audiobooks` 的 health 四列，与 v182 `_parseHealthOverlay` 读出来的值一致
/// （kind 缺省 `unrun`；百分比越界当缺失）。没记时刻（v182 `updateHealthOverlay` 总会
/// 写，只有畸形数据缺）写 NULL：v182 读到时取「当时」本就不是稳定值，`fromAudiobook`
/// 读 NULL 得 epoch 0，健康度类别与百分比不变；不读墙钟，段输出才确定。
AudiobooksCompanion _healthColumnsOf(Map<String, Object?> m) {
  final Object? kind = m['kind'];
  final Object? pct = m['pct'];
  final int? pctInt = pct is num ? pct.toInt() : null;
  final Object? reason = m['reason'];
  final Object? at = m['at'];
  return AudiobooksCompanion(
    healthKindRaw: Value<String?>(kind is String ? kind : 'unrun'),
    matchRatePct: Value<int?>(
      pctInt == null || pctInt < 0 || pctInt > 100 ? null : pctInt,
    ),
    healthReason: Value<String?>(reason is String ? reason : null),
    healthMeasuredAt: Value<DateTime?>(
      at is num ? DateTime.fromMillisecondsSinceEpoch(at.toInt()) : null,
    ),
  );
}
