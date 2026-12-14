import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_name_referents.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 漫画有声制作台的「判定名字指的是谁」存盘口径（BUG-5271 缺口 2）：行有变化才存；
/// 这卷被别处存过就报 stale；AI 失败带短码、不存空结果。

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

void main() {
  late List<List<MokuroBlock>> pages;
  late MangaAudioScript script;

  setUp(() {
    pages = <List<MokuroBlock>>[
      <MokuroBlock>[_block(0, '翼くん、帰ろう'), _block(1, 'うん')],
    ];
    script =
        MangaAudioScript(
            lines: <MangaScriptLine>[
              MangaScriptLine(
                page: 0,
                blocks: const <int>[0],
                speaker: '佐藤翼',
                kind: CastLineKind.spoken,
              ),
              MangaScriptLine(
                page: 0,
                blocks: const <int>[1],
                speaker: '鈴木翼',
                kind: CastLineKind.spoken,
              ),
            ],
          )
          ..substitutions = const <CastTextSubstitution>[
            CastTextSubstitution.name(
              written: '翼',
              reading: 'つばさ',
              character: '佐藤翼',
            ),
            CastTextSubstitution.name(
              written: '翼',
              reading: 'よく',
              character: '鈴木翼',
            ),
          ];
  });

  Future<CastNameReferentSummary> run({
    required CastNameReferentAsk ask,
    required Future<bool> Function() save,
  }) => resolveAndSaveMangaNameReferents(
    script: script,
    pageBlocks: pages,
    roster: const <TtsCastCharacter>[],
    ask: ask,
    saveIfCurrent: save,
  );

  const String reply = '{"refs":[{"line":1,"name":"翼","character":"鈴木翼"}]}';

  test('判出来的写回演出稿并存一次', () async {
    int saves = 0;
    final CastNameReferentSummary done = await run(
      ask: (String system, String user) async => reply,
      save: () async {
        saves++;
        return true;
      },
    );
    expect(done, (asked: 1, resolved: 1, failure: null));
    expect(saves, 1);
    expect(script.lines[0].nameRefs, <String, String>{'翼': '鈴木翼'});
  });

  test('这卷被别处存过：报 stale（调用方重读）', () async {
    final CastNameReferentSummary done = await run(
      ask: (String system, String user) async => reply,
      save: () async => false,
    );
    expect(done.failure, kMangaNameReferentStale);
    expect(done.resolved, 0);
  });

  test('AI 失败带短码；什么都没判出来就不存', () async {
    int saves = 0;
    final CastNameReferentSummary done = await run(
      ask: (String system, String user) async =>
          throw const AiChatFailure('rate_limited'),
      save: () async {
        saves++;
        return true;
      },
    );
    expect(done.failure, 'rate_limited');
    expect(saves, 0);
    expect(script.lines[0].nameRefs, isEmpty);
  });
}
