import 'package:flutter/widgets.dart';

/// 「按内容决定文字方向」的唯一实现（BUG-6191）。
///
/// 逐字 / 逐词拼出来的可查词文本（视频字幕、剪贴板查词条、texthooker 行）是一串
/// 独立 widget 放进 `Wrap` / `Row`，不是一个段落：它们的排布方向取自所在的
/// [Directionality]，默认就是**界面**方向。阿拉伯语 / 希伯来语界面下，英文、日文
/// 内容会被整行倒排。内容的方向只该由内容决定，所以这类组件一律用
/// [ContentDirectionWrap] / [ContentDirectionRow] 排字，歌词可视化等只需要方向值的
/// 纯布局代码调 [contentTextDirection]。仓库里不再另写 RTL 正则 / 码位表
/// （`content_text_direction_guard_test.dart` 守卫）。
///
/// 判定规则同 UAX#9 的段落方向（P2 / P3）：取第一个强方向字符（字母）；数字、标点、
/// 空白、组合符号都是弱 / 中性字符，跳过；一个强方向字符都没有时取 [fallback]。
TextDirection contentTextDirection(
  String text, {
  TextDirection fallback = TextDirection.ltr,
}) => _firstDirection(text, digitsCount: false) ?? fallback;

/// [text] 里第一个定方向的字符给出的方向；没有则 null。[digitsCount] 时数字也算
/// （恒为从左往右，见 [contentDirectionRuns]）。
TextDirection? _firstDirection(String text, {required bool digitsCount}) {
  for (final int rune in text.runes) {
    // ASCII 快路径：字幕 / 歌词绝大多数行的首字符在这里就定了。
    if (rune < 0x80) {
      if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
        return TextDirection.ltr;
      }
      if (digitsCount && rune >= 0x30 && rune <= 0x39) return TextDirection.ltr;
      continue;
    }
    // 假名与中日韩统一表意文字：日文内容的常见首字符，不必过正则。
    if ((rune >= 0x3041 && rune <= 0x3096) ||
        (rune >= 0x30A1 && rune <= 0x30FA) ||
        (rune >= 0x4E00 && rune <= 0x9FFF)) {
      return TextDirection.ltr;
    }
    final String ch = String.fromCharCode(rune);
    if (_letter.hasMatch(ch)) {
      return _isRtlScriptRune(rune) ? TextDirection.rtl : TextDirection.ltr;
    }
    if (digitsCount && _digit.hasMatch(ch)) return TextDirection.ltr;
  }
  return null;
}

/// [contentTextDirection] 的布尔形态：内容是不是从右往左。
bool isRtlContent(String text) =>
    contentTextDirection(text) == TextDirection.rtl;

final RegExp _letter = RegExp(r'\p{L}', unicode: true);
final RegExp _digit = RegExp(r'\p{Nd}', unicode: true);

/// Unicode 给从右往左文字（Bidi_Class R / AL）划的码位区：
/// - U+0590–U+08FF：希伯来、阿拉伯、叙利亚、它拿、N'Ko、撒玛利亚、曼达及阿拉伯扩展；
/// - U+FB1D–U+FDFF、U+FE70–U+FEFF：希伯来 / 阿拉伯表现形式；
/// - U+10800–U+10FFF：增补平面的 RTL 文字区（含 Hanifi Rohingya、Yezidi）；
/// - U+1E800–U+1EFFF：Mende Kikakui、Adlam、阿拉伯数学字母。
/// 区内的数字与标点不是字母，在调用方已被跳过。
bool _isRtlScriptRune(int rune) =>
    (rune >= 0x0590 && rune <= 0x08FF) ||
    (rune >= 0xFB1D && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFF) ||
    (rune >= 0x10800 && rune <= 0x10FFF) ||
    (rune >= 0x1E800 && rune <= 0x1EFFF);

/// 一行内容里方向一致的一段：[start]（含）到 [end]（不含）是排布单位的下标。
typedef ContentDirectionRun = ({int start, int end, TextDirection direction});

/// 把一行的排布单位（字素 / 词）切成方向段（UAX#9 的 level run，简化到一层嵌套）。
///
/// [units] 是按逻辑顺序排的各单位文字，[base] 是整行方向。每个单位的方向取它的
/// 第一个字母；数字恒为从左往右（RTL 行里的「123」仍读作一二三）；标点、空白是中性
/// 的——夹在两个同向单位之间跟它们走，否则归 [base]（UAX#9 N1 / N2）。相邻同向
/// 单位并成一段。段内单位按段方向排、段与段按 [base] 排，「שלום hello world」里的
/// 「hello world」就是一个整体，不会被排成「world hello」。
List<ContentDirectionRun> contentDirectionRuns(
  List<String> units,
  TextDirection base,
) {
  final List<TextDirection?> own = <TextDirection?>[
    for (final String unit in units) _firstDirection(unit, digitsCount: true),
  ];
  final List<TextDirection> resolved = List<TextDirection>.filled(
    units.length,
    base,
  );
  int i = 0;
  while (i < units.length) {
    final TextDirection? direction = own[i];
    if (direction != null) {
      resolved[i] = direction;
      i++;
      continue;
    }
    int j = i;
    while (j < units.length && own[j] == null) {
      j++;
    }
    final TextDirection before = i == 0 ? base : resolved[i - 1];
    final TextDirection after = j == units.length ? base : own[j]!;
    final TextDirection neutral = before == after ? before : base;
    for (int k = i; k < j; k++) {
      resolved[k] = neutral;
    }
    i = j;
  }
  final List<ContentDirectionRun> runs = <ContentDirectionRun>[];
  int start = 0;
  for (int k = 1; k <= units.length; k++) {
    if (k == units.length || resolved[k] != resolved[start]) {
      runs.add((start: start, end: k, direction: resolved[start]));
      start = k;
    }
  }
  return runs;
}

/// 把 [children] 按方向段装起来：与 [base] 同向的单位原样平铺，反向的一段交给
/// [nest] 包成一个整体。全行同向（绝大多数内容）时返回的就是 [children] 本身。
List<Widget> _nestOpposingRuns({
  required List<String> texts,
  required List<Widget> children,
  required TextDirection base,
  required Widget Function(TextDirection direction, List<Widget> run) nest,
}) {
  assert(texts.length == children.length);
  final List<ContentDirectionRun> runs = contentDirectionRuns(texts, base);
  if (runs.length <= 1 && (runs.isEmpty || runs.single.direction == base)) {
    return children;
  }
  return <Widget>[
    for (final ContentDirectionRun run in runs)
      if (run.direction == base)
        ...children.sublist(run.start, run.end)
      else
        nest(run.direction, children.sublist(run.start, run.end)),
  ];
}

/// 让子树按 [text] 的内容方向排布，而不是继承界面方向。
///
/// 纯布局层，与设计系统无关（M3E / Cupertino 共用同一份）。子树里凡是读
/// [Directionality] 的东西（`Wrap` / `Row` 的主轴方向、`EdgeInsetsDirectional`、
/// `BorderRadiusDirectional`、`AlignmentDirectional`）都跟着内容走，所以高亮盒的
/// 「首 / 尾」圆角与外扩要写成 start / end，不写物理的 left / right。
class ContentDirectionality extends StatelessWidget {
  const ContentDirectionality({
    required this.text,
    required this.child,
    super.key,
  });

  /// 决定方向的内容。传这一段 widget 实际排出来的那段文字（一行 / 一个词），
  /// 不传整篇：每行各按自己的首个强方向字符定方向。
  final String text;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: contentTextDirection(text),
      child: child,
    );
  }
}

/// 可折行的一行逐字 / 逐词内容：整行方向取自内容，行内反向的一段自成一体。
///
/// 纯布局层，与设计系统无关。[texts] 与 [children] 一一对应（`texts[i]` 是
/// `children[i]` 排出来的文字）。整行方向是 [texts] 拼起来的首个强方向字符；与它
/// 反向的方向段包进一个内层 `Wrap`，段内按段方向排、仍可在单位之间折行。
///
/// 已知限制：反向段是外层 `Wrap` 的一个 child，当前行剩余宽度放不下时整段挪到
/// 下一行再折，不会先填满上一行（UAX#9 是折行之后逐行重排，`Wrap` 给不出这一步）；
/// 成对标点不做镜像；逐字渲染不做阿拉伯文连字塑形。
class ContentDirectionWrap extends StatelessWidget {
  const ContentDirectionWrap({
    required this.texts,
    required this.children,
    this.alignment = WrapAlignment.start,
    this.runSpacing = 0,
    super.key,
  });

  final List<String> texts;
  final List<Widget> children;
  final WrapAlignment alignment;
  final double runSpacing;

  @override
  Widget build(BuildContext context) {
    final TextDirection base = contentTextDirection(texts.join());
    return Directionality(
      textDirection: base,
      child: Wrap(
        alignment: alignment,
        runSpacing: runSpacing,
        children: _nestOpposingRuns(
          texts: texts,
          children: children,
          base: base,
          nest: (TextDirection direction, List<Widget> run) => Directionality(
            textDirection: direction,
            child: Wrap(
              alignment: alignment,
              runSpacing: runSpacing,
              children: run,
            ),
          ),
        ),
      ),
    );
  }
}

/// 不可折行的一个词（或一组字）：词内方向取自这个词自己的内容。
///
/// 纯布局层，与设计系统无关。[texts] 与 [children] 一一对应。词的方向是它的首个
/// 强方向字符，没有（纯数字 / 标点）时从左往右；词内反向的一段（分词器没切开的
/// 「אבCD」、还没分好词的整行）包进一个内层 `Row`。RTL 行里嵌的英文词因此仍从左
/// 往右。
class ContentDirectionRow extends StatelessWidget {
  const ContentDirectionRow({
    required this.texts,
    required this.children,
    this.crossAxisAlignment = CrossAxisAlignment.center,
    super.key,
  });

  final List<String> texts;
  final List<Widget> children;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    final TextDirection base = contentTextDirection(texts.join());
    return Directionality(
      textDirection: base,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: crossAxisAlignment,
        children: _nestOpposingRuns(
          texts: texts,
          children: children,
          base: base,
          nest: (TextDirection direction, List<Widget> run) => Directionality(
            textDirection: direction,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: crossAxisAlignment,
              children: run,
            ),
          ),
        ),
      ),
    );
  }
}

/// 仅为排版宿主推断语言。其余 RTL 文字无单一可靠的语言推断，交给文档元数据。
String? rtlTypographyLanguage(int rune) {
  if (!_isRtlScriptRune(rune)) return null;
  if (rune >= 0x0590 && rune <= 0x05FF) return 'he';
  if ((rune >= 0x0600 && rune <= 0x06FF) ||
      (rune >= 0x0750 && rune <= 0x077F)) {
    return 'ar';
  }
  return null;
}
