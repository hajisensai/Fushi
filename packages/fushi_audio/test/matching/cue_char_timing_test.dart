import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:test/test.dart';

CueTokenTiming _t(List<String> tokens, List<int> offsets) =>
    CueTokenTiming(tokens: tokens, offsetsMs: offsets);

List<CueCharTime>? _times(
  String text,
  CueTokenTiming? timing,
  int durationMs,
) => cueCharTimesBatch(<CueCharTimingRequest>[
  (text: text, timing: timing, durationMs: durationMs),
]).single;

/// 逐字时间 → 该字当时的 (起, 止)。
Map<String, (int, int)> _byChar(String text, List<CueCharTime> times) =>
    <String, (int, int)>{
      for (int i = 0; i < text.length; i++)
        text[i]: (times[i].startMs, times[i].endMs),
    };

void main() {
  test('同字取自己的时间，多字 token 内均分', () {
    final List<CueCharTime> t = _times(
      'そうだね',
      _t(<String>['そう', 'だ', 'ね'], <int>[100, 500, 900]),
      1000,
    )!;
    expect(t, <CueCharTime>[
      (startMs: 100, endMs: 300),
      (startMs: 300, endMs: 500),
      (startMs: 500, endMs: 900),
      (startMs: 900, endMs: 1000),
    ]);
  });

  test('原文的标点占住两个字之间的停顿；开头的引号从 0 到第一个字', () {
    const String text = '「はい、うん」';
    final Map<String, (int, int)> t = _byChar(
      text,
      // 识别结果没有标点，但合成的 token 里有：「、」的起点就是停顿的起点。
      _times(
        text,
        _t(<String>['はい', '、', 'うん', '」'], <int>[100, 300, 800, 1000]),
        1200,
      )!,
    );
    expect(t['「'], (0, 100));
    expect(t['い'], (200, 300));
    expect(t['、'], (300, 800));
    expect(t['う'], (800, 900));
    expect(t['」'], (1000, 1200));
  });

  test('汉字对假名：整段对整段，在那段读音的时间里均分', () {
    const String text = '彼女は言った';
    final Map<String, (int, int)> t = _byChar(
      text,
      _times(
        text,
        _t(
          <String>['か', 'の', 'じょ', 'は', 'い', 'っ', 'た'],
          <int>[0, 100, 200, 400, 500, 600, 700],
        ),
        800,
      )!,
    );
    expect(t['彼'], (0, 200));
    expect(t['女'], (200, 400));
    expect(t['は'], (400, 500));
    expect(t['言'], (500, 600));
    expect(t['た'], (700, 800));
  });

  test('原文比听写多出来的字夹在两个锚点之间，时间单调', () {
    const String text = 'あいうえお';
    final List<CueCharTime> t = _times(
      text,
      _t(<String>['あ', 'い', 'お'], <int>[0, 100, 200]),
      300,
    )!;
    int floor = 0;
    for (final CueCharTime c in t) {
      expect(c.startMs, greaterThanOrEqualTo(floor));
      expect(c.endMs, greaterThanOrEqualTo(c.startMs));
      floor = c.startMs;
    }
    expect(t.last, (startMs: 200, endMs: 300));
  });

  test('没有时间、空、对不上的句子为 null，同批其余句子不受影响', () {
    final List<List<CueCharTime>?> out = cueCharTimesBatch(
      <CueCharTimingRequest>[
        (text: 'はい', timing: null, durationMs: 100),
        (
          text: '全然違う文章です',
          timing: _t(<String>['こんにちは'], <int>[0]),
          durationMs: 100,
        ),
        (text: 'はい', timing: _t(<String>['はい'], <int>[0]), durationMs: 100),
        (text: '……', timing: _t(<String>['はい'], <int>[0]), durationMs: 100),
        (text: 'はい', timing: _t(<String>['はい'], <int>[0]), durationMs: 0),
      ],
    );
    expect(out.map((List<CueCharTime>? t) => t != null), <bool>[
      false,
      false,
      true,
      false,
      false,
    ]);
  });

  test('越界 / 为负的 token 时刻夹回 cue 内', () {
    final List<CueCharTime> t = _times(
      'はい',
      _t(<String>['は', 'い'], <int>[-40, 900]),
      500,
    )!;
    expect(t.first.startMs, 0);
    expect(t.last, (startMs: 500, endMs: 500));
  });

  test('改写成以原文为 token 的时间：拼接即原文，星光面的字不拆', () {
    const String text = '𠮟る。';
    final CueTokenTiming t = cueTokenTimingForText(
      text,
      _t(<String>['し', 'か', 'る'], <int>[0, 100, 200]),
      300,
      minMatchRatio: 0,
    )!;
    expect(t.tokens, <String>['𠮟', 'る', '。']);
    expect(t.offsetsMs, <int>[0, 200, 300]);
  });
}
