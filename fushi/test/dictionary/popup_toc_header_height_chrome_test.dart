// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/popup_chrome_page.dart';

/// 词典标题行的位置条文字随滚动变，标题行高度不许跟着变：标题变高会让粘顶线下的当前小节
/// 换一个、位置条文字又变回去，不滚动也来回抽搐。
///
/// 弹性布局、折行、粘顶与滚动锚定都是排版引擎的行为，假 DOM 验不了，所以在真 Chromium 里跑
/// 真 popup.js / popup.css。断言在同目录 popup_toc_header_height_page.js。
void main() {
  final String? chrome = findPopupTestChrome();

  for (final (String name, String design, bool extension)
      in <(String, String, bool)>[
        ('无设计系统', '', false),
        ('M3E', 'fushi-m3e', false),
        ('Apple', 'fushi-apple', false),
        ('墨水屏', 'eink', false),
        ('扩展 shadow root', 'fushi-m3e', true),
      ]) {
    test(
      '$name：位置条文字变化不改标题行高度，停下后画面不动',
      () async {
        final Map<String, dynamic> report = await runPopupPageInChrome(
          chrome!,
          _document(design: design, extension: extension),
        );
        expect(report['failures'], isEmpty);
        expect(report['passed'] as int, 7);
      },
      skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}

String _document({required String design, required bool extension}) {
  String read(String path) => File(path).readAsStringSync();
  final String css = extension
      ? ''
      : '<style>${read('assets/popup/popup.css')}</style>';
  final String config = jsonEncode(<String, Object>{
    'design': design,
    'extension': extension,
  });
  final String contentCss = extension
      ? inlineScript(
          jsonEncode(read('assets/browser_extension/vendor/content.css')),
        )
      : "''";
  return '''
<!DOCTYPE html><html><head><meta charset="utf-8">$css
<script>window.__case=$config;window.__contentCss=$contentCss;</script>
<script>${inlineScript(read('assets/popup/dict-media.js'))}</script>
<script>${inlineScript(read('assets/popup/popup.js'))}</script>
</head><body>
<script>${inlineScript(read('test/dictionary/popup_toc_header_height_page.js'))}</script>
</body></html>''';
}
