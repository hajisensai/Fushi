/// v193：建 `video_directory_seasons`（用户给目录指定的季号）。v192 已被滚动构建跑过，新表
/// 另开台阶。纯建表，存量没有指定；表按存在性守卫，中途崩溃后下次开库从头再跑一遍即补齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v193（见库文档）。
Future<void> runV193Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table) tableExists,
}) async {
  if (!await tableExists('video_directory_seasons')) {
    await migrator.createTable(db.videoDirectorySeasons);
  }
}
