import 'package:test/test.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 造一条带逐 token 时间的 ASR cue：字符级 token（每个字一个 token），
/// [times] 是各 token 相对 cue 起点的发射时刻。
AudioCue _cue(
  int idx,
  String text, {
  required int start,
  required int end,
  List<int>? times,
  List<String>? tokens,
}) {
  final List<String> toks = tokens ?? text.split('');
  final List<int> ts =
      times ?? List<int>.generate(toks.length, (int i) => 200 + i * 100);
  return AudioCue()
    ..bookKey = 'b'
    ..chapterHref = 'ch0.xhtml'
    ..sentenceIndex = idx
    ..textFragmentId = ''
    ..text = text
    ..startMs = start
    ..endMs = end
    ..audioFileIndex = 0
    ..tokenTiming = CueTokenTiming(tokens: toks, offsetsMs: ts);
}

CueMatch _hit(int idx, int ns, int ne, {double score = 1}) => CueMatch(
  cueSentenceIndex: idx,
  sectionIndex: 0,
  normCharStart: ns,
  normCharEnd: ne,
  score: score,
);

MatchResult _result(List<CueMatch> matches) => MatchResult(
  matches: matches,
  totalCues: matches.length,
  matchedCues: matches.where((CueMatch m) => m.matched).length,
);

const CueSentenceResegmenter _r = CueSentenceResegmenter();

void main() {
  group('CueSentenceResegmenter', () {
    // 正文：三句，归一化后 `たとえば夢見る時がある転入生がやってくるその子は素敵な子`。
    const String book = 'たとえば、夢見る時がある。転入生がやってくる。その子は素敵な子。';
    final List<EpubSection> sections = <EpubSection>[
      const EpubSection(index: 0, href: 'ch0.xhtml', text: book),
    ];
    // 归一化偏移：たとえば(0-4) 夢見る時がある(4-11) 転入生がやってくる(11-20)
    // その子は素敵な子(20-28)。

    test('一条盖两句的 cue 在正文句号处拆开，新边界取下一句首 token − leadIn', () {
      // 听写文本没有句号：`夢見る時がある転入生がやってくる`（16 token）。
      final List<int> times = <int>[
        for (int i = 0; i < 7; i++) 100 + i * 100, // 夢見る時がある: 100..700
        for (int i = 0; i < 9; i++) 2000 + i * 100, // 転入生がやってくる: 2000..2800
      ];
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, '夢見る時がある転入生がやってくる', start: 10000, end: 13500, times: times),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 4, 20)]),
      );
      expect(out.stats.boundariesAdded, 1);
      expect(out.stats.boundariesRemoved, 0);
      expect(out.cues, hasLength(2));
      expect(out.cues[0].text, '夢見る時がある');
      expect(out.cues[1].text, '転入生がやってくる');
      // 串首尾保留原时间；新边界 = 10000 + 2000 − 150。
      expect(out.cues[0].startMs, 10000);
      expect(out.cues[0].endMs, 11850);
      expect(out.cues[1].startMs, 11850);
      expect(out.cues[1].endMs, 13500);
      // 匹配区间按句切开，仍在正文归一化坐标上；序号重编。
      expect(out.result.matches[0].normCharStart, 4);
      expect(out.result.matches[0].normCharEnd, 11);
      expect(out.result.matches[1].normCharStart, 11);
      expect(out.result.matches[1].normCharEnd, 20);
      expect(out.result.matches[1].cueSentenceIndex, 1);
      expect(out.cues[1].sentenceIndex, 1);
      expect(out.result.matchedCues, 2);
      expect(out.result.totalCues, 2);
      // 新 cue 的 token 时间已按新起点重排。
      expect(out.cues[1].tokenTiming!.offsetsMs.first, 12000 - 11850);
    });

    test('词中切开的两条 cue 合并（正文里两个字紧挨着，边界抹掉）', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, 'たと', start: 0, end: 800, times: <int>[100, 200]),
        _cue(1, 'えば', start: 800, end: 1500, times: <int>[50, 150]),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 2), _hit(1, 2, 4)]),
      );
      expect(out.stats.boundariesRemoved, 1);
      expect(out.stats.boundariesAdded, 0);
      expect(out.cues, hasLength(1));
      expect(out.cues.single.text, 'たとえば');
      expect(out.cues.single.startMs, 0);
      expect(out.cues.single.endMs, 1500);
      expect(out.result.matches.single.normCharStart, 0);
      expect(out.result.matches.single.normCharEnd, 4);
      expect(out.cues.single.tokenTiming!.tokens, <String>['た', 'と', 'え', 'ば']);
      expect(out.cues.single.tokenTiming!.offsetsMs, <int>[100, 200, 850, 950]);
    });

    test('落在逗号/句号间隙上的原边界保留，连原时间一起保留', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, 'たとえば', start: 0, end: 900),
        _cue(1, '夢見る時がある', start: 1000, end: 2500),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 4), _hit(1, 4, 11)]),
      );
      expect(out.stats.changed, isFalse);
      // 没有任何改动：对象原样透传。
      expect(identical(out.cues[0], cues[0]), isTrue);
      expect(identical(out.cues[1], cues[1]), isTrue);
      expect(out.cues[0].endMs, 900);
      expect(out.cues[1].startMs, 1000);
    });

    test('串内既有句号新增边界、又有词中边界抹掉：保留的原边界时间不变', () {
      // 三条 cue：`たとえば夢見る時が` | `ある` | `転入生がやってくる`
      // 第 1/2 条之间在「が|あ」词中 → 抹掉；第 2/3 条之间是句号 → 保留原边界与
      // 原时间；第 1 条内部的逗号是软间隙，不新增边界。
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, 'たとえば夢見る時が', start: 0, end: 1800),
        _cue(1, 'ある', start: 1800, end: 2400, times: <int>[100, 200]),
        _cue(2, '転入生がやってくる', start: 2600, end: 4000),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: cues,
        result: _result(<CueMatch>[
          _hit(0, 0, 9),
          _hit(1, 9, 11),
          _hit(2, 11, 20),
        ]),
      );
      expect(out.stats.boundariesRemoved, 1);
      expect(out.stats.boundariesAdded, 0);
      expect(out.cues.map((AudioCue c) => c.text), <String>[
        'たとえば夢見る時がある',
        '転入生がやってくる',
      ]);
      expect(out.cues[0].startMs, 0);
      expect(out.cues[0].endMs, 2400);
      expect(out.cues[1].startMs, 2600);
      expect(out.cues[1].endMs, 4000);
    });

    test('模糊命中（听写差）走编辑距离映射，句号仍切在正确位置', () {
      // 听写 `ゆめみる時がある転入生がやってくる`（夢見→ゆめみ，多两字）。
      final String text = 'ゆめみる時がある転入生がやってくる';
      final List<int> times = <int>[
        for (int i = 0; i < 8; i++) 100 + i * 100,
        for (int i = 0; i < 9; i++) 3000 + i * 100,
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: <AudioCue>[_cue(0, text, start: 0, end: 5000, times: times)],
        result: _result(<CueMatch>[_hit(0, 4, 20, score: 0.7)]),
      );
      expect(out.cues, hasLength(2));
      expect(out.cues[0].text, 'ゆめみる時がある');
      expect(out.cues[1].text, '転入生がやってくる');
      expect(out.cues[1].startMs, 3000 - 150);
      expect(out.result.matches[0].score, 0.7);
      expect(out.result.matches[1].normCharStart, 11);
    });

    test('标点 token 挂在前一句：句号不会被甩到下一句', () {
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: <AudioCue>[
          _cue(
            0,
            '夢見る時がある。転入生がやってくる',
            start: 0,
            end: 5000,
            times: <int>[
              for (int i = 0; i < 8; i++) 100 + i * 100,
              for (int i = 0; i < 9; i++) 3000 + i * 100,
            ],
          ),
        ],
        result: _result(<CueMatch>[_hit(0, 4, 20)]),
      );
      expect(out.cues[0].text, '夢見る時がある。');
      expect(out.cues[1].text, '転入生がやってくる');
    });

    test('未命中 / 没有 token 时间 / 区间不相接的 cue 原样透传', () {
      final AudioCue noTiming = AudioCue()
        ..bookKey = 'b'
        ..chapterHref = 'ch0.xhtml'
        ..sentenceIndex = 0
        ..textFragmentId = ''
        ..text = '夢見る時がある転入生がやってくる'
        ..startMs = 0
        ..endMs = 3000
        ..audioFileIndex = 0;
      final AudioCue miss = _cue(1, 'ざつおん', start: 3000, end: 4000);
      final AudioCue apart = _cue(2, 'その子は', start: 4000, end: 5000);
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: <AudioCue>[noTiming, miss, apart],
        result: _result(<CueMatch>[
          _hit(0, 4, 20),
          CueMatch.unmatched,
          _hit(2, 20, 24),
        ]),
      );
      expect(out.cues, hasLength(3));
      expect(identical(out.cues[0], noTiming), isTrue);
      expect(identical(out.cues[1], miss), isTrue);
      expect(identical(out.cues[2], apart), isTrue);
      expect(out.result.matches[1].matched, isFalse);
      expect(out.result.matchedCues, 2);
      expect(out.stats.changed, isFalse);
    });

    test('matches 与 cues 数量不符时原样返回', () {
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: <AudioCue>[_cue(0, 'たとえば', start: 0, end: 1)],
        result: _result(<CueMatch>[]),
      );
      expect(out.cues, hasLength(1));
      expect(out.stats.runs, 0);
    });

    test('新边界不早于上一句末 token + 一帧，且满足最短时长', () {
      // 两句 token 时间挨得极近：第二句首 token 只比第一句末 token 晚 20 ms。
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: <AudioCue>[
          _cue(
            0,
            '夢見る時がある転入生がやってくる',
            start: 0,
            end: 5000,
            times: <int>[
              for (int i = 0; i < 7; i++) 100 + i * 10,
              for (int i = 0; i < 9; i++) 180 + i * 10,
            ],
          ),
        ],
        result: _result(<CueMatch>[_hit(0, 4, 20)]),
      );
      expect(out.cues, hasLength(2));
      expect(out.cues[0].endMs, greaterThanOrEqualTo(160 + 40));
      expect(
        out.cues[0].endMs - out.cues[0].startMs,
        greaterThanOrEqualTo(300),
      );
      expect(out.cues[1].startMs, out.cues[0].endMs);
      expect(out.cues[1].endMs, 5000);
    });
  });

  group('CueSentenceResegmenter 合缝', () {
    List<EpubSection> book(String text) => <EpubSection>[
      EpubSection(index: 0, href: 'ch0.xhtml', text: text),
    ];
    List<int> range(CueMatch m) => <int>[m.normCharStart, m.normCharEnd];

    test('书写假名、听写汉字的单字 cue 未命中：认领缝后两侧词中边界一起抹掉', () {
      // 归一化：ということをこころは自分が知った（16 字）。ASR 把「こころ」听成「心」，
      // 匹配器对不上；缝 [5,9) = をこころ，1.5 s 读 4 字，密度合理。
      final CueResegmentResult out = _r.resegment(
        sections: book('ということを、こころは、自分が知った。'),
        cues: <AudioCue>[
          _cue(0, 'ということ', start: 0, end: 2000),
          _cue(1, '心', start: 2000, end: 3500),
          _cue(2, 'は自分が知った', start: 3500, end: 7000),
        ],
        result: _result(<CueMatch>[
          _hit(0, 0, 5),
          CueMatch.unmatched,
          _hit(2, 9, 16),
        ]),
      );
      expect(out.stats.gapsClosed, 1);
      expect(out.stats.boundariesRemoved, 2);
      expect(out.cues, hasLength(1));
      expect(range(out.result.matches[0]), <int>[0, 16]);
      expect(out.cues[0].startMs, 0);
      expect(out.cues[0].endMs, 7000);
      expect(out.result.matchedCues, 1);
    });

    test('ASR 整句掉字：缝按发声时长分给中间的未命中 cue，密度按整块判', () {
      // 归一化：すりっぱを履いたつま先が冷えて足の指を丸めた（22 字）。7 s 的「そ」
      // 与 0.25 s 的「う」中间是 8 字缝；按听写长度平分会让「う」密度爆表。
      final CueResegmentResult out = _r.resegment(
        sections: book('スリッパを履いたつま先が冷えて、足の指を丸めた。'),
        cues: <AudioCue>[
          _cue(0, 'すりっぱを履い', start: 0, end: 3000),
          _cue(1, 'そ', start: 3000, end: 9000),
          _cue(2, 'う', start: 9000, end: 9250),
          _cue(3, '足の指を丸めた', start: 9250, end: 12000),
        ],
        result: _result(<CueMatch>[
          _hit(0, 0, 7),
          CueMatch.unmatched,
          CueMatch.unmatched,
          _hit(3, 15, 22),
        ]),
      );
      expect(out.stats.gapsClosed, 2);
      expect(out.cues, hasLength(2));
      // 缝 [7,15) 按 6000:250 分：そ [7,14)、う [14,15)。「履い｜た」「え｜て」两处
      // 词中边界抹掉；「て、｜足」是原边界（う｜足）且落在逗号上，连原时间一起保留。
      expect(out.stats.boundariesRemoved, 2);
      expect(range(out.result.matches[0]), <int>[0, 15]);
      expect(range(out.result.matches[1]), <int>[15, 22]);
      expect(out.cues[0].startMs, 0);
      expect(out.cues[0].endMs, 9250);
      expect(out.cues[1].startMs, 9250);
      expect(out.cues[1].endMs, 12000);
    });

    test('模糊命中的词尾没人认领：缝在第一个标点边界处切开分给两侧', () {
      // 归一化：時計を気にし出すああもうこんな時間（17 字）。前一条止于「出」，
      // 后一条起于「も」，缝 [7,10) = すああ；「す。「」后是句界 → 切在 8。
      final CueResegmentResult out = _r.resegment(
        sections: book('時計を気にし出す。「ああ、もうこんな時間」'),
        cues: <AudioCue>[
          _cue(0, '時計を気にし出', start: 0, end: 3000),
          _cue(1, 'もうこんな時間', start: 3000, end: 6000),
        ],
        result: _result(<CueMatch>[_hit(0, 0, 7), _hit(1, 10, 17)]),
      );
      expect(out.stats.gapsClosed, 2);
      expect(out.stats.boundariesRemoved, 0);
      expect(out.cues, hasLength(2));
      expect(range(out.result.matches[0]), <int>[0, 8]);
      expect(range(out.result.matches[1]), <int>[8, 17]);
    });

    test('ASR 幻觉（0 字缝）：认领空区间后折进前一片，幻觉 cue 消失', () {
      final CueResegmentResult out = _r.resegment(
        sections: book('夢見る時がある。転入生がやってくる。'),
        cues: <AudioCue>[
          _cue(0, '夢見る時がある', start: 0, end: 3000),
          _cue(1, 'はい', start: 3000, end: 3400),
          _cue(2, '転入生がやってくる', start: 3400, end: 7000),
        ],
        result: _result(<CueMatch>[
          _hit(0, 0, 7),
          CueMatch.unmatched,
          _hit(2, 7, 16),
        ]),
      );
      expect(out.stats.gapsClosed, 1);
      expect(out.stats.boundariesRemoved, 1);
      expect(out.cues, hasLength(2));
      expect(range(out.result.matches[0]), <int>[0, 7]);
      expect(range(out.result.matches[1]), <int>[7, 16]);
      // 幻觉 token（3000–3400 ms）折进前一片，前一片终点推到其末 token 之后。
      expect(out.cues[0].endMs, greaterThan(3000));
      expect(out.cues[1].startMs, out.cues[0].endMs);
      expect(out.cues[1].endMs, 7000);
      expect(out.cues[0].text, '夢見る時があるはい');
      expect(out.cues[1].text, '転入生がやってくる');
    });

    test('旁白真跳过一段：隐含朗读速度超上限，缝留着、两侧原样透传', () {
      // 缝 40 字，两侧各 2–3 s：谁认领密度都是中位数的好几倍。
      const String skipped = 'あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよわ';
      final AudioCue a = _cue(0, '夢見る時がある', start: 0, end: 3000);
      final AudioCue b = _cue(1, '転入生がやってくる', start: 3000, end: 6500);
      final CueResegmentResult out = _r.resegment(
        sections: book('夢見る時がある$skipped転入生がやってくる。'),
        cues: <AudioCue>[a, b],
        result: _result(<CueMatch>[_hit(0, 0, 7), _hit(1, 47, 56)]),
      );
      expect(out.stats.gapsClosed, 0);
      expect(out.stats.changed, isFalse);
      expect(identical(out.cues[0], a), isTrue);
      expect(identical(out.cues[1], b), isTrue);
      expect(range(out.result.matches[0]), <int>[0, 7]);
      expect(range(out.result.matches[1]), <int>[47, 56]);
    });

    test('中间的未命中 cue 属另一音频文件或时间乱序：不认领，两侧原样', () {
      final AudioCue a = _cue(0, 'ということ', start: 0, end: 2000);
      final AudioCue other = _cue(1, '心', start: 2000, end: 3500)
        ..audioFileIndex = 1;
      final AudioCue b = _cue(2, 'は自分が知った', start: 3500, end: 7000);
      final CueResegmentResult out = _r.resegment(
        sections: book('ということを、こころは、自分が知った。'),
        cues: <AudioCue>[a, other, b],
        result: _result(<CueMatch>[
          _hit(0, 0, 5),
          CueMatch.unmatched,
          _hit(2, 9, 16),
        ]),
      );
      expect(out.stats.gapsClosed, 0);
      expect(out.cues, hasLength(3));
      expect(identical(out.cues[1], other), isTrue);
      expect(out.result.matches[1].matched, isFalse);
      expect(out.result.matchedCues, 2);
    });
  });

  group('CueSentenceResegmenter 合缝：第一个切点认领不下时改试其它切点', () {
    List<EpubSection> book(String text) => <EpubSection>[
      EpubSection(index: 0, href: 'ch0.xhtml', text: text),
    ];
    List<int> range(CueMatch m) => <int>[m.normCharStart, m.normCharEnd];

    // 归一化：あなたが犯人だっていってまわればいいんだ(0-20) それで(20-23)
    // ぎょっとしたやつが犯人(23-34) そして(34-37) 彼は笑った(37-42)。
    List<AudioCue> reportedCues() => <AudioCue>[
      // 5.53 s，ASR 只吐了前半句 20 字（末 token 在 2.1 s），后 3.4 s 没出字。
      _cue(0, 'あなたが犯人だっていってまわればいいんだ', start: 0, end: 5530),
      // 0.79 s 的「そして」，开头没有空白。
      _cue(1, 'そして', start: 5600, end: 6390, times: <int>[60, 160, 260]),
      _cue(2, '彼は笑った', start: 6400, end: 7400),
    ];
    List<CueMatch> reportedMatches() => <CueMatch>[
      _hit(0, 0, 20),
      _hit(1, 34, 37),
      _hit(2, 37, 42),
    ];

    test('用户报的形态：缝起点就是句界、后一条认领不下 → 整段归末尾有没出字时长的前一条', () {
      final CueResegmentResult out = _r.resegment(
        sections: book(
          '「あなたが犯人だ、っていってまわればいいんだ！　'
          'それで、ぎょっとしたやつが犯人！」そして、彼は笑った。',
        ),
        cues: reportedCues(),
        result: _result(reportedMatches()),
      );
      expect(out.stats.gapsClosed, 1);
      expect(out.cues, hasLength(3));
      expect(range(out.result.matches[0]), <int>[0, 34]);
      expect(range(out.result.matches[1]), <int>[34, 37]);
      // 时间不动：前一条仍收在原收声点，后一条仍是原来那 0.79 s。
      expect(out.cues[0].startMs, 0);
      expect(out.cues[0].endMs, 5530);
      expect(out.cues[1].startMs, 5600);
      expect(out.cues[1].endMs, 6390);
    });

    test('地の文同形：句末 + 停顿也不把前一条尾巴里漏转的句子甩给后一条', () {
      final CueResegmentResult out = _r.resegment(
        sections: book(
          'あなたが犯人だっていってまわればいいんだ。'
          'それで、ぎょっとしたやつが犯人。そして、彼は笑った。',
        ),
        cues: reportedCues(),
        result: _result(reportedMatches()),
      );
      expect(out.stats.gapsClosed, 1);
      expect(out.cues, hasLength(3));
      expect(range(out.result.matches[0]), <int>[0, 34]);
      expect(range(out.result.matches[1]), <int>[34, 37]);
      expect(out.cues[0].endMs, 5530);
      expect(out.cues[1].startMs, 5600);
    });

    test('没出字时长不明确时按引号挑：台词后半截与前一条同在一对引号里 → 归前一条', () {
      // 归一化：あいうえおかきくけこ(0-10) さしす(10-13) たちつてと(13-18)
      // なにぬねの(18-23) まみむめもやゆよ(23-31)。前一条的 token 铺满整条 cue、
      // 后一条首 token 紧贴起点：两侧都没有多余时长。候选 13（前 +3 / 后 +5）与
      // 18（整段给前一条）都认领得起；对半分会挑 13，引号让它挑 18。
      final CueResegmentResult out = _r.resegment(
        sections: book('「あいうえお、かきくけこ！　さしす、たちつてと」なにぬねの。まみむめもやゆよ。'),
        cues: <AudioCue>[
          _cue(
            0,
            'あいうえおかきくけこ',
            start: 0,
            end: 3000,
            times: List<int>.generate(10, (int i) => 200 + i * 290),
          ),
          _cue(1, 'なにぬねの', start: 3000, end: 4600),
          _cue(2, 'まみむめもやゆよ', start: 4600, end: 7100),
        ],
        result: _result(<CueMatch>[
          _hit(0, 0, 10),
          _hit(1, 18, 23),
          _hit(2, 23, 31),
        ]),
      );
      expect(out.stats.gapsClosed, 1);
      expect(range(out.result.matches[0]), <int>[0, 18]);
      expect(range(out.result.matches[1]), <int>[18, 23]);
    });

    test('旁白真跳读（缝里有标点、前一条也有没出字时长）：哪个切点都超读速，仍拒收', () {
      const String skipped = 'あいうえお、かきくけこ、さしすせそ、たちつてと、なにぬねの、はひふへほ、まみむめも、やゆよわを。';
      final AudioCue a = _cue(0, '夢見る時がある', start: 0, end: 3000);
      final AudioCue b = _cue(1, '転入生がやってくる', start: 3000, end: 6500);
      final CueResegmentResult out = _r.resegment(
        sections: book('夢見る時がある。$skipped転入生がやってくる。'),
        cues: <AudioCue>[a, b],
        result: _result(<CueMatch>[_hit(0, 0, 7), _hit(1, 47, 56)]),
      );
      expect(out.stats.gapsClosed, 0);
      expect(out.stats.changed, isFalse);
      expect(identical(out.cues[0], a), isTrue);
      expect(identical(out.cues[1], b), isTrue);
      expect(range(out.result.matches[0]), <int>[0, 7]);
      expect(range(out.result.matches[1]), <int>[47, 56]);
    });
  });

  group('CueSentenceResegmenter 合缝：漏听的整句台词按没出字时长归前一条（BUG-4182）', () {
    List<EpubSection> book(String text) => <EpubSection>[
      EpubSection(index: 0, href: 'ch0.xhtml', text: text),
    ];
    List<int> range(CueMatch m) => <int>[m.normCharStart, m.normCharEnd];

    test('前一条末 token 后 1.9 s 没出字、后一条首 token 紧贴起点：缝里的台词归前一条', () {
      // 《安達としまむら 3》实测（反馈 Q8uRYyNSLO）：音频 #3293 段里念了两句，ASR 只吐出
      // 「おてつだいしましょうか」（末 token 在 1394 ms，cue 到 3312 ms 才收声），
      // 漏听了「いーらーん」；后一条「引っぺがして…」的音频里没有它。token 时间、
      // cue 起止原样取自该书 transcript.srt / transcript.tokens.jsonl。
      // 归一化：お手伝いしましょうか(0-10) いーらーん(10-15) 引っ剝がして部屋に戻る(15-26)。
      // 缝 [10,15) 的第一个切点 10 就是句界（？」「），旧行为把整段推给后一条。
      final List<EpubSection> sections = book(
        '「お手伝いしましょうか？」「いーらーん」引っ剝がして部屋に戻る。',
      );
      final CueResegmentResult out = _r.resegment(
        sections: sections,
        cues: <AudioCue>[
          _cue(
            0,
            'おてつだいしましょうか？',
            start: 13044544,
            end: 13047856,
            times: <int>[
              0,
              0,
              34,
              194,
              354,
              554,
              754,
              834,
              1154,
              1234,
              1394,
              1394,
            ],
          ),
          _cue(
            1,
            '引っぺがして部屋に戻る。',
            start: 13049760,
            end: 13051344,
            times: <int>[
              0,
              0,
              0,
              140,
              380,
              500,
              900,
              980,
              1100,
              1300,
              1540,
              1540,
            ],
          ),
        ],
        result: _result(<CueMatch>[
          _hit(0, 0, 10, score: 0.63),
          _hit(1, 15, 26, score: 0.8),
        ]),
      );
      expect(out.stats.gapsClosed, 1);
      expect(out.cues, hasLength(2));
      expect(range(out.result.matches[0]), <int>[0, 15]);
      expect(range(out.result.matches[1]), <int>[15, 26]);
      // 时间不动：两句台词都在前一条的发声区间里，后一条仍是它自己那 1.6 s。
      expect(out.cues[0].startMs, 13044544);
      expect(out.cues[0].endMs, 13047856);
      expect(out.cues[1].startMs, 13049760);
      expect(out.cues[1].endMs, 13051344);
      replaceMatchedCueTextWithBookText(
        sections: sections,
        cues: out.cues,
        result: out.result,
      );
      expect(out.cues[0].text, '「お手伝いしましょうか？」「いーらーん」');
      expect(out.cues[1].text, '引っ剝がして部屋に戻る。');
    });

    test('没出字时长只是末字拖长音：缝尾是下一句的开头半截时不拆过去', () {
      // 「んー……ま、いっか」：ASR 只听到「ん」（拖长音占满 1.3 s）与「いっか」，
      // 「ま」念在两条之间。前一条没出字时长多，但缝 [1,3) = ーま 里只有「……」是
      // 整句边界，「ま、｜いっか」是同一句——仍切在第一个切点 2。
      final CueResegmentResult out = _r.resegment(
        sections: book('「んー……ま、いっか」'),
        cues: <AudioCue>[
          _cue(0, 'ん', start: 0, end: 1300, times: <int>[0]),
          _cue(1, 'いっか', start: 3200, end: 3800, times: <int>[0, 100, 260]),
        ],
        result: _result(<CueMatch>[_hit(0, 0, 1), _hit(1, 3, 6)]),
      );
      expect(out.stats.gapsClosed, 2);
      expect(out.cues, hasLength(2));
      expect(range(out.result.matches[0]), <int>[0, 2]);
      expect(range(out.result.matches[1]), <int>[2, 6]);
    });
  });

  group('CueSentenceResegmenter 无 token 正文片的归属', () {
    List<EpubSection> sec(String text) => <EpubSection>[
      EpubSection(index: 0, href: 'ch0.xhtml', text: text),
    ];

    test('ASR 漏听的新台词（开引号起头）并入后一片，不挂在前一句上', () {
      // 「いいか？」「はぁ？なんで？」：ASR 只听到 いいか / なんで。
      final List<AudioCue> cues = <AudioCue>[
        _cue(
          0,
          'いいかなんで',
          start: 0,
          end: 2600,
          times: <int>[100, 200, 300, 2000, 2100, 2200],
        ),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sec('「いいか？」「はぁ？なんで？」'),
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 8)]),
      );
      expect(out.cues, hasLength(2));
      expect(out.result.matches[0].normCharEnd, 3);
      expect(out.result.matches[1].normCharStart, 3);
      expect(out.cues[1].startMs, 2000 - 150);
    });

    test('句中续接（逗号后）留在前一片；终点不越过所属原 cue 的收声点', () {
      // あいう、えおか。きく。cue0 念完「あいう」在 1000 收声，ASR 漏了「えおか」，
      // 隔着长停顿才是「きく」。
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, 'あいう', start: 0, end: 1000, times: <int>[100, 200, 300]),
        _cue(1, 'きく', start: 3000, end: 3600, times: <int>[100, 200]),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sec('あいう、えおか。きく。'),
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 3), _hit(1, 3, 8)]),
      );
      expect(out.cues, hasLength(2));
      expect(out.result.matches[0].normCharEnd, 6);
      expect(out.cues[0].endMs, 1000);
      expect(out.cues[1].startMs, 3100 - 150);
    });

    test('引号内的后半截台词不因句末 + 停顿被甩到后一片', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(
          0,
          'あいうきく',
          start: 0,
          end: 3600,
          times: <int>[100, 200, 300, 3100, 3200],
        ),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sec('「あいう！えおか。」きく。'),
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 8)]),
      );
      expect(out.result.matches[0].normCharEnd, 6);
      expect(out.result.matches[1].normCharStart, 6);
    });

    test('引号外「句末 + 停顿」后的漏听新句并入后一片', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(
          0,
          'あいうきく',
          start: 0,
          end: 3600,
          times: <int>[100, 200, 300, 3100, 3200],
        ),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: sec('あいう。えおか。きく。'),
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 8)]),
      );
      expect(out.result.matches[0].normCharEnd, 3);
      expect(out.result.matches[1].normCharStart, 3);
    });
  });

  group('replaceMatchedCueTextWithBookText 片间标点', () {
    test('「」「……」之间的开引号连同省略号归下一句', () {
      final List<AudioCue> cues = <AudioCue>[
        _cue(0, 'あいう', start: 0, end: 1000),
        _cue(1, 'えお', start: 1000, end: 2000),
      ];
      replaceMatchedCueTextWithBookText(
        sections: <EpubSection>[
          const EpubSection(index: 0, href: 'ch0.xhtml', text: 'あいう」「……えお」'),
        ],
        cues: cues,
        result: _result(<CueMatch>[_hit(0, 0, 3), _hit(1, 3, 5)]),
      );
      expect(cues[0].text, 'あいう」');
      expect(cues[1].text, '「……えお」');
    });

    test('天城文句末 danda (।) 处拆开合并句', () {
      const String hiBook = 'नमस्ते दुनिया। यह दूसरा वाक्य है॥';
      final List<EpubSection> hiSections = <EpubSection>[
        const EpubSection(index: 0, href: 'ch0.xhtml', text: hiBook),
      ];
      final String firstNorm = AudioTextNormalizer.normalize('नमस्ते दुनिया');
      final String secondNorm = AudioTextNormalizer.normalize(
        'यह दूसरा वाक्य है',
      );
      final List<String> tokens = <String>[
        ...firstNorm.split(''),
        ...secondNorm.split(''),
      ];
      final List<int> times = <int>[
        for (int i = 0; i < firstNorm.length; i++) 100 + i * 80,
        for (int i = 0; i < secondNorm.length; i++) 2000 + i * 80,
      ];
      final List<AudioCue> cues = <AudioCue>[
        _cue(
          0,
          '$firstNorm$secondNorm',
          start: 1000,
          end: 4500,
          tokens: tokens,
          times: times,
        ),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: hiSections,
        cues: cues,
        result: _result(<CueMatch>[
          _hit(0, 0, firstNorm.length + secondNorm.length),
        ]),
      );
      expect(out.stats.boundariesAdded, 1);
      expect(out.cues, hasLength(2));
      expect(out.cues[0].text, firstNorm);
      expect(out.cues[1].text, secondNorm);
    });

    test('天城文词/子词级 ASR token 流在句末 danda (।) 处拆开，标点保留在前一句', () {
      const String hiBook = 'नमस्ते दुनिया। यह दूसरा वाक्य है॥';
      final List<EpubSection> hiSections = <EpubSection>[
        const EpubSection(index: 0, href: 'ch0.xhtml', text: hiBook),
      ];
      final String firstNorm = AudioTextNormalizer.normalize('नमस्ते दुनिया');
      final String secondNorm = AudioTextNormalizer.normalize(
        'यह दूसरा वाक्य है',
      );
      const List<String> tokens = <String>[
        'नमस्ते',
        ' दुनिया।',
        ' यह',
        ' दूस',
        'रा',
        ' वाक्य',
        ' है॥',
      ];
      const List<int> times = <int>[100, 600, 2200, 2600, 2900, 3300, 3700];
      final List<AudioCue> cues = <AudioCue>[
        _cue(
          0,
          tokens.join(),
          start: 1000,
          end: 5200,
          tokens: tokens,
          times: times,
        ),
      ];
      final CueResegmentResult out = _r.resegment(
        sections: hiSections,
        cues: cues,
        result: _result(<CueMatch>[
          _hit(0, 0, firstNorm.length + secondNorm.length),
        ]),
      );
      expect(out.stats.boundariesAdded, 1);
      expect(out.cues, hasLength(2));
      expect(out.cues[0].text, 'नमस्ते दुनिया।');
      expect(out.cues[1].text, 'यह दूसरा वाक्य है॥');
      expect(out.cues[0].startMs, 1000);
      expect(out.cues[0].endMs, 1000 + 2200 - 150);
      expect(out.cues[1].startMs, 1000 + 2200 - 150);
      expect(out.cues[1].endMs, 5200);
      expect(out.result.matches[0].normCharStart, 0);
      expect(out.result.matches[0].normCharEnd, firstNorm.length);
      expect(out.result.matches[1].normCharStart, firstNorm.length);
      expect(
        out.result.matches[1].normCharEnd,
        firstNorm.length + secondNorm.length,
      );
    });
  });
}
