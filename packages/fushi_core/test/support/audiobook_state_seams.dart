/// 测试用的有声书播放状态读写缝（第 3 批 I2，设计 §3.8）。
///
/// v182 的位置 / 调轴是「值键 + 戳键」两条偏好，测试直接 `setPrefTyped` 两个键来
/// 摆前提、`getPrefTyped` 来断言；搬进 `audiobook_progress` /
/// `audiobook_playback_settings` 后值与戳是同一行的两列。这里给测试同样细的口子：
/// 只摆值或只摆戳（另一列保持原样），以及区分「没有这行」与「行里是 0」的读法。
/// 产品代码只走 [AudiobookStateStore]，不用这些缝。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';

extension AudiobookStateSeams on FushiDatabase {
  Future<AudiobookProgressRow?> _progressRow(String key) => (select(
    audiobookProgressRecords,
  )..where((t) => t.progressKey.equals(key))).getSingleOrNull();

  Future<AudiobookPlaybackSettingsRow?> _settingsRow(String key) => (select(
    audiobookPlaybackSettings,
  )..where((t) => t.progressKey.equals(key))).getSingleOrNull();

  /// 这本书的位置；没有行时给 [absent]。
  Future<int> audiobookPositionOr(String key, int absent) async =>
      (await _progressRow(key))?.positionMs ?? absent;

  /// 这本书位置的戳（毫秒）；没有行时给 [absent]。
  Future<int> audiobookPositionStampOr(String key, int absent) async =>
      (await _progressRow(key))?.positionAt ?? absent;

  /// 只摆位置值，戳保持原样（没有行时戳为 0）。
  Future<void> seedAudiobookPosition(String key, int positionMs) async {
    final AudiobookPosition cur = await AudiobookStateStore(this).position(key);
    await AudiobookStateStore(
      this,
    ).putPosition(key, positionMs: positionMs, stampMs: cur.updatedAtMs);
  }

  /// 只摆位置的戳，值保持原样（没有行时值为 0）。
  Future<void> seedAudiobookPositionStamp(String key, int stampMs) async {
    final AudiobookPosition cur = await AudiobookStateStore(this).position(key);
    await AudiobookStateStore(
      this,
    ).putPosition(key, positionMs: cur.positionMs, stampMs: stampMs);
  }

  /// 这本书的调轴；没有值时给 [absent]。
  Future<int> audiobookDelayOr(String key, int absent) async =>
      (await _settingsRow(key))?.delayMs ?? absent;

  /// 这本书调轴的戳（毫秒）；没有行时给 [absent]。
  Future<int> audiobookDelayStampOr(String key, int absent) async =>
      (await _settingsRow(key))?.delayAt ?? absent;

  /// 只摆调轴值，戳保持原样。
  Future<void> seedAudiobookDelay(String key, int delayMs) => _upsertSettings(
    key,
    AudiobookPlaybackSettingsCompanion(delayMs: Value<int?>(delayMs)),
  );

  /// 只摆调轴的戳，值保持原样。
  Future<void> seedAudiobookDelayStamp(String key, int stampMs) =>
      _upsertSettings(
        key,
        AudiobookPlaybackSettingsCompanion(delayAt: Value<int>(stampMs)),
      );

  Future<void> _upsertSettings(
    String key,
    AudiobookPlaybackSettingsCompanion patch,
  ) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    await into(audiobookPlaybackSettings).insert(
      patch.copyWith(
        progressKey: Value<String>(key),
        updatedAt: Value<int>(now),
      ),
      onConflict: DoUpdate(
        (_) => patch.copyWith(updatedAt: Value<int>(now)),
        target: <Column<Object>>[audiobookPlaybackSettings.progressKey],
      ),
    );
  }
}
