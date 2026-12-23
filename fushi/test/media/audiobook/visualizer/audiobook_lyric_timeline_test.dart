// tests-for-changes: fushi/lib/src/media/audiobook/visualizer/**

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/tts/cast/cast_first_person.dart' show TtsCastPov;
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_music/fushi_music.dart';

AudioCue _cue(
  int i,
  String text, {
  int section = 0,
  int start = 0,
  int end = 0,
  int file = 0,
  int? startMs,
}) => AudioCue()
  ..bookKey = 'book'
  ..chapterHref = 'c$section.xhtml'
  ..sentenceIndex = i
  ..textFragmentId = end > start
      ? SubtitleRematchCodec.encodeHit(
          sectionIndex: section,
          normCharStart: start,
          normCharEnd: end,
        )
      : ''
  ..text = text
  ..startMs = startMs ?? i * 1000
  ..endMs = (startMs ?? i * 1000) + 800
  ..audioFileIndex = file;

TtsCastLine _by(String speaker) =>
    TtsCastLine(speaker: speaker, source: TtsCastSource.llm);

AudiobookLyricTimeline _build(
  List<AudioCue> cues, {
  AudiobookSpeakerIndex? speakers,
  int start = 0,
}) => buildAudiobookLyricTimeline(
  cues: cues,
  start: start,
  end: cues.length,
  textOf: (AudioCue c) => c.text,
  globalMsOf: (AudioCue c) => c.audioFileIndex * 60000 + c.startMs,
  speakers: speakers,
);

void main() {
  group('窗口', () {
    ({int start, int end}) at(
      List<int?> chapters,
      int current, {
      int maxLines = 1000,
    }) => audiobookVisualizerWindow(
      count: chapters.length,
      current: current,
      chapterOf: (int i) => chapters[i],
      maxLines: maxLines,
    );

    test('取当前句所在章的连续一段', () {
      const List<int?> c = <int?>[0, 0, 1, 1, 1, 2];
      expect(at(c, 0), (start: 0, end: 2));
      expect(at(c, 3), (start: 2, end: 5));
      expect(at(c, 5), (start: 5, end: 6));
      expect(at(c, 99), (start: 5, end: 6));
      expect(at(const <int?>[], 0), (start: 0, end: 0));
    });

    test('认不出章的句子跟着前一章；每句只属于一个窗口', () {
      const List<int?> c = <int?>[null, 0, null, 0, null, 1, null, null];
      for (int i = 0; i < c.length; i++) {
        final ({int start, int end}) w = at(c, i);
        expect(w, i < 5 ? (start: 0, end: 5) : (start: 5, end: 8));
      }
    });

    test('超长的章切成固定的块', () {
      final List<int?> c = List<int?>.filled(25, 7);
      expect(at(c, 9, maxLines: 10), (start: 0, end: 10));
      expect(at(c, 10, maxLines: 10), (start: 10, end: 20));
      expect(at(c, 24, maxLines: 10), (start: 20, end: 25));
    });
  });

  group('引号判台词', () {
    test('引号里的字过半算台词；「と言った」跟在后面仍算台词', () {
      expect(
        audiobookDialogueFlags(<String>[
          '彼は笑った。',
          '「そうだね」',
          '「今日はいい天気だね」と言った。',
          '彼女は「はい」とだけ答えて部屋を出ていった。',
        ]),
        <bool>[false, true, true, false],
      );
    });

    test('一段引号被切成几句仍都是台词；漏了闭引号不会拖到整章', () {
      expect(
        audiobookDialogueFlags(<String>['「待って。', 'まだ早い。', '行くな」', '風が吹く。']),
        <bool>[true, true, true, false],
      );
      final List<bool> f = audiobookDialogueFlags(<String>[
        '「閉じ忘れ。',
        for (int i = 0; i < 40; i++) '地の文。',
      ]);
      expect(f.first, isTrue);
      expect(f.last, isFalse);
      expect(f.where((bool b) => b).length, kAudiobookQuoteMaxCues);
    });
  });

  group('选角表认说话人', () {
    final TtsCast cast = TtsCast(
      annotatedSections: <int>{0},
      lines: <String, TtsCastLine>{
        ttsLineKey(0, 0): _by(kTtsNarrator),
        ttsLineKey(0, 10): _by('花子'),
        ttsLineKey(0, 20): _by('太郎'),
        ttsLineKey(0, 40): _by('太郎'),
        ttsLineKey(1, 5): _by('花子'),
      },
    );
    final AudiobookSpeakerIndex index = AudiobookSpeakerIndex.of(cast);

    test('句子边界对不齐时取重叠最多的那行', () {
      expect(index.speakerFor(0, 0, 10), kTtsNarrator);
      expect(index.speakerFor(0, 8, 18), '花子');
      expect(index.speakerFor(0, 12, 50), '太郎');
      expect(index.speakerFor(0, 45, 60), '太郎');
    });

    test('没标注过的章只认起点相同的手改行', () {
      expect(index.speakerFor(1, 5, 9), '花子');
      expect(index.speakerFor(1, 6, 9), isNull);
      expect(index.speakerFor(3, 0, 9), isNull);
    });

    test('角色按全书台词数排', () {
      expect(index.speakers, <String>['太郎', '花子']);
    });

    Set<String> leads(AudiobookLyricTimeline t) => <String>{
      for (final int a in t.leadAgents) t.timeline.agents[a].name,
    };

    test('主角按这一章定：没记叙述者取本章台词最多的，不看全书', () {
      // 全书太郎台词最多，但第 0 章的这一段花子说得多。
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, '「一」', start: 10, end: 14),
        _cue(1, '「二」', start: 14, end: 20),
        _cue(2, '「三」', start: 20, end: 40),
      ];
      final AudiobookLyricTimeline t = _build(cues, speakers: index);
      expect(leads(t), <String>{'花子'});
      final AudiobookLyricTimeline tail = _build(
        cues,
        start: 2,
        speakers: index,
      );
      expect(leads(tail), <String>{'太郎'});
      expect(
        tail.timeline.lines.single.agent,
        t.timeline.lines.last.agent,
        reason: '同一个人的下标全书稳定，换章不换头像',
      );
    });

    test('记了第一人称叙述者就是他；多位都算主角；没开口的不算', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, '「一」', start: 10, end: 14),
        _cue(1, '「二」', start: 14, end: 20),
        _cue(2, '「三」', start: 20, end: 40),
      ];
      Set<String> withPov(List<String> names) => leads(
        _build(
          cues,
          speakers: AudiobookSpeakerIndex.of(
            TtsCast(
              annotatedSections: <int>{0},
              lines: cast.lines,
              pov: <int, List<TtsCastPov>>{
                0: <TtsCastPov>[
                  for (final String n in names) TtsCastPov(name: n),
                ],
              },
            ),
          ),
        ),
      );
      expect(withPov(<String>['太郎']), <String>{'太郎'});
      expect(withPov(<String>['太郎', '花子']), <String>{'太郎', '花子'});
      expect(withPov(<String>['次郎']), <String>{'花子'});
    });
  });

  test('没有选角：台词一侧、旁白一侧，都不标名字', () {
    final AudiobookLyricTimeline t = _build(<AudioCue>[
      _cue(0, '彼は笑った。'),
      _cue(1, '「そうだね」'),
    ]);
    expect(t.timeline.lines.map((LyricLine l) => l.agent), <int>[
      kAudiobookNarratorAgent,
      kAudiobookDialogueAgent,
    ]);
    expect(t.leadAgents, <int>{kAudiobookDialogueAgent});
    expect(t.timeline.agents.every((LyricAgent a) => a.name.isEmpty), isTrue);
  });

  test('行时间从窗口首句起算，跨音频文件连续；偏移把全书位置换回来', () {
    final List<AudioCue> cues = <AudioCue>[
      _cue(0, '前の章。'),
      _cue(1, '一。', startMs: 50000),
      _cue(2, ' \n '),
      _cue(3, '二\n 行。', file: 1, startMs: 500),
    ];
    final AudiobookLyricTimeline t = _build(cues, start: 1);
    expect(t.baseMs, 50000);
    expect(t.timeline.lines.map((LyricLine l) => l.text), <String>[
      '一。',
      '二 行。',
    ]);
    expect(t.timeline.lines.map((LyricLine l) => l.startMs), <int>[0, 10500]);
    expect(t.timeline.isSynced, isTrue);
    // 音画同步 +200ms：cue 时间 = 位置 − 200。
    expect(60700 + t.offsetMs(200), 10500);
    expect(t.covers(0), isFalse);
    expect(t.covers(3), isTrue);
  });
}
