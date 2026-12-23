/// v190：尚未发版的持久化变化往这里加段，不另开台阶。各段都可重跑（列按存在性守卫），
/// 中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（用户 2026-12-23「改成打轴的操作方法」）：
///    `video_subtitle_text_overrides.edited_start_ms`——字幕工作台里改过的起点（字幕时间轴
///    毫秒）。纯加列：存量全部 NULL = 起点没改过；命中键 `start_ms` 仍是字幕源里的起点。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v190（见库文档）。[columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前表
/// 定义建过这张表时已带着新列。
Future<void> runV190Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  // 段 1：手改字幕覆盖层的起点列。
  if (!await columnExists(
    'video_subtitle_text_overrides',
    db.videoSubtitleTextOverrides.editedStartMs.name,
  )) {
    await migrator.addColumn(
      db.videoSubtitleTextOverrides,
      db.videoSubtitleTextOverrides.editedStartMs,
    );
  }
}
