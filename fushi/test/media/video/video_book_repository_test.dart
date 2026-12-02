import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/bluray/bluray_angle.dart'
    show blurayAnglePath;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show dvdTitlePath;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show videoSubtitleJobId, videoSubtitleJobsRootUnder;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show isPickerImportCopyPath;
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/video_progress_seed.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import '../../helpers/video_progress_fields.dart';

class _PausingDeleteVideoBookRepository extends VideoBookRepository {
  _PausingDeleteVideoBookRepository(super.db);

  final Completer<void> rowDeleted = Completer<void>();
  final Completer<void> allowReclaim = Completer<void>();

  // 批量删除（BUG-2754）只经 [deleteVideoBooks] 落库，单条删也委托给它。
  @override
  Future<List<VideoBookRow>> deleteVideoBooks(
    Iterable<String> bookUids, {
    DeleteScope scope = DeleteScope.keepLocalOnly,
    bool removeFromCollections = true,
  }) async {
    final List<VideoBookRow> deleted = await super.deleteVideoBooks(
      bookUids,
      scope: scope,
      removeFromCollections: removeFromCollections,
    );
    rowDeleted.complete();
    await allowReclaim.future;
    return deleted;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'saveVideoBook + saveCues + getByBookUid + loadCues round-trips',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);

      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/1'),
          title: Value('T'),
          videoPath: Value(rootRegistry.toStored('/v.mp4')),
        ),
      );
      final cue = AudioCue()
        ..bookKey = 'video/1'
        ..chapterHref = 'video://default'
        ..sentenceIndex = 0
        ..textFragmentId = ''
        ..text = 'hello'
        ..startMs = 0
        ..endMs = 1000
        ..audioFileIndex = 0;
      await repo.saveCues(bookUid: 'video/1', cues: [cue]);

      final row = await repo.getByBookUid('video/1');
      expect(row!.title, 'T');
      final cues = await repo.loadCues('video/1');
      expect(cues, hasLength(1));
      expect(cues.first.text, 'hello');

      await repo.progress.putPosition(
        VideoProgressKey('video/1'),
        positionMs: 5000,
        at: DateTime.now().millisecondsSinceEpoch,
      );
      final row2 = await repo.getByBookUid('video/1');
      expect(row2!.lastPositionMs, 5000);
    },
  );

  test(
    'saveCues with an empty list clears persisted cues (BUG-081 off path)',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/off'),
          title: Value('Off'),
          videoPath: Value(rootRegistry.toStored('/off.mp4')),
        ),
      );
      final cue = AudioCue()
        ..bookKey = 'video/off'
        ..chapterHref = 'video://default'
        ..sentenceIndex = 0
        ..textFragmentId = ''
        ..text = 'hi'
        ..startMs = 0
        ..endMs = 1000
        ..audioFileIndex = 0;
      await repo.saveCues(bookUid: 'video/off', cues: [cue]);
      expect(await repo.loadCues('video/off'), hasLength(1));

      // Turning subtitles off persists an empty cue list; re-open must read none.
      await repo.saveCues(bookUid: 'video/off', cues: const []);
      expect(await repo.loadCues('video/off'), isEmpty);
    },
  );

  test(
    'updateLocalMediaPaths rewrites stale video/subtitle paths only',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/relocated'),
          title: Value('Relocated'),
          videoPath: Value(rootRegistry.toStored('/old/movie.mp4')),
          subtitleSource: Value('/old/movie.srt'),
        ),
      );
      await seedVideoProgress(db, 'video/relocated', positionMs: 1234);

      await repo.updateLocalMediaPaths(
        'video/relocated',
        videoPath: rootRegistry.toStored('/new/movie.mp4'),
        subtitleSource: '/new/movie.srt',
      );

      final VideoBookRow row = (await repo.getByBookUid('video/relocated'))!;
      expect(rootRegistry.resolveNullable(row.videoPath), '/new/movie.mp4');
      expect(row.subtitleSource, '/new/movie.srt');
      expect(row.title, 'Relocated');
      expect(row.lastPositionMs, 1234);
    },
  );

  test('updateLocalMediaPaths relinks videoPath only, leaving subtitle/'
      'progress/audio untouched (TODO-1133)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/relink'),
        title: Value('Relink'),
        videoPath: Value(rootRegistry.toStored('/cleared/cache/movie.mp4')),
        subtitleSource: Value('/keep/movie.srt'),
      ),
    );
    await seedVideoProgress(db, 'video/relink', positionMs: 4321);

    // Missing-video relink: only videoPath is passed (subtitleSource absent).
    // Everything else must survive so playback resumes with prior state.
    await repo.updateLocalMediaPaths(
      'video/relink',
      videoPath: rootRegistry.toStored('/new/real/movie.mp4'),
    );

    final VideoBookRow row = (await repo.getByBookUid('video/relink'))!;
    expect(rootRegistry.resolveNullable(row.videoPath), '/new/real/movie.mp4');
    expect(row.subtitleSource, '/keep/movie.srt');
    expect(row.lastPositionMs, 4321);
    expect(row.title, 'Relink');
  });

  test(
    'saveSubtitleSelection writes cues + source atomically (BUG-081/W1)',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/sel'),
          title: Value('Sel'),
          videoPath: Value(rootRegistry.toStored('/sel.mp4')),
        ),
      );
      final cue = AudioCue()
        ..bookKey = 'video/sel'
        ..chapterHref = 'video://default'
        ..sentenceIndex = 0
        ..textFragmentId = ''
        ..text = 'yo'
        ..startMs = 0
        ..endMs = 1000
        ..audioFileIndex = 0;

      await repo.saveSubtitleSelection(
        bookUid: 'video/sel',
        subtitleSource: '/subs/sel.ass',
        cues: [cue],
      );
      expect(await repo.loadCues('video/sel'), hasLength(1));
      expect(
        (await repo.getByBookUid('video/sel'))!.subtitleSource,
        '/subs/sel.ass',
      );

      // Turning off clears both in one transaction.
      await repo.saveSubtitleSelection(
        bookUid: 'video/sel',
        subtitleSource: null,
        cues: const [],
      );
      expect(await repo.loadCues('video/sel'), isEmpty);
      expect((await repo.getByBookUid('video/sel'))!.subtitleSource, isNull);
    },
  );

  test('副字幕源存在逐条播放设置里，与主字幕互不影响（TODO-857；v183 F5b）', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/dual'),
        title: Value('Dual'),
        videoPath: Value(rootRegistry.toStored('/dual.mp4')),
      ),
    );

    final VideoPlaybackSettingsStore settings = VideoPlaybackSettingsStore(db);
    // Fresh row: no secondary subtitle.
    expect((await settings.row('video/dual'))?.secondarySubtitle, isNull);

    // Set primary + secondary to different sources; both persist independently.
    await repo.updateSubtitleSource('video/dual', 'embedded:0');
    await settings.stampSecondarySubtitle('video/dual', 'embedded:1');
    expect(
      (await repo.getByBookUid('video/dual'))!.subtitleSource,
      'embedded:0',
    );
    expect((await settings.row('video/dual'))!.secondarySubtitle, 'embedded:1');

    // Clearing secondary (null) leaves primary untouched; the clear is stamped.
    await settings.stampSecondarySubtitle('video/dual', null);
    expect(
      (await repo.getByBookUid('video/dual'))!.subtitleSource,
      'embedded:0',
    );
    final VideoPlaybackSettingsRow cleared = (await settings.row(
      'video/dual',
    ))!;
    expect(cleared.secondarySubtitle, isNull);
    expect(cleared.secondarySubtitleAt, greaterThan(0));
  });

  // video-36k：循环判重的调用方读一次整表建查表，口径与 findByVideoPath 相同。
  test('videoPathIndex matches findByVideoPath for every spelling, keeps the '
      'first row for a path, and never matches the empty path', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    Future<void> add(String uid, String path) => db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: uid,
        title: uid,
        videoPath: rootRegistry.toStored(path),
      ),
    );
    // 旧库行存的是未归一路径（反斜杠 / 冗余段）。
    await add('video/a', r'D:\Anime\Show\ep01.mkv');
    await add('video/b', 'D:/Anime/Show/./ep02.mkv');
    await add('video/a-dup', 'D:/Anime/Show/ep01.mkv');

    final VideoPathIndex index = await repo.videoPathIndex();
    for (final String query in <String>[
      'D:/Anime/Show/ep01.mkv',
      r'D:\Anime\Show\ep01.mkv',
      'D:/Anime/Show/ep02.mkv',
      r'D:\Anime\Show\ep02.mkv',
      'D:/Anime/Show/ep03.mkv',
      '',
    ]) {
      expect(
        index.find(query)?.bookUid,
        (await repo.findByVideoPath(query))?.bookUid,
        reason: query,
      );
    }
    expect(index.find('D:/Anime/Show/ep01.mkv')?.bookUid, 'video/a');
    expect(index.find('D:/Anime/Show/ep03.mkv'), isNull);

    // 快照之后新建的行由调用方补进去。
    await add('video/c', 'D:/Anime/Show/ep03.mkv');
    expect(index.find('D:/Anime/Show/ep03.mkv'), isNull);
    index.add((await repo.getByBookUid('video/c'))!);
    expect(index.find(r'D:\Anime\Show\ep03.mkv')?.bookUid, 'video/c');
  });

  test('listAll returns all video books', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/a'),
        title: Value('A'),
        videoPath: Value(rootRegistry.toStored('/a.mp4')),
      ),
    );
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/b'),
        title: Value('B'),
        videoPath: Value(rootRegistry.toStored('/b.mp4')),
      ),
    );
    final all = await repo.listAll();
    expect(all, hasLength(2));
    expect(all.map((e) => e.bookUid), containsAll(['video/a', 'video/b']));
  });

  test('updatePlaylistJson round-trips per-episode positions', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/playlist/x'),
        title: Value('PL'),
        videoPath: Value(rootRegistry.toStored('/e0.mkv')),
        playlistJson: Value('[]'),
      ),
    );

    const String updated =
        '[{"title":"e0","path":"/e0.mkv","positionMs":8000},'
        '{"title":"e1","path":"/e1.mkv","positionMs":3000}]';
    await repo.updatePlaylistJson('video/playlist/x', updated);

    final row = await repo.getByBookUid('video/playlist/x');
    expect(row!.playlistJson, updated);
  });

  test(
    'per-episode position survives a playlistJson round-trip via repo',
    () async {
      // Mirrors the exit-flush path: VideoFushiPage._recordLocalProgress encodes the
      // updated _episodes back to playlistJson; on re-open _init reads
      // entry.positionMs and seeks there. This locks the persistence half.
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/playlist/p'),
          title: Value('PL'),
          videoPath: Value(rootRegistry.toStored('/e0.mkv')),
          playlistJson: Value(
            '[{"title":"e0","path":"/e0.mkv","positionMs":0},'
            '{"title":"e1","path":"/e1.mkv","positionMs":0}]',
          ),
        ),
      );

      // Simulate the exit flush of episode 1 at 42_500ms.
      const String flushed =
          '[{"title":"e0","path":"/e0.mkv","positionMs":0},'
          '{"title":"e1","path":"/e1.mkv","positionMs":42500}]';
      await repo.updatePlaylistJson('video/playlist/p', flushed);

      expect(
        (await repo.getByBookUid('video/playlist/p'))!.playlistJson,
        flushed,
      );
    },
  );

  test('clearWatchProgress 清行级四列并把互联 LWW 镜像键盖成「0 @ 现在」', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/ep2'),
        title: Value('EP2'),
        videoPath: Value(rootRegistry.toStored('/v/ep2.mkv')),
        currentEpisode: Value(3),
      ),
    );
    // 本机播放路径留下的进度 + 镜像键（video_fushi_page._recordLocalProgress 同形）。
    await repo.progress.putPosition(
      const VideoProgressKey('video/ep2'),
      positionMs: 2000,
      at: 5000,
    );
    await VideoProgressStore.of(db).markCompleted(
      'video/ep2',
      at: (DateTime(2026, 1, 1)).millisecondsSinceEpoch,
    );
    await setTestVideoPositionMs(db, 'video/ep2', 2000);
    await setTestVideoPositionAt(db, 'video/ep2', 5000);

    final int before = DateTime.now().millisecondsSinceEpoch;
    await repo.clearWatchProgress('video/ep2');

    final VideoBookRow row = (await db.getVideoBookByBookUid('video/ep2'))!;
    expect(row.lastPositionMs, 0);
    expect(row.lastPlayedAt, isNull);
    expect(row.completedAt, isNull);
    expect(row.currentEpisode, 0);
    expect(
      await testVideoPositionMs(db, 'video/ep2'),
      0,
      reason: '镜像位置也归零，否则 host 清单读到的还是旧进度',
    );
    expect(
      await testVideoPositionAt(db, 'video/ep2'),
      greaterThanOrEqualTo(before),
      reason:
          '时间戳必须盖成现在：LWW 里「清除」要严格新于 host 的旧进度才推得出去，'
          '留着 5000 下次同步就把刚清的进度原样灌回来',
    );
  });

  test('stampDelay round-trips the A/V delay (逐条播放设置，v183 F5b)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/d'),
        title: Value('D'),
        videoPath: Value(rootRegistry.toStored('/d.mp4')),
      ),
    );

    final VideoPlaybackSettingsStore settings = VideoPlaybackSettingsStore(db);
    // Default is no row (reads as 0); negative and positive both persist.
    expect((await settings.row('video/d'))?.delayMs, isNull);

    await settings.stampDelay('video/d', -350);
    expect((await settings.row('video/d'))!.delayMs, -350);

    await settings.stampDelay('video/d', 1200);
    expect((await settings.row('video/d'))!.delayMs, 1200);
  });

  test(
    'updateCollectionSubtitleDelayMs 给全体视频成员盖互联 LWW 戳（BUG-1620 系列级半边）',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      for (final String uid in <String>['video/m1', 'video/m2']) {
        await repo.saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value(uid),
            title: Value(uid),
            videoPath: Value(rootRegistry.toStored('/$uid.mp4')),
          ),
        );
      }
      final int cid = await db.createMediaCollection('Stamp Series');
      await db.upsertCollectionItemAt(cid, 'video', 'video/m1', 0);
      await db.upsertCollectionItemAt(cid, 'video', 'video/m2', 1);

      await repo.updateCollectionSubtitleDelayMs(cid, -777);

      expect((await db.getMediaCollectionById(cid))!.subtitleDelayMs, -777);
      for (final String uid in <String>['video/m1', 'video/m2']) {
        expect(
          ((await db.getVideoPlaybackSettings(uid))?.delayMs ?? 0),
          -777,
          reason: '系列级调轴对全体成员生效，须镜像进每个成员的互联 LWW 键空间',
        );
        expect(
          ((await db.getVideoPlaybackSettings(uid))?.delayAt ?? 0),
          greaterThan(0),
          reason: '无戳（0）会让本机系列级调轴永远输给对端旧戳、传不出去',
        );
      }

      // null（清除系列级）只清列、不动 prefs（成员 prefs 是「最后一次实际调轴」事实）。
      await repo.updateCollectionSubtitleDelayMs(cid, null);
      expect((await db.getMediaCollectionById(cid))!.subtitleDelayMs, isNull);
      expect(
        ((await db.getVideoPlaybackSettings('video/m1'))?.delayMs ?? 0),
        -777,
      );

      // 播放偏好泛化批：系列级音轨 / 副字幕调轴写入同样给全体成员盖戳。
      await repo.updateCollectionAudioTrackId(cid, '3');
      await repo.updateCollectionSecondarySubtitleDelayMs(cid, 250);
      for (final String uid in <String>['video/m1', 'video/m2']) {
        expect(
          ((await db.getVideoPlaybackSettings(uid))?.audioTrackId ?? ''),
          '3',
        );
        expect(
          ((await db.getVideoPlaybackSettings(uid))?.audioTrackAt ?? 0),
          greaterThan(0),
        );
        expect((await db.getVideoPlaybackSettings(uid))?.secondaryDelayMs, 250);
      }
      // 副字幕调轴清除（回跟随）也是带戳写：值空 + at 存活 → 清除跨设备收敛。
      await repo.updateCollectionSecondarySubtitleDelayMs(cid, null);
      expect(
        (await db.getVideoPlaybackSettings('video/m1'))?.secondaryDelayMs,
        isNull,
      );
      expect(
        ((await db.getVideoPlaybackSettings('video/m1'))?.secondaryDelayAt ??
            0),
        greaterThan(0),
        reason: '清除必须带戳，否则对端旧值在 LWW 里复活',
      );
    },
  );

  test('collection-level audio track + subtitle delay round-trip '
      '(schema v52, 同系列记忆)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);

    final int cid = await db.createMediaCollection(
      'シリーズ',
      collectionType: 'playlist',
    );

    // 无损迁移语义：新合集两列默认 NULL（系列内没人设过 → 加载回退各集 per-book）。
    final col0 = await repo.getMediaCollectionById(cid);
    expect(col0!.audioTrackId, isNull);
    expect(col0.subtitleDelayMs, isNull);

    // 系列级音轨写穿 + 读回（合集内任一集选轨即全系列共享）。
    await repo.updateCollectionAudioTrackId(cid, 'jpn-2');
    expect((await repo.getMediaCollectionById(cid))!.audioTrackId, 'jpn-2');

    // 系列级调轴写穿（负值 + 显式 0，0 区别于 null「没设过」）+ 读回。
    await repo.updateCollectionSubtitleDelayMs(cid, -1500);
    expect((await repo.getMediaCollectionById(cid))!.subtitleDelayMs, -1500);
    await repo.updateCollectionSubtitleDelayMs(cid, 0);
    expect((await repo.getMediaCollectionById(cid))!.subtitleDelayMs, 0);

    // 清回 NULL（加载回退 per-book / libmpv 默认 / 0）。
    await repo.updateCollectionAudioTrackId(cid, null);
    await repo.updateCollectionSubtitleDelayMs(cid, null);
    final colN = await repo.getMediaCollectionById(cid);
    expect(colN!.audioTrackId, isNull);
    expect(colN.subtitleDelayMs, isNull);
  });

  test(
    'deleteVideoBook removes the row AND its subtitle cue rows (BUG-276)',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/del'),
          title: Value('Del'),
          videoPath: Value(rootRegistry.toStored('/del.mp4')),
        ),
      );
      final cue = AudioCue()
        ..bookKey = 'video/del'
        ..chapterHref = 'video://default'
        ..sentenceIndex = 0
        ..textFragmentId = ''
        ..text = 'bye'
        ..startMs = 0
        ..endMs = 1000
        ..audioFileIndex = 0;
      await repo.saveCues(bookUid: 'video/del', cues: [cue]);
      // A second, unrelated video's cues must NOT be collaterally deleted.
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/other'),
          title: Value('Other'),
          videoPath: Value(rootRegistry.toStored('/other.mp4')),
        ),
      );
      final otherCue = AudioCue()
        ..bookKey = 'video/other'
        ..chapterHref = 'video://default'
        ..sentenceIndex = 0
        ..textFragmentId = ''
        ..text = 'stay'
        ..startMs = 0
        ..endMs = 1000
        ..audioFileIndex = 0;
      await repo.saveCues(bookUid: 'video/other', cues: [otherCue]);

      expect(await repo.loadCues('video/del'), hasLength(1));

      await repo.deleteVideoBook('video/del');

      expect(await repo.getByBookUid('video/del'), isNull);
      expect(
        await repo.loadCues('video/del'),
        isEmpty,
        reason: 'cue rows must be cleared, not orphaned',
      );
      // Sibling video untouched.
      expect((await repo.getByBookUid('video/other'))!.title, 'Other');
      expect(await repo.loadCues('video/other'), hasLength(1));
    },
  );

  test(
    'collectReferencedAssetPaths gathers covers + subtitles (BUG-276 GC set)',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/a'),
          title: Value('A'),
          videoPath: Value(rootRegistry.toStored('/a.mp4')),
          coverPath: Value(rootRegistry.toStored('/docs/video_covers/a.jpg')),
          subtitleSource: Value('/docs/video_subtitles/a.ass'),
        ),
      );
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/b'),
          title: Value('B'),
          videoPath: Value(rootRegistry.toStored('/b.mp4')),
          coverPath: Value(rootRegistry.toStored('/docs/video_covers/b.jpg')),
          // No subtitle source (embedded track only).
        ),
      );

      final refs = await repo.collectReferencedAssetPaths();
      expect(
        refs.covers,
        containsAll(<String>[
          '/docs/video_covers/a.jpg',
          '/docs/video_covers/b.jpg',
        ]),
      );
      expect(refs.subtitles, contains('/docs/video_subtitles/a.ass'));
      // null/empty values are not included.
      expect(refs.subtitles, hasLength(1));
    },
  );

  test(
    'collectReferencedAssetPaths(excludeBookUid) drops the deleted book\'s own '
    'refs (BUG-276 delete guard set)',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/keep'),
          title: Value('Keep'),
          videoPath: Value(rootRegistry.toStored('/keep.mp4')),
          coverPath: Value(
            rootRegistry.toStored('/docs/video_covers/keep.jpg'),
          ),
          subtitleSource: Value('/docs/video_subtitles/keep.ass'),
        ),
      );
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/del'),
          title: Value('Del'),
          videoPath: Value(rootRegistry.toStored('/del.mp4')),
          coverPath: Value(rootRegistry.toStored('/docs/video_covers/del.jpg')),
          subtitleSource: Value('/docs/video_subtitles/del.ass'),
        ),
      );

      // The delete path collects the "all OTHER books" reference set so the
      // deleted book's own paths don't accidentally protect themselves.
      final refs = await repo.collectReferencedAssetPaths(
        excludeBookUid: 'video/del',
      );
      expect(refs.covers, contains('/docs/video_covers/keep.jpg'));
      expect(refs.covers, isNot(contains('/docs/video_covers/del.jpg')));
      expect(refs.subtitles, contains('/docs/video_subtitles/keep.ass'));
      expect(refs.subtitles, isNot(contains('/docs/video_subtitles/del.ass')));
    },
  );

  test('database VACUUM after delete runs without error (BUG-276)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/vac'),
        title: Value('Vac'),
        videoPath: Value(rootRegistry.toStored('/vac.mp4')),
      ),
    );
    await repo.deleteVideoBook('video/vac');
    // The reclaim path calls VACUUM outside any transaction; assert it is a
    // valid statement against the real schema (catches "VACUUM inside
    // transaction" / syntax regressions).
    await db.customStatement('VACUUM');
    expect(await repo.listAll(), isEmpty);
  });

  test('updateTitle round-trips the playlist/video title (C 重命名)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/rename'),
        title: Value('Old Episode Filename'),
        videoPath: Value(rootRegistry.toStored('/e0.mkv')),
      ),
    );

    await repo.updateTitle('video/rename', '我的番剧系列');
    expect((await repo.getByBookUid('video/rename'))!.title, '我的番剧系列');

    // 其它列不被改名波及（只动 title）。
    expect(
      rootRegistry.resolveNullable(
        (await repo.getByBookUid('video/rename'))!.videoPath,
      ),
      '/e0.mkv',
    );
  });
  test('findByVideoPath returns the row referencing a physical file; '
      'isDuplicateVideoPath delegates to it (TODO-903 dedup source)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);

    // 库内导入的身份是 video/<basename>。
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/movie.mkv'),
        title: Value('Movie'),
        videoPath: Value(rootRegistry.toStored('/library/movie.mkv')),
      ),
    );

    // 按 videoPath 命中已导入行（外部「打开方式」据此复用旧 bookUid，不插第二行）。
    final hit = await repo.findByVideoPath('/library/movie.mkv');
    expect(hit, isNotNull);
    expect(hit!.bookUid, 'video/movie.mkv');
    expect(await repo.isDuplicateVideoPath('/library/movie.mkv'), isTrue);

    // 未入库路径无匹配。
    expect(await repo.findByVideoPath('/elsewhere/other.mkv'), isNull);
    expect(await repo.isDuplicateVideoPath('/elsewhere/other.mkv'), isFalse);

    // 空路径不匹配（守卫提前返回）。
    expect(await repo.findByVideoPath(''), isNull);
    expect(await repo.isDuplicateVideoPath(''), isFalse);

    // excludeBookUid 跳过自身：删除/自比对时该行不护住自己。
    expect(
      await repo.findByVideoPath(
        '/library/movie.mkv',
        excludeBookUid: 'video/movie.mkv',
      ),
      isNull,
    );
  });
  test('findByVideoPath normalizes both sides so Windows path variants of the '
      'same physical file dedup to one row (TODO-903 Windows dedup)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);

    // 库内导入存的是 file_picker 原始路径：Windows 反斜杠分隔符。
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/bar.mp4'),
        title: Value('Bar'),
        videoPath: Value(rootRegistry.toStored(r'D:\Foo\bar.mp4')),
      ),
    );

    // 外部「打开方式」argv 路径用正斜杠——归一后应命中同一行（不插第二行）。
    final forward = await repo.findByVideoPath('D:/Foo/bar.mp4');
    expect(forward, isNotNull);
    expect(forward!.bookUid, 'video/bar.mp4');
    expect(await repo.isDuplicateVideoPath('D:/Foo/bar.mp4'), isTrue);

    // 含冗余路径段（`.` / `..`）也归一命中同一行。
    final redundant = await repo.findByVideoPath('D:/Foo/./sub/../bar.mp4');
    expect(redundant, isNotNull);
    expect(redundant!.bookUid, 'video/bar.mp4');

    // 反向：库内存正斜杠、查询用反斜杠，同样命中（归一对称）。
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/baz.mkv'),
        title: Value('Baz'),
        videoPath: Value(rootRegistry.toStored('E:/Movies/baz.mkv')),
      ),
    );
    final back = await repo.findByVideoPath(r'E:\Movies\baz.mkv');
    expect(back, isNotNull);
    expect(back!.bookUid, 'video/baz.mkv');

    // 归一不折叠大小写（与 externalVideoBookUid 保持一致）：盘符大小写不同视为
    // 不同文件，不应误命中。
    expect(await repo.findByVideoPath('d:/Foo/bar.mp4'), isNull);
  });

  test('刮削清理 maintenance 阻止既有视频封面指针写入', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/cover-gate'),
        title: Value('Cover gate'),
        videoPath: Value(rootRegistry.toStored('/cover-gate.mkv')),
      ),
    );

    final VideoScrapeOperationLease lease =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    try {
      await expectLater(
        repo.updateCover(
          'video/cover-gate',
          rootRegistry.toStored('/must-not-be-written.jpg'),
        ),
        throwsA(isA<VideoScrapeMaintenanceActiveError>()),
      );
    } finally {
      lease.release();
    }

    expect((await repo.getByBookUid('video/cover-gate'))!.coverPath, isNull);
  });

  test('完整删除 operation 在 DB 删除与资源回收之间持续阻止 maintenance', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = _PausingDeleteVideoBookRepository(db);
    await repo.saveVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/delete-gate'),
        title: Value('Delete gate'),
        videoPath: Value(rootRegistry.toStored('/delete-gate.mkv')),
      ),
    );

    final Future<bool> deletion = repo.deleteVideoBookAndReclaimAssets(
      'video/delete-gate',
      scope: DeleteScope.syncEverywhere,
      compactDatabase: false,
    );
    await repo.rowDeleted.future;
    try {
      final VideoScrapeOperationLease? maintenance =
          VideoScrapeOperationGate.tryEnterMaintenance();
      maintenance?.release();
      expect(maintenance, isNull, reason: 'DB 行已删但资源尚未回收时，全量清理不得入场');
    } finally {
      repo.allowReclaim.complete();
    }

    expect(await deletion, isTrue);
    expect(await repo.getByBookUid('video/delete-gate'), isNull);
    final List<SyncDeletionTombstoneRow> tombstones = await db
        .getSyncDeletionTombstones();
    expect(
      tombstones.any(
        (SyncDeletionTombstoneRow row) =>
            row.mediaType == SyncTombstoneKind.video.dbValue &&
            row.itemKey == 'video/delete-gate',
      ),
      isTrue,
      reason: '组合 helper 必须透传 syncEverywhere scope',
    );
    final VideoScrapeOperationLease? maintenance =
        VideoScrapeOperationGate.tryEnterMaintenance();
    expect(maintenance, isNotNull);
    maintenance?.release();
  });

  group('deleteLocalFiles 连带 sidecar 外挂字幕（BUG-2565）', () {
    /// 在临时目录里摆一组「视频 + 它的外挂字幕」，返回目录。
    Future<Directory> seedEpisodes(List<String> fileNames) async {
      final Directory dir = await Directory.systemTemp.createTemp('fushi_del_');
      addTearDown(() => dir.delete(recursive: true));
      for (final String name in fileNames) {
        await File(p.join(dir.path, name)).writeAsString('x');
      }
      return dir;
    }

    test('删视频并勾「同时删除本地文件」→ 同名字幕跟着删，别的集一个不动', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final Directory dir = await seedEpisodes(<String>[
        'ep01.mkv',
        'ep01.srt',
        'ep01.ja.ass',
        'ep02.mkv',
        'ep02.srt',
      ]);

      for (final String ep in <String>['ep01', 'ep02']) {
        await repo.saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value('video/$ep'),
            title: Value(ep),
            videoPath: Value(
              rootRegistry.toStored(p.join(dir.path, '$ep.mkv')),
            ),
          ),
        );
      }

      final int deleted = await repo.deleteVideoBooksAndReclaimAssets(
        <String>['video/ep01'],
        deleteLocalFiles: true,
        compactDatabase: false,
      );

      expect(deleted, 1);
      expect(File(p.join(dir.path, 'ep01.mkv')).existsSync(), isFalse);
      expect(
        File(p.join(dir.path, 'ep01.srt')).existsSync(),
        isFalse,
        reason: 'BUG-2565：视频删了，旁边的外挂字幕不能留成孤儿',
      );
      expect(File(p.join(dir.path, 'ep01.ja.ass')).existsSync(), isFalse);
      expect(File(p.join(dir.path, 'ep02.mkv')).existsSync(), isTrue);
      expect(File(p.join(dir.path, 'ep02.srt')).existsSync(), isTrue);
    });

    test('没勾「同时删除本地文件」→ 视频与字幕一个都不删（老行为零变化）', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final Directory dir = await seedEpisodes(<String>[
        'ep01.mkv',
        'ep01.srt',
      ]);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/ep01'),
          title: const Value('ep01'),
          videoPath: Value(rootRegistry.toStored(p.join(dir.path, 'ep01.mkv'))),
        ),
      );

      await repo.deleteVideoBooksAndReclaimAssets(<String>[
        'video/ep01',
      ], compactDatabase: false);

      expect(File(p.join(dir.path, 'ep01.mkv')).existsSync(), isTrue);
      expect(File(p.join(dir.path, 'ep01.srt')).existsSync(), isTrue);
    });

    test('视频文件仍被另一行引用 → 视频与它的字幕都被护栏挡住', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final Directory dir = await seedEpisodes(<String>[
        'ep01.mkv',
        'ep01.srt',
      ]);
      // 同一个物理文件被两行引用（重复导入派生出第二身份）。
      for (final String uid in <String>['video/a', 'video/b']) {
        await repo.saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value(uid),
            title: Value(uid),
            videoPath: Value(
              rootRegistry.toStored(p.join(dir.path, 'ep01.mkv')),
            ),
          ),
        );
      }

      await repo.deleteVideoBooksAndReclaimAssets(
        <String>['video/a'],
        deleteLocalFiles: true,
        compactDatabase: false,
      );

      expect(File(p.join(dir.path, 'ep01.mkv')).existsSync(), isTrue);
      expect(
        File(p.join(dir.path, 'ep01.srt')).existsSync(),
        isTrue,
        reason: '视频本身都没删，它的字幕更不该动',
      );
    });

    test('幸存行手动挂着被删视频旁的字幕 → 该字幕保留', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final Directory dir = await seedEpisodes(<String>[
        'ep01.mkv',
        'ep01.srt',
        'ep02.mkv',
      ]);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/ep01'),
          title: const Value('ep01'),
          videoPath: Value(rootRegistry.toStored(p.join(dir.path, 'ep01.mkv'))),
        ),
      );
      // ep02 用的是 ep01 的字幕（用户手动挂的）。
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/ep02'),
          title: const Value('ep02'),
          videoPath: Value(rootRegistry.toStored(p.join(dir.path, 'ep02.mkv'))),
          subtitleSource: Value(p.join(dir.path, 'ep01.srt')),
        ),
      );

      await repo.deleteVideoBooksAndReclaimAssets(
        <String>['video/ep01'],
        deleteLocalFiles: true,
        compactDatabase: false,
      );

      expect(File(p.join(dir.path, 'ep01.mkv')).existsSync(), isFalse);
      expect(
        File(p.join(dir.path, 'ep01.srt')).existsSync(),
        isTrue,
        reason: '幸存行还在用这条字幕，护栏必须挡住',
      );
    });

    test('播放列表各集的字幕也跟着走', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final Directory dir = await seedEpisodes(<String>[
        'list.m3u8',
        'ep01.mkv',
        'ep01.ja.srt',
        'ep02.mkv',
        'ep02.ja.srt',
      ]);
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/list'),
          title: const Value('list'),
          videoPath: Value(
            rootRegistry.toStored(p.join(dir.path, 'list.m3u8')),
          ),
          playlistJson: Value(
            jsonEncode(<Map<String, String>>[
              <String, String>{
                'title': 'ep01',
                'path': p.join(dir.path, 'ep01.mkv'),
              },
              <String, String>{
                'title': 'ep02',
                'path': p.join(dir.path, 'ep02.mkv'),
              },
            ]),
          ),
        ),
      );

      await repo.deleteVideoBooksAndReclaimAssets(
        <String>['video/list'],
        deleteLocalFiles: true,
        compactDatabase: false,
      );

      expect(File(p.join(dir.path, 'ep01.ja.srt')).existsSync(), isFalse);
      expect(File(p.join(dir.path, 'ep02.ja.srt')).existsSync(), isFalse);
    });
  });

  group('原盘行删除回收任务根 disc_out 里的生成字幕', () {
    late EnginePaths previousPaths;
    late Directory root;

    setUp(() async {
      previousPaths = enginePaths;
      root = await Directory.systemTemp.createTemp('fushi_disc_out_');
      enginePaths = FixedEnginePaths(
        documents: Directory(p.join(root.path, 'docs')),
        support: Directory(p.join(root.path, 'support')),
        temp: Directory(p.join(root.path, 'tmp')),
      );
    });

    tearDown(() async {
      enginePaths = previousPaths;
      await root.delete(recursive: true);
    });

    Directory outDir(String member) => Directory(
      p.join(
        videoSubtitleJobsRootUnder(
          Directory(p.join(root.path, 'support')),
        ).path,
        'disc_out',
        videoSubtitleJobId(member),
      ),
    );

    Directory seedOut(String member) {
      final Directory dir = outDir(member)..createSync(recursive: true);
      File(p.join(dir.path, 'x.ja.srt')).writeAsStringSync('1');
      return dir;
    }

    test('蓝光 title（含各角度）与 DVD title 的产物随行删掉；幸存行引用的成员保留', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final String disc = p.join(root.path, 'discs', 'Movie');
      final String main = p.join(disc, 'BDMV', 'PLAYLIST', '00001.mpls');
      final String extra = p.join(disc, 'BDMV', 'PLAYLIST', '00002.mpls');
      final String dvd = dvdTitlePath(p.join(root.path, 'discs', 'Dvd'), 1);
      final Directory mainOut = seedOut(main);
      final Directory angleOut = seedOut(blurayAnglePath(main, 1));
      final Directory extraOut = seedOut(extra);
      final Directory dvdOut = seedOut(dvd);
      for (final (String uid, String path) in <(String, String)>[
        ('bd/main', main),
        ('bd/extra', extra),
        ('dvd/1', dvd),
      ]) {
        await repo.saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value(uid),
            title: Value(uid),
            videoPath: Value(rootRegistry.toStored(path)),
          ),
        );
      }

      final int deleted = await repo.deleteVideoBooksAndReclaimAssets(<String>[
        'bd/main',
        'dvd/1',
      ], compactDatabase: false);

      expect(deleted, 2);
      expect(mainOut.existsSync(), isFalse);
      expect(angleOut.existsSync(), isFalse, reason: '多角度 title 每个角度一个目录');
      expect(dvdOut.existsSync(), isFalse);
      expect(extraOut.existsSync(), isTrue, reason: '幸存行的产物不动');
    });
  });

  group('iOS 选择器导入副本随删除回收（BUG-2863）', () {
    late EnginePaths previousPaths;
    late Directory copyDir;
    late Directory userDir;

    setUp(() async {
      previousPaths = enginePaths;
      copyDir = await Directory.systemTemp.createTemp('fushi_picker_copy_');
      userDir = await Directory.systemTemp.createTemp('fushi_user_media_');
      enginePaths = _PickerCopyEnginePaths(previousPaths, copyDir);
    });

    tearDown(() async {
      enginePaths = previousPaths;
      await copyDir.delete(recursive: true);
      await userDir.delete(recursive: true);
    });

    Future<String> touch(Directory dir, String name) async {
      final File file = File(p.join(dir.path, name));
      await file.writeAsString('x');
      return file.path;
    }

    test('没勾「同时删除本地文件」也回收副本目录里的视频与同名字幕，原件不动', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final String copy = await touch(copyDir, 'ep01.mp4');
      final String copySub = await touch(copyDir, 'ep01.srt');
      final String original = await touch(userDir, 'ep02.mkv');
      final String originalSub = await touch(userDir, 'ep02.srt');
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/copy'),
          title: const Value('copy'),
          videoPath: Value(rootRegistry.toStored(copy)),
        ),
      );
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/original'),
          title: const Value('original'),
          videoPath: Value(rootRegistry.toStored(original)),
        ),
      );

      final int deleted = await repo.deleteVideoBooksAndReclaimAssets(<String>[
        'video/copy',
        'video/original',
      ], compactDatabase: false);

      expect(deleted, 2);
      expect(File(copy).existsSync(), isFalse);
      expect(File(copySub).existsSync(), isFalse);
      expect(File(original).existsSync(), isTrue);
      expect(File(originalSub).existsSync(), isTrue);
    });

    test('副本仍被幸存行引用 → 保留', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final String copy = await touch(copyDir, 'shared.mp4');
      for (final String uid in <String>['video/a', 'video/b']) {
        await repo.saveVideoBook(
          VideoBooksCompanion(
            bookUid: Value(uid),
            title: Value(uid),
            videoPath: Value(rootRegistry.toStored(copy)),
          ),
        );
      }

      await repo.deleteVideoBooksAndReclaimAssets(<String>[
        'video/a',
      ], compactDatabase: false);

      expect(File(copy).existsSync(), isTrue);
    });

    test('keepLocalFiles 里的副本（已转交音乐库，BUG-4175）→ 保留', () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      final String copy = await touch(copyDir, 'drama.flac');
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: const Value('video/drama'),
          title: const Value('drama'),
          videoPath: Value(rootRegistry.toStored(copy)),
        ),
      );

      final int deleted = await repo.deleteVideoBooksAndReclaimAssets(
        <String>['video/drama'],
        compactDatabase: false,
        keepLocalFiles: <String>[copy],
      );

      expect(deleted, 1);
      expect(File(copy).existsSync(), isTrue);
    });

    test('isPickerImportCopyPath 只认严格位于副本目录之内的本地路径', () {
      final String root = copyDir.path;
      final List<String> roots = <String>[root];
      expect(isPickerImportCopyPath(p.join(root, 'a.mp4'), roots), isTrue);
      expect(
        isPickerImportCopyPath(p.join(root, 'sub', 'a.mp4'), roots),
        isTrue,
      );
      expect(isPickerImportCopyPath(root, roots), isFalse);
      expect(
        isPickerImportCopyPath('${root}2${p.separator}a.mp4', roots),
        isFalse,
      );
      expect(isPickerImportCopyPath('https://host/a.mp4', roots), isFalse);
      expect(
        isPickerImportCopyPath(p.join(root, 'a.mp4'), const <String>[]),
        isFalse,
      );
    });
  });
}

/// 模拟 iOS：选择器把文件拷进 [copyDir]；其余根委派原装配。
class _PickerCopyEnginePaths extends EnginePaths {
  const _PickerCopyEnginePaths(this.inner, this.copyDir);

  final EnginePaths inner;
  final Directory copyDir;

  @override
  Future<Directory> documentsRootDirectory() => inner.documentsRootDirectory();

  @override
  Future<Directory> supportRootDirectory() => inner.supportRootDirectory();

  @override
  Future<Directory> tempRootDirectory() => inner.tempRootDirectory();

  @override
  Future<List<Directory>> pickerImportCopyDirectories() async => <Directory>[
    copyDir,
  ];
}
