import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../code_visitor.dart';
import '../ledger/storage_write_access.dart';
import '../ratchet.dart';

/// 每个开库点都说清它归不归存储只读门（架构重构 C5）。
///
/// 只读判据是进程级的唯一来源（`StorageReadonlyAuthority`，宿主在主 isolate 持有），
/// 库连接在打开时登记（`FushiDatabase.open(..., access: StorageWriteAccess.gated(...))`）。
/// 本规则按**解析出的构造函数 / 方法元素**判，不看变量名：
/// - `FushiDatabase.open` / `.openFile` / `.openExecutor` 的 `access` 实参不是当场构造的
///   `StorageWriteAccess.gated(...)`（豁免、经变量 / 函数转手、tear-off 看不见实参）→
///   `exempt_open`，按账本逐文件计数；
/// - 测试专用的 `FushiDatabase(...)` / `.atFile` / `.forTesting`（含 tear-off、点简写）→
///   `test_open`，产品代码里一律报；
/// - 构造 `StorageReadonlyAuthority`（`authority`）、引用 `ManagedFileWrites.install`
///   （`install`）：判据只有宿主那一个，按账本计数。
class StorageWriteAccessRule extends RatchetedRule {
  StorageWriteAccessRule()
    : super(
        StorageWriteAccessLedger.ledger,
        description: '开库点说清归不归存储只读门；只读判据只有宿主那一个',
      );

  static const String ruleName = StorageWriteAccessLedger.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Storage write access ({0}): {1}',
    correctionMessage:
        'Open product databases with FushiDatabase.open/openFile/openExecutor '
        'and access: StorageWriteAccess.gated(<the host authority>); register a '
        'justified exemption in '
        'packages/fushi_lints/lib/src/ledger/storage_write_access.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/storage_write_access.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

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
}

const String _databaseLibrary = 'package:fushi_core/src/database/database.dart';
const String _gateLibrary =
    'package:fushi_core/src/database/storage_write_gate.dart';

bool _isClass(InterfaceElement? element, String name, String library) =>
    element != null &&
    element.name == name &&
    element.library.uri.toString() == library;

const Set<String> _productOpens = <String>{'open', 'openFile', 'openExecutor'};
const Set<String> _testOpens = <String>{'new', 'atFile', 'forTesting'};

class _Collector extends CodeVisitor {
  final List<RuleSite> sites = <RuleSite>[];

  /// 已经按实参判过的构造名（`InstanceCreationExpression` / 点简写里的那一个），
  /// [visitConstructorName] 不再重复计。
  final Set<AstNode> _handled = <AstNode>{};

  void _creation(
    AstNode reportAt,
    ConstructorElement? constructor,
    ArgumentList? arguments,
  ) {
    if (constructor == null) return;
    final InterfaceElement type = constructor.enclosingElement;
    final String? name = constructor.name;
    if (_isClass(type, 'FushiDatabase', _databaseLibrary)) {
      if (_testOpens.contains(name)) {
        sites.add(
          RuleSite(
            reportAt,
            StorageWriteAccessLedger.testOpen,
            'FushiDatabase${name == 'new' ? '' : '.$name'} is test-only.',
            allowable: false,
          ),
        );
      } else if (_productOpens.contains(name) && !_gatedAccess(arguments)) {
        sites.add(
          RuleSite(
            reportAt,
            StorageWriteAccessLedger.exemptOpen,
            'this database is not registered with the storage readonly '
            'authority.',
          ),
        );
      }
    } else if (_isClass(type, 'StorageReadonlyAuthority', _gateLibrary)) {
      sites.add(
        RuleSite(
          reportAt,
          StorageWriteAccessLedger.authority,
          'the readonly authority is process-wide and owned by the host.',
        ),
      );
    }
  }

  /// `access:` 实参是当场构造的 `StorageWriteAccess.gated(...)`。
  static bool _gatedAccess(ArgumentList? arguments) {
    if (arguments == null) return false;
    for (final Argument argument in arguments.arguments) {
      if (argument is! NamedArgument || argument.name.lexeme != 'access') {
        continue;
      }
      final Expression value = argument.argumentExpression.unParenthesized;
      final ConstructorElement? constructor = switch (value) {
        InstanceCreationExpression(:final ConstructorName constructorName) =>
          constructorName.element,
        DotShorthandConstructorInvocation(
          :final SimpleIdentifier constructorName,
        ) =>
          constructorName.element is ConstructorElement
              ? constructorName.element! as ConstructorElement
              : null,
        _ => null,
      };
      return constructor != null &&
          constructor.name == 'gated' &&
          _isClass(
            constructor.enclosingElement,
            'StorageWriteAccess',
            _gateLibrary,
          );
    }
    return false;
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _handled.add(node.constructorName);
    _creation(
      node.constructorName,
      node.constructorName.element,
      node.argumentList,
    );
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    final Element? element = node.constructorName.element;
    if (element is ConstructorElement) {
      _creation(node, element, node.argumentList);
    }
    node.typeArguments?.accept(this);
    node.argumentList.accept(this);
  }

  /// 构造函数 tear-off（`FushiDatabase.open`、`StorageReadonlyAuthority.new`）：看不见
  /// 实参，按没登记算。
  @override
  void visitConstructorName(ConstructorName node) {
    if (_handled.contains(node)) return;
    _creation(node, node.element, null);
  }

  /// 没被改写成 ConstructorReference 的 tear-off，以及 `ManagedFileWrites.install`。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is MethodElement &&
        element.name == 'install' &&
        element.enclosingElement is InterfaceElement &&
        _isClass(
          element.enclosingElement! as InterfaceElement,
          'ManagedFileWrites',
          _gateLibrary,
        )) {
      sites.add(
        RuleSite(
          node,
          StorageWriteAccessLedger.install,
          'only the host installs the readonly authority for managed files.',
        ),
      );
      return;
    }
    if (element is! ConstructorElement) return;
    final AstNode? parent = node.parent;
    if (parent is ConstructorName) return;
    final bool isSelector =
        (parent is PrefixedIdentifier && parent.identifier == node) ||
        (parent is PropertyAccess && parent.propertyName == node);
    _creation(isSelector ? parent! : node, element, null);
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}

  /// 构造函数之间的重定向（`: this.open(...)`）不是开库点。
  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    node.argumentList.accept(this);
  }
}
