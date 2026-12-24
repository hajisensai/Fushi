// BUG-6387：Linux（WPE WebKit）内嵌网页要像其它平台一样上报 HTTP 错误。
//
// 不起 AppModel、不出网：本地 HttpServer 出 200 / 404 / 500，断言
//   ① 主文档 404 → onReceivedHttpError 一次（主框架、状态码、响应头），正文照常加载完；
//   ② 200 页面里的 iframe 500 → 上报为非主框架；
//   ③ 200 页面不上报；
//   ④ 站点验证页遇到站点自己的 500 不把错误页当成放行，换成正常页后自己关掉。
//
// Docker: bash tool/linux/itest_in_docker.sh integration_test/linux_webview_http_error_itest.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/cookie/cloudflare_challenge_page.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

typedef _HttpError = ({
  String path,
  int? status,
  bool? mainFrame,
  Map<String, String>? headers,
});

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  late HttpServer server;
  int statusOfSite = 500;

  setUp(() async {
    statusOfSite = 500;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest request) async {
      final HttpResponse response = request.response
        ..headers.contentType = ContentType.html
        ..headers.set('x-probe', 'yes');
      switch (request.uri.path) {
        case '/missing':
          response.statusCode = 404;
          response.write('<p>missing</p>');
        case '/frame':
          response.write('<p>frame</p><iframe src="/broken"></iframe>');
        case '/broken':
          response.statusCode = 500;
          response.write('<p>broken</p>');
        case '/site':
          response.statusCode = statusOfSite;
          response.write('<p>site</p>');
        default:
          response.write('<p>ok</p>');
      }
      await response.close();
    });
  });
  tearDown(() => server.close(force: true));

  Uri at(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<bool> pumpUntil(
    WidgetTester tester,
    bool Function() done, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final DateTime end = DateTime.now().add(timeout);
    while (!done() && DateTime.now().isBefore(end)) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return done();
  }

  testWidgets('HTTP errors reach Dart with frame, status and headers', (
    WidgetTester tester,
  ) async {
    if (!Platform.isLinux) return markTestSkipped('Linux-only native back-end');

    Future<List<_HttpError>> load(String path) async {
      final List<_HttpError> errors = <_HttpError>[];
      bool stopped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: InAppWebView(
            key: ValueKey<String>(path),
            initialUrlRequest: URLRequest(url: WebUri.uri(at(path))),
            onLoadStop: (_, __) => stopped = true,
            onReceivedHttpError:
                (_, WebResourceRequest request, WebResourceResponse response) =>
                    errors.add((
                      path: request.url.path,
                      status: response.statusCode,
                      mainFrame: request.isForMainFrame,
                      headers: response.headers,
                    )),
          ),
        ),
      );
      expect(await pumpUntil(tester, () => stopped), isTrue, reason: path);
      return errors;
    }

    final _HttpError missing = (await load('/missing')).single;
    expect(missing.path, '/missing');
    expect(missing.status, 404);
    expect(missing.mainFrame, isTrue);
    expect(
      missing.headers?.map(
        (String k, String v) => MapEntry<String, String>(k.toLowerCase(), v),
      ),
      containsPair('x-probe', 'yes'),
    );

    final _HttpError broken = (await load('/frame')).single;
    expect(broken.path, '/broken');
    expect(broken.status, 500);
    expect(broken.mainFrame, isFalse);

    expect(await load('/ok'), isEmpty);
  });

  testWidgets('the verification page does not take a site error for a pass', (
    WidgetTester tester,
  ) async {
    if (!Platform.isLinux) return markTestSkipped('Linux-only native back-end');

    final Directory temp = Directory.systemTemp.createTempSync('http_error');
    addTearDown(() => temp.deleteSync(recursive: true));
    final MangaCookieJar jar = MangaCookieJar(File('${temp.path}/jar.json'));
    final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();

    Future<bool? Function()> open() async {
      bool? result;
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const SizedBox.expand()),
      );
      unawaited(
        navigator.currentState!
            .push<bool>(
              MaterialPageRoute<bool>(
                builder: (_) => CloudflareChallengePage(
                  challengeUrl: at('/site'),
                  jar: jar,
                  pollInterval: const Duration(milliseconds: 200),
                ),
              ),
            )
            .then((bool? value) => result = value ?? false),
      );
      return () => result;
    }

    final bool? Function() onError = await open();
    await pumpUntil(
      tester,
      () => onError() != null,
      timeout: const Duration(seconds: 6),
    );
    expect(onError(), isNull, reason: '站点的 500 页被当成了放行');
    navigator.currentState!.pop(false);
    await pumpUntil(tester, () => onError() != null);

    statusOfSite = 200;
    final bool? Function() onPage = await open();
    await pumpUntil(tester, () => onPage() != null);
    expect(onPage(), isTrue);
  });
}
