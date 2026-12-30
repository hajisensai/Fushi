/// 浏览器扩展连着 app（[FushiApiServer]）时的词典图片端点 `GET|HEAD /api/media/dictionary`：
/// 字节与 MIME、`ink` 重涂、404 / 405、鉴权（原密钥与派生 key）、不设密钥时的来源限制。
/// 正文与 FushiSyncServer 共用 `RemoteLookupRoutes.dictionaryMedia`（那边的契约见
/// fushi_sync_server_dictionary_media_test.dart）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/fushi_api_server.dart';
import 'package:fushi/src/sync/fushi_api_server_manager.dart';
import 'package:fushi/src/sync/yomitan_tokenize_adapter.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart'
    show dictionaryMediaKeyFor, kDictionaryMediaKeyScheme;

class _NoLookup implements FushiRemoteLookupService {
  @override
  Future<LookupOutcome> lookup(LookupQuery query) async =>
      LookupOutcome.ofResult(null);

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async =>
      null;
}

Future<List<List<TokenizedSegment>>> _noTokens(List<String> texts) async =>
    <List<TokenizedSegment>>[
      for (final String _ in texts) const <TokenizedSegment>[],
    ];

typedef _Reply = ({int status, HttpHeaders headers, List<int> body});

const String _key = 'k123';
const String _dict = '絵でわかる 日本語';

/// 1×1 的真 PNG。
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwAD'
  'hgGAWjR9awAAAABJRU5ErkJggg==',
);
const String _svg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">'
    '<path d="M0 0h10v10z"/></svg>';

void main() {
  final Map<(String, String), Uint8List> media = <(String, String), Uint8List>{
    (_dict, 'img/落ちる.png'): _png,
    (_dict, 'gaiji/a.svg'): utf8.encode(_svg),
    (_dict, 'page/evil.html'): utf8.encode('<script>alert(1)</script>'),
    (_dict, 'style/dict.css'): utf8.encode('b { color: red }'),
  };
  final List<(String, String)> asked = <(String, String)>[];

  Future<Uint8List?> provider(String dictionary, String path) async {
    asked.add((dictionary, path));
    return media[(dictionary, path)];
  }

  setUp(asked.clear);

  Future<int> startServer({
    String? apiKey = _key,
    bool withMedia = true,
  }) async {
    final FushiApiServer server = FushiApiServer(
      port: 0,
      lookupService: _NoLookup(),
      tokenizer: _noTokens,
      dictionaryMediaProvider: withMedia ? provider : null,
      apiKey: apiKey,
    );
    await server.start();
    addTearDown(server.stop);
    return server.port;
  }

  Future<_Reply> send(
    int port, {
    String method = 'GET',
    String endpoint = '/api/media/dictionary',
    String dictionary = _dict,
    String path = 'img/落ちる.png',
    String? token,
    String? ink,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final HttpClient client = HttpClient()..findProxy = (Uri _) => 'DIRECT';
    try {
      // 与扩展 vendor/dict-media.js 同形：每个值 encodeURIComponent 后拼 query。
      final String query = <String>[
        'dictionary=${Uri.encodeComponent(dictionary)}',
        'path=${Uri.encodeComponent(path)}',
        if (token != null) 'token=${Uri.encodeComponent(token)}',
        if (ink != null) 'ink=$ink',
      ].join('&');
      final HttpClientRequest req = await client.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$endpoint?$query'),
      );
      headers.forEach(req.headers.set);
      final HttpClientResponse res = await req.close();
      return (
        status: res.statusCode,
        headers: res.headers,
        body: <int>[for (final List<int> chunk in await res.toList()) ...chunk],
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> status(int port, {String? token}) async {
    final _Reply reply = await send(
      port,
      method: 'POST',
      endpoint: '/api/extension/status',
      token: token,
    );
    expect(reply.status, 200);
    return jsonDecode(utf8.decode(reply.body)) as Map<String, dynamic>;
  }

  test('扩展的取图流程：status 报 fmk1 → 派生 key 拼进 URL → 拿到原图', () async {
    final int port = await startServer();
    expect(
      (await status(port, token: _key))['dictionaryMediaKey'],
      kDictionaryMediaKeyScheme,
    );
    final _Reply reply = await send(port, token: dictionaryMediaKeyFor(_key));
    expect(reply.status, 200);
    expect(reply.headers.contentType?.mimeType, 'image/png');
    expect(reply.headers.contentLength, _png.length);
    expect(reply.body, _png);
    expect(asked, <(String, String)>[(_dict, 'img/落ちる.png')]);
  });

  test('HEAD 只回头；ink 重涂单色 SVG', () async {
    final int port = await startServer();
    final _Reply head = await send(port, method: 'HEAD', token: _key);
    expect(head.status, 200);
    expect(head.headers.contentType?.mimeType, 'image/png');
    expect(head.headers.contentLength, _png.length);
    expect(head.body, isEmpty);

    final _Reply svg = await send(
      port,
      path: 'gaiji/a.svg',
      token: _key,
      ink: 'E0E0E0',
    );
    expect(svg.status, 200);
    expect(svg.headers.contentType?.mimeType, 'image/svg+xml');
    expect(utf8.decode(svg.body), contains('fill="#e0e0e0"'));
  });

  test('词典里的 SVG / HTML 当网页打开也不能执行脚本：GET / HEAD 都带沙箱 CSP 与 nosniff', () async {
    final int port = await startServer();
    for (final String path in <String>[
      'gaiji/a.svg',
      'page/evil.html',
      'style/dict.css',
      'img/落ちる.png',
    ]) {
      for (final String method in <String>['GET', 'HEAD']) {
        final _Reply reply = await send(
          port,
          method: method,
          path: path,
          token: _key,
        );
        expect(reply.status, 200, reason: '$method $path');
        expect(
          reply.headers.value('x-content-type-options'),
          'nosniff',
          reason: '$method $path',
        );
        final List<String> directives = reply.headers
            .value('content-security-policy')!
            .split(';')
            .map((String d) => d.trim())
            .toList();
        expect(
          directives,
          containsAll(<String>[
            // 整条就是 `sandbox`：后面跟着 allow-scripts 之类的放行就不相等。
            'sandbox',
            "default-src 'none'",
            // 词典 SVG / HTML 自带的内联样式仍然可用。
            "style-src 'unsafe-inline'",
          ]),
          reason: '$method $path',
        );
        expect(
          directives.where((String d) => d.startsWith('script-src')),
          isEmpty,
          reason: '$method $path',
        );
      }
    }
    // nosniff 下样式表只有 MIME 对才会被浏览器采用。
    expect(
      (await send(
        port,
        path: 'style/dict.css',
        token: _key,
      )).headers.contentType?.mimeType,
      'text/css',
    );
  });

  test('没有这张图 / 越级路径 / 空参数 → 404', () async {
    final int port = await startServer();
    for (final (String dictionary, String path) in <(String, String)>[
      (_dict, 'img/missing.png'),
      ('没装的词典', 'img/落ちる.png'),
      (_dict, '../../img/落ちる.png'),
      (_dict, '/etc/passwd'),
      (_dict, ''),
      ('', 'img/落ちる.png'),
    ]) {
      expect(
        (await send(
          port,
          dictionary: dictionary,
          path: path,
          token: _key,
        )).status,
        404,
        reason: '$dictionary / $path',
      );
    }
  });

  test('没带密钥 / 密钥不对 / 别的密钥派生的 key → 401，不去取图', () async {
    final int port = await startServer();
    for (final String? token in <String?>[
      null,
      '',
      'wrong',
      'fmk1.',
      dictionaryMediaKeyFor('wrong'),
    ]) {
      expect((await send(port, token: token)).status, 401, reason: '$token');
    }
    expect(asked, isEmpty);
  });

  test('派生 key 只换得到取图的 GET / HEAD：别的端点与方法都是 401', () async {
    final int port = await startServer();
    final String scoped = dictionaryMediaKeyFor(_key);
    expect((await send(port, method: 'HEAD', token: scoped)).status, 200);
    expect((await send(port, method: 'POST', token: scoped)).status, 401);
    for (final String endpoint in <String>[
      '/api/extension/status',
      '/api/lookup/dictionary',
      '/api/mine',
    ]) {
      expect(
        (await send(
          port,
          method: 'POST',
          endpoint: endpoint,
          token: scoped,
        )).status,
        401,
        reason: endpoint,
      );
    }
    expect(
      (await send(
        port,
        endpoint: '/api/extension/fonts/file',
        token: scoped,
      )).status,
      401,
    );
  });

  test('POST → 405', () async {
    final int port = await startServer();
    expect((await send(port, method: 'POST', token: _key)).status, 405);
  });

  test('设了密钥：网页里的扩展脚本跨源读得到字节', () async {
    final int port = await startServer();
    final _Reply reply = await send(
      port,
      token: dictionaryMediaKeyFor(_key),
      headers: <String, String>{'origin': 'https://example.com'},
    );
    expect(reply.status, 200);
    expect(
      reply.headers.value('access-control-allow-origin'),
      'https://example.com',
    );
  });

  test('没设密钥：本机照常取图，外部网页的跨源读取不放行', () async {
    final int port = await startServer(apiKey: null);
    // 扩展此时由空密钥派生 key，照样拿得到图。
    final _Reply image = await send(port, token: dictionaryMediaKeyFor(''));
    expect(image.status, 200);
    expect(image.body, _png);

    final _Reply site = await send(
      port,
      headers: <String, String>{'origin': 'https://example.com'},
    );
    expect(site.headers.value('access-control-allow-origin'), isNull);
    final _Reply extension = await send(
      port,
      headers: <String, String>{'origin': 'chrome-extension://abc'},
    );
    expect(
      extension.headers.value('access-control-allow-origin'),
      'chrome-extension://abc',
    );
  });

  test('没接供给器：404，status 也不报能力位', () async {
    final int port = await startServer(withMedia: false);
    expect((await send(port, token: _key)).status, 404);
    expect(
      (await status(port, token: _key)).containsKey('dictionaryMediaKey'),
      isFalse,
    );
  });

  test('FushiApiServerManager 把供给器透传给 server', () async {
    final FushiApiServerManager manager = FushiApiServerManager(
      lookupService: _NoLookup(),
      tokenizer: _noTokens,
      dictionaryMediaProvider: provider,
    );
    await manager.start(port: 0, apiKey: _key);
    addTearDown(manager.stop);
    expect((await send(manager.port!, token: _key)).body, _png);
  });
}
