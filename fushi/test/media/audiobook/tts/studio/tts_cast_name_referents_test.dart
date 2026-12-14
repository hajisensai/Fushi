import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_name_referents.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

/// 小说选角表上的「判定名字指的是谁」（BUG-5271 缺口 2）：逐章只问含共用写法、还没
/// 判定的句子，结果记进选角表，制作计划按它挑读法。

TtsPlanSentence _s(int section, int start, String text) => TtsPlanSentence(
  section: section,
  href: 'c$section.xhtml',
  text: text,
  spokenText: text,
  matchStart: start,
  matchEnd: start + text.length,
  studyStart: start,
  studyEnd: start + text.length,
);

const List<CastTextSubstitution> _table = <CastTextSubstitution>[
  CastTextSubstitution.name(written: '翼', reading: 'つばさ', character: '佐藤翼'),
  CastTextSubstitution.name(written: '翼', reading: 'よく', character: '鈴木翼'),
];

void main() {
  late TtsBookPlan plan;
  late TtsCast cast;

  setUp(() {
    plan = TtsBookPlan(<TtsPlanSentence>[
      _s(0, 0, '翼くんが来た'),
      _s(0, 10, '「やあ」'),
      _s(1, 0, '翼さんは笑った'),
      _s(1, 10, '翼ちゃん！'),
    ]);
    cast = TtsCast()
      ..setUserSpeaker(0, 10, '鈴木翼')
      // 手动填写念法的句子不过替换表，不用判。
      ..setLineOverrides(1, 10, voice: null, say: 'つばさちゃん！');
  });

  test('待判定句数：没有共用写法时为 0；手填念法的句子不算', () {
    expect(
      ttsPendingNameReferentCount(cast: cast, plan: plan, table: _table),
      2,
    );
    expect(
      ttsPendingNameReferentCount(
        cast: cast,
        plan: plan,
        table: <CastTextSubstitution>[_table.first],
      ),
      0,
    );
  });

  test('逐章问、每章判完存一次；判出的指代进选角表并改变念法', () async {
    final List<String> prompts = <String>[];
    int saves = 0;
    final CastNameReferentSummary done = await runTtsCastNameReferents(
      cast: cast,
      plan: plan,
      table: _table,
      roster: const <TtsCastCharacter>[],
      ask: (String system, String user) async {
        prompts.add(user);
        return '{"refs":[{"line":1,"name":"翼","character":"鈴木翼"}]}';
      },
      save: () async => saves++,
    );
    expect(done, (asked: 2, resolved: 2, failure: null));
    // 一章一问，上下文只有本章的句子、带选角表里的说话人。
    expect(prompts, hasLength(2));
    expect(prompts[0], contains('2 鈴木翼: "「やあ」"'));
    expect(prompts[0], isNot(contains('翼さんは笑った')));
    expect(saves, 2);
    expect(cast.nameRefsFor(0, 0), <String, String>{'翼': '鈴木翼'});
    expect(cast.nameRefsFor(1, 0), <String, String>{'翼': '鈴木翼'});
    // 记指代不改说话人归属。
    expect(cast.speakerOf(0, 0), kTtsNarrator);
    expect(
      ttsPendingNameReferentCount(cast: cast, plan: plan, table: _table),
      0,
    );
    final TtsBookPlan out = ttsPlanWithSubstitutions(plan, _table, cast: cast);
    expect(out.sentences[0].spokenText, 'よくくんが来た');
    expect(out.sentences[0].text, '翼くんが来た');
    // 选角表落盘往返后指代还在。
    expect(TtsCast.fromJson(cast.toJson()).nameRefsFor(1, 0), <String, String>{
      '翼': '鈴木翼',
    });
  });

  test('模型没判出来的句子留着待判；回复坏了停下并带短码，之前的章已存', () async {
    int calls = 0;
    int saves = 0;
    final CastNameReferentSummary done = await runTtsCastNameReferents(
      cast: cast,
      plan: plan,
      table: _table,
      roster: const <TtsCastCharacter>[],
      ask: (String system, String user) async =>
          ++calls == 1 ? '{"refs":[]}' : 'oops',
      save: () async => saves++,
    );
    expect(done, (asked: 2, resolved: 0, failure: kCastNameReferentBadOutput));
    expect(saves, 0);
    expect(
      ttsPendingNameReferentCount(cast: cast, plan: plan, table: _table),
      2,
    );
  });
}
