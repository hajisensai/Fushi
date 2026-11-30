import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/host_assembly_shape.dart';
import '../ratchet.dart';

/// 装配类的形状（架构重构 A3 / A4）：宿主把依赖交进来的那个类，「可以不给」只有 `HostSlot` 一种写法。
///
/// 标了 `@hostAssembly`（`package:fushi_engine/foundation/host_slot.dart` 的那个常量——按注解常量的
/// **类型**认，不看名字字面量）的类：
///
/// - 每个构造器的每个参数都不可省略（命名参数写 `required`，没有 `[可选位置参数]`）、类型不可空、没有
///   缺省值。类型取解析出的参数元素：`this.x` / `super.x` 取的是字段 / 父构造器参数的真实类型，类型
///   折几行写都一样；
/// - 没有工厂构造器；
/// - 没有公开的非 final 实例字段、公开的可空实例字段、公开的实例 setter（构造之后可改的钩子）。
///
/// 另外，构造器收 `HostSlot<…>` 参数的类必须标 `@hostAssembly`：新写一个装配类不靠人记得加标记。
///
/// 取代 `packages/fushi_engine/test/sync/host_assembly_shape_guard_test.dart` 里按行正则判的形状检查
/// （类型被 dart format 折行后它就看不见可空字段与 `this.x` 参数）。
class HostAssemblyShape extends RatchetedRule {
  HostAssemblyShape()
    : super(HostAssemblyShapes.ledger, description: '装配类的构造器与字段形状');

  static const String ruleName = HostAssemblyShapes.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Host assembly shape ({0}): {1}',
    correctionMessage:
        'A dependency the host may omit is a required HostSlot<T>; everything '
        'else is required, non-nullable and fixed at construction (see '
        'packages/fushi_engine/lib/foundation/host_slot.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} host-assembly {0} violation(s) in this file but '
        'found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/host_assembly_shape.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const String _hostSlotLibrary =
      'package:fushi_engine/foundation/host_slot.dart';

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector();
    unit.accept(collector);
    return collector.sites;
  }

  /// [annotation] 是不是 `@hostAssembly`：注解常量的类型是 host_slot.dart 里的 `HostAssemblyShape`。
  static bool isHostAssemblyMarker(Annotation annotation) {
    final DartObject? value = annotation.elementAnnotation
        ?.computeConstantValue();
    final DartType? type = value?.type;
    if (type is! InterfaceType) return false;
    final InterfaceElement element = type.element;
    return element.name == 'HostAssemblyShape' &&
        element.library.uri.toString() == _hostSlotLibrary;
  }

  /// [type] 是不是 host_slot.dart 里的 `HostSlot<…>`（含它的子类型 `HostProvided` 等）。
  static bool isHostSlot(DartType type) {
    if (type is! InterfaceType) return false;
    final List<InterfaceType> chain = <InterfaceType>[
      type,
      ...type.element.allSupertypes,
    ];
    return chain.any(
      (InterfaceType t) =>
          t.element.name == 'HostSlot' &&
          t.element.library.uri.toString() == _hostSlotLibrary,
    );
  }

  static bool isNullable(DartType type) =>
      type is DynamicType ||
      type is VoidType ||
      type is InvalidType ||
      type.nullabilitySuffix == NullabilitySuffix.question;
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  void _site(AstNode node, String kind, String detail) =>
      sites.add(RuleSite(node, kind, detail));

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final bool marked = node.metadata.any(
      HostAssemblyShape.isHostAssemblyMarker,
    );
    final String className = node.namePart.typeName.lexeme;
    final List<ClassMember> members = node.body.members;
    if (marked) {
      for (final ClassMember member in members) {
        switch (member) {
          case ConstructorDeclaration():
            _constructor(className, member);
          case FieldDeclaration():
            _fields(className, member);
          case MethodDeclaration(isSetter: true, isStatic: false):
            if (!member.name.lexeme.startsWith('_')) {
              _site(
                member,
                HostAssemblyShapes.publicSetter,
                '$className.${member.name.lexeme} is a public setter: an '
                'assembly is fixed at construction',
              );
            }
          default:
            break;
        }
      }
    } else {
      for (final ClassMember member in members) {
        if (member is! ConstructorDeclaration) continue;
        final ConstructorElement? element = member.declaredFragment?.element;
        if (element == null) continue;
        if (element.formalParameters.any(
          (FormalParameterElement p) => HostAssemblyShape.isHostSlot(p.type),
        )) {
          _site(
            node.namePart,
            HostAssemblyShapes.unmarkedAssembly,
            '$className takes a HostSlot but is not marked @hostAssembly',
          );
          break;
        }
      }
    }
    super.visitClassDeclaration(node);
  }

  void _constructor(String className, ConstructorDeclaration node) {
    final String label = node.name == null
        ? className
        : '$className.${node.name!.lexeme}';
    if (node.factoryKeyword != null) {
      _site(
        node,
        HostAssemblyShapes.factoryConstructor,
        '$label is a factory: an assembly has no "only what you need" entry',
      );
      return;
    }
    for (final FormalParameter parameter in node.parameters.parameters) {
      final FormalParameterElement? element =
          parameter.declaredFragment?.element;
      if (element == null) continue;
      final String name = element.name ?? '?';
      if (element.isOptional) {
        _site(
          parameter,
          HostAssemblyShapes.optionalParameter,
          '$label($name) can be omitted: make it required (a dependency the '
          'host may not have is a HostSlot<T>)',
        );
      }
      if (HostAssemblyShape.isNullable(element.type)) {
        _site(
          parameter,
          HostAssemblyShapes.nullableParameter,
          '$label($name) has the nullable type ${element.type}: use a '
          'HostSlot<T> for a dependency the host may not have',
        );
      }
      if (element.hasDefaultValue) {
        _site(
          parameter,
          HostAssemblyShapes.defaultValue,
          '$label($name) has a default value: the host has to say it',
        );
      }
    }
  }

  void _fields(String className, FieldDeclaration node) {
    if (node.isStatic) return;
    for (final VariableDeclaration variable in node.fields.variables) {
      final String name = variable.name.lexeme;
      if (name.startsWith('_')) continue;
      final Element? element = variable.declaredFragment?.element;
      if (element is! FieldElement) continue;
      if (!element.isFinal) {
        _site(
          variable,
          HostAssemblyShapes.publicMutableField,
          '$className.$name is a public writable field: pass it at '
          'construction and keep it final',
        );
      }
      if (HostAssemblyShape.isNullable(element.type)) {
        _site(
          variable,
          HostAssemblyShapes.publicNullableField,
          '$className.$name has the nullable type ${element.type}: use a '
          'HostSlot<T>',
        );
      }
    }
  }
}
