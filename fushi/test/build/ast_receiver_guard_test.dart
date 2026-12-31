// 守卫：test/ 下基于 `package:analyzer` 语法树的守卫取接收者一律经
// `test/helpers/ast_receiver.dart`（或 `realTarget`），不直接读 `.target`。
//
// `MethodInvocation` / `PropertyAccess` / `IndexExpression` 的 `.target` 在级联段里是
// null（`backend..pauseTorrent(id)`），接收者在外层 `CascadeExpression.target` 上。拿
// `.target == null` 当「裸调用」、拿 `.target != null` 当「成员调用」的判据，碰到级联
// 就判反：PR #4783 复审实测 `backend..pauseTorrent(plan.id)` 让
// torrent_pause_wiring_guard 两层都绿着漏过。同一写法当时还在 motion_gate_scan
// （门控入口 / `fushiMotionEnabled` / `Duration(…)` 的裸调用判据、调用名）与
// raw_status_branch_scan 里，一并改走 [receiverOf] / [isBareCall]。
//
// 判据按语法树：被扫文件（[reachesAnalyzer]：按解析出的指令 URI 直接 import / export 了
// `package:analyzer/…`，或经本仓 helper——相对路径或本仓包的 `package:` URI——的 export
// 链拿到它；`part` 文件按所属库判）里一切 `x.target` / `x?.target`
// 属性读，以及对 `MethodInvocation` / `PropertyAccess` / `IndexExpression` 的对象模式
// 解构出 `target` 字段，都算。级联表达式自己的目标也经 [receiverOf] 取，所以不用按
// 接收者类型（未解析树里拿不到）区分。
//
// 构造名同理：`const Radius.circular(8)` 在未解析树里是 `importPrefix: Radius` +
// `type.name: circular`，直接读 `constructorName.type.name` / `constructorName.name` 就漏掉
// 带 `const` / `new` 的命名构造。一律经 `constructedNameOf` 取（[rawConstructedNameReads]）。
//
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/ast_receiver.dart';

/// 唯一允许读 `.target` 的文件：接收者 helper 本体。
const String _helperPath = 'test/helpers/ast_receiver.dart';

/// 被扫的树（相对 fushi/）：app 的测试与每个包的测试。
List<String> _scanRoots() => <String>[
  'test',
  for (final Directory pkg in Directory(
    '../packages',
  ).listSync().whereType<Directory>())
    if (Directory(p.join(pkg.path, 'test')).existsSync())
      p.join(pkg.path, 'test'),
];

/// 节点类型里 `.target` 在级联段为 null 的那几种。
const Set<String> _cascadableNodes = <String>{
  'MethodInvocation',
  'PropertyAccess',
  'IndexExpression',
};

/// [source] 里直接取 `.target` 的行号（空 = 通过）。
List<int> rawTargetReads(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _TargetReadScan scan = _TargetReadScan();
  unit.accept(scan);
  return <int>{
    for (final AstNode n in scan.hits)
      unit.lineInfo.getLocation(n.offset).lineNumber,
  }.toList()..sort();
}

final class _TargetReadScan extends RecursiveAstVisitor<void> {
  final List<AstNode> hits = <AstNode>[];

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.identifier.name == 'target') hits.add(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.name == 'target') hits.add(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitObjectPattern(ObjectPattern node) {
    if (_cascadableNodes.contains(node.type.name.lexeme)) {
      for (final PatternField f in node.fields) {
        if (f.effectiveName == 'target') hits.add(f);
      }
    }
    super.visitObjectPattern(node);
  }
}

/// [source] 里绕过 `constructedNameOf` 直接取构造名的行号（空 = 通过）：读
/// `x.constructorName.type.name` / `x.constructorName.name`，或在
/// `InstanceCreationExpression` 的对象模式里解构出 `constructorName`。取整段源码
/// （`.toSource()`）、偏移、类型实参不算。
List<int> rawConstructedNameReads(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _ConstructedNameReadScan scan = _ConstructedNameReadScan();
  unit.accept(scan);
  return <int>{
    for (final AstNode n in scan.hits)
      unit.lineInfo.getLocation(n.offset).lineNumber,
  }.toList()..sort();
}

final class _ConstructedNameReadScan extends RecursiveAstVisitor<void> {
  final List<AstNode> hits = <AstNode>[];

  static final RegExp _read = RegExp(
    r'\bconstructorName[!?]*\.(?:type[!?]*\.name|name)$',
  );

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (_read.hasMatch(node.toSource())) hits.add(node);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (_read.hasMatch(node.toSource())) hits.add(node);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitObjectPattern(ObjectPattern node) {
    if (node.type.name.lexeme == 'InstanceCreationExpression') {
      for (final PatternField f in node.fields) {
        if (f.effectiveName == 'constructorName') hits.add(f);
      }
    }
    super.visitObjectPattern(node);
  }
}

/// [file] 拿得到 analyzer 的 AST 类型：按解析出的指令 URI 判（引号写法无关），直接
/// import / export 了任一 `package:analyzer/…`，或 import 的本仓文件（相对路径，或
/// `package:` URI 指向本仓的包——按 [packageRoots] 解析到它的 lib 目录）沿 export 链转出
/// 了它（helper re-export）。`part` 文件没有自己的 import，按它 `part of` 的所属库判。
///
/// [packageRoots]：本仓包名 → lib 目录；缺省取 app 与 `packages/*` 的 pubspec。
bool reachesAnalyzer(File file, {Map<String, String>? packageRoots}) =>
    _AnalyzerReach(packageRoots ?? _localPackageRoots()).reaches(file);

/// 本仓包名 → lib 目录（相对 fushi/）：app 自己与 `packages/*`，包名取 pubspec 的 `name:`。
Map<String, String> _localPackageRoots() => _cachedPackageRoots ??= () {
  final Map<String, String> roots = <String, String>{};
  void add(Directory pkg) {
    final File pubspec = File(p.join(pkg.path, 'pubspec.yaml'));
    if (!pubspec.existsSync()) return;
    final RegExpMatch? m = RegExp(
      r'^name:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync());
    if (m != null) roots[m.group(1)!] = p.normalize(p.join(pkg.path, 'lib'));
  }

  add(Directory('.'));
  for (final Directory pkg in Directory(
    '../packages',
  ).listSync().whereType<Directory>()) {
    add(pkg);
  }
  return roots;
}();

Map<String, String>? _cachedPackageRoots;

/// 一次判定用的解析器：按规范路径缓存「沿 export 链转出 analyzer」的结论（helper 只解析
/// 一次），缓存按 [packageRoots] 分开。
final class _AnalyzerReach {
  _AnalyzerReach(this.packageRoots);

  final Map<String, String> packageRoots;

  static final Map<Map<String, String>, Map<String, bool>> _caches =
      Map<Map<String, String>, Map<String, bool>>.identity();

  Map<String, bool> get _exportsAnalyzer =>
      _caches.putIfAbsent(packageRoots, () => <String, bool>{});

  bool reaches(File file) => _reaches(file, <String>{}, false);

  bool _reaches(File file, Set<String> seen, bool viaExportOnly) {
    final String key = p.canonicalize(file.path);
    if (viaExportOnly) {
      final bool? cached = _exportsAnalyzer[key];
      if (cached != null) return cached;
    }
    if (!seen.add(key) || !file.existsSync()) return false;
    final bool result = _scanDirectives(file, seen, viaExportOnly);
    if (viaExportOnly) _exportsAnalyzer[key] = result;
    return result;
  }

  /// 指令 [uri] 指向的本仓文件；外部包 / dart: 库是 null。
  File? _resolve(File from, String uri) {
    if (uri.startsWith('package:')) {
      final String rest = uri.substring('package:'.length);
      final int slash = rest.indexOf('/');
      if (slash < 0) return null;
      final String? lib = packageRoots[rest.substring(0, slash)];
      return lib == null ? null : File(p.join(lib, rest.substring(slash + 1)));
    }
    if (uri.contains(':')) return null;
    return File(p.join(p.dirname(from.path), uri));
  }

  bool _scanDirectives(File file, Set<String> seen, bool viaExportOnly) {
    final CompilationUnit unit = parseString(
      content: file.readAsStringSync(),
      throwIfDiagnostics: false,
    ).unit;
    for (final Directive d in unit.directives) {
      // part 文件共用所属库的 import：按所属库判（`part of 'lib.dart'` 直接解析；
      // 老式 `part of name;` 在同目录里找 `part` 指向本文件的库）。
      if (d is PartOfDirective && !viaExportOnly) {
        final File? owner = _partOwner(file, d);
        if (owner != null && _reaches(owner, seen, false)) return true;
        continue;
      }
      if (d is! NamespaceDirective) continue;
      // 经别的文件拿到 AST 类型只能靠它 export；它自己 import 的不会传过来。
      if (viaExportOnly && d is! ExportDirective) continue;
      final String? uri = d.uri.stringValue;
      if (uri == null) continue;
      if (uri.startsWith('package:analyzer/')) return true;
      final File? target = _resolve(file, uri);
      if (target != null && _reaches(target, seen, true)) return true;
    }
    return false;
  }

  File? _partOwner(File part, PartOfDirective d) {
    final String? uri = d.uri?.stringValue;
    if (uri != null) return _resolve(part, uri);
    final String self = p.canonicalize(part.path);
    for (final File f
        in Directory(p.dirname(part.path)).listSync().whereType<File>().where(
          (File f) => f.path.endsWith('.dart'),
        )) {
      final CompilationUnit unit = parseString(
        content: f.readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      for (final Directive x in unit.directives) {
        final String? partUri = x is PartDirective ? x.uri.stringValue : null;
        if (partUri != null &&
            p.canonicalize(p.join(p.dirname(f.path), partUri)) == self) {
          return f;
        }
      }
    }
    return null;
  }
}

void main() {
  test('constructedNameOf 分得清 const 命名构造与 import 前缀（未解析树）', () {
    ({String type, String? constructor}) of(String code) {
      final CompilationUnit unit = parseString(
        content: 'final x = $code;',
        throwIfDiagnostics: false,
      ).unit;
      final TopLevelVariableDeclaration d =
          unit.declarations.single as TopLevelVariableDeclaration;
      return constructedNameOf(
        d.variables.variables.single.initializer! as InstanceCreationExpression,
      );
    }

    expect(of('const Card()'), (type: 'Card', constructor: null));
    expect(of('const Radius.circular(8)'), (
      type: 'Radius',
      constructor: 'circular',
    ));
    expect(of('const _Slot.empty()'), (type: '_Slot', constructor: 'empty'));
    expect(of('const m.Card()'), (type: 'Card', constructor: null));
    expect(of('new m.Card.filled()'), (type: 'Card', constructor: 'filled'));
  });

  test('判定函数认得绕过 constructedNameOf 的几种读法（变异自测）', () {
    for (final String body in <String>[
      'e.constructorName.type.name.lexeme',
      'e.constructorName.name?.name',
      'e.constructorName.name == null',
      'switch (e) { InstanceCreationExpression(:final constructorName) => 1, _ => 0 }',
    ]) {
      expect(
        rawConstructedNameReads('final Object? x = $body;'),
        isNotEmpty,
        reason: body,
      );
    }
    for (final String body in <String>[
      'constructedNameOf(e).type',
      'e.constructorName.toSource()',
      'e.constructorName.type.typeArguments',
    ]) {
      expect(
        rawConstructedNameReads('final Object? x = $body;'),
        isEmpty,
        reason: body,
      );
    }
  });

  test('判定函数认得 .target 的几种读法（变异自测）', () {
    expect(
      rawTargetReads('bool f(MethodInvocation n) => n.target == null;'),
      <int>[1],
    );
    expect(rawTargetReads('Object? f(PropertyAccess? n) => n?.target;'), <int>[
      1,
    ]);
    expect(
      rawTargetReads('Object? f(Object n) => (n as IndexExpression).target;'),
      <int>[1],
    );
    expect(
      rawTargetReads('''
Object? f(Object n) => switch (n) {
  MethodInvocation(:final Expression? target) => target,
  PropertyAccess(target: final Expression? t) => t,
  _ => null,
};
'''),
      <int>[2, 3],
    );
    // 正当写法：realTarget、helper、级联表达式的模式解构不算。
    expect(
      rawTargetReads('''
bool a(MethodInvocation n) => n.realTarget == null;
bool b(MethodInvocation n) => isBareCall(n) && receiverOf(n) != null;
Object c(Object n) => switch (n) {
  CascadeExpression(:final Expression target) => target,
  _ => n,
};
'''),
      isEmpty,
    );
  });

  test('扫描范围按解析出的 import 认 analyzer（双引号、别的子库、helper 转出都算；变异自测）', () {
    final Directory tmp = Directory.systemTemp.createTempSync('ast_recv_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File write(String name, String body) =>
        File(p.join(tmp.path, name))..writeAsStringSync(body);
    final File doubleQuoted = write(
      'double_quoted.dart',
      'import "package:analyzer/dart/ast/ast.dart";\n',
    );
    final File otherLibrary = write(
      'other_library.dart',
      "import 'package:analyzer/dart/ast/visitor.dart';\n",
    );
    write('reexport.dart', "export 'package:analyzer/dart/ast/ast.dart';\n");
    write('chain.dart', "export 'reexport.dart';\n");
    final File viaHelper = write('via_helper.dart', "import 'chain.dart';\n");
    // helper 自己 import（不 export）analyzer：import 它的文件拿不到 AST 类型。
    write('private_use.dart', "import 'package:analyzer/dart/ast/ast.dart';\n");
    final File viaPrivate = write(
      'via_private.dart',
      "import 'private_use.dart';\n",
    );
    final File unrelated = write(
      'unrelated.dart',
      "import 'package:flutter_test/flutter_test.dart';\n",
    );
    expect(reachesAnalyzer(doubleQuoted), isTrue);
    expect(reachesAnalyzer(otherLibrary), isTrue);
    expect(reachesAnalyzer(viaHelper), isTrue);
    expect(reachesAnalyzer(viaPrivate), isFalse);
    expect(reachesAnalyzer(unrelated), isFalse);
    // PR #4786 二轮复审：part 文件按所属库判（新旧两种 part of 写法）；`package:` URI
    // 指向本仓包时解析到它的 lib，沿同一条 export 链判。
    write(
      'owner.dart',
      "import 'package:analyzer/dart/ast/ast.dart';\npart 'owned.dart';\n",
    );
    final File owned = write('owned.dart', "part of 'owner.dart';\n");
    write(
      'legacy_owner.dart',
      "library legacy;\nimport 'chain.dart';\npart 'legacy_owned.dart';\n",
    );
    final File legacyOwned = write('legacy_owned.dart', 'part of legacy;\n');
    write('plain_owner.dart', "part 'plain_owned.dart';\n");
    final File plainOwned = write(
      'plain_owned.dart',
      "part of 'plain_owner.dart';\n",
    );
    final Directory pkgLib = Directory(p.join(tmp.path, 'pkg', 'lib'))
      ..createSync(recursive: true);
    File(
      p.join(pkgLib.path, 'helpers.dart'),
    ).writeAsStringSync("export 'src/ast.dart';\n");
    Directory(p.join(pkgLib.path, 'src')).createSync();
    File(
      p.join(pkgLib.path, 'src', 'ast.dart'),
    ).writeAsStringSync("export 'package:analyzer/dart/ast/ast.dart';\n");
    File(
      p.join(pkgLib.path, 'quiet.dart'),
    ).writeAsStringSync("import 'package:analyzer/dart/ast/ast.dart';\n");
    final Map<String, String> roots = <String, String>{
      'fake_helpers': pkgLib.path,
    };
    final File viaPackage = write(
      'via_package.dart',
      "import 'package:fake_helpers/helpers.dart';\n",
    );
    final File viaQuietPackage = write(
      'via_quiet_package.dart',
      "import 'package:fake_helpers/quiet.dart';\n",
    );
    expect(reachesAnalyzer(owned), isTrue);
    expect(reachesAnalyzer(legacyOwned), isTrue);
    expect(reachesAnalyzer(plainOwned), isFalse);
    expect(reachesAnalyzer(viaPackage, packageRoots: roots), isTrue);
    expect(reachesAnalyzer(viaQuietPackage, packageRoots: roots), isFalse);
    // 缺省包表认得本仓的包（app 与 packages/*）。
    expect(_localPackageRoots(), containsPair('fushi', 'lib'));
    expect(_localPackageRoots().keys, contains('fushi_engine'));
  });

  test('test/ 下的 AST 守卫不直接读 .target（经 receiverOf / isBareCall）', () {
    final Map<String, List<int>> offenders = <String, List<int>>{};
    final Map<String, List<int>> nameOffenders = <String, List<int>>{};
    int scanned = 0;
    for (final String root in _scanRoots()) {
      for (final File f
          in Directory(root)
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        final String rel = p.relative(f.path).replaceAll('\\', '/');
        if (rel == _helperPath) continue;
        if (!reachesAnalyzer(f)) continue;
        scanned++;
        final List<int> lines = rawTargetReads(f.readAsStringSync());
        if (lines.isNotEmpty) offenders[rel] = lines;
        final List<int> names = rawConstructedNameReads(f.readAsStringSync());
        if (names.isNotEmpty) nameOffenders[rel] = names;
      }
    }
    // 对照：确实扫到了那几份 AST 守卫（判据没被改成什么都不扫）。
    expect(scanned, greaterThanOrEqualTo(4), reason: '没扫到 AST 守卫');
    expect(
      offenders,
      isEmpty,
      reason:
          '级联段的 .target 是 null：取接收者用 test/helpers/ast_receiver.dart 的 '
          'receiverOf / isBareCall（包内测试用 realTarget）',
    );
    expect(
      nameOffenders,
      isEmpty,
      reason:
          '未解析树里 `const A.b()` 的类名在 importPrefix 上：取构造名用 '
          'test/helpers/ast_receiver.dart 的 constructedNameOf',
    );
    // helper 本体确实还在用 .target（对照：判据认得它）。
    expect(rawTargetReads(File(_helperPath).readAsStringSync()), isNotEmpty);
  });
}
