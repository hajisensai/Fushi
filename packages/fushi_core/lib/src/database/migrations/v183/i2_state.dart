/// `i2/state`：有声书播放状态搬出偏好表（第 3 批设计 §3.8 I2、§3.5 F5 第二步）。
///
/// v182 的形态是 `audiobook_<kind>_<progressKey>` 一族偏好键（键名冻结，9 种键形只在
/// [V182AudiobookStateKey] 登记一次，与 `i1/identity` 共用）。本段在一个事务里：
///
/// 1. 位置 `audiobook_pos_` / 戳 `audiobook_pos_at_` → `audiobook_progress`；
/// 2. 调轴与戳、倍速、音量、正文跟随、插图停留 → `audiobook_playback_settings`。正文
///    跟随只认偏好：v182 读口 `readFollowAudio` 是 `getPrefTyped('audiobook_follow_<k>',
///    true)`，从不读 `audiobooks.follow_audio` 列（该列只在 2026-04 Isar 时期写过一次、
///    次日即废弃，v182 里唯一的写者是跨设备导入照抄对端的陈旧值），所以列是死数据，
///    不回填；偏好缺失即 NULL，读出来是缺省 true，与 v182 一致；
/// 3. 健康度覆盖 `audiobook_health_overlay_`（一份对齐健康度 JSON，不是开关）并回
///    `audiobooks` 行的 health 四列——v182 读口 `resolveHealth` 本来就是「有覆盖用覆盖」，
///    并回去后用户看到的健康度一字不差；没有 `audiobooks` 行的覆盖 v182 也从不读，删掉；
/// 4. 删这些键（`preferences` 与 `profile_settings`：后者里是 BUG-1019 以前的旧 Profile
///    快照残留，v182 应用快照时就丢弃它们），删 `audiobooks.follow_audio` 列。
///
/// 解码与 v182 的读口逐一对齐：整数键按 `getPrefTyped<int>` 的口径（带 `i:` 标签或裸
/// 整数），倍速 / 音量严格按 v182 的 `double.tryParse(raw)`（v182 写的是裸 `toString()`；
/// 带 `d:` 等标签的值 v182 读不出、回落 1.0，这里同样不收），布尔直接用 v182 同一个
/// `PrefCodec.decode<bool>`（见 [_decodeBool]），健康度覆盖按 `_parseHealthOverlay`（字段类型不符时 v182 的 `as` 抛异常、
/// 整份覆盖作废，这里同样整份丢弃）。v182 读不出值（回落到缺省）的行这里同样不搬、计数
/// 进 `detail_json` 的 `decodeFailed`。
///
/// 段的输出只由库内容决定（不读墙钟），重入判据「崩溃重跑与一次跑完逐字节相同」才成立。
///
/// 段序依赖 `i1/identity`（拍板台 `design-b3-i1-i2-order`）：EPUB / 漫画有声书只剩配对行
/// 时，v182 的状态键挂在配对行 uid（`srtbook_epub_<K>`）上，i1 已把它们换到正文 bookKey
/// `K`（单一身份的 progress_key）并删掉驱动会话以外的那份。所以本段只按键名尾部的
/// progressKey 搬，不做 uid / bookKey 二选一；两段认的键形同为 [V182AudiobookStateKey]。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../pref_codec.dart';
import 'retired_pref_families.dart' show V182AudiobookStateKey;
import 'segment.dart';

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
    final V182AudiobookStateKey? kind = V182AudiobookStateKey.ofKey(key);
    if (kind == null) continue;
    movedKeys.add(key);
    final String progressKey = key.substring(kind.keyPrefix.length);
    if (progressKey.isEmpty) {
      decodeFailed++;
      continue;
    }
    final String raw = row.read<String>('v');
    final int updatedAt = row.read<int>('u');
    final _I2Bucket b = buckets.putIfAbsent(progressKey, _I2Bucket.new);
    bool ok = true;
    switch (kind) {
      case V182AudiobookStateKey.positionAt:
        ok = (b.positionAt = _decodeInt(raw)) != null;
      case V182AudiobookStateKey.position:
        ok = (b.positionMs = _decodeInt(raw)) != null;
      case V182AudiobookStateKey.delayAt:
        ok = (b.delayAt = _decodeInt(raw)) != null;
      case V182AudiobookStateKey.delay:
        ok = (b.delayMs = _decodeInt(raw)) != null;
      case V182AudiobookStateKey.speed:
        ok = (b.speed = _decodeDouble(raw)) != null;
      case V182AudiobookStateKey.volume:
        ok = (b.volume = _decodeDouble(raw)) != null;
      case V182AudiobookStateKey.follow:
        ok = (b.followAudio = _decodeBool(raw)) != null;
      case V182AudiobookStateKey.imagePause:
        ok = (b.imagePauseSec = _decodeInt(raw)) != null;
      case V182AudiobookStateKey.healthOverlay:
        ok = (b.healthOverlay = _decodeHealthOverlay(raw)) != null;
    }
    if (!ok) {
      decodeFailed++;
      continue;
    }
    if (_isPlaybackSetting(kind) && updatedAt > b.settingsUpdatedAt) {
      b.settingsUpdatedAt = updatedAt;
    }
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
    if (V182AudiobookStateKey.ofKey(row.read<String>('k')) == null) continue;
    await db.customStatement(
      'DELETE FROM profile_settings WHERE id = ?',
      <Object>[row.read<int>('id')],
    );
    profileDeleted++;
  }

  // v182 从不读这一列（见库注释），不回填，直接删。
  await db.customStatement('ALTER TABLE audiobooks DROP COLUMN follow_audio');

  ctx.detail
    ..['prefsMoved'] = movedKeys.length
    ..['decodeFailed'] = decodeFailed
    ..['progressRows'] = progressRows
    ..['settingsRows'] = settingsRows
    ..['healthMerged'] = healthMerged
    ..['healthOrphaned'] = healthOrphaned
    ..['profileSettingsDeleted'] = profileDeleted;
}

/// 落进 `audiobook_playback_settings` 的键形（它们的 `updated_at` 构成设置行的时刻）。
bool _isPlaybackSetting(V182AudiobookStateKey kind) => switch (kind) {
  V182AudiobookStateKey.positionAt ||
  V182AudiobookStateKey.position ||
  V182AudiobookStateKey.healthOverlay => false,
  V182AudiobookStateKey.delayAt ||
  V182AudiobookStateKey.delay ||
  V182AudiobookStateKey.speed ||
  V182AudiobookStateKey.volume ||
  V182AudiobookStateKey.follow ||
  V182AudiobookStateKey.imagePause => true,
};

/// `getPrefTyped<int>` 的口径：`i:` 标签，或不带标签的裸整数。
int? _decodeInt(String raw) {
  final Object? v = PrefCodec.decodeUntyped(raw);
  return v is int ? v : null;
}

/// v182 倍速 / 音量读口 `double.tryParse(raw)`（写的是裸 `toString()`）：解析失败 v182
/// 回落 1.0，这里同样当读不出。
double? _decodeDouble(String raw) => double.tryParse(raw);

/// v182 读口 `getPrefTyped('audiobook_follow_<k>', true)` 就是
/// `PrefCodec.decode<bool>(raw, true)`，这里用同一个函数，逐字节同口径：`b:` 标签、
/// 不带标签的裸值（`raw == 'true'`，其余一律 false）都读得出；带别的标签（`i:1`、
/// `z:` 等）时 v182 回落缺省——用两个相反的缺省各解一次，结果不同即「回落了缺省」，
/// 当读不出返回 null（不搬，读出来仍是缺省 true）。
bool? _decodeBool(String raw) {
  final bool whenTrue = PrefCodec.decode<bool>(raw, true);
  final bool whenFalse = PrefCodec.decode<bool>(raw, false);
  return whenTrue == whenFalse ? whenTrue : null;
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
