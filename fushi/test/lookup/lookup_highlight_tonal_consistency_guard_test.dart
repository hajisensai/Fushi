// BUG-3267：同一次查词的源文本条与结果卡命中高亮必须同色。
//
// M3E（Material、非玻璃、非墨水屏）下源文本条走 primaryContainer，结果 WebView 挂
// html.fushi-m3e；popup.css 必须在该层把命中高亮同样换成 primaryContainer。两边只读
// 同一份判据 popupDocumentM3eLayer（源文本条组件自己判，宿主不传），任一侧漂移，
// 同一个窗口里就又是两种颜色。
import 'dart:io';

import 'package:test/test.dart';

String _read(String path) => File(path).readAsStringSync();

/// 压掉空白，便于跨换行匹配。
String _squash(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

void main() {
  test('popup.css 在 M3E 层把两种命中高亮都换成 primaryContainer', () {
    final String css = _squash(_read('assets/popup/popup.css'));
    for (final String selector in <String>[
      'html.fushi-m3e ::highlight(fushi-selection) {',
      'html.fushi-m3e .fushi-dict-highlight {',
    ]) {
      final int at = css.indexOf(selector);
      expect(at, isNonNegative, reason: '缺少 $selector');
      final String body = css.substring(at, css.indexOf('}', at));
      expect(body, contains('background-color: var(--md-primary-container'));
      expect(body, contains('color: var(--md-on-primary-container'));
    }
  });

  test('源文本条的命中口径由组件按 WebView 同一判据自己定，宿主不传', () {
    // 组件与 WebView 注入都只读 popupDocumentM3eLayer 这一份判据。
    final String panel = _squash(
      _read('lib/src/utils/components/clipboard_lookup_text_panel.dart'),
    );
    expect(
      panel,
      contains(
        'popupDocumentM3eLayer(Theme.of(context), eink: isEinkTheme(context))',
      ),
    );
    final String skin = _squash(
      _read('lib/src/utils/adaptive/popup_document_skin.dart'),
    );
    expect(
      skin,
      contains('final bool m3e = popupDocumentM3eLayer(theme, eink: eink);'),
    );
    // 两个宿主都不再各自判、各自传。
    for (final String host in <String>[
      'lib/src/pages/implementations/home_dictionary_page.dart',
      'lib/src/pages/implementations/popup_dictionary_page.dart',
    ]) {
      expect(_read(host), isNot(contains('tonalHighlight:')), reason: host);
    }
  });
}
