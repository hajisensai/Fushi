import 'dart:async';
import 'dart:io';

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/series_scrape_seed.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';

/// 远端视频目录在本地建立合集与占位成员；系列墙按持久关系折叠，
/// 全部视频维持散卡布局。DTO 不能覆盖本地成员墓碑或用户顺序。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_remote_coll_video_pp',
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
  late PreferencesRepository prefs;
  late PlatformServices platformServices;
  late FakeAnkiRepository ankiRepository;
  late AppModel appModel;
  late Directory storeDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_remote_coll_store');
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
    if (storeDir.existsSync()) {
      storeDir.deleteSync(recursive: true);
    }
  });

  Widget buildApp(
    RemoteVideoClient client, {
    VideoLibrarySection section = VideoLibrarySection.allVideos,
    InterconnectDownloadManager? downloads,
  }) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
      if (downloads != null)
        interconnectDownloadManagerProvider.overrideWith((ref) => downloads),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        theme: gridShellTheme(),
        home: Scaffold(
          body: HomeVideoPage(
            repo: VideoBookRepository(db),
            // #792 分区化：home 分区只渲染 dashboard 概览，混排墙在 series；
            // 远端占位则只在「全部视频」出现（见文件头的契约变更说明），故
            // 两个分区都要测，由调用方指定。
            section: section,
            remoteVideoClientLoader: () async => client,
            remoteVideoDownloadDestination: (RemoteVideoInfo v) async =>
                File('${pathProviderDir.path}/${v.id.hashCode}.mp4'),
          ),
        ),
      ),
    ),
  );

  testWidgets('成员墓碑阻止 DTO 把远端视频重新折进系列墙', (WidgetTester tester) async {
    final int cid = await db.createMediaCollection('Removed series');
    await db.upsertCollectionItemAt(cid, 'video', 'remote-removed', 0);
    await db.removeFromCollectionRaw(cid, 'video', 'remote-removed');
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(const <RemoteVideoInfo>[
          RemoteVideoInfo(
            id: 'remote-removed',
            title: 'Removed',
            collection: RemoteCollectionMembership(
              collectionName: 'Removed series',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
        ]),
        section: VideoLibrarySection.series,
      ),
    );
    await tester.pumpAndSettle();
    expect(await db.getCollectionItems(cid), isEmpty);
    expect(
      find.byKey(ValueKey<String>('home_video_collection_card_$cid')),
      findsNothing,
    );
  });

  testWidgets('系列墙：远端占位照常折进本地合集（BUG-1839 准入不再看 canonical 身份）', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 本地合集 + 本地成员一集。
    final int cid = await db.createMediaCollection(
      'MyShow',
      collectionType: 'collection',
    );
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local-ep1'),
        title: Value('Local Ep1'),
        videoPath: Value(rootRegistry.toStored('/abs/ep1.mp4')),
      ),
    );
    await db.addToCollection(cid, MediaKind.video, 'video/local-ep1');
    // BUG-1839 起入墙资格不再看刮削身份；这里仍种一条 AniDB 作品身份，是为了让
    // 本用例与改动前逐字节可比（种不种都该渲染，见 home_video_series_admission_test）。
    await seedAniDbSeriesIdentity(db, cid, title: 'MyShow');

    // 远端有归属同一合集的第二集。
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          const RemoteVideoInfo(
            id: 'video/remote-ep2',
            title: 'Remote Ep2',
            collection: RemoteCollectionMembership(
              collectionName: 'MyShow',
              collectionType: 'collection',
              sortIndex: 1,
            ),
          ),
        ]),
        section: VideoLibrarySection.series,
      ),
    );
    await tester.pumpAndSettle();

    final Finder collectionCard = find.byKey(
      ValueKey<String>('home_video_collection_card_$cid'),
    );
    expect(collectionCard, findsOneWidget, reason: '本地合集封面卡必须渲染');
    // 远端那一集折进合集卡，不另出独立散卡。
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_video_remote-ep2')),
      findsNothing,
      reason: '归属解析得到本地合集 → 折进合集卡，不降级成散卡',
    );
    // 集数角标含远端成员：1 本地 + 1 远端 = 2。PR #954 曾按「远端无 canonical 身份」
    // 把远端整体挡在系列外（角标退回 1），BUG-1839 撤掉准入门后这条依据一并失效——
    // 否则同一部剧在系列页看着比「全部视频」少集。
    expect(
      find.descendant(
        of: collectionCard,
        // 2026-10-25 材质定版：集数从封面角标挪进副行（「已看完 x/N」的 N）。
        matching: find.text(t.collection_watched_progress(done: 0, total: 2)),
      ),
      findsOneWidget,
      reason: '系列墙的集数角标必须含 host 上那一集',
    );
    // 含远端成员 → 云角标回来。
    expect(
      find.byKey(ValueKey<String>('home_video_collection_cloud_$cid')),
      findsOneWidget,
      reason: '合集含远端成员就该画云角标，与全部视频同口径',
    );
  });

  // 用户报告 2026-09-22：互联下载远端合集时合集卡上没有任何进度。各集任务本来就
  // 在 app 级 InterconnectDownloadManager 里（键 = 远端集 id），合集卡此前没去查。
  // 现在成员任务聚合成一枚进度环画在云角标位；下载中云角标让位，完成后回来。
  testWidgets('合集含远端成员正在下载 → 合集卡云角标位换成聚合进度环；完成后撤掉', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final int cid = await db.createMediaCollection(
      'MyShow',
      collectionType: 'collection',
    );
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local-ep1'),
        title: Value('Local Ep1'),
        videoPath: Value(rootRegistry.toStored('/abs/ep1.mp4')),
      ),
    );
    await db.addToCollection(cid, MediaKind.video, 'video/local-ep1');
    await seedAniDbSeriesIdentity(db, cid, title: 'MyShow');

    final InterconnectDownloadManager manager = InterconnectDownloadManager();
    final Completer<void> gate = Completer<void>();
    void Function(double)? report;
    final Future<InterconnectDownloadTask> task = manager.startVideoDownload(
      id: 'video/remote-ep2',
      title: 'Remote Ep2',
      dest: File('${pathProviderDir.path}/remote-ep2.mp4'),
      run:
          (
            File target, {
            void Function(double progress)? onProgress,
            void Function(int received, int? total)? onBytes,
            Future<void>? cancelSignal,
          }) async {
            report = onProgress;
            await gate.future;
          },
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          const RemoteVideoInfo(
            id: 'video/remote-ep2',
            title: 'Remote Ep2',
            collection: RemoteCollectionMembership(
              collectionName: 'MyShow',
              collectionType: 'collection',
              sortIndex: 1,
            ),
          ),
        ]),
        section: VideoLibrarySection.series,
        downloads: manager,
      ),
    );
    // 下载中的封面进度环（Expressive 波浪 / 变形指示）是常驻动画，pumpAndSettle
    // 永远等不到静止；按「减少动态效果」渲染，环静止、语义不变。
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();

    final Finder badge = find.byKey(
      ValueKey<String>('home_video_collection_downloading_$cid'),
    );
    expect(badge, findsOneWidget, reason: '合集卡必须显示成员下载进度');
    expect(
      find.byKey(ValueKey<String>('home_video_collection_cloud_$cid')),
      findsNothing,
      reason: '下载中云角标让位给进度环（同一个角不叠两枚）',
    );
    report!(0.5);
    await tester.pump();
    expect(
      // 2026-10-25 材质定版：下载进度进封面下的副行进度条（文字块挂着这个 key）。
      tester.widget<ShelfCardMeta>(badge).progress,
      0.5,
      reason: '唯一有任务的成员 50% → 聚合进度 50%',
    );

    gate.complete();
    await task;
    await tester.pump();
    expect(badge, findsNothing, reason: '全部完成 → 进度环撤掉');
    expect(
      find.byKey(ValueKey<String>('home_video_collection_cloud_$cid')),
      findsOneWidget,
      reason: '云角标回来（成员仍标记为远端，直到清单重解析）',
    );
  });

  testWidgets('远端归属解析不到本地合集 → 散卡降级（进散卡网格，不折行）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // BUG-2835：本用例钉的是散卡布局而不是系列筛选——远端目录会在本地落
    // 'Ghost' 合集，「非系列」默认档会把它当系列成员滤掉。
    await prefs.setVideoAllSeriesFilterName('all');
    // 本地无 'Ghost' 合集，只有一本散视频占位判定基线。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local-1'),
        title: Value('Local One'),
        videoPath: Value(rootRegistry.toStored('/abs/local-1.mp4')),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          const RemoteVideoInfo(
            id: 'video/remote-orphan',
            title: 'Remote Orphan',
            collection: RemoteCollectionMembership(
              collectionName: 'Ghost',
              collectionType: 'collection',
              sortIndex: 0,
            ),
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    final Finder remoteCard = find.byKey(
      const ValueKey<String>('remote_video_card_video_remote-orphan'),
    );
    expect(remoteCard, findsOneWidget);
    // 归属解析不到 → 散卡降级：进主散卡网格，且不在任何合集横排行内。
    // BUG-1989 起「全部视频」散卡区是 16:9 等宽 SliverGrid（系列墙才留 Wrap），
    // 判据同步换容器；且不能只断言「有网格祖先」——远端自成独立分区时它也自带
    // 一个 SliverGrid，照样通过。判据必须落在「与本地散卡同一个 SliverGrid
    // 实例」上，才真的钉住混排。
    final Finder localCard = find.byKey(
      const ValueKey<String>('home_video_video/local-1'),
    );
    expect(localCard, findsOneWidget, reason: '本地散卡基线必须渲染');
    final Finder remoteGrid = find.ancestor(
      of: remoteCard,
      matching: find.byType(SliverGrid),
    );
    final Finder localGrid = find.ancestor(
      of: localCard,
      matching: find.byType(SliverGrid),
    );
    expect(remoteGrid, findsOneWidget, reason: '归属解析不到本地合集 → 占位卡落散卡网格（散卡降级）');
    expect(
      tester.element(remoteGrid),
      same(tester.element(localGrid)),
      reason: '降级后的占位卡必须与本地散卡同属一个网格，不得自成独立分区',
    );
  });

  testWidgets('BUG-1699：合集落库后视频页自动重组（无需下拉刷新/重启）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 本地视频验证合集表变化被监听到后自动折进合集卡。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/late-ep1'),
        title: Value('Late Ep1'),
        videoPath: Value(rootRegistry.toStored('/abs/late1.mp4')),
      ),
    );
    await seedAniDbLooseIdentity(db, 'video/late-ep1', title: 'Late Ep1');

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(const <RemoteVideoInfo>[]),
        section: VideoLibrarySection.series,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('home_video_video/late-ep1')),
      findsOneWidget,
      reason: '前置：合集未落库时该视频是散卡',
    );

    // 模拟后台合集同步落库（互联 live / 云清单 / 备份导入任一写入者）。
    final int cid = await db.createMediaCollection(
      'LateShow',
      collectionType: 'collection',
    );
    await db.addToCollection(cid, MediaKind.video, 'video/late-ep1');
    await seedAniDbSeriesIdentity(db, cid, title: 'LateShow');
    // 合集表 watch 有 300ms 合并窗口。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(
      find.byKey(ValueKey<String>('home_video_collection_card_$cid')),
      findsOneWidget,
      reason:
          '合集落库后无需任何手动刷新即渲染合集封面卡（BUG-1699 主诉：'
          '此前 _collectionsById 停在首帧快照，恒散卡直到重启）',
    );
    expect(
      find.byKey(const ValueKey<String>('home_video_video/late-ep1')),
      findsNothing,
      reason: '成员自动折进新落库的合集，不再渲染独立散卡',
    );
  });
}

class _ListFakeRemoteVideoClient implements RemoteVideoClient {
  _ListFakeRemoteVideoClient(this._videos);
  final List<RemoteVideoInfo> _videos;

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async => _videos;

  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async => const RemoteVideoStreamUrls(streamUrl: 'http://x/stream');

  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    void Function(double progress)? onProgress,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {}

  @override
  Future<void> downloadRemoteVideo(
    String id,
    File dest, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {}

  @override
  Future<({int positionMs, int updatedAtMs})> remoteVideoPosition(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async => (positionMs: 0, updatedAtMs: 0);

  @override
  Future<void> putRemoteVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {}
}
