// 覆盖边界（勿误读）：本文件只验 reader 侧 JS 载荷的**语义**——生成函数返回的那个字符串
// 里有什么、行为契约对不对。它证明不了这个载荷真的被拼进最终注入 WebView 的 setup 脚本。
// 「装配完整性」（每个引擎文件都按 manifest.json 装进该 view mode 的注入脚本）由
// test/reader/reader_engine_bundle_test.dart 集中守——清单与磁盘不一致、某个 mode
// 少装 / 多装一个模块都会立刻转红，本文件不会。
// 改这里前先分清你要锁的是语义还是注入，别在本文件里重造装配断言。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_selection_scripts.dart';

void main() {
  group('ReaderSelectionScripts.selectInvocation', () {
    test('generates correct JS call (tap path defaults fromHover:false)', () {
      expect(
        ReaderSelectionScripts.selectInvocation(100.5, 200.0, 50),
        'window.fushiSelection.selectText(100.5, 200.0, 50, false)',
      );
    });

    test('handles zero coordinates', () {
      expect(
        ReaderSelectionScripts.selectInvocation(0, 0, 1),
        'window.fushiSelection.selectText(0.0, 0.0, 1, false)',
      );
    });

    // TODO-851：悬停查词路径传 fromHover:true，JS 端空白命中不再 fire onTapEmpty。
    test('hover path passes fromHover:true', () {
      expect(
        ReaderSelectionScripts.selectInvocation(10, 20, 400, fromHover: true),
        'window.fushiSelection.selectText(10.0, 20.0, 400, true)',
      );
    });
  });

  group('ReaderSelectionScripts.highlightInvocation', () {
    test('generates correct JS call', () {
      expect(
        ReaderSelectionScripts.highlightInvocation(5),
        'JSON.stringify(window.fushiSelection.highlightSelection(5))',
      );
    });

    test('handles zero count', () {
      expect(
        ReaderSelectionScripts.highlightInvocation(0),
        'JSON.stringify(window.fushiSelection.highlightSelection(0))',
      );
    });
  });

  group('ReaderSelectionScripts.highlightRectFromResult', () {
    test('parses JSON string and applies reader top offset', () {
      final rect = ReaderSelectionScripts.highlightRectFromResult(
        '{"x":10,"y":20,"width":30,"height":40}',
        topOffset: 5,
      );

      expect(rect?.left, 10);
      expect(rect?.top, 25);
      expect(rect?.width, 30);
      expect(rect?.height, 40);
    });

    test('parses map result from platform bridge', () {
      final rect = ReaderSelectionScripts.highlightRectFromResult(
        <String, Object?>{'x': 1, 'y': 2.5, 'width': 3, 'height': 4.5},
      );

      expect(rect?.left, 1);
      expect(rect?.top, 2.5);
      expect(rect?.width, 3);
      expect(rect?.height, 4.5);
    });

    test('ignores empty and invalid highlight bounds', () {
      expect(ReaderSelectionScripts.highlightRectFromResult(null), isNull);
      expect(ReaderSelectionScripts.highlightRectFromResult('null'), isNull);
      expect(ReaderSelectionScripts.highlightRectFromResult(''), isNull);
      expect(
        ReaderSelectionScripts.highlightRectFromResult('  null  '),
        isNull,
      );
      expect(
        ReaderSelectionScripts.highlightRectFromResult(
          '{"x":10,"y":20,"width":0,"height":40}',
        ),
        isNull,
      );
      expect(
        ReaderSelectionScripts.highlightRectFromResult('not-json'),
        isNull,
      );
    });
  });

  group('ReaderSelectionScripts.clearInvocation', () {
    test('generates correct JS call', () {
      expect(
        ReaderSelectionScripts.clearInvocation(),
        'window.fushiSelection.clearSelection()',
      );
    });
  });

  group('ReaderSelectionScripts.didSelectNothing', () {
    test('null returns true', () {
      expect(ReaderSelectionScripts.didSelectNothing(null), isTrue);
    });

    test('empty string returns true', () {
      expect(ReaderSelectionScripts.didSelectNothing(''), isTrue);
    });

    test('"null" string returns true', () {
      expect(ReaderSelectionScripts.didSelectNothing('null'), isTrue);
    });

    test('whitespace-only returns true', () {
      expect(ReaderSelectionScripts.didSelectNothing('   '), isTrue);
    });

    test('quoted null returns true', () {
      expect(ReaderSelectionScripts.didSelectNothing('"null"'), isTrue);
    });

    test('valid text returns false', () {
      expect(ReaderSelectionScripts.didSelectNothing('猫'), isFalse);
    });

    test('quoted text returns false', () {
      expect(ReaderSelectionScripts.didSelectNothing('"食べる"'), isFalse);
    });

    test('JSON object returns false', () {
      expect(
        ReaderSelectionScripts.didSelectNothing('{"text":"hello"}'),
        isFalse,
      );
    });
  });

  group('ReaderSelectionScripts.script', () {
    test('wraps source in script tag', () {
      final String result = ReaderSelectionScripts.script();
      expect(result, startsWith('<script>'));
      expect(result, endsWith('</script>'));
    });

    test('contains fushiSelection object', () {
      expect(
        ReaderSelectionScripts.source(),
        contains('window.fushiSelection'),
      );
    });
  });

  group('ReaderSelectionScripts.source contract', () {
    late String js;

    setUp(() {
      js = ReaderSelectionScripts.source();
    });

    test('defines CJK ideograph ranges', () {
      expect(js, contains('CJK_UNIFIED_IDEOGRAPHS_RANGE'));
      expect(js, contains('CJK_IDEOGRAPH_RANGES'));
    });

    test('defines Japanese character ranges', () {
      expect(js, contains('JAPANESE_RANGES'));
      expect(js, contains('0x3040')); // hiragana start
      expect(js, contains('0x30a0')); // katakana start
    });

    test('defines all selection methods', () {
      expect(js, contains('selectText:'));
      expect(js, contains('selectFromPosition:'));
      expect(js, contains('clearSelection:'));
      expect(js, contains('highlightSelection:'));
      expect(js, contains('getCharacterAtPoint:'));
      expect(js, contains('getSentenceContext:'));
      expect(js, contains('getNormalizedOffset:'));
    });

    test('selectText delegates to selectFromPosition (shared core for the '
        'coordinate and caret paths)', () {
      expect(
        js,
        contains('return this.selectFromPosition(hit.node, hit.offset'),
      );
    });

    test('selectFromPosition fires the onTextSelected handler (caret lookup '
        'reuses the same dictionary pipeline)', () {
      // Single onTextSelected emitter lives in selectFromPosition.
      final int emitters = "fushiBridge.emit('onTextSelected'"
          .allMatches(js)
          .length;
      expect(emitters, 1);
    });

    test('defines sentence delimiters', () {
      expect(js, contains('sentenceDelimiters'));
      expect(js, contains('scanDelimiters'));
    });

    test('calls Flutter InAppWebView handler for text selection', () {
      expect(js, contains("fushiBridge.emit('onTextSelected'"));
    });

    test('calls Flutter InAppWebView handler for empty tap', () {
      expect(js, matches(RegExp(r"fushiBridge\.emit\(\s*'onTapEmpty'")));
    });

    // TODO-851：selectText 签名带第 4 参 fromHover。
    test('selectText accepts fromHover discriminator parameter', () {
      expect(js, contains('selectText: function(x, y, maxLength, fromHover)'));
    });

    // TODO-851 核心守卫：空白命中（getCharacterAtPoint 返 null）时唯一的
    // onTapEmpty 调用必须被 `if (!fromHover)` 包住——悬停查词命中空白只清选区，
    // 不能 fire onTapEmpty（否则反复 toggle 操作栏导致闪烁）；真点击仍 fire。
    test('onTapEmpty only fires on the non-hover (tap) path', () {
      // 全脚本仅一处 onTapEmpty 调用（selectText 空白分支）。
      final int emitters = RegExp(
        r"fushiBridge\.emit\(\s*'onTapEmpty'",
      ).allMatches(js).length;
      expect(emitters, 1);
      // 该调用紧跟在 `if (!fromHover) {` 守卫之后。
      final RegExp guard = RegExp(
        r'if\s*\(\s*!fromHover\s*\)\s*\{\s*'
        // 允许带实参（点击坐标 + 视口尺寸，供点击翻页区域分发）。
        r"window\.fushiBridge\.emit\(\s*'onTapEmpty'[^;]*\);",
      );
      expect(
        guard.hasMatch(js),
        isTrue,
        reason: 'onTapEmpty must be gated behind `if (!fromHover)`',
      );
    });

    test('includes CSS Highlights API support detection', () {
      expect(js, contains('__fushiCssHighlightsSupported'));
      expect(js, contains('CSS.highlights'));
    });

    test('highlightSelection returns bounds for popup positioning', () {
      expect(js, contains('return null;'));
      expect(js, contains('bounds.left'));
      expect(js, contains('width: bounds.right - bounds.left'));
      expect(js, contains('height: bounds.bottom - bounds.top'));
    });

    test('defines bracket pairs for sentence extraction', () {
      expect(js, contains("'「':'」'"));
      expect(js, contains("'『': '』'"));
    });

    // TODO-916 症状④：点字缝/行距点不中时回退到最近字符（强守卫，删掉修复源码即转红）。
    test('TODO-916 getCaretRange/getCharacterAtPoint 命中容差 + furigana 排除守卫', () {
      // ① inCharRange 增加 pad 形参（矩形按 pad 外扩再判包含）。
      expect(
        js,
        contains('inCharRange: function(charRange, x, y, pad)'),
        reason: 'inCharRange must accept a pad tolerance parameter',
      );

      // ① getCaretRange 第二遍「最近字符」兜底：距离平方 helper + best 候选回退分支。
      expect(
        js,
        contains('charRangeDistanceSq: function(charRange, x, y)'),
        reason: 'getCaretRange nearest-char fallback needs charRangeDistanceSq',
      );
      expect(js, contains('var bestNode = null'));
      expect(js, contains('var bestOffset = -1'));
      // best 候选确实被采纳并返回（删掉这段则精确 miss 时不再回退最近字符）。
      final RegExp nearestFallback = RegExp(
        r'if\s*\(\s*bestNode\s*\)\s*\{\s*'
        r'range\.setStart\(\s*bestNode\s*,\s*bestOffset\s*\)\s*;',
      );
      expect(
        nearestFallback.hasMatch(js),
        isTrue,
        reason: 'getCaretRange must adopt the nearest-char candidate on miss',
      );

      // ② walker 仍 REJECT 非正文（ruby 注释 rt / rp / rtc 与 script / style），振假名、
      // 样式源码永不被兜底命中；TODO-956 起同样 REJECT 纯空白 / 纯换行文本节点，避免句子
      // 游走把块间空白当内容。
      expect(js, contains("rubyAnnotationSelector: 'rt, rp, rtc',"));
      expect(
        js,
        contains(
          "nonBodyTextSelector: 'rt, rp, rtc, script, style, noscript, template, title, noembed, noframes, datalist',",
        ),
      );
      expect(
        js,
        contains('el.closest(window.fushiSelection.nonBodyTextSelector)'),
      );
      expect(
        js,
        contains('if (self.isNonBodyText(n)) return NodeFilter.FILTER_REJECT;'),
        reason: 'walker must keep rejecting non-body text nodes',
      );
      expect(
        js,
        contains(r'/^[\s　]*$/.test(v)'),
        reason: 'walker must reject whitespace-only text nodes (TODO-956)',
      );

      // ③ getCharacterAtPoint：strict-first 再 padded —— pad 0 然后 pad 6 两遍。
      expect(
        js,
        contains('var pads = [0, 6]'),
        reason: 'getCharacterAtPoint must try strict (pad 0) then padded (6)',
      );
      // 两遍 pad 循环把 pad 透传给 inCharRange。
      expect(js, contains('this.inCharRange(charRange, x, y, pads[p])'));
    });
  });

  // TODO-956：「收藏句子」契约——选中可见词 ⇒ currentSentence 必非空。空 sentence
  // 退回选中的词，杜绝阅读器收藏读点误报「未选择句子」。
  group('ReaderSelectionScripts.resolveCurrentSentenceText', () {
    test('non-empty sentence is used verbatim', () {
      expect(
        ReaderSelectionScripts.resolveCurrentSentenceText('全文の文。', '文'),
        '全文の文。',
      );
    });

    test('empty sentence falls back to the selected word', () {
      // 旧逻辑直接写 data.sentence（空）→ 收藏读点读到空串误报；新契约退回词。
      expect(ReaderSelectionScripts.resolveCurrentSentenceText('', '言葉'), '言葉');
    });

    test('whitespace-only sentence is NOT treated as empty (kept as-is)', () {
      // 契约只看 isNotEmpty（与写点守卫 data.text.isEmpty 对称）；空白非空，
      // 保留原句不丢，不在此层做 trim（避免吞掉合法含空白的句子）。
      expect(
        ReaderSelectionScripts.resolveCurrentSentenceText('   ', '語'),
        '   ',
      );
    });

    test(
      'both empty yields empty (word also empty — only when no selection)',
      () {
        // data.text 由调用方守卫保证非空，此处仅证 helper 本身不凭空造串。
        expect(ReaderSelectionScripts.resolveCurrentSentenceText('', ''), '');
      },
    );
  });

  // TODO-1104：拖选跨句制卡——source() 里必须存在「起点句首 → 终点句尾」端点合并逻辑，
  // 使卡片句子文本与句级音频区间同源变宽。node 缺席时行为测试跳过，此源码契约仍钉住合并
  // 代码存在（回退分支同样断言，防止有人删掉守卫直接产出错误跨 block 区间）。
  group('ReaderSelectionScripts drag-selection sentence span (TODO-1104)', () {
    test('source() exposes the endpoint-merge helpers and wiring', () {
      final String src = ReaderSelectionScripts.source();
      expect(
        src,
        contains('spanSentenceRange: function'),
        reason: 'drag span must merge start/end sentence contexts',
      );
      expect(
        src,
        contains('textBetween: function'),
        reason: 'merged card text is assembled across the dragged span',
      );
      // Native drag path computes an END-sentence context and merges it.
      expect(
        src,
        contains('this.getSentenceContext(endNode, endOffset)'),
        reason: 'the drag path must resolve the END sentence, not only start',
      );
      // Never-break: the merge is gated on start!=end so tap single-point stays
      // byte-identical, and a reversed/cross-block span conservatively falls back.
      expect(
        src,
        contains('var isDrag ='),
        reason: 'collapsed (tap) selections must skip the widen path',
      );
      expect(
        src,
        contains('if (endSEnd < startSStart) return startOnly;'),
        reason: 'reversed/discontiguous cross-block spans must fall back',
      );
    });
  });
}
