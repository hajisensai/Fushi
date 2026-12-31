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
import '../helpers/shortcut_scope.dart';
import '../helpers/book_stream_overrides.dart';

/// 拍板台 pr4581-remote-sources（coexist）：书架的远端书来源互联与云盘**并存**。
///  ① 两个来源的书一起混排，同一本书只出一张卡（互联优先）；
///  ② 一个来源拉取失败不连坐另一个来源的卡；
///  ③ 每本书按条目找回自己的来源下载（云盘独有的书走云盘，不走互联）。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory pathProviderDir;
  setUpAll(() {
    pathProviderDir = Directory.systemTemp.createTempSync(
      'fushi_remote_coexist_pp',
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
      'fushi_remote_coexist_store',
    );
    appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: storeDir);
    appModel.populateLanguages();
  });

  tearDown(() async {
    await db.close();
  });

  Widget buildApp(List<RemoteBookClient> sources) => ProviderScope(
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
          builder: (BuildContext context, Widget? child) =>
              child ?? const SizedBox.shrink(),
          home: Scaffold(
            body: ReaderFushiHistoryPage(
              remoteBookSourcesLoader: () async => sources,
              remoteBookDownloadDestination: (RemoteBookInfo book) async =>
                  File('${pathProviderDir.path}/${book.title.hashCode}.epub'),
              remoteBookImporter: (File file) async => null,
            ),
          ),
        ),
      ),
    ),
  );

  String safeKey(String title) =>
      sanitizeTtuFilename(title).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
  Finder card(String title) =>
      find.byKey(ValueKey<String>('remote_book_card_${safeKey(title)}'));

  _FakeSource host() => _FakeSource(
    kInterconnectRemoteLibrarySourceId,
    RemoteBookSourceKind.interconnect,
    const <RemoteBookInfo>[
      RemoteBookInfo(title: 'Shared Book', bookKey: 'shared', hasContent: true),
      RemoteBookInfo(title: 'Host Book', bookKey: 'host', hasContent: true),
    ],
  );
  _FakeSource cloud() => _FakeSource(
    'cloud:webDav',
    RemoteBookSourceKind.cloud,
    const <RemoteBookInfo>[
      // 云盘的 bookKey 是书文件夹定位符（与互联不同值域）：靠书名认出同一本。
      RemoteBookInfo(
        title: 'Shared Book',
        bookKey: 'folder-1',
        hasContent: true,
      ),
      RemoteBookInfo(
        title: 'Cloud Book',
        bookKey: 'folder-2',
        hasContent: true,
      ),
    ],
  );

  testWidgets('互联与云盘并存：两边的书都在，同一本只出一张卡', (WidgetTester tester) async {
    await tester.pumpWidget(buildApp(<RemoteBookClient>[host(), cloud()]));
    await tester.pumpAndSettle();

    expect(card('Shared Book'), findsOneWidget);
    expect(card('Host Book'), findsOneWidget);
    expect(
      card('Cloud Book'),
      findsOneWidget,
      reason: '此前「有互联就只用互联」，云盘独有的书在书架上看不到',
    );
  });

  testWidgets('一个来源拉取失败不连坐另一个来源的卡', (WidgetTester tester) async {
    await tester.pumpWidget(
      buildApp(<RemoteBookClient>[
        _FakeSource(
          kInterconnectRemoteLibrarySourceId,
          RemoteBookSourceKind.interconnect,
          const <RemoteBookInfo>[],
          failList: true,
        ),
        cloud(),
      ]),
    );
    await tester.pumpAndSettle();

    expect(card('Cloud Book'), findsOneWidget);
    expect(card('Shared Book'), findsOneWidget);
  });

  testWidgets('每本书按自己的来源下载：重叠的走互联，云盘独有的走云盘', (WidgetTester tester) async {
    final _FakeSource h = host();
    final _FakeSource c = cloud();
    await tester.pumpWidget(buildApp(<RemoteBookClient>[h, c]));
    await tester.pumpAndSettle();

    // 下载链有真文件 IO 与进度动画：真异步与假时钟交替推进，不用 pumpAndSettle。
    Future<void> settle() async {
      for (int i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(card('Cloud Book'));
    await settle();
    await tester.tap(card('Shared Book'));
    await settle();

    expect(c.downloaded, <String>['folder-2']);
    expect(h.downloaded, <String>['shared']);
  });
}

class _FakeSource implements RemoteBookClient {
  _FakeSource(
    this.remoteLibrarySourceId,
    this.remoteSourceKind,
    this._books, {
    this.failList = false,
  });

  @override
  final String remoteLibrarySourceId;

  @override
  final RemoteBookSourceKind remoteSourceKind;

  final List<RemoteBookInfo> _books;
  final bool failList;
  final List<String> downloaded = <String>[];

  @override
  Future<List<RemoteBookInfo>> listRemoteBooks() async {
    if (failList) throw const SocketException('offline');
    return _books;
  }

  @override
  Future<void> getRemoteBook(
    String title,
    File destination, {
    void Function(double progress)? onProgress,
    Future<void>? cancelSignal,
  }) async {
    downloaded.add(title);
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
