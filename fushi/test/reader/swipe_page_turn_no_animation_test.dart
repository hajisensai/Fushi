import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_settings.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-114: 删除「滑动翻页动画」守卫。
///
/// reader 正文翻页（分页/连续）从来没有 CSS transition/animation/scroll-behavior：
/// 分页模式翻页是 `fushiReader.assignPagePosition` 直接赋值 scrollTop/scrollLeft（瞬时）。
/// 用户看到的「滑动动画」是 WebView 把触摸拖动当原生 pan，让页面跟手位移再被 snap
/// 回弹。根因修复 = 分页模式 body `touch-action: none`，触摸不再被翻译成原生滚动，
/// 翻页只由 onSwipe 检测后瞬时跳页。连续模式本质就是滚动阅读，保留原生滚动。
void main() {
  Future<ReaderSettings> defaultSettings(FushiDatabase db) async {
    final ReaderSettings settings = ReaderSettings(db);
    await settings.refreshFromDb();
    return settings;
  }

  test(
    'paginated layout disables native touch panning (touch-action: none)',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = await defaultSettings(db);

      final String css = ReaderContentStyles.css(settings: settings);

      expect(css, contains('touch-action: none'));
    },
  );

  test('paginated page-turn CSS has no scroll/transition animation', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final ReaderSettings settings = await defaultSettings(db);

    final String css = ReaderContentStyles.css(settings: settings);

    expect(css, isNot(contains('scroll-behavior')));
    expect(css, isNot(contains('transition:')));
    expect(css, isNot(contains('@keyframes')));
  });

  test(
    'continuous mode keeps native scrolling (no touch-action: none)',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final ReaderSettings settings = await defaultSettings(db);
      await settings.setViewMode(ReaderViewMode.continuous);

      final String css = ReaderContentStyles.css(settings: settings);

      expect(css, isNot(contains('touch-action: none')));
    },
  );

  test(
    'reader page swipe threshold is parameterized, not a hard-coded literal 72',
    () {
      // Source-scan guard: the swipe-detection branch must read the
      // sensitivity-scaled C.swipeDistThreshold, not the old literal threshold.
      // If someone reverts to `absDx >= 72`, this fails.
      // TODO-589 batch8: swipe 阈值/连续模式 wheel(setup 脚本)已搬到
      // reader_fushi/webview.part.dart，改读「主壳 + 全部 part」合并语料。
      final String src = readReaderPageSource();

      expect(
        src,
        contains('absDx >= C.swipeDistThreshold'),
        reason:
            'swipe distance threshold must use the injected sensitivity value',
      );
      expect(
        src,
        isNot(contains('absDx >= 72 ||')),
        reason: 'the hard-coded 72px swipe threshold must be gone',
      );
      expect(
        src,
        contains('ReaderSettings.swipePageTurnDistThresholds'),
        reason:
            'reader page must derive thresholds from the shared pure function',
      );
    },
  );

  test('continuous mode wheel: horizontal pass-through + vertical-writing '
      'explicit horizontal scroll (BUG-239 / TODO-345)', () {
    // BUG-239 同源回归守卫：连续模式靠浏览器原生滚动（滚动轴 = 书写轴），
    // 滚轮就是原生滚动主要驱动。wheel 监听里历史上无条件 preventDefault +
    // 回传 onSwipe（90% 整屏跳页），把连续模式的原生滚轮杀死、章内滚不动。
    //
    // TODO-345：横排连续滚动轴 = 纵向（与桌面滚轮 deltaY 默认轴一致），放行原生
    // 滚动即可。竖排连续滚动轴 = 横向（overflow-x 可滚 / overflow-y:hidden），但
    // 桌面滚轮只产生 deltaY，浏览器不会可靠地把垂直滚轮映射到横向轴 → 竖排连续
    // 模式滚轮滚不动。修复：连续模式分支里，竖排显式把滚轮 delta 投影到横向
    // scrollBy + preventDefault；横排仍放行原生滚动（不 onSwipe / 不 preventDefault）。
    //
    // 这里钉住：(1) 连续分支必须先于分页的 onSwipe 翻页通道；(2) 连续分支内必须
    // 有「仅竖排（isVertical）才显式 scrollBy({left: ...}) 横向滚动」；(3) 横排
    // 连续仍是早返回（不触发 onSwipe / preventDefault）。
    // TODO-589 batch8: swipe 阈值/连续模式 wheel(setup 脚本)已搬到
    // reader_fushi/webview.part.dart，改读「主壳 + 全部 part」合并语料。
    final String src = readReaderPageSource();

    // 定位 wheel 监听块（从 addEventListener('wheel' 到其闭合 `}, {passive`)。
    // BUG-1426：语料里现在有两份 wheel 监听（spread 独立文档自带一份，位置更靠前），
    // 裸 indexOf 会锚到 spread 那份 → 本守卫在实现正确时转红。按 mode 策略分流挑正文那份。
    final int wheelStart = bodyEngineWheelListenerStart(src);
    expect(
      wheelStart,
      greaterThanOrEqualTo(0),
      reason: 'wheel listener must exist in the reader setup script',
    );
    final String wheelBlock = balancedBlockFrom(
      src,
      wheelStart,
      lexicon: SourceLexicon.js,
    );
    expect(
      src.startsWith(', {passive: false});', wheelStart + wheelBlock.length),
      isTrue,
    );

    // 连续模式分支必须存在，且先于分页翻页通道（轴向冲突的根因门控）。
    // TODO-737：分页滚轮已从 onSwipe 改为新 handler onWheelPaginate（方向脱钩
    // invertSwipeDirection）。BUG-1342 后 handler 调用在跨 document helper 中，wheel
    // listener 的分页通道标记是 _handlePagedWheelTick(e)。
    final int guardIdx = wheelBlock.indexOf(
      'if (r && r.viewportScrollsNatively()) {',
    );
    expect(
      guardIdx,
      greaterThanOrEqualTo(0),
      reason:
          'wheel must branch on continuous mode before the paginated '
          'onWheelPaginate page-turn',
    );

    final int swipeIdx = wheelBlock.indexOf('_handlePagedWheelTick(e)');
    expect(
      swipeIdx,
      greaterThan(guardIdx),
      reason:
          'continuous-mode branch must precede the onWheelPaginate page-turn',
    );
    expect(
      src,
      contains("fushiBridge.emit('onWheelPaginate'"),
      reason: 'paged wheel helper must still bridge to the Dart handler',
    );
    // 分页滚轮不再经 onSwipe（那是触摸/鼠标拖动专用，受 invertSwipeDirection 管）。
    expect(
      wheelBlock,
      isNot(contains("fushiBridge.emit('onSwipe'")),
      reason: 'TODO-737: 滚轮翻页改走 onWheelPaginate，wheel 块内不得再回传 onSwipe',
    );

    // TODO-656 真试滚：连续分支里横排 scrollBy 纵向、竖排把 deltaY 投影到横向 scrollBy，
    // 再读实际位移 moved 判到没到边界（横排误翻 / 竖排滚不动的根治）。注意：真试滚是逐
    // 事件 scrollBy，TODO-629 ② 的 rAF 缓动平滑在此让位给正确性（竖排回到逐 notch 步进；
    // 手感若需要，后续可在「能滚」分支再叠 rAF，不影响边界判定）。
    final String continuousBranch = balancedBlockFrom(
      wheelBlock,
      guardIdx,
      lexicon: SourceLexicon.js,
    );
    expect(guardIdx + continuousBranch.length, lessThan(swipeIdx));
    expect(
      continuousBranch,
      contains(
        'r.tryScrollAlongAxis(vertical ? wheelDelta * sign : wheelDelta)',
      ),
      reason:
          'continuous wheel does a real try-scroll through the shared primitive: '
          'horizontal along scrollTop, vertical projects deltaY to the horizontal '
          'axis (browser will not map vertical wheel to the horizontal axis)',
    );
    expect(
      continuousBranch,
      contains('var moved = tried.moved'),
      reason: 'edge is decided by measured real movement, not geometry/clamp',
    );
    // 连续分支不得回传翻页 handler（90% 整屏跳页与原生滚动轴向冲突）；跨章走
    // onBoundarySwipe。TODO-737 后分页通道是 onWheelPaginate，连续分支同样不得回传。
    expect(
      continuousBranch,
      isNot(contains("fushiBridge.emit('onWheelPaginate'")),
      reason:
          'continuous wheel must not page-turn via onWheelPaginate (BUG-239)',
    );
    expect(
      continuousBranch,
      isNot(contains("fushiBridge.emit('onSwipe'")),
      reason: 'continuous wheel must not page-turn via onSwipe (BUG-239)',
    );
  });
}
