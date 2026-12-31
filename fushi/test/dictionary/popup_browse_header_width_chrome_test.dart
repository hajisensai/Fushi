// 起真 headless Chrome：带 chrome 标签，dist_test 只派给声明了 chrome 能力的 worker。
@Tags(<String>['chrome'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/popup_chrome_page.dart';

/// 反馈 talmDnUqLO：可翻阅词典（MDX）标题行多一颗带完整词典名的「在 X 中翻阅」按钮，
/// 多列窄卡里它不收缩、又按视口宽选文案，把词典名挤成一字一行。
///
/// 弹性收缩、容器查询、折行都是排版引擎的行为，假 DOM 验不了，所以在真 Chromium 里跑真
/// popup.js / popup.css。断言在同目录 popup_browse_header_width_page.js。
void main() {
  final String? chrome = findPopupTestChrome();

  for (final (String name, String design, bool toc) in <(String, String, bool)>[
    ('无设计系统', '', false),
    ('无设计系统 + 位置条', '', true),
    ('M3E', 'fushi-m3e', false),
    ('M3E + 位置条', 'fushi-m3e', true),
    ('Apple', 'fushi-apple', false),
    ('Apple + 位置条', 'fushi-apple', true),
    ('墨水屏 + 位置条', 'fushi-m3e eink', true),
  ]) {
    test(
      '$name：翻阅按钮不挤词典名，标题行不溢出',
      () async {
        final Map<String, dynamic> report = await runPopupPageInChrome(
          chrome!,
          _document(design: design, toc: toc),
        );
        expect(report['failures'], isEmpty);
        expect(report['passed'] as int, toc ? 7 : 6);
      },
      skip: chrome == null ? 'Chromium required; set CHROME_EXECUTABLE' : false,
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}

String _document({required String design, required bool toc}) {
  String read(String path) => File(path).readAsStringSync();
  return '''
<!DOCTYPE html><html class="$design"><head><meta charset="utf-8">
<style>${read('assets/popup/popup.css')}</style>
<script>window.__case=${jsonEncode(<String, Object>{'toc': toc})};</script>
<script>${inlineScript(read('assets/popup/dict-media.js'))}</script>
<script>${inlineScript(read('assets/popup/popup.js'))}</script>
</head><body>
<script>${inlineScript(read('test/dictionary/popup_browse_header_width_page.js'))}</script>
</body></html>''';
}
