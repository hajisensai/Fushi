import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render_plan.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_name_referents.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

/// 漫画演出稿：同一写法几个角色各有读法时，按这句记下的指代念（BUG-5271 缺口 2）。

MokuroBlock _block(int index, String text) => MokuroBlock(
  rectangle: MokuroRect.fromLTRB(
    100,
    100.0 + index * 200,
    500,
    160.0 + index * 200,
  ),
  isVertical: false,
  fontSize: 40,
  zIndex: 0,
  lines: <String>[text],
);

MangaScriptLine _line(int block, String speaker, {String? say}) =>
    MangaScriptLine(
      page: 0,
      blocks: <int>[block],
      speaker: speaker,
      kind: CastLineKind.spoken,
      say: say,
    );

const List<CastTextSubstitution> _table = <CastTextSubstitution>[
  CastTextSubstitution.name(written: '翼', reading: 'つばさ', character: '佐藤翼'),
  CastTextSubstitution.name(written: '翼', reading: 'よく', character: '鈴木翼'),
];

void main() {
  late List<List<MokuroBlock>> pages;
  late MangaAudioScript script;

  setUp(() {
    pages = <List<MokuroBlock>>[
      <MokuroBlock>[
        _block(0, '翼くん、帰ろう'),
        _block(1, 'うん'),
        _block(2, '翼さんが来た'),
        _block(3, '翼さん！'),
      ],
    ];
    script = MangaAudioScript(
      lines: <MangaScriptLine>[
        _line(0, '佐藤翼'),
        _line(1, '鈴木翼'),
        _line(2, kTtsNarrator),
        _line(3, '鈴木翼', say: 'つばささん'),
      ],
    )..substitutions = _table;
  });

  test('只挑含共用写法、照 OCR 念、还没判定的句子', () {
    expect(
      pendingMangaNameReferents(script: script, pageBlocks: pages),
      <int, Set<String>>{
        0: <String>{'翼'},
        2: <String>{'翼'},
      },
    );
    script.substitutions = const <CastTextSubstitution>[];
    expect(
      pendingMangaNameReferents(script: script, pageBlocks: pages),
      isEmpty,
    );
  });

  test('判出的指代写回行并随行落盘；合成文字按它挑读法，显示文字不变', () async {
    String? prompt;
    final CastNameReferentSummary done = await resolveMangaNameReferents(
      script: script,
      pageBlocks: pages,
      roster: const <TtsCastCharacter>[],
      ask: (String system, String user) async {
        prompt = user;
        return '{"refs":[{"line":1,"name":"翼","character":"鈴木翼"},'
            '{"line":3,"name":"翼","character":"佐藤翼"}]}';
      },
    );
    expect(done, (asked: 2, resolved: 2, failure: null));
    // 手填念法的句子也在上下文里（按它实际念的文字）。
    expect(prompt, contains('4 鈴木翼: "つばささん"'));
    expect(script.lines[0].nameRefs, <String, String>{'翼': '鈴木翼'});
    expect(mangaLineTexts(script.lines[0], pages, substitutions: _table), (
      text: '翼くん、帰ろう',
      spoken: 'よくくん、帰ろう',
    ));
    expect(
      mangaLineTexts(script.lines[2], pages, substitutions: _table).spoken,
      'つばささんが来た',
    );
    expect(
      pendingMangaNameReferents(script: script, pageBlocks: pages),
      isEmpty,
    );
    final MangaScriptLine reloaded = MangaScriptLine.fromJson(
      script.lines[0].toJson(),
    )!;
    expect(reloaded.nameRefs, <String, String>{'翼': '鈴木翼'});
    expect(_line(1, 'x').toJson().containsKey('refs'), isFalse);
  });

  test('没判定的句子不套用任何一个角色的读法', () {
    expect(
      mangaLineTexts(script.lines[0], pages, substitutions: _table).spoken,
      '翼くん、帰ろう',
    );
  });

  test('角色改名：说话人与行上的指代一起改', () {
    script.lines[2] = script.lines[2].copyWith(
      nameRefs: const <String, String>{'翼': '鈴木翼'},
    );
    expect(script.renameLineCharacter('鈴木翼', '鈴木 翼'), 2);
    expect(script.lines[1].speaker, '鈴木 翼');
    expect(script.lines[2].speaker, kTtsNarrator);
    expect(script.lines[2].nameRefs, <String, String>{'翼': '鈴木 翼'});
    expect(script.lines[2].source, TtsCastSource.llm);
  });
}
