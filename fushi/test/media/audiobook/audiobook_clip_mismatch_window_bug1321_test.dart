import 'package:flutter_test/flutter_test.dart';
import 'package:analyzer/dart/ast/ast.dart';

import '../../helpers/source_guard.dart';
import '../../helpers/dart_decl_ast.dart';

/// BUG-1321：字幕对齐文本与 EPUB 真实选区不一致（ruby/措辞/空白差异，长选区几乎必现）
/// 时，`_buildAudiobookClipPlan` 曾直接丢弃整个计划——连同**整段音频窗**一起丢。静态
/// 回退于是退回 currentSentence 单句锚，产出「全文卡片 + 只有第一句声音」。
///
/// 修复契约（结构守卫，锚在真实源码上）：
/// ① 计划构建器在文本不一致时**保留计划**，不再 return null；
/// ② 调度方不因文本不一致丢计划，整段窗口通过 sentenceRange 进入裁剪范围；
/// ③ 拍板 GQoBc2cIjq（选 b）取代 BUG-968「不一致只渲选区」：不一致时画面照样显示
///    整段 cue 文本 + 逐句高亮（与音频一致），选区以 selectionEmphasis 强调。
void main() {
  final DartSource part = DartSource.file(
    'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
  );
  final DartSource pipeline = DartSource.file(
    'lib/src/media/audiobook/audiobook_clip_pipeline.dart',
  );

  test(
    'plan builder keeps the plan (and its audio window) on text mismatch',
    () {
      final FunctionBody body = pipeline.body('buildAudiobookClipPlan');
      final Expression match = callsNamed(
        body,
        'audiobookClipSelectionEmphasis',
      ).single;
      expect(
        nodesOf<ReturnStatement>(body).any(
          (ReturnStatement r) =>
              r.offset > match.offset && r.expression is NullLiteral,
        ),
        isFalse,
        reason: '文本不一致时丢弃整个计划会把长选区音频塌缩成单句（BUG-1321 根因）',
      );
      // 定位结果必须作为 selectionEmphasis 进入计划。
      expect(
        namedArgumentNodes(body, 'selectionEmphasis').any(
          (Expression arg) =>
              arg.offset > match.offset &&
              arg.toSource() == 'selectionEmphasis',
        ),
        isTrue,
      );
    },
  );

  test(
    'dispatcher keeps the dynamic plan on mismatch, with the full window',
    () {
      final String body = part.bodyCode('_exportAudiobookClip');
      // 拍板 GQoBc2cIjq：文本不一致不再把画面降级成静态选区卡（那会产出「一句静态字
      // + 多句声音」）。调度方不得再按文本一致性丢计划。
      expect(
        body.contains('cueTextMatches'),
        isFalse,
        reason: '不一致时画面必须显示整段 cue 文本，与音频一致（拍板 GQoBc2cIjq）',
      );
      // 窗口来源不回退：sentenceRange 必须取计划算出的整段窗口，只有计划**真的没窗口**
      // 时才回落单句锚。BUG-1320 之后窗口由 clipPlan.range 直接给出（超上限时 plan 为空
      // 但窗口仍有效），不再从 dynamicPlan.global* 反推。
      expect(
        containsCodeLine(body, 'clipPlan.range ??') &&
            containsCodeLine(
              body,
              '(hasNativeSelection ? null : _currentSentenceAudioRange())',
            ),
        isTrue,
        reason:
            'BUG-1321/BUG-1320：整段窗口必须来自多句计划；无条件回落单句锚会把长选区'
            '音频塌缩成一句，或把「太长」洗成「可导出」',
      );
    },
  );

  test('plan model carries the selectionEmphasis contract field', () {
    final String classBody = pipeline.typeCode('AudiobookClipPlan');
    expect(
      classBody,
      contains('final List<List<Uint8List>> imagesByCueIndex;'),
    );
    expect(
      classBody,
      contains('final List<AudiobookClipEmphasisRange?> selectionEmphasis;'),
    );
    expect(classBody.contains('cueTextMatches'), isFalse);
  });
}
