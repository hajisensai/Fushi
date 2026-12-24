import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_anki/src/fushi_card_template_history.dart';

/// 挖空卡（`IsClozeCard`）在导出给 Anki 的 Fushi 卡片模板里：正面只有挖空的例句、不出单词卡，
/// 提示折叠；内置题面区块升级后，冻住的旧版题面区块仍被认作内置区块（原生照样按卡型画）。
void main() {
  Map<String, String> fields(Map<String, String> extra) => <String, String>{
    for (final String f in FushiCardNoteType.fields) f: '',
    'Term': 'キャッチ',
    'Sentence': 'アタシが<b>キャッチ</b>。また<b>キャッチ</b>。',
    'SentenceAudio': '[sound:s.mp3]',
    'Hint': '受け止める',
    ...extra,
  };

  String front(Map<String, String> f) => renderAnkiCard(
    questionTemplate: kFushiCardFrontTemplate,
    answerTemplate: kFushiCardBackTemplate,
    noteFields: f,
    cardOrd: 0,
    isCloze: false,
  ).question;

  /// 去掉脚本（脚本里有类名字面量）后的正面 HTML。
  String body(String html) =>
      html.replaceAll(RegExp(r'<script>[\s\S]*?</script>'), '');

  test('挖空卡：正面只有挖空的例句，目标词只在被遮住的 <b> 里，没有单词卡 / 音频', () {
    final String html = body(
      front(fields(<String, String>{'IsClozeCard': 'x'})),
    );
    expect(html, contains('fc-front-cloze'));
    expect(html, contains('fc-front-sentence fc-front-sentence--masked'));
    expect(html, isNot(contains('fc-front-term')));
    expect(html, isNot(contains('fc-click')));
    expect(html, isNot(contains('fc-front-audio')));
    expect(html, isNot(contains('[sound:')));
    // 答案文字只出现在挖空的 <b> 里（样式遮住、脚本清掉）。
    final String unmasked = html.replaceAll(RegExp(r'<b>[^<]*</b>'), '');
    expect(unmasked, isNot(contains('キャッチ')));
    expect(RegExp(r'<b>キャッチ</b>').allMatches(html), hasLength(2));
  });

  test('IsClozeCard 不误触单词卡：都为空 = 单词卡；其它卡型不出挖空', () {
    final String word = body(front(fields(const <String, String>{})));
    expect(word, contains('fc-front-term'));
    expect(word, isNot(contains('fc-front-cloze')));
    for (final String flag in <String>[
      'IsSentenceCard',
      'IsWordAndSentenceCard',
      'IsClickCard',
      'IsAudioCard',
    ]) {
      final String html = body(front(fields(<String, String>{flag: 'x'})));
      expect(html, isNot(contains('fc-front-cloze')), reason: flag);
    }
    // 空白算关（与 `{{#字段}}` 同义）。
    expect(
      body(front(fields(<String, String>{'IsClozeCard': ''}))),
      contains('fc-front-term'),
    );
  });

  test('提示在挖空卡上折叠：脚本按 .fc-front-cloze 折叠、点一下 / Enter 揭示，样式有折叠态', () {
    expect(kFushiCardFrontTemplate, contains('fc-hint--folded'));
    expect(
      kFushiCardFrontTemplate,
      contains('querySelector(".fc-front-cloze")'),
    );
    expect(kFushiCardFrontTemplate, contains('"Enter"'));
    expect(kFushiCardStylingCss, contains('.fc-hint--folded::before'));
    expect(kFushiCardStylingCss, contains('--fushi-srs-label-show-hint'));
    // 提示区块本身不变（区块原文没动，冻住的旧模板里的提示区块照常认）。
    final String html = front(fields(<String, String>{'IsClozeCard': 'x'}));
    expect(html, contains('<div class="fc-hint" data-fc-block="hint">'));
  });

  test('折叠态字号为 0，提示的宽度不能用随字号走的单位（BUG-6342：标签被挤成竖排）', () {
    String rule(String selector) => RegExp(
      '^${RegExp.escape(selector)} \\{([^}]*)\\}',
      multiLine: true,
    ).firstMatch(kFushiCardStylingCss)!.group(1)!;
    expect(rule('.fc-hint--folded'), contains('font-size: 0;'));
    final Iterable<String> widths = RegExp(
      r'(?:max-|min-)?width:\s*([^;]+);',
    ).allMatches(rule('.fc-hint')).map((RegExpMatch m) => m.group(1)!);
    expect(widths, isNotEmpty);
    for (final String w in widths) {
      expect(w, isNot(matches(RegExp(r'\d(?:em|ex|ch|ic|lh)\b'))), reason: w);
    }
  });

  group('冻住的旧版内置区块', () {
    final String current = fushiCardItemSnippet(
      FushiCardBlockItem(FushiCardFrontBlock.prompt),
    );
    final List<String> oldPrompts = <String>[
      for (final FushiCardBlockSnippet x in kFushiCardHistoricBlockSnippets)
        if (x.side == FushiCardSide.front &&
            x.block == 'prompt' &&
            x.snippet != current)
          x.snippet,
    ];

    test('登记表里有加挖空卡之前的题面区块，且当前区块原文也已登记', () {
      expect(oldPrompts, isNotEmpty);
      expect(oldPrompts.first, isNot(contains('IsClozeCard')));
      expect(
        kFushiCardHistoricBlockSnippets.any(
          (FushiCardBlockSnippet x) =>
              x.side == FushiCardSide.front &&
              x.block == 'prompt' &&
              x.snippet == current,
        ),
        isTrue,
        reason:
            '改了内置区块没登记：在 packages/fushi_anki 下跑 '
            'dart run tool/gen_fushi_card_template_history.dart',
      );
    });

    test('旧题面区块（含关掉音调的选项）读成内置题面区块，不落成 HTML 区块', () {
      final String frozen = kFushiCardFrontTemplate.replaceFirst(
        current,
        oldPrompts.first,
      );
      expect(frozen, isNot(kFushiCardFrontTemplate));
      expect(fushiCardFrontLayoutOf(frozen), kFushiCardDefaultFrontItems);

      // 带选项的旧区块：按旧原文套同样的选项后逐字一致。
      final FushiCardBlockItem noPitch = FushiCardBlockItem(
        FushiCardFrontBlock.prompt,
        options: const <String, String>{kFushiOptPitch: '0'},
      );
      const String pitch =
          '<div class="fc-front-pitch">{{PitchPosition}}</div>';
      final String oldNoPitch = oldPrompts.first
          .replaceAll(pitch, '')
          .replaceFirst(
            'data-fc-block="prompt"',
            'data-fc-block="prompt" data-fc-opt-pitch="0"',
          );
      final String frozenNoPitch =
          fushiCardTemplateFor(FushiCardSide.front, <FushiCardItem>[
            FushiCardBlockItem(FushiCardFrontBlock.frequency),
            noPitch,
            FushiCardBlockItem(FushiCardFrontBlock.hint),
          ]).replaceFirst(fushiCardItemSnippet(noPitch), oldNoPitch);
      expect(frozenNoPitch, contains(oldNoPitch));
      expect(fushiCardFrontLayoutOf(frozenNoPitch), <FushiCardItem>[
        FushiCardBlockItem(FushiCardFrontBlock.frequency),
        noPitch,
        FushiCardBlockItem(FushiCardFrontBlock.hint),
      ]);
    });

    test('手改过的题面区块照旧落成 HTML 区块', () {
      final String edited = kFushiCardFrontTemplate.replaceFirst(
        current,
        oldPrompts.first.replaceFirst('fc-front-term', 'fc-front-term mine'),
      );
      final List<FushiCardItem>? layout = fushiCardFrontLayoutOf(edited);
      expect(layout, isNotNull);
      expect(layout![1], isA<FushiCardHtmlItem>());
    });
  });
}
