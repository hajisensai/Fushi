import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart' show nodesOf;
import '../../helpers/design_predicate_scan.dart';
import '../../helpers/source_guard.dart';

// 「皮肤分支外泄」棘轮（架构重构 O2「皮肤分支收进组件」的地基）：设计系统判据
// 该只在公共组件层（`lib/src/utils/components/**`、`lib/src/utils/adaptive/**`）
// 里被读，功能页经公共组件拿到两套外观，不自己判。存量还没迁（O2 的活），
// 这里把「组件层之外每个文件读了多少次皮肤判据」冻成基线，按**出现处**计数、
// 数量必须与基线相等：
//
// - 多了（基线外的文件新读判据，或基线里的文件多读一处）→ 红：把分支收进公共
//   组件，不往基线里加；
// - 少了 → 也红：把基线那一行改小 / 删掉。所以基线每一行只会变小。
//
// 「读皮肤判据」认全，不只是三个函数调用：
// - 判据函数：`isGlassDesign` / `isGlassDesignTheme` / `glassMaterialOf`；
// - 绕开函数直接读源头：主题扩展 `FushiGlassTheme`（`extension<FushiGlassTheme>()
//   ?.glassDesign`、`.material`）、字段 / 具名参数 `glassDesign`、
//   `DesignSystemPreference.designSystem`（`designSystem == 'glass'`）与 `.glassMaterial`、
//   偏好键字面量 `'design_system'`；
// - 转手：任何顶层 / extension 的 `bool` / `FushiGlassMaterial` 声明只要体里读了
//   上面任一项，它的名字就是皮肤判据（`adaptiveSegmentedUsesPill`……以及以后任何人新包的
//   一层）。这份名单是从源码求出的传递闭包，不是手写的——组件层里包的一层被
//   功能页拿去分支，同样数到。
// - 契约上的布尔：实现了 `FushiSkinContract` / `FushiSkinStyle` 的类型（含沿 extends /
//   implements / with 继承它的子类型）本身就是「按皮肤选出来的一套」，它对外给的
//   `bool` 成员（getter / 方法 / 字段）等于把「现在是哪套皮肤」又交回调用方——
//   `skin.tintedPanel ? A : B` 与 `isGlassDesign(context) ? A : B` 是同一件事。
//   所以组件层之外 `x.成员` 形式读这些成员的每一处都算（[skinContractBoolReads]），
//   契约要给的是行为（返回 widget / 样式 / 几何的方法），不是布尔。
//
// 数的是「读判据的地方」（含 `import … show isGlassDesign` 那一处），不是分支
// 数：`final bool apple = isGlassDesign(context);` 之后拿 `apple` 分十次支只算
// 一处读。认不到的：判据换了名字经构造参数 / 非契约对象的字段带出去
// （`Foo(apple: …)`、`geometry.apple`）再被别处读。这两种靠 O2 迁移时把读判据的
// 那一处收走来消掉。
//
// 基线是 skin_branch_leak_baseline.txt，一行 `路径: 次数`、按路径字典序。
// 改小基线：照失败信息里给的行改；或
// `SKIN_BRANCH_LEAK_WRITE=1 dart tool/heavy.dart --here -- flutter test
// test/widgets/glass/skin_branch_leak_ratchet_test.dart --no-pub` 重写（重写后
// 看 diff：任何一行变大、任何新增行都是回退，不提交）。

const String _baselinePath = 'test/widgets/glass/skin_branch_leak_baseline.txt';

/// 公共组件层：皮肤分支本来就该住在这里。
const List<String> _componentLayers = <String>[
  'lib/src/utils/components/',
  'lib/src/utils/adaptive/',
];

/// 皮肤判据的源头（种子）。
const String skinSeed =
    r'\b(?:isGlassDesign|isGlassDesignTheme|glassMaterialOf|FushiGlassTheme'
    r'|glassDesign|glassMaterial|designSystem)\b';

/// 设计系统偏好键的字面量（字符串内容在遮蔽后的代码里看不到，单独数）。
final RegExp _skinPrefLiteral = RegExp(r'''(['"])design_system\1''');

/// 全库皮肤判据：种子 + 顶层声明的传递闭包。
RegExp skinPredicateOf(MaskedSources sources) {
  final Set<String> derived = derivedPredicateNames(
    sources,
    seed: skinSeed,
    returnTypes: const <String>['bool', 'FushiGlassMaterial'],
  );
  return RegExp(
    derived.isEmpty ? skinSeed : '$skinSeed|\\b(?:${derived.join('|')})\\b',
  );
}

/// 按皮肤选一套实现的契约根接口：页面契约（`fushiContractBySkin`）与样式契约
/// （`fushiStyleBySkin`）。两者都是「按皮肤选出来的一套」，对外给布尔同样是逃逸口。
const Set<String> _skinContractRoots = <String>{
  'FushiSkinContract',
  'FushiSkinStyle',
};

bool _isBoolType(TypeAnnotation? type) =>
    type is NamedType && type.name.lexeme == 'bool';

/// 类型声明的直接父类型名（extends / implements / with / on）。
List<String> _superTypeNames(CompilationUnitMember d) => <String>[
  if (d is ClassDeclaration) ...<String>[
    ?d.extendsClause?.superclass.name.lexeme,
    for (final NamedType t in d.implementsClause?.interfaces ?? <NamedType>[])
      t.name.lexeme,
    for (final NamedType t in d.withClause?.mixinTypes ?? <NamedType>[])
      t.name.lexeme,
  ],
  if (d is MixinDeclaration) ...<String>[
    for (final NamedType t
        in d.onClause?.superclassConstraints ?? <NamedType>[])
      t.name.lexeme,
    for (final NamedType t in d.implementsClause?.interfaces ?? <NamedType>[])
      t.name.lexeme,
  ],
];

/// 类 / mixin 的名字；别的声明返回 null。
String? _typeNameOf(CompilationUnitMember d) => switch (d) {
  ClassDeclaration() => d.namePart.typeName.lexeme,
  MixinDeclaration() => d.name.lexeme,
  _ => null,
};

List<ClassMember> _membersOf(CompilationUnitMember d) => switch (d) {
  ClassDeclaration() => d.body.members,
  MixinDeclaration() => d.body.members,
  _ => const <ClassMember>[],
};

/// 实现了 [_skinContractRoots] 的类型 → 它们对外给的 `bool` 实例成员名。
///
/// 按语法树求（注释里的同名文本不算）：从根接口出发，沿 extends / implements /
/// with / on 求传递闭包（契约实现可以分在别的文件），再收每个类型体顶层的非静态
/// `bool` getter / 方法 / 字段。
Map<String, Set<String>> skinContractBoolMembers(MaskedSources sources) {
  final Map<String, CompilationUnit> units = <String, CompilationUnit>{};
  CompilationUnit unitOf(String path) => units.putIfAbsent(
    path,
    () => parseString(
      content: sources.raw[path]!.replaceAll('\r\n', '\n'),
      throwIfDiagnostics: false,
    ).unit,
  );
  final Set<String> contracts = <String>{..._skinContractRoots};
  final Map<String, CompilationUnitMember> declarations =
      <String, CompilationUnitMember>{};
  bool grew = true;
  while (grew) {
    grew = false;
    final RegExp mention = RegExp('\\b(?:${contracts.join('|')})\\b');
    for (final String path in sources.raw.keys) {
      if (!mention.hasMatch(sources.raw[path]!)) continue;
      if (!mention.hasMatch(sources.code(path))) continue;
      for (final CompilationUnitMember d in unitOf(path).declarations) {
        final String? name = _typeNameOf(d);
        if (name == null || contracts.contains(name)) continue;
        if (_superTypeNames(d).any(contracts.contains)) {
          contracts.add(name);
          declarations[name] = d;
          grew = true;
        }
      }
    }
  }
  final Map<String, Set<String>> members = <String, Set<String>>{};
  for (final MapEntry<String, CompilationUnitMember> entry
      in declarations.entries) {
    final Set<String> names = <String>{
      for (final ClassMember m in _membersOf(entry.value))
        ...switch (m) {
          MethodDeclaration(:final bool isStatic, :final bool isSetter)
              when !isStatic && !isSetter && _isBoolType(m.returnType) =>
            <String>[m.name.lexeme],
          FieldDeclaration(:final bool isStatic)
              when !isStatic && _isBoolType(m.fields.type) =>
            <String>[
              for (final VariableDeclaration v in m.fields.variables)
                v.name.lexeme,
            ],
          _ => const <String>[],
        },
    };
    if (names.isNotEmpty) members[entry.key] = names;
  }
  return members;
}

/// 组件层之外每个文件以 `x.成员` 形式读页面契约布尔成员的次数（0 次的不列）。
///
/// 未解析的语法树不知道 `x` 的静态类型，所以只在**提到了该契约类型名**的文件里
/// 数（契约实例要么经 `Contract.of(context)` 拿、要么带着类型注解传进来，都会写出
/// 类型名）；`this.` / `super.` 是契约自己的实现，不算。
Map<String, int> skinContractBoolReads(MaskedSources sources) {
  final Map<String, Set<String>> contracts = skinContractBoolMembers(sources);
  final Map<String, int> reads = <String, int>{};
  if (contracts.isEmpty) return reads;
  final RegExp mention = RegExp('\\b(?:${contracts.keys.join('|')})\\b');
  for (final String path in sources.raw.keys) {
    if (_componentLayers.any(path.startsWith)) continue;
    if (!mention.hasMatch(sources.raw[path]!)) continue;
    final String code = sources.code(path);
    final Set<String> members = <String>{
      for (final MapEntry<String, Set<String>> e in contracts.entries)
        if (RegExp('\\b${e.key}\\b').hasMatch(code)) ...e.value,
    };
    if (members.isEmpty) continue;
    final CompilationUnit unit = parseString(
      content: sources.raw[path]!.replaceAll('\r\n', '\n'),
      throwIfDiagnostics: false,
    ).unit;
    bool ownReceiver(Expression? target) =>
        target is ThisExpression || target is SuperExpression;
    int count = 0;
    for (final Expression e in nodesOf<Expression>(unit)) {
      final bool hit = switch (e) {
        PrefixedIdentifier(:final SimpleIdentifier identifier) =>
          members.contains(identifier.name),
        PropertyAccess(
          :final Expression? target,
          :final SimpleIdentifier propertyName,
        ) =>
          !ownReceiver(target) && members.contains(propertyName.name),
        MethodInvocation(
          :final Expression? target,
          :final SimpleIdentifier methodName,
        ) =>
          target != null &&
              !ownReceiver(target) &&
              members.contains(methodName.name),
        _ => false,
      };
      if (hit) count++;
    }
    if (count > 0) reads[path] = count;
  }
  return reads;
}

/// 组件层之外每个文件读皮肤判据的次数（0 次的不列）：判据函数 / 源头 / 转手
/// 声明的出现处，加上页面契约布尔成员的读取处（[skinContractBoolReads]）。
Map<String, int> skinPredicateReads(MaskedSources sources) {
  final RegExp predicate = skinPredicateOf(sources);
  final Map<String, int> reads = <String, int>{
    ...skinContractBoolReads(sources),
  };
  for (final MapEntry<String, String> entry in sources.raw.entries) {
    final String path = entry.key;
    if (_componentLayers.any(path.startsWith)) continue;
    final String source = entry.value;
    final bool literal = source.contains('design_system');
    // 快路径：不提判据名字的文件免掉整文件词法扫描。
    if (!literal && !predicate.hasMatch(source)) continue;
    int count = predicate.allMatches(sources.code(path)).length;
    if (literal) {
      count += _skinPrefLiteral.allMatches(maskComments(source)).length;
    }
    if (count > 0) reads[path] = (reads[path] ?? 0) + count;
  }
  return reads;
}

Map<String, int> _readsIn(Map<String, String> files) =>
    skinPredicateReads(MaskedSources(files));

void main() {
  test('组件层之外读皮肤判据的地方只减不增', () {
    final Map<String, int> actual = skinPredicateReads(
      MaskedSources(readLibSources()),
    );
    final List<String> actualLines = <String>[
      for (final String path in actual.keys.toList()..sort())
        '$path: ${actual[path]}',
    ];
    if (Platform.environment['SKIN_BRANCH_LEAK_WRITE'] == '1') {
      File(_baselinePath).writeAsStringSync('${actualLines.join('\n')}\n');
    }

    final List<String> baselineLines = File(_baselinePath)
        .readAsLinesSync()
        .map((String line) => line.trim())
        .where((String line) => line.isNotEmpty)
        .toList();
    final Map<String, int> baseline = <String, int>{};
    for (final String line in baselineLines) {
      final int colon = line.lastIndexOf(': ');
      expect(colon, greaterThan(0), reason: '基线行不是「路径: 次数」：$line');
      final String path = line.substring(0, colon);
      expect(baseline, isNot(contains(path)), reason: '基线里有重复行：$path');
      baseline[path] = int.parse(line.substring(colon + 2));
    }
    expect(
      baseline.keys.toList(),
      baseline.keys.toList()..sort(),
      reason: '基线要按路径字典序排好',
    );

    final List<String> grown = <String>[];
    final List<String> shrunk = <String>[];
    for (final String path in <String>{...actual.keys, ...baseline.keys}) {
      final int now = actual[path] ?? 0;
      final int was = baseline[path] ?? 0;
      if (now > was) grown.add('$path: $now（基线 $was）');
      if (now < was) {
        shrunk.add(now == 0 ? '$path（删掉这一行）' : '$path: $now（基线 $was）');
      }
    }
    expect(
      grown..sort(),
      isEmpty,
      reason:
          '这些文件在公共组件层之外新读了皮肤判据（isGlassDesign / '
          'glassMaterialOf / FushiGlassTheme / designSystem，或转手它们的顶层'
          '函数，或页面契约 FushiSkinContract 对外给的 bool 成员）。把分支收进 '
          'utils/components 或 utils/adaptive 的公共组件、契约给行为方法，'
          '不要往基线里加：\n${grown.join('\n')}',
    );
    expect(
      shrunk..sort(),
      isEmpty,
      reason: '这些文件读皮肤判据的地方变少了，把 $_baselinePath 里对应的行改小：\n${shrunk.join('\n')}',
    );
  });

  test('转手皮肤判据的顶层函数是从源码推出来的，不是手写名单', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final RegExp predicate = skinPredicateOf(sources);
    for (final String wrapper in <String>[
      // 功能层自己包的。
      // 功能层自己包的已全部收走（O2 第二轮）；功能层新包一层同样会被推出来，
      // 见下面「守卫自检」里的传递闭包用例。
      // 组件层包的、被功能页拿去分支的。
      'adaptiveSegmentedUsesPill(context)',
    ]) {
      expect(predicate.hasMatch(wrapper), isTrue, reason: wrapper);
    }
  });

  group('守卫自检', () {
    const String page = 'lib/src/pages/some_page.dart';

    test('功能页里调判据函数，按出现处计数', () {
      expect(
        _readsIn(<String, String>{
          page: '''
Widget build(BuildContext context) {
  final FushiGlassMaterial m = glassMaterialOf(context);
  final bool themed = isGlassDesignTheme(Theme.of(context));
  return isGlassDesign(context) ? const A() : const B();
}
''',
        }),
        <String, int>{page: 3},
      );
    });

    test('绕开判据函数直接读主题扩展 / 主题模型 / 偏好键，同样算', () {
      for (final String source in <String>[
        'final bool apple = base.extension<FushiGlassTheme>()?.glassDesign == true;',
        "final bool apple = appModel.themeNotifier.designSystem == 'glass';",
        'final bool flat = notifier.glassMaterial == FushiGlassMaterial.off;',
        "final bool apple = prefs['design_system'] == 'glass';",
        'final Widget w = Preview(glassDesign: true);',
      ]) {
        expect(
          _readsIn(<String, String>{page: source}),
          isNotEmpty,
          reason: source,
        );
      }
    });

    test('转手判据的顶层函数被拿去分支，同样算（闭包是传递的）', () {
      final Map<String, int> reads = _readsIn(<String, String>{
        'lib/src/utils/components/fushi_x.dart': '''
bool fushiUsesAppleRows(BuildContext context) => isGlassDesign(context);

bool fushiUsesAppleRowInsets(BuildContext context) =>
    fushiUsesAppleRows(context) && !compact(context);

extension FushiSkinContext on BuildContext {
  bool get usesAppleRows => fushiUsesAppleRows(this);
}
''',
        page: '''
Widget build(BuildContext context) {
  final Widget row = context.usesAppleRows ? const C() : const D();
  return fushiUsesAppleRowInsets(context) ? const A() : const B();
}
''',
      });
      expect(reads, <String, int>{page: 2});
    });

    test('公共组件层里读判据不算', () {
      const String source = 'void f() => use(isGlassDesign(context));';
      expect(
        _readsIn(<String, String>{
          'lib/src/utils/components/fushi_x.dart': source,
          'lib/src/utils/adaptive/adaptive_x.dart': source,
        }),
        isEmpty,
      );
    });

    test('只在注释、文档引用或无关字符串里提到不算', () {
      const String source = '''
/// 见 [isGlassDesign]。
// isGlassDesign(context) 的结果由公共组件消费；偏好键是 'design_system'。
const String note = 'isGlassDesign(context)';
''';
      expect(_readsIn(<String, String>{page: source}), isEmpty);
    });

    test('页面契约对外给的布尔被读，同样算（契约成员不是逃逸口）', () {
      const String contract = 'lib/src/media/x/x_skin.dart';
      final Map<String, int> reads = _readsIn(<String, String>{
        contract: '''
sealed class XSkin implements FushiSkinContract {
  static XSkin of(BuildContext context) => fushiContractBySkin<XSkin>(
    context, material: () => const _M(), apple: () => const _A());
  bool get tinted => false;
  bool usesRail(BuildContext context) => false;
  static bool helper = false;
  Widget? separator() => null;
}
final class _M extends XSkin {
  const _M();
  @override
  bool get tinted => true;
}
abstract class YSkin extends XSkin {
  final bool dense = false;
}
''',
        page: '''
Widget build(BuildContext context) {
  final XSkin skin = XSkin.of(context);
  if (skin.tinted) return const A();
  final bool rail = XSkin.of(context).usesRail(context);
  final Widget? sep = skin.separator();
  return (skin as YSkin).dense ? const B() : const C();
}
''',
        // 没提契约类型名的文件里同名成员不算（别的对象上的 `.tinted`）。
        'lib/src/pages/other_page.dart': 'bool f(Foo foo) => foo.tinted;',
      });
      expect(reads, <String, int>{page: 3});
    });

    test('页面契约的布尔成员是从源码求出的（含子类型新增的）', () {
      final Map<String, Set<String>> members = skinContractBoolMembers(
        MaskedSources(<String, String>{
          'lib/src/a.dart': '''
// class Decoy implements FushiSkinContract { bool get fake => true; }
class ASkin implements FushiSkinContract {
  bool get shown => true;
  final bool? flag = null;
  set hidden(bool v) {}
  static bool get global => true;
  Color tint() => const Color(0);
}
''',
          'lib/src/b.dart': '''
class BSkin extends ASkin {
  bool picked(BuildContext context) => false;
}
''',
        }),
      );
      expect(members, <String, Set<String>>{
        'ASkin': <String>{'shown', 'flag'},
        'BSkin': <String>{'picked'},
      });
    });

    test('同一个文件多读一处，次数就变', () {
      const String once = 'void f() => use(isGlassDesign(context));';
      expect(_readsIn(<String, String>{page: once}), <String, int>{page: 1});
      expect(
        _readsIn(<String, String>{
          page: '$once\nvoid g() => use(isGlassDesign(other));',
        }),
        <String, int>{page: 2},
      );
    });
  });
}
