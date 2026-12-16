// tests-for-changes: fushi/lib/**
// 守卫（拍板台 pr5045a，按类）：本机用户制卡的落点只有一处解析、一处分发。
//
// 「制卡去向还没选时先问用户」接在本机制卡链最外层，覆盖全部入口的前提是：
// 1. 本机制卡去向的解析输入只在 `localMiningInputs`（`lib/src/mining/local_mining_inputs.dart`）
//    拼——别处 `MiningInputs(...)` 自拼就会漏掉「选过没有」与「是不是互联 client」，替别处落卡的
//    链路一律用 `MiningInputs.landingHere`；
// 2. 本机制卡链（`MiningChainRole.local`）只在 `ankiRepositoryProvider` 拼一次，并接上去向选择层
//    的依赖（`asksDestination: true`）。查词弹窗、阅读器、视频、悬浮窗、galgame、操作目录……都经
//    它（或读它的 `AppModel.miningAnkiRepository`）制卡；
// 3. 制卡链上找待发队列一律经 `pendingQueueLayerOf` 往里找，不按最外层类型判断——最外层可能是
//    复习层或去向选择层（此前 main.dart / ctl 按最外层判断，目标是复习时补发整段失效）。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

const String _inputsHelper = 'lib/src/mining/local_mining_inputs.dart';
const String _localChainOwner = 'lib/src/anki/anki_view_model.dart';
const String _pendingLayerOwner =
    'lib/src/anki/pending_mining/pending_mining_anki_repository.dart';

class _Scan extends RecursiveAstVisitor<void> {
  _Scan(this.path);

  final String path;
  final List<String> unnamedInputs = <String>[];
  final List<String> localChains = <String>[];
  final List<String> localChainsAskingDestination = <String>[];
  final List<String> pendingTypeTests = <String>[];

  String _at(AstNode node) =>
      '$path:${(node.root as CompilationUnit).lineInfo.getLocation(node.offset).lineNumber}';

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final ConstructorName name = node.constructorName;
    if (name.type.name.lexeme == 'MiningInputs' && name.name == null) {
      unnamedInputs.add(_at(node));
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final String method = node.methodName.name;
    // 「不写接收者」按 [isBareCall] 判：级联段（`x..buildMiningChain(…)`）的 `.target` 也是
    // null，直接读它会把成员调用当成裸调用（ast_receiver_guard_test）。
    if (isBareCall(node) && method == 'MiningInputs') {
      unnamedInputs.add(_at(node));
    }
    if (isBareCall(node) && method == 'buildMiningChain') {
      final List<NamedArgument> args = node.argumentList.arguments
          .whereType<NamedArgument>()
          .toList();
      final bool local = args.any(
        (NamedArgument a) =>
            a.name.lexeme == 'role' &&
            a.argumentExpression.toSource() == 'MiningChainRole.local',
      );
      if (local) {
        localChains.add(_at(node));
        final NamedArgument? deps = args
            .where((NamedArgument a) => a.name.lexeme == 'deps')
            .firstOrNull;
        if (deps != null && _asksDestination(deps.argumentExpression)) {
          localChainsAskingDestination.add(_at(node));
        }
      }
    }
    super.visitMethodInvocation(node);
  }

  /// [deps] 是 `_miningLayerDeps(…, asksDestination: true)` 这样带字面量 `true` 的
  /// `asksDestination` 具名实参的调用（按语法树判，不按源码字符串匹配）。
  static bool _asksDestination(Expression deps) =>
      deps is MethodInvocation &&
      deps.argumentList.arguments.whereType<NamedArgument>().any(
        (NamedArgument a) =>
            a.name.lexeme == 'asksDestination' &&
            a.argumentExpression is BooleanLiteral &&
            (a.argumentExpression as BooleanLiteral).value,
      );

  @override
  void visitIsExpression(IsExpression node) {
    final TypeAnnotation type = node.type;
    if (type is NamedType &&
        type.name.lexeme == 'PendingMiningAnkiRepository') {
      pendingTypeTests.add(_at(node));
    }
    super.visitIsExpression(node);
  }
}

void main() {
  final List<_Scan> scans = <_Scan>[
    for (final SourceFile f in dartSourcesUnder('lib'))
      _Scan(f.path)..visitCompilationUnit(f.unit),
  ];
  List<String> all(List<String> Function(_Scan s) pick) => <String>[
    for (final _Scan s in scans) ...pick(s),
  ];

  test('本机制卡的解析输入只在 localMiningInputs 里拼', () {
    final List<String> sites = all((_Scan s) => s.unnamedInputs);
    expect(
      sites.where((String at) => !at.startsWith('$_inputsHelper:')),
      isEmpty,
      reason:
          '本机制卡用 localMiningInputs(...)；替别处落卡用 MiningInputs.landingHere(...)',
    );
    expect(sites, hasLength(1), reason: 'localMiningInputs 本身要用它');
  });

  test('本机制卡链只拼一次，且接上去向选择层', () {
    final List<String> chains = all((_Scan s) => s.localChains);
    expect(chains, hasLength(1), reason: '$chains');
    expect(chains.single, startsWith('$_localChainOwner:'));
    expect(all((_Scan s) => s.localChainsAskingDestination), chains);
  });

  test('找待发队列只经 pendingQueueLayerOf，不按最外层类型判断', () {
    expect(
      all(
        (_Scan s) => s.pendingTypeTests,
      ).where((String at) => !at.startsWith('$_pendingLayerOwner:')),
      isEmpty,
    );
  });
}
