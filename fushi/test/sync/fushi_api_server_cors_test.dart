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

/// 发一次请求。[origin] 非空 = 按浏览器的样子带 Origin（预检另带
/// Access-Control-Request-*）；null = 不带 Origin 的本机进程。[contentType] 只在有
/// [body] 时生效：null = 不带 Content-Type。
Future<_Reply> _send(
  int port,
  String method,
  String path, {
  required String? origin,
  Map<String, String> headers = const <String, String>{},
  String? body,
  String? contentType = 'application/json',
}) async {
  final HttpClient client = HttpClient()..findProxy = (Uri _) => 'DIRECT';
  try {
    final HttpClientRequest req = await client.open(
      method,
      InternetAddress.loopbackIPv4.address,
      port,
      path,
    );
    if (origin != null) req.headers.set('origin', origin);
    headers.forEach(req.headers.set);
    if (body != null) {
      if (contentType != null) req.headers.set('content-type', contentType);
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
  // 进到 handler 的探针：`/api/extension/status` 命中即回调一次（扩展探活）。
  int handled = 0;

  setUp(() => handled = 0);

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
      onExtensionSeen: () => handled++,
      extensionTestPageProvider: () => '<!doctype html><title>t</title>',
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
      expect(post.status, 403);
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

  // BUG-6160：没设密钥时，外部网站不经预检的「简单请求」也不得进 handler。
  group('没设密钥：外部网站的写请求不进 handler', () {
    const String status = '/api/extension/status';

    Future<void> expectRejected(
      String label, {
      required String? origin,
      Map<String, String> headers = const <String, String>{},
      String? contentType = 'text/plain;charset=UTF-8',
    }) async {
      final int port = await start();
      final _Reply r = await _send(
        port,
        'POST',
        status,
        origin: origin,
        headers: headers,
        body: '{}',
        contentType: contentType,
      );
      expect(r.status, 403, reason: label);
      expect(r.headers.value('access-control-allow-origin'), isNull);
      expect(handled, 0, reason: '$label：请求进了 handler');
    }

    test('text/plain 简单请求（fetch no-cors / sendBeacon）', () async {
      await expectRejected('text/plain', origin: 'https://evil.example');
    });

    test('表单提交（<form method=post>）', () async {
      await expectRejected(
        'form',
        origin: 'https://evil.example',
        contentType: 'application/x-www-form-urlencoded',
        headers: <String, String>{'sec-fetch-site': 'cross-site'},
      );
    });

    test('自称 application/json 也不行（判的是来源，不是 Content-Type）', () async {
      await expectRejected(
        'json',
        origin: 'https://evil.example',
        contentType: 'application/json',
      );
    });

    test('Origin: null（沙箱 iframe / file://）', () async {
      await expectRejected('null origin', origin: 'null');
    });

    test('域名重绑到 127.0.0.1 的外部页面（Origin 是那个域名）', () async {
      await expectRejected(
        'dns rebinding',
        origin: 'http://rebind.evil.example:19633',
        headers: <String, String>{'sec-fetch-site': 'same-origin'},
      );
    });

    test('没带 Origin 但浏览器标了 cross-site / same-site', () async {
      await expectRejected(
        'cross-site',
        origin: null,
        headers: <String, String>{'sec-fetch-site': 'cross-site'},
      );
      await server?.stop();
      await expectRejected(
        'same-site',
        origin: null,
        headers: <String, String>{'sec-fetch-site': 'same-site'},
      );
    });
  });

  // 受影响客户端清单，逐个钉住不被误伤（没设密钥是它们的默认配置）。
  group('没设密钥：正当客户端照常', () {
    const String status = '/api/extension/status';

    Future<void> expectServed(
      String label, {
      required String? origin,
      Map<String, String> headers = const <String, String>{},
      String? contentType = 'application/json',
    }) async {
      final int port = await start();
      final _Reply r = await _send(
        port,
        'POST',
        status,
        origin: origin,
        headers: headers,
        body: '{}',
        contentType: contentType,
      );
      expect(r.status, 200, reason: label);
      expect(handled, 1, reason: '$label：请求没进 handler');
      await server?.stop();
      server = null;
      handled = 0;
    }

    test('Fushi 浏览器扩展（后台 service worker 发请求）', () async {
      // Chrome / Edge MV3：带主机权限，Sec-Fetch-Site 是 none。
      await expectServed(
        'chrome',
        origin: 'chrome-extension://abcdefghijklmnopabcdefghijklmnop',
        headers: <String, String>{'sec-fetch-site': 'none'},
      );
      // Firefox：扩展请求标 cross-site，Origin 是 moz-extension://<uuid>。
      await expectServed(
        'firefox',
        origin: 'moz-extension://2c127fa4-62b7-4c4a-8f0a-0d0d7a1f2f3a',
        headers: <String, String>{'sec-fetch-site': 'cross-site'},
      );
      await expectServed(
        'safari',
        origin: 'safari-web-extension://A1B2C3D4-0000-1111-2222-333344445555',
      );
    });

    test('yomitan-api 兼容客户端等本机进程（没有 Origin / Sec-Fetch-*）', () async {
      await expectServed('json', origin: null);
      // python requests 的 data= / 手写 socket：Content-Type 各式各样或干脆没有。
      await expectServed('text/plain', origin: null, contentType: 'text/plain');
      await expectServed(
        'form',
        origin: null,
        contentType: 'application/x-www-form-urlencoded',
      );
      await expectServed('no content-type', origin: null, contentType: null);
    });

    test('本机页面（localhost / 127.0.0.1 任意端口）', () async {
      await expectServed(
        'localhost',
        origin: 'http://localhost:5173',
        headers: <String, String>{'sec-fetch-site': 'same-site'},
      );
      await expectServed(
        '127.0.0.1',
        origin: 'http://127.0.0.1:8080',
        contentType: 'text/plain',
      );
    });

    test('用户在地址栏 / 书签直接发起（Sec-Fetch-Site: none，无 Origin）', () async {
      await expectServed(
        'none',
        origin: null,
        headers: <String, String>{'sec-fetch-site': 'none'},
      );
    });

    test('GET 只读端点不受写请求门影响（外部页面里扩展播放音频、点链接开「试一试」页）', () async {
      final int port = await start();
      final _Reply page = await _send(
        port,
        'GET',
        '/onboarding/extension-test',
        origin: null,
        headers: <String, String>{
          'sec-fetch-site': 'cross-site',
          'sec-fetch-mode': 'navigate',
        },
      );
      expect(page.status, 200);
      // 音频文件：过了来源层、由 id 门回 404（没有这个 id），不是 403。
      final _Reply audio = await _send(
        port,
        'GET',
        '/api/lookup/audio/file?id=nope',
        origin: null,
        headers: <String, String>{'sec-fetch-site': 'cross-site'},
      );
      expect(audio.status, 404);
      final _Reply corsGet = await _send(
        port,
        'GET',
        '/api/lookup/audio/file?id=nope',
        origin: 'https://reader.example',
      );
      expect(corsGet.status, 404);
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

  test('设了密钥：外部网站带对密钥的写请求照常（鉴权是防线）', () async {
    final int port = await start(apiKey: 'k1');
    final _Reply r = await _send(
      port,
      'POST',
      '/api/extension/status',
      origin: 'https://reader.example',
      headers: <String, String>{
        'authorization': 'Bearer k1',
        'sec-fetch-site': 'cross-site',
      },
      body: '{}',
    );
    expect(r.status, 200);
    expect(handled, 1);
  });

  test('写请求判据', () {
    bool allowed(String? origin, String? site, {bool key = false}) =>
        fushiApiWriteRequestAllowed(
          origin: origin,
          secFetchSite: site,
          keyConfigured: key,
        );
    expect(allowed(null, null), isTrue);
    expect(allowed(null, 'none'), isTrue);
    expect(allowed(null, 'same-origin'), isTrue);
    expect(allowed(null, 'cross-site'), isFalse);
    expect(allowed(null, 'Cross-Site'), isFalse);
    expect(allowed(null, 'same-site'), isFalse);
    expect(allowed('https://a.example', 'same-origin'), isFalse);
    expect(allowed('null', null), isFalse);
    expect(allowed('chrome-extension://abcdef', 'cross-site'), isTrue);
    expect(allowed('http://localhost:3000', 'cross-site'), isTrue);
    expect(allowed('https://a.example', 'cross-site', key: true), isTrue);
    expect(fushiApiIsWriteMethod('post'), isTrue);
    expect(fushiApiIsWriteMethod('DELETE'), isTrue);
    expect(fushiApiIsWriteMethod('GET'), isFalse);
    expect(fushiApiIsWriteMethod('HEAD'), isFalse);
    expect(fushiApiIsWriteMethod('OPTIONS'), isFalse);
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
