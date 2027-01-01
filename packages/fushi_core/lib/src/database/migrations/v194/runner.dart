/// v194：`epub_books.text_chapter_rule`——TXT 书导入时用的章节写法（反馈 6pVYxy1cZg）。
/// 纯加列，存量 NULL = 没记过，重新导入时照旧从章节文件名推断；列按存在性守卫，中途崩溃后
/// 下次开库从头再跑一遍即补齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';

/// 跑 v194（见库文档）。[columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前表
/// 定义建过这张表时已带着新列。
Future<void> runV194Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required Future<bool> Function(String table, String column) columnExists,
}) async {
  if (!await columnExists('epub_books', db.epubBooks.textChapterRule.name)) {
    await migrator.addColumn(db.epubBooks, db.epubBooks.textChapterRule);
  }
}
