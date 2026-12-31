import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 「按内嵌字幕轨对齐」与调轴的契约（#1714 接替 PR，所有者 2026-09-28 拍板：对齐后
/// 调轴归零，系列级 delay 对已对齐字幕不生效）。
///
/// media_kit 跑不了 headless，这里锁调用点契约（注释已掩掉，注释掉调用点骗不过）：
///  - 选源写入点 `_currentSubtitleSource` 是 setter，每次改写都重算对齐判据；
///  - 首开 / 换集在应用调轴前按本次实际选中的档重算；
///  - 对齐产物生效期间的微调不落盘（落盘会写进系列级，推歪同系列其它集）；
///  - 手动入口登记对齐产物、换集后不落结果、确认弹窗走 guardOverlay + showAppDialog。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('选源写入点是 setter：每次改写都重算「对齐产物 → 调轴归零」', () {
    final MethodDeclaration setter =
        page.declaration('_currentSubtitleSource', kind: DeclKind.setter)
            as MethodDeclaration;
    expect(setter.parameters!.parameters.single.toSource(), 'String? value');
    expect(
      hasAssignment(setter.body, '_currentSubtitleSourceValue', 'value'),
      isTrue,
    );
    expect(
      countExpressions(setter.body, '_refreshPrimarySubtitleAlignment(value)'),
      1,
    );
    expect(
      page.declarationsNamed('_currentSubtitleSource', kind: DeclKind.field),
      isEmpty,
    );
  });

  test('重算：对齐产物 → 暂存持久化调轴并归零；换回别的档 → 恢复', () {
    final FunctionBody refresh = page.body('_refreshPrimarySubtitleAlignment');
    expect(
      countExpressions(
        refresh,
        '_applyPrimarySubtitleAlignment(_startPrimarySubtitleAlignmentCheck(source))',
      ),
      1,
    );
    final FunctionBody start = page.body('_startPrimarySubtitleAlignmentCheck');
    expect(
      countExpressions(start, 'VideoEpisodeTaskKind.subtitleAlignmentCheck'),
      1,
    );
    expect(countExpressions(start, 'isSubtitleAlignmentProduct(source)'), 1);
    final FunctionBody apply = page.body('_applyPrimarySubtitleAlignment');
    expect(countExpressions(apply, '!check.task.isCurrent'), 1);
    final IfStatement branch = nodesOf<IfStatement>(
      apply,
    ).singleWhere((IfStatement s) => s.expression.toSource() == 'aligned');
    expect(
      singleStatement(
        branch.thenStatement,
        '_delayBeforeAlignedSubtitleMs = _delayMs;',
      ).offset,
      lessThan(singleStatement(branch.thenStatement, '_delayMs = 0;').offset),
    );
    expect(
      hasAssignment(
        branch.elseStatement!,
        '_delayMs',
        '_delayBeforeAlignedSubtitleMs',
      ),
      isTrue,
    );
    expect(
      singleStatement(apply, '_controller?.setDelayMs(_delayMs);').offset,
      greaterThan(branch.end),
    );
  });

  test('首开 / 换集：应用调轴之前按本次选中的档重算', () {
    final FunctionBody load = page.body('_applyLoad');
    final Expression check = variableInitializerIn(load, 'alignmentCheck');
    expect(
      sameCode(
        check.toSource(),
        '_startPrimarySubtitleAlignmentCheck('
        '(restores?.primary.yieldsToUser ?? false ? null : externalSubtitlePath)'
        ' ?? _currentSubtitleSource)',
      ),
      isTrue,
    );
    final MethodInvocation open = callsNamed(load, 'load')
        .whereType<MethodInvocation>()
        .singleWhere(
          (MethodInvocation m) => receiverOf(m)?.toSource() == 'controller',
        );
    expect(open.parent, isA<AwaitExpression>());
    final Statement refresh = singleStatement(
      load,
      'await _applyPrimarySubtitleAlignment(alignmentCheck);',
    );
    expect(open.offset, greaterThan(check.end));
    expect(refresh.offset, greaterThan(open.end));
    expect(
      singleStatement(load, 'controller.setDelayMs(_delayMs);').offset,
      greaterThan(refresh.end),
    );

    // 按持久化值重设调轴前作废旧结论与在途检查。
    final FunctionBody init = page.body('_initVideo');
    final Statement audio = singleStatement(
      init,
      '_currentAudioTrackId = playbackRow?.audioTrackId;',
    );
    final Statement delay = singleStatement(
      init,
      '_delayMs = playbackRow?.delayMs ?? 0;',
    );
    for (final String code in <String>[
      '_primarySubtitleAligned = false;',
      '_episodeSlot.cancelTask(VideoEpisodeTaskKind.subtitleAlignmentCheck);',
    ]) {
      expect(
        singleStatement(init, code).offset,
        allOf(greaterThan(audio.end), lessThan(delay.offset)),
      );
    }
  });

  test('对齐产物生效期间的微调不落盘（不写系列级 / 本集）', () {
    final FunctionBody delay = page.body('_setDelayMs');
    final IfStatement gate = nodesOf<IfStatement>(delay).singleWhere(
      (IfStatement s) => s.expression.toSource() == '_primarySubtitleAligned',
    );
    expect(
      (gate.thenStatement as Block).statements.last,
      isA<ReturnStatement>(),
    );
    final Expression save = callsNamed(delay, 'savePrimaryDelay').single;
    expect(save.offset, greaterThan(gate.end));
    expect(
      sameCode(save.toSource(), 'driver.savePrimaryDelay(clamped, key)'),
      isTrue,
    );
  });

  test('手动入口：登记对齐产物后导入并重算；抽轨 / 确认后换了集就不落结果', () {
    final FunctionBody body = page.body('_alignSubtitleFileToEmbeddedTracks');
    final Expression save = callsNamed(
      body,
      'saveSubtitleAlignmentOriginal',
    ).single;
    expect(
      sameCode(
        save.toSource(),
        'saveSubtitleAlignmentOriginal(original: bytes, aligned: aligned)',
      ),
      isTrue,
    );
    final Expression imported = callsNamed(
      body,
      '_importSubtitleVariant',
    ).single;
    final Expression refresh = callsNamed(
      body,
      '_refreshPrimarySubtitleAlignment',
    ).single;
    expect(imported.offset, greaterThan(save.end));
    expect(refresh.offset, greaterThan(imported.end));
    expect(
      refresh.toSource(),
      '_refreshPrimarySubtitleAlignment(_currentSubtitleSource)',
    );
    expect(
      statementsMatching(body, 'if (!_stillOnVideo(videoPath)) return;').length,
      greaterThanOrEqualTo(3),
    );
  });

  test('确认弹窗：guardOverlay + showAppDialog，不裸调 showDialog', () {
    final FunctionBody body = page.body('_confirmReferenceSync');
    final MethodInvocation guard =
        callsNamed(body, 'guardOverlay').single as MethodInvocation;
    expect(receiverOf(guard)?.toSource(), '_focusOwnership');
    final MethodInvocation dialog =
        callsNamed(guard, 'showAppDialog').single as MethodInvocation;
    expect(dialog.typeArguments?.toSource(), '<bool>');
    expect(callsNamed(body, 'showDialog'), isEmpty);
  });
}
