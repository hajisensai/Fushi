import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_engine/tts/tts_token_timing.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:test/test.dart';

TtsBoundary _b(int at, int length, int ms, int durationMs) => TtsBoundary(
  textOffset: at,
  textLength: length,
  offsetMs: ms,
  durationMs: durationMs,
);

void main() {
  test('没有边界就没有逐字时间', () {
    expect(
      ttsCueTokenTiming(
        text: 'はい',
        spokenText: 'はい',
        boundaries: const <TtsBoundary>[],
        durationMs: 500,
      ),
      isNull,
    );
  });

  test('句中停顿落在标点上，句尾静音落在句号上', () {
    final CueTokenTiming t = ttsCueTokenTiming(
      text: '今日は、晴れ。',
      spokenText: '今日は、晴れ。',
      boundaries: <TtsBoundary>[
        _b(0, 2, 100, 200),
        _b(2, 1, 300, 100),
        _b(4, 2, 800, 200),
      ],
      durationMs: 1300,
    )!;
    expect(t.tokens.join(), '今日は、晴れ。');
    expect(t.offsetsMs, <int>[100, 200, 300, 400, 800, 900, 1000]);
  });

  test('注音换成读音的句子对回显示原文', () {
    final CueTokenTiming t = ttsCueTokenTiming(
      text: '本気の男',
      spokenText: 'マジのおとこ',
      boundaries: <TtsBoundary>[
        _b(0, 2, 0, 200),
        _b(2, 1, 200, 100),
        _b(3, 3, 300, 300),
      ],
      durationMs: 600,
    )!;
    expect(t.tokens, <String>['本', '気', 'の', '男']);
    expect(t.offsetsMs, <int>[0, 100, 200, 300]);
  });

  test('越界、倒退的边界跳过', () {
    final CueTokenTiming t = ttsCueTokenTiming(
      text: 'はい',
      spokenText: 'はい',
      boundaries: <TtsBoundary>[
        _b(0, 1, 0, 100),
        _b(0, 1, 50, 100),
        _b(1, 1, 100, 100),
        _b(1, 9, 100, 100),
      ],
      durationMs: 200,
    )!;
    expect(t.offsetsMs, <int>[0, 100]);
  });
}
