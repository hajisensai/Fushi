import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/remote_auto_cover.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/youtube_metadata_backfill.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 最小合法 JPEG 字节（FF D8 FF ... FF D9），供离线封面下载替身写盘。
List<int> _fakeJpegBytes() => <int>[
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  0x00,
  0x10,
  0x4A,
  0x46,
  0x49,
  0x46,
  0x00,
  0x01,
  0x01,
  0x00,
  0x00,
  0x01,
  0xFF,
  0xD9,
];

void main() {
  group('youtubeFallbackTitle & isYoutubePlaceholderTitle', () {
    const String watchUrl = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
    const String shortUrl = 'https://youtu.be/dQw4w9WgXcQ?si=abc';
    const String shortsUrl = 'https://www.youtube.com/shorts/dQw4w9WgXcQ';

    test('YouTube URL 统一派生 11 位 videoId 作为离线兜底标题', () {
      expect(youtubeFallbackTitle(watchUrl), 'dQw4w9WgXcQ');
      expect(youtubeFallbackTitle(shortUrl), 'dQw4w9WgXcQ');
      expect(youtubeFallbackTitle(shortsUrl), 'dQw4w9WgXcQ');
      expect(youtubeFallbackTitle('https://www.youtube.com/'), isNull);
      expect(youtubeFallbackTitle('https://cdn.example.com/movie.mp4'), isNull);
    });

    test('识别全部占位标题形态，且不误伤用户改名或真实标题', () {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      for (final String placeholder in <String>[
        '',
        '   ',
        'dQw4w9WgXcQ',
        'watch',
        uid,
        watchUrl,
        'YouTube · dQw4w9WgXcQ',
        'youtube.com · dQw4w9WgXcQ',
        'youtu.be · dQw4w9WgXcQ',
        'YouTube',
        'youtube',
        'youtube.com',
        'www.youtube.com',
        'youtu.be',
      ]) {
        expect(
          isYoutubePlaceholderTitle(placeholder, watchUrl, bookUid: uid),
          isTrue,
          reason: 'placeholder="$placeholder"',
        );
      }

      for (final String custom in <String>[
        'Never Gonna Give You Up',
        '日语听力练习 第1回',
        'Watch Later Clip',
        'YouTube 讲座笔记',
        'dQw4w9WgXcQ 精华版',
      ]) {
        expect(
          isYoutubePlaceholderTitle(custom, watchUrl, bookUid: uid),
          isFalse,
          reason: 'custom="$custom"',
        );
      }

      // 非 YouTube 视频恒 false。
      expect(
        isYoutubePlaceholderTitle('watch', 'https://cdn.example.com/watch.mp4'),
        isFalse,
      );
      expect(
        isYoutubePlaceholderTitle(
          '81234567',
          'https://www.netflix.com/watch/81234567',
        ),
        isFalse,
      );
    });
  });

  group('youtubeMetadataBackfillCooldown', () {
    test('指数退避并在上限封顶', () {
      expect(
        youtubeMetadataBackfillCooldown(1),
        kYoutubeMetadataBackfillInitialBackoff,
      );
      expect(youtubeMetadataBackfillCooldown(2), const Duration(minutes: 10));
      expect(youtubeMetadataBackfillCooldown(3), const Duration(minutes: 20));
      expect(youtubeMetadataBackfillCooldown(4), const Duration(minutes: 40));
      expect(
        youtubeMetadataBackfillCooldown(20),
        kYoutubeMetadataBackfillMaxBackoff,
      );
      expect(
        youtubeMetadataBackfillCooldown(99),
        kYoutubeMetadataBackfillMaxBackoff,
      );
    });
  });

  group('YoutubeMetadataBackfill', () {
    late Directory tmp;
    late Directory coversDir;
    late FushiDatabase db;
    late VideoBookRepository repo;
    late DateTime now;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_yt_backfill_test_');
      coversDir = Directory(p.join(tmp.path, 'video_covers'))..createSync();
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      repo = VideoBookRepository(db);
      now = DateTime.utc(2027, 1, 2, 12, 0, 0);
    });

    tearDown(() async {
      YoutubeMetadataBackfill.release(db);
      VideoLibraryProjection.release(db);
      await db.close();
      CoverMetaStore.debugResetForTesting();
      VideoCoverMutationGate.debugResetForTesting();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    Future<void> seedVideo({
      required String bookUid,
      required String title,
      required String path,
      String? coverPath,
    }) async {
      await VideoLibraryIntake(
        db,
      ).admitRemoteReferences(<RemoteVideoReferenceAdmission>[
        RemoteVideoReferenceAdmission(
          path: path,
          identity: VideoUidIdentity(bookUid),
          prepare: videoRowDraft(
            VideoRowDraft(
              title: title,
              fields: VideoBooksCompanion(
                coverPath: Value<StoredPath?>(
                  rootRegistry.toStoredNullable(coverPath),
                ),
              ),
            ),
          ),
        ),
      ]);
    }

    VideoCoverDownloader fakeDownloader({
      required bool Function(String coverUrl) succeeds,
      List<String>? calls,
    }) => ({required String coverUrl, required String outputPath}) async {
      calls?.add(coverUrl);
      if (!succeeds(coverUrl)) return null;
      final File out = File(outputPath);
      await out.parent.create(recursive: true);
      await out.writeAsBytes(_fakeJpegBytes());
      return out.path;
    };

    test('断网占位条目在恢复后补取真实标题与封面，并经 VideoLibraryProjection 推送刷新', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);

      // 同时塞一条旧版残留 "watch" 标题条目，验证旧数据也能补取。
      const String legacyUid = 'video/stream/yt:9bZkp7q19f0';
      const String legacyUrl = 'https://www.youtube.com/watch?v=9bZkp7q19f0';
      await seedVideo(bookUid: legacyUid, title: 'watch', path: legacyUrl);

      // 塞一条非 YouTube 流媒体，验证不会被误触。
      await seedVideo(
        bookUid: 'video/stream/deadbeef0001',
        title: 'watch',
        path: 'https://cdn.example.com/watch.mp4',
      );

      final List<VideoLibrarySnapshot> snapshots = <VideoLibrarySnapshot>[];
      final StreamSubscription<VideoLibrarySnapshot> sub =
          VideoLibraryProjection.of(
            db,
          ).watch(differs: anyVideoBookFieldDiffers).listen(snapshots.add);
      addTearDown(sub.cancel);
      await VideoLibraryProjection.of(db).current();

      final List<String> metadataCalls = <String>[];
      final List<String> downloadCalls = <String>[];
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String targetUrl) async {
          metadataCalls.add(targetUrl);
          if (targetUrl == url) {
            return const YoutubeMetadata(
              title: 'Never Gonna Give You Up',
              thumbnailUrl:
                  'https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg',
            );
          }
          return const YoutubeMetadata(
            title: 'Gangnam Style',
            thumbnailUrl:
                'https://i.ytimg.com/vi/9bZkp7q19f0/maxresdefault.jpg',
          );
        },
        // 模拟 maxresdefault 404 时自动退到 mqdefault。
        downloadCover: fakeDownloader(
          succeeds: (String coverUrl) =>
              coverUrl.contains('dQw4w9WgXcQ') ||
              coverUrl.endsWith('/mqdefault.jpg'),
          calls: downloadCalls,
        ),
      );

      final YoutubeMetadataBackfillReport report = await backfill.runOnce();
      expect(report.attempted, 2);
      expect(report.titlesUpdated, 2);
      expect(report.coversUpdated, 2);
      expect(report.failed, 0);
      expect(metadataCalls, <String>[url, legacyUrl]);
      // legacy 条目先试 maxresdefault 失败后自动退到 mqdefault。
      expect(
        downloadCalls,
        contains('https://i.ytimg.com/vi/9bZkp7q19f0/mqdefault.jpg'),
      );

      final VideoBookRow updated = (await repo.getByBookUid(uid))!;
      expect(updated.title, 'Never Gonna Give You Up');
      final String coverPath = rootRegistry.localPathOrEmpty(updated.coverPath);
      expect(coverPath, isNotEmpty);
      expect(File(coverPath).existsSync(), isTrue);
      expect(
        (await CoverMetaStore(coversDir).get(uid))?.origin,
        CoverOrigin.autoFrame,
      );

      final VideoBookRow legacyUpdated = (await repo.getByBookUid(legacyUid))!;
      expect(legacyUpdated.title, 'Gangnam Style');
      expect(
        File(
          rootRegistry.localPathOrEmpty(legacyUpdated.coverPath),
        ).existsSync(),
        isTrue,
      );

      // 非 YouTube 条目纹丝不动。
      final VideoBookRow nonYt = (await repo.getByBookUid(
        'video/stream/deadbeef0001',
      ))!;
      expect(nonYt.title, 'watch');
      expect(nonYt.coverPath, isNull);

      // 读缓存已收到持久化更新并刷新。
      final VideoLibrarySnapshot latest = await VideoLibraryProjection.of(
        db,
      ).current();
      expect(latest.byUid[uid]?.title, 'Never Gonna Give You Up');
      expect(snapshots.last.byUid[uid]?.title, 'Never Gonna Give You Up');
    });

    test('失败后进入指数退避冷却：冷却期内不重复请求，跨实例重启仍记住冷却，过冷却后补取成功', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);

      bool online = false;
      int fetchCount = 0;

      YoutubeMetadataBackfill createService() => YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        initialBackoff: const Duration(minutes: 5),
        maxBackoff: const Duration(hours: 24),
        fetchMetadata: (String _) async {
          fetchCount++;
          if (!online) throw const SocketException('offline');
          return const YoutubeMetadata(
            title: 'Recovered Title',
            thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
          );
        },
        downloadCover: fakeDownloader(succeeds: (_) => online),
      );

      final YoutubeMetadataBackfill first = createService();

      // 第 1 次失败（t=0）：冷却 5 分钟。
      final YoutubeMetadataBackfillReport r1 = await first.runOnce();
      expect(r1.attempted, 1);
      expect(r1.failed, 1);
      expect(fetchCount, 1);
      expect(first.debugFailures[uid]?.attempts, 1);

      // t=1m、t=4m59s：冷却期内再次打开/刷新不重复请求。
      now = now.add(const Duration(minutes: 1));
      final YoutubeMetadataBackfillReport r2 = await first.runOnce();
      expect(r2.attempted, 0);
      expect(r2.skippedCooldown, 1);
      expect(fetchCount, 1);

      now = now.add(const Duration(minutes: 3, seconds: 59));
      final YoutubeMetadataBackfillReport r3 = await first.runOnce();
      expect(r3.attempted, 0);
      expect(r3.skippedCooldown, 1);
      expect(fetchCount, 1);

      // 模拟重启新建服务实例：仍在冷却期内，持久化账本继续拦住请求。
      final YoutubeMetadataBackfill restarted = createService();
      final YoutubeMetadataBackfillReport rRestart = await restarted.runOnce();
      expect(rRestart.attempted, 0);
      expect(rRestart.skippedCooldown, 1);
      expect(fetchCount, 1);

      // t=5m：冷却期满，允许第 2 次尝试（仍离线 → 失败，退避翻倍至 10 分钟）。
      now = now.add(const Duration(seconds: 1));
      final YoutubeMetadataBackfillReport r4 = await restarted.runOnce();
      expect(r4.attempted, 1);
      expect(r4.failed, 1);
      expect(fetchCount, 2);
      expect(restarted.debugFailures[uid]?.attempts, 2);

      // t=14m59s：第 2 次失败的 10 分钟冷却未满，仍跳过。
      now = now.add(const Duration(minutes: 9, seconds: 59));
      final YoutubeMetadataBackfillReport r5 = await restarted.runOnce();
      expect(r5.attempted, 0);
      expect(r5.skippedCooldown, 1);
      expect(fetchCount, 2);

      // t=15m：网络恢复且冷却期满，第 3 次成功并清空失败记录。
      now = now.add(const Duration(seconds: 1));
      online = true;
      final YoutubeMetadataBackfillReport r6 = await restarted.runOnce();
      expect(r6.attempted, 1);
      expect(r6.titlesUpdated, 1);
      expect(r6.coversUpdated, 1);
      expect(r6.failed, 0);
      expect(fetchCount, 3);
      expect(restarted.debugFailures, isEmpty);
      expect(await db.getPref(kYoutubeMetadataBackfillBackoffPrefKey), isNull);

      final VideoBookRow row = (await repo.getByBookUid(uid))!;
      expect(row.title, 'Recovered Title');
      expect(row.coverPath, isNotNull);
    });

    test('绝不覆盖用户改过的标题；仅缺封面时保留自定义标题并只补齐封面', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);
      // 用户手动重命名。
      await repo.updateTitle(uid, '我的自定义日语课');

      int metadataFetchCalls = 0;
      int thumbnailResolveCalls = 0;
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String _) async {
          metadataFetchCalls++;
          return const YoutubeMetadata(
            title: 'Remote YouTube Title That Must Not Overwrite',
            thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
          );
        },
        resolveThumbnailUrl: (String videoId) async {
          thumbnailResolveCalls++;
          return youtubeHdThumbnailUrl(videoId);
        },
        downloadCover: fakeDownloader(succeeds: (_) => true),
      );

      final YoutubeMetadataBackfillReport report = await backfill.runOnce();
      expect(report.attempted, 1);
      expect(report.titlesUpdated, 0);
      expect(report.coversUpdated, 1);
      expect(report.failed, 0);
      // 仅缺封面时直接取缩略图，不必打 innertube 拉标题。
      expect(metadataFetchCalls, 0);
      expect(thumbnailResolveCalls, 1);

      final VideoBookRow row = (await repo.getByBookUid(uid))!;
      expect(row.title, '我的自定义日语课', reason: '用户自定义标题绝不被覆盖');
      expect(
        File(rootRegistry.localPathOrEmpty(row.coverPath)).existsSync(),
        isTrue,
        reason: '缺失的封面已补齐',
      );

      // 标题和封面都齐全后再次触发：零网络请求。
      final YoutubeMetadataBackfillReport second = await backfill.runOnce();
      expect(second.attempted, 0);
      expect(metadataFetchCalls, 0);
      expect(thumbnailResolveCalls, 1);
    });

    test('补取在途期间用户手动改名：落库重读不覆盖用户新标题，仍补齐封面', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);

      final Completer<YoutubeMetadata> fetchGate = Completer<YoutubeMetadata>();
      final Completer<void> fetchStarted = Completer<void>();

      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String _) {
          fetchStarted.complete();
          return fetchGate.future;
        },
        downloadCover: fakeDownloader(succeeds: (_) => true),
      );

      final Future<YoutubeMetadataBackfillReport> running = backfill.runOnce();
      await fetchStarted.future;

      // 在网络请求在途期间，用户手动改名。
      await repo.updateTitle(uid, '在途期间手改的标题');

      fetchGate.complete(
        const YoutubeMetadata(
          title: 'Stale Fetched Title',
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        ),
      );

      final YoutubeMetadataBackfillReport report = await running;
      expect(report.titlesUpdated, 0);
      expect(report.coversUpdated, 1);
      expect(report.failed, 0);

      final VideoBookRow row = (await repo.getByBookUid(uid))!;
      expect(row.title, '在途期间手改的标题');
      expect(row.coverPath, isNotNull);
    });

    /// 第 [i] 条占位条目的 11 位视频 id。
    String idAt(int i) => 'vid${i.toString().padLeft(8, '0')}';
    String uidAt(int i) => 'video/stream/yt:${idAt(i)}';
    String urlAt(int i) => 'https://www.youtube.com/watch?v=${idAt(i)}';
    Future<void> seedPlaceholder(int i) =>
        seedVideo(bookUid: uidAt(i), title: idAt(i), path: urlAt(i));

    test('多条目重叠触发：同一时刻只有一个请求，每条只请求一次', () async {
      const int count = 12;
      for (int i = 0; i < count; i++) {
        await seedPlaceholder(i);
      }
      final List<String> calls = <String>[];
      int active = 0;
      int peak = 0;
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String url) async {
          calls.add(url);
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(
            Duration(milliseconds: url == urlAt(1) ? 60 : 8),
          );
          active--;
          return YoutubeMetadata(
            title: 'Title of $url',
            thumbnailUrl: 'https://i.ytimg.com/vi/x/mqdefault.jpg',
          );
        },
        downloadCover: fakeDownloader(succeeds: (_) => true),
      );

      for (int i = 0; i < 6; i++) {
        backfill.trigger();
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      await backfill.idle;

      expect(peak, 1);
      expect(
        calls,
        unorderedEquals(<String>[for (int i = 0; i < count; i++) urlAt(i)]),
      );
    });

    test('一轮在跑时的触发合并成紧接着的一轮，期间新加的条目由它补上', () async {
      await seedPlaceholder(0);
      final Completer<void> started = Completer<void>();
      final Completer<void> release = Completer<void>();
      final List<String> calls = <String>[];
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String url) async {
          calls.add(url);
          if (!started.isCompleted) started.complete();
          await release.future;
          return YoutubeMetadata(
            title: 'Title of $url',
            thumbnailUrl: 'https://i.ytimg.com/vi/x/mqdefault.jpg',
          );
        },
        downloadCover: fakeDownloader(succeeds: (_) => true),
      );

      final Future<YoutubeMetadataBackfillReport> first = backfill.runOnce();
      await started.future;
      await seedPlaceholder(1);
      final Future<YoutubeMetadataBackfillReport> second = backfill.runOnce();
      final Future<YoutubeMetadataBackfillReport> third = backfill.runOnce();
      release.complete();

      expect((await first).attempted, 1);
      final YoutubeMetadataBackfillReport merged = await second;
      expect(merged.attempted, 1);
      expect(identical(merged, await third), isTrue, reason: '两次请求并成一轮');
      expect(calls, <String>[urlAt(0), urlAt(1)]);
    });

    test('轮到某条时按当前行判断：排队期间别处已补好的条目不再请求', () async {
      await seedPlaceholder(0);
      await seedPlaceholder(1);
      final List<String> calls = <String>[];
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String url) async {
          calls.add(url);
          // 补第一条期间，另一条被别的入口（播放页、刮削）补好了。
          final String other = url == urlAt(0) ? uidAt(1) : uidAt(0);
          final File cover = File(p.join(coversDir.path, 'other.jpg'));
          await cover.writeAsBytes(_fakeJpegBytes());
          await repo.updateTitle(other, 'Filled Elsewhere');
          await repo.updateCover(other, rootRegistry.toStored(cover.path));
          return const YoutubeMetadata(
            title: 'Fetched',
            thumbnailUrl: 'https://i.ytimg.com/vi/x/mqdefault.jpg',
          );
        },
        downloadCover: fakeDownloader(succeeds: (_) => true),
      );

      final YoutubeMetadataBackfillReport report = await backfill.runOnce();
      expect(calls, hasLength(1));
      expect(report.attempted, 1);
    });

    test('主动刷新清掉失败冷却立即重试，并进在跑那轮之后也一样；自动触发仍受冷却限制', () async {
      await seedPlaceholder(0);
      bool online = false;
      int calls = 0;
      final Completer<void> seventh = Completer<void>();
      Completer<void>? hold;
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String url) async {
          calls++;
          if (calls == 7) seventh.complete();
          final bool reachable = online;
          await hold?.future;
          if (!reachable) throw const SocketException('offline');
          return const YoutubeMetadata(
            title: 'Recovered',
            thumbnailUrl: 'https://i.ytimg.com/vi/x/mqdefault.jpg',
          );
        },
        downloadCover: fakeDownloader(succeeds: (_) => online),
      );

      // 连续失败把冷却推到很长。
      for (int i = 0; i < 6; i++) {
        await backfill.runOnce();
        now = now.add(const Duration(hours: 24));
      }
      now = now.subtract(const Duration(hours: 24));
      expect(backfill.debugFailures[uidAt(0)]!.attempts, 6);
      expect(calls, 6);

      backfill.trigger();
      await backfill.idle;
      expect(calls, 6, reason: '自动触发保留失败间隔');

      // 主动刷新真的发出请求；它在途时网络恢复、用户又刷新一次。
      hold = Completer<void>();
      backfill.trigger(retryFailed: true);
      await seventh.future;
      backfill.trigger();
      backfill.trigger(retryFailed: true);
      online = true;
      hold.complete();
      await backfill.idle;

      expect(calls, 8);
      expect((await repo.getByBookUid(uidAt(0)))!.title, 'Recovered');
      expect(backfill.debugFailures, isEmpty);
      expect(await db.getPref(kYoutubeMetadataBackfillBackoffPrefKey), isNull);
    });

    test('封面在封面门外下载，下载期间用户手选的封面不被覆盖', () async {
      await seedPlaceholder(0);
      final Completer<void> downloading = Completer<void>();
      final Completer<void> release = Completer<void>();
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String _) async => const YoutubeMetadata(
          title: 'Title',
          thumbnailUrl: 'https://i.ytimg.com/vi/x/mqdefault.jpg',
        ),
        downloadCover:
            ({required String coverUrl, required String outputPath}) async {
              downloading.complete();
              await release.future;
              await File(outputPath).writeAsBytes(_fakeJpegBytes());
              return outputPath;
            },
      );

      final Future<YoutubeMetadataBackfillReport> running = backfill.runOnce();
      await downloading.future;
      expect(VideoCoverMutationGate.debugIsIdle, isTrue);

      // 门没被占：手选封面立刻就能写。
      final File manual = File(p.join(coversDir.path, 'manual.jpg'));
      await VideoCoverMutationGate.runExclusive(() async {
        await manual.writeAsBytes(_fakeJpegBytes());
        await repo.updateCover(uidAt(0), rootRegistry.toStored(manual.path));
        await CoverMetaStore(
          coversDir,
        ).set(uidAt(0), const CoverMeta(origin: CoverOrigin.manual));
      });
      release.complete();

      final YoutubeMetadataBackfillReport report = await running;
      expect(report.coversUpdated, 0);
      expect(report.failed, 0);
      expect(
        rootRegistry.localPathOrEmpty(
          (await repo.getByBookUid(uidAt(0)))!.coverPath,
        ),
        manual.path,
      );
      expect(
        coversDir.listSync().whereType<File>().where(
          (File f) => p.basename(f.path).contains('.tmp.'),
        ),
        isEmpty,
        reason: '没发布的暂存封面要删掉',
      );
    });

    test('暂存封面删不掉（被别的进程占用）：不抛错、不中断，操作门照常放开', () async {
      await seedPlaceholder(0);
      RandomAccessFile? held;
      try {
        await downloadAndCommitAutoVideoCover(
          db,
          bookUid: uidAt(0),
          coverUrls: <String>['https://i.ytimg.com/vi/x/mqdefault.jpg'],
          coversDir: coversDir,
          stillWanted: (VideoBookRow _) => true,
          download:
              ({required String coverUrl, required String outputPath}) async {
                await File(outputPath).writeAsBytes(_fakeJpegBytes());
                // Windows：开着的文件改不了名也删不掉；POSIX：目录只读时同样。
                if (Platform.isWindows) {
                  held = await File(outputPath).open();
                } else {
                  Process.runSync('chmod', <String>['555', coversDir.path]);
                }
                return outputPath;
              },
        );
      } finally {
        await held?.close();
        if (!Platform.isWindows) {
          Process.runSync('chmod', <String>['755', coversDir.path]);
        }
      }
      final VideoScrapeOperationLease? maintenance =
          VideoScrapeOperationGate.tryEnterMaintenance();
      expect(maintenance, isNotNull, reason: '普通 lease 没还，清理刮削资料永远进不去');
      maintenance!.release();
    });

    test('部分成功（标题成功、封面下载失败）：立即保留标题并进入冷却，过冷却后只补封面', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);

      bool coverOnline = false;
      int metadataCalls = 0;
      int thumbResolveCalls = 0;
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String _) async {
          metadataCalls++;
          return const YoutubeMetadata(
            title: 'Saved First Try',
            thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
          );
        },
        resolveThumbnailUrl: (String videoId) async {
          thumbResolveCalls++;
          return youtubeThumbnailUrl(videoId);
        },
        downloadCover: fakeDownloader(succeeds: (_) => coverOnline),
      );

      final YoutubeMetadataBackfillReport r1 = await backfill.runOnce();
      expect(r1.titlesUpdated, 1);
      expect(r1.coversUpdated, 0);
      expect(r1.failed, 1);
      expect((await repo.getByBookUid(uid))!.title, 'Saved First Try');

      // 冷却期内不重试封面。
      now = now.add(const Duration(minutes: 2));
      expect((await backfill.runOnce()).skippedCooldown, 1);

      // 过冷却后封面网络恢复：不再重拉 metadata，只补封面。
      now = now.add(const Duration(minutes: 4));
      coverOnline = true;
      final YoutubeMetadataBackfillReport r2 = await backfill.runOnce();
      expect(r2.titlesUpdated, 0);
      expect(r2.coversUpdated, 1);
      expect(r2.failed, 0);
      expect(metadataCalls, 1);
      expect(thumbResolveCalls, 1);
      expect((await repo.getByBookUid(uid))!.coverPath, isNotNull);
    });

    test('受保护封面来源（manual）不被覆盖：仍补取占位标题、不写封面且不记失败', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);
      await CoverMetaStore(
        coversDir,
      ).set(uid, const CoverMeta(origin: CoverOrigin.manual));

      int downloadCalls = 0;
      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String _) async => const YoutubeMetadata(
          title: 'Title With Protected Cover',
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        ),
        downloadCover:
            ({required String coverUrl, required String outputPath}) async {
              downloadCalls++;
              return outputPath;
            },
      );

      final YoutubeMetadataBackfillReport report = await backfill.runOnce();
      expect(report.titlesUpdated, 1);
      expect(report.coversUpdated, 0);
      expect(report.failed, 0);
      expect(downloadCalls, 0);
      expect(
        (await repo.getByBookUid(uid))!.title,
        'Title With Protected Cover',
      );
      expect((await repo.getByBookUid(uid))!.coverPath, isNull);
    });

    test('刮削资料清理持门时跳过封面写入且不计失败冷却，标题仍照常补取', () async {
      const String uid = 'video/stream/yt:dQw4w9WgXcQ';
      const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
      await seedVideo(bookUid: uid, title: 'dQw4w9WgXcQ', path: url);

      final VideoScrapeOperationLease maintenance =
          VideoScrapeOperationGate.tryEnterMaintenance()!;
      addTearDown(maintenance.release);

      final YoutubeMetadataBackfill backfill = YoutubeMetadataBackfill(
        db,
        coversDirectory: () async => coversDir,
        clock: () => now,
        fetchMetadata: (String _) async => const YoutubeMetadata(
          title: 'Title During Maintenance',
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        ),
        resolveThumbnailUrl: (String id) async => youtubeThumbnailUrl(id),
        downloadCover: fakeDownloader(succeeds: (_) => true),
      );

      final YoutubeMetadataBackfillReport r1 = await backfill.runOnce();
      expect(r1.titlesUpdated, 1);
      expect(r1.coversUpdated, 0);
      expect(r1.failed, 0);
      expect(backfill.debugFailures, isEmpty);

      // 维护释放后立即可补齐封面，无冷却阻塞。
      maintenance.release();
      final YoutubeMetadataBackfillReport r2 = await backfill.runOnce();
      expect(r2.coversUpdated, 1);
      expect(r2.failed, 0);
    });

    test('youtube_metadata_backfill.dart 不做同步文件 IO', () {
      final String src = File(
        'lib/media/video/youtube_metadata_backfill.dart',
      ).readAsStringSync();
      expect(src, isNot(matches(RegExp(r'\b\w+Sync\('))));
    });
  });
}
