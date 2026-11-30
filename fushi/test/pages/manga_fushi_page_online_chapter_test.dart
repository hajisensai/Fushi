import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/base_source_page.dart';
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
import 'package:fushi/src/reader/reader_session_remote.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../helpers/test_platform_services.dart';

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
  OnlineMangaRuntimeKind get kind => OnlineMangaRuntimeKind.mihon;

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
    if (!serve) throw StateError('source unavailable');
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
    if (!serve) throw StateError('source unavailable');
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
    : super(testPlatformServices());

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

  @override
  FushiDatabase get database => _db;

  /// 跳转记录顶栏图标订阅的是 [PreferencesRepository] 本身
  /// （`JumpHistoryPrefsListenable.fromRepository`），不经可覆写的 AppModel getter：
  /// 给一份建在同一内存库上的真实偏好仓库（未加载 = 全部出厂默认）。
  late final PreferencesRepository _prefs = PreferencesRepository(_db);

  @override
  PreferencesRepository get prefsRepo => _prefs;

  @override
  OnlineMangaLibraryService onlineMangaLibraryService(
    OnlineMangaRuntimeKind runtime,
  ) => _library;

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
  double get appUiScale => 1.0;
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

  // 工具栏布局走 prefsRepo（测试里为 null）：给出厂布局。
  @override
  MangaControlLayout mangaControlLayoutFor({required bool compact}) =>
      MangaControlLayout.defaults;
  @override
  bool get mangaVolumeKeyPaging => false;

  // 进入即整卷 OCR（_maybeStartVolumeOcr）开书就读这三项：测试里 prefsRepo 是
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
  int pages = 2,
}) async {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapterKey);
  final Directory images = mangaChapterImagesDirectory(chapterDir);
  await images.create(recursive: true);
  final List<Map<String, Object?>> pageJson = <Map<String, Object?>>[];
  for (int index = 1; index <= pages; index++) {
    final String name = 'page-${index.toString().padLeft(6, '0')}.jpg';
    await File(p.join(images.path, name)).writeAsBytes(<int>[index]);
    pageJson.add(<String, Object?>{
      'url': 'images/$name',
      'width': 100,
      'height': 150,
      'blocks': <Object?>[],
    });
  }
  await mangaChapterJsonFile(
    chapterDir,
  ).writeAsString(jsonEncode(<String, Object?>{'pages': pageJson}));
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (int i = 0; i < 60; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
}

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
      await _writeDownloadedChapter(row.extractDir, '/chapter/1');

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
    // 点开是左侧侧栏，不是底部弹层。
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
    // 转场再量位置，否则读到的是过冲中的瞬时 left。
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
          .left,
      0,
      reason: '章节目录从左侧打开',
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
      bookDir = row.extractDir;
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
      () => isChapterDownloaded(after.extractDir, '/chapter/1'),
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
  // 修复前 `_maybeStartStreamingOcr` 的 manual 门把朗读挡在门外，识别器根本没起，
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
      for (int i = 0; i < 80; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
        final Iterable<Text> texts = tester.widgetList<Text>(status);
        if (texts.isNotEmpty &&
            texts.first.data != t.manga_read_aloud_waiting_ocr) {
          break;
        }
      }
    });
    await tester.pump();
    expect(status, findsOneWidget);
    expect(tester.widget<Text>(status).data, t.manga_reader_ocr_unavailable);
  });

  // 直读章在阅读器内不触发、不接回任何**整卷** OCR（设计稿 2026-09-12 §1.3）；
  // 2026-10-01 补记（BUG-2822）起改走页级的边看边识别。顶栏按钮在窄窗会折进溢出
  // 菜单、widget 层断言不稳，所以在源码层钉住每个入口的门。
  // BUG-5623：只开章、不翻页就关（退出 flush 走 `_persistPosition`），章状态与书级
  // 位置都不许换上新的 updatedAt。章状态按章 LWW 同步，换了戳就会盖掉别的设备在
  // 这一章上更远的（离线）进度。
  group('开章不翻页就关不改写进度时钟（BUG-5623）', () {
    const int stamp = 1000;

    Future<void> openThenClose(
      WidgetTester tester,
      String bookKey, {
      void Function()? beforeClose,
    }) async {
      final _MangaTestAppModel appModel = _MangaTestAppModel(db, library, root);
      await tester.runAsync(() async {
        await tester.pumpWidget(_harness(appModel, bookKey));
        await _pumpUntil(
          tester,
          find.byKey(const ValueKey<String>('manga_content_ready')),
        );
        expect(
          find.byKey(const ValueKey<String>('manga_content_ready')),
          findsOneWidget,
        );
        // 等过翻页落盘的 600ms 防抖，再走关书路径（返回键 → onWillPop 的第一步）。
        await Future<void>.delayed(const Duration(milliseconds: 800));
        await tester.pump();
        beforeClose?.call();
        await tester
            .state<BaseSourcePageState<MangaFushiPage>>(
              find.byType(MangaFushiPage),
            )
            .onSourcePagePop();
      });
    }

    testWidgets('读到一半的章：章状态与书级位置原样保留', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late String bookKey;
      late String uid;
      await tester.runAsync(() async {
        final EpubBookRow row = await library.add(_entry());
        bookKey = row.bookKey;
        uid = row.uid;
        await _writeDownloadedChapter(row.extractDir, '/chapter/1', pages: 3);
        // 别的设备同步来的进度：第 2 页（0 起 = 1），戳是旧的。
        await db.upsertMangaChapterStatesWhere(
          bookUid: uid,
          rows: <MangaChapterStateRow>[
            MangaChapterStateRow(
              bookUid: uid,
              chapterKey: '/chapter/1',
              lastPage: 1,
              lastFraction: -1,
              pageCount: 3,
              updatedAt: stamp,
            ),
          ],
          replaces: (_, _) => true,
        );
        await db.upsertReaderPosition(
          ReaderPositionsCompanion(
            bookUid: Value<String>(uid),
            sectionIndex: const Value<int>(1),
            normCharOffset: const Value<int>(0),
            charOffset: const Value<int>(0),
            updatedAt: const Value<int>(stamp),
          ),
        );
      });

      await openThenClose(tester, bookKey);

      await tester.runAsync(() async {
        final MangaChapterStateRow? state = await db.getMangaChapterState(
          bookUid: uid,
          chapterKey: '/chapter/1',
        );
        expect(state, isNotNull);
        expect(state!.lastPage, 1, reason: '落回上次那一页');
        expect(state.readAt, isNull);
        expect(state.updatedAt, stamp, reason: '没翻页 = 章状态没变，时钟不动');
        final ReaderPositionRow? position = await db.getReaderPosition(uid);
        expect(position, isNotNull);
        expect(position!.sectionIndex, 1);
        expect(position.updatedAt, stamp, reason: '书级位置同理');
      });
    });

    // 双页布局里，存下的页是一屏的第二页（单页布局的设备同步来的进度）：落在
    // [1,2] 这一屏、报上来的是首页 1。按页号比会把原地没动当成移动，关书时把章状态
    // 改写成第 1 页并换上新戳（真 app 探针 manga_chapter_close_restamp_probe_itest
    // 实测复现）。
    testWidgets('双页布局、存在一屏的第二页：原样保留', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late String bookKey;
      late String uid;
      await tester.runAsync(() async {
        final EpubBookRow row = await library.add(_entry());
        bookKey = row.bookKey;
        uid = row.uid;
        await _writeDownloadedChapter(row.extractDir, '/chapter/1', pages: 5);
        await db.upsertMangaChapterStatesWhere(
          bookUid: uid,
          rows: <MangaChapterStateRow>[
            MangaChapterStateRow(
              bookUid: uid,
              chapterKey: '/chapter/1',
              lastPage: 2,
              lastFraction: -1,
              pageCount: 5,
              updatedAt: stamp,
            ),
          ],
          replaces: (_, _) => true,
        );
        await db.upsertReaderPosition(
          ReaderPositionsCompanion(
            bookUid: Value<String>(uid),
            sectionIndex: const Value<int>(2),
            normCharOffset: const Value<int>(0),
            charOffset: const Value<int>(0),
            updatedAt: const Value<int>(stamp),
          ),
        );
      });

      await openThenClose(
        tester,
        bookKey,
        beforeClose: () {
          // 证明真的是双页布局：封面独占一屏，第 2 页在 [1,2] 这一屏，当前页报首页 1。
          expect(readerSessionRemotes.current.value?.snapshot()?.pageIndex, 1);
        },
      );

      await tester.runAsync(() async {
        final MangaChapterStateRow? state = await db.getMangaChapterState(
          bookUid: uid,
          chapterKey: '/chapter/1',
        );
        expect(state, isNotNull);
        expect(state!.lastPage, 2, reason: '存下的页还在这一屏里，不改写');
        expect(state.updatedAt, stamp, reason: '没翻页 = 章状态没变，时钟不动');
        final ReaderPositionRow? position = await db.getReaderPosition(uid);
        expect(position!.sectionIndex, 2);
        expect(position.updatedAt, stamp, reason: '书级位置同理');
      });
    });

    testWidgets('没读过的章：开了就关不建章状态行', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late String bookKey;
      late String uid;
      await tester.runAsync(() async {
        final EpubBookRow row = await library.add(_entry());
        bookKey = row.bookKey;
        uid = row.uid;
        await _writeDownloadedChapter(row.extractDir, '/chapter/1', pages: 3);
      });

      await openThenClose(tester, bookKey);

      await tester.runAsync(() async {
        // 一行 lastPage 0 的新戳会让作品页「继续阅读」落到这章上，同步时还会盖掉别的
        // 设备在这章上的进度。
        expect(
          await db.getMangaChapterState(bookUid: uid, chapterKey: '/chapter/1'),
          isNull,
        );
      });
    });
  });

  test('在线直读章：阅读器内每个整卷 OCR 入口都过 _noChapterOcr 门', () {
    final String source = File(
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    ).readAsStringSync();
    expect(
      source,
      contains(
        'bool get _noChapterOcr => _chapterNotDownloaded || _streamingChapter;',
      ),
    );
    for (final String head in <String>[
      'bool get _showManualVolumeOcrAction =>',
      'bool get _showRerunVolumeOcrAction =>',
      'Future<void> _rerunVolumeOcr() async {',
      'void _syncVolumeOcrJob() {',
      'Future<void> _maybeStartVolumeOcr({bool userInitiated = false}) async {',
    ]) {
      final int start = source.indexOf(head);
      expect(start, isNonNegative, reason: head);
      expect(
        source.substring(start, start + 400),
        contains('_noChapterOcr'),
        reason: '$head 必须挡住在线直读章',
      );
    }
    // 装载尾部的缓存恢复 / 任务接回 / 进入即识别在直读时整段跳过，改起页级识别
    // （BUG-2822）。
    final int tail = source.indexOf('    if (streaming) {');
    expect(tail, isNonNegative);
    final String rest = source.substring(tail, tail + 900);
    final int streamingReturn = rest.indexOf('return;');
    expect(streamingReturn, isNonNegative);
    expect(
      rest.substring(0, streamingReturn),
      contains('_maybeStartStreamingOcr()'),
      reason: '直读章就绪时要起边看边识别',
    );
    expect(
      rest.indexOf('_recoverIncrementalOcrCache('),
      greaterThan(streamingReturn),
      reason: '整卷缓存恢复必须在直读分支 return 之后',
    );
    expect(
      rest.indexOf('_maybeStartVolumeOcr()'),
      greaterThan(streamingReturn),
    );
  });
}
