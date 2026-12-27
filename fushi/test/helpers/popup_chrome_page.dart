import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 真 headless Chromium 里跑弹窗断言页的公共部分：粘顶、滚动、按需渲染这类排版引擎的行为
/// 假 DOM 验不了。没装浏览器时返回 null，用例自己 skip。
String? findPopupTestChrome() =>
    <String?>[
          Platform.environment['CHROME_EXECUTABLE'],
          r'C:\Program Files\Google\Chrome\Application\chrome.exe',
          r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
          '/usr/bin/google-chrome',
          '/usr/bin/chromium',
          '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
        ]
        .whereType<String>()
        .where((String path) => File(path).existsSync())
        .firstOrNull;

/// `</script>` 不能原样落进内联脚本。
String inlineScript(String source) =>
    source.replaceAll('</script', r'<\/script');

/// 本机 HTTP 发页面，浏览器跑完把断言结果 POST 回来，再关浏览器。
Future<Map<String, dynamic>> runPopupPageInChrome(
  String executable,
  String document, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final Directory temp = Directory.systemTemp.createTempSync(
    'popup-page-chrome-',
  );
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final Completer<String> report = Completer<String>();
  server.listen((HttpRequest request) async {
    if (request.method == 'POST') {
      final String body = await utf8.decodeStream(request);
      if (!report.isCompleted) report.complete(body);
    } else if (request.uri.path == '/') {
      request.response.headers.contentType = ContentType.html;
      request.response.write(document);
    } else {
      request.response.statusCode = HttpStatus.notFound;
    }
    await request.response.close();
  });
  final StringBuffer err = StringBuffer();
  final Process process = await Process.start(executable, <String>[
    '--headless',
    // 管理员（提权）shell 下 Windows Chrome 会降权自重启、原进程立即 exit 0（BUG-5891）。
    '--do-not-de-elevate',
    // macOS：被杀的 Chrome 不留自身副本（BUG-6402）。
    '--disable-features=MacAppCodeSignClone',
    '--no-sandbox',
    '--disable-gpu',
    '--no-first-run',
    '--disable-background-networking',
    '--remote-debugging-port=0',
    '--window-size=900,700',
    '--user-data-dir=${temp.path}/profile',
    'http://127.0.0.1:${server.port}/',
  ]);
  unawaited(process.stdout.drain<void>());
  unawaited(process.stderr.transform(utf8.decoder).forEach(err.write));
  try {
    final String body = await report.future.timeout(
      timeout,
      onTimeout: () =>
          fail('headless Chrome ${timeout.inSeconds} s 内没有回报结果。\n$err'),
    );
    return jsonDecode(body) as Map<String, dynamic>;
  } finally {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
    await server.close(force: true);
    try {
      temp.deleteSync(recursive: true);
    } on FileSystemException {
      // 浏览器子进程还没放开 profile 里的文件：只剩系统临时目录里的残留。
    }
  }
}
