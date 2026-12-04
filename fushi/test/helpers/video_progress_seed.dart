import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

/// 测试夹具：给视频 [uid] 种一份「看到哪 / 何时看的 / 看完没」（第 3 批 H1 起进度只在
/// `video_progress`，`video_books` 没有进度列）。经 [VideoProgressStore] 的直写口落地，
/// 不另造写入路径：
/// - [positionMs] / [playedAt]：断点与留下断点的时刻（null = 时刻未知，戳 0）；
/// - [completedAt]：看完时刻，戳取同一时刻（null = 不动看完标记）。
///
/// 视频行在前在后都行：行的插入触发器只补缺失的零值行，不覆盖已种的进度。
Future<void> seedVideoProgress(
  FushiDatabase db,
  String uid, {
  int positionMs = 0,
  int? playedAt,
  DateTime? completedAt,
}) async {
  final VideoProgressStore store = VideoProgressStore.of(db);
  await store.putPosition(
    VideoProgressKey(uid),
    positionMs: positionMs,
    at: playedAt ?? 0,
  );
  if (completedAt != null) {
    final int ms = completedAt.millisecondsSinceEpoch;
    await store.mergeCompleted(uid, completedAt: ms, stampAt: ms);
  }
}
