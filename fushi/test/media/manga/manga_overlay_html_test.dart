import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';

import '../../helpers/reader_engine_sources.dart';

MokuroImage _pageWithTwoBlocks() {
  return const MokuroImage(
    url: 'p001.jpg',
    size: MokuroSize(1000, 2000),
    blocks: <MokuroBlock>[
      MokuroBlock(
        rectangle: MokuroRect.fromLTWH(100, 200, 300, 400),
        isVertical: true,
        fontSize: 32,
        zIndex: 0,
        lines: <String>['一行目', '二行目'],
      ),
      MokuroBlock(
        rectangle: MokuroRect.fromLTWH(500, 600, 200, 100),
        isVertical: false,
        fontSize: 24,
        zIndex: 1,
        lines: <String>['横書き'],
      ),
    ],
  );
}

void main() {
  group('mangaOcrBoxesHtml', () {
    test('每个 block 生成一个 <p class="ocr-box">', () {
      final String html = mangaOcrBoxesHtml(_pageWithTwoBlocks());
      final int count = '<p class="ocr-box"'.allMatches(html).length;
      expect(count, 2, reason: '两个 block 应生成两个 ocr-box <p>');
    });

    test('多行拆成字符区域且 DOM 顺序连续，绝不含字面换行', () {
      final String html = mangaOcrBoxesHtml(_pageWithTwoBlocks());
      expect(
        'class="ocr-char"'.allMatches(html).length,
        9,
        reason: '竖排两行 6 字 + 横排 3 字都必须成为独立命中区域',
      );
      expect(
        html.indexOf('>一</span>') < html.indexOf('>二</span>'),
        isTrue,
        reason: '跨行扫描顺序必须保持 OCR 行顺序',
      );
      expect(html.contains('一行目\n二行目'), isFalse);
      expect(html.contains('一行目\\n二行目'), isFalse);
    });

    test('scanDelimiters 契约：换行符 \\n 在扫描分隔集里（故必须用 <br>）', () {
      // develop 的 ReaderSelectionScripts.scanDelimiters 是含 `\n` 的大标点集；
      // 若覆盖层用裸 `\n` 连接跨行文本，扫描会在换行处截断跨行长词。这里锚定该
      // 契约：源码含 scanDelimiters 且包含换行符，佐证覆盖层用 <br> 的必要性。
      final String scripts = ReaderSelectionScripts.source();
      expect(
        scripts.contains('scanDelimiters'),
        isTrue,
        reason: '选区脚本应定义 scanDelimiters（扫描分隔集）',
      );
      expect(
        scripts.contains(r'\n'),
        isTrue,
        reason: 'scanDelimiters 含换行 → 覆盖层必须用 <br> 而非 \\n',
      );
      // BLOCK_SELECTOR 认 p → <p class="ocr-box"> 能被 findParagraph 命中为块。
      expect(
        RegExp(r'BLOCK_SELECTOR:\s*.p[,\x27]').hasMatch(scripts),
        isTrue,
        reason: 'BLOCK_SELECTOR 必须含 p（覆盖层块级 <p> 才会被命中）',
      );
    });

    test('坐标按百分比换算（box / page.size）', () {
      final String html = mangaOcrBoxesHtml(_pageWithTwoBlocks());
      // block1: left=100/1000=10%, top=200/2000=10%, width=300/1000=30%, height=400/2000=20%
      expect(html.contains('left:10%'), isTrue);
      expect(html.contains('top:10%'), isTrue);
      expect(html.contains('width:30%'), isTrue);
      expect(html.contains('height:20%'), isTrue);
    });

    test('字号用容器查询单位 cqi（ERRATA H5），绝不用 font-size:% ', () {
      final String html = mangaOcrBoxesHtml(_pageWithTwoBlocks());
      // H5: font-size:% 相对父字号会塌缩让点击全 miss → 改用容器相对单位。
      // 用 cqi（inline-size 容器单位）而非 cqh：cqh 需 size containment，会塌缩
      // img 驱动的页高、两框重叠串字（设备实测过）。block0: fontSize 32 /
      // img_width 1000 * 100 = 3.2cqi。
      expect(html.contains('cqi'), isTrue, reason: 'OCR 框字号必须用容器查询单位 cqi');
      // 绝不能出现 font-size:<数字>%（相对父字号会塌缩）
      expect(
        RegExp(r'font-size:\s*[\d.]+%').hasMatch(html),
        isFalse,
        reason: '字号绝不能用百分比（相对父字号）',
      );
      expect(
        html.contains('font-size:3.2cqi'),
        isTrue,
        reason: 'block0 字号应为 32/1000*100=3.2cqi',
      );
    });

    test('font_size==0 不塌缩：用非零下限 cqi（ERRATA M1）', () {
      // mokuro 偶尔给 font_size==0 → font-size:0cqi 会把透明文字塌成 0 高、整框
      // 命中区域塌缩到原点点框全 miss。须落地非零下限（3cqi）。
      const MokuroImage page = MokuroImage(
        url: 'p.jpg',
        size: MokuroSize(1000, 1000),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(0, 0, 500, 500),
            isVertical: false,
            fontSize: 0, // ← 缺字段容错回退
            zIndex: 0,
            lines: <String>['あ'],
          ),
        ],
      );
      final String html = mangaOcrBoxesHtml(page);
      expect(
        html.contains('font-size:0cqi'),
        isFalse,
        reason: 'font_size==0 绝不能写出 font-size:0cqi（塌缩）',
      );
      expect(
        html.contains('font-size:3cqi'),
        isTrue,
        reason: 'font_size==0 应回退到非零下限 3cqi',
      );
    });

    test('竖排框带 writing-mode:vertical-rl，横排框不带', () {
      final String html = mangaOcrBoxesHtml(_pageWithTwoBlocks());
      expect(
        'writing-mode:vertical-rl'.allMatches(html).length,
        1,
        reason: '仅竖排 block 应带 vertical-rl',
      );
    });

    test('文字 transparent + margin/padding 清零，字符公共命中样式不重复内联', () {
      final String html = mangaOcrBoxesHtml(_pageWithTwoBlocks());
      expect(html.contains('color:transparent'), isTrue);
      expect(html.contains('margin:0'), isTrue);
      expect(html.contains('padding:0'), isTrue);
      expect(html.contains('class="ocr-char"'), isTrue);
      expect(
        html.contains('position:absolute;display:block'),
        isFalse,
        reason: '密集页面不能为每个字符重复公共 CSS，否则 WebView 文档会膨胀并超时',
      );
    });

    test('HTML 特殊字符转义（< > & 不破坏结构）', () {
      const MokuroImage page = MokuroImage(
        url: 'p.jpg',
        size: MokuroSize(100, 100),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(0, 0, 10, 10),
            isVertical: false,
            fontSize: 10,
            zIndex: 0,
            lines: <String>['a<b>&c'],
          ),
        ],
      );
      final String html = mangaOcrBoxesHtml(page);
      expect(html.contains('>&lt;</span>'), isTrue);
      expect(html.contains('>&gt;</span>'), isTrue);
      expect(
        html.contains('>&amp;</span>'),
        isTrue,
        reason: '字符区域里的 < > & 必须分别转义',
      );
    });

    test('Lens 拆开的竖排气泡合成整句，并排除窄假名注音', () {
      // 取自 BUG-1333 用户实际 Lens 缓存 page-000003.jpg 的块形状：
      // 「大丈夫だよな?」被拆成注音 + 三个正文列。
      const MokuroImage page = MokuroImage(
        url: 'page-000003.jpg',
        size: MokuroSize(1170, 1600),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(288, 565, 309, 675),
            isVertical: true,
            fontSize: 21,
            zIndex: 0,
            lines: <String>['だいじょうぶ'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(250, 561, 288, 687),
            isVertical: true,
            fontSize: 37,
            zIndex: 1,
            lines: <String>['大丈夫'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(205, 565, 240, 687),
            isVertical: true,
            fontSize: 34,
            zIndex: 2,
            lines: <String>['だよな'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(164, 644, 177, 683),
            isVertical: true,
            fontSize: 22,
            zIndex: 3,
            lines: <String>['?'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(322, 560, 360, 686),
            isVertical: true,
            fontSize: 34,
            zIndex: 4,
            lines: <String>['なに?'],
          ),
        ],
      );

      expect(mangaBlockSentenceTexts(page), <String>[
        '大丈夫だよな?',
        '大丈夫だよな?',
        '大丈夫だよな?',
        '大丈夫だよな?',
        'なに?',
      ], reason: '相邻正文列应按竖排阅读顺序合并；右侧窄假名只作注音');

      final String html = mangaOcrBoxesHtml(page);
      expect('data-manga-sentence="大丈夫だよな?"'.allMatches(html).length, 4);
      expect(
        'data-manga-sentence-group="0"'.allMatches(html).length,
        4,
        reason: '同一气泡的每个 OCR 块必须共享定位组',
      );
      expect(
        '<p class="ocr-box" data-ocr-orientation="vertical"'
            .allMatches(html)
            .length,
        5,
      );
    });

    test('横排相邻行合句但在强句末停止', () {
      const MokuroImage page = MokuroImage(
        url: 'horizontal.jpg',
        size: MokuroSize(1000, 1000),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(100, 100, 120, 30),
            isVertical: false,
            fontSize: 30,
            zIndex: 0,
            lines: <String>['今日は'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(100, 138, 100, 30),
            isVertical: false,
            fontSize: 30,
            zIndex: 1,
            lines: <String>['晴れ。'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(100, 176, 100, 30),
            isVertical: false,
            fontSize: 30,
            zIndex: 2,
            lines: <String>['帰る。'],
          ),
        ],
      );

      expect(mangaBlockSentenceTexts(page), <String>[
        '今日は晴れ。',
        '今日は晴れ。',
        '帰る。',
      ]);
      final String html = mangaOcrBoxesHtml(page);
      expect(
        '<p class="ocr-box" data-ocr-orientation="horizontal"'
            .allMatches(html)
            .length,
        3,
      );
    });

    test('选区 payload 读取整句、方向、精确页，并以整组边界作为弹窗锚点', () {
      final String scripts = readerEngineFile('selection');
      expect(scripts.contains("closest('[data-manga-sentence]')"), isTrue);
      expect(scripts.contains("getAttribute('data-ocr-orientation')"), isTrue);
      expect(
        scripts.contains(
          'querySelectorAll(\n'
          "        '.ocr-box[data-manga-sentence-group]'\n"
          '      )',
        ),
        isTrue,
      );
      expect(
        scripts.contains('rect: mangaGroupRect || this.getSelectionRect(x, y)'),
        isTrue,
        reason: '竖排应以完整气泡左右边界避让，横排应以整行上下边界避让',
      );
      expect(
        scripts.contains(
          'glyphRect: mangaGroupRect ? this.getSelectionRect(x, y) : null',
        ),
        isTrue,
        reason: 'BUG-3604：整句并集四周放不下弹窗时，宿主要退回贴被点字形定位',
      );
      expect(scripts.contains('verticalWriting: verticalWriting'), isTrue);
      expect(
        scripts.contains("Number(mangaPage.getAttribute('data-page'))"),
        isTrue,
        reason: '双页模式制卡必须携带 OCR 命中的精确页，不能只知道当前 spread',
      );
      expect(scripts.contains('mangaPageIndex: mangaPageIndex'), isTrue);
      expect(
        scripts.contains('mangaSentenceGroup: mangaGroupNumber'),
        isTrue,
        reason: '制卡裁切要靠句子组号回到原页 OCR 块，不能用视口矩形',
      );
    });
  });

  group('mangaSentenceGroupNormalizedRect', () {
    // 从 overlay HTML 里按块顺序读出组号：Dart 侧的映射必须与 JS 回传的
    // data-manga-sentence-group 是同一次分组。
    List<int> groupsOf(MokuroImage page) =>
        RegExp(r'data-manga-sentence-group="(\d+)"')
            .allMatches(mangaOcrBoxesHtml(page))
            .map((RegExpMatch m) => int.parse(m[1]!))
            .toList();

    test('同组块求并集后按页尺寸归一化', () {
      const MokuroImage page = MokuroImage(
        url: 'page-000003.jpg',
        size: MokuroSize(1170, 1600),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(288, 565, 309, 675),
            isVertical: true,
            fontSize: 21,
            zIndex: 0,
            lines: <String>['だいじょうぶ'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(250, 561, 288, 687),
            isVertical: true,
            fontSize: 37,
            zIndex: 1,
            lines: <String>['大丈夫'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(205, 565, 240, 687),
            isVertical: true,
            fontSize: 34,
            zIndex: 2,
            lines: <String>['だよな'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(164, 644, 177, 683),
            isVertical: true,
            fontSize: 22,
            zIndex: 3,
            lines: <String>['?'],
          ),
          MokuroBlock(
            rectangle: MokuroRect.fromLTRB(322, 560, 360, 686),
            isVertical: true,
            fontSize: 34,
            zIndex: 4,
            lines: <String>['なに?'],
          ),
        ],
      );
      final List<int> groups = groupsOf(page);
      expect(groups.sublist(0, 4).toSet().length, 1);
      expect(groups[4], isNot(groups[0]));
      expect(mangaSentenceGroupBlockIndices(page, groups[2]), <int>[
        0,
        1,
        2,
        3,
      ]);

      final Rect rect = mangaSentenceGroupNormalizedRect(page, groups[2])!;
      expect(rect.left, closeTo(164 / 1170, 1e-9));
      expect(rect.top, closeTo(561 / 1600, 1e-9));
      expect(rect.right, closeTo(309 / 1170, 1e-9));
      expect(rect.bottom, closeTo(687 / 1600, 1e-9));

      final Rect other = mangaSentenceGroupNormalizedRect(page, groups[4])!;
      expect(other.left, closeTo(322 / 1170, 1e-9));
    });

    test('不存在的组号 / 非法页尺寸返回 null', () {
      final MokuroImage page = _pageWithTwoBlocks();
      expect(mangaSentenceGroupNormalizedRect(page, 99), isNull);
      const MokuroImage zero = MokuroImage(
        url: 'z.jpg',
        size: MokuroSize(0, 0),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(1, 1, 2, 2),
            isVertical: false,
            fontSize: 10,
            zIndex: 0,
            lines: <String>['a'],
          ),
        ],
      );
      expect(mangaSentenceGroupNormalizedRect(zero, 0), isNull);
    });
  });

  group('mangaEffectiveTextRegions', () {
    test('横排从左到右、竖排从上到下拆字符，并保留 UTF-16 偏移', () {
      const MokuroBlock horizontal = MokuroBlock(
        rectangle: MokuroRect.fromLTWH(10, 20, 60, 10),
        isVertical: false,
        fontSize: 10,
        zIndex: 0,
        lines: <String>['日本語'],
      );
      final List<MangaOcrTextRegion> horizontalRegions =
          mangaEffectiveTextRegions(horizontal);
      expect(horizontalRegions.map((r) => r.rectangle).toList(), <MokuroRect>[
        const MokuroRect.fromLTWH(10, 20, 20, 10),
        const MokuroRect.fromLTWH(30, 20, 20, 10),
        const MokuroRect.fromLTWH(50, 20, 20, 10),
      ]);

      const MokuroBlock vertical = MokuroBlock(
        rectangle: MokuroRect.fromLTWH(80, 30, 12, 60),
        isVertical: true,
        fontSize: 10,
        zIndex: 0,
        lines: <String>['𠮷野家'],
      );
      final List<MangaOcrTextRegion> verticalRegions =
          mangaEffectiveTextRegions(vertical);
      expect(verticalRegions.map((r) => r.rectangle).toList(), <MokuroRect>[
        const MokuroRect.fromLTWH(80, 30, 12, 20),
        const MokuroRect.fromLTWH(80, 50, 12, 20),
        const MokuroRect.fromLTWH(80, 70, 12, 20),
      ]);
      expect(verticalRegions.first.utf16Start, 0);
      expect(
        verticalRegions.first.utf16End,
        2,
        reason: '补充平面字符必须按 UTF-16 两个 code unit 计数',
      );
      expect(verticalRegions[1].utf16Start, 2);
    });

    test('多列竖排按右到左分列，lines_coords 优先使用真实行框', () {
      const MokuroBlock fallback = MokuroBlock(
        rectangle: MokuroRect.fromLTWH(10, 20, 40, 100),
        isVertical: true,
        fontSize: 10,
        zIndex: 0,
        lines: <String>['右', '左'],
      );
      final List<MangaOcrTextRegion> fallbackRegions =
          mangaEffectiveTextRegions(fallback);
      expect(
        fallbackRegions[0].rectangle,
        const MokuroRect.fromLTWH(30, 20, 20, 100),
      );
      expect(
        fallbackRegions[1].rectangle,
        const MokuroRect.fromLTWH(10, 20, 20, 100),
      );

      const MokuroBlock withCoordinates = MokuroBlock(
        rectangle: MokuroRect.fromLTWH(0, 0, 100, 100),
        isVertical: false,
        fontSize: 10,
        zIndex: 0,
        lines: <String>['AB'],
        linesCoords: <List<List<double>>>[
          <List<double>>[
            <double>[20, 30],
            <double>[80, 30],
            <double>[80, 50],
            <double>[20, 50],
          ],
        ],
      );
      final List<MangaOcrTextRegion> coordinateRegions =
          mangaEffectiveTextRegions(withCoordinates);
      expect(
        coordinateRegions[0].rectangle,
        const MokuroRect.fromLTWH(20, 30, 30, 20),
      );
      expect(
        coordinateRegions[1].rectangle,
        const MokuroRect.fromLTWH(50, 30, 30, 20),
      );
    });
  });

  // BUG-3333：引擎给的字级区域与文字对不上时，整块改走行几何，不逐个丢字。
  group('mangaEffectiveTextRegions 字级区域对不上文字时整块回退 (BUG-3333)', () {
    MangaOcrTextRegion region(double left, int start, int end) =>
        MangaOcrTextRegion(
          rectangle: MokuroRect.fromLTWH(left, 0, 10, 10),
          utf16Start: start,
          utf16End: end,
        );

    MokuroBlock blockWith(List<String> lines, List<MangaOcrTextRegion> r) =>
        MokuroBlock(
          rectangle: const MokuroRect.fromLTWH(100, 200, 300, 30),
          isVertical: false,
          fontSize: 10,
          zIndex: 0,
          lines: lines,
          regions: r,
        );

    List<MangaOcrTextRegion> geometryOf(MokuroBlock block) =>
        mangaEffectiveTextRegions(
          MokuroBlock(
            rectangle: block.rectangle,
            isVertical: block.isVertical,
            fontSize: block.fontSize,
            zIndex: block.zIndex,
            lines: block.lines,
          ),
        );

    List<(MokuroRect, int, int)> shape(List<MangaOcrTextRegion> regions) =>
        <(MokuroRect, int, int)>[
          for (final MangaOcrTextRegion r in regions)
            (r.rectangle, r.utf16Start, r.utf16End),
        ];

    test('全部对得上：照用引擎给的区域', () {
      final List<MangaOcrTextRegion> supplied = <MangaOcrTextRegion>[
        region(0, 0, 1),
        region(10, 1, 2),
        region(20, 2, 3),
      ];
      final MokuroBlock block = blockWith(<String>['日本語'], supplied);
      expect(identical(mangaEffectiveTextRegions(block), supplied), isTrue);
    });

    test('空白不要求有区域：拉丁文空格不覆盖仍算对得上', () {
      final List<MangaOcrTextRegion> supplied = <MangaOcrTextRegion>[
        region(0, 0, 1),
        region(20, 2, 3),
      ];
      final MokuroBlock block = blockWith(<String>['A B'], supplied);
      expect(identical(mangaEffectiveTextRegions(block), supplied), isTrue);
    });

    test('部分对不上（一个越界）：整块换行几何，每个字都有区域', () {
      final MokuroBlock block = blockWith(
        <String>['日本語'],
        <MangaOcrTextRegion>[
          region(0, 0, 1),
          region(10, 1, 2),
          region(20, 999, 1000),
        ],
      );
      final List<MangaOcrTextRegion> regions = mangaEffectiveTextRegions(block);
      expect(regions, hasLength(3));
      expect(shape(regions), shape(geometryOf(block)));
    });

    test('全部对不上：整块换行几何，覆盖层不会变成点不到的空框', () {
      final MokuroBlock block = blockWith(
        <String>['日本語'],
        <MangaOcrTextRegion>[region(0, 10, 11), region(10, 11, 12)],
      );
      expect(shape(mangaEffectiveTextRegions(block)), shape(geometryOf(block)));
      final String html = mangaOcrBoxesHtml(
        MokuroImage(
          url: 'p.jpg',
          size: const MokuroSize(1000, 1000),
          blocks: <MokuroBlock>[block],
        ),
      );
      expect(
        RegExp(
          r'<span class="ocr-char"[^>]*>([^<]*)</span>',
        ).allMatches(html).map((RegExpMatch m) => m.group(1)).toList(),
        <String>['日', '本', '語'],
      );
    });

    test('AI 重读后文字变长：旧区域只盖住前半句，整块换行几何', () {
      // 原文「日本」两个区域，重读成「日本語です」：旧区域都在句内但盖不全。
      final MokuroBlock block = blockWith(
        <String>['日本語です'],
        <MangaOcrTextRegion>[region(0, 0, 1), region(10, 1, 2)],
      );
      final List<MangaOcrTextRegion> regions = mangaEffectiveTextRegions(block);
      expect(regions, hasLength(5));
      expect(shape(regions), shape(geometryOf(block)));
    });

    test('AI 重读后文字变短：旧区域越界，整块换行几何', () {
      final MokuroBlock block = blockWith(
        <String>['日本'],
        <MangaOcrTextRegion>[
          region(0, 0, 1),
          region(10, 1, 2),
          region(20, 2, 3),
          region(30, 3, 4),
        ],
      );
      final List<MangaOcrTextRegion> regions = mangaEffectiveTextRegions(block);
      expect(regions, hasLength(2));
      expect(shape(regions), shape(geometryOf(block)));
    });

    test('偏移落在代理对中间：不算对得上', () {
      // 「𠮷」占两个 UTF-16 单元，偏移 1 切在它中间。
      final MokuroBlock block = blockWith(
        <String>['𠮷野'],
        <MangaOcrTextRegion>[region(0, 0, 1), region(10, 1, 3)],
      );
      expect(shape(mangaEffectiveTextRegions(block)), shape(geometryOf(block)));
    });
  });

  group('mangaPageDivHtml', () {
    test('包 <div class="manga-page"> + container-type:inline-size + <img '
        'pointer-events:none> + 框', () {
      final String html = mangaPageDivHtml(
        _pageWithTwoBlocks(),
        'manga.local/0/p001.jpg',
      );
      expect(html.contains('<div class="manga-page"'), isTrue);
      // H5: 容器查询上下文必须在 .manga-page 上（cqi 才有参照宽）。用 inline-size
      // 而非 size（size 会塌缩 img 驱动的页高、两框重叠串字）。
      expect(
        html.contains('container-type:inline-size'),
        isTrue,
        reason: '.manga-page 必须声明 container-type:inline-size 供 cqi 参照',
      );
      // 页图只写 data-src，src 由文档脚本在视口可用后挂（BUG-5938）。
      expect(html.contains('<img data-src="manga.local/0/p001.jpg"'), isTrue);
      expect(html.contains('<img src='), isFalse);
      // 底图必须 pointer-events:none（点裸图→放大，点框→查词，互斥命中）
      expect(
        RegExp(r'<img[^>]*pointer-events\s*:\s*none').hasMatch(html),
        isTrue,
        reason: '底图 <img> 必须 pointer-events:none',
      );
      expect(html.contains('<p class="ocr-box"'), isTrue);
    });

    // spread 页同时受槽宽与 100vh 限制，横屏/矮窗口都不得裁切。
    test('spread 单页同时受 100vw 与 100vh 宽高约束', () {
      final String html = mangaPageDivHtml(
        _pageWithTwoBlocks(),
        'p.jpg',
        pagesInSpread: 1,
        isWebtoon: false,
      );
      // 1000×2000：宽=min(100vw,50vh)，高=min(100vh,200vw)。
      expect(html.contains('width:min(100vw,50vh)'), isTrue);
      expect(html.contains('height:min(100vh,200vw)'), isTrue);
      expect(
        html.contains('aspect-ratio:'),
        isTrue,
        reason: 'OCR 覆盖层仍需与原图保持同一宽高比',
      );
    });

    test('折叠屏铰链缝：双页每页让出半条缝，单页不受影响', () {
      final String html = mangaPageDivHtml(
        _pageWithTwoBlocks(),
        'p.jpg',
        pagesInSpread: 2,
        isWebtoon: false,
        spreadGutterPx: 24,
      );
      expect(html, contains('width:min(calc(50vw - 12px),50vh)'));
      expect(html, contains('height:min(100vh,calc((50vw - 12px) * 2))'));
      final String solo = mangaPageDivHtml(
        _pageWithTwoBlocks(),
        'p.jpg',
        pagesInSpread: 1,
        isWebtoon: false,
        spreadGutterPx: 24,
      );
      expect(solo, contains('width:min(100vw,50vh)'), reason: '宽页独占一屏没有「两页之间」');
    });

    test('折叠屏铰链缝：跨页容器两页之间留出整条缝', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        spreadGutterPx: 24,
      );
      expect(doc, contains('column-gap:24px;'));
      final String flat = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      expect(flat, isNot(contains('column-gap:')));
    });

    test('spread 双页每页最多 50vw 且高度不超过 100vh', () {
      final String html = mangaPageDivHtml(
        _pageWithTwoBlocks(),
        'p.jpg',
        pagesInSpread: 2,
        isWebtoon: false,
      );
      expect(html.contains('width:min(50vw,50vh)'), isTrue);
      expect(html.contains('height:min(100vh,100vw)'), isTrue);
    });

    test('webtoon → .manga-page div 不内联 width（宽由 style 块 width:100vw 给）', () {
      // 用无 OCR 框的页：OCR 框自带 width:% 会干扰「div 是否内联 width」的判定。
      const MokuroImage blank = MokuroImage(
        url: 'p.jpg',
        size: MokuroSize(800, 1200),
        blocks: <MokuroBlock>[],
      );
      final String html = mangaPageDivHtml(
        blank,
        'p.jpg',
        pagesInSpread: 1,
        isWebtoon: true,
      );
      // .manga-page div 的 style 不含 vw 宽（webtoon 宽由外部 style 块给）。
      expect(
        html.contains('width:100vw'),
        isFalse,
        reason: 'webtoon 页 div 不应内联 width:100vw',
      );
      expect(html.contains('width:50vw'), isFalse);
      expect(html.contains('aspect-ratio:'), isTrue);
      // webtoon 底图必须 lazy 加载（整书单文档，避免一次性解码全卷）。
      expect(
        html.contains('loading="lazy"'),
        isTrue,
        reason: 'webtoon <img> 必须 loading="lazy"',
      );
    });
  });

  group('mangaWindowDocument', () {
    test('spread RTL → flex-row + direction:rtl，内联选词 JS + null-guard', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page],
        <String>['manga.local/0/p001.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: ReaderSelectionScripts.source(),
      );
      expect(doc.contains('<!DOCTYPE html>'), isTrue);
      expect(doc.contains('flex-direction:row'), isTrue);
      expect(doc.contains('direction:rtl'), isTrue);
      // 内联选词 JS 源进文档
      expect(doc.contains('window.fushiSelection'), isTrue);
      // 调 selectText 前必须 null-guard bridge
      expect(doc.contains('window.flutter_inappwebview'), isTrue);
      expect(
        doc.contains(
          'selection.selectFromPosition(node, 0, 40, x, y, fromHover)',
        ),
        isTrue,
        reason: '字符区域命中后必须带 maxLength=40 进入统一查词管线',
      );
      // 唯一一个 pointerup 监听
      expect(
        'pointerup'.allMatches(doc).length,
        1,
        reason: '全文档恰好一个 pointerup 监听（C1 收敛不变式）',
      );
    });

    test('spread 视口裁剪 + translateX 翻页机（ERRATA C1）', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: ReaderSelectionScripts.source(),
        pageSpreadIndices: <int>[0, 1],
        currentSpread: 1,
      );
      // 外层固定视口 overflow:hidden（只显示当前跨页）。
      expect(
        doc.contains('#manga-viewport{overflow:hidden'),
        isTrue,
        reason: 'spread 必须有 overflow:hidden 视口裁剪',
      );
      expect(doc.contains('id="manga-viewport"'), isTrue);
      // strip 用 translateX 平移；翻页机 + 恢复定位函数存在。
      expect(
        doc.contains('__mangaApplyTranslate'),
        isTrue,
        reason: 'spread 必须有 translateX 定位函数',
      );
      expect(doc.contains('translateX'), isTrue);
      // 翻页手势报 onMangaTurn。
      expect(
        doc.contains('onMangaTurn'),
        isTrue,
        reason: 'spread swipe 必须报 onMangaTurn',
      );
      // 恢复定位用到 currentSpread=1。
      expect(
        RegExp(r'CURRENT\s*=\s*1').hasMatch(doc),
        isTrue,
        reason: '恢复定位必须用 currentSpread',
      );
      // 每页带 data-spread 标注（供 JS 按跨页分组）。
      expect(doc.contains('data-spread="0"'), isTrue);
      expect(doc.contains('data-spread="1"'), isTrue);
    });

    test('裸图单击不打开大图，OCR 区单击或 Shift 悬停都能查词', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: ReaderSelectionScripts.source(),
        pageSpreadIndices: <int>[0],
      );
      expect(
        doc.contains('onImageTap'),
        isFalse,
        reason: '裸图单击必须留在阅读器，不再打开独立大图',
      );
      // 裸图单击走空白回传、留在阅读器；阅读器内不再触发 OCR，所以 onTapEmpty
      // 回到无 payload（Dart 侧只回收焦点）。
      expect(doc.contains("b.callHandler('onTapEmpty');"), isTrue);
      expect(
        doc.contains('__mangaTapLookupAt'),
        isFalse,
        reason: '点击即识别已移除，不得再有回放钩子',
      );
      expect(
        doc.contains('__mangaSetRescanMode'),
        isFalse,
        reason: '框选重识别已移除，不得再有 JS 侧模式门',
      );
      expect(doc.contains('function _hitOcrChar(x, y)'), isTrue);
      expect(
        doc.contains('r.left - 4'),
        isTrue,
        reason: '不同缩放下都必须保留 Niratan 的 4 屏幕像素命中余量',
      );
      expect(
        doc.contains('area < bestArea'),
        isTrue,
        reason: '重叠字符区域必须选择面积最小者',
      );
      expect(
        doc.contains(
          'selection.selectFromPosition(node, 0, 40, x, y, fromHover)',
        ),
        isTrue,
        reason: '必须从精确命中的字符节点发起现有查词管线',
      );
      expect(
        doc.contains('_selectOcrChar(e.clientX, e.clientY, true)'),
        isTrue,
        reason: 'Shift 悬停必须复用同一精确字符命中路径',
      );
      expect(
        doc.contains("var HOVER_KEY_DEFAULT = 'shiftKey';") &&
            doc.contains('var HOVER_LOOKUP_ON_HOVER = false;') &&
            doc.contains('if (!keyHeld && !HOVER_LOOKUP_ON_HOVER)'),
        isTrue,
        reason: '默认仍需 Shift，显式开启 hover 后才省略修饰键',
      );
      // 收敛不变式：恰好一个 pointerup 监听。
      expect(
        "addEventListener('pointerup'".allMatches(doc).length,
        1,
        reason: '全文档恰好一个 pointerup 监听（C1 收敛不变式）',
      );
      expect(
        doc.contains('__mangaReplaceOcr'),
        isTrue,
        reason: '后台 OCR 必须能逐页热替换透明文字层',
      );
    });

    test('桌面 OCR 字格可拖选文本，且文本拖动不会翻页', () {
      final String doc = mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: ReaderSelectionScripts.source(),
        enableMouseTextSelection: true,
      );

      expect(
        doc.contains('.ocr-char{-webkit-user-select:text;user-select:text;}'),
        isTrue,
        reason: 'desktop OCR text must opt back into native selection',
      );
      expect(
        doc.contains("window.matchMedia('(any-pointer:fine)').matches"),
        isTrue,
      );
      expect(
        doc.contains("e.target.closest('.ocr-char')"),
        isTrue,
        reason: 'selection starts only when the mouse is on OCR text',
      );
      expect(
        doc.contains('if (textDrag) {'),
        isTrue,
        reason: 'mouse text drags must not turn the page',
      );
    });

    test('webtoon → 竖向堆叠（column）', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page],
        <String>['manga.local/0/p001.jpg'],
        mode: MangaReadingMode.webtoon,
        spreadDirection: 'rtl',
        inlineSelectionJs: ReaderSelectionScripts.source(),
      );
      expect(doc.contains('flex-direction:column'), isTrue);
      // webtoon 滚动近边缘报 onMangaScroll（ERRATA C1）。
      expect(
        doc.contains('onMangaScroll'),
        isTrue,
        reason: 'webtoon 滚动必须报 onMangaScroll',
      );
      // webtoon 不裁 spread 视口（靠文档竖滚）。
      expect(
        doc.contains('#manga-viewport{overflow:hidden'),
        isFalse,
        reason: 'webtoon 不应有 spread 视口裁剪',
      );
      // webtoon 模式不报 spread 翻页。
      expect(
        doc.contains('onMangaTurn'),
        isTrue,
        reason: '手势机仍内联（IS_WEBTOON 闸门内部不触发翻页）',
      );
    });

    test('spread 双页跨页：固定视口容器内完整居中', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageSpreadIndices: <int>[0, 0],
        pagesPerSpread: <int>[2, 2], // 同一双页跨页
      );
      expect(
        'width:min(50vw,50vh)'.allMatches(doc).length,
        2,
        reason: '双页各自受 50vw 与 100vh 双重约束',
      );
      expect(doc.contains('#manga-viewport{overflow:hidden'), isTrue);
      expect(doc.contains('class="manga-spread" data-spread="0"'), isTrue);
      expect(
        doc.contains(
          'width:100vw;height:100vh;align-items:center;'
          'justify-content:center',
        ),
        isTrue,
        reason: '每个 spread 必须有独立的全视口居中槽',
      );
    });

    test('spread 单页跨页：每页在独立 100vw 容器内 contain', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'ltr',
        inlineSelectionJs: '',
        pageSpreadIndices: <int>[0, 1],
        pagesPerSpread: <int>[1, 1], // 两个独立单页跨页
      );
      expect('width:min(100vw,50vh)'.allMatches(doc).length, 2);
      expect(
        'class="manga-spread"'.allMatches(doc).length,
        2,
        reason: '两个单页 spread 应各有一个固定视口容器',
      );
    });

    // HIGH-1：webtoon scroll 报**页内** fraction（(scrollY-offsetTop)/offsetHeight），
    // 与 __mangaScrollToSpread 恢复口径统一；绝非文档全局 y/docH。
    test('webtoon scroll 报页内 fraction（HIGH-1），非文档全局', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.webtoon,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      // 页内归一化：(y - page.offsetTop) / page.offsetHeight。
      expect(
        doc.contains('pages[i].offsetTop'),
        isTrue,
        reason: 'fraction 必须按视口顶部所在页的 offsetTop 算页内偏移',
      );
      expect(
        doc.contains('pages[i].offsetHeight'),
        isTrue,
        reason: 'fraction 分母必须是该页 offsetHeight（页内口径）',
      );
      // 旧的文档全局口径（scrollHeight - vh 当分母）必须移除。
      expect(
        doc.contains('scrollHeight - vh'),
        isFalse,
        reason: 'webtoon fraction 不得再用文档全局口径（scrollHeight-vh）',
      );
      // 恢复函数仍按页内 fraction 微调。
      expect(doc.contains('__mangaScrollToSpread'), isTrue);
      expect(
        doc.contains('page.offsetTop + (fraction'),
        isTrue,
        reason: '恢复定位必须 page.offsetTop + fraction*page.offsetHeight（同口径）',
      );
    });

    // BUG-051：桌面鼠标三种自然操作（滚轮/拖动/键盘）在 spread 模式全失效。
    // ① spread 必须监听 wheel→onMangaTurn（overflow:hidden 视口下滚轮本是死操作，
    //    复用为桌面 swipe 等价物）；② webtoon 不接 wheel→翻页（保留原生竖滚）；
    // ③ 禁用 user-select/user-drag + dragstart preventDefault，消除拖动残影「秃瓢」。
    test('spread 接 wheel→onMangaTurn 且 IS_WEBTOON=false 闸门放行（BUG-051）', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageSpreadIndices: <int>[0, 1],
      );
      // wheel 监听内联存在，且被 `if (!IS_WEBTOON) {` 闸门包裹（闸门在监听注册之前）。
      final int wheelIdx = doc.indexOf("addEventListener('wheel'");
      final int spreadWheelIdx = doc.indexOf(
        "addEventListener('wheel'",
        wheelIdx + 1,
      );
      final int gateIdx = doc.lastIndexOf('if (!IS_WEBTOON) {', spreadWheelIdx);
      expect(gateIdx >= 0, isTrue, reason: 'wheel 必须有 if(!IS_WEBTOON) 闸门');
      expect(
        spreadWheelIdx > gateIdx,
        isTrue,
        reason: 'wheel 监听必须在 !IS_WEBTOON 闸门之内',
      );
      // spread → IS_WEBTOON=false → 运行时闸门放行，滚轮翻页生效。
      expect(
        doc.contains('var IS_WEBTOON = false'),
        isTrue,
        reason: 'spread 必须 IS_WEBTOON=false（滚轮翻页生效）',
      );
      // wheel 回调必须 preventDefault（overflow:hidden 视口下消除无操作反馈）并按
      // deltaY 符号报 next/prev。
      expect(doc.contains('e.preventDefault()'), isTrue);
      expect(
        doc.contains("dir > 0 ? 'next' : 'prev'"),
        isTrue,
        reason: 'wheel 必须按滚动方向报 next/prev',
      );
      // 翻页触发按**累计位移**而非「一个事件 = 一页」：鼠标一格立即翻，触控板碎
      // delta 攒够才翻。旧实现首个事件就翻 + 320ms 全禁，滚轮上限约 3 页/秒。
      expect(
        doc.contains('_wheelAccum'),
        isTrue,
        reason: '滚轮翻页必须按累计 delta 触发，不能一个事件翻一页',
      );
      expect(
        doc.contains('_wheelLock = false; }, 110)'),
        isTrue,
        reason: '滚轮合并窗口 110ms（旧 320ms 把翻页上限压到约 3 页/秒）',
      );
    });

    test('webtoon IS_WEBTOON=true 运行时跳过 wheel→翻页（保留原生竖滚，BUG-051）', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.webtoon,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      // wheel 源码内联（与 onMangaTurn 同样常驻），但 IS_WEBTOON=true 让
      // if(!IS_WEBTOON) 闸门在运行时跳过滚轮翻页 → 不抢 WebView 原生竖滚。
      expect(
        doc.contains('var IS_WEBTOON = true'),
        isTrue,
        reason: 'webtoon 必须 IS_WEBTOON=true（运行时跳过滚轮翻页闸门）',
      );
    });

    test('spread + webtoon 都禁用原生选区/拖拽残影「秃瓢」（BUG-051）', () {
      final MokuroImage page = _pageWithTwoBlocks();
      for (final MangaReadingMode mode in <MangaReadingMode>[
        MangaReadingMode.spread,
        MangaReadingMode.webtoon,
      ]) {
        final String doc = mangaWindowDocument(
          <MokuroImage>[page],
          <String>['a.jpg'],
          mode: mode,
          spreadDirection: 'rtl',
          inlineSelectionJs: '',
        );
        // 文字选区禁用（查词走坐标式 DOM 读取，不依赖原生选区，故安全）。
        expect(
          doc.contains('user-select:none'),
          isTrue,
          reason: '$mode：必须禁用原生文字选区',
        );
        // 图片拖拽禁用 + dragstart 兜底 preventDefault。
        expect(
          doc.contains('user-drag:none'),
          isTrue,
          reason: '$mode：必须禁用原生图片拖拽',
        );
        expect(
          RegExp(r"addEventListener\(\s*'dragstart'").hasMatch(doc),
          isTrue,
          reason: '$mode：必须 preventDefault dragstart 兜底消除残影',
        );
      }
    });

    test('spread RTL 只反转组内页序，根 strip 保持 LTR 稳定几何', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String docRtl = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      // 同一个 spread 内部的两页 DOM 顺序不变（左右由 CSS direction 翻）；根 strip
      // 保持 LTR，让 offsetLeft 恒为 100vw 的整数倍。跨 spread 的排列顺序另见
      // 「spread RTL 的 strip 几何倒序」。
      expect(docRtl.indexOf('a.jpg') < docRtl.indexOf('b.jpg'), isTrue);
      expect(
        docRtl.contains(
          '#manga-root{display:flex;flex-direction:row;'
          'direction:ltr;',
        ),
        isTrue,
      );
      expect(docRtl.contains('justify-content:center;direction:rtl'), isTrue);

      final String docLtr = mangaWindowDocument(
        <MokuroImage>[page, page],
        <String>['a.jpg', 'b.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'ltr',
        inlineSelectionJs: '',
      );
      expect(docLtr.contains('justify-content:center;direction:ltr'), isTrue);
      expect(docLtr.contains('direction:rtl'), isFalse);
    });

    test('spread RTL 的 strip 几何倒序：下一跨页在左，翻页动画方向才对', () {
      final MokuroImage page = _pageWithTwoBlocks();
      List<int> spreadOrderOf(String doc) {
        // 只取 spread 容器：每页的 .manga-page 也带 data-spread，混进来会得到
        // [2,2,1,1,0,0] 这种成对序列。
        final RegExp re = RegExp(r'class="manga-spread" data-spread="(\d+)"');
        return re
            .allMatches(doc)
            .map((RegExpMatch m) => int.parse(m.group(1)!))
            .toList();
      }

      final String docRtl = mangaWindowDocument(
        <MokuroImage>[page, page, page],
        <String>['a.jpg', 'b.jpg', 'c.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        pageSpreadIndices: const <int>[0, 1, 2],
        inlineSelectionJs: '',
      );
      // RTL：spread 2 排在最左（offsetLeft 最小），所以「前进」= 画面向右滑、新页
      // 从左边进——与 tap zone / 方向键早已按 RTL 镜像的输入语义一致。
      // 修复前这里是 [0, 1, 2]：输入镜像了、视觉没镜像，按前进键画面往后退的方向滑。
      expect(spreadOrderOf(docRtl), <int>[2, 1, 0]);

      final String docLtr = mangaWindowDocument(
        <MokuroImage>[page, page, page],
        <String>['a.jpg', 'b.jpg', 'c.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'ltr',
        pageSpreadIndices: const <int>[0, 1, 2],
        inlineSelectionJs: '',
      );
      expect(spreadOrderOf(docLtr), <int>[0, 1, 2]);

      // 两个方向都必须保持根 strip 的 LTR 几何：offsetLeft 得是稳定的 100vw 整数倍，
      // 否则 __mangaApplyTranslate 的 -offsetLeft 口径失效（这正是当初钉死 LTR 的原因）。
      for (final String doc in <String>[docRtl, docLtr]) {
        expect(
          doc.contains(
            '#manga-root{display:flex;flex-direction:row;'
            'direction:ltr;',
          ),
          isTrue,
        );
      }
    });

    test('swipe 方向随 RTL 镜像，与 strip 几何同源', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page],
        <String>['a.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      // 拖动内容向左露出的是 strip 右边那一跨页；RTL 倒序后右边是 prev，所以判据
      // 必须含 IS_RTL。修复前是写死的 `dx < 0 ? 'next' : 'prev'`。
      expect(
        doc.contains("(swipeRight === IS_RTL) ? 'next' : 'prev'"),
        isTrue,
        reason: 'swipe 必须按 IS_RTL 镜像，否则与倒序后的 strip 几何相反',
      );
      expect(
        doc.contains("dx < 0 ? 'next' : 'prev'"),
        isFalse,
        reason: '不许再有不看阅读方向的写死 swipe 判据',
      );
    });

    test('键盘平移导出 __mangaPanBy，且平移被钳制在视口内', () {
      final MokuroImage page = _pageWithTwoBlocks();
      final String doc = mangaWindowDocument(
        <MokuroImage>[page],
        <String>['a.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      // 视口比例入参 + 「视野怎么动」的符号（故 _panBy 取负）。
      expect(
        doc.contains('window.__mangaPanBy = function(fx, fy){'),
        isTrue,
        reason: '方向键平移要走导出的 JS 入口，而不是在 JS 里自己监听键盘',
      );
      expect(
        doc.contains(
          '_panBy(-window.innerWidth * fx, -window.innerHeight * fy);',
        ),
        isTrue,
      );
      // 钳制：PAN_X ∈ [vw*(1-ZOOM), 0]，spread 的 PAN_Y 同理。此前完全没有边界，
      // 拖动/方向键能把页面推出视口且回不来。
      expect(doc.contains('function _clampPan(){'), isTrue);
      expect(
        doc.contains('var minX = window.innerWidth * (1 - ZOOM);'),
        isTrue,
      );
      expect(
        doc.contains('if (canvasMoved) { _clampPan(); _applyCanvas(); }'),
        isTrue,
        reason: '拖动/惯性/方向键三条平移路径必须共用同一条钳制规则',
      );
      // ZOOM<=1 时位置归 _recenterPan 居中，钳制必须让路，否则缩小后页面被顶到左边。
      expect(doc.contains('if (ZOOM <= 1) return;'), isTrue);
    });

    test('Lens regions render transparent character hit targets', () {
      const MokuroImage page = MokuroImage(
        url: 'p.jpg',
        size: MokuroSize(100, 200),
        blocks: <MokuroBlock>[
          MokuroBlock(
            rectangle: MokuroRect.fromLTWH(10, 20, 40, 20),
            isVertical: false,
            fontSize: 10,
            zIndex: 0,
            lines: <String>['日本'],
            regions: <MangaOcrTextRegion>[
              MangaOcrTextRegion(
                rectangle: MokuroRect.fromLTWH(10, 20, 20, 20),
                utf16Start: 0,
                utf16End: 1,
              ),
            ],
          ),
        ],
      );
      final String doc = mangaWindowDocument(
        <MokuroImage>[page],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      expect(doc.contains('class="ocr-char"'), isTrue);
      expect(doc.contains('>日</span>'), isTrue);
      expect(doc.contains('color:transparent;pointer-events:auto'), isTrue);
      expect(
        doc.contains(
          '.ocr-char{position:absolute;display:block;overflow:hidden;',
        ),
        isTrue,
        reason: '字符命中层的公共布局应只在文档 CSS 中声明一次',
      );
    });

    test(
      'online image load replaces bootstrap dimensions with natural size',
      () {
        final String doc = mangaWindowDocument(
          <MokuroImage>[
            const MokuroImage(
              url: 'online.jpg',
              size: MokuroSize(1000, 1400),
              blocks: <MokuroBlock>[],
            ),
          ],
          <String>['online.jpg'],
          mode: MangaReadingMode.spread,
          spreadDirection: 'rtl',
          inlineSelectionJs: '',
        );

        expect(doc.contains('window.__mangaUpdatePageGeometry'), isTrue);
        expect(doc.contains('image.naturalWidth'), isTrue);
        expect(doc.contains('image.naturalHeight'), isTrue);
        expect(
          doc.contains("page.style.aspectRatio = width + ' / ' + height"),
          isTrue,
        );
        expect(doc.contains('_inspectSource(page);'), isTrue);
        expect(doc.contains('var fit = Math.min(sx, sy);'), isTrue);
      },
    );

    test('desktop zoom and right-button drag/menu contract is embedded', () {
      final String doc = mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        zoomPercent: 100,
      );
      // 缩放边界由参数注入（默认 50%..400%），不再是写死的 0.5/2。
      expect(doc.contains('var ZOOM_MIN = 0.5;'), isTrue);
      expect(doc.contains('var ZOOM_MAX = 4.0;'), isTrue);
      expect(doc.contains('rightDrag.startX) > 4'), isTrue);
      expect(doc.contains("callHandler('onMangaContextMenu'"), isTrue);
      expect(doc.contains("callHandler('onMangaZoomChanged'"), isTrue);
      expect(doc.contains('e.ctrlKey || e.metaKey'), isTrue);
      // 滚轮缩放必须是**对齐到 ZOOM_STEP 网格的定量步进**，与右键菜单的 ±10 个
      // 百分点同口径。曾经用过按 delta 幅值的乘法 `Math.exp(steps * 0.2 * ZOOM_SENS)`，
      // 那让「一格缩多少」取决于本机 deltaY 的绝对值（WebView2 高 DPI 上一格不是
      // 100，BUG-1065 实测 67），用户实测一格约 112%、既非设计值也无法预期。
      expect(
        doc.contains(
          'var ZOOM_STEP = Math.max(1, Math.round(10 * ZOOM_SENS));',
        ),
        isTrue,
        reason: '滚轮步长必须是 10 个百分点（乘灵敏度）的定量网格，不能是乘法缩放',
      );
      // 鼠标一格（>=40）的网格步进不能退回按幅值乘法缩放；指数只允许出现在
      // 精密手势分支（BUG-2758），并且以 -dy/100 还原 fork 合成的捏合比例。
      expect(
        'Math.exp('.allMatches(doc).length,
        1,
        reason: '乘法指数缩放只属于精密手势分支，鼠标一格仍走网格',
      );
      final int precise = doc.indexOf(
        'if (Math.abs(dy) < PRECISE_ZOOM_DELTA) {',
      );
      expect(precise, greaterThan(0));
      expect(
        doc
            .substring(precise, precise + 160)
            .contains(
              '_zoomAbout(ZOOM * Math.exp(-dy / 100 * ZOOM_SENS), '
              'e.clientX, e.clientY);',
            ),
        isTrue,
        reason:
            '触控板捏合（-100·ln 比例的碎 delta）必须连续跟手，'
            '攒够 40 才走 10% 要张开约 1.5 倍',
      );
      expect(
        doc.contains('var PRECISE_ZOOM_DELTA = 40;'),
        isTrue,
        reason: '鼠标一格恒 >=40，精密增量恒 <40',
      );
      expect(
        doc.contains('(Math.floor(cur / ZOOM_STEP) + 1) * ZOOM_STEP'),
        isTrue,
        reason: '放大必须对齐到网格，否则捏合留下的非整值会一路歪下去',
      );
      expect(
        doc.contains('(Math.ceil(cur / ZOOM_STEP) - 1) * ZOOM_STEP'),
        isTrue,
        reason: '缩小必须对齐到网格',
      );
      expect(
        doc.contains('var cur = Math.round(ZOOM * 1000) / 10;'),
        isTrue,
        reason: '必须先消掉浮点毛刺，否则 1.2000000000000002 缩小一步会原地不动',
      );
      expect(
        doc.contains('e.deltaMode === 1'),
        isTrue,
        reason: 'deltaMode 必须归一化，否则行/页模式步长完全不同',
      );
    });

    test('缩放范围与灵敏度随参数注入，触屏有捏合缩放', () {
      final String doc = mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        zoomPercent: 100,
        zoomMaxPercent: 300,
        zoomSensitivity: 200,
      );
      expect(doc.contains('var ZOOM_MAX = 3.0;'), isTrue);
      expect(doc.contains('var ZOOM_SENS = 2.0;'), isTrue);
      // 触屏此前完全无法缩放：viewport 是 user-scalable=no（必须，否则浏览器原生
      // 缩放与 #manga-canvas 的 transform 打架），而 JS 侧没有任何多指处理。
      expect(
        doc.contains("e.pointerType === 'touch'"),
        isTrue,
        reason: '必须自己处理触点，浏览器原生缩放被 user-scalable=no 禁掉了',
      );
      expect(doc.contains('_pinchGeom'), isTrue, reason: '必须有双指捏合几何');
      expect(
        doc.contains('Math.pow(g.dist / pinch.dist, ZOOM_SENS)'),
        isTrue,
        reason: '灵敏度设置声明覆盖滚轮与捏合，pinch 比率也必须应用 ZOOM_SENS',
      );
      expect(
        doc.contains("addEventListener('pointermove'"),
        isTrue,
        reason: '捏合需要 pointermove 才能跟手',
      );
    });

    test('点击边缘翻页可关，且方向随 RTL 镜像', () {
      String docFor({required bool tapZonePaging, required String direction}) =>
          mangaWindowDocument(
            <MokuroImage>[_pageWithTwoBlocks()],
            <String>['p.jpg'],
            mode: MangaReadingMode.spread,
            spreadDirection: direction,
            inlineSelectionJs: '',
            tapZonePaging: tapZonePaging,
          );
      final String on = docFor(tapZonePaging: true, direction: 'rtl');
      expect(on.contains('var TAP_ZONE_PAGING = true;'), isTrue);
      expect(on.contains('var IS_RTL = true;'), isTrue);
      // RTL 下左边缘前进（LTR 相反）。镜像已从 JS 的 `IS_RTL ? ...` 三元挪到
      // Dart 的 mangaTapZones()，注入的热区表里 forward 就是最终值——JS 不得再
      // 镜像一次（会抵消）。表本身的几何见 manga_tap_zones_test.dart。
      expect(
        on.contains('[0,0,0.25,1,true]'),
        isTrue,
        reason: 'RTL 左竖条必须已经是前进',
      );
      final String ltrOn = docFor(tapZonePaging: true, direction: 'ltr');
      expect(
        ltrOn.contains('[0,0,0.25,1,false]'),
        isTrue,
        reason: 'LTR 左竖条必须是后退',
      );
      expect(
        on.contains("IS_RTL ? 'next' : 'prev'"),
        isFalse,
        reason: 'JS 侧不得二次镜像',
      );
      final String off = docFor(tapZonePaging: false, direction: 'ltr');
      expect(off.contains('var TAP_ZONE_PAGING = false;'), isTrue);
      expect(off.contains('var IS_RTL = false;'), isTrue);
    });

    test('翻页动画偏好决定 #manga-root 过渡声明', () {
      String docFor(MangaPageAnimation animation) => mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageAnimation: animation,
      );
      // 只看 #manga-root 那张过渡样式表：浮层按钮等别的规则也有自己的 transition。
      String rootCss(String doc) => RegExp(
        r'<style id="manga-anim-css">(.*?)</style>',
      ).firstMatch(doc)!.group(1)!;
      // 默认速度 normal（FushiMotion token），缓动统一 cubic-bezier(.2,.7,.2,1)。
      final int normalMs = PageTurnAnimationSpeed.normal.durationMs;
      expect(
        rootCss(docFor(MangaPageAnimation.slide)).contains(
          'transition:transform ${normalMs}ms cubic-bezier(.2,.7,.2,1);',
        ),
        isTrue,
      );
      // none = 完全不声明过渡（要极限响应的用户）。
      final String none = docFor(MangaPageAnimation.none);
      expect(rootCss(none).contains('transition:transform '), isFalse);
      expect(rootCss(none).contains('transition:opacity '), isFalse);
      // fade 只过渡 opacity（淡出 / 淡入各半程），位移在淡出后瞬时完成。
      final String fade = docFor(MangaPageAnimation.fade);
      expect(
        rootCss(
          fade,
        ).contains('transition:opacity ${(normalMs / 2).round()}ms '),
        isTrue,
      );
      expect(rootCss(fade).contains('transition:transform '), isFalse);
      // 被拖动跟手过的翻页按平移收尾（BUG-3624），淡入淡出只给点按 / 按键翻页。
      expect(
        fade.contains(
          "if (PAGE_ANIM === 'fade' && !handoff) { _fadeTurn(ms); return; }",
        ),
        isTrue,
      );
      // cover：strip 本身瞬时定位（root 不声明过渡），动的是克隆覆盖层。
      final String cover = docFor(MangaPageAnimation.cover);
      expect(cover.contains("var PAGE_ANIM = 'cover';"), isTrue);
      expect(rootCss(cover).contains('transition:transform '), isFalse);
      expect(rootCss(cover).contains('transition:opacity '), isFalse);
      expect(cover.contains('.manga-cover-layer{position:absolute;'), isTrue);
      expect(cover.contains('function _coverBegin(from, to){'), isTrue);
    });

    test('翻页动画速度三档注入 PAGE_ANIM_MS 与过渡时长', () {
      String docFor(PageTurnAnimationSpeed speed) => mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageAnimationSpeed: speed,
      );
      for (final PageTurnAnimationSpeed speed
          in PageTurnAnimationSpeed.values) {
        final String doc = docFor(speed);
        expect(
          doc.contains('var PAGE_ANIM_MS = ${speed.durationMs};'),
          isTrue,
          reason: '$speed',
        );
        expect(
          doc.contains(
            'transition:transform ${speed.durationMs}ms '
            'cubic-bezier(.2,.7,.2,1);',
          ),
          isTrue,
          reason: '$speed',
        );
      }
      // 不再写死 180 / 160ms。
      expect(docFor(PageTurnAnimationSpeed.normal).contains('180ms'), isFalse);
    });

    test('拖动跟手开关、阈值与长距离跳页上限注入 JS', () {
      String docFor({bool followDrag = true}) => mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        followDrag: followDrag,
      );
      final String on = docFor();
      expect(on.contains('var FOLLOW_DRAG = true;'), isTrue);
      expect(
        docFor(followDrag: false).contains('var FOLLOW_DRAG = false;'),
        isTrue,
      );
      // 灵敏度默认 1.0 = 原先写死的 0.25 屏宽 / 24px+0.6px/ms / 72px / 36px+900px/s。
      expect(
        on.contains(
          'window.__mangaSetSwipeThresholds({followCommit:0.25,followFling:0.6,'
          'followFlingMinPx:24,dist:72,fastDist:36,fastVel:900});',
        ),
        isTrue,
      );
      expect(on.contains('var MAX_ANIM_DIST = 1;'), isTrue);
      // 跟手只看开关、与翻页效果无关（BUG-3624，对齐 Mihon）；阈值分支按是否
      // 真跟了手选择。行为由 manga_swipe_follow_js_test 逐效果跑真实 JS 钉住。
      expect(on.contains('return FOLLOW_DRAG && !IS_WEBTOON;'), isTrue);
      expect(
        on.contains('commit = aux > FOLLOW_COMMIT * (window.innerWidth || 1)'),
        isTrue,
      );
      // 运行中换设置的入口（设置面板 / 系统减弱动态效果）与独立的过渡样式表。
      expect(on.contains('window.__mangaSetPageAnimation = function'), isTrue);
      expect(on.contains('<style id="manga-anim-css">#manga-root{'), isTrue);
    });

    test('墨水屏强制无动画；animateTransitions 不再参与判定', () {
      String docFor(MangaReaderPreferences prefs) => mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageAnimation: MangaPageAnimation.cover,
        readerPreferences: prefs,
      );
      expect(
        docFor(
          const MangaReaderPreferences(einkMode: true),
        ).contains("var PAGE_ANIM = 'none';"),
        isTrue,
      );
      expect(
        docFor(
          const MangaReaderPreferences(animateTransitions: false),
        ).contains("var PAGE_ANIM = 'cover';"),
        isTrue,
        reason: '翻页动画只认 manga_page_animation，旧开关只是它的投影',
      );
    });

    test('纵向分页相邻翻页平滑滚动，条漫不动', () {
      String docFor(MangaReadingMode mode) => mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: mode,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
      );
      final String paged = docFor(MangaReadingMode.pagedVertical);
      expect(paged.contains('var IS_VERTICAL_PAGED = true;'), isTrue);
      expect(paged.contains('Math.abs(target - from) === 1'), isTrue);
      expect(paged.contains('_animateScrollTo(top, ms);'), isTrue);
      expect(
        docFor(
          MangaReadingMode.webtoon,
        ).contains('var IS_VERTICAL_PAGED = false;'),
        isTrue,
      );
      // 条漫 / 纵向分页没有 strip，不出过渡样式表。
      expect(paged.contains('id="manga-anim-css"'), isFalse);
    });

    test('window document exposes its navigation generation', () {
      final String doc = mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks()],
        <String>['p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        currentSpread: 7,
        documentGeneration: 42,
      );
      expect(doc.contains('window.__mangaDocumentGeneration=42;'), isTrue);
      expect(doc.contains('var CURRENT = 7;'), isTrue);
    });

    test('稳定图片 strip 只物化指定页面的密集 OCR 命中层', () {
      final String doc = mangaWindowDocument(
        <MokuroImage>[_pageWithTwoBlocks(), _pageWithTwoBlocks()],
        <String>['p0.jpg', 'p1.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'ltr',
        inlineSelectionJs: '',
        pageSpreadIndices: const <int>[0, 1],
        pagesPerSpread: const <int>[1, 1],
        pageNumbers: const <int>[0, 1],
        ocrPageIndices: const <int>{1},
      );
      expect(
        'class="manga-page"'.allMatches(doc).length,
        2,
        reason: '图片页全部常驻，翻页不应重建 WebView 文档',
      );
      expect(
        'class="ocr-char"'.allMatches(doc).length,
        9,
        reason: '只有当前页面物化字符节点，避免密集杂志把 loadData 撑爆',
      );
      expect(
        doc.contains(
          'data-page="0" data-pw="1000" data-ph="2000" '
          'data-ocr-loaded="0"',
        ),
        isTrue,
      );
      expect(
        doc.contains(
          'data-page="1" data-pw="1000" data-ph="2000" '
          'data-ocr-loaded="1"',
        ),
        isTrue,
      );
    });

    // BUG-1701：手机端「放大缩小跟上下滑动混了」的根因有两条，这一组把两个不变式
    // 钉死。① 手势所有权：touch-action 默认 auto 时浏览器在第一个 touchstart 就锁定
    // 原生 pan，pointermove 的 preventDefault 按 Pointer Events 规范并不阻止滚动，
    // 于是捏合与竖向滚动同时发生、滚动接管后还会取消指针序列把捏合状态清掉。
    // ② 纵向所有权：webtoon 是竖滚文档，纵向位置只能由 window.scrollY 表达；此前
    // PAN_Y 也参与，一次缩放同时产生 transform 位移和滚动位移。
    group('BUG-1701 触屏缩放与竖向滚动的所有权', () {
      String docFor(MangaReadingMode mode, {int zoomPercent = 100}) =>
          mangaWindowDocument(
            <MokuroImage>[_pageWithTwoBlocks()],
            <String>['p.jpg'],
            mode: mode,
            spreadDirection: 'ltr',
            inlineSelectionJs: '',
            zoomPercent: zoomPercent,
          );

      // 真触摸下「谁在滚、捏合抢不抢得过」由 manga_webtoon_native_scroll_test 验（BUG-6960）。
      test('分页 touch-action 恒 none；条漫滚动归浏览器、放大后归 JS', () {
        for (final MangaReadingMode mode in MangaReadingMode.values) {
          final String doc = docFor(mode);
          expect(
            doc.contains('height:100%;touch-action:none;'),
            !mode.isContinuous,
            reason: '$mode：分页手势必须在第一个 touchstart 前就归 JS 独占',
          );
          expect(
            doc.contains(
              'overflow-x:hidden;touch-action:pan-x pan-y;}'
              'html[data-js-pan]{touch-action:none;}',
            ),
            mode.isContinuous,
            reason: '$mode：条漫未放大时单指滚动归浏览器合成线程，放大后切回 JS',
          );
          expect(
            doc.contains('document.body.style.touchAction'),
            isFalse,
            reason:
                '$mode：运行期切换 touch-action 对已开始的手势无效，'
                '这个特例必须保持消除',
          );
        }
      });

      test('webtoon 纵向位置只由 scrollY 拥有，PAN_Y 恒 0', () {
        final String doc = docFor(MangaReadingMode.webtoon);
        expect(
          doc.contains(
            'PAN_Y = IS_WEBTOON ? 0 : window.innerHeight * (1 - ZOOM) / 2;',
          ),
          isTrue,
          reason: 'webtoon 竖滚文档不得再用 spread 的 PAN_Y 居中公式',
        );
        expect(
          doc.contains('PAN_Y = IS_WEBTOON ? 0 : ay - localY * ZOOM;'),
          isTrue,
          reason: '缩放锚点补偿在 webtoon 必须写 scrollY 而非 PAN_Y',
        );
        // 位置断言前先确认锚点唯一，避免同形 token 抢走 indexOf 的窗口。
        expect(
          'var IS_WEBTOON = '.allMatches(doc).length,
          1,
          reason: 'IS_WEBTOON 只允许一处声明',
        );
        expect(
          doc.indexOf('var IS_WEBTOON = ') <
              doc.indexOf('function _recenterPan()'),
          isTrue,
          reason:
              '_recenterPan/_applyCanvas 在文档解析期就跑，'
              'IS_WEBTOON 必须先就绪，否则首帧按 spread 公式算 PAN_Y',
        );
      });

      test('webtoon 缩放态下滚动坐标两端都换算 ZOOM', () {
        final String doc = docFor(MangaReadingMode.webtoon);
        expect(
          doc.contains(
            'var top = (page.offsetTop + (fraction || 0) * '
            'page.offsetHeight) * ZOOM;',
          ),
          isTrue,
          reason: 'offsetTop 是布局坐标，scrollTo 收视觉坐标，缺 *ZOOM 会定位错页',
        );
        expect(
          doc.contains('var y = window.scrollY / ZOOM;'),
          isTrue,
          reason:
              'onMangaScroll 的 fraction 与 offsetTop 同口径，'
              'scrollY 必须换回布局坐标',
        );
        expect(
          doc.contains(
            'var localY = (IS_WEBTOON ? window.scrollY + ay : ay - PAN_Y) '
            '/ ZOOM;',
          ),
          isTrue,
          reason: 'webtoon 的锚点屏幕坐标是 layout*ZOOM - scrollY',
        );
        expect(
          doc.contains('_zoomAnchorScrollTo(Math.max(0, localY * ZOOM - ay));'),
          isTrue,
          reason: '捏合后必须把锚点补偿写回 scrollY，否则画面跟着缩放跳走',
        );
      });

      test('webtoon 放大后竖滚由 JS 自己实现，带惯性', () {
        final String doc = docFor(MangaReadingMode.webtoon);
        expect(
          doc.contains('_scrollByExact(-dy);'),
          isTrue,
          reason: '放大态 touch-action:none，单指拖动必须自己驱动竖滚',
        );
        expect(
          doc.contains('flickVy *= Math.pow(0.05, dt / 1000);'),
          isTrue,
          reason: '自实现滚动必须补上惯性，且滑行距离接近原生（时间常数约 330ms）',
        );
        expect(
          doc.contains(
            'if (drag && drag.touch && !_nativeTouchScroll()) '
            '_startFlick(_releaseVelocity(drag, e.timeStamp));',
          ),
          isTrue,
          reason: '惯性只给触屏：鼠标松手不该继续滑；速度取最近一段窗口而非单次事件',
        );
      });

      test('放大态的拖动先平移，只有贴边没吃掉的余量才判翻页（BUG-2875）', () {
        final String doc = docFor(MangaReadingMode.spread, zoomPercent: 150);
        expect(
          doc.contains('var ux = dx - (PAN_X - spx), aux = Math.abs(ux);'),
          isTrue,
          reason:
              'ZOOM>1 时拖动已被 _panBy 消费为平移，只有余量才能判 swipe；'
              '行为见 manga_zoomed_swipe_edge_js_test',
        );
        expect(
          doc.contains('ZOOM <= 1 &&'),
          isFalse,
          reason: '硬性 ZOOM<=1 门让 101%~105% 的捏合残留永远划不动',
        );
        expect(
          doc.contains('function _panBy(dx, dy)'),
          isTrue,
          reason: '放大后必须能平移查看页面各处',
        );
      });
    });
  });

  // BUG-4927：Windows WebView2 不认 InAppWebViewSettings 的滚动条开关（只在 Android
  // 生效），经典滚动条占位让 100vw/100vh 布局互相撑出四边滚动条。文档必须自己
  // 隐藏视口滚动条，并按位置所有权限定原生滚动轴。
  group('BUG-4927 文档自管视口滚动条', () {
    String docFor(MangaReadingMode mode) => mangaWindowDocument(
      <MokuroImage>[_pageWithTwoBlocks()],
      <String>['p.jpg'],
      mode: mode,
      spreadDirection: 'ltr',
      inlineSelectionJs: '',
    );

    String htmlRule(String doc) {
      final RegExpMatch? m = RegExp(
        r'(?<![,\w-])html\{([^}]*)\}',
      ).firstMatch(doc);
      expect(m, isNotNull, reason: '文档必须有独立的 html{...} 规则');
      return m!.group(1)!;
    }

    test('所有模式都隐藏视口滚动条且不占位', () {
      for (final MangaReadingMode mode in MangaReadingMode.values) {
        final String doc = docFor(mode);
        expect(
          htmlRule(doc),
          contains('scrollbar-width:none;'),
          reason: '$mode',
        );
        expect(
          doc.contains('::-webkit-scrollbar{display:none;width:0;height:0;}'),
          isTrue,
          reason: '$mode',
        );
      }
    });

    test('溢出只写在 html 上，body 不得自成滚动容器', () {
      for (final MangaReadingMode mode in MangaReadingMode.values) {
        final RegExpMatch m = RegExp(
          r'html,body\{([^}]*)\}',
        ).firstMatch(docFor(mode))!;
        expect(m.group(1)!, isNot(contains('overflow')), reason: '$mode');
      }
    });

    test('spread 两轴都由 JS 拥有：html overflow:hidden', () {
      for (final MangaReadingMode mode in MangaReadingMode.values) {
        if (mode.isContinuous) continue;
        expect(
          htmlRule(docFor(mode)),
          contains('overflow:hidden;'),
          reason: '$mode',
        );
      }
    });

    test('长条 / 纵向分页保留原生竖滚，只关横向', () {
      for (final MangaReadingMode mode in MangaReadingMode.values) {
        if (!mode.isContinuous) continue;
        final String rule = htmlRule(docFor(mode));
        expect(rule, contains('overflow-x:hidden;'), reason: '$mode');
        expect(rule, isNot(contains('overflow:hidden')), reason: '$mode');
        expect(rule, isNot(contains('overflow-y')), reason: '$mode');
      }
    });
  });
}
