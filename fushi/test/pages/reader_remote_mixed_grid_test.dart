import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_library_source.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/shell_layout.dart';
import '../helpers/book_stream_overrides.dart';

/// 多端库联合视图（spec 2026-07-12 §2.1/§2.4/§2.5）书架占位卡混排 widget 守卫：
///  ① 远端书以占位卡混排进主网格（不再独立分区），带云角标 ☁；
///  ② 本地已有同 bookKey 的书不重复（只显示本地卡，远端占位去重隐藏）；
///  ③ 「显示远端条目」开关关闭 → 占位卡全部不渲染；
///  ④ 远端目录拉取失败 → 占位卡不出现（离线=只剩本地；此处本地空 → 空态占位）。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_mixed_grid_book_pp',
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
  late AppModel appModel;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory storeDir = Directory.systemTemp.createTempSync(
      'fushi_mixed_grid_book_store',
    );
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp(RemoteBookClient client) => ProviderScope(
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
      child: MaterialApp(
        theme: gridShellTheme(),
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: Scaffold(
          body: ReaderFushiHistoryPage(
            remoteBookSourcesLoader: () async => <RemoteBookClient>[client],
          ),
        ),
      ),
    ),
  );

  String safeKey(String title) =>
      sanitizeTtuFilename(title).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  testWidgets('远端书混排进主 SliverGrid 且带云角标', (WidgetTester tester) async {
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(title: 'Remote Book', hasContent: true),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    final Finder card = find.byKey(
      ValueKey<String>('remote_book_card_${safeKey('Remote Book')}'),
    );
    expect(card, findsOneWidget);
    expect(
      find.byKey(
        ValueKey<String>('remote_book_cloud_badge_${safeKey('Remote Book')}'),
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: card, matching: find.byType(SliverGrid)),
      findsOneWidget,
      reason: '远端占位卡必须是主散卡网格（SliverGrid）的一个 cell（混排，非独立分区）',
    );
  });

  testWidgets('本地已有同 bookKey 的书不重复渲染远端占位', (WidgetTester tester) async {
    final String key = sanitizeTtuFilename('Dup Book');
    final Directory extractDir = Directory(
      '${pathProviderDir.path}/dup_extract',
    )..createSync();
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: 'Dup Book',
        epubPath: '${extractDir.path}/x.epub',
        extractDir: rootRegistry.toStored(extractDir.path),
        chapterCount: 1,
        chaptersJson: '["a"]',
        importedAt: 0,
      ),
    );

    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(title: 'Dup Book', hasContent: true),
          RemoteBookInfo(title: 'Only Remote Book', hasContent: true),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(ValueKey<String>('remote_book_card_${safeKey('Dup Book')}')),
      findsNothing,
      reason: '本地已有同 bookKey → 远端占位去重隐藏',
    );
    expect(
      find.byKey(
        ValueKey<String>('remote_book_card_${safeKey('Only Remote Book')}'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('「显示远端条目」开关关闭 → 占位卡全部不渲染', (WidgetTester tester) async {
    await prefs.setShowRemoteEntries(false);
    await tester.pumpWidget(
      buildApp(
        _ListFakeRemoteBookClient(const <RemoteBookInfo>[
          RemoteBookInfo(title: 'Remote Book', hasContent: true),
        ]),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        ValueKey<String>('remote_book_card_${safeKey('Remote Book')}'),
      ),
      findsNothing,
      reason: '开关关闭时远端占位卡不得渲染',
    );
  });

  testWidgets('远端目录拉取失败 → 占位卡不出现（只剩本地）', (WidgetTester tester) async {
    await tester.pumpWidget(buildApp(_ThrowingRemoteBookClient()));
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        ValueKey<String>('remote_book_card_${safeKey('Remote Book')}'),
      ),
      findsNothing,
      reason: '远端目录拉取失败时占位卡不出现',
    );
    // 本地空 + 远端失败 → 只剩本地库（此处为空态占位提示，非崩溃）。
    expect(find.text(t.reader_no_books_added), findsOneWidget);
  });
}

class _ListFakeRemoteBookClient implements RemoteBookClient {
  _ListFakeRemoteBookClient(this._books);
  final List<RemoteBookInfo> _books;

  @override
  RemoteBookSourceKind get remoteSourceKind =>
      RemoteBookSourceKind.interconnect;

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async => _books;

  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    await destination.writeAsBytes(<int>[1]);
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

/// listRemoteBooks 抛异常 → 页面走 failed 门控（占位卡不出现）。
class _ThrowingRemoteBookClient implements RemoteBookClient {
  @override
  RemoteBookSourceKind get remoteSourceKind =>
      RemoteBookSourceKind.interconnect;

  @override
  String get remoteLibrarySourceId => kInterconnectRemoteLibrarySourceId;

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async =>
      throw const SocketException('offline');

  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
    Future<void>? cancelSignal,
  }) async {}

  @override
  Future<RemoteBookProgress> remoteBookProgress(String bookKey) async =>
      RemoteBookProgress.empty;

  @override
  Future<void> putRemoteBookProgress(
    String bookKey,
    RemoteBookProgress progress,
  ) async {}
}
