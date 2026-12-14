import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/fushi_api_access_policy.dart';
import 'package:fushi/src/sync/fushi_api_cors.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/sync/yomitan_tokenize_adapter.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';

class _NoLookup implements FushiRemoteLookupService {
  @override
  Future<LookupOutcome> lookup(LookupQuery query) async =>
      LookupOutcome.ofResult(null);

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async =>
      null;
}

typedef _Reply = ({int status, HttpHeaders headers});

/// 按浏览器的样子发一次请求（带 Origin；预检带 Access-Control-Request-*）。
Future<_Reply> _send(
  int port,
  String method,
  String path, {
  required String origin,
  Map<String, String> headers = const <String, String>{},
  String? body,
}) async {
  final HttpClient client = HttpClient()..findProxy = (Uri _) => 'DIRECT';
  try {
    final HttpClientRequest req = await client.open(
      method,
      InternetAddress.loopbackIPv4.address,
      port,
      path,
    );
    req.headers.set('origin', origin);
    headers.forEach(req.headers.set);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(body);
    }
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    return (status: res.statusCode, headers: res.headers);
  } finally {
    client.close(force: true);
  }
}

Map<String, String> _preflight({String requestHeaders = ''}) =>
    <String, String>{
      'access-control-request-method': 'POST',
      if (requestHeaders.isNotEmpty)
        'access-control-request-headers': requestHeaders,
      'access-control-request-private-network': 'true',
    };

void main() {
  FushiApiServer? server;

  tearDown(() async {
    await server?.stop();
    server = null;
  });

  Future<int> start({String? apiKey}) async {
    final FushiApiServer s = FushiApiServer(
      port: 0,
      lookupService: _NoLookup(),
      tokenizer: (List<String> ts) async => <List<TokenizedSegment>>[
        for (final String t in ts) <TokenizedSegment>[(text: t, reading: '')],
      ],
      apiKey: apiKey,
      accessPolicy: FushiApiAccessPolicy.localOnly,
    );
    await s.start();
    server = s;
    return s.port;
  }

  group('没设密钥', () {
    test('本机页面的预检放行，并同意私有网络访问', () async {
      final int port = await start();
      final _Reply r = await _send(
        port,
        'OPTIONS',
        '/serverVersion',
        origin: 'http://localhost:5173',
        headers: _preflight(requestHeaders: 'content-type'),
      );
      expect(r.status, 204);
      expect(
        r.headers.value('access-control-allow-origin'),
        'http://localhost:5173',
      );
      expect(r.headers.value('access-control-allow-headers'), 'content-type');
      expect(r.headers.value('access-control-allow-private-network'), 'true');
    });

    test('本机页面的 POST 响应带 Allow-Origin，页面读得到结果', () async {
      final int port = await start();
      final _Reply r = await _send(
        port,
        'POST',
        '/serverVersion',
        origin: 'http://127.0.0.1:8080',
        body: '{}',
      );
      expect(r.status, 200);
      expect(
        r.headers.value('access-control-allow-origin'),
        'http://127.0.0.1:8080',
      );
      expect(
        r.headers.value('access-control-expose-headers'),
        kFushiApiCorsExposeHeaders,
      );
    });

    test('外部网站：预检 403、响应不带 Allow-Origin', () async {
      final int port = await start();
      final _Reply pre = await _send(
        port,
        'OPTIONS',
        '/api/mine',
        origin: 'https://evil.example',
        headers: _preflight(requestHeaders: 'content-type'),
      );
      expect(pre.status, 403);
      expect(pre.headers.value('access-control-allow-origin'), isNull);

      final _Reply post = await _send(
        port,
        'POST',
        '/serverVersion',
        origin: 'https://evil.example',
        body: '{}',
      );
      expect(post.headers.value('access-control-allow-origin'), isNull);
    });

    test('Origin: null（沙箱 iframe 可伪造）不放行', () async {
      final int port = await start();
      final _Reply pre = await _send(
        port,
        'OPTIONS',
        '/serverVersion',
        origin: 'null',
        headers: _preflight(),
      );
      expect(pre.status, 403);
    });
  });

  group('设了密钥', () {
    test('任意网站的带 Authorization 预检回 204 而不是 401', () async {
      final int port = await start(apiKey: 'k1');
      final _Reply r = await _send(
        port,
        'OPTIONS',
        '/api/lookup/dictionary',
        origin: 'https://reader.example',
        headers: _preflight(requestHeaders: 'authorization,content-type'),
      );
      expect(r.status, 204);
      expect(
        r.headers.value('access-control-allow-origin'),
        'https://reader.example',
      );
      expect(
        r.headers.value('access-control-allow-headers'),
        'authorization,content-type',
      );
    });

    test('带对密钥 200、没带 401，两者页面都读得到', () async {
      final int port = await start(apiKey: 'k1');
      final _Reply ok = await _send(
        port,
        'POST',
        '/serverVersion',
        origin: 'https://reader.example',
        headers: <String, String>{'authorization': 'Bearer k1'},
        body: '{}',
      );
      expect(ok.status, 200);
      expect(
        ok.headers.value('access-control-allow-origin'),
        'https://reader.example',
      );

      final _Reply denied = await _send(
        port,
        'POST',
        '/serverVersion',
        origin: 'https://reader.example',
        body: '{}',
      );
      expect(denied.status, 401);
      expect(
        denied.headers.value('access-control-allow-origin'),
        'https://reader.example',
      );
    });
  });

  test('判据：扩展 origin 无密钥也放行', () {
    expect(
      fushiApiCorsOriginAllowed(
        'chrome-extension://abcdef',
        keyConfigured: false,
      ),
      isTrue,
    );
    expect(
      fushiApiCorsOriginAllowed('https://a.example', keyConfigured: false),
      isFalse,
    );
    expect(
      fushiApiCorsOriginAllowed('https://a.example', keyConfigured: true),
      isTrue,
    );
  });
}
