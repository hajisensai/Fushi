import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/reader/page/manga_mining_sentence.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 反馈 LfpH4TSeO0：扫描件 OCR 把整段识别成一个块，制卡例句不该是整段。
void main() {
  const String paragraph = '最初の文です。次は「とっつきにくい」と言った。最後の文だ。';

  group('cutMangaMiningSentence', () {
    final int tap = paragraph.indexOf('とっつき');

    test('按句：只取含被点字的一句，偏移落在截出的句子里', () {
      final MangaMiningSentence cut = cutMangaMiningSentence(
        paragraph,
        tap,
        MangaMiningSentenceScope.sentence,
      );
      expect(cut.sentence, '次は「とっつきにくい」と言った。');
      expect(cut.sentence.substring(cut.offset, cut.offset + 4), 'とっつき');
    });

    test('前后各一句', () {
      final MangaMiningSentence cut = cutMangaMiningSentence(
        paragraph,
        tap,
        MangaMiningSentenceScope.neighbors,
      );
      expect(cut.sentence, paragraph);
      expect(cut.sentence.substring(cut.offset, cut.offset + 4), 'とっつき');
      final MangaMiningSentence first = cutMangaMiningSentence(
        paragraph,
        0,
        MangaMiningSentenceScope.neighbors,
      );
      expect(first.sentence, '最初の文です。次は「とっつきにくい」と言った。');
    });

    test('前后各一句：上一句以「。」」收尾时取整句，不只取到闭括号', () {
      const String quoted = '「先に行くよ。」彼はとっつきにくい。「またね。」';
      final MangaMiningSentence cut = cutMangaMiningSentence(
        quoted,
        quoted.indexOf('とっつき'),
        MangaMiningSentenceScope.neighbors,
      );
      expect(cut.sentence, quoted);
      expect(cut.sentence.substring(cut.offset, cut.offset + 4), 'とっつき');
      final MangaMiningSentence own = cutMangaMiningSentence(
        quoted,
        quoted.indexOf('とっつき'),
        MangaMiningSentenceScope.sentence,
      );
      expect(own.sentence, '彼はとっつきにくい。');
    });

    test('BUG-6305 半角 ! ? 结束的句子不越到下一句', () {
      for (final (String text, String own) in <(String, String)>[
        ("Wait! Don't go!", 'Wait!'),
        ('待て!逃げるな!', '待て!'),
        ('本当?次だ。', '本当?'),
      ]) {
        final MangaMiningSentence cut = cutMangaMiningSentence(
          text,
          0,
          MangaMiningSentenceScope.sentence,
        );
        expect(cut.sentence, own);
        expect(cut.offset, 0);
      }
    });

    test('BUG-6305 连用句末标点整串归这一句，上一句也不只取到最后一个标点', () {
      for (final (String text, String own) in <(String, String)>[
        ('何!?', '何!?'),
        ('「本当!?」次だ。', '「本当!?」'),
        ('本当！？次だ。', '本当！？'),
        ('Well... maybe.', 'Well...'),
      ]) {
        expect(
          cutMangaMiningSentence(
            text,
            0,
            MangaMiningSentenceScope.sentence,
          ).sentence,
          own,
        );
      }
      for (final String tail in <String>['!?', '！？', '!?」', '...']) {
        final String text = '前の文。本当$tail次だ。後の文。';
        final MangaMiningSentence cut = cutMangaMiningSentence(
          text,
          text.indexOf('次'),
          MangaMiningSentenceScope.neighbors,
        );
        expect(cut.sentence, '本当$tail次だ。後の文。');
        expect(cut.sentence[cut.offset], '次');
      }
    });

    test('整段 / 无被点偏移：保持整句', () {
      expect(
        cutMangaMiningSentence(
          paragraph,
          tap,
          MangaMiningSentenceScope.whole,
        ).sentence,
        paragraph,
      );
      expect(
        cutMangaMiningSentence(
          paragraph,
          null,
          MangaMiningSentenceScope.sentence,
        ).sentence,
        paragraph,
      );
    });

    test('未知偏好键回默认按句', () {
      expect(
        MangaMiningSentenceScope.fromKey('???'),
        MangaMiningSentenceScope.sentence,
      );
    });
  });

  group('overlay 的块起点 data-manga-sentence-offset', () {
    MokuroBlock vertical(
      double l,
      double r,
      String text, {
      double fontSize = 34,
    }) => MokuroBlock(
      rectangle: MokuroRect.fromLTRB(l, 560, r, 686),
      isVertical: true,
      fontSize: fontSize,
      zIndex: 0,
      lines: <String>[text],
    );

    test('跨列合成一句时，每块起点 = 前面各块文本长度之和；注音块没有起点', () {
      final MokuroImage page = MokuroImage(
        url: 'p.png',
        size: const MokuroSize(1000, 1400),
        blocks: <MokuroBlock>[
          const MokuroBlock(
            rectangle: MokuroRect.fromLTRB(288, 565, 309, 675),
            isVertical: true,
            fontSize: 21,
            zIndex: 0,
            lines: <String>['だいじょうぶ'],
          ),
          vertical(250, 288, '大丈夫', fontSize: 37),
          vertical(205, 240, 'だよな'),
        ],
      );
      final List<MangaBlockSentence> groups = mangaBlockSentenceGroups(page);
      expect(groups[0].ruby, isTrue);
      expect(groups[0].offset, isNull);
      expect(groups[1].offset, 0);
      expect(groups[2].offset, '大丈夫'.length);
      final String html = mangaOcrBoxesHtml(page);
      expect(html, contains('data-manga-sentence-offset="3"'));
      expect(
        RegExp('data-manga-sentence-offset').allMatches(html).length,
        2,
        reason: '注音块不写起点',
      );
    });
  });
}
