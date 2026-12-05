import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/design_predicate_scan.dart';
import '../../helpers/dart_decl_ast.dart';

// 「样式契约不带皮肤旗」守卫（架构重构 O2 第二轮）：功能页的两套外观差异收进
// `FushiSkinStyle` 样式契约（`fushiStyleBySkin` 只建其中一套实现），契约里每一处
// 差异都要是有语义的字段（`panelRadius`、`hintStyle`、`showsHeaderDivider`……）。
// 契约一旦带出 `apple` / `glass` / `material` / `cupertino` / `m3e` 这类皮肤旗
// 字段，就等于把 `isGlassDesign` 换个名字转手，调用方又会拿它分支，而
// `skin_branch_leak_ratchet_test.dart` 认不到这种经字段带出去的判据。
//
// 判法（按语法树）：全库实现 / 继承 `FushiSkinStyle` 的类（含经同库其它契约类
// 传递继承的子类），其实例字段与 getter 的名字按驼峰拆词后，任一词是皮肤旗词
// 即红。
//
// 第二条（O2 收口）：**单值契约**判红。一个契约连同它的全部子类只对外给一个取值
// 成员（字段 / getter，没有任何方法），调用方拿到就 `.字段` 取走——
// `fushiStyleBySkin<_X>(material: () => _X(a), apple: () => _X(b)).color` 与
// `isGlassDesign ? a : b` 等价，只是换了个名字（`fushi_skin.dart` 的
// `fushiStyleBySkin` 文档明令禁止）。单值差异读语义角色（`FushiRoleColors`、设计
// 令牌、组件变体），或并进该功能块已有的完整样式契约，或收进公共组件。

/// 皮肤旗词（驼峰拆词后逐词比，小写）。
const Set<String> _skinFlagWords = <String>{
  'apple',
  'glass',
  'material',
  'cupertino',
  'm3e',
  'md3',
};

/// 契约根接口名。
const String _contractRoot = 'FushiSkinStyle';

/// 一处违规：`文件: 类.成员`。
typedef _Violation = String;

/// 驼峰 / 下划线名拆成小写词。
List<String> _wordsOf(String name) => RegExp(r'[A-Z]+(?![a-z])|[A-Z]?[a-z0-9]+')
    .allMatches(name.replaceAll('_', ' '))
    .map((Match m) => m.group(0)!.toLowerCase())
    .toList();

String _classNameOf(ClassDeclaration c) => c.namePart.typeName.lexeme;

List<String> _superNamesOf(ClassDeclaration c) => <String>[
  if (c.extendsClause case final ExtendsClause e) e.superclass.name.lexeme,
  if (c.implementsClause case final ImplementsClause i)
    for (final NamedType t in i.interfaces) t.name.lexeme,
];

/// 扫 [sources]（路径 → 源码）里的样式契约：返回（契约类名集合，违规清单）。
({Set<String> contracts, List<_Violation> violations}) scanSkinStyleContracts(
  Map<String, String> sources,
) {
  final Map<String, List<ClassDeclaration>> classesByFile =
      <String, List<ClassDeclaration>>{};
  for (final MapEntry<String, String> entry in sources.entries) {
    // 快路径：不提契约根名的文件里不可能有契约（子类只在声明契约的库里）。
    if (!entry.value.contains(_contractRoot)) continue;
    final CompilationUnit unit = parseString(
      content: entry.value.replaceAll('\r\n', '\n'),
      throwIfDiagnostics: false,
    ).unit;
    classesByFile[entry.key] = nodesOf<ClassDeclaration>(unit);
  }
  final Set<String> contracts = <String>{_contractRoot};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final List<ClassDeclaration> classes in classesByFile.values) {
      for (final ClassDeclaration c in classes) {
        if (contracts.contains(_classNameOf(c))) continue;
        if (_superNamesOf(c).any(contracts.contains)) {
          contracts.add(_classNameOf(c));
          grew = true;
        }
      }
    }
  }
  final List<_Violation> violations = <_Violation>[];
  for (final MapEntry<String, List<ClassDeclaration>> entry
      in classesByFile.entries) {
    for (final ClassDeclaration c in entry.value) {
      final String name = _classNameOf(c);
      if (name == _contractRoot || !contracts.contains(name)) continue;
      for (final ClassMember member in c.body.members) {
        final List<String> names = switch (member) {
          FieldDeclaration(
            isStatic: false,
            :final VariableDeclarationList fields,
          ) =>
            <String>[
              for (final VariableDeclaration v in fields.variables)
                v.name.lexeme,
            ],
          MethodDeclaration(isGetter: true, isStatic: false) => <String>[
            member.name.lexeme,
          ],
          _ => const <String>[],
        };
        for (final String field in names) {
          if (_wordsOf(field).any(_skinFlagWords.contains)) {
            violations.add('${entry.key}: $name.$field');
          }
        }
      }
    }
  }
  contracts.remove(_contractRoot);
  return (contracts: contracts, violations: violations..sort());
}

/// 一个契约的对外成员：名字 → 是否取值成员（字段 / getter；方法为 false）。
Map<String, bool> _contractMembersOf(ClassDeclaration c) => <String, bool>{
  for (final ClassMember member in c.body.members)
    ...switch (member) {
      FieldDeclaration(
        isStatic: false,
        :final VariableDeclarationList fields,
      ) =>
        <String, bool>{
          for (final VariableDeclaration v in fields.variables)
            v.name.lexeme: true,
        },
      MethodDeclaration(isStatic: false, isOperator: false, isSetter: false)
          when !const <String>{
            'toString',
            'hashCode',
            'noSuchMethod',
          }.contains(member.name.lexeme) =>
        <String, bool>{member.name.lexeme: member.isGetter},
      _ => const <String, bool>{},
    },
};

/// 扫 [sources] 里的**单值契约**：直接实现 `FushiSkinStyle` 的类连同它（同批源码里）
/// 的全部子类合起来只有一个对外成员、且那是字段 / getter。返回 `文件:行: 类.成员`。
List<String> scanSingleValueSkinStyles(Map<String, String> sources) {
  final Map<String, ({String path, ClassDeclaration decl, int line})> classes =
      <String, ({String path, ClassDeclaration decl, int line})>{};
  for (final MapEntry<String, String> entry in sources.entries) {
    if (!entry.value.contains(_contractRoot)) continue;
    final CompilationUnit unit = parseString(
      content: entry.value.replaceAll('\r\n', '\n'),
      throwIfDiagnostics: false,
    ).unit;
    for (final ClassDeclaration c in nodesOf<ClassDeclaration>(unit)) {
      classes[_classNameOf(c)] = (
        path: entry.key,
        decl: c,
        line: unit.lineInfo.getLocation(c.namePart.typeName.offset).lineNumber,
      );
    }
  }
  bool descendsFrom(String name, String root, [Set<String>? seen]) {
    if (name == root) return true;
    final Set<String> visited = seen ?? <String>{};
    if (!visited.add(name)) return false;
    final ClassDeclaration? c = classes[name]?.decl;
    if (c == null) return false;
    return _superNamesOf(c).any((String s) => descendsFrom(s, root, visited));
  }

  final List<String> violations = <String>[];
  for (final MapEntry<String, ({String path, ClassDeclaration decl, int line})>
      root
      in classes.entries) {
    if (!_superNamesOf(root.value.decl).contains(_contractRoot)) continue;
    final Map<String, bool> members = <String, bool>{
      for (final String name in classes.keys)
        if (descendsFrom(name, root.key))
          ..._contractMembersOf(classes[name]!.decl),
    };
    if (members.length == 1 && members.values.single) {
      violations.add(
        '${root.value.path}:${root.value.line}: ${root.key}.${members.keys.single}',
      );
    }
  }
  return violations..sort();
}

void main() {
  test('FushiSkinStyle 样式契约不带皮肤旗字段', () {
    final ({Set<String> contracts, List<_Violation> violations}) scan =
        scanSkinStyleContracts(readLibSources());
    // 防空转：O2 第二轮起功能页已有成批契约，扫不到说明扫描坏了。
    expect(scan.contracts.length, greaterThan(20), reason: '没扫到样式契约');
    expect(
      scan.violations,
      isEmpty,
      reason:
          '这些样式契约带了皮肤旗字段（apple / glass / material / cupertino / '
          'm3e）：把它拆成有语义的字段（每处差异一个名字），别把判据换名转手。',
    );
  });

  test('守卫认得出带皮肤旗的契约（含传递继承的子类与 getter）', () {
    final ({Set<String> contracts, List<_Violation> violations}) scan =
        scanSkinStyleContracts(<String, String>{
          'lib/a.dart': '''
abstract class _Base implements FushiSkinStyle {
  const _Base();
  bool get usesGlassChrome;
}
class _Apple extends _Base {
  const _Apple();
  final bool apple = true;
  final double panelRadius = 12;
  @override
  bool get usesGlassChrome => true;
}
class _Plain {
  final bool apple = true;
}
''',
        });
    expect(scan.contracts, <String>{'_Base', '_Apple'});
    expect(scan.violations, <String>[
      'lib/a.dart: _Apple.apple',
      'lib/a.dart: _Apple.usesGlassChrome',
      'lib/a.dart: _Base.usesGlassChrome',
    ]);
  });

  test('FushiSkinStyle 不许是单值契约（单值差异读角色 / 令牌，或并进完整契约）', () {
    final List<String> violations = scanSingleValueSkinStyles(readLibSources());
    expect(
      violations,
      isEmpty,
      reason:
          '这些样式契约只对外给一个取值成员，调用点取完就扔，等于把 '
          '`isGlassDesign ? a : b` 换了个名字：改读 FushiRoleColors / 设计令牌 / '
          '组件变体，或并进该功能块已有的完整样式契约，或收进公共组件。\n'
          '${violations.join('\n')}',
    );
  });

  test('单值契约守卫认得出（含子类分摊、构造私有字段），多成员 / 行为方法不算', () {
    final List<String> violations = scanSingleValueSkinStyles(<String, String>{
      'lib/a.dart': '''
// class _Decoy implements FushiSkinStyle { final Color c; }
final class _Divider implements FushiSkinStyle {
  const _Divider(this.color);
  static _Divider of(BuildContext context) => fushiStyleBySkin<_Divider>(
    context, material: () => const _Divider(A), apple: () => const _Divider(B));
  final Color color;
}
sealed class _Radius implements FushiSkinStyle {
  const _Radius();
  BorderRadius get radius;
}
final class _RadiusM extends _Radius {
  const _RadiusM();
  @override
  BorderRadius get radius => BorderRadius.zero;
}
final class _Pair implements FushiSkinStyle {
  const _Pair(this.fill, this.ink);
  final Color fill;
  final Color ink;
}
final class _Builder implements FushiSkinStyle {
  Widget build(BuildContext context) => const SizedBox();
}
final class _ValueAndBehavior implements FushiSkinStyle {
  final double extent = 1;
  Widget frame(Widget child) => child;
}
''',
    });
    expect(violations, <String>[
      'lib/a.dart:2: _Divider.color',
      'lib/a.dart:8: _Radius.radius',
    ]);
  });
}
