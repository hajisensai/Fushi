import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 反馈 fHVNnONskc：悬浮球剪贴板查词只查到首词。根因是整段文字（没有被点字位置）
/// 走了 `FloatingLyricLookupNotifier.requestLookup(text, 0)`，按下标 0 分词、不显示
/// 全文。整段文字一律走 `_lookupWholeText`（主窗查词页，源文本条显示全文）。
void main() {
  test('floating ball host never looks up whole text at index 0', () {
    final String src = File(
      'lib/src/floating_ball/app_floating_ball_host.dart',
    ).readAsStringSync();
    final RegExp indexZero = RegExp(
      r'FloatingLyricLookupNotifier\.instance\s*\.requestLookup\(\s*[^,()]+,\s*0\s*\)',
    );
    expect(
      indexZero.allMatches(src).map((RegExpMatch m) => m.group(0)).toList(),
      isEmpty,
      reason: '整段文字走 _lookupWholeText，不要用下标 0 的 requestLookup',
    );
    expect(src, contains('_lookupWholeText('));
  });
}
