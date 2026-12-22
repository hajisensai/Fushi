import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/manga/cookie/manga_web_view_environment.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';

/// 当前主文档已加载完、且不是 Cloudflare 的挑战页时得 `'passed'`。挑战页由内联脚本定义
/// `_cf_chl_opt`，正文没有（真站实测）；加载失败由 [CloudflareChallengePage] 另行排除。
/// 回字符串不回布尔：各平台 WebView 对布尔返回值的编码不一致。
const String kCloudflarePassedScript =
    "(location.protocol.indexOf('http')===0&&"
    "document.readyState==='complete'&&"
    "typeof window._cf_chl_opt==='undefined')?'passed':''";

/// 用浏览器**自己的 User-Agent** 加载被拦的页面，让用户/浏览器完成 Cloudflare
/// 验证；`cf_clearance` 一落到 WebView 的 cookie 存储就连同该 UA 整站导出到 [jar]
/// 并返回 true，之后带这条 cookie 的请求由各运行时改用这个 UA
/// （[MangaCookieJar.userAgentFor]）。
///
/// 不能反过来让 WebView 冒充被拦请求的 UA（BUG-6371）：Linux 的 WPE / Apple 的
/// WKWebView 不是 Chromium，冒充 Chrome 时 Cloudflare 每轮都发一条新
/// `cf_clearance` 却一直不放行，拿到第一条就关页只会带回一条废 cookie。
///
/// 完成信号有两个，先到先算：
/// 1. 出现一个**值不同于 jar 里现存条目**的 `cf_clearance`。只查存在不行：WebView 的
///    共享 cookie 存储里可能还留着上一轮的陈旧 cookie（正是它失效才走到这一页），会
///    秒判成功、带着旧 cookie 重试然后再次被拦。开页前也先把那条旧的删掉。
/// 2. 站点对浏览器直接放行（[kCloudflarePassedScript]）：它不给浏览器出挑战，或浏览器
///    里那条放行仍有效，都不会再发新 cookie，只等 1 的话用户对着正文永远等不到关页。
class CloudflareChallengePage extends StatefulWidget {
  const CloudflareChallengePage({
    super.key,
    required this.challengeUrl,
    required this.jar,
    this.pollInterval = const Duration(seconds: 1),
    this.cookieReader,
    this.cookieRemover,
    this.userAgentReader,
    this.passedReader,
    this.webViewBuilder,
    this.environmentFactory,
  });

  final Uri challengeUrl;

  /// 解完后整站 cookie 写进这里。基类即可：桌面 Mihon 与 LNReader 小说源各有
  /// 自己的 jar，解题页对两边逐字相同，不再复制一页。
  final MangaCookieJar jar;

  final Duration pollInterval;

  /// 测试注入：默认读 [CookieManager]（iOS 上即 WKHTTPCookieStore）。
  final Future<List<Cookie>> Function(WebUri url)? cookieReader;

  /// 测试注入：默认从 [CookieManager] 删掉已被拒的旧 `cf_clearance`。
  final Future<void> Function(WebUri url, MangaCookie stale)? cookieRemover;

  /// 测试注入：默认读这张 WebView 的 `navigator.userAgent`。
  final Future<String?> Function()? userAgentReader;

  /// 测试注入：默认在这张 WebView 里跑 [kCloudflarePassedScript]。
  final Future<bool> Function()? passedReader;

  /// 测试注入：替掉真 [InAppWebView]（widget 测试环境没有平台视图）。
  final Widget Function(BuildContext context)? webViewBuilder;

  /// 测试注入：默认 [MangaWebViewEnvironment.obtain]。WebView 与 [CookieManager]
  /// 必须绑同一个环境，否则 Windows 上永远轮询不到 `cf_clearance`（BUG-2477）。
  final Future<WebViewEnvironment?> Function()? environmentFactory;

  @override
  State<CloudflareChallengePage> createState() =>
      _CloudflareChallengePageState();
}

class _CloudflareChallengePageState extends State<CloudflareChallengePage>
    with StateResourceScope<CloudflareChallengePage> {
  Timer? _poll;
  bool _checking = false;
  bool _done = false;

  /// renderer 死亡处置（救命动作 = 下面 [InAppWebView.onRenderProcessGone] 传了
  /// 非 null 回调：Java 侧 `InAppWebViewClientCompat.onRenderProcessGone` 据此
  /// `return true`，不再把整个 app 进程一起杀掉）。
  ///
  /// 这块表面没有需要抢救的用户数据——解题进度全在 WebView 自己的 cookie 存储里，
  /// 而 `sharedCookiesEnabled` 让它跨 renderer 代存活；重建后 [_check] 的轮询会
  /// 照常把新拿到的 `cf_clearance` 判出来。所以只要重建 + 让轮询继续跑。
  late final WebViewDeathGuard _deathGuard = WebViewDeathGuard(
    surface: 'manga_cf_challenge',
    afterRebuild: () {
      if (mounted) setState(() {});
    },
  );

  /// jar 里现存（= 已被判失效）的 `cf_clearance` 值；WebView 里出现同值只说明
  /// 共享 cookie 存储还留着旧账，不算解完。null = 基线未就绪，先不判。
  Set<String>? _staleClearance;
  MangaCookie? _stale;

  /// 主文档这次加载失败（断网、站点自己的 4xx / 5xx）：错误页里也没有挑战标记，不能
  /// 当成放行。
  bool _loadFailed = false;

  /// 连续几轮看到放行：要两轮，跳转途中的瞬时页面不算，也让同时下发的新 cookie 先落定。
  int _passedPolls = 0;

  /// 环境就绪前不建 WebView、也不轮询（cookie 查询要绑它）。
  bool _environmentReady = false;
  WebViewEnvironment? _environment;
  InAppWebViewController? _controller;

  @override
  void initState() {
    super.initState();
    _poll = ownTimer(
      Timer.periodic(widget.pollInterval, (_) => unawaited(_check())),
    );
    unawaited(_prepare());
  }

  /// 顺序是硬要求：旧放行删掉之后才建 WebView，否则首个请求仍带着它。
  Future<void> _prepare() async {
    final MangaCookie? stale = await _initBaseline();
    await _prepareEnvironment();
    if (stale != null) await _removeStaleClearance(stale);
    if (mounted) setState(() => _environmentReady = true);
  }

  Future<void> _removeStaleClearance(MangaCookie stale) async {
    try {
      final Future<void> Function(WebUri url, MangaCookie stale)? remover =
          widget.cookieRemover;
      if (remover != null) return await remover(_origin, stale);
      await CookieManager.instance(
        webViewEnvironment: _environment,
      ).deleteCookie(
        url: _origin,
        name: stale.name,
        path: stale.path,
        domain: stale.hostOnly
            ? stale.canonicalDomain
            : '.${stale.canonicalDomain}',
      );
    } on Object {
      // 删不掉就留着：[_staleClearance] 仍按值把它排除在「解完」之外。
    }
  }

  Future<void> _prepareEnvironment() async {
    WebViewEnvironment? environment;
    try {
      environment =
          await (widget.environmentFactory ?? MangaWebViewEnvironment.obtain)();
    } on Object {
      environment = null;
    }
    _environment = environment;
  }

  Future<MangaCookie?> _initBaseline() async {
    MangaCookie? current;
    try {
      await widget.jar.ensureLoaded();
      current = widget.jar.clearanceFor(widget.challengeUrl);
    } on Object {
      // jar 读不动就当没有旧值：最坏情况是把陈旧 cookie 误判为解完，
      // 重试失败后调用方按原错误上报，不会卡死。
    }
    _stale = current;
    _staleClearance = <String>{?current?.value};
    return current;
  }

  Future<String?> _readUserAgent() async {
    final Future<String?> Function()? reader = widget.userAgentReader;
    if (reader != null) return reader();
    return readWebViewUserAgent(_controller);
  }

  Future<List<Cookie>> _readCookies(WebUri url) =>
      widget.cookieReader?.call(url) ??
      CookieManager.instance(
        webViewEnvironment: _environment,
      ).getCookies(url: url);

  /// 挑战页是在站点根域发 cookie 的，用 origin 查而不是带路径的原始 URL。
  WebUri get _origin => WebUri.uri(
    Uri(
      scheme: widget.challengeUrl.scheme,
      host: widget.challengeUrl.host,
      port: widget.challengeUrl.hasPort ? widget.challengeUrl.port : null,
      path: '/',
    ),
  );

  Future<void> _check() async {
    final Set<String>? staleClearance = _staleClearance;
    if (_checking ||
        _done ||
        !mounted ||
        staleClearance == null ||
        !_environmentReady) {
      return;
    }
    _checking = true;
    try {
      final List<Cookie> cookies = await _readCookies(_origin);
      final bool solved = cookies.any(
        (Cookie cookie) =>
            cookie.name == kCloudflareClearanceCookie &&
            (cookie.value?.toString().isNotEmpty ?? false) &&
            !staleClearance.contains(cookie.value?.toString()),
      );
      if (!mounted) return;
      if (!solved) {
        _passedPolls = await _browserPassed() ? _passedPolls + 1 : 0;
        if (_passedPolls < 2 || !mounted) return;
      }
      // 没有 UA 的放行 cookie 用不了（见 [MangaCookie.userAgent]）：读不到就等下一轮。
      final String? userAgent = await _readUserAgent();
      if (userAgent == null || !mounted) return;
      try {
        await _export(
          cookies
              .map((Cookie cookie) => _toJarCookie(cookie, userAgent))
              .toList(growable: false),
        );
      } on Object {
        // 持久化失败先不置 _done：cookie 还在 WebView 里，下一轮轮询重试；
        // 用户始终能用关闭按钮退出。
        return;
      }
      _done = true;
      _poll?.cancel();
      if (!mounted) return;
      // 关闭过渡期（用户刚点了关闭）route 已不在顶层，此时 pop 会弹掉底下的
      // 页面——只在自己仍是当前路由时收尾。
      final ModalRoute<Object?>? route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;
      Navigator.of(context).pop(true);
    } finally {
      _checking = false;
    }
  }

  Future<bool> _browserPassed() async {
    if (_loadFailed) return false;
    final Future<bool> Function()? reader = widget.passedReader;
    if (reader != null) return reader();
    try {
      return await _controller?.evaluateJavascript(
            source: kCloudflarePassedScript,
          ) ==
          'passed';
    } on Object {
      return false; // 页面正在换。
    }
  }

  Future<void> _export(List<MangaCookie> cookies) async {
    final String host = widget.challengeUrl.host;
    final bool hasClearance = cookies.any(
      (MangaCookie cookie) => cookie.name == kCloudflareClearanceCookie,
    );
    if (hasClearance) return widget.jar.replaceForHost(host, cookies);
    // 没出挑战就放行：浏览器这份不是登录快照，别拿它整站替换掉 jar 里的会话；只并进去，
    // 并删掉已被拒的旧放行。
    final MangaCookie? stale = _stale;
    await widget.jar.mergeResponseCookies(<MangaCookie>[
      ...cookies,
      if (stale != null)
        MangaCookie(
          name: stale.name,
          value: stale.value,
          domain: stale.domain,
          path: stale.path,
          expiresAt: 0,
        ),
    ]);
  }

  MangaCookie _toJarCookie(Cookie cookie, String userAgent) => MangaCookie(
    name: cookie.name,
    value: cookie.value?.toString() ?? '',
    domain: cookie.domain ?? widget.challengeUrl.host,
    path: cookie.path ?? '/',
    secure: cookie.isSecure ?? false,
    expiresAt: cookie.expiresDate,
    userAgent: userAgent,
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: FushiAppBar(
        title: Text(t.manga_source_cloudflare_verify_title),
        leading: FushiIconButtonControl(
          icon: const FushiIcon(Icons.close),
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Text(
              '${widget.challengeUrl.host} · '
              '${t.manga_source_cloudflare_verify_hint}',
              style: theme.textTheme.bodyMedium,
            ),
          ),
          Expanded(
            child: !_environmentReady
                ? const FushiLoadingView()
                : widget.webViewBuilder?.call(context) ??
                      KeyedSubtree(
                        // 重建 key 挂在 WebView **之上**：renderer 死后换 key 才能真正
                        // 重建出新的 platform view，而不动 WebView 自己的锚点。
                        key: _deathGuard.rebuildKey,
                        child: InAppWebView(
                          webViewEnvironment: _environment,
                          initialUrlRequest: URLRequest(
                            url: WebUri.uri(widget.challengeUrl),
                          ),
                          initialSettings: InAppWebViewSettings(
                            // 刻意不设 userAgent：见类文档。
                            javaScriptEnabled: true,
                            sharedCookiesEnabled: true,
                          ),
                          onWebViewCreated:
                              (InAppWebViewController controller) =>
                                  _controller = controller,
                          onLoadStart: (_, __) => _loadFailed = false,
                          onReceivedError: (_, WebResourceRequest request, __) {
                            if (request.isForMainFrame ?? true) {
                              _loadFailed = true;
                            }
                          },
                          onReceivedHttpError:
                              (_, WebResourceRequest request, __) {
                                if (request.isForMainFrame ?? true) {
                                  _loadFailed = true;
                                }
                              },
                          onLoadStop: (_, __) => unawaited(_check()),
                          // 非 null 本身就是救命动作：Java 侧据此 `return true`，不再连坐杀 app。
                          onWebContentProcessDidTerminate:
                              (InAppWebViewController _) => unawaited(
                                _deathGuard.handleWebContentTerminated(),
                              ),
                          onRenderProcessGone:
                              (
                                InAppWebViewController _,
                                RenderProcessGoneDetail detail,
                              ) => unawaited(
                                _deathGuard.handleDeath(
                                  didCrash: detail.didCrash,
                                  rendererPriorityAtExit:
                                      detail.rendererPriorityAtExit,
                                ),
                              ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}
