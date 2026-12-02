/// 播放位置（视频断点 / 有声书位置）「取较新时间戳」LWW 的唯一定义。
///
/// 单独成文件、纯 Dart 无依赖：视频进度的唯一读写口 `VideoProgressStore`（续播点
/// `resumePoint`、落地 `mergePosition` / `mergeFrom`）、互联 host 的位置端点
/// （`fushi_library_host_service.dart`，经那里 re-export）、client 的卡片判定都从这里取
/// 同一份平局规则，不再各写一份（第 3 批 H1 复审：store 曾另写一份逐行相同的
/// `newestVideoPosition`）。守卫
/// `fushi/test/sync/position_lww_single_definition_guard_test.dart` 钉住「位置 LWW 只在
/// 这里比较戳」。
library;

/// 播放位置跨设备冲突解决——「取较新时间戳」last-write-wins（LWW）。
///
/// 视频（TODO-653）与有声书（BUG-471）共用同一实现：历史上
/// `resolveVideoPositionSync` 与 `resolveAudiobookPositionSync` 除注释外逐字节
/// 相同，命名统一轮合并为本函数。纯函数。
///
/// host 收到 client 上报时用它决定是否覆盖已存进度，client 恢复 / 全量 sweep 时
/// 用它在 host 真相与本地进度之间选较新者。旧数据无独立时间戳记 0，被任何带
/// 时间戳的对端进度盖过（向后兼容降级）。
///
/// [localPositionMs]/[localUpdatedAtMs] 一侧；[remotePositionMs]/[remoteUpdatedAtMs]
/// 另一侧。返回胜出的 (位置, 更新时间)。时间戳相等（含都为 0）时返回较大位置
/// （看/听得更远者胜），保留 local 一侧的时间戳。
///
/// 关系脚注（本轮未并入，合并需单独评审）：书籍进度 `resolveBookProgressSync` 是
/// 同范式的双维（sectionIndex + normCharOffset）变体；云通道
/// `SyncManager._determineSyncDirection` 是同范式的方向枚举变体（返回同步方向而非
/// 胜者值，且带存储网格量化 tie-break）。
({int positionMs, int updatedAtMs}) resolvePositionLww({
  required int localPositionMs,
  required int localUpdatedAtMs,
  required int remotePositionMs,
  required int remoteUpdatedAtMs,
}) {
  if (remoteUpdatedAtMs > localUpdatedAtMs) {
    return (positionMs: remotePositionMs, updatedAtMs: remoteUpdatedAtMs);
  }
  if (localUpdatedAtMs > remoteUpdatedAtMs) {
    return (positionMs: localPositionMs, updatedAtMs: localUpdatedAtMs);
  }
  // 时间戳相等（含都为 0）：取较大位置（看/听得更远者胜），保留该时间戳。
  final int winnerPos = localPositionMs >= remotePositionMs
      ? localPositionMs
      : remotePositionMs;
  return (positionMs: winnerPos, updatedAtMs: localUpdatedAtMs);
}
