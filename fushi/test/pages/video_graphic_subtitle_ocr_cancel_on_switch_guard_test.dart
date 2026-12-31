import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/control_dependence_scan.dart';
import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// 源码守卫：图形字幕整轨转文字（`_runGraphicTrackOcr`）在**换视频源**时
/// 必须被取消。
///
/// 任务按 `isCurrent()`（`_episodeSlot` 的当前一程 / `_currentVideoPath` / controller）判断结果
/// 是否作废，但抽轨 ffmpeg 只认取消信号：换集 / 换片 / 换光盘标题后若不取消，它会在
/// 后台把旧文件整个读完（大文件可达十几分钟），期间进度卡一直挂在新视频上、
/// `_graphicSubtitleOcrRunning` 也一直把新视频的「转成文字字幕」入口锁成禁用。
///
/// media_kit 在 headless test 跑不起真视频 widget（无 libmpv），沿用源码扫描守卫范式。
///
/// 三条换源路径（本地换片、光盘换标题、远端换集）一律按 AST 判取消的控制依赖
/// （[controlDependencesOf]），不比源码子串 / 正则：挪进 else、闭包、catch、三元、
/// 换门条件、调用前插一条早退，任何一种都判红。判据本身在「判据自检」组里用变异
/// 片段钉住。

const String _cancel = '_cancelGraphicSubtitleOcr';

/// [body] 里恰好一处取消调用；不是一处时返回 null。
MethodInvocation? _singleCancel(FunctionBody body) {
  final List<MethodInvocation> calls = invocationsNamed(body, _cancel);
  return calls.length == 1 ? calls.single : null;
}

/// 两串依赖逐层是同一批结构（种类相同、节点同一）。
bool _sameDeps(List<ControlDependence> a, List<ControlDependence> b) {
  if (a.length != b.length) return false;
  for (int i = 0; i < a.length; i++) {
    if (a[i].kind != b[i].kind || !identical(a[i].node, b[i].node)) {
      return false;
    }
  }
  return true;
}

/// 本地换片（`_applyLoad`）：取消恰好一处，挂在 `if (<门>)` 的 then 分支上，门就是本
/// 函数里声明的局部量 `final bool <门> = _currentVideoPath != videoPath`（换了视频源）。
/// 门的声明除了之前整段载入的早退（`if (!mounted) return;` 这类，载入整个作废）
/// 不受任何分支 / 循环 / 闭包控制；取消在那道 if 之外的依赖必须与声明的逐层相同（中间
/// 没插新的早退、没换嵌套），声明与取消之间也没有 await（同一段同步执行里比对）。
/// 违规返回原因。
String? localSwitchViolation(FunctionBody body) {
  final MethodInvocation? cancel = _singleCancel(body);
  if (cancel == null) return '取消不是恰好一处';
  final List<ControlDependence> deps = controlDependencesOf(
    cancel,
    within: body,
  );
  if (deps.isEmpty || deps.first.kind != ControlDependenceKind.ifThen) {
    return '取消必须直接挂在一个 if 的 then 分支上：$deps';
  }
  final Expression gate = deps.first.condition!.unParenthesized;
  if (gate is! SimpleIdentifier) return '门不是一个局部量：${gate.toSource()}';
  final _LocalFinder finder = _LocalFinder(gate.name);
  body.accept(finder);
  final VariableDeclaration? decl = finder.found.length == 1
      ? finder.found.single
      : null;
  if (decl == null) return '门 ${gate.name} 不是本函数里唯一声明的局部量';
  final AstNode? list = decl.parent;
  if (list is! VariableDeclarationList ||
      list.keyword?.lexeme != 'final' ||
      decl.isLate) {
    return '门 ${gate.name} 必须是非 late 的 final 局部量';
  }
  if (decl.initializer?.toSource() != '_currentVideoPath != videoPath') {
    return '门 ${gate.name} 必须是「换了视频源」：${decl.initializer?.toSource()}';
  }
  final List<ControlDependence> declDeps = controlDependencesOf(
    decl,
    within: body,
  );
  if (declDeps.any(
    (ControlDependence d) => d.kind != ControlDependenceKind.earlyExit,
  )) {
    return '门 ${gate.name} 的声明必须无条件（之前整段载入的早退除外）：$declDeps';
  }
  if (!_sameDeps(deps.sublist(1), declDeps)) {
    return '取消在门之外的依赖与门的声明不同（中间插了早退或换了嵌套）：'
        '${deps.sublist(1)} vs $declDeps';
  }
  if (decl.offset > cancel.offset) return '门的声明在取消之后';
  if (suspensionsBefore(cancel, within: body).length !=
      suspensionsBefore(decl, within: body).length) {
    return '门的声明与取消之间隔了 await';
  }
  return null;
}

/// 光盘换标题（`_onDiscNavigationChanged`）：取消恰好一处，是开新一程那句
/// `_episodeSlot.renew();` 的**下一条语句**（同一块），两者的控制依赖逐层是同一批
/// 结构（同一个门、之间无早退）。违规返回原因。
String? discSwitchViolation(FunctionBody body) {
  final MethodInvocation? cancel = _singleCancel(body);
  if (cancel == null) return '取消不是恰好一处';
  final List<MethodInvocation> renews = <MethodInvocation>[
    for (final MethodInvocation m in invocationsNamed(body, 'renew'))
      if (receiverOf(m)?.toSource() == '_episodeSlot') m,
  ];
  if (renews.length != 1) return '_episodeSlot.renew() 不是恰好一处';
  final MethodInvocation renew = renews.single;
  final AstNode? cancelStmt = cancel.parent;
  final AstNode? renewStmt = renew.parent;
  if (cancelStmt is! ExpressionStatement || renewStmt is! ExpressionStatement) {
    return '取消与开程都必须是独立的表达式语句';
  }
  final AstNode? block = cancelStmt.parent;
  if (block is! Block || !identical(block, renewStmt.parent)) {
    return '取消与开程不在同一块';
  }
  final int at = block.statements.indexOf(renewStmt);
  if (block.statements.indexOf(cancelStmt) != at + 1) {
    return '取消必须紧跟在开程之后';
  }
  final List<ControlDependence> cancelDeps = controlDependencesOf(
    cancel,
    within: body,
  );
  final List<ControlDependence> renewDeps = controlDependencesOf(
    renew,
    within: body,
  );
  if (!_sameDeps(cancelDeps, renewDeps)) {
    return '取消与开程的控制依赖不同：$cancelDeps vs $renewDeps';
  }
  return null;
}

/// 远端换集（`_loadRemoteStream`）：取消恰好一处、无条件、在第一个 await 之前。
String? remoteSwitchViolation(FunctionBody body) {
  final MethodInvocation? cancel = _singleCancel(body);
  if (cancel == null) return '取消不是恰好一处';
  final List<ControlDependence> deps = controlDependencesOf(
    cancel,
    within: body,
  );
  if (deps.isNotEmpty) return '取消必须无条件：$deps';
  if (suspensionsBefore(cancel, within: body).isNotEmpty) {
    return '取消必须在第一个 await 之前';
  }
  return null;
}

class _LocalFinder extends RecursiveAstVisitor<void> {
  _LocalFinder(this.name);

  final String name;
  final List<VariableDeclaration> found = <VariableDeclaration>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.name.lexeme == name) found.add(node);
    super.visitVariableDeclaration(node);
  }
}

void main() {
  final DartSource page = DartSource.files(videoFushiPageFiles());

  test('本地换片（_applyLoad 换了视频源）取消在途的整轨转文字', () {
    expect(localSwitchViolation(page.body('_applyLoad')), isNull);
  });

  test('光盘换标题：开新一程处紧跟取消，门与开程完全相同', () {
    expect(discSwitchViolation(page.body('_onDiscNavigationChanged')), isNull);
  });

  test('远端换集同样取消', () {
    // 远端换集（H2 起）：每集在 _openRemoteEpisode 里开一程，把它交给 _loadRemoteStream
    // 取流起播；同一集重载（换线路 / 换档）经 _reloadRemoteEpisode 换一程后也进同一个
    // _loadRemoteStream。取消钉在这个唯一的取流入口里、第一个 await 之前——旧流的抽轨
    // 在新流开始取之前就被强杀，两条开程路径都覆盖到。
    //
    // 「无条件、在第一个 await 之前」按 AST 判（[controlDependencesOf]）：调用点往上到
    // 方法体的每一层都必须是透明结构，then / else / catch / finally / 循环 / switch /
    // 闭包（延后执行）/ 三元 / && / ?. 任何一层、或调用之前一条能 return / throw 的
    // 兄弟语句，都会让取消变成有条件的，判红。
    expect(remoteSwitchViolation(page.body('_loadRemoteStream')), isNull);
    // 远端开新一程的入口都把那一程交给 _loadRemoteStream（没有绕开它直接起播的远端开程）。
    expect(
      isBareCall(
        invocationsNamed(
          page.body('_openRemoteEpisode'),
          '_loadRemoteStream',
        ).single,
      ),
      isTrue,
    );
    // 同一集重载必须经来源 driver，且远端实现实际回到同一个取消入口。
    expect(
      receiverOf(
        invocationsNamed(
          page.body('_reloadRemoteEpisode'),
          'reloadStream',
        ).single,
      )?.toSource(),
      '_driver',
    );
    final FunctionBody reload = page.body(
      'reloadStream',
      owner: '_RemoteStreamPlayerDriver',
    );
    expect(
      receiverOf(
        invocationsNamed(reload, '_loadRemoteStream').single,
      )?.toSource(),
      '_state',
    );
  });

  group('判据自检：变异写法都判红', () {
    FunctionBody parse(String body) =>
        functionBodyNamed(parseDartUnit('Future<void> f() async $body'), 'f')!;

    const String decl = 'final bool changed = _currentVideoPath != videoPath;';
    test('本地换片', () {
      expect(
        localSwitchViolation(
          parse(
            '{ await a(); $decl if (changed) $_cancel(); setState(() {}); }',
          ),
        ),
        isNull,
      );
      expect(
        localSwitchViolation(parse('{ $decl if ((changed)) { $_cancel(); } }')),
        isNull,
      );
      expect(
        localSwitchViolation(
          parse('{ if (!mounted) return; $decl if (changed) $_cancel(); }'),
        ),
        isNull,
      );
      for (final String mutant in <String>[
        '{ $decl if (changed) {} else { $_cancel(); } }',
        '{ $decl if (!changed) $_cancel(); }',
        '{ $decl if (changed && x) $_cancel(); }',
        '{ $decl if (changed) run(() => $_cancel()); }',
        '{ $decl if (changed) { if (y) return; $_cancel(); } }',
        '{ $decl try { a(); } catch (e) { if (changed) $_cancel(); } }',
        '{ $decl changed ? $_cancel() : null; }',
        '{ $decl if (changed) $_cancel(); if (changed) $_cancel(); }',
        '{ final bool changed = _currentVideoPath == videoPath; if (changed) $_cancel(); }',
        '{ bool changed = x; if (changed) $_cancel(); }',
        '{ late final bool changed = _currentVideoPath != videoPath; if (changed) $_cancel(); }',
        '{ if (z) { $decl } if (changed) $_cancel(); }',
        '{ $decl await a(); if (changed) $_cancel(); }',
        '{ $decl if (y) return; if (changed) $_cancel(); }',
        '{ if (changed) $_cancel(); }',
      ]) {
        expect(localSwitchViolation(parse(mutant)), isNotNull, reason: mutant);
      }
    });

    test('光盘换标题', () {
      expect(
        discSwitchViolation(
          parse('{ if (a != b) { x = 1; _episodeSlot.renew(); $_cancel(); } }'),
        ),
        isNull,
      );
      for (final String mutant in <String>[
        '{ if (a != b) { _episodeSlot.renew(); } $_cancel(); }',
        '{ if (a != b) { $_cancel(); _episodeSlot.renew(); } }',
        '{ if (a != b) { _episodeSlot.renew(); x = 1; $_cancel(); } }',
        '{ if (a != b) { _episodeSlot.renew(); { $_cancel(); } } }',
        '{ if (a != b) { _episodeSlot.renew(); if (c) $_cancel(); } }',
        '{ if (a != b) { _episodeSlot.renew(); run(() => $_cancel()); } }',
        '{ if (a != b) { _episodeSlot.renew(); c && $_cancel(); } }',
        '{ if (a != b) { _episodeSlot.renew(); } else { $_cancel(); } }',
        '{ if (a != b) { _other.renew(); $_cancel(); } }',
        '{ if (a != b) { _episodeSlot.renew(); $_cancel(); $_cancel(); } }',
      ]) {
        expect(discSwitchViolation(parse(mutant)), isNotNull, reason: mutant);
      }
    });

    test('远端换集', () {
      expect(
        remoteSwitchViolation(parse('{ $_cancel(); await a(); }')),
        isNull,
      );
      for (final String mutant in <String>[
        '{ await a(); $_cancel(); }',
        '{ if (c) $_cancel(); }',
        '{ if (c) return; $_cancel(); }',
        '{ _x?.y.z($_cancel()); }',
        '{ late final v = $_cancel(); }',
        '{ run(() => $_cancel()); }',
      ]) {
        expect(remoteSwitchViolation(parse(mutant)), isNotNull, reason: mutant);
      }
    });
  });

  test('取消信号就是抽轨与逐条识别共用的那一个', () {
    // 本地 / 远端两个入口共用 [_runGraphicTrackOcr]。
    final FunctionBody run = page.body('_runGraphicTrackOcr');
    expect(
      nodesOf<AssignmentExpression>(
        run,
      ).map((AssignmentExpression a) => a.toSource()),
      contains('_graphicSubtitleOcrCancel = cancel'),
    );
    expect(
      nodesOf<FunctionDeclaration>(
        run,
      ).map((FunctionDeclaration f) => f.toSource()),
      contains('bool cancelled() => cancel.isCompleted;'),
    );
    final MethodInvocation extract = invocationsNamed(
      run,
      'materializeGraphicSubtitleTrack',
    ).single;
    expect(namedArgumentOf(extract, 'cancel')?.toSource(), 'cancel.future');

    final MethodInvocation recognize = invocationsNamed(
      run,
      'recognizeGraphicSubtitleCuesLive',
    ).single;
    expect(
      namedArgumentOf(recognize, 'isCancelled')?.toSource(),
      '() => !isCurrent() || cancelled()',
    );

    final FunctionBody stop = page.body(_cancel);
    expect(
      variableInitializerIn(stop, 'cancel').toSource(),
      '_graphicSubtitleOcrCancel',
    );
    expect(
      invocationsNamed(stop, 'complete').single.toSource(),
      'cancel.complete()',
    );
  });
}
