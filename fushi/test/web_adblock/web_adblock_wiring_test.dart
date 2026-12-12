// applyAdblockTo 接线 helper 的测试。判定本身在 Rust（见 web_adblock_service_test 与 Rust 单测）；
// 这里用记录调用的假策略钉接线自己的职责：平台模式、哪些请求交给策略（顶层导航 / 非 http 不交）、
// 来源与类型怎么推断、页面原有拦截器先跑、cosmetic 两个 JS handler 把 Rust 的 JSON 原样回给 JS、
// contentBlockers 平台只放一条指向共享规则表的引用（BUG-4013）。
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart'
    show WindowsWebResourceContext, WindowsWebResourceRequest;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/web_adblock/web_adblock_capability.dart';
import 'package:fushi/src/web_adblock/web_adblock_wiring.dart';
import 'package:fushi/src/web_adblock/web_content_rule_list.dart';
import 'package:fushi_web_core/fushi_web_core.dart';

class _FakePolicy implements WebAdblockPolicy {
  _FakePolicy({this.active = true, this.ruleList});

  bool active;
  final String? ruleList;
  final List<({String url, String? source, Uri? page, AdblockRequestType type})>
  checks =
      <({String url, String? source, Uri? page, AdblockRequestType type})>[];
  final List<({String href, Uri? page, String classes, String ids})> generic =
      <({String href, Uri? page, String classes, String ids})>[];

  @override
  bool get isActive => active;

  @override
  AdblockDecision check(
    String url, {
    String? sourceUrl,
    Uri? pageUrl,
    AdblockRequestType type = AdblockRequestType.other,
  }) {
    checks.add((url: url, source: sourceUrl, page: pageUrl, type: type));
    return url.contains('ads.') ? AdblockDecision.block : AdblockDecision.allow;
  }

  @override
  String? cosmeticPayload(String href, {Uri? pageUrl}) =>
      '{"hideSelectors":[".site-ad"],"injectedScript":"","generichide":false}';

  @override
  String? genericPayload(
    String href, {
    Uri? pageUrl,
    required String classes,
    required String ids,
  }) {
    generic.add((href: href, page: pageUrl, classes: classes, ids: ids));
    return '[".banner"]';
  }

  @override
  String? get contentRuleListIdentifier => ruleList;
}

WebResourceRequest _req(
  String url, {
  bool mainFrame = false,
  Map<String, String>? headers,
}) => WebResourceRequest(
  url: WebUri(url),
  isForMainFrame: mainFrame,
  headers: headers,
);

void main() {
  test('platform capability table', () {
    expect(
      webAdblockNetworkModeFor(TargetPlatform.android),
      WebAdblockNetworkMode.perRequest,
    );
    expect(
      webAdblockNetworkModeFor(TargetPlatform.windows),
      WebAdblockNetworkMode.perRequest,
    );
    expect(
      webAdblockNetworkModeFor(TargetPlatform.linux),
      WebAdblockNetworkMode.cosmeticOnly,
    );
    for (final TargetPlatform p in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    ]) {
      expect(
        webAdblockNetworkModeFor(p),
        WebAdblockNetworkMode.contentBlockers,
      );
    }
  });

  group('per-request platforms', () {
    test('turns on useShouldInterceptRequest, adds cosmetic user script', () {
      final InAppWebViewSettings original = InAppWebViewSettings();
      final WebAdblockWiring w = applyAdblockTo(
        original,
        policy: _FakePolicy(),
        mode: WebAdblockNetworkMode.perRequest,
      );
      expect(w.settings.useShouldInterceptRequest, isTrue);
      expect(original.useShouldInterceptRequest, isNot(isTrue));
      expect(w.shouldInterceptRequest, isNotNull);
      expect(w.userScripts.single.groupName, kWebAdblockUserScriptGroup);
      expect(
        w.userScripts.single.injectionTime,
        UserScriptInjectionTime.AT_DOCUMENT_START,
      );
      expect(w.userScripts.single.forMainFrameOnly, isFalse);
    });

    test('blocks ad subresource with page as source, allows others', () {
      final _FakePolicy policy = _FakePolicy();
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: policy,
        mode: WebAdblockNetworkMode.perRequest,
      )..onLoadStart(WebUri('https://news.test/article'));

      final WebResourceResponse? blocked = w.interceptForAdblock(
        _req(
          'https://ads.example.com/x.js',
          headers: <String, String>{'Sec-Fetch-Dest': 'script'},
        ),
      );
      expect(blocked, isNotNull);
      expect(blocked!.statusCode, 403);
      expect(policy.checks.last.source, 'https://news.test/article');
      expect(policy.checks.last.page, Uri.parse('https://news.test/article'));
      expect(policy.checks.last.type, AdblockRequestType.script);

      expect(w.interceptForAdblock(_req('https://cdn.test/app.js')), isNull);
      expect(w.blockedCount, 1);
    });

    test('top-level navigation and non-http schemes are never checked', () {
      final _FakePolicy policy = _FakePolicy();
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: policy,
        mode: WebAdblockNetworkMode.perRequest,
      );
      expect(
        w.interceptForAdblock(
          _req('https://ads.example.com/', mainFrame: true),
        ),
        isNull,
      );
      expect(
        w.interceptForAdblock(_req('http://fushi.local/ads.example.com/a.css')),
        isNotNull, // http 照常判定（fushi.local 由页面原有拦截器先接走，见下一条）
      );
      expect(w.interceptForAdblock(_req('data:text/plain,ads.')), isNull);
      expect(policy.checks.where((c) => c.url.startsWith('data:')), isEmpty);
    });

    test('page interceptor runs first; adblock only sees the rest', () async {
      final List<String> seenByPage = <String>[];
      final WebResourceResponse own = WebResourceResponse(
        contentType: 'text/css',
        data: Uint8List(0),
      );
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: _FakePolicy(),
        mode: WebAdblockNetworkMode.perRequest,
        shouldInterceptRequest: (_, WebResourceRequest r) async {
          seenByPage.add(r.url.toString());
          return r.url.host == 'fushi.local' ? own : null;
        },
      );
      // 原有拦截器的结果原样返回；controller 在本测试路径里不会被用到。
      Future<WebResourceResponse?> call(WebResourceRequest r) =>
          w.shouldInterceptRequest!(_NoController.instance, r);
      expect(await call(_req('http://fushi.local/ads.css')), same(own));
      expect(await call(_req('https://ads.example.com/a.js')), isNotNull);
      expect(await call(_req('https://ok.test/a.js')), isNull);
      expect(seenByPage, hasLength(3));
    });

    test('every request asks the policy with the current top-level page', () {
      final _FakePolicy policy = _FakePolicy(active: false);
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: policy,
        mode: WebAdblockNetworkMode.perRequest,
      )..onLoadStart(WebUri('https://shop.example.org/'));
      // 开关 / 白名单 / 引擎就绪由策略（Rust）判，接线不预先短路。
      expect(
        w.interceptForAdblock(_req('https://ads.example.com/a')),
        isNotNull,
      );
      expect(policy.checks.last.page, Uri.parse('https://shop.example.org/'));
      w.onUpdateVisitedHistory(WebUri('https://elsewhere.test/'));
      w.interceptForAdblock(
        _req(
          'https://cdn.test/a',
          headers: <String, String>{'Referer': 'https://frame.test/'},
        ),
      );
      expect(policy.checks.last.page, Uri.parse('https://elsewhere.test/'));
      expect(policy.checks.last.source, 'https://frame.test/');
    });
  });

  group('content-blocker platforms', () {
    // 插件的 ContentBlockerActionType 按 defaultTargetPlatform 生成原生值（静态 final，
    // 首次访问时固化）：按真实取用这条路径的平台（iOS）跑。
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    const String ruleList = 'fushi-adblock-0123abcd';

    test('carries exactly one reference to the shared rule list', () {
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: _FakePolicy(ruleList: ruleList),
        mode: WebAdblockNetworkMode.contentBlockers,
      );
      expect(w.settings.useShouldInterceptRequest, isNot(isTrue));
      expect(w.shouldInterceptRequest, isNull);
      final List<ContentBlocker> cbs = w.settings.contentBlockers!;
      expect(cbs, hasLength(1), reason: '不再逐条下发规则（BUG-4013）');
      expect(
        cbs.single.trigger.urlFilter,
        '$kContentRuleListReferencePrefix$ruleList',
      );
      expect(contentRuleListReferencedIdentifier(cbs), ruleList);
      // 原生按 toMap 后的 trigger.url-filter 识别引用。
      final Map<String, Map<String, dynamic>> wire = cbs.single.toMap();
      expect(
        wire['trigger']!['url-filter'],
        '$kContentRuleListReferencePrefix$ruleList',
      );
    });

    test('reference survives settings.copy() (setSettings re-sends it)', () {
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: _FakePolicy(ruleList: ruleList),
        mode: WebAdblockNetworkMode.contentBlockers,
      );
      expect(
        contentRuleListReferencedIdentifier(w.settings.copy().contentBlockers),
        ruleList,
      );
    });

    test('inactive policy or no rule list adds no content blockers', () {
      for (final _FakePolicy p in <_FakePolicy>[
        _FakePolicy(active: false, ruleList: ruleList),
        _FakePolicy(),
      ]) {
        final WebAdblockWiring w = applyAdblockTo(
          InAppWebViewSettings(),
          policy: p,
          mode: WebAdblockNetworkMode.contentBlockers,
        );
        expect(w.settings.contentBlockers ?? const <ContentBlocker>[], isEmpty);
      }
    });
  });

  group('cosmetic handlers', () {
    test('hand the Rust JSON text straight back to the page', () {
      final _FakePolicy policy = _FakePolicy();
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: policy,
        mode: WebAdblockNetworkMode.cosmeticOnly,
      )..onLoadStart(WebUri('https://site.test/'));
      expect(w.cosmeticFor('https://site.test/'), contains('.site-ad'));
      expect(
        w.genericSelectorsFor(<String, Object?>{
          'href': 'https://frame.test/',
          'classes': 'banner\nkeep-me',
          'ids': '',
        }),
        '[".banner"]',
      );
      expect(policy.generic.single.classes, 'banner\nkeep-me');
      expect(policy.generic.single.page, Uri.parse('https://site.test/'));
      expect(w.cosmeticFor(42), isNull);
      expect(w.genericSelectorsFor('bad'), isNull);
      expect(
        kWebAdblockCosmeticScript,
        allOf(
          contains(kWebAdblockCosmeticHandler),
          contains(kWebAdblockGenericHandler),
          contains('JSON.parse'),
          contains(".join('\\n')"),
        ),
      );
    });
  });

  group('Windows (WebView2) requests, BUG-6139', () {
    // The decoded native map, as WindowsInAppWebViewController builds it: real
    // isForMainFrame + WebView2 ResourceContext, no Sec-Fetch-Dest / Accept.
    WindowsWebResourceRequest winReq(
      String url,
      WindowsWebResourceContext context, {
      bool mainFrame = false,
    }) => WindowsWebResourceRequest.fromMap(<String, dynamic>{
      'url': url,
      'method': 'GET',
      'isForMainFrame': mainFrame,
      'resourceContext': context.wireName,
    })!;

    test('sub-resources reach the engine with the WebView2 type', () {
      final _FakePolicy policy = _FakePolicy();
      final WebAdblockWiring w = applyAdblockTo(
        InAppWebViewSettings(),
        policy: policy,
        mode: WebAdblockNetworkMode.perRequest,
      )..onLoadStart(WebUri('https://news.test/article'));

      final WebResourceResponse? blocked = w.interceptForAdblock(
        winReq(
          'https://ads.example.com/tracker',
          WindowsWebResourceContext.script,
        ),
      );
      expect(blocked, isNotNull);
      expect(policy.checks.single.type, AdblockRequestType.script);

      // An ad iframe's document is not the main frame: it is checked as a
      // subdocument instead of being let through as a top-level navigation.
      expect(
        w.interceptForAdblock(
          winReq(
            'https://ads.example.com/frame',
            WindowsWebResourceContext.document,
          ),
        ),
        isNotNull,
      );
      expect(policy.checks.last.type, AdblockRequestType.subdocument);

      // The main frame's document is still never checked.
      expect(
        w.interceptForAdblock(
          winReq(
            'https://ads.example.com/landing',
            WindowsWebResourceContext.document,
            mainFrame: true,
          ),
        ),
        isNull,
      );
      expect(policy.checks, hasLength(2));
    });

    test('WebView2 context maps to the adblock type', () {
      final Map<WindowsWebResourceContext, AdblockRequestType> expected =
          <WindowsWebResourceContext, AdblockRequestType>{
            WindowsWebResourceContext.document: AdblockRequestType.subdocument,
            WindowsWebResourceContext.stylesheet: AdblockRequestType.stylesheet,
            WindowsWebResourceContext.image: AdblockRequestType.image,
            WindowsWebResourceContext.media: AdblockRequestType.media,
            WindowsWebResourceContext.textTrack: AdblockRequestType.media,
            WindowsWebResourceContext.font: AdblockRequestType.font,
            WindowsWebResourceContext.script: AdblockRequestType.script,
            WindowsWebResourceContext.xmlHttpRequest:
                AdblockRequestType.xmlhttprequest,
            WindowsWebResourceContext.fetch: AdblockRequestType.xmlhttprequest,
            WindowsWebResourceContext.eventSource:
                AdblockRequestType.xmlhttprequest,
            WindowsWebResourceContext.websocket: AdblockRequestType.websocket,
            WindowsWebResourceContext.ping: AdblockRequestType.ping,
          };
      for (final MapEntry<WindowsWebResourceContext, AdblockRequestType> e
          in expected.entries) {
        // No extension, no headers: only the context can give the type.
        expect(
          inferAdblockRequestType(winReq('https://a.test/x', e.key)),
          e.value,
          reason: '${e.key}',
        );
      }
      // Contexts adblock has no type for fall back to header / extension inference.
      expect(
        inferAdblockRequestType(
          winReq('https://a.test/x.css', WindowsWebResourceContext.other),
        ),
        AdblockRequestType.stylesheet,
      );
      expect(
        inferAdblockRequestType(
          winReq('https://a.test/app', WindowsWebResourceContext.manifest),
        ),
        AdblockRequestType.other,
      );
      expect(
        inferAdblockRequestType(
          winReq(
            'https://a.test/',
            WindowsWebResourceContext.document,
            mainFrame: true,
          ),
        ),
        AdblockRequestType.document,
      );
    });
  });

  test('request type inference', () {
    expect(
      inferAdblockRequestType(_req('https://a.test/', mainFrame: true)),
      AdblockRequestType.document,
    );
    expect(
      inferAdblockRequestType(
        _req(
          'https://a.test/x',
          headers: <String, String>{'sec-fetch-dest': 'iframe'},
        ),
      ),
      AdblockRequestType.subdocument,
    );
    expect(
      inferAdblockRequestType(
        _req(
          'https://a.test/x',
          headers: <String, String>{'Accept': 'image/webp,*/*'},
        ),
      ),
      AdblockRequestType.image,
    );
    expect(
      inferAdblockRequestType(_req('https://a.test/x.css?v=1')),
      AdblockRequestType.stylesheet,
    );
    expect(
      inferAdblockRequestType(_req('https://a.test/x.woff2')),
      AdblockRequestType.font,
    );
    expect(
      inferAdblockRequestType(_req('https://a.test/api')),
      AdblockRequestType.other,
    );
  });
}

/// shouldInterceptRequest 的 controller 形参在接线里只透传给页面原有拦截器，本测试
/// 的拦截器不读它；用一个不可调用的占位实现满足类型。
class _NoController implements InAppWebViewController {
  _NoController._();
  static final _NoController instance = _NoController._();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('controller is not used in this test');
}
