/// 视频库的读模型：`video_books` 一行 + 它 `(book_uid, 0)` 的进度投影（第 3 批 H1，
/// 设计 §3.6）。视图本体在 `video_book_entries.drift`（数据类 `VideoBookRow`）。
///
/// 进度的唯一真相是 `video_progress`（[VideoProgressRecords]），写者只有引擎的
/// `VideoProgressStore`。书架、继续观看、合集续播这类「列一批视频连同各自看到哪」的
/// 读者经本视图一次读齐，不各自再按 uid 查进度表；视图不存数据，所以不存在第二份进度。
///
/// 视图对进度表是**左外连接**：视图行与 `video_books` 行一一对应，不依赖进度行存在。
/// 插入触发器（[kVideoBookProgressRowTrigger]）给新视频建零值行只是写口便利；整表
/// 操作（备份导出没勾「进度」时清空 `video_progress`、外来库）都可能让进度行缺席，
/// 缺席时视频照常可见、按「没看过」投影。
///
/// 投影列（名字沿用 v182 的 `video_books` 列，读者不改口径）：
/// - `last_position_ms` = `COALESCE(position_ms, 0)`；
/// - `last_played_at` = `played_at`（这一集最近一次被播放的时刻，合集续播锚点，
///   BUG-1542）。不从 `position_at` 推：那是断点的 LWW 戳，标记已看 / 未看、互联抬戳都会
///   改它，「何时看的」与「两份断点谁新」是两件事，各存一列；
/// - `completed_at` = `completed_at`（毫秒）按 drift `DateTime` 的秒口径投影；
/// - `duration_ms` = 本机播放器记下的真实片长。
///
/// 另带 `video_books.archived_at`（v187，「已归档」：本机原件已按用户意愿删掉、条目留作
/// 纪念，见 `VideoBooks.archivedAt`）——书架、打开路径、对账都按它分辨「归档」与「缺失」。
library;

import 'batch3_tables.dart';

/// 新插入的 `video_books` 行补一条零值进度行（已有就不动：同一 uid 的远端进度或删除前
/// 留下的进度原样接上）。新装库在 `onCreate`、升级库在 `h1/progress` 段建。
const String kVideoBookProgressRowTriggerName = 'video_books_progress_row_ai';

/// [kVideoBookProgressRowTriggerName] 的 DDL。
const String kVideoBookProgressRowTrigger =
    'CREATE TRIGGER $kVideoBookProgressRowTriggerName AFTER INSERT ON '
    'video_books BEGIN INSERT OR IGNORE INTO video_progress '
    '(video_uid, episode_index) VALUES (NEW.book_uid, 0); END';
