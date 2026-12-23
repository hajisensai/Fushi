// 音乐刮削（v133，docs/specs/2026-10-23-music-module-design.md §8）：识别结论 / 原始快照 /
// 字段锁的读写，识别身份在曲库目录上的叠加（重扫后重放），MV 绑定。表语义见
// music_scrape_tables.dart。
part of 'database.dart';

/// 把 `music_scrape_meta` 的识别身份叠加到 [trackUids] 及其专辑上（一个语句组，调用方
/// 负责事务）。
///
/// - 曲目：录音 MBID 取识别结论（用户手选 / 搜到的新 id 胜过可能已失效的标签 id）；
///   作品 MBID / AcoustID 只补空。
/// - 专辑：发行 MBID / 发行组 / 目录编号只补空——标签里写了的永远以标签为准。
///
/// 为什么要重放：扫描批次按标签整行 upsert（`writeMusicScanBatch`），标签里没有 MBID 的
/// 文件每重扫一次身份列就被冲回 NULL。
Future<void> _reapplyMusicScrapeOverlaySql(
  DatabaseConnectionUser db,
  List<String> trackUids,
) async {
  for (int i = 0; i < trackUids.length; i += 400) {
    final List<String> chunk = trackUids.sublist(
      i,
      (i + 400).clamp(0, trackUids.length),
    );
    final String marks = List<String>.filled(chunk.length, '?').join(',');
    const String matched =
        "m.track_uid = music_tracks.track_uid AND m.status = 'matched'";
    await db.customStatement(
      'UPDATE music_tracks SET '
      'mb_recording_id = (SELECT m.mb_recording_id FROM music_scrape_meta m '
      'WHERE $matched), '
      'mb_work_id = COALESCE(mb_work_id, (SELECT m.mb_work_id FROM '
      'music_scrape_meta m WHERE $matched)), '
      'acoustid = COALESCE(acoustid, (SELECT m.acoustid FROM '
      'music_scrape_meta m WHERE $matched)) '
      'WHERE track_uid IN ($marks) AND EXISTS (SELECT 1 FROM '
      'music_scrape_meta m WHERE $matched AND m.mb_recording_id IS NOT NULL)',
      chunk,
    );
    String fromAlbum(String column) =>
        '(SELECT m.$column FROM music_scrape_meta m JOIN music_tracks t '
        'ON t.track_uid = m.track_uid WHERE t.album_uid = '
        "music_albums.album_uid AND m.status = 'matched' AND "
        'm.$column IS NOT NULL ORDER BY m.scraped_at DESC LIMIT 1)';
    await db.customStatement(
      'UPDATE music_albums SET '
      'mb_release_id = COALESCE(mb_release_id, ${fromAlbum('mb_release_id')}), '
      'mb_release_group_id = COALESCE(mb_release_group_id, '
      '${fromAlbum('mb_release_group_id')}), '
      'catalog_no = COALESCE(catalog_no, ${fromAlbum('catalog_no')}) '
      'WHERE album_uid IN (SELECT album_uid FROM music_tracks '
      'WHERE album_uid IS NOT NULL AND track_uid IN ($marks))',
      chunk,
    );
  }
}

mixin _FushiDbMusicScrape on _$FushiDatabase {
  /// 写一首的识别结论（整行覆盖）+ 这次识别取到的原始快照（按外部实体覆盖），并把身份
  /// 叠加到曲库目录上。一个事务。
  Future<void> writeMusicScrapeResult({
    required MusicScrapeMetaCompanion meta,
    List<MusicMetadataRawSnapshotsCompanion> snapshots =
        const <MusicMetadataRawSnapshotsCompanion>[],
  }) => transaction(() async {
    await into(musicScrapeMeta).insertOnConflictUpdate(meta);
    for (final MusicMetadataRawSnapshotsCompanion s in snapshots) {
      await upsertMusicRawSnapshot(s);
    }
    await _reapplyMusicScrapeOverlaySql(this, <String>[meta.trackUid.value]);
  });

  /// 写一条资料源原始快照（按 `(provider, snapshot_kind, external_id)` 覆盖）。专辑级
  /// 资料源（DLsite 作品）不经曲目识别结论，单独用这个写。
  Future<void> upsertMusicRawSnapshot(
    MusicMetadataRawSnapshotsCompanion s,
  ) => into(musicMetadataRawSnapshots).insert(
    s,
    onConflict:
        DoUpdate<$MusicMetadataRawSnapshotsTable, MusicMetadataRawSnapshotRow>(
          (_) => MusicMetadataRawSnapshotsCompanion(
            rawJson: s.rawJson,
            fetchedAt: s.fetchedAt,
          ),
          target: <Column>[
            musicMetadataRawSnapshots.provider,
            musicMetadataRawSnapshots.snapshotKind,
            musicMetadataRawSnapshots.externalId,
          ],
        ),
  );

  Future<MusicScrapeMetaRow?> getMusicScrapeMeta(String trackUid) =>
      (select(musicScrapeMeta)
            ..where(($MusicScrapeMetaTable t) => t.trackUid.equals(trackUid)))
          .getSingleOrNull();

  /// 清掉一首的识别结论（「取消识别」）：身份列回到标签值要等下次重扫，这里先把叠加上去
  /// 的录音 MBID 清空，避免界面继续显示旧身份。
  Future<void> clearMusicScrapeResult(String trackUid) => transaction(() async {
    await (delete(
      musicScrapeMeta,
    )..where(($MusicScrapeMetaTable t) => t.trackUid.equals(trackUid))).go();
    await (update(musicTracks)
          ..where(($MusicTracksTable t) => t.trackUid.equals(trackUid)))
        .write(const MusicTracksCompanion(mbRecordingId: Value<String?>(null)));
  });

  Future<MusicMetadataRawSnapshotRow?> getMusicRawSnapshot({
    required String provider,
    required String snapshotKind,
    required String externalId,
  }) =>
      (select(musicMetadataRawSnapshots)..where(
            ($MusicMetadataRawSnapshotsTable t) =>
                t.provider.equals(provider) &
                t.snapshotKind.equals(snapshotKind) &
                t.externalId.equals(externalId),
          ))
          .getSingleOrNull();

  /// [externalIds] 这些条目的原始响应（externalId → 行，没有的不在内），一次读完。
  Future<Map<String, MusicMetadataRawSnapshotRow>> getMusicRawSnapshots({
    required String provider,
    required String snapshotKind,
    required Iterable<String> externalIds,
  }) async => <String, MusicMetadataRawSnapshotRow>{
    for (final MusicMetadataRawSnapshotRow row
        in await (select(musicMetadataRawSnapshots)..where(
              ($MusicMetadataRawSnapshotsTable t) =>
                  t.provider.equals(provider) &
                  t.snapshotKind.equals(snapshotKind) &
                  t.externalId.isInKeys(externalIds),
            ))
            .get())
      row.externalId: row,
  };

  /// 在库曲目里还没有识别结论（或结论早于 [olderThanVersion] 版刮削器）的，按专辑 / 曲序。
  Future<List<MusicTrackRow>> listMusicTracksNeedingScrape({
    required int olderThanVersion,
    int? limit,
  }) async {
    final Expression<bool> fresh = existsQuery(
      select(musicScrapeMeta)..where(
        ($MusicScrapeMetaTable m) =>
            m.trackUid.equalsExp(musicTracks.trackUid) &
            m.scraperVersion.isBiggerOrEqualValue(olderThanVersion),
      ),
    );
    final SimpleSelectStatement<$MusicTracksTable, MusicTrackRow> q =
        select(musicTracks)
          ..where(($MusicTracksTable t) => t.deletedAt.isNull() & fresh.not())
          ..orderBy(<OrderingTerm Function($MusicTracksTable)>[
            ($MusicTracksTable t) => OrderingTerm(expression: t.albumUid),
            ($MusicTracksTable t) => OrderingTerm(expression: t.discNo),
            ($MusicTracksTable t) => OrderingTerm(expression: t.trackNo),
          ]);
    if (limit != null) q.limit(limit);
    return q.get();
  }

  /// 在库曲目里录音 MBID 落在 [recordingIds] 的（「其它版本」里本地有的直接可播）。
  Future<List<MusicTrackRow>> listMusicTracksByRecordingIds(
    Set<String> recordingIds,
  ) async {
    if (recordingIds.isEmpty) return const <MusicTrackRow>[];
    final List<MusicTrackRow> out = <MusicTrackRow>[];
    final List<String> ids = recordingIds.toList();
    for (int i = 0; i < ids.length; i += 400) {
      out.addAll(
        await (select(musicTracks)..where(
              ($MusicTracksTable t) =>
                  t.deletedAt.isNull() &
                  t.mbRecordingId.isInKeys(
                    ids.sublist(i, (i + 400).clamp(0, ids.length)),
                  ),
            ))
            .get(),
      );
    }
    return out;
  }

  // ── 字段锁 ──

  Future<Set<String>> listMusicLockedFields({
    required String entityKind,
    required String entityUid,
  }) async {
    final List<MusicLockedFieldRow> rows =
        await (select(musicLockedFields)..where(
              ($MusicLockedFieldsTable t) =>
                  t.entityKind.equals(entityKind) &
                  t.entityUid.equals(entityUid),
            ))
            .get();
    return <String>{for (final MusicLockedFieldRow r in rows) r.field};
  }

  /// 把一个实体的锁集合整体换成 [fields]。
  Future<void> setMusicLockedFields({
    required String entityKind,
    required String entityUid,
    required Set<String> fields,
    required int lockedAt,
  }) => transaction(() async {
    await (delete(musicLockedFields)..where(
          ($MusicLockedFieldsTable t) =>
              t.entityKind.equals(entityKind) &
              t.entityUid.equals(entityUid) &
              t.field.isNotInKeys(fields),
        ))
        .go();
    for (final String f in fields) {
      await into(musicLockedFields).insert(
        MusicLockedFieldsCompanion.insert(
          entityKind: entityKind,
          entityUid: entityUid,
          field: f,
          lockedAt: lockedAt,
        ),
        mode: InsertMode.insertOrIgnore,
      );
    }
  });

  /// 全部专辑行（含没有在库曲目的），数据根迁移改写 `cover_path` 用。
  Future<List<MusicAlbumRow>> listAllMusicAlbumsForPathRebase() =>
      select(musicAlbums).get();

  /// 专辑封面换成刮削下载的本地文件（[coverPath]）。专辑已有目录封面时不动——目录图是
  /// 用户自己放的，优先级最高。返回是否写了。
  Future<bool> setMusicAlbumScrapedCover({
    required String albumUid,
    required StoredPath coverPath,
    required int updatedAt,
  }) async {
    final int n =
        await (update(musicAlbums)..where(
              ($MusicAlbumsTable t) =>
                  t.albumUid.equals(albumUid) & t.coverPath.isNull(),
            ))
            .write(
              MusicAlbumsCompanion(
                coverPath: Value<StoredPath?>(coverPath),
                updatedAt: Value<int>(updatedAt),
              ),
            );
    return n > 0;
  }

  /// 有封面指针的专辑的瘦投影（存储页「封面」类目按条目列音乐封面）：`album_uid` /
  /// `title` / 封面的本机绝对路径。指针解析不出本机路径的行不在结果里。
  Future<List<({String albumUid, String title, String coverPath})>>
  allMusicAlbumCoverPaths() async {
    final JoinedSelectStatement<HasResultSet, dynamic> query =
        selectOnly(musicAlbums)
          ..addColumns(<Expression<Object>>[
            musicAlbums.albumUid,
            musicAlbums.title,
            musicAlbums.coverPath,
          ])
          ..where(musicAlbums.coverPath.isNotNull());
    return <({String albumUid, String title, String coverPath})>[
      for (final TypedResult r in await query.get())
        if (rootRegistry.localPathOrEmpty(
              r.readWithConverter<StoredPath?, String>(musicAlbums.coverPath),
            )
            case final String path when path.isNotEmpty)
          (
            albumUid: r.read(musicAlbums.albumUid)!,
            title: r.read(musicAlbums.title)!,
            coverPath: path,
          ),
    ];
  }

  /// 释放一张 app 生成的音乐封面（`music_covers` 里的刮削下载 / 远程目录图缓存）的全部
  /// 引用：同一个事务里把指着 [coverPath] 的专辑封面与播放记录快照里的封面清空。
  /// 服务器下载行（`music_server_downloads`，封面在下载目录里、不在这里）也指着它时
  /// 什么都不动，返回 [CoverReleaseOutcome.referencedElsewhere]。
  ///
  /// 文件由调用方在事务提交后删（`music_covers` 不归受管文件账本）；这里只保证删文件
  /// 之前库里已经没有指着它的行。
  Future<CoverReleaseOutcome> releaseGeneratedMusicCover(
    StoredPath coverPath,
  ) => transaction(() async {
    final Expression<int> n = countAll();
    final TypedResult downloads =
        await (selectOnly(musicServerDownloads)
              ..addColumns(<Expression<Object>>[n])
              ..where(musicServerDownloads.coverPath.equalsValue(coverPath)))
            .getSingle();
    if (downloads.read(n)! > 0) return CoverReleaseOutcome.referencedElsewhere;
    await (update(musicAlbums)
          ..where(($MusicAlbumsTable t) => t.coverPath.equalsValue(coverPath)))
        .write(const MusicAlbumsCompanion(coverPath: Value<StoredPath?>(null)));
    await (update(musicPlayEvents)..where(
          ($MusicPlayEventsTable t) => t.coverPath.equalsValue(coverPath),
        ))
        .write(
          const MusicPlayEventsCompanion(coverPath: Value<StoredPath?>(null)),
        );
    await (update(musicPlayEvents)..where(
          ($MusicPlayEventsTable t) => t.sourceCover.equalsValue(coverPath),
        ))
        .write(
          const MusicPlayEventsCompanion(sourceCover: Value<StoredPath?>(null)),
        );
    return CoverReleaseOutcome.released;
  });

  // ── MV 绑定（music_videos，v130 已建表）──

  /// 曲目的 MV 绑定，按「用户确认优先、置信度降序」排。
  Future<List<MusicVideoRow>> listMusicVideos(String trackUid) =>
      _musicVideosOf(trackUid).get();

  /// 同 [listMusicVideos]，绑定增删改（后台匹配绑上、手动找 / 改偏移 / 解绑）时重发。
  Stream<List<MusicVideoRow>> watchMusicVideos(String trackUid) =>
      _musicVideosOf(trackUid).watch();

  SimpleSelectStatement<$MusicVideosTable, MusicVideoRow> _musicVideosOf(
    String trackUid,
  ) => select(musicVideos)
    ..where(($MusicVideosTable t) => t.trackUid.equals(trackUid))
    ..orderBy(<OrderingTerm Function($MusicVideosTable)>[
      ($MusicVideosTable t) =>
          OrderingTerm(expression: t.isUserBound, mode: OrderingMode.desc),
      ($MusicVideosTable t) =>
          OrderingTerm(expression: t.confidence, mode: OrderingMode.desc),
    ]);

  /// 绑定 / 更新一条 MV（按 `(track_uid, kind, ref)` 唯一）。
  Future<void> upsertMusicVideo(MusicVideosCompanion row) =>
      into(musicVideos).insert(
        row,
        onConflict: DoUpdate<$MusicVideosTable, MusicVideoRow>(
          (_) => MusicVideosCompanion(
            offsetMs: row.offsetMs,
            confidence: row.confidence,
            isUserBound: row.isUserBound,
            updatedAt: row.updatedAt,
          ),
          target: <Column>[
            musicVideos.trackUid,
            musicVideos.kind,
            musicVideos.ref,
          ],
        ),
      );

  Future<void> deleteMusicVideo(int id) => (delete(
    musicVideos,
  )..where(($MusicVideosTable t) => t.id.equals(id))).go();
}
