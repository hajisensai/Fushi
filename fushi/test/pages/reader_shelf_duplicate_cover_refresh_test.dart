import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/book_stream_overrides.dart';
import '../helpers/shell_layout.dart';
import '../helpers/test_platform_services.dart';

/// Issue #6352：书库网格刷新时，本地书 / SRT 有声书已经先落库并出现在当前帧列表，
/// 而远端占位态（`_lastRemoteState` / 尚未重拉完的 `_remoteBooksFuture`）仍留着
/// 同一本书 → 本地卡与远端占位卡在网格里相邻出现两张同封面卡片，进出一次触发
/// 远端对账后才恢复。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_shelf_dup_cover_pp',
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
  late Directory storeDir;
  late List<MediaItem> epubItems;
  late List<SrtBook> srtItems;
  late ProviderContainer container;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    storeDir = Directory.systemTemp.createTempSync('fushi_shelf_dup_cover');
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
    epubItems = <MediaItem>[];
    srtItems = <SrtBook>[];
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    if (storeDir.existsSync()) {
      try {
        storeDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> seedEpub(
    String bookKey,
    String title, {
    int importedAt = 100,
  }) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: title,
        epubPath: '${pathProviderDir.path}/$bookKey.epub',
        extractDir: rootRegistry.toStored(pathProviderDir.path),
        chapterCount: 1,
        chaptersJson: '["a"]',
        importedAt: importedAt,
      ),
    );
    epubItems = <MediaItem>[
      ...epubItems,
      MediaItem(
        mediaIdentifier: ReaderFushiSource.mediaIdentifierFor(bookKey),
        title: title,
        mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
        mediaSourceIdentifier: ReaderFushiSource.instance.uniqueKey,
        position: 0,
        duration: 1,
        canDelete: false,
        canEdit: true,
      ),
    ];
  }

  Future<SrtBook> seedSrt(
    String uid,
    String title, {
    int importedAt = 100,
  }) async {
    final SrtBook book = SrtBook()
      ..uid = uid
      ..title = title
      ..srtPath = '${pathProviderDir.path}/$uid.srt'
      ..importedAt = importedAt
      ..bookKey = '';
    await SrtBookRepository(db).save(book);
    final SrtBook? saved = await SrtBookRepository(db).findByUid(uid);
    final SrtBook entry = saved ?? book;
    srtItems = <SrtBook>[...srtItems, entry];
    return entry;
  }

  String safeKey(String title) =>
      sanitizeTtuFilename(title).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

  Finder epubCard(String bookKey) => find.byKey(
    ValueKey<String>(
      'book_entry_${ReaderFushiSource.mediaIdentifierFor(bookKey)}',
    ),
  );
  Finder srtCard(String uid) => find.byKey(ValueKey<String>('srt_entry_$uid'));
  Finder remoteBookCard(String title) =>
      find.byKey(ValueKey<String>('remote_book_card_${safeKey(title)}'));
  Finder remoteSrtCard(String title) =>
      find.byKey(ValueKey<String>('remote_srt_card_${safeKey(title)}'));

  Future<void> pumpPage(
    WidgetTester tester, {
    required RemoteBookClient client,
  }) async {
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    container = ProviderContainer(
      overrides: <Override>[
        appProvider.overrideWith((ref) => appModel),
        completedEpubBookKeysOneShotOverride(),
        fushiBooksProvider.overrideWith(
          (ref, language) => Future<List<MediaItem>>.value(epubItems),
        ),
        srtBooksProvider.overrideWith(
          (ref) => Future<List<SrtBook>>.value(srtItems),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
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
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('#6352：本地 EPUB 在远端态刷新前落库时，网格不得并排出现本地卡与远端占位卡', (
    WidgetTester tester,
  ) async {
    const String title = 'Duplicate Cover Novel';
    final String key = sanitizeTtuFilename(title);
    await seedEpub('existing_book', 'Existing Book', importedAt: 50);

    await pumpPage(
      tester,
      client: _StaticRemoteBookClient(
        books: const <RemoteBookInfo>[
          RemoteBookInfo(
            title: title,
            bookKey: 'Duplicate_Cover_Novel',
            hasContent: true,
            importedAt: 100,
          ),
        ],
      ),
    );
    expect(epubCard('existing_book'), findsOneWidget);
    expect(remoteBookCard(title), findsOneWidget);
    expect(epubCard(key), findsNothing);

    // 模拟刷新时序：同一本书刚通过同步 / 导入进入本地 fushiBooksProvider，
    // 但远端列表 future / _lastRemoteState 尚未重新拉取。
    await seedEpub(key, title, importedAt: 100);
    container.invalidate(fushiBooksProvider);
    await tester.pumpAndSettle();

    expect(epubCard(key), findsOneWidget, reason: '本地书卡应立即显示');
    expect(
      remoteBookCard(title),
      findsNothing,
      reason: '同书已在本帧本地列表出现，陈旧远端占位卡必须立即隐藏，不得相邻显示两张同封面卡',
    );
  });

  testWidgets('#6352：本地纯 SRT 有声书在远端态刷新前落库时，网格不得并排出现本地 SRT 与远端 SRT 卡', (
    WidgetTester tester,
  ) async {
    const String uid = 'srt-dup-01';
    const String title = 'Duplicate Cover Audio';

    await pumpPage(
      tester,
      client: _StaticRemoteBookClient(
        audiobooks: const <RemoteAudiobookInfo>[
          RemoteAudiobookInfo(
            bookKey: '',
            uid: uid,
            title: title,
            importedAt: 100,
          ),
        ],
      ),
    );
    expect(remoteSrtCard(title), findsOneWidget);
    expect(srtCard(uid), findsNothing);

    await seedSrt(uid, title, importedAt: 100);
    container.invalidate(srtBooksProvider);
    await tester.pumpAndSettle();

    expect(srtCard(uid), findsOneWidget, reason: '本地 SRT 卡应立即显示');
    expect(
      remoteSrtCard(title),
      findsNothing,
      reason: '同 uid 字幕书已在本帧本地列表出现，陈旧远端占位卡必须立即隐藏',
    );
  });

  testWidgets('#6352：书库网格列表头部插入新书刷新后，原有书卡保持稳定节点且不出现重复卡片', (
    WidgetTester tester,
  ) async {
    await seedEpub('book_a', 'Book A', importedAt: 100);
    await seedEpub('book_b', 'Book B', importedAt: 200);

    await pumpPage(tester, client: _StaticRemoteBookClient());
    expect(epubCard('book_a'), findsOneWidget);
    expect(epubCard('book_b'), findsOneWidget);

    await seedEpub('book_c', 'Book C', importedAt: 300);
    container.invalidate(fushiBooksProvider);
    await tester.pumpAndSettle();

    expect(epubCard('book_a'), findsOneWidget);
    expect(epubCard('book_b'), findsOneWidget);
    expect(epubCard('book_c'), findsOneWidget);
    expect(find.text('Book A'), findsOneWidget);
    expect(find.text('Book B'), findsOneWidget);
    expect(find.text('Book C'), findsOneWidget);
  });
}

class _StaticRemoteBookClient extends InterconnectSyncBackend {
  _StaticRemoteBookClient({
    this.books = const <RemoteBookInfo>[],
    this.audiobooks = const <RemoteAudiobookInfo>[],
  }) : super.withProbe((String url, String token) async => true);

  final List<RemoteBookInfo> books;
  final List<RemoteAudiobookInfo> audiobooks;

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async => books;

  @override
  Future<List<RemoteAudiobookInfo>> listRemoteAudiobooks() async => audiobooks;
}
