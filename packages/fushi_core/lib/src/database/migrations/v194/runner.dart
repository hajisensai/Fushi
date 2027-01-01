/// v194：建 `media_server_book_links`（书架条目是媒体服务器上的哪个条目、进度对齐到哪里）。
/// 纯建表，存量没有归属；表按存在性守卫，中途崩溃后下次开库从头再跑一遍即补齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v194（见库文档）。
Future<void> runV194Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table) tableExists,
}) async {
  if (!await tableExists('media_server_book_links')) {
    await migrator.createTable(db.mediaServerBookLinks);
  }
}
