import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_spread_position.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_spread_model.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart'
    show mangaTextBoxSignature, mangaTextBoxesOf;
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi/src/media/manga/reader/manga_resource_url.dart';

void main() {
  test(
    'resetting book mode returns to legacy or global/automatic defaults',
    () {
      const MokuroPayload tallPages = MokuroPayload(
        images: <MokuroImage>[
          MokuroImage(
            url: 'p.jpg',
            size: MokuroSize(800, 4000),
            blocks: <MokuroBlock>[],
          ),
        ],
      );
      expect(
        mangaResolveReaderMode(
          preferences: const MangaReaderPreferences(
            mode: MangaReadingMode.pagedVertical,
          ),
          payload: tallPages,
          hasModeOverride: true,
          legacyMode: 'spread',
        ),
        MangaReadingMode.pagedVertical,
      );
      expect(
        mangaResolveReaderMode(
          preferences: const MangaReaderPreferences(
            mode: MangaReadingMode.webtoonGaps,
          ),
          payload: tallPages,
          hasModeOverride: false,
          legacyMode: 'spread',
        ),
        MangaReadingMode.spread,
      );
      expect(
        mangaResolveReaderMode(
          preferences: const MangaReaderPreferences(
            mode: MangaReadingMode.webtoonGaps,
          ),
          payload: tallPages,
          hasModeOverride: false,
        ),
        MangaReadingMode.webtoonGaps,
      );
      expect(
        mangaResolveReaderMode(
          preferences: const MangaReaderPreferences(autoMode: true),
          payload: tallPages,
          hasModeOverride: false,
        ),
        MangaReadingMode.webtoon,
      );
    },
  );
  group('mangaWindowRange', () {
    test('窗口在起点被 clamp', () {
      expect(mangaWindowRange(spreadCount: 10, current: 0, radius: 1), <int>[
        0,
        1,
      ]);
    });

    test('窗口居中', () {
      expect(mangaWindowRange(spreadCount: 10, current: 5, radius: 1), <int>[
        4,
        5,
        6,
      ]);
    });

    test('窗口在终点被 clamp', () {
      expect(mangaWindowRange(spreadCount: 10, current: 9, radius: 1), <int>[
        8,
        9,
      ]);
    });

    test('单 spread 书绝不越界', () {
      expect(mangaWindowRange(spreadCount: 1, current: 0, radius: 2), <int>[0]);
    });

    test('零页书回空', () {
      expect(mangaWindowRange(spreadCount: 0, current: 0, radius: 1), isEmpty);
    });
  });

  // 拍板台 CL9cgrzfJ1：OCR 字符节点只挂在 OCR 窗口里的页。整卷任务逐页出结果时窗口外的页
  // 也往文档里挂节点，文档就随识别过的页数涨、翻页越来越慢。
  group('mangaOcrWindowPages', () {
    final List<MangaSpreadEntry> spreads = buildMangaSpreads(
      8,
      layout: MangaPageLayout.double,
      spreadOffset: 0,
    );

    test('分页：只有物化了 OCR 层的跨页里的页', () {
      expect(
        mangaOcrWindowPages(
          spreads: spreads,
          loadedSpreads: <int>{1},
          viewportPages: null,
        ),
        <int>{2, 3},
      );
    });

    test('长条：窗口跨页并上视口里的页', () {
      expect(
        mangaOcrWindowPages(
          spreads: spreads,
          loadedSpreads: <int>{0, 1},
          viewportPages: <int>[3, 4, 5],
        ),
        <int>{0, 1, 2, 3, 4, 5},
      );
    });

    test('越界的跨页号不算', () {
      expect(
        mangaOcrWindowPages(
          spreads: spreads,
          loadedSpreads: <int>{-1, 99},
          viewportPages: null,
        ),
        isEmpty,
      );
    });
  });

  group('OCR 结果脚本', () {
    const MokuroImage recognised = MokuroImage(
      url: 'p.jpg',
      size: MokuroSize(1000, 1414),
      blocks: <MokuroBlock>[
        MokuroBlock(
          rectangle: MokuroRect.fromLTRB(250, 561, 288, 687),
          isVertical: true,
          fontSize: 37,
          zIndex: 0,
          lines: <String>['大丈夫'],
        ),
      ],
    );
    const MokuroImage blank = MokuroImage(
      url: 'q.jpg',
      size: MokuroSize(1000, 1414),
      blocks: <MokuroBlock>[],
    );
    final String signature = mangaTextBoxSignature(
      mangaTextBoxesOf(recognised),
    );

    test('窗口里的页：整层替换，带文字框签名', () {
      final String script = mangaPageOcrResultScript(
        7,
        recognised,
        inOcrWindow: true,
      );
      expect(script, contains('window.__mangaReplaceOcr(7, '));
      expect(script, contains('ocr-box'));
      expect(script, contains('"$signature"'));
    });

    test('窗口外的页：不带任何 OCR 节点，只更新签名', () {
      final String script = mangaPageOcrResultScript(
        7,
        recognised,
        inOcrWindow: false,
      );
      expect(
        script,
        contains('window.__mangaSetPageTextBoxes(7, "$signature")'),
      );
      expect(script, isNot(contains('__mangaReplaceOcr')));
      expect(script, isNot(contains('ocr-box')));
      expect(script.length, lessThan(160), reason: '窗口外的页不把文字层送过桥');
    });

    test('挪窗口：只带窗口里的页，页号升序，越界页丢弃', () {
      final String script = mangaOcrWindowScript(
        <int>{2, 0, 9},
        <MokuroImage>[recognised, recognised, blank],
      );
      expect(script, startsWith('window.__mangaSetOcrWindow && '));
      expect(script, contains('window.__mangaSetOcrWindow([0,2], '));
      expect(
        'data-manga-block'.allMatches(script).length,
        'data-manga-block'.allMatches(mangaOcrBoxesHtml(recognised)).length,
        reason: '只有页 0 有文字层；页 1 不在窗口里，不进脚本',
      );
      expect(script, contains('{"0":"$signature","2":"0"}'));
    });

    test('挪窗口：早已挂着的页只留页号，不重发文字层', () {
      final String script = mangaOcrWindowScript(
        <int>{0, 1},
        <MokuroImage>[recognised, recognised],
        alreadyMounted: <int>{0},
      );
      expect(script, contains('window.__mangaSetOcrWindow([0,1], {"1":'));
      expect(script, contains('{"1":"$signature"}'));
      expect(script, isNot(contains('"0":')));
    });

    test('窗口外已识别页的文字框签名照写进文档（与挂没挂节点无关）', () {
      final String document = mangaWindowDocument(
        <MokuroImage>[blank, recognised],
        <String>['q.jpg', 'p.jpg'],
        mode: MangaReadingMode.spread,
        spreadDirection: 'rtl',
        inlineSelectionJs: '',
        pageSpreadIndices: <int>[0, 1],
        pagesPerSpread: <int>[1, 1],
        pageNumbers: <int>[0, 1],
        ocrPageIndices: <int>{0},
        fitImagesToDisplay: true,
      );
      final RegExpMatch? page1 = RegExp(
        r'data-page="1"[^>]*data-ocr-loaded="(\d)"[^>]*data-tb="([^"]*)"',
      ).firstMatch(document);
      expect(page1, isNotNull);
      expect(page1!.group(1), '0', reason: '窗口外：不挂 OCR 节点');
      expect(page1.group(2), signature, reason: '签名是整页真实文字框的');
      expect(document, isNot(contains('class="ocr-box')));
    });
  });

  group('spread index <-> page', () {
    test('double 布局无偏移：0/1、2/3 配对', () {
      final List<MangaSpreadEntry> spreads = buildMangaSpreads(
        4,
        layout: MangaPageLayout.double,
        spreadOffset: 0,
      );
      expect(mangaFirstPageOfSpread(spreads, 0), 0);
      expect(mangaFirstPageOfSpread(spreads, 1), 2);
      expect(mangaSpreadIndexForPage(spreads, 3), 1);
    });

    test('single 布局：spread 序号 == 页码', () {
      final List<MangaSpreadEntry> spreads = buildMangaSpreads(
        3,
        layout: MangaPageLayout.single,
        spreadOffset: 0,
      );
      for (int i = 0; i < 3; i++) {
        expect(mangaFirstPageOfSpread(spreads, i), i);
        expect(mangaSpreadIndexForPage(spreads, i), i);
      }
    });
  });

  group('mangaProgressForSpread', () {
    final List<MangaSpreadEntry> spreads = buildMangaSpreads(
      6,
      layout: MangaPageLayout.double,
      spreadOffset: 0,
    );

    test('spread 模式落 spread 首页页码，fraction 钉 0', () {
      final (int page, double fraction) = mangaProgressForSpread(
        spreads,
        2,
        webtoonFraction: 0.5,
        isWebtoon: false,
      );
      expect(page, 4); // spread 2 -> pages 4/5
      expect(fraction, 0.0);
    });

    test('webtoon 模式落 top 页 + 页内 fraction', () {
      final (int page, double fraction) = mangaProgressForSpread(
        spreads,
        2,
        webtoonFraction: 0.5,
        isWebtoon: true,
      );
      expect(page, 4);
      expect(fraction, 0.5);
    });
  });

  group('spreadReachesLastPage', () {
    test('双页展开最后一屏落首页 n-2 也判读完', () {
      final List<MangaSpreadEntry> spreads = buildMangaSpreads(
        6,
        layout: MangaPageLayout.double,
        spreadOffset: 0,
      );
      // 最后一屏 [4, 5]，mangaProgressForSpread 落 4。
      final (int page, double _) = mangaProgressForSpread(
        spreads,
        spreads.length - 1,
        webtoonFraction: 0,
        isWebtoon: false,
      );
      expect(page, 4);
      expect(mangaSpreadReachesLastPage(spreads, page, 6), isTrue);
      expect(mangaSpreadReachesLastPage(spreads, 2, 6), isFalse);
    });

    test('单页 / 空 spreads 按页码判', () {
      final List<MangaSpreadEntry> single = buildMangaSpreads(
        6,
        layout: MangaPageLayout.single,
        spreadOffset: 0,
      );
      expect(mangaSpreadReachesLastPage(single, 4, 6), isFalse);
      expect(mangaSpreadReachesLastPage(single, 5, 6), isTrue);
      expect(
        mangaSpreadReachesLastPage(const <MangaSpreadEntry>[], 5, 6),
        isTrue,
      );
      expect(
        mangaSpreadReachesLastPage(const <MangaSpreadEntry>[], 4, 6),
        isFalse,
      );
      expect(mangaSpreadReachesLastPage(single, 0, 0), isFalse);
    });
  });

  group('restoreSpreadFromProgress', () {
    final List<MangaSpreadEntry> spreads = buildMangaSpreads(
      6,
      layout: MangaPageLayout.double,
      spreadOffset: 0,
    );

    test('持久化页码映射回所属 spread', () {
      expect(mangaRestoreSpreadFromProgress(spreads, 4), 2);
      expect(mangaRestoreSpreadFromProgress(spreads, 5), 2);
      expect(mangaRestoreSpreadFromProgress(spreads, 0), 0);
    });

    test('越界存档 clamp 到末 spread', () {
      expect(mangaRestoreSpreadFromProgress(spreads, 999), spreads.length - 1);
    });

    test('空书回 0', () {
      expect(mangaRestoreSpreadFromProgress(const <MangaSpreadEntry>[], 3), 0);
    });
  });

  group('阅读模式覆盖', () {
    test('mangaToggleReadingMode 双向翻转', () {
      expect(
        mangaToggleReadingMode(MangaReadingMode.spread),
        MangaReadingMode.webtoon,
      );
      expect(
        mangaToggleReadingMode(MangaReadingMode.webtoon),
        MangaReadingMode.spread,
      );
    });

    test('模式 <-> DB 字符串双向映射', () {
      expect(MangaReadingMode.spread.storageKey, 'spread');
      expect(MangaReadingMode.webtoon.storageKey, 'webtoon');
      expect(
        MangaReadingModeSemantics.fromStorageKey('webtoon'),
        MangaReadingMode.webtoon,
      );
      expect(
        MangaReadingModeSemantics.fromStorageKey('spread'),
        MangaReadingMode.spread,
      );
      expect(
        MangaReadingModeSemantics.fromStorageKey('???'),
        MangaReadingMode.spread,
      );
    });

    test('mangaReadingModeOverrideFromDb：null/空 = 自动判定（回 null）', () {
      expect(mangaReadingModeOverrideFromDb(null), isNull);
      expect(mangaReadingModeOverrideFromDb(''), isNull);
      expect(mangaReadingModeOverrideFromDb('spread'), MangaReadingMode.spread);
      expect(
        mangaReadingModeOverrideFromDb('webtoon'),
        MangaReadingMode.webtoon,
      );
    });
  });

  group('webtoon fraction <-> charOffset（千分比 0..1000）', () {
    test('往返换算', () {
      expect(mangaWebtoonFractionToCharOffset(0), 0);
      expect(mangaWebtoonFractionToCharOffset(0.5), 500);
      expect(mangaWebtoonFractionToCharOffset(1.0), 1000);
      expect(mangaCharOffsetToWebtoonFraction(500), 0.5);
      expect(mangaCharOffsetToWebtoonFraction(1000), 1.0);
    });

    test('脏值容错（越界/负值/null clamp）', () {
      expect(mangaWebtoonFractionToCharOffset(-0.5), 0);
      expect(mangaWebtoonFractionToCharOffset(1.5), 1000);
      expect(mangaCharOffsetToWebtoonFraction(null), 0);
      expect(mangaCharOffsetToWebtoonFraction(-1), 0);
      expect(mangaCharOffsetToWebtoonFraction(99999), 1.0);
    });

    test('恢复语义：round-trip 后落回同一 fraction（千分之一精度）', () {
      for (final double f in <double>[0.0, 0.123, 0.5, 0.999, 1.0]) {
        final int stored = mangaWebtoonFractionToCharOffset(f);
        final double restored = mangaCharOffsetToWebtoonFraction(stored);
        expect(
          (restored - f).abs() <= 0.0005,
          isTrue,
          reason: 'fraction $f 存取往返漂移超过千分之一（stored=$stored）',
        );
      }
    });
  });

  group('mangaImageUrl', () {
    test('逐段 percent-encode，保留 / 结构（与拦截器 decodeComponent 对称）', () {
      expect(mangaImageUrl('p001.jpg'), 'https://manga.local/img/p001.jpg');
      expect(
        mangaImageUrl('vol 1/p 01.jpg'),
        'https://manga.local/img/vol%201/p%2001.jpg',
      );
      expect(
        mangaImageUrl('images/p001.jpg'),
        'https://manga.local/img/p001.jpg',
      );
      expect(
        mangaImageUrl(r'.\images\p001.jpg'),
        'https://manga.local/img/p001.jpg',
      );
      // 子目录结构保留（不被整体 encode 成 %2F）。
      expect(mangaImageUrl('a/b/c.png').contains('%2F'), isFalse);
      expect(
        mangaImageUrl('vol 1/p 01.jpg', useCustomScheme: true),
        'fushi-manga://manga.local/img/vol%201/p%2001.jpg',
      );
    });

    test('页会话代次进查询串：换章后同名页 URL 不同，拦截器解析不受影响', () {
      final String chapter1 = mangaImageUrl(
        'images/page-000001.png',
        version: 1,
      );
      final String chapter2 = mangaImageUrl(
        'images/page-000001.png',
        version: 2,
      );
      expect(chapter1, 'https://manga.local/img/page-000001.png?v=1');
      expect(chapter2, isNot(chapter1));
      expect(Uri.parse(chapter2).path, '/img/page-000001.png');
      expect(
        decodeMangaImagePath(
          Uri.parse(chapter2).path.substring('/img/'.length),
        ),
        'page-000001.png',
      );
    });

    test('卷作用域进查询串：两卷同名页、同代次的 URL 也不同', () {
      final String volume1Scope = mangaPageScope(
        '/data/fushi_books/志乃と恋/images',
      );
      final String volume2Scope = mangaPageScope(
        '/data/fushi_books/志乃と恋 2/images',
      );
      expect(volume1Scope, isNot(volume2Scope));
      expect(
        mangaPageScope('/data/fushi_books/志乃と恋/images'),
        volume1Scope,
        reason: '同一卷恒得同一作用域，保住同卷内缓存复用',
      );
      final String volume1 = mangaImageUrl(
        'images/page_000000.jpg',
        version: 1,
        scope: volume1Scope,
      );
      final String volume2 = mangaImageUrl(
        'images/page_000000.jpg',
        version: 1,
        scope: volume2Scope,
      );
      expect(volume1, isNot(volume2));
      expect(
        volume1,
        'https://manga.local/img/page_000000.jpg?s=$volume1Scope&v=1',
      );
      expect(Uri.parse(volume1).path, '/img/page_000000.jpg');
    });
  });
}
