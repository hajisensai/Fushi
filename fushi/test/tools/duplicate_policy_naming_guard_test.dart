// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

/// 守卫：重复条目处置的命名统一（docs/agent/naming.md 命名术语表新增三行）。
///
/// ## 守什么
///
/// 1. **淘汰词不得复活**。`skipIfExists` / `onDuplicateTitle` / `DuplicateTitleCallback`
///    / `DuplicateTitleResolution` / `resolveBookTitleConflict` / `isVideoPathReferenced`
///    / `filterDroppedGameExes` 已全部换名，`lib/` 与 `test/` 里不得再出现（注释除外
///    ——讲历史的注释是有价值的，扫描跳过注释行）。
///
/// 2. **三态不得退回两参编码**。这是本次改名的实质：此前
///    `(bool skipIfExists, AskOnDuplicate? onDuplicateTitle)` 两个参数有四种组合、
///    只有三种合法，第四种的行为从没被写下来过。收敛成 sealed `DuplicatePolicy`
///    后非法组合不可表达。守卫钉住 sealed 声明与三个 factory 都在。
///
/// 3. **分派必须穷尽**。`resolveDuplicateTitle` 里的 switch 不许写 `default`——
///    将来加第四种策略要在这里编译报错，而不是悄悄落进某个兜底分支。
library;

import 'package:analyzer/dart/ast/ast.dart'
    show
        ClassDeclaration,
        ConstructorDeclaration,
        FormalParameter,
        FunctionBody,
        FunctionDeclaration,
        NamedType,
        SwitchDefault,
        SwitchExpression,
        SwitchExpressionCase,
        SwitchMember,
        SwitchPatternCase,
        SwitchStatement,
        TypeAnnotation,
        VariableDeclaration,
        WildcardPattern;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

const String kPolicyFile =
    '../packages/fushi_engine/lib/epub/book_title_conflict.dart';

/// 已淘汰的名字 → 换成什么。
const Map<String, String> kRetiredNames = <String, String>{
  'skipIfExists': 'DuplicatePolicy.skip()',
  'onDuplicateTitle': 'policy: DuplicatePolicy.ask(...)',
  'DuplicateTitleCallback': 'AskOnDuplicate',
  'DuplicateTitleResolution': 'DuplicateChoice',
  'resolveBookTitleConflict': 'resolveDuplicateTitle',
  'isVideoPathReferenced': 'isDuplicateVideoPath',
  'filterDroppedGameExes': 'filterOutDuplicateGameExes',
};

/// 本守卫自身的路径。它的 [kRetiredNames] 清单里当然写满了淘汰词——不排除自己就
/// 会永远红（自指）。
const String kSelfPath = 'test/tools/duplicate_policy_naming_guard_test.dart';

/// 扫 [roots] 下所有 .dart 的**非注释**行，返回 `文件:行号` 命中列表。
///
/// 讲「此前叫什么、为什么改」的注释是资产，不是债：注释统一由
/// `maskCommentsAndScriptLines` 换成等长空白——它是旧行式剥离（整行 `//`，含三引号
/// JS/CSS 语料里的）与 Dart 词法掩码的并集，顺带补上块注释与**行尾注释**两个洞
/// （`updateBinding(...); // 旧叫 onDuplicateTitle` 以前会被判成违规行）。
/// 掩码不改行数，`i + 1` 仍是原文真实行号。
/// [_codeHits] 的枚举面，单独抽出来只为了让「扫描规模哨兵」能断言**同一条**扫描路径。
/// 哨兵另写一份枚举只能证明「磁盘上有文件」，证明不了守卫真的读到了它们。
List<SourceFile> _scannedDartFiles(List<String> roots) => <SourceFile>[
  for (final SourceFile e in <SourceFile>[
    for (final String corpusRoot in roots) ...dartSourcesUnder(corpusRoot),
  ])
    if (!e.path.endsWith(kSelfPath)) e,
];

List<String> _codeHits(List<String> roots, String needle) {
  final List<String> hits = <String>[];
  for (final SourceFile e in _scannedDartFiles(roots)) {
    final String rel = e.path;
    // 掩码后的全文先整篇找一次：绝大多数文件根本不含这个词，不必逐行切。掩码在共享语料上
    // 按文件缓存（[SourceFile.maskedScriptLines]），七个淘汰词各一条测试只读、只掩一遍。
    final String code = e.maskedScriptLines;
    if (!code.contains(needle)) continue;
    final List<String> lines = code.split('\n');
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].contains(needle)) {
        hits.add('$rel:${i + 1}');
      }
    }
  }
  return hits;
}

void main() {
  // 被测真相源 kPolicyFile 已经在引擎里（book_title_conflict.dart），淘汰词的
  // 扫描面却还只有 fushi/lib + fushi/test —— 引擎里复活淘汰词不会红。
  const List<String> roots = <String>[
    'lib',
    'test',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
  ];

  test('扫描规模哨兵：淘汰词扫描确实扫到了 lib/ + test/', () {
    expectScanScale(
      _scannedDartFiles(roots).length,
      what: 'lib/ + test/ 下的 .dart（已排除本守卫自身）',
      atLeast: 3570,
      measured: 4463,
    );
  });

  group('淘汰词不得复活', () {
    kRetiredNames.forEach((String retired, String replacement) {
      test('$retired 已退休（应使用 $replacement）', () {
        expect(
          _codeHits(roots, retired),
          isEmpty,
          reason:
              '`$retired` 是淘汰词，新代码请用 `$replacement`'
              '（见 docs/agent/naming.md 命名术语表）。讲历史的注释不受限——把它写进注释即可。',
        );
      });
    });
  });

  group('三态不得退回两参编码', () {
    late final DartSource policySource = DartSource.file(kPolicyFile);

    test('DuplicatePolicy 是 sealed 的（非法组合不可表达）', () {
      final ClassDeclaration cls =
          policySource.typeDeclaration('DuplicatePolicy') as ClassDeclaration;
      expect(
        cls.sealedKeyword,
        isNotNull,
        reason: '必须 sealed：否则外部可以再造第四种状态，穷尽 switch 失效',
      );
    });

    test('三个策略 factory 都在', () {
      final ClassDeclaration cls =
          policySource.typeDeclaration('DuplicatePolicy') as ClassDeclaration;
      final Set<String> factories = <String>{
        for (final ConstructorDeclaration c in nodesOf<ConstructorDeclaration>(
          cls,
        ))
          if (c.factoryKeyword != null && c.name != null) c.name!.lexeme,
      };
      for (final String name in <String>['ask', 'skip', 'suffix']) {
        expect(
          factories,
          contains(name),
          reason: '缺少 factory DuplicatePolicy.$name(',
        );
      }
    });

    test('resolveDuplicateTitle 只收一个策略参数', () {
      final FunctionDeclaration fn =
          policySource.declaration('resolveDuplicateTitle')
              as FunctionDeclaration;
      final List<FormalParameter> params =
          fn.functionExpression.parameters?.parameters ??
          const <FormalParameter>[];
      expect(
        params.any((FormalParameter p) {
          final TypeAnnotation? t = p.type;
          return p.name?.lexeme == 'policy' &&
              t is NamedType &&
              t.name.lexeme == 'DuplicatePolicy';
        }),
        isTrue,
      );
      expect(
        <String?>[
          for (final FormalParameter p in nodesOf<FormalParameter>(
            policySource.unit,
          ))
            p.name?.lexeme,
          for (final VariableDeclaration v in nodesOf<VariableDeclaration>(
            policySource.unit,
          ))
            v.name.lexeme,
        ],
        isNot(contains('skipIfExists')),
        reason: '不得退回 (bool, callback?) 两参编码三态',
      );
    });
  });

  test('策略分派必须穷尽（switch 不许有 default）', () {
    // 经语法树找 switch：注释里的 `default:` / `case _:` 不是 AST 节点，不算数。
    final DartSource policySource = DartSource.file(kPolicyFile);
    final FunctionBody fnBody = policySource.body('resolveDuplicateTitle');
    final List<SwitchStatement> switches = <SwitchStatement>[
      for (final SwitchStatement s in nodesOf<SwitchStatement>(fnBody))
        if (sameCode(s.expression.toSource(), 'policy')) s,
    ];
    final List<SwitchExpression> switchExprs = <SwitchExpression>[
      for (final SwitchExpression s in nodesOf<SwitchExpression>(fnBody))
        if (sameCode(s.expression.toSource(), 'policy')) s,
    ];
    expect(
      switches.isNotEmpty || switchExprs.isNotEmpty,
      isTrue,
      reason: '分派应是对 policy 的 switch',
    );
    final List<String> fallbacks = <String>[
      for (final SwitchStatement s in switches)
        for (final SwitchMember m in s.members)
          if (m is SwitchDefault)
            'default:'
          else if (m is SwitchPatternCase &&
              m.guardedPattern.pattern is WildcardPattern)
            m.toSource().trim(),
      for (final SwitchExpression s in switchExprs)
        for (final SwitchExpressionCase c in s.cases)
          if (c.guardedPattern.pattern is WildcardPattern) c.toSource().trim(),
    ];
    expect(
      // Dart 3 里 `case _:` / `case _ when ...` 与 `default:` 等效，一样让穷尽性
      // 失效。只堵 `default:` 是假绿——实测 `case _:` 能整个穿过去。
      fallbacks,
      isEmpty,
      reason:
          '写兜底分支就等于放弃穷尽检查——加第四种策略时这里必须编译报错，'
          '而不是悄悄走进 default / case _',
    );
  });
}
