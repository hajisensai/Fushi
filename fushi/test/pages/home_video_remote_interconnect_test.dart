import 'dart:convert';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_tab.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shortcut_scope.dart';

void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_remote_video_pp',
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
  late _FakeRemoteVideoClient remoteClient;
  late File remoteVideoCover;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_remote_video_store',
    );
    remoteVideoCover = File('${storeDir.path}/remote-video-cover.png')
      ..writeAsBytesSync(_tinyPngBytes);
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    remoteClient = _FakeRemoteVideoClient(coverPath: remoteVideoCover.path);
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp() => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(platformServices),
      ankiRepositoryProvider.overrideWithValue(ankiRepository),
      appProvider.overrideWith((ref) => appModel),
    ],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          home: Scaffold(
            body: HomeVideoPage(
              repo: VideoBookRepository(db),
              // #792 分区化：home 分区只渲染 dashboard 概览，远端占位卡所在的
              // 混排墙（_buildLocalVideoSlivers）搬进了 series 分区，钉住它。
              section: VideoLibrarySection.allVideos,
              remoteVideoClientLoader: () async => remoteClient,
              remoteVideoDownloadDestination: (RemoteVideoInfo video) async =>
                  File('${pathProviderDir.path}/${video.id.hashCode}.mp4'),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('video tab mixes interconnect remote videos into the main grid', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // 多端库联合视图（spec §2.1，撤独立远端分区）：远端互联视频以占位卡混排进
    // 主网格——卡片在、带云角标 ☁。UI 巡检 PR-4：封面不再内嵌下载 IconButton
    // （卡内嵌套焦点目标 + 热区 <48dp），下载收敛到长按 / 右键面板。
    expect(find.text('Remote Episode'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>('remote_video_cloud_badge_remote_video-1'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey<String>('remote_video_download_remote_video-1'),
      ),
      findsNothing,
      reason: '封面内嵌下载按钮已撤（UI 巡检 PR-4），下载走长按面板',
    );

    final String source = File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync();
    expect(source, isNot(contains('浏览电脑')));
    expect(source.toLowerCase(), isNot(contains('computer')));
  });

  testWidgets('remote video uses the video card cover layout', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      const ValueKey<String>('remote_video_card_remote_video-1'),
    );
    expect(card, findsOneWidget);
    expect(
      find.descendant(
        of: card,
        matching: find.byKey(
          const ValueKey<String>('remote_video_cover_remote_video-1'),
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('remote video card opens the remote stream path', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // BUG-2835：「全部视频」多了一行筛选，800x600 视口里卡片可能落在折线下。
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
    );
    await _pumpUntil(tester, () => remoteClient.streamUrlRequests.isNotEmpty);

    expect(remoteClient.streamUrlRequests, <String>['remote/video-1']);
  });

  testWidgets('remote video stages subtitle with host sidecar extension', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // BUG-2835：「全部视频」多了一行筛选，800x600 视口里卡片可能落在折线下。
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
    );
    await _pumpUntil(
      tester,
      () => remoteClient.subtitleDestinations.isNotEmpty,
    );

    expect(remoteClient.subtitleDestinations.single, endsWith('.vtt'));
  });

  testWidgets('remote video download action downloads to this device', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    // UI 巡检 PR-4：封面内嵌下载按钮已撤，下载入口 = 长按卡片弹面板 → 「下载」。
    // BUG-2835：「全部视频」多了一行筛选，800x600 视口里卡片可能落在折线下。
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
    );
    await tester.pumpAndSettle();
    await tester.longPress(
      find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.remote_video_download));
    await _pumpUntil(tester, () => remoteClient.downloadedIds.isNotEmpty);

    expect(remoteClient.downloadedIds, <String>['remote/video-1']);
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (int i = 0; i < 20; i++) {
    if (done()) return;
    await tester.pump(const Duration(milliseconds: 50));
  }
}

class _FakeRemoteVideoClient implements RemoteVideoClient {
  _FakeRemoteVideoClient({required this.coverPath});

  final String coverPath;
  final List<String> downloadedIds = <String>[];
  final List<String> streamUrlRequests = <String>[];
  final List<String> subtitleDestinations = <String>[];

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async => <RemoteVideoInfo>[
    RemoteVideoInfo.fromJson(<String, Object?>{
      'id': 'remote/video-1',
      'title': 'Remote Episode',
      'sizeBytes': 1024,
      'hasSubtitle': true,
      'coverPath': coverPath,
    }),
  ];

  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    streamUrlRequests.add(id);
    return const RemoteVideoStreamUrls(
      streamUrl: 'http://127.0.0.1:1/api/library/videos/remote/video-1/stream',
      subtitleUrl:
          'http://127.0.0.1:1/api/library/videos/remote/video-1/subtitle',
      subtitleFileName: 'remote-video-1.ja.vtt',
    );
  }

  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    void Function(double progress)? onProgress,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async {
    subtitleDestinations.add(dest.path);
    await dest.writeAsString(
      'WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nSubtitle\n',
    );
    onProgress?.call(1);
  }

  @override
  Future<void> downloadRemoteVideo(
    String id,
    File dest, {
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    downloadedIds.add(id);
    await dest.writeAsBytes(<int>[1, 2, 3]);
    onProgress?.call(1);
  }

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

final List<int> _tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
  'AAAADUlEQVR42mP8z8BQDwAFgwJ/l5YV3wAAAABJRU5ErkJggg==',
);
