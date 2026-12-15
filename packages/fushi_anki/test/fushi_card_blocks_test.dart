import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki_core.dart';

/// 区块 → 字段映射是原生渲染与导出模板的单一真相源：钉死两边显示同一组字段、同一顺序。
void main() {
  final RegExp ref = RegExp(r'\{\{[#^/]?(?:[a-z]+:)?([A-Za-z]+)\}\}');

  int firstRef(String field) {
    for (final RegExpMatch m in ref.allMatches(kFushiCardBackTemplate)) {
      if (m.group(1) == field) return m.start;
    }
    return -1;
  }

  test('every block field is referenced by the back template', () {
    for (final FushiCardBlock b in kFushiCardBackBlocks) {
      for (final String f in b.fields) {
        expect(firstRef(f), isNonNegative, reason: '${b.name}.$f');
      }
    }
  });

  test('blocks appear in the back template in mapping order', () {
    int previous = -1;
    for (final FushiCardBlock b in kFushiCardBackBlocks) {
      final int start = b.fields
          .map(firstRef)
          .reduce((int a, int c) => a < c ? a : c);
      expect(start, greaterThan(previous), reason: b.name);
      previous = start;
    }
  });

  test('blocks + switch + aux fields cover the note type exactly once', () {
    final List<String> all = <String>[
      for (final FushiCardBlock b in kFushiCardBackBlocks) ...b.fields,
      ...kFushiCardSwitchFields,
      ...kFushiCardAuxFields,
      ...kFushiCardUnusedFields,
    ];
    expect(all.toSet().length, all.length, reason: 'no field in two blocks');
    expect(all.toSet(), FushiCardNoteType.fields.toSet());
  });

  test('definition fields are exactly the WebView block', () {
    expect(kFushiCardDefinitionFields, <String>[
      'LookupSelection',
      'DefinitionMedia',
      'MainDefinition',
      'Glossary',
    ]);
  });

  test(
    'definitions-only template = back definitions section + back script',
    () {
      final String t = kFushiCardDefinitionsTemplate;
      expect(t, startsWith('<div class="fc fc-back fc-defs-only"'));
      final Set<String> refs = <String>{
        for (final RegExpMatch m in ref.allMatches(t)) m.group(1)!,
      };
      expect(refs, kFushiCardDefinitionFields.toSet());
      expect(t, contains('function setUpGlossary'));
      expect(t, isNot(contains('<footer class="fc-foot">')));
      expect(t, isNot(contains('<div class="fc-aside">')));
      final AnkiRenderedCard r = renderAnkiCard(
        questionTemplate: FushiCardNoteType.template.front,
        answerTemplate: t,
        noteFields: <String, String>{
          for (final String f in FushiCardNoteType.fields) f: '',
          'MainDefinition': '<ol><li>main</li></ol>',
          'Term': 'SHOULD-NOT-APPEAR',
        },
        cardOrd: 0,
        isCloze: false,
      );
      expect(r.answer, contains('main'));
      expect(r.answer, isNot(contains('SHOULD-NOT-APPEAR')));
    },
  );

  // A2 自证骨架标记（反馈 O5YDP27Xko）：旧代码读到更新版本生成的模板，骨架不认识，但标记
  // 证明骨架是代码生成、没被人改过，照样认出区块布局。
  group('自证骨架标记', () {
    final RegExp marker = RegExp(
      '<!--$kFushiCardSkeletonMarker:([0-9a-f]{64})-->',
    );

    String markOf(String template) =>
        fushiCardSha256(fushiCardMarkedSkeletonOf(template)!);

    /// 模拟「未来版本」的背面：骨架多一段标记，末尾换成按新骨架算的标记。
    String futureBack({required bool rightMarker}) {
      final String changed = kFushiCardBackTemplate
          .replaceAll(marker, '')
          .replaceFirst('<script>', '<div class="fc-future"></div>\n<script>');
      final String mark = rightMarker
          ? markOf(changed)
          : markOf(kFushiCardBackTemplate);
      return '$changed<!--$kFushiCardSkeletonMarker:$mark-->\n';
    }

    test('内置模板与 fushiCardTemplateFor 生成的模板都带正确标记', () {
      for (final String t in <String>[
        kFushiCardFrontTemplate,
        kFushiCardBackTemplate,
        fushiCardTemplateFor(FushiCardSide.back, <FushiCardItem>[
          FushiCardBlockItem(FushiCardBlock.definitions),
          FushiCardBlockItem(FushiCardBlock.term),
        ]),
        fushiCardTemplateFor(FushiCardSide.front, <FushiCardItem>[
          const FushiCardHtmlItem('<b>{{Term}}</b>'),
        ]),
      ]) {
        final List<RegExpMatch> ms = marker.allMatches(t).toList();
        expect(ms, hasLength(1));
        expect(ms.single.group(1), markOf(t));
      }
    });

    test('未知骨架 + 正确标记：认得出布局', () {
      final String t = futureBack(rightMarker: true);
      expect(markOf(t), isNot(markOf(kFushiCardBackTemplate)));
      expect(fushiCardBackLayoutOf(t), kFushiCardDefaultBackItems);
    });

    test('未知骨架 + 标记对不上（手改过骨架）：认不出，带差异原文', () {
      final String t = futureBack(rightMarker: false);
      final FushiCardLayoutProbe p = fushiCardLayoutProbe(
        t,
        FushiCardSide.back,
      );
      expect(p.items, isNull);
      expect(p.mismatch, contains('fc-future'));
    });
  });

  group('题面区块固定卡型（kFushiOptCard）', () {
    FushiCardBlockItem prompt(String card) => FushiCardBlockItem(
      FushiCardFrontBlock.prompt,
      options: <String, String>{kFushiOptCard: card},
    );

    String frontWith(List<FushiCardItem> items) =>
        fushiCardTemplateFor(FushiCardSide.front, items);

    Map<String, String> fields(Map<String, String> extra) => <String, String>{
      for (final String f in FushiCardNoteType.fields) f: '',
      'Term': 'キャッチ',
      'Sentence': 'アタシが<b>キャッチ</b>。',
      'Hint': '受け止める',
      ...extra,
    };

    String render(String front, Map<String, String> f) => renderAnkiCard(
      questionTemplate: front,
      answerTemplate: kFushiCardBackTemplate,
      noteFields: f,
      cardOrd: 0,
      isCloze: false,
    ).question.replaceAll(RegExp(r'<script>[\s\S]*?</script>'), '');

    test('默认（跟随笔记卡型）不写进模板，选项清单是全部卡型 wire 名', () {
      final FushiCardBlockOption o = fushiCardBlockOptions(
        FushiCardFrontBlock.prompt,
      ).firstWhere((FushiCardBlockOption o) => o.name == kFushiOptCard);
      expect(o.kind, FushiCardOptionKind.choice);
      expect(o.defaultValue, '');
      expect(o.choices, <String>[
        for (final CardType t in CardType.values) t.wire,
      ]);
      expect(prompt('').options, isEmpty);
      expect(prompt('').fixedCardType, isNull);
      expect(prompt('nonsense').options, isEmpty, reason: '清单外的值按默认');
      expect(
        frontWith(kFushiCardDefaultFrontItems),
        isNot(contains('data-fc-opt-$kFushiOptCard')),
      );
      // 内置正面模板照旧读成默认布局（旧模板识别不受影响）。
      expect(
        fushiCardFrontLayoutOf(kFushiCardFrontTemplate),
        kFushiCardDefaultFrontItems,
      );
    });

    test('每种卡型都能往返：生成的模板读回同一个区块（带选项）', () {
      for (final CardType type in CardType.values) {
        final FushiCardBlockItem item = prompt(type.wire);
        expect(item.fixedCardType, type);
        final String t = frontWith(<FushiCardItem>[
          item,
          FushiCardBlockItem(FushiCardFrontBlock.hint),
        ]);
        expect(t, contains('data-fc-opt-$kFushiOptCard="${type.wire}"'));
        expect(fushiCardFrontLayoutOf(t), <FushiCardItem>[
          item,
          FushiCardBlockItem(FushiCardFrontBlock.hint),
        ], reason: type.wire);
      }
      // 与音调开关叠加。
      final FushiCardBlockItem both = prompt(
        CardType.word.wire,
      ).withOption(kFushiOptPitch, '0');
      expect(
        fushiCardFrontLayoutOf(frontWith(<FushiCardItem>[both])),
        <FushiCardItem>[both],
      );
      expect(fushiCardItemSnippet(both), isNot(contains('fc-front-pitch')));
    });

    test('固定挖空：题面只剩挖空那一段、不看笔记卡型开关（Anki 渲染路径）', () {
      final String t = frontWith(<FushiCardItem>[
        prompt(CardType.cloze.wire),
        FushiCardBlockItem(FushiCardFrontBlock.hint),
      ]);
      final String snippet = fushiCardItemSnippet(prompt(CardType.cloze.wire));
      expect(snippet, isNot(contains('{{#Is')));
      expect(snippet, isNot(contains('{{^Is')));
      expect(snippet, contains('fc-front-cloze'));
      // 笔记本身是单词卡 / 听力卡：照样出挖空题面。
      for (final Map<String, String> extra in <Map<String, String>>[
        const <String, String>{},
        const <String, String>{
          'IsAudioCard': 'x',
          'SentenceAudio': '[sound:s.mp3]',
        },
      ]) {
        final String html = render(t, fields(extra));
        expect(html, contains('fc-front-cloze'));
        expect(html, contains('fc-front-sentence--masked'));
        expect(html, isNot(contains('fc-front-term')));
        expect(html, isNot(contains('[sound:')));
        expect(
          html.replaceAll(RegExp(r'<b>[^<]*</b>'), ''),
          isNot(contains('キャッチ')),
        );
        expect(html, contains('fc-hint'));
      }
      // 脚本按 .fc-front-cloze 折叠提示：固定挖空的模板里同样在。
      expect(t, contains('querySelector(".fc-front-cloze")'));
    });

    test('固定挖空 / 例句：整面以例句非空为前提——有提示没例句也不出卡；往返不变；其它卡型不加前提', () {
      final List<FushiCardItem> items = <FushiCardItem>[
        prompt(CardType.cloze.wire),
        FushiCardBlockItem(FushiCardFrontBlock.hint),
        FushiCardFieldItem(field: 'Source'),
        const FushiCardHtmlItem('<i>q</i>'),
      ];
      expect(fushiCardFrontGate(items), 'Sentence');
      final String t = frontWith(items);
      expect(fushiCardFrontLayoutOf(t), items);
      expect(frontWith(fushiCardFrontLayoutOf(t)!), t, reason: '读回再写不重复包前提');
      bool empty(Map<String, String> extra) => isAnkiCardEmpty(
        questionTemplate: t,
        noteFields: fields(extra),
        cardOrd: 0,
        isCloze: false,
      );
      expect(empty(const <String, String>{}), isFalse);
      expect(
        empty(const <String, String>{'Sentence': '', 'Source': 's'}),
        isTrue,
        reason: '提示、自定义区块有内容也不单独成卡',
      );
      expect(
        fushiCardFrontGate(<FushiCardItem>[prompt(CardType.sentence.wire)]),
        'Sentence',
      );
      for (final CardType type in <CardType>[
        CardType.word,
        CardType.wordAndSentence,
        CardType.click,
        CardType.audio,
      ]) {
        expect(
          fushiCardFrontGate(<FushiCardItem>[prompt(type.wire)]),
          isNull,
          reason: type.wire,
        );
      }
      expect(fushiCardFrontGate(kFushiCardDefaultFrontItems), isNull);
      expect(
        frontWith(kFushiCardDefaultFrontItems),
        isNot(contains('{{#Sentence}}{{#')),
      );
    });

    test('固定单词卡：挖空卡型的笔记也出单词题面', () {
      final String t = frontWith(<FushiCardItem>[prompt(CardType.word.wire)]);
      final String html = render(
        t,
        fields(const <String, String>{'IsClozeCard': 'x'}),
      );
      expect(html, contains('fc-front-term'));
      expect(html, isNot(contains('fc-front-cloze')));
    });
  });
}
