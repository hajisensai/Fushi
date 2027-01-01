import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi/src/media/media_source.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages  — 测试桩需直接实现该平台接口（flutter_inappwebview 的传递依赖）
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/reader/manga_control_layout.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_disclosure.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart'
    show kMangaChromeBarHeight, MangaChromeAction, MangaReaderTopBar;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show FushiToolbarItem;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi/src/pages/implementations/manga_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_chrome_layer.dart'
    show showMangaPageJumpDialog;
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/pump_real_until.dart';
import '../helpers/real_until.dart';

/// 暴露内存库的测试 [AppModel]：漫画页 post-frame 的 `_loadBook` 无需真实后端即可
/// 查询。弹窗布局 getter 照 base_source_page 系测试惯例覆写（热槽 seed 会读）。
class _MangaTestAppModel extends AppModel {
  _MangaTestAppModel(this._db) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _MangaTestAppModelTheme();
    // 偏好与来源偏好（覆盖标题、阅读器设置）落在同一份内存库上；调用方先装载
    // `db.prefsCore`。生产里两者由初始化接好（偏好装载 + 库会话接来源）。
    wirePreferencesForTesting(PreferencesRepository(_db));
    MediaSource.setDatabase(_db);
    addTearDown(() => MediaSource.clearDatabase(_db));
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;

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

  // 观看偏好同样必须在 fake 上给出真值：AppModel 的这些 getter 都走 prefsRepo，
  // 而测试里 _prefsRepo 是 null（`prefsRepo` 是 `_prefsRepo!`）。漏一个就在
  // _loadBook 里抛 _TypeError，表现为页面永远不 ready。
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

  // Widget tests exercise reader UI without a native OCR backend. Opt into
  // manual mode explicitly and provide the same preference contract as AppModel.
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

/// 进入即整卷识别（自动模式）用的 fake：触发方式默认 automatic，引擎偏好可选。
class _AutoOcrAppModel extends _MangaTestAppModel {
  _AutoOcrAppModel(super.db, {required this.engine});

  final String engine;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _AutoOcrAppModelPrefs
            ? prefsRepo
            : _AutoOcrAppModelPrefs(prefsRepo, this),
      );
}

/// [_AutoOcrAppModel] 在 [_MangaTestAppModelPrefs] 之上再覆写的成员。
class _AutoOcrAppModelPrefs extends _MangaTestAppModelPrefs {
  _AutoOcrAppModelPrefs(super.base, this._app);

  final _AutoOcrAppModel _app;

  @override
  MangaReaderPreferences get mangaReaderPreferences =>
      const MangaReaderPreferences();

  @override
  String get mangaOcrEnginePreference => _app.engine;
}

/// 系统 OCR / Lens 的「识别一页」fake：整卷编排是真的 `MangaOcrVolume`，这里记下
/// 每次逐页识别请求（页名），结果由测试逐页给（[completeNext] / [failNext]）。
class _FakeVolumeRunner
    implements SystemOcrMangaRunner, GoogleLensMangaOcrRunner {
  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) => throw UnimplementedError();

  /// 逐页识别请求的页名（按发出顺序）。
  final List<String> requests = <String>[];
  final List<Completer<MokuroImage>> _pending = <Completer<MokuroImage>>[];

  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List bytes, {
    required String relativeUrl,
    required String language,
  }) {
    requests.add(relativeUrl);
    final Completer<MokuroImage> pending = Completer<MokuroImage>();
    _pending.add(pending);
    return pending.future;
  }

  /// 最早一个还没结果的请求识别成一页空页。
  void completeNext() {
    final Completer<MokuroImage> pending = _pending.removeAt(0);
    pending.complete(
      MokuroImage(
        url: requests[requests.length - _pending.length - 1],
        size: const MokuroSize(10, 10),
        blocks: const <MokuroBlock>[],
      ),
    );
  }

  /// 最早一个还没结果的请求以 [error] 失败。
  void failNext(Object error) => _pending.removeAt(0).completeError(error);

  /// 收尾：还挂着的请求一律失败，让整卷循环退出。
  void close() {
    for (final Completer<MokuroImage> pending in _pending) {
      pending.completeError(StateError('closed'));
    }
    _pending.clear();
  }

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<SystemOcrModelStatus> modelStatus({required String language}) async =>
      SystemOcrModelStatus.ready;
}

/// 系统 OCR 引导弹窗的平台口：Play 服务没装（BUG-4705）。
class _NoPlayServicesSetup implements SystemOcrModelSetup {
  int statusCalls = 0;

  @override
  Future<SystemOcrModelReport> modelStatus(String language) async {
    statusCalls++;
    return const SystemOcrModelReport(SystemOcrModelStatus.playServicesMissing);
  }

  @override
  Future<void> installModel(String language) async {}

  @override
  Future<bool> resolvePlayServices() async => false;

  @override
  Future<void> openPlayServicesSettings() async {}
}

/// 悬浮顶栏偏好开的 fake。
class _FloatingChromeAppModel extends _MangaTestAppModel {
  _FloatingChromeAppModel(super.db);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _FloatingChromeAppModelPrefs
            ? prefsRepo
            : _FloatingChromeAppModelPrefs(prefsRepo),
      );
}

/// [_FloatingChromeAppModel] 在 [_MangaTestAppModelPrefs] 之上再覆写的成员。
class _FloatingChromeAppModelPrefs extends _MangaTestAppModelPrefs {
  _FloatingChromeAppModelPrefs(super.base);

  @override
  bool get mangaChromeFloating => true;
}

/// 整卷 OCR 入口测试用 fake 服务（只有 modelStatus 有意义）。
class _FakeMangaOcrService implements MangaOcrService {
  _FakeMangaOcrService({required this.ready});

  final bool ready;
  int folderRequests = 0;

  @override
  bool get isSupportedPlatform => false;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => MangaOcrModelStatus(
    detectorReady: false,
    recognizerReady: ready,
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
  }) {
    folderRequests++;
    return const Stream<MangaOcrVolumeEvent>.empty();
  }
}

/// 在 `tester.runAsync` 区里等阅读器内容区就绪（书行 + manga.json 的 IO / isolate /
/// DB 加载链跑完、`manga_content_ready` 标记上屏）。只看这个状态，不按轮数封顶。
Future<void> _untilContentReady(WidgetTester tester) => untilRealAsync(
  () async {
    await tester.pump();
    return find
        .byKey(const ValueKey<String>('manga_content_ready'))
        .evaluate()
        .isNotEmpty;
  },
  what: 'manga_content_ready shown (book row + manga.json loaded)',
  interval: const Duration(milliseconds: 50),
);

Widget _harness(
  AppModel appModel,
  MediaItem item,
  String bookKey, {
  List<Override> extraOverrides = const <Override>[],
  CardSourceLink? sourceReview,
  MangaOcrWizardEngines? ocrEngines,
  GoogleLensDisclosureGate? lensGate,
  SystemOcrModelSetup? systemOcrSetup,
}) {
  return ProviderScope(
    overrides: <Override>[
      // TODO-2936 起页面 initState 会读 profileViewModelProvider（媒体类型绑定），
      // 其链路要平台层；真实 app 在根 ProviderScope 提供，测试须同样给出。
      platformServicesProvider.overrideWithValue(testPlatformServices()),
      appProvider.overrideWith((ref) => appModel),
      ...extraOverrides,
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: MangaFushiPage(
          item: item,
          bookKey: bookKey,
          sourceReview: sourceReview,
          ocrEnginesOverride: ocrEngines,
          lensDisclosureOverride: lensGate,
          systemOcrSetupOverride: systemOcrSetup,
        ),
      ),
    ),
  );
}

MediaItem _item(String bookKey) {
  return MediaItem(
    mediaIdentifier: 'fushi://book/$bookKey',
    mediaSourceIdentifier: 'reader_manga',
    title: 'Test Manga',
    mediaTypeIdentifier: 'reader',
    position: 0,
    duration: 1,
    canDelete: false,
    canEdit: true,
  );
}

/// 两页最小 manga.json（页图 100x150，无 OCR 框——渲染链路无需框）。
String _mangaJson({bool recognized = false}) {
  return jsonEncode(<String, Object?>{
    'pages': <Map<String, Object?>>[
      <String, Object?>{
        'url': 'p001.jpg',
        'width': 100,
        'height': 150,
        // recognized：首页带一个文字块 = 整卷流程识别过（MangaReaderOcrController.volumeSettled）。
        'blocks': <Object?>[
          if (recognized)
            <String, Object?>{
              'box': <int>[10, 20, 60, 120],
              'vertical': true,
              'font_size': 20,
              'z_index': 0,
              'lines': <String>['一行目'],
            },
        ],
      },
      <String, Object?>{
        'url': 'p002.jpg',
        'width': 100,
        'height': 150,
        'blocks': <Object?>[],
      },
    ],
  });
}

/// 由测试扮演的漫画正文 WebView：装文档时自报就绪，记下页面求值过的脚本，测试经
/// [scrollTo] 替页面脚本发滚动报告。其余 WebView（查词弹窗）照旧是空壳。
class _DrivenMangaWebView extends InAppWebViewPlatform {
  _MangaBodyController? _body;

  /// 正文 WebView 求值过的脚本。
  final List<String> evaluated = <String>[];

  /// 装进正文 WebView 的文档数。
  int documents = 0;

  /// 收到过的 OCR 窗口（`__mangaSetOcrWindow` 的页号），按发出顺序。
  List<List<int>> get ocrWindows => <List<int>>[
    for (final String source in evaluated)
      if (source.split('window.__mangaSetOcrWindow([') case [
        _,
        final String rest,
        ...,
      ])
        (jsonDecode('[${rest.split(']').first}]') as List<dynamic>).cast<int>(),
  ];

  /// 页面脚本的滚动报告：视口顶在第 [topPage] 页、屏上露着 [visiblePages]。
  void scrollTo({required int topPage, required List<int> visiblePages}) =>
      Function.apply(_body!.handlers['onMangaScroll']!, <Object?>[
        <Object?>[
          jsonEncode(<String, Object?>{
            'fraction': 0.5,
            'topPage': topPage,
            'visiblePages': visiblePages,
          }),
        ],
      ]);

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) => _DrivenMangaWebViewWidget(params, this);
}

class _DrivenMangaWebViewWidget extends PlatformInAppWebViewWidget {
  _DrivenMangaWebViewWidget(super.params, this.driver) : super.implementation();

  final _DrivenMangaWebView driver;

  @override
  Widget build(BuildContext context) =>
      _DrivenMangaWebViewHost(params: params, driver: driver);

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

class _DrivenMangaWebViewHost extends StatefulWidget {
  const _DrivenMangaWebViewHost({required this.params, required this.driver});

  final PlatformInAppWebViewWidgetCreationParams params;
  final _DrivenMangaWebView driver;

  @override
  State<_DrivenMangaWebViewHost> createState() =>
      _DrivenMangaWebViewHostState();
}

class _DrivenMangaWebViewHostState extends State<_DrivenMangaWebViewHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final _MangaBodyController controller = _MangaBodyController(
        widget.driver,
      );
      final Object wrapped =
          widget.params.controllerFromPlatform?.call(controller) ?? controller;
      Function.apply(widget.params.onWebViewCreated!, <Object?>[wrapped]);
      if (controller.handlers.containsKey('onMangaScroll')) {
        widget.driver._body = controller;
      }
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _MangaBodyController extends PlatformInAppWebViewController {
  _MangaBodyController(this.driver)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 0),
      );

  final _DrivenMangaWebView driver;
  final Map<String, Function> handlers = <String, Function>{};
  int _generation = 0;

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) => handlers[handlerName] = callback;

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    if (!handlers.containsKey('onMangaScroll')) return null;
    driver.evaluated.add(source);
    if (source == 'window.__mangaDocumentGeneration') return _generation;
    if (source.contains('window.__mangaVisiblePages()')) return <int>[0, 1];
    return null;
  }

  @override
  Future<void> loadData({
    required String data,
    String mimeType = 'text/html',
    String encoding = 'utf8',
    WebUri? baseUrl,
    @Deprecated('unused') Uri? androidHistoryUrl,
    WebUri? historyUrl,
    @Deprecated('unused') Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    final int? generation = data
        .split('window.__mangaDocumentGeneration=')
        .skip(1)
        .map((String rest) => int.tryParse(rest.split(';').first))
        .nonNulls
        .firstOrNull;
    final Function? ready = handlers[kMangaDocumentReadyHandler];
    if (generation == null || ready == null) return;
    _generation = generation;
    driver.documents++;
    // 真 WebView 的就绪信号在 loadData 返回之后才到。
    scheduleMicrotask(() => Function.apply(ready, <Object?>[<Object?>[]]));
  }

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    @Deprecated('unused') Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {}

  @override
  void dispose({bool isKeepAlive = false}) {}
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  testWidgets('无 DB 行时页面安全降级（挂载 + 词典宿主在树里）', (WidgetTester tester) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);

    await tester.pumpWidget(
      _harness(appModel, _item('missing_book'), 'missing_book'),
    );
    await tester.pump();
    await tester.pump();

    // 页面挂载（build 无异常）。
    expect(find.byType(MangaFushiPage), findsOneWidget);
    // 词典弹窗层已接进树（buildDictionary 在空栈时收缩，但宿主 key 必须在）。
    expect(
      find.byKey(const ValueKey<String>('manga_dictionary_host')),
      findsOneWidget,
    );
    final Iterable<Focus> keyboardAncestors = tester.widgetList<Focus>(
      find.ancestor(
        of: find.byKey(const ValueKey<String>('manga_dictionary_host')),
        matching: find.byType(Focus),
      ),
    );
    expect(
      keyboardAncestors.any((Focus focus) => focus.onKeyEvent != null),
      isTrue,
      reason: '词典 WebView 必须位于漫画翻页键处理器的 Focus 子树内',
    );
    // 反馈 8HcJchWAcr：词典层必须画在 chrome 之上（页面主 Stack 的最后一个孩子）。
    // 排在它之后的 chrome 会盖过弹窗的 dismiss barrier（点底栏打开快捷设置），
    // 在 iOS 上还会被 engine 并进弹窗平台视图的 overlay、按弹窗圆角裁剪。
    final Finder host = find.byKey(
      const ValueKey<String>('manga_dictionary_host'),
    );
    final Stack pageStack = tester.widget<Stack>(
      find.ancestor(of: host, matching: find.byType(Stack)).first,
    );
    expect(
      pageStack.children.last.key,
      const ValueKey<String>('manga_dictionary_host'),
      reason: '查词弹窗层之后不得再有任何 Flutter 内容（chrome / 浮标 / 按钮）',
    );
  });

  testWidgets('有书行时加载 manga.json 并恢复已存页码（真实进度读穿）', (WidgetTester tester) async {
    // 钉竖屏视口：本测试断言的是单页布局下的恢复语义；默认测试面 800x600 是
    // 横屏，会命中自动双页布局（横屏双页），页码指示会变成区间显示。
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_page_widget_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);

    const String bookKey = 'テスト漫画';
    // runAsync：_loadBook 走真实文件 IO + Isolate.run（FakeAsync 下 isolate 的
    // future 永不完成）。
    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: 'テスト漫画',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      // 预存进度：第 2 页（0-based sectionIndex=1）。本地卷的书级进度经书级进度仓落本地卷
      // 那一章的状态（设计 §3.9）。
      await ReaderProgressStore(db).commit(
        LocalProgressWrite(
          bookUid: (await db.resolveEpubBookUid(bookKey))!,
          sectionIndex: 1,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
        ),
      );

      await tester.pumpWidget(_harness(appModel, _item(bookKey), bookKey));
      // post-frame 触发 _loadBook；轮询等待加载链（IO + isolate + DB）完成。
      await _untilContentReady(tester);
    });
    await tester.pump();

    // 内容区已构建（manga_content_ready 平台无关标记：非 Linux 是原生 WebView，
    // Linux 是无后端占位）——书行 + manga.json 全链路加载成功。
    expect(
      find.byKey(const ValueKey<String>('manga_content_ready')),
      findsOneWidget,
    );
    // 页码读数恢复到已存页：第 2 页 / 共 2 页（sectionIndex=1 → 1-based 第 2
    // 页）。M3E chrome 把页码读数放在底部滑块胶囊里，当前页与总页数是两枚独立
    // 数字（不再是顶栏的 `2 / 2` 胶囊）。
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey<String>('manga_slider_current_page')),
          )
          .data,
      '2',
      reason: 'ReaderPositions.sectionIndex 必须恢复为当前页（0-based → 1-based 显示）',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey<String>('manga_slider_page_count')),
          )
          .data,
      '2',
    );
  });

  // BUG-5655 在漫画阅读器上的等价能力（合并收口）：本地卷的书级进度归书级进度仓，阅读器
  // 开着时别的写者（互联落地 / host 收 PUT / 云同步）落进来，没翻过的阅读器跟过去，关书
  // flush 也不把它盖回去。
  testWidgets('本地卷开着时外部落地：没翻过就跟过去，关书不盖回', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);
    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_page_landing_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);
    const String bookKey = 'landing-manga';
    final Finder currentPage = find.byKey(
      const ValueKey<String>('manga_slider_current_page'),
    );
    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      final String uid = (await db.resolveEpubBookUid(bookKey))!;
      final ReaderProgressStore store = ReaderProgressStore(db);
      await store.commit(
        LocalProgressWrite(
          bookUid: uid,
          sectionIndex: 1,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
        ),
      );
      final ReaderPosition opened = (await store.findByBookUid(uid))!;

      await tester.pumpWidget(_harness(appModel, _item(bookKey), bookKey));
      await _untilContentReady(tester);
      expect(tester.widget<Text>(currentPage).data, '2');

      // 另一台设备读回第 1 页，经进度仓落到本机（与阅读器同一个入口）。
      final ReaderProgressOutcome landed = await store.commit(
        AdoptedProgressWrite(
          bookUid: uid,
          sectionIndex: 0,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
          sourceStamp: opened.updatedAt + 1,
          guard: DecidedAgainst(opened.updatedAt),
        ),
      );
      expect(landed.written, isTrue);
      await untilRealAsync(() async {
        await tester.pump();
        return tester.widget<Text>(currentPage).data == '1';
      }, what: 'reader followed the external landing to page 1');

      await tester.pumpWidget(const SizedBox.shrink());
      await ExitFlushRegistry.instance.flushAll();
      expect((await store.findByBookUid(uid))?.sectionIndex, 0);
      expect(
        (await db.getMangaChapterState(
          bookUid: uid,
          chapterKey: kLocalVolumeChapterKey,
        ))?.lastPage,
        0,
      );
      expect(await db.getAllReaderPositions(), isEmpty);
    });
  });

  testWidgets('页面硬拆栈（没走返回键）：站着的位置照样落库', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);
    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_page_teardown_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);
    const String bookKey = 'teardown-manga';
    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      final String uid = (await db.resolveEpubBookUid(bookKey))!;
      final ReaderProgressStore store = ReaderProgressStore(db);
      await tester.pumpWidget(_harness(appModel, _item(bookKey), bookKey));
      await _untilContentReady(tester);
      expect(await store.findByBookUid(uid), isNull, reason: '前提：还没写过');
      await tester.pumpWidget(const SizedBox.shrink());
      await ExitFlushRegistry.instance.flushAll();
      expect((await store.findByBookUid(uid))?.sectionIndex, 0);
    });
  });

  testWidgets(
    'card source opens the requested page without writing reading progress',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      await db.prefsCore.load();
      addTearDown(db.close);
      final _MangaTestAppModel appModel = _MangaTestAppModel(db);
      final Directory directory = Directory.systemTemp.createTempSync(
        'manga_source_review_',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      File(
        p.join(directory.path, 'manga.json'),
      ).writeAsStringSync(_mangaJson());
      Directory(p.join(directory.path, 'images')).createSync();
      File(
        p.join(directory.path, 'images', 'p001.jpg'),
      ).writeAsBytesSync(<int>[1]);
      File(
        p.join(directory.path, 'images', 'p002.jpg'),
      ).writeAsBytesSync(<int>[2]);
      const String bookKey = 'source-review-manga';
      await tester.runAsync(() async {
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: bookKey,
            title: bookKey,
            epubPath: 'manga.json',
            extractDir: rootRegistry.toStored(directory.path),
            chapterCount: 2,
            chaptersJson: '[]',
            importedAt: 1,
            format: const Value<String>('manga'),
          ),
        );
        final String uid = (await db.resolveEpubBookUid(bookKey))!;
        // 书级视图（单章作品 = 那一章状态的投影）经进度仓读。
        final ReaderProgressStore positions = ReaderProgressStore(db);
        await positions.commit(
          LocalProgressWrite(
            bookUid: uid,
            sectionIndex: 0,
            normCharOffset: 0,
            charAnchor: const ReaderCharAnchor.exact(0),
          ),
        );
        final ReaderPosition? original = await positions.findByBookUid(uid);
        await tester.pumpWidget(
          _harness(
            appModel,
            _item(bookKey),
            bookKey,
            sourceReview: CardSourceLink(
              kind: CardSourceKind.manga,
              uid: uid,
              sourceId: CardSourceLink.newSourceId(),
              pageIndex: 1,
            ),
          ),
        );
        await _untilContentReady(tester);
        // 底部滑块胶囊的读数：当前页 2 / 总页数 2（来源回看直接打开第 2 页）。
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey<String>('manga_slider_current_page')),
              )
              .data,
          '2',
        );
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey<String>('manga_slider_page_count')),
              )
              .data,
          '2',
        );
        await ExitFlushRegistry.instance.flushAll(clearCallbacks: false);
        final ReaderPosition? afterFlush = await positions.findByBookUid(uid);
        expect(afterFlush?.sectionIndex, original?.sectionIndex);
        expect((await db.getEpubBook(bookKey))?.completedAt, isNull);
        final List<Map<String, Object?>> segments =
            (await db.customSelect('SELECT * FROM study_segments').get())
                .map((row) => row.data)
                .toList();
        expect(segments, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await ExitFlushRegistry.instance.flushAll();
        expect((await positions.findByBookUid(uid))?.sectionIndex, 0);
      });
    },
  );

  testWidgets('手动模式：进入不排整卷任务，窄屏 ⋯ 里给「识别本卷」；无「识别当前页」，保留返回与查词键盘宿主', (
    WidgetTester tester,
  ) async {
    // 360dp 手机宽：右上角放不下标题保底 + 动作，动作收进「⋯」（默认展开，空间不足
    // 才收起；宽屏平铺见下一条）。
    tester.view.physicalSize = const Size(360, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);
    final _FakeMangaOcrService ocrService = _FakeMangaOcrService(ready: true);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_full_ocr_entry_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);

    const String bookKey = '整卷 OCR テスト';
    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: '整卷 OCR テスト',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrServiceProvider.overrideWithValue(ocrService),
          ],
        ),
      );
      await _untilContentReady(tester);
    });
    await tester.pump();

    // 手动模式：进入阅读器不排任务、不挂进度浮标，只在顶栏给「识别本卷」。
    expect(ocrService.folderRequests, 0);
    expect(
      find.byKey(const ValueKey<String>('manga_ocr_acceleration_label')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_ocr_no_engine_notice')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_reader_back_button')),
      findsOneWidget,
      reason: '漫画阅读器必须常显左上返回按钮',
    );
    final Finder overflow = find.byKey(
      const ValueKey<String>('manga_chrome_overflow'),
    );
    await tester.tap(overflow);
    await tester.pumpAndSettle();
    final Iterable<PopupMenuItem<FushiToolbarItem>> menuItems = tester
        .widgetList<PopupMenuItem<FushiToolbarItem>>(
          find.byType(PopupMenuItem<FushiToolbarItem>),
        );
    final PopupMenuItem<FushiToolbarItem> volumeOcr = menuItems.singleWhere(
      (PopupMenuItem<FushiToolbarItem> item) =>
          item.value?.key ==
          const ValueKey<String>('manga_reader_ocr_volume_button'),
    );
    expect(volumeOcr.enabled, isTrue);
    expect(
      volumeOcr.value!.onPressed,
      isNotNull,
      reason: '「识别本卷」必须有可调用回调，不能只有配置文案',
    );
    expect(
      menuItems.any(
        (PopupMenuItem<FushiToolbarItem> item) =>
            item.value?.key ==
            const ValueKey<String>('manga_reader_ocr_current_button'),
      ),
      isFalse,
      reason: '「识别当前可见页」已砍掉',
    );
    expect(
      menuItems.any(
        (PopupMenuItem<FushiToolbarItem> item) =>
            item.value?.key == const ValueKey<String>('manga_full_ocr_button'),
      ),
      isFalse,
    );
    // Dismiss the overflow through its route, as Escape/back would do. Reader
    // keyboard handling must remain attached after closing this temporary menu.
    Navigator.of(
      tester.element(find.byType(PopupMenuItem<FushiToolbarItem>).first),
    ).pop();
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<FushiToolbarItem>), findsNothing);
    final Iterable<Focus> keyboardAncestors = tester.widgetList<Focus>(
      find.ancestor(
        of: find.byKey(const ValueKey<String>('manga_dictionary_host')),
        matching: find.byType(Focus),
      ),
    );
    expect(
      keyboardAncestors.any((Focus focus) => focus.onKeyEvent != null),
      isTrue,
    );
    expect(ocrService.folderRequests, 0, reason: '查看或关闭阅读器操作菜单都不能启动整卷识别');
    expect(
      find.byKey(const ValueKey<String>('manga_full_ocr_button')),
      findsNothing,
      reason: '阅读器内不得再有整卷 OCR 入口',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_rescan_button')),
      findsNothing,
      reason: '阅读器内不得再有框选重识别入口',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_ocr_cancel_button')),
      findsNothing,
      reason: '没有外部任务在跑时不显示取消按钮',
    );
  });

  // 进入即整卷识别：没有任何用户动作，打开一本没识别过的卷就排上整卷任务，
  // 从当前页开始跑，右上角浮标显示进度（对齐 Mangatan / Chimahon）。
  testWidgets('已识别的卷：右上角平铺「重新识别本卷」（换引擎重跑的唯一入口），不给「识别本卷」', (
    WidgetTester tester,
  ) async {
    // 宽到能放下全部右上角动作（窄时低优先级动作收进「⋯」）。
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _FakeMangaOcrService ocrService = _FakeMangaOcrService(ready: true);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_rerun_ocr_entry_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(
      p.join(bookDir.path, 'manga.json'),
    ).writeAsStringSync(_mangaJson(recognized: true));
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);

    const String bookKey = '重新识别テスト';
    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      // 自动模式：已识别的卷不会被自动重排（不重送 Lens），入口是唯一的重跑途径。
      await tester.pumpWidget(
        _harness(
          _AutoOcrAppModel(db, engine: 'local_onnx'),
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrServiceProvider.overrideWithValue(ocrService),
          ],
        ),
      );
      await _untilContentReady(tester);
    });
    await tester.pump();
    expect(ocrService.folderRequests, 0, reason: '已识别的卷不自动重排');

    // 800dp 下右上角放得下全部动作：默认展开、不画「⋯」。
    expect(
      find.byKey(const ValueKey<String>('manga_chrome_overflow')),
      findsNothing,
      reason: '空间够时右上角动作默认全部平铺，不收进「⋯」',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_reader_ocr_rerun_button')),
      findsOneWidget,
    );
    final List<MangaChromeAction> topActions = tester
        .widget<MangaReaderTopBar>(find.byType(MangaReaderTopBar))
        .actions;
    final MangaChromeAction rerun = topActions.singleWhere(
      (MangaChromeAction a) =>
          a.key == const ValueKey<String>('manga_reader_ocr_rerun_button'),
    );
    expect(rerun.onPressed, isNotNull);
    expect(
      topActions.any(
        (MangaChromeAction a) =>
            a.key == const ValueKey<String>('manga_reader_ocr_volume_button'),
      ),
      isFalse,
      reason: '识别过的卷不该再给「识别本卷」',
    );
    expect(
      find.byKey(const ValueKey<String>('manga_reader_ocr_volume_button')),
      findsNothing,
    );
  });

  testWidgets('自动模式：进入阅读器即排整卷任务，右上角浮标显示进度', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _AutoOcrAppModel appModel = _AutoOcrAppModel(
      db,
      engine: 'system_ocr',
    );
    final _FakeVolumeRunner runner = _FakeVolumeRunner();
    addTearDown(runner.close);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_auto_volume_ocr_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);
    const String bookKey = 'auto volume ocr book';

    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: false),
            ),
          ],
          ocrEngines: MangaOcrWizardEngines(
            service: _FakeMangaOcrService(ready: false),
            systemOcrRunner: runner,
          ),
        ),
      );
      await untilRealAsync(
        () async {
          await tester.pump();
          return runner.requests.isNotEmpty;
        },
        what: 'runner.requests.isNotEmpty',
        interval: const Duration(milliseconds: 50),
      );
      runner.completeNext();
      for (int i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();

    expect(
      runner.requests.where((String page) => page == 'images/p001.jpg'),
      hasLength(1),
      reason: '进入阅读器必须自动排且只排一次整卷任务',
    );
    expect(runner.requests.first, 'images/p001.jpg', reason: '从当前页（首页）开始识别');
    expect(registry.running(bookKey), isNotNull);
    expect(find.text('OCR 1/2'), findsOneWidget, reason: '右上角浮标显示整卷进度');
    // 浮标不挂在顶栏里：悬浮顶栏收起 / 隐藏界面时进度仍看得见。
    expect(
      find.ancestor(
        of: find.text('OCR 1/2'),
        matching: find.byKey(const ValueKey<String>('manga_reader_top_bar')),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_ocr_cancel_button')),
      findsOneWidget,
    );

    // 执行器是 async* 生成器，取消要等它走到下一个 yield：关掉 fake runner 的
    // 事件流让它收尾（真 runner 会继续出事件或结束）。
    await tester.runAsync(() async {
      final Future<void> cancelling = registry.cancel(bookKey);
      runner.close();
      await cancelling;
    });
  });

  testWidgets('反馈 YFy_VDxXbL：本书覆盖停用文字识别 → 打开不识别，工具栏给「识别本卷」', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    // 全局是「打开即识别」，只有这本书停用。
    final _AutoOcrAppModel appModel = _AutoOcrAppModel(
      db,
      engine: 'system_ocr',
    );
    final _FakeVolumeRunner runner = _FakeVolumeRunner();
    addTearDown(runner.close);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_ocr_off_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    const String bookKey = 'ocr off book';

    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      final String uid = (await db.getEpubBook(bookKey))!.uid;
      await db.setMangaReaderOverride(uid, <String, Object?>{
        'ocrTrigger': 'off',
      });
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: false),
            ),
          ],
          ocrEngines: MangaOcrWizardEngines(
            service: _FakeMangaOcrService(ready: false),
            systemOcrRunner: runner,
          ),
        ),
      );
      await _untilContentReady(tester);
      for (int i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();

    expect(runner.requests, isEmpty);
    expect(registry.running(bookKey), isNull);
    expect(registry.queuedDirectories(bookKey), isEmpty);
    expect(
      find.byKey(const ValueKey<String>('manga_reader_ocr_volume_button')),
      findsOneWidget,
    );
  });

  testWidgets('BUG-4705：系统 OCR 报 model_unavailable → 弹本地化引导弹窗（指向本机模型），不甩原始异常', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _AutoOcrAppModel appModel = _AutoOcrAppModel(
      db,
      engine: 'system_ocr',
    );
    final _FakeVolumeRunner runner = _FakeVolumeRunner();
    addTearDown(runner.close);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    final _NoPlayServicesSetup setup = _NoPlayServicesSetup();

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_system_ocr_unavailable_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    const String bookKey = 'system ocr unavailable book';

    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: false),
            ),
          ],
          ocrEngines: MangaOcrWizardEngines(
            service: _FakeMangaOcrService(ready: false),
            systemOcrRunner: runner,
          ),
          systemOcrSetup: setup,
        ),
      );
      await untilRealAsync(
        () async {
          await tester.pump();
          return runner.requests.isNotEmpty;
        },
        what: 'runner.requests.isNotEmpty',
        interval: const Duration(milliseconds: 50),
      );
      runner.failNext(
        const SystemOcrUnavailableException(kSystemOcrModelUnavailableReason),
      );
      for (int i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(runner.requests, hasLength(1));
    expect(find.text(t.ocr_system_model_title), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('system_ocr_setup_local_alternative')),
      findsOneWidget,
    );
    expect(setup.statusCalls, greaterThanOrEqualTo(1));
    expect(
      find.textContaining('SystemOcrUnavailableException'),
      findsNothing,
      reason: '原始异常不能糊到界面上',
    );
    expect(registry.running(bookKey), isNull);
  });

  // BUG-6961：条漫顶上是一张长页时，下面的短切片在顶页不变的情况下滚进视口。旧实现只在
  // 顶页换了时才挪 OCR 窗口，那些切片识别过也没有文字层，点气泡查不到字。
  testWidgets('条漫：滚进视口的页立刻有文字层，不等顶页换', (WidgetTester tester) async {
    final InAppWebViewPlatform previous = InAppWebViewPlatform.instance!;
    final _DrivenMangaWebView webView = _DrivenMangaWebView();
    InAppWebViewPlatform.instance = webView;
    addTearDown(() => InAppWebViewPlatform.instance = previous);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_webtoon_ocr_window_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    const int pageCount = 8;
    Directory(p.join(bookDir.path, 'images')).createSync();
    for (int i = 0; i < pageCount; i++) {
      File(
        p.join(bookDir.path, 'images', 'p$i.jpg'),
      ).writeAsBytesSync(<int>[i]);
    }
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'pages': <Object?>[
          for (int i = 0; i < pageCount; i++)
            <String, Object?>{
              'url': 'p$i.jpg',
              'width': 100,
              'height': i == 0 ? 900 : 60,
              'blocks': <Object?>[
                <String, Object?>{
                  'box': <int>[10, 10, 60, 50],
                  'vertical': false,
                  'font_size': 20,
                  'z_index': 0,
                  'lines': <String>['第$i頁'],
                },
              ],
            },
        ],
      }),
    );
    const String bookKey = 'webtoon ocr window book';
    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: pageCount,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
          mangaReadingMode: const Value<String?>('webtoon'),
        ),
      );
      await tester.pumpWidget(
        _harness(_MangaTestAppModel(db), _item(bookKey), bookKey),
      );
      await _untilContentReady(tester);
      await untilRealAsync(
        () async {
          await tester.pump();
          // 就绪收尾的最后一步：把屏上两页的识别结果补挂上。
          return webView.evaluated.any(
            (String s) => s.contains('__mangaReplaceOcr(1,'),
          );
        },
        what: 'webtoon document ready',
        interval: const Duration(milliseconds: 20),
      );

      Future<List<List<int>>> scroll(int topPage, List<int> visible) async {
        webView.evaluated.clear();
        webView.scrollTo(topPage: topPage, visiblePages: visible);
        await pumpEventQueue();
        return webView.ocrWindows;
      }

      // 顶页还是第 0 页，第 2、3 页滚进来了。
      expect(await scroll(0, <int>[0, 1, 2, 3]), <List<int>>[
        <int>[0, 1, 2, 3],
      ]);
      expect(
        webView.evaluated.single,
        contains('頁'),
        reason: '窗口脚本要带着新进来那几页的文字层',
      );
      expect(
        webView.evaluated.single,
        isNot(contains('__mangaSetSpeaking')),
        reason: '滚动换窗不能重放朗读定位，那会把读者拽回句子那里',
      );
      // 同一屏里继续滚：窗口没变，一条脚本都不发。
      await scroll(0, <int>[0, 1, 2, 3]);
      expect(webView.evaluated, isEmpty);
      // 继续往下：新页进来、顶页照旧。
      expect(await scroll(0, <int>[0, 1, 2, 3, 4]), <List<int>>[
        <int>[0, 1, 2, 3, 4],
      ]);
      // 顶页换了：窗口外的页离场，文档不随滚过的页数涨。
      expect(await scroll(5, <int>[5, 6, 7]), <List<int>>[
        <int>[4, 5, 6, 7],
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pump(const Duration(seconds: 1));
  });

  // 下一条用注入的闸门；这里走真的同意框。拒绝在本进程内按引擎记住（不再追问），所以
  // 「取消 → 换引擎再换回 → 同意」写成一条，收尾时不给后面的用例留下拒绝记录。
  testWidgets('自动模式 + Google Lens 真同意框：取消就什么都不发，同意才开始', (
    WidgetTester tester,
  ) async {
    // 600dp：右上角动作平铺，拒绝之后的「识别本卷」直接看得到。
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _FakeVolumeRunner runner = _FakeVolumeRunner();
    addTearDown(runner.close);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_lens_real_gate_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    for (final String name in <String>['p001.jpg', 'p002.jpg']) {
      File(p.join(bookDir.path, 'images', name)).writeAsBytesSync(<int>[1]);
    }
    const String bookKey = 'lens real gate book';
    final Finder title = find.text(t.manga_google_lens_disclosure_title);

    Future<void> openReader(String engine) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        _harness(
          _AutoOcrAppModel(db, engine: engine),
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: false),
            ),
          ],
          ocrEngines: MangaOcrWizardEngines(
            service: _FakeMangaOcrService(ready: false),
            lensRunner: runner,
          ),
        ),
      );
    }

    const Duration step = Duration(milliseconds: 50);
    Future<void> pumpUntil(String what, bool Function() done) =>
        pumpRealUntil(tester, done, what: what, pumpStep: step);

    // 自动识别这一轮走完的标志：拒绝后页面才给「识别本卷」，没有可用引擎才挂提示。
    final Finder volumeButton = find.byKey(
      const ValueKey<String>('manga_reader_ocr_volume_button'),
    );
    final Finder noEngineNotice = find.byKey(
      const ValueKey<String>('manga_ocr_no_engine_notice'),
    );

    Future<bool> disclosed() async =>
        (await tester.runAsync(hasGoogleLensDisclosure))!;

    await tester.runAsync(
      () => db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      ),
    );

    await openReader('google_lens');
    await pumpUntil('consent dialog shown', () => title.evaluate().isNotEmpty);
    expect(volumeButton, findsNothing, reason: '框还开着，这一轮没走完');
    expect(runner.requests, isEmpty, reason: '框还开着时不许上传');
    await tester.tap(find.text(t.manga_google_lens_disclosure_decline));
    // 屏障：「识别本卷」在拒绝的结果处理完之后才出现，不等同意就上传的话请求早已发出。
    await pumpUntil(
      'decline handled',
      () => title.evaluate().isEmpty && volumeButton.evaluate().isNotEmpty,
    );
    expect(title, findsNothing);
    expect(runner.requests, isEmpty, reason: '点了取消就一页都不能发出去');
    expect(registry.running(bookKey), isNull);
    expect(registry.queuedDirectories(bookKey), isEmpty);
    expect(await disclosed(), isFalse);

    // 换走再换回 Lens：重新问。同意了才开始识别。
    await openReader('local_onnx');
    // 屏障：「没有可用引擎」是本机引擎这一轮的终点，要问的话同意框在它之前就弹了。
    await pumpUntil(
      'local engine probed',
      () => noEngineNotice.evaluate().isNotEmpty,
    );
    expect(title, findsNothing);
    await openReader('google_lens');
    await pumpUntil('consent asked again', () => title.evaluate().isNotEmpty);
    expect(runner.requests, isEmpty);
    await tester.tap(find.text(t.manga_google_lens_disclosure_accept));
    await pumpRealUntilAsync(
      tester,
      () async => runner.requests.isNotEmpty && await disclosed(),
      what: 'Lens started, consent recorded',
      pumpStep: step,
    );
    expect(runner.requests, isNotEmpty);
    expect(await disclosed(), isTrue);
  });

  testWidgets('自动模式 + Google Lens：先过上传同意闸门，拒绝则不排任务、本次不再追问', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _FakeVolumeRunner runner = _FakeVolumeRunner();
    addTearDown(runner.close);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    int gateCalls = 0;

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_auto_volume_ocr_lens_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);
    const String bookKey = 'auto volume ocr lens book';

    Future<void> openReader({String engine = 'google_lens'}) async {
      await tester.runAsync(() async {
        // ProviderScope 卸载时会 dispose 它的 AppModel：每次开书用新实例。
        await tester.pumpWidget(
          _harness(
            _AutoOcrAppModel(db, engine: engine),
            _item(bookKey),
            bookKey,
            extraOverrides: <Override>[
              mangaOcrJobRegistryProvider.overrideWithValue(registry),
              mangaOcrServiceProvider.overrideWithValue(
                _FakeMangaOcrService(ready: false),
              ),
            ],
            ocrEngines: MangaOcrWizardEngines(
              service: _FakeMangaOcrService(ready: false),
              lensRunner: runner,
            ),
            lensGate: (BuildContext _) async {
              gateCalls++;
              return false;
            },
          ),
        );
        for (int i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      });
      await tester.pump();
    }

    await tester.runAsync(
      () => db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: bookKey,
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      ),
    );
    await openReader();
    expect(gateCalls, 1, reason: '云端引擎必须先征得上传同意');
    expect(runner.requests, isEmpty, reason: '拒绝上传就一页都不能发出去');
    expect(registry.running(bookKey), isNull);
    expect(registry.queuedDirectories(bookKey), isEmpty);

    // 同一次运行里重开这卷：不再每开一次就弹一次同意框。
    await tester.pumpWidget(const SizedBox.shrink());
    await openReader();
    expect(gateCalls, 1);
    expect(runner.requests, isEmpty);

    // 拒绝期间自动模式也给「识别本卷」入口：否则只能重启 app 才能再识别。
    // 600dp 下右上角动作默认平铺，入口直接可见。
    expect(
      find.byKey(const ValueKey<String>('manga_reader_ocr_volume_button')),
      findsOneWidget,
      reason: '拒绝 Lens 后自动模式不排任务，必须留一个主动识别的入口',
    );

    // 换走引擎再换回 Lens：重新征求同意（拒绝只对当时那个引擎偏好有效）。
    await tester.pumpWidget(const SizedBox.shrink());
    await openReader(engine: 'local_onnx');
    expect(gateCalls, 1, reason: '本机引擎不需要上传同意');
    await tester.pumpWidget(const SizedBox.shrink());
    await openReader();
    expect(gateCalls, 2, reason: '换回 Lens 必须重新问');
    expect(runner.requests, isEmpty);
  });

  testWidgets('悬浮顶栏：偏好开 → 书就绪后栏默认收起、正文全出血；固定 → 栏常驻且正文让位', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_floating_chrome_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);
    const String bookKey = '悬浮顶栏テスト';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: bookKey,
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(bookDir.path),
        chapterCount: 2,
        chaptersJson: '[]',
        importedAt: DateTime.now().millisecondsSinceEpoch,
        format: const Value<String>('manga'),
      ),
    );

    Future<void> pumpReady(AppModel appModel) async {
      await tester.runAsync(() async {
        await tester.pumpWidget(_harness(appModel, _item(bookKey), bookKey));
        await _untilContentReady(tester);
      });
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('manga_content_ready')),
        findsOneWidget,
      );
    }

    // 固定：栏常驻，正文顶部让出栏高（无状态栏 → 恰好 kMangaChromeBarHeight）。
    await pumpReady(_MangaTestAppModel(db));
    final Finder bar = find.byKey(
      const ValueKey<String>('manga_reader_top_bar'),
    );
    expect(bar, findsOneWidget, reason: '固定态顶栏常驻');
    expect(
      tester.getTopLeft(
        find.byKey(const ValueKey<String>('manga_content_ready')),
      ),
      const Offset(0, kMangaChromeBarHeight),
      reason: '固定态正文必须让出与栏同高的空间（BUG-2387 同款铁律）',
    );

    // 悬浮：栏默认收起（没有唤出手势前不画），正文全出血。
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpReady(_FloatingChromeAppModel(db));
    expect(bar, findsNothing, reason: '悬浮态默认收起');
    expect(
      tester.getTopLeft(
        find.byKey(const ValueKey<String>('manga_content_ready')),
      ),
      Offset.zero,
      reason: '悬浮态正文全出血',
    );
  });

  testWidgets('加载失败（无书行）时 chrome 不构建 → 无 OCR 相关按钮，但返回按钮仍在', (
    WidgetTester tester,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);

    await tester.pumpWidget(
      _harness(
        appModel,
        _item('missing_book'),
        'missing_book',
        extraOverrides: <Override>[
          mangaOcrServiceProvider.overrideWithValue(
            _FakeMangaOcrService(ready: true),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('manga_full_ocr_button')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_ocr_cancel_button')),
      findsNothing,
    );
    // 但**出口必须还在**。加载失败时正文只剩一行「找不到书籍文件」，返回键若
    // 跟着顶栏一起消失，iOS 上就彻底无路可走：没有系统返回键，本页
    // PopScope(canPop: false) 又关掉了侧滑返回，正文原生 WebView 的空白点击
    // 已被翻页占用——用户只能杀进程。出口不随内容存亡。
    expect(
      find.byKey(const ValueKey<String>('manga_reader_back_button')),
      findsOneWidget,
      reason: '加载失败态必须仍有返回按钮，否则 iOS 上是死锁',
    );
  });

  testWidgets('BUG-2449：整卷 OCR 任务归注册表，退出阅读页不取消底层任务、重进接回进度', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_ocr_registry_page_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);

    const String bookKey = 'ocr registry book';
    // 预置一个正在跑的任务：底层流的 onCancel 就是「执行器被真停」的探针。
    bool sourceCancelled = false;
    final StreamController<MangaOcrBackgroundEvent> source =
        StreamController<MangaOcrBackgroundEvent>(
          onCancel: () => sourceCancelled = true,
        );
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    final MangaOcrPageFocus focus = MangaOcrPageFocus();
    registry.start(
      job: MangaOcrBackgroundJob(
        bookKey: bookKey,
        managedDirectory: bookDir.path,
        engine: MangaOcrEngineId.localOnnx,
        events: source.stream,
        focus: focus,
      ),
      mangaJsonPath: p.join(bookDir.path, 'manga.json'),
    );
    source.add(
      const MangaOcrBackgroundEvent.progress(pagesDone: 1, pagesTotal: 2),
    );

    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: 'ocr registry book',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: true),
            ),
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
          ],
        ),
      );
      await _untilContentReady(tester);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    });
    await tester.pump();

    // 重进接回：书装好后 HUD 直接从注册表的快照显示进度。
    expect(
      find.text('OCR 1/2'),
      findsOneWidget,
      reason: '重进正在跑 OCR 的书，HUD 必须接回进度',
    );
    // 接回的任务可能是别处从第一页排的：阅读器要把它改道到读者眼前这页。
    expect(focus.take(), 'images/p001.jpg', reason: '接回任务时要把读者当前页送给任务（边看边识别）');

    // 退出阅读页：只是不再观察，底层任务不得被取消。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(sourceCancelled, isFalse, reason: '退出阅读页不得杀掉整卷 OCR');
    expect(registry.running(bookKey), isNotNull);

    // 真停只由用户取消触发。（真异步：fake zone 里 await 一个 async 函数不会被
    // 冲刷，要放进 runAsync。）
    await tester.runAsync(() async {
      await registry.cancel(bookKey);
      await source.close();
    });
    expect(sourceCancelled, isTrue);
  });

  testWidgets('HUD 取消按钮：外部任务运行时显示，点击后底层流收到 cancel、HUD 消失', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_ocr_cancel_button_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);

    const String bookKey = 'ocr cancel button book';
    bool sourceCancelled = false;
    final StreamController<MangaOcrBackgroundEvent> source =
        StreamController<MangaOcrBackgroundEvent>(
          onCancel: () => sourceCancelled = true,
        );
    addTearDown(source.close);
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    // 任务由阅读器**外**启动（注册表），阅读器只观察。
    registry.start(
      job: MangaOcrBackgroundJob(
        bookKey: bookKey,
        managedDirectory: bookDir.path,
        engine: MangaOcrEngineId.localOnnx,
        events: source.stream,
      ),
      mangaJsonPath: p.join(bookDir.path, 'manga.json'),
    );
    source.add(
      const MangaOcrBackgroundEvent.progress(pagesDone: 1, pagesTotal: 2),
    );

    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: 'ocr cancel button book',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: true),
            ),
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
          ],
        ),
      );
      await _untilContentReady(tester);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    });
    await tester.pump();

    final Finder cancelButton = find.byKey(
      const ValueKey<String>('manga_ocr_cancel_button'),
    );
    expect(find.text('OCR 1/2'), findsOneWidget);
    expect(cancelButton, findsOneWidget, reason: '外部任务运行时 HUD 旁必须有取消入口');
    expect(
      find.byKey(const ValueKey<String>('manga_full_ocr_button')),
      findsNothing,
      reason: '任务运行时也不得出现整卷 OCR 入口',
    );

    // 真异步：注册表 cancel 是 async 函数，fake zone 里不会被冲刷，放进 runAsync。
    await tester.runAsync(() async {
      await tester.tap(cancelButton);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    });
    await tester.pump();

    expect(sourceCancelled, isTrue, reason: '取消按钮必须真停底层任务');
    expect(registry.running(bookKey), isNull);
    expect(cancelButton, findsNothing, reason: '任务停了取消按钮随之消失');
    expect(find.text('OCR 1/2'), findsNothing, reason: 'HUD 进度随任务结束消失');
  });

  testWidgets('BUG-3605：远程 OCR 的上传段与识别段分开显示，进度不会走两遍', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    final _MangaTestAppModel appModel = _MangaTestAppModel(db);

    final Directory bookDir = Directory.systemTemp.createTempSync(
      'manga_ocr_remote_phase_',
    );
    addTearDown(() {
      if (bookDir.existsSync()) bookDir.deleteSync(recursive: true);
    });
    File(p.join(bookDir.path, 'manga.json')).writeAsStringSync(_mangaJson());
    Directory(p.join(bookDir.path, 'images')).createSync();
    File(p.join(bookDir.path, 'images', 'p001.jpg')).writeAsBytesSync(<int>[1]);
    File(p.join(bookDir.path, 'images', 'p002.jpg')).writeAsBytesSync(<int>[2]);

    const String bookKey = 'ocr remote phase book';
    final StreamController<MangaOcrBackgroundEvent> source =
        StreamController<MangaOcrBackgroundEvent>();
    final MangaOcrJobRegistry registry = MangaOcrJobRegistry();
    registry.start(
      job: MangaOcrBackgroundJob(
        bookKey: bookKey,
        managedDirectory: bookDir.path,
        engine: MangaOcrEngineId.pairedHost,
        events: source.stream,
      ),
      mangaJsonPath: p.join(bookDir.path, 'manga.json'),
    );
    // 上传段：已上传 1/2 页，host 还一页都没识别。
    source.add(
      const MangaOcrBackgroundEvent.progress(
        pagesDone: 1,
        pagesTotal: 2,
        uploading: true,
      ),
    );

    await tester.runAsync(() async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: 'ocr remote phase book',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(bookDir.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: DateTime.now().millisecondsSinceEpoch,
          format: const Value<String>('manga'),
        ),
      );
      await tester.pumpWidget(
        _harness(
          appModel,
          _item(bookKey),
          bookKey,
          extraOverrides: <Override>[
            mangaOcrServiceProvider.overrideWithValue(
              _FakeMangaOcrService(ready: true),
            ),
            mangaOcrJobRegistryProvider.overrideWithValue(registry),
          ],
        ),
      );
      await _untilContentReady(tester);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    });
    await tester.pump();

    expect(
      find.text('OCR · ${t.manga_remote_ocr_uploading(done: 1, total: 2)}'),
      findsOneWidget,
      reason: '上传段必须标成上传，不能冒充识别进度',
    );
    expect(
      find.text('OCR 1/2'),
      findsNothing,
      reason: '上传计数不得显示成「OCR x/y」，否则识别段从 0 重数就像走了两遍',
    );

    // 识别段：host 识别了 1/2 页。
    await tester.runAsync(() async {
      source.add(
        const MangaOcrBackgroundEvent.progress(pagesDone: 1, pagesTotal: 2),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    });
    await tester.pump();
    expect(find.text('OCR 1/2'), findsOneWidget);
    expect(
      find.text('OCR · ${t.manga_remote_ocr_uploading(done: 1, total: 2)}'),
      findsNothing,
    );

    await tester.runAsync(() async {
      await registry.cancel(bookKey);
      await source.close();
    });
  });

  testWidgets('页码弹窗关闭动画期间不使用已 dispose 的输入控制器', (WidgetTester tester) async {
    int? selected;
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext context) => FilledButton(
              onPressed: () async {
                selected = await showMangaPageJumpDialog(
                  context,
                  currentPage: 16,
                  total: 100,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '1');
    await tester.tap(find.text(t.dialog_ok));
    await tester.pumpAndSettle();

    expect(selected, 1);
    expect(tester.takeException(), isNull);
  });

  // BUG-1153：原守卫只验「HTML 里写了 generation」，不验丢弃。这一组验的是
  // 真正的丢弃判据——迟到的旧文档回调必须被拒，收尾步骤一步都不能跑。
  group('窗口 generation 闸门丢弃旧文档回调', () {
    test('只有与当前 generation 严格相等的回报才放行', () {
      expect(MangaWindowGeneration.isCurrent(7, 7), isTrue);
      expect(
        MangaWindowGeneration.isCurrent(7.0, 7),
        isTrue,
        reason: 'WebView 桥可能把整数回成 double',
      );
      expect(
        MangaWindowGeneration.isCurrent('7', 7),
        isTrue,
        reason: '部分平台的 evaluateJavascript 回字符串',
      );
    });

    test('迟到的旧 generation 被丢弃', () {
      // 场景：第 7 代文档的 onLoadStop 在第 8 代已经发起后才到。
      expect(MangaWindowGeneration.isCurrent(7, 8), isFalse);
      expect(MangaWindowGeneration.isCurrent('7', 8), isFalse);
      expect(
        MangaWindowGeneration.isCurrent(0, 3),
        isFalse,
        reason: '首个文档的迟到回调同样不能解锁第 3 代',
      );
    });

    test('对不上号或解析不出的回报一律 fail-closed', () {
      expect(
        MangaWindowGeneration.isCurrent(9, 8),
        isFalse,
        reason: '比当前更大同样是对不上号，不能放行',
      );
      expect(MangaWindowGeneration.isCurrent(null, 8), isFalse);
      expect(MangaWindowGeneration.isCurrent('undefined', 8), isFalse);
      expect(MangaWindowGeneration.isCurrent(<String>['8'], 8), isFalse);
      expect(MangaWindowGeneration.parse('not a number'), isNull);
      expect(
        MangaWindowGeneration.isCurrent(null, 0),
        isFalse,
        reason: '解析失败绝不能因为默认值 0 而误判成第 0 代',
      );
    });

    test('相邻两代文档带的 generation 标记必须不同，闸门才有可区分的依据', () {
      String documentFor(int generation) => mangaWindowDocument(
        <MokuroImage>[
          const MokuroImage(
            url: 'p.jpg',
            size: MokuroSize(100, 200),
            blocks: <MokuroBlock>[],
          ),
        ],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        currentSpread: 0,
        documentGeneration: generation,
      );

      expect(
        documentFor(7).contains('window.__mangaDocumentGeneration=7;'),
        isTrue,
      );
      expect(
        documentFor(8).contains('window.__mangaDocumentGeneration=8;'),
        isTrue,
      );
      expect(
        documentFor(7).contains('window.__mangaDocumentGeneration=8;'),
        isFalse,
        reason: '旧文档不能携带新 generation，否则闸门永远放行',
      );
    });
  });

  test('webtoon 进度经书级进度仓写穿本地卷那一章：页内千分比往返', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    await db.prefsCore.load();
    addTearDown(db.close);
    const String bookKey = 'webtoon_book';
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: bookKey,
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored('/tmp/$bookKey'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
      ),
    );
    final String uid = (await db.resolveEpubBookUid(bookKey))!;
    final ReaderProgressStore store = ReaderProgressStore(db);

    // 页面的落库口径：sectionIndex=页码、normCharOffset=0、charOffset=页内千分比。
    await store.commit(
      LocalProgressWrite(
        bookUid: uid,
        sectionIndex: 3,
        normCharOffset: 0,
        charAnchor: ReaderCharAnchor.exact(
          mangaWebtoonFractionToCharOffset(0.75),
        ),
      ),
    );
    final ReaderPosition? restored = await store.findByBookUid(uid);
    expect(restored, isNotNull);
    expect(restored!.sectionIndex, 3);
    expect(
      mangaCharOffsetToWebtoonFraction(restored.charOffset),
      0.75,
      reason: 'webtoon 页内滚动位置必须经 charOffset 千分比写穿并无损恢复',
    );
    // 单章作品的书级进度就是它那一章的状态（设计 §3.9），reader_positions 不留漫画行。
    final MangaChapterProgress? chapter = await MangaProgressStore(
      db,
    ).chapter(bookUid: uid, chapterKey: kLocalVolumeChapterKey);
    expect(chapter?.page, 3);
    expect(await db.getAllReaderPositions(), isEmpty);
  });

  group('键位经注册表解析后的上下文门控（inputActionForShortcut）', () {
    // 键位本身由 ShortcutRegistry(ShortcutScope.manga) 解析、左右键朝向由
    // resolveMangaArrowPageTurn 校正（各自有测试）；这里守的是「拿到动作之后，
    // 当前上下文该不该执行」这层——它承载了本页与阅读器最关键的行为差异。
    test('查词弹窗显示时左右方向键仍翻页（关弹窗并翻页）', () {
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.mangaPageForward,
          crossPageStep: true,
          dictionaryShown: true,
          mode: MangaReadingMode.spread,
        ),
        MangaReaderInputAction.next,
        reason: '与阅读器相反：漫画在弹窗可见时不让位给弹窗，左右键必须仍然翻页',
      );
    });

    test('Escape（mangaDismissDict）仅在弹窗可见时消费', () {
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.mangaDismissDict,
          crossPageStep: false,
          dictionaryShown: true,
          mode: MangaReadingMode.spread,
        ),
        MangaReaderInputAction.dismissDictionary,
      );
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.mangaDismissDict,
          crossPageStep: false,
          dictionaryShown: false,
          mode: MangaReadingMode.spread,
        ),
        isNull,
        reason: '无弹窗时不消费 Escape，交给外层（退书 / PopScope）',
      );
    });

    test('弹窗可见时非方向键（空格等）让位给词典', () {
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.mangaPageForward,
          crossPageStep: false,
          dictionaryShown: true,
          mode: MangaReadingMode.spread,
        ),
        isNull,
        reason: '词典内容仍保留自己的空格键语义',
      );
    });

    test('webtoon 模式：纵向键交原生竖滚，左右方向键仍翻页', () {
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.mangaPageForward,
          crossPageStep: false,
          dictionaryShown: false,
          mode: MangaReadingMode.webtoon,
        ),
        isNull,
        reason: 'webtoon 每页 width:100vw，纵向键属 WebView 原生滚动',
      );
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.mangaPageForward,
          crossPageStep: true,
          dictionaryShown: false,
          mode: MangaReadingMode.webtoon,
        ),
        MangaReaderInputAction.next,
        reason: '左右键是跨页步进语义，不受纵向滚动模式影响',
      );
    });

    test('未绑定动作 / 非本 scope 动作不产生输入', () {
      expect(
        mangaInputActionForShortcut(
          action: null,
          crossPageStep: true,
          dictionaryShown: false,
          mode: MangaReadingMode.spread,
        ),
        isNull,
      );
      expect(
        mangaInputActionForShortcut(
          action: ShortcutAction.readerPageForward,
          crossPageStep: false,
          dictionaryShown: false,
          mode: MangaReadingMode.spread,
        ),
        isNull,
        reason: '别的 scope 的动作落到这里只能是接线错误，不得被当成翻页',
      );
    });
  });

  test('查词弹窗外的滚轮按主轴解析前后翻页', () {
    expect(
      mangaWheelInputAction(const Offset(0, 120)),
      MangaReaderInputAction.next,
    );
    expect(
      mangaWheelInputAction(const Offset(-120, 1)),
      MangaReaderInputAction.previous,
    );
    expect(
      mangaWheelInputAction(const Offset(0, 1)),
      isNull,
      reason: '过滤触控板噪声',
    );
  });

  test('漫画正文按键桥接只捕获导航键并保持幂等', () {
    // 桥已改走共享生成器 webViewKeyBridgeScript（手写版少了「放行修饰键组合 /
    // IME 组字 / 输入框」三条判据，会吞 Ctrl+方向键和词典搜索框里的方向键）。
    // JS 本身的通用不变式由 test/focus/webview_key_bridge_test.dart 守，这里只钉
    // 本页特有的接线：键表、幂等、独占、不转发长按。
    final String script = mangaNavigationKeyBridgeScript;
    expect(
      script,
      contains('__fushiKeyBridgeInstalled_onMangaNavigationKey'),
      reason: '每次换加载窗口都会重新注入，必须幂等，否则 listener 叠加导致一次按键翻两页',
    );
    expect(script, contains("'ArrowLeft'"));
    expect(script, contains("'ArrowRight'"));
    expect(script, contains("'Escape'"));
    expect(script, contains('preventDefault()'));
    expect(
      script,
      contains('stopImmediatePropagation()'),
      reason: '导航键必须独占给 Dart',
    );
    // 反馈 uz_2m0E_Eu ②：长按 ← / → 也连发翻页，桥把长按转发过来并带上 e.repeat，
    // 由 Dart 侧 _heldInputVerdict 等上一页动画落定才放行（不堆翻页风暴）。
    expect(
      script,
      isNot(contains('if (e.repeat) return;')),
      reason: '长按要转发给 Dart 做节流，不能在 JS 里丢掉',
    );
    expect(
      script,
      contains("callHandler('onMangaNavigationKey', _hit, !!e.repeat)"),
      reason: '回传命中的 token 与是否长按重复，Dart 侧据此节流',
    );
  });

  test('高频翻页在异步窗口加载期间累积并按净位移排空', () async {
    final MangaTurnQueue queue = MangaTurnQueue();
    final Completer<void> firstWindowLoad = Completer<void>();
    final List<int> applied = <int>[];
    bool blockFirstStep = true;

    Future<void> applyStep(int step) async {
      applied.add(step);
      if (blockFirstStep) {
        blockFirstStep = false;
        await firstWindowLoad.future;
      }
    }

    final Future<void> firstDrain = queue.enqueue(
      1,
      maxMagnitude: 100,
      canApply: () => true,
      applyStep: applyStep,
    );
    await Future<void>.delayed(Duration.zero);
    expect(applied, <int>[1], reason: '第一步模拟跨预载窗口，正在等待 WebView loadData');

    // 完整压力序列：→→→→←←→→→→。第一步在飞期间剩余输入净值为 +5。
    for (final int step in <int>[1, 1, 1, -1, -1, 1, 1, 1, 1]) {
      unawaited(
        queue.enqueue(
          step,
          maxMagnitude: 100,
          canApply: () => true,
          applyStep: applyStep,
        ),
      );
    }
    expect(queue.pendingDelta, 5);

    firstWindowLoad.complete();
    await firstDrain;
    expect(applied, <int>[
      1,
      1,
      1,
      1,
      1,
      1,
    ], reason: '不得因窗口加载在飞而丢后半批输入，最终净前进 6 个 spread');
    expect(queue.pendingDelta, 0);
    expect(queue.isDraining, isFalse);
  });
}
