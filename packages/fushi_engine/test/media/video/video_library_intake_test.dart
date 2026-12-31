// 架构重构 E4：视频入库单一入口 [VideoLibraryIntake] 的身份规则。
//
// 钉子：
// - 本地文件按路径认（同路径 / 同一批重复复用），认搬家（改指旧行、并掉修复前建出的
//   `X (2)`），新行按文件名派生 uid、撞了加后缀；
// - 外部 uid 身份：远端引用已在库原样复用，本地落点覆盖内容；
// - 明示导入（Fresh）每次都是新行；
// - 逐条作废：一条失败只作废这一条，好的边解析边按块落库；整批事务下整批回滚；
// - 复用行的来源归属按 [VideoSourceClaim]；
// - 拆集清单与重扫对账经同一入口。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/library_scan/playlist_scan.dart';
import 'package:fushi_engine/media/video/intake/video_storage_presence.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show PlaylistEntry;
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart'
    show syncVideoSourceMembers;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

LocalVideoFileAdmission _local(
  String path, {
  VideoIdentity identity = const VideoPathIdentity(),
  String? title,
}) => LocalVideoFileAdmission(
  path: path,
  identity: identity,
  prepare: videoRowDraft(
    VideoRowDraft(title: title ?? p.basenameWithoutExtension(path)),
  ),
);

/// 记下按路径等值查 `video_books` 的语句（`video_path IN (...)`，见
/// [FushiDatabase.videoBooksAtStoredPaths]）。
final class _PathLookupRecorder extends QueryInterceptor {
  static final RegExp _pathLookup = RegExp(
    r'"?video_path"?\s+IN\s*\(',
    caseSensitive: false,
  );

  /// 按路径查过的库内路径。
  final Set<Object?> lookedUp = <Object?>{};

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (_pathLookup.hasMatch(statement)) lookedUp.addAll(args);
    return super.runSelect(executor, statement, args);
  }
}

File _touch(String path) {
  final File f = File(path)..createSync(recursive: true);
  f.writeAsBytesSync(List<int>.filled(64, 7));
  return f;
}

void main() {
  late FushiDatabase db;
  late Directory temp;
  late VideoLibraryIntake intake;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = await Directory.systemTemp.createTemp('fushi-video-intake-');
    intake = VideoLibraryIntake(db);
  });

  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  test('本地文件按路径认：同路径复用、同一批重复复用、同名不同路径加后缀', () async {
    final String a = _touch(p.join(temp.path, 'A', '01.mkv')).path;
    final String b = _touch(p.join(temp.path, 'B', '01.mkv')).path;

    final List<VideoAdmissionOutcome> first = await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(a), _local(a), _local(b)],
    );
    final List<VideoAdmitted> ok = <VideoAdmitted>[
      for (final VideoAdmissionOutcome o in first) o.admittedOrThrow,
    ];
    expect(ok.map((VideoAdmitted o) => o.kind), <VideoAdmissionKind>[
      VideoAdmissionKind.created,
      VideoAdmissionKind.reused,
      VideoAdmissionKind.created,
    ]);
    expect(ok[0].bookUid, 'video/01');
    expect(ok[1].bookUid, 'video/01');
    expect(ok[2].bookUid, 'video/01 (2)');

    final VideoAdmitted again = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(a)],
    )).single.admittedOrThrow;
    expect(again.kind, VideoAdmissionKind.reused);
    expect(again.bookUid, 'video/01');
    expect((await db.allVideoBooks()).length, 2);
    // 新行在文件还在原处时就记了内容指纹（搬家判据要用）。
    expect((await db.allVideoContentFingerprints()).keys, contains('video/01'));
  });

  test('搬家：旧行文件不在、目录尾段连着对上 → 改指旧行，不另建 X (2)', () async {
    final String oldPath = _touch(
      p.join(temp.path, 'old', 'Show A', 'Season 1', 'ep01.mkv'),
    ).path;
    final VideoAdmitted created = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(oldPath)],
    )).single.admittedOrThrow;
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(created.bookUid), positionMs: 4200, at: 1);
    // 指纹记成别的内容 → 判不出；删掉它，退回目录链判据。
    await db.customStatement('DELETE FROM video_content_fingerprints');
    final String newPath = p.join(
      temp.path,
      'new',
      'Show A',
      'Season 1',
      'ep01.mkv',
    );
    Directory(p.dirname(newPath)).createSync(recursive: true);
    File(oldPath).renameSync(newPath);

    final VideoAdmitted moved = (await VideoLibraryIntake(db).admitLocalFiles(
      <LocalVideoFileAdmission>[_local(newPath)],
    )).single.admittedOrThrow;
    expect(moved.kind, VideoAdmissionKind.moved);
    expect(moved.bookUid, created.bookUid);
    final List<VideoBookRow> rows = await db.allVideoBooks();
    expect(rows, hasLength(1));
    expect(rootRegistry.resolveNullable(rows.single.videoPath), newPath);
    expect(rows.single.lastPositionMs, 4200);
  });

  test('删掉 A 剧再放进 B 剧的同名文件不算搬家（没有正证据）', () async {
    final String oldPath = _touch(
      p.join(temp.path, 'Show A', 'Season 1', '01.mkv'),
    ).path;
    await intake.admitLocalFiles(<LocalVideoFileAdmission>[_local(oldPath)]);
    await db.customStatement('DELETE FROM video_content_fingerprints');
    File(oldPath).deleteSync();
    final String other = _touch(
      p.join(temp.path, 'Show B', 'Season 1', '01.mkv'),
    ).path;

    final VideoAdmitted admitted =
        (await VideoLibraryIntake(db).admitLocalFiles(<LocalVideoFileAdmission>[
          _local(other),
        ])).single.admittedOrThrow;
    expect(admitted.kind, VideoAdmissionKind.created);
    expect(admitted.bookUid, 'video/01 (2)');
    expect(await db.allVideoBooks(), hasLength(2));
  });

  test('修复前建出的 X (2)：并进在世的那一行，旧行删掉、进度取较晚的', () async {
    final String oldPath = _touch(
      p.join(temp.path, 'old', 'Show A', 'Season 1', 'ep01.mkv'),
    ).path;
    final String newPath = _touch(
      p.join(temp.path, 'new', 'Show A', 'Season 1', 'ep01.mkv'),
    ).path;
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/ep01',
        title: 'ep01',
        videoPath: rootRegistry.toStored(oldPath),
      ),
    );
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/ep01 (2)',
        title: 'ep01',
        videoPath: rootRegistry.toStored(newPath),
      ),
    );
    final VideoProgressStore progress = VideoProgressStore.of(db);
    await progress.putPosition(
      const VideoProgressKey('video/ep01'),
      positionMs: 9000,
      at: 200,
    );
    await progress.putPosition(
      const VideoProgressKey('video/ep01 (2)'),
      positionMs: 10,
      at: 100,
    );
    File(oldPath).deleteSync();

    final VideoAdmitted admitted = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(newPath)],
    )).single.admittedOrThrow;
    expect(admitted.kind, VideoAdmissionKind.reused);
    expect(admitted.bookUid, 'video/ep01 (2)');
    final List<VideoBookRow> rows = await db.allVideoBooks();
    expect(rows.map((VideoBookRow r) => r.bookUid), <String>['video/ep01 (2)']);
    expect(rows.single.lastPositionMs, 9000);
  });

  test('外部 uid：远端引用已在库原样复用；本地落点覆盖内容', () async {
    final List<VideoAdmissionOutcome> created = await intake
        .admitRemoteReferences(<RemoteVideoReferenceAdmission>[
          RemoteVideoReferenceAdmission(
            path: 'media-server://s/1',
            identity: const VideoUidIdentity('ms/1'),
            prepare: videoRowDraft(const VideoRowDraft(title: 'Online')),
          ),
        ]);
    expect(created.single.admittedOrThrow.isNew, isTrue);

    final VideoAdmitted again =
        (await intake.admitRemoteReferences(<RemoteVideoReferenceAdmission>[
          RemoteVideoReferenceAdmission(
            path: 'media-server://s/1',
            identity: const VideoUidIdentity('ms/1'),
            prepare: videoRowDraft(const VideoRowDraft(title: 'Renamed')),
          ),
        ])).single.admittedOrThrow;
    expect(again.kind, VideoAdmissionKind.reused);
    expect((await db.getVideoBookByBookUid('ms/1'))!.title, 'Online');

    final String local = _touch(p.join(temp.path, 'dl', 'ep.mkv')).path;
    final VideoAdmitted replaced = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[
        _local(local, identity: const VideoUidIdentity('ms/1'), title: 'Local'),
      ],
    )).single.admittedOrThrow;
    expect(replaced.kind, VideoAdmissionKind.replaced);
    final VideoBookRow row = (await db.getVideoBookByBookUid('ms/1'))!;
    expect(rootRegistry.resolveNullable(row.videoPath), local);
    expect(row.title, 'Local');
    expect(await db.allVideoBooks(), hasLength(1));
  });

  test('Fresh：同一文件明示导入两次是两行', () async {
    final String a = _touch(p.join(temp.path, 'x.mkv')).path;
    final List<String> uids = <String>[];
    for (int i = 0; i < 2; i++) {
      uids.add(
        (await intake.admitLocalFiles(<LocalVideoFileAdmission>[
          _local(a, identity: const FreshVideoIdentity()),
        ])).single.admittedOrThrow.bookUid,
      );
    }
    expect(uids, <String>['video/x', 'video/x (2)']);
  });

  test('逐条事务：一条失败只作废这一条；整批事务：整批回滚并抛出', () async {
    final String a = _touch(p.join(temp.path, 'a.mkv')).path;
    final String b = _touch(p.join(temp.path, 'b.mkv')).path;
    LocalVideoFileAdmission failing(String path) => LocalVideoFileAdmission(
      path: path,
      prepare: (String uid, VideoBookRow? existing) async =>
          throw const FormatException('bad subtitle'),
    );

    final List<VideoAdmissionOutcome> outcomes = await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[failing(a), _local(b)],
    );
    expect(outcomes[0], isA<VideoAdmissionFailed>());
    expect(outcomes[1].admittedOrThrow.isNew, isTrue);
    expect(() => outcomes[0].admittedOrThrow, throwsFormatException);

    final String c = _touch(p.join(temp.path, 'c.mkv')).path;
    await expectLater(
      intake.admitLocalFiles(<LocalVideoFileAdmission>[
        _local(c),
        failing(a),
      ], atomicity: VideoAdmissionAtomicity.allOrNothing),
      throwsFormatException,
    );
    expect(
      (await db.allVideoBooks()).map((VideoBookRow r) => r.bookUid),
      <String>['video/b'],
    );
  });

  test('第 2 条 prepare 卡住 / 抛错时第 1 条不陪着等，已经在库里', () async {
    final String a = _touch(p.join(temp.path, 'a.mkv')).path;
    final String b = _touch(p.join(temp.path, 'b.mkv')).path;
    final Completer<void> reached = Completer<void>();
    final Completer<void> release = Completer<void>();
    final Future<List<VideoAdmissionOutcome>> running =
        VideoLibraryIntake(
          db,
          commitInterval: const Duration(milliseconds: 20),
        ).admitLocalFiles(<LocalVideoFileAdmission>[
          _local(a),
          LocalVideoFileAdmission(
            path: b,
            prepare: (String uid, VideoBookRow? existing) async {
              reached.complete();
              await release.future;
              throw const FormatException('bad subtitle');
            },
          ),
        ]);
    await reached.future;
    await db
        .select(db.videoContentFingerprints)
        .watch()
        .firstWhere((List<VideoContentFingerprintRow> rows) => rows.isNotEmpty);
    // 第 2 条还在解析，第 1 条已经落成（书架持续长出来，中途崩溃时它也留着）。
    expect(
      (await db.allVideoBooks()).map((VideoBookRow r) => r.bookUid),
      <String>['video/a'],
    );
    expect(await db.allVideoContentFingerprints(), contains('video/a'));
    release.complete();
    final List<VideoAdmissionOutcome> outcomes = await running;
    expect(outcomes[0].admittedOrThrow.isNew, isTrue);
    expect(outcomes[1], isA<VideoAdmissionFailed>());
    expect(
      (await db.allVideoBooks()).map((VideoBookRow r) => r.bookUid),
      <String>['video/a'],
    );
  });

  test('复用行的归属：unownedRows 认领，newRowsOnly 不认领；新行记本源', () async {
    final int source = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'lib',
        mediaKind: 'video',
        rootPath: temp.path,
        createdAt: 1,
      ),
    );
    final String manual = _touch(p.join(temp.path, 'manual.mkv')).path;
    final String fresh = _touch(p.join(temp.path, 'fresh.mkv')).path;
    await intake.admitLocalFiles(<LocalVideoFileAdmission>[_local(manual)]);

    await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(manual), _local(fresh)],
      sourceId: source,
      claim: VideoSourceClaim.newRowsOnly,
    );
    expect((await db.getVideoBookByBookUid('video/manual'))!.sourceId, isNull);
    expect((await db.getVideoBookByBookUid('video/fresh'))!.sourceId, source);

    await intake.admitLocalFiles(<LocalVideoFileAdmission>[
      _local(manual),
    ], sourceId: source);
    expect((await db.getVideoBookByBookUid('video/manual'))!.sourceId, source);
  });

  test('原盘标题按成员路径认，不认搬家', () async {
    final String root = p.join(temp.path, 'DISC');
    final String member = p.join(root, 'BDMV', 'PLAYLIST', '00001.mpls');
    final List<VideoAdmissionOutcome> first = await intake
        .admitDiscTitles(<DiscTitleAdmission>[
          DiscTitleAdmission(
            path: member,
            prepare: videoRowDraft(const VideoRowDraft(title: 'Title 1')),
          ),
        ]);
    final VideoAdmitted again =
        (await intake.admitDiscTitles(<DiscTitleAdmission>[
          DiscTitleAdmission(
            path: member,
            prepare: videoRowDraft(const VideoRowDraft(title: 'Other')),
          ),
        ])).single.admittedOrThrow;
    expect(again.kind, VideoAdmissionKind.reused);
    expect(again.bookUid, first.single.admittedOrThrow.bookUid);
  });

  test('BUG-6425 重扫保留离线的老成员和进度，其他集照常增删', () async {
    PlaylistEntry episode(String name) =>
        PlaylistEntry(title: '', path: p.join(temp.path, name));
    final PlaylistEntry old = episode('old.mkv');
    final PlaylistEntry removed = episode('removed.mkv');
    final PlaylistEntry unseen = episode('unseen.mkv');
    final PlaylistEntry online = episode('online.mkv');
    _touch(old.path);
    _touch(removed.path);
    _touch(online.path);
    final SplitPlaylistImportResult first = await intake.admitSplitPlaylist(
      collectionName: 'Show',
      entries: <PlaylistEntry>[old, removed],
      reuseExistingPaths: true,
    );
    final String uid = first.episodeUids.first;
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uid), positionMs: 5300, at: 1);
    final ScannedPlaylist scan = await scanPlaylistEntries(
      <PlaylistEntry>[old, unseen, online],
      local: true,
      presence: (String path) async => path == online.path
          ? VideoRowFilePresence.present
          : VideoRowFilePresence.storageOffline,
    );
    expect(scan.entries, <PlaylistEntry>[online]);
    expect(scan.offlinePaths, <String>{old.path, unseen.path});
    final ({int added, int removed}) diff = await intake.reconcileSplitPlaylist(
      collectionId: first.collectionId,
      entries: scan.entries,
      offlinePaths: scan.offlinePaths,
    );
    expect(diff, (added: 1, removed: 1));
    expect(
      (await db.getCollectionItems(
        first.collectionId,
      )).map((MediaCollectionItemRow item) => item.entryKey),
      unorderedEquals(<String>[uid, 'video/online']),
    );
    expect(await db.getVideoBookByBookUid('video/unseen'), isNull);
    expect(await db.getVideoBookByBookUid(first.episodeUids.last), isNotNull);
    expect(
      (await VideoProgressStore.of(db).read(VideoProgressKey(uid))).positionMs,
      5300,
    );
  });

  test('BUG-6425 清单不探测网络地址，文件 URI 按解码后的本地路径检查', () async {
    final File present = _touch(p.join(temp.path, '第 1 集.mkv'));
    final String gone = File(p.join(temp.path, 'gone.mkv')).uri.toString();
    final List<String> streams = <String>[
      'https://example.org/live?auth=1',
      'rtsp://example.org/channel',
      'udp://@239.0.0.1:1234',
      'sftp://example.org:22/第 2 集.mkv',
    ];
    final List<PlaylistEntry> parsed = <PlaylistEntry>[
      for (final String path in <String>[
        ...streams,
        'https://example.org/song.FLAC?auth=2',
        'rtsp://example.org/track.mp3?channel=2',
        'sftp://',
        'plugin://example.org/old',
        'https://',
        present.uri.toString(),
        gone,
      ])
        PlaylistEntry(title: '', path: path),
    ];
    final List<String> probes = <String>[];
    Future<List<String>> scan(bool local) async {
      final ScannedPlaylist result = await scanPlaylistEntries(
        parsed,
        local: local,
        presence: (String path) {
          probes.add(path);
          return videoRowFilePresence(path);
        },
      );
      return result.entries.map((PlaylistEntry e) => e.path).toList();
    }

    expect(await scan(false), streams);
    expect(probes, isEmpty);
    expect(await scan(true), <String>[...streams, present.uri.toString()]);
    expect(probes, <String>[present.path, p.join(temp.path, 'gone.mkv')]);
  });

  test('重扫跨季同名集：逐路径增删、复用旧行，搬家认回带后缀的实际 uid', () async {
    final String s1 = _touch(p.join(temp.path, 'S1', '01.mkv')).path;
    final File s2File = _touch(p.join(temp.path, 'old', 'Show', 'S2', '01.mkv'))
      ..writeAsBytesSync(List<int>.filled(75, 3));
    final String s2 = s2File.path;
    PlaylistEntry episode(String path) => PlaylistEntry(title: '', path: path);
    final SplitPlaylistImportResult result = await intake.admitSplitPlaylist(
      collectionName: 'Show',
      entries: <PlaylistEntry>[episode(s1)],
      reuseExistingPaths: true,
    );
    Future<({int added, int removed})> rescan(List<String> paths) =>
        VideoLibraryIntake(db).reconcileSplitPlaylist(
          collectionId: result.collectionId,
          entries: paths.map(episode).toList(),
        );
    Future<Set<String>> members() async => <String>{
      for (final MediaCollectionItemRow item in await db.getCollectionItems(
        result.collectionId,
      ))
        item.entryKey,
    };

    expect(await rescan(<String>[s1, s2, s2]), (added: 1, removed: 0));
    expect(await members(), <String>{'video/01', 'video/01 (2)'});
    await VideoProgressStore.of(db).putPosition(
      const VideoProgressKey('video/01 (2)'),
      positionMs: 5300,
      at: 1,
    );
    expect(await rescan(<String>[s2]), (added: 0, removed: 1));
    expect(await members(), <String>{'video/01 (2)'});
    expect(await db.allVideoBooks(), hasLength(2));
    expect(await rescan(<String>[s1]), (added: 1, removed: 1));
    expect(await members(), <String>{'video/01'});
    expect(await rescan(<String>[s1, s2]), (added: 1, removed: 0));
    final String moved = p.join(temp.path, 'new', 'Show', 'S2', '01.mkv');
    Directory(p.dirname(moved)).createSync(recursive: true);
    s2File.renameSync(moved);
    expect(await rescan(<String>[s1, moved]), (added: 0, removed: 0));
    expect(await members(), <String>{'video/01', 'video/01 (2)'});
    expect(await db.allVideoBooks(), hasLength(2));
    final VideoBookRow row = (await db.getVideoBookByBookUid('video/01 (2)'))!;
    expect(rootRegistry.resolveNullable(row.videoPath), moved);
    expect(row.lastPositionMs, 5300);
  });

  test('拆集清单：复用同路径、记本次真新建；重扫对账先加后删', () async {
    final String e1 = _touch(p.join(temp.path, 'S', 'E01.mkv')).path;
    final String e2 = _touch(p.join(temp.path, 'S', 'E02.mkv')).path;
    final String e3 = _touch(p.join(temp.path, 'S', 'E03.mkv')).path;
    await intake.admitLocalFiles(<LocalVideoFileAdmission>[_local(e1)]);

    final SplitPlaylistImportResult result = await intake.admitSplitPlaylist(
      collectionName: 'S',
      entries: <PlaylistEntry>[
        PlaylistEntry(title: '', path: e1),
        PlaylistEntry(title: 'Two', path: e2),
      ],
      reuseExistingPaths: true,
    );
    expect(result.episodeUids, <String>['video/E01', 'video/E02']);
    expect(result.createdEpisodeUids, <String>['video/E02']);
    final VideoBookRow two = (await db.getVideoBookByBookUid('video/E02'))!;
    expect(two.title, 'Two');
    expect(two.lastPositionMs, 0, reason: '入库不带进度，进度只在 video_progress');
    expect(two.embeddedSubtitleTrack, 0);

    final ({int added, int removed}) diff = await intake.reconcileSplitPlaylist(
      collectionId: result.collectionId,
      entries: <PlaylistEntry>[
        PlaylistEntry(title: '', path: e2),
        PlaylistEntry(title: '', path: e3),
      ],
    );
    expect(diff, (added: 1, removed: 1));
    final List<String> members = <String>[
      for (final MediaCollectionItemRow item in await db.getCollectionItems(
        result.collectionId,
      ))
        item.entryKey,
    ];
    expect(members, unorderedEquals(<String>['video/E02', 'video/E03']));
    // 解绑不删本体。
    expect(await db.getVideoBookByBookUid('video/E01'), isNotNull);
  });
  // BUG-5785（拍板台 design-b3-e3-video-listall 方案 a）：入库判定按需查库，不整表读
  // video_books。按路径是库内形态等值查，按名防撞是同名族的主键范围查——跨来源 / 无来源
  // 的旧行照样认得出，不会重复入库成 X (2)。
  test('按需查：根外旧行换一种写法也认同一行；同名族接着编号', () async {
    // 根外路径（不落在任何受管根 / 来源根下）存规范形（BUG-5878）：这一行写入方给的是正斜杠
    // 归一形，请求给的是本机原样写法（Windows 上是反斜杠），两者收成同一个库内值，一条等值查
    // 就认回。复用不碰文件，路径不必存在。
    final String a = Platform.isWindows
        ? r'Q:\fushi-nowhere\Show\02.mkv'
        : '/fushi-nowhere/Show/02.mkv';
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/old-02',
        title: '02',
        videoPath: ExternalPath(a.replaceAll(r'\', '/')),
      ),
    );
    // 同名族里已占了 video/02 与 video/02 (2)（别的目录、文件不在，没有搬家证据）。
    for (final String uid in <String>['video/02', 'video/02 (2)']) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: '02',
          videoPath: rootRegistry.toStored(
            p.join(
              temp.path,
              'gone-$uid'.replaceAll(RegExp(r'[ ()/]'), ''),
              'x',
              '02.mkv',
            ),
          ),
        ),
      );
    }
    // 范围查只取族内：前缀相同的别的 uid 不算占用。
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/02x',
        title: '02x',
        videoPath: rootRegistry.toStored(p.join(temp.path, 'z', '02x.mkv')),
      ),
    );
    expect(await db.videoBookUidsInFamily('video/02'), <String>{
      'video/02',
      'video/02 (2)',
    });

    final VideoAdmitted reused = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(a)],
    )).single.admittedOrThrow;
    expect(reused.kind, VideoAdmissionKind.reused);
    expect(reused.bookUid, 'video/old-02');

    // 混写分隔符、带 `.` 段的 Windows 形旧写法（v187 前列举写法查不到的那种）：按形态归一，
    // 不看本机平台，任何宿主上都认回同一行。
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/old-03',
        title: '03',
        videoPath: ExternalPath(r'Q:/fushi-nowhere\Show/./03.mkv'),
      ),
    );
    final VideoAdmitted mixed = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(r'Q:\fushi-nowhere\Show\03.mkv')],
    )).single.admittedOrThrow;
    expect(mixed.kind, VideoAdmissionKind.reused);
    expect(mixed.bookUid, 'video/old-03');

    final String b = _touch(p.join(temp.path, 'Other', '02.mkv')).path;
    final VideoAdmitted created = (await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[_local(b)],
    )).single.admittedOrThrow;
    expect(created.kind, VideoAdmissionKind.created);
    expect(created.bookUid, 'video/02 (3)');
  });

  // 复审（verify-landed）：重扫时本来源已入库的文件经成员表 `source_entries` 主键认回，
  // 不逐条按路径查 `video_books`（成员表主键一步到位；按路径查是 `video_path` 索引查，
  // BUG-5878）。
  test('重扫：本来源已入库的文件经成员表主键认回，不按路径查 video_books', () async {
    final _PathLookupRecorder recorder = _PathLookupRecorder();
    final FushiDatabase sdb = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(recorder),
    );
    try {
      final String root = p.join(temp.path, 'src');
      final List<String> files = <String>[
        for (int i = 0; i < 6; i++)
          _touch(p.join(root, 'Show', 'ep$i.mkv')).path,
      ];
      final int sourceId = await sdb.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'v',
          mediaKind: SourceLibraryKind.video.dbValue,
          rootPath: root,
          createdAt: 1,
        ),
      );
      final VideoLibraryIntake sIntake = VideoLibraryIntake(sdb);
      Future<List<VideoAdmitted>> scan(
        List<String> paths,
      ) async => <VideoAdmitted>[
        for (final VideoAdmissionOutcome o in await sIntake.admitLocalFiles(
          <LocalVideoFileAdmission>[for (final String f in paths) _local(f)],
          sourceId: sourceId,
          claim: VideoSourceClaim.newRowsOnly,
        ))
          o.admittedOrThrow,
      ];
      final List<VideoAdmitted> first = await scan(files);
      expect(
        first.map((VideoAdmitted o) => o.kind).toSet(),
        <VideoAdmissionKind>{VideoAdmissionKind.created},
      );
      await syncVideoSourceMembers(
        sdb,
        sourceId: sourceId,
        rootPath: root,
        isLocal: true,
      );

      final String fresh = _touch(p.join(root, 'Show', 'ep9.mkv')).path;
      recorder.lookedUp.clear();
      final List<VideoAdmitted> again = await scan(<String>[...files, fresh]);
      expect(
        again.take(files.length).map((VideoAdmitted o) => o.kind).toSet(),
        <VideoAdmissionKind>{VideoAdmissionKind.reused},
      );
      expect(
        again.take(files.length).map((VideoAdmitted o) => o.bookUid),
        first.map((VideoAdmitted o) => o.bookUid),
      );
      expect(again.last.kind, VideoAdmissionKind.created);
      // 只有成员表里没有的新文件按路径等值查（解析时与落库复核时）。
      expect(recorder.lookedUp, <Object?>{
        rootRegistry.toStored(fresh).encode(),
      });
    } finally {
      await sdb.close();
    }
  });

  test('指纹补算只取缺指纹的行与点名复查的行', () async {
    final String a = _touch(p.join(temp.path, 'fp', 'a.mkv')).path;
    final String b = _touch(p.join(temp.path, 'fp', 'b.mkv')).path;
    await intake.admitLocalFiles(<LocalVideoFileAdmission>[
      _local(a),
      _local(b),
    ]);
    // a 的指纹丢了：只有它在缺指纹查询里。
    await db.customStatement(
      "DELETE FROM video_content_fingerprints WHERE book_uid = 'video/a'",
    );
    expect(
      (await db.videoBooksWithoutContentFingerprint()).map(
        (VideoBookRow r) => r.bookUid,
      ),
      <String>['video/a'],
    );
    final List<String> hashed = <String>[];
    final int written = await backfillVideoContentFingerprints(
      db,
      fingerprintOf: (String path) async {
        hashed.add(p.basename(path));
        return const VideoContentFingerprint(
          sizeBytes: 64,
          modifiedAtMs: 1,
          value: 'osh:test',
        );
      },
    );
    expect(written, 1);
    expect(hashed, <String>['a.mkv']);
  });
  test('BUG-5785：入库单一入口、来源扫描与指纹补算不整表读 video_books', () {
    for (final String path in <String>[
      'lib/media/video/video_library_intake.dart',
      'lib/media/library_scan/source_library_scanner.dart',
      'lib/media/video/video_content_fingerprint.dart',
    ]) {
      final String source = File(path).readAsStringSync();
      expect(source, isNot(contains('allVideoBooks(')), reason: path);
      expect(source, isNot(contains('_videoRepo.listAll(')), reason: path);
      expect(
        source,
        isNot(contains(RegExp(r'select\(db\.videoBookEntries\)\)\.get\(\)'))),
        reason: path,
      );
    }
  });
}
