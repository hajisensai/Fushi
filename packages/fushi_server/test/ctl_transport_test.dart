import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/ctl/admin_client.dart';
import 'package:test/test.dart';

Future<Uri> _listen(
  Future<void> Function(HttpRequest request) handle, {
  SecurityContext? tls,
}) async {
  final HttpServer server = tls == null
      ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      : await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
  addTearDown(() => server.close(force: true));
  server.listen((HttpRequest request) async {
    await handle(request);
    await request.response.close();
  });
  return Uri(
    scheme: tls == null ? 'http' : 'https',
    host: '127.0.0.1',
    port: server.port,
  );
}

CtlEndpoint _endpoint(Uri uri) =>
    CtlEndpoint(port: uri.port, token: 'app', pid: 1, startedAt: 0);

void main() {
  test('同一 CtlTransport 调用按目标选凭据和路径，保留前缀、转义段和 UTF-8', () async {
    final Uri uri = await _listen((HttpRequest request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(<Object?>[
          request.headers.value(HttpHeaders.authorizationHeader),
          request.method,
          request.uri.path,
          request.uri.queryParameters,
          jsonDecode(await utf8.decodeStream(request)),
        ]),
      );
    });
    final Uri base = uri.replace(path: '/proxy/');
    final CtlTransport app = CtlClient(_endpoint(uri));
    final CtlTransport admin = AdminClient(baseUri: base, token: 'admin');
    final CtlTransport host = AdminClient.interconnect(
      baseUri: base,
      password: '密码',
    );
    addTearDown(app.close);
    addTearDown(admin.close);
    addTearDown(host.close);
    const String path = '/api/admin/host/library/videos/v%2F1';
    const Map<String, String> query = <String, String>{'id': '一 + 二'};
    const Map<String, Object?> body = <String, Object?>{'title': '猫'};
    for (final (CtlTransport transport, String auth, String target) in [
      (app, 'Bearer app', path),
      (admin, 'Bearer admin', '/proxy$path'),
      (
        host,
        'Basic ${base64Encode(utf8.encode('fushi:密码'))}',
        '/proxy/api/library/videos/v%2F1',
      ),
    ]) {
      expect(
        await transport.call('POST', path, query: query, body: body),
        <Object?>[auth, 'POST', target, query, body],
      );
    }
  });

  test('本机拒绝非 JSON，互联保留文本；调用者的 HttpClient 仍可复用', () async {
    final Uri uri = await _listen((HttpRequest request) async {
      request.response.write('plain text');
    });
    final HttpClient http = HttpClient()..findProxy = (Uri _) => 'DIRECT';
    addTearDown(() => http.close(force: true));
    final CtlTransport app = CtlClient(_endpoint(uri), httpClient: http);
    await expectLater(
      app.call('GET', kCtlStatusPath),
      throwsA(
        isA<CtlException>().having(
          (CtlException e) => e.code,
          'code',
          'protocol',
        ),
      ),
    );
    app.close();
    final CtlTransport host = AdminClient.interconnect(
      baseUri: uri,
      password: 'pw',
      httpClient: http,
    );
    addTearDown(host.close);
    expect(await host.call('GET', '/api/admin/downloads'), 'plain text');
  });

  test('旧服务端 401/409、互联拒绝和结构化错误保留短码、消息及原响应', () async {
    final Uri uri = await _listen((HttpRequest request) async {
      final int status = int.parse(request.uri.pathSegments.last);
      request.response.statusCode = status;
      request.response.write(switch (status) {
        401 => 'unauthenticated',
        409 => '{"reason":"locked","message":"busy"}',
        _ => '{"code":"not_ready","message":"wait"}',
      });
    });
    final CtlTransport host = AdminClient.interconnect(
      baseUri: uri,
      password: 'pw',
    );
    addTearDown(host.close);
    for (final (int status, String code, String message, Object body) in [
      (401, 'unauthorized', 'unauthenticated', 'unauthenticated'),
      (
        409,
        'conflict',
        'busy',
        <String, String>{'reason': 'locked', 'message': 'busy'},
      ),
      (
        503,
        'not_ready',
        'wait',
        <String, String>{'code': 'not_ready', 'message': 'wait'},
      ),
    ]) {
      await expectLater(
        host.call('GET', '/api/admin/host/$status'),
        throwsA(
          isA<AdminApiException>()
              .having((AdminApiException e) => e.status, 'status', status)
              .having((CtlException e) => e.code, 'code', code)
              .having((CtlException e) => e.message, 'message', message)
              .having((CtlException e) => e.body, 'body', body),
        ),
      );
    }
    await expectLater(
      host.call('GET', kCtlStatusPath),
      throwsA(
        isA<CtlException>().having((CtlException e) => e.code, 'code', 'usage'),
      ),
    );
  });

  test('互联上传文件与分块都走认证和路径改写，原始字节及额外头不丢', () async {
    final Uri uri = await _listen((HttpRequest request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(<Object?>[
          request.uri.path,
          request.headers.value(HttpHeaders.authorizationHeader),
          request.headers.contentType?.mimeType,
          request.headers.value('x-chunk'),
          request.contentLength,
          await request.expand((List<int> chunk) => chunk).toList(),
        ]),
      );
    });
    final AdminClient host = AdminClient.interconnect(
      baseUri: uri,
      password: 'pw',
    );
    addTearDown(host.close);
    final Directory tmp = await Directory.systemTemp.createTemp(
      'ctl-transport-',
    );
    addTearDown(() => tmp.delete(recursive: true));
    const List<int> bytes = <int>[0, 255, 42];
    final File file = await File('${tmp.path}/upload').writeAsBytes(bytes);
    const String path = '/api/admin/host/jobs/input';
    List<Object?> expected(String? chunk) => <Object?>[
      '/api/jobs/input',
      'Basic ${base64Encode(utf8.encode('fushi:pw'))}',
      'application/octet-stream',
      chunk,
      bytes.length,
      bytes,
    ];
    expect(await host.sendFile('PUT', path, file: file), expected(null));
    expect(
      await host.sendBytes(
        'PUT',
        path,
        bytes: bytes,
        headers: const <String, String>{'x-chunk': '3'},
      ),
      expected('3'),
    );
  });

  test('admin 与互联均验证自签 TLS 指纹，错误指纹不会发出凭据', () async {
    final ({String certificatePem, String privateKeyPem}) cert =
        FushiSelfSignedCertGenerator.generate(
          commonName: 'ctl-test',
          sanIpAddresses: <String>['127.0.0.1'],
        );
    final SecurityContext tls = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(cert.certificatePem))
      ..usePrivateKeyBytes(utf8.encode(cert.privateKeyPem));
    final List<String?> auth = <String?>[];
    final Uri uri = await _listen((HttpRequest request) async {
      auth.add(request.headers.value(HttpHeaders.authorizationHeader));
      request.response.write('true');
    }, tls: tls);
    final String pin = FushiTlsIdentityStore.fingerprintOf(cert.certificatePem);
    final ServerConfig config = ServerConfig.defaults(
      dataDir: Directory.systemTemp.path,
    );
    for (final String fingerprint in <String>[pin, '00' * 32]) {
      final List<CtlTransport> transports = <CtlTransport>[
        await AdminClient.fromConfig(
          config,
          url: '$uri',
          token: 'admin',
          fingerprint: fingerprint,
        ),
        AdminClient.forInterconnect(
          url: '$uri',
          password: 'pw',
          fingerprint: fingerprint,
        ),
      ];
      for (final CtlTransport transport in transports) {
        addTearDown(transport.close);
        final Future<Object?> result = transport.call(
          'GET',
          '/api/admin/downloads',
        );
        if (fingerprint == pin) {
          expect(await result, isTrue);
        } else {
          await expectLater(
            result,
            throwsA(
              isA<CtlException>()
                  .having(
                    (CtlException e) => e.isUnreachable,
                    'unreachable',
                    isTrue,
                  )
                  .having(
                    (CtlException e) => e.message,
                    'message',
                    contains('TLS'),
                  ),
            ),
          );
        }
      }
    }
    expect(auth, <String>[
      'Bearer admin',
      'Basic ${base64Encode(utf8.encode('fushi:pw'))}',
    ]);
  });
}
