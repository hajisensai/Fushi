import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/stored_path_untyped_leak.dart';
import '../ratchet.dart';

/// fushi_core 的 `StoredPath` 值不许流进「不看类型」的地方：字符串插值、形参类型是
/// `Object` / `Object?` / `dynamic` 的实参（`jsonEncode`、`print`、`Object.hash` 的兄弟等）、
/// 元素类型是 `Object` / `Object?` / `dynamic` 的集合字面量元素（JSON 清单、指纹数组），以及
/// 显式 `toString()`。
///
/// 被守住的那类问题：v183 D2 把路径列的 Dart 类型从 `String` 换成 `StoredPath` 后，凡是
/// 原来把路径列直接塞进 `Map<String, Object?>` 再 `jsonEncode` 的（互联 / 备份清单、撤销
/// 指纹），类型检查照样通过，运行时才抛「Converting object to an encodable object
/// failed」；插值进字符串的则静默变成 `StoredPath(fushi-root://…)` 当路径用。调用方必须
/// 显式选一种形态：本机路径 `rootRegistry.tryResolve` / `localPathOrEmpty`（起名字用 `storedPathNamingText`），或库内文本 `encode()`。
class StoredPathUntypedLeak extends RatchetedRule {
  StoredPathUntypedLeak()
    : super(StoredPathUntypedLeaks.ledger, description: '路径值显式换算');

  static const String ruleName = StoredPathUntypedLeaks.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't pass a StoredPath where any object is accepted ({0}): {1}",
    correctionMessage:
        'Convert explicitly: rootRegistry.tryResolve / localPathOrEmpty for the '
        'local path, or encode() for the stored text.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} untyped StoredPath use(s) ({0}) in this file '
        'but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/stored_path_untyped_leak.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const String _storedPathLibrary =
      'package:fushi_core/src/storage/stored_path.dart';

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

  /// [type] 是不是 fushi_core 的 `StoredPath`（含子类、可空）。
  static bool isStoredPath(DartType? type) {
    if (type is! InterfaceType) return false;
    for (final InterfaceType t in <InterfaceType>[
      type,
      ...type.allSupertypes,
    ]) {
      if (t.element.name == 'StoredPath' &&
          t.element.library.uri.toString() == _storedPathLibrary) {
        return true;
      }
    }
    return false;
  }

  /// [type] 接受任何对象（`dynamic` / `Object` / `Object?`），即不按类型把关。
  static bool acceptsAnything(DartType? type) {
    if (type == null) return false;
    if (type is DynamicType) return true;
    return type.isDartCoreObject;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  void _report(AstNode node, String where) {
    sites.add(
      RuleSite(
        node,
        StoredPathUntypedLeaks.untypedUseKind,
        'a StoredPath reaches $where without an explicit conversion.',
      ),
    );
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'toString' &&
        node.argumentList.arguments.isEmpty &&
        StoredPathUntypedLeak.isStoredPath(node.realTarget?.staticType)) {
      _report(node.methodName, 'toString()');
    }
    // `paths.whereType<String>()`：元素是 StoredPath 的序列里筛 String，永远筛空——把
    // 路径列从 String 换成 StoredPath 后，原来「去掉 null」的写法静默变成「全丢」。
    final NodeList<TypeAnnotation>? typeArgs = node.typeArguments?.arguments;
    if (node.methodName.name == 'whereType' &&
        typeArgs != null &&
        typeArgs.length == 1 &&
        _neverMatches(
          _iterableElementType(node.realTarget?.staticType),
          typeArgs.first.type,
        )) {
      _report(node.methodName, 'a whereType filter that never matches');
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitIsExpression(IsExpression node) {
    // `row.path is String`：同一类，类型测试恒假（或 `is!` 恒真）。
    if (_neverMatches(node.expression.staticType, node.type.type)) {
      _report(node.type, 'a type test that never matches');
    }
    super.visitIsExpression(node);
  }

  /// [from] 是 StoredPath，而 [to] 既不是 StoredPath 家族也不是顶类型：测试恒不成立。
  static bool _neverMatches(DartType? from, DartType? to) =>
      StoredPathUntypedLeak.isStoredPath(from) &&
      to != null &&
      !StoredPathUntypedLeak.isStoredPath(to) &&
      !StoredPathUntypedLeak.acceptsAnything(to) &&
      !_isStoredPathSupertype(to);

  /// `Comparable` / `Object` 之类 StoredPath 也实现的类型不算「恒不成立」。
  static bool _isStoredPathSupertype(DartType to) =>
      to is InterfaceType &&
      to.element.name == 'Object' &&
      to.element.library.uri.toString() == 'dart:core';

  static DartType? _iterableElementType(DartType? type) {
    if (type is! InterfaceType) return null;
    for (final InterfaceType t in <InterfaceType>[
      type,
      ...type.allSupertypes,
    ]) {
      if (t.element.name == 'Iterable' &&
          t.element.library.uri.toString() == 'dart:core' &&
          t.typeArguments.length == 1) {
        return t.typeArguments.first;
      }
    }
    return null;
  }

  @override
  void visitInterpolationExpression(InterpolationExpression node) {
    if (StoredPathUntypedLeak.isStoredPath(node.expression.staticType)) {
      _report(node.expression, 'a string interpolation');
    }
    super.visitInterpolationExpression(node);
  }

  @override
  void visitArgumentList(ArgumentList node) {
    final AstNode? invocation = node.parent;
    if (_isHashCall(invocation) || _isStoredPathKeyedLookup(invocation)) {
      super.visitArgumentList(node);
      return;
    }
    for (final Argument argument in node.arguments) {
      final Expression value = argument.argumentExpression;
      if (!StoredPathUntypedLeak.isStoredPath(value.staticType)) continue;
      final DartType? parameterType = argument.correspondingParameter?.type;
      if (StoredPathUntypedLeak.acceptsAnything(parameterType)) {
        _report(value, 'an Object?/dynamic parameter');
      }
    }
    super.visitArgumentList(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    // `map[path]`：`Map.operator []` 的形参是 `Object?`，键类型不是 StoredPath 的表拿它查
    // 永远查不到（与 `contains` / `remove` 同一类）。
    if (StoredPathUntypedLeak.isStoredPath(node.index.staticType) &&
        !_hasStoredPathTypeArgument(node.realTarget.staticType) &&
        StoredPathUntypedLeak.acceptsAnything(
          node.index.correspondingParameter?.type,
        )) {
      _report(node.index, 'a lookup in a collection not keyed by StoredPath');
    }
    super.visitIndexExpression(node);
  }

  /// 元素 / 键类型本身就是 StoredPath 的集合上的按值查找（`Set<StoredPath>.contains`、
  /// `Map<StoredPath, V>.remove` …）：`Object?` 形参是集合 API 的签名，比的就是 StoredPath
  /// 的值相等，不是泄漏。键类型是别的（`Set<String>`）时照报——那正是查不到的那类 bug。
  static bool _isStoredPathKeyedLookup(AstNode? invocation) {
    if (invocation is! MethodInvocation) return false;
    return _hasStoredPathTypeArgument(invocation.realTarget?.staticType);
  }

  static bool _hasStoredPathTypeArgument(DartType? type) {
    if (type is! InterfaceType) return false;
    return type.typeArguments.any(StoredPathUntypedLeak.isStoredPath);
  }

  /// `Object.hash` / `hashAll` / `identical` 按值的 `==` / `hashCode` 用，不是泄漏。
  static bool _isHashCall(AstNode? invocation) {
    if (invocation is! MethodInvocation) return false;
    final String name = invocation.methodName.name;
    final Uri? library = invocation.methodName.element?.library?.uri;
    if (library == null || library.toString() != 'dart:core') return false;
    return name == 'hash' ||
        name == 'hashAll' ||
        name == 'hashAllUnordered' ||
        name == 'identical';
  }

  @override
  void visitListLiteral(ListLiteral node) {
    final DartType? type = node.staticType;
    if (type is InterfaceType && type.typeArguments.length == 1) {
      _checkElements(node.elements, type.typeArguments.first, null);
    }
    super.visitListLiteral(node);
  }

  @override
  void visitSetOrMapLiteral(SetOrMapLiteral node) {
    final DartType? type = node.staticType;
    if (type is InterfaceType) {
      final List<DartType> args = type.typeArguments;
      if (node.isMap && args.length == 2) {
        _checkElements(node.elements, args[0], args[1]);
      } else if (node.isSet && args.length == 1) {
        _checkElements(node.elements, args[0], null);
      }
    }
    super.visitSetOrMapLiteral(node);
  }

  /// 集合元素：[keyOrElement] 是 list / set 元素类型或 map 键类型，[value] 是 map 值类型。
  void _checkElements(
    Iterable<CollectionElement> elements,
    DartType keyOrElement,
    DartType? value,
  ) {
    for (final CollectionElement element in elements) {
      switch (element) {
        case IfElement():
          _checkElements(
            <CollectionElement>[
              element.thenElement,
              if (element.elseElement case final CollectionElement e) e,
            ],
            keyOrElement,
            value,
          );
        case ForElement():
          _checkElements(
            <CollectionElement>[element.body],
            keyOrElement,
            value,
          );
        case MapLiteralEntry():
          if (value != null) {
            _checkExpression(element.key, keyOrElement);
            _checkExpression(element.value, value);
          }
        case Expression():
          _checkExpression(element, keyOrElement);
        default:
          break;
      }
    }
  }

  void _checkExpression(Expression expression, DartType slot) {
    if (StoredPathUntypedLeak.acceptsAnything(slot) &&
        StoredPathUntypedLeak.isStoredPath(expression.staticType)) {
      _report(expression, 'an Object?/dynamic collection element');
    }
  }
}
