// 源码守卫的词法掩码原语：纯 Dart，不依赖 flutter_test / test。
//
// 单独成文件是因为 `packages/*` 的纯 Dart 测试也要用同一套掩码（它们不能导入
// flutter_test）；带 `fail` 的窗口原语留在 source_guard.dart，那边整份转出本文件。

import 'dart:typed_data';

// ---------------------------------------------------------------------------
// 最小词法扫描：把注释（可选：字符串字面量）替换成**等长空白**
// ---------------------------------------------------------------------------
//
// 为什么必须「等长」而不是「删掉」：所有守卫都用 indexOf/substring 在源码上切片。
// 只要掩码后长度与换行位置与原文逐字节一致，就能在掩码串上算下标、回原串上取子串。
// 删除式剥离（`replaceAll(..., '')`）做不到这点，切片会整体错位。
//
// 为什么必须词法扫描而不是「按行看开头 + 引号数量启发式」：
// - `/* needle */` 既不以 `//` 开头也不以 `*` 开头，行式规则一概放行 ⇒ 要求型断言
//   （isTrue）可以被「把断言字面量塞进块注释」骗绿；
// - 「含引号的行整行放行」是用「可能漏剪」换「可能误剪」的权宜之计，
//   `final u = 'https://x/a'; // Fnv1a` 会把注释里的 Fnv1a 当命中；
// - 三引号多行串（全仓 27 个 .dart 在用，lib/src/reader/ 注入 JS/CSS 占 6 个）里的
//   花括号会把 methodBody 的配对扫描当场带偏。
// 三类洞的成因是同一个：没有真的分辨「这个字符处在什么词法状态里」。

void _emit(StringBuffer out, String c, bool mask) {
  if (!mask) {
    out.write(c);
  } else {
    out.write(c == '\n' ? '\n' : ' ');
  }
}

final RegExp sourceIdentifierChar = RegExp(r'[A-Za-z0-9_$]');

/// 扫一段字符串字面量，从开引号处 [i] 起，返回闭引号之后的下标。
///
/// 认得：单/双引号、三引号多行串、`r` 前缀原始串、反斜杠转义、`${...}` 插值
/// （插值内部是真代码，可能再含引号与花括号，按深度配对跳过）。
///
/// [tripleSpans] 非空时，把每个**三引号串的内容区间** `[起, 止)` 追加进去（不含引号
/// 本身）。这是 [maskCommentsAndScriptLines] 用来定位「内嵌 JS/CSS 语料」的唯一依据：
/// 本仓把大段脚本放在三引号串里，而单引号串里放的多半是 URL 之类的普通常量，两者
/// 必须区别对待，否则 `'https://x'` 会被 JS 词法器当成 `https:` + 行注释砍掉。
int _scanStringLiteral(
  String src,
  int i,
  _Units out, {
  required bool mask,
  required bool raw,
  List<List<int>>? tripleSpans,
}) {
  final int n = src.length;
  final int quote = src.codeUnitAt(i);
  final bool triple =
      i + 2 < n &&
      src.codeUnitAt(i + 1) == quote &&
      src.codeUnitAt(i + 2) == quote;
  final int quoteLen = triple ? 3 : 1;
  for (int k = 0; k < quoteLen; k++) {
    out.emit(quote, mask);
  }
  i += quoteLen;
  final int contentStart = i;
  while (i < n) {
    final int c = src.codeUnitAt(i);
    if (!raw && c == _backslash && i + 1 < n) {
      out.emit(c, mask);
      out.emit(src.codeUnitAt(i + 1), mask);
      i += 2;
      continue;
    }
    if (!triple && c == _newline) {
      // 单行串没闭合（源码本就不该出现）：就地收口，绝不把文件剩余部分吞成串。
      out.add(_newline);
      return i + 1;
    }
    if (c == quote) {
      if (!triple) {
        out.emit(c, mask);
        return i + 1;
      }
      if (i + 2 < n &&
          src.codeUnitAt(i + 1) == quote &&
          src.codeUnitAt(i + 2) == quote) {
        for (int k = 0; k < 3; k++) {
          out.emit(quote, mask);
        }
        tripleSpans?.add(<int>[contentStart, i]);
        return i + 3;
      }
    }
    if (!raw &&
        c == _dollar &&
        i + 1 < n &&
        src.codeUnitAt(i + 1) == _openBrace) {
      out.emit(c, mask);
      out.emit(_openBrace, mask);
      i += 2;
      int depth = 1;
      while (i < n && depth > 0) {
        final int d = src.codeUnitAt(i);
        if (d == _singleQuote || d == _doubleQuote) {
          // 插值里的原始串（`${v.replaceAll(r'\', '/')}`）同样不认反斜杠转义：按普通串扫会把
          // `r'\'` 的闭引号当成被转义，一路吞到下一个引号，后面的花括号配对全部错位。
          final int before = src.codeUnitAt(i - 1);
          final bool nestedRaw =
              (before == _lowerR || before == _upperR) &&
              (i < 2 || !_isIdentifierUnit(src.codeUnitAt(i - 2)));
          i = _scanStringLiteral(
            src,
            i,
            out,
            mask: mask,
            raw: nestedRaw,
            tripleSpans: tripleSpans,
          );
          continue;
        }
        if (d == _openBrace) depth++;
        if (d == _closeBrace) depth--;
        out.emit(d, mask);
        i++;
      }
      continue;
    }
    out.emit(c, mask);
    i++;
  }
  return i;
}

const int _newline = 0x0A;
const int _space = 0x20;
const int _doubleQuote = 0x22;
const int _dollar = 0x24;
const int _singleQuote = 0x27;
const int _star = 0x2A;
const int _slash = 0x2F;
const int _upperR = 0x52;
const int _backslash = 0x5C;
const int _lowerR = 0x72;
const int _openBrace = 0x7B;
const int _closeBrace = 0x7D;

/// [sourceIdentifierChar] 的码元版：`[A-Za-z0-9_$]`。
bool _isIdentifierUnit(int u) =>
    (u >= 0x61 && u <= 0x7A) ||
    (u >= 0x41 && u <= 0x5A) ||
    (u >= 0x30 && u <= 0x39) ||
    u == 0x5F ||
    u == _dollar;

/// 掩码输出：按 UTF-16 码元写（不逐字符造 `String`），最后一次性拼回串。
///
/// 掩码对全仓源码（app + test + 包，一亿多码元）跑，逐字符 `source[i]` / `StringBuffer.write`
/// 每个字符都要分配一个单字符串，整仓一遍要十几秒；码元数组是同一份输出、没有分配。
final class _Units {
  _Units(int capacity) : _buf = Uint16List(capacity < 16 ? 16 : capacity);

  Uint16List _buf;
  int _length = 0;

  void add(int unit) {
    if (_length == _buf.length) {
      _buf = Uint16List(_buf.length * 2)..setRange(0, _length, _buf);
    }
    _buf[_length++] = unit;
  }

  /// [mask] 时换成空白（换行保留），否则原样。
  void emit(int unit, bool mask) =>
      add(!mask || unit == _newline ? unit : _space);

  /// 写出到目前为止的内容（掩码保证与输入等长，所以下标与原文一一对应）。
  Uint16List get units => Uint16List.sublistView(_buf, 0, _length);

  @override
  String toString() => String.fromCharCodes(_buf, 0, _length);
}

_Units _maskUnits(
  String source, {
  required bool lineComments,
  required bool stringLiterals,
  required bool maskStringContent,
  bool nestedBlockComments = true,
  List<List<int>>? tripleSpans,
}) {
  final int n = source.length;
  final _Units out = _Units(n);
  int i = 0;
  while (i < n) {
    final int c = source.codeUnitAt(i);
    if (lineComments &&
        c == _slash &&
        i + 1 < n &&
        source.codeUnitAt(i + 1) == _slash) {
      while (i < n && source.codeUnitAt(i) != _newline) {
        out.add(_space);
        i++;
      }
      continue;
    }
    if (c == _slash && i + 1 < n && source.codeUnitAt(i + 1) == _star) {
      // Dart 的块注释**可嵌套**，按深度收口；CSS / JS 的**不嵌套**，首个 `*/` 就收口。
      // 拿 Dart 规则去扫 CSS 会在「注释掉一段本身含注释的规则」时把文件剩余部分整段
      // 吞掉（深度永远回不到 0）——那之后所有断言都对着空串跑，静默全绿。
      int depth = 0;
      while (i < n) {
        final int d = source.codeUnitAt(i);
        if (nestedBlockComments &&
            d == _slash &&
            i + 1 < n &&
            source.codeUnitAt(i + 1) == _star) {
          depth++;
          out
            ..add(_space)
            ..add(_space);
          i += 2;
          continue;
        }
        if (!nestedBlockComments && depth == 0) {
          depth = 1;
          out
            ..add(_space)
            ..add(_space);
          i += 2;
          continue;
        }
        if (d == _star && i + 1 < n && source.codeUnitAt(i + 1) == _slash) {
          depth--;
          out
            ..add(_space)
            ..add(_space);
          i += 2;
          if (depth <= 0) break;
          continue;
        }
        out.add(d == _newline ? _newline : _space);
        i++;
      }
      continue;
    }
    if (stringLiterals) {
      if (c == _singleQuote || c == _doubleQuote) {
        i = _scanStringLiteral(
          source,
          i,
          out,
          mask: maskStringContent,
          raw: false,
          tripleSpans: tripleSpans,
        );
        continue;
      }
      if ((c == _lowerR || c == _upperR) && i + 1 < n) {
        final int next = source.codeUnitAt(i + 1);
        if ((next == _singleQuote || next == _doubleQuote) &&
            (i == 0 || !_isIdentifierUnit(source.codeUnitAt(i - 1)))) {
          out.emit(c, maskStringContent);
          i = _scanStringLiteral(
            source,
            i + 1,
            out,
            mask: maskStringContent,
            raw: true,
            tripleSpans: tripleSpans,
          );
          continue;
        }
      }
    }
    out.add(c);
    i++;
  }
  return out;
}

String _mask(
  String source, {
  required bool lineComments,
  required bool stringLiterals,
  required bool maskStringContent,
  bool nestedBlockComments = true,
  List<List<int>>? tripleSpans,
}) => _maskUnits(
  source,
  lineComments: lineComments,
  stringLiterals: stringLiterals,
  maskStringContent: maskStringContent,
  nestedBlockComments: nestedBlockComments,
  tripleSpans: tripleSpans,
).toString();

/// 把 Dart / C++ / JS 源码里的 `//` 行注释与 `/* */` 块注释换成等长空白，
/// **字符串字面量原样保留**（`'https://x'` 里的 `//` 不会被当注释）。
///
/// 长度与换行位置与 [source] 逐字节一致，可直接拿掩码串的下标回原串切片。
String maskComments(String source) => _mask(
  source,
  lineComments: true,
  stringLiterals: true,
  maskStringContent: false,
);

/// 把注释掩掉后折叠全部空白，供必须跨 `dart format` 换行匹配的源码守卫使用。
///
/// 不能让消费端直接对原源码 `replaceAll(RegExp(r'\s+'), '')`：那会把注释里的
/// needle 一并折进语料，删掉真实实现、只留同文字注释时仍然假绿。
String compactCode(String source) =>
    maskComments(source).replaceAll(RegExp(r'\s+'), '');

/// 同 [maskComments]，并把字符串字面量的内容也换成空白。
///
/// 用于花括号 / 圆括号配对这类**结构**扫描：串里的花括号（尤其是三引号里注入的
/// JS/CSS）不再参与配对。
String maskCommentsAndStrings(String source) => _mask(
  source,
  lineComments: true,
  stringLiterals: true,
  maskStringContent: true,
);

/// CSS 版：只剥 `/* */`（CSS 没有 `//` 注释，也不按 Dart 规则解析引号）。
/// CSS 的块注释**不嵌套**，首个 `*/` 收口。同样等长，可直接拿下标回原串切片。
String maskCssComments(String source) => _mask(
  source,
  lineComments: false,
  stringLiterals: false,
  maskStringContent: false,
  nestedBlockComments: false,
);

/// HTML 版：把 `<!-- ... -->` 换成等长空白。
///
/// 为什么不能用 `replaceAll(RegExp(r'<!--.*?-->'), '')`：删除式剥离会让后续
/// `indexOf` 的下标与原文错位，「meta 是否出现在第一个 script 之前」这类**位置**断言
/// 就只能在删除后的串里自洽，一旦还要回原串取证就全错。等长掩码没有这个问题。
String maskHtmlComments(String source) {
  final StringBuffer out = StringBuffer();
  final int n = source.length;
  int i = 0;
  while (i < n) {
    if (source.startsWith('<!--', i)) {
      final int end = source.indexOf('-->', i + 4);
      final int stop = end < 0 ? n : end + 3;
      for (int k = i; k < stop; k++) {
        out.write(source[k] == '\n' ? '\n' : ' ');
      }
      i = stop;
      continue;
    }
    out.write(source[i]);
    i++;
  }
  return out.toString();
}

/// `#` 行注释版（Makefile / CMake / shell / YAML / *.properties）：把 `#` 到行尾
/// 换成**等长空白**。
///
/// 为什么需要单独一个：[maskComments] 只认 `//` 与 `/* */`，构建脚本里的 `#` 注释
/// 一律原样留下——`isFalse` 型断言（「这里不许再出现 media-kit 的旧产物名」）会被
/// 注释里的说明文字直接判红，而 `isTrue` 型断言会被注释里的同名字面量骗绿。
///
/// 为什么要跟引号状态：recipe 行里有 `sed 's/#x/y/'` 这类**引号内**的 `#`，
/// 无脑掩到行尾会把半条命令抹成空白，要求型断言随之凭空变红。误报比漏报危险，
/// 所以这里宁可漏掉引号内的注释，也不误剪命令。`\#`（转义的字面 `#`，Make 里表示
/// 真的井号）同样不算注释起点。
///
/// 引号状态**逐行重置**：构建脚本里跨行的引号极少，而一个漏配的引号若能传染到文件
/// 剩余部分，就会把后面所有内容当成串——那正是「静默全绿」的经典成因。
String maskHashComments(String source) {
  final StringBuffer out = StringBuffer();
  String quote = '';
  for (int i = 0; i < source.length; i++) {
    final String c = source[i];
    if (c == '\n') {
      out.write('\n');
      quote = '';
      continue;
    }
    if (quote.isEmpty && (c == "'" || c == '"')) {
      quote = c;
    } else if (quote == c) {
      quote = '';
    } else if (quote.isEmpty && c == '#' && (i == 0 || source[i - 1] != r'\')) {
      while (i < source.length && source[i] != '\n') {
        out.write(' ');
        i++;
      }
      i--; // 行末的 \n 留给下一轮；for 的 ++ 会把 i 抬回换行符上。
      continue;
    }
    out.write(c);
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// JS 词法掩码
// ---------------------------------------------------------------------------
//
// 为什么 Dart 那套掩码扫 JS 会出错：JS 多了两种 Dart 没有的词法状态，而它们都能
// 藏住 `/`：
// - **模板串** `` `a ${b} c` ``：反引号在 Dart 里不是引号，[maskComments] 会把
//   模板串里的 `//` 当行注释砍掉（假红），或把 `'` 当串起点后一路错到文件尾；
// - **正则字面量** `/^https?:\/\//i`：里面就写着 `//`。按 Dart 规则扫，`/` 后面的
//   `/` 触发行注释，从这里到行尾整段被抹掉——被守的代码凭空消失，要求型断言变红、
//   禁止型断言变假绿。`str.split('/')` 这类除号/正则歧义同理。
//
// 所以 JS 语料必须用 JS 的词法器。下面这套认：`//`、`/* */`（JS 不嵌套）、
// `'` / `"` 串、模板串（含 `${}` 里的真代码）、正则字面量（含 `[...]` 字符类里
// 不收口的 `/`）。仍然**等长**，下标可回原串切片。

/// 正则字面量前**允许**出现的字符。JS 里 `/` 是正则还是除号只能靠前一个有意义
/// token 判定：这些之后必然是「求值起点」，`/` 只能是正则开头。
///
/// `)` 与 `]` 有意不在表里（`(a+b)/2`、`arr[0]/2` 是除法）；`}` 在表里，因为语句块
/// 收口后跟正则是常见写法，而「对象字面量除以某数」在真实代码里不存在。
const String _kJsRegexAllowedAfter = r'(,=:[!&|?{};+-*%^~<>';

/// 这些关键字之后的 `/` 也只能是正则。
const Set<String> _kJsRegexAllowedKeywords = <String>{
  'return',
  'typeof',
  'instanceof',
  'in',
  'of',
  'new',
  'delete',
  'void',
  'throw',
  'do',
  'else',
  'yield',
  'await',
  'case',
};

/// 从 [i]（一个 `/`）起试着扫一条正则字面量，返回**标志位之后**的下标；
/// 不是合法正则（跨行未收口 / 空正则）返回 -1。
///
/// 先试扫再决定，避免「进了正则状态才发现不对」需要回退 [StringBuffer]。
int _jsRegexEnd(String src, int i) {
  final int n = src.length;
  int j = i + 1;
  if (j < n && (src[j] == '/' || src[j] == '*')) return -1; // 是注释不是正则。
  bool inClass = false;
  while (j < n) {
    final String c = src[j];
    if (c == '\n') return -1; // 正则不能跨行 ⇒ 这个 `/` 是除号或别的东西。
    if (c == r'\') {
      j += 2;
      continue;
    }
    if (c == '[') inClass = true;
    if (c == ']') inClass = false;
    if (c == '/' && !inClass) {
      j++;
      while (j < n && sourceIdentifierChar.hasMatch(src[j])) {
        j++; // 标志位 gimsuy。
      }
      return j;
    }
    j++;
  }
  return -1;
}

/// JS 词法掩码器。
///
/// 用类而不是一串嵌套闭包，是因为「代码 → 模板串 → `${}` 里又是代码」必须**互相
/// 递归**：插值里可以再写注释、正则、模板串。第一版把插值当成「按花括号深度跳过」
/// 的哑循环，结果 `${f(/* x */ 1)}` 里的注释掩不掉——单测当场抓到。
class _JsMasker {
  _JsMasker(this.src, {required this.maskLiteralContent});

  final String src;
  final bool maskLiteralContent;
  final StringBuffer out = StringBuffer();

  /// 最近一个有意义字符与它所在的标识符。注释是透明的，不更新这两个。
  String _lastChar = '';
  String _lastWord = '';

  int get _n => src.length;

  void _note(String c) {
    if (c.trim().isEmpty) return;
    if (sourceIdentifierChar.hasMatch(c)) {
      _lastWord = sourceIdentifierChar.hasMatch(_lastChar) ? '$_lastWord$c' : c;
    } else {
      _lastWord = '';
    }
    _lastChar = c;
  }

  /// 刚吐出一个「值」（串 / 模板 / 正则）：其后的 `/` 必然是除号。
  void _noteValue(String c) {
    _lastChar = c;
    _lastWord = '';
  }

  bool get _regexAllowed {
    if (_lastChar.isEmpty) return true;
    if (sourceIdentifierChar.hasMatch(_lastChar)) {
      return _kJsRegexAllowedKeywords.contains(_lastWord);
    }
    return _kJsRegexAllowedAfter.contains(_lastChar);
  }

  /// 是注释就整段掩成等长空白并返回注释后的下标；不是返回 -1。
  int _scanComment(int i) {
    if (i + 1 >= _n || src[i] != '/') return -1;
    if (src[i + 1] == '/') {
      int j = i;
      while (j < _n && src[j] != '\n') {
        out.write(' ');
        j++;
      }
      return j;
    }
    if (src[i + 1] == '*') {
      // JS 的块注释**不嵌套**：首个 `*/` 就收口（写成嵌套是语法错）。
      out.write('  ');
      int j = i + 2;
      while (j < _n) {
        if (src[j] == '*' && j + 1 < _n && src[j + 1] == '/') {
          out.write('  ');
          return j + 2;
        }
        out.write(src[j] == '\n' ? '\n' : ' ');
        j++;
      }
      return j;
    }
    return -1;
  }

  /// 扫 `'` / `"` 串：JS 的单双引号串不跨行（`\` 续行按转义吃掉）。
  int _scanQuoted(int i) {
    final String quote = src[i];
    _emit(out, quote, maskLiteralContent);
    int j = i + 1;
    while (j < _n) {
      final String c = src[j];
      if (c == r'\' && j + 1 < _n) {
        _emit(out, c, maskLiteralContent);
        _emit(out, src[j + 1], maskLiteralContent);
        j += 2;
        continue;
      }
      if (c == '\n') {
        out.write('\n');
        return j + 1; // 未闭合：就地收口，绝不吞掉文件剩余部分。
      }
      _emit(out, c, maskLiteralContent);
      j++;
      if (c == quote) return j;
    }
    return j;
  }

  /// 扫模板串。`${}` 里是**真代码**，交回 [_scanCode] 递归处理。
  int _scanTemplate(int i) {
    _emit(out, '`', maskLiteralContent);
    int j = i + 1;
    while (j < _n) {
      final String c = src[j];
      if (c == r'\' && j + 1 < _n) {
        _emit(out, c, maskLiteralContent);
        _emit(out, src[j + 1], maskLiteralContent);
        j += 2;
        continue;
      }
      if (c == '`') {
        _emit(out, c, maskLiteralContent);
        return j + 1;
      }
      if (c == r'$' && j + 1 < _n && src[j + 1] == '{') {
        _emit(out, c, maskLiteralContent);
        _emit(out, '{', maskLiteralContent);
        j = _scanCode(j + 2, stopAtCloseBrace: true);
        if (j < _n && src[j] == '}') {
          _emit(out, '}', maskLiteralContent);
          j++;
        }
        continue;
      }
      _emit(out, c, maskLiteralContent);
      j++;
    }
    return j;
  }

  /// 扫一段代码，直到源码末尾；[stopAtCloseBrace] 时在**多余的** `}` 处停下
  /// 并把它留给调用方（模板插值的收口）。
  int _scanCode(int i, {required bool stopAtCloseBrace}) {
    int depth = 0;
    while (i < _n) {
      final String c = src[i];
      final int afterComment = _scanComment(i);
      if (afterComment >= 0) {
        i = afterComment;
        continue;
      }
      if (c == '/' && _regexAllowed) {
        final int end = _jsRegexEnd(src, i);
        if (end > 0) {
          for (int k = i; k < end; k++) {
            _emit(out, src[k], maskLiteralContent);
          }
          i = end;
          _noteValue('/');
          continue;
        }
      }
      if (c == "'" || c == '"') {
        i = _scanQuoted(i);
        _noteValue(c);
        continue;
      }
      if (c == '`') {
        i = _scanTemplate(i);
        _noteValue('`');
        continue;
      }
      if (c == '}') {
        if (stopAtCloseBrace && depth == 0) return i;
        depth--;
      }
      if (c == '{') depth++;
      out.write(c);
      _note(c);
      i++;
    }
    return i;
  }

  String run() {
    _scanCode(0, stopAtCloseBrace: false);
    return out.toString();
  }
}

String _maskJs(String source, {required bool maskLiteralContent}) =>
    _JsMasker(source, maskLiteralContent: maskLiteralContent).run();

/// 把 **JS 源码**里的 `//` 行注释与 `/* */` 块注释换成等长空白，串 / 模板串 /
/// 正则字面量的内容原样保留。
///
/// 扫 `.js` 资产（`assets/`、`tools/browser-extension/`、`lib/src/reader/` 注入的
/// 脚本）的守卫一律用它，别用 [maskComments]——后者不认模板串与正则字面量，
/// `/^https?:\/\//i` 会被当成「除号 + 行注释」，从正则处到行尾整段凭空消失。
String maskJsComments(String source) =>
    _maskJs(source, maskLiteralContent: false);

/// 同 [maskJsComments]，并把串 / 模板串 / 正则的内容也换成空白。
///
/// 用于 JS 上的花括号 / 圆括号**结构**扫描（见 [methodBody] 的 [SourceLexicon.js]）：
/// 串里的花括号不再参与配对。
String maskJsCommentsAndStrings(String source) =>
    _maskJs(source, maskLiteralContent: true);

/// [maskComments] 的超集，专供**「Dart 文件里用三引号串装 JS/CSS」**这种语料：
/// 先按 Dart 词法掩码，再对每个三引号串的内容按 **JS 词法**掩一遍。
///
/// 为什么需要它：本仓有一批 Dart 文件把大段 JS/CSS 放在三引号串里
/// （`reader_fushi/webview.part.dart`、`reader_visual_novel_scripts.dart`、
/// `reader_content_styles.dart`）。[maskComments] **按设计保留串内容**（这样
/// `'https://x'` 里的 `//` 才不会被当注释砍掉），代价是串内的 JS/CSS 注释原样留着，
/// 扫这些语料的守卫会被一条 JS 注释骗绿。
///
/// 为什么只对**三引号**串套 JS 词法、不对全文件套：单引号串里放的多半是 URL 之类
/// 的普通常量，`'https://x'` 交给 JS 词法器会被读成 `https:` + 行注释而砍掉半行。
/// 三引号串是本仓「这里面是脚本」的事实约定，边界就取在这里。
///
/// 相对旧版「整行以 `//` 开头就掩掉」的改进：行尾注释（`foo(); // note`）、块注释
/// （`/* note */`）现在都掩得掉，而模板串与正则字面量里的 `//` 不再被误砍。为了
/// 绝不比旧版**放松**，整行 `//` 那一遍仍然保留（取并集）。
String maskCommentsAndScriptLines(String source) {
  // 同一遍 Dart 掩码同时给出 [maskComments] 的结果与三引号串的内容区间（`[起, 止)`，
  // 不含引号本身），不再各扫一遍。
  final List<List<int>> spans = <List<int>>[];
  final Uint16List units = _maskUnits(
    source,
    lineComments: true,
    stringLiterals: true,
    maskStringContent: false,
    tripleSpans: spans,
  ).units;
  for (final List<int> span in spans) {
    final String masked = maskJsComments(source.substring(span[0], span[1]));
    for (int k = 0; k < masked.length; k++) {
      // JS 掩码只会把字符变空白，不会引入新内容：原本已被 Dart 掩掉的位置保持空白。
      final int u = masked.codeUnitAt(k);
      if (u == _space || u == _newline) units[span[0] + k] = u;
    }
  }
  // 整行 `//`（按原文判：行首空白之后是 `//`）整行掩成空白。掩码等长、换行位置不变，
  // 原文的行与掩码串的行逐一对齐。
  final int n = source.length;
  int lineStart = 0;
  while (lineStart <= n) {
    int lineEnd = source.indexOf('\n', lineStart);
    if (lineEnd < 0) lineEnd = n;
    if (_startsWithLineComment(source, lineStart, lineEnd)) {
      units.fillRange(lineStart, lineEnd, _space);
    }
    lineStart = lineEnd + 1;
  }
  return String.fromCharCodes(units);
}

/// 原文 `[start, end)` 这一行去掉行首空白（[String.trimLeft] 的口径）后以 `//` 开头。
bool _startsWithLineComment(String source, int start, int end) {
  int i = start;
  while (i < end) {
    final int u = source.codeUnitAt(i);
    if (u == _space || u == 0x09) {
      i++;
      continue;
    }
    // 行首空白之后第一个是可见 ASCII：trimLeft 也停在这里。
    if (u > _space && u < 0x7F) {
      return u == _slash && i + 1 < end && source.codeUnitAt(i + 1) == _slash;
    }
    // 别的空白（`\r`、全角空格、BOM……）交给 trimLeft 本身判。
    return source.substring(start, end).trimLeft().startsWith('//');
  }
  return false;
}

// ---------------------------------------------------------------------------
// 按语句切 Dart 源码：跨 `dart format` 折行的判定式用
// ---------------------------------------------------------------------------

/// 一条「语句」：[line] 是它第一个非空白字符所在的行（从 1 起）；[text] 是去掉注释、折叠空白后的
/// 单行文本（字符串字面量原样保留，查「串里插了什么」用）；[code] 同 [text] 但字符串字面量也掩成空白
/// （查运算符 / 比较这类代码结构用，串里写的 `status != 0` 不算）。
typedef SourceStatement = ({int line, String text, String code});

/// 把 Dart 源码在结构符 `;` / `{` / `}`（不在注释、字符串里）处切开，每段折成一行。
///
/// 为什么不按物理行看：`dart format` 会在二元运算符处把超过 80 列的条件拆成两行
/// （`status !=\n    FfiStatus.ok`），按行跑的正则判定式对这种写法天然失明。切成语句
/// 再折叠空白后，比较运算符两侧总在同一段文本里；[SourceStatement.line] 指回起始行，
/// 报错位置照旧可读。注释先按 [maskComments] 掩掉，不会被折进语料。
List<SourceStatement> dartStatements(String source) {
  final String code = maskComments(source);
  final String structural = maskCommentsAndStrings(source);
  final RegExp space = RegExp(r'\s+');
  final List<SourceStatement> out = <SourceStatement>[];
  int start = 0;
  int startLine = 1;
  int line = 1;
  void flush(int end) {
    final String raw = code.substring(start, end);
    final String text = raw.replaceAll(space, ' ').trim();
    if (text.isEmpty) return;
    final String lead = raw.substring(0, raw.length - raw.trimLeft().length);
    out.add((
      line: startLine + '\n'.allMatches(lead).length,
      text: text,
      code: structural.substring(start, end).replaceAll(space, ' ').trim(),
    ));
  }

  for (int i = 0; i < structural.length; i++) {
    final String c = structural[i];
    if (c == ';' || c == '{' || c == '}') {
      flush(i);
      start = i + 1;
      startLine = line;
    } else if (c == '\n') {
      line++;
    }
  }
  flush(structural.length);
  return out;
}
