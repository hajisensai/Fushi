/// v192：尚未发版的持久化变化往这里加段，不另开台阶。各段都可重跑（列按存在性守卫），
/// 中途崩溃后下次开库从头再跑一遍即补齐：
///
/// 1. DDL（反馈 E6JyQQf6Qy，拍板台 E6JyQQf6Qy-playlist 选 b）：`music_playlists` 加
///    `sort_order` / `sort_order_at`——歌单列表的手动次序与它自己的修改时刻。纯加列：
///    存量全部 NULL = 没手动排过。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v192（见库文档）。[columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前表
/// 定义建过这张表时已带着新列。
Future<void> runV192Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  // 段 1：歌单列表的手动次序。
  for (final GeneratedColumn<int> column in <GeneratedColumn<int>>[
    db.musicPlaylists.sortOrder,
    db.musicPlaylists.sortOrderAt,
  ]) {
    if (!await columnExists('music_playlists', column.name)) {
      await migrator.addColumn(db.musicPlaylists, column);
    }
  }
}
