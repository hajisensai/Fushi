import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// TODO-393/405「查词窗口句子上下文制卡」：弹窗 popup.js 必须暴露「上 N 句 / 下 N 句」上下文
/// 步进器（➕➖递增递减，非固定档），把当前句前/后 N 句作上下文发给宿主
/// （callHandler('setSentenceContext')），并只在宿主接受时渲染。这些守卫钉死 JS 资产本身
/// 的关键接线，防回归。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String js;
  late String css;

  setUpAll(() async {
    js = await rootBundle.loadString('assets/popup/popup.js');
    css = await rootBundle.loadString('assets/popup/popup.css');
  });

  test('context picker fires the generic setSentenceContext handler', () {
    expect(js, contains("'setSentenceContext'"));
    expect(js, contains('sentence-context-picker'));
    expect(js, contains('buildSentenceContextPicker('));
    expect(js, contains('setSentenceContextOnHost('));
  });

  test('picker is gated on the host-supplied sentenceDraftEnabled flag', () {
    expect(js, contains('window.sentenceDraftEnabled'));
  });

  // 两个标量只由宿主推送写入：sentence_draft_wiring_guard_test.dart；制卡成功 / 失败后的显示：
  // popup_entry_head_harness.mjs 的 sentence-context-follows-host。
  test('context is two mirrored scalars, not free accumulation', () {
    // 上/下 各一个标量，再点覆盖（非累加）。
    expect(js, contains('let sentenceCtxPrev = 0;'));
    expect(js, contains('let sentenceCtxNext = 0;'));
  });

  test('mining never carries an extra sentence field — context signal only', () {
    // The context entry must NOT reuse mineEntry/updateEntry field contracts; it
    // only sends the generic setSentenceContext signal. Exactly one mineEntry
    // callHandler and one updateEntry callHandler remain.
    expect("callHandler('mineEntry'".allMatches(js).length, 1);
    expect("callHandler('updateEntry'".allMatches(js).length, 1);
  });

  test('css styles the context picker stepper buttons and count', () {
    expect(css, contains('.sentence-context-picker'));
    // TODO-405: the picker is now a ➕➖ stepper, not fixed step buttons.
    expect(js, contains("'inline-action-button context-stepper-btn "));
    expect(css, contains('.fushi-more-adjust .inline-action-button {'));
    expect(css, contains('.context-count'));
    // Selected (n>0) count is highlighted green.
    expect(css, contains('.fushi-more-adjust .context-count.selected'));
  });
}
