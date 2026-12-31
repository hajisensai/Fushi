import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// TODO-393「查词窗口句子上下文制卡」(视频车道) 接线守卫。
///
/// 视频页用 [DictionaryPageMixin]（非 reader 的 base_source_page），其查词浮层在 mixin
/// 的 [DictionaryPageMixin.buildNestedPopupLayer] 构造。media_kit + 原生 WebView 无法在
/// 无头 widget 测试里驱动，故用源码扫描钉死「上 N 句 / 下 N 句」上下文 → 制卡合并 →
/// 换词/制卡清空 三段接线。草稿合并/join 的纯逻辑已由
/// test/media/audiobook/mining_sentence_draft_test.dart 全覆盖，这里只验「接线」。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String hook = 'onSetSentenceContextToDraft';

  test('mixin exposes an overridable set-context hook and forwards it', () {
    final DartSource dictionary = DartSource.file(
      'lib/src/pages/implementations/dictionary_page_mixin.dart',
    );
    expect(
      callsNamed(
        dictionary.body('buildNestedPopupLayer'),
        '_buildNestedPopupLayerFor',
      ),
      hasLength(1),
    );
    expect(dictionary.arrowExpression(hook), isA<NullLiteral>());
    expect(
      namedArgumentIn(
        dictionary.body('_buildNestedPopupLayerFor'),
        'onSetSentenceContext',
      ).toSource(),
      hook,
    );
  });

  group('video_fushi_page', () {
    test('video opts into the draft and reuses the shared draft model', () {
      expect(
        page.units.first.directives.whereType<ImportDirective>().map(
          (ImportDirective d) => d.uri.stringValue,
        ),
        contains(
          'package:fushi/src/media/audiobook/mining_sentence_draft.dart',
        ),
      );
      expect(
        sameCode(
          page.declarationCode('_miningDraft'),
          'final MiningSentenceDraft _miningDraft = MiningSentenceDraft();',
        ),
        isTrue,
      );
      expect(
        page.arrowExpression(hook).toSource(),
        '_setSentenceContextToDraft',
      );
    });

    test('set-context takes prev/next cues around the lookup cue', () {
      final String set = page.body('_setSentenceContextToDraft').toSource();
      expect(set, contains('_lastLookupCue'));
      // BUG-1592：上下文取「锚点所属字幕流」而非硬编码主流 controller.cues——
      // 副字幕上查词时锚点不在主流里，indexOf 恒 -1 会让上下 N 句静默失效。
      expect(set, contains('controller.cueStreamOwning(anchor)'));
      expect(set, contains('_miningDraft.setContext('));
      expect(set, contains('return _miningDraft.length;'));
      // 视频所有 cue 同属一个视频文件 → audioFileIndex 恒 0（合并恒成功取 min/max）。
      final String cueRange = page.body('_cueRange').toSource();
      expect(cueRange, contains('audioFileIndex: 0'));
    });

    test('mining merges draft + current for both text and range', () {
      final String resolve = page.body('_resolveVideoMiningRange').toSource();
      // 文本合并：草稿上下文句 + 当前查词句。
      // 取句收口在 resolveVideoMiningText（聊天 / 字幕来源都由它判，见
      // video_mining_text_test.dart），草稿与查词句都要交给它。
      expect(resolve, contains('_videoMiningText('));
      final FunctionBody text = page.body('_videoMiningText');
      expect(
        namedArgumentIn(text, 'lookupSentence').toSource(),
        '_lastLookupSentence',
      );
      expect(namedArgumentIn(text, 'draft').toSource(), '_miningDraft');
      // 区间合并：草稿区间 + 当前 cue 区间 → 首句起→末句止。
      expect(resolve, contains('_miningDraft.composeAudioRange('));
      // 字幕列表多选（TODO-102）已整条移除：解析里不得再有第二条分支。
      expect(resolve, isNot(contains('usedSelectedCue')));
      expect(resolve, isNot(contains('_selectedMiningCueForCard')));
    });

    void expectClearIn(String method, String condition) {
      final IfStatement branch = nodesOf<IfStatement>(page.body(method))
          .singleWhere(
            (IfStatement node) =>
                node.expression.toSource() == condition &&
                node.thenStatement is Block,
          );
      expect(
        hasStatement(branch.thenStatement, '_miningDraft.clear();'),
        isTrue,
        reason: '$method 应在 $condition 分支清空草稿',
      );
    }

    test('mining clears the draft on queue acceptance and direct success', () {
      expect(
        callsNamed(page.body('_onMineEntryImpl'), 'mineEntry'),
        hasLength(1),
      );
      expect(
        callsNamed(
          page.body('mineEntry', owner: '_PlayerVideoPlaybackDriver'),
          '_mineFromPlayerMedia',
        ),
        hasLength(1),
      );
      expectClearIn('_mineFromPlayerMedia', 'result.queued');
      expectClearIn('_mineFromPlayerMedia', 'result.ankiConnect');
    });

    test(
      'a new lookup discards the previous word context before opening the popup',
      () {
        final FunctionBody lookup = page.body('_lookupAt');
        final Statement update = singleStatement(
          lookup,
          '_lastLookupSentence = sentence;',
        );
        final Statement clear = singleStatement(lookup, '_beginLookupDraft();');
        // 清空（锁定的留着、换了集连锁一起丢）都在 _beginLookupDraft 里。
        final FunctionBody begin = page.body('_beginLookupDraft');
        singleStatement(begin, '_miningDraft.clear();');
        singleStatement(begin, '_miningDraft.reset();');
        final AwaitExpression popup = nodesOf<AwaitExpression>(lookup)
            .singleWhere(
              (AwaitExpression node) =>
                  node.expression is MethodInvocation &&
                  (node.expression as MethodInvocation).methodName.name ==
                      'pushNestedPopup',
            );
        expect(clear.offset, greaterThan(update.end));
        expect(clear.end, lessThan(popup.offset));
      },
    );

    test('closing the whole popup stack discards an un-mined draft', () {
      expectClearIn('_popNestedPopupAt', 'stackEmpty');
    });
  });
}
