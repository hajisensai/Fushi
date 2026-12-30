// tests-for-changes: fushi/lib/**
// tests-for-changes: third_party/media_kit_video/lib/**

import 'package:flutter_test/flutter_test.dart';

import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 隐式动画（`AnimatedOpacity` / `TweenAnimationBuilder` …）时长为 0 时，`onEnd` 在
/// 构建途中同步触发，那时对上层 `setState` 会断言（墨水屏 / 减弱动态效果，BUG-6884）。
/// 所以每个 `onEnd` 都要说明零时长时由谁收尾；新增的先处理零时长再登记到这里。
const Map<String, String> _handled = <String, String>{
  'lib/src/pages/implementations/reader_fushi_page.dart|AnimatedOpacity|2':
      '就绪那次重建里 finishChapterTransitionWithoutFade 已收尾，onEnd 提前返回',
  'lib/src/reader/reader_floating_ball.dart|AnimatedPositioned|1':
      '不做过渡时 _snapping 恒为 false，onEnd 不动作',
  'lib/src/utils/components/fushi_desktop_title_bar.dart|AnimatedOpacity|1':
      '只发原生调用，不 setState',
  'lib/src/utils/components/glass/fushi_glass_lists.dart|AnimatedOpacity|1':
      '收起那次 setState 里已置 _closed，onEnd 提前返回',
};

void main() {
  test('扫描器只认隐式动画自己的 onEnd', () {
    expect(
      _onEndOwners('''
AnimatedOpacity(opacity: 0, onEnd: f, child: x);
AnimatedOpacity(opacity: 0, child: Gesture(onEnd: f));
TweenAnimationBuilder<double>(tween: t, onEnd: () { g(a, b); }, builder: b);
// AnimatedOpacity(onEnd: f)
'''),
      <String>['AnimatedOpacity', 'TweenAnimationBuilder'],
    );
  });

  test('每个隐式动画 onEnd 都登记了零时长由谁收尾', () {
    final Map<String, int> found = <String, int>{};
    int scanned = 0;
    for (final SourceFile entry in dartSourcesUnder('lib')) {
      scanned++;
      for (final String owner in _onEndOwners(entry.text)) {
        final String key = '${entry.path}|$owner';
        found[key] = (found[key] ?? 0) + 1;
      }
    }
    expectScanScale(
      scanned,
      what: 'implicit animation lib sources',
      atLeast: 1200,
      measured: 1547,
    );
    expect(<String>{
      for (final MapEntry<String, int> e in found.entries)
        '${e.key}|${e.value}',
    }, _handled.keys.toSet());
  });
}

List<String> _onEndOwners(String source) {
  final String code = maskCommentsAndStrings(source);
  final List<String> owners = <String>[];
  for (final RegExpMatch call in RegExp(
    r'\b(Animated[A-Z]\w*|TweenAnimationBuilder)(?:<[^()]*?>)?\(',
  ).allMatches(code)) {
    int depth = 0;
    int start = call.end;
    for (int i = start; i < code.length; i++) {
      final String c = code[i];
      if (depth == 0 && (c == ',' || c == ')')) {
        if (RegExp(r'^\s*onEnd\s*:').hasMatch(code.substring(start, i))) {
          owners.add(call[1]!);
        }
        start = i + 1;
        if (c == ')') break;
      } else if ('([{'.contains(c)) {
        depth++;
      } else if (')]}'.contains(c)) {
        depth--;
      }
    }
  }
  return owners;
}
