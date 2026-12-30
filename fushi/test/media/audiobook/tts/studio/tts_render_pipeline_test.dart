import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_tail_check.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_verify.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show AsrCueTokenTiming, AsrPcmChunk;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';

TtsPlanSentence _s(int section, String text, int start, {String? spoken}) =>
    TtsPlanSentence(
      section: section,
      href: 'ch$section.xhtml',
      text: text,
      spokenText: spoken ?? text,
      matchStart: start,
      matchEnd: start + text.length,
      studyStart: 0,
      studyEnd: 0,
    );

AudioCue _cue(int start, int end, String text, {int file = 0}) => AudioCue()
  ..bookKey = 'b'
  ..chapterHref = 'x'
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = text
  ..startMs = start
  ..endMs = end
  ..audioFileIndex = file;

// 构造函数带 length 断言，不能写成 const 字面量。
AsrCueTokenTiming _timing(List<String> tokens, List<int> offsetsMs) =>
    AsrCueTokenTiming(tokens: tokens, offsetsMs: offsetsMs);

void main() {
  test('跨块异常尾声在识别文字完全一致时也保留，正常高音不标记', () async {
    const TtsVerifySentence sentence = TtsVerifySentence(
      planIndex: 7,
      text: 'hello',
      spokenText: 'hello',
      startMs: 0,
      endMs: 2000,
    );
    final Float32List x = Float32List(32000);
    for (int i = 0; i < 16000; i++) {
      x[i] = .1 * math.sin(i * 2 * math.pi * 210 / 16000);
    }
    for (int i = 18400; i < 21600; i++) {
      x[i] = .13 * math.sin(i * 2 * math.pi * 460 / 16000);
    }
    Future<Set<int>> scan() => ttsVocalizationFlags(
      Stream<AsrPcmChunk>.fromIterable(<AsrPcmChunk>[
        AsrPcmChunk(startSample: 0, samples: x.sublist(0, 20000)),
        AsrPcmChunk(startSample: 20000, samples: x.sublist(20000)),
      ]),
      const <TtsVerifySentence>[sentence],
      checkCancelled: () {},
    );
    expect(await scan(), isEmpty);
    final math.Random random = math.Random(4);
    for (int i = 21600; i < 25600; i++) {
      x[i] = .2 * (random.nextDouble() - .5);
    }
    expect(
      await ttsVocalizationFlags(
        Stream<AsrPcmChunk>.value(
          AsrPcmChunk(startSample: 0, samples: x.sublist(0, 31990)),
        ),
        const <TtsVerifySentence>[sentence],
        checkCancelled: () {},
      ),
      <int>{7},
    );
    final Set<int> hits = await scan();
    expect(hits, <int>{7});
    final TtsRenderFlag flag = flagTtsChapterSentences(
      sentences: const <TtsVerifySentence>[sentence],
      heard: const <TtsHeardToken>[TtsHeardToken(atMs: 500, text: 'hello')],
      vocalizations: hits,
    ).single;
    expect(flag.similarity, 1);
    expect(TtsRenderFlag.fromJson(flag.toJson())!.tailVocalization, isTrue);
    expect(
      TtsRenderFlag.fromJson(flag.toJson()..remove('tail'))!.tailVocalization,
      isFalse,
    );
    expect(
      flagTtsChapterSentences(
        sentences: const <TtsVerifySentence>[sentence],
        heard: const <TtsHeardToken>[],
        vocalizations: hits,
      ).single.tailVocalization,
      isTrue,
    );
  });

  group('groupTtsRenderChapters', () {
    final List<TtsPlanSentence> plan = <TtsPlanSentence>[
      _s(1, 'あ', 0),
      _s(1, 'い', 1),
      _s(3, 'う', 0),
      _s(4, 'え', 0),
      _s(4, 'お', 1),
    ];

    test('全书：按章分组、保持计划顺序、文件下标连续', () {
      final List<TtsRenderChapter> chapters = groupTtsRenderChapters(plan);
      expect(chapters.map((TtsRenderChapter c) => c.section), <int>[1, 3, 4]);
      expect(chapters.map((TtsRenderChapter c) => c.fileIndex), <int>[0, 1, 2]);
      expect(chapters[0].planIndices, <int>[0, 1]);
      expect(chapters[2].planIndices, <int>[3, 4]);
      // 文件名按 spine 下标，不按任务内位置。
      expect(chapters[2].stem, 'tts_s0004');
    });

    test('选章：只留选中的章，文件下标按成品重新编号、句下标仍是全书下标', () {
      final List<TtsRenderChapter> chapters = groupTtsRenderChapters(
        plan,
        sections: <int>{4},
      );
      expect(chapters, hasLength(1));
      expect(chapters.single.fileIndex, 0);
      expect(chapters.single.planIndices, <int>[3, 4]);
      // 同一章只做它自己时也落在同一个名字上（沿用 / 合并按章认）。
      expect(chapters.single.stem, 'tts_s0004');
    });

    test('选中的章没有句子 → 空', () {
      expect(groupTtsRenderChapters(plan, sections: <int>{2}), isEmpty);
    });
  });

  group('cue 时间轴', () {
    final List<TtsPlanSentence> plan = <TtsPlanSentence>[
      _s(0, 'one', 0),
      _s(0, 'two', 3),
      _s(2, 'three', 0),
    ];
    final List<TtsRenderChapter> chapters = groupTtsRenderChapters(plan);

    test('章内累加时长、片段 id 编码计划坐标', () {
      final List<AudioCue> cues = buildTtsChapterCues(
        bookKey: 'book',
        sentences: plan,
        chapter: chapters[0],
        durationsMs: <int>[1200, 800],
      );
      expect(cues.map((AudioCue c) => (c.startMs, c.endMs)), <(int, int)>[
        (0, 1200),
        (1200, 2000),
      ]);
      expect(cues[1].sentenceIndex, 1);
      expect(cues[1].chapterHref, 'ch0.xhtml');
      expect(cues[1].audioFileIndex, 0);
      expect(
        cues[1].textFragmentId,
        SubtitleRematchCodec.encodeHit(
          sectionIndex: 0,
          normCharStart: 3,
          normCharEnd: 6,
        ),
      );
    });

    test('时长个数与句数不符直接报错', () {
      expect(
        () => buildTtsChapterCues(
          bookKey: 'book',
          sentences: plan,
          chapter: chapters[0],
          durationsMs: <int>[1],
        ),
        throwsArgumentError,
      );
    });

    test('逐字时间跟着 cue 走，换到单时间轴也不丢', () {
      final CueTokenTiming timing = CueTokenTiming(
        tokens: <String>['two'],
        offsetsMs: <int>[40],
      );
      final List<AudioCue> cues = buildTtsChapterCues(
        bookKey: 'book',
        sentences: plan,
        chapter: chapters[0],
        durationsMs: <int>[1200, 800],
        timings: <CueTokenTiming?>[null, timing],
      );
      expect(cues.map((AudioCue c) => c.tokenTiming), <Object?>[null, timing]);
      expect(ttsCuesOnSingleTimeline(cues).last.tokenTiming, timing);
      expect(
        () => buildTtsChapterCues(
          bookKey: 'book',
          sentences: plan,
          chapter: chapters[0],
          durationsMs: <int>[1200, 800],
          timings: <CueTokenTiming?>[timing],
        ),
        throwsArgumentError,
      );
    });

    test('单时间轴：第二个文件整体后移第一个文件的时长', () {
      final List<AudioCue> perFile = <AudioCue>[
        ...buildTtsChapterCues(
          bookKey: 'book',
          sentences: plan,
          chapter: chapters[0],
          durationsMs: <int>[1200, 800],
        ),
        ...buildTtsChapterCues(
          bookKey: 'book',
          sentences: plan,
          chapter: chapters[1],
          durationsMs: <int>[500],
        ),
      ];
      final List<AudioCue> single = ttsCuesOnSingleTimeline(perFile);
      expect(single.last.startMs, 2000);
      expect(single.last.endMs, 2500);
      expect(single.every((AudioCue c) => c.audioFileIndex == 0), isTrue);
      // 原 cue 不被改动（逐文件版本照样落库）。
      expect(perFile.last.startMs, 0);
      expect(perFile.last.audioFileIndex, 1);
    });
  });

  group('concat 清单', () {
    test('Windows 路径转正斜杠、单引号转义、每个文件带 duration、不重复末尾', () {
      final String list = buildTtsConcatList(<({String path, int durationMs})>[
        (path: r'C:\cache\a.audio', durationMs: 1234),
        (path: "/tmp/it's.audio", durationMs: 50),
      ]);
      expect(
        list,
        'ffconcat version 1.0\n'
        "file 'C:/cache/a.audio'\n"
        'duration 1.234\n'
        "file '/tmp/it'\\''s.audio'\n"
        'duration 0.050\n',
      );
    });
  });

  group('TtsChapterManifest', () {
    test('Opus 编码标记跨 ASR 校验和清单重读保留', () {
      const TtsChapterManifest m = TtsChapterManifest(
        section: 3,
        keys: <String>['a'],
        durationsMs: <int>[200],
        pausePreset: 'standard',
        loudnorm: false,
        opus: true,
      );
      expect(
        TtsChapterManifest.decode(m.withVerification(null).encode())!.opus,
        isTrue,
      );
    });
    test('逐字时间往返；坏了按没有处理，不作废整章', () {
      const TtsChapterManifest m = TtsChapterManifest(
        section: 3,
        keys: <String>['a', 'b'],
        durationsMs: <int>[200, 300],
        pausePreset: 'standard',
        loudnorm: false,
      );
      expect(m.withTimings(<CueTokenTiming?>[null, null]).timings, isNull);
      final TtsChapterManifest timed = m
          .withTimings(<CueTokenTiming?>[
            null,
            CueTokenTiming(tokens: <String>['b'], offsetsMs: <int>[30]),
          ])
          .withVerification(null);
      final TtsChapterManifest back = TtsChapterManifest.decode(
        timed.encode(),
      )!;
      expect(back.timings!.first, isNull);
      expect(back.timings!.last!.tokens, <String>['b']);
      expect(back.timings!.last!.offsetsMs, <int>[30]);
      final Map<String, Object?> json =
          jsonDecode(timed.encode()) as Map<String, Object?>;
      for (final Object bad in <Object>[
        'x',
        <Object?>[null],
      ]) {
        final TtsChapterManifest? broken = TtsChapterManifest.decode(
          jsonEncode(<String, Object?>{...json, 'timings': bad}),
        );
        expect(broken, isNotNull);
        expect(broken!.timings, isNull);
      }
    });

    test('往返 + 键序 / 停顿预设 / 响度开关比较', () {
      const TtsChapterManifest m = TtsChapterManifest(
        section: 3,
        keys: <String>['a', 'b', 'a'],
        durationsMs: <int>[10, 20, 10],
        pausePreset: 'standard',
        loudnorm: true,
      );
      final TtsChapterManifest? back = TtsChapterManifest.decode(m.encode());
      expect(back, isNotNull);
      expect(back!.durationsMs, <int>[10, 20, 10]);
      const List<int> presetGaps = <int>[800, 150, 150, 2000];
      bool matches(
        int section,
        List<String> keys, {
        String pause = 'standard',
        bool loudnorm = true,
        List<int> gaps = presetGaps,
      }) => back.matches(
        section,
        keys,
        pausePreset: pause,
        loudnorm: loudnorm,
        gapsMs: gaps,
        legacyGapsMs: presetGaps,
      );
      expect(matches(3, <String>['a', 'b', 'a']), isTrue);
      expect(matches(3, <String>['b', 'a', 'a']), isFalse);
      expect(matches(4, <String>['a', 'b', 'a']), isFalse);
      // 换停顿预设 / 响度开关都要重编码。
      expect(matches(3, <String>['a', 'b', 'a'], pause: 'literary'), isFalse);
      expect(matches(3, <String>['a', 'b', 'a'], loudnorm: false), isFalse);
      // 旧 sidecar 没记停顿：按只看预设的停顿认；演出稿改了停顿就重编码。
      expect(
        matches(3, <String>['a', 'b', 'a'], gaps: <int>[800, 450, 300, 2000]),
        isFalse,
      );
    });

    test('记下的停顿往返；停顿变了（演出稿改了类型 / 一拍）就重编码', () {
      const TtsChapterManifest m = TtsChapterManifest(
        section: 0,
        keys: <String>['a', 'b'],
        durationsMs: <int>[10, 20],
        pausePreset: 'standard',
        loudnorm: false,
        gapsMs: <int>[800, 900, 2000],
      );
      final TtsChapterManifest back = TtsChapterManifest.decode(m.encode())!;
      expect(back.gapsMs, <int>[800, 900, 2000]);
      bool matches(List<int> gaps) => back.matches(
        0,
        const <String>['a', 'b'],
        pausePreset: 'standard',
        loudnorm: false,
        gapsMs: gaps,
        // 记了停顿的 sidecar 不看只按预设算的那份。
        legacyGapsMs: const <int>[800, 150, 2000],
      );
      expect(matches(const <int>[800, 900, 2000]), isTrue);
      expect(matches(const <int>[800, 150, 2000]), isFalse);
      expect(matches(const <int>[800, 1100, 2000]), isFalse);
      // 停顿个数与句数对不上的坏 sidecar 当作没编码过。
      expect(
        TtsChapterManifest.decode(
          '{"v":2,"section":0,"keys":["a"],"durationsMs":[1],'
          '"pause":"standard","loudnorm":false,"gaps":[1]}',
        ),
        isNull,
      );
    });

    test('损坏 / 长度不一致 / 旧版本 → null', () {
      expect(TtsChapterManifest.decode('not json'), isNull);
      const String tail = '"pause":"standard","loudnorm":false';
      expect(
        TtsChapterManifest.decode(
          '{"v":2,"section":0,"keys":["a"],"durationsMs":[1,2],$tail}',
        ),
        isNull,
      );
      expect(
        TtsChapterManifest.decode(
          '{"v":2,"section":0,"keys":["a"],"durationsMs":[0],$tail}',
        ),
        isNull,
      );
      // v1（没有停顿 / 响度字段）当作没编码过。
      expect(
        TtsChapterManifest.decode(
          '{"v":1,"section":0,"keys":["a"],"durationsMs":[1]}',
        ),
        isNull,
      );
      expect(
        TtsChapterManifest.decode(
          '{"v":2,"section":0,"keys":["a"],"durationsMs":[1],$tail}',
        ),
        isNotNull,
      );
    });
  });

  group('校对', () {
    test('相似度：归一化后比较（标点 / 片假名不计差异）', () {
      expect(ttsTextSimilarity('こんにちは。', 'コンニチハ'), 1);
      expect(ttsTextSimilarity('', ''), 1);
      expect(ttsTextSimilarity('abcd', 'abxd'), closeTo(0.75, 1e-9));
      expect(ttsTextSimilarity('', 'abc'), 0);
    });

    test('句相似度取原文与读音的较高者', () {
      expect(
        ttsSentenceSimilarity(
          heard: 'きょうはいいてんき',
          text: '今日はいい天気',
          spokenText: 'きょうはいいてんき',
        ),
        1,
      );
    });

    test('token 按 cue 起点 + 偏移落到句窗；无 token 时按 cue 中点', () {
      final List<AudioCue> asr = <AudioCue>[
        _cue(1000, 3000, 'あいう'),
        _cue(3000, 4000, 'えお'),
      ];
      final List<TtsHeardToken> tokens = ttsHeardTokensFromAsr(
        asr,
        <AsrCueTokenTiming>[
          _timing(<String>['あ', 'い', 'う'], <int>[0, 500, 1500]),
          _timing(<String>['え', 'お'], <int>[100, 200]),
        ],
      );
      expect(tokens.map((TtsHeardToken t) => t.atMs), <int>[
        1000,
        1500,
        2500,
        3100,
        3200,
      ]);
      expect(
        ttsHeardTextPerWindow(tokens, const <({int startMs, int endMs})>[
          (startMs: 0, endMs: 2000),
          (startMs: 2000, endMs: 5000),
        ]),
        <String>['あい', 'うえお'],
      );
      final List<TtsHeardToken> coarse = ttsHeardTokensFromAsr(asr, null);
      expect(coarse.map((TtsHeardToken t) => t.atMs), <int>[2000, 3500]);
    });

    test('识别结果补逐字时间：只补没有的、跳过占位句、听错的留空', () {
      final CueTokenTiming own = CueTokenTiming(
        tokens: <String>['かき'],
        offsetsMs: <int>[5],
      );
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, 1000, 'あい。')..sentenceIndex = 0,
        _cue(1000, 2000, 'かき')
          ..sentenceIndex = 1
          ..tokenTiming = own,
        _cue(2000, 3000, 'さし')..sentenceIndex = 2,
        _cue(3000, 4000, 'たちつてと')..sentenceIndex = 3,
      ];
      attachTtsHeardTimings(
        cues,
        const <TtsHeardToken>[
          TtsHeardToken(atMs: 2100, text: 'さし'),
          TtsHeardToken(atMs: 100, text: 'あ'),
          TtsHeardToken(atMs: 400, text: 'い'),
          TtsHeardToken(atMs: 1100, text: 'かき'),
          TtsHeardToken(atMs: 3100, text: 'まみむめも'),
        ],
        skip: <int>{2},
      );
      expect(cues[0].tokenTiming!.tokens.join(), 'あい。');
      expect(cues[0].tokenTiming!.offsetsMs.take(2), <int>[100, 400]);
      expect(cues[1].tokenTiming, own);
      expect(cues[2].tokenTiming, isNull);
      expect(cues[3].tokenTiming, isNull);
    });

    test('低于阈值的句被标出，带计划下标与听到的文本', () {
      final List<TtsRenderFlag> flags = flagTtsChapterSentences(
        sentences: const <TtsVerifySentence>[
          TtsVerifySentence(
            planIndex: 7,
            text: 'あいう',
            spokenText: 'あいう',
            startMs: 0,
            endMs: 1000,
          ),
          TtsVerifySentence(
            planIndex: 8,
            text: 'かきくけこ',
            spokenText: 'かきくけこ',
            startMs: 1000,
            endMs: 2000,
          ),
          TtsVerifySentence(
            planIndex: 9,
            text: 'さしす',
            spokenText: 'さしす',
            startMs: 2000,
            endMs: 3000,
          ),
        ],
        heard: const <TtsHeardToken>[
          TtsHeardToken(atMs: 100, text: 'あいう'),
          TtsHeardToken(atMs: 1200, text: 'たちつ'),
        ],
      );
      expect(flags.map((TtsRenderFlag f) => f.sentence), <int>[8, 9]);
      expect(flags.first.heard, 'たちつ');
      expect(flags.last.heard, '');
      expect(flags.last.similarity, 0);
    });
  });
}
