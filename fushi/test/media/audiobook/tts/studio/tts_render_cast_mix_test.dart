import 'package:test/test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

TtsPlanSentence _s(int section, int matchStart) => TtsPlanSentence(
  section: section,
  href: 'ch$section.xhtml',
  text: 't$section:$matchStart',
  spokenText: 't$section:$matchStart',
  matchStart: matchStart,
  matchEnd: matchStart + 5,
  studyStart: 0,
  studyEnd: 0,
);

void main() {
  group('选角 → 每句声音', () {
    final List<TtsPlanSentence> plan = <TtsPlanSentence>[
      _s(1, 0),
      _s(1, 10),
      _s(1, 20),
      _s(2, 0),
    ];

    test('台词按角色取声音；旁白 / 没分配声音的角色 / 没标注的句用默认声音', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          ttsLineKey(1, 10): const TtsCastLine(
            speaker: 'Alice',
            source: TtsCastSource.llm,
          ),
          ttsLineKey(1, 20): const TtsCastLine(
            speaker: 'Bob',
            source: TtsCastSource.user,
          ),
          ttsLineKey(2, 0): const TtsCastLine(
            speaker: kTtsNarrator,
            source: TtsCastSource.llm,
          ),
        },
        voices: <String, String>{'Alice': 'voice_alice'},
      );
      expect(
        resolveTtsSentencePresets(
          sentences: plan,
          indices: <int>[0, 1, 2, 3],
          cast: cast,
          defaultPresetId: 'narrator',
        ),
        <int, String>{
          0: 'narrator',
          1: 'voice_alice',
          2: 'narrator',
          3: 'narrator',
        },
      );
    });

    test('旁白也能单独分配声音；只解析要求的下标', () {
      final TtsCast cast = TtsCast(
        voices: <String, String>{kTtsNarrator: 'voice_narr'},
      );
      expect(
        resolveTtsSentencePresets(
          sentences: plan,
          indices: <int>[3],
          cast: cast,
          defaultPresetId: 'default',
        ),
        <int, String>{3: 'voice_narr'},
      );
    });

    test('空选角表 = 全书默认声音', () {
      expect(
        resolveTtsSentencePresets(
          sentences: plan,
          indices: <int>[0, 1],
          cast: TtsCast(),
          defaultPresetId: 'd',
        ).values,
        everyElement('d'),
      );
    });
  });

  test('TtsRenderGate：同时持有不超过容量，释放后按先来后到放行', () async {
    final TtsRenderGate gate = TtsRenderGate(2);
    int active = 0;
    int peak = 0;
    final List<int> order = <int>[];
    Future<void> task(int id) async {
      await gate.acquire();
      active++;
      if (active > peak) peak = active;
      order.add(id);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      active--;
      gate.release();
    }

    await Future.wait(<Future<void>>[for (int i = 0; i < 6; i++) task(i)]);
    expect(peak, 2);
    expect(order, <int>[0, 1, 2, 3, 4, 5]);
  });
}
