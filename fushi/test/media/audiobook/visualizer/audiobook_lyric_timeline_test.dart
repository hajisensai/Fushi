// tests-for-changes: fushi/lib/src/media/audiobook/visualizer/**

import 'dart:typed_data';

import 'package:flutter/widgets.dart' show MemoryImage;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_illustrations.dart';
import 'package:fushi/src/media/audiobook/visualizer/audiobook_lyric_timeline.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart'
    show BookMood;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart'
    show LyricVisualizerIllustration;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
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

TtsCastLine _by(String speaker, [CastEmotion? emotion]) =>
    TtsCastLine(speaker: speaker, source: TtsCastSource.llm, emotion: emotion);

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

  group('没对上正文的字幕按字幕自己认', () {
    final TtsCast cast = TtsCast(
      annotatedSections: <int>{0},
      lines: <String, TtsCastLine>{ttsLineKey(0, 0): _by('花子')},
    );
    cast.setCueSpeaker(ttsCueKey(0, 1000, '第一章'), kTtsNarrator);
    cast.setCueSpeaker(
      ttsCueKey(0, 2000, '「おい」'),
      '太郎',
      emotion: CastEmotion.anger,
    );
    final AudiobookSpeakerIndex speakers = AudiobookSpeakerIndex.of(cast);

    List<String> who(List<AudioCue> cues) {
      final AudiobookLyricTimeline t = _build(cues, speakers: speakers);
      return <String>[
        for (final LyricLine l in t.timeline.lines)
          t.timeline.agents[l.agent!].id,
      ];
    }

    test('报幕归旁白、加词归角色、带情绪；行号变了照样认得', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, '「そうだね」', end: 5),
        _cue(7, '第一章', startMs: 1000),
        _cue(8, ' 「おい」 ', startMs: 2000),
      ];
      expect(who(cues), <String>['花子', kTtsNarrator, '太郎']);
      expect(speakers.speakers, unorderedEquals(<String>['花子', '太郎']));
      expect(_build(cues, speakers: speakers).lineMoods, <int, BookMood?>{
        2: BookMood.angry,
      });
    });

    test('文字或时间对不上的不认，照旧按引号分', () {
      expect(
        who(<AudioCue>[
          _cue(0, '「おい」', startMs: 2100),
          _cue(1, '「おいおい」', startMs: 2000),
        ]),
        everyElement(kTtsUnknown),
      );
    });

    test('重新匹配后对上了正文：正文那一句标过就用正文的', () {
      expect(who(<AudioCue>[_cue(0, '「おい」', end: 3, startMs: 2000)]), <String>[
        '花子',
      ]);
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

    test('情绪取自那位说话人重叠最多的那一行', () {
      final AudiobookSpeakerIndex moods = AudiobookSpeakerIndex.of(
        TtsCast(
          annotatedSections: <int>{0},
          lines: <String, TtsCastLine>{
            ttsLineKey(0, 0): _by('花子', CastEmotion.anger),
            ttsLineKey(0, 10): _by('太郎', CastEmotion.sadness),
            ttsLineKey(0, 14): _by('太郎', CastEmotion.joy),
            ttsLineKey(0, 30): _by('太郎'),
            ttsLineKey(1, 5): _by('花子', CastEmotion.joy),
          },
        ),
      );
      expect(moods.lineFor(0, 0, 10), (
        speaker: '花子',
        emotion: CastEmotion.anger,
      ));
      expect(moods.lineFor(0, 6, 30), (
        speaker: '太郎',
        emotion: CastEmotion.joy,
      ));
      expect(moods.lineFor(0, 30, 40), (speaker: '太郎', emotion: null));
      expect(moods.lineFor(1, 5, 9)!.emotion, CastEmotion.joy);
      expect(moods.lineFor(1, 6, 9), isNull);
    });

    test('标注过情绪的句子进时间轴，按行下标；对不上表情的记为 null，没标注的不记', () {
      final AudiobookLyricTimeline t = _build(
        <AudioCue>[
          _cue(0, ''),
          _cue(1, '「そうだね」', start: 0, end: 10),
          _cue(2, '「あはは」', start: 10, end: 20),
          _cue(3, '「え？」', start: 20, end: 30),
          _cue(4, '「ありがとう」', start: 30, end: 40),
          _cue(5, '「帰れ」', start: 40, end: 50),
        ],
        speakers: AudiobookSpeakerIndex.of(
          TtsCast(
            annotatedSections: <int>{0},
            lines: <String, TtsCastLine>{
              ttsLineKey(0, 0): _by('花子', CastEmotion.joy),
              ttsLineKey(0, 10): _by('花子', CastEmotion.joy),
              ttsLineKey(0, 20): _by('花子', CastEmotion.surprise),
              ttsLineKey(0, 30): _by('花子'),
              ttsLineKey(0, 40): _by('花子', CastEmotion.anger),
            },
          ),
        ),
      );
      expect(t.cueIndices.first, 1);
      expect(t.lineMoods, <int, BookMood?>{
        0: BookMood.smile,
        1: BookMood.laugh,
        2: null,
        4: BookMood.angry,
      });
    });

    test('角色按全书台词数排', () {
      expect(index.speakers, <String>['太郎', '花子']);
    });

    Set<String> leads(AudiobookLyricTimeline t) => <String>{
      for (final int a in t.leadAgents) t.timeline.agents[a].name,
    };

    final List<AudioCue> cues = <AudioCue>[
      _cue(0, '「一」', start: 10, end: 14),
      _cue(1, '「二」', start: 14, end: 20),
      _cue(2, '「三」', start: 20, end: 40),
      _cue(3, '「四」', section: 1, start: 5, end: 9),
    ];

    test('主角按章定：不同章可以是不同的人；同一个人的下标全书稳定', () {
      final AudiobookLyricTimeline first = _build(
        cues.sublist(0, 3),
        speakers: index,
      );
      final AudiobookLyricTimeline second = _build(
        cues,
        start: 3,
        speakers: index,
      );
      expect(leads(first), <String>{'太郎'});
      expect(leads(second), <String>{'花子'});
      expect(
        second.timeline.lines.single.agent,
        first.timeline.lines.first.agent,
        reason: '换章、换边都不换头像',
      );
    });

    test('制作页指定的主角优先，可多位；这一段没开口就换成这段台词最多的', () {
      Set<String> picked(List<String> names) => leads(
        _build(
          cues.sublist(0, 3),
          speakers: AudiobookSpeakerIndex.of(
            TtsCast(
              annotatedSections: <int>{0},
              lines: cast.lines,
              leads: <int, List<String>>{0: names},
            ),
          ),
        ),
      );
      expect(picked(<String>['花子']), <String>{'花子'});
      expect(picked(<String>['太郎', '花子']), <String>{'太郎', '花子'});
      expect(picked(<String>['次郎']), <String>{'花子'});
    });
  });

  group('合声', () {
    TtsCastCharacter who(String name, [List<String> aliases = const []]) =>
        TtsCastCharacter(name: name, aliases: aliases);
    AudiobookLyricTimeline built(
      String speaker,
      List<TtsCastCharacter> roster,
    ) => _build(
      <AudioCue>[
        _cue(0, '「お邪魔します」', end: 8),
        _cue(1, '「うん」', start: 8, end: 12),
      ],
      speakers: AudiobookSpeakerIndex.of(
        TtsCast(
          annotatedSections: <int>{0},
          lines: <String, TtsCastLine>{
            ttsLineKey(0, 0): _by(speaker),
            ttsLineKey(0, 8): _by('仙台'),
          },
          roster: <String, TtsCastCharacter>{
            for (final TtsCastCharacter c in roster) c.name: c,
          },
        ),
      ),
    );
    List<String> members(AudiobookLyricTimeline t) => <String>[
      for (final int m
          in t.agentMembers[t.timeline.lines.first.agent] ?? const <int>[])
        t.timeline.agents[m].name,
    ];

    test('连起来的名字拆成里面的每个人，没单独开过口的也有编号', () {
      final List<TtsCastCharacter> roster = <TtsCastCharacter>[
        who('宮城', <String>['志緒理']),
        who('仙台'),
        who('宇都宮舞香'),
      ];
      expect(members(built('宮城・仙台', roster)), <String>['宮城', '仙台']);
      expect(members(built('志緒理+仙台', roster)), <String>['宮城', '仙台']);
      expect(members(built('仙台・宮城・宇都宮舞香', roster)), <String>[
        '仙台',
        '宮城',
        '宇都宮舞香',
      ]);
    });

    test('合声里全是主角才在主角那一侧', () {
      AudiobookLyricTimeline withLeads(List<String> leads) => _build(
        <AudioCue>[
          _cue(0, '「お邪魔します」', end: 8),
          _cue(1, '「うん」', start: 8, end: 12),
        ],
        speakers: AudiobookSpeakerIndex.of(
          TtsCast(
            annotatedSections: <int>{0},
            lines: <String, TtsCastLine>{
              ttsLineKey(0, 0): _by('宮城・仙台'),
              ttsLineKey(0, 8): _by('仙台'),
            },
            leads: <int, List<String>>{0: leads},
            roster: <String, TtsCastCharacter>{
              '宮城': TtsCastCharacter(name: '宮城'),
              '仙台': TtsCastCharacter(name: '仙台'),
            },
          ),
        ),
      );
      Set<String?> right(AudiobookLyricTimeline t) => <String?>{
        for (final int a in t.leadAgents) t.timeline.agents[a].name,
      };
      expect(right(withLeads(<String>['仙台'])), <String>{'仙台'});
      expect(right(withLeads(<String>['宮城', '仙台'])), <String>{
        '宮城',
        '仙台',
        '宮城・仙台',
      });
    });

    test('本来就带「・」的人名、有一段认不出的不拆', () {
      expect(
        members(
          built('ジョン・スミス', <TtsCastCharacter>[
            who('ジョン・スミス', <String>['ジョン', 'スミス']),
          ]),
        ),
        isEmpty,
      );
      expect(members(built('謎の人・仙台', <TtsCastCharacter>[who('仙台')])), isEmpty);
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

  group('书中插画', () {
    LyricsIllustration pic(int chapter, int offset) => LyricsIllustration(
      key: 'p$chapter-$offset',
      position: LyricsBookPosition(chapter, offset),
      image: MemoryImage(Uint8List(0)),
      aspect: 0.7,
    );
    final List<LyricsIllustration> items = <LyricsIllustration>[
      pic(0, 0), // 彩页：第一句之前
      pic(1, 15), // 第 1 章中间
      pic(1, 90), // 第 1 章最后一句之后
      pic(2, 0), // 第 2 章章首
      pic(3, 0), // 全书最后一句之后
    ];
    final List<AudioCue> cues = <AudioCue>[
      _cue(0, 'a', section: 1, start: 5, end: 10),
      _cue(1, '？'),
      _cue(2, 'b', section: 1, start: 20, end: 30),
      _cue(3, 'c', section: 2, start: 5, end: 10),
    ];
    LyricsBookPosition? positionOf(AudioCue c) {
      final SubtitleRematchFragment? f = SubtitleRematchCodec.tryDecode(
        c.textFragmentId,
      );
      return f == null
          ? null
          : LyricsBookPosition(f.sectionIndex, f.normCharStart);
    }

    List<({int cue, int item})> marks(int start, int end) =>
        audiobookIllustrationMarks(
          start: start,
          end: end,
          positionOf: (int i) => positionOf(cues[i]),
          items: items,
        );

    test('挂在第一句位置不早于它的 cue 上；章末的图归下一章开头；每张只出现一次', () {
      expect(marks(0, 3), <({int cue, int item})>[
        (cue: 0, item: 0),
        (cue: 2, item: 1),
      ]);
      expect(marks(3, 4), <({int cue, int item})>[
        (cue: 3, item: 2),
        (cue: 3, item: 3),
      ]);
    });

    test('时间与那句一致，id 是插图表下标', () {
      final AudiobookLyricTimeline t = buildAudiobookLyricTimeline(
        cues: cues,
        start: 0,
        end: 3,
        textOf: (AudioCue c) => c.text,
        globalMsOf: (AudioCue c) => c.startMs,
        illustrations: items,
        positionOf: positionOf,
      );
      expect(
        t.illustrations.map((LyricVisualizerIllustration i) => (i.id, i.atMs)),
        <(int, int)>[(0, 0), (1, 2000)],
      );
      expect(t.illustrations.first.aspect, 0.7);
    });
  });

  group('逐字时间', () {
    List<(String, int, int)> syllables(AudioCue cue) =>
        _build(<AudioCue>[_cue(0, '前。'), cue]).timeline.lines.last.syllables
            .map((LyricSyllable s) => (s.text, s.startMs, s.endMs))
            .toList();

    test('有就用真实时间，一字一个，行内时间加上句首', () {
      final AudioCue cue = _cue(1, 'はい、猫')
        ..tokenTiming = CueTokenTiming(
          tokens: <String>['はい', '猫'],
          offsetsMs: <int>[100, 600],
        );
      expect(syllables(cue), <(String, int, int)>[
        ('は', 1100, 1350),
        ('い', 1350, 1600),
        ('、', 1600, 1600),
        ('猫', 1600, 1800),
      ]);
    });

    test('拉丁词不拆开', () {
      final AudioCue cue = _cue(1, "I can't go")
        ..tokenTiming = CueTokenTiming(
          tokens: <String>['I', "can't", 'go'],
          offsetsMs: <int>[0, 200, 600],
        );
      expect(
        syllables(cue)
            .where(((String, int, int) s) => s.$1.trim().isNotEmpty)
            .map(((String, int, int) s) => (s.$1, s.$2)),
        <(String, int)>[('I', 1000), ("can't", 1200), ('go', 1600)],
      );
    });

    test('没有或对不上原文的整句一段', () {
      expect(syllables(_cue(1, 'はい')), <(String, int, int)>[
        ('はい', 1000, 1800),
      ]);
      final AudioCue wrong = _cue(1, '全然違う文章です')
        ..tokenTiming = CueTokenTiming(
          tokens: <String>['こんにちは'],
          offsetsMs: <int>[0],
        );
      expect(syllables(wrong), hasLength(1));
    });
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
    expect(t.cueIndices, <int>[1, 3], reason: '空句不成行，行号要能查回 cue');
    expect(t.timeline.isSynced, isTrue);
    // 音画同步 +200ms：cue 时间 = 位置 − 200。
    expect(60700 + t.offsetMs(200), 10500);
    expect(t.covers(0), isFalse);
    expect(t.covers(3), isTrue);
  });
}
