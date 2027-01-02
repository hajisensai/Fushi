import 'dart:convert' show jsonEncode;
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:fushi/src/media/manga/manga_bubble_focus_js.dart';
import 'package:fushi/src/media/manga/manga_bubble_zoom_js.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi_engine/ocr/manga_ocr_text_join.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart'
    show
        MangaFitQuality,
        kMangaEnhancedMaxPixels,
        kMangaEnhancedMaxUpscale,
        kMangaFitEnhancedQueryParam,
        kMangaFitQueryParam,
        kMangaFitTextBoxQueryParam,
        mangaTextBoxSignature,
        mangaTextBoxesOf;
import 'package:fushi/src/ocr/ocr_text_regions.dart';
import 'package:fushi_engine/media/manga/manga_ruby.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 把一页所有 mokuro block 渲染成绝对定位的透明 `<p class="ocr-box">` 层。
///
/// 关键不变式（依据 reader_selection_scripts.dart）：
/// - 每个 block 一个 `<p>`（findParagraph 认 p → 扫描 TreeWalker 根落框内，天然不跨框）。
/// - OCR 文本按字符区域拆成连续 span，DOM 顺序保持句子顺序且不插入 `\n`
///   （`\n` 是 scanDelimiter，会截断扫描）。
/// - 坐标取百分比（box / page.size），自适应缩放。
/// - 字号用容器查询单位 `cqi`（fontSize / img_width * 100），相对 `.manga-page`
///   容器的 inline-size（宽度）等比缩放，让透明文字铺满本页框、命中区域与可视框
///   一致。绝不用 `font-size:%`：% 相对父字号≈1.6px 会让透明文字塌缩到框角，导致
///   点击全部 miss（ERRATA H5）。spread 双页各自相对本页宽度，故用容器查询单位而
///   非 vh/vw（vh/vw 跨页共用视口会算错另一半页）。
///   用 `inline-size` 容器而非 `size`：`container-type:size` 建立两轴 size
///   containment，会让 img 驱动的页高塌成 0（容器尺寸不受后代影响）；
///   `inline-size` 只约束宽度轴，页高仍由 `<img height:auto>` 正常撑开。
/// - 竖排框 writing-mode:vertical-rl；文字 color:transparent；margin/padding 清零；
///   pointer-events:auto（仅底图 <img> 为 none）。
String mangaOcrBoxesHtml(MokuroImage page) {
  final double pageWidth = page.size.width <= 0 ? 1 : page.size.width;
  final double pageHeight = page.size.height <= 0 ? 1 : page.size.height;
  final List<MangaBlockSentence> sentenceAssignments =
      _mangaBlockSentenceAssignments(page);
  final StringBuffer buffer = StringBuffer();
  for (int blockIndex = 0; blockIndex < page.blocks.length; blockIndex++) {
    final MokuroBlock block = page.blocks[blockIndex];
    final MokuroRect r = block.rectangle;
    final double leftPct = (r.left / pageWidth) * 100;
    final double topPct = (r.top / pageHeight) * 100;
    final double widthPct = (r.width / pageWidth) * 100;
    final double heightPct = (r.height / pageHeight) * 100;
    // ERRATA H5：字号按页宽折算为容器查询 inline-size 单位（cqi），随 .manga-page
    // 容器宽度等比缩放，让透明文字铺满 OCR 框、命中区域与可视框一致。用 cqi 而非
    // cqh，因容器是 inline-size 类型（size 类型会塌缩 img 驱动的页高，见上方文档）。
    // ERRATA M1：mokuro 偶尔给 font_size==0（缺字段容错回退）→ font-size:0cqi 会把
    // 透明文字塌成 0 高、整框命中区域塌缩到原点，点框全 miss。给一个非零下限
    // （3cqi≈正常正文字号档），保证框始终可命中。
    final double rawCqi = (block.fontSize / pageWidth) * 100;
    final double fontCqi = rawCqi > 0 ? rawCqi : 3.0;
    final String writingMode = block.isVertical
        ? 'writing-mode:vertical-rl;'
        : '';
    final String orientation = block.isVertical ? 'vertical' : 'horizontal';
    final List<MangaOcrTextRegion> regions = mangaEffectiveTextRegions(block);
    final bool hasRegions = regions.isNotEmpty;
    final String frame = _mangaOrientedFrameStyle(
      block.rectangle,
      mangaBlockOrientedFrame(regions),
    );
    final String inner = hasRegions
        ? _mangaCharacterRegionsHtml(block: block, regions: regions)
        : mangaBlockTextLayout(block).lines
              .map((MangaBlockTextLine line) => _escapeHtml(line.text))
              .join('<br>');
    final int? sentenceOffset = sentenceAssignments[blockIndex].offset;
    final String sentenceOffsetAttr = sentenceOffset == null
        ? ''
        : 'data-manga-sentence-offset="$sentenceOffset" ';
    buffer.write(
      '<p class="ocr-box" '
      '${frame.isEmpty ? '' : 'data-ocr-frame="1" '}'
      'data-ocr-orientation="$orientation" '
      'data-manga-block="$blockIndex" '
      'data-manga-sentence="'
      '${_escapeAttr(sentenceAssignments[blockIndex].sentence)}" '
      'data-manga-sentence-group="'
      '${sentenceAssignments[blockIndex].group}" '
      '$sentenceOffsetAttr'
      'style="'
      'position:absolute;'
      'left:${_pct(leftPct)};'
      'top:${_pct(topPct)};'
      'width:${_pct(widthPct)};'
      'height:${_pct(heightPct)};'
      'font-size:${_num(fontCqi)}cqi;'
      '$writingMode'
      'color:transparent;'
      'margin:0;'
      'padding:0;'
      'pointer-events:${hasRegions ? 'none' : 'auto'};'
      '$frame'
      '">$inner</p>',
    );
  }
  return buffer.toString();
}

/// 斜排块（字格带旋转）的有向外框：页图像素，绕 [MokuroOrientedRect.center] 转
/// [MokuroOrientedRect.rotation]。全部字格都正立（或没有字格）时返回 null——块框
/// `block.rectangle` 本身就是正确的轴对齐框。
///
/// `.ocr-box` 按 `block.rectangle`（轴对齐外接框）定位，斜着的字被它框成又宽又高的
/// 正框；字格 `.ocr-char` 早已逐个 `rotate`（BUG-5308）。块级的朗读高亮 / 识别范围 /
/// 当前块描边要跟字一起斜，就得从字格拟合出整块的有向矩形：转角取各字格转角的
/// 面积加权圆周均值（按 4θ 取均值，避开 ±45° 处 (-π/4, π/4] 折叠的跳变），边长与
/// 中心取全部字格四角在该转角坐标系里的投影范围。
@visibleForTesting
MokuroOrientedRect? mangaBlockOrientedFrame(List<MangaOcrTextRegion> regions) {
  if (!regions.any((MangaOcrTextRegion r) => r.rotation != 0)) return null;
  double sumSin = 0;
  double sumCos = 0;
  for (final MangaOcrTextRegion region in regions) {
    final double weight = math.max(
      region.rectangle.width * region.rectangle.height,
      1e-6,
    );
    sumSin += weight * math.sin(4 * region.rotation);
    sumCos += weight * math.cos(4 * region.rotation);
  }
  final double rotation = math.atan2(sumSin, sumCos) / 4;
  if (rotation == 0) return null;
  final double c = math.cos(rotation);
  final double s = math.sin(rotation);
  double minU = double.infinity;
  double maxU = double.negativeInfinity;
  double minV = double.infinity;
  double maxV = double.negativeInfinity;
  for (final MangaOcrTextRegion region in regions) {
    final MokuroOrientedRect cell = MokuroOrientedRect(
      center: region.rectangle.center,
      width: region.rectangle.width,
      height: region.rectangle.height,
      rotation: region.rotation,
    );
    final double hw = cell.width / 2;
    final double hh = cell.height / 2;
    for (final MokuroPoint p in <MokuroPoint>[
      cell.toPage(-hw, -hh),
      cell.toPage(hw, -hh),
      cell.toPage(hw, hh),
      cell.toPage(-hw, hh),
    ]) {
      final double u = p.dx * c + p.dy * s;
      final double v = -p.dx * s + p.dy * c;
      minU = math.min(minU, u);
      maxU = math.max(maxU, u);
      minV = math.min(minV, v);
      maxV = math.max(maxV, v);
    }
  }
  final double cu = (minU + maxU) / 2;
  final double cv = (minV + maxV) / 2;
  return MokuroOrientedRect(
    center: MokuroPoint(cu * c - cv * s, cu * s + cv * c),
    width: maxU - minU,
    height: maxV - minV,
    rotation: rotation,
  );
}

/// 把有向外框写成 `.ocr-box` 上的 CSS 自定义属性：摆正框相对块框的百分比位置 / 尺寸
/// 与转角。`::before` 伪元素按它画出斜框（见 overlay CSS 的 `[data-ocr-frame]`
/// 规则），块本身的几何与命中区不变。[frame] 为 null 时返回空串。
String _mangaOrientedFrameStyle(MokuroRect block, MokuroOrientedRect? frame) {
  if (frame == null) return '';
  final double bw = block.width <= 0 ? 1 : block.width;
  final double bh = block.height <= 0 ? 1 : block.height;
  final MokuroRect upright = frame.unrotated;
  return '--ocr-frame-l:${_pct((upright.left - block.left) / bw * 100)};'
      '--ocr-frame-t:${_pct((upright.top - block.top) / bh * 100)};'
      '--ocr-frame-w:${_pct(upright.width / bw * 100)};'
      '--ocr-frame-h:${_pct(upright.height / bh * 100)};'
      '--ocr-frame-r:${_num(frame.rotation * 180 / math.pi)}deg;';
}

/// Resolve the complete sentence represented by every OCR block on a page.
///
/// Google Lens often emits one paragraph per *vertical column*, not per speech
/// bubble. For example, the real One Piece page behind BUG-1333 produced four
/// neighbouring blocks `だいじょうぶ` (ruby), `大丈夫`, `だよな`, `?`.
/// Rendering each paragraph as an isolated `<p>` made mining capture only the
/// clicked column. This routine joins only geometrically adjacent columns/rows
/// until a strong sentence terminator, and maps the resulting sentence back to
/// every participating block. Existing single-block mokuro/local OCR remains
/// unchanged.
///
/// A narrow kana-only run immediately on the annotation side of a kanji / Latin
/// run is treated as furigana (`manga_ruby.dart`): it participates in the group
/// (so clicking it still gets the complete base sentence) but is omitted from
/// the mined sentence itself; read-aloud speaks the base with that reading.
@visibleForTesting
List<String> mangaBlockSentenceTexts(MokuroImage page) {
  return _mangaBlockSentenceAssignments(page)
      .map((MangaBlockSentence assignment) => assignment.sentence)
      .toList(growable: false);
}

/// 句子分组 [group]（即 overlay 写进 `data-manga-sentence-group` 的那个组号）里全部
/// OCR 块的下标。组号与 [mangaOcrBoxesHtml] 同一次分组算出，所以 JS 回传的组号能
/// 原样映射回块。
List<int> mangaSentenceGroupBlockIndices(MokuroImage page, int group) {
  final List<MangaBlockSentence> assignments = _mangaBlockSentenceAssignments(
    page,
  );
  return <int>[
    for (int i = 0; i < assignments.length; i++)
      if (assignments[i].group == group) i,
  ];
}

/// 这句话（句子分组 [group]）的 OCR 文本块并集，按 `page.size` 归一化到 0..1。
///
/// 制卡裁切要的是**相对原页图**的坐标；JS 回传的选区矩形是 WebView 视口 CSS 像素，
/// 宽页旋转 / 拆页 / 裁边都会让它和原页对不上，所以真值只能在 Dart 侧从 OCR 块算。
/// 组号不存在 / 页尺寸非法时返回 null。
Rect? mangaSentenceGroupNormalizedRect(MokuroImage page, int group) {
  final double pageWidth = page.size.width;
  final double pageHeight = page.size.height;
  if (pageWidth <= 0 || pageHeight <= 0) return null;
  final List<int> indices = mangaSentenceGroupBlockIndices(page, group);
  if (indices.isEmpty) return null;
  double left = double.infinity;
  double top = double.infinity;
  double right = double.negativeInfinity;
  double bottom = double.negativeInfinity;
  for (final int index in indices) {
    final MokuroRect r = page.blocks[index].rectangle;
    left = math.min(left, r.left);
    top = math.min(top, r.top);
    right = math.max(right, r.right);
    bottom = math.max(bottom, r.bottom);
  }
  double unit(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);
  final Rect rect = Rect.fromLTRB(
    unit(left / pageWidth),
    unit(top / pageHeight),
    unit(right / pageWidth),
    unit(bottom / pageHeight),
  );
  return rect.width > 0 && rect.height > 0 ? rect : null;
}

/// 一个 OCR 块所属的句子分组：[group] 即 overlay 的 `data-manga-sentence-group`，
/// [sentence] 是整句文本（注音块不进句子），[spoken] 是合成用的整句——底本按页面
/// 印着的注音换成读音（见 `manga_ruby.dart`），[ruby] 表示这块被判为注音（振假名）。
/// [offset] 是本块文本在 [sentence] 里的起点（UTF-16，overlay 的
/// `data-manga-sentence-offset`）；注音块不在整句里，为 null。查词时 JS 用它把「被点字在
/// 块里的下标」换成「在整句里的下标」，制卡才能按句截取。
typedef MangaBlockSentence = ({
  int group,
  String sentence,
  String spoken,
  bool ruby,
  int? offset,
});

/// 每个 OCR 块（与 `page.blocks` 同下标）的句子分组。与 [mangaOcrBoxesHtml] 写进
/// overlay 的组号同一次算出，漫画朗读按它逐句读、按组号高亮。
List<MangaBlockSentence> mangaBlockSentenceGroups(MokuroImage page) =>
    _mangaBlockSentenceAssignments(page);

List<MangaBlockSentence> _mangaBlockSentenceAssignments(MokuroImage page) {
  final List<MokuroBlock> blocks = page.blocks;
  if (blocks.isEmpty) {
    return const <MangaBlockSentence>[];
  }

  final List<int> parents = List<int>.generate(blocks.length, (int i) => i);
  int rootOf(int value) {
    int root = value;
    while (parents[root] != root) {
      root = parents[root];
    }
    while (parents[value] != value) {
      final int next = parents[value];
      parents[value] = root;
      value = next;
    }
    return root;
  }

  void join(int a, int b) {
    final int rootA = rootOf(a);
    final int rootB = rootOf(b);
    if (rootA != rootB) {
      parents[rootB] = rootA;
    }
  }

  final MangaPageRuby pageRuby = detectMangaPageRuby(blocks);
  final Set<int> rubyBlocks = pageRuby.baseOfRuby.keys.toSet();
  pageRuby.baseOfRuby.forEach(join);

  for (int i = 0; i < blocks.length; i++) {
    if (rubyBlocks.contains(i)) {
      continue;
    }
    for (int j = i + 1; j < blocks.length; j++) {
      if (rubyBlocks.contains(j) ||
          !_mangaBlocksAreAdjacent(blocks[i], blocks[j])) {
        continue;
      }
      final int order = _compareMangaBlockReadingOrder(blocks[i], blocks[j]);
      final MokuroBlock earlier = order <= 0 ? blocks[i] : blocks[j];
      if (_mangaEndsSentence(_mangaBlockText(earlier))) {
        continue;
      }
      join(i, j);
    }
  }

  final Map<int, List<int>> groups = <int, List<int>>{};
  for (int i = 0; i < blocks.length; i++) {
    groups.putIfAbsent(rootOf(i), () => <int>[]).add(i);
  }
  final List<MangaBlockSentence?> result = List<MangaBlockSentence?>.filled(
    blocks.length,
    null,
  );
  int groupIndex = 0;
  for (final List<int> indices in groups.values) {
    indices.sort(
      (int a, int b) => _compareMangaBlockReadingOrder(blocks[a], blocks[b]),
    );
    final List<int> bodyIndices = indices
        .where((int index) => !rubyBlocks.contains(index))
        .toList();
    final String sentence = mangaJoinOcrText(
      bodyIndices.map((int index) => _mangaBlockText(blocks[index])),
    );
    // 整句由哪些块按序拼成：正文块；全是注音块时退回全部块。块在整句里的起点
    // （[MangaBlockSentence.offset]）只对这些块有意义，注音块不在整句里。
    final List<int> sentenceIndices = sentence.isNotEmpty
        ? bodyIndices
        : indices;
    final String fallback = sentence.isNotEmpty
        ? sentence
        : mangaJoinOcrText(
            indices.map((int index) => _mangaBlockText(blocks[index])),
          );
    final Map<int, int> blockOffsets = _mangaBlockOffsetsInSentence(
      sentenceIndices,
      (int index) => _mangaBlockText(blocks[index]),
    );
    final String spoken = sentence.isNotEmpty
        ? mangaJoinOcrText(
            indices
                .where((int index) => !rubyBlocks.contains(index))
                .map(
                  (int index) => mangaJoinOcrText(
                    pageRuby.spokenLinesOf(index, blocks[index].lines),
                  ),
                ),
          )
        : fallback;
    for (final int index in indices) {
      result[index] = (
        group: groupIndex,
        sentence: fallback,
        spoken: spoken,
        ruby: rubyBlocks.contains(index),
        offset: blockOffsets[index],
      );
    }
    groupIndex++;
  }
  return result.cast<MangaBlockSentence>();
}

/// 每个块的文本在 [mangaJoinOcrText] 拼出的整句里的起点（UTF-16）。空块不占位、不在
/// 返回表里。后面的块只会改动前一块的**末尾**（断字连字符），不动它的起点，所以
/// 「拼到本块为止的长度 − 本块长度」就是本块起点。
Map<int, int> _mangaBlockOffsetsInSentence(
  List<int> indices,
  String Function(int index) textOf,
) {
  final Map<int, int> offsets = <int, int>{};
  final List<String> parts = <String>[];
  for (final int index in indices) {
    final String text = textOf(index);
    if (text.isEmpty) continue;
    parts.add(text);
    offsets[index] = mangaJoinOcrText(parts).length - text.length;
  }
  return offsets;
}

String _mangaBlockText(MokuroBlock block) => mangaJoinOcrText(block.lines);

double _mangaAxisOverlap(MokuroRect a, MokuroRect b, {required bool vertical}) {
  if (vertical) {
    return math.max(0, math.min(a.bottom, b.bottom) - math.max(a.top, b.top));
  }
  return math.max(0, math.min(a.right, b.right) - math.max(a.left, b.left));
}

double _mangaAxisLength(MokuroRect rect, {required bool vertical}) =>
    vertical ? rect.height : rect.width;

double _mangaCrossGap(MokuroRect a, MokuroRect b, {required bool vertical}) {
  if (vertical) {
    return math.max(0, math.max(a.left, b.left) - math.min(a.right, b.right));
  }
  return math.max(0, math.max(a.top, b.top) - math.min(a.bottom, b.bottom));
}

bool _mangaBlocksAreAdjacent(MokuroBlock a, MokuroBlock b) {
  if (a.isVertical != b.isVertical) {
    return false;
  }
  final bool vertical = a.isVertical;
  final double aLength = _mangaAxisLength(a.rectangle, vertical: vertical);
  final double bLength = _mangaAxisLength(b.rectangle, vertical: vertical);
  if (aLength <= 0 || bLength <= 0) {
    return false;
  }
  final double overlap = _mangaAxisOverlap(
    a.rectangle,
    b.rectangle,
    vertical: vertical,
  );
  if (overlap / math.min(aLength, bLength) < 0.30) {
    return false;
  }
  final double gap = _mangaCrossGap(
    a.rectangle,
    b.rectangle,
    vertical: vertical,
  );
  final double maximumGap = math.max(
    8.0,
    math.max(a.fontSize, b.fontSize) * 0.90,
  );
  return gap <= maximumGap;
}

int _compareMangaBlockReadingOrder(MokuroBlock a, MokuroBlock b) {
  if (a.isVertical && b.isVertical) {
    final double crossDelta = b.rectangle.center.dx - a.rectangle.center.dx;
    if (crossDelta.abs() > 1) {
      return crossDelta.sign.toInt();
    }
    return a.rectangle.top.compareTo(b.rectangle.top);
  }
  final double crossDelta = a.rectangle.center.dy - b.rectangle.center.dy;
  if (crossDelta.abs() > 1) {
    return crossDelta.sign.toInt();
  }
  return a.rectangle.left.compareTo(b.rectangle.left);
}

bool _mangaEndsSentence(String text) =>
    RegExp(r'[。！？.!?‼⁉][」』）)\]】〉》〕｝}］”’]*$').hasMatch(text);

/// [mangaBlockTextLayout] 的一行：有效文本（行尾断字连字符已去掉）与它在整串里的起点。
typedef MangaBlockTextLine = OcrTextLine;

/// 块内文本布局：`text` 是拼好的整串，`lines` 与 `block.lines` 一一对应；
/// `dehyphenatedBreaks` 是"被断字吃掉连字符"的行界在 `text` 里的偏移（这些行界不能再当
/// 词间空格补空白节点）。
typedef MangaBlockTextLayout = ({
  String text,
  List<MangaBlockTextLine> lines,
  Set<int> dehyphenatedBreaks,
});

/// 块内文本布局：与 [mangaJoinOcrText] 同一拼接规则（行尾断字连字符去掉、拉丁行界补
/// 词间空格），同时给出每行有效文本与它在整串里的起点。
///
/// 字格 [MangaOcrTextRegion] 的 utf16 区间必须落在 `text` 上，所以整串与偏移由**同一次**
/// 拼接产出——分开算会在断字处差一个字符，点「n」会选中隔壁字。
MangaBlockTextLayout mangaBlockTextLayout(MokuroBlock block) {
  final StringBuffer buffer = StringBuffer();
  final List<MangaBlockTextLine> lines = <MangaBlockTextLine>[];
  final Set<int> dehyphenatedBreaks = <int>{};
  String previous = '';
  for (final String raw in block.lines) {
    if (raw.isEmpty) {
      lines.add((start: buffer.length, text: raw));
      continue;
    }
    if (mangaOcrIsDehyphenationBreak(previous, raw)) {
      // `Under-` + `stands` → `Understands`：删掉**上一行**末尾的连字符再拼。
      // 当前行原样写入——截当前行会把 `stands` 的尾字削掉（少一个 s）。
      final int removed = previous.length - previous.trimRight().length + 1;
      final String text = buffer.toString();
      buffer
        ..clear()
        ..write(text.substring(0, text.length - removed));
      int lastIndex = lines.length - 1;
      // 空行记录不承载连字符：跳到最近一条非空行（空行不更新 previous，只有它可能带 `-`）。
      while (lastIndex >= 0 && lines[lastIndex].text.isEmpty) {
        lastIndex--;
      }
      final MangaBlockTextLine previousLine = lines[lastIndex];
      lines[lastIndex] = (
        start: previousLine.start,
        text: previousLine.text.substring(
          0,
          previousLine.text.length - removed,
        ),
      );
      // 空行也指向删掉连字符后的行界，避免产生越界或虚假的词界。
      for (int i = lastIndex + 1; i < lines.length; i++) {
        lines[i] = (start: buffer.length, text: '');
      }
      dehyphenatedBreaks.add(buffer.length);
    } else if (mangaOcrNeedsWordGap(previous, raw)) {
      buffer.write(' ');
    }
    lines.add((start: buffer.length, text: raw));
    buffer.write(raw);
    // 断词判定用**原始**行（带连字符），与 [mangaJoinOcrText] 的 previous 语义一致。
    previous = raw;
  }
  return (
    text: buffer.toString(),
    lines: lines,
    dehyphenatedBreaks: dehyphenatedBreaks,
  );
}

/// Returns character-level hit regions for the manga reader's effective text.
///
/// Supplied regions index the raw joined lines. Map their offsets through the
/// layout's deletions and inserted spaces, retaining their original geometry.
/// Invalid or incomplete regions fall back to `lines_coords` or the block
/// rectangle, so every visible character remains hittable.
List<MangaOcrTextRegion> mangaEffectiveTextRegions(MokuroBlock block) {
  final List<MangaOcrTextRegion>? supplied = block.regions;
  final MangaBlockTextLayout layout = mangaBlockTextLayout(block);
  final String original = block.lines.join();
  if (supplied != null &&
      supplied.isNotEmpty &&
      mangaTextRegionsMatchSentence(supplied, original)) {
    if (layout.text == original) return supplied;
    final List<MangaOcrTextRegion> mapped = _mangaRemapTextRegions(
      block,
      layout,
      supplied,
    );
    if (mangaTextRegionsMatchSentence(mapped, layout.text)) return mapped;
  }
  return ocrGeometryTextRegions(block, layout.lines);
}

/// Each retained UTF-16 code unit keeps its printed rectangle. Deleted suffixes
/// have no destination; inserted spaces have no source rectangle. Deriving the
/// map from effective lines also handles edits whose length changes cancel out.
List<MangaOcrTextRegion> _mangaRemapTextRegions(
  MokuroBlock block,
  MangaBlockTextLayout layout,
  List<MangaOcrTextRegion> supplied,
) {
  final List<int?> destinations = <int?>[];
  for (int i = 0; i < block.lines.length; i++) {
    final MangaBlockTextLine line = layout.lines[i];
    for (int j = 0; j < block.lines[i].length; j++) {
      destinations.add(j < line.text.length ? line.start + j : null);
    }
  }
  final List<MangaOcrTextRegion> result = <MangaOcrTextRegion>[];
  for (final MangaOcrTextRegion region in supplied) {
    int? start;
    int? end;
    for (int i = region.utf16Start; i < region.utf16End; i++) {
      final int? destination = destinations[i];
      if (destination == null) continue;
      start ??= destination;
      end = destination + 1;
    }
    if (start == null || end == null) continue;
    result.add(
      MangaOcrTextRegion(
        rectangle: region.rectangle,
        utf16Start: start,
        utf16End: end,
        rotation: region.rotation,
      ),
    );
  }
  return result;
}

/// 验证漫画字框是否完整覆盖指定文本；基础校验不做文本变换。
bool mangaTextRegionsMatchSentence(
  List<MangaOcrTextRegion> regions,
  String sentence,
) => ocrTextRegionsMatchSentence(regions, sentence);

String _mangaCharacterRegionsHtml({
  required MokuroBlock block,
  required List<MangaOcrTextRegion> regions,
}) {
  final MangaBlockTextLayout layout = mangaBlockTextLayout(block);
  final String sentence = layout.text;
  final MokuroRect parent = block.rectangle;
  final double parentWidth = parent.width <= 0 ? 1 : parent.width;
  final double parentHeight = parent.height <= 0 ? 1 : parent.height;
  final StringBuffer buffer = StringBuffer();
  // 各行在 [sentence] 里的分界（UTF-16）：拉丁行界已补空格；行尾断字连字符
  // 已去掉，所以分界取有效行的终点（不是原始行长度）。断词行界不参与"补词间空格"
  // 判定——`LET-` / `TER` 拼成的是一个词，补空格会把 `LETTER` 拆成 `LET TER`。
  final List<int> lineBreaks = <int>[];
  for (int i = 0; i < layout.lines.length - 1; i++) {
    final MangaBlockTextLine line = layout.lines[i];
    final int breakAt = line.start + line.text.length;
    if (layout.dehyphenatedBreaks.contains(breakAt)) continue;
    lineBreaks.add(breakAt);
  }
  int? previousEnd;
  // [regions] comes from [mangaEffectiveTextRegions]: every range is already
  // known to lie inside the sentence, so nothing is filtered here.
  for (final MangaOcrTextRegion region in regions) {
    // 反馈 vXYKPudf7U：区域只覆盖可见字，词间空格与换行不在任何区域里——原样逐字输出
    // 会让 DOM 正文成为 `BEENSOLONGSINCE…`，取词一路扫过词界，拉丁文整串查不到。
    // 两个区域之间夹着空白或拉丁文行界时，补一个纯空白文本节点：阅读器取词脚本把它
    // 当词界（BUG-3453 的 hasSkippedWhitespaceBetween），且它在两个绝对定位的字格之间
    // 按 CSS 空白折叠不占版面、不成命中区。
    final int? gapStart = previousEnd;
    if (gapStart != null &&
        region.utf16Start >= gapStart &&
        _mangaRegionsHaveWordGap(
          sentence,
          gapStart,
          region.utf16Start,
          lineBreaks,
        )) {
      buffer.write(' ');
    }
    previousEnd = region.utf16End;
    final MokuroRect r = region.rectangle;
    final double leftPct = ((r.left - parent.left) / parentWidth) * 100;
    final double topPct = ((r.top - parent.top) / parentHeight) * 100;
    final double widthPct = (r.width / parentWidth) * 100;
    final double heightPct = (r.height / parentHeight) * 100;
    final String text = sentence.substring(region.utf16Start, region.utf16End);
    // 斜行字格绕自身中心旋转（transform-origin 默认即中心）；elementsFromPoint
    // 按变换后的形状命中，所以点击判定跟着字格一起转。
    final String rotate = region.rotation == 0
        ? ''
        : 'transform:rotate(${_num(region.rotation * 180 / math.pi)}deg);';
    buffer.write(
      '<span class="ocr-char" '
      'data-utf16-start="${region.utf16Start}" '
      'data-ocr-orientation="${block.isVertical ? 'vertical' : 'horizontal'}" '
      'style="left:${_pct(leftPct)};'
      'top:${_pct(topPct)};'
      'width:${_pct(widthPct)};'
      'height:${_pct(heightPct)};'
      '$rotate">'
      '${_escapeHtml(text)}</span>',
    );
  }
  return buffer.toString();
}

final RegExp _mangaWhitespace = RegExp(r'\s');

/// [sentence] 里相邻两个字格区域之间（`[start, end)`）是否有词界：夹着空白，或跨过一个
/// 拉丁文行界（[mangaOcrNeedsWordGap]）。
bool _mangaRegionsHaveWordGap(
  String sentence,
  int start,
  int end,
  List<int> lineBreaks,
) {
  if (_mangaWhitespace.hasMatch(sentence.substring(start, end))) {
    return true;
  }
  for (final int lineBreak in lineBreaks) {
    if (lineBreak >= start &&
        lineBreak <= end &&
        mangaOcrNeedsWordGap(
          sentence.substring(0, lineBreak),
          sentence.substring(lineBreak),
        )) {
      return true;
    }
  }
  return false;
}

/// 一页出了识别结果（整卷任务逐页 / 直读识别 / 窗口就绪补挂）时发给正文文档的脚本。
///
/// [inOcrWindow]（见 `mangaOcrWindowPages`）决定挂不挂 OCR 字符节点：窗口里的页整层替换
/// （`__mangaReplaceOcr`）；窗口外的页只更新文字框签名（`__mangaSetPageTextBoxes`），节点等
/// 翻到它时由 [mangaOcrWindowScript] 从正文 payload 挂。整卷任务跑得比读者翻得快，窗口外
/// 的页也挂节点的话，文档会随识别过的页数一路涨（拍板台 CL9cgrzfJ1）。
String mangaPageOcrResultScript(
  int pageIndex,
  MokuroImage page, {
  required bool inOcrWindow,
}) {
  final String signature = jsonEncode(
    mangaTextBoxSignature(mangaTextBoxesOf(page)),
  );
  return inOcrWindow
      ? 'window.__mangaReplaceOcr && window.__mangaReplaceOcr($pageIndex, '
            '${jsonEncode(mangaOcrBoxesHtml(page))}, $signature);'
      : 'window.__mangaSetPageTextBoxes && '
            'window.__mangaSetPageTextBoxes($pageIndex, $signature);';
}

/// 把正文文档的 OCR 窗口挪到 [pageIndices]（翻页 / 滚动换了顶页 / 跳页）：窗口外的页摘掉
/// OCR 节点，窗口里还没挂的页按 [images] 里的识别结果挂上。
///
/// 页号列表是全量（文档按它摘离场的页），文字层只带 [alreadyMounted] 之外的页：早已挂着的
/// 页文档会跳过，它们的 HTML 送过去也是白送。
String mangaOcrWindowScript(
  Set<int> pageIndices,
  List<MokuroImage> images, {
  Set<int> alreadyMounted = const <int>{},
}) {
  final List<int> pages = <int>[
    for (final int pageIndex in pageIndices)
      if (pageIndex >= 0 && pageIndex < images.length) pageIndex,
  ]..sort();
  final List<int> entering = <int>[
    for (final int pageIndex in pages)
      if (!alreadyMounted.contains(pageIndex)) pageIndex,
  ];
  final Map<String, String> htmlByPage = <String, String>{
    for (final int pageIndex in entering)
      '$pageIndex': mangaOcrBoxesHtml(images[pageIndex]),
  };
  final Map<String, String> signatureByPage = <String, String>{
    for (final int pageIndex in entering)
      '$pageIndex': mangaTextBoxSignature(mangaTextBoxesOf(images[pageIndex])),
  };
  return 'window.__mangaSetOcrWindow && window.__mangaSetOcrWindow('
      '${jsonEncode(pages)}, ${jsonEncode(htmlByPage)}, '
      '${jsonEncode(signatureByPage)});';
}

/// 一整页：底图 `<img pointer-events:none>` + 上层 OCR 框。
///
/// `.manga-page` 声明 `container-type:inline-size`，为框字号的 `cqi` 单位提供参照
/// 宽度（ERRATA H5）；每页独立成容器，spread 双页各自相对本页宽。用 inline-size 而
/// 非 size：size containment 会让 img 驱动的页尺寸塌成 0、所有百分比框塌到原点重叠
/// 串字；inline-size 只约束宽度轴。
///
/// 尺寸策略：spread 模式下每页同时受槽宽与视口高度约束。页宽为
/// `min(slotVw, 100*w/h vh)`，页高为 `min(100vh, slotVw*h/w)`，因此无论窗口横竖比
/// 如何，100% 缩放时整页始终完整可见；双页各自最多 50vw，单页最多 100vw。
/// 页外再由 `.manga-spread` 提供固定 100vw×100vh 的居中槽，既避免裁切，也保持
/// translateX 每次恰好移动一个视口。webtoon 仍是宽驱动（每页宽=100vw）。
/// [spreadIndex] 标注本页所属的跨页号（写入 `data-spread`）。[pagesInSpread] 标注本页
/// 所在跨页的页数（1=单页 / 2=双页），决定 spread 槽宽；写入 `data-spread-pages` 仅供
/// 调试/测试，槽宽本身由内联 `width` 落实，不依赖 CSS 类选择。
///
/// [pageIndex] 是本页在整卷里的 0-based 页码（写入 `data-page`），连同页图原始
/// 像素尺寸（`data-pw` / `data-ph`）供补扫模式把视口矩形换算回**页图像素坐标**：
/// div 的 aspect-ratio 与页图一致 + `object-fit:contain`，图恒铺满 div（无信箱
/// 留白），故 div getBoundingClientRect 与页图像素是纯线性映射。
///
/// [geometryPending]（只在 [fitToDisplay] 时有意义）：本页的 `data-pw` / `data-ph` 还是
/// 占位值（在线直读章没取到的页）。按占位尺寸算不出该要多宽的降采样图，所以这页打
/// `data-fit-pending`，脚本先给它挂原图（`data-src`）；原图到了、真实尺寸回填后页面脚本
/// 摘掉标记，再按显示宽度换成降采样 / 画质缩放的图。
///
/// 页图的 src 一律不写进 HTML（只写 `data-src`），由文档脚本在视口可用后挂（BUG-5938）。
String mangaPageDivHtml(
  MokuroImage page,
  String imgSrc, {
  int spreadIndex = 0,
  int pagesInSpread = 1,
  int pageIndex = 0,
  bool isWebtoon = false,
  bool eager = false,
  bool ocrLoaded = true,
  MangaScaleType scaleType = MangaScaleType.fitScreen,
  bool cropBorders = false,
  bool splitWidePages = false,
  bool rotateWidePages = false,
  double spreadGutterPx = 0,
  bool fitToDisplay = false,
  bool geometryPending = false,
  MokuroImage? textBoxPage,
}) {
  final bool fitPending = fitToDisplay && geometryPending;
  // div 内联声明：
  // - position:relative —— OCR 框绝对定位的包含块。
  // - container-type:inline-size —— cqi 参照宽（自包含，不依赖外部 style 块）。
  // spread：内联 width/height 同时受槽宽与 100vh 约束；
  //   inline-size containment 不阻止显式 width（width 是 used value，非内容撑开），
  //   故 OCR 框 cqi 参照有效、底图按 object-fit:contain 等比内含进槽。
  // webtoon：宽由 style 块的 .manga-page{width:100vw} 给定（外部），这里只给
  //   aspect-ratio 让高从 definite 宽推出，不再内联 width（避免与 style 块冲突）。
  final double w = page.size.width <= 0 ? 1 : page.size.width;
  final double h = page.size.height <= 0 ? 1 : page.size.height;
  // spread 页槽：双页每页最多 50vw、单页最多 100vw；再按图片宽高比限制
  // 最大 100vh。把乘法在 Dart 侧预先折成 vh/vw 数值，避免依赖 CSS Values 4
  // 的单位乘法语法（旧 WebView 不完整支持）。
  final int slots = pagesInSpread <= 1 ? 1 : pagesInSpread;
  final double slotVw = 100.0 / slots;
  // 折叠屏书本姿态的铰链缝（见 mangaWindowDocument 的 spreadGutterPx）：双页时每页
  // 槽宽让出半条缝，两页之间留出整条缝，铰链下不放页面像素。
  final double gutter = slots == 2 && spreadGutterPx > 0 ? spreadGutterPx : 0;
  final String slotWidth = gutter > 0
      ? 'calc(${_num(slotVw)}vw - ${_num(gutter / 2)}px)'
      : '${_num(slotVw)}vw';
  final String slotHeightFromWidth = gutter > 0
      ? 'calc((${_num(slotVw)}vw - ${_num(gutter / 2)}px) * ${_num(h / w)})'
      : '${_num(slotVw * h / w)}vw';
  final String sizingCss = isWebtoon
      ? ''
      : switch (scaleType) {
          MangaScaleType.fitWidth =>
            'width:$slotWidth;height:auto;max-height:100vh;',
          MangaScaleType.fitHeight =>
            'width:auto;height:100vh;max-width:$slotWidth;',
          MangaScaleType.original => 'width:${_num(w)}px;height:${_num(h)}px;',
          MangaScaleType.stretch => 'width:$slotWidth;height:100vh;',
          MangaScaleType.fitScreen || MangaScaleType.smart =>
            'width:min($slotWidth,${_num(100 * w / h)}vh);'
                'height:min(100vh,$slotHeightFromWidth);',
        };
  final String loading = eager && !isWebtoon ? 'eager' : 'lazy';
  final String fetchPriority = eager && !isWebtoon ? 'high' : 'auto';
  return '<div class="manga-page" data-spread="$spreadIndex" '
      'data-spread-pages="$pagesInSpread" '
      'data-page="$pageIndex" data-pw="${_num(w)}" data-ph="${_num(h)}" '
      'data-ocr-loaded="${ocrLoaded ? '1' : '0'}" '
      'data-crop-borders="${cropBorders ? '1' : '0'}" '
      'data-split-wide="${splitWidePages ? '1' : '0'}" '
      'data-rotate-wide="${rotateWidePages ? '1' : '0'}" '
      '${fitPending ? 'data-fit-pending="1" ' : ''}'
      // 文字感知 Gamma 校正的文字框签名：_refitPage 挂到 URL 的 `tb=` 上，后台 OCR 补框后由
      // __mangaReplaceOcr 换新签名并重取页图（manga_page_fit.dart 的 mangaTextBoxSignature）。
      // 签名取自 [textBoxPage]（整页的真实文字框），与本页挂没挂 OCR 节点无关：OCR 窗口外的页
      // [page] 是摘掉文字块的副本，按它算会把已识别页的签名写成「没有框」。
      '${fitToDisplay ? 'data-tb="${mangaTextBoxSignature(mangaTextBoxesOf(textBoxPage ?? page))}" ' : ''}'
      'style="position:relative;container-type:inline-size;'
      '$sizingCss'
      'aspect-ratio:${_num(w)}/${_num(h)};">'
      '<div class="manga-source" style="position:absolute;inset:0;container-type:inline-size;">'
      // 页图一律不在 HTML 里写 src，只留 data-src，由文档脚本在视口有了真实尺寸之后挂上
      // （_refitPage）：降采样时按本页排版宽度 × devicePixelRatio 要带 `fit=` 的图（BUG-4704，
      // 浏览器不会先把整张原图取来解码一遍）；不降采样 / 尺寸未知（fitPending）的页挂原图。
      // BUG-5938：新建的 WebView 可能先按 0×0 解析文档——此刻写在 HTML 里的 src 全部「在视口
      // 里」，loading="lazy" 拦不住，整卷原图一次全取；src 只能等脚本确认视口可用再挂。
      '<img data-src="${_escapeAttr(imgSrc)}" loading="$loading" '
      'fetchpriority="$fetchPriority" decoding="async" '
      'style="pointer-events:none;object-fit:${scaleType == MangaScaleType.stretch ? 'fill' : 'contain'};">'
      '${mangaOcrBoxesHtml(page)}'
      '</div>'
      '</div>';
}

/// 自包含窗口文档：spread → flex-row（RTL 经 direction:rtl 排序）+ 视口裁剪 +
/// translateX 只显示当前跨页；webtoon → 竖向堆叠 + 滚动。内联选词 JS + 一个
/// 手势机（swipe→翻页 / scroll→滚动报告 / tap→选词或放大）。
///
/// OCR 框有两条明确的查词入口（单击 / Shift 悬停），都走同一个字级选词函数
/// `_selectOcrChar()`：命中层先定位到字符节点，再调
/// `fushiSelection.selectFromPosition(node, 0, 40, x, y, fromHover)`（fromHover 随 payload 回传，宿主据此区分悬停与点击）。第三个参数是
/// maxLength，漏传 → 扫描循环 gate `< undefined` 恒假 → text 恒空 →
/// onTextSelected 永不触发（查词哑火）。Task 19 的内联选区 JS 只注入
/// ReaderSelectionScripts 的定义。手势机与选词 pointerup 共存；裸图单击保持 no-op。
///
/// ERRATA C1（翻页导航）：spread 模式把 strip 包进 `#manga-viewport`
/// (`overflow:hidden`)，每跨页单元宽恒 100vw（双页 50vw×2 / 单页 100vw），靠
/// translateX 平移使**只显示当前跨页**（RTL 取镜像）；翻页/恢复定位都改 translateX，
/// 不重 loadData。
///
/// webtoon（HIGH-2 修复，re-review）：调用方把**全部页**一次性渲染进单文档（不做
/// 窗口化/不滑窗 loadData——窗口化只是 spread 的优化），靠文档竖滚翻页；`onMangaScroll`
/// 只更新进度，绝不在滚动中 loadData 重建（否则在手指下抹掉重建抖动/抢滚）。恢复用
/// 页内 fraction（`__mangaScrollToSpread`）一次定位即可。
///
/// [currentSpread] 是恢复/翻页时要对齐到视口的跨页号；[restoreFraction] 是 webtoon
/// 恢复时的**页内**归一化偏移（0..1，spread 忽略）。[pagesPerSpread] 与 [pages] 等长，
/// 给每页标注其所在跨页的页数（spread 槽宽 50vw/100vw 用）。手势经 `onMangaTurn`(+1/-1)、
/// `onMangaScroll`({fraction, topPage}) 回 Dart 推进 `_currentSpread`/`_currentPage`。
String mangaWindowDocument(
  List<MokuroImage> pages,
  List<String> imgSrcs, {
  required MangaReadingMode mode,
  required String spreadDirection,
  required String inlineSelectionJs,
  List<int>? pageSpreadIndices,
  List<int>? pagesPerSpread,
  List<int>? pageNumbers,
  int currentSpread = 0,
  double restoreFraction = 0,
  int zoomPercent = 100,
  int? restZoomPercent,
  int documentGeneration = 0,
  Set<int>? ocrPageIndices,
  int zoomMinPercent = kMangaZoomMinPercent,
  int zoomMaxPercent = kMangaZoomMaxPercent,
  int zoomSensitivity = kMangaZoomSensitivityDefault,
  MangaPageAnimation pageAnimation = MangaPageAnimation.slide,
  PageTurnAnimationSpeed pageAnimationSpeed = PageTurnAnimationSpeed.normal,
  bool followDrag = kMangaPageTurnFollowDragDefault,
  double swipeSensitivity = kMangaSwipePageTurnSensitivityDefault,
  bool tapZonePaging = true,
  MangaTapZoneLayout tapZoneLayout = MangaTapZoneLayout.leftRight,
  String backgroundCss = '#000',
  bool showOcrBoxes = false,
  MangaScaleType scaleType = MangaScaleType.fitScreen,
  int longStripSidePadding = 0,
  bool disableZoomOut = false,
  bool animateDoubleTap = true,
  bool invertHorizontal = false,
  bool invertVertical = false,
  bool invertBoth = false,
  bool cropBorders = false,
  bool splitWidePages = false,
  bool rotateWidePages = false,
  bool autoZoomWidePages = false,
  bool panWidePages = true,
  int doubleTapAnimationMs = 300,
  String zoomStartPosition = 'automatic',
  MangaReaderPreferences? readerPreferences,
  String? readingModeLabel,
  // 悬停查词按住的键在 MouseEvent 上的字段名（HoverLookupModifier.jsEventFlag）。
  String hoverKey = 'shiftKey',
  // 悬停查词按住的键的 KeyboardEvent.key（HoverLookupModifier.jsKeyName）。未传时由 hoverKey 推导。
  String? hoverKeyName,
  // BUG-2508 / Issue #6274：true = 宿主（Flutter）接管悬停查词（macOS），JS 悬停腿让路。
  bool hostHoverLookup = false,
  bool enableMouseTextSelection = false,
  // 折叠屏书本姿态：双页之间留出的铰链缝（逻辑像素，见 fushiHingeGutterPx）。0 = 无缝。
  double spreadGutterPx = 0,
  // BUG-4704：页图按显示尺寸降采样（见 manga_page_fit.dart）。降采样图的 naturalWidth
  // 不再是原图宽，页几何必须以已知的真实像素尺寸为准。
  bool fitImagesToDisplay = false,
  // 尺寸还是占位值的页（整卷页码，data-page 语义）：在线直读章没取到的页。这些页先挂
  // 原图，真实尺寸回填后再换降采样图（见 mangaPageDivHtml 的 geometryPending）。
  Set<int>? geometryPendingPages,
  // 气泡放大浮层的展开 / 收起时长（Dart 侧 fushiMotionDuration(FushiMotion.*) 注入，
  // 减弱动态效果时为 0；墨水屏在脚本里另判归零）。
  int bubbleZoomOpenMs = 325,
  int bubbleZoomCloseMs = 165,
  // 浮层按钮（「×」收起、「⤢」逐格读）的外观：页面按设计系统从
  // `MangaChromeSkin.bubbleZoomButtonCss` 拿；null = MD3。
  MangaBubbleZoomButtonCss? bubbleZoomButtonCss,
  // 文字条 / 台词栏（方案 C）：移动端底部文字条、桌面右侧台词栏。
  MangaTextStripLayout textStripLayout = MangaTextStripLayout.strip,
  // 逐格读：浮层「⤢」按钮的无障碍名；跨窗翻页重建文档时接着聚焦的首 / 末气泡
  // （'first' / 'last'，空 = 不在逐格读）。
  String bubbleFocusLabel = '',
  String bubbleFocusResume = '',
  String textStripEmptyLabel = '',
  // 放大浮层左上角「×」收起按钮的无障碍名（拍板台 _5emrTFV1l）。
  String bubbleZoomCloseLabel = '',
}) {
  final MangaReaderPreferences preferences =
      readerPreferences ?? const MangaReaderPreferences();
  if (readerPreferences != null) {
    scaleType = preferences.scaleType;
    longStripSidePadding = preferences.longStripSidePadding;
    disableZoomOut = preferences.disableZoomOut;
    animateDoubleTap = preferences.animateDoubleTap;
    invertHorizontal = preferences.invertHorizontal;
    invertVertical = preferences.invertVertical;
    invertBoth = preferences.invertBoth;
    cropBorders = preferences.cropBorders;
    splitWidePages = preferences.splitWidePages;
    rotateWidePages = preferences.rotateWidePages;
    autoZoomWidePages = preferences.autoZoomWide;
    panWidePages = preferences.panWide;
    zoomStartPosition = preferences.zoomStartPosition;
    showOcrBoxes = preferences.showOcrBoxes;
    // 翻页动画只认 `manga_page_animation`（调用方传入的 [pageAnimation]）；
    // animateTransitions 是它的旧投影，不再参与判定。墨水屏强制无动画。
    if (preferences.einkMode) pageAnimation = MangaPageAnimation.none;
  }
  if (preferences.einkMode) backgroundCss = '#fff';
  // Vertical paging shares the scroll bridge with long-strip mode, but each
  // page snaps to a viewport. Keeping this distinction here lets old callers
  // that only know spread/webtoon continue to work.
  final bool isVerticalPaged = mode == MangaReadingMode.pagedVertical;
  final bool isWebtoon = mode.isWebtoon || isVerticalPaged;
  // 长条漫的页间距只由阅读模式决定：「条漫」无缝拼接、「带间距长条漫」留间距
  // （与 Mihon 两种长条模式同义）。此前两种模式都只看 showPageGaps，而它默认开，
  // 于是「条漫」每页之间都露出一条背景色横带——切片发布的韩漫满屏黑线。
  // showPageGaps 只管纵向分页（翻页步进之间的空隙，见 _layoutSource）。
  final bool hasGaps = mode.isWebtoon
      ? mode.hasGaps
      : readerPreferences != null && preferences.showPageGaps;
  // spread 容器本身始终按 LTR 的几何顺序排列，保证 offsetLeft 是稳定的
  // 0/100vw/200vw；RTL 只施加到每个 spread 内部，让双页视觉页序反转。
  // 若把 direction:rtl 放在根 strip 上，Chromium 会把 wrapper 的 RTL 起点偏移
  // 混进 offsetLeft，translate 后整组图片向左错位、无法水平居中。
  final bool rtl = !isWebtoon && spreadDirection == 'rtl';
  final String pageDirectionCss = rtl ? 'direction:rtl;' : 'direction:ltr;';

  final StringBuffer pagesHtml = StringBuffer();
  final Map<int, StringBuffer> spreadPages = <int, StringBuffer>{};
  // spread 模式下落点跨页在 strip 里的槽位（DOM 顺序，RTL 已倒序）。
  int initialStripSlot = 0;
  final int count = pages.length < imgSrcs.length
      ? pages.length
      : imgSrcs.length;
  for (int i = 0; i < count; i++) {
    final int spreadIndex =
        (pageSpreadIndices != null && i < pageSpreadIndices.length)
        ? pageSpreadIndices[i]
        : 0;
    // 本页所在跨页的页数（CRITICAL-1：决定 spread 槽宽 50vw/100vw）。缺省/webtoon
    // 视为单页。
    final int slotPages =
        (!isWebtoon && pagesPerSpread != null && i < pagesPerSpread.length)
        ? pagesPerSpread[i]
        : 1;
    // 真实页码（窗口化文档里数组序 != 整卷页码）；缺省退回数组序（webtoon 全量
    // 渲染时两者一致）。
    final int pageNumber = (pageNumbers != null && i < pageNumbers.length)
        ? pageNumbers[i]
        : i;
    final bool includeOcr =
        ocrPageIndices == null || ocrPageIndices.contains(pageNumber);
    final MokuroImage renderedPage = includeOcr
        ? pages[i]
        : MokuroImage(
            url: pages[i].url,
            size: pages[i].size,
            blocks: const <MokuroBlock>[],
          );
    final String pageHtml = mangaPageDivHtml(
      renderedPage,
      imgSrcs[i],
      spreadIndex: spreadIndex,
      pagesInSpread: slotPages,
      pageIndex: pageNumber,
      isWebtoon: isWebtoon,
      scaleType: scaleType,
      cropBorders: cropBorders,
      splitWidePages: splitWidePages,
      rotateWidePages: rotateWidePages,
      spreadGutterPx: spreadGutterPx,
      fitToDisplay: fitImagesToDisplay,
      geometryPending: geometryPendingPages?.contains(pageNumber) ?? false,
      // 当前 spread 与前后相邻 spread 立即解码；窗口里更远的页继续 lazy，
      // 兼顾无白屏翻页与超清页图内存。
      eager: !isWebtoon && (spreadIndex - currentSpread).abs() <= 1,
      ocrLoaded: includeOcr,
      textBoxPage: pages[i],
    );
    if (isWebtoon) {
      pagesHtml.write(pageHtml);
    } else {
      spreadPages.putIfAbsent(spreadIndex, StringBuffer.new).write(pageHtml);
    }
  }
  if (!isWebtoon) {
    // strip 的**几何顺序**必须跟着阅读方向走，否则翻页动画方向是反的。
    //
    // 根 strip 恒 `direction:ltr`（见上方注释）：把 `direction:rtl` 放上去会让
    // Chromium 把 RTL 起点偏移混进 offsetLeft，translate 后整组图片错位。所以
    // RTL 不能靠 CSS 反排——改成按**倒序写入 DOM**：spread N 的 offsetLeft 变成
    // (n-1-N)×100vw，仍是稳定的 100vw 整数倍（`__mangaApplyTranslate` 的
    // `-offsetLeft` 口径不变），但「下一跨页」落到左边，于是前进时画面向右滑、
    // 新页从左边进——与 tap zone（IS_RTL 镜像）和方向键（resolveMangaArrowPageTurn）
    // 早已按 RTL 镜像过的输入语义对上。此前只镜像输入不镜像几何，RTL（默认值）下
    // 「按前进键 → 画面往后退的方向滑」。
    //
    // `__mangaApplyTranslate` 用 `data-spread` 属性选择器定位目标，与 DOM 顺序
    // 无关，故无需改动；窗口化文档只渲染连续的一段 spread，倒序后仍连续。
    List<int> spreadOrder = spreadPages.keys.toList()..sort();
    if (rtl) {
      spreadOrder = spreadOrder.reversed.toList();
    }
    initialStripSlot = math.max(0, spreadOrder.indexOf(currentSpread));
    for (final int spreadIndex in spreadOrder) {
      pagesHtml.write(
        '<div class="manga-spread" '
        'data-spread="$spreadIndex">${spreadPages[spreadIndex]}</div>',
      );
    }
  }

  // 容器尺寸策略（CRITICAL-1 修复，re-review）：给 .manga-page 一个 definite 轴
  // （视口单位），另一轴由内联 aspect-ratio 推出（见 mangaPageDivHtml），使两轴都
  // definite → inline-size containment 下 cqi 参照有效、OCR 框百分比不塌缩。
  // - spread（flex-row）：每个 `.manga-spread` 固定 100vw×100vh；页本身同时受
  //   槽宽（单页 100vw / 双页 50vw）与高度 100vh 限制，故 100% 下不裁切。
  //   translateX 以 spread 容器为锚，每次仍恰好移动一个视口。
  // - webtoon（column）：每页宽=100vw，高由 aspect-ratio 推出，文档竖滚。
  // 用视口单位而非 height:100% 链：WebView initialData 文档 html/body 高度链常解析
  // 为 0。
  final String rootSizing = isWebtoon
      ? '#manga-root{display:flex;flex-direction:column;direction:ltr;'
            'width:100vw;align-items:center;}'
            '.manga-page{width:${100 - longStripSidePadding.clamp(0, 24) * 2}vw;'
            'box-sizing:border-box;${hasGaps ? 'margin-bottom:12px;' : ''}'
            '${isVerticalPaged ? 'scroll-snap-align:start;' : ''}}'
            '${isVerticalPaged ? '#manga-root{scroll-snap-type:y mandatory;}' : ''}'
      : '#manga-viewport{overflow:hidden;width:100vw;height:100vh;'
            'position:relative;}'
            '#manga-root{display:flex;flex-direction:row;direction:ltr;'
            'height:100vh;align-items:center;}'
            '.manga-spread{display:flex;flex:0 0 100vw;'
            'width:100vw;height:100vh;align-items:center;'
            'justify-content:center;$pageDirectionCss'
            '${spreadGutterPx > 0 ? 'column-gap:${_num(spreadGutterPx)}px;' : ''}}'
            // 「覆盖」翻页的克隆层：与 strip 同在 #manga-canvas 下（缩放 / 平移一致），
            // 不吃指针，带一圈投影压在下面那一屏上。
            '.manga-cover-layer{position:absolute;left:0;top:0;width:100vw;'
            'height:100vh;pointer-events:none;z-index:2;'
            'box-shadow:0 0 28px rgba(0,0,0,.45);}';
  // 文字条 / 台词栏让出的边：spread 在扣掉它的区域里居中；长条漫页宽按扣掉右边的
  // 视口算、底部留出文字条高度可滚到最后一页底。与脚本里 RESERVE_R / RESERVE_B 同值。
  final ({double right, double bottom}) reserve = mangaTextStripReserve(
    preferences,
    textStripLayout,
  );
  final String reserveCss = reserve.right == 0 && reserve.bottom == 0
      ? ''
      : isWebtoon
      ? '#manga-root{width:calc(100vw - ${_num(reserve.right)}px);}'
            '.manga-page{width:calc((100vw - ${_num(reserve.right)}px) * '
            '${_num(1 - longStripSidePadding.clamp(0, 24) * 2 / 100)});}'
            'body{padding-bottom:${_num(reserve.bottom)}px;}'
      : '.manga-spread{box-sizing:border-box;'
            'padding-right:${_num(reserve.right)}px;'
            'padding-bottom:${_num(reserve.bottom)}px;}';
  // #manga-root 的过渡声明单独一张样式表：设置 / 系统「减弱动态效果」变化时
  // JS（__mangaSetPageAnimation）只换这张表的内容，不重建文档。
  final String animCss = isWebtoon
      ? ''
      : '<style id="manga-anim-css">#manga-root{'
            '${_rootTransitionCss(pageAnimation, pageAnimationSpeed)}}</style>';
  final String mouseTextSelectionCss = enableMouseTextSelection
      ? '@media (any-pointer:fine){'
            '.ocr-char{-webkit-user-select:text;user-select:text;}'
            '.ocr-char::selection{background:rgba(80,140,220,.55);color:transparent;}}'
      : '';

  // spread 时 strip 包进 overflow:hidden 视口；webtoon 时 root 直接在 body。
  final String content = isWebtoon
      ? '<div id="manga-root">${pagesHtml.toString()}</div>'
      : '<div id="manga-viewport">'
            // 首帧就停在落点跨页（BUG-3222）：脚本的 _reanchor 要等 load / 双 rAF
            // 才跑，在那之前 strip 是 transform:none——屏上是窗口里 DOM 最左的那个
            // 跨页（LTR 的首页）。每个跨页恰好 100vw，所以落点能直接写成 vw。
            '<div id="manga-root" style="transform:translateX(-${initialStripSlot * 100}vw)">'
            '${pagesHtml.toString()}</div>'
            '</div>';
  final String body = '<div id="manga-canvas">$content</div>';

  return '<!DOCTYPE html>'
      '<html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1,'
      'maximum-scale=1,user-scalable=no">'
      '<style>'
      // BUG-051：禁用原生文字选区 + 图片拖拽。桌面 WebView 上鼠标拖动会触发浏览器
      // 原生 image drag-and-drop / 文字选区，拖出一个半透明残影（用户称「秃瓢」）并
      // 抢走指针，让 swipe→onMangaTurn 哑火。查词走坐标式 DOM 读取（fushiSelection
      // 用 elementFromPoint + TreeWalker + createRange，不依赖 window.getSelection），
      // 故禁 user-select 不影响查词，反而让鼠标拖动变成干净的 swipe。
      // BUG-1701：touch-action 必须在**手势开始前**就是 none。浏览器在第一个
      // touchstart 那一刻就按当时的 touch-action 锁定原生手势；之后 pointermove 里的
      // preventDefault 按 Pointer Events 规范并不阻止滚动。默认值 auto 下，webtoon 的
      // 双指捏合会与原生二指 pan 同时进行（缩放和上下滚动一起发生），滚动一旦接管还会
      // 让浏览器取消指针序列、把捏合状态清掉——这就是「放大缩小跟上下滑动混了」。
      // 条漫例外（BUG-6960）：未放大时单指滚动交给浏览器的合成线程（跟手、惯性、
      // 高刷都是系统原生的），JS 在主线程 scrollBy 模拟永远追不上原生列表。捏合仍归 JS：
      // 第二指的触摸起点被 preventDefault，浏览器从那一刻起不再滚动（见 _nativeTouchScroll
      // 与「条漫捏合」一节）。放大后两轴平移归 JS，_applyCanvas 给 html 挂 data-js-pan 切回 none。
      'html,body{margin:0;padding:0;background:$backgroundCss;height:100%;'
      '${isWebtoon ? '' : 'touch-action:none;'}'
      '-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;}'
      // BUG-4927：文档级原生滚动条归文档自己管，不靠宿主 WebView 设置。
      // InAppWebViewSettings 的 vertical/horizontalScrollBarEnabled 只在 Android
      // 生效，Windows WebView2 用占位的经典滚动条（约 17px）：布局全是 100vw/100vh，
      // 一条竖条出现就让 100vw 比可见宽度多出条宽 → 横向溢出 → 横条又让 100vh
      // 溢出，四边滚动条互相撑出来（webtoon 内容一长就触发；spread 放大时
      // #manga-canvas 的 scale 也会把文档撑出可滚溢出）。
      // - 所有模式隐藏视口滚动条且不占位（scrollbar-width / ::-webkit-scrollbar）。
      // - 溢出只写在 html（视口传播）上；写到 body 会让 body 自成滚动容器，
      //   webtoon 的 window.scrollY 就失效了。
      // - spread：两轴位置都由 JS 的 PAN_X/PAN_Y 与 translateX 拥有，文档本身
      //   不得滚动 → overflow:hidden。
      // - webtoon：纵向归 window.scrollY（滚轮走原生竖滚），横向归 PAN_X →
      //   只关横向 overflow-x:hidden。
      'html{scrollbar-width:none;'
      '${isWebtoon ? 'overflow-x:hidden;touch-action:pan-x pan-y;' : 'overflow:hidden;'}}'
      '${isWebtoon ? 'html[data-js-pan]{touch-action:none;}' : ''}'
      '::-webkit-scrollbar{display:none;width:0;height:0;}'
      '$rootSizing'
      // BUG-1759：#manga-canvas / #manga-root **不得**在样式表里常驻
      // will-change:transform——Chromium 会把带该提示的层的栅格化尺度钉成只升不降，
      // 缩到 <100% 时合成器拿旧尺度纹理做无 mipmap 缩小，网点/线稿全是锯齿，放大
      // 跨过旧尺度才重栅格（用户实测「90% 糊、150% 才恢复」）。合成层提升改由 JS 的
      // _hintWillChange 在手势/动画期间临时挂、静止后摘除。
      '#manga-canvas{transform-origin:0 0;}'
      '.manga-page{position:relative;flex:0 0 auto;'
      'container-type:inline-size;overflow:hidden;}'
      // 气泡放大浮层（manga_bubble_zoom_js.dart）：里面是本页 .manga-page 的克隆，
      // 类名换成 .manga-zoom-page，所以页级 / 图片规则两边都要写。
      '.manga-zoom-page{overflow:hidden;}'
      '$reserveCss'
      // 浮层角上的按钮：左上「×」收起（manga_bubble_zoom_js.dart）、右上「⤢ 逐格读」
      // （manga_bubble_focus_js.dart）。外观按设计系统分 MD3 / Apple，见 [mangaMaterialBubbleZoomButtonCss]。
      '${(bubbleZoomButtonCss ?? mangaMaterialBubbleZoomButtonCss)(einkMode: preferences.einkMode, motionMs: bubbleZoomCloseMs)}'
      // 逐格读压暗：一个与当前气泡同大的透明洞，四周用超大 box-shadow 压暗。
      '.manga-focus-dim{position:fixed;pointer-events:none;z-index:5;border-radius:12px;'
      'outline:2px solid rgba(255,196,0,.9);}'
      '.manga-focus-dim-light{box-shadow:0 0 0 200vmax rgba(0,0,0,.28);}'
      '.manga-focus-dim-medium{box-shadow:0 0 0 200vmax rgba(0,0,0,.5);}'
      // 文字条 / 台词栏：气泡原 OCR 节点的克隆，去掉绝对定位改成行内横排。
      '.manga-text-strip{position:fixed;z-index:7;box-sizing:border-box;overflow:auto;'
      'touch-action:pan-y;line-height:1.5;'
      '${preferences.einkMode ? 'background:#fff;color:#000;border:0 solid #000;' : 'background:rgba(24,24,24,.94);color:#f4f4f4;'}}'
      '.manga-ts-strip{left:0;right:0;bottom:0;'
      'height:${_num(reserve.bottom)}px;padding:12px 16px;border-top-width:1px;}'
      '.manga-ts-panel{top:0;right:0;bottom:0;'
      'width:${_num(reserve.right)}px;padding:12px;border-left-width:1px;}'
      '.manga-text-strip .manga-zoom-page{position:static;overflow:visible;'
      'padding:6px 10px;border-radius:10px;margin:0 0 6px;}'
      '.manga-ts-panel .manga-zoom-page:hover{background:rgba(127,127,127,.18);}'
      '.manga-ts-panel .manga-ts-active{outline:2px solid rgba(255,196,0,.9);}'
      '.manga-text-strip .ocr-box{position:static;display:block;font-size:inherit;'
      'color:inherit;writing-mode:horizontal-tb;}'
      '.manga-text-strip .ocr-char{position:static;display:inline;color:inherit;'
      'overflow:visible;line-height:inherit;}'
      '.manga-ts-empty{opacity:.6;font-size:.7em;}'
      '.manga-page .ocr-box.manga-ts-current,.manga-page .ocr-box.manga-ts-hover'
      '{outline:3px solid rgba(255,196,0,.95);border-radius:4px;}'
      '.manga-page .ocr-box[data-ocr-frame].manga-ts-current,'
      '.manga-page .ocr-box[data-ocr-frame].manga-ts-hover{outline:none;}'
      '.manga-page .ocr-box[data-ocr-frame].manga-ts-current::before,'
      '.manga-page .ocr-box[data-ocr-frame].manga-ts-hover::before'
      '{outline:3px solid rgba(255,196,0,.95);}'
      '.manga-bubble-zoom{position:fixed;overflow:hidden;z-index:6;'
      'border-radius:16px;background:$backgroundCss;touch-action:none;'
      'transform-origin:50% 50%;'
      '${preferences.einkMode ? 'border:2px solid #000;' : 'box-shadow:0 10px 32px rgba(0,0,0,.45),0 0 0 1px rgba(255,255,255,.35);'}}'
      '.manga-page img,.manga-zoom-page img{display:block;width:100%;height:100%;'
      'object-fit:contain;-webkit-user-drag:none;user-drag:none;}'
      // 点对点上屏（_updateCrisp）：只在页图与屏幕像素 1:1 时由 JS 打上 data-crisp。
      '.manga-page img[data-crisp]{image-rendering:pixelated;}'
      // 全为恒等值时写 none：哪怕 invert(0)…saturate(1) 也会让每张页图走一次滤镜
      // 离屏渲染，长条漫的超高页图（数万像素高）会把滤镜面撑过纹理上限画成空白，
      // 滚动时逐帧重做滤镜也是卡顿的大头。
      '.manga-source img{filter:${mangaImageFilterIsIdentity(preferences) ? 'none' : mangaImageFilterCss(preferences)};}'
      // 取页失败的页：中央一个重试符号（点它 / 翻到它会重新请求，见 _retryPageImage）。
      '.manga-page[data-load-failed="1"] .manga-source::before{content:"\\21BB";'
      'position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);'
      'font:600 56px/1 sans-serif;color:#8888;pointer-events:none;}'
      '.manga-source::after{content:"";position:absolute;inset:0;pointer-events:none;'
      'background:${_escapeAttr(preferences.colorFilterColor)};'
      'opacity:${preferences.customColorFilter ? preferences.colorFilterOpacity.clamp(0, 100) / 100 : 0};}'
      '#manga-flash{position:fixed;inset:0;background:#fff;pointer-events:none;z-index:999;opacity:0;}'
      '#manga-mode-hint{position:fixed;left:16px;top:16px;padding:8px 12px;'
      'border-radius:8px;background:#fff;color:#111;z-index:8;pointer-events:none;font:14px sans-serif;}'
      '#manga-navigation-hint{position:fixed;inset:0;pointer-events:none;z-index:7;}'
      '#manga-navigation-hint span{position:absolute;box-sizing:border-box;border:1px solid #4673aa;'
      'background:rgba(80,140,220,.15);display:flex;align-items:center;justify-content:center;'
      'color:#4673aa;font:32px sans-serif;}'
      '.ocr-box{margin:0;padding:0;pointer-events:auto;}'
      // BUG-2481「显示识别范围」：body 挂 ocr-boxes-visible 时把每个 OCR 块的框
      // 画出来（外描边 + 淡底），字符级命中区用虚线，一眼能看出识别漏了哪块、
      // 框歪到哪。只改样式不改几何，命中判定与平时逐字节一致。
      '.ocr-boxes-visible .ocr-box{outline:2px solid rgba(255,64,64,.9);'
      'background:rgba(255,64,64,.12);}'
      '.ocr-boxes-visible .ocr-char{outline:1px dashed rgba(64,160,255,.7);}'
      // 漫画朗读：正在读的那句的全部块。不依赖 ocr-boxes-visible——识别框隐藏时
      // 也要看得见读到哪了；写在其后，识别框显示时以朗读高亮为准。
      '.ocr-box.manga-speaking{outline:3px solid rgba(255,170,0,.95);'
      'background:rgba(255,200,0,.28);border-radius:4px;}'
      // BUG-5308：斜排块（data-ocr-frame）的块框是轴对齐外接框，描边 / 底色改由
      // ::before 按 mangaBlockOrientedFrame 的有向矩形画，跟字格一起转。伪元素不吃
      // 指针事件，命中仍只由 .ocr-char 决定；文字条的克隆去掉了 data-ocr-frame
      // （static 排版，不画斜框）。
      '.ocr-box[data-ocr-frame]::before{content:"";position:absolute;'
      'left:var(--ocr-frame-l);top:var(--ocr-frame-t);'
      'width:var(--ocr-frame-w);height:var(--ocr-frame-h);'
      'transform:rotate(var(--ocr-frame-r));box-sizing:border-box;'
      'border-radius:4px;pointer-events:none;}'
      '.ocr-boxes-visible .ocr-box[data-ocr-frame],'
      '.ocr-box[data-ocr-frame].manga-speaking{outline:none;background:none;}'
      '.ocr-boxes-visible .ocr-box[data-ocr-frame]::before'
      '{outline:2px solid rgba(255,64,64,.9);background:rgba(255,64,64,.12);}'
      '.ocr-box[data-ocr-frame].manga-speaking::before'
      '{outline:3px solid rgba(255,170,0,.95);background:rgba(255,200,0,.28);}'
      // Character geometry is entirely explicit. Keep the common hit-layer
      // declarations in one rule instead of repeating them for every OCR
      // character: dense magazine pages can contain several thousand regions.
      '.ocr-char{position:absolute;display:block;overflow:hidden;'
      'color:transparent;pointer-events:auto;line-height:1;'
      'writing-mode:horizontal-tb;}'
      '$mouseTextSelectionCss'
      // BUG-2554：被查词高亮。命中层文字本身透明（画的是底下的页图），查词后
      // Dart 经 fushiSelection.highlightSelection 把命中的字符 Range 放进 CSS
      // Highlight `fushi-selection`；没有这条规则浏览器什么都不画，用户看不出
      // 自己查的是哪个字。半透明是为了不盖住页图上的原字。
      '::highlight(fushi-selection){background-color:rgba(255,196,0,0.45);}'
      // 没有 CSS Highlight API 的内核（Android System WebView < 105、
      // iOS/macOS WebKit < 17.2）走 highlightSelection 的降级分支：把命中字符
      // 包进 .fushi-dict-highlight span。缺这条规则时那一侧照样什么都不画。
      '.fushi-dict-highlight{background-color:rgba(255,196,0,0.45);}'
      '</style>$animCss</head>'
      '<body${showOcrBoxes ? ' class="ocr-boxes-visible"' : ''}>'
      '$body'
      '<div id="manga-flash"></div>'
      '${preferences.showReadingMode && readingModeLabel != null ? '<div id="manga-mode-hint">${_escapeHtml(readingModeLabel)}</div>' : ''}'
      '<script>$inlineSelectionJs</script>'
      '<script>'
      'window.__mangaDocumentGeneration=$documentGeneration;'
      '${_mangaGestureJs(isWebtoon: isWebtoon, rtl: rtl, currentSpread: currentSpread, restoreFraction: restoreFraction, zoomPercent: zoomPercent, restZoomPercent: restZoomPercent ?? zoomPercent, zoomMinPercent: zoomMinPercent, zoomMaxPercent: zoomMaxPercent, zoomSensitivity: zoomSensitivity, pageAnimation: pageAnimation, pageAnimationSpeed: pageAnimationSpeed, followDrag: followDrag, swipeSensitivity: swipeSensitivity, tapZonePaging: tapZonePaging, tapZoneLayout: tapZoneLayout, disableZoomOut: disableZoomOut, animateDoubleTap: animateDoubleTap, invertHorizontal: invertHorizontal, invertVertical: invertVertical, invertBoth: invertBoth, doubleTapAnimationMs: doubleTapAnimationMs, splitWidePages: splitWidePages, rotateWidePages: rotateWidePages, autoZoomWidePages: autoZoomWidePages, panWidePages: panWidePages, zoomStartPosition: zoomStartPosition, preferences: preferences, hoverKey: hoverKey, hoverKeyName: hoverKeyName ?? _mangaHoverKeyNameFor(hoverKey), hostHoverLookup: hostHoverLookup, cropBorders: cropBorders, scaleType: scaleType, longStripSidePadding: longStripSidePadding, isVerticalPaged: isVerticalPaged, enableMouseTextSelection: enableMouseTextSelection, fitImagesToDisplay: fitImagesToDisplay, spreadGutterPx: spreadGutterPx, bookRtl: spreadDirection == 'rtl', bubbleZoomOpenMs: bubbleZoomOpenMs, bubbleZoomCloseMs: bubbleZoomCloseMs, textStripLayout: textStripLayout, bubbleFocusLabel: bubbleFocusLabel, bubbleFocusResume: bubbleFocusResume, textStripEmptyLabel: textStripEmptyLabel, bubbleZoomCloseLabel: bubbleZoomCloseLabel)}'
      '$mangaDocumentReadySignalJs'
      '</script>'
      '</body></html>';
}

/// Whether [mangaImageFilterCss] would leave every pixel unchanged.
bool mangaImageFilterIsIdentity(MangaReaderPreferences preferences) =>
    !preferences.invertColors &&
    !preferences.grayscale &&
    !preferences.einkMode &&
    preferences.brightness.clamp(-100, 100) == 0 &&
    preferences.contrast.clamp(0, 200) == 100 &&
    preferences.saturation.clamp(0, 200) == 100;

/// CSS filters affect the bitmap only; OCR hit boxes retain their source geometry.
String mangaImageFilterCss(MangaReaderPreferences preferences) =>
    'invert(${preferences.invertColors ? 1 : 0}) '
    'grayscale(${preferences.grayscale || preferences.einkMode ? 1 : 0}) '
    'brightness(${(100 + preferences.brightness.clamp(-100, 100)) / 100}) '
    'contrast(${preferences.contrast.clamp(0, 200) / 100}) '
    'saturate(${preferences.saturation.clamp(0, 200) / 100})';

/// 页内输入（捏合 / 拖动平移 / 双击 / 滚轮）报给 Dart `onMangaUserActivity` 的最小
/// 间隔：只喂学习计时的空闲门，按手势事件节流，不逐帧过桥。必须远小于空闲门下限
/// （`PreferencesRepository.readingIdleTimeoutMinutesMin` = 1 分钟）。
const int kMangaActivityReportIntervalMs = 5000;

/// 内联手势机 + 翻页/滚动几何。一个 pointerdown/pointerup 对（消歧 tap vs swipe）+
/// webtoon 滚动监听 + spread 鼠标滚轮翻页（BUG-051）。tap 命中 `.ocr-box` → 选词
/// （单击查词路径）；Shift 悬停是第二条显式查词路径。tap 命中裸图或未完成 OCR 的
/// 区域时保持在阅读器内，不打开独立大图。
/// swipe（仅 spread）→ `onMangaTurn`。spread 鼠标 `wheel`：ZOOM<=1 → `onMangaTurn`
/// （桌面 swipe 等价物，overflow:hidden 视口下滚轮本是死操作；带 110ms 锁合并连发）；
/// ZOOM>1 → 页内平移优先，贴边后继续滚才翻页（BUG-1760）。webtoon 滚动
/// 节流 → `onMangaScroll`。viewport resize → `_reanchor` 把语义位置重投影成新视口
/// 的 px（BUG-1758）。`dragstart` 全程 preventDefault + CSS user-select/user-drag
/// 禁用，消除桌面拖动时的原生图片/选区残影（「秃瓢」）。手势阈值镜像 reader
/// （absDx>absDy 判 swipe，小位移判 tap）。spread translateX 在 `__mangaApplyTranslate`
/// 按 data-spread 测量。
/// 翻页动画统一缓动（CSS 过渡与 JS 逐帧滚动动画同一条曲线）。
const String kMangaPageTurnEasing = 'cubic-bezier(.2,.7,.2,1)';

/// 窗口文档自报就绪的 JS handler 名（BUG-5495，宿主见 `_markWindowReady`）。
const String kMangaDocumentReadyHandler = 'onMangaDocumentReady';

/// 窗口文档末尾的就绪信号：手势脚本与全部 `window.__manga*` 钩子装完后，立刻把本文档
/// 的 generation 报给宿主。
///
/// 不能只靠 `onLoadStop`：它跟着 load 事件走，要等首屏 eager 页图全部取完（Android
/// 上每张都经 `shouldInterceptRequest` 过一趟平台通道、再按显示宽度转码），慢的时候
/// 超过 10 秒，宿主的导航锁一直挂着，翻页全排在队里（反馈 eMhRJkkQOW / p8PxXVb-xH）。
/// 桥（`window.flutter_inappwebview`）在文档开始时注入；没注入上就不发，交给
/// `onLoadStop` 兜底。
const String mangaDocumentReadySignalJs =
    '(function(){var b=window.flutter_inappwebview;'
    'if(b&&typeof b.callHandler==="function")'
    'b.callHandler("$kMangaDocumentReadyHandler",window.__mangaDocumentGeneration);'
    '})();';

/// `#manga-root` 的过渡声明，由翻页动画效果与速度决定（JS 侧 `_rootTransitionDecl`
/// 是它的运行时镜像，设置变化时换掉 `#manga-anim-css` 的内容）。
///
/// `slide` = transform 过渡；`none` = 不声明过渡（瞬时翻页）；`fade` = 只过渡
/// opacity（淡出、瞬时位移、淡入各占半程，见 `_fadeTurn`）；`cover` = strip 本身瞬时
/// 定位，动的是克隆出来的覆盖层（见 `_coverTurn`），root 不声明过渡。
String _rootTransitionCss(
  MangaPageAnimation animation, [
  PageTurnAnimationSpeed speed = PageTurnAnimationSpeed.normal,
]) {
  switch (animation) {
    case PageTurnAnimation.none:
    case PageTurnAnimation.cover:
    // 卷页画在 Flutter 覆盖层（page_curl.dart），JS 只做瞬时落位。
    case PageTurnAnimation.curl:
      return '';
    case PageTurnAnimation.slide:
      return 'transition:transform ${speed.durationMs}ms $kMangaPageTurnEasing;';
    case PageTurnAnimation.fade:
      return 'transition:opacity ${(speed.durationMs / 2).round()}ms '
          '$kMangaPageTurnEasing;';
  }
}

String _mangaHoverKeyNameFor(String hoverKey) => switch (hoverKey) {
  'ctrlKey' => 'Control',
  'altKey' => 'Alt',
  'metaKey' => 'Meta',
  _ => 'Shift',
};

String _mangaGestureJs({
  String hoverKey = 'shiftKey',
  String? hoverKeyName,
  bool hostHoverLookup = false,
  required bool isWebtoon,
  required bool rtl,
  required int currentSpread,
  required double restoreFraction,
  required int zoomPercent,
  required int restZoomPercent,
  required int zoomMinPercent,
  required int zoomMaxPercent,
  required int zoomSensitivity,
  required MangaPageAnimation pageAnimation,
  PageTurnAnimationSpeed pageAnimationSpeed = PageTurnAnimationSpeed.normal,
  bool followDrag = kMangaPageTurnFollowDragDefault,
  double swipeSensitivity = kMangaSwipePageTurnSensitivityDefault,
  required bool tapZonePaging,
  required MangaTapZoneLayout tapZoneLayout,
  bool disableZoomOut = false,
  bool animateDoubleTap = true,
  bool invertHorizontal = false,
  bool invertVertical = false,
  bool invertBoth = false,
  int doubleTapAnimationMs = 300,
  bool splitWidePages = false,
  bool rotateWidePages = false,
  bool autoZoomWidePages = false,
  bool panWidePages = true,
  String zoomStartPosition = 'automatic',
  MangaReaderPreferences preferences = const MangaReaderPreferences(),
  bool cropBorders = false,
  MangaScaleType scaleType = MangaScaleType.fitScreen,
  int longStripSidePadding = 0,
  bool isVerticalPaged = false,
  bool enableMouseTextSelection = false,
  bool fitImagesToDisplay = false,
  double spreadGutterPx = 0,
  bool bookRtl = true,
  int bubbleZoomOpenMs = 325,
  int bubbleZoomCloseMs = 165,
  MangaTextStripLayout textStripLayout = MangaTextStripLayout.strip,
  String bubbleFocusLabel = '',
  String bubbleFocusResume = '',
  String textStripEmptyLabel = '',
  // 放大浮层左上角「×」收起按钮的无障碍名（拍板台 _5emrTFV1l）。
  String bubbleZoomCloseLabel = '',
}) {
  final ({double right, double bottom}) reserve = mangaTextStripReserve(
    preferences,
    textStripLayout,
  );
  // 点击翻页热区表 → JS 字面量 `[l,t,w,h,forward]` 的逗号串（外层中括号在模板里
  // 补）。几何与阅读方向镜像都在 Dart 侧算完（[mangaTapZones] 有单测），注入的脚本
  // 只负责遍历命中。webtoon 的 rtl 恒 false（长条漫没有开本方向），热区的
  // prev/next 在 JS 里换成滚动方向。
  final String tapZonesJs = <String>[
    for (final MangaTapZone z in mangaTapZones(
      tapZoneLayout,
      rtl: rtl,
      invertHorizontal: invertHorizontal,
      invertVertical: invertVertical,
      invertBoth: invertBoth,
    ))
      '[${_num(z.left)},${_num(z.top)},${_num(z.width)},${_num(z.height)},'
          '${z.forward}]',
  ].join(',');
  // RTL：strip 视觉镜像，但 DOM offsetLeft 仍是几何坐标；translateX 统一把目标跨页
  // 首页 offsetLeft 平移到视口左边缘（width=100vw 的视口里目标跨页正好填满）。
  return '''
(function(){
  function _bridge(){ return window.flutter_inappwebview; }
  // ── 学习计时空闲门的输入信号（所有者拍板：缩放 / 平移 / 双击缩放算在读）──
  // 放大后盯着一个跨页拖来拖去不翻页，此前时钟只在翻页 / 滚动落定时 touch，过了
  // 空闲阈值就停表。这里在捕获阶段看页内指针 / 滚轮输入（捏合、拖动平移、双击、
  // 滚轮缩放都在其中），按 Dart 常量 kMangaActivityReportIntervalMs 节流后报给 Dart 的
  // `onMangaUserActivity`（只 touch 空闲门，不碰位置 / 账本）。悬停的鼠标移动
  // （没按键）不算输入。节流远小于空闲门下限（1 分钟），不会误停表。
  var lastActivityReport = 0;
  function _reportReaderActivity(e){
    if (e.type === 'pointermove' && !e.buttons) return;
    var now = Date.now();
    if (now - lastActivityReport < $kMangaActivityReportIntervalMs) return;
    lastActivityReport = now;
    var b = _bridge(); if (b) b.callHandler('onMangaUserActivity');
  }
  ['pointerdown','pointermove','wheel'].forEach(function(type){
    document.addEventListener(type, _reportReaderActivity, {passive:true, capture:true});
  });
  // ── canvas zoom/pan ──
  var ZOOM_MIN = ${disableZoomOut ? 1.0 : zoomMinPercent / 100.0};
  var ZOOM_MAX = ${zoomMaxPercent / 100.0};
  // 反馈 EjyFnomM6w（墨水屏放大看句子后常缩过头 / 误翻页）的三项设置：
  // ZOOM_OUT_LIMIT  'fit_height' = 最多缩到整页高度撑满视口（见 _zoomFloor）；
  // QUICK_ZOOM_GESTURE 'double_tap' / 'two_finger_tap' = 一下缩回 QUICK_ZOOM_TARGET
  //   （'fit_height' / 'fit_width'，见 _quickZoom）；'off' = 双击照旧 100% ↔ 2×。
  var ZOOM_OUT_LIMIT = '${preferences.zoomOutLimit}';
  var QUICK_ZOOM_GESTURE = '${preferences.quickZoomGesture}';
  var QUICK_ZOOM_TARGET = '${preferences.quickZoomTarget}';
  // 灵敏度倍率（设置项，100% = 基准）。
  var ZOOM_SENS = ${zoomSensitivity / 100.0};
  var ZOOM = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN, ${zoomPercent / 100.0}));
  // 静止倍率（BUG-3634）：阅读器**自己**把页面放到的倍率——设置里的默认缩放、
  // 宽页切半 / 宽页自动放大的适配、分镜聚焦。用户捏合 / 双击 / Ctrl+滚轮 /
  // 右键菜单 ± 放大不改它。超出它就是「用户放大在看细节」，此时点左右热区
  // 不翻页（见 _onTap）。默认值必须来自偏好而不是 ZOOM：跨窗口重建文档时
  // ZOOM 带的是会话倍率，用它当基准会让放大态在重建后又能点翻页。
  var ZOOM_REST_DEFAULT = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN, ${restZoomPercent / 100.0}));
  var ZOOM_REST = ZOOM_REST_DEFAULT;
  function _userZoomedIn(){
    return ZOOM > Math.max(1, ZOOM_REST) + 0.01;
  }
  var SPLIT_WIDE = $splitWidePages;
  var ROTATE_WIDE = $rotateWidePages;
  // 阅读视口由 Flutter 整体旋转，页内仅处理宽页自动旋转。
  var AUTO_ZOOM_WIDE = $autoZoomWidePages;
  var PAN_WIDE = $panWidePages;
  var PAGE_HALF = 0;
  var SPLIT_ACTIVE = false;
  // 纵向位置的唯一拥有者（BUG-1701）：webtoon 是竖滚文档，纵向归 window.scrollY，
  // PAN_Y 恒 0；spread 是 100vh 定高、overflow:hidden 的视口，不滚动，纵向归 PAN_Y。
  // 此前两模式共用 PAN_Y 公式，于是 webtoon 每次缩放都额外把整条长图平移
  // innerHeight*(1-ZOOM)/2 —— 画面自己上下跳一截。IS_WEBTOON 必须在这里就绪：
  // 下面的 _recenterPan / _applyCanvas 在文档解析期就会跑。
  var IS_WEBTOON = $isWebtoon;
  // 文字条 / 台词栏让出的右边 / 底边（px）：页面按扣掉它们后的视口适配。
  var RESERVE_R = ${_num(reserve.right)}, RESERVE_B = ${_num(reserve.bottom)};
  // 纵向分页（pagedVertical）走 webtoon 的滚动桥，但相邻翻页要平滑滚动。
  var IS_VERTICAL_PAGED = $isVerticalPaged;
  // 折叠屏书本姿态的铰链缝（mangaWindowDocument 的 spreadGutterPx）：有缝时双页之间
  // 本就留空，_layoutSource 不做双页接缝的重叠。
  var SPREAD_GUTTER = ${spreadGutterPx > 0};
  var PAN_X = 0;
  var PAN_Y = 0;
  // One source transform owns image and OCR geometry. Crop bounds stay in
  // original pixels, so selection, background OCR and captures share a frame.
  // ── 页图按显示尺寸取图（BUG-4704）──
  // 每页要的源像素宽 = 原图宽 × 排版缩放（_layoutSource 算出的 CSS px / 源 px）×
  // devicePixelRatio × 缩放档，向上取整到 FIT_STEP（拦截器按档缓存，档太碎缓存就没用）。
  // 缩放档只给屏上那一页（跨页模式的当前跨页 / 条漫里与视口相交的页），1 / 2 / 4 / 8：
  // 放大看细节时换更高的档，清晰度不降；屏外的页恒取 1 档，预热的邻页不跟着放大。
  var FIT_IMAGES = $fitImagesToDisplay;
  // 视口可用（BUG-5938）：新建的 WebView 常在 Flutter 给它尺寸之前就解析文档，收起时也会
  // 缩成 0×0。0×0 下排版缩放 ≤ 0、每个跨页 0 宽叠在一处——此刻挂 src，loading="lazy" 认为
  // 整卷每页都在视口里，原图一次全取；等真实尺寸到了再按显示宽度把每页重取一遍。排版与挂图
  // 一律以它为闸：不可用时什么都不做，等第一次可用的 resize 再排（_layoutPagesWhenReady）。
  function _viewportReady(){
    return window.innerWidth > 0 && window.innerHeight > 0;
  }
  // 画质缩放（FIT_EXACT）：不取整档，按屏上**精确的物理像素宽**要图（屏上的页连 ZOOM 一起算），
  // 拿到的图与屏幕像素一一对应，再由 _updateCrisp 点对点上屏——画面只经过内核一次重采样。
  // URL 上带画质档（`fq=1` / `fq=g`）——响应由 URL 完全决定，切开关后 WebView 的 max-age 缓存
  // 不会把另一种缩放的图端回来。
  var FIT_EXACT = ${preferences.enhancedScaling};
  // 画质档预放大的上限（与 mangaEnhancedFitTarget 同一组常量）：超过它内核也只出封顶的图，
  // 放大到不同 ZOOM 不该各要一份内容相同、URL 不同的图（各转一遍、各占一格 LRU）。
  var FIT_MAX_UPSCALE = $kMangaEnhancedMaxUpscale;
  var FIT_MAX_PIXELS = $kMangaEnhancedMaxPixels;
  var FIT_STEP = 128;
  var FIT_HQ = '${_fitQualityQuery(preferences)}';
  // 文字感知 Gamma 校正：转码要用本页 OCR 文字框，URL 带上框签名（data-tb）。
  var FIT_TEXT_GAMMA = ${MangaFitQuality.fromPreferences(enhanced: preferences.enhancedScaling, gammaCorrect: preferences.gammaCorrectScaling) == MangaFitQuality.enhancedTextGamma};
  function _zoomTier(){
    if (!(ZOOM > 1.01)) return 1;
    return Math.min(8, Math.pow(2, Math.ceil(Math.log(ZOOM) / Math.LN2 - 1e-6)));
  }
  function _pageOnScreen(page){
    if (!IS_WEBTOON) return Number(page.getAttribute('data-spread')) === CURRENT;
    var r = page.getBoundingClientRect();
    return r.bottom > 0 && r.top < window.innerHeight;
  }
  // 预热窗口（BUG-5938 同族）：分页模式下当前跨页 ±WARM_RADIUS（_warmNeighbours 提成
  // eager 的那几页），长条模式下视口上下各一屏。窗口外已有画面的页转屏 / 改窗口大小后不换档，
  // 记成过期（__fitStale，计数 _staleFitPages），回到窗口里再换——不然转屏时
  // _scheduleRefit 给每张读过的页各发一张新档图，又是一波在途回复堆在 Java 堆里。
  var WARM_RADIUS = 2;
  var _staleFitPages = 0;
  function _pageInWarmWindow(page){
    if (IS_WEBTOON) {
      var r = page.getBoundingClientRect();
      var h = window.innerHeight;
      return r.bottom > -h && r.top < 2 * h;
    }
    return Math.abs(Number(page.getAttribute('data-spread')) - CURRENT) <= WARM_RADIUS;
  }
  function _fitWidthFor(page){
    var pw = Number(page.dataset.pw) || 0;
    var scale = page.__fitScale || 0;
    if (!(pw > 0) || !(scale > 0)) return 0;
    if (FIT_EXACT) {
      var sw = page.__srcScaleW || scale;
      var z = _pageOnScreen(page) && ZOOM > 0 ? ZOOM : 1;
      var exact = Math.round(pw * sw * (window.devicePixelRatio || 1) * z);
      var ph = Number(page.dataset.ph) || 0;
      var cap = pw * FIT_MAX_UPSCALE;
      if (ph > 0) cap = Math.min(cap, Math.floor(Math.sqrt(FIT_MAX_PIXELS * pw / ph)));
      return Math.max(1, Math.min(exact, cap));
    }
    var tier = _pageOnScreen(page) ? _zoomTier() : 1;
    var need = pw * scale * (window.devicePixelRatio || 1) * tier;
    return Math.ceil(need / FIT_STEP) * FIT_STEP;
  }
  // ── 点对点上屏（2026-12-01 用户反馈「比别的阅读器糊」）──
  // 页图像素与屏幕物理像素一一对应时（画质缩放按精确宽度要来的图，或原图正好同尺寸），给 <img>
  // 打 data-crisp → image-rendering:pixelated，最近邻采样在 1:1 下就是原样拷贝。不打的话
  // Chromium 在非整数 DPR（1.25 / 1.5 / 1.75 / 2.625）或带小数平移时仍按双线性重采样一遍，
  // 1 px 细节只剩 0%～44%（本机 Chromium 实测）；整数 DPR 下小数平移也一样。
  // 比例不是 1:1（缩放手势途中、放大超过预放大上限、在线直读的原图）就摘掉，交回平滑缩放，
  // 不出锯齿。判据只用已知几何（原图尺寸 × 排版缩放 × DPR × ZOOM）与 naturalWidth，不读布局。
  // 选择器挂在 .manga-page 下：气泡放大浮层的克隆改了类名，按自己的倍率照常平滑缩放。
  var _crispZoom = null;
  function _updateCrisp(page){
    var img = page.__crispImg || (page.__crispImg = page.querySelector('img'));
    if (!img) return;
    var ok = false;
    var nw = img.naturalWidth, nh = img.naturalHeight;
    var sw = page.__srcScaleW, sh = page.__srcScaleH;
    var pw = Number(page.dataset.pw) || 0, ph = Number(page.dataset.ph) || 0;
    if (img.complete && nw > 0 && nh > 0 && sw > 0 && sh > 0 && pw > 0 && ph > 0) {
      var k = (window.devicePixelRatio || 1) * ZOOM;
      ok = Math.abs(pw * sw * k - nw) <= 1 && Math.abs(ph * sh * k - nh) <= 1;
    }
    if (ok === (img.getAttribute('data-crisp') === '1')) return;
    if (ok) img.setAttribute('data-crisp', '1');
    else img.removeAttribute('data-crisp');
  }
  function _updateCrispAll(){
    _crispZoom = ZOOM;
    document.querySelectorAll('.manga-page').forEach(_updateCrisp);
  }
  function _isFittedImage(img){
    return (img.getAttribute('src') || '').indexOf('$kMangaFitQueryParam=') >= 0;
  }
  // 给页图挂 src（页图的 src 只由这里挂，HTML 里只有 data-src）。原图只在「没有可适配的
  // 宽度」时取：不降采样、尺寸还是占位值（在线直读没取到的页：按占位尺寸算的档是错的，先取
  // 原图、回填真实尺寸后再换档）、manga.json 没给尺寸。排版缩放还不知道（视口不可用 / 还没
  // 排版）不是取原图的理由——那正是 BUG-5938 整卷原图齐取的来路；这时什么都不挂，排版后
  // _layoutSource 会再调到这里。
  function _refitPage(page){
    if (!_viewportReady()) return;
    var img = page.querySelector('img');
    var base = img && img.getAttribute('data-src');
    if (!base || page.getAttribute('data-nofit') === '1') return;
    var next = base;
    if (FIT_IMAGES && page.getAttribute('data-fit-pending') !== '1' &&
        Number(page.dataset.pw) > 0) {
      var width = _fitWidthFor(page);
      if (!(width > 0)) return;
      next = base + (base.indexOf('?') < 0 ? '?' : '&') + '$kMangaFitQueryParam=' + width + FIT_HQ +
          (FIT_TEXT_GAMMA ? '&$kMangaFitTextBoxQueryParam=' + (page.getAttribute('data-tb') || '0') : '');
    }
    // 预热窗口外、已经有画面的页不换档（BUG-5938 同族）：只记一笔过期，等它回到窗口里
    // （翻页的 _warmNeighbours / 长条滚动）再换。浏览器对显示过的页图不再懒加载，改它的
    // src 会立刻去取：读过一百页后转屏，每张读过的页都会各取一张新档图。
    var stale = !_pageInWarmWindow(page) && img.naturalWidth > 0 &&
        !!img.getAttribute('src') && img.getAttribute('src') !== next;
    if (stale !== !!page.__fitStale) {
      page.__fitStale = stale;
      _staleFitPages += stale ? 1 : -1;
    }
    if (stale) return;
    _swapPageSrc(img, next);
  }
  // 换掉正在显示的页图（BUG-5351）：缩放档变了（双击放大 / 缩回后 200ms 的 _scheduleRefit）
  // 就要换 `fit=` 档。旧实现直接改在屏 <img decoding="async"> 的 src——新图到货后
  // Chromium 先合成一帧「图还没解码」的画面（async 图不阻塞光栅），整页露出底色，
  // 录屏里就是放大 / 缩回落定后黑屏闪一帧。改为先在离屏 Image 上取图并 decode()，
  // 解码好再换 src，并把这张在屏图改成同步解码：换上去的那一帧光栅等解码结果，旧画面
  // 留到新图能画为止。还没有画面的页（首次挂 src）照旧直接设、照旧异步解码。
  // 换图途中又要别的档：只认最后一次（__pendingSrc），过时的预取到货后丢弃。
  function _swapPageSrc(img, next){
    var current = img.getAttribute('src');
    if (current === next) { img.__pendingSrc = null; return; }
    if (!current || !img.complete || !(img.naturalWidth > 0) || typeof Image !== 'function') {
      img.__pendingSrc = null;
      img.setAttribute('src', next);
      return;
    }
    if (img.__pendingSrc === next) return;
    img.__pendingSrc = next;
    var pre = new Image();
    pre.src = next;
    var swap = function(){
      if (img.__pendingSrc !== next) return;
      img.__pendingSrc = null;
      img.decoding = 'sync';
      img.setAttribute('src', next);
    };
    // 预取失败也照换：在屏图的 error 监听负责打失败标记 / 回退原图（data-nofit）。
    if (pre.decode) pre.decode().then(swap, swap);
    else { pre.onload = swap; pre.onerror = swap; }
  }
  var _refitTimer = null;
  function _scheduleRefit(){
    if (!FIT_IMAGES) return;
    if (_refitTimer) clearTimeout(_refitTimer);
    _refitTimer = setTimeout(function(){
      _refitTimer = null;
      document.querySelectorAll('.manga-page').forEach(_refitPage);
    }, 200);
  }
  function _layoutSource(page){
    _layoutSourceBox(page);
    _refitPage(page);
  }
  // 一页「显示出来」的朝向与宽高（原图像素单位），全文只在这里算一次：裁边取 __crop，
  // 圈数由宽页自动旋转决定，奇数圈宽高对调。排版盒子（_layoutSourceBox）
  // 与「是不是宽页」（_pageIsWide → 宽页分半 / 自动放大 / 平移开关）都读它，不各自去读
  // data-pw / data-ph：按原图判断的话，转了 90° / 270° 的页朝向正好相反。
  var WIDE_PAGE_RATIO = 1.15;
  function _pageDisplayBox(page){
    var pw = Number(page.dataset.pw), ph = Number(page.dataset.ph);
    var crop = page.__crop || {x:0,y:0,width:pw,height:ph};
    var turns = (ROTATE_WIDE && crop.width > crop.height * WIDE_PAGE_RATIO ? 1 : 0);
    var rotated = turns % 2 === 1;
    return {crop: crop, turns: turns, rotated: rotated,
        width: rotated ? crop.height : crop.width,
        height: rotated ? crop.width : crop.height};
  }
  function _pageIsWide(page){
    var box = _pageDisplayBox(page);
    return box.width > box.height * WIDE_PAGE_RATIO;
  }
  // 只排版、不换图（manga-22）：拖窗口边框时 resize 一秒几十次，逐次换 `fit=` 档会
  // 让已加载的页每跨过一个 128 px 档就排一次整张转码，旧档请求也不会被丢弃。
  // resize 路径只重排盒子，换图交给 200 ms 合并的 _scheduleRefit，停手后只取最终档。
  function _layoutSourceBox(page){
    // 0×0 视口排出来的盒子是 0 宽（BUG-5938）：不排，保留上一次可用视口下的排版。
    if (!_viewportReady()) return;
    var box = _pageDisplayBox(page);
    var crop = box.crop, turns = box.turns, rotated = box.rotated;
    page.__turns = turns;
    var vw = box.width, vh = box.height;
    var slots = Number(page.dataset.spreadPages) || 1;
    var maxW = (window.innerWidth - RESERVE_R) / slots;
    var maxH = window.innerHeight - RESERVE_B;
    var sx = maxW / vw, sy = maxH / vh;
    var fit = Math.min(sx, sy);
    if (IS_WEBTOON) fit = (window.innerWidth - RESERVE_R) * ${1 - longStripSidePadding.clamp(0, 24) * 2 / 100} / vw;
    else if ('${scaleType.key}' === 'fit_width') fit = sx;
    else if ('${scaleType.key}' === 'fit_height') fit = sy;
    else if ('${scaleType.key}' === 'original') fit = 1;
    var scaleX = fit, scaleY = fit;
    if (!IS_WEBTOON && '${scaleType.key}' === 'stretch') { scaleX = sx; scaleY = sy; }
    // 长条漫页缝：页高按宽度比例算出来是小数像素，页与页的交界落在物理像素中间，
    // 两张图的边缘各被抗锯齿掉半个像素，底色从缝里透出来——就是那条横贯的黑线。
    // 页高对齐到物理像素，并让无间距的后一页向上压住前一页一个物理像素：滚动偏移
    // 是小数时交界仍会落在像素中间，有这一像素的重叠，底色就永远透不出来。
    if (IS_WEBTOON && !IS_VERTICAL_PAGED && !rotated) {
      var dpr = window.devicePixelRatio || 1;
      scaleY = Math.max(1, Math.round(vh * scaleY * dpr)) / dpr / vh;
      var prevPage = page.previousElementSibling;
      var gapped = prevPage &&
          parseFloat(getComputedStyle(prevPage).marginBottom) > 0;
      page.style.marginTop = prevPage && !gapped ? (-1 / dpr) + 'px' : '';
    }
    // 双页接缝同理（BUG-4739）：两页并排居中，页宽是小数像素，交界落在物理像素
    // 中间，跨页中间透出一条竖缝。页宽对齐到物理像素，并让跨页里 DOM 靠后的那页
    // 向对面页压一个物理像素——margin-inline-start 跟着 .manga-spread 的 direction
    // 走，RTL / LTR 都朝向对面页。居中偏移本身可能是小数，有这一像素的重叠，交界
    // 两侧的像素总有一张图整格盖住。折叠屏铰链缝是有意留空的，不压。
    if (!IS_WEBTOON && slots === 2) {
      var dprX = window.devicePixelRatio || 1;
      scaleX = Math.max(1, Math.round(vw * scaleX * dprX)) / dprX / vw;
      var facing = page.previousElementSibling;
      page.style.marginInlineStart =
          facing && !SPREAD_GUTTER ? (-1 / dprX) + 'px' : '';
    }
    page.style.width = (vw * scaleX) + 'px';
    page.style.height = (vh * scaleY) + 'px';
    page.__fitScale = Math.max(scaleX, scaleY);
    // 原图宽 / 高两条边各自的排版缩放（旋转时对调），_fitWidthFor 与 _updateCrisp 用。
    page.__srcScaleW = rotated ? scaleY : scaleX;
    page.__srcScaleH = rotated ? scaleX : scaleY;
    _updateCrisp(page);
    // A short vertical page keeps its true hit-test frame. Empty space between
    // pages supplies the viewport-sized paging step without stretching OCR.
    if($isVerticalPaged) page.style.marginBottom=Math.max(${preferences.showPageGaps ? 12 : 0},maxH-vh*scaleY)+'px';
    page.style.maxWidth = 'none'; page.style.maxHeight = 'none';
    var source = page.querySelector('.manga-source');
    if (!source) return;
    source.style.inset = 'auto'; source.style.left = '0'; source.style.top = '0';
    // Source layout stays proportional to original pixels; cqi text sizing and
    // normalized OCR boxes use this container rather than the cropped frame.
    // 位图元素本身保持原图尺寸（裁边与旋转都在下面的矩阵里）。
    source.style.width = Number(page.dataset.pw) + 'px';
    source.style.height = Number(page.dataset.ph) + 'px';
    source.style.transformOrigin = '0 0';
    // 顺时针 turns 个四分之一圈；scaleX / scaleY 是显示框两条边各自的缩放。
    source.style.transform = turns === 1
      ? 'matrix(0,'+scaleY+','+(-scaleX)+',0,'+
          ((crop.y+crop.height)*scaleX)+','+(-crop.x*scaleY)+')'
      : turns === 2
      ? 'matrix('+(-scaleX)+',0,0,'+(-scaleY)+','+
          ((crop.x+crop.width)*scaleX)+','+((crop.y+crop.height)*scaleY)+')'
      : turns === 3
      ? 'matrix(0,'+(-scaleY)+','+scaleX+',0,'+
          (-crop.y*scaleX)+','+((crop.x+crop.width)*scaleY)+')'
      : 'matrix('+scaleX+',0,0,'+scaleY+','+(-crop.x*scaleX)+','+(-crop.y*scaleY)+')';
  }
  function _inspectSource(page){
    var img = page.querySelector('img');
    if (!img || !img.complete || !img.naturalWidth) return;
    if ($cropBorders || ${preferences.automaticBackground && !preferences.einkMode}) {
      try {
        var canvas = document.createElement('canvas');
        var ratio = Math.min(1, 512 / Math.max(img.naturalWidth,img.naturalHeight));
        canvas.width = Math.max(1,Math.round(img.naturalWidth*ratio));
        canvas.height = Math.max(1,Math.round(img.naturalHeight*ratio));
        var ctx = canvas.getContext('2d', {willReadFrequently:true});
        ctx.drawImage(img,0,0,canvas.width,canvas.height);
        var pixels = ctx.getImageData(0,0,canvas.width,canvas.height).data;
        // Median corner luminance tolerates page numbers or art in one corner.
        var corners = [0,(canvas.width-1)*4,(canvas.height-1)*canvas.width*4,(canvas.width*canvas.height-1)*4];
        var luminance = corners.map(function(i){return (pixels[i]+pixels[i+1]+pixels[i+2])/3;}).sort(function(a,b){return a-b;});
        var background = (luminance[1]+luminance[2])/2;
        page.__background = background > 128 ? '#fff' : '#000';
        if ($cropBorders) {
          var minX=canvas.width,minY=canvas.height,maxX=-1,maxY=-1;
          for(var y=0;y<canvas.height;y++) for(var x=0;x<canvas.width;x++) {
            var i=(y*canvas.width+x)*4;
            if (Math.abs((pixels[i]+pixels[i+1]+pixels[i+2])/3-background)>35) {
              minX=Math.min(minX,x);maxX=Math.max(maxX,x);minY=Math.min(minY,y);maxY=Math.max(maxY,y);
            }
          }
          // Keep a pixel margin and reject uniform images: blank pages must
          // remain full size, rather than collapsing to an empty rectangle.
          if(maxX>minX && maxY>minY) {
            minX=Math.max(0,minX-1);minY=Math.max(0,minY-1);
            maxX=Math.min(canvas.width,maxX+2);maxY=Math.min(canvas.height,maxY+2);
            page.__crop={x:minX/canvas.width*Number(page.dataset.pw),y:minY/canvas.height*Number(page.dataset.ph),
              width:(maxX-minX)/canvas.width*Number(page.dataset.pw),height:(maxY-minY)/canvas.height*Number(page.dataset.ph)};
          }
        }
      } catch(error) {
        // Cross-origin images without CORS remain readable at their full size.
        // Report the unsupported pixel operation; never hide an unreadable page.
        var bridge=_bridge();
        if(bridge) bridge.callHandler('onMangaImageTransformUnavailable', String(error.name || 'pixel_read_failed'));
      }
    }
    _layoutSource(page);
    _updateAutomaticBackground();
  }
  function _updateAutomaticBackground(){
    if (!${preferences.automaticBackground && !preferences.einkMode}) return;
    var page=document.querySelector('.manga-page[data-spread="'+CURRENT+'"]');
    if(page && page.__background) {
      document.body.style.background=page.__background;
      document.documentElement.style.background=page.__background;
    }
  }
  // 首次排版 + 挂图（BUG-5938）：视口可用才做；文档按 0×0 解析时推迟到第一次可用的
  // resize，届时立刻排、立刻挂当前页的图（不走 200 ms 合并），loading="lazy" 也才按真实
  // 视口判远近。返回是否刚做了首排。
  var _pagesLaidOut = false;
  // 条漫的页高只由视口宽决定：只有高度变了（固定工具栏显隐、系统栏）时排版与 scrollY 都仍然
  // 正确，不重排、不重投影——重投影用的是节流上报的旧位置，滚动途中会把画面往回拽一截。
  var _layoutWidth = 0, _resizeNeedsAnchor = true;
  function _layoutPagesWhenReady(){
    if (_pagesLaidOut || !_viewportReady()) return false;
    _pagesLaidOut = true;
    _layoutWidth = window.innerWidth;
    document.querySelectorAll('.manga-page').forEach(_layoutSource);
    return true;
  }
  _layoutPagesWhenReady();
  window.addEventListener('resize',function(){
    // 缩成 0×0（WebView 被收起 / 还没给尺寸）：保留现有排版与页图，不按 0 宽换档。
    if (!_viewportReady()) { _resizeNeedsAnchor = true; return; }
    if (_layoutPagesWhenReady()) {
      _resizeNeedsAnchor = true;
      _applyWidePolicy();
      return;
    }
    if (IS_WEBTOON && !IS_VERTICAL_PAGED && window.innerWidth === _layoutWidth) return;
    _layoutWidth = window.innerWidth;
    _resizeNeedsAnchor = true;
    document.querySelectorAll('.manga-page').forEach(_layoutSourceBox);
    _applyWidePolicy();
    _scheduleRefit();
  });
  function _recenterPan(){
    PAN_X = window.innerWidth * (1 - ZOOM) / 2;
    PAN_Y = IS_WEBTOON ? 0 : window.innerHeight * (1 - ZOOM) / 2;
  }
  function _currentPageIsWide(){
    var page = document.querySelector('.manga-page[data-spread="'+CURRENT+'"]');
    return !!page && _pageIsWide(page);
  }
  // 宽页分半只在页没被转过时做。_applyWidePolicy 与
  // __mangaTurnWithinPage 共用这一条，两边不会对「这页分不分」各有一套答案。
  function _currentPageSplits(){
    return SPLIT_WIDE && !ROTATE_WIDE && !IS_WEBTOON && _currentPageIsWide();
  }
  // 宽页自动放大的记账：{from: 放大前倍率, to: 自动放大到的倍率}，null = 没在放大。
  var AUTO_ZOOM = null;
  // 快速缩回落定的倍率（适应页宽 / 页高）；null = 没有持有。之后任何缩放改动都让
  // ZOOM 不再等于它，换页时据此判断「整页适配仍是读者当前的状态」。
  var QUICK_FIT_ZOOM = null;
  function _applyWidePolicy(){
    if (_currentPageSplits()) { _applyPageHalf(); return; }
    // 快速缩回落定的整页状态跨页保持（见 _resetZoomForNewPage）：静止倍率跟着它，
    // 否则新页上的适应倍率会被当成「放大看细节」，点热区翻不了页。
    ZOOM_REST = QUICK_FIT_ZOOM !== null
        ? Math.max(ZOOM_REST_DEFAULT, QUICK_FIT_ZOOM) : ZOOM_REST_DEFAULT;
    if(SPLIT_ACTIVE){
      SPLIT_ACTIVE=false;
      // 离开切半的宽页回默认缩放；不用文档初值 zoomPercent——那是重建文档时带的
      // 会话倍率，可能是上一页残留的放大。
      ZOOM=ZOOM_REST_DEFAULT;
      _recenterPan();_applyCanvas();
    }
    var autoWide = AUTO_ZOOM_WIDE && _currentPageIsWide();
    // 宽页自动放大只属于那一页：翻离时倍率仍是自动放大的值（用户没再动过）就
    // 还原。此前放大会一直带到后面的普通页上，把它们裁掉，而且静止倍率回到
    // 默认后，这份残留会被当成「用户放大」，点热区翻不了页。
    if (AUTO_ZOOM && !autoWide) {
      if (Math.abs(ZOOM - AUTO_ZOOM.to) < 0.0005) {
        ZOOM = AUTO_ZOOM.from;
        if (ZOOM <= 1) { _recenterPan(); } else { _clampPan(); }
        _applyCanvas();
      }
      AUTO_ZOOM = null;
    }
    if (!autoWide) return;
    var page = document.querySelector('.manga-page[data-spread="'+CURRENT+'"]');
    if (!page || !(page.offsetWidth > 0)) return;
    var fitWide = Math.min(ZOOM_MAX, window.innerWidth / page.offsetWidth);
    ZOOM_REST = Math.max(ZOOM_REST, fitWide);
    if (fitWide > ZOOM) {
      if (AUTO_ZOOM) { AUTO_ZOOM.to = fitWide; } else { AUTO_ZOOM = {from: ZOOM, to: fitWide}; }
      ZOOM = fitWide;
    }
    _clampPan();
    _applyCanvas();
  }
  function _applyPageHalf(){
    var page=document.querySelector('.manga-page[data-spread="'+CURRENT+'"]');
    var spread=page && page.closest('.manga-spread');
    if(!page || !spread) return;
    SPLIT_ACTIVE=true;
    var physicalHalf=$rtl ? 1-PAGE_HALF : PAGE_HALF;
    // Height-constrained landscape windows leave side gutters after fitting a
    // half page. Clip the other half instead of letting it show in that space.
    // The full source frame remains intact for OCR/capture coordinate mapping.
    page.style.clipPath=physicalHalf===0 ? 'inset(0 50% 0 0)' : 'inset(0 0 0 50%)';
    var halfWidth=page.offsetWidth/2;
    ZOOM=_clampZoom(Math.min(window.innerWidth/halfWidth,window.innerHeight/page.offsetHeight));
    ZOOM_REST=ZOOM;
    var pageLeft=page.offsetLeft-spread.offsetLeft;
    PAN_X=(window.innerWidth-halfWidth*ZOOM)/2-(pageLeft+physicalHalf*halfWidth)*ZOOM;
    PAN_Y=(window.innerHeight-page.offsetHeight*ZOOM)/2-page.offsetTop*ZOOM;
    _applyCanvas();
  }
  // 起始平移：页面从哪一侧开始看（设置「缩放起始位置」）。文档加载与换页复位共用。
  function _applyStartPan(){
    _recenterPan();
    if (!IS_WEBTOON && '$zoomStartPosition' === 'left') PAN_X = 0;
    if (!IS_WEBTOON && '$zoomStartPosition' === 'right') PAN_X = window.innerWidth * (1 - ZOOM);
  }
  // 换页复位（反馈 8HxGrnNy3x，所有者定为默认行为、无开关）：翻到另一跨页时，
  // 用户捏合 / 双击 / 滚轮 / 右键菜单带出的倍率与平移不跟到新页，回到默认缩放 +
  // 起始位置。宽页切半 / 宽页自动放大随后由 _applyWidePolicy 按新页重新套用。
  // 倍率变了才回报 Dart：会话倍率 _zoomPercent 是重建文档时的初值，不同步的话
  // 下次跨窗口重建又把放大带回来。
  //
  // 例外：倍率是「快速缩回」落定的适应页宽 / 页高（反馈 EjyFnomM6w，持续的阅读
  // 状态）且之后没再动过缩放时，按新页重新适应，不打回默认——两条反馈各管各的：
  // 捏合出来的放大不跟页，选定的整页适配跟页。复位落点同样受缩小下限约束。
  // target 是将要显示的跨页：调用点在 CURRENT 更新之前，适配要量新页。
  function _resetZoomForNewPage(target){
    _cancelDoubleTapZoom();
    var before = ZOOM;
    var keepFit = QUICK_FIT_ZOOM !== null && Math.abs(ZOOM - QUICK_FIT_ZOOM) < 0.01;
    QUICK_FIT_ZOOM = null;
    ZOOM = _clampZoom(ZOOM_REST_DEFAULT);
    if (keepFit) {
      var fit = _fitZoomFor(QUICK_ZOOM_TARGET, _contentLocalRect(target));
      if (fit > 0 && isFinite(fit)) { ZOOM = _clampZoom(fit); QUICK_FIT_ZOOM = ZOOM; }
    }
    ZOOM_REST = Math.max(ZOOM_REST_DEFAULT, ZOOM);
    AUTO_ZOOM = null;
    _applyStartPan();
    _applyCanvas();
    if (Math.abs(ZOOM - before) <= 0.0005) return;
    var b = _bridge();
    if (b) b.callHandler('onMangaZoomChanged', Math.round(ZOOM * 100));
  }
  _applyStartPan();
  var rightDrag = null;
  // ── 临时合成层提升（BUG-1759）──
  // will-change:transform 一旦常驻，Chromium 就把该层的栅格化尺度钉成只升不降：
  // 缩小后合成器拿旧尺度纹理做无 mipmap 缩小 → 锯齿；放大跨过旧尺度才重栅格。
  // 改为手势/动画期间临时挂（合成器快路径不变），最后一次变换后摘掉 → 层降级，
  // 内容按当前 ZOOM 重栅格，静止画面在任何倍率下都清晰。
  function _hintWillChange(el, ms){
    if (!el) return;
    el.style.willChange = 'transform';
    if (el.__wcTimer) clearTimeout(el.__wcTimer);
    el.__wcTimer = setTimeout(function(){
      el.__wcTimer = null;
      el.style.willChange = '';
    }, ms);
  }
  function _applyCanvas(){
    // 缩放 / 平移 / 重投影后气泡放大浮层失去锚点：立即收起。
    if (typeof _bzViewportChanged === 'function') _bzViewportChanged();
    if (typeof _reportViewportIfZoomed === 'function') _reportViewportIfZoomed();
    var canvas = document.getElementById('manga-canvas');
    if (!canvas) return;
    _scheduleRefit();
    if (IS_WEBTOON) document.documentElement.toggleAttribute('data-js-pan', !_nativeTouchScroll());
    // ZOOM 一变，屏上页图就不再 1:1：立刻摘掉点对点（不然手势途中最近邻缩放出锯齿），
    // 新档的图到货后由 load 监听重新判。
    if (ZOOM !== _crispZoom) _updateCrispAll();
    _hintWillChange(canvas, 200);
    canvas.style.transform =
      'translate(' + PAN_X + 'px,' + PAN_Y + 'px) scale(' + ZOOM + ')';
  }
  // 触屏单指滚动此刻是否归浏览器（条漫未放大）。CSS 的 touch-action 与下面所有「JS 要不要
  // 自己滚」的分支都只问这一处，两边不会对「谁在滚」各有一套答案。
  function _nativeTouchScroll(){
    return IS_WEBTOON && !(ZOOM > 1);
  }
  function _clampZoom(z){
    return Math.min(ZOOM_MAX, Math.max(_zoomFloor(), z));
  }
  // 当前跨页内容（一页或两页）在 #manga-canvas 本地坐标里的外接框（未乘 ZOOM）。
  // 用 getBoundingClientRect 而不是 offset* 现算：旋转宽页、裁边、跨页平移都已
  // 落进去，屏幕坐标减平移再除倍率就是本地坐标。没有可见页时返回 null。
  function _contentLocalRect(spread){
    if (spread === undefined) spread = CURRENT;
    var pages = document.querySelectorAll('.manga-page[data-spread="'+spread+'"]');
    var l = Infinity, t = Infinity, r = -Infinity, b = -Infinity;
    for (var i = 0; i < pages.length; i++) {
      var rc = pages[i].getBoundingClientRect();
      if (!(rc.width > 0 && rc.height > 0)) continue;
      l = Math.min(l, rc.left); t = Math.min(t, rc.top);
      r = Math.max(r, rc.right); b = Math.max(b, rc.bottom);
    }
    if (!(r > l && b > t) || !(ZOOM > 0)) return null;
    return {l: (l - PAN_X) / ZOOM, t: (t - PAN_Y) / ZOOM,
            r: (r - PAN_X) / ZOOM, b: (b - PAN_Y) / ZOOM};
  }
  // 让当前跨页沿 axis（'fit_height' / 'fit_width'）正好撑满视口的倍率；算不出时 0。
  function _fitZoomFor(axis, rect){
    rect = rect || _contentLocalRect();
    if (!rect) return 0;
    return axis === 'fit_width'
        ? (window.innerWidth || 0) / (rect.r - rect.l)
        : (window.innerHeight || 0) / (rect.b - rect.t);
  }
  // 缩小下限：设置里的最小倍率；「最多缩到适应页高」时再抬到页高撑满视口的倍率。
  // 只抬到 1 为止——页面在默认适配下已经比视口矮（宽页 / 横屏）时，下限就是默认
  // 适配本身，不为凑页高把页面强行放大裁掉两边。条漫没有「一页」，不设。
  function _zoomFloor(){
    if (ZOOM_OUT_LIMIT !== 'fit_height' || IS_WEBTOON) return ZOOM_MIN;
    var fit = _fitZoomFor('fit_height');
    if (!(fit > 0) || !isFinite(fit)) return ZOOM_MIN;
    return Math.max(ZOOM_MIN, Math.min(1, ZOOM_MAX, fit));
  }
  // 以 (ax, ay) 屏幕点为锚缩放到 next：锚点下的图像内容保持不动。缩到 <=1 时回中，
  // 因为此时整页已完全放得下，任何残留平移都只是把页面推出视口。
  function _zoomAbout(next, ax, ay, silent){
    next = _clampZoom(next);
    if (Math.abs(next - ZOOM) < 0.0005) return false;
    // localX/localY 是锚点所指内容的**布局坐标**（未经 scale）。webtoon 的纵向屏幕
    // 坐标是 layout*ZOOM - scrollY，故补偿写回 scrollY；spread 是 layout*ZOOM + PAN_Y。
    var localX = (ax - PAN_X) / ZOOM;
    var localY = (IS_WEBTOON ? window.scrollY + ay : ay - PAN_Y) / ZOOM;
    ZOOM = next;
    PAN_X = ax - localX * ZOOM;
    PAN_Y = IS_WEBTOON ? 0 : ay - localY * ZOOM;
    // 缩到 <=1 时横向回中：整页已放得下，残留平移只会把页面推出视口。
    // webtoon 纵向不回中（内容仍长于视口），由紧随其后的 scrollTo 保住锚点。
    if (ZOOM <= 1) _recenterPan();
    _applyCanvas();
    if (IS_WEBTOON) _zoomAnchorScrollTo(Math.max(0, localY * ZOOM - ay));
    var b = _bridge();
    if (b && !silent) b.callHandler('onMangaZoomChanged', Math.round(ZOOM * 100));
    return true;
  }
  // 条漫缩放的锚点回写：以手指 / 视口顶部为锚缩放时，靠改 scrollY 让锚点下的内容
  // 不动。这次滚动是缩放的一部分，不是读者在滚条漫——滚动收起界面的监听（见
  // lastReaderScroll）按「按下后 1200ms 内的滚动 = 用户滚动」判，旧实现把它当成
  // 用户滚动回报 onMangaReaderHide：双击放大（scrollY 变大）收起界面、双击缩回
  // （scrollY 变小）把界面弹出来，捏合同理（反馈 P2jQzOBBag 排查）。回写后把那条
  // 监听的基线同步到新位置，这段位移就不计入用户滚动距离。
  function _zoomAnchorScrollTo(y){
    _programScrollTo(y);
  }
  // 阅读器自己发起的滚动（跳页 / 有声跟随翻页 / 朗读露出句子 / 分镜聚焦 / 自动滚动）：
  // 滚完把「滚动收起界面」监听的基线同步到新位置，这段位移不算读者在滚。否则它落在
  // 一次点击后的 1200ms 用户输入窗口里（点「阅读模式」切条漫、点播放条），就被当成
  // 用户滚动回报 onMangaReaderHide（反馈 Yh8ukM6J_i）。
  function _syncReaderScrollBaseline(){
    lastReaderScroll = window.scrollY;
  }
  // JS 自己滚一小步（放大态拖动 / 惯性 / 触控板 / 自动滚动）的唯一入口。scrollBy 的落点按像素
  // 取整（Chromium 是物理像素，WebKit 是 CSS 像素）：每帧零点几像素的步子要么整段丢掉、要么
  // 被放大，慢拖不跟手、自动滚动速度不对。按实际位移读回，没落地的余量并进下一步；余量不超过
  // 一像素，撞到头尾时不会攒下一段反向死区。
  var _scrollResidual = 0;
  function _scrollByExact(dy){
    var want = dy + _scrollResidual, before = window.scrollY;
    window.scrollBy(0, want);
    _scrollResidual = Math.max(-1, Math.min(1, want - (window.scrollY - before)));
  }
  function _programScrollTo(y){
    window.scrollTo(0, y);
    _syncReaderScrollBaseline();
  }
  var doubleTapZoomFrame=null;
  function _cancelDoubleTapZoom(){
    if(doubleTapZoomFrame!==null){cancelAnimationFrame(doubleTapZoomFrame);doubleTapZoomFrame=null;}
  }
  // 缩放落定后的平移（BUG-5351）：以 (ax, ay) 为锚缩放到 target 的终态。<=1 时回中，
  // >1 时钳进合法区间（与 _zoomAbout / _clampPan 同一条规则）。y 是「纵向内容偏移」：
  // spread 是 PAN_Y；webtoon 纵向归 scrollY，这里给 -scrollY，与 PAN_Y 同号同义。
  function _zoomEndPan(target, ax, ay){
    var vw = window.innerWidth, vh = window.innerHeight;
    var y0 = IS_WEBTOON ? -window.scrollY : PAN_Y;
    var x = target <= 1 ? vw * (1 - target) / 2 : ax - (ax - PAN_X) / ZOOM * target;
    var y = ay - (ay - y0) / ZOOM * target;
    if (IS_WEBTOON) y = Math.min(0, y);
    else if (target <= 1) y = vh * (1 - target) / 2;
    if (target > 1) {
      x = Math.min(0, Math.max(vw * (1 - target), x));
      if (!IS_WEBTOON) y = Math.min(0, Math.max(vh * (1 - target), y));
    }
    return {x: x, y: y};
  }
  // 一帧缩放：倍率与平移整体写入（y 同 _zoomEndPan，webtoon 写回 scrollY）。
  function _setZoomPan(z, px, py){
    ZOOM = z;
    PAN_X = px;
    PAN_Y = IS_WEBTOON ? 0 : py;
    _applyCanvas();
    if (IS_WEBTOON) _zoomAnchorScrollTo(Math.max(0, -py));
  }
  // 起点 p0@z0 → 终点 p1@z1 的缩放不动点：以它为锚缩放，路径正好落到终点。
  // 倍率不变（z0≈z1）时没有不动点，返回 null，由调用方线性平移。
  function _zoomFixedPoint(p0, p1, z0, z1){
    if (Math.abs(z0 - z1) < 1e-9) return null;
    return (p1 * z0 - p0 * z1) / (z0 - z1);
  }
  // 动画缩放到 target（以 (x, y) 为锚）。终态（倍率 + 平移）先算好，每一帧都在
  // 「起点→终态」的同一条缩放路径上，最后一帧就是终态本身（BUG-5351）：旧实现每帧
  // 以点击点为锚、落定后再回中 / 摆正，两次双击点不在同一处或放大后拖动过时，缩回
  // 动画停在偏位上、下一帧才「跳」回中间；跨过 100% 的一帧还会从锚点轨迹折到回中轨迹。
  // endPan：调用方指定的终态平移（快速缩回按跨页摆正），缺省按锚点算。
  // after：落定后、回报 Dart 之前的记账（快速缩回记静止倍率）。
  function _animateZoomTo(target,x,y,after,endPan){
    _cancelDoubleTapZoom();
    target=_clampZoom(target);
    var startZoom=ZOOM, startX=PAN_X, startY=IS_WEBTOON ? -window.scrollY : PAN_Y;
    var end=endPan||_zoomEndPan(target,x,y);
    var fx=_zoomFixedPoint(startX,end.x,startZoom,target);
    var fy=_zoomFixedPoint(startY,end.y,startZoom,target);
    function settle(){
      _setZoomPan(target,end.x,end.y);
      if(after)after();
      var b=_bridge();if(b)b.callHandler('onMangaZoomChanged',Math.round(ZOOM*100));
    }
    if(!${animateDoubleTap && !preferences.einkMode}){settle();return;}
    function along(f,p0,p1,z,e){
      return f===null ? p0+(p1-p0)*e : f-(f-p0)*z/startZoom;
    }
    var startTime=null;
    function frame(time){
      if(startTime===null)startTime=time;
      var t=Math.min(1,(time-startTime)/${doubleTapAnimationMs.clamp(100, 600)});
      if(t>=1){doubleTapZoomFrame=null;settle();return;}
      var eased=1-Math.pow(1-t,3);
      var z=startZoom+(target-startZoom)*eased;
      _setZoomPan(z,along(fx,startX,end.x,z,eased),along(fy,startY,end.y,z,eased));
      doubleTapZoomFrame=requestAnimationFrame(frame);
    }
    doubleTapZoomFrame=requestAnimationFrame(frame);
  }
  // 双击：不在正常比例（100%）就一击回到正常比例——缩小到贴合以下也一样；
  // 正好在 100% 才放大到 2×。旧判据 ZOOM>1.01 让缩小态双击先跳 2×，要再双击
  // 一次才回得来，用户只能靠无级捏合去「凑」100%。
  // 快速缩回手势选了双击：不在目标倍率就一击缩回目标（适应页高 / 页宽），已在
  // 目标上才放大一倍——与默认的「不在 100% 就回 100%」同一形状，只是落点换成目标。
  function _doubleTapZoom(x,y){
    if(QUICK_ZOOM_GESTURE==='double_tap'){
      var fit=_quickZoomFit();
      if(fit){
        if(Math.abs(ZOOM-fit.zoom)>0.01){_quickZoomTo(fit);return;}
        _animateZoomTo(ZOOM*2,x,y);
        return;
      }
    }
    _animateZoomTo(Math.abs(ZOOM-1)>0.01 ? 1 : 2,x,y);
  }
  // 快速缩回的目标：{zoom, rect}；条漫 / 算不出版面时 null（手势照旧）。
  function _quickZoomFit(){
    if(IS_WEBTOON)return null;
    var rect=_contentLocalRect();
    if(!rect)return null;
    var zoom=_fitZoomFor(QUICK_ZOOM_TARGET,rect);
    if(!(zoom>0)||!isFinite(zoom))return null;
    return {zoom:_clampZoom(zoom),rect:rect};
  }
  // 缩到目标倍率并把跨页摆正：放得下的方向居中；放不下的方向从起读处开始——
  // 适应页宽时页面比视口高，从页顶看；适应页高时宽页比视口宽，从阅读方向的
  // 起始侧看。目标倍率记成静止倍率：缩回来的就是读者要的「整页」状态，点热区
  // 照常翻页，不算「放大看细节」。
  function _quickZoomTo(fit){
    var rect=fit.rect;
    var cx=PAN_X+(rect.l+rect.r)/2*ZOOM, cy=PAN_Y+(rect.t+rect.b)/2*ZOOM;
    _animateZoomTo(fit.zoom,cx,cy,function(){
      ZOOM_REST=Math.max(ZOOM_REST_DEFAULT,ZOOM);
      QUICK_FIT_ZOOM=ZOOM;
    },_quickFitPan(rect,_clampZoom(fit.zoom)));
  }
  // 快速缩回的终态平移：倍率 zoom 下把跨页 rect（本地坐标）摆正，规则见上。
  function _quickFitPan(rect,zoom){
    var vw=window.innerWidth,vh=window.innerHeight;
    if(zoom<=1)return {x:vw*(1-zoom)/2,y:vh*(1-zoom)/2};
    var cw=(rect.r-rect.l)*zoom,ch=(rect.b-rect.t)*zoom;
    var x=cw<=vw+0.5 ? vw/2-(rect.l+rect.r)/2*zoom
        : (IS_RTL ? vw-rect.r*zoom : -rect.l*zoom);
    var y=ch<=vh+0.5 ? vh/2-(rect.t+rect.b)/2*zoom : -rect.t*zoom;
    return {x:Math.min(0,Math.max(vw*(1-zoom),x)),
            y:Math.min(0,Math.max(vh*(1-zoom),y))};
  }
  function _quickZoom(){
    var fit=_quickZoomFit();
    if(!fit)return false;
    _quickZoomTo(fit);
    return true;
  }
  // 捏合结束吸附：落在正常比例 ±ZOOM_SNAP 内就收回正好 100%（并回中）。
  // 无级捏合人手凑不准 100%，残留的 95%/104% 既不贴合、也不触发放大态平移。
  // 只在**这次捏合真的改变了缩放**时吸附：fromZoom 是捏合开始时的倍率，
  // 两指只是搭上屏幕（或几乎没动）时不吸附——否则设置里定好的 105% 会被
  // 任何一次两指触碰拉回 100%。阈值 PINCH_NOOP=2%：两指静置的抖动约几像素，
  // 在 ~200px 的指距上是 1% 量级的比例，再经 ^ZOOM_SENS 更小；而有意的捏合
  // 远超 2%。
  var ZOOM_SNAP=0.1;
  var PINCH_NOOP=0.02;
  function _snapPinchZoom(x,y,fromZoom){
    if(!(Math.abs(ZOOM-fromZoom)>PINCH_NOOP))return;
    if(ZOOM!==1&&Math.abs(ZOOM-1)<=ZOOM_SNAP+1e-9)_animateZoomTo(1,x,y);
  }
  document.addEventListener('pointerdown',_cancelDoubleTapZoom,{passive:true});
  window.__mangaSetZoom = function(percent){
    if (typeof _resetHoverAnchor === 'function') _resetHoverAnchor();
    // 以视口顶部为锚：scrollY 是视觉坐标（随 ZOOM 线性伸缩），换算过之后
    // 「设置里改缩放」不再把 webtoon 跳到别的页。
    var anchorLayout = IS_WEBTOON ? window.scrollY / ZOOM : 0;
    ZOOM = _clampZoom(percent / 100);
    _recenterPan();
    _applyCanvas();
    if (IS_WEBTOON) _zoomAnchorScrollTo(anchorLayout * ZOOM);
  };
  // Wide-page paging is a view transform, so OCR and selection remain in the
  // same page DOM.  Dart may ask this function before a turn; true means that
  // the request was consumed by the second half of the current page.
  window.__mangaTurnWithinPage = function(forward){
    if (!_currentPageSplits()) return false;
    var next = PAGE_HALF + (forward ? 1 : -1);
    if (next < 0 || next > 1) return false;
    if (typeof _resetHoverAnchor === 'function') _resetHoverAnchor();
    PAGE_HALF = next;
    _applyPageHalf();
    return true;
  };
  // Bridge helper for OCR/capture callers. It reports coordinates in the
  // source image, after CSS crop and optional wide-page rotation. The helper
  // deliberately uses getBoundingClientRect instead of guessed viewport math.
  window.__mangaViewportToPageRect = function(pageIndex, x, y, width, height){
    var page = document.querySelector('.manga-page[data-page="'+pageIndex+'"]');
    if (!page) return null;
    var r = page.getBoundingClientRect();
    var crop=page.__crop || {x:0,y:0,width:Number(page.dataset.pw),height:Number(page.dataset.ph)};
    var nx=(x-r.left)/r.width,ny=(y-r.top)/r.height;
    var nw=width/r.width,nh=height/r.height;
    var turns = page.__turns || 0;
    if (turns === 1) return {x:crop.x+ny*crop.width,y:crop.y+(1-nx-nw)*crop.height,width:nh*crop.width,height:nw*crop.height};
    if (turns === 2) return {x:crop.x+(1-nx-nw)*crop.width,y:crop.y+(1-ny-nh)*crop.height,width:nw*crop.width,height:nh*crop.height};
    if (turns === 3) return {x:crop.x+(1-ny-nh)*crop.width,y:crop.y+nx*crop.height,width:nh*crop.width,height:nw*crop.height};
    return {x:crop.x+nx*crop.width,y:crop.y+ny*crop.height,width:nw*crop.width,height:nh*crop.height};
  };
  _applyCanvas();
  // ── spread translateX：把固定 100vw 的 spread 容器平移到视口左边缘 ──
  // 翻页动画四选一（slide / cover / fade / none）与速度由设置决定；运行中经
  // __mangaSetPageAnimation 改（设置面板 / 系统「减弱动态效果」变化），不重建文档。
  // 规则：长距离跳页（> MAX_ANIM_DIST 跨页）一律瞬时；动画进行中来了新的翻页，
  // 先把当前动画直接落到终点再开始下一次（不排长队）。
  var PAGE_ANIM = '${pageAnimation.key}';
  var PAGE_ANIM_MS = ${pageAnimationSpeed.durationMs};
  var FOLLOW_DRAG = $followDrag;
  var MAX_ANIM_DIST = $kPageTurnAnimationMaxAnimatedDistance;
  var FOLLOW_EDGE_DAMPING = 0.3;
  var PAGE_EASE = '$kMangaPageTurnEasing';
  // 纯投影（无动画语义）：把 target 跨页的 offsetLeft 现场重测并换算成 root 的
  // translateX，同时记入语义真值 CURRENT。翻页动画走 __mangaApplyTranslate；
  // 摆位/resize 重投影走 _reanchor 的无过渡路径——两边共用这一个投影实现，
  // fade 的「先淡出再位移」只属于翻页，不会在 resize 风暴里连环闪烁。
  function _translateToSpread(target){
    CURRENT = target;
    var root = document.getElementById('manga-root');
    if (!root) return;
    var spread = root.querySelector('.manga-spread[data-spread="'+target+'"]');
    root.style.transform =
      'translateX(' + (spread ? -spread.offsetLeft : 0) + 'px)';
    _applyWidePolicy();
    _updateAutomaticBackground();
    _warmNeighbours(target);
  }
  // 预解码邻页：文档生成时只有首屏 ±1 跨页是 eager，翻过去之后新的 ±2 还是
  // lazy——它们要等进了视口附近才开始取图 / 解码，下一次滑动跟手拖出来的就是
  // 一块空白，松手动画里再补解码掉帧。每次落位都把 ±2 跨页提成 eager 并请求
  // 异步解码（decode() 只排队、不阻塞主线程）。
  function _warmNeighbours(target){
    // 落到新跨页：旧的当前页退回 1 档，新的当前页按缩放档取图；转屏后积下的
    // 过期页（_refitPage 的 __fitStale）进了预热窗口也在这一轮换档。
    _scheduleRefit();
    for (var d = -WARM_RADIUS; d <= WARM_RADIUS; d++) {
      var imgs = document.querySelectorAll(
        '.manga-page[data-spread="'+(target + d)+'"] img');
      for (var i = 0; i < imgs.length; i++) {
        var im = imgs[i];
        if (im.loading === 'lazy') im.loading = 'eager';
        if (im.decode) im.decode().catch(function(){});
      }
    }
  }
  // 卷页画在 Flutter 覆盖层（page_curl.dart）：JS 侧的落位一律瞬时。
  function _animMs(){
    return (PAGE_ANIM === 'none' || PAGE_ANIM === 'curl') ? 0 : PAGE_ANIM_MS;
  }
  function _spreadEl(i){
    var root = document.getElementById('manga-root');
    return root ? root.querySelector('.manga-spread[data-spread="'+i+'"]') : null;
  }
  // 无过渡落位（_reanchor 同一套：关过渡 → 写 transform → 强制 reflow → 还原）。
  function _snapToSpread(target){
    var root = document.getElementById('manga-root');
    var prevTransition = root ? root.style.transition : '';
    if (root) root.style.transition = 'none';
    _translateToSpread(target);
    if (root) {
      void root.offsetHeight;
      root.style.transition = prevTransition;
    }
  }
  // 只挪 strip 的像素位置（不改语义真值 CURRENT）：拖动跟手与覆盖层的底图用。
  function _setStripX(px){
    var root = document.getElementById('manga-root');
    if (!root) return;
    root.style.transition = 'none';
    root.style.transform = 'translateX(' + px + 'px)';
  }
  // 当前在播的翻页动画：{finish}。finish 把它直接落到终点（连按 / 新拖动 / 换设置）。
  var _pageAnim = null;
  function _finishPageAnim(){
    var a = _pageAnim;
    _pageAnim = null;
    if (a) a.finish();
  }
  // 「翻页落定」：没有在播的翻页动画、strip 已停在 CURRENT 上。_onPageSettled(fn)
  // 此刻已落定就立即执行，否则挂到当前动画收尾（到点 / 被 finish 打断都算）之后。
  // 关闭动画 / 墨水屏 / 长距离跳页走瞬时落位，没有 _pageAnim，同一条路径立即生效。
  var _pageSettleWaiters = [];
  function _onPageSettled(fn){
    if (_pageAnim) _pageSettleWaiters.push(fn); else fn();
  }
  function _flushPageSettled(){
    if (_pageAnim) return;
    var waiters = _pageSettleWaiters;
    _pageSettleWaiters = [];
    for (var i = 0; i < waiters.length; i++) waiters[i]();
  }
  // 登记一段时长 ms 的动画；到点或被 finish 时恰好执行一次 done，随后通知落定。
  function _runPageAnim(ms, done){
    var a = {timer: null, finish: null};
    var ran = false;
    var run = function(){
      if (ran) return;
      ran = true;
      if (a.timer) { clearTimeout(a.timer); a.timer = null; }
      if (_pageAnim === a) _pageAnim = null;
      done();
      _flushPageSettled();
    };
    a.finish = run;
    a.timer = setTimeout(run, ms + 34);
    _pageAnim = a;
    return a;
  }
  function _slideTurn(target, ms){
    var root = document.getElementById('manga-root');
    if (!root) { _translateToSpread(target); return; }
    root.style.transition = 'transform ' + ms + 'ms ' + PAGE_EASE;
    _hintWillChange(root, ms + 120);
    _translateToSpread(target);
    _runPageAnim(ms, function(){
      _snapToSpread(CURRENT);
      root.style.transition = '';
    });
  }
  // 淡入淡出：淡出半程 → 瞬时位移 → 淡入半程（位移本身不过渡，否则会同时看到
  // 滑动与淡入淡出）。
  function _fadeTurn(ms){
    var root = document.getElementById('manga-root');
    if (!root) { _translateToSpread(CURRENT); return; }
    var half = Math.max(1, Math.round(ms / 2));
    var phase = null;
    root.style.transition = 'opacity ' + half + 'ms ' + PAGE_EASE;
    root.style.opacity = '0';
    phase = setTimeout(function(){
      phase = null;
      _snapToSpread(CURRENT);
      root.style.opacity = '1';
    }, half);
    _runPageAnim(ms, function(){
      if (phase) { clearTimeout(phase); phase = null; }
      root.style.transition = 'none';
      _translateToSpread(CURRENT);
      root.style.opacity = '';
      void root.offsetHeight;
      root.style.transition = '';
    });
  }
  // ── 覆盖（cover）──
  // 前进：当前页带阴影整体移走，露出下面已经就位的目标页；后退：目标页带阴影
  // 盖回来。被移动的那一屏克隆进 #manga-viewport 里的绝对定位层（图片已缓存，克隆
  // 便宜），strip 本身瞬时定位，动画结束移除覆盖层。克隆去掉 data-* / id：OCR 替换、
  // 预解码、失败重取等选择器只会命中 strip 里的真页。
  // c = {from, to, forward, delta, layer, x}；delta = strip 从 from 到 to 的位移。
  function _coverBegin(from, to){
    var fromEl = _spreadEl(from), toEl = _spreadEl(to);
    var vp = document.getElementById('manga-viewport');
    if (!fromEl || !toEl || !vp) return null;
    var c = {from: from, to: to, forward: to > from,
      delta: fromEl.offsetLeft - toEl.offsetLeft, layer: null, x: 0};
    var src = c.forward ? fromEl : toEl;
    var layer = document.createElement('div');
    layer.className = 'manga-cover-layer';
    var clone = src.cloneNode(true);
    clone.removeAttribute('data-spread');
    var tagged = clone.querySelectorAll('[data-spread],[data-page],[id]');
    for (var i = 0; i < tagged.length; i++) {
      tagged[i].removeAttribute('data-spread');
      tagged[i].removeAttribute('data-page');
      tagged[i].removeAttribute('id');
    }
    layer.appendChild(clone);
    // 覆盖层要遮住下面那一屏的留白，底色跟随当前页面底色（含自动底色）。
    var bg = window.getComputedStyle ?
        window.getComputedStyle(document.body).backgroundColor : '';
    if (bg) layer.style.background = bg;
    c.layer = layer;
    _coverPlace(c, _coverStart(c));
    vp.appendChild(layer);
    _setStripX(c.forward ? -toEl.offsetLeft : -fromEl.offsetLeft);
    return c;
  }
  // 覆盖层在「没翻」/「翻完」时的位置。
  function _coverStart(c){ return c.forward ? 0 : -c.delta; }
  function _coverEnd(c){ return c.forward ? c.delta : 0; }
  function _coverPlace(c, x){
    c.x = x;
    c.layer.style.transition = 'none';
    c.layer.style.transform = 'translateX(' + x + 'px)';
  }
  function _coverRemove(c){
    if (c && c.layer && c.layer.parentNode) c.layer.parentNode.removeChild(c.layer);
  }
  // 覆盖层从当前位置动画到 toX，结束（或被 finish）时执行 done。
  function _coverAnimate(c, toX, ms, done){
    var layer = c.layer;
    _hintWillChange(layer, ms + 120);
    void layer.offsetWidth;
    layer.style.transition = 'transform ' + ms + 'ms ' + PAGE_EASE;
    layer.style.transform = 'translateX(' + toX + 'px)';
    c.x = toX;
    _runPageAnim(ms, done);
  }
  // 播一次覆盖翻页（c = 拖动里已经建好的覆盖层，null = 现建）。失败返回 false，
  // 调用方降为平移。
  function _coverTurn(from, to, ms, c){
    if (!c) c = _coverBegin(from, to);
    if (!c) return false;
    // 前进时底图就是目标页：立即走一遍完整落位（宽页策略 / 底色 / 预解码）。
    if (c.forward) _snapToSpread(to);
    _coverAnimate(c, _coverEnd(c), ms, function(){
      _coverRemove(c);
      _snapToSpread(CURRENT);
      var root = document.getElementById('manga-root');
      if (root) root.style.transition = '';
    });
    return true;
  }
  // 每次 Dart 推进跨页 +1。跟手拖动松手后要等 Dart 答复：Dart 换了页就由翻页
  // 动画接管；没换（到头、分镜翻页、半页翻页）才由拖动自己回弹（见 _swipeRelease）。
  var TURN_SERIAL = 0;
  // 跟手拖动松手后、等 Dart 答复期间的交接：Dart 换了页，翻页动画就从手指停下
  // 的位置接着走到目标，剩余时长按剩余距离等比缩短（{x, cover}）。
  var _dragHandoff = null;
  function _dropDragHandoff(){
    var h = _dragHandoff;
    _dragHandoff = null;
    if (!h) return;
    if (h.cover) _coverRemove(h.cover);
    _snapToSpread(CURRENT);
    var root = document.getElementById('manga-root');
    if (root) root.style.transition = '';
  }
  // 卷页预览（Flutter 覆盖层，page_curl.dart）：只把 strip 瞬时挪到目标跨页的像素
  // 位置，不改 CURRENT / PAGE_HALF，不跑任何翻页副作用（TURN_SERIAL / 重试失败页 /
  // 闪屏 / 换页复位缩放与 onMangaZoomChanged）——那些只在提交时由
  // __mangaApplyTranslate 跑一次；回卷撤销也就不会把原页的缩放 / 适配状态打回默认。
  // 目标跨页不在已加载窗口里返回 false（Dart 交回普通翻页重载窗口）。
  function _curlPlaceStrip(i){
    var root = document.getElementById('manga-root');
    var el = _spreadEl(i);
    if (!root || !el) return false;
    var prevTransition = root.style.transition;
    root.style.transition = 'none';
    root.style.transform = 'translateX(' + (-el.offsetLeft) + 'px)';
    void root.offsetHeight;
    root.style.transition = prevTransition;
    return true;
  }
  window.__mangaCurlPreview = function(target){
    _finishPageAnim();
    _dropDragHandoff();
    if (!_curlPlaceStrip(target)) return false;
    _warmNeighbours(target);
    return true;
  };
  window.__mangaCurlRevert = function(){
    _curlPlaceStrip(CURRENT);
  };
  // 卷页的纸面：跨页 i 的每张页图（一页或两页）在视口里的矩形，按视口比例
  // [[l, t, r, b], ...] 从左到右返回；黑边不是纸，不跟着卷。双页时 Dart 只翻外侧那张、
  // 靠里那张当对面页。.manga-page 的盒子就是页图本身（_layoutSource 按页图比例定
  // 宽高，没有内部信箱留白）。量不到返回 null。
  window.__mangaCurlPaperRect = function(i){
    var pages = document.querySelectorAll('.manga-page[data-spread="'+i+'"]');
    var w = window.innerWidth || 1, h = window.innerHeight || 1;
    var out = [];
    for (var k = 0; k < pages.length; k++) {
      var rc = pages[k].getBoundingClientRect();
      var l = Math.max(0, rc.left), t = Math.max(0, rc.top);
      var r = Math.min(w, rc.right), b = Math.min(h, rc.bottom);
      if (!(r > l && b > t)) continue;
      out.push([l / w, t / h, r / w, b / h]);
    }
    if (!out.length || out.length > 2) return null;
    out.sort(function(a, c){ return a[0] - c[0]; });
    return out;
  };
  // 翻页：先落位（瞬时或起动画），再通知气泡模块——它在「翻页落定」时再量新跨页
  // （_onPageSettled），所以必须排在本次动画登记之后，不能被上一段动画的收尾提前触发。
  window.__mangaApplyTranslate = function(target){
    _applyTranslate(target);
    if (typeof _bzAfterTranslate === 'function') _bzAfterTranslate();
  };
  function _applyTranslate(target){
    TURN_SERIAL++;
    if (typeof _resetHoverAnchor === 'function') _resetHoverAnchor();
    if (typeof _bzViewportChanged === 'function') _bzViewportChanged();
    // 翻到含失败页的跨页 = 读者要看它：重取一次。
    _retryFailedPagesWhere(function(page){
      return Number(page.getAttribute('data-spread')) === target;
    });
    var from = CURRENT;
    var handoff = _dragHandoff;
    _dragHandoff = null;
    // 连按：上一段动画直接落到终点，再开始这一次。
    _finishPageAnim();
    if(target !== from) _flashPageChange();
    if(target!==from) PAGE_HALF=target<from ? 1 : 0;
    if(target!==from) _resetZoomForNewPage(target);
    CURRENT = target;
    var ms = _animMs();
    var dist = Math.abs(target - from);
    var root = document.getElementById('manga-root');
    var cover = handoff ? handoff.cover : null;
    if (cover && (PAGE_ANIM !== 'cover' || cover.from !== from ||
        cover.to !== target)) {
      _coverRemove(cover);
      cover = null;
    }
    // 无动画 / 原地重放 / 长距离跳页：瞬时落位。
    if (!root || ms <= 0 || dist === 0 || dist > MAX_ANIM_DIST) {
      if (cover) _coverRemove(cover);
      _snapToSpread(target);
      if (root) root.style.transition = '';
      return;
    }
    _hintWillChange(root, ms + 120);
    // 被拖动过的翻页按平移收尾（页面已经跟着手指走了一截）；淡入淡出只给点按 /
    // 按键这类没有拖动的翻页。
    if (PAGE_ANIM === 'fade' && !handoff) { _fadeTurn(ms); return; }
    // 覆盖：宽页切半态降为平移（翻的视图是同一跨页的半边）。
    if (PAGE_ANIM === 'cover' && !SPLIT_ACTIVE) {
      var coverMs = ms;
      if (cover) {
        var span = Math.max(1, Math.abs(cover.delta));
        coverMs = Math.max(40, Math.round(
            ms * Math.min(1, Math.abs(_coverEnd(cover) - cover.x) / span)));
      }
      if (_coverTurn(from, target, coverMs, cover)) return;
    }
    if (cover) { _coverRemove(cover); _setStripX(handoff.x); }
    var slideMs = ms;
    var toEl = _spreadEl(target);
    if (handoff && toEl) {
      slideMs = Math.max(40, Math.round(ms * Math.min(1,
          Math.abs(-toEl.offsetLeft - handoff.x) /
          Math.max(1, window.innerWidth || 1))));
    }
    _slideTurn(target, slideMs);
  }
  // 运行中换翻页动画设置（设置面板 / 系统「减弱动态效果」切换）。
  function _rootTransitionDecl(){
    if (PAGE_ANIM === 'slide') {
      return 'transition:' + 'transform ' + PAGE_ANIM_MS + 'ms ' + PAGE_EASE + ';';
    }
    if (PAGE_ANIM === 'fade') {
      return 'transition:' + 'opacity ' + Math.round(PAGE_ANIM_MS / 2) + 'ms ' +
          PAGE_EASE + ';';
    }
    return '';
  }
  window.__mangaSetPageAnimation = function(anim, ms, follow){
    _finishPageAnim();
    PAGE_ANIM = String(anim);
    PAGE_ANIM_MS = Number(ms) || 0;
    FOLLOW_DRAG = !!follow;
    var css = document.getElementById('manga-anim-css');
    if (css) css.textContent = '#manga-root{' + _rootTransitionDecl() + '}';
  };
  // ── 纵向分页的相邻翻页平滑滚动（JS 逐帧，曲线与 CSS 过渡一致）──
  function _ease(t){
    // cubic-bezier(.2,.7,.2,1)：按 x 二分求参数，再取 y。
    var lo = 0, hi = 1, s = t;
    for (var i = 0; i < 24; i++) {
      s = (lo + hi) / 2;
      var bx = 3*(1-s)*(1-s)*s*0.2 + 3*(1-s)*s*s*0.2 + s*s*s;
      if (bx < t) lo = s; else hi = s;
    }
    return 3*(1-s)*(1-s)*s*0.7 + 3*(1-s)*s*s + s*s*s;
  }
  var _scrollAnimRaf = null;
  function _stopScrollAnim(){
    if (_scrollAnimRaf) { cancelAnimationFrame(_scrollAnimRaf); _scrollAnimRaf = null; }
  }
  function _animateScrollTo(top, ms){
    var y0 = window.scrollY, t0 = null;
    var step = function(now){
      if (t0 === null) t0 = now;
      var p = Math.min(1, (now - t0) / ms);
      _programScrollTo(y0 + (top - y0) * _ease(p));
      if (p < 1) { _scrollAnimRaf = requestAnimationFrame(step); return; }
      _scrollAnimRaf = null;
      // 动画期间的滚动上报被挡住了（中途的 topPage 是半路的页）：落定后补报一次。
      window.dispatchEvent(new Event('scroll'));
    };
    _scrollAnimRaf = requestAnimationFrame(step);
  }
  // ── webtoon scrollTo：恢复时把 data-spread==target 的页顶滚进视口，再按**页内**
  //    fraction 微调（HIGH-1：fraction 是 (scrollY-page.offsetTop)/page.offsetHeight
  //    页内归一化，与 onMangaScroll 报的口径一致；绝非文档全局 fraction）──
  window.__mangaScrollToSpread = function(target, fraction){
    var page = document.querySelector('.manga-page[data-spread="'+target+'"]');
    if (!page) return;
    if (typeof _resetHoverAnchor === 'function') _resetHoverAnchor();
    var from = CURRENT;
    // 纵向分页的换页同样复位缩放；条漫是一整条连续长图，缩放属于整条，不复位。
    // 必须在下面按 ZOOM 换算滚动目标之前。
    if (IS_VERTICAL_PAGED && target !== from) _resetZoomForNewPage(target);
    CURRENT = target;
    RESTORE_FRACTION = fraction || 0;
    // offsetTop/offsetHeight 是布局坐标；#manga-canvas 被 scale(ZOOM) 后
    // 视觉（滚动）坐标 = 布局坐标 * ZOOM。缺这一步在缩放态下会定位到错误的页。
    var top = (page.offsetTop + (fraction || 0) * page.offsetHeight) * ZOOM;
    _stopScrollAnim();
    // 纵向分页的相邻翻页平滑滚动（时长按速度档）；条漫、跳多页、恢复页内位置、
    // 无动画 / 墨水屏一律瞬时。
    var ms = _animMs();
    if (IS_VERTICAL_PAGED && ms > 0 && !fraction &&
        Math.abs(target - from) === 1 && Math.abs(window.scrollY - top) > 1) {
      _animateScrollTo(top, ms);
      return;
    }
    _programScrollTo(top);
  };
  // 聚焦一个页面内的归一化分镜矩形。Dart 侧只传原图坐标，避免把 WebView
  // 缩放/双页布局细节泄漏到检测器；这里用页面实际 client rect 计算视口中心。
  window.__mangaFocusPanel = function(pageIndex, panel){
    if (!panel) return false;
    var page = document.querySelector('.manga-page[data-page="'+pageIndex+'"]');
    if (!page) return false;
    var r = page.getBoundingClientRect();
    var crop=page.__crop || {x:0,y:0,width:Number(page.dataset.pw),height:Number(page.dataset.ph)};
    var left = (Number(panel.left)*Number(page.dataset.pw)-crop.x)/crop.width;
    var top = (Number(panel.top)*Number(page.dataset.ph)-crop.y)/crop.height;
    var right = (Number(panel.right)*Number(page.dataset.pw)-crop.x)/crop.width;
    var bottom = (Number(panel.bottom)*Number(page.dataset.ph)-crop.y)/crop.height;
    var turns = page.__turns || 0;
    var oldLeft=left,oldRight=right,oldTop=top,oldBottom=bottom;
    if(turns===1){left=1-oldBottom;right=1-oldTop;top=oldLeft;bottom=oldRight;}
    else if(turns===2){left=1-oldRight;right=1-oldLeft;top=1-oldBottom;bottom=1-oldTop;}
    else if(turns===3){left=oldTop;right=oldBottom;top=1-oldRight;bottom=1-oldLeft;}
    left=Math.max(0,Math.min(1,left));top=Math.max(0,Math.min(1,top));
    right=Math.max(left,Math.min(1,right));bottom=Math.max(top,Math.min(1,bottom));
    // left/top/right/bottom 是**归一化**分数（0..1）。两处几何都容易写错：
    //  ① `Math.max(1, right - left)` 恒为 1（分数永远 ≤1），pw 就变成整页宽，
    //     算出来的是「整页适配」而不是「分镜适配」，nextZoom 在默认 fitScreen 下
    //     恒等于当前 ZOOM——永远不放大到分镜，而 PAN 照样被改写，页面被推出视口；
    //  ② getBoundingClientRect() 已经含了 canvas 的 scale(ZOOM)，要先除回去才是
    //     ZOOM=1 下的版面尺寸，否则缩放越大算出的 fit 越小。
    var baseW = r.width / ZOOM;
    var baseH = r.height / ZOOM;
    var pw = Math.max(1, (right - left) * baseW);
    var ph = Math.max(1, (bottom - top) * baseH);
    var cx = r.left + (left + right) * 0.5 * r.width;
    var cy = r.top + (top + bottom) * 0.5 * r.height;
    var vw = window.innerWidth;
    var vh = window.innerHeight;
    var fit = Math.min(vw / pw, vh / ph);
    var nextZoom = _clampZoom(Math.max(1, Math.min(ZOOM_MAX, fit * 0.90)));
    // 分镜聚焦是阅读器自己放大的：点热区照常走下一格分镜。
    ZOOM_REST = nextZoom;
    if (IS_WEBTOON) {
      var localX = (cx - PAN_X) / ZOOM;
      var localY = (window.scrollY + cy) / ZOOM;
      ZOOM = nextZoom;
      PAN_X = vw * 0.5 - localX * ZOOM;
      PAN_Y = 0;
      _applyCanvas();
      _programScrollTo(Math.max(0, localY * ZOOM - vh * 0.5));
    } else {
      var localPanelX = (cx - PAN_X) / ZOOM;
      var localPanelY = (cy - PAN_Y) / ZOOM;
      ZOOM = nextZoom;
      PAN_X = vw * 0.5 - localPanelX * ZOOM;
      PAN_Y = vh * 0.5 - localPanelY * ZOOM;
      // _clampPan() 在 ZOOM <= 1 时直接 return，不夹也不居中——那时 PAN 停在
      // 分镜中心会把页面推出视口且没有任何东西把它拉回来。
      if (ZOOM <= 1) { _recenterPan(); } else { _clampPan(); }
      _applyCanvas();
    }
    return true;
  };
  // ── OCR 窗口 ────────────────────────────────────────────────────────────────
  // OCR 字符节点很密（一页上百个绝对定位、各带容器查询单位的节点），正文文档里只让「OCR
  // 窗口」里的页挂着：当前跨页，长条再带前后各一跨页。窗口由 Dart 侧的
  // MangaWindowDocumentLoader 决定（mangaOcrWindowPages），这里守一条不变量：**挂过节点的页
  // 一定记 data-ocr-loaded="1"**，窗口挪走（__mangaSetOcrWindow）时一定摘得掉。
  // 拍板台 CL9cgrzfJ1：旧的 __mangaReplaceOcr 插节点不记这个标记，整卷识别每完成一页就往
  // 文档里永久加一页节点，翻页随识别过的页数越来越慢，退出重进（重建文档）才恢复。
  // 文字框签名（mangaTextBoxSignature）是页图取图参数，与节点挂没挂无关：变了就按新框重取
  // 页图（文字感知 Gamma 校正下框内外的缩放方式不同，旧图是按旧框 / 无框转的）。
  function _setPageTextBoxSig(page, textBoxSig){
    if (textBoxSig == null || !page.hasAttribute('data-tb') ||
        page.getAttribute('data-tb') === String(textBoxSig)) return;
    page.setAttribute('data-tb', String(textBoxSig));
    if (FIT_TEXT_GAMMA) _refitPage(page);
  }
  function _clearPageOcr(page){
    var boxes = page.querySelectorAll('.ocr-box');
    for (var i = 0; i < boxes.length; i++) boxes[i].remove();
  }
  function _mountPageOcr(page, html, textBoxSig){
    _clearPageOcr(page);
    var source = page.querySelector('.manga-source') || page;
    if (html) source.insertAdjacentHTML('beforeend', html);
    page.setAttribute('data-ocr-loaded', '1');
    _setPageTextBoxSig(page, textBoxSig);
  }
  function _unmountPageOcr(page){
    _clearPageOcr(page);
    page.setAttribute('data-ocr-loaded', '0');
  }
  // OCR 窗口里的一页出了识别结果：只替换该页透明文字层，不重建 WebView 文档、不打断阅读。
  window.__mangaReplaceOcr = function(pageIndex, html, textBoxSig){
    var page = document.querySelector('.manga-page[data-page="'+pageIndex+'"]');
    if (!page) return;
    _mountPageOcr(page, html, textBoxSig);
    // 换掉的文字层里可能正好有朗读中的那句：按记下的状态重新挂高亮。
    window.__mangaApplySpeaking(false);
  };
  // OCR 窗口外的一页出了识别结果：不挂节点（翻到它时由 __mangaSetOcrWindow 挂），只更新
  // 文字框签名。
  window.__mangaSetPageTextBoxes = function(pageIndex, textBoxSig){
    var page = document.querySelector('.manga-page[data-page="'+pageIndex+'"]');
    if (page) _setPageTextBoxSig(page, textBoxSig);
  };
  // OCR 窗口挪到 [pageIndices]：窗口外挂着节点的页全部摘掉，窗口里还没挂的页按
  // [htmlByPage] / [sigByPage]（键是页号字符串）挂上。已经挂着的页不动——它的内容由
  // __mangaReplaceOcr 保持最新，重放同一个窗口不会叠出第二份节点。
  window.__mangaSetOcrWindow = function(pageIndices, htmlByPage, sigByPage){
    var keep = {};
    for (var k = 0; k < pageIndices.length; k++) keep[pageIndices[k]] = true;
    // OCR 层要换：气泡放大浮层里是旧 OCR 的克隆，先收起。
    if (window.__mangaBubbleZoomClose) window.__mangaBubbleZoomClose();
    var pages = document.querySelectorAll('.manga-page');
    for (var i = 0; i < pages.length; i++) {
      var page = pages[i];
      var index = Number(page.getAttribute('data-page'));
      var loaded = page.getAttribute('data-ocr-loaded') === '1';
      if (!keep[index]) {
        if (loaded) _unmountPageOcr(page);
        continue;
      }
      // 没带文字层的页是宿主认为早已挂着的：不拿空层顶上，否则真的识别结果会被当成已挂。
      if (loaded || !(String(index) in htmlByPage)) continue;
      _mountPageOcr(page, htmlByPage[String(index)],
          sigByPage ? sigByPage[String(index)] : null);
    }
    // 刚挂上的页里可能有朗读中的那句：只补高亮，不滚（滚动换窗不能把读者拽回去）。
    window.__mangaApplySpeaking(false);
    if (window.__mangaTextStripRefresh) window.__mangaTextStripRefresh();
  };
  // 低清页 AI 超分结果好了（manga_upscale_controller.dart）：把页图的源换成带 `sr=` 的 URL。
  // 有 data-src（按显示宽度取图）就换 data-src 再按当前宽度重取——气泡放大层克隆页、读 data-src，
  // 跟着拿到超分图；没有 data-src 的（不按显示宽度取图）直接换 src。页 div 的 data-pw / data-ph
  // 不变，OCR 框仍按原图坐标铺。
  window.__mangaSrReady = function(pageIndex, url){
    var page = document.querySelector('.manga-page[data-page="'+pageIndex+'"]');
    var img = page && page.querySelector('img');
    if (!img) return;
    if (!img.hasAttribute('data-src')) {
      _swapPageSrc(img, url);
      return;
    }
    var previous = img.getAttribute('data-src');
    if (previous === url) return;
    img.setAttribute('data-src', url);
    if (img.getAttribute('src') === previous) _swapPageSrc(img, url);
    _refitPage(page);
  };
  // 漫画朗读高亮：{page, blocks} 记在 window.__mangaSpeaking，文字层被替换 / 懒挂
  // 之后由 __mangaApplySpeaking 重新应用。一句可以跨几个块（一个气泡被 OCR 切成
  // 两块、同一句分在相邻字幕栏），按块下标（data-manga-block，与 page.blocks 同下标）
  // 全部框住——现场朗读给的是句子分组里的块，成品音频给的是演出稿的块列表。
  window.__mangaSpeaking = window.__mangaSpeaking || null;
  window.__mangaApplySpeaking = function(scroll){
    var lit = document.querySelectorAll('.ocr-box.manga-speaking');
    for (var i = 0; i < lit.length; i++) lit[i].classList.remove('manga-speaking');
    var s = window.__mangaSpeaking;
    if (!s) return;
    var page = document.querySelector('.manga-page[data-page="'+s.page+'"]');
    if (!page) return;
    var boxes = [];
    for (var b = 0; b < s.blocks.length; b++) {
      var box = page.querySelector(
          '.ocr-box[data-manga-block="'+s.blocks[b]+'"]');
      if (box) boxes.push(box);
    }
    for (var j = 0; j < boxes.length; j++) boxes[j].classList.add('manga-speaking');
    // 条漫是一整条长图：读到的句子不在视口里就滚到刚好露出它。
    if (scroll && IS_WEBTOON && boxes.length && boxes[0].scrollIntoView) {
      boxes[0].scrollIntoView({block: 'nearest'});
      _syncReaderScrollBaseline();
    }
  };
  // blocks 为空 / 非数组 = 清除高亮。
  window.__mangaSetSpeaking = function(page, blocks){
    window.__mangaSpeaking = (Array.isArray(blocks) && blocks.length)
        ? {page: page, blocks: blocks} : null;
    window.__mangaApplySpeaking(true);
  };
  document.addEventListener('pointermove', function(e){
    if (mouseOcrSelection && mouseOcrSelection.id === e.pointerId) {
      var selectDx = e.clientX - mouseOcrSelection.x;
      var selectDy = e.clientY - mouseOcrSelection.y;
      if (!mouseOcrSelection.dragging &&
          selectDx * selectDx + selectDy * selectDy >= 16) {
        mouseOcrSelection.dragging = true;
        if (panDrag && panDrag.id === e.pointerId) panDrag = null;
        has = false;
        _swipeRelease(false);
      }
      // Leave the unprevented mouse gesture to WebKit so it can maintain its
      // native text range. Touch still follows the existing swipe/pinch path.
      if (mouseOcrSelection.dragging) return;
    }
    if (rightDrag) {
      var dx = e.clientX - rightDrag.lastX;
      var dy = e.clientY - rightDrag.lastY;
      rightDrag.lastX = e.clientX;
      rightDrag.lastY = e.clientY;
      if (Math.abs(e.clientX - rightDrag.startX) > 4 ||
          Math.abs(e.clientY - rightDrag.startY) > 4) {
        rightDrag.moved = true;
      }
      if (rightDrag.moved && ZOOM > 1) {
        // 右键拖动是桌面上的主力平移手势，必须和触摸/左键拖动、惯性、方向键走
        // 同一个 _panBy；在这里手抄一份自增两个 PAN 分量再提交画布的代码，会同时
        // 丢掉 _panBy 里的两条规则（注意：本注释随文档注入 WebView，故不写出那两行
        // 自增语句的字面形式 —— manga_pan_ownership_test 按字面量计数）：
        // ① _clampPan：右键能把页面推出视口且回不来（左键会回弹，右键不会）；
        // ② webtoon 纵向分流：webtoon 纵向的唯一拥有者是 scrollY、PAN_Y 恒 0，
        //    手抄版把 PAN_Y 写成非 0，而 onMangaScroll 与 __mangaScrollToSpread
        //    都按 PAN_Y=0 用 scrollY/ZOOM 换算 offsetTop → 进度落库/恢复错页；
        //    _clampPan 又有意不碰 webtoon 的 PAN_Y，于是永远拉不回来。
        _panBy(dx, dy);
      }
      e.preventDefault();
      return;
    }
    // 捏合期间纵向由 _zoomAbout 的锚点补偿独占，不能再叠一层拖动位移。
    if (pinch) return;
    if (!panDrag || panDrag.id !== e.pointerId) return;
    var pnow = Date.now();
    var pdx = e.clientX - panDrag.lastX;
    var pdy = e.clientY - panDrag.lastY;
    var pdt = Math.max(1, pnow - panDrag.lastT);
    panDrag.lastX = e.clientX;
    panDrag.lastY = e.clientY;
    panDrag.lastT = pnow;
    panDrag.vy = pdy / pdt * 1000;
    // 松手速度取最近约 100ms 的位移 / 时间（见 _releaseVelocity）：只看最后一次
    // pointermove 时，两次事件间隔 1~2ms 的抖动会把速度放大成离谱值或压成 0，
    // 惯性一会儿飞很远、一会儿根本不滑——「滑动有卡顿感」的一半来源。
    var ps = panDrag.samples;
    ps.push({t: e.timeStamp, y: e.clientY});
    while (ps.length > 2 && e.timeStamp - ps[0].t > 100) ps.shift();
    if (!panDrag.touch || !_nativeTouchScroll()) _panBy(pdx, pdy);
    _swipeMove(e.clientX, e.clientY);
  }, {passive: false});
  var CURRENT = $currentSpread;
  var RESTORE_FRACTION = ${restoreFraction.toStringAsFixed(6)};
  // resize 已发生、_reanchor 还没跑的窗口期标志（见 resize 监听处的说明）。
  var _resizePending = false;
  // Online sources do not expose pixel dimensions before the first image
  // response. Replace the bootstrap ratio with the browser-decoded (and EXIF
  // oriented) dimensions as soon as each page loads. OCR coordinates and the
  // page box then share one exact geometry instead of a 1000x1400 placeholder.
  window.__mangaUpdatePageGeometry = function(pageIndex, width, height){
    if (!(width > 0 && height > 0)) return;
    var page = document.querySelector('.manga-page[data-page="'+pageIndex+'"]');
    if (!page) return;
    page.setAttribute('data-pw', String(width));
    page.setAttribute('data-ph', String(height));
    page.style.aspectRatio = width + ' / ' + height;
    _inspectSource(page);
    _applyWidePolicy();
  };
  document.querySelectorAll('.manga-page').forEach(function(page){
    var image = page.querySelector('img');
    if (!image) return;
    var apply = function(){
      if (!(image.naturalWidth > 0 && image.naturalHeight > 0)) return;
      _updateCrisp(page);
      // 降采样图（BUG-4704）的 naturalWidth 是显示尺寸，不是原图宽：页几何留用
      // manga.json 的真实尺寸，只校宽高比。比例对不上（manga.json 记错了尺寸）就放弃
      // 降采样、换回原图，由下一次 load 按原图的真实尺寸纠正几何。
      if (_isFittedImage(image)) {
        var pw = Number(page.getAttribute('data-pw')) || 0;
        var ph = Number(page.getAttribute('data-ph')) || 0;
        var ratio = pw > 0 && ph > 0 ? pw / ph : 0;
        if (ratio > 0 &&
            Math.abs(image.naturalWidth / image.naturalHeight - ratio) <= ratio * 0.02) {
          _inspectSource(page);
          _applyWidePolicy();
        } else {
          page.setAttribute('data-nofit', '1');
          image.setAttribute('src', image.getAttribute('data-src'));
        }
        return;
      }
      // 原图到了，真实尺寸就是它的 naturalWidth / naturalHeight：先摘掉「尺寸未知」标记，
      // 回填几何时 _inspectSource → _layoutSource → _refitPage 就按显示宽度换成降采样图
      // （_swapPageSrc 先离屏解码再换，不闪）。
      page.removeAttribute('data-fit-pending');
      window.__mangaUpdatePageGeometry(
        Number(page.getAttribute('data-page')),
        image.naturalWidth,
        image.naturalHeight
      );
    };
    image.addEventListener('load', apply);
    // 取页失败（拦截器回 502 / 网络断）：浏览器不会再自己请求这张图，整章不重开
    // 这页就一直白着。只打标记，重取由读者动作触发（_retryPageImage），不盲重试。
    image.addEventListener('error', function(){
      page.setAttribute('data-load-failed', '1');
    });
    if (image.complete) apply();
  });
  // 失败页重取：带一个新的 retry 查询参数换掉 src（拦截器只看 path，同一页照取；
  // 换 URL 才能绕开浏览器对失败资源的缓存）。
  var RETRY_SERIAL = 0;
  function _retryPageImage(page){
    if (!page || page.getAttribute('data-load-failed') !== '1') return false;
    var image = page.querySelector('img');
    if (!image) return false;
    page.removeAttribute('data-load-failed');
    var base = image.getAttribute('data-base-src');
    if (!base) {
      base = image.getAttribute('src') || '';
      image.setAttribute('data-base-src', base);
    }
    RETRY_SERIAL++;
    image.setAttribute('loading', 'eager');
    image.src = base + (base.indexOf('?') < 0 ? '?' : '&') + 'retry=' + RETRY_SERIAL;
    return true;
  }
  function _retryFailedPagesWhere(match){
    var failed = document.querySelectorAll('.manga-page[data-load-failed="1"]');
    for (var i = 0; i < failed.length; i++) {
      if (match(failed[i])) _retryPageImage(failed[i]);
    }
  }
  // 点击重取只认失败页中央那个重试符号的命中区（以页面中心为心的方块，边长
  // RETRY_HIT_PX，≥48dp），不认整页：单页模式下失败页铺满视口，按整页命中会把
  // 左右翻页热区的点击全吞掉，读者卡在失败页上翻不走（BUG：在线直读失败页吞翻页点击）。
  var RETRY_HIT_PX = 72;
  function _retryFailedPageAt(x, y){
    var failed = document.querySelectorAll('.manga-page[data-load-failed="1"]');
    var half = RETRY_HIT_PX / 2;
    for (var i = 0; i < failed.length; i++) {
      var r = failed[i].getBoundingClientRect();
      var cx = (r.left + r.right) / 2, cy = (r.top + r.bottom) / 2;
      if (Math.abs(x - cx) <= half && Math.abs(y - cy) <= half) {
        return _retryPageImage(failed[i]);
      }
    }
    return false;
  }
  // 摆位是「重投影」，不是「翻页」：必须无过渡落位。首次定位与 viewport resize
  // 共用这一个函数——两者本质相同：把语义真值（CURRENT 跨页 + RESTORE_FRACTION
  // 页内偏移 + ZOOM/PAN）投影成当前视口下的 px。
  //
  // 无过渡的原因（首次定位侧）：RTL（默认阅读方向）倒序写入 DOM 后，spread 0 的
  // offsetLeft 从 0 变成 (n-1)×100vw，首帧要把 #manga-root 从 transform:none 一路
  // 推到 -(n-1)×100vw；而 slide（默认动画）给 #manga-root 挂着 transition:transform，
  // 下面的双 rAF 又恰好是「保证过渡一定触发」的惯用法 —— 于是打开任何 RTL 书都会
  // 先看到整卷从最后一页扫回第一页（strip 是整卷长度，200 跨页就是 199 个视口的
  // 扫掠，途经的 lazy 图还会被连带解码）。
  //
  // resize 侧（BUG-1758）：布局全走视口单位（100vw/100vh），窗口一变浏览器立即
  // 重排；但 translateX / PAN / scrollY 是加载或手势那一刻由**旧视口**换算出的 px
  // 投影，此前没人重算——strip 钉在旧 px 上，视口里露出的就是错误的跨页（看似
  // 「随机页」），直到下次翻页被现场重测救回。现在 resize 直接重投影。
  //
  // 关过渡 → 写 transform → 读一次 offsetHeight 强制同步 reflow（让新值成为后续
  // 过渡的起点，否则还原后浏览器仍把这次位移算成一次过渡）→ 还原原过渡值。
  // 还原发生在 reflow 之后，真正的翻页动画不受影响（不是永久关掉过渡）。
  function _reanchor(){
    _resizeNeedsAnchor = !_viewportReady();
    // PAN 也是旧视口的 px 投影：整页放得下时归中心（_recenterPan 的既有语义），
    // 放大态钳回新视口的合法区间（_clampPan 的既有语义）。
    if (ZOOM <= 1) { _recenterPan(); } else { _clampPan(); }
    _applyCanvas();
    if (IS_WEBTOON) {
      window.__mangaScrollToSpread(CURRENT, RESTORE_FRACTION);
      return;
    }
    // 动画里的像素都是旧视口算的：先落到终点再重投影。
    _finishPageAnim();
    var root = document.getElementById('manga-root');
    var prevTransition = root ? root.style.transition : '';
    if (root) root.style.transition = 'none';
    _translateToSpread(CURRENT);
    if (root) {
      void root.offsetHeight;
      root.style.transition = prevTransition;
    }
  }
  // 图片/布局完成前 offsetLeft/offsetTop 可能为 0；首帧后 + load 后各定位一次。
  if (document.readyState === 'complete') { _reanchor(); }
  window.addEventListener('load', _reanchor);
  requestAnimationFrame(function(){ requestAnimationFrame(_reanchor); });
  // resize 风暴（拖窗口边框）rAF 合并：每帧至多重投影一次。_resizePending 同时
  // 挡住 webtoon 滚动上报的窗口期——resize 与重投影之间若有迟到的节流上报，会把
  // 「视觉上错误的页」记成语义真值，重投影反而钉死漂移。
  var _reanchorRaf = null;
  window.addEventListener('resize', function(){
    if (!_resizeNeedsAnchor) {
      if (typeof _bzViewportChanged === 'function') _bzViewportChanged();
      return;
    }
    _resizePending = true;
    if (_reanchorRaf) return;
    _reanchorRaf = requestAnimationFrame(function(){
      _reanchorRaf = null;
      _resizePending = false;
      _reanchor();
      // 重投影之前到点的报告会被 _resizePending 挡掉，这里补一条。
      if (_scheduleViewportReport) _scheduleViewportReport();
    });
  });

  // ── 手势消歧（pointer，覆盖触摸/鼠标）──
  // spx：按下时的 PAN_X。松手时「手指横移 − 画布实际横移」= 平移**没吃掉**的
  // 那段（贴边被 _clampPan 钳住的余量），它才参与 swipe 判定。
  var sx = 0, sy = 0, st = 0, spx = 0, has = false;
  // ── 横滑跟手（spread）──
  // 此前横滑是「松手才翻页」：拖动全程页面纹丝不动，松手后才从静止状态播一段
  // 翻页动画——手指走了 200px 页面一像素没动，这就是「滑动翻页不跟手」。现在
  // 横向锁定后 #manga-root 的 translateX 逐帧 = 落位值 + 手指横移（扣掉放大态
  // 平移吃掉的那段），1:1 跟随；松手由 _end 的阈值决定交给 Dart 翻页还是回弹。
  // 拖动中关掉 root 的 transition（否则每一帧都在追一段 ease-out，永远慢半拍），
  // 翻页 / 回弹动画都从手指停下的位置接着走。
  // 跟手只看设置开关（_followActive），**与翻页动画无关**（BUG-3624，对齐 Mihon：
  // ViewPager 的拖动永远跟手，「页面切换动画」只管点按 / 按键翻页）。此前跟手
  // 绑在 slide / cover 上：选了「无 / 淡入淡出」、墨水屏、系统「减弱动态效果」，
  // 或旧版关过「页面切换动画」被迁移成「无」的用户，拖动全程页面纹丝不动、
  // 松手才跳——这正是「不跟手」。动画只决定松手后怎么落位：无动画瞬时落位，
  // 淡入淡出在被拖过之后按平移收尾（手指已经把页面拖走一截，再淡出是两段动作）。
  // 「覆盖」跟手时动的是克隆层（见 _coverDrag），朝没有相邻跨页的方向拖按
  // FOLLOW_EDGE_DAMPING 阻尼，松手回弹，跨章仍交给 Dart。
  // swipe：null = 没有在跟的手势；axis 在越过 SWIPE_SLOP 后锁定为 'x' / 'y'。
  var SWIPE_SLOP = 8;
  var swipe = null;
  var swipeToken = 0;
  // 「放大时拖过边缘翻页」（反馈 EjyFnomM6w）：关掉后，用户放大看细节时拖到边缘
  // 只是贴边，余量不再交给翻页、页面也不跟手——放大看句子时手一滑就翻走是那位
  // 墨水屏用户的原话。未放大 / 只是默认倍率时照常滑动翻页。
  var ZOOMED_EDGE_TURN = ${preferences.zoomedEdgeTurn};
  function _zoomedEdgeTurnBlocked(){
    return !ZOOMED_EDGE_TURN && !IS_WEBTOON && _userZoomedIn();
  }
  function _followActive(){
    return FOLLOW_DRAG && !IS_WEBTOON;
  }
  // 卷页跟手：手指位置（视口比例）转发给 Dart 的 onPageCurlDrag，纸面由 Flutter 覆盖层
  // 画，跨页由 Dart 经 __mangaApplyTranslate 瞬时预览。phase: start / move / end / cancel。
  function _curlSend(phase, x, y, velocity){
    var b = _bridge();
    if (!b) return;
    var w = window.innerWidth || 1, h = window.innerHeight || 1;
    b.callHandler('onPageCurlDrag', phase, x / w, y / h, (velocity || 0) / w,
        sx / w, sy / h);
  }
  var _curlMoveRaf = 0, _curlLastX = 0, _curlLastY = 0;
  function _curlMove(x, y){
    _curlLastX = x; _curlLastY = y;
    if (_curlMoveRaf) return;
    _curlMoveRaf = requestAnimationFrame(function(){
      _curlMoveRaf = 0;
      if (swipe && swipe.curl) _curlSend('move', _curlLastX, _curlLastY, 0);
    });
  }
  function _start(x, y){
    has = true; sx = x; sy = y; st = Date.now(); spx = PAN_X;
    // 新的一次按下：在播的翻页动画直接落到终点，还挂着的上一次松手交接作废。
    _finishPageAnim();
    _dropDragHandoff();
    swipe = {axis: null, base: null, vx: 0, lastX: x, lastT: st, x: 0,
      cover: null, follow: _followActive() && !_zoomedEdgeTurnBlocked()};
  }
  function _swipeMove(x, y){
    if (!has || !swipe || IS_WEBTOON) return;
    var now = Date.now(), dt = Math.max(1, now - swipe.lastT);
    swipe.vx = (x - swipe.lastX) / dt * 1000;
    swipe.lastX = x; swipe.lastT = now;
    if (!swipe.axis) {
      var adx = Math.abs(x - sx), ady = Math.abs(y - sy);
      if (Math.max(adx, ady) < SWIPE_SLOP) return;
      swipe.axis = adx > ady ? 'x' : 'y';
    }
    // 宽页切半（SPLIT_ACTIVE）的翻页是同一跨页内的视图变换，平移整条 strip
    // 露出的是相邻跨页、不是另一半——这种页不跟手，保持松手判定。
    if (swipe.axis !== 'x' || SPLIT_ACTIVE || !swipe.follow) return;
    if (swipe.curl) { _curlMove(x, y); return; }
    if (PAGE_ANIM === 'curl' && ZOOM <= 1.01 && swipe.base === null) {
      swipe.curl = true;
      _curlSend('start', x, y, 0);
      return;
    }
    var root = document.getElementById('manga-root');
    if (!root) return;
    if (swipe.base === null) {
      var spread = root.querySelector('.manga-spread[data-spread="'+CURRENT+'"]');
      swipe.base = spread ? -spread.offsetLeft : 0;
      root.style.transition = 'none';
    }
    // 手指横移 − 画布平移吃掉的那段 = 交给翻页的余量（与 _end 的 ux 同口径）。
    var follow = (x - sx) - (PAN_X - spx);
    // 拖向的相邻跨页：内容左移（follow<0）露出 strip 右边那一屏；RTL 倒序排布时
    // 右边是上一跨页（与 _end 的 swipeRight === IS_RTL 同一镜像）。
    var nb = CURRENT + (((follow < 0) !== IS_RTL) ? 1 : -1);
    var hasNeighbour = follow !== 0 &&
        !!root.querySelector('.manga-spread[data-spread="'+nb+'"]');
    if (follow !== 0 && !hasNeighbour) follow *= FOLLOW_EDGE_DAMPING;
    _hintWillChange(root, PAGE_ANIM_MS + 400);
    // swipe.x 恒记「平移跟手时 strip 该在的位置」：覆盖层被放弃（Dart 换的不是拖向
    // 的那一页）时，降级的平移从这里接着走。
    swipe.x = swipe.base + follow;
    if (PAGE_ANIM === 'cover' && hasNeighbour) { _coverDrag(nb, follow); return; }
    if (swipe.cover) { _coverRemove(swipe.cover); swipe.cover = null; }
    root.style.transition = 'none';
    root.style.transform = 'translateX(' + swipe.x + 'px)';
  }
  // 「覆盖」跟手：动的是克隆层，strip 静止在底图位置。换了拖动方向（目标跨页变了）
  // 就拆掉旧层按新方向重建。
  function _coverDrag(nb, follow){
    var c = swipe.cover;
    if (c && c.to !== nb) { _coverRemove(c); c = null; swipe.cover = null; }
    if (!c) {
      c = _coverBegin(CURRENT, nb);
      if (!c) return;
      swipe.cover = c;
    }
    _hintWillChange(c.layer, PAGE_ANIM_MS + 400);
    _coverPlace(c, _coverStart(c) + follow);
  }
  // 回弹到当前跨页（instant = 瞬时，第二指落下进捏合时用）。
  function _swipeBounce(s, instant){
    var root = document.getElementById('manga-root');
    if (!root) return;
    var cur = _spreadEl(CURRENT);
    var dist = s.cover
        ? Math.abs(_coverStart(s.cover) - s.cover.x)
        : Math.abs((cur ? -cur.offsetLeft : 0) - s.x);
    var ms = instant ? 0 : Math.max(80, Math.round(
        _animMs() * Math.min(1, dist / Math.max(1, window.innerWidth || 1))));
    var done = function(){
      if (s.cover) _coverRemove(s.cover);
      _snapToSpread(CURRENT);
      root.style.transition = '';
    };
    if (ms <= 0 || _animMs() <= 0) { done(); return; }
    if (s.cover) { _coverAnimate(s.cover, _coverStart(s.cover), ms, done); return; }
    root.style.transition = 'transform ' + ms + 'ms ' + PAGE_EASE;
    _translateToSpread(CURRENT);
    _runPageAnim(ms, done);
  }
  // 结束跟手。turning=false：立即回弹到当前跨页。turning=true：只还原
  // transition，返回一个 settle 回调——Dart 处理完翻页请求后调用它：Dart 真换了
  // 页（TURN_SERIAL 变了）就什么都不做，由翻页动画接管；没换（到头 / 分镜翻页 /
  // 换章中）才回弹。新的一次拖动开始后旧 settle 作废。
  function _swipeRelease(turning, instant){
    var s = swipe;
    swipe = null;
    if (s && s.curl) { _curlSend('cancel', 0, 0, 0); return null; }
    if (!s || s.base === null) return null;
    var root = document.getElementById('manga-root');
    if (!root) return null;
    var token = ++swipeToken;
    if (!turning) { _swipeBounce(s, instant); return null; }
    // 页面停在手指松开的位置等 Dart：换了页由 __mangaApplyTranslate 接着走，
    // 没换由下面的 settle 回弹。
    var handoff = {x: s.x, cover: s.cover};
    _dragHandoff = handoff;
    var serial = TURN_SERIAL;
    return function(){
      if (token !== swipeToken || swipe || TURN_SERIAL !== serial) return;
      if (_dragHandoff === handoff) _dragHandoff = null;
      _swipeBounce(s, false);
    };
  }
  // ── 触屏双指捏合缩放 ──
  // 此前触屏**完全无法缩放**：viewport 声明了 user-scalable=no（必须的：浏览器原生
  // 缩放会和 #manga-canvas 的 transform 打架），而 JS 侧没有任何 touch/多指处理。
  // 于是移动端漫画只能看 100%，这也是「缩放极其不灵敏」的一部分。
  // 这里自己实现：记录活跃触点，两指时按距离比例缩放并以两指中点为锚。
  var touchPts = {};
  // 此刻按在屏上的手指数（触摸事件口径）。原生滚动接管后指针序列被取消，has / panDrag 都已
  // 清空，「手指还按着」只有这里知道——自动滚动据此让位。
  var touchHeld = 0;
  // 本轮触摸已被原生滚动接管（指针事件取消、直到全部抬起不再派发）。
  var nativePanOwned = false;
  // 这次按下只是刹住正在滑行的条漫：松手不算单击，否则「点一下停住」会顺带翻一屏 / 弹出栏。
  var tapBrakesScroll = false, lastStripScrollAt = -Infinity;
  // ── 拖动平移 / webtoon 放大态自实现竖滚（BUG-1701、BUG-6960）──
  // - webtoon 未放大：触屏滚动归浏览器（_nativeTouchScroll），这里只管鼠标拖动；
  // - webtoon 放大后：纵向写 window.scrollY（触屏松手带惯性），横向写 PAN_X；
  // - spread：只在放大态平移两轴；未放大时视口内无处可平移，拖动仍是 swipe 翻页。
  // 不按指针类型分叉：鼠标左键拖动与手指是同一语义，只有惯性是触屏独有。
  var panDrag = null;
  var flickRaf = null;
  var flickVy = 0;
  function _stopFlick(){
    if (flickRaf) { cancelAnimationFrame(flickRaf); flickRaf = null; }
    flickVy = 0;
  }
  // PAN 的合法区间：可见内容是**一个跨页**（100vw×100vh；webtoon 横向同宽，纵向归
  // window.scrollY）。#manga-canvas 是 transform-origin:0 0，内容被 scale 后宽
  // vw*ZOOM，于是 PAN_X 只能落在 [vw*(1-ZOOM), 0]——上界 0 = 内容左边缘贴视口左边，
  // 下界 = 右边缘贴视口右边。ZOOM<=1 时区间退化（内容比视口小），此时位置由
  // _recenterPan 居中拥有，不参与钳制。
  //
  // 此前 PAN 完全没有边界：拖动能把页面推出视口且回不来（放大后尤其容易），方向键
  // 平移是离散步进、按几十下必然踩到。钳制放在 _panBy 里，拖动/惯性/方向键三条
  // 平移路径共用同一条规则。
  function _clampPan(){
    if (ZOOM <= 1) return;
    var minX = window.innerWidth * (1 - ZOOM);
    if (PAN_X < minX) PAN_X = minX;
    if (PAN_X > 0) PAN_X = 0;
    if (!IS_WEBTOON) {
      var minY = window.innerHeight * (1 - ZOOM);
      if (PAN_Y < minY) PAN_Y = minY;
      if (PAN_Y > 0) PAN_Y = 0;
    }
  }
  function _panBy(dx, dy){
    var canvasMoved = false;
    if (!PAN_WIDE && _currentPageIsWide() && ZOOM <= 1) return;
    if (IS_WEBTOON) {
      if (dy) _scrollByExact(-dy);
      if (ZOOM > 1 && dx) { PAN_X += dx; canvasMoved = true; }
    } else if (ZOOM > 1) {
      if (dx) { PAN_X += dx; canvasMoved = true; }
      if (dy) { PAN_Y += dy; canvasMoved = true; }
    }
    if (canvasMoved) { _clampPan(); _applyCanvas(); }
  }
  // 方向键平移（Flutter 侧 ShortcutRegistry 驱动，见 MangaReaderInputAction.pan*）。
  // 参数是**视口比例**而不是像素：同一步长在 1080p 和 4K 上手感一致。
  // 符号按「视野怎么动」给（与滚动条直觉一致）：fx>0 = 视野右移，fy>0 = 视野下移；
  // _panBy 的入参是「内容怎么动」，故取负。
  // spread 模式在 ZOOM<=1 时整页已放得下，_panBy 自然 no-op（静默无效，不回落成翻页，
  // 免得和翻页键语义打架）；webtoon 的上下平移恒等于滚动文档，任何倍率都有效。
  window.__mangaPanBy = function(fx, fy){
    if (typeof _resetHoverAnchor === 'function') _resetHoverAnchor();
    _panBy(-window.innerWidth * fx, -window.innerHeight * fy);
  };
  // 松手速度（px/s，向下拖为正）：最近约 100ms 窗口内的平均速度。手指停住
  // 超过 50ms 再抬起视为「按住后松开」，不带惯性。
  function _releaseVelocity(drag, upT){
    var ps = drag.samples;
    if (!ps || ps.length < 2) return drag.vy;
    var last = ps[ps.length - 1];
    if (upT - last.t > 50) return 0;
    var first = ps[0];
    var span = last.t - first.t;
    if (span < 8) return drag.vy;
    return (last.y - first.y) / span * 1000;
  }
  // 惯性：时间常数约 330ms（每秒衰减到 5%），滑行距离约为松手速度 × 0.33s，
  // 接近系统原生滚动的手感；旧值（每秒衰减到 0.2%，时间常数 160ms）一甩就
  // 急刹，读长条漫要不停地反复拨。低于 40px/s 停，阈值挡掉松手时的微抖动。
  function _startFlick(vy){
    if (!IS_WEBTOON || Math.abs(vy) < 80) return;
    flickVy = vy;
    var last = null;
    var step = function(now){
      if (typeof now !== 'number') now = Date.now();
      var dt = last === null ? 16 : Math.min(64, Math.max(1, now - last));
      last = now;
      flickVy *= Math.pow(0.05, dt / 1000);
      if (Math.abs(flickVy) < 40) { _stopFlick(); return; }
      _scrollByExact(-flickVy * dt / 1000);
      flickRaf = requestAnimationFrame(step);
    };
    flickRaf = requestAnimationFrame(step);
  }
  var pinch = null;
  // 双指点按（快速缩回手势之一）：两指先后落下、在 TWO_TAP_MS 内抬起，指距与中点
  // 都几乎没动、倍率没被捏动——它和捏合共用触点表与 pinch 记账，只在第一根手指
  // 抬起（捏合结束）时分流。没选这个手势时一律按捏合处理（吸附 100%）。
  var TWO_TAP_MS = 300, TWO_TAP_SLOP = 24;
  function _isTwoFingerTap(p){
    if (QUICK_ZOOM_GESTURE !== 'two_finger_tap' || IS_WEBTOON || !p) return false;
    if (!(p.t0 > 0) || Date.now() - p.t0 > TWO_TAP_MS) return false;
    var dx = p.cx - p.cx0, dy = p.cy - p.cy0;
    if (dx * dx + dy * dy > TWO_TAP_SLOP * TWO_TAP_SLOP) return false;
    if (p.span > TWO_TAP_SLOP) return false;
    return !(Math.abs(ZOOM - p.zoom) > PINCH_NOOP);
  }
  // 捏合结束后要吞掉配对的松手事件，否则手指抬起会被 _end 判成 swipe 翻页。
  // （注意：本注释随文档注入 WebView，不得出现松手事件的字面名——
  // manga_overlay_html_test 的 C1 不变式按该字面量计数，全文档恰好允许一个。）
  var pinchGuard = false;
  function _pinchGeom(){
    var ids = Object.keys(touchPts);
    if (ids.length < 2) return null;
    var a = touchPts[ids[0]], b = touchPts[ids[1]];
    var dx = a.x - b.x, dy = a.y - b.y;
    return {
      dist: Math.sqrt(dx * dx + dy * dy),
      cx: (a.x + b.x) / 2,
      cy: (a.y + b.y) / 2
    };
  }
  // 捏合的开始 / 移动 / 抬起一指：触点表 touchPts 由调用方先更新好。指针事件与（条漫滚动途中
  // 才落下第二指时的）触摸事件共用这一套，不各记一份基准。
  function _beginPinch(){
    var g = _pinchGeom();
    if (!g || !(g.dist > 0)) return false;
    // 第二指落下：进入捏合，取消已经开始的单指 swipe 计时与拖动。
    // t0 / cx0 / cy0 / span：双指点按判定（_isTwoFingerTap）用的起点与指距变化。
    pinch = {dist: g.dist, zoom: ZOOM, cx: g.cx, cy: g.cy,
      t0: Date.now(), cx0: g.cx, cy0: g.cy, dist0: g.dist, span: 0};
    pinchGuard = true;
    has = false;
    if (typeof _bzTakePress === 'function') _bzTakePress(null);
    // 捏合 = 用户自己接管视图：退出逐格读，保留当前缩放。
    if (typeof _fcExit === 'function') _fcExit(true);
    _cancelLongPress();
    // 跟到一半的页面立即复位（不播回弹），捏合从静止的当前跨页开始。
    _swipeRelease(false, true);
    panDrag = null;
    _stopFlick();
    return true;
  }
  function _movePinch(){
    var g = _pinchGeom();
    if (!pinch || !g || g.dist <= 0) return false;
    pinch.cx = g.cx;
    pinch.cy = g.cy;
    if (pinch.dist0) {
      pinch.span = Math.max(pinch.span, Math.abs(g.dist - pinch.dist0));
    }
    _zoomAbout(
      pinch.zoom * Math.pow(g.dist / pinch.dist, ZOOM_SENS),
      g.cx,
      g.cy
    );
    return true;
  }
  function _releasePinchFinger(){
    // 不足两指即结束捏合并吸附（通常是两指中先抬起的那一指，另一指可能
    // 还在屏上）。剩下那一指仍不恢复 swipe：pinchGuard 等全部手指抬起，
    // 避免捏合尾巴被判成翻页。
    if (Object.keys(touchPts).length < 2) {
      var lastPinch = pinch;
      pinch = null;
      if (_isTwoFingerTap(lastPinch)) {
        // 双指点按 = 快速缩回。两指搭上时的几像素抖动可能已经让倍率动了
        // 一丝，先退回起点倍率（不回报），再从那里缩回目标。
        if (ZOOM !== lastPinch.zoom) {
          _zoomAbout(lastPinch.zoom, lastPinch.cx, lastPinch.cy, true);
        }
        _quickZoom();
      } else {
        _snapPinchZoom(lastPinch.cx, lastPinch.cy, lastPinch.zoom);
      }
      return;
    }
    // 三指及以上抬起一指：参与几何的那一对换了人，按新的一对重定基准，
    // 否则新指距 / 旧基准的比值会让倍率瞬间跳变。起点倍率保留，吸附判据
    // 仍以整次捏合开始时为准。
    var rg = _pinchGeom();
    if (rg && rg.dist > 0) {
      pinch.dist = rg.dist * Math.pow(pinch.zoom / ZOOM, 1 / ZOOM_SENS);
      pinch.cx = rg.cx;
      pinch.cy = rg.cy;
    }
  }
  // Niratan-style hit testing: regions are explicit character rectangles.
  // Use a constant 4 screen-pixel slop at every zoom and choose the smallest
  // overlapping region, instead of asking browser caret geometry to guess.
  function _hitOcrChar(x, y){
    // 落点在气泡放大浮层里：只在浮层的克隆字格里挑。浮层下面被盖住的原图字格也在
    // elementsFromPoint 的结果里，而且面积更小，不限定就会被「最小面积」选中。
    var scope = typeof _bzScopeAt === 'function' ? _bzScopeAt(x, y) : null;
    var stack = document.elementsFromPoint ? document.elementsFromPoint(x, y) : [];
    var page = scope, exact = [];
    for (var i = 0; i < stack.length; i++) {
      var el = stack[i];
      var charEl = el.closest && el.closest('.ocr-char');
      if (charEl && scope && !scope.contains(charEl)) charEl = null;
      if (charEl && exact.indexOf(charEl) < 0) exact.push(charEl);
      if (!page && el.closest) page = el.closest('.manga-page');
    }
    var candidates = exact;
    if (!candidates.length && page) {
      candidates = Array.prototype.slice.call(page.querySelectorAll('.ocr-char'));
    }
    var best = null, bestArea = Infinity;
    for (var j = 0; j < candidates.length; j++) {
      var candidate = candidates[j];
      var r = candidate.getBoundingClientRect();
      if (x < r.left - 4 || x > r.right + 4 ||
          y < r.top - 4 || y > r.bottom + 4) continue;
      var area = Math.max(0.01, r.width * r.height);
      if (area < bestArea) { best = candidate; bestArea = area; }
    }
    return best;
  }
  // 三态结果：'miss' 没点到字；'same' 点的就是当前已选的字（点击路径按开关语义
  // 清掉选区，悬停路径原样保留）；'hit' 选中了新字、onTextSelected 随后由
  // fushiSelection 触发。Dart 侧的 barrier 转发（BUG-2553）要靠这个区分
  // 「换词」和「点空白 / 再点同一个词 → 关弹窗」。
  function _selectOcrCharDetail(x, y, fromHover){
    var charEl = _hitOcrChar(x, y);
    var selection = window.fushiSelection;
    if (!charEl || !selection) return 'miss';
    var node = charEl.firstChild;
    if (!node || node.nodeType !== Node.TEXT_NODE) return 'miss';
    window.__mangaLastOcrHit = {
      text: node.textContent || '',
      orientation: charEl.getAttribute('data-ocr-orientation') || '',
      x: x, y: y, zoom: ZOOM
    };
    // BUG-4361：「同一个词」按归一后的词首判定（与 fushiSelection.selectText 的去重同一
    // 判据）。拉丁词首回退会跨字格，点 WELL 的 E 时选区起点是 W 字格——只比被点字格
    // 本身，悬停在同词别的字母上会重复查词、再点同词也不再是「取消」。
    var tapStart = selection.selectionStartFor(node, 0);
    if (selection.selection &&
        selection.selection.startNode === tapStart.node &&
        selection.selection.startOffset === tapStart.offset) {
      if (fromHover) return 'same';
      selection.clearSelection();
      return 'same';
    }
    selection.clearSelection();
    selection.selectFromPosition(node, 0, 40, x, y, fromHover);
    var bridge = _bridge();
    if (bridge) bridge.callHandler('onMangaOcrHitDebug',
      JSON.stringify(window.__mangaLastOcrHit));
    return 'hit';
  }
  function _selectOcrChar(x, y, fromHover){
    return _selectOcrCharDetail(x, y, fromHover) !== 'miss';
  }
  // BUG-2553：查词弹窗一开，Flutter 侧全屏 dismiss barrier 盖在 WebView 之上，
  // 底下的指针抬起事件一个都收不到——此前「点另一个词」= 点 barrier = 清整栈，
  // 第二次点击才到得了这里。Dart 把 barrier 上的点击/Shift 悬停逆映成 CSS 坐标
  // 转发到这两个入口：点击回三态字符串让 Dart 决定换词还是关栈；悬停只报是否命中。
  // 气泡放大：barrier 上的第二击（双击气泡 / 浮层里再双击）与「点浮层外」先由
  // _bzBarrierTap 判，返回 'zoom' / 'miss'（都 ≠ 'hit'，Dart 照常关弹窗）。
  window.__mangaBarrierTapAt = function(x, y){
    try {
      var zoomVerdict = typeof _bzBarrierTap === 'function' ? _bzBarrierTap(x, y) : null;
      if (zoomVerdict) return zoomVerdict;
      var verdict = _selectOcrCharDetail(x, y, false);
      if (typeof _bzNoteBarrierTap === 'function') _bzNoteBarrierTap(x, y);
      return verdict;
    } catch (e) { return 'miss'; }
  };
  window.__mangaBarrierHoverAt = function(x, y){
    try {
      if (typeof HOVER_HOST !== 'undefined' && !HOVER_HOST && x >= 0 && y >= 0) {
        shiftHoverX = x; shiftHoverY = y;
      }
      // Dart 只在显式查词意图（按住查词修饰键 / 开了悬停自动查词）下转发 barrier 悬停，
      // 显式查词优先于悬停放大（_bzHoverTrigger），这里不用再判放大。
      return _selectOcrChar(x, y, true);
    } catch (e) { return false; }
  };
  // Desktop Shift-hover lookup: mirror the EPUB reader's hover path. Remember
  // the last pointer position so pressing the lookup modifier over a stationary
  // cursor looks up immediately (Issue #6274).
  //
  // 位置与去重锚是两份状态（与 selection.js 的 __fushiInstallHoverLookup 同口径）：位置
  // （hoverPointer*）只有鼠标离开 / 失焦才清；去重锚（shiftHover*，「这一点已经查过」）在
  // 滚动 / 翻页 / 缩放 / 平移 / 弹窗关闭时复位——鼠标没动，下面换了内容。
  var shiftHoverX = -1, shiftHoverY = -1;
  var hoverPointerX = -1, hoverPointerY = -1;
  // 宿主说鼠标已不在本页上（理由见 selection.js 的 _hoverPointerAway）。
  var hoverPointerAway = false;
  var HOVER_HOST = $hostHoverLookup;
  var HOVER_LOOKUP_ON_HOVER = ${preferences.lookupOnHover};
  var HOVER_KEY_DEFAULT = '$hoverKey';
  var HOVER_KEY_NAME_DEFAULT = '${hoverKeyName ?? _mangaHoverKeyNameFor(hoverKey)}';
  window.__fushiHoverKey = window.__fushiHoverKey || HOVER_KEY_DEFAULT;
  window.__fushiHoverKeyName = window.__fushiHoverKeyName || HOVER_KEY_NAME_DEFAULT;
  function _mangaHoverKeyFlag(){ return window.__fushiHoverKey || HOVER_KEY_DEFAULT; }
  function _mangaHoverKeyName(){
    if (window.__fushiHoverKeyName) return window.__fushiHoverKeyName;
    var flag = _mangaHoverKeyFlag();
    if (flag === 'ctrlKey') return 'Control';
    if (flag === 'altKey') return 'Alt';
    if (flag === 'metaKey') return 'Meta';
    return 'Shift';
  }
  function _mangaIsEditableNode(node){
    for (var n = node && node.nodeType === 1 ? node : node && node.parentElement;
         n && n.nodeType === 1; n = n.parentElement) {
      var tag = n.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || n.isContentEditable) return true;
    }
    return false;
  }
  function _mangaIsPureHoverModifierKeydown(e){
    if (!e || e.repeat || e.isComposing) return false;
    var flag = _mangaHoverKeyFlag();
    if (e.key !== _mangaHoverKeyName()) return false;
    if (flag !== 'shiftKey' && e.shiftKey) return false;
    if (flag !== 'ctrlKey' && e.ctrlKey) return false;
    if (flag !== 'altKey' && e.altKey) return false;
    if (flag !== 'metaKey' && e.metaKey) return false;
    return true;
  }
  function _resetHoverAnchor(){ shiftHoverX = -1; shiftHoverY = -1; }
  function _forgetHoverPointer(){
    hoverPointerX = -1; hoverPointerY = -1;
    _resetHoverAnchor();
  }
  function _mangaTriggerHoverLookup(){
    if (HOVER_HOST || hoverPointerAway) return false;
    if (hoverPointerX < 0 || hoverPointerY < 0) return false;
    var dx = hoverPointerX - shiftHoverX, dy = hoverPointerY - shiftHoverY;
    if (shiftHoverX >= 0 && dx * dx + dy * dy < 16) return false;
    shiftHoverX = hoverPointerX; shiftHoverY = hoverPointerY;
    return _selectOcrChar(hoverPointerX, hoverPointerY, true);
  }
  document.addEventListener('mousemove', function(e){
    if (HOVER_HOST) return;
    if (e.clientX >= 0 && e.clientY >= 0) {
      hoverPointerX = e.clientX; hoverPointerY = e.clientY;
    } else {
      _forgetHoverPointer();
      return;
    }
    var keyFlag = _mangaHoverKeyFlag();
    var keyHeld = !!e[keyFlag];
    if (!keyHeld && !HOVER_LOOKUP_ON_HOVER) { shiftHoverX = -1; shiftHoverY = -1; return; }
    if (typeof _bzBlocksHoverLookup === 'function' &&
        _bzBlocksHoverLookup(e.clientX, e.clientY, !!e.ctrlKey, keyHeld)) { shiftHoverX = -1; shiftHoverY = -1; return; }
    var dx = e.clientX - shiftHoverX, dy = e.clientY - shiftHoverY;
    if (shiftHoverX >= 0 && dx * dx + dy * dy < 16) return;
    shiftHoverX = e.clientX; shiftHoverY = e.clientY;
    _selectOcrChar(e.clientX, e.clientY, true);
  }, {passive:true});
  window.__mangaTriggerHoverLookup = _mangaTriggerHoverLookup;
  window.__fushiResetHoverAnchor = _resetHoverAnchor;
  window.__fushiHoverPointerEntered = function(x, y){
    hoverPointerAway = false;
    hoverPointerX = x; hoverPointerY = y;
  };
  window.__fushiHoverPointerLeft = function(){
    hoverPointerAway = true;
    _forgetHoverPointer();
  };
  document.addEventListener('keydown', function(e){
    if (HOVER_HOST) return;
    if (!_mangaIsPureHoverModifierKeydown(e)) return;
    if (_mangaIsEditableNode(e.target) || _mangaIsEditableNode(document.activeElement)) return;
    _mangaTriggerHoverLookup();
  }, true);
  document.addEventListener('mouseleave', _forgetHoverPointer);
  document.addEventListener('mouseout', function(e){
    if (!e || (!e.relatedTarget && !e.toElement)) _forgetHoverPointer();
  });
  if (typeof window.addEventListener === 'function') {
    window.addEventListener('blur', _forgetHoverPointer);
    window.addEventListener('scroll', _resetHoverAnchor, {passive: true});
  }
  window.__mangaHoverLookupReady = true;
  // 点击热区翻页。此前漫画**没有任何点击翻页手段**：_onTap 命中不到 OCR 就只报
  // onTapEmpty（Dart 侧只回收焦点），触屏用户只能靠 swipe。
  //
  // 热区表由 Dart 的 mangaTapZones() 算好后注入（每项 [left,top,width,height,
  // forward]，视口归一化 0..1），**阅读方向镜像已经在 Dart 侧做完**，这里不得再
  // 镜像一次。JS 只做遍历命中这一件事：几何和镜像有单测钉着，注入后的脚本不必再
  // 靠人眼复核。命中不到的区域（如 left_right 布局的中央）仍走 onTapEmpty，把
  // 查词 / 呼出 chrome / 双击缩放留给它。
  var TAP_ZONE_PAGING = $tapZonePaging;
  var IS_RTL = $rtl;
  var TAP_ZONES = [$tapZonesJs];
  if (${preferences.showTapZonesOverlay} && TAP_ZONE_PAGING) {
    var navigationHint=document.createElement('div');navigationHint.id='manga-navigation-hint';
    TAP_ZONES.forEach(function(zone){
      var tile=document.createElement('span');
      tile.style.cssText='left:'+zone[0]*100+'%;top:'+zone[1]*100+'%;width:'+zone[2]*100+'%;height:'+zone[3]*100+'%;';
      tile.textContent=IS_WEBTOON ? (zone[4]?'↓':'↑') : ((zone[4]!==IS_RTL)?'→':'←');
      navigationHint.appendChild(tile);
    });document.body.appendChild(navigationHint);
  }
  function _dismissStartupHints(){
    ['manga-navigation-hint','manga-mode-hint'].forEach(function(id){var node=document.getElementById(id);if(node)node.remove();});
  }
  document.addEventListener('pointerdown',_dismissStartupHints,{once:true,passive:true});
  setTimeout(_dismissStartupHints,3000);
  function _tapZoneTurn(x, y){
    if (!TAP_ZONE_PAGING) return null;
    var w = window.innerWidth || 1, h = window.innerHeight || 1;
    var nx = x / w, ny = y / h;
    for (var i = 0; i < TAP_ZONES.length; i++){
      var z = TAP_ZONES[i];
      if (nx >= z[0] && nx < z[0] + z[2] && ny >= z[1] && ny < z[1] + z[3]) {
        return z[4] ? 'next' : 'prev';
      }
    }
    return null;
  }
  // webtoon 没有「页」可翻，热区改为滚动一屏（留 10% 重叠，避免跨越处的一行字
  // 恰好被跳过）。走 window.scrollBy 与拖动/惯性同一个纵向拥有者（scrollY），
  // 进度回报 onMangaScroll 照常触发。
  function _tapScroll(dir){
    window.scrollBy(0, dir * (window.innerHeight || 0) * 0.9);
  }
  // 反馈 4f837TzXb-：热区和空白处共用双击窗口。查词与气泡在入口同步处理，
  // 只有翻页、条漫滚动、切换悬浮栏需要等第二击，双击时取消第一击的动作。
  // The window stays enabled when animation is disabled: Mihon separates the
  // double-tap gesture from its visual zoom animation.  A zero timeout would
  // make every double tap two independent empty taps.
  var DBL_MS = ${doubleTapAnimationMs.clamp(100, 600)}, DBL_SLOP = 30;
  var pendingTap = null, dblArmed = false;
  function _sendSingleTap(zone){
    if (zone && IS_WEBTOON) { _tapScroll(zone === 'next' ? 1 : -1); return; }
    var b = _bridge();
    if (!b) return;
    if (zone) b.callHandler('onMangaTurn', zone);
    else b.callHandler('onTapEmpty');
  }
  function _cancelPendingTap(){
    if (!pendingTap) return;
    clearTimeout(pendingTap.timer);
    pendingTap = null;
  }
  function _matchesPendingTap(x, y){
    if (!pendingTap || Date.now() - pendingTap.time > DBL_MS) return false;
    var dx = x - pendingTap.x, dy = y - pendingTap.y;
    return dx * dx + dy * dy <= DBL_SLOP * DBL_SLOP;
  }
  // IDF2uWUvlf：以第二击按下为准，按住期间不能让第一击的定时器误翻页。
  function _armDoubleTapOnDown(x, y){
    dblArmed = _matchesPendingTap(x, y);
    if (dblArmed) _cancelPendingTap();
  }
  function _consumeDoubleTap(x, y){
    var matched = dblArmed || _matchesPendingTap(x, y);
    dblArmed = false;
    if (matched) _cancelPendingTap();
    return matched;
  }
  function _deferSingleTap(x, y, zone){
    if (pendingTap) {
      // 不同位置的独立点击不能吞掉前一次翻页。连续空白点击照旧只切一次栏。
      var previous = pendingTap.zone;
      _cancelPendingTap();
      if (previous || zone) _sendSingleTap(previous);
    }
    pendingTap = {x:x, y:y, time:Date.now(), zone:zone, timer:setTimeout(function(){
      pendingTap = null;
      _sendSingleTap(zone);
    }, DBL_MS)};
  }
  function _onTap(x, y){
    var b = _bridge();
    if (!b) return;
    // 气泡放大先判：双击气泡（第一击已零延迟查词，这里撤回）/ 点浮层外收起。
    if (typeof _bzOnTap === 'function' && _bzOnTap(x, y)) return;
    if (_selectOcrChar(x, y, false)) return;
    var zone = _tapZoneTurn(x, y);
    // 放大看细节时点左右不翻页（BUG-3634）：此时画面只露出页面的一块，热区
    // 是按视口划的，点哪都可能落进翻页区，读者只想点一下收起工具栏或双击
    // 缩回，却被翻走。放大态这一击落到下面的空白点语义（双击缩回 / 切悬浮栏）；
    // 翻页靠贴边后继续拖（_end 的平移余量判据）。webtoon 的热区是纵向滚一屏，
    // 放大后仍是导航，照常生效。
    if (zone && !IS_WEBTOON && _userZoomedIn()) zone = null;
    // 失败页只在热区外允许重取，保留从失败页翻走的入口。
    if (!zone && _retryFailedPageAt(x, y)) return;
    if (IS_WEBTOON && !${preferences.webtoonDoubleTapZoom}) {
      _sendSingleTap(zone);
      return;
    }
    if (_consumeDoubleTap(x, y)) {
      _doubleTapZoom(x,y);
      return;
    }
    _deferSingleTap(x, y, zone);
  }
  function _end(x, y){
    // 无配对 pointerdown（has=false）：合成事件或捕获丢失，没有位移可判 swipe →
    // 只能是 tap，直接走 tap 路径（不丢选词）。
    if (!has) { _swipeRelease(false); _onTap(x, y); return; }
    has = false;
    // 卷页跟手：提交 / 回卷由 Dart 控制器按同一组阈值判，这里只交出松手。
    if (swipe && swipe.curl) {
      var curlSwipe = swipe;
      swipe = null;
      _curlSend('end', x, y, curlSwipe.vx / 1000);
      return;
    }
    var dx = x - sx, dy = y - sy, el = Date.now() - st;
    var ax = Math.abs(dx), ay = Math.abs(dy);
    // 松手瞬时速度（最后一段 pointermove，px/s）：跟手之后手势的意图看的是
    // 「最后往哪甩」——拖过阈值再往回甩是取消，与 Mihon 的 ViewPager 同口径。
    var rvx = swipe ? swipe.vx : 0;
    // 放大态（ZOOM>1）的拖动先被 _panBy 消费为平移（放大后必须能看页面各处）；
    // 只有平移**贴边后没吃掉**的横向余量才算翻页 swipe——与 Mihon、与滚轮的
    // 「能平移就平移，贴边才翻页」（BUG-1760）同一口径。未放大时 _panBy 不动
    // PAN_X，余量 = 整段位移，判据与从前逐字一致。
    //
    // 此前这里是硬性的 `ZOOM <= 1`：捏合缩回「看起来贴合」时常停在 101%~105%，
    // 画面与贴合无从分辨，可左右滑永远只是挪几像素的平移、一页也翻不动，
    // 只剩点边缘能翻（用户 2026-10-02「划不动」）。
    var ux = dx - (PAN_X - spx), aux = Math.abs(ux);
    var vel = aux / Math.max(1, el) * 1000;
    var flingBack = rvx * ux < 0 && Math.abs(rvx) >= 900;
    // 跟手态：拖过 FOLLOW_COMMIT 个视口宽，或往翻页方向甩得够快（px/ms）才提交，
    // 否则回弹。没跟手（动画关 / 淡入淡出 / 设置关）沿用固定像素阈值。
    // 两组阈值都随「滑动翻页灵敏度」缩放（R721ZgWVSB），见下方 __mangaSetSwipeThresholds。
    var followed = !!(swipe && swipe.follow && swipe.base !== null);
    var commit;
    if (followed) {
      var flingVel = Math.max(vel, (ux > 0 ? rvx : -rvx)) / 1000;
      commit = aux > FOLLOW_COMMIT * (window.innerWidth || 1) ||
          (aux >= FOLLOW_FLING_MIN_PX && flingVel > FOLLOW_FLING);
    } else {
      commit = aux >= SWIPE_DIST || (aux >= SWIPE_FAST_DIST && vel >= SWIPE_FAST_VEL);
    }
    if (!IS_WEBTOON && ax > ay && (ux > 0) === (dx > 0) && !flingBack &&
        commit && !_zoomedEdgeTurnBlocked()) {
      var settle = _swipeRelease(true);
      var b = _bridge();
      if (!b) { if (settle) settle(); return; }
      // swipe 跟手：拖动内容向左（dx<0）露出的是 strip **右边**那一跨页。右边是哪
      // 一页取决于几何顺序——LTR 正序时右边是 next，RTL 倒序时右边是 prev（见文档
      // 生成处的 spreadOrder）。所以必须按 IS_RTL 镜像，RTL 下「向右滑 = 下一页」，
      // 与 Mihon 等 RTL 阅读器一致。
      //
      // 旧注释声称「dir 由 Dart 端依据阅读方向 clamp」——Dart 侧（_onMangaTurn）只有
      // `next ? +1 : -1` 和边界钳位，从来没有方向 clamp，按那句推理必然推错。
      var swipeRight = dx > 0;
      var answer = b.callHandler('onMangaTurn',
          (swipeRight === IS_RTL) ? 'next' : 'prev');
      // Dart 的处理器在翻页请求处理完（含换章）才答复。
      if (settle) {
        if (answer && answer.then) answer.then(settle, settle); else settle();
      }
    } else {
      _swipeRelease(false);
      if (ax < TAP_BOX && ay < TAP_BOX && el < 500) _onTap(x, y);
    }
  }
  // ── 滑动翻页提交阈值 ──
  // 漫画单独的「滑动翻页灵敏度」（偏好 manga_swipe_page_turn_sensitivity，值越大越灵敏）
  // 缩放后的阈值，由 Dart 的 mangaSwipeThresholds 算好注入——JS 不自己算，避免两边各写
  // 一份公式。跟手：拖过 FOLLOW_COMMIT 个视口宽，或位移 ≥ FOLLOW_FLING_MIN_PX 且往翻页方向
  // 甩速 > FOLLOW_FLING（px/ms）；不跟手：≥ SWIPE_DIST，或 ≥ SWIPE_FAST_DIST 且平均速度
  // ≥ SWIPE_FAST_VEL（px/s）。像素阈值下界恒为 TAP_BOX（Dart 侧夹好），不吃掉单击。
  // 运行中改设置经 __mangaSetSwipeThresholds 换值，不重建文档。
  var TAP_BOX = $kMangaSwipeTapBoxPx;
  var FOLLOW_COMMIT, FOLLOW_FLING, FOLLOW_FLING_MIN_PX;
  var SWIPE_DIST, SWIPE_FAST_DIST, SWIPE_FAST_VEL;
  window.__mangaSetSwipeThresholds = function(t){
    if (!t) return;
    function num(v, lo){ v = Number(v); return isFinite(v) && v >= lo ? v : null; }
    var c = num(t.followCommit, 0.01), f = num(t.followFling, 0.01),
        m = num(t.followFlingMinPx, TAP_BOX), d = num(t.dist, TAP_BOX),
        fd = num(t.fastDist, TAP_BOX), fv = num(t.fastVel, 1);
    if (c === null || f === null || m === null || d === null || fd === null ||
        fv === null) return;
    FOLLOW_COMMIT = c; FOLLOW_FLING = f; FOLLOW_FLING_MIN_PX = m;
    SWIPE_DIST = d; SWIPE_FAST_DIST = fd; SWIPE_FAST_VEL = fv;
  };
  window.__mangaSetSwipeThresholds(${mangaSwipeThresholdsJs(mangaSwipeThresholds(swipeSensitivity))});
  // 触屏长按页图 → Dart 弹全局图片动作面板（保存 / 分享，image_actions_sheet.dart），
  // 作用于**被按住的那一页**（条漫 / 双页模式下命中的那页，不是当前跨页）。
  // 漫画页的触屏手势里长按原本是空的：单击 = OCR 查词 / 热区翻页 / 空白切栏，
  // 双击 = 缩放，拖动 = 翻页 / 平移 / 条漫滚动，双指 = 捏合；按住超过 500ms 的
  // 松手本来就不算单击（_end 的 el < 500），所以长按不抢任何已有功能。
  // 鼠标走右键菜单（onMangaContextMenu），这里只认触摸主触点。
  // 取消判据：移动超过 LONG_PRESS_SLOP、第二指落下（捏合）、松手 / 被系统夺走。
  // 触发后本次按压作废：跟手回弹、挂起的空白单击与双击武装清掉，松手不再走
  // 单击 / swipe 路径。
  var LONG_PRESS_MS = 500, LONG_PRESS_SLOP = 10;
  var longPress = null, longPressFired = null;
  // 桌面鼠标在 OCR 字格上左键拖动 = 原生文字选区（enableMouseTextSelection）。
  // 与上面的长按状态同属本节按下 / 松手 / 取消监听共用的状态机：
  // 左键落在 .ocr-char 上先记下起点；pointermove 越过 4px 才判成拖选，此后整段
  // 手势交给 WebView 原生维护选区，松手不走单击 / swipe。没拖动的左键点击照旧是单击，
  // 触屏的长按 / 滑动 / 捏合不受影响（只认 pointerType === 'mouse'）。
  var mouseOcrSelectionEnabled = ${enableMouseTextSelection ? 'true' : 'false'} &&
      !!(window.matchMedia && window.matchMedia('(any-pointer:fine)').matches);
  var mouseOcrSelection = null;
  function _mangaPageIndexAt(x, y){
    var stack = document.elementsFromPoint ? document.elementsFromPoint(x, y) : [];
    for (var i = 0; i < stack.length; i++) {
      var el = stack[i];
      // 气泡放大浮层里的克隆页（.manga-zoom-page）保留 data-page，按本页处理。
      var page = el.closest
          ? (el.closest('.manga-page') || el.closest('.manga-zoom-page')) : null;
      // 翻页动画的克隆层摘掉了 data-page，不认；加载失败页没有图可存。
      if (!page || !page.hasAttribute('data-page')) continue;
      if (page.getAttribute('data-load-failed') === '1') return null;
      var index = Number(page.getAttribute('data-page'));
      return isFinite(index) && index >= 0 ? index : null;
    }
    return null;
  }
  function _cancelLongPress(){
    if (longPress) { clearTimeout(longPress.timer); longPress = null; }
  }
  // 复制 OCR 文本（反馈 hjUlprxxKI）：长按 / 右键落点所在 OCR 文本块的句子分组号
  // （data-manga-sentence-group，与 Dart 侧 mangaBlockSentenceGroups 同一次分组），
  // 只认属于 [page] 那页的块；没点中文本块返回 null。字格优先走查词同一套命中
  // （_hitOcrChar，4px 余量），带字格的块整块 pointer-events:none，所以从字格向上
  // 找所属文本块；无字格的块直接是命中元素。
  function _ocrSentenceGroupAt(x, y, page){
    var hits = [];
    var charEl = typeof _hitOcrChar === 'function' ? _hitOcrChar(x, y) : null;
    if (charEl) hits.push(charEl);
    var stack = document.elementsFromPoint ? document.elementsFromPoint(x, y) : [];
    for (var i = 0; i < stack.length; i++) hits.push(stack[i]);
    for (var j = 0; j < hits.length; j++) {
      var box = hits[j].closest ? hits[j].closest('.ocr-box') : null;
      if (!box) continue;
      var owner = box.closest
          ? (box.closest('.manga-page') || box.closest('.manga-zoom-page')) : null;
      if (!owner || Number(owner.getAttribute('data-page')) !== page) continue;
      var group = Number(box.getAttribute('data-manga-sentence-group'));
      if (isFinite(group) && group >= 0) return group;
    }
    return null;
  }
  // 长按 / 右键上报给 Dart 的落点信息：页号（命中不到页为 null）与文本块分组号
  // （没点中文本块时不带 group 字段）。
  function _ocrHitPayload(x, y, page){
    var payload = {page: page};
    if (page !== null) {
      var group = _ocrSentenceGroupAt(x, y, page);
      if (group !== null) payload.group = group;
    }
    return payload;
  }
  // 在右键按下时冻结桌面原生拖选。只认落在选区矩形里的那一次，
  // 防止换页或右键另一句时把旧选区当成新收藏。触屏长按始终取整句。
  function _mangaSelectedTextAt(x, y){
    if (!mouseOcrSelectionEnabled || !window.getSelection) return null;
    var selection = window.getSelection();
    if (!selection || selection.isCollapsed || !selection.rangeCount) return null;
    var rects = selection.getRangeAt(0).getClientRects();
    for (var i = 0; i < rects.length; i++) {
      var r = rects[i];
      if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) {
        return selection.toString().trim() || null;
      }
    }
    return null;
  }
  function _armLongPress(e){
    _cancelLongPress();
    longPressFired = null;
    if (e.pointerType !== 'touch' || !e.isPrimary) return;
    var lp = {id: e.pointerId, x: e.clientX, y: e.clientY, timer: null};
    lp.timer = setTimeout(function(){
      if (longPress === lp) _fireLongPress();
    }, LONG_PRESS_MS);
    longPress = lp;
  }
  function _moveLongPress(e){
    if (!longPress || longPress.id !== e.pointerId) return;
    var dx = e.clientX - longPress.x, dy = e.clientY - longPress.y;
    if (dx * dx + dy * dy > LONG_PRESS_SLOP * LONG_PRESS_SLOP) _cancelLongPress();
  }
  function _fireLongPress(){
    var lp = longPress;
    longPress = null;
    if (!lp || pinch || pinchGuard) return;
    var page = _mangaPageIndexAt(lp.x, lp.y);
    if (page === null) return;
    longPressFired = lp.id;
    has = false;
    _swipeRelease(false);
    panDrag = null;
    _cancelPendingTap();
    dblArmed = false;
    var b = _bridge();
    if (b) b.callHandler('onMangaPageLongPress',
        JSON.stringify(_ocrHitPayload(lp.x, lp.y, page)));
  }
  // 松手时：本指已触发长按就吞掉这次松手（返回 true）。
  function _consumeLongPressRelease(id){
    _cancelLongPress();
    if (longPressFired !== null && longPressFired === id) {
      longPressFired = null;
      return true;
    }
    return false;
  }
  // 中键 / 侧键：带落点（与右键菜单同一份 _ocrHitPayload）回传 Dart，由绑定判定是不是
  // 有声书的「跳到点击句」（onMangaPointerSeek，与小说阅读器 onPointerSeek 同构）。
  // 鼠标专属：触屏合成事件 button 恒 0。右键另有菜单 / 拖拽平移，不走这里。漫画页
  // 自己绑了的键被鼠标桥在捕获阶段截走，到不了这里。preventDefault 压掉中键自动滚动。
  document.addEventListener('mousedown', function(e){
    if (e.button === 0 || e.button === 2) return;
    e.preventDefault();
    var b = _bridge();
    if (!b) return;
    b.callHandler('onMangaPointerSeek', e.button,
        JSON.stringify(_ocrHitPayload(e.clientX, e.clientY,
            _mangaPageIndexAt(e.clientX, e.clientY))));
  }, {passive: false});
  document.addEventListener('pointerdown', function(e){
    if (mouseOcrSelectionEnabled && e.pointerType === 'mouse' &&
        e.button === 0 && e.target && e.target.closest &&
        e.target.closest('.ocr-char')) {
      mouseOcrSelection = {id:e.pointerId, x:e.clientX, y:e.clientY, dragging:false};
    } else if (e.button === 0) {
      mouseOcrSelection = null;
    }
    if (e.pointerType === 'touch') {
      // 触点表只靠「松手 / 取消」事件删条目，而这两个事件不保证到得了 document：
      // 手指按在随后被移出 DOM 的节点上（__mangaReplaceOcr 换掉 OCR 层、覆盖翻页
      // 拆掉克隆层），松手事件派给已脱离文档的节点，传播路径里没有 document。
      // 漏删的那根「幽灵指」会永久留在表里：下一次单指拖动被当成与它的捏合（大
      // 滑动 = 指距暴涨 = 放大到上限），pinchGuard 又要等表清空才解除，之后一切点击
      // 与滑动都被吞（卡死）。浏览器自己的 isPrimary 是权威信号：主触点 = 此刻屏上
      // 没有任何其它触摸指针，所以这是新一轮手势，表里剩下的全是幽灵，清空重来。
      if (e.isPrimary) {
        touchPts = {};
        pinch = null;
        pinchGuard = false;
        nativePanOwned = false;
      }
      touchPts[e.pointerId] = {x: e.clientX, y: e.clientY};
      if (_beginPinch()) return;
    }
    if (e.button === 2) {
      rightDrag = {
        selectedText:_mangaSelectedTextAt(e.clientX, e.clientY),
        startX:e.clientX, startY:e.clientY,
        lastX:e.clientX, lastY:e.clientY, moved:false
      };
      e.preventDefault();
      return;
    }
    if (e.button !== 0) return;
    // 按在打开的气泡放大浮层里：这次按压归浮层（点字查词 / 左右滑换气泡 / 再双击收起）。
    if (typeof _bzPointerDown === 'function' && _bzPointerDown(e)) return;
    tapBrakesScroll = IS_WEBTOON && e.pointerType === 'touch' &&
        performance.now() - lastStripScrollAt < 100;
    // 触屏惯例：滑动中按下即刹车（含纵向分页的平滑翻页滚动）。
    _stopFlick();
    _stopScrollAnim();
    panDrag = {
      id: e.pointerId, lastX: e.clientX, lastY: e.clientY,
      lastT: Date.now(), vy: 0, touch: e.pointerType === 'touch',
      samples: [{t: e.timeStamp, y: e.clientY}]
    };
    _armDoubleTapOnDown(e.clientX, e.clientY);
    _armLongPress(e);
    _start(e.clientX, e.clientY);
  }, {passive: true});
  document.addEventListener('pointermove', function(e){
    if (e.pointerType !== 'touch') return;
    _moveLongPress(e);
    if (!touchPts[e.pointerId]) return;
    touchPts[e.pointerId] = {x: e.clientX, y: e.clientY};
    if (pinch && _movePinch()) e.preventDefault();
  }, {passive: false});
  document.addEventListener('pointerup', function(e){
    var bzp = typeof _bzTakePress === 'function' ? _bzTakePress(e.pointerId) : null;
    var textDrag = mouseOcrSelection &&
        mouseOcrSelection.id === e.pointerId && mouseOcrSelection.dragging;
    if (mouseOcrSelection && mouseOcrSelection.id === e.pointerId) {
      mouseOcrSelection = null;
    }
    if (textDrag) {
      if (panDrag && panDrag.id === e.pointerId) panDrag = null;
      has = false;
      _swipeRelease(false);
      return;
    }
    var drag = (panDrag && panDrag.id === e.pointerId) ? panDrag : null;
    if (drag) panDrag = null;
    if (_consumeLongPressRelease(e.pointerId)) {
      if (e.pointerType === 'touch') delete touchPts[e.pointerId];
      return;
    }
    if (e.pointerType === 'touch') {
      delete touchPts[e.pointerId];
      if (pinch) {
        _releasePinchFinger();
        return;
      }
      if (pinchGuard) {
        if (Object.keys(touchPts).length === 0) pinchGuard = false;
        return;
      }
      if (drag && drag.touch && !_nativeTouchScroll()) _startFlick(_releaseVelocity(drag, e.timeStamp));
    }
    if (bzp && e.button === 0) { _bzRelease(bzp, e.clientX, e.clientY); return; }
    if (e.button === 2) {
      var drag = rightDrag;
      rightDrag = null;
      e.preventDefault();
      if (drag && !drag.moved) {
        var b = _bridge();
        if (b) {
          var hit = _ocrHitPayload(e.clientX, e.clientY,
              _mangaPageIndexAt(e.clientX, e.clientY));
          if (drag.selectedText && hit.group != null) hit.selectedText = drag.selectedText;
          hit.x = e.clientX;
          hit.y = e.clientY;
          b.callHandler('onMangaContextMenu', JSON.stringify(hit));
        }
      }
      return;
    }
    if (e.button !== 0) return;
    if (tapBrakesScroll) { tapBrakesScroll = false; has = false; return; }
    _end(e.clientX, e.clientY);
  }, {passive: false});
  // 指针被系统夺走（触屏手势接管 / 窗口失焦 / 捕获丢失）时收不到松手事件，
  // 橡皮筋会挂在屏幕上直到下次拖拽。清掉起点与矩形，但保留模式（用户重画）。
  // 注意：本注释随文档注入 WebView，不能出现松手事件的字面名——
  // manga_overlay_html_test 的 C1 不变式按该字面量计数，恰好允许一个。
  document.addEventListener('pointercancel', function(e){
    _consumeLongPressRelease(e.pointerId);
    if (typeof _bzTakePress === 'function') _bzTakePress(e.pointerId);
    if (mouseOcrSelection && mouseOcrSelection.id === e.pointerId) {
      mouseOcrSelection = null;
    }
    if (panDrag && panDrag.id === e.pointerId) {
      panDrag = null;
      // 系统夺走指针：跟到一半的页面不能挂在半路，回弹到当前跨页。
      has = false;
      _swipeRelease(false);
    }
    if (e.pointerType === 'touch') {
      nativePanOwned = _nativeTouchScroll();
      delete touchPts[e.pointerId];
      if (Object.keys(touchPts).length < 2) pinch = null;
      if (Object.keys(touchPts).length === 0) pinchGuard = false;
    }
  }, {passive: true});
  // ── 条漫捏合：不让原生滚动抢（BUG-1701、BUG-6960）──
  // 第二指落下时 preventDefault 触摸起点：浏览器从这一刻到全部抬起都不再滚动，捏合独占。
  // 两指在滚动开始前落下：指针事件还活着，由上面的指针监听做捏合。滚动途中才落下第二指：
  // 指针序列已被取消、新手指也不再派发指针事件，触点改从触摸事件取，走同一套 _beginPinch。
  // 起点不可取消（部分内核在滚动途中如此）时不进捏合，免得缩放与滚动同时发生。
  if (IS_WEBTOON) {
    var touchPinch = false;
    var _readTouches = function(e){
      touchPts = {};
      for (var i = 0; i < e.touches.length; i++) {
        var t = e.touches[i];
        touchPts['t' + t.identifier] = {x: t.clientX, y: t.clientY};
      }
    };
    document.addEventListener('touchstart', function(e){
      touchHeld = e.touches.length;
      if (touchHeld < 2 || !e.cancelable) return;
      e.preventDefault();
      if (!nativePanOwned) return;
      _readTouches(e);
      touchPinch = _beginPinch();
    }, {passive: false});
    document.addEventListener('touchmove', function(e){
      if (!touchPinch) return;
      _readTouches(e);
      _movePinch();
    }, {passive: true});
    ['touchend', 'touchcancel'].forEach(function(type){
      document.addEventListener(type, function(e){
        touchHeld = e.touches.length;
        if (touchPinch) {
          _readTouches(e);
          if (pinch) _releasePinchFinger();
          if (!touchHeld) { touchPinch = false; pinchGuard = false; }
        }
        if (!touchHeld) nativePanOwned = false;
      }, {passive: true});
    });
  }
  document.addEventListener('contextmenu', function(e){
    e.preventDefault();
  }, {passive:false});

  // Ctrl/Command + wheel：以指针为锚、**按 ZOOM_STEP 网格定量**的缩放。
  //
  // 历史两版都不对：最早「e.deltaY 只当符号 + 恒 ±0.1 加法」，后改成按 delta 幅值的
  // 乘法 exp(steps*0.2*SENS)。乘法版的毛病是**每格缩多少取决于本机 deltaY 的绝对值**：
  // 注释假设一格 = 100，但 WebView2 在高 DPI 上根本不是 100（BUG-1065 实测 150% 缩放
  // 机器一格只有 67），于是用户实测「一格约 112%」——既不是设计值 22%，也无法预期。
  // 而右键菜单/设置滑块用的是 ±10 个百分点，同一个功能两套口径。
  //
  // 现在统一到菜单口径：一格滚轮 = 恰好一个 ZOOM_STEP 网格步，且目标值**对齐到网格**，
  // 所以序列恒为 100→110→120…，而不是 100→112→125…；捏合留下的非整值也会被拉回网格。
  // ZOOM_SENS 仍然管用（设置项承诺它覆盖滚轮），改为缩放**步长本身**而非指数底数。
  var ZOOM_STEP = Math.max(1, Math.round(10 * ZOOM_SENS));
  // 两种输入、两种语义，判据只看单个事件的幅值（BUG-2758）：
  // - 鼠标一格：deltaY 恒 >=40（57/67/100/120），一格 = 恰好一个网格步。
  // - 精密手势：触控板捏合在 Windows fork 与 Chromium 原生窗口里都合成为
  //   Ctrl+滚轮，deltaY = -100·ln(本次缩放比)，每个事件只有几个像素、连续到达；
  //   Ctrl+两指滚动同样是碎 delta。它表达的是「手指张开了多少」，必须连续跟手，
  //   与触屏捏合同口径（比例^ZOOM_SENS）。此前把它攒够 40 才走一格网格步，
  //   要张开约 1.5 倍才缩放 10%，而且 fork 根本没把捏合转进来。
  var PRECISE_ZOOM_DELTA = 40;
  function _wheelDeltaPx(e){
    var dy = e.deltaY || 0;
    if (e.deltaMode === 1) dy *= 16;
    else if (e.deltaMode === 2) dy *= window.innerHeight;
    return dy;
  }
  document.addEventListener('wheel', function(e){
    if (!(e.ctrlKey || e.metaKey)) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    var dy = _wheelDeltaPx(e);
    if (dy === 0) return;
    if (Math.abs(dy) < PRECISE_ZOOM_DELTA) {
      _zoomAbout(ZOOM * Math.exp(-dy / 100 * ZOOM_SENS), e.clientX, e.clientY);
      return;
    }
    // 先把 ZOOM 化成保留 1 位小数的百分比再上下取整：ZOOM 是浮点，1.2 常存成
    // 1.2000000000000002，直接 Math.ceil(120.00000000000003 / 10) 会得 13 而不是 12，
    // 缩小一步就变成原地不动（_zoomAbout 的 0.0005 死区把它吃掉）。
    var cur = Math.round(ZOOM * 1000) / 10;
    var next = dy < 0
      ? (Math.floor(cur / ZOOM_STEP) + 1) * ZOOM_STEP
      : (Math.ceil(cur / ZOOM_STEP) - 1) * ZOOM_STEP;
    _zoomAbout(next / 100, e.clientX, e.clientY);
  }, {passive:false});

  // ── 桌面鼠标滚轮（仅 spread，BUG-051 / BUG-1760）──
  // 一条语义：**滚轮滚的是内容；没有内容可滚才翻页。**
  // - ZOOM<=1：整页放得下，页内无处可滚，滚轮是翻页（桌面端 swipe 的等价物，
  //   PC 漫画阅读器惯例）。
  // - ZOOM>1：滚轮是页内平移（用户报「放大阅读时经常误翻」）。走 _panBy（含钳制），
  //   贴边后继续滚才落入下面的翻页累计——阈值 40 保证不是惯性一冲就跨页；贴边
  //   翻页时下一页从顶部、上一页从底部接续，滚读连续。
  // webtoon 保留 WebView 自身的原生竖向滚动，故不在此接线（否则会抢走正常滚动）。
  // 一次滚轮事件流（尤其触控板惯性）可能连发多个 wheel，用 _wheelLock 在 110ms 内
  // 合并为一次翻页，避免一格滚动翻一叠页。
  if (!IS_WEBTOON) {
    var _wheelLock = false;
    var _wheelAccum = 0;
    var _wheelDir = 0;
    // BUG-2834：放大平移的滚轮缓动。每帧都经 _panBy 推进（不另写 PAN 增量），
    // 拖动 / 方向键 / 缩放 / 贴边翻页改了 PAN 就让位；推不动（视口变了）就停。
    var _wheelPan = null; // {tx, ty, x, y, dir, raf}
    function _wheelPanLive(dir){
      var w = _wheelPan;
      return !!w && w.dir === dir && PAN_X === w.x && PAN_Y === w.y;
    }
    function _wheelPanFrame(){
      var w = _wheelPan;
      if (!w) return;
      w.raf = 0;
      if (ZOOM <= 1 || PAN_X !== w.x || PAN_Y !== w.y) { _wheelPan = null; return; }
      var rx = w.tx - PAN_X, ry = w.ty - PAN_Y;
      var last = Math.abs(rx) <= 0.5 && Math.abs(ry) <= 0.5;
      _panBy(last ? rx : rx * 0.18, last ? ry : ry * 0.18);
      var stuck = PAN_X === w.x && PAN_Y === w.y;
      w.x = PAN_X; w.y = PAN_Y;
      if (last || stuck) { _wheelPan = null; return; }
      w.raf = requestAnimationFrame(_wheelPanFrame);
    }
    // 调用时 PAN 已是 _panBy 钳好的落点；(vx, vy) 是视觉位置。
    function _wheelPanEase(vx, vy, dir){
      if (typeof requestAnimationFrame !== 'function') return;
      var tx = PAN_X, ty = PAN_Y;
      PAN_X = vx; PAN_Y = vy;
      _applyCanvas();
      var w = _wheelPan;
      if (!_wheelPanLive(dir)) {
        if (w && w.raf && typeof cancelAnimationFrame === 'function') {
          cancelAnimationFrame(w.raf);
        }
        w = _wheelPan = {x: vx, y: vy, dir: dir, raf: 0};
      }
      w.tx = tx; w.ty = ty;
      if (!w.raf) w.raf = requestAnimationFrame(_wheelPanFrame);
    }
    document.addEventListener('wheel', function(e){
      if (e.ctrlKey || e.metaKey) return;
      e.preventDefault();
      var wdx = e.deltaX || 0;
      var wdy = e.deltaY || 0;
      if (e.deltaMode === 1) { wdx *= 16; wdy *= 16; }
      else if (e.deltaMode === 2) {
        wdx *= window.innerWidth;
        wdy *= window.innerHeight;
      }
      var d = wdy || wdx;
      if (d === 0) return;
      if (ZOOM > 1) {
        // 平移优先：动得了就消费掉本事件；动不了（已贴边/该轴无余量）落入翻页累计。
        // BUG-2834：落点照旧由 _panBy 一步算出（钳制只住在它里面），随即在同一任务
        // 内撤回、交给 _wheelPanEase 逐帧推过去——一格不再瞬跳。连拨同向从尚未到达
        // 的落点起算，不吃距离。
        var wdir = d > 0 ? 1 : -1;
        var live = _wheelPanLive(wdir);
        var vx = PAN_X, vy = PAN_Y;
        if (live) { PAN_X = _wheelPan.tx; PAN_Y = _wheelPan.ty; }
        var px = PAN_X, py = PAN_Y;
        _panBy(-wdx, -wdy);
        if (PAN_X !== px || PAN_Y !== py) {
          _wheelPanEase(vx, vy, wdir);
          _wheelAccum = 0;
          _wheelDir = 0;
          return;
        }
        PAN_X = vx; PAN_Y = vy;
        _applyCanvas();
        // 还在飞向边缘：等它落定，下一格才进翻页累计。
        if (live) return;
      }
      var dir = d > 0 ? 1 : -1;
      // 反向立刻清账：来回滚不该被上一方向的余量吃掉。
      if (dir !== _wheelDir) { _wheelAccum = 0; _wheelDir = dir; }
      if (_wheelLock) return;
      // 按累计位移而非「一个事件 = 一页」触发：鼠标一格（deltaY≈100）立刻翻一页，
      // 触控板的碎 delta 攒够一格才翻。旧实现是「首个事件就翻 + 320ms 全禁」，
      // 于是滚轮翻页上限约 3 页/秒，且触控板轻扫也会误翻——用户说的「翻页逻辑难受」。
      _wheelAccum += Math.abs(d);
      if (_wheelAccum < 40) return;
      _wheelAccum = 0;
      var b = _bridge();
      if (!b) return;
      _wheelLock = true;
      setTimeout(function(){ _wheelLock = false; }, 110);
      if (ZOOM > 1) {
        // 贴边翻页的续读体验：顺着滚动方向接上新页的开头/结尾。
        PAN_Y = dir > 0 ? 0 : window.innerHeight * (1 - ZOOM);
        _clampPan();
        _applyCanvas();
      }
      // 向下/向右滚 = 页序前进（next），向上/向左 = 后退（prev）；Dart 端按阅读
      // 方向已统一 clamp（与 swipe 同口径）。
      b.callHandler('onMangaTurn', dir > 0 ? 'next' : 'prev');
    }, {passive: false});
  }
  // ── webtoon 触控板 / 高精度滚轮：页内 1:1 同步滚动（反馈 AmYIZcxlKr，BUG-5555）──
  // 条漫靠文档原生竖向滚动。Windows 上触控板两指滑动由 WebView 宿主换算成一串**碎的
  // 普通滚轮**（每帧几像素，WebView2 没有精确滚动的输入口），Chromium 对每个普通滚轮都
  // 起一段平滑滚动动画、后一个不断改前一个的目标：跟手性全没了，慢、顿、方向乱。鼠标
  // 一格是单个大 delta，动画正是想要的，所以只有触控板坏。查词弹窗（popup.js BUG-870 /
  // BUG-2834）与正文连续模式早就是同一做法：像素模式下的小 delta 判为细粒度设备、本次
  // 手势锁定，preventDefault 后同步 1:1 滚过去（亚像素余量跨帧累计）；粗滚轮（大 delta /
  // 行 / 页模式）仍交给原生平滑滚动。
  if (IS_WEBTOON) {
    var WEBTOON_FINE_WHEEL_PX = 60;
    var WEBTOON_FINE_IDLE_MS = 200;
    var _webtoonWheelFine = false;
    var _webtoonWheelAt = -Infinity;
    document.addEventListener('wheel', function(e){
      if (e.ctrlKey || e.metaKey) return;
      var now = performance.now();
      if (now - _webtoonWheelAt > WEBTOON_FINE_IDLE_MS) {
        _webtoonWheelFine = false;
      }
      _webtoonWheelAt = now;
      if (e.deltaMode !== 0) return;
      var dy = e.deltaY || 0;
      var dx = e.deltaX || 0;
      if (dy === 0 && dx === 0) return;
      if (Math.abs(dy) < WEBTOON_FINE_WHEEL_PX) _webtoonWheelFine = true;
      if (!_webtoonWheelFine) return;
      e.preventDefault();
      _stopFlick();
      if (dy) _scrollByExact(dy);
      // 放大态的横向平移照旧走 _panBy（钳制只住在它里面）；不放大时条漫没有横向可滚。
      if (dx && ZOOM > 1) _panBy(-dx, 0);
    }, {passive: false});
  }
  // ── 抑制原生拖拽残影（BUG-051「秃瓢」）──
  // 即使 user-select/user-drag 已禁，部分 WebView 仍会在拖动时发 dragstart 拉出
  // 残影；显式 preventDefault 兜底，让鼠标拖动只走 swipe 手势路径。
  document.addEventListener('dragstart', function(e){
    e.preventDefault();
  }, {passive: false});

  // ── webtoon 滚动报告（节流）──
  var flashTimer = null;
  function _flashPageChange(){
    if (!${preferences.flashOnPageChange}) return;
    var flash=document.getElementById('manga-flash');
    if(!flash) return;
    flash.style.opacity='1';
    if(flashTimer) clearTimeout(flashTimer);
    flashTimer=setTimeout(function(){flash.style.opacity='0';flashTimer=null;},80);
  }
  // 基线：上一次 scroll 事件时的 scrollY。缩放锚点回写（_zoomAnchorScrollTo）会
  // 直接改它，让那段位移不算用户滚动。
  var lastReaderScroll = window.scrollY;
  var readerScrollDistance = 0;
  // 本轮连续滚动已经报过的方向：同方向只报一次。每次上报都要过 Android 主线程 → Dart → 再
  // evaluateJavascript 回页面，滑行时每帧报一次就是在和滚动抢同一条线程。新的按下、或停顿后
  // 重新滚动都重新报——期间用户可能把栏点了出来。
  var readerHideReported = null, lastReaderScrollAt = -Infinity;
  // 只有用户自己滚才收起工具栏：恢复位置、换窗、跳页、自动滚动都是程序滚动，
  // 不能每次开书 / 改设置就把顶栏收掉。滚轮、触摸、按键之后的一小段时间内的
  // scroll 事件（含惯性）才算用户滚动。
  var lastReaderUserInput = 0;
  function _noteReaderUserInput(){ lastReaderUserInput = Date.now(); }
  ['wheel','touchmove','keydown','pointerdown'].forEach(function(type){
    window.addEventListener(type,_noteReaderUserInput,{passive:true,capture:true});
  });
  window.addEventListener('pointerdown',function(){readerHideReported=null;},{passive:true,capture:true});
  window.addEventListener('scroll',function(){
    var delta = window.scrollY-lastReaderScroll;
    lastReaderScroll=window.scrollY;
    if(delta===0) return;
    var now=performance.now();
    if(now-lastReaderScrollAt>150) readerHideReported=null;
    lastReaderScrollAt=now;
    // 滑行可以比 1200ms 长：只要一路没停过，仍算用户甩出来的这一段（刹车判定用）。
    if(Date.now()-lastReaderUserInput<=1200||now-lastStripScrollAt<150) lastStripScrollAt=now;
    if(Date.now()-lastReaderUserInput>1200){ readerScrollDistance=0; return; }
    if(Math.sign(delta)!==Math.sign(readerScrollDistance)) readerScrollDistance=0;
    readerScrollDistance+=delta;
    if(Math.abs(readerScrollDistance)>=${preferences.readerHideThreshold.clamp(0, 100)} ){
      readerScrollDistance=0;
      if(readerHideReported===delta>0) return;
      readerHideReported=delta>0;
      var b=_bridge();if(b)b.callHandler('onMangaReaderHide',delta>0);
    }
  },{passive:true});
  // Visibility is reported as original data-page indices, not spread indices.
  window.__mangaVisiblePages = function(){
    return Array.prototype.filter.call(document.querySelectorAll('.manga-page'),function(page){
      var r=page.getBoundingClientRect();
      return r.bottom>0 && r.top<window.innerHeight && r.right>0 && r.left<window.innerWidth;
    }).map(function(page){return Number(page.dataset.page);});
  };
  var autoScrollRunning=${preferences.autoScroll};
  var autoScrollPaused=false,autoFrame=null,lastAutoTime=null,autoPageTime=0;
  window.__mangaPauseAutoScroll=function(paused){autoScrollPaused=!!paused;lastAutoTime=null;};
  function _autoScrollFrame(time){
    autoFrame=null;
    if(!autoScrollRunning) return;
    if(!document.hidden && !autoScrollPaused && !has && !touchHeld && !pinch && !rightDrag){
      if(lastAutoTime!==null){
        var dt=Math.min(100,time-lastAutoTime);
        if(IS_WEBTOON){_scrollByExact(${preferences.autoScrollSpeed.clamp(5, 200)}*dt/1000);_syncReaderScrollBaseline();}
        else {
          autoPageTime+=dt;
          if(autoPageTime>=window.innerHeight/${preferences.autoScrollSpeed.clamp(5, 200)}*1000){
            autoPageTime=0;var b=_bridge();if(b)b.callHandler('onMangaTurn','next');
          }
        }
      }
      lastAutoTime=time;
    } else lastAutoTime=null;
    autoFrame=requestAnimationFrame(_autoScrollFrame);
  }
  if(autoScrollRunning) autoFrame=requestAnimationFrame(_autoScrollFrame);
  window.addEventListener('pagehide',function(){autoScrollRunning=false;if(autoFrame)cancelAnimationFrame(autoFrame);});
  // HIGH-1：报**页内** fraction（视口顶部所在页内的归一化偏移 0..1），与
  // __mangaScrollToSpread 的口径统一——绝不报文档全局 fraction（那会被当页内
  // offset 用，恢复/定位错一整页）。topPage = 视口顶部所在页的 data-spread，
  // fraction 与 topPage 同源（同一页）。
  // 报告的是「屏上露着哪几页」，宿主按它挂文字层；滚动之外缩放和改窗口尺寸也会让新的页
  // 露出来，而条漫停在最顶上时那两种都不产生 scroll 事件（BUG-6961）。
  var _reportedZoom = ZOOM;
  function _reportViewportIfZoomed(){
    if (!IS_WEBTOON || _reportedZoom === ZOOM) return;
    _reportedZoom = ZOOM;
    if (_scheduleViewportReport) _scheduleViewportReport();
  }
  var _scheduleViewportReport = null;
  if (IS_WEBTOON) {
    var _scrollTimer = null;
    var LAST_VISIBLE_PAGES = [];
    _scheduleViewportReport = function(){
      if (_scrollTimer) return;
      _scrollTimer = setTimeout(function(){
        _scrollTimer = null;
        // resize 与重投影之间的窗口期：此刻几何是新视口的、scrollY 还是旧投影，
        // 视觉上停在错误的页；把它上报/记入真值会让 _reanchor 反过来钉死漂移。
        if (_resizePending) return;
        // 纵向分页平滑翻页途中：半路的 topPage 不是语义位置，落定后补报。
        if (_scrollAnimRaf) return;
        var b = _bridge();
        if (!b) return;
        // 换回布局坐标：scrollY 含 scale(ZOOM)，而 offsetTop/offsetHeight 不含。
        var y = window.scrollY / ZOOM;
        // 视口顶部所在页（getBoundingClientRect().bottom>1 的第一页）。
        var topPage = 0;
        var fraction = 0;
        var pages = document.querySelectorAll('.manga-page');
        for (var i = 0; i < pages.length; i++) {
          var r = pages[i].getBoundingClientRect();
          if (r.bottom > 1) {
            topPage = parseInt(pages[i].getAttribute('data-spread'), 10) || 0;
            // 页内归一化：(scrollY - page.offsetTop) / page.offsetHeight。
            var oh = pages[i].offsetHeight;
            if (oh > 0) {
              fraction = Math.min(1, Math.max(0, (y - pages[i].offsetTop) / oh));
            }
            break;
          }
        }
        // 语义真值跟随用户滚动：resize 重投影（_reanchor）要回到「现在看的位置」，
        // 不是文档加载那一刻的恢复位置。
        if(CURRENT!==topPage) _flashPageChange();
        CURRENT = topPage;
        _updateAutomaticBackground();
        RESTORE_FRACTION = fraction;
        var visiblePages = window.__mangaVisiblePages();
        // 长条：失败页**新进入**视口时重取一次（一直停在视口里不反复打源）。
        _retryFailedPagesWhere(function(page){
          var index = Number(page.getAttribute('data-page'));
          return visiblePages.indexOf(index) >= 0 &&
              LAST_VISIBLE_PAGES.indexOf(index) < 0;
        });
        LAST_VISIBLE_PAGES = visiblePages;
        // 放大状态下滚进视口的页换缩放档、滚出去的退回 1 档（BUG-4704）；转屏后积下的
        // 过期页滚回预热窗口时换成新档（BUG-5938 同族）。
        if (ZOOM > 1.01 || _staleFitPages > 0) _scheduleRefit();
        b.callHandler('onMangaScroll', JSON.stringify({ fraction: fraction, topPage: topPage, visiblePages: visiblePages }));
      }, 120);
    };
    window.addEventListener('scroll', _scheduleViewportReport, {passive: true});
    window.addEventListener('resize', _scheduleViewportReport, {passive: true});
  }
  // 气泡放大模块放在 IIFE 末尾：上面的钩子都用 typeof 守卫调它（函数声明会提升），
  // 只截取局部片段跑的 JS 单测不受影响。
${mangaBubbleZoomJs(preferences: preferences, bookRtl: bookRtl, hoverKey: hoverKey, openMs: bubbleZoomOpenMs, closeMs: bubbleZoomCloseMs, easing: kMangaPageTurnEasing, closeLabel: bubbleZoomCloseLabel)}
${mangaBubbleFocusJs(preferences: preferences, focusMs: bubbleZoomOpenMs, focusLabel: bubbleFocusLabel, resumeEdge: bubbleFocusResume, stripLayout: textStripLayout, stripEmptyLabel: textStripEmptyLabel)}
})();
''';
}

/// 百分比格式化：去掉无意义尾零（10% 而非 10.0%），保留必要精度。
String _pct(double value) => '${_num(value)}%';

/// 数字格式化：去掉无意义尾零（1.6 而非 1.6000；10 而非 10.0000）。
String _num(double value) {
  final String s = value.toStringAsFixed(4);
  if (!s.contains('.')) {
    return s;
  }
  return s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
}

String _escapeHtml(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

String _escapeAttr(String input) {
  return _escapeHtml(input).replaceAll('"', '&quot;');
}

/// 页图 URL 上的画质档后缀（`&fq=…`；标准档为空串）。
String _fitQualityQuery(MangaReaderPreferences preferences) {
  final String? value = MangaFitQuality.fromPreferences(
    enhanced: preferences.enhancedScaling,
    gammaCorrect: preferences.gammaCorrectScaling,
  ).urlValue;
  return value == null ? '' : '&$kMangaFitEnhancedQueryParam=$value';
}
