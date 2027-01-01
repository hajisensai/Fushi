import 'package:test/test.dart';
import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

void main() {
  test('paginated chrome inset changes invalidate cached pagination metrics', () {
    final String function = methodBody(
      readerEngineFile('mode_paginated'),
      'setChromeInsets: function(topPx, bottomPx, leftPx, rightPx)',
      lexicon: SourceLexicon.js,
    );

    final int bottomInsetWrite = function.indexOf(
      'window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);',
    );
    final int invalidate = function.indexOf('this.paginationMetrics = null;');
    final int inFlightReturn = function.indexOf('if (inFlight) return;');

    expect(bottomInsetWrite, greaterThanOrEqualTo(0));
    expect(
      invalidate,
      greaterThan(bottomInsetWrite),
      reason: 'metrics must be invalidated after the CSS geometry changes',
    );
    expect(
      inFlightReturn,
      greaterThan(invalidate),
      reason: 'rapid/in-flight inset changes must not retain stale metrics',
    );
  });

  test(
    'chrome inset changes re-derive the image max box in both shells (BUG-2468)',
    () {
      // --fushi-image-max-width/height 是 body content-box 的快照；chrome inset 改的正是
      // body padding。initialize() 按初始 inset（底栏/顶栏尚未占位）取的快照若不在这里
      // 重算，首次就绪补发 inset 后整页插图比列高多出一条 chrome 高，Blink 把整块 <img>
      // 切到相邻三列：前一页底部一条、本页主体、后一页顶部一条。
      const String marker =
          'setChromeInsets: function(topPx, bottomPx, leftPx, rightPx)';
      for (final String mode in const <String>[
        'mode_paginated',
        'mode_continuous',
      ]) {
        final String source = readerEngineFile(mode);
        expect(
          marker.allMatches(maskJsCommentsAndStrings(source)),
          hasLength(1),
          reason: '$mode 必须有且只有一份 setChromeInsets',
        );
        final String function = methodBody(
          source,
          marker,
          lexicon: SourceLexicon.js,
        );
        final int bottomInsetWrite = function.indexOf(
          'window.__fushiReaderGeometry.chromeInsets(topPx, bottomPx, leftPx, rightPx);',
        );
        final int reset = function.indexOf('this._resetImageMaxVars();');
        final int inFlightReturn = function.indexOf(
          mode == 'mode_paginated'
              ? 'if (inFlight) return;'
              : 'if (hold) this._queueHeldAnchorLanding(hold);',
        );
        expect(bottomInsetWrite, greaterThanOrEqualTo(0));
        expect(
          reset,
          greaterThan(bottomInsetWrite),
          reason: '图片 max 盒必须在 inset 写入之后按新 content-box 重算',
        );
        expect(
          inFlightReturn,
          greaterThan(reset),
          reason: '重锚在飞 / 无锚点时也必须先重算图片 max 盒，再谈落锚',
        );
      }
    },
  );

  test(
    'partial terminal page uses the browser physical endpoint exactly once',
    () {
      final String source = readerEngineFile('mode_paginated');
      final String context = methodBody(
        source,
        'getScrollContext: function(',
        lexicon: SourceLexicon.js,
      );
      final String metrics = methodBody(
        source,
        'buildPaginationMetrics: function(',
        lexicon: SourceLexicon.js,
      );
      final String paginate = methodBody(
        source,
        'paginate: function(',
        lexicon: SourceLexicon.js,
      );
      expect(paginate, contains('this.adjacentPageStep(direction)'));
      final String step = methodBody(
        source,
        'adjacentPageStep: function(',
        lexicon: SourceLexicon.js,
      );
      final String pageInfo = methodBody(
        source,
        'pageInfo: function(',
        lexicon: SourceLexicon.js,
      );

      expect(
        context,
        contains(
          'var physicalMaxScroll = Math.max(0, totalSize - viewportExtent);',
        ),
        reason: 'terminal clamp 必须来自浏览器真实 scroll extent',
      );
      expect(
        source,
        contains(
          'var clamped = Math.min(Math.max(0, position), context.physicalMaxScroll);',
        ),
        reason: '程序化滚动不得请求物理不可达的位置',
      );
      expect(
        metrics,
        contains(
          'maxScroll = Math.min(lastContentScroll, context.physicalMaxScroll);',
        ),
        reason: '内容越过最后整页网格时只补一张物理章尾页',
      );
      expect(
        step,
        contains(
          'if (targetForward > maxAlignedScroll) '
          'targetForward = maxAlignedScroll;',
        ),
        reason: 'forward 必须直接 clamp 到 metrics 终点，下一次调用才能稳定返回 limit',
      );
      expect(
        pageInfo,
        allOf(
          contains(
            'var alignedTurns = Math.floor((span + 1) / context.pageSize);',
          ),
          contains(
            'var hasPartialTerminal = metrics.maxScroll - alignedEnd > 1;',
          ),
          contains(
            'var totalPages = alignedTurns + 1 + '
            '(hasPartialTerminal ? 1 : 0);',
          ),
        ),
        reason: '不足半页的物理终点也必须计作独立末页',
      );
    },
  );
}
