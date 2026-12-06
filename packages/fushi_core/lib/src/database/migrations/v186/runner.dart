/// v186（第 8 批）：本批全部持久化变化的**唯一**台阶（v183–v185 已随 develop 发到 debug 包，
/// 本批不改它们；本批后续的持久化变化往这里加段，不再另开台阶）。每段都可重跑（列按存在性
/// 守卫），中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（拍板台 `design-di6Ket2Np7-web-queue`）：`web_mine_queue.primary_subtitle` /
///    `secondary_subtitle`——网页档入队 / 本地「看完再制卡」暂存时冻结的主 / 副字幕原文，
///    落卡渲染 `{primary-subtitle}` / `{secondary-subtitle}`。存量全部 NULL（v186 之前入队的
///    行没录过字幕原文，两个占位符照旧渲染成空串）。
///
/// 新列没有新索引；台阶收尾的 `_createDeclaredIndexes` 照常按声明建齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v186（见库文档）。[columnExists] 是库的存在性探测（从 v93 以前升上来的库在 v93 用当前
/// 表定义建 `web_mine_queue`，那时已经带着新列）。
Future<void> runV186Upgrade({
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
