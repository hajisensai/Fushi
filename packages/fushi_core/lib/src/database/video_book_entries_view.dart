/// 视频库的读模型：`video_books` 一行 + 它 `(book_uid, 0)` 的进度投影（第 3 批 H1，
/// 设计 §3.6）。
///
/// 进度的唯一真相是 `video_progress`（[VideoProgressRecords]），写者只有引擎的
/// `VideoProgressStore`。书架、继续观看、合集续播这类「列一批视频连同各自看到哪」的
/// 读者经本视图一次读齐，不各自再按 uid 查进度表；视图不存数据，所以不存在第二份进度。
///
/// 每个本地视频都有它的 `(book_uid, 0)` 进度行：`video_books` 的插入触发器
/// （[kVideoBookProgressRowTrigger]）建零值行，v183 的 `h1/progress` 段给存量行回填。
/// 所以这里用内连接——位置列与本表的非空性一致，视图行与 `video_books` 行一一对应。
///
/// 投影列（名字沿用 v182 的 `video_books` 列，读者不改口径）：
/// - [VideoBookEntries.lastPositionMs] = `position_ms`；
/// - [VideoBookEntries.lastPlayedAt] = 有断点（`position_ms > 0`）且时刻已知
///   （`position_at > 0`）时的 `position_at`，否则 NULL。`position_at` 同时是 LWW 戳：
///   清除进度 / 标记已看会把位置归零并盖新戳，那不是「这一集是什么时候看的」，归零的
///   位置不留观看痕迹（合集续播锚点，BUG-1542）；
/// - [VideoBookEntries.completedAt] = `completed_at`（毫秒）按 drift `DateTime` 的秒口径
///   投影；
/// - [VideoBookEntries.durationMs] = 本机播放器记下的真实片长。
library;

import 'package:drift/drift.dart';

import 'batch3_tables.dart';
import 'tables.dart';

/// 新插入的 `video_books` 行补一条零值进度行（已有就不动：同一 uid 的远端进度或删除前
/// 留下的进度原样接上）。新装库在 `onCreate`、升级库在 `h1/progress` 段建。
const String kVideoBookProgressRowTriggerName = 'video_books_progress_row_ai';

/// [kVideoBookProgressRowTriggerName] 的 DDL。
const String kVideoBookProgressRowTrigger =
    'CREATE TRIGGER $kVideoBookProgressRowTriggerName AFTER INSERT ON '
    'video_books BEGIN INSERT OR IGNORE INTO video_progress '
    '(video_uid, episode_index) VALUES (NEW.book_uid, 0); END';

/// 见库文档。
@DataClassName('VideoBookRow')
abstract class VideoBookEntries extends View {
  /// 视频库表。
  VideoBooks get videoBooks;

  /// 进度表。
  VideoProgressRecords get videoProgressRecords;

  /// 断点（毫秒）。
  Expression<int> get lastPositionMs => videoProgressRecords.positionMs;

  /// 留下断点的时刻（毫秒）；无断点或时刻未知为 NULL。
  Expression<int> get lastPlayedAt => CaseWhenExpression<int>(
    cases: <CaseWhen<bool, int>>[
      CaseWhen<bool, int>(
        videoProgressRecords.positionMs.isBiggerThanValue(0) &
            videoProgressRecords.positionAt.isBiggerThanValue(0),
        then: videoProgressRecords.positionAt,
      ),
    ],
  );

  /// 看完时刻；NULL = 未看完。
  Expression<DateTime> get completedAt =>
      (videoProgressRecords.completedAt / const Constant<int>(1000))
          .dartCast<DateTime>();

  /// 片长（毫秒）；未知为 NULL。
  Expression<int> get durationMs => videoProgressRecords.durationMs;

  @override
  Query<HasResultSet, dynamic> as() =>
      select(<Expression<Object>>[
        videoBooks.videoGroupingMode,
        videoBooks.bookUid,
        videoBooks.title,
        videoBooks.videoPath,
        videoBooks.language,
        videoBooks.subtitleSource,
        videoBooks.secondarySubtitleSource,
        videoBooks.subtitleFormat,
        videoBooks.embeddedSubtitleTrack,
        videoBooks.coverPath,
        lastPositionMs,
        lastPlayedAt,
        videoBooks.importedAt,
        videoBooks.localAddedAt,
        videoBooks.playlistJson,
        videoBooks.currentEpisode,
        videoBooks.audioTrackId,
        videoBooks.delayMs,
        videoBooks.secondaryDelayMs,
        completedAt,
        videoBooks.sourceId,
        videoBooks.streamSpecJson,
        durationMs,
      ]).from(videoBooks).join(<Join<HasResultSet, dynamic>>[
        innerJoin(
          videoProgressRecords,
          videoProgressRecords.videoUid.equalsExp(videoBooks.bookUid) &
              videoProgressRecords.episodeIndex.equals(0),
        ),
      ]);
}
