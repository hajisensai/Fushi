/// 卡面 HTML 的按语境改写：照 HTML 词法把一段 HTML 切成「文字 / 注释 / 标签 / 原始文本元素
/// 内容（`<script>`、`<style>` 等）」，只在调用方关心的语境里换内容，其余**逐字节原样**输出。
///
/// 为什么不用正则一把扫（BUG-5949）：卡面改写以前对整段 HTML 跑 `src=` / `url(` 正则，
/// `<script>` 里的 JS 也被当成 HTML / CSS 改——导入模板的 `function glyphUrl(c, i)` 被改成
/// `function glyphurl("https://srs.local/media/c%2C%20i")`，整段脚本语法错误。按「跳过 script」
/// 的正则修也不行：注释里写着字面的 `<script>`（同一个模板的文件头注释就有）会让正则从注释
/// 一路吞到真正的 `</script>`。所以必须按词法走：注释、原始文本元素、带引号的属性值各认各的。
///
/// 只做卡面改写需要的那一层词法（WHATWG tokenizer 的子集），不建 DOM、不重新序列化：
/// - `<!-- … -->` 注释（含 `<!-->`、`<!--->` 这两种空注释）、`<!…>` / `<?…>` 假注释、结束标签：原样；
/// - 开始标签：解析属性（名字、带引号 / 不带引号的值），值交给 [SrsHtmlAttrRewrite]；
/// - [kSrsHtmlRawTextElements] 的内容：直到对应的 `</名字` 结束标签，交给 [SrsHtmlRawTextRewrite]
///   （只换内容）或 [SrsHtmlRawElementRewrite]（换整个元素，含开始 / 结束标签）；
/// - 其余是文字，原样。
///
/// 与设计系统无关的纯函数，不依赖 Flutter，单测直接调。
library;

/// 内容按原始文本处理的元素（HTML 规范 raw text / escapable raw text / 开着脚本时的 noscript）：
/// 里面的 `<` 不开标签，直到同名结束标签为止。
const Set<String> kSrsHtmlRawTextElements = <String>{
  'script',
  'style',
  'textarea',
  'title',
  'xmp',
  'iframe',
  'noembed',
  'noframes',
  'noscript',
};

/// 属性改写回调：[tag] / [attr] 已转小写，[rawValue] 是值的原文（未解实体、不含引号），
/// [quote] 是原来的引号（`"`、`'`，不带引号时为空串）。返回 null = 不改；返回字符串 = 新的值
/// 原文（调用方负责按 [quote] 转义；原来不带引号时由扫描器补上 `"`）。
typedef SrsHtmlAttrRewrite =
    String? Function(String tag, String attr, String rawValue, String quote);

/// 原始文本元素内容改写回调：[tag] 已转小写。返回 null = 不改。
typedef SrsHtmlRawTextRewrite = String? Function(String tag, String content);

/// 原始文本元素整体改写回调：[openTag] 是开始标签原文（`<style media="x">`），[content] 是内容，
/// [closed] = 后面有结束标签（没有时元素一直到 HTML 结尾）。返回 null = 不改（再交给
/// [SrsHtmlAttrRewrite] / [SrsHtmlRawTextRewrite]）；返回字符串 = 换掉整个元素（含结束标签）。
typedef SrsHtmlRawElementRewrite =
    String? Function(String tag, String openTag, String content, bool closed);

/// 按语境改写 [html]（见文件头）。回调都不改时返回的就是 [html] 本身。
String srsRewriteHtml(
  String html, {
  SrsHtmlAttrRewrite? attribute,
  SrsHtmlRawTextRewrite? rawText,
  SrsHtmlRawElementRewrite? rawElement,
}) {
  if (!html.contains('<')) return html;
  final _Scanner s = _Scanner(html, attribute, rawText, rawElement);
  s.run();
  return s.changed ? s.out.toString() : html;
}

/// [html] 里每个 [tag]（小写；须是 [kSrsHtmlRawTextElements] 之一）元素的区间 `[start, end)`，
/// 含开始与结束标签（没有结束标签时到 HTML 结尾）。按同一套词法定位：注释里、属性值里、别的
/// 原始文本元素里写着的 `<script>` 字样都不算（按正则找 `<script>…</script>` 做不到这点）。
List<(int, int)> srsHtmlRawElementSpans(String html, String tag) {
  assert(kSrsHtmlRawTextElements.contains(tag), tag);
  final List<(int, int)> spans = <(int, int)>[];
  if (!html.contains('<')) return spans;
  _Scanner(
    html,
    null,
    null,
    null,
    onRawElement: (String t, int start, int end) {
      if (t == tag) spans.add((start, end));
    },
  ).run();
  return spans;
}

bool _isAsciiLetter(int c) =>
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);

bool _isSpace(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D;

class _Scanner {
  _Scanner(
    this.html,
    this.attribute,
    this.rawText,
    this.rawElement, {
    this.onRawElement,
  });

  final String html;
  final SrsHtmlAttrRewrite? attribute;
  final SrsHtmlRawTextRewrite? rawText;
  final SrsHtmlRawElementRewrite? rawElement;

  /// 每遇到一个原始文本元素报一次它的区间（[srsHtmlRawElementSpans] 用；只观察，不改写）。
  final void Function(String tag, int start, int end)? onRawElement;
  final StringBuffer out = StringBuffer();
  bool changed = false;

  /// 已经写进 [out] 的位置（之前的原文都已输出）。
  int _flushed = 0;

  int get _n => html.length;

  void _flushTo(int end) {
    if (end > _flushed) out.write(html.substring(_flushed, end));
    _flushed = end;
  }

  void _replace(int start, int end, String text) {
    _flushTo(start);
    out.write(text);
    _flushed = end;
    changed = true;
  }

  void run() {
    int i = 0;
    while (i < _n) {
      final int lt = html.indexOf('<', i);
      if (lt < 0 || lt + 1 >= _n) break;
      final int c = html.codeUnitAt(lt + 1);
      if (html.startsWith('<!--', lt)) {
        i = _commentEnd(lt);
      } else if (c == 0x21 /* ! */ || c == 0x3F /* ? */ ) {
        i = _gtEnd(lt + 2);
      } else if (c == 0x2F /* / */ ) {
        // `</` + 字母 = 结束标签；`</>` 被丢弃；其余是假注释。都到下一个 `>` 为止。
        i = _gtEnd(lt + 2);
      } else if (_isAsciiLetter(c)) {
        i = _startTag(lt);
      } else {
        i = lt + 1;
      }
    }
    _flushTo(_n);
  }

  /// `<!--` 开头的注释结束位置（不含 `-->` 时到结尾）。
  int _commentEnd(int lt) {
    final int body = lt + 4;
    if (html.startsWith('>', body)) return body + 1;
    if (html.startsWith('->', body)) return body + 2;
    final int end = html.indexOf('-->', body);
    return end < 0 ? _n : end + 3;
  }

  /// 从 [from] 起下一个 `>` 之后的位置（没有时到结尾）。
  int _gtEnd(int from) {
    final int end = html.indexOf('>', from);
    return end < 0 ? _n : end + 1;
  }

  /// 开始标签：解析名字与属性，收集属性值改写；原始文本元素再吞掉内容。返回标签（与内容）
  /// 之后的位置。改写先记下、最后统一落：整元素改写优先，命中时属性 / 内容改写作废。
  int _startTag(int lt) {
    final List<(int, int, String)> edits = <(int, int, String)>[];
    int j = lt + 1;
    while (j < _n) {
      final int c = html.codeUnitAt(j);
      if (_isSpace(c) || c == 0x2F || c == 0x3E) break;
      j++;
    }
    final String tag = html.substring(lt + 1, j).toLowerCase();
    while (j < _n) {
      int c = html.codeUnitAt(j);
      if (_isSpace(c) || c == 0x2F /* / */ ) {
        j++;
        continue;
      }
      if (c == 0x3E /* > */ ) {
        j++;
        break;
      }
      // 属性名：第一个字符可以是 `=`（规范如此），之后到空白 / `/` / `>` / `=`。
      final int nameStart = j;
      j++;
      while (j < _n) {
        c = html.codeUnitAt(j);
        if (_isSpace(c) || c == 0x2F || c == 0x3E || c == 0x3D) break;
        j++;
      }
      final String name = html.substring(nameStart, j).toLowerCase();
      int k = j;
      while (k < _n && _isSpace(html.codeUnitAt(k))) {
        k++;
      }
      if (k >= _n || html.codeUnitAt(k) != 0x3D /* = */ ) {
        continue; // 没有值的属性。
      }
      k++;
      while (k < _n && _isSpace(html.codeUnitAt(k))) {
        k++;
      }
      if (k >= _n) {
        j = k;
        break;
      }
      final int q = html.codeUnitAt(k);
      if (q == 0x3E /* > */ ) {
        j = k; // `a=>`：空值，`>` 由循环开头收尾。
        continue;
      }
      final int valueStart;
      final int valueEnd;
      final String quote;
      if (q == 0x22 || q == 0x27) {
        quote = String.fromCharCode(q);
        valueStart = k + 1;
        final int close = html.indexOf(quote, valueStart);
        valueEnd = close < 0 ? _n : close;
        j = close < 0 ? _n : close + 1;
      } else {
        quote = '';
        valueStart = k;
        int e = k;
        while (e < _n) {
          final int ch = html.codeUnitAt(e);
          if (_isSpace(ch) || ch == 0x3E) break;
          e++;
        }
        valueEnd = e;
        j = e;
      }
      final String raw = html.substring(valueStart, valueEnd);
      final String? next = attribute?.call(tag, name, raw, quote);
      if (next != null && next != raw) {
        edits.add((valueStart, valueEnd, quote.isEmpty ? '"$next"' : next));
      }
    }
    if (!kSrsHtmlRawTextElements.contains(tag)) {
      _apply(edits);
      return j;
    }
    // 原始文本：到 `</tag` + 空白 / `/` / `>`（只按 ASCII 比大小写）为止。
    final int contentStart = j;
    final int contentEnd = _rawTextEnd(tag, contentStart);
    final bool closed = contentEnd < _n;
    final int elementEnd = closed ? _gtEnd(contentEnd) : _n;
    onRawElement?.call(tag, lt, elementEnd);
    final String content = html.substring(contentStart, contentEnd);
    final String? whole = rawElement?.call(
      tag,
      html.substring(lt, contentStart),
      content,
      closed,
    );
    if (whole != null) {
      _replace(lt, elementEnd, whole);
      return elementEnd;
    }
    final String? next = rawText?.call(tag, content);
    if (next != null && next != content) {
      edits.add((contentStart, contentEnd, next));
    }
    _apply(edits);
    return elementEnd;
  }

  void _apply(List<(int, int, String)> edits) {
    for (final (int start, int end, String text) in edits) {
      _replace(start, end, text);
    }
  }

  /// [tag]（小写 ASCII）的结束标签位置（没有时为 HTML 长度）。只按 ASCII 比大小写：不能对
  /// 整段 HTML 调 `toLowerCase()`，个别字符（`İ`）转小写后长度会变，下标就对不上原文了。
  int _rawTextEnd(String tag, int from) {
    int at = from;
    while (true) {
      final int hit = html.indexOf('</', at);
      if (hit < 0) return _n;
      final int nameStart = hit + 2;
      final int after = nameStart + tag.length;
      if (after > _n) return _n;
      bool same = true;
      for (int t = 0; t < tag.length; t++) {
        final int c = html.codeUnitAt(nameStart + t);
        final int lowered = (c >= 0x41 && c <= 0x5A) ? c + 0x20 : c;
        if (lowered != tag.codeUnitAt(t)) {
          same = false;
          break;
        }
      }
      if (same) {
        if (after == _n) return hit;
        final int c = html.codeUnitAt(after);
        if (_isSpace(c) || c == 0x2F || c == 0x3E) return hit;
      }
      at = nameStart;
    }
  }
}
