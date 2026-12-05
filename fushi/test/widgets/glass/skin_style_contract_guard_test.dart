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
}
