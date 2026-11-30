// BUG-5640：Linux 卡面的本机回环服务。WPE 的媒体管线不认自定义 scheme，卡面改挂在
// `http://127.0.0.1:<端口>/<令牌>` 上；服务只是传输层，规范地址交给卡面自己的供给逻辑。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show WebResourceResponse;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_card_loopback_server.dart';
import 'package:fushi/src/srs/srs_card_media.dart';

class _Call {
  _Call(this.url, this.headers);
  final Uri url;
  final Map<String, String> headers;
}

void main() {
  late Directory tmp;
  late SrsCardLoopbackServer server;
  final List<Object> errors = <Object>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('srs_loopback_');
    errors.clear();
    server = SrsCardLoopbackServer(
      portFile: () async => File('${tmp.path}/port'),
      onError: (Object e, StackTrace _) => errors.add(e),
    );
  });

  tearDown(() async {
    await server.close();
    tmp.deleteSync(recursive: true);
  });

  Future<({int status, Map<String, String> headers, List<int> body})> get(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const <String, String>{},
  }) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req = await client.openUrl(
        method,
        Uri.parse(url),
      );
      headers.forEach(req.headers.set);
      final HttpClientResponse res = await req.close();
      final List<int> body = await res.fold<List<int>>(
        <int>[],
        (List<int> a, List<int> b) => a..addAll(b),
      );
      final Map<String, String> h = <String, String>{};
      res.headers.forEach((String k, List<String> v) => h[k] = v.join(', '));
      return (status: res.statusCode, headers: h, body: body);
    } finally {
      client.close(force: true);
    }
  }

  /// 原始请求行 + 自定的 Host（HttpClient 不让改 Host 成别的主机）。
  Future<String> raw(int port, String path, {required String host}) async {
    final Socket s = await Socket.connect(InternetAddress.loopbackIPv4, port);
    s.write('GET $path HTTP/1.1\r\nHost: $host\r\nConnection: close\r\n\r\n');
    final String out = await utf8.decoder.bind(s).join();
    await s.close();
    return out.split('\r\n').first;
  }

  test('外壳与媒体：令牌之后的部分换成规范地址交给处理器，应答原样写回', () async {
    final List<_Call> calls = <_Call>[];
    final SrsCardLoopbackRoute route = await server.register((
      Uri url,
      Map<String, String> headers,
    ) async {
      calls.add(_Call(url, headers));
      if (srsIsCardShellUrl(url)) {
        return WebResourceResponse(
          contentType: 'text/html',
          contentEncoding: 'utf-8',
          statusCode: 200,
          reasonPhrase: 'OK',
          headers: const <String, String>{'Cache-Control': 'no-store'},
          data: Uint8List.fromList(utf8.encode('<p>shell</p>')),
        );
      }
      return WebResourceResponse(
        contentType: 'audio/mpeg',
        statusCode: 206,
        reasonPhrase: 'Partial Content',
        headers: const <String, String>{
          'Access-Control-Allow-Origin': '*',
          'Content-Range': 'bytes 2-3/10',
          'Accept-Ranges': 'bytes',
        },
        data: Uint8List.fromList(<int>[2, 3]),
      );
    });
    final String prefix = route.origin.mediaPrefix;
    expect(prefix, startsWith('http://127.0.0.1:'));

    final shell = await get(prefix);
    expect(shell.status, 200);
    expect(utf8.decode(shell.body), '<p>shell</p>');
    expect(shell.headers['content-type'], 'text/html; charset=utf-8');
    expect(shell.headers['cache-control'], 'no-store');
    expect(calls.last.url, Uri.parse('https://srs.local/media/'));

    final media = await get(
      '${prefix}a%20b.mp3?v=1',
      headers: <String, String>{'Range': 'bytes=2-3'},
    );
    expect(media.status, 206);
    expect(media.body, <int>[2, 3]);
    expect(media.headers['content-range'], 'bytes 2-3/10');
    // contentEncoding 缺省 utf-8，媒体也不附 charset。
    expect(media.headers['content-type'], 'audio/mpeg');
    expect(media.headers['content-length'], '2');
    // 同源用不着 CORS：处理器回的 Access-Control-* 去掉；每个应答带 nosniff 与 CORP。
    expect(media.headers.containsKey('access-control-allow-origin'), isFalse);
    expect(media.headers['x-content-type-options'], 'nosniff');
    expect(media.headers['cross-origin-resource-policy'], 'same-origin');
    expect(calls.last.url, Uri.parse('https://srs.local/media/a%20b.mp3?v=1'));
    expect(calls.last.headers['range'], 'bytes=2-3');
    expect(srsMediaNameFromUrl(calls.last.url), 'a b.mp3');
  });

  test('卡片脚本拼的原名带裸 % 也能落到同一个媒体名（BUG-5618）', () async {
    final List<Uri> urls = <Uri>[];
    final SrsCardLoopbackRoute route = await server.register((
      Uri url,
      Map<String, String> _,
    ) async {
      urls.add(url);
      return null;
    });
    final int port = await server.port;
    final String token = route.origin.root.split('/').last;
    expect(
      await raw(port, '/$token/media/_100%.png', host: '127.0.0.1:$port'),
      contains('404'),
    );
    expect(srsMediaNameFromUrl(urls.single), '_100%.png');
  });

  test('没有令牌 / 令牌不对 / 注销后：404，处理器一次都没被调', () async {
    int calls = 0;
    final SrsCardLoopbackRoute route = await server.register((
      Uri _,
      Map<String, String> _,
    ) async {
      calls++;
      return WebResourceResponse(data: Uint8List(0));
    });
    final int port = await server.port;
    expect((await get('http://127.0.0.1:$port/')).status, 404);
    expect((await get('http://127.0.0.1:$port/media/')).status, 404);
    expect(
      (await get('http://127.0.0.1:$port/0000000000000000/media/')).status,
      404,
    );
    expect(calls, 0);
    expect((await get(route.origin.mediaPrefix)).status, 200);
    expect(calls, 1);
    route.close();
    expect((await get(route.origin.mediaPrefix)).status, 404);
    expect(calls, 1);
  });

  test('Host 不是 127.0.0.1:<本端口>（DNS 重绑定）：421；只认 GET / HEAD', () async {
    int calls = 0;
    final SrsCardLoopbackRoute route = await server.register((
      Uri _,
      Map<String, String> _,
    ) async {
      calls++;
      return WebResourceResponse(
        contentType: 'text/plain',
        data: Uint8List.fromList(<int>[1, 2, 3]),
      );
    });
    final int port = await server.port;
    final String path = Uri.parse(route.origin.mediaPrefix).path;
    expect(await raw(port, path, host: 'evil.example:$port'), contains('421'));
    expect(await raw(port, path, host: 'localhost:$port'), contains('421'));
    expect(await raw(port, path, host: '127.0.0.1:1'), contains('421'));
    expect(calls, 0);
    final post = await get(route.origin.mediaPrefix, method: 'POST');
    expect(post.status, 405);
    expect(post.headers['allow'], 'GET, HEAD');
    expect(calls, 0);
    final head = await get(route.origin.mediaPrefix, method: 'HEAD');
    expect(head.status, 200);
    expect(head.body, isEmpty);
    expect(head.headers['content-length'], '3');
  });

  test('每个卡面一个 128 位令牌；同一服务、同一端口', () async {
    Future<WebResourceResponse?> none(Uri _, Map<String, String> _) async =>
        null;
    final SrsCardLoopbackRoute a = await server.register(none);
    final SrsCardLoopbackRoute b = await server.register(none);
    final String ta = a.origin.root.split('/').last;
    final String tb = b.origin.root.split('/').last;
    expect(ta, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(ta, isNot(tb));
    expect(Uri.parse(a.origin.root).port, Uri.parse(b.origin.root).port);
    expect(server.newestMediaPrefix, b.origin.mediaPrefix);
    b.close();
    expect(server.newestMediaPrefix, a.origin.mediaPrefix);
    a.close();
    expect(server.newestMediaPrefix, isNull);
  });

  test('处理器抛错：500，错误交给 onError', () async {
    final SrsCardLoopbackRoute route = await server.register((
      Uri _,
      Map<String, String> _,
    ) async {
      throw StateError('boom');
    });
    expect((await get(route.origin.mediaPrefix)).status, 500);
    expect(errors.single, isA<StateError>());
  });

  test('端口记下来，下次启动先用同一个（模板的 localStorage 按源存）；被占就换', () async {
    Future<WebResourceResponse?> none(Uri _, Map<String, String> _) async =>
        null;
    await server.register(none);
    final int first = await server.port;
    expect(File('${tmp.path}/port').readAsStringSync(), '$first');
    await server.close();

    final SrsCardLoopbackServer again = SrsCardLoopbackServer(
      portFile: () async => File('${tmp.path}/port'),
    );
    await again.register(none);
    expect(await again.port, first);

    // 同一端口被占着（again 还开着）：第三个换端口并记下新的。
    final SrsCardLoopbackServer third = SrsCardLoopbackServer(
      portFile: () async => File('${tmp.path}/port'),
    );
    await third.register(none);
    final int other = await third.port;
    expect(other, isNot(first));
    expect(File('${tmp.path}/port').readAsStringSync(), '$other');
    await again.close();
    await third.close();
  });
}
