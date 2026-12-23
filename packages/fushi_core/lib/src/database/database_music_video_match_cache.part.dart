// 本地 MV 自动匹配的缓存（v173）。表语义见 music_video_match_cache_tables.dart。
part of 'database.dart';

mixin _FushiDbMusicVideoMatchCache on _$FushiDatabase {
  /// 视频 [path] 的声纹缓存；文件大小 / 修改时刻对不上（文件换过）当没有。
  Future<Uint8List?> getMusicVideoPrint(
    StoredPath path, {
    required int fileSizeBytes,
    required int fileModifiedAt,
  }) async {
    final MusicVideoPrintRow? row =
        await (select(musicVideoPrints)
              ..where(($MusicVideoPrintsTable t) => t.path.equalsValue(path)))
            .getSingleOrNull();
    if (row == null ||
        row.fileSizeBytes != fileSizeBytes ||
        row.fileModifiedAt != fileModifiedAt) {
      return null;
    }
    return row.print;
  }

  /// 写 / 覆盖视频 [path] 的声纹。
  Future<void> putMusicVideoPrint(
    StoredPath path, {
    required int fileSizeBytes,
    required int fileModifiedAt,
    required Uint8List print,
    required int computedAt,
  }) => into(musicVideoPrints).insertOnConflictUpdate(
    MusicVideoPrintsCompanion.insert(
      path: path,
      fileSizeBytes: fileSizeBytes,
      fileModifiedAt: fileModifiedAt,
      print: print,
      computedAt: computedAt,
    ),
  );

  /// [trackUids] 这些曲目的「已对齐过」记录，按 `(track_uid, video_path)` 索引（后台匹配
  /// 只取本轮要看的曲目：这张表是「曲目 × 视频」，整表读会随下载量一起涨）。
  Future<Map<(String, StoredPath), MusicVideoMatchCheckRow>>
  musicVideoMatchChecksOf(Iterable<String> trackUids) async =>
      <(String, StoredPath), MusicVideoMatchCheckRow>{
        for (final MusicVideoMatchCheckRow row
            in await (select(musicVideoMatchChecks)..where(
                  ($MusicVideoMatchChecksTable t) =>
                      t.trackUid.isInKeys(trackUids),
                ))
                .get())
          (row.trackUid, row.videoPath): row,
      };

  /// 记一次对齐（同一对覆盖）。
  Future<void> putMusicVideoMatchCheck({
    required String trackUid,
    required StoredPath videoPath,
    required int fileSizeBytes,
    required int fileModifiedAt,
    required int checkedAt,
  }) => into(musicVideoMatchChecks).insertOnConflictUpdate(
    MusicVideoMatchChecksCompanion.insert(
      trackUid: trackUid,
      videoPath: videoPath,
      fileSizeBytes: fileSizeBytes,
      fileModifiedAt: fileModifiedAt,
      checkedAt: checkedAt,
    ),
  );

  /// 全部 MV 绑定，按曲目分组（后台匹配一次取齐，不逐首查）。
  Future<Map<String, List<MusicVideoRow>>> musicVideosByTrack() async {
    final Map<String, List<MusicVideoRow>> out =
        <String, List<MusicVideoRow>>{};
    for (final MusicVideoRow row in await select(musicVideos).get()) {
      (out[row.trackUid] ??= <MusicVideoRow>[]).add(row);
    }
    return out;
  }
}
