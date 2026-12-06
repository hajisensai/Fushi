/// v185（BUG-5878）：书的「读完」标记有了跨设备 LWW 戳。
///
/// `epub_books.completed_at` 此前纯本机：没有任何同步通道带它，也没有戳，取消读完永远传不
/// 出去——桌面标了读完，手机经互联同步后只看到同步过去的阅读位置（章首 ≈ 0%）。v185 给它配
/// 一只戳 `completed_stamp_at`（epoch 毫秒，NOT NULL DEFAULT 0），与视频的
/// `video_progress.completed_stamp_at` 同形：同步按「严格较新的戳胜」逐书合并，带戳的 NULL
/// 标记 = 显式取消过。
///
/// 本台阶加列，并把存量已读完的行回填成 `completed_at` 的毫秒值（drift 的 `DateTime` 列存
/// 的是 epoch 秒）：旧版里标的读完首次同步就能压过从没标过的设备（戳 0），而不是被当成
/// 「从没写过」。没读完的行保持 0。只改 `completed_stamp_at = 0` 的行，重跑幂等。
library;

import 'package:drift/drift.dart';

/// 存量回填语句（见库文档）。
const String kV185BookFinishStampBackfillSql = '''
UPDATE epub_books SET completed_stamp_at = completed_at * 1000
WHERE completed_at IS NOT NULL AND completed_at > 0 AND completed_stamp_at = 0
''';

/// 跑 v185：加列 + 回填。[addColumn] 由调用方用生成的表定义加列（drift 的
/// `Migrator.addColumn`），这里不手写 DDL。
Future<void> runV185BookFinishStamp({
  required Future<void> Function() addColumn,
  required DatabaseConnectionUser db,
}) async {
  await addColumn();
  await db.customStatement(kV185BookFinishStampBackfillSql);
}
