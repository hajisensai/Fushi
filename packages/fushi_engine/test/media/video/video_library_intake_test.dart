// 架构重构 E4：视频入库单一入口 [VideoLibraryIntake] 的身份规则。
//
// 钉子：
// - 本地文件按路径认（同路径 / 同一批重复复用），认搬家（改指旧行、并掉修复前建出的
//   `X (2)`），新行按文件名派生 uid、撞了加后缀；
// - 外部 uid 身份：远端引用已在库原样复用，本地落点覆盖内容；
// - 明示导入（Fresh）每次都是新行；
// - 逐条事务下一条失败只作废这一条、解析与落库逐条交替，整批事务下整批回滚；
// - 复用行的来源归属按 [VideoSourceClaim]；
// - 拆集清单与重扫对账经同一入口。
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show PlaylistEntry;
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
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

  test('逐条交替：第 2 条 prepare 卡住 / 抛错时第 1 条已经在库里', () async {
    final String a = _touch(p.join(temp.path, 'a.mkv')).path;
    final String b = _touch(p.join(temp.path, 'b.mkv')).path;
    final Completer<void> reached = Completer<void>();
    final Completer<void> release = Completer<void>();
    final Future<List<VideoAdmissionOutcome>> running = intake
        .admitLocalFiles(<LocalVideoFileAdmission>[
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
    // 第 2 条还在解析，第 1 条已经落成（书架逐条出现，中途崩溃时它也留着）。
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
}
