// 正则抠 Dart 源码守卫（fushi/test/build/regex_declaration_body_guard_test.dart）的两张表
// ——账本 `regexDartSourceCaptureLedger` 与豁免表 `_notDartSource`——相对基线「只随判据
// 收紧而升」（#4830 第六、七审）。
//
//   cd fushi && dart run tool/test_flow/regex_ledger_monotonic.dart <基线提交> [--head <提交>]
//
// 基线：PR 传 base 分支的提交（github.event.pull_request.base.sha），推 develop / main
// 传推送前的尖端（github.event.before），本机 pre_push_check 传与上游的 merge-base。实际
// 比较点取 `git merge-base <基线> HEAD`：PR 的 HEAD 是合并提交，比的就是 PR 带来的改动；
// push 比的是 before..after（强推时退回两者的共同祖先）。表取提交里的版本
// （`git show`），扫描的是工作树（CI 上就是 HEAD）。要全历史：浅克隆、没有基线提交、
// 基线全 0 一律判红，不放行。
//
// 为什么不在守卫测试里比：守卫跑在 dist worker 的工作树快照与 PR CI 的浅克隆上，拿不到
// 基线；守卫只管「表 == 现状」，这里在 history-guard.yml 的全历史 job 里跑。
//
// 规则：
// 1. HEAD 侧的表按严格形状读（[readLedger] / [readExemptions] 的 strict）：找不到变量、
//    字面量里有展开 / 集合 if / for、键不是单个字符串字面量、值不是整数字面量（豁免表是
//    `(字符串, 整数)` 记录）一律红——表的处数只能是字面量，不能换个写法躲过比较。基线侧
//    宽松读（读不懂的条目跳过）。
// 2. 判据只许收紧、不许放宽：判据闭包（扫描器
//    `fushi/test/helpers/dart_source_regex_scan.dart` 及它相对 import 的全部文件，按语法树
//    取闭包）里有任何文件与基线不同，或表里有上调（新键或处数变大）时，在同一棵树（HEAD）
//    上用基线版与 HEAD 版判据各扫一遍。两版判据各取对应提交的版本放进
//    `fushi/.dart_tool/regex_ledger_monotonic/` 下的临时目录、按同一个包解析运行，全树循环、
//    计数与豁免判定都在判据文件里（regexCapturesUnderTest 等）。
//    - 逐处按类别比（[compareCaptures]）：键是 `文件:行`，每处捕获一个类别，按严格程度
//      已证明 Dart 的值捕获（3）> 判不了来源的值捕获（2）> 非值捕获（1）> 不算捕获（0）。
//      同一行上基线的每处捕获都要在 HEAD 里配到不低于它的一处；配不上的（少数或降级）每处
//      都要对上一条**本脚本核验得过**的「不算捕获」证据，否则判红。证据是判据报的结构化
//      记录（[RegexProof]），带从捕获点到字面量的源节点链；核验是本脚本自己按语法做的
//      （[verifyProof] / [followChain]）：从捕获那一行的用途节点出发逐跳核对——这一跳的名字
//      在当前取值里被引用、引用按词法作用域找到的声明正在报的位置、下一段取值是那处声明的值
//      ——终点是「正则不含捕获组」的那条 `RegExp('…')`（正则本脚本自己解析），或带非 `.dart`
//      扩展名、在报的那一行的字面量。链核对不了、指向不相干的字面量，一律不算。别的类型（纯内存字符串、没有调用点
//      绑定……）判据之外核验不了，一律不算证据。降到 0 以外的降级（已证明 → 判不了、值捕获 →
//      非值捕获）没有可核验的证据类型，一律红。放行的每一处连同证据打印出来供审查。
//    - 上调归因：表的上调只放行有升级依据的部分——HEAD 里配不上基线（新出现）或比所配基线
//      更严的捕获，落进账本类别（1）的按文件、落进可豁免类别（2）的按「文件 ⟂ 正则」计
//      额度（[attributionProblems]）；代码引入的、靠降级挪进来的，判红。
//    判据没动、表也没上调时不扫。
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'git_objects.dart' show gitCommitsHere;

/// 账本所在文件（仓库相对路径）。
const String ledgerFile =
    'fushi/test/build/regex_dart_source_capture_ledger.dart';

/// 豁免表 `_notDartSource` 所在文件（守卫本身，仓库相对路径）。
const String guardFile =
    'fushi/test/build/regex_declaration_body_guard_test.dart';

/// 判据的入口文件（仓库相对路径）；判据是它与它相对 import 的闭包。
const String judgeEntry = 'fushi/test/helpers/dart_source_regex_scan.dart';

/// 一张表读出来的条目与（严格读时）形状问题。
typedef TableRead = ({Map<String, int> table, List<String> problems});

/// 一处捕获的类别（[rank]：3 已证明 Dart 的值捕获、2 判不了来源的值捕获、1 非值捕获）与
/// 候选正则。
typedef CaptureClass = ({int rank, List<String> patterns});

/// 证据里的一段字面量（判据报的，本脚本核验）。
typedef ProofItem = ({
  String text,
  String file,
  int line,
  List<ChainLink?>? chain,
});

/// 源节点链的一跳（判据 `RegexLink` 的 JSON 形状）：名字 [name] 在 [file] 第 [line] 行声明；
/// 形参时 [callFile] / [callLine] 是取实参的调用点 `(` 所在处。null 是判据说不出的一步。
typedef ChainLink = ({
  String name,
  String file,
  int line,
  String callFile,
  int callLine,
});

/// 一个调用点绑定下「不算捕获」的证据（判据 `RegexProof` 的 JSON 形状）。
typedef Proof = ({String kind, List<ProofItem> items});

/// 两版判据各自在同一棵树上扫出来的：两张表形状的计数、逐处捕获的类别（`文件:行` → 该行
/// 各处），HEAD 版另有「不算捕获」的证据（`文件:行` → 该行各处用途 → 各调用点绑定的证据）。
typedef JudgeTally = ({
  Map<String, int> ledger,
  Map<String, int> exemptable,
  Map<String, List<CaptureClass>> captures,
  Map<String, List<List<Proof>>> cleared,
});

/// 捕获的类别：值捕获按是否已证明分 3 / 2，非值捕获 1。
int captureRank({required bool valueCapture, required bool proven}) =>
    valueCapture ? (proven ? 3 : 2) : 1;

/// 账本源码里 `regexDartSourceCaptureLedger` 的条目。[strict] 时形状不对的都记成问题。
TableRead readLedger(String? source, {required bool strict}) {
  final Map<String, int> out = <String, int>{};
  final List<String> problems = <String>[];
  final List<MapLiteralEntry>? entries = _entriesOf(
    source,
    'regexDartSourceCaptureLedger',
    '账本',
    problems,
  );
  for (final MapLiteralEntry e in entries ?? const <MapLiteralEntry>[]) {
    final String? key = _stringKey(e.key);
    final Expression v = e.value;
    if (key == null || v is! IntegerLiteral || v.value == null) {
      problems.add('账本的条目 `${e.toSource()}`：键要是单个字符串字面量、值要是整数字面量');
      continue;
    }
    _put(out, key, v.value!, '账本', problems);
  }
  return (table: out, problems: strict ? problems : const <String>[]);
}

/// 守卫源码里 `_notDartSource` 的「文件 ⟂ 正则 → 处数」。值是 `(语料, 处数)` 记录；宽松读时
/// 旧格式（值只是语料说明字符串）按 1 处算。[strict] 时形状不对的都记成问题。
TableRead readExemptions(String? source, {required bool strict}) {
  final Map<String, int> out = <String, int>{};
  final List<String> problems = <String>[];
  final List<MapLiteralEntry>? files = _entriesOf(
    source,
    '_notDartSource',
    '豁免表',
    problems,
  );
  for (final MapLiteralEntry f in files ?? const <MapLiteralEntry>[]) {
    final String? file = _stringKey(f.key);
    final Expression inner = f.value;
    if (file == null || inner is! SetOrMapLiteral) {
      problems.add('豁免表的条目 `${_short(f)}`：键要是单个字符串字面量、值要是「正则 → (语料, 处数)」的字面量');
      continue;
    }
    for (final CollectionElement p in inner.elements) {
      if (p is! MapLiteralEntry) {
        problems.add('豁免表 $file 里有展开 / 集合 if / for：`${p.toSource()}`');
        continue;
      }
      final String? pattern = _stringKey(p.key);
      final int? count = switch (p.value) {
        RecordLiteral(
          fields: [
            StringLiteral(:final String? stringValue),
            IntegerLiteral(:final int? value),
          ],
        )
            when stringValue != null =>
          value,
        StringLiteral(:final String? stringValue)
            when !strict && stringValue != null =>
          1,
        _ => null,
      };
      if (pattern == null || count == null) {
        problems.add(
          '豁免表 $file 的条目 `${_short(p)}`：键要是单个字符串字面量、值要是'
          '（字符串字面量, 整数字面量）记录',
        );
        continue;
      }
      _put(out, '$file ⟂ $pattern', count, '豁免表', problems);
    }
  }
  return (table: out, problems: strict ? problems : const <String>[]);
}

/// [now] 里比 [was] 大的键 →（基线处数, 现在处数）。
Map<String, (int, int)> raisesOf(Map<String, int> was, Map<String, int> now) =>
    <String, (int, int)>{
      for (final MapEntry<String, int> e in now.entries)
        if (e.value > (was[e.key] ?? 0)) e.key: (was[e.key] ?? 0, e.value),
    };

/// 上调的归因：键 k 最多可以升到「基线处数 + 升级额度」（[allowance]，[compareCaptures]
/// 按逐处升级算出），超出的部分（代码引入的、降级挪进来的）判红。
List<String> attributionProblems({
  required String table,
  required Map<String, (int, int)> raises,
  required Map<String, int> allowance,
}) => <String>[
  for (final MapEntry<String, (int, int)> r in raises.entries)
    if (r.value.$2 > r.value.$1 + (allowance[r.key] ?? 0))
      '$table 的 ${r.key} ${r.value.$1} → ${r.value.$2}：同一棵树上两版判据逐处比，只有 '
          '${allowance[r.key] ?? 0} 处是 HEAD 判据升级出来的（新认出的捕获或类别变严）。'
          '代码引入的正则捕获改走语法树（dart_decl_ast.dart），不许往表里加；降级挪进来的'
          '不算判据收紧',
];

/// 正则原文 [pattern] 有没有捕获组（本脚本自己的解析，不用判据的）：跳过转义与字符类，
/// `(` 不跟 `?` 的、`(?<name>` 命名组算；`(?:` / `(?=` / `(?!` / `(?<=` / `(?<!` 不算。
bool regexHasGroup(String pattern) {
  bool inClass = false;
  for (int i = 0; i < pattern.length; i++) {
    final String c = pattern[i];
    if (c == r'\') {
      i++;
      continue;
    }
    if (inClass) {
      if (c == ']') inClass = false;
      continue;
    }
    if (c == '[') {
      inClass = true;
      if (i + 1 < pattern.length && pattern[i + 1] == '^') i++;
      if (i + 1 < pattern.length && pattern[i + 1] == ']') i++;
      continue;
    }
    if (c != '(') continue;
    if (i + 1 >= pattern.length || pattern[i + 1] != '?') return true;
    if (i + 3 < pattern.length &&
        pattern[i + 2] == '<' &&
        pattern[i + 3] != '=' &&
        pattern[i + 3] != '!') {
      return true;
    }
  }
  return false;
}

/// [text] 是带非 Dart 扩展名的字面量：有 `.扩展名`、没有一个是 `.dart`。
bool nonDartText(String text) {
  final List<String> exts = <String>[
    for (final RegExpMatch m in RegExp(r'\.([A-Za-z0-9_]+)').allMatches(text))
      m.group(1)!.toLowerCase(),
  ];
  return exts.isNotEmpty && !exts.contains('dart');
}

/// 读被扫树（`fushi/` 相对路径）里文件原文的函数；读不到为 null。
typedef SourceOf = String? Function(String file);

/// 被扫树里文件的语法树（按需解析、缓存），本脚本核对证据链用。
class ParsedSources {
  ParsedSources(this.source);

  final SourceOf source;
  final Map<String, CompilationUnit?> _units = <String, CompilationUnit?>{};
  final Map<CompilationUnit, String> _files = <CompilationUnit, String>{};

  CompilationUnit? unit(String file) => _units.putIfAbsent(file, () {
    final String? text = source(file);
    if (text == null) return null;
    final CompilationUnit u = parseString(
      content: text,
      throwIfDiagnostics: false,
    ).unit;
    _files[u] = file;
    return u;
  });

  String fileOf(AstNode n) => _files[n.root] ?? '';

  int lineOf(AstNode inUnit, int offset) =>
      (inUnit.root as CompilationUnit).lineInfo.getLocation(offset).lineNumber;
}

const Set<String> _matchCalls = <String>{
  'firstMatch',
  'allMatches',
  'matchAsPrefix',
};

const Set<String> _mappedMatchCalls = <String>{
  'replaceAllMapped',
  'replaceFirstMapped',
  'splitMapJoin',
};

/// [file] 第 [line] 行上拿正则匹配文本的用途（本脚本自己的认法，与判据口径相同）：文本那一
/// 侧与正则那一侧的节点。
({List<AstNode> text, List<AstNode> regex}) useRegions(
  ParsedSources src,
  String file,
  int line,
) {
  final List<AstNode> text = <AstNode>[];
  final List<AstNode> regex = <AstNode>[];
  final CompilationUnit? u = src.unit(file);
  if (u == null) return (text: text, regex: regex);
  bool at(AstNode n) => src.lineOf(n, n.offset) == line;
  for (final MethodInvocation m in _all<MethodInvocation>(u)) {
    final Expression? target = m.realTarget;
    if (target == null || m.argumentList.arguments.isEmpty || !at(m)) continue;
    final Expression first = m.argumentList.arguments.first.argumentExpression;
    if (_matchCalls.contains(m.methodName.name)) {
      regex.add(target);
      text.add(first);
    } else if (_mappedMatchCalls.contains(m.methodName.name)) {
      regex.add(first);
      text.add(target);
    }
  }
  for (final Expression e in <Expression>[
    ..._all<PrefixedIdentifier>(u),
    ..._all<PropertyAccess>(u),
  ]) {
    final (String name, Expression re) = switch (e) {
      PrefixedIdentifier() => (e.identifier.name, e.prefix),
      PropertyAccess() => (e.propertyName.name, e.realTarget),
      _ => ('', e),
    };
    final AstNode? args = e.parent;
    final AstNode? call = args?.parent;
    if (!_matchCalls.contains(name) || !at(e)) continue;
    if (args is ArgumentList && call is MethodInvocation) {
      final Expression? subject = call.realTarget;
      if (subject == null) continue;
      regex.add(re);
      text.add(subject);
    }
  }
  return (text: text, regex: regex);
}

/// 从 [regions] 出发逐跳核对链 [chain]（不信判据，只按语法）：每一跳的名字在当前区域里被
/// 引用，引用按词法作用域找到的声明正在那一跳报的位置（变量 / 字段、for-in 循环变量、对同一
/// 声明的 `=` 赋值、函数 / 方法、形参 + 报的调用点），下一区域是那处声明的值（初值、迭代
/// 对象、赋值右侧、返回值、调用点上对应的实参）。核对不了返回 null。
List<AstNode>? followChain(
  ParsedSources src,
  List<AstNode> regions,
  List<ChainLink?>? chain,
) {
  if (chain == null) return null;
  List<AstNode> cur = regions;
  for (final ChainLink? l in chain) {
    if (l == null) return null;
    final List<AstNode> next = <AstNode>[];
    for (final AstNode r in cur) {
      for (final SimpleIdentifier ref in _all<SimpleIdentifier>(r)) {
        if (ref.name == l.name) next.addAll(_valuesAt(src, ref, l));
      }
    }
    if (next.isEmpty) return null;
    cur = next;
  }
  return cur;
}

List<AstNode> _valuesAt(ParsedSources src, SimpleIdentifier ref, ChainLink l) {
  bool here(AstNode decl, int offset) =>
      src.fileOf(decl) == l.file && src.lineOf(decl, offset) == l.line;
  final List<AstNode> out = <AstNode>[];
  for (final AstNode d in declarationsOf(src, ref)) {
    switch (d) {
      case VariableDeclaration():
        if (here(d, d.name.offset)) {
          if (d.initializer case final Expression init) out.add(init);
          continue;
        }
        // 对同一声明的 `=` 赋值，左侧在报的那一行。
        final CompilationUnit? u = src.unit(l.file);
        for (final AssignmentExpression a
            in u == null
                ? const <AssignmentExpression>[]
                : _all<AssignmentExpression>(u)) {
          final Expression lhs = a.leftHandSide;
          if (a.operator.lexeme != '=' ||
              lhs is! SimpleIdentifier ||
              lhs.name != l.name ||
              src.lineOf(lhs, lhs.offset) != l.line) {
            continue;
          }
          if (declarationsOf(src, lhs).any((AstNode x) => identical(x, d))) {
            out.add(a.rightHandSide);
          }
        }
      case DeclaredIdentifier(parent: final ForEachPartsWithDeclaration p):
        if (here(d, d.name.offset)) out.add(p.iterable);
      case FunctionDeclaration() || MethodDeclaration():
        final Token name = d is FunctionDeclaration
            ? d.name
            : (d as MethodDeclaration).name;
        if (here(d, name.offset)) out.addAll(_returns(d));
      case FormalParameter():
        final Token? name = d.name;
        if (name == null || !here(d, name.offset)) continue;
        out.addAll(_callArguments(src, d, l));
    }
  }
  return out;
}

List<AstNode> _returns(AstNode f) {
  final FunctionBody body = f is FunctionDeclaration
      ? f.functionExpression.body
      : (f as MethodDeclaration).body;
  if (body is ExpressionFunctionBody) return <AstNode>[body.expression];
  return <AstNode>[
    for (final ReturnStatement r in _all<ReturnStatement>(body))
      if (r.expression != null &&
          identical(r.thisOrAncestorOfType<FunctionBody>(), body))
        r.expression!,
  ];
}

/// 形参 [p] 在 [l] 报的调用点上对应的实参：调用点调的是 [p] 所属的具名函数 / 方法 / 构造器，
/// 命名形参取同名的命名实参，位置形参取同位置的位置实参。
List<AstNode> _callArguments(
  ParsedSources src,
  FormalParameter p,
  ChainLink l,
) {
  final FormalParameterList? list = p
      .thisOrAncestorOfType<FormalParameterList>();
  final AstNode? owner = list?.parent;
  final String? fn = switch (owner) {
    FunctionExpression(parent: final FunctionDeclaration f) => f.name.lexeme,
    MethodDeclaration() => owner.name.lexeme,
    ConstructorDeclaration() =>
      owner.name?.lexeme ?? owner.typeName?.name ?? '',
    _ => null,
  };
  final CompilationUnit? u = src.unit(l.callFile);
  if (fn == null || list == null || u == null) return const <AstNode>[];
  final FormalParameter top = p;
  final int index = list.parameters
      .where((FormalParameter x) => x.isPositional)
      .toList()
      .indexOf(top);
  final List<AstNode> out = <AstNode>[];
  for (final ArgumentList args in _all<ArgumentList>(u)) {
    if (src.lineOf(args, args.offset) != l.callLine) continue;
    final AstNode? call = args.parent;
    final String? called = switch (call) {
      MethodInvocation() => call.methodName.name,
      InstanceCreationExpression() =>
        call.constructorName.name?.name ??
            call.constructorName.type.name.lexeme,
      _ => null,
    };
    if (called != fn) continue;
    final List<Argument> positional = <Argument>[
      for (final Argument a in args.arguments)
        if (a is! NamedArgument) a,
    ];
    for (final Argument a in args.arguments) {
      if (a is NamedArgument &&
          top.isNamed &&
          a.name.lexeme == p.name?.lexeme) {
        out.add(a.argumentExpression);
      }
    }
    if (top.isPositional && index >= 0 && index < positional.length) {
      out.add(positional[index].argumentExpression);
    }
  }
  return out;
}

/// 引用 [ref] 按词法作用域找到的声明（只按语法：块里排在前面的局部变量 / 局部函数、for 的
/// 循环变量、所在函数 / 方法 / 构造器的形参、所在类的字段与方法、本文件顶层，再到不带前缀
/// 相对 import 进来的文件的公开顶层）。带显式接收者的成员（`x.name`、`x.m()`）判不了，空表。
List<AstNode> declarationsOf(ParsedSources src, SimpleIdentifier ref) {
  final String name = ref.name;
  final AstNode? parent = ref.parent;
  if (parent is PrefixedIdentifier && identical(parent.identifier, ref) ||
      parent is PropertyAccess && identical(parent.propertyName, ref) ||
      parent is MethodInvocation &&
          identical(parent.methodName, ref) &&
          parent.realTarget != null &&
          parent.realTarget is! ThisExpression) {
    return const <AstNode>[];
  }
  List<AstNode> params(FormalParameterList? ps) => <AstNode>[
    for (final FormalParameter p in ps?.parameters ?? const <FormalParameter>[])
      if (p.name?.lexeme == name) p,
  ];
  List<AstNode> members(AstNode owner) => <AstNode>[
    for (final VariableDeclaration v in _all<VariableDeclaration>(owner))
      if (v.name.lexeme == name &&
          v.parent?.parent is FieldDeclaration &&
          identical(_ownerOf(v), owner))
        v,
    for (final MethodDeclaration m in _all<MethodDeclaration>(owner))
      if (m.name.lexeme == name && identical(_ownerOf(m), owner)) m,
  ];
  List<AstNode> topLevel(CompilationUnit u, {required bool public}) =>
      <AstNode>[
        if (!public || !name.startsWith('_'))
          for (final CompilationUnitMember d in u.declarations) ...<AstNode>[
            if (d is FunctionDeclaration && d.name.lexeme == name) d,
            if (d is TopLevelVariableDeclaration)
              for (final VariableDeclaration v in d.variables.variables)
                if (v.name.lexeme == name) v,
          ],
      ];
  AstNode child = ref;
  for (AstNode? p = ref.parent; p != null; child = p, p = p.parent) {
    final List<AstNode> found = switch (p) {
      Block() => <AstNode>[
        for (final Statement st in p.statements.takeWhile(
          (Statement st) => !identical(st, child),
        )) ...<AstNode>[
          if (st is VariableDeclarationStatement)
            for (final VariableDeclaration v in st.variables.variables)
              if (v.name.lexeme == name) v,
          if (st is FunctionDeclarationStatement &&
              st.functionDeclaration.name.lexeme == name)
            st.functionDeclaration,
        ],
      ],
      ForStatement(:final ForLoopParts forLoopParts) ||
      ForElement(:final ForLoopParts forLoopParts) => <AstNode>[
        if (forLoopParts is ForEachPartsWithDeclaration &&
            forLoopParts.loopVariable.name.lexeme == name)
          forLoopParts.loopVariable,
        if (forLoopParts is ForPartsWithDeclarations)
          for (final VariableDeclaration v in forLoopParts.variables.variables)
            if (v.name.lexeme == name) v,
      ],
      FunctionExpression() => params(p.parameters),
      MethodDeclaration() => params(p.parameters),
      ConstructorDeclaration() => params(p.parameters),
      ClassDeclaration() ||
      MixinDeclaration() ||
      ExtensionDeclaration() ||
      EnumDeclaration() => members(p),
      CompilationUnit() => topLevel(p, public: false),
      _ => const <AstNode>[],
    };
    if (found.isNotEmpty) return found;
  }
  final CompilationUnit? u = ref.root is CompilationUnit
      ? ref.root as CompilationUnit
      : null;
  final String file = src.fileOf(ref);
  return <AstNode>[
    for (final Directive d in u?.directives ?? const <Directive>[])
      if (d is ImportDirective && d.prefix == null)
        if (d.uri.stringValue case final String uri when !uri.contains(':'))
          if (src.unit(_join(file, uri)) case final CompilationUnit imported)
            ...topLevel(imported, public: true),
  ];
}

AstNode? _ownerOf(AstNode n) {
  for (AstNode? p = n.parent; p != null; p = p.parent) {
    if (p is ClassDeclaration ||
        p is MixinDeclaration ||
        p is ExtensionDeclaration ||
        p is EnumDeclaration) {
      return p;
    }
  }
  return null;
}

/// [regions] 里有没有值为 [text] 的字符串字面量片段（单个字面量，或插值里的字面部分），在
/// [file] 第 [line] 行。
bool _literalIn(
  ParsedSources src,
  List<AstNode> regions,
  String text,
  String file,
  int line,
) {
  bool at(AstNode n) =>
      src.fileOf(n) == file && src.lineOf(n, n.offset) == line;
  for (final AstNode r in regions) {
    for (final StringLiteral s in _all<StringLiteral>(r)) {
      if (s is SimpleStringLiteral && s.value == text && at(s)) return true;
      if (s is StringInterpolation) {
        for (final InterpolationElement e in s.elements) {
          if (e is InterpolationString && e.value == text && at(e)) {
            return true;
          }
        }
      }
    }
  }
  return false;
}

/// 区域 [r] 本身就是 `RegExp('<text>')`。
bool _isRegExpOf(AstNode r, String text) {
  final AstNode x = r is Expression ? r.unParenthesized : r;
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
  if (args == null || args.arguments.isEmpty) return false;
  final Expression first = args.arguments.first.argumentExpression;
  return first is SimpleStringLiteral && first.value == text;
}

/// 判据报的一条证据能不能用来放行（本脚本自己核验，不信判据）。证据要和这处捕获（[file]
/// 第 [line] 行的用途）有关：从用途节点出发按证据带的源节点链逐跳核对（[followChain]）。
/// - `noGroup`：每条候选正则本脚本解析不含捕获组，且链（从用途的正则那一侧出发）的终点
///   就是那条 `RegExp('<正则>')`；
/// - `nonDartLiteral`：每段字面量带非 Dart 扩展名（[nonDartText]），且链（从用途的文本那一
///   侧出发）终点的值里，在它报的文件那一行，确实有这段字面量；
/// - 别的类型（`memory`、`noBinding`……）、没带链或链核对不了的，不算。
bool verifyProof(
  Proof proof,
  String file,
  int line,
  SourceOf source, [
  ParsedSources? parsed,
]) {
  final ParsedSources src = parsed ?? ParsedSources(source);
  if (proof.items.isEmpty) return false;
  final ({List<AstNode> text, List<AstNode> regex}) use = useRegions(
    src,
    file,
    line,
  );
  return switch (proof.kind) {
    'noGroup' => proof.items.every((ProofItem i) {
      if (regexHasGroup(i.text)) return false;
      final List<AstNode>? end = followChain(src, use.regex, i.chain);
      return end != null && end.any((AstNode r) => _isRegExpOf(r, i.text));
    }),
    'nonDartLiteral' => proof.items.every((ProofItem i) {
      if (!nonDartText(i.text) || i.file.isEmpty || i.line <= 0) return false;
      final List<AstNode>? end = followChain(src, use.text, i.chain);
      return end != null && _literalIn(src, end, i.text, i.file, i.line);
    }),
    _ => false,
  };
}

/// 逐处按类别比的结果：[problems] 判红；[released] 有核验过的证据放行（打印供审查）；
/// [ledgerAllowance] / [exemptAllowance] 是升级额度（[attributionProblems]）。
typedef CaptureComparison = ({
  List<String> problems,
  List<String> released,
  Map<String, int> ledgerAllowance,
  Map<String, int> exemptAllowance,
});

/// 同一棵树上两版判据逐处比（键 `文件:行`）：基线每处捕获按类别从高到低，配 HEAD 里不低于
/// 它的最低一处。配不上的里，超出 HEAD 处数的部分是「不再算」，每处要消耗一条核验得过的
/// 「不算捕获」证据（该行的一处用途，各调用点绑定的证据全部核验得过才算一条），不够即红；
/// 其余是降级（同一行处数没少、类别降了），一律红。HEAD 里没配上基线的、
/// 或比所配基线更严的，是升级：落进账本类别（1）的按文件、落进可豁免类别（2）的按
/// 「文件 ⟂ 正则」记额度。
CaptureComparison compareCaptures({
  required Map<String, List<CaptureClass>> base,
  required Map<String, List<CaptureClass>> head,
  required Map<String, List<List<Proof>>> headCleared,
  required SourceOf source,
}) {
  final ParsedSources parsed = ParsedSources(source);
  final List<String> problems = <String>[];
  final List<String> released = <String>[];
  final Map<String, int> ledger = <String, int>{};
  final Map<String, int> exempt = <String, int>{};
  String names(Iterable<CaptureClass> cs) =>
      '[${cs.map((CaptureClass c) => c.rank).join(', ')}]';
  for (final String key in <String>{
    ...base.keys,
    ...head.keys,
  }.toList()..sort()) {
    final String file = key.substring(0, key.lastIndexOf(':'));
    final int line = int.parse(key.substring(key.lastIndexOf(':') + 1));
    final List<CaptureClass> b = <CaptureClass>[...?base[key]]
      ..sort((CaptureClass x, CaptureClass y) => y.rank - x.rank);
    final List<CaptureClass> free = <CaptureClass>[...?head[key]]
      ..sort((CaptureClass x, CaptureClass y) => x.rank - y.rank);
    final List<CaptureClass> unmatched = <CaptureClass>[];
    for (final CaptureClass c in b) {
      final int i = free.indexWhere((CaptureClass h) => h.rank >= c.rank);
      if (i < 0) {
        unmatched.add(c);
        continue;
      }
      final CaptureClass h = free.removeAt(i);
      if (h.rank == 2 && c.rank < 2) {
        for (final String p in h.patterns.toSet()) {
          exempt['$file ⟂ $p'] = (exempt['$file ⟂ $p'] ?? 0) + 1;
        }
      }
    }
    for (final CaptureClass h in free) {
      if (h.rank == 1) ledger[file] = (ledger[file] ?? 0) + 1;
      if (h.rank == 2) {
        for (final String p in h.patterns.toSet()) {
          exempt['$file ⟂ $p'] = (exempt['$file ⟂ $p'] ?? 0) + 1;
        }
      }
    }
    if (unmatched.isEmpty) continue;
    // 配不上的里，超出 HEAD 处数的那几处是「不再算」（可凭证据放行）；其余是同一行处数没少、
    // 类别降了（降级到 0 以外没有可核验的证据类型），一律红。
    final int dropped = (b.length - (head[key]?.length ?? 0)).clamp(
      0,
      b.length,
    );
    if (unmatched.length > dropped) {
      problems.add(
        '$key：基线判据类别 ${names(b)}、HEAD 判据 ${names(head[key] ?? const <CaptureClass>[])}，'
        '${unmatched.length - dropped} 处降级（已证明 → 判不了、值捕获 → 非值捕获……）——判据放宽了。'
        '降级没有判据之外核验得了的证据，判据只许收紧',
      );
      continue;
    }
    final List<List<Proof>> uses = headCleared[key] ?? const <List<Proof>>[];
    final List<String> verified = <String>[
      for (final List<Proof> use in uses)
        if (use.isNotEmpty &&
            use.every((Proof p) => verifyProof(p, file, line, source, parsed)))
          use.map(_describe).join('；'),
    ];
    if (verified.length < unmatched.length) {
      problems.add(
        '$key：基线判据类别 ${names(b)}、HEAD 判据 ${names(head[key] ?? const <CaptureClass>[])}，'
        '${unmatched.length} 处少数或降级（${names(unmatched)}），核验得过的「不算捕获」证据只有 '
        '${verified.length} 条（判据报了 ${uses.length} 条'
        '${uses.isEmpty ? '' : '：${uses.map((List<Proof> u) => u.map(_describe).join('；')).join(' / ')}'}）'
        '——判据放宽了（跳过文件、漏数某类、分类降级）。判据只许收紧；变准要给出本脚本核验'
        '得过的证据（正则不含捕获组、非 Dart 字面量），要降表里的数改被扫的代码（改走语法树，'
        'dart_decl_ast.dart）',
      );
    } else {
      released.add(
        '$key：${unmatched.length} 处不再算捕获，证据 ${verified.take(unmatched.length).join(' / ')}',
      );
    }
  }
  return (
    problems: problems,
    released: released,
    ledgerAllowance: ledger,
    exemptAllowance: exempt,
  );
}

String _describe(Proof p) =>
    '${p.kind}(${p.items.map((ProofItem i) => "'${i.text}'${i.line > 0 ? ' @ ${i.file}:${i.line}' : ''}"
        " 链 ${i.chain == null ? '无' : i.chain!.map((ChainLink? l) => l == null ? '?' : '${l.name}@${l.file}:${l.line}').join(' → ')}").join(', ')})';

List<T> _all<T extends AstNode>(AstNode root) {
  final _Collect<T> v = _Collect<T>();
  root.accept(v);
  return v.found;
}

class _Collect<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

/// 两版判据闭包里不同的文件（新增、删掉或内容变了），按路径排序。
List<String> judgeDiff(Map<String, String> base, Map<String, String> head) =>
    <String>{
      ...base.keys,
      ...head.keys,
    }.where((String p) => base[p] != head[p]).toList()..sort();

void _put(
  Map<String, int> out,
  String key,
  int value,
  String table,
  List<String> problems,
) {
  if (out.containsKey(key)) problems.add('$table 的 $key 出现了不止一次');
  out[key] = value;
}

String _short(AstNode n) {
  final String s = n.toSource();
  return s.length > 120 ? '${s.substring(0, 117)}...' : s;
}

/// 单个字符串字面量（不是相邻拼接、不带插值）的值，否则 null。
String? _stringKey(Expression e) => e is SimpleStringLiteral ? e.value : null;

/// 顶层变量 [variable] 的 map 字面量条目；找不到或字面量里有非条目元素时记问题（返回
/// 能读出的条目，变量缺失为 null）。
List<MapLiteralEntry>? _entriesOf(
  String? source,
  String variable,
  String table,
  List<String> problems,
) {
  if (source == null) {
    problems.add('$table 所在文件不存在');
    return null;
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  for (final CompilationUnitMember d in unit.declarations) {
    if (d is! TopLevelVariableDeclaration) continue;
    for (final VariableDeclaration v in d.variables.variables) {
      if (v.name.lexeme != variable) continue;
      final Expression? init = v.initializer;
      if (init is! SetOrMapLiteral) {
        problems.add('$table 的 $variable 不是 map 字面量');
        return null;
      }
      final List<MapLiteralEntry> out = <MapLiteralEntry>[];
      for (final CollectionElement e in init.elements) {
        if (e is MapLiteralEntry) {
          out.add(e);
        } else {
          problems.add('$table 里有展开 / 集合 if / for：`${_short(e)}`');
        }
      }
      return out;
    }
  }
  problems.add('找不到 $table 的顶层变量 $variable（改名了就把本脚本一起改）');
  return null;
}

/// 判据（[judgeEntry] 及它相对 import / export / part 的文件）在 [show] 读到的那一版里
/// 的全部文件：仓库相对路径 → 原文。
Map<String, String> judgeClosure(String? Function(String path) show) {
  final Map<String, String> out = <String, String>{};
  final List<String> todo = <String>[judgeEntry];
  while (todo.isNotEmpty) {
    final String path = todo.removeLast();
    if (out.containsKey(path)) continue;
    final String? text = show(path);
    if (text == null) throw StateError('判据文件 $path 读不到');
    out[path] = text;
    final CompilationUnit unit = parseString(
      content: text,
      throwIfDiagnostics: false,
    ).unit;
    for (final Directive d in unit.directives) {
      final String? uri = switch (d) {
        UriBasedDirective(:final StringLiteral uri) => uri.stringValue,
        _ => null,
      };
      if (uri == null || uri.contains(':')) continue;
      todo.add(_join(path, uri));
    }
  }
  return out;
}

/// 判据源码缺稳定入口（`regexCapturesUnderTest` 一族，#4830 起）时的提示，带着则为 null。
/// 只在要拿两版判据各扫一遍时查（判据有改动或表有上调）：基线早于 #4830 的分支先合 develop。
/// [evidence]：HEAD 版判据还要能给出结构化证据（`regexClearedProofs`）。
String? staleJudgeProblem(
  String judgeSource, {
  required String label,
  bool evidence = false,
}) {
  final Set<String> names = <String>{
    for (final CompilationUnitMember d in parseString(
      content: judgeSource,
      throwIfDiagnostics: false,
    ).unit.declarations)
      if (d is FunctionDeclaration) d.name.lexeme,
  };
  final List<String> entry = <String>[
    'regexCapturesUnderTest',
    'regexLedgerCounts',
    'regexExemptableCounts',
    if (evidence) 'regexClearedProofs',
  ];
  if (names.containsAll(entry)) return null;
  return '$label 判据没有 ${entry.join(' / ')}（早于 #4830），表里的上调没法归因到判据收紧：'
      '先 `git merge origin/develop` 再推';
}

String _join(String from, String rel) {
  final List<String> parts = from.split('/')..removeLast();
  for (final String seg in rel.split('/')) {
    if (seg == '..') {
      parts.removeLast();
    } else if (seg != '.') {
      parts.add(seg);
    }
  }
  return parts.join('/');
}

const String _tallyMarker = 'REGEX_LEDGER_TALLY ';

/// 驱动：[evidence] 时（HEAD 版判据）连结构化证据一起输出；基线版判据只要带
/// `regexCapturesUnderTest` 一族（逐处类别在驱动里由 `line` / `valueCapture` / `proven` /
/// `patterns` 算，不要求基线带新函数）。
String _driver({required bool evidence}) =>
    '''
import 'dart:convert';
import 'dart:io';

import '$judgeEntry';

Future<void> main(List<String> args) async {
  ${evidence ? 'final Map<String, List<RegexClearance>> cleared = <String, List<RegexClearance>>{};' : ''}
  final Map<String, List<RegexCapture>> found =
      await regexCapturesUnderTest(args.single${evidence ? ', cleared: cleared' : ''});
  final Map<String, List<Object>> captures = <String, List<Object>>{};
  for (final MapEntry<String, List<RegexCapture>> f in found.entries) {
    for (final RegexCapture c in f.value) {
      (captures['\${f.key}:\${c.line}'] ??= <Object>[]).add(<Object>[
        c.valueCapture ? (c.proven ? 3 : 2) : 1,
        c.patterns,
      ]);
    }
  }
  stdout.writeln('$_tallyMarker\${jsonEncode(<String, Object>{
    'ledger': regexLedgerCounts(found),
    'exemptable': regexExemptableCounts(found),
    'captures': captures,
    'cleared': ${evidence ? 'regexClearedProofs(cleared)' : '<String, Object>{}'},
  })}');
}
''';

Future<void> main(List<String> args) async {
  // `--head <提交>`：表与 HEAD 版判据取那个提交（默认 HEAD）；扫描的仍是工作树。只供
  // 不动工作树地核验变异（判据 / 表的改动不改变被扫的 test/ 树时）。
  final int headFlag = args.indexOf('--head');
  final String head = headFlag >= 0 && headFlag + 1 < args.length
      ? args[headFlag + 1]
      : 'HEAD';
  final List<String> positional = <String>[
    for (int i = 0; i < args.length; i++)
      if (i != headFlag && i != headFlag + 1 || headFlag < 0) args[i],
  ];
  if (positional.length != 1 || positional.single.trim().isEmpty) {
    _fail(
      '用法：cd fushi && dart run tool/test_flow/regex_ledger_monotonic.dart <基线提交> '
      '[--head <提交>]（CI：PR 的 base.sha / push 的 before；本机：与上游的 merge-base）',
    );
  }
  final String requested = positional.single.trim();
  if (RegExp(r'^0+$').hasMatch(requested)) {
    _fail(
      '基线是全 0（新建分支的第一次推送）：没有可比的基线，不放行。'
      '先把分支推上去、再走 PR，或给出一个真实的基线提交。',
    );
  }
  final ProcessResult top = _git(<String>[
    'rev-parse',
    '--show-toplevel',
  ], Directory.current.path);
  if (top.exitCode != 0) _fail('不在 git 仓库里：${top.stderr}');
  final String root = '${top.stdout}'.trim();
  // 不加 ^{commit}：完整 SHA 原样返回、不查对象，「在不在」留给 gitCommitsHere。
  final ProcessResult named = _git(<String>[
    'rev-parse',
    '--verify',
    requested,
  ], root);
  final bool known =
      named.exitCode == 0 &&
      gitCommitsHere(root, <String>['${named.stdout}'.trim()]).isNotEmpty;
  final ProcessResult? mb = known
      ? _git(<String>['merge-base', requested, head], root)
      : null;
  if (mb == null || mb.exitCode != 0) {
    final String why = mb != null
        ? '${mb.stderr}'.trim()
        : named.exitCode != 0
        ? '${named.stderr}'.trim()
        : '本地没有这个提交';
    _fail(
      '拿不到基线 $requested 与 HEAD 的共同祖先（$why）。'
      '这道检查要全历史：先 `git fetch origin develop`；浅克隆先补全历史'
      '（CI 的 checkout 要 fetch-depth: 0）。',
    );
  }
  final String base = '${mb.stdout}'.trim();
  String? at(String rev, String path) {
    final ProcessResult r = _git(<String>['show', '$rev:$path'], root);
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  final String range = '${base.substring(0, 10)}..$head';
  final TableRead ledger = readLedger(at(head, ledgerFile), strict: true);
  final TableRead exemptions = readExemptions(
    at(head, guardFile),
    strict: true,
  );
  final List<String> shape = <String>[
    ...ledger.problems,
    ...exemptions.problems,
  ];
  if (shape.isNotEmpty) {
    _report('$range 的表形状不对（处数只能是字面量）', shape);
  }
  final Map<String, (int, int)> ledgerRaises = raisesOf(
    readLedger(at(base, ledgerFile), strict: false).table,
    ledger.table,
  );
  final Map<String, (int, int)> exemptionRaises = raisesOf(
    readExemptions(at(base, guardFile), strict: false).table,
    exemptions.table,
  );
  final Map<String, String> baseJudge = judgeClosure(
    (String path) => at(base, path),
  );
  final Map<String, String> headJudge = judgeClosure(
    (String path) => at(head, path),
  );
  final List<String> changed = judgeDiff(baseJudge, headJudge);
  final int raiseCount = ledgerRaises.length + exemptionRaises.length;
  if (raiseCount == 0 && changed.isEmpty) {
    stdout.writeln('regex_ledger_monotonic：$range 判据没动，账本 / 豁免表没有上调');
    return;
  }
  final List<String> stale = <String>[
    ?staleJudgeProblem(baseJudge[judgeEntry]!, label: '基线 $range'),
    ?staleJudgeProblem(headJudge[judgeEntry]!, label: head, evidence: true),
  ];
  if (stale.isNotEmpty) _report('$range 的判据改动 / 表上调没法用两版判据核对', stale);
  stdout.writeln(
    'regex_ledger_monotonic：$range 判据改了 ${changed.length} 个文件'
    '${changed.isEmpty ? '' : '（${changed.join('、')}）'}、表有 $raiseCount 处上调，'
    '用两版判据各扫一遍 HEAD 树',
  );
  final String fushi = '$root/fushi';
  final Directory work = Directory(
    '$fushi/.dart_tool/regex_ledger_monotonic/$pid',
  );
  try {
    final JudgeTally baseTally = await _runJudge('base', baseJudge, work, root);
    final JudgeTally headTally = await _runJudge('HEAD', headJudge, work, root);
    final Map<String, String?> sources = <String, String?>{};
    final CaptureComparison cmp = compareCaptures(
      base: baseTally.captures,
      head: headTally.captures,
      headCleared: headTally.cleared,
      source: (String file) => sources.putIfAbsent(file, () {
        final File f = File('$fushi/$file');
        return f.existsSync() ? f.readAsStringSync() : null;
      }),
    );
    for (final String r in cmp.released) {
      stdout.writeln('regex_ledger_monotonic：判据变准放行 $r');
    }
    final List<String> problems = <String>[
      ...cmp.problems,
      ...attributionProblems(
        table: '账本',
        raises: ledgerRaises,
        allowance: cmp.ledgerAllowance,
      ),
      ...attributionProblems(
        table: '_notDartSource',
        raises: exemptionRaises,
        allowance: cmp.exemptAllowance,
      ),
    ];
    if (problems.isNotEmpty) {
      _report('$range 判据放宽或有代码引入的上调', problems);
    }
    stdout.writeln('regex_ledger_monotonic：$range 判据没有放宽，表的上调都由判据收紧带来');
  } finally {
    if (work.existsSync()) work.deleteSync(recursive: true);
  }
}

/// 把 [files]（一版判据）放进 [work]/[label]，按同一个包解析，在工作树上全树扫一遍。
Future<JudgeTally> _runJudge(
  String label,
  Map<String, String> files,
  Directory work,
  String root,
) async {
  final Directory dir = Directory('${work.path}/${label.toLowerCase()}');
  for (final MapEntry<String, String> f in files.entries) {
    File('${dir.path}/${f.key}')
      ..createSync(recursive: true)
      ..writeAsStringSync(f.value);
  }
  final File driver = File('${dir.path}/driver.dart')
    ..writeAsStringSync(_driver(evidence: label == 'HEAD'));
  final Stopwatch watch = Stopwatch()..start();
  final ProcessResult r = Process.runSync(
    Platform.resolvedExecutable,
    <String>[
      '--packages=$root/.dart_tool/package_config.json',
      driver.path,
      '$root/fushi',
    ],
    workingDirectory: '$root/fushi',
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  watch.stop();
  stdout.writeln(
    'regex_ledger_monotonic：$label 判据全树扫描'
    ' ${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s',
  );
  final String? line = '${r.stdout}'
      .split('\n')
      .map((String l) => l.trim())
      .where((String l) => l.startsWith(_tallyMarker))
      .lastOrNull;
  if (r.exitCode != 0 || line == null) {
    _fail('$label 判据跑不起来（exit ${r.exitCode}）：\n${r.stdout}\n${r.stderr}');
  }
  final Object? json = jsonDecode(line.substring(_tallyMarker.length));
  Map<String, int> counts(String key) {
    final Object? m = json is Map<String, Object?> ? json[key] : null;
    if (m is! Map<String, Object?>) _fail('$label 判据的输出缺 $key：$line');
    return <String, int>{
      for (final MapEntry<String, Object?> e in m.entries)
        if (e.value case final int n) e.key: n,
    };
  }

  Map<String, Object?> map(String key) {
    final Object? m = json is Map<String, Object?> ? json[key] : null;
    if (m is! Map<String, Object?>) _fail('$label 判据的输出缺 $key：$line');
    return m;
  }

  return (
    ledger: counts('ledger'),
    exemptable: counts('exemptable'),
    captures: <String, List<CaptureClass>>{
      for (final MapEntry<String, Object?> e in map('captures').entries)
        e.key: <CaptureClass>[
          for (final Object? c in e.value as List<Object?>)
            if (c case [final int rank, final List<Object?> ps])
              (rank: rank, patterns: <String>[...ps.whereType<String>()]),
        ],
    },
    cleared: <String, List<List<Proof>>>{
      for (final MapEntry<String, Object?> e in map('cleared').entries)
        e.key: <List<Proof>>[
          for (final Object? use in e.value as List<Object?>)
            <Proof>[
              for (final Object? p in use as List<Object?>)
                if (p case {
                  'kind': final String kind,
                  'items': final List<Object?> items,
                })
                  (
                    kind: kind,
                    items: <ProofItem>[
                      for (final Object? i in items)
                        if (i case {
                          'text': final String text,
                          'file': final String file,
                          'line': final int line,
                        })
                          (
                            text: text,
                            file: file,
                            line: line,
                            chain: _chainOf(
                              (i as Map<String, Object?>)['chain'],
                            ),
                          ),
                    ],
                  ),
            ],
        ],
    },
  );
}

// 表里有中文：按 UTF-8 读 git 的输出，不用系统代码页（Windows 上是 GBK 一类，读坏了
// 语法树取不到条目，两边都成空表、上调就漏过去）。
ProcessResult _git(List<String> args, String root) => Process.runSync(
  'git',
  args,
  workingDirectory: root,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

Never _report(String title, List<String> problems) {
  stderr.writeln('regex_ledger_monotonic：$title（${problems.length} 处）');
  problems.forEach(stderr.writeln);
  exit(1);
}

Never _fail(String message) {
  stderr.writeln('regex_ledger_monotonic：$message');
  exit(2);
}

/// 证据里的链（JSON）；没有或形状不对为 null（核对不了）。
List<ChainLink?>? _chainOf(Object? json) {
  if (json is! List<Object?>) return null;
  return <ChainLink?>[
    for (final Object? l in json)
      if (l case {
        'name': final String name,
        'file': final String file,
        'line': final int line,
        'callFile': final String callFile,
        'callLine': final int callLine,
      })
        (
          name: name,
          file: file,
          line: line,
          callFile: callFile,
          callLine: callLine,
        )
      else
        null,
  ];
}
