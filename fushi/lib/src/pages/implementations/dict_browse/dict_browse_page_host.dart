import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_reader.dart';
import 'package:fushi/src/pages/implementations/dictionary_page_mixin.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart'
    show DictionaryPopupShortcutRouting;
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';

/// 把词典页（[DictionaryPageMixin] 宿主）接成阅读区的宿主：阅读区 WebView 的划词 / 链接
/// 退路走宿主页的查词弹窗栈（根 Overlay，BUG-3685 的路由跟随照旧），制卡 / 收藏 / 高级
/// 制卡与查词结果区同一套回调（spec §6.1「制卡走现有 onMineEntry 字段链」）。
class DictBrowsePageHost implements DictBrowseReaderHost {
  DictBrowsePageHost({
    required this.page,
    required this.pushPopup,
    required this.syncPopupOverlay,
    required this.advancedMiningOpenerFor,
  });

  /// 宿主页的 `advancedMiningOpenerFor`（受保护成员，由宿主页转交）。
  final OpenAdvancedMiningCallback? Function(
    GlobalKey<DictionaryPopupWebViewState> webViewKey,
  )
  advancedMiningOpenerFor;

  final DictionaryPageMixin page;

  /// 宿主页的 `_pushNestedPopup`（[screenRect] 已是屏幕坐标）。
  final void Function(
    String text,
    Rect screenRect,
    List<FushiRubySpan> rubySpans,
    String contextSentence,
  )
  pushPopup;

  /// 宿主页的 `_syncPopupOverlay`：每帧后把弹窗栈同步到根 Overlay。
  final VoidCallback syncPopupOverlay;

  Rect _screenRect(GlobalKey<DictionaryPopupWebViewState> key, Rect local) {
    if (local == Rect.zero) return Rect.zero;
    return popupWordScreenRect(
      webViewKey: key,
      localRect: local,
      fallback: local,
    );
  }

  @override
  void lookupLinkText(
    GlobalKey<DictionaryPopupWebViewState> webViewKey,
    String text,
    Rect localRect,
  ) {
    pushPopup(
      text,
      _screenRect(webViewKey, localRect),
      const <FushiRubySpan>[],
      '',
    );
  }

  @override
  Widget buildArticleWebView({
    required GlobalKey<DictionaryPopupWebViewState> webViewKey,
    required DictionarySearchResult result,
    required DictionaryArticlePresentation article,
    required void Function(String href, String text, Rect localRect)
    onEntryLink,
    required VoidCallback onRendered,
    ValueChanged<int>? onSwipe,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) => syncPopupOverlay());
    // 与查词结果区同一做法（BUG-054）：WebView 整块在中和器下渲染（净缩放 = 1），否则被
    // 全局「界面大小」的 FittedBox 拉糊（DictionaryPopupWebView 对此有断言）。
    return FushiAppUiScaleNeutralizer(
      child: DictionaryPopupWebView(
        key: webViewKey,
        // 阅读区是页面正文、不是弹窗：不登记弹窗快捷键（同查词结果区）。
        shortcutRouting: DictionaryPopupShortcutRouting.none,
        result: result,
        article: article,
        onEntryLink: onEntryLink,
        onArticleSwipe: onSwipe,
        onTextSelected:
            (
              String text,
              Rect localRect,
              List<FushiRubySpan> rubySpans,
              String contextSentence,
            ) => pushPopup(
              text,
              _screenRect(webViewKey, localRect),
              rubySpans,
              contextSentence,
            ),
        onLinkClick: (String query, Rect localRect) =>
            lookupLinkText(webViewKey, query, localRect),
        onMineEntry: page.onMineEntry,
        onUpdateEntry: page.onUpdateEntry,
        onDuplicateCheck: page.checkDuplicate,
        onOverwriteTargetNoteId: page.findOverwriteTargetNoteId,
        onMinedCardAction:
            (Map<String, String> fields, {bool openChooser = false}) =>
                page.onMinedCardAction(fields, openChooser: openChooser),
        onQueueOverwrite: page.onQueueOverwrite,
        onOpenInAnki: page.onOpenInAnki,
        onFavoriteEntry: (Map<String, String> fields) =>
            page.onFavoriteEntry(fields),
        onFavoriteCheck: page.onFavoriteCheck,
        onOpenAdvancedMining: advancedMiningOpenerFor(webViewKey),
        onRendered: onRendered,
        // 阅读区填满一块固定大区域：Windows WebView2 渲染完补一次表面 nudge（TODO-1152）。
        nudgeSurfaceOnRender: true,
      ),
    );
  }
}
