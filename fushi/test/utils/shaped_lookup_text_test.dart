import 'dart:ui' show BoxHeightStyle, BoxWidthStyle;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/latin_word_lookup.dart';
import 'package:fushi/src/media/video/subtitle_transcript_text.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/shaped_lookup_text_test_helpers.dart';

AudioCue _cue(String text, {int startMs = 0, int endMs = 5000}) => AudioCue()
  ..bookKey = 'video/persian'
  ..chapterHref = 'video://default'
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = text
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = 0;

/// 数一次命中反查问了多少次选区盒。
class _CountingRichText extends RichText {
  _CountingRichText({required super.text, required super.textDirection});

  @override
  _CountingParagraph createRenderObject(BuildContext context) =>
      _CountingParagraph(text, textDirection: textDirection!);
}

class _CountingParagraph extends RenderParagraph {
  _CountingParagraph(super.text, {required super.textDirection});

  int queries = 0;

  @override
  List<TextBox> getBoxesForSelection(
    TextSelection selection, {
    BoxHeightStyle boxHeightStyle = BoxHeightStyle.tight,
    BoxWidthStyle boxWidthStyle = BoxWidthStyle.tight,
  }) {
    queries++;
    return super.getBoxesForSelection(
      selection,
      boxHeightStyle: boxHeightStyle,
      boxWidthStyle: boxWidthStyle,
    );
  }
}

void main() {
  // 反馈 m7ADreEfaA（GitHub #5522）截图里的真实波斯语台词。
  const String persianLine = 'و تو رو مسئول همه کارا قرار داد';

  group('BUG-6504 视频字幕：波斯语 / 阿拉伯语整段塑形与 RTL 双向排布', () {
    for (final TextDirection ui in TextDirection.values) {
      testWidgets('波斯语整句在 ${ui.name} 界面下作为单一 RTL TextSpan 塑形，字序从右往左且可点词查词', (
        WidgetTester tester,
      ) async {
        final VideoPlayerController c = VideoPlayerController();
        addTearDown(c.dispose);
        c.setCues(<AudioCue>[_cue(persianLine)]);
        c.debugUpdateCueForPosition(500);

        String? tappedSentence;
        int? tappedGrapheme;
        Rect? tappedRect;

        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: ui,
              child: Scaffold(
                body: VideoSubtitleOverlay(
                  controller: c,
                  onCharTap: (String s, int i, Rect r, AudioCue _) {
                    tappedSentence = s;
                    tappedGrapheme = i;
                    tappedRect = r;
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // 关键不变式：整句落在**同一个** RenderParagraph / 单一 TextSpan 内，
        // 不再逐字拆成独立 Text(char)——HarfBuzz 得以在词内做连写塑形与 `لا` 连字。
        final List<RenderParagraph> paragraphs = findRenderParagraphs(
          tester,
          within: find.byType(VideoSubtitleOverlay),
        );
        expect(paragraphs, hasLength(1));
        final RenderParagraph rp = paragraphs.single;
        expect(rp.textDirection, TextDirection.rtl);
        expect(rp.text.toPlainText(includeSemanticsLabels: false), persianLine);
        final TextSpan root = rp.text as TextSpan;
        expect(
          root.children,
          anyOf(isNull, isEmpty),
          reason: '整句同样式波斯语必须是单个连续 TextSpan，不得在字母间拆 span 打断连写',
        );

        // 字序与词序均从右往左：句首「و」在最右，词「مسئول」内 م > س > ئ > و > ل，
        // 句尾「داد」在最左。
        final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(
          persianLine,
        );
        double centerX(int graphemeIndex) => paragraphRangeGlobalRect(
          rp,
          ranges[graphemeIndex].start,
          ranges[graphemeIndex].end,
        ).center.dx;

        const int idxFirstVav = 0; // و
        final int idxMasulStart = persianLine.indexOf('مسئول');
        const int idxDadEnd = persianLine.length - 1;
        expect(centerX(idxFirstVav), greaterThan(centerX(idxMasulStart)));
        expect(centerX(idxMasulStart), greaterThan(centerX(idxDadEnd)));
        // 词「مسئول」内部字母严格从右往左。
        for (int k = 0; k < 4; k++) {
          expect(
            centerX(idxMasulStart + k),
            greaterThan(centerX(idxMasulStart + k + 1)),
            reason: '波斯语词内字母应严格从右往左排列',
          );
        }

        // 点击「مسئول」中间字母「ئ」→ 精确命中该字位，并经取词规则回退到词首「مسئول」。
        final int idxHamza = idxMasulStart + 2;
        final Offset hamzaCenter = paragraphRangeGlobalRect(
          rp,
          ranges[idxHamza].start,
          ranges[idxHamza].end,
        ).center;
        await tester.tapAt(hamzaCenter);
        await tester.pump();

        expect(tappedSentence, persianLine);
        expect(tappedGrapheme, idxHamza);
        expect(tappedRect, isNotNull);
        expect(tappedRect!.width, greaterThan(0));

        final ({int start, String term}) span = subtitleTranscriptLookupSpan(
          tappedSentence!,
          tappedGrapheme!,
        );
        expect(span.start, idxMasulStart);
        expect(span.term.startsWith('مسئول'), isTrue);
      });
    }

    testWidgets('开描边（两遍）时波斯语描边与填充各占单一连写段落且几何重合', (WidgetTester tester) async {
      final VideoPlayerController c = VideoPlayerController();
      addTearDown(c.dispose);
      c.setCues(<AudioCue>[_cue(persianLine)]);
      c.debugUpdateCueForPosition(500);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoSubtitleOverlay(controller: c, outlineThickness: 2),
          ),
        ),
      );
      await tester.pump();

      final List<RenderParagraph> paragraphs = findRenderParagraphs(
        tester,
        within: find.byType(VideoSubtitleOverlay),
      );
      expect(paragraphs, hasLength(2), reason: '整行描边遍 + 整行填充遍各一');
      expect(paragraphs[0].textDirection, TextDirection.rtl);
      expect(paragraphs[1].textDirection, TextDirection.rtl);
      expect(
        paragraphs[0].localToGlobal(Offset.zero) & paragraphs[0].size,
        paragraphs[1].localToGlobal(Offset.zero) & paragraphs[1].size,
      );
    });
  });

  group('BUG-6504 空格分词词首回退覆盖波斯语 / 阿拉伯语 / 希伯来语 / 西里尔语', () {
    test('subtitleTranscriptLookupSpan 点波斯语词中字母回退到词首（含 ZWNJ 半空格）', () {
      final int masulStart = persianLine.indexOf('مسئول');
      // 点「مسئول」里每个字母都从词首起查。
      for (int k = 0; k < 5; k++) {
        final ({int start, String term}) span = subtitleTranscriptLookupSpan(
          persianLine,
          masulStart + k,
        );
        expect(span.start, masulStart);
        expect(span.term.startsWith('مسئول'), isTrue);
      }

      // 含波斯语半空格 ZWNJ（می‌خواهم）：点后半段字母仍回退到整词开头。
      const String withZwnj = 'من می‌خواهم بروم';
      final List<String> chars = withZwnj.characters.toList();
      final int zwnjWordStart = chars.indexOf('م', 2);
      final int afterZwnj = chars.indexOf('خ');
      final ({int start, String term}) zwnjSpan = subtitleTranscriptLookupSpan(
        withZwnj,
        afterZwnj,
      );
      expect(zwnjSpan.start, zwnjWordStart);
      expect(zwnjSpan.term, 'می\u200Cخواهم بروم');
    });

    test(
      'sourceLookupSuffixAt 与 lookupWordAtIndex 支持波斯语 / 阿拉伯语 / 俄语',
      () async {
        final ({String suffix, int start})? scan = sourceLookupSuffixAt(
          persianLine,
          persianLine.indexOf('مسئول') + 3,
        );
        expect(scan, isNotNull);
        expect(scan!.start, persianLine.indexOf('مسئول'));
        expect(scan.suffix.startsWith('مسئول'), isTrue);

        // UTF-16 码元版（悬浮歌词 / 截屏识字 / Galgame）：带 ZWNJ 与阿拉伯 harakat。
        expect(latinWordRangeAt('من می‌خواهم بروم', 6), (start: 3, end: 11));
        expect(latinWordRangeAt('كَتَبَ كتابا', 3), (start: 0, end: 6));
        expect(latinWordRangeAt('привет мир', 9), (start: 7, end: 10));
        expect(latinWordRangeAt('שלום עולם', 7), (start: 5, end: 9));
      },
    );
  });

  group('BUG-6504 同类表面：字幕列表与源文本条均整段塑形并按内容定方向', () {
    testWidgets('SubtitleTranscriptText 在 LTR 界面下给波斯语行设 RTL 且光标不劈断 TextSpan', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.ltr,
            child: Scaffold(
              body: SubtitleTranscriptText(
                text: persianLine,
                style: const TextStyle(fontSize: 18),
                onLookup: (int _, Rect _) {},
                caret: 10,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final RenderParagraph rp = findRenderParagraphs(
        tester,
        within: find.byType(SubtitleTranscriptText),
      ).single;
      expect(rp.textDirection, TextDirection.rtl);
      final TextSpan root = rp.text as TextSpan;
      expect(
        root.children,
        anyOf(isNull, isEmpty),
        reason: '键盘光标由 ShapedParagraphDecoration 绘底色，不劈断波斯语 TextSpan',
      );
    });

    testWidgets('SourceLookupTextPanel 整段塑形波斯语且点词中字母回退词首', (
      WidgetTester tester,
    ) async {
      String? query;
      int? anchor;

      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.ltr,
            child: Scaffold(
              body: SourceLookupTextPanel(
                text: persianLine,
                onLookup: (String q, Rect _, int idx) {
                  query = q;
                  anchor = idx;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final RenderParagraph rp = findRenderParagraphs(
        tester,
        within: find.byType(SourceLookupTextPanel),
      ).single;
      expect(rp.textDirection, TextDirection.rtl);
      expect(rp.text.toPlainText(includeSemanticsLabels: false), persianLine);

      final int masulStart = persianLine.indexOf('مسئول');
      final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(persianLine);
      final Offset tapPoint = paragraphRangeGlobalRect(
        rp,
        ranges[masulStart + 2].start,
        ranges[masulStart + 2].end,
      ).center;
      await tester.tapAt(tapPoint);
      await tester.pump();

      expect(anchor, masulStart);
      expect(query, isNotNull);
      expect(query!.startsWith('مسئول'), isTrue);
    });

    testWidgets('高棉 / 缅甸辅音连缀（InCB=Linker 合字）可正常反查字位并点查', (
      WidgetTester tester,
    ) async {
      // Dart characters 会把高棉 `ស្តី`（ស+្+ត+ី）拆成两个子字素簇，但 HarfBuzz /
      // SkParagraph 将其塑形成单一原子簇；paragraphRangeLocalRect 需兜底扩到最小
      // 非空塑形簇，保证点击连缀也能命中而非落空。
      const String khmer = 'សួស្តីនេះ';
      final VideoPlayerController c = VideoPlayerController();
      addTearDown(c.dispose);
      c.setCues(<AudioCue>[_cue(khmer)]);
      c.debugUpdateCueForPosition(500);
      int? tappedIdx;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoSubtitleOverlay(
              controller: c,
              onCharTap: (String _, int idx, Rect _, AudioCue _) {
                tappedIdx = idx;
              },
            ),
          ),
        ),
      );
      await tester.pump();

      final RenderParagraph rp = findRenderParagraphs(
        tester,
        within: find.byType(VideoSubtitleOverlay),
      ).single;
      final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(khmer);
      // 下标 1 为「ស្」，与下标 2「តី」共用同一 HarfBuzz 合字簇。
      final Rect conjunctRect = paragraphRangeGlobalRect(
        rp,
        ranges[1].start,
        ranges[1].end,
      );
      expect(conjunctRect.isEmpty, isFalse);
      await tester.tapAt(conjunctRect.center);
      await tester.pump();
      expect(tappedIdx, anyOf(1, 2));
    });
  });

  group('resolveParagraphHighlightShapes 方向感知高亮形状', () {
    test('单行高亮两端外扩并四角收圆角', () {
      final List<ParagraphHighlightShape> shapes =
          resolveParagraphHighlightShapes(
            lineRuns: const <Rect>[Rect.fromLTWH(20, 10, 80, 30)],
            textDirection: TextDirection.rtl,
            cornerRadius: 4,
            bleedX: 3,
            bleedY: 2,
          );
      expect(shapes, hasLength(1));
      expect(shapes.single.outsets, const EdgeInsets.fromLTRB(3, 2, 3, 2));
      expect(shapes.single.rect, const Rect.fromLTWH(17, 8, 86, 34));
      expect(shapes.single.radius, BorderRadius.circular(4));
    });

    test('多行 RTL 高亮：首行右缘外扩收圆角，末行左缘外扩收圆角', () {
      final List<ParagraphHighlightShape> shapes =
          resolveParagraphHighlightShapes(
            lineRuns: const <Rect>[
              Rect.fromLTWH(40, 0, 60, 20),
              Rect.fromLTWH(10, 22, 50, 20),
            ],
            textDirection: TextDirection.rtl,
            cornerRadius: 4,
            bleedX: 3,
            bleedY: 2,
          );
      expect(shapes, hasLength(2));
      // 首行：逻辑起点在右
      expect(shapes[0].outsets, const EdgeInsets.fromLTRB(0, 2, 3, 2));
      expect(shapes[0].radius.topRight, const Radius.circular(4));
      expect(shapes[0].radius.topLeft, Radius.zero);
      // 末行：逻辑终点在左
      expect(shapes[1].outsets, const EdgeInsets.fromLTRB(3, 2, 0, 2));
      expect(shapes[1].radius.topLeft, const Radius.circular(4));
      expect(shapes[1].radius.topRight, Radius.zero);
    });
  });

  group('hitParagraphGrapheme 只量指针附近的字位', () {
    Future<_CountingParagraph> pump(
      WidgetTester tester,
      String text, {
      required double width,
      TextDirection direction = TextDirection.ltr,
    }) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: _CountingRichText(
                  text: TextSpan(
                    text: text,
                    style: const TextStyle(fontSize: 16),
                  ),
                  textDirection: direction,
                ),
              ),
            ),
          ),
        ),
      );
      return tester.renderObject<_CountingParagraph>(
        find.byType(_CountingRichText),
      );
    }

    ({int index, Rect rect})? fullScan(
      RenderParagraph rp,
      List<GraphemeUtf16Range> ranges,
      Offset point,
    ) {
      final List<Rect> rects = <Rect>[
        for (final GraphemeUtf16Range r in ranges)
          paragraphRangeLocalRect(rp, r.start, r.end),
      ];
      final int hit = resolveGraphemeRectHit(rects, point);
      return hit < 0 ? null : (index: hit, rect: rects[hit]);
    }

    for (final (String name, String text, TextDirection direction)
        in <(String, String, TextDirection)>[
          ('CJK 折行', '今日は晴れ、明日は雨。' * 6, TextDirection.ltr),
          (
            '双向混排',
            'سلام Hello World $persianLine (abc 123) ' * 3,
            TextDirection.rtl,
          ),
          ('高棉合字', 'សួស្តីនេះ សួស្តី ' * 5, TextDirection.ltr),
          ('显式换行 + emoji', '短い\n\nあ👨‍👩‍👧‍👦い\nうえおかきくけこ', TextDirection.ltr),
        ]) {
      testWidgets('$name：与逐字全量结果一致', (WidgetTester tester) async {
        final _CountingParagraph rp = await pump(
          tester,
          text,
          width: 230,
          direction: direction,
        );
        final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(text);
        for (double y = -7; y < rp.size.height + 8; y += 5) {
          for (double x = -9; x < rp.size.width + 10; x += 7) {
            final Offset point = Offset(x, y);
            expect(
              hitParagraphGrapheme(rp, ranges, point),
              fullScan(rp, ranges, point),
              reason: '$point',
            );
          }
        }
      });
    }

    testWidgets('2000 字：命中与行尾空白都只问几十次选区盒', (WidgetTester tester) async {
      final String text = '${'永' * 1995}\n短い文末';
      final _CountingParagraph rp = await pump(tester, text, width: 500);
      final List<GraphemeUtf16Range> ranges = graphemeUtf16Ranges(text);
      final Rect middle = paragraphRangeLocalRect(rp, 1000, 1001);
      for (final (Offset point, int? index) in <(Offset, int?)>[
        (middle.center, 1000),
        (Offset(rp.size.width - 2, rp.size.height - 2), null),
      ]) {
        rp.queries = 0;
        expect(hitParagraphGrapheme(rp, ranges, point)?.index, index);
        expect(rp.queries, lessThan(150));
      }
    });
  });
}
