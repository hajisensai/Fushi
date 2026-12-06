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
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_core/fushi_core.dart';

import 'reader_history_source_corpus.dart';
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
      'fushi_remote_video_dl_pp',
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
  late AppModel appModel;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_remote_video_dl_store',
    );
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp({required RemoteVideoClient client}) => ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          home: Scaffold(
            body: HomeVideoPage(
              repo: VideoBookRepository(db),
              // #792 分区化：home 分区只渲染 dashboard 概览，远端占位卡所在的
              // 混排墙（_buildLocalVideoSlivers）搬进了 series 分区，钉住它。
              section: VideoLibrarySection.allVideos,
              remoteVideoClientLoader: () async => client,
              remoteVideoDownloadDestination: (RemoteVideoInfo v) async =>
                  File('${pathProviderDir.path}/${v.id.hashCode}.mp4'),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('#6 远端与本地同 bookUid 的视频在配对区被去重隐藏', (WidgetTester tester) async {
    // 本地已有 video/dup（与远端某条同 id）。
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/dup'),
        title: Value('Local Dup'),
        videoPath: Value(rootRegistry.toStored('/abs/dup.mp4')),
      ),
    );

    await tester.pumpWidget(
      buildApp(
        client: _ListFakeRemoteVideoClient(<RemoteVideoInfo>[
          RemoteVideoInfo(id: 'video/dup', title: 'Dup On Remote'),
          RemoteVideoInfo(id: 'video/only-remote', title: 'Only Remote'),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    // 去重：远端的 Dup 卡片不再出现，只剩 only-remote。
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_video_dup')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('remote_video_card_video_only-remote')),
      findsOneWidget,
    );
  });

  testWidgets('#3 远端视频下载中显示进度徽章（进行中反馈），下载按钮被替换', (WidgetTester tester) async {
    final _GatedFakeRemoteVideoClient client = _GatedFakeRemoteVideoClient();
    await tester.pumpWidget(buildApp(client: client));
    await tester.pumpAndSettle();

    // 点下载（UI 巡检 PR-4：封面内嵌下载按钮已撤，入口 = 长按卡片弹面板 →
    // 「下载」）：进入下载中态，badge 出现（用户看到进行中反馈）。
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
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(
        const ValueKey<String>('remote_video_downloading_remote_video-1'),
      ),
      findsOneWidget,
    );

    // 收尾：放行下载让 finally 跑完，避免 pending future 泄漏告警。
    client.completer.complete();
    await tester.pump();
  });

  test('#3 源码守卫：视频/书下载 client==null 走明确提示分支（不再静默 return）', () {
    final String video = File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync();
    // _downloadRemote 的 client==null 分支里必须弹 remote_video_unavailable。
    expect(video, contains('t.remote_video_unavailable'));
    // 下载必须接 onProgress 才能给进行中反馈。
    expect(video, contains('onProgress:'));

    final String book = readReaderHistorySource();
    expect(book, contains('t.remote_book_unavailable'));
    expect(book, contains('onProgress:'));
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
  }) async {
    await dest.writeAsBytes(<int>[1]);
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

class _GatedFakeRemoteVideoClient implements RemoteVideoClient {
  final Completer<void> completer = Completer<void>();

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async => <RemoteVideoInfo>[
    RemoteVideoInfo(id: 'remote/video-1', title: 'Gated'),
  ];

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
  }) async {
    onProgress?.call(0.3);
    await completer.future;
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
