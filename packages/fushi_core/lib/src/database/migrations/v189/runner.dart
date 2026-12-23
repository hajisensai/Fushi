/// v189：尚未发版的持久化变化往这里加段，不另开台阶。各段都可重跑（列按存在性守卫），
/// 中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（反馈 b-dEyxLcFh，按整部作品设内容语言）：`media_collections.content_language` /
///    `content_language_updated_at`。纯加列：存量合集都是 NULL（没设过），成员行的
///    `language` 不动。
/// 2. DDL（反馈 9NDvo0LHas，统计中心手动补记）：`galgame_sessions.device_id`——游玩会话的来源，
///    与 `study_segments.device_id` 同一套解读（`StudyEntryOrigin`）。纯加列：存量会话都是空串
///    （计时器记下的）。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v189（见库文档）。[columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前表
/// 定义建过 / 重建过这些表时已带着新列。
Future<void> runV189Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  // 段 1：作品级内容语言与它的 LWW 戳。
  for (final GeneratedColumn<Object> column in <GeneratedColumn<Object>>[
    db.mediaCollections.contentLanguage,
    db.mediaCollections.contentLanguageUpdatedAt,
  ]) {
    if (!await columnExists('media_collections', column.name)) {
      await migrator.addColumn(db.mediaCollections, column);
    }
  }
  // 段 2：游玩会话的来源。
  if (!await columnExists(
    'galgame_sessions',
    db.galgameSessions.deviceId.name,
  )) {
    await migrator.addColumn(db.galgameSessions, db.galgameSessions.deviceId);
  }
}
