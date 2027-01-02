// #6353（拍板台 rf--UcsGta）全入口高级制卡句子分区守卫：
// 有上下文句子的入口（小说、视频、远端视频、音乐有/无时间歌词、Galgame 台词页、
// PDF 阅读器、网页视频页、应用外抓取上下文查词）都接入 [AdvancedMiningSentenceSection]；
// 没有上下文的入口（手输查词、单行无邻居、SRS 卡片查词、悬浮歌词单句宿主）不显示句子分区。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/captured_context_sentences.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';

import '../../helpers/source_guard.dart';

void main() {
  group('contextFromOrderedLines', () {
    test('按有序行列表切分前后句并跳过空行，配合 capturedContextSentenceSection 加减前后句', () async {
      final CapturedSentenceContext? ctx = contextFromOrderedLines(
        lines: const <String>['第一行', '   ', '第二行', '当前台词', '', '下一句', '最后一句'],
        currentIndex: 3,
      );
      expect(ctx, isNotNull);
      expect(ctx!.hasNeighbours, isTrue);
      expect(ctx.before, <String>['第一行', '第二行']);
      expect(ctx.current, '当前台词');
      expect(ctx.after, <String>['下一句', '最后一句']);

      final MiningSentenceDraft draft = MiningSentenceDraft();
      final AdvancedMiningSentenceSection section =
          capturedContextSentenceSection(draft: draft, context: ctx);
      expect(await section.setContext(1, 2), 3);
      expect(draft.composeText(ctx.current), '第二行\n当前台词\n下一句\n最后一句');
    });

    test('单行无邻居时 hasNeighbours 为 false；越界或当前行为空返回 null', () {
      final CapturedSentenceContext? single = contextFromOrderedLines(
        lines: const <String>['  ', '唯一一句', ''],
        currentIndex: 1,
      );
      expect(single, isNotNull);
      expect(single!.hasNeighbours, isFalse);

      expect(
        contextFromOrderedLines(lines: const <String>['a'], currentIndex: -1),
        isNull,
      );
      expect(
        contextFromOrderedLines(lines: const <String>['a'], currentIndex: 1),
        isNull,
      );
      expect(
        contextFromOrderedLines(lines: const <String>['  '], currentIndex: 0),
        isNull,
      );
    });
  });

  test('texthooker 台词页：高级制卡接入前后句分区，制卡提交冻结草稿', () {
    final String src = File(
      'lib/src/pages/implementations/texthooker_page.dart',
    ).readAsStringSync();
    final String buildBody = compactCode(
      maskComments(
        methodBody(
          src,
          'Future<AdvancedMiningSections> buildAdvancedMiningSections(',
        ),
      ),
    );
    expect(
      buildBody,
      contains('sentence:'),
      reason: 'texthooker 有历史台词上下文，必须接入句子分区',
    );
    expect(
      buildBody,
      contains('capturedContextSentenceSection('),
      reason: 'texthooker 句子分区应复用 capturedContextSentenceSection',
    );
    final String captureBody = compactCode(
      maskComments(methodBody(src, '_GameMiningInputs _captureMiningInputs(')),
    );
    expect(
      captureBody,
      contains('_miningDraft.composeText('),
      reason: 'texthooker 制卡提交必须冻结草稿合成后的句子',
    );
  });

  test('PDF 阅读器：高级制卡接入前后句分区，无邻居时不显示', () {
    final String src = File(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    ).readAsStringSync();
    final String buildBody = compactCode(
      maskComments(
        methodBody(
          src,
          'Future<AdvancedMiningSections> buildAdvancedMiningSections(',
        ),
      ),
    );
    expect(buildBody, contains('sentence:'));
    expect(buildBody, contains('hasNeighbours'));
    expect(buildBody, contains('capturedContextSentenceSection('));
    final String captureBody = compactCode(
      maskComments(methodBody(src, '_PdfMiningInputs _captureMiningInputs(')),
    );
    expect(captureBody, contains('_miningDraft.composeText('));
  });

  test('网页视频页：高级制卡接入字幕前后句分区，不再传空草稿', () {
    final String src = File(
      'lib/src/pages/implementations/web_video_fushi_page.dart',
    ).readAsStringSync();
    final String buildBody = compactCode(
      maskComments(
        methodBody(
          src,
          'Future<AdvancedMiningSections> buildAdvancedMiningSections(',
        ),
      ),
    );
    expect(buildBody, contains('sentence:'));
    expect(buildBody, contains('AdvancedMiningSentenceSection('));
    final String snapshotBody = compactCode(
      maskComments(methodBody(src, 'WebVideoMineSnapshot _localMineSnapshot(')),
    );
    expect(
      snapshotBody,
      contains('draft:_miningDraft'),
      reason: '网页视频制卡必须使用本页草稿，不能硬编码空 MiningSentenceDraft()',
    );
    expect(snapshotBody, isNot(contains('draft:MiningSentenceDraft()')));
  });

  test('音乐页：无时间歌词（_lookupWindow == null）也提供句子分区，只有单行无邻居时不给', () {
    final String src = File(
      'lib/src/pages/implementations/music/music_lyrics_page.dart',
    ).readAsStringSync();
    final String buildBody = compactCode(
      maskComments(
        methodBody(
          src,
          'Future<AdvancedMiningSections> buildAdvancedMiningSections(',
        ),
      ),
    );
    expect(
      buildBody,
      isNot(
        contains(
          'if(item==null||_lookupWindow==null){returnAdvancedMiningSections.none;}',
        ),
      ),
      reason: '无时间歌词 _lookupWindow 为空，不能因此直接跳过句子分区',
    );
    expect(buildBody, contains('sentence:'));
    expect(buildBody, contains('audio:'));
  });

  test('无上下文入口不显示句子分区：手输查词、SRS 卡片查词、悬浮歌词单句宿主', () {
    final String home = compactCode(
      maskComments(
        methodBody(
          File(
            'lib/src/pages/implementations/home_dictionary_page.dart',
          ).readAsStringSync(),
          'AdvancedMiningSentenceSection? _capturedSentenceSection(',
        ),
      ),
    );
    expect(
      home,
      contains('if(context==null||!context.hasNeighbours)returnnull;'),
      reason: '手输查词 / 无前后句上下文时不显示句子分区',
    );

    final String srs = File(
      'lib/src/pages/implementations/srs/srs_card_lookup.dart',
    ).readAsStringSync();
    expect(srs, isNot(contains('AdvancedMiningSentenceSection(')));

    final String floating = File(
      'lib/src/media/audiobook/floating_lyric_lookup_host.dart',
    ).readAsStringSync();
    expect(floating, isNot(contains('AdvancedMiningSentenceSection(')));
  });
}
