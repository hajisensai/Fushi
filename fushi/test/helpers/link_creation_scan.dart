/// 建目录链接（Windows 上即 junction / 符号链接）的写法识别，供
/// windows_junction_sites_guard_test.dart 与它的自检用（BUG-5805）。
///
/// - Dart：按**静态类型**认——`create` / `createSync` 的接收者（含变量、字段、
///   级联、`Link.fromUri(...)`、tear-off）的静态类型是 dart:io 的 `Link`（或其子类型）。
///   要带类型解析（`AnalysisContextCollection`），所以只解析同时出现 `Link` 与
///   `create` 字样的文件。另外按下面的脚本规则扫 Dart 的代码 token（不含注释），
///   认出经子进程建链接的写法（`Process.run('cmd', ['/c', 'mklink', '/J', ...])`）。
///   已知边界：一个文件里不出现 `Link` 字样、却拿到别处 API
///   返回的 Link 再 create（`other.makeLink().createSync(t)`）不算。
/// - 脚本 / 原生源码：先把相邻 / 用 `+` 拼起来的字符串字面量并成一个
///   （`'mk' 'link'`、`"mk" + "link"`），再认：`mklink`；PowerShell
///   `New-Item -ItemType|-Type [:]['"]Junction|SymbolicLink`；.NET / Java / Win32
///   `CreateSymbolicLink*`；Node `fs.symlink` / `fs.promises.symlink` /
///   `symlinkSync`；Python `os.symlink` / `Path.symlink_to`；Rust
///   `std::os::{unix,windows}::fs::symlink*`、`junction::create`；CMake
///   `file(CREATE_LINK ...)`、`cmake -E create_symlink`。`ln -s` 不算：Git Bash
///   在 Windows 上默认按复制处理，不会产生 junction。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import 'sdk_dart_executable.dart';

final RegExp _scriptLinkCreation = RegExp(
  r'mklink'
  r'''|-(item)?type\s*[:\s]\s*['"]?(junction|symboliclink)\b'''
  r'|createsymboliclink'
  r'|\bsymlink(sync|_to|_dir|_file)?\s*\('
  r'|\bjunction::create\b'
  r'|\bfile\s*\(\s*create_link\b'
  r'|-e\s+create_symlink\b',
  caseSensitive: false,
);

/// [text] with string literals that are joined by adjacency or `+` merged
/// into one (`'mk' 'link'` -> `'mklink'`).
String joinStringLiterals(String text) =>
    text.replaceAll(RegExp(r'''(['"])\s*(\+\s*)?\1'''), '');

/// Whether script / native source [text] makes a directory link.
bool scriptCreatesLink(String text) =>
    _scriptLinkCreation.hasMatch(joinStringLiterals(text));

/// Whether Dart source [text] makes a directory link by a subprocess
/// (`Process.run('cmd', ['/c', 'mklink', '/J', ...])`, a PowerShell
/// `New-Item -ItemType Junction` string, ...): the script rules over the code
/// tokens, comments left out.
bool dartCodeCreatesLinkViaProcess(String text) {
  if (!scriptCreatesLink(text)) return false;
  final StringBuffer code = StringBuffer();
  Token t = parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit.beginToken;
  while (!t.isEof) {
    code
      ..write(t.lexeme)
      ..write(' ');
    t = t.next!;
  }
  return scriptCreatesLink(code.toString());
}

/// Of the Dart files [paths] (absolute), those that create a link: a
/// dart:io `Link` by static type, or a subprocess per
/// [dartCodeCreatesLinkViaProcess].
Future<Set<String>> dartFilesCreatingLinks(Iterable<String> paths) async {
  final Set<String> out = <String>{};
  final List<String> candidates = <String>[];
  for (final String path in paths) {
    final String text = File(path).readAsStringSync();
    final String abs = p.normalize(File(path).absolute.path);
    if (dartCodeCreatesLinkViaProcess(text)) {
      out.add(abs);
    } else if (_mayCreateLink(text)) {
      candidates.add(abs);
    }
  }
  if (candidates.isEmpty) return out;
  final AnalysisContextCollection collection = AnalysisContextCollection(
    includedPaths: candidates,
    // Under flutter_tester the analyzer would infer the SDK from the running
    // executable (engine artifacts), which is not a Dart SDK.
    sdkPath: File(sdkDartExecutable()).parent.parent.path,
  );
  for (final String path in candidates) {
    final SomeResolvedUnitResult r = await collection
        .contextFor(path)
        .currentSession
        .getResolvedUnit(path);
    if (r is! ResolvedUnitResult) {
      throw StateError('could not resolve $path: $r');
    }
    final _LinkCreationFinder finder = _LinkCreationFinder();
    r.unit.accept(finder);
    if (finder.found) out.add(path);
  }
  return out;
}

bool _mayCreateLink(String text) =>
    RegExp(r'\bLink\b').hasMatch(text) &&
    RegExp(r'\bcreate(Sync)?\b').hasMatch(text) &&
    _namesCreate(text);

/// [text] 的词法记号里有名为 `create` / `createSync` 的标识符（注释与串内容不是记号，串插值里的
/// 名字是）。[_LinkCreationFinder] 认的三种节点（方法调用、前缀标识符、属性访问）的成员名都是
/// 这样一个记号，所以这是它命中的必要条件：原文里只在注释或串里出现（内嵌 JS 的
/// `Object.create(`）的文件不必解析——解析 app 库的一个 part 文件要把整个 app 的元素模型建
/// 出来，要几十秒。
bool _namesCreate(String text) {
  for (
    Token t = parseString(
      content: text,
      throwIfDiagnostics: false,
    ).unit.beginToken;
    !t.isEof;
    t = t.next!
  ) {
    if (_createNames.contains(t.lexeme)) return true;
  }
  return false;
}

const Set<String> _createNames = <String>{'create', 'createSync'};

bool _isIoLink(DartType? t) {
  if (t is! InterfaceType) return false;
  return <InterfaceType>[t, ...t.element.allSupertypes].any(
    (InterfaceType s) =>
        s.element.name == 'Link' &&
        s.element.library.uri.toString() == 'dart:io',
  );
}

class _LinkCreationFinder extends RecursiveAstVisitor<void> {
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_createNames.contains(node.methodName.name) &&
        _isIoLink(node.realTarget?.staticType)) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (_createNames.contains(node.identifier.name) &&
        _isIoLink(node.prefix.staticType)) {
      found = true;
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (_createNames.contains(node.propertyName.name) &&
        _isIoLink(node.realTarget.staticType)) {
      found = true;
    }
    super.visitPropertyAccess(node);
  }
}
