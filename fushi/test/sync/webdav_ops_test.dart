import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/webdav_ops.dart';

void main() {
  group('WebDavOps.resolveHref cross-origin check includes the port', () {
    test('rejects an absolute href that drops the non-standard port', () {
      // Server on :8080 but PROPFIND returned a default-port (implicit :80)
      // absolute href — must NOT be accepted as same-origin (HBK-AUDIT-160).
      expect(
        () => WebDavOps.resolveHref(
          'http://nas.local/dav/file',
          'http://nas.local:8080/dav',
        ),
        throwsA(isA<SyncBackendError>()),
      );
    });

    test('accepts an absolute href on the same host+scheme+port', () {
      expect(
        WebDavOps.resolveHref(
          'http://nas.local:8080/dav/file',
          'http://nas.local:8080/dav',
        ),
        'http://nas.local:8080/dav/file',
      );
    });

    test('rejects a different host (existing behavior)', () {
      expect(
        () => WebDavOps.resolveHref(
          'http://evil.example/dav/file',
          'http://nas.local:8080/dav',
        ),
        throwsA(isA<SyncBackendError>()),
      );
    });

    test('reconstructs a relative href preserving the non-standard port', () {
      expect(
        WebDavOps.resolveHref('/dav/file', 'http://nas.local:8080/dav'),
        'http://nas.local:8080/dav/file',
      );
    });
  });

  // 崩溃分诊 n1i0ET11Ea：互联 host 走 IPv6 地址时，PROPFIND 返回的相对 href 被拼成
  // `https://fd4d:…:38765/fushi-data/…`（`Uri.host` 不带方括号），下一跳
  // `buildRequest` 的 Uri.parse 抛 `FormatException: Invalid port`，SRS 同步每轮失败。
  group('WebDavOps.resolveHref keeps IPv6 literals bracketed', () {
    const String base = 'https://[fd4d:ccc8:863b:4e38::3907]:38765';

    test('relative href on a non-default port stays parseable', () {
      final String url = WebDavOps.resolveHref(
        '/fushi-data/fushi-srs/',
        '$base/fushi-data/',
      );
      expect(url, '$base/fushi-data/fushi-srs/');
      final Uri parsed = Uri.parse(url);
      expect(parsed.host, 'fd4d:ccc8:863b:4e38::3907');
      expect(parsed.port, 38765);
      expect(parsed.path, '/fushi-data/fushi-srs/');
    });

    test('relative href on the default port omits the port', () {
      expect(
        WebDavOps.resolveHref('/dav/file', 'https://[fd4d::1]/dav'),
        'https://[fd4d::1]/dav/file',
      );
    });

    test('absolute same-origin IPv6 href is accepted as-is', () {
      expect(
        WebDavOps.resolveHref('$base/fushi-data/x', '$base/fushi-data/'),
        '$base/fushi-data/x',
      );
    });
  });

  group('BUG-1693 连接类失败通知（互联故障切换的失效信号）', () {
    test('拒连（SocketException）触发 onConnectivityError 并原样 rethrow', () async {
      // 绑定后立即关掉的端口：connect 必被拒，稳定复现 SocketException。
      final ServerSocket socket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int deadPort = socket.port;
      await socket.close();

      bool notified = false;
      final WebDavOps ops = WebDavOps(
        baseUrl: 'http://127.0.0.1:$deadPort/dav',
        username: 'u',
        password: 'p',
        connectionTimeout: const Duration(seconds: 5),
        onConnectivityError: () => notified = true,
      );
      try {
        await expectLater(
          () => ops.collectionExists('http://127.0.0.1:$deadPort/dav/'),
          throwsA(isA<SocketException>()),
        );
        expect(
          notified,
          isTrue,
          reason:
              '连接类失败必须通知回调（互联据此复位已解析会话，'
              '下一次操作重探候选地址）',
        );
      } finally {
        ops.close(force: true);
      }
    });
  });

  test('movePath：地址含中日文目录时 Destination 头按 URI 编码', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final List<String> seen = <String>[];
    server.listen((HttpRequest request) {
      seen
        ..add('${request.uri}')
        ..add(request.headers.value('destination')!);
      request.response
        ..statusCode = HttpStatus.created
        ..close();
    });
    final String base = 'http://127.0.0.1:${server.port}/同期';
    await WebDavOps(
      baseUrl: base,
      username: 'u',
      password: 'p',
    ).movePath('$base/hibiki-data/', '$base/fushi%20data/');
    expect(seen, <String>[
      '/%E5%90%8C%E6%9C%9F/hibiki-data/',
      'http://127.0.0.1:${server.port}/%E5%90%8C%E6%9C%9F/fushi%20data/',
    ]);
  });
}
