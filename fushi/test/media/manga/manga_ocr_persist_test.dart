/// 整卷 OCR 产物落盘（persistMangaOcrResult）：产物由后台自己从盘上读，整卷页表不从
/// UI isolate 发出去；重读好的页、PDF 文字层、外部 `.mokuro`、并发补丁都并得进。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/media/manga/manga_json_writeback.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _layerText = '今夜は私にとって、貴重で大切で、特別な時間でした';

MokuroImage _page(
  String name,
  String? text, {
  bool layer = false,
  bool ai = false,
}) => MokuroImage(
  url: 'images/$name.jpg',
  size: const MokuroSize(400, 600),
  blocks: <MokuroBlock>[
    if (text != null)
      MokuroBlock(
        rectangle: const MokuroRect.fromLTRB(10, 10, 60, 500),
        isVertical: true,
        fontSize: 20,
        zIndex: 0,
        lines: <String>[text],
        pdfTextLayer: layer,
        aiRecognized: ai,
      ),
  ],
);

String _json(List<MokuroImage> pages, {int? layerVersion}) => jsonEncode(
  mangaPayloadToJson(
    MokuroPayload(images: pages, pdfTextLayerVersion: layerVersion),
  ),
);

void main() {
  late Directory dir;
  late File book;
  late File result;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('manga_persist_');
    Directory(p.join(dir.path, 'images')).createSync();
    for (final String name in <String>['1', '2', '3']) {
      File(p.join(dir.path, 'images', '$name.jpg')).writeAsStringSync(name);
    }
    book = File(p.join(dir.path, 'manga.json'));
    result = File(p.join(dir.path, 'result.json'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Map<String, String?> texts() => <String, String?>{
    for (final MokuroImage page in parseMangaJson(
      book.readAsStringSync(),
    ).images)
      page.url: page.blocks.isEmpty ? null : page.blocks.first.lines.single,
  };

  test('已重读好的页随整卷一起落盘；签名对不上的那份作废；文字层冲不掉', () async {
    book.writeAsStringSync(
      _json(<MokuroImage>[
        _page('1', null),
        _page('2', null),
        _page('3', _layerText, layer: true),
      ], layerVersion: 1),
    );
    final List<MokuroImage> local = <MokuroImage>[
      _page('1', '一'),
      _page('2', '二'),
      _page('3', '三'),
    ];
    result.writeAsStringSync(_json(local));
    MangaJsonPagePatch rewrite(MokuroImage base, String name) => (
      url: base.url,
      base: mangaPageSignature(base),
      page: mangaPageSignature(_page(name, '重$name', ai: true)),
    );
    final MangaOcrDocumentMerge? merge = await persistMangaOcrResult(
      book.path,
      result.path,
      external: false,
      sources: await MangaPageSnapshot.take(dir.path),
      rewrites: <MangaJsonPagePatch>[
        rewrite(local[0], '1'),
        rewrite(_page('2', '别的结果'), '2'),
        rewrite(local[2], '3'),
      ],
    );
    expect(texts(), <String, String?>{
      'images/1.jpg': '重1',
      'images/2.jpg': '二',
      'images/3.jpg': _layerText,
    });
    expect(merge!.matched, 3);
    expect(merge.document.pdfTextLayerVersion, 1);
    expect(merge.document.bytes, book.readAsBytesSync());
    expect(
      dir.listSync().where((FileSystemEntity f) => f.path.endsWith('.tmp')),
      isEmpty,
    );
  });

  test('外部 .mokuro 产物；产物没有页时不写、返回 null', () async {
    result.writeAsStringSync(
      jsonEncode(<String, Object?>{
        'pages': <Object?>[
          <String, Object?>{
            'img_path': '2.jpg',
            'img_width': 400,
            'img_height': 600,
            'blocks': <Object?>[
              <String, Object?>{
                'box': <int>[1, 2, 3, 4],
                'lines': <String>['外'],
              },
            ],
          },
        ],
      }),
    );
    final MangaPageSnapshot sources = await MangaPageSnapshot.take(dir.path);
    book.writeAsStringSync(
      _json(<MokuroImage>[_page('1', '一'), _page('2', null)]),
    );
    final MangaOcrDocumentMerge? merge = await persistMangaOcrResult(
      book.path,
      result.path,
      external: true,
      sources: sources,
    );
    expect(merge!.matched, 1);
    expect(texts().values, <String>['一', '外']);

    final String before = book.readAsStringSync();
    result.writeAsStringSync('{"pages":[]}');
    expect(
      await persistMangaOcrResult(
        book.path,
        result.path,
        external: false,
        sources: sources,
      ),
      isNull,
    );
    expect(book.readAsStringSync(), before);
  });

  test('整卷落盘与按页补丁同时来：排队做，后来的补丁核对的是整卷写完后的页', () async {
    final List<MokuroImage> old = <MokuroImage>[
      _page('1', '旧1'),
      _page('2', '旧2'),
    ];
    book.writeAsStringSync(_json(old));
    result.writeAsStringSync(_json(<MokuroImage>[_page('1', '新1')]));
    final MangaPageSnapshot sources = await MangaPageSnapshot.take(dir.path);
    Future<Map<int, int>> patch(MokuroImage base, String name) =>
        runExclusiveOnMangaJson(
          book.path,
          () => patchMangaJsonPages(book.path, <MangaJsonPagePatch>[
            (
              url: base.url,
              base: mangaPageSignature(base),
              page: mangaPageSignature(_page(name, '重$name')),
            ),
          ]),
        );
    final Future<Map<int, int>> before = patch(old[1], '2');
    final Future<MangaOcrDocumentMerge?> volume = persistMangaOcrResult(
      book.path,
      result.path,
      external: false,
      sources: sources,
    );
    final Future<Map<int, int>> stale = patch(old[0], '1');
    expect(await before, <int, int>{1: 0});
    expect((await volume)!.matched, 1);
    expect(await stale, isEmpty, reason: '第 1 页已是整卷新结果，旧页的重读作废');
    expect(texts().values, <String>['新1', '重2']);
  });
}
