// 入库按块读写：首扫 / 重扫的查询与事务数按块计、与文件数无关，没有要写的就不开事务；
// 预取只是快照，途中任何写入都要当场看得见；坏的那条不拖垮同块其余。
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor, Value;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show AudioCue;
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
    // 只按块大小落库，计数与机器快慢无关。
    intake = VideoLibraryIntake(db, commitInterval: const Duration(hours: 1));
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

  /// 首扫 [paths]，返回语句与事务条数。
  Future<({int selects, int writes, int transactions})> firstScan(
    List<String> paths,
  ) async {
    counter.reset();
    final List<VideoAdmissionOutcome> outcomes = await admit(paths);
    expect(
      outcomes.map((VideoAdmissionOutcome o) => o.admittedOrThrow.kind).toSet(),
      <VideoAdmissionKind>{VideoAdmissionKind.created},
    );
    return (
      selects: counter.selects.length,
      writes: counter.writes.length,
      transactions: counter.transactions,
    );
  }

  test('首扫一块：查询、写入、事务数与文件数无关', () async {
    // 预取指纹表、来源表这类一次性的读先发生过，两轮可比。
    final small = await firstScan(files(20, dir: 'small'));
    final large = await firstScan(files(190, dir: 'large'));
    expect(large, small);
    expect(large.selects, lessThanOrEqualTo(10));
    expect(large.transactions, lessThanOrEqualTo(4));
    expect((await db.allVideoContentFingerprints()).length, 210);
  });

  test('同一块里的行：入库时刻仍按扫描先后严格递增', () async {
    final List<String> uids = <String>[
      for (final VideoAdmissionOutcome o in await admit(files(120)))
        o.admittedOrThrow.bookUid,
    ];
    final Map<String, VideoBookRow> rows = await db.videoBooksByUids(uids);
    for (int i = 1; i < uids.length; i++) {
      final VideoBookRow before = rows[uids[i - 1]]!;
      final VideoBookRow after = rows[uids[i]]!;
      expect(after.importedAt, greaterThan(before.importedAt!));
      expect(after.localAddedAt, greaterThan(before.localAddedAt!));
    }
  });

  test('跨块：落库后下一块重新预取，不退回逐条查', () async {
    final one = await firstScan(files(200, dir: 'one'));
    final three = await firstScan(files(600, dir: 'three'));
    expect(three.selects, lessThanOrEqualTo(3 * one.selects));
    expect(three.transactions, lessThanOrEqualTo(3 * one.transactions));
  });

  test('解析途中到点落库：剩下的条目重新预取，不退回逐条查', () async {
    final List<String> paths = files(120);
    counter.reset();
    final Future<List<VideoAdmissionOutcome>> running =
        VideoLibraryIntake(
          db,
          commitInterval: const Duration(milliseconds: 300),
        ).admitLocalFiles(<LocalVideoFileAdmission>[
          for (int i = 0; i < paths.length; i++)
            LocalVideoFileAdmission(
              path: paths[i],
              prepare: (String uid, VideoBookRow? _) async {
                // 第 11 个文件卡住，直到前面 10 条已经落库。
                if (i == 10) {
                  await db
                      .select(db.videoContentFingerprints)
                      .watch()
                      .firstWhere(
                        (List<VideoContentFingerprintRow> rows) =>
                            rows.length == 10,
                      );
                }
                return VideoRowDraft(title: p.basename(paths[i]));
              },
            ),
        ], sourceId: source);
    expect(
      (await running).map((o) => o.admittedOrThrow.bookUid).toSet(),
      hasLength(120),
    );
    expect(counter.selects.length, lessThan(100));
  });

  test('带字幕的新行：cue 整块一次写', () async {
    Future<int> writesFor(int n, String dir) async {
      final List<String> paths = files(n, dir: dir);
      counter.reset();
      final List<VideoAdmissionOutcome> outcomes = await intake.admitLocalFiles(
        <LocalVideoFileAdmission>[
          for (final String path in paths)
            LocalVideoFileAdmission(
              path: path,
              prepare: (String uid, VideoBookRow? _) async => VideoRowDraft(
                title: p.basename(path),
                cues: <AudioCue>[
                  AudioCue()
                    ..bookKey = uid
                    ..chapterHref = ''
                    ..sentenceIndex = 0
                    ..textFragmentId = 'f'
                    ..text = path
                    ..startMs = 0
                    ..endMs = 1
                    ..audioFileIndex = 0,
                ],
              ),
            ),
        ],
        sourceId: source,
      );
      final int statements = counter.selects.length + counter.writes.length;
      for (int i = 0; i < n; i++) {
        final List<AudioCueRow> cues = await db.getCuesForBook(
          outcomes[i].admittedOrThrow.bookUid,
        );
        expect(cues.single.cueText, paths[i]);
      }
      return statements;
    }

    final int small = await writesFor(5, 'cs');
    expect(await writesFor(60, 'cl'), small);
  });

  test('落库失败的那条单独作废，同块其余照常入库', () async {
    final List<String> paths = files(100);
    await db.customStatement(
      'CREATE TEMP TRIGGER bad_row BEFORE INSERT ON video_books '
      "WHEN NEW.title = 'a film 37' BEGIN SELECT RAISE(ABORT, 'bad row'); END",
    );
    counter.reset();
    final List<VideoAdmissionOutcome> outcomes = await admit(paths);
    expect(
      <int>[
        for (int i = 0; i < outcomes.length; i++)
          if (outcomes[i] is VideoAdmissionFailed) i,
      ],
      <int>[37],
    );
    expect((await db.allVideoBooks()).length, 99);
    // 对半拆：每层两次，不退回一条一个事务。
    expect(counter.transactions, lessThan(60));
  });

  test('解析之后、落库之前别的写手登记了同一个文件：认回它，不建第二行', () async {
    final List<String> paths = files(5);
    final List<VideoAdmissionOutcome> outcomes = await intake.admitLocalFiles(
      <LocalVideoFileAdmission>[
        ...paths.map(_local),
        // 同一路径又出现一次：跟着认到真正的那一行。
        _local(paths[1]),
        LocalVideoFileAdmission(
          path: files(1, dir: 'last').single,
          prepare: (String uid, VideoBookRow? _) async {
            // 前面几条都解析完了、还没落库。
            await db.upsertVideoBook(
              VideoBooksCompanion(
                bookUid: const Value<String>('video/manual'),
                title: const Value<String>('手动导入'),
                videoPath: Value<StoredPath?>(rootRegistry.toStored(paths[1])),
              ),
            );
            // 另一条的派生 uid 被别的文件占了。
            await db.upsertVideoBook(
              VideoBooksCompanion(
                bookUid: const Value<String>('video/a film 3'),
                title: const Value<String>('别的文件'),
                videoPath: Value<StoredPath?>(
                  rootRegistry.toStored(p.join(temp.path, 'other.mkv')),
                ),
              ),
            );
            return const VideoRowDraft(title: 'last');
          },
        ),
      ],
      sourceId: source,
      claim: VideoSourceClaim.newRowsOnly,
    );
    expect(outcomes[1].admittedOrThrow.kind, VideoAdmissionKind.reused);
    expect(outcomes[1].admittedOrThrow.bookUid, 'video/manual');
    expect(outcomes[5].admittedOrThrow.bookUid, 'video/manual');
    expect(outcomes[3].admittedOrThrow.kind, VideoAdmissionKind.created);
    expect(outcomes[3].admittedOrThrow.bookUid, 'video/a film 3 (2)');
    final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
      for (final VideoBookRow r in await db.allVideoBooks()) r.bookUid: r,
    };
    expect(rows, hasLength(7));
    expect(rows['video/manual']!.title, '手动导入');
    expect(rows['video/manual']!.sourceId, isNull);
    expect(rows['video/a film 3']!.title, '别的文件');
  });

  test('中途停下：已提交的块留着，重扫补齐', () async {
    final List<String> paths = files(450);
    await expectLater(
      intake.admitLocalFiles(<LocalVideoFileAdmission>[
        ...paths.sublist(0, 420).map(_local),
        LocalVideoFileAdmission(
          path: paths[420],
          prepare: (_, _) => throw const DatabaseWorkCancelledException('test'),
        ),
        ...paths.sublist(421).map(_local),
      ], sourceId: source),
      throwsA(isA<DatabaseWorkCancelledException>()),
    );
    expect((await db.allVideoBooks()).length, greaterThanOrEqualTo(400));
    await admit(paths);
    expect((await db.allVideoBooks()).length, 450);
  });

  test('同一批里同一个外部身份出现两次：第二条认回 / 覆盖第一条', () async {
    Future<List<VideoAdmissionKind>> run(bool remote) async {
      final List<VideoAdmissionOutcome> outcomes = remote
          ? await intake.admitRemoteReferences(<RemoteVideoReferenceAdmission>[
              for (int i = 0; i < 2; i++)
                RemoteVideoReferenceAdmission(
                  path: 'https://h/$i.mkv',
                  identity: const VideoUidIdentity('remote'),
                  prepare: videoRowDraft(VideoRowDraft(title: 't$i')),
                ),
            ])
          : await intake.admitLocalFiles(<LocalVideoFileAdmission>[
              for (final String path in files(2, dir: 'dup'))
                LocalVideoFileAdmission(
                  path: path,
                  identity: const VideoUidIdentity('local'),
                  prepare: videoRowDraft(
                    VideoRowDraft(title: p.basename(path)),
                  ),
                ),
            ]);
      return <VideoAdmissionKind>[
        for (final VideoAdmissionOutcome o in outcomes) o.admittedOrThrow.kind,
      ];
    }

    expect(await run(true), <VideoAdmissionKind>[
      VideoAdmissionKind.created,
      VideoAdmissionKind.reused,
    ]);
    expect(await run(false), <VideoAdmissionKind>[
      VideoAdmissionKind.created,
      VideoAdmissionKind.replaced,
    ]);
    expect((await db.getVideoBookByBookUid('remote'))!.title, 't0');
    expect((await db.getVideoBookByBookUid('local'))!.title, 'dup film 1');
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
