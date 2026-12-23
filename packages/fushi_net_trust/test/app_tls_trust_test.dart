// BUG-5994：随包信任根的行为测试。
//
// 用本地 TLS 服务器复现用户机器的情形：服务器证书链是「叶子 → 中间 CA → 测试根」，测试根
// 不在任何系统存储里（fixtures 由 openssl 生成，有效期一百年）。客户端上下文一律
// `withTrustedRoots: false`，信任集合完全由测试决定，不受跑测试那台机器的证书存储影响。
import 'dart:io';
import 'dart:isolate';

import 'package:fushi_net_trust/fushi_net_trust.dart';
import 'package:test/test.dart';

final String? _macOsSkip = Platform.isMacOS
    ? 'BUG-6408：macOS 上追加的信任根不生效'
    : null;

String _fixture(String name) => File('test/fixtures/$name').readAsStringSync();

/// 起一个用测试链的 HTTPS 服务器，对任何请求回 200 `ok`。
Future<HttpServer> _startServer() async {
  final SecurityContext serverContext = SecurityContext()
    ..useCertificateChainBytes(_fixture('server_chain.pem').codeUnits)
    ..usePrivateKeyBytes(_fixture('leaf_key.pem').codeUnits);
  final HttpServer server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    serverContext,
  );
  server.listen((HttpRequest req) {
    req.response
      ..statusCode = HttpStatus.ok
      ..write('ok');
    req.response.close();
  });
  return server;
}

/// 用 [context] 建 client 请求 [server]，返回状态码；握手失败原样抛。
Future<int> _get(HttpServer server, SecurityContext context) async {
  final HttpClient client = createTrustedHttpClient(context: context);
  try {
    final HttpClientRequest req = await client.getUrl(
      Uri.parse('https://localhost:${server.port}/'),
    );
    final HttpClientResponse resp = await req.close();
    await resp.drain<void>();
    return resp.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  late HttpServer server;

  setUpAll(() async {
    server = await _startServer();
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  test('信任集合里没有链的根：握手失败（用户机器缺 USERTrust ECC 的同一条报错）', () async {
    final SecurityContext context = SecurityContext(withTrustedRoots: false);
    await expectLater(
      _get(server, context),
      throwsA(
        isA<HandshakeException>().having(
          (HandshakeException e) => e.toString(),
          'message',
          contains('CERTIFICATE_VERIFY_FAILED'),
        ),
      ),
    );
  });

  test('追加的根集合（带说明文字的多证书 PEM）里有链的根：握手成功', () async {
    // 形状与 cacert.pem 一样：证书块之间夹着标题与注释行。
    final String bundle =
        '##\n## test bundle\n##\n\n'
        'Fushi Net Trust Test Root\n=========================\n'
        '# Fingerprint (SHA-256): 00\n'
        '${_fixture('root.pem')}\n'
        '$kMozillaRootsPem';
    final SecurityContext context = SecurityContext(withTrustedRoots: false);
    addTrustRootsPem(context, bundle);
    expect(await _get(server, context), HttpStatus.ok);
  }, skip: _macOsSkip);

  test('追加不替换：先有的根（系统存储那一份）在追加 Mozilla 快照后照旧生效', () async {
    final SecurityContext context = SecurityContext(withTrustedRoots: false);
    addTrustRootsPem(context, _fixture('root.pem'));
    addTrustRootsPem(context, kMozillaRootsPem);
    expect(await _get(server, context), HttpStatus.ok);
  }, skip: _macOsSkip);

  test('重复追加同一批根不报错（系统存储本来就含快照里的大部分根）', () {
    final SecurityContext context = SecurityContext(withTrustedRoots: false);
    addTrustRootsPem(context, kMozillaRootsPem);
    expect(() => addTrustRootsPem(context, kMozillaRootsPem), returnsNormally);
  });

  test('默认上下文（系统存储）追加快照不报错，且只追加一次', () {
    // 默认上下文里已有系统根：在 Windows / macOS / Linux CI 上都与快照大量重叠。
    expect(ensureAppTlsTrust, returnsNormally);
    expect(appTlsTrustInstalled, isTrue);
    expect(ensureAppTlsTrust, returnsNormally);
    expect(appTlsTrustInstalled, isTrue);
  });

  test('每个 isolate 各装一份：新 isolate 从未装开始，经唯一构造点建 client 即装好', () async {
    final (bool before, bool after) = await Isolate.run(() {
      final bool before = appTlsTrustInstalled;
      createTrustedHttpClient().close(force: true);
      return (before, appTlsTrustInstalled);
    });
    expect(before, isFalse, reason: '默认上下文是 isolate 级的，新 isolate 不继承');
    expect(after, isTrue, reason: 'createTrustedHttpClient 必须先装本 isolate 的信任根');
  });
}
