// 拍板 3g6YdW5W91-rest 第 3 项：双语字幕播放时按上下行拆成主副，不另存文件。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/bilingual_cue_split.dart';
import 'package:fushi/src/media/video/subtitle_text_override.dart';
import 'package:fushi/src/media/video/video_bilingual_split_row.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/video/subtitle/bilingual_line_layout.dart';
import 'package:fushi_engine/media/video/subtitle/bilingual_subtitle_split.dart';
import 'package:material_ui/material_ui.dart';

/// 与解析层同形的一条 cue：换行折成空格，断点记在 markup。
AudioCue _cue(int start, List<String> lines, {SubtitlePos? pos}) {
  final String text = lines.join(' ');
  final List<int> breaks = <int>[];
  int at = 0;
  for (final String line in lines.take(lines.length - 1)) {
    at += line.characters.length;
    breaks.add(at);
    at++;
  }
  return AudioCue()
    ..bookKey = 'b'
    ..chapterHref = ''
    ..sentenceIndex = start ~/ 1000
    ..textFragmentId = ''
    ..text = text
    ..startMs = start
    ..endMs = start + 900
    ..audioFileIndex = 0
    ..markup = SubtitleMarkup(
      plainText: text,
      posFraction: pos,
      spans: <SubtitleSpan>[
        if (lines.length > 1)
          SubtitleSpan(
            startGrapheme: lines.first.characters.length + 1,
            endGrapheme: text.characters.length,
            italic: true,
          ),
      ],
      lineBreakGraphemes: breaks,
    );
}

List<AudioCue> _bilingual() => <AudioCue>[
  _cue(0, <String>['傘もないのに', '连伞都没有']),
  _cue(1000, <String>['そうだね']),
  _cue(2000, <String>['了解', '明白']),
  _cue(3000, <String>['帰り道で', '回去的路上']),
  _cue(4000, <String>['また明日', '明天见']),
];

List<String> _texts(List<AudioCue> cues) => <String>[
  for (final AudioCue c in cues) c.text,
];

void main() {
  test('按行读：解析层折成空格的换行要还原', () {
    expect(
      subtitleCueTextWithLineBreaks(_cue(0, <String>['傘も ない', '没有伞'])),
      '傘も ない\n没有伞',
    );
  });

  test('BUG-6494：工作台拆日语读还原换行后的正文，中文不跟着留下', () {
    final BilingualSplitResult r =
        extractJapaneseFromBilingual(<SubtitleTextCue>[
          for (final AudioCue c in _bilingual())
            SubtitleTextCue(
              startMs: c.startMs,
              endMs: c.endMs,
              text: subtitleCueTextWithLineBreaks(c),
            ),
        ]);
    expect(
      <String>[for (final SubtitleTextCue c in r.cues) c.text],
      <String>['傘もないのに', 'そうだね', '了解', '帰り道で', 'また明日'],
    );
  });

  test('拆成主副：单行归主字幕，行内样式跟着字走，时间不动', () {
    final BilingualLineLayout layout = detectBilingualCueLayout(_bilingual())!;
    expect(layout.top, SubtitleLineScript.japanese);
    final ({List<AudioCue> primary, List<AudioCue> secondary}) split =
        splitBilingualCues(
          _bilingual(),
          layout: layout,
          mode: VideoBilingualSplitMode.topPrimary,
        );
    expect(_texts(split.primary), <String>[
      '傘もないのに',
      'そうだね',
      '了解',
      '帰り道で',
      'また明日',
    ]);
    expect(_texts(split.secondary), <String>['连伞都没有', '明白', '回去的路上', '明天见']);
    expect(split.primary.first.markup!.spans, isEmpty);
    final SubtitleSpan span = split.secondary.first.markup!.spans.single;
    expect((span.startGrapheme, span.endGrapheme, span.italic), (0, 5, true));
    expect(
      (split.secondary[1].startMs, split.secondary[1].endMs),
      (2000, 2900),
    );
  });

  test('下行为主：单行仍归主字幕', () {
    final List<AudioCue> cues = _bilingual();
    final ({List<AudioCue> primary, List<AudioCue> secondary}) split =
        splitBilingualCues(
          cues,
          layout: detectBilingualCueLayout(cues)!,
          mode: VideoBilingualSplitMode.bottomPrimary,
        );
    expect(_texts(split.primary), <String>[
      '连伞都没有',
      'そうだね',
      '明白',
      '回去的路上',
      '明天见',
    ]);
    expect(_texts(split.secondary), <String>['傘もないのに', '了解', '帰り道で', 'また明日']);
  });

  test('同一时间一种文字一条事件也按上下分；有自己位置的招牌不拆', () {
    final AudioCue sign = _cue(0, <String>[
      '花火大会',
      'こちら',
    ], pos: const SubtitlePos(0.5, 0.2));
    final List<AudioCue> cues = <AudioCue>[
      sign,
      for (int i = 1; i < 5; i++) ...<AudioCue>[
        _cue(i * 1000, <String>['おはよう$i']),
        _cue(i * 1000, <String>['早上好$i']),
      ],
    ];
    final ({List<AudioCue> primary, List<AudioCue> secondary}) split =
        splitBilingualCues(
          cues,
          layout: detectBilingualCueLayout(cues)!,
          mode: VideoBilingualSplitMode.topPrimary,
        );
    expect(identical(split.primary.first, sign), isTrue);
    expect(_texts(split.primary.sublist(1)), <String>[
      for (int i = 1; i < 5; i++) 'おはよう$i',
    ]);
    expect(_texts(split.secondary), <String>[
      for (int i = 1; i < 5; i++) '早上好$i',
    ]);
  });

  group('VideoPlayerController', () {
    late VideoPlayerController controller;
    setUp(() => controller = VideoPlayerController());
    tearDown(() => controller.dispose());

    test('默认不拆；认得出双语，换档当场生效，换回来原样', () {
      final List<AudioCue> cues = _bilingual();
      controller.setCues(cues);
      expect(controller.bilingualLayout, isNotNull);
      expect(_texts(controller.cues), _texts(cues));
      expect(controller.secondaryCues, isEmpty);

      int notified = 0;
      controller.addListener(() => notified++);
      controller.setBilingualSplit(VideoBilingualSplitMode.topPrimary);
      expect(notified, 1);
      expect(controller.cues.first.text, '傘もないのに');
      expect(controller.secondaryCues.first.text, '连伞都没有');
      expect(controller.secondaryIsSplitFromPrimary, isTrue);
      // 另存 / 重灌 / 判语言读的是整份。
      expect(_texts(controller.wholePrimaryCues), _texts(cues));

      controller.setBilingualSplit(VideoBilingualSplitMode.none);
      expect(_texts(controller.cues), _texts(cues));
      expect(controller.secondaryCues, isEmpty);
    });

    test('已选了副字幕：不顶掉；关副字幕后拆出的那行也不显示，重新选拆法又回来', () {
      controller
        ..setBilingualSplit(VideoBilingualSplitMode.topPrimary)
        ..setCues(_bilingual())
        ..setSecondaryCues(<AudioCue>[
          _cue(0, <String>['chosen']),
        ]);
      expect(_texts(controller.secondaryCues), <String>['chosen']);
      expect(controller.secondaryIsSplitFromPrimary, isFalse);
      expect(controller.cues.first.text, '傘もないのに');

      controller.clearSecondaryCues();
      expect(controller.secondaryCues, isEmpty);
      controller.setBilingualSplit(VideoBilingualSplitMode.bottomPrimary);
      expect(controller.secondaryCues.first.text, '傘もないのに');
    });

    test('换成单语字幕：不拆，也不留着上一份的另一行', () {
      controller
        ..setBilingualSplit(VideoBilingualSplitMode.topPrimary)
        ..setCues(_bilingual());
      expect(controller.secondaryCues, isNotEmpty);
      controller.setCues(<AudioCue>[
        for (int i = 0; i < 5; i++) _cue(i * 1000, <String>['そうだね$i']),
      ]);
      expect(controller.bilingualLayout, isNull);
      expect(controller.secondaryCues, isEmpty);
      expect(controller.cues, hasLength(5));
    });

    test('拆开之前手改过的整句：拆开后两行都按改后的来', () {
      controller
        ..setBilingualSplit(VideoBilingualSplitMode.topPrimary)
        ..setCues(_bilingual())
        ..setCueOverrides(
          SubtitleCueOverrides(<(int, String), SubtitleCueOverride>{
            (3000, '帰り道で 回去的路上'): SubtitleCueOverride(text: '帰りに\n回程'),
            (0, '傘もないのに'): SubtitleCueOverride(text: '傘もなくて'),
          }),
        );
      expect(controller.cues.first.text, '傘もなくて');
      expect(controller.cues[3].text, '帰りに');
      expect(controller.secondaryCues[2].text, '回程');
    });
  });

  testWidgets('面板行写出认出的上下行，点选回报', (WidgetTester tester) async {
    final List<VideoBilingualSplitMode> picked = <VideoBilingualSplitMode>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoBilingualSplitRow(
            layout: detectBilingualCueLayout(_bilingual())!,
            mode: VideoBilingualSplitMode.none,
            onChanged: picked.add,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.text(
        t.video_subtitle_split_layout(
          top: t.video_subtitle_split_script_japanese,
          bottom: t.video_subtitle_split_script_chinese,
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text(t.video_subtitle_split_top_primary));
    expect(picked, <VideoBilingualSplitMode>[
      VideoBilingualSplitMode.topPrimary,
    ]);
  });

  testWidgets('印英双语面板行写出 हिन्दी 与拉丁字母，拆分主副正确', (WidgetTester tester) async {
    final List<AudioCue> hiEn = <AudioCue>[
      _cue(0, <String>['आज मौसम अच्छा है।', 'The weather is nice today.']),
      _cue(1000, <String>['हम पार्क में जाएंगे।', 'We will go to the park.']),
      _cue(2000, <String>['यह किताब अच्छी है।', 'This book is good.']),
    ];
    final BilingualLineLayout layout = detectBilingualCueLayout(hiEn)!;
    expect(layout.top, SubtitleLineScript.devanagari);
    expect(layout.bottom, SubtitleLineScript.latin);
    final ({List<AudioCue> primary, List<AudioCue> secondary}) split =
        splitBilingualCues(
          hiEn,
          layout: layout,
          mode: VideoBilingualSplitMode.topPrimary,
        );
    expect(_texts(split.primary), <String>[
      'आज मौसम अच्छा है।',
      'हम पार्क में जाएंगे।',
      'यह किताब अच्छी है।',
    ]);
    expect(_texts(split.secondary), <String>[
      'The weather is nice today.',
      'We will go to the park.',
      'This book is good.',
    ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoBilingualSplitRow(
            layout: layout,
            mode: VideoBilingualSplitMode.none,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.text(
        t.video_subtitle_split_layout(
          top: 'हिन्दी',
          bottom: t.video_subtitle_split_script_latin,
        ),
      ),
      findsOneWidget,
    );
  });
}
