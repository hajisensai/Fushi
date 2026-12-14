/// `DynamicLibrary.open(...)` / `DynamicLibrary.process()` 调用点扫描
/// （`native_library_loader_guard_test.dart` 的结构判据）。
///
/// 纯 Dart，不 import flutter_test。源码用 `package:analyzer` 的 [parseString] 解析成
/// **未解析 AST**，按语法树认调用与实参，不按文本猜：注释、字符串里的 `DynamicLibrary.open(`
/// 不算，`dart format` 折行、相邻字面量拼接（`'user' '32.dll'`）都照样认得。
///
/// 每处调用分三种：
/// * [DynamicLibraryOpenKind.named]：`open` 的实参是不带插值的字符串字面量（含相邻拼接），
///   开的是哪个库在源码里写死了——[DynamicLibraryOpen.name] 就是它；
/// * [DynamicLibraryOpenKind.computed]：`open` 的实参是算出来的（变量、插值、函数调用），
///   或者 `DynamicLibrary.open` 被当函数值传走——开哪个库源码里看不出来；
/// * [DynamicLibraryOpenKind.process]：`DynamicLibrary.process()`，进程符号表（iOS 上第一方库
///   静态链进来后也在这里，所以同样看不出是谁的符号）。
///
/// 与设计系统无关，纯测试工具。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ast_receiver.dart';

/// 一处调用开的是什么。
enum DynamicLibraryOpenKind { named, computed, process }

/// 源码里的一处 `DynamicLibrary.open` / `DynamicLibrary.process`。
class DynamicLibraryOpen {
  const DynamicLibraryOpen({required this.line, required this.kind, this.name});

  /// 所在行（1 起算）。
  final int line;

  final DynamicLibraryOpenKind kind;

  /// [DynamicLibraryOpenKind.named] 时实参的字面量值，否则为 null。
  final String? name;

  @override
  String toString() => switch (kind) {
    DynamicLibraryOpenKind.named => "$line: open('$name')",
    DynamicLibraryOpenKind.computed => '$line: open(<computed>)',
    DynamicLibraryOpenKind.process => '$line: process()',
  };
}

/// [source] 里的全部 `DynamicLibrary.open` / `DynamicLibrary.process`，按出现顺序。
List<DynamicLibraryOpen> dynamicLibraryOpens(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _OpenVisitor visitor = _OpenVisitor(unit);
  unit.accept(visitor);
  return visitor.found;
}

class _OpenVisitor extends RecursiveAstVisitor<void> {
  _OpenVisitor(this.unit);

  final CompilationUnit unit;
  final List<DynamicLibraryOpen> found = <DynamicLibraryOpen>[];

  int _line(AstNode node) => unit.lineInfo.getLocation(node.offset).lineNumber;

  /// `DynamicLibrary` 或带前缀的 `ffi.DynamicLibrary`。
  static bool _isDynamicLibrary(Expression? target) => switch (target) {
    SimpleIdentifier(:final String name) => name == 'DynamicLibrary',
    PrefixedIdentifier(:final SimpleIdentifier identifier) =>
      identifier.name == 'DynamicLibrary',
    _ => false,
  };

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String method = node.methodName.name;
    if (_isDynamicLibrary(receiverOf(node)) &&
        (method == 'open' || method == 'process')) {
      if (method == 'process') {
        found.add(
          DynamicLibraryOpen(
            line: _line(node),
            kind: DynamicLibraryOpenKind.process,
          ),
        );
      } else {
        final List<Argument> args = node.argumentList.arguments;
        final Expression? first = args.isEmpty
            ? null
            : args.first.argumentExpression;
        final String? literal = first is StringLiteral
            ? first.stringValue
            : null;
        found.add(
          DynamicLibraryOpen(
            line: _line(node),
            kind: literal == null
                ? DynamicLibraryOpenKind.computed
                : DynamicLibraryOpenKind.named,
            name: literal,
          ),
        );
      }
    }
    super.visitMethodInvocation(node);
  }

  /// `DynamicLibrary.open` / `.process` 当函数值传走（tear-off）：开什么看不出来。
  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    _tearOff(node, node.prefix, node.identifier.name);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    _tearOff(node, receiverOf(node), node.propertyName.name);
    super.visitPropertyAccess(node);
  }

  void _tearOff(AstNode node, Expression? target, String member) {
    if (!_isDynamicLibrary(target)) return;
    if (member != 'open' && member != 'process') return;
    found.add(
      DynamicLibraryOpen(
        line: _line(node),
        kind: member == 'process'
            ? DynamicLibraryOpenKind.process
            : DynamicLibraryOpenKind.computed,
      ),
    );
  }
}
