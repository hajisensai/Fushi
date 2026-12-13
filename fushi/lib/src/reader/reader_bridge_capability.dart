/// 阅读器正文 WebView 里书内脚本碰不到的宿主能力（BUG-6140）。与设计系统无关。
///
/// EPUB 正文是不可信内容：书里的 `<script>` / `<meta http-equiv=refresh>` 与阅读器引擎同处一个
/// realm，`window.flutter_inappwebview.callHandler` 与 `fushiBridge.emit` 对谁都开放。这里集中
/// 三件事：
///
/// * [readerCapabilityScript]：经 [WebViewBridgeCapability] 生成的文档起始用户脚本（只给
///   `initialUserScripts`），在各章文档（章节 URL 前缀之下）与 Windows 上 `loadData` 出来的双页
///   spread 文档（`about:blank`）里装网关。网关表由事件登记表派生
///   （[ReaderJsEvent.gatesFor]：[ReaderJsEventOrigin.pageInput] / `pageActivation` 两类），
///   不另写一份。
/// * [readerBodyEventBridgeScript]：正文两种文档（章节、spread）的 `fushiBridge` 发送口，网关
///   事件交网关入口 [kReaderGateGlobal]。`ReaderJsRouter` 与 spread HTML 共用它。
/// * [readerNavigationVerdict]：`shouldOverrideUrlLoading` 的判据。主框架里不是阅读器自己换章
///   的导航一律取消、交书内链接解析；能不能拉起外部应用只由 `webview_escape_policy.dart` 按
///   平台上报的手势判（宿主的落点 `_handleInternalLinkUrl`）。
///
/// 剩余边界：[ReaderJsEventOrigin.engine] 类事件（引擎状态回报、宿主经 `evaluateJavascript`
/// 驱动的选词 / 光标 / 点图）仍是公开名——页内网关看不到那些输入。它们不得让宿主离开视图。
library;

import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:fushi/src/webview/webview_bridge_capability.dart';
import 'package:fushi/src/webview/webview_escape_policy.dart';
import 'package:fushi/src/webview/webview_event_bridge.dart';

/// 正文里页面能让阅读器离开视图（拉起外部应用）的条件：只有带用户激活的请求。
const WebViewEscapePermission kReaderEscapePermission =
    WebViewEscapePermission.userActivation;

/// 网关入口在 window 上的名字。
const String kReaderGateGlobal = '__fushiReaderGated';

/// 键表入口在 window 上的名字（正文网关不装闭包内键盘桥，键桥经网关事件 `onSpreadKey` /
/// `onSpaceKey` 转发；入口照样占住，免得页面抢先定义）。
const String kReaderKeysGlobal = '__fushiReaderSetBridgeKeys';

/// 网关已装的标记。
const String kReaderCapabilityArmedGlobal = '__fushiReaderCapabilityArmed';

/// 阅读器正文 WebView 的文档起始用户脚本。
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
  gates: ReaderJsEvent.gatesFor(ReaderJsSurface.body),
  gateGlobal: kReaderGateGlobal,
  keysGlobal: kReaderKeysGlobal,
  armedGlobal: kReaderCapabilityArmedGlobal,
);

/// 正文文档（章节 / spread）的 `fushiBridge` 发送口：带信封，网关事件交 [kReaderGateGlobal]。
String readerBodyEventBridgeScript({required int doc, required int gen}) =>
    webViewEventBridgeScript(
      envelope: (doc: doc, gen: gen),
      gate: (
        global: kReaderGateGlobal,
        events: ReaderJsEvent.gatesFor(ReaderJsSurface.body).keys,
      ),
    );

/// `shouldOverrideUrlLoading` 对一次导航的处置。
enum ReaderNavigationVerdict {
  /// 放行（阅读器自己发起的换章加载、子框架里的书内资源 / 惰性文档）。
  allow,

  /// 取消，交书内链接落点：能解析到章节就跳；外链按平台上报的手势判能不能交系统
  /// （[kReaderEscapePermission]）。
  followLink,

  /// 取消，什么也不做。
  cancel,
}

/// 阅读器导航判据（纯函数）。
///
/// * [isForMainFrame]：Windows fork 对子框架 `Document` 请求也上报，以它为准。
/// * [awaitingDocument]：阅读器自己 `loadUrl` / `loadData` 换章还没落定。
/// * [isExternal]：`ReaderFushiSource.isExternalUrl`（别的主机上的 http / https / mailto / tel）。
///   外链从不在正文 WebView 里加载，换章途中也一样（`<meta refresh>` 不能借换章窗口把正文
///   换成外部网页）。
/// * [isReaderResource]：阅读器虚拟主机上的书内资源（`https` 或自定义 scheme）。
ReaderNavigationVerdict readerNavigationVerdict({
  required String url,
  required bool isForMainFrame,
  required bool awaitingDocument,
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
  if (isExternal) return ReaderNavigationVerdict.followLink;
  if (awaitingDocument) return ReaderNavigationVerdict.allow;
  return ReaderNavigationVerdict.followLink;
}

bool _isInertDocumentUrl(String url) {
  final String lower = url.toLowerCase();
  return lower.startsWith('about:') ||
      lower.startsWith('data:') ||
      lower.startsWith('blob:');
}
