import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/public_media_relay.dart';

/// BUG-6446：对端随 `/api/mine` 给的音轨地址只经这条一次性中继交给 ffmpeg。
void main() {
  late HttpServer upstream;
  late HttpClient ffmpeg;
  late List<HttpRequest> seen;
  late void Function(HttpRequest request) answer;

  final Uint8List track = Uint8List.fromList(<int>[
    0, 0, 0, 24, ...ascii.encode('ftypiso5'), //
    ...List<int>.generate(4096, (int i) => i & 0xff),
  ]);

  setUp(() async {
    // flutter_test 默认把 HttpClient 换成恒 400 的假件；这里要真连回环。
    HttpOverrides.global = null;
    seen = <HttpRequest>[];
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    answer = (HttpRequest request) {
      final String? range = request.headers.value('range');
      final int start = range == null
          ? 0
          : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      request.response
        ..statusCode = range == null ? 200 : 206
        ..contentLength = track.length - start
        ..headers.set('content-range', 'bytes $start-/${track.length}')
        ..add(track.sublist(start))
        ..close();
    };
    upstream.listen((HttpRequest request) {
      seen.add(request);
      answer(request);
    });
    ffmpeg = HttpClient();
    addTearDown(() async {
      ffmpeg.close(force: true);
      await upstream.close(force: true);
    });
  });

  Uri upstreamUri(String path) =>
      Uri.parse('http://127.0.0.1:${upstream.port}$path');

  Future<(int, List<int>, HttpHeaders)> get(String url, {String? range}) async {
    final HttpClientRequest request = await ffmpeg.getUrl(Uri.parse(url));
    request.headers.set('user-agent', 'ffmpeg-ua');
    if (range != null) request.headers.set('range', range);
    final HttpClientResponse response = await request.close();
    final BytesBuilder body = BytesBuilder();
    await response.forEach(body.add);
    return (response.statusCode, body.takeBytes(), response.headers);
  }

  Future<PublicMediaRelay> plain(Uri target) async {
    final PublicMediaRelay relay = await PublicMediaRelay.openWithClient(
      HttpClient(),
      target,
      const <String, String>{'Referer': 'https://www.bilibili.com/'},
    );
    addTearDown(relay.close);
    return relay;
  }

  test('区间、UA 与防盗链头原样带到上游，字节原样回来', () async {
    final PublicMediaRelay relay = await plain(upstreamUri('/a.m4s'));
    final (int status, List<int> body, _) = await get(relay.url);
    expect(status, 200);
    expect(body, track);

    final (int part, List<int> tail, HttpHeaders headers) = await get(
      relay.url,
      range: 'bytes=100-',
    );
    expect(part, 206);
    expect(tail, track.sublist(100));
    expect(headers.value('content-range'), startsWith('bytes 100-'));
    expect(seen.last.headers.value('range'), 'bytes=100-');
    expect(seen.last.headers.value('referer'), 'https://www.bilibili.com/');
    expect(seen.last.headers.value('user-agent'), 'ffmpeg-ua');
  });

  test('内容像播放列表 / 拼接清单：不转交，ffmpeg 打不开里面的内网地址', () async {
    for (final String playlist in <String>[
      '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\nhttp://192.168.1.1/\n',
      "ffconcat version 1.0\nfile '/home/me/private.m4a'\n",
      '<MPD><BaseURL>http://192.168.1.1/</BaseURL></MPD>',
      'x',
      '',
    ]) {
      answer = (HttpRequest request) => request.response
        ..write(playlist)
        ..close();
      final PublicMediaRelay relay = await plain(upstreamUri('/a.m4s'));
      final (int status, List<int> body, _) = await get(
        relay.url,
        range: 'bytes=0-',
      );
      expect(status, 502, reason: playlist);
      expect(utf8.decode(body), isEmpty);
    }
  });

  test('没有口令的本机请求拿不到内容；关掉之后端口不再应答', () async {
    final PublicMediaRelay relay = await plain(upstreamUri('/a.m4s'));
    final Uri url = Uri.parse(relay.url);
    expect((await get('${url.origin}/x/audio.m4s')).$1, 404);
    expect(seen, isEmpty);
    await relay.close();
    // 新连接被拒是 SocketException，复用中的旧连接被掐是 HttpException。
    await expectLater(get('$url'), throwsA(isA<IOException>()));
  });

  test('字面量内网 / 非 http 地址：起中继时就拒', () async {
    for (final String target in <String>[
      'http://127.0.0.1:${upstream.port}/x',
      'http://[::ffff:192.168.1.1]/x',
      'file:///home/me/private.m4a',
    ]) {
      await expectLater(
        () =>
            PublicMediaRelay.open(Uri.parse(target), const <String, String>{}),
        throwsA(isA<SocketException>()),
        reason: target,
      );
    }
    expect(seen, isEmpty);
  });

  test('域名解析到内网（含前一次还是公网的 DNS 重绑定）：建连时拒，上游零请求', () async {
    final PublicMediaRelay relay = await PublicMediaRelay.open(
      Uri.parse('http://cdn.example:${upstream.port}/a.m4s'),
      const <String, String>{},
      resolveHost: (String host) async => <InternetAddress>[
        InternetAddress.loopbackIPv4,
      ],
      proxyDirective: (Uri _) => 'DIRECT',
    );
    addTearDown(relay.close);
    expect((await get(relay.url, range: 'bytes=0-')).$1, 502);
    expect(seen, isEmpty);
  });

  test('公网地址重定向到内网：跟过去的那一跳照样拒', () async {
    // 假代理扮演「公网上的服务器」：收下 CONNECT <公网 IP> 后回一个指到内网的重定向。
    final ServerSocket proxy = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(proxy.close);
    final List<String> connects = <String>[];
    proxy.listen((Socket socket) {
      bool tunnelled = false;
      socket.listen((List<int> data) {
        if (!tunnelled) {
          tunnelled = true;
          connects.add(ascii.decode(data).split('\r\n').first);
          socket.write('HTTP/1.1 200 OK\r\n\r\n');
          return;
        }
        socket
          ..write(
            'HTTP/1.1 302 Found\r\ncontent-length: 0\r\n'
            'location: ${upstreamUri('/internal')}\r\n\r\n',
          )
          ..close();
      }, onError: (Object _) {});
    });
    final PublicMediaRelay relay = await PublicMediaRelay.open(
      Uri.parse('http://cdn.example/a.m4s'),
      const <String, String>{},
      resolveHost: (String host) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      proxyDirective: (Uri _) => 'PROXY 127.0.0.1:${proxy.port}',
    );
    addTearDown(relay.close);
    expect((await get(relay.url)).$1, 502);
    expect(connects, <String>['CONNECT 93.184.216.34:80 HTTP/1.1']);
    expect(seen, isEmpty);
  });
}
