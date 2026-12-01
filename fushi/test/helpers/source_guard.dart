import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'source_mask.dart';

export 'source_mask.dart';

// ---------------------------------------------------------------------------
// 窗口原语
// ---------------------------------------------------------------------------

/// 源码扫描守卫的共享窗口原语。
///
/// 源码守卫经常要「只在某个方法体内」断言，旧写法是 `src.substring(start, start + 800)`
/// 或 `src.indexOf('  }', start)`：
/// - 固定字符窗口随方法体变长/变短而漂移，方法一重构断言就凭空变假；
/// - `'  }'` 会命中任意更深缩进行的尾部，方法体里出现第一个嵌套块窗口就被截断。
///
/// 两种漂移都不是「行为退化」，而是守卫自身塌掉——本仓已因此在 CI 上红过。
/// [methodBody] 用花括号配对定边界：窗口由源码结构决定，与长度、嵌套无关。
///
/// 三处词法保护：
/// - 签名在**注释里**首现时不再锚错（先掩码注释再 indexOf）；
/// - 命名参数 `foo({required int a})` 的左花括号在参数表里，先把参数表圆括号配对掉；
/// - 方法体里字符串（含三引号 JS/CSS）与注释中的花括号不参与配对。
///
/// 找不到签名、找不到方法体、括号不配对一律 `fail`，绝不返回空串也绝不返回**邻居的
/// 实现**——两者都会让后续 `contains` 静默变假（要求型断言假红 / 禁止型断言假绿），
/// 是最典型的假绿源。
/// 被扫描语料的词法族。决定 [methodBody] 用哪套掩码去找签名与配对花括号。
///
/// [SourceLexicon.dart] 同时适用 C++（`//`、`/* */`、单双引号，规则一致；C++ 的
/// 原始串 `R"(...)"` 不认，目标文件里有就别用结构窗口）。
/// [SourceLexicon.js] 额外认模板串与正则字面量。
enum SourceLexicon { dart, js }

/// 方法体的词法形态。
///
/// 花括号体与箭头体是 Dart 里**同等合法**的两种函数体，[methodBody] 必须都认：
/// 只认花括号的旧实现遇到 `T f(a) => expr;` 会跳过参数表后一路 `indexOf('{')` 找到
/// **下一个声明**的花括号，把邻居的实现当成"该函数的体"返回——不报错、不抛异常。
/// 那是最危险的假绿形态：窗口凭空变宽，禁止型断言读到邻居的内容而假红，要求型断言
/// 被邻居的内容喂绿。
enum MethodBodyForm {
  /// `T f(a) { … }`
  brace,

  /// `T f(a) => expr;`（含 `=> switch (x) { … };` 这类体内带花括号的表达式）
  arrow,
}

/// 一个方法体的形态与边界（下标都落在**掩码串**上，与原串逐字节对齐）。
class _MethodBodyBounds {
  const _MethodBodyBounds(this.form, this.close);

  final MethodBodyForm form;

  /// 收口字符的下标：花括号体是配对上的 `}`，箭头体是深度 0 的 `;`。
  final int close;
}

/// 从签名起点 [start] 起，在掩码串 [structural] 上定位方法体的形态与右边界。
///
/// 一遍扫描同时替掉旧实现的两段逻辑（"先把参数表圆括号配对掉"与"再 indexOf('{')"）：
/// 圆/方括号深度 >0 的位置一律跳过，于是命名参数的 `{`、可选位置参数的 `[`、默认值
/// 里的 `= () => x` 都不会被当成体的起点。深度 0 上先遇到谁就是谁：
/// - `=>` ⇒ 箭头体，右边界是深度 0 的 `;`（`=> switch (x) { … };` 里的花括号不收口）；
/// - `{`  ⇒ 花括号体，右边界由配对给出；
/// - `;`  ⇒ **没有体**（抽象声明 / `external` / 字段声明）⇒ 返回 null 让调用方 `fail`。
///
/// 最后一条是本函数存在的另一半理由：旧实现在这里会继续往后找下一个 `{`，同样静默
/// 返回邻居的实现。
_MethodBodyBounds? _methodBodyBounds(String structural, int start) {
  int depth = 0;
  for (int i = start; i < structural.length; i++) {
    final String c = structural[i];
    if (c == '(' || c == '[') {
      depth++;
      continue;
    }
    if (c == ')' || c == ']') {
      depth--;
      continue;
    }
    if (depth != 0) continue;
    if (c == '=' && i + 1 < structural.length && structural[i + 1] == '>') {
      final int semi = _arrowBodyEnd(structural, i + 2);
      if (semi < 0) return null;
      return _MethodBodyBounds(MethodBodyForm.arrow, semi);
    }
    if (c == '{') {
      final int close = _balancedBraceEnd(structural, i);
      if (close < 0) return null;
      return _MethodBodyBounds(MethodBodyForm.brace, close);
    }
    if (c == ';') return null;
  }
  return null;
}

/// 箭头体的收口：从 [from] 起找**深度 0** 的 `;`，圆/方/花括号内的分号不算。
///
/// 花括号也要计深度，否则 `=> switch (x) { 1 => 'a', _ => 'b' };` 里
/// `case` 体内的分号会提前收口。找不到返回 -1。
int _arrowBodyEnd(String structural, int from) {
  int depth = 0;
  for (int i = from; i < structural.length; i++) {
    final String c = structural[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
      continue;
    }
    if (c == ')' || c == ']' || c == '}') {
      depth--;
      continue;
    }
    if (c == ';' && depth == 0) return i;
  }
  return -1;
}

/// 审计钩子：置位后 [methodBody] 每次调用都往 stdout 打一行
/// `#MBAUDIT|<form>|<signature>`，用来**反向枚举**全仓有多少守卫锚在箭头函数上。
///
/// 只在专门的审计跑里开（`FUSHI_METHOD_BODY_AUDIT=1`），常规跑零开销、零输出。
final bool _methodBodyAudit =
    Platform.environment['FUSHI_METHOD_BODY_AUDIT'] == '1';

String methodBody(
  String src,
  String signature, {
  SourceLexicon lexicon = SourceLexicon.dart,
}) {
  // 找签名：只掩码注释（签名可能落在被扫描的字符串语料里，串要保留）。
  final String searchable = lexicon == SourceLexicon.js
      ? maskJsComments(src)
      : maskComments(src);
  // 配对：注释与字符串都掩掉，只剩真结构。
  final String structural = lexicon == SourceLexicon.js
      ? maskJsCommentsAndStrings(src)
      : maskCommentsAndStrings(src);
  final int start = searchable.indexOf(signature);
  if (start < 0) {
    fail('源码中找不到方法签名（注释内的同名文本不算）：$signature');
  }
  final _MethodBodyBounds? bounds = _methodBodyBounds(structural, start);
  if (_methodBodyAudit) {
    // ignore: avoid_print
    print(
      '#MBAUDIT|${bounds?.form.name ?? 'none'}|'
      '${signature.replaceAll('\n', r'\n')}',
    );
  }
  if (bounds == null) {
    fail(
      '方法签名后找不到可收口的方法体（花括号体不配对 / 箭头体缺分号 / '
      '这是个没有体的声明）：$signature',
    );
  }
  return src.substring(start, bounds.close + 1);
}

/// 按**函数名**取 [src] 里那个函数 / 方法的**实现体**原文；`=> expr;` 与 `{ … }`
/// 两种形态都认，`async` / `async*` / `sync*` 修饰符会被跳过（见 [_skipAsyncModifier]），
/// 找不到声明返回 null。
///
/// 名字里的 "topLevel" 只说明它不解析类作用域（同名方法取首个声明），**类成员方法
/// 一样能取**——BUG-1237 的可达性守卫正是拿它取 `_State` 里的私有异步方法。
///
/// 与 [methodBody] 的分工——两者都不可省：
/// - [methodBody] 的起点是**签名文本**的首次出现，找不到就 `fail`。适合"我知道这个
///   方法长什么样、它必须存在"的守卫。
/// - 本函数只给**名字**，自己在候选里筛掉调用点（`name(` 后面既不是 `=>` 也不是 `{`
///   的那些），并允许"没有这个函数"是个合法答案（返回 null 由调用方决定怎么报）。
///   适合"这个中转函数如果存在，它必须先查翻译表"这类**一跳可达**判据——被查的名字
///   是数据（来自另一处解析出的 callee），写不出固定签名文本。
///
/// 返回的是**体本身**：花括号体含 `{}`，箭头体是 `=>` 与 `;` 之间的表达式原文（不含
/// 两端）。调用方拿它做 [containsIdentifierCall] 之类的可达性判据。
///
/// 收口逻辑与 [methodBody] 共用 [_arrowBodyEnd] / [_balancedBraceEnd]：箭头体的
/// "深度 0 分号"规则只有一份，不会两处各写一遍再慢慢漂开。
String? topLevelFunctionBody(String src, String name) {
  final String structural = maskCommentsAndStrings(src);
  final RegExp declaration = RegExp(
    r'(?<![A-Za-z0-9_$.])' + RegExp.escape(name) + r'\s*\(',
  );
  for (final RegExpMatch match in declaration.allMatches(structural)) {
    final int open = match.end - 1;
    int depth = 0;
    int close = -1;
    for (int i = open; i < structural.length; i++) {
      if (structural[i] == '(') depth++;
      if (structural[i] == ')') {
        depth--;
        if (depth == 0) {
          close = i;
          break;
        }
      }
    }
    if (close < 0) continue;
    final int i = _skipAsyncModifier(structural, close + 1);
    if (i + 1 < structural.length &&
        structural[i] == '=' &&
        structural[i + 1] == '>') {
      final int semi = _arrowBodyEnd(structural, i + 2);
      if (semi < 0) return null;
      return src.substring(i + 2, semi);
    }
    if (i < structural.length && structural[i] == '{') {
      final int end = _balancedBraceEnd(structural, i);
      if (end < 0) return null;
      return src.substring(i, end + 1);
    }
    // 既不是 `=>` 也不是 `{`：这一处是**调用**而不是声明，继续找下一处。
  }
  return null;
}

/// 跳过参数表右括号之后的空白，以及 `async` / `async*` / `sync*` 修饰符，返回**体
/// 起点**（`=>` 或 `{`）的下标。
///
/// 为什么必须有它：[topLevelFunctionBody] 是拿「右括号后第一个非空白字符是不是
/// `=>` / `{`」来分辨**声明**与**调用点**的。异步函数的签名与体之间隔着一个
/// `async`，于是每一个 `Future<T> f(…) async { … }` 都会被判成调用点、被跳过，
/// 函数最终解析成 null——而 null 在「一跳可达」判据里的含义是**不可达**，守卫因此
/// 在实现完全正确时转红（BUG-1237 的可达性守卫就是被这条打出来的）。
///
/// 只认 `async` / `sync` 两个词（且必须是完整标识符），不做「跳过任意标识符」：
/// 后者会让 `if (foo(x)) { … }`、`x = foo(a) as T { …` 这类语境里的调用点被误判成
/// 声明，把窗口静默锚到别人的花括号上。宁可漏认一种修饰符，不可误认一个调用点。
int _skipAsyncModifier(String structural, int from) {
  int i = from;
  while (i < structural.length && structural[i].trim().isEmpty) {
    i++;
  }
  for (final String keyword in const <String>['async', 'sync']) {
    if (!structural.startsWith(keyword, i)) continue;
    final int after = i + keyword.length;
    if (after < structural.length &&
        sourceIdentifierChar.hasMatch(structural[after])) {
      continue; // `asyncHelper(` 之类：不是修饰符。
    }
    i = after;
    if (i < structural.length && structural[i] == '*') i++;
    while (i < structural.length && structural[i].trim().isEmpty) {
      i++;
    }
    break;
  }
  return i;
}

/// 从 [structural]（已掩码的语料）的左花括号 [open] 起做配对，返回配对上的 `}` 的
/// 下标；不配对返回 -1。掩码由调用方按语料词法先做好，这里只认结构。
int _balancedBraceEnd(String structural, int open) {
  int depth = 0;
  for (int i = open; i < structural.length; i++) {
    final String c = structural[i];
    if (c == '{') depth++;
    if (c == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 从**调用方给定的起点** [start] 起，用花括号配对切出到右边界的整块。
///
/// 与 [methodBody] 的分工 —— 这是本函数存在的全部理由：[methodBody] 把「怎么定
/// 起点」（按签名文本 `indexOf`）和「怎么定右边界」（花括号配对）焊死在一起，起点
/// 只能是语料里**第一处**签名文本。合并语料里同一签名出现多次时，第一处未必是要守
/// 的那处，而且锚错时守卫是**静默锚到别人身上**（窗口里没有被守的符号 ⇒ 要求型断言
/// 红、禁止型断言假绿），不是报错。
///
/// 实例（BUG-1426 之后的 reader 合并语料）：`'wheel', function(e)` 逐字相同的两处 ——
/// spread 独立文档自带那份在主壳 `reader_fushi_page.dart:566`，正文引擎那份在
/// `reader_fushi/webview.part.dart:1408`，而语料是「主壳在前、part 按路径排序在后」，
/// 第一处必然是 spread 那份。
///
/// **不做「取第 N 处匹配」**：序号是脆的 —— 语料拼接顺序、part 文件改名、再多一份同
/// 签名监听都会把序号挤歪，而挤歪后守卫照样绿着守错了对象。所以起点必须由调用方用
/// **语义判据**定（如 [bodyEngineWheelListenerStart] 按块内 `viewportScrollsNatively()`
/// 认正文那份），右边界才由本函数用结构配对定。
///
/// 右边界用配对而不是「下一个固定文本」（旧写法 `indexOf('}, {passive:')`）：监听器
/// 一旦漏写 `passive` 选项，文本右边界就一路吞到下一个监听器，窗口断言凭空变假。
///
/// [openSearchFrom] 用来把「返回值起点」和「找左花括号的起点」分开（[methodBody] 要
/// 先跳过参数表圆括号）；默认与 [start] 相同。
/// 起点越界 / 找不到左花括号 / 花括号不配对一律 `fail`，绝不返回空串。
String balancedBlockFrom(
  String src,
  int start, {
  SourceLexicon lexicon = SourceLexicon.dart,
  int? openSearchFrom,
  String what = '结构块',
}) {
  if (start < 0 || start > src.length) {
    fail('$what 的起点下标越界：$start（语料长度 ${src.length}）');
  }
  final String structural = lexicon == SourceLexicon.js
      ? maskJsCommentsAndStrings(src)
      : maskCommentsAndStrings(src);
  final int open = structural.indexOf('{', openSearchFrom ?? start);
  if (open < 0) {
    fail('$what：起点之后找不到左花括号');
  }
  final int close = _balancedBraceEnd(structural, open);
  if (close < 0) {
    fail('$what：花括号不配对');
  }
  return src.substring(start, close + 1);
}

/// 取 [src] 里 `… <name> = <表达式>;` 的**初始化表达式**原文（不含 `=` 与结尾 `;`）。
///
/// 字段、顶层常量、方法体里的局部变量都适用。用来把「这个量是怎么来的」这类契约从
/// **逐字拼写**抬上来：旧写法是
/// `src.contains('static const int _loopbackRingCapacityMs = 60000;')`，它同时钉死了
/// 修饰符顺序、空格、类型名和结尾分号 —— `dart format` 重排、加一个 `final`、把常量
/// 挪进别的类都会让守卫在**实现完全正确**时转红，而真正要守的「这个值等于 native 的
/// 环容量」一条都没守到。
///
/// 拿到表达式后直接断言它的**语义**：值是多少、有没有引用某个不该引用的常量、
/// 是不是某个构造器。
///
/// 只认**赋值**的 `=`：紧跟其后的 `=` 或 `>` 说明这其实是 `==` 比较或 switch 表达式
/// 的 `=>` 分支，一律跳过——否则 `if (a == name)` 会被当成声明。
///
/// 不需要再看 `=` **之前**那个字符：正则要求 `=` 只能隔着空白紧跟 [name]，
/// `name != x` / `name += 1` / `name >= 2` 里的 `=` 前面隔着 `!` `+` `>`，本来就匹配
/// 不上。（曾经写过一条 "前一个字符是复合运算符就跳过" 的判断，变异实测证明它
/// **永远不可达**，删掉了：不可达的判据只会让人误以为这里已经守住了。）
///
/// 找不到返回 null（由调用方决定怎么报）。
String? initializerExpression(String src, String name) {
  final String structural = maskCommentsAndStrings(src);
  final RegExp pattern = RegExp(
    r'(?<![A-Za-z0-9_$.])' + RegExp.escape(name) + r'\s*=',
  );
  for (final RegExpMatch match in pattern.allMatches(structural)) {
    final int eq = match.end - 1;
    if (eq + 1 < structural.length &&
        (structural[eq + 1] == '=' || structural[eq + 1] == '>')) {
      continue;
    }
    final int semi = _arrowBodyEnd(structural, eq + 1);
    if (semi < 0) return null;
    return src.substring(eq + 1, semi).trim();
  }
  return null;
}

/// 在 [body] 的**代码行**上查找 [needle]，注释里的同名文本不算数。
///
/// 裸 `body.contains('foo()')` 会被注释里的同名字面量喂成假绿——本仓一天抓到过 6 起
/// 这种守卫假绿。这里先做词法掩码（`//` 行注释、`/* */` 块注释，含跨行块注释里
/// 不以 `*` 开头的行），再逐行找；字符串字面量保留，`'https://…'` 不会被拦腰砍掉，
/// 而含引号行的**行尾**注释仍被正确剪除。
bool containsCodeLine(String body, String needle) {
  for (final String line in maskComments(body).split('\n')) {
    if (line.contains(needle)) return true;
  }
  return false;
}

/// 构造「以独立标识符身份出现的 [name] 调用/构造」的正则。
///
/// 源码守卫里最常见的判据是裸字面量 `contains('Image(')`。这个写法**两个方向都错**：
/// - **漏真阳**：真实写法多半带命名构造器（`Image.file(` / `Image.memory(` /
///   `Image.network(` / `Image.asset(`），`Image` 后面是点不是括号，子串匹配不到——
///   守卫对它声称要防的回归形态零覆盖。
/// - **报假阳**：`PortraitCoverImage(` / `LandscapeCoverImage(` 这类**以 Image 结尾**
///   的更长标识符本身就含子串 `Image(`，于是正确写法反被判红。本仓已因此两次踩坑
///   （BUG-1272/1299 守卫、合集 hero 守卫）。
///
/// 这里用负向后顾定前边界（Dart 标识符合法字符全含），并可选吃掉命名构造器和泛型
/// 实参，一次把两个方向都堵上：
/// - `Image(` 命中、`Image.file(` 命中、`Image<T>(` 命中
/// - `PortraitCoverImage(` 不命中、`resolveMediaCoverImage(` 不命中
///
/// [allowNamedConstructor] 置 false 时只匹配裸调用，用于「命名构造器是合法写法、
/// 只禁裸构造」的场景。
RegExp identifierCall(String name, {bool allowNamedConstructor = true}) {
  return RegExp(
    r'(?<![A-Za-z0-9_$])' +
        RegExp.escape(name) +
        (allowNamedConstructor ? r'(?:\s*\.\s*[A-Za-z_][A-Za-z0-9_]*)?' : '') +
        r'(?:\s*<[^>]*>)?\s*\(',
  );
}

/// [source] 的**代码**里是否出现以独立标识符身份出现的 [name]（不要求它是个调用）。
///
/// 禁止型断言（"这个被废弃的常量/字段不许回来"）的标准判据。裸
/// `src.contains('_galAudioBackMs')` 两个方向都错：
/// - **假红**：一句解释性注释里提到这个名字（"历史：这里曾有 _galAudioBackMs"）就判红，
///   而守卫因此永久红——比漏掉更糟，因为下一个人只会把断言删掉；
/// - **假阳**：`_galAudioBackMsLegacy` 这种更长的标识符含有该子串，正确写法反被判红。
///
/// 与 [containsIdentifierCall] 的分工：那个要求后面跟 `(`（是次调用），这个只问
/// "这个名字作为标识符出现过没有"，字段引用、常量、类型名都算。
bool containsIdentifier(String source, String name) {
  return RegExp(
    r'(?<![A-Za-z0-9_$])' + RegExp.escape(name) + r'(?![A-Za-z0-9_$])',
  ).hasMatch(maskComments(source));
}

/// [identifierCall] 的 `contains` 形态：[source] 的**代码**里是否出现以独立标识符
/// 身份调用的 [name]。守卫断言一律用它替代裸 `contains('Name(')`。
///
/// 与 [containsCodeLine] 同一纪律：先掩码注释，注释里写着 `Image.file(` 不算数。
bool containsIdentifierCall(
  String source,
  String name, {
  bool allowNamedConstructor = true,
}) {
  return identifierCall(
    name,
    allowNamedConstructor: allowNamedConstructor,
  ).hasMatch(maskComments(source));
}

/// 一次调用 `Name(...)` 的结构切片。
class EnclosingCall {
  const EnclosingCall({
    required this.name,
    required this.text,
    required this.start,
    required this.end,
  });

  /// 被调标识符，含命名构造器（`SettingsCustomItem` / `EdgeInsets.symmetric`）。
  /// 匿名调用（`(fn)(x)`）取不到名字时是空串。
  final String name;

  /// `Name(...)` 的完整原文切片（含结尾右括号）。
  final String text;

  /// [text] 在原串中的起止下标（[end] 为右括号后一位）。
  final int start;
  final int end;
}

/// 取 [src] 中下标 [index] 所在的**最内层调用**。
///
/// 用来替掉两类塌陷窗口：
/// - `src.substring(anchor, anchor + 520)` 这种**定长字符窗口**——被守的那一项一旦
///   多写两行属性，`group:` 就漂出窗口、守卫凭空变假；反过来项变短又会把**下一项**
///   的属性读进来，断言指向错误对象。
/// - `'SettingsCustomItem(\n            id: ...'` 这种把**缩进与换行写进锚点**的
///   字面量——`dart format` 重排或多包一层就红，而守的根本不是格式。
///
/// 换成本函数后窗口由括号配对给出：断言的是「这个 id 落在哪个构造器里 / 这个构造器
/// 体内有什么」，与长度、缩进、属性顺序全部无关。
///
/// 配对跑在掩码串上，注释与字符串里的括号不参与。方括号 / 花括号忽略不计——它们在
/// 实参内部总是配平的，跳过后拿到的就是最近一层**调用**括号。
EnclosingCall enclosingCall(String src, int index) {
  final String structural = maskCommentsAndStrings(src);
  if (index < 0 || index >= structural.length) {
    fail('enclosingCall 的下标越界：$index');
  }
  int depth = 0;
  int open = -1;
  for (int i = index - 1; i >= 0; i--) {
    final String c = structural[i];
    if (c == ')') depth++;
    if (c == '(') {
      if (depth == 0) {
        open = i;
        break;
      }
      depth--;
    }
  }
  if (open < 0) {
    fail('下标 $index 不在任何调用的实参里（找不到未配对的左括号）');
  }
  // 名字：跳过空白 →（可选）泛型实参 → 标识符 / 点链。
  int nameEnd = open;
  while (nameEnd > 0 && structural[nameEnd - 1].trim().isEmpty) {
    nameEnd--;
  }
  if (nameEnd > 0 && structural[nameEnd - 1] == '>') {
    int generic = 0;
    while (nameEnd > 0) {
      final String c = structural[nameEnd - 1];
      if (c == '>') generic++;
      if (c == '<') {
        generic--;
        if (generic == 0) {
          nameEnd--;
          break;
        }
      }
      nameEnd--;
    }
    while (nameEnd > 0 && structural[nameEnd - 1].trim().isEmpty) {
      nameEnd--;
    }
  }
  int nameStart = nameEnd;
  while (nameStart > 0 &&
      (sourceIdentifierChar.hasMatch(structural[nameStart - 1]) ||
          structural[nameStart - 1] == '.')) {
    nameStart--;
  }
  int close = -1;
  int forward = 0;
  for (int i = open; i < structural.length; i++) {
    if (structural[i] == '(') forward++;
    if (structural[i] == ')') {
      forward--;
      if (forward == 0) {
        close = i;
        break;
      }
    }
  }
  if (close < 0) {
    fail('下标 $index 所在调用的括号不配对');
  }
  final String name = nameStart < nameEnd
      ? src.substring(nameStart, nameEnd)
      : '';
  final int start = nameStart < nameEnd ? nameStart : open;
  return EnclosingCall(
    name: name,
    text: src.substring(start, close + 1),
    start: start,
    end: close + 1,
  );
}

/// [enclosingCall] 的定位版：先在**代码**里找 [anchor]（注释/字符串内容里的同名
/// 文本不算数），再取它所在的调用。
///
/// [anchor] 找不到直接 `fail`，不会像 `indexOf` 返回 -1 那样把 `substring` 变成
/// RangeError 或把窗口静默锚到文件头。
EnclosingCall enclosingCallOf(String src, String anchor, {int searchFrom = 0}) {
  final int index = maskComments(src).indexOf(anchor, searchFrom);
  if (index < 0) {
    fail('源码中找不到锚点（注释内的同名文本不算）：$anchor');
  }
  return enclosingCall(src, index);
}

/// 取 [src] 里所有以**实参身份**出现的命名参数 `label:` 的实参表达式原文。
///
/// 用于把「间距必须来自设计令牌」这类契约从**逐条字面量拼写**抬上来。旧写法要
/// `contains('insetPadding: EdgeInsets.symmetric(')` 加 `contains('horizontal:
/// tokens.spacing.card')` 三条各自扫全文件（三条命中的还可能是三个互不相干的位置），
/// 外加一串 `isNot(contains('const EdgeInsets.symmetric(horizontal: 16, vertical:
/// 16)'))` —— 后者只堵住**一种**拼写，把 16 改成 20 就静默放行。
///
/// 拿到实参表达式后直接断言「里面没有数字字面量」「引用了 tokens.spacing.」，与
/// 换行、参数顺序、用哪个 `EdgeInsets` 构造器全部无关。
///
/// 只认实参位置（前一个非空白字符是 `(` / `,` / `{`），因此
/// `cond ? insetPadding : other` 这类表达式里的同名标识符不会被误当命名参数；
/// map 字面量的 `'insetPadding':` 因为键是字符串、已被掩码，同样不会命中。
List<String> namedArgumentValues(String src, String label) {
  final String structural = maskCommentsAndStrings(src);
  final List<String> values = <String>[];
  final RegExp pattern = RegExp(
    r'(?<![A-Za-z0-9_$])' + RegExp.escape(label) + r'\s*:',
  );
  for (final RegExpMatch match in pattern.allMatches(structural)) {
    int before = match.start;
    while (before > 0 && structural[before - 1].trim().isEmpty) {
      before--;
    }
    if (before == 0) continue;
    final String prev = structural[before - 1];
    if (prev != '(' && prev != ',' && prev != '{') continue;
    int i = match.end;
    while (i < structural.length && structural[i].trim().isEmpty) {
      i++;
    }
    final int valueStart = i;
    int depth = 0;
    while (i < structural.length) {
      final String c = structural[i];
      if (c == '(' || c == '[' || c == '{') depth++;
      if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      }
      if (c == ',' && depth == 0) break;
      i++;
    }
    values.add(src.substring(valueStart, i));
  }
  return values;
}

/// 截出 `switch` 里某个 `case` 标签到**下一个 case / default / switch 结束**之间
/// 的分支体。
///
/// 用于「某分支必须做某事」的守卫：右边界由下一个同级标签给出，而不是数字窗口。
/// [searchFrom] 用来把搜索限制在目标 switch 之后（例如先定位到方法签名）。
///
/// [searchFrom] 越界（典型是锚点 `indexOf` 返回 -1）、找不到 [caseLabel] 都直接 `fail`；找不到后继标签时退到 [src] 末尾（switch 是最后
/// 一个分支的情形），不会像 `indexOf` 返回 -1 那样让 `substring` 抛 RangeError。
///
/// 标签定位跑在掩码串上：注释里写着同样的 case 标签不会把窗口锚歪。
String switchCaseBody(
  String src,
  String caseLabel, {
  int searchFrom = 0,
  List<String> nextLabels = const <String>[],
}) {
  if (searchFrom < 0 || searchFrom > src.length) {
    // 调用方多半拿 `indexOf(锚点)` 当起点：锚点改名后是 -1，直接交给
    // `String.indexOf` 会抛 RangeError，看不出是哪个锚点丢了。
    fail(
      '找 case 标签 $caseLabel 的起点越界：$searchFrom'
      '（语料长度 ${src.length}；起点锚点多半已改名或删掉）',
    );
  }
  final String searchable = maskComments(src);
  final int start = searchable.indexOf(caseLabel, searchFrom);
  if (start < 0) {
    fail('源码中找不到 case 标签：$caseLabel');
  }
  int end = src.length;
  for (final String label in nextLabels) {
    final int idx = searchable.indexOf(label, start + caseLabel.length);
    if (idx >= 0 && idx < end) end = idx;
  }
  return src.substring(start, end);
}

/// 在合并语料里定位**正文引擎那份** `wheel` 监听的起始下标。
///
/// BUG-1426 之后语料里有**两份** wheel 监听：spread 独立文档自带的那份
/// （`buildSpreadPageHtml`，直送 `onWheelPaginate`，没有连续/分页轴向门控）在
/// 主壳里、位置更靠前；正文引擎那份在 `reader_fushi/webview.part.dart`。
/// 裸 `indexOf("addEventListener('wheel'")` 会锚到前者，让所有钉正文轴向门控的
/// 守卫在「实现完全正确」时转红（本函数就是被这条实测打出来的）。
///
/// 判据用**块内是否问 mode 的策略方法 `viewportScrollsNatively()`**：按 mode 分流是正文
/// 那份独有的语义，比「取第几个」稳——将来再多一份独立文档的 wheel 监听也不会把锚点挤歪。
/// 找不到返回 -1，由调用方断言。
int bodyEngineWheelListenerStart(String source) {
  const String needle = "addEventListener('wheel'";
  int idx = source.indexOf(needle);
  while (idx >= 0) {
    final int end = source.indexOf('}, {passive:', idx);
    if (end > idx &&
        source.substring(idx, end).contains('viewportScrollsNatively()')) {
      return idx;
    }
    idx = source.indexOf(needle, idx + needle.length);
  }
  return -1;
}

/// [src] 中下标 [index] 所在的**所有外层 `if` 门的条件**，由内向外排列。
///
/// 用于「这个调用必须落在某个门内」与「这个调用不许挂在任何门下」的守卫。旧写法是
/// 「往上找最近一行以 `if (` 开头的行」——两个方向都错：中间插一句
/// `if (!session.isCurrent) return;` 这种单行早退，守卫就把它当成门（假红）；反过来
/// 调用点挪出门外、上方恰好有一行无关的 `if (` 也能喂绿。
///
/// 这里按结构判「门的语句体是否包住 [index]」，两种门都认：
/// - 带花括号的 `if (cond) {` / `} else if (cond) {`：按花括号配对往外走；
/// - 不带花括号的 `if (cond) stmt;`：语句体从 `)` 之后到深度 0 的 `;`（或结束这条
///   语句的配对 `}`），包住 [index] 就算门。
///
/// 调用点之前已经结束的单行早退（`if (!x) return;`）语句体不包住 [index]，不算门；
/// 闭包体、`else` 块也不算门（`else` 块的门是它那条 `if` 的否定，调用方要的是正向门，
/// 取不到就该红）。
///
/// 配对跑在掩码串上（注释与字符串里的括号不参与），返回的条件原文取自 [src]。
List<String> enclosingIfConditions(String src, int index) {
  final String structural = maskCommentsAndStrings(src);
  // (门的起点下标, 条件原文)；最后按起点由大到小排，即由内向外。
  final List<(int, String)> gates = <(int, String)>[];

  // 带花括号的门。
  int depth = 0;
  for (int i = index - 1; i >= 0; i--) {
    final String c = structural[i];
    if (c == '}') {
      depth++;
      continue;
    }
    if (c != '{') continue;
    if (depth > 0) {
      depth--;
      continue;
    }
    // 未配对的 `{`：一个外层块的起点。看它的头是不是 `if (...)`。
    int close = i - 1;
    while (close >= 0 && structural[close].trim().isEmpty) {
      close--;
    }
    if (close < 0 || structural[close] != ')') continue;
    final int open = _matchingOpenParen(structural, close);
    if (open < 0 || !_isIfKeywordBefore(structural, open)) continue;
    gates.add((open, src.substring(open + 1, close)));
  }

  // 不带花括号的门：`if (cond)` 后面紧跟的不是 `{`，语句体包住 [index]。
  final RegExp ifHead = RegExp(r'(?<![A-Za-z0-9_$])if\s*\(');
  for (final RegExpMatch m in ifHead.allMatches(structural)) {
    final int open = m.end - 1;
    if (open >= index) break;
    final int close = _matchingCloseParen(structural, open);
    if (close < 0 || close >= index) continue;
    int bodyStart = close + 1;
    while (bodyStart < structural.length &&
        structural[bodyStart].trim().isEmpty) {
      bodyStart++;
    }
    if (bodyStart >= structural.length || structural[bodyStart] == '{') {
      continue;
    }
    if (index < _braceLessStatementEnd(structural, bodyStart)) {
      gates.add((open, src.substring(open + 1, close)));
    }
  }

  gates.sort(((int, String) a, (int, String) b) => b.$1.compareTo(a.$1));
  return <String>[for (final (int, String) gate in gates) gate.$2];
}

/// [structural] 中下标 [close] 处 `)` 配对的 `(` 下标；配不上返回 -1。
int _matchingOpenParen(String structural, int close) {
  int parens = 0;
  for (int j = close; j >= 0; j--) {
    if (structural[j] == ')') parens++;
    if (structural[j] == '(') {
      parens--;
      if (parens == 0) return j;
    }
  }
  return -1;
}

/// [structural] 中下标 [open] 处 `(` 配对的 `)` 下标；配不上返回 -1。
int _matchingCloseParen(String structural, int open) {
  int parens = 0;
  for (int j = open; j < structural.length; j++) {
    if (structural[j] == '(') parens++;
    if (structural[j] == ')') {
      parens--;
      if (parens == 0) return j;
    }
  }
  return -1;
}

/// 下标 [open] 处的 `(` 前面紧挨着（隔空白）的是不是关键字 `if`。
bool _isIfKeywordBefore(String structural, int open) {
  int keywordEnd = open;
  while (keywordEnd > 0 && structural[keywordEnd - 1].trim().isEmpty) {
    keywordEnd--;
  }
  return keywordEnd >= 2 &&
      structural.substring(keywordEnd - 2, keywordEnd) == 'if' &&
      (keywordEnd == 2 ||
          !sourceIdentifierChar.hasMatch(structural[keywordEnd - 3]));
}

/// 从 [start] 起的一条（不带花括号的 if 的）语句体的结束下标（不含）。
///
/// 深度 0 的 `;` 结束语句；语句体本身是 `for (...) { }` 这类块语句时，回到深度 0 的
/// `}` 之后若接着的是新语句（标识符但不是 `else`、`}` 或文件尾）就在此结束。闭包体、
/// 集合字面量里的 `;` / `}` 都在更深的层里，不会提前截断。
int _braceLessStatementEnd(String structural, int start) {
  int depth = 0;
  for (int i = start; i < structural.length; i++) {
    final String c = structural[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
      continue;
    }
    if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return i; // 外层块在这里结束，语句也到头了。
      depth--;
      if (c == '}' && depth == 0) {
        int next = i + 1;
        while (next < structural.length && structural[next].trim().isEmpty) {
          next++;
        }
        if (next >= structural.length || structural[next] == '}') {
          return i + 1;
        }
        if (sourceIdentifierChar.hasMatch(structural[next]) &&
            !structural.startsWith(RegExp(r'else(?![A-Za-z0-9_$])'), next)) {
          return i + 1;
        }
      }
      continue;
    }
    if (c == ';' && depth == 0) return i + 1;
  }
  return structural.length;
}
