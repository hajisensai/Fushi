/// 手写 SQL 的表引用识别（`fushi_preferences_via_prefs_core` 与
/// `fushi_reader_position_single_writer` 的 sql 类共用，口径只在这里定义一次）。
///
/// 三件事：SQL 文本按 SQL 词法切词后找表引用（[SqlTables]）；最外层字符串表达式整串求值
/// （[SqlTextEvaluator]：const 代入常量值、本文件有初始化式的 final 代入初始化式求值的
/// 结果，其余运行期的值换成 [sqlRuntimeValue]）；只有值流到 drift / sqlite3 执行原语的
/// 字符串才是 SQL（[SqlSinks]，按已解析元素与本库数据流认）。
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import '../code_visitor.dart';
import '../syntactic_receiver.dart';

/// 求值时代替运行期值的占位记号（源码里的 SQL 不会含 NUL）。
const String sqlRuntimeValue = '\u0000';

/// 引用 / 声明归一：getter / setter 归到它们的变量，别的原样。
Element? canonElement(Element? element) =>
    element is PropertyAccessorElement ? element.variable : element;

// ── sql：SQL 词法 ───────────────────────────────────────────────────────────

enum SqlTok { ident, placeholder, dot, comma, open, close, other }

final class SqlToken {
  const SqlToken(this.kind, this.text);

  final SqlTok kind;

  /// 标识符去掉引号后的原文（关键字比较时转大写）。
  final String text;

  String get upper => text.toUpperCase();
}

final RegExp _sqlLexeme = RegExp(
  r"\s+|--[^\n]*|/\*[\s\S]*?\*/|'(?:[^']|'')*'?|"
  r'"(?:[^"]|"")*"?|`[^`]*`?|\[[^\]]*\]?|\u0000|[A-Za-z_$][\w$]*|\d+|[\s\S]',
);

/// [keepLiterals]：字符串字面量也留下（[SqlTok.other]，原文带引号），要看列跟什么字面量比较时用。
List<SqlToken> sqlTokens(String text, {bool keepLiterals = false}) {
  final List<SqlToken> out = <SqlToken>[];
  for (final RegExpMatch m in _sqlLexeme.allMatches(text)) {
    final String s = m[0]!;
    final String c = s[0];
    if (s.trim().isEmpty || s.startsWith('--') || s.startsWith('/*')) continue;
    if (c == "'") {
      // 字符串字面量：里面的词不是表引用。
      if (keepLiterals) out.add(SqlToken(SqlTok.other, s));
      continue;
    }
    if (c == '"' || c == '`' || c == '[') {
      final String close = c == '[' ? ']' : c;
      final String body = s.length >= 2 && s.endsWith(close)
          ? s.substring(1, s.length - 1)
          : s.substring(1);
      out.add(SqlToken(SqlTok.ident, body));
    } else if (s == sqlRuntimeValue) {
      out.add(const SqlToken(SqlTok.placeholder, ''));
    } else if (RegExp(r'^[A-Za-z_$]').hasMatch(s)) {
      out.add(SqlToken(SqlTok.ident, s));
    } else {
      out.add(
        SqlToken(switch (s) {
          '.' => SqlTok.dot,
          ',' => SqlTok.comma,
          '(' => SqlTok.open,
          ')' => SqlTok.close,
          _ => SqlTok.other,
        }, s),
      );
    }
  }
  return out;
}

/// 表引用后面跟着这些词就不是别名。
const Set<String> sqlAliasStops = <String>{
  'WHERE', 'JOIN', 'LEFT', 'RIGHT', 'INNER', 'OUTER', 'CROSS', 'FULL', //
  'NATURAL', 'ON', 'USING', 'GROUP', 'ORDER', 'LIMIT', 'UNION', 'EXCEPT',
  'INTERSECT', 'SET', 'VALUES', 'SELECT', 'DEFAULT', 'AS', 'HAVING',
  'WINDOW', 'RETURNING', 'ADD', 'RENAME', 'DROP', 'INDEXED', 'NOT', 'DO',
};

/// 在词法单元上找表 [table] 的引用：表关键字后面读一个（`FROM` 后面按逗号读一串）表
/// 引用，表引用 = 可选 schema 限定（标识符或占位后跟 `.`）+ 表标识符 + 可选别名。
final class SqlTables {
  SqlTables(this.tokens, this.table);

  final List<SqlToken> tokens;

  /// 要找的表标识符（小写，去掉 schema 限定与引号后比较）。
  final String table;

  /// [table] 的表引用个数。[writesOnly]：只数会改这张表的引用——`INSERT` / `REPLACE`
  /// 的 `INTO`、`UPDATE`、`DELETE FROM`、DDL 的 `TABLE` / `RENAME TO`、建索引 / 触发器的
  /// `ON`；`SELECT` 的 `FROM` / `JOIN` 只读，不数。
  int count({bool writesOnly = false}) {
    int n = 0;
    bool indexOrTrigger = false;
    for (int i = 0; i < tokens.length; i++) {
      final SqlToken t = tokens[i];
      if (t.text == ';') indexOrTrigger = false;
      if (t.kind != SqlTok.ident) continue;
      final String k = t.upper;
      if (k == 'INDEX' || k == 'TRIGGER') indexOrTrigger = true;
      if (k == 'FROM') {
        if (!writesOnly || (i > 0 && tokens[i - 1].upper == 'DELETE')) {
          n += _tableList(i + 1);
        }
      } else if (k == 'JOIN' && !writesOnly || k == 'INTO') {
        n += _isTable(i + 1) ? 1 : 0;
      } else if (k == 'UPDATE') {
        int j = i + 1;
        if (_word(j) == 'OR') j += 2;
        // 触发器的 `AFTER UPDATE ON t` / `UPDATE OF col ON t` 由 ON 计。
        if (_word(j) != 'ON' && _word(j) != 'OF') {
          n += _isTable(j) ? 1 : 0;
        }
      } else if (k == 'TABLE') {
        int j = i + 1;
        if (_word(j) == 'IF') {
          j += 1;
          if (_word(j) == 'NOT') j += 1;
          if (_word(j) == 'EXISTS') j += 1;
        }
        n += _isTable(j) ? 1 : 0;
      } else if (k == 'TO' && i > 0 && tokens[i - 1].upper == 'RENAME') {
        n += _isTable(i + 1) ? 1 : 0;
      } else if (k == 'ON' && indexOrTrigger) {
        n += _isTable(i + 1) ? 1 : 0;
      }
    }
    return n;
  }

  String? _word(int i) => i < tokens.length && tokens[i].kind == SqlTok.ident
      ? tokens[i].upper
      : null;

  /// `FROM` 后面的表列表：逗号分隔，每项一个表引用或子查询。
  int _tableList(int start) {
    int n = 0;
    int i = start;
    while (i < tokens.length) {
      if (tokens[i].kind == SqlTok.open) {
        i = _skipParens(i);
      } else {
        if (_isTable(i)) n++;
        i = _afterTableRef(i);
      }
      // 别名：`AS x` 或紧跟的一个非关键字标识符。
      if (_word(i) == 'AS') i += 2;
      if (i < tokens.length &&
          (tokens[i].kind == SqlTok.ident &&
                  !sqlAliasStops.contains(tokens[i].upper) ||
              tokens[i].kind == SqlTok.placeholder)) {
        i++;
      }
      if (i < tokens.length && tokens[i].kind == SqlTok.comma) {
        i++;
        continue;
      }
      break;
    }
    return n;
  }

  int _skipParens(int open) {
    int depth = 0;
    for (int i = open; i < tokens.length; i++) {
      if (tokens[i].kind == SqlTok.open) depth++;
      if (tokens[i].kind == SqlTok.close && --depth == 0) return i + 1;
    }
    return tokens.length;
  }

  /// [i] 起的表引用结束后的下标（`schema . table` 或 `table`）。
  int _afterTableRef(int i) {
    if (i + 2 < tokens.length &&
        _isName(tokens[i]) &&
        tokens[i + 1].kind == SqlTok.dot &&
        _isName(tokens[i + 2])) {
      return i + 3;
    }
    return i < tokens.length && _isName(tokens[i]) ? i + 1 : i;
  }

  static bool _isName(SqlToken t) =>
      t.kind == SqlTok.ident || t.kind == SqlTok.placeholder;

  /// [i] 起的表引用的表标识符是不是 [table]。
  bool _isTable(int i) {
    final int end = _afterTableRef(i);
    if (end == i) return false;
    final SqlToken ref = tokens[end - 1];
    return ref.kind == SqlTok.ident && ref.text.toLowerCase() == table;
  }
}

// ── sql：SQL 文本流到执行原语 ───────────────────────────────────────────────

/// 字符串的值能不能流到执行 SQL 的原语（见规则文档 sql）：只有交给执行原语的才是 SQL
/// 文本，报错信息、日志、注释式散文里的 `from preferences` 不是。
///
/// 执行原语按已解析元素认：声明在 drift / sqlite3 里、名字是执行 SQL 文本的那几个方法
/// （[_executors]）的第一个位置实参；备份合并门面（[_facadeExecutors]：app 的
/// `BackupMergeTarget.write` / `select`，原样转交 drift）收 SQL 文本的那个 `String` 位置
/// 实参——门面在另一个库，值流追不进去，所以门面本身按执行原语认，引擎里交给它的 SQL
/// 照样被按表名查原始 SQL 的规则看见。值的流动按本库（含全部 part）的数据流：
/// 括号 / 条件式分支 / `??` / `as` 原样传；变量的初始化式与赋值右边 → 读这个变量的地方；
/// 函数 / 方法的返回值 → 调用它的地方；本库函数的实参 → 对应形参被读的地方；集合字面量
/// 的元素 → 集合，集合被 `for-in` 遍历 → 循环变量。字符串插值 / `+` 拼进更长的串不算流动
/// （外层串整串求值、自己判，见 [_Collector._text]）。
final class SqlSinks {
  SqlSinks(this.units);

  final List<CompilationUnit> units;

  /// drift（`customSelect` 等、执行器的 `run*`、`Migrator.issueCustomQuery`）与 sqlite3
  /// （`execute` / `select` / `prepare*`）里收 SQL 文本的方法。
  static const Set<String> _executors = <String>{
    'customSelect', 'customStatement', 'customUpdate', 'customInsert', //
    'customWriteReturning', 'runSelect', 'runCustom', 'runInsert',
    'runUpdate', 'runDelete', 'issueCustomQuery', 'execute', 'select',
    'prepare', 'prepareMultiple',
  };

  static const Set<String> _sqlPackages = <String>{'drift', 'sqlite3'};

  /// 备份合并门面上收原始 SQL 的方法：库 URI → 方法名。
  static const Map<String, Set<String>> _facadeExecutors =
      <String, Set<String>>{
        'package:fushi/src/sync/backup_merge_target.dart': <String>{
          'write',
          'select',
        },
      };

  late final Map<Element, List<SimpleIdentifier>> _reads = _index();
  final Map<Element, bool> _memo = <Element, bool>{};

  Map<Element, List<SimpleIdentifier>> _index() {
    final _ReadIndex index = _ReadIndex();
    for (final CompilationUnit u in units) {
      u.accept(index);
    }
    return index.reads;
  }

  /// [value] 的值能不能流到执行原语的 SQL 实参。
  bool reaches(Expression value) {
    AstNode child = value;
    AstNode? p = value.parent;
    while (p != null) {
      if (p is ParenthesizedExpression ||
          p is AsExpression ||
          p is NamedArgument ||
          p is ConditionalExpression && !identical(p.condition, child) ||
          p is BinaryExpression && p.operator.lexeme == '??') {
        child = p;
        p = p.parent;
        continue;
      }
      // 字符串上的变换（`sql.trim()`、`.replaceAll(…)`、`[...].join(';')`）：接收者的文本
      // 流到结果里。按已解析元素认：dart:core 的 `String` / `Iterable` 上返回 `String` 的
      // 实例方法。
      if (p is MethodInvocation &&
          identical(syntacticReceiver(p), child) &&
          _isTextTransform(p.methodName.element)) {
        child = p;
        p = p.parent;
        continue;
      }
      if (p is ArgumentList) return _argument(child as Argument, p);
      if (p is VariableDeclaration && identical(p.initializer, child)) {
        return _variable(p.declaredFragment?.element);
      }
      if (p is AssignmentExpression && identical(p.rightHandSide, child)) {
        return _variable(p.writeElement);
      }
      if (p is ExpressionFunctionBody || p is ReturnStatement) {
        return _variable(_functionOf(p));
      }
      if (p is ListLiteral || p is SetOrMapLiteral) {
        return reaches(p as Expression);
      }
      // 被 for-in 遍历的集合：元素流到循环变量。
      if (p is ForEachPartsWithDeclaration && identical(p.iterable, child)) {
        return _variable(p.loopVariable.declaredFragment?.element);
      }
      return false;
    }
    return false;
  }

  bool _argument(Argument arg, ArgumentList list) {
    final AstNode? call = list.parent;
    if (call is MethodInvocation &&
        identical(list.arguments.firstOrNull, arg) &&
        _isExecutor(call.methodName.element)) {
      return true;
    }
    if (call is MethodInvocation &&
        _isFacadeSqlArgument(call.methodName.element, arg, list)) {
      return true;
    }
    // 本库函数 / 方法 / 构造函数的形参：看它被读的地方（按位置 / 名字对到被调声明的形参）。
    final Element? callee = switch (call) {
      MethodInvocation() => call.methodName.element,
      InstanceCreationExpression() => call.constructorName.element,
      FunctionExpressionInvocation() => call.element,
      _ => null,
    };
    if (callee is! ExecutableElement) return false;
    final List<FormalParameterElement> params =
        callee.baseElement.formalParameters;
    if (arg is NamedArgument) {
      for (final FormalParameterElement f in params) {
        if (f.isNamed && f.name == arg.name.lexeme) return _variable(f);
      }
      return false;
    }
    final int index = list.arguments
        .where((Argument a) => a is! NamedArgument)
        .toList()
        .indexOf(arg);
    final List<FormalParameterElement> positional = <FormalParameterElement>[
      for (final FormalParameterElement f in params)
        if (f.isPositional) f,
    ];
    return index >= 0 && index < positional.length
        ? _variable(positional[index])
        : false;
  }

  /// [element] 是不是 dart:core 的 `String` / `Iterable` 上返回 `String` 的实例方法（接收者
  /// 的文本流进结果：`trim` / `replaceAll` / `toLowerCase` / `join` 等）。
  static bool _isTextTransform(Element? element) {
    final Element? e = element?.baseElement;
    if (e is! MethodElement || e.isStatic) return false;
    final Element? owner = e.enclosingElement;
    if (owner is! InterfaceElement ||
        !e.library.isDartCore ||
        !const <String>{'String', 'Iterable'}.contains(owner.name)) {
      return false;
    }
    final DartType ret = e.returnType;
    return ret is InterfaceType && ret.isDartCoreString;
  }

  static bool _isExecutor(Element? element) {
    if (element is! MethodElement || !_executors.contains(element.name)) {
      return false;
    }
    final Uri uri = element.library.uri;
    return uri.isScheme('package') &&
        uri.pathSegments.isNotEmpty &&
        _sqlPackages.contains(uri.pathSegments.first);
  }

  /// [arg] 是备份合并门面执行方法（[_facadeExecutors]）的 SQL 实参：被调方第一个类型是
  /// `String` 的位置形参。
  static bool _isFacadeSqlArgument(
    Element? element,
    Argument arg,
    ArgumentList list,
  ) {
    if (element is! MethodElement || arg is NamedArgument) return false;
    final Set<String>? names = _facadeExecutors[element.library.uri.toString()];
    if (names == null || !names.contains(element.name)) return false;
    final List<FormalParameterElement> positional = <FormalParameterElement>[
      for (final FormalParameterElement f in element.formalParameters)
        if (f.isPositional) f,
    ];
    final int sqlIndex = positional.indexWhere(
      (FormalParameterElement f) =>
          f.type is InterfaceType && (f.type as InterfaceType).isDartCoreString,
    );
    final int index = list.arguments
        .where((Argument a) => a is! NamedArgument)
        .toList()
        .indexOf(arg);
    return sqlIndex >= 0 && index == sqlIndex;
  }

  /// [element]（变量 / 形参 / 函数）的值被读（调用）的地方有没有一处流到执行原语。
  bool _variable(Element? element) {
    final Element? key = canonElement(element?.baseElement);
    if (key == null) return false;
    final bool? hit = _memo[key];
    if (hit != null) return hit;
    _memo[key] = false; // 环：正在求的当流不到。
    bool r = false;
    for (final SimpleIdentifier read in _reads[key] ?? const []) {
      if (_readReaches(read)) {
        r = true;
        break;
      }
    }
    return _memo[key] = r;
  }

  bool _readReaches(SimpleIdentifier read) {
    final AstNode? parent = read.parent;
    // 调用：值是调用的结果。
    Expression use = read;
    if (parent is MethodInvocation && identical(parent.methodName, read)) {
      use = parent;
    } else if (parent is PrefixedIdentifier &&
        identical(parent.identifier, read)) {
      use = parent;
    } else if (parent is PropertyAccess &&
        identical(parent.propertyName, read)) {
      use = parent;
    }
    return reaches(use);
  }

  static Element? _functionOf(AstNode node) {
    final FunctionBody? body = node.thisOrAncestorOfType<FunctionBody>();
    final AstNode? owner = body?.parent;
    if (owner is MethodDeclaration) return owner.declaredFragment?.element;
    if (owner is FunctionExpression) {
      final AstNode? decl = owner.parent;
      if (decl is FunctionDeclaration) return decl.declaredFragment?.element;
    }
    return null;
  }
}

/// 一个库里每个元素（归一到变量）被读 / 调用的名字节点。
class _ReadIndex extends CodeVisitor {
  final Map<Element, List<SimpleIdentifier>> reads =
      <Element, List<SimpleIdentifier>>{};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.inDeclarationContext() || !node.inGetterContext()) return;
    final Element? key = canonElement(node.element?.baseElement);
    if (key != null) (reads[key] ??= <SimpleIdentifier>[]).add(node);
  }
}

/// 一个编译单元里有初始化式的 final（非 late、非 const）变量 → 初始化式。
class FinalInitializers extends CodeVisitor {
  final Map<Element, Expression> map = <Element, Expression>{};

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final Expression? init = node.initializer;
    if (element is VariableElement &&
        init != null &&
        element.isFinal &&
        !element.isLate &&
        !element.isConst) {
      map[element] = init;
    }
    super.visitVariableDeclaration(node);
  }
}

/// 最外层字符串表达式整串求值（相邻字面量、插值、字符串 `+`；const 变量代入常量值，
/// [finals] 里的 final 变量代入初始化式求值的结果，其余运行期的值换成 [sqlRuntimeValue]）。
final class SqlTextEvaluator {
  SqlTextEvaluator(this.finals);

  final Map<Element, Expression> finals;

  /// [node] 是不是最外层的字符串表达式（它的片段——相邻字面量的一段、插值里的表达式、
  /// `+` 的操作数——不是最外层，由外层整串算一次）。
  static bool isRoot(Expression node) {
    if (node is BinaryExpression && !isConcat(node)) return false;
    AstNode? parent = node.parent;
    while (parent is ParenthesizedExpression) {
      parent = parent.parent;
    }
    return !(parent is AdjacentStrings ||
        parent is InterpolationExpression ||
        (parent is BinaryExpression && isConcat(parent)));
  }

  /// [node] 求值后的字符串。
  String text(Expression node) => _text(node, <Element>{});

  static bool isConcat(BinaryExpression node) =>
      node.operator.lexeme == '+' &&
      (node.staticType?.isDartCoreString ?? false);

  /// [node] 求值后的字符串；运行期才知道的部分换成占位记号。
  String _text(Expression node, Set<Element> visiting) {
    final Expression e = node.unParenthesized;
    if (e is SimpleStringLiteral) return e.value;
    if (e is AdjacentStrings) {
      return <String>[
        for (final StringLiteral s in e.strings) _text(s, visiting),
      ].join();
    }
    if (e is StringInterpolation) {
      return <String>[
        for (final InterpolationElement part in e.elements)
          switch (part) {
            InterpolationString() => part.value,
            InterpolationExpression() => _text(part.expression, visiting),
          },
      ].join();
    }
    if (e is BinaryExpression && isConcat(e)) {
      return _text(e.leftOperand, visiting) + _text(e.rightOperand, visiting);
    }
    return _variableText(e, visiting) ?? sqlRuntimeValue;
  }

  /// [e] 引用的变量的字符串值：const 取常量值，本文件里有初始化式的 final 取初始化式
  /// 求值的结果。别的（参数、可变变量、调用……）返回 null。
  String? _variableText(Expression e, Set<Element> visiting) {
    final Element? referenced = switch (e) {
      Identifier() => e.element,
      PropertyAccess() => e.propertyName.element,
      _ => null,
    };
    final Element? variable = referenced is PropertyAccessorElement
        ? referenced.variable
        : referenced;
    if (variable is! VariableElement) return null;
    if (variable.isConst) {
      return variable.computeConstantValue()?.toStringValue();
    }
    final Expression? init = finals[variable];
    if (init == null || !visiting.add(variable)) return null;
    try {
      return _text(init, visiting);
    } finally {
      visiting.remove(variable);
    }
  }
}
