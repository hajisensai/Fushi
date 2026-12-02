import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ignored_works.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/test_platform_services.dart';

/// BUG-2201：作品刮不出规范身份时**没有任何可见症状**——封面照样有（抽帧兜底那
/// 张），卡片照样进库，用户只会觉得「封面怎么是视频截图」，不知道有个待确认队列
/// 在等他。视频页顶部因此常驻一条提醒，数量为 0 时零高度。
///
/// BUG-2199：提醒条的数据端口同时是自动补刮的触发点，且必须挂在「库里多出条目」
/// 上——内置下载管线的 import 落库总是晚于进页面那一轮，只在进页面时跑一次的话，
/// 本次会话下载的作品永远等不到补刮。
class _IdleRunner implements VideoSourceScrapeRunner {
  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async => SourceScrapeReport(sourceIds: <int>[source.id]);
}

/// 这些用例的视频路径都是虚构的（`D:/A/...`）：存在性判据一律当「在」，
/// BUG-4055 的「文件都不在就不进清单」在 video_library_scrape_sweep_test.dart 里测。
Future<bool> _allMembersPresent(String _) async => true;

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_pending_scrape_pp',
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => pathProviderDir.path,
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
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;
  late VideoSourceScrapeTaskController controller;

  late HomeTab tabBefore;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    // 视频页在视频 tab 上才算「在用户眼前」：刮削写入只在眼前时跟着刷新
    // （拍板 design-nmv-video16-scrape-refresh ①），本文件测的正是在眼前的页面。
    tabBefore = homeShellTabNotifier.value;
    homeShellTabNotifier.value = HomeTab.video;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_pending_scrape_store',
    );
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    controller = VideoSourceScrapeTaskController(_IdleRunner());
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    homeShellTabNotifier.value = tabBefore;
    controller.dispose();
    await db.close();
  });

  Future<int> addSource() => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'A',
      mediaKind: 'video',
      rootPath: 'D:/A',
      createdAt: 1,
    ),
  );

  Future<void> addVideo(String uid, String path, int sourceId, String title) =>
      db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>(uid),
          title: Value<String>(title),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
          sourceId: Value<int?>(sourceId),
        ),
      );

  /// 真链路的端口：planner → 待确认判据 → 清单。`isEnabled: false` 让它只回传
  /// 清单、不真发批次（本用例断的是提醒，不是刮削本身）。
  ({
    Future<List<VideoPendingScrapeWork>> Function() load,
    Future<List<VideoPendingScrapeWork>> Function() refresh,
    List<int> callCount,
    List<int> refreshCount,
  })
  makePort() {
    final VideoLibraryScrapeSweep sweep = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: controller,
      isEnabled: () => false,
    );
    final List<int> calls = <int>[0];
    final List<int> refreshes = <int>[0];
    return (
      load: () {
        calls[0]++;
        return sweep.sweepAndListPending();
      },
      refresh: () {
        refreshes[0]++;
        return sweep.refreshPendingAfterScrapeResults();
      },
      callCount: calls,
      refreshCount: refreshes,
    );
  }

  Widget buildApp(
    Future<List<VideoPendingScrapeWork>> Function()? load, {
    VoidCallback? onOpenScrapeTasks,
    Future<List<VideoPendingScrapeWork>> Function()? refresh,
    Listenable? pendingScrapeChangedSignal,
  }) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: HomeVideoPage(
            repo: VideoBookRepository(db),
            section: VideoLibrarySection.allVideos,
            loadPendingScrapeWorks: load,
            refreshPendingScrapeWorks: refresh,
            pendingScrapeChangedSignal: pendingScrapeChangedSignal,
            onOpenScrapeTasks: onOpenScrapeTasks,
            scrapeTaskController: controller,
          ),
        ),
      ),
    ),
  );

  testWidgets('有作品没确认身份时，视频页顶部常驻提醒条并可点进确认队列', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      'Unscraped Movie',
    );

    int opened = 0;
    await tester.pumpWidget(
      buildApp(makePort().load, onOpenScrapeTasks: () => opened++),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsOneWidget,
      reason: '刮不出身份是静默的，必须有一条看得见的提醒',
    );

    await tester.tap(
      find.widgetWithText(
        FilledButton,
        t.video_library_scrape_pending_banner_action,
      ),
    );
    await tester.pumpAndSettle();
    expect(opened, 1, reason: '提醒条要能直接进待确认队列');
  });

  testWidgets('全部作品都有身份时提醒条零高度', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Scraped Movie (2020).mkv',
      sourceId,
      'Scraped Movie',
    );
    final int workId = await db
        .into(db.videoMetadataWorks)
        .insert(
          VideoMetadataWorksCompanion.insert(
            bookUid: const Value<String?>('movie-a'),
            mediaType: 'movie',
            title: 'seeded',
            updatedAt: 1,
          ),
        );
    await db
        .into(db.videoMetadataProviderIdentities)
        .insert(
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:anidb',
            workId: Value<int?>(workId),
            provider: 'anidb',
            externalId: '123',
            updatedAt: 1,
          ),
        );

    await tester.pumpWidget(buildApp(makePort().load));
    await tester.pumpAndSettle();

    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsNothing,
    );
  });

  testWidgets('端口未接线时不显示提醒条', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      'Unscraped Movie',
    );

    await tester.pumpWidget(buildApp(null));
    await tester.pumpAndSettle();

    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsNothing,
    );
  });

  testWidgets('库里多出条目就地重算，不必切走再回来（BUG-2199）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await tester.pumpWidget(buildApp(makePort().load));
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsNothing,
    );

    // 内置下载管线 import 落库走的就是这条 videoBooks uid 流：用户停在视频页
    // 不动，提醒也必须自己冒出来。
    await addVideo(
      'movie-a',
      'D:/A/Fresh Download (2023).mkv',
      sourceId,
      'Fresh Download',
    );
    await tester.pumpAndSettle();

    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsOneWidget,
      reason: '下载入库的作品必须当场进提醒，不能等到重启 app',
    );
  });

  testWidgets('刮削结果落库只重算提醒条计数，不发起补刮（BUG-3072）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      'Unscraped Movie',
    );
    final ({
      Future<List<VideoPendingScrapeWork>> Function() load,
      Future<List<VideoPendingScrapeWork>> Function() refresh,
      List<int> callCount,
      List<int> refreshCount,
    })
    port = makePort();
    await tester.pumpWidget(buildApp(port.load, refresh: port.refresh));
    await tester.pumpAndSettle();
    expect(port.callCount[0], 1, reason: '进页面那一次是补刮请求');
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsOneWidget,
    );

    // 刮削把身份写进库（补刮批次自己的写入走的是同一条展示层变更流）。
    final int workId = await db
        .into(db.videoMetadataWorks)
        .insert(
          VideoMetadataWorksCompanion.insert(
            bookUid: const Value<String?>('movie-a'),
            mediaType: 'movie',
            title: 'seeded',
            updatedAt: 1,
          ),
        );
    await db
        .into(db.videoMetadataProviderIdentities)
        .insert(
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:anidb',
            workId: Value<int?>(workId),
            provider: 'anidb',
            externalId: '123',
            updatedAt: 1,
          ),
        );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(
      port.refreshCount[0],
      greaterThanOrEqualTo(1),
      reason: '结果落库后提醒条的数字要跟着掉下去',
    );
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsNothing,
    );
    expect(
      port.callCount[0],
      1,
      reason:
          '结果写入不是补刮请求：否则补刮批次的写入会启动下一轮，'
          '资料源连不上时同一作品被每分钟重刮十几次',
    );
  });

  testWidgets('计数重算在飞时又来一次：完成后补跑一次，不被在飞闸门吞掉（BUG-3085）', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      'Unscraped Movie',
    );
    await addVideo(
      'movie-b',
      'D:/A/Another Movie (2021).mkv',
      sourceId,
      'Another Movie',
    );
    final VideoLibraryScrapeSweep sweep = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: controller,
      isEnabled: () => false,
    );
    addTearDown(sweep.dispose);
    final Completer<void> firstRefreshGate = Completer<void>();
    int refreshes = 0;
    // 第一次重算先读到当时的状态，再卡住：模拟「在飞期间库又变了」。
    Future<List<VideoPendingScrapeWork>> refresh() async {
      refreshes++;
      final List<VideoPendingScrapeWork> pending = await sweep
          .refreshPendingAfterScrapeResults();
      if (refreshes == 1) await firstRefreshGate.future;
      return pending;
    }

    Future<void> seedIdentity(String bookUid) async {
      final int workId = await db
          .into(db.videoMetadataWorks)
          .insert(
            VideoMetadataWorksCompanion.insert(
              bookUid: Value<String?>(bookUid),
              mediaType: 'movie',
              title: 'seeded',
              updatedAt: 1,
            ),
          );
      await db
          .into(db.videoMetadataProviderIdentities)
          .insert(
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:anidb',
              workId: Value<int?>(workId),
              provider: 'anidb',
              externalId: '$workId',
              updatedAt: 1,
            ),
          );
    }

    await tester.pumpWidget(
      buildApp(sweep.sweepAndListPending, refresh: refresh),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 2)),
      findsOneWidget,
    );

    await seedIdentity('movie-a');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(refreshes, 1, reason: '第一次重算已发起并卡在飞');

    // 在飞期间第二部也确认了身份：这次请求撞上闸门。
    await seedIdentity('movie-b');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(refreshes, 1, reason: '在飞时不并发重算');

    firstRefreshGate.complete();
    await tester.pumpAndSettle();
    expect(refreshes, 2, reason: '被挡下的那次在飞完成后必须补跑');
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsNothing,
      reason: '在飞那次读到的是旧状态（还剩 1 部），不补跑就停在旧数字上',
    );
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 2)),
      findsNothing,
    );
  });

  // 反馈 Fbchzxuq6f：提醒条以前没有关闭按钮，特典这类本来就认不出的作品让它永远
  // 钉在库页顶上。「×」= 知道了：收起到出现新的待确认作品为止（本次会话）。
  testWidgets('提醒条可收起；冒出新的待确认作品时重新亮出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      'Unscraped Movie',
    );
    final ValueNotifier<int> changed = ValueNotifier<int>(0);
    addTearDown(changed.dispose);
    final ({
      Future<List<VideoPendingScrapeWork>> Function() load,
      Future<List<VideoPendingScrapeWork>> Function() refresh,
      List<int> callCount,
      List<int> refreshCount,
    })
    port = makePort();
    await tester.pumpWidget(
      buildApp(
        port.load,
        refresh: port.refresh,
        pendingScrapeChangedSignal: changed,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(
        const ValueKey<String>('video-library-scrape-pending-banner-dismiss'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsNothing,
      reason: '提醒条必须能关掉',
    );

    // 同一批作品重算不能把它又顶出来。
    changed.value++;
    await tester.pumpAndSettle();
    expect(port.refreshCount[0], greaterThan(0), reason: '确实重算过');
    expect(
      find.byKey(const ValueKey<String>('video-library-scrape-pending-banner')),
      findsNothing,
    );

    await addVideo(
      'movie-b',
      'D:/A/Fresh Download (2023).mkv',
      sourceId,
      'Fresh Download',
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 2)),
      findsOneWidget,
      reason: '新作品入库仍要提醒：收起的只是用户已经看过的那一批',
    );
  });

  testWidgets('在待确认队列里忽略作品后，提醒条当场按剩余作品重算', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int sourceId = await addSource();
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      'Unscraped Movie',
    );
    await addVideo(
      'movie-b',
      'D:/A/Unscraped OVA (2019).mkv',
      sourceId,
      'Unscraped OVA',
    );
    final ValueNotifier<int> changed = ValueNotifier<int>(0);
    addTearDown(changed.dispose);
    final ({
      Future<List<VideoPendingScrapeWork>> Function() load,
      Future<List<VideoPendingScrapeWork>> Function() refresh,
      List<int> callCount,
      List<int> refreshCount,
    })
    port = makePort();
    await tester.pumpWidget(
      buildApp(
        port.load,
        refresh: port.refresh,
        pendingScrapeChangedSignal: changed,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.video_library_scrape_pending_banner(count: 2)),
      findsOneWidget,
    );

    await setVideoScrapeWorksIgnored(db, <String>[
      'book:movie-b',
    ], ignored: true);
    changed.value++;
    await tester.pumpAndSettle();

    expect(
      find.text(t.video_library_scrape_pending_banner(count: 1)),
      findsOneWidget,
      reason: '被忽略的作品不再计入提醒条',
    );
    expect(port.callCount[0], 1, reason: '忽略只重算计数，不发起补刮');

    await setVideoScrapeWorksIgnored(db, <String>[
      'book:movie-a',
    ], ignored: true);
    changed.value++;
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('video-library-scrape-pending-banner')),
      findsNothing,
      reason: '全部忽略后提醒条消失',
    );
  });
}
