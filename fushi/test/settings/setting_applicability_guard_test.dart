// tests-for-changes: fushi/lib/**

// 设置项「显不显示」与「运行时生效不生效」同源（拍板台 review-setting-visible-vs-effective）。
//
// 1. 对齐：lib 里每个 [SettingApplicability] 都是具名顶层声明，并且同时接到了 schema 的
//    `applicability:`（显隐）与运行时的 `.effective(`（生效值）——只接一边就是两套判据。
// 2. 棘轮（盘点清单）：schema 里直接按设备角色 / 模块可见性写的 `visible:` 闭包，显隐与生效
//    还是两套判据、待逐条核对。按文件的上限只减不增：核过一条（改成 `applicability:` +
//    运行时 `.effective`，或确认运行时同样受这条件约束）就把上限调低；新写的这类显隐一律走
//    `applicability:`。
//
// 全部按语法树判（共享语料 `source_corpus.dart` + `source_corpus_ast.dart`）：注释、字符串里的
// 同名文本不算，不拿正则从源码原文里抠名字（regex_declaration_body_guard_test）。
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

/// 读这些名字的 `visible:` 闭包是在按设备事实（互联角色、模块开关）决定显隐。
const Set<String> _deviceFactNames = <String>{
  'interconnectActive',
  '_isHostingInterconnect',
  'interconnectEnabled',
  'serverEnabled',
  'isSettingsDestinationVisible',
  'moduleVisibility',
};

/// 待核对的存量（2026-12-10 盘点）：文件 → 直接按设备事实写的 `visible:` 实参数。只减不增。
const Map<String, int> _deviceFactVisibleCeiling = <String, int>{
  'lib/src/ops/ctl_settings_body_music_effects.dart': 1,
  'lib/src/ops/ctl_settings_body_video_providers.dart': 1,
  'lib/src/settings/settings_schema_ai.dart': 4,
  'lib/src/settings/settings_schema_appearance.dart': 1,
  'lib/src/settings/settings_schema_card_creation.dart': 2,
  'lib/src/settings/settings_schema_downloads.dart': 1,
  'lib/src/settings/settings_schema_game.dart': 1,
  'lib/src/settings/settings_schema_listening.dart': 1,
  'lib/src/settings/settings_schema_local_services.dart': 1,
  'lib/src/settings/settings_schema_lookup.dart': 3,
  'lib/src/settings/settings_schema_manga.dart': 1,
  'lib/src/settings/settings_schema_music.dart': 3,
  'lib/src/settings/settings_schema_page_backdrop.dart': 1,
  'lib/src/settings/settings_schema_services.dart': 3,
  'lib/src/settings/settings_schema_system.dart': 1,
  'lib/src/settings/settings_schema_tracking.dart': 1,
  'lib/src/settings/settings_schema_video.dart': 1,
  'lib/src/sync/sync_settings_schema.dart': 10,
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
    isBareCall(e as MethodInvocation) && methodName.name == _kApplicabilityType,
  _ => false,
};

/// 一个文件里与判据相关的语法节点。
final class _ApplicabilityScan extends RecursiveAstVisitor<void> {
  /// 全部 `SettingApplicability(...)` 构造点。
  final List<Expression> constructions = <Expression>[];

  /// 顶层 `final SettingApplicability kX = SettingApplicability(...)` 的名字。
  final Set<String> declared = <String>{};

  /// `applicability: <名字>` 引用到的名字。
  final Set<String> shown = <String>{};

  /// `<名字>.effective(...)` 的接收者名字。
  final Set<String> effective = <String>{};

  /// 直接按设备事实写的 `visible:` 实参数。
  int deviceFactVisible = 0;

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
        _readsDeviceFact(node.argumentExpression)) {
      deviceFactVisible++;
    }
    super.visitNamedArgument(node);
  }
}

/// 扫一个文件的语法树。
_ApplicabilityScan _scan(CompilationUnit unit) {
  final _ApplicabilityScan scan = _ApplicabilityScan();
  unit.accept(scan);
  return scan;
}

/// [e] 的子树里有没有引用 [_deviceFactNames] 里的标识符（字符串、注释不算）。
bool _readsDeviceFact(Expression e) {
  final _IdentifierFinder finder = _IdentifierFinder(_deviceFactNames);
  e.accept(finder);
  return finder.found;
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

  test('按设备事实直接写 visible: 的存量只减不增（新写的走 applicability:）', () {
    final Map<String, int> counts = <String, int>{
      for (final MapEntry<String, _ApplicabilityScan> e in scans.entries)
        if (e.value.deviceFactVisible > 0) e.key: e.value.deviceFactVisible,
    };
    expect(counts, isNotEmpty, reason: '一条都扫不到说明扫描器坏了');
    final List<String> over = <String>[];
    final List<String> lower = <String>[];
    counts.forEach((String path, int n) {
      final int ceiling = _deviceFactVisibleCeiling[path] ?? 0;
      if (n > ceiling) over.add('  $path：$n > $ceiling');
      if (n < ceiling) lower.add('  $path：$ceiling → $n');
    });
    _deviceFactVisibleCeiling.forEach((String path, int ceiling) {
      if (!counts.containsKey(path)) lower.add('  $path：$ceiling → 0');
    });
    expect(
      over,
      isEmpty,
      reason:
          '新的设置显隐按设备事实（互联角色 / 模块可见性）直接写在 visible: 里，运行时却读存着的'
          '原值——藏起来还在生效。把条件写成 SettingApplicability，行上 applicability: 声明、'
          '运行时经 .effective 读：\n${over.join('\n')}',
    );
    expect(
      lower,
      isEmpty,
      reason: '核掉了存量，把 _deviceFactVisibleCeiling 同步调低：\n${lower.join('\n')}',
    );
  });
}
