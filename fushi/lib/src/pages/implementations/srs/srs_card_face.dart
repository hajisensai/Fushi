/// 复习页的卡面视图：渲染好的 Anki 风格 HTML（卡片 CSS + 正面 / 背面）放进 WebView。
///
/// 视图经 [srsCardFaceBuilderProvider] 注入：widget 测试里没有 WebView，覆写成纯
/// 文本实现即可（复习页的状态机与评分逻辑不依赖卡面怎么画）。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi/src/srs/srs_fushi_card_fields.dart' show srsIsVideoName;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show
        HorizontalDragGestureRecognizer,
        LongPressGestureRecognizer,
        OneSequenceGestureRecognizer,
        PointerHoverEvent,
        VerticalDragGestureRecognizer;
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show
        CardSourceLink,
        ankiFillTypeAnswer,
        ankiHasTypeAnswerSlot,
        kAnkiTypeAnswerInputId;
import 'package:path/path.dart' as p;

import 'package:fushi/src/srs/srs_web_inspector.dart';
import 'package:fushi/src/webview/webview_new_window.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_actions.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/focus/webview_key_bridge.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show kReaderWebViewCreationFailedSentinel;
import 'package:fushi/src/pages/implementations/popup_body_static_layer.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/reader/reader_host_hover_lookup.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';
import 'package:fushi/src/reader/reader_settings.dart'
    show ReaderCustomFontCss, isValidFontData;
import 'package:fushi/src/srs/kanji_stroke_library.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_autoplay.dart'
    show
        kSrsCardAutoplayGateScript,
        kSrsCardVisibleSoundsScript,
        kSrsVisibleSoundsHandler,
        srsCardFaceMediaToken,
        srsCardSetAutoplayScript,
        srsCardSetFaceTokenScript,
        srsCardSoundNames;
import 'package:fushi/src/srs/srs_card_design_skin.dart';
import 'package:fushi/src/srs/srs_card_dict_style.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_card_loopback_server.dart';
import 'package:fushi/src/srs/srs_card_origin.dart';
import 'package:fushi/src/srs/srs_card_media_range.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/srs/srs_card_remote_audio.dart';
import 'package:fushi/src/srs/srs_card_tts_audio.dart'
    show SrsTtsResolution, srsResolveTtsSound;
import 'package:fushi/src/srs/srs_card_tokens.dart';
import 'package:fushi/src/srs/srs_card_translation_blur.dart';
import 'package:fushi/src/srs/srs_card_user_activation.dart';
import 'package:fushi/src/srs/srs_html_scan.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsMediaAliases;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/utils/misc/desktop_audio_playback.dart';
import 'package:fushi/src/utils/misc/dictionary_external_link.dart';
import 'package:fushi/src/srs/srs_review_edit.dart';
import 'package:fushi/src/webview/webview_bridge_capability.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';
import 'package:fushi/src/webview/webview_escape_policy.dart';
import 'package:fushi/src/webview/webview_resource_response.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 一面卡（问题面或答案面）。
@immutable
class SrsCardFace {
  const SrsCardFace({
    required this.cardId,
    required this.showingAnswer,
    required this.bodyHtml,
    required this.css,
    required this.languageCode,
    required this.onBridgeKey,
    this.bridgeKeys = kSrsReviewBridgeKeys,
    this.popupBridgeKeys = const <String>[],
    this.layout = SrsCardLayout.auto,
    this.pageZoom,
    this.fushiCard = false,
    this.onContentHeight,
    this.onWheel,
    this.onZoomWheel,
    this.hostCss = '',
    this.hostScript = '',
    this.onSourceLink,
    this.autoplayMedia = false,
    this.onPlayAudio,
    this.onCardGesture,
    this.gestureArming = SrsCardGestureArming.none,
    this.onImageTap,
    this.onImageMenu,
    this.onMenuMiss,
    this.onEditSelection,
    this.onVisibleSounds,
    this.pageWindow,
    this.mediaAliases = SrsMediaAliases.empty,
  });

  /// 这张卡的笔记类型的运行时媒体别名（BUG-5950）：卡片脚本运行时拼出的原名（`_mascot.webp`）
  /// 相对外壳所在的媒体目录请求过来时，拦截器按它换成媒体库里的内容名。
  final SrsMediaAliases mediaAliases;

  final String cardId;

  /// 非 null 时宿主可把页面切成「窗口」态（[SrsPageWindowLink.apply]）：平台视图只有一段
  /// 窗口高、页内纵向滚动位置由宿主钉死，滚动物理只归外层 Flutter（BUG-4038）。
  final SrsPageWindowLink? pageWindow;
  final bool showingAnswer;

  /// 渲染器给出的正文 HTML（问题面 = question，答案面 = answer）。
  final String bodyHtml;
  final String css;

  /// 卡面 `lang`（字形 / 断行按学习语言走）；空 = 不标。
  final String? languageCode;

  /// WebView 持有键盘焦点时，页内截获的按键 token（见 [bridgeKeys]）。
  final void Function(String token) onBridgeKey;

  /// WebView 持焦时要交回 Dart 的键：复习页按快捷键注册表当前绑定导出
  /// （`srsReviewBridgeTokens`，可改键），浏览页的预览用 [kSrsBrowseBridgeKeys]；
  /// 不传时是复习页出厂默认键的固定表 [kSrsReviewBridgeKeys]。
  final List<String> bridgeKeys;

  /// 查词弹窗自己四个动作的键（复习页的 `srsReviewPopupBridgeTokens`），走键桥的
  /// `popupKeys`：**只在有可见弹窗时**截获（BUG-5968），平时留给卡面——卡片模板脚本
  /// 可能自己用这些键。开关由卡面 WebView 的 [DictionaryPopupKeyBridgeSync] 推。
  final List<String> popupBridgeKeys;

  /// 卡面版式：默认按卡面宽度自动（模板的断点）；外观页预览强制成手机 / 桌面版式。
  final SrsCardLayout layout;

  /// 页面内 CSS `zoom`（外观页在窄预览区里看桌面版式时用：按缩小后的尺寸重排重绘，
  /// 文字清晰；**不**在 Flutter 侧缩放平台视图的纹理）。null = 不缩放。
  final double? pageZoom;

  /// 这张卡是内置「Fushi 卡片」类型：只有它吃外观设置（变量 / 类名 / 字体 / 自定义配色）。
  /// 其它类型（Lapis、用户自建、Anki 导入）按自身 HTML/CSS 原样渲染，与 Anki 一致。
  final bool fushiCard;

  /// 非 null 时页面上报内容高度（逻辑像素，body 外框）：Fushi 卡片混合渲染的窄版式据此
  /// 把释义 WebView 撑到内容高度，整面卡由外层 Flutter 滚动。
  final void Function(double height)? onContentHeight;

  /// 非 null 时页面不可滚动（内容不高于视口）期间的滚轮增量交给宿主（桌面窄窗口里
  /// 指针停在释义上滚滚轮，外层卡面照样滚）。
  final void Function(double deltaY)? onWheel;

  /// 非 null 时页面截下 Ctrl（⌘）+ 滚轮交给宿主缩放卡面（WebView 自身缩放已关，且
  /// 平台视图吃掉的滚轮到不了 Flutter）。
  final void Function(double deltaY)? onZoomWheel;

  /// 宿主追加进主题样式的 CSS（随主题原地换，不重放卡片）。混合渲染的窄版式用它把
  /// 「长释义收起高度」按外层视口给成像素值：释义 WebView 高度跟内容走，页内 `vh` 不再是屏高。
  final String hostCss;

  /// 宿主追加的外壳脚本（随主题下发一次）。可定义 `window.__fushiSrsHostLayout`：外壳在
  /// 卡片脚本跑完、换主题后都会调它（混合渲染的释义页据此重排词典分组）。脚本内容应当
  /// 固定不变，随设置变化的参数走 [hostCss] 里的 CSS 变量（主题键只比脚本长度）。
  final String hostScript;

  /// 卡面里点了 Fushi 制卡写进 MiscInfo 的来源链接（`fushi://source?...`）：宿主据此
  /// 跳回书 / 漫画 / 视频的对应位置（`openCardSource`）。null = 来源链接不响应。其它
  /// 链接一律不导航（卡面外壳不能被链接带走）。
  final void Function(CardSourceLink link)? onSourceLink;

  /// 卡面页面自己发起的媒体播放（同步片段的 `oncanplay`、`autoplay` 属性）是否放行。
  /// false = 只放行用户在卡面上点按 / 按键直接引起的播放（牌组关了自动播放，
  /// 见 srs_card_autoplay.dart 的 [kSrsCardAutoplayGateScript]，BUG-3546）。
  ///
  /// 缺省 false（#3）：只有复习页按牌组的「自动播放」显式打开。浏览预览、笔记编辑页（查词
  /// 弹窗「跳转到卡片」打开的就是它）、模板 / 外观 / 字段说明预览都是打开或编辑卡片的场景，
  /// 以前吃到缺省 true，一打开视频片段就自己出声。
  final bool autoplayMedia;

  /// 卡面上的发音键（`[sound:]` 播放按钮、原生卡面的单词 / 例句发音键）交给宿主的那条
  /// 播放序列播。复习页给出它：卡面按钮、底栏重播、R 键与自动播放共用同一个序列，新的
  /// 一段打断上一段，同一时刻只出一路声音（#10）。null = 卡面自己直接播（预览页）。
  final void Function(List<String> names)? onPlayAudio;

  /// 卡面手势（点空白 / 双击 / 长按空白 / 滑动，见 [SrsCardGestureEvent]）：WebView 卡面经
  /// 页内指针脚本（[kSrsCardLookupScript]）、原生卡面经 [SrsCardGestureRegion] 回报，判据同一套
  /// （点在字、链接、按钮、可点元素上不算点空白）。复习页按手势映射执行（默认点空白切换
  /// 悬浮顶栏，与小说、漫画阅读器同一口径）。null = 不识别。
  final void Function(SrsCardGestureEvent event)? onCardGesture;

  /// 这一面开着的识别器（没绑动作的手势不识别：不为双击推迟单击、不接管拖动 / 长按）。
  final SrsCardGestureArming gestureArming;

  /// 卡面正文里点了图片（`src` 是页内地址：媒体库虚拟域 / 自定义 scheme / `data:`）：
  /// 宿主据此全屏查看（[srsMediaNameFromUrl] 换回媒体名）。null = 图片点击不拦。
  final void Function(String src)? onImageTap;
  final void Function(String src, Offset point)? onImageMenu;
  final VoidCallback? onMenuMiss;

  /// 复习时编辑（复习页「允许复习时直接编辑」开着时给出）：卡面上选中了文字（原生区经 SelectionArea，
  /// WebView 经页内 `selectionchange` 脚本 [kSrsCardEditSelectionScript]）。null = 不上报。
  final void Function(SrsCardSelection selection)? onEditSelection;

  /// 这一面卡**渲染后看得见**的 `[sound:]` 发音键（按文档顺序、保留重复），由页面判定后上报
  /// （[kSrsCardVisibleSoundsScript]）。复习页的自动播放、底栏重播与 R 重播只播这份清单，不再
  /// 用正则扫整张 HTML 猜（HrB0STYm3E：CSS 隐藏的容器、收起的释义里的音频也被播了）。
  /// 回调带上报来自哪一面（[cardId] / [showingAnswer]），宿主据此丢掉已换走那一面的迟到上报。
  final void Function(String cardId, bool showingAnswer, List<String> names)?
  onVisibleSounds;

  /// 同一面卡，换版式 / 页面 zoom。
  SrsCardFace withLayout(SrsCardLayout layout, {double? pageZoom}) =>
      _rebuilt(layout: layout, pageZoom: pageZoom, bodyHtml: bodyHtml);

  /// 同一面卡，换正文（打字答案的比对结果填进答案面占位，见 [ankiFillTypeAnswer]）。
  SrsCardFace withBody(String body) =>
      _rebuilt(layout: layout, pageZoom: pageZoom, bodyHtml: body);

  /// 从这面卡派生出的另一面（Fushi 卡片的释义 WebView）：页面自身的内容 / 版式 / 度量 /
  /// 宿主样式 / 自动播放 / 选区 / 发音上报这些按参数逐个给（全部 required，可为 null，
  /// 不给就编不过）；宿主交互回调（键盘桥、页面缩放与 Ctrl+滚轮缩放、来源链接、发音、
  /// 卡面手势、点图放大）一律沿用本面，不在调用方逐字段手抄——以前手抄漏了
  /// [onImageTap]，释义里的词典插图点了不能放大（BUG-4734）。
  SrsCardFace derived({
    required String cardId,
    required bool showingAnswer,
    required String bodyHtml,
    required SrsCardLayout layout,
    required bool fushiCard,
    required void Function(double height)? onContentHeight,
    required SrsPageWindowLink? pageWindow,
    required String hostCss,
    required String hostScript,
    required void Function(double deltaY)? onWheel,
    required bool autoplayMedia,
    required void Function(SrsCardSelection selection)? onEditSelection,
    required void Function(
      String cardId,
      bool showingAnswer,
      List<String> names,
    )?
    onVisibleSounds,
  }) => SrsCardFace(
    cardId: cardId,
    showingAnswer: showingAnswer,
    bodyHtml: bodyHtml,
    css: css,
    languageCode: languageCode,
    onBridgeKey: onBridgeKey,
    bridgeKeys: bridgeKeys,
    popupBridgeKeys: popupBridgeKeys,
    layout: layout,
    pageZoom: pageZoom,
    fushiCard: fushiCard,
    onContentHeight: onContentHeight,
    onWheel: onWheel,
    onZoomWheel: onZoomWheel,
    hostCss: hostCss,
    hostScript: hostScript,
    onSourceLink: onSourceLink,
    autoplayMedia: autoplayMedia,
    onPlayAudio: onPlayAudio,
    onCardGesture: onCardGesture,
    gestureArming: gestureArming,
    onImageTap: onImageTap,
    onImageMenu: onImageMenu,
    onMenuMiss: onMenuMiss,
    onEditSelection: onEditSelection,
    onVisibleSounds: onVisibleSounds,
    pageWindow: pageWindow,
    mediaAliases: mediaAliases,
  );

  SrsCardFace _rebuilt({
    required SrsCardLayout layout,
    required double? pageZoom,
    required String bodyHtml,
  }) => SrsCardFace(
    cardId: cardId,
    showingAnswer: showingAnswer,
    bodyHtml: bodyHtml,
    css: css,
    languageCode: languageCode,
    onBridgeKey: onBridgeKey,
    bridgeKeys: bridgeKeys,
    popupBridgeKeys: popupBridgeKeys,
    layout: layout,
    pageZoom: pageZoom,
    fushiCard: fushiCard,
    onContentHeight: onContentHeight,
    onWheel: onWheel,
    onZoomWheel: onZoomWheel,
    hostCss: hostCss,
    hostScript: hostScript,
    onSourceLink: onSourceLink,
    autoplayMedia: autoplayMedia,
    onPlayAudio: onPlayAudio,
    onCardGesture: onCardGesture,
    gestureArming: gestureArming,
    onImageTap: onImageTap,
    onImageMenu: onImageMenu,
    onMenuMiss: onMenuMiss,
    onEditSelection: onEditSelection,
    onVisibleSounds: onVisibleSounds,
    pageWindow: pageWindow,
    mediaAliases: mediaAliases,
  );
}

/// 宿主 → 卡面页面的「窗口」通道（BUG-4038）。
///
/// 混合渲染窄版式的释义 WebView 跟内容等高、由外层 Flutter 滚动；内容超过平台视图纹理
/// 上限（`kSrsDefsMaxInlineHeight`）时平台视图只能是一段窗口。窗口态下：
/// - 页面根节点 `overflow-y:hidden`：触屏 / 滚轮都滚不动页面本身，滚动物理只有外层一个所有者；
/// - 页内滚动位置 = 宿主给的 [top]（窗口在内容里的起点），页面自己发起的滚动（换卡重放、
///   聚焦、锚点）与内容高度变化后都被拉回这个值；
/// - 宿主把平台视图摆在内容坐标 [top] 处，于是窗口里显示的正好是那一段内容。
///
/// [apply] 在页面执行完之后才返回：宿主据此**先**换页内位置、**再**挪平台视图，换窗口时
/// 不会把旧位置的内容画在新位置上。null = 退出窗口态（页面跟内容等高，不可滚）。
class SrsPageWindowLink {
  double? _top;
  Future<void> Function(double? top)? _apply;

  /// 最近一次要求的窗口起点（null = 不在窗口态）。页面重载后卡面据此重放。
  double? get top => _top;

  /// 切换 / 移动窗口；卡面还没有页面时只记下，页面就绪后重放。
  Future<void> apply(double? top) async {
    _top = top;
    final Future<void> Function(double? top)? apply = _apply;
    if (apply != null) await apply(top);
  }
}

/// [SrsPageWindowLink] 下发到页面的脚本（幂等；守卫监听只装一次）。
///
/// 只能钉住**布局视口**（`window.scrollTo` / `scrollY`）；视觉视口相对布局视口的偏移由
/// [kSrsVisualViewportPinScript] 管，这里每次钉完位置都让它复位一次。
@visibleForTesting
String srsPageWindowScript(double? top) {
  final String t = top == null ? 'null' : top.round().toString();
  return '''
(function(t){
  var r = document.documentElement;
  window.__fushiSrsWindowTop = t;
  var vv = function(){
    if (typeof window.__fushiSrsPinViewport === 'function') window.__fushiSrsPinViewport();
  };
  if (!window.__fushiSrsWindowGuard) {
    window.__fushiSrsWindowGuard = true;
    var pin = function(){
      var w = window.__fushiSrsWindowTop;
      if (typeof w === 'number' && Math.abs(window.scrollY - w) >= 1) window.scrollTo(0, w);
      vv();
    };
    window.addEventListener('scroll', pin, {passive: true});
    if (window.ResizeObserver) new window.ResizeObserver(pin).observe(document.body);
  }
  if (t === null) {
    r.style.overflowY = '';
    window.scrollTo(0, 0);
    vv();
    return;
  }
  r.style.overflowY = 'hidden';
  window.scrollTo(0, t);
  vv();
})($t);
''';
}

/// 视觉视口复位（BUG-4172 / NoerCpP877：复习卡释义上沿被切、跨卡残留、滚不回）。
///
/// 现场（`SrsWebCardFace.pageOffset`）：窄版式释义页 `scrollY = 0`、`innerHeight = 1811`，
/// `visualViewport = {offsetTop: 58.9, height: 306, scale: 1}`——平台视图远高于屏幕时，
/// Chromium 的视觉视口比布局视口小，长按选词 / 拖选区时它在布局视口**里面**滚了一段，
/// 卡面整体上移、顶部被切。卡面所有复位（换卡 `__fushiSrsSetCard`、窗口态
/// [srsPageWindowScript]）都只用 `window.scrollTo`，那只动布局视口，视觉视口的偏移留着；
/// WebView 跨卡复用，偏移带到下一张卡；窄版式平台视图不认领纵向拖，用户也滚不回来。
///
/// 卡面页面的不变式：未缩放（`scale == 1`）时视觉视口与布局视口原点重合。`pin()`：
/// 偏移 ≥ 1px 时把一个钉在布局视口原点的锚点 `scrollIntoView` 到视觉视口起点——
/// scrollIntoView 走 Chromium 的根视口（布局 + 视觉两层），布局视口已经在锚点上，只剩视觉
/// 视口被移回 0。以下情形不动：页面被缩放（用户意图）、选区还在（拖手柄时 Chromium 会
/// 自动滚视觉视口跟手，选区收起后 `selectionchange` 再复位）、焦点在可编辑元素上（软键盘
/// 弹出时要让光标可见）。
///
/// 时机：视觉视口 `scroll` / `resize`、`selectionchange`、换卡、窗口态钉位置。幂等：外壳里只装
/// 一次（`window.__fushiSrsPinViewport` 同时是给其它脚本调的入口）。
@visibleForTesting
const String kSrsVisualViewportPinScript = r'''
(function(){
  if (window.__fushiSrsPinViewport) return;
  var anchor = null;
  function editing(){
    var a = document.activeElement;
    if (!a || a === document.body || a === document.documentElement) return false;
    if (a.isContentEditable) return true;
    var tag = String(a.tagName || '').toLowerCase();
    return tag === 'input' || tag === 'textarea' || tag === 'select';
  }
  function pin(){
    var vv = window.visualViewport;
    var root = document.documentElement;
    if (!vv || !root) return;
    if (Math.abs(vv.scale - 1) > 0.01) return;
    if (Math.abs(vv.offsetTop) < 1 && Math.abs(vv.offsetLeft) < 1) return;
    var sel = window.getSelection ? window.getSelection() : null;
    if (sel && !sel.isCollapsed) return;
    if (editing()) return;
    if (!anchor || !anchor.isConnected) {
      anchor = document.createElement('div');
      anchor.setAttribute('aria-hidden', 'true');
      anchor.style.cssText = 'position:absolute;width:1px;height:1px;margin:0;' +
        'padding:0;border:0;pointer-events:none;visibility:hidden;';
      root.appendChild(anchor);
    }
    // 锚点 = 布局视口原点（文档坐标）。根节点带 `zoom`（卡面缩放）时 px 要按 zoom 折回。
    var z = parseFloat(getComputedStyle(root).zoom) || 1;
    anchor.style.top = (window.scrollY / z) + 'px';
    anchor.style.left = (window.scrollX / z) + 'px';
    anchor.scrollIntoView({block: 'start', inline: 'start', behavior: 'instant'});
  }
  window.__fushiSrsPinViewport = pin;
  if (window.visualViewport) {
    window.visualViewport.addEventListener('scroll', pin);
    window.visualViewport.addEventListener('resize', pin);
  }
  document.addEventListener('selectionchange', pin);
})();
''';

/// 卡面 WebView 平台视图自己认领的手势（eo2pH56Ont / Z9APuG_imH）：谁渲染谁吃手势，与查词弹窗
/// （dictionary_popup_webview.dart）同一做法。
///
/// 不声明时 Android 上退化成空集合：平台视图不主动认领，长按被祖先上的 Flutter 识别器赢走、
/// 拖动要等祖先识别器越过触摸阈值放弃后才补发给 WebView（滚动一顿一跳）。
/// - 长按、横向拖：页内选区 / 页内手势脚本自己处理。
/// - 纵向拖只在页面**自己滚动**时认领（[scrollsInPage]：整面卡、宽版式释义栏）；窄版式释义
///   跟内容等高、由外层 Flutter 滚动时不认领，否则外层滚不动。
Set<Factory<OneSequenceGestureRecognizer>> srsCardFaceGestureRecognizers({
  required bool scrollsInPage,
}) => <Factory<OneSequenceGestureRecognizer>>{
  Factory<LongPressGestureRecognizer>(() => LongPressGestureRecognizer()),
  Factory<HorizontalDragGestureRecognizer>(
    () => HorizontalDragGestureRecognizer(),
  ),
  if (scrollsInPage)
    Factory<VerticalDragGestureRecognizer>(
      () => VerticalDragGestureRecognizer(),
    ),
};

/// 页面 → 宿主的内容高度 / 滚轮转交（见 [SrsCardFace.onContentHeight] / [SrsCardFace.onWheel]）。
const String kSrsContentHeightHandler = 'onSrsContentHeight';
const String kSrsWheelHandler = 'onSrsWheel';
const String kSrsZoomWheelHandler = 'onSrsZoomWheel';

/// 页面 → 宿主：跟内容等高的页面出现了自己的滚动偏移（取证用，见 [srsCardMetricsScript]）。
const String kSrsPageOffsetHandler = 'onSrsPageOffset';

/// 上报内容高度（ResizeObserver 盯 body；换卡 / 展开收起 / 图片加载都会触发）与
/// 不可滚动时转交滚轮。幂等：外壳重放时不重复挂。
@visibleForTesting
String srsCardMetricsScript({
  required bool height,
  required bool wheel,
  bool zoom = false,
}) =>
    '''
(function(){
  if (window.__fushiSrsMetrics) return;
  window.__fushiSrsMetrics = true;
  function call(name, v){
    try { window.flutter_inappwebview.callHandler(name, v); } catch (e) {}
  }
  if ($height) {
    var last = -1;
    var report = function(){
      var h = Math.ceil(document.body.getBoundingClientRect().height);
      if (Math.abs(h - last) < 1) return;
      last = h;
      call('$kSrsContentHeightHandler', h);
    };
    if (window.ResizeObserver) new ResizeObserver(report).observe(document.body);
    window.addEventListener('load', report);
    document.addEventListener('fushi-srs-theme', report);
    report();
    // 取证（ARhuDLRX-_ / mCu20adBXg）：跟内容等高、由外层滚动的页面不该有自己的滚动偏移
    // （窗口态由宿主钉位置，除外）。一旦出现就把现场交给宿主记诊断，每页只报一次。
    var probed = false;
    var probe = function(e){
      if (probed) return;
      var r = document.documentElement;
      if (getComputedStyle(r).overflowY === 'hidden') return;
      var el = document.scrollingElement || r;
      var t = e && e.target && e.target.nodeType === 1 && e.target !== el &&
        e.target !== r && e.target !== document.body ? e.target : null;
      var vv = window.visualViewport;
      var inner = t ? t.scrollTop : 0;
      var vvTop = vv ? vv.offsetTop : 0;
      if (window.scrollY < 1 && inner < 1 && Math.abs(vvTop) < 1) return;
      probed = true;
      call('$kSrsPageOffsetHandler', JSON.stringify({
        scrollY: window.scrollY,
        scrollHeight: el.scrollHeight,
        innerHeight: window.innerHeight,
        body: Math.ceil(document.body.getBoundingClientRect().height),
        reported: last,
        inner: t ? String(t.className || t.tagName) + '@' + Math.round(inner) : null,
        vv: vv ? [vv.offsetTop, vv.pageTop, vv.height, vv.scale] : null
      }));
    };
    document.addEventListener('scroll', probe, {capture: true, passive: true});
    if (window.visualViewport) window.visualViewport.addEventListener('scroll', probe);
  }
  if ($wheel) {
    window.addEventListener('wheel', function(e){
      if (e.isTrusted !== true || e.ctrlKey || e.metaKey) return;
      var el = document.scrollingElement || document.documentElement;
      // 窗口态（SrsPageWindowLink）页面本身不滚：滚轮同样交给外层。
      if (el.scrollHeight > window.innerHeight + 1 &&
          getComputedStyle(document.documentElement).overflowY !== 'hidden') return;
      call('$kSrsWheelHandler', e.deltaY);
    }, {passive: true});
  }
  if ($zoom) {
    window.addEventListener('wheel', function(e){
      if (e.isTrusted !== true || (!e.ctrlKey && !e.metaKey)) return;
      e.preventDefault();
      call('$kSrsZoomWheelHandler', e.deltaY);
    }, {passive: false});
  }
})();
''';

/// 卡面版式。
enum SrsCardLayout {
  /// 按卡面宽度自动（模板断点）。
  auto(''),

  /// 强制手机（单栏）版式。
  narrow('fushi-srs-layout-narrow'),

  /// 强制桌面（双栏）版式。
  wide('fushi-srs-layout-wide');

  const SrsCardLayout(this.hostClass);

  /// 挂在 `.card` 上的宿主类名（模板脚本据此覆盖自动断点）。
  final String hostClass;
}

/// 卡面视图构造器。
typedef SrsCardFaceBuilder =
    Widget Function(BuildContext context, SrsCardFace face);

bool get srsWebInspectorSupported => isMacOSPlatform || isIOSPlatform;

/// 生产实现：WebView 卡面。测试覆写成纯文本。
final Provider<SrsCardFaceBuilder> srsCardFaceBuilderProvider =
    Provider<SrsCardFaceBuilder>((Ref ref) {
      // WKWebView 创建时读取 isInspectable，开关切换时重建整只卡面及其桥。
      final bool inspect =
          srsWebInspectorSupported && ref.watch(srsWebInspectorProvider);
      return (BuildContext context, SrsCardFace face) => SrsWebCardFace(
        key: ValueKey<String>(
          inspect ? 'srs-card-face-inspector' : 'srs-card-face-webview',
        ),
        face: face,
      );
    });

/// WebView 持焦时要交回 Dart 的键（token 名与 `KeyboardEvent.code` 同名）。
const List<String> kSrsReviewBridgeKeys = <String>[
  'Space',
  'Enter',
  'NumpadEnter',
  'Digit1',
  'Digit2',
  'Digit3',
  'Digit4',
  'Numpad1',
  'Numpad2',
  'Numpad3',
  'Numpad4',
  // 重播音频（对齐 Anki 的 R）。
  'KeyR',
  'Ctrl+KeyZ',
  'Meta+KeyZ',
  // 卡面缩放（Ctrl / ⌘ + 加号 / 减号 / 0）。
  'Ctrl+Equal',
  'Ctrl+Minus',
  'Ctrl+Digit0',
  'Ctrl+NumpadAdd',
  'Ctrl+NumpadSubtract',
  'Meta+Equal',
  'Meta+Minus',
  'Meta+Digit0',
  // 卡面查词弹窗打开时关一层（弹窗没开时复习页忽略它）。
  'Escape',
];

/// 浏览页预览持焦时要交回 Dart 的键：翻面（Enter / 空格）、上一张 / 下一张（方向键）、
/// 撤销、Esc。
const List<String> kSrsBrowseBridgeKeys = <String>[
  'Space',
  'Enter',
  'NumpadEnter',
  'ArrowLeft',
  'ArrowRight',
  'ArrowUp',
  'ArrowDown',
  'Escape',
  'Ctrl+KeyZ',
  'Meta+KeyZ',
];

const String _kSrsBridgeHandler = 'onSrsReviewKey';

/// 页内链接点击 → 宿主（见 [kSrsCardLinkScript]）。
const String kSrsSourceLinkHandler = 'onSrsSourceLink';

/// 页内词典链接 / 外链点击 → 宿主（见 [kSrsCardLinkScript]，#16）。参数是一个对象：
/// `{kind: 'external', href}` 或 `{kind: 'lookup', query, x, y, width, height}`（链接在
/// 页面里的矩形，CSS 像素）。
const String kSrsCardLinkHandler = 'onSrsCardLink';

/// 卡面链接：捕获阶段拦下所有 `<a href>` 的默认导航（卡面外壳不能被链接带走；页内
/// `#锚点` 与 `javascript:` 不算导航，放行），然后按链接种类交给宿主，与查词弹窗
/// （popup.js 的 `handleGlossaryAnchorClick` / 结构化内容链接）同一套判据（#16）：
///
/// - `fushi://source`：Fushi 来源链接，跳回书 / 漫画 / 视频（[kSrsSourceLinkHandler]）。
/// - `http(s)://`：外链，宿主用系统浏览器打开。
/// - `sound:`：词典发音媒体节点，不是查词目标，忽略。
/// - 其余（Yomitan 结构化内容的 `?query=词`、MDX 的 `entry://词`、`bword://` 等词典内部
///   交叉引用，如明鏡「➡ よほど」）：查词。查询词优先取 `?query=`，否则取链接的**基字**
///   文本（剥掉 `rt` / `rp` / `.ruby-rt` / `.ruby-reserve` 振假名，见 popup.js
///   `linkVisibleBaseText`，BUG-2456）。
///
/// - 词典插图链接（[kSrsGlossImageLinkJs] 认）：结构化内容图片，BUG-2825 起照上游
///   `_setImageData` 导出成 `<a href="<媒体文件名>"><span 图片盒>…<img></span></a>`（见 popup.js）。
///   href 是图片自己的文件名，既不是导航也不是查词目标：只拦默认导航，点按放大交给
///   [kSrsCardImageTapScript]（BUG-4734 / BUG-5181）。
///
/// 不 stopPropagation：卡片模板自己挂在链接上的点击脚本照常执行。
///
/// 只有真实的用户操作才交给宿主（BUG-5953）：模板脚本在手势之外合成的 `a.click()` /
/// `dispatchEvent(new MouseEvent('click'))` 照样拦下默认导航，但不开外链、不跳来源、不查词。
/// 判据是外壳的 [kSrsCardUserActivationScript]（可信事件、可信派发之中，或浏览器的瞬时
/// 用户激活），所以同一次点按里模板转手的合成点击照常生效。
const String kSrsCardLinkScript =
    r'''
(function(){
  if (window.__fushiSrsLinks) return;
  window.__fushiSrsLinks = true;
''' +
    kSrsGlossImageLinkJs +
    kSrsUserActivatedJs +
    kSrsGatedCallJs +
    r'''
  function call(name, arg){ gatedCall(name, arg); }
  function baseText(root){
    var out = '';
    (function walk(node){
      if (node.nodeType === 3) { out += node.textContent || ''; return; }
      if (node.nodeType !== 1) return;
      var tag = node.tagName;
      if (tag === 'RT' || tag === 'RP') return;
      var cls = node.classList;
      if (cls && (cls.contains('ruby-rt') || cls.contains('ruby-reserve'))) return;
      for (var i = 0; i < node.childNodes.length; i++) walk(node.childNodes[i]);
    })(root);
    return out.replace(/\s+/g, ' ').trim();
  }
  function queryOf(href, a){
    var q = href.indexOf('?');
    if (q >= 0) {
      try {
        var v = new URLSearchParams(href.substring(q)).get('query');
        if (v) return v;
      } catch (err) {}
    }
    return baseText(a);
  }
  document.addEventListener('click', function(e){
    var t = e.target;
    var a = t && t.closest ? t.closest('a[href]') : null;
    if (!a) return;
    var href = (a.getAttribute('href') || '').trim();
    if (href.charAt(0) === '#' || /^javascript:/i.test(href)) return;
    e.preventDefault();
    if (glossImageLink(a)) return;
    if (!userActivated(e)) return;
    if (/^fushi:\/\/source/i.test(href)) {
      call('onSrsSourceLink', href);
      return;
    }
    if (/^https?:\/\//i.test(href)) {
      call('onSrsCardLink', {kind: 'external', href: href});
      return;
    }
    if (/^sound:/i.test(href)) return;
    var query = queryOf(href, a);
    if (!query) return;
    var r = a.getBoundingClientRect();
    call('onSrsCardLink', {kind: 'lookup', query: query, x: r.left, y: r.top,
      width: r.width, height: r.height});
  }, true);
})();
''';

/// 外壳里的 `window.open`（BUG-5954）：卡片模板的「在 Jisho 打开」之类按钮常写
/// `window.open(url)`。各平台原生行为不一（Android 在卡面里导航后被取消、Windows 把卡面整页带走、
/// iOS 开一个看不见的 WebView），且拿不到可靠的目标地址（Android 只给点按处的命中链接），所以
/// 在页面主世界里换掉：与点 `<a href>` 同一条门——绝对 http(s) 地址、且是用户激活
/// （[kSrsCardUserActivationScript]）里调的，交宿主用系统浏览器打开；别的一律不开。恒返回
/// null（没有可交还给页面的窗口）。以不可写、不可重配置的属性装上，模板脚本改不回原生的；
/// 从 iframe 里借原生 `open` 的由宿主 `onCreateWindow` 兜底拦下（[declineWebViewNewWindow]）。
const String kSrsCardWindowOpenScript =
    '''
(function(){
  if (window.__fushiSrsWindowOpen) return;
  window.__fushiSrsWindowOpen = true;
$kSrsUserActivatedJs
$kSrsGatedCallJs
  function open(url){
    var href = '';
    try { href = String(url == null ? '' : url).trim(); } catch (err) { href = ''; }
    if (/^https?:\\/\\//i.test(href) && userActivated(null)) {
      gatedCall('$kSrsCardLinkHandler', {kind: 'external', href: href});
    }
    return null;
  }
  try {
    Object.defineProperty(window, 'open', {value: open, writable: false, configurable: false});
  } catch (err) {}
})();
''';

/// 页内链接点击的一次解析结果（[kSrsCardLinkHandler] 的参数）。
@immutable
sealed class SrsCardLinkAction {
  const SrsCardLinkAction();

  /// 解析桥参数；不认识的形状返回 null。
  static SrsCardLinkAction? parse(Object? raw) {
    if (raw is! Map) return null;
    final Object? kind = raw['kind'];
    if (kind == 'external') {
      final Object? href = raw['href'];
      return href is String && href.isNotEmpty
          ? SrsCardExternalLink(href)
          : null;
    }
    if (kind == 'lookup') {
      final Object? query = raw['query'];
      if (query is! String || query.trim().isEmpty) return null;
      double n(String key) {
        final Object? v = raw[key];
        return v is num ? v.toDouble() : 0;
      }

      return SrsCardLookupLink(
        query.trim(),
        Rect.fromLTWH(n('x'), n('y'), n('width'), n('height')),
      );
    }
    return null;
  }
}

/// 外链：系统浏览器打开（只放行 http / https，见 [openDictionaryExternalLink]）。
final class SrsCardExternalLink extends SrsCardLinkAction {
  const SrsCardExternalLink(this.href);

  final String href;
}

/// 词典内部交叉引用：查 [query]；[rect] 是链接在页面里的矩形（弹窗锚点）。
final class SrsCardLookupLink extends SrsCardLinkAction {
  const SrsCardLookupLink(this.query, this.rect);

  final String query;
  final Rect rect;
}

/// 页内选区 → 宿主（复习时编辑，见 [kSrsCardEditSelectionScript]）。
const String kSrsEditSelectionHandler = 'onSrsEditSelection';

/// 复习时编辑：页内选区变了（防抖 200 ms）且选中了文字时，把选中的文字与它是文档里第几处同样的文字
/// （都去掉注音 `<rt>` / `<rp>` 与空白，与 Dart 侧 srsFieldMatchText 同口径）交给宿主。选区清空不报：
/// 查词弹窗关掉时会清页内选区，宿主留着最后一次选中的文字。幂等：外壳重放时不重复挂。
/// 另带一份 `speech`（保留词间空格、去掉注音）给「朗读选中文字」用。
const String kSrsCardEditSelectionScript =
    r'''
(function () {
  if (window.__fushiSrsEditSel) return;
  window.__fushiSrsEditSel = true;
''' +
    kSrsGatedCallJs +
    r'''
  var timer = null;
  function spoken(range) {
    var f = range.cloneContents();
    var hidden = f.querySelectorAll('rt,rp,script,style');
    for (var i = 0; i < hidden.length; i++) hidden[i].remove();
    return (f.textContent || '').replace(/\s+/g, ' ').trim();
  }
  function plain(range) {
    return spoken(range).replace(/\s+/g, '');
  }
  function report() {
    timer = null;
    var sel = window.getSelection();
    if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return;
    var r = sel.getRangeAt(0);
    var text = plain(r);
    if (!text) return;
    var before = document.createRange();
    before.setStart(document.body, 0);
    before.setEnd(r.startContainer, r.startOffset);
    var prefix = plain(before);
    var occ = 0;
    for (var at = prefix.indexOf(text); at >= 0; at = prefix.indexOf(text, at + 1)) occ++;
    gatedCall('onSrsEditSelection',
      JSON.stringify({ text: text, occ: occ, speech: spoken(r) }));
  }
  document.addEventListener('selectionchange', function () {
    if (timer) clearTimeout(timer);
    timer = setTimeout(report, 200);
  });
})();
''';

/// 页内图片点击 → 宿主（见 [kSrsCardImageTapScript]）。
const String kSrsImageTapHandler = 'onSrsImageTap';

/// 页内脚本片段：定义 `glossImageLink(a)`，认词典插图链接（[kSrsCardLinkScript] 与
/// [kSrsCardImageTapScript] 共用同一条判据）。
///
/// 不能靠 class 认（BUG-5181）：制卡导出照 Yomitan 把插图写成
/// `<a href="<媒体文件名>"><span 图片盒>…<img></span></a>`，随后把生成器的 `gloss-*` class
/// 换成内联样式再剥掉（popup.js `inlineStructuredContentExportStyles`），卡面上没有
/// `gloss-image-link`。BUG-4734 只认 class，2026-10 之后制的卡点插图一直没反应。判据是导出的
/// 契约（上游 `_setImageData`：`node.href = url`，`img.src = url`，url 即媒体文件名）：href 是
/// 相对文件名（没有 scheme、不带 `?` 查询、不是 `#` 锚点），且链接里有一张 `<img>` 的媒体文件名
/// （卡面渲染把 src 改写成 `<媒体前缀><编码后的文件名>`，取最后一段解码）就是这个 href——链接
/// 指向它自己装着的那张图。只看「首个子元素是装着 img 的 span」会把带图标的普通相对查词链接
/// （`<a href="語彙"><span><img 图标></span>語彙</a>`）错认成插图、查词丢失（HBK-AUDIT-222）。
/// 旧版导出还带 class，照认。
const String kSrsGlossImageLinkJs = r'''
  function glossImageLink(a){
    if (!a) return false;
    if (a.classList && a.classList.contains('gloss-image-link')) return true;
    var href = (a.getAttribute('href') || '').trim();
    if (!href || href.charAt(0) === '#' || href.indexOf('?') >= 0 ||
        /^[a-z][a-z0-9+.\-]*:/i.test(href)) return false;
    // href 是原样的媒体文件名（上游 `node.href = url`，不做 URL 编码）；src 被卡面渲染编码过，
    // 解码后才是文件名。文件名本身可能带 `%xx`（`a%20b.png`），所以 href 原样比、解码后也比。
    var hrefName = mediaName(href);
    var imgs = a.querySelectorAll('img');
    for (var i = 0; i < imgs.length; i++) {
      var src = imgs[i].getAttribute('src') || '';
      var last = src.substring(src.lastIndexOf('/') + 1).trim();
      var name = mediaName(last);
      if (name === href || name === hrefName || last === href) return true;
    }
    return false;
  }
  function mediaName(s){
    s = String(s || '').trim();
    try { return decodeURIComponent(s); } catch (err) { return s; }
  }
''';

/// 卡面图片点按放大：冒泡阶段收 `.card` 里 `<img>` 的点击，把 `currentSrc` 交给宿主。
/// 卡片模板自己处理了的点击（链接里的图、带 `onclick` 的图或祖先、已
/// `preventDefault`）不抢，模板的点图翻转 / 显示提示照常。
///
/// 例外是词典插图链接（[kSrsGlossImageLinkJs] 认，BUG-4734 / BUG-5181）：它的 href 是图片
/// 自己的媒体文件名，[kSrsCardLinkScript] 在捕获阶段已拦下它的默认导航（所以这里
/// `defaultPrevented` 恒真）且不查词；点在这个图片盒里任何位置（img 本身、盒内的底色 /
/// 占位层）都认作点这张图。
const String kSrsCardImageTapScript =
    r'''
(function(){
  if (window.__fushiSrsImageTap) return;
  window.__fushiSrsImageTap = true;
''' +
    kSrsGlossImageLinkJs +
    kSrsUserActivatedJs +
    kSrsGatedCallJs +
    r'''
  document.addEventListener('click', function(e){
    if (e.button !== 0 || !userActivated(e)) return;
    var t = e.target;
    if (!t || !t.closest || !t.closest('.card')) return;
    var img = null;
    var gloss = t.closest('a[href]');
    if (gloss && !glossImageLink(gloss)) gloss = null;
    if (gloss) {
      if (t.closest('button,[onclick]')) return;
      img = t.tagName === 'IMG' ? t : gloss.querySelector('img');
    } else {
      if (e.defaultPrevented || t.tagName !== 'IMG') return;
      if (t.closest('a[href],button,[onclick]')) return;
      img = t;
    }
    if (!img) return;
    var src = img.currentSrc || img.src || '';
    if (!src) return;
    // 内置模板也带有给 Anki 用的简易灯箱。宿主已接手，关闭原灯箱，
    // 否则从全屏看图返回时还得再关一层。
    if (t.closest('.fc-media, .fc-def-media') && document.querySelectorAll) {
      document.querySelectorAll('.fc-lightbox--open').forEach(function(box){
        box.classList.remove('fc-lightbox--open');
      });
    }
    gatedCall('onSrsImageTap', src);
  });
})();
''';

/// Chromium 的视频「更多」是浏览器弹窗，不在 Flutter 的缩放画布内。桌面复习
/// 保留原播放、音量、进度及全屏控件，把更多操作交给与原生卡面相同的菜单。
/// 以卡面视口比例在 CSS 像素与 RenderBox 之间换算，避免叠乘缩放和 DPR。
const String kSrsVideoOptionsHandler = 'onSrsVideoOptions';

const String kSrsDesktopMediaScript =
    r'''
(function(){
  if (window.__fushiReviewMedia) return;
''' +
    kSrsGatedCallJs +
    r'''
  var current, seq = 0, hovered;
  // Chromium 的内置更多菜单在缩放画布外，关闭它自己提供的菜单项，
  // 并记住模板本身是否允许画中画。保留原控件的播放、拖动和音量。
  var pipAllowed = new WeakSet();
  function prepare(){
    document.querySelectorAll('.card video[controls]').forEach(function(el){
      if (el.controlsList) el.controlsList.add('nodownload','noplaybackrate','noremoteplayback');
      if (!el.disablePictureInPicture && el.requestPictureInPicture) {
        pipAllowed.add(el);
        el.disablePictureInPicture = true;
      }
    });
  }
  prepare();
  var style = document.createElement('style');
  style.textContent = '.card video::-webkit-media-controls-overflow-button{display:none!important}';
  document.head.appendChild(style);
  var more = document.createElement('button');
  more.type = 'button';
  more.textContent = '⋮';
  more.style.cssText = 'position:fixed;z-index:2147483647;display:none;padding:0;margin:0;' +
    'border:0;background:rgba(0,0,0,.68);color:white;border-radius:50%;font:700 24px/48px sans-serif;' +
    'width:48px;height:48px;cursor:pointer';
  document.body.appendChild(more);
  function place(){
    if (!hovered || !hovered.isConnected || !hovered.controls) {
      more.style.display = 'none';
      return;
    }
    var r = hovered.getBoundingClientRect();
    more.style.left = Math.max(r.left,r.right-54) + 'px';
    more.style.top = (r.top+6) + 'px';
    more.style.display = r.width >= 48 && r.height >= 48 ? 'block' : 'none';
  }
  function track(e){
    if (e.target === more) return;
    hovered = e.target && e.target.tagName === 'VIDEO' && e.target.closest('.card') ? e.target : null;
    place();
  }
  document.addEventListener('pointerover',track,true);
  document.addEventListener('focusin',track,true);
  document.addEventListener('scroll',place,true);
  window.addEventListener('resize',place);
  new MutationObserver(function(records){
    // 只在视频控件装入或切换时更新，不跟随单词高亮、打字等无关 DOM 变动。
    if (records.some(function(change){
      return change.type === 'attributes' || Array.from(change.addedNodes).some(function(node){
        return node.nodeType === 1 && (node.tagName === 'VIDEO' || node.querySelector('video'));
      });
    })) prepare();
    if (current && !current.isConnected) current = null;
    if (hovered && !hovered.isConnected) { hovered = null; place(); }
  }).observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:['controls']});
  function describe(el){
    if (!el || !el.closest('.card')) return null;
    var src = el.currentSrc || el.src || '';
    if (!src) return null;
    if (el.tagName === 'IMG') return {kind:'image',src:src};
    if (el.tagName !== 'VIDEO') return null;
    current = el;
    return {kind:'video',src:src,seq:++seq,
      pip:!!(document.pictureInPictureEnabled && pipAllowed.has(el))};
  }
  more.addEventListener('click',function(e){
    if (!e.isTrusted || !hovered || !hovered.isConnected) return;
    e.preventDefault();
    e.stopPropagation();
    var info = describe(hovered);
    if (!info) return;
    var r = more.getBoundingClientRect();
    info.x = (r.left + r.width/2) / window.innerWidth;
    info.y = (r.top + r.height/2) / window.innerHeight;
    gatedCall('onSrsVideoOptions',info);
  });
  window.__fushiReviewMedia = {
    label:function(label){more.title=label;more.setAttribute('aria-label',label);},
    at:function(x,y){
      var el = document.elementFromPoint(x * window.innerWidth, y * window.innerHeight);
      if (el === more) el = hovered;
      return describe(el);
    },
    run:function(id,action){
      var video = current;
      if (id !== seq || !video || !video.isConnected) return null;
      if (typeof action === 'number') video.playbackRate = action;
      if (action === 'pip') {
        if (document.pictureInPictureElement === video) document.exitPictureInPicture();
        else if (pipAllowed.has(video)) {
          video.disablePictureInPicture = false;
          video.addEventListener('leavepictureinpicture',function(){
            video.disablePictureInPicture = true;
          },{once:true});
          video.requestPictureInPicture().catch(function(){video.disablePictureInPicture = true;});
        }
      }
      if (action === 'expand') video.requestFullscreen();
      if (action === 'frame') {
        if (!video.videoWidth || !video.videoHeight) return null;
        var c = document.createElement('canvas');
        c.width = video.videoWidth;
        c.height = video.videoHeight;
        c.getContext('2d').drawImage(video,0,0);
        return c.toDataURL('image/png');
      }
      return true;
    }
  };
})();
''';

/// 卡面导航策略：Fushi 来源链接交给 [onSourceLink] 后取消；外壳本身（`about:` /
/// `data:` 载入）、子框架（卡片里嵌的视频等）放行；其余主框架导航一律取消。
///
/// 来源链接只在平台明确报了用户手势（[hasGesture] 为 true：Android / Linux 给得出）时才交给
/// 宿主（BUG-5953）：用户点的链接已由页内链接脚本（[kSrsCardLinkScript]）按用户激活判据接走、
/// 根本走不到导航这一层，到这里的多半是模板脚本自己 `location = 'fushi://…'`。iOS / macOS
/// 不给手势信息（null），一律只取消。
@visibleForTesting
NavigationActionPolicy srsCardNavigationPolicy(
  Uri? url, {
  required SrsCardOrigin origin,
  required bool isForMainFrame,
  bool? hasGesture,
  void Function(CardSourceLink link)? onSourceLink,
}) {
  final String scheme = url?.scheme.toLowerCase() ?? '';
  if (scheme == 'fushi') {
    final CardSourceLink? link = CardSourceLink.tryParse(url.toString());
    // 判据只在 webview_escape_policy.dart 一处（外部 PR #4689 收口）。
    if (link != null &&
        webViewMayEscape(
          permission: WebViewEscapePermission.userActivation,
          activation: webViewPlatformActivation(
            hasGesture: hasGesture,
            request: WebViewEscapeRequest.navigation,
          ),
        )) {
      onSourceLink?.call(link);
    }
    return NavigationActionPolicy.CANCEL;
  }
  // 主框架只许停在外壳自己身上（[SrsCardOrigin.shellUrl]，带不带 fragment 都是同一文档）：
  // 卡片里指向媒体文件的链接 / 脚本导航不把外壳换掉。
  if (!isForMainFrame ||
      scheme.isEmpty ||
      scheme == 'about' ||
      scheme == 'data' ||
      (url != null && origin.isShellUrl(url))) {
    return NavigationActionPolicy.ALLOW;
  }
  return NavigationActionPolicy.CANCEL;
}

/// 卡面的能力网关（BUG-5962，[WebViewBridgeCapability]）：敏感 handler 只以秘密名字注册，
/// 页内脚本经 `window.__fushiSrsGated(基名, 参数)` 转发，网关按真实用户输入放行。
const String kSrsCardGateGlobal = '__fushiSrsGated';

/// 卡面键盘桥的 token 表入口（网关闭包里的键盘桥，见 [srsCardBridgeKeysScript]）。
const String kSrsCardKeysGlobal = '__fushiSrsSetBridgeKeys';

/// 网关装好的标记（集成探针读它）。
const String kSrsCardCapabilityArmedGlobal = '__fushiSrsCapabilityArmed';

/// 经网关可调的卡面 handler 与各自要求的用户输入。外部打开（链接外链 / `window.open` /
/// 来源链接）每次激活放行一次；手势回报、选区编辑、点图要最近有真实输入。键盘桥
/// （[_kSrsBridgeHandler]）在网关闭包里直接监听 trusted keydown，不经这张表。
const Map<String, WebViewBridgeGate> kSrsCardGates =
    <String, WebViewBridgeGate>{
      kSrsCardLinkHandler: WebViewBridgeGate.activationIfExternal,
      kSrsSourceLinkHandler: WebViewBridgeGate.activation,
      kSrsImageTapHandler: WebViewBridgeGate.recentInput,
      kSrsVideoOptionsHandler: WebViewBridgeGate.recentInput,
      kSrsEditSelectionHandler: WebViewBridgeGate.recentInput,
      kSrsGestureHandler: WebViewBridgeGate.recentInput,
    };

/// 页内脚本的 `gatedCall(name, arg)`：有网关走网关；没有（网关没装上 / 单测 harness）就直调
/// 公开名——卡面里公开名不注册，等于不发（失败即关）。
const String kSrsGatedCallJs = r'''
  function gatedCall(name, arg){
    var g = window.__fushiSrsGated;
    if (typeof g === 'function') { g(name, arg); return; }
    try { window.flutter_inappwebview.callHandler(name, arg); } catch (err) {}
  }
''';

/// 卡面网关的文档起始用户脚本（只进 `initialUserScripts`，不写进外壳 HTML：外壳挂在媒体
/// 根地址上，页面 `fetch(location.href)` 就能读回 HTML）。[popupKeys] 是查词弹窗动作的键，
/// 只在有可见查词弹窗时截获（BUG-5968，见 [SrsCardFace.popupBridgeKeys]）。
String srsCardCapabilityScript(
  WebViewBridgeCapability capability,
  List<String> keys, {
  List<String> popupKeys = const <String>[],
  required String shellUrl,
}) => capability.script(
  documentUrl: shellUrl,
  gates: kSrsCardGates,
  keys: WebViewBridgeKeys(
    handler: _kSrsBridgeHandler,
    keys: keys,
    popupKeys: popupKeys,
  ),
  gateGlobal: kSrsCardGateGlobal,
  keysGlobal: kSrsCardKeysGlobal,
  armedGlobal: kSrsCardCapabilityArmedGlobal,
);

/// [keys] 换成卡面键盘桥的 token 表（外壳 `<head>` 与每次 onLoadStop 注入；网关闭包里的
/// 键盘桥挂在 window 捕获阶段、先于卡片模板自己的 keydown 监听，截不走翻面 / 评分键，
/// OO3O-3ljda）。[popupKeys] 只在有可见查词弹窗时截获（BUG-5968）：开关由
/// [DictionaryPopupKeyBridgeSync] 推进文档，网关闭包持有。
String srsCardBridgeKeysScript(
  List<String> keys, {
  List<String> popupKeys = const <String>[],
}) =>
    'window.$kSrsCardKeysGlobal && '
    'window.$kSrsCardKeysGlobal(${jsonEncode(keys)}, ${jsonEncode(popupKeys)});';

/// 卡面按键诊断回调（[kSrsCardKeyDiagScript]）。
const String kSrsKeyDiagHandler = 'onSrsKeyDiag';

/// 卡面按键取证（OO3O-3ljda）：翻面键（空格 / Enter）在页面里按下、却没被键盘桥接走时，
/// 在松开那一刻报一次原因——`editable`（焦点在输入框 / contenteditable，桥按设计放行）、
/// `composing`（IME 组字中）、`control`（键盘焦点在页内控件上，桥按设计让它自己激活）、`missed`（桥没接走：键表里没有 / 弹窗模态让位等）。被桥正常
/// 接走（`defaultPrevented`）不报。页面里根本收不到 keydown（first responder 不在
/// WebView 上）时这里什么都不报，宿主侧的焦点日志补那一半。
const String kSrsCardKeyDiagScript = r'''
(function(){
  if (window.__fushiSrsKeyDiag) return;
  window.__fushiSrsKeyDiag = true;
  var last = null;
  function control(t){
    try {
      return !!(t && t.matches && t.matches('button, summary, a[href], [role="button"]') &&
        t.matches(':focus-visible'));
    } catch (err) { return false; }
  }
  function watched(e){ return e && (e.code === 'Space' || e.code === 'Enter' || e.code === 'NumpadEnter'); }
  window.addEventListener('keydown', function(e){
    if (!watched(e) || e.repeat || e.isTrusted !== true) return;
    var t = e.target;
    var tag = t && t.tagName ? t.tagName.toUpperCase() : '';
    last = { code: e.code, ev: e, bubbled: false,
      editable: tag === 'INPUT' || tag === 'TEXTAREA' || !!(t && t.isContentEditable),
      composing: !!e.isComposing, target: tag, control: control(t) };
  }, true);
  window.addEventListener('keydown', function(e){
    if (last && last.ev === e) last.bubbled = true;
  }, false);
  window.addEventListener('keyup', function(e){
    var k = last;
    last = null;
    if (!k || !watched(e) || e.code !== k.code) return;
    if (k.ev.defaultPrevented) return;
    var reason = k.composing ? 'composing' : k.editable ? 'editable'
      : k.control ? 'control' : 'missed';
    try {
      window.flutter_inappwebview.callHandler('onSrsKeyDiag',
        JSON.stringify({ code: k.code, reason: reason, target: k.target, bubbled: k.bubbled }));
    } catch (err) {}
  }, true);
})();
''';

String _cssColor(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

// ---------------------------------------------------------------- 外壳 + 原地换内容
//
// 复习页的卡面对齐 Anki / AnkiDroid reviewer：外壳页（基础样式、媒体脚本、按键桥、
// 卡片 CSS 槽、卡面根节点）只加载一次，换卡 / 翻面 / 换主题都经 JS 原地替换内容，
// 不再每次 `loadData` 整页重载（重载 = 新文档首帧前一帧空白 + 样式 / 脚本全重来）。

String _cssRgba(Color c, double alpha) {
  final int argb = c.toARGB32();
  return 'rgba(${(argb >> 16) & 0xFF},${(argb >> 8) & 0xFF},${argb & 0xFF},'
      '${alpha.toStringAsFixed(2)})';
}

/// 卡面细滚动条（WebView2 / Android WebView / Linux WebKit 的经典滚动条默认是带
/// 上下箭头的粗灰条）。形状与 popup.css 的主题滚动条一致：8px、透明 track、
/// 2px 内缩的全圆头 thumb、去掉箭头按钮；颜色取前景色低透明度，悬停加深。
///
/// 标准属性 `scrollbar-width` / `scrollbar-color` 只给不认 `::-webkit-scrollbar`
/// 的引擎：Chromium 121+ 一旦标准属性生效会整族禁用 `::-webkit-scrollbar` 伪元素
/// （BUG-753），悬停加深与去箭头就都没了。
@visibleForTesting
String srsCardScrollbarCss(Color foreground) {
  final String thumb = _cssRgba(foreground, 0.28);
  final String thumbActive = _cssRgba(foreground, 0.5);
  return '::-webkit-scrollbar{width:8px;height:8px;background:transparent;}'
      '::-webkit-scrollbar-track,::-webkit-scrollbar-track-piece,'
      '::-webkit-scrollbar-corner{background:transparent;border:0;}'
      '::-webkit-scrollbar-button{display:none;width:0;height:0;}'
      '::-webkit-scrollbar-thumb{min-height:36px;border:2px solid transparent;'
      'border-radius:999px;background-color:$thumb;background-clip:padding-box;}'
      '::-webkit-scrollbar-thumb:hover,::-webkit-scrollbar-thumb:active'
      '{background-color:$thumbActive;}'
      '@supports not selector(::-webkit-scrollbar){html{scrollbar-width:thin;'
      'scrollbar-color:$thumb transparent;}}';
}

/// iOS / macOS 的 WKWebView 用系统叠加滚动条，不改（macOS 上写了
/// `::-webkit-scrollbar` 反而会把叠加滚动条换成常驻的自绘条）。
bool get srsCardUsesThemedScrollbar => !(isIOSPlatform || isMacOSPlatform);

/// 卡面主题样式（外壳里 `#fushi-theme-css` 的内容）：配色、`color-scheme`、
/// 播放按钮配色变量，以及 [themedScrollbar] 时的细滚动条。[appearanceCss] 是外观设置
/// 注入的 `--fushi-srs-*` 变量与 @font-face（见 srs_card_appearance.dart），排在最后，
/// 同名变量以它为准。
///
/// [background] 为 null 时 html/body 透明：WebView 本身也是透明的，透出复习页背景，
/// 卡片 CSS 自己不铺底色（或写 `transparent`）时就不会再叠一层宿主底色。
@visibleForTesting
String srsCardThemeCss({
  required bool dark,
  required Color? background,
  required Color foreground,
  required Color accent,
  required Color onAccent,
  required bool themedScrollbar,
  String appearanceCss = '',
}) =>
    ':root{color-scheme:${dark ? 'dark' : 'light'};'
    '--fushi-srs-accent:${_cssColor(accent)};'
    '--fushi-srs-on-accent:${_cssColor(onAccent)};}'
    'html,body{background:${background == null ? 'transparent' : _cssColor(background)};'
    'color:${_cssColor(foreground)};}'
    '${themedScrollbar ? srsCardScrollbarCss(foreground) : ''}'
    '$appearanceCss';

/// 卡面根节点 / body 上的附加类名（Anki 的两种夜间类名）。
String srsCardNightClasses({required bool dark}) =>
    dark ? 'nightMode night_mode' : '';

/// 卡面根节点 / body 上的全部宿主类名：夜间类名 + 外观类名（[appearanceClasses]）。
String srsCardHostClasses({
  required bool dark,
  String appearanceClasses = '',
}) => <String>[
  srsCardNightClasses(dark: dark),
  appearanceClasses,
].where((String c) => c.isNotEmpty).join(' ');

/// 外壳页里的换内容脚本：定义 `__fushiSrsSetTheme` / `__fushiSrsSetCard`。
///
/// `__fushiSrsSetCard(css, html, classes)` 对齐 Anki reviewer 的 `_updateQA`：
/// 清空 `onUpdateHook` / `onShownHook`、停掉旧卡的音视频、换卡片 CSS 与根节点
/// innerHTML、滚回顶部，然后**按文档顺序重放**正文里的 `<script>`（innerHTML 插入
/// 的脚本不执行，要重建 script 元素）；外部 `<script src>` 等它加载完（或失败）再
/// 跑后面的。全是内联脚本时整个过程同步完成，换卡后的第一帧就是脚本跑完的样子。
/// 脚本全部跑完后先做释义区的词典样式处理（统一 / 深色调色，见 srs_card_dict_style.dart），
/// 再依次执行卡片脚本压进 `onUpdateHook` / `onShownHook` 的函数。
/// `__fushiSrsSetTheme` 换完主题样式与类名后同样重做词典样式处理，并派发 `fushi-srs-theme`
/// 事件（卡片脚本可监听它跟随外观变化）。
/// 换卡期间又来了新卡（外部脚本还没加载完）时旧卡剩下的脚本与钩子不再执行。
const String kSrsCardShellScript = r'''
(function(){
  if (window.__fushiSrsSetCard) return;
  var seq = 0;
  // 当前卡面内容属于哪一面（换卡时从 __fushiSrsFaceToken 取定）：上报可见发音时带回这份，
  // 不读上报那一刻的全局值——慢卡（外部脚本）上报前宿主已下发下一面的标记，读全局会把这一面
  // 的清单标成下一面。
  var faceToken = '';
  window.onUpdateHook = [];
  window.onShownHook = [];
  function root(){ return document.getElementById('fushi-card-root'); }
  // 卡片内容的直接父节点：Anki / AnkiDroid reviewer 的 `#qa`。导入的模板按这份 DOM 契约写
  // 脚本（eggrolls 的 `#qa > .VocabAudio` 把单词音频挪进标题行），内容必须是它的直接子节点，
  // `lang` 也挂在它上面而不是再包一层（反馈 uCPhpeCM35）。
  function qa(){ return document.getElementById('qa') || root(); }
  function setClasses(classes){
    var c = classes ? 'card ' + classes : 'card';
    document.body.className = c;
    var r = root();
    if (r) r.className = c;
  }
  function stopMedia(el){
    var list = el.querySelectorAll('video,audio');
    for (var i = 0; i < list.length; i++) {
      var m = list[i];
      try {
        m.pause();
        m.removeAttribute('src');
        while (m.firstChild) m.removeChild(m.firstChild);
        m.load();
      } catch (e) {}
    }
  }
  // 内联脚本同步执行、返回 null；外部脚本返回加载完（或失败）时 resolve 的 Promise。
  function replayScript(old){
    if (!old.parentNode) return null;
    var s = document.createElement('script');
    var attrs = old.attributes;
    for (var i = 0; i < attrs.length; i++) {
      s.setAttribute(attrs[i].name, attrs[i].value);
    }
    var external = old.hasAttribute('src');
    var done = null;
    if (external) {
      done = new Promise(function(resolve){
        s.addEventListener('load', function(){ resolve(); });
        s.addEventListener('error', function(){ resolve(); });
      });
    }
    s.text = old.text;
    old.parentNode.replaceChild(s, old);
    return done;
  }
  // 从第 i 个脚本起重放：同步跑完返回 true，被新卡打断返回 false，遇到外部脚本返回 Promise。
  function replayFrom(scripts, i, my){
    for (; i < scripts.length; i++) {
      if (my !== seq) return false;
      var pending = replayScript(scripts[i]);
      if (pending) {
        var next = i + 1;
        return pending.then(function(){ return replayFrom(scripts, next, my); });
      }
    }
    return my === seq;
  }
  function runHooks(list){
    for (var i = 0; i < list.length; i++) {
      try {
        if (typeof list[i] === 'function') list[i]();
      } catch (e) {
        if (window.console) console.error(e);
      }
    }
  }
  function dictStyle(){
    try {
      if (window.__fushiSrsDictStyle) window.__fushiSrsDictStyle();
    } catch (e) {
      if (window.console) console.error(e);
    }
  }
  // 设计系统样式覆盖（srs_card_design_skin.dart）：只在覆盖开着时随主题下发定义；卡片脚本
  // 与钩子都跑完、DOM 定型后再判定。
  function designSkin(){
    try {
      if (window.__fushiSrsDesignSkin) window.__fushiSrsDesignSkin();
    } catch (e) {
      if (window.console) console.error(e);
    }
  }
  // 例句翻译模糊（srs_card_translation_blur.dart）：只在开关开着时随主题下发定义；按 body 的
  // 宿主类名给翻译行加 / 撤可聚焦属性。换卡后（新节点）与换主题后（开关变了）各跑一次。
  function translationBlur(){
    try {
      if (window.__fushiSrsTranslationBlur) window.__fushiSrsTranslationBlur();
    } catch (e) {
      if (window.console) console.error(e);
    }
  }
  // 宿主排版钩子（SrsCardFace.hostScript 定义）：卡片脚本与钩子都跑完后再排。
  function hostLayout(){
    try {
      if (window.__fushiSrsHostLayout) window.__fushiSrsHostLayout();
    } catch (e) {
      if (window.console) console.error(e);
    }
  }
  // 脚本与钩子都已跑完的那一面（finish 记下的 seq）：换主题赶在慢卡外部脚本加载期间时不报半成品。
  var shownSeq = 0;
  // 等这一面第一帧画出来再回调（BUG-5353）。换卡是同一个任务里插 DOM、重放脚本、跑钩子，此刻
  // 页面一帧都没画：模板排在下一拍 / 下一帧的入场过渡（setTimeout / rAF 里加类名淡入）还没开始，
  // 发音键停在 opacity:0 的起点，被当成看不见。两次 rAF = 这一面的第一帧已经画出、模板排的下一
  // 拍也跑过了。页面不出帧时（WebView 藏起来，rAF 暂停）上报不能一直不来、宿主一直等着自动播：
  // 转入后台立刻报，另有 1 秒兜底（只在页面声称可见却不出帧时才会用上）。
  function afterFirstFrame(cb){
    var fired = false;
    function go(){
      if (fired) return;
      fired = true;
      document.removeEventListener('visibilitychange', onHide);
      cb();
    }
    function onHide(){ if (document.hidden) go(); }
    if (document.hidden || typeof window.requestAnimationFrame !== 'function') {
      setTimeout(go, 0);
      return;
    }
    document.addEventListener('visibilitychange', onHide);
    window.requestAnimationFrame(function(){ window.requestAnimationFrame(go); });
    setTimeout(go, 1000);
  }
  // 这一面渲染后看得见的发音键上报宿主（srs_card_autoplay.dart 的
  // kSrsCardVisibleSoundsScript / kSrsVisibleSoundsHandler）：宿主的自动播放与重播只播它们。
  function reportSounds(){
    var my = seq;
    afterFirstFrame(function(){
      // 期间换了卡（faceToken 已是下一面的），或这一面的脚本与钩子还没跑完：不报。
      if (my !== seq || shownSeq !== seq) return;
      try {
        if (!window.__fushiSrsVisibleSounds || !window.flutter_inappwebview) return;
        window.flutter_inappwebview.callHandler('onSrsVisibleSounds',
          faceToken, window.__fushiSrsVisibleSounds(root()));
      } catch (e) {
        if (window.console) console.error(e);
      }
    });
  }
  function finish(my, ok){
    if (ok !== true || my !== seq) return;
    shownSeq = my;
    dictStyle();
    runHooks(window.onUpdateHook);
    runHooks(window.onShownHook);
    designSkin();
    translationBlur();
    hostLayout();
    reportSounds();
  }
  window.__fushiSrsSetTheme = function(themeCss, classes){
    document.getElementById('fushi-theme-css').textContent = themeCss;
    setClasses(classes);
    dictStyle();
    designSkin();
    translationBlur();
    // 卡片脚本可据此跟随外观变化（例如「全部释义默认展开」），不必重跑。
    try {
      document.dispatchEvent(new CustomEvent('fushi-srs-theme', { detail: classes }));
    } catch (e) {}
    hostLayout();
    // 主题 / 外观类名可能改变哪些发音键看得见：重报一次（宿主只更新重播清单，不重新自动播）。
    reportSounds();
  };
  // 样式注册表：每段样式（笔记类型 CSS / 卡片正文里抽出的 <style>）按内容哈希只建一次
  // <style data-fushi-css>，之后换卡只传哈希引用；当前卡没引用的全部 disabled（词典样式
  // 不一定都限定了作用域，不能让上一张卡的样式串到这一张）。
  var styles = {};
  window.__fushiSrsDefineCss = function(hash, kind, text){
    if (styles[hash]) return;
    var s = document.createElement('style');
    s.setAttribute('data-fushi-css', hash);
    s.textContent = text;
    var a = document.getElementById(kind === 't' ? 'fushi-css-tpl' : 'fushi-css-body');
    a.parentNode.insertBefore(s, a);
    s.disabled = true;
    styles[hash] = s;
  };
  function useStyles(refs){
    var want = {};
    for (var i = 0; i < refs.length; i++) want[refs[i]] = true;
    for (var h in styles) {
      var off = !want[h];
      if (styles[h].disabled !== off) styles[h].disabled = off;
    }
  }
  window.__fushiSrsSetCard = function(refs, html, classes, lang){
    var my = ++seq;
    faceToken = window.__fushiSrsFaceToken || '';
    var r = root();
    var q = qa();
    window.onUpdateHook = [];
    window.onShownHook = [];
    stopMedia(r);
    // 卡面根之外还在响的（脱离文档的 new Audio()、shadow root 里的）：自动播放闸门记着。
    if (window.__fushiSrsStopAllMedia) window.__fushiSrsStopAllMedia();
    useStyles(refs);
    setClasses(classes);
    if (lang) q.setAttribute('lang', lang); else q.removeAttribute('lang');
    q.innerHTML = html;
    window.scrollTo(0, 0);
    // scrollTo 只回布局视口；上一张卡留下的视觉视口偏移一并复位（BUG-4172）。
    if (window.__fushiSrsPinViewport) window.__fushiSrsPinViewport();
    var scripts = Array.prototype.slice.call(q.getElementsByTagName('script'));
    var result = replayFrom(scripts, 0, my);
    if (result && typeof result.then === 'function') {
      result.then(function(ok){ finish(my, ok); });
    } else {
      finish(my, result);
    }
  };
})();
''';

/// 打字答案（`{{type:Field}}`，DAgSPc8ixN）的页内 JS 回调名：参数 `[已打的字, 是否按了回车]`。
const String kSrsTypeAnswerHandler = 'onSrsTypeAnswer';

/// 打字答案的输入框（[kAnkiTypeAnswerInputId]）：每次输入把当前文字交给宿主（宿主据此在答案面
/// 填比对结果）；回车（非组字中）= 交卷，宿主按「显示答案」键处理（与 Anki 复习器一致）。
/// 委托在 document 捕获阶段监听：输入框随换卡原地换掉，不必逐张绑定。
const String kSrsTypeAnswerScript =
    '''
(function(){
  if (window.__fushiTypeAnswer) return;
  window.__fushiTypeAnswer = true;
  function post(t, submit){
    try {
      if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
        window.flutter_inappwebview.callHandler('$kSrsTypeAnswerHandler', t.value || '', submit);
      }
    } catch (_) {}
  }
  function isInput(t){ return !!(t && t.id === '$kAnkiTypeAnswerInputId' && t.tagName === 'INPUT'); }
  document.addEventListener('input', function(e){
    if (isInput(e.target)) post(e.target, false);
  }, true);
  document.addEventListener('keydown', function(e){
    if (!isInput(e.target) || e.isComposing || e.keyCode === 229) return;
    if (e.key !== 'Enter' || e.isTrusted !== true) return;
    e.preventDefault();
    post(e.target, true);
  }, true);
})();
''';

/// 答案面的打字答案占位填上比对结果：[typed] 只有属于这张卡（[SrsCardFace.cardId]）才用，
/// 否则按没打字处理（只显示期望答案，与 Anki 一致）。问题面 / 没有占位的卡原样返回。
SrsCardFace srsFaceWithTypedAnswer(
  SrsCardFace face,
  ({String cardId, String text})? typed,
) {
  if (!face.showingAnswer || !ankiHasTypeAnswerSlot(face.bodyHtml)) {
    return face;
  }
  final String text = typed != null && typed.cardId == face.cardId
      ? typed.text
      : '';
  return face.withBody(ankiFillTypeAnswer(face.bodyHtml, text));
}

/// 打字答案的出厂样式（与 Anki 相同的类名与配色；卡片 CSS 在后面，可以覆盖）。
const String kSrsTypeAnswerCss =
    '#$kAnkiTypeAnswerInputId.fushi-typeans-input{width:100%;box-sizing:border-box;'
    'font:inherit;padding:6px 8px;}'
    'code#$kAnkiTypeAnswerInputId{font-family:inherit;white-space:pre-wrap;}'
    '.typeGood{background:#afa;color:black;}'
    '.typeBad{background:#faa;color:black;}'
    '.typeMissed{background:#ccc;color:black;}';

/// 卡面外壳页：只在 WebView 创建（以及 renderer 死亡重建）时加载一次，内容随后由
/// [srsCardSetCardScript] / [srsCardSetThemeScript] 原地换。
@visibleForTesting
///
/// [bridgeScript]：卡面键盘桥的 token 表（[srsCardBridgeKeysScript]），排在一切卡片内容之前，
/// 连同按键取证脚本（[kSrsCardKeyDiagScript]）。
///
/// 外壳不自带 `<base>`：它由卡面拦截器挂在媒体前缀本身上供给（[srsCardShellUrl]，
/// [srsCardShellResponse]），文档地址就是媒体目录（BUG-5950）。
String srsCardShellHtml({
  required String themeCss,
  required String classes,
  String bridgeScript = '',
}) {
  final String cls = classes.isEmpty ? 'card' : 'card $classes';
  return '<!doctype html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width, initial-scale=1">'
      // 用户激活判据最先装：要在任何卡片内容之前取下原生 getter（BUG-5953）。
      '<script>$kSrsCardUserActivationScript</script>'
      '<script>$kSrsCardWindowOpenScript</script>'
      '${bridgeScript.isEmpty ? '' : '<script>$bridgeScript</script><script>$kSrsCardKeyDiagScript</script>'}'
      '<style>html,body{margin:0;padding:0;}'
      'body{padding:16px;box-sizing:border-box;}</style>'
      '<style id="fushi-theme-css">$themeCss</style>'
      '<style>$kSrsCardMediaCss</style>'
      '<script>$kSrsCardMediaScript</script>'
      '<script>$kSrsCardVisibleSoundsScript</script>'
      // 自动播放闸门要在卡片内容与卡片脚本之前装好（BUG-3546）；远程音频的取回助手
      // 由闸门的 play() 包装调用（反馈 ffWC0TPq1I）。
      '<script>$kSrsCardRemoteAudioScript</script>'
      '<script>$kSrsCardAutoplayGateScript</script>'
      '<style>$kSrsTypeAnswerCss</style>'
      '<script>$kSrsTypeAnswerScript</script>'
      // 样式注册表的两个锚点：模板 / 笔记类型 CSS 在前，卡片正文里抽出的样式在后
      // （与它们原本在文档里的先后一致）。
      '<style id="fushi-css-tpl"></style><style id="fushi-css-body"></style>'
      '<script>$kSrsCardDictStyleScript</script>'
      '<script>$kSrsVisualViewportPinScript</script>'
      '<script>$kSrsCardShellScript</script>'
      '</head><body class="$cls"><div id="fushi-card-root" class="$cls">'
      '<div id="qa"></div></div></body></html>';
}

/// 把 Dart 字符串变成 JS 字符串字面量（JSON 子集；U+2028 / U+2029 也转义，
/// 老引擎里它们在字符串字面量中是非法换行）。
String _jsString(String s) =>
    jsonEncode(s).replaceAll(' ', r' ').replaceAll(' ', r' ');

/// 换卡调用：[styleRefs] 是这张卡用到的样式哈希（须已经 [srsCardDefineCssScript] 过）。
/// 参数全部 JSON 编码，卡面内容里的引号 / 反斜杠 / `</script>` 都不会逃出字面量。
@visibleForTesting
String srsCardSetCardScript({
  required List<String> styleRefs,
  required String bodyHtml,
  required String classes,
  String lang = '',
}) =>
    'window.__fushiSrsSetCard(${jsonEncode(styleRefs)},${_jsString(bodyHtml)},'
    '${_jsString(classes)},${_jsString(lang)});';

/// 一次下发的整段调用：外壳不在返回 `false`；各步依次执行、各自兜住异常（换主题出错
/// 不能把换卡也拦下，否则卡面停在外壳底色、什么都不报，BUG-3579），全部成功返回 `true`，
/// 有步骤抛错返回错误文本（宿主据此留痕）。
@visibleForTesting
String srsCardFaceCallsScript(List<String> steps) {
  final StringBuffer out = StringBuffer(
    '(function(){if(typeof window.__fushiSrsSetCard!=="function")'
    'return false;var errs=[];',
  );
  for (final String step in steps) {
    out.write(
      'try{$step}catch(e){errs.push(String(e&&e.stack||e).slice(0,500));}',
    );
  }
  out.write('return errs.length?errs.join("\\n"):true;})()');
  return out.toString();
}

/// 往外壳的样式注册表里登记一段样式（同一哈希只登记一次）。
@visibleForTesting
String srsCardDefineCssScript(SrsCardStyle style) =>
    'window.__fushiSrsDefineCss(${_jsString(style.hash)},'
    '${_jsString(style.kind)},${_jsString(style.css)});';

/// 卡面的一段样式（注册表的一项）。[kind]：`t` = 模板 / 笔记类型 CSS，`d` = 卡片正文里的
/// `<style>`（多是 Yomitan 导出释义带的词典样式）。
@immutable
class SrsCardStyle {
  const SrsCardStyle({
    required this.hash,
    required this.kind,
    required this.css,
  });

  factory SrsCardStyle.of(String kind, String css) =>
      SrsCardStyle(hash: srsCardStyleHash(css), kind: kind, css: css);

  final String hash;
  final String kind;
  final String css;
}

final Map<String, String> _styleHashMemo = <String, String>{};

/// 样式内容哈希（sha1 前 16 位十六进制）；最近用过的样式记住结果，同一份 CSS 不重复算。
String srsCardStyleHash(String css) {
  final String? hit = _styleHashMemo.remove(css);
  final String hash =
      hit ?? sha1.convert(utf8.encode(css)).toString().substring(0, 16);
  _styleHashMemo[css] = hash;
  if (_styleHashMemo.length > 64) {
    _styleHashMemo.remove(_styleHashMemo.keys.first);
  }
  return hash;
}

/// `<style>` 开始标签里 `<style` 之后、`>` 之前的部分：空，或只有 `type="text/css"`。
final RegExp _plainStyleAttrs = RegExp(
  r'''^\s*(type\s*=\s*["']?text/css["']?\s*)?$''',
  caseSensitive: false,
);

final Map<String, ({String body, List<String> styles})> _extractMemo =
    <String, ({String body, List<String> styles})>{};

/// 小容量 LRU 记忆：键 → 值，命中挪到最新，超出 [cap] 丢最旧。
T _memo<T>(
  Map<String, T> memo,
  String key,
  T Function() compute, {
  int cap = 16,
}) {
  final T? hit = memo.remove(key);
  final T value = hit ?? compute();
  memo[key] = value;
  if (memo.length > cap) memo.remove(memo.keys.first);
  return value;
}

final Map<String, String> _localizedCssMemo = <String, String>{};
final Map<String, ({String body, List<String> styles})> _preparedBodyMemo =
    <String, ({String body, List<String> styles})>{};

/// 卡片正文的整套预处理（媒体引用改写 → 抽 `<style>`），按（URL 前缀 + 正文）记忆：
/// 复习页每次重建、换主题 / 外观、预取的下一张都会重新构造文档，同一面卡不重复跑
/// 几十 KB 的正则改写。
({String body, List<String> styles}) srsPrepareCardBody(
  String html,
  String mediaUrlPrefix,
) => _memo(
  _preparedBodyMemo,
  '$mediaUrlPrefix\u0000$html',
  () => srsExtractCardStyles(
    srsLocalizeCardHtml(html, urlPrefix: mediaUrlPrefix),
  ),
);

/// 把卡片 HTML 里的 `<style>` 块抽出来（正文里不再带样式，样式进注册表）。
///
/// 只抽不带属性（或只有 `type="text/css"`）的块：带 `media` 等属性的原样留在正文里。
/// `<script>` 里的文字不碰。同一段样式在一张卡里出现多次只留一份。结果按 HTML 内容缓存
/// （最近 16 张）：预取的下一张、问题面与答案面共用的释义都不重复抽。
({String body, List<String> styles}) srsExtractCardStyles(String html) {
  if (!html.contains('<style') && !html.contains('<STYLE')) {
    return (body: html, styles: const <String>[]);
  }
  final ({String body, List<String> styles})? hit = _extractMemo.remove(html);
  if (hit != null) {
    _extractMemo[html] = hit;
    return hit;
  }
  final List<String> styles = <String>[];
  // 按 HTML 语境找 `<style>` 元素（BUG-5949）：脚本里、注释里的 `<style>` 字样不算，注释里写着
  // 字面 `<script>` 也不会把后面真正的样式块吞进「脚本」里。
  final String body = srsRewriteHtml(
    html,
    rawElement: (String tag, String openTag, String css, bool closed) {
      if (tag != 'style' || !closed || !openTag.endsWith('>')) return null;
      final String attrs = openTag.substring(6, openTag.length - 1);
      if (!_plainStyleAttrs.hasMatch(attrs)) return null;
      if (css.trim().isNotEmpty && !styles.contains(css)) styles.add(css);
      return '';
    },
  );
  final ({String body, List<String> styles}) out = (
    body: body,
    styles: List<String>.unmodifiable(styles),
  );
  _extractMemo[html] = out;
  if (_extractMemo.length > 16) _extractMemo.remove(_extractMemo.keys.first);
  return out;
}

/// 换主题调用。
@visibleForTesting
String srsCardSetThemeScript({
  required String themeCss,
  required String classes,
}) =>
    'window.__fushiSrsSetTheme(${_jsString(themeCss)},${_jsString(classes)});';

/// 外壳当前该显示的东西：主题部分与卡片部分分开比对，各自只在变了时下发。
@immutable
class SrsCardFaceDocument {
  const SrsCardFaceDocument({
    required this.themeCss,
    required this.classes,
    required this.cardId,
    required this.showingAnswer,
    required this.cardCss,
    required this.bodyHtml,
    this.lang = '',
    this.bodyStyles = const <String>[],
    this.autoplayMedia = true,
    this.hostScript = '',
    this.bridgeScript = '',
    this.mediaUrlPrefix,
  });

  /// 由一面卡与主题算出（媒体引用改写在这里做；`lang` 挂到外壳的 `#qa` 上，不包裹正文）。
  factory SrsCardFaceDocument.of(
    SrsCardFace face, {
    required bool dark,
    required Color? background,
    required Color foreground,
    required Color accent,
    required Color onAccent,
    required String mediaUrlPrefix,
    required bool themedScrollbar,
    String appearanceCss = '',
    String appearanceClasses = '',
    String hostScript = '',
  }) {
    final ({String body, List<String> styles}) prepared = srsPrepareCardBody(
      face.bodyHtml,
      mediaUrlPrefix,
    );
    return SrsCardFaceDocument(
      mediaUrlPrefix: mediaUrlPrefix,
      hostScript: hostScript,
      bridgeScript: srsCardBridgeKeysScript(
        face.bridgeKeys,
        popupKeys: face.popupBridgeKeys,
      ),
      themeCss: srsCardThemeCss(
        dark: dark,
        background: background,
        foreground: foreground,
        accent: accent,
        onAccent: onAccent,
        themedScrollbar: themedScrollbar,
        appearanceCss:
            (face.pageZoom == null
                ? appearanceCss
                : '${appearanceCss}html{zoom:${face.pageZoom!.toStringAsFixed(4)};}') +
            face.hostCss,
      ),
      classes: srsCardHostClasses(
        dark: dark,
        appearanceClasses: <String>[
          appearanceClasses,
          face.layout.hostClass,
        ].where((String c) => c.isNotEmpty).join(' '),
      ),
      cardId: face.cardId,
      showingAnswer: face.showingAnswer,
      cardCss: _memo(
        _localizedCssMemo,
        '$mediaUrlPrefix\u0000${face.css}',
        () => srsLocalizeCardCss(face.css, urlPrefix: mediaUrlPrefix),
      ),
      bodyHtml: prepared.body,
      lang: face.languageCode?.trim() ?? '',
      bodyStyles: prepared.styles,
      autoplayMedia: face.autoplayMedia,
    );
  }

  final String themeCss;
  final String classes;
  final String cardId;
  final bool showingAnswer;

  /// 卡面媒体 URL 前缀：正文静态引用改写用它（与外壳所在的 [srsCardShellUrl] 同一前缀）。
  /// null = 本平台缺省（[srsCardMediaUrlPrefix]）。
  final String? mediaUrlPrefix;

  /// 笔记类型 CSS（媒体引用已改写）。
  final String cardCss;

  /// 正文 HTML（`<style>` 已抽走，见 [srsExtractCardStyles]）。原样作为外壳 `#qa` 的直接
  /// 子节点（Anki reviewer 的 DOM 契约），不再包 `<div lang>`。
  final String bodyHtml;

  /// 卡面 `lang`（挂在外壳的 `#qa` 上；空 = 不标）。
  final String lang;

  /// 正文里抽出的样式块（文档顺序）。
  final List<String> bodyStyles;

  /// 见 [SrsCardFace.autoplayMedia]。
  final bool autoplayMedia;

  /// 这一面的标记（[srsCardFaceMediaToken]），页面上报可见发音时带回。
  String get mediaToken =>
      srsCardFaceMediaToken(cardId: cardId, showingAnswer: showingAnswer);

  /// 随主题下发、先于 `__fushiSrsSetTheme` 执行的宿主脚本（幂等定义；空 = 不下发）：设计系统
  /// 样式覆盖的判定脚本、Fushi 卡片的例句翻译模糊脚本。开关关着时外壳里连脚本都没有（零注入）。
  final String hostScript;

  /// 卡面的键盘桥脚本（写进外壳 `<head>`，见 [srsCardShellHtml]）。
  final String bridgeScript;

  /// 这张卡用到的全部样式（注册表项）：笔记类型 CSS 在前，正文样式在后。
  List<SrsCardStyle> get styles => <SrsCardStyle>[
    if (cardCss.isNotEmpty) SrsCardStyle.of('t', cardCss),
    for (final String css in bodyStyles) SrsCardStyle.of('d', css),
  ];

  /// 在一个全新的外壳里显示这张卡的完整调用串（登记全部样式 + 换卡）。
  @visibleForTesting
  String get fullCardScript {
    final List<SrsCardStyle> all = styles;
    return <String>[
      for (final SrsCardStyle st in all) srsCardDefineCssScript(st),
      srsCardSetAutoplayScript(autoplay: autoplayMedia),
      srsCardSetFaceTokenScript(mediaToken),
      srsCardSetCardScript(
        styleRefs: <String>[for (final SrsCardStyle st in all) st.hash],
        bodyHtml: bodyHtml,
        classes: classes,
        lang: lang,
      ),
    ].join();
  }

  String get _themeKey => '$themeCss\u0000$classes\u0000${hostScript.length}';

  /// 换了卡（哪怕正文一字不差）也要重放：滚回顶部、重跑卡片脚本。夜间类名与外观
  /// （变量、类名、字体）都不在里面：只换主题 / 外观时走 `__fushiSrsSetTheme`，不重跑
  /// 卡片脚本。
  /// 自动播放开关也在里面：复习中改了牌组设置，当前这一面按新开关重放（刚打开 →
  /// 片段按新设置自己播一次；刚关掉 → 重放时停掉正在播的媒体），与宿主侧
  /// `[sound:]` 的处理一致。
  String get _cardKey =>
      '$cardId\u0000$showingAnswer\u0000$autoplayMedia\u0000$lang\u0000'
      '${styles.map((SrsCardStyle s) => s.hash).join(',')}\u0000$bodyHtml';

  String get shellHtml => srsCardShellHtml(
    themeCss: themeCss,
    classes: classes,
    bridgeScript: bridgeScript,
  );
}

/// 外壳与「该显示什么」之间的同步：外壳就绪（首次 onLoadStop）前只记下最后一次
/// 内容，就绪后一次下发；之后主题 / 卡片各自变了才下发对应调用。WebView 无关，
/// 单测直接驱动。
@visibleForTesting
class SrsCardFaceSync {
  SrsCardFaceSync({required this.evaluate, required this.reloadShell});

  /// 在外壳里执行一段 JS，返回其值（平台视图没了返回 null）。
  final Future<Object?> Function(String source) evaluate;

  /// 外壳没了（卡片里的链接把页面导航走了）时重新加载外壳。
  final void Function() reloadShell;

  bool _ready = false;
  SrsCardFaceDocument? _wanted;
  String? _appliedTheme;
  String? _appliedCard;
  int _generation = 0;
  bool _reloadedShell = false;

  /// 当前外壳的样式注册表里已有的哈希（外壳重载 / renderer 重建时清空、整份重放）。
  final Set<String> _definedStyles = <String>{};

  /// 当前外壳已登记的样式哈希（测试观察用）。
  @visibleForTesting
  Set<String> get definedStyles => Set<String>.unmodifiable(_definedStyles);

  bool get shellReady => _ready;

  /// 当前该显示的内容（外壳没就绪时排队，只留最后一次）。
  void update(SrsCardFaceDocument document) {
    _wanted = document;
    _flush();
  }

  /// 新的平台视图 / renderer 重建 / 页面被导航走：外壳要重新加载，已下发的都作废。
  void detach() {
    _ready = false;
    _appliedTheme = null;
    _appliedCard = null;
    _definedStyles.clear();
    _generation++;
  }

  /// 一次加载完成（onLoadStop）：外壳就绪，把当前内容整份下发一次。
  void shellLoaded() {
    detach();
    _ready = true;
    _flush();
  }

  void _flush() {
    final SrsCardFaceDocument? doc = _wanted;
    if (!_ready || doc == null) return;
    final List<String> steps = <String>[];
    final Set<String> defining = <String>{};
    final String themeKey = doc._themeKey;
    final String cardKey = doc._cardKey;
    if (themeKey != _appliedTheme) {
      steps.add(
        doc.hostScript +
            srsCardSetThemeScript(themeCss: doc.themeCss, classes: doc.classes),
      );
    }
    if (cardKey != _appliedCard) {
      final List<SrsCardStyle> styles = doc.styles;
      final StringBuffer card = StringBuffer();
      for (final SrsCardStyle st in styles) {
        if (_definedStyles.contains(st.hash) || !defining.add(st.hash)) {
          continue;
        }
        card.write(srsCardDefineCssScript(st));
      }
      // 开关先于换卡下发：新内容插入、卡片脚本重放时闸门已是这张卡的设置。
      card.write(srsCardSetAutoplayScript(autoplay: doc.autoplayMedia));
      // 「这是哪一面」先于换卡下发：页面上报可见发音时带回（见 [SrsCardFace.onVisibleSounds]）。
      card.write(srsCardSetFaceTokenScript(doc.mediaToken));
      steps.add(card.toString());
      steps.add(
        srsCardSetCardScript(
          styleRefs: <String>[for (final SrsCardStyle st in styles) st.hash],
          bodyHtml: doc.bodyHtml,
          classes: doc.classes,
          lang: doc.lang,
        ),
      );
    }
    if (steps.isEmpty) return;
    _appliedTheme = themeKey;
    _appliedCard = cardKey;
    _definedStyles.addAll(defining);
    final int generation = ++_generation;
    void invalidate() {
      // 同一代之后没有新下发时才作废：下次 update / 外壳就绪整份重发。
      if (generation != _generation) return;
      _appliedTheme = null;
      _appliedCard = null;
      _definedStyles.removeAll(defining);
    }

    unawaited(
      evaluate(srsCardFaceCallsScript(steps)).then(
        (Object? result) {
          if (generation != _generation) return;
          if (result == true) {
            _reloadedShell = false;
          } else if (result == false) {
            // 页面已不是外壳（被卡片链接导航走了）：重载外壳一次，onLoadStop 后重放。
            if (_reloadedShell) return;
            _reloadedShell = true;
            detach();
            reloadShell();
          } else if (result is String) {
            // 某一步在页内抛错（其余步骤照常执行，见 [srsCardFaceCallsScript]）：留痕。
            ErrorLogService.instance.log(
              'SrsWebCardFace.setCard',
              StateError(result),
              StackTrace.current,
            );
          } else {
            // 调用整体没执行（平台视图没了 / 脚本没能运行，Windows 上页内顶层异常也是
            // null）：这一份没有上屏，不能当作已下发。
            ErrorLogService.instance.log(
              'SrsWebCardFace.setCard',
              StateError('card face calls returned $result'),
              StackTrace.current,
            );
            invalidate();
          }
        },
        onError: (Object e, StackTrace stack) {
          ErrorLogService.instance.log('SrsWebCardFace.setCard', e, stack);
          invalidate();
        },
      ),
    );
  }
}

/// 卡面 `[sound:]` 的播放实现（测试覆写）。参数是本地文件路径；返回是否开始播放。
typedef SrsSoundPlayer = Future<bool> Function(String path);

/// 生产实现：app 共用的 just_audio 播放器（串行化激活，见 [DesktopAudioPlayback]），
/// 音量取开播那一刻的 [srsReviewVolumeProvider]。
final Provider<SrsSoundPlayer> srsSoundPlayerProvider =
    Provider<SrsSoundPlayer>(
      (Ref ref) =>
          (String path) => DesktopAudioPlayback.playFile(
            path,
            volume: ref.read(srsReviewVolumeProvider),
          ),
    );

/// 卡面发音键在没有宿主播放序列（[SrsCardFace.onPlayAudio]）时的落地，三套卡面共用：媒体库里
/// 找 [name] 直接播，找不到就提示。[logTag] 是取媒体库失败时记日志用的来源名。
Future<void> srsPlayCardSoundFile(
  WidgetRef ref,
  String name, {
  required String logTag,
}) async {
  SrsMediaStore? store;
  try {
    store = await ref.read(srsMediaStoreProvider.future);
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log(logTag, e, stack);
  }
  // 朗读键：用户点的，合成失败带原因提示（srs_card_tts_audio.dart 已上报），不再报「缺文件」。
  final SrsTtsResolution tts = await srsResolveTtsSound(
    ref.read(srsCardTtsAudioProvider),
    store,
    name,
    manual: true,
  );
  if (tts.isTts) {
    final File? made = tts.file;
    if (made != null) await ref.read(srsSoundPlayerProvider)(made.path);
    return;
  }
  final File? file = store?.resolve(name);
  if (file == null || !await file.exists()) {
    FushiToast.show(msg: t.srs_media_missing(name: name));
    return;
  }
  await ref.read(srsSoundPlayerProvider)(file.path);
}

/// 原生卡面（[SelectionArea]）的选区上报，两套原生卡面共用：复习时编辑把选中的文字交给宿主
/// （没有序号；整页清空选区不报）。宿主没接 [SrsCardFace.onEditSelection] 时返回 null。
ValueChanged<SelectedContent?>? srsCardSelectionReporter(SrsCardFace face) {
  final void Function(SrsCardSelection selection)? report =
      face.onEditSelection;
  if (report == null) return null;
  return (SelectedContent? content) {
    final String text = content?.plainText ?? '';
    if (text.trim().isEmpty) return;
    report(SrsCardSelection(text));
  };
}

/// 卡面媒体请求的响应：[store] 里按名字取字节；不是卡面媒体 URL 时返回 null。
///
/// [aliases]：笔记类型的运行时媒体别名（BUG-5950）。请求名命中别名先取别名指向的内容名——
/// 别名属于这张卡自己的笔记类型，媒体库里碰巧同名的文件可能是别的牌组的；没命中再按原名取。
/// MIME 按请求名判断（内容名与原名扩展名相同）。
///
/// [range]：请求的 `Range` 头（BUG-5956，[srsReadMediaRange]）。有就按范围答 `206` / `416`，
/// 没有答 `200` 整份；两种都带 `Accept-Ranges: bytes`，音视频才能拖进度条。回不了状态码的平台
/// （iOS / macOS 的自定义 scheme）传 null。
@visibleForTesting
Future<WebResourceResponse?> srsCardMediaResponse(
  Uri url,
  SrsMediaStore? store, {
  SrsMediaAliases aliases = SrsMediaAliases.empty,
  String? range,
}) async {
  final String? name = srsMediaNameFromUrl(url);
  if (name == null) return null;
  final File? file = await _srsCardMediaFile(store, name, aliases);
  final SrsMediaRangeReply? reply = file == null
      ? null
      : await _readMediaReply(file, range);
  if (reply == null) {
    return webViewEmptyResponse(
      contentType: 'text/plain',
      statusCode: 404,
      reasonPhrase: 'Not Found',
      headers: const <String, String>{'Access-Control-Allow-Origin': '*'},
    );
  }
  return webViewResponse(
    contentType: srsMediaMimeType(name),
    statusCode: reply.statusCode,
    reasonPhrase: reply.reasonPhrase,
    headers: <String, String>{
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'private, max-age=3600',
      ...reply.headers,
    },
    data: reply.bytes,
  );
}

/// 别名指向的内容名优先，再按原名；不存在 / 名字不安全返回 null。
Future<File?> _srsCardMediaFile(
  SrsMediaStore? store,
  String name,
  SrsMediaAliases aliases,
) async {
  if (store == null) return null;
  final String? aliased = aliases.storedNameOf(name);
  for (final String candidate in <String>[?aliased, name]) {
    final File? file = store.resolve(candidate);
    if (file != null && await file.exists()) return file;
  }
  return null;
}

/// 读媒体文件；读的途中文件没了（被清理 / 换掉）按不存在处理。
Future<SrsMediaRangeReply?> _readMediaReply(File file, String? range) async {
  try {
    return await srsReadMediaRange(file, range: range);
  } on FileSystemException {
    return null;
  }
}

/// 卡面字体请求的响应：路径必须在 [fontRoot]（app 字体库目录）之内、在当前外观引用的
/// [whitelist] 里、文件存在且文件头是字体魔数，否则 404。不是卡面字体 URL 时返回 null。
@visibleForTesting
Future<WebResourceResponse?> srsCardFontResponse(
  Uri url, {
  required String? fontRoot,
  required Set<String> whitelist,
}) async {
  final String? requested = srsFontPathFromUrl(url);
  if (requested == null) return null;
  Uint8List? bytes;
  if (fontRoot != null) {
    final String? safe = ReaderCustomFontCss.safeFontPath(
      requested,
      allowedRoots: <String>[fontRoot],
    );
    if (safe != null && whitelist.contains(p.canonicalize(safe))) {
      try {
        final File file = File(safe);
        if (file.existsSync()) {
          final Uint8List data = await file.readAsBytes();
          if (isValidFontData(data)) bytes = data;
        }
      } on FileSystemException {
        bytes = null;
      }
    }
  }
  if (bytes == null) {
    return webViewEmptyResponse(
      contentType: 'text/plain',
      statusCode: 404,
      reasonPhrase: 'Not Found',
      headers: const <String, String>{'Access-Control-Allow-Origin': '*'},
    );
  }
  return webViewResponse(
    contentType: srsMediaMimeType(requested),
    statusCode: 200,
    reasonPhrase: 'OK',
    headers: const <String, String>{
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'private, max-age=3600',
    },
    data: bytes,
  );
}

/// 笔顺数据请求的响应：[library] 里有这个字就回 KanjiVG 原文，否则 404（模板脚本据此
/// 不画这一格；数据没下好时由原生侧 / 设置页起下载，WebView 这里不触发下载）。
@visibleForTesting
Future<WebResourceResponse> srsKanjiVgResponse(
  String kanji,
  KanjiStrokeLibrary library,
) async {
  final Uint8List? bytes = await library.svgBytes(kanji);
  if (bytes == null) {
    return webViewEmptyResponse(
      contentType: 'text/plain',
      statusCode: 404,
      reasonPhrase: 'Not Found',
      headers: const <String, String>{'Access-Control-Allow-Origin': '*'},
    );
  }
  return webViewResponse(
    contentType: 'image/svg+xml',
    statusCode: 200,
    reasonPhrase: 'OK',
    headers: const <String, String>{
      'Access-Control-Allow-Origin': '*',
      'Cache-Control': 'private, max-age=86400',
    },
    data: bytes,
  );
}

/// 本平台固定的卡面源（[SrsCardOrigin]）：Android / Windows 拦 `https://srs.local/`，iOS / macOS
/// 走自定义 scheme。Linux 为 null：每个卡面向本机回环服务登记自己的源
/// （[SrsCardLoopbackServer]，BUG-5964——WPE 的媒体管线不认自定义 scheme）。
///
/// 外壳挂在源的媒体前缀上（[SrsCardOrigin.shellUrl]），由卡面自己的供给逻辑给出
/// （[srsCardShellResponse]），不走 `loadData`：文档地址即媒体目录，卡片脚本运行时拼的相对名、
/// `#锚点`、`location.href = '#x'`、SVG `url(#id)` 都与 Anki 从媒体文件夹出卡时一样解析
/// （BUG-5950）。`loadData` 的 baseUrl 做不到五端一致：Windows WebView2 的实现
/// （NavigateToString）把它丢掉，文档停在 about:blank；拿 `<base>` 补又会让 fragment 引用解析到
/// 媒体域、把外壳导航走。
///
/// 源与传输方式只由宿主平台一个判据推出（[srsCardOriginFor]，读 [hostPlatform]，测试经
/// `debugHostPlatformOverride` 显式指定平台）：以前「是不是 Linux」读 [hostPlatform]、「走不走
/// 自定义 scheme」读 `dart:io` 的 `Platform`，两半各问各的，测试指定了平台也只换掉一半。
SrsCardOrigin? get srsCardPlatformOrigin => srsCardOriginFor(hostPlatform);

/// [platform] 上卡面的固定源（Linux 为 null，见 [srsCardPlatformOrigin]）。
SrsCardOrigin? srsCardOriginFor(HostPlatform platform) => switch (platform) {
  HostPlatform.linux => null,
  HostPlatform.ios || HostPlatform.macos => SrsCardOrigin.customScheme,
  HostPlatform.android || HostPlatform.windows => SrsCardOrigin.interceptHttps,
};

/// 外壳页的响应（[SrsCardOrigin.shellUrl] 上供给）。不缓存：外壳随主题 / 平台视图重建而变。
@visibleForTesting
Future<WebResourceResponse> srsCardShellResponse(String html) =>
    webViewResponse(
      contentType: 'text/html',
      contentEncoding: 'utf-8',
      statusCode: 200,
      reasonPhrase: 'OK',
      headers: const <String, String>{'Cache-Control': 'no-store'},
      data: Uint8List.fromList(utf8.encode(html)),
    );

/// Service Worker 脚本请求（`Service-Worker: script`，键不分大小写）。卡面文档有真实 origin
/// （[SrsCardOrigin.shellUrl]）后，注册得上的 SW 能截获之后的请求、绕过拦截器；卡面不供给 SW 脚本
/// （网关同时关掉 `navigator.serviceWorker.register`，BUG-5962）。
@visibleForTesting
bool srsIsServiceWorkerScriptRequest(Map<String, String>? headers) {
  if (headers == null) return false;
  for (final MapEntry<String, String> e in headers.entries) {
    if (e.key.toLowerCase() == 'service-worker' &&
        e.value.trim().toLowerCase() == 'script') {
      return true;
    }
  }
  return false;
}

/// 卡面拒供的请求：`403` 空响应（返回 null 会让 WebView 去真网络取）。
@visibleForTesting
WebResourceResponse srsCardRefusedResponse() => webViewEmptyResponse(
  contentType: 'text/plain',
  contentEncoding: 'utf-8',
  statusCode: 403,
  reasonPhrase: 'Forbidden',
);

/// [srsCardFaceDocumentFor] 的输入（卡面 State 据此判断文档要不要重算）。字符串字段按值比
/// （同一张卡的正文是同一个对象，`==` 先比引用）；主题 / 外观按各自的 `==`；字体链按引用
/// （provider 换链才换列表）。
@immutable
class SrsCardFaceDocumentInputs {
  const SrsCardFaceDocumentInputs({
    required this.face,
    required this.theme,
    required this.appearance,
    required this.labels,
    required this.fonts,
    required this.fontRoot,
    required this.mediaUrlPrefix,
  });

  final SrsCardFace face;
  final ThemeData theme;
  final SrsCardAppearance appearance;
  final SrsCardLabels labels;
  final List<Map<String, dynamic>> fonts;
  final String? fontRoot;

  /// 卡面源的媒体前缀（[SrsCardOrigin.mediaPrefix]）：正文媒体引用与字体地址都按它改写。
  final String mediaUrlPrefix;

  @override
  bool operator ==(Object other) {
    if (other is! SrsCardFaceDocumentInputs) return false;
    final SrsCardFace a = face, b = other.face;
    return a.cardId == b.cardId &&
        a.showingAnswer == b.showingAnswer &&
        a.fushiCard == b.fushiCard &&
        a.layout == b.layout &&
        a.pageZoom == b.pageZoom &&
        a.languageCode == b.languageCode &&
        a.bodyHtml == b.bodyHtml &&
        a.css == b.css &&
        a.hostCss == b.hostCss &&
        a.hostScript == b.hostScript &&
        // 复习中改牌组「自动播放」要立即重下发（BUG-3547）：不比它会命中旧文档。
        a.autoplayMedia == b.autoplayMedia &&
        identical(fonts, other.fonts) &&
        fontRoot == other.fontRoot &&
        mediaUrlPrefix == other.mediaUrlPrefix &&
        appearance == other.appearance &&
        labels.allDefinitions == other.labels.allDefinitions &&
        labels.frequency == other.labels.frequency &&
        labels.source == other.labels.source &&
        labels.showMore == other.labels.showMore &&
        labels.showHint == other.labels.showHint &&
        theme == other.theme;
  }

  @override
  int get hashCode => Object.hash(face.cardId, face.showingAnswer, theme);
}

/// 卡面 State 的文档缓存：输入 + 文档 + 外壳 HTML（外壳只在平台视图创建时用，懒算）。
class SrsCardFaceDocumentCache {
  SrsCardFaceDocumentCache(this.inputs, this.document);

  final SrsCardFaceDocumentInputs inputs;
  final SrsCardFaceDocument document;
  late final String shellHtml = document.shellHtml;
}

/// 预取到的下一张卡：提前把它的笔记类型样式与两面正文的预处理（媒体引用改写、抽 `<style>`、
/// 样式哈希）算进记忆表。真正显示时 [SrsCardFaceDocument.of] 全部命中，主 isolate 上只剩
/// 拼主题样式与下发。
void srsWarmCardFace({required String css, required List<String> bodies}) {
  // Linux 上每个卡面的源各不相同：按最近登记的卡面（复习页那一个）预取，没有就不预取。
  final String? prefix =
      srsCardPlatformOrigin?.mediaPrefix ??
      SrsCardLoopbackServer.instance.newestMediaPrefix;
  if (prefix == null) return;
  final String localizedCss = _memo(
    _localizedCssMemo,
    '$prefix\u0000$css',
    () => srsLocalizeCardCss(css, urlPrefix: prefix),
  );
  if (localizedCss.isNotEmpty) srsCardStyleHash(localizedCss);
  for (final String body in bodies) {
    for (final String style in srsPrepareCardBody(body, prefix).styles) {
      srsCardStyleHash(style);
    }
  }
}

/// 卡面是否自己铺底色：只有 Fushi 卡片用了自定义配色时铺它的 surface
/// （[SrsCardAppearance.paintsOwnSurface]）；跟随 app 主题时与页面背景同色，铺了只会盖住
/// 路由层的形状背景。原生卡面（`SrsFushiCardView`）、WebView 外壳 html/body 与模板 `.card`
/// 底色（[srsCardAppearanceCss]）共用这一条判据。
bool srsCardPaintsOwnSurface(SrsCardFace face, SrsCardAppearance appearance) =>
    face.fushiCard && appearance.paintsOwnSurface;

/// 一面卡在给定主题 / 外观下的外壳文档。外观设置只属于 Fushi 卡片
/// （[SrsCardFace.fushiCard]）：别的类型拿不到它的变量、类名、字体与自定义配色，按自身
/// HTML/CSS 原样渲染（与 Anki 一致）。
SrsCardFaceDocument srsCardFaceDocumentFor(
  SrsCardFace face, {
  required ThemeData theme,
  required SrsCardAppearance appearance,
  required SrsCardLabels labels,
  required String mediaUrlPrefix,
  required bool themedScrollbar,
  required String Function(String path) fontUrl,
  Iterable<Map<String, dynamic>> fonts = const <Map<String, dynamic>>[],
  String? fontRoot,
  String? kanjiVgBase,
}) {
  final bool dark = theme.brightness == Brightness.dark;
  final bool fushi = face.fushiCard;
  // 其它卡片类型的设计系统样式覆盖（关 = 零注入：不加样式、类名与脚本）。
  final bool skin = !fushi && appearance.designSkin;
  final ColorScheme scheme = fushi
      ? srsCardColorScheme(appearance, theme.colorScheme)
      : theme.colorScheme;
  return SrsCardFaceDocument.of(
    face,
    dark: dark,
    // 宿主默认不铺底：卡面透出复习页背景（路由层的形状背景）。只有 Fushi 卡用了自定义
    // 配色时才铺它的 surface（与页面背景不同色，是用户选的卡面底色）；其它卡片类型
    // 对齐 Anki，底色归卡片 CSS。
    background: srsCardPaintsOwnSurface(face, appearance)
        ? scheme.surface
        : null,
    foreground: scheme.onSurface,
    accent: scheme.primary,
    onAccent: scheme.onPrimary,
    mediaUrlPrefix: mediaUrlPrefix,
    themedScrollbar: themedScrollbar,
    appearanceCss: fushi
        ? srsCardAppearanceCss(
            appearance: appearance,
            appScheme: theme.colorScheme,
            tokens: SrsCardTokens.fromTheme(theme),
            dark: dark,
            labels: labels,
            fontUrl: fontUrl,
            fonts: fonts,
            fontRoot: fontRoot,
            kanjiVgBase: kanjiVgBase,
          )
        : skin
        ? srsCardDesignSkinCss(
            scheme: scheme,
            tokens: SrsCardTokens.fromTheme(theme),
          )
        : '',
    appearanceClasses: fushi
        ? <String>[
            srsCardAppearanceClasses(appearance),
            // 墨水屏：卡面注入的过渡瞬间到位（系统「减弱动态效果」走页内 prefers-reduced-motion）。
            if (theme.extension<FushiEinkTheme>()?.einkMode ?? false)
              kSrsCardNoMotionClass,
          ].where((String c) => c.isNotEmpty).join(' ')
        : skin
        ? kSrsDesignSkinClass
        : '',
    hostScript:
        (skin ? kSrsCardDesignSkinScript : '') +
        (fushi && appearance.showTranslation && appearance.blurTranslation
            ? kSrsCardTranslationBlurScript
            : '') +
        face.hostScript,
  );
}

/// 卡面标签文字（按 app 界面语言）。
SrsCardLabels srsCardLabels() => SrsCardLabels(
  allDefinitions: t.srs_card_label_all_definitions,
  frequency: t.srs_card_label_frequency,
  source: t.srs_card_label_source,
  showMore: t.srs_card_label_show_more,
  showHint: t.srs_card_label_show_hint,
);

/// WebView 卡面。保留同一个平台视图、外壳页只加载一次；换卡 / 翻面 / 换主题经
/// [SrsCardFaceSync] 原地换内容（对齐 Anki reviewer，不整页重载，不闪空帧）。
class SrsWebCardFace extends ConsumerStatefulWidget {
  const SrsWebCardFace({super.key, required this.face});

  final SrsCardFace face;

  /// 集成测试探针：当前卡面 WebView 的 controller（仅 debug / profile 注册，
  /// 卡面销毁时清空）。用于抓卡面像素与量换卡首帧耗时。
  @visibleForTesting
  static InAppWebViewController? debugController;

  /// 集成测试探针：[debugController] 那只卡面的能力秘密（BUG-5962，查它没漏进 DOM / 外壳 HTML）。
  @visibleForTesting
  static String? debugCapabilitySecret;

  /// 集成测试探针：卡面每个经拦截器供出的媒体 / 字体请求（URL、字节数、耗时毫秒）。
  @visibleForTesting
  static void Function(Uri url, int bytes, int ms)? debugMediaServed;

  @override
  ConsumerState<SrsWebCardFace> createState() => _SrsWebCardFaceState();
}

class _SrsWebCardFaceState extends ConsumerState<SrsWebCardFace>
    with StateResourceScope<SrsWebCardFace>
    implements SrsCardLookupSurface, PopupBodyWebViewProvider {
  InAppWebViewController? _controller;

  /// 键桥里弹窗动作的键（[SrsCardFace.popupBridgeKeys]）只在有可见查词弹窗时截获：
  /// 开关跟随登记处推进当前卡面文档（网关闭包的访问器接住），每次刷新键表后补推。
  late final DictionaryPopupKeyBridgeSync _popupKeySync =
      DictionaryPopupKeyBridgeSync(
        evaluate: (String source) async =>
            _controller?.evaluateJavascript(source: source),
      );

  /// 这面卡的源（[srsCardPlatformOrigin]）。Linux 上向回环服务登记好之前为 null：那之前不建
  /// 平台视图、不算文档（BUG-5964）。
  SrsCardOrigin? _origin = srsCardPlatformOrigin;

  /// Linux：这面卡在回环服务上的登记（销毁时注销）。
  SrsCardLoopbackRoute? _route;

  @override
  Object? get popupBodyWebViewId => _controller?.getViewId();

  /// 卡面查词（[SrsCardLookupScope] 给出；null = 这面卡不取词，如外观页预览、正面预热的
  /// 释义 WebView）。
  SrsCardLookupController? _lookup;

  /// 当前外壳里已装好指针脚本（取词 + 卡面手势；外壳重载 / renderer 重建后重装）。
  bool _lookupInstalled = false;

  /// 上一次下发给页面的卡面手势门控（null = 没下发过 / 外壳重载后作废）。
  String? _pushedGestureGate;

  /// 要不要装指针脚本：有查词作用域（取词）或宿主要卡面手势。
  bool get _wantsPointerScript =>
      _lookup != null || widget.face.onCardGesture != null;

  String _gestureGateScript() => srsCardGestureGateScript(
    widget.face.onCardGesture == null ? null : widget.face.gestureArming,
  );

  /// 平台视图创建失败后重建过一次（只重来一次，再失败只留痕）。
  bool _recreatedAfterFailure = false;
  int _creationAttempt = 0;

  /// 外壳主文档加载失败后重载过一次。
  bool _reloadedAfterLoadError = false;

  /// macOS 宿主侧悬停腿（页面收不到 mousemove，BUG-2508）。
  final ReaderHostHoverLookupGate _hostHover = ReaderHostHoverLookupGate();

  /// 卡面滑动的几何量在宿主侧按全局坐标量（页内坐标随卡面跟手平移而偏，见
  /// [SrsHostPointerTrack]）。
  final SrsHostPointerTrack _pointerTrack = SrsHostPointerTrack();

  /// 这只卡面 WebView 的秘密 handler 能力（BUG-5962）：敏感 handler 只以它的秘密名字注册，
  /// 秘密只在 [srsCardCapabilityScript] 的文档起始用户脚本闭包里。
  final WebViewBridgeCapability _capability = WebViewBridgeCapability();

  /// 取词脚本整段（选区脚本 + 卡面监听）只拼一次。
  static final String _lookupInstallScript = srsCardLookupInstallScript(
    ReaderSelectionScripts.source(),
  );

  late final SrsCardFaceSync _sync = SrsCardFaceSync(
    evaluate: (String source) async {
      final InAppWebViewController? controller = _controller;
      if (controller == null) return null;
      return controller.evaluateJavascript(source: source);
    },
    reloadShell: _reloadShell,
  );

  /// renderer 死亡处置：卡面是纯只读渲染，内容全在 [widget.face] 里，重建零损失；
  /// flush 只需丢掉报废的 controller，重建后 initialData 是外壳，onLoadStop 时
  /// [SrsCardFaceSync] 把当前这一面整份重放。
  late final WebViewDeathGuard _deathGuard = WebViewDeathGuard(
    surface: 'srs_card_face',
    flushBeforeRebuild: () async {
      _controller = null;
      _sync.detach();
    },
    afterRebuild: () {
      if (mounted) setState(() {});
    },
    // 死亡 / 重建进随反馈上传的诊断日志（缺省只 debugPrint，release 里看不到）。
    reporter: (String surface, String message) => ErrorLogService.instance
        .logDiagnostic('SrsWebCardFace.death', '$surface: $message'),
  );

  /// 这面卡报过几次「翻面键没被桥接走」（[kSrsCardKeyDiagScript]）；封顶免得刷满诊断日志。
  int _keyDiagReports = 0;
  static const int _kMaxKeyDiagReports = 5;

  /// 这面卡建过几次平台视图（正常一生只建一次；死亡重建 / 结构变动会再建）。
  int _viewsCreated = 0;

  /// 进程里此刻活着的卡面 WebView State 数（诊断用）。
  static int _liveFaces = 0;

  /// 平台视图建了第二次及以后时留一条诊断（含卡面身份与存活数）：卡面应当整段复习
  /// 复用同一个平台视图，反复重建就是卡顿与 `installLookup` 打进死通道的来源（O1yqRPUyut）。
  void _noteViewCreated() {
    _viewsCreated++;
    if (_viewsCreated == 1) return;
    ErrorLogService.instance.logDiagnostic(
      'SrsWebCardFace.lifecycle',
      'platform view created #$_viewsCreated for ${widget.face.cardId} '
          '(lookup=${_lookup != null}, liveFaces=$_liveFaces, '
          'epoch=${_deathGuard.epoch})',
    );
  }

  /// 上一次算文档用的输入与结果：复习页换一张卡要重建这面卡 4~5 次（忙碌态开 / 新卡 /
  /// 忙碌态关 / 补算预览），每次 didUpdateWidget 与 build 都要文档；输入没变就原样复用，
  /// 不再每次重拼主题样式、外壳 HTML 与几十 KB 的卡片键。
  SrsCardFaceDocumentCache? _docCache;

  /// 用户在这张卡问题面的打字框里打的字（[kSrsTypeAnswerScript] 上报）。只属于 [cardId]
  /// 那张卡：换卡、或同一张卡回到问题面时清掉。
  ({String cardId, String text})? _typed;

  /// 实际渲染的这一面：答案面有打字答案占位时，填进本卡打的字与期望答案的比对结果。
  SrsCardFace _effectiveFace() => srsFaceWithTypedAnswer(widget.face, _typed);

  void _onTypeAnswer(List<dynamic> arguments) {
    if (!mounted) return;
    final Object? text = arguments.isEmpty ? null : arguments.first;
    if (text is! String) return;
    final SrsCardFace face = widget.face;
    _typed = (cardId: face.cardId, text: text);
    final bool submit = arguments.length > 1 && arguments[1] == true;
    // 回车交卷 = 按「显示答案」键；只在这面卡的桥接键里有回车时（复习页）才转。
    if (submit && !face.showingAnswer && face.bridgeKeys.contains('Enter')) {
      face.onBridgeKey('Enter');
    }
  }

  /// 当前文档。只在源定下之后调（[_origin] 非 null，见 [_syncDocument]）。
  SrsCardFaceDocument _document(BuildContext context) {
    final SrsCardOrigin origin = _origin!;
    final SrsCardFaceDocumentInputs inputs = SrsCardFaceDocumentInputs(
      face: _effectiveFace(),
      theme: Theme.of(context),
      appearance: ref.read(srsCardAppearanceProvider),
      labels: srsCardLabels(),
      fonts: ref.read(srsCardFontsProvider),
      fontRoot: ref.read(srsCardFontRootProvider),
      mediaUrlPrefix: origin.mediaPrefix,
    );
    final SrsCardFaceDocumentCache? hit = _docCache;
    if (hit != null && hit.inputs == inputs) return hit.document;
    final SrsCardFaceDocument document = srsCardFaceDocumentFor(
      inputs.face,
      theme: inputs.theme,
      appearance: inputs.appearance,
      labels: inputs.labels,
      mediaUrlPrefix: inputs.mediaUrlPrefix,
      themedScrollbar: srsCardUsesThemedScrollbar,
      fontUrl: origin.fontUrl,
      fonts: inputs.fonts,
      fontRoot: inputs.fontRoot,
      kanjiVgBase: origin.kanjiVgBase,
    );
    _docCache = SrsCardFaceDocumentCache(inputs, document);
    return document;
  }

  Future<SrsMediaStore?> _mediaStore() async {
    try {
      return await ref.read(srsMediaStoreProvider.future);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsWebCardFace.mediaStore', e, stack);
      return null;
    }
  }

  /// [range] 是请求的 `Range` 头（只有拦 https 的平台给得到、也回得了 206，见
  /// [srsCardMediaResponse]）。
  Future<WebResourceResponse?> _intercept(Uri url, {String? range}) async {
    final void Function(Uri, int, int)? probe = SrsWebCardFace.debugMediaServed;
    if (probe == null) return _serve(url, range: range);
    final Stopwatch sw = Stopwatch()..start();
    final WebResourceResponse? r = await _serve(url, range: range);
    if (r != null) probe(url, r.data?.length ?? 0, sw.elapsedMilliseconds);
    return r;
  }

  /// 在 [SrsCardOrigin.shellUrl] 上供给的外壳页：当前文档的外壳（平台视图创建 / 重载外壳时
  /// 请求）。
  String _shellHtml() {
    final SrsCardFaceDocumentCache? cache = _docCache;
    if (cache != null) return cache.shellHtml;
    if (mounted && _origin != null) return _document(context).shellHtml;
    return srsCardShellHtml(themeCss: '', classes: '');
  }

  Future<WebResourceResponse?> _serve(Uri url, {String? range}) async {
    if (srsIsCardShellUrl(url)) return srsCardShellResponse(_shellHtml());
    if (srsFontPathFromUrl(url) != null) {
      return srsCardFontResponse(
        url,
        fontRoot: ref.read(srsCardFontRootProvider),
        // 只有 Fushi 卡片的卡面供给外观字体。
        whitelist: widget.face.fushiCard
            ? srsCardFontWhitelist(
                ref.read(srsCardFontsProvider),
                fontRoot: ref.read(srsCardFontRootProvider),
              )
            : const <String>{},
      );
    }
    final String? kanji = srsKanjiVgCharFromUrl(url);
    if (kanji != null) {
      return srsKanjiVgResponse(kanji, ref.read(kanjiStrokeLibraryProvider));
    }
    if (srsMediaNameFromUrl(url) == null) return null;
    return srsCardMediaResponse(
      url,
      await _mediaStore(),
      aliases: widget.face.mediaAliases,
      range: range,
    );
  }

  /// 卡面的一次资源请求：Service Worker 脚本拒供（BUG-5962），其余交 [_intercept]，按请求的
  /// `Range` 答。Android / Windows 的拦截器与 Linux 的回环服务（[SrsCardLoopbackServer]，[url]
  /// 已换成规范地址）共用。
  Future<WebResourceResponse?> _respond(
    Uri url,
    Map<String, String>? headers,
  ) async {
    if (srsIsServiceWorkerScriptRequest(headers)) {
      return srsCardRefusedResponse();
    }
    return _intercept(url, range: srsRangeHeaderOf(headers));
  }

  /// iOS / macOS 的自定义 scheme：插件的 [CustomSchemeResponse] 只有字节与类型（回的是不带
  /// 状态的 `URLResponse`），答不了 `206`，所以不看 `Range`、整份答——WebKit 的媒体栈拿到整份
  /// 资源后在内存里跳播（BUG-5956）。
  Future<CustomSchemeResponse?> _interceptCustomScheme(
    WebResourceRequest request,
  ) async {
    if (request.url.scheme != kSrsMediaScheme) return null;
    final WebResourceResponse? r = await _intercept(request.url);
    if (r == null || (r.statusCode ?? 200) != 200) return null;
    return CustomSchemeResponse(
      data: await webViewResponseBody(r),
      contentType: r.contentType ?? 'application/octet-stream',
      contentEncoding: r.contentEncoding ?? 'binary',
    );
  }

  /// Linux：向回环服务登记这面卡（BUG-5964），拿到源后再建平台视图、算文档。
  ///
  /// 只有登记本身（起服务、读写端口文件）包在 `try` 里：算文档要读外观等偏好，那一步的失败
  /// 不该被当成「回环服务起不来」吞掉记一笔日志。
  Future<void> _registerLoopback() async {
    final SrsCardLoopbackRoute route;
    try {
      route = await SrsCardLoopbackServer.instance.register(_respond);
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsWebCardFace.loopback', e, stack);
      return;
    }
    if (!mounted) {
      route.close();
      return;
    }
    setState(() {
      _route = route;
      _origin = route.origin;
    });
    _syncDocument();
  }

  /// 把当前文档交给 [_sync]（源还没定下时什么也不做，登记好后由 [_registerLoopback] 补上）。
  void _syncDocument() {
    if (!mounted || _origin == null) return;
    _sync.update(_document(context));
  }

  Future<void> _playSound(String name) =>
      srsPlayCardSoundFile(ref, name, logTag: 'SrsWebCardFace.mediaStore');

  @override
  void initState() {
    super.initState();
    // BUG-5968 / BUG-5604：弹窗键开关挂在进程级的弹窗登记处上，建好即登记撤销。
    onTeardown(_popupKeySync.dispose);
    _attachPageWindow(widget.face.pageWindow);
    _liveFaces++;
    if (_origin == null) unawaited(_registerLoopback());
    // 外观改动（定制页里拖滑块 / 切开关）即时下发：只换主题部分，卡片脚本不重跑。
    ref.listenManual<SrsCardAppearance>(srsCardAppearanceProvider, (_, _) {
      _syncDocument();
    });
    // 字体库里「复习卡片」用途的字体变了（换序 / 增删 / 下载完成）：同样只换主题部分。
    ref.listenManual<List<Map<String, dynamic>>>(srsCardFontsProvider, (_, _) {
      _syncDocument();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDocument();
    final SrsCardLookupController? lookup = SrsCardLookupScope.of(context);
    if (!identical(lookup, _lookup)) {
      _lookup?.unregister(this);
      _lookup = lookup;
      lookup?.register(this);
      final InAppWebViewController? controller = _controller;
      if (controller != null && _sync.shellReady) {
        unawaited(_installLookup(controller));
      }
    }
  }

  // ---------------------------------------------------------------- 窗口态（BUG-4038）

  void _attachPageWindow(SrsPageWindowLink? link) {
    if (link == null) {
      onTeardown(() {}, slot: #pageWindow);
      return;
    }
    link._apply = _applyPageWindow;
    onTeardown(() {
      if (link._apply == _applyPageWindow) link._apply = null;
    }, slot: #pageWindow);
  }

  void _detachPageWindow(SrsPageWindowLink? link) {
    if (link != null && link._apply == _applyPageWindow) link._apply = null;
  }

  Future<void> _applyPageWindow(double? top) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_sync.shellReady) return;
    try {
      await controller.evaluateJavascript(source: srsPageWindowScript(top));
    } catch (e, stack) {
      // 平台视图半销毁：新视图 onLoadStop 后 [_injectBridge] 按 link.top 重放。
      if (!mounted || !identical(_controller, controller)) return;
      ErrorLogService.instance.log('SrsWebCardFace.pageWindow', e, stack);
    }
  }

  @override
  void dispose() {
    _detachPageWindow(widget.face.pageWindow);
    _liveFaces--;
    _route?.close();
    _lookup?.unregister(this);
    if (identical(SrsWebCardFace.debugController, _controller)) {
      SrsWebCardFace.debugController = null;
    }
    super.dispose();
  }

  // ---------------------------------------------------------------- 查词

  Future<void> _evaluateQuiet(String source) async {
    final InAppWebViewController? controller = _controller;
    if (controller == null) return;
    try {
      await controller.evaluateJavascript(source: source);
    } catch (e, stack) {
      // 平台视图半销毁时 evaluate 抛 MissingPluginException：取词失败 no-op。
      ErrorLogService.instance.log('SrsWebCardFace.lookupEval', e, stack);
    }
  }

  String _lookupGateScript() {
    final SrsCardLookupController? lookup = _lookup;
    if (lookup == null) {
      return srsCardLookupGateScript(
        tap: false,
        hover: false,
        hostHover: false,
        open: false,
      );
    }
    final SrsCardLookupSettings settings = lookup.settings;
    return srsCardLookupGateScript(
      tap: settings.tap,
      hover: settings.hoverAuto,
      hostHover: hostOwnsWebViewHoverLookup,
      open: lookup.isOpen,
    );
  }

  /// 装指针脚本（取词 + 卡面手势，幂等）并下发两份门控。既没有查词作用域、宿主也不要
  /// 手势时只给已装的脚本下发「全关」。
  Future<void> _installLookup(InAppWebViewController controller) async {
    if (!_wantsPointerScript) {
      if (_lookupInstalled) {
        await _evaluateQuiet(_lookupGateScript() + _gestureGateScript());
      }
      return;
    }
    try {
      if (!_lookupInstalled) {
        await controller.evaluateJavascript(source: _lookupInstallScript);
        // 注入期间平台视图换了（死亡重建 / 卡面卸载）：这只 controller 的通道已经没了，
        // 新视图自己的 onLoadStop 会重装。
        if (!mounted || !identical(_controller, controller)) return;
        _lookupInstalled = true;
      }
      final String gestureGate = _gestureGateScript();
      await controller.evaluateJavascript(
        source: _lookupGateScript() + gestureGate,
      );
      _pushedGestureGate = gestureGate;
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsWebCardFace.installLookup', e, stack);
    }
  }

  /// 换面 / 改了手势映射：开着的识别器变了就重发手势门控（不重装脚本、不重放卡面）。
  void _syncGestureGate() {
    final InAppWebViewController? controller = _controller;
    if (controller == null || !_sync.shellReady) return;
    if (!_lookupInstalled) {
      if (_wantsPointerScript) unawaited(_installLookup(controller));
      return;
    }
    final String gate = _gestureGateScript();
    if (gate == _pushedGestureGate) return;
    _pushedGestureGate = gate;
    unawaited(_evaluateQuiet(gate));
  }

  /// 页内脚本回报的卡面手势（[kSrsGestureHandler]）：页面 CSS 像素换成全局逻辑像素。
  /// 拖动 / 松手的位移与速度换成宿主侧全局读数（[SrsHostPointerTrack.rebase]）。
  void _onPageGesture(Object? raw) {
    final void Function(SrsCardGestureEvent)? onGesture =
        widget.face.onCardGesture;
    final RenderBox? box = _box;
    if (onGesture == null || box == null) return;
    final Matrix4 toGlobal = box.getTransformTo(null);
    final SrsCardGestureEvent? event = srsCardGestureFromPage(
      raw,
      viewWidth: box.size.width,
      viewHeight: box.size.height,
      toGlobal: (Offset local) => MatrixUtils.transformPoint(toGlobal, local),
    );
    if (event != null) onGesture(_pointerTrack.rebase(event));
  }

  RenderBox? get _box {
    final RenderObject? r = context.findRenderObject();
    return r is RenderBox && r.attached && r.hasSize ? r : null;
  }

  /// 页内选区（[kSrsCardEditSelectionScript]）→ 复习时编辑。`occ` 是在这一面文档里的序号：只有释义页
  /// （整页就是释义字段）里它对得上字段内的序号，整面模板卡面里不用它。
  void _onEditSelection(String raw) {
    final void Function(SrsCardSelection)? report = widget.face.onEditSelection;
    if (report == null) return;
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (json is! Map) return;
    final Object? text = json['text'];
    if (text is! String || text.trim().isEmpty) return;
    final Object? occ = json['occ'];
    final Object? speech = json['speech'];
    report(
      SrsCardSelection(
        text,
        occurrence: occ is int ? occ : null,
        speech: speech is String && speech.trim().isNotEmpty ? speech : null,
      ),
    );
  }

  void _onTextSelected(Object? raw) {
    final SrsCardLookupController? lookup = _lookup;
    final RenderBox? box = _box;
    if (lookup == null || box == null || raw is! String) return;
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (json is! Map<String, dynamic>) return;
    final ReaderSelectionData data = ReaderSelectionData.fromJson(json);
    if (data.text.trim().isEmpty) return;
    final Map<String, double>? r = data.rect;
    final Rect local = r == null
        ? Rect.fromCenter(
            center: box.size.center(Offset.zero),
            width: 1,
            height: 1,
          )
        : Rect.fromLTWH(
            r['x'] ?? 0,
            r['y'] ?? 0,
            r['width'] ?? 0,
            r['height'] ?? 0,
          );
    // 整个矩形经同一变换：复习页不在 FushiAppUiScaleNeutralizer 之下，「全局左上角 & 局部
    // 尺寸」会把高宽留在 1/界面缩放，弹窗按偏高的下沿摆、盖住被查的那一行。
    final Rect anchor = MatrixUtils.transformRect(
      box.getTransformTo(null),
      local,
    );
    lookup.lookup(
      SrsCardLookupRequest(
        term: data.text,
        anchor: anchor,
        sentence: data.sentence.isEmpty ? data.text : data.sentence,
        fromHover: data.fromHover,
        origin: this,
        rubySpans: data.rubySpans,
        onMatched: (int count) => unawaited(
          _evaluateQuiet(ReaderSelectionScripts.highlightInvocation(count)),
        ),
      ),
    );
  }

  /// 卡面里点了词典链接 / 外链（#16）：外链交系统浏览器；词典内部交叉引用在链接处查词
  /// （与查词弹窗里点链接同一行为）。没有查词作用域（预览页）时内部链接不响应。
  void _onCardLink(SrsCardLinkAction action) {
    switch (action) {
      case SrsCardExternalLink(:final String href):
        // 卡面自己源下的地址（外壳 / 媒体，Linux 上是回环服务）不是外链，不交系统浏览器。
        final Uri? url = Uri.tryParse(href);
        if (url != null && _origin?.canonical(url) != null) return;
        // 外链 kind 只经网关的 activation 门转来（[kSrsCardGates]，BUG-5962）：这里就是
        // 一次已确认的用户激活；放不放只由单一判据定（webview_escape_policy.dart）。
        if (!webViewMayEscape(
          permission: WebViewEscapePermission.userActivation,
          activation: WebViewActivation.verified,
        )) {
          return;
        }
        unawaited(openDictionaryExternalLink(href));
      case SrsCardLookupLink(:final String query, :final Rect rect):
        final SrsCardLookupController? lookup = _lookup;
        final RenderBox? box = _box;
        if (lookup == null || box == null) return;
        lookup.lookup(
          SrsCardLookupRequest(
            term: query,
            anchor: MatrixUtils.transformRect(box.getTransformTo(null), rect),
            sentence: query,
            fromHover: false,
            origin: this,
          ),
        );
    }
  }

  @override
  bool lookupAt(Offset globalPosition, {required bool fromHover}) {
    final RenderBox? box = _box;
    if (_lookup == null || _controller == null || box == null || !mounted) {
      return false;
    }
    final Offset local = box.globalToLocal(globalPosition);
    if (!readerHostHoverPointInside(local, box.size)) return false;
    unawaited(
      _evaluateQuiet(
        srsCardSelectInvocation(local.dx, local.dy, 400, fromHover: fromHover),
      ),
    );
    return true;
  }

  @override
  void onLookupStateChanged({
    required bool open,
    required SrsCardLookupSurface? origin,
  }) {
    if (!_lookupInstalled) return;
    if (!open) _hostHover.reset();
    unawaited(
      _evaluateQuiet(
        _lookupGateScript() +
            (!open || !identical(origin, this)
                ? ReaderSelectionScripts.clearInvocation()
                : ''),
      ),
    );
  }

  /// macOS：宿主侧悬停腿（页内 mousemove 到不了，见 [ReaderHostHoverLookupGate]）。
  void _onHostHover(PointerHoverEvent event) {
    final SrsCardLookupController? lookup = _lookup;
    if (lookup == null || lookup.isOpen) return;
    if (!_hostHover.shouldLookup(
      event.localPosition,
      shiftPressed: HardwareKeyboard.instance.isShiftPressed,
      hoverAutoLookup: lookup.settings.hoverAuto,
    )) {
      return;
    }
    lookupAt(event.position, fromHover: true);
  }

  @override
  void didUpdateWidget(SrsWebCardFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.face.pageWindow, widget.face.pageWindow)) {
      _detachPageWindow(oldWidget.face.pageWindow);
      _attachPageWindow(widget.face.pageWindow);
    }
    final ({String cardId, String text})? typed = _typed;
    if (typed != null &&
        (typed.cardId != widget.face.cardId ||
            (oldWidget.face.showingAnswer && !widget.face.showingAnswer))) {
      _typed = null;
    }
    _syncDocument();
    _syncGestureGate();
  }

  /// 页面被卡片里的链接导航走了：把外壳装回来（onLoadStop 后重放当前内容）。
  void _reloadShell() {
    final InAppWebViewController? controller = _controller;
    final SrsCardOrigin? origin = _origin;
    if (controller == null || origin == null || !mounted) return;
    unawaited(
      controller
          .loadUrl(urlRequest: URLRequest(url: WebUri(origin.shellUrl)))
          .catchError((Object e, StackTrace stack) {
            ErrorLogService.instance.log('SrsWebCardFace.loadShell', e, stack);
          }),
    );
  }

  void _onVisibleSounds(List<dynamic> arguments) {
    final SrsCardFace face = widget.face;
    final void Function(String, bool, List<String>)? report =
        face.onVisibleSounds;
    if (report == null || arguments.length < 2) return;
    final Object? token = arguments[0];
    final Object? names = arguments[1];
    if (token !=
            srsCardFaceMediaToken(
              cardId: face.cardId,
              showingAnswer: face.showingAnswer,
            ) ||
        names is! List) {
      return;
    }
    report(face.cardId, face.showingAnswer, <String>[
      for (final Object? n in names)
        if (n is String && n.trim().isNotEmpty) n.trim(),
    ]);
  }

  /// DOM 只报告媒体引用，磁盘路径只从自己的媒体库取得，菜单在 Flutter 画。
  void _webMenu(Offset point) {
    final RenderBox? box = _box;
    final InAppWebViewController? controller = _controller;
    if (box == null || box.size.isEmpty || controller == null) return;
    final Offset local = box.globalToLocal(point);
    final String id = widget.face.cardId;
    final bool back = widget.face.showingAnswer;
    unawaited(() async {
      Object? info;
      try {
        info = await controller.evaluateJavascript(
          source:
              'window.__fushiReviewMedia?.at(${local.dx / box.size.width},${local.dy / box.size.height})',
        );
      } catch (e, stack) {
        ErrorLogService.instance.log('SrsWebCardFace.menu', e, stack);
      }
      if (!mounted ||
          controller != _controller ||
          id != widget.face.cardId ||
          back != widget.face.showingAnswer) {
        return;
      }
      if (info is! Map<Object?, Object?>) {
        widget.face.onMenuMiss?.call();
        return;
      }
      _showMediaOptions(info, point);
    }());
  }

  void _showMediaOptions(Map<Object?, Object?> info, Offset point) {
    final Object? raw = info['src'];
    if (raw is! String || raw.isEmpty) return;
    final String src = _origin?.canonicalString(raw) ?? raw;
    if (info['kind'] == 'image') {
      widget.face.onImageMenu?.call(src, point);
      return;
    }
    final Object? seq = info['seq'];
    final InAppWebViewController? controller = _controller;
    if (seq is! int || info['kind'] != 'video' || controller == null) return;
    final Uri? url = Uri.tryParse(src);
    final String? requested = url == null ? null : srsMediaNameFromUrl(url);
    final String? name = requested == null
        ? null
        : widget.face.mediaAliases.storedNameOf(requested) ?? requested;
    final File? file = name == null || !srsIsVideoName(name)
        ? null
        : ref.read(srsMediaStoreProvider).valueOrNull?.resolve(name);
    Future<Object?> run(Object action) async {
      if (!mounted || controller != _controller) return null;
      return controller.evaluateJavascript(
        source: 'window.__fushiReviewMedia?.run($seq,${jsonEncode(action)})',
      );
    }

    unawaited(
      showSrsVideoMenu(
        context,
        point,
        file: file,
        frame: () async {
          final Object? data = await run('frame');
          return data is String && data.startsWith('data:image/png;base64,')
              ? UriData.parse(data).contentAsBytes()
              : null;
        },
        expand: () async {
          await run('expand');
        },
        speed: (double rate) async {
          await run(rate);
        },
        pip: info['pip'] == true
            ? () async {
                await run('pip');
              }
            : null,
      ),
    );
  }

  Future<void> _injectBridge(InAppWebViewController controller) async {
    try {
      // 外壳 `<head>` 已装好桥；这里重放只刷新键表（脚本幂等，listener 只装一次）。
      await controller.evaluateJavascript(
        source: srsCardBridgeKeysScript(
          widget.face.bridgeKeys,
          popupKeys: widget.face.popupBridgeKeys,
        ),
      );
      // 新文档的弹窗键开关按当前可见性补推。
      _popupKeySync.documentReady();
      await controller.evaluateJavascript(source: kSrsCardLinkScript);
      if (widget.face.onImageTap != null) {
        await controller.evaluateJavascript(source: kSrsCardImageTapScript);
        if (isDesktopPlatform && widget.face.onImageMenu != null) {
          await controller.evaluateJavascript(source: kSrsDesktopMediaScript);
          await controller.evaluateJavascript(
            source:
                'window.__fushiReviewMedia.label(${jsonEncode(t.item_menu_more)})',
          );
        }
      }
      if (widget.face.onEditSelection != null) {
        await controller.evaluateJavascript(
          source: kSrsCardEditSelectionScript,
        );
      }
      final bool height = widget.face.onContentHeight != null;
      final bool wheel = widget.face.onWheel != null;
      final bool zoom = widget.face.onZoomWheel != null;
      if (height || wheel || zoom) {
        await controller.evaluateJavascript(
          source: srsCardMetricsScript(
            height: height,
            wheel: wheel,
            zoom: zoom,
          ),
        );
      }
      // 新页面（换外壳 / 平台视图重建）没有窗口态：按宿主最近一次的要求重放。
      final double? windowTop = widget.face.pageWindow?.top;
      if (windowTop != null) {
        await controller.evaluateJavascript(
          source: srsPageWindowScript(windowTop),
        );
      }
    } catch (_) {
      // 平台视图正在重建：下一次 onLoadStop 会再注入（脚本自带幂等守卫）。
    }
  }

  @override
  Widget build(BuildContext context) {
    final SrsCardOrigin? origin = _origin;
    // Linux：向回环服务登记好之前没有地址可载（BUG-5964）。
    if (origin == null) return const SizedBox.shrink();
    final Widget webView = KeyedSubtree(
      key: ValueKey<(Key, int)>((_deathGuard.rebuildKey, _creationAttempt)),
      child: InAppWebView(
        // 平台视图自己认领长按 / 拖动（见 [srsCardFaceGestureRecognizers]）；页面跟内容等高、
        // 由外层 Flutter 滚动（[SrsCardFace.onContentHeight]）时不认领纵向拖。
        gestureRecognizers: srsCardFaceGestureRecognizers(
          scrollsInPage: widget.face.onContentHeight == null,
        ),
        // 只在平台视图创建时读一次：外壳页（拦截器在这个地址上供给 [_shellHtml]），
        // 内容由 _sync 在 onLoadStop 后下发。
        initialUrlRequest: URLRequest(url: WebUri(origin.shellUrl)),
        // 能力网关（BUG-5962）：文档起始、只主框架、先于外壳与卡片的任何脚本。
        initialUserScripts: UnmodifiableListView<UserScript>(<UserScript>[
          UserScript(
            source: srsCardCapabilityScript(
              _capability,
              widget.face.bridgeKeys,
              popupKeys: widget.face.popupBridgeKeys,
              shellUrl: origin.shellUrl,
            ),
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          ),
        ]),
        initialSettings: InAppWebViewSettings(
          isInspectable:
              srsWebInspectorSupported && ref.read(srsWebInspectorProvider),
          javaScriptEnabled: true,
          supportZoom: false,
          // 触屏端用系统选区菜单（复制 / 全选 / 分享…，cQFqqg193s）：长按选词后这是唯一的复制
          // 入口。Android 混合渲染且不传 contextMenu 时 fork 直接交给系统 ActionMode
          // （InAppWebView.java startActionMode），iOS 是系统编辑菜单，视觉随平台。桌面端照旧关：
          // 有 Ctrl/Cmd+C；WebView2 / WKWebView 的原生右键菜单带「返回 / 刷新」，刷新会把外壳页
          // 重载成空卡。
          disableContextMenu: !isMobilePlatform,
          // 透明：卡片底色只来自主题 CSS（[srsCardThemeCss]）与卡片 CSS，模板写透明时
          // 透出复习页背景，而不是平台视图自己的白底。
          transparentBackground: true,
          // 卡面媒体经拦截器 / 自定义 scheme 从 SrsMediaStore 供字节（见 srs_card_media.dart）；
          // Linux 由回环服务供给（[SrsCardLoopbackServer]），不登记自定义 scheme。
          useShouldInterceptRequest: true,
          resourceCustomSchemes: srsCardPlatformOrigin == null
              ? const <String>[]
              : const <String>[kSrsMediaScheme],
          // BUG-3356 同款：WKWebView 默认把屏幕边缘横滑当 WebView 历史前进 / 后退。
          // 本卡面换卡 / 翻面都在同一平台视图上 `loadData`（见 [_syncContent]），历史里
          // 堆着上一张卡 / 正面，侧滑会把画面退回旧卡面而复习状态没动。卡面切换完全由
          // 宿主拥有，关掉。只作用于 iOS / macOS。
          allowsBackForwardNavigationGestures: false,
          // 页面自己发起的播放由外壳里的自动播放闸门按牌组开关决定（BUG-3546），
          // 不再交给各平台默认策略：Android / iOS 默认「要手势」会让开着自动播放的
          // 同步片段也不出声，Windows 默认放行又让关掉的照样出声。iOS 内嵌播放
          // （片段带 playsinline）不全屏接管。
          mediaPlaybackRequiresUserGesture: false,
          allowsInlineMediaPlayback: true,
          // 链接不许把外壳导航走；来源链接交给宿主（[srsCardNavigationPolicy]）。
          // Windows 的实现是给每个文档请求开 DevTools Fetch 拦截（整页加载都要绕
          // 一圈宿主），卡面上不值：那边只靠页内链接脚本（[kSrsCardLinkScript]）拦，
          // 脚本导航走仍由 [SrsCardFaceSync] 重载外壳兜底。
          useShouldOverrideUrlLoading: !isWindowsPlatform,
        ),
        shouldOverrideUrlLoading:
            (
              InAppWebViewController controller,
              NavigationAction action,
            ) async => srsCardNavigationPolicy(
              action.request.url,
              origin: origin,
              isForMainFrame: action.isForMainFrame,
              hasGesture: action.hasGesture,
              onSourceLink: widget.face.onSourceLink,
            ),
        // 原生新窗口请求（BUG-5954）：一律由宿主接下、不开窗也不在卡面里加载。页面主世界的
        // `window.open` 已由外壳的 [kSrsCardWindowOpenScript] 换成走链接同一条门的版本；能到这里
        // 的只有绕开它的调用（卡片里 iframe 自己的 `open`）。不处理的话各平台插件的缺省是把
        // 地址载进卡面自己（Windows 没有导航拦截，卡面会被整页带走）。
        onCreateWindow:
            (InAppWebViewController controller, CreateWindowAction action) =>
                declineWebViewNewWindow(controller, action),
        shouldInterceptRequest:
            (InAppWebViewController controller, WebResourceRequest request) =>
                _respond(request.url, request.headers),
        onLoadResourceWithCustomScheme:
            (InAppWebViewController controller, WebResourceRequest request) =>
                _interceptCustomScheme(request),
        onWebViewCreated: (InAppWebViewController controller) {
          _controller = controller;
          _lookup?.bodyWebViewChanged(this);
          _sync.detach();
          _noteViewCreated();
          assert(() {
            SrsWebCardFace.debugController = controller;
            SrsWebCardFace.debugCapabilitySecret = _capability.secret;
            return true;
          }());
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(_kSrsBridgeHandler),
            callback: (List<dynamic> arguments) {
              final Object? token = arguments.isEmpty ? null : arguments.first;
              if (token is String && mounted) widget.face.onBridgeKey(token);
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsTypeAnswerHandler,
            callback: (List<dynamic> arguments) {
              _onTypeAnswer(arguments);
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsKeyDiagHandler,
            callback: (List<dynamic> arguments) {
              final Object? info = arguments.isEmpty ? null : arguments.first;
              if (info is String && _keyDiagReports < _kMaxKeyDiagReports) {
                _keyDiagReports++;
                ErrorLogService.instance.logDiagnostic(
                  'SrsWebCardFace.keyNotBridged',
                  '${widget.face.cardId}: $info',
                );
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsContentHeightHandler,
            callback: (List<dynamic> arguments) {
              final Object? h = arguments.isEmpty ? null : arguments.first;
              if (h is num && mounted) {
                widget.face.onContentHeight?.call(h.toDouble());
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsPageOffsetHandler,
            callback: (List<dynamic> arguments) {
              final Object? info = arguments.isEmpty ? null : arguments.first;
              if (info is String && mounted) {
                final Size? size = context.size;
                ErrorLogService.instance.logDiagnostic(
                  'SrsWebCardFace.pageOffset',
                  '${widget.face.cardId}: $info '
                      'view=${size?.width.round()}x${size?.height.round()}',
                );
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsWheelHandler,
            callback: (List<dynamic> arguments) {
              final Object? dy = arguments.isEmpty ? null : arguments.first;
              if (dy is num && mounted) {
                widget.face.onWheel?.call(dy.toDouble());
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsZoomWheelHandler,
            callback: (List<dynamic> arguments) {
              final Object? dy = arguments.isEmpty ? null : arguments.first;
              if (dy is num && mounted) {
                widget.face.onZoomWheel?.call(dy.toDouble());
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(kSrsSourceLinkHandler),
            callback: (List<dynamic> arguments) {
              final Object? href = arguments.isEmpty ? null : arguments.first;
              final CardSourceLink? link = href is String
                  ? CardSourceLink.tryParse(href)
                  : null;
              if (link != null && mounted) widget.face.onSourceLink?.call(link);
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(kSrsEditSelectionHandler),
            callback: (List<dynamic> arguments) {
              final Object? raw = arguments.isEmpty ? null : arguments.first;
              if (raw is String && mounted) _onEditSelection(raw);
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(kSrsVideoOptionsHandler),
            callback: (List<dynamic> arguments) {
              if (!mounted ||
                  arguments.isEmpty ||
                  !isDesktopPlatform ||
                  widget.face.onImageMenu == null) {
                return null;
              }
              final Object? payload = arguments.first;
              final RenderBox? box = _box;
              if (payload is! Map<Object?, Object?> ||
                  box == null ||
                  payload['kind'] != 'video') {
                return null;
              }
              final Object? x = payload['x'];
              final Object? y = payload['y'];
              if (x is num &&
                  y is num &&
                  x >= 0 &&
                  x <= 1 &&
                  y >= 0 &&
                  y <= 1) {
                _showMediaOptions(
                  payload,
                  box.localToGlobal(
                    Offset(box.size.width * x, box.size.height * y),
                  ),
                );
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(kSrsImageTapHandler),
            callback: (List<dynamic> arguments) {
              final Object? src = arguments.isEmpty ? null : arguments.first;
              if (src is String && src.isNotEmpty && mounted) {
                // 页内地址换成规范地址（Linux 回环上的也是），复习页按 srs.local 解析媒体名。
                widget.face.onImageTap?.call(
                  _origin?.canonicalString(src) ?? src,
                );
              }
              return null;
            },
          );
          // 卡面取词（阅读器同一份选区脚本回调 onTextSelected，见 [_installLookup]）。
          controller.addJavaScriptHandler(
            handlerName: 'onTextSelected',
            callback: (List<dynamic> arguments) {
              if (mounted && arguments.isNotEmpty) {
                _onTextSelected(arguments.first);
              }
              return null;
            },
          );
          // 卡面手势（点空白 / 双击 / 长按 / 滑动），见 [kSrsCardLookupScript]。
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(kSrsGestureHandler),
            callback: (List<dynamic> arguments) {
              if (mounted && arguments.isNotEmpty) {
                _onPageGesture(arguments.first);
              }
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: kSrsPlaySoundHandler,
            callback: (List<dynamic> arguments) {
              final Object? name = arguments.isEmpty ? null : arguments.first;
              if (name is String && name.isNotEmpty && mounted) {
                // 复习页：交给它的播放序列（与底栏重播 / 自动播放同一路，新的打断旧的）。
                final void Function(List<String>)? host =
                    widget.face.onPlayAudio;
                if (host != null) {
                  host(<String>[name]);
                } else {
                  srsRunLogged(
                    'SrsWebCardFace.playSound',
                    () => _playSound(name),
                  );
                }
              }
              return null;
            },
          );
          // 卡面页面里源是公网 http(s) 的 <audio>（模板自造的在线 TTS 键等）：宿主走应用代理
          // 取回，页面换成 blob: 再播（srs_card_remote_audio.dart，反馈 ffWC0TPq1I）。
          controller.addJavaScriptHandler(
            handlerName: kSrsFetchRemoteAudioHandler,
            callback: (List<dynamic> arguments) async {
              final Map<String, Object?> reply =
                  await srsRemoteAudioBridgeReply(
                    arguments,
                    clientFactory: srsRemoteAudioHttpClient,
                  );
              final Object? error = reply['error'];
              if (error != null) {
                ErrorLogService.instance.logDiagnostic(
                  'SrsWebCardFace.remoteAudio',
                  error,
                );
              }
              return reply;
            },
          );
          // 这一面看得见的发音键（[SrsCardFace.onVisibleSounds]）：只认当前这一面的上报。
          controller.addJavaScriptHandler(
            handlerName: kSrsVisibleSoundsHandler,
            callback: (List<dynamic> arguments) {
              if (mounted) _onVisibleSounds(arguments);
              return null;
            },
          );
          controller.addJavaScriptHandler(
            handlerName: _capability.handlerName(kSrsCardLinkHandler),
            callback: (List<dynamic> arguments) {
              final SrsCardLinkAction? action = SrsCardLinkAction.parse(
                arguments.isEmpty ? null : arguments.first,
              );
              if (action != null && mounted) _onCardLink(action);
              return null;
            },
          );
        },
        // 外壳没能加载 / 平台视图没建起来时不会有 onLoadStop，卡面会一直停在空白：
        // 留痕并各重来一次（BUG-3579；以前没接这个回调，失败完全无声）。
        onReceivedError:
            (
              InAppWebViewController controller,
              WebResourceRequest request,
              WebResourceError error,
            ) {
              if (error.description.contains(
                kReaderWebViewCreationFailedSentinel,
              )) {
                ErrorLogService.instance.log(
                  'SrsWebCardFace.creationFailed',
                  error.description,
                  null,
                );
                if (_recreatedAfterFailure || !mounted) return;
                _recreatedAfterFailure = true;
                _controller = null;
                _sync.detach();
                setState(() => _creationAttempt++);
                return;
              }
              if (request.isForMainFrame != true) return;
              ErrorLogService.instance.log(
                'SrsWebCardFace.shellLoadFailed',
                '${error.type} ${error.description} ${request.url}',
                null,
              );
              if (_reloadedAfterLoadError) return;
              _reloadedAfterLoadError = true;
              _sync.detach();
              _reloadShell();
            },
        onLoadStop: (InAppWebViewController controller, _) {
          // 死亡处置已丢弃 controller：等重建后的新平台视图自己的 onLoadStop。
          final InAppWebViewController? current = _controller;
          if (current == null) return;
          // 插件每次回调都给同一平台视图新包一只 [InAppWebViewController]，这里的参数与
          // onWebViewCreated 存下的 [_controller] 永远不 identical：一律用存下的那只，
          // [_installLookup] 的「注入期间视图换了」判断才认得出是同一视图（以前直接传参数，
          // 判断恒假、取词门控从不下发，整面 WebView 卡面点词 / 点空白全失灵）。
          if (!identical(current.platform, controller.platform)) return;
          _sync.shellLoaded();
          _lookupInstalled = false;
          _pushedGestureGate = null;
          unawaited(
            _injectBridge(current).then((_) => _installLookup(current)),
          );
        },
        // 非 null 本身就是救命动作：Java 侧据此 `return true`，不再连坐杀 app。
        onWebContentProcessDidTerminate: (InAppWebViewController _) =>
            unawaited(_deathGuard.handleWebContentTerminated()),
        onRenderProcessGone:
            (InAppWebViewController _, RenderProcessGoneDetail detail) =>
                unawaited(
                  _deathGuard.handleDeath(
                    didCrash: detail.didCrash,
                    rendererPriorityAtExit: detail.rendererPriorityAtExit,
                  ),
                ),
      ),
    );
    // 平台视图上方的结构恒定：宿主悬停腿的 Listener 始终在，只按平台决定接不接回调，
    // **不随查词作用域变**。以前「没作用域就不包 Listener」：作用域在 null ↔ 非 null 间切换
    // （原生 Fushi 卡面的释义 WebView 正面在 Offstage 预热、无作用域，翻面后有）时根 widget
    // 类型一变，element 整棵重建、平台视图被销毁重建——macOS 上每张卡两次（翻面一次、换卡
    // 一次），重建前刚发出的取词注入打进已销毁的通道（O1yqRPUyut：`installLookup`
    // MissingPluginException，channel 号每张卡 +2，复习卡顿）。没有作用域时 [_onHostHover]
    // 自己 no-op。
    return Listener(
      onPointerDown: _pointerTrack.down,
      onPointerMove: _pointerTrack.move,
      onPointerUp: _pointerTrack.up,
      onPointerCancel: _pointerTrack.cancel,
      onPointerHover: hostOwnsWebViewHoverLookup ? _onHostHover : null,
      child: ContextMenuTrigger(
        surface: ShortcutSurface.srsReview,
        onInvoke: isDesktopPlatform && widget.face.onImageMenu != null
            ? _webMenu
            : null,
        child: webView,
      ),
    );
  }
}

/// 纯文本卡面（测试 / 无 WebView 环境用）：把 HTML 去标签后直接显示。
///
/// 正文整段都画出来了，所以 `[sound:]` 一律算「看得见」：与 WebView 卡面一样在这一面上屏后
/// 经 [SrsCardFace.onVisibleSounds] 上报（帧尾，模拟页面在卡片脚本跑完后上报）。
class SrsPlainCardFace extends StatefulWidget {
  const SrsPlainCardFace({super.key, required this.face});

  final SrsCardFace face;

  @override
  State<SrsPlainCardFace> createState() => _SrsPlainCardFaceState();
}

class _SrsPlainCardFaceState extends State<SrsPlainCardFace>
    with StateResourceScope<SrsPlainCardFace> {
  @override
  void initState() {
    super.initState();
    _scheduleReport();
  }

  @override
  void didUpdateWidget(SrsPlainCardFace old) {
    super.didUpdateWidget(old);
    if (old.face.cardId != widget.face.cardId ||
        old.face.showingAnswer != widget.face.showingAnswer ||
        old.face.bodyHtml != widget.face.bodyHtml) {
      _scheduleReport();
    }
  }

  void _scheduleReport() {
    final SrsCardFace face = widget.face;
    if (face.onVisibleSounds == null) return;
    schedulePostFrame((Duration _) {
      if (!mounted) return;
      face.onVisibleSounds?.call(
        face.cardId,
        face.showingAnswer,
        srsCardSoundNames(face.bodyHtml),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final SrsCardFace face = widget.face;
    final String text = face.bodyHtml
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .trim();
    // 无 WebView 时文字是原生绘制的：同样可点按 / 悬停取词（有查词作用域时）。
    return SrsNativeLookupRegion(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(FushiDesignTokens.of(context).spacing.card),
        child: srsLookupText(
          text: text,
          child: Text(
            text,
            key: ValueKey<String>(
              face.showingAnswer ? 'srs-face-answer' : 'srs-face-question',
            ),
            style: context.fushiType.titleLarge,
          ),
        ),
      ),
    );
  }
}
