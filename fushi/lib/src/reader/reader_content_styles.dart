import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:fushi/src/models/cjk_font_families.dart';
import 'package:fushi/src/models/content_font_chain.dart';
import 'package:fushi/src/reader/highlight_stroke_style.dart';
import 'package:fushi/src/reader/reader_book_font_aliases.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_vertical_punctuation_font.dart';
import 'package:fushi/src/reader/reader_vertical_quote_font.dart';
import 'package:fushi/src/reader/vertical_glyph_features.dart';

class ReaderLayoutDefaults {
  ReaderLayoutDefaults._();

  static const int fontSizePx = 22;
  static const int bottomOverlapPx = fontSizePx;
  static const double imageWidthViewportRatio = 0.95;

  // TODO-729：分页列间距固定为常量（对齐安卓 ReaderContentStyles.kt
  // columnGapCss = "calc(0vh + 22px)"）。column-gap 是「列周期 = column-width +
  // column-gap」里恒定的一项，**不得**再把 margin / fontSize / chrome inset 塞进它
  // —— 那些 inset 唯一由 padding 承载（见 css() 的 padding-top/bottom）。gap 固定后，
  // JS getScrollContext 的 pageStep(=content-box + gap) 恒等于浏览器真实列周期，
  // maxScroll = totalSize - pageStep 与对齐量同源，杜绝「翻一半跳章」（pitch≠列周期失配）。
  static const int columnGapPx = fontSizePx;

  // TODO-362（PR#3 响应式页边距）：默认左右各 2vw（= ReaderSettings 默认左右 2%），
  // 上下 0。运行时实际 padding 由 marginTop/Bottom/Left/Right 动态算（见 css()），
  // 此常量是文档化的默认快照。
  static const String pagePaddingCss = '0vh 2vw';
  static const String imageMaxWidthFallbackCss = '95vw';
  static const String imageMaxHeightFallbackCss =
      'calc(var(--page-height, 100vh) - 22px)';
  static const String trailingSpacerHeightCss = 'calc(0vh + 22px)';
  static const String trailingSpacerWidthCss = '0';
}

/// 本 wave 清理：`_paginatedLayoutCss` / `_vnLayoutCss` / `_continuousLayoutCss` 三个布局
/// CSS 生成器共享的公共参数契约（主题色 / 字体 / 行距 / 边距 + 各子 CSS 片段）。原来三处
/// 生成器签名 + `css()` 里三处调用点各重复一份逐字相同的参数管道样板；抽成单一 record 作
/// 唯一真相源——增删公共参数只改此 record 与用到它的生成器，不再三处手改。纯机械搬运：各
/// 生成器 `return '''...'''` 的 CSS 原始串一字未改，解构出的局部变量名 / 值与旧命名参数完全
/// 一致 → `css()` 输出逐字节不变。
typedef _LayoutCssArgs = ({
  ReaderSettings settings,
  bool isVertical,
  _ThemeColors colors,
  String resolvedFontFamily,
  String fontWeightCss,
  String fontVariationCss,
  String textSpacingCss,
  String paddingCss,
  String gridCss,
  String textIndentCss,
  String vertKerningCss,
  String verticalFeaturesCss,
  String textOrientCss,
  String marginTopCss,
  String marginBottomCss,
  String marginLeftCss,
  String marginRightCss,
});

class ReaderContentStyles {
  ReaderContentStyles._();

  // TODO-734：竖排分页列高（content-box）的唯一真相源，由 CSS 模板、JS 几何与
  // 代数守卫共用，消除「CSS 改一半 / JS 改一半」复活 TODO-729 跳章的风险。
  //
  // 量纲分离（根因修复）：`--page-height`(= V + bottomOverlap=O) 同时被两处消费——
  // 图片 max-height / scrollHeight 需要虚高 V+O（保 TODO-627 图片页），而竖排列高
  // 只该用纯视口高 V。原实现把列高建在含 +O 的 `--page-height` 上 → 列底边落
  // V−cB+(O−F)，字号 F<O(=22) 时漏出 (O−F) 进底栏。这里改用新变量
  // `--reader-viewport-height`(= 纯 V)，与 JS getScrollContext 的 viewportHeight
  // 成对一致：column-width(CSS) == contentBox(JS) == V−mt−mb−cT−cB，pageStep==realPitch
  // 保持，列底边 = V−mb−cB（漏 0）。
  //
  // BUG-2469：padding-bottom 曾再多加一个字号 F（`+ ${fontSize}px`，列高相应
  // `- ${fontSize}px`）。它是 TODO-734 之前「列高建在 V+O 上」时代的配对项——那时
  // 列底边 = V−cB+(O−F)，F 用来抵消 +O 的虚高；基准改成纯 V 后 F 失去对象，变成
  // 列底边与底栏之间一条谁也不占的空带（字号 43 就白扣 43px，页边距设 0 也贴不到
  // 底）。现在上下 padding 只含页边距 + chrome inset，与连续 / VN 布局同构。
  //
  // 注意：JS 端必须把 viewportHeight 注入为 `--reader-viewport-height` 且
  // fushiReader.viewportHeight = V（见 reader_pagination_scripts.dart 的
  // initialize / updatePageSize），否则 CSS 变量为空回退 100vh、列高失配复活跳章。
  //
  // TODO-743（P0 坍塌地板）：当 cT + cB + F ≥ V（横屏短边小 + 大字号）时，上面的
  // calc 算成负值 → 浏览器把 column-width 钳成 0 → 单列容不下一字、几十列横向叠印
  // （正文全错位）。这里包一层 `max(${fontSizePx}px, calc(...))` 地板：正常视口
  // calc 远大于一个字宽，max 取 calc，零行为变化；坍塌区取 fontSizePx 地板，列宽
  // 永不到 0。max() 全平台 WebView（Chromium / WebView2 / WKWebView）均支持。
  // 注意：JS getScrollContext 的 contentBox 必须用同一个 fontSizePx 地板（见
  // reader_pagination_scripts.dart 的 Math.max(parseFloat(cs.fontSize), contentBox)），
  // 否则坍塌区 CSS↔JS 列周期失配复活跳章。
  static String verticalColumnWidthCss({
    required double marginTopVh,
    required double marginBottomVh,
    required int fontSizePx,
  }) =>
      'max(${fontSizePx}px, calc(var(--reader-viewport-height, 100vh) - var(--reader-margin-top, ${marginTopVh}vh) - var(--reader-margin-bottom, ${marginBottomVh}vh) - var(--chrome-top-inset, 0px) - var(--chrome-bottom-inset, 0px)))';

  /// 横排分页单列宽度（content-box），镜像 [verticalColumnWidthCss]：扣掉左右用户边距与
  /// 水平安全区（`--chrome-left-inset` / `--chrome-right-inset`），并夹同一字号地板
  /// `max(${fontSizePx}px, ...)` 与 JS `getScrollContext` 对齐。
  static String horizontalColumnWidthCss({
    required double marginLeftVw,
    required double marginRightVw,
    required int fontSizePx,
  }) =>
      'max(${fontSizePx}px, calc(var(--page-width, 100vw) - var(--reader-margin-left, ${marginLeftVw}vw) - var(--reader-margin-right, ${marginRightVw}vw) - var(--chrome-left-inset, 0px) - var(--chrome-right-inset, 0px)))';

  /// TODO-1285：每页多列（pageColumns）的单个子列宽度。给定单列时的 content-box 基准
  /// 表达式 [baseContentBoxCss]（横排=宽、竖排=高，均为 CSS calc/max 串），当
  /// [pageColumns] ≥ 2 时返回 `(content-box − (N−1)·gap)/N`，浏览器据此在 content-box
  /// 里正好排下 N 列（floor((content-box+gap)/(subW+gap)) == N，代数恒等）。[pageColumns]
  /// ≤ 1（含 0=自动/单列）时原样返回 [baseContentBoxCss]，与旧单列几何字节等价。
  ///
  /// 与 JS getScrollContext 的 `pageStep = columnCount·(used column-width + gap)` 成对：
  /// 每列真实周期 subW+gap，一页 N 列 → 页步 = N·(subW+gap) == content-box+gap，翻页网格
  /// 仍落在真实列边界，不引入 TODO-753/792 亚像素漂移。[columnGapPx] 必须与 body 的
  /// `column-gap` 常量（[ReaderLayoutDefaults.columnGapPx]）一致。
  /// [minColumnWidthPx] 与 JS `getScrollContext` 的字号下限对齐（默认 1px 保持直接
  /// 单测向后兼容，[css] 传入 `settings.fontSize.round()`）。
  static String columnWidthForColumns({
    required String baseContentBoxCss,
    required int pageColumns,
    required int columnGapPx,
    int minColumnWidthPx = 1,
  }) {
    if (pageColumns <= 1) return baseContentBoxCss;
    final int totalGapPx = (pageColumns - 1) * columnGapPx;
    final int floorPx = math.max(1, minColumnWidthPx);
    return 'max(${floorPx}px, calc(($baseContentBoxCss - ${totalGapPx}px) / $pageColumns))';
  }

  /// 窗口有竖向折痕（折叠屏书本姿态 / 完全展开的内屏）时两页之间的间隙（px）：
  /// null = 不覆盖（常量 22px）。横排双页是 `column-gap`，竖排对开是两个 multicol 行
  /// 之间的 `row-gap`。
  ///
  /// 对齐指南「内容放在铰链两侧、不放在铰链下」：只在一屏两页（[layout] 由
  /// [resolveReaderSpreadLayout] 给出，已排除滚动 / VN）时生效，间隙 = 常量 22px +
  /// [hingeGutterPx]（铰链宽 + 2×铰链与正文中线的偏差，见 `fushiHingeGutterPx`），
  /// 两侧各留 11px 余量。[hingeGutterPx] 为 0（柔性折痕且已居中）时不覆盖，与原几何
  /// 逐字节相同。
  static int? foldColumnGapPx({
    required double hingeGutterPx,
    required ReaderSpreadLayout layout,
  }) {
    if (hingeGutterPx <= 0 || !layout.isDouble) return null;
    return ReaderLayoutDefaults.columnGapPx + hingeGutterPx.ceil();
  }

  /// 竖排对开（[ReaderSpreadLayout.verticalDouble]）的 multicol 行几何，整段包在
  /// `@supports (column-wrap: wrap)` 里：不支持的 WebView 原样保留竖排单条。
  ///
  /// - `column-count: 1`：每个 multicol 行只有一列，列高仍是原竖排的 `column-width`
  ///   （= content-box 高，[verticalColumnWidthCss]），一列 = 一页。
  /// - `column-height`：行的块向尺寸（vertical-rl 下是宽度）= (content-box 宽 − 页间隙) / 2，
  ///   一屏正好并排两行 = 右页 + 左页，页间隙中线 = content-box 中线（与横排两栏同一条中线，
  ///   铰链缝 `fushiHingeGutterPx` 按同一中线算）。
  /// - `row-gap`：两页之间的间隙 [gapPx]（书本姿态加宽到盖住铰链）；JS 的页步从计算样式
  ///   回读 `columnHeight` + `rowGap`，与这里同源。
  /// - `body::after` 强制分栏补一页空白页：滚动范围只延伸到最后一页的左缘，章末页数为奇数时
  ///   末对开（末页 + 空左页）滚不到，只能停在物理终点——倒数第二页被挤到右页位置，与上一对开
  ///   重叠（真 Chrome 探针 visible_range_probe 实测末步重叠 189 字）。补一页后奇数页的末对开
  ///   完整可达；偶数页多出的空页落在末对开之后，末页由最后内容边定（伪元素不计入
  ///   buildPaginationMetrics），翻不到空对开上。与 WebKit 横排的 BUG-2819 补栏同一手法。
  static String verticalSpreadCss({
    required String marginLeftCss,
    required String marginRightCss,
    required int gapPx,
    int minColumnHeightPx = 1,
  }) {
    final int floorPx = math.max(1, minColumnHeightPx);
    final int spreadBleedPx = math.min(8, gapPx ~/ 2);
    final String spreadLeftInsetCss =
        'calc($marginLeftCss + var(--chrome-left-inset, 0px))';
    final String spreadRightInsetCss =
        'calc($marginRightCss + var(--chrome-right-inset, 0px))';
    final String spreadClipLeftCss =
        'max(var(--chrome-left-inset, 0px), calc($spreadLeftInsetCss - ${spreadBleedPx}px))';
    final String spreadClipRightCss =
        'max(var(--chrome-right-inset, 0px), calc($spreadRightInsetCss - ${spreadBleedPx}px))';
    return '''
/* 竖排对开（竖排双页）：一屏右页 + 左页，翻页轴 = 从右往左的 x 轴。 */
@supports (column-wrap: wrap) {
  body {
    column-count: 1 !important;
    column-height: max(${floorPx}px, calc((var(--page-width, 100vw) - $marginLeftCss - $marginRightCss - var(--chrome-left-inset, 0px) - var(--chrome-right-inset, 0px) - ${gapPx}px) / 2)) !important;
    column-wrap: wrap !important;
    row-gap: ${gapPx}px !important;
    /* 对开翻页轴变为 X，Y 交叉轴无相邻页：释放上下用户页边距给注音/悬挂标点，左右保留相邻对开遮罩 + 小额字形溢出余量。 */
    clip-path: inset(var(--chrome-top-inset, 0px) $spreadClipRightCss var(--chrome-bottom-inset, 0px) $spreadClipLeftCss) !important;
  }
  html::before {
    border-top-width: var(--chrome-top-inset, 0px) !important;
    border-right-width: $spreadClipRightCss !important;
    border-bottom-width: var(--chrome-bottom-inset, 0px) !important;
    border-left-width: $spreadClipLeftCss !important;
  }
  body::after {
    content: "" !important;
    display: block !important;
    block-size: 1px !important;
    break-before: column !important;
  }
}
''';
  }

  /// 「中缝折痕」显示风格：一屏两页时在两页之间画书脊阴影，像摊开的实体书。
  ///
  /// 画在 `html::after`（html 不受 body 的 clip-path 裁剪），`position: fixed` 贴视口、
  /// 不随翻页滚动；z-index 压过页边距覆盖条（`html::before`），所以阴影纵贯整页高
  /// （横排）/ 整页宽（竖排上下分栏），和真书的装订线一样从纸边到纸边。
  /// `pointer-events: none`，不拦点按 / 选词 / 翻页手势。
  ///
  /// 位置 = content-box 的中线（与 [columnWidthForColumns] 两栏几何同源：两栏等宽、
  /// 中间一个 column-gap，中线正好落在栏间隙中央）。阴影色取正文色按比例混入透明
  /// （深色主题自然变成浅色光晕），老 WebView 不支持 `color-mix` 时退回固定半透明黑。
  ///
  /// 阴影宽度 = 本次排版的栏间隙 [columnGapPx]（书本姿态加宽后的值同样适用）：阴影只
  /// 落在两页之间的空白里，不叠到靠缝那一栏的正文上（固定 56px 时默认 22px 的栏间隙
  /// 两侧各有 ~17px 渐变压字）。
  static String pageCreaseCss({
    required bool isVertical,
    required String shadeColor,
    required String marginTopCss,
    required String marginBottomCss,
    required String marginLeftCss,
    required String marginRightCss,
    required int columnGapPx,
  }) {
    final int creaseWidthPx = columnGapPx;
    final String direction = isVertical ? 'to bottom' : 'to right';
    final String placement = isVertical
        ? '''
  left: 0 !important; right: 0 !important;
  height: ${creaseWidthPx}px !important;
  top: calc($marginTopCss + var(--chrome-top-inset, 0px) + (var(--reader-viewport-height, 100vh) - $marginTopCss - $marginBottomCss - var(--chrome-top-inset, 0px) - var(--chrome-bottom-inset, 0px)) / 2 - ${creaseWidthPx / 2}px) !important;'''
        : '''
  top: 0 !important; bottom: 0 !important;
  width: ${creaseWidthPx}px !important;
  left: calc($marginLeftCss + var(--chrome-left-inset, 0px) + (var(--page-width, 100vw) - $marginLeftCss - $marginRightCss - var(--chrome-left-inset, 0px) - var(--chrome-right-inset, 0px)) / 2 - ${creaseWidthPx / 2}px) !important;''';
    String gradient(String soft, String deep) =>
        'linear-gradient($direction, transparent 0%, $soft 30%, $deep 50%, '
        '$soft 70%, transparent 100%)';
    return '''
/* 中缝折痕（page crease）：一屏两页时两页之间的书脊阴影。 */
html::after {
  content: "" !important;
  position: fixed !important;
  box-sizing: border-box !important;
  pointer-events: none !important;
  z-index: 2147483001 !important;$placement
  background: ${gradient('rgba(0, 0, 0, 0.05)', 'rgba(0, 0, 0, 0.16)')} !important;
  background: ${gradient('color-mix(in srgb, $shadeColor 6%, transparent)', 'color-mix(in srgb, $shadeColor 18%, transparent)')} !important;
}
''';
  }

  /// TODO-734：竖排列高 content-box 的纯代数值（px），与 [verticalColumnWidthCss]
  /// 的 `max(F, calc(...))` 逐项同构。仅供代数守卫核算漏出量用，不参与 CSS 生成。
  /// V=视口高，F=字号（只作坍塌地板，不再从列高里扣，BUG-2469），mt/mb=上下页边距(px)，
  /// cT/cB=chrome 上下 inset(px)。
  ///
  /// TODO-743（P0 坍塌地板）：与 CSS 的 `max(${fontSizePx}px, calc(...))` 成对——当
  /// cT + cB + F ≥ V（横屏短边小 + 大字号）时裸 calc 为负，浏览器把 column-width 钳
  /// 成 0 → 列叠印。这里用 `math.max(fontSizePx, 裸代数)` 夹同一个 fontSizePx 地板，
  /// 正常视口裸值远大于地板（max 取裸值，零行为变化），坍塌区返回 fontSizePx 地板。
  static double verticalColumnContentHeight({
    required double viewportHeightPx,
    required double fontSizePx,
    required double marginTopPx,
    required double marginBottomPx,
    required double chromeTopInsetPx,
    required double chromeBottomInsetPx,
  }) => math.max(
    fontSizePx,
    viewportHeightPx -
        marginTopPx -
        marginBottomPx -
        chromeTopInsetPx -
        chromeBottomInsetPx,
  );

  static String styleTag({
    required ReaderSettings settings,
    String? fontFaces,
    String? fontFamily,
    String? fontVariationSettings,
    String? customBg,
    String? customFg,
    String? selectionColor,
    String? selectionTextColor,
    String? sentenceAudioHighlightColor,
    String? sentenceAudioTextColor,
    String? linkColor,
    String? rubyColor,
    String? nativeSelectionColor,
    String? themeOverride,
    bool einkMode = false,
    bool einkDark = false,
    String? contentLanguage,
    bool motionEnabled = true,
    ReaderSpreadLayout? spreadLayout,
    int? columnGapOverridePx,
  }) {
    return '<style>\n${css(settings: settings, contentLanguage: contentLanguage, fontFaces: fontFaces, fontFamily: fontFamily, fontVariationSettings: fontVariationSettings, customBg: customBg, customFg: customFg, selectionColor: selectionColor, selectionTextColor: selectionTextColor, sentenceAudioHighlightColor: sentenceAudioHighlightColor, sentenceAudioTextColor: sentenceAudioTextColor, linkColor: linkColor, rubyColor: rubyColor, nativeSelectionColor: nativeSelectionColor, themeOverride: themeOverride, einkMode: einkMode, einkDark: einkDark, motionEnabled: motionEnabled, spreadLayout: spreadLayout, columnGapOverridePx: columnGapOverridePx)}\n</style>';
  }

  /// 正文 `font-family` 的值：用户字体 -> 内容语言的明朝体/宋体链 -> `serif`。
  ///
  /// 这里此前是裸 `serif`——Windows 上就是宋体（中文字形），日文书的汉字因此按
  /// 中文字形渲染。接上 [contentFontFamilyCss] 后，语言已知就给该语言的衬线链；
  /// 语言未知（[language] 为 null 或非 CJK）时链为空，退回原来的 `serif`，与改造
  /// 前逐字节一致——不知道语言就不猜，理由见 `content_font_chain.dart`。
  /// BUG-2472：WebKit（macOS / iOS WKWebView）把**首行含振假名的段落**整体撑高一截：
  /// `<rt>` 注音盒（0.45em × line-height normal ≈ 0.54em）超出根行盒上半 leading
  /// （(1.65−1)/2 = 0.325em）的部分，WebKit 不是像 Blink 那样让它悬在 leading 里，
  /// 而是把段落首行往下推，段落块轴多出 ≈ 0.215em（22 号 4.73px、46 号 6.25px；
  /// 行距本身不变，Blink 恒为 0）。竖排下就是「有注音的段落列更宽」，段落间距忽宽忽窄。
  ///
  /// 第一版修法（`1376273f4b`）是 `html { -webkit-line-box-contain: block replaced }`，
  /// 让行盒只按块 strut + 替换元素算高。它在 Mac 真机上把注音段落的多出量归了 0，但
  /// BUG-2482 实证它同时把**整条行盒**的 strut 也剔掉了：EPUB 的 XHTML 当 text/html
  /// 端上、多数没有 DOCTYPE，当时阅读器不补（`document.compatMode === "BackCompat"`；
  /// BUG-6189 起清洗链无条件前置 `<!DOCTYPE html>`，章节恒为标准模式），quirks 模式下
  /// WebKit 只给「根 inline 盒里直接有文本节点」的行加 strut，于是整行文字都住在
  /// inline 盒里的行（`<p><a><span>…</span></a></p>`、`<p><span>…</span></p>`、
  /// `<p><em>…</em></p>`、`<p><span><ruby>…</ruby></span></p>`）和只有 `<br/>` 的空行
  /// 行盒高恒为 0——無職転生 22 目录页 17 条章节标题叠印在同一列、正文 57 个
  /// `<p><br/></p>` 空行消失（Mac 真书探针 `reader_mushoku22_layout_probe_itest.dart`
  /// 的 `[m22] SUMMARY` 行：目录 17/18 个 `<p>` 宽 0，切回默认值 0/18）。
  ///
  /// 现行修法只碰**注音盒自己**：WebKit 的 ruby 是「基字行内盒 + 注音块」拼成的一个
  /// 行内块，行盒为它长高是因为注音块在流中占了 0.54em 的高度；给 `<rt>` 一个足够大的
  /// 负 `margin-block-start`（注音所在的那一侧：横排=上、竖排=右），注音块在流中的高度
  /// 被抵消成 0，行盒不再为它长高，注音照旧画在原位（Mac 真书探针横/竖 × 22/46 ×
  /// 行高 1.65/1.0 六轮：段落多出量 0 / 0 / 0 / −0.16，注音盒相对基字的位置
  /// `rtGap` / `rtCenter` 与第一版修法逐像素相同，行距不变；目录页零高段落 0/18）。
  /// 取 −2em（以注音字号计）：注音盒高 = line-height normal ≈ 1.2em，行高 1.0 时要抵消
  /// 的是整个注音盒，−1.5em 已够，WebKit 对超出的负 margin 只是钳掉（−3em 与 −1.5em
  /// 结果逐字节相同），留余量给 normal 行高更大的字体。以上数字都是 BackCompat 下量的；
  /// 标准模式（BUG-6189 之后的唯一模式，此前只有自带 `<!DOCTYPE html>` 的书走它）下每个
  /// 行盒都有 strut，本修法只抵消注音块自己在流中的高度、与文档模式无关，但 Mac 真书
  /// 探针还没有在标准模式下重量一遍。Blink 本就不长高，且旧版
  /// Android WebView 的 ruby 实现不同，故仍**按平台门控**只发给 Apple 端；
  /// `-webkit-line-box-contain` 在任何平台都不再发出（BUG-611 / BUG-2482 两道守卫）。
  ///
  /// BUG-2724：WebKit 把注音盒的**边框盒底**贴在基字的「内容区」顶（竖排是右缘），
  /// 而 Hiragino 的 ascent 比汉字墨迹高出一截，注音盒自己又带 `line-height: normal`
  /// 的半行距（WebKit 不理会 rt 上的 line-height）——两截空白全落在注音与本行之间，
  /// 注音看起来离本行远、贴近上一行/上一列。iOS 26.5 模拟器 Safari 实拍（真阅读器
  /// CSS、22px、行高 1.65）：注音墨迹离本行 3.3px、离上一行 5.3px（竖排 3.0 / 4.7）。
  /// WebKit 的 ruby 布局里注音边框盒底 = 基字顶 − `margin-block-end`，所以负的
  /// `margin-block-end` 正好把注音朝基字方向挪（横排向下、竖排向左，逻辑属性一条
  /// 通吃两种书写方向）；`position: relative` + `inset-block-start` 对 ruby-text 盒
  /// 无效（实测 1em 也纹丝不动），`margin-block-start` 只改流中高度、不动位置。
  /// 取 −0.2em（以注音字号计，随字号缩放）：本行 1.3 / 上一行 7.3px（竖排 1.0 /
  /// 6.7），40px Hiragino Sans 与行高 2.2 下本行仍 1.0–1.7px、不压基字。它同时让
  /// 注音在流中的高度再少 0.2em，与上面的抵消同向，不会让行盒重新长高。
  ///
  /// BUG-2779：上面两截空白都由**字体度量**决定，`-0.2em` 只对 Hiragino 成立（它的
  /// 内容区几乎就是 em 盒）。换 Klee One（ascent+descent = 1.45em）后 iOS 模拟器实测
  /// 注音 em 盒离基字 em 盒 6.08px、贴上一列，用户真机同样。CSS 拿不到字体 ascent，
  /// 所以由 `assets/reader_engine/ruby_metrics.js` 在页面里量真实 ruby，把两截空白折成注音
  /// 字号的倍数写进 `--fushi-ruby-pull`，这里再多压 0.1em（注音 em 盒压进基字 em 盒
  /// 0.1em——假名墨迹不满 em 盒，视觉上正好紧贴；Hiragino 下与旧 `-0.2em` 相差 < 0.1px）。
  /// 变量缺省 0.1 即旧值，脚本没跑到之前行为不变。BUG-4936：WebKit 18（iOS 18）把上面的
  /// 负 `margin-block-start` 也算进注音位置（整挪 2em、压进基字），度量脚本量注音实际
  /// 位置把这截扣回去，那里写出的拉力可以是负的。`--fushi-ruby-snap` 是给脚本的开关，
  /// 只在这里（Apple 端）打出。
  static String _webKitRubyAnnotationCss() => switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS || TargetPlatform.linux =>
      '''
/* BUG-2472 / BUG-2482 / BUG-2724 / BUG-2779: WebKit only — see _webKitRubyAnnotationCss. */
:root {
  --fushi-ruby-snap: 1;
}
ruby > rt, ruby > rtc {
  margin-block-start: -2em !important;
  margin-block-end: calc(-1em * var(--fushi-ruby-pull, 0.1) - 0.1em) !important;
}
''',
    _ => '',
  };

  /// BUG-2761：Mac / iOS 分页翻页时，**每页首行的振假名**被画到上一页底部，本页首行
  /// 只剩注音的下半截。根因是上面 BUG-2472 的负 `margin-block-start` 让注音不占行盒
  /// 高度，而注音比根行盒上半 leading 高（22 号、行高 1.65：注音要 ≈10px，leading
  /// 只有 ≈6px）——列中间的行无所谓（注音悬在上一行的下半 leading 里），但列顶那一行
  /// 的注音就伸出了本列内容盒顶。WebKit 多列按「流线程坐标落在哪一列」分列绘制，
  /// 非首列的顶边不外扩：伸出列顶的那截注音被本列裁掉，却落在上一列的流区间里、画在
  /// 上一页底部（Mac 27 WKWebView 生产 CSS 实测：横排 21 处、竖排 9 处注音盒跨列；
  /// Blink 按行片段所在列绘制，不受影响）。
  ///
  /// 修法利用 CSS 分页的**边距截断**：分栏处（非强制断点）相邻的外边距被截成 0。
  /// 每个 `p` 在注音一侧（`padding-block-start`）预留 R，再由 `p::after` 的
  /// `margin-block-end: -R` 抵消——这条负边距穿过 `p` 的块尾和下一段的上边距折叠在
  /// 一起：页中间两者相抵，段落位置与改动前逐像素相同（书自带的段落边距照常参与
  /// 折叠，不被覆盖）；段落落在页顶时那段折叠边距被截断，R 留下来成为注音的位置。
  /// 竖排的块首是右侧，逻辑属性一条通吃两种书写方向。
  ///
  /// R 按行高算：需要的是「注音盒伸出行盒的量」，行高越大 leading 越能容下注音。
  /// 取 `max(0, 0.65 − (lineHeight − 1) / 2)` em（行高 1.65 → 0.325em、1.0 → 0.65em、
  /// ≥ 2.3 → 0），比实测伸出量多留约 0.1em 给注音字号大一点的书。只在分页模式发：
  /// 连续滚动与 VN 不经多列分页，没有跨列问题。
  ///
  /// BUG-2799：一正一负两半必须**同进同退**。本样式表注在书的样式表之后，但书里更高
  /// 权重的规则（`.main p { padding: 0 }`、`p.x`、inline style 等 reset 很常见）会压掉
  /// 不带 `!important` 的 `padding-block-start`，而 `p::after` 的负边距书几乎不碰——于是
  /// 每个段落边界都净少 R（行高 1.65 时段间列距只剩段内的 0.80，用户 iOS 竖排截图即
  /// 此比例）。所以两半都 `!important`：阅读器接管 `p` 块首 padding 与 `p::after`，
  /// 书里给 `p` 的块首 padding（极少见）在 Apple 分页下被 R 取代。
  ///
  /// BUG-3323：块级 `p::after` 让 `p` 的直属文字落进**匿名块**，而 WebKit 不给匿名块
  /// 里的文本画任何 `::highlight()`——拖选 / 查词 / 收藏 / 搜索高亮在 Apple 分页下全部
  /// 隐形。负边距只能挂在块级盒上（行内盒不参与折叠截断），所以这里不改；所有 CSS
  /// Highlight 写入点在建 Range 前调 `__fushiEnsureHighlightPaintable`（定义在
  /// `ReaderSelectionScripts.source()`）把这类文本节点移进无样式行内包装。新增写入点同样
  /// 要先过它（守卫 `test/reader/reader_highlight_paintable_bug3277_test.dart`）。
  static String _webKitPaginatedRubyReserveCss(double lineHeight) {
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
      // Linux 走 WPE WebKit（flutter_inappwebview_linux），与 Apple 同一引擎族。
      case TargetPlatform.linux:
        break;
      default:
        return '';
    }
    final double reserveEm = math.max(0, 0.65 - (lineHeight - 1) / 2);
    if (reserveEm <= 0) return '';
    final String r = '${(reserveEm * 1000).round() / 1000}em';
    return '''
/* BUG-2761 / BUG-2799: WebKit paginated only — see _webKitPaginatedRubyReserveCss. */
p {
  padding-block-start: $r !important;
}
p::after {
  content: "" !important;
  display: block !important;
  margin-block-end: -$r !important;
}
''';
  }

  /// BUG-2819：Mac / iOS 分页每章**最后一页**整体错开一个页边距、满行末字被切掉。
  ///
  /// 分页把整章排成一根多列 body、按页步长（列宽 + 列间距）滚动，第 k 页落在
  /// `k × 页步长`。能滚到哪儿由 `scrollWidth − clientWidth`（竖排 `scrollHeight −
  /// clientHeight`）决定。Blink 的滚动范围包含多列容器行内方向末端的 padding（横排右
  /// 边距、竖排下边距 + 底部 chrome inset），恰好够到末页；**WebKit 不含这截 padding**，
  /// 物理终点比末页对齐位置少一个末端边距。末页只能停在物理终点（`buildPaginationMetrics`
  /// 的「部分末页」分支），整页往前错开这个边距：横排右移、行尾被 clip-path 切掉，
  /// 竖排下移、列尾被切掉。
  /// macOS 27 WKWebView 实测（生产 macOS 横排分页 CSS、真书章节、1145 宽、左右边距 55px）：
  /// scrollWidth 25401，按 Blink 口径应为 25456；末页对齐位置 24311，物理终点 24256，
  /// 差 55 = 右边距。竖排（上下边距 30 + chrome inset 40 / 30）差 60 = 下边距 + 底部 inset。
  ///
  /// 修法：正文末尾补一个强制另起一栏的 1px 空块，把滚动范围撑出一整栏，末页对齐位置
  /// 就在物理范围之内了。它不含文字和媒体，`buildPaginationMetrics` 的末页由内容边界
  /// （`lastContentScroll`）决定，这一栏不会变成可翻到的空白页。高度为 0 的块 WebKit
  /// 不为它另开一栏（实测无效），所以是 1px；用逻辑属性 `block-size`，一条规则通吃
  /// 横竖两种书写方向。只在 Apple 端的分页模式发：连续滚动与 VN 不经多列分页，Blink
  /// 的滚动范围本就够到末页。
  static String _webKitPaginatedScrollEndCss() {
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
      // Linux 走 WPE WebKit（flutter_inappwebview_linux），与 Apple 同一引擎族。
      case TargetPlatform.linux:
        return '''
/* BUG-2819: WebKit paginated only — see _webKitPaginatedScrollEndCss. */
body::after {
  content: "" !important;
  display: block !important;
  block-size: 1px !important;
  break-before: column !important;
}
''';
      default:
        return '';
    }
  }

  /// 触屏「压掉原生长按选区」的规则（TODO-1279），按渲染引擎分流。
  ///
  /// BUG-2607：WebKit 不绘制 `user-select: none` 文字上的 `::highlight()`——
  /// Playwright WebKit 探针对同一条 Range：裸段落像素命中 0.559、
  /// `user-select:none`（带/不带 -webkit- 前缀、写在元素或由祖先继承）**全部 0.000**、
  /// 祖先 none 但元素 text 回到 0.559、只有 `-webkit-touch-callout:none` 不受影响。
  /// iOS 的主指针是 coarse，所以 1279 这条全局 `user-select:none` 一落地，阅读器所有
  /// 走 CSS Custom Highlight 的层——查词 `fushi-selection`、长按划选、收藏句
  /// `fushi-hl-*`、搜索 `fushi-search`——在 iOS 上一律不可见（用户截图：有声书里划句
  /// 只见两枚手柄 + 菜单、无高亮；有声书当前句是元素 class 背景，不受影响，所以看
  /// 起来像「只有划选坏了」）。Blink 不受影响，Android 照旧。
  ///
  /// iOS 上「不让长按建立原生选区」改由平台开关承担：阅读器 WebView 设
  /// `InAppWebViewSettings.isTextInteractionEnabled = false`
  /// （`WKPreferences.isTextInteractionEnabled`，iOS 14.5+，见 webview.part.dart），
  /// 这是 WKWebView 关掉文本选择手势的原生真值，与 CSS 无关、不影响 ::highlight 绘制，
  /// 也不影响 caretRangeFromPoint / Range 等程序化 API（app 自绘选区只用这些）。
  /// 这里 iOS 只留 `-webkit-touch-callout: none`（链接/图片长按气泡，探针证明无害）。
  /// macOS 主指针是 fine，本块不生效，桌面原生选区/Ctrl+C/右键导出不受影响。
  static String _touchNativeSelectionCss() => switch (defaultTargetPlatform) {
    TargetPlatform.iOS =>
      '''
@media (pointer: coarse) {
  html, body, body * {
    -webkit-touch-callout: none !important;
  }
}
''',
    _ =>
      '''
@media (pointer: coarse) {
  html, body, body * {
    -webkit-user-select: none !important;
    user-select: none !important;
    -webkit-touch-callout: none !important;
  }
}
''',
  };

  /// 书自己写死的字号 / 行高 / 字体怎么跟用户设置走：这里只下发变量，把书的声明改写成
  /// 「原值 × 变量」的是引擎的 author_styles.js（装章时做一次）。换字号 / 行高 / 字体只换这段
  /// 文本，所以可逆。
  ///
  /// 字号倍率始终下发；行高倍率和字体只在关掉「优先书籍样式」时下发。`:where()` 特异性为 0，
  /// 书自己的规则照样赢。
  static String _authorTypeCss(ReaderSettings settings, String userFontFamily) {
    final bool bookFirst = settings.prioritizeReaderStyles;
    // `<font size>` 1～7 的绝对大小（px）；带符号的以 3 为基准。
    const Map<String, int> fontSizes = <String, int>{
      '1': 10,
      '2': 13,
      '3': 16,
      '4': 18,
      '5': 24,
      '6': 32,
      '7': 48,
      '-2': 10,
      '-1': 13,
      '+1': 18,
      '+2': 24,
      '+3': 32,
      '+4': 48,
    };
    return <String>[
      ':root {',
      '  --fushi-font-scale: ${settings.fontSize / ReaderSettings.defaultFontSize};',
      if (!bookFirst)
        '  --fushi-line-scale: ${settings.lineHeight / ReaderSettings.defaultLineHeight};',
      if (!bookFirst && userFontFamily.isNotEmpty)
        '  --fushi-book-font-prefix: $userFontFamily,;',
      '}',
      // rem 与根元素上的比例字号以它为基准。
      ':where(html) { font-size: calc(100% * var(--fushi-font-scale, 1)); }',
      for (final MapEntry<String, int> e in fontSizes.entries)
        ':where(font[size="${e.key}"]) '
            '{ font-size: calc(${e.value}px * var(--fushi-font-scale, 1)); }',
      // 图里的字随图缩放；代码、公式、注音各用各的字体。
      'svg { --fushi-font-scale: initial; }',
      'pre, code, kbd, samp, tt, math, svg { --fushi-line-scale: initial; }',
      'pre, code, kbd, samp, tt, math, svg, rt, rtc '
          '{ --fushi-book-font-prefix: initial; }',
    ].join('\n');
  }

  static String _bodyFontFamily(String? customCssFamilies, String? language) {
    final String chain = contentFontFamilyCss(
      languageTag: language,
      platform: defaultTargetPlatform,
      style: CjkFontStyle.serif,
    );
    if (customCssFamilies != null && customCssFamilies.isNotEmpty) {
      return chain.isEmpty
          ? '$customCssFamilies, serif'
          : '$customCssFamilies, $chain';
    }
    return chain.isEmpty ? 'serif' : chain;
  }

  static String css({
    required ReaderSettings settings,
    String? fontFaces,
    String? fontFamily,
    String? fontVariationSettings,
    String? customBg,
    String? customFg,
    String? selectionColor,
    // 查词高亮里被选中文字的字色（自定义主题「查词高亮文字」）。null = 跟随正文。
    String? selectionTextColor,
    String? sentenceAudioHighlightColor,
    // 有声书当前句字色（resolveAudioHighlightStyle 的 text）。null = 沿用正文色。
    String? sentenceAudioTextColor,
    String? linkColor,
    // 「跟随主题」M3E 阅读配色（FushiReaderPalette）才有的两个槽位：注音字色与
    // 桌面鼠标拖选的原生 ::selection 底色。null = 不写规则（预设 / 用户钉纸色 /
    // 墨水屏保持旧行为：rt 继承正文色、原生选区用引擎默认）。
    String? rubyColor,
    String? nativeSelectionColor,
    String? themeOverride,
    // 墨水屏模式：强制纯黑白正文 + 线式高亮 + 关过渡（叠加在任意主题之上，见
    // 文件末尾 _einkOverrideCss）。einkDark 决定黑底白字还是白底黑字，取自 app
    // 明暗模式（与全局 E-ink 主题一致），不读阅读器自己的 theme key。
    bool einkMode = false,
    bool einkDark = false,

    /// 正文的内容语言（BCP-47，来自 EpubBooks.language：OPF 的 dc:language
    /// 回填或用户手动指定）。null = 未知，此时不写语言字体链，保持既有行为。
    String? contentLanguage,

    /// 页面的 `fushiMotionEnabled`（系统「减弱动态效果」/ 墨水屏为 false）：为 false 时
    /// 高亮笔触不放落笔动画（见 [highlightStrokeCssVariables]）。
    bool motionEnabled = true,

    /// 本次排版实际生效的单双页（阅读器按偏好 + 窗口 + 折叠状态用
    /// [resolveReaderSpreadLayout] 解析，不写回偏好）。null = 只按偏好解析、不看窗口
    /// （「自动」= 单页、「双页」= 双页）。
    ReaderSpreadLayout? spreadLayout,

    /// 本次排版的栏间隙（px）；null = 常量 [ReaderLayoutDefaults.columnGapPx]。窗口有
    /// 竖向折痕时加宽到盖住铰链（见 [foldColumnGapPx]）。列宽推算与 `column-gap` 同用
    /// 这一个值，JS 的页步又从计算样式回读 column-gap，三者同源、翻页网格不失配。
    int? columnGapOverridePx,

    /// 分页模式有声书跟读选了「按行推进」（偏好 `audiobook_page_split_follow` ==
    /// `line_advance`）：正文按行填页，段落可以跨页。调用方只在分页模式下置 true。
    bool paginatedLineFlow = false,
  }) {
    final ReaderSpreadLayout layout =
        spreadLayout ??
        resolveReaderSpreadLayout(
          preference: settings.pageSpread,
          viewMode: settings.viewMode,
          writingMode: settings.writingMode,
          hasFoldSpine: false,
          window: Size.zero,
        );
    final int pageColumns = layout.columns;
    final int columnGapPx =
        columnGapOverridePx ?? ReaderLayoutDefaults.columnGapPx;
    final _ThemeColors themedColors = _themeColors(
      themeOverride ?? settings.theme,
      customBg: customBg,
      customFg: customFg,
    );
    // E-ink 覆盖发生在配色解析之后：正文/滚动条/UA color-scheme 全部吃纯黑白，
    // 高亮的「线式化」由末尾的 _einkOverrideCss 用级联覆盖（同选择器后出现者胜）。
    final _ThemeColors colors = einkMode
        ? _ThemeColors(
            textColor: einkDark ? '#fff' : '#000',
            backgroundColor: einkDark ? '#000' : '#fff',
            selectionColor: einkDark ? '#fff' : '#000',
            sentenceAudioHighlightColor: 'transparent',
            linkColor: einkDark ? '#fff' : '#000',
            colorScheme: einkDark ? 'dark' : 'light',
          )
        : themedColors;

    // 查词高亮用「预合成到背景色的不透明色」：在无重叠区与原半透明色像素一致，
    // 但在与音频(sasayaki)高亮重叠区会覆盖其下的灰层 → 单层、查词优先、无双重高亮
    // (BUG-125)。同时去掉旧的 <rt> 不透明遮罩(原 BUG-123)，那个遮罩会连基字右缘一起
    // 抹掉(竖排 jukugo ruby 的振假名盒压在基字右缘上)。
    final String selectionBase = selectionColor ?? colors.selectionColor;
    final String selectionOpaque = composeOpaqueColor(
      selectionBase,
      colors.backgroundColor,
    );
    // 没有注音色时也下发这条（不带 color，注音照常继承）：`--fushi-ruby-ink` 是给引擎
    // author_styles.js 认它的标记，那边凭这一条判断哪些注音归阅读器定色，选择器只写在这里。
    final String themedRubyColor = !einkMode && rubyColor != null
        ? ' color: $rubyColor;'
        : '';
    final String themedRubyCss =
        'ruby > rt, ruby > rtc { --fushi-ruby-ink: 1;$themedRubyColor }\n';
    // 查词高亮文字色（拍板台 -8azTfJh_v）：设了就让查词选区的各条绘制路径
    // （::highlight、ruby 分流 class、旧 WebView 包裹 span、与当前句重叠的 ruby）都换成
    // 这个字色，配合底色做出反色高亮；没设时一律 inherit（跟随正文，与历史输出逐字
    // 相同）。墨水屏的查词是线式下划线、不画底色，换字色只会与纸色撞色，所以忽略。
    final String? selectionText = einkMode ? null : selectionTextColor;
    final String selectionTextValue = selectionText ?? 'inherit';
    final String selectionTextImportant = selectionText == null
        ? 'inherit'
        : '$selectionText !important';
    // 有声书当前句字色（resolveAudioHighlightStyle 的 text）：设了（关底色默认改字色
    // 或用户自定义字色）就让当前句的全部绘制路径（::highlight、wrapper span、ruby 分流
    // class、SRT .fushi-active 及其带色后代）换成这个字色；没设时沿用正文 / 书本原色，
    // 墨水屏用下划线标当前句、不换字色。
    final String? sentenceAudioText = einkMode ? null : sentenceAudioTextColor;
    final String sentenceAudioHighlightCss = sentenceAudioText == null
        ? '::highlight(fushi-sentence-audio) {\n'
              '  background-color: transparent;\n'
              '}'
        : '::highlight(fushi-sentence-audio) {\n'
              '  color: $sentenceAudioText;\n'
              '  background-color: transparent;\n'
              '}';
    final String sentenceAudioElementColor = sentenceAudioText == null
        ? 'inherit'
        : 'var(--fushi-sentence-audio-text-color) !important';
    // 振假名不在窄条底色上（窄条只按基字画，BUG-110）：换了字色的查词 ruby 里 rt 留在
    // 注音 / 正文原色，否则反色时白字落在白纸上。
    final String selectionRubyTextCss = selectionText == null
        ? ''
        : 'ruby.fushi-selection-ruby-active > rt, '
              'ruby.fushi-selection-ruby-active > rtc '
              '{ color: ${rubyColor ?? colors.textColor} !important; }\n';
    // 桌面鼠标拖出的原生选区：设了查词高亮文字色时与查词高亮同一观感（同底色 + 同
    // 字色），否则保持旧行为（只有跟随主题配色才写底色）。
    final String nativeSelectionCss = einkMode
        ? ''
        : selectionText != null
        ? '::selection { background-color: $selectionOpaque; '
              'color: $selectionText; }\n'
        : nativeSelectionColor != null
        ? '::selection { background-color: $nativeSelectionColor; }\n'
        : '';

    final bool isVertical = settings.writingMode.startsWith('vertical');

    String resolvedFontFaces;
    String resolvedFontFamily;
    String resolvedFontVariation;
    // 用户自己选的字体（不含按内容语言补的系统链）：关掉「优先书籍样式」时排到书的字体前面。
    String userFontFamily;
    if (fontFaces != null && fontFamily != null) {
      userFontFamily = fontFamily;
      resolvedFontFaces = fontFaces;
      resolvedFontFamily = _bodyFontFamily(fontFamily, contentLanguage);
      resolvedFontVariation = fontVariationSettings ?? '';
    } else {
      final ReaderFontCss custom = settings.buildCustomFontCss(
        contentLanguage: contentLanguage,
      );
      resolvedFontFaces = custom.fontFaces;
      resolvedFontVariation = custom.fontVariationSettings;
      userFontFamily = custom.fontFamily;
      resolvedFontFamily = _bodyFontFamily(
        custom.fontFamily.isNotEmpty ? custom.fontFamily : null,
        contentLanguage,
      );
    }
    // 中文竖排的弯引号 “ ” 画成直角引号（只换字形），判据见 [ReaderVerticalQuoteFont]。
    final ReaderVerticalQuoteFont? quoteFont = ReaderVerticalQuoteFont.resolve(
      enabled: settings.verticalCornerQuotes,
      vertical: isVertical,
      contentLanguage: contentLanguage,
    );
    if (quoteFont != null) {
      resolvedFontFaces = '${quoteFont.fontFace}\n$resolvedFontFaces';
      resolvedFontFamily = quoteFont.prependTo(resolvedFontFamily);
    }
    // BUG-3606：竖排时标点子集排在链首，「」、。ー 等一律取带 `vert` 的竖排字形——正文
    // 字体缺 `vert` 时 Blink 不旋转、直接画横排字形，同页与 …… 方向不一致。横排不注入。
    // 三种布局（翻页 / 滚动 / VN）共用这一份 resolvedFontFamily。
    // 繁体中文竖排不注入，判据见 [ReaderVerticalPunctuationFont.appliesTo]。
    if (ReaderVerticalPunctuationFont.appliesTo(
      vertical: isVertical,
      contentLanguage: contentLanguage,
    )) {
      resolvedFontFaces =
          '${ReaderVerticalPunctuationFont.fontFace()}\n$resolvedFontFaces';
      resolvedFontFamily = ReaderVerticalPunctuationFont.prependTo(
        resolvedFontFamily,
      );
      if (userFontFamily.isNotEmpty) {
        userFontFamily = ReaderVerticalPunctuationFont.prependTo(
          userFontFamily,
        );
      }
    }
    // 電書協黑体别名（`.gfont` / 标题的 `sans-serif-ja`）：Android 上钉到系统 Noto Sans
    // CJK JP，不落进可被 OEM 主题字体替换的 generic `sans-serif`。见 [ReaderBookFontAliases]。
    final String bookFontAliases = ReaderBookFontAliases.fontFaces(
      defaultTargetPlatform,
    );
    if (bookFontAliases.isNotEmpty) {
      resolvedFontFaces = '$bookFontAliases\n$resolvedFontFaces';
    }
    // CSS padding does not accept negative values; clamp to 0.
    final double mt = math.max(0, settings.marginTop);
    final double mb = math.max(0, settings.marginBottom);
    final double ml = math.max(0, settings.marginLeft);
    final double mr = math.max(0, settings.marginRight);

    final String marginTopCss = 'var(--reader-margin-top, ${mt}vh)';
    final String marginBottomCss = 'var(--reader-margin-bottom, ${mb}vh)';
    final String marginLeftCss = 'var(--reader-margin-left, ${ml}vw)';
    final String marginRightCss = 'var(--reader-margin-right, ${mr}vw)';
    final String paddingCss =
        '$marginTopCss $marginRightCss $marginBottomCss $marginLeftCss';
    // TODO-792 续（翻页轴与交叉轴分开裁）：
    //  - 翻页轴（横排 X=左/右、竖排单条 Y=上/下；竖排对开 X=左/右在 verticalSpreadCss 中覆写）：
    //    相邻列物理落在 body 的 padding 带里，必须遮罩；同时在列间距 columnGapPx（默认 22px）
    //    内释放安全字形余量，且永不侵入硬件安全区/chrome inset：
    //      * 行尾（BUG-3518）：开悬挂标点时释放完整 columnGapPx（22px），否则释放对称小额
    //        overhangBleedPx = min(8, columnGapPx ~/ 2)（斜体/宽字形/负侧距不被刀切）；
    //      * 行首：同样放出 overhangBleedPx；开悬挂标点时上一页行尾的「、」「。」正挂在这道
    //        列间距里（字面约占半个字），按字号少放一点，不让它从页首露出来。
    //  - 交叉轴（横排 Y=上/下、竖排单条 X=左/右）：此处**不存在**相邻列，仅裁剪硬件
    //    `--chrome-*-inset`（保 TODO-810 notch 硬裁），完整释放用户页边距给 `<ruby><rt>`、
    //    `text-emphasis`、上伸/下延字形与下划线自然呼吸。
    final bool hangingPunctuation = !settings.enableTextJustification;
    final int overhangBleedPx = math.min(8, columnGapPx ~/ 2);
    String revealTurnEdge(String inset, String chromeMin, int bleedPx) =>
        'max($chromeMin, calc($inset - ${bleedPx}px))';
    const String chromeTopCss = 'var(--chrome-top-inset, 0px)';
    const String chromeBottomCss = 'var(--chrome-bottom-inset, 0px)';
    const String chromeLeftCss = 'var(--chrome-left-inset, 0px)';
    const String chromeRightCss = 'var(--chrome-right-inset, 0px)';
    final String topInsetCss = 'calc($marginTopCss + $chromeTopCss)';
    final String bottomInsetCss = 'calc($marginBottomCss + $chromeBottomCss)';
    final String leftInsetCss = 'calc($marginLeftCss + $chromeLeftCss)';
    final String rightInsetCss = 'calc($marginRightCss + $chromeRightCss)';
    final int inlineEndBleedPx = hangingPunctuation
        ? ReaderLayoutDefaults.columnGapPx
        : overhangBleedPx;
    final int inlineStartBleedPx = hangingPunctuation
        ? (columnGapPx - (settings.fontSize / 2).ceil()).clamp(
            0,
            overhangBleedPx,
          )
        : overhangBleedPx;
    final String clipTopCss = isVertical
        ? revealTurnEdge(topInsetCss, chromeTopCss, inlineStartBleedPx)
        : chromeTopCss;
    final String clipBottomCss = isVertical
        ? revealTurnEdge(bottomInsetCss, chromeBottomCss, inlineEndBleedPx)
        : chromeBottomCss;
    final String clipLeftCss = isVertical
        ? chromeLeftCss
        : revealTurnEdge(leftInsetCss, chromeLeftCss, inlineStartBleedPx);
    final String clipRightCss = isVertical
        ? chromeRightCss
        : revealTurnEdge(rightInsetCss, chromeRightCss, inlineEndBleedPx);
    final String contentClipCss =
        'inset($clipTopCss $clipRightCss $clipBottomCss $clipLeftCss)';
    // TODO-729：column-gap 固定为常量（= 安卓 calc(0vh + 22px)）。它只是相邻列之间
    // 的恒定空隙，**不再**承载 margin / fontSize / chrome inset —— 那些 inset 全部由
    // padding 承载（横排在 padding 左右 + perpendicular 的 padding-top/bottom；竖排在
    // padding-top/bottom 的 turn 轴）。固定 gap 让 JS pageStep(=content-box + gap)
    // 恒等于浏览器真实列周期 column-width + column-gap，maxScroll 与对齐量同源，杜绝
    // 「翻一半跳章」（旧实现把 inset 塞进 gap，使列周期随 inset/字号/竖排 notch 漂移，
    // pageStep 与真实列周期失配 → 倒数第二页越界被 clamp 误判 limit 提前跨章）。
    final String columnGapCss = '${columnGapPx}px';

    // TODO-729 必补(a)：column-width 必须等于 content-box（扣掉 turn 轴方向的 padding），
    // 而非无条件整视口。两轴都夹 fontSizePx 地板并与 JS getScrollContext 成对一致：
    //  - 横排：宽 = page-width − 左右 padding（margin + chrome-left/right-inset）。
    //  - 竖排：高 = reader-viewport-height(=纯 V) − 上下 padding（margin + chrome-top/bottom-inset）。
    final int fontSizeFloorPx = math.max(1, settings.fontSize.round());
    final String baseColumnWidthCss = isVertical
        ? ReaderContentStyles.verticalColumnWidthCss(
            marginTopVh: mt,
            marginBottomVh: mb,
            fontSizePx: fontSizeFloorPx,
          )
        : ReaderContentStyles.horizontalColumnWidthCss(
            marginLeftVw: ml,
            marginRightVw: mr,
            fontSizePx: fontSizeFloorPx,
          );
    // TODO-1285：每页列数（pageColumns）根因修复，子列宽地板与 JS getScrollContext 对齐。
    final String columnWidthCss = ReaderContentStyles.columnWidthForColumns(
      baseContentBoxCss: baseColumnWidthCss,
      pageColumns: pageColumns,
      columnGapPx: columnGapPx,
      minColumnWidthPx: fontSizeFloorPx,
    );

    // BUG-6213：内容语言已知且不是 CJK（英文书）时，请求东亚字符的比例宽度变体
    // （OpenType `pwid`）。默认字体链已给拉丁 face（[contentFontFamilyCss]），这一条
    // 管的是用户把正文字体设成 CJK 字体再读英文书：’ “ ” ‘ 在 CJK 字体里默认是全角
    // 字形（「don’ t」），支持 `pwid` 的字体（思源 / Noto CJK 等）会换成比例字形。
    // 拉丁字体没有这个特性、不受影响；CJK 书与语言未知时不注入。
    final String eastAsianWidthCss = isKnownNonCjkLanguage(contentLanguage)
        ? ' font-variant-east-asian: proportional-width;'
        : '';
    final String textSpacingCss =
        'line-height: ${settings.lineHeight} !important;$eastAsianWidthCss';

    // 正文字重。只声明在 `body` 上，靠继承覆盖正文——不下放到 `p`/`*`，因为 UA
    // 样式表给 `<strong>`/`<b>` 的是相对值 `bolder`：挂在 body 上时加粗仍相对用户
    // 选定的基准再上一档（400→700、600→900），书里的强调不会被抹平；一旦改成
    // 通配选择器 + !important 就会把 `<strong>` 一起钉死成同一字重。
    // 400 = CSS `normal` 是默认值，此时整条声明不注入：书自带样式表原样生效，
    // 与本功能引入前的渲染完全一致（零回归），与 `textIndentCss`/`gridCss` 的
    // 「默认值产出空串」同构。
    final int fontWeight = settings.fontWeight;
    final String fontWeightCss = fontWeight == 400
        ? ''
        : 'font-weight: $fontWeight !important;';
    // 正文字体链上手动设定的可变轴（opsz / wdth / GRAD…，按字体保存）。与字重同理
    // 只声明在 `body` 上靠继承生效；字重轴不在其中（由上面的 font-weight 驱动）。
    // 没有手动轴时整条声明不注入：`opsz` 交给浏览器默认的
    // `font-optical-sizing: auto` 按字号自动取，其余轴用字体默认值。
    final String fontVariationCss = resolvedFontVariation.isEmpty
        ? ''
        : 'font-variation-settings: $resolvedFontVariation !important;';

    // 行首禁则用 `normal` 而不是 `strict`（BUG-2929）：二者唯一的差别是 CJ 类（小假名 っゃゅょ…
    // 与长音 ー）在 `strict` 下也不许出现在行首，于是「たった」「コート」恰好落在列尾时，
    // 浏览器只能把前一个字一起推到下一列，本列留出一格空白、视觉上像被错误换行。
    // 。、」） 等标点在 `normal` 下仍然禁止行首，与日文出版的常规排版一致。
    //
    // 「两端对齐」（BUG-3484）：开关开时必须**主动**注入 `text-align: justify`，不能只是
    // 「不注入 start」——那样对齐完全取决于书自带 CSS，Standard Ebooks 这类不给正文写
    // text-align 的书就始终左对齐、行尾参差。声明只挂在 `body` 上靠继承下放（与关闭时的
    // `start` 同一层级）：书里**显式**给元素写了 text-align 的（标题/页眉居中、署名/引文
    // 出处右对齐、诗行/版权页左对齐等）是元素自己的声明、优先于继承值，原样保留；只有
    // 没写对齐、靠继承的正文段落被两端对齐。末行仍按 `text-align-last: auto` 落在行首。
    // 开关开时不注入 hanging-punctuation / line-break，与修复前一致（不改日文排版既有行为）。
    final String gridCss = settings.enableTextJustification
        ? 'text-align: justify !important;'
        : '''
text-align: start !important;
hanging-punctuation: allow-end !important;
line-break: normal !important;''';

    // 段落可以跨页（拍板 kk19EbWI7h）：此前 `p { break-inside: avoid !important }` 让放不下的
    // 段落整段去下一页，字号大时页底空出很多行，书 / 用户的 CSS 也盖不掉。规则见
    // [paginatedFlowCss]。有声书「按行推进」（拍板 WAOxWX1qp3）挪一行就得真有一行从下一页
    // 补进来，所以那种跟读方式下连孤行寡行也不控制（留 2 行的话只挪一行时那一行会被扣在
    // 下一页）。只有翻页模式有「页」：连续滚动与 VN 不发。
    final String pageBreakCss = settings.isVnMode || settings.isContinuousMode
        ? ''
        : paginatedLineFlow
        ? '''
p {
  break-inside: auto !important;
  -webkit-column-break-inside: auto !important;
}
body, body * {
  orphans: 1 !important;
  widows: 1 !important;
}'''
        : paginatedFlowCss(
            prioritizeBookStyles: settings.prioritizeReaderStyles,
          );

    // TODO-861①（移植 Hoshi `ebf5423`）：段落间距。>0 时给 `<p>` 注入主轴方向的
    // margin —— 横排走 top/bottom、竖排走 left/right（与 iOS 的 verticalWriting
    // 分支同构，竖排 inline 轴是水平方向）。=0 时不注入（边界，零行为变化）。这是
    // 顶层规则、对 paginated/continuous 两布局都生效（插在主 return 的 `<body>`
    // 规则之后，其 `!important` 压过 UA 默认段距）。
    final double paragraphSpacing = math.max(0, settings.paragraphSpacing);
    final String paragraphSpacingCss = paragraphSpacing > 0
        ? (isVertical
              ? '''
p {
  margin-right: ${paragraphSpacing}em !important;
  margin-left: ${paragraphSpacing}em !important;
}'''
              : '''
p {
  margin-top: ${paragraphSpacing}em !important;
  margin-bottom: ${paragraphSpacing}em !important;
}''')
        : '';

    // TODO-861④（移植 Hoshi `f286108`）：图片防剧透模糊。开启时大图盖 24px 高斯
    // 模糊；JS（reader_pagination_scripts）给这些图加 `blurred` 类，点击揭开。
    // `clip-path: inset(0)` 复刻 Hoshi `55a32cd` 修复（竖排 0 横向 padding 时
    // blur 图被裁切/隐藏）。=false 时不注入（边界，零行为变化）。
    final String blurImagesCss = settings.blurImages
        ? '''
img.block-img.blurred,
svg.block-img.blurred {
  filter: blur(24px) !important;
  clip-path: inset(0) !important;
}'''
        : '';

    final String furiganaCss = _furiganaCss(settings.furiganaMode);

    final String textIndentCss = settings.textIndentation > 0
        ? 'text-indent: ${settings.textIndentation}em !important;'
        : '';

    final String vertKerningCss =
        settings.enableVerticalFontKerning && isVertical
        ? 'font-kerning: normal !important;'
        : '';

    // 竖排比例字距（vpal）与 Linux 上要显式打开的 `vert` 是同一条属性，只能由一处拼。
    final String verticalFeaturesCss = isVertical
        ? VerticalGlyphFeatures.declaration(
            proportional: settings.enableFontVPAL,
            important: true,
          )
        : '';

    final String textOrientCss = isVertical
        ? 'text-orientation: ${settings.verticalTextOrientation};'
        : '';

    // 单页不发 column-count（列数由 column-width == content-box 定为 1），双页发 2。
    final String columnsCss = pageColumns >= 2
        ? 'column-count: $pageColumns !important;'
        : '';

    const String imageMaxWidth = ReaderLayoutDefaults.imageMaxWidthFallbackCss;
    const String imageMaxHeight =
        ReaderLayoutDefaults.imageMaxHeightFallbackCss;

    // TODO-909: three-state layout. VN gets its own stage layout (NOT the
    // paginated column geometry — a VN screen is one detached Block rendered on
    // `fushi-vn-stage`, so reusing column-width/gap geometry would fight the
    // stage). Falling through to the paginated `else` would silently give VN the
    // column model, so VN must be selected explicitly here.
    // 三布局生成器共享的公共参数（单一真相源，见 _LayoutCssArgs）。一次构建，按 view-mode 分发。
    final _LayoutCssArgs layoutArgs = (
      settings: settings,
      isVertical: isVertical,
      colors: colors,
      resolvedFontFamily: resolvedFontFamily,
      fontWeightCss: fontWeightCss,
      fontVariationCss: fontVariationCss,
      textSpacingCss: textSpacingCss,
      paddingCss: paddingCss,
      gridCss: gridCss,
      textIndentCss: textIndentCss,
      vertKerningCss: vertKerningCss,
      verticalFeaturesCss: verticalFeaturesCss,
      textOrientCss: textOrientCss,
      marginTopCss: marginTopCss,
      marginBottomCss: marginBottomCss,
      marginLeftCss: marginLeftCss,
      marginRightCss: marginRightCss,
    );
    final String layoutCss = settings.isVnMode
        ? _vnLayoutCss(layoutArgs)
        : settings.isContinuousMode
        ? _continuousLayoutCss(layoutArgs)
        : _paginatedLayoutCss(
            layoutArgs,
            columnGapCss: columnGapCss,
            columnWidthCss: columnWidthCss,
            columnsCss: columnsCss,
            contentClipCss: contentClipCss,
            clipTopCss: clipTopCss,
            clipBottomCss: clipBottomCss,
            clipLeftCss: clipLeftCss,
            clipRightCss: clipRightCss,
          );

    final String readerStylePriority = settings.prioritizeReaderStyles
        ? ''
        : ' !important';
    // BUG-2761：只有多列分页有跨列问题，连续滚动与 VN 不发。
    final String rubyPageTopReserveCss =
        settings.isVnMode || settings.isContinuousMode
        ? ''
        : _webKitPaginatedRubyReserveCss(settings.lineHeight);
    // BUG-2819：末页够不着也只发生在多列分页。
    final String paginatedScrollEndCss =
        settings.isVnMode || settings.isContinuousMode
        ? ''
        : _webKitPaginatedScrollEndCss();
    // BUG-6035：插图页只有翻页模式有（连续没有「页」，VN 自己把独立插图排成一屏）。
    final String illustrationPageCss =
        settings.isVnMode || settings.isContinuousMode
        ? ''
        : paginatedIllustrationPageCss;
    // 竖排对开：只在翻页 + 竖排下发（滚动 / VN 不经 multicol）。
    final bool spread =
        layout.verticalSpread &&
        isVertical &&
        !settings.isVnMode &&
        !settings.isContinuousMode;
    final String verticalSpreadCss = spread
        ? ReaderContentStyles.verticalSpreadCss(
            marginLeftCss: marginLeftCss,
            marginRightCss: marginRightCss,
            gapPx: columnGapPx,
            minColumnHeightPx: fontSizeFloorPx,
          )
        : '';
    // 中缝折痕：只有翻页模式一屏两页（横排恰好两栏 / 竖排对开）时才有「两页之间」。
    // 竖排对开的两页左右并排，折痕与横排两栏同一条竖线（content-box 中线），所以按横排
    // 几何画；它和对开几何同生共死——包进同一个 @supports，不支持 column-wrap 的 WebView
    // 退回单条竖排时不会在正文中间画出一道阴影。
    final String pageCreaseCss;
    if (settings.pageCrease &&
        !settings.isVnMode &&
        !settings.isContinuousMode &&
        (pageColumns == 2 || spread)) {
      final String crease = ReaderContentStyles.pageCreaseCss(
        isVertical: isVertical && !spread,
        shadeColor: colors.textColor,
        marginTopCss: marginTopCss,
        marginBottomCss: marginBottomCss,
        marginLeftCss: marginLeftCss,
        marginRightCss: marginRightCss,
        columnGapPx: columnGapPx,
      );
      pageCreaseCss = spread
          ? '@supports (column-wrap: wrap) {\n$crease}\n'
          : crease;
    } else {
      pageCreaseCss = '';
    }

    return '''
$resolvedFontFaces
$pageBreakCss
@media (prefers-color-scheme: light) { :root { --fushi-system-text-color: #000; } }
@media (prefers-color-scheme: dark) { :root { --fushi-system-text-color: #fff; } }
:root {
  --fushi-sentence-audio-text-color: ${sentenceAudioTextColor ?? colors.textColor};
  --fushi-sentence-audio-background-color: ${sentenceAudioHighlightColor ?? colors.sentenceAudioHighlightColor};
  --fushi-sentence-audio-recolor: ${sentenceAudioText != null ? 1 : 0};
${highlightStrokeCssVariables(settings.highlightStrokeConfigs, einkMode: einkMode, darkBackground: isDarkBackground(colors.backgroundColor), paperColor: colors.backgroundColor, inkColor: colors.textColor, motionEnabled: motionEnabled)}}
${_authorTypeCss(settings, userFontFamily)}
html {
  /* TODO-1308 (BUG): the legacy WebKit property
     `-webkit-line-box-contain: block glyphs replaced` (cargo-ported from Hoshi
     in ec4abf78a) has been REMOVED here. It told the engine to size line boxes
     to glyphs only, i.e. to NOT reserve the extra leading a <ruby>'s <rt>
     annotation needs. Current Blink dropped support for the property entirely
     (CSS.supports('-webkit-line-box-contain', ...) === false on WebView2 /
     recent Android WebView), so it was already a dead no-op for most users. But
     on older Android System WebView that still honours it, the stripped reserve
     means the furigana has nowhere to sit: in vertical-rl the annotation lives
     on the column's cross axis (to the right of the base column), so with the
     reserve gone the <rt> collapses INTO the base-character column — "假名跑到
     文字中间". The overlap re-materialises after a TOC/bookmark/search jump
     because `_applyChapterHighlights` (navigation.part.dart) forces a style
     recalc / incremental relayout on the freshly-scrolled content, re-applying
     the glyph-only line-box constraint. Removing the declaration restores the
     default line-box behaviour (which reserves ruby space) on every engine —
     exactly what current Blink already does correctly (zero regression there),
     and the BUG-108 lesson that Blink WebViews do not add ruby leading unless
     the line box is allowed to grow.
     BUG-2472 addendum: on WebKit (macOS / iOS) the SAME reserve is what makes a
     paragraph whose first line carries furigana taller than its neighbours. The
     first fix emitted `block replaced` here for Apple only; BUG-2482 showed that
     in quirks mode it also drops the strut of every line whose text lives only
     inside inline boxes (TOC entries, `<p><br/></p>` blank lines collapse to
     zero height). The property is therefore emitted on NO engine any more; the
     WebKit-only ruby fix lives in _webKitRubyAnnotationCss (a negative
     margin-block-start on the annotation box). */
  /* Themed scrollbar: the track stays transparent so it shows the page
     background, and the thumb takes the theme text colour (already alpha<1),
     so dark themes get a light thumb and light themes a dark one. The standard
     props cover Firefox/Chromium 121+; the -webkit pseudo-elements below cover
     Android WebView / Windows WebView2 / macOS WKWebView. */
  scrollbar-width: thin;
  scrollbar-color: ${colors.textColor} transparent;
  /* Pin the UA colour scheme to the reader theme (not the OS). WebView2 uses
     Fluent overlay scrollbars that ignore ::-webkit-scrollbar and follow the
     system light/dark setting; declaring color-scheme makes that native
     scrollbar flip to match the book's background instead of staying dark on a
     light page (or vice versa). */
  color-scheme: ${colors.colorScheme};
}
::-webkit-scrollbar {
  width: 8px;
  height: 8px;
}
::-webkit-scrollbar-track {
  background: transparent;
}
::-webkit-scrollbar-thumb {
  /* padding-box clip + transparent border insets the coloured area, giving a
     slim, soft thumb instead of a heavy full-width bar. */
  background-color: ${colors.textColor};
  background-clip: padding-box;
  border: 2px solid transparent;
  /* M3E：全圆头拇指（与 app 内 Flutter 滚动条同一形状）。 */
  border-radius: 999px;
}
::-webkit-scrollbar-corner {
  background: transparent;
}
$layoutCss
$verticalSpreadCss$paginatedScrollEndCss$pageCreaseCss$paragraphSpacingCss
img.block-img {
  /* max-width / max-height = 页面容纳约束，恒 !important（见文件内说明）。 */
  max-width: var(--fushi-image-max-width, $imageMaxWidth) !important;
  max-height: var(--fushi-image-max-height, $imageMaxHeight) !important;
  width: auto$readerStylePriority;
  height: auto$readerStylePriority;
  display: block$readerStylePriority;
  margin: auto$readerStylePriority;
  break-inside: avoid !important;
  -webkit-column-break-inside: avoid !important;
  object-fit: contain$readerStylePriority;
  cursor: pointer;
  /* BUG-1828：命中区 = 图片本身。`img.block-img` 用 max-width/max-height + width/
     height:auto，盒子等于图片，不产生 letterbox，所以整个盒子都可点。 */
  pointer-events: auto !important;
}
.block-img-wrapper {
  display: flex !important;
  justify-content: center !important;
  align-items: center !important;
  break-inside: avoid !important;
  -webkit-column-break-inside: avoid !important;
  /* BUG-1828：wrapper 是**纯居中布局盒**，横向撑满整列，图片只是 margin:auto 居中在
     里面。命中判据 `_fushiBlockImageUrl` 走 `target.closest('.block-img-wrapper')`，
     判的是「在不在这个盒子里」而不是「有没有点在图片上」——于是图片两侧的留白也算
     点中图片，`onTapEmpty` 永远触发不到，底栏唤不出来（整章只有一张图时全页无一处
     例外，用户被关死在页内）。让布局盒不参与命中，留白处 elementFromPoint 就落回
     正文，closest 自然返回 null。一条不变量同时管住 tap / touch / contextmenu /
     右键四个命中点，不必给每个调用点补坐标参数。 */
  pointer-events: none !important;
}
$illustrationPageCss
img:not(.block-img) {
  max-width: 100% !important;
  max-height: var(--fushi-image-max-height, $imageMaxHeight) !important;
  object-fit: contain$readerStylePriority;
}
p > img:only-child, div > img:only-child, section > img:only-child, figure > img:only-child {
  display: block;
  margin-left: auto;
  margin-right: auto;
}
svg {
  max-width: var(--fushi-image-max-width, $imageMaxWidth) !important;
  max-height: var(--fushi-image-max-height, $imageMaxHeight) !important;
  width: 100%$readerStylePriority;
  height: 100%$readerStylePriority;
  display: block$readerStylePriority;
  margin: auto$readerStylePriority;
  break-inside: avoid !important;
  -webkit-column-break-inside: avoid !important;
}
svg.block-img {
  /* Fixed-layout <svg><image> cover/illustration promoted to a block image by
     _sharedInitImages: give it a definite page-sized box so its inner <image>
     meet-fits + centres (the generic svg width/height:100% above can't resolve
     against an indefinite reflow column, leaving the cover stuck at the edge).
     The .block-img-wrapper then centres the box; cursor matches img.block-img. */
  width: var(--fushi-image-max-width, $imageMaxWidth)$readerStylePriority;
  height: var(--fushi-image-max-height, $imageMaxHeight)$readerStylePriority;
  margin: auto$readerStylePriority;
  cursor: pointer;
  /* BUG-1828：与 `img.block-img` 不同，这里是**定值** width/height（上面那段注释解释了
     为什么必须给定值盒），于是内部 `<image>` 按 `xMidYMid meet` 在盒内 letterbox——盒子
     远宽于画面（实测 1364px 视口下盒 1295px、画面仅 549px）。所以 svg 盒子本身不参与
     命中，只有内部 `<image>` 可点，命中区才等于用户看得见的那张图。 */
  pointer-events: none !important;
}
svg.block-img image {
  /* BUG-1828：真正的命中区。`<image>` 的边框盒就是 meet 之后画面所占的矩形。 */
  pointer-events: auto !important;
}
$blurImagesCss
$furiganaCss
/* TODO-1308 (BUG-611 follow-up): the reader FORCES the writing mode, so it must
   also own the <ruby> formatting context. Real vertical EPUBs (e.g. light novels)
   ship legacy furigana CSS such as `rt { display: inline-block }` /
   `ruby { display: inline-block }` — patterns that rendered under old WebKit's
   ruby model but, under Blink's modern ruby (WebView2 / recent Android WebView),
   drop the <rt> out of its annotation box. In vertical-rl the furigana then
   collapses ~one base glyph DOWN the column: 貫(かん)禄(ろく) renders with かん
   between 貫/禄 and ろく floating to the base's right at the wrong height
   (measured dyRatio≈0.95 vs 0 correct). The reader style tag is injected LAST in
   <head> (webview.part.dart `_buildSanitizedChapterHtml`), so these
   !important rules win the cascade over the book stylesheet and re-assert the
   correct ruby structure (rt display is owned by _furiganaCss so `hide` mode's
   display:none still wins there). This is engine-agnostic and a no-op for books
   that don't override the ruby display (these ARE the UA defaults).

   BUG-666 (TODO-1308 follow-up): owning writing-mode + display is not enough —
   the reader must ALSO own `ruby-position`. Legacy vertical EPUBs ship
   `ruby { ruby-position: under }` (or the WebKit alias `-webkit-ruby-position:
   after`), which in vertical-rl throws the furigana to the LEFT of the base
   column instead of the correct Japanese side (the right). Blink resolves the
   `-webkit-` alias onto the same `ruby-position` longhand, so this later
   !important declaration wins the cascade over either spelling. `over` maps to
   line-over in horizontal-tb (furigana ABOVE the base) and to the right in
   vertical-rl (furigana RIGHT of the base) — the correct side for Japanese in
   both writing modes. This also keeps the audiobook/selection highlight on the
   base characters: the full-fill background (BUG-716) paints the <ruby> element
   box, and `over` keeps the furigana in its own annotation lane on the correct
   side (the right in vertical-rl) so it stays outside the highlighted base box;
   the book's `under` would throw furigana to the left and back under the base.
   display unchanged, so the 65fd8d03d non-collapse (dyRatio≈0) is preserved.

   TODO-1308 (user re-report): owning ruby/rt display is STILL not enough for
   <rb>/<rtc> markup (W3C ruby extensions / JIS mono-ruby, e.g.
   <ruby><rb>貫</rb><rtc><rt>かん</rt></rtc><rb>禄</rb><rtc><rt>ろく</rt></rtc></ruby>).
   Blink has NO rb/rtc support (CSS.supports('display','ruby-base') and
   ('display','ruby-text-container') are both false on WebView2; the elements
   default to inline), so an <rt> forced to display:ruby-text INSIDE an inline
   <rtc> is wrapped in an ANONYMOUS ruby at its flow position: the annotation
   becomes its own inline character slot in the BASE column (measured on the
   real WebView2 by reader_vertical_ruby_forms_itest.dart: かん occupies a full
   cell between 貫 and 禄, pushing 禄 one cell down; ろく lands below the
   word) — exactly the user screenshot. Fix: the reader owns the layout role of
   EVERY ruby descendant — rb → inline (base content), rtc → ruby-text (ONE
   annotation level; the mode-dependent rtc display is owned by _furiganaCss
   next to rt), rtc > rt → inline (a plain run INSIDE the rtc annotation, so
   it pairs with the preceding base instead of spawning an anonymous ruby
   slot). Interleaved per-base <rtc> regains correct mono pairing; a single
   trailing <rtc> degrades to standard group-ruby rendering (annotation spans
   the word). Both keep every annotation in the lane. */
ruby {
  display: ruby !important;
  ruby-position: over !important;
}
${_webKitRubyAnnotationCss()}${rubyPageTopReserveCss}ruby rp {
  display: none !important;
}
ruby rb {
  display: inline !important;
}
ruby rt, ruby rp {
  -webkit-user-select: none;
  user-select: none;
}
/* TODO-1279：书籍里长按拖选正文时，WebView 引擎会把长按拖选翻译成**原生文本选区**
   （蓝色 ::selection），与我们自绘的查词选区高亮（::highlight(fushi-selection) /
   .fushi-dict-highlight）叠成「双选区并存」。查词命中不依赖原生选区——它走
   getCharacterAtPoint → caretPositionFromPoint + Range + CSS Highlights API，与
   user-select 无关（user-select 只管用户能否拖选、不影响程序化 Range/caret 与
   ::highlight 绘制）。原生选区在触屏上唯一「消费者」并不存在：Ctrl+C 复制
   （caret.part.dart 的 desktopShouldHandleCopyGesture）与右键「查词/复制/导出」菜单
   （chrome.part.dart 的 _showReaderTextContextMenu）都 isWindowsPlatform / 桌面门控，
   触屏没有任何路径读原生选区。故按指针类型消除这条特殊情况：粗指针（触屏，pointer:
   coarse——手机/平板 WebView 报告的主指针）禁用原生 user-select + iOS 长按 callout，
   长按拖选只留我们的查词高亮；细指针（鼠标，pointer: fine——桌面 WebView2 / WKWebView /
   Linux）不受影响，桌面 Ctrl+C 复制与右键导出所依赖的 window.getSelection() 原生选区
   照旧。这是 CSS 层的根因修复，不再靠 selectstart 的 <400ms 时窗 preventDefault
   （长按天然 >400ms 会逃逸）去追着压制。
   BUG-2607：iOS 不走这条 user-select 规则——WebKit 对 user-select:none 的文字
   **不绘制任何 ::highlight()**，见 _touchNativeSelectionCss。 */
${_touchNativeSelectionCss()}/* BUG-765 续：移动端选区起止手柄的强调色跟随主题。reader_selection_scripts.dart 里
   自绘的起/止手柄用 var(--fushi-sel-handle) 引用本变量；主题切换重注入本 CSS 时手柄
   颜色自动更新，无需 JS 感知主题。用主题 linkColor（各主题的饱和强调色）而非查词高亮
   色（0.35 低透明 tint，太淡不适合实心抓手）。 */
:root { --fushi-sel-handle: ${linkColor ?? colors.linkColor}; }
$themedRubyCss$nativeSelectionCss/* 高亮条一律一个字高（用户 2026-10-15「所有字体都要一个字高」）。所有高亮的底色都由窄条层
   window.__fushiLanes（reader_selection_scripts.dart）在正文下面统一画：沿块方向居中、厚
   ${highlightLaneEm}em，同一行里同一层的片段并成一条；叠放自下而上 有声书当前句 → 收藏 → 搜索 → 查词
   （BUG-125：查词压过当前句）。下面各路径（::highlight、ruby 分流 class、有声书 wrapper、旧 WebView
   包裹 span）的底色一律透明，只留字色与收藏下划线——::highlight() 只能设 background-color、元素背景
   按文字盒铺，盒厚 = 字体 ascent + descent（Hiragino 1.14em、Noto Sans JP 约 1.45em），都收不窄。
   BUG-125：查词高亮用不透明色（见 selectionOpaque 注释）。 */
::highlight(fushi-selection) {
  background-color: transparent;
  color: $selectionTextValue;
}
/* BUG-110：<ruby> 内的字不走 ::highlight（竖排下会双绘成深色带），改给 ruby 元素
   加 class，由窄条层按基字画一遍。移植自 Hoshi-Reader-Android。 */
ruby.fushi-selection-ruby-active {
  background-color: transparent !important;
  color: $selectionTextImportant;
}
$selectionRubyTextCss/* 收藏句高亮同时服务 CSS Highlight、旧 WebView span fallback、以及 ruby 分流 class；
   三条路径共用 underline，和 sentenceAudioHighlight/current sentence 重叠时仍保留收藏语义。 */
${_favoriteHighlightCss('yellow', 'rgb(184, 132, 0)')}
${_favoriteHighlightCss('green', 'rgb(0, 126, 54)')}
${_favoriteHighlightCss('blue', 'rgb(36, 92, 190)')}
${_favoriteHighlightCss('pink', 'rgb(196, 38, 92)')}
${_favoriteHighlightCss('purple', 'rgb(126, 0, 190)')}
${favoriteHighlightUnderlineOverrideCss(settings.highlightStrokeConfig(HighlightKind.favorite), einkMode: einkMode)}.fushi-dict-highlight {
  background-color: transparent !important;
  color: $selectionTextImportant;
}
$sentenceAudioHighlightCss
/* BUG-110：sentenceAudioHighlight 跟随高亮里 <ruby> 元素用 class（不走 ::highlight，避免竖排双绘）。 */
ruby.fushi-sentence-audio-ruby-active {
  color: $sentenceAudioElementColor;
  background-color: transparent !important;
}
/* BUG-125：同一 <ruby> 同时带查词+音频两个 class 时，振假名字也只显示查词层（查词优先）。 */
ruby.fushi-selection-ruby-active.fushi-sentence-audio-ruby-active {
  color: $selectionTextValue !important;
}
::highlight(fushi-search) {
  background-color: transparent;
}
.fushi-sentence-audio-cue {
  background-color: transparent;
}
/* 有声书当前句：wrapper 只管字色，底色由窄条层画（整句同一行的片段并成一条圆角窄条，
   被振假名拆开的 wrapper 之间不留缝、不叠色，BUG-2780 / 2806 / 3326 的缝与接头一并消失）。 */
.fushi-sentence-audio-cue.fushi-sentence-audio-active {
  color: $sentenceAudioElementColor;
  background-color: transparent !important;
}
/* BUG-2806 起基字 wrapper 在 <ruby> 里面：查词 ruby 里的 wrapper 让出字色（BUG-125 查词优先）。 */
ruby.fushi-selection-ruby-active .fushi-sentence-audio-cue.fushi-sentence-audio-active {
  color: inherit !important;
}
/* 窄条层：body 里一个 z-index:-1 的绝对定位层，跟正文一起滚动，画在正文之下、body 背景之上
   （body 是它的包含块与层叠上下文，见 body 规则）。 */
fushi-hl-lanes {
  position: absolute !important;
  left: 0 !important;
  top: 0 !important;
  width: 0 !important;
  height: 0 !important;
  margin: 0 !important;
  padding: 0 !important;
  border: 0 !important;
  z-index: -1 !important;
  display: block !important;
  overflow: visible !important;
  pointer-events: none !important;
}
fushi-hl-lanes-group {
  display: block !important;
}
/* BUG-3421：书自带底色的段落 / 块（p { background } 等）的底色画在 body 层之后，会盖住窄条。这种元素里
   的字由窄条层画进元素自己的一层（同上 z-index:-1 的 fushi-hl-lanes，挂在元素末尾），元素自成层叠上下文，
   于是窄条在它的底色之上、它的字之下。isolation 不改包含块、不改几何；书的底色本身不动。 */
[data-fushi-hl-backdrop] {
  isolation: isolate !important;
}
fushi-hl-lane {
  position: absolute !important;
  display: block !important;
  pointer-events: none !important;
}
/* 笔触样式（马克笔等）的 SVG：盒子 = 这组笔划的包围盒（left/top/width/height 由窄条层写在内联
   !important 上，viewBox 同位同大，路径坐标就是 host 局部坐标）。必须压过上面给插图的通用 svg 规则
   （width/height:100% → 在 0 宽的层里算成 0×0，SVG 规范里 0 尺寸的 svg 整张不渲染；max-* 会裁小）。
   overflow 只是兜底：笔划不靠溢出区显示（BUG-3506，WebKit 竖排算不对溢出区的重绘范围）。 */
fushi-hl-lanes svg.fushi-mark-ink {
  position: absolute !important;
  max-width: none !important;
  max-height: none !important;
  margin: 0 !important;
  display: block !important;
  overflow: visible !important;
  pointer-events: none !important;
}
/* 用户 10-09：有声书当前句的高亮条做圆角，每一行一条、两端圆。 */
fushi-hl-lane[data-hl="fushi-sentence-audio"] {
  background-color: var(--fushi-sentence-audio-background-color);
  border-radius: 0.2em;
}
fushi-hl-lane[data-hl="fushi-search"] { background-color: rgba(255, 200, 0, 0.45); }
fushi-hl-lane[data-hl="fushi-selection"] { background-color: $selectionOpaque; }
fushi-hl-lane[data-hl="fushi-hl-yellow"] { background-color: var(--fushi-hl-yellow, rgba(255,220,0,0.35)); }
fushi-hl-lane[data-hl="fushi-hl-green"] { background-color: var(--fushi-hl-green, rgba(0,200,83,0.30)); }
fushi-hl-lane[data-hl="fushi-hl-blue"] { background-color: var(--fushi-hl-blue, rgba(68,138,255,0.30)); }
fushi-hl-lane[data-hl="fushi-hl-pink"] { background-color: var(--fushi-hl-pink, rgba(255,64,129,0.30)); }
fushi-hl-lane[data-hl="fushi-hl-purple"] { background-color: var(--fushi-hl-purple, rgba(170,0,255,0.25)); }
${einkMode ? '' : _plainCueActiveCss(customText: sentenceAudioTextColor != null)}
/* 链接色**恒** !important，不跟随「优先书籍样式」。这是阅读器唯一强制链接色的地方：
   撤掉后书自带的 `a{color:#000}`（EPUB 里极常见）在深色主题（背景 #0A0A0A）下就是
   黑底黑字，脚注/注释跳转链接直接不可见。开关的正当理由是「出版商 CSS 是为它自带的
   插图排的」——那对图片尺寸成立，对链接色不成立（书不知道用户选了什么主题背景）。
   e-ink 模式另有无条件兜底，普通主题没有。 */
a {
  color: ${linkColor ?? colors.linkColor} !important;
}
${_sentenceAudioRecolorCss(textColor: sentenceAudioText, selectionTextValue: selectionTextValue)}${einkMode ? _einkOverrideCss(einkDark: einkDark) : ''}
''';
  }

  /// 阅读器所有高亮条的厚度（块方向，竖排是横向、横排是纵向），单位 em。
  ///
  /// 行内盒的块方向厚度是字体的 ascent + descent，与 line-height 无关：Hiragino 1.14em，
  /// Noto Sans JP、Klee One 这类日文字体约 1.45em，背景整盒铺满就比字宽出一截、蹭到旁边的
  /// 振假名（用户 10-13 反馈）。用户 2026-10-15 拍板「所有字体都要一个字高」：窄条固定 1em、
  /// 居中，正好是基字 em 盒——Apple 的注音规则（`--fushi-ruby-pull`，见
  /// assets/reader_engine/ruby_metrics.js）把注音 em 盒拉到基字 em 盒边上，条再宽就会擦到振假名。
  /// 字体本身比 1em 薄时按盒厚画，等于原样。这是 CJK 的厚度；西文（及其它非 CJK 文字）按字体真实
  /// 度量盖住上伸 / 下延字形（BUG-3435），有注音时条一律收到振假名墨迹之外。窄条由 JS 窄条层 `__fushiLanes`
  /// （reader_selection_scripts.dart）画，它的 `LANE_EM` 与本常量逐字相同（测试钉住）。
  static const double highlightLaneEm = 1.0;

  /// 一种收藏色：::highlight、旧 WebView 包裹 span、ruby 分流 class 三条路径都只留下划线，
  /// 底色由窄条层画（颜色见 `fushi-hl-lane[data-hl="fushi-hl-<色>"]`）。
  static String _favoriteHighlightCss(String color, String fallbackMark) =>
      '''
::highlight(fushi-hl-$color),
.fushi-hl-$color,
ruby.fushi-hl-$color-ruby-active {
  background-color: transparent;
  text-decoration-line: underline;
  text-decoration-color: var(--fushi-hl-$color-mark, $fallbackMark);
  text-decoration-thickness: 0.12em;
  text-underline-offset: 0.18em;
}
.fushi-hl-$color,
ruby.fushi-hl-$color-ruby-active {
  background-color: transparent !important;
}''';

  /// 非 sasayaki cue（SRT / VTT / LRC 合成书的 `[data-cue-id]`、`[data-fushi-sid]`）
  /// 的当前句由 `AudiobookBridge` 打 `.fushi-active`（分页 / 滚动 / VN 的
  /// `highlightSelectorCue` 都是它），底色原本只取 bridge 注入时的高亮色——「当前句
  /// 高亮」样式组（底色开关 / 自定义字色）对这类书完全不生效，且 bridge 只在进章时
  /// 注入、改设置不会刷新。这里让它读与 sasayaki 路径同一组 CSS 变量（随正文 CSS
  /// 热更）。
  ///
  /// - 底色透明：当前句的窄条由窄条层 `__fushiLanes` 读 `.fushi-active` 画，颜色读同一个变量
  ///   （`fushi-hl-lane[data-hl="fushi-sentence-audio"]`），开着底色时观感不变、只是变成 1em 窄条。
  /// - 字色只在用户设了自定义字色 / 关了底色时才写：默认不改 `.fushi-active` 的字色
  ///   （历史行为，书自带的彩色字不被压成正文色）。
  /// - 墨水屏不输出：墨水屏把这组变量钉成透明 / inherit，套上去当前句就看不见了，
  ///   保持 bridge 原样。
  static String _plainCueActiveCss({required bool customText}) {
    final String color = customText
        ? '  color: var(--fushi-sentence-audio-text-color) !important;\n'
        : '';
    // 引擎的 author_styles.js 换掉看不清的作者字色时，当前句让给这里的自定义字色。
    final String inkOverride = customText
        ? ':root { --fushi-plain-cue-text-color: '
              'var(--fushi-sentence-audio-text-color); }\n'
        : '';
    return '$inkOverride.fushi-active {\n'
        '$color'
        '  background-color: transparent !important;\n'
        '}';
  }

  /// 当前句换字色（关底色默认改字色或用户自定义字色，且非墨水屏）时的高特异性覆盖规则。
  ///
  /// 排在 `a { color !important }` 之后并以双 `:not(#…)`（特异性 `(2, *, *)`）压过书内
  /// id + `!important`、内联 `style="color:…"`、以及 `author_styles.js` 的 `(1, 5, 0)`
  /// 换色规则，同时覆盖当前句内部的带色后代（`<span>`/`<rb>`/`<a>`/`<font>`）；注音
  /// `<rt>`/`<rtc>`/`<rp>` 与查词选区（BUG-125 查词优先）显式让位。
  static String _sentenceAudioRecolorCss({
    required String? textColor,
    required String selectionTextValue,
  }) {
    if (textColor == null) return '';
    return '''
.fushi-sentence-audio-cue.fushi-sentence-audio-active:not(#fushi-hl):not(#fushi-hl-s),
.fushi-sentence-audio-cue.fushi-sentence-audio-active:not(#fushi-hl):not(#fushi-hl-s) *:not(rt):not(rtc):not(rp):not(.fushi-dict-highlight):not(.fushi-selection-ruby-active),
ruby.fushi-sentence-audio-ruby-active:not(#fushi-hl):not(#fushi-hl-s),
ruby.fushi-sentence-audio-ruby-active:not(#fushi-hl):not(#fushi-hl-s) *:not(rt):not(rtc):not(rp):not(.fushi-dict-highlight):not(.fushi-selection-ruby-active),
.fushi-active:not(#fushi-hl):not(#fushi-hl-s),
.fushi-active:not(#fushi-hl):not(#fushi-hl-s) *:not(rt):not(rtc):not(rp):not(.fushi-dict-highlight):not(.fushi-selection-ruby-active) {
  color: var(--fushi-sentence-audio-text-color) !important;
}
ruby.fushi-selection-ruby-active.fushi-sentence-audio-ruby-active:not(#fushi-hl):not(#fushi-hl-s),
ruby.fushi-selection-ruby-active.fushi-sentence-audio-ruby-active:not(#fushi-hl):not(#fushi-hl-s) *:not(rt):not(rtc):not(rp),
ruby.fushi-selection-ruby-active .fushi-sentence-audio-cue.fushi-sentence-audio-active:not(#fushi-hl):not(#fushi-hl-s),
ruby.fushi-selection-ruby-active .fushi-sentence-audio-cue.fushi-sentence-audio-active:not(#fushi-hl):not(#fushi-hl-s) *,
.fushi-active .fushi-selection-ruby-active:not(#fushi-hl):not(#fushi-hl-s) *:not(rt):not(rtc):not(rp),
.fushi-active .fushi-dict-highlight:not(#fushi-hl):not(#fushi-hl-s) {
  color: $selectionTextValue !important;
}
''';
  }

  /// 墨水屏模式覆盖块（追加在正文 CSS 最末尾，级联优先级最高）。
  ///
  /// 设计对齐 Hoshi-Reader-Android 的 E-ink 适配：
  /// - 高亮全部从「半透明色块背景」改为**线式标记**——色块在墨水屏上是一大片
  ///   抖动灰阶，且每次高亮移动都触发大面积刷新；下划线只刷新贴近文字的一条线。
  ///   四类高亮一律画成「下划线」笔触样式（[HighlightKind.einkEffective]：用户选了下划线就用
  ///   自己调的粗细 / 线型 / 离字距离，否则查词=粗实线、有声书跟随=细实线、搜索命中=双线、
  ///   收藏句=实线；五色在灰阶屏上不可分，线本身就是收藏语义）。线由窄条层逐行量出来画成
  ///   SVG（BUG-3886），不经 text-decoration——Blink 上 CSS Highlight 一生效就裁字形墨迹，
  ///   还会在注音、着重号处断线；线色是正文色（`--fushi-mark-<种类>-ink`）。
  /// - 跟读线用**实线**而非虚线：上游 HSA 的墨水屏跟读高亮是 overlay 层画的
  ///   1.5px 实心直线条（reader-popup-host.js `renderSasayakiHighlight`），
  ///   虚线在慢刷新屏上每段短划都是独立的黑白跳变，既更脏也更难一眼定位当前句。
  /// - `--fushi-reader-eink-mode: 1` 供 JS 侧读：连续模式跟随滚动短路成瞬时
  ///   （reader_pagination_scripts）。
  /// - 关掉书籍自带的 transition/animation，慢刷新屏上任何补间都是残影。
  static String _einkOverrideCss({required bool einkDark}) {
    final String fg = einkDark ? '#fff' : '#000';
    return '''
/* ── E-ink 墨水屏模式覆盖（必须保持在生成 CSS 的最末尾） ── */
:root {
  --fushi-reader-eink-mode: 1;
  --fushi-sel-handle: $fg;
  --fushi-sentence-audio-text-color: inherit;
  --fushi-sentence-audio-background-color: transparent;
}
* {
  transition: none !important;
  animation: none !important;
}
/* BUG-3886：四类高亮的线由窄条层画成「下划线」笔触（:root 的 --fushi-mark-<种类>-* 变量，墨水屏
   一律 underline + 正文色），不用 text-decoration。查词 / 当前句 / 搜索的 ::highlight、ruby 分流
   class、wrapper 在普通规则里本来就只是「透明底 + 继承字色」，这里不给它们加下划线：Blink 把任何
   生效的 CSS Highlight 覆盖的文字裁进文字片段盒重画（BUG-3776，字形墨迹被切），窄条层的注册表钩子
   还把带着重号的文字剔出引擎绘制件——下划线到着重号处就断开；ruby 基字所在的行也会整段丢线。
   保持空操作后钩子整份不交给引擎，线逐文本节点量出来、跨注音并成一条，画在字框的块末端外侧
   （竖排在列左、横排在行下）。底色窄条在墨水屏上一律不画。 */
fushi-hl-lane {
  display: none !important;
}
ruby.fushi-selection-ruby-active,
.fushi-dict-highlight,
ruby.fushi-sentence-audio-ruby-active,
.fushi-sentence-audio-cue.fushi-sentence-audio-active {
  background-color: transparent !important;
  background-image: none !important;
  color: inherit !important;
}
/* 基字 wrapper 在查词 ruby 里（BUG-2806）：不另画装饰。 */
ruby.fushi-selection-ruby-active .fushi-sentence-audio-cue.fushi-sentence-audio-active {
  text-decoration-line: none !important;
  box-shadow: none !important;
}
::highlight(fushi-hl-yellow), .fushi-hl-yellow, ruby.fushi-hl-yellow-ruby-active,
::highlight(fushi-hl-green), .fushi-hl-green, ruby.fushi-hl-green-ruby-active,
::highlight(fushi-hl-blue), .fushi-hl-blue, ruby.fushi-hl-blue-ruby-active,
::highlight(fushi-hl-pink), .fushi-hl-pink, ruby.fushi-hl-pink-ruby-active,
::highlight(fushi-hl-purple), .fushi-hl-purple, ruby.fushi-hl-purple-ruby-active {
  background-color: transparent;
}

.fushi-hl, .fushi-hl-yellow, .fushi-hl-green, .fushi-hl-blue, .fushi-hl-pink, .fushi-hl-purple,
ruby.fushi-hl-yellow-ruby-active, ruby.fushi-hl-green-ruby-active, ruby.fushi-hl-blue-ruby-active,
ruby.fushi-hl-pink-ruby-active, ruby.fushi-hl-purple-ruby-active {
  background-image: none !important;
}
a {
  color: $fg !important;
}
''';
  }

  static String _paginatedLayoutCss(
    _LayoutCssArgs a, {
    required String columnGapCss,
    required String columnWidthCss,
    required String columnsCss,
    required String contentClipCss,
    required String clipTopCss,
    required String clipBottomCss,
    required String clipLeftCss,
    required String clipRightCss,
  }) {
    final ReaderSettings settings = a.settings;
    final _ThemeColors colors = a.colors;
    final String resolvedFontFamily = a.resolvedFontFamily;
    final String fontWeightCss = a.fontWeightCss;
    final String fontVariationCss = a.fontVariationCss;
    final String textSpacingCss = a.textSpacingCss;
    final String paddingCss = a.paddingCss;
    final String gridCss = a.gridCss;
    final String textIndentCss = a.textIndentCss;
    final String vertKerningCss = a.vertKerningCss;
    final String verticalFeaturesCss = a.verticalFeaturesCss;
    final String textOrientCss = a.textOrientCss;
    final String marginTopCss = a.marginTopCss;
    final String marginBottomCss = a.marginBottomCss;
    final String marginLeftCss = a.marginLeftCss;
    final String marginRightCss = a.marginRightCss;
    return '''
html, body {
  overflow: hidden !important;
  height: var(--page-height, 100vh) !important;
  width: var(--page-width, 100vw) !important;
  margin: 0 !important;
  padding: 0 !important;
  background: ${colors.backgroundColor} !important;
  color: ${colors.textColor} !important;
  writing-mode: ${settings.writingMode} !important;
  /* TODO-114: 分页模式翻页本是瞬时跳页（fushiReader.assignPagePosition 直接赋值
     scrollTop/scrollLeft）。但触摸拖动会让 WebView 把手势当原生 pan，让页面跟手
     位移再被 snap 回弹 —— 那段跟手 + 回弹就是用户看到的「滑动翻页动画」。禁用
     touch-action 后触摸不再被翻译成原生滚动，翻页只由 onSwipe 检测后瞬时跳页，
     动画消失；touch-action 只影响 pan/zoom 手势，不影响长按文本选择。 */
  touch-action: none !important;
}
body {
  font-family: $resolvedFontFamily !important;
  font-size: ${settings.fontSize}px !important;
  $fontWeightCss
  $fontVariationCss
  -webkit-text-size-adjust: none !important;
  /* 高亮窄条层（fushi-hl-lanes）的包含块与层叠上下文：层随正文滚动 / 翻页，z-index:-1 落在
     body 背景之上、正文之下。body 尺寸 / 几何不变（VN 下 body 即视口，舞台位置不变）。 */
  position: relative !important;
  isolation: isolate !important;
  overflow-wrap: anywhere !important;
  $textSpacingCss
  box-sizing: border-box !important;
  /* TODO-792 根因修复：多列容器(body)高度必须用纯视口高 V(--reader-viewport-height)，不是
     含 +bottomOverlap 的 --page-height(V+O)。html 仍 V+O(滚动/图片虚高用)，但 body 作为
     multicol 容器若是 V+O，其 content-box inline 高 = (V+O)−padding 比 column-width 基准
     (纯 V−padding = verticalColumnWidthCss) 大一个 O → 浏览器把单列 used 高从 793 拉伸到
     815、相邻列顶差 = 真实列周期 837 > 名义 pageStep 815 → ① 页间翻页累积漂移 ② 页内 column-fill
     在溢出列上沿 inline(竖直)轴逐列下移 = 整体往下/斜的平行四边形。容器高对齐纯 V 后列不再拉伸、
     used 高回 793、realPitch 回 815 = 名义 pageStep，两症同消(故同时 revert getScrollContext 的
     pageStep+=O)。图片用独立 --fushi-image-max-height(跟 body content-box 走)不受影响、不切图。 */
  height: var(--reader-viewport-height, 100vh) !important;
  column-width: $columnWidthCss !important;
  column-gap: $columnGapCss !important;
  /* TODO-1285（每页列数分页·相邻页泄露根因修复其一）：分页多列(pageColumns≥2)是
     固定高度 + 横/竖溢出的 multicol。CSS 默认 column-fill:balance 让引擎在末
     fragmentainer把内容均摊成等高短列；Blink 在受限高度下退化成 auto(实测
     balance==auto)故本机无差，但按规范其它引擎/旧 WebView 可对每个 fragment
     都做均摊 → 列高不齐、列不落在 pageStep 网格 → 翻页时相邻页的列露进本页。
     分页 multicol 必须显式 column-fill:auto(与 ttu 上游、本仓 horizontal_pitch
     harness 一致)：逐列填满再溢出、列周期恒 == pageStep。单列(pageColumns≤1)同样
     受用(1 列无可均摊，零行为变化)。 */
  column-fill: auto !important;
  padding: $paddingCss !important;
  padding-top: calc($marginTopCss + var(--chrome-top-inset, 0px)) !important;
  padding-right: calc($marginRightCss + var(--chrome-right-inset, 0px)) !important;
  padding-bottom: calc($marginBottomCss + var(--chrome-bottom-inset, 0px)) !important;
  padding-left: calc($marginLeftCss + var(--chrome-left-inset, 0px)) !important;
  /* TODO-810 + TODO-792：clip-path 区分翻页轴与交叉轴——翻页轴裁掉相邻列并留安全字形
     余量（行尾悬挂标点让出列间距，另一端留对称小额余量且永不侵入 --chrome-*-inset）；交叉轴
     无相邻列，仅在硬件 --chrome-*-inset 处硬裁，完整释放用户页边距给注音/着重号/上下伸字形。 */
  clip-path: $contentClipCss !important;
  $gridCss
  $textOrientCss
  $textIndentCss
  $vertKerningCss
  $verticalFeaturesCss
  $columnsCss
}
/* TODO-1285（相邻页/列泄露兜底）：在未被 body clip-path 裁剪的 html::before 上画与
   contentClipCss 四边完全一致的背景色遮罩条（翻页轴遮相邻列、交叉轴仅遮 --chrome-*-inset），
   引擎无关兜底且不刀切交叉轴注音/着重号。 */
html::before {
  content: "" !important;
  position: fixed !important;
  top: 0 !important; right: 0 !important; bottom: 0 !important; left: 0 !important;
  box-sizing: border-box !important;
  pointer-events: none !important;
  z-index: 2147483000 !important;
  border-style: solid !important;
  border-color: ${colors.backgroundColor} !important;
  border-top-width: $clipTopCss !important;
  border-right-width: $clipRightCss !important;
  border-bottom-width: $clipBottomCss !important;
  border-left-width: $clipLeftCss !important;
}''';
  }

  /// 翻页模式的断页规则（拍板 kk19EbWI7h）：段落按行填满一页、余下的接到下一页，段首 /
  /// 段尾各至少留 [paginatedMinLines] 行（不足就整块挪走，只差一行时页底最多空两行）；
  /// h1–h6 不拆开，也不单独留在页底（后一条 WebKit 的多列不认 `break-after: avoid`，照旧）。插图是独占一页的块（[paginatedIllustrationPageCss]），
  /// 行内小图与注音行是不可再分的行框，本来就不会被切开。
  ///
  /// 选择器都包在零权重的 `:where()` 里：用户在「书籍 CSS」里写的规则与书自带的样式同处
  /// 一份样式表、排在本样式之前，零权重才能让 `p { break-inside: avoid }`、
  /// `p { widows: 4 }` 这类普通声明直接盖过默认值。关掉「优先书籍样式」
  /// （[prioritizeBookStyles] = false）时补 `!important`，与其它让位给书的声明同一口径。
  /// 已知的引擎口径：Blink 先保段首（orphans）再保段尾（widows），短到两头凑不齐的段落
  /// （正好三行、页底只剩两行）按 2 + 1 拆，不整段挪走；四行及以上两头都满足。CSS 选不出
  /// 「正好三行的段落」，用脚本量行数再打标要让每次排版多跑一遍整章布局，不做。
  /// 不认识 `:where()` 的旧 WebView 丢掉整条规则，落到浏览器默认值——同样是段落可跨页、
  /// 各留 2 行，只是标题不受保护。
  static String paginatedFlowCss({required bool prioritizeBookStyles}) {
    final String priority = prioritizeBookStyles ? '' : ' !important';
    final String paragraph = prioritizeBookStyles
        ? ''
        : '''
:where(p) {
  break-inside: auto$priority;
}
''';
    return '''
/* 段落可跨页，见 ReaderContentStyles.paginatedFlowCss。 */
$paragraph:where(body) {
  orphans: $paginatedMinLines$priority;
  widows: $paginatedMinLines$priority;
}
:where(h1, h2, h3, h4, h5, h6) {
  break-inside: avoid$priority;
  break-after: avoid$priority;
}''';
  }

  /// 段落跨页时每一页至少留下的行数。
  static const int paginatedMinLines = 2;

  /// 翻页模式的「插图页」：块级插图（`.block-img-wrapper`，由引擎 `R.initImages` 按同一条
  /// 判据归类——与 VN 的「独立插图独占一屏」是同一批节点）独占一页，并在页内两轴居中。
  ///
  /// 根因（反馈 9XCCWWj6qw / BUG-6035）：插图原本只是 multicol 流里的普通块，块向尺寸 = 图片
  /// 自身尺寸——竖排（vertical-rl）的块轴是水平向右往左，`margin: auto` 不在块轴上居中，于是封面
  /// 贴在页的右缘、左边空出一大片；装得下时下一张插图就并排挤进同一页（卷首彩页 + 目录图同页），
  /// 往左翻一页目录图就和前一张一起被翻过去。横排双页时宽插图同样贴在栏顶。
  ///
  /// 修法：插图块前后强制分页（`break-before/after: column`，章首的强制分页按规范不产生空页），
  /// 块向尺寸撑满一页（`--fushi-page-block-size`，分页 shell 的 `_resetImageMaxVars` 从与图片
  /// 上限同一个 `_imageMaxBox` 算出：竖排 = content-box 宽 / 对开 = 一页的 column-height，横排 =
  /// content-box 高），wrapper 本身是 flex 居中盒，图片随之落在页中央。插图外层的 `<p>` /
  /// `<div>` 在插图一侧的块向外边距 / 内边距 / 边框与空 `<br>` 由引擎
  /// `R.markIllustrationPageHosts` 标记、这里清零 / 隐藏（强制分页后的外边距按规范保留，
  /// 不清就把撑满一页的插图挤出本页、多出空白页）。只在翻页模式发：连续滚动
  /// 没有「页」，VN 自己把独立插图排成一屏（`_vnLayoutCss`）。
  static const String paginatedIllustrationPageCss = '''
/* 插图页（BUG-6035）：块级插图独占一页、页内居中，见 ReaderContentStyles.paginatedIllustrationPageCss。 */
.block-img-wrapper {
  break-before: column !important;
  break-after: column !important;
  -webkit-column-break-before: always !important;
  -webkit-column-break-after: always !important;
  block-size: var(--fushi-page-block-size, auto) !important;
  box-sizing: border-box !important;
  margin-block: 0 !important;
}
/* 插图所在祖先（R.markIllustrationPageHosts 标记）在插图一侧的块向偏移清零、空 <br> 隐藏：
   否则强制分页后保留的段距 / 注音预留内边距把撑满一页的插图挤出本页，多出空白页。 */
.fushi-illust-page-host-start {
  margin-block-start: 0 !important;
  padding-block-start: 0 !important;
  border-block-start-width: 0 !important;
}
.fushi-illust-page-host-end {
  margin-block-end: 0 !important;
  padding-block-end: 0 !important;
  border-block-end-width: 0 !important;
}
.fushi-illust-page-host-end::after {
  margin-block-end: 0 !important;
}
.fushi-illust-page-filler {
  display: none !important;
}''';

  /// TODO-909: VN (Visual-Novel) stage layout. The chapter is detached by the
  /// VN JS and one Block/sentence screen is rendered onto `fushi-vn-stage` >
  /// `fushi-vn-screen` > `fushi-vn-content`. The stage fills the viewport; the
  /// screen reserves the reader chrome insets (top/bottom) and centres its
  /// content. No multicol columns — text flows naturally within one screen, so
  /// this does NOT reuse the paginated column geometry.
  static String _vnLayoutCss(_LayoutCssArgs a) {
    final ReaderSettings settings = a.settings;
    final bool isVertical = a.isVertical;
    final _ThemeColors colors = a.colors;
    final String resolvedFontFamily = a.resolvedFontFamily;
    final String fontWeightCss = a.fontWeightCss;
    final String fontVariationCss = a.fontVariationCss;
    final String textSpacingCss = a.textSpacingCss;
    final String paddingCss = a.paddingCss;
    final String gridCss = a.gridCss;
    final String textIndentCss = a.textIndentCss;
    final String vertKerningCss = a.vertKerningCss;
    final String verticalFeaturesCss = a.verticalFeaturesCss;
    final String textOrientCss = a.textOrientCss;
    final String marginTopCss = a.marginTopCss;
    final String marginBottomCss = a.marginBottomCss;
    // TODO-958：VN 居中需区分主轴。flex 容器 `.fushi-vn-screen` 的物理主轴恒为水平
    // （flex-direction:row），但「沿主轴居中」的语义在两种写排下不同：竖排
    // vertical-rl 文字列沿水平主轴展开，水平居中即左右居中；横排文字行沿垂直交叉轴
    // 堆叠，主轴是水平的单行宽度。两轴都给 content 上界由 flex 居中即可对齐；此处用
    // isVertical 标注主/交叉轴，便于后续真机微调而不回退到硬编码 width:100%。
    final String vnAxisComment = isVertical
        ? '/* VN axis: vertical-rl — main axis = horizontal (left/right centering) */'
        : '/* VN axis: horizontal-tb — main axis = horizontal single-line width */';
    return '''
html, body {
  margin: 0 !important;
  padding: 0 !important;
  background: ${colors.backgroundColor} !important;
  color: ${colors.textColor} !important;
  writing-mode: ${settings.writingMode} !important;
  width: 100vw !important;
  height: 100vh !important;
  overflow: hidden !important;
}
body {
  font-family: $resolvedFontFamily !important;
  font-size: ${settings.fontSize}px !important;
  $fontWeightCss
  $fontVariationCss
  -webkit-text-size-adjust: none !important;
  /* 高亮窄条层（fushi-hl-lanes）的包含块与层叠上下文：层随正文滚动 / 翻页，z-index:-1 落在
     body 背景之上、正文之下。body 尺寸 / 几何不变（VN 下 body 即视口，舞台位置不变）。 */
  position: relative !important;
  isolation: isolate !important;
  overflow-wrap: anywhere !important;
  box-sizing: border-box !important;
  $textSpacingCss
  $gridCss
  $textOrientCss
  $textIndentCss
  $vertKerningCss
  $verticalFeaturesCss
}
.fushi-vn-stage {
  /* BUG-2638: absolute, NOT fixed. macOS WebKit composites a fixed stage as
     its own layer, and when a vertical-rl screen swap changes the content
     box size it only invalidates the OLD content rect — the new screen's
     columns outside it stay unpainted (glyphs sliced) until some unrelated
     repaint. The VN document never scrolls (html/body are 100vw x 100vh with
     overflow hidden and the chapter lives in a detached sourceRoot), so the
     initial containing block is the viewport and the geometry is identical. */
  position: absolute !important;
  inset: 0 !important;
  box-sizing: border-box !important;
  /* Reserve the reader chrome (top/bottom bars) + the user's vertical margins
     so the screen never sits under the notch or the bottom chrome; left/right
     are the hardware safe area (landscape notch / side navigation bar). */
  padding-top: calc($marginTopCss + var(--chrome-top-inset, 0px)) !important;
  padding-right: var(--chrome-right-inset, 0px) !important;
  padding-bottom: calc($marginBottomCss + var(--chrome-bottom-inset, 0px)) !important;
  padding-left: var(--chrome-left-inset, 0px) !important;
}
.fushi-vn-screen {
  box-sizing: border-box !important;
  width: 100% !important;
  height: 100% !important;
  padding: $paddingCss !important;
  display: flex !important;
  align-items: center !important;
  justify-content: center !important;
  overflow: hidden !important;
}
/* Non-splittable blocks (standalone media / table / figure) that still
   exceed the screen's inner box get safe contained scrolling instead of hard
   truncation. */
.fushi-vn-screen.fushi-vn-scrollable {
  overflow: auto !important;
  align-items: flex-start !important;
  justify-content: flex-start !important;
  align-items: safe center !important;
  justify-content: safe center !important;
}
.fushi-vn-content {
  $vnAxisComment
  /* TODO-958：内容沿两轴**有上界但不强制占满**，再交给 `.fushi-vn-screen` 的
     flex 居中（align-items + justify-content 都是 center）把单句台词放到屏幕正
     中。旧代码硬写 `width: 100%`（物理宽度）：竖排 vertical-rl 下文字列从右边缘
     向左排却占满全宽 → 主轴被填满 → justify-content:center 失效 → 台词贴最右。
     改成 `max-*: 100%` 后内容少时沿主轴收缩由 flex 居中；内容多时撑到交叉轴上界
     后向主轴溢出，仍被 fitScreensToViewport 的 scrollWidth/Height ≤ client 判据
     正确捕获并拆屏（盒尺寸测量语义不变）。 */
  max-width: 100% !important;
  max-height: 100% !important;
}
/* BUG-2905: no hanging punctuation in VN. The body's `hanging-punctuation:
   allow-end` (WebKit only) hangs a line-final 、。 past the inline-end edge,
   but the VN screen clips at that edge (overflow hidden, no inline-end slack)
   and fitScreensToViewport rightly measures the hung glyph as overflow — so
   a paragraph that fits gets cut right before its 、 onto a second screen.
   With hanging off WebKit pushes the preceding char down like Blink does. */
.fushi-vn-content, .fushi-vn-content * {
  hanging-punctuation: none !important;
}
/* The reveal (M1) hides not-yet-typed text. BUG-3778: engines with CSS
   Highlight paint the unrevealed Range transparent so the DOM (and Blink's
   ruby line boxes) never change mid-reveal; old WebViews fall back to the
   trailing visibility:hidden span. */
::highlight(fushi-vn-unrevealed) {
  color: transparent;
  -webkit-text-fill-color: transparent;
  -webkit-text-stroke-color: transparent;
  text-decoration-color: transparent;
  text-shadow: none;
  background-color: transparent;
}
[data-fushi-visual-novel-unrevealed] {
  visibility: hidden !important;
}
''';
  }

  static String _continuousLayoutCss(_LayoutCssArgs a) {
    // 公共参数解构自 _LayoutCssArgs（局部名 / 值与旧命名参数一致）；下方 CSS 原始串一字未改。
    final ReaderSettings settings = a.settings;
    final bool isVertical = a.isVertical;
    final _ThemeColors colors = a.colors;
    final String resolvedFontFamily = a.resolvedFontFamily;
    final String fontWeightCss = a.fontWeightCss;
    final String fontVariationCss = a.fontVariationCss;
    final String textSpacingCss = a.textSpacingCss;
    final String paddingCss = a.paddingCss;
    final String gridCss = a.gridCss;
    final String textIndentCss = a.textIndentCss;
    final String vertKerningCss = a.vertKerningCss;
    final String verticalFeaturesCss = a.verticalFeaturesCss;
    final String textOrientCss = a.textOrientCss;
    final String marginTopCss = a.marginTopCss;
    final String marginBottomCss = a.marginBottomCss;
    final String marginLeftCss = a.marginLeftCss;
    final String marginRightCss = a.marginRightCss;
    final bool hangingPunctuation = !settings.enableTextJustification;
    final String continuousClipBottomCss = (isVertical && hangingPunctuation)
        ? 'max(0px, calc(var(--chrome-bottom-inset, 0px) - max(0px, ${ReaderLayoutDefaults.columnGapPx}px - $marginBottomCss)))'
        : 'var(--chrome-bottom-inset, 0px)';
    // TODO-788：连续模式无 multicol 翻页周期，padding-bottom 只用 marginBottom + chrome-bottom-inset，
    // 不再像分页模式 (_paginatedLayoutCss :507) 那样塞一份独立的 fontSize px 预留项——分页那份 F
    // 是承载几何项（镜像 verticalColumnWidthCss/JS contentBox 维持 pageStep==realPitch 不变式）必须保留，
    // 连续模式那份 F 与几何无关，去掉后「下边距」真正控制底栏上方空白（末行下方仍由 inset 给底栏预留）。
    final String hiddenOverflowAxis = isVertical ? 'overflow-y' : 'overflow-x';
    // TODO-718（真机铁证·2026-06-25）：连续模式隐藏溢出轴 **只放在 html，不放 body**（横竖排
    // 都如此）。给 body 加 overflow:hidden 会触发 CSS「一轴非 visible 则另一可见轴算成 auto」规则，
    // 使 body 另一轴变 auto → **body 自己成为滚动容器**，scrollingElement/root 与真实滚动器错位：
    //  - 横排：window.scrollBy({top}) 滚的是 body、window.scrollY 成幽灵值（真机 winY=667 而
    //    scrollingElement.scrollTop=0）→ 滚轮 moved 判据(读 root.scrollTop)恒 false 误跳章、进度卡 0.34%。
    //  - 竖排：阅读/滚轮用 window.scrollBy({left}) 能滚，但**恢复** scrollToCharOffset 写 root.scrollLeft
    //    （root=scrollingElement=body）是幽灵 → 恢复后视口不动留在章首（真机 718-drift：存 0.0228、
    //    onLoadStop 0.0228 全对，但 actual 在 t+400 塌成 0.0000）。
    // 只放 html 时 html/window/scrollingElement 三者统一为唯一滚动器，阅读与恢复用同一个元素，
    // window.scrollBy / root.scroll* / window.scroll* 全部一致生效。
    final String overflowRule =
        'html {\n  $hiddenOverflowAxis: hidden !important;\n}';
    // BUG-3482：交叉轴（竖排的上下 / 横排的左右）必须顶死。上面 html 的 hidden 只锁住
    // 了「滚动条」，锁不住 iOS 的手指：WKWebView 的 UIScrollView 内容尺寸取文档的可滚
    // 动溢出，只要正文里有东西沿交叉轴越出视口（有声书句高亮窄条、注音、书自带的块
    // 等，body 的后代），WebKit 就照样让手指把整页沿交叉轴拖开几像素（关了回弹也只是
    // 不弹回、停在被拖到的位置），程序化的 scrollBy / scrollIntoView 也能把它推开。
    //  ① body 沿交叉轴 `clip`：后代的越界部分不再计入文档的可滚动溢出，交叉轴可滚
    //     范围归零（程序化滚动也无处可去）。用 clip 不用 hidden——hidden 会让 body 另一
    //     轴变 auto、body 自己成滚动容器，正是上面 TODO-718 要避开的；clip 不建滚动容器，
    //     主轴照旧由 html 滚。body 交叉轴尺寸就是视口（竖排 height = 可视高、横排
    //     width = 100vw），被裁掉的只有本来就在视口外的部分。
    //  ② `touch-action: pan-x pan-y`：两轴平移都放行，只关掉缩放手势。**不能**只放主轴
    //     （反馈 R7k887yaJI）：Chromium `TouchActionFilter::ShouldSuppressScrolling` 在
    //     GestureScrollBegin 的起手位移偏交叉轴（|交叉| > |主轴|）且 touch-action 不含该轴
    //     时，把**整段手势**的滚动全部丢弃——拇指弧线斜着滑超过 45° 正文一动不动（真
    //     Chromium 探针 tool/reader_pitch_headless/continuous_diagonal_pan_probe.mjs：
    //     `pan-y` 下 50° 斜滑 scrollTop 0、`pan-x pan-y` 下 215）。交叉轴照样顶得住：BUG-3482
    //     真 WebKit 实测「只加 body clip」手指就拖不动交叉轴，Chromium 本来就尊重根元素的
    //     hidden。起手偏交叉轴超过 ~52° 时 Chromium 仍按交叉轴锁存不滚，那一段由连续 shell
    //     的触摸控制器按主轴分量补位（ReaderPaginationScripts.continuousPanAssistShouldEngage）。
    // 分页 / VN 是 html、body 两轴都 hidden（body 自己就裁掉后代越界，分页另有
    // `touch-action: none`），不经这里。
    final String crossAxisLockRule =
        '''
html, body {
  touch-action: pan-x pan-y !important;
}
body {
  $hiddenOverflowAxis: clip !important;
}''';
    final String viewportConstraintCss = isVertical
        ? 'height: var(--fushi-continuous-height, 100vh) !important;'
        : '''
width: 100vw !important;
  min-height: 100vh !important;''';
    // BUG-2015：连续阅读的章末保留一段沿书写轴的空白，让最后几行能先滚进视口
    // 舒适区，触摸板惯性也有距离可消耗；真正边界落在留白之后。用 ::after 而不是
    // body padding，避免改写用户边距与 restoreToChapterEnd 对最后真实元素的定位。
    final String chapterTailReserve = isVertical ? '36vw' : '36vh';

    return '''
$overflowRule
$crossAxisLockRule
html, body {
  margin: 0 !important;
  padding: 0 !important;
  background: ${colors.backgroundColor} !important;
  color: ${colors.textColor} !important;
  writing-mode: ${settings.writingMode} !important;
}
body {
  font-family: $resolvedFontFamily !important;
  font-size: ${settings.fontSize}px !important;
  $fontWeightCss
  $fontVariationCss
  -webkit-text-size-adjust: none !important;
  /* 高亮窄条层（fushi-hl-lanes）的包含块与层叠上下文：层随正文滚动 / 翻页，z-index:-1 落在
     body 背景之上、正文之下。body 尺寸 / 几何不变（VN 下 body 即视口，舞台位置不变）。 */
  position: relative !important;
  isolation: isolate !important;
  overflow-wrap: anywhere !important;
  $textSpacingCss
  box-sizing: border-box !important;
  $viewportConstraintCss
  padding: $paddingCss !important;
  padding-top: calc($marginTopCss + var(--chrome-top-inset, 0px)) !important;
  padding-right: calc($marginRightCss + var(--chrome-right-inset, 0px)) !important;
  padding-bottom: calc($marginBottomCss + var(--chrome-bottom-inset, 0px)) !important;
  padding-left: calc($marginLeftCss + var(--chrome-left-inset, 0px)) !important;
  /* TODO-810：连续模式在硬件安全区 / chrome inset 带硬裁防滚入 notch 与左右刘海；
     竖排开悬挂标点时下边在 marginBottom 不足列间距时释放安全行尾余量。 */
  clip-path: inset(var(--chrome-top-inset, 0px) var(--chrome-right-inset, 0px) $continuousClipBottomCss var(--chrome-left-inset, 0px)) !important;
  $gridCss
  $textOrientCss
  $textIndentCss
  $vertKerningCss
  $verticalFeaturesCss
}
body::after {
  content: '' !important;
  display: block !important;
  block-size: $chapterTailReserve !important;
  inline-size: 100% !important;
  pointer-events: none !important;
}''';
  }

  static String _furiganaCss(String mode) {
    // TODO-1308: when furigana is SHOWN, force `display: ruby-text !important` so
    // a book stylesheet that sets `rt { display: inline-block/inline/block }`
    // cannot pull the annotation out of its ruby box and collapse it into the
    // base column in vertical writing (see the ruby rule in the main CSS). rt
    // display is owned here (not globally) so the `hide` branch's display:none
    // still wins for hidden furigana. The shown modes also own <rtc> (see
    // _rtcAnnotationCss); `hide` hides rtc together with rt so a hidden
    // annotation container cannot keep reserving lane space.
    // 四态（值域见 ReaderSettings.furiganaMode）：前三态 off / toggle / hidden
    // 对齐 Hoshi Reader iOS `FuriganaMode`，`dimmed` 是 2026-09-12 用户追加的
    // 「显示但淡」。`toggle` 的隐藏纯由 CSS 承担，不再靠装载时 JS 给 ruby 打
    // class：正文动态换章 / 设置热更新都只重发 CSS，JS 标记会漏掉新内容或在热
    // 切换后残留。揭示 = 点击那个 ruby 加 `furigana-revealed`
    // （fushiSelection.selectText 入口，命中隐藏注音的 ruby 只揭示、不查词）；
    // `body.show-all-rt` 是 readerToggleFurigana 快捷键（手柄 R3）的整页揭示。
    //
    // `dimmed` 的淡显只用 `opacity`，**不改 color**：注音色如果写死成某个灰，在
    // 深浅主题 / 自定义正文色之间总有一边对比失衡（浅底上的浅灰几乎不可读、深底
    // 上的深灰直接消失）；opacity 是对当前正文色的相对衰减，两边都成立，也不和
    // 主题色变量、有声书高亮的背景填充打架。同一颗 `readerToggleFurigana` 快捷键
    // 在 `dimmed` 下的语义是「临时恢复全亮」——`body.show-all-rt` 把 opacity 拉回
    // 1，与 `toggle` 下「整页揭示」同构（都是一次性看清全页注音）。
    switch (mode) {
      case 'hidden':
        return 'rt, rtc { display: none !important; }';
      case 'toggle':
        return '''
rt { display: ruby-text !important; font-size: 0.45em; }
$_rtcAnnotationCss
ruby:not(.furigana-revealed) > rt,
ruby:not(.furigana-revealed) > rtc,
ruby:not(.furigana-revealed) > rp {
  visibility: hidden !important;
}
ruby:not(.furigana-revealed):has(rt) {
  text-decoration-line: underline !important;
  text-decoration-style: dotted !important;
  text-decoration-color: rgba(160, 160, 160, 0.8) !important;
  text-underline-offset: 0.05em !important;
}
body.show-all-rt ruby > rt,
body.show-all-rt ruby > rtc {
  visibility: visible !important;
}''';
      case 'dimmed':
        return '''
rt { display: ruby-text !important; font-size: 0.45em; }
$_rtcAnnotationCss
ruby > rt,
ruby > rtc {
  opacity: 0.45 !important;
}
body.show-all-rt ruby > rt,
body.show-all-rt ruby > rtc {
  opacity: 1 !important;
}''';
      default:
        return '''
rt { display: ruby-text !important; font-size: 0.45em; }
$_rtcAnnotationCss''';
    }
  }

  /// TODO-1308 (user re-report): Blink has no <rtc> support (`display:
  /// ruby-text-container` unsupported; the element defaults to inline), so a
  /// shown <rtc> is remapped to ONE annotation level (`display: ruby-text`)
  /// and its <rt> children are neutralized back to plain inline runs.
  /// Without this, the bare `rt { display: ruby-text !important }` rule wraps
  /// each rtc-nested <rt> in an anonymous ruby at its flow position, dropping
  /// the annotation into the base column as its own character slot (the
  /// 貫(かん)禄(ろく) screenshot: かん inline between 貫/禄, ろく below the
  /// word). `rtc > rt` is MORE specific than the bare `rt` rule, so it must
  /// only be emitted in shown modes — in `hidden` it would defeat
  /// `rt { display: none !important }` and un-hide rtc furigana.
  static const String _rtcAnnotationCss = '''
rtc {
  display: ruby-text !important;
  font-size: 0.45em;
}
rtc > rt {
  display: inline !important;
  font-size: 1em;
}''';

  static _ThemeColors _themeColors(
    String theme, {
    String? customBg,
    String? customFg,
  }) {
    switch (theme) {
      case 'ecru-theme':
        return const _ThemeColors(
          textColor: 'rgba(0, 0, 0, 0.87)',
          backgroundColor: '#f7f6eb',
          selectionColor: 'rgba(194, 178, 128, 0.35)',
          sentenceAudioHighlightColor: 'rgba(168, 198, 140, 0.40)',
          linkColor: '#7a6232',
        );
      case 'water-theme':
        return const _ThemeColors(
          textColor: 'rgba(0, 0, 0, 0.87)',
          backgroundColor: '#dfecf4',
          selectionColor: 'rgba(200, 170, 110, 0.35)',
          sentenceAudioHighlightColor: 'rgba(100, 180, 220, 0.40)',
          linkColor: '#3a5fad',
        );
      case 'eyecare-theme':
        // 护眼：豆沙绿正文底 (#c7edcc) + 深灰字，柔和低蓝光。角色色须与
        // chrome.part.dart `_themeMap['eyecare-theme']` 逐一相等（BUG-396）。
        return const _ThemeColors(
          textColor: 'rgba(0, 0, 0, 0.87)',
          backgroundColor: '#c7edcc',
          selectionColor: 'rgba(136, 181, 131, 0.35)',
          sentenceAudioHighlightColor: 'rgba(160, 200, 120, 0.40)',
          linkColor: '#4c7a3e',
        );
      case 'gray-theme':
        return const _ThemeColors(
          textColor: 'rgba(255, 255, 255, 0.87)',
          backgroundColor: '#23272a',
          selectionColor: 'rgba(190, 155, 100, 0.35)',
          sentenceAudioHighlightColor: 'rgba(80, 150, 200, 0.35)',
          linkColor: '#6fa8dc',
          colorScheme: 'dark',
        );
      case 'dark-theme':
        return const _ThemeColors(
          textColor: 'rgba(255, 255, 255, 0.6)',
          backgroundColor: '#121212',
          selectionColor: 'rgba(180, 145, 90, 0.35)',
          sentenceAudioHighlightColor: 'rgba(70, 130, 180, 0.35)',
          linkColor: '#7aacdf',
          colorScheme: 'dark',
        );
      case 'black-theme':
        return const _ThemeColors(
          textColor: 'rgba(255, 255, 255, 0.87)',
          backgroundColor: '#000',
          selectionColor: 'rgba(170, 135, 80, 0.40)',
          sentenceAudioHighlightColor: 'rgba(60, 120, 170, 0.40)',
          linkColor: '#5b9bd5',
          colorScheme: 'dark',
        );
      case 'custom-theme':
        return _ThemeColors(
          textColor: customFg ?? 'rgba(0, 0, 0, 0.87)',
          backgroundColor: customBg ?? '#fff',
          colorScheme: isDarkBackground(customBg) ? 'dark' : 'light',
        );
      default:
        // system-theme（默认主题）/ light-theme / 未来未命中 preset 的 key（TODO-165
        // / BUG-224）：调用方按当前主题的真实 ColorScheme 派生出 customBg/customFg
        // 传进来时，正文 <body> 背景/字色必须吃这套色，而不是硬编码白底 #fff
        // （否则默认主题下「书籍正文背景没吃背景色」）。没传则回退到旧的浅色默认，
        // 保持 ReaderContentStyles.css(settings) 无主题信息时的向后兼容行为。
        if (customBg == null && customFg == null) {
          return const _ThemeColors();
        }
        return _ThemeColors(
          textColor: customFg ?? 'rgba(0, 0, 0, 0.87)',
          backgroundColor: customBg ?? '#fff',
          colorScheme: isDarkBackground(customBg) ? 'dark' : 'light',
        );
    }
  }

  /// 把半透明前景色 [fg] 按其 alpha 合成到不透明背景色 [bg] 上，返回等效的不透明
  /// `rgb(r, g, b)`。查词高亮用它：无重叠区与原半透明色叠在同一背景上像素一致，
  /// 重叠区则覆盖其下的音频高亮 → 单层、查词优先（BUG-125）。
  ///
  /// [fg] 已不透明、或任一颜色无法解析时原样返回 [fg]（回退到旧的半透明行为）。
  /// 解析支持 `#rgb`/`#rgba`/`#rrggbb`/`#rrggbbaa` 与 `rgb()`/`rgba()`；命名色不解析。
  static String composeOpaqueColor(String fg, String bg) {
    final _Rgba? f = _parseColor(fg);
    final _Rgba? b = _parseColor(bg);
    if (f == null || b == null || f.a >= 1.0) return fg;
    int blend(int fc, int bc) =>
        (f.a * fc + (1 - f.a) * bc).round().clamp(0, 255);
    return 'rgb(${blend(f.r, b.r)}, ${blend(f.g, b.g)}, ${blend(f.b, b.b)})';
  }

  /// 解析 `#hex` 或 `rgb()/rgba()` 到 [_Rgba]；解析不了返回 null。
  static _Rgba? _parseColor(String input) {
    final String s = input.trim().toLowerCase();
    if (s.startsWith('#')) {
      final String h = s.substring(1);
      int? hx(int start, int len) => int.tryParse(
        len == 1 ? '${h[start]}${h[start]}' : h.substring(start, start + 2),
        radix: 16,
      );
      if (h.length == 3 || h.length == 4) {
        final int? r = hx(0, 1), g = hx(1, 1), b = hx(2, 1);
        if (r == null || g == null || b == null) return null;
        final double a = h.length == 4 ? (hx(3, 1)! / 255.0) : 1.0;
        return _Rgba(r, g, b, a);
      }
      if (h.length == 6 || h.length == 8) {
        final int? r = hx(0, 2), g = hx(2, 2), b = hx(4, 2);
        if (r == null || g == null || b == null) return null;
        final double a = h.length == 8 ? (hx(6, 2)! / 255.0) : 1.0;
        return _Rgba(r, g, b, a);
      }
      return null;
    }
    final RegExpMatch? m = RegExp(r'^rgba?\(([^)]*)\)$').firstMatch(s);
    if (m == null) return null;
    final List<String> parts = m
        .group(1)!
        .split(',')
        .map((String e) => e.trim())
        .toList();
    if (parts.length < 3) return null;
    final int? r = int.tryParse(parts[0]);
    final int? g = int.tryParse(parts[1]);
    final int? b = int.tryParse(parts[2]);
    if (r == null || g == null || b == null) return null;
    final double a = parts.length >= 4
        ? (double.tryParse(parts[3]) ?? 1.0)
        : 1.0;
    return _Rgba(r, g, b, a);
  }

  /// Best-effort luminance check for a custom background so the native scrollbar
  /// picks the matching light/dark bucket. Only `#rgb` / `#rrggbb` are parsed;
  /// anything else (named colours, rgba()) falls back to 'light'.
  ///
  /// G14：这是阅读器背景「深/浅」判定的**单一真相**（Rec.601 luma，阈值 0.5）。
  /// 收藏高亮 JS（`HighlightBridge`）不再自带 Rec.709/0.4 公式，而是由 Dart 用
  /// 本函数算好 bool 经 bridge 注入（`window.__fushiHighlightBgDark`），保证
  /// 滚动条配色与高亮透明度对同一背景色的深浅判定永远一致。
  static bool isDarkBackground(String? background) {
    if (background == null) return false;
    final String hex = background.trim();
    if (!hex.startsWith('#')) return false;
    final String body = hex.substring(1);
    int? r;
    int? g;
    int? b;
    if (body.length == 3) {
      r = int.tryParse('${body[0]}${body[0]}', radix: 16);
      g = int.tryParse('${body[1]}${body[1]}', radix: 16);
      b = int.tryParse('${body[2]}${body[2]}', radix: 16);
    } else if (body.length == 6) {
      r = int.tryParse(body.substring(0, 2), radix: 16);
      g = int.tryParse(body.substring(2, 4), radix: 16);
      b = int.tryParse(body.substring(4, 6), radix: 16);
    }
    if (r == null || g == null || b == null) return false;
    // Rec. 601 relative luminance; < 0.5 of full range reads as dark.
    final double luminance = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
    return luminance < 0.5;
  }
}

/// 解析后的 RGBA 颜色分量（[r]/[g]/[b] 为 0-255 整数，[a] 为 0-1 浮点）。
class _Rgba {
  const _Rgba(this.r, this.g, this.b, this.a);
  final int r;
  final int g;
  final int b;
  final double a;
}

class _ThemeColors {
  const _ThemeColors({
    this.textColor = 'rgba(0, 0, 0, 0.87)',
    this.backgroundColor = '#fff',
    this.selectionColor = 'rgba(160, 160, 160, 0.40)',
    this.sentenceAudioHighlightColor = 'rgba(135, 206, 235, 0.40)',
    this.linkColor = '#426cf5',
    this.colorScheme = 'light',
  });

  final String textColor;
  final String backgroundColor;
  final String selectionColor;
  final String sentenceAudioHighlightColor;
  final String linkColor;

  /// UA color-scheme bucket ('light' | 'dark') the native (Fluent overlay)
  /// scrollbar follows. Derived from the background, not the OS.
  final String colorScheme;
}
