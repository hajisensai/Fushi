import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';

import '../helpers/reader_engine_sources.dart';

/// Runs production scripts against real DOM Range and CSS Highlight APIs.
/// Set CHROME_EXECUTABLE on machines where Chromium is not in a standard path.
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

  test(
    'favorite anchors and native selections preserve actual DOM text',
    () async {
      final String bridgeSource = File(
        'lib/src/media/audiobook/highlight_bridge.dart',
      ).readAsStringSync();
      final String bridge = bridgeSource
          .split("_js = '''")[1]
          .split("''';")[0]
          .replaceAll(r'\\', r'\');
      final String cases = File(
        'test/reader/reader_favorite_coordinates_test.js',
      ).readAsStringSync();
      final Directory temp = Directory.systemTemp.createTempSync(
        'favorite-dom-',
      );
      try {
        final File html = File('${temp.path}/test.html');
        html.writeAsStringSync('''<!doctype html><meta charset="utf-8"><head>
<script>${readerEngineFile('study_unit')}</script>
<script>${readerEngineModuleScript('core')}</script>
<script>${ReaderSelectionScripts.source()}</script>
<script>$bridge</script>
</head><body><script>
// 整章正文在 document 里的 mode（分页 / 连续）的宿主契约默认语义，直接取 core 的那一份；
// 可匹配白名单同样只在 core 的 R.textSemantics 写一次（三种 mode 共用）。
window.fushiReader = Object.assign(
  window.__fushiReaderCore.wholeDocumentSemantics(),
  {
    isMatchableChar: window.__fushiReaderCore.textSemantics.isMatchableChar,
    buildNodeOffsets: function() {},
    // 本页没有有声书 cue；横排。
    cueIdAtDomPoint: function() { return null; },
    isVertical: function() { return false; },
  },
);
$cases
</script></body>''');
        final ProcessResult result = await Process.run(chrome!, <String>[
          '--headless',
          '--disable-features=MacAppCodeSignClone',
          // 管理员（提权）shell 下 Windows Chrome 会降权自重启、原进程立即 exit 0（BUG-5891）。
          '--do-not-de-elevate',
          '--no-sandbox',
          '--disable-gpu',
          '--no-first-run',
          '--disable-background-networking',
          '--dump-dom',
          '--user-data-dir=${temp.path}/profile',
          html.uri.toString(),
          // 比外层的 90s 短：Chrome 真卡住时先由这里抛，错误里带得上 stderr；
          // 外层先炸就只剩一句没有上下文的 TimeoutException。
        ]).timeout(const Duration(seconds: 60));
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final RegExpMatch? payload = RegExp(
          r'<pre id="results">([^<]+)</pre>',
        ).firstMatch(result.stdout as String);
        expect(
          payload,
          isNotNull,
          reason: '${result.stdout}\n${result.stderr}',
        );
        final Map<String, dynamic> report =
            jsonDecode(utf8.decode(base64Decode(payload!.group(1)!)))
                as Map<String, dynamic>;
        expect(report['failures'], isEmpty, reason: '${report['failures']}');
        expect(report['passed'], 21);
      } finally {
        temp.deleteSync(recursive: true);
      }
    },
    skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
    // 起真 headless Chrome：dist_test 只派给声明了 chrome 能力的 worker。
    tags: <String>['chrome'],
    // 与同目录另两个真 Chrome 套件（reader_audio_cue_identity /
    // reader_horizontal_pitch_invariant）同口径。默认的 30s 不够：test/reader 里现在
    // 有多个起 Chrome 的套件，flutter test 会并行跑它们，机器一忙就有一个被饿死
    // ——实测本机在有构建同时跑时连 90s 都超过，单跑只要 5~7 秒。
    timeout: const Timeout(Duration(seconds: 90)),
  );
}
