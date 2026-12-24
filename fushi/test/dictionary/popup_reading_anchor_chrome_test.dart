// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/popup_chrome_page.dart';

/// BUG-6410：弹窗改宽后、预热补齐前要守住阅读位置（BUG-6396），但只能抵消内容换高度造成的
/// 位移——手柄、目录跳转、惯性、词条聚焦这些真滚动必须走完，停下后在新位置继续守。
///
/// 按需渲染、滚动锚定、平滑滚动都是浏览器引擎的行为，假 DOM 验不了，所以在真 Chromium 里跑
/// 真 popup.js / popup.css。断言在同目录 popup_reading_anchor_page.js。
void main() {
  final String? chrome = findPopupTestChrome();
  for (final (String name, bool extension) in <(String, bool)>[
    ('app 内弹窗', false),
    ('扩展 shadow root', true),
  ]) {
    test(
      '$name：改宽守位期间真滚动走得完，没有滚动时位置不动',
      () async {
        final Map<String, dynamic> report = await runPopupPageInChrome(
          chrome!,
          _document(extension: extension),
          // 八段真滚动共约 35 s，机器忙时再慢几倍。
          timeout: const Duration(seconds: 150),
        );
        printOnFailure('${report['log']}');
        expect(report['failures'], isEmpty);
        expect(report['passed'] as int, 46);
      },
      skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
      timeout: const Timeout(Duration(seconds: 180)),
    );
  }
}

String _document({required bool extension}) {
  String read(String path) => File(path).readAsStringSync();
  final String css = extension
      ? ''
      : '<style>${read('assets/popup/popup.css')}</style>';
  final String popup =
      '''
<!DOCTYPE html><html><head><meta charset="utf-8">$css
<script>${inlineScript(read('assets/popup/dict-media.js'))}</script>
<script>${inlineScript(read('assets/popup/popup.js'))}</script>
</head><body></body></html>''';
  final String contentCss = extension
      ? read('assets/browser_extension/vendor/content.css')
      : '';
  // `<` 转成 \u003c：文档里的 `<!--` 也会改变外层内联脚本的解析。
  String literal(Object value) => jsonEncode(value).replaceAll('<', r'\u003c');
  return '''
<!DOCTYPE html><html><head><meta charset="utf-8">
<script>
window.__case=${literal(<String, Object>{'extension': extension})};
window.__popupHtml=${literal(popup)};
window.__contentCss=${literal(contentCss)};
</script>
</head><body>
<script>${inlineScript(read('test/dictionary/popup_reading_anchor_page.js'))}</script>
</body></html>''';
}
