@Tags(<String>['chrome'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/node_runtime.dart';
import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// 滚动（连续）模式的鼠标滚轮「无极滚动」+ 触控板按手机手势跟手。
///
/// 旧实现每格滚轮一次 `scrollBy(behavior:'auto')` 硬跳；竖排触控板横滑被
/// 「主 delta 投影」乘上 vertical-rl 的 sign=-1，内容反着手指走；横排触控板横滑
/// 被当成纵向滚动。
/// 生产 mode_continuous.js 里 `_readContinuousScroll` + `tryScrollAlongAxis` 两个方法原文
/// （对象字面量成员写法），供真 Chrome 跑手装成 `window.fushiReader` 的试滚原语。
String _scrollPrimitiveSource() {
  final String mode = readerEngineFile(
    'mode_continuous',
  ).replaceAll('\r\n', '\n');
  // 两个成员各按花括号配对取（JS 词法），拼回对象字面量成员写法。
  return <String>[
    for (final String member in <String>[
      '_readContinuousScroll: function',
      'tryScrollAlongAxis: function',
    ])
      '${methodBody(mode, member, lexicon: SourceLexicon.js)},',
  ].join('\n');
}

void main() {
  test('production smooth wheel helper eases, accumulates and keeps boundaries '
      'in real Chrome', () async {
    final String? nodeExe = resolveNodeExecutable();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS execution');
      return;
    }
    final Map<String, String> payload = <String, String>{
      'helper': readerEngineMarkedSection('install', 'CONTINUOUS_WHEEL_SCROLL'),
      'scrollPrimitive': _scrollPrimitiveSource(),
    };
    final NodeHarnessResult result = await runNodeHarness(
      nodeExe,
      'test/reader/continuous_wheel_smooth_scroll_harness.mjs',
      payload,
      timeout: const Duration(seconds: 80),
    );
    if (result.exitCode == 77) {
      markTestSkipped('Chrome unavailable: ${result.stdout}');
      return;
    }
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stdout, contains('PASS 10 browser cases'));
  }, timeout: const Timeout(Duration(seconds: 90)));

  // 「真试滚 → 是否移动」只在 tryScrollAlongAxis 一处判（after !== before）：滚轮与 paginate
  // 共用它，引擎里不得再有第二份位移阈值（曾有 paginate 留着 `> 1`，离章末 1px 时误跨章）。
  test('wheel and paginate share the single try-scroll primitive', () {
    final String mode = maskJsComments(readerEngineFile('mode_continuous'));
    final int paginateAt = mode.indexOf('paginate: function(direction)');
    expect(paginateAt, isNonNegative);
    expect(
      mode.substring(paginateAt).contains('this.tryScrollAlongAxis(step)'),
      isTrue,
      reason: 'paginate 的试滚走共用原语',
    );
    expect(
      mode.contains(
        'return {before: before, after: after, moved: after !== before};',
      ),
      isTrue,
      reason: '「移动了」判据只在原语里：after !== before',
    );
    for (final String name in <String>['install', 'mode_continuous']) {
      expect(
        RegExp(
          r'Math\.abs\(\s*after\s*-\s*before\s*\)',
        ).hasMatch(maskJsComments(readerEngineFile(name))),
        isFalse,
        reason: '$name 不得再写第二份「位移 > 阈值」的移动判据',
      );
    }
  });

  group('wheel listener wiring', () {
    late String wheel;
    setUpAll(() {
      final String corpus = maskCommentsAndScriptLines(readReaderPageSource());
      final int start = bodyEngineWheelListenerStart(corpus);
      expect(start, isNonNegative);
      wheel = balancedBlockFrom(
        corpus,
        start,
        lexicon: SourceLexicon.js,
        what: '正文引擎 wheel 监听回调体',
      );
      expect(wheel.contains('viewportScrollsNatively()'), isTrue);
    });

    test('continuous engine injects the helper verbatim', () {
      expect(
        ReaderEngineBundle.assemble(ReaderViewMode.continuous),
        contains(readerEngineFile('install')),
      );
    });

    test('prepare -> try-scroll -> commit, before the boundary hand-off', () {
      int at(String needle) {
        final int i = wheel.indexOf(needle);
        expect(i, isNonNegative, reason: 'missing: $needle');
        return i;
      }

      final int prepare = at(
        "_smoothWheelPrepare(vertical, pointerKind === 'wheel')",
      );
      final int tryScroll = at('r.tryScrollAlongAxis(');
      final int moved = at('var moved = tried.moved');
      final int commit = at(
        'if (_smoothWheelCommit(vertical, shownPos, after)) return;',
      );
      final int boundary = at("'onBoundarySwipe'");
      expect(
        prepare < tryScroll && tryScroll < moved,
        isTrue,
        reason: '缓动终点要在试滚之前就位，连拨才会累加',
      );
      expect(
        moved < commit && commit < boundary,
        isTrue,
        reason: '缓动没走到边界前不得交给跨章',
      );
    });

    test('trackpad follows the content axis in native direction', () {
      final int gate = wheel.indexOf("if (pointerKind === 'trackpad') {");
      final int tryScroll = wheel.indexOf('r.tryScrollAlongAxis(');
      expect(gate, isNonNegative);
      expect(gate, lessThan(tryScroll));
      expect(
        containsCodeLine(wheel, 'if (!vertical) wheelDelta = e.deltaY;'),
        isTrue,
        reason: '横排触控板只认纵向分量（手机横划不滚）',
      );
      expect(
        containsCodeLine(
          wheel,
          'else if (Math.abs(e.deltaX) > Math.abs(e.deltaY)) wheelDelta = e.deltaX * sign;',
        ),
        isTrue,
        reason: '竖排横划乘回 sign，wheelDelta * sign 才是原生 deltaX',
      );
    });

    // BUG-2831：Mac 上一次触控板滑动跨章后，残余惯性在新章接着滚，再滑就连跳章节。
    test('trackpad swallows the fling inherited from the previous chapter', () {
      final int gate = wheel.indexOf("if (pointerKind === 'trackpad') {");
      final int swallow = wheel.indexOf(
        'if (_swallowInheritedTrackpadFling(wheelTickAt, wheelQuietMs)) {',
      );
      final int tryScroll = wheel.indexOf('r.tryScrollAlongAxis(');
      final int boundary = wheel.indexOf("'onBoundarySwipe'");
      expect(swallow, greaterThan(gate), reason: '只吞触控板，鼠标滚轮照常');
      expect(swallow, lessThan(tryScroll), reason: '吞掉的 tick 不得滚动');
      expect(swallow, lessThan(boundary), reason: '吞掉的 tick 不得判边界跨章');
    });
  });
}
