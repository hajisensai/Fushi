/// 查词宿主「撤查词暂停标记」声明扫描（`close_popup_after_mining_test.dart` 的结构约束）。
///
/// 纯 Dart，不 import flutter_test，守卫与临时变异脚本共用同一份判据。源码用
/// `package:analyzer` 的 [parseString] 解析成**未解析 AST**：宿主按类头判（`extends
/// BaseSourcePageState<…>` 或 `with` 列表里有 `DictionaryPageMixin`），方法体按语法树
/// 判空——注释不是语句，`{ // nothing }` 与 `{}` 一样是空体；`=> null`、只有
/// `;` / `return;` 的块同样算空。注解写几个、写在哪都不影响。
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

/// 一个查词宿主类对 `dropLookupPauseMark` 的声明情况。
final class LookupPauseHost {
  const LookupPauseHost(
    this.className, {
    required this.declared,
    required this.empty,
  });

  /// 宿主类名。
  final String className;

  /// 类体里有没有 `dropLookupPauseMark` 的具体实现（抽象声明不算）。
  final bool declared;

  /// 实现是空体（不撤任何东西）。[declared] 为 false 时恒为 false。
  final bool empty;
}

/// [source] 里的全部查词宿主类，按出现顺序。
List<LookupPauseHost> scanLookupPauseHosts(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<LookupPauseHost> hosts = <LookupPauseHost>[];
  for (final CompilationUnitMember m in unit.declarations) {
    if (m is! ClassDeclaration || !_isLookupHost(m)) continue;
    MethodDeclaration? drop;
    for (final ClassMember c in m.body.members) {
      if (c is MethodDeclaration &&
          c.name.lexeme == 'dropLookupPauseMark' &&
          c.body is! EmptyFunctionBody) {
        drop = c;
      }
    }
    hosts.add(
      LookupPauseHost(
        m.namePart.typeName.lexeme,
        declared: drop != null,
        empty: drop != null && _isEmptyBody(drop.body),
      ),
    );
  }
  return hosts;
}

bool _isLookupHost(ClassDeclaration c) {
  final NamedType? superclass = c.extendsClause?.superclass;
  if (superclass != null && superclass.name.lexeme == 'BaseSourcePageState') {
    return true;
  }
  final WithClause? with_ = c.withClause;
  if (with_ == null) return false;
  return with_.mixinTypes.any(
    (NamedType t) => t.name.lexeme == 'DictionaryPageMixin',
  );
}

/// 方法体不做任何事：块里没有语句（或只有 `;` / 不带值的 `return;`），或 `=> null`。
bool _isEmptyBody(FunctionBody body) => switch (body) {
  BlockFunctionBody(:final Block block) => block.statements.every(
    (Statement s) =>
        s is EmptyStatement || (s is ReturnStatement && s.expression == null),
  ),
  ExpressionFunctionBody(:final Expression expression) =>
    expression.unParenthesized is NullLiteral,
  _ => false,
};
