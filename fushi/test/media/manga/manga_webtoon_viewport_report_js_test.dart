// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// BUG-6880：宿主按「屏上露着哪几页」挂文字层，所以每一种让新页露出来的动作都要报告，
/// 不只滚动。条漫停在最顶上缩小 / 拉高窗口时 scrollY 一直是 0，没有 scroll 事件。
///
/// 在**真 Chromium** 里加载 [mangaWindowDocument] 的整份条漫文档，钉住：
///
/// * 停在顶上缩小：报告里带上新露出来的页；
/// * 窗口尺寸变了：同样报告一次；
/// * 只重画、倍率没变：不报告（开书不多发一条）；
/// * 换 OCR 窗口给刚挂上的句子补朗读高亮，但不把读者滚回那一句。
const String _cases = r'''
(function () {
  var failures = [], passed = 0, calls = window.__calls;
  function check(cond, msg) { if (cond) { passed++; } else { failures.push(msg); } }
  function wait(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function reports() {
    return calls.filter(function (c) { return c[0] === 'onMangaScroll'; })
        .map(function (c) { return JSON.parse(c[1]); });
  }
  async function run() {
    await wait(600);
    check(window.scrollY === 0, 'starts at the top: ' + window.scrollY);
    var before = window.__mangaVisiblePages();
    check(before.length > 0 && before.length < 8, 'some pages off screen: ' + before);
    calls.length = 0;

    window.dispatchEvent(new Event('focus'));
    await wait(300);
    check(reports().length === 0, 'nothing changed, nothing reported');

    window.__mangaSetZoom(50);
    await wait(300);
    var after = window.__mangaVisiblePages();
    check(window.scrollY === 0, 'zooming out at the top does not scroll');
    check(after.length > before.length, 'zooming out reveals pages: ' + after);
    check(reports().length === 1, 'zoom reported once: ' + reports().length);
    check(reports().length && String(reports()[0].visiblePages) === String(after),
        'report names the revealed pages: ' + JSON.stringify(reports()));

    calls.length = 0;
    window.__mangaSetZoom(50);
    await wait(300);
    check(reports().length === 0, 'same zoom again is not reported');

    window.dispatchEvent(new Event('resize'));
    for (var i = 0; i < 30 && !reports().length; i++) await wait(100);
    check(reports().length >= 1, 'resize reported: ' + reports().length);

    window.__mangaSetZoom(100);
    window.__mangaSpeaking = {page: 7, blocks: [0]};
    var html = {}; html['7'] = window.__testBoxes;
    window.__mangaSetOcrWindow([7], html, {});
    await wait(100);
    check(document.querySelectorAll('.manga-page[data-page="7"] .ocr-box.manga-speaking').length === 1,
        'freshly mounted sentence is highlighted');
    check(window.scrollY === 0, 'moving the window does not scroll the reader: ' + window.scrollY);
  }
  run().catch(function (e) { failures.push(String(e)); }).then(function () {
    var out = document.createElement('pre');
    out.id = 'results';
    out.textContent = btoa(unescape(encodeURIComponent(
        JSON.stringify({passed: passed, failures: failures}))));
    document.body.appendChild(out);
  });
})();
''';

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

  String documentFor() {
    const int pageCount = 8;
    final List<MokuroImage> pages = <MokuroImage>[
      for (int i = 0; i < pageCount; i++)
        MokuroImage(
          url: 'p$i.png',
          size: const MokuroSize(1000, 700),
          blocks: const <MokuroBlock>[
            MokuroBlock(
              rectangle: MokuroRect.fromLTRB(100, 100, 400, 200),
              isVertical: false,
              fontSize: 40,
              zIndex: 0,
              lines: <String>['大丈夫'],
            ),
          ],
        ),
    ];
    final String document = mangaWindowDocument(
      pages,
      <String>[for (int i = 0; i < pageCount; i++) 'p$i.png'],
      mode: MangaReadingMode.webtoon,
      spreadDirection: 'ltr',
      inlineSelectionJs: '',
      pageSpreadIndices: <int>[for (int i = 0; i < pageCount; i++) i],
      pagesPerSpread: <int>[for (int i = 0; i < pageCount; i++) 1],
      pageNumbers: <int>[for (int i = 0; i < pageCount; i++) i],
      ocrPageIndices: <int>{0, 1},
    );
    // --dump-dom 不出帧，rAF 永远不来：用定时器代。
    const String bridge =
        '<script>window.__calls=[];'
        'window.requestAnimationFrame=function(f){'
        'return setTimeout(function(){f(performance.now());},16);};'
        'window.cancelAnimationFrame=function(id){clearTimeout(id);};'
        'window.flutter_inappwebview={callHandler:function(){'
        'window.__calls.push([].slice.call(arguments));'
        'return Promise.resolve();}};</script>';
    final String setup =
        'window.__testBoxes=${jsonEncode(mangaOcrBoxesHtml(pages.first))};';
    return document
        .replaceFirst('<head>', '<head>$bridge')
        .replaceFirst('</body>', '<script>$setup$_cases</script></body>');
  }

  test(
    '条漫：缩小、改窗口尺寸露出新页也报告视口；换窗补高亮不滚动',
    () async {
      final Directory temp = Directory.systemTemp.createTempSync(
        'manga-viewport-report-',
      );
      try {
        final File html = File('${temp.path}/test.html')
          ..writeAsStringSync(documentFor());
        final _ChromeRun result = await _runChrome(chrome!, <String>[
          '--headless',
          '--disable-features=MacAppCodeSignClone',
          // 管理员（提权）shell 下 Windows Chrome 会降权自重启、原进程立即 exit 0（BUG-5891）。
          '--do-not-de-elevate',
          '--no-sandbox',
          '--disable-gpu',
          '--no-first-run',
          '--disable-background-networking',
          '--enable-logging=stderr',
          '--window-size=600,900',
          '--virtual-time-budget=8000',
          '--dump-dom',
          '--user-data-dir=${temp.path}/profile',
          html.uri.toString(),
        ]);
        expect(result.exitCode, 0, reason: result.stderr);
        final RegExpMatch? payload = RegExp(
          r'<pre id="results">([^<]+)</pre>',
        ).firstMatch(result.stdout);
        expect(payload, isNotNull, reason: result.stderr);
        final Map<String, dynamic> report =
            jsonDecode(utf8.decode(base64Decode(payload!.group(1)!)))
                as Map<String, dynamic>;
        expect(report['failures'], isEmpty, reason: '${report['failures']}');
        expect(report['passed'] as int, 11);
      } finally {
        try {
          temp.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows 上 Chrome 偶尔还占着 profile：临时目录留给系统清理。
        }
      }
    },
    skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

typedef _ChromeRun = ({int exitCode, String stdout, String stderr});

/// 起 headless Chrome 并等它退出、输出流关闭（与 manga_zoom_scroll_chrome_js_test
/// 同口径）。
Future<_ChromeRun> _runChrome(String executable, List<String> args) async {
  final Process process = await Process.start(executable, args);
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final Future<void> outDone = process.stdout
      .transform(utf8.decoder)
      .forEach(out.write);
  final Future<void> errDone = process.stderr
      .transform(utf8.decoder)
      .forEach(err.write);
  int? exitCode;
  final Future<int> exited = process.exitCode.then((int code) {
    exitCode = code;
    return code;
  });
  try {
    await Future.wait<void>(<Future<void>>[
      exited,
      outDone,
      errDone,
    ]).timeout(const Duration(seconds: 60));
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    fail('headless Chrome 60 s 内没有结束。\n--- stderr ---\n$err');
  }
  return (exitCode: exitCode!, stdout: out.toString(), stderr: err.toString());
}
