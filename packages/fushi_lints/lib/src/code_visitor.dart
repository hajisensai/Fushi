import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// 规则与值流共用的递归访问器：只走代码，不进文档注释。
///
/// 文档注释里的 `[_onEvent]`、`[Switch.new]` 在 AST 里也是标识符（`CommentReference`），
/// 解析得出元素，却不是调用、tear-off、读或写。按元素判的访问器一旦走进去，就会把一条
/// 注释当成「这个私有方法被 tear-off 到别处」（值流因此把它的形参判成来源未知）、「这个
/// 控件被构造了」之类。所以 `lib/` 里的递归访问器一律继承本类（要按节点大类分派的继承
/// [CodeGeneralizingVisitor]），不直接继承 analyzer 的递归访问器
/// （`test/code_visitor_guard_test.dart` 守）。
abstract class CodeVisitor extends RecursiveAstVisitor<void> {
  @override
  void visitComment(Comment node) {}
}

/// [CodeVisitor] 的 [GeneralizingAstVisitor] 版：按节点大类（`visitExpression`、
/// `visitDirective`……）分派，同样不进文档注释（[GeneralizingAstVisitor] 默认把
/// `Comment` 当普通节点走进去）。
abstract class CodeGeneralizingVisitor extends GeneralizingAstVisitor<void> {
  @override
  void visitComment(Comment node) {}
}
