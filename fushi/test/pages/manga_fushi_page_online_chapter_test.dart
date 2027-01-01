import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/pages/implementations/manga_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/kavita_progress_dto.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/real_until.dart';

/// 在线书架条目在阅读器里的三条路（设计稿 2026-09-12 §5「阅读器」+ 2026-09-26
/// 补记）：当前章**已下载** → 章目录当本地卷装载、不打源；**未下载** → 在线直读
/// （不落章目录、不入队、不给 OCR 入口）；**直读失败** → 退回「本章未下载」态，
/// 入队按钮在、返回键在。
class _FakeAdapter implements OnlineMangaRuntimeAdapter {
  int resolveCalls = 0;
  final List<int> fetchedPages = <int>[];

  /// 为真时像真源一样给页表和页图；为假时模拟源不可用。
  bool serve = false;

  static final Uint8List png = Uint8List.fromList(
    img.encodePng(img.Image(width: 60, height: 90)),
  );

  @override
  OnlineMangaRuntimeKind kind = OnlineMangaRuntimeKind.mihon;

  @override
  bool get isSupportedOnThisPlatform => true;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async => 'Fake';

  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async =>
      OnlineMangaRefreshResult(series: entry.series, chapters: entry.chapters);

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) async {
    resolveCalls++;
    if (!serve) throw const SocketException('source unavailable');
    return <OnlineMangaPageRef>[
      for (int index = 0; index < 3; index++)
        HttpMangaPageRef(
          index: index,
          url: 'https://example.invalid${chapter.key}/$index.png',
          referer: 'https://example.invalid',
        ),
    ];
  }

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) async {
    if (!serve) throw const SocketException('source unavailable');
    fetchedPages.add(page.index);
    return png;
  }

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async => <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
}

class _MangaTestAppModel extends AppModel {
  _MangaTestAppModel(this._db, this._library, this._temp)
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _MangaTestAppModelTheme();
    // 偏好与来源偏好（覆盖标题、阅读器设置）落在同一份内存库上；调用方先装载
    // `db.prefsCore`。生产里两者由初始化接好（偏好装载 + 库会话接来源）。
    wirePreferencesForTesting(PreferencesRepository(_db));
    MediaSource.setDatabase(_db);
    addTearDown(() => MediaSource.clearDatabase(_db));
  }

  final FushiDatabase _db;
  final OnlineMangaLibraryService _library;
  final Directory _temp;

  /// 在线直读的页缓存根（`manga_stream_cache/`）落在这里。
  @override
  Directory get temporaryDirectory => _temp;

  /// 朗读起播先解析这部漫画的作品身份（`resolveTtsMediaVoiceScope` → 系列选角档案
  /// `<databaseDirectory>/tts_cast`），真实 AppModel 启动时一定设好这个目录。
  @override
  Directory get databaseDirectory => _temp;

  /// 导航面板的封面与书架同一条解析（先看用户换过的封面），要这个目录；真实 AppModel
  /// 启动时一定设好。
  @override
  Directory get thumbnailsDirectory => _temp;

  @override
  FushiDatabase get database => _db;

  @override
  OnlineSourcesHost createOnlineSources() =>
      _FixedLibraryOnlineSources(this, _library);

  // 工具栏布局走 prefsRepo（测试里为 null）：给出厂布局。
  @override
  MangaControlLayout mangaControlLayoutFor({required bool compact}) =>
      MangaControlLayout.defaults;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _MangaTestAppModelPrefs
            ? prefsRepo
            : _MangaTestAppModelPrefs(prefsRepo),
      );
}

/// [_MangaTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _MangaTestAppModelPrefs extends PreferencesRepository {
  _MangaTestAppModelPrefs(super.base) : super.sharing();

  @override
  bool get lowMemoryMode => false;

  @override
  double get popupMaxWidth => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupMaxHeight => 360;

  @override
  bool get popupBottomDocked => false;

  @override
  String get mangaSpreadPreference => 'auto';

  @override
  String get mangaReadingDirection => 'rtl';

  @override
  int get mangaZoomPercent => 100;

  @override
  int get mangaZoomSensitivity => kMangaZoomSensitivityDefault;

  @override
  String get mangaPageAnimation => MangaPageAnimation.slide.key;

  @override
  String get mangaPageAnimationSpeed => PageTurnAnimationSpeed.normal.key;

  @override
  bool get mangaPageTurnFollowDrag => kMangaPageTurnFollowDragDefault;

  @override
  double get mangaSwipePageTurnSensitivity =>
      kMangaSwipePageTurnSensitivityDefault;

  @override
  bool get mangaTapZonePaging => true;

  // 固定顶栏：测试默认要看得见栏里的按钮（悬浮态默认收起）。
  @override
  bool get mangaChromeFloating => false;

  @override
  bool get mangaVolumeKeyPaging => false;

  // 进入即整卷 OCR（MangaReaderOcrController.maybeStartVolume）开书就读这三项：测试里 prefsRepo 是
  // null，不覆写就在开书后抛 _TypeError。与 manga_fushi_page_test 同口径显式走
  // manual，免得 widget 测试去碰原生 OCR 后端。
  @override
  MangaReaderPreferences get mangaReaderPreferences =>
      const MangaReaderPreferences(ocrTrigger: 'manual');

  @override
  String get mangaOcrEnginePreference => 'local_onnx';

  @override
  String get mangaOcrLensLanguage => 'ja';
}

/// [_MangaTestAppModel] 覆写的 [ThemeNotifier] 成员。
class _MangaTestAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// 本平台没有内置 OCR：任何识别入口探测下来都是「没有可用引擎」。
class _NoBuiltinOcrService implements MangaOcrService {
  @override
  bool get isSupportedPlatform => false;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => const MangaOcrModelStatus(
    detectorReady: false,
    recognizerReady: false,
    diskBytes: 0,
    totalBytes: 1,
  );

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

Widget _harness(
  AppModel appModel,
  String bookKey, {
  MangaOcrWizardEngines? ocrEngines,
}) => ProviderScope(
  overrides: <Override>[
    platformServicesProvider.overrideWithValue(testPlatformServices()),
    appProvider.overrideWith((ref) => appModel),
  ],
  child: TranslationProvider(
    child: MaterialApp(
      builder: (BuildContext context, Widget? child) =>
          child ?? const SizedBox.shrink(),
      home: MangaFushiPage(
        item: _item(bookKey),
        bookKey: bookKey,
        ocrEnginesOverride: ocrEngines,
      ),
    ),
  ),
);

MediaItem _item(String bookKey) => MediaItem(
  mediaIdentifier: 'fushi://book/$bookKey',
  mediaSourceIdentifier: 'reader_manga',
  title: 'Test Manga',
  mediaTypeIdentifier: 'reader',
  position: 0,
  duration: 1,
  canDelete: false,
  canEdit: true,
);

const List<OnlineMangaChapter> _chapters = <OnlineMangaChapter>[
  OnlineMangaChapter(
    key: '/chapter/2',
    name: 'Chapter 2',
    number: 2,
    raw: <String, Object?>{'url': '/chapter/2'},
  ),
  OnlineMangaChapter(
    key: '/chapter/1',
    name: 'Chapter 1',
    number: 1,
    raw: <String, Object?>{'url': '/chapter/1'},
  ),
];

OnlineMangaLibraryEntry _entry() => const OnlineMangaLibraryEntry(
  runtime: OnlineMangaRuntimeKind.mihon,
  extensionPackage: 'org.example.fixture',
  sourceId: '1',
  series: OnlineMangaSeries(
    key: '/series/fixture',
    title: 'Fixture series',
    raw: <String, Object?>{'url': '/series/fixture'},
  ),
  chapters: _chapters,
);

Future<void> _writeDownloadedChapter(
  String bookDir,
  String chapterKey, {
  int extraPages = 0,
}) async {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapterKey);
  final Directory images = mangaChapterImagesDirectory(chapterDir);
  await images.create(recursive: true);
  await File(p.join(images.path, 'page-000001.jpg')).writeAsBytes(<int>[1]);
  await File(p.join(images.path, 'page-000002.jpg')).writeAsBytes(<int>[2]);
  for (int i = 0; i < extraPages; i++) {
    await File(
      p.join(images.path, 'page-00000${i + 3}.jpg'),
    ).writeAsBytes(<int>[3 + i]);
  }
  await mangaChapterJsonFile(chapterDir).writeAsString(
    jsonEncode(<String, Object?>{
      'pages': <Map<String, Object?>>[
        <String, Object?>{
          'url': 'images/page-000001.jpg',
          'width': 100,
          'height': 150,
          'blocks': <Object?>[],
        },
        <String, Object?>{
          'url': 'images/page-000002.jpg',
          'width': 100,
          'height': 150,
          'blocks': <Object?>[],
        },
        for (int i = 0; i < extraPages; i++)
          <String, Object?>{
            'url': 'images/page-00000${i + 3}.jpg',
            'width': 100,
            'height': 150,
            'blocks': <Object?>[],
          },
      ],
    }),
  );
}

const String _kavitaChapterKey = '201';

OnlineMangaLibraryEntry _kavitaEntry() => const OnlineMangaLibraryEntry(
  runtime: OnlineMangaRuntimeKind.kavita,
  extensionPackage: '',
  sourceId: 'srv',
  series: OnlineMangaSeries(
    key: '42',
    title: 'Kavita series',
    raw: <String, Object?>{'libraryId': 1},
  ),
  chapters: <OnlineMangaChapter>[
    OnlineMangaChapter(
      key: _kavitaChapterKey,
      name: 'Chapter 1',
      number: 1,
      raw: <String, Object?>{'volumeId': 11, 'pages': 4},
    ),
  ],
);

/// 本机起的假 Kavita：读进度恒回 [page]（时刻 = 现在），记下推上来的页。
class _KavitaServer {
  _KavitaServer._(this._http, this.page) {
    _http.listen((HttpRequest request) async {
      final String body = await utf8.decodeStream(request);
      final Object? reply;
      switch (request.uri.path) {
        case '/api/Plugin/authenticate':
          reply = <String, Object?>{'token': 'jwt'};
        case '/api/Reader/get-progress':
          reply = kavitaProgressDto(
            chapterId: 201,
            pageNum: page,
            modifiedAt: DateTime.now(),
          );
        case '/api/Reader/progress':
          page = (jsonDecode(body) as Map<String, Object?>)['pageNum']! as int;
          pushedPages.add(page);
          reply = null;
        case '/api/Reader/mark-multiple-read':
          page = _pages;
          reply = null;
        case '/api/Reader/chapter-info':
          reply = <String, Object?>{'pages': _pages};
        default:
          reply = null;
      }
      request.response.headers.contentType = ContentType.json;
      if (reply != null) request.response.write(jsonEncode(reply));
      await request.response.close();
    });
  }

  static Future<_KavitaServer> start({required int page}) async =>
      _KavitaServer._(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        page,
      );

  static const int _pages = 4;

  final HttpServer _http;
  int page;
  final List<int> pushedPages = <int>[];

  KavitaServerConfig get config => KavitaServerConfig(
    id: 'srv',
    name: 'Kavita',
    serverUrl: Uri.parse('http://127.0.0.1:${_http.port}'),
    apiKey: 'K',
    allowInsecureHttp: true,
  );

  Future<void> stop() => _http.close(force: true);
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) => untilRealAsync(
  () async {
    if (finder.evaluate().isNotEmpty) return true;
    await tester.pump();
    return finder.evaluate().isNotEmpty;
  },
  what: 'finder 出现',
  interval: const Duration(milliseconds: 20),
);

void main() {
  late Directory root;
  late FushiDatabase db;
  late _FakeAdapter adapter;
  late OnlineMangaLibraryService library;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('manga_reader_online_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    adapter = _FakeAdapter();
    library = OnlineMangaLibraryService(
      database: db,
      rootDirectory: Directory(p.join(root.path, 'legacy')),
      adapter: adapter,
    );
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    await db.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  testWidgets('在线条目 + 当前章已下载 → 章目录当本地卷装载，正常渲染', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      // 新读者从最旧一话（列表末尾 = Chapter 1）开始。
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );

      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_content_ready')),
      );
    });
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('manga_content_ready')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_not_downloaded')),
      findsNothing,
    );
    expect(adapter.resolveCalls, 0, reason: '已下载的章不打源');
    // 章节选择器入口只有书架在线条目才有。
    final Finder chapters = find.byKey(
      const ValueKey<String>('manga_reader_chapters'),
    );
    expect(chapters, findsOneWidget);
    // 章节按钮在底部悬浮工具栏的导航组里（拇指区，优先级仅次于快捷设置）。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('manga_reader_toolbar')),
        matching: chapters,
      ),
      findsOneWidget,
    );
    // 点开是右侧导航面板，停在章节段，不是底部弹层。
    await tester.runAsync(() async {
      await tester.tap(chapters);
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_reader_chapter_drawer')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await tester.pump();
    });
    // 侧栏进场是 M3E 弹簧（[FushiMotion.long]，落位前有轻微过冲）：推满整段
    // 转场再量位置，否则读到的是过冲中的瞬时位置。
    await tester.pump(FushiMotion.long + const Duration(milliseconds: 50));
    expect(
      find.byKey(const ValueKey<String>('manga_reader_chapter_drawer')),
      findsOneWidget,
    );
    expect(
      tester
          .getRect(
            find.byKey(const ValueKey<String>('fushi_reader_side_sheet')),
          )
          .right,
      closeTo(600, 24),
      reason: '导航面板从右侧打开',
    );
    expect(find.byType(BottomSheet), findsNothing);
    // 打开即记「选了这一章」。
    final EpubBookRow after = (await db.getEpubBook(bookKey))!;
    expect(
      OnlineMangaLibraryEntry.tryParse(
        after.sourceMetadata,
      )!.currentChapter?.key,
      '/chapter/1',
    );
  });

  // BUG-5655 的章级等价物：章节式作品的当前章开着时，互联按章 LWW 落进来的更新章状态——
  // 阅读器没翻过就跟过去，关书 flush 不把它盖回去（各章进度归章状态仓的章会话）。
  testWidgets('章节式作品开着某章时外部落地：没翻过就跟过去，关书不盖回', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db, library, root);
    const String chapterKey = '/chapter/1';
    final Finder currentPage = find.byKey(
      const ValueKey<String>('manga_slider_current_page'),
    );

    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        chapterKey,
      );
      final int opened = DateTime.now().millisecondsSinceEpoch - 60000;
      Future<void> land(int page, int stamp) async => expect(
        await landMangaChapterStates(
          db,
          bookUid: row.uid,
          incoming: <String, RemoteMangaChapterState>{
            chapterKey: RemoteMangaChapterState(
              lastPage: page,
              lastFraction: 0,
              pageCount: 2,
              readAt: null,
              updatedAtMs: stamp,
            ),
          },
          nowMs: DateTime.now().millisecondsSinceEpoch,
        ),
        <String>[chapterKey],
      );
      // 本机上次读到这一章第 2 页。
      await land(1, opened);

      await tester.pumpWidget(_harness(appModel, row.bookKey));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_content_ready')),
      );
      await tester.pump();
      expect(tester.widget<Text>(currentPage).data, '2');

      // 另一台设备把这一章读回第 1 页，经互联按章 LWW 落到本机。
      await land(0, DateTime.now().millisecondsSinceEpoch + 1000);
      await untilRealAsync(() async {
        await tester.pump();
        return tester.widget<Text>(currentPage).data == '1';
      }, what: 'reader followed the external chapter landing to page 1');

      await tester.pumpWidget(const SizedBox.shrink());
      await ExitFlushRegistry.instance.flushAll();
      expect(
        (await MangaProgressStore(
          db,
        ).chapter(bookUid: row.uid, chapterKey: chapterKey))?.page,
        0,
      );
    });
  });

  // BUG-6834：冲突弹窗没选就关掉，关书补报的是**屏上的页**，它未必等于本地存的页
  // （读完的章从头看、双页展开报一屏的首页）。没选就不推，接着翻页也不算选；下次打开再问，选了
  // 本机才推。
  for (final ({
        String name,
        Size view,
        int localPage,
        bool finished,
        int serverPage,
        String landing,
        int turned,
      })
      c
      in <
        ({
          String name,
          Size view,
          int localPage,
          bool finished,
          int serverPage,
          String landing,
          int turned,
        })
      >[
        (
          name: '读完的章从头看',
          view: const Size(600, 1000),
          localPage: 3,
          finished: true,
          serverPage: 2,
          landing: '1',
          turned: 1,
        ),
        (
          name: '双页展开',
          view: const Size(1200, 700),
          localPage: 2,
          finished: false,
          serverPage: 1,
          landing: '2',
          turned: 3,
        ),
      ]) {
    testWidgets('Kavita 冲突没裁决（${c.name}）：关书、翻页都不推，下次选了本机才推', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = c.view;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      adapter.kind = OnlineMangaRuntimeKind.kavita;
      final HttpOverrides? overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      addTearDown(KavitaApiRegistry.instance.closeAll);
      final Finder currentPage = find.byKey(
        const ValueKey<String>('manga_slider_current_page'),
      );

      await tester.runAsync(() async {
        final _KavitaServer server = await _KavitaServer.start(
          page: c.serverPage,
        );
        try {
          await _MangaTestAppModel(
            db,
            library,
            root,
          ).prefsRepo.setKavitaServers(<KavitaServerConfig>[server.config]);
          final EpubBookRow row = await library.add(_kavitaEntry());
          await _writeDownloadedChapter(
            rootRegistry.localPathOrEmpty(row.extractDir),
            _kavitaChapterKey,
            extraPages: 2,
          );
          // 本机存的页与服务器不同、从没一致过：分不出谁新 = 冲突。
          final int now = DateTime.now().millisecondsSinceEpoch;
          await landMangaChapterStates(
            db,
            bookUid: row.uid,
            incoming: <String, RemoteMangaChapterState>{
              _kavitaChapterKey: RemoteMangaChapterState(
                lastPage: c.localPage,
                lastFraction: 0,
                pageCount: 4,
                readAt: c.finished ? now : null,
                updatedAtMs: now,
              ),
            },
            nowMs: now,
          );

          Future<void> openAnd(void Function(BuildContext) answer) async {
            // 页面拆掉时 ProviderScope 连 AppModel 一起释放：每次开书一份新的。
            await tester.pumpWidget(
              _harness(_MangaTestAppModel(db, library, root), row.bookKey),
            );
            final Finder dialog = find.byKey(
              const ValueKey<String>('kavita-progress-conflict'),
            );
            await _pumpUntil(tester, dialog);
            // 点空白关不掉。
            await tester.tapAt(Offset.zero);
            await tester.pump(const Duration(milliseconds: 500));
            expect(dialog, findsOneWidget);
            answer(tester.element(dialog));
            await _pumpUntil(
              tester,
              find.byKey(const ValueKey<String>('manga_content_ready')),
            );
            await untilRealAsync(() async {
              await tester.pump(const Duration(milliseconds: 50));
              return dialog.evaluate().isEmpty;
            }, what: 'conflict dialog closed');
          }

          Future<void> closeBook() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await ExitFlushRegistry.instance.flushAll();
          }

          void dismiss(BuildContext context) => Navigator.of(context).pop();
          final List<String> notices = <String>[];
          final MineNoticeHost host = MineNoticeHost.claim(
            isForeground: () => true,
            showMine: (_) {},
            show: (HostedNotice notice) => notices.add(notice.message),
          );
          addTearDown(host.release);
          await openAnd(dismiss);
          expect(notices, contains(t.kavita_progress_conflict_paused));
          expect(tester.widget<Text>(currentPage).data, startsWith(c.landing));
          await closeBook();

          // 再开一次、没选、真翻一页。
          await openAnd(dismiss);
          final String? before = tester.widget<Text>(currentPage).data;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await untilRealAsync(() async {
            await tester.pump();
            return tester.widget<Text>(currentPage).data != before;
          }, what: 'reader turned one page');
          // 不推，本机进度照常保存。
          await untilRealAsync(
            () async =>
                (await db.getMangaChapterState(
                  bookUid: row.uid,
                  chapterKey: _kavitaChapterKey,
                ))?.lastPage ==
                c.turned,
            what: 'the turned page was saved locally',
          );
          await closeBook();
          // 第三次选本机：推送按先后逐个发，前两次关书要是推过，会排在前面。
          await openAnd(
            (BuildContext context) =>
                Navigator.of(context).pop(KavitaSyncAction.pushLocal),
          );
          await closeBook();
          await untilRealAsync(
            () async => server.pushedPages.contains(c.turned),
            what: 'the turned page reached the server',
          );
          // 翻到末页还会接着标已读：等它也到了再关服务器。
          await untilRealAsync(
            () async => c.turned < 3 || server.page == 4,
            what: 'the finished chapter was marked read',
          );
          expect(server.pushedPages, <int>[c.turned]);
        } finally {
          await server.stop();
        }
      });
    });
  }

  testWidgets('读到一半选「使用 Kavita」：漫画跳到那一页，本机存的也是它，不再推', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 700); // 双页展开。
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    adapter.kind = OnlineMangaRuntimeKind.kavita;
    final HttpOverrides? overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    addTearDown(KavitaApiRegistry.instance.closeAll);
    final Finder currentPage = find.byKey(
      const ValueKey<String>('manga_slider_current_page'),
    );

    await tester.runAsync(() async {
      final _KavitaServer server = await _KavitaServer.start(page: 0);
      try {
        final _MangaTestAppModel appModel = _MangaTestAppModel(
          db,
          library,
          root,
        );
        await appModel.prefsRepo.setKavitaServers(<KavitaServerConfig>[
          server.config,
        ]);
        final EpubBookRow row = await library.add(_kavitaEntry());
        await _writeDownloadedChapter(
          rootRegistry.localPathOrEmpty(row.extractDir),
          _kavitaChapterKey,
          extraPages: 2,
        );
        await tester.pumpWidget(_harness(appModel, row.bookKey));
        await _pumpUntil(
          tester,
          find.byKey(const ValueKey<String>('manga_content_ready')),
        );
        server.page = 2; // 别的设备读到第 3 页，双页展开时与第 2 页同屏。
        for (int i = 0; i < 2; i++) {
          final String? before = tester.widget<Text>(currentPage).data;
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await untilRealAsync(() async {
            await tester.pump();
            return tester.widget<Text>(currentPage).data != before;
          }, what: 'reader turned one page');
        }
        final String? turned = tester.widget<Text>(currentPage).data;
        final Finder adopt = find.byKey(
          const ValueKey<String>('kavita-progress-conflict-server'),
        );
        await untilRealAsync(() async {
          await tester.pump(const Duration(milliseconds: 50));
          return adopt.evaluate().isNotEmpty;
        }, what: 'the push was refused and the user asked');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(adopt);
        await untilRealAsync(() async {
          await tester.pump(const Duration(milliseconds: 50));
          return tester.widget<Text>(currentPage).data != turned;
        }, what: 'reader jumped');
        expect(tester.widget<Text>(currentPage).data, startsWith('2'));
        // 停着不动、关书：防抖和补报都不落、不推。
        await Future<void>.delayed(const Duration(seconds: 1));
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        await ExitFlushRegistry.instance.flushAll();
        expect(
          (await db.getMangaChapterState(
            bookUid: row.uid,
            chapterKey: _kavitaChapterKey,
          ))?.lastPage,
          2,
        );
        expect(server.pushedPages, isEmpty);
        expect(server.page, 2);
      } finally {
        await server.stop();
      }
    });
  });

  testWidgets('联网打开 Kavita 上读完的漫画、不翻页就关：服务器与本机都还是读完', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    adapter.kind = OnlineMangaRuntimeKind.kavita;
    final HttpOverrides? overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    addTearDown(KavitaApiRegistry.instance.closeAll);

    await tester.runAsync(() async {
      final _KavitaServer server = await _KavitaServer.start(page: 4);
      try {
        await _MangaTestAppModel(
          db,
          library,
          root,
        ).prefsRepo.setKavitaServers(<KavitaServerConfig>[server.config]);
        final EpubBookRow row = await library.add(_kavitaEntry());
        await _writeDownloadedChapter(
          rootRegistry.localPathOrEmpty(row.extractDir),
          _kavitaChapterKey,
          extraPages: 2,
        );
        final int now = DateTime.now().millisecondsSinceEpoch;
        await landMangaChapterStates(
          db,
          bookUid: row.uid,
          incoming: <String, RemoteMangaChapterState>{
            _kavitaChapterKey: RemoteMangaChapterState(
              lastPage: 3,
              lastFraction: 0,
              pageCount: 4,
              readAt: now,
              updatedAtMs: now,
            ),
          },
          nowMs: now,
        );
        // 开两次：第一次关书要是把本机页改成落点，第二次打开就会把它推上去。
        for (int i = 0; i < 2; i++) {
          await tester.pumpWidget(
            _harness(_MangaTestAppModel(db, library, root), row.bookKey),
          );
          await _pumpUntil(
            tester,
            find.byKey(const ValueKey<String>('manga_content_ready')),
          );
          expect(
            tester
                .widget<Text>(
                  find.byKey(
                    const ValueKey<String>('manga_slider_current_page'),
                  ),
                )
                .data,
            startsWith('1'),
            reason: '读完的章从头看',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await ExitFlushRegistry.instance.flushAll();
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        expect(server.pushedPages, isEmpty);
        expect(server.page, 4);
        final MangaChapterStateRow state = (await db.getMangaChapterState(
          bookUid: row.uid,
          chapterKey: _kavitaChapterKey,
        ))!;
        expect(state.lastPage, 3);
        expect(state.readAt, isNotNull);
      } finally {
        await server.stop();
      }
    });
  });

  testWidgets('在线条目 + 当前章未下载且直读失败 → 「本章未下载」态：入队按钮在、返回键在', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_not_downloaded')),
      );
    });
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('manga_chapter_not_downloaded')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_content_ready')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_reader_back_button')),
      findsOneWidget,
      reason: '出口不随内容存亡',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_reader_enqueue_download')),
      findsOneWidget,
    );
    expect(adapter.resolveCalls, 1, reason: '先试了在线直读，源不可用才退到这一态');

    // 点「下载」→ 任务表里出现 queued 行（worker 未启动，行停在 queued）。
    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_reader_enqueue_download')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    final MangaDownloadJobRow? job = await db.findMangaDownloadJob(
      kind: MangaDownloadJobKind.chapter,
      bookKey: bookKey,
      chapterKey: '/chapter/1',
    );
    expect(job, isNotNull);
    expect(job!.status, MangaDownloadJobStatus.queued);
  });

  testWidgets('在线条目 + 当前章未下载 → 在线直读：不入队、不落章目录、不给 OCR 入口', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    adapter.serve = true;
    final _MangaTestAppModel appModel = _MangaTestAppModel(db, library, root);

    late String bookKey;
    late String bookDir;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
      await tester.pumpWidget(_harness(appModel, bookKey));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_content_ready')),
      );
    });
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('manga_content_ready')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_not_downloaded')),
      findsNothing,
    );
    expect(adapter.resolveCalls, 1);
    expect(adapter.fetchedPages, contains(0), reason: '落点页开书前先取');
    // 直读不产生下载：章目录判据仍是「未下载」，任务表空。真实文件 IO 必须在
    // runAsync 里跑，FakeAsync 区里 await 它会永远挂住。
    final EpubBookRow after = (await db.getEpubBook(bookKey))!;
    final bool downloaded = (await tester.runAsync(
      () => isChapterDownloaded(
        rootRegistry.localPathOrEmpty(after.extractDir),
        '/chapter/1',
      ),
    ))!;
    expect(downloaded, isFalse);
    expect(
      Directory(p.join(bookDir, 'chapters')).existsSync()
          ? Directory(p.join(bookDir, 'chapters')).listSync()
          : const <FileSystemEntity>[],
      isEmpty,
      reason: '直读页只进临时缓存，不碰章下载目录',
    );
    expect(await db.listMangaDownloadJobs(), isEmpty);
    // 页缓存在 app 临时目录下。
    expect(
      Directory(p.join(root.path, 'manga_stream_cache')).existsSync(),
      isTrue,
    );
    // 开读即记「选了这一章」。
    expect(
      OnlineMangaLibraryEntry.tryParse(
        after.sourceMetadata,
      )!.currentChapter?.key,
      '/chapter/1',
    );
  });

  // 漫画朗读（Vfy9mU3-OV）：手动触发模式下的直读章，点「朗读」也要起页级识别。
  // 修复前直读识别启动（现 `MangaReaderOcrController.maybeStartStreaming`）的 manual 门把朗读挡在门外，识别器根本没起，
  // 朗读只能以笼统的「本页文字未能识别」停下；修复后识别真的启动，探测到没有
  // 引擎时给出「没有可用的 OCR 引擎」。
  testWidgets('手动触发 + 直读章：点「朗读」起页级识别（无引擎时如实报无引擎）', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final EnginePaths previousPaths = enginePaths;
    final Directory support = Directory(p.join(root.path, 'support'))
      ..createSync(recursive: true);
    enginePaths = FixedEnginePaths(
      documents: support,
      support: support,
      temp: support,
    );
    addTearDown(() => enginePaths = previousPaths);
    adapter.serve = true;
    final _MangaTestAppModel appModel = _MangaTestAppModel(db, library, root);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(
        _harness(
          appModel,
          bookKey,
          ocrEngines: MangaOcrWizardEngines(
            service: _NoBuiltinOcrService(),
            initialEnginePreference: 'local_onnx',
            initialLensLanguage: 'ja',
            lensLanguageSetter: (_) async {},
          ),
        ),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_content_ready')),
      );
    });
    await tester.pump();

    final Finder button = find.byKey(
      const ValueKey<String>('manga_reader_read_aloud_button'),
    );
    expect(button, findsOneWidget);
    await tester.tap(button);
    // 状态读数是播放条左侧的 `_BarLabel`（带 tooltip / 圆点），文字在它里面的 Text。
    final Finder status = find.descendant(
      of: find.byKey(const ValueKey<String>('manga_read_aloud_status')),
      matching: find.byType(Text),
    );
    await tester.runAsync(() async {
      await untilRealAsync(
        () async {
          await tester.pump();
          final Iterable<Text> texts = tester.widgetList<Text>(status);
          return texts.isNotEmpty &&
              texts.first.data != t.manga_read_aloud_waiting_ocr;
        },
        what: 'read-aloud status left "waiting for OCR"',
        interval: const Duration(milliseconds: 50),
      );
    });
    await tester.pump();
    expect(status, findsOneWidget);
    expect(tester.widget<Text>(status).data, t.manga_reader_ocr_unavailable);
  });

  // 直读章在阅读器内不触发、不接回任何**整卷** OCR（设计稿 2026-09-12 §1.3）；
  // 2026-10-01 补记（BUG-2822）起改走页级的边看边识别。顶栏按钮在窄窗会折进溢出
  // 菜单、widget 层断言不稳，所以在源码层钉住每个入口的门。
  test('在线直读章：阅读器内每个整卷 OCR 入口都过 _noChapterOcr 门', () {
    final String source = File(
      'lib/src/media/manga/reader/page/manga_reader_ocr_controller.dart',
    ).readAsStringSync();
    expect(
      source,
      contains(
        'bool get _noChapterOcr =>\n'
        '      _host.ocrHostChapterNotDownloaded || _host.ocrHostStreamingChapter;',
      ),
    );
    for (final String head in <String>[
      'bool get showManualVolumeAction =>',
      'bool get showRerunVolumeAction =>',
      'Future<void> rerunVolume() async {',
      'void _syncVolumeJob() {',
      'Future<void> maybeStartVolume({bool userInitiated = false}) async {',
    ]) {
      final int start = source.indexOf(head);
      expect(start, isNonNegative, reason: head);
      expect(
        source.substring(start, start + 600),
        contains('_noChapterOcr'),
        reason: '$head 必须挡住在线直读章',
      );
    }
    // 装载尾部的缓存恢复 / 任务接回 / 进入即识别在直读时整段跳过，改起页级识别
    // （BUG-2822）。
    final DartSource ocrSrc = DartSource(source);
    final FunctionBody onPresented = ocrSrc.body('onChapterPresented');
    final IfStatement streamingIf = nodesOf<IfStatement>(onPresented)
        .singleWhere(
          (IfStatement stmt) => stmt.expression.toSource() == 'streaming',
        );
    final String streamingBranch = ocrSrc.code(streamingIf.thenStatement);
    expect(
      streamingBranch,
      contains('maybeStartStreaming()'),
      reason: '直读章就绪时要起边看边识别',
    );
    expect(
      nodesOf<ReturnStatement>(streamingIf.thenStatement),
      isNotEmpty,
      reason: '直读分支必须早退，跳过整卷缓存恢复与整卷识别',
    );
    final int streamingEnd = streamingIf.end;
    expect(
      callsNamed(onPresented, '_recoverIncrementalCache').single.offset,
      greaterThan(streamingEnd),
      reason: '整卷缓存恢复必须在直读分支 return 之后',
    );
    expect(
      callsNamed(onPresented, 'maybeStartVolume').single.offset,
      greaterThan(streamingEnd),
    );
    // 页面换上装好的一章（loaderHostAdoptChapter）尾部把这一段整体交给 OCR controller。
    expect(
      File(
        'lib/src/media/manga/reader/manga_fushi_page.dart',
      ).readAsStringSync(),
      contains(
        '_ocr.onChapterPresented(\n'
        '      row: chapter.row,\n'
        '      payload: payload,\n'
        '      streaming: chapter.streaming,\n'
        '    );',
      ),
    );
  });
}

/// 在线源域替身：书架服务一律给测试那份。
class _FixedLibraryOnlineSources extends OnlineSourcesHost {
  _FixedLibraryOnlineSources(super.context, this._library);

  final OnlineMangaLibraryService _library;

  @override
  OnlineMangaLibraryService onlineMangaLibraryService(
    OnlineMangaRuntimeKind runtime,
  ) => _library;
}
