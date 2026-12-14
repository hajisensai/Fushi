import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart'
    show WindowsWebResourceContext, WindowsWebResourceRequest;
import 'package:fushi/src/web_adblock/web_adblock_capability.dart';
import 'package:fushi/src/web_adblock/web_content_rule_list.dart';
import 'package:fushi/src/webview/web_payload_limits.dart';
import 'package:fushi/src/webview/webview_resource_response.dart';
import 'package:fushi_core/fushi_core.dart' show mimeTypeForFilePath;
import 'package:fushi_web_core/fushi_web_core.dart';

/// WebView 接线读的拦截策略（app 侧是 `WebAdblockService`——Rust 胖核心的薄壳；测试可注入
/// 假实现）。
///
/// 总开关、白名单、引擎就绪与否全在实现方（Rust）判：接线只把请求原样交过去，**每次都现问**，
/// 引擎晚于 WebView 就绪、用户中途关开关、改白名单，已开着的页面下一次请求就生效
/// （contentBlockers 例外：它在 WebView 创建时固化）。
abstract interface class WebAdblockPolicy {
  /// 总开关开着且引擎已就绪（只在 contentBlockers 平台创建 WebView 时用）。
  bool get isActive;

  /// 逐请求判定。[pageUrl] 是顶层页面（白名单按它判）。
  AdblockDecision check(
    String url, {
    String? sourceUrl,
    Uri? pageUrl,
    AdblockRequestType type = AdblockRequestType.other,
  });

  /// 页面 cosmetic 载荷（JSON 文本，原样交给页内 JS）；未激活 / 白名单为 null。
  String? cosmeticPayload(String href, {Uri? pageUrl});

  /// 通用 hide 选择器载荷（JSON 数组文本，原样交给页内 JS）；[classes] / [ids] 是页内 JS
  /// 收集的换行分隔原文。未激活 / 白名单为 null。
  String? genericPayload(
    String href, {
    Uri? pageUrl,
    required String classes,
    required String ids,
  });

  /// 给不能逐请求拦截的平台（iOS / macOS）的共享 WebKit 规则表 identifier（原生已启用、
  /// 按规则内容寻址，见 `web_content_rule_list.dart`）；没有就 null。
  String? get contentRuleListIdentifier;
}

/// 建 WebView 前的拦截引擎暖机（app 侧是 `WebAdblockService`）。
///
/// 与 [WebAdblockPolicy] 分开：网页播放器宿主（`web_video_session.dart` 的
/// `warmWebVideoAdblock`）只需要这两步，不该为此 import 读 AppModel 的服务实现——那条边
/// 曾把网页视频会话 / 选轨拖进 lib/ 最大 import 环（`test/build/import_cycle_guard_test.dart`）。
abstract interface class WebAdblockWarmup {
  /// 按需同步一次（先暖机、不等网络，再由核心判断要不要联网刷新）。
  Future<void> ensureLoaded();

  /// 不联网，把磁盘缓存对应的引擎装进内存；暖过之后再调立即完成。
  Future<void> ensureEngineWarm();
}

/// 页面被拦截的子资源的应答。
final WebResourceResponse _blockedResponse = webViewEmptyResponse(
  contentType: 'text/plain',
  contentEncoding: 'utf-8',
  statusCode: 403,
  reasonPhrase: 'Blocked by Fushi',
);

/// documentStart 注入的 cosmetic 引导脚本：向 Dart 取本页的隐藏选择器 / scriptlet，
/// 再用 MutationObserver 收集页面上出现的 class / id，分批（换行拼接）取通用（generic）隐藏
/// 选择器。两个 handler 回的都是 Rust 直接产出的 JSON 文本，这里 `JSON.parse`——Dart 侧不解码、
/// 不重组。
/// 选择器逐条 `insertRule`：一条非法选择器只丢它自己，不连坐整张样式表。
const String kWebAdblockCosmeticScript = r'''
(function () {
  if (window.__fushiAdblockInstalled) return;
  window.__fushiAdblockInstalled = true;
  var STYLE_ID = 'fushi-adblock-style';
  var seen = Object.create(null);
  var href = location.href;
  function root() { return document.head || document.documentElement; }
  function appendCss(selectors) {
    if (!selectors || !selectors.length) return;
    var style = document.getElementById(STYLE_ID);
    if (!style) {
      var r = root();
      if (!r) return;
      style = document.createElement('style');
      style.id = STYLE_ID;
      r.appendChild(style);
    }
    for (var i = 0; i < selectors.length; i++) {
      var s = selectors[i];
      if (typeof s !== 'string' || !s || seen[s]) continue;
      seen[s] = 1;
      var rule = s + '{display:none!important}';
      var sheet = style.sheet;
      if (sheet) {
        try { sheet.insertRule(rule, sheet.cssRules.length); } catch (e) {}
      } else {
        style.appendChild(document.createTextNode(rule + '\n'));
      }
    }
  }
  function call(name, arg) {
    var b = window.flutter_inappwebview;
    if (b && b.callHandler) return b.callHandler(name, arg);
    return new Promise(function (resolve) {
      window.addEventListener('flutterInAppWebViewPlatformReady', function () {
        resolve(window.flutter_inappwebview.callHandler(name, arg));
      }, { once: true });
    });
  }
  function startGeneric() {
    var seenClass = Object.create(null);
    var seenId = Object.create(null);
    var classes = [];
    var ids = [];
    var timer = 0;
    function collect(el) {
      if (!el || el.nodeType !== 1) return;
      var id = el.id;
      if (id && typeof id === 'string' && !seenId[id]) { seenId[id] = 1; ids.push(id); }
      var cl = el.classList;
      if (!cl) return;
      for (var i = 0; i < cl.length; i++) {
        var c = cl[i];
        if (!seenClass[c]) { seenClass[c] = 1; classes.push(c); }
      }
    }
    function scan(node) {
      collect(node);
      if (node && node.querySelectorAll) {
        var all = node.querySelectorAll('[id],[class]');
        for (var i = 0; i < all.length; i++) collect(all[i]);
      }
    }
    function flush() {
      timer = 0;
      if (!classes.length && !ids.length) return;
      var payload = {
        href: href,
        classes: classes.splice(0).join('\n'),
        ids: ids.splice(0).join('\n')
      };
      call('fushiAdblockGeneric', payload).then(function (raw) {
        if (raw) appendCss(JSON.parse(raw));
      }, function () {});
    }
    function schedule() { if (!timer) timer = setTimeout(flush, 120); }
    function start() {
      var de = document.documentElement;
      if (!de) return;
      scan(de);
      schedule();
      new MutationObserver(function (muts) {
        for (var i = 0; i < muts.length; i++) {
          var m = muts[i];
          if (m.type === 'attributes') { collect(m.target); continue; }
          for (var j = 0; j < m.addedNodes.length; j++) scan(m.addedNodes[j]);
        }
        schedule();
      }).observe(de, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'id'] });
    }
    if (document.documentElement) start();
    else document.addEventListener('readystatechange', start, { once: true });
  }
  call('fushiAdblockCosmetic', href).then(function (raw) {
    if (!raw) return;
    var r = JSON.parse(raw);
    appendCss(r.hideSelectors);
    if (r.injectedScript) {
      try {
        var sc = document.createElement('script');
        sc.textContent = r.injectedScript;
        root().appendChild(sc);
        sc.remove();
      } catch (e) {}
    }
    if (!r.generichide) startGeneric();
  }, function () {});
})();
''';

/// JS → Dart 的 handler 名（与 [kWebAdblockCosmeticScript] 一致）。
const String kWebAdblockCosmeticHandler = 'fushiAdblockCosmetic';
const String kWebAdblockGenericHandler = 'fushiAdblockGeneric';

/// UserScript 分组名：调用方要整体移除时用 `removeUserScriptsByGroupName`。
const String kWebAdblockUserScriptGroup = 'fushi_adblock';

/// 原始 `shouldInterceptRequest` 回调签名（与 InAppWebView 的参数同型）。
typedef WebAdblockInterceptCallback =
    Future<WebResourceResponse?> Function(
      InAppWebViewController controller,
      WebResourceRequest request,
    );

/// [applyAdblockTo] 的产物：调用方把各字段原样接到自己的 `InAppWebView` 上。
///
/// ```dart
/// final WebAdblockWiring adblock = applyAdblockTo(
///   mySettings, // 本页自己的 InAppWebViewSettings（javaScriptEnabled 等）
///   policy: ref.read(webAdblockServiceProvider),
///   shouldInterceptRequest: myExistingInterceptor, // 可选：本页已有的拦截器先跑
/// );
/// InAppWebView(
///   initialSettings: adblock.settings,
///   initialUserScripts: UnmodifiableListView(<UserScript>[...mine, ...adblock.userScripts]),
///   shouldInterceptRequest: adblock.shouldInterceptRequest,
///   onWebViewCreated: (c) { adblock.onWebViewCreated(c); ... },
///   onLoadStart: (c, url) { adblock.onLoadStart(url); ... },
/// );
/// ```
class WebAdblockWiring {
  WebAdblockWiring._({
    required this.mode,
    required this.settings,
    required this.userScripts,
    required WebAdblockPolicy policy,
    required WebAdblockInterceptCallback? existing,
  }) : _policy = policy,
       _existing = existing;

  /// 本平台用的网络层拦截方式。
  final WebAdblockNetworkMode mode;

  /// 已按 [mode] 改好的设置副本（原对象不动）。
  final InAppWebViewSettings settings;

  /// cosmetic 引导脚本（documentStart，含 iframe）。
  final List<UserScript> userScripts;

  final WebAdblockPolicy _policy;
  final WebAdblockInterceptCallback? _existing;
  Uri? _pageUrl;
  int _blockedCount = 0;

  /// 本 WebView 累计拦下的请求数（给 UI 角标 / 调试用）。
  int get blockedCount => _blockedCount;

  /// 当前顶层页面 URL（[onLoadStart] / [onUpdateVisitedHistory] 维护）。
  Uri? get pageUrl => _pageUrl;

  /// 接到 `InAppWebView.shouldInterceptRequest`。逐请求平台上：先跑调用方原有的拦截器
  /// （返回非 null 就用它的，例如本仓 `fushi.local` 虚拟域名），再过 adblock 引擎；
  /// 其它平台上只转发原有拦截器（为 null 时整个回调也是 null，不打开逐请求开关）。
  WebAdblockInterceptCallback? get shouldInterceptRequest {
    if (mode != WebAdblockNetworkMode.perRequest) return _existing;
    return _intercept;
  }

  Future<WebResourceResponse?> _intercept(
    InAppWebViewController controller,
    WebResourceRequest request,
  ) async {
    final WebAdblockInterceptCallback? existing = _existing;
    if (existing != null) {
      final WebResourceResponse? own = await existing(controller, request);
      if (own != null) return own;
    }
    return interceptForAdblock(request);
  }

  /// 纯判定部分（不依赖 controller，便于测试）：该拦返回空应答，否则 null。
  /// 开关 / 白名单 / 引擎就绪由策略（Rust）判；这里只滤掉不该问的请求。
  WebResourceResponse? interceptForAdblock(WebResourceRequest request) {
    // 顶层导航不拦：拦了只会得到一张白页，ABP 语义里 document 也默认放行。
    if (request.isForMainFrame ?? false) return null;
    final String url = request.url.toString();
    // data: / blob: / 本地虚拟域名这类请求不过 FFI（漫画站的 data: 图片可能有几百 KB）。
    if (!url.startsWith('http://') &&
        !url.startsWith('https://') &&
        !url.startsWith('ws://') &&
        !url.startsWith('wss://')) {
      return null;
    }
    final AdblockDecision decision = _policy.check(
      url,
      sourceUrl: _sourceUrlFor(request),
      pageUrl: _pageUrl,
      type: inferAdblockRequestType(request),
    );
    if (!decision.shouldBlock) return null;
    _blockedCount++;
    return _blockedResponse;
  }

  String? _sourceUrlFor(WebResourceRequest request) {
    final Map<String, String>? headers = request.headers;
    if (headers != null) {
      for (final MapEntry<String, String> e in headers.entries) {
        if (e.key.toLowerCase() == 'referer' && e.value.isNotEmpty) {
          return e.value;
        }
      }
    }
    return _pageUrl?.toString();
  }

  /// 接到 `onWebViewCreated`：注册 cosmetic 两个 JS handler。
  void onWebViewCreated(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: kWebAdblockCosmeticHandler,
      callback: limitWebPayload(
        kWebAdblockCosmeticHandler,
        kWebPayloadSmallMaxChars,
        (List<dynamic> args) => cosmeticFor(args.isEmpty ? null : args.first),
      ),
    );
    controller.addJavaScriptHandler(
      handlerName: kWebAdblockGenericHandler,
      callback: limitWebPayload(
        kWebAdblockGenericHandler,
        kWebPayloadMediumMaxChars,
        (List<dynamic> args) =>
            genericSelectorsFor(args.isEmpty ? null : args.first),
      ),
    );
  }

  /// 接到 `onLoadStart`：记下顶层页面 URL（第三方判定的兜底来源 + 白名单判定）。
  void onLoadStart(WebUri? url) {
    if (url != null) _pageUrl = Uri.tryParse(url.toString());
  }

  /// 接到 `onUpdateVisitedHistory`（SPA 改 URL 不触发 onLoadStart）。
  void onUpdateVisitedHistory(WebUri? url) => onLoadStart(url);

  /// `fushiAdblockCosmetic` handler 的实现：`href` → Rust 产出的 JSON 文本
  /// （`{hideSelectors, injectedScript, generichide}`），原样回给 JS；未激活 / 白名单返回
  /// null（JS 侧什么也不做）。
  String? cosmeticFor(Object? hrefArg) {
    if (hrefArg is! String || hrefArg.isEmpty) return null;
    return _policy.cosmeticPayload(hrefArg, pageUrl: _pageUrl);
  }

  /// `fushiAdblockGeneric` handler 的实现：`{href, classes, ids}`（classes / ids 是 JS 侧
  /// 换行拼好的整批原文）→ Rust 产出的选择器 JSON 数组文本；没有就 null。
  String? genericSelectorsFor(Object? payload) {
    if (payload is! Map) return null;
    final Object? href = payload['href'];
    final Object? classes = payload['classes'];
    final Object? ids = payload['ids'];
    if (href is! String || href.isEmpty) return null;
    return _policy.genericPayload(
      href,
      pageUrl: _pageUrl,
      classes: classes is String ? classes : '',
      ids: ids is String ? ids : '',
    );
  }
}

/// 把 adblock 拦截接到一份 [settings] 上（返回副本，不改原对象）。
///
/// - 逐请求平台（Android / Windows）：打开 `useShouldInterceptRequest`，请求走引擎判定；
/// - contentBlockers 平台（iOS / macOS）：`contentBlockers` 只放**一条引用**
///   [contentRuleListReference]，指向 [WebAdblockPolicy.contentRuleListIdentifier] 那份
///   进程级共享、已编译的 WebKit 规则表（BUG-4013：不再每个 WebView 传 / 编 5 万条规则）。
///   **WebView 创建时固化**：引擎晚到时这类平台要等下次创建 WebView 才有网络层拦截；
/// - Linux 网络层不拦（见 `webAdblockNetworkModeFor` 的说明），只做 cosmetic；
/// - 五端都加 cosmetic 引导 UserScript（记得把 [WebAdblockWiring.onWebViewCreated] 接上，
///   否则脚本拿不到选择器）。
///
/// 总开关关着时照样返回一份可用的 wiring（回调现读策略，用户中途打开即生效），只是
/// 不改设置、不加 contentBlockers。[mode] 只给测试覆盖平台判定。
WebAdblockWiring applyAdblockTo(
  InAppWebViewSettings settings, {
  required WebAdblockPolicy policy,
  WebAdblockInterceptCallback? shouldInterceptRequest,
  WebAdblockNetworkMode? mode,
}) {
  final WebAdblockNetworkMode resolved = mode ?? currentWebAdblockNetworkMode;
  final InAppWebViewSettings out = settings.copy();
  switch (resolved) {
    case WebAdblockNetworkMode.perRequest:
      out.useShouldInterceptRequest = true;
    case WebAdblockNetworkMode.contentBlockers:
      final String? ruleList = policy.contentRuleListIdentifier;
      if (policy.isActive && ruleList != null) {
        // 原生只认「恰好一条引用」：contentBlockers 归 adblock 接线独占。
        assert(
          out.contentBlockers?.isEmpty ?? true,
          'contentBlockers is owned by applyAdblockTo on content-blocker platforms',
        );
        out.contentBlockers = <ContentBlocker>[
          contentRuleListReference(ruleList),
        ];
      }
    case WebAdblockNetworkMode.cosmeticOnly:
      break;
  }
  return WebAdblockWiring._(
    mode: resolved,
    settings: out,
    userScripts: <UserScript>[
      UserScript(
        groupName: kWebAdblockUserScriptGroup,
        source: kWebAdblockCosmeticScript,
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        forMainFrameOnly: false,
      ),
    ],
    policy: policy,
    existing: shouldInterceptRequest,
  );
}

/// 从请求推断 adblock 资源类型：平台给了真实资源类型就用它（Windows：WebView2 的
/// `ResourceContext`，BUG-6139），否则依次看 `Sec-Fetch-Dest`、`Accept`、扩展名。推断不出
/// 就是 `other`（`$script` 之类带类型的规则不命中，不带类型的照常命中——宁可少拦，不误拦）。
AdblockRequestType inferAdblockRequestType(WebResourceRequest request) {
  if (request.isForMainFrame ?? false) return AdblockRequestType.document;
  if (request is WindowsWebResourceRequest) {
    final AdblockRequestType? reported = _adblockRequestTypeOfWebView2Context(
      request.resourceContext,
    );
    if (reported != null) return reported;
  }
  String? dest;
  String? accept;
  final Map<String, String>? headers = request.headers;
  if (headers != null) {
    for (final MapEntry<String, String> e in headers.entries) {
      final String k = e.key.toLowerCase();
      if (k == 'sec-fetch-dest') dest = e.value.toLowerCase();
      if (k == 'accept') accept = e.value.toLowerCase();
    }
  }
  switch (dest) {
    case 'script':
    case 'worker':
    case 'sharedworker':
    case 'serviceworker':
      return AdblockRequestType.script;
    case 'style':
      return AdblockRequestType.stylesheet;
    case 'image':
      return AdblockRequestType.image;
    case 'font':
      return AdblockRequestType.font;
    case 'iframe':
    case 'frame':
    case 'embed':
    case 'object':
      return AdblockRequestType.subdocument;
    case 'audio':
    case 'video':
    case 'track':
      return AdblockRequestType.media;
    case 'empty':
      return AdblockRequestType.xmlhttprequest;
  }
  if (accept != null) {
    if (accept.startsWith('text/css')) return AdblockRequestType.stylesheet;
    if (accept.startsWith('image/')) return AdblockRequestType.image;
    if (accept.startsWith('text/html')) return AdblockRequestType.subdocument;
  }
  // 扩展名 → MIME 只查 fushi_core 的单一映射表，这里只按 MIME 归类。
  final AdblockRequestType? byMime = _adblockRequestTypeOfMime(
    mimeTypeForFilePath(request.url.path, fallback: ''),
  );
  if (byMime != null) return byMime;
  final String scheme = request.url.scheme;
  if (scheme == 'ws' || scheme == 'wss') return AdblockRequestType.websocket;
  return AdblockRequestType.other;
}

/// WebView2 报的资源类型 → adblock 类型；没报或报 `other` / `manifest` 这类 adblock
/// 无对应项的返回 null，交给请求头 / 扩展名推断。`document` 走到这里一定不是主框架
/// （主框架在上面已判），即 iframe 文档。
AdblockRequestType? _adblockRequestTypeOfWebView2Context(
  WindowsWebResourceContext? context,
) {
  switch (context) {
    case WindowsWebResourceContext.document:
      return AdblockRequestType.subdocument;
    case WindowsWebResourceContext.stylesheet:
      return AdblockRequestType.stylesheet;
    case WindowsWebResourceContext.image:
      return AdblockRequestType.image;
    case WindowsWebResourceContext.media:
    case WindowsWebResourceContext.textTrack:
      return AdblockRequestType.media;
    case WindowsWebResourceContext.font:
      return AdblockRequestType.font;
    case WindowsWebResourceContext.script:
      return AdblockRequestType.script;
    case WindowsWebResourceContext.xmlHttpRequest:
    case WindowsWebResourceContext.fetch:
    case WindowsWebResourceContext.eventSource:
      return AdblockRequestType.xmlhttprequest;
    case WindowsWebResourceContext.websocket:
      return AdblockRequestType.websocket;
    case WindowsWebResourceContext.ping:
      return AdblockRequestType.ping;
    case WindowsWebResourceContext.cspViolationReport:
    case WindowsWebResourceContext.manifest:
    case WindowsWebResourceContext.signedExchange:
    case WindowsWebResourceContext.other:
    case null:
      return null;
  }
}

/// 按 MIME 归类请求（扩展名推断的兜底一级）；归不了类返回 null。
AdblockRequestType? _adblockRequestTypeOfMime(String mime) {
  if (mime.isEmpty) return null;
  if (mime == 'application/javascript' || mime == 'text/javascript') {
    return AdblockRequestType.script;
  }
  if (mime == 'text/css') return AdblockRequestType.stylesheet;
  if (mime.startsWith('image/')) return AdblockRequestType.image;
  if (mime.startsWith('font/') || mime == 'application/vnd.ms-fontobject') {
    return AdblockRequestType.font;
  }
  if (mime.startsWith('audio/') ||
      mime.startsWith('video/') ||
      mime == 'application/vnd.apple.mpegurl') {
    return AdblockRequestType.media;
  }
  return null;
}
