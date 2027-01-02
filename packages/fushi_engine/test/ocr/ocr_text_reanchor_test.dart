import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ai_ocr_refiner.dart';
import 'package:test/test.dart';

List<List<double>> _quad(double l, double t, double r, double b) =>
    <List<double>>[
      <double>[l, t],
      <double>[r, t],
      <double>[r, b],
      <double>[l, b],
    ];

/// 竖排块：每列宽 30、每字高 30，从右往左排；每列可另给起点。
MokuroBlock _vertical(List<String> lines, {bool glyphs = true}) {
  final List<List<List<double>>> coords = <List<List<double>>>[];
  final List<MangaOcrTextRegion> regions = <MangaOcrTextRegion>[];
  int at = 0;
  for (int i = 0; i < lines.length; i++) {
    final double left = 400 - i * 40;
    coords.add(_quad(left, 100, left + 30, 100 + lines[i].length * 30));
    for (int k = 0; k < lines[i].length; k++) {
      regions.add(
        MangaOcrTextRegion(
          rectangle: MokuroRect.fromLTRB(
            left,
            100 + k * 30,
            left + 30,
            130 + k * 30,
          ),
          utf16Start: at,
          utf16End: ++at,
        ),
      );
    }
  }
  return MokuroBlock(
    rectangle: MokuroRect.fromLTRB(440 - lines.length * 40, 100, 430, 500),
    isVertical: true,
    fontSize: 30,
    zIndex: 0,
    lines: lines,
    linesCoords: coords,
    regions: glyphs ? regions : null,
    confidence: 0.35,
  );
}

/// 第 [index] 次出现的 [char] 的热区。
MokuroRect _cellOf(MokuroBlock block, String char, [int index = 0]) {
  final String text = block.lines.join();
  int at = text.indexOf(char);
  for (int i = 0; i < index; i++) {
    at = text.indexOf(char, at + 1);
  }
  return block.regions!
      .singleWhere((MangaOcrTextRegion r) => r.utf16Start == at)
      .rectangle;
}

void _expectComplete(MokuroBlock block) {
  final String text = block.lines.join();
  final Set<int> covered = <int>{
    for (final MangaOcrTextRegion r in block.regions!)
      for (int i = r.utf16Start; i < r.utf16End; i++) i,
  };
  for (int i = 0; i < text.length; i++) {
    if (text[i].trim().isNotEmpty) expect(covered, contains(i));
  }
  expect(block.linesCoords, hasLength(block.lines.length));
}

void main() {
  // 用户截图的那一块：《ささやくように恋を唄う 11》第 3 页。
  final MokuroBlock reported = _vertical(<String>[
    'いっ',
    '一度の失恋で',
    'そんなに泣きなさんな',
  ]);

  for (final String reply in <String>[
    '一度の失恋で\nそんなに泣きなさんな',
    '一度の失恋でそんなに泣きなさんな',
    // 行数碰巧与行框相等：不能逐行硬对。
    '一度の失恋で\nそんなに\n泣きなさんな',
  ]) {
    test('模型删掉一列手写字：其余各列一个字都不挪（${reply.split('\n').length} 行）', () {
      final MokuroBlock out = applyMangaAiOcrText(reported, reply);
      expect(out.lines, <String>['一度の失恋で', 'そんなに泣きなさんな']);
      _expectComplete(out);
      for (final String c in <String>['一', '恋', '泣', 'き']) {
        expect(_cellOf(out, c), _cellOf(reported, c), reason: c);
      }
      expect(out.linesCoords, reported.linesCoords!.sublist(1));
    });
  }

  test('改错字：替换的字用原字的格，前后都不动', () {
    final MokuroBlock source = _vertical(<String>['再にそよいで', '睛れを請う']);
    final MokuroBlock out = applyMangaAiOcrText(source, '雨にそよいで晴れを請う');
    expect(out.lines, <String>['雨にそよいで', '晴れを請う']);
    expect(_cellOf(out, '雨'), _cellOf(source, '再'));
    expect(_cellOf(out, '晴'), _cellOf(source, '睛'));
    expect(_cellOf(out, '請'), _cellOf(source, '請'));
  });

  test('本地漏读一个字：只有相邻两字让出地方', () {
    final MokuroBlock source = _vertical(<String>['おはうございます']);
    final MokuroBlock out = applyMangaAiOcrText(source, 'おはようございます');
    _expectComplete(out);
    expect(_cellOf(out, 'お'), _cellOf(source, 'お'));
    expect(_cellOf(out, 'ご'), _cellOf(source, 'ご'));
    expect(_cellOf(out, 'は').top, _cellOf(source, 'は').top);
    expect(_cellOf(out, 'う').bottom, _cellOf(source, 'う').bottom);
    expect(_cellOf(out, 'よ').height, closeTo(20, 1e-6));
  });

  test('本地把一个字读成两个：合并后的字占满两格', () {
    final MokuroBlock source = _vertical(<String>['そのネ申様だ']);
    final MokuroBlock out = applyMangaAiOcrText(source, 'その神様だ');
    final MokuroRect cell = _cellOf(out, '神');
    expect(cell.top, _cellOf(source, 'ネ').top);
    expect(cell.bottom, _cellOf(source, '申').bottom);
    expect(_cellOf(out, '様'), _cellOf(source, '様'));
  });

  test('本地读成乱码：没有锚点，模型行数对得上就逐行落', () {
    final MokuroBlock out = applyMangaAiOcrText(
      _vertical(<String>['ロ口X', 'VVWW']),
      'おはよ\n元気かい',
    );
    expect(out.lines, <String>['おはよ', '元気かい']);
    _expectComplete(out);
  });

  test('大半是新补的字：连着对上的那几行仍锚住', () {
    final MokuroBlock source = _vertical(<String>['原作天乃聖樹', '漫画猫月']);
    final MokuroBlock out = applyMangaAiOcrText(
      source,
      '原作天乃聖樹漫画猫月本書の無断複製は著作権法上での例外を除き禁じられています',
    );
    expect(_cellOf(out, '聖'), _cellOf(source, '聖'));
    expect(_cellOf(out, '漫'), _cellOf(source, '漫'));
    _expectComplete(out);
  });

  test('没有逐字热区的块（斜行 / 整块识别）：分行仍跟着印刷的行，不凭空造热区', () {
    final MokuroBlock out = applyMangaAiOcrText(
      _vertical(<String>['いっ', '一度の失恋で', 'そんなに泣きなさんな'], glyphs: false),
      '一度の失恋で\nそんなに\n泣きなさんな',
    );
    expect(out.lines, <String>['一度の失恋で', 'そんなに泣きなさんな']);
    expect(out.regions, isNull);
  });

  test('拉丁词印在两行上：整词留在前一行，热区仍在各自印着的地方', () {
    MangaOcrTextRegion cell(int at, double left, double top) =>
        MangaOcrTextRegion(
          rectangle: MokuroRect.fromLTRB(left, top, left + 10, top + 20),
          utf16Start: at,
          utf16End: at + 1,
        );
    final MokuroBlock source = MokuroBlock(
      rectangle: const MokuroRect.fromLTRB(0, 0, 60, 50),
      isVertical: false,
      fontSize: 20,
      zIndex: 0,
      lines: const <String>['SOME', 'THlNG'],
      linesCoords: <List<List<double>>>[
        _quad(0, 0, 40, 20),
        _quad(0, 30, 50, 50),
      ],
      regions: <MangaOcrTextRegion>[
        for (int i = 0; i < 4; i++) cell(i, i * 10, 0),
        for (int i = 0; i < 5; i++) cell(4 + i, i * 10, 30),
      ],
    );
    final MokuroBlock out = applyMangaAiOcrText(source, 'SOMETHING');
    expect(out.lines, <String>['SOMETHING']);
    expect(_cellOf(out, 'T').top, 30);
    expect(_cellOf(out, 'S').top, 0);
  });

  group('修旧书', () {
    MokuroImage page(MokuroBlock block) => MokuroImage(
      url: 'p3.jpg',
      size: const MokuroSize(1441, 2048),
      blocks: <MokuroBlock>[block],
    );
    // 旧版落盘的样子。
    final MokuroBlock broken = MokuroBlock(
      rectangle: reported.rectangle,
      isVertical: true,
      fontSize: 30,
      zIndex: 0,
      lines: const <String>['一度', 'の失恋でそ', 'んなに泣きなさんな'],
      linesCoords: reported.linesCoords,
      confidence: 0.35,
      aiRecognized: true,
    );

    test('按本地原件重新锚：文字不变，修过的不再修', () {
      final MokuroImage fixed = repairMangaAiOcrGeometry(
        page(broken),
        page(reported),
      )!;
      final MokuroBlock out = fixed.blocks.single;
      expect(out.lines, <String>['一度の失恋で', 'そんなに泣きなさんな']);
      expect(out.lines.join(), broken.lines.join());
      expect(out.aiRecognized, isTrue);
      expect(_cellOf(out, '泣'), _cellOf(reported, '泣'));
      expect(repairMangaAiOcrGeometry(fixed, page(reported)), isNull);
    });

    test('原件里没有同一个框、页尺寸不同、块没被大模型改过：不动', () {
      final MokuroBlock moved = MokuroBlock(
        rectangle: const MokuroRect.fromLTRB(1, 2, 3, 4),
        isVertical: true,
        fontSize: 30,
        zIndex: 0,
        lines: reported.lines,
        linesCoords: reported.linesCoords,
        regions: reported.regions,
      );
      expect(repairMangaAiOcrGeometry(page(broken), page(moved)), isNull);
      expect(
        repairMangaAiOcrGeometry(
          page(broken),
          MokuroImage(
            url: 'p3.jpg',
            size: const MokuroSize(1, 1),
            blocks: <MokuroBlock>[reported],
          ),
        ),
        isNull,
      );
      expect(repairMangaAiOcrGeometry(page(reported), page(reported)), isNull);
    });
  });
}
