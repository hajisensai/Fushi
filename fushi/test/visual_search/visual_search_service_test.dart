import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/visual_search/visual_search_service.dart';
import 'package:image/image.dart' as img;

/// 图片搜索的上传协议与上传图编码（反馈 GmRP58c-0v）。真实 HttpClient 打本机假服务。
void main() {
  final Uint8List jpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0, 13, 10, 0xD9]);

  /// 起一个假服务；[reply] 决定回什么。
  Future<({Uri uri, List<List<int>> bodies, List<String> types})> serve(
    void Function(HttpResponse response) reply,
  ) async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final List<List<int>> bodies = <List<int>>[];
    final List<String> types = <String>[];
    server.listen((HttpRequest request) async {
      types.add(request.headers.contentType.toString());
      bodies.add(
        await request.fold<List<int>>(
          <int>[],
          (List<int> all, List<int> chunk) => all..addAll(chunk),
        ),
      );
      reply(request.response);
      await request.response.close();
    });
    return (
      uri: Uri.parse('http://127.0.0.1:${server.port}/upload'),
      bodies: bodies,
      types: types,
    );
  }

  HttpVisualSearchClient clientFor(Uri uri) {
    final HttpVisualSearchClient client = HttpVisualSearchClient(
      client: HttpClient(),
      endpointOf: (_) => uri,
    );
    addTearDown(client.close);
    return client;
  }

  Matcher failsWith(VisualSearchFailure failure) => throwsA(
    isA<VisualSearchException>().having(
      (VisualSearchException e) => e.failure,
      'failure',
      failure,
    ),
  );

  test('Google：encoded_image 文件字段原样带上图片，返回重定向地址、不跟随', () async {
    final server = await serve((HttpResponse r) {
      r.statusCode = HttpStatus.seeOther;
      r.headers.set('location', 'https://www.google.com/search?vsrid=abc');
    });
    final Uri url = await clientFor(
      server.uri,
    ).upload(VisualSearchService.googleLens, jpeg);
    expect(url.toString(), 'https://www.google.com/search?vsrid=abc');
    expect(server.types.single, startsWith('multipart/form-data; boundary='));
    final String body = latin1.decode(server.bodies.single);
    expect(body, contains('name="encoded_image"; filename="image.jpg"'));
    expect(body, contains('\r\n\r\n${latin1.decode(jpeg)}\r\n--'));
  });

  test('Bing：imageBin 字段是 base64，相对重定向按入口补全', () async {
    final server = await serve((HttpResponse r) {
      r.statusCode = HttpStatus.found;
      r.headers.set('location', 'https://www.bing.com/x?insightsToken=t');
    });
    await clientFor(server.uri).upload(VisualSearchService.bing, jpeg);
    final String body = latin1.decode(server.bodies.single);
    expect(body, contains('name="imageBin"\r\n\r\n${base64Encode(jpeg)}\r\n'));
  });

  test('Bing 的地区站互转认得出来，别的域名 / 结果页不算', () {
    bool regional(String url) =>
        VisualSearchService.bing.isRegionalUpload(Uri.parse(url));
    expect(
      regional('https://cn.bing.com/images/detail/search?iss=sbiupload&cc=cn'),
      isTrue,
    );
    expect(
      regional('https://www.bing.com/images/search?insightsToken=1'),
      isFalse,
    );
    expect(regional('http://cn.bing.com/images/detail/search'), isFalse);
    expect(regional('https://evilbing.com/images/detail/search'), isFalse);
    expect(
      VisualSearchService.googleLens.isRegionalUpload(
        VisualSearchService.googleLens.endpoint,
      ),
      isFalse,
    );
  });

  test('没有重定向 / 重定向到别处 = 没有结果页；服务报错、连不上 = 上传失败', () async {
    final noRedirect = await serve((HttpResponse r) => r.write('error page'));
    await expectLater(
      clientFor(noRedirect.uri).upload(VisualSearchService.bing, jpeg),
      failsWith(VisualSearchFailure.noResults),
    );
    final elsewhere = await serve((HttpResponse r) {
      r.statusCode = HttpStatus.found;
      r.headers.set('location', 'https://www.google.com/sorry');
    });
    await expectLater(
      clientFor(elsewhere.uri).upload(VisualSearchService.googleLens, jpeg),
      failsWith(VisualSearchFailure.noResults),
    );
    final broken = await serve(
      (HttpResponse r) => r.statusCode = HttpStatus.badGateway,
    );
    await expectLater(
      clientFor(broken.uri).upload(VisualSearchService.googleLens, jpeg),
      failsWith(VisualSearchFailure.unreachable),
    );
    final ServerSocket closed = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = closed.port;
    await closed.close();
    await expectLater(
      clientFor(
        Uri.parse('http://127.0.0.1:$port/'),
      ).upload(VisualSearchService.googleLens, jpeg),
      failsWith(VisualSearchFailure.unreachable),
    );
  });

  test('上传图：长边缩到上限、透明处垫白、输出 JPEG；坏字节返回 null', () {
    final img.Image source = img.Image(
      width: 2400,
      height: 1200,
      numChannels: 4,
    );
    img.fillRect(
      source,
      x1: 0,
      y1: 0,
      x2: 1199,
      y2: 1199,
      color: img.ColorRgba8(0, 0, 0, 255),
    );
    final Uint8List? out = encodeVisualSearchImage(img.encodePng(source));
    expect(out!.sublist(0, 2), <int>[0xFF, 0xD8]);
    final img.Image decoded = img.decodeJpg(out)!;
    expect((decoded.width, decoded.height), (kVisualSearchMaxSide, 600));
    expect(decoded.getPixel(100, 300).r, lessThan(20), reason: '黑字还是黑的');
    expect(
      decoded.getPixel(1100, 300).r,
      greaterThan(235),
      reason: '透明底变白，不是黑',
    );
    expect(encodeVisualSearchImage(Uint8List.fromList(<int>[1, 2, 3])), isNull);
  });
}
