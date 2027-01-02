/// 文字改了、框没动：把新文字逐字锚回原来识别出的字上（纯函数）。
///
/// 谁要它：大模型重读与外部改字（`applyMangaAiOcrText`）只交回文字，没有坐标。以前
/// 新文字按「行长 ÷ 行厚」的容量从头摊到各行框上，只要总字数与容量差一点，后面每一列
/// 都跟着错：本地 `いっ / 一度の失恋で / そんなに泣きなさんな` 被模型改成不含手写
/// 「もーっ」的两句，摊出来是 `一度 / の失恋でそ / んなに泣きなさんな`，点「泣」
/// 高亮落在「に」上（BUG 见 docs/bugs 的 manga-ai-ocr-text-loses-glyph-anchors）。
/// 行数碰巧相等时逐行硬对更糟：删一行又多分一行就整块串列。
///
/// 做法：新旧文字做一次全局对齐。没变的字（含大小假名、清浊音、全半角这类同形
/// 差异）是锚点，直接继承原来的行与字格；锚点之间变了的那一小段只在两侧锚点夹出的
/// 空间里重排，错误传不到别的字上。一个可信的锚点都没有（本地读成了乱码）时整块才是一段，退回
/// 逐行对应或按容量摊。
library;

import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:fushi_compute/fushi_compute.dart'
    show fullwidthAsciiToHalfwidth, katakanaToHiragana;

import 'package:fushi_engine/ocr/manga_ocr_text_join.dart';
import 'package:fushi_engine/ocr/ocr_line_layout.dart';

/// 锚点占较长一侧字数不到这个比例，就当两段文字大半无关：零星撞上的假名不能当锚点，
/// 只留连续 [kOcrReanchorMinRun] 字以上都对上的片段（版权页上模型常补出本地没读到的
/// 几行，读到的那几行照样可信）。
const double kOcrReanchorMinRatio = 1 / 3;
const int kOcrReanchorMinRun = 3;

/// 新插入的字至少要分到这么多倍行厚，不够就和两侧的字一起重新均分。
const double kOcrReanchorMinCellRatio = 0.5;

/// 沿阅读方向的一段（竖排是 y、横排是 x）。
typedef OcrSpan = ({double start, double end});

/// 原来识别出的一行：文本、沿阅读方向的范围、行厚，以及逐可见字的字格。
class OcrAnchorLine {
  const OcrAnchorLine({
    required this.text,
    required this.span,
    required this.thickness,
    this.cells,
  });

  final String text;
  final OcrSpan span;
  final double thickness;

  /// 与 [text] 的可见字素簇一一对应；null 或个数不符时按字格权重均分 [span]。
  final List<OcrSpan>? cells;
}

/// 锚回去的一行：[source] 是它在原行表里的下标，[cells] 的区间按 [text] 计。
class OcrReanchoredLine {
  const OcrReanchoredLine({
    required this.source,
    required this.text,
    required this.cells,
  });

  final int source;
  final String text;

  /// 每个可见字：在 [text] 里的 UTF-16 区间、字格，与字格所在的原行（拉丁词跨行时
  /// 文字归前一行，字格仍留在它印着的那一行）。
  final List<({int start, int end, int line, OcrSpan span})> cells;
}

class _OldGlyph {
  _OldGlyph(this.text, this.line, this.span, {required this.breakBefore});

  final String text;
  final int line;
  final OcrSpan span;
  final bool breakBefore;
}

class _NewGlyph {
  _NewGlyph(this.text, this.start, this.end, {required this.breakBefore});

  final String text;
  final int start;
  final int end;
  final bool breakBefore;

  /// 对齐到的旧字；null = 新插入。
  int? partner;
  bool anchored = false;
  int line = 0;
  OcrSpan span = (start: 0, end: 0);
}

/// 把 [text] 锚回 [lines]（阅读序）。[breaks] 是 [text] 里另起一行的 UTF-16 位置
/// （模型自己的分行，只作提示，不决定分行）。没有可见字或没有行时返回 null；分不到字
/// 的行不出现在结果里。
List<OcrReanchoredLine>? reanchorOcrText(
  String text,
  List<OcrAnchorLine> lines, {
  Set<int> breaks = const <int>{},
}) {
  final List<_NewGlyph> fresh = _newGlyphs(text, breaks);
  if (fresh.isEmpty || lines.isEmpty) return null;
  final List<_OldGlyph> old = _oldGlyphs(lines);
  _align(old, fresh);
  _Reanchor(lines, old, fresh).run();
  return _collect(text, fresh, breaks);
}

List<_NewGlyph> _newGlyphs(String text, Set<int> breaks) {
  final List<_NewGlyph> out = <_NewGlyph>[];
  int offset = 0;
  bool breakBefore = true;
  for (final String c in text.characters) {
    if (breaks.contains(offset)) breakBefore = true;
    final int end = offset + c.length;
    if (c.trim().isNotEmpty) {
      out.add(_NewGlyph(c, offset, end, breakBefore: breakBefore));
      breakBefore = false;
    }
    offset = end;
  }
  return out;
}

List<_OldGlyph> _oldGlyphs(List<OcrAnchorLine> lines) {
  final List<_OldGlyph> out = <_OldGlyph>[];
  for (int i = 0; i < lines.length; i++) {
    final List<String> visible = <String>[
      for (final String c in lines[i].text.characters)
        if (c.trim().isNotEmpty) c,
    ];
    final List<OcrSpan>? given = lines[i].cells;
    final List<OcrSpan> cells = given != null && given.length == visible.length
        ? given
        : _divide(lines[i].span, visible);
    for (int k = 0; k < visible.length; k++) {
      out.add(_OldGlyph(visible[k], i, cells[k], breakBefore: k == 0));
    }
  }
  return out;
}

/// 把 [span] 按字格权重（点号串、`!?` 组少占格）分给 [clusters]。
List<OcrSpan> _divide(OcrSpan span, List<String> clusters) {
  final List<double> weights = ocrCellWeights(clusters);
  final double total = weights.fold(0.0, (double a, double b) => a + b);
  final double unit = total > 0 ? (span.end - span.start) / total : 0;
  final List<OcrSpan> out = <OcrSpan>[];
  double at = span.start;
  for (final double weight in weights) {
    out.add((start: at, end: at + weight * unit));
    at += weight * unit;
  }
  return out;
}

const double _same = 2;
const double _alike = 1.5;
const double _gap = -1;

/// 两侧都是行首：分行一致时多给一点，重复的字优先对到同一行。
const double _sameBreak = 0.5;

/// 全局对齐，写回 [_NewGlyph.partner] 与 [_NewGlyph.anchored]。
void _align(List<_OldGlyph> old, List<_NewGlyph> fresh) {
  final int n = old.length;
  final int m = fresh.length;
  final List<String> oldKeys = <String>[
    for (final _OldGlyph g in old) _shape(g.text),
  ];
  final List<String> newKeys = <String>[
    for (final _NewGlyph g in fresh) _shape(g.text),
  ];
  double pair(int i, int j) {
    final double base = old[i].text == fresh[j].text
        ? _same
        : oldKeys[i] == newKeys[j]
        ? _alike
        : 0;
    return old[i].breakBefore && fresh[j].breakBefore
        ? base + _sameBreak
        : base;
  }

  final List<List<double>> best = <List<double>>[
    for (int i = 0; i <= n; i++)
      List<double>.filled(m + 1, i == 0 ? 0 : i * _gap),
  ];
  for (int j = 1; j <= m; j++) {
    best[0][j] = j * _gap;
  }
  for (int i = 1; i <= n; i++) {
    for (int j = 1; j <= m; j++) {
      best[i][j] = math.max(
        best[i - 1][j - 1] + pair(i - 1, j - 1),
        math.max(best[i - 1][j], best[i][j - 1]) + _gap,
      );
    }
  }
  int i = n;
  int j = m;
  int anchors = 0;
  while (i > 0 && j > 0) {
    // 分数都是 0.5 的整数倍，双精度下可以直接比相等。
    if (best[i][j] == best[i - 1][j - 1] + pair(i - 1, j - 1)) {
      i--;
      j--;
      fresh[j].partner = i;
      if (oldKeys[i] == newKeys[j]) {
        fresh[j].anchored = true;
        anchors++;
      }
    } else if (best[i][j] == best[i - 1][j] + _gap) {
      i--;
    } else {
      j--;
    }
  }
  if (anchors >= kOcrReanchorMinRatio * math.max(n, m)) return;
  // 大半对不上：只信连着一串都相同的片段，其余的当没对上。
  int at = 0;
  while (at < m) {
    int end = at;
    while (end < m &&
        fresh[end].anchored &&
        fresh[end].partner! - end == fresh[at].partner! - at) {
      end++;
    }
    if (end - at >= kOcrReanchorMinRun) {
      at = end;
      continue;
    }
    for (int k = at; k < math.max(end, at + 1); k++) {
      fresh[k]
        ..partner = null
        ..anchored = false;
    }
    at = math.max(end, at + 1);
  }
}

class _Reanchor {
  _Reanchor(this.lines, this.old, this.fresh);

  final List<OcrAnchorLine> lines;
  final List<_OldGlyph> old;
  final List<_NewGlyph> fresh;

  void run() {
    for (final _NewGlyph g in fresh) {
      if (!g.anchored) continue;
      g
        ..line = old[g.partner!].line
        ..span = old[g.partner!].span;
    }
    int at = 0;
    while (at < fresh.length) {
      if (fresh[at].anchored) {
        at++;
        continue;
      }
      int end = at + 1;
      while (end < fresh.length && !fresh[end].anchored) {
        end++;
      }
      _placeHunk(at, end);
      at = end;
    }
  }

  /// 放 [from]..[to]（不含）这一段没锚住的字：它们只能落在两侧锚点之间。
  void _placeHunk(int from, int to) {
    final _NewGlyph? before = from > 0 ? fresh[from - 1] : null;
    final _NewGlyph? after = to < fresh.length ? fresh[to] : null;
    final int oldFrom = before == null ? 0 : before.partner! + 1;
    final int oldTo = after == null ? old.length : after.partner!;
    final int firstLine = before?.line ?? 0;
    final int lastLine = after?.line ?? lines.length - 1;
    if (firstLine == lastLine) {
      _placeInLine(firstLine, from, to, oldFrom, oldTo);
      return;
    }
    // 各行各得哪些字：模型分的行数与这段跨的行数一致时逐行对应。
    final List<int>? zipped = _zipByBreaks(
      from,
      to,
      after,
      lastLine - firstLine + 1,
    );
    if (zipped != null) {
      _placeByLine(from, to, oldFrom, oldTo, firstLine, zipped);
      return;
    }
    // 有锚点、字只少不多：每个字都对着一个旧字（替换），沿用它的位置。
    if ((before != null || after != null) &&
        fresh.getRange(from, to).every((_NewGlyph g) => g.partner != null)) {
      for (int i = from; i < to; i++) {
        final _OldGlyph partner = old[fresh[i].partner!];
        fresh[i]
          ..line = partner.line
          ..span = partner.span;
      }
      return;
    }
    _placeByLine(
      from,
      to,
      oldFrom,
      oldTo,
      firstLine,
      _splitByCapacity(from, to, firstLine, lastLine),
    );
  }

  /// 这段字按模型分行切成 [count] 组时，每组的终点；组数对不上返回 null。第一组接着
  /// 前一个锚点的行、最后一组接着后一个锚点的行，都可以是空的。
  List<int>? _zipByBreaks(int from, int to, _NewGlyph? after, int count) {
    final List<int> ends = <int>[];
    for (int i = from; i < to; i++) {
      // 全文第一个字恒是行首，不算「又起一行」。
      if (i > 0 && fresh[i].breakBefore) ends.add(i);
    }
    if (after != null && after.breakBefore) ends.add(to);
    ends.add(to);
    return ends.length == count ? ends : null;
  }

  /// 按各行空着的长度 ÷ 行厚（能放几个字）把字分到行；返回每行的终点。
  List<int> _splitByCapacity(int from, int to, int firstLine, int lastLine) {
    final List<double> capacities = <double>[
      for (int line = firstLine; line <= lastLine; line++)
        _freeLength(line, from, to) / math.max(1e-6, lines[line].thickness),
    ];
    final double capacity = capacities.fold(0.0, (double a, double b) => a + b);
    final List<double> weights = ocrCellWeights(<String>[
      for (int i = from; i < to; i++) fresh[i].text,
    ]);
    final double total = weights.fold(0.0, (double a, double b) => a + b);
    final List<int> ends = <int>[];
    int at = from;
    double position = 0;
    double limit = 0;
    for (final double c in capacities) {
      // 两侧锚点之间一点空地都没有：新字接在前一个锚点后面。
      limit += capacity > 0 ? c / capacity * total : total;
      while (at < to && position + weights[at - from] / 2 <= limit) {
        position += weights[at - from];
        at++;
      }
      ends.add(at);
    }
    ends[ends.length - 1] = to;
    return ends;
  }

  OcrSpan _freeSpan(int line, int from, int to) {
    final _NewGlyph? before = from > 0 ? fresh[from - 1] : null;
    final _NewGlyph? after = to < fresh.length ? fresh[to] : null;
    return (
      start: before != null && before.line == line
          ? before.span.end
          : lines[line].span.start,
      end: after != null && after.line == line
          ? after.span.start
          : lines[line].span.end,
    );
  }

  double _freeLength(int line, int from, int to) {
    final OcrSpan span = _freeSpan(line, from, to);
    return math.max(0, span.end - span.start);
  }

  void _placeByLine(
    int from,
    int to,
    int oldFrom,
    int oldTo,
    int firstLine,
    List<int> ends,
  ) {
    int at = from;
    int o = oldFrom;
    for (int k = 0; k < ends.length; k++) {
      final int line = firstLine + k;
      while (o < oldTo && old[o].line < line) {
        o++;
      }
      int oEnd = o;
      while (oEnd < oldTo && old[oEnd].line == line) {
        oEnd++;
      }
      if (ends[k] > at) _placeInLine(line, at, ends[k], o, oEnd);
      at = ends[k];
      o = oEnd;
    }
  }

  /// [from]..[to] 的字都落在第 [line] 行，对着旧字 [oldFrom]..[oldTo]。
  void _placeInLine(int line, int from, int to, int oldFrom, int oldTo) {
    for (int i = from; i < to; i++) {
      fresh[i].line = line;
    }
    final int count = to - from;
    final int oldCount = oldTo - oldFrom;
    if (count == oldCount) {
      for (int i = 0; i < count; i++) {
        fresh[from + i].span = old[oldFrom + i].span;
      }
      return;
    }
    if (count < oldCount) {
      // 本地把一个字读成了几个：几个字的地方合给它们。
      _fill(from, to, (
        start: old[oldFrom].span.start,
        end: old[oldTo - 1].span.end,
      ));
      return;
    }
    final _NewGlyph? before = from > 0 && fresh[from - 1].line == line
        ? fresh[from - 1]
        : null;
    final _NewGlyph? after = to < fresh.length && fresh[to].line == line
        ? fresh[to]
        : null;
    final OcrSpan free = (
      start: before?.span.end ?? lines[line].span.start,
      end: after?.span.start ?? lines[line].span.end,
    );
    final double weight = ocrCellWeights(<String>[
      for (int i = from; i < to; i++) fresh[i].text,
    ]).fold(0.0, (double a, double b) => a + b);
    final double needed =
        kOcrReanchorMinCellRatio * lines[line].thickness * weight;
    if (free.end - free.start >= needed || (before == null && after == null)) {
      _fill(from, to, free);
      return;
    }
    // 本地漏读的字挤在一条缝里（它的地方已经被两侧的字格占了）：连同两侧重新均分。
    _fill(before == null ? from : from - 1, after == null ? to : to + 1, (
      start: before?.span.start ?? free.start,
      end: after?.span.end ?? free.end,
    ));
  }

  void _fill(int from, int to, OcrSpan span) {
    final List<OcrSpan> cells = _divide(span, <String>[
      for (int i = from; i < to; i++) fresh[i].text,
    ]);
    for (int i = from; i < to; i++) {
      fresh[i].span = cells[i - from];
    }
  }
}

List<OcrReanchoredLine> _collect(
  String text,
  List<_NewGlyph> fresh,
  Set<int> breaks,
) {
  // 文字归哪一行。空格分词的词被行界切开时整词留在前一行：下游在行界补词间空格，
  // 切开就成了两个词。
  final List<int> owner = <int>[for (final _NewGlyph g in fresh) g.line];
  for (int i = 1; i < fresh.length; i++) {
    if (fresh[i - 1].end == fresh[i].start &&
        !breaks.contains(fresh[i].start) &&
        owner[i] != owner[i - 1] &&
        mangaOcrNeedsWordGap(fresh[i - 1].text, fresh[i].text)) {
      owner[i] = owner[i - 1];
    }
  }
  final List<OcrReanchoredLine> out = <OcrReanchoredLine>[];
  int at = 0;
  while (at < fresh.length) {
    int end = at + 1;
    while (end < fresh.length && owner[end] == owner[at]) {
      end++;
    }
    final int base = fresh[at].start;
    out.add(
      OcrReanchoredLine(
        source: owner[at],
        text: text.substring(base, fresh[end - 1].end),
        cells: <({int start, int end, int line, OcrSpan span})>[
          for (int i = at; i < end; i++)
            (
              start: fresh[i].start - base,
              end: fresh[i].end - base,
              line: fresh[i].line,
              span: fresh[i].span,
            ),
        ],
      ),
    );
    at = end;
  }
  return out;
}

const String _voiced =
    'がぎぐげござじずぜぞだぢづでどばびぶべぼゔぱぴぷぺぽ'
    'ぁぃぅぇぉっゃゅょゎゕゖ';
const String _plain =
    'かきくけこさしすせそたちつてとはひふへほうはひふへほ'
    'あいうえおつやゆよわかけ';

/// 同形归一：大小假名、清浊音、平片假名、全半角、各种横线 / 点号 / 波浪号算同一个
/// 形状——识别器与大模型最常在这些字上写法不同，但印的是同一个字。
String _shape(String cluster) {
  if (cluster.length != 1) return cluster;
  final String folded = String.fromCharCode(
    katakanaToHiragana(fullwidthAsciiToHalfwidth(cluster.codeUnitAt(0))),
  );
  final int voiced = _voiced.indexOf(folded);
  if (voiced >= 0) return _plain[voiced];
  if ('-ー―—–‐‑─━|｜~〜～'.contains(folded)) return '-';
  if ('.・…‥。．｡･'.contains(folded)) return '.';
  return folded.toLowerCase();
}
