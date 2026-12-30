import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_block_text_edit.dart';
import 'package:test/test.dart';

MokuroBlock _block(
  List<String> lines, {
  double top = 0,
  bool ai = false,
  bool pdf = false,
}) => MokuroBlock(
  rectangle: MokuroRect.fromLTRB(0, top, 40, top + 200),
  isVertical: true,
  fontSize: 20,
  zIndex: 0,
  lines: lines,
  confidence: 0.4,
  aiRecognized: ai,
  pdfTextLayer: pdf,
);

MokuroImage _page(List<MokuroBlock> blocks) => MokuroImage(
  url: 'p1.jpg',
  size: const MokuroSize(400, 600),
  blocks: blocks,
);

List<MangaBlockTextRejection> _reasons(MangaPageTextEdit e) =>
    <MangaBlockTextRejection>[
      for (final MangaBlockTextReject r in e.rejected) r.reason,
    ];

void main() {
  test('改字只换那一块的文字：框不动，标成已重读；没列出的块原样', () {
    final MokuroImage page = _page(<MokuroBlock>[
      _block(<String>['おはよラ']),
      _block(<String>['元気'], top: 200),
    ]);
    final MangaPageTextEdit edit = editMangaPageTexts(
      page,
      const <MangaBlockTextInput>[(index: 0, text: 'おはよう')],
    );
    expect(edit.changed, <MangaBlockTextChange>[
      (index: 0, before: 'おはよラ', after: 'おはよう'),
    ]);
    expect(edit.rejected, isEmpty);
    expect(edit.page.blocks[0].lines, <String>['おはよう']);
    expect(edit.page.blocks[0].aiRecognized, isTrue);
    expect(edit.page.blocks[0].rectangle, page.blocks[0].rectangle);
    expect(edit.page.blocks[1].lines, <String>['元気']);
    expect(mangaPageRevision(edit.page), isNot(mangaPageRevision(page)));
    // 盘上写的就是这份签名，读回来指纹不变（撤销靠它认「之后没人动过」）。
    expect(
      mangaPageRevision(mangaPageOfSignature(mangaPageSignature(edit.page))),
      mangaPageRevision(edit.page),
    );
  });

  test('大模型读过的块、PDF 文字层的块也能改，后者仍是文字层的块', () {
    final MangaPageTextEdit edit = editMangaPageTexts(
      _page(<MokuroBlock>[
        _block(<String>['読めラ'], ai: true),
        _block(<String>['文字屑'], top: 200, pdf: true),
      ]),
      const <MangaBlockTextInput>[
        (index: 0, text: '読める'),
        (index: 1, text: '文字層'),
      ],
    );
    expect(edit.changed, hasLength(2));
    expect(edit.page.blocks[1].lines, <String>['文字層']);
    expect(edit.page.blocks[1].pdfTextLayer, isTrue);
  });

  test('空的、装不下的、抄了别的块的、写错下标的、重复交的都不落，并给出原因', () {
    final MokuroImage page = _page(<MokuroBlock>[
      _block(<String>['あいうえお']),
      _block(<String>['まったく別の台詞です'], top: 200),
      _block(<String>['短い'], top: 400),
      _block(<String>['そのまま'], top: 600),
    ]);
    final MangaPageTextEdit edit =
        editMangaPageTexts(page, <MangaBlockTextInput>[
          (index: 9, text: 'x'),
          (index: 3, text: 5),
          (index: 0, text: 'まったく別の台詞です'),
          (index: 0, text: 'あいうえを'),
          (index: 2, text: '長' * 4000),
          (index: 3, text: '  '),
        ]);
    expect(edit.changed, isEmpty);
    expect(identical(edit.page, page), isTrue);
    expect(
      _reasons(edit),
      containsAll(<MangaBlockTextRejection>[
        MangaBlockTextRejection.invalidEntry,
        MangaBlockTextRejection.duplicate,
        MangaBlockTextRejection.otherBlock,
        MangaBlockTextRejection.tooLong,
        MangaBlockTextRejection.empty,
      ]),
    );
    expect(edit.rejected, hasLength(6));
  });

  test('字一样就是没改；只有明写了换行才算改分行', () {
    final MokuroImage page = _page(<MokuroBlock>[
      _block(<String>['おは', 'よう']),
    ]);
    MangaPageTextEdit edit(String text) =>
        editMangaPageTexts(page, <MangaBlockTextInput>[(index: 0, text: text)]);
    expect(edit('おはよう').unchanged, <int>[0]);
    expect(edit('おは\nよう').unchanged, <int>[0]);
    expect(edit('おはよ\nう').page.blocks.single.lines, <String>['おはよ', 'う']);
  });
}
