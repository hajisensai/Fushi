import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_widgets.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_presentation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 宿主页（词典页）给阅读区的接线：阅读区的 WebView 要挂宿主页的查词弹窗栈与制卡回调
/// （`DictionaryPageMixin` 那一整套），这些只有宿主页 State 拿得到，所以正文表面由宿主
/// 造、阅读区只给内容与链接回调。
///
/// 依赖反转：dict_browse 只认这两个窄接口，不 import 查词弹窗那一簇
/// （`dictionary_popup_webview` / `dictionary_page_mixin` / `dictionary_popup_layer`），
/// 由词典页一侧实现并构造 `DictionaryPopupWebView`——否则词典页 → 翻阅 → 弹窗 → …… →
/// 词典页成环，翻阅整簇被卷进 import 大环（`import_cycle_guard_test`）。
abstract interface class DictBrowseReaderHost {
  /// 给一个阅读区发一块正文表面（阅读区 State 存活期间一直用它；宿主换了才重新要）。
  DictBrowseArticleSurface createArticleSurface();
}

/// 一个阅读区的整条阅读正文表面（宿主实现，背后是一个 `DictionaryPopupWebView`）。
abstract interface class DictBrowseArticleSurface {
  /// 造正文。[onEntryLink]：正文链接（原始 href）；[onRendered]：渲染完成（滚到待定
  /// 锚点用）；[onSwipe]：横排时页面里认出的左右滑（1 = 下一条）。
  Widget build({
    required DictionarySearchResult result,
    required DictionaryArticlePresentation article,
    required void Function(String href, String text, Rect localRect)
    onEntryLink,
    required VoidCallback onRendered,
    ValueChanged<int>? onSwipe,
  });

  /// 滚到正文里的锚点（`entry://X#id`、页内跳转）。
  void scrollToAnchor(String anchor);

  /// 工具栏「制卡」：可见的第一个词条。
  Future<void> mineFirstVisibleEntry();

  /// 链接在翻阅里解析不到：退回现有行为，用可见文字弹查词弹窗（spec §6.2 第 4 步）。
  void lookupLinkText(String text, Rect localRect);
}

/// 阅读区（宽屏右栏 / 窄屏词条页共用）：工具栏（后退、展开、词典标识 + 词头、
/// 字号滑块、制卡）+ 整条阅读 WebView + 底部上一条 / 下一条（spec §6、设计稿 ②③④）。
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

class DictBrowseReaderState extends State<DictBrowseReader>
    with StateResourceScope<DictBrowseReader> {
  late DictBrowseArticleSurface _surface = widget.host.createArticleSurface();

  /// 同一份内容（[DictBrowseArticle.serial]）只造一次结果对象：WebView 按结果身份
  /// 决定要不要重推。
  int? _resultSerial;
  DictionarySearchResult? _result;

  /// 监听槽位：didUpdateWidget 换了控制器 / 偏好时同一槽位重挂，旧的自动摘掉。
  static const Object _controllerSlot = #dictBrowseReaderController;
  static const Object _prefsSlot = #dictBrowseReaderPrefs;

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onController, slot: _controllerSlot);
    listenTo(widget.prefs, _onController, slot: _prefsSlot);
  }

  @override
  void didUpdateWidget(DictBrowseReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _onController, slot: _controllerSlot);
    }
    if (!identical(oldWidget.prefs, widget.prefs)) {
      listenTo(widget.prefs, _onController, slot: _prefsSlot);
    }
    if (!identical(oldWidget.host, widget.host)) {
      _surface = widget.host.createArticleSurface();
    }
  }

  /// 正文已经画出来的那一份（[DictBrowseArticle.serial]）。
  int? _renderedSerial;

  void _onController() {
    if (!mounted) return;
    setState(() {});
    // 同一词条里换了位置：正文就在画面上，直接滚；还没画完的等 [_onRendered]。
    final int? serial = widget.controller.article?.serial;
    if (serial != null && serial == _renderedSerial) _scrollToPendingAnchor();
  }

  void _scrollToPendingAnchor() {
    final String? anchor = widget.controller.takePendingAnchor();
    if (anchor != null) _surface.scrollToAnchor(anchor);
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
            reading: '',
            meaning: html,
          ),
      ],
    );
  }

  /// 排向只看词典自己声明的（`settings.ini` 的 direction）：为横排排的版硬转竖排、或反过来，
  /// 不少词典会整页显示不出来，所以不给切换。
  bool _verticalFor(String dictionary) =>
      widget.controller.traitsOf(dictionary).vertical;

  Future<void> _onEntryLink(String href, String text, Rect localRect) async {
    final DictBrowseLinkOutcome outcome = await widget.controller.followLink(
      href,
    );
    if (!mounted) return;
    switch (outcome) {
      case DictBrowseLinkScroll(:final String anchor):
        _surface.scrollToAnchor(anchor);
      case DictBrowseLinkUnresolved():
        if (text.trim().isNotEmpty) {
          _surface.lookupLinkText(text.trim(), localRect);
        }
      case DictBrowseLinkCandidates():
        widget.onShowCandidates?.call();
      case DictBrowseLinkOpened():
        break;
    }
  }

  void _onRendered() {
    _renderedSerial = widget.controller.article?.serial;
    _scrollToPendingAnchor();
  }

  /// 左右滑翻条（窄屏词条页）。手势由页面里认（WebView 在 Flutter 手势竞技场里吃掉了
  /// 水平拖，外层 GestureDetector 拿不到，见 `DictionaryPopupWebView.onArticleSwipe`）。
  void _onSwipe(bool forward) {
    final DictBrowseArticle? article = widget.controller.article;
    if (article == null || _verticalFor(article.dictionary)) return;
    unawaited(
      forward ? widget.controller.goNext() : widget.controller.goPrevious(),
    );
  }

  /// 正在拖的字号；松手（或停一会）才落盘。
  double? _draggedScale;
  Timer? _scaleSave;

  double get _fontScale => _draggedScale ?? widget.prefs.dictBrowseFontScale;

  void _onFontScale(double value) {
    setState(() => _draggedScale = value);
    // 键盘 / 滚轮调不一定有「松手」：停下来也存。
    _scaleSave?.cancel();
    _scaleSave = Timer(const Duration(milliseconds: 400), _saveFontScale);
  }

  void _saveFontScale() {
    _scaleSave?.cancel();
    _scaleSave = null;
    final double? value = _draggedScale;
    if (value == null) return;
    unawaited(
      widget.prefs.setDictBrowseFontScale(value).whenComplete(() {
        if (mounted && _draggedScale == value) {
          setState(() => _draggedScale = null);
        }
      }),
    );
  }

  @override
  void dispose() {
    _saveFontScale();
    super.dispose();
  }

  /// 窄屏：字号滑块那一行开着没有（宽屏滑块常驻在工具栏里）。
  bool _fontRowOpen = false;

  Widget _buildFontSlider(BuildContext context) => Semantics(
    label: t.dict_browse_font_size,
    child: adaptiveSlider(
      context: context,
      value: _fontScale,
      min: PreferencesRepository.dictBrowseFontScaleMin,
      max: PreferencesRepository.dictBrowseFontScaleMax,
      divisions: 26,
      label: '${(_fontScale * 100).round()}%',
      onChanged: _onFontScale,
      onChangeEnd: (_) => _saveFontScale(),
    ),
  );

  Future<void> _mine() => _surface.mineFirstVisibleEntry();

  @override
  Widget build(BuildContext context) {
    final DictBrowseController controller = widget.controller;
    final DictBrowseArticle? article = controller.article;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!widget.compact)
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool inlineFont = constraints.maxWidth >= 640;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildToolbar(context, article, inlineFont: inlineFont),
                  FushiAnimatedSize(
                    duration: fushiMotionDuration(context, FushiMotion.medium),
                    curve: FushiMotion.standard,
                    alignment: Alignment.topCenter,
                    child: _fontRowOpen && !inlineFont
                        ? Padding(
                            key: const ValueKey<String>(
                              'dict_browse_reader_font_slider',
                            ),
                            padding: EdgeInsets.symmetric(
                              horizontal: FushiDesignTokens.of(
                                context,
                              ).spacing.gap,
                            ),
                            child: _buildFontSlider(context),
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                ],
              );
            },
          ),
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

  Widget _buildToolbar(
    BuildContext context,
    DictBrowseArticle? article, {
    required bool inlineFont,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final DictBrowseController controller = widget.controller;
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
          if (inlineFont) ...<Widget>[
            FushiTooltip(
              message: t.dict_browse_font_size,
              child: const Icon(FushiIcons.fontSize),
            ),
            SizedBox(
              key: const ValueKey<String>('dict_browse_reader_font_slider'),
              width: 168,
              child: _buildFontSlider(context),
            ),
          ] else
            FushiIconButton(
              key: const ValueKey<String>('dict_browse_reader_font'),
              icon: FushiIcons.fontSize,
              tooltip: t.dict_browse_font_size,
              selected: _fontRowOpen,
              onTap: () => setState(() => _fontRowOpen = !_fontRowOpen),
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
          scale: _fontScale,
          emptyLabel: t.dict_browse_record_all_hidden,
        );
    return Stack(
      children: <Widget>[
        Positioned.fill(
          // 入场只在阅读区第一次出现时播。换词条不播：此刻 WebView 里还是上一条（新的一条
          // 备好才换，见 popup.js __fushiArticleHold），再淡入一遍就是把旧正文闪一下。
          child: FushiStaggeredEntrance(
            key: const ValueKey<String>('dict_browse_article_entrance'),
            index: 0,
            child: KeyedSubtree(
              key: const ValueKey<String>('dict_browse_article_webview'),
              child: _surface.build(
                result: _resultFor(article),
                article: presentation,
                onEntryLink: (String href, String text, Rect rect) =>
                    unawaited(_onEntryLink(href, text, rect)),
                onRendered: _onRendered,
                // 竖排页左右滑只滚动，由页面自己认：竖排词典里也有横排的附录。
                onSwipe: widget.swipeNavigation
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
