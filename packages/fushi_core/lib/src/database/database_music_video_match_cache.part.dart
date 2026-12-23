// 本地 MV 自动匹配的缓存。表语义见 music_video_match_cache_tables.dart。
part of 'database.dart';

/// 一个对过的视频版本：文件戳与已和它对过的曲目。
typedef MusicVideoCheckedFile = ({
  int fileSizeBytes,
  int fileModifiedAt,
  Set<String> trackUids,
});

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

  /// 视频 [paths] 里对过的那些，各自和哪些曲目对过（后台匹配只取本轮的候选视频）。配对在
  /// 库里按视频聚成一行：配对数是「曲目 × 视频」，逐行搬会随下载量一起涨。
  Future<Map<StoredPath, MusicVideoCheckedFile>> musicVideoCheckedFiles(
    Iterable<StoredPath> paths,
  ) async {
    final $MusicVideoMatchFilesTable f = musicVideoMatchFiles;
    final $MusicVideoMatchChecksTable c = musicVideoMatchChecks;
    final Expression<String> uids = FunctionCallExpression<String>(
      'json_group_array',
      <Expression<Object>>[c.trackUid],
    );
    final List<TypedResult> rows =
        await (selectOnly(f).join(<Join<HasResultSet, Object?>>[
                innerJoin(c, c.videoId.equalsExp(f.id), useColumns: false),
              ])
              ..addColumns(<Expression<Object>>[
                f.path,
                f.fileSizeBytes,
                f.fileModifiedAt,
                uids,
              ])
              ..where(
                f.path.isInKeys(<String>[
                  for (final StoredPath p in paths) p.encode(),
                ]),
              )
              ..groupBy(<Expression<Object>>[f.id]))
            .get();
    return <StoredPath, MusicVideoCheckedFile>{
      for (final TypedResult r in rows)
        r.readWithConverter<StoredPath, String>(f.path)!: (
          fileSizeBytes: r.read(f.fileSizeBytes)!,
          fileModifiedAt: r.read(f.fileModifiedAt)!,
          trackUids: (jsonDecode(r.read(uids)!) as List<Object?>)
              .cast<String>()
              .toSet(),
        ),
    };
  }

  /// 记曲目 [trackUid] 与视频 [videoPath] 的这个版本对过了。这个路径上记的是别的版本时换
  /// 成新编号，旧版本的配对随之删掉。
  Future<void> putMusicVideoMatchCheck({
    required String trackUid,
    required StoredPath videoPath,
    required int fileSizeBytes,
    required int fileModifiedAt,
  }) => transaction(() async {
    final MusicVideoMatchFileRow? known =
        await (select(musicVideoMatchFiles)..where(
              ($MusicVideoMatchFilesTable t) => t.path.equalsValue(videoPath),
            ))
            .getSingleOrNull();
    final bool same =
        known != null &&
        known.fileSizeBytes == fileSizeBytes &&
        known.fileModifiedAt == fileModifiedAt;
    if (known != null && !same) await _deleteMatchFiles(<int>[known.id]);
    final int videoId = same
        ? known.id
        : await into(musicVideoMatchFiles).insert(
            MusicVideoMatchFilesCompanion.insert(
              path: videoPath,
              fileSizeBytes: fileSizeBytes,
              fileModifiedAt: fileModifiedAt,
            ),
          );
    await into(musicVideoMatchChecks).insert(
      MusicVideoMatchChecksCompanion.insert(
        videoId: videoId,
        trackUid: trackUid,
      ),
      mode: InsertMode.insertOrIgnore,
    );
  });

  /// 对过、但不在 [seen] 里的视频，连同「还有没有在库曲目和它对过」。
  Future<List<({int id, StoredPath path, bool hasLiveTrack})>>
  musicVideoMatchFilesNotIn(Set<StoredPath> seen) async {
    final $MusicVideoMatchFilesTable f = musicVideoMatchFiles;
    const CustomExpression<bool> hasLiveTrack = CustomExpression<bool>(
      'EXISTS (SELECT 1 FROM music_video_match_checks AS c '
      'JOIN music_tracks AS t ON t.track_uid = c.track_uid '
      'WHERE c.video_id = music_video_match_files.id '
      'AND t.deleted_at IS NULL)',
    );
    return <({int id, StoredPath path, bool hasLiveTrack})>[
      for (final TypedResult r in await (selectOnly(
        f,
      )..addColumns(<Expression<Object>>[f.id, f.path, hasLiveTrack])).get())
        if (r.readWithConverter<StoredPath, String>(f.path)!
            case final StoredPath path when !seen.contains(path))
          (id: r.read(f.id)!, path: path, hasLiveTrack: r.read(hasLiveTrack)!),
    ];
  }

  /// 删掉视频行 [ids] 与它们的配对（文件已不在，编号不会再发给别的视频）。
  Future<void> pruneMusicVideoMatchFiles(Iterable<int> ids) =>
      _deleteMatchFiles(ids);

  Future<void> _deleteMatchFiles(Iterable<int> ids) => (delete(
    musicVideoMatchFiles,
  )..where(($MusicVideoMatchFilesTable t) => t.id.isInKeys(ids))).go();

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
