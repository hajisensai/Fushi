import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_name_referents.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

/// 同一写法、不同角色不同读法（BUG-5271 缺口 2，拍板 gUtVHub80s）：人名条目按
/// 「写法 + 所属角色」认，念哪条看这一句记下的指代，不看说话人。

const List<CastTextSubstitution> _table = <CastTextSubstitution>[
  CastTextSubstitution.name(written: '翼', reading: 'つばさ', character: '佐藤翼'),
  CastTextSubstitution.name(written: '翼', reading: 'よく', character: '鈴木翼'),
  CastTextSubstitution.name(written: '佐藤', reading: 'さとう', character: '佐藤翼'),
];

void main() {
  group('表：人名条目的身份是「写法 + 所属角色」', () {
    test('同写法不同角色不算重复；同写法同角色、与普通条目同原文才算', () {
      expect(validateCastSubstitutions(_table), isEmpty);
      expect(
        validateCastSubstitutions(const <CastTextSubstitution>[
          CastTextSubstitution.name(
            written: '翼',
            reading: 'つばさ',
            character: '佐藤翼',
          ),
          CastTextSubstitution.name(written: '翼', reading: 'たすく'),
          CastTextSubstitution.name(
            written: '翼',
            reading: 'よく',
            character: '佐藤翼',
          ),
          CastTextSubstitution.name(written: '翼', reading: 'つー'),
          CastTextSubstitution(source: '翼', replacement: 'ウイング'),
          CastTextSubstitution(source: '服', replacement: 'ふく'),
          CastTextSubstitution.name(written: '服', reading: 'はっとり'),
        ]),
        <int, CastSubstitutionProblem>{
          2: CastSubstitutionProblem.duplicateSource,
          3: CastSubstitutionProblem.duplicateSource,
          4: CastSubstitutionProblem.duplicateSource,
          6: CastSubstitutionProblem.duplicateSource,
        },
      );
    });

    test('按这一句的指代挑读法；说话人不参与；只有一条的写法不看指代', () {
      const String text = '翼くんと佐藤さん';
      expect(
        applyCastSpokenSubstitutions(
          text,
          _table,
          referents: const <String, String>{'翼': '佐藤翼'},
        ),
        'つばさくんとさとうさん',
      );
      expect(
        applyCastSpokenSubstitutions(
          text,
          _table,
          referents: const <String, String>{'翼': '鈴木翼'},
        ),
        'よくくんとさとうさん',
      );
      // 显示层照旧不出现读法。
      expect(applyCastSubstitutions(text, _table), text);
    });

    test('没判定：用不限角色的那条；没有就不替换（不替用户挑一个）', () {
      expect(applyCastSpokenSubstitutions('翼くん', _table), '翼くん');
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          _table,
          // 指的角色不在候选里（条目被删 / 改过）= 没判定。
          referents: const <String, String>{'翼': '田中翼'},
        ),
        '翼くん',
      );
      const List<CastTextSubstitution> withDefault = <CastTextSubstitution>[
        ..._table,
        CastTextSubstitution.name(written: '翼', reading: 'たすく'),
      ];
      expect(applyCastSpokenSubstitutions('翼くん', withDefault), 'たすくくん');
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          withDefault,
          referents: const <String, String>{'翼': '鈴木翼'},
        ),
        'よくくん',
      );
    });

    test('指的角色那条还没填读法：不替换，也不拿别人的读法顶', () {
      const List<CastTextSubstitution> table = <CastTextSubstitution>[
        CastTextSubstitution.name(
          written: '翼',
          reading: 'つばさ',
          character: '佐藤翼',
        ),
        CastTextSubstitution.name(written: '翼', reading: '', character: '鈴木翼'),
      ];
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          table,
          referents: const <String, String>{'翼': '鈴木翼'},
        ),
        '翼くん',
      );
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          table,
          referents: const <String, String>{'翼': '佐藤翼'},
        ),
        'つばさくん',
      );
      // 另一条待填时这个写法已经是「要看指的是谁」的，没判定的句子不套用第一条。
      expect(applyCastSpokenSubstitutions('翼くん', table), '翼くん');
    });

    test('停用其中一条后只剩一条：照旧对所有句子生效', () {
      final List<CastTextSubstitution> table = <CastTextSubstitution>[
        _table[0],
        _table[1].copyWith(enabled: false),
      ];
      expect(CastNameAmbiguity(table).isEmpty, isTrue);
      expect(applyCastSpokenSubstitutions('翼くん', table), 'つばさくん');
    });
  });

  group('CastNameAmbiguity', () {
    test('候选角色、文字里命中的写法、还没有有效指代的写法', () {
      final CastNameAmbiguity a = CastNameAmbiguity(_table);
      expect(a.candidates, <String, List<String>>{
        '翼': <String>['佐藤翼', '鈴木翼'],
      });
      expect(a.namesIn('翼くんと佐藤さん'), <String>{'翼'});
      // 单字简称只在称呼后缀前命中，与替换同一规则。
      expect(a.namesIn('翼を広げる'), isEmpty);
      expect(a.pendingIn('翼くん', const <String, String>{}), <String>{'翼'});
      expect(a.pendingIn('翼くん', const <String, String>{'翼': '鈴木翼'}), isEmpty);
      expect(a.pendingIn('翼くん', const <String, String>{'翼': '田中翼'}), <String>{
        '翼',
      });
    });
  });

  group('从角色表补条目', () {
    test('两个角色共用一个写法时各补一条；已有不限角色的条目就不补', () {
      const List<TtsCastCharacter> roster = <TtsCastCharacter>[
        TtsCastCharacter(name: '佐藤翼', aliases: <String>['翼']),
        TtsCastCharacter(name: '鈴木翼', aliases: <String>['翼', 'よっくん']),
      ];
      const List<CastTextSubstitution> table = <CastTextSubstitution>[
        CastTextSubstitution.name(written: 'よっくん', reading: 'よっくん'),
      ];
      final List<CastTextSubstitution> added = pendingCastNameEntries(
        table: table,
        roster: roster,
      );
      expect(
        <String>[
          for (final CastTextSubstitution e in added)
            '${e.source}/${e.character}',
        ],
        <String>['佐藤翼/佐藤翼', '翼/佐藤翼', '鈴木翼/鈴木翼', '翼/鈴木翼'],
      );
      // 再补一次不重复。
      expect(
        pendingCastNameEntries(
          table: <CastTextSubstitution>[...table, ...added],
          roster: roster,
        ),
        isEmpty,
      );
    });
  });

  group('落盘与改名', () {
    test('指代随行落盘（小说行）；旧文件没有这个键 = 空', () {
      const TtsCastLine line = TtsCastLine(
        speaker: kTtsNarrator,
        source: TtsCastSource.llm,
        nameRefs: <String, String>{'翼': '鈴木翼'},
      );
      expect(TtsCastLine.fromJson(line.toJson())!.nameRefs, <String, String>{
        '翼': '鈴木翼',
      });
      const TtsCastLine plain = TtsCastLine(
        speaker: kTtsNarrator,
        source: TtsCastSource.llm,
      );
      expect(plain.toJson().containsKey('refs'), isFalse);
      expect(
        castNameReferentsFromJson(<String, Object?>{'翼': 3, '': 'x'}),
        isEmpty,
      );
    });

    test('角色改名：系列表条目的所属角色跟着改；行上的指代不改，经系列角色表仍认到那条', () {
      final TtsCast cast = TtsCast();
      cast.addLineNameRefs(0, 5, const <String, String>{'翼': '鈴木翼'});
      expect(cast.speakerOf(0, 5), kTtsNarrator);

      final SeriesCastProfile series = SeriesCastProfile(
        seriesKey: 'k',
        roster: <String, TtsCastCharacter>{
          '佐藤翼': const TtsCastCharacter(name: '佐藤翼'),
          '鈴木翼': const TtsCastCharacter(name: '鈴木翼'),
        },
        substitutions: List<CastTextSubstitution>.of(_table),
      );
      series.renameCharacter('鈴木翼', '鈴木 翼');
      expect(series.substitutions[1].character, '鈴木 翼');
      expect(series.substitutions[0].character, '佐藤翼');
      expect(series.roster['鈴木 翼']!.aliases, contains('鈴木翼'));

      // 这本书（以及同系列没被碰过的其它卷、旧文件）行上记的还是旧名：照旧有效。
      expect(cast.nameRefsFor(0, 5), <String, String>{'翼': '鈴木翼'});
      expect(
        series.spokenText('翼くん', referents: cast.nameRefsFor(0, 5)),
        'よくくん',
      );
      final CastNameAmbiguity a = CastNameAmbiguity(
        series.substitutions,
        roster: series.roster,
      );
      expect(a.pendingIn('翼くん', cast.nameRefsFor(0, 5)), isEmpty);
      // 没有系列角色表可查时旧名认不出来（回到没判定，不套用任何读法）。
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          series.substitutions,
          referents: cast.nameRefsFor(0, 5),
        ),
        '翼くん',
      );

      // 本书自己的改名不动行上的指代（它记的是系列角色名）。
      cast.renameSpeaker('鈴木翼', '別人');
      expect(cast.nameRefsFor(0, 5), <String, String>{'翼': '鈴木翼'});
    });

    test('改名的旧名不在系列角色表里：条目换了所属角色，别名照样留下', () {
      final SeriesCastProfile series = SeriesCastProfile(
        seriesKey: 'k',
        substitutions: List<CastTextSubstitution>.of(_table),
      );
      series.renameCharacter('鈴木翼', '鈴木 翼');
      expect(series.roster['鈴木 翼']!.aliases, <String>['鈴木翼']);
      expect(
        series.spokenText('翼くん', referents: const <String, String>{'翼': '鈴木翼'}),
        'よくくん',
      );
    });

    test('旧名认不准时不猜：是几个候选共用的别名、或仍是系列里另一个角色的名字', () {
      // 「翼」既是佐藤翼也是鈴木翼的别名：按旧名「翼」记的指代不知道指哪条。
      final Map<String, TtsCastCharacter> shared = <String, TtsCastCharacter>{
        '佐藤翼': const TtsCastCharacter(name: '佐藤翼', aliases: <String>['翼']),
        '鈴木翼': const TtsCastCharacter(name: '鈴木翼', aliases: <String>['翼']),
      };
      const CastNameReferents refs = <String, String>{'翼': '翼'};
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          _table,
          referents: refs,
          roster: shared,
        ),
        '翼くん',
      );
      expect(
        CastNameAmbiguity(_table, roster: shared).pendingIn('翼くん', refs),
        <String>{'翼'},
      );
      // 「田中翼」是系列里现有的角色（没有这个写法的条目），同时被登记成鈴木翼的
      // 别名：指代指的是田中翼本人，不能改认成鈴木翼。
      final Map<String, TtsCastCharacter> taken = <String, TtsCastCharacter>{
        '田中翼': const TtsCastCharacter(name: '田中翼'),
        '鈴木翼': const TtsCastCharacter(name: '鈴木翼', aliases: <String>['田中翼']),
      };
      expect(
        applyCastSpokenSubstitutions(
          '翼くん',
          _table,
          referents: const <String, String>{'翼': '田中翼'},
          roster: taken,
        ),
        '翼くん',
      );
    });

    test('重新标注一章（mergeLlm）：AI 行上的指代、只为记指代建的旁白行都留着', () {
      final TtsCast cast = TtsCast()
        ..mergeLlm(0, <String, TtsCastLine>{
          ttsLineKey(0, 5): const TtsCastLine(
            speaker: '佐藤翼',
            source: TtsCastSource.llm,
          ),
        })
        ..addLineNameRefs(0, 5, const <String, String>{'翼': '鈴木翼'})
        ..addLineNameRefs(0, 9, const <String, String>{'翼': '佐藤翼'})
        ..setLineSeed(0, 5, 7);
      cast.mergeLlm(0, <String, TtsCastLine>{
        ttsLineKey(0, 5): const TtsCastLine(
          speaker: '鈴木翼',
          source: TtsCastSource.llm,
          confidence: 0.4,
        ),
      });
      // 标到的句子：说话人换成新标注，指代与种子留着。
      expect(cast.speakerOf(0, 5), '鈴木翼');
      expect(cast.lines[ttsLineKey(0, 5)]!.confidence, 0.4);
      expect(cast.nameRefsFor(0, 5), <String, String>{'翼': '鈴木翼'});
      expect(cast.seedFor(0, 5), 7);
      // 这次没标到的句子：指代照样留着。
      expect(cast.nameRefsFor(0, 9), <String, String>{'翼': '佐藤翼'});
      // 别的章不受影响；没有要留的事实的 AI 行照旧整行换掉。
      cast.mergeLlm(0, const <String, TtsCastLine>{});
      expect(cast.nameRefsFor(0, 5), <String, String>{'翼': '鈴木翼'});
    });
  });

  group('判定名字指的是谁', () {
    const List<CastNameReferentLine> lines = <CastNameReferentLine>[
      (speaker: kTtsNarrator, text: '放課後の教室。'),
      (speaker: '佐藤翼', text: '翼くん、帰ろう'),
      (speaker: '鈴木翼', text: 'うん'),
      (speaker: kTtsNarrator, text: '翼さんは笑った。'),
    ];
    const Map<String, List<String>> candidates = <String, List<String>>{
      '翼': <String>['佐藤翼', '鈴木翼'],
    };
    final Map<int, Set<String>> targets = <int, Set<String>>{
      1: <String>{'翼'},
      3: <String>{'翼'},
    };

    test('提示词：候选角色、带说话人的上下文、要判的行', () {
      final String prompt = buildCastNameReferentUserPrompt(
        lines: lines,
        targets: targets,
        candidates: candidates,
        roster: const <TtsCastCharacter>[
          TtsCastCharacter(name: '佐藤翼', gender: 'female', description: '委員長'),
        ],
      );
      expect(prompt, contains('- "佐藤翼" (female; 委員長)'));
      expect(prompt, contains('- "鈴木翼"'));
      expect(prompt, contains('1 narrator: "放課後の教室。"'));
      expect(prompt, contains('2 佐藤翼: "翼くん、帰ろう"'));
      expect(prompt, contains('[resolve]\n2: "翼"\n4: "翼"'));
    });

    test('回复校验：行号、写法、角色都得是问过的；不是约定的 JSON 返回 null', () {
      expect(
        parseCastNameReferentReply(
          '{"refs":['
          '{"line":2,"name":"翼","character":"鈴木翼"},'
          '{"line":2,"name":"翼","character":"佐藤翼"},'
          '{"line":3,"name":"翼","character":"鈴木翼"},'
          '{"line":4,"name":"佐藤","character":"佐藤翼"},'
          '{"line":"4","name":"翼","character":"田中翼"}]}',
          targets: targets,
          candidates: candidates,
        ),
        <int, Map<String, String>>{
          1: <String, String>{'翼': '鈴木翼'},
        },
      );
      expect(
        parseCastNameReferentReply(
          'no idea',
          targets: targets,
          candidates: candidates,
        ),
        isNull,
      );
    });

    test('逐批问、判出的交给 onResolved；模型没答的行留着', () async {
      final List<String> asked = <String>[];
      final Map<int, CastNameReferents> got = <int, CastNameReferents>{};
      final CastNameReferentSummary done = await resolveCastNameReferents(
        lines: lines,
        targets: targets,
        candidates: candidates,
        roster: const <TtsCastCharacter>[],
        ask: (String system, String user) async {
          asked.add(user);
          return '{"refs":[{"line":2,"name":"翼","character":"鈴木翼"}]}';
        },
        onResolved: (int line, CastNameReferents refs) => got[line] = refs,
      );
      expect(asked, hasLength(1));
      expect(got, <int, Map<String, String>>{
        1: <String, String>{'翼': '鈴木翼'},
      });
      expect(done, (asked: 2, resolved: 1, failure: null));
    });

    test('回复不是 JSON：停下并报 bad_output', () async {
      final CastNameReferentSummary done = await resolveCastNameReferents(
        lines: lines,
        targets: targets,
        candidates: candidates,
        roster: const <TtsCastCharacter>[],
        ask: (String system, String user) async => 'sorry',
        onResolved: (int line, CastNameReferents refs) =>
            fail('nothing to resolve'),
      );
      expect(done.failure, kCastNameReferentBadOutput);
    });

    test('一次请求最多 $kCastNameReferentLinesPerRequest 行', () {
      final Map<int, Set<String>> many = <int, Set<String>>{
        for (int i = 0; i < kCastNameReferentLinesPerRequest + 5; i++)
          i * 2: <String>{'翼'},
      };
      final List<Map<int, Set<String>>> chunks = chunkCastNameReferentTargets(
        many,
      );
      expect(chunks.map((Map<int, Set<String>> c) => c.length), <int>[
        kCastNameReferentLinesPerRequest,
        5,
      ]);
    });
  });
}
