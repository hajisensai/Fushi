/// 「这个测试文件列了仓库里哪些目录」的静态盘点（`scan_scope_declaration_guard_test.dart`
/// 的判据）。纯 Dart，不 import flutter_test，守卫与盘点脚本共用同一份判据。
///
/// 为什么要它：选测（`tool/pre_push_check.dart`，PR CI 的 affected-tests 用同一份实现）
/// 按「测试源码里的路径字面量」挑测试，但目录字面量下的文件多于预算（60 个）时不触发——
/// 大树原先由 `docs/agent/fast-workflow.md` 里手写的一张「目录枚举型守卫」表整批兜底，
/// 表漏登记的守卫（2026-12-02 `regex_declaration_body_guard_test.dart` 扫 `test/` 全树）
/// 在「只改 / 新增一个测试文件」的 PR 上就选不中，红直接进了 develop。现在扫描面由守卫在
/// 自己文件里用 `// tests-for-changes: <glob>` 声明（选测器无条件按声明触发），本判据找出
/// 「列了仓库目录、却没声明覆盖它」的测试。
///
/// 判据按语法树（`package:analyzer` 未解析 AST），认**列目录的调用**：`<dir>.listSync(…)` /
/// `<dir>.list(…)`，`<dir>` 按数据流追到 `Directory(<路径>)`：
/// - 路径表达式：字符串字面量、相邻字符串、`+` 拼接、`p.join(…)` / `path.join(…)`、
///   `'$root/fushi/lib'` 这类「追不到的前缀 + 字面量尾巴」（尾巴至少两段、以仓库顶层目录
///   开头才认，临时目录 / 包目录拼出来的 `'${tmp.path}/lib'`、`'${pkg.path}/test'` 不算）、
///   三元表达式两支；
/// - 标识符：同一文件里同名变量 / 常量 / 字段的初值，for-in 的循环变量追到被迭代的集合字面量
///   （逐个元素），函数 / 方法的形参追到全部调用点的对应实参（本文件与相对 import 进来的
///   文件，helper 里 `Directory(root).listSync()` 由调用方传进来的字面量定）；
/// - 解析出来的路径按测试的工作目录 `fushi/` 归一成仓库根相对路径，必须是仓库里真实存在的
///   目录，且不是仓库根、`fushi/`、`packages/` 这种「等于整个仓库」的容器目录。
///
/// 追不到的一律不算（`Directory.systemTemp.createTempSync()`、`Directory.current`、运行时
/// 算出来的路径）：这是**下界**，宁可漏报不误报——误报会逼着给临时目录测试写假声明。追不到
/// 根的扫描守卫照旧要自己写声明（守卫文件头与 `fast-workflow.md` 写明）。
///
/// helper 里列的目录（`test/helpers/*_scan.dart` 里写死根的扫描器）记到每个（经相对
/// import，可传递）用到它的测试头上：import 一个扫描器，就是在扫它的根。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// 按路径（仓库根相对、`/` 分隔）读文件原文；读不到返回 null。
typedef RepoSourceReader = String? Function(String repoPath);

/// 仓库目录视图：判断一个仓库根相对路径是不是真实存在的目录。
typedef RepoDirProbe = bool Function(String repoPath);

/// 「等于整个仓库」的容器目录，列它不算声明得出的扫描面。
const Set<String> _containerDirs = <String>{'', 'fushi', 'packages'};

/// 一处静态解析得出根的列目录调用：所在文件、行号、列的仓库目录（仓库根相对），以及写出
/// 这个根的路径字面量所在的文件 [DirectoryScan.origin]（helper 的形参由调用方传字面量时，
/// 它是调用方；扫描面的声明写在这里）。
typedef DirectoryScan = ({String file, int line, String root, String origin});

/// 一个测试文件 [testPath]（仓库根相对）连同它经相对 import / export（可传递）拉进来的
/// 本仓文件里，静态追得到根的列目录调用。
///
/// 盘点整棵测试树时传同一个 [parsed]，被很多测试 import 的 helper 只解析一次。
List<DirectoryScan> repoDirectoryScans(
  String testPath, {
  required RepoSourceReader read,
  required RepoDirProbe isDir,
  Map<String, CompilationUnit?>? parsed,
}) {
  final Map<String, CompilationUnit?> cache =
      parsed ?? <String, CompilationUnit?>{};
  final Map<String, CompilationUnit> units = <String, CompilationUnit>{};
  final List<String> queue = <String>[testPath];
  while (queue.isNotEmpty && units.length < 400) {
    final String path = queue.removeLast();
    if (units.containsKey(path)) continue;
    final CompilationUnit? unit = cache.putIfAbsent(path, () {
      final String? text = read(path);
      return text == null
          ? null
          : parseString(
              content: text,
              path: path,
              throwIfDiagnostics: false,
            ).unit;
    });
    if (unit == null) continue;
    units[path] = unit;
    for (final Directive d in unit.directives) {
      final String? uri = switch (d) {
        NamespaceDirective(:final StringLiteral uri) => uri.stringValue,
        PartDirective(:final StringLiteral uri) => uri.stringValue,
        _ => null,
      };
      if (uri == null || uri.contains(':')) continue;
      queue.add(_joinRepo(_dirOf(path), uri));
    }
  }
  return _ScanResolver(units, isDir).scans();
}

String _dirOf(String repoPath) {
  final int slash = repoPath.lastIndexOf('/');
  return slash < 0 ? '' : repoPath.substring(0, slash);
}

/// [base]（仓库根相对目录）下的相对路径 [rel] 归一成仓库根相对；越出仓库根返回 `..` 开头。
String _joinRepo(String base, String rel) {
  final List<String> out = base.isEmpty ? <String>[] : base.split('/');
  for (final String s in rel.replaceAll(r'\', '/').split('/')) {
    if (s.isEmpty || s == '.') continue;
    if (s == '..') {
      if (out.isEmpty || out.last == '..') {
        out.add('..');
      } else {
        out.removeLast();
      }
    } else {
      out.add(s);
    }
  }
  return out.join('/');
}

/// 一个路径表达式的取值：[prefixUnknown] 为真表示开头有一段追不到的前缀（仓库根之类），
/// [text] 是其后追得到的部分。
typedef _PathValue = ({bool prefixUnknown, String text, String? origin});

class _ScanResolver {
  _ScanResolver(this.units, this.isDir);

  final Map<String, CompilationUnit> units;
  final RepoDirProbe isDir;

  /// 防递归：正在追的节点。
  final Set<AstNode> _active = <AstNode>{};

  /// 节点 [n] 所在文件的路径。
  String? _pathOf(AstNode n) {
    final CompilationUnit? unit = n.thisOrAncestorOfType<CompilationUnit>();
    for (final MapEntry<String, CompilationUnit> e in units.entries) {
      if (identical(e.value, unit)) return e.key;
    }
    return null;
  }

  List<DirectoryScan> scans() {
    final List<DirectoryScan> out = <DirectoryScan>[];
    for (final MapEntry<String, CompilationUnit> e in units.entries) {
      final _ListCalls calls = _ListCalls();
      e.value.accept(calls);
      for (final MethodInvocation call in calls.found) {
        final Expression? dir = receiverOf(call);
        if (dir == null) continue;
        final Set<(String, String?)> roots = <(String, String?)>{
          for (final _PathValue v in _dirPaths(dir, 0))
            if (_toRepoDir(v) case final String r) (r, v.origin),
        };
        for (final (String, String?) r in roots) {
          out.add((
            file: e.key,
            line: e.value.lineInfo.getLocation(call.offset).lineNumber,
            root: r.$1,
            origin: r.$2 ?? e.key,
          ));
        }
      }
    }
    return out;
  }

  /// 测试的工作目录是 `fushi/`：相对路径按它归一；追不到前缀的按仓库根归一。
  String? _toRepoDir(_PathValue v) {
    final String raw = v.text.replaceAll(r'\', '/');
    if (v.prefixUnknown) {
      final String rel = _joinRepo('', raw);
      final List<String> segs = rel.split('/');
      // 至少两段且首段是仓库顶层目录：`'$root/fushi/lib'` 认，`'${pkg.path}/test'`、
      // `'${tmp.path}/lib'` 这种单段尾巴撞上同名顶层目录的不认。
      if (rel.startsWith('..') || segs.length < 2 || !isDir(segs.first)) {
        return null;
      }
      return isDir(rel) ? rel : null;
    }
    if (raw.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(raw)) {
      return null;
    }
    final String rel = _joinRepo('fushi', raw);
    if (rel.startsWith('..') || _containerDirs.contains(rel)) return null;
    return isDir(rel) ? rel : null;
  }

  /// [e] 是一个 `Directory` 时它的路径取值。
  Iterable<_PathValue> _dirPaths(Expression e, int depth) sync* {
    if (depth > 8 || !_active.add(e)) return;
    try {
      final Expression x = e.unParenthesized;
      if (_directoryCtorArg(x) case final Expression arg) {
        yield* _strings(arg, depth + 1);
      } else if (x is SimpleIdentifier) {
        for (final Expression src in _sources(x, depth)) {
          yield* _dirPaths(src, depth + 1);
        }
      } else if (x is ConditionalExpression) {
        yield* _dirPaths(x.thenExpression, depth + 1);
        yield* _dirPaths(x.elseExpression, depth + 1);
      }
    } finally {
      _active.remove(e);
    }
  }

  /// `Directory(<arg>)` / `new Directory(<arg>)` / `Directory.fromUri(...)` 之外的构造不认。
  Expression? _directoryCtorArg(Expression x) {
    if (x is MethodInvocation &&
        x.realTarget == null &&
        x.methodName.name == 'Directory' &&
        x.argumentList.arguments.isNotEmpty) {
      return x.argumentList.arguments.first.argumentExpression;
    }
    if (x is InstanceCreationExpression &&
        x.constructorName.type.name.lexeme == 'Directory' &&
        x.constructorName.name == null &&
        x.argumentList.arguments.isNotEmpty) {
      return x.argumentList.arguments.first.argumentExpression;
    }
    return null;
  }

  /// [e] 是一个路径字符串时的取值（可能多个）。
  Iterable<_PathValue> _strings(Expression e, int depth) sync* {
    if (depth > 10 || !_active.add(e)) return;
    try {
      final Expression x = e.unParenthesized;
      switch (x) {
        case SimpleStringLiteral():
          yield (prefixUnknown: false, text: x.value, origin: _pathOf(x));
        case AdjacentStrings():
          yield* _concat(<Expression>[...x.strings], depth);
        case StringInterpolation():
          yield* _interpolation(x, depth);
        case BinaryExpression(operator: final op) when op.lexeme == '+':
          yield* _concat(<Expression>[x.leftOperand, x.rightOperand], depth);
        case MethodInvocation(methodName: SimpleIdentifier(name: 'join'))
            when x.realTarget is SimpleIdentifier &&
                const <String>{
                  'p',
                  'path',
                }.contains((x.realTarget! as SimpleIdentifier).name):
          yield* _join(<Expression>[
            for (final Argument a in x.argumentList.arguments)
              a.argumentExpression,
          ], depth);
        case ConditionalExpression():
          yield* _strings(x.thenExpression, depth + 1);
          yield* _strings(x.elseExpression, depth + 1);
        case SimpleIdentifier():
          for (final Expression src in _sources(x, depth)) {
            yield* _strings(src, depth + 1);
          }
        default:
          return;
      }
    } finally {
      _active.remove(e);
    }
  }

  Iterable<_PathValue> _interpolation(StringInterpolation x, int depth) sync* {
    List<_PathValue> acc = <_PathValue>[
      (prefixUnknown: false, text: '', origin: null),
    ];
    for (final InterpolationElement el in x.elements) {
      if (el is InterpolationString) {
        acc = <_PathValue>[
          for (final _PathValue a in acc)
            (
              prefixUnknown: a.prefixUnknown,
              text: a.text + el.value,
              origin: a.origin ?? _pathOf(el),
            ),
        ];
      } else if (el is InterpolationExpression) {
        final List<_PathValue> vals = _strings(
          el.expression,
          depth + 1,
        ).toList();
        acc = vals.isEmpty
            ? <_PathValue>[(prefixUnknown: true, text: '', origin: null)]
            : <_PathValue>[
                for (final _PathValue a in acc)
                  for (final _PathValue v in vals)
                    v.prefixUnknown
                        ? v
                        : (
                            prefixUnknown: a.prefixUnknown,
                            text: a.text + v.text,
                            origin: v.origin ?? a.origin,
                          ),
              ];
      }
    }
    yield* acc;
  }

  Iterable<_PathValue> _concat(List<Expression> parts, int depth) sync* {
    List<_PathValue> acc = <_PathValue>[
      (prefixUnknown: false, text: '', origin: null),
    ];
    for (final Expression part in parts) {
      final List<_PathValue> vals = _strings(part, depth + 1).toList();
      acc = vals.isEmpty
          ? <_PathValue>[(prefixUnknown: true, text: '', origin: null)]
          : <_PathValue>[
              for (final _PathValue a in acc)
                for (final _PathValue v in vals)
                  v.prefixUnknown
                      ? v
                      : (
                          prefixUnknown: a.prefixUnknown,
                          text: a.text + v.text,
                          origin: v.origin ?? a.origin,
                        ),
            ];
    }
    yield* acc;
  }

  Iterable<_PathValue> _join(List<Expression> args, int depth) sync* {
    List<_PathValue> acc = <_PathValue>[
      (prefixUnknown: false, text: '', origin: null),
    ];
    for (final Expression part in args) {
      final List<_PathValue> vals = _strings(part, depth + 1).toList();
      acc = vals.isEmpty
          ? <_PathValue>[(prefixUnknown: true, text: '', origin: null)]
          : <_PathValue>[
              for (final _PathValue a in acc)
                for (final _PathValue v in vals)
                  v.prefixUnknown
                      ? v
                      : (
                          prefixUnknown: a.prefixUnknown,
                          text: a.text.isEmpty ? v.text : '${a.text}/${v.text}',
                          origin: v.origin ?? a.origin,
                        ),
            ];
    }
    yield* acc;
  }

  /// 标识符 [id] 的取值来源：同名变量 / 字段初值、for-in 循环变量的集合元素、形参在调用点
  /// 的实参。
  Iterable<Expression> _sources(SimpleIdentifier id, int depth) sync* {
    final String name = id.name;
    // 集合方法回调的形参（`[Directory('lib'), …].expand((d) => d.listSync())`）：被迭代的
    // 集合逐个元素。
    final Expression? over = _closureIterable(id, name);
    if (over != null) {
      yield* _elements(over, depth);
      return;
    }
    // 形参：追到调用点。
    final (String, int?, String?)? param = _enclosingParam(id, name);
    if (param != null) {
      final (String fn, int? index, String? label) = param;
      for (final CompilationUnit unit in units.values) {
        final _CallsTo calls = _CallsTo(fn);
        unit.accept(calls);
        for (final ArgumentList args in calls.found) {
          if (label != null) {
            for (final Argument a in args.arguments) {
              if (a is NamedArgument && a.name.lexeme == label) {
                yield a.argumentExpression;
              }
            }
          } else if (index != null) {
            final List<Expression> positional = <Expression>[
              for (final Argument a in args.arguments)
                if (a is! NamedArgument) a.argumentExpression,
            ];
            if (index < positional.length) yield positional[index];
          }
        }
      }
      return;
    }
    // for-in 循环变量：被迭代的集合字面量逐个元素。
    final ForEachPartsWithDeclaration? loop = _enclosingLoopOver(id, name);
    if (loop != null) {
      yield* _elements(loop.iterable, depth);
      return;
    }
    // 变量 / 常量 / 字段：本文件与相对 import 进来的文件里同名声明的初值。
    final CompilationUnit? own = id.thisOrAncestorOfType<CompilationUnit>();
    final List<Expression> local = <Expression>[
      if (own != null) ..._initializers(own, name),
    ];
    if (local.isNotEmpty) {
      yield* local;
      return;
    }
    for (final CompilationUnit unit in units.values) {
      if (identical(unit, own)) continue;
      yield* _initializers(unit, name);
    }
  }

  /// 集合表达式 [e] 的元素（列表 / 集合字面量，或初值是它们的变量）。
  Iterable<Expression> _elements(Expression e, int depth) sync* {
    if (depth > 8) return;
    final Expression x = e.unParenthesized;
    if (x is ListLiteral) {
      yield* _collectionElements(x.elements);
    } else if (x is SetOrMapLiteral) {
      yield* _collectionElements(x.elements);
    } else if (x is SimpleIdentifier) {
      for (final Expression src in _sources(x, depth + 1)) {
        yield* _elements(src, depth + 1);
      }
    } else if (x is MethodInvocation &&
        x.realTarget == null &&
        x.argumentList.arguments.isEmpty) {
      // 零参函数 `_scanRoots()` 的返回值。
      for (final CompilationUnit unit in units.values) {
        for (final Expression src in _initializers(unit, x.methodName.name)) {
          yield* _elements(src, depth + 1);
        }
      }
    }
  }

  Iterable<Expression> _collectionElements(
    Iterable<CollectionElement> elements,
  ) sync* {
    for (final CollectionElement el in elements) {
      switch (el) {
        case Expression():
          yield el;
        case IfElement():
          yield* _collectionElements(<CollectionElement>[
            el.thenElement,
            ?el.elseElement,
          ]);
        case ForElement():
          yield* _collectionElements(<CollectionElement>[el.body]);
        case SpreadElement():
          yield* _elements(el.expression, 1);
        default:
          break;
      }
    }
  }

  List<Expression> _initializers(CompilationUnit unit, String name) {
    final _VarDecls v = _VarDecls(name);
    unit.accept(v);
    return v.found;
  }

  /// [id] 所在函数 / 方法 / 构造器里名为 [name] 的形参：(函数名, 位置序号, 命名标签)。
  (String, int?, String?)? _enclosingParam(SimpleIdentifier id, String name) {
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      final (String?, FormalParameterList?) fn = switch (n) {
        FunctionDeclaration() => (
          n.name.lexeme,
          n.functionExpression.parameters,
        ),
        MethodDeclaration() => (n.name.lexeme, n.parameters),
        _ => (null, null),
      };
      final FormalParameterList? params = fn.$2;
      if (fn.$1 == null || params == null) continue;
      int index = 0;
      for (final FormalParameter p in params.parameters) {
        if (p.name?.lexeme == name) {
          return p.isNamed ? (fn.$1!, null, name) : (fn.$1!, index, null);
        }
        if (!p.isNamed) index++;
      }
      return null;
    }
    return null;
  }

  /// [id] 是 `<集合>.expand / map / forEach / where …(（形参）=> …)` 回调的形参时，那个集合。
  Expression? _closureIterable(SimpleIdentifier id, String name) {
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      if (n is FunctionDeclaration || n is MethodDeclaration) return null;
      if (n is! FunctionExpression || n.parent is FunctionDeclaration) continue;
      final List<FormalParameter> params =
          n.parameters?.parameters ?? <FormalParameter>[];
      if (!params.any((FormalParameter p) => p.name?.lexeme == name)) continue;
      final AstNode? list = n.parent;
      final AstNode? call = list?.parent;
      if (list is ArgumentList &&
          call is MethodInvocation &&
          const <String>{
            'expand',
            'map',
            'forEach',
            'where',
            'any',
            'every',
            'fold',
          }.contains(call.methodName.name)) {
        return receiverOf(call);
      }
      return null;
    }
    return null;
  }

  ForEachPartsWithDeclaration? _enclosingLoopOver(
    SimpleIdentifier id,
    String name,
  ) {
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      final ForLoopParts? parts = switch (n) {
        ForStatement() => n.forLoopParts,
        ForElement() => n.forLoopParts,
        _ => null,
      };
      if (parts is ForEachPartsWithDeclaration &&
          parts.loopVariable.name.lexeme == name) {
        return parts;
      }
    }
    return null;
  }
}

class _ListCalls extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> found = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String m = node.methodName.name;
    if (m == 'listSync' || m == 'list') found.add(node);
    super.visitMethodInvocation(node);
  }
}

class _CallsTo extends RecursiveAstVisitor<void> {
  _CallsTo(this.name);

  final String name;
  final List<ArgumentList> found = <ArgumentList>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == name) found.add(node.argumentList);
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (node.constructorName.type.name.lexeme == name) {
      found.add(node.argumentList);
    }
    super.visitInstanceCreationExpression(node);
  }
}

class _VarDecls extends RecursiveAstVisitor<void> {
  _VarDecls(this.name);

  final String name;
  final List<Expression> found = <Expression>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final Expression? init = node.initializer;
    if (node.name.lexeme == name && init != null) found.add(init);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    // 零参 getter / 函数 `List<String> get roots => [...]` 的返回值。
    if (node.name.lexeme == name &&
        (node.functionExpression.parameters?.parameters.isEmpty ?? true)) {
      final FunctionBody body = node.functionExpression.body;
      if (body is ExpressionFunctionBody) found.add(body.expression);
    }
    super.visitFunctionDeclaration(node);
  }
}

/// 从磁盘读：[repoRoot] 下的仓库根相对路径。
RepoSourceReader diskReader(String repoRoot) => (String repoPath) {
  final File f = File('$repoRoot/$repoPath');
  return f.existsSync() ? f.readAsStringSync() : null;
};

/// 从磁盘判目录。
RepoDirProbe diskDirProbe(String repoRoot) {
  final Map<String, bool> cache = <String, bool>{};
  return (String repoPath) => cache.putIfAbsent(
    repoPath,
    () => repoPath.isNotEmpty && Directory('$repoRoot/$repoPath').existsSync(),
  );
}
