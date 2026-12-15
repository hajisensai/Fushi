// BUG-4821：字幕手改的存储键（视频 + 字幕源）必须在弹输入框之前取。输入框开着的时候
// 字幕源可能被换掉（整轨转文字 / ASR 恰好完成并换源）；关闭后再取键，这条改动就存到
// 新源名下——原来那条字幕没改成，新源里多一条对不上的覆盖。
//
// 源码守卫：编辑流程挂在整页 State 的 part 上，起整页做 widget 测试要带播放器与库，
// 这里钉住「键先于任何 await 取、保存只用传进来的键」这两条结构性质。窗口按花括号
// 配对取（[methodBody]），重读的门按 AST 的控制依赖取（[controlDependencesOf]）。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show Expression, FunctionBody, IfStatement, MethodInvocation, TryStatement;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/control_dependence_scan.dart';
import '../helpers/dart_decl_ast.dart' show namedArgumentNodes;
import '../helpers/source_guard.dart';

void main() {
  final String source = File(
    'lib/src/pages/implementations/video_fushi/subtitle_text_edit.part.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  /// [body] 代码里第一个 `await` 的下标（注释 / 字符串里的不算）。
  int firstAwait(String body) =>
      RegExp(
        r'(?<![A-Za-z0-9_$])await(?![A-Za-z0-9_$])',
      ).firstMatch(maskCommentsAndStrings(body))?.start ??
      -1;

  test('编辑字幕：存储键在第一个 await（暂停 / 弹输入框）之前取，并原样交给保存', () {
    final String edit = methodBody(
      source,
      'Future<void> _editCueText(AudioCue cue)',
    );
    final String code = maskComments(edit);
    final int keys = code.indexOf(
      'final _SubtitleTextOverrideKeys keys = _subtitleTextOverrideKeys;',
    );
    expect(keys, isNonNegative);
    expect(keys, lessThan(firstAwait(edit)));
    expect(keys, lessThan(code.indexOf('showFushiTextInputDialog(')));
    // 保存用的就是这份先取的键：方法体里 `keys:` 只有 `keys: keys` 这一处。
    final FunctionBody editBody = functionBodyNamed(
      parseDartUnit(source),
      '_editCueText',
    )!;
    expect(invocationsNamed(editBody, '_saveCueOverride'), hasLength(1));
    expect(
      namedArgumentNodes(
        editBody,
        'keys',
      ).map((Expression e) => e.toSource()).toList(),
      <String>['keys'],
    );
  });

  test('改终点 / 还原：存储键在任何 await 之前取（同步读当前层）', () {
    for (final String signature in <String>[
      'Future<void> _setCueEndToPlayhead(AudioCue cue)',
      'Future<void> _restoreCueEnd(AudioCue cue)',
      'Future<void> _restoreCueText(AudioCue cue)',
    ]) {
      final String body = methodBody(source, signature);
      final String code = maskComments(body);
      final int keys = code.indexOf('keys: _subtitleTextOverrideKeys,');
      expect(keys, isNonNegative, reason: signature);
      // 这几条路径没有弹层：键作为保存调用的实参同步求值，之前不许有别的 await。
      expect(
        firstAwait(body),
        code.indexOf('await _saveCueOverride('),
        reason: signature,
      );
    }
  });

  test('保存只用调用方给的键，不在写库时重新读「当前源」', () {
    final String save = methodBody(source, 'Future<void> _saveCueOverride(');
    final String code = maskComments(save);
    expect(code, contains('final String videoKey = keys.videoKey;'));
    expect(code, contains('final String sourceKey = keys.sourceKey;'));
    expect(containsIdentifier(save, '_subtitleTextOverrideVideoKey'), isFalse);
    expect(containsIdentifier(save, '_subtitleTextOverrideSourceKey'), isFalse);
    expect(
      containsIdentifier(save, '_subtitleTextOverrideVideoKeyOf'),
      isFalse,
    );

    // 写完时当前层已经换了就不重读（当前层没有变化）。「当前层」要么现读
    // [_subtitleTextOverrideKeys]，要么按写库前捕获的那一程现算
    // （`_subtitleTextOverrideKeysOf(session)`，H2 起 await 之后经捕获的那一程读写）。
    //
    // 按 AST 的控制依赖判（[controlDependencesOf]）：重读到方法体之间恰好一道 if 门，
    // 且就是这条门（then 分支）；门里再套门、挂进 else / catch / 循环 / 闭包、三元 /
    // && 都判红。门之前允许的早退只有两种：保存失败的 catch 分支（try 体本身不跳出）
    // 与 `if (!mounted) return;`——别的早退会让「保存成功、仍是当前层」时也不重读。
    final FunctionBody saveBody = functionBodyNamed(
      parseDartUnit(source),
      '_saveCueOverride',
    )!;
    final List<MethodInvocation> reloads = invocationsNamed(
      saveBody,
      '_reloadSubtitleCueOverrides',
    );
    expect(reloads, hasLength(1), reason: '保存后的重读只有一处');
    final List<ControlDependence> deps = controlDependencesOf(
      reloads.single,
      within: saveBody,
    );
    final List<ControlDependence> gateDeps = <ControlDependence>[
      for (final ControlDependence d in deps)
        if (d.kind != ControlDependenceKind.earlyExit) d,
    ];
    final List<String> gates = <String>[
      for (final ControlDependence d in gateDeps) d.toString(),
    ];
    // 门按条件的顶层 `&&` 项判（[conjunctsOf]），不按子串：`!session.isCurrent`、
    // 把 `&&` 换成 `||`、再多挂一个合取项都不是这条门。门只能是两种形态之一——
    //   旧形态：`keys == _subtitleTextOverrideKeys`；
    //   H2 形态：`session.isCurrent && keys == _subtitleTextOverrideKeysOf(session)`（项序不限）。
    bool isKeysGate(ControlDependence d) {
      if (d.kind != ControlDependenceKind.ifThen) return false;
      final List<String> terms = <String>[
        for (final Expression e in conjunctsOf(d.condition!))
          compactCode(e.toSource()),
      ];
      final Set<String> set = terms.toSet();
      if (set.length != terms.length) return false;
      return (set.length == 1 &&
              set.contains('keys==_subtitleTextOverrideKeys')) ||
          (set.length == 2 &&
              set.contains('session.isCurrent') &&
              set.contains('keys==_subtitleTextOverrideKeysOf(session)'));
    }

    expect(
      gateDeps.length == 1 && isKeysGate(gateDeps.single),
      isTrue,
      reason: '重读必须恰好落在「保存的键 == 此刻当前层的键」这一道门内；外层控制依赖：$gates',
    );
    for (final ControlDependence d in deps) {
      if (d.kind != ControlDependenceKind.earlyExit) continue;
      final bool allowed = switch (d.node) {
        TryStatement(:final body, finallyBlock: null) => !statementCanExit(
          body,
        ),
        IfStatement() =>
          compactCode(d.node.toSource()) == 'if(!mounted)return;',
        _ => false,
      };
      expect(allowed, isTrue, reason: '重读之前不许有别的早退：${d.node.toSource()}');
    }
    if (gates.any((String g) => g.contains('_subtitleTextOverrideKeysOf('))) {
      // 按捕获的那一程现算：那一程必须在第一个 await 之前取（取的是发起保存时的当前程）。
      final int captured = code.indexOf(
        'final VideoEpisodeSession session = _episodeSlot.current;',
      );
      expect(captured, isNonNegative);
      expect(captured, lessThan(firstAwait(save)));
    }
  });
}
