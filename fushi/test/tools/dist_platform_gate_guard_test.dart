// 守卫：一个测试文件里按用例限定平台的测试，派发层一定把文件排到它能跑的平台上；
// 不许再出现「整文件钉在 A 平台、只在 B 平台跑的用例零覆盖」。
//
// 起因（2026-12-02）：dist_worker_watch_test.dart 里 Linux / macOS 内存采样器的用例写着
// `skip: <isWindows> ? '…' : null`（只在非 Windows 跑），但派发层见到文件里任何一处平台检查
// 就把整文件钉到那个平台，于是文件只在 Windows 上跑、这些用例恰好全部跳过，macOS 的采样器实现
// 在任何地方都没跑过。现在 tool/test_flow/dist_plan.dart 的 scanSuiteRequirement 按用例读
// `testOn:` / `skip:`（distTestGates，对每个宿主平台求值），把文件排到每个用例能跑的
// Windows / macOS 上。本守卫管两件事：
// - 每个 `skip:` / `testOn:` 参数（distTestGates 逐个返回，不论值里有没有平台检查）派发层都
//   读得到底：值里的名字按它在本文件唯一的初始化式读（可传递）；`testOn:` 读到底是一个字符串
//   字面量，`skip:` 只由平台检查、字面量、`! && || ?? ?: ()` 与其它任意子表达式组成。引用带
//   平台检查的函数 / getter、或有多处赋值的名字，读不到底（admits 为 null），一律红；
// - 独立复核（不靠派发层的分词）：参数里引用了带平台检查的声明的，一律红——本文件里的函数 /
//   方法 / getter / 字段（2026-12-02 #4821 复审：函数包装、变量套变量、`c.w` 取字段都能绕过
//   前两条），以及 lib/ 与 test/ 下非测试文件里的同类声明（跨文件：`skip:` 用 helpers 里的
//   平台判断时派发层只当它与平台无关）。唯一放行的是本文件里只声明一次的顶层 / 局部变量
//   （派发层按初始化式读到底）。平台检查包括 `Platform.isX` 与 `Platform.operatingSystem`；
// - 每个按用例限定的测试，它能跑的 Windows / macOS 都在文件的排布里。
// 判据与派发层是同一份代码（distTestGates / scanSuiteRequirement），这里不另写求值。
//
// 扫描面：fushi/lib 与 fushi/test 整棵树（找顶层平台谓词）。
// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart';
import '../helpers/ast_receiver.dart' show isBareCall;
import '../helpers/dart_decl_ast.dart' show nodesOf;
import '../helpers/source_corpus.dart';

/// test/ 下全部 *_test.dart（相对 fushi/，正斜杠）。
List<String> _testFiles() => <String>[
  for (final FileSystemEntity e in Directory(
    'test',
  ).listSync(recursive: true, followLinks: false))
    if (e is File && e.path.endsWith('_test.dart'))
      e.path.replaceAll(r'\', '/'),
]..sort();

/// [i] 是 `x.name` / `x?.name` / `x.name()` / `x..name()` 里的 name（成员名），不是直接按名字引用。
/// 调用的接收者经 helpers/ast_receiver.dart 判（级联段的 .target 是 null）。
bool _isMember(SimpleIdentifier i) {
  final AstNode? parent = i.parent;
  return parent is PrefixedIdentifier && identical(parent.identifier, i) ||
      parent is PropertyAccess && identical(parent.propertyName, i) ||
      parent is MethodInvocation &&
          identical(parent.methodName, i) &&
          !isBareCall(parent) ||
      parent is Label;
}

/// [node] 子树里的平台检查（语法树，注释、字符串不算）：`Platform.isX` /
/// `Platform.operatingSystem`，按名字直接引用了 [names] 之一，或以成员名（`c.w`）引用了
/// [members] 之一。
bool _hasPlatformCheck(
  AstNode node,
  Set<String> names, [
  Set<String> members = const <String>{},
]) =>
    nodesOf<PrefixedIdentifier>(node).any(
      (PrefixedIdentifier p) =>
          p.prefix.name == 'Platform' &&
          (p.identifier.name.startsWith('is') ||
              p.identifier.name == 'operatingSystem'),
    ) ||
    nodesOf<SimpleIdentifier>(node).any(
      (SimpleIdentifier i) =>
          _isMember(i) ? members.contains(i.name) : names.contains(i.name),
    );

/// 一处声明：名字、函数体 / 初始化式，以及它是不是顶层 / 局部变量（派发层能内联读的那种）。
typedef _Decl = ({String name, AstNode? body, bool variable});

List<_Decl> _declarations(CompilationUnit unit) => <_Decl>[
  for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(unit))
    (name: f.name.lexeme, body: f.functionExpression.body, variable: false),
  for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit))
    (name: m.name.lexeme, body: m.body, variable: false),
  for (final VariableDeclaration v in nodesOf<VariableDeclaration>(unit))
    (
      name: v.name.lexeme,
      body: v.initializer,
      variable: v.parent?.parent is! FieldDeclaration,
    ),
];

/// [decls] 里值依赖宿主平台的声明名：函数体 / 初始化式里有平台检查，或引用了已依赖平台的
/// 名字（不动点）。[outer] 是别处已知依赖平台、按名字直接引用才算的名字；[ownMembers] 为
/// true 时以成员名引用本组声明（`c.w`）也算（同一文件里；跨文件的成员名撞名太多，不算）。
Set<String> _platformNames(
  List<_Decl> decls,
  Set<String> outer, {
  bool ownMembers = true,
}) {
  final Set<String> out = <String>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final _Decl d in decls) {
      final AstNode? body = d.body;
      if (out.contains(d.name) || body == null) continue;
      final Set<String> known = <String>{...outer, ...out}..remove(d.name);
      if (_hasPlatformCheck(
        body,
        known,
        ownMembers ? (<String>{...out}..remove(d.name)) : const <String>{},
      )) {
        out.add(d.name);
        grew = true;
      }
    }
  }
  return out;
}

CompilationUnit _parse(String source) =>
    parseString(content: source, throwIfDiagnostics: false).unit;

/// lib/ 与 test/ 下非测试文件里依赖宿主平台的顶层声明名（函数 / getter / 变量；测试文件按
/// 名字引用它们时派发层看不到定义，只当与平台无关）。
/// - [any]：任何类型。门里直接引用就红——返回跳过原因的 helper（`skip: skipOffWindows()`，
///   String?）和平台谓词一样决定用例在哪跑（2026-12-03 #4821 复审 nit）。
/// - [predicates]：其中类型是 bool 的。只有这些经本文件的变量派生后仍算平台门：返回路径 /
///   对象、平台检查只用来拼可执行名的解析函数（`resolveNodeExecutable` 之类）存进变量再
///   判空，是否为空看本机装没装工具，不是平台门；靠平台决定是否为空的（随包 FFmpeg 只有
///   Windows / macOS 有），用例上另写 `testOn:`。
typedef _Shared = ({Set<String> any, Set<String> predicates});

_Shared _sharedPlatformNames() {
  final List<_Decl> decls = <_Decl>[];
  final Set<String> boolTyped = <String>{};
  void collect(String src) {
    if (!src.contains('Platform.')) return;
    final CompilationUnit unit = _parse(src);
    decls.addAll(_topLevel(unit));
    boolTyped.addAll(_boolTypedTopLevel(unit));
  }

  for (final SourceFile e in dartSourcesUnder('lib')) {
    if (e.path.endsWith('_test.dart')) continue;
    collect(e.text);
  }
  // `test/` 不在源码语料范围，照旧自己列。
  for (final FileSystemEntity e in Directory(
    'test',
  ).listSync(recursive: true, followLinks: false)) {
    if (e is! File ||
        !e.path.endsWith('.dart') ||
        e.path.endsWith('_test.dart')) {
      continue;
    }
    collect(e.readAsStringSync());
  }
  final Set<String> any = _platformNames(
    decls,
    const <String>{},
    ownMembers: false,
  );
  return (any: any, predicates: any.intersection(boolTyped));
}

/// [unit] 的顶层函数 / getter / 变量（别的文件按名字直接引用得到的那些）。
List<_Decl> _topLevel(CompilationUnit unit) => <_Decl>[
  for (final CompilationUnitMember m in unit.declarations)
    if (m is FunctionDeclaration)
      (name: m.name.lexeme, body: m.functionExpression.body, variable: false)
    else if (m is TopLevelVariableDeclaration)
      for (final VariableDeclaration v in m.variables.variables)
        (name: v.name.lexeme, body: v.initializer, variable: true),
];

/// [unit] 里类型是 bool 的顶层函数 / getter / 变量名（变量没写类型的也算：
/// `final x = Platform.isWindows;`）。
Set<String> _boolTypedTopLevel(CompilationUnit unit) => <String>{
  for (final CompilationUnitMember m in unit.declarations)
    if (m is FunctionDeclaration && _isBool(m.returnType))
      m.name.lexeme
    else if (m is TopLevelVariableDeclaration &&
        (m.variables.type == null || _isBool(m.variables.type)))
      for (final VariableDeclaration v in m.variables.variables) v.name.lexeme,
};

bool _isBool(TypeAnnotation? t) =>
    t != null && (t.toSource() == 'bool' || t.toSource() == 'bool?');

/// [source] 的门里不许引用的名字。按名字直接引用（[bare]）：本文件依赖平台的函数 / 方法 /
/// getter / 字段 / 多次声明的变量，经 [shared] 的 bool 平台谓词（本文件没有声明的）才依赖
/// 平台的本文件声明，以及 [shared] 里本文件没有声明的任何名字本身；本文件只声明一次、靠本文件内的平台检查依赖平台的顶层 / 局部变量
/// 放行（派发层读得到底）。以成员名引用（[member]，`c.w`）：本文件任何依赖平台的声明。
({Set<String> bare, Set<String> member}) _forbiddenNames(
  String source,
  _Shared shared,
) {
  final List<_Decl> decls = _declarations(_parse(source));
  final Map<String, List<_Decl>> byName = <String, List<_Decl>>{};
  for (final _Decl d in decls) {
    (byName[d.name] ??= <_Decl>[]).add(d);
  }
  final Set<String> foreign = shared.any.difference(byName.keys.toSet());
  final Set<String> foreignBool = shared.predicates.difference(
    byName.keys.toSet(),
  );
  final Set<String> local = _platformNames(decls, const <String>{});
  final Set<String> viaForeign = _platformNames(
    decls,
    foreignBool,
  ).difference(local);
  return (
    bare: <String>{
      for (final String n in local)
        if (!(byName[n]!.length == 1 && byName[n]!.single.variable)) n,
      ...viaForeign,
      ...foreign,
    },
    member: <String>{...local, ...viaForeign},
  );
}

/// [source] 里每个 `skip:` / `testOn:` 实参引用的、[_forbiddenNames] 不许的名字。
List<String> _forbiddenInGates(String source, _Shared shared) {
  final ({Set<String> bare, Set<String> member}) no = _forbiddenNames(
    source,
    shared,
  );
  return <String>[
    for (final NamedArgument a in nodesOf<NamedArgument>(_parse(source)))
      if (a.name.lexeme == 'skip' || a.name.lexeme == 'testOn')
        for (final SimpleIdentifier i in nodesOf<SimpleIdentifier>(
          a.argumentExpression,
        ))
          if (_isMember(i)
              ? no.member.contains(i.name)
              : no.bare.contains(i.name))
            '${i.name} (${a.argumentExpression.toSource()})',
  ];
}

void main() {
  final List<String> files = _testFiles();

  test('找得到测试文件', () => expect(files.length, greaterThan(100)));

  // 探针：第 2 条复核自己要认得出这些写法（2026-12-02 #4821 第二轮复审）。
  test('复核认得出字段、别的文件与 operatingSystem 写法的平台门', () {
    const String p = 'Platform.';
    const String decls =
        'class C { final bool w = ${p}isWindows; static bool s = w; }\n'
        'final C c = C();\n'
        "final bool once = ${p}operatingSystem == 'macos';\n"
        'final bool viaHelper = hostIsWindows;\n'
        'final String? why = skipOffWindows();\n'
        'bool get g => once;\n';
    // hostIsWindows：别的文件里的 bool 平台谓词；skipOffWindows：别的文件里返回跳过原因
    // （String?）的 helper。
    const _Shared shared = (
      any: <String>{'hostIsWindows', 'skipOffWindows'},
      predicates: <String>{'hostIsWindows'},
    );
    List<String> flagged(String gates) => <String>[
      for (final String f in _forbiddenInGates('$decls$gates', shared))
        f.split(' ').first,
    ];
    // 字段（实例 / 静态，经 `c.w` / `C.s`）、getter、经别的文件的 bool 谓词才依赖平台的变量、
    // 门里直接引用的别的文件里的名字（不论类型）：红。本文件只声明一次的变量、存进变量的
    // 非 bool helper 结果、字符串里的词、`Platform.` 的成员、别的对象上恰好同名的成员（含级联段
    // `o..skipOffWindows()`：它的 .target 是 null，接收者在级联上）：不红。
    expect(
      flagged(
        "void main() { test('a', () {}, skip: c.w ? 'no' : null);\n"
        "test('b', () {}, skip: C.s);\n"
        "test('c', () {}, skip: g);\n"
        "test('d', () {}, skip: viaHelper);\n"
        "test('e', () {}, skip: !hostIsWindows);\n"
        "test('f', () {}, skip: once ? 'w g' : null);\n"
        "test('g', () {}, skip: !${p}isWindows || x.hostIsWindows);\n"
        "test('h', () {}, skip: skipOffWindows());\n"
        "test('j', () {}, skip: (o..skipOffWindows()).r);\n"
        "test('i', () {}, skip: why); }\n",
      ),
      <String>['w', 's', 'g', 'viaHelper', 'hostIsWindows', 'skipOffWindows'],
    );
    // 本文件声明了同名的，就不算别的文件里那个。
    expect(
      _forbiddenInGates(
        'final bool hostIsWindows = false;\n'
        "void main() { test('a', () {}, skip: hostIsWindows); }\n",
        shared,
      ),
      isEmpty,
    );
  });

  test('每个用例的平台门派发层都读得懂', () {
    final List<String> bad = <String>[
      for (final String path in files)
        for (final DistTestGate g in distTestGates(
          File(path).readAsStringSync(),
        ))
          if (g.admits == null) '$path: ${g.text}',
    ];
    expect(
      bad,
      isEmpty,
      reason:
          '这些门派发层读不懂，只能按整文件钉平台：把条件直接写在 skip: / testOn: 上'
          '（testOn: 用一个字符串字面量）',
    );
  });

  test('平台条件不藏进函数 / getter / 字段 / 别的文件再交给 skip: / testOn:', () {
    final _Shared shared = _sharedPlatformNames();
    final List<String> bad = <String>[];
    for (final String path in files) {
      final String src = File(path).readAsStringSync();
      if (!src.contains('skip:') && !src.contains('testOn:')) continue;
      for (final String n in _forbiddenInGates(src, shared)) {
        bad.add('$path: $n');
      }
    }
    expect(bad.toSet().toList(), isEmpty);
  });

  // 2027-01-02：一处「按平台二选一」的目录名就把它钉在 Windows，macOS 上稳定的红
  // （BUG-7016）没有修好，只是不再出现。
  test('git_objects_test.dart 哪个平台都能领，macOS 上的红看得见', () {
    final SuiteRequirement r = scanSuiteRequirement(
      File('test/tools/git_objects_test.dart').readAsStringSync(),
    );
    expect(r.platforms, isEmpty);
  });

  test('按用例限定平台的测试，它能跑的 Windows / macOS 都在文件的排布里', () {
    final List<String> bad = <String>[];
    for (final String path in files) {
      final String src = File(path).readAsStringSync();
      final Set<DistPlatform> placed = scanSuiteRequirement(src).platforms;
      for (final DistTestGate g in distTestGates(src)) {
        final Set<DistPlatform>? runs = g.admits;
        if (runs == null || runs.length == DistPlatform.values.length) continue;
        final Set<DistPlatform> missing = runs
            .where(kDistPinnablePlatforms.contains)
            .toSet()
            .difference(placed);
        if (missing.isNotEmpty) {
          bad.add(
            '$path: ${g.text} runs on ${missing.map((p) => p.name)}, '
            'placed on ${placed.map((p) => p.name)}',
          );
        }
      }
    }
    expect(bad, isEmpty);
  });
}
