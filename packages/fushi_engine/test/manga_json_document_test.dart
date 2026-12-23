/// `manga.json` 字节级读写：与整份 `jsonEncode` / `jsonDecode` 的口径逐项对齐。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/manga_page_identity.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_page_snapshot.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

MokuroImage _page(String url, List<String> texts, {bool layer = false}) =>
    MokuroImage(
      url: url,
      size: const MokuroSize(100.5, 200),
      blocks: <MokuroBlock>[
        for (int i = 0; i < texts.length; i++)
          MokuroBlock(
            rectangle: const MokuroRect.fromLTRB(1, 2, 3, 4),
            isVertical: true,
            fontSize: 12,
            zIndex: i,
            lines: <String>[texts[i]],
            confidence: 0.25,
            pdfTextLayer: layer,
            linesCoords: const <List<List<double>>>[
              <List<double>>[
                <double>[1, 2],
                <double>[3, 4],
              ],
            ],
          ),
      ],
    );

final MokuroPayload _volume = MokuroPayload(
  images: <MokuroImage>[
    _page('images/a.jpg', <String>['引用"符" \\ ] } { [', '改\n行']),
    _page('images/b.jpg', const <String>[]),
    _page('images/𠮷.jpg', <String>['猫\u{1F408}', '\ud83d', '\u0001']),
    _page('images/d.jpg', <String>['層'], layer: true),
  ],
  ocr: MangaOcrMetadata(
    engine: 'e',
    engineSignature: 's',
    schemaVersion: 1,
    completedAt: DateTime.fromMillisecondsSinceEpoch(5, isUtc: true),
  ),
  pdfTextLayerVersion: 1,
);

Uint8List _reference(MokuroPayload payload) =>
    utf8.encode(jsonEncode(mangaPayloadToJson(payload)));

String _json(MokuroPayload payload) => jsonEncode(mangaPayloadToJson(payload));

void main() {
  test('编码与整份 jsonEncode 逐字节相同（含空卷、只有署名的卷）', () async {
    for (final MokuroPayload payload in <MokuroPayload>[
      _volume,
      const MokuroPayload(images: <MokuroImage>[]),
      MokuroPayload(images: const <MokuroImage>[], ocr: _volume.ocr),
      MokuroPayload(images: <MokuroImage>[_volume.images.first]),
    ]) {
      final MangaJsonDocument built = await encodeMangaJsonInSlices(payload);
      expect(built.bytes, _reference(payload));
      final MangaJsonDocument scanned = MangaJsonDocument.scan(built.bytes);
      for (final MangaJsonDocument d in <MangaJsonDocument>[built, scanned]) {
        expect(_json(d.toPayload()), _json(parseMangaJson(_json(payload))));
        expect(d.urls, <String>[
          for (final MokuroImage page in payload.images) page.url,
        ]);
        expect(
          <bool>[for (int i = 0; i < d.pageCount; i++) d.hasBlocks(i)],
          <bool>[
            for (final MokuroImage page in payload.images)
              page.blocks.isNotEmpty,
          ],
        );
        expect(
          <bool>[for (int i = 0; i < d.pageCount; i++) d.hasPdfTextLayer(i)],
          <bool>[
            for (final MokuroImage page in payload.images)
              page.blocks.any((MokuroBlock b) => b.pdfTextLayer),
          ],
        );
      }
    }
  });

  test('读法与 parseMangaJson 相同：空白、BOM、键序、转义键、重复键、非对象页', () {
    for (final String source in <String>[
      '[]',
      'null',
      ' 3 ',
      '{}',
      '{"pages":{"a":[1]}}',
      '{"pages":[]}',
      '{ "pages" : [ null , 1 , "x" , [ { } ] , { "blocks" : [ ] , '
          '"url" : "\\\\a\\\\b.jpg" , "width" : "7" } ] , "ocr" : null }',
      '{"pages":[{"url":"x"}],"pages":[{"url":"/y"},{}]}',
      '{"p\\u0061ges":[{"u\\u0072l":"\\u732b.jpg","width":1e2}]}',
    ]) {
      expect(
        _json(MangaJsonDocument.scan(utf8.encode(source)).toPayload()),
        _json(parseMangaJson(source)),
        reason: source,
      );
    }
    final MangaJsonDocument bom = MangaJsonDocument.scan(
      Uint8List.fromList(<int>[0xEF, 0xBB, 0xBF, ..._reference(_volume)]),
    );
    expect(_json(bom.toPayload()), _json(_volume));
  });

  test('坏文件抛 FormatException', () {
    final String good = utf8.decode(_reference(_volume));
    for (final String source in <String>[
      '',
      '{',
      '{"pages":[{"url":"a"}',
      '{"pages":[{"url":"a"} {"url":"b"}]}',
      '{"pages":[{"url":"a"},]}',
      '{"pages":[{"url":5}]}',
      '{"pages":[]} x',
      '{pages:[]}',
      '{"pages":[{"url":"a}]}',
      good.substring(0, good.length ~/ 2),
      good.substring(0, good.length - 1),
    ]) {
      expect(
        () => MangaJsonDocument.scan(utf8.encode(source)),
        throwsFormatException,
        reason: source,
      );
    }
    // 页里更深处的坏处在解码那一页时报。
    final MangaJsonDocument inner = MangaJsonDocument.scan(
      utf8.encode(
        '{"pages":[{"url":"a","blocks":[{"box":nope}]},{"url":"b"}]}',
      ),
    );
    expect(inner.page(1).url, 'b');
    expect(() => inner.page(0), throwsFormatException);
  });

  test('.mokuro 转换与 parseMokuro 相同', () {
    const String source =
        '{"version":"0.2","title":"t","ocr":"x","pages":[{"img_path":"v\\\\1.jpg",'
        '"img_width":10,"img_height":20,"blocks":[{"box":[1,2,3,4],'
        '"vertical":true,"z_index":9,"lines":["あ"]},5]},7]}';
    expect(
      MangaJsonDocument.fromMokuro(utf8.encode(source)).bytes,
      _reference(parseMokuro(source)),
    );
  });

  test('字节版整卷合并与对象版逐项相同', () async {
    final Directory dir = Directory.systemTemp.createTempSync('manga_doc_');
    addTearDown(() => dir.deleteSync(recursive: true));
    Directory(p.join(dir.path, 'images')).createSync();
    for (final String name in <String>['a.jpg', 'b.jpg', 'c.jpg', 'x.jpg']) {
      File(p.join(dir.path, 'images', name)).writeAsStringSync(name);
    }
    final MokuroPayload volume = MokuroPayload(
      images: <MokuroImage>[
        for (final String name in <String>['a.jpg', 'b.jpg', 'c.jpg'])
          _page('images/$name', <String>['旧$name']),
      ],
    );
    final MokuroPayload result = MokuroPayload(
      images: <MokuroImage>[
        for (final String name in <String>['x.jpg', 'b.jpg', 'a.jpg'])
          _page('images/$name', <String>['新$name']),
      ],
      ocr: _volume.ocr,
    );
    final MangaPageSnapshot sources = await MangaPageSnapshot.take(dir.path);
    for (final bool replaced in <bool>[false, true]) {
      if (replaced) {
        File(p.join(dir.path, 'images', 'b.jpg')).writeAsStringSync('换过图');
      }
      final MangaOcrVolumeMerge objects = await mergeMangaOcrResult(
        volume: volume,
        result: result,
        sources: sources,
      );
      final MangaOcrDocumentMerge bytes = await mergeMangaOcrResultDocument(
        volume: MangaJsonDocument.scan(_reference(volume)),
        result: MangaJsonDocument.scan(_reference(result)),
        sources: sources,
      );
      expect(bytes.document.bytes, _reference(objects.payload));
      expect(
        (bytes.matched, bytes.stale, bytes.dropped, bytes.volumeChanged),
        (
          objects.matched,
          objects.stale,
          objects.dropped,
          objects.volumeChanged,
        ),
      );
      expect(bytes.stale, replaced ? 1 : 0);
    }
    expect(
      () => planMangaOcrAlignment(
        volumeUrls: <String>['a'],
        resultUrls: <String>['z'],
        unchangedPageIds: const <String>{},
      ),
      throwsStateError,
    );
  });

  test('整卷分片做：占满一片就让出事件循环', () async {
    int turns = 0;
    bool done = false;
    void tick() {
      turns++;
      if (!done) Timer.run(tick);
    }

    Timer.run(tick);
    final List<int> out = await runMangaPagesInSlices<int>(5, (int i) {
      final Stopwatch busy = Stopwatch()..start();
      while (busy.elapsed < kMangaJsonSliceBudget) {}
      return i;
    });
    done = true;
    expect(out, <int>[0, 1, 2, 3, 4]);
    // 第 1 片之前、最后一页之后不让，中间 4 次每次都让。
    expect(turns, greaterThanOrEqualTo(4));
  });
}
