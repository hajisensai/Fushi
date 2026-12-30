import 'package:analyzer/dart/ast/ast.dart' show IfStatement;
import '../helpers/dart_decl_ast.dart';
import 'package:test/test.dart';

import 'reader_fushi_page_source_corpus.dart';

void main() {
  // BUG-285 (TODO-375) regression guard: _persistPosition must pass null (not a
  // raw -1) when the WebView snapshot has no exact char offset, so a transient
  // -1 during reflow / vertical edge sampling does NOT clobber the precise
  // same-section anchor. Clobbering it degrades restore + cross-chapter audio
  // follow back to chapter-start granularity (symptom 1: "音频跟随只能到章节").
  // ReaderProgressStore.save owns the same-section-keep / cross-section-clear
  // decision when charOffset is null.
  test('position save preserves the precise same-section anchor when the '
      'current char offset is unavailable (-1 → null, not raw -1)', () {
    final String persist = DartSource.files(
      readerFushiPageFiles(),
    ).bodyCode('_persistPosition');
    expect(
      persist,
      contains('readerPositionSaveArgs(progress: progress'),
      reason:
          '_persistPosition 必须经 readerPositionSaveArgs 归一化落库参数——'
          '绕开它手写 charOffset 正是 BUG-285 的回归入口。',
    );
    expect(
      persist,
      contains('charAnchor: _charAnchorOf(saveArgs.charOffset)'),
      reason: '会话提交的精确锚必须来自纯函数结果（-1 已映射 null → unmeasured）。',
    );
    expect(
      persist,
      isNot(contains('_charAnchorOf(charOffset)')),
      reason: '原始 charOffset（可能是 -1）不得直接当精确锚提交——BUG-285 的回归入口。',
    );
    expect(
      persist,
      isNot(contains('charOffset: charOffset,')),
      reason:
          'Passing the raw charOffset (which may be -1) overwrites the '
          'precise same-section anchor and is exactly the BUG-285 regression.',
    );
  });

  test(
    'continuous paginate refreshes progress after a successful JS scroll',
    () {
      final DartSource reader = DartSource.files(readerFushiPageFiles());
      final IfStatement branch = nodesOf<IfStatement>(reader.body('_paginate'))
          .singleWhere(
            (IfStatement node) => sameCode(
              node.expression.toSource(),
              '_settings?.isContinuousMode == true',
            ),
          );
      final String continuousBranch = reader.code(branch.thenStatement);
      expect(
        continuousBranch,
        contains('await _refreshProgress();'),
        reason:
            'Continuous-mode programmatic page turns must update the cached '
            'reader position immediately, not wait for a later scroll debounce.',
      );
      expect(
        continuousBranch,
        contains('await _caretReanchor(direction);'),
        reason: 'Caret reanchor should remain after the position refresh.',
      );
    },
  );
}
