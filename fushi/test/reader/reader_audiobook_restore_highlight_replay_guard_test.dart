import 'package:analyzer/dart/ast/ast.dart' show IfStatement;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource reader = DartSource.file(
    'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
  );
  final DartSource controller = DartSource.file(
    '../packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart',
  );

  test(
    'section restore completion replays unchanged current cue highlight',
    () {
      final String restore = controller.bodyCode(
        'notifySectionRestoreCompleted',
      );
      expect(
        restore,
        contains('tick(_facts.positionMs, forceNotify: success)'),
        reason:
            'after reader restore, the same current cue must notify again so '
            'the WebView can replay highlight after cue maps are rebuilt',
      );

      final String update = controller.bodyCode('tick');
      final int sameCueIndex = update.indexOf(
        'if (chapterIdx == _currentCueIndex)',
      );
      final int forceNotifyIndex = update.indexOf(
        'if (forceNotify)',
        sameCueIndex,
      );
      final int returnIndex = update.indexOf('return;', sameCueIndex);
      expect(sameCueIndex, isNonNegative);
      expect(forceNotifyIndex, greaterThan(sameCueIndex));
      expect(
        forceNotifyIndex,
        lessThan(returnIndex),
        reason:
            'same-cue restore replay must happen before the unchanged-cue '
            'early return',
      );
      final int notify = update.indexOf(
        '_notifyCueListeners()',
        forceNotifyIndex,
      );
      expect(notify, greaterThan(forceNotifyIndex));
      expect(notify, lessThan(returnIndex));
    },
  );

  test('follow audio controls reveal only, not whether cue is highlighted', () {
    final String onCueChanged = reader.bodyCode('_onCueChanged');

    expect(onCueChanged, contains('controller.revealDecision'));
    // TODO-724：highlight 调用从单行扩成多行并新增 pauseEnabled(imagePauseSec>0) 形参，
    // 但「follow audio 只控制 reveal、不门控 highlight 调用本身」的契约不变——
    // highlight 仍以 `cue: cue` + `reveal: reveal` 无条件调用。守卫改断言这两个具名实参
    // 同时出现在 highlight( 调用里，不再钉死单行字面量。
    // _onCueChanged 里有多处 AudiobookBridge.highlight(（跨章清空高亮的裸调用在前），
    // 真正带 cue 的逐句高亮调用在最后——用 lastIndexOf 定位它。
    final int hlIndex = onCueChanged.lastIndexOf('AudiobookBridge.highlight(');
    expect(
      hlIndex,
      isNonNegative,
      reason:
          'highlight must be called even when follow audio makes reveal '
          'false',
    );
    final String hlCall = reader.code(
      callsNamed(
        reader.body('_onCueChanged'),
        'highlight',
      ).lastWhere((c) => c.toSource().startsWith('AudiobookBridge.highlight(')),
    );
    expect(hlCall, contains('cue: cue'), reason: 'highlight 仍须传当前 cue');
    expect(
      hlCall,
      contains('reveal: reveal'),
      reason: 'reveal 由这次通知的 RevealDecision 决定，仍透传给 highlight',
    );
    expect(
      onCueChanged,
      isNot(
        contains(
          'if (controller.shouldRevealCurrentCue) {\n'
          '      AudiobookBridge.highlight',
        ),
      ),
      reason: 'follow audio must not gate the highlight call itself',
    );
  });

  test('TODO-718：cue 位置只在 reveal（权威驱动视图）时覆盖落库阅读位置，被动高亮不覆盖', () {
    // 真因：_onCueChanged 结尾**无条件** _syncPositionFromCurrentCue()，重开 / 暂停态把当前
    // cue 高亮上去（reveal=false）也会把恢复好的滚动位置覆盖成暂停中的音频 cue 位置（真机：
    // restore=244 被 cue ns=995 覆盖成 440、charOffset 退化成 -1）→ 每次重开回到那条固定 cue。
    final scope = reader.body('_onCueChanged');
    final highlight = callsNamed(
      scope,
      'highlight',
    ).lastWhere((c) => c.toSource().startsWith('AudiobookBridge.highlight('));
    final sync = callsNamed(scope, '_syncPositionFromCurrentCue').single;
    expect(sync.offset, greaterThan(highlight.end));
    expect(
      nodesOf<IfStatement>(scope).any(
        (guard) =>
            guard.offset > highlight.end &&
            guard.expression.toSource() == 'reveal' &&
            guard.thenStatement.offset <= sync.offset &&
            guard.thenStatement.end >= sync.end,
      ),
      isTrue,
      reason: '仅 reveal 时允许同步阅读位置',
    );
  });
}
