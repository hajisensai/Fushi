import 'dart:io';
import 'package:test/test.dart';

import '../pages/reader_fushi_page_source_corpus.dart';

/// 守卫：底栏高度必须经 appUiScale 缩放、且两条底栏都过 ReaderChromeScaler。
/// 防止未来有人把底栏高度写回硬编码常量或漏掉缩放器，导致界面大小不再吃到底栏、
/// 或视觉高度与 WebView 预留高度错位。
void main() {
  final File reader = File(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  );

  test('reader source file exists', () {
    expect(reader.existsSync(), isTrue, reason: '从 fushi/ 目录跑 flutter test');
  });

  test('_readerChromeHeight is a scaled getter, not a const 56', () {
    final String src = readReaderPageSource();
    // 容忍 dart format 的换行/空白：用允许任意空白的正则匹配，而非脆弱的整串匹配。
    expect(
      RegExp(
        r'static\s+const\s+double\s+_readerChromeHeight\s*=\s*56',
      ).hasMatch(src),
      isFalse,
      reason: '底栏高度必须随 appUiScale 缩放，不能写死 56',
    );
    expect(
      RegExp(
        r'_readerChromeHeight\s*=>\s*ReaderChromeScaler\.scaledHeight\(\s*_readerChromeBaseHeight',
      ).hasMatch(src),
      isTrue,
      reason: '_readerChromeHeight getter 必须走 ReaderChromeScaler.scaledHeight',
    );
  });

  test('both bottom bars wrap content in ReaderChromeScaler', () {
    final String src = readReaderPageSource();
    final int count = 'ReaderChromeScaler('.allMatches(src).length;
    // 底栏（设置条与有声书播放条共用同一个 ReaderChromeScaler 包裹，chrome.part）。
    // 此前计数 ≥2 里另一处其实是查词弹窗 header；10-09 起弹窗顶栏整条改由
    // DictionaryPopupLayer.topBarScale 统一缩放（见下一条），不再单独套。
    expect(
      count,
      greaterThanOrEqualTo(1),
      reason: '阅读器底栏必须套 ReaderChromeScaler',
    );
  });

  // ─── merged verbatim from reader_popup_header_scale_guard_test.dart ───
  // 查词弹窗顶栏必须随 app UI scale 缩放（BUG-039/BUG-054 UI-scale-neutralizer 家族）。
  // 用户 10-09：只给阅读器 header 套 ReaderChromeScaler 会让中间的收藏按钮与左右两簇
  // 大小不一；现在整条顶栏由 DictionaryPopupLayer.topBarScale 缩放，宿主传入
  // dictionaryPopupTopBarScale(appUiScale: …, dictionaryFontSize: …)。
  test('dictionary popup top bar scales with the app UI scale', () {
    final String host = File(
      'lib/src/pages/base_source_page.dart',
    ).readAsStringSync();
    expect(host, contains('topBarScale: dictionaryPopupTopBarScale('));
    // 顶栏缩放取「弹窗生效缩放」= 界面大小 × 弹窗缩放系数（反馈 2jGkpD-iD6）：
    // 仍随 appUiScale 走，只是多乘了弹窗专用系数。两头都钉住，防退回裸 appUiScale
    // （系数失效）或 popupUiScale 不再派生自 appUiScale（顶栏不随界面大小）。
    expect(host, contains('appUiScale: appModel.popupDictionary.popupUiScale'));
    final String model = File(
      'lib/src/lookup/popup_dictionary_entry.dart',
    ).readAsStringSync();
    expect(
      model,
      matches(
        RegExp(
          r'double get popupUiScale => resolvePopupUiScale\(\s*'
          r'appUiScale: _theme\.appUiScale,\s*popupScaleFactor: _prefs\.popupUiScale,',
        ),
      ),
    );
    final String src = reader.readAsStringSync();
    final String toolbar = _functionSource(
      src,
      '  Widget? buildPopupAudioControls()',
    );
    expect(
      toolbar,
      contains('dictionaryPopupTopActionConstraints()'),
      reason: 'header buttons share the top-bar hit box',
    );
    expect(
      toolbar,
      isNot(contains('ReaderChromeScaler(')),
      reason: 'scaling the header alone makes it differ from the clusters',
    );
  });
}

String _functionSource(String source, String start) {
  final int startIndex = source.indexOf(start);
  expect(startIndex, isNonNegative, reason: 'Missing start marker: $start');
  final int bodyStart = source.indexOf('{', startIndex + start.length);
  expect(bodyStart, isNonNegative, reason: 'Missing function body: $start');

  int depth = 0;
  for (int index = bodyStart; index < source.length; index++) {
    final String char = source[index];
    if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
      if (depth == 0) {
        return source.substring(startIndex, index + 1);
      }
    }
  }

  fail('Missing function end: $start');
}
