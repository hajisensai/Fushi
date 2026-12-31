// 拍板 3g6YdW5W91-rest 第 3 项：双语字幕按上下行拆主副的版式识别与逐句分界。
import 'package:fushi_engine/media/video/subtitle/bilingual_line_layout.dart';
import 'package:test/test.dart';

const BilingualLineLayout _jaZh = BilingualLineLayout(
  top: SubtitleLineScript.japanese,
  bottom: SubtitleLineScript.chinese,
);

int? _boundary(List<String> lines, [BilingualLineLayout layout = _jaZh]) =>
    bilingualLineBoundary(<SubtitleLineScript>[
      for (final String line in lines) classifySubtitleLine(line),
    ], layout);

void main() {
  test(
    'layout: majority of two-script cues decides which script is on top',
    () {
      expect(
        detectBilingualLineLayout(<List<String>>[
          <String>['傘もないのに', '连伞都没有'],
          <String>['了解', '明白'],
          <String>['帰り道', '回去的路上'],
          <String>['そうだね', '是啊'],
          <String>['♪～'],
        ]),
        _jaZh,
      );
      expect(
        detectBilingualLineLayout(<List<String>>[
          for (int i = 0; i < 4; i++) <String>['你好', 'Hello there'],
        ]),
        const BilingualLineLayout(
          top: SubtitleLineScript.chinese,
          bottom: SubtitleLineScript.latin,
        ),
      );
      expect(
        detectBilingualLineLayout(<List<String>>[
          <String>['आज मौसम अच्छा है।', 'The weather is nice today.'],
          <String>['हम पार्क में जाएंगे।', 'We will go to the park.'],
          <String>['मैं iPhone उपयोग करता हूँ।', 'I use an iPhone.'],
          <String>['।।।'],
        ]),
        const BilingualLineLayout(
          top: SubtitleLineScript.devanagari,
          bottom: SubtitleLineScript.latin,
        ),
      );
    },
  );

  test('classifySubtitleLine: Devanagari letters vs punctuation/digits', () {
    expect(
      classifySubtitleLine('नमस्ते दुनिया।'),
      SubtitleLineScript.devanagari,
    );
    expect(classifySubtitleLine('।।। १२३'), SubtitleLineScript.neutral);
  });

  test('layout: not bilingual', () {
    // 单语、两行对白都是日语。
    expect(
      detectBilingualLineLayout(<List<String>>[
        for (int i = 0; i < 10; i++) <String>['名前は', 'まだない'],
      ]),
      isNull,
    );
    // 零星几句夹英文歌名，占不到五分之一。
    expect(
      detectBilingualLineLayout(<List<String>>[
        for (int i = 0; i < 40; i++) <String>['そうだね'],
        for (int i = 0; i < 4; i++) <String>['Love Song', 'を歌います'],
      ]),
      isNull,
    );
    // 上下没有定式。
    expect(
      detectBilingualLineLayout(<List<String>>[
        for (int i = 0; i < 5; i++) <String>['おはよう', '早上好'],
        for (int i = 0; i < 4; i++) <String>['早上好', 'おはよう'],
      ]),
      isNull,
    );
    expect(detectBilingualLineLayout(const <List<String>>[]), isNull);
  });

  test('boundary', () {
    expect(_boundary(<String>['傘もないのに', '连伞都没有']), 1);
    expect(_boundary(<String>['傘もない', 'のにね', '连伞都没有']), 2);
    expect(_boundary(<String>['傘もない', '连伞', '都没有']), 1);
    // 纯汉字的日语句：中间分开。
    expect(_boundary(<String>['了解', '明白']), 1);
    // 单行、两行都是日语、版式对不上的两种文字：不分。
    expect(_boundary(<String>['そうだね']), isNull);
    expect(_boundary(<String>['名前は', 'まだない']), isNull);
    expect(_boundary(<String>['OK', 'そうだね']), isNull);
    expect(
      _boundary(
        <String>['आज मौसम अच्छा है।', 'The weather is nice today.'],
        const BilingualLineLayout(
          top: SubtitleLineScript.devanagari,
          bottom: SubtitleLineScript.latin,
        ),
      ),
      1,
    );
  });
}
