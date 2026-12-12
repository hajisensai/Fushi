import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/components/fushi_action_menu.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 宿主页（词典页）给阅读区的接线：阅读区的 WebView 要挂宿主页的查词弹窗栈与制卡回调
/// （`DictionaryPageMixin` 那一整套），这些只有宿主页 State 拿得到，所以 WebView 由宿主
/// 造、阅读区只给内容与链接回调。
abstract interface class DictBrowseReaderHost {
  /// 造整条阅读的 WebView。[onEntryLink]：正文链接（原始 href）；[onRendered]：渲染
  /// 完成（滚到待定锚点用）；[onSwipe]：横排时页面里认出的左右滑（1 = 下一条）。
  Widget buildArticleWebView({
    required GlobalKey<DictionaryPopupWebViewState> webViewKey,
    required DictionarySearchResult result,
    required DictionaryArticlePresentation article,
    required void Function(String href, String text, Rect localRect)
    onEntryLink,
    required VoidCallback onRendered,
    ValueChanged<int>? onSwipe,
  });

  /// 链接在翻阅里解析不到：退回现有行为，用可见文字弹查词弹窗（spec §6.2 第 4 步）。
  void lookupLinkText(
    GlobalKey<DictionaryPopupWebViewState> webViewKey,
    String text,
    Rect localRect,
  );
}

/// 阅读区（宽屏右栏 / 窄屏词条页共用）：工具栏（后退、展开、词典标识 + 词头、竖排、
/// 字号、制卡）+ 整条阅读 WebView + 底部上一条 / 下一条（spec §6、设计稿 ②③④）。
class DictBrowseReader extends StatefulWidget {
  const DictBrowseReader({
    required this.controller,
    required this.host,
    required this.prefs,
    super.key,
    this.compact = false,
    this.expanded = false,
    this.onToggleExpanded,
    this.leading,
    this.swipeNavigation = false,
    this.onShowCandidates,
  });

  /// 链接解析出多个候选（spec §6.2 第 3 步）、候选已落进检索栏时：窄屏退回候选页。
  final VoidCallback? onShowCandidates;

  /// 窄屏词条页：左右滑 = 上一条 / 下一条（竖排时左右滑只滚动，spec §6.3）。
  final bool swipeNavigation;

  final DictBrowseController controller;
  final DictBrowseReaderHost host;
  final PreferencesRepository prefs;

  /// 窄屏词条页：工具栏由页面自己的顶栏承担时只画正文与底栏。
  final bool compact;

  /// 宽屏「展开阅读区」（收起左两栏）。
  final bool expanded;
  final VoidCallback? onToggleExpanded;

  /// 窄屏：工具栏最前的返回键（回候选页）。
  final Widget? leading;

  @override
  State<DictBrowseReader> createState() => DictBrowseReaderState();
}

class DictBrowseReaderState extends State<DictBrowseReader> {
  final GlobalKey<DictionaryPopupWebViewState> _webViewKey =
      GlobalKey<DictionaryPopupWebViewState>(debugLabel: 'dict-browse-article');

  /// 同一份内容（[DictBrowseArticle.serial]）只造一次结果对象：WebView 按结果身份
  /// 决定要不要重推。
  int? _resultSerial;
  DictionarySearchResult? _result;

  GlobalKey<DictionaryPopupWebViewState> get webViewKey => _webViewKey;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
    widget.prefs.addListener(_onController);
  }

  @override
  void didUpdateWidget(DictBrowseReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
    if (!identical(oldWidget.prefs, widget.prefs)) {
      oldWidget.prefs.removeListener(_onController);
      widget.prefs.addListener(_onController);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    widget.prefs.removeListener(_onController);
    super.dispose();
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  DictionarySearchResult _resultFor(DictBrowseArticle article) {
    if (_resultSerial == article.serial && _result != null) return _result!;
    final String word = article.location.kind == DictBrowseArticleKind.about
        ? t.dict_browse_about
        : article.location.key;
    _resultSerial = article.serial;
    return _result = DictionarySearchResult(
      searchTerm: word,
      entries: <DictionaryEntry>[
        for (final String html in article.records)
          DictionaryEntry(
            dictionaryName: article.dictionary,
            word: word,
            meaning: html,
          ),
      ],
    );
  }

  bool _verticalFor(String dictionary) =>
      widget.prefs.dictBrowseVerticalEnabled &&
      widget.prefs.dictBrowseVerticalOf(dictionary);

  Future<void> _onEntryLink(String href, String text, Rect localRect) async {
    final DictBrowseLinkOutcome outcome = await widget.controller.followLink(
      href,
    );
    if (!mounted) return;
    switch (outcome) {
      case DictBrowseLinkScroll(:final String anchor):
        _webViewKey.currentState?.scrollArticleToAnchor(anchor);
      case DictBrowseLinkUnresolved():
        if (text.trim().isNotEmpty) {
          widget.host.lookupLinkText(_webViewKey, text.trim(), localRect);
        }
      case DictBrowseLinkCandidates():
        widget.onShowCandidates?.call();
      case DictBrowseLinkOpened():
        break;
    }
  }

  void _onRendered() {
    final String? anchor = widget.controller.takePendingAnchor();
    if (anchor != null) _webViewKey.currentState?.scrollArticleToAnchor(anchor);
  }

  /// 左右滑翻条（窄屏词条页）。手势由页面里认（WebView 在 Flutter 手势竞技场里吃掉了
  /// 水平拖，外层 GestureDetector 拿不到，见 [DictionaryPopupWebView.onArticleSwipe]）。
  void _onSwipe(bool forward) {
    final DictBrowseArticle? article = widget.controller.article;
    if (article == null || _verticalFor(article.dictionary)) return;
    unawaited(
      forward ? widget.controller.goNext() : widget.controller.goPrevious(),
    );
  }

  Future<void> _pickFontScale(BuildContext anchorContext) async {
    const List<double> scales = <double>[0.85, 1.0, 1.15, 1.3, 1.5, 1.75];
    final double current = widget.prefs.dictBrowseFontScale;
    final double? picked = await showFushiActionMenu<double>(
      context: context,
      title: t.dict_browse_font_size,
      actions: <FushiMenuAction<double>>[
        for (final double s in scales)
          FushiMenuAction<double>(
            value: s,
            icon: (s - current).abs() < 0.01
                ? FushiIcons.check
                : FushiIcons.fontSize,
            label: '${(s * 100).round()}%',
          ),
      ],
    );
    if (picked != null) await widget.prefs.setDictBrowseFontScale(picked);
  }

  Future<void> _mine() async {
    await _webViewKey.currentState?.mineFirstVisibleEntry();
  }

  @override
  Widget build(BuildContext context) {
    final DictBrowseController controller = widget.controller;
    final DictBrowseArticle? article = controller.article;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!widget.compact) _buildToolbar(context, article),
        Expanded(child: _buildBody(context, article)),
        if (article != null &&
            (article.previous != null || article.next != null))
          DictBrowseNeighborBar(
            previous: article.previous,
            next: article.next,
            onPrevious: () => unawaited(controller.goPrevious()),
            onNext: () => unawaited(controller.goNext()),
          ),
      ],
    );
  }

  Widget _buildToolbar(BuildContext context, DictBrowseArticle? article) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final DictBrowseController controller = widget.controller;
    final String? dictionary = article?.dictionary;
    return Container(
      key: const ValueKey<String>('dict_browse_reader_toolbar'),
      height: 56,
      padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
            width: 0.5,
          ),
        ),
      ),
      child: Row(
        children: <Widget>[
          ?widget.leading,
          FushiIconButton(
            key: const ValueKey<String>('dict_browse_reader_back'),
            icon: FushiIcons.back,
            tooltip: t.dict_browse_back,
            enabled: controller.canGoBack,
            onTap: () => unawaited(controller.back()),
          ),
          if (widget.onToggleExpanded != null)
            FushiIconButton(
              key: const ValueKey<String>('dict_browse_reader_expand'),
              icon: widget.expanded
                  ? FushiIcons.fullscreenExit
                  : FushiIcons.fullscreen,
              tooltip: widget.expanded
                  ? t.dict_browse_collapse_reader
                  : t.dict_browse_expand_reader,
              onTap: widget.onToggleExpanded,
            ),
          Expanded(
            child: article == null
                ? const SizedBox.shrink()
                : DictBrowseArticleTitle(
                    dictionaryName: article.dictionary,
                    displayName: controller.displayNameOf(article.dictionary),
                    title: article.location.kind == DictBrowseArticleKind.about
                        ? t.dict_browse_about
                        : article.title,
                  ),
          ),
          if (dictionary != null && widget.prefs.dictBrowseVerticalEnabled)
            FushiIconButton(
              key: const ValueKey<String>('dict_browse_reader_vertical'),
              icon: FushiIcons.textVertical,
              tooltip: t.dict_browse_vertical_toggle,
              selected: widget.prefs.dictBrowseVerticalOf(dictionary),
              onTap: () => unawaited(
                widget.prefs.setDictBrowseVertical(
                  dictionary,
                  !widget.prefs.dictBrowseVerticalOf(dictionary),
                ),
              ),
            ),
          Builder(
            builder: (BuildContext anchor) => FushiIconButton(
              key: const ValueKey<String>('dict_browse_reader_font'),
              icon: FushiIcons.fontSize,
              tooltip: t.dict_browse_font_size,
              onTap: () => unawaited(_pickFontScale(anchor)),
            ),
          ),
          if (article != null &&
              article.records.isNotEmpty &&
              widget.leading != null)
            FushiIconButton(
              key: const ValueKey<String>('dict_browse_reader_mine'),
              icon: FushiIcons.add,
              tooltip: t.dict_browse_mine,
              onTap: () => unawaited(_mine()),
            )
          else if (article != null && article.records.isNotEmpty)
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: tokens.spacing.gap / 2,
              ),
              child: FushiFilledButton.tonalIcon(
                key: const ValueKey<String>('dict_browse_reader_mine'),
                onPressed: () => unawaited(_mine()),
                icon: const Icon(FushiIcons.add),
                label: Text(t.dict_browse_mine),
                size: FushiButtonSize.s,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, DictBrowseArticle? article) {
    final DictBrowseController controller = widget.controller;
    if (controller.articleFailed) {
      return DictBrowseErrorState(
        key: const ValueKey<String>('dict_browse_article_error'),
        onRetry: () => unawaited(controller.retryArticle()),
      );
    }
    if (article == null) {
      return Stack(
        children: <Widget>[
          Center(
            child: FushiPlaceholderMessage(
              icon: FushiIcons.books,
              message: t.dict_browse_reader_empty,
            ),
          ),
          Positioned.fill(
            child: FushiDeferredLoading(active: controller.articleLoading),
          ),
        ],
      );
    }
    if (article.records.isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.info,
          message: article.location.kind == DictBrowseArticleKind.about
              ? t.dict_browse_about_reimport
              : t.dict_browse_record_empty,
        ),
      );
    }
    final DictionaryArticlePresentation presentation =
        DictionaryArticlePresentation(
          dictionary: article.dictionary,
          vertical: _verticalFor(article.dictionary),
          scale: widget.prefs.dictBrowseFontScale,
          emptyLabel: t.dict_browse_record_all_hidden,
        );
    return Stack(
      children: <Widget>[
        Positioned.fill(
          // 换词条时正文淡入上移：入场包装按词条换 key 重挂（WebView 带 GlobalKey，随之
          // 搬家而不是重建；不用 AnimatedSwitcher——新旧两份会同时持有那个 GlobalKey）。
          child: FushiStaggeredEntrance(
            key: ValueKey<String>(
              'dict_browse_article_entrance:${article.serial}',
            ),
            index: 0,
            child: KeyedSubtree(
              key: const ValueKey<String>('dict_browse_article_webview'),
              child: widget.host.buildArticleWebView(
                webViewKey: _webViewKey,
                result: _resultFor(article),
                article: presentation,
                onEntryLink: (String href, String text, Rect rect) =>
                    unawaited(_onEntryLink(href, text, rect)),
                onRendered: _onRendered,
                onSwipe: widget.swipeNavigation && !presentation.vertical
                    ? (int dir) => _onSwipe(dir > 0)
                    : null,
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: FushiDeferredLoading(active: controller.articleLoading),
        ),
      ],
    );
  }
}
