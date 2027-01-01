import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fushi/src/dictionary/dict_style_preview_sample.dart';
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiEinkTheme;
import 'package:fushi/src/utils/misc/webview_asset_url.dart';
import 'package:fushi/src/webview/webview_death_guard.dart';

/// 词典样式实时预览：跑**真的** `popup.html` + `popup.js`，喂一条样例词条。
///
/// 不自绘近似渲染——近似的东西在振假名、结构化内容、词典自带 styles.css 上必然
/// 失真，用户照着预览调完，真弹窗里是另一个样子。这里渲染路径与真弹窗同源，
/// 连内联/file:// 的平台分叉都复用 [DictionaryPopupWebViewState] 的判断。
///
/// 点选也在这里：picker JS **只注入预览这一个 WebView**，`popup.js` 一行不改，
/// 因此不牵扯 assets/popup 的三份镜像同步。
class DictStylePreview extends StatefulWidget {
  const DictStylePreview({
    super.key,
    required this.css,
    required this.highlightPart,
    required this.onPickPart,
    this.themeVariablesJs,
  });

  /// 当前规则编译出的 CSS，改一次换一次（不重载页面）。
  final String css;

  /// 当前选中的部位，在预览里描边标出。
  final DictStylePart highlightPart;

  /// 用户在预览里点了某个部位。
  final ValueChanged<DictStylePart> onPickPart;

  /// 真弹窗的主题注入段（`buildInAppPopupThemeVariablesJs`）：设计系统 class
  /// （`fushi-m3e` / `fushi-glass-host` + `fushi-apple` / `eink`）与全部 `--md-*` 令牌。
  ///
  /// 给了它，预览与 app 内弹窗同一外观：M3E 分段卡片 / Apple 淡染标签，文档背景
  /// 透明、底色由外层 Flutter 面板画（与真弹窗的 FushiPopupSurface 同一结构）。
  /// null 时退回只设 `data-theme` / `eink`（集成测试的裸宿主没有 AppModel）。
  final String? themeVariablesJs;

  @override
  State<DictStylePreview> createState() => _DictStylePreviewState();
}

/// 集成测试用的取控制器口子（BUG-1918 的端到端验证要在真 WebView2 里发 JS）。
///
/// 预览本身不对外暴露 controller，而这条链路的失败方式是**进程级闪退**，只有真
/// WebView2 能回答「还崩不崩」。给一个静态引用比给构造参数轻，也不动任何调用点
/// 的签名；生产代码只写不读。
@visibleForTesting
class DictStylePreviewDebug {
  DictStylePreviewDebug._();

  static InAppWebViewController? lastController;
}

class _DictStylePreviewState extends State<DictStylePreview> {
  InAppWebViewController? _controller;
  final WebViewDeathGuard _deathGuard = WebViewDeathGuard(
    surface: 'dict-style-preview',
  );
  bool _ready = false;

  /// 上一次真正推给 WebView 的主题标识，避免每次依赖变化都重复 evaluateJavascript。
  bool? _pushedDark;
  bool? _pushedEink;
  String? _pushedThemeVariablesJs;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    unawaited(_pushTheme());
  }

  /// 预览与真弹窗同源，`eink` class 就也必须同源。
  ///
  /// 真弹窗由 popup_settings_injection 的主题变量段 toggle 这个 class，而
  /// popup.css 的整个 `html.eink` 覆盖块（纯黑白变量 / 去阴影 / 去半透明卡底 /
  /// 方角 / 线式高亮）全挂在它上面。预览此前只设 `data-theme`、从不设 eink：
  /// 墨水屏下用户是照着一份灰阶 + 圆角 + 阴影的预览去调样式，而真弹窗是另一个
  /// 样子——正是本文件开头「不自绘近似渲染」要避免的那种失真。
  ///
  /// 用 `toggle` 而非 `add`：主题来回切时要能摘除（与真弹窗同款）。
  Future<void> _pushTheme() async {
    final InAppWebViewController? controller = _controller;
    // 反馈 63DhJLTAHW 日志：_bootstrap 的 evaluateJavascript 往返期间用户已离开词典样式页，
    // 续体再读 `Theme.of(context)` 就是 State.context 的空断言（UncaughtZone）。
    if (!mounted || controller == null || !_ready) return;
    final String? themeVariablesJs = widget.themeVariablesJs;
    if (themeVariablesJs != null) {
      if (_pushedThemeVariablesJs == themeVariablesJs) return;
      _pushedThemeVariablesJs = themeVariablesJs;
      await controller.evaluateJavascript(source: themeVariablesJs);
      return;
    }
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final bool eink = theme.extension<FushiEinkTheme>()?.einkMode ?? false;
    if (_pushedDark == dark && _pushedEink == eink) return;
    _pushedDark = dark;
    _pushedEink = eink;
    await controller.evaluateJavascript(
      source:
          '''
        document.documentElement.setAttribute('data-theme', '${dark ? 'dark' : 'light'}');
        document.documentElement.classList.toggle('eink', $eink);
      ''',
    );
  }

  @override
  void didUpdateWidget(DictStylePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.themeVariablesJs != widget.themeVariablesJs) {
      unawaited(_pushTheme());
    }
    if (oldWidget.css != widget.css ||
        oldWidget.highlightPart != widget.highlightPart) {
      unawaited(_pushStyles());
    }
  }

  /// 只换 `<style>` 内容，不重渲染词条——重渲染会把滚动位置和折叠态打回去，
  /// 拖滑块时那是一帧一跳。
  Future<void> _pushStyles() async {
    final InAppWebViewController? controller = _controller;
    if (!mounted || controller == null || !_ready) return;
    await controller.evaluateJavascript(
      source:
          '''
        window.__fushiStylePreviewApply(
          ${jsonEncode(widget.css)},
          ${jsonEncode(dictStylePartSelector(widget.highlightPart))}
        );
      ''',
    );
  }

  /// 首次加载完成后的一次性引导。
  ///
  /// `popup.js` 没有任何 DOMContentLoaded 自动渲染钩子，必须手动调
  /// `window.renderPopup()`；`data-theme` 也必须设，否则 `--text-color` /
  /// `--background-color` 在 popup.css 里根本没有定义值，整页透明。
  Future<void> _bootstrap() async {
    final InAppWebViewController? controller = _controller;
    // onLoadStop 可能在本页已卸载后才到（平台 WebView 的加载回调不随 widget 生命周期撤销）。
    if (!mounted || controller == null) return;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    await controller.evaluateJavascript(
      source:
          '''
        document.documentElement.setAttribute('data-theme', '${dark ? 'dark' : 'light'}');
        ${popupBridgeCapsScript(const DictStylePreviewBridgeHost())}
        window.lookupEntries = ${jsonEncode(kDictStylePreviewEntries)};
        window.kanjiResults = [];
        // 不开这个就没有 .expr-tag 那一段，对应部位在预览里选不中。
        window.showExpressionTags = true;
        // 预览不该继承用户已存的自定义 CSS：那样调出来的效果里混着旧规则，
        // 分不清哪一条是这次改的。
        window.globalDictCSS = '';
        window.customDictCSS = {};
        $_kPickerJs
        window.renderPopup();
      ''',
    );
    // 每个 await 之后都可能已卸载：后面两步都读 widget / context。
    if (!mounted) return;
    _ready = true;
    await _pushTheme();
    if (!mounted) return;
    await _pushStyles();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 与真弹窗同一个原语：它内部先确保内联资产装载，未就绪才返回 null。
    // 不能再调裸的构造函数——启动时的预读是 fire-and-forget，早开设置就会拼出
    // 空 <script>，预览白屏（BUG-1918 ②）。
    final String? inlineHtml =
        DictionaryPopupWebViewState.shouldInlinePopupAssets
        ? DictionaryPopupWebViewState.buildInlinePopupHtmlIfReady(
            themeAttr: theme.brightness == Brightness.dark ? 'dark' : 'light',
            bgHex: _hex(theme.colorScheme.surface),
          )
        : null;
    return KeyedSubtree(
      key: _deathGuard.rebuildKey,
      child: InAppWebView(
        initialData: inlineHtml != null
            ? InAppWebViewInitialData(
                data: inlineHtml,
                mimeType: 'text/html',
                encoding: 'utf-8',
              )
            : null,
        initialUrlRequest: inlineHtml != null
            ? null
            : URLRequest(
                url: WebUri(webViewAssetUrl('assets/popup/popup.html')),
              ),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          supportZoom: false,
          disableContextMenu: true,
          horizontalScrollBarEnabled: false,
          // 有真弹窗主题段时文档背景透明（html.fushi-glass-host），WebView 也必须
          // 透明，否则露出的是 WebView 自己的默认白底，深色主题下白底浅字。
          transparentBackground: widget.themeVariablesJs != null,
        ),
        onWebViewCreated: (InAppWebViewController controller) {
          _controller = controller;
          DictStylePreviewDebug.lastController = controller;
          // BUG-1918：即便有脚本没看能力表也必须收到确定答复，不能让未注册的
          // handler 落到插件的 null 答复路径。原生桥锁和本页的部位点选不属于词典桥。
          for (final PopupBridge bridge in PopupBridge.values) {
            controller.addJavaScriptHandler(
              handlerName: bridge.wireName,
              callback: (List<dynamic> _) => null,
            );
          }
          controller.addJavaScriptHandler(
            handlerName: 'fushiStylePickPart',
            callback: (List<dynamic> args) {
              final Object? raw = args.isEmpty ? null : args.first;
              if (raw is! String || !mounted) return null;
              for (final DictStylePart part in DictStylePart.values) {
                if (part.name == raw) {
                  widget.onPickPart(part);
                  break;
                }
              }
              return null;
            },
          );
        },
        onLoadStop: (_, __) => unawaited(_bootstrap()),
        // 非 null 本身就是救命动作：Java 侧据此 return true，不再连坐杀 app。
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
  }

  String _hex(Color c) {
    final int argb = c.toARGB32();
    return '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }
}

/// 样式预览的桥能力：只为「画出和真弹窗一样的词条头」声明能力，不发起任何业务动作。
///
/// popup.js 按能力决定建不建词条头的 + / ☆ / ↗（`mineEntry` / `favoriteEntry` /
/// `openInAnki`，+ 建好后立刻 `duplicateCheck`，☆ 立刻 `favoriteCheck`）。预览要和真弹窗
/// 同宽、同换行，这几颗按钮必须在；它们的桥在 [DictStylePreview] 里一律注册为回 null 的
/// 空实现，点了不会真的制卡 / 收藏 / 跳转。其余能力（播音、嵌套查词、句子草稿、复习状态、
/// 上报等）在预览里没有宿主，声明 false，popup.js 就不建对应入口、不发调用。
final class DictStylePreviewBridgeHost implements PopupBridgeHost {
  const DictStylePreviewBridgeHost();

  @override
  bool supports(PopupBridge bridge) => switch (bridge) {
    PopupBridge.mineEntry ||
    PopupBridge.duplicateCheck ||
    PopupBridge.miningSchemeDecks ||
    PopupBridge.favoriteEntry ||
    PopupBridge.favoriteCheck ||
    PopupBridge.openInAnki => true,
    PopupBridge.dictStorage ||
    PopupBridge.getDictAsset ||
    PopupBridge.reportJsError ||
    PopupBridge.hostInputToken ||
    PopupBridge.wordAudioPlayed ||
    PopupBridge.tapOutside ||
    PopupBridge.popupZoomFont ||
    PopupBridge.scrolledToBottom ||
    PopupBridge.popupHostAction ||
    PopupBridge.popupHostScroll ||
    PopupBridge.popupSelectionChanged ||
    PopupBridge.topPullReleased ||
    PopupBridge.popupContentResized ||
    PopupBridge.popupEntriesFetchFailed ||
    PopupBridge.popupRendered ||
    PopupBridge.mineFailureUnseen ||
    PopupBridge.miningDecks ||
    PopupBridge.popupSettings ||
    PopupBridge.popupNavState ||
    PopupBridge.minedCardAction ||
    PopupBridge.queueOverwrite ||
    PopupBridge.mineSubmission ||
    PopupBridge.updateEntry ||
    PopupBridge.undoUpdateEntry ||
    PopupBridge.srsTermStatus ||
    PopupBridge.kanjiStrokes ||
    PopupBridge.srsTermStatusBatch ||
    PopupBridge.srsOpenCard ||
    PopupBridge.overwriteTargetNoteId ||
    PopupBridge.copySentence ||
    // 目录黄点读原句、内容内搜索变形匹配：预览没有查词语境 / 引擎，只做子串匹配。
    PopupBridge.lookupSentence ||
    PopupBridge.popupLemmas ||
    PopupBridge.appendSentence ||
    PopupBridge.setSentenceContext ||
    PopupBridge.clearSentenceDraft ||
    PopupBridge.openAdvancedMining ||
    PopupBridge.crossAppAudioAvailable ||
    PopupBridge.crossAppAudioPreview ||
    PopupBridge.textSelected ||
    PopupBridge.openLink ||
    PopupBridge.onLinkClick ||
    // 词典翻阅（spec 2026-12-10-mdx-browse-mode §6–§7）：预览不进整条阅读、不推翻阅桥。
    PopupBridge.onEntryLink ||
    PopupBridge.onArticleSwipe ||
    PopupBridge.openInBrowse ||
    PopupBridge.queryLocalAudio ||
    PopupBridge.resolveWordAudio ||
    PopupBridge.listWordAudioSources ||
    PopupBridge.playWordAudioNative ||
    PopupBridge.findMinedMatches ||
    PopupBridge.openMinedNote ||
    PopupBridge.swapMainDefinition ||
    PopupBridge.retryQueuedMine ||
    PopupBridge.sourceStripLookup ||
    PopupBridge.cardTextInput ||
    PopupBridge.popupZoomFontStep ||
    PopupBridge.sideSwipeReleased ||
    PopupBridge.sentenceContextPreview ||
    PopupBridge.openSentenceContextModal => false,
  };
}

/// 注入预览 WebView 的点选逻辑。
///
/// 部位 → 选择器表由 Dart 侧生成，避免两边各维护一份而漂移。
final String _kPickerJs =
    '''
  window.__fushiStylePreviewParts = ${jsonEncode(<Map<String, String>>[
      for (final DictStylePart part in DictStylePart.values) <String, String>{'name': part.name, 'selector': dictStylePartSelector(part)},
    ])};

  (function () {
    if (window.__fushiStylePreviewInstalled) return;
    window.__fushiStylePreviewInstalled = true;

    var styleEl = null;
    var hoverEl = null;

    // 命中最内层的可调部位：从事件目标往上找第一个匹配的祖先。反过来（从外往内）
    // 会让点释义永远选中词条卡。
    function partAt(node) {
      var parts = window.__fushiStylePreviewParts || [];
      while (node && node !== document.documentElement) {
        for (var i = 0; i < parts.length; i++) {
          if (node.matches && node.matches(parts[i].selector)) return parts[i];
        }
        node = node.parentElement;
      }
      return null;
    }

    window.__fushiStylePreviewApply = function (css, highlightSelector) {
      if (!styleEl) {
        styleEl = document.createElement('style');
        styleEl.id = 'fushi-style-preview';
        document.body.appendChild(styleEl);
      }
      // 选中部位描边用 outline 而非 border：border 会改变盒子尺寸，选来选去
      // 整个布局跟着抖，用户以为是自己的样式把排版搞坏了。
      var marker = highlightSelector
        ? highlightSelector + '{outline:2px dashed rgba(120,160,255,.9);outline-offset:1px;}'
        : '';
      styleEl.textContent = css + '\\n' + marker;
      // 换了部位就把它滚进视野（应用内反馈 10-09：窄屏预览框只有半屏，选「频率」「词典名」
      // 还得自己去预览里上下找）。同一部位改属性不滚，免得拖滑块时画面来回跳。
      if (highlightSelector && highlightSelector !== window.__fushiStylePreviewLastSel) {
        window.__fushiStylePreviewLastSel = highlightSelector;
        var target = document.querySelector(highlightSelector);
        if (target && target.scrollIntoView) {
          target.scrollIntoView({ block: 'nearest', inline: 'nearest' });
        }
      }
    };

    document.addEventListener('mousemove', function (e) {
      var hit = partAt(e.target);
      var el = hit ? e.target.closest(hit.selector) : null;
      if (el === hoverEl) return;
      if (hoverEl) hoverEl.style.removeProperty('cursor');
      hoverEl = el;
      if (hoverEl) hoverEl.style.setProperty('cursor', 'pointer');
    }, true);

    // 捕获阶段 + 阻断：popup.js 自己在词头/折叠三角/制卡按钮上都挂了点击，
    // 预览里那些行为（播音频、制卡、展开）都不该发生。
    document.addEventListener('click', function (e) {
      var hit = partAt(e.target);
      if (!hit) return;
      e.preventDefault();
      e.stopPropagation();
      if (window.flutter_inappwebview) {
        window.flutter_inappwebview.callHandler('fushiStylePickPart', hit.name);
      }
    }, true);
  })();
''';
