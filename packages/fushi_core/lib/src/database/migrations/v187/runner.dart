/// v187（第 8 批）：本批持久化变化的**唯一**台阶（v183–v186 已随 develop 发到 debug 包，本批
/// 不改它们；本批后续的持久化变化往这里加段）。各段按依赖顺序跑、都可重跑（列按存在性
/// 守卫），中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. `galgames.cover_origin`（拍板台 `design-arch-b1-cover-anime4k`）：游戏封面的来源
///    （[GalgameCoverOrigin]）。手选与自动获取的封面同名混放在 `game_covers/<id>.<ext>`，
///    存储页要按来源放开删除生成的那些，来源只能记在行上。存量全部 NULL = 来源没有记录，
///    按用户资产只读——v187 之前的封面分不清是谁定的，不猜。
///
/// 没有新索引；台阶收尾的 `_createDeclaredIndexes` 照常按声明建齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../galgame_cover_origin.dart';

/// 跑 v187（见库文档）。[columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前
/// 表定义建过 / 重建过这张表时已带着新列。
Future<void> runV187Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  if (!await columnExists('galgames', 'cover_origin')) {
    await migrator.addColumn(db.galgames, db.galgames.coverOrigin);
  }
}
