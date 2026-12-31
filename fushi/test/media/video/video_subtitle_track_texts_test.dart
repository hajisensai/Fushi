// 反馈 di6Ket2Np7：制卡句时间窗内主 / 副字幕流各自的原文（`{primary-subtitle}` /
// `{secondary-subtitle}`）。钉 [video_subtitle_track_texts.dart] 的取法：播放器轴比对
// （两条流各按自己的调轴）、重叠至少占较短者一半、同时显示的多行合一句、多句换行。
import 'package:test/test.dart';
import 'package:fushi/src/media/video/video_subtitle_track_texts.dart';
import 'package:fushi_anki/fushi_anki_core.dart'
    show SubtitleCueTiming, SubtitleTrackTexts;
import 'package:fushi_audio/fushi_audio.dart';

int _seq = 0;

AudioCue _cue(String text, int startMs, int endMs, {SubtitleMarkup? markup}) {
  final AudioCue cue = AudioCue()
    ..bookKey = 'video/1'
    ..chapterHref = 'video://default'
    ..sentenceIndex = _seq++
    ..textFragmentId = ''
    ..text = text
    ..startMs = startMs
    ..endMs = endMs
    ..audioFileIndex = 0;
  cue.markup = markup;
  return cue;
}

const SubtitleCueStyle _style = SubtitleCueStyle(
  fontName: 'Arial',
  fontSizePx: 48,
  primaryColorArgb: 0xFFFFFFFF,
);

AudioCue _assLine(String text, int startMs, int endMs, double y) => _cue(
  text,
  startMs,
  endMs,
  markup: SubtitleMarkup(
    plainText: text,
    spans: const <SubtitleSpan>[],
    posFraction: SubtitlePos(0.5, y),
    cueStyle: _style,
    playResY: 720,
  ),
);

String? _text(
  List<AudioCue> cues, {
  int delayMs = 0,
  required int start,
  required int end,
}) => subtitleStreamTextInWindow(
  cues: cues,
  delayMs: delayMs,
  windowStartMs: start,
  windowEndMs: end,
);

/// 一段逐帧招牌字：每帧 40ms，首尾相接。
List<AudioCue> _signFrames(String text, int startMs, int count) => <AudioCue>[
  for (int i = 0; i < count; i++)
    _cue(
      text,
      startMs + i * 40,
      startMs + (i + 1) * 40,
      markup: SubtitleMarkup(
        plainText: text,
        spans: const <SubtitleSpan>[],
        posFraction: SubtitlePos(i / 100, 0.2),
        cueStyle: _style,
        signRun: SubtitleSignRun(
          head: startMs,
          startMs: startMs,
          endMs: startMs + count * 40,
        ),
      ),
    ),
];

void main() {
  // 拍板台 es5nO0TAgR：几十帧的招牌字在卡上只写一次。
  test('逐帧招牌字只算一条，时间取整段', () {
    final List<AudioCue> cues = <AudioCue>[
      ..._signFrames('紧拥', 1000, 50),
      _cue('台词', 1500, 2500),
    ];
    expect(_text(cues, start: 1000, end: 3000), '紧拥\n台词');
    final List<SubtitleCueTiming> timings = subtitleCueTimingsAround(
      cues: cues,
      delayMs: 100,
      windowStartMs: 1000,
      windowEndMs: 3000,
    );
    expect(
      <(String, int, int)>[
        for (final SubtitleCueTiming t in timings) (t.text, t.startMs, t.endMs),
      ],
      <(String, int, int)>[('紧拥', 1100, 3100), ('台词', 1600, 2600)],
    );
  });

  group('subtitleStreamTextInWindow', () {
    test('断句错开几百毫秒的译文照样取到；只擦到窗边的邻句不算', () {
      final List<AudioCue> zh = <AudioCue>[
        _cue('上一句', 7000, 10200), // 与窗只重叠 200ms：擦边
        _cue('这一句', 10300, 13900), // 与窗大部分重叠
        _cue('下一句', 13800, 16000), // 与窗只重叠 200ms：擦边
      ];
      expect(_text(zh, start: 10000, end: 14000), '这一句');
    });

    test('一句被拆成两条短 cue → 两条都算，按顺序换行连接', () {
      final List<AudioCue> zh = <AudioCue>[
        _cue('前半', 10000, 11800),
        _cue('后半', 11800, 14000),
      ];
      expect(_text(zh, start: 10000, end: 14000), '前半\n后半');
    });

    test('一条长 cue 盖住整句（重叠占窗的全部）也算', () {
      final List<AudioCue> zh = <AudioCue>[_cue('长句译文', 8000, 20000)];
      expect(_text(zh, start: 10000, end: 14000), '长句译文');
    });

    test('调轴：cue 坐标 + delayMs 才是播放器轴', () {
      final List<AudioCue> zh = <AudioCue>[
        _cue('A', 9000, 13000),
        _cue('B', 13000, 17000),
      ];
      // 无调轴时窗 [13000, 17000) 命中 B；同一条流调轴 -4000ms 后 B 落到 [9000, 13000)。
      expect(_text(zh, start: 13000, end: 17000), 'B');
      expect(_text(zh, delayMs: -4000, start: 9000, end: 13000), 'B');
    });

    test('同时显示的多行（ASS 拆行）合成一句，不是两句', () {
      final List<AudioCue> ja = <AudioCue>[
        _assLine('一行目', 10000, 14000, 0.8),
        _assLine('二行目', 10000, 14000, 0.9),
      ];
      expect(_text(ja, start: 10000, end: 14000), '一行目 二行目');
    });

    test('窗非正 / 流为空 / 只有空白正文 → null', () {
      final List<AudioCue> zh = <AudioCue>[_cue('x', 0, 1000)];
      expect(_text(zh, start: 0, end: 0), isNull);
      expect(_text(zh, start: 500, end: 100), isNull);
      expect(_text(const <AudioCue>[], start: 0, end: 1000), isNull);
      expect(
        _text(<AudioCue>[_cue('  ', 0, 1000)], start: 0, end: 1000),
        isNull,
      );
    });
  });

  group('subtitleTrackTextsInWindow', () {
    test('主副两条流各按自己的调轴比，分别落进 primary / secondary', () {
      final SubtitleTrackTexts? texts = subtitleTrackTextsInWindow(
        primaryCues: <AudioCue>[_cue('日本語の文', 10000, 14000)],
        primaryDelayMs: 0,
        // 副字幕文件整体早了 1500ms，用户给副轨单独调了 +1500ms。
        secondaryCues: <AudioCue>[
          _cue('中文句子', 8500, 12500),
          _cue('无关', 12500, 16000),
        ],
        secondaryDelayMs: 1500,
        windowStartMs: 10000,
        windowEndMs: 14000,
      );
      expect(
        texts?.withoutCues,
        const SubtitleTrackTexts(primary: '日本語の文', secondary: '中文句子'),
      );
    });

    test('逐句时间：主字幕流、已计入字幕延迟，比窗宽一段供引擎按最终片段裁', () {
      List<SubtitleCueTiming>? cues({List<AudioCue>? primary}) =>
          subtitleTrackTextsInWindow(
            primaryCues:
                primary ??
                <AudioCue>[
                  _cue('前', 7000, 9000),
                  _cue(' 今 ', 9500, 13500),
                  _cue('遠', 500000, 501000),
                ],
            primaryDelayMs: 500,
            secondaryCues: <AudioCue>[_cue('译', 9500, 13500)],
            secondaryDelayMs: 0,
            windowStartMs: 10000,
            windowEndMs: 14000,
          )?.cues;
      expect(cues(), const <SubtitleCueTiming>[
        SubtitleCueTiming(text: '前', startMs: 7500, endMs: 9500),
        SubtitleCueTiming(text: '今', startMs: 10000, endMs: 14000),
      ]);
      expect(cues(primary: const <AudioCue>[]), const <SubtitleCueTiming>[
        SubtitleCueTiming(text: '译', startMs: 9500, endMs: 13500),
      ], reason: '没有主字幕才取副字幕流');
    });

    test('只开了主字幕 → secondary 为 null；两条都取不到 → 整体 null', () {
      expect(
        subtitleTrackTextsInWindow(
          primaryCues: <AudioCue>[_cue('主', 0, 1000)],
          primaryDelayMs: 0,
          secondaryCues: const <AudioCue>[],
          secondaryDelayMs: 0,
          windowStartMs: 0,
          windowEndMs: 1000,
        )?.withoutCues,
        const SubtitleTrackTexts(primary: '主'),
      );
      expect(
        subtitleTrackTextsInWindow(
          primaryCues: <AudioCue>[_cue('主', 500000, 501000)],
          primaryDelayMs: 0,
          secondaryCues: const <AudioCue>[],
          secondaryDelayMs: 0,
          windowStartMs: 0,
          windowEndMs: 1000,
        ),
        isNull,
      );
    });
  });
}
