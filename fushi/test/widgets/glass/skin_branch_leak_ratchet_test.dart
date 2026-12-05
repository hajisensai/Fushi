import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart' show receiverOf;
import '../../helpers/dart_decl_ast.dart' show nodesOf;
import '../../helpers/design_predicate_scan.dart';
import '../../helpers/source_guard.dart';

// 「皮肤分支外泄」守卫（架构重构 O2「皮肤分支收进组件」收口，零容忍）：设计系统
// 判据只在公共组件层（`lib/src/utils/components/**`、`lib/src/utils/adaptive/**`）
// 里被读，功能页经公共组件 / 样式契约拿到两套外观，不自己判。组件层之外**任何**一处
// 读皮肤判据即红，失败信息逐处给出 `文件:行: 名字`；把分支收进公共组件或契约的行为
// 方法，不设基线（O2 第一轮的按文件计数基线已清零删除）。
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
// - 契约上的旗：实现了 `FushiSkinContract` / `FushiSkinStyle` 的类型（含沿 extends /
//   implements / with 继承它的子类型）本身就是「按皮肤选出来的一套」，它对外给的
//   `bool` 成员与 `Set<…>` 成员（「本外观有哪些取舍」的集合，调用方 `.contains(X)`
//   取）都等于把「现在是哪套皮肤」又交回调用方——`skin.tintedPanel ? A : B`、
//   `skin.traits.contains(T.x) ? A : B` 与 `isGlassDesign(context) ? A : B` 是同一件事。
//   所以组件层之外 `x.成员` 形式读这些成员的每一处都算（[skinContractFlagReads]），
//   契约要给的是行为（返回 widget / 样式 / 几何的方法），不是布尔或取舍集合。
//
// 数的是「读判据的地方」（含 `import … show isGlassDesign` 那一处），不是分支
// 数。认不到的（另案登记）：契约枚举值比较（BUG-5866）、判据换名经构造参数转手、
// Apple 调色板扩展判 null（BUG-5871）。
//
// 唯一的显式例外是声明式能力表（[_declaredExceptions]）：按「文件: 成员」写明理由与
// 精确次数，次数变了（多或少）都红。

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

/// 契约上会把「是哪套皮肤」交回调用方的成员类型：`bool`，以及取舍集合 `Set<…>`。
bool _isFlagType(TypeAnnotation? type) =>
    type is NamedType &&
    (type.name.lexeme == 'bool' || type.name.lexeme == 'Set');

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

/// 实现了 [_skinContractRoots] 的类型 → 它们对外给的 `bool` / `Set<…>` 实例成员名。
///
/// 按语法树求（注释里的同名文本不算）：从根接口出发，沿 extends / implements /
/// with / on 求传递闭包（契约实现可以分在别的文件），再收每个类型体顶层的非静态
/// `bool` / `Set<…>` getter / 方法 / 字段。
Map<String, Set<String>> skinContractFlagMembers(MaskedSources sources) {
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
              when !isStatic && !isSetter && _isFlagType(m.returnType) =>
            <String>[m.name.lexeme],
          FieldDeclaration(:final bool isStatic)
              when !isStatic && _isFlagType(m.fields.type) =>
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

/// 一处皮肤判据读取：文件、行号（1 起）、读到的名字。
typedef SkinRead = ({String path, int line, String name});

String _siteOf(SkinRead r) => '${r.path}:${r.line}: ${r.name}';

/// 组件层之外以 `x.成员` 形式读契约旗成员（`bool` / `Set<…>`）的每一处。
///
/// 未解析的语法树不知道 `x` 的静态类型，所以只在**提到了该契约类型名**的文件里
/// 数（契约实例要么经 `Contract.of(context)` 拿、要么带着类型注解传进来，都会写出
/// 类型名）；`this.` / `super.` 是契约自己的实现，不算。
List<SkinRead> skinContractFlagReads(MaskedSources sources) {
  final Map<String, Set<String>> contracts = skinContractFlagMembers(sources);
  final List<SkinRead> reads = <SkinRead>[];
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
    for (final Expression e in nodesOf<Expression>(unit)) {
      final SimpleIdentifier? hit = switch (e) {
        PrefixedIdentifier(:final SimpleIdentifier identifier)
            when members.contains(identifier.name) =>
          identifier,
        // 接收者经 [receiverOf] 取（级联段取级联目标，见 ast_receiver.dart）。
        PropertyAccess(:final SimpleIdentifier propertyName)
            when !ownReceiver(receiverOf(e)) &&
                members.contains(propertyName.name) =>
          propertyName,
        MethodInvocation(:final SimpleIdentifier methodName)
            when receiverOf(e) != null &&
                !ownReceiver(receiverOf(e)) &&
                members.contains(methodName.name) =>
          methodName,
        _ => null,
      };
      if (hit == null) continue;
      reads.add((
        path: path,
        line: unit.lineInfo.getLocation(hit.offset).lineNumber,
        name: hit.name,
      ));
    }
  }
  return reads;
}

/// 组件层之外读皮肤判据的每一处：判据函数 / 源头 / 转手声明的出现处，加上契约旗
/// 成员的读取处（[skinContractFlagReads]）。按文件、行排好。
List<SkinRead> skinPredicateReadSites(MaskedSources sources) {
  final RegExp predicate = skinPredicateOf(sources);
  final List<SkinRead> reads = <SkinRead>[...skinContractFlagReads(sources)];
  for (final MapEntry<String, String> entry in sources.raw.entries) {
    final String path = entry.key;
    if (_componentLayers.any(path.startsWith)) continue;
    final String source = entry.value;
    final bool literal = source.contains('design_system');
    // 快路径：不提判据名字的文件免掉整文件词法扫描。
    if (!literal && !predicate.hasMatch(source)) continue;
    for (final Match m in predicate.allMatches(sources.code(path))) {
      reads.add((path: path, line: lineOf(source, m.start), name: m.group(0)!));
    }
    if (literal) {
      for (final Match m in _skinPrefLiteral.allMatches(maskComments(source))) {
        reads.add((
          path: path,
          line: lineOf(source, m.start),
          name: 'design_system',
        ));
      }
    }
  }
  return reads..sort((SkinRead a, SkinRead b) {
    final int byPath = a.path.compareTo(b.path);
    return byPath != 0 ? byPath : a.line.compareTo(b.line);
  });
}

/// 每个文件读皮肤判据的次数（0 次的不列）：自检用的汇总视图。
Map<String, int> skinPredicateReads(MaskedSources sources) {
  final Map<String, int> counts = <String, int>{};
  for (final SkinRead r in skinPredicateReadSites(sources)) {
    counts[r.path] = (counts[r.path] ?? 0) + 1;
  }
  return counts;
}

/// 声明式能力表的显式例外：`文件: 成员` → 精确次数与理由。只收「某一项只在一套
/// 设计系统下存在」的声明式可见性表，不收任何版式 / 取值分支。
const Map<String, ({int count, String why})> _declaredExceptions =
    <String, ({int count, String why})>{
      'lib/src/settings/settings_schema_appearance.dart: fushiSkinHas': (
        count: 2,
        why:
            '外观设置的「侧栏样式」只在 M3E 重设计外壳存在、「玻璃画质」只在 Apple '
            '存在：设置 schema 是不带 BuildContext 的常量树，项的有无只能在 '
            '`visible` 回调里按设计系统声明（fushiSkinHas 声明式能力）',
      ),
    };

/// [reads] 扣掉 [_declaredExceptions] 后剩下的违规（`文件:行: 名字`），以及次数与
/// 登记不符的例外条目。
({List<String> violations, List<String> staleExceptions}) skinLeakVerdict(
  List<SkinRead> reads, {
  Map<String, ({int count, String why})> exceptions = _declaredExceptions,
}) {
  final Map<String, List<SkinRead>> byException = <String, List<SkinRead>>{};
  final List<String> violations = <String>[];
  for (final SkinRead r in reads) {
    final String key = '${r.path}: ${r.name}';
    if (exceptions.containsKey(key)) {
      (byException[key] ??= <SkinRead>[]).add(r);
    } else {
      violations.add(_siteOf(r));
    }
  }
  final List<String> stale = <String>[
    for (final MapEntry<String, ({int count, String why})> e
        in exceptions.entries)
      if ((byException[e.key]?.length ?? 0) != e.value.count)
        '${e.key}：登记 ${e.value.count} 处，实际 '
            '${byException[e.key]?.length ?? 0} 处',
  ];
  return (violations: violations, staleExceptions: stale);
}

Map<String, int> _readsIn(Map<String, String> files) =>
    skinPredicateReads(MaskedSources(files));

void main() {
  test('组件层之外不读皮肤判据（零容忍）', () {
    final ({List<String> violations, List<String> staleExceptions}) verdict =
        skinLeakVerdict(
          skinPredicateReadSites(MaskedSources(readLibSources())),
        );
    expect(
      verdict.violations,
      isEmpty,
      reason:
          '这些地方在公共组件层之外读了皮肤判据（isGlassDesign / '
          'glassMaterialOf / FushiGlassTheme / designSystem，或转手它们的顶层'
          '函数，或 FushiSkinContract / FushiSkinStyle 契约对外给的 bool / Set '
          '成员）。把分支收进 utils/components 或 utils/adaptive 的公共组件，'
          '或让契约给行为方法（返回 widget / 取值），不要加例外：\n'
          '${verdict.violations.join('\n')}',
    );
    expect(
      verdict.staleExceptions,
      isEmpty,
      reason:
          '声明式能力表例外的次数与登记不符，改 _declaredExceptions：\n'
          '${verdict.staleExceptions.join('\n')}',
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

    test('契约的旗成员（bool / Set）是从源码求出的（含子类型新增的）', () {
      final Map<String, Set<String>> members = skinContractFlagMembers(
        MaskedSources(<String, String>{
          'lib/src/a.dart': '''
// class Decoy implements FushiSkinContract { bool get fake => true; }
class ASkin implements FushiSkinContract {
  bool get shown => true;
  final bool? flag = null;
  set hidden(bool v) {}
  static bool get global => true;
  Color tint() => const Color(0);
  Set<ATrait> get traits => const <ATrait>{};
  List<Color> get swatches => const <Color>[];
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
        'ASkin': <String>{'shown', 'flag', 'traits'},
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

    test('契约上的取舍集合被 .contains 读，同样算（换成集合不是逃逸口）', () {
      final Map<String, int> reads = _readsIn(<String, String>{
        page: '''
enum _ShellTrait { titleInBar, edge }
sealed class _ShellSkin implements FushiSkinStyle {
  Set<_ShellTrait> get traits;
  Widget titleRow(Widget Function() bar);
}
final class _M extends _ShellSkin {
  @override
  Set<_ShellTrait> get traits => const <_ShellTrait>{_ShellTrait.edge};
  @override
  Widget titleRow(Widget Function() bar) => bar();
}
Widget build(BuildContext context, _ShellSkin skin) {
  final Widget row = skin.titleRow(() => const A());
  if (skin.traits.contains(_ShellTrait.edge)) return row;
  return _ShellSkin.of(context).traits.contains(_ShellTrait.titleInBar)
      ? const B()
      : row;
}
''',
      });
      expect(reads, <String, int>{page: 2});
    });

    test('零容忍：功能页读一处判据即红，失败信息给出 文件:行: 名字', () {
      final ({List<String> violations, List<String> staleExceptions}) verdict =
          skinLeakVerdict(
            skinPredicateReadSites(
              MaskedSources(<String, String>{
                page: '''
Widget build(BuildContext context) {
  final Widget a = const A();
  return isGlassDesign(context) ? a : const B();
}
''',
                'lib/src/utils/components/fushi_x.dart':
                    'void f() => use(isGlassDesign(context));',
              }),
            ),
            exceptions: const <String, ({int count, String why})>{},
          );
      expect(verdict.violations, <String>['$page:3: isGlassDesign']);
      expect(verdict.staleExceptions, isEmpty);
    });

    test('声明式例外按「文件: 成员」精确计数，多一处少一处都红', () {
      const Map<String, ({int count, String why})> exceptions =
          <String, ({int count, String why})>{
            '$page: options': (count: 1, why: '自检'),
          };
      const String source = '''
final class _AppearanceSkin implements FushiSkinStyle {
  const _AppearanceSkin(this.options);
  final Set<int> options;
}
bool a(BuildContext c) => _AppearanceSkin.of(c).options.contains(1);
''';
      List<SkinRead> sitesOf(String src) =>
          skinPredicateReadSites(MaskedSources(<String, String>{page: src}));
      final ({List<String> violations, List<String> staleExceptions}) once =
          skinLeakVerdict(sitesOf(source), exceptions: exceptions);
      expect(once.violations, isEmpty);
      expect(once.staleExceptions, isEmpty);
      final ({List<String> violations, List<String> staleExceptions}) twice =
          skinLeakVerdict(
            sitesOf(
              '$source\nbool b(BuildContext c) => '
              '_AppearanceSkin.of(c).options.contains(2);',
            ),
            exceptions: exceptions,
          );
      expect(twice.staleExceptions, hasLength(1));
      final ({List<String> violations, List<String> staleExceptions}) none =
          skinLeakVerdict(
            sitesOf('final class _AppearanceSkin implements FushiSkinStyle {}'),
            exceptions: exceptions,
          );
      expect(none.staleExceptions, hasLength(1));
    });
  });
}
