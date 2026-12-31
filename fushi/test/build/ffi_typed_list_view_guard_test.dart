// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: packages/*/*
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/tool/**
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        Annotation,
        Argument,
        Expression,
        ExpressionFunctionBody,
        FormalParameter,
        FunctionDeclaration,
        MethodDeclaration,
        MethodInvocation,
        NamedArgument,
        NamedType,
        SimpleIdentifier,
        SimpleStringLiteral,
        TypeAnnotation;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// `Pointer.asTypedList` 只能经 `package:fushi_ffi_view` 的 `asTypedListOutOfLine` 调。
///
/// Dart VM（JIT）会把只在本函数里按下标读写的 asTypedList 视图做分配下沉；函数在视图
/// 存活期间去优化时，物化出来的外部 typed data 数据指针是 Smi 标记过的地址（真地址 × 2），
/// 下一次读写 SIGSEGV。`--experimental-faster-testing` 下所有 suite 共用一个 isolate
/// group 的 JIT 状态，fushi_compute 的 `Utf16BatchBuffer.fill` 就这样把 flutter_tester
/// 打成 exit 245（PR #2422 撤回 faster-testing 的原因）。复现与清理条件见
/// `packages/fushi_ffi_view/lib/fushi_ffi_view.dart` 与它的 canary 测试。
///
/// 本守卫扫本仓自有 Dart 源码（app 的 lib / test / integration_test / tool，自有包的
/// lib / test / bin / tool）。vendored / fork 包与 `ci/patches/` 下的上游补丁不在范围内。
void main() {
  // 拆开写，免得本文件自己命中。
  const String raw =
      '.asTyped'
      'List(';
  const Set<String> notOwned = <String>{
    'flutter_inappwebview_linux',
    'flutter_inappwebview_windows',
    'gamepads_android_stub',
    'gamepads_windows',
    // 唯一允许直接调用的地方。
    'fushi_ffi_view',
  };

  List<String> roots() {
    final List<String> out = <String>[
      for (final String d in <String>[
        'lib',
        'test',
        'integration_test',
        'tool',
      ])
        d,
    ];
    for (final FileSystemEntity pkg in Directory('../packages').listSync()) {
      if (pkg is! Directory) continue;
      final String name = pkg.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (notOwned.contains(name)) continue;
      for (final String d in <String>['lib', 'test', 'bin', 'tool']) {
        out.add('${pkg.path}/$d');
      }
    }
    return out.where((String d) => Directory(d).existsSync()).toList();
  }

  test('no raw Pointer.asTypedList outside package:fushi_ffi_view', () {
    int scanned = 0;
    final List<String> offenders = <String>[];
    // 生成文件也收：裸 asTypedList 的 JIT 去优化崩溃与代码是否手写无关，生成器输出里出现同样会崩。
    for (final SourceFile src in <SourceFile>[
      for (final String corpusRoot in roots())
        ...dartSourcesUnder(corpusRoot, generated: GeneratedSources.include),
    ]) {
      scanned++;
      final List<String> lines = const LineSplitter().convert(src.text);
      for (int i = 0; i < lines.length; i++) {
        if (lines[i].contains(raw)) {
          offenders.add('${src.path}:${i + 1}');
        }
      }
    }
    expectScanScale(
      scanned,
      what: 'own Dart sources (fushi/ + packages/)',
      atLeast: 6600,
      measured: 8261,
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'Use asTypedListOutOfLine from package:fushi_ffi_view instead of '
          'Pointer.asTypedList (JIT deopt mis-materializes sunk views; see '
          'packages/fushi_ffi_view/lib/fushi_ffi_view.dart).',
    );
  });

  test('every helper keeps its view creation out of line', () {
    final DartSource ast = DartSource.file(
      '../packages/fushi_ffi_view/lib/fushi_ffi_view.dart',
    );
    bool hasNeverInline(List<Annotation> metadata) =>
        metadata.any((Annotation a) {
          if (a.name.name != 'pragma') return false;
          final List<Argument>? args = a.arguments?.arguments;
          if (args == null || args.length != 1) return false;
          final Argument first = args.single;
          if (first is NamedArgument) return false;
          final Expression expr = first.argumentExpression;
          return expr is SimpleStringLiteral && expr.value == 'vm:never-inline';
        });

    bool isOutOfLineBody(MethodDeclaration m) {
      final List<FormalParameter> params =
          m.parameters?.parameters ?? const <FormalParameter>[];
      if (params.length != 1) return false;
      final FormalParameter param = params.single;
      if (param.isNamed || param.isOptional) return false;
      final TypeAnnotation? paramType = param.type;
      if (paramType is! NamedType ||
          paramType.name.lexeme != 'int' ||
          paramType.question != null ||
          param.name?.lexeme != 'length') {
        return false;
      }
      final Object body = m.body;
      if (body is! ExpressionFunctionBody) return false;
      final Expression expr = body.expression;
      if (expr is! MethodInvocation ||
          !isBareCall(expr) ||
          expr.methodName.name != 'asTypedList') {
        return false;
      }
      final List<Argument> args = expr.argumentList.arguments;
      if (args.length != 1 || args.single is NamedArgument) return false;
      final Expression arg = args.single.argumentExpression;
      return arg is SimpleIdentifier && arg.name == 'length';
    }

    int totalHelpers = 0;
    final Set<String> covered = <String>{};
    for (final MethodDeclaration m in nodesOf<MethodDeclaration>(ast.unit)) {
      if (m.name.lexeme != 'asTypedListOutOfLine') continue;
      totalHelpers++;
      final TypeAnnotation? ret = m.returnType;
      if (ret is NamedType &&
          ret.question == null &&
          ret.name.lexeme.endsWith('List') &&
          hasNeverInline(m.metadata) &&
          isOutOfLineBody(m)) {
        covered.add(ret.name.lexeme);
      }
    }
    for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(
      ast.unit,
    )) {
      if (f.name.lexeme == 'asTypedListOutOfLine') totalHelpers++;
    }
    // 每种 asTypedList 支持的元素类型都要有（缺一个，调用方只能回退到裸调用）。
    expect(covered, <String>{
      'Int8List',
      'Int16List',
      'Int32List',
      'Int64List',
      'Uint8List',
      'Uint16List',
      'Uint32List',
      'Uint64List',
      'Float32List',
      'Float64List',
    });
    expect(
      totalHelpers,
      covered.length,
      reason: 'every asTypedListOutOfLine must carry vm:never-inline',
    );
  });
}
