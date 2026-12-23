import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show MatrixUtils, RenderParagraph, RenderStack;
import 'package:flutter/services.dart';
import 'package:fushi/src/lookup/latin_word_lookup.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/popup_document_skin.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/misc/lookup_input_limits.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/content_text_direction.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';

/// 查词弹窗 headword 的字号，单位逻辑像素。
///
/// BUG-175 / TODO-222 要求源文本条与弹窗 headword **同级**；那个 headword 不是
/// Flutter 排版角色，而是 WebView 里 `assets/popup/popup.css` 的
/// `.expression { font-size: 26px }`。所以这个数字是**跨边界对齐常量**，不是本地
/// 重新拍板的 MD3 字号——守卫用 `m3e_design_system_static_test.dart` 的
/// 「source lookup strip headword size stays pinned to the popup CSS」把它与
/// popup.css 钉在一起，改哪边都会红。
///
/// BUG-1425：这里曾写成 `pageTitle.apply(fontSizeFactor: 26 / pageTitle.fontSize)`
/// —— 读一个设计令牌只为把它整除掉。那个写法有两宗罪：① 文件里一个 `fontSize:`
/// 都不剩，MD3 守卫的子串判据天然扫不到，等于绕过门禁；② 谁把 `pageTitle` 调大，
/// 因子会自动补偿回 26，改动零反馈、静默失效。现在明写字号、明说它对齐谁。
const double kPopupHeadwordFontSize = 26.0;

/// 源文本条上「当前被查中的那个词」的跨度，单位是**字素簇**（与本条逐字渲染同
/// 坐标系，见 [SourceLookupTextPanel] 的 `chars`）。
///
/// 与 Yomitan 扫描高亮同义：查词是从被点的那个字**到串尾**的一段后缀，引擎再对它
/// 做最长匹配；这个跨度就是引擎真正吃下去的那几个字，让用户看得见「这次查的是
/// 『と言い』还是『言い』」。UTF-16 → 字素簇的换算由
/// [resolveSourceLookupHighlight] 负责，本类只承载换算结果。
@immutable
class SourceLookupHighlight {
  const SourceLookupHighlight({required this.start, required this.length});

  /// 首个被高亮的字素簇下标。
  final int start;

  /// 被高亮的字素簇个数（恒 >= 1；引擎零命中时退化成「只框住被点的那个字」）。
  final int length;

  @override
  bool operator ==(Object other) =>
      other is SourceLookupHighlight &&
      other.start == start &&
      other.length == length;

  @override
  int get hashCode => Object.hash(start, length);

  @override
  String toString() => 'SourceLookupHighlight(start: $start, length: $length)';
}

/// 把引擎回报的匹配长度换算成源文本条的字素簇跨度。
///
/// 三个坐标系必须对齐，少一个都会画歪：
///   1. [tappedGraphemeIndex] 是**本条渲染的字素簇**下标（用户点的那个字）；
///   2. [matchedUnits]（`lookupHighlightCharCount` / `bestLength`）是 **UTF-16 code
///      unit** 数，且以 `normalizeLookupTerm` **剥掉句首标点之后**的串为坐标系；
///   3. [leadingStripUnits]（`AppModel.lookupLeadingStripUnits`）就是那段被剥掉的
///      句首长度——不右移它，高亮会左吞进句首括号、右缺词尾（BUG-773 同一个坑）。
///
/// 逐字素簇累加 UTF-16 长度来定位，而不是 `substring(strip, strip + matched)` 再数
/// 字素簇：匹配长度落在代理对 / 组合字中间时 `substring` 会劈出孤立代理项，数出来的
/// 长度不是用户看到的字数。这里改成「取足以覆盖该 code unit 区间的最少字素簇」，
/// 宁可整字多框一个，也绝不把一个字劈成两半。
///
/// [matchedUnits] <= 0（无词条）时退化成只框被点的那个字：查不到东西也得让用户看见
/// 自己点在哪，而不是整条没有任何反馈。
SourceLookupHighlight resolveSourceLookupHighlight({
  required String query,
  required int tappedGraphemeIndex,
  required int matchedUnits,
  required int leadingStripUnits,
}) {
  final int base = tappedGraphemeIndex < 0 ? 0 : tappedGraphemeIndex;
  if (query.isEmpty) {
    return SourceLookupHighlight(start: base, length: 1);
  }
  final int strip = leadingStripUnits < 0 ? 0 : leadingStripUnits;
  final int endUnits = strip + (matchedUnits > 0 ? matchedUnits : 1);

  int consumedUnits = 0;
  int consumedGraphemes = 0;
  int? startGrapheme;
  for (final String grapheme in query.characters) {
    if (startGrapheme == null && consumedUnits >= strip) {
      startGrapheme = consumedGraphemes;
    }
    if (startGrapheme != null && consumedUnits >= endUnits) break;
    consumedUnits += grapheme.length;
    consumedGraphemes += 1;
  }
  // strip 覆盖整串（整段都是标点）时循环走完仍未定起点，退化到串尾。
  startGrapheme ??= consumedGraphemes;
  final int length = consumedGraphemes - startGrapheme;
  return SourceLookupHighlight(
    start: base + startGrapheme,
    length: length < 1 ? 1 : length,
  );
}

/// 源文本条是否只是在重复结果卡的词头：整段源文本恰好被一次扫描高亮从头到尾框住
/// （搜索框直接查一个词的常态）。此时条上没有可供 Yomitan 式扫描的余文，而结果卡
/// 词头又把同一个词带注音大字画了一遍，宿主应收起这条。[highlight] 为 null（还没
/// 有命中跨度）时不判重复。
bool isSourceStripRedundant({
  required String text,
  required SourceLookupHighlight? highlight,
}) {
  if (highlight == null) return false;
  final String trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  return highlight.start == 0 && highlight.length >= trimmed.characters.length;
}

/// 一次「扫描查词」的发起点：交给引擎的那段串，以及它在源文本条上的起始字素簇。
///
/// 源文本条上点第 n 个字，查的是「从该字到串尾」的后缀（[SourceLookupTextPanel]
/// 的 `onLookup`）。引擎的候选串全部是查询串的**前缀**，所以命中段的起点恒为
/// [query] 的串首，而 [charIndex] 就是那个串首落在条上的位置——把两者绑成一个值，
/// 异步结果回来时才能把匹配长度还给**发起那一次**的位置（见
/// [resolveSourceLookupHighlight]）。主查词是同一件事的退化情形：整条就是查询串，
/// [charIndex] = 0。
@immutable
class SourceLookupScan {
  const SourceLookupScan({required this.query, required this.charIndex});

  /// 从源文本条回报的原始后缀构造，把串首空白折进 [charIndex]。
  ///
  /// 查词管线一律 `trim()` 查询串，而 [SourceLookupTextPanel] 回报的下标指的是**未
  /// trim** 的那个字。用户点在词与词之间的空白上时两者就错开一位，高亮会框住那个
  /// 空白、而不是引擎真正吃下去的第一个字。
  factory SourceLookupScan.fromSuffix({
    required String suffix,
    required int charIndex,
  }) {
    final int leadingBlank = suffix.characters
        .takeWhile((String grapheme) => grapheme.trim().isEmpty)
        .length;
    return SourceLookupScan(
      query: suffix.trim(),
      charIndex: charIndex + leadingBlank,
    );
  }

  /// 交给引擎的串（源文本条从 [charIndex] 起的后缀 / 主查词的整个查询串）。
  final String query;

  /// [query] 的串首在源文本条渲染序列里的字素簇下标。
  final int charIndex;

  @override
  bool operator ==(Object other) =>
      other is SourceLookupScan &&
      other.query == query &&
      other.charIndex == charIndex;

  @override
  int get hashCode => Object.hash(query, charIndex);

  @override
  String toString() => 'SourceLookupScan(query: $query, charIndex: $charIndex)';
}

/// 把整句 [text] 里的 UTF-16 下标 [unitIndex] 换成源文本条上的字素簇下标。
///
/// 源文本条渲染的是 `text.trim()` 的字素簇（见 [SourceLookupTextPanel]），而外部入口
/// （截屏识字 / 悬浮字幕点字）报的是原生字符串里的 UTF-16 下标。越界钳到首 / 末字，
/// 空串返回 -1。
int sourceGraphemeIndexOfUnit(String text, int unitIndex) {
  final String trimmed = text.trim();
  if (trimmed.isEmpty) return -1;
  final int leading = text.length - text.trimLeft().length;
  final int unit = unitIndex - leading;
  int consumed = 0;
  int index = 0;
  for (final String grapheme in trimmed.characters) {
    consumed += grapheme.length;
    if (unit < consumed) return index;
    index++;
  }
  return index - 1;
}

/// 源文本条上逐个可点的字（字素簇）：`text.trim()` 按查词输入上限截断。
///
/// 应用内的 [SourceLookupTextPanel] 与应用外覆盖窗的源文本条（popup.js 只按这份
/// 序列逐字渲染、回报下标，自己不切分）都从这里取，[sourceLookupSuffixAt] 的下标也
/// 落在这份序列上——三处同一坐标系。
List<String> sourceLookupStripGraphemes(String text) =>
    // BUG-442：渲染与点字同一上限，可点字符与后缀一一对应。
    text.trim().characters.take(kMaxLookupInputChars).toList(growable: false);

/// 源文本条上点第 [graphemeIndex] 个字时要查的后缀与实际起点（字素簇下标）。
///
/// 与 [SourceLookupTextPanel] 的点字同一规则：按查词输入上限截断，拉丁单词从词首
/// 起查（与视频字幕点词同口径）。下标越界返回 null。
({String suffix, int start})? sourceLookupSuffixAt(
  String text,
  int graphemeIndex,
) {
  final List<String> capped = sourceLookupStripGraphemes(text);
  if (graphemeIndex < 0 || graphemeIndex >= capped.length) return null;
  final int start = latinGraphemeWordStart(capped, graphemeIndex);
  return (suffix: capped.skip(start).join(), start: start);
}

/// 应用外查词浮窗（Android 系统文本选择菜单）里原文视口占工具栏下可用高度的比例。
const double kExternalSourceViewportFraction = 1 / 3;

/// 应用内词典页与嵌入式词典（双屏伴屏）里原文视口占可用高度的比例。窗口更大、
/// 原文是主角之一，上限比外部浮窗高；超过就和外部浮窗一样在原文区内独立滚动。
const double kInAppSourceViewportFraction = 1 / 2;

/// 查词原文的限高视口：短原文按内容高度显示，超过 [maxHeight] 就在自己的视口里
/// 独立滚动（带滚动条），下方结果 WebView 始终是固定大小的兄弟节点。
///
/// 为什么不让原文与结果整页一起滚（PR #4100 初版做法）：结果是平台视图，放进
/// `SliverFillRemaining` 会随外层滚动逐帧改高度（Windows WebView2 每帧 put_Bounds，
/// 撞 TODO-1152 下半屏黑；Android 平台视图逐帧 resize 掉帧），而且原文滚出视口后
/// 拖动 / 滚轮都被 WebView 吃掉，滚不回原文。限高视口让两块各滚各的，结果区尺寸
/// 只随窗口变化。
class BoundedSourceLookupViewport extends StatelessWidget {
  const BoundedSourceLookupViewport({
    required this.controller,
    required this.maxHeight,
    required this.child,
    super.key,
    this.scrollKey,
  });

  /// 原文视口自己的滚动控制器，由宿主持有（换请求时宿主负责 `jumpTo(0)`）。
  final ScrollController controller;

  /// 原文视口的高度上限，单位逻辑像素。
  final double maxHeight;

  /// 原文内容（通常是 [SourceLookupTextPanel]）。
  final Widget child;

  /// 挂在内层 [SingleChildScrollView] 上的 key，供测试与守卫定位视口。
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: FushiScrollbar(
        controller: controller,
        thumbVisibility: null,
        child: SingleChildScrollView(
          key: scrollKey,
          controller: controller,
          primary: false,
          child: child,
        ),
      ),
    );
  }
}

class SourceLookupTextPanel extends StatefulWidget {
  const SourceLookupTextPanel({
    required this.text,
    required this.onLookup,
    super.key,
    this.coordinateSpaceKey,
    this.dictionaryHeadwordScale = 1.0,
    this.globalCoordinates = false,
    this.highlight,
    this.revealHighlight = false,
    this.initialCharIndex = -1,
  });

  final String text;

  /// 本条放在 [BoundedSourceLookupViewport] 里时置 true：被选中的字（[highlight]
  /// 起点，没有高亮时取 [initialCharIndex]）不在原文视口内就只滚这个视口把它露出来，
  /// 不动结果区或外层宿主。其他源文本条保持原行为。
  final bool revealHighlight;

  /// 还没有 [highlight] 时要露出的字素簇下标（外部入口被点的那个字）；-1 表示没有。
  final int initialCharIndex;

  /// 点中（或 Shift 悬停）某个字：回报「从该字到串尾」的查询串、该字的矩形，以及
  /// 该字在本条渲染序列里的**字素簇下标**。
  ///
  /// 下标是宿主定位命中高亮的锚（[resolveSourceLookupHighlight] 的
  /// `tappedGraphemeIndex`）。它由本条显式回报而不是让宿主拿 query 长度反推：反推
  /// 依赖「query 恒为 text 的后缀」这条本条内部约定（还叠着 [kMaxLookupInputChars]
  /// 截断），约定一改宿主就静默画歪；而且异步查词回来时用户可能已经点了别的字，
  /// 宿主必须能把回报的长度绑回**发起那一次**的下标，不能读本条的当前态。
  final void Function(String query, Rect localRect, int charIndex) onLookup;
  final GlobalKey? coordinateSpaceKey;
  final double dictionaryHeadwordScale;

  /// 当前被查中的那个词在本条上的跨度（Yomitan 式扫描高亮）；null 时不画框。
  ///
  /// 由宿主持有而非本条自持：跨度长度要等引擎回报匹配长度才知道，是一次**异步**
  /// 结果；本条只知道用户点了哪个字。宿主把「哪次点击 → 哪个长度」配对好再传下来，
  /// 迟到的结果就不会盖到用户后来点的那个字上。
  final SourceLookupHighlight? highlight;

  /// 命中高亮是否走 M3E tonal 口径（`primaryContainer` 底 + `onPrimaryContainer` 字、
  /// 整词两端收成胶囊圆角）：与查词结果 WebView 挂不挂 `html.fushi-m3e` 同一判据
  /// （[popupDocumentM3eLayer]），popup.css 在该层让卡内命中同样走 primaryContainer；
  /// 否则是与 `--fushi-primary-highlight`（主色 35%）同色的非 M3E 口径。同一次查词
  /// 的源文本条与结果卡同色（用户 2026-10-10 拍板，BUG-3267）——由本组件按主题
  /// 自己判，宿主不传，两个宿主不会各判各的。
  static bool tonalHighlightOf(BuildContext context) =>
      popupDocumentM3eLayer(Theme.of(context), eink: isEinkTheme(context));

  /// TODO-617: [onLookup] reports the tapped char rect in **screen (global)**
  /// coordinates instead of [coordinateSpaceKey]-local. The home dictionary tab
  /// lifts its popup stack into the root Overlay (full window, net scale = 1), so
  /// the source-text panel must feed selection rects in that same screen space or
  /// the popup is offset by the result sub-area origin. Defaults to false to keep
  /// the old panel-local semantics (the Android standalone lookup window
  /// popup_dictionary_page keeps positioning via coordinateSpaceKey, unchanged).
  final bool globalCoordinates;

  @override
  State<SourceLookupTextPanel> createState() => _SourceLookupTextPanelState();
}

class _SourceLookupTextPanelState extends State<SourceLookupTextPanel> {
  int? _lastShiftHoverIndex;
  final GlobalKey _paragraphKey = GlobalKey();
  bool _revealPending = true;
  List<GraphemeUtf16Range> _lastRanges = const <GraphemeUtf16Range>[];
  String _lastCappedText = '';

  @override
  void didUpdateWidget(SourceLookupTextPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.highlight?.start != widget.highlight?.start ||
        oldWidget.initialCharIndex != widget.initialCharIndex ||
        oldWidget.revealHighlight != widget.revealHighlight) {
      _revealPending = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _revealPending = true;
  }

  void _revealSelectedGlyph() {
    if (!mounted || !widget.revealHighlight) return;
    final int selectedIndex =
        widget.highlight?.start ?? widget.initialCharIndex;
    if (selectedIndex < 0 || selectedIndex >= _lastRanges.length) return;
    final BuildContext? paragraphContext = _paragraphKey.currentContext;
    if (paragraphContext == null) return;
    final RenderParagraph? paragraph = findDescendantRenderParagraph(
      paragraphContext.findRenderObject(),
    );
    final ScrollableState? scrollable = Scrollable.maybeOf(paragraphContext);
    final RenderObject? viewport = scrollable?.context.findRenderObject();
    if (paragraph == null ||
        !paragraph.attached ||
        !paragraph.hasSize ||
        viewport is! RenderBox) {
      return;
    }
    final GraphemeUtf16Range range = _lastRanges[selectedIndex];
    final Rect localRect = paragraphRangeLocalRect(
      paragraph,
      range.start,
      range.end,
    );
    if (localRect.isEmpty) return;
    final Rect inViewport = MatrixUtils.transformRect(
      paragraph.getTransformTo(viewport),
      localRect,
    );
    if (inViewport.top >= 0 && inViewport.bottom <= viewport.size.height) {
      return;
    }
    // Reveal only this source viewport, never the definition or its host.
    final ScrollPosition position = scrollable!.position;
    final double target =
        (position.pixels + inViewport.center.dy - viewport.size.height / 2)
            .clamp(position.minScrollExtent, position.maxScrollExtent);
    position.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) {
    final String trimmed = widget.text.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();

    // 视口跟着窗口尺寸变（外部浮窗缩小、伴屏旋转）时被选中的字可能被挤出原文视口：
    // 订阅窗口尺寸，尺寸一变就走 didChangeDependencies 重新排一次 reveal。
    if (widget.revealHighlight) MediaQuery.sizeOf(context);
    if (widget.revealHighlight && _revealPending) {
      _revealPending = false;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _revealSelectedGlyph(),
      );
    }
    final ThemeData theme = Theme.of(context);
    // BUG-442 / BUG-6391：仍按 kMaxLookupInputChars 截断字素簇（与后缀真值同一上限），
    // 并整段交给单一 `Text.rich` 塑形（不再逐字建 widget 塞进 Wrap）：阿拉伯 / 波斯文
    // 保持连写、成对标点镜像与 UAX#9 换行重排，同时彻底消除逐字千级 widget 节点开销。
    final List<String> chars = sourceLookupStripGraphemes(trimmed);
    final String cappedText = chars.join();
    final List<GraphemeUtf16Range> ranges = cappedText == _lastCappedText
        ? _lastRanges
        : graphemeUtf16Ranges(cappedText);
    _lastCappedText = cappedText;
    _lastRanges = ranges;

    final TextDirection textDirection = contentTextDirection(cappedText);
    final TextStyle charStyle = _dictionaryHeadwordTextStyle(
      context,
    ).copyWith(color: theme.colorScheme.onSurface, height: 1.5);
    // 命中高亮底色与弹窗 WebView 内的命中同一口径：M3E 下是 popup.css
    // `html.fushi-m3e` 段的 primaryContainer，否则是 `--fushi-primary-highlight`
    // （`popup_theme_css.dart` 的 `cssRgba035(scheme.primary)`）。
    final bool tonalHighlight = SourceLookupTextPanel.tonalHighlightOf(context);
    final Color highlightColor = tonalHighlight
        ? theme.colorScheme.primaryContainer
        : theme.colorScheme.primary.withValues(alpha: 0.35);
    final double highlightCornerRadius = tonalHighlight
        ? 10.0
        : FushiDesignTokens.of(context).radii.chipCorner.x;

    final SourceLookupHighlight? highlight = widget.highlight;
    final bool validHighlight =
        highlight != null &&
        highlight.length > 0 &&
        highlight.start >= 0 &&
        highlight.start < ranges.length;
    ShapedParagraphHighlightSpec? highlightSpec;
    int hlUtf16Start = 0;
    int hlUtf16End = 0;
    if (validHighlight) {
      final int lastGrapheme = (highlight.start + highlight.length - 1).clamp(
        highlight.start,
        ranges.length - 1,
      );
      hlUtf16Start = ranges[highlight.start].start;
      hlUtf16End = ranges[lastGrapheme].end;
      highlightSpec = ShapedParagraphHighlightSpec(
        utf16Start: hlUtf16Start,
        utf16End: hlUtf16End,
        color: highlightColor,
        textDirection: textDirection,
        cornerRadius: highlightCornerRadius,
      );
    }

    Widget textWidget = tonalHighlight && highlightSpec != null
        ? Text.rich(
            TextSpan(
              children: <InlineSpan>[
                if (hlUtf16Start > 0)
                  TextSpan(text: cappedText.substring(0, hlUtf16Start)),
                TextSpan(
                  text: cappedText.substring(hlUtf16Start, hlUtf16End),
                  style: TextStyle(color: theme.colorScheme.onPrimaryContainer),
                ),
                if (hlUtf16End < cappedText.length)
                  TextSpan(text: cappedText.substring(hlUtf16End)),
              ],
            ),
            key: _paragraphKey,
            style: charStyle,
            textAlign: TextAlign.start,
            textDirection: textDirection,
          )
        : Text(
            cappedText,
            key: _paragraphKey,
            style: charStyle,
            textAlign: TextAlign.start,
            textDirection: textDirection,
          );
    if (highlightSpec != null) {
      textWidget = ShapedParagraphDecoration(
        highlight: highlightSpec,
        child: textWidget,
      );
    }

    // 占满父级宽度并按内容方向对齐（BUG-175 / BUG-6191）：LTR 内容钉左上角，
    // RTL 内容钉右上角，不继承界面方向，也不受父级 Column 默认居中影响。
    return ContentDirectionality(
      text: cappedText,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onHover: (PointerHoverEvent event) =>
                _handleShiftHover(event.position, context),
            onExit: (_) => _lastShiftHoverIndex = null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (TapUpDetails details) =>
                  _handleTapAt(details.globalPosition, context),
              child: textWidget,
            ),
          ),
        ),
      ),
    );
  }

  /// 字体族 / 字重 / 颜色仍取 MD3 的 [FushiTypeRoles.pageTitle] 标题角色；
  /// 只有**字号**按 [kPopupHeadwordFontSize] 与弹窗 headword 对齐，再乘用户的
  /// 词典字号比例。
  TextStyle _dictionaryHeadwordTextStyle(BuildContext context) {
    final TextStyle base = FushiDesignTokens.of(context).type.pageTitle;
    final double requestedScale = widget.dictionaryHeadwordScale;
    final double safeScale = requestedScale.isFinite && requestedScale > 0
        ? requestedScale
        : 1.0;
    return base.copyWith(fontSize: kPopupHeadwordFontSize * safeScale);
  }

  ({int index, RenderParagraph paragraph, Rect localRect})? _hitAt(
    Offset globalPosition,
  ) {
    final BuildContext? paragraphContext = _paragraphKey.currentContext;
    if (paragraphContext == null || _lastRanges.isEmpty) return null;
    final RenderParagraph? paragraph = findDescendantRenderParagraph(
      paragraphContext.findRenderObject(),
    );
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return null;
    }
    final Offset localPoint = paragraph.globalToLocal(globalPosition);
    final List<Rect> rects = paragraphGraphemeLocalRects(
      paragraph,
      _lastRanges,
    );
    final int hit = resolveGraphemeRectHit(rects, localPoint);
    if (hit < 0) return null;
    return (index: hit, paragraph: paragraph, localRect: rects[hit]);
  }

  void _handleTapAt(Offset globalPosition, BuildContext panelContext) {
    final ({int index, RenderParagraph paragraph, Rect localRect})? hit =
        _hitAt(globalPosition);
    if (hit == null) return;
    _lookupAt(hit.index, panelContext, hit.paragraph, hit.localRect);
  }

  void _handleShiftHover(Offset globalPosition, BuildContext panelContext) {
    if (!HardwareKeyboard.instance.isShiftPressed) {
      _lastShiftHoverIndex = null;
      return;
    }
    final ({int index, RenderParagraph paragraph, Rect localRect})? hit =
        _hitAt(globalPosition);
    if (hit == null) {
      _lastShiftHoverIndex = null;
      return;
    }
    if (_lastShiftHoverIndex == hit.index) return;
    _lastShiftHoverIndex = hit.index;
    _lookupAt(hit.index, panelContext, hit.paragraph, hit.localRect);
  }

  void _lookupAt(
    int index,
    BuildContext panelContext,
    RenderParagraph paragraph,
    Rect charLocalRect,
  ) {
    // 空格分词语言（拉丁 / 阿拉伯 / 波斯 / 希伯来 / 西里尔 / 希腊等）：点单词里任一
    // 字母都从词首起查，高亮锚点随之落在词首。
    final ({String suffix, int start})? scan = sourceLookupSuffixAt(
      widget.text,
      index,
    );
    if (scan == null) return;
    widget.onLookup(
      scan.suffix,
      _reportedRectOf(panelContext, paragraph, charLocalRect),
      scan.start,
    );
  }

  Rect _reportedRectOf(
    BuildContext panelContext,
    RenderParagraph paragraph,
    Rect charLocalRect,
  ) {
    // TODO-617：globalCoordinates 时回报**屏幕（global）坐标**（含祖先变换缩放），
    // 供首页根 Overlay 弹窗按真实屏幕空间定位。
    if (widget.globalCoordinates) {
      return MatrixUtils.transformRect(
        paragraph.getTransformTo(null),
        charLocalRect,
      );
    }
    final RenderObject? panel =
        widget.coordinateSpaceKey?.currentContext?.findRenderObject() ??
        _paragraphKey.currentContext
            ?.findAncestorRenderObjectOfType<RenderStack>() ??
        panelContext.findRenderObject();
    if (panel is! RenderBox) return Rect.zero;
    return MatrixUtils.transformRect(
      paragraph.getTransformTo(panel),
      charLocalRect,
    );
  }
}
