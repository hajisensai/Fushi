// BUG-6332（反馈 MCJLSBR5Wg）：复习出处的系列名由视频库按媒体身份推导，不靠制卡那一刻写进卡里的 seriesTitle。
// 存量卡（出处里没有系列名）、不是从播放列表打开的视频制的卡都归进系列；合集改名跟着变；统计与「只复习这一作」
// 同一口径；卡片数据不回填。
import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_series_index.dart';
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_series_index.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/srs_stats_loader.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';

const String _profile = '01928c3e-0000-7000-8000-0000000c6332';

String _sha(int n) => n.toRadixString(16).padLeft(64, '0');

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late FushiDatabase db;
  late VideoSeriesIndexSource source;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    source = VideoSeriesIndexSource(() => db);
  });
  tearDown(() async {
    await source.dispose();
    await db.close();
  });

  Future<void> video(String uid, {String? fingerprint}) async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>(uid),
        title: Value<String>(uid),
        videoPath: const Value<StoredPath?>(null),
      ),
    );
    if (fingerprint == null) return;
    await db.upsertVideoContentFingerprint(
      VideoContentFingerprintsCompanion.insert(
        bookUid: uid,
        fileSizeBytes: 1,
        fileModifiedAt: 1,
        fingerprint: fingerprint,
        computedAt: 1,
      ),
    );
  }

  Future<void> tvWork(String uid, String title) => db.upsertVideoMetadataWork(
    VideoMetadataWorksCompanion.insert(
      bookUid: Value<String?>(uid),
      mediaType: 'tv',
      title: title,
      updatedAt: 1,
    ),
  );

  test('主合集名优先、没有合集用剧名；sha256 与库 uid 都认，osh 不认', () async {
    await video('v1', fingerprint: 'sha256:${_sha(1)}');
    await video('v2', fingerprint: 'osh:0123456789abcdef');
    await video('v3', fingerprint: 'sha256:${_sha(3)}');
    await video('v4', fingerprint: 'sha256:${_sha(4)}');
    final int rwby = await db.createMediaCollection('RWBY');
    await db.addToCollection(rwby, MediaKind.video, 'v1');
    await db.addToCollection(rwby, MediaKind.video, 'v2');
    await tvWork('v1', 'ignored: the collection wins');
    await tvWork('v3', 'Frieren');

    final SrsSeriesIndex index = await source.current();
    expect(index.titles, <String, String>{
      'v1': 'RWBY',
      _sha(1): 'RWBY',
      'v2': 'RWBY',
      'v3': 'Frieren',
      _sha(3): 'Frieren',
    });
    expect(
      identical(await source.current(), index),
      isTrue,
      reason: '没有写入就不重读',
    );

    await db.renameMediaCollection(rwby, 'RWBY (2013)');
    await pumpEventQueue();
    final SrsSeriesIndex renamed = await source.current();
    expect(renamed.titles[_sha(1)], 'RWBY (2013)');
    expect(renamed.rev, isNot(index.rev));
  });

  test('播放断点不让索引重建；分组方式、来源变了才重建', () async {
    await video('v1');
    await video('v2');
    final int show = await db.createMediaCollection('Show');
    await db.addToCollection(show, MediaKind.video, 'v1');
    final SrsSeriesIndex index = await source.current();
    expect(index.titles, <String, String>{'v1': 'Show'});
    for (int i = 1; i <= 5; i++) {
      await VideoProgressStore.of(
        db,
      ).putPosition(const VideoProgressKey('v1'), positionMs: i, at: i);
      await pumpEventQueue();
      expect(identical(await source.current(), index), isTrue);
    }
    await db.customStatement(
      "UPDATE video_books SET video_grouping_mode = 'standalone' "
      "WHERE book_uid = 'v2'",
    );
    expect(identical(await source.current(), index), isFalse);
  });

  test('存量卡按视频库归进系列：出处视图、统计、只复习这一作；数据不回填', () async {
    int t = DateTime.utc(2026, 12, 22, 12).millisecondsSinceEpoch;
    await video('v1', fingerprint: 'sha256:${_sha(1)}');
    await video('v2', fingerprint: 'sha256:${_sha(2)}');
    final int rwby = await db.createMediaCollection('RWBY');
    await db.addToCollection(rwby, MediaKind.video, 'v1');
    await db.addToCollection(rwby, MediaKind.video, 'v2');

    final SrsDbStore s = await openTestStore(
      profileUid: _profile,
      deviceId: 'a',
      now: () => t,
      series: source,
    );
    final String deck = await s.ensureDeckPath('Anime');
    Future<String> card(int media, String title) async {
      final String note = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(_profile, 'Expression'): title,
        },
        deckId: deck,
        // 旧卡：出处里没有 seriesTitle。
        source: SrsSourceRef.media(
          kind: SrsSourceKind.video,
          mediaKey: _sha(media),
          startMs: 0,
          title: title,
        ),
      );
      t += 1000;
      return (await s.cardsOfNote(note)).single.id;
    }

    final String e1 = await card(1, 'RWBY - E1');
    final String e2 = await card(2, 'RWBY - E2');
    await card(9, 'Solo');

    final SrsBrowseSession session = SrsBrowseSession(s);
    addTearDown(session.close);
    Future<Map<String, int>> groups() async => <String, int>{
      for (final SrsBrowseSourceGroup g
          in await (await session.query()).sources())
        g.key!: g.count,
    };
    expect(await groups(), <String, int>{
      'video::RWBY': 2,
      'video:${_sha(9)}': 1,
    });
    final SrsStatsReport report = await (await loadSrsStats(
      s,
    )).report(range: SrsStatsRange.all);
    expect(
      <String?, int>{
        for (final SrsSourceShare x in report.sources) x.title: x.notes,
      },
      <String?, int>{'RWBY': 2, 'Solo': 1},
    );

    final SrsStudyState study = (await s.studyState(
      deck,
      custom: SrsCustomStudy(
        mode: SrsCustomStudyMode.filter,
        sinceMs: t,
        source: 'video::RWBY',
        notes: await session.noteIdsOfSource('video::RWBY'),
      ),
    ))!;
    expect(study.custom?.left, 2);
    expect(<String>{study.next!, study.after!}, <String>{e1, e2});

    await db.renameMediaCollection(rwby, 'RWBY (2013)');
    await pumpEventQueue();
    expect((await groups()).keys, contains('video::RWBY (2013)'));

    // 视频从库里没了：回到卡上存的（没有系列），说明没有回填。
    await db.deleteMediaCollection(rwby);
    await pumpEventQueue();
    expect(await groups(), hasLength(3));
  });
}
