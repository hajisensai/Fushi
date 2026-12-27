import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'package:fushi/src/media/novel/online/lnreader_fetch_bridge.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_book_descriptor.dart';
import 'package:fushi/src/webview/webview_escape_policy.dart';
import 'package:fushi/src/webview/webview_new_window.dart';

/// 插件执行失败（插件自己抛的异常 / 宿主找不到插件 / 网络失败），消息原样来自 JS。
class LnReaderPluginException implements Exception {
  const LnReaderPluginException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 宿主页的内容安全策略：除脚本（inline + eval）外一律 `none`。
///
/// `default-src` 只管抓取类请求；表单提交与 `<base>` 不归它管，所以 `form-action` /
/// `base-uri` 单独封死（BUG-6141：插件 `form.submit()` 能把 POST 直接打到本机地址，绕过取数桥的
/// 本机地址拦截）。顶层导航 CSP 管不了（`navigate-to` 没有浏览器实现），由
/// [lnReaderHostNavigationPolicy] 在宿主页加载完后一律取消。
const String lnReaderHostCsp =
    "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; "
    "form-action 'none'; base-uri 'none'";

/// 宿主页（`initialData`）：只有一条 CSP meta，宿主与插件脚本都由 Dart 注入。
const String lnReaderHostHtml =
    '<!doctype html><html><head><meta charset="utf-8">'
    '<meta http-equiv="Content-Security-Policy" content="$lnReaderHostCsp">'
    '</head><body></body></html>';

/// 插件页背后没有用户：任何离开宿主页的请求都不放（[webViewMayEscape] 的 never 档）。
const WebViewEscapePermission lnReaderEscapePermission =
    WebViewEscapePermission.never;

/// 宿主 WebView 的导航判据（BUG-6141）：宿主页（`initialData`）加载完之前放行（那就是它自己），
/// 之后的一切导航——插件 `location = …` / `form.submit()` / iframe——按 [lnReaderEscapePermission]
/// 判，一律取消：插件网络只许经取数桥，也不许把宿主页换成一份没有 CSP、却仍挂着桥的文档。
///
/// Windows fork 的 `shouldOverrideUrlLoading` 由 CDP `Fetch.requestPaused`（resourceType
/// Document、request 阶段）驱动，脚本发起的顶层导航与表单提交都是 Document 请求，取消即
/// `Fetch.failRequest`（`in_app_webview.cpp`）；BUG-117 说的「点击不触发」是 NavigationStarting
/// 路径，与此无关。
NavigationActionPolicy lnReaderHostNavigationPolicy({
  required bool hostDocumentLoaded,
  required bool? hasGesture,
}) {
  if (!hostDocumentLoaded) return NavigationActionPolicy.ALLOW;
  return webViewMayEscape(
        permission: lnReaderEscapePermission,
        activation: webViewPlatformActivation(
          hasGesture: hasGesture,
          request: WebViewEscapeRequest.navigation,
        ),
      )
      ? NavigationActionPolicy.ALLOW
      : NavigationActionPolicy.CANCEL;
}

/// 装载插件所需的源码与持久化存储快照。
typedef LnReaderPluginSource = ({String code, Map<String, Object?> storage});

/// LNReader 插件执行面对外的部分：装载 / 详情 / 正文 / 地址 / XHTML / 生命周期。
///
/// 取目录（[LnReaderRuntime.popular] / [LnReaderRuntime.search]）不在这里，只经
/// `LnReaderSourceSession`；`LnReaderManager.runtime` 对外就是这个窄类型（架构重构
/// M3，审计 ops-reimplements-catalog）。
abstract interface class LnReaderHostRuntime {
  /// 确保插件已装载（运行时重建后会自动重新装载），返回插件自报的元数据。
  Future<LnReaderPluginInfo> ensureLoaded(
    String pluginId,
    Future<LnReaderPluginSource> Function() source,
  );

  /// 卸载 / 更新插件后调用：下次 [ensureLoaded] 重新读源码。
  Future<void> forget(String pluginId);

  /// 作品详情。多页目录（`totalPages > 1` 且插件有 `parsePage`）已合并成完整
  /// 章节表。
  Future<LnReaderNovel> novel(String pluginId, String path);

  /// 章节正文（插件给的 HTML）。
  Future<String> chapter(String pluginId, String path);

  /// 相对路径 → 源站网页地址（插件 `resolveUrl`，缺省 site + path）。
  Future<String> resolveUrl(
    String pluginId,
    String path, {
    required bool isNovel,
  });

  /// 章节 HTML → EPUB 可用的 XHTML 片段，图片换成 `[imagePrefix]N.ext`。
  Future<LnReaderXhtml> toXhtml(
    String html, {
    required String baseUrl,
    required String imagePrefix,
  });

  Future<void> dispose();
}

/// LNReader 插件的完整执行面：[LnReaderHostRuntime] 加上取目录。生产实现是
/// [WebViewLnReaderRuntime]；测试注入假实现。
abstract interface class LnReaderRuntime implements LnReaderHostRuntime {
  Future<List<LnReaderNovelItem>> popular(
    String pluginId, {
    required int page,
    required bool latest,
    Map<String, Object?>? filters,
  });

  Future<List<LnReaderNovelItem>> search(
    String pluginId, {
    required String query,
    required int page,
  });
}

/// 「哪些插件装在当前这一代宿主里」的账本（审查 B2）。
///
/// WebView 闲置销毁或 renderer 死亡后，新一代宿主里一个插件都没有；而浏览页翻页 /
/// 搜索、详情页、下载都直接调插件方法、不经 [LnReaderRuntime.ensureLoaded]。所以
/// 每次插件方法调用前都经 [ensure]：这一代没装就用记住的源码重新装。
class LnReaderPluginLedger {
  final Map<String, Future<LnReaderPluginSource> Function()> _sources =
      <String, Future<LnReaderPluginSource> Function()>{};
  final Map<String, LnReaderPluginInfo> _loaded =
      <String, LnReaderPluginInfo>{};
  final Map<String, Future<LnReaderPluginInfo>> _loading =
      <String, Future<LnReaderPluginInfo>>{};

  // 同一 WebView 里也可能卸载后重新装载同一个 id。装载、JS 闭包和写回
  // 共享这次装载的代次，清除数据不能只靠从 JS 插件表里删除名字。
  int _serial = 0;
  final Map<String, int> _generations = <String, int>{};
  final Map<String, Future<void>> _writing = <String, Future<void>>{};

  int? generationOf(String pluginId) => _generations[pluginId];

  /// 同一插件按桥回调到达顺序写完整快照。排队期间被清除的写入不能再落库。
  /// 队尾只用来等写入结束，持久化错误仍由发起该次写入的调用方收到。
  Future<void> persist(
    String pluginId,
    int generation,
    Future<void> Function() write,
  ) async {
    if (generationOf(pluginId) != generation) return;
    final Future<void>? previous = _writing[pluginId];
    final Completer<void> done = Completer<void>();
    _writing[pluginId] = done.future;
    try {
      if (previous != null) await previous;
      if (generationOf(pluginId) == generation) await write();
    } finally {
      done.complete();
      if (identical(_writing[pluginId], done.future)) {
        unawaited(_writing.remove(pluginId));
      }
    }
  }

  Future<void> drain(String pluginId) =>
      _writing[pluginId] ?? Future<void>.value();

  LnReaderPluginInfo? infoOf(String pluginId) => _loaded[pluginId];

  /// 这一代宿主已装载就直接返回；否则用 [source]（缺省用上次记住的）经 [load]
  /// 装进宿主。从没给过源码的插件返回 null——交给宿主报 `Plugin not loaded`。
  Future<LnReaderPluginInfo?> ensure(
    String pluginId, {
    Future<LnReaderPluginSource> Function()? source,
    required Future<LnReaderPluginInfo> Function(LnReaderPluginSource source)
    load,
  }) {
    if (source != null) _sources[pluginId] = source;
    final LnReaderPluginInfo? info = _loaded[pluginId];
    if (info != null) return Future<LnReaderPluginInfo?>.value(info);
    final Future<LnReaderPluginSource> Function()? remembered =
        _sources[pluginId];
    if (remembered == null) return Future<LnReaderPluginInfo?>.value();
    final Future<LnReaderPluginInfo> pending = _loading[pluginId] ??= () async {
      final int generation = ++_serial;
      _generations[pluginId] = generation;
      try {
        await drain(pluginId);
        final LnReaderPluginSource input = await remembered();
        if (generationOf(pluginId) != generation) {
          throw LnReaderPluginException('Plugin load cancelled: $pluginId');
        }
        final LnReaderPluginInfo loaded = await load(input);
        if (generationOf(pluginId) == generation) _loaded[pluginId] = loaded;
        return loaded;
      } finally {
        if (generationOf(pluginId) == generation) {
          unawaited(_loading.remove(pluginId));
          if (!_loaded.containsKey(pluginId)) _generations.remove(pluginId);
        }
      }
    }();
    return pending;
  }

  /// 这一代宿主没了：装载状态作废，源码回调保留（下次调用自动重装）。
  void hostGone() {
    _generations.clear();
    _loaded.clear();
    _loading.clear();
  }

  /// 卸载 / 更新：连源码回调一起忘掉，下次由调用方重新给源码。
  void forget(String pluginId) {
    _generations.remove(pluginId);
    _sources.remove(pluginId);
    _loaded.remove(pluginId);
    _loading.remove(pluginId);
  }
}

/// 在一个 headless WebView 里跑 LNReader 插件。
///
/// - 懒建：第一次调用才起 WebView（桌面 WebView2 要求 Flutter view 已挂载，
///   这时一定已有首帧）；空闲 [idleTimeout] 后自动销毁，释放 renderer 子进程。
/// - renderer 死亡：在途调用全部以异常结束，下一次调用重建并重新装载插件。
///   `onRenderProcessGone` 回调**必须传**——Android 侧拿不到回调时默认动作是连
///   整个 app 进程一起杀。
/// - 所有出站请求经 [LnReaderFetchBridge]（app 代理 + 无 CORS）。
class WebViewLnReaderRuntime implements LnReaderRuntime {
  WebViewLnReaderRuntime({
    required LnReaderFetchBridge fetchBridge,
    required this.onStoragePersist,
    this.idleTimeout = const Duration(minutes: 5),
    this.callTimeout = const Duration(minutes: 3),
    Future<String> Function(String key)? assetLoader,
  }) : _fetchBridge = fetchBridge,
       _assetLoader = assetLoader ?? rootBundle.loadString;

  final LnReaderFetchBridge _fetchBridge;

  /// 插件写了 `@libs/storage`：把该插件的完整存储快照交给持久层。
  final Future<void> Function(String pluginId, Map<String, Object?> data)
  onStoragePersist;
  final Duration idleTimeout;
  final Duration callTimeout;
  final Future<String> Function(String key) _assetLoader;

  static const String libsAsset = 'assets/lnreader/lnreader_libs.js';
  static const String hostAsset = 'assets/lnreader/lnreader_host.js';

  HeadlessInAppWebView? _webView;
  Future<InAppWebViewController>? _ready;
  final LnReaderPluginLedger _plugins = LnReaderPluginLedger();
  int _inFlight = 0;
  Timer? _idleTimer;
  bool _disposed = false;

  /// 当前这一代 WebView 死亡时完成；在途调用与它赛跑。
  Completer<void> _death = Completer<void>();

  Future<InAppWebViewController> _controller() {
    if (_disposed) {
      return Future<InAppWebViewController>.error(
        StateError('LNReader runtime disposed'),
      );
    }
    final Future<InAppWebViewController>? current = _ready;
    if (current != null) return current;
    final Future<InAppWebViewController> started = _start();
    _ready = started;
    // 起不来（宿主脚本失败 / 30 s 未加载）：立刻拆掉这一代，下一次调用重试，
    // 而不是在空闲销毁前一直返回同一个失败；超时那一代的 WebView 也随之释放。
    unawaited(
      started.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_ready, started)) unawaited(_teardown());
        },
      ),
    );
    return started;
  }

  Future<InAppWebViewController> _start() async {
    final String libs = await _assetLoader(libsAsset);
    final String host = await _assetLoader(hostAsset);
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final Completer<InAppWebViewController> loaded =
        Completer<InAppWebViewController>();
    // 宿主页第一次 onLoadStop 之后插件代码才会进来；从这一刻起不再放行任何导航。
    bool hostDocumentLoaded = false;
    _death = Completer<void>();
    final HeadlessInAppWebView webView = HeadlessInAppWebView(
      initialData: InAppWebViewInitialData(
        // CSP 封死页面自己的网络（fetch / XHR / WebSocket / 资源加载）：插件是任意
        // 第三方 JS，不封的话它可以绕过宿主桥（代理装配 + 本机地址拦截）直接用
        // WebView 原生网络打本机服务（审查 B1）。宿主与插件脚本由 Dart 注入、插件
        // 经 `new Function` 执行，所以只放行 inline + eval；DOMParser 产出的文档
        // 是惰性的，不受影响。
        data: lnReaderHostHtml,
        mimeType: 'text/html',
        encoding: 'utf-8',
        baseUrl: WebUri('https://fushi.local/lnreader/'),
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        // 宿主页不加载任何外部资源；插件网络全部经桥。
        blockNetworkImage: true,
        disableContextMenu: true,
        // BUG-6141：导航不归 CSP 管，交 shouldOverrideUrlLoading 取消。
        useShouldOverrideUrlLoading: true,
      ),
      shouldOverrideUrlLoading:
          (InAppWebViewController _, NavigationAction action) async =>
              lnReaderHostNavigationPolicy(
                hostDocumentLoaded: hostDocumentLoaded,
                hasGesture: action.hasGesture,
              ),
      // 插件 window.open 不开任何窗口（[lnReaderEscapePermission]；不开窗的应答只经
      // [declineWebViewNewWindow]，BUG-5963）。
      onCreateWindow: (InAppWebViewController c, CreateWindowAction a) =>
          declineWebViewNewWindow(c, a),
      onWebViewCreated: (InAppWebViewController controller) {
        controller.addJavaScriptHandler(
          handlerName: 'fushiLnFetch',
          callback: (List<dynamic> args) =>
              _fetchBridge.perform(args.isEmpty ? null : args.first),
        );
        controller.addJavaScriptHandler(
          handlerName: 'fushiLnStorage',
          callback: (List<dynamic> args) async {
            final Object? payload = args.isEmpty ? null : args.first;
            if (payload case {
              'id': final String pluginId,
              'generation': final num generation,
              'data': final Map data,
            }) {
              await _plugins.persist(
                pluginId,
                generation.toInt(),
                () => onStoragePersist(
                  pluginId,
                  data.map(
                    (Object? key, Object? value) =>
                        MapEntry<String, Object?>(key.toString(), value),
                  ),
                ),
              );
            }
            return true;
          },
        );
      },
      onLoadStop: (InAppWebViewController controller, WebUri? url) async {
        hostDocumentLoaded = true;
        if (loaded.isCompleted) return;
        try {
          await controller.evaluateJavascript(source: libs);
          await controller.evaluateJavascript(source: host);
          final Object? ok = await controller.evaluateJavascript(
            source: 'typeof globalThis.__fushiLnReader === "object"',
          );
          if (ok != true) {
            throw const LnReaderPluginException(
              'LNReader host failed to initialise',
            );
          }
          loaded.complete(controller);
        } on Object catch (error, stack) {
          if (!loaded.isCompleted) loaded.completeError(error, stack);
        }
      },
      onWebContentProcessDidTerminate: (InAppWebViewController _) =>
          unawaited(_handleDeath()),
      onRenderProcessGone:
          (InAppWebViewController _, RenderProcessGoneDetail detail) =>
              unawaited(_handleDeath()),
    );
    _webView = webView;
    await webView.run();
    return loaded.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw const LnReaderPluginException(
        'LNReader host did not load in time',
      ),
    );
  }

  Future<void> _handleDeath() async {
    if (!_death.isCompleted) _death.complete();
    await _teardown();
  }

  Future<void> _teardown() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final HeadlessInAppWebView? webView = _webView;
    _webView = null;
    _ready = null;
    _plugins.hostGone();
    if (webView != null) {
      try {
        await webView.dispose();
      } on Object {
        // renderer 已死时 dispose 可能抛；这一代反正要丢。
      }
    }
  }

  Future<T> _track<T>(Future<T> Function() body) async {
    _idleTimer?.cancel();
    _inFlight++;
    try {
      return await body();
    } finally {
      _inFlight--;
      if (_inFlight == 0 && !_disposed) {
        _idleTimer = Timer(idleTimeout, () {
          if (_inFlight == 0) unawaited(_teardown());
        });
      }
    }
  }

  /// 调宿主 `__fushiLnReader[method](...args)`，结果经 JSON 过桥（各平台
  /// `callAsyncJavaScript` 返回值的解码形态不一致，统一成字符串最稳）。
  Future<Object?> _invoke(
    String method,
    List<Object?> args,
  ) => _track(() async {
    final InAppWebViewController controller = await _controller();
    final Completer<void> death = _death;
    final Future<CallAsyncJavaScriptResult?> call = controller
        .callAsyncJavaScript(
          functionBody:
              'const r = await globalThis.__fushiLnReader[method]'
              '.apply(null, args);'
              'return JSON.stringify(r === undefined ? null : r);',
          arguments: <String, dynamic>{'method': method, 'args': args},
        );
    final CallAsyncJavaScriptResult? result =
        await Future.any(<Future<CallAsyncJavaScriptResult?>>[
          call,
          death.future.then<CallAsyncJavaScriptResult?>(
            (_) => throw const LnReaderPluginException('LNReader host crashed'),
          ),
        ]).timeout(
          callTimeout,
          onTimeout: () =>
              throw LnReaderPluginException('LNReader call timed out: $method'),
        );
    if (result == null) {
      throw LnReaderPluginException('LNReader call failed: $method');
    }
    final String? error = result.error;
    if (error != null && error.isNotEmpty) {
      throw LnReaderPluginException(error);
    }
    final Object? value = result.value;
    if (value is String) return jsonDecode(value);
    return value;
  });

  @override
  Future<LnReaderPluginInfo> ensureLoaded(
    String pluginId,
    Future<LnReaderPluginSource> Function() source,
  ) async => (await _plugins.ensure(
    pluginId,
    source: source,
    load: (LnReaderPluginSource loaded) => _loadIntoHost(pluginId, loaded),
  ))!;

  Future<LnReaderPluginInfo> _loadIntoHost(
    String pluginId,
    LnReaderPluginSource loaded,
  ) async {
    final Object? raw = await _invoke('load', <Object?>[
      pluginId,
      loaded.code,
      loaded.storage,
      _plugins.generationOf(pluginId)!,
    ]);
    return LnReaderPluginInfo.fromJson(
      raw is Map ? raw : const <Object?, Object?>{},
    );
  }

  /// 调插件方法：这一代宿主里没有该插件（闲置销毁 / renderer 死亡后重建）就先
  /// 用记住的源码重新装载（审查 B2）。所有带 pluginId 的宿主方法都必须走这里。
  Future<Object?> _invokePlugin(
    String method,
    String pluginId,
    List<Object?> rest,
  ) async {
    await _plugins.ensure(
      pluginId,
      load: (LnReaderPluginSource loaded) => _loadIntoHost(pluginId, loaded),
    );
    return _invoke(method, <Object?>[pluginId, ...rest]);
  }

  @override
  Future<void> forget(String pluginId) async {
    _plugins.forget(pluginId);
    await _plugins.drain(pluginId);
    if (_ready == null) return;
    await _invoke('unload', <Object?>[pluginId]);
  }

  @override
  Future<List<LnReaderNovelItem>> popular(
    String pluginId, {
    required int page,
    required bool latest,
    Map<String, Object?>? filters,
  }) async => _items(
    await _invokePlugin('popular', pluginId, <Object?>[page, latest, filters]),
  );

  @override
  Future<List<LnReaderNovelItem>> search(
    String pluginId, {
    required String query,
    required int page,
  }) async =>
      _items(await _invokePlugin('search', pluginId, <Object?>[query, page]));

  @override
  Future<LnReaderNovel> novel(String pluginId, String path) async {
    final Object? raw = await _invokePlugin('novel', pluginId, <Object?>[path]);
    final LnReaderNovel novel = LnReaderNovel.fromJson(
      raw is Map ? raw : const <Object?, Object?>{},
    );
    final LnReaderPluginInfo? info = _plugins.infoOf(pluginId);
    if (novel.totalPages <= 1 || info == null || !info.hasParsePage) {
      return novel;
    }
    // 多页目录：parseNovel 只带首页（有的插件首页一章都不带），其余页逐页取。
    final List<List<LnReaderChapter>> pages = <List<LnReaderChapter>>[
      novel.chapters,
    ];
    for (
      int page = novel.chapters.isEmpty ? 1 : 2;
      page <= novel.totalPages;
      page++
    ) {
      final Object? chapters = await _invokePlugin('page', pluginId, <Object?>[
        path,
        page,
      ]);
      pages.add(<LnReaderChapter>[
        if (chapters is List)
          for (final Object? chapter in chapters)
            if (chapter is Map) LnReaderChapter.fromJson(chapter),
      ]);
    }
    return novel.withChapters(mergeLnReaderChapterPages(pages));
  }

  @override
  Future<String> chapter(String pluginId, String path) async =>
      (await _invokePlugin('chapter', pluginId, <Object?>[path]) ?? '')
          .toString();

  @override
  Future<String> resolveUrl(
    String pluginId,
    String path, {
    required bool isNovel,
  }) async =>
      (await _invokePlugin('resolveUrl', pluginId, <Object?>[path, isNovel]) ??
              '')
          .toString();

  @override
  Future<LnReaderXhtml> toXhtml(
    String html, {
    required String baseUrl,
    required String imagePrefix,
  }) async {
    final Object? raw = await _invoke('toXhtml', <Object?>[
      html,
      baseUrl,
      imagePrefix,
    ]);
    return LnReaderXhtml.fromJson(
      raw is Map ? raw : const <Object?, Object?>{},
    );
  }

  static List<LnReaderNovelItem> _items(Object? raw) => <LnReaderNovelItem>[
    if (raw is List)
      for (final Object? item in raw)
        if (item is Map) LnReaderNovelItem.fromJson(item),
  ];

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _teardown();
    _fetchBridge.close();
  }
}
