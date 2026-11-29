import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/ops_gate_reads.dart';
import '../ratchet.dart';

/// 控制通道里读横切门状态的每一处都有着落（架构重构 C5）。
///
/// 按**解析出的元素**认读取面，不看变量名、不看文案：经局部变量转手（`final v =
/// appModel.moduleVisibility`）、经 `gates` 别名（`final OpGates g = context.gates;
/// g.isModuleOn(...)`）、经方法 tear-off 都落在同一个元素上，绕不过去。
///
/// | kind | 元素 |
/// |---|---|
/// | `module` | `AppModel.moduleVisibility` / `.moduleEnabled`、`OpGates.isModuleOn`、`isAiModuleEnabled`、`ModuleId.availableOn` |
/// | `readonly` | `AppModel.storageReadonly`、`FushiDatabase.writeGate`、`OpGates.isReadonly`、`StorageWriteGate` / `StorageReadonlyAuthority` / `ManagedFileWrites` 的任何成员 |
/// | `store` | `StoreRestrictedCapability.isAvailable` / `.availableOn` |
/// | `platform` | `hostPlatform`、`dart:io` 的 `Platform.isXxx` |
class OpsGateReadsRule extends RatchetedRule {
  OpsGateReadsRule()
    : super(OpsGateReads.ledger, description: '控制通道里读横切门状态的每一处都登记；拒绝调用只能声明门');

  static const String ruleName = OpsGateReads.ruleName;

  static const LintCode code = LintCode(
    ruleName,
    'Gate state read ({0}): {1}',
    correctionMessage:
        'To reject a call, declare the gate on the route (OpContext.gates: '
        'gates.module / gates.writes / gates.storeAllows / ...); CtlRoute.invoke '
        'runs it. A read that is not a gate (settings echo, list filtering) is '
        'registered per file in packages/fushi_lints/lib/src/ledger/ops_gate_reads.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} {0} site(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/ops_gate_reads.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String? path = repoRelativePath(context);
    if (path == null) return const <RuleSite>[];
    return <RuleSite>[
      for (final RuleSite site in opsGateReadSites(unit))
        if (!OpsGateReads.ledger.isUncounted(path, site.kind)) site,
    ];
  }
}

/// [unit] 里落在读取面上的全部读取（还没扣掉不计数的位置）。
List<RuleSite> opsGateReadSites(CompilationUnit unit) {
  final _Collector collector = _Collector();
  unit.accept(collector);
  return collector.sites;
}

const String _appModel = 'package:fushi/src/models/app_model.dart';
const String _opGates = 'package:fushi/src/ops/op_gates.dart';
const String _moduleId = 'package:fushi/src/models/module_id.dart';
const String _moduleRegistry = 'package:fushi/src/models/module_registry.dart';
const String _store = 'package:fushi/src/models/store_compliance.dart';
const String _hostPlatform = 'package:fushi/src/platform/host_platform.dart';
const String _database = 'package:fushi_core/src/database/database.dart';
const String _gate = 'package:fushi_core/src/database/storage_write_gate.dart';

/// 读取面：(库, 类名（顶层为 null）, 成员名（`*` = 任何成员）) → kind。
const List<(String, String?, String, String)> _surface =
    <(String, String?, String, String)>[
      (_appModel, 'AppModel', 'moduleVisibility', OpsGateReads.module),
      (_appModel, 'AppModel', 'moduleEnabled', OpsGateReads.module),
      (_opGates, 'OpGates', 'isModuleOn', OpsGateReads.module),
      (_moduleRegistry, null, 'isAiModuleEnabled', OpsGateReads.module),
      (_moduleId, 'ModuleId', 'availableOn', OpsGateReads.module),
      (_appModel, 'AppModel', 'storageReadonly', OpsGateReads.readonly),
      (_database, 'FushiDatabase', 'writeGate', OpsGateReads.readonly),
      (_opGates, 'OpGates', 'isReadonly', OpsGateReads.readonly),
      (_gate, 'StorageWriteGate', '*', OpsGateReads.readonly),
      (_gate, 'StorageReadonlyAuthority', '*', OpsGateReads.readonly),
      (_gate, 'ManagedFileWrites', '*', OpsGateReads.readonly),
      (_store, 'StoreRestrictedCapability', 'isAvailable', OpsGateReads.store),
      (_store, 'StoreRestrictedCapability', 'availableOn', OpsGateReads.store),
      (_hostPlatform, null, 'hostPlatform', OpsGateReads.platform),
    ];

/// [element] 落在读取面上时回它的 kind。
String? _kindOf(Element element) {
  final String? name = element.name;
  final LibraryElement? library = element.library;
  if (name == null || library == null) return null;
  final String uri = library.uri.toString();
  final Element? enclosing = element.enclosingElement;
  final String? owner = enclosing is InterfaceElement ? enclosing.name : null;
  if (uri == 'dart:io' && owner == 'Platform' && name.startsWith('is')) {
    return OpsGateReads.platform;
  }
  for (final (String lib, String? cls, String member, String kind)
      in _surface) {
    if (uri == lib && owner == cls && (member == '*' || member == name)) {
      return kind;
    }
  }
  return null;
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element == null) return;
    final String? kind = _kindOf(element);
    if (kind == null) return;
    sites.add(RuleSite(node, kind, '${node.name} reads the $kind gate state.'));
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}
}
