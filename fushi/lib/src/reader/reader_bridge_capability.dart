/// 阅读器正文 WebView 里书内脚本碰不到的那几条宿主能力（BUG-5635）。
///
/// EPUB 正文是不可信内容：书里的 `<script>` / `<meta http-equiv=refresh>` 与阅读器注入的脚本
/// 同处一个 realm，`window.flutter_inappwebview.callHandler` 对谁都开放。这里集中三件事：
///
/// * [readerCapabilityScript]：经 [WebViewBridgeCapability] 生成的文档起始用户脚本（只给
///   `initialUserScripts`），在各章文档（[chapterUrlPrefix] 之下）与 Windows 上 `loadData` 出来的
///   双页 spread 文档（`about:blank`）里装网关。外链 / 书内链接（[kReaderLinkHandler]）与 spread
///   键盘桥（[kReaderSpreadKeyHandler]）只按秘密名字注册，书内脚本直接 `callHandler` 公开名什么也
///   不发生。
/// * [readerLinkInterceptorJs]：正文引擎装的链接点击拦截。所有 `<a href>` 点击都拦下默认导航；
///   只有 trusted 点击才经网关交宿主，外链还要网关判定的用户激活（每次激活一次）。
/// * [readerNavigationVerdict]：`shouldOverrideUrlLoading` 的判据。没有平台确认的用户手势
///   （`hasGesture == true`）的导航一律不拉起外部应用；子框架导航既不拉起外部应用、也不带动阅读器
///   换章。
///
/// 剩余边界见 BUG-5635 备注（翻页类 handler 仍是公开名，真实输入期间页面可借这次输入调网关）。
library;

import 'dart:convert';

import 'package:fushi/src/webview/webview_bridge_capability.dart';

/// 书内链接（外链 + 章节跳转）的 handler 基名。
const String kReaderLinkHandler = 'onInternalLink';

/// spread 双页文档键盘桥的 handler 基名（交 `_executeShortcutAction`）。
const String kReaderSpreadKeyHandler = 'onSpreadKey';

/// 网关入口在 window 上的名字。
const String kReaderGateGlobal = '__fushiReaderGated';

/// 键盘桥 token 表入口在 window 上的名字。
const String kReaderKeysGlobal = '__fushiReaderSetBridgeKeys';

/// 网关已装的标记。
const String kReaderCapabilityArmedGlobal = '__fushiReaderCapabilityArmed';

/// 经网关可调的 handler：链接按 `{kind: 'external'}` 要一次用户激活，书内跳转要近期输入。
const Map<String, WebViewBridgeGate> kReaderGates = <String, WebViewBridgeGate>{
  kReaderLinkHandler: WebViewBridgeGate.activationIfExternal,
};

/// 阅读器 WebView 的文档起始用户脚本。
///
/// [chapterUrlPrefix]：章节文档 URL 的公共前缀（`ReaderFushiSource.epubUrl('')`）。spread 页在
/// Android / iOS 上沿用章节 URL 当 baseUrl，Windows fork 的 `loadData` 丢掉 baseUrl、文档是
/// `about:blank`，所以 `about:blank` 主框架也装（那份文档只有阅读器自己的 HTML）。
String readerCapabilityScript(
  WebViewBridgeCapability capability, {
  required String chapterUrlPrefix,
}) => capability.script(
  documentUrl: 'about:blank',
  documentUrlPrefixes: <String>[chapterUrlPrefix],
  gates: kReaderGates,
  // 与此前 spread 页的 webViewKeyBridgeScript 同口径：长按的自动重复照交（按住方向键连续翻页），
  // spread 页没有可聚焦控件，不让位。
  keys: const WebViewBridgeKeys(
    handler: kReaderSpreadKeyHandler,
    yieldActivationToKeyboardFocus: false,
    forwardRepeats: true,
  ),
  gateGlobal: kReaderGateGlobal,
  keysGlobal: kReaderKeysGlobal,
  armedGlobal: kReaderCapabilityArmedGlobal,
);

/// spread 文档里把键盘桥 token 表交给闭包（token 不是秘密：页面改它只影响哪些真实按键交宿主，
/// 宿主按自己的快捷键表解释，且只在 spread 文档在台时才认）。
String readerSpreadBridgeKeysScript(List<String> tokens) =>
    "if (typeof window.$kReaderKeysGlobal === 'function') "
    'window.$kReaderKeysGlobal(${jsonEncode(tokens)});';

/// 正文引擎的链接点击拦截（BUG-117 起所有平台都靠它跳书内链接）。
///
/// 捕获阶段拦下每个 `<a href>` 点击的默认导航（`javascript:` 除外），之后：
/// * 不是 trusted 点击（书内脚本 `a.click()` / `dispatchEvent`）→ 到此为止，宿主什么也收不到；
/// * trusted 点击 → `window.<gate>('onInternalLink', {kind, href})`。指向别的主机的
///   http / https / mailto / tel 记作 `external`（网关要一次用户激活），其余 `internal`（宿主只做
///   书内跳转、绝不拉起外部应用）。`kind` 只是网关选门的依据，宿主照样按 `kind` 收窄。
String readerLinkInterceptorJs({required String readerHost}) =>
    '''
  document.addEventListener('click', function(e) {
    var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a) return;
    var href = a.getAttribute('href');
    if (!href || href.charAt(0) === ' ') return;
    var lower = href.toLowerCase();
    if (lower.indexOf('javascript:') === 0) return;
    e.preventDefault();
    if (e.isTrusted !== true) return;
    var abs = String(a.href);
    var host = String(a.hostname || '').toLowerCase();
    var external = /^(https?|mailto|tel):/i.test(abs) && host !== ${jsonEncode(readerHost.toLowerCase())};
    if (typeof window.$kReaderGateGlobal === 'function') {
      window.$kReaderGateGlobal('$kReaderLinkHandler', {kind: external ? 'external' : 'internal', href: abs});
    }
  }, true);''';

/// 网关转来的链接：`href` + 是否允许拉起外部应用（只有 `kind == 'external'` 才允许）。
/// 形状不对返回 null。
({String href, bool mayOpenExternal})? readerLinkFromBridge(
  List<dynamic> args,
) {
  if (args.isEmpty) return null;
  final Object? payload = args.first;
  if (payload is! Map) return null;
  final Object? href = payload['href'];
  if (href is! String || href.isEmpty) return null;
  return (href: href, mayOpenExternal: payload['kind'] == 'external');
}

/// `shouldOverrideUrlLoading` 对一次导航的处置。
enum ReaderNavigationVerdict {
  /// 放行（阅读器自己发起的换章加载、子框架里的书内资源）。
  allow,

  /// 取消，按书内链接解析（能解析到章节就跳；解析不到什么也不做，绝不拉起外部应用）。
  followInternalLink,

  /// 取消，交系统打开（只有平台确认的用户手势 + 主框架）。
  openExternal,

  /// 取消，什么也不做。
  cancel,
}

/// 阅读器导航判据（纯函数，平台差异见各参数）。
///
/// * [isForMainFrame]：Windows fork 对子框架 `Document` 请求也上报，以它为准。
/// * [hasGesture]：只有 Android / Windows / Linux 上报；iOS / macOS 恒为 null，按「没有手势」算
///   ——那两端真实点击的外链由 [readerLinkInterceptorJs] 经网关交宿主。
/// * [navigatingToChapter]：阅读器自己 `loadUrl` / `loadData` 换章还没落定。
/// * [isExternal]：`ReaderFushiSource.isExternalUrl`（别的主机上的 http / https / mailto / tel）。
/// * [isReaderResource]：阅读器虚拟主机上的书内资源（`https` 或自定义 scheme）。
ReaderNavigationVerdict readerNavigationVerdict({
  required String url,
  required bool isForMainFrame,
  required bool? hasGesture,
  required bool navigatingToChapter,
  required bool isExternal,
  required bool isReaderResource,
}) {
  if (!isForMainFrame) {
    // 子框架：书内 iframe 照常加载书内资源 / 惰性文档，别的一律取消——既不交系统、也不让
    // iframe 的导航带着阅读器换章。
    if (isReaderResource || _isInertDocumentUrl(url)) {
      return ReaderNavigationVerdict.allow;
    }
    return ReaderNavigationVerdict.cancel;
  }
  if (isExternal) {
    return hasGesture == true
        ? ReaderNavigationVerdict.openExternal
        : ReaderNavigationVerdict.cancel;
  }
  if (navigatingToChapter) return ReaderNavigationVerdict.allow;
  return ReaderNavigationVerdict.followInternalLink;
}

bool _isInertDocumentUrl(String url) {
  final String lower = url.toLowerCase();
  return lower.startsWith('about:') ||
      lower.startsWith('data:') ||
      lower.startsWith('blob:');
}
