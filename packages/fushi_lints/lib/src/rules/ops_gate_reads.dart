import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/ops_gate_reads.dart';
import '../ratchet.dart';

/// 控制通道里读横切门状态的每一处都有着落（架构重构 C5）。
///
/// **不变式**：`lib/src/ops/`（`op_gates.dart` 除外）里，凡是**引用**（调用、tear-off、
/// 取值）解析到门状态读取面上的元素——读取面含判据的**底层原语**：通用偏好读取口
/// （`PrefStore.getPref` 及其全部实现 / 覆写、`PreferencesRepository.containsKey`、
/// `FushiDatabase` 按键 / 前缀读偏好表的成员与偏好表本身），**键无论怎么来**——或常量值
/// 等于门状态键的表达式，都算一处读取，逐文件按种类登记。
///
/// 判据只看**被引用的元素**，所以值经什么数据流到达都不影响结论：
/// - 原语的接收者经局部变量 / 字段 / 集合元素转手、静态类型换成接口（`PrefStore`）、
///   原语经 tear-off 存进变量 / 字段 / 列表 / 闭包再调，引用处解析出的都是同一个原语；
/// - 键经插值、运行时拼接、参数、集合元素、闭包返回值传进原语，不影响「调用了原语」这
///   一事实（键能静态算出是门状态键时，那个常量表达式另记一处 module / readonly）。
///
/// **边界**（超出静态分析，按行为守）：`dynamic` 接收者上的调用、`Function.apply` 与
/// `noSuchMethod` 解析不出元素；原语对象（偏好仓库）作为参数注入到 `lib/src/ops/` 之外
/// 的库、在那里被读，不在本规则作用域内——那是别的子系统自己的读取。拒绝调用的门由
/// `CtlRoute.invoke` 执行，门的回包由 `fushi/test/ops/route_gate_replies_test.dart` 与
/// develop 基线逐路由对照守住：处理器里经上述边界手写的门会让回包偏离基线。
///
/// 按**解析出的元素与常量值**认读取面，不看变量名、不看文案：
/// - 经局部变量转手（`final v = appModel.moduleVisibility`）、经 `gates` 别名
///   （`final OpGates g = context.gates; g.isModuleOn(...)`）、经方法 tear-off 都落在同一个
///   元素上；
/// - 判据的**底层来源**也在读取面上：`prefsRepo.moduleEnabled(...)`、`ModuleVisibility`
///   的任何成员、`ModuleId.prefKey`（拿去 `getPref` 就是手写模块门）、只读偏好的读写口
///   `MigrationReadonlyPref`；
/// - 偏好键本身按**值**认：表达式（字面量、相邻字符串、`+` 拼接、指向常量的标识符）的常量
///   值等于某个模块开关键或只读偏好键，就算读那种状态——`getPref('module_video_enabled')`、
///   `getPref('migration_readonly_v1')` 也绕不过去。键的值不在规则里抄一份，而是从声明处
///   （`ModuleId` 各枚举值的 `prefKey`、`migration_readonly.dart` 的键常量）经被分析文件的
///   import 闭包取常量值。
///
/// 读取面上的成员接在另一处读取面之后（`app.moduleVisibility.isEnabled(m)`）只记前一处：
/// 同一次读取不重复计数。
///
/// | kind | 元素 |
/// |---|---|
/// | `module` | `AppModel.moduleVisibility` / `.moduleEnabled`、`PreferencesRepository.moduleEnabled`、`ModuleVisibility` 的任何成员、`ModuleId.prefKey` / `.allPrefKeys` / `.availableOn`、`OpGates.isModuleOn`、`isAiModuleEnabled`；值等于模块开关键的常量表达式 |
/// | `readonly` | `AppModel.storageReadonly`、`FushiDatabase.writeGate`、`OpGates.isReadonly`、`StorageWriteGate` / `StorageReadonlyAuthority` / `ManagedFileWrites` / `MigrationReadonlyPref` 的任何成员；值等于只读偏好键的常量表达式 |
/// | `store` | `StoreRestrictedCapability.isAvailable` / `.availableOn`、`store_compliance.dart` 与 `music_plugin_gate.dart` 的顶层判据 |
/// | `platform` | `hostPlatform` / `debugHostPlatformOverride`、`PlatformServices.isWindows` / `.isDesktop` / `.isIOS` / `.isAndroid`、Flutter 的 `defaultTargetPlatform`、`dart:io` 的 `Platform.isXxx` |
/// | `pref` | 通用偏好读取原语（[_prefPrimitives]，含子类 / 实现类的覆写），键无论怎么来 |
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
  final _Collector collector = _Collector(
    _stateKeysFor(unit.declaredFragment?.element),
  );
  unit.accept(collector);
  return collector.sites;
}

const String _appModel = 'package:fushi/src/models/app_model.dart';
const String _opGates = 'package:fushi/src/ops/op_gates.dart';
const String _moduleId = 'package:fushi/src/models/module_id.dart';
const String _moduleRegistry = 'package:fushi/src/models/module_registry.dart';
const String _prefs = 'package:fushi/src/models/preferences_repository.dart';
const String _migrationReadonly =
    'package:fushi/src/migration/migration_readonly.dart';
const String _store = 'package:fushi/src/models/store_compliance.dart';
const String _hostPlatform = 'package:fushi/src/platform/host_platform.dart';
const String _platformServices =
    'package:fushi/src/platform/platform_services.dart';
const String _flutterPlatform = 'package:flutter/src/foundation/platform.dart';
const String _musicPluginGate =
    'package:fushi/src/media/music/plugin/music_plugin_gate.dart';
const String _database = 'package:fushi_core/src/database/database.dart';
const String _prefStore = 'package:fushi_engine/foundation/pref_store.dart';
const String _gate = 'package:fushi_core/src/database/storage_write_gate.dart';

/// 读取面：(库, 类名（顶层为 null）, 成员名（`*` = 任何成员；顶层的 `*` 只含函数与
/// getter，不含类型本身）) → kind。
const List<(String, String?, String, String)>
_surface = <(String, String?, String, String)>[
  (_appModel, 'AppModel', 'moduleVisibility', OpsGateReads.module),
  (_appModel, 'AppModel', 'moduleEnabled', OpsGateReads.module),
  (_prefs, 'PreferencesRepository', 'moduleEnabled', OpsGateReads.module),
  (_moduleId, 'ModuleVisibility', '*', OpsGateReads.module),
  (_moduleId, 'ModuleId', 'prefKey', OpsGateReads.module),
  (_moduleId, 'ModuleId', 'allPrefKeys', OpsGateReads.module),
  (_opGates, 'OpGates', 'isModuleOn', OpsGateReads.module),
  (_moduleRegistry, null, 'isAiModuleEnabled', OpsGateReads.module),
  (_moduleId, 'ModuleId', 'availableOn', OpsGateReads.module),
  (_appModel, 'AppModel', 'storageReadonly', OpsGateReads.readonly),
  (_database, 'FushiDatabase', 'writeGate', OpsGateReads.readonly),
  (_opGates, 'OpGates', 'isReadonly', OpsGateReads.readonly),
  (_gate, 'StorageWriteGate', '*', OpsGateReads.readonly),
  (_gate, 'StorageReadonlyAuthority', '*', OpsGateReads.readonly),
  (_gate, 'ManagedFileWrites', '*', OpsGateReads.readonly),
  (_migrationReadonly, 'MigrationReadonlyPref', '*', OpsGateReads.readonly),
  (_store, 'StoreRestrictedCapability', 'isAvailable', OpsGateReads.store),
  (_store, 'StoreRestrictedCapability', 'availableOn', OpsGateReads.store),
  (_store, null, '*', OpsGateReads.store),
  (_musicPluginGate, null, '*', OpsGateReads.store),
  (_hostPlatform, null, 'hostPlatform', OpsGateReads.platform),
  (_hostPlatform, null, 'debugHostPlatformOverride', OpsGateReads.platform),
  (_platformServices, 'PlatformServices', 'isWindows', OpsGateReads.platform),
  (_platformServices, 'PlatformServices', 'isDesktop', OpsGateReads.platform),
  (_platformServices, 'PlatformServices', 'isIOS', OpsGateReads.platform),
  (_platformServices, 'PlatformServices', 'isAndroid', OpsGateReads.platform),
  (_flutterPlatform, null, 'defaultTargetPlatform', OpsGateReads.platform),
];

/// 通用偏好读取原语：`库#类` → 按键 / 前缀读偏好的成员（判据的底层来源；拿任何键都
/// 能读到门状态）。声明类的子类 / 实现类里同名的覆写同样算（[_isPrefPrimitive] 按声明类的
/// 全部超类型查）。
const Map<String, Set<String>> _prefPrimitives = <String, Set<String>>{
  '$_prefStore#PrefStore': <String>{'getPref'},
  '$_prefs#PreferencesRepository': <String>{'getPref', 'containsKey'},
  '$_database#FushiDatabase': <String>{
    'getPref',
    'getPrefTyped',
    'getPrefsByPrefix',
    'getPrefRowsByPrefix',
    'getPrefUpdatedAt',
    'getAllPrefs',
    'getAllPrefRows',
    'watchPrefChanged',
  },
  // drift 生成的偏好表本身（`select(db.preferences)` 直接查表）。
  '$_database#_\$FushiDatabase': <String>{'preferences'},
};

/// [element] 是通用偏好读取原语（或它在子类 / 实现类里的覆写）。
bool _isPrefPrimitive(Element element) {
  final String? name = element.name;
  final Element? owner = element.enclosingElement;
  if (name == null || element is! ExecutableElement) return false;
  if (owner is! InterfaceElement) return false;
  for (final InterfaceElement type in <InterfaceElement>[
    owner,
    for (final InterfaceType t in owner.allSupertypes) t.element,
  ]) {
    final String key = '${type.library.uri}#${type.name}';
    if (_prefPrimitives[key]?.contains(name) ?? false) return true;
  }
  return false;
}

/// [element] 落在读取面上时回它的 kind。
String? _kindOf(Element element) {
  final String? name = element.name;
  final LibraryElement? library = element.library;
  if (name == null || library == null) return null;
  if (_isPrefPrimitive(element)) return OpsGateReads.pref;
  final String uri = library.uri.toString();
  final Element? enclosing = element.enclosingElement;
  final String? owner = enclosing is InterfaceElement ? enclosing.name : null;
  if (uri == 'dart:io' && owner == 'Platform' && name.startsWith('is')) {
    return OpsGateReads.platform;
  }
  for (final (String lib, String? cls, String member, String kind)
      in _surface) {
    if (uri != lib || owner != cls) continue;
    if (member == name) return kind;
    if (member == '*' && (cls != null || element is ExecutableElement)) {
      return kind;
    }
  }
  return null;
}

/// 门状态的偏好键从哪里取值：模块开关键 = `ModuleId` 每个枚举值的 `prefKey`；只读偏好键 =
/// `migration_readonly.dart` 的键常量（库私有，值从元素上取）。
const String _moduleKeyEnum = 'ModuleId';
const String _moduleKeyField = 'prefKey';
const String _readonlyKeyVariable = '_kMigrationReadonlyPrefKey';

/// 被分析文件的 import 闭包里，门状态偏好键的值 → kind。闭包里没有声明处时为空（那样的
/// 文件也拿不到这些键的来源）。
Map<String, String> _stateKeysFor(LibraryElement? library) {
  final Map<String, String> keys = <String, String>{};
  if (library == null) return keys;
  LibraryElement? moduleId;
  LibraryElement? readonly;
  final Set<LibraryElement> seen = <LibraryElement>{library};
  final List<LibraryElement> queue = <LibraryElement>[library];
  while (queue.isNotEmpty && (moduleId == null || readonly == null)) {
    final LibraryElement current = queue.removeLast();
    final String uri = current.uri.toString();
    if (uri == _moduleId) moduleId = current;
    if (uri == _migrationReadonly) readonly = current;
    for (final LibraryFragment fragment in current.fragments) {
      for (final LibraryImport i in fragment.libraryImports) {
        final LibraryElement? next = i.importedLibrary;
        if (next != null && seen.add(next)) queue.add(next);
      }
      for (final LibraryExport e in fragment.libraryExports) {
        final LibraryElement? next = e.exportedLibrary;
        if (next != null && seen.add(next)) queue.add(next);
      }
    }
  }
  for (final FieldElement constant
      in moduleId?.getEnum(_moduleKeyEnum)?.constants ??
          const <FieldElement>[]) {
    final String? key = constant
        .computeConstantValue()
        ?.getField(_moduleKeyField)
        ?.toStringValue();
    if (key != null) keys[key] = OpsGateReads.module;
  }
  final String? readonlyKey = readonly
      ?.getTopLevelVariable(_readonlyKeyVariable)
      ?.computeConstantValue()
      ?.toStringValue();
  if (readonlyKey != null) keys[readonlyKey] = OpsGateReads.readonly;
  return keys;
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.stateKeys);

  /// 门状态偏好键的值 → kind（[_stateKeysFor]）。
  final Map<String, String> stateKeys;

  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element == null) return;
    final String? kind = _kindOf(element) ?? _constantKeyKind(element);
    if (kind == null || _continuesRead(node)) return;
    sites.add(
      RuleSite(
        node,
        kind,
        kind == OpsGateReads.pref
            ? '${node.name} reads preferences directly: whatever the key, it '
                  'can read gate state.'
            : '${node.name} reads the $kind gate state.',
      ),
    );
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    _stringValue(node, node.value);
  }

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    if (!_stringValue(node, node.stringValue)) super.visitAdjacentStrings(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    if (!_constantString(node)) super.visitStringInterpolation(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (!_constantString(node)) super.visitBinaryExpression(node);
  }

  /// [node] 的常量值是门状态键时记一处并回 true（子节点不再看）。
  bool _constantString(Expression node) {
    if (!(node.staticType?.isDartCoreString ?? false)) return false;
    final DartObject? value = node.computeConstantValue()?.value;
    return _stringValue(node, value?.toStringValue());
  }

  bool _stringValue(AstNode node, String? value) {
    final String? kind = value == null ? null : stateKeys[value];
    if (kind == null) return false;
    sites.add(RuleSite(node, kind, "'$value' is the $kind gate state's key."));
    return true;
  }

  /// 指向常量的标识符：常量值是门状态键就算读那种状态（键换个名字转手也一样）。
  String? _constantKeyKind(Element element) {
    final Element variable = element is PropertyAccessorElement
        ? element.variable
        : element;
    if (variable is! VariableElement || !variable.isConst) return null;
    final String? value = variable.computeConstantValue()?.toStringValue();
    return value == null ? null : stateKeys[value];
  }

  /// [node] 是接在另一处读取面之后的成员（`app.moduleVisibility.isEnabled`）：同一次
  /// 读取，前一处已经记过。
  bool _continuesRead(SimpleIdentifier node) {
    final AstNode? parent = node.parent;
    final Expression? target = switch (parent) {
      MethodInvocation(:final SimpleIdentifier methodName, :final target)
          when identical(methodName, node) =>
        target,
      PropertyAccess(:final SimpleIdentifier propertyName, :final target)
          when identical(propertyName, node) =>
        target,
      PrefixedIdentifier(:final SimpleIdentifier identifier, :final prefix)
          when identical(identifier, node) =>
        prefix,
      _ => null,
    };
    final Element? read = switch (target) {
      SimpleIdentifier(:final Element? element) => element,
      PrefixedIdentifier(:final SimpleIdentifier identifier) =>
        identifier.element,
      PropertyAccess(:final SimpleIdentifier propertyName) =>
        propertyName.element,
      MethodInvocation(:final SimpleIdentifier methodName) =>
        methodName.element,
      _ => null,
    };
    return read != null && _kindOf(read) != null;
  }

  @override
  void visitComment(Comment node) {}

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}
}
