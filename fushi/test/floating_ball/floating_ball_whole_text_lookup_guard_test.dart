import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 反馈 fHVNnONskc：剪贴板查词只查到首词。根因是整段文字（没有被点字位置）当成
/// 「已分好的词」查：应用内走了 `FloatingLyricLookupNotifier.requestLookup(text, 0)`
/// （按下标 0 分词、不显示全文），应用外覆盖窗走了 `lookupText`（没有源文本条）。
///
/// 整段文字一律走整句路径：主窗是 `_lookupWholeText` / `queueExternalLookup`（查词页源
/// 文本条），覆盖窗是 `lookupWholeText`（卡片顶部源文本条，拍板
/// design-clipboard-overlay-whole）。
void main() {
  test('no lib code looks up whole text at index 0', () {
    final RegExp indexZero = RegExp(
      r'FloatingLyricLookupNotifier\.instance\s*\.requestLookup\(\s*[^,()]+,\s*0\s*[,)]',
    );
    final List<String> offenders = <String>[];
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String src = e.readAsStringSync();
      for (final RegExpMatch m in indexZero.allMatches(src)) {
        offenders.add('${e.path}: ${m.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '整段文字走整句路径（_lookupWholeText / lookupWholeText），不要用下标 0 的 requestLookup',
    );
  });

  test('floating ball host routes whole text through the whole-text paths', () {
    final String src = File(
      'lib/src/floating_ball/app_floating_ball_host.dart',
    ).readAsStringSync();
    expect(src, contains('_lookupWholeText('));
    // 应用外剪贴板：覆盖窗的整句入口，而不是按已分好的词查的 lookupText。
    final int clipboard = src.indexOf("case 'clipboard':");
    final int next = src.indexOf("case 'screen_ocr':", clipboard);
    expect(clipboard, greaterThanOrEqualTo(0));
    expect(next, greaterThan(clipboard));
    final String branch = src.substring(clipboard, next);
    expect(branch, contains('target.lookupWholeText('));
    expect(branch, isNot(contains('target.lookupText(')));
  });

  test('tray clipboard lookup uses the whole-text paths', () {
    final String src = File('lib/main.dart').readAsStringSync();
    final int start = src.indexOf('Future<void> _trayClipboardLookup()');
    expect(start, greaterThanOrEqualTo(0));
    final int end = src.indexOf('\n  }\n', start);
    final String body = src.substring(start, end);
    expect(body, contains('GlobalLookupController.instance.lookupWholeText('));
    expect(body, contains('queueExternalLookup(text)'));
    expect(body, isNot(contains('.lookupText(')));
  });
}
