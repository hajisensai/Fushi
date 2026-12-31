// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// backend-capability-double-layer：TorrentBackend 只有一层，「这个后端能做什么 /
// 是不是本机内置引擎会话 / 测试连接为什么失败」一律由接口本身回答
// （capabilities、probeConnection 的结果），消费方不认具体实现类型。
//
// 认具体类型的写法一包装就失效：快照总线的写操作包装（trackMutations）只
// implements TorrentBackend，`backend is EmbeddedTorrentBackendProxy` 对它恒为
// false，详情页的网络诊断横幅曾因此在下载任务页整片消失。本守卫钉死：lib 里
// 不得对 TorrentBackend 的具体实现做 is / as / case / whereType 判断。

import 'package:analyzer/dart/ast/ast.dart'
    show
        AsExpression,
        AstNode,
        CaseClause,
        CastPattern,
        ClassDeclaration,
        CompilationUnit,
        CompilationUnitMember,
        ConstantPattern,
        DeclaredVariablePattern,
        GuardedPattern,
        IsExpression,
        MethodInvocation,
        NamedType,
        ObjectPattern,
        SimpleIdentifier,
        SwitchCase,
        SwitchExpressionCase,
        SwitchPatternCase,
        TypeAnnotation,
        WildcardPattern;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_corpus_ast.dart';

/// 语料路径（相对 `fushi/`）→ 仓库相对路径。
String _repoRel(String corpusPath) => corpusPath.startsWith('../')
    ? corpusPath.substring(3)
    : 'fushi/$corpusPath';

List<SourceFile> _libFiles() => <SourceFile>[
  for (final String corpusRoot in <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
  ])
    ...dartSourcesUnder(corpusRoot),
];

/// lib 里 TorrentBackend 的具体实现（直接 implements，以及继承它们的子类）。
Set<String> _implementations(List<SourceFile> files) {
  final Set<String> names = <String>{};
  for (final SourceFile f in files) {
    if (!f.masked.contains('TorrentBackend')) continue;
    for (final CompilationUnitMember m in f.unit.declarations) {
      if (m is! ClassDeclaration) continue;
      final bool direct =
          m.implementsClause?.interfaces.any(
            (NamedType t) => t.name.lexeme == 'TorrentBackend',
          ) ??
          false;
      if (direct) names.add(m.namePart.typeName.lexeme);
    }
  }
  bool grew = true;
  while (grew) {
    grew = false;
    for (final SourceFile f in files) {
      if (!mentionsAny(f.masked, names)) continue;
      for (final CompilationUnitMember m in f.unit.declarations) {
        if (m is! ClassDeclaration) continue;
        final String? superName = m.extendsClause?.superclass.name.lexeme;
        if (superName != null &&
            names.contains(superName) &&
            names.add(m.namePart.typeName.lexeme)) {
          grew = true;
        }
      }
    }
  }
  return names;
}

bool _inCasePattern(AstNode node) =>
    node.thisOrAncestorOfType<GuardedPattern>() != null ||
    node.thisOrAncestorOfType<CaseClause>() != null ||
    node.thisOrAncestorOfType<SwitchPatternCase>() != null ||
    node.thisOrAncestorOfType<SwitchCase>() != null ||
    node.thisOrAncestorOfType<SwitchExpressionCase>() != null;

List<String> _typeProbesIn(
  String rel,
  CompilationUnit unit,
  Set<String> impls,
) {
  final List<String> hits = <String>[];
  bool isImplType(TypeAnnotation? t) =>
      t is NamedType && impls.contains(t.name.lexeme);

  for (final AstNode node in nodesOf<AstNode>(unit)) {
    switch (node) {
      case IsExpression(:final TypeAnnotation type) when isImplType(type):
        hits.add('$rel: ${node.toSource()}');
      case AsExpression(:final TypeAnnotation type) when isImplType(type):
        hits.add('$rel: ${node.toSource()}');
      case MethodInvocation(:final SimpleIdentifier methodName)
          when methodName.name == 'whereType' &&
              (node.typeArguments?.arguments.any(isImplType) ?? false):
        hits.add('$rel: ${node.toSource()}');
      case ObjectPattern(:final NamedType type)
          when _inCasePattern(node) && impls.contains(type.name.lexeme):
        hits.add('$rel: ${node.toSource()}');
      case DeclaredVariablePattern(:final TypeAnnotation? type)
          when _inCasePattern(node) && isImplType(type):
        hits.add('$rel: ${node.toSource()}');
      case WildcardPattern(:final TypeAnnotation? type)
          when _inCasePattern(node) && isImplType(type):
        hits.add('$rel: ${node.toSource()}');
      case CastPattern(:final TypeAnnotation type)
          when _inCasePattern(node) && isImplType(type):
        hits.add('$rel: ${node.toSource()}');
      case ConstantPattern(expression: final SimpleIdentifier id)
          when _inCasePattern(node) && impls.contains(id.name):
        hits.add('$rel: ${node.toSource()}');
      default:
        break;
    }
  }
  return hits;
}

void main() {
  final List<SourceFile> files = _libFiles();
  final Set<String> impls = _implementations(files);

  test('扫描面与实现集合非空（防路径漂移 / AST 失效导致的假绿）', () {
    expect(files, isNotEmpty);
    expect(
      impls,
      containsAll(<String>[
        'QbTorrentBackend',
        'EmbeddedTorrentBackend',
        'EmbeddedTorrentBackendProxy',
        'RemoteFushiTorrentBackend',
      ]),
    );
  });

  test('lib 里不对 TorrentBackend 的具体实现做类型判断', () {
    final List<String> offenders = <String>[
      for (final SourceFile f in files)
        if (mentionsAny(f.masked, impls))
          ..._typeProbesIn(_repoRel(f.path), f.unit, impls),
    ];
    expect(
      offenders,
      isEmpty,
      reason:
          '能力问 backend.capabilities.has(...)；本机会话诊断问 '
          'TorrentEngineFeature.localSessionDiagnostics；测试连接的失败原因取 '
          'probeConnection() 的 TorrentProbeOutcome.failure。',
    );
  });
}
