// 选测：这里列 lib/ 全树只为声明找不到时在失败信息里列出「可能的新落点」，不参与
// 任何断言的判定；扫描面由各用它的守卫自己按读的文件 / 声明登记，这里不传递 lib/**。
// tests-for-changes-ignore: fushi/lib
/// 按**语法树**取 Dart 声明、按语法树判语句 / 赋值 / 调用的源码守卫原语。
///
/// 为什么不再用正则从原文取声明体（`RegExp(r'void dispose\(\) \{(.*?)\n  \}', dotAll: true)`、
/// `RegExp(r'bool\s+get\s+x\s*=>\s*([^;]+);')`）再 `contains`：
/// - 正则从**原文**起扫，前置一段注释掉的同名声明（`// bool get x => a || b;`）就先匹配
///   到诱饵，真实现改坏了守卫照样绿；
/// - 取出的体带着注释，把要求的那一行注释掉（`// _flag = true;`）`contains` 仍然命中；
/// - `\n  \}` 这类收口靠缩进猜边界，体里出现同缩进的右括号就截早，挪个缩进就截晚。
///
/// 这里统一用 `package:analyzer` 的 [parseString] 解析成未解析 AST：
/// - 声明按 AST 节点找（函数 / 方法 / getter / setter，可按所属类型 [owner] 限定），
///   注释不是 AST 节点，注释里的同名文本不可能被当成声明；同名多处又没给 [owner] 一律
///   `fail` 并列出候选，不静默取第一个；
/// - 返回给 `contains` 用的体文本 [DartSource.code] 是该节点的原文切片、**注释换成等长
///   空白**（排版原样，多行 needle 仍可用）；
/// - 语句 / 赋值 / 表达式的判据（[hasStatement]、[hasAssignment]、[countExpressions]）
///   直接比 AST 节点的 `toSource()`（不含注释），去掉空白与尾逗号后逐字相等才算。
///
/// **这是 Dart 源码守卫取声明的唯一入口**（BUG-5876）：按「库 + 类型 + 成员名」或顶层名
/// 定位（[DartSource.library] 跟 `part`、[DartSource.declaration] / [DartSource.bodyCode] /
/// [DartSource.typeCode]），不按「被测成员后面紧挨着谁」切片。成员被拆到别的 host /
/// controller 时守卫只红在「找不到」这一处，报错里列出 `lib/` 下的新落点，照着改入口与
/// owner 即可；旧写法 `src.substring(start, src.indexOf('\n  void next', start))` 由
/// `test/build/literal_slice_ratchet_guard_test.dart` 棘轮（存量只减不增）。非 Dart 语料
/// （JS / Kotlin / Swift / C++）用 `source_guard.dart` 的 `methodBody`。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart' show fail;

import 'ast_receiver.dart';
import 'source_mask.dart';

/// 一份或一组（主壳 + `part`）解析好的 Dart 源码；每个文件**各自**解析成一个
/// [CompilationUnit]，声明查找跨全部文件。
///
/// 不接受「把多个文件拼成一个字符串」的合并语料：`part of` 指令落在中间、再混进引擎
/// JS，解析器只能靠错误恢复猜结构，那正是本文件要消灭的「猜边界」。
class DartSource {
  /// 解析一段 Dart 源码文本。
  DartSource(String text) : this._(<(String?, String)>[(null, text)]);

  /// 读 [path]（相对 `fushi/`）并解析；只读这一个文件，不跟 `part`（要整个库用
  /// [DartSource.library]）。
  factory DartSource.file(String path) => DartSource.files(<String>[path]);

  /// 读 [paths] 里的每个文件，各自解析。
  factory DartSource.files(List<String> paths) => DartSource._(
    <(String?, String)>[for (final String path in paths) (path, _read(path))],
  );

  /// 读 [path] 这个库（相对 `fushi/`）：入口文件加上它（递归）`part` 进来的全部文件，
  /// 各自解析，声明查找跨全部文件。
  ///
  /// 源码守卫按「库 + 类型 + 成员名」找声明，不按文件：成员在主壳和 `part` 之间挪动、
  /// 新增 `part` 都不用改守卫。入口不存在、`part` 指向的文件不存在一律 `fail`
  /// （少读一个 `part` 时禁止型断言会静默变绿）。
  factory DartSource.library(String path) {
    final List<(String?, String)> files = <(String?, String)>[];
    final Set<String> seen = <String>{};
    void visit(String file) {
      final String normalized = _normalizePath(file);
      if (!seen.add(normalized)) return;
      if (!File(normalized).existsSync()) {
        fail('库文件 $normalized 不存在（入口或 part 指令指向的文件被搬走了）');
      }
      final String text = _read(normalized);
      files.add((normalized, text));
      final CompilationUnit unit = parseString(
        content: text,
        throwIfDiagnostics: false,
      ).unit;
      final int slash = normalized.lastIndexOf('/');
      final String dir = slash < 0 ? '' : normalized.substring(0, slash + 1);
      for (final Directive d in unit.directives) {
        if (d is! PartDirective) continue;
        final String? uri = d.uri.stringValue;
        if (uri == null) fail('$normalized 的 part 指令 URI 不是字面量');
        visit('$dir$uri');
      }
    }

    visit(path);
    return DartSource._(files);
  }

  DartSource._(List<(String?, String)> files)
    : _texts = <CompilationUnit, String>{},
      _paths = <CompilationUnit, String>{} {
    for (final (String? path, String raw) in files) {
      final String text = raw.replaceAll('\r\n', '\n');
      final CompilationUnit unit = parseString(
        content: text,
        throwIfDiagnostics: false,
      ).unit;
      _texts[unit] = text;
      if (path != null) _paths[unit] = path;
    }
  }

  static String _read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  /// `a/b/../c.dart` → `a/c.dart`，分隔符统一成 `/`。
  static String _normalizePath(String path) {
    final String slashed = path.replaceAll(r'\', '/');
    final List<String> out = <String>[];
    for (final String seg in slashed.split('/')) {
      if (seg == '.' || seg.isEmpty) continue;
      if (seg == '..' && out.isNotEmpty && out.last != '..') {
        out.removeLast();
      } else {
        out.add(seg);
      }
    }
    return '${slashed.startsWith('/') ? '/' : ''}${out.join('/')}';
  }

  final Map<CompilationUnit, String> _texts;
  final Map<CompilationUnit, String> _paths;

  late final List<AstNode> _allDeclarations = <AstNode>[
    for (final CompilationUnit unit in units) ..._declarationsIn(unit),
  ];

  /// [node] 所在文件（从文本构造的返回 null）。
  String? pathOf(AstNode node) => _paths[node.root];

  /// 全部编译单元（文件顺序）。
  Iterable<CompilationUnit> get units => _texts.keys;

  /// 唯一的编译单元；多文件时用 [units]。
  CompilationUnit get unit {
    if (_texts.length != 1) {
      throw StateError('DartSource 有 ${_texts.length} 个文件，用 units');
    }
    return _texts.keys.single;
  }

  /// [node] 的原文切片，注释换成等长空白（字符串字面量原样）。
  String code(AstNode node) {
    final String? text = _texts[node.root];
    if (text == null) throw StateError('节点不属于这份 DartSource');
    return maskComments(text.substring(node.offset, node.end));
  }

  /// 名为 [name] 的函数 / 方法 / getter / setter 声明（[owner] 非空时只要该类型里的）。
  List<AstNode> functionsNamed(String name, {String? owner}) {
    final _FunctionCollector collector = _FunctionCollector(name);
    for (final CompilationUnit unit in units) {
      unit.accept(collector);
    }
    return <AstNode>[
      for (final AstNode d in collector.found)
        if (owner == null || ownerOf(d) == owner) d,
    ];
  }

  /// 名为 [name] 的那**一个**函数 / 方法的体；找不到或有歧义（同名多处且没给
  /// [owner]）一律 `fail`（找不到时附上可能的新落点，见 [declaration]）。
  FunctionBody body(String name, {String? owner}) {
    final List<AstNode> found = functionsNamed(name, owner: owner);
    return _bodyOf(_single(found, name, owner, '函数 / 方法'));
  }

  /// 名为 [name] 的全部声明（[owner] 非空时只要该类型里的，[kind] 非空时只要该种类的），
  /// 源码顺序、跨全部文件。构造器的名字写 `Owner` / `Owner.named`。
  List<AstNode> declarationsNamed(
    String name, {
    String? owner,
    DeclKind? kind,
  }) => <AstNode>[
    for (final AstNode d in _allDeclarations)
      if (declarationName(d) == name &&
          (owner == null || ownerOf(d) == owner) &&
          (kind == null || declarationKind(d) == kind))
        d,
  ];

  /// 「类型 [owner] + 成员名 [name]」（[owner] 为 null 时不限类型，含顶层）的那**一个**
  /// 声明：函数 / 方法 / getter / setter / 构造器 / 字段 / 顶层变量（变量返回
  /// [VariableDeclaration]）。同名 getter + setter 用 [kind] 区分。
  ///
  /// 找不到一律 `fail`，并给出提示：这份源码里别的类型有没有同名声明、`lib/` 下哪些
  /// 文件的哪个类型声明了它（成员被拆到别的 host / controller 时，守卫照提示改入口
  /// 文件与 [owner]，不去猜邻居）。有歧义也 `fail` 并列出候选。
  AstNode declaration(String name, {String? owner, DeclKind? kind}) => _single(
    declarationsNamed(name, owner: owner, kind: kind),
    name,
    owner,
    kind?.label ?? '声明',
  );

  /// [declaration] 的原文（注释已掩成空白）；字段 / 顶层变量取整条声明语句
  /// （含修饰词与类型）。从声明头起，不带前面的文档注释与注解。
  String declarationCode(String name, {String? owner, DeclKind? kind}) {
    final AstNode d = declaration(name, owner: owner, kind: kind);
    return _declarationCode(switch (d) {
      VariableDeclaration(parent: final VariableDeclarationList list) =>
        list.parent ?? list,
      _ => d,
    });
  }

  String _declarationCode(AstNode node) {
    final String? text = _texts[node.root];
    if (text == null) throw StateError('节点不属于这份 DartSource');
    final int start = switch (node) {
      AnnotatedNode() => node.firstTokenAfterCommentAndMetadata.offset,
      _ => node.offset,
    };
    return maskComments(text.substring(start, node.end));
  }

  /// 名为 [name] 的那**一个**类型声明（class / mixin / enum / 具名 extension /
  /// extension type / typedef）；找不到或多处一律 `fail`。
  CompilationUnitMember typeDeclaration(String name) {
    final List<CompilationUnitMember> found = <CompilationUnitMember>[
      for (final CompilationUnit unit in units)
        for (final CompilationUnitMember m in unit.declarations)
          if (_typeNameOf(m) == name) m,
    ];
    if (found.length != 1) {
      fail(
        found.isEmpty
            ? '源码里找不到类型 $name${_locationHint(name, null, types: true)}'
            : '类型 $name 有 ${found.length} 处声明',
      );
    }
    return found.single;
  }

  /// [typeDeclaration] 的原文（注释已掩成空白，不带前面的文档注释）。
  String typeCode(String name) => _declarationCode(typeDeclaration(name));

  AstNode _single(
    List<AstNode> found,
    String name,
    String? owner,
    String what,
  ) {
    if (found.length == 1) return found.single;
    if (found.isEmpty) {
      fail(
        '源码${_sourceLabel()}里找不到$what $name'
        '${owner == null ? '' : '（$owner 内）'}（注释里的同名文本不算）'
        '${_locationHint(name, owner)}',
      );
    }
    fail(
      '$name 有 ${found.length} 处声明（${found.map(_where).join('；')}），'
      '给 owner / kind 消歧',
    );
  }

  String _sourceLabel() => _paths.isEmpty
      ? ''
      : '（${_paths.values.take(3).join(', ')}'
            '${_paths.length > 3 ? ' 等 ${_paths.length} 个文件' : ''}）';

  String _where(AstNode d) {
    final String? file = pathOf(d);
    final String owner = ownerOf(d) ?? '顶层';
    return file == null ? owner : '$file 的 $owner';
  }

  /// 找不到 [name] 时的落点提示：本源码里别的类型的同名声明，加上 `lib/` 下按名字粗筛、
  /// 再按语法树确认的声明处（最多 8 处）。
  String _locationHint(String name, String? owner, {bool types = false}) {
    final List<String> here = <String>[
      if (!types)
        for (final AstNode d in declarationsNamed(name)) _where(d),
    ];
    final List<String> elsewhere = <String>[];
    final Directory lib = Directory('lib');
    if (lib.existsSync()) {
      final RegExp word = RegExp(
        '(?<![\\w\$])${RegExp.escape(name)}(?![\\w\$])',
      );
      final Set<String> mine = _paths.values.toSet();
      final List<File> files =
          lib
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))
              .toList()
            ..sort((File a, File b) => a.path.compareTo(b.path));
      for (final File f in files) {
        if (elsewhere.length >= 8) break;
        final String path = _normalizePath(f.path);
        if (mine.contains(path)) continue;
        final String text = f.readAsStringSync();
        if (!word.hasMatch(text)) continue;
        final CompilationUnit unit = parseString(
          content: text.replaceAll('\r\n', '\n'),
          throwIfDiagnostics: false,
        ).unit;
        if (types) {
          if (unit.declarations.any(
            (CompilationUnitMember m) => _typeNameOf(m) == name,
          )) {
            elsewhere.add(path);
          }
          continue;
        }
        elsewhere.addAll(<String>{
          for (final AstNode d in _declarationsIn(unit))
            if (declarationName(d) == name) '$path 的 ${ownerOf(d) ?? '顶层'}',
        });
      }
    }
    if (here.isEmpty && elsewhere.isEmpty) {
      return '。lib/ 下也没有同名声明：成员被删或改名了，守卫随之改判据';
    }
    return '。同名声明在：${<String>[...here, ...elsewhere].join('；')}'
        '——成员被拆走时把守卫的入口（DartSource.library 的路径）与 owner 改到新落点，'
        '不要按邻居成员切片（`python tool/symindex/sym.py def $name` 可复查）';
  }

  /// [body] 的原文（注释已掩成空白）。
  String bodyCode(String name, {String? owner}) =>
      code(body(name, owner: owner));

  /// 箭头函数 / getter（`=> expr;`）的那个表达式；不是箭头体就 `fail`。
  Expression arrowExpression(String name, {String? owner}) {
    final FunctionBody b = body(name, owner: owner);
    if (b is! ExpressionFunctionBody) {
      fail('$name 不是箭头体（`=> expr;`），实际是 ${b.runtimeType}');
    }
    return b.expression;
  }

  /// 名为 [name] 的变量 / 字段 / 顶层变量的初值；找不到、没有初值或有歧义一律 `fail`。
  Expression initializer(String name, {String? owner}) {
    final List<VariableDeclaration> found = <VariableDeclaration>[
      for (final CompilationUnit unit in units)
        for (final VariableDeclaration v in nodesOf<VariableDeclaration>(unit))
          if (v.name.lexeme == name && (owner == null || ownerOf(v) == owner))
            v,
    ];
    if (found.length != 1) {
      fail('变量 $name 应恰有 1 处声明，实际 ${found.length} 处');
    }
    final Expression? init = found.single.initializer;
    if (init == null) fail('变量 $name 没有初值');
    return init;
  }

  /// 全文件里那个**唯一**的命名实参 `label:` 的值（如 `onPopInvokedWithResult:` 的
  /// 闭包）；没有或多处一律 `fail`。
  Expression namedArgument(String label) {
    final List<NamedArgument> found = <NamedArgument>[
      for (final CompilationUnit unit in units)
        for (final NamedArgument a in nodesOf<NamedArgument>(unit))
          if (a.name.lexeme == label) a,
    ];
    if (found.length != 1) {
      fail('命名实参 `$label:` 应恰有 1 处，实际 ${found.length} 处');
    }
    return found.single.argumentExpression;
  }

  /// [scope] 里那条**唯一**含 `label: value` 命名实参的调用的全部命名实参
  /// （名字 → 表达式）。找不到或多处一律 `fail`。
  Map<String, Expression> namedArgumentsOfCallWith(
    AstNode scope,
    String label,
    String value,
  ) {
    final List<ArgumentList> found = <ArgumentList>[
      for (final ArgumentList list in nodesOf<ArgumentList>(scope))
        if (list.arguments.any(
          (Argument a) =>
              a is NamedArgument &&
              a.name.lexeme == label &&
              sameCode(a.argumentExpression.toSource(), value),
        ))
          list,
    ];
    if (found.length != 1) {
      fail('含 `$label: $value` 的调用应恰有 1 处，实际 ${found.length} 处');
    }
    return <String, Expression>{
      for (final Argument a in found.single.arguments)
        if (a is NamedArgument) a.name.lexeme: a.argumentExpression,
    };
  }
}

/// [node] 所在类型声明（class / mixin / enum / extension / extension type）的名字；
/// 顶层声明返回 null。
String? ownerOf(AstNode node) {
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    switch (p) {
      case ClassDeclaration():
        return p.namePart.typeName.lexeme;
      case MixinDeclaration():
        return p.name.lexeme;
      case EnumDeclaration():
        return p.namePart.typeName.lexeme;
      case ExtensionDeclaration():
        return p.name?.lexeme;
      case ExtensionTypeDeclaration():
        return p.namePart.typeName.lexeme;
      default:
        break;
    }
  }
  return null;
}

/// 声明的种类（[DartSource.declaration] 的 `kind` 过滤）。
enum DeclKind {
  /// 顶层 / 局部函数。
  function('函数'),

  /// 方法（不含 getter / setter）。
  method('方法'),

  /// getter。
  getter('getter'),

  /// setter。
  setter('setter'),

  /// 构造器（名字写 `Owner` / `Owner.named`）。
  constructor('构造器'),

  /// 类型里的字段。
  field('字段'),

  /// 顶层变量。
  variable('顶层变量');

  const DeclKind(this.label);

  /// 报错用的中文名。
  final String label;
}

/// [d]（[DartSource.declarationsNamed] 的元素）的名字；构造器是 `Owner` / `Owner.named`。
String? declarationName(AstNode d) => switch (d) {
  FunctionDeclaration() => d.name.lexeme,
  MethodDeclaration() => d.name.lexeme,
  VariableDeclaration() => d.name.lexeme,
  ConstructorDeclaration() => <String>[?ownerOf(d), ?d.name?.lexeme].join('.'),
  _ => null,
};

/// [d] 的种类；不是可查的声明返回 null。
DeclKind? declarationKind(AstNode d) => switch (d) {
  FunctionDeclaration() => DeclKind.function,
  MethodDeclaration(isGetter: true) => DeclKind.getter,
  MethodDeclaration(isSetter: true) => DeclKind.setter,
  MethodDeclaration() => DeclKind.method,
  ConstructorDeclaration() => DeclKind.constructor,
  VariableDeclaration(
    parent: VariableDeclarationList(parent: FieldDeclaration()),
  ) =>
    DeclKind.field,
  VariableDeclaration(
    parent: VariableDeclarationList(parent: TopLevelVariableDeclaration()),
  ) =>
    DeclKind.variable,
  _ => null,
};

/// [unit] 里全部可按名字查的声明（函数含局部函数；变量只取字段与顶层变量，不取局部量）。
Iterable<AstNode> _declarationsIn(CompilationUnit unit) =>
    nodesOf<AstNode>(unit).where((AstNode n) => declarationKind(n) != null);

/// 类型声明的名字；不是类型声明（或是无名 extension）返回 null。
String? _typeNameOf(CompilationUnitMember m) => switch (m) {
  ClassDeclaration() => m.namePart.typeName.lexeme,
  MixinDeclaration() => m.name.lexeme,
  EnumDeclaration() => m.namePart.typeName.lexeme,
  ExtensionDeclaration() => m.name?.lexeme,
  ExtensionTypeDeclaration() => m.namePart.typeName.lexeme,
  TypeAlias() => m.name.lexeme,
  _ => null,
};

FunctionBody _bodyOf(AstNode declaration) => switch (declaration) {
  FunctionDeclaration() => declaration.functionExpression.body,
  MethodDeclaration() => declaration.body,
  _ => throw StateError('不是函数声明：${declaration.runtimeType}'),
};

class _FunctionCollector extends RecursiveAstVisitor<void> {
  _FunctionCollector(this.name);

  final String name;
  final List<AstNode> found = <AstNode>[];

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.name.lexeme == name) found.add(node);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.name.lexeme == name) found.add(node);
    super.visitMethodDeclaration(node);
  }
}

class _NodeCollector<T extends AstNode> extends GeneralizingAstVisitor<void> {
  final List<T> found = <T>[];

  @override
  void visitNode(AstNode node) {
    if (node is T) found.add(node);
    super.visitNode(node);
  }
}

/// [scope] 子树里（含自身）全部 [T] 节点，源码顺序。
List<T> nodesOf<T extends AstNode>(AstNode scope) {
  final _NodeCollector<T> collector = _NodeCollector<T>();
  scope.accept(collector);
  return collector.found;
}

/// 代码比较的规范形：去掉全部空白与紧贴右括号的尾逗号。
String normalizeCode(String code) =>
    code.replaceAll(RegExp(r'\s+'), '').replaceAll(RegExp(r',(?=[)\]}])'), '');

/// [a] 与 [b] 规范化（[normalizeCode]）后相等。
bool sameCode(String a, String b) => normalizeCode(a) == normalizeCode(b);

/// [scope] 子树里与 [statement] 相同的语句（如 `_flag = true;`、
/// `if (ok) _noteTurn();`），源码顺序。
List<Statement> statementsMatching(AstNode scope, String statement) =>
    <Statement>[
      for (final Statement s in nodesOf<Statement>(scope))
        if (sameCode(s.toSource(), statement)) s,
    ];

/// [scope] 子树里有一条与 [statement] 相同的语句。注释掉的语句不是 AST 节点，不算。
bool hasStatement(AstNode scope, String statement) =>
    statementsMatching(scope, statement).isNotEmpty;

/// [scope] 子树里那条**唯一**与 [statement] 相同的语句；没有或多条一律 `fail`。
Statement singleStatement(AstNode scope, String statement) {
  final List<Statement> found = statementsMatching(scope, statement);
  if (found.length != 1) {
    fail('语句 `$statement` 应恰有 1 处，实际 ${found.length} 处');
  }
  return found.single;
}

/// [statement] 在所在块里之后的兄弟语句（不在块里返回空表）。
List<Statement> statementsAfter(Statement statement) {
  final AstNode? parent = statement.parent;
  if (parent is! Block) return const <Statement>[];
  final List<Statement> all = parent.statements;
  return all.sublist(all.indexOf(statement) + 1);
}

/// [scope] 子树里有一处赋值 `target = value`（`=` 赋值；左右两侧按 [sameCode] 比）。
bool hasAssignment(AstNode scope, String target, String value) =>
    nodesOf<AssignmentExpression>(scope).any(
      (AssignmentExpression a) =>
          a.operator.lexeme == '=' &&
          sameCode(a.leftHandSide.toSource(), target) &&
          sameCode(a.rightHandSide.toSource(), value),
    );

/// [scope] 子树里与 [expression] 相同的表达式出现了几处（如
/// `appModel.einkFullRefresh.notePageTurn()`）。
int countExpressions(AstNode scope, String expression) => nodesOf<Expression>(
  scope,
).where((Expression e) => sameCode(e.toSource(), expression)).length;

/// [call]（`f(...)`、`T.ctor(...)`、`new T(...)`）的命名实参：名字 → 表达式。
/// [call] 不是调用就 `fail`。
Map<String, Expression> namedArgumentsOf(Expression call) {
  final ArgumentList args = switch (call) {
    MethodInvocation() => call.argumentList,
    InstanceCreationExpression() => call.argumentList,
    FunctionExpressionInvocation() => call.argumentList,
    _ => fail('`${call.toSource()}` 不是调用（${call.runtimeType}）'),
  };
  return <String, Expression>{
    for (final Argument a in args.arguments)
      if (a is NamedArgument) a.name.lexeme: a.argumentExpression,
  };
}

/// [scope] 子树里那个**唯一**的命名实参 `label:` 的值；没有或多处一律 `fail`。
Expression namedArgumentIn(AstNode scope, String label) {
  final List<NamedArgument> found = <NamedArgument>[
    for (final NamedArgument a in nodesOf<NamedArgument>(scope))
      if (a.name.lexeme == label) a,
  ];
  if (found.length != 1) {
    fail('命名实参 `$label:` 应恰有 1 处，实际 ${found.length} 处');
  }
  return found.single.argumentExpression;
}

/// [scope] 子树里那个**唯一**名为 [name] 的变量的初值；没有、没有初值或多处一律
/// `fail`（[DartSource.initializer] 的子树版，用于方法体里的局部量）。
Expression variableInitializerIn(AstNode scope, String name) {
  final List<VariableDeclaration> found = <VariableDeclaration>[
    for (final VariableDeclaration v in nodesOf<VariableDeclaration>(scope))
      if (v.name.lexeme == name) v,
  ];
  if (found.length != 1) {
    fail('变量 $name 应恰有 1 处声明，实际 ${found.length} 处');
  }
  final Expression? init = found.single.initializer;
  if (init == null) fail('变量 $name 没有初值');
  return init;
}

/// [scope] 子树里出现的全部标识符名（`A.b` 两段都算）。注释不是 AST 节点，不算。
Set<String> identifiersIn(AstNode scope) => <String>{
  for (final SimpleIdentifier i in nodesOf<SimpleIdentifier>(scope)) i.name,
};

/// 只由数字字面量、`+ - * /`、括号与一元负号组成的常量表达式的值（如 `40`、`5.0`、
/// `48 * 1024 * 1024`）。含标识符 / 调用等别的成分一律 `fail`：守卫要钉的是字面量
/// 初值，不替生产代码做常量传播。
num numericValue(Expression e) => switch (e) {
  IntegerLiteral(:final int? value) when value != null => value,
  DoubleLiteral(:final double value) => value,
  ParenthesizedExpression(:final Expression expression) => numericValue(
    expression,
  ),
  PrefixExpression(:final Token operator, :final Expression operand)
      when operator.lexeme == '-' =>
    -numericValue(operand),
  BinaryExpression(
    :final Expression leftOperand,
    :final Token operator,
    :final Expression rightOperand,
  ) =>
    switch (operator.lexeme) {
      '+' => numericValue(leftOperand) + numericValue(rightOperand),
      '-' => numericValue(leftOperand) - numericValue(rightOperand),
      '*' => numericValue(leftOperand) * numericValue(rightOperand),
      '/' => numericValue(leftOperand) / numericValue(rightOperand),
      _ => fail('`${e.toSource()}` 含不支持的运算符 ${operator.lexeme}'),
    },
  _ => fail('`${e.toSource()}` 不是数字字面量常量表达式'),
};

/// [scope] 子树里全部命名实参 `label:` 的值，源码顺序。注释掉的实参不是 AST 节点，
/// 不算（正则扫原文时 `// stillFormat: x,` 照样命中，复审 #4785 实测）。
List<Expression> namedArgumentNodes(AstNode scope, String label) =>
    <Expression>[
      for (final NamedArgument a in nodesOf<NamedArgument>(scope))
        if (a.name.lexeme == label) a.argumentExpression,
    ];

/// [scope] 子树里名为 [name] 的调用：`name(...)`、`x.name(...)`、`Name(...)`、
/// `Name.ctor(...)`、`const Name(...)`，源码顺序（未解析 AST 里不带 `new` / `const` 的
/// `Name.ctor(...)` 是 target 为 `Name` 的方法调用，一并认）。级联段 `name..f(...)` 是对
/// `name` 求值后调 `f`，不是调用 `name`：取选择子链上一环（[chainReceiverOf]，级联段为
/// null），不取级联目标。
List<Expression> callsNamed(AstNode scope, String name) => <Expression>[
  for (final Expression e in nodesOf<Expression>(scope))
    if (_isCallTo(e, name)) e,
];

bool _isCallTo(Expression e, String name) => switch (e) {
  MethodInvocation(:final SimpleIdentifier methodName) =>
    methodName.name == name ||
        switch (chainReceiverOf(e)) {
          SimpleIdentifier(name: final String target) => target == name,
          _ => false,
        },
  InstanceCreationExpression(:final ConstructorName constructorName) =>
    constructorName.type.name.lexeme == name,
  _ => false,
};

/// 调用 [call]（[callsNamed] 的元素）的命名实参 `label:` 的值；没有返回 null。
Expression? namedArgumentOf(Expression call, String label) =>
    namedArgumentsOf(call)[label];

/// 字符串字面量 [e] 的值（相邻字符串拼起来）；带插值或不是字符串字面量一律 `fail`。
String stringValue(Expression e) {
  final String? value = switch (e) {
    SimpleStringLiteral() => e.value,
    AdjacentStrings() => e.stringValue,
    _ => null,
  };
  if (value == null) fail('`${e.toSource()}` 不是不带插值的字符串字面量');
  return value;
}
