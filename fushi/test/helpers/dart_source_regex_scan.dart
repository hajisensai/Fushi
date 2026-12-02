/// 「拿正则从 Dart 源码原文里抠值」扫描（`regex_declaration_body_guard_test.dart` 的判据）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时变异 / 盘点脚本共用同一份判据。
///
/// 判据认**用途**，不认 pattern 怎么写：一处 `<re>.firstMatch(s)` / `allMatches(s)` /
/// `matchAsPrefix(s)`（含级联 `re..firstMatch(s)` 与 tear-off `xs.map(re.firstMatch)`，
/// 后者的文本是 `xs` 的元素），或 `s.replaceAllMapped(<re>, …)` / `replaceFirstMapped` /
/// `splitMapJoin`（回调拿到捕获组，正则在实参、文本在 target），
/// - `<re>` 的 pattern 里有捕获组——pattern 按数据流追到定义：字面量、插值、相邻字符串、
///   `+` 拼接、变量 / 常量的初值、类的 static 成员（`_P.decl`）、函数返回值（带着本调用点
///   的实参走进去）、集合字面量的元素（for-in 逐个取、`xs.join(…)`、`m['k']`、`m.entries`
///   的 `.key` / `.value`、`m.forEach((k, v) …)`）、形参（追到调用点的实参）、正则对象的
///   `.pattern`、已知字符串上的 `replaceAll` / `replaceFirst`（照算一遍）都算。口径保守：
///   只有能证明不含组的片段（字符串字面量、`RegExp.escape(x)`、整数字面量、不含 `(` 的串
///   上的 `substring` / `trim` / 改大小写）按「不含组」算，其余追不到的片段（外部函数的
///   返回值、接收者或实参追不到的 SDK 变换、追不到调用方的形参）按「可能有组」算，与整个
///   `<re>` 追不到 pattern（外部导入的正则对象）同一口径；拿字符串当 Pattern 的没有组；
/// - 被匹配的文本 `s` 是 **Dart 源码**——同样按数据流追来源（变量初值、赋值（含
///   `this.x = …`）、往里写的调用（`buf.writeln(x)`、`xs.add(x)`）、形参到调用点、for-in 的
///   迭代对象与循环体里的过滤条件、模式解构（record for-in、`final (a, b) = …`、
///   `if (x case …)`、`switch` 分支）的被解构值、类字段经构造器（`this.x` 形参绑到构造调用点
///   的实参、初始化列表）、static 成员，函数体（进函数时形参绑定到本调用点的实参，不串到别的
///   调用点）；程序里（本文件与相对 import 进来的文件）声明的类 / mixin / extension 的实例
///   方法与 getter 同样当函数追进去：接收者是构造调用（或初值是构造调用的变量）时字段只绑
///   那一处构造的实参，extension 成员的 `this` 绑到接收者）：来源里有 `.dart` 路径字面量即
///   是；只有别的文件扩展名（`.css` / `.cpp` / `.rs` / `.pbxproj` …，正则里转义过的 `\.css`
///   不算路径）即不是；看不出扩展名的，来源里读了文件、调了追不进去的函数（`package:` /
///   SDK 导入的函数，实参里的路径照记）、或是追不到调用方的入口形参 / 构造器字段，保守算
///   是；程序里解析不到声明的方法（SDK 的 `String` / `List` 方法）结果按内容随 target 走；
///   纯内存字符串（字面量、构造器包起来的字面量）不是。
///
/// 数据流跨文件：被扫文件用相对路径 import / export 进来的文件（`test/helpers/**`、
/// `test/pages/*_corpus.dart` 这类语料 helper）一并解析，它们的公开顶层函数 / getter /
/// 变量、类的 static 成员、带前缀的导入（`h.readX()`）与本文件的一样追进去：读 `.dart` 的
/// 语料 helper（`readVideoFushiSource()`）自然判成 Dart，拼 CSS / 生成文本的 helper 追进去
/// 看不到 `.dart` 路径自然不算。`package:` / `dart:` 导入追不进去，按上面「追不进去」处理。
///
/// 反方向也跨文件：被扫文件自己的公开入口（公开顶层函数、公开类的 static 与实例方法）的
/// 形参，调用点除了本文件，还有 `corpus` 里 import 了它（或 import 了 export 它的文件；导入方
/// 的 `part` 文件并进同一个库）的文件——被扫的是 `test/helpers/**` 这类 helper 时，入口形参
/// 追到各测试文件里的实参分别判（喂 workflow YAML 的不算、喂 `.dart` 的照算）。别的文件里的
/// 调用点按那个文件的作用域认：同名的本地函数遮住了它、带前缀导入的是另一个文件的，都不算；
/// 同名实例方法只在它自己的类体里遮蔽；实例方法只认接收者追得到该类构造的调用点。
///
/// 口径 fail-closed，判不了来源的形参（[_Origin.unknown]）压过非 Dart 路径、按 Dart 算：
/// - 函数被当值引用：作为实参传给 `recv.m(…)` 的按闭包 `recv.m((x) => g(x))` 算（形参来自
///   `recv`，与闭包形参同口径，不分公开 / 私有 / 局部）；传给构造器存进 `this.字段` 的，追到
///   类体里对该字段的调用的实参；别的（存变量 / Map、字段没被调用）判不了；
/// - 包装层：对被扫入口的外部调用点落在另一个有导入方的公开入口体内（链沿调用点与 tear-off
///   往外传），它的形参、以及它所在公开类的字段经构造器形参取的值，外部调用方不在追踪里；
/// - 公开类的实例方法在外部调用点的接收者追不到类；
/// 全树找不到调用点的库级函数 / 公开入口，形参按原有口径「来源未知」：没有别的来源时算 Dart。
/// 覆写 `package:` 接口成员的方法（替身类实现产品接口，`@override` 且超类型都不在程序里）
/// 由产品代码经接口分派、喂数据，不当入口追。
///
/// 不带捕获组的整段匹配（`group(0)` / `stringMatch`）与存在性断言（`hasMatch`）不在判据内
/// （守卫文件头写明口径，BUG-5766 跟踪）。
///
/// 结果分两档：[RegexCapture.valueCapture] 为真的是「抠声明 / 实参的值」（锚点
/// `=` / `=>` / `{` / `label:` 后紧跟捕获组，见 [capturesValue]），守卫要求清零；其余捕获
/// 也是同一类（拿原文的正则结果断言，注释掉的诱饵照样命中），存量按文件冻结在账本里，
/// 只减不增。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// 数据流的绑定：进函数 / 方法 / 构造器时，声明 → 本调用点的 [ArgumentList]；进
/// extension 成员时，extension 声明 → 接收者表达式（`this`）。
typedef _Bound = Map<AstNode, AstNode>;

/// pattern 取值里「追不到、可能含组」的片段标记（Unicode 私用区字符，正则原文里不会出现）。
const String _unknown = '\u{E000}';

/// pattern 可能有捕获组：已知文本里有组，或含追不到的片段（[_unknown]）。
bool _mayHaveGroup(String pattern) =>
    pattern.contains(_unknown) || hasCaptureGroup(pattern);

/// 函数被当值引用的地方（[_Flow._tearOffs]）：引用本身、按闭包算时形参的来源（`recv.m(g)`
/// 的 `recv`），以及有没有追不到去向的引用。
typedef _TearOffs = ({
  List<SimpleIdentifier> refs,
  List<Expression> targets,
  List<ArgumentList> invocations,
  bool unknown,
});

const _TearOffs _noTearOffs = (
  refs: <SimpleIdentifier>[],
  targets: <Expression>[],
  invocations: <ArgumentList>[],
  unknown: false,
);

/// 一处「对 Dart 源码原文做正则捕获」。
typedef RegexCapture = ({int line, List<String> patterns, bool valueCapture});

/// 按路径读被扫文件 import 进来的文件原文；读不到返回 null（按追不进去的导入处理）。
typedef DartSourceReader = String? Function(String path);

String? _readFromDisk(String path) {
  final File file = File(path);
  return file.existsSync() ? file.readAsStringSync() : null;
}

/// [source]（一份测试文件，路径 [path]，相对工作目录、`/` 分隔）里对 Dart 源码原文做
/// 正则捕获的调用，源码顺序。相对 import 的文件经 [readFile] 读进来一并追数据流；
/// [corpus] 是同一棵树里别的文件的路径（同样经 [readFile] 读），公开入口的形参到其中
/// import 了它的文件里找调用点（文件头「反方向也跨文件」）。
List<RegexCapture> dartSourceRegexCaptures(
  String source, {
  String path = 'test/scanned_test.dart',
  DartSourceReader readFile = _readFromDisk,
  Iterable<String> corpus = const <String>[],
}) {
  final _Program program = _Program(readFile, corpus);
  final _Unit main = program.add(path, source);
  final _Flow flow = _Flow(program, main);
  final List<RegexCapture> out = <RegexCapture>[];
  for (final (AstNode at, Expression re, Expression subject) in _uses(
    main.cu,
  )) {
    if (identical(re, subject)) continue;
    // 正则与文本都可能是所在函数的形参：逐个调用点绑定实参分别判，不把 A 处的正则
    // 与 B 处的文本拼在一起。
    final Set<String> patterns = <String>{};
    bool hit = false;
    bool value = false;
    for (final _Bound bound in flow.callSiteBindings(at)) {
      final List<String>? ps = flow.patternsOf(re, bound);
      if (ps != null && !ps.any(_mayHaveGroup)) continue;
      if (!flow.isDartSource(subject, bound)) continue;
      hit = true;
      final List<String> known = <String>[
        for (final String p in ps ?? const <String>[])
          p.replaceAll(_unknown, ''),
      ];
      patterns.addAll(known);
      value = value || known.any(capturesValue);
    }
    if (!hit) continue;
    out.add((
      line: main.cu.lineInfo.getLocation(at.offset).lineNumber,
      patterns: patterns.toList(),
      valueCapture: value,
    ));
  }
  return out;
}

/// [unit] 里拿正则匹配文本的用途：`(位置, 正则, 文本)`，源码顺序。
///
/// - `<re>.firstMatch(<text>)` 一类（含级联 `<re>..firstMatch(<text>)`）：正则是 target；
/// - `<text>.replaceAllMapped(<re>, …)` 一类：正则是第 1 个实参、文本是 target；
/// - tear-off `<xs>.map(<re>.firstMatch)`：正则是 tear-off 的接收者，文本是外层调用的
///   target（逐个元素匹配）。`replaceAllMapped` 一类的 tear-off 拿不到正则（正则在之后
///   那次调用的实参里），不在此列。
List<(AstNode, Expression, Expression)> _uses(CompilationUnit unit) {
  final List<(AstNode, Expression, Expression)> out =
      <(AstNode, Expression, Expression)>[];
  for (final AstNode n in _all<AstNode>(unit)) {
    switch (n) {
      case MethodInvocation(:final Expression realTarget?)
          when n.argumentList.arguments.isNotEmpty:
        final Expression first =
            n.argumentList.arguments.first.argumentExpression;
        if (_matchCalls.contains(n.methodName.name)) {
          out.add((n, realTarget, first));
        } else if (_mappedMatchCalls.contains(n.methodName.name)) {
          out.add((n, first, realTarget));
        }
      case PrefixedIdentifier() when _matchCalls.contains(n.identifier.name):
        final Expression? subject = _tearOffSubject(n);
        if (subject != null) out.add((n, n.prefix, subject));
      case PropertyAccess(:final Expression realTarget)
          when _matchCalls.contains(n.propertyName.name):
        final Expression? subject = _tearOffSubject(n);
        if (subject != null) out.add((n, realTarget, subject));
    }
  }
  return out;
}

/// tear-off [e] 作为实参传给 `<xs>.<call>(…)` 时，被逐个匹配的 `<xs>`。
Expression? _tearOffSubject(Expression e) {
  final AstNode? args = e.parent;
  final AstNode? call = args?.parent;
  return args is ArgumentList && call is MethodInvocation
      ? call.realTarget
      : null;
}

/// `<re>.<call>(<text>)`：正则在 target，文本是第 1 个实参。
const Set<String> _matchCalls = <String>{
  'firstMatch',
  'allMatches',
  'matchAsPrefix',
};

/// `<text>.<call>(<re>, (m) => …)`：回调拿到每个匹配（含捕获组），正则是第 1 个实参、
/// 文本是 target。
const Set<String> _mappedMatchCalls = <String>{
  'replaceAllMapped',
  'replaceFirstMapped',
  'splitMapJoin',
};

class _All<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

List<T> _all<T extends AstNode>(AstNode scope) {
  final _All<T> v = _All<T>();
  scope.accept(v);
  return v.found;
}

/// `.dart` 路径（正则原文里转义过的 `\.dart` 不算）。
final RegExp _dartPath = RegExp(r'(?<!\\)\.dart\b');
final RegExp _otherPath = RegExp(
  r'(?<!\\)\.(?:css|s[ac]ss|js|mjs|cjs|ts|html?|h|hpp|hh|cc|cpp|cxx|c|mm|m|rs|kt|kts|'
  r'java|swift|pbxproj|xcconfig|plist|lock|podspec|gradle|yaml|yml|json|md|txt|'
  r'cmake|xml|toml|gitmodules|ps1|sh|py|arb|ini|entitlements|props|vcxproj|svg|'
  r'rc|def|manifest|iss|nsi|desktop|proto|sql|glsl|frag|vert|wgsl|metal|cs|go|'
  r'rb|bat|cmd|csv|tsv|log)\b|Podfile|CMakeLists|Makefile|Dockerfile|'
  r'\.gitattributes|\.gitignore',
);

/// 读文件内容的调用：来源里出现它们，说明文本出自磁盘。列目录（`listSync`）只给出路径，
/// 不是内容——列出来的文件再 `readAsStringSync()` 时由这里收，路径追到列目录与扩展名过滤。
const Set<String> _reads = <String>{
  'readAsStringSync',
  'readAsString',
  'readAsLinesSync',
  'readAsLines',
  'readAsBytesSync',
  'readAsBytes',
};

/// 往接收者里写内容的调用（`buf.writeln(x)`、`xs.add(x)`）：实参也是接收者的来源。
const Set<String> _writes = <String>{
  'write',
  'writeln',
  'writeAll',
  'add',
  'addAll',
  'insert',
  'insertAll',
};

/// [_Flow.isDartSource] 的追踪状态。
class _Origin {
  final Set<String> paths = <String>{};
  final Set<(AstNode, int, bool)> seen = <(AstNode, int, bool)>{};

  /// 文本出自读文件、追不进去的函数，或追不到调用方的形参（看不出扩展名时保守算 Dart）。
  bool opaque = false;

  /// 文本（或被读文件的路径）经过了来源判不了的形参（[_Flow._unknownParams]）：不管别的
  /// 来源里有没有非 Dart 路径，都按 Dart 算（fail-closed）。
  bool unknown = false;
}

/// 一份参与数据流的文件：被扫文件本身，或它相对 import / export 进来的文件。
class _Unit {
  _Unit(this.program, this.path, this.cu);

  final _Program program;
  final String path;
  final CompilationUnit cu;

  /// `part` 文件所属的库（作用域取库的 import）；库文件自己为 null。
  _Unit? partOf;

  /// 作用域所在的库文件：`part` 文件取 [partOf]，其余是自己。
  _Unit get scope => partOf ?? this;

  /// 本库的 `part` 文件。
  late final List<_Unit> parts = <_Unit>[
    for (final Directive d in cu.directives)
      if (d is PartDirective)
        if (_load(d) case final _Unit u) u..partOf ??= this,
  ];
  late final List<FunctionDeclaration> functions = _all<FunctionDeclaration>(
    cu,
  );
  late final List<MethodDeclaration> methods = _all<MethodDeclaration>(cu);
  late final List<MethodInvocation> calls = _all<MethodInvocation>(cu);
  late final List<SimpleIdentifier> identifiers = _all<SimpleIdentifier>(cu);
  late final List<InstanceCreationExpression> creations =
      _all<InstanceCreationExpression>(cu);

  /// 不带前缀的相对 import 的文件。
  late final List<_Unit> imports = <_Unit>[
    for (final Directive d in cu.directives)
      if (d is ImportDirective && d.prefix == null) ?_load(d),
  ];

  /// 带前缀的相对 import：前缀 → 文件。
  late final Map<String, _Unit> prefixed = <String, _Unit>{
    for (final Directive d in cu.directives)
      if (d is ImportDirective && d.prefix != null)
        if (_load(d) case final _Unit u) d.prefix!.name: u,
  };

  /// 本文件对导入方可见的文件：自己与 export 出去的（传递）。
  late final List<_Unit> exported = <_Unit>[
    this,
    for (final Directive d in cu.directives)
      if (d is ExportDirective)
        if (_load(d) case final _Unit u) ...u.exported,
  ];

  /// 本文件里不带前缀能看到的其它文件（import 进来的及其 export）。
  late final List<_Unit> visible = <_Unit>{
    for (final _Unit u in imports) ...u.exported,
  }.toList();

  _Unit? _load(UriBasedDirective d) {
    final String? uri = d.uri.stringValue;
    if (uri == null || uri.contains(':')) return null;
    return program.load(_resolvePath(path, uri));
  }

  /// 顶层声明：函数 / getter、变量、类。[public] 时只取不带 `_` 的。
  Iterable<AstNode> topLevel(String name, {required bool public}) sync* {
    if (public && name.startsWith('_')) return;
    for (final CompilationUnitMember d in cu.declarations) {
      if (d is FunctionDeclaration && d.name.lexeme == name) yield d;
      if (d is TopLevelVariableDeclaration) {
        for (final VariableDeclaration v in d.variables.variables) {
          if (v.name.lexeme == name) yield v;
        }
      }
      if (d is ClassDeclaration && d.namePart.typeName.lexeme == name) yield d;
    }
  }
}

/// [from] 所在目录下的相对路径 [rel]（`/` 分隔，消掉 `.` / `..`）。
String _resolvePath(String from, String rel) {
  final List<String> out = from.replaceAll(r'\', '/').split('/')..removeLast();
  for (final String s in rel.split('/')) {
    if (s == '.' || s.isEmpty) continue;
    if (s == '..' && out.isNotEmpty && out.last != '..') {
      out.removeLast();
    } else {
      out.add(s);
    }
  }
  return out.join('/');
}

/// 参与数据流的全部文件，按路径缓存。
class _Program {
  _Program(this.read, this.corpus);

  final DartSourceReader read;

  /// 程序外、可能 import 了程序里文件的文件路径（[importersOf] 从这里找）。
  final Iterable<String> corpus;
  final Map<String, _Unit?> _byPath = <String, _Unit?>{};
  final Map<CompilationUnit, _Unit> _byUnit = <CompilationUnit, _Unit>{};
  final Map<_Unit, List<_Unit>> _importers = <_Unit, List<_Unit>>{};

  /// [corpus] 里能不带限定看到 [target] 的公开声明的文件：直接 import 它的（含带前缀的），
  /// 与 import 了「export 它的文件」的（传递）。先按文件名粗筛原文，再按语法树的指令确认。
  List<_Unit> importersOf(_Unit target) =>
      _importers[target] ??= _findImporters(target, <_Unit>{}).toList();

  Set<_Unit> _findImporters(_Unit target, Set<_Unit> visiting) {
    if (!visiting.add(target)) return const <_Unit>{};
    final String base = target.path.split('/').last;
    final Set<_Unit> out = <_Unit>{};
    for (final String path in corpus) {
      if (path == target.path) continue;
      final String? text = read(path);
      if (text == null || !text.contains(base)) continue;
      final _Unit? u = load(path);
      if (u == null || identical(u, target)) continue;
      if (<_Unit>[
        ...u.imports,
        ...u.prefixed.values,
      ].any((_Unit i) => i.exported.contains(target))) {
        // 导入方的 `part` 文件共用它的 import，调用点一起算。
        out
          ..add(u)
          ..addAll(u.parts);
      }
      if (u.exported.contains(target)) {
        out.addAll(_findImporters(u, visiting));
      }
    }
    return out;
  }

  _Unit add(String path, String source) {
    final CompilationUnit cu = parseString(
      content: source,
      throwIfDiagnostics: false,
    ).unit;
    final _Unit u = _Unit(this, path, cu);
    _byPath[path] = u;
    _byUnit[cu] = u;
    return u;
  }

  _Unit? load(String path) {
    if (_byPath.containsKey(path)) return _byPath[path];
    _byPath[path] = null;
    final String? source = read(path);
    return source == null ? null : add(path, source);
  }

  /// [n] 所在的文件。
  _Unit unitOf(AstNode n) => _byUnit[n.root]!;
}

/// 数据流：按名字解析标识符的定义（本文件，再到 import 进来的文件），进函数时把形参
/// 绑到本调用点的实参。
class _Flow {
  _Flow(this.program, this.main);

  final _Program program;
  final _Unit main;

  /// [fn] 的调用点所在的文件：它自己的文件与被扫文件；被扫文件自己的公开入口
  /// （[_isPublicEntry]）再加上 import 了被扫文件的文件（[_Program.importersOf]）。
  ///
  /// 只给被扫文件的入口找外部调用点：要判的是被扫文件里那处匹配的文本，未知只出在它自己
  /// 的入口形参上。import 进来的 helper 的形参不往外扩——那会把接收者追不到时按名字撞上的
  /// 任意同名实例方法（`x.toString()` 撞进某个 helper 类）的构造来源，连同那个 helper 在
  /// 全树的调用点一起拉进来，与被扫文件的文本无关。
  List<_Unit> _siteUnits(AstNode fn) => <_Unit>{
    program.unitOf(fn),
    main,
    if (identical(program.unitOf(fn), main) && _isPublicEntry(fn))
      ...program.importersOf(main),
  }.toList();

  /// [fn] 是包装层入口：别的文件里对被扫文件入口的调用点就在它体内（实参经它的形参流入），
  /// 而它自己是有导入方的文件里的公开入口——它的外部调用方不在本次追踪里，形参按来源未知
  /// （fail-closed）。只认经调用点实参流入的这一条路：按名字追进去的返回值（接收者追不到时
  /// 撞上的同名方法）不在此列。
  bool _isWrappedEntry(AstNode fn) {
    if (!_siteFunctions.contains(fn)) return false;
    final _Unit home = program.unitOf(fn);
    return !identical(home.scope, main.scope) &&
        _isPublicEntry(fn) &&
        program.importersOf(home.scope).isNotEmpty;
  }

  /// 绑定过的、别的文件里的调用点所在的具名函数 / 方法（[_isWrappedEntry]）。
  final Set<AstNode> _siteFunctions = <AstNode>{};

  /// [m] 是对 [decl] 的调用（[_calls]）；在别的文件、或 [decl] 本身就在经实参流入的链上
  /// （[_siteFunctions]）时，记下调用点所在的具名函数——链沿调用点 / tear-off 往外传。
  bool _callsNoting(MethodInvocation m, AstNode decl, String name) {
    if (!_calls(m, decl, name)) return false;
    if (_foreign(m, decl) || _siteFunctions.contains(decl)) _noteSite(m);
    return true;
  }

  /// 把 [site] 所在的具名函数 / 方法记进 [_siteFunctions]。
  void _noteSite(AstNode site) {
    for (AstNode? p = site.parent; p != null; p = p.parent) {
      if (p is FunctionDeclaration || p is MethodDeclaration) {
        _siteFunctions.add(p);
        return;
      }
    }
  }

  /// 有导入方的别的文件里的公开类 [cls]，它的某个方法在经实参流入的链上
  /// （[_siteFunctions]）：字段经构造器形参取值时，外部构造调用方不在本次追踪里。
  bool _isWrappedClass(AstNode cls) {
    if (cls is! ClassDeclaration ||
        cls.namePart.typeName.lexeme.startsWith('_')) {
      return false;
    }
    final _Unit home = program.unitOf(cls);
    return !identical(home.scope, main.scope) &&
        _siteFunctions.any((AstNode f) => identical(_ownerOf(f), cls)) &&
        program.importersOf(home.scope).isNotEmpty;
  }

  /// 外部调用点的接收者追不到类的实例方法：它的形参按来源未知。
  final Set<AstNode> _unknownFns = <AstNode>{};

  /// 别的文件能调到的入口：公开顶层函数，公开类的公开方法（static 与实例）。
  bool _isPublicEntry(AstNode fn) {
    final AstNode f = _functionOf(fn);
    final AstNode? owner = _ownerOf(f);
    final bool publicOwner =
        owner is ClassDeclaration &&
        !owner.namePart.typeName.lexeme.startsWith('_');
    return switch (f) {
      FunctionDeclaration(:final Token name) =>
        f.parent is CompilationUnit && !name.lexeme.startsWith('_'),
      MethodDeclaration(:final Token name) =>
        publicOwner &&
            !name.lexeme.startsWith('_') &&
            (f.isStatic || !_overridesExternal(f)),
      _ => false,
    };
  }

  /// [site] 在 [decl] 的文件与被扫文件之外（只有公开入口的调用点会在这里）。
  bool _foreign(AstNode site, AstNode decl) {
    final _Unit u = program.unitOf(site);
    return !identical(u, program.unitOf(decl)) && !identical(u, main);
  }

  /// [name] 在 [at] 处的定义来源，按词法作用域从里往外找最近的声明：块里排在前面的
  /// 局部变量、`for` 的循环变量（for-in 取迭代对象与循环体里 `if` 条件中的
  /// `endsWith(...)` 扩展名过滤）、形参、字段、顶层变量，本文件没有的再找 import 进来的
  /// 公开顶层变量；取它的初值，再加上该作用域里对它的 `=` 赋值右侧与往里写的调用实参
  /// （[_writes]）。形参追到调用点实参（[bound] 里的函数是从某个调用点走进来的，形参只取
  /// 那个调用点的实参，不串到别的调用点）。
  List<AstNode> _definitions(
    String name,
    AstNode at, [
    _Bound bound = const <AstNode, AstNode>{},
  ]) {
    AstNode child = at;
    for (AstNode? p = at.parent; p != null; child = p, p = p.parent) {
      final List<AstNode>? found = _declaredIn(p, child, name, bound);
      if (found == null) continue;
      return <AstNode>[
        ...found,
        for (final AssignmentExpression a in _all<AssignmentExpression>(p))
          if (a.operator.lexeme == '=' && _assigns(a.leftHandSide, name))
            a.rightHandSide,
        for (final MethodInvocation m in _all<MethodInvocation>(p))
          if (_writes.contains(m.methodName.name) &&
              m.realTarget is SimpleIdentifier &&
              (m.realTarget! as SimpleIdentifier).name == name)
            for (final Argument a in m.argumentList.arguments)
              a.argumentExpression,
      ];
    }
    return <AstNode>[
      for (final _Unit u in program.unitOf(at).visible)
        for (final AstNode d in u.topLevel(name, public: true))
          if (d is VariableDeclaration) ?d.initializer,
    ];
  }

  /// `name = …` 或 `this.name = …` 的左侧。
  static bool _assigns(Expression lhs, String name) =>
      lhs is SimpleIdentifier && lhs.name == name ||
      lhs is PropertyAccess &&
          receiverOf(lhs) is ThisExpression &&
          lhs.propertyName.name == name;

  /// 模式 [pattern] 里声明了变量 [name]（`final (String p, String src)`、`case Foo(:final x)`）。
  static bool _declaresIn(AstNode? pattern, String name) =>
      pattern != null &&
      _all<DeclaredVariablePattern>(
        pattern,
      ).any((DeclaredVariablePattern v) => v.name.lexeme == name);

  /// 类 [cls] 的字段 [name] 经构造器得到的来源：初始化列表里的 `name = …`；`this.name`
  /// 形参绑到构造调用点的实参（调用点没传取默认值）。一个调用点都没有的（调用方在追不到
  /// 的文件）留下形参本身，按「来源未知」算。构造器体 / 方法里的 `this.name = …` 由
  /// [_definitions] 的赋值扫描收。[bound] 里绑了某个构造器（实例成员是从一处构造调用
  /// 的接收者走进来的）时只取那一处构造：别的构造器不参与，`this.name` 形参只取那一处
  /// 的实参。
  List<AstNode> _constructorSources(AstNode cls, String name, _Bound bound) {
    final List<ConstructorDeclaration> ctors = _all<ConstructorDeclaration>(
      cls,
    );
    final ConstructorDeclaration? only = ctors
        .where((ConstructorDeclaration c) => bound[c] is ArgumentList)
        .firstOrNull;
    final List<AstNode> out = <AstNode>[];
    for (final ConstructorDeclaration c in ctors) {
      if (only != null && !identical(c, only)) continue;
      for (final ConstructorInitializer i in c.initializers) {
        if (i is ConstructorFieldInitializer && i.fieldName.name == name) {
          out.add(i.expression);
        }
      }
      final NodeList<FormalParameter> ps = c.parameters.parameters;
      for (int i = 0; i < ps.length; i++) {
        final FormalParameter fp = ps[i];
        if (fp is! FieldFormalParameter || fp.name.lexeme != name) continue;
        if (bound[c] case final ArgumentList site) {
          out.add(_argumentAt(site, i, fp) ?? fp.defaultClause?.value ?? fp);
        } else {
          out.addAll(_constructorArguments(c, i, fp));
          // 包装层类：外部构造调用方不在追踪里，形参按来源未知。
          if (_isWrappedClass(cls)) out.add(_unknownParams[fp] = fp);
        }
      }
    }
    return out;
  }

  /// 构造器 [c] 第 [i] 个形参 [fp] 在全部构造调用点（它所在的文件与被扫文件）的实参
  /// （`C(x)`、`new C(x)`、`const C(x)`、`C.named(x)`）；调用点没传的取默认值；一个
  /// 调用点都没有的留下形参本身（来源未知）。
  List<AstNode> _constructorArguments(
    ConstructorDeclaration c,
    int i,
    FormalParameter fp,
  ) {
    final String? cls =
        c.typeName?.name ??
        switch (c.parent?.parent) {
          ClassDeclaration(:final ClassNamePart namePart) =>
            namePart.typeName.lexeme,
          _ => null,
        };
    if (cls == null) return <AstNode>[fp];
    final String? ctor = c.name?.lexeme;
    final List<ArgumentList> sites = <ArgumentList>[
      for (final _Unit u in _siteUnits(c)) ...<ArgumentList>[
        for (final InstanceCreationExpression e in u.creations)
          if (e.constructorName.type.name.lexeme == cls &&
              e.constructorName.name?.name == ctor)
            e.argumentList,
        for (final MethodInvocation m in u.calls)
          if (ctor == null
              ? isBareCall(m) && m.methodName.name == cls
              // 具名构造按选择子链上一环认（[chainReceiverOf]）：级联段
              // `C..named(…)` 不是调用 `C.named`。
              : m.methodName.name == ctor &&
                    chainReceiverOf(m) is SimpleIdentifier &&
                    (chainReceiverOf(m)! as SimpleIdentifier).name == cls)
            m.argumentList,
      ],
    ];
    if (sites.isEmpty) return <AstNode>[fp];
    final Expression? fallback = fp.defaultClause?.value;
    return <AstNode>[
      for (final ArgumentList a in sites) ?(_argumentAt(a, i, fp) ?? fallback),
    ];
  }

  /// [scope] 这一层声明了 [name] 时返回它的定义来源（没有初值的为空表），没声明返回
  /// null。[child] 是 [scope] 里包着引用点的那个直接子节点。
  List<AstNode>? _declaredIn(
    AstNode scope,
    AstNode child,
    String name,
    _Bound bound,
  ) {
    List<AstNode>? found;
    void variable(VariableDeclaration v) {
      if (v.name.lexeme != name) return;
      found = <AstNode>[?v.initializer];
    }

    void loop(ForLoopParts parts, AstNode body) {
      if (parts is ForPartsWithDeclarations) {
        parts.variables.variables.forEach(variable);
      }
      if (parts is ForPartsWithPattern &&
          _declaresIn(parts.variables.pattern, name)) {
        found = <AstNode>[parts.variables.expression];
      }
      if (parts is ForEachPartsWithDeclaration &&
              parts.loopVariable.name.lexeme == name ||
          parts is ForEachPartsWithPattern &&
              _declaresIn(parts.pattern, name)) {
        found = <AstNode>[
          (parts as ForEachParts).iterable,
          for (final AstNode c in <AstNode>[
            for (final IfStatement s in _all<IfStatement>(body)) s.expression,
            for (final IfElement e in _all<IfElement>(body)) e.expression,
          ])
            for (final MethodInvocation m in _all<MethodInvocation>(c))
              if (m.methodName.name == 'endsWith') m,
        ];
      }
    }

    FormalParameterList? params;
    switch (scope) {
      case Block():
        for (final Statement s in scope.statements) {
          if (identical(s, child)) break;
          if (s is VariableDeclarationStatement) {
            s.variables.variables.forEach(variable);
          }
          if (s is PatternVariableDeclarationStatement &&
              _declaresIn(s.declaration.pattern, name)) {
            found = <AstNode>[s.declaration.expression];
          }
        }
      // `if (x case P)` / `switch (x) { case P: … }` 里模式声明的变量来自被匹配的那个
      // 表达式（只在 then 分支与 `when` 里可见）。
      case IfStatement(:final CaseClause caseClause)
          when (identical(child, scope.thenStatement) ||
                  identical(child, caseClause)) &&
              _declaresIn(caseClause.guardedPattern.pattern, name):
        found = <AstNode>[scope.expression];
      case IfElement(:final CaseClause caseClause)
          when (identical(child, scope.thenElement) ||
                  identical(child, caseClause)) &&
              _declaresIn(caseClause.guardedPattern.pattern, name):
        found = <AstNode>[scope.expression];
      case SwitchPatternCase(:final SwitchStatement parent)
          when _declaresIn(scope.guardedPattern.pattern, name):
        found = <AstNode>[parent.expression];
      case SwitchExpressionCase(:final SwitchExpression parent)
          when _declaresIn(scope.guardedPattern.pattern, name):
        found = <AstNode>[parent.expression];
      case ForStatement():
        loop(scope.forLoopParts, scope.body);
      case ForElement():
        loop(scope.forLoopParts, scope.body);
      case FunctionExpression():
        params = scope.parameters;
      case MethodDeclaration():
        params = scope.parameters;
      case ConstructorDeclaration():
        params = scope.parameters;
      case ClassDeclaration() ||
          MixinDeclaration() ||
          EnumDeclaration() ||
          ExtensionDeclaration():
        for (final FieldDeclaration f in _all<FieldDeclaration>(scope)) {
          for (final VariableDeclaration v in f.fields.variables) {
            if (v.name.lexeme != name) continue;
            found = <AstNode>[
              ?v.initializer,
              ..._constructorSources(scope, name, bound),
            ];
          }
        }
      case CompilationUnit():
        for (final CompilationUnitMember d in scope.declarations) {
          if (d is TopLevelVariableDeclaration) {
            d.variables.variables.forEach(variable);
          }
        }
    }
    for (int i = 0; i < (params?.parameters.length ?? 0); i++) {
      final FormalParameter fp = params!.parameters[i];
      if (fp.name?.lexeme != name) continue;
      final ArgumentList? call = switch (bound[_functionOf(scope)]) {
        final ArgumentList a => a,
        _ => null,
      };
      final Expression? given = call == null ? null : _argumentAt(call, i, fp);
      final AstNode fn = _functionOf(scope);
      final _TearOffs tearOffs = call == null ? _tearOffs(fn) : _noTearOffs;
      if (call == null && _siteFunctions.contains(fn)) {
        tearOffs.refs.forEach(_noteSite);
      }
      found = <AstNode>[
        if (call == null) ..._argumentsFor(scope, i, fp),
        ?given,
        // 调用点没传（或追不到调用点）时取默认值。
        if (given == null) ?fp.defaultClause?.value,
        // tear-off `recv.m(g)` 按闭包 `recv.m((x) => g(x))` 算：形参来自 `recv`；传给构造器
        // 存进字段的，按类体里对该字段的调用的实参算。
        ...tearOffs.targets,
        for (final ArgumentList inv in tearOffs.invocations)
          ?_argumentAt(inv, i, fp),
        // 没从某个调用点走进来：函数值被存起来（字段 / 变量 / Map，实参追不到）、是包装层
        // 入口（外部调用方不在追踪里）、或外部调用点的接收者追不到类，形参都按来源未知。
        if (call == null &&
            (tearOffs.unknown ||
                _isWrappedEntry(fn) ||
                _unknownFns.contains(fn)))
          _unknownParams[fp] = fp,
      ];
      // 库级函数与公开入口在本文件与 import 了本文件的文件里都追不到实参（调用方在
      // corpus 之外）：留下形参本身，按「来源未知」算。私有类的实例方法与闭包回调（多是
      // 替身类覆写的接口方法，由产品代码喂数据）的形参不在此列。
      if (call == null &&
          found!.isEmpty &&
          (_isLibraryEntry(fn) || _isPublicEntry(fn))) {
        found = <AstNode>[fp];
      }
    }
    return found;
  }

  /// [node] 所在具名函数 / 方法的每个调用点（本文件，公开入口再加 import 了本文件的文件，
  /// [_siteUnits]）各给一份形参绑定；没有调用点（或不在具名函数里）只给一份空绑定。
  List<_Bound> callSiteBindings(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is FunctionExpression && p.parent is! FunctionDeclaration) break;
      final String? name = switch (p) {
        FunctionDeclaration() => p.name.lexeme,
        MethodDeclaration() => p.name.lexeme,
        _ => null,
      };
      if (name == null) continue;
      final List<_Bound> out = <_Bound>[
        for (final _Unit u in _siteUnits(p))
          for (final MethodInvocation m in u.calls)
            if (_callsNoting(m, p, name)) <AstNode, AstNode>{p: m.argumentList},
        // 被当值引用（tear-off / 存起来）或外部调用点接收者追不到：给一份空绑定，形参按
        // tear-off 的接收者 / 来源未知走（[_definitions]）。
        if (_tearOffs(p).refs.isNotEmpty || _unknownFns.contains(p))
          const <AstNode, AstNode>{},
      ];
      return out.isEmpty ? <_Bound>[const {}] : out;
    }
    return <_Bound>[const {}];
  }

  /// 具名函数 / 方法 [decl] 在它的调用点文件（[_siteUnits]）里被当值引用的地方：引用解析
  /// 到它、却不是 `f(…)` 调用本身（`xs.map(f)`、`final g = f;`、`h.f` / `C.f` 不带括号）。
  /// 作为实参直接传给 `recv.m(…)` 的按闭包算（[_TearOffs.targets] 取 `recv`，与闭包形参
  /// 来自 target 同口径）；别的（存进字段 / 变量 / Map、`recv` 追不到）按来源未知。不分
  /// 公开 / 私有：私有包装函数被 tear-off 传出去同样要追。
  _TearOffs _tearOffs(AstNode decl) => _tearOffCache.putIfAbsent(decl, () {
    final List<SimpleIdentifier> refs = <SimpleIdentifier>[];
    final List<Expression> targets = <Expression>[];
    final List<ArgumentList> invocations = <ArgumentList>[];
    bool unknown = false;
    final String? name = switch (decl) {
      FunctionDeclaration(:final Token name) => name.lexeme,
      MethodDeclaration(:final Token name) => name.lexeme,
      _ => null,
    };
    if (name == null) return _noTearOffs;
    for (final _Unit u in _siteUnits(decl)) {
      for (final SimpleIdentifier id in u.identifiers) {
        if (id.name != name) continue;
        final AstNode? parent = id.parent;
        if (parent is MethodInvocation && identical(parent.methodName, id)) {
          continue;
        }
        // 实参标签、`show` / `hide` 里的名字、文档注释里的 `[f]` 不是引用。
        if (parent is Label || parent is Combinator) continue;
        if (id.thisOrAncestorOfType<Comment>() != null) continue;
        final Expression? target = switch (parent) {
          PrefixedIdentifier(:final SimpleIdentifier identifier)
              when identical(identifier, id) =>
            parent.prefix,
          PropertyAccess(:final SimpleIdentifier propertyName)
              when identical(propertyName, id) =>
            parent.realTarget,
          _ => null,
        };
        if (target != null) {
          // `x.f` 只有 x 是导入前缀（顶层函数）或类名（static 方法）时才是对它的引用；
          // 实例方法经任意接收者的 tear-off 追不到接收者的类，不按名字撞。
          if (target is! SimpleIdentifier) continue;
          final bool viaPrefix = u.scope.prefixed.containsKey(target.name);
          if (decl is FunctionDeclaration ? !viaPrefix : viaPrefix) continue;
          if (decl is MethodDeclaration && !decl.isStatic) continue;
        } else {
          if (parent is PrefixedIdentifier &&
              identical(parent.prefix, id) &&
              u.scope.prefixed.containsKey(id.name)) {
            continue;
          }
          // 同名的局部变量 / 形参 / 顶层变量：引用的是它，不是函数。
          if (_definitions(
            id.name,
            id,
            const <AstNode, AstNode>{},
          ).isNotEmpty) {
            continue;
          }
        }
        if (!_functions(
          name,
          id,
          target,
        ).any((AstNode f) => identical(f, decl))) {
          continue;
        }
        refs.add(id);
        final AstNode value = target == null ? id : parent!;
        final AstNode? args = value.parent is NamedArgument
            ? value.parent!.parent
            : value.parent;
        final AstNode? call = args?.parent;
        final Expression? recv =
            args is ArgumentList && call is MethodInvocation
            ? call.realTarget
            : null;
        if (recv != null) {
          targets.add(recv);
          continue;
        }
        // 传给构造器、存进 `this.字段` 的：追到类体里对该字段的调用 `字段(…)`，按那些调用
        // 的实参算；字段没被调用过（还被传到别处）就判不了。
        final List<ArgumentList>? viaField =
            args is ArgumentList && call is Expression
            ? _fieldInvocations(call, args, value)
            : null;
        if (viaField != null && viaField.isNotEmpty) {
          invocations.addAll(viaField);
        } else {
          unknown = true;
        }
      }
    }
    return (
      refs: refs,
      targets: targets,
      invocations: invocations,
      unknown: unknown,
    );
  });

  final Map<AstNode, _TearOffs> _tearOffCache = <AstNode, _TearOffs>{};

  /// [value]（函数值）是构造调用 [call] 的实参、落到构造器的 `this.F` 形参上时，类体里对
  /// 字段 F 的调用（`F(…)` / `this.F(…)` / `F.call(…)`）的实参表；不是这种形状返回 null。
  List<ArgumentList>? _fieldInvocations(
    Expression call,
    ArgumentList args,
    AstNode value,
  ) {
    final (ClassDeclaration, ConstructorDeclaration?, ArgumentList)? built =
        _construction(call, const <AstNode, AstNode>{}, 0);
    if (built == null || !identical(built.$3, args)) return null;
    final ConstructorDeclaration? ctor = built.$2;
    if (ctor == null) return null;
    final String? label = value.parent is NamedArgument
        ? (value.parent! as NamedArgument).name.lexeme
        : null;
    final int position = label != null
        ? -1
        : args.arguments
              .where((Argument a) => a is! NamedArgument)
              .toList()
              .indexOf(value as Argument);
    String? field;
    final List<FormalParameter> ps = ctor.parameters.parameters.toList();
    final List<FormalParameter> positional = <FormalParameter>[
      for (final FormalParameter fp in ps)
        if (!fp.isNamed) fp,
    ];
    final FormalParameter? fp = label != null
        ? ps.where((FormalParameter f) => f.name?.lexeme == label).firstOrNull
        : (position >= 0 && position < positional.length
              ? positional[position]
              : null);
    if (fp is FieldFormalParameter) field = fp.name.lexeme;
    if (field == null) return null;
    return <ArgumentList>[
      for (final MethodInvocation m in _all<MethodInvocation>(built.$1))
        if (m.methodName.name == field &&
                (m.realTarget == null || m.realTarget is ThisExpression) ||
            m.methodName.name == 'call' &&
                switch (m.realTarget) {
                  SimpleIdentifier(:final String name) => name == field,
                  PropertyAccess(
                    :final Expression? target,
                    :final SimpleIdentifier propertyName,
                  ) =>
                    target is ThisExpression && propertyName.name == field,
                  _ => false,
                })
          m.argumentList,
      for (final FunctionExpressionInvocation f
          in _all<FunctionExpressionInvocation>(built.$1))
        if (switch (f.function) {
          SimpleIdentifier(:final String name) => name == field,
          PropertyAccess(
            :final Expression? target,
            :final SimpleIdentifier propertyName,
          ) =>
            target is ThisExpression && propertyName.name == field,
          _ => false,
        })
          f.argumentList,
    ];
  }

  /// [m] 覆写（`@override`）了程序外（`package:` 导入）的类型的成员：经接口由产品代码
  /// 分派、由产品代码喂数据（替身类实现产品接口），不按名字 / 类去追调用点。超类型里有一个
  /// 在程序里（测试 helper 自己定义的接口），就仍按公开入口追。
  bool _overridesExternal(MethodDeclaration m) {
    if (!m.metadata.any((Annotation a) => a.name.name == 'override')) {
      return false;
    }
    final AstNode? owner = _ownerOf(m);
    if (owner is! ClassDeclaration) return false;
    final List<String> supers = <String>[
      ?owner.extendsClause?.superclass.name.lexeme,
      for (final NamedType t
          in owner.withClause?.mixinTypes ?? const <NamedType>[])
        t.name.lexeme,
      for (final NamedType t
          in owner.implementsClause?.interfaces ?? const <NamedType>[])
        t.name.lexeme,
    ];
    return supers.isNotEmpty &&
        supers.every((String n) => _classes(n, m).isEmpty);
  }

  /// 来源判不了的形参：函数被当值引用过，或是有导入方的别的文件里的公开入口。数据流
  /// 到它就按 Dart 算（[_Origin.unknown]）。
  final Map<FormalParameter, FormalParameter> _unknownParams =
      <FormalParameter, FormalParameter>{};

  bool _isLibraryEntry(AstNode f) =>
      f is FunctionDeclaration && f.parent is CompilationUnit ||
      f is MethodDeclaration && f.isStatic;

  /// 形参列表的属主：具名函数的 [FunctionExpression] 归到 [FunctionDeclaration]。
  AstNode _functionOf(AstNode p) {
    final AstNode? parent = p.parent;
    return p is FunctionExpression && parent is FunctionDeclaration
        ? parent
        : p;
  }

  /// 第 [i] 个形参 [fp] 在全部调用点的实参；闭包（`xs.map((x) => …)`）的形参来自 target。
  List<AstNode> _argumentsFor(AstNode fn, int i, FormalParameter fp) {
    if (fn is ConstructorDeclaration) return _constructorArguments(fn, i, fp);
    String? name;
    if (fn is MethodDeclaration) name = fn.name.lexeme;
    if (fn is FunctionExpression) {
      final AstNode? parent = fn.parent;
      if (parent is FunctionDeclaration) {
        name = parent.name.lexeme;
      } else if (parent is ArgumentList) {
        final AstNode? call = parent.parent;
        return <AstNode>[if (call is MethodInvocation) ?call.realTarget];
      }
    }
    if (name == null) return const <AstNode>[];
    return <AstNode>[
      for (final _Unit u in _siteUnits(fn))
        for (final MethodInvocation m in u.calls)
          if (_callsNoting(m, _functionOf(fn), name))
            ?_argumentAt(m.argumentList, i, fp),
    ];
  }

  /// [m] 可能是对 [decl]（名为 [name]）的调用：方法不看接收者；顶层 / 局部函数只认不带
  /// 接收者的调用与带导入前缀的调用（`xs.add(x)` 不是对局部函数 `add` 的调用）。别的文件
  /// 里的调用点（[_foreign]）按那个文件的作用域解析，解析到的正是 [decl] 才算。
  bool _calls(MethodInvocation m, AstNode decl, String name) {
    if (m.methodName.name != name) return false;
    if (_foreign(m, decl) && decl is MethodDeclaration && !decl.isStatic) {
      // 实例方法：接收者追得到构造调用的，按那个类认；追不到的，这个外部调用点喂什么
      // 判不了，形参按来源未知（[_unknownFns]）。
      final Expression? target = receiverOf(m);
      if (target == null) return false;
      final (ClassDeclaration, ConstructorDeclaration?, ArgumentList)? recv =
          _construction(target, const <AstNode, AstNode>{}, 0);
      if (recv == null) {
        _unknownFns.add(decl);
        return false;
      }
      return identical(recv.$1, _ownerOf(decl));
    }
    if (_foreign(m, decl)) {
      return _functions(
        name,
        m,
        receiverOf(m),
      ).any((AstNode f) => identical(f, decl));
    }
    if (decl is! FunctionDeclaration) return true;
    final Expression? target = receiverOf(m);
    return target == null ||
        target is SimpleIdentifier &&
            program.unitOf(m).scope.prefixed.containsKey(target.name);
  }

  Expression? _argumentAt(ArgumentList args, int i, FormalParameter fp) {
    if (fp.isNamed) {
      for (final Argument a in args.arguments) {
        if (a is NamedArgument && a.name.lexeme == fp.name?.lexeme) {
          return a.argumentExpression;
        }
      }
      return null;
    }
    final List<Expression> positional = <Expression>[
      for (final Argument a in args.arguments)
        if (a is! NamedArgument) a.argumentExpression,
    ];
    return i < positional.length ? positional[i] : null;
  }

  /// 调用 / 引用 [name]（接收者 [target]）在 [at] 处能追进去的函数、方法、getter：
  /// - 所在文件里同名的方法（不看接收者）与函数（只认不带接收者的调用）；
  /// - 所在文件没有时：不带接收者的找 import 进来的公开顶层函数；接收者是导入前缀的找
  ///   那个文件的公开顶层函数；接收者是类名（所在文件或 import 进来的）的找它的 static
  ///   方法。
  List<AstNode> _functions(String name, AstNode at, [Expression? target]) {
    final _Unit here = program.unitOf(at);
    final _Unit unit = here.scope;
    final List<_Unit> library = <_Unit>{here, unit, ...unit.parts}.toList();
    final List<AstNode> own = <AstNode>[
      // 带接收者的调用（`xs.add(x)`）不是对本文件顶层 / 局部函数的调用。
      if (target == null)
        for (final _Unit u in library)
          for (final FunctionDeclaration f in u.functions)
            if (f.name.lexeme == name) f,
      // 不带接收者时，方法只在它自己的类 / mixin / extension 体里遮蔽同名函数。
      for (final _Unit u in library)
        for (final MethodDeclaration m in u.methods)
          if (m.name.lexeme == name &&
              (target != null || _encloses(_ownerOf(m), at)))
            m,
    ];
    if (own.isNotEmpty) return own;
    if (target is! SimpleIdentifier?) return const <AstNode>[];
    final _Unit? lib = target == null ? null : unit.prefixed[target.name];
    if (target == null || lib != null) {
      return <AstNode>[
        for (final _Unit u in lib?.exported ?? unit.visible)
          for (final AstNode d in u.topLevel(name, public: true))
            if (d is FunctionDeclaration) d,
      ];
    }
    return <AstNode>[
      for (final ClassDeclaration c in _classes(target.name, at))
        for (final MethodDeclaration m in _all<MethodDeclaration>(c))
          if (m.isStatic && m.name.lexeme == name) m,
    ];
  }

  /// [at] 处能看到的类 [name]：所在库（含 `part`）的，或 import 进来的公开类。
  List<ClassDeclaration> _classes(String name, AstNode at) {
    final _Unit here = program.unitOf(at);
    final _Unit unit = here.scope;
    final Set<_Unit> library = <_Unit>{here, unit, ...unit.parts};
    return <ClassDeclaration>[
      for (final _Unit u in <_Unit>{...library, ...unit.visible})
        for (final AstNode d in u.topLevel(name, public: !library.contains(u)))
          if (d is ClassDeclaration) d,
    ];
  }

  /// [owner]（类 / mixin / extension 声明）的体包着 [at]。
  static bool _encloses(AstNode? owner, AstNode at) {
    if (owner == null) return false;
    for (AstNode? p = at; p != null; p = p.parent) {
      if (identical(p, owner)) return true;
    }
    return false;
  }

  /// 调用 / 读取成员 [name]（接收者 [target]，在 [at] 处）能追进去的声明，各带进它时的
  /// 绑定（在 [bound] 上追加）：
  /// - 先按 [_functions]（[getter] 时只取 getter）；
  /// - 没有的、带接收者的，再找程序里（所在文件与 import 进来的文件）类 / mixin /
  ///   extension 的实例方法（[getter] 时是实例 getter）。接收者追得到构造调用的只取那个类
  ///   的成员；
  /// - 进类的实例成员时，接收者是那个类的构造调用的，把构造器绑到那一处实参（字段只取
  ///   那一处构造的来源）；进 extension 成员时，把 extension 绑到接收者（`this`）。
  ///
  /// 解析不到声明的（SDK 的 `String` / `List` 方法等）返回空表，由调用方按内容随 target 走。
  List<(AstNode, _Bound)> _callees(
    String name,
    AstNode at,
    Expression? target,
    _Bound bound, {
    required bool getter,
  }) {
    final (ClassDeclaration, ConstructorDeclaration?, ArgumentList)? recv =
        target == null ? null : _construction(target, bound, 0);
    List<AstNode> found = <AstNode>[
      for (final AstNode f in _functions(name, at, target))
        if (!getter || _isGetter(f)) f,
    ];
    if (found.isEmpty && target != null) {
      final _Unit unit = program.unitOf(at);
      found = <AstNode>[
        for (final _Unit u in <_Unit>{unit, ...unit.visible})
          if (identical(u, unit) || !name.startsWith('_'))
            for (final MethodDeclaration m in u.methods)
              if (!m.isStatic &&
                  m.name.lexeme == name &&
                  (getter ? m.isGetter : !m.isGetter && !m.isSetter) &&
                  (recv == null || identical(_ownerOf(m), recv.$1)))
                m,
      ];
    }
    return <(AstNode, _Bound)>[
      for (final AstNode f in found)
        (
          f,
          <AstNode, AstNode>{
            ...bound,
            if (_ownerOf(f) case final ExtensionDeclaration ext
                when target != null)
              ext: target,
            if (recv case (
              final ClassDeclaration cls,
              final ConstructorDeclaration ctor,
              final ArgumentList args,
            ) when identical(_ownerOf(f), cls))
              ctor: args,
          },
        ),
    ];
  }

  /// [e] 追得到的构造调用：`C(…)` / `new C(…)` / `C.named(…)`，或初值唯一且是构造调用的
  /// 变量。返回（类、被调的构造器（隐式构造器为 null）、实参）；追不到或类不唯一返回 null。
  (ClassDeclaration, ConstructorDeclaration?, ArgumentList)? _construction(
    Expression e,
    _Bound bound,
    int depth,
  ) {
    if (depth > 4) return null;
    final Expression x = e.unParenthesized;
    final Expression? chainTarget = chainReceiverOf(x);
    final (String, String?, ArgumentList)? call = switch (x) {
      InstanceCreationExpression(:final ConstructorName constructorName) => (
        constructorName.type.name.lexeme,
        constructorName.name?.name,
        x.argumentList,
      ),
      MethodInvocation(realTarget: null) => (
        x.methodName.name,
        null,
        x.argumentList,
      ),
      // `C.named(…)`：选择子链上一环（[chainReceiverOf]）是类名。级联段 `C..named(…)`
      // 是对 `C` 求值后调 `named`，不是具名构造。
      MethodInvocation() when chainTarget is SimpleIdentifier => (
        chainTarget.name,
        x.methodName.name,
        x.argumentList,
      ),
      _ => null,
    };
    if (call == null) {
      if (x is! SimpleIdentifier) return null;
      final List<Expression> defs = <Expression>[
        for (final AstNode d in _definitions(x.name, x, bound))
          if (d is Expression) d,
      ];
      return defs.length == 1
          ? _construction(defs.single, bound, depth + 1)
          : null;
    }
    final (String cls, String? ctor, ArgumentList args) = call;
    final List<ClassDeclaration> classes = _classes(cls, x);
    if (classes.length != 1) return null;
    final ConstructorDeclaration? c = _all<ConstructorDeclaration>(
      classes.single,
    ).where((ConstructorDeclaration c) => c.name?.lexeme == ctor).firstOrNull;
    if (ctor != null && c == null) return null;
    return (classes.single, c, args);
  }

  /// [n] 所在的类 / mixin / enum / extension 声明；不在其中返回 null。
  static AstNode? _ownerOf(AstNode n) {
    for (AstNode? p = n.parent; p != null; p = p.parent) {
      if (p is ClassDeclaration ||
          p is MixinDeclaration ||
          p is EnumDeclaration ||
          p is ExtensionDeclaration ||
          p is ExtensionTypeDeclaration) {
        return p;
      }
    }
    return null;
  }

  /// extension 成员里的 `this`（[t]）：绑到了接收者的取接收者；没绑到（从别处进来的）
  /// 返回 null。不在 extension 里的 `this` 不追（类的 `this.x` 由字段的来源收）。
  AstNode? _thisReceiver(ThisExpression t, _Bound bound) {
    final AstNode? owner = _ownerOf(t);
    return owner is ExtensionDeclaration ? bound[owner] : null;
  }

  /// `X.name`（[p]）的定义：X 是导入前缀时取那个文件的公开顶层变量初值与 getter 返回值；
  /// X 是类名时取它 static 字段的初值与 static getter 的返回值。
  List<AstNode> _memberDefinitions(PrefixedIdentifier p) {
    final String name = p.identifier.name;
    final _Unit? lib = program.unitOf(p).prefixed[p.prefix.name];
    if (lib != null) {
      return <AstNode>[
        for (final _Unit u in lib.exported)
          for (final AstNode d in u.topLevel(name, public: true))
            ...switch (d) {
              VariableDeclaration(:final Expression initializer?) => <AstNode>[
                initializer,
              ],
              FunctionDeclaration() when d.isGetter => _returnsOf(d),
              _ => const <AstNode>[],
            },
      ];
    }
    return <AstNode>[
      for (final ClassDeclaration c in _classes(p.prefix.name, p)) ...<AstNode>[
        for (final FieldDeclaration f in _all<FieldDeclaration>(c))
          if (f.isStatic)
            for (final VariableDeclaration v in f.fields.variables)
              if (v.name.lexeme == name) ?v.initializer,
        for (final MethodDeclaration m in _all<MethodDeclaration>(c))
          if (m.isStatic && m.isGetter && m.name.lexeme == name)
            ..._returnsOf(m),
      ],
    ];
  }

  /// 函数 [f] 的返回值表达式（箭头体，或块体里各条 `return` 的表达式，不含闭包里的
  /// `return`）：数据流只沿返回值走，不把函数体里别的字面量当成来源。
  List<AstNode> _returnsOf(AstNode f) {
    final FunctionBody body = f is FunctionDeclaration
        ? f.functionExpression.body
        : (f as MethodDeclaration).body;
    if (body is ExpressionFunctionBody) return <AstNode>[body.expression];
    return <AstNode>[
      for (final ReturnStatement r in _all<ReturnStatement>(body))
        if (r.expression != null && _enclosingFunctionBody(r) == body)
          r.expression!,
    ];
  }

  FunctionBody? _enclosingFunctionBody(AstNode n) {
    for (AstNode? p = n.parent; p != null; p = p.parent) {
      if (p is FunctionBody) return p;
    }
    return null;
  }

  /// [subject] 是 Dart 源码文本（判法见文件头）。
  bool isDartSource(Expression subject, _Bound bound) {
    final _Origin o = _Origin();
    _source(subject, bound, 0, o);
    if (o.paths.any(_dartPath.hasMatch)) return true;
    if (o.unknown) return true;
    if (o.paths.any(_otherPath.hasMatch)) return false;
    return o.opaque;
  }

  /// 按「文本」追 [n] 的来源：读文件的调用记下路径（[_path]）并记为 opaque；追得进去的
  /// 函数（本文件或 import 进来的）带着本调用点的实参走进函数体；追不进去的函数 / 方法
  /// 记为 opaque、实参里的路径照记。
  void _source(AstNode n, _Bound bound, int depth, _Origin o) {
    if (depth > 12 || !o.seen.add((n, bound.length, false))) return;
    _guardPaths(n, o);
    for (final SimpleIdentifier id in _all<SimpleIdentifier>(n)) {
      final AstNode? parent = id.parent;
      if (parent is MethodInvocation && identical(parent.methodName, id)) {
        if (_reads.contains(id.name)) {
          o.opaque = true;
          final Expression? receiver = receiverOf(parent);
          if (receiver != null) {
            _path(receiver, bound, depth + 1, o, read: true);
          }
          continue;
        }
        final List<(AstNode, _Bound)> fns = _callees(
          id.name,
          parent,
          receiverOf(parent),
          bound,
          getter: false,
        );
        for (final (AstNode f, _Bound b) in fns) {
          for (final AstNode r in _returnsOf(f)) {
            _source(
              r,
              <AstNode, AstNode>{...b, f: parent.argumentList},
              depth + 1,
              o,
            );
          }
        }
        if (fns.isNotEmpty) continue;
        // 调的是局部变量里的闭包（`final load = () => …; load()`）：追那个闭包。
        if (isBareCall(parent)) {
          final List<AstNode> closures = _definitions(id.name, id, bound);
          for (final AstNode d in closures) {
            _source(d, bound, depth + 1, o);
          }
          if (closures.isNotEmpty) continue;
        }
        if (_isExternalReceiver(receiverOf(parent), bound)) {
          // 追不进去的函数 / 外部类型或对象的方法（`package:` / SDK 导入、外部类型的
          // `SourceReader.read(…)`）：结果随实参走——实参里的标识符由本循环逐个追，实参
          // 里的路径字面量（`readRepoFile('lib/x.dart')`）照记。本身不算 opaque：test/ 导入
          // 的 `package:` 库里没有读 Dart 源码的函数（会读的 `fushi_lints` 不被 test/ 导入），
          // 产品代码里同名的多是拼 CSS / JS / 协议报文的生成函数（`buildCss(...)`）。
          // target 是追得到的值的（`src.replaceAll(…)`、`lines.map(…)`），结果取决于
          // target，target 作为标识符另外追，实参不当路径。
          for (final Argument a in parent.argumentList.arguments) {
            _path(a.argumentExpression, bound, depth + 1, o);
          }
        }
        continue;
      }
      if (_memberValues(id, bound) case final List<(AstNode, _Bound)> values) {
        for (final (AstNode v, _Bound b) in values) {
          _source(v, b, depth + 1, o);
        }
        continue;
      }
      if (_isMemberName(id)) continue;
      for (final AstNode d in _definitions(id.name, id, bound)) {
        if (d is FormalParameter) {
          o.opaque = true;
          if (_unknownParams.containsKey(d)) o.unknown = true;
        } else {
          _source(d, bound, depth + 1, o);
        }
      }
      for (final AstNode f in _functions(id.name, id)) {
        if (!_isGetter(f)) continue;
        for (final AstNode r in _returnsOf(f)) {
          _source(r, bound, depth + 1, o);
        }
      }
    }
    // extension 成员里的 `this` 是接收者；没绑到接收者的按「来源未知」算。
    for (final ThisExpression t in _all<ThisExpression>(n)) {
      if (_ownerOf(t) is! ExtensionDeclaration) continue;
      final AstNode? receiver = _thisReceiver(t, bound);
      if (receiver == null) {
        o.opaque = true;
      } else {
        _source(receiver, bound, depth + 1, o);
      }
    }
  }

  /// 成员读取 `x.name` / `X.name` 的名字 [id] 的取值来源（各带绑定）：导入前缀的顶层
  /// 变量 / getter 与类的 static 成员（[_memberDefinitions]），否则程序里的实例 getter /
  /// extension getter 的返回值（[_callees]）。[id] 不是成员读取的名字时返回 null；追不到
  /// 声明时返回空表（按内容随 target 走，target 作为标识符另外追）。
  List<(AstNode, _Bound)>? _memberValues(SimpleIdentifier id, _Bound bound) {
    final AstNode? parent = id.parent;
    final Expression? target = switch (parent) {
      PrefixedIdentifier() when identical(parent.identifier, id) =>
        parent.prefix,
      PropertyAccess() when identical(parent.propertyName, id) =>
        parent.realTarget,
      _ => null,
    };
    if (target == null) return null;
    if (parent is PrefixedIdentifier) {
      final List<AstNode> defs = _memberDefinitions(parent);
      if (defs.isNotEmpty) {
        return <(AstNode, _Bound)>[for (final AstNode d in defs) (d, bound)];
      }
    }
    return <(AstNode, _Bound)>[
      for (final (AstNode f, _Bound b) in _callees(
        id.name,
        id,
        target,
        bound,
        getter: true,
      ))
        for (final AstNode r in _returnsOf(f)) (r, b),
    ];
  }

  /// [n] 外层 `if` / `?:` 的 then 分支条件里的扩展名过滤（`if (name.endsWith('.pbxproj'))`）：
  /// 过滤用的字面量记成候选路径，与 for-in 循环体里的过滤同一口径。
  static void _guardPaths(AstNode n, _Origin o) {
    AstNode child = n;
    for (AstNode? p = n.parent; p != null; child = p, p = p.parent) {
      final Expression? condition = switch (p) {
        IfStatement() when identical(child, p.thenStatement) => p.expression,
        IfElement() when identical(child, p.thenElement) => p.expression,
        ConditionalExpression() when identical(child, p.thenExpression) =>
          p.condition,
        _ => null,
      };
      if (condition == null) continue;
      for (final MethodInvocation m in _all<MethodInvocation>(condition)) {
        if (m.methodName.name != 'endsWith') continue;
        for (final StringLiteral s in _all<StringLiteral>(m.argumentList)) {
          if (s is SimpleStringLiteral) o.paths.add(s.value);
        }
      }
    }
  }

  /// 按「路径」追 [n]：来源里的字符串字面量都记成候选路径。
  ///
  /// [read] 为真时追的是被读文件的路径：路径经过来源判不了的形参，读出来的内容同样判不了
  /// （[_Origin.unknown]）。外部调用的实参（[read] 为假）只是顺带记路径，不在此列。
  void _path(
    AstNode n,
    _Bound bound,
    int depth,
    _Origin o, {
    bool read = false,
  }) {
    if (depth > 12 || !o.seen.add((n, bound.length, true))) return;
    for (final StringLiteral s in _all<StringLiteral>(n)) {
      if (s is SimpleStringLiteral) o.paths.add(s.value);
      if (s is StringInterpolation) {
        for (final InterpolationElement e in s.elements) {
          if (e is InterpolationString) o.paths.add(e.value);
        }
      }
    }
    for (final SimpleIdentifier id in _all<SimpleIdentifier>(n)) {
      final AstNode? parent = id.parent;
      if (parent is MethodInvocation && identical(parent.methodName, id)) {
        for (final (AstNode f, _Bound b) in _callees(
          id.name,
          parent,
          receiverOf(parent),
          bound,
          getter: false,
        )) {
          for (final AstNode r in _returnsOf(f)) {
            _path(
              r,
              <AstNode, AstNode>{...b, f: parent.argumentList},
              depth + 1,
              o,
              read: read,
            );
          }
        }
        continue;
      }
      if (_memberValues(id, bound) case final List<(AstNode, _Bound)> values) {
        for (final (AstNode v, _Bound b) in values) {
          _path(v, b, depth + 1, o, read: read);
        }
        continue;
      }
      if (_isMemberName(id)) continue;
      for (final AstNode d in _definitions(id.name, id, bound)) {
        if (d is! FormalParameter) {
          _path(d, bound, depth + 1, o, read: read);
        } else if (read && _unknownParams.containsKey(d)) {
          o.unknown = true;
        }
      }
      for (final AstNode f in _functions(id.name, id)) {
        if (!_isGetter(f)) continue;
        for (final AstNode r in _returnsOf(f)) {
          _path(r, bound, depth + 1, o, read: read);
        }
      }
    }
    for (final ThisExpression t in _all<ThisExpression>(n)) {
      final AstNode? receiver = _thisReceiver(t, bound);
      if (receiver != null) _path(receiver, bound, depth + 1, o, read: read);
    }
  }

  /// [target] 是外部的接收者：没有 target（顶层 / 外部函数），或是追不到定义的名字
  /// （外部类型 `SourceReader.read`、导入的对象、导入前缀）。
  bool _isExternalReceiver(Expression? target, _Bound bound) =>
      target == null ||
      target is SimpleIdentifier &&
          _definitions(target.name, target, bound).isEmpty &&
          _functions(target.name, target).isEmpty;

  bool _isMemberName(SimpleIdentifier id) {
    final AstNode? parent = id.parent;
    return parent is PropertyAccess && identical(parent.propertyName, id) ||
        parent is PrefixedIdentifier && identical(parent.identifier, id) ||
        parent is Label;
  }

  bool _isGetter(AstNode f) =>
      f is MethodDeclaration && f.isGetter ||
      f is FunctionDeclaration && f.isGetter;

  /// [re] 可能的 pattern 文本；追不到正则对象的返回 null。
  List<String>? patternsOf(Expression re, _Bound bound) {
    final List<String> out = <String>[];
    bool resolved = false;
    void walk(Expression e, _Bound bound, int depth) {
      if (depth > 10) return;
      final Expression x = e.unParenthesized;
      final ArgumentList? args = switch (x) {
        InstanceCreationExpression(
          constructorName: ConstructorName(type: NamedType(:final name)),
        )
            when name.lexeme == 'RegExp' =>
          x.argumentList,
        MethodInvocation(
          realTarget: null,
          methodName: SimpleIdentifier(:final name),
        )
            when name == 'RegExp' =>
          x.argumentList,
        _ => null,
      };
      if (args != null && args.arguments.isNotEmpty) {
        resolved = true;
        out.addAll(_strings(args.arguments.first.argumentExpression, bound, 0));
      } else if (x is StringLiteral) {
        // 拿字符串当 Pattern（`'a'.allMatches(s)`、`s.splitMapJoin(',', …)`）：没有组。
        resolved = true;
      } else if (x is SimpleIdentifier) {
        for (final AstNode d in _definitions(x.name, x, bound)) {
          if (d is Expression) walk(d, bound, depth + 1);
        }
        for (final AstNode f in _functions(x.name, x)) {
          if (!_isGetter(f)) continue;
          for (final AstNode r in _returnsOf(f)) {
            if (r is Expression) walk(r, bound, depth + 1);
          }
        }
      } else if (x is PrefixedIdentifier) {
        // 类的 static 成员 / 带前缀导入的顶层变量（`_P.re`、`h.re`）。
        for (final AstNode d in _memberDefinitions(x)) {
          if (d is Expression) walk(d, bound, depth + 1);
        }
      } else if (x is MethodInvocation) {
        // 返回正则的函数（`RegExp _re(String k) => RegExp(…)`）：带着本调用点的实参走进去。
        for (final AstNode f in _functions(
          x.methodName.name,
          x,
          receiverOf(x),
        )) {
          for (final AstNode r in _returnsOf(f)) {
            if (r is Expression) {
              walk(r, <AstNode, AstNode>{
                ...bound,
                f: x.argumentList,
              }, depth + 1);
            }
          }
        }
      } else if (x is ConditionalExpression) {
        walk(x.thenExpression, bound, depth + 1);
        walk(x.elseExpression, bound, depth + 1);
      } else if (x is TypedLiteral) {
        // 正则装在集合里、for-in 逐个取（`for (final RegExp p in <RegExp>[_a, _b])`）：
        // 循环变量的定义是迭代对象，元素逐个追。
        final Iterable<CollectionElement> elements = switch (x) {
          ListLiteral() => x.elements,
          SetOrMapLiteral() => x.elements,
        };
        for (final CollectionElement el in elements) {
          if (el is Expression) walk(el, bound, depth + 1);
          if (el is MapLiteralEntry) walk(el.value, bound, depth + 1);
        }
      }
    }

    walk(re, bound, 0);
    return resolved ? out : null;
  }

  /// 字符串表达式 [e] 可能的取值（最多 32 种）。
  ///
  /// 能证明不含组的片段原样给出：字符串字面量、整数字面量、`RegExp.escape(x)`（文本按
  /// 源码转义后留着，括号不当成组）。集合按元素取（for-in 的循环变量、`xs.join(…)`、
  /// `m['k']`、`m.entries` 的 `.key` / `.value`、`m.forEach((k, v) …)`，[part] 选 map 的
  /// 键或值），正则对象的 `.pattern` 取它的 pattern。其余追不到的片段标上 [_unknown]
  /// （可能含组），与整个正则对象追不到时同一口径。
  List<String> _strings(
    Expression e,
    _Bound bound,
    int depth, [
    _Part part = _Part.all,
  ]) {
    final Expression x = e.unParenthesized;
    String opaque() => _unknown + RegExp.escape('\${${x.toSource()}}');
    List<String> cap(Iterable<String> values) {
      final List<String> all = values.toList();
      if (all.isEmpty) return <String>[opaque()];
      final List<String> kept = all.take(32).toList();
      // 截断不丢「可能含组」：被截掉的里有 [_unknown]，留下的里也要有。
      if (!kept.any((String s) => s.contains(_unknown)) &&
          all.any((String s) => s.contains(_unknown))) {
        kept.add(_unknown);
      }
      return kept;
    }

    if (depth > 16) return <String>[opaque()];
    List<String> sub(Expression y, [_Part p = _Part.all]) =>
        _strings(y, bound, depth + 1, p);
    List<String> product(List<String> a, List<String> b) => cap(<String>[
      for (final String l in a)
        for (final String r in b) l + r,
    ]);
    // 集合元素（map 按 [part] 取键 / 值）；空集合没有取值。
    List<String> elements(Iterable<CollectionElement> els) => els.isEmpty
        ? <String>[]
        : cap(<String>[
            for (final CollectionElement el in els)
              ...switch (el) {
                Expression() => sub(el),
                MapLiteralEntry() => <String>[
                  if (part != _Part.vals) ...sub(el.key),
                  if (part != _Part.keys) ...sub(el.value),
                ],
                SpreadElement() => sub(el.expression, part),
                IfElement() => elements(<CollectionElement>[
                  el.thenElement,
                  ?el.elseElement,
                ]),
                ForElement() => elements(<CollectionElement>[el.body]),
                _ => <String>[opaque()],
              },
          ]);
    // `x.<member>`：map / entry 的键值、正则对象的 pattern；别的追不到。
    List<String>? member(Expression target, String name) => switch (name) {
      'pattern' => patternsOf(target, bound) ?? <String>[opaque()],
      'key' || 'keys' => sub(target, _Part.keys),
      'value' || 'values' => sub(target, _Part.vals),
      'entries' => sub(target, part),
      _ => null,
    };
    return switch (x) {
      SimpleStringLiteral() => <String>[x.value],
      IntegerLiteral() => <String>[x.literal.lexeme],
      StringInterpolation() => x.elements.fold(
        <String>[''],
        (List<String> acc, InterpolationElement el) => product(
          acc,
          el is InterpolationExpression
              ? sub(el.expression)
              : <String>[(el as InterpolationString).value],
        ),
      ),
      AdjacentStrings() => x.strings.fold(<String>[
        '',
      ], (List<String> acc, StringLiteral s) => product(acc, sub(s))),
      BinaryExpression() when x.operator.lexeme == '+' => product(
        sub(x.leftOperand),
        sub(x.rightOperand),
      ),
      BinaryExpression() when x.operator.lexeme == '??' => cap(<String>[
        ...sub(x.leftOperand, part),
        ...sub(x.rightOperand, part),
      ]),
      ConditionalExpression() => cap(<String>[
        ...sub(x.thenExpression, part),
        ...sub(x.elseExpression, part),
      ]),
      PostfixExpression() when x.operator.lexeme == '!' => sub(x.operand, part),
      IndexExpression(:final Expression realTarget) => sub(
        realTarget,
        _Part.vals,
      ),
      ListLiteral() => elements(x.elements),
      SetOrMapLiteral() => elements(x.elements),
      SimpleIdentifier() => cap(<String>[
        for (final AstNode d in _definitions(x.name, x, bound))
          // for-in 循环体里的扩展名过滤（`endsWith`）只是路径来源，不是取值。
          if (d is Expression &&
              !(d is MethodInvocation && d.methodName.name == 'endsWith'))
            ...sub(d, _forEachPart(d, x.name) ?? part),
        for (final AstNode f in _functions(x.name, x))
          if (_isGetter(f))
            for (final AstNode r in _returnsOf(f))
              if (r is Expression) ...sub(r, part),
      ]),
      // 类的 static 常量 / 带前缀导入的顶层常量（`_P.decl`），否则按成员名取。
      PrefixedIdentifier() =>
        _memberDefinitions(x).isNotEmpty
            ? cap(<String>[
                for (final AstNode d in _memberDefinitions(x))
                  if (d is Expression) ...sub(d, part),
              ])
            : member(x.prefix, x.identifier.name) ?? <String>[opaque()],
      PropertyAccess(:final Expression realTarget) =>
        member(realTarget, x.propertyName.name) ?? <String>[opaque()],
      // `RegExp.escape(x)`：结果是转义过的字面文本，不含组。
      MethodInvocation(methodName: SimpleIdentifier(name: 'escape'))
          when switch (chainReceiverOf(x)) {
            SimpleIdentifier(name: 'RegExp') => true,
            _ => false,
          } =>
        <String>[RegExp.escape('\${${x.argumentList.toSource()}}')],
      // 截取 / 去空白 / 改大小写：结果里的字符都出自原串，原串没有 `(` 就不可能有组。
      MethodInvocation(
        methodName: SimpleIdentifier(
          name: 'substring' ||
              'trim' ||
              'trimLeft' ||
              'trimRight' ||
              'toLowerCase' ||
              'toUpperCase',
        ),
        realTarget: final Expression target?,
      ) =>
        () {
          final List<String> from = sub(target);
          return from.any((String v) => v.contains('(') || v.contains(_unknown))
              ? <String>[opaque()]
              : from;
        }(),
      // 字符串替换：接收者、被替换串、替换串都是已知字符串时照算一遍；被替换的是正则
      // （`replaceAll(RegExp(…), …)`）或任一侧追不到，按追不到算。
      MethodInvocation(
        methodName: SimpleIdentifier(name: 'replaceAll' || 'replaceFirst'),
        realTarget: final Expression target?,
      )
          when x.argumentList.arguments.length == 2 =>
        () {
          final Expression from =
              x.argumentList.arguments[0].argumentExpression;
          final Expression to = x.argumentList.arguments[1].argumentExpression;
          final List<String> ts = sub(target);
          final List<String> fs = sub(from);
          final List<String> rs = sub(to);
          if (<String>[
            ...ts,
            ...fs,
            ...rs,
          ].any((String v) => v.contains(_unknown))) {
            return <String>[opaque()];
          }
          return cap(<String>[
            for (final String t in ts)
              for (final String f in fs)
                for (final String r in rs)
                  x.methodName.name == 'replaceAll'
                      ? t.replaceAll(f, r)
                      : t.replaceFirst(f, r),
          ]);
        }(),
      // 集合拼成一段：元素间隔着分隔符（分隔符取第一种取值）。
      MethodInvocation(methodName: SimpleIdentifier(name: 'join')) => () {
        final Expression? target = x.realTarget;
        if (target == null) return <String>[opaque()];
        final List<Argument> args = x.argumentList.arguments;
        final String sep = args.isEmpty
            ? ''
            : sub(args.first.argumentExpression).first;
        return <String>[sub(target).join(sep)];
      }(),
      // 拼 pattern 的函数（`_pat('label')`）：带着本调用点的实参走进返回值。
      MethodInvocation() => cap(<String>[
        for (final AstNode f in _functions(x.methodName.name, x, receiverOf(x)))
          for (final AstNode r in _returnsOf(f))
            if (r is Expression)
              ..._strings(r, <AstNode, AstNode>{
                ...bound,
                f: x.argumentList,
              }, depth + 1),
      ]),
      _ => <String>[opaque()],
    };
  }

  /// [d] 是 `m.forEach((k, v) …)` 的接收者、[name] 是那个闭包的形参时，按形参位置取
  /// map 的键（第 1 个）或值（第 2 个）；其余返回 null。
  static _Part? _forEachPart(AstNode d, String name) {
    final AstNode? call = d.parent;
    if (call is! MethodInvocation ||
        call.methodName.name != 'forEach' ||
        !identical(call.realTarget, d)) {
      return null;
    }
    for (final Argument a in call.argumentList.arguments) {
      final NodeList<FormalParameter>? ps = switch (a.argumentExpression) {
        FunctionExpression(:final FormalParameterList parameters?) =>
          parameters.parameters,
        _ => null,
      };
      if (ps == null || ps.length != 2) continue;
      if (ps[0].name?.lexeme == name) return _Part.keys;
      if (ps[1].name?.lexeme == name) return _Part.vals;
    }
    return null;
  }
}

/// map 取值时取哪一侧：键、值，或两侧都算（不知道取哪侧时）。
enum _Part { all, keys, vals }

/// 正则原文切成词元：转义（`\x`）、字符类（`[...]`，含 `[^...]`）、其余单字符。
/// 括号配对、「锚点后是不是捕获组」都在词元上判，转义的 `\(` 与字符类里的 `(` / `)`
/// 不会被当成组边界。
List<String> regexTokens(String pattern) {
  final List<String> tokens = <String>[];
  int i = 0;
  while (i < pattern.length) {
    final String c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      tokens.add(pattern.substring(i, i + 2));
      i += 2;
    } else if (c == '[') {
      int j = i + 1;
      if (j < pattern.length && pattern[j] == '^') j++;
      while (j < pattern.length && pattern[j] != ']') {
        if (pattern[j] == r'\') j++;
        j++;
      }
      final int end = j < pattern.length ? j + 1 : pattern.length;
      tokens.add(pattern.substring(i, end));
      i = end;
    } else {
      tokens.add(c);
      i++;
    }
  }
  return tokens;
}

/// [pattern] 里有捕获组（`(` 不跟 `?`，或命名组 `(?<name>`）。
bool hasCaptureGroup(String pattern) {
  final List<String> t = regexTokens(pattern);
  for (int i = 0; i < t.length; i++) {
    if (t[i] != '(') continue;
    if (i + 1 >= t.length || t[i + 1] != '?') return true;
    if (i + 3 < t.length &&
        t[i + 2] == '<' &&
        RegExp('[A-Za-z]').hasMatch(t[i + 3])) {
      return true;
    }
  }
  return false;
}

/// 空白词元。
const Set<String> _spaceTokens = <String>{' ', r'\s', r'\n', r'\t', r'\r'};

/// 锚点与捕获组之间允许隔开的词元（后面可带 `* + ?` 量词）：空白、引号，以及值表达式
/// 开头的前缀运算符 / 左括号。`=\s*'(...)'` 抠的是字符串初值，`label:\s*!\((...)\)`、
/// `tables:\s*\[(...)\]` 抠的是命名实参取值里的表达式 / 列表元素，同样是值。
const Set<String> _gapTokens = <String>{
  ..._spaceTokens,
  "'",
  '"',
  r"\'",
  r'\"',
  '!',
  '-',
  '~',
  r'\(',
  r'\[',
};

const Set<String> _quantifiers = <String>{'*', '+', '?'};

/// 能跨过空白 / 任意字符的词元：组里有它，组才可能装下一段声明体。
bool _spansText(String token) =>
    token == '.' ||
    token == r'\s' ||
    token == r'\S' ||
    token == r'\n' ||
    (token.startsWith('[') &&
        (token.startsWith('[^') ||
            token.contains(r'\s') ||
            token.contains(r'\n')));

/// 命名实参 / map 键的 `:` 前一个词元：标识符字符、`\w`（及其量词）、引号。
bool _labelEnd(List<String> t, int colon) {
  if (colon == 0) return false;
  String prev = t[colon - 1];
  if (_quantifiers.contains(prev) && colon >= 2) prev = t[colon - 2];
  return prev == r'\w' ||
      prev == "'" ||
      prev == '"' ||
      RegExp(r'^[A-Za-z0-9_]$').hasMatch(prev);
}

/// [pattern] 是「抠值」的写法：锚点（可隔 [_gapTokens]）后紧跟一个捕获组。
///
/// - 初值 / 箭头体：锚点是 `=`（不是 `==` / `<=` / `>=` / `!=` / `(?=` / `(?<=` 里的
///   那个）或 `=>`。`=` 至少一侧挨着空白词元（Dart 声明 `x = v` 两边有空格；
///   `bytes=(\d+)` 这类协议文本 `key=value` 不在此列），`=>` 不要求。组里是什么、组后
///   是不是 `;` 都不管。
/// - 命名实参 / map 键：锚点是前面挨着标识符字符 / `\w` / 引号的 `:`（不是 `(?:` 里的
///   那个），`label:\s*([^,]+)`、`'key':\s*(\d+)` 都算。
/// - 花括号体：锚点是 `\{`（或不构成量词的裸 `{`），但 `${` / `\$(?:\{` 是字符串插值，
///   不是体；组里含能跨空白 / 任意字符的成分（`.`、`\s`、`[^...]`、`[\s\S]`）才算，
///   `\{(\w+)\}` 这种占位符不算。
///
/// 组的边界按词元上的括号配对找。
bool capturesValue(String pattern) {
  final List<String> t = regexTokens(pattern);
  for (int i = 0; i < t.length; i++) {
    final bool brace = t[i] == r'\{' || t[i] == '{';
    final bool eq =
        t[i] == '=' &&
        (i == 0 || !const <String>{'<', '>', '!', '=', '?'}.contains(t[i - 1]));
    final bool label =
        t[i] == ':' &&
        !(i >= 2 && t[i - 1] == '?' && t[i - 2] == '(') &&
        _labelEnd(t, i);
    if (!brace && !eq && !label) continue;
    if (brace) {
      int b = i - 1;
      if (b >= 2 && t[b] == ':' && t[b - 1] == '?' && t[b - 2] == '(') b -= 3;
      if (b >= 0 && (t[b] == r'\$' || t[b] == r'$')) continue;
    }
    int j = i + 1;
    bool arrow = false;
    if (eq && j < t.length && t[j] == '>') {
      arrow = true;
      j++;
      if (j < t.length && t[j] == '?') j++;
    }
    final int gapStart = j;
    while (j < t.length &&
        (_gapTokens.contains(t[j]) ||
            (j > gapStart && _quantifiers.contains(t[j])))) {
      j++;
    }
    // `=` 两侧都没有空白（`bytes=(\d+)`、HTML 属性 `on="(...)"`）是 key=value 文本，
    // 不是 Dart 声明。
    final bool spaceBefore =
        i > 0 &&
        (_spaceTokens.contains(t[i - 1]) ||
            (i > 1 &&
                _quantifiers.contains(t[i - 1]) &&
                _spaceTokens.contains(t[i - 2])));
    final bool spaceAfter = t.sublist(gapStart, j).any(_spaceTokens.contains);
    if (eq && !arrow && !spaceBefore && !spaceAfter) continue;
    if (j >= t.length || t[j] != '(') continue;
    if (j + 1 < t.length && t[j + 1] == '?') continue;
    int depth = 0;
    int k = j;
    for (; k < t.length; k++) {
      if (t[k] == '(') depth++;
      if (t[k] == ')' && --depth == 0) break;
    }
    if (eq || label || t.sublist(j + 1, k).any(_spansText)) return true;
  }
  return false;
}
