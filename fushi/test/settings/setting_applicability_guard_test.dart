// tests-for-changes: fushi/lib/**

// 设置项「显不显示」与「运行时生效不生效」同源（拍板台 review-setting-visible-vs-effective）。
//
// 1. 对齐：lib 里每个 [SettingApplicability] 都是具名顶层声明，并且同时接到了 schema 的
//    `applicability:`（显隐）与运行时的 `.effective(`（生效值）——只接一边就是两套判据。
// 2. 设备事实不进 `visible:`：按模块开关 / 互联角色决定显隐的条件，一律写成
//    `requiresModules:`（模块归属，运行时由模块自己的总闸兜住）或 `applicability:`（运行时
//    经 `.effective` 读），不在 `visible:` 闭包里手拼（同文件里的 helper 函数也会被追进去）。
//    设置分类本身的模块门由它的 id 派生（`SettingsDestination.isVisible`），不再手写。
//    例外只有两类：① 纯展示的行 / 分组（导航、状态、动作行、搜索条目，以及只装这些行的
//    分组）——它们不存值，藏起来也没有「还在生效」可言；② [_reviewedDeviceFactVisible] 里
//    逐条登记、写明理由的条目（与运行时共用同一个判据函数的，或已上拍板台待定的），只减不增。
//
// 全部按语法树判（共享语料 `source_corpus.dart` + `source_corpus_ast.dart`）：注释、字符串里的
// 同名文本不算，不拿正则从源码原文里抠名字（regex_declaration_body_guard_test）。
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// 判据类型名。
const String _kApplicabilityType = 'SettingApplicability';

/// 判据类型所在文件（只有类声明，不算构造点）。
const String _kApplicabilityLibrary =
    'lib/src/settings/setting_applicability.dart';

/// 读这些名字的 `visible:` 闭包是在按设备事实（模块开关、互联角色）决定显隐。
const Set<String> _deviceFactNames = <String>{
  'interconnectActive',
  '_isHostingInterconnect',
  'interconnectEnabled',
  'serverEnabled',
  'interconnectEnabledCached',
  'interconnectServerEnabledCached',
  'isSettingsDestinationVisible',
  'moduleVisibility',
  'isAiModuleEnabled',
  'isHomeTabVisible',
  'isMediaTrackingEnabled',
  'srsModuleEnabledProvider',
};

/// 纯展示的设置行类型：不存值（导航 / 状态 / 动作 / 搜索条目）。
const Set<String> _presentationTypes = <String>{
  'SettingsNavigationItem',
  'SettingsStatusItem',
  'SettingsActionItem',
  'SettingsBodySearchEntry',
};

/// 拍板台事项：互联角色（关 / client / host）在运行时还没有单一判据。
const String _kRolePending = '待拍板 interconnect-role-single-source';

/// 逐条核过、暂时仍按设备事实写 `visible:` 的条目：`文件#所在构造的 id 实参原文` → 理由。
/// 只减不增；条目对应的代码改掉以后这里要同步删（下面的测试会报「登记已经不需要」）。
///
/// 待拍板的那几条：互联总开关关着时旧的 serverEnabled 照样在启动时拉起主机服务，主机上配了
/// 对端地址时照样跑 client 轮次——这些行的显隐与生效要等「互联角色」收成一个判据后一起改。
const Map<String, String> _reviewedDeviceFactVisible = <String, String>{
  // 设置页与悬浮球宿主问的是同一个 FloatingBallGlobalAction.availableIn。
  r"lib/src/settings/settings_schema_floating_ball.dart#'floating_ball.${scope.storageValue}.$id'":
      '与运行时同一判据 availableIn',
  "lib/src/sync/sync_settings_schema.dart#'sync.auto_sync'": _kRolePending,
  "lib/src/sync/sync_settings_schema.dart#'sync.sync_now'": _kRolePending,
  "lib/src/sync/sync_settings_schema.dart#'interconnect.share.section'":
      _kRolePending,
  "lib/src/sync/sync_settings_schema.dart#'interconnect.upload.section'":
      _kRolePending,
  "lib/src/sync/sync_settings_schema.dart#'interconnect.delegate.section'":
      _kRolePending,
  "lib/src/sync/sync_settings_schema.dart#'interconnect.remote_debug.section'":
      _kRolePending,
};

/// [e] 引用的名字（`x` / `prefix.x` / `a.b.x` 取最后一段）；不是名字引用返回 null。
String? _referencedName(Expression e) => switch (e) {
  SimpleIdentifier(:final String name) => name,
  PrefixedIdentifier(:final SimpleIdentifier identifier) => identifier.name,
  PropertyAccess(:final SimpleIdentifier propertyName) => propertyName.name,
  _ => null,
};

/// [e] 是不是 `SettingApplicability(...)` 构造（`const` / `new` 前缀的是
/// [InstanceCreationExpression]，裸写的在未解析语法树里是无接收者的 [MethodInvocation]）。
bool _constructsApplicability(Expression e) => switch (e) {
  InstanceCreationExpression(:final ConstructorName constructorName) =>
    constructorName.type.name.lexeme == _kApplicabilityType &&
        constructorName.name == null,
  MethodInvocation(:final SimpleIdentifier methodName) =>
    isBareCall(e) && methodName.name == _kApplicabilityType,
  _ => false,
};

/// 构造调用的类型名（`const X(...)` / `X(...)`）；不是构造返回 null。
String? _constructedType(AstNode? node) => switch (node) {
  InstanceCreationExpression(:final ConstructorName constructorName) =>
    constructorName.type.name.lexeme,
  final MethodInvocation call when isBareCall(call) => call.methodName.name,
  _ => null,
};

/// 构造调用 [owner] 的具名实参 [label]；没有返回 null。
Expression? _namedArg(AstNode? owner, String label) {
  final ArgumentList? args = switch (owner) {
    InstanceCreationExpression(:final ArgumentList argumentList) =>
      argumentList,
    MethodInvocation(:final ArgumentList argumentList) => argumentList,
    _ => null,
  };
  if (args == null) return null;
  for (final Expression e in args.arguments) {
    if (e is NamedArgument && e.name.lexeme == label) {
      return e.argumentExpression;
    }
  }
  return null;
}

/// [arg] 所在的构造调用（实参表的父节点）。
AstNode? _ownerOf(NamedArgument arg) => arg.parent?.parent;

/// 集合元素是不是纯展示行（`for` / `if` 展开到里面看；`...` 展开与 helper 调用不算）。
bool _isPresentationElement(CollectionElement e) => switch (e) {
  ForElement(:final CollectionElement body) => _isPresentationElement(body),
  IfElement(
    :final CollectionElement thenElement,
    :final CollectionElement? elseElement,
  ) =>
    _isPresentationElement(thenElement) &&
        (elseElement == null || _isPresentationElement(elseElement)),
  Expression() => _presentationTypes.contains(_constructedType(e)),
  _ => false,
};

/// `visible:` 挂在纯展示的行上，或挂在只装纯展示行的分组上。
bool _isPresentationOwner(NamedArgument arg) {
  final AstNode? owner = _ownerOf(arg);
  final String? type = _constructedType(owner);
  if (_presentationTypes.contains(type)) return true;
  if (type != 'SettingsSection') return false;
  final Expression? items = _namedArg(owner, 'items');
  return items is ListLiteral &&
      items.elements.isNotEmpty &&
      items.elements.every(_isPresentationElement);
}

/// 登记表用的锚点：所在构造的 `id:` 实参原文（没有就用 `visible:` 实参原文）。
String _anchorOf(NamedArgument arg) =>
    (_namedArg(_ownerOf(arg), 'id') ?? arg.argumentExpression).toSource();

/// [node] 的子树里有没有引用 [names] 里的标识符（字符串、注释不算）。
bool _readsAny(AstNode node, Set<String> names) {
  final _IdentifierFinder finder = _IdentifierFinder(names);
  node.accept(finder);
  return finder.found;
}

/// [unit] 里读设备事实的名字：[_deviceFactNames] 加上读它们的函数（顶层与局部），迭代到
/// 不动点——`bool f(c) => g(c)`、`g` 读 `moduleVisibility`，`f` 也算。
Set<String> _factNamesIn(CompilationUnit unit) {
  final _FunctionBodies bodies = _FunctionBodies();
  unit.accept(bodies);
  final Set<String> names = <String>{..._deviceFactNames};
  bool changed = true;
  while (changed) {
    changed = false;
    bodies.bodies.forEach((String name, FunctionBody body) {
      if (!names.contains(name) && _readsAny(body, names)) {
        names.add(name);
        changed = true;
      }
    });
  }
  return names;
}

final class _FunctionBodies extends RecursiveAstVisitor<void> {
  final Map<String, FunctionBody> bodies = <String, FunctionBody>{};

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    bodies[node.name.lexeme] = node.functionExpression.body;
    super.visitFunctionDeclaration(node);
  }
}

/// 一个文件里与判据相关的语法节点。
final class _ApplicabilityScan extends RecursiveAstVisitor<void> {
  _ApplicabilityScan(this.factNames);

  /// 本文件里算「读设备事实」的名字（[_factNamesIn]）。
  final Set<String> factNames;

  /// 全部 `SettingApplicability(...)` 构造点。
  final List<Expression> constructions = <Expression>[];

  /// 顶层 `final SettingApplicability kX = SettingApplicability(...)` 的名字。
  final Set<String> declared = <String>{};

  /// `applicability: <名字>` 引用到的名字。
  final Set<String> shown = <String>{};

  /// `<名字>.effective(...)` 的接收者名字。
  final Set<String> effective = <String>{};

  /// 按设备事实写、又不是纯展示的 `visible:`：所在构造的锚点（[_anchorOf]）。
  final List<String> deviceFactVisible = <String>[];

  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    for (final VariableDeclaration v in node.variables.variables) {
      final Expression? init = v.initializer;
      if (init != null && _constructsApplicability(init)) {
        declared.add(v.name.lexeme);
      }
    }
    super.visitTopLevelVariableDeclaration(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (_constructsApplicability(node)) constructions.add(node);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_constructsApplicability(node)) constructions.add(node);
    if (node.methodName.name == 'effective') {
      final Expression? target = receiverOf(node);
      final String? name = target == null ? null : _referencedName(target);
      if (name != null) effective.add(name);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitNamedArgument(NamedArgument node) {
    final String label = node.name.lexeme;
    if (label == 'applicability') {
      final String? name = _referencedName(node.argumentExpression);
      if (name != null) shown.add(name);
    } else if (label == 'visible' &&
        _readsAny(node.argumentExpression, factNames) &&
        !_isPresentationOwner(node)) {
      deviceFactVisible.add(_anchorOf(node));
    }
    super.visitNamedArgument(node);
  }
}

/// 扫一个文件的语法树。
_ApplicabilityScan _scan(CompilationUnit unit) {
  final _ApplicabilityScan scan = _ApplicabilityScan(_factNamesIn(unit));
  unit.accept(scan);
  return scan;
}

final class _IdentifierFinder extends RecursiveAstVisitor<void> {
  _IdentifierFinder(this.names);

  final Set<String> names;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (names.contains(node.name)) found = true;
  }
}

void main() {
  final Map<String, _ApplicabilityScan> scans = <String, _ApplicabilityScan>{
    for (final SourceFile f in dartSourcesUnder('lib')) f.path: _scan(f.unit),
  };

  test('扫描面没塌', () {
    expect(scans.length, greaterThan(1000));
    expect(scans.keys, contains(_kApplicabilityLibrary));
  });

  test('每个 SettingApplicability 都同时接到显隐与运行时生效值', () {
    final Map<String, String> declared = <String, String>{};
    final List<String> anonymous = <String>[];
    final Set<String> shown = <String>{};
    final Set<String> effective = <String>{};
    scans.forEach((String path, _ApplicabilityScan s) {
      shown.addAll(s.shown);
      effective.addAll(s.effective);
      if (path == _kApplicabilityLibrary) return;
      for (final String name in s.declared) {
        declared[name] = path;
      }
      final int named = s.declared.length;
      if (s.constructions.length != named) {
        anonymous.add(
          '  $path：${s.constructions.length} 处构造，其中具名顶层声明 $named 处',
        );
      }
    });
    expect(declared, isNotEmpty, reason: '扫描不到任何判据，守卫就是假绿');
    expect(
      declared,
      contains('kMineToServerApplicability'),
      reason: '已知判据扫不到，扫描器坏了',
    );
    expect(
      anonymous,
      isEmpty,
      reason:
          '判据一律写成具名顶层声明（`final SettingApplicability kX = ...`），'
          '守卫才查得到它：\n${anonymous.join('\n')}',
    );
    final List<String> problems = <String>[
      for (final MapEntry<String, String> d in declared.entries) ...<String>[
        if (!shown.contains(d.key))
          '${d.key}（${d.value}）没有任何设置行 / 分组用 applicability: 声明它',
        if (!effective.contains(d.key))
          '${d.key}（${d.value}）运行时没有经 .effective 读生效值：显隐和生效又成了两套',
      ],
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('设备事实不进 visible:（走 requiresModules: / applicability:）', () {
    final Set<String> found = <String>{};
    final List<String> violations = <String>[];
    scans.forEach((String path, _ApplicabilityScan s) {
      for (final String anchor in s.deviceFactVisible) {
        final String key = '$path#$anchor';
        found.add(key);
        if (!_reviewedDeviceFactVisible.containsKey(key)) {
          violations.add('  $key');
        }
      }
    });
    expect(found, isNotEmpty, reason: '一条登记都扫不到说明扫描器坏了（登记表里至少有已知存量）');
    expect(
      violations,
      isEmpty,
      reason:
          '设置的显隐按设备事实（模块开关 / 互联角色）直接写在 visible: 里，运行时却可能读'
          '存着的原值——藏起来还在生效。模块归属写 requiresModules:；别的设备事实写成 '
          'SettingApplicability（行上 applicability:、运行时经 .effective 读）：\n'
          '${violations.join('\n')}',
    );
    final List<String> stale = <String>[
      for (final String key in _reviewedDeviceFactVisible.keys)
        if (!found.contains(key)) '  $key',
    ];
    expect(
      stale,
      isEmpty,
      reason:
          '这些登记已经不需要了，从 _reviewedDeviceFactVisible 删掉：\n'
          '${stale.join('\n')}',
    );
  });

  test('判纯展示的扫描器认得出存值的行', () {
    // 反向自检：存值的行（开关）挂设备事实必须被扫出来，否则例外规则把所有行都放过了。
    final _ApplicabilityScan probe = _scan(
      parseString(
        content: '''
void f() {
  SettingsSwitchItem(id: 'a', visible: (c) => c.appModel.moduleVisibility.isEnabled(x));
  SettingsNavigationItem(id: 'b', visible: (c) => c.appModel.moduleVisibility.isEnabled(x));
  SettingsSection(id: 's', visible: (c) => g(c), items: <SettingsItem>[
    SettingsNavigationItem(id: 'n'),
    SettingsSwitchItem(id: 'w'),
  ]);
}
bool g(Object c) => h(c);
bool h(Object c) => c.interconnectEnabled;
''',
        throwIfDiagnostics: false,
      ).unit,
    );
    expect(probe.deviceFactVisible, <String>["'a'", "'s'"]);
  });
}
