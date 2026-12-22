/// v188：尚未发版的持久化变化往这里加段，不另开台阶。各段都可重跑（列按存在性守卫），
/// 中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（反馈 8li6TW_S6h，阅读器书签可编辑标题与备注）：`bookmarks.custom_title` / `note` /
///    `text_edited_at`——用户给书签起的标题、写的备注，与这一组的 LWW 戳。纯加列：存量书签
///    前两列 NULL（照旧显示自动标题）、戳 0（从没编辑过），位置锚点与 `label` 不动。
///    正文批注仍是 `label` 里的 `✎ …` 文本，不搬进备注列。
/// 2. DDL（反馈 b-dEyxLcFh，按整部作品设内容语言）：`media_collections.content_language` /
///    `content_language_updated_at`。纯加列：存量合集都是 NULL（没设过），成员行的
///    `language` 不动。
/// 3. DDL（反馈 9NDvo0LHas，统计中心手动补记）：`galgame_sessions.device_id`——游玩会话的来源，
///    与 `study_segments.device_id` 同一套解读（`StudyEntryOrigin`）。纯加列：存量会话都是空串
///    （计时器记下的）。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v188（见库文档）。[columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前表
/// 定义建过 / 重建过 `bookmarks` 时已带着新列。
Future<void> runV188Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  // 段 1：书签的用户标题 / 备注 / 编辑戳。
  for (final GeneratedColumn<Object> column in <GeneratedColumn<Object>>[
    db.bookmarks.customTitle,
    db.bookmarks.note,
    db.bookmarks.textEditedAt,
  ]) {
    if (!await columnExists('bookmarks', column.name)) {
      await migrator.addColumn(db.bookmarks, column);
    }
  }
  // 段 2：作品级内容语言与它的 LWW 戳。
  for (final GeneratedColumn<Object> column in <GeneratedColumn<Object>>[
    db.mediaCollections.contentLanguage,
    db.mediaCollections.contentLanguageUpdatedAt,
  ]) {
    if (!await columnExists('media_collections', column.name)) {
      await migrator.addColumn(db.mediaCollections, column);
    }
  }
  // 段 3：游玩会话的来源。
  if (!await columnExists(
    'galgame_sessions',
    db.galgameSessions.deviceId.name,
  )) {
    await migrator.addColumn(db.galgameSessions, db.galgameSessions.deviceId);
  }
}
