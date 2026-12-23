import 'package:drift/drift.dart';

import '../storage/stored_path.dart';

// ── music_video_prints / music_video_match_files / music_video_match_checks ──
//
// 本地 MV 自动匹配（曲目 ↔ 附近视频 / 蓝光流的声纹对齐）的缓存：让「一个视频一辈子只解码
// 一次、一对（歌, 视频）只对齐一次」。
//
// - `music_video_prints`（v173）：视频音轨的声纹（Chromaprint 原始 u32 序列，小端字节），键是
//   本机路径；文件大小 / 修改时刻变了即失效重算（与 `video_content_fingerprints` 同一组
//   判据）。专辑十首歌对同一张盘时，盘里每条流只解码一次。
// - `music_video_match_files`（v190）：对过的视频**版本**，一行一个（路径 + 大小 + 修改时刻）。
//   同一路径的文件换了就换新 id（[MusicVideoMatchFiles.id] 不复用），旧版本的配对随行级联
//   删掉——配对不会错挂到后来占了这个路径的别的视频上；整库换根 / 搬目录按路径清单改写这一
//   行的路径，id 不变，配对跟着走。
// - `music_video_match_checks`（v173，v190 起只存编号）：某首歌已经和某个视频版本对齐过——没
//   对上也记，文件不变就不再对。手动「找本地 MV」不看这张表（强制重对）。没有配对的视频行由
//   触发器回收（[kMusicVideoMatchFileGcTrigger]）；视频文件已不在的由后台匹配回收
//   （`pruneMusicVideoMatchFiles`）。
//
// **纯缓存**、设备本地（不进备份 / 同步 / 合并导入）：内容全由本机文件算出，路径与
// track_uid 都是本机的。与曲目表无外键，删曲目留下的配对只是用不上的缓存。
@DataClassName('MusicVideoPrintRow')
class MusicVideoPrints extends Table {
  /// 视频文件的本机绝对路径。
  TextColumn get path => text().map(const StoredPathConverter())();

  /// 算声纹当时的文件大小（字节），失效判据。
  IntColumn get fileSizeBytes => integer()();

  /// 算声纹当时的文件修改时刻（毫秒），失效判据。
  IntColumn get fileModifiedAt => integer()();

  /// 声纹：u32 序列按小端存成字节。
  BlobColumn get print => blob()();

  /// 本行写入时刻（毫秒）。
  IntColumn get computedAt => integer()();

  @override
  Set<Column> get primaryKey => <Column>{path};
}

@DataClassName('MusicVideoMatchFileRow')
class MusicVideoMatchFiles extends Table {
  /// 视频版本的编号；AUTOINCREMENT，删掉的号不再发。
  IntColumn get id => integer().autoIncrement()();

  /// 视频文件的本机路径。
  TextColumn get path => text().map(const StoredPathConverter()).unique()();

  /// 对齐当时视频文件的大小（字节）。
  IntColumn get fileSizeBytes => integer()();

  /// 对齐当时视频文件的修改时刻（毫秒）。
  IntColumn get fileModifiedAt => integer()();
}

@DataClassName('MusicVideoMatchCheckRow')
class MusicVideoMatchChecks extends Table {
  /// 对过的视频版本。排在主键前面：后台匹配按候选视频取记录，级联删除也按它找。
  IntColumn get videoId => integer().references(
    MusicVideoMatchFiles,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// `music_tracks.track_uid`（无外键，见文件头）。
  TextColumn get trackUid => text()();

  @override
  Set<Column> get primaryKey => <Column>{videoId, trackUid};

  @override
  bool get withoutRowId => true;
}

const String kMusicVideoMatchFileGcTriggerName =
    'trg_music_video_match_file_gc';

/// 最后一条配对删掉时回收视频行。
const String kMusicVideoMatchFileGcTrigger =
    'CREATE TRIGGER $kMusicVideoMatchFileGcTriggerName '
    'AFTER DELETE ON music_video_match_checks '
    'WHEN NOT EXISTS (SELECT 1 FROM music_video_match_checks '
    'WHERE video_id = OLD.video_id) '
    'BEGIN DELETE FROM music_video_match_files WHERE id = OLD.video_id; END';

/// 建 MV 匹配缓存的触发器（新装库与 v190 共用；重跑幂等）。
Future<void> createMusicVideoMatchTriggers(Migrator m) async {
  await m.database.customStatement(
    'DROP TRIGGER IF EXISTS $kMusicVideoMatchFileGcTriggerName',
  );
  await m.createTrigger(
    Trigger(kMusicVideoMatchFileGcTrigger, kMusicVideoMatchFileGcTriggerName),
  );
}
