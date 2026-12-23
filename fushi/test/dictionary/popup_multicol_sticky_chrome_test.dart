// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 反馈 qm9Vw-nIXh：多列词典里每列当前词典的标题各自吸顶，点标题收起整本、同列下一本接上，
/// 再点恢复，另一列保持自身状态。
///
/// 粘顶、停在卡底、按真实布局分列都是排版引擎的行为，假 DOM 验不了，所以在**真 Chromium**
/// 里跑真 popup.js / popup.css。BUG-6244 的遮字（标题被推下整个 scrollTop）也只在这里现形。
/// 断言在同目录 popup_multicol_sticky_page.js。
void main() {
  final String? chrome =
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

  for (final (String name, String design, double zoom, bool extension)
      in <(String, String, double, bool)>[
        ('无设计系统', '', 1, false),
        ('M3E', 'fushi-m3e', 1, false),
        ('M3E 放大 1.5 倍', 'fushi-m3e', 1.5, false),
        ('Apple', 'fushi-apple', 1, false),
        ('墨水屏', 'eink', 1, false),
        ('扩展 shadow root', 'fushi-m3e', 1, true),
        ('扩展 shadow root 放大 1.3 倍', 'fushi-apple', 1.3, true),
      ]) {
    test(
      '$name：每列标题各自吸顶，点按收起并由下一本接上',
      () async {
        final Map<String, dynamic> report = await _runInChrome(
          chrome!,
          _document(design: design, zoom: zoom, extension: extension),
        );
        expect(report['failures'], isEmpty);
        expect(report['passed'] as int, 42);
      },
      skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}

/// `</script>` 不能原样落进内联脚本。
String _inline(String source) => source.replaceAll('</script', r'<\/script');

String _document({
  required String design,
  required double zoom,
  required bool extension,
}) {
  String read(String path) => File(path).readAsStringSync();
  final String css = extension
      ? ''
      : '<style>${read('assets/popup/popup.css')}</style>';
  final String config = jsonEncode(<String, Object>{
    'design': design,
    'zoom': zoom,
    'extension': extension,
  });
  final String contentCss = extension
      ? _inline(jsonEncode(read('assets/browser_extension/vendor/content.css')))
      : "''";
  return '''
<!DOCTYPE html><html><head><meta charset="utf-8">$css
<script>window.__case=$config;window.__contentCss=$contentCss;</script>
<script>${_inline(read('assets/popup/dict-media.js'))}</script>
<script>${_inline(read('assets/popup/popup.js'))}</script>
</head><body>
<script>${_inline(read('test/dictionary/popup_multicol_sticky_page.js'))}</script>
</body></html>''';
}

/// 本机 HTTP 发页面，浏览器跑完把断言结果 POST 回来，再关浏览器。
Future<Map<String, dynamic>> _runInChrome(
  String executable,
  String document,
) async {
  final Directory temp = Directory.systemTemp.createTempSync(
    'popup-sticky-chrome-',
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
    '--disable-features=MacAppCodeSignClone',
    // 管理员（提权）shell 下 Windows Chrome 会降权自重启、原进程立即 exit 0（BUG-5891）。
    '--do-not-de-elevate',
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
      const Duration(seconds: 60),
      onTimeout: () => fail('headless Chrome 60 s 内没有回报结果。\n$err'),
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
