// 自定义 scheme 上的卡面媒体范围应答（BUG-5628）：Linux 的 vendored 插件认
// `LinuxCustomSchemeResponse.toMap()` 多出的 statusCode / reasonPhrase / headers 三个键，
// 原生有这些键才走 webkit_uri_scheme_request_finish_with_response；iOS / macOS 只回 200 整份。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show CustomSchemeResponse, WebResourceRequest, WebResourceResponse, WebUri;
import 'package:flutter_inappwebview_linux/flutter_inappwebview_linux.dart'
    show LinuxCustomSchemeResponse;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart'
    show srsCardMediaResponse;
import 'package:fushi/src/srs/srs_card_custom_scheme_range.dart';
import 'package:fushi/src/srs/srs_card_media_range.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';

const Set<String> _kBaseKeys = <String>{
  'data',
  'contentType',
  'contentEncoding',
};

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_srs_scheme_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('srsCustomSchemeResponseOfReply', () {
    test('206：状态码、原因短语与范围头进 toMap，范围头盖过同名附加头', () {
      final SrsMediaRangeReply reply = SrsMediaRangeReply(
        statusCode: 206,
        reasonPhrase: 'Partial Content',
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        headers: const <String, String>{
          'Accept-Ranges': 'bytes',
          'Content-Range': 'bytes 10-13/100',
          'Content-Length': '4',
        },
      );
      final CustomSchemeResponse r = srsCustomSchemeResponseOfReply(
        reply,
        contentType: 'audio/mpeg',
        headers: const <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Content-Length': '999',
        },
      );
      expect(r, isA<LinuxCustomSchemeResponse>());
      final Map<String, dynamic> map = r.toMap();
      expect(map['statusCode'], 206);
      expect(map['reasonPhrase'], 'Partial Content');
      expect(map['contentType'], 'audio/mpeg');
      expect(map['contentEncoding'], 'binary');
      expect(map['data'], <int>[1, 2, 3, 4]);
      expect(map['headers'], <String, String>{
        'Access-Control-Allow-Origin': '*',
        'Content-Length': '4',
        'Accept-Ranges': 'bytes',
        'Content-Range': 'bytes 10-13/100',
      });
    });

    test('416：空 body 也带状态码与 Content-Range（原生允许空 body）', () {
      final CustomSchemeResponse r = srsCustomSchemeResponseOfReply(
        SrsMediaRangeReply(
          statusCode: 416,
          reasonPhrase: 'Range Not Satisfiable',
          bytes: Uint8List(0),
          headers: const <String, String>{
            'Accept-Ranges': 'bytes',
            'Content-Range': 'bytes */100',
          },
        ),
        contentType: 'video/mp4',
      );
      final Map<String, dynamic> map = r.toMap();
      expect(map['statusCode'], 416);
      expect(map['data'], isEmpty);
      expect(
        (map['headers'] as Map<String, String>)['Content-Range'],
        'bytes */100',
      );
    });
  });

  group('LinuxCustomSchemeResponse.toMap', () {
    test('没给状态码 / 响应头时只有基础三键（原生据此走原来的 finish 路径）', () {
      final LinuxCustomSchemeResponse r = LinuxCustomSchemeResponse(
        data: Uint8List.fromList(<int>[7]),
        contentType: 'image/png',
      );
      expect(r.toMap().keys.toSet(), _kBaseKeys);
    });
  });

  group('srsCardCustomSchemeResponse', () {
    final WebResourceResponse partial = WebResourceResponse(
      contentType: 'video/mp4',
      statusCode: 206,
      reasonPhrase: 'Partial Content',
      headers: const <String, String>{'Content-Range': 'bytes 0-1/10'},
      data: Uint8List.fromList(<int>[0, 1]),
    );
    final WebResourceResponse whole = WebResourceResponse(
      contentType: 'image/png',
      statusCode: 200,
      reasonPhrase: 'OK',
      headers: const <String, String>{'Accept-Ranges': 'bytes'},
      data: Uint8List.fromList(<int>[9, 9]),
    );

    test('null（不是卡面资源）→ null', () {
      expect(srsCardCustomSchemeResponse(null, carriesHttpStatus: true), null);
      expect(srsCardCustomSchemeResponse(null, carriesHttpStatus: false), null);
    });

    test('iOS / macOS：200 只带字节与类型，非 200 返回 null', () {
      final CustomSchemeResponse? ok = srsCardCustomSchemeResponse(
        whole,
        carriesHttpStatus: false,
      );
      expect(ok, isNotNull);
      expect(ok, isNot(isA<LinuxCustomSchemeResponse>()));
      expect(ok!.toMap().keys.toSet(), _kBaseKeys);
      expect(ok.data, <int>[9, 9]);
      expect(ok.contentType, 'image/png');
      expect(
        srsCardCustomSchemeResponse(partial, carriesHttpStatus: false),
        null,
      );
    });

    test('Linux：206 / 404 原样带状态码、原因短语与响应头', () {
      final Map<String, dynamic> map = srsCardCustomSchemeResponse(
        partial,
        carriesHttpStatus: true,
      )!.toMap();
      expect(map['statusCode'], 206);
      expect(map['reasonPhrase'], 'Partial Content');
      expect(map['headers'], <String, String>{'Content-Range': 'bytes 0-1/10'});
      expect(map['data'], <int>[0, 1]);

      final Map<String, dynamic> missing = srsCardCustomSchemeResponse(
        WebResourceResponse(
          contentType: 'text/plain',
          statusCode: 404,
          reasonPhrase: 'Not Found',
          data: Uint8List(0),
        ),
        carriesHttpStatus: true,
      )!.toMap();
      expect(missing['statusCode'], 404);
      expect(missing.containsKey('headers'), isFalse);
    });

    test('端到端：Linux 请求头里的 Range → 206 片段与 Content-Range', () async {
      final SrsMediaStore store = SrsMediaStore(tmp);
      final String name = await store.store(
        'clip.mp4',
        Uint8List.fromList(List<int>.generate(100, (int i) => i)),
      );
      // 原生把 SoupMessageHeaders 原样转成 map，键的大小写由 WebKit 决定。
      final WebResourceRequest request = WebResourceRequest(
        url: WebUri('fushi-srs://srs.local/media/$name'),
        headers: const <String, String>{'range': 'bytes=20-29'},
      );
      final WebResourceResponse? r = await srsCardMediaResponse(
        request.url,
        store,
        range: srsRangeHeaderOf(request.headers),
      );
      final Map<String, dynamic> map = srsCardCustomSchemeResponse(
        r,
        carriesHttpStatus: true,
      )!.toMap();
      expect(map['statusCode'], 206);
      expect(map['contentType'], 'video/mp4');
      expect(map['data'], List<int>.generate(10, (int i) => 20 + i));
      final Map<String, String> headers = map['headers'] as Map<String, String>;
      expect(headers['Content-Range'], 'bytes 20-29/100');
      expect(headers['Content-Length'], '10');
      expect(headers['Accept-Ranges'], 'bytes');
    });
  });
}
