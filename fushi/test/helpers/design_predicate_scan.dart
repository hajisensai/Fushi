// tests-for-changes: fushi/lib/**
import 'dart:io';

import 'source_corpus.dart';
import 'source_guard.dart';

// 「外观判据」类棘轮共用的扫描件（`test/widgets/glass/` 下的皮肤分支外泄棘轮与
// 平台分派棘轮）。两条棘轮都要回答同一类问题——「某个判据在哪些地方被读了、
// 它选中了什么」——而字面匹配答不全：
//
// - 判据不止字面上那几个名字：任何人都能在别处包一层
//   `bool get isApple => hostPlatform.isIOS;` 再拿 `isApple` 去分支。所以判据集
//   不是手写名单，而是从种子出发、沿「声明的体里读了判据」求出的传递闭包
//   （[derivedPredicateNames]）。
// - 「判据选中了什么」是语法关系，不是「离得近」：`if (判据) { 好几条语句 }`、
//   `switch`、`case 判据:` 的体都归它管；反过来 `Foo(size: 判据 ? 15 : 21,
//   child: Bar())` 里 `Bar` 并没有被判据选中。所以按语法结构求判据管辖的区间
//   （[governedRegions]），不按字符数窗口猜。

/// `lib/` 下全部手写 Dart 源码（跳过 `.g.dart`）：路径（`lib/` 开头、正斜杠）→
/// 原文。
Map<String, String> readLibSources({String root = 'lib'}) => <String, String>{
  for (final SourceFile f in dartSourcesUnder(root)) f.path: f.text,
};

/// 按需遮蔽并缓存：整库逐文件做词法遮蔽很贵，绝大多数文件一个判据都不提。
class MaskedSources {
  MaskedSources(this.raw);

  /// 路径 → 原文。
  final Map<String, String> raw;
  final Map<String, String> _code = <String, String>{};

  /// [path] 遮掉注释与字符串内容后的代码（与原文等长）。
  ///
  /// 原文就是共享语料里那份（[readLibSources] 读出来的）时直接用语料缓存的掩码，同一进程里
  /// 别的守卫已经掩过的文件不再重掩。
  String code(String path) => _code.putIfAbsent(path, () {
    final String source = raw[path]!;
    final SourceFile? shared = listedSourceFile(path);
    return shared != null && identical(shared.text, source)
        ? shared.maskedCode
        : maskCommentsAndStrings(source);
  });
}

/// [offset] 在 [text] 里的行号（1 起）。
int lineOf(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset)).length + 1;

final RegExp _identifierChar = RegExp(r'[A-Za-z0-9_$]');

bool _isOpen(String c) => c == '(' || c == '[' || c == '{';

bool _isClose(String c) => c == ')' || c == ']' || c == '}';

int _skipSpace(String code, int from) {
  int i = from;
  while (i < code.length && code[i].trim().isEmpty) {
    i++;
  }
  return i;
}

bool _wordAt(String code, int at, String word) {
  if (at < 0 || at + word.length > code.length) return false;
  if (!code.startsWith(word, at)) return false;
  if (at > 0 && _identifierChar.hasMatch(code[at - 1])) return false;
  final int after = at + word.length;
  return after >= code.length || !_identifierChar.hasMatch(code[after]);
}

/// 紧贴在 [before] 之前（中间只隔空白）的标识符；不是标识符返回空串。
String _wordBefore(String code, int before) {
  int end = before;
  while (end > 0 && code[end - 1].trim().isEmpty) {
    end--;
  }
  int start = end;
  while (start > 0 && _identifierChar.hasMatch(code[start - 1])) {
    start--;
  }
  return code.substring(start, end);
}

/// 与 [close] 处右括号配对的左括号下标；配不上返回 -1。
int _matchingOpen(String code, int close) {
  int depth = 0;
  for (int i = close; i >= 0; i--) {
    if (_isClose(code[i])) {
      depth++;
    } else if (_isOpen(code[i])) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 与 [open] 处左括号配对的右括号下标；配不上返回 -1。
int _matchingClose(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    if (_isOpen(code[i])) {
      depth++;
    } else if (_isClose(code[i])) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 从 [from] 起的表达式到哪里为止：同层的 `,` / `;`，或所在括号的右括号。
int _expressionEnd(String code, int from) {
  int depth = 0;
  for (int i = from; i < code.length; i++) {
    final String c = code[i];
    if (_isOpen(c)) {
      depth++;
    } else if (_isClose(c)) {
      if (depth == 0) return i;
      depth--;
    } else if (depth == 0 && (c == ',' || c == ';')) {
      return i;
    }
  }
  return code.length;
}

/// `if (…)` 的右括号之后（[from]）那一支到哪里为止，连同后面的 `else` 链。
/// 支可以是块（里面多少条语句都算）、单条语句，或集合字面量里的元素。
int _branchEnd(String code, int from) {
  int i = _skipSpace(code, from);
  int end;
  if (i < code.length && code[i] == '{') {
    final int close = _matchingClose(code, i);
    if (close < 0) return code.length;
    end = close + 1;
  } else {
    end = _expressionEnd(code, i);
    if (end < code.length && code[end] == ';') end++;
  }
  i = _skipSpace(code, end);
  if (!_wordAt(code, i, 'else')) return end;
  i = _skipSpace(code, i + 'else'.length);
  if (_wordAt(code, i, 'if')) {
    final int open = _skipSpace(code, i + 'if'.length);
    if (open >= code.length || code[open] != '(') return end;
    final int close = _matchingClose(code, open);
    return close < 0 ? code.length : _branchEnd(code, close + 1);
  }
  return _branchEnd(code, i);
}

/// `case X:` 的冒号之后（[from]）的体：到同层的下一个 `case` / `default`，或
/// switch 的右花括号。
int _caseBodyEnd(String code, int from) {
  int depth = 0;
  for (int i = from; i < code.length; i++) {
    final String c = code[i];
    if (_isOpen(c)) {
      depth++;
    } else if (_isClose(c)) {
      if (depth == 0) return i;
      depth--;
    } else if (depth == 0 &&
        (_wordAt(code, i, 'case') || _wordAt(code, i, 'default'))) {
      return i;
    }
  }
  return code.length;
}

/// [tokenStart] 处的记号是不是写在 `case` 标签里（`case A:`、`case A || B:`、
/// 一串连着的 `case A: case B:`）。
bool _inCaseLabel(String code, int tokenStart) {
  int i = tokenStart - 1;
  while (i >= 0 && !';{}:?,('.contains(code[i])) {
    i--;
  }
  return _wordAt(code, _skipSpace(code, i + 1), 'case');
}

/// [tokenStart]–[tokenEnd] 处的判据记号**管辖**的代码区间 `[start, end)`：判据
/// 的真假决定这些区间里的代码走不走到。
///
/// - `判据 ? a : b`（判据可以是更大的条件式的一部分）→ `a : b`；
/// - `if (判据) … else …`（语句或集合字面量里的 collection-if）→ 两支，块里有
///   多少条语句都算，`else if` 链一直跟到底；
/// - `switch (判据) { … }` → 整个 switch 体；
/// - `case 判据:` → 到下一个 `case` / `default`；`判据 => e`（switch 表达式的
///   分支）→ `e`。
///
/// 不算管辖：判据只是被存进变量（`final bool ios = 判据;`，调用方另按别名处理）、
/// 或者只是当实参传给某个调用（`Foo(dense: 判据, child: Bar())`——那是给 `Foo`
/// 调参数，`Bar` 没有被判据选中）。
List<({int start, int end})> governedRegions(
  String code,
  int tokenStart,
  int tokenEnd,
) {
  final bool caseLabel = _inCaseLabel(code, tokenStart);
  int depth = 0;
  int i = tokenEnd;
  while (i < code.length) {
    final String c = code[i];
    if (_isOpen(c)) {
      // 条件式自己这一层不会出现 `{`（闭包体 / 集合字面量都在某个调用的括号
      // 里）：遇到就是函数体或语句块——记号是个声明（`bool f(…) {`），不是条件。
      if (c == '{' && depth == 0) return const <({int start, int end})>[];
      depth++;
    } else if (_isClose(c)) {
      if (depth > 0) {
        depth--;
      } else {
        // 走出判据所在的括号。
        if (c != ')') return const <({int start, int end})>[];
        final int open = _matchingOpen(code, i);
        if (open < 0) return const <({int start, int end})>[];
        final String head = _wordBefore(code, open);
        if (head == 'if' || head == 'while') {
          return <({int start, int end})>[
            (start: i + 1, end: _branchEnd(code, i + 1)),
          ];
        }
        if (head == 'switch') {
          final int body = _skipSpace(code, i + 1);
          if (body >= code.length || code[body] != '{') {
            return const <({int start, int end})>[];
          }
          final int close = _matchingClose(code, body);
          return <({int start, int end})>[
            (start: body, end: close < 0 ? code.length : close + 1),
          ];
        }
        // 调用的实参表：判据是实参，不管辖别的实参。
        if (head.isNotEmpty) return const <({int start, int end})>[];
        // 分组括号 `(a || 判据) ? …`：条件式还没完，接着往外看。
      }
    } else if (depth == 0) {
      final String next = i + 1 < code.length ? code[i + 1] : '';
      if (c == '?') {
        if (next == '?' || next == '.') {
          i += 2;
          continue;
        }
        return <({int start, int end})>[
          (start: i + 1, end: _expressionEnd(code, i + 1)),
        ];
      }
      if (c == '=' && next == '>') {
        return <({int start, int end})>[
          (start: i + 2, end: _expressionEnd(code, i + 2)),
        ];
      }
      if (c == ':') {
        if (!caseLabel) return const <({int start, int end})>[];
        return <({int start, int end})>[
          (start: i + 1, end: _caseBodyEnd(code, i + 1)),
        ];
      }
      if (c == ',' || c == ';') return const <({int start, int end})>[];
    }
    i++;
  }
  return const <({int start, int end})>[];
}

/// [uses] 里落在某个 [triggers] 记号管辖区间内的那些，各配上选中它的第一个
/// 记号（都是 [code] 里的偏移）。
List<({int use, int trigger})> usesGovernedBy(
  String code, {
  required Iterable<({int start, int end})> triggers,
  required Iterable<int> uses,
}) {
  final List<({int trigger, int start, int end})> regions =
      <({int trigger, int start, int end})>[
        for (final ({int start, int end}) trigger in triggers)
          for (final ({int start, int end}) region in governedRegions(
            code,
            trigger.start,
            trigger.end,
          ))
            (trigger: trigger.start, start: region.start, end: region.end),
      ];
  final List<({int use, int trigger})> selected = <({int use, int trigger})>[];
  for (final int use in uses) {
    for (final ({int trigger, int start, int end}) region in regions) {
      if (use >= region.start && use < region.end) {
        selected.add((use: use, trigger: region.trigger));
        break;
      }
    }
  }
  return selected;
}

/// 声明名之后（[from]）的体 / 初始化式：`(…) => e;`、`(…) { … }`、`=> e;`、
/// `{ … }`、`= e;`。不是这几种形态返回 null。
String? declarationBody(String code, int from) {
  int i = _skipSpace(code, from);
  if (i < code.length && code[i] == '<') {
    // 泛型参数表：尖括号不参与括号配平，单独跳。
    int depth = 0;
    for (; i < code.length; i++) {
      if (code[i] == '<') depth++;
      if (code[i] == '>') {
        depth--;
        if (depth == 0) {
          i++;
          break;
        }
      }
    }
    i = _skipSpace(code, i);
  }
  if (i < code.length && code[i] == '(') {
    final int close = _matchingClose(code, i);
    if (close < 0) return null;
    i = _skipSpace(code, close + 1);
    for (final String modifier in const <String>['async', 'sync']) {
      if (_wordAt(code, i, modifier)) {
        i = _skipSpace(code, i + modifier.length);
        if (i < code.length && code[i] == '*') i = _skipSpace(code, i + 1);
      }
    }
  }
  if (i >= code.length) return null;
  if (code[i] == '{') {
    final int close = _matchingClose(code, i);
    return close < 0 ? null : code.substring(i, close + 1);
  }
  if (code[i] != '=') return null;
  // `=> e;` 与 `= e;`：读到同层的分号。
  int depth = 0;
  for (int j = i; j < code.length; j++) {
    final String c = code[j];
    if (_isOpen(c)) {
      depth++;
    } else if (_isClose(c)) {
      if (depth == 0) return code.substring(i, j);
      depth--;
    } else if (depth == 0 && c == ';') {
      return code.substring(i, j);
    }
  }
  return code.substring(i);
}

/// [open] 处花括号开的 extension 体里，匹配 [member] 的成员声明。
Iterable<RegExpMatch> _extensionMembers(String code, RegExp member, int open) {
  final int close = _matchingClose(code, open);
  if (close < 0) return const <RegExpMatch>[];
  return member.allMatches(code.substring(0, close), open + 1);
}

final RegExp _extensionHeader = RegExp(
  r'^extension\b[^{;]*\{',
  multiLine: true,
);

/// 从 [seed]（正则源码）出发，求「声明的体里读了判据」的传递闭包，返回这些
/// **公开**顶层函数 / getter / 变量与 extension 成员的名字。
///
/// 只认返回类型在 [returnTypes] 里的声明（转手判据的就是 `bool` 这类值；返回
/// `Widget` 的顶层函数是组件，不是判据），只认公开名（私有名出不了本库，转手
/// 一次后仍在原文件里被数到）。成员只认 extension 里的（`context.usesX` 这种
/// 写法和顶层函数一样是全库可见的 API）；普通类的成员名会和无关的同名成员
/// 撞车，不认。
Set<String> derivedPredicateNames(
  MaskedSources sources, {
  required String seed,
  required List<String> returnTypes,
}) {
  final String types = returnTypes.join('|');
  final RegExp declaration = RegExp(
    '^(?:(?:final|const|late)\\s+)*(?:$types)\\??\\s+'
    '(?:get\\s+)?([A-Za-z]\\w*)',
    multiLine: true,
  );
  final RegExp member = RegExp(
    '^[ \\t]+(?:static\\s+)?(?:$types)\\??\\s+(?:get\\s+)?([A-Za-z]\\w*)',
    multiLine: true,
  );
  final Set<String> names = <String>{};
  while (true) {
    final RegExp predicate = RegExp(
      names.isEmpty ? seed : '$seed|\\b(?:${names.join('|')})\\b',
    );
    final int before = names.length;
    for (final MapEntry<String, String> entry in sources.raw.entries) {
      // 快路径：不读判据、或没有这类顶层声明的文件不做词法遮蔽。
      if (!predicate.hasMatch(entry.value)) continue;
      final bool topLevel = declaration.hasMatch(entry.value);
      final bool extension = _extensionHeader.hasMatch(entry.value);
      if (!topLevel && !extension) continue;
      final String code = sources.code(entry.key);
      final List<RegExpMatch> declarations = <RegExpMatch>[
        ...declaration.allMatches(code),
        for (final RegExpMatch header in _extensionHeader.allMatches(code))
          ..._extensionMembers(code, member, header.end - 1),
      ];
      for (final RegExpMatch match in declarations) {
        final String name = match.group(1)!;
        if (names.contains(name)) continue;
        final String? body = declarationBody(code, match.end);
        if (body != null && predicate.hasMatch(body)) names.add(name);
      }
    }
    if (names.length == before) return names;
  }
}
