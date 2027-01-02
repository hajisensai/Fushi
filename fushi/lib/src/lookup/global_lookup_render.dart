// TODO-617 global lookup overlay — render-script builder.
//
// Mirrors dictionary_popup_webview._pushResults so the bare-WebView2 overlay
// applies the SAME configuration the in-app popup does: theme/ColorScheme
// colours, content zoom (appUiScale + dictionary font size), pitch/frequency
// dedup, collapse/hidden dictionary filtering, custom CSS, gaiji embedding, the
// no-results message, plus lookupEntries/kanjiResults. Produces one JS string
// the native side ExecuteScripts, ending in renderPopup().
//
// Theme is read from the global navigator context (AppModel.navigatorKey), so
// no BuildContext needs to be threaded from the (UI-less) controller.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/lookup/global_lookup_layout.dart';
import 'package:fushi/src/lookup/global_lookup_stack.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart'
    show OverlayPopupBridgeHost;
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/mining/cross_app_audio/cross_app_audio_capture.dart';
import 'package:fushi/src/lookup/source_lookup_strip.dart';
import 'package:fushi/src/reader/popup_swipe_close_script.dart';

// TODO-867 P3c — buildOverlayRenderScript (the single-frame TOP-LEVEL direct
// renderPopup path) is RETIRED. The top-level WebView2 document is now
// global_lookup_host.html (a bare iframe host with zero popup.js instance), so
// nothing can call window.renderPopup() at the top level. The single-frame
// lookup is stack depth 1: it renders through buildStackRenderScript ->
// window.__globalLookupHost.renderStack, exactly like a nested card, using
// buildFrameSettingsJs below for its per-frame settings body. The off-screen
// self-measure / top-pull gesture wiring that used to live here moves to the
// host (P3c阶段 D/E); per-frame settings keep their own theme/zoom/entries.

/// Builds the per-frame settings JS body for ONE lookup card (TODO-867 P3b
/// nested stack). TODO-895: this now delegates to the SINGLE source of truth
/// [buildPopupSettingsJs] (shared with the in-app popup _pushResults) with
/// [PopupSettingsOptions.globalLookup] = true, then appends the host reset hooks
/// + renderPopup() this per-frame realm needs. Sharing the body keeps the
/// app-outside window in lock-step with the in-app popup (dictionary font, zoom
/// clamp, autoExpandRows, all window.* flags) so the two can never drift
/// again. It deliberately omits the in-app load-more / instant-scroll wiring —
/// those belong to the in-app popup, not to an iframe inside the host shell.
///
/// The string is meant to be eval'd INSIDE a frame's contentWindow by
/// global_lookup_host.js injectContent, so every `window.` / `document.`
/// reference targets that frame's own realm.
class GlobalLookupFrameSettingsJs {
  const GlobalLookupFrameSettingsJs({
    required this.staticHeadJs,
    required this.staticTailJs,
    required this.staticRevision,
    required this.contentRevision,
    required this.entriesJs,
    required this.renderJs,
    this.entriesAsync = false,
  });

  final String staticHeadJs;
  final String staticTailJs;
  final int staticRevision;

  /// [PopupStaticSettingsJs.contentRevision]：静态段换了而它没变 = 只需重排。
  final int contentRevision;
  final String entriesJs;
  final String renderJs;

  /// 词条经 [GlobalLookupEntriesStore] 异步取回（渲染在取回之后才发生）。宿主据此
  /// 等根卡渲染完再上报尺寸。
  final bool entriesAsync;

  /// Legacy/full-frame form used by source-contract tests and any caller that
  /// deliberately wants one self-contained script. The hot host path sends the
  /// four parts separately so the multi-megabyte font/static body is not copied
  /// across the platform channel on every lookup.
  String get combined => '$staticHeadJs$entriesJs$staticTailJs$renderJs';
}

/// 查词窗上的一句提示（没有选中文字、取词失败……）：没有词条可显示，但用户触发了
/// 查词，必须看得到结果。画在与「没有结果」同一个空态里（popup.js `renderPopup`）。
class OverlayNotice {
  const OverlayNotice({required this.title, this.hint});

  final String title;
  final String? hint;

  Map<String, Object?> toRenderMap() => <String, Object?>{
    'title': title,
    'hint': hint,
  };
}

GlobalLookupFrameSettingsJs buildFrameSettingsJsParts({
  required BuildContext context,
  required AppModel appModel,
  required DictionarySearchResult result,
  GlobalLookupEntriesStore? entriesStore,
  bool advancedMiningHandoff = false,
  bool advancedMiningIncludePayload = false,
  bool preMineSentenceEdit = false,
  bool cardTextInput = false,
  SourceLookupStrip? sourceStrip,
  OverlayNotice? notice,
}) {
  final PopupStaticSettingsJs staticSettings = buildPopupStaticSettingsJs(
    appModel: appModel,
    theme: Theme.of(context),
    options: const PopupSettingsOptions(globalLookup: true),
  );
  // TODO-1231 P1 — `window.__hasChildPopup` is DELIBERATELY NOT part of this body
  // anymore. The flag flips whenever a child card opens/closes on top of THIS
  // frame, but everything else in the body (theme/zoom/entries) is
  // invariant across that. Baking the flag in (TODO-1067 子4) made the parent's
  // settingsJs change on every nested open/close, so global_lookup_host.js
  // re-eval'd the WHOLE body — which ends in renderPopup() = a full card DOM
  // teardown+rebuild (scroll lost, favorite/duplicate/audio probes re-fired):
  // the visible "父弹窗闪烁". The flag now rides its OWN per-frame descriptor
  // channel (see buildStackRenderScript -> host applyHasChildPopup), so the body
  // stays byte-identical and the host can SKIP the re-render. This mirrors the
  // in-app _setHasChildPopupJs, which is likewise a lone evaluateJavascript,
  // never part of _pushResults. BUG-434 behaviour (parent-card tap closes the
  // child) is preserved — popup.js reads the flag live at click time.
  //
  // TODO-1067 (子2) — inject the shared top-pull swipe-close JS
  // (kPopupTopPullReleaseJs) into the overlay iframe too. It was only injected on
  // the in-app popup path; the overlay iframe never received it, so the desktop
  // "swipe down to close" gesture was dead in the app-external window. The JS
  // self-guards against double-install (window.__fushiTopPullInstalled) and
  // reports through flutter_inappwebview.callHandler('topPullReleased'), which
  // the controller already gates on the enableSwipeToClose preference.
  //
  // 同一帧同一结果下这段 renderJs 跨渲染字节稳定（host 以 settingsJs 变更为
  // 重渲判据）：这里不得再掺任何每次查词都会变的上下文（曾经的句子横幅文本
  // 注入已随桌面剪贴板查词一并移除）。
  //
  // BUG-2770 — the overlay has no Flutter pointer tree, so the mobile-style
  // horizontal "swipe to close" has to be recognised in the page. Overlay only:
  // the in-app popup already has the Flutter body detector for the same swipe.
  //
  // 拍板台 rf--UcsGta-overlay — `window.advancedMiningEnabled` 是 popup.js 渲染词条头
  // 「高级制卡」按钮的门控（与 app 内 DictionaryPopupWebView 同一个 flag），必须在
  // renderPopup 之前写。放在这里而不是静态段：同一个宿主（desktop）既服务热键查词，
  // 也服务带制卡委托的表面（台词浮窗 / 截屏识字），两者的入口不同；写进静态段会让
  // 静态版本号在两类查词间来回翻、每次重发几十 MB 的字体静态段。它在一次查词内恒定，
  // 不破坏上面「同一帧同一结果跨渲染字节稳定」的约束。
  //
  // 反馈 uEnwXmBIR0 — `window.__fushiPreMineSentenceEdit`（「编辑例句后制卡」入口）同理
  // 按表面走这里：同一个宿主上的游戏内查词卡（galCard）借不了主窗弹编辑框，不给入口。
  //
  // 拍板 design-clipboard-overlay-whole — `window.__fushiSourceStrip`：整段文字查词的
  // 根卡顶部源文本条（[SourceLookupStrip.toRenderMap]：逐字序列 + 高亮跨度）。每次都
  // 写（没有条时写 null）：根卡 iframe realm 跨查词复用，上一次的条不能留到下一张卡。
  // 它随这次根查词的结果一起定下，同一帧同一结果重渲时字节不变。
  final String sourceStripJson = sourceStrip == null
      ? 'null'
      : jsonEncode(sourceStrip.toRenderMap());
  // 提示卡同理每次都写（没有提示写 null），不留到下一张卡。
  final String noticeJson = notice == null
      ? 'null'
      : jsonEncode(notice.toRenderMap());
  // 在 iframe 内的 renderPopup 之前写入。覆盖预热后的首帧、栈内复用和异步取回，
  // 不改变共享字体静态段的 revision。
  final OverlayPopupBridgeHost host = OverlayPopupBridgeHost(
    advancedMiningHandoff: advancedMiningHandoff,
    sourceStrip: sourceStrip != null,
    crossAppAudio: CrossAppAudioCapture.instance.isDesktop,
    cardTextInput: cardTextInput,
  );
  final String renderJs =
      '''
    ${popupBridgeCapsScript(host)}
    $kPopupTopPullReleaseJs
    $kPopupTouchSideSwipeReleaseJs
    window.advancedMiningEnabled = $advancedMiningHandoff;
    window.advancedMiningIncludePayload = $advancedMiningIncludePayload;
    window.__fushiPreMineSentenceEdit = $preMineSentenceEdit;
    window.__fushiSourceStrip = $sourceStripJson;
    window.__fushiNotice = $noticeJson;
    if (window.setSentenceContextMirror) window.setSentenceContextMirror(0, 0);
    if (window.resetSelectedDictionaries) window.resetSelectedDictionaries();
    window.renderPopup && window.renderPopup();
''';
  // 词典可见性的执行点（popup.js 不过滤）：见 [buildPopupEntriesJs]。
  final DictionarySelection selection = appModel.lookupSelection;
  if (entriesStore == null) {
    return GlobalLookupFrameSettingsJs(
      staticHeadJs: staticSettings.head,
      staticTailJs: staticSettings.tail,
      staticRevision: staticSettings.revision,
      contentRevision: staticSettings.contentRevision,
      entriesJs: buildPopupEntriesJs(result, selection: selection),
      renderJs: renderJs,
    );
  }
  // 应用外宿主的词条投递（见 [GlobalLookupEntriesStore]）。两条路都先写令牌：
  // 同一个 iframe realm 跨查词复用，上一张大卡的取回若晚于这次的字面量渲染才回来，
  // 只有令牌变了它才会自行作废，不会把旧词条盖到新卡上。令牌按结果对象稳定，
  // 同一帧同一结果重渲时这段字节不变，宿主照旧跳过父卡重渲。
  final int token = entriesStore.tokenFor(result);
  final String entriesJson = result.popupJsonFor(selection);
  final String? url = entriesStore.register(token, entriesJson);
  final String tokenJs = '    window.__fushiRenderToken = $token;\n';
  if (url == null) {
    return GlobalLookupFrameSettingsJs(
      staticHeadJs: staticSettings.head,
      staticTailJs: staticSettings.tail,
      staticRevision: staticSettings.revision,
      contentRevision: staticSettings.contentRevision,
      entriesJs: '$tokenJs${buildPopupEntriesJs(result, selection: selection)}',
      renderJs: renderJs,
    );
  }
  // 取回是异步的，渲染体随取回结果一起执行（与 in-app P1-B 同一段脚本）；宿主的
  // 显示门本来就等 popupRendered，不依赖注入那一刻同步出卡。
  return GlobalLookupFrameSettingsJs(
    staticHeadJs: staticSettings.head,
    staticTailJs: staticSettings.tail,
    staticRevision: staticSettings.revision,
    contentRevision: staticSettings.contentRevision,
    entriesJs:
        '$tokenJs${buildPopupFetchedEntriesJs(result: result, url: url, renderToken: token, pending: false, idle: false, afterEntriesJs: renderJs)}',
    renderJs: '',
    entriesAsync: true,
  );
}

/// 应用外宿主（桌面全局查词窗 / 游戏内查词卡片）的**大结果词条投递**，即 in-app
/// 弹窗 P1-B 在裸 WebView2 上的同一做法。
///
/// 词条 JSON 达到 [kPopupEntriesFetchMinChars] 时不再写进渲染脚本——那样几 MB 词条
/// 要先被 `jsonEncode` 成 JS 字面量、再整个嵌进 renderStack 的载荷再转义一遍、过平台
/// 通道、ExecuteScript 解析一遍、iframe 里 eval 再解析一遍。改为卡片页面用
/// [buildPopupFetchedEntriesJs]（in-app 同一段）去取 [urlFor] 这个地址；原生窗口的
/// 资源拦截（与外字 / 词典样式同一条通道）把请求交给 Dart，由 [bytesFor] 回字节。
///
/// 取回失败（`popupEntriesFetchFailed`）后 [fetchUnavailable] 置位，此后一律走字面量，
/// 与 in-app 的回退语义一致（in-app 也是按 WebView 各自回退）。
///
/// **一个物理宿主一份**（PR #2763 审查）：桌面查词窗与游戏内卡片是两个 WebView2 realm，
/// 旧实现共用一份——[retain] 只看当前宿主的栈，桌面一渲染就把游戏卡片还没取走的字节删掉
/// （反之亦然），对面随即取回 404，又把 [fetchUnavailable] 置成全进程永久生效。现在地址
/// 里带宿主键（`<prefix><hostKey>/<token>.json`），字节、保留与回退都只作用于本宿主。
///
/// **只有 Windows 宿主接得住这个地址**（BUG-4939）：[urlPrefix] 是 https 地址，靠的是
/// WebView2 `WebResourceRequested` 拦截。macOS 的 WKWebView 不能给 https 装 scheme
/// handler（`GlobalLookupOverlay.swift` 只拦 `fushi-popup` / `image` / `dictmedia`），
/// Linux WebKitGTK 卡片（`card_overlay.cc`）同样只注册了自定义 scheme——请求会落到
/// 真网络（macOS 上 `.local` 走 mDNS，要数秒才失败）。取回挂着时卡片 realm 里还是上一次
/// 的词条，显示门的兜底计时一到就把旧卡亮出来；期间再查一次，令牌一换，旧取回的失败
/// 回报被作废，回退永远触发不了。所以不支持的宿主从一开始就走字面量（与 in-app 的
/// `kPopupEntriesFetchSupported` 同一判据形态）。
class GlobalLookupEntriesStore {
  GlobalLookupEntriesStore({this.hostKey = 'desktop', bool? fetchSupported})
    : fetchSupported = fetchSupported ?? globalLookupEntriesFetchSupported;

  /// 本进程的应用外宿主能否拦截 [urlPrefix] 取回：只有 Windows（见类注释）。
  static bool get globalLookupEntriesFetchSupported =>
      globalLookupEntriesFetchSupportedOn(Platform.operatingSystem);

  /// [operatingSystem]（[Platform.operatingSystem] 的拼写）上的宿主能否拦截。
  static bool globalLookupEntriesFetchSupportedOn(String operatingSystem) =>
      operatingSystem == 'windows';

  /// 这个宿主的原生层能否接住 [urlPrefix] 地址；false 时 [register] 恒走字面量。
  final bool fetchSupported;

  /// 原生拦截按这个前缀把请求转给 Dart（`global_lookup_window.cpp`
  /// `kGlobalLookupEntriesUrlPrefix`，两处字面量由守卫测试钉成一致）。
  static const String urlPrefix = 'https://fushi.local/popup-entries/glookup/';

  static final Expando<int> _tokens = Expando<int>('globalLookupEntriesToken');
  static int _tokenSeq = 0;

  /// 物理宿主键（`desktop` / galCard 的 route target），与静态段修订缓存同一口径。
  final String hostKey;

  final Map<int, Uint8List> _bytes = <int, Uint8List>{};

  /// 这个 WebView 宿主上取回失败过：此后不再走取回。
  bool fetchUnavailable = false;

  /// [result] 的投递令牌：同一个结果对象恒为同一个值，进程内全局递增。
  int tokenFor(DictionarySearchResult result) =>
      _tokens[result] ??= ++_tokenSeq;

  String get _hostPrefix => '$urlPrefix${Uri.encodeComponent(hostKey)}/';

  String urlFor(int token) => '$_hostPrefix$token.json';

  /// 结果够大且取回可用时登记字节并返回取回地址；否则 null（走字面量）。
  String? register(int token, String entriesJson) {
    if (!fetchSupported ||
        fetchUnavailable ||
        entriesJson.length < kPopupEntriesFetchMinChars) {
      return null;
    }
    _bytes.putIfAbsent(token, () => utf8.encode(entriesJson));
    return urlFor(token);
  }

  /// 拦截器侧：[url] 是本宿主登记过的取回地址时返回字节，否则 null。
  Uint8List? bytesFor(String url) {
    final String prefix = _hostPrefix;
    if (!url.startsWith(prefix) || !url.endsWith('.json')) return null;
    final int? token = int.tryParse(
      url.substring(prefix.length, url.length - '.json'.length),
    );
    return token == null ? null : _bytes[token];
  }

  /// 只留仍在栈里的帧的字节（帧关掉 / 换词后其字节不会再被取）。
  void retain(Iterable<int> liveTokens) {
    final Set<int> live = liveTokens.toSet();
    _bytes.removeWhere((int token, _) => !live.contains(token));
  }
}

String buildFrameSettingsJs({
  required BuildContext context,
  required AppModel appModel,
  required DictionarySearchResult result,
}) => buildFrameSettingsJsParts(
  context: context,
  appModel: appModel,
  result: result,
).combined;

/// One stacked lookup card as the host script expects it (TODO-867 P3b/P3c).
/// [frame] supplies the stack identity/linkage (id, parentIndex); [result]
/// supplies the per-frame entries; [anchorRect] is the screen-space CSS px
/// anchor (the cursor for the root, the clicked word for a child) the card
/// cascades off of via [computeFrameRect]. anchorRect null falls back to the
/// placeholder fan-out offset ([kGlobalLookupCascadeStep]).
///
/// BUG-859 — there is deliberately NO vertical-writing flag here: every
/// nested frame is a word inside a popup card (always horizontal text), so
/// the cascade is always horizontal, mirroring the in-app
/// `base_source_page._layerVerticalWriting` gate (nested-from-popup layers
/// never inherit the book's writing mode).
class GlobalLookupFramePayload {
  const GlobalLookupFramePayload({
    required this.frame,
    required this.result,
    this.anchorRect,
    this.sourceStrip,
    this.notice,
  });

  final GlobalLookupFrame frame;
  final DictionarySearchResult result;

  /// 这张卡顶部的源文本条（只有整段文字查词的根卡有，见 [SourceLookupStrip]）。
  final SourceLookupStrip? sourceStrip;

  /// 这张卡只是一句提示时的内容（见 [OverlayNotice]）；普通查词为 null。
  final OverlayNotice? notice;

  /// Screen-space CSS px anchor rect (selection / clicked word). Null when the
  /// caller has no anchor yet (placeholder cascade offset is used instead).
  final Rect? anchorRect;
}

/// Deterministic placeholder cascade offset (CSS px) per stack depth, used ONLY
/// when a frame has no real [GlobalLookupFramePayload.anchorRect] yet (defensive
/// fallback). With a real anchor the geometry comes from [computeFrameRect].
const double kGlobalLookupCascadeStep = 28.0;

/// TODO-867 P3c E1 — the off-screen measurement window is sized to the cascade
/// LAYOUT BOUNDS = card size × these factors (window-local CSS px), giving a
/// nested child room to cascade beside the root during measurement before D2's
/// union bbox trims the window to the real extent. Tuned conservatively; the
/// real-device fit is the user's call (the bbox is the authoritative final size).
const double kGlobalLookupLayoutBoundsWidthFactor = 2.4;
const double kGlobalLookupLayoutBoundsHeightFactor = 2.0;

/// 每个**物理宿主**（一个独立的 WebView2 realm：桌面瞬态窗 / galCard 浮窗 /
/// 剪贴板面板各算一个）已经装载好的静态设置版本号集合。
///
/// BUG-1833 起，静态设置段（主题变量 + 词典字体 + 词典样式 + 自定义 CSS + 各种
/// window.* 开关）按 [PopupStaticSettingsJs.revision] 去重：宿主已经装过的版本不再
/// 随渲染负载重发。这件事非做不可——用户导入的词典字体是 `data:` URL 内联的，两个
/// CJK 字体就能让这一段到几十 MB；每次查词重发一遍，等于每次查词都往平台通道里灌
/// 几十 MB、在 WebView2 里解析一遍，然后被宿主按 revision 认出是旧相识、原样丢弃。
///
/// 这个类存在的理由是「让漏做去重在结构上不可能」：去重状态曾经由每个调用方自己
/// 拿 `Map<String, Set<int>>` 拼，而 [buildStackRenderScript] 的对应形参是**可选**
/// 的——于是剪贴板面板那条路径压根没传，整套去重对它完全失效，每次查词（包括每次
/// 在面板里点词的嵌套查词）都重发全量静态段。现在形参必填、待确认版本从返回值带
/// 出，少传一个就是编译错误。
class PopupStaticRevisionCache {
  final Map<String, Set<int>> _byHost = <String, Set<int>>{};

  /// [hostKey] 宿主当前已确认装载的版本集合的**可变副本**。
  ///
  /// 刻意不返回内部集合本身。这个类存在的全部动机就是「别让漏做去重在结构上成为
  /// 可能」，那么把「请不要改写我返回的 Set」这条纪律寄托在一句注释上就是自相矛盾
  /// ——渲染器拿到它之后本来就要往里加本次发出的版本，一不小心加到内部集合上，
  /// 就等于在平台调用还没发生时先记了账。
  Set<int> snapshotFor(String hostKey) => <int>{..._known(hostKey)};

  Set<int> _known(String hostKey) =>
      _byHost.putIfAbsent(hostKey, () => <int>{});

  /// 把本次渲染真正发出去的版本记为「已装载」。
  ///
  /// **必须等平台侧 render 调用成功之后再调**：脚本没送到宿主就先记账，会让后续
  /// 渲染以为宿主已经有这个版本而不再下发，卡片就永远拿不到主题/字体/样式。
  void commit(String hostKey, Set<int> emitted) {
    if (emitted.isEmpty) return;
    _known(hostKey).addAll(emitted);
  }

  /// 宿主自报某个版本没了（整块 WebView 恢复、iframe realm 重建等，见 host.js 的
  /// `staticSettingsRequired`），把它从已装载集合里划掉，下一次渲染重新带上。
  void invalidate(String hostKey, int revision) {
    _byHost[hostKey]?.remove(revision);
  }
}

/// [buildStackRenderScript] 的产物：要执行的脚本，以及**本次真正带上了静态段**的
/// 版本号集合。调用方在平台 render 成功后把后者交给
/// [PopupStaticRevisionCache.commit]。
typedef StackRenderScript = ({String script, Set<int> pendingRevisions});

/// TODO-1095 — the STABLE root frame id reused across hotkey lookups. Before
/// this, every hotkey lookup minted a fresh `frame-N` id, so the host tore the
/// root popup.html iframe down (removeMissing) and rebuilt it (createRecord ->
/// async iframe load -> injectContent), re-paying the cold per-lookup iframe
/// cost the TODO-1079 top-level prewarm could not cover. Keeping the root id
/// constant lets the host REUSE the already-loaded root iframe and just re-inject
/// the new card's settingsJs (re-render in place), so the card is warm on the
/// second lookup onward. Nested child frames keep their own monotonic ids (they
/// are genuinely added/removed), so only the root/card layer is pinned.
const String kGlobalLookupRootFrameId = 'global-lookup-root';

/// 游戏内嵌查词冷启动预热：只把静态段（主题 / 字体 / 词典样式）送进宿主页的脚本。
///
/// 宿主（`global_lookup_host.js` 的 `prewarmStatic`）按 revision 缓存这一段，并把它
/// 装进一个备用 iframe realm；首次查词的根卡直接接管那个 realm，渲染负载里不再
/// 带这几十 MB。与 [buildStackRenderScript] 同样以 `window.__globalLookupHost &&`
/// 守卫，宿主未装好时是空操作。
String buildPrewarmStaticScript(PopupStaticSettingsJs settings) {
  final String descriptor = jsonEncode(<String, Object>{
    'staticRevision': settings.revision,
    'staticHeadJs': settings.head,
    'staticTailJs': settings.tail,
  });
  return 'window.__globalLookupHost && '
      'window.__globalLookupHost.prewarmStatic($descriptor);';
}

/// TODO-1095 — builds the host `beginLookup(rootId)` prelude script prepended to
/// each fresh root render (see [GlobalLookupController]). It tells the host a NEW
/// hotkey lookup is starting so it (a) clears the union-bbox de-dup key
/// (lastBBoxKey) — the reveal-driving overlaySize of the new card is otherwise
/// suppressed when its bbox equals the previous lookup's — and (b) RE-GATES the
/// reused root shell's content-ready flag so the reveal waits for the NEW card's
/// popupRendered instead of inheriting the previous lookup's already-satisfied
/// gate (the mislevelled-ready root cause: reveal fired before the fresh iframe
/// card actually rendered = "audio plays but the popup is blank/absent"). Inert
/// when the host is not installed (guarded, mirroring buildStackRenderScript).
String buildBeginLookupScript(
  String rootId, {
  String source = 'desktop',
  int routeEpoch = 0,
  int lookupEpoch = 0,
}) {
  final String encodedId = jsonEncode(rootId);
  final String encodedRoute = jsonEncode(<String, Object>{
    'source': source,
    'routeEpoch': routeEpoch,
    'lookupEpoch': lookupEpoch,
  });
  return 'window.__globalLookupHost && '
      'window.__globalLookupHost.beginLookup($encodedId, $encodedRoute);';
}

/// Builds the lightweight physical-stack truncate command used by close/back.
/// The surviving iframe realms already own the correct entries, render body and
/// measured card DOM, so only their stable id prefix crosses the platform
/// boundary. A full [buildStackRenderScript] remains the recovery/content-change
/// path; this command is only emitted in response to a message from the live
/// host that is being truncated.
String buildRetainStackScript(Iterable<String> frameIds) {
  final String encodedIds = jsonEncode(frameIds.toList(growable: false));
  return 'window.__globalLookupHost && '
      'window.__globalLookupHost.retainStack($encodedIds);';
}

/// TODO-1190 — builds the host `highlightFrame(frameIndex, count)` script that
/// marks the searched word inside a PARENT frame's popup.js realm after a nested
/// lookup (parity with the in-app popup, which highlights the clicked word in
/// the parent card via [DictionaryPopupWebView.highlightSelection]). [frameIndex]
/// is the parent's insertion-order stack depth (0 = root); [count] is the matched
/// char count ([lookupHighlightCharCount]). Inert when the host is not installed
/// (guarded) and a no-op host-side on a bad index / non-positive count.
///
/// BUG-2054 — with a [token], the host also answers with the highlighted word's
/// **whole-word bbox** as a `nestedWordAnchor` [frameIndex, rect|null, token]
/// message (same shape as the BUG-1127 `wordAudioPlayed` token report). The
/// caller awaits it BEFORE placing the child card, so the child is positioned
/// against the real word instead of the first-character rect `textSelected`
/// carried — placing first and re-anchoring after would move an already visible
/// card and re-drive the whole overlay window geometry. A tokened request is
/// ALWAYS answered (null on any failure), so the wait never rides its timeout
/// out on an ordinary miss.
String buildHighlightFrameScript(int frameIndex, int count, {int? token}) {
  final String tokenArg = token == null ? '' : ', $token';
  return 'window.__globalLookupHost && '
      'window.__globalLookupHost.highlightFrame($frameIndex, $count$tokenArg);';
}

/// BUG-1127 — builds the host `playWordAudioInFrame(frameId, url, token)` script
/// that drives the overlay auto-read through the popup's own HTML5 `<audio>`
/// (the unified fast path, 9855c3e4f), replacing the libmpv stop→load→play
/// round-trip the app-external overlay was left on. The target is the STABLE
/// root frame ([kGlobalLookupRootFrameId]): its popup.js realm is prewarmed at
/// startup and REUSED across lookups (TODO-1095), so playback needs no cold
/// iframe wait — audio is realm-agnostic (`new Audio(url)`), only the loaded
/// realm matters, not the frame the entry renders in. The iframe reports the
/// real `audio.play()` outcome back as a `wordAudioPlayed` [token] message
/// (host-stamped bridge), mirroring the in-app `wordAudioPlayed` handler
/// contract (BUG-1093). Inert when the host is not installed (guarded).
String buildPlayWordAudioScript(String frameId, String url, int token) {
  final String encodedId = jsonEncode(frameId);
  final String encodedUrl = jsonEncode(url);
  return 'window.__globalLookupHost && '
      'window.__globalLookupHost.playWordAudioInFrame('
      '$encodedId, $encodedUrl, $token);';
}

/// Builds the full stack render script for the host (TODO-867 P3b/P3c).
/// Serialises every frame into the `{ popups: [...] }` payload
/// global_lookup_host.js renderStack consumes, then calls
/// window.__globalLookupHost.renderStack(...).
///
/// Each popup carries: id, parentIndex, a real cascade `frame` rect
/// (left/top/width/height, CSS px) computed from the payload's anchorRect via
/// [computeFrameRect], plus a static revision and the per-lookup entries/render
/// bodies. Only a revision unknown to the physical host carries the static
/// head/tail (which may include a multi-megabyte font). The single-frame overlay
/// path was retired in commit-2 (the top-level document is now
/// global_lookup_host.html); a single frame is stack depth 1 rendered the SAME
/// way as a nested card through renderStack — this is the only render path.
///
/// [screenWidth]/[screenHeight] and [maxWidth]/[maxHeight] are CSS / logical px
/// (NOT physical — see global_lookup_layout coordinate rule): the dpr boundary
/// is the C++ window geometry, never this layout math.
StackRenderScript buildStackRenderScript({
  required BuildContext context,
  required AppModel appModel,
  required List<GlobalLookupFramePayload> payloads,
  required double screenWidth,
  required double screenHeight,
  required double maxWidth,
  required double maxHeight,
  Offset selectionScreenOffset = Offset.zero,
  // Desktop reserves its HWND origin toward the monitor edge. galCard passes
  // zero for both floors: with a non-zero game root origin, reserving back to
  // the viewport's top-left would create a mostly-transparent near-viewport
  // union instead of allowing the live surface to grow only where a child lands.
  double originFloorLeft = 0,
  double originFloorTop = 0,
  // BUG-1835 — screenWidth/Height is the FULL game viewport while maxWidth/
  // Height remains the SINGLE-CARD cap. The gal route uses the same above/below,
  // anchor-side height fitting as the in-app dictionary layer; otherwise a
  // nearly full-height child is clamped across the selected word. Keep this
  // opt-in so the desktop global-lookup cascade remains unchanged.
  bool fitNestedHeightToAnchorSide = false,
  // BUG-2921 — galCard passes false: the runner places the game card's root
  // (glyph-anchored in the client area) and pins it there; the layout root is
  // only the children's coordinate origin, so it must stay at window-local 0.
  bool clampRootShellToWorkArea = true,
  // 拍板台 rf--UcsGta-overlay — 卡上给不给「高级制卡」（转交主窗）入口，见
  // [buildFrameSettingsJsParts]。调用方按表面决定（带制卡委托的表面需显式给
  // advancedMiningHandler 才开放）。
  bool advancedMiningHandoff = false,
  // 自定义「高级制卡」委托（如 galgame 查词卡）需要在点击时顺带把该词条的完整
  // 制卡载荷发回 Dart，避免切去查词页重查。
  bool advancedMiningIncludePayload = false,
  // 反馈 uEnwXmBIR0 — 卡上给不给「编辑例句后制卡」入口，见 [buildFrameSettingsJsParts]。
  // 调用方按表面决定（宿主给不出编辑框的表面不给）。
  bool preMineSentenceEdit = false,
  // 句子在卡里改（原生窗口能把键盘交给卡片）；false = 由宿主弹编辑框。
  bool cardTextInput = false,
  // 根卡锚点是竖排文字里的一个字（台词浮窗竖排点词）：根卡放左 / 右侧。嵌套卡不受影响。
  bool rootAnchorVertical = false,
  // BUG-1833 — static settings revisions already acknowledged by this physical
  // host. The stable root iframe survives lookup-to-lookup, so a custom font
  // (two CJK faces already run to tens of MB once base64-inlined) must not ride
  // the platform message on every lookup. Unknown/new frames still receive a
  // self-contained static payload.
  //
  // 这两个参数**必填**，而且是同一件事的两半：从哪个宿主的账本上查（[hostKey]），
  // 查到的账本是谁（[staticRevisions]）。曾经它们是带默认值的可选参数，剪贴板面板
  // 那条调用路径就那么静默地一个都没传，去重对它完全失效——每次查词重发几十 MB。
  // 必填之后，少传就是编译错误。本次真正发出去的版本从返回值的 pendingRevisions
  // 带出，调用方在 render 成功后 commit。
  required PopupStaticRevisionCache staticRevisions,
  // 大结果词条走取回（见 [GlobalLookupEntriesStore]）。必填，理由同上：漏传就是
  // 静默退回「几 MB 词条塞进脚本」。
  required GlobalLookupEntriesStore entriesStore,
  required String hostKey,
}) {
  // 本次渲染开始时宿主已装载的版本（副本）；下面每发出一个新版本就往里加，
  // 同一次调用内的后续帧据此不再重复携带同一份静态段。
  final Set<int> availableStaticRevisions = staticRevisions.snapshotFor(
    hostKey,
  );
  final Set<int> emittedStaticRevisions = <int>{};
  // TODO-867 P3c F2 — the host shell (.global-lookup-frame-shell) is built in the
  // TOP-LEVEL host document, which carries no data-theme of its own (the theme
  // vars live INSIDE each iframe). So the shell's dark/light border variant can't
  // read a CSS var; stamp the resolved brightness onto each popup descriptor and
  // host.js sets data-theme on the shell.
  final String shellTheme = Theme.of(context).brightness == Brightness.dark
      ? 'dark'
      : 'light';
  // TODO-1231（BUG-583/670 续）——根卡（anchorless 分支）的工作区钳位偏移。根卡是
  // 级联里唯一不经 computeFrameRect clamp 的卡；reserve-to-edge 地板把 C++ 的窗口
  // 右/下 clamp 变成 no-op 后，光标靠屏右/下时根卡越出工作区被窗口边裁掉（「弹窗
  // 直接生成在窗口外面」）。这里用与子卡同语义的 clamp 把根卡钳回工作区；偏移恒
  // >= -cursorWork（= 地板），窗口原点仍从首帧冻结，父卡零位移保证不回退。
  final ({double left, double top}) rootShellOffset = clampRootShellToWorkArea
      ? computeRootShellOffset(
          cursorWorkX: selectionScreenOffset.dx,
          cursorWorkY: selectionScreenOffset.dy,
          screenWorkW: screenWidth,
          screenWorkH: screenHeight,
          cardW: maxWidth,
          cardH: maxHeight,
        )
      : (left: 0.0, top: 0.0);
  final List<Map<String, Object?>> popups = <Map<String, Object?>>[];
  for (int i = 0; i < payloads.length; i++) {
    final GlobalLookupFramePayload p = payloads[i];
    final GlobalLookupFrameSettingsJs settings = buildFrameSettingsJsParts(
      context: context,
      appModel: appModel,
      result: p.result,
      entriesStore: entriesStore,
      advancedMiningHandoff: advancedMiningHandoff,
      advancedMiningIncludePayload: advancedMiningIncludePayload,
      preMineSentenceEdit: preMineSentenceEdit,
      cardTextInput: cardTextInput,
      sourceStrip: p.sourceStrip,
      notice: p.notice,
    );
    final Map<String, Object?> map = p.frame.toRenderMap();
    map['theme'] = shellTheme;
    // TODO-1231 P1 / TODO-1067 (子4) — a frame has a child popup iff it is not the
    // deepest (last) frame in the stack, mirroring the in-app `index <
    // entries.length - 1` derivation (BUG-434). Carried as its OWN descriptor
    // field (NOT baked into settingsJs) so a nested open/close leaves the parent
    // body byte-identical and the host skips the full re-render; host.js
    // applyHasChildPopup evals only this one boolean inside the frame realm.
    map['hasChildPopup'] = i < payloads.length - 1;
    map['frame'] = _frameRectMap(
      anchorRect: p.anchorRect,
      depth: i,
      screenWidth: screenWidth,
      screenHeight: screenHeight,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      selectionScreenOffset: selectionScreenOffset,
      rootShellOffset: rootShellOffset,
      fitNestedHeightToAnchorSide: fitNestedHeightToAnchorSide,
      anchorVertical: i == 0 && rootAnchorVertical,
    );
    map['staticRevision'] = settings.staticRevision;
    map['contentRevision'] = settings.contentRevision;
    map['entriesJs'] = settings.entriesJs;
    map['renderJs'] = settings.renderJs;
    if (settings.entriesAsync) map['entriesAsync'] = true;
    if (!availableStaticRevisions.contains(settings.staticRevision)) {
      map['staticHeadJs'] = settings.staticHeadJs;
      map['staticTailJs'] = settings.staticTailJs;
      emittedStaticRevisions.add(settings.staticRevision);
      availableStaticRevisions.add(settings.staticRevision);
    }
    popups.add(map);
  }
  final Map<String, Object?> payloadObj = <String, Object?>{'popups': popups};
  // #5105：桌面覆盖窗的各层可单独移动。边界与卡片同为相对光标的 CSS 像素，
  // 不用随拖动而伸缩的窗口矩形作限制。游戏内卡片与剪贴板面板各自管理位置。
  if (hostKey == 'desktop') {
    payloadObj['windowControls'] = <String, Object>{
      'left': -selectionScreenOffset.dx,
      'top': -selectionScreenOffset.dy,
      'width': screenWidth,
      'height': screenHeight,
      'pin': t.popup_window_pin,
      'unpin': t.popup_window_unpin,
      'drag': t.popup_window_drag,
    };
  }
  // TODO-1345 (BUG-583 深层根因续) — reserve cascade headroom toward the screen
  // interior so an up/left child lands INSIDE the window origin committed at the
  // first reveal; the host's measureAndReport then never moves the origin when the
  // child appears -> the pinned parent card has ZERO displacement (extends the
  // down-right zero-lurch guarantee to up/left). Only carried when it actually
  // reserves something (< 0), so a down-right / edge lookup sends the pre-fix
  // payload verbatim (Never break userspace).
  if (originFloorLeft < 0 || originFloorTop < 0) {
    payloadObj['originFloor'] = <String, Object?>{
      'left': originFloorLeft,
      'top': originFloorTop,
    };
  }
  final String payloadJson = jsonEncode(payloadObj);
  return (
    script:
        'window.__globalLookupHost && '
        'window.__globalLookupHost.renderStack($payloadJson);',
    pendingRevisions: emittedStaticRevisions,
  );
}

/// Resolves ONE frame's shell rect (CSS px) for the host payload. With a real
/// [anchorRect] it runs the ported hoshi cascade ([computeFrameRect]); with no
/// anchor it falls back to a placeholder fan-out at [kGlobalLookupCascadeStep] *
/// [depth] sized to maxWidth/maxHeight (so a stack is still visibly distinct).
Map<String, Object?> _frameRectMap({
  required Rect? anchorRect,
  required int depth,
  required double screenWidth,
  required double screenHeight,
  required double maxWidth,
  required double maxHeight,
  Offset selectionScreenOffset = Offset.zero,
  ({double left, double top}) rootShellOffset = (left: 0.0, top: 0.0),
  bool fitNestedHeightToAnchorSide = false,
  bool anchorVertical = false,
}) {
  if (anchorRect != null && screenWidth > 0 && screenHeight > 0) {
    // TODO-893 v2 (symptom 3) — the host re-anchored the child's word rect to
    // WINDOW-LOCAL CSS px (relative to the shell origin = the cursor), but
    // screenW/H are the work-area dimensions (absolute display domain). Their
    // zero points differ, so feeding a window-local selY straight in mis-decided
    // showBelow near the screen bottom edge (spaceBelow over-estimated) and
    // shoved the parent card off the top. Lift the anchor into the SAME
    // work-area-absolute domain (add the window origin's work-area offset) for
    // the cascade math, then shift the result back to window-local for the host
    // shell. computeFrameRect stays a pure single-domain function (unchanged).
    final Rect shiftedAnchor = anchorRect.shift(selectionScreenOffset);
    // BUG-859 — isVertical is false for every NESTED card: the anchor is a word
    // inside a popup card (horizontal text), so the child cascades above/below
    // it. Only a root anchored on vertical caption text ([anchorVertical]) goes
    // beside its column. The nested rule mirrors
    // the in-app nested gate (base_source_page._layerVerticalWriting). The
    // former TODO-938/BUG-453 writingMode wiring put vertical-book users' child
    // cards left/right of the word at a fixed maxHeight (wrong position).
    final GlobalLookupFrameRect r = computeFrameRect(
      selectionRect: shiftedAnchor,
      screenW: screenWidth,
      screenH: screenHeight,
      maxWidth: maxWidth,
      // 竖排分支不按上下空间收高：先收进工作区（上下各留 6），矮屏上卡片才不会伸出
      // 底边。
      maxHeight: anchorVertical
          ? math.min(maxHeight, screenHeight - 12)
          : maxHeight,
      isVertical: anchorVertical,
      // Desktop keeps the historical full-work-area nested height.  The
      // game-card route opts into the in-app contract: a horizontal nested card
      // lives wholly above or below the selected word and shrinks to that side.
      // The game work area is the FULL viewport, not the single-card cap, so the
      // child may legitimately extend outside the root card's current union.
      // A direct-active host expands/repositions its already-visible HWND around
      // the frozen root; only the bitmap fallback needs an off-screen resize +
      // captureReady handshake. This flag guarantees placement, not zero resize.
      fitHeightToAnchorSide: depth <= 0 || fitNestedHeightToAnchorSide,
    );
    return <String, Object?>{
      'left': r.left - selectionScreenOffset.dx,
      'top': r.top - selectionScreenOffset.dy,
      'width': r.width,
      'height': r.height,
    };
  }
  // TODO-1189 / BUG-859 — anchorless fallback steps every layer DOWN only
  // (never diagonally), mirroring computeFrameRect's real cascade axis. The
  // cascade is always horizontal (see the BUG-859 note on
  // [GlobalLookupFramePayload]), so the former vertical (rightward) fan-out
  // branch is gone. The root (depth 0) still lands at the window origin
  // (offset 0), so a single-frame lookup is unchanged. This branch is only
  // reached when a frame has no real anchorRect (host failed to re-anchor);
  // with an anchor the geometry comes from computeFrameRect above.
  // TODO-1231（BUG-583/670 续）——anchorless 卡（根卡 depth 0 + 防御性 fan-out）以
  // rootShellOffset 为基底：根卡从「恒钉 window-local (0,0) = 光标+8」改为「光标+8
  // 经工作区钳位」（见 computeRootShellOffset），光标四周空间充足时偏移 (0,0) 逐字节
  // 等于旧几何；防御性 fan-out（host 未能 re-anchor 的子卡）跟随根卡基底以保持贴近。
  final double offset = kGlobalLookupCascadeStep * depth;
  return <String, Object?>{
    'left': rootShellOffset.left,
    'top': rootShellOffset.top + offset,
    'width': maxWidth,
    'height': maxHeight,
  };
}
