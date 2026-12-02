import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 递归进子节点、会走进文档注释的 analyzer 访问器。
const Set<String> _recursiveVisitors = <String>{
  'RecursiveAstVisitor',
  'GeneralizingAstVisitor',
  'UnifyingAstVisitor',
  'BreadthFirstVisitor',
};

/// 不进文档注释的共享基类（`lib/src/code_visitor.dart`）。
const Set<String> _codeVisitors = <String>{
  'CodeVisitor',
  'CodeGeneralizingVisitor',
};

/// `lib/` 里每个递归访问器都继承 `CodeVisitor` / `CodeGeneralizingVisitor`（不进文档注释）：文档注释里的
/// `[_onEvent]` 是 `CommentReference`，按元素判的访问器走进去会把它当成 tear-off /
/// 构造 / 读写（值流因此曾把事件处理函数的形参判成来源未知，播放意图规则误报）。
/// 按解析出的父类型判，不按类名文本。
void main() {
  test('lib/ 里的递归访问器都继承 CodeVisitor / CodeGeneralizingVisitor', () async {
    final String lib = p.normalize(p.join(Directory.current.path, 'lib'));
    final AnalysisContextCollection collection = AnalysisContextCollection(
      includedPaths: <String>[lib],
    );
    final List<String> offenders = <String>[];
    int checked = 0;
    for (final context in collection.contexts) {
      for (final String path in context.contextRoot.analyzedFiles()) {
        if (!path.endsWith('.dart')) continue;
        final SomeResolvedUnitResult result = await context.currentSession
            .getResolvedUnit(path);
        if (result is! ResolvedUnitResult) continue;
        for (final ClassDeclaration d
            in result.unit.declarations.whereType<ClassDeclaration>()) {
          final ClassElement? c = d.declaredFragment?.element;
          if (c == null) continue;
          final bool recursive = c.allSupertypes.any(
            (InterfaceType t) =>
                _recursiveVisitors.contains(t.element.name) &&
                t.element.library.uri.toString().startsWith(
                  'package:analyzer/',
                ),
          );
          if (!recursive) continue;
          checked++;
          final bool viaCodeVisitor =
              _codeVisitors.contains(c.name) ||
              c.allSupertypes.any(
                (InterfaceType t) =>
                    _codeVisitors.contains(t.element.name) &&
                    t.element.library.uri.toString() ==
                        'package:fushi_lints/src/code_visitor.dart',
              );
          if (!viaCodeVisitor) {
            offenders.add('${p.relative(path, from: lib)}: ${c.name}');
          }
        }
      }
    }
    expect(checked, greaterThan(10), reason: '没找到访问器：解析没生效');
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  // `MethodInvocation` / `PropertyAccess` / `IndexExpression` 的 `.target` 在级联段里是
  // null（接收者在外层 `CascadeExpression.target`）。规则拿它当「有没有接收者」/「接收者
  // 是谁」，碰到级联就判反（PR #4783 复审：`backend..pauseTorrent(id)` 让 app 侧守卫漏网；
  // 同一写法在 remote_json_parse 的隐式 this 判据、seek_landing_guess 的 DateTime 接收者、
  // raw_pref_access 的隐式 this 判据等处都有）。语义上的接收者一律 `realTarget`；按树结构
  // 走子节点 / 判子节点位置才用 `syntacticReceiver`（lib/src/syntactic_receiver.dart，
  // 唯一允许读 `.target` 的地方）。按解析出的接收者静态类型判，不按变量名。
  test('lib/ 里不直接读调用 / 属性访问 / 下标的 .target（语义用 realTarget）', () async {
    final String lib = p.normalize(p.join(Directory.current.path, 'lib'));
    final String helper = p.join(lib, 'src', 'syntactic_receiver.dart');
    final AnalysisContextCollection collection = AnalysisContextCollection(
      includedPaths: <String>[lib],
    );
    final List<String> offenders = <String>[];
    int helperHits = 0;
    for (final context in collection.contexts) {
      for (final String path in context.contextRoot.analyzedFiles()) {
        if (!path.endsWith('.dart')) continue;
        final SomeResolvedUnitResult result = await context.currentSession
            .getResolvedUnit(path);
        if (result is! ResolvedUnitResult) continue;
        final _TargetReads scan = _TargetReads();
        result.unit.accept(scan);
        if (p.equals(path, helper)) {
          helperHits = scan.hits.length;
          continue;
        }
        for (final AstNode n in scan.hits) {
          final int line = result.lineInfo.getLocation(n.offset).lineNumber;
          offenders.add('${p.relative(path, from: lib)}:$line  $n');
        }
      }
    }
    // 对照：判据认得 helper 本体里的三处读（没被改成什么都认不出）。
    expect(helperHits, 3, reason: '判据没认出 syntactic_receiver.dart 里的 .target');
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}

/// analyzer 里 `.target` 在级联段为 null 的节点类型。
const Set<String> _cascadable = <String>{
  'MethodInvocation',
  'PropertyAccess',
  'IndexExpression',
};

bool _isCascadable(DartType? type) =>
    type is InterfaceType &&
    _cascadable.contains(type.element.name) &&
    type.element.library.uri.toString().startsWith('package:analyzer/');

/// 读 `.target`（`x.target` / `x?.target` / `(…).target`）且接收者是 [_cascadable]，
/// 或对这三种节点的对象模式解构出 `target`。
class _TargetReads extends RecursiveAstVisitor<void> {
  final List<AstNode> hits = <AstNode>[];

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.name == 'target' &&
        _isCascadable(node.prefix.staticType)) {
      hits.add(node);
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.name == 'target' &&
        _isCascadable(node.realTarget.staticType)) {
      hits.add(node);
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitObjectPattern(ObjectPattern node) {
    if (_isCascadable(node.type.type)) {
      for (final PatternField f in node.fields) {
        if (f.effectiveName == 'target') hits.add(f);
      }
    }
    super.visitObjectPattern(node);
  }
}
