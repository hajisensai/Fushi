import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/media/video/host_episode_index.dart';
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
import 'package:fushi/src/utils/components/cover_badge.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';

/// 2026-10-25 库页材质定版（用户：「全部都不用角标设计」）：视频库卡片的封面上
/// 不再压任何角标——原字幕 / 云端 / 播放列表集数三处 [CoverBadge] 撤掉，「远端」
/// 与集数信息挪进封面下的副行（[ShelfCardMeta]，前导 ☁）。断言封面内零角标、
/// 信息在副行，防止角标回潮。
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_cover_badge_pp',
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

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_cover_badge_store',
    );
    platformServices = testPlatformServices();
    ankiRepository = FakeAnkiRepository();
    appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp(_FakeRemoteVideoClient client) => ProviderScope(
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
            // #792 分区化后远端占位卡混排进 series 分区的混排墙，钉住该分区。
            section: VideoLibrarySection.allVideos,
            remoteVideoClientLoader: () async => client,
            remoteVideoDownloadDestination: (RemoteVideoInfo v) async =>
                File('${pathProviderDir.path}/${v.id.hashCode}.mp4'),
          ),
        ),
      ),
    ),
  );

  testWidgets('远端占位卡封面上零角标，远端 / 集数进副行', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 单张远端占位卡同时具备旧三种角标的条件：hasSubtitle + episodes>1 + 远端。
    await tester.pumpWidget(buildApp(_FakeRemoteVideoClient()));
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      const ValueKey<String>('remote_video_card_remote_video-1'),
    );
    expect(card, findsOneWidget);

    expect(
      find.descendant(of: card, matching: find.byType(CoverBadge)),
      findsNothing,
      reason: '封面上不再压任何角标（字幕 / 云 / 集数）',
    );

    // 「远端」标识挂在封面下的文字块上（稳定 key 沿用），前导 ☁ + 副行文案。
    final Finder meta = find.byKey(
      const ValueKey<String>('remote_video_cloud_badge_remote_video-1'),
    );
    expect(meta, findsOneWidget);
    final ShelfCardMeta metaWidget = tester.widget<ShelfCardMeta>(meta);
    expect(metaWidget.leadingIcon, FushiIcons.cloud);
    expect(
      metaWidget.subtitle,
      '${t.home_remote_source} · ${t.video_playlist_episodes(count: 2)}',
    );
    expect(
      find.descendant(of: meta, matching: find.text(metaWidget.subtitle!)),
      findsOneWidget,
    );
  });

  test('source guard: 视频库卡片封面不再画集数 / 云 / 字幕角标', () {
    final String src = File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync();
    expect(src, isNot(contains('_buildPlaylistBadge')), reason: '集数角标已挪进副行');
    expect(
      src,
      isNot(contains('CoverBadge(icon: Icons.subtitles_outlined')),
      reason: '字幕角标已撤',
    );
    expect(
      src,
      isNot(contains('CoverProgressStrip(')),
      reason: '封面底边进度条已挪进副行下的进度条',
    );
    expect(
      src,
      contains('ShelfCoverMaterial.glossyPoster'),
      reason: '视频库条目走光面海报材质',
    );
  });
}

class _FakeRemoteVideoClient implements RemoteVideoClient {
  _FakeRemoteVideoClient();

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async => <RemoteVideoInfo>[
    RemoteVideoInfo.fromJson(<String, Object?>{
      'id': 'remote/video-1',
      'title': 'Remote Episode',
      'sizeBytes': 1024,
      'hasSubtitle': true,
      'coverPath': _writeTinyCover().path,
      'episodes': <Map<String, Object?>>[
        <String, Object?>{'index': 0, 'title': 'EP1'},
        <String, Object?>{'index': 1, 'title': 'EP2'},
      ],
    }),
  ];

  File _writeTinyCover() {
    final File file = File(
      '${Directory.systemTemp.path}/fushi_cover_badge_cover.png',
    );
    if (!file.existsSync()) file.writeAsBytesSync(_tinyPngBytes);
    return file;
  }

  @override
  Future<RemoteVideoStreamUrls> remoteVideoStreamUrls(
    String id, {
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
  }) async => const RemoteVideoStreamUrls(
    streamUrl: 'http://127.0.0.1:1/stream',
    subtitleUrl: null,
    subtitleFileName: null,
  );

  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    void Function(double progress)? onProgress,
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

final List<int> _tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
  'AAAADUlEQVR42mP8z8BQDwAFgwJ/l5YV3wAAAABJRU5ErkJggg==',
);
