// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/popup_chrome_page.dart';

/// 反馈 qm9Vw-nIXh：多列词典里每列当前词典的标题各自吸顶，点标题收起整本、同列下一本接上，
/// 再点恢复，另一列保持自身状态。
///
/// 粘顶、停在卡底、按真实布局分列都是排版引擎的行为，假 DOM 验不了，所以在**真 Chromium**
/// 里跑真 popup.js / popup.css。BUG-6244 的遮字（标题被推下整个 scrollTop）也只在这里现形。
/// 断言在同目录 popup_multicol_sticky_page.js。
void main() {
  final String? chrome = findPopupTestChrome();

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
        final Map<String, dynamic> report = await runPopupPageInChrome(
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
<script>${inlineScript(read('test/dictionary/popup_multicol_sticky_page.js'))}</script>
</body></html>''';
}
