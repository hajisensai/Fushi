/// 声明头里的声明名（`process_local_id_guard_test` 与 `storage_derivation_scan` 共用的
/// **同一个**实现，登记键的「所在声明」都从这里取）。
///
/// 按结构认，不用一条正则去猜：从左往右跳过返回类型（含任意层嵌套的泛型尖括号、
/// `Function(...)` 函数类型、record 类型 `(int, int)?` / `({int x})`）与注解，找到
/// 第一个在尖括号外的收口——形参表的 `(`、
/// `=>`、`=`（不是 `==`）或 `{`——取紧挨着它前面的那个标识符；标识符后面跟着本声明
/// 自己的类型形参 `<…>`（泛型方法）时先跳过它，getter / 方法体前的 `async` / `sync*`
/// 修饰也跳过。`Foo.named(` 取 `Foo.named`，`operator ==(` 取 `operator==`。
///
/// 尖括号外的 `(` 只有紧跟在一个不是修饰词的标识符（可带类型实参）后面才是形参表；
/// 前面什么都没有、或只是 [_modifiers] 里的修饰词时，它是 record 类型的开头，整段跳过。
/// 修饰词本身永远不当名字。
///
/// 取不到（没有收口、收口前不是标识符）时返回 null，由调用方决定怎么记。
String? declaredNameIn(String header) {
  // 运算符声明先认：`<`、`>`、`==`、`[]=` 这些记号会被下面按尖括号 / `=` 的扫描误读。
  final RegExpMatch? op = _operatorDeclaration.firstMatch(header);
  if (op != null) return 'operator${op.group(1)}';
  final int? end = _terminatorIndex(header);
  if (end == null) return null;
  return _nameBefore(header, end);
}

final RegExp _operatorDeclaration = RegExp(
  r'(?:^|[\s>?)])operator\s*([^\s\w(]+)\s*\(',
);

/// 声明头里出现在名字前面的修饰词：它们后面的 `(` 是 record 类型，不是形参表，
/// 它们自己也不是名字。
const Set<String> _modifiers = <String>{
  'static',
  'final',
  'late',
  'const',
  'external',
  'covariant',
  'abstract',
  'var',
};

/// 第一个在尖括号外、不属于函数类型 / record 类型 / 注解的收口位置。
int? _terminatorIndex(String s) {
  int angle = 0;
  int i = 0;
  while (i < s.length) {
    final String c = s[i];
    if (c == '=' && i + 1 < s.length && s[i + 1] == '>') {
      if (angle == 0) return i;
      i += 2;
      continue;
    }
    if (c == '<') {
      angle++;
    } else if (c == '>') {
      if (angle > 0) angle--;
    } else if (angle == 0) {
      if (c == '@') {
        i = _skipAnnotation(s, i);
        continue;
      }
      if (c == '{') return i;
      if (c == '=') {
        final bool comparison =
            (i + 1 < s.length && s[i + 1] == '=') ||
            (i > 0 && '=!<>'.contains(s[i - 1]));
        if (!comparison) return i;
      }
      if (c == '(') {
        final int? start = _identifierStartBefore(s, _skipTypeArgsBack(s, i));
        final String? before = start == null ? null : _identifierAt(s, start);
        // `Function(...)` 函数类型、record 类型（前面没有标识符或只有修饰词）：都是
        // 类型的一部分，跳到配对的 `)` 接着找（可空的 `?` 不是收口，自然略过）。
        if (before == null ||
            before == 'Function' ||
            _modifiers.contains(before)) {
          final int? close = _matching(s, i, '(', ')');
          if (close == null) return null;
          i = close + 1;
          continue;
        }
        return i;
      }
    }
    i++;
  }
  return null;
}

/// `@名字(.名字)*` 连同紧跟的实参表 `(...)`：返回注解之后的位置。
int _skipAnnotation(String s, int at) {
  int i = at + 1;
  while (i < s.length && (_isIdentifierChar(s[i]) || s[i] == '.')) {
    i++;
  }
  int j = i;
  while (j < s.length && _isSpace(s[j])) {
    j++;
  }
  if (j < s.length && s[j] == '(') {
    final int? close = _matching(s, j, '(', ')');
    return close == null ? s.length : close + 1;
  }
  return i;
}

String? _nameBefore(String s, int end) {
  final int? found = _identifierStartBefore(s, _skipTypeArgsBack(s, end));
  if (found == null) return null;
  int start = found;
  String name = _identifierAt(s, start);
  // `get x async {`、`Stream<T> get x async* =>`：修饰不是名字。
  while (name == 'async' || name == 'sync') {
    final int? previous = _identifierStartBefore(s, start);
    if (previous == null) return null;
    start = previous;
    name = _identifierAt(s, start);
  }
  if (_modifiers.contains(name)) return null;
  // `Foo.named(`：命名构造器连同类名。
  int k = start - 1;
  while (k >= 0 && _isSpace(s[k])) {
    k--;
  }
  if (k >= 0 && s[k] == '.') {
    final int? owner = _identifierStartBefore(s, k);
    if (owner != null) name = '${_identifierAt(s, owner)}.$name';
  }
  return name;
}

/// [end] 之前（跳过空白与 `*`）若是 `>`，退到与它配对的 `<` 处；否则原样返回 [end]。
int _skipTypeArgsBack(String s, int end) {
  int k = end - 1;
  while (k >= 0 && _isSpace(s[k])) {
    k--;
  }
  if (k < 0 || s[k] != '>') return end;
  int depth = 0;
  for (int i = k; i >= 0; i--) {
    if (s[i] == '>' && !(i > 0 && s[i - 1] == '=')) {
      depth++;
    } else if (s[i] == '<') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return end;
}

/// [end] 之前（跳过空白与 `*`）那个标识符的起点；前面不是标识符时返回 null。
int? _identifierStartBefore(String s, int end) {
  int k = end - 1;
  while (k >= 0 && (_isSpace(s[k]) || s[k] == '*')) {
    k--;
  }
  if (k < 0 || !_isIdentifierChar(s[k])) return null;
  while (k >= 0 && _isIdentifierChar(s[k])) {
    k--;
  }
  final int start = k + 1;
  if (RegExp(r'[0-9]').hasMatch(s[start])) return null;
  return start;
}

String _identifierAt(String s, int start) {
  int i = start;
  while (i < s.length && _isIdentifierChar(s[i])) {
    i++;
  }
  return s.substring(start, i);
}

int? _matching(String s, int open, String o, String c) {
  int depth = 0;
  for (int i = open; i < s.length; i++) {
    if (s[i] == o) {
      depth++;
    } else if (s[i] == c) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return null;
}

bool _isIdentifierChar(String c) => RegExp(r'[\w$]').hasMatch(c);

bool _isSpace(String c) => c == ' ' || c == '\t' || c == '\n' || c == '\r';
