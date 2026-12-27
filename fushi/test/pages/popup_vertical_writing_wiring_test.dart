import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';

/// 守卫：竖排查词避让的接线不被回退。
void main() {
  String read(String rel) => File(rel).readAsStringSync();

  test('calcPopupPosition has a verticalWriting branch', () {
    final String src = read(
      'lib/src/pages/implementations/dictionary_popup_layer.dart',
    );
    expect(
      RegExp(r'bool\s+verticalWriting').hasMatch(src),
      isTrue,
      reason: 'calcPopupPosition 必须有 verticalWriting 参数',
    );
    expect(src.contains('if (verticalWriting)'), isTrue, reason: '必须保留竖排放置分支');
  });

  test(
    'base_source_page exposes popupVerticalWriting and threads it per layer',
    () {
      final String src = read('lib/src/pages/base_source_page.dart');
      expect(src.contains('bool get popupVerticalWriting'), isTrue);
      // 顶层跟书的排向；嵌套层（index>0）选区来自上一层弹窗的正文，跟被点的字自己的
      // 排向（BUG-6795），不继承书的竖排设定。
      expect(
        RegExp(
          r'_layerVerticalWriting\(int index\)\s*=>\s*index == 0\s*'
          r'\? popupVerticalWriting\s*:[\s\S]{0,80}'
          r'_popup\.entries\[index\]\.verticalWriting',
        ).hasMatch(src),
        isTrue,
        reason: '_layerVerticalWriting：顶层取书的排向，嵌套层取条目自带的排向',
      );
      expect(
        src.contains('verticalWriting: _layerVerticalWriting('),
        isTrue,
        reason: '_calculatePopupPosition 必须按层级而非无脑透传 popupVerticalWriting',
      );
      expect(
        src.contains('verticalWriting: popupVerticalWriting'),
        isFalse,
        reason: '不得再把书的竖排无脑套到所有层（含嵌套横排弹窗）',
      );
    },
  );

  test('BUG-6795：被点的字的排向记在新条目上，换词时跟着换，占位卡同一判据', () {
    final DictionaryPopupController c = DictionaryPopupController(
      lowMemory: false,
    )..seedWarmSlot();
    DictionaryPopupEntry top({required bool vertical}) => c.beginTop(
      term: '研',
      rect: const Rect.fromLTWH(600, 300, 20, 20),
      reuseWarmSlot: true,
      replaceStack: false,
      visible: false,
      verticalWriting: vertical,
    );
    final DictionaryPopupEntry first = top(vertical: true);
    expect(first.verticalWriting, isTrue);
    c.beginSearchUi(first.selectionRect, first);
    expect(c.pendingVerticalWriting, isTrue);
    c.endSearchUi();
    expect(c.pendingVerticalWriting, isFalse);
    final DictionaryPopupEntry again = top(vertical: false);
    expect(identical(again, first), isTrue);
    expect(again.verticalWriting, isFalse);
    c.dispose();
  });

  test('BUG-6795：竖排的字弹在这一列的旁边，横排的字弹在上下', () {
    const Rect word = Rect.fromLTWH(600, 300, 20, 20);
    Rect place({required bool vertical}) => calcPopupPosition(
      selectionRect: word,
      screen: const Size(1400, 900),
      verticalWriting: vertical,
    );
    final Rect beside = place(vertical: true);
    expect(beside.left >= word.right || beside.right <= word.left, isTrue);
    final Rect below = place(vertical: false);
    expect(below.top >= word.bottom || below.bottom <= word.top, isTrue);
  });

  test('reader overrides popupVerticalWriting from writingMode', () {
    final String src = read(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    );
    expect(
      RegExp(
        r'popupVerticalWriting\s*=>[\s\S]{0,220}writingMode',
      ).hasMatch(src),
      isTrue,
      reason: 'reader 必须用 _settings.writingMode 决定竖排避让',
    );
    // BUG-3279：歌词有自己的竖排开关，歌词模式按它判（不再一律横排）。判据在
    // 纯函数 readerPopupVerticalWriting，行为测试见
    // test/media/audiobook/lyrics_mode_feedback_batch_test.dart。
    expect(
      RegExp(
        r'popupVerticalWriting\s*=>\s*readerPopupVerticalWriting\('
        r'[\s\S]{0,80}lyricsMode:\s*_lyrics\.mode'
        r'[\s\S]{0,120}lyricsVerticalWriting',
      ).hasMatch(src),
      isTrue,
      reason: '歌词模式必须按 lyricsVerticalWriting 判竖排避让',
    );
  });
}
