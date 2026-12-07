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
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_library_section.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout;
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlock;

import '../helpers/shell_tab.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/real_until.dart';
import '../helpers/book_stream_overrides.dart';

// TODO-768 / BUG-416: long-press on a remote book/video card must open the
// options dialog (like local cards) instead of downloading (book card) or doing
// nothing (video card). Short-press behaviour is unchanged.
void main() {
  setUp(() => showShellTabForTest(HomeTab.video));

  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_remote_longpress_pp',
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
  late File remoteCover;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_remote_longpress_store',
    );
    remoteCover = File('${storeDir.path}/remote-cover.png')
      ..writeAsBytesSync(_tinyPngBytes);
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildBookShelf(
    _FakeRemoteBookClient client, {
    ShellContentLayout layout = ShellContentLayout.grid,
  }) => ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      completedEpubBookKeysOneShotOverride(),
      fushiBooksProvider.overrideWith(
        (ref, language) => Future<List<MediaItem>>.value(const <MediaItem>[]),
      ),
      srtBooksProvider.overrideWith(
        (ref) => Future<List<SrtBook>>.value(const <SrtBook>[]),
      ),
    ],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: shellLayoutTheme(layout),
          builder: (BuildContext context, Widget? child) =>
              child ?? const SizedBox.shrink(),
          home: Scaffold(
            body: ReaderFushiHistoryPage(
              remoteBookSourcesLoader: () async => <RemoteBookClient>[client],
              remoteBookDownloadDestination: (RemoteBookInfo book) async =>
                  File('${pathProviderDir.path}/${book.title.hashCode}.epub'),
              remoteBookImporter: (File file) async => 'local-book-key',
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('long-press remote book card opens the action dialog instead of '
      'downloading (BUG-416)', (WidgetTester tester) async {
    final _FakeRemoteBookClient client = _FakeRemoteBookClient(
      coverPath: remoteCover.path,
    );
    await tester.pumpWidget(buildBookShelf(client));
    await tester.pumpAndSettle();

    await tester.longPress(
      find.byKey(const ValueKey<String>('remote_book_card_Remote_Book')),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.remote_book_info), findsOneWidget);
    expect(
      client.downloadedTitles,
      isEmpty,
      reason: 'long-press must open the dialog, not download immediately',
    );
  });

  testWidgets('tapping the remote book card still downloads (BUG-416)', (
    WidgetTester tester,
  ) async {
    final _FakeRemoteBookClient client = _FakeRemoteBookClient(
      coverPath: remoteCover.path,
    );
    await tester.pumpWidget(buildBookShelf(client));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('remote_book_card_Remote_Book')),
      );
      await untilReal(
        () => client.downloadedTitles.isNotEmpty,
        what: 'remote book downloaded',
        interval: const Duration(milliseconds: 50),
      );
    });
    await tester.pump();

    expect(client.downloadedTitles, <String>[
      'Remote Book',
    ], reason: 'short tap on a remote book card downloads it');
  });

  Widget buildVideoTab(
    _FakeRemoteVideoClient client, {
    ShellContentLayout layout = ShellContentLayout.grid,
  }) => ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => appModel)],
    child: TranslationProvider(
      child: withShortcutScope(
        MaterialApp(
          theme: shellLayoutTheme(layout),
          home: Scaffold(
            body: HomeVideoPage(
              repo: VideoBookRepository(db),
              // #792 起远端卡所在的混排墙在 series 分区。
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

  testWidgets(
    'long-press remote video card opens the action dialog without starting '
    'playback (BUG-416)',
    (WidgetTester tester) async {
      final _FakeRemoteVideoClient client = _FakeRemoteVideoClient(
        coverPath: remoteCover.path,
      );
      await tester.pumpWidget(buildVideoTab(client));
      await tester.pumpAndSettle();

      // BUG-2835：「全部视频」多了一行筛选，800x600 视口里卡片可能落在折线下。
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
      );
      await tester.pumpAndSettle();
      await tester.longPress(
        find.byKey(const ValueKey<String>('remote_video_card_remote_video-1')),
      );
      await tester.pumpAndSettle();

      expect(find.text(t.remote_video_info), findsOneWidget);
      expect(
        find.byType(VideoFushiPage),
        findsNothing,
        reason: 'long-press must open the dialog, not the remote player',
      );
    },
  );

  // 拼贴（产品默认布局）下远端占位卡换成封面色块，卡壳与手势不变：长按同样弹
  // 选项面板、不下载 / 不播放。
  testWidgets('collage layout: long-press remote book block opens the action '
      'dialog instead of downloading (BUG-416)', (WidgetTester tester) async {
    final _FakeRemoteBookClient client = _FakeRemoteBookClient(
      coverPath: remoteCover.path,
    );
    await tester.pumpWidget(
      buildBookShelf(client, layout: ShellContentLayout.collage),
    );
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      const ValueKey<String>('remote_book_card_Remote_Book'),
    );
    expect(
      find.descendant(of: card, matching: find.byType(FushiCoverBlock)),
      findsOneWidget,
    );
    await tester.longPress(card);
    await tester.pumpAndSettle();

    expect(find.text(t.remote_book_info), findsOneWidget);
    expect(client.downloadedTitles, isEmpty);
  });

  testWidgets('collage layout: long-press remote video block opens the action '
      'dialog without starting playback (BUG-416)', (
    WidgetTester tester,
  ) async {
    final _FakeRemoteVideoClient client = _FakeRemoteVideoClient(
      coverPath: remoteCover.path,
    );
    await tester.pumpWidget(
      buildVideoTab(client, layout: ShellContentLayout.collage),
    );
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      const ValueKey<String>('remote_video_card_remote_video-1'),
    );
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: card, matching: find.byType(FushiCoverBlock)),
      findsOneWidget,
    );
    await tester.longPress(card);
    await tester.pumpAndSettle();

    expect(find.text(t.remote_video_info), findsOneWidget);
    expect(find.byType(VideoFushiPage), findsNothing);
  });

  test('remote book card onLongPress is bound to _showRemoteBookDialog '
      '(BUG-416 guard)', () {
    final String src = File(
      'lib/src/pages/implementations/reader_history/remote.part.dart',
    ).readAsStringSync();
    expect(
      src,
      contains('onLongPress: () => _showRemoteBookDialog(book)'),
      reason: 'long-press must open the options dialog',
    );
    expect(
      src,
      isNot(contains('onLongPress: () => _downloadRemoteBook(book)')),
      reason: 'long-press must NOT download directly (regression guard)',
    );
  });

  test('remote video card gates onLongPress and opens _showRemoteVideoDialog '
      '(BUG-416 guard)', () {
    final String src = File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync();
    final int cardStart = src.indexOf('Widget _buildRemoteVideoCard(');
    final int cardEnd = src.indexOf(
      'Widget _buildRemoteVideoCover(',
      cardStart,
    );
    expect(cardStart, greaterThanOrEqualTo(0));
    expect(cardEnd, greaterThan(cardStart));
    final String card = src.substring(cardStart, cardEnd);
    expect(
      RegExp(
        r'onLongPress:\s*_selectionMode\s*\?\s*null\s*:\s*'
        // #3515 起多传 `selectable:`（合集里的远端卡不可单独勾选）。
        r'\(\)\s*=>\s*_showRemoteVideoDialog\(\s*video\b',
      ).hasMatch(card),
      isTrue,
      reason:
          'normal mode must open the dialog; selection mode must yield '
          'the gesture to SelectionDragArea',
    );
    expect(
      RegExp(
        r'onLongPress:[\s\S]{0,160}_(?:openRemote|downloadRemote)\(',
      ).hasMatch(card),
      isFalse,
      reason: 'long-press must neither play nor download directly',
    );
  });
}

class _FakeRemoteBookClient implements RemoteBookClient {
  _FakeRemoteBookClient({required this.coverPath});

  final String coverPath;
  final List<String> downloadedTitles = <String>[];

  @override
  RemoteBookSourceKind get remoteSourceKind =>
      RemoteBookSourceKind.interconnect;

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async => <RemoteBookInfo>[
    RemoteBookInfo.fromJson(<String, Object?>{
      'title': 'Remote Book',
      'hasContent': true,
      'coverPath': coverPath,
      // 巡检 PR-3：「信息」入口只在有附加元数据（hasAudiobook）时显示——
      // 本 fake 带有声书，动作面板断言（含 remote_book_info）保持原语义。
      'hasAudiobook': true,
    }),
  ];

  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
  }) async {
    downloadedTitles.add(title);
    await destination.writeAsBytes(<int>[1, 2, 3]);
    onProgress?.call(1);
  }

  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async =>
      RemoteBookProgress.empty;

  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {}
}

class _FakeRemoteVideoClient implements RemoteVideoClient {
  _FakeRemoteVideoClient({required this.coverPath});

  final String coverPath;
  final List<String> streamUrlRequests = <String>[];

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteVideoInfo>> listRemoteVideos() async => <RemoteVideoInfo>[
    RemoteVideoInfo.fromJson(<String, Object?>{
      'id': 'remote_video-1',
      'title': 'Remote Episode',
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
    );
  }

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

final List<int> _tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
  'AAAADUlEQVR42mP8z8BQDwAFgwJ/l5YV3wAAAABJRU5ErkJggg==',
);
