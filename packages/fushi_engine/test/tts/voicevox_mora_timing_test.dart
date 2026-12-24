import 'package:fushi_engine/tts/providers/voicevox_mora_timing.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:test/test.dart';

Map<String, Object?> _mora(
  String text, {
  double? consonant,
  double vowel = 0.16,
  double pitch = 5.5,
}) => <String, Object?>{
  'text': text,
  'consonant': consonant == null ? null : 'k',
  'consonant_length': consonant,
  'vowel': 'a',
  'vowel_length': vowel,
  'pitch': pitch,
};

Map<String, Object?> _phrase(
  List<Map<String, Object?>> moras, {
  double? pause,
  bool interrogative = false,
}) => <String, Object?>{
  'moras': moras,
  'accent': 1,
  'pause_mora': pause == null
      ? null
      : <String, Object?>{
          'text': '、',
          'vowel': 'pau',
          'vowel_length': pause,
          'pitch': 0.0,
        },
  'is_interrogative': interrogative,
};

Map<String, Object?> _query(
  List<Map<String, Object?>> phrases, {
  double speed = 1,
  Map<String, Object?> extra = const <String, Object?>{},
}) => <String, Object?>{
  'accent_phrases': phrases,
  'speedScale': speed,
  'prePhonemeLength': 0.16,
  'postPhonemeLength': 0.16,
  ...extra,
};

/// 每个音拍 100 毫秒，`/` 是停顿。
List<VoicevoxMora> _seq(List<String> kana) => <VoicevoxMora>[
  for (int i = 0; i < kana.length; i++)
    (
      kana: kana[i],
      startMs: i * 100,
      endMs: (i + 1) * 100,
      isPause: kana[i] == '/',
    ),
];

Map<String, (int, int)> _located(String text, List<String> kana) =>
    <String, (int, int)>{
      for (final TtsBoundary b in locateVoicevoxMoras(text, _seq(kana)))
        text.substring(b.textOffset, b.textOffset + b.textLength): (
          b.offsetMs,
          b.offsetMs + b.durationMs,
        ),
    };

void main() {
  group('音拍时间轴', () {
    test('首尾静音、辅音 + 元音、停顿按顺序累加', () {
      // 0.16 秒 = 15 帧、0.08 秒 = 7.5 → 8 帧（85 毫秒）。
      final ({List<VoicevoxMora> moras, int totalMs}) t = voicevoxMoraTimeline(
        _query(<Map<String, Object?>>[
          _phrase(<Map<String, Object?>>[
            _mora('カ', consonant: 0.16),
            _mora('イ'),
          ], pause: 0.32),
          _phrase(<Map<String, Object?>>[_mora('ア')]),
        ]),
      );
      expect(
        t.moras.map((VoicevoxMora m) => (m.kana, m.startMs, m.endMs)),
        <(String, int, int)>[
          ('カ', 160, 480),
          ('イ', 480, 640),
          ('、', 640, 960),
          ('ア', 960, 1120),
        ],
      );
      expect(t.moras[2].isPause, isTrue);
      expect(t.totalMs, 1280);
    });

    test('语速、停顿长度与倍率、疑问句尾升调', () {
      final ({List<VoicevoxMora> moras, int totalMs}) t = voicevoxMoraTimeline(
        _query(
          <Map<String, Object?>>[
            _phrase(<Map<String, Object?>>[_mora('ア', vowel: 0.32)], pause: 9),
            _phrase(<Map<String, Object?>>[
              _mora('イ', vowel: 0.32),
            ], interrogative: true),
          ],
          speed: 2,
          extra: <String, Object?>{'pauseLength': 0.32, 'pauseLengthScale': 2},
        ),
      );
      expect(t.moras[0].endMs - t.moras[0].startMs, 160);
      expect(t.moras[1].endMs - t.moras[1].startMs, 320);
      // 0.16 秒 + 升调 0.15 / 2 秒（7 帧）。
      expect(t.moras[2].endMs - t.moras[2].startMs, closeTo(235, 1));
    });

    test('推算的总时长与音频对不上（AivisSpeech 的占位 0）就不给边界', () {
      final Map<String, Object?> dummy = _query(<Map<String, Object?>>[
        _phrase(<Map<String, Object?>>[
          _mora('ア', vowel: 0),
          _mora('イ', vowel: 0),
        ]),
      ]);
      expect(
        voicevoxBoundaries(text: 'あい', query: dummy, audioMs: 900),
        isEmpty,
      );
      final Map<String, Object?> real = _query(<Map<String, Object?>>[
        _phrase(<Map<String, Object?>>[_mora('ア'), _mora('イ')]),
      ]);
      expect(
        voicevoxBoundaries(text: 'あい', query: real, audioMs: 640),
        hasLength(2),
      );
      expect(
        voicevoxBoundaries(text: 'あい', query: real, audioMs: null),
        isEmpty,
      );
    });
  });

  group('音拍对回原文', () {
    test('汉字吃掉两侧假名之间的读音，助词は读ワ', () {
      expect(
        _located('吾輩は猫である。', <String>[
          'ワ', 'ガ', 'ハ', 'イ', 'ワ', 'ネ', 'コ', 'デ', 'ア', 'ル', //
        ]),
        <String, (int, int)>{
          '吾輩': (0, 400),
          'は': (400, 500),
          '猫': (500, 700),
          'で': (700, 800),
          'あ': (800, 900),
          'る': (900, 1000),
        },
      );
    });

    test('停顿归标点，不算进两边的字', () {
      final Map<String, (int, int)> t = _located('今日、行く？', <String>[
        'キョ', 'オ', '/', 'イ', 'ク', //
      ]);
      expect(t['今日'], (0, 200));
      expect(t['行'], (300, 400));
      expect(t['く'], (400, 500));
      expect(t.containsKey('、'), isFalse);
    });

    test('拗音两个字一拍，促音 / 长音各一拍', () {
      expect(
        _located('ちょっとおうちへカードを', <String>[
          'チョ', 'ッ', 'ト', 'オ', 'ウ', 'チ', 'エ', 'カ', 'ア', 'ド', 'オ', //
        ]),
        <String, (int, int)>{
          'ちょ': (0, 100),
          'っ': (100, 200),
          'と': (200, 300),
          'お': (300, 400),
          'う': (400, 500),
          'ち': (500, 600),
          'へ': (600, 700),
          'カ': (700, 800),
          'ー': (800, 900),
          'ド': (900, 1000),
          'を': (1000, 1100),
        },
      );
    });

    test('数字和拉丁字也能分到读音', () {
      final Map<String, (int, int)> t = _located('AIが2024年に', <String>[
        'エ', 'エ', 'ア', 'イ', 'ガ', 'ニ', 'セ', 'ン', 'ニ', 'ジュ', 'ウ', //
        'ヨ', 'ネ', 'ン', 'ニ',
      ]);
      expect(t['AI'], (0, 400));
      expect(t['が'], (400, 500));
      expect(t['2024年'], (500, 1400));
      expect(t['に'], (1400, 1500));
    });
  });
}
