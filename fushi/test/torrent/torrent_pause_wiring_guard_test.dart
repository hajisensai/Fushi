// tests-for-changes: fushi/lib/**
// 守卫：app 层的暂停 / 恢复只经 `torrent_pause_control.dart` 的单一实现，下载任务面板
// 三处入口确实接在它上面（PR #4758 复审 nit）。
//
// `torrent_routed_capability_gate_test.dart` 只驱动 helper（probeTorrentPauseSupport /
// setTorrentPaused）本身：对话框里哪一处改回 `backend.capabilities.has(pause)` 或直接
// `backend.pauseTorrent(...)`，那套测试照样绿。这里按 AST（`package:analyzer` 未解析
// 语法树，不按文本猜）认调用点：
//
//   ① `anime_download_dialog.dart` 的 `_togglePausePlan` / `_batchPausePlan` 调
//      `setTorrentPaused(<b>, …)`，`_probePauseCapable` 调 `probeTorrentPauseSupport(<b>, …)`，
//      且 `<b>` 是同一方法里由 `createTorrentBackend(...)` 得来的那个变量（路由视图，按种子
//      问所在那台）；
//   ② `fushi/lib` 里除 `torrent_pause_control.dart` 外，不出现对 `pauseTorrent` /
//      `resumeTorrent` 的成员调用或 tear-off，也不引用 `TorrentEngineFeature.pause`
//      （按视图顶层能力位闸门 = 问落点那一台，BUG-5731 复审）。
//
// 判据对真源码的几种变异必须红，见末尾「变异」组（在内存里改真源码再扫）。

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';

const String _dialogPath =
    'lib/src/pages/implementations/anime_download_dialog.dart';
const String _helperPath = 'lib/src/media/torrent/torrent_pause_control.dart';

/// 对话框里必须接到 helper 的方法 → 它要调的 helper。
const Map<String, String> _requiredWiring = <String, String>{
  '_togglePausePlan': 'setTorrentPaused',
  '_batchPausePlan': 'setTorrentPaused',
  '_probePauseCapable': 'probeTorrentPauseSupport',
};

const Set<String> _pauseMembers = <String>{'pauseTorrent', 'resumeTorrent'};

/// ① 对话框接线的违例（空 = 通过）。
List<String> dialogWiringViolations(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final Map<String, MethodDeclaration> methods = <String, MethodDeclaration>{};
  unit.accept(_MethodCollector(methods));
  final List<String> out = <String>[];
  for (final MapEntry<String, String> want in _requiredWiring.entries) {
    final MethodDeclaration? method = methods[want.key];
    if (method == null) {
      out.add('${want.key}：方法不见了');
      continue;
    }
    final _BodyScan scan = _BodyScan();
    method.body.accept(scan);
    final Iterable<MethodInvocation> calls = scan.calls.where(
      (MethodInvocation c) => isBareCall(c) && c.methodName.name == want.value,
    );
    if (calls.isEmpty) {
      out.add('${want.key}：没调 ${want.value}');
      continue;
    }
    for (final MethodInvocation call in calls) {
      final List<Argument> args = call.argumentList.arguments;
      final Expression? first = args.isEmpty
          ? null
          : args.first.argumentExpression;
      if (first is! SimpleIdentifier ||
          !scan.routedBackends.contains(first.name)) {
        out.add(
          '${want.key}：${want.value} 的第一个参数不是本方法里 '
          'createTorrentBackend(...) 得来的路由视图（$first）',
        );
      }
    }
  }
  return out;
}

/// ② 一份 app 源码里绕过 helper 的暂停原语 / 暂停能力位引用（行号）。
List<int> pauseBypassLines(String source) {
  if (!source.contains('pauseTorrent') &&
      !source.contains('resumeTorrent') &&
      !source.contains('TorrentEngineFeature')) {
    return const <int>[];
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _BypassScan scan = _BypassScan();
  unit.accept(scan);
  return <int>{
    for (final AstNode n in scan.hits)
      unit.lineInfo.getLocation(n.offset).lineNumber,
  }.toList()..sort();
}

final class _MethodCollector extends RecursiveAstVisitor<void> {
  _MethodCollector(this.methods);

  final Map<String, MethodDeclaration> methods;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    methods[node.name.lexeme] = node;
    super.visitMethodDeclaration(node);
  }
}

/// 方法体里的调用，以及由 `createTorrentBackend(...)` 赋值（声明或赋值语句）的变量名。
final class _BodyScan extends RecursiveAstVisitor<void> {
  final List<MethodInvocation> calls = <MethodInvocation>[];
  final Set<String> routedBackends = <String>{};

  static bool _isCreate(Expression? e) =>
      e is MethodInvocation && e.methodName.name == 'createTorrentBackend';

  @override
  void visitMethodInvocation(MethodInvocation node) {
    calls.add(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (_isCreate(node.initializer)) routedBackends.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is SimpleIdentifier && _isCreate(node.rightHandSide)) {
      routedBackends.add(lhs.name);
    }
    super.visitAssignmentExpression(node);
  }
}

/// 成员调用 / tear-off 形式的 `x.pauseTorrent` / `x?.resumeTorrent` / 级联
/// `x..pauseTorrent(…)`，以及 `TorrentEngineFeature.pause`（含导入前缀
/// `t.TorrentEngineFeature.pause`）。接收者经 [receiverOf] 取，级联段不漏。
final class _BypassScan extends RecursiveAstVisitor<void> {
  final List<AstNode> hits = <AstNode>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (receiverOf(node) != null &&
        _pauseMembers.contains(node.methodName.name)) {
      hits.add(node);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    final String member = node.propertyName.name;
    final Expression? receiver = receiverOf(node);
    if (_pauseMembers.contains(member) ||
        (member == 'pause' &&
            receiver is PrefixedIdentifier &&
            receiver.identifier.name == 'TorrentEngineFeature')) {
      hits.add(node);
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    final String member = node.identifier.name;
    if (_pauseMembers.contains(member) ||
        (node.prefix.name == 'TorrentEngineFeature' && member == 'pause')) {
      hits.add(node);
    }
    super.visitPrefixedIdentifier(node);
  }
}

void main() {
  final String dialog = File(_dialogPath).readAsStringSync();

  test('① 任务面板三处入口经 helper、按路由视图问', () {
    expect(dialogWiringViolations(dialog), isEmpty);
  });

  test('② fushi/lib 里暂停原语与暂停能力位只在 torrent_pause_control.dart 用', () {
    final Map<String, List<int>> offenders = <String, List<int>>{};
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String rel = p.relative(e.path).replaceAll('\\', '/');
      if (rel == _helperPath || rel.endsWith('.g.dart')) continue;
      final List<int> lines = pauseBypassLines(e.readAsStringSync());
      if (lines.isNotEmpty) offenders[rel] = lines;
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '按种子的暂停 / 恢复走 probeTorrentPauseSupport / setTorrentPaused'
          '（问种子所在那台）；直接调原语或读视图顶层能力位就是问落点那一台',
    );
    // 对照：helper 自己确实用着（判据没被改成什么都认不出）。
    expect(pauseBypassLines(File(_helperPath).readAsStringSync()), isNotEmpty);
  });

  group('变异：改坏真源码必须红', () {
    String mutate(String from, String to, {bool all = false}) {
      expect(dialog, contains(from), reason: '变异锚点不在源码里了：$from');
      return all ? dialog.replaceAll(from, to) : dialog.replaceFirst(from, to);
    }

    const String toggleCall =
        'await setTorrentPaused(backend, plan.id, pause: pause)';

    test('单条 / 批量任一处不再经 setTorrentPaused', () {
      // 源码里先出现的是批量（_batchPausePlan 在 switch 里），后是单条。
      final String batchGone = mutate(
        'switch ($toggleCall)',
        'switch (TorrentPauseOutcome.done)',
      );
      expect(
        dialogWiringViolations(batchGone),
        contains(startsWith('_batchPausePlan')),
      );
      final String toggleGone = mutate(
        'outcome = $toggleCall;',
        'outcome = TorrentPauseOutcome.done;',
      );
      expect(
        dialogWiringViolations(toggleGone),
        contains(startsWith('_togglePausePlan')),
      );
    });

    test('单条改回直接调后端原语（调用与 tear-off）', () {
      final String direct = mutate(
        'outcome = $toggleCall;',
        'outcome = (pause ? await backend.pauseTorrent(plan.id) : '
            'await backend.resumeTorrent(plan.id)) '
            '? TorrentPauseOutcome.done : TorrentPauseOutcome.rejected;',
      );
      expect(dialogWiringViolations(direct), isNotEmpty);
      expect(pauseBypassLines(direct), isNotEmpty);
      final String tearOff = mutate(
        'outcome = $toggleCall;',
        'final Future<bool> Function(String) f = backend.pauseTorrent; '
            'outcome = await f(plan.id) ? TorrentPauseOutcome.done '
            ': TorrentPauseOutcome.rejected;',
      );
      expect(pauseBypassLines(tearOff), isNotEmpty);
      // 级联：调用段的 `.target` 是 null，接收者在级联目标上（PR #4783 复审 nit）。
      final String cascade = mutate(
        'outcome = $toggleCall;',
        'backend..pauseTorrent(plan.id); '
            'outcome = await setTorrentPaused(backend, plan.id, pause: pause);',
      );
      expect(dialogWiringViolations(cascade), isEmpty);
      expect(pauseBypassLines(cascade), isNotEmpty);
      final String cascadeTearOff = mutate(
        'outcome = $toggleCall;',
        'final Object f = backend..resumeTorrent; '
            'outcome = await setTorrentPaused(backend, plan.id, pause: pause);',
      );
      expect(pauseBypassLines(cascadeTearOff), isNotEmpty);
    });

    test('helper 写成别的对象的级联成员，不算接上了顶层 helper', () {
      final String cascadeHelper = mutate(
        'outcome = $toggleCall;',
        '_dispatcher..setTorrentPaused(backend, plan.id, pause: pause); '
            'outcome = TorrentPauseOutcome.done;',
      );
      expect(
        dialogWiringViolations(cascadeHelper),
        contains(startsWith('_togglePausePlan')),
      );
    });

    test('经导入前缀读视图顶层暂停能力位', () {
      final String prefixed = mutate(
        'await probeTorrentPauseSupport(backend, ids)',
        '<String, bool>{for (final String id in ids) '
            'id: backend.capabilities.has(t.TorrentEngineFeature.pause)}',
      );
      expect(pauseBypassLines(prefixed), isNotEmpty);
    });

    test('能力探测改回读视图顶层能力位', () {
      final String topLevel = mutate(
        'await probeTorrentPauseSupport(backend, ids)',
        '<String, bool>{for (final String id in ids) '
            'id: backend.capabilities.has(TorrentEngineFeature.pause)}',
      );
      expect(
        dialogWiringViolations(topLevel),
        contains(startsWith('_probePauseCapable')),
      );
      expect(pauseBypassLines(topLevel), isNotEmpty);
    });

    test('helper 拿到的不是路由视图（另一个后端变量）', () {
      final String other = mutate(
        'outcome = $toggleCall;',
        'final RoutedTorrentBackend other = backend; '
            'outcome = await setTorrentPaused(other, plan.id, pause: pause);',
      );
      expect(
        dialogWiringViolations(other),
        contains(startsWith('_togglePausePlan')),
      );
    });
  });
}
