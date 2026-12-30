import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';

/// 词条头按钮的「模型 ↔ popup.js」对齐守卫：[PopupHeaderButton] 里登记的每颗内置按钮，
/// popup.js 的 createEntryHeader 都必须用同名槽位 `addHeaderSlot('<wire>', …)` 登记，
/// 否则设置里排得出、弹窗里却画不出（或反过来 popup.js 多出一颗设置里管不到的按钮）。
/// 宿主执行的动作（[PopupHeaderButton.hostAction]）反过来：popup.js 不得登记，由宿主经
/// `fushiSetHostChrome` 声明，每一颗都要有宿主真的给。
/// 「复制当前句」的宿主桥（JS 处理器、门控、回调接线）也在这里钉死。
void main() {
  final String js = File('assets/popup/popup.js').readAsStringSync();

  test('每颗内置按钮都有同名槽位，popup.js 没有多出管不到的槽位', () {
    final Set<String> inJs = <String>{
      for (final RegExpMatch m in RegExp(
        r"addHeaderSlot\('([A-Za-z]+)'",
      ).allMatches(js))
        m.group(1)!,
    };
    final Set<String> inModel = <String>{
      for (final PopupHeaderButton b in PopupHeaderButton.values)
        if (!b.hostAction) b.wire,
    };
    // 发音固定跟着词头、加减句画在「⋯」里，都不进按钮排，但档位照样要读。
    for (final PopupHeaderButton b in <PopupHeaderButton>[
      PopupHeaderButton.audio,
      PopupHeaderButton.sentenceContext,
    ]) {
      expect(js, contains("__fushiHeadTierOf('${b.wire}')"), reason: b.wire);
      inModel.remove(b.wire);
    }
    expect(inJs, inModel);
  });

  test('每颗宿主动作都有宿主声明', () {
    const List<String> hosts = <String>[
      'lib/src/pages/implementations/reader_fushi_page.dart',
      'lib/src/pages/implementations/video_fushi_page.dart',
      'lib/src/media/manga/reader/manga_fushi_page.dart',
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    ];
    final String code = <String>[
      for (final String path in hosts) File(path).readAsStringSync(),
    ].join('\n');
    for (final PopupHeaderButton b in PopupHeaderButton.values) {
      if (!b.hostAction) continue;
      expect(
        code,
        contains('slot: PopupHeaderButton.${b.name}'),
        reason: '没有宿主给 ${b.wire}：设置里排得出、弹窗里永远画不出',
      );
    }
  });

  test('复制当前句：门控 / 桥名 / 宿主回调三处对齐', () {
    expect(js, contains('window.__fushiCopySentenceHost === true'));
    expect(js, contains("callHandler('copySentence')"));
    final String webview = File(
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    ).readAsStringSync();
    expect(webview, contains('PopupBridge.copySentence => ('));
    expect(
      webview,
      contains('window.__fushiCopySentenceHost = \$copySentenceHost;'),
    );
    final String layer = File(
      'lib/src/pages/implementations/dictionary_popup_layer.dart',
    ).readAsStringSync();
    expect(layer, contains('onCopySentence: onCopySentence,'));
  });

  test('浏览器扩展的 vendor 拷贝与 app 的 popup.js 一致', () {
    for (final String copy in <String>[
      'assets/browser_extension/vendor/popup.js',
      '../tools/browser-extension/vendor/popup.js',
    ]) {
      expect(
        File(copy).readAsStringSync().replaceAll('\r\n', '\n'),
        js.replaceAll('\r\n', '\n'),
        reason: copy,
      );
    }
  });
}
