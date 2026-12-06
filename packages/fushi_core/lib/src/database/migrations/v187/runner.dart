/// v187：v183–v186 已随 develop 发到 debug 包（v186 是 BUG-5601 的
/// `collection_member_tombstones.auto_pruned`），不再改它们；尚未发版的后续持久化变化往这里
/// 加段，不另开台阶。每段都可重跑（列按存在性守卫），中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（拍板台 `design-di6Ket2Np7-web-queue`）：`web_mine_queue.primary_subtitle` /
///    `secondary_subtitle`——网页档入队 / 本地「看完再制卡」暂存时冻结的主 / 副字幕原文，
///    落卡渲染 `{primary-subtitle}` / `{secondary-subtitle}`。存量全部 NULL（v187 之前入队的
///    行没录过字幕原文，两个占位符照旧渲染成空串）。
///
/// 新列没有新索引；台阶收尾的 `_createDeclaredIndexes` 照常按声明建齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v187（见库文档）。[columnExists] 是库的存在性探测（从 v93 以前升上来的库在 v93 用当前
/// 表定义建 `web_mine_queue`，那时已经带着新列）。
Future<void> runV187Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  if (!await columnExists('web_mine_queue', 'primary_subtitle')) {
    await migrator.addColumn(db.webMineQueue, db.webMineQueue.primarySubtitle);
  }
  if (!await columnExists('web_mine_queue', 'secondary_subtitle')) {
    await migrator.addColumn(
      db.webMineQueue,
      db.webMineQueue.secondarySubtitle,
    );
  }
}
