// tests-for-changes: packages/fushi_engine/lib/media/video/youtube_metadata_backfill.dart
// tests-for-changes: packages/fushi_engine/lib/media/video/youtube_source_resolver.dart
// tests-for-changes: fushi/lib/src/media/video/video_import_dialog.dart
// tests-for-changes: fushi/lib/src/media/video/web_video_sites.dart
// tests-for-changes: fushi/lib/src/media/video/subtitle/subtitle_generate_link_launch.dart
// tests-for-changes: fushi/lib/src/pages/implementations/home_video_page.dart
// tests-for-changes: fushi/lib/src/pages/implementations/video_library_shell.dart
// tests-for-changes: fushi/lib/src/prefs/app_pref_keys.dart
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart'
    show StreamVideoUrlImport, StreamVideoUrlImporter;
import 'package:fushi/src/media/video/web_video_sites.dart'
    show
        ensureWebVideoEpisodeBook,
        refreshWebVideoEpisodeBook,
        webVideoEpisodeTitleIsPlaceholder;
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kYoutubeMetadataBackfillBackoffPref;
import 'package:fushi/src/prefs/fushi_pref_registry.dart'
    show kFushiPrefRegistry;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin;
import 'package:fushi_engine/media/video/stream_video_sync.dart'
    show streamVideoAdmission;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show downloadVideoCoverToPath;
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/youtube_metadata_backfill.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/fake_image_bytes.dart';
import '../../helpers/source_guard.dart';

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_yt_backfill_flow_pp_',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => switch (call.method) {
        'getApplicationDocumentsDirectory' => p.join(
          pathProviderDir.path,
          'documents',
        ),
        'getTemporaryDirectory' => p.join(pathProviderDir.path, 'tmp'),
        'getApplicationSupportDirectory' => p.join(
          pathProviderDir.path,
          'support',
        ),
        _ => pathProviderDir.path,
      },
    );
  });

  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (pathProviderDir.existsSync()) {
      try {
        pathProviderDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  late FushiDatabase db;
  late VideoBookRepository repo;
  late Directory coversDir;
  late DateTime now;

  setUp(() async {
    AppPaths.debugResetDocumentsLayoutCache();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = VideoBookRepository(db);
    coversDir = await AppPaths.videoCoversDirectory();
    if (coversDir.existsSync()) coversDir.deleteSync(recursive: true);
    await coversDir.create(recursive: true);
    now = DateTime.utc(2027, 1, 2, 12, 0, 0);
  });

  tearDown(() async {
    YoutubeMetadataBackfill.release(db);
    VideoLibraryProjection.release(db);
    await db.close();
    CoverMetaStore.debugResetForTesting();
    VideoCoverMutationGate.debugResetForTesting();
    AppPaths.debugResetDocumentsLayoutCache();
  });

  test('断网经 StreamVideoUrlImporter 加入后：恢复网络触发补取，写回真实标题与封面并推送列表刷新', () async {
    const String watchUrl = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
    const String shortUrl = 'https://youtu.be/9bZkp7q19f0';

    // 1. 断网状态下经真实导入门面加入两条 YouTube 视频（watch 写法与短链写法）。
    final StreamVideoUrlImporter offlineImporter = StreamVideoUrlImporter(
      repo,
      coversDirectory: coversDir,
      youtubeMetadataResolver: (String _) =>
          Future<YoutubeMetadata>.error(const SocketException('offline')),
      coverDownloader:
          ({required String coverUrl, required String outputPath}) async =>
              null,
    );
    final StreamVideoUrlImport first = await offlineImporter.importUrl(
      watchUrl,
    );
    final StreamVideoUrlImport second = await offlineImporter.importUrl(
      shortUrl,
    );
    expect(first.created, isTrue);
    expect(second.created, isTrue);
    expect(first.bookUid, 'video/stream/yt:dQw4w9WgXcQ');
    expect(second.bookUid, 'video/stream/yt:9bZkp7q19f0');

    // 离线兜底标题不再是无意义的字面 "watch"，统一为视频编号；此时无封面。
    final VideoBookRow r1Offline = (await repo.getByBookUid(first.bookUid))!;
    final VideoBookRow r2Offline = (await repo.getByBookUid(second.bookUid))!;
    expect(r1Offline.title, 'dQw4w9WgXcQ');
    expect(r1Offline.coverPath, isNull);
    expect(r2Offline.title, '9bZkp7q19f0');
    expect(r2Offline.coverPath, isNull);

    // 2. 订阅视频库读缓存（HomeVideoPage 依赖同一投影流刷新列表）。
    final List<VideoLibrarySnapshot> updates = <VideoLibrarySnapshot>[];
    final StreamSubscription<VideoLibrarySnapshot> sub =
        VideoLibraryProjection.of(
          db,
        ).watch(differs: anyVideoBookFieldDiffers).listen(updates.add);
    addTearDown(sub.cancel);
    await VideoLibraryProjection.of(db).current();

    // 3. 绑定模拟网络：先验证离线失败冷却，再验证网络恢复后补齐。
    bool online = false;
    int metadataRequests = 0;
    final MockClient coverHttp = MockClient((http.Request req) async {
      if (!online) throw const SocketException('offline');
      return http.Response.bytes(fakeJpegBytes(), 200);
    });

    final YoutubeMetadataBackfill service = YoutubeMetadataBackfill(
      db,
      coversDirectory: () async => coversDir,
      clock: () => now,
      fetchMetadata: (String url) async {
        metadataRequests++;
        if (!online) throw const SocketException('offline');
        if (url == watchUrl) {
          return const YoutubeMetadata(
            title: 'Never Gonna Give You Up',
            thumbnailUrl:
                'https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg',
          );
        }
        return const YoutubeMetadata(
          title: 'PSY - GANGNAM STYLE',
          thumbnailUrl: 'https://i.ytimg.com/vi/9bZkp7q19f0/mqdefault.jpg',
        );
      },
      downloadCover: ({required String coverUrl, required String outputPath}) =>
          downloadVideoCoverToPath(
            coverUrl: coverUrl,
            outputPath: outputPath,
            httpClient: coverHttp,
          ),
    );
    YoutubeMetadataBackfill.installForTesting(db, service);

    // 离线时打开/刷新视频库：每条只打一次请求，失败后进入冷却。
    YoutubeMetadataBackfill.of(db).trigger();
    await service.idle;
    expect(metadataRequests, 2);

    // 冷却期内再次刷新：零新增请求。
    now = now.add(const Duration(minutes: 2));
    YoutubeMetadataBackfill.of(db).trigger();
    await service.idle;
    expect(metadataRequests, 2);

    // 冷却期满且网络恢复：打开/刷新视频库补齐真实标题与真实封面文件。
    now = now.add(const Duration(minutes: 4));
    online = true;
    YoutubeMetadataBackfill.of(db).trigger();
    await service.idle;
    expect(metadataRequests, 4);

    final VideoBookRow r1Online = (await repo.getByBookUid(first.bookUid))!;
    final VideoBookRow r2Online = (await repo.getByBookUid(second.bookUid))!;
    expect(r1Online.title, 'Never Gonna Give You Up');
    expect(r2Online.title, 'PSY - GANGNAM STYLE');
    expect(
      File(rootRegistry.localPathOrEmpty(r1Online.coverPath)).existsSync(),
      isTrue,
    );
    expect(
      File(rootRegistry.localPathOrEmpty(r2Online.coverPath)).existsSync(),
      isTrue,
    );

    final VideoLibrarySnapshot latest = await VideoLibraryProjection.of(
      db,
    ).current();
    expect(latest.byUid[first.bookUid]?.title, 'Never Gonna Give You Up');
    expect(latest.byUid[second.bookUid]?.title, 'PSY - GANGNAM STYLE');
    expect(updates.last.byUid[first.bookUid]?.title, 'Never Gonna Give You Up');
  });

  test('用户改过的标题绝不被覆盖；仅缺封面时保留自定义标题并补齐封面', () async {
    const String url = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
    final StreamVideoUrlImport imported = await StreamVideoUrlImporter(
      repo,
      coversDirectory: coversDir,
      youtubeMetadataResolver: (String _) =>
          Future<YoutubeMetadata>.error(const SocketException('offline')),
      coverDownloader:
          ({required String coverUrl, required String outputPath}) async =>
              null,
    ).importUrl(url);

    // 用户在库页手动重命名。
    await repo.updateTitle(imported.bookUid, '我手动改过的标题');

    int fetchMetadataCalls = 0;
    final MockClient coverHttp = MockClient(
      (http.Request _) async => http.Response.bytes(fakeJpegBytes(), 200),
    );
    final YoutubeMetadataBackfill service = YoutubeMetadataBackfill(
      db,
      coversDirectory: () async => coversDir,
      clock: () => now,
      fetchMetadata: (String _) async {
        fetchMetadataCalls++;
        return const YoutubeMetadata(
          title: 'Official Remote Title',
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        );
      },
      resolveThumbnailUrl: (String videoId) async =>
          youtubeThumbnailUrl(videoId),
      downloadCover: ({required String coverUrl, required String outputPath}) =>
          downloadVideoCoverToPath(
            coverUrl: coverUrl,
            outputPath: outputPath,
            httpClient: coverHttp,
          ),
    );

    final YoutubeMetadataBackfillReport report = await service.runOnce();
    expect(report.titlesUpdated, 0);
    expect(report.coversUpdated, 1);
    expect(fetchMetadataCalls, 0);

    final VideoBookRow row = (await repo.getByBookUid(imported.bookUid))!;
    expect(row.title, '我手动改过的标题');
    expect(
      File(rootRegistry.localPathOrEmpty(row.coverPath)).existsSync(),
      isTrue,
    );
  });

  test('同类入口收口：网页/订阅/同步落库的占位 YouTube 条目也会被补取且与占位判据一致', () async {
    const String webUrl = 'https://www.youtube.com/watch?v=QN-imnDC0PM';
    const String syncUrl = 'https://www.youtube.com/watch?v=S7S4gUjXKjo';

    // 网页视频站 / 订阅 / 生成字幕深链入口：占位标题 "YouTube · <id>" + 无封面。
    final VideoBookRow webRow = (await ensureWebVideoEpisodeBook(
      repo,
      episodeUrl: webUrl,
      title: 'YouTube · QN-imnDC0PM',
    ))!;

    // 互联同步入口：空标题落成 bookUid + 无封面。
    await VideoLibraryIntake(
      db,
    ).admitRemoteReferences(<RemoteVideoReferenceAdmission>[
      streamVideoAdmission(
        bookUid: 'video/stream/yt:S7S4gUjXKjo',
        title: '',
        url: syncUrl,
        streamSpecJson: null,
        importedAt: 1000,
        nowMs: 1000,
      ),
    ]);

    expect(webVideoEpisodeTitleIsPlaceholder('QN-imnDC0PM', webUrl), isTrue);
    expect(webVideoEpisodeTitleIsPlaceholder('watch', webUrl), isTrue);
    expect(
      webVideoEpisodeTitleIsPlaceholder('YouTube · QN-imnDC0PM', webUrl),
      isTrue,
    );
    expect(webVideoEpisodeTitleIsPlaceholder('用户自定义名', webUrl), isFalse);

    // 保护手动封面：refreshWebVideoEpisodeBook 绝不覆盖 manual 封面，也不覆盖用户改名。
    await CoverMetaStore(
      coversDir,
    ).set(webRow.bookUid, const CoverMeta(origin: CoverOrigin.manual));
    await repo.updateTitle(webRow.bookUid, '手动改名');
    final VideoBookRow refreshed = await refreshWebVideoEpisodeBook(
      repo,
      (await repo.getByBookUid(webRow.bookUid))!,
      videoTitle: 'Page Title',
      pageImage: '',
    );
    expect(refreshed.title, '手动改名');
    expect(refreshed.coverPath, isNull);

    // 同步来的空标题 YouTube 条目被补齐真实标题与封面。
    final MockClient coverHttp = MockClient(
      (http.Request _) async => http.Response.bytes(fakeJpegBytes(), 200),
    );
    final YoutubeMetadataBackfill service = YoutubeMetadataBackfill(
      db,
      coversDirectory: () async => coversDir,
      clock: () => now,
      fetchMetadata: (String url) async => YoutubeMetadata(
        title: url == syncUrl ? 'Synced Video Title' : 'Other',
        thumbnailUrl: 'https://i.ytimg.com/vi/S7S4gUjXKjo/mqdefault.jpg',
      ),
      downloadCover: ({required String coverUrl, required String outputPath}) =>
          downloadVideoCoverToPath(
            coverUrl: coverUrl,
            outputPath: outputPath,
            httpClient: coverHttp,
          ),
    );

    final YoutubeMetadataBackfillReport report = await service.runOnce();
    expect(report.attempted, 1);
    expect(report.titlesUpdated, 1);
    expect(report.coversUpdated, 1);

    final VideoBookRow syncedRow = (await repo.getByBookUid(
      'video/stream/yt:S7S4gUjXKjo',
    ))!;
    expect(syncedRow.title, 'Synced Video Title');
    expect(
      File(rootRegistry.localPathOrEmpty(syncedRow.coverPath)).existsSync(),
      isTrue,
    );
  });

  test('导入与网页集补封面都在封面门外下载，门内只发布', () async {
    const String importUrl = 'https://www.youtube.com/watch?v=dQw4w9WgXcQ';
    const String webUrl = 'https://www.youtube.com/watch?v=QN-imnDC0PM';
    final List<bool> gateIdle = <bool>[];
    Future<String?> download({
      required String coverUrl,
      required String outputPath,
    }) async {
      gateIdle.add(VideoCoverMutationGate.debugIsIdle);
      await File(outputPath).writeAsBytes(fakeJpegBytes());
      return outputPath;
    }

    final StreamVideoUrlImport imported = await StreamVideoUrlImporter(
      repo,
      coversDirectory: coversDir,
      youtubeMetadataResolver: (String _) async {
        gateIdle.add(VideoCoverMutationGate.debugIsIdle);
        return const YoutubeMetadata(
          title: 'Imported',
          thumbnailUrl: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg',
        );
      },
      coverDownloader: download,
    ).importUrl(importUrl);
    expect(imported.title, 'Imported');

    final VideoBookRow web = (await ensureWebVideoEpisodeBook(
      repo,
      episodeUrl: webUrl,
      title: 'YouTube · QN-imnDC0PM',
    ))!;
    await refreshWebVideoEpisodeBook(
      repo,
      web,
      videoTitle: 'Web Title',
      pageImage: '',
      coverDownloader: download,
    );

    expect(gateIdle, <bool>[true, true, true]);
    for (final String uid in <String>[imported.bookUid, web.bookUid]) {
      final VideoBookRow row = (await repo.getByBookUid(uid))!;
      expect(
        File(rootRegistry.localPathOrEmpty(row.coverPath)).existsSync(),
        isTrue,
      );
      expect(
        (await CoverMetaStore(coversDir).get(uid))?.origin,
        CoverOrigin.autoFrame,
      );
    }
    final List<String> files = pathProviderDir
        .listSync(recursive: true)
        .map((FileSystemEntity f) => f.path)
        .toList();
    expect(files, contains(startsWith(coversDir.path)));
    expect(files.where((String f) => f.contains('.tmp.')), isEmpty);
  });

  test('冷却偏好登记为设备本地状态，且视频库打开 / 刷新 / 关库接线完整', () {
    expect(kYoutubeMetadataBackfillBackoffPref.policy, PrefPolicy.local);
    expect(kYoutubeMetadataBackfillBackoffPref.kind, PrefKind.state);
    expect(
      kFushiPrefRegistry.policyOf(kYoutubeMetadataBackfillBackoffPref.name),
      PrefPolicy.local,
    );

    final DartSource videoPage = DartSource.library(
      'lib/src/pages/implementations/home_video_page.dart',
    );
    for (final String method in <String>[
      '_startBackgroundWork',
      'onTabActivated',
    ]) {
      expect(
        videoPage.bodyCode(method),
        contains(
          'YoutubeMetadataBackfill.of(appModelNoUpdate.database).trigger()',
        ),
        reason: 'HomeVideoPage.$method 应触发 YouTube 元数据补取',
      );
    }

    // 主动刷新清掉失败冷却，与同一处的 retryFailedLibraryEnrichment 同一口径。
    expect(
      compactCode(videoPage.bodyCode('_pullToRefresh')),
      contains(
        'YoutubeMetadataBackfill.of(appModelNoUpdate.database,)'
        '.trigger(retryFailed:true);',
      ),
    );

    final DartSource shell = DartSource.file(
      'lib/src/pages/implementations/video_library_shell.dart',
    );
    expect(
      shell.bodyCode('_select'),
      contains(
        'YoutubeMetadataBackfill.of(widget.repository.database).trigger()',
      ),
    );

    final String appModelSrc = File(
      'lib/src/models/app_model.dart',
    ).readAsStringSync();
    expect(appModelSrc, contains('YoutubeMetadataBackfill.release(database)'));

    final DartSource subLink = DartSource.file(
      'lib/src/media/video/subtitle/subtitle_generate_link_launch.dart',
    );
    expect(
      subLink.bodyCode('_openEpisode'),
      contains('refreshWebVideoEpisodeBook('),
    );
  });
}
