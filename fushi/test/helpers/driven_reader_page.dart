import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages  — 测试桩需直接实现该平台接口（flutter_inappwebview 的传递依赖）
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import 'fake_anki_repository.dart';
import 'fake_inappwebview_platform.dart';
import 'pump_real_until.dart';
import 'test_platform_services.dart';

/// 真的挂起 [ReaderFushiPage]、正文 WebView 由测试扮演的装置：测试替 JS 引擎发恢复
/// 回执 / 滚动回报、回答进度快照，页面的 Dart 侧（位置机、进度、chrome）全走生产代码。
class DrivenReaderPage {
  DrivenReaderPage._(this.tester);

  final WidgetTester tester;
  late final FushiDatabase db;
  late final AppModel appModel;
  late final PlatformServices _platformServices;

  /// 包在阅读页外面的一层（来源回看的作用域等）。
  Widget Function(Widget page)? _wrapPage;

  /// 正文 WebView 画什么；缺省零尺寸。
  Widget Function()? _webViewSurface;

  /// 正文 WebView 的事件口（[InAppWebViewPlatform] 上注册过 `onReaderScroll` 的那个）。
  _DrivenController? _body;

  /// 正文 WebView 报文档装完（`onLoadStop`）。
  late void Function() _loadStop;

  /// `stableProgressInvocation` 的回答：`当前,总数,页首字,页尾字`。
  String stableProgress = '0,1000,0,100';

  /// 分页引擎 `pageInfo()` 的回答（当前页，总页数；1 起）。
  (int, int)? pageInfo;

  /// 正文引擎在 `loadUrl` 返回之前就报恢复落定（页面生命周期比平台调用的答复走得快）。
  bool restoresBeforeLoadReturns = false;

  /// 页面对正文 WebView 求值过的脚本。
  final List<String> evaluated = <String>[];

  /// 正文 WebView 装过几次文档（整章重载也算）。
  int documentLoads = 0;

  static const int chapterCount = 5;

  /// 每章正文字数（学习字数口径），五章等长。
  static const int chapterChars = 1000;

  static Future<DrivenReaderPage> pump(
    WidgetTester tester, {
    List<({String label, String href})> toc =
        const <({String label, String href})>[],
    String chapterBody = '',
    Set<int> imageChapters = const <int>{},
    ReaderViewMode viewMode = ReaderViewMode.paginated,
    Future<void> Function(FushiDatabase db, PreferencesRepository prefs)? seed,
    Future<void> Function(AppModel appModel)? beforeOpen,
    Widget Function(Widget page)? wrapPage,
    Widget Function()? webViewSurface,
  }) async {
    final DrivenReaderPage driver = DrivenReaderPage._(tester)
      .._wrapPage = wrapPage
      .._webViewSurface = webViewSurface;
    InAppWebViewPlatform.instance = _DrivenPlatform(driver);
    addTearDown(installFakeInAppWebViewPlatform);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final Directory tmp = Directory.systemTemp.createTempSync('driven_reader_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上句柄可能还没放掉；系统临时目录自己会清。
      }
    });
    for (final (String, Object?) channel in <(String, Object?)>[
      ('window_manager', false),
      ('plugins.flutter.io/path_provider', tmp.path),
    ]) {
      final MethodChannel c = MethodChannel(channel.$1);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        c,
        (MethodCall _) async => channel.$2,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          c,
          null,
        ),
      );
    }
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    // 阅读器设置挂在来源单例上、绑着打开它的那个库：不清掉，下一条用例会接着用
    // 已关库的旧设置。
    ReaderFushiSource.readerSettings = null;
    addTearDown(() => ReaderFushiSource.readerSettings = null);
    final PlatformServices platformServices = driver._platformServices =
        testPlatformServices();
    final PreferencesRepository prefsRepo = PreferencesRepository(db);
    final Directory book = Directory('${tmp.path}/book');
    _writeBook(
      book,
      toc: toc,
      chapterBody: chapterBody,
      imageChapters: imageChapters,
    );
    await tester.runAsync(() async {
      await prefsRepo.loadFromDb();
      await db
          .into(db.epubBooks)
          .insert(
            EpubBooksCompanion.insert(
              bookKey: 'k',
              title: 't',
              epubPath: '${tmp.path}/k.epub',
              extractDir: StoredPath.external(book.path),
              chapterCount: chapterCount,
              chaptersJson: '[]',
              importedAt: 0,
              uid: const Value<String>('u'),
            ),
          );
      await seed?.call(db, prefsRepo);
    });
    driver.db = db;
    final AppModel appModel = driver.appModel = AppModel(platformServices)
      ..wireDatabaseForTesting(db)
      ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: tmp);
    appModel.locales = const <String, Locale>{
      'en': Locale('en'),
      'zh-CN': Locale('zh', 'CN'),
    };
    appModel.themeNotifier = ThemeNotifier(db, () => appModel.textTheme);
    if (beforeOpen != null) await tester.runAsync(() => beforeOpen(appModel));
    await driver.open(viewMode: viewMode);
    return driver;
  }

  /// 打开阅读页。[closePage] 之后再调就是关书重开：同一个库、同一个进程级有声书会话。
  Future<void> open({
    ReaderViewMode viewMode = ReaderViewMode.paginated,
  }) async {
    _body = null;
    const Widget page = ReaderFushiPage(bookKey: 'k');
    await tester.pumpWidget(_app(_wrapPage?.call(page) ?? page));
    // 开书链的读盘 / isolate / 数据库都在真时间里跑：等到正文 WebView 装好为止。
    await pumpRealUntil(
      tester,
      () => _body != null,
      what: '正文 WebView 创建',
      pumpStep: const Duration(milliseconds: 100),
    );
    await tester.runAsync(
      () => ReaderFushiSource.readerSettings!.setViewMode(viewMode),
    );
    // 字数重算、目录锚点等开书后台任务落定。
    await settle(rounds: 10);
  }

  Widget _app(Widget home) => ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(_platformServices),
      ankiRepositoryProvider.overrideWithValue(FakeAnkiRepository()),
      appProvider.overrideWith((Ref ref) => appModel),
    ],
    child: TranslationProvider(child: MaterialApp(home: home)),
  );

  static void _writeBook(
    Directory book, {
    required List<({String label, String href})> toc,
    required String chapterBody,
    required Set<int> imageChapters,
  }) {
    Directory('${book.path}/META-INF').createSync(recursive: true);
    File('${book.path}/META-INF/container.xml').writeAsStringSync(
      '<?xml version="1.0"?><container version="1.0" '
      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
      '<rootfile full-path="content.opf" '
      'media-type="application/oebps-package+xml"/></rootfiles></container>',
    );
    final Iterable<int> chapters = Iterable<int>.generate(chapterCount);
    File('${book.path}/content.opf').writeAsStringSync(
      '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
      'version="3.0" unique-identifier="i">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:title>t</dc:title><dc:language>ja</dc:language>'
      '<dc:identifier id="i">x</dc:identifier></metadata><manifest>'
      '<item id="nav" href="nav.xhtml" properties="nav" '
      'media-type="application/xhtml+xml"/>'
      '${chapters.map((int i) => '<item id="c$i" href="c$i.xhtml" media-type="application/xhtml+xml"/>').join()}'
      '</manifest><spine>${chapters.map((int i) => '<itemref idref="c$i"/>').join()}</spine></package>',
    );
    File('${book.path}/nav.xhtml').writeAsStringSync(
      '<html xmlns="http://www.w3.org/1999/xhtml" '
      'xmlns:epub="http://www.idpf.org/2007/ops"><body>'
      '<nav epub:type="toc"><ol>'
      '${toc.map((({String label, String href}) e) => '<li><a href="${e.href}">${e.label}</a></li>').join()}'
      '</ol></nav></body></html>',
    );
    for (final int i in chapters) {
      File('${book.path}/c$i.xhtml').writeAsStringSync(
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title>'
        '</head><body>'
        '${imageChapters.contains(i)
            ? '<img src="i.png"/>'
            : chapterBody.isEmpty
            ? '<p>${'字' * chapterChars}</p>'
            : chapterBody}'
        '</body></html>',
      );
    }
  }

  /// 让真时间里的 IO / isolate 与测试时钟一起往前走。
  Future<void> settle({int rounds = 3}) async {
    for (int i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// 替正文引擎发一条事件。代次 / 文档 id 是页面内部状态：对不上的信封被 router 与
  /// 位置机丢弃，所以把小整数都报一遍，恰好一份生效。
  void _emit(String handler) {
    final Function callback = _body!.handlers[handler]!;
    for (int doc = 0; doc <= 4; doc++) {
      for (int gen = 0; gen <= 6; gen++) {
        Function.apply(callback, <Object?>[
          <dynamic>[
            <String, Object?>{'doc': doc, 'gen': gen},
          ],
        ]);
      }
    }
  }

  /// 本章恢复落定（正文可见）。
  Future<void> completeRestore() async {
    _emit('onRestoreComplete');
    await settle();
  }

  /// 正文文档装完：页面随后注入引擎、恢复歌词模式等。
  Future<void> finishLoad() async {
    _loadStop();
    await settle(rounds: 6);
  }

  /// 正文滚到 [current]（本章 1000 字里的第几字）：一次滚动回报 + 采样落地。
  Future<void> scrollTo(int current) async {
    stableProgress = '$current,1000,$current,${current + 100}';
    // 位置机按墙钟节流（50ms）：真时间走过去再报。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    _emit('onReaderScroll');
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 20));
  }

  Object? _answer(String source) {
    evaluated.add(source);
    if (source.contains('fushiProgressDetails')) return stableProgress;
    if (source == ReaderPaginationScripts.pageInfoInvocation()) {
      return switch (pageInfo) {
        (final int current, final int total) => jsonEncode(<String, int>{
          'currentPage': current,
          'totalPages': total,
        }),
        null => null,
      };
    }
    if (source.contains('var ok = {};')) {
      return jsonEncode(<String, bool>{
        'bridge': true,
        'engine': true,
        'boot': true,
      });
    }
    return null;
  }

  /// 关书：页面没了，app 还在，可以再 [open]。
  Future<void> closePage() => _unmountTo(_app(const SizedBox.shrink()));

  /// 连 app 一起卸载，并放掉页面留下的定时器。
  Future<void> close() => _unmountTo(const SizedBox.shrink());

  Future<void> _unmountTo(Widget rest) async {
    await tester.pumpWidget(rest);
    await settle();
    await tester.pump(const Duration(seconds: 30));
  }
}

class _DrivenPlatform extends InAppWebViewPlatform {
  _DrivenPlatform(this.driver);

  final DrivenReaderPage driver;

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) => _DrivenWebViewWidget(params, driver);
}

class _DrivenWebViewWidget extends PlatformInAppWebViewWidget {
  _DrivenWebViewWidget(super.params, this.driver) : super.implementation();

  final DrivenReaderPage driver;

  @override
  Widget build(BuildContext context) =>
      _DrivenWebView(params: params, driver: driver);

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

class _DrivenWebView extends StatefulWidget {
  const _DrivenWebView({required this.params, required this.driver});

  final PlatformInAppWebViewWidgetCreationParams params;
  final DrivenReaderPage driver;

  @override
  State<_DrivenWebView> createState() => _DrivenWebViewState();
}

class _DrivenWebViewState extends State<_DrivenWebView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final _DrivenController controller = _DrivenController(widget.driver);
      final PlatformInAppWebViewWidgetCreationParams params = widget.params;
      final Object? wrapped =
          params.controllerFromPlatform?.call(controller) ?? controller;
      Function.apply(params.onWebViewCreated!, <Object?>[wrapped]);
      if (controller.handlers.containsKey('onReaderScroll')) {
        widget.driver._body = controller;
        widget.driver._loadStop = () =>
            Function.apply(params.onLoadStop!, <Object?>[wrapped, null]);
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      widget.driver._webViewSurface?.call() ?? const SizedBox.shrink();
}

class _DrivenController extends PlatformInAppWebViewController {
  _DrivenController(this.driver)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 0),
      );

  final DrivenReaderPage driver;
  final Map<String, Function> handlers = <String, Function>{};

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) => handlers[handlerName] = callback;

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async => identical(driver._body, this) ? driver._answer(source) : null;

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript({
    required String functionBody,
    Map<String, dynamic> arguments = const <String, dynamic>{},
    ContentWorld? contentWorld,
  }) async => null;

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    @Deprecated('unused') Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    if (!identical(driver._body, this)) return;
    driver.documentLoads++;
    if (driver.restoresBeforeLoadReturns) driver._emit('onRestoreComplete');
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
  }) async {}

  @override
  void dispose({bool isKeepAlive = false}) {}
}
