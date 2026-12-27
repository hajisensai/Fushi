// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_overlay_html.dart';
import 'package:fushi/src/media/manga/manga_reading_mode.dart';
import 'package:fushi/src/media/manga/reader/manga_page_fit.dart'
    show mangaTextBoxSignature, mangaTextBoxesOf;
import 'package:fushi_engine/media/manga/mokuro_payload.dart';

/// 拍板台 CL9cgrzfJ1（漫画 OCR 开着时翻页越来越慢、退出重进才恢复）。
///
/// 根因：整卷任务每识别完一页都调 `__mangaReplaceOcr` 把该页的 OCR 字符节点插进正文
/// 文档，而这条路不记 `data-ocr-loaded`，翻页时的窗口淘汰只认这个标记——窗口外的页
/// 节点只进不出，文档随识别过的页数一路涨，重进（按当前跨页重建文档）才回到一跨页。
///
/// 在**真 Chromium** 里加载 [mangaWindowDocument] 生成的整份文档，跑生产脚本，钉住
/// 「OCR 窗口」的不变量：
///
/// * 凡是挂了 OCR 节点的页都记 `data-ocr-loaded="1"`，窗口挪走时一定被摘掉；
/// * 窗口外的页收到识别结果只记文字框签名（`__mangaSetPageTextBoxes`），不挂节点；
/// * 同一页被热替换后再进窗口，节点只有一份（不重复插入）；
/// * 文字框签名与节点挂没挂无关：装文档时窗口外的页也带真实签名。
const String _cases = r'''
(function () {
  var failures = [];
  var passed = 0;
  function check(cond, msg) { if (cond) { passed++; } else { failures.push(msg); } }
  function pageOf(i) {
    return document.querySelector('.manga-page[data-page="' + i + '"]');
  }
  function boxes(i) { return pageOf(i).querySelectorAll('.ocr-box').length; }
  function loaded(i) { return pageOf(i).getAttribute('data-ocr-loaded'); }
  function tb(i) { return pageOf(i).getAttribute('data-tb'); }
  function total() { return document.querySelectorAll('.ocr-box').length; }
  var html = window.__testBoxes;
  var sig = window.__testSig;
  var n = window.__testBoxCount;
  var one = {};

  // 装文档：窗口里的页 0 挂节点，窗口外已识别的页 3 不挂节点但带真实签名。
  check(n > 0, 'fixture page has OCR boxes');
  check(boxes(0) === n && loaded(0) === '1', 'window page mounted at build: ' + boxes(0));
  check(boxes(3) === 0 && loaded(3) === '0', 'recognised off-window page not mounted at build');
  check(tb(0) === sig, 'window page signature at build: ' + tb(0));
  check(tb(3) === sig, 'off-window page keeps its text-box signature at build: ' + tb(3));
  check(tb(1) === '0', 'unrecognised page has the empty signature: ' + tb(1));

  // 窗口外的页识别完：只记签名。
  window.__mangaSetPageTextBoxes(2, sig);
  check(boxes(2) === 0 && loaded(2) === '0', 'off-window result mounts nothing');
  check(tb(2) === sig, 'off-window result records the signature: ' + tb(2));
  check(total() === n, 'document still holds one page of OCR nodes: ' + total());

  // 热替换挂上的页一定记 loaded，窗口挪走时被摘掉。
  window.__mangaReplaceOcr(4, html, sig);
  check(boxes(4) === n && loaded(4) === '1', 'hot-replaced page is marked loaded');
  one = {}; one['1'] = html;
  var sigs = {}; sigs['1'] = sig;
  window.__mangaSetOcrWindow([1], one, sigs);
  check(boxes(0) === 0 && loaded(0) === '0', 'previous window page evicted');
  check(boxes(4) === 0 && loaded(4) === '0', 'hot-replaced page evicted with the window');
  check(boxes(1) === n && loaded(1) === '1', 'new window page mounted: ' + boxes(1));
  check(tb(1) === sig, 'mounting carries the signature: ' + tb(1));
  check(total() === n, 'document bounded to the window: ' + total());

  // 窗口里的页再来结果 / 同一窗口重放：替换，不叠加。
  window.__mangaReplaceOcr(1, html, sig);
  check(boxes(1) === n, 'hot replace does not duplicate: ' + boxes(1));
  window.__mangaSetOcrWindow([1], one, sigs);
  check(boxes(1) === n, 'same window does not duplicate: ' + boxes(1));

  // 空结果（识别出没有字的页）也算挂过，照样可淘汰。
  window.__mangaReplaceOcr(5, '', '0');
  check(boxes(5) === 0 && loaded(5) === '1', 'empty result still marks the page loaded');

  // 一路翻下去：文档里始终只有窗口这一页的节点。
  for (var p = 2; p <= 5; p++) {
    var h = {}; h[String(p)] = html;
    var s = {}; s[String(p)] = sig;
    window.__mangaReplaceOcr((p + 2) % 6, html, sig);
    window.__mangaSetOcrWindow([p], h, s);
    check(total() === n && boxes(p) === n, 'bounded after turning to ' + p + ': ' + total());
  }

  var out = document.createElement('pre');
  out.id = 'results';
  out.textContent = btoa(JSON.stringify({passed: passed, failures: failures}));
  document.body.appendChild(out);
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

  const List<MokuroBlock> blocks = <MokuroBlock>[
    MokuroBlock(
      rectangle: MokuroRect.fromLTRB(250, 561, 288, 687),
      isVertical: true,
      fontSize: 37,
      zIndex: 0,
      lines: <String>['大丈夫'],
    ),
    MokuroBlock(
      rectangle: MokuroRect.fromLTRB(322, 560, 360, 686),
      isVertical: true,
      fontSize: 34,
      zIndex: 1,
      lines: <String>['なに?'],
    ),
  ];

  MokuroImage pageAt(int index, {required bool recognised}) => MokuroImage(
    url: 'p$index.png',
    size: const MokuroSize(1000, 1414),
    blocks: recognised ? blocks : const <MokuroBlock>[],
  );

  String documentFor() {
    // 页 0（窗口里）与页 3（窗口外）已识别，其余没有。
    final List<MokuroImage> pages = <MokuroImage>[
      for (int i = 0; i < 6; i++) pageAt(i, recognised: i == 0 || i == 3),
    ];
    final String document = mangaWindowDocument(
      pages,
      <String>[for (int i = 0; i < 6; i++) 'p$i.png'],
      mode: MangaReadingMode.spread,
      spreadDirection: 'rtl',
      inlineSelectionJs: '',
      pageSpreadIndices: <int>[for (int i = 0; i < 6; i++) i],
      pagesPerSpread: <int>[for (int i = 0; i < 6; i++) 1],
      pageNumbers: <int>[for (int i = 0; i < 6; i++) i],
      ocrPageIndices: <int>{0},
      fitImagesToDisplay: true,
    );
    final MokuroImage recognised = pageAt(0, recognised: true);
    final String html = mangaOcrBoxesHtml(recognised);
    final String setup =
        'window.__testBoxes=${jsonEncode(html)};'
        'window.__testSig=${jsonEncode(mangaTextBoxSignature(mangaTextBoxesOf(recognised)))};'
        'window.__testBoxCount=${'class="ocr-box'.allMatches(html).length};';
    const String bridge =
        '<script>window.flutter_inappwebview={callHandler:function(){'
        'return undefined;}};</script>';
    return document
        .replaceFirst('<head>', '<head>$bridge')
        .replaceFirst('</body>', '<script>$setup$_cases</script></body>');
  }

  test(
    'OCR 节点只挂在窗口里的页：热替换、窗口外结果、翻页淘汰都不让文档涨',
    () async {
      final Directory temp = Directory.systemTemp.createTempSync(
        'manga-ocr-window-',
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
          '--window-size=1280,800',
          '--dump-dom',
          '--user-data-dir=${temp.path}/profile',
          html.uri.toString(),
        ]);
        expect(result.exitCode, 0, reason: result.stderr);
        final RegExpMatch? payload = RegExp(
          r'<pre id="results">([^<]+)</pre>',
        ).firstMatch(result.stdout);
        expect(
          payload,
          isNotNull,
          reason: '${result.stdout}\n${result.stderr}',
        );
        final Map<String, dynamic> report =
            jsonDecode(utf8.decode(base64Decode(payload!.group(1)!)))
                as Map<String, dynamic>;
        expect(report['failures'], isEmpty, reason: '${report['failures']}');
        expect(report['passed'] as int, 22);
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
