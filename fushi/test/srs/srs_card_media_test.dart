// 复习媒体存储（内容哈希去重、路径安全）与卡面媒体改写（裸文件名 → 虚拟域 URL、
// [sound:] → 播放按钮、拦截器只认卡面虚拟域）。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_card_media_range.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsMediaAliases;
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_srs_media_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('SrsMediaStore', () {
    test('同内容同名（sha1 + 扩展名），重复存不重写', () async {
      final SrsMediaStore store = SrsMediaStore(
        SrsMediaStore.directoryFor(tmp, 'p-uid'),
      );
      final Uint8List bytes = Uint8List.fromList(<int>[1, 2, 3]);
      final String a = await store.store('foo.MP3', bytes);
      final String b = await store.store('bar.mp3', bytes);
      expect(a, b);
      expect(a, matches(RegExp(r'^[0-9a-f]{40}\.mp3$')));
      expect(store.root.path, endsWith('${Platform.pathSeparator}p-uid'));
      expect(await store.load(a), bytes);
      expect(store.root.listSync(), hasLength(1));
      // 不同内容 → 不同名。
      final String c = await store.store('foo.mp3', Uint8List(2));
      expect(c, isNot(a));
    });

    test('扩展名不合法时省略；不安全的名字解析为 null', () async {
      expect(SrsMediaStore.extensionOf('a.b.PNG'), 'png');
      expect(SrsMediaStore.extensionOf('noext'), '');
      expect(SrsMediaStore.extensionOf('weird.ex-t'), '');
      final SrsMediaStore store = SrsMediaStore(tmp);
      for (final String bad in <String>[
        '../x.png',
        'a/b.png',
        r'a\b.png',
        'C:evil',
        '..',
        '',
      ]) {
        expect(store.resolve(bad), isNull, reason: bad);
        expect(await store.load(bad), isNull, reason: bad);
      }
    });
  });

  group('卡面媒体改写', () {
    const String prefix = 'https://srs.local/media/';

    test('裸文件名 src / poster / CSS url() 改到虚拟域；外链与 data: 不动', () {
      final String out = srsLocalizeCardHtml(
        '<img src="a b&amp;c.png"><video src=\'clip.webm\' poster="p.jpg"></video>'
        '<img src="https://x.org/y.png"><img src="data:image/png;base64,AA">'
        '<img src="/abs.png"><div style="background:url(_bg.png)"></div>',
        urlPrefix: prefix,
      );
      expect(out, contains('src="${prefix}a%20b%26c.png"'));
      expect(out, contains("src='${prefix}clip.webm'"));
      expect(out, contains('poster="${prefix}p.jpg"'));
      expect(out, contains('src="https://x.org/y.png"'));
      expect(out, contains('src="data:image/png;base64,AA"'));
      expect(out, contains('src="/abs.png"'));
      // style 属性里的 url() 按属性引号转义（以前直接塞双引号，把 style="…" 拆坏了）。
      expect(out, contains('url(&quot;${prefix}_bg.png&quot;)'));
    });

    test('不带引号的 src（<img src=x.jpg>）同样改写并补上引号、算进引用', () {
      const String html = '<img src=b9.jpg><img src=https://x.org/y.png>';
      final String out = srsLocalizeCardHtml(html, urlPrefix: prefix);
      expect(out, contains('src="${prefix}b9.jpg"'));
      expect(out, contains('src=https://x.org/y.png'));
      expect(srsCardReferencedMedia(html), <String>{'b9.jpg'});
    });

    test('[sound:x] → 播放按钮（data-sound 原名）', () {
      final String out = srsLocalizeCardHtml(
        '前[sound:word.mp3]后',
        urlPrefix: prefix,
      );
      expect(out, isNot(contains('[sound:')));
      // 带 Anki reviewer 的 replay-button soundLink：导入模板按它找音频键。
      expect(out, contains('class="fushi-srs-sound replay-button soundLink"'));
      expect(out, contains('data-sound="word.mp3"'));
    });

    test('拦截器只认卡面虚拟域的 /media/ 路径', () {
      expect(srsMediaNameFromUrl(Uri.parse('${prefix}a%20b.png')), 'a b.png');
      expect(
        srsMediaNameFromUrl(Uri.parse('fushi-srs://srs.local/media/x.mp3')),
        'x.mp3',
      );
      expect(
        srsMediaNameFromUrl(Uri.parse('https://fushi.local/media/x')),
        isNull,
      );
      expect(
        srsMediaNameFromUrl(Uri.parse('https://srs.local/other/x')),
        isNull,
      );
    });

    test('拦截响应：有文件 200 + MIME，没有 404，非卡面 URL 交回 null', () async {
      final SrsMediaStore store = SrsMediaStore(tmp);
      final String name = await store.store(
        'pic.png',
        Uint8List.fromList(<int>[5, 6]),
      );
      final dynamic ok = await srsCardMediaResponse(
        Uri.parse('$prefix$name'),
        store,
      );
      expect(ok.statusCode, 200);
      expect(ok.contentType, 'image/png');
      final dynamic missing = await srsCardMediaResponse(
        Uri.parse('${prefix}nope.png'),
        store,
      );
      expect(missing.statusCode, 404);
      expect(
        await srsCardMediaResponse(Uri.parse('https://fushi.local/x'), store),
        isNull,
      );
    });

    // BUG-5618：卡片脚本运行时拼出的原名相对外壳页（媒体目录）请求过来，按笔记类型的媒体别名取内容名。
    test('拦截响应：请求名命中媒体别名 → 取别名指向的内容；别名优先于媒体库里同名文件', () async {
      final SrsMediaStore store = SrsMediaStore(tmp);
      final String mascot = await store.store(
        '_mascot.webp',
        Uint8List.fromList(<int>[1, 2, 3]),
      );
      final SrsMediaAliases aliases = SrsMediaAliases.fromMap(<String, String>{
        '_mascot.webp': mascot,
      });
      final dynamic hit = await srsCardMediaResponse(
        Uri.parse('${prefix}_mascot.webp'),
        store,
        aliases: aliases,
      );
      expect(hit.statusCode, 200);
      expect(hit.contentType, 'image/webp');
      expect(hit.data, <int>[1, 2, 3]);
      // 没有别名时原名在媒体库里不存在 → 404（修复前的行为）。
      final dynamic miss = await srsCardMediaResponse(
        Uri.parse('${prefix}_mascot.webp'),
        store,
      );
      expect(miss.statusCode, 404);
      // 内容名本身照常可取（别名不挡直接引用）。
      final dynamic direct = await srsCardMediaResponse(
        Uri.parse('$prefix$mascot'),
        store,
        aliases: aliases,
      );
      expect(direct.statusCode, 200);
    });

    // BUG-5628：音视频拖进度条要 Range / 206；没有 Range 照旧 200 整份，并声明可按范围取。
    test(
      '拦截响应：Range → 206 + Content-Range，只给那一段；没有 Range → 200 + Accept-Ranges',
      () async {
        final SrsMediaStore store = SrsMediaStore(tmp);
        final String name = await store.store(
          'clip.mp4',
          Uint8List.fromList(List<int>.generate(100, (int i) => i)),
        );
        final Uri url = Uri.parse('$prefix$name');
        final dynamic whole = await srsCardMediaResponse(url, store);
        expect(whole.statusCode, 200);
        expect(whole.headers['Accept-Ranges'], 'bytes');
        expect(whole.headers['Access-Control-Allow-Origin'], '*');
        expect(whole.data, hasLength(100));

        final dynamic part = await srsCardMediaResponse(
          url,
          store,
          range: 'bytes=10-19',
        );
        expect(part.statusCode, 206);
        expect(part.reasonPhrase, 'Partial Content');
        expect(part.contentType, 'video/mp4');
        expect(part.headers['Content-Range'], 'bytes 10-19/100');
        expect(part.headers['Content-Length'], '10');
        expect(part.headers['Accept-Ranges'], 'bytes');
        expect(part.headers['Access-Control-Allow-Origin'], '*');
        expect(part.data, List<int>.generate(10, (int i) => 10 + i));

        final dynamic tail = await srsCardMediaResponse(
          url,
          store,
          range: 'bytes=-5',
        );
        expect(tail.statusCode, 206);
        expect(tail.headers['Content-Range'], 'bytes 95-99/100');

        final dynamic beyond = await srsCardMediaResponse(
          url,
          store,
          range: 'bytes=100-',
        );
        expect(beyond.statusCode, 416);
        expect(beyond.headers['Content-Range'], 'bytes */100');
        expect(beyond.data, isEmpty);

        // 多段范围 / 别的单位：可以忽略，按整份答。
        final dynamic multi = await srsCardMediaResponse(
          url,
          store,
          range: 'bytes=0-1,5-6',
        );
        expect(multi.statusCode, 200);
        expect(multi.data, hasLength(100));
      },
    );

    test('开口范围一次最多给一块，Content-Range 写实际给出的那段', () async {
      final File file = File(p.join(tmp.path, 'big.bin'))
        ..writeAsBytesSync(List<int>.generate(50, (int i) => i));
      final SrsMediaRangeReply first = await srsReadMediaRange(
        file,
        range: 'bytes=0-',
        chunkBytes: 16,
      );
      expect(first.statusCode, 206);
      expect(first.bytes, hasLength(16));
      expect(first.headers['Content-Range'], 'bytes 0-15/50');
      final SrsMediaRangeReply last = await srsReadMediaRange(
        file,
        range: 'bytes=40-',
        chunkBytes: 16,
      );
      expect(last.headers['Content-Range'], 'bytes 40-49/50');
      expect(last.bytes, List<int>.generate(10, (int i) => 40 + i));
      // 明确给了终点的范围照给，不截。
      final SrsMediaRangeReply explicit = await srsReadMediaRange(
        file,
        range: 'Bytes=0-39',
        chunkBytes: 16,
      );
      expect(explicit.bytes, hasLength(40));
      expect(
        srsRangeHeaderOf(<String, String>{'range': 'bytes=1-2'}),
        'bytes=1-2',
      );
      expect(
        srsRangeHeaderOf(<String, String>{'Range': 'bytes=1-2'}),
        'bytes=1-2',
      );
      expect(srsRangeHeaderOf(null), isNull);
    });
  });
}
