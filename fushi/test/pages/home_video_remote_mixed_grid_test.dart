import 'dart:io';

import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';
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
import 'package:fushi_core/fushi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';
import '../helpers/video_header_more.dart';

/// 多端库联合视图（spec 2026-07-12 §2.1/§2.4/§2.5）视频页占位卡混排 widget 守卫：
///  ① 远端互联视频以占位卡混排进主网格（不再独立分区），带云角标 ☁；
///  ② 本地已有同 bookUid 的视频不重复（只显示本地卡）；
///  ③ 「显示远端条目」开关关闭 → 占位卡全部不渲染；
///  ④ 远端目录拉取失败 → 占位卡不出现，只剩本地卡（离线=只剩本地）。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_mixed_grid_video_pp',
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
    storeDir = Directory.systemTemp.createTempSync('fushi_mixed_grid_video');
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

  // #792 起 home 分区是 dashboard,混排墙位于 series/allVideos 分区;
  // 旧用例守的墙(_buildLocalVideoSlivers)一比一搬进了 series。
  Widget buildApp(
    RemoteVideoClient client, {
    VideoLibrarySection section = VideoLibrarySection.allVideos,
  }) => ProviderScope(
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
            section: section,
            remoteVideoClientLoader: () async => client,
            remoteVideoDownloadDestination: (RemoteVideoInfo v) async =>
                File('${pathProviderDir.path}/${v.id.hashCode}.mp4'),
          ),
        ),
      ),
    ),
  );

  testWidgets('全部视频切换列表后本地行保持可见', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/list-1'),
        title: Value('List One'),
        videoPath: Value(rootRegistry.toStored('/abs/list-1.mp4')),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(const <RemoteVideoInfo>[]),
        section: VideoLibrarySection.allVideos,
      ),
    );
    await tester.pumpAndSettle();
    await tapVideoHeaderMoreEntry(tester, 'video-all-videos-layout-toggle');
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('home_video_list_video/list-1')),
      findsOneWidget,
    );
    expect(find.text('List One'), findsOneWidget);
    expect(tester.getSize(find.text('List One')).height, greaterThan(0));
  });

  testWidgets('远端互联视频混排进主网格且带云角标', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // 一本本地视频 + 一条远端占位，验证两者同网格混排。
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
          RemoteVideoInfo(id: 'remote/only', title: 'Remote Only'),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    // 本地卡在，远端占位卡在（同一 16:9 等宽网格），远端占位带云角标。
    expect(
      find.byKey(const ValueKey<String>('home_video_video/local-1')),
      findsOneWidget,
    );
    final Finder remoteCard = find.byKey(
      const ValueKey<String>('remote_video_card_remote_only'),
    );
    expect(remoteCard, findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>('remote_video_cloud_badge_remote_only'),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: remoteCard, matching: find.byType(SliverGrid)),
      findsOneWidget,
      reason: '远端占位卡必须是“全部视频”主 SliverGrid 的一个 cell（非独立分区）',
    );
    final Finder localCard = find.byKey(
      const ValueKey<String>('home_video_video/local-1'),
    );
    expect(
      tester.getSize(localCard),
      tester.getSize(remoteCard),
      reason: '本地与远端视频卡必须使用同一个等宽网格尺寸',
    );
    final AspectRatio localCover = tester.widget<AspectRatio>(
      find.descendant(of: localCard, matching: find.byType(AspectRatio)).first,
    );
    final AspectRatio remoteCover = tester.widget<AspectRatio>(
      find.descendant(of: remoteCard, matching: find.byType(AspectRatio)).first,
    );
    expect(localCover.aspectRatio, 16 / 9);
    expect(remoteCover.aspectRatio, 16 / 9);
  });

  testWidgets('本地已有同 bookUid 的视频不重复渲染远端占位', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/dup'),
        title: Value('Local Dup'),
        videoPath: Value(rootRegistry.toStored('/abs/dup.mp4')),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          RemoteVideoInfo(id: 'video/dup', title: 'Dup On Remote'),
          RemoteVideoInfo(id: 'video/only-remote', title: 'Only Remote'),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    // 本地卡在；远端 dup 占位被去重隐藏；只剩纯远端 only-remote 的占位卡。
    expect(
      find.byKey(const ValueKey<String>('home_video_video/dup')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_video_dup')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_video_only-remote')),
      findsOneWidget,
    );
  });

  testWidgets('「显示远端条目」开关关闭 → 占位卡全部不渲染', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await prefs.setShowRemoteEntries(false);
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
          RemoteVideoInfo(id: 'remote/only', title: 'Remote Only'),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('home_video_video/local-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_remote_only')),
      findsNothing,
      reason: '开关关闭时远端占位卡不得渲染',
    );
  });

  testWidgets('远端目录拉取失败 → 占位卡不出现，只剩本地卡', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local-1'),
        title: Value('Local One'),
        videoPath: Value(rootRegistry.toStored('/abs/local-1.mp4')),
      ),
    );

    await tester.pumpWidget(buildApp(_ThrowingRemoteVideoClient()));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('home_video_video/local-1')),
      findsOneWidget,
      reason: '拉取失败仍显示本地库（离线=只剩本地）',
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_remote_only')),
      findsNothing,
      reason: '远端目录拉取失败时占位卡不出现',
    );
  });

  testWidgets('BUG-2327：搜索同口径裁掉不命中的远端占位卡，本地与远端命中都保留', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local-hit'),
        title: Value('Local Sakamoto'),
        videoPath: Value(rootRegistry.toStored('/abs/local-hit.mp4')),
      ),
    );
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local-miss'),
        title: Value('Local Other'),
        videoPath: Value(rootRegistry.toStored('/abs/local-miss.mp4')),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          RemoteVideoInfo(id: 'remote/hit', title: 'Remote Sakamoto'),
          RemoteVideoInfo(id: 'remote/miss', title: 'Remote Other'),
        ]),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_remote_miss')),
      findsOneWidget,
      reason: '空查询不过滤',
    );

    // 单行页头（2026-10-14）：搜索平时是页头里的 🔍，点开才有输入框。
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi-header-search-button')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('video_search_field')),
      'sakamoto',
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('home_video_video/local-hit')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_remote_hit')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('home_video_video/local-miss')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_remote_miss')),
      findsNothing,
      reason: '不命中的远端占位卡必须被搜索裁掉（BUG-2327）',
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

/// listRemoteVideos 抛异常 → 页面走 failed 门控（占位卡不出现）。
class _ThrowingRemoteVideoClient implements RemoteVideoClient {
  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async =>
      throw const SocketException('offline');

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
