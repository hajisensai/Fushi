// 原盘归档（用户 2026-12-22：「原盘也能归档以腾空间，但 CD 音轨、扫图、字幕等一律不删」）。
//
// 钉子：
// - 只删码流（m2ts / ssif），盘内结构文件、STREAM 目录、盘外的 CD / cue / 扫图 / sup 都留着；
//   带只读属性的码流照样删得掉；
// - 以整张盘为单位：同盘还有别的没归档条目 / 音乐曲目在用就不删、不标、说清是谁；
// - 标记以盘上实况为准：有一个码流没删掉就都不标；
// - 归档后重新导入、认领没有来源的旧行都不清标记；码流回来才清；
// - 归档后特典仍是特典；
// - 普通视频归档时，同目录的 CD 音频、cue、扫图不删。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/bluray/bluray_disc_extras.dart';
import 'package:fushi_engine/media/video/bluray/bluray_library_title.dart';
import 'package:fushi_engine/media/video/disc/disc_library_import.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/video_archive.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_local_files.dart';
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
    expect(result.discsInUse.keys, <String>[main.bookUid]);
    expect(result.discsInUse[main.bookUid]!.otherEntries, <String>[
      extra.bookUid,
    ]);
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
    expect(blocked.discsInUse.keys.toSet(), titles.toSet());
    final VideoArchiveResult loose = await archiveVideoBooks(
      database: db,
      bookUids: <String>['video/00011'],
    );
    expect(loose.filesRemain, <String>['video/00011']);
    expect(File(stream).existsSync(), isTrue);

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
    expect(result.discsInUse.keys.toSet(), uids.toSet());
    expect(result.discsInUse.values.first.musicTracks, 1);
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
    expect(result.discsInUse.keys, <String>['video/mixed']);
    expect(File(video).existsSync(), isTrue);
  });
}
