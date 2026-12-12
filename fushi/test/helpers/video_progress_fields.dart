import 'package:drift/drift.dart' show Column, DoUpdate, Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

// 测试夹具：逐字段读写一条视频进度（`video_progress` 的 `(uid, 集号)`）。
//
// 第 3 批 H1 之前视频断点 / 看完标记是成对的偏好键（值键 + `_at_` 戳键），同步类用例
// 习惯分别摆两边、分别断言。这里按同样的粒度给出字段级读写：**只用于摆夹具和读断言**，
// 写的是表本身，不经 [VideoProgressStore] 的业务规则（门槛 / LWW）——要验业务规则的
// 用例直接调 store。

Future<VideoProgress> _read(FushiDatabase db, String uid, int episode) =>
    VideoProgressStore.of(
      db,
    ).read(VideoProgressKey(uid, episodeIndex: episode));

Future<void> _write(
  FushiDatabase db,
  String uid,
  int episode,
  VideoProgressRecordsCompanion fields,
) => db
    .into(db.videoProgressRecords)
    .insert(
      fields.copyWith(
        videoUid: Value<String>(uid),
        episodeIndex: Value<int>(episode),
      ),
      onConflict: DoUpdate(
        (_) => fields,
        target: <Column<Object>>[
          db.videoProgressRecords.videoUid,
          db.videoProgressRecords.episodeIndex,
        ],
      ),
    );

/// 断点位置（毫秒）。
Future<int> testVideoPositionMs(
  FushiDatabase db,
  String uid, {
  int episode = 0,
}) async => (await _read(db, uid, episode)).positionMs;

/// 断点戳（毫秒，0 = 未知）。
Future<int> testVideoPositionAt(
  FushiDatabase db,
  String uid, {
  int episode = 0,
}) async => (await _read(db, uid, episode)).positionAt;

/// 只写断点位置，戳不动。
Future<void> setTestVideoPositionMs(
  FushiDatabase db,
  String uid,
  int positionMs, {
  int episode = 0,
}) => _write(
  db,
  uid,
  episode,
  VideoProgressRecordsCompanion(positionMs: Value<int>(positionMs)),
);

/// 只写断点戳，位置不动。
Future<void> setTestVideoPositionAt(
  FushiDatabase db,
  String uid,
  int at, {
  int episode = 0,
}) => _write(
  db,
  uid,
  episode,
  VideoProgressRecordsCompanion(positionAt: Value<int>(at)),
);

/// 看完时刻（毫秒；0 = 未看完，与旧镜像键同口径）。
Future<int> testVideoCompletedAt(FushiDatabase db, String uid) async =>
    (await _read(db, uid, 0)).completedAt ?? 0;

/// 看完标记的戳。
Future<int> testVideoCompletedStampAt(FushiDatabase db, String uid) async =>
    (await _read(db, uid, 0)).completedStampAt;

/// 只写看完时刻（0 = 未看完），戳不动。
Future<void> setTestVideoCompletedAt(
  FushiDatabase db,
  String uid,
  int completedAt,
) => _write(
  db,
  uid,
  0,
  VideoProgressRecordsCompanion(
    completedAt: Value<int?>(completedAt > 0 ? completedAt : null),
  ),
);

/// 只写看完标记的戳，看完时刻不动。
Future<void> setTestVideoCompletedStampAt(
  FushiDatabase db,
  String uid,
  int at,
) => _write(
  db,
  uid,
  0,
  VideoProgressRecordsCompanion(completedStampAt: Value<int>(at)),
);

/// 只写本机播放器记下的片长（毫秒），别的字段不动。
Future<void> setTestVideoDurationMs(
  FushiDatabase db,
  String uid,
  int durationMs,
) => _write(
  db,
  uid,
  0,
  VideoProgressRecordsCompanion(durationMs: Value<int?>(durationMs)),
);
