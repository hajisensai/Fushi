import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart' show receiverOf;
import '../../helpers/dart_decl_ast.dart' show nodesOf;
import '../../helpers/design_predicate_scan.dart';
import '../../helpers/source_corpus.dart' show mentionsAny;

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
// - 契约上的旗：实现了 `FushiSkinStyle` 的类型（含沿 extends /
//   implements / with 继承它的子类型）本身就是「按皮肤选出来的一套」，它对外给的
//   `bool` 成员与 `Set<…>` 成员（「本外观有哪些取舍」的集合，调用方 `.contains(X)`
//   取）都等于把「现在是哪套皮肤」又交回调用方——`skin.tintedPanel ? A : B`、
//   `skin.traits.contains(T.x) ? A : B` 与 `isGlassDesign(context) ? A : B` 是同一件事。
//   所以组件层之外 `x.成员` 形式读这些成员的每一处都算（[skinContractFlagReads]），
//   契约要给的是行为（返回 widget / 样式 / 几何的方法），不是布尔或取舍集合。
//
// - 契约枚举的值：实现 `FushiSkinStyle` 的枚举（`SettingsKitStyle` …），它的值
//   （`X.apple` / `X.material`，含 `.apple` 简写）在枚举声明体之外被引用，就是
//   `skin == X.apple` 判皮肤（BUG-5866）。唯一放行 `fushiStyleBySkin` /
//   `fushiStyleByContentSkin` / `fushiStyleBySkinTheme` 的 `material:` / `apple:`
//   构造回调——那是选择点本身
//   （[skinContractEnumValueReads]）。
// - 皮肤旗名的布尔：`bool` 字段 / 形参 / 局部变量、返回 `bool` 的函数与方法，名字
//   去掉动词前缀与版式后缀后只剩皮肤旗词（`apple`、`glass`、`isApple`、
//   `usesM3eColumn`、`appleMenu`……）——调用方在组件层分派完把皮肤以布尔转手给子
//   组件，子组件再按它分支（BUG-5871，[skinFlagDeclarations]）。
// - Apple 调色板在不在：`extension<FushiAppleColors>()` 只在 Apple 主题里挂，判
//   null 就是判皮肤；组件层之外一律不读它，取色走 `appleColorsOf` /
//   `appleColorsOfTheme`（BUG-5871，[applePaletteProbeReads]）。
// - Apple 专用标记 scope 在不在：组件层里只在 Apple 外壳下挂、只带一个标记值
//   （`bool` / 枚举）的 scope——`FushiApple…` / `Apple…` 类型上返回 `bool` / 枚举
//   的静态 `maybe…`，如原先的 `FushiAppleSurfaceScope.maybeFormOf`——除了判
//   null / 比值没有别的用处，那就是判皮肤；组件层之外一律不探测，外壳差异由组件给
//   （`FushiDialogSurfaceFrame` / `FushiDialogSurfaceSwitch` /
//   `FushiSurfaceDismissAction`）。带数据的通道（`AppleSidebarLibraryScope` 下发
//   宿主、`AppleImportScope` 下发 compose 回调）子树要用它的内容，不算（BUG-5875，
//   [appleScopeProbeReads]）。
//
// 数的是「读判据的地方」（含 `import … show isGlassDesign` 那一处），不是分支
// 数。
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

/// 皮肤判据种子的标识符名集合（AST 扫描用）。
const Set<String> _skinSeedNames = <String>{
  'isGlassDesign',
  'isGlassDesignTheme',
  'glassMaterialOf',
  'FushiGlassTheme',
  'glassDesign',
  'glassMaterial',
  'designSystem',
};

/// 全库皮肤判据名字集：种子 + 顶层声明的传递闭包。
Set<String> _skinPredicateNames(MaskedSources sources) => <String>{
  ..._skinSeedNames,
  ...derivedPredicateNames(
    sources,
    seed: skinSeed,
    returnTypes: const <String>['bool', 'FushiGlassMaterial'],
  ),
};

/// 按皮肤选一套实现的契约根接口（`fushiStyleBySkin` 选一套）：契约是「按皮肤选
/// 出来的一套」，对外给布尔同样是逃逸口。
const Set<String> _skinContractRoots = <String>{'FushiSkinStyle'};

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
  if (d is EnumDeclaration) ...<String>[
    for (final NamedType t in d.implementsClause?.interfaces ?? <NamedType>[])
      t.name.lexeme,
    for (final NamedType t in d.withClause?.mixinTypes ?? <NamedType>[])
      t.name.lexeme,
  ],
];

/// 类 / mixin / 枚举的名字；别的声明返回 null。
String? _typeNameOf(CompilationUnitMember d) => switch (d) {
  ClassDeclaration() => d.namePart.typeName.lexeme,
  MixinDeclaration() => d.name.lexeme,
  EnumDeclaration() => d.namePart.typeName.lexeme,
  _ => null,
};

List<ClassMember> _membersOf(CompilationUnitMember d) => switch (d) {
  ClassDeclaration() => d.body.members,
  MixinDeclaration() => d.body.members,
  EnumDeclaration() => d.body.members,
  _ => const <ClassMember>[],
};

/// 一份契约实现的声明：所在文件、语法树节点。
typedef _ContractDecl = ({String path, CompilationUnitMember decl});

/// 实现了 [_skinContractRoots] 的全部类型（类 / mixin / 枚举）：从根接口出发，沿
/// extends / implements / with / on 求传递闭包（契约实现可以分在别的文件），按
/// 语法树求（注释里的同名文本不算）。
Map<String, _ContractDecl> _skinContracts(MaskedSources sources) {
  final Set<String> contracts = <String>{..._skinContractRoots};
  final Map<String, _ContractDecl> declarations = <String, _ContractDecl>{};
  bool grew = true;
  while (grew) {
    grew = false;
    final RegExp mention = RegExp('\\b(?:${contracts.join('|')})\\b');
    for (final String path in sources.raw.keys) {
      if (!mention.hasMatch(sources.raw[path]!)) continue;
      if (!mention.hasMatch(sources.code(path))) continue;
      for (final CompilationUnitMember d in _unitOf(
        sources,
        path,
      ).declarations) {
        final String? name = _typeNameOf(d);
        if (name == null || contracts.contains(name)) continue;
        if (_superTypeNames(d).any(contracts.contains)) {
          contracts.add(name);
          declarations[name] = (path: path, decl: d);
          grew = true;
        }
      }
    }
  }
  return declarations;
}

final Expando<Map<String, CompilationUnit>> _units =
    Expando<Map<String, CompilationUnit>>('skinLeakUnits');

/// [path] 的语法树（按 [sources] 实例缓存，同一份源码只解析一次）。
CompilationUnit _unitOf(MaskedSources sources, String path) =>
    (_units[sources] ??= <String, CompilationUnit>{}).putIfAbsent(
      path,
      () => parseString(
        content: sources.raw[path]!.replaceAll('\r\n', '\n'),
        throwIfDiagnostics: false,
      ).unit,
    );

/// 实现了 [_skinContractRoots] 的类型 → 它们对外给的 `bool` / `Set<…>` 实例成员名
/// （每个类型体顶层的非静态 getter / 方法 / 字段；枚举同样算）。
Map<String, Set<String>> skinContractFlagMembers(MaskedSources sources) {
  final Map<String, CompilationUnitMember> declarations =
      <String, CompilationUnitMember>{
        for (final MapEntry<String, _ContractDecl> e in _skinContracts(
          sources,
        ).entries)
          e.key: e.value.decl,
      };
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
    final CompilationUnit unit = _unitOf(sources, path);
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

/// 按设计系统选契约实现的函数：它们的 `material:` / `apple:` 构造回调就是选择点，
/// 回调里写契约枚举值是本分。`fushiStyleByContentSkin` 是内容层（列表 / 首页）的
/// 选择点，判据 `usesAppleContentLayer` 读 `FushiGlassTheme`，同样在种子闭包里。
const Set<String> _contractSelectors = <String>{
  'fushiStyleBySkin',
  'fushiStyleByContentSkin',
  'fushiStyleBySkinTheme',
};

/// [node] 在某个契约选择函数（[_contractSelectors]）的 `material:` / `apple:`
/// 实参里。
bool _inContractSelector(AstNode node) {
  for (AstNode? n = node.parent; n != null; n = n.parent) {
    if (n is NamedArgument &&
        (n.name.lexeme == 'material' || n.name.lexeme == 'apple')) {
      final AstNode? call = n.parent?.parent;
      if (call is MethodInvocation &&
          _contractSelectors.contains(call.methodName.name)) {
        return true;
      }
    }
  }
  return false;
}

/// 一个契约枚举：它的值名、声明所在文件与声明体的偏移范围。
typedef _ContractEnum = ({Set<String> values, String path, int start, int end});

/// 组件层之外，在契约枚举的声明体外引用它的值（`X.apple`、`.apple` 简写）的每一处，
/// [_inContractSelector] 里的除外（BUG-5866）。
List<SkinRead> skinContractEnumValueReads(MaskedSources sources) {
  final Map<String, _ContractEnum> enums = <String, _ContractEnum>{
    for (final MapEntry<String, _ContractDecl> e in _skinContracts(
      sources,
    ).entries)
      if (e.value.decl case final EnumDeclaration d)
        e.key: (
          values: <String>{
            for (final EnumConstantDeclaration c in d.body.constants)
              c.name.lexeme,
          },
          path: e.value.path,
          start: d.offset,
          end: d.end,
        ),
  };
  final List<SkinRead> reads = <SkinRead>[];
  if (enums.isEmpty) return reads;
  final RegExp mention = RegExp('\\b(?:${enums.keys.join('|')})\\b');
  for (final String path in sources.raw.keys) {
    if (_componentLayers.any(path.startsWith)) continue;
    if (!mention.hasMatch(sources.raw[path]!)) continue;
    final String code = sources.code(path);
    final Map<String, _ContractEnum> here = <String, _ContractEnum>{
      for (final MapEntry<String, _ContractEnum> e in enums.entries)
        if (RegExp('\\b${e.key}\\b').hasMatch(code)) e.key: e.value,
    };
    if (here.isEmpty) continue;
    final Set<String> shorthand = <String>{
      for (final _ContractEnum e in here.values) ...e.values,
    };
    bool ownBody(AstNode node) => here.values.any(
      (_ContractEnum e) =>
          e.path == path && node.offset >= e.start && node.end <= e.end,
    );
    final CompilationUnit unit = _unitOf(sources, path);
    for (final Expression e in nodesOf<Expression>(unit)) {
      final String? name = switch (e) {
        PrefixedIdentifier(
          :final SimpleIdentifier prefix,
          :final SimpleIdentifier identifier,
        )
            when here[prefix.name]?.values.contains(identifier.name) ?? false =>
          '${prefix.name}.${identifier.name}',
        DotShorthandPropertyAccess(:final SimpleIdentifier propertyName)
            when shorthand.contains(propertyName.name) =>
          '.${propertyName.name}',
        _ => null,
      };
      if (name == null || ownBody(e) || _inContractSelector(e)) continue;
      reads.add((
        path: path,
        line: unit.lineInfo.getLocation(e.offset).lineNumber,
        name: name,
      ));
    }
  }
  return reads;
}

/// 皮肤旗词（驼峰拆词后逐词比，小写；与 `skin_style_contract_guard_test` 同表）。
const Set<String> _skinFlagWords = <String>{
  'apple',
  'glass',
  'material',
  'cupertino',
  'm3e',
  'md3',
};

/// 布尔名里不改变「这是哪套皮肤」含义的动词前缀。
const Set<String> _flagPrefixes = <String>{
  'is',
  'use',
  'uses',
  'has',
  'show',
  'shows',
  'prefer',
  'prefers',
};

/// 布尔名里不改变「这是哪套皮肤」含义的版式后缀。
const Set<String> _flagSuffixes = <String>{
  'style',
  'skin',
  'chrome',
  'design',
  'look',
  'layout',
  'menu',
  'form',
  'column',
  'mode',
  'variant',
};

/// 驼峰 / 下划线名拆成小写词（`usesM3eColumn` → uses / m3e / column）。
List<String> _wordsOf(String name) => name
    .replaceAll('_', ' ')
    .replaceAllMapped(RegExp('(?<=[a-z0-9])(?=[A-Z])'), (Match _) => ' ')
    .split(' ')
    .where((String w) => w.isNotEmpty)
    .map((String w) => w.toLowerCase())
    .toList();

/// [name] 去掉 [_flagPrefixes] / [_flagSuffixes] 后只剩皮肤旗词：这是一个「现在是
/// 哪套皮肤」的布尔名（`apple`、`isGlass`、`appleMenu`、`usesM3eColumn`）。
bool isSkinFlagName(String name) {
  final List<String> words = _wordsOf(name);
  while (words.isNotEmpty && _flagPrefixes.contains(words.first)) {
    words.removeAt(0);
  }
  while (words.isNotEmpty && _flagSuffixes.contains(words.last)) {
    words.removeLast();
  }
  return words.isNotEmpty && words.every(_skinFlagWords.contains);
}

/// [skinFlagDeclarations] 的快路径：遮蔽后代码里有没有名字含皮肤词的 `bool 名字` /
/// `bool get 名字`。皮肤旗名的每个词都是皮肤词（[isSkinFlagName]），所以这是它的超集；
/// 只判有无、不取名字（名字一律从语法树取）。
final RegExp _boolWithSkinWord = RegExp(
  r'\bbool\??\s+(?:get\s+)?\w*(?:'
  '${_skinFlagWords.join('|')})',
  caseSensitive: false,
);

bool _isBool(TypeAnnotation? type) =>
    type is NamedType && type.name.lexeme == 'bool';

/// 组件层之外以皮肤旗名声明的布尔：字段、形参、变量、返回 `bool` 的函数 / 方法 /
/// getter（BUG-5871 构造参数转手）。每处声明计一处。
List<SkinRead> skinFlagDeclarations(MaskedSources sources) {
  final List<SkinRead> reads = <SkinRead>[];
  for (final String path in sources.raw.keys) {
    if (_componentLayers.any(path.startsWith)) continue;
    // 快路径：没有一个 `bool 名字` 含皮肤词的文件免掉解析。
    if (!_boolWithSkinWord.hasMatch(sources.code(path))) continue;
    final CompilationUnit unit = _unitOf(sources, path);
    void add(Token name) {
      if (!isSkinFlagName(name.lexeme)) return;
      reads.add((
        path: path,
        line: unit.lineInfo.getLocation(name.offset).lineNumber,
        name: 'bool ${name.lexeme}',
      ));
    }

    for (final VariableDeclarationList list in nodesOf<VariableDeclarationList>(
      unit,
    )) {
      if (!_isBool(list.type)) continue;
      for (final VariableDeclaration v in list.variables) {
        add(v.name);
      }
    }
    for (final FormalParameter p in nodesOf<FormalParameter>(unit)) {
      final Token? name = p.name;
      if (name != null && p.functionTypedSuffix == null && _isBool(p.type)) {
        add(name);
      }
    }
    for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit)) {
      if (!m.isSetter && _isBool(m.returnType)) add(m.name);
    }
    for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(unit)) {
      if (!f.isSetter && _isBool(f.returnType)) add(f.name);
    }
  }
  return reads..sort(
    (SkinRead a, SkinRead b) =>
        a.path == b.path ? a.line.compareTo(b.line) : a.path.compareTo(b.path),
  );
}

/// 组件层之外读 Apple 调色板扩展（`extension<FushiAppleColors>()`）的每一处：它
/// 只在 Apple 主题里挂，判 null 就是判皮肤（BUG-5871）。
List<SkinRead> applePaletteProbeReads(MaskedSources sources) {
  final List<SkinRead> reads = <SkinRead>[];
  for (final String path in sources.raw.keys) {
    if (_componentLayers.any(path.startsWith)) continue;
    if (!sources.raw[path]!.contains('FushiAppleColors')) continue;
    if (!sources.code(path).contains('FushiAppleColors')) continue;
    final CompilationUnit unit = _unitOf(sources, path);
    for (final MethodInvocation m in nodesOf<MethodInvocation>(unit)) {
      if (m.methodName.name != 'extension') continue;
      final bool palette =
          m.typeArguments?.arguments.any(
            (TypeAnnotation t) =>
                t is NamedType && t.name.lexeme == 'FushiAppleColors',
          ) ??
          false;
      if (!palette) continue;
      reads.add((
        path: path,
        line: unit.lineInfo.getLocation(m.methodName.offset).lineNumber,
        name: 'extension<FushiAppleColors>',
      ));
    }
  }
  return reads;
}

/// Apple 专用组件类型名：`FushiApple…` / `Apple…`（组件层里只在 Apple 外壳下挂的
/// scope、宿主都这样命名）。
final RegExp _appleComponentType = RegExp(r'^(?:Fushi)?Apple[A-Z]');

/// Apple 专用标记 scope 的探测：`FushiApple…` / `Apple…` 类型 → 它返回 `bool` /
/// 枚举（可空）的静态 `maybe…` 成员名。从源码声明求出（不是手写名单）；返回别的
/// 类型的是带数据的通道，不在其中。
Map<String, Set<String>> appleMarkerProbes(MaskedSources sources) {
  // 「是不是枚举」按语法树判（注释 / 字符串里的 `enum X` 不是声明）；原文 contains
  // 只当省掉解析的预筛。
  final Map<String, bool> enumByName = <String, bool>{};
  bool isEnum(String name) => enumByName.putIfAbsent(
    name,
    () => sources.raw.keys.any(
      (String path) =>
          sources.raw[path]!.contains('enum $name') &&
          _unitOf(sources, path).declarations.any(
            (CompilationUnitMember d) =>
                d is EnumDeclaration && d.namePart.typeName.lexeme == name,
          ),
    ),
  );
  final Map<String, Set<String>> probes = <String, Set<String>>{};
  for (final String path in sources.raw.keys) {
    final String raw = sources.raw[path]!;
    if (!raw.contains('maybe') || !raw.contains('Apple')) continue;
    for (final CompilationUnitMember d in _unitOf(sources, path).declarations) {
      final String? type = _typeNameOf(d);
      if (type == null || !_appleComponentType.hasMatch(type)) continue;
      for (final ClassMember m in _membersOf(d)) {
        if (m is! MethodDeclaration || !m.isStatic) continue;
        if (!m.name.lexeme.startsWith('maybe')) continue;
        final TypeAnnotation? returned = m.returnType;
        if (returned is! NamedType) continue;
        final String name = returned.name.lexeme;
        if (name != 'bool' && !isEnum(name)) continue;
        (probes[type] ??= <String>{}).add(m.name.lexeme);
      }
    }
  }
  return probes;
}

/// 组件层之外探测 Apple 专用标记 scope（[appleMarkerProbes]）的每一处：调用或拆下来
/// 当函数用。这类 scope 只在 Apple 外壳里挂、只带标记值，判 null / 比值就是判皮肤
/// （BUG-5875：`FushiAppleSurfaceScope.maybeFormOf`）。
List<SkinRead> appleScopeProbeReads(MaskedSources sources) {
  final List<SkinRead> reads = <SkinRead>[];
  final Map<String, Set<String>> markers = appleMarkerProbes(sources);
  if (markers.isEmpty) return reads;
  bool probe(String type, String member) =>
      markers[type]?.contains(member) ?? false;
  for (final String path in sources.raw.keys) {
    if (_componentLayers.any(path.startsWith)) continue;
    if (!sources.raw[path]!.contains('.maybe')) continue;
    if (!sources.code(path).contains('.maybe')) continue;
    final CompilationUnit unit = _unitOf(sources, path);
    for (final MethodInvocation m in nodesOf<MethodInvocation>(unit)) {
      final Expression? target = receiverOf(m);
      if (target is! SimpleIdentifier) continue;
      if (!probe(target.name, m.methodName.name)) continue;
      reads.add((
        path: path,
        line: unit.lineInfo.getLocation(m.methodName.offset).lineNumber,
        name: '${target.name}.${m.methodName.name}',
      ));
    }
    for (final PrefixedIdentifier p in nodesOf<PrefixedIdentifier>(unit)) {
      if (!probe(p.prefix.name, p.identifier.name)) continue;
      reads.add((
        path: path,
        line: unit.lineInfo.getLocation(p.identifier.offset).lineNumber,
        name: '${p.prefix.name}.${p.identifier.name}',
      ));
    }
  }
  return reads;
}

/// 组件层之外读皮肤判据的每一处：判据函数 / 源头 / 转手声明的出现处，加上契约旗
/// 成员的读取处（[skinContractFlagReads]）、契约枚举值的引用处
/// （[skinContractEnumValueReads]）、皮肤旗名的布尔声明（[skinFlagDeclarations]）与
/// Apple 调色板扩展的读取处（[applePaletteProbeReads]）与 Apple 专用 scope 的探测处
/// （[appleScopeProbeReads]）。按文件、行排好。
List<SkinRead> skinPredicateReadSites(MaskedSources sources) {
  final Set<String> predicateNames = _skinPredicateNames(sources);
  final List<SkinRead> reads = <SkinRead>[
    ...skinContractFlagReads(sources),
    ...skinContractEnumValueReads(sources),
    ...skinFlagDeclarations(sources),
    ...applePaletteProbeReads(sources),
    ...appleScopeProbeReads(sources),
  ];
  for (final MapEntry<String, String> entry in sources.raw.entries) {
    final String path = entry.key;
    if (_componentLayers.any(path.startsWith)) continue;
    final String source = entry.value;
    final bool literal = source.contains('design_system');
    // 快路径：不提判据名字与偏好键字面量的文件免掉解析。
    if (!literal && !mentionsAny(source, predicateNames)) continue;
    final CompilationUnit unit = _unitOf(sources, path);
    int lineOfNode(AstNode n) => unit.lineInfo.getLocation(n.offset).lineNumber;
    // 逐个标识符 token 看，不按节点类型挑：形参 / 字段 / 局部变量的声明名在语法树上
    // 是 token 不是 SimpleIdentifier，转手声明（`{required bool glassDesign}`）也要数到。
    // 注释挂在 precedingComments 上，不在这条 token 链里。
    final Token end = unit.endToken;
    for (Token t = unit.beginToken; ; t = t.next!) {
      if (t.type == TokenType.IDENTIFIER && predicateNames.contains(t.lexeme)) {
        reads.add((
          path: path,
          line: unit.lineInfo.getLocation(t.offset).lineNumber,
          name: t.lexeme,
        ));
      }
      if (identical(t, end) || t.type == TokenType.EOF) break;
    }
    if (literal) {
      for (final SimpleStringLiteral s in nodesOf<SimpleStringLiteral>(unit)) {
        if (s.parent is! AdjacentStrings && s.value == 'design_system') {
          reads.add((path: path, line: lineOfNode(s), name: 'design_system'));
        }
      }
      for (final AdjacentStrings s in nodesOf<AdjacentStrings>(unit)) {
        if (s.stringValue == 'design_system') {
          reads.add((path: path, line: lineOfNode(s), name: 'design_system'));
        }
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
          '函数，或 FushiSkinStyle 契约对外给的 bool / Set 成员、契约枚举值、'
          '皮肤旗名的布尔、extension<FushiAppleColors>()、Apple 专用标记 scope '
          '的 maybe… 探测）。把分支收进 '
          'utils/components 或 utils/adaptive 的公共组件，'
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
    final Set<String> predicates = _skinPredicateNames(sources);
    for (final String wrapper in <String>[
      // 功能层自己包的。
      // 功能层自己包的已全部收走（O2 第二轮）；功能层新包一层同样会被推出来，
      // 见下面「守卫自检」里的传递闭包用例。
      // 组件层包的、被功能页拿去分支的。
      'adaptiveSegmentedUsesPill',
    ]) {
      expect(predicates, contains(wrapper), reason: wrapper);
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
        'class P { const P({required this.designSystem}); final Object designSystem; }',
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
sealed class XSkin implements FushiSkinStyle {
  static XSkin of(BuildContext context) => fushiStyleBySkin<XSkin>(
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
// class Decoy implements FushiSkinStyle { bool get fake => true; }
class ASkin implements FushiSkinStyle {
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

    test('契约枚举值在声明体外被引用按出现处计数，契约体内与选择回调里不计', () {
      final List<SkinRead> sites = skinPredicateReadSites(
        MaskedSources(<String, String>{
          page: '''
enum _XSkin implements FushiSkinStyle {
  material,
  apple;

  static _XSkin of(BuildContext context) => fushiStyleBySkin<_XSkin>(
    context, material: () => _XSkin.material, apple: () => _XSkin.apple);
  double get radius => this == _XSkin.apple ? 12 : 28;
  IconData get icon => switch (this) {
    _XSkin.material => A,
    _XSkin.apple => B,
  };
}
// _XSkin.apple 只在注释里提到不算。
Widget build(BuildContext context, _XSkin skin) {
  final _XSkin picked = fushiStyleBySkinTheme<_XSkin>(
    Theme.of(context), material: () => _XSkin.material, apple: () => _XSkin.apple);
  if (skin == _XSkin.apple) return const A();
  return switch (skin) {
    _XSkin.material => const B(),
    .apple => const C(),
  };
}
''',
        }),
      );
      expect(sites.map(_siteOf), <String>[
        '$page:17: _XSkin.apple',
        '$page:19: _XSkin.material',
        '$page:20: .apple',
      ]);
    });

    test('契约枚举上的 bool 成员被读，同样算（枚举契约也不许给布尔）', () {
      final Map<String, int> reads = _readsIn(<String, String>{
        page: '''
enum _GridSkin implements FushiSkinStyle {
  material,
  apple;
  bool get jiggles => this == _GridSkin.apple;
}
Widget build(BuildContext context) =>
    _GridSkin.of(context).jiggles ? const A() : const B();
''',
      });
      expect(reads, <String, int>{page: 1});
    });

    test('皮肤旗名的布尔声明（构造参数转手）按声明处计数，平台 / 别的含义不算', () {
      final List<SkinRead> sites = skinFlagDeclarations(
        MaskedSources(<String, String>{
          page: '''
class _Row extends StatelessWidget {
  const _Row({required this.apple, this.appleMenu = false});
  final bool apple;
  final bool appleMenu;
  static bool usesM3eColumn(BuildContext context) => true;
  Widget _list({required bool m3e}) => const A();
  void f() {
    final bool isGlass = true;
    final bool isApplePlatform = Platform.isIOS;
    final bool appleMusicOn = true;
    final bool coverMaterial = false;
    final int apple2 = 0;
  }
}
''',
          'lib/src/utils/components/fushi_x.dart': 'final bool apple = true;',
        }),
      );
      expect(sites.map(_siteOf), <String>[
        '$page:3: bool apple',
        '$page:4: bool appleMenu',
        '$page:5: bool usesM3eColumn',
        '$page:6: bool m3e',
        '$page:8: bool isGlass',
      ]);
      expect(isSkinFlagName('showsGlassChrome'), isTrue);
      expect(isSkinFlagName('md3Desktop'), isFalse);
      expect(isSkinFlagName('materialYou'), isFalse);
    });

    test('组件层之外读 Apple 调色板扩展（判 null 即判皮肤）按出现处计数', () {
      const String probe = '''
Color f(ThemeData theme) {
  final FushiAppleColors? apple = theme.extension<FushiAppleColors>();
  return theme.extension<FushiEinkTheme>() == null ? A : B;
}
''';
      final List<SkinRead> sites = applePaletteProbeReads(
        MaskedSources(<String, String>{
          page: probe,
          'lib/src/utils/components/fushi_x.dart': probe,
        }),
      );
      expect(sites.map(_siteOf), <String>[
        '$page:2: extension<FushiAppleColors>',
      ]);
    });

    test('组件层之外探测 Apple 专用标记 scope（判 null 即判皮肤）按出现处计数，'
        '带数据的通道不算', () {
      const String component = '''
enum FushiAppleSurfaceForm { sheet, page }
class FushiAppleSurfaceScope extends InheritedWidget {
  static FushiAppleSurfaceForm? maybeFormOf(BuildContext context) => null;
}
class AppleCompactScope extends InheritedWidget {
  static bool? maybeOf(BuildContext context) => null;
}
class AppleSidebarLibraryScope extends InheritedWidget {
  static AppleSidebarLibraryHost? maybeOf(BuildContext context) => null;
}
class FushiCarouselScope extends InheritedWidget {
  static bool? maybeOf(BuildContext context) => null;
}
''';
      const String probe = '''
Widget f(BuildContext context) {
  final Object? form = FushiAppleSurfaceScope.maybeFormOf(context);
  final bool? Function(BuildContext) tear = AppleCompactScope.maybeOf;
  final Object? host = AppleSidebarLibraryScope.maybeOf(context);
  final Object? other = FushiCarouselScope.maybeOf(context);
  return X();
}
''';
      final MaskedSources sources = MaskedSources(<String, String>{
        page: probe,
        'lib/src/utils/adaptive/fushi_x.dart': '$component$probe',
      });
      expect(appleMarkerProbes(sources), <String, Set<String>>{
        'FushiAppleSurfaceScope': <String>{'maybeFormOf'},
        'AppleCompactScope': <String>{'maybeOf'},
      });
      expect(appleScopeProbeReads(sources).map(_siteOf), <String>[
        '$page:2: FushiAppleSurfaceScope.maybeFormOf',
        '$page:3: AppleCompactScope.maybeOf',
      ]);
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
