// 「添加卡片模板」的起点预设：不再照抄第一个模板（Discord 反馈：照抄 = 同一道题考两遍、复习量翻倍），
// 反向 / 听力 / 空白按笔记类型的字段自动映射，正面与已有模板相同的预设不可用。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_fushi_card_plan.dart';
import 'package:fushi/src/srs/srs_template_presets.dart';
import 'package:fushi/src/srs/srs_visual_template.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_template_duplicates.dart';
import 'package:fushi_srs/fushi_srs.dart';

SrsNoteTypeView _type({
  required List<String> fieldNames,
  required List<({String front, String back})> templatesByName,
  String? builtinKey,
  String? termField,
  String css = '',
}) {
  final List<SrsFieldDef> fields = <SrsFieldDef>[
    for (int i = 0; i < fieldNames.length; i++)
      SrsFieldDef(id: 'f$i', name: fieldNames[i], ord: i),
  ];
  final Map<String, String> ids = <String, String>{
    for (final SrsFieldDef f in fields) f.name: f.id,
  };
  return SrsNoteTypeView(
    id: 'nt',
    ankiNum: 1,
    kind: SrsNoteTypeKind.standard,
    name: 'T',
    termFieldId: termField == null ? null : ids[termField],
    effectiveTermFieldId: termField == null ? null : ids[termField],
    deletedAt: null,
    edits: SrsEntityEdits(<String, SrsRegister>{}),
    builtinKey: builtinKey,
    fields: fields,
    templates: <SrsTemplateDef>[
      for (int i = 0; i < templatesByName.length; i++)
        SrsTemplateDef(
          id: 't$i',
          name: 'Card ${i + 1}',
          ord: i,
          front: templateNamesToIds(templatesByName[i].front, ids),
          back: templateNamesToIds(templatesByName[i].back, ids),
        ),
    ],
    css: css,
  );
}

SrsNoteTypeView _fushi({String? front, String? back}) => _type(
  fieldNames: FushiCardNoteType.fields,
  templatesByName: <({String front, String back})>[
    (
      front: front ?? kFushiCardFrontTemplate,
      back: back ?? kFushiCardBackTemplate,
    ),
  ],
  builtinKey: kSrsBuiltinFushiCardKey,
  termField: 'Term',
  css: kFushiCardStylingCss,
);

String _names(SrsNoteTypeView t, String body) => templateIdsToNames(
  body,
  <String, String>{for (final SrsFieldDef f in t.fields) f.id: f.name},
);

bool _empty(SrsNoteTypeView t, String front, Map<String, String> values) =>
    isAnkiCardEmpty(
      questionTemplate: _names(t, front),
      noteFields: <String, String>{
        for (final SrsFieldDef f in t.fields) f.name: values[f.name] ?? '',
      },
      cardOrd: 1,
      isCloze: false,
    );

/// [t] 加上一个模板（正面 / 背面是存储形态）。
SrsNoteTypeView _plus(SrsNoteTypeView t, String name, SrsTemplatePreset p) =>
    SrsNoteTypeView(
      id: t.id,
      ankiNum: t.ankiNum,
      kind: t.kind,
      name: t.name,
      termFieldId: t.termFieldId,
      effectiveTermFieldId: t.effectiveTermFieldId,
      deletedAt: null,
      edits: t.edits,
      builtinKey: t.builtinKey,
      fields: t.fields,
      templates: <SrsTemplateDef>[
        ...t.templates,
        SrsTemplateDef(
          id: 'tx',
          name: name,
          ord: t.templates.length,
          front: p.front,
          back: p.back,
        ),
      ],
      css: t.css,
    );

/// 渲染 [t] 的模板 [front] / [back]（存储形态）后的问题面 / 答案面，脚本去掉（脚本里有类名字面量）。
({String q, String a}) _render(
  SrsNoteTypeView t,
  String front,
  String back,
  Map<String, String> values,
) {
  final AnkiRenderedCard r = renderAnkiCard(
    questionTemplate: _names(t, front),
    answerTemplate: _names(t, back),
    noteFields: <String, String>{
      for (final SrsFieldDef f in t.fields) f.name: values[f.name] ?? '',
    },
    cardOrd: 1,
    isCloze: false,
  );
  String strip(String h) =>
      h.replaceAll(RegExp(r'<script>[\s\S]*?</script>'), '');
  return (q: strip(r.question), a: strip(r.answer));
}

/// 去掉 `<b>…</b>` 后的文字（挖空处的答案只允许留在被遮住的粗体里）。
String _outsideBold(String html) =>
    html.replaceAll(RegExp(r'<b>[^<]*</b>'), '');

SrsTemplatePreset _of(List<SrsTemplatePreset> ps, SrsTemplatePresetKind k) =>
    ps.singleWhere((SrsTemplatePreset p) => p.kind == k);

void main() {
  group('内置 Fushi 卡片', () {
    test('四种预设都可用，没有一个与第一个模板重复（不再照抄 Card 1）', () {
      final SrsNoteTypeView t = _fushi();
      final List<SrsTemplatePreset> ps = srsTemplatePresets(t);
      expect(ps.map((SrsTemplatePreset p) => p.kind), <SrsTemplatePresetKind>[
        SrsTemplatePresetKind.reverse,
        SrsTemplatePresetKind.listening,
        SrsTemplatePresetKind.cloze,
        SrsTemplatePresetKind.blank,
      ]);
      for (final SrsTemplatePreset p in ps) {
        expect(p.available, isTrue, reason: '${p.kind}');
        expect(
          srsTemplatesWithSameFront(t, '', front: p.front),
          isEmpty,
          reason: '${p.kind} 的正面不能与已有模板相同',
        );
      }
    });

    test('反向：正面是只放主释义的区块布局（原生卡面可调），背面沿用第一个模板认得出的背面', () {
      final String back = fushiCardBackTemplateFor(<FushiCardItem>[
        FushiCardBlockItem(FushiCardBlock.term),
        FushiCardBlockItem(FushiCardBlock.definitions),
      ]);
      final SrsNoteTypeView t = _fushi(back: back);
      final SrsTemplatePreset p = _of(
        srsTemplatePresets(t),
        SrsTemplatePresetKind.reverse,
      );
      expect(p.meaning!.name, 'MainDefinition');
      expect(p.term!.name, 'Term');
      expect(fushiCardFrontLayoutOf(_names(t, p.front)), <FushiCardItem>[
        FushiCardFieldItem(field: 'MainDefinition'),
      ]);
      expect(p.back, t.templates.single.back);
      expect(_empty(t, p.front, <String, String>{'Term': '猫'}), isTrue);
      expect(
        _empty(t, p.front, <String, String>{'MainDefinition': 'cat'}),
        isFalse,
      );
    });

    test('第一个模板背面认不出区块布局：新模板用默认背面', () {
      final SrsNoteTypeView t = _fushi(back: '<p>x</p>{{Term}}');
      final SrsTemplatePreset p = _of(
        srsTemplatePresets(t),
        SrsTemplatePresetKind.reverse,
      );
      expect(
        fushiCardBackLayoutOf(_names(t, p.back)),
        kFushiCardDefaultBackItems,
      );
    });

    test('听力：正面只放单词音频，没有音频的笔记是空卡（不出卡）', () {
      final SrsNoteTypeView t = _fushi();
      final SrsTemplatePreset p = _of(
        srsTemplatePresets(t),
        SrsTemplatePresetKind.listening,
      );
      expect(p.audio!.name, 'TermAudio');
      // BUG-5297：正面是区块布局认得出的大号发音键字段区块（原生卡面、可视化编辑），不是手写 HTML。
      expect(fushiCardFrontLayoutOf(_names(t, p.front)), <FushiCardItem>[
        FushiCardFieldItem(
          field: 'TermAudio',
          style: FushiCardFieldStyle.audio,
        ),
      ]);
      // 模板（Anki / WebView）沿用修复前的大号发音键样式。
      expect(_names(t, p.front), contains('fc-audio fc-audio--large'));
      expect(_names(t, p.front), contains('{{TermAudio}}'));
      expect(_names(t, p.front), isNot(contains('{{Term}}')));
      expect(
        _empty(t, p.front, <String, String>{
          'Term': '猫',
          'MainDefinition': 'x',
        }),
        isTrue,
      );
      expect(
        _empty(t, p.front, <String, String>{'TermAudio': '[sound:a.mp3]'}),
        isFalse,
      );
    });

    test('BUG-5297：已有修复前手写的听力模板时，新听力预设按区块布局判为重复', () {
      const String legacy =
          '<div class="fc fc-front" lang="ja">\n'
          '  <div class="fc-front-audio">\n'
          '    <div class="fc-audio fc-audio--large">{{TermAudio}}</div>\n'
          '  </div>\n'
          '</div>\n';
      final SrsNoteTypeView t = _type(
        fieldNames: FushiCardNoteType.fields,
        templatesByName: <({String front, String back})>[
          (front: kFushiCardFrontTemplate, back: kFushiCardBackTemplate),
          (front: legacy, back: kFushiCardBackTemplate),
        ],
        builtinKey: kSrsBuiltinFushiCardKey,
        termField: 'Term',
        css: kFushiCardStylingCss,
      );
      final SrsTemplatePreset p = _of(
        srsTemplatePresets(t),
        SrsTemplatePresetKind.listening,
      );
      expect(p.duplicateOf?.id, 't1');
      expect(p.available, isFalse);
      // 两个模板本身也成一组重复（笔记类型页的「修复重复」入口）。
      final SrsNoteTypeView both = _type(
        fieldNames: FushiCardNoteType.fields,
        templatesByName: <({String front, String back})>[
          (front: legacy, back: kFushiCardBackTemplate),
          (front: _names(t, p.front), back: kFushiCardBackTemplate),
        ],
        builtinKey: kSrsBuiltinFushiCardKey,
        termField: 'Term',
        css: kFushiCardStylingCss,
      );
      expect(srsDuplicateFrontGroups(both), hasLength(1));
      // 不是内置 Fushi 卡片：照旧按原文比较，写法不同不算重复。
      final SrsNoteTypeView plain = _type(
        fieldNames: FushiCardNoteType.fields,
        templatesByName: <({String front, String back})>[
          (front: legacy, back: ''),
          (front: _names(t, p.front), back: ''),
        ],
      );
      expect(srsDuplicateFrontGroups(plain), isEmpty);
    });

    group('挖空', () {
      const Map<String, String> note = <String, String>{
        'Term': 'キャッチ',
        'Sentence': 'アタシが<b>キャッチ</b>。',
        'SentenceAudio': '[sound:s.mp3]',
        'TermAudio': '[sound:t.mp3]',
        'Hint': '受け止める',
        'MainDefinition': 'catch',
      };

      test('正面是固定挖空的题面区块 + 提示：Anki 渲染与原生 plan 都按挖空判，笔记是单词卡 / 听力卡也一样', () {
        final SrsNoteTypeView t = _fushi();
        final SrsTemplatePreset p = _of(
          srsTemplatePresets(t),
          SrsTemplatePresetKind.cloze,
        );
        expect(p.available, isTrue);
        expect(p.makesCards, isTrue);
        expect(p.sentence!.name, 'Sentence');
        expect(p.hint!.name, 'Hint');
        expect(p.back, t.templates.single.back);
        final List<FushiCardItem>? layout = fushiCardFrontLayoutOf(
          _names(t, p.front),
        );
        expect(layout, <FushiCardItem>[
          FushiCardBlockItem(
            FushiCardFrontBlock.prompt,
            options: <String, String>{kFushiOptCard: CardType.cloze.wire},
          ),
          FushiCardBlockItem(FushiCardFrontBlock.hint),
        ]);
        for (final Map<String, String> kind in <Map<String, String>>[
          const <String, String>{},
          const <String, String>{'IsAudioCard': 'x'},
          const <String, String>{'IsWordAndSentenceCard': 'x'},
        ]) {
          final Map<String, String> values = <String, String>{...note, ...kind};
          final String q = _render(t, p.front, p.back, values).q;
          expect(q, contains('fc-front-cloze'), reason: '$kind');
          expect(q, isNot(contains('fc-front-term')), reason: '$kind');
          expect(q, isNot(contains('[sound:')), reason: '$kind');
          expect(_outsideBold(q), isNot(contains('キャッチ')), reason: '$kind');
          final SrsFushiCardPlan plan = srsFushiCardPlan(
            values,
            const SrsCardAppearance(),
            front: layout,
          );
          expect(plan.frontKind, CardType.cloze, reason: '$kind');
          expect(plan.media.front, isEmpty, reason: '$kind');
        }
        // 没有例句的笔记：有提示 / 词频序位也是空卡，不出这张（整面以例句为前提）。
        expect(
          _empty(t, p.front, const <String, String>{'Term': 'キャッチ'}),
          isTrue,
        );
        final Map<String, String> noSentence = <String, String>{
          ...note,
          'Sentence': '',
          'FrequencyRank': '120',
        };
        expect(_empty(t, p.front, noSentence), isTrue);
        expect(_empty(t, p.front, note), isFalse);
        // 原生同一判据：例句空 = 正面什么都不画。
        expect(
          srsFushiCardPlan(
            noSentence,
            const SrsCardAppearance(frontFrequency: true),
            front: layout,
          ).front,
          isEmpty,
        );
        expect(
          srsFushiCardPlan(
            note,
            const SrsCardAppearance(),
            front: layout,
          ).front,
          hasLength(2),
        );
      });

      test('查重：已经加过挖空模板，再选就是重复', () {
        final SrsNoteTypeView t = _fushi();
        final SrsTemplatePreset p = _of(
          srsTemplatePresets(t),
          SrsTemplatePresetKind.cloze,
        );
        final SrsTemplatePreset dup = _of(
          srsTemplatePresets(_plus(t, 'Cloze', p)),
          SrsTemplatePresetKind.cloze,
        );
        expect(dup.duplicateOf?.name, 'Cloze');
        expect(dup.available, isFalse);
      });
    });

    test('空白：正面认得出区块布局但不引用字段——一张卡都不出，不算重复', () {
      final SrsNoteTypeView t = _fushi();
      final SrsTemplatePreset p = _of(
        srsTemplatePresets(t),
        SrsTemplatePresetKind.blank,
      );
      expect(p.makesCards, isFalse);
      expect(fushiCardFrontLayoutOf(_names(t, p.front)), isEmpty);
      expect(srsTemplateFrontUsesFields(p.front), isFalse);
      expect(
        _empty(t, p.front, <String, String>{
          for (final String f in FushiCardNoteType.fields) f: 'x',
        }),
        isTrue,
      );
    });
  });

  group('普通笔记类型', () {
    SrsNoteTypeView basic() => _type(
      fieldNames: const <String>['Front', 'Back'],
      templatesByName: const <({String front, String back})>[
        (front: '{{Front}}', back: '{{FrontSide}}<hr id=answer>{{Back}}'),
      ],
      termField: 'Front',
    );

    test('问答类型：反向 = 正面 Back、背面 Front；没有音频字段时听力不可用并说明', () {
      final SrsNoteTypeView t = basic();
      final List<SrsTemplatePreset> ps = srsTemplatePresets(t);
      final SrsTemplatePreset rev = _of(ps, SrsTemplatePresetKind.reverse);
      expect(rev.available, isTrue);
      expect(rev.meaning!.name, 'Back');
      expect(_names(t, rev.front), contains('{{Back}}'));
      expect(_names(t, rev.front), isNot(contains('{{Front}}')));
      expect(_names(t, rev.back), contains('{{FrontSide}}'));
      expect(_names(t, rev.back), contains('{{Front}}'));
      final SrsTemplatePreset listen = _of(ps, SrsTemplatePresetKind.listening);
      expect(listen.missingField, isTrue);
      expect(listen.available, isFalse);
      expect(_of(ps, SrsTemplatePresetKind.blank).available, isTrue);
    });

    test('有音频字段：听力正面只放音频；已有同正面的模板时该预设不可用并指出是哪个', () {
      final SrsNoteTypeView plain = _type(
        fieldNames: const <String>['Word', 'Meaning', 'WordAudio'],
        templatesByName: const <({String front, String back})>[
          (front: '{{Word}}', back: '{{FrontSide}}<hr id=answer>{{Meaning}}'),
        ],
        termField: 'Word',
      );
      final SrsTemplatePreset listen = _of(
        srsTemplatePresets(plain),
        SrsTemplatePresetKind.listening,
      );
      expect(listen.available, isTrue);
      expect(listen.audio!.name, 'WordAudio');
      expect(_names(plain, listen.front), contains('{{WordAudio}}'));
      expect(_names(plain, listen.front), isNot(contains('{{Word}}')));

      // 已经按这个预设加过一次：再选就是重复。
      final SrsNoteTypeView again = SrsNoteTypeView(
        id: plain.id,
        ankiNum: plain.ankiNum,
        kind: plain.kind,
        name: plain.name,
        termFieldId: plain.termFieldId,
        effectiveTermFieldId: plain.effectiveTermFieldId,
        deletedAt: null,
        edits: plain.edits,
        builtinKey: null,
        fields: plain.fields,
        templates: <SrsTemplateDef>[
          ...plain.templates,
          SrsTemplateDef(
            id: 'tl',
            name: 'Listening',
            ord: 1,
            front: listen.front,
            back: listen.back,
          ),
        ],
        css: '',
      );
      final SrsTemplatePreset dup = _of(
        srsTemplatePresets(again),
        SrsTemplatePresetKind.listening,
      );
      expect(dup.duplicateOf?.name, 'Listening');
      expect(dup.available, isFalse);
    });

    test('挖空：没有例句字段时不可用并说明缺什么', () {
      final SrsTemplatePreset p = _of(
        srsTemplatePresets(basic()),
        SrsTemplatePresetKind.cloze,
      );
      expect(p.sentence, isNull);
      expect(p.missingField, isTrue);
      expect(p.available, isFalse);
      expect(p.front, isEmpty);
    });

    group('挖空（有例句字段）', () {
      SrsNoteTypeView mining() => _type(
        fieldNames: const <String>['Word', '例句', 'Meaning', 'ヒント', 'Notes'],
        templatesByName: const <({String front, String back})>[
          (front: '{{Word}}', back: '{{FrontSide}}<hr id=answer>{{Meaning}}'),
        ],
        termField: 'Word',
      );
      const Map<String, String> note = <String, String>{
        'Word': 'キャッチ',
        '例句': 'アタシが<b>キャッチ</b>。',
        'Meaning': 'catch',
        'ヒント': '受け止める',
        'Notes': 'n',
      };

      test('正面：例句挖空（自带作用域样式 + 脚本，Anki 里成立）+ 折叠提示，不含答案；背面：完整例句 + 词条 + 其余字段', () {
        final SrsNoteTypeView t = mining();
        final SrsTemplatePreset p = _of(
          srsTemplatePresets(t),
          SrsTemplatePresetKind.cloze,
        );
        expect(p.available, isTrue);
        expect(p.sentence!.name, '例句');
        expect(p.hint!.name, 'ヒント');
        final String front = _names(t, p.front);
        expect(front, isNot(contains('{{Word}}')));
        expect(front, contains('fv-mask'));
        expect(front, contains('.fushi-visual .fv-mask b{font-size:0}'));
        expect(front, contains('--fushi-srs-label-masked'));
        expect(front, contains('［…］'));
        expect(front, contains('{{hint:ヒント}}'));
        // 可视化页能接着调：读回的块带挖空开关、没有手改。
        final SrsVisualSideState side = srsReadVisualSide(
          front,
          SrsVisualCompileContext.of(t),
        );
        expect(side.edited, isFalse);
        expect(side.blocks!.first.masked, isTrue);

        final ({String q, String a}) r = _render(t, p.front, p.back, note);
        expect(r.q, contains('class="fv-block fv-mask"'));
        expect(_outsideBold(r.q), isNot(contains('キャッチ')));
        expect(r.q, isNot(contains('catch')));
        // 背面不重复挖空的正面：例句完整、没有 fv-mask，词条与其余字段都在，提示不再出现。
        expect(r.a, isNot(contains('fv-mask')));
        expect(r.a, contains('アタシが<b>キャッチ</b>。'));
        expect(r.a, contains('catch'));
        expect(r.a, contains('>n<'));
        expect(r.a, isNot(contains('受け止める')));
        expect(_names(t, p.back), isNot(contains('{{FrontSide}}')));
        // 没有例句的笔记：有提示也不出卡（整面包在例句的条件段里）。
        expect(
          _empty(t, p.front, const <String, String>{'Word': 'キャッチ'}),
          isTrue,
        );
        expect(
          _empty(t, p.front, const <String, String>{
            'Word': 'キャッチ',
            'ヒント': '受け止める',
            'Notes': 'n',
          }),
          isTrue,
        );
        expect(
          front,
          startsWith(RegExp(r'<!--fushi-visual:v1:[^>]*-->\n\{\{#例句\}\}')),
        );
      });

      test('查重：已经加过挖空模板，再选就是重复', () {
        final SrsNoteTypeView t = mining();
        final SrsTemplatePreset p = _of(
          srsTemplatePresets(t),
          SrsTemplatePresetKind.cloze,
        );
        expect(
          _of(
            srsTemplatePresets(_plus(t, 'Cloze', p)),
            SrsTemplatePresetKind.cloze,
          ).duplicateOf?.name,
          'Cloze',
        );
      });
    });

    test('填空类型没有预设', () {
      final SrsNoteTypeView base = basic();
      final SrsNoteTypeView cloze = SrsNoteTypeView(
        id: base.id,
        ankiNum: base.ankiNum,
        kind: SrsNoteTypeKind.cloze,
        name: base.name,
        termFieldId: base.termFieldId,
        effectiveTermFieldId: base.effectiveTermFieldId,
        deletedAt: null,
        edits: base.edits,
        builtinKey: null,
        fields: base.fields,
        templates: base.templates,
        css: '',
      );
      expect(srsTemplatePresets(cloze), isEmpty);
    });
  });

  test('可视化挖空开关：没开时编译结果与旧版逐字节一致（不带样式 / 脚本），JSON 往返', () {
    const SrsVisualCompileContext ctx = SrsVisualCompileContext(
      fieldNameById: <String, String>{'f0': 'Sentence'},
    );
    const SrsVisualBlock plain = SrsVisualBlock(
      id: 'b1',
      kind: SrsVisualBlockKind.field,
      fieldId: 'f0',
    );
    final String body = srsCompileVisualBody(<SrsVisualBlock>[plain], ctx);
    expect(body, isNot(contains('<style>')));
    expect(body, isNot(contains('<script>')));
    expect(plain.toJson().containsKey('mask'), isFalse);
    final SrsVisualBlock masked = plain.copyWith(masked: true);
    expect(SrsVisualBlock.fromJson(masked.toJson())!.masked, isTrue);
    final String m = srsCompileVisualBody(<SrsVisualBlock>[masked], ctx);
    expect(m, contains('<style>'));
    expect(m, contains('<script>'));
    final String script = RegExp(
      r'<script>[\s\S]*?</script>',
    ).firstMatch(m)!.group(0)!;
    expect(script, isNot(contains('}}')), reason: '模板解析器会把连续花括号当标签');
    expect(script, isNot(contains('{{')));
  });
}
