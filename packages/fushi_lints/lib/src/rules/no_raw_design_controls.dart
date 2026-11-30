import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/no_raw_design_controls.dart';
import '../ratchet.dart';

/// `fushi/lib` 下禁止直接构造会绕过设计系统分派的原生 Material / Cupertino 控件。
///
/// 按解析出的**元素**判定（不看名字字面量），所以 `FushiSegmentedButton`、
/// `SegmentedButton.styleFrom`、注释和字符串都不算；别名导入、加前缀、typedef、
/// 构造函数 tear-off（`IconButton.new`）、点简写（`.filled(...)`）也逃不掉。
///
/// 「用到原控件」有四种形状，都算命中：
/// 0. 引用受管的框架顶层函数（`showDatePicker(...)`，调用与 tear-off 都算）；
/// 1. 引用受管控件自己的构造函数（调用、tear-off、重定向工厂）；
/// 2. 声明一个继承受管控件的类（`class X extends SegmentedButton<T>`，含经中间
///    类间接继承、`class X = Y with M`）——`super(...)` 不是构造表达式，但画
///    出来的就是原控件。kind 记作 `extends <控件>`，与构造分开计数：登记了继承
///    的实现文件不因此获准再去构造原控件；
/// 3. 构造别的包里继承受管控件的类（第三方的 `class Fancy extends Switch`，
///    以及框架自带的 `BackButton` / `CloseButton`——它们继承 IconButton）。
///    本包自己的子类不在这一条里：它的声明已由第 2 条管住。
///
/// 两种放行：
/// - [DesignControl.implementationLayer]：包装 / 设计系统实现文件，不限次数；
/// - [DesignControls.exemptions]：尚未迁移的存量，精确到文件、控件与个数，只减不增。
class NoRawDesignControls extends RatchetedRule {
  NoRawDesignControls()
    : super(DesignControls.ledger, description: '页面层裸 Material / Cupertino 控件');

  static const String ruleName = DesignControls.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    "Don't use the raw {0} here: {1}",
    correctionMessage:
        'Use the design-system component; only the component implementation '
        'may build the framework control (see '
        'packages/fushi_lints/lib/src/ledger/no_raw_design_controls.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} raw {0} use(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/no_raw_design_controls.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  /// 定义这些控件的库：拆包后的 `material_ui` / `cupertino_ui`，以及 SDK 内的
  /// 旧 `package:flutter/`（旧 import 本身另有 fushi_no_legacy_design_import 管）。
  static bool _isFrameworkLibrary(Uri uri) =>
      uri.isScheme('package') &&
      (uri.path.startsWith('material_ui/') ||
          uri.path.startsWith('cupertino_ui/') ||
          uri.path.startsWith('flutter/'));

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  /// [element] 是受管的框架控件时返回它的登记名，否则 null。
  static String? managedControl(InterfaceElement element) {
    final String? name = element.name;
    return name != null &&
            DesignControls.controls.containsKey(name) &&
            _isFrameworkLibrary(element.library.uri)
        ? name
        : null;
  }

  /// [element] 的父类链上（不含自己）第一个受管的框架控件；没有返回 null。
  static String? managedSuperclass(InterfaceElement element) {
    final Set<InterfaceElement> seen = <InterfaceElement>{element};
    InterfaceElement? current = element.supertype?.element;
    while (current != null && seen.add(current)) {
      final String? control = managedControl(current);
      if (control != null) return control;
      current = current.supertype?.element;
    }
    return null;
  }

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String path = repoRelativePath(context)!;
    final _Collector collector = _Collector(
      path,
      _packageOf(context.libraryElement?.uri),
    );
    unit.accept(collector);
    return collector.sites;
  }

  /// `package:<名字>/…` 的包名；别的 scheme 返回 null。
  static String? _packageOf(Uri? uri) =>
      uri != null && uri.isScheme('package') && uri.pathSegments.isNotEmpty
      ? uri.pathSegments.first
      : null;
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path, this.ownPackage);

  final String path;

  /// 正在分析的库所属的包；本包里的子类由声明处管，构造它不算命中。
  final String? ownPackage;

  final List<RuleSite> sites = <RuleSite>[];

  void _hit(AstNode node, String control, String kind, [String prefix = '']) {
    _add(node, DesignControls.controls[control]!, kind, prefix);
  }

  /// 实现层放行只问账本（[RuleLedger.uncounted]）：门跨提交比较的也是那一份。
  void _add(AstNode node, DesignControl spec, String kind, String prefix) {
    if (DesignControls.ledger.isUncounted(path, kind)) return;
    sites.add(RuleSite(node, kind, '$prefix${spec.why}'));
  }

  /// 引用了 [constructor]（调用 / tear-off / 重定向工厂 / 点简写）。
  void _constructorUse(AstNode node, Element? constructor) {
    if (constructor is! ConstructorElement) return;
    final InterfaceElement type = constructor.enclosingElement;
    final String? own = NoRawDesignControls.managedControl(type);
    if (own != null) {
      _hit(node, own, own);
      return;
    }
    if (NoRawDesignControls._packageOf(type.library.uri) == ownPackage) return;
    final String? inherited = NoRawDesignControls.managedSuperclass(type);
    if (inherited != null) {
      _hit(node, inherited, inherited, '${type.name} extends $inherited; ');
    }
  }

  /// 声明了一个父类链上有受管控件的类；[superclass] 是报告位置。
  void _subclass(AstNode superclass, InterfaceElement? declared) {
    if (declared == null) return;
    final String? control = NoRawDesignControls.managedSuperclass(declared);
    if (control != null) {
      _hit(
        superclass,
        control,
        DesignControls.subclassKind(control),
        'subclassing it still renders the raw control; ',
      );
    }
  }

  @override
  void visitConstructorName(ConstructorName node) {
    // 不再往下走：下面的标识符解析到同一个构造函数，会重复计数。
    _constructorUse(node, node.element);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    _constructorUse(node.constructorName, node.constructorName.element);
    node.typeArguments?.accept(this);
    node.argumentList.accept(this);
  }

  /// 没被解析器改写成 ConstructorReference 的 tear-off（`Card.filled`、
  /// `m.Switch.new` 落在 PrefixedIdentifier / PropertyAccess 里）：末尾标识符解析
  /// 到构造函数。报在整个 `类.名字` 表达式上。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is TopLevelFunctionElement) {
      final DesignControl? spec = DesignControls.functions[element.name];
      if (spec != null &&
          NoRawDesignControls._isFrameworkLibrary(element.library.uri)) {
        _add(node, spec, element.name!, '');
      }
      return;
    }
    if (element is! ConstructorElement) return;
    final AstNode? parent = node.parent;
    final bool isSelector =
        (parent is PrefixedIdentifier && parent.identifier == node) ||
        (parent is PropertyAccess && parent.propertyName == node);
    _constructorUse(isSelector ? parent! : node, node.element);
  }

  /// `super(...)` / `super.named(...)` 指向父类构造函数，但这一处已经由类声明的
  /// `extends <控件>` 命中表达，不再按构造另算一次。
  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    node.argumentList.accept(this);
  }

  /// 文档注释里的 `[Switch.new]` 是引用，不是使用；`show` / `hide` 组合子里的
  /// 名字同理。
  @override
  void visitComment(Comment node) {}

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final NamedType? superclass = node.extendsClause?.superclass;
    if (superclass != null) {
      _subclass(superclass, node.declaredFragment?.element);
    }
    super.visitClassDeclaration(node);
  }

  @override
  void visitClassTypeAlias(ClassTypeAlias node) {
    _subclass(node.superclass, node.declaredFragment?.element);
    super.visitClassTypeAlias(node);
  }
}
