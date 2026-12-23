import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

/// TODO-1278 守卫：有声书片段导出误报「跨章或跨音频文件」。
///
/// 根因：导出侧的音频位置锚点（[_currentSentenceAudioRange] /
/// [_buildAudiobookClipPlan]）此前只读句级 span，丢掉了收藏 / 制卡历史 / lookup /
/// chrome 都在用的「句范围 ?? 选区范围」回退。句级 span 偶发缺失（拖选跨 block / ruby /
/// 图片相邻节点未进归一化索引 → JS `sentenceNormalizedOffset` 为 null）时，导出独自失去
/// 位置锚点 → 对同章 gap word 解析出 null 区间 → 被归成 `unsupportedRange` → 弹「跨章或
/// 跨音频文件」误导 toast。
///
/// 修复：两处锚点都改走单一真相源（G6 起是 `ReaderSelectionController.matchableSpan`，
/// 内含选区级回退），与其余消费者归一。本守卫钉住这条不变量：两个导出锚点不得再裸读
/// 句范围，必须经 `_selection.matchableSpan`；且 `matchableSpan` 必须保留选区级回退。
/// 回退任一处即变红。
void main() {
  String libFile(String relative) =>
      File(relative).readAsStringSync().replaceAll('\r\n', '\n');

  group(
    'export-clip audio anchor shares the sentence?selection span fallback',
    () {
      late String audiobookPart;
      late String selectionController;

      setUpAll(() {
        audiobookPart = libFile(
          'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
        );
        selectionController = libFile(
          'lib/src/pages/implementations/reader_fushi/controllers/reader_selection_controller.dart',
        );
      });

      test(
        'matchableSpan is defined and keeps the selection-range fallback',
        () {
          final String body = methodBody(
            selectionController,
            '({int offset, int length})? get matchableSpan {',
          );
          // BUG-2333 起这里用的是**音频匹配坐标**（matchable）而不是学习单位范围：
          // 学习单位不能拿去和字幕的 normCharStart/End 比，那是这轮修的坐标混用。
          // 不变式没变（TODO-1278：句级优先、缺失时回退选区级，否则导出误报跨章），
          // 所以钉的是这个**次序**加上「用的是 matchable 那套」。
          final int sentenceIdx = body.indexOf('_matchableSentenceRange');
          final int selectionIdx = body.indexOf('_matchableSelectionRange');
          expect(
            sentenceIdx,
            greaterThanOrEqualTo(0),
            reason: 'matchableSpan 必须先取句级 span _matchableSentenceRange。',
          );
          expect(
            selectionIdx,
            greaterThan(sentenceIdx),
            reason:
                'matchableSpan 必须回退到选区级 span '
                '_matchableSelectionRange，且排在句级之后 '
                '(TODO-1278：否则句级 span 缺失时导出误报跨章)。',
          );
          // 不得回到学习单位坐标——音频裁片段拿它去比字幕偏移就是 BUG-2333 本体。
          expect(
            RegExp(r'(?<![A-Za-z])_(sentence|selection)Range').hasMatch(body),
            isFalse,
            reason: '音频 span 只能用 matchable 坐标，不能混用学习单位范围',
          );
        },
      );

      test('_currentSentenceAudioRange anchors via matchableSpan, not the raw '
          'sentence range', () {
        final String body = methodBody(
          audiobookPart,
          'AudioPlaybackRange? _currentSentenceAudioRange(',
        );
        expect(
          body.contains('_selection.matchableSpan'),
          isTrue,
          reason: '导出 / 制卡音频区间必须经 _selection.matchableSpan 取锚点。',
        );
        expect(
          body.contains('sentenceRange'),
          isFalse,
          reason: '不得再裸读句范围（会丢选区级回退，TODO-1278 回归）。',
        );
      });

      test('BUG-6393: 歌词页拖选的导出只认选中的行', () {
        expect(
          methodBody(audiobookPart, '_buildAudiobookClipPlan({'),
          contains('singleFileCueSpan(lyricsSelection.cues)'),
        );
        expect(
          methodBody(audiobookPart, 'void _exportAudiobookClip() {'),
          contains('_selection.lyricsSelection != null ||'),
          reason: '解析不出时必须拒绝，不能回落当前句。',
        );
      });

      test('_buildAudiobookClipPlan anchors via matchableSpan, not the raw '
          'sentence range', () {
        // BUG-1320：构造器返回类型改成记录 ({plan, range})，签名不再以 `(` 结尾；
        // 改用共享 methodBody（会跳过命名参数表）。`_buildAudiobookClipPlan({` 只匹配
        // 定义，调用点是 `_buildAudiobookClipPlan(audioFileCount:`，不会撞。
        final String body = methodBody(
          audiobookPart,
          '_buildAudiobookClipPlan({',
        );
        expect(
          body.contains('_selection.matchableSpan'),
          isTrue,
          reason: '动态多句计划的 span 定位必须经 _selection.matchableSpan 取锚点。',
        );
        expect(
          body.contains('sentenceRange'),
          isFalse,
          reason: '不得再裸读句范围（会丢选区级回退，TODO-1278 回归）。',
        );
      });
    },
  );
}
