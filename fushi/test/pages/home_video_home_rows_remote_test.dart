import 'dart:io';

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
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
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';

import '../helpers/video_progress_seed.dart';

/// 视频首页（[VideoLibrarySection.home]）三条横滚行的互联覆盖面。
///
/// 「继续观看」一直认远端，「下一集」「最近添加」此前结构上只装本地行——同一个
/// 合集在同一屏上一半互联一半不互联，host 上新入库的一批在子设备首页完全看不见。
/// 这两条断言就是那两个缺口的行为门。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_home_rows_remote_pp',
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
    storeDir = Directory.systemTemp.createTempSync('fushi_home_rows_store');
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

  Widget buildApp(RemoteVideoClient client) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        theme: gridShellTheme(),
        home: Scaffold(
          body: HomeVideoPage(
            repo: VideoBookRepository(db),
            section: VideoLibrarySection.home,
            remoteVideoClientLoader: () async => client,
          ),
        ),
      ),
    ),
  );

  Future<void> sizeUp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  // 2026-10 首页重设计：「下一集」行并入「继续观看」（Next-Up 口径：最近那集没看完
  // 停它、看完取下一集）。跨本地 / 远端合并选集的语义不变：本机第 1 集看完、第 2
  // 集只在 host 上 → 继续观看那张合集卡（此处是唯一一部、被提成首屏主卡）指向 host
  // 上的第 2 集、带云角标。
  testWidgets('「继续观看」跨本地/远端合并选集：本机看完第 1 集，Next-Up 指向 host 上的第 2 集', (
    WidgetTester tester,
  ) async {
    await sizeUp(tester);

    final int cid = await db.createMediaCollection(
      'MyShow',
      collectionType: 'collection',
    );
    // 本地第 1 集：看完（最近播放）→ Next-Up 落到序列里的下一集。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/local-ep1'),
        title: const Value('Local Ep1'),
        videoPath: Value(rootRegistry.toStored('/abs/ep1.mp4')),
      ),
    );
    await seedVideoProgress(
      db,
      'video/local-ep1',
      positionMs: 60000,
      playedAt: DateTime.now().millisecondsSinceEpoch,
      completedAt: DateTime.now(),
    );
    await db.addToCollection(cid, MediaKind.video, 'video/local-ep1');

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
      ),
    );
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      ValueKey<String>('home_video_continue_collection_$cid'),
    );
    expect(
      card,
      findsOneWidget,
      reason: '本地只有第 1 集、第 2 集在 host 上时，继续观看仍要有这部（不能因下一集不在本机就消失）',
    );
    expect(
      find.descendant(
        of: card,
        matching: find.textContaining(t.video_home_next_episode_number(n: 2)),
      ),
      findsOneWidget,
      reason: '合并后的序列里下一集是第 2 集（远端那一集）',
    );
    expect(
      find.descendant(of: card, matching: find.byIcon(FushiIcons.cloud)),
      findsOneWidget,
      reason: '目标集只在 host 上：卡带云角标（点开流播）',
    );
    expect(
      find.byKey(ValueKey<String>('home_video_next_collection_$cid')),
      findsNothing,
      reason: '「下一集」行已并入继续观看，不再单独成行',
    );
  });

  // BUG-3611：互联子端的「继续观看」此前把远端条目逐条平铺、只看 positionMs > 0——
  // 同一合集看过的每一集（含早已看完的）各占一张卡。必须与本地同口径折成一张合集
  // 卡，并落在 Next-Up 那一集上。
  testWidgets('「继续观看」把同一合集的远端成员折成一张合集卡，看完的集不单独出现', (WidgetTester tester) async {
    await sizeUp(tester);

    final int cid = await db.createMediaCollection(
      'Kon',
      collectionType: 'collection',
    );
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    RemoteVideoInfo ep(
      int index, {
      required int positionMs,
      int? completedAt,
      int at = 0,
    }) => RemoteVideoInfo(
      id: 'video/kon-ep${index + 1}',
      title: 'Kon Ep${index + 1}',
      durationMs: 24 * 60000,
      positionMs: positionMs,
      positionUpdatedAtMs: at,
      completedAt: completedAt,
      collection: RemoteCollectionMembership(
        collectionName: 'Kon',
        collectionType: 'collection',
        sortIndex: index,
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          // 第 1、2 集看完（一集打勾、一集进度到片尾区），第 3 集看到一半、最近。
          ep(
            0,
            positionMs: 24 * 60000 - 2000,
            completedAt: nowMs - 30000,
            at: nowMs - 30000,
          ),
          ep(1, positionMs: 24 * 60000 - 5000, at: nowMs - 20000),
          ep(2, positionMs: 5 * 60000, at: nowMs - 10000),
          ep(3, positionMs: 0),
          // 不在合集里的散片：一条看完（不进行），一条看到一半（进行）。
          RemoteVideoInfo(
            id: 'video/loose-done',
            title: 'Loose Done',
            durationMs: 24 * 60000,
            positionMs: 24 * 60000 - 3000,
            positionUpdatedAtMs: nowMs - 5000,
          ),
          RemoteVideoInfo(
            id: 'video/loose-mid',
            title: 'Loose Mid',
            durationMs: 24 * 60000,
            positionMs: 60000,
            positionUpdatedAtMs: nowMs - 4000,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(ValueKey<String>('home_video_continue_collection_$cid')),
      findsOneWidget,
      reason: '远端合集成员必须折成一张「继续观看」合集卡',
    );
    for (int i = 1; i <= 4; i++) {
      expect(
        find.byKey(
          ValueKey<String>('home_video_continue_remote_video_kon-ep$i'),
        ),
        findsNothing,
        reason: '合集成员不得再以逐集远端卡进「继续观看」（第 $i 集）',
      );
    }
    expect(
      find.text(t.video_home_continue_episode_number(n: 3)),
      findsOneWidget,
      reason: 'Next-Up 落在最近在看、未看完的第 3 集',
    );
    expect(
      find.byKey(
        const ValueKey<String>('home_video_continue_remote_video_loose-done'),
      ),
      findsNothing,
      reason: '已看完（进度到片尾区）的远端散片不进「继续观看」',
    );
    expect(
      find.byKey(
        const ValueKey<String>('home_video_continue_remote_video_loose-mid'),
      ),
      findsOneWidget,
      reason: '看到一半的远端散片照常进「继续观看」',
    );
  });

  testWidgets('「最近添加」含 host 新入库的远端条目（host 下发 importedAt）', (
    WidgetTester tester,
  ) async {
    await sizeUp(tester);

    // 本机也有一条最近入库的散卡，确保整行本身会渲染。
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/local-new'),
        title: const Value('Local New'),
        videoPath: Value(rootRegistry.toStored('/abs/local-new.mp4')),
        importedAt: Value(nowMs - 1000),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          RemoteVideoInfo(
            id: 'video/remote-new',
            title: 'Remote New',
            importedAt: nowMs,
          ),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        const ValueKey<String>('home_video_recent_remote_video_remote-new'),
      ),
      findsOneWidget,
      reason: 'host 带了入库时刻 → 远端条目必须进「最近添加」',
    );
  });

  testWidgets('旧 host 不带 importedAt → 远端不进「最近添加」（与改动前同行为）', (
    WidgetTester tester,
  ) async {
    await sizeUp(tester);

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/local-new'),
        title: const Value('Local New'),
        videoPath: Value(rootRegistry.toStored('/abs/local-new.mp4')),
        importedAt: Value(nowMs - 1000),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          const RemoteVideoInfo(id: 'video/remote-old', title: 'Remote Old'),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        const ValueKey<String>('home_video_recent_remote_video_remote-old'),
      ),
      findsNothing,
      reason: '没有入库时刻就判不出「最近」，不能凭空造一个',
    );
  });

  // BUG-3508 审查跟进（视频同形缺口）：本端「从所有设备删除」过的视频，墓碑送达 host
  // 之前不能以远端条目复活；送达之后 host 清单里还有它 = host 删后重新导入的新条目。
  Future<void> seedDeletedRemote(int nowMs) async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/local-new'),
        title: const Value('Local New'),
        videoPath: Value(rootRegistry.toStored('/abs/local-new.mp4')),
        importedAt: Value(nowMs - 1000),
      ),
    );
    await db.writeSyncDeletionTombstone(
      SyncTombstoneKind.video.dbValue,
      'video/remote-deleted',
      nowMs - 500,
    );
  }

  _ListFakeRemoteVideoClient deletedRemoteClient(
    int nowMs,
    int deletedImportedAt,
  ) => _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
    RemoteVideoInfo(id: 'video/remote-keep', title: 'Keep', importedAt: nowMs),
    RemoteVideoInfo(
      id: 'video/remote-deleted',
      title: 'Deleted',
      importedAt: deletedImportedAt,
    ),
  ]);

  const ValueKey<String> deletedKey = ValueKey<String>(
    'home_video_recent_remote_video_remote-deleted',
  );

  testWidgets('未送达 host 的视频删除墓碑藏掉远端条目（不看 host importedAt）', (
    WidgetTester tester,
  ) async {
    await sizeUp(tester);
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await seedDeletedRemote(nowMs);

    // host importedAt 晚于本端 deletedAt（host 时钟超前时就会这样）：旧判据
    // 「importedAt > deletedAt 视为新条目」会把刚删的这条放出来。
    await tester.pumpWidget(buildApp(deletedRemoteClient(nowMs, nowMs)));
    await tester.pumpAndSettle();
    expect(
      find.byKey(
        const ValueKey<String>('home_video_recent_remote_video_remote-keep'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(deletedKey),
      findsNothing,
      reason: '墓碑还没推给 host：清单里那份就是刚删的那条',
    );
  });

  testWidgets('墓碑已送达 host 后清单里还有它 = host 重新导入，照常显示', (
    WidgetTester tester,
  ) async {
    await sizeUp(tester);
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    await seedDeletedRemote(nowMs);
    await SyncRepository(db).setDeletionTombstonesPushBaselineMs(nowMs);

    // host importedAt 早于本端 deletedAt（host 时钟落后时就会这样）：旧判据会永久藏掉。
    await tester.pumpWidget(buildApp(deletedRemoteClient(nowMs, nowMs - 5000)));
    await tester.pumpAndSettle();
    expect(find.byKey(deletedKey), findsOneWidget);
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
