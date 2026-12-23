// 重扫的入库查询按块预取：查询条数与文件数无关、没有要写的就不开事务；预取只是快照，
// 途中任何写入都要当场看得见。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart'
    show syncVideoSourceMembers;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/query_counter.dart';

LocalVideoFileAdmission _local(String path) => LocalVideoFileAdmission(
  path: path,
  identity: const VideoPathIdentity(),
  prepare: videoRowDraft(
    VideoRowDraft(title: p.basenameWithoutExtension(path)),
  ),
);

void main() {
  late QueryCounter counter;
  late FushiDatabase db;
  late Directory temp;
  late VideoLibraryIntake intake;
  late int source;

  setUp(() async {
    counter = QueryCounter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    temp = await Directory.systemTemp.createTemp('fushi-video-prefetch-');
    intake = VideoLibraryIntake(db);
    source = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'v',
        mediaKind: 'video',
        rootPath: temp.path,
        createdAt: 1,
      ),
    );
  });
  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  List<String> files(int n, {String dir = 'a'}) => <String>[
    for (int i = 0; i < n; i++)
      (File(p.join(temp.path, dir, '$dir film $i.mkv'))
            ..createSync(recursive: true)
            ..writeAsBytesSync(<int>[i % 256, i ~/ 256, dir.codeUnitAt(0)]))
          .path,
  ];

  Future<List<VideoAdmissionOutcome>> admit(
    List<String> paths, {
    int? sourceId,
    void Function(String path)? onItem,
  }) => intake.admitLocalFiles(
    <LocalVideoFileAdmission>[for (final String path in paths) _local(path)],
    sourceId: sourceId ?? source,
    onItem: onItem,
  );

  Future<void> sync(List<String> paths) => syncVideoSourceMembers(
    db,
    sourceId: source,
    rootPath: temp.path,
    isLocal: true,
    foundPaths: paths.toSet(),
  );

  Future<({int selects, int writes, int transactions})> rescan(
    List<String> paths,
  ) async {
    counter.reset();
    final List<VideoAdmissionOutcome> outcomes = await admit(paths);
    expect(
      outcomes.map((VideoAdmissionOutcome o) => o.admittedOrThrow.kind).toSet(),
      <VideoAdmissionKind>{VideoAdmissionKind.reused},
    );
    return (
      selects: counter.selects.length,
      writes: counter.writes.length,
      transactions: counter.transactions,
    );
  }

  test('重扫没变过的来源：一块几条查询，零写入、零事务', () async {
    final List<String> paths = files(150);
    await admit(paths);
    await sync(paths);

    final small = await rescan(paths.sublist(0, 20));
    final large = await rescan(paths);

    expect(large.selects, small.selects, reason: '同在一块内，与文件数无关');
    expect(large.selects, lessThanOrEqualTo(4));
    expect(large.writes, 0);
    expect(large.transactions, 0);
  });

  test('成员表没登记的行（别的来源 / 无来源）也一次按路径取齐', () async {
    final List<String> paths = files(60);
    await admit(paths);
    final int inner = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'other',
        mediaKind: 'video',
        rootPath: p.join(temp.path, 'elsewhere'),
        createdAt: 1,
      ),
    );
    counter.reset();
    final List<VideoAdmissionOutcome> outcomes = await admit(
      paths,
      sourceId: inner,
    );
    expect(
      outcomes.map((VideoAdmissionOutcome o) => o.admittedOrThrow.kind).toSet(),
      <VideoAdmissionKind>{VideoAdmissionKind.reused},
    );
    // 块内几条 + 归属结算读一次来源表。
    expect(counter.selects.length, lessThanOrEqualTo(6));
    expect((await db.allVideoBooks()).length, paths.length);
  });

  test('扫描途中归档一行：预取快照作废，认回时照样取消归档', () async {
    final List<String> paths = files(30);
    final List<VideoAdmissionOutcome> first = await admit(paths);
    await sync(paths);
    final String last = first.last.admittedOrThrow.bookUid;
    Future<int>? archiving;
    await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[
        for (final String path in paths.sublist(0, 29)) _local(path),
        LocalVideoFileAdmission(
          path: paths.last,
          identity: const VideoPathIdentity(),
          prepare: (_, _) => fail('row exists'),
        ),
      ],
      sourceId: source,
      onItem: (String path) {
        if (path == paths[5]) {
          archiving = db.markVideoBooksArchived(<String>[last], 10);
        }
      },
    );
    expect(await archiving, 1);
    expect(await db.videoBooksArchivedAt(<String>[last]), isEmpty);
  });

  test('扫描途中别的写手先把这个文件入了库：认回它，不另建一行', () async {
    final List<String> known = files(10);
    await admit(known);
    await sync(known);
    final String late = files(1, dir: 'late').single;
    Future<void>? racing;
    final List<VideoAdmissionOutcome> outcomes = await admit(
      <String>[...known, late],
      onItem: (String path) {
        if (path == known[2]) {
          racing = db.upsertVideoBook(
            VideoBooksCompanion(
              bookUid: const Value<String>('video/custom-uid'),
              title: const Value<String>('t'),
              videoPath: Value<StoredPath?>(rootRegistry.toStored(late)),
            ),
          );
        }
      },
    );
    await racing;
    expect(outcomes.last.admittedOrThrow.kind, VideoAdmissionKind.reused);
    expect(outcomes.last.admittedOrThrow.bookUid, 'video/custom-uid');
    expect((await db.allVideoBooks()).length, known.length + 1);
  });

  test('同一批里新旧交错、同一路径重复：逐条结论不变', () async {
    final List<String> old = files(4);
    await admit(old);
    await sync(old);
    final List<String> fresh = files(3, dir: 'new');
    final List<VideoAdmissionOutcome> outcomes = await admit(<String>[
      old[0],
      fresh[0],
      fresh[0],
      old[1],
      fresh[1],
      old[2],
      old[2],
    ]);
    expect(
      outcomes.map((VideoAdmissionOutcome o) => o.admittedOrThrow.kind),
      <VideoAdmissionKind>[
        VideoAdmissionKind.reused,
        VideoAdmissionKind.created,
        VideoAdmissionKind.reused,
        VideoAdmissionKind.reused,
        VideoAdmissionKind.created,
        VideoAdmissionKind.reused,
        VideoAdmissionKind.reused,
      ],
    );
    expect(
      outcomes[2].admittedOrThrow.bookUid,
      outcomes[1].admittedOrThrow.bookUid,
    );
  });

  test('指纹复查：按批取行与指纹，换过的文件照样重算', () async {
    final List<String> paths = files(40);
    final Set<String> uids = <String>{
      for (final VideoAdmissionOutcome o in await admit(paths))
        o.admittedOrThrow.bookUid,
    };
    counter.reset();
    expect(await backfillVideoContentFingerprints(db, recheckUids: uids), 0);
    expect(counter.selects, hasLength(3));

    File(paths[7]).writeAsBytesSync(List<int>.filled(99, 1));
    expect(await recheckVideoContentFingerprints(db, uids), 1);
  });

  test('入库在假时钟里也能走完：不等退订的 future', () {
    FakeAsync().run((FakeAsync async) {
      final FushiDatabase memory = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      List<VideoAdmissionOutcome>? outcomes;
      unawaited(() async {
        outcomes = await VideoLibraryIntake(memory)
            .admitRemoteReferences(<RemoteVideoReferenceAdmission>[
              RemoteVideoReferenceAdmission(
                path: 'https://example.com/v.mp4',
                identity: const VideoUidIdentity('video/fake-clock'),
                prepare: videoRowDraft(const VideoRowDraft(title: 'v')),
              ),
            ]);
      }());
      async.elapse(const Duration(seconds: 1));
      expect(outcomes?.single.admittedOrThrow.kind, VideoAdmissionKind.created);
      unawaited(memory.close());
      async.elapse(const Duration(seconds: 1));
    });
  });
}
