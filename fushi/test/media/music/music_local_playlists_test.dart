import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/music_library_scanner.dart';
import 'package:fushi/src/media/music/music_local_playlists.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:path/path.dart' as p;

final p.Context _posix = p.Context(style: p.Style.posix);

MusicTrackRow _row(String uid, String path, {int? cueStartMs}) => MusicTrackRow(
  trackUid: uid,
  path: rootRegistry.toStored(path),
  title: uid,
  cueStartMs: cueStartMs,
  isLossless: false,
  fileMtimeAt: 1,
  fileSize: 1,
  hasEmbeddedCover: false,
  addedAt: 1,
);

MusicTracksCompanion _insert(String uid, String path) =>
    MusicTracksCompanion.insert(
      trackUid: uid,
      path: rootRegistry.toStored(path),
      title: 'title-$uid',
      durationMs: const Value<int?>(1000),
      fileMtimeAt: 1,
      fileSize: 1,
      addedAt: 1,
    );

/// 只回预设批次的扫描替身（播放列表记录由它直接给出，不经原生库）。
Stream<MusicScanBatch> Function(
  String root, {
  bool recursive,
  Map<String, ({int mtimeMs, int size})> known,
})
_scripted(List<MusicScanRecord> records) =>
    (
      String root, {
      bool recursive = true,
      Map<String, ({int mtimeMs, int size})> known =
          const <String, ({int mtimeMs, int size})>{},
    }) => Stream<MusicScanBatch>.value(
      MusicScanBatch(done: true, records: records),
    );

void main() {
  group('matchMusicPlaylistEntries', () {
    final List<MusicTrackRow> library = <MusicTrackRow>[
      _row('a', '/music/Artist/Album/01 A.flac'),
      _row('b', '/music/Artist/Album/02 B.mp3'),
      _row('cue2', '/music/Live/live.flac', cueStartMs: 60000),
      _row('cue1', '/music/Live/live.flac', cueStartMs: 0),
      _row('x1', '/music/One/intro.mp3'),
      _row('x2', '/music/Two/intro.mp3'),
    ];

    test('精确路径按列表顺序对上，可重复；网络地址与对不上的条目丢掉', () {
      expect(
        matchMusicPlaylistEntries(
          <String>[
            '/music/Artist/Album/02 B.mp3',
            'https://example.com/s.mp3',
            '/music/Artist/Album/01 A.flac',
            '/nowhere/z.mp3',
            '/music/Artist/Album/02 B.mp3',
          ],
          library,
          context: _posix,
        ),
        <String>['b', 'a', 'b'],
      );
    });

    test('CUE 整轨文件展开成全部虚拟曲目（按起点排）', () {
      expect(
        matchMusicPlaylistEntries(
          <String>['/music/Live/live.flac'],
          library,
          context: _posix,
        ),
        <String>['cue1', 'cue2'],
      );
    });

    test('别的机器写的绝对路径按尾段对上；尾段有歧义的不猜', () {
      expect(
        matchMusicPlaylistEntries(
          <String>[
            r'C:\Users\someone\Music\Artist\Album\01 A.flac',
            '/old/disk/intro.mp3',
            '/old/disk/Two/intro.mp3',
          ],
          library,
          context: _posix,
        ),
        <String>['a', 'x2'],
      );
    });
  });

  test('导入歌单 uid 由文件路径派生，同一文件同一 uid', () {
    final String a = importedMusicPlaylistUid('/m/l.m3u8', context: _posix);
    expect(a, startsWith('pl-file-'));
    expect(importedMusicPlaylistUid('/m/./l.m3u8', context: _posix), a);
    expect(
      importedMusicPlaylistUid('/m/other.m3u8', context: _posix),
      isNot(a),
    );
  });

  test('导入歌单 uid 按 UTF-8 字节派生：非 ASCII 文件名不与低字节相同的名字撞', () {
    // U+3042「あ」的 UTF-16 低字节是 0x42 =「B」：按 codeUnits 喂 sha1 会被截成同一串字节，
    // 两个不同的列表文件派生出同一个 uid，后一个永远被当成「导入过」。
    expect(
      importedMusicPlaylistUid('/m/あ.m3u8', context: _posix),
      isNot(importedMusicPlaylistUid('/m/B.m3u8', context: _posix)),
    );
  });

  test('远程来源（sftp:// 等命名空间）的列表条目按完整路径对上曲库', () {
    final List<MusicTrackRow> remote = <MusicTrackRow>[
      _row('r1', 'sftp://nas/music/Album/01.flac'),
      _row('r2', 'https://dav.example.com/music/Album/02.flac'),
    ];
    final MusicPlaylistFile resolved = resolveRemoteMusicPlaylistEntries(
      'sftp://nas/music/Lists/a.m3u8',
      const MusicPlaylistFile(
        name: null,
        entries: <String>['../Album/01.flac'],
      ),
    );
    expect(
      matchMusicPlaylistEntries(
        <String>[
          ...resolved.entries,
          'https://dav.example.com/music/Album/02.flac',
          // 曲库里没有的网络地址：不按尾段去猜本地 / 远程曲目。
          'https://example.com/Album/01.flac',
        ],
        remote,
        context: _posix,
      ),
      <String>['r1', 'r2'],
    );
  });

  test('列表显示名：#PLAYLIST 优先，否则文件名', () {
    expect(
      musicPlaylistFileTitle(
        '/m/Road Trip.m3u8',
        const MusicPlaylistFile(name: null, entries: <String>[]),
        context: _posix,
      ),
      'Road Trip',
    );
    expect(
      musicPlaylistFileTitle(
        '/m/x.m3u',
        const MusicPlaylistFile(name: ' Mix ', entries: <String>[]),
        context: _posix,
      ),
      'Mix',
    );
  });

  test('远程列表：相对条目按 / 拼到列表目录，.. 不越过主机', () {
    final MusicPlaylistFile r = resolveRemoteMusicPlaylistEntries(
      'sftp://nas/music/Lists/a.m3u8',
      const MusicPlaylistFile(
        name: 'A',
        entries: <String>[
          '../Album/01.flac',
          r'sub\02.flac',
          '../../../../x.flac',
          'https://e.com/s.mp3',
        ],
      ),
    );
    expect(r.name, 'A');
    expect(r.entries, <String>[
      'sftp://nas/music/Album/01.flac',
      'sftp://nas/music/Lists/sub/02.flac',
      'sftp://nas/x.flac',
      'https://e.com/s.mp3',
    ]);
  });

  test('远程列表：绝对条目（/x、\\x、盘符）不拼到列表目录，按尾段对上远程曲目', () {
    final List<MusicTrackRow> remote = <MusicTrackRow>[
      _row('r1', 'sftp://nas/music/Album/01.flac'),
      _row('r2', 'sftp://nas/music/Album/02.flac'),
      _row('r3', 'sftp://nas/music/Album/03.flac'),
    ];
    const List<String> absolute = <String>[
      '/music/Album/01.flac',
      // Windows 上 Rust（无 baseDir）把 `/x` 换成 `\x` 交回。
      r'\music\Album\02.flac',
      // 别的 Windows 机器写的盘符绝对路径。
      r'D:\Music\Album\03.flac',
    ];
    final MusicPlaylistFile r = resolveRemoteMusicPlaylistEntries(
      'sftp://nas/music/Lists/a.m3u8',
      const MusicPlaylistFile(name: null, entries: absolute),
    );
    expect(r.entries, absolute);
    expect(
      matchMusicPlaylistEntries(r.entries, remote, context: _posix),
      <String>['r1', 'r2', 'r3'],
    );
  });

  test('导出 .m3u8：同根本地路径写相对，扩展信息写进 EXTINF', () {
    final String text = encodeMusicPlaylistM3u8(
      name: 'Mix\nTwo',
      items: const <MusicPlaylistExportItem>[
        MusicPlaylistExportItem(
          location: '/music/Album/01 A.flac',
          title: 'A',
          artist: 'Singer',
          durationMs: 61500,
        ),
        MusicPlaylistExportItem(location: '/srv/b.mp3'),
      ],
      relativeTo: '/music/Lists',
      context: _posix,
    );
    expect(
      text,
      '#EXTM3U\n#PLAYLIST:Mix Two\n'
      '#EXTINF:62,Singer - A\n../Album/01 A.flac\n'
      '#EXTINF:-1,\n../../srv/b.mp3\n',
    );
  });

  group('数据库', () {
    late FushiDatabase db;
    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<List<String>> trackUidsOf(String uid) async => <String>[
      for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
        uid,
      ))
        e.trackUid,
    ];

    Future<int> updatedAtOf(String uid) async =>
        (await db.getMusicPlaylist(uid))!.updatedAt;

    test('导入建歌单：uid 被占用（含软删墓碑）时不建；重排只动列出的条目', () async {
      expect(
        await db.createImportedMusicPlaylist(
          playlistUid: 'p',
          name: 'P',
          trackUids: <String>['a', 'b', 'c'],
          at: 1,
        ),
        isTrue,
      );
      expect(
        await db.createImportedMusicPlaylist(
          playlistUid: 'p',
          name: 'again',
          trackUids: const <String>[],
          at: 2,
        ),
        isFalse,
      );
      final List<MusicPlaylistEntryRow> entries = await db
          .listMusicPlaylistEntries('p');
      // 只列出部分条目：没列出的按原顺序排在后面；外来 id 忽略。
      await db.reorderMusicPlaylist('p', <int>[
        entries[2].id,
        999,
        entries[0].id,
      ], at: 5);
      expect(await trackUidsOf('p'), <String>['c', 'a', 'b']);
      expect(
        (await db.listMusicPlaylistEntries(
          'p',
        )).map((MusicPlaylistEntryRow e) => e.position),
        <int>[0, 1, 2],
      );
      expect(await updatedAtOf('p'), 5);

      await db.deleteMusicPlaylist('p', at: 7);
      expect(await db.listMusicPlaylists(), isEmpty);
      expect(await db.musicPlaylistUidTaken('p'), isTrue);
      expect(
        await db.createImportedMusicPlaylist(
          playlistUid: 'p',
          name: 'back',
          trackUids: <String>['a'],
          at: 8,
        ),
        isFalse,
      );
    });

    Future<void> insertTracks(List<String> uids) => db.batch((b) {
      b.insertAll(db.musicTracks, <MusicTracksCompanion>[
        for (final String u in uids) _insert(u, '/music/$u.flac'),
      ]);
    });

    const String listPath = '/music/list.m3u8';
    final String listUid = importedMusicPlaylistUid(listPath, context: _posix);
    const MusicPlaylistFile fileV1 = MusicPlaylistFile(
      name: 'List',
      entries: <String>['/music/b.flac', '/missing.flac', '/music/a.flac'],
    );
    const MusicPlaylistFile fileV2 = MusicPlaylistFile(
      name: 'List v2',
      entries: <String>['/music/c.flac', '/music/a.flac'],
    );

    Future<MusicPlaylistAutoImportOutcome> auto(
      MusicPlaylistFile file, {
      required int mtimeMs,
      required int sizeBytes,
      required int now,
      String path = listPath,
    }) async => (await autoImportMusicPlaylistFile(
      db,
      path: path,
      file: file,
      stamp: (mtimeMs: mtimeMs, sizeBytes: sizeBytes),
      now: now,
      context: _posix,
    )).outcome;

    Future<MusicPlaylistFileAutoImportAction> actionFor({
      required int mtimeMs,
      required int sizeBytes,
    }) => musicPlaylistFileAutoImportAction(
      db,
      listPath,
      stamp: (mtimeMs: mtimeMs, sizeBytes: sizeBytes),
      context: _posix,
    );

    test('自动导入：对上的曲目建歌单并记指纹；指纹没变不再动', () async {
      await insertTracks(<String>['a', 'b']);
      expect(
        await actionFor(mtimeMs: 1, sizeBytes: 10),
        MusicPlaylistFileAutoImportAction.create,
      );
      expect(
        await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 1),
        MusicPlaylistAutoImportOutcome.created,
      );
      expect(await trackUidsOf(listUid), <String>['b', 'a']);
      expect((await db.getMusicPlaylist(listUid))!.name, 'List');
      final MusicPlaylistFileImportRow record = (await db
          .getMusicPlaylistFileImport(listUid))!;
      expect((record.fileMtimeMs, record.fileSize), (1, 10));

      expect(
        await actionFor(mtimeMs: 1, sizeBytes: 10),
        MusicPlaylistFileAutoImportAction.skip,
      );
      expect(
        await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 2),
        MusicPlaylistAutoImportOutcome.skipped,
      );
      expect(await db.listMusicPlaylists(), hasLength(1));
    });

    test('自动导入：列表文件变了、歌单没被改过 → 按文件原地更新同一歌单', () async {
      await insertTracks(<String>['a', 'b', 'c']);
      await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 1);

      expect(
        await actionFor(mtimeMs: 2, sizeBytes: 12),
        MusicPlaylistFileAutoImportAction.update,
      );
      expect(
        await auto(fileV2, mtimeMs: 2, sizeBytes: 12, now: 5),
        MusicPlaylistAutoImportOutcome.updated,
      );
      final List<MusicPlaylistRow> lists = await db.listMusicPlaylists();
      expect(lists.single.playlistUid, listUid);
      expect(lists.single.name, 'List v2');
      expect(lists.single.updatedAt, 5);
      expect(await trackUidsOf(listUid), <String>['c', 'a']);
      final MusicPlaylistFileImportRow record = (await db
          .getMusicPlaylistFileImport(listUid))!;
      expect((record.fileMtimeMs, record.fileSize), (2, 12));

      // 更新后的版本就是新基线：文件再变、用户仍没动 → 继续跟随。
      expect(
        await auto(fileV1, mtimeMs: 3, sizeBytes: 10, now: 6),
        MusicPlaylistAutoImportOutcome.updated,
      );
      expect(await trackUidsOf(listUid), <String>['b', 'a']);
    });

    test('自动导入：用户在 App 里改过歌单（删条目 / 改名）→ 文件变了也不覆盖', () async {
      await insertTracks(<String>['a', 'b', 'c']);
      await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 1);
      final List<MusicPlaylistEntryRow> entries = await db
          .listMusicPlaylistEntries(listUid);
      await db.removeMusicPlaylistEntry(listUid, entries.first.id, at: 2);

      expect(
        await actionFor(mtimeMs: 2, sizeBytes: 12),
        MusicPlaylistFileAutoImportAction.skip,
      );
      expect(
        await auto(fileV2, mtimeMs: 2, sizeBytes: 12, now: 3),
        MusicPlaylistAutoImportOutcome.skipped,
      );
      expect(await trackUidsOf(listUid), <String>['a']);
      expect((await db.getMusicPlaylist(listUid))!.name, 'List');

      // 只改名也算用户改过。
      const String other = '/music/other.m3u8';
      final String otherUid = importedMusicPlaylistUid(other, context: _posix);
      await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 4, path: other);
      await db.renameMusicPlaylist(otherUid, 'Mine', at: 5);
      expect(
        await auto(fileV2, mtimeMs: 2, sizeBytes: 12, now: 6, path: other),
        MusicPlaylistAutoImportOutcome.skipped,
      );
      expect((await db.getMusicPlaylist(otherUid))!.name, 'Mine');
      expect(await trackUidsOf(otherUid), <String>['b', 'a']);
    });

    test('自动导入：用户删掉的歌单不复活（文件变了也不）；手动导入可另建一份', () async {
      await insertTracks(<String>['a', 'b', 'c']);
      await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 1);
      await db.deleteMusicPlaylist(listUid, at: 2);

      expect(
        await actionFor(mtimeMs: 2, sizeBytes: 12),
        MusicPlaylistFileAutoImportAction.skip,
      );
      expect(
        await auto(fileV2, mtimeMs: 2, sizeBytes: 12, now: 3),
        MusicPlaylistAutoImportOutcome.skipped,
      );
      expect(await db.listMusicPlaylists(), isEmpty);

      final r = await importMusicPlaylistFileManually(
        db,
        path: listPath,
        file: fileV2,
        now: 4,
        context: _posix,
      );
      expect(r.outcome, MusicPlaylistImportOutcome.imported);
      expect(r.playlistUid, isNot(listUid));
      expect(await trackUidsOf(r.playlistUid), <String>['c', 'a']);
    });

    test('自动导入：只 touch（内容没变）只刷新指纹，不动歌单', () async {
      await insertTracks(<String>['a', 'b']);
      await auto(fileV1, mtimeMs: 1, sizeBytes: 10, now: 1);
      expect(
        await auto(fileV1, mtimeMs: 9, sizeBytes: 10, now: 7),
        MusicPlaylistAutoImportOutcome.unchanged,
      );
      expect((await db.getMusicPlaylist(listUid))!.updatedAt, 1);
      expect((await db.getMusicPlaylistFileImport(listUid))!.fileMtimeMs, 9);
      expect(
        await actionFor(mtimeMs: 9, sizeBytes: 10),
        MusicPlaylistFileAutoImportAction.skip,
      );
    });

    test('自动导入：没有导入指纹的歌单（v185 前导入 / 手动导入）当用户的，不覆盖', () async {
      await insertTracks(<String>['a', 'b', 'c']);
      final r = await importMusicPlaylistFileManually(
        db,
        path: listPath,
        file: fileV1,
        now: 1,
        context: _posix,
      );
      expect(r.playlistUid, listUid);
      expect(await db.getMusicPlaylistFileImport(listUid), isNull);
      expect(
        await auto(fileV2, mtimeMs: 2, sizeBytes: 12, now: 2),
        MusicPlaylistAutoImportOutcome.skipped,
      );
      expect(await trackUidsOf(listUid), <String>['b', 'a']);

      final r2 = await importMusicPlaylistFileManually(
        db,
        path: listPath,
        file: fileV2,
        now: 3,
        context: _posix,
      );
      expect(r2.outcome, MusicPlaylistImportOutcome.alreadyImported);
    });

    test('自动导入：来源报不出指纹（-1）时按内容判，不当没变', () async {
      await insertTracks(<String>['a', 'b', 'c']);
      await auto(fileV1, mtimeMs: -1, sizeBytes: -1, now: 1);
      // 不全的指纹整份记成未知（file_size 列要求非负）。
      final MusicPlaylistFileImportRow record = (await db
          .getMusicPlaylistFileImport(listUid))!;
      expect((record.fileMtimeMs, record.fileSize), (-1, 0));
      expect(
        await auto(fileV1, mtimeMs: -1, sizeBytes: -1, now: 2),
        MusicPlaylistAutoImportOutcome.unchanged,
      );
      // 只报了修改时刻、没报大小：同样按内容判。
      expect(
        await auto(fileV1, mtimeMs: 4, sizeBytes: -1, now: 3),
        MusicPlaylistAutoImportOutcome.unchanged,
      );
      expect(
        await auto(fileV2, mtimeMs: -1, sizeBytes: -1, now: 4),
        MusicPlaylistAutoImportOutcome.updated,
      );
      expect(await trackUidsOf(listUid), <String>['c', 'a']);
    });

    test('自动导入：一条都没对上不建歌单，之后对得上时还能导入', () async {
      const MusicPlaylistFile file = MusicPlaylistFile(
        name: null,
        entries: <String>['/music/a.flac'],
      );
      expect(
        await auto(
          file,
          mtimeMs: 1,
          sizeBytes: 1,
          now: 1,
          path: '/music/l.m3u',
        ),
        MusicPlaylistAutoImportOutcome.noMatches,
      );
      final String uid = importedMusicPlaylistUid(
        '/music/l.m3u',
        context: _posix,
      );
      expect(await db.getMusicPlaylist(uid), isNull);
      expect(await db.getMusicPlaylistFileImport(uid), isNull);

      await db.into(db.musicTracks).insert(_insert('a', '/music/a.flac'));
      expect(
        await auto(
          file,
          mtimeMs: 1,
          sizeBytes: 1,
          now: 2,
          path: '/music/l.m3u',
        ),
        MusicPlaylistAutoImportOutcome.created,
      );
      expect((await db.getMusicPlaylist(uid))!.name, 'l');
    });

    test('扫描：本次见到的播放列表文件在曲目落库后导入，重扫不重复', () async {
      final List<MusicScanRecord> records = <MusicScanRecord>[
        MusicScannedTrack(
          path: '/m/a.flac',
          trackUid: 'ta',
          cueStartMs: null,
          cueEndMs: null,
          durationMs: 1000,
          codec: 'flac',
          sampleRate: 44100,
          bitDepth: 16,
          channels: 2,
          bitrateKbps: 900,
          isLossless: true,
          title: 'A',
          titleSort: null,
          artistCredit: 'X',
          albumTitle: null,
          albumTitleSort: null,
          albumArtist: null,
          albumUid: null,
          discNo: null,
          discTotal: null,
          trackNo: null,
          year: null,
          releaseDate: null,
          genre: null,
          catalogNo: null,
          rgTrackGain: null,
          rgTrackPeak: null,
          rgAlbumGain: null,
          rgAlbumPeak: null,
          mbRecordingId: null,
          mbWorkId: null,
          mbReleaseId: null,
          mbReleaseGroupId: null,
          fileMtimeMs: 1,
          fileSize: 1,
          hasEmbeddedCover: false,
          folderCoverPath: null,
          cueSheetPath: null,
          credits: const <MusicScanCredit>[],
        ),
        const MusicScanPlaylist(
          '/m/mix.m3u8',
          mtimeMs: 1,
          sizeBytes: 10,
          playlist: MusicPlaylistFile(
            name: 'Mix',
            entries: <String>['/m/a.flac', '/m/a.flac'],
          ),
        ),
      ];
      // 扫描收尾按来源对齐成员表（`SourceEntryStore.syncMembers` 推进来源行的
      // `last_scan_id`）：与生产一样，扫描只发生在已登记的来源上。
      await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          id: const Value<int>(1),
          label: 'Music',
          mediaKind: 'music',
          rootPath: '/m',
          createdAt: 1,
        ),
      );
      final MusicScanSummary s1 = await MusicLibraryScanner(
        db,
        scanner: _scripted(records),
        discRegistrar: (String root, {bool recursive = true}) async =>
            <String, String>{},
      ).scanSource(sourceId: 1, rootPath: '/m');
      expect(s1.importedPlaylistCount, 1);
      final List<MusicPlaylistRow> lists = await db.listMusicPlaylists();
      expect(lists.single.name, 'Mix');
      expect(await trackUidsOf(lists.single.playlistUid), <String>['ta', 'ta']);

      final MusicScanSummary s2 = await MusicLibraryScanner(
        db,
        scanner: _scripted(records),
        discRegistrar: (String root, {bool recursive = true}) async =>
            <String, String>{},
      ).scanSource(sourceId: 1, rootPath: '/m');
      expect(s2.importedPlaylistCount, 0);
      expect(s2.updatedPlaylistCount, 0);
      expect(await db.listMusicPlaylists(), hasLength(1));

      // 列表文件改了（指纹变了）、歌单没被用户动过：重扫按文件原地更新同一歌单。
      final List<MusicScanRecord> changed = <MusicScanRecord>[
        records.first,
        const MusicScanPlaylist(
          '/m/mix.m3u8',
          mtimeMs: 2,
          sizeBytes: 11,
          playlist: MusicPlaylistFile(
            name: 'Mix 2',
            entries: <String>['/m/a.flac'],
          ),
        ),
      ];
      final MusicScanSummary s3 = await MusicLibraryScanner(
        db,
        scanner: _scripted(changed),
        discRegistrar: (String root, {bool recursive = true}) async =>
            <String, String>{},
      ).scanSource(sourceId: 1, rootPath: '/m');
      expect(s3.importedPlaylistCount, 0);
      expect(s3.updatedPlaylistCount, 1);
      final List<MusicPlaylistRow> after = await db.listMusicPlaylists();
      expect(after.single.playlistUid, lists.single.playlistUid);
      expect(after.single.name, 'Mix 2');
      expect(await trackUidsOf(after.single.playlistUid), <String>['ta']);
    });
  });
}
