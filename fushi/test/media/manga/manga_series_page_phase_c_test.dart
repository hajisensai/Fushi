import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/online_sources_host.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/downloads/download_task_entry.dart';
import 'package:fushi/src/media/downloads/manga_download_tasks_section.dart';
import 'package:fushi/src/pages/implementations/browse_page.dart'
    show BrowseNavigationRequest, BrowseTab, externalBrowseRequest;
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiDialogAction;
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_storage.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_service.dart';
import 'package:fushi/src/media/manga/library/online_manga_runtime_adapter.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_platform_services.dart';
import '../../helpers/shortcut_scope.dart';
import '../../helpers/memory_prefs.dart';
import '../../helpers/real_until.dart';

/// 作品页阶段 C（设计稿 2026-09-12 §1.3 / §2.3 / §5）：「下载全部」、「完成后自动
/// 识别」chip、「识别本章」、「识别全部已下载」、订阅 / 新章自动下载。
class _FakeAdapter implements OnlineMangaRuntimeAdapter {
  _FakeAdapter([this.kind = OnlineMangaRuntimeKind.mihon]);

  @override
  final OnlineMangaRuntimeKind kind;

  /// 非 null 时刷新由它答复。
  Future<OnlineMangaRefreshResult> Function()? onRefresh;

  @override
  bool get isSupportedOnThisPlatform => true;

  @override
  Future<String?> sourceLabel(OnlineMangaLibraryEntry entry) async => 'Fake';

  @override
  Future<OnlineMangaRefreshResult> refresh(
    OnlineMangaLibraryEntry entry,
  ) async =>
      await onRefresh?.call() ??
      OnlineMangaRefreshResult(series: entry.series, chapters: entry.chapters);

  @override
  Future<List<OnlineMangaPageRef>> resolveChapterPages({
    required OnlineMangaLibraryEntry entry,
    required OnlineMangaChapter chapter,
  }) => throw StateError('the series page must not resolve pages');

  @override
  Future<Uint8List> fetchChapterPage(OnlineMangaPageRef page) =>
      throw StateError('the series page must not fetch pages');

  @override
  Future<List<int>> fetchCover(
    OnlineMangaLibraryEntry entry,
    String url,
  ) async => <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
}

/// 内置 ONNX 引擎「模型全就绪」的假实现：让 `probeMangaOcrEngines` 判定 localOnnx
/// 可用。任务事件流由记录型注册表替换，这里的 `ocrFolder` 不会被调到。
class _FakeOcrService implements MangaOcrService {
  @override
  bool get isSupportedPlatform => true;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => const MangaOcrModelStatus(
    detectorReady: true,
    recognizerReady: true,
    diskBytes: 1,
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

class _EnqueueRecord {
  const _EnqueueRecord({
    required this.bookKey,
    required this.managedDirectory,
    required this.engine,
    required this.mangaJsonPath,
  });

  final String bookKey;
  final String managedDirectory;
  final MangaOcrEngineId engine;
  final String mangaJsonPath;
}

/// 记录 `enqueue` 的参数；真正排进去的任务换成空事件流（立即结束），不跑真 OCR。
class _RecordingRegistry extends MangaOcrJobRegistry {
  _RecordingRegistry({this.events});

  final List<_EnqueueRecord> records = <_EnqueueRecord>[];

  /// 非 null 时用它顶替真 OCR 事件流（可控进度，BUG-2481 的横幅测试用）；
  /// 默认空流 = 任务立即结束。
  final Stream<MangaOcrBackgroundEvent>? events;

  @override
  Future<MangaOcrRunningJob?> enqueue({
    required MangaOcrBackgroundJob job,
    required String mangaJsonPath,
  }) {
    records.add(
      _EnqueueRecord(
        bookKey: job.bookKey,
        managedDirectory: job.managedDirectory,
        engine: job.engine,
        mangaJsonPath: mangaJsonPath,
      ),
    );
    return super.enqueue(
      job: MangaOcrBackgroundJob(
        bookKey: job.bookKey,
        managedDirectory: job.managedDirectory,
        engine: job.engine,
        events: events ?? const Stream<MangaOcrBackgroundEvent>.empty(),
      ),
      mangaJsonPath: mangaJsonPath,
    );
  }
}

class _TestAppModel extends AppModel {
  _TestAppModel(this._db, this._library, Directory root, {this.downloads})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    // 真 PreferencesRepository 挂在同一个内存 DB 上：chip 的写穿要能在
    // `preferences` 表里查到。
    wireLocalAudioForTesting(
      prefsRepo: PreferencesRepository(_db),
      databaseDirectory: root,
    );
  }

  final FushiDatabase _db;
  final OnlineMangaLibraryService _library;
  final List<MediaItem?> opened = <MediaItem?>[];

  /// 非 null 时顶替真下载服务（BUG-4913 用它把一轮「读任务表」钉在途中）。
  final MangaDownloadService? downloads;

  @override
  MangaDownloadService get mangaDownloadService =>
      downloads ?? super.mangaDownloadService;

  @override
  FushiDatabase get database => _db;

  @override
  OnlineSourcesHost createOnlineSources() =>
      _FixedLibraryOnlineSources(this, _library);

  @override
  Future<void> openMedia({
    required WidgetRef ref,
    required MediaSource mediaSource,
    bool killOnPop = false,
    bool pushReplacement = false,
    MediaItem? item,
    Bookmark? initialBookmarkJump,
    bool recordHistory = true,
    bool waitUntilClosed = true,
    Widget Function()? launchPageBuilder,
  }) async {
    opened.add(item);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TestAppModelPrefs
            ? prefsRepo
            : _TestAppModelPrefs(prefsRepo),
      );
}

/// [_TestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _TestAppModelPrefs extends PreferencesRepository {
  _TestAppModelPrefs(super.base) : super.sharing();

  /// 钉成内置引擎走无交互路径（不依赖出厂默认，Lens 要过上传同意闸门）。
  @override
  String get mangaOcrEnginePreference => MangaOcrEnginePreference.localOnnx.key;
}

Widget _harness(
  AppModel appModel,
  String bookKey, {
  required MangaOcrJobRegistry registry,
}) => ProviderScope(
  overrides: <Override>[
    platformServicesProvider.overrideWithValue(testPlatformServices()),
    appProvider.overrideWith((ref) => appModel),
    mangaOcrJobRegistryProvider.overrideWithValue(registry),
  ],
  child: TranslationProvider(
    child: withShortcutScope(
      MaterialApp(
        home: MangaSeriesPage(
          target: ShelfMangaSeriesTarget(bookKey),
          ocrEnginesOverride: MangaOcrWizardEngines(
            service: _FakeOcrService(),
            initialEnginePreference: 'local_onnx',
            initialLensLanguage: 'ja',
            lensLanguageSetter: (_) async {},
          ),
        ),
      ),
    ),
  ),
);

const List<OnlineMangaChapter> _chapters = <OnlineMangaChapter>[
  OnlineMangaChapter(
    key: '/chapter/3',
    name: 'Chapter 3',
    number: 3,
    raw: <String, Object?>{'url': '/chapter/3'},
  ),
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

/// 造一章「已下载」：页图 + manga.json。[withBlocks] = 这章已经识别过（blocks 非空）。
Future<void> _writeDownloadedChapter(
  String bookDir,
  String chapterKey, {
  bool withBlocks = false,
}) async {
  final Directory chapterDir = mangaChapterDirectory(bookDir, chapterKey);
  final Directory images = mangaChapterImagesDirectory(chapterDir);
  await images.create(recursive: true);
  await File(p.join(images.path, 'page-000001.jpg')).writeAsBytes(<int>[1]);
  await mangaChapterJsonFile(chapterDir).writeAsString(
    jsonEncode(<String, Object?>{
      'pages': <Map<String, Object?>>[
        <String, Object?>{
          'url': 'images/page-000001.jpg',
          'width': 100,
          'height': 150,
          'blocks': <Object?>[
            if (withBlocks)
              <String, Object?>{
                'box': <int>[0, 0, 10, 10],
                'vertical': false,
                'font_size': 12,
                'lines': <String>['x'],
              },
          ],
        },
      ],
    }),
  );
}

/// 每轮还推 50ms fake 时钟：横幅等控件由 fake zone 里的计时器 / 动画推出来，只 `pump()`
/// 不推时钟就永远等不到（旧写法靠 3 秒上限静默收场、再由 [_settle] 推出来）。
Future<void> _pumpUntil(WidgetTester tester, Finder finder) => untilRealAsync(
  () async {
    if (finder.evaluate().isNotEmpty) return true;
    await tester.pump(const Duration(milliseconds: 50));
    return finder.evaluate().isNotEmpty;
  },
  what: 'finder 出现',
  interval: const Duration(milliseconds: 20),
);

/// 等异步回调落地 + 推进动画时钟（弹出菜单的开合动画不推 duration 不会结束）。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 作品页 hero 的「⋯」更多操作（M3E 详情骨架：原 AppBar 动作、自动识别、
/// 识别全部已下载都在这里）。
const ValueKey<String> _moreKey = ValueKey<String>('online_work_more');

/// 某一章行尾的溢出菜单按钮。
Finder _chapterMenu(String chapterName) => find.descendant(
  of: find.ancestor(
    of: find.text(chapterName),
    matching: find.byType(MediaDetailItemRow),
  ),
  matching: find.byType(FushiOverflowMenu<String>),
);

void main() {
  late Directory root;
  late FushiDatabase db;
  late OnlineMangaLibraryService library;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('manga_series_phase_c_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    MediaSource.setDatabase(db);
    library = OnlineMangaLibraryService(
      database: db,
      rootDirectory: Directory(p.join(root.path, 'legacy')),
      adapter: _FakeAdapter(),
    );
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    await db.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  void sizeView(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('下载全部：已下载的不入队、再点一次不重复', (WidgetTester tester) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await tester.pumpWidget(_harness(appModel, bookKey, registry: registry));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_all')),
      );
      await _settle(tester);
    });

    List<MangaDownloadJobRow> jobs = (await tester.runAsync(
      db.listMangaDownloadJobs,
    ))!;
    expect(jobs, hasLength(2), reason: '三章里已下载的那章不入队');
    expect(jobs.map((MangaDownloadJobRow j) => j.chapterKey).toSet(), <String>{
      '/chapter/2',
      '/chapter/3',
    });
    for (final MangaDownloadJobRow job in jobs) {
      expect(job.status, MangaDownloadJobStatus.queued);
      expect(job.autoOcr, isFalse, reason: '偏好默认 false');
    }

    await tester.runAsync(() async {
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_queued')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_all')),
      );
      await _settle(tester);
    });
    jobs = (await tester.runAsync(db.listMangaDownloadJobs))!;
    expect(jobs, hasLength(2), reason: '已排队的章不重复入队');
  });

  testWidgets('作品页开着时切配置：章节排序当场换成新配置的', (WidgetTester tester) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: _RecordingRegistry()),
      );
      await _pumpUntil(tester, find.text('Chapter 1'));
    });
    double topOf(String chapter) => tester.getTopLeft(find.text(chapter)).dy;
    expect(topOf('Chapter 3'), lessThan(topOf('Chapter 1')), reason: '前提：新→旧');

    await switchProfilePrefs(appModel.prefsRepo, db, <String, Object>{
      'manga_chapter_list_newest_first': false,
    }, tester: tester);
    await tester.pump();
    expect(topOf('Chapter 3'), greaterThan(topOf('Chapter 1')));
  });

  testWidgets('自动识别 chip：写穿偏好表，随后入队的章 autoOcr=true', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey, registry: registry));
      await _pumpUntil(tester, find.byKey(_moreKey));
      expect(appModel.prefsRepo.mangaDownloadAutoOcr, isFalse);

      await tester.tap(find.byKey(_moreKey));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_auto_ocr_chip')),
      );
      await _settle(tester);
    });

    expect(appModel.prefsRepo.mangaDownloadAutoOcr, isTrue);
    final String? raw = await tester.runAsync<String?>(
      () => db.getPref('manga_download_auto_ocr'),
    );
    expect(raw, isNotNull, reason: '偏好必须写穿到 preferences 表，不是只改内存');
    expect(PrefCodec.decode(raw!, false), isTrue);

    // 单章下载走章节行溢出菜单的「下载」：点章节本身现在是开读（未下载章在线
    // 直读，#1659 撤回设计稿 2026-09-12 §1.1），不再入队。
    await tester.runAsync(() async {
      await tester.tap(_chapterMenu('Chapter 1'));
      await _settle(tester);
      await tester.tap(find.text(t.manga_chapter_download_action));
      await _settle(tester);
    });
    final MangaDownloadJobRow? job = await tester
        .runAsync<MangaDownloadJobRow?>(
          () => db.findMangaDownloadJob(
            kind: MangaDownloadJobKind.chapter,
            bookKey: bookKey,
            chapterKey: '/chapter/1',
          ),
        );
    expect(job, isNotNull);
    expect(job!.autoOcr, isTrue, reason: '单章入队读 chip 的持久值');
  });

  testWidgets('识别本章：已下载章的菜单里有该项，排一条 localOnnx 任务；未下载章没有', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late String bookKey;
    late String bookDir;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
      await _writeDownloadedChapter(bookDir, '/chapter/1');
      await tester.pumpWidget(_harness(appModel, bookKey, registry: registry));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );

      // 未下载章：菜单里没有「识别本章」。
      await tester.tap(_chapterMenu('Chapter 2'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('manga_chapter_ocr')),
        findsNothing,
      );
      // 关掉菜单。
      await tester.tapAt(const Offset(5, 5));
      await _settle(tester);

      await tester.tap(_chapterMenu('Chapter 1'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('manga_chapter_ocr')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey<String>('manga_chapter_ocr')));
      await _settle(tester);
    });

    expect(registry.records, hasLength(1));
    final _EnqueueRecord record = registry.records.single;
    final Directory chapterDir = mangaChapterDirectory(bookDir, '/chapter/1');
    expect(record.bookKey, bookKey);
    expect(record.managedDirectory, chapterDir.path);
    expect(record.engine, MangaOcrEngineId.localOnnx);
    expect(record.mangaJsonPath, mangaChapterJsonFile(chapterDir).path);
  });

  testWidgets('识别进度（BUG-2481）：任务在跑时作品页有横幅 + 章节行「识别中 x/y」，取消后消失', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final StreamController<MangaOcrBackgroundEvent> events =
        StreamController<MangaOcrBackgroundEvent>();
    final _RecordingRegistry registry = _RecordingRegistry(
      events: events.stream,
    );

    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: registry),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );
      expect(
        find.byKey(const ValueKey<String>('manga_series_ocr_banner')),
        findsNothing,
      );

      await tester.tap(_chapterMenu('Chapter 1'));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey<String>('manga_chapter_ocr')));
      await _settle(tester);
      events.add(MangaOcrBackgroundEvent.progress(pagesDone: 1, pagesTotal: 3));
      await _settle(tester);
    });

    expect(
      find.byKey(const ValueKey<String>('manga_series_ocr_banner')),
      findsOneWidget,
    );
    expect(
      find.text(
        t.manga_series_ocr_running(chapter: 'Chapter 1', done: '1', total: '3'),
      ),
      findsOneWidget,
    );
    // 章节行副标题里也有进度。
    expect(
      find.textContaining(
        t.manga_chapter_ocr_status_running(done: '1', total: '3'),
      ),
      findsOneWidget,
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_ocr_cancel')),
      );
      await _settle(tester);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_series_ocr_banner')),
      findsNothing,
    );
    expect(registry.running(registry.records.single.bookKey), isNull);
    // close() 要等订阅者处理完取消才落定：真异步，必须在 runAsync 里等。
    await tester.runAsync(events.close);
  });

  testWidgets('识别全部已下载：只排 blocks 全空的那章', (WidgetTester tester) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late String bookKey;
    late String bookDir;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
      await _writeDownloadedChapter(bookDir, '/chapter/1', withBlocks: true);
      await _writeDownloadedChapter(bookDir, '/chapter/2');
      await tester.pumpWidget(_harness(appModel, bookKey, registry: registry));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
        findsNWidgets(2),
      );

      await tester.tap(find.byKey(_moreKey));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_ocr_all_downloaded')),
      );
      await _settle(tester);
    });

    expect(registry.records, hasLength(1), reason: '已识别过的章跳过');
    expect(
      registry.records.single.managedDirectory,
      mangaChapterDirectory(bookDir, '/chapter/2').path,
    );
    expect(registry.records.single.bookKey, bookKey);
  });

  testWidgets('订阅：书签开 → subscribed+autoDownload；菜单关自动下载；书签关两位都关', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late String bookKey;
    Future<OnlineMangaLibraryEntry> persisted() async {
      // 真实数据库读必须在 runAsync 里等：假时钟下没人推进还没落地的写，会一直等到超时。
      final EpubBookRow row = (await tester.runAsync<EpubBookRow?>(
        () => db.getEpubBook(bookKey),
      ))!;
      return OnlineMangaLibraryEntry.tryParse(row.sourceMetadata)!;
    }

    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey, registry: registry));
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_series_subscribe')),
      );
      expect(find.byIcon(FushiIcons.bookmarkAdd), findsOneWidget);
      // 没订阅时「⋯」里没有「新章自动下载」。
      await tester.tap(find.byKey(_moreKey));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('manga_series_auto_download')),
        findsNothing,
      );
      // 点遮罩关菜单。
      await tester.tapAt(const Offset(4, 4));
      await _settle(tester);

      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_subscribe')),
      );
      await _settle(tester);
    });

    OnlineMangaLibraryEntry entry = await persisted();
    expect(entry.subscribed, isTrue);
    expect(entry.autoDownload, isTrue, reason: '开订阅默认开自动下载');
    expect(find.byIcon(FushiIcons.filled(FushiIcons.bookmark)), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(_moreKey));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_auto_download')),
      );
      await _settle(tester);
    });
    entry = await persisted();
    expect(entry.subscribed, isTrue);
    expect(entry.autoDownload, isFalse);

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_subscribe')),
      );
      await _settle(tester);
    });
    entry = await persisted();
    expect(entry.subscribed, isFalse);
    expect(entry.autoDownload, isFalse, reason: '关订阅把两位一起关');
    expect(find.byIcon(FushiIcons.bookmarkAdd), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(_moreKey));
      await _settle(tester);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_series_auto_download')),
      findsNothing,
    );
  });

  // 反馈 wCgL364tgM ①：逐章「已识别文字」标识从章 manga.json 的真实识别结果推导。
  testWidgets('逐章 OCR 标识：只挂在 manga.json 已有识别结果的章上', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/2',
        withBlocks: true,
      );
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: registry),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_ocr_done')),
      );
      await _settle(tester);
    });

    final Finder done = find.byKey(
      const ValueKey<String>('manga_chapter_ocr_done'),
    );
    expect(done, findsOneWidget, reason: '只有 blocks 非空的那章算已识别');
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('Chapter 2'),
          matching: find.byType(MediaDetailItemRow),
        ),
        matching: done,
      ),
      findsOneWidget,
    );
    // 状态图标的 tooltip 关了自身语义（无障碍名由外层 Semantics 显式给），这时
    // find.byTooltip 只认 package:flutter 的 Tooltip 类，认不出 material_ui 的 Tooltip，
    // 所以按 material_ui Tooltip 的 message 直接找，并核对读屏名。
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is Tooltip && w.message == t.manga_chapter_status_ocr_done,
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(t.manga_chapter_status_ocr_done),
      findsOneWidget,
    );
  });

  // 反馈 wCgL364tgM ④：长按进多选，点行切换，底栏批量标已读 / 未读。
  testWidgets('章节多选：长按进入、点选切换、批量标已读再标未读', (WidgetTester tester) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late EpubBookRow row;
    await tester.runAsync(() async {
      row = await library.add(_entry());
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: registry),
      );
      await _pumpUntil(tester, find.text('Chapter 1'));
      await _settle(tester);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsNothing,
    );

    // 长按识别器的计时器必须跑在假时钟里：longPress 不能放进 runAsync。
    await tester.longPress(find.text('Chapter 1'));
    await tester.pump();
    await tester.runAsync(() async {
      await _settle(tester);
      await tester.tap(find.text('Chapter 2'));
      await _settle(tester);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsOneWidget,
    );
    expect(find.text(t.manga_chapter_selection_count(n: 2)), findsOneWidget);
    expect(
      find.byType(FushiOverflowMenu<String>),
      findsNothing,
      reason: '多选态收起行尾菜单',
    );
    expect(appModel.opened, isEmpty, reason: '多选态点行是勾选，不是开读');

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_read')),
      );
      await _settle(tester);
    });
    Map<String, MangaChapterStateRow> states = await db.getMangaChapterStates(
      row.uid,
    );
    expect(
      <String>{
        for (final MapEntry<String, MangaChapterStateRow> e in states.entries)
          if (e.value.readAt != null) e.key,
      },
      <String>{'/chapter/1', '/chapter/2'},
    );
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsNothing,
      reason: '批量动作做完退出多选',
    );

    await tester.longPress(find.text('Chapter 2'));
    await tester.pump();
    await tester.runAsync(() async {
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_all')),
      );
      await _settle(tester);
    });
    expect(find.text(t.manga_chapter_selection_count(n: 3)), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_unread')),
      );
      await _settle(tester);
    });
    states = await db.getMangaChapterStates(row.uid);
    expect(
      states.values.where((MangaChapterStateRow s) => s.readAt != null),
      isEmpty,
    );
  });

  // 页面关掉后 `ref` 不能再用：要写的库与同步基线得在发请求之前取好。
  group('Kavita：等服务器答复时离开作品页', () {
    OnlineMangaChapter chapter({int? pagesRead}) => OnlineMangaChapter(
      key: '201',
      name: 'Chapter 1',
      raw: <String, Object?>{
        'chapterId': 201,
        'volumeId': 11,
        'pages': 10,
        'pagesRead': ?pagesRead,
      },
    );
    const OnlineMangaSeries series = OnlineMangaSeries(
      key: '42',
      title: 'Series',
      raw: <String, Object?>{'seriesId': 42, 'libraryId': 1},
    );

    Future<EpubBookRow> open(
      WidgetTester tester,
      _TestAppModel appModel,
      OnlineMangaLibraryService shelf,
    ) async {
      final EpubBookRow row = await shelf.add(
        OnlineMangaLibraryEntry(
          runtime: OnlineMangaRuntimeKind.kavita,
          extensionPackage: kKavitaMangaPackage,
          sourceId: 'srv',
          series: series,
          chapters: <OnlineMangaChapter>[chapter()],
        ),
      );
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: _RecordingRegistry()),
      );
      await _pumpUntil(tester, find.text('Chapter 1'));
      await _settle(tester);
      return row;
    }

    Future<void> leave(WidgetTester tester) async {
      Navigator.of(tester.element(find.byType(MangaSeriesPage)))
          .pushReplacement(
            MaterialPageRoute<void>(builder: (_) => const SizedBox()),
          )
          .ignore();
      await _settle(tester);
      await _settle(tester);
      expect(find.byType(MangaSeriesPage), findsNothing);
    }

    testWidgets('标已读：本机照样标上', (WidgetTester tester) async {
      sizeView(tester);
      final HttpOverrides? overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      addTearDown(KavitaApiRegistry.instance.closeAll);
      final OnlineMangaLibraryService shelf = OnlineMangaLibraryService(
        database: db,
        rootDirectory: Directory(p.join(root.path, 'legacy')),
        adapter: _FakeAdapter(OnlineMangaRuntimeKind.kavita),
      );
      final _TestAppModel appModel = _TestAppModel(db, shelf, root);
      await tester.runAsync(() async {
        final Completer<void> marking = Completer<void>();
        final Completer<void> reply = Completer<void>();
        final HttpServer http = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        http.listen((HttpRequest request) async {
          await request.drain<void>();
          if (request.uri.path == '/api/Reader/mark-multiple-read') {
            marking.complete();
            await reply.future;
          }
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"token":"jwt"}');
          await request.response.close();
        });
        await appModel.prefsRepo.setKavitaServers(<KavitaServerConfig>[
          KavitaServerConfig(
            id: 'srv',
            name: 'Kavita',
            serverUrl: Uri.parse('http://127.0.0.1:${http.port}'),
            apiKey: 'K',
            allowInsecureHttp: true,
          ),
        ]);
        final EpubBookRow row = await open(tester, appModel, shelf);
        await tester.tap(_chapterMenu('Chapter 1'));
        await _settle(tester);
        await tester.tap(find.text(t.manga_series_mark_read));
        await _settle(tester);
        await marking.future;
        await leave(tester);
        reply.complete();
        await untilRealAsync(
          () async =>
              (await db.getMangaChapterState(
                bookUid: row.uid,
                chapterKey: '201',
              ))?.readAt !=
              null,
          what: '本机标上已读',
          timeout: const Duration(seconds: 5),
        );
        await untilReal(
          () => appModel.prefsRepo
              .prefOf<String>(kKavitaMangaSyncStatePref, '')
              .isNotEmpty,
          what: '记下两侧一致的页',
          timeout: const Duration(seconds: 5),
        );
        await http.close(force: true);
      });
    });

    testWidgets('刷新：服务器上读到的页照样并进本机', (WidgetTester tester) async {
      sizeView(tester);
      final _FakeAdapter adapter = _FakeAdapter(OnlineMangaRuntimeKind.kavita);
      final OnlineMangaLibraryService shelf = OnlineMangaLibraryService(
        database: db,
        rootDirectory: Directory(p.join(root.path, 'legacy')),
        adapter: adapter,
      );
      final _TestAppModel appModel = _TestAppModel(db, shelf, root);
      await tester.runAsync(() async {
        final Completer<void> asked = Completer<void>();
        final Completer<void> reply = Completer<void>();
        adapter.onRefresh = () async {
          if (!asked.isCompleted) asked.complete();
          await reply.future;
          return OnlineMangaRefreshResult(
            series: series,
            chapters: <OnlineMangaChapter>[chapter(pagesRead: 4)],
          );
        };
        final EpubBookRow row = await open(tester, appModel, shelf);
        await asked.future;
        await leave(tester);
        reply.complete();
        await untilRealAsync(
          () async =>
              (await db.getMangaChapterState(
                bookUid: row.uid,
                chapterKey: '201',
              ))?.lastPage ==
              4,
          what: '本机跟上服务器的页',
          timeout: const Duration(seconds: 5),
        );
      });
    });
  });

  testWidgets('章节多选：批量识别只排已下载的章（旧→新），全没下载时提示且不排', (WidgetTester tester) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    late String bookDir;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookDir = rootRegistry.localPathOrEmpty(row.extractDir);
      await _writeDownloadedChapter(bookDir, '/chapter/1');
      await _writeDownloadedChapter(bookDir, '/chapter/2', withBlocks: true);
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: registry),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );
      await _settle(tester);
    });

    // 只选未下载的第 3 话：没有可识别的章，不排任务、留在多选态。
    // 长按识别器的计时器必须跑在假时钟里：longPress 不能放进 runAsync。
    await tester.longPress(find.text('Chapter 3'));
    await tester.pump();
    await tester.runAsync(() async {
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_ocr')),
      );
      await _settle(tester);
    });
    expect(registry.records, isEmpty);
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsOneWidget,
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_all')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_ocr')),
      );
      await _settle(tester);
    });
    expect(
      registry.records
          .map((_EnqueueRecord r) => r.managedDirectory)
          .toList(growable: false),
      <String>[
        mangaChapterDirectory(bookDir, '/chapter/1').path,
        mangaChapterDirectory(bookDir, '/chapter/2').path,
      ],
      reason: '已下载的两章按旧→新排队（已识别的第 2 话是重新识别），未下载的第 3 话跳过',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsNothing,
    );
  });

  // 拍板台 7LwxAtJ6r0 ②：多选「下载所选」，与「下载全部」同一套跳过规则。
  testWidgets('章节多选：下载所选只排未下载的章（旧→新），全已下载时提示且留在多选态', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();

    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      await _writeDownloadedChapter(
        rootRegistry.localPathOrEmpty(row.extractDir),
        '/chapter/1',
      );
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: registry),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_chapter_download_downloaded')),
      );
      await _settle(tester);
    });

    // 只选已下载的第 1 话：没有可下的，不排、留在多选态。
    await tester.longPress(find.text('Chapter 1'));
    await tester.pump();
    await tester.runAsync(() async {
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_download')),
      );
      await _settle(tester);
    });
    expect(await db.listMangaDownloadJobs(), isEmpty);
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsOneWidget,
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_all')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_chapter_selection_download')),
      );
      await _settle(tester);
    });
    final List<MangaDownloadJobRow> jobs = (await tester.runAsync(
      db.listMangaDownloadJobs,
    ))!;
    expect(jobs.map((MangaDownloadJobRow j) => j.chapterKey).toList(), <String>[
      '/chapter/2',
      '/chapter/3',
    ], reason: '已下载的第 1 话跳过，其余按旧→新入队');
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_selection_bar')),
      findsNothing,
    );
  });

  // 拍板台 7LwxAtJ6r0 ①③：作品页就地显示本作下载队列，可整批暂停 / 继续 / 取消，
  // 并能跳到下载中心只看本作。
  testWidgets('本作下载队列横幅：暂停全部 → 继续全部 → 取消全部（确认后），跳转带本作筛选', (
    WidgetTester tester,
  ) async {
    sizeView(tester);
    final _TestAppModel appModel = _TestAppModel(db, library, root);
    final _RecordingRegistry registry = _RecordingRegistry();
    addTearDown(() => externalBrowseRequest.value = null);

    late String bookKey;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      bookKey = row.bookKey;
      await tester.pumpWidget(_harness(appModel, bookKey, registry: registry));
      await _pumpUntil(tester, find.text('Chapter 1'));
      await _settle(tester);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_series_download_banner')),
      findsNothing,
      reason: '没有任务时不占位',
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_all')),
      );
      await _pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('manga_series_download_banner')),
      );
      await _settle(tester);
    });
    expect(
      find.text(t.manga_series_download_queued_count(count: 3)),
      findsOneWidget,
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_pause_all')),
      );
      // 等横幅真的翻到暂停态，而不是赌 500ms 内一定落地。
      await _pumpUntil(
        tester,
        find.text(t.manga_series_download_paused_count(count: 3)),
      );
      await _settle(tester);
    });
    for (final MangaDownloadJobRow job in await db.listMangaDownloadJobs()) {
      expect(job.status, MangaDownloadJobStatus.paused);
    }
    expect(
      find.byKey(const ValueKey<String>('manga_series_download_pause_all')),
      findsNothing,
    );
    expect(
      find.text(t.manga_series_download_paused_count(count: 3)),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('media-detail-item-download-paused')),
      findsNWidgets(3),
      reason: '章节行显示暂停状态位',
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_resume_all')),
      );
      await _pumpUntil(
        tester,
        find.text(t.manga_series_download_queued_count(count: 3)),
      );
      await _settle(tester);
    });
    for (final MangaDownloadJobRow job in await db.listMangaDownloadJobs()) {
      expect(job.status, MangaDownloadJobStatus.queued);
    }

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_open_tasks')),
      );
      await _settle(tester);
    });
    final BrowseNavigationRequest? request = externalBrowseRequest.value;
    expect(request?.tab, BrowseTab.downloads);
    final DownloadTaskWorkFocus focus = request!.downloadsWorkFocus!;
    final List<MangaDownloadJobRow> current = (await tester.runAsync(
      db.listMangaDownloadJobs,
    ))!;
    expect(
      focus.matches(
        mangaDownloadTaskEntry(current.first, appModel.mangaDownloadService),
      ),
      isTrue,
    );

    await tester.runAsync(() async {
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_cancel_all')),
      );
      await _settle(tester);
      await tester.tap(find.byType(FushiDialogAction).last);
      await _settle(tester);
    });
    for (final MangaDownloadJobRow job in await db.listMangaDownloadJobs()) {
      expect(job.status, MangaDownloadJobStatus.cancelled);
    }
    await tester.runAsync(() async {
      await _settle(tester);
    });
    expect(
      find.byKey(const ValueKey<String>('manga_series_download_banner')),
      findsNothing,
    );
  });

  // BUG-4913：任务表一变 watchJobs 就触发一轮「读任务表 + 扫章目录」，几轮同时在途、
  // 落地顺序由磁盘 IO 决定。先开始的一轮（读到的还是排队态）最后落地时，曾把
  // 「暂停全部」之后的新状态盖回排队——横幅又出现「暂停全部」、计数退回排队。
  testWidgets('下载状态：先开始的旧一轮最后落地，不盖掉暂停后的新状态', (WidgetTester tester) async {
    sizeView(tester);
    final _GatedDownloadService downloads = _GatedDownloadService(
      database: db,
      serviceFor: (_) => library,
    );
    final _TestAppModel appModel = _TestAppModel(
      db,
      library,
      root,
      downloads: downloads,
    );
    final _RecordingRegistry registry = _RecordingRegistry();

    late Completer<void> release;
    await tester.runAsync(() async {
      final EpubBookRow row = await library.add(_entry());
      final List<MangaDownloadJobRow> jobs = <MangaDownloadJobRow>[];
      for (final OnlineMangaChapter chapter in _chapters) {
        jobs.add(
          await downloads.enqueueChapter(
            entry: _entry(),
            chapter: chapter,
            autoOcr: false,
          ),
        );
      }
      await tester.pumpWidget(
        _harness(appModel, row.bookKey, registry: registry),
      );
      await _pumpUntil(
        tester,
        find.text(t.manga_series_download_queued_count(count: 3)),
      );
      await _settle(tester);
      expect(
        find.text(t.manga_series_download_queued_count(count: 3)),
        findsOneWidget,
      );

      // 本作单暂停一章：本书任务变了 → 作品页起一轮刷新，它读到的另两章仍是
      // 排队态，钉在途中不落地。（65d6d43138 起作品页按书订阅任务表，别的作品
      // 入队不再触发本页刷新，所以触发源必须是本书自己的任务。）
      release = downloads.holdNextRead();
      await downloads.pause(jobs.first.jobId);
      // 页面的异步链跑在测试的 fake zone 里，要 pump 才往前走；干等 future 会死锁。
      await untilRealAsync(
        () async {
          await tester.pump();
          return downloads.held.isCompleted;
        },
        what: 'downloads.held.isCompleted',
        interval: const Duration(milliseconds: 50),
      );
      expect(downloads.held.isCompleted, isTrue, reason: '旧一轮读必须已钉在途中');

      await tester.tap(
        find.byKey(const ValueKey<String>('manga_series_download_pause_all')),
      );
      await _settle(tester);

      // 旧一轮这时才落地。刷新是串行合并的（CoalescedRefresh）：暂停全部请求的
      // 那一轮排在旧一轮之后补跑，最终必须停在暂停态。
      release.complete();
      await _pumpUntil(
        tester,
        find.text(t.manga_series_download_paused_count(count: 3)),
      );
      await _settle(tester);
    });

    expect(
      find.text(t.manga_series_download_paused_count(count: 3)),
      findsOneWidget,
      reason: '旧一轮读到的排队态不能盖掉暂停后的状态',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_series_download_pause_all')),
      findsNothing,
    );
  });
}

/// 能把下一次 [jobsForBook] 钉在「已读完、未返回」的下载服务：读发生在调用那一刻，
/// 返回由测试放行，用来复现「先开始的一轮最后落地」。
class _GatedDownloadService extends MangaDownloadService {
  _GatedDownloadService({required super.database, required super.serviceFor});

  Completer<void>? _gate;

  /// 下一次读被钉住时完成。
  final Completer<void> held = Completer<void>();

  /// 钉住下一次读，返回放行用的 completer。
  Completer<void> holdNextRead() => _gate = Completer<void>();

  @override
  Future<Map<String, MangaDownloadJobRow>> jobsForBook(String bookKey) async {
    final Map<String, MangaDownloadJobRow> jobs = await super.jobsForBook(
      bookKey,
    );
    final Completer<void>? gate = _gate;
    if (gate != null) {
      _gate = null;
      if (!held.isCompleted) held.complete();
      await gate.future;
    }
    return jobs;
  }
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
