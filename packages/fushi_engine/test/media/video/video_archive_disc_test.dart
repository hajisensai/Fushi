// 原盘归档（用户 2026-12-22：「原盘也能归档以腾空间，但 CD 音轨、扫图、字幕等一律不删」）。
//
// 钉子：
// - 只删码流（m2ts / ssif），盘内结构文件、STREAM 目录、盘外的 CD / cue / 扫图 / sup 都留着；
//   带只读属性的码流照样删得掉；
// - 以整张盘为单位：同盘还有别的没归档条目 / 音乐曲目在用就不删、不标、说清是谁；
// - 标记以盘上实况为准：有一个码流没删掉就都不标；
// - 归档后重新导入、认领没有来源的旧行都不清标记；码流回来才清；
// - 归档后特典仍是特典；
// - 普通视频归档时，同目录的 CD 音频、cue、扫图不删；
// - 音乐库把码流 / 视频文件 / 视频库的一集绑成 MV 时也不删，确认前就看得到；
// - 盘外的特典视频不会被顺带删掉；
// - 真正删之前再核一次引用：等挂钩期间新出现的引用照样挡住。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/music/metadata/music_video_match.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc_extras.dart';
import 'package:fushi_engine/media/video/bluray/bluray_library_title.dart';
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/video_archive.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_local_files.dart';
import 'package:fushi_engine/media/video/video_originals.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'bluray/bluray_episode_fixture.dart';

void main() {
  late FushiDatabase db;
  late Directory temp;
  late String release;
  late String disc;

  File touch(String path) => File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(List<int>.filled(16, 7));

  Set<String> filesUnder(String root) => <String>{
    for (final FileSystemEntity e in Directory(root).listSync(recursive: true))
      p.relative(e.path, from: root).replaceAll(r'\', '/'),
  };

  Future<void> import() => DiscLibraryImporter(db).importBlurayDiscs(
    <String>[disc],
    sourceId: null,
    restoreDissolvedGroups: false,
  );

  /// 一条正片（00001）+ 一条短特典（00002）的盘，盘外有 CD / cue / 扫图 / sup。
  void writeDisc() {
    writeFixturePlaylist(disc, '00001', <(String, int)>[('00011', 6000)]);
    writeFixturePlaylist(disc, '00002', <(String, int)>[('00012', 300)]);
    touch(p.join(disc, 'BDMV', 'STREAM', 'SSIF', '00011.ssif'));
  }

  String member(String id) => p.join(disc, 'BDMV', 'PLAYLIST', '$id.mpls');

  Future<VideoBookRow> rowAt(String path) async =>
      (await VideoBookRepository(db).findByVideoPath(path))!;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = await Directory.systemTemp.createTemp('fushi-disc-archive-');
    enginePaths = FixedEnginePaths(documents: temp, support: temp, temp: temp);
    release = p.join(temp.path, 'lib', 'Movie');
    disc = p.join(release, 'BD');
    writeDisc();
    touch(p.join(disc, 'BDMV', 'index.bdmv'));
    touch(p.join(disc, 'BDMV', 'PLAYLIST', 'poster.jpg'));
    touch(p.join(disc, 'BDMV', 'META', 'DL', 'cover.jpg'));
    for (final String name in <String>[
      'CD/01.flac',
      'CD/disc.cue',
      'Scans/01.png',
      'subs/movie.sup',
    ]) {
      touch(p.join(release, name));
    }
    await import();
    expect(await db.allVideoBooks(), hasLength(2));
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  Future<List<String>> allUids() async => <String>[
    for (final VideoBookRow r in await db.allVideoBooks()) r.bookUid,
  ];

  test('整张盘归档：只删码流（含只读的），其余一个不少，STREAM 目录留着', () async {
    final Set<String> before = filesUnder(release);
    if (Platform.isWindows) {
      await Process.run('attrib', <String>[
        '+R',
        p.join(disc, 'BDMV', 'STREAM', '00011.m2ts'),
      ]);
    }
    List<String> candidates = const <String>[];
    final List<String> uids = await allUids();
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: uids,
      localFileHooks: LocalVideoFileDeleteHooks(
        beforeDelete: (List<String> c) async => candidates = c,
      ),
    );
    expect(result.archived.toSet(), uids.toSet());
    expect(result.localFiles.failures, isEmpty);
    expect(candidates, hasLength(3));
    expect(before.difference(filesUnder(release)), <String>{
      'BD/BDMV/STREAM/00011.m2ts',
      'BD/BDMV/STREAM/00012.m2ts',
      'BD/BDMV/STREAM/SSIF/00011.ssif',
    });
    expect(await db.videoBooksArchivedAt(uids), hasLength(2));
  });

  test('「删除条目 + 删文件」对原盘仍然没有可删的文件；归档可用', () async {
    final VideoBookRow main = await rowAt(member('00001'));
    expect(videoBookHasLocalFiles(main), isFalse);
    expect(videoBookArchivable(main), isTrue);
  });

  test('只给盘上一部分条目：什么都不删、不标，说清还有谁；plan 把同盘的补齐', () async {
    final VideoBookRow main = await rowAt(member('00001'));
    final VideoBookRow extra = await rowAt(member('00002'));
    final Set<String> before = filesUnder(release);
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>[main.bookUid],
    );
    expect(result.archived, isEmpty);
    expect(result.inUse.keys, <String>[main.bookUid]);
    expect(result.inUse[main.bookUid]!.otherEntries, <String>[extra.bookUid]);
    expect(filesUnder(release), before);
    expect(await db.videoBooksArchivedAt(await allUids()), isEmpty);

    final VideoArchivePlan plan = await planVideoArchive(
      database: db,
      bookUids: <String>[main.bookUid],
    );
    expect(plan.bookUids.toSet(), <String>{main.bookUid, extra.bookUid});
    expect(plan.sameDisc.single.bookUid, extra.bookUid);
    expect((plan.hasDiscs, plan.hasFiles), (true, false));

    // 同盘的另一条早就归档了：不再挡着。
    await db.markVideoBooksArchived(<String>[extra.bookUid], 1);
    expect(
      (await archiveVideoBooks(
        database: db,
        bookUids: <String>[main.bookUid],
      )).archived,
      <String>[main.bookUid],
    );
  });

  test('修前逐个入库的码流文件行也算在用这张盘；它自己也删不掉标题还要用的码流', () async {
    final String stream = p.join(disc, 'BDMV', 'STREAM', '00011.m2ts');
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/00011',
        title: '00011',
        videoPath: rootRegistry.toStored(stream),
      ),
    );
    final List<String> titles = <String>[
      (await rowAt(member('00001'))).bookUid,
      (await rowAt(member('00002'))).bookUid,
    ];
    final VideoArchiveResult blocked = await archiveVideoBooks(
      database: db,
      bookUids: titles,
    );
    expect(blocked.inUse.keys.toSet(), titles.toSet());
    final VideoArchiveResult loose = await archiveVideoBooks(
      database: db,
      bookUids: <String>['video/00011'],
    );
    expect(loose.filesRemain, <String>['video/00011']);
    expect(File(stream).existsSync(), isTrue);

    // 与标题一起归档：带只读属性的码流照样删得掉。
    if (Platform.isWindows) {
      await Process.run('attrib', <String>['+R', stream]);
    }
    expect(
      (await archiveVideoBooks(
        database: db,
        bookUids: <String>[...titles, 'video/00011'],
      )).archived,
      hasLength(3),
    );
  });

  test('音乐库从这张盘导过曲目：不删、不标', () async {
    await db
        .into(db.musicTracks)
        .insert(
          MusicTracksCompanion.insert(
            trackUid: 'track/1',
            path: rootRegistry.toStored(member('00001')),
            title: '01',
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        );
    final List<String> uids = await allUids();
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: uids,
    );
    expect(result.archived, isEmpty);
    expect(result.inUse.keys.toSet(), uids.toSet());
    expect(result.inUse.values.first.musicTracks, 1);
    expect(
      File(p.join(disc, 'BDMV', 'STREAM', '00011.m2ts')).existsSync(),
      isTrue,
    );
  });

  test('有码流没删掉：整张盘都不标，再归档一次补完', () async {
    final RandomAccessFile holder = File(
      p.join(disc, 'BDMV', 'STREAM', '00012.m2ts'),
    ).openSync();
    final List<String> uids = await allUids();
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: uids,
    );
    holder.closeSync();
    expect(result.archived, isEmpty);
    expect(result.filesRemain.toSet(), uids.toSet());
    expect(result.localFiles.failures, hasLength(1));
    expect(
      (await archiveVideoBooks(database: db, bookUids: uids)).archived.toSet(),
      uids.toSet(),
    );
  }, skip: Platform.isWindows ? false : '打开着的文件删不掉是 Windows 的行为');

  test('重新导入 / 认领旧行不清标记（STREAM 目录没了也一样）；码流回来才清', () async {
    final List<String> uids = await allUids();
    final int members = (await db.getAllCollectionItems()).length;
    await archiveVideoBooks(database: db, bookUids: uids);

    await import();
    await ensureBlurayDiscTitlesInLibrary(
      db,
      discRoot: disc,
      playlistPaths: <String>[member('00001'), member('00002')],
    );
    expect(await db.videoBooksArchivedAt(uids), hasLength(2));
    // 用户顺手删了空的 STREAM：盘又「读得出」标题了，但没有码流，仍是归档。
    Directory(p.join(disc, 'BDMV', 'STREAM')).deleteSync(recursive: true);
    await import();
    expect(await db.videoBooksArchivedAt(uids), hasLength(2));
    expect(await allUids(), hasLength(2));
    expect((await db.getAllCollectionItems()).length, members);

    writeDisc();
    await import();
    expect(await db.videoBooksArchivedAt(uids), isEmpty);
    expect(await allUids(), hasLength(2));
  });

  test('归档后特典仍是特典（不各自变成一部作品去识别）', () async {
    final Map<String, String> before = await discMemberExtras(<String>[
      member('00001'),
      member('00002'),
    ]);
    expect(before, <String, String>{
      normalizeVideoPath(member('00002')): member('00001'),
    });
    await archiveVideoBooks(database: db, bookUids: await allUids());
    expect(
      await discMemberExtras(<String>[member('00001'), member('00002')]),
      before,
    );
  });

  test('videoBookFilesOnDisk：原盘看码流在不在，不看 .mpls', () async {
    final VideoBookRow main = await rowAt(member('00001'));
    expect(await videoBookFilesOnDisk(main), isTrue);
    await archiveVideoBooks(database: db, bookUids: await allUids());
    expect(File(member('00001')).existsSync(), isTrue);
    expect(await videoBookFilesOnDisk(main), isFalse);
  });

  test('普通视频归档：同目录 / 同套装的 CD 音频、cue、扫图不删', () async {
    final String set = p.join(temp.path, 'lib', 'Set');
    final String video = touch(p.join(set, 'Show.mkv')).path;
    for (final String name in <String>[
      'Show.flac',
      'Show.cue',
      'Show.log',
      'Show.jpg',
      'CD/01.flac',
      'CD/Show.cue',
      'Scans/01.png',
    ]) {
      touch(p.join(set, name));
    }
    final String uid =
        (await VideoLibraryIntake(db).admitLocalFiles(<LocalVideoFileAdmission>[
          LocalVideoFileAdmission(
            path: video,
            prepare: videoRowDraft(const VideoRowDraft(title: 'Show')),
          ),
        ])).single.admittedOrThrow.bookUid;
    final Set<String> before = filesUnder(set);
    expect(
      (await archiveVideoBooks(database: db, bookUids: <String>[uid])).archived,
      <String>[uid],
    );
    expect(before.difference(filesUnder(set)), <String>{'Show.mkv'});
  });

  test('盘与普通视频同一行（播放列表混着）：盘在用时这一行整个不动', () async {
    final String video = touch(p.join(temp.path, 'lib', 'x.mkv')).path;
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/mixed',
        title: 'mixed',
        videoPath: rootRegistry.toStored(video),
        playlistJson: Value<List<StoredPlaylistEntry>?>(<StoredPlaylistEntry>[
          StoredPlaylistEntry(title: '1', path: rootRegistry.toStored(video)),
          StoredPlaylistEntry(
            title: '2',
            path: rootRegistry.toStored(member('00001')),
          ),
        ]),
      ),
    );
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>['video/mixed'],
    );
    expect(result.inUse.keys, <String>['video/mixed']);
    expect(File(video).existsSync(), isTrue);
  });

  String stream(String id) => p.join(disc, 'BDMV', 'STREAM', '$id.m2ts');

  Future<void> addTrack(String uid, {int? hiddenAt}) async {
    await db
        .into(db.musicTracks)
        .insert(
          MusicTracksCompanion.insert(
            trackUid: uid,
            path: rootRegistry.toStored(p.join(release, 'CD', '$uid.flac')),
            title: uid,
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
            hiddenAt: Value<int?>(hiddenAt),
            deletedAt: Value<int?>(hiddenAt),
          ),
        );
  }

  Future<void> bindMv(String track, String kind, String ref) =>
      db.upsertMusicVideo(
        MusicVideosCompanion.insert(
          trackUid: track,
          kind: kind,
          ref: ref,
          updatedAt: 1,
        ),
      );

  Future<String> addVideo(String path) async {
    touch(path);
    return (await VideoLibraryIntake(db).admitLocalFiles(
      <LocalVideoFileAdmission>[
        LocalVideoFileAdmission(
          path: path,
          prepare: videoRowDraft(
            VideoRowDraft(title: p.basenameWithoutExtension(path)),
          ),
        ),
      ],
    )).single.admittedOrThrow.bookUid;
  }

  group('音乐库的 MV 在用', () {
    test('盘里的码流绑成了某首歌的 MV：整张盘不删、不标，确认前就看得到；移除那首歌后可归档', () async {
      await addTrack('t1');
      await bindMv('t1', MusicVideoKind.local, stream('00012'));
      final List<String> uids = await allUids();
      final Set<String> before = filesUnder(release);

      final VideoArchivePlan plan = await planVideoArchive(
        database: db,
        bookUids: uids,
      );
      expect(
        plan.musicInUse.map((VideoBookRow r) => r.bookUid).toSet(),
        uids.toSet(),
      );
      expect((plan.hasDiscs, plan.hasFiles), (false, false));

      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: uids,
      );
      expect(result.archived, isEmpty);
      expect(result.inUse.keys.toSet(), uids.toSet());
      expect(result.inUse.values.first.musicTracks, 1);
      expect(filesUnder(release), before);
      expect(await db.videoBooksArchivedAt(uids), isEmpty);

      // 用户把这首歌从音乐库移除了：不再挡着。
      await (db.update(db.musicTracks)).write(
        const MusicTracksCompanion(
          hiddenAt: Value<int?>(2),
          deletedAt: Value<int?>(2),
        ),
      );
      expect(
        (await archiveVideoBooks(
          database: db,
          bookUids: uids,
        )).archived.toSet(),
        uids.toSet(),
      );
    });

    test('库里存成逻辑路径文本的绑定同样认得', () async {
      await addTrack('t1');
      await bindMv(
        't1',
        MusicVideoKind.local,
        rootRegistry.toStored(stream('00011')).encode(),
      );
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: await allUids(),
      );
      expect(result.archived, isEmpty);
      expect(File(stream('00011')).existsSync(), isTrue);
    });

    test('普通视频文件 / 视频库的一集绑成 MV：那一行不删，别的照常归档', () async {
      final String file = p.join(temp.path, 'lib', 'mv.mkv');
      final String episode = p.join(temp.path, 'lib', 'op.mkv');
      final String free = p.join(temp.path, 'lib', 'free.mkv');
      final String fileUid = await addVideo(file);
      final String episodeUid = await addVideo(episode);
      final String freeUid = await addVideo(free);
      await addTrack('t1');
      await addTrack('t2');
      await bindMv('t1', MusicVideoKind.local, file);
      await bindMv(
        't2',
        MusicVideoKind.animeEpisode,
        animeEpisodeMusicVideoRef(episodeUid, 0),
      );
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: <String>[fileUid, episodeUid, freeUid],
      );
      expect(result.archived, <String>[freeUid]);
      expect(result.inUse.keys.toSet(), <String>{fileUid, episodeUid});
      expect(File(file).existsSync(), isTrue);
      expect(File(episode).existsSync(), isTrue);
      expect(File(free).existsSync(), isFalse);
    });
  });

  test('盘外的特典视频：不进归档计划、不删；自己选上时计划如实报有普通文件', () async {
    final VideoBookRow main = await rowAt(member('00001'));
    final VideoBookRow onDisc = await rowAt(member('00002'));
    final String extraPath = p.join(release, 'Extras', 'NCOP.mkv');
    final String extraUid = await addVideo(extraPath);
    final int workId = await db
        .into(db.videoMetadataWorks)
        .insert(
          VideoMetadataWorksCompanion.insert(
            bookUid: Value<String?>(main.bookUid),
            mediaType: 'movie',
            title: 'Movie',
            updatedAt: 1,
          ),
        );
    await db
        .into(db.videoMetadataExtras)
        .insert(
          VideoMetadataExtrasCompanion.insert(
            extraKey: 'local:ncop',
            workId: workId,
            bookUid: Value<String?>(extraUid),
            kind: 'extra',
            sourceKind: 'local',
            title: 'NCOP',
            updatedAt: 1,
          ),
        );
    final VideoArchivePlan plan = await planVideoArchive(
      database: db,
      bookUids: <String>[main.bookUid],
    );
    expect(plan.bookUids.toSet(), <String>{main.bookUid, onDisc.bookUid});
    expect((plan.hasDiscs, plan.hasFiles), (true, false));

    final VideoArchivePlan both = await planVideoArchive(
      database: db,
      bookUids: <String>[main.bookUid, extraUid],
    );
    expect((both.hasDiscs, both.hasFiles), (true, true));

    await archiveVideoBooks(database: db, bookUids: plan.bookUids);
    expect(File(stream('00011')).existsSync(), isFalse);
    expect(File(extraPath).existsSync(), isTrue);
    expect(await db.videoBooksArchivedAt(<String>[extraUid]), isEmpty);
  });

  group('删之前再核一次引用', () {
    test('等挂钩期间音乐库绑上了 MV：一个文件都不删、不标，报谁在用', () async {
      final String video = p.join(temp.path, 'lib', 'x.mkv');
      final String videoUid = await addVideo(video);
      final List<String> uids = await allUids();
      final Set<String> before = filesUnder(temp.path);
      await addTrack('t1');
      await addTrack('t2');
      LocalFileDeleteReport? after;
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: uids,
        localFileHooks: LocalVideoFileDeleteHooks(
          beforeDelete: (_) async {
            await bindMv('t1', MusicVideoKind.local, stream('00011'));
            await bindMv('t2', MusicVideoKind.local, video);
          },
          afterDelete: (LocalFileDeleteReport r) async => after = r,
        ),
      );
      expect(result.archived, isEmpty);
      expect(result.inUse.keys.toSet(), <String>{...uids, videoUid});
      expect(after!.removed, isEmpty);
      expect(filesUnder(temp.path), before);
      expect(await db.videoBooksArchivedAt(uids), isEmpty);
    });

    test('等挂钩期间又入库了用同一张盘 / 同一个文件的条目：不删', () async {
      final String video = p.join(temp.path, 'lib', 'x.mkv');
      final String videoUid = await addVideo(video);
      final List<String> uids = await allUids();
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: uids,
        localFileHooks: LocalVideoFileDeleteHooks(
          beforeDelete: (_) async {
            for (final (String uid, String path) in <(String, String)>[
              ('video/late-disc', member('00001')),
              ('video/late-file', video),
            ]) {
              await db.upsertVideoBook(
                VideoBooksCompanion.insert(
                  bookUid: uid,
                  title: uid,
                  videoPath: rootRegistry.toStored(path),
                ),
              );
            }
          },
        ),
      );
      expect(result.archived, isEmpty);
      expect(result.filesRemain, <String>[videoUid]);
      expect(result.inUse, hasLength(2));
      expect(File(stream('00011')).existsSync(), isTrue);
      expect(File(video).existsSync(), isTrue);
    });

    test('等挂钩期间才冒出来的码流没通知过引用方：不删，这张盘不标', () async {
      final List<String> uids = await allUids();
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: uids,
        localFileHooks: LocalVideoFileDeleteHooks(
          beforeDelete: (_) async => touch(stream('00099')),
        ),
      );
      expect(result.filesRemain.toSet(), uids.toSet());
      expect(File(stream('00099')).existsSync(), isTrue);
    });
  });

  group('BUG-6384：同一张盘经两条别名路径入库', () {
    test('符号链接目录指向同一张盘：plan 补齐另一套，单归档一套不删码流，音乐 MV 别名同样挡住', () async {
      final String aliasRoot = p.join(temp.path, 'alias');
      Directory(aliasRoot).createSync(recursive: true);
      final String aliasDisc = p.join(aliasRoot, 'BD');
      Link(aliasDisc).createSync(disc);
      final String aliasMember1 = p.join(
        aliasDisc,
        'BDMV',
        'PLAYLIST',
        '00001.mpls',
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/alias-00001',
          title: 'Alias 00001',
          videoPath: rootRegistry.toStored(aliasMember1),
        ),
      );
      final List<String> realUids = <String>[
        (await rowAt(member('00001'))).bookUid,
        (await rowAt(member('00002'))).bookUid,
      ];
      final Set<String> before = filesUnder(release);

      final VideoArchivePlan plan = await planVideoArchive(
        database: db,
        bookUids: realUids,
      );
      expect(plan.sameDisc.map((VideoBookRow r) => r.bookUid), <String>[
        'video/alias-00001',
      ]);

      final VideoArchiveResult blocked = await archiveVideoBooks(
        database: db,
        bookUids: realUids,
      );
      expect(blocked.archived, isEmpty);
      expect(blocked.inUse.keys.toSet(), realUids.toSet());
      expect(blocked.inUse[realUids.first]!.otherEntries, <String>[
        'video/alias-00001',
      ]);
      expect(filesUnder(release), before);
      expect(await db.videoBooksArchivedAt(realUids), isEmpty);

      // 音乐 MV 绑了别名路径里的码流：三套一起归档也要挡住。
      await addTrack('t-alias');
      await bindMv(
        't-alias',
        MusicVideoKind.local,
        p.join(aliasDisc, 'BDMV', 'STREAM', '00011.m2ts'),
      );
      final VideoArchiveResult mvBlocked = await archiveVideoBooks(
        database: db,
        bookUids: <String>[...realUids, 'video/alias-00001'],
      );
      expect(mvBlocked.archived, isEmpty);
      expect(mvBlocked.inUse.values.first.musicTracks, 1);
      expect(File(stream('00011')).existsSync(), isTrue);
    });

    test('断链原盘路径无法解析：不删不标，记进 filesRemain', () async {
      final String brokenDisc = p.join(temp.path, 'broken_disc');
      Link(brokenDisc).createSync(p.join(temp.path, 'missing_disc_target'));
      final String brokenMember = p.join(
        brokenDisc,
        'BDMV',
        'PLAYLIST',
        '00001.mpls',
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/broken-disc',
          title: 'Broken Disc',
          videoPath: rootRegistry.toStored(brokenMember),
        ),
      );
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: <String>['video/broken-disc'],
      );
      expect(result.archived, isEmpty);
      expect(result.filesRemain, <String>['video/broken-disc']);
      expect(
        await db.videoBooksArchivedAt(<String>['video/broken-disc']),
        isEmpty,
      );
    });
  });

  group('在库引用的盘断开、真实位置解析不了', () {
    late String mount;

    setUp(() {
      final String drive = p.join(temp.path, 'drive-target');
      mount = p.join(temp.path, 'Z');
      Directory(drive).createSync();
      Link(mount).createSync(drive);
      Directory(drive).deleteSync();
    });

    Future<void> insertDiscTitle(String uid, String discRoot) =>
        db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: uid,
            videoPath: rootRegistry.toStored(
              p.join(discRoot, 'BDMV', 'PLAYLIST', '00001.mpls'),
            ),
          ),
        );

    test('盘根目录名与类型相同：按还在用处理，说清是谁；不把它拉进归档计划', () async {
      await insertDiscTitle('video/z-bd', p.join(mount, 'Movie', 'BD'));
      final List<String> uids = <String>[
        (await rowAt(member('00001'))).bookUid,
        (await rowAt(member('00002'))).bookUid,
      ];
      final Set<String> before = filesUnder(release);
      final VideoArchivePlan plan = await planVideoArchive(
        database: db,
        bookUids: uids,
      );
      expect(plan.sameDisc, isEmpty);
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: uids,
      );
      expect(result.archived, isEmpty);
      expect(result.inUse[uids.first]!.otherEntries, <String>['video/z-bd']);
      expect(filesUnder(release), before);
    });

    test('盘名对不上、或只是盘里的码流同名：不挡', () async {
      await insertDiscTitle('video/z-other', p.join(mount, 'Movie', 'Disc2'));
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/z-stream',
          title: 'stream',
          videoPath: rootRegistry.toStored(
            p.join(mount, 'Disc3', 'BDMV', 'STREAM', '00011.m2ts'),
          ),
        ),
      );
      final List<String> uids = <String>[
        (await rowAt(member('00001'))).bookUid,
        (await rowAt(member('00002'))).bookUid,
      ];
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: uids,
      );
      expect(result.archived.toSet(), uids.toSet());
      expect(File(stream('00011')).existsSync(), isFalse);
    });

    test('音乐库的 MV：断开的盘名 / 文件名对得上就挡，对不上不挡', () async {
      final List<String> discUids = await allUids();
      final String movie = p.join(temp.path, 'lib', 'mv.mkv');
      final String movieUid = await addVideo(movie);
      await addTrack('t-disc');
      await addTrack('t-file');
      await addTrack('t-none');
      await bindMv(
        't-disc',
        MusicVideoKind.local,
        p.join(mount, 'BD', 'BDMV', 'STREAM', '00011.m2ts'),
      );
      await bindMv(
        't-file',
        MusicVideoKind.local,
        p.join(mount, 'clips', 'MV.mkv'),
      );
      await bindMv(
        't-none',
        MusicVideoKind.local,
        p.join(mount, 'clips', 'unrelated.mkv'),
      );
      final String free = p.join(temp.path, 'lib', 'free.mkv');
      final String freeUid = await addVideo(free);
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: <String>[...discUids, movieUid, freeUid],
      );
      expect(result.archived, <String>[freeUid]);
      expect(result.inUse.keys.toSet(), <String>{...discUids, movieUid});
      expect(File(stream('00011')).existsSync(), isTrue);
      expect(File(movie).existsSync(), isTrue);
    });
  });
}
