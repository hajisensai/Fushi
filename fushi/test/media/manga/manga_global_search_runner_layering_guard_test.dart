import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart'
    show
        ClassDeclaration,
        CompilationUnit,
        CompilationUnitMember,
        Directive,
        FunctionDeclaration,
        ImportDirective;
import 'package:test/test.dart';

CompilationUnit _parseUnit(String path) => parseString(
  content: File(path).readAsStringSync().replaceAll('\r\n', '\n'),
  throwIfDiagnostics: false,
).unit;

List<String> _importUris(CompilationUnit unit) => <String>[
  for (final Directive d in unit.directives)
    if (d is ImportDirective)
      if (d.uri.stringValue case final String uri) uri,
];

bool _isWordChar(int u) =>
    (u >= 0x61 && u <= 0x7A) ||
    (u >= 0x41 && u <= 0x5A) ||
    (u >= 0x30 && u <= 0x39) ||
    u == 0x5F;

bool _hasPrefixBoundary(String uri, String prefix) =>
    uri.startsWith(prefix) &&
    (uri.length == prefix.length ||
        !_isWordChar(uri.codeUnitAt(prefix.length)));

bool _isUiImport(String uri) =>
    _hasPrefixBoundary(uri, 'package:material_ui') ||
    _hasPrefixBoundary(uri, 'package:cupertino_ui') ||
    _hasPrefixBoundary(uri, 'package:flutter/material') ||
    _hasPrefixBoundary(uri, 'package:flutter/cupertino') ||
    _hasPrefixBoundary(uri, 'package:flutter/widgets');

/// 全源搜索的聚合执行层（`online_sources_search_runner.dart`）不直接依赖 widget 文件。
///
/// 路线图 #3722 c09 遗留：runner 为认 Cloudflare 挑战与 `OnlineMangaUnavailable`，
/// 直接 import 了 widget 文件 `mihon_cloudflare_action.dart`（后者又经带登录页依赖的
/// `online_manga_runtime_adapter.dart`）。这两个类型挪进
/// `online_manga_unavailable.dart` 之后，钉住两件事：runner 的每个 `package:fushi`
/// 直接依赖自己都不 import UI 包；那份类型文件也不 import UI 包。
void main() {
  test('runner 的直接依赖都不带 UI import', () {
    const String runnerPath =
        'lib/src/media/online/online_sources_search_runner.dart';
    expect(File(runnerPath).existsSync(), isTrue, reason: '须在 fushi/ 下运行');
    final List<String> runnerImports = _importUris(_parseUnit(runnerPath));
    expect(runnerImports.any(_isUiImport), isFalse);
    const String fushiPrefix = 'package:fushi/';
    final List<String> deps = <String>[
      for (final String uri in runnerImports)
        if (uri.startsWith(fushiPrefix))
          'lib/${uri.substring(fushiPrefix.length)}',
    ];
    expect(deps, isNotEmpty);
    final List<String> offenders = <String>[
      for (final String dep in deps)
        if (_importUris(_parseUnit(dep)).any(_isUiImport)) dep,
    ];
    expect(offenders, isEmpty, reason: 'runner 直接 import 了 widget 文件');
  });

  test('online_manga_unavailable.dart 不带 UI import', () {
    final CompilationUnit unit = _parseUnit(
      'lib/src/media/manga/library/online_manga_unavailable.dart',
    );
    expect(
      unit.declarations.any(
        (CompilationUnitMember m) =>
            m is ClassDeclaration &&
            m.namePart.typeName.lexeme == 'OnlineMangaUnavailable',
      ),
      isTrue,
    );
    expect(
      unit.declarations.any(
        (CompilationUnitMember m) =>
            m is FunctionDeclaration &&
            m.name.lexeme == 'mihonCloudflareChallenge',
      ),
      isTrue,
    );
    expect(_importUris(unit).any(_isUiImport), isFalse);
  });
}
